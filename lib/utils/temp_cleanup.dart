import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/io.dart';

enum TempTaskKind { importComic, exportComic, dataOp }

enum TempCleanupCategory {
  importStaging,
  tempCache,
  orphanImageFavorites,
  restoreBackups,
  importBackups,
  unregisteredLocalDirs,
}

class TempCleanupItem {
  const TempCleanupItem({
    required this.path,
    required this.name,
    required this.category,
    required this.sizeBytes,
    required this.fileCount,
    required this.isDirectory,
    required this.safeByDefault,
  });

  final String path;
  final String name;
  final TempCleanupCategory category;
  final int sizeBytes;
  final int fileCount;
  final bool isDirectory;
  final bool safeByDefault;
}

class TempCleanupReport {
  const TempCleanupReport({
    required this.items,
    this.skippedLabels = const [],
    this.localRootSkippedSaf = false,
  });

  final List<TempCleanupItem> items;
  final List<String> skippedLabels;
  final bool localRootSkippedSaf;

  bool get isEmpty => items.isEmpty;

  List<TempCleanupItem> byCategory(TempCleanupCategory category) =>
      items.where((item) => item.category == category).toList();
}

class TempCleanupResult {
  const TempCleanupResult({
    required this.deletedCount,
    required this.freedBytes,
    this.skippedActiveCount = 0,
    this.failedCount = 0,
  });

  final int deletedCount;
  final int freedBytes;
  final int skippedActiveCount;
  final int failedCount;
}

/// Tracks a comic staged in a temporary directory inside [LocalManager.path]
/// until it is atomically committed right before database registration.
class StagedImportComic {
  const StagedImportComic({
    required this.comic,
    required this.stagedDirPath,
    required this.targetDirName,
    this.requiresRename = true,
  });

  final LocalComic comic;
  final String stagedDirPath;
  final String targetDirName;
  final bool requiresRename;
}

/// Represents a committed staged directory that can still be rolled back if
/// database registration fails immediately after renaming.
class CommittedImportDir {
  const CommittedImportDir({
    required this.finalPath,
    this.backupPath,
    this.performedRename = false,
  });

  final String finalPath;
  final String? backupPath;
  final bool performedRename;

  Future<void> rollback() async {
    if (!performedRename) return;
    final finalDir = Directory(finalPath);
    if (await finalDir.exists()) {
      await finalDir.deleteIgnoreError(recursive: true);
    }
    if (backupPath != null) {
      final backupDir = Directory(backupPath!);
      if (await backupDir.exists() && !await finalDir.exists()) {
        try {
          await backupDir.rename(finalPath);
          await File(
            FilePath.join(finalPath, LocalManager.importBackupMarkerFileName),
          ).deleteIgnoreError();
        } catch (e, s) {
          Log.error('Import Comic', 'Failed to restore $backupPath: $e', s);
        }
      }
    }
  }

  Future<void> finalize() async {
    if (backupPath != null) {
      // Preserve pre-existing user directories renamed to *_old during
      // colliding copy-imports rather than silently deleting them.
      Log.info(
        'Import Comic',
        'Preserved pre-existing directory backup at $backupPath',
      );
    }
  }
}

abstract final class TempCleanup {
  static int _activeImports = 0;
  static int _activeExports = 0;
  static int _activeDataOps = 0;
  static Future<void> _libraryWork = Future.value();

  /// Serializes local-library mutations with cleanup so registered-directory
  /// snapshots cannot go stale while an import or rescan is in flight.
  static Future<T> withLibraryLock<T>(Future<T> Function() action) {
    final operation = _libraryWork.then((_) => action());
    _libraryWork = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return operation;
  }

  static bool get hasActiveImport => _activeImports > 0;
  static bool get hasActiveExport => _activeExports > 0;
  static bool get hasActiveDataOp => _activeDataOps > 0;

  static Future<T> runWithActiveTask<T>(
    TempTaskKind kind,
    Future<T> Function() action,
  ) async {
    _increment(kind, 1);
    try {
      return await action();
    } finally {
      _increment(kind, -1);
    }
  }

