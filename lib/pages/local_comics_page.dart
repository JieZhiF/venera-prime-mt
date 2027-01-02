import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/pages/comic_details_page/comic_page.dart';
import 'package:venera/pages/downloading_page.dart';
import 'package:venera/pages/favorites/favorites_page.dart';
import 'package:venera/utils/cbz.dart';
import 'package:venera/utils/epub.dart';
import 'package:venera/utils/error_message.dart';
import 'package:venera/utils/ext.dart';
import 'package:venera/utils/import_comic.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/pdf.dart';
import 'package:venera/utils/temp_cleanup.dart';
import 'package:venera/utils/translations.dart';
import 'package:zip_flutter/zip_flutter.dart';
import 'package:url_launcher/url_launcher_string.dart';

enum LocalFavoriteFilter { all, favorited, notFavorited }

enum _LocalCardLayout {
  auto('auto', 'Auto (wide classic)'),
  compact('compact', 'Compact'),
  classic('classic', 'Classic');

  const _LocalCardLayout(this.storageValue, this.label);

  final String storageValue;
  final String label;

  static _LocalCardLayout fromStorage(Object? raw) => switch (raw) {
    'compact' => _LocalCardLayout.compact,
    'classic' => _LocalCardLayout.classic,
    _ => _LocalCardLayout.auto,
  };
}

const _favoriteFilterOptions = [
  (filter: LocalFavoriteFilter.all, suffix: 'all', label: 'All'),
  (
    filter: LocalFavoriteFilter.favorited,
    suffix: 'favorited',
    label: 'Favorited',
  ),
  (
    filter: LocalFavoriteFilter.notFavorited,
    suffix: 'not-favorited',
    label: 'Not favorited',
  ),
];

class LocalComicsPage extends StatefulWidget {
  const LocalComicsPage({super.key});

  /// Clears cached comic directory sizes (e.g. for tests or manual refresh).
  static void clearSizeCache() => _comicSizeCache.clear();

  /// Retries directories that previously failed during size calculation.
  static void retryFailedSizeReads() => _comicSizeCache.retryFailed();

  @visibleForTesting
  static Future<int> debugReadComicSize(LocalComic comic) =>
      _comicSizeCache.get(comic);

  /// Clears only the in-memory cache so tests can verify cold-restart restore.
  @visibleForTesting
  static void clearSizeMemoryCacheForTest() =>
      _comicSizeCache.clearMemoryOnly();

  @override
  State<LocalComicsPage> createState() => _LocalComicsPageState();
}

const _localComicSizesKey = 'local_comic_sizes';
const _localSortNameMigrationKey = 'local_sort_migrated_name_v1';

class _ComicSizeKey {
  _ComicSizeKey(LocalComic comic)
    : baseDir = comic.baseDir,
      createdAtMs = comic.createdAt.millisecondsSinceEpoch,
      chaptersDigest = sha256
          .convert(
            utf8.encode(
              (List<String>.of(
                comic.downloadedChapters,
              )..sort()).join('\u0000'),
            ),
          )
          .toString()
          .substring(0, 16);

  final String baseDir;
  final int createdAtMs;
  final String chaptersDigest;

  @override
  bool operator ==(Object other) =>
      other is _ComicSizeKey &&
      other.baseDir == baseDir &&
      other.createdAtMs == createdAtMs &&
      other.chaptersDigest == chaptersDigest;

  @override
  int get hashCode => Object.hash(baseDir, createdAtMs, chaptersDigest);
}

class _LocalComicSizeCache {
  final _inFlightOrResolved = <_ComicSizeKey, Future<int>>{};
  final _resolvedBytes = <_ComicSizeKey, int>{};
  final _failedKeys = <_ComicSizeKey>{};
  Timer? _persistTimer;
  int _mountedPages = 0;
  int _generation = 0;
  bool _dirty = false;

  void onMount() {
    _mountedPages++;
  }

  void onDispose() {
    if (_mountedPages > 0) _mountedPages--;
    if (_mountedPages == 0) flushPersist();
  }

  int? _parsePersistedSize(Object? entry, _ComicSizeKey key) {
    if (entry is List &&
        entry.length == 3 &&
        entry[0] == key.createdAtMs &&
        entry[1] == key.chaptersDigest &&
        entry[2] is int &&
        (entry[2] as int) >= 0) {
      return entry[2] as int;
    }
    return null;
  }

  Map<String, dynamic> _persistedMap() {
    final raw = appdata.implicitData[_localComicSizesKey];
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) {
      final converted = Map<String, dynamic>.from(raw);
      appdata.implicitData[_localComicSizesKey] = converted;
      return converted;
    }
    final created = <String, dynamic>{};
    appdata.implicitData[_localComicSizesKey] = created;
    return created;
  }

  void _schedulePersist() {
    _dirty = true;
    if (_mountedPages == 0) {
      flushPersist();
      return;
    }
    if (_persistTimer != null) return;
    _persistTimer = Timer(const Duration(milliseconds: 500), () {
      _persistTimer = null;
      if (_dirty) {
        _dirty = false;
        appdata.writeImplicitData();
      }
    });
  }

  int? peek(LocalComic comic) {
    final key = _ComicSizeKey(comic);
    final resolved = _resolvedBytes[key];
    if (resolved != null) return resolved;
    final persisted = _parsePersistedSize(_persistedMap()[key.baseDir], key);
    if (persisted != null) {
      _resolvedBytes[key] = persisted;
      _inFlightOrResolved.putIfAbsent(key, () => Future<int>.value(persisted));
    }
    return persisted;
  }

  Map<(String, int), int> knownSizes(Iterable<LocalComic> comics) {
    final result = <(String, int), int>{};
    for (final comic in comics) {
      final bytes = peek(comic);
      if (bytes != null) {
        result[(comic.id, comic.comicType.value)] = bytes;
      }
    }
    return result;
  }

  Future<int> get(LocalComic comic) {
    final key = _ComicSizeKey(comic);
    final existing = _inFlightOrResolved[key];
    if (existing != null) {
      return existing;
    }

    final persistedSize = _parsePersistedSize(
      _persistedMap()[key.baseDir],
      key,
    );
    if (persistedSize != null) {
      _resolvedBytes[key] = persistedSize;
      final future = Future<int>.value(persistedSize);
      _inFlightOrResolved[key] = future;
      return future;
    }

    final gen = _generation;
    late final Future<int> future;
    future = readDirectorySize(comic.baseDir).then(
      (bytes) {
        if (gen == _generation && identical(_inFlightOrResolved[key], future)) {
          _failedKeys.remove(key);
          _resolvedBytes[key] = bytes;
          _persistedMap()[key.baseDir] = [
            key.createdAtMs,
            key.chaptersDigest,
            bytes,
          ];
          _schedulePersist();
        }
        return bytes;
      },
      onError: (Object error, StackTrace stack) {
        if (gen == _generation && identical(_inFlightOrResolved[key], future)) {
          _failedKeys.add(key);
        }
        Error.throwWithStackTrace(error, stack);
      },
    );
    _inFlightOrResolved[key] = future;
    return future;
  }

  void prune(Iterable<LocalComic> allComics) {
    final activeKeys = {for (final c in allComics) _ComicSizeKey(c)};
    final activeByDir = {for (final k in activeKeys) k.baseDir: k};
    _inFlightOrResolved.removeWhere((k, _) => !activeKeys.contains(k));
    _resolvedBytes.removeWhere((k, _) => !activeKeys.contains(k));
    _failedKeys.removeWhere((k) => !activeKeys.contains(k));

    final persisted = _persistedMap();
    var removed = false;
    persisted.removeWhere((dir, entry) {
      final active = activeByDir[dir];
      final keep = active != null && _parsePersistedSize(entry, active) != null;
      if (!keep) removed = true;
      return !keep;
    });
    if (removed) _schedulePersist();
  }

  void retryFailed() {
    for (final key in _failedKeys) {
      _inFlightOrResolved.remove(key);
      _resolvedBytes.remove(key);
    }
    _failedKeys.clear();
  }

  void flushPersist() {
    _persistTimer?.cancel();
    _persistTimer = null;
    if (!_dirty) return;
    _dirty = false;
    appdata.writeImplicitData();
  }

  void clearMemoryOnly() {
    _generation++;
    _persistTimer?.cancel();
    _persistTimer = null;
    _dirty = false;
    _inFlightOrResolved.clear();
    _resolvedBytes.clear();
    _failedKeys.clear();
  }

  void clear() {
    clearMemoryOnly();
    appdata.implicitData.remove(_localComicSizesKey);
  }
}

