import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/utils/cbz.dart';
import 'package:venera/utils/data.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/epub.dart';
import 'package:venera/utils/import_comic.dart';
import 'package:venera/utils/io.dart' as app_io;
import 'package:venera/utils/image.dart' as app_image;
import 'package:venera/utils/pdf.dart';
import 'package:venera/utils/temp_cleanup.dart';
import 'package:xml/xml.dart';

import 'support/test_translations.dart';

void main() {
  late Directory sharedTempRoot;

  setUpAll(() async {
    sharedTempRoot = await Directory.systemTemp.createTemp('utils-p1-root-');
    App.dataPath = sharedTempRoot.path;
    App.cachePath = '${sharedTempRoot.path}/cache';
    Directory(App.cachePath).createSync(recursive: true);
  });

  tearDownAll(() async {
    if (sharedTempRoot.existsSync()) {
      await sharedTempRoot.delete(recursive: true);
    }
  });

  group('import_comic P1 fixes', () {
    test('parseEhViewerCategoryTags handles valid and out-of-range values', () {
      expect(parseEhViewerCategoryTags(1), ['MISC']);
      expect(parseEhViewerCategoryTags(2), ['DOUJINSHI']);
      expect(parseEhViewerCategoryTags(512), ['WESTERN']);
      expect(parseEhViewerCategoryTags(0), isEmpty);
      expect(parseEhViewerCategoryTags(-4), isEmpty);
      expect(parseEhViewerCategoryTags(1024), isEmpty);
      expect(parseEhViewerCategoryTags(1 << 20), isEmpty);
      expect(parseEhViewerCategoryTags(null), isEmpty);
      expect(parseEhViewerCategoryTags('invalid'), isEmpty);
    });

    test(
      'allocateUniqueImportDirName deduplicates intra-batch and existing dirs',
      () async {
        final root = await Directory.systemTemp.createTemp('import-dedup-');
        try {
          Directory('${root.path}/SameName').createSync();
          final used = <String>{};

          final first = allocateUniqueImportDirName(
            root.path,
            'SameName',
            used,
          );
          final second = allocateUniqueImportDirName(
            root.path,
            'SameName',
            used,
          );
          final third = allocateUniqueImportDirName(
            root.path,
            'samename',
            used,
          );

          expect(first, 'SameName(1)');
          expect(second, 'SameName(2)');
          expect(third, 'samename(3)');
          expect(
            used,
            containsAll([
              'samename',
              'samename(1)',
              'samename(2)',
              'samename(3)',
            ]),
          );

          final longName = 'a' * 255;
          final long1 = allocateUniqueImportDirName(root.path, longName, used);
          final long2 = allocateUniqueImportDirName(root.path, longName, used);
          expect(long1, isNot(long2));
          expect(utf8.encode(long2).length, lessThanOrEqualTo(255));
        } finally {
          await root.delete(recursive: true);
        }
      },
    );
  });

  group('data.dart P1 fixes', () {
    test('parsePicaTags handles null, empty, and non-string inputs', () {
      expect(parsePicaTags(null), isEmpty);
      expect(parsePicaTags(''), isEmpty);
      expect(parsePicaTags(123), isEmpty);
      expect(parsePicaTags('tag1,,tag2,'), ['tag1', 'tag2']);
    });

    test('parsePicaImageFavoriteId validates separator and preserves hyphens', () {
      expect(parsePicaImageFavoriteId(null), isNull);
      expect(parsePicaImageFavoriteId(42), isNull);
      expect(parsePicaImageFavoriteId('nosplit'), isNull);
      expect(parsePicaImageFavoriteId('-leading'), isNull);
      expect(parsePicaImageFavoriteId('trailing-'), isNull);
      expect(
        parsePicaImageFavoriteId('picacg-12345'),
        (sourceKey: 'picacg', id: '12345'),
      );
      expect(
        parsePicaImageFavoriteId('jm-abc-123'),
        (sourceKey: 'jm', id: 'abc-123'),
      );
    });

    test(
      'exportAppData overrides dataVersion in snapshot without mutating local appdata',
      () async {
        final root = await Directory.systemTemp.createTemp('export-ver-');
        final prevData = App.dataPath;
        final prevCache = App.cachePath;
        final prevVersion = appdata.settings['dataVersion'];
        try {
          App.dataPath = root.path;
          App.cachePath = '${root.path}/cache';
          Directory(App.cachePath).createSync();
          for (final name in ['history.db', 'local_favorite.db']) {
            sqlite3.open('${root.path}/$name').dispose();
          }
          appdata.settings['dataVersion'] = 10;
          final zipFile = await exportAppData(true, false, 11);
          try {
            expect(appdata.settings['dataVersion'], 10);
            final localJson = jsonDecode(
              File('${root.path}/appdata.json').readAsStringSync(),
            ) as Map<String, dynamic>;
            expect((localJson['settings'] as Map)['dataVersion'], 10);

            final archive = ZipDecoder().decodeBytes(
              await zipFile.readAsBytes(),
            );
            final snapJson = jsonDecode(
              utf8.decode(archive.find('appdata.json')!.readBytes()!),
            ) as Map<String, dynamic>;
            expect((snapJson['settings'] as Map)['dataVersion'], 11);
          } finally {
            await zipFile.delete();
          }
        } finally {
          App.dataPath = prevData;
          App.cachePath = prevCache;
          appdata.settings['dataVersion'] = prevVersion;
          await root.delete(recursive: true);
        }
      },
    );
  });

  group('epub.dart P1 fixes', () {
    test(
      'preserves duplicate chapter titles, stores mimetype first uncompressed, and sanitizes dotless extensions',
      () async {
        final root = await Directory.systemTemp.createTemp('epub-p1-');
        try {
          final imgBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]);
          final dotless = File('${root.path}/page_without_ext')
            ..writeAsBytesSync(imgBytes);
          final outPath = '${root.path}/out.epub';

          final output = await createEpubComicFromEntries(
            title: 'Book & Title',
            author: 'Author',
            cover: app_io.File(dotless.path),
            chapters: [
              (title: 'Extra', images: [app_io.File(dotless.path)]),
              (title: 'Extra', images: [app_io.File(dotless.path)]),
            ],
            cacheDir: root.path,
            outFilePath: outPath,
          );

          final archive = ZipDecoder().decodeBytes(await output.readAsBytes());
          expect(archive.files.first.name, 'mimetype');
          expect(archive.files.first.compression, CompressionType.none);
          expect(
            utf8.decode(archive.files.first.readBytes()!),
            'application/epub+zip',
          );

          final opf = XmlDocument.parse(
            utf8.decode(archive.find('content.opf')!.readBytes()!),
          );
          final spineItems = opf.findAllElements('itemref').toList();
          expect(spineItems, hasLength(2));

          final manifestItems = opf.findAllElements('item').toList();
          for (final item in manifestItems) {
            final href = item.getAttribute('href')!;
            expect(href, isNot(contains(root.path)));
            expect(archive.find(href), isNotNull);
          }

          final ncx = XmlDocument.parse(
            utf8.decode(archive.find('toc.ncx')!.readBytes()!),
          );
          expect(ncx.findAllElements('navPoint'), hasLength(2));
        } finally {
          await root.delete(recursive: true);
        }
      },
    );

    test('preserves previous output file when EPUB export fails', () async {
      final root = await Directory.systemTemp.createTemp('epub-fail-');
      try {
        final outPath = '${root.path}/existing.epub';
        File(outPath).writeAsStringSync('previous-epub');
        final missing = app_io.File('${root.path}/missing.jpg');

        await expectLater(
          createEpubComicFromEntries(
            title: 'Fail',
            author: '',
            cover: missing,
            chapters: const [],
            cacheDir: root.path,
            outFilePath: outPath,
          ),
          throwsA(anything),
        );

        expect(File(outPath).readAsStringSync(), 'previous-epub');
      } finally {
        await root.delete(recursive: true);
      }
    });
  });

  group('pdf.dart P1 fixes', () {
    test('PdfGenerator strips file:// prefix and rejects zero-sized images', () async {
      final root = await Directory.systemTemp.createTemp('pdf-p1-');
      try {
        final imgFile = File('${root.path}/001.png')
          ..writeAsBytesSync([1, 2, 3, 4]);
        final outPath = '${root.path}/out.pdf';

        final generator = PdfGenerator(
          title: 'Test PDF',
          author: 'Author',
          imagePaths: ['file://${imgFile.path}'],
          outputPath: outPath,
          decodeImage: (_) async => app_image.Image.empty(2, 2),
        );
        await generator.generate();
        expect(File(outPath).existsSync(), isTrue);
        expect(File(outPath).lengthSync(), greaterThan(0));

        final zeroGenerator = PdfGenerator(
          title: 'Bad PDF',
          author: '',
          imagePaths: [imgFile.path],
          outputPath: '${root.path}/bad.pdf',
          decodeImage: (_) async => app_image.Image.empty(0, 0),
        );
        await expectLater(zeroGenerator.generate(), throwsStateError);
      } finally {
        await root.delete(recursive: true);
      }
    });

    test('createPdfFromComicIsolate reports errors instead of hanging', () async {
      final root = await Directory.systemTemp.createTemp('pdf-iso-err-');
      final prevData = App.dataPath;
      final prevCache = App.cachePath;
      try {
        App.dataPath = root.path;
        App.cachePath = '${root.path}/cache';
        Directory(App.cachePath).createSync();
        LocalManager().path = '${root.path}/local';
        Directory(LocalManager().path).createSync();

        final missingComic = LocalComic(
          id: 'missing',
          title: 'Missing',
          subtitle: '',
          tags: const [],
          directory: '${root.path}/does_not_exist',
          chapters: null,
          cover: 'cover.jpg',
          comicType: ComicType.local,
          downloadedChapters: const [],
          createdAt: DateTime.now(),
        );

        await expectLater(
          createPdfFromComicIsolate(
            missingComic,
            '${root.path}/missing.pdf',
          ).timeout(const Duration(seconds: 5)),
          throwsA(anything),
        );
      } finally {
        App.dataPath = prevData;
        App.cachePath = prevCache;
        await root.delete(recursive: true);
      }
    });
  });

  group('cbz.dart P1 fixes', () {
    test('CBZ.export cleans temp dir and preserves existing file on failure', () async {
      final root = await Directory.systemTemp.createTemp('cbz-p1-');
      final prevData = App.dataPath;
      final prevCache = App.cachePath;
      try {
        App.dataPath = root.path;
        App.cachePath = '${root.path}/cache';
        Directory(App.cachePath).createSync();
        LocalManager().path = '${root.path}/local';
        Directory(LocalManager().path).createSync();

        final outPath = '${root.path}/existing.cbz';
        File(outPath).writeAsStringSync('previous-cbz');

        final missingComic = LocalComic(
          id: 'missing_cbz',
          title: 'Missing CBZ',
          subtitle: '',
          tags: const [],
          directory: '${root.path}/no_such_dir',
          chapters: null,
          cover: 'cover.jpg',
          comicType: ComicType.local,
          downloadedChapters: const [],
          createdAt: DateTime.now(),
        );

        await expectLater(
          CBZ.export(missingComic, outPath),
          throwsA(anything),
        );

        expect(File(outPath).readAsStringSync(), 'previous-cbz');
        expect(
          Directory(App.cachePath)
              .listSync()
              .where((e) => e.path.contains('cbz_export_')),
          isEmpty,
        );
      } finally {
        App.dataPath = prevData;
        App.cachePath = prevCache;
        await root.delete(recursive: true);
      }
    });
  });

  group('data_sync.dart P1 fixes', () {
    testWidgets(
      'concurrent downloadData calls share actual result and failed upload leaves dataVersion unchanged',
      (tester) async {
        await ensureTestTranslations();
        final prevData = App.dataPath;
        final prevCache = App.cachePath;
        final prevWebdav = appdata.settings['webdav'];
        final prevAuto = appdata.implicitData['webdavAutoSync'];
        final prevVersion = appdata.settings['dataVersion'];
        final prevSyncInstance = DataSync.instance;

        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('sync-p1-'),
        ))!;
        final server = (await tester.runAsync(
          () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        ))!;
        var failPut = true;
        Completer<void>? propfindStarted;
        Completer<void>? propfindGate;
        final sub = (await tester.runAsync(
          () async => server.listen((request) async {
            await request.fold<List<int>>(
              [],
              (all, bytes) => all..addAll(bytes),
            );
            switch (request.method) {
              case 'OPTIONS':
                request.response.statusCode = 200;
              case 'PROPFIND':
                final started = propfindStarted;
                final gate = propfindGate;
                if (started != null && !started.isCompleted) {
                  started.complete();
                }
                if (gate != null && !gate.isCompleted) {
                  await gate.future;
                }
                request.response.statusCode = 207;
                request.response.headers.contentType = ContentType(
                  'application',
                  'xml',
                  charset: 'utf-8',
                );
                request.response.write('''
<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response><d:href>/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
</d:multistatus>''');
              case 'PUT':
                request.response.statusCode = failPut ? 500 : 201;
              default:
                request.response.statusCode = 404;
            }
            await request.response.close();
          }),
        ))!;

        try {
          App.dataPath = root.path;
          App.cachePath = '${root.path}/cache';
          Directory(App.cachePath).createSync();
          for (final name in ['history.db', 'local_favorite.db']) {
            sqlite3.open('${root.path}/$name').dispose();
          }
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('window_manager'),
            (call) async => call.method == 'isMaximized' ? false : null,
          );
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => root.path,
          );
          await tester.runAsync(() async {
            await HistoryManager().init();
            await LocalFavoritesManager().init();
          });

          appdata.settings['proxy'] = 'direct';
          appdata.settings['webdav'] = [
            'http://127.0.0.1:${server.port}',
            'u',
            'p',
          ];
          appdata.implicitData['webdavAutoSync'] = false;
          appdata.settings['dataVersion'] = 7;
          await tester.runAsync(() => appdata.saveData(false));

          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: App.rootNavigatorKey,
              builder: (context, child) => WindowFrame(child!),
              home: const SizedBox(),
            ),
          );

          DataSync.instance = null;
          final sync = DataSync();
          await tester.pump(const Duration(seconds: 2));

          // Concurrent downloads must both receive the actual failure result.
          await tester.runAsync(() async {
            final started = Completer<void>();
            final gate = Completer<void>();
            propfindStarted = started;
            propfindGate = gate;
            final d1 = sync.downloadData();
            await started.future.timeout(const Duration(seconds: 5));
            final d2 = sync.downloadData();
            gate.complete();
            final results = await Future.wait([d1, d2]);
            expect(results[0].error, isTrue);
            expect(results[1].error, isTrue);
            expect(results[1].errorMessage, results[0].errorMessage);

            // Failed upload must not bump local dataVersion on memory or disk.
            failPut = true;
            final uploadRes = await sync.uploadData(force: true);
            expect(uploadRes.error, isTrue);
            expect(appdata.settings['dataVersion'], 7);
            final persisted = jsonDecode(
              File('${root.path}/appdata.json').readAsStringSync(),
            ) as Map<String, dynamic>;
            expect((persisted['settings'] as Map)['dataVersion'], 7);
          });
        } finally {
          final gate = propfindGate;
          if (gate != null && !gate.isCompleted) {
            gate.complete();
          }
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('window_manager'),
            null,
          );
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
          DataSync.instance = prevSyncInstance;
          appdata.settings['webdav'] = prevWebdav;
          appdata.implicitData['webdavAutoSync'] = prevAuto;
          appdata.settings['dataVersion'] = prevVersion;
          App.dataPath = prevData;
          App.cachePath = prevCache;
          await tester.runAsync(() async {
            await sub.cancel();
            await server.close(force: true);
            await root.delete(recursive: true);
          });
        }
      },
    );
  });

  group('temp_cleanup.dart cross-module fix', () {
    test(
      'retains UTF-8 MD5 and legacy codeUnits MD5 cache files for non-ASCII image favorites',
      () async {
        final root = await Directory.systemTemp.createTemp('temp-cleanup-utf8-');
        final prevData = App.dataPath;
        final prevCache = App.cachePath;
        try {
          App.dataPath = root.path;
          App.cachePath = '${root.path}/cache';
          LocalManager().path = '${root.path}/local';
          Directory(LocalManager().path).createSync(recursive: true);
          final favCacheDir = Directory('${App.cachePath}/image_favorites')
            ..createSync(recursive: true);

          await HistoryManager().init();
          final fav = ImageFavorite(
            1,
            '封面图',
            null,
            '',
            'id-1',
            1,
            'local',
            'ep1',
          );
          final comic = ImageFavoritesComic(
            'id-1',
            const [],
            '标题',
            'local',
            const [],
            const [],
            DateTime.now(),
            '',
            const {},
            '',
            1,
          )..imageFavoritesEp = [
            ImageFavoritesEp('ep1', 1, [fav], '第一话', 1),
          ];
          ImageFavoriteManager().addOrUpdateOrDelete(comic, false);

          final fullKey = 'ImageFavorites 封面图@local@id-1@ep1';
          final utf8Name = md5.convert(utf8.encode(fullKey)).toString();
          final legacyName = md5.convert(fullKey.codeUnits).toString();
          expect(utf8Name, isNot(legacyName));

          File('${favCacheDir.path}/$utf8Name').writeAsBytesSync([1]);
          File('${favCacheDir.path}/$legacyName').writeAsBytesSync([2]);
          File('${favCacheDir.path}/deadbeef-orphan').writeAsBytesSync([3]);

          final report = await TempCleanup.scan();
          final orphans = report.items
              .where(
                (i) => i.category == TempCleanupCategory.orphanImageFavorites,
              )
              .map((i) => i.name)
              .toList();

          expect(orphans, ['image_favorites/deadbeef-orphan']);
          expect(orphans, isNot(contains('image_favorites/$utf8Name')));
          expect(orphans, isNot(contains('image_favorites/$legacyName')));
        } finally {
          App.dataPath = prevData;
          App.cachePath = prevCache;
          await root.delete(recursive: true);
        }
      },
    );
  });
}