  static void _increment(TempTaskKind kind, int delta) {
    switch (kind) {
      case TempTaskKind.importComic:
        _activeImports += delta;
        if (_activeImports < 0) _activeImports = 0;
      case TempTaskKind.exportComic:
        _activeExports += delta;
        if (_activeExports < 0) _activeExports = 0;
      case TempTaskKind.dataOp:
        _activeDataOps += delta;
        if (_activeDataOps < 0) _activeDataOps = 0;
    }
  }

  /// Creates a unique staging directory path inside [LocalManager.path].
  static String allocateStagingDirPath(String localRootPath, [int? index]) {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final suffix = index == null ? '$stamp' : '${stamp}_$index';
    return FilePath.join(
      localRootPath,
      '${LocalManager.importStagingPrefix}$suffix',
    );
  }

  static bool _isStrictlyWithin(String rootPath, String candidatePath) {
    try {
      final root = p.canonicalize(rootPath);
      final target = p.canonicalize(candidatePath);
      return target != root && p.isWithin(root, target);
    } catch (_) {
      return false;
    }
  }

  /// Moves a staged directory into its final name inside [LocalManager.path].
  ///
  /// When [replaceExisting] is true and a directory with [targetDirName]
  /// already exists, the old directory is temporarily renamed to a unique
  /// backup path returned in [CommittedImportDir.backupPath] so the caller
  /// can restore it on database failure or delete it once committed.
  static Future<CommittedImportDir> commitStagedComic(
    StagedImportComic staged, {
    bool replaceExisting = false,
  }) async {
    if (!staged.requiresRename) {
      return CommittedImportDir(
        finalPath: FilePath.join(LocalManager().path, staged.targetDirName),
      );
    }
    final localRoot = LocalManager().path;
    final stagedDir = Directory(staged.stagedDirPath);
    final finalName = sanitizeFileName(staged.targetDirName);
    final finalPath = FilePath.join(localRoot, finalName);
    if (!_isStrictlyWithin(localRoot, staged.stagedDirPath) ||
        !_isStrictlyWithin(localRoot, finalPath)) {
      throw const FileSystemException('Invalid import staging path');
    }
    if (!await stagedDir.exists()) {
      throw FileSystemException(
        'Import staging directory is missing',
        staged.stagedDirPath,
      );
    }
    final finalDir = Directory(finalPath);
    String? backupPath;
    if (await finalDir.exists()) {
      if (!replaceExisting) {
        throw FileSystemException(
          'Target directory already exists',
          finalPath,
        );
      }
      final backupName = findValidDirectoryName(
        localRoot,
        '${finalName}_old',
      );
      backupPath = FilePath.join(localRoot, backupName);
      await finalDir.rename(backupPath);
      try {
        await File(
          FilePath.join(backupPath, LocalManager.importBackupMarkerFileName),
        ).writeAsString('');
      } catch (e) {
        Log.warning(
          'Import Comic',
          'Failed to write backup marker in $backupPath: $e',
        );
      }
    }
    try {
      await stagedDir.rename(finalPath);
    } catch (_) {
      if (backupPath != null && await Directory(backupPath).exists()) {
        try {
          await Directory(backupPath).rename(finalPath);
          await File(
            FilePath.join(finalPath, LocalManager.importBackupMarkerFileName),
          ).deleteIgnoreError();
        } catch (e, s) {
          Log.error('Import Comic', 'Failed to restore $backupPath: $e', s);
        }
      }
      rethrow;
    }
    return CommittedImportDir(
      finalPath: finalPath,
      backupPath: backupPath,
      performedRename: true,
    );
  }

  static Future<void> deleteStagedPath(String stagedDirPath) async {
    final localRoot = LocalManager().path;
    if (localRoot.isEmpty || localRoot.startsWith('android://')) return;
    final name = p.basename(stagedDirPath);
    if (!name.startsWith(LocalManager.importStagingPrefix)) return;
    if (!_isStrictlyWithin(localRoot, stagedDirPath)) return;
    await Directory(stagedDirPath).deleteIgnoreError(recursive: true);
  }