final _comicSizeCache = _LocalComicSizeCache();

class _LocalComicsPageState extends State<LocalComicsPage> {
  List<LocalComic> comics = const [];

  late LocalSortType sortType;
  late Map<LocalSortField, bool> _fieldDescending;

  int? folder;
  bool uncategorized = false;
  LocalFavoriteFilter favoriteFilter = LocalFavoriteFilter.all;

  Timer? _sizeSortRefreshTimer;
  final _pendingSizeSortKeys = <_ComicSizeKey>{};

  String keyword = "";

  bool searchMode = false;

  bool multiSelectMode = false;

  Map<LocalComic, bool> selectedComics = {};

  void _setFavoriteFilter(LocalFavoriteFilter value) {
    if (favoriteFilter == value) return;
    favoriteFilter = value;
    update();
  }

  void _scheduleSizeSortRefresh() {
    if (!mounted || sortType.field != LocalSortField.size) return;
    if (_pendingSizeSortKeys.isEmpty) {
      _sizeSortRefreshTimer?.cancel();
      _sizeSortRefreshTimer = null;
      update();
      return;
    }
    _sizeSortRefreshTimer ??= Timer(const Duration(milliseconds: 80), () {
      _sizeSortRefreshTimer = null;
      if (mounted && sortType.field == LocalSortField.size) {
        update();
      }
    });
  }

  bool _matchesCurrentFolder(
    LocalComic comic,
    Map<(String, int), ({int? folder, int position})> placements,
  ) {
    final assigned = placements[(comic.id, comic.comicType.value)]?.folder;
    return uncategorized
        ? assigned == null
        : folder == null || assigned == folder;
  }

  void _ensureSizesForSort(List<LocalComic> allComics) {
    for (final comic in allComics) {
      if (_comicSizeCache.peek(comic) != null) continue;
      final key = _ComicSizeKey(comic);
      if (!_pendingSizeSortKeys.add(key)) continue;
      _comicSizeCache
          .get(comic)
          .then(
            (_) {
              _pendingSizeSortKeys.remove(key);
              _scheduleSizeSortRefresh();
            },
            onError: (_) {
              _pendingSizeSortKeys.remove(key);
            },
          );
    }
  }

  Future<bool> _awaitSizesForReorder(List<LocalComic> allComics) async {
    final missing = [
      for (final comic in allComics)
        if (_comicSizeCache.peek(comic) == null) comic,
    ];
    if (missing.isEmpty) return true;
    var cancelled = false;
    final cancelCompleter = Completer<void>();
    final loading = showLoadingDialog(
      context,
      message: 'Loading'.tl,
      onCancel: () {
        cancelled = true;
        if (!cancelCompleter.isCompleted) cancelCompleter.complete();
      },
    );
    try {
      final sizesFuture = Future.wait([
        for (final comic in missing)
          _comicSizeCache.get(comic).then<void>((_) {}, onError: (_) {}),
      ]);
      await Future.any([sizesFuture, cancelCompleter.future]);
    } finally {
      loading.close();
    }
    return !cancelled;
  }

  void update() {
    if (!mounted) return;
    final placements = LocalManager().library.placements;
    final allComics = LocalManager().getComics(
      LocalSortType.timeDesc,
      applyManualOrder: false,
    );
    final sizes = sortType.field == LocalSortField.size
        ? _comicSizeCache.knownSizes(allComics)
        : null;
    final items = keyword.isEmpty
        ? LocalManager().sortComics(allComics, sortType: sortType, sizes: sizes)
        : LocalManager().search(keyword, sortType: sortType, sizes: sizes);
    items.removeWhere((c) => !_matchesCurrentFolder(c, placements));
    if (favoriteFilter != LocalFavoriteFilter.all) {
      final favorites = LocalFavoritesManager();
      items.removeWhere((c) {
        final isFav =
            favorites.isInitialized && favorites.isExist(c.id, c.comicType);
        return favoriteFilter == LocalFavoriteFilter.favorited ? !isFav : isFav;
      });
    }
    setState(() {
      comics = items;
      selectedComics.removeWhere(
        (c, _) => !items.any((v) => v.id == c.id && v.comicType == c.comicType),
      );
      _comicSizeCache.prune(allComics);
    });
    if (sortType.field == LocalSortField.size) {
      _ensureSizesForSort(allComics);
    }
  }

  Future<int> _sizeFutureFor(LocalComic comic) => _comicSizeCache.get(comic);

