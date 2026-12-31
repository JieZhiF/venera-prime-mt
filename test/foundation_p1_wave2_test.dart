import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/js_pool.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/headless.dart';
import 'package:venera/init.dart';
import 'package:venera/utils/translations.dart';

void _mockPathProvider(String path) {
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (_) async => path);
  for (final method in const [
    'getApplicationSupportPath',
    'getApplicationDocumentsPath',
    'getApplicationCachePath',
    'getTemporaryPath',
    'getExternalStoragePath',
  ]) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
          'dev.flutter.pigeon.path_provider_android.PathProviderApi.$method',
          (_) async => const StandardMessageCodec().encodeMessage([path]),
        );
  }
}

void _neverReadyIsolate(SendPort sendPort) {
  // Keep alive briefly without sending a SendPort so initTimeout triggers.
  ReceivePort();
}

void _crashingBeforeReadyIsolate(SendPort sendPort) {
  throw StateError('boom before sendPort');
}

void _exitingBeforeReadyIsolate(SendPort sendPort) {
  // Exit immediately without sending SendPort.
}

void _hangingTaskIsolate(SendPort sendPort) {
  final port = ReceivePort();
  sendPort.send(port.sendPort);
  port.listen((_) {
    // Intentionally never respond.
  });
}

void _echoIsolate(SendPort sendPort) {
  final port = ReceivePort();
  sendPort.send(port.sendPort);
  port.listen((message) {
    if (message is Task) {
      sendPort.send(TaskResult(message.id, message.args, null));
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(AppTranslation.init);

  group('IsolateJsEngine lifecycle and timeouts', () {
    test('times out instead of hanging when isolate never sends SendPort', () async {
      final engine = IsolateJsEngine.test(
        entryPoint: _neverReadyIsolate,
        initTimeout: const Duration(milliseconds: 120),
      );
      try {
        await expectLater(
          engine.execute('() => 1', const []),
          throwsA(isA<TimeoutException>()),
        );
      } finally {
        engine.close();
      }
    });

    test('fails immediately when isolate throws before sending SendPort', () async {
      final engine = IsolateJsEngine.test(
        entryPoint: _crashingBeforeReadyIsolate,
        initTimeout: const Duration(seconds: 5),
      );
      try {
        await expectLater(
          engine.execute('() => 1', const []),
          throwsA(isA<Exception>()),
        );
      } finally {
        engine.close();
      }
    });

    test('fails immediately when isolate exits before sending SendPort', () async {
      final engine = IsolateJsEngine.test(
        entryPoint: _exitingBeforeReadyIsolate,
        initTimeout: const Duration(seconds: 5),
      );
      try {
        await expectLater(
          engine.execute('() => 1', const []),
          throwsA(isA<Exception>()),
        );
      } finally {
        engine.close();
      }
    });

    test('fails immediately when closed before SendPort arrives', () async {
      final engine = IsolateJsEngine.test(
        entryPoint: _neverReadyIsolate,
        initTimeout: const Duration(seconds: 5),
      );
      final future = engine.execute('() => 1', const []);
      engine.close();
      await expectLater(future, throwsA(isA<Exception>()));
    });

    test('times out when task never responds and clears pendingTasks', () async {
      final engine = IsolateJsEngine.test(
        entryPoint: _hangingTaskIsolate,
        taskTimeout: const Duration(milliseconds: 120),
      );
      try {
        await expectLater(
          engine.execute('() => 1', const []),
          throwsA(isA<TimeoutException>()),
        );
        expect(engine.pendingTasks, 0);
      } finally {
        engine.close();
      }
    });

    test('returns result on normal execution', () async {
      final engine = IsolateJsEngine.test(
        entryPoint: _echoIsolate,
        initTimeout: const Duration(seconds: 5),
        taskTimeout: const Duration(seconds: 5),
      );
      try {
        final result = await engine.execute('echo', const [1, 'two']);
        expect(result, [1, 'two']);
      } finally {
        engine.close();
      }
    });
  });

  group('headless helpers', () {
    test('resolveHeadlessHome handles missing or empty HOME', () {
      expect(resolveHeadlessHome({}), isNull);
      expect(resolveHeadlessHome({'HOME': ''}), isNull);
      expect(resolveHeadlessHome({'HOME': '/home/tester'}), '/home/tester');
    });

    test('parseUpdateComicTarget validates argument bounds and values', () {
      expect(parseUpdateComicTarget(['--headless', 'updatesubscribe']), isNull);
      expect(
        () => parseUpdateComicTarget([
          '--headless',
          'updatesubscribe',
          '--update-comic-by-id-type',
        ]),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseUpdateComicTarget([
          '--headless',
          'updatesubscribe',
          '--update-comic-by-id-type',
          'only-id',
        ]),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseUpdateComicTarget([
          '--headless',
          'updatesubscribe',
          '--update-comic-by-id-type',
          '',
          'src',
        ]),
        throwsA(isA<FormatException>()),
      );
      final target = parseUpdateComicTarget([
        '--headless',
        'updatesubscribe',
        '--update-comic-by-id-type',
        '42',
        'src',
      ]);
      expect(target, (id: '42', type: 'src'));
    });

    test('findComicForHeadlessUpdate returns null instead of throwing', () {
      final item = FavoriteItemWithUpdateInfo(
        FavoriteItem(
          id: '42',
          name: 'Comic 42',
          coverPath: '',
          author: '',
          type: const ComicType(999),
          tags: const [],
        ),
        null,
        false,
        null,
      );
      expect(findComicForHeadlessUpdate([item], 'missing', 'unknown'), isNull);
      expect(
        findComicForHeadlessUpdate([item], '42', item.type.sourceKey),
        same(item),
      );
    });

    test('formatHeadlessInitFailure formats non-null failure', () {
      expect(formatHeadlessInitFailure(null), isNull);
      final formatted = formatHeadlessInitFailure(
        InitializationFailure(
          stage: 'core databases',
          error: StateError('corrupt'),
          stackTrace: StackTrace.empty,
        ),
      );
      expect(formatted, contains('core databases'));
      expect(formatted, contains('corrupt'));
    });
  });

  group('LocalManager chapter directory safety and isDownloaded purity', () {
    test('getChapterDirectoryName rejects dots, empty, and trailing dots/spaces', () {
      expect(LocalManager.getChapterDirectoryName('.'), '_');
      expect(LocalManager.getChapterDirectoryName('..'), '__');
      expect(LocalManager.getChapterDirectoryName(''), '_');
      expect(LocalManager.getChapterDirectoryName('...'), '_');
      expect(LocalManager.getChapterDirectoryName('   '), '_');
      expect(LocalManager.getChapterDirectoryName('ch1.'), 'ch1');
      expect(LocalManager.getChapterDirectoryName('ch1 '), 'ch1');
      expect(LocalManager.getChapterDirectoryName('ch1. . '), 'ch1');
      expect(LocalManager.getChapterDirectoryName('ch1.2'), 'ch1.2');
      expect(LocalManager.getChapterDirectoryName('a/b:c'), 'a_b_c');
    });

    test('deleteComicChapters ignores unsafe chapter dir targeting comic baseDir', () async {
      final dir = await Directory.systemTemp.createTemp('venera-local-safe-');
      App.dataPath = dir.path;
      _mockPathProvider(dir.path);
      final localManager = LocalManager();
      localManager.close();
      await localManager.init();
      try {
        final comicDir = Directory('${localManager.path}/test-comic');
        final siblingDir = Directory('${comicDir.path}/ch1');
        await siblingDir.create(recursive: true);
        final pageFile = File('${siblingDir.path}/1.png');
        await pageFile.writeAsBytes([1, 2, 3]);

        final comic = LocalComic(
          id: 'safe-1',
          title: 'Safe Comic',
          subtitle: '',
          tags: const [],
          directory: comicDir.path,
          chapters: ComicChapters({'ch1': 'Ch 1', '.': 'Bad Dot'}),
          cover: '',
          comicType: ComicType.local,
          downloadedChapters: const ['ch1', '.'],
          createdAt: DateTime(2026),
        );
        await localManager.add(comic);

        localManager.deleteComicChapters(comic, const ['.']);
        await Future<void>.delayed(Duration.zero);
        expect(comicDir.existsSync(), isTrue);
        expect(siblingDir.existsSync(), isTrue);
        expect(pageFile.existsSync(), isTrue);
      } finally {
        localManager.close();
        await dir.delete(recursive: true);
      }
    });

    test('isDownloaded defers chapter metadata update without notifying synchronously', () async {
      final dir = await Directory.systemTemp.createTemp('venera-local-pure-');
      App.dataPath = dir.path;
      _mockPathProvider(dir.path);
      final localManager = LocalManager();
      localManager.close();
      await localManager.init();
      var notifications = 0;
      void listener() => notifications++;
      localManager.addListener(listener);
      try {
        final comicDir = Directory('${localManager.path}/pure-comic');
        await comicDir.create(recursive: true);
        await localManager.add(
          LocalComic(
            id: 'pure-1',
            title: 'Pure Comic',
            subtitle: '',
            tags: const [],
            directory: comicDir.path,
            chapters: ComicChapters({'c1': 'Ch 1'}),
            cover: '',
            comicType: const ComicType(555),
            downloadedChapters: const ['c1'],
            createdAt: DateTime(2026),
          ),
        );
        notifications = 0;

        final expanded = ComicChapters({'c1': 'Ch 1', 'c2': 'Ch 2'});
        final downloaded = localManager.isDownloaded(
          'pure-1',
          const ComicType(555),
          1,
          expanded,
        );
        expect(downloaded, isTrue);
        expect(notifications, 0);

        await Future<void>.delayed(Duration.zero);
        expect(notifications, 1);
        expect(
          localManager.find('pure-1', const ComicType(555))?.chapters?.length,
          2,
        );
      } finally {
        localManager.removeListener(listener);
        localManager.close();
        await dir.delete(recursive: true);
      }
    });
  });

  group('ImageFavoriteManager.computeImageFavorites worker isolate', () {
    test('computes >100 favorites read-only without rootIsolateToken', () async {
      final dir = await Directory.systemTemp.createTemp('venera-imgfav-');
      App.dataPath = dir.path;
      _mockPathProvider(dir.path);
      final historyManager = HistoryManager();
      historyManager.close();
      await historyManager.init();
      final imgFav = ImageFavoriteManager();
      imgFav.init();
      try {
        for (var i = 0; i < 105; i++) {
          imgFav.addOrUpdateOrDelete(
            ImageFavoritesComic(
              'c$i',
              [
                ImageFavoritesEp(
                  'ep1',
                  1,
                  [
                    ImageFavorite(
                      1,
                      'key-$i',
                      null,
                      'ep1',
                      'c$i',
                      1,
                      'src',
                      'EP 1',
                    ),
                  ],
                  'EP 1',
                  20,
                ),
              ],
              'Comic $i',
              'src',
              const ['female:glasses'],
              const ['glasses'],
              DateTime(2026),
              'Author A',
              const {},
              '',
              20,
            ),
            false,
          );
        }

        final computed = await ImageFavoriteManager.computeImageFavorites();
        expect(computed.count, 105);
        expect(computed.authors.first.text, 'Author A');
        expect(computed.authors.first.count, 105);
        // Main-isolate DB remains usable after worker isolate completes.
        expect(imgFav.length, 105);
      } finally {
        historyManager.close();
        await dir.delete(recursive: true);
      }
    });
  });

  group('LocalFavoritesManager.moveFavorite', () {
    test('preserves translated_tags, updates counts, and handles edge cases', () async {
      final dir = await Directory.systemTemp.createTemp('venera-fav-move-');
      App.dataPath = dir.path;
      _mockPathProvider(dir.path);
      final manager = LocalFavoritesManager();
      manager.close();
      await manager.init();
      try {
        manager.createFolder('Source');
        manager.createFolder('Target');
        const type = ComicType(777);
        manager.addComic(
          'Source',
          FavoriteItem(
            id: 'm1',
            name: 'Moved Comic',
            coverPath: '',
            author: 'Author',
            type: type,
            tags: const ['tag:alpha'],
          ),
        );
        // Explicitly populate translated_tags in source table.
        final db = sqlite3.open('${dir.path}/local_favorite.db');
        try {
          db.execute(
            'UPDATE "Source" SET translated_tags = ? WHERE id = ? AND type = ?;',
            ['translated-alpha', 'm1', type.value],
          );
        } finally {
          db.dispose();
        }
        expect(manager.counts['Source'], 1);
        expect(manager.counts['Target'], 0);

        manager.moveFavorite('Source', 'Target', 'm1', type);
        expect(manager.counts['Source'], 0);
        expect(manager.counts['Target'], 1);
        expect(manager.find('m1', type), ['Target']);

        final verifyDb = sqlite3.open('${dir.path}/local_favorite.db');
        try {
          final rows = verifyDb.select(
            'SELECT translated_tags FROM "Target" WHERE id = ? AND type = ?;',
            ['m1', type.value],
          );
          expect(rows.single['translated_tags'], 'translated-alpha');
        } finally {
          verifyDb.dispose();
        }

        // Same-folder move and missing item move are safe no-ops.
        var notified = 0;
        void listener() => notified++;
        manager.addListener(listener);
        try {
          manager.moveFavorite('Target', 'Target', 'm1', type);
          manager.moveFavorite('Source', 'Target', 'nonexistent', type);
          expect(notified, 0);
          expect(manager.counts['Source'], 0);
          expect(manager.counts['Target'], 1);
        } finally {
          manager.removeListener(listener);
        }
      } finally {
        manager.close();
        await dir.delete(recursive: true);
      }
    });
  });
}