  static Future<void> cleanupUncommittedStaged(
    Iterable<StagedImportComic> stagedItems, {
    Set<String> committedCanonicalDirs = const {},
  }) async {
    for (final item in stagedItems) {
      final canonicalBase = p.canonicalize(item.comic.baseDir);
      final canonicalStaged = p.canonicalize(item.stagedDirPath);
      if (committedCanonicalDirs.contains(canonicalBase) ||
          committedCanonicalDirs.contains(canonicalStaged)) {
        continue;
      }
      if (item.requiresRename) {
        await deleteStagedPath(item.stagedDirPath);
      } else {
        final localRoot = LocalManager().path;
        if (_isStrictlyWithin(localRoot, item.comic.baseDir)) {
          await Directory(item.comic.baseDir)
              .deleteIgnoreError(recursive: true);
        }
      }
    }
  }

  /// Removes only unmistakably temporary import staging leftovers from a
  /// previous crashed process. Never deletes registered comics, `updates/`,
  /// `restore_*`, `image_favorites/`, or active task directories.
  static Future<TempCleanupResult> sweepOnStartup() async {
    var deletedCount = 0;
    var freedBytes = 0;
    var failedCount = 0;

    if (hasActiveImport) {
      return const TempCleanupResult(deletedCount: 0, freedBytes: 0);
    }

    try {
      final cacheRoot = Directory(App.cachePath);
      if (await cacheRoot.exists()) {
        await for (final entity in cacheRoot.list(followLinks: false)) {
          if (hasActiveImport) break;
          if (entity is! Directory) continue;
          final name = entity.name;
          if (!_isImportCacheTempName(name)) continue;
          if (!_isStrictlyWithin(App.cachePath, entity.path)) continue;
          final stats = await _measureEntity(entity);
          try {
            await entity.delete(recursive: true);
            deletedCount++;
            freedBytes += stats.$2;
          } catch (e, s) {
            failedCount++;
            Log.error('TempCleanup', 'Failed to sweep $name: $e', s);
          }
        }
      }
    } catch (e, s) {
      Log.error('TempCleanup', 'Startup cache sweep failed: $e', s);
    }

    try {
      if (LocalManager().isInitialized &&
          !LocalManager().path.startsWith('android://') &&
          !hasActiveImport) {
        final localRoot = Directory(LocalManager().path);
        if (await localRoot.exists()) {
          await for (final entity in localRoot.list(followLinks: false)) {
            if (hasActiveImport) break;
            if (entity is! Directory) continue;
            if (!entity.name.startsWith(LocalManager.importStagingPrefix)) {
              continue;
            }
            if (!_isStrictlyWithin(LocalManager().path, entity.path)) continue;
            final stats = await _measureEntity(entity);
            try {
              await entity.delete(recursive: true);
              deletedCount++;
              freedBytes += stats.$2;
            } catch (e, s) {
              failedCount++;
              Log.error(
                'TempCleanup',
                'Failed to sweep ${entity.name}: $e',
                s,
              );
            }
          }
        }
      }
    } catch (e, s) {
      Log.error('TempCleanup', 'Startup local staging sweep failed: $e', s);
    }

    return TempCleanupResult(
      deletedCount: deletedCount,
      freedBytes: freedBytes,
      failedCount: failedCount,
    );
  }

  static bool _isImportCacheTempName(String name) =>
      name.startsWith('cbz_import_') ||
      name.startsWith('pdf_import_') ||
      name.startsWith('pdf_out_');

  static bool _isSelectedDirectoryName(String name) =>
      name == 'selected_directory' || name.startsWith('selected_directory_');

  static bool _isDownloadBusy() =>
      LocalManager().isInitialized &&
      LocalManager().downloadingTasks.isNotEmpty;

  static bool _isWebDavBusy() {
    final sync = DataSync.instance;
    return sync != null &&
        (sync.isUploading || sync.isDownloading || sync.isRestoringBackup);
  }

  static bool _isRestoringBackup() =>
      DataSync.instance?.isRestoringBackup == true;

