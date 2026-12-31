import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/follow_updates.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/image_provider/local_favorite_image.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/log.dart';

class _NoLoadComicSource implements ComicSource {
  _NoLoadComicSource(this.key);

  @override
  final String key;

  @override
  String get name => 'No load $key';

  @override
  bool get enableTagsTranslate => false;

  @override
  LoadComicFunc? get loadComicInfo => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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

FavoriteItem _comic(String id, ComicType type, {String name = 'Comic'}) {
  return FavoriteItem(
    id: id,
    name: name,
    coverPath: '',
    author: 'Author',
    type: type,
    tags: const ['tag'],
  );
}

File _coverCacheFile(String id, ComicType type) {
  final key = id + type.value.toString();
  return File(
    '${App.dataPath}/favorite_cover/${LocalFavoriteImageProvider.cacheFileNameForKey(key)}',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('App.locale parses language tags without a country subtag', () {
    final previous = appdata.settings['language'];
    addTearDown(() => appdata.settings['language'] = previous);

    appdata.settings['language'] = 'zh-CN';
    expect(App.locale, const Locale('zh', 'CN'));

    appdata.settings['language'] = 'zh-TW';
    expect(App.locale, const Locale('zh', 'TW'));

    appdata.settings['language'] = 'en-US';
    expect(App.locale.languageCode, 'en');

    appdata.settings['language'] = 'en';
    expect(App.locale, const Locale('en'));

    appdata.settings['language'] = 'zh';
    expect(App.locale, const Locale('zh'));
  });

  test('LogItem equality lets consecutive duplicate logs collapse', () {
    Log.clear();
    Log.info('Dedup', 'same-content');
    Log.info('Dedup', 'same-content');
    expect(
      Log.logs.where(
        (item) => item.title == 'Dedup' && item.content == 'same-content',
      ),
      hasLength(1),
    );
    expect(
      LogItem(LogLevel.info, 'Dedup', 'same-content'),
      LogItem(LogLevel.info, 'Dedup', 'same-content'),
    );
  });

  test('History.fromMap reads chapter_group and fromRow tolerates null readEpisode', () async {
    final dir = await Directory.systemTemp.createTemp('venera-history-p2-');
    App.dataPath = dir.path;
    _mockPathProvider(dir.path);
    final manager = HistoryManager();
    manager.close();
    await manager.init();
    try {
      final fromMap = History.fromMap({
        'id': 'h1',
        'type': ComicType.local.value,
        'title': 'Grouped',
        'subtitle': '',
        'cover': '',
        'time': DateTime(2026, 1, 2).millisecondsSinceEpoch,
        'ep': 2,
        'page': 3,
        'chapter_group': 4,
        'readEpisode': ['4-2'],
      });
      expect(fromMap.group, 4);
      expect(
        History.fromMap({
          'id': 'h1',
          'type': ComicType.local.value,
          'title': 'Grouped',
          'subtitle': '',
          'cover': '',
          'time': DateTime(2026, 1, 2).millisecondsSinceEpoch,
          'ep': 2,
          'page': 3,
          'chapter_group': 'nope',
          'readEpisode': ['4-2'],
        }).group,
        isNull,
      );
      expect(
        History.fromMap({
          'id': 'h1',
          'type': ComicType.local.value,
          'title': 'Grouped',
          'subtitle': '',
          'cover': '',
          'time': DateTime(2026, 1, 2).millisecondsSinceEpoch,
          'ep': 2,
          'page': 3,
          'group': '5',
          'readEpisode': ['4-2'],
        }).group,
        5,
      );

      manager.addHistory(fromMap);
      final db = sqlite3.open('${dir.path}/history.db');
      try {
        db.execute('UPDATE history SET readEpisode = NULL WHERE id = ?;', [
          'h1',
        ]);
      } finally {
        db.dispose();
      }
      manager.cachedHistories.clear();
      final loaded = manager.find('h1', ComicType.local);
      expect(loaded, isNotNull);
      expect(loaded!.readEpisode, isEmpty);
      expect(loaded.group, 4);
    } finally {
      manager.close();
      await dir.delete(recursive: true);
    }
  });

  test(
    'LocalManager recovers a corrupt database when the file still exists',
    () async {
      final dir = await Directory.systemTemp.createTemp('venera-local-p2-');
      App.dataPath = dir.path;
      App.cachePath = '${dir.path}/cache';
      Directory(App.cachePath).createSync();
      _mockPathProvider(dir.path);
      final local = Directory('${dir.path}/local')..createSync();
      File('${dir.path}/local_path').writeAsStringSync(local.path);
      final manager = LocalManager();
      manager.close();
      try {
        await File('${dir.path}/local.db')
            .writeAsString('not a sqlite database');
        await manager.init();
        expect(manager.isInitialized, isTrue);
        expect(
          dir.listSync().whereType<File>().any(
            (file) =>
                file.uri.pathSegments.last.startsWith('local.db.corrupt.'),
          ),
          isTrue,
        );
      } finally {
        manager.close();
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'CacheManager.close disposes even if cleanup already finished',
    () async {
      final root = await Directory.systemTemp.createTemp('venera-cache-p2-');
      final cache = CacheManager.open(
        directory: '${root.path}/images',
        databasePath: '${root.path}/cache.db',
      );
      await cache.ready;
      await cache.close();
      await cache.close();
      await root.delete(recursive: true);
    },
  );

  group('LocalFavoritesManager foundation fixes', () {
    late Directory dir;
    late LocalFavoritesManager manager;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('venera-fav-p2-');
      App.dataPath = dir.path;
      _mockPathProvider(dir.path);
      manager = LocalFavoritesManager();
      manager.close();
      await manager.init();
    });

    tearDown(() async {
      manager.close();
      await dir.delete(recursive: true);
    });

    test('createFolder rename loop uses the previous name plus suffix', () {
      manager.createFolder('foo');
      manager.createFolder('foo0');
      expect(manager.createFolder('foo', true), 'foo1');
      expect(manager.existsFolder('foo1'), isTrue);
    });

    test('FavoriteItem.fromRow drops every empty tag', () {
      manager.createFolder('Tags');
      const type = ComicType(11);
      manager.addComic('Tags', _comic('t1', type));
      final db = sqlite3.open('${dir.path}/local_favorite.db');
      try {
        db.execute('UPDATE "Tags" SET tags = ? WHERE id = ?;', ['a,,b,', 't1']);
      } finally {
        db.dispose();
      }
      expect(manager.getComic('Tags', 't1', type).tags, ['a', 'b']);
    });

    test('search wraps the keyword once across folders', () {
      manager.createFolder('One');
      manager.createFolder('Two');
      const type = ComicType(12);
      manager.addComic('One', _comic('s1', type, name: 'Alpha'));
      manager.addComic('Two', _comic('s2', type, name: 'Alpine'));
      final found = manager.search('Al').map((item) => item.id).toSet();
      expect(found, containsAll(['s1', 's2']));
    });

    test(
      'deleteComicWithId recomputes counts and keeps shared cover cache',
      () {
        manager.createFolder('Keep');
        manager.createFolder('Drop');
        const type = ComicType(13);
        manager.addComic('Keep', _comic('c1', type));
        manager.addComic('Drop', _comic('c1', type));
        final cacheFile = _coverCacheFile('c1', type);
        cacheFile.parent.createSync(recursive: true);
        cacheFile.writeAsBytesSync([1, 2, 3]);

        manager.deleteComicWithId('Drop', 'missing', type);
        expect(manager.counts['Drop'], 1);

        manager.deleteComicWithId('Drop', 'c1', type);
        expect(manager.counts['Drop'], 0);
        expect(manager.comicExists('Keep', 'c1', type), isTrue);
        expect(cacheFile.existsSync(), isTrue);

        manager.deleteComicWithId('Keep', 'c1', type);
        expect(manager.counts['Keep'], 0);
        expect(cacheFile.existsSync(), isFalse);
      },
    );

    test('batchDeleteComics uses actual deletions and waits until commit', () {
      manager.createFolder('Batch');
      const type = ComicType(14);
      final first = _comic('b1', type);
      final second = _comic('b2', type);
      manager.addComic('Batch', first);
      manager.addComic('Batch', second);
      final cacheFile = _coverCacheFile('b1', type);
      cacheFile.parent.createSync(recursive: true);
      cacheFile.writeAsBytesSync([9]);

      manager.batchDeleteComics('Batch', [first, _comic('missing', type)]);
      expect(manager.counts['Batch'], 1);
      expect(manager.comicExists('Batch', 'b2', type), isTrue);
      expect(cacheFile.existsSync(), isFalse);
    });
  });

  group('ImageFavoriteManager foundation fixes', () {
    late Directory dir;
    late HistoryManager history;
    late ImageFavoriteManager favorites;

    ImageFavoritesComic comic({required List<ImageFavoritesEp> eps}) {
      return ImageFavoritesComic(
        'img-1',
        eps,
        'Image comic',
        'src',
        const ['tag'],
        const ['tag'],
        DateTime(2026, 1, 1),
        'Author',
        const {},
        '',
        10,
      );
    }

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('venera-imgfav-p2-');
      App.dataPath = dir.path;
      _mockPathProvider(dir.path);
      history = HistoryManager();
      history.close();
      await history.init();
      favorites = ImageFavoriteManager();
      favorites.init();
    });

    tearDown(() async {
      history.close();
      await dir.delete(recursive: true);
    });

    test('empty episode image list is not treated as a cover', () {
      final ep = ImageFavoritesEp('e1', 1, [], 'EP 1', 1);
      expect(ep.isHasFirstPage, isFalse);
    });

    test('deleteImageFavorite matches both eid and ep', () {
      favorites.addOrUpdateOrDelete(
        comic(
          eps: [
            ImageFavoritesEp(
              'eid-a',
              1,
              [ImageFavorite(1, 'a', null, 'eid-a', 'img-1', 1, 'src', 'A')],
              'A',
              2,
            ),
            ImageFavoritesEp(
              'eid-b',
              2,
              [ImageFavorite(1, 'b', null, 'eid-b', 'img-1', 2, 'src', 'B')],
              'B',
              2,
            ),
          ],
        ),
      );

      favorites.deleteImageFavorite([
        ImageFavorite(1, 'a', null, 'eid-a', 'img-1', 1, 'src', 'A'),
      ]);
      final remaining = favorites.find('img-1', 'src')!;
      expect(remaining.imageFavoritesEp, hasLength(1));
      expect(remaining.imageFavoritesEp.single.eid, 'eid-b');
    });

    test(
      'fromRow tolerates nullable columns and getAll skips corrupt rows',
      () {
        favorites.addOrUpdateOrDelete(
          comic(
            eps: [
              ImageFavoritesEp(
                'eid-a',
                1,
                [ImageFavorite(1, 'a', null, 'eid-a', 'img-1', 1, 'src', 'A')],
                'A',
                2,
              ),
            ],
          ),
        );
        final db = sqlite3.open('${dir.path}/history.db');
        try {
          db.execute(
            '''
          UPDATE image_favorites
          SET tags = NULL, translated_tags = NULL, author = NULL,
              sub_title = NULL, time = NULL, max_page = NULL
          WHERE id = ?;
          ''',
            ['img-1'],
          );
          db.execute(
            '''
          INSERT INTO image_favorites(
            id, title, sub_title, author, tags, translated_tags, time, max_page,
            source_key, image_favorites_ep, other
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
          ''',
            ['bad', 'Broken', '', '', '', '', 0, 1, 'src', '{not-json', '{}'],
          );
        } finally {
          db.dispose();
        }

        final all = favorites.getAll();
        expect(all, hasLength(1));
        expect(all.single.id, 'img-1');
        expect(all.single.tags, isEmpty);
        expect(all.single.author, '');
        expect(all.single.subTitle, '');
      },
    );
  });