  Future<void> _openComic(LocalComic comic) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(comic.title),
        children: [
          SimpleDialogOption(
            child: Text('Read'.tl),
            onPressed: () {
              Navigator.pop(dialogContext);
              comic.read();
            },
          ),
          SimpleDialogOption(
            child: Text('View Detail'.tl),
            onPressed: () {
              Navigator.pop(dialogContext);
              if (comic.comicType == ComicType.local) {
                showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: Text(comic.title),
                    content: SingleChildScrollView(
                      child: Text(
                        [
                          comic.subtitle,
                          comic.description,
                          comic.tags.join(', '),
                          comic.baseDir,
                        ].where((s) => s.isNotEmpty).join('\n\n'),
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text('Close'.tl),
                      ),
                    ],
                  ),
                );
              } else {
                context.to(
                  () => ComicPage(id: comic.id, sourceKey: comic.sourceKey),
                );
              }
            },
          ),
          for (final entry
              in comic.chapters?.allChapters.entries ??
                  <MapEntry<String, String>>[])
            if (comic.downloadedChapters.contains(entry.key))
              SimpleDialogOption(
                child: Text(entry.value),
                onPressed: () {
                  Navigator.pop(dialogContext);
                  comic.read(chapterId: entry.key);
                },
              ),
        ],
      ),
    );
  }

  Future<void> _moveComics(List<LocalComic> items) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text('Move to folder'.tl),
        children: [
          for (final target in [
            (id: null, name: 'Uncategorized'.tl),
            ...LocalManager().library.folders,
          ])
            SimpleDialogOption(
              child: Text(target.name),
              onPressed: () {
                LocalManager().library.move(
                  items.map((c) => (c.id, c.comicType.value)).toList(),
                  target.id,
                );
                Navigator.pop(dialogContext);
                update();
              },
            ),
        ],
      ),
    );
  }

  Future<void> _folderName({int? id, String name = ''}) async {
    final controller = TextEditingController(text: name);
    String? error;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: Text((id == null ? 'New folder' : 'Rename folder').tl),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(errorText: error),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text('Cancel'.tl),
            ),
            FilledButton(
              onPressed: () {
                try {
                  if (id == null) {
                    LocalManager().library.createFolder(controller.text);
                  } else {
                    LocalManager().library.renameFolder(id, controller.text);
                  }
                  Navigator.pop(dialogContext);
                  update();
                } catch (_) {
                  refresh(
                    () => error = 'Use a unique, non-empty folder name'.tl,
                  );
                }
              },
              child: Text('Save'.tl),
            ),
          ],
        ),
      ),
    );
    // Dialog transition may still hold its text field until the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
  }

  Future<void> _showReorderDialog<K extends Object>({
    required String title,
    required List<({K key, String label})> entries,
    required void Function(int oldIndex, int newIndex) onMoved,
    required VoidCallback onSave,
  }) => showDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, refresh) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 480,
          height: 400,
          child: ReorderableListView.builder(
            itemCount: entries.length,
            onReorder: (oldIndex, newIndex) => refresh(() {
              if (newIndex > oldIndex) newIndex--;
              if (oldIndex == newIndex) return;
              entries.insert(newIndex, entries.removeAt(oldIndex));
              onMoved(oldIndex, newIndex);
            }),
            itemBuilder: (context, index) => ListTile(
              key: ValueKey(entries[index].key),
              title: Text(entries[index].label),
              contentPadding: const EdgeInsets.only(left: 12, right: 48),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text('Cancel'.tl),
          ),
          FilledButton(
            onPressed: () {
              onSave();
              Navigator.pop(dialogContext);
            },
            child: Text('Save'.tl),
          ),
        ],
      ),
    ),
  );

  Future<void> _reorder({bool folders = false}) async {
    if (folders) {
      final entries = LocalManager().library.folders
          .map((f) => (key: f.id, label: f.name))
          .toList();
      await _showReorderDialog<int>(
        title: 'Sort folders'.tl,
        entries: entries,
        onMoved: (_, _) {},
        onSave: () {
          LocalManager().library.reorderFolders(
            entries.map((e) => e.key).toList(),
          );
          update();
        },
      );
      return;
    }

    final field = sortType.field;
    final isReversed = sortType.isDescending != field.defaultDescending;
    final placements = LocalManager().library.placements;
    final allComics = LocalManager().getComics(
      LocalSortType.timeDesc,
      applyManualOrder: false,
    );
    if (field == LocalSortField.size) {
      final ready = await _awaitSizesForReorder(allComics);
      if (!ready || !mounted) return;
    }
    final sizes = field == LocalSortField.size
        ? _comicSizeCache.knownSizes(allComics)
        : null;
    final canonicalGlobal = LocalManager().sortComics(
      allComics,
      sortType: LocalSortType.fromField(
        field,
        descending: field.defaultDescending,
      ),
      sizes: sizes,
    );
    final existingOrder = LocalManager().library.sortOrder(field.value);
    final globalDraft = List<LocalComic>.of(canonicalGlobal);
    final visibleCanonical = canonicalGlobal
        .where((c) => _matchesCurrentFolder(c, placements))
        .toList();
    final entries = (isReversed ? visibleCanonical.reversed : visibleCanonical)
        .map((c) => (key: (c.id, c.comicType.value), label: c.title))
        .toList();
    final movedKeys = <(String, int)>{};

    await _showReorderDialog<(String, int)>(
      title: 'Adjust current sort order'.tl,
      entries: entries,
      onMoved: (_, newIndex) {
        final movedKey = entries[newIndex].key;
        movedKeys.add(movedKey);

        final globalIdx = globalDraft.indexWhere(
          (c) => (c.id, c.comicType.value) == movedKey,
        );
        if (globalIdx == -1) return;
        final movedComic = globalDraft.removeAt(globalIdx);
        if (newIndex < entries.length - 1) {
          final nextKey = entries[newIndex + 1].key;
          final anchorIdx = globalDraft.indexWhere(
            (c) => (c.id, c.comicType.value) == nextKey,
          );
          if (anchorIdx != -1) {
            globalDraft.insert(
              isReversed ? anchorIdx + 1 : anchorIdx,
              movedComic,
            );
            return;
          }
        }
        if (newIndex > 0) {
          final prevKey = entries[newIndex - 1].key;
          final anchorIdx = globalDraft.indexWhere(
            (c) => (c.id, c.comicType.value) == prevKey,
          );
          if (anchorIdx != -1) {
            globalDraft.insert(
              isReversed ? anchorIdx : anchorIdx + 1,
              movedComic,
            );
            return;
          }
        }
        globalDraft.add(movedComic);
      },
      onSave: () {
        if (movedKeys.isNotEmpty) {
          LocalManager().saveReorderedField(
            field,
            globalDraft,
            newlyPinnedKeys: movedKeys,
            existingOrder: existingOrder,
          );
        }
      },
    );
  }

  Map<LocalSortField, bool> _loadFieldDirections(LocalSortType initialSort) {
    final dirs = {
      for (final f in LocalSortField.values) f: f.defaultDescending,
    };
    final raw = appdata.implicitData['local_sort_directions'];
    if (raw is Map) {
      for (final f in LocalSortField.values) {
        final v = raw[f.value];
        if (v is bool) {
          dirs[f] = v;
        }
      }
    }
    dirs[initialSort.field] = initialSort.isDescending;
    return dirs;
  }

  String _sortFieldLabel(LocalSortField field) => switch (field) {
    LocalSortField.date => 'Date'.tl,
    LocalSortField.name => 'Name'.tl,
    LocalSortField.size => 'Size'.tl,
  };

  String _sortDirectionLabel(LocalSortField field, bool descending) =>
      switch (field) {
        LocalSortField.date => descending ? 'New → Old'.tl : 'Old → New'.tl,
        LocalSortField.name => descending ? 'Z → A'.tl : 'A → Z'.tl,
        LocalSortField.size =>
          descending ? 'Large → Small'.tl : 'Small → Large'.tl,
      };

  LocalSortType _resolveInitialSortType() {
    final rawSort = appdata.implicitData['local_sort'];
    final migrated = appdata.implicitData[_localSortNameMigrationKey] == true;
    if (!migrated) {
      final shouldMigrateToName =
          rawSort == null || (rawSort is String && rawSort.trim().isEmpty);
      final resolved = shouldMigrateToName
          ? LocalSortType.name
          : LocalSortType.fromString(rawSort.toString());
      if (shouldMigrateToName) {
        appdata.implicitData['local_sort'] = LocalSortType.name.value;
        final rawDirs = appdata.implicitData['local_sort_directions'];
        final dirs = rawDirs is Map
            ? Map<String, dynamic>.from(rawDirs)
            : <String, dynamic>{};
        dirs[LocalSortField.name.value] = LocalSortField.name.defaultDescending;
        appdata.implicitData['local_sort_directions'] = dirs;
      }
      appdata.implicitData[_localSortNameMigrationKey] = true;
      appdata.writeImplicitData();
      return resolved;
    }
    return LocalSortType.fromString(rawSort?.toString());
  }

  @override
  void initState() {
    _comicSizeCache.onMount();
    sortType = _resolveInitialSortType();
    _fieldDescending = _loadFieldDirections(sortType);
    update();
    LocalManager().addListener(update);
    LocalFavoritesManager().addListener(update);
    ComicSourceManager().addListener(update);
    super.initState();
  }

  @override
  void dispose() {
    _sizeSortRefreshTimer?.cancel();
    _sizeSortRefreshTimer = null;
    _pendingSizeSortKeys.clear();
    _comicSizeCache.onDispose();
    LocalManager().removeListener(update);
    LocalFavoritesManager().removeListener(update);
    ComicSourceManager().removeListener(update);
    super.dispose();
  }

  void sort() {
    var draftField = sortType.field;
    final draftDirs = Map<LocalSortField, bool>.of(_fieldDescending);
    showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return ContentDialog(
              title: "Sort".tl,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final field in LocalSortField.values)
                    Builder(
                      builder: (context) {
                        final selected = draftField == field;
                        final colorScheme = Theme.of(context).colorScheme;
                        final directionLabel = _sortDirectionLabel(
                          field,
                          draftDirs[field]!,
                        );
                        return ListTile(
                          key: ValueKey('local-sort-${field.value}'),
                          leading: Icon(
                            selected
                                ? Icons.radio_button_checked
                                : Icons.radio_button_unchecked,
                            color: selected ? colorScheme.primary : null,
                          ),
                          title: Text(
                            _sortFieldLabel(field),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Semantics(
                            button: true,
                            label: '${_sortFieldLabel(field)} $directionLabel',
                            child: Material(
                              color: selected
                                  ? colorScheme.primaryContainer
                                  : colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(999),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                key: ValueKey('local-sort-dir-${field.value}'),
                                onTap: () {
                                  setDialogState(() {
                                    draftField = field;
                                    draftDirs[field] = !draftDirs[field]!;
                                  });
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  child: Text(
                                    directionLabel,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: selected
                                          ? colorScheme.onPrimaryContainer
                                          : colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          onTap: () {
                            setDialogState(() {
                              if (draftField == field) {
                                draftDirs[field] = !draftDirs[field]!;
                              } else {
                                draftField = field;
                              }
                            });
                          },
                        );
                      },
                    ),
                ],
              ),
              actions: [
                FilledButton(
                  onPressed: () {
                    _fieldDescending = draftDirs;
                    sortType = LocalSortType.fromField(
                      draftField,
                      descending: draftDirs[draftField]!,
                    );
                    appdata.implicitData["local_sort"] = sortType.value;
                    appdata.implicitData["local_sort_directions"] = {
                      for (final entry in _fieldDescending.entries)
                        entry.key.value: entry.value,
                    };
                    appdata.writeImplicitData();
                    Navigator.pop(context);
                    update();
                  },
                  child: Text("Confirm".tl),
                ),
              ],
            );
          },
        );
      },
    );
  }

  String _formatChapterIndexResult(ChapterIndexRebuildResult result) {
    final parts = <String>[
      'Written @count'.tlParams({'count': result.written}),
      if (result.skippedExisting > 0)
        'Skipped @count existing'.tlParams({'count': result.skippedExisting}),
      if (result.skippedNoChapters > 0)
        'No chapters @count'.tlParams({'count': result.skippedNoChapters}),
      if (result.skippedMissingDir > 0)
        'Missing @count'.tlParams({'count': result.skippedMissingDir}),
      if (result.skippedRemoved > 0)
        'Removed @count'.tlParams({'count': result.skippedRemoved}),
      if (result.failed > 0) 'Failed @count'.tlParams({'count': result.failed}),
    ];
    final separator = App.locale.languageCode == 'zh' ? '，' : ', ';
    final body = parts.join(separator);
    return result.canceled ? '${"Canceled".tl}: $body' : body;
  }

  Future<bool?> _showChapterIndexModeDialog(int count) {
    var overwrite = false;
    return showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => ContentDialog(
          title: 'Rebuild chapter index'.tl,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  'Target: @count comics'.tlParams({'count': count}),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              const SizedBox(height: 8),
              RadioGroup<bool>(
                groupValue: overwrite,
                onChanged: (value) {
                  setDialogState(() {
                    overwrite = value ?? overwrite;
                  });
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RadioListTile<bool>(
                      title: Text('Fill missing only'.tl),
                      subtitle: Text(
                        'Only create missing venera_chapters.json files'.tl,
                      ),
                      value: false,
                    ),
                    RadioListTile<bool>(
                      title: Text('Overwrite all'.tl),
                      subtitle: Text(
                        'Rewrite venera_chapters.json from database chapter info'
                            .tl,
                      ),
                      value: true,
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text('Cancel'.tl),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, overwrite),
              child: Text('Confirm'.tl),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _rebuildChapterIndex(List<LocalComic>? targetComics) async {
    final comics = LocalManager.deduplicateComics(
      targetComics ?? LocalManager().getComics(LocalSortType.timeDesc),
    );
    if (comics.isEmpty) {
      context.showMessage(message: 'No comics to rebuild'.tl);
      return;
    }

    final confirmedOverwrite = await _showChapterIndexModeDialog(comics.length);
    if (confirmedOverwrite == null || !mounted) return;

    var cancelled = false;
    final loading = showLoadingDialog(
      context,
      allowBackground: true,
      withProgress: true,
      message: 'Rebuild chapter index'.tl,
      onCancel: () => cancelled = true,
    );
    try {
      final result = await ImportComic.withLibraryLock(
        () => LocalManager().rebuildChapterIndexes(
          comics: comics,
          overwrite: confirmedOverwrite,
          isCanceled: () => cancelled,
          onProgress: (processed, total) {
            if (total > 0) {
              loading.setProgress(processed / total);
              loading.setMessage(
                '${"Rebuild chapter index".tl} ($processed/$total)',
              );
            }
          },
        ),
      );
      if (mounted) {
        context.showMessage(message: _formatChapterIndexResult(result));
      }
    } catch (error) {
      loading.fail(error);
      if (mounted) {
        context.showMessage(message: formatUserError(error));
      }
    } finally {
      loading.close();
    }
  }

  Widget buildMultiSelectMenu() {
    return MenuButton(
      entries: [
        MenuEntry(
          icon: Icons.drive_file_move_outline,
          text: 'Move to folder'.tl,
          onClick: () => _moveComics(selectedComics.keys.toList()),
        ),
        MenuEntry(
          icon: Icons.playlist_add_check_outlined,
          text: 'Rebuild chapter index'.tl,
          onClick: () => _rebuildChapterIndex(selectedComics.keys.toList()),
        ),
        MenuEntry(
          icon: Icons.delete_outline,
          text: "Delete".tl,
          onClick: () {
            deleteComics(selectedComics.keys.toList()).then((value) {
              if (!mounted) return;
              if (value) {
                setState(() {
                  multiSelectMode = false;
                  selectedComics.clear();
                });
              }
            });
          },
        ),
        MenuEntry(
          icon: Icons.favorite_border,
          text: "Add to favorites".tl,
          onClick: () {
            addFavorite(selectedComics.keys.toList());
          },
        ),
        if (selectedComics.length == 1)
          MenuEntry(
            icon: Icons.folder_open,
            text: "Open Folder".tl,
            onClick: () {
              openComicFolder(selectedComics.keys.first);
            },
          ),
        if (selectedComics.length == 1)
          MenuEntry(
            icon: Icons.chrome_reader_mode_outlined,
            text: "View Detail".tl,
            onClick: () {
              context.to(
                () => ComicPage(
                  id: selectedComics.keys.first.id,
                  sourceKey: selectedComics.keys.first.sourceKey,
                ),
              );
            },
          ),
        if (selectedComics.isNotEmpty)
          ...exportActions(selectedComics.keys.toList()),
      ],
    );
  }

  void selectAll() {
    setState(() {
      selectedComics = comics.asMap().map((k, v) => MapEntry(v, true));
    });
  }

  void deSelect() {
    setState(() {
      selectedComics.clear();
    });
  }

  void invertSelection() {
    setState(() {
      comics.asMap().forEach((k, v) {
        selectedComics[v] = !selectedComics.putIfAbsent(v, () => false);
      });
      selectedComics.removeWhere((k, v) => !v);
    });
  }

  @override
  Widget build(BuildContext context) {
    List<Widget> selectActions = [
      IconButton(
        icon: const Icon(Icons.select_all),
        tooltip: "Select All".tl,
        onPressed: selectAll,
      ),
      IconButton(
        icon: const Icon(Icons.deselect),
        tooltip: "Deselect".tl,
        onPressed: deSelect,
      ),
      IconButton(
        icon: const Icon(Icons.flip),
        tooltip: "Invert Selection".tl,
        onPressed: invertSelection,
      ),
      buildMultiSelectMenu(),
    ];

    final columns =
        int.tryParse('${appdata.implicitData['localCategoryColumns']}')
            ?.clamp(-1, 4) ??
        0;
    final cardLayoutMode = _LocalCardLayout.fromStorage(
      appdata.implicitData['localCardLayout'],
    );
    List<Widget> normalActions = [
      MenuButton(
        entries: [
          MenuEntry(
            icon: Icons.create_new_folder_outlined,
            text: 'New folder'.tl,
            onClick: () => _folderName(),
          ),
          MenuEntry(
            icon: Icons.swap_vert,
            text: 'Adjust current sort order'.tl,
            onClick: () => _reorder(),
          ),
          MenuEntry(
            icon: Icons.folder_copy_outlined,
            text: 'Sort folders'.tl,
            onClick: () => _reorder(folders: true),
          ),
          MenuEntry(
            key: const ValueKey('local-category-layout-menu'),
            icon: Icons.grid_view,
            text: 'Category layout'.tl,
            subEntries: [
              for (final i in [0, -1, 1, 2, 3, 4])
                MenuEntry(
                  key: ValueKey('local-category-layout-$i'),
                  text: i == 0
                      ? 'Auto wrap'.tl
                      : i == -1
                      ? 'Horizontal scrolling'.tl
                      : '@c columns'.tlParams({'c': '$i'}),
                  checked: columns == i,
                  onClick: () {
                    setState(
                      () => appdata.implicitData['localCategoryColumns'] = i,
                    );
                    appdata.writeImplicitData();
                  },
                ),
            ],
          ),
          MenuEntry(
            key: const ValueKey('local-card-layout-menu'),
            icon: Icons.view_agenda_outlined,
            text: 'Card layout'.tl,
            subEntries: [
              for (final option in _LocalCardLayout.values)
                MenuEntry(
                  key: ValueKey('local-card-layout-${option.storageValue}'),
                  text: option.label.tl,
                  checked: cardLayoutMode == option,
                  onClick: () {
                    setState(
                      () => appdata.implicitData['localCardLayout'] =
                          option.storageValue,
                    );
                    appdata.writeImplicitData();
                  },
                ),
            ],
          ),
          MenuEntry(
            key: const ValueKey('local-fav-filter-menu'),
            icon: Icons.favorite_outline,
            text: 'Favorite status'.tl,
            subEntries: [
              for (final option in _favoriteFilterOptions)
                MenuEntry(
                  key: ValueKey('local-fav-filter-${option.suffix}'),
                  text: option.label.tl,
                  checked: favoriteFilter == option.filter,
                  onClick: () => _setFavoriteFilter(option.filter),
                ),
            ],
          ),
          MenuEntry(
            key: const ValueKey('local-rebuild-chapter-index'),
            icon: Icons.playlist_add_check_outlined,
            text: 'Rebuild chapter index'.tl,
            onClick: () => _rebuildChapterIndex(null),
          ),
          if (folder != null) ...[
            MenuEntry(
              icon: Icons.edit_outlined,
              text: 'Rename folder'.tl,
              onClick: () {
                final targetFolder = LocalManager().library.folders
                    .firstWhereOrNull((f) => f.id == folder);
                if (targetFolder == null) {
                  setState(() {
                    folder = null;
                  });
                  update();
                  return;
                }
                _folderName(id: folder, name: targetFolder.name);
              },
            ),
            MenuEntry(
              icon: Icons.folder_delete_outlined,
              text: 'Remove category (keep files)'.tl,
              onClick: () {
                LocalManager().library.deleteFolder(folder!);
                folder = null;
                update();
              },
            ),
          ],
        ],
      ),
      Tooltip(
        message: "Search".tl,
        child: IconButton(
          icon: const Icon(Icons.search),
          onPressed: () {
            setState(() {
              searchMode = true;
            });
          },
        ),
      ),
      Tooltip(
        message: "Sort".tl,
        child: IconButton(icon: const Icon(Icons.sort), onPressed: sort),
      ),
      Tooltip(
        message: "Downloading".tl,
        child: IconButton(
          icon: const Icon(Icons.download),
          onPressed: () {
            showPopUpWidget(context, const DownloadingPage());
          },
        ),
      ),
    ];

    var body = Scaffold(
      body: SmoothCustomScrollView(
        slivers: [
          if (!searchMode)
            SliverAppbar(
              leading: Tooltip(
                message: multiSelectMode ? "Cancel".tl : "Back".tl,
                child: IconButton(
                  onPressed: () {
                    if (multiSelectMode) {
                      setState(() {
                        multiSelectMode = false;
                        selectedComics.clear();
                      });
                    } else {
                      context.pop();
                    }
                  },
                  icon: multiSelectMode
                      ? const Icon(Icons.close)
                      : const Icon(Icons.arrow_back),
                ),
              ),
              title: multiSelectMode
                  ? Text(selectedComics.length.toString())
                  : Text("Local".tl),
              actions: multiSelectMode ? selectActions : normalActions,
            )
          else if (searchMode)
            SliverAppbar(
              leading: Tooltip(
                message: multiSelectMode ? "Cancel".tl : "Cancel".tl,
                child: IconButton(
                  icon: multiSelectMode
                      ? const Icon(Icons.close)
                      : const Icon(Icons.close),
                  onPressed: () {
                    if (multiSelectMode) {
                      setState(() {
                        multiSelectMode = false;
                        selectedComics.clear();
                      });
                    } else {
                      setState(() {
                        searchMode = false;
                        keyword = "";
                        update();
                      });
                    }
                  },
                ),
              ),
              title: multiSelectMode
                  ? Text(selectedComics.length.toString())
                  : TextField(
                      autofocus: true,
                      decoration: InputDecoration(
                        hintText: "Search".tl,
                        border: InputBorder.none,
                      ),
                      onChanged: (v) {
                        keyword = v;
                        update();
                      },
                    ),
              actions: multiSelectMode ? selectActions : null,
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final chips = <Widget>[
                    ChoiceChip(
                      label: Text('All'.tl),
                      selected: folder == null && !uncategorized,
                      onSelected: (_) {
                        folder = null;
                        uncategorized = false;
                        update();
                      },
                    ),
                    ChoiceChip(
                      label: Text('Uncategorized'.tl),
                      selected: uncategorized,
                      onSelected: (_) {
                        folder = null;
                        uncategorized = true;
                        update();
                      },
                    ),
                    for (final f in LocalManager().library.folders)
                      ChoiceChip(
                        label: Text(
                          f.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        selected: folder == f.id,
                        onSelected: (_) {
                          folder = f.id;
                          uncategorized = false;
                          update();
                        },
                      ),
                  ];
                  if (columns == -1) {
                    return SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(spacing: 8, children: chips),
                    );
                  }
                  return Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final chip in chips)
                        if (columns == 0)
                          chip
                        else
                          SizedBox(
                            width:
                                (constraints.maxWidth - (columns - 1) * 8) /
                                columns,
                            child: chip,
                          ),
                    ],
                  );
                },
              ),
            ),
          ),
          SliverLayoutBuilder(
            builder: (context, constraints) {
              final useBriefMode =
                  appdata.settings['comicDisplayMode'] == 'brief';
              final cardWidth = SliverGridDelegateWithComics.detailedCardWidth(
                constraints.crossAxisExtent,
              );
              final useClassicLayout =
                  !useBriefMode &&
                  (cardLayoutMode == _LocalCardLayout.classic ||
                      (cardLayoutMode == _LocalCardLayout.auto &&
                          cardWidth > 540));
              return SliverGridComics(
                descriptionBuilder: (c) {
                  final comic = c as LocalComic;
                  final timeText = History.formatTime(comic.createdAt);
                  if (useClassicLayout && comic.descriptionText.isNotEmpty) {
                    return '$timeText\n${comic.descriptionText}';
                  }
                  return timeText;
                },
                descriptionBodyBuilder: useClassicLayout
                    ? null
                    : (c) {
                        final comic = c as LocalComic;
                        return comic.descriptionText.isEmpty
                            ? null
                            : comic.descriptionText;
                      },
                metaTrailingBuilder: useClassicLayout
                    ? null
                    : (c) => _buildLocalMeta(
                        c as LocalComic,
                        (context, source, sizeText) => _CompactLocalMetaRow(
                          left: '',
                          secondary: source,
                          primary: sizeText,
                          expand: false,
                        ),
                      ),
                metaRowBuilder: useClassicLayout
                    ? null
                    : (context, c, timeText, metaStyle) => _buildLocalMeta(
                        c as LocalComic,
                        (context, source, sizeText) => _CompactLocalMetaRow(
                          left: timeText,
                          secondary: source,
                          primary: sizeText,
                          style: metaStyle,
                        ),
                      ),
                itemWrapper: useClassicLayout
                    ? (c, child) => Column(
                        children: [
                          Expanded(child: child),
                          _buildLocalMeta(
                            c as LocalComic,
                            (context, source, sizeText) => Text(
                              source.isEmpty ? sizeText : '$source · $sizeText',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.labelSmall,
                            ),
                          ),
                        ],
                      )
                    : null,
                comics: comics,
                selections: selectedComics,
                onLongPressed: (c, heroID) {
                  setState(() {
                    multiSelectMode = true;
                    selectedComics[c as LocalComic] = true;
                  });
                },
                onTap: (c, heroID) {
                  if (multiSelectMode) {
                    setState(() {
                      if (selectedComics.containsKey(c as LocalComic)) {
                        selectedComics.remove(c);
                      } else {
                        selectedComics[c] = true;
                      }
                      if (selectedComics.isEmpty) {
                        multiSelectMode = false;
                      }
                    });
                  } else {
                    // prevent dirty data
                    var comic = LocalManager().find(
                      c.id,
                      (c as LocalComic).comicType,
                    );
                    if (comic != null) _openComic(comic);
                  }
                },
                menuBuilder: (c) {
                  return [
                    MenuEntry(
                      icon: Icons.drive_file_move_outline,
                      text: 'Move to folder'.tl,
                      onClick: () => _moveComics([c as LocalComic]),
                    ),
                    MenuEntry(
                      icon: Icons.playlist_add_check_outlined,
                      text: 'Rebuild chapter index'.tl,
                      onClick: () => _rebuildChapterIndex([c as LocalComic]),
                    ),
                    MenuEntry(
                      icon: Icons.folder_open,
                      text: "Open Folder".tl,
                      onClick: () {
                        openComicFolder(c as LocalComic);
                      },
                    ),
                    MenuEntry(
                      icon: Icons.delete,
                      text: "Delete".tl,
                      onClick: () {
                        deleteComics([c as LocalComic]).then((value) {
                          if (!mounted) return;
                          if (value && multiSelectMode) {
                            setState(() {
                              multiSelectMode = false;
                              selectedComics.clear();
                            });
                          }
                        });
                      },
                    ),
                    ...exportActions([c as LocalComic]),
                  ];
                },
              );
            },
          ),
        ],
      ),
    );

    return PopScope(
      canPop: !multiSelectMode && !searchMode,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (multiSelectMode) {
          setState(() {
            multiSelectMode = false;
            selectedComics.clear();
          });
        } else if (searchMode) {
          setState(() {
            searchMode = false;
            keyword = "";
            update();
          });
        }
      },
      child: body,
    );
  }

  Future<bool> deleteComics(List<LocalComic> comics) async {
    bool isDeleted = false;
    await showDialog(
      context: App.rootContext,
      builder: (context) {
        bool removeComicFile =
            appdata.settings['deleteLocalComicFiles'] as bool? ?? true;
        bool removeFavoriteAndHistory =
            appdata.settings['deleteLocalComicFavoriteAndHistory'] as bool? ??
            false;
        return StatefulBuilder(
          builder: (context, state) {
            return ContentDialog(
              title: "Delete".tl,
              content: Column(
                children: [
                  CheckboxListTile(
                    title: Text("Remove local favorite and history".tl),
                    value: removeFavoriteAndHistory,
                    onChanged: (v) {
                      state(() {
                        removeFavoriteAndHistory =
                            v ?? !removeFavoriteAndHistory;
                      });
                    },
                  ),
                  CheckboxListTile(
                    title: Text("Also remove files on disk".tl),
                    value: removeComicFile,
                    onChanged: (v) {
                      state(() {
                        removeComicFile = v ?? !removeComicFile;
                      });
                    },
                  ),
                ],
              ),
              actions: [
                if (comics.length == 1 && comics.first.hasChapters)
                  TextButton(
                    child: Text("Delete Chapters".tl),
                    onPressed: () {
                      context.pop();
                      showDeleteChaptersPopWindow(context, comics.first);
                    },
                  ),
                FilledButton(
                  onPressed: () {
                    appdata.settings['deleteLocalComicFiles'] = removeComicFile;
                    appdata.settings['deleteLocalComicFavoriteAndHistory'] =
                        removeFavoriteAndHistory;
                    appdata.saveData();
                    context.pop();
                    LocalManager().batchDeleteComics(
                      comics,
                      removeComicFile,
                      removeFavoriteAndHistory,
                    );
                    isDeleted = true;
                  },
                  child: Text("Confirm".tl),
                ),
              ],
            );
          },
        );
      },
    );
    return isDeleted;
  }

  List<MenuEntry> exportActions(List<LocalComic> comics) {
    return [
      MenuEntry(
        icon: Icons.outbox_outlined,
        text: "Export as cbz".tl,
        onClick: () {
          exportComics(comics, CBZ.export, ".cbz");
        },
      ),
      MenuEntry(
        icon: Icons.picture_as_pdf_outlined,
        text: "Export as pdf".tl,
        onClick: () async {
          exportComics(comics, createPdfFromComicIsolate, ".pdf");
        },
      ),
      MenuEntry(
        icon: Icons.import_contacts_outlined,
        text: "Export as epub".tl,
        onClick: () async {
          exportComics(comics, createEpubWithLocalComic, ".epub");
        },
      ),
    ];
  }

  /// Export using a private staging directory so minimized exports cannot
  /// delete each other's work when a second export is started.
  void exportComics(
    List<LocalComic> comics,
    ExportComicFunc export,
    String ext,
  ) async {
    comics = List.of(comics);
    if (comics.isEmpty) return;
    var current = 0;
    var cancelled = false;
    Directory? staging;
    final controller = showLoadingDialog(
      context,
      allowBackground: true,
      message: "${"Exporting".tl} 0/${comics.length}",
      withProgress: comics.length > 1,
      onCancel: () => cancelled = true,
    );
    try {
      await TempCleanup.runWithActiveTask(TempTaskKind.exportComic, () async {
        staging = await Directory(App.cachePath).createTemp('comics-export-');
        final output = await Directory('${staging!.path}/items').create();
        final usedNames = <String>{};
        var fileName = '';
        for (final comic in comics) {
          if (cancelled) return;
          fileName = FilePath.join(
            output.path,
            deduplicatedExportFileName(
              title: comic.title,
              ext: ext,
              usedNames: usedNames,
            ),
          );
          await export(comic, fileName);
          current++;
          controller.setMessage("${"Exporting".tl} $current/${comics.length}");
          controller.setProgress(current / comics.length);
        }
        if (cancelled) return;
        if (comics.length == 1) {
          await saveFile(file: File(fileName), filename: File(fileName).name);
        } else {
          controller.setProgress(null);
          controller.setMessage('Compressing'.tl);
          final archive = File('${staging!.path}/comics_export.zip');
          await ZipFile.compressFolderAsync(output.path, archive.path);
          if (cancelled) return;
          await saveFile(file: archive, filename: 'comics_export.zip');
        }
      });
    } catch (error, stack) {
      controller.fail(error);
      Log.error('Export Comics', error, stack);
      if (mounted) context.showMessage(message: formatUserError(error));
    } finally {
      await staging?.deleteIgnoreError(recursive: true);
      controller.close();
    }
  }

  Widget _buildLocalMeta(
    LocalComic comic,
    Widget Function(BuildContext context, String source, String sizeText)
    builder,
  ) {
    final source = _localComicSourceLabel(comic);
    return FutureBuilder<int>(
      future: _sizeFutureFor(comic),
      builder: (context, snapshot) =>
          builder(context, source, _formatSizeSnapshot(snapshot)),
    );
  }

  String _localComicSourceLabel(LocalComic comic) =>
      comic.comicType.comicSource?.name ??
      (comic.comicType == ComicType.local
          ? 'Local'.tl
          : (!ComicSourceManager().isReady ||
                    isUnknownSourceKey(comic.sourceKey)
                ? ''
                : comic.sourceKey));

  String _formatSizeSnapshot(AsyncSnapshot<int> snapshot) => snapshot.hasData
      ? bytesToReadableString(snapshot.data!)
      : snapshot.hasError
      ? "Unavailable".tl
      : "…";
}

