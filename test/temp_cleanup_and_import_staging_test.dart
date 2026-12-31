import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/background_tasks.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/utils/import_comic.dart';
import 'package:venera/utils/temp_cleanup.dart';

import 'support/test_translations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(ensureTestTranslations);

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('temp_cleanup_test_');
    App.dataPath = '${tempDir.path}/data';
    App.cachePath = '${tempDir.path}/cache';
    Directory(App.dataPath).createSync(recursive: true);
    Directory(App.cachePath).createSync(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => App.dataPath,
        );
    final local = LocalManager();
    local.close();
    await local.init();
    final history = HistoryManager();
    history.close();
    await history.init();
    final fav = LocalFavoritesManager();
    fav.close();
    await fav.init();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    LocalManager().close();
    HistoryManager().close();
    LocalFavoritesManager().close();
    BackgroundTasks.instance.clearFinished();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('sweepOnStartup removes only crashed import staging dirs', () async {
    final cache = App.cachePath;
    final local = LocalManager().path;

    final cbzTemp = Directory('$cache/cbz_import_1')..createSync();
    final pdfTemp = Directory('$cache/pdf_import_2')..createSync();
    final pdfOutTemp = Directory('$cache/pdf_out_3')..createSync();
    final updates = Directory('$cache/updates')..createSync();
    final restore = Directory('$cache/restore_123')..createSync();
    final favCache = Directory('$cache/image_favorites')..createSync();
    final stagingLocal = Directory('$local/${LocalManager.importStagingPrefix}1')
      ..createSync();
    final userLocal = Directory('$local/UserComic')..createSync();

    File('${cbzTemp.path}/a.bin').writeAsBytesSync([1, 2, 3]);
    File('${stagingLocal.path}/cover.jpg').writeAsBytesSync([4, 5]);
    File('${updates.path}/app.apk').writeAsBytesSync([9]);
    File('${restore.path}/history.db').writeAsBytesSync([9]);
    File('${favCache.path}/keep').writeAsBytesSync([9]);
    File('${userLocal.path}/1.jpg').writeAsBytesSync([9]);

    final result = await TempCleanup.sweepOnStartup();
    expect(result.deletedCount, 4);
    expect(cbzTemp.existsSync(), isFalse);
    expect(pdfTemp.existsSync(), isFalse);
    expect(pdfOutTemp.existsSync(), isFalse);
    expect(stagingLocal.existsSync(), isFalse);
    expect(updates.existsSync(), isTrue);
    expect(restore.existsSync(), isTrue);
    expect(favCache.existsSync(), isTrue);
    expect(userLocal.existsSync(), isTrue);
  });

  test('sweepOnStartup skips while an import task is active', () async {
    final cbzTemp = Directory('${App.cachePath}/cbz_import_active')..createSync();
    final stagingLocal = Directory(
      '${LocalManager().path}/${LocalManager.importStagingPrefix}active',
    )..createSync();

    await TempCleanup.runWithActiveTask(TempTaskKind.importComic, () async {
      final result = await TempCleanup.sweepOnStartup();
      expect(result.deletedCount, 0);
    });

    expect(cbzTemp.existsSync(), isTrue);
    expect(stagingLocal.existsSync(), isTrue);
  });

  test('scan classifies categories safely and skips active/protected dirs', () async {
    final cache = App.cachePath;
    final local = LocalManager().path;

    // Registered comic must never appear.
    final registeredDir = Directory('$local/Registered')..createSync();
    File('${registeredDir.path}/cover.jpg').writeAsBytesSync([1, 2, 3]);
    LocalManager().add(
      LocalComic(
        id: '1',
        title: 'Registered',
        subtitle: '',
        tags: const [],
        directory: 'Registered',
        chapters: null,
        cover: 'cover.jpg',
        comicType: ComicType.local,
        downloadedChapters: const [],
        createdAt: DateTime.now(),
      ),
      '1',
    );

    // Abandoned download (.venera_download.json) is left to its own dialog.
    final dlDir = Directory('$local/AbandonedDl')..createSync();
    File('${dlDir.path}/.venera_download.json').writeAsStringSync('{}');

    final staging = Directory('$local/${LocalManager.importStagingPrefix}9')
      ..createSync();
    File('${staging.path}/1.jpg').writeAsBytesSync([1]);

    final unregistered = Directory('$local/OrphanFolder')..createSync();
    File('${unregistered.path}/1.jpg').writeAsBytesSync([1, 2]);

    Directory('$cache/updates').createSync();
    final exportTemp = Directory('$cache/comics-export-abc')..createSync();
    File('${exportTemp.path}/x.cbz').writeAsBytesSync([1, 2, 3, 4]);
    final restore = Directory('$cache/restore_456')..createSync();
    File('${restore.path}/appdata.json').writeAsStringSync('{}');

    // Orphan image_favorites file vs referenced file.
    final favDir = Directory('$cache/image_favorites')..createSync();
    final validKey = 'ImageFavorites img1@local@1@0';
    final validName = TempCleanup.imageFavoriteCacheFileName(validKey);
    File('${favDir.path}/$validName').writeAsBytesSync([1, 2]);
    File('${favDir.path}/deadbeef').writeAsBytesSync([1, 2, 3]);
    ImageFavoriteManager().addOrUpdateOrDelete(
      ImageFavoritesComic(
        '1',
        [
          ImageFavoritesEp('0', 1, [
            ImageFavorite(1, 'img1', false, '0', '1', 1, 'local', 'ep'),
          ], 'ep', 1),
        ],
        'Fav',
        'local',
        const [],
        const [],
        DateTime.now(),
        '',
        const {},
        '',
        1,
      ),
    );

    // Active export should skip comics-export-abc.
    final reportDuringExport = await TempCleanup.runWithActiveTask(
      TempTaskKind.exportComic,
      () => TempCleanup.scan(),
    );
    expect(
      reportDuringExport
          .byCategory(TempCleanupCategory.tempCache)
          .map((e) => e.name),
      isNot(contains('comics-export-abc')),
    );
    expect(reportDuringExport.skippedLabels, contains('updates'));
    expect(reportDuringExport.skippedLabels, contains('comics-export-abc'));

    // Active dataOp should protect both restore_* and *.venera files.
    final veneraBackup = File('$cache/12345.venera')..writeAsBytesSync([7, 8]);
    final reportDuringDataOp = await TempCleanup.runWithActiveTask(
      TempTaskKind.dataOp,
      () => TempCleanup.scan(),
    );
    expect(reportDuringDataOp.skippedLabels, contains('restore_456'));
    expect(reportDuringDataOp.skippedLabels, contains('12345.venera'));
    final cleanDuringDataOp = await TempCleanup.runWithActiveTask(
      TempTaskKind.dataOp,
      () => TempCleanup.clean([
        TempCleanupItem(
          path: restore.path,
          name: 'restore_456',
          category: TempCleanupCategory.restoreBackups,
          sizeBytes: 2,
          fileCount: 1,
          isDirectory: true,
          safeByDefault: false,
        ),
        TempCleanupItem(
          path: veneraBackup.path,
          name: '12345.venera',
          category: TempCleanupCategory.tempCache,
          sizeBytes: 2,
          fileCount: 1,
          isDirectory: false,
          safeByDefault: true,
        ),
      ]),
    );
    expect(cleanDuringDataOp.skippedActiveCount, 2);
    expect(restore.existsSync(), isTrue);
    expect(veneraBackup.existsSync(), isTrue);
    veneraBackup.deleteSync();

    final report = await TempCleanup.scan();
    expect(
      report.byCategory(TempCleanupCategory.importStaging).map((e) => e.name),
      ['${LocalManager.importStagingPrefix}9'],
    );
    expect(
      report.byCategory(TempCleanupCategory.tempCache).map((e) => e.name),
      ['comics-export-abc'],
    );
    expect(
      report
          .byCategory(TempCleanupCategory.orphanImageFavorites)
          .map((e) => e.name),
      ['image_favorites/deadbeef'],
    );
    final restoreItems = report.byCategory(TempCleanupCategory.restoreBackups);
    expect(restoreItems.length, 1);
    expect(restoreItems.single.safeByDefault, isFalse);

    final unregItems =
        report.byCategory(TempCleanupCategory.unregisteredLocalDirs);
    expect(unregItems.map((e) => e.name), ['OrphanFolder']);
    expect(unregItems.single.safeByDefault, isFalse);

    // Cleaning only safeByDefault items keeps restore_* and unregistered dirs.
    final safeItems = report.items.where((e) => e.safeByDefault).toList();
    final cleanRes = await TempCleanup.clean(safeItems);
    expect(cleanRes.deletedCount, 3);
    expect(staging.existsSync(), isFalse);
    expect(exportTemp.existsSync(), isFalse);
    expect(File('${favDir.path}/deadbeef').existsSync(), isFalse);
    expect(File('${favDir.path}/$validName').existsSync(), isTrue);
    expect(restore.existsSync(), isTrue);
    expect(unregistered.existsSync(), isTrue);
    expect(registeredDir.existsSync(), isTrue);
  });

  test('LocalManager.refresh skips import staging directories', () async {
    final local = LocalManager().path;
    final staging = Directory('$local/${LocalManager.importStagingPrefix}wip')
      ..createSync();
    File('${staging.path}/cover.jpg').writeAsBytesSync([1, 2, 3]);
    File('${staging.path}/1.jpg').writeAsBytesSync([1, 2, 3]);

    final res = await LocalManager().refresh();
    expect(res.discovered, 0);
    expect(LocalManager().getComics(LocalSortType.name), isEmpty);
  });

  test('commitStagedComic rollback restores replaced directory', () async {
    final local = LocalManager().path;
    final existing = Directory('$local/SameName')..createSync();
    File('${existing.path}/old.txt').writeAsStringSync('old');

    final stagedPath = TempCleanup.allocateStagingDirPath(local, 0);
    Directory(stagedPath).createSync();
    File('$stagedPath/new.txt').writeAsStringSync('new');

    final staged = StagedImportComic(
      comic: LocalComic(
        id: '1',
        title: 'SameName',
        subtitle: '',
        tags: const [],
        directory: 'SameName',
        chapters: null,
        cover: 'new.txt',
        comicType: ComicType.local,
        downloadedChapters: const [],
        createdAt: DateTime.now(),
      ),
      stagedDirPath: stagedPath,
      targetDirName: 'SameName',
      requiresRename: true,
    );

    final committed = await TempCleanup.commitStagedComic(
      staged,
      replaceExisting: true,
    );
    expect(File('$local/SameName/new.txt').existsSync(), isTrue);
    expect(committed.backupPath, isNotNull);

    // Finalizing must preserve the pre-existing backup directory on disk
    // and keep the import backup marker file in place.
    await committed.finalize();
    expect(Directory(committed.backupPath!).existsSync(), isTrue);
    expect(File('${committed.backupPath!}/old.txt').existsSync(), isTrue);
    expect(
      File(
        '${committed.backupPath!}/${LocalManager.importBackupMarkerFileName}',
      ).existsSync(),
      isTrue,
    );

    await committed.rollback();
    expect(File('$local/SameName/old.txt').existsSync(), isTrue);
    expect(File('$local/SameName/new.txt').existsSync(), isFalse);
    expect(
      File(
        '$local/SameName/${LocalManager.importBackupMarkerFileName}',
      ).existsSync(),
      isFalse,
    );
    expect(Directory(committed.backupPath!).existsSync(), isFalse);
  });

  test(
    'scan classifies marker-tagged and legacy import backup dirs separately from unregistered dirs',
    () async {
      final local = LocalManager().path;

      // Active sibling comic directory.
      final activeDir = Directory('$local/SeriesA')..createSync();
      File('${activeDir.path}/1.jpg').writeAsBytesSync([1]);
      await LocalManager().add(
        LocalComic(
          id: '10',
          title: 'SeriesA',
          subtitle: '',
          tags: const [],
          directory: 'SeriesA',
          chapters: null,
          cover: '1.jpg',
          comicType: ComicType.local,
          downloadedChapters: const [],
          createdAt: DateTime.now(),
        ),
        '10',
      );

      // Marker-tagged backup even with no matching sibling.
      final markedBackup = Directory('$local/DetachedBackup')..createSync();
      File(
        '${markedBackup.path}/${LocalManager.importBackupMarkerFileName}',
      ).writeAsStringSync('');
      File('${markedBackup.path}/old.jpg').writeAsBytesSync([2]);

      // Legacy *_old and suffixed *_old(1) backups with matching sibling.
      final legacyBackup = Directory('$local/SeriesA_old')..createSync();
      File('${legacyBackup.path}/old.jpg').writeAsBytesSync([3]);
      final suffixedBackup = Directory('$local/SeriesA_old(1)')..createSync();
      File('${suffixedBackup.path}/old.jpg').writeAsBytesSync([4]);

      // Unrelated *_old folder with no matching sibling stays unregistered.
      final soloOld = Directory('$local/Solo_old')..createSync();
      File('${soloOld.path}/1.jpg').writeAsBytesSync([5]);

      final report = await TempCleanup.scan();
      final backupItems = report.byCategory(TempCleanupCategory.importBackups);
      final unregisteredItems = report.byCategory(
        TempCleanupCategory.unregisteredLocalDirs,
      );

      expect(
        backupItems.map((e) => e.name).toSet(),
        {'DetachedBackup', 'SeriesA_old', 'SeriesA_old(1)'},
      );
      expect(backupItems.every((e) => !e.safeByDefault), isTrue);
      expect(unregisteredItems.map((e) => e.name).toSet(), {'Solo_old'});
    },
  );

  test('imageFavoriteCacheFileName uses codeUnits to match provider', () {
    const key = 'ImageFavorites 封面@local@1@0';
    expect(
      TempCleanup.imageFavoriteCacheFileName(key),
      md5.convert(key.codeUnits).toString(),
    );
  });

  testWidgets(
    'registerComics keeps already-registered staged comic on mid-batch cancel and avoids empty folder',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          home: const Scaffold(body: SizedBox()),
        ),
      );
      await tester.pump();

      final local = LocalManager().path;
      final stagedPath1 = TempCleanup.allocateStagingDirPath(local, 1);
      final stagedPath2 = TempCleanup.allocateStagingDirPath(local, 2);
      Directory(stagedPath1).createSync();
      Directory(stagedPath2).createSync();
      File('$stagedPath1/cover.jpg').writeAsBytesSync([1]);
      File('$stagedPath2/cover.jpg').writeAsBytesSync([2]);

      final comic1 = LocalComic(
        id: '0',
        title: 'Comic One',
        subtitle: '',
        tags: const [],
        directory: 'Comic One',
        chapters: null,
        cover: 'cover.jpg',
        comicType: ComicType.local,
        downloadedChapters: const [],
        createdAt: DateTime.now(),
      );
      final comic2 = LocalComic(
        id: '0',
        title: 'Comic Two',
        subtitle: '',
        tags: const [],
        directory: 'Comic Two',
        chapters: null,
        cover: 'cover.jpg',
        comicType: ComicType.local,
        downloadedChapters: const [],
        createdAt: DateTime.now(),
      );

      final staged1 = StagedImportComic(
        comic: comic1,
        stagedDirPath: stagedPath1,
        targetDirName: 'Comic One',
      );
      final staged2 = StagedImportComic(
        comic: comic2,
        stagedDirPath: stagedPath2,
        targetDirName: 'Comic Two',
      );

      var registeredCount = 0;
      final committedDirs = <String>{};
      final ok = await tester.runAsync(
        () => const ImportComic().registerComics(
          {
            'DeferredFolder': [comic1, comic2],
          },
          false,
          stagedByDir: {
            p.canonicalize(comic1.baseDir): staged1,
            p.canonicalize(comic2.baseDir): staged2,
          },
          onComicRegistered: (dir) {
            registeredCount++;
            committedDirs.add(dir);
          },
          // Cancel right after the first comic has been registered.
          isCancelled: () => registeredCount >= 1,
        ),
      );
      await tester.pump();

      // Caller cleanup mirrors _multiplePdf finally block.
      await tester.runAsync(
        () => TempCleanup.cleanupUncommittedStaged(
          [staged1, staged2],
          committedCanonicalDirs: committedDirs,
        ),
      );

      expect(ok, isFalse);
      expect(LocalManager().findByName('Comic One'), isNotNull);
      expect(Directory('$local/Comic One').existsSync(), isTrue);
      expect(LocalManager().findByName('Comic Two'), isNull);
      expect(Directory('$local/Comic Two').existsSync(), isFalse);
      expect(Directory(stagedPath2).existsSync(), isFalse);
      expect(LocalFavoritesManager().existsFolder('DeferredFolder'), isTrue);

      // Pure cancel before any registration must not create empty folder.
      final okEmpty = await tester.runAsync(
        () => const ImportComic().registerComics(
          {
            'NeverCreatedFolder': [comic2],
          },
          false,
          isCancelled: () => true,
        ),
      );
      await tester.pump();
      expect(okEmpty, isFalse);
      expect(
        LocalFavoritesManager().existsFolder('NeverCreatedFolder'),
        isFalse,
      );
    },
  );
}