  static String? _activeSkipReasonForCacheEntry(
    String name,
    bool isDirectory,
  ) {
    if (name == 'updates') return 'updates/';
    if (_isImportCacheTempName(name)) {
      return hasActiveImport ? name : null;
    }
    if (name == 'cbz_export' || name.startsWith('comics-export-')) {
      return hasActiveExport ? name : null;
    }
    if (name == 'import_data_temp' || name.startsWith('temp_data_')) {
      return hasActiveDataOp ? name : null;
    }
    if (name.startsWith('webdav-')) {
      return _isWebDavBusy() ? name : null;
    }
    if (name.startsWith('archive_staging_') || name == 'saf_download_staging') {
      return _isDownloadBusy() ? name : null;
    }
    if (_isSelectedDirectoryName(name)) {
      return (IO.isSelectingFiles ||
              IO.hasActiveDirectAccess ||
              hasActiveImport)
          ? name
          : null;
    }
    if (!isDirectory && name.endsWith('.venera')) {
      return (hasActiveDataOp || _isWebDavBusy()) ? name : null;
    }
    return null;
  }

  static bool _isKnownCacheTempEntry(String name, bool isDirectory) {
    if (_isImportCacheTempName(name)) return isDirectory;
    if (name == 'cbz_export' || name.startsWith('comics-export-')) {
      return isDirectory;
    }
    if (name == 'import_data_temp') return true;
    if (name.startsWith('temp_data_')) return isDirectory;
    if (name.startsWith('webdav-')) return true;
    if (name.startsWith('archive_staging_')) return isDirectory;
    if (name == 'saf_download_staging') return isDirectory;
    if (_isSelectedDirectoryName(name)) return true;
    if (!isDirectory && name.endsWith('.venera')) return true;
    return false;
  }

  /// Scans cleanable temp files, orphan `image_favorites` caches, `restore_*`
  /// backups, import staging dirs, and unregistered local comic folders.
  static Future<TempCleanupReport> scan({
    bool includeLocalRoot = true,
  }) async {
    final items = <TempCleanupItem>[];
    final skipped = <String>[];
    var localRootSkippedSaf = false;

    final cacheRoot = Directory(App.cachePath);
    if (await cacheRoot.exists()) {
      await for (final entity in cacheRoot.list(followLinks: false)) {
        final type = FileSystemEntity.typeSync(entity.path, followLinks: false);
        if (type == FileSystemEntityType.link ||
            type == FileSystemEntityType.notFound) {
          continue;
        }
        final isDir = type == FileSystemEntityType.directory;
        final name = entity.name;

        if (name == 'updates') {
          skipped.add(name);
          continue;
        }
        if (name == 'image_favorites' && isDir) {
          items.addAll(await _scanOrphanImageFavorites(entity as Directory));
          continue;
        }
        if (name.startsWith('restore_') && isDir) {
          if (hasActiveDataOp || _isRestoringBackup()) {
            skipped.add(name);
            continue;
          }
          final stats = await _measureEntity(entity);
          items.add(
            TempCleanupItem(
              path: entity.path,
              name: name,
              category: TempCleanupCategory.restoreBackups,
              sizeBytes: stats.$2,
              fileCount: stats.$1,
              isDirectory: true,
              safeByDefault: false,
            ),
          );
          continue;
        }
        if (!_isKnownCacheTempEntry(name, isDir)) continue;
        final skipReason = _activeSkipReasonForCacheEntry(name, isDir);
        if (skipReason != null) {
          skipped.add(skipReason);
          continue;
        }
        final stats = await _measureEntity(entity);
        items.add(
          TempCleanupItem(
            path: entity.path,
            name: name,
            category: TempCleanupCategory.tempCache,
            sizeBytes: stats.$2,
            fileCount: stats.$1,
            isDirectory: isDir,
            safeByDefault: true,
          ),
        );
      }
    }

    if (includeLocalRoot && LocalManager().isInitialized) {
      final localPath = LocalManager().path;
      if (localPath.startsWith('android://')) {
        localRootSkippedSaf = true;
      } else {
        final localRoot = Directory(localPath);
        if (await localRoot.exists()) {
          final registeredDirs = <String>{
            for (final comic in LocalManager().getComics(LocalSortType.name))
              p.canonicalize(comic.baseDir),
          };
          final activeDownloadDirs = <String>{
            for (final task in LocalManager().downloadingTasks)
              if (task.path != null) p.canonicalize(task.path!),
          };
          final localDirs = <Directory>[];
          await for (final entity in localRoot.list(followLinks: false)) {
            final type = FileSystemEntity.typeSync(
              entity.path,
              followLinks: false,
            );
            if (type == FileSystemEntityType.directory) {
              localDirs.add(entity as Directory);
            }
          }
          final siblingNames = <String>{for (final dir in localDirs) dir.name};
          for (final dir in localDirs) {
            final name = dir.name;
            final canonical = p.canonicalize(dir.path);
            if (name.startsWith(LocalManager.importStagingPrefix)) {
              if (hasActiveImport) {
                skipped.add(name);
                continue;
              }
              final stats = await _measureEntity(dir);
              items.add(
                TempCleanupItem(
                  path: dir.path,
                  name: name,
                  category: TempCleanupCategory.importStaging,
                  sizeBytes: stats.$2,
                  fileCount: stats.$1,
                  isDirectory: true,
                  safeByDefault: true,
                ),
              );
              continue;
            }
            if (registeredDirs.contains(canonical)) continue;
            if (activeDownloadDirs.contains(canonical)) {
              skipped.add(name);
              continue;
            }
            // Leave `.venera_download.json` dirs to "Clean abandoned downloads".
            if (await dir.joinFile('.venera_download.json').exists()) {
              continue;
            }
            if (await LocalManager.isImportBackupDirectory(
              dir,
              siblingNames: siblingNames,
            )) {
              final stats = await _measureEntity(dir);
              items.add(
                TempCleanupItem(
                  path: dir.path,
                  name: name,
                  category: TempCleanupCategory.importBackups,
                  sizeBytes: stats.$2,
                  fileCount: stats.$1,
                  isDirectory: true,
                  safeByDefault: false,
                ),
              );
              continue;
            }
            final stats = await _measureEntity(dir);
            items.add(
              TempCleanupItem(
                path: dir.path,
                name: name,
                category: TempCleanupCategory.unregisteredLocalDirs,
                sizeBytes: stats.$2,
                fileCount: stats.$1,
                isDirectory: true,
                safeByDefault: false,
              ),
            );
          }
        }
      }
    }

    items.sort((a, b) {
      final catCmp = a.category.index.compareTo(b.category.index);
      if (catCmp != 0) return catCmp;
      return b.sizeBytes.compareTo(a.sizeBytes);
    });
    return TempCleanupReport(
      items: items,
      skippedLabels: skipped,
      localRootSkippedSaf: localRootSkippedSaf,
    );
  }