/// Renders optional [left] text alongside `secondary · primary`, prioritizing
/// full [primary] width first, then [left], then [secondary]. Drops the
/// separator when [secondary] has no meaningful room.
class _CompactLocalMetaRow extends StatelessWidget {
  const _CompactLocalMetaRow({
    required this.left,
    required this.secondary,
    required this.primary,
    this.style,
    this.expand = true,
  });

  final String left;
  final String secondary;
  final String primary;
  final TextStyle? style;
  final bool expand;

  Widget _buildSpacedRow(String trailing, TextStyle effectiveStyle) {
    return Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (left.isNotEmpty)
          Text(left, style: effectiveStyle, maxLines: 1, softWrap: false),
        if (expand) const Spacer(),
        if (!expand && left.isNotEmpty) const SizedBox(width: 6),
        Text(
          trailing,
          style: effectiveStyle,
          maxLines: 1,
          softWrap: false,
          textAlign: TextAlign.right,
        ),
      ],
    );
  }

  double _measureWidth(
    String text,
    TextStyle effectiveStyle,
    TextDirection textDirection,
    TextScaler textScaler,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: effectiveStyle),
      maxLines: 1,
      textDirection: textDirection,
      textScaler: textScaler,
    );
    try {
      painter.layout();
      return painter.width.ceilToDouble();
    } finally {
      painter.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final effectiveStyle = DefaultTextStyle.of(context).style.merge(style);
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final fullTrailing = secondary.isEmpty ? primary : '$secondary · $primary';

    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedWidth) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (left.isNotEmpty) ...[
                Text(left, style: effectiveStyle, maxLines: 1, softWrap: false),
                const SizedBox(width: 6),
              ],
              Text(
                fullTrailing,
                style: effectiveStyle,
                maxLines: 1,
                softWrap: false,
              ),
            ],
          );
        }

        final maxWidth = constraints.maxWidth;
        final gap = (left.isEmpty || maxWidth < 6.0) ? 0.0 : 6.0;
        final leftW = left.isEmpty
            ? 0.0
            : _measureWidth(left, effectiveStyle, textDirection, textScaler);
        final primaryW = _measureWidth(
          primary,
          effectiveStyle,
          textDirection,
          textScaler,
        );
        final sepW = secondary.isEmpty
            ? 0.0
            : _measureWidth(' · ', effectiveStyle, textDirection, textScaler);
        final secondaryW = secondary.isEmpty
            ? 0.0
            : _measureWidth(
                secondary,
                effectiveStyle,
                textDirection,
                textScaler,
              );
        final fullTrailingW = secondary.isEmpty
            ? primaryW
            : secondaryW + sepW + primaryW;

        // 1. Everything fits with full timestamp, source, and size.
        if (leftW + gap + fullTrailingW <= maxWidth) {
          return _buildSpacedRow(fullTrailing, effectiveStyle);
        }

        // 2. Timestamp + full size fit; ellipsize source or drop separator.
        if (leftW + gap + primaryW <= maxWidth) {
          final availForSec = maxWidth - leftW - gap - primaryW - sepW;
          if (secondary.isNotEmpty && availForSec >= 12.0) {
            final trailing = Row(
              mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Flexible(
                  child: Text(
                    secondary,
                    style: effectiveStyle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    softWrap: false,
                  ),
                ),
                Text(
                  ' · $primary',
                  style: effectiveStyle,
                  maxLines: 1,
                  softWrap: false,
                ),
              ],
            );
            return Row(
              mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (left.isNotEmpty) ...[
                  Text(
                    left,
                    style: effectiveStyle,
                    maxLines: 1,
                    softWrap: false,
                  ),
                  SizedBox(width: gap),
                ],
                expand ? Expanded(child: trailing) : Flexible(child: trailing),
              ],
            );
          }
          return _buildSpacedRow(primary, effectiveStyle);
        }

        // 3. Tight width / large font: prioritize full size, compress timestamp.
        if (primaryW + gap <= maxWidth) {
          final leftMax = maxWidth - gap - primaryW;
          if (left.isNotEmpty && leftMax >= 12.0) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(
                    left,
                    style: effectiveStyle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    softWrap: false,
                  ),
                ),
                SizedBox(width: gap),
                Text(
                  primary,
                  style: effectiveStyle,
                  maxLines: 1,
                  softWrap: false,
                ),
              ],
            );
          }
        }

        return Align(
          alignment: Alignment.centerRight,
          widthFactor: expand ? null : 1.0,
          child: Text(
            primary,
            style: effectiveStyle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            softWrap: false,
          ),
        );
      },
    );
  }
}