  test('updateComic skips retries when loadComicInfo is missing', () async {
    final dir = await Directory.systemTemp.createTemp('venera-follow-p2-');
    App.dataPath = dir.path;
    _mockPathProvider(dir.path);
    final manager = LocalFavoritesManager();
    manager.close();
    await manager.init();
    const folder = 'NoLoad';
    manager.createFolder(folder);
    manager.prepareTableForFollowUpdates(folder, false);
    final source = _NoLoadComicSource(
      'follow-noload-${DateTime.now().microsecondsSinceEpoch}',
    );
    ComicSourceManager().add(source);
    try {
      final item = FavoriteItem(
        id: '1',
        name: 'No loader',
        coverPath: '',
        author: '',
        type: ComicType.fromKey(source.key),
        tags: const [],
      );
      manager.addComic(folder, item);
      final started = DateTime.now();
      final result = await updateComic(
        FavoriteItemWithUpdateInfo(item, null, false, null),
        folder,
      );
      expect(result.updated, isFalse);
      expect(result.errorMessage, contains('cannot load comic info'));
      expect(
        DateTime.now().difference(started),
        lessThan(const Duration(seconds: 2)),
      );
    } finally {
      ComicSourceManager().remove(source.key);
      manager.close();
      await dir.delete(recursive: true);
    }
  });
}