  static Future<List<TempCleanupItem>> _scanOrphanImageFavorites(
    Directory dir,
  ) async {
    if (!HistoryManager().isInitialized) return const [];
    final validNames = <String>{};
    try {
      for (final comic in ImageFavoriteManager().getAll()) {
        for (final fav in comic.images) {
          final currentKey =
              'ImageFavorites ${fav.imageKey}@${fav.sourceKey}@${fav.id}@${fav.eid}';
          validNames.add(md5.convert(utf8.encode(currentKey)).toString());
          validNames.add(md5.convert(currentKey.codeUnits).toString());
          if (fav.imageKey.isNotEmpty) {
            validNames.add(md5.convert(utf8.encode(fav.imageKey)).toString());
            validNames.add(md5.convert(fav.imageKey.codeUnits).toString());
          }
        }
      }
    } catch (e, s) {
      Log.error('TempCleanup', 'Failed to read image favorites: $e', s);
      return const [];
    }

    final result = <TempCleanupItem>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      if (validNames.contains(entity.name)) continue;
      final stats = await _measureEntity(entity);
      result.add(
        TempCleanupItem(
          path: entity.path,
          name: 'image_favorites/${entity.name}',
          category: TempCleanupCategory.orphanImageFavorites,
          sizeBytes: stats.$2,
          fileCount: stats.$1,
          isDirectory: false,
          safeByDefault: true,
        ),
      );
    }
    return result;
  }

  static Future<TempCleanupResult> clean(
    Iterable<TempCleanupItem> selected,
  ) {
    return withLibraryLock(() async {
      var deletedCount = 0;
      var freedBytes = 0;
      var skippedActiveCount = 0;
      var failedCount = 0;

      for (final item in selected) {
        final registeredDirs = LocalManager().isInitialized
            ? <String>{
                for (final comic in LocalManager().getComics(LocalSortType.name))
                  p.canonicalize(comic.baseDir),
              }
            : const <String>{};
        final activeDownloadDirs = LocalManager().isInitialized
            ? <String>{
                for (final task in LocalManager().downloadingTasks)
                  if (task.path != null) p.canonicalize(task.path!),
              }
            : const <String>{};
        if (!_canSafelyDeleteNow(item, registeredDirs, activeDownloadDirs)) {
          skippedActiveCount++;
          continue;
        }
        try {
          final entity = item.isDirectory
              ? Directory(item.path)
              : File(item.path);
          if (!await entity.exists()) continue;
          await entity.delete(recursive: item.isDirectory);
          deletedCount++;
          freedBytes += item.sizeBytes;
        } catch (e, s) {
          failedCount++;
          Log.error('TempCleanup', 'Failed to delete ${item.path}: $e', s);
        }
      }

      return TempCleanupResult(
        deletedCount: deletedCount,
        freedBytes: freedBytes,
        skippedActiveCount: skippedActiveCount,
        failedCount: failedCount,
      );
    });
  }

  static bool _canSafelyDeleteNow(
    TempCleanupItem item,
    Set<String> registeredDirs,
    Set<String> activeDownloadDirs,
  ) {
    final type = FileSystemEntity.typeSync(item.path, followLinks: false);
    if (type == FileSystemEntityType.link) return false;
    switch (item.category) {
      case TempCleanupCategory.tempCache:
        if (item.name == 'updates') return false;
        if (!_isStrictlyWithin(App.cachePath, item.path)) return false;
        if (!_isKnownCacheTempEntry(item.name, item.isDirectory)) return false;
        if (_isSelectedDirectoryName(item.name) &&
            IO.isActiveDirectAccessPath(item.path)) {
          return false;
        }
        return _activeSkipReasonForCacheEntry(item.name, item.isDirectory) ==
            null;
      case TempCleanupCategory.restoreBackups:
        if (hasActiveDataOp || _isRestoringBackup()) return false;
        return item.name.startsWith('restore_') &&
            _isStrictlyWithin(App.cachePath, item.path);
      case TempCleanupCategory.orphanImageFavorites:
        final favRoot = FilePath.join(App.cachePath, 'image_favorites');
        return !item.isDirectory && _isStrictlyWithin(favRoot, item.path);
      case TempCleanupCategory.importStaging:
        if (hasActiveImport) return false;
        final localRoot = LocalManager().path;
        return !localRoot.startsWith('android://') &&
            item.name.startsWith(LocalManager.importStagingPrefix) &&
            _isStrictlyWithin(localRoot, item.path);
      case TempCleanupCategory.importBackups:
      case TempCleanupCategory.unregisteredLocalDirs:
        if (hasActiveImport) return false;
        final localRoot = LocalManager().path;
        if (localRoot.startsWith('android://')) return false;
        if (!_isStrictlyWithin(localRoot, item.path)) return false;
        final canonical = p.canonicalize(item.path);
        return !registeredDirs.contains(canonical) &&
            !activeDownloadDirs.contains(canonical);
    }
  }

  static Future<(int, int)> _measureEntity(FileSystemEntity entity) async {
    try {
      final type = FileSystemEntity.typeSync(entity.path, followLinks: false);
      if (type == FileSystemEntityType.file) {
        final stat = await entity.stat();
        return (1, stat.size);
      }
      if (type != FileSystemEntityType.directory) return (0, 0);
      var files = 0;
      var bytes = 0;
      await for (final child in (entity as Directory).list(
        recursive: true,
        followLinks: false,
      )) {
        if (child is File) {
          files++;
          try {
            bytes += await child.length();
          } catch (_) {}
        }
      }
      return (files, bytes);
    } catch (_) {
      return (0, 0);
    }
  }

  /// Exposed for unit testing key calculation (matches ImageFavoritesProvider).
  static String imageFavoriteCacheFileName(String key) =>
      md5.convert(key.codeUnits).toString();
}