@visibleForTesting
String deduplicatedExportFileName({
  required String title,
  required String ext,
  required Set<String> usedNames,
}) {
  final base = sanitizeFileName(title, maxLength: 100);
  var candidate = '$base$ext';
  var counter = 2;
  // Track case-insensitively so exports stay collision-free on Windows/macOS.
  while (!usedNames.add(candidate.toLowerCase())) {
    final suffix = ' ($counter)';
    final trimmedBase = base.length + suffix.length > 100
        ? sanitizeFileName(title, maxLength: 100 - suffix.length)
        : base;
    candidate = '$trimmedBase$suffix$ext';
    counter++;
  }
  return candidate;
}

typedef ExportComicFunc = Future<File> Function(
  LocalComic comic,
  String outFilePath,
);

/// Opens the folder containing the comic in the system file explorer
Future<void> openComicFolder(LocalComic comic) async {
  try {
    final folderPath = comic.baseDir;

    if (App.isWindows) {
      await Process.run('explorer', [folderPath]);
    } else if (App.isMacOS) {
      await Process.run('open', [folderPath]);
    } else if (App.isLinux) {
      // Try different file managers commonly found on Linux
      try {
        await Process.run('xdg-open', [folderPath]);
      } catch (e) {
        // Fallback to other common file managers
        try {
          await Process.run('nautilus', [folderPath]);
        } catch (e) {
          try {
            await Process.run('dolphin', [folderPath]);
          } catch (e) {
            try {
              await Process.run('thunar', [folderPath]);
            } catch (e) {
              // Last resort: use the URL launcher with file:// protocol
              await launchUrlString('file://$folderPath');
            }
          }
        }
      }
    } else {
      // For mobile platforms, use the URL launcher with file:// protocol
      await launchUrlString('file://$folderPath');
    }
  } catch (e, s) {
    Log.error("Open Folder", "Failed to open comic folder: $e", s);
    // Show error message to user
    if (App.rootContext.mounted) {
      App.rootContext.showMessage(message: "${'Failed to open folder'.tl}: $e");
    }
  }
}

void showDeleteChaptersPopWindow(BuildContext context, LocalComic comic) {
  var chapters = <String>[];

  showPopUpWidget(
    context,
    PopUpWidgetScaffold(
      title: "Delete Chapters".tl,
      body: StatefulBuilder(
        builder: (context, setState) {
          return Column(
            children: [
              Expanded(
                child: ListView.builder(
                  itemCount: comic.downloadedChapters.length,
                  itemBuilder: (context, index) {
                    var id = comic.downloadedChapters[index];
                    var chapter = comic.chapters?[id] ?? "Unknown Chapter";
                    return CheckboxListTile(
                      title: Text(chapter),
                      value: chapters.contains(id),
                      onChanged: (v) {
                        setState(() {
                          if (v == true) {
                            chapters.add(id);
                          } else {
                            chapters.remove(id);
                          }
                        });
                      },
                    );
                  },
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  8,
                  8,
                  8,
                  8 + MediaQuery.of(context).padding.bottom,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FilledButton(
                      onPressed: () {
                        final toDelete = List<String>.from(chapters);
                        if (toDelete.isNotEmpty) {
                          Future.delayed(const Duration(milliseconds: 200), () {
                            LocalManager().deleteComicChapters(comic, toDelete);
                          });
                        }
                        if (context.mounted) {
                          Navigator.of(context).pop();
                        }
                      },
                      child: Text("Submit".tl),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
