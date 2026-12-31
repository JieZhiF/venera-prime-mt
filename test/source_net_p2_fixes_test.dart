import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/image_provider/base_image_provider.dart';
import 'package:venera/foundation/image_provider/history_image_provider.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/network/app_dio.dart';
import 'package:venera/network/cache.dart';
import 'package:venera/network/cloudflare.dart';
import 'package:venera/network/file_downloader.dart';
import 'package:venera/network/images.dart';
import 'package:venera/network/proxy.dart';

class _CapturingRequestHandler extends RequestInterceptorHandler {
  Response<dynamic>? resolved;
  RequestOptions? forwarded;

  @override
  void resolve(
    Response<dynamic> response, [
    bool callFollowingResponseInterceptor = false,
  ]) {
    resolved = response;
  }

  @override
  void next(RequestOptions requestOptions) {
    forwarded = requestOptions;
  }
}

class _AllowLoopbackHttpOverrides extends HttpOverrides {}

class _CoverSource extends Fake implements ComicSource {
  _CoverSource(
    this.key, {
    this.cover = 'https://cdn.example/cover.png',
    this.error,
  });

  @override
  final String key;

  final String cover;
  final String? error;
  int loadCalls = 0;

  @override
  LoadComicFunc? get loadComicInfo => (id) async {
    loadCalls++;
    if (error != null) return Res.error(error!);
    return Res(
      ComicDetails.fromJson({
        'title': 'Cover comic',
        'cover': cover,
        'tags': <String, dynamic>{},
        'sourceKey': key,
        'comicId': id,
      }),
    );
  };

  @override
  Map<String, dynamic> Function(String url)? get getThumbnailLoadingConfig =>
      (url) => <String, dynamic>{'url': 'cover.shortcut'};
}

class _ProbeImageProvider extends BaseImageProvider<_ProbeImageProvider> {
  _ProbeImageProvider(this.loader, this._key);

  final Future<Uint8List> Function() loader;
  final String _key;
  int calls = 0;

  @override
  Future<Uint8List> load(chunkEvents, checkStop) async {
    calls++;
    checkStop();
    return loader();
  }

  @override
  Future<_ProbeImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  String get key => _key;
}

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgYAAAAAMAASsJTYQAAAAASUVORK5CYII=',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Cloudflare interceptor finds Cookie header case-insensitively', () {
    final interceptor = CloudflareInterceptor();
    final options = RequestOptions(
      path: 'https://cf.example/',
      headers: {'Cookie': 'cf_clearance=token'},
    );
    interceptor.onRequest(options, _CapturingRequestHandler());
    expect(options.headers['user-agent'], isNotNull);
  });

  test('CloudflareException keeps original request metadata', () {
    final request = RequestOptions(path: 'https://cf.example/challenge');
    final response = Response<dynamic>(
      requestOptions: request,
      statusCode: 403,
    );
    final stack = StackTrace.current;
    final error = CloudflareException(
      request.uri.toString(),
      requestOptions: request,
      response: response,
      stackTrace: stack,
    );
    expect(error.requestOptions, same(request));
    expect(error.response, same(response));
    expect(error.stackTrace, same(stack));
    expect(CloudflareException.fromString(error.toString())?.url, error.url);
  });

  test('network cache strips Cache-Time and isolates auth headers', () {
    final cache = NetworkCacheManager();
    cache.clear();
    addTearDown(cache.clear);
    final uri = Uri.parse('https://cache.example/item');
    cache.setCache(
      NetworkCache(
        uri: uri,
        requestHeaders: {'Authorization': 'Bearer a'},
        responseHeaders: const {},
        data: 'alpha',
        time: DateTime.now(),
        size: 12,
      ),
    );
    cache.setCache(
      NetworkCache(
        uri: uri,
        requestHeaders: {'Authorization': 'Bearer b'},
        responseHeaders: const {},
        data: 'beta',
        time: DateTime.now(),
        size: 12,
      ),
    );

    final miss = _CapturingRequestHandler();
    cache.onRequest(
      RequestOptions(
        path: uri.toString(),
        headers: {'Authorization': 'Bearer c', 'Cache-Time': 'long'},
      ),
      miss,
    );
    expect(miss.resolved, isNull);
    expect(miss.forwarded, isNotNull);
    expect(
      miss.forwarded!.headers.keys.any(
        (key) => key.toLowerCase() == 'cache-time',
      ),
      isFalse,
    );

    final hit = _CapturingRequestHandler();
    cache.onRequest(
      RequestOptions(
        path: uri.toString(),
        headers: {'Authorization': 'Bearer b'},
      ),
      hit,
    );
    expect(hit.resolved?.data, 'beta');
  });

  test('invalid proxy settings warn and still fall back to direct', () async {
    final previous = appdata.settings['proxy'];
    Log.logs.clear();
    try {
      appdata.settings['proxy'] = 'socks5://proxy.example:1080';
      expect(await getProxy(), isNull);
      expect(
        Log.logs.any(
          (item) =>
              item.level == LogLevel.warning &&
              item.content.contains('connecting directly'),
        ),
        isTrue,
      );
    } finally {
      appdata.settings['proxy'] = previous;
    }
  });

  test('file downloader falls back to GET when HEAD is rejected', () async {
    final payload = List<int>.generate(32, (i) => i);
    var sawHeadIdentity = false;
    var sawGetIdentity = false;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final subscription = server.listen((request) async {
      final encoding = request.headers.value('accept-encoding');
      if (request.method == 'HEAD') {
        sawHeadIdentity = encoding == 'identity';
        request.response.statusCode = HttpStatus.methodNotAllowed;
        await request.response.close();
        return;
      }
      sawGetIdentity = encoding == 'identity';
      final range = request.headers.value('range');
      if (range != null) {
        final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range);
        final start = int.parse(match!.group(1)!);
        final end = int.parse(match.group(2)!);
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set(
          'content-range',
          'bytes $start-$end/${payload.length}',
        );
        request.response.headers.set('accept-ranges', 'bytes');
        request.response.contentLength = end - start + 1;
        request.response.add(payload.sublist(start, end + 1));
        await request.response.close();
        return;
      }
      request.response.headers.contentLength = payload.length;
      request.response.add(payload);
      await request.response.close();
    });
    final dir = await Directory.systemTemp.createTemp('venera-fd-head-');
    final savePath = '${dir.path}/file.bin';
    final oldProxy = appdata.settings['proxy'];
    appdata.settings['proxy'] = 'direct';
    try {
      final downloader = FileDownloader(
        'http://127.0.0.1:${server.port}/file.bin',
        savePath,
      );
      final events = await HttpOverrides.runWithHttpOverrides(
        () => downloader.start().toList(),
        _AllowLoopbackHttpOverrides(),
      );
      expect(events.last.isFinished, isTrue);
      expect(File(savePath).readAsBytesSync(), payload);
      expect(sawHeadIdentity, isTrue);
      expect(sawGetIdentity, isTrue);
    } finally {
      appdata.settings['proxy'] = oldProxy;
      await subscription.cancel();
      await server.close(force: true);
      await dir.delete(recursive: true);
    }
  });

  test(
    'cover shortcut rejects missing id, source errors, and recursion',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'venera-cover-shortcut-',
      );
      App.dataPath = root.path;
      App.cachePath = '${root.path}/cache';
      Directory(App.cachePath).createSync(recursive: true);
      CacheManager.instance = null;
      final source = _CoverSource('cover-shortcut', error: 'offline');
      ComicSourceManager().add(source);
      try {
        await expectLater(
          ImageDownloader.loadThumbnail('cover.shortcut', source.key).toList(),
          throwsA(isA<Exception>()),
        );
        await expectLater(
          ImageDownloader.loadThumbnail(
            'cover.shortcut',
            source.key,
            'comic-1',
          ).toList(),
          throwsA(predicate((e) => e.toString().contains('offline'))),
        );
      } finally {
        ComicSourceManager().remove(source.key);
      }

      final recursive = _CoverSource('cover-recursive', cover: 'cover.again');
      ComicSourceManager().add(recursive);
      try {
        await expectLater(
          ImageDownloader.loadThumbnail(
            'cover.shortcut',
            recursive.key,
            'comic-2',
          ).toList(),
          throwsA(predicate((e) => e.toString().contains('recursion'))),
        );
      } finally {
        ComicSourceManager().remove(recursive.key);
        try {
          await CacheManager().ready;
        } catch (_) {}
        CacheManager.instance = null;
        await root.delete(recursive: true);
      }
    },
  );

  test('thumbnail headers are copied before mutation', () async {
    final headers = <String, dynamic>{'x-test': '1'};
    final source = _HeaderSource('header-copy', headers);
    ComicSourceManager().add(source);
    final root = await Directory.systemTemp.createTemp('venera-thumb-headers-');
    App.dataPath = root.path;
    App.cachePath = '${root.path}/cache';
    CacheManager.instance = null;
    final prevProxy = appdata.settings['proxy'];
    appdata.settings['proxy'] = 'direct';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final subscription = server.listen((request) async {
      request.response.add(_png);
      await request.response.close();
    });
    try {
      await ImageDownloader.loadThumbnail(
        'http://127.0.0.1:${server.port}/a.png',
        source.key,
      ).toList();
      expect(headers.containsKey('user-agent'), isFalse);
    } finally {
      ComicSourceManager().remove(source.key);
      await subscription.cancel();
      await server.close(force: true);
      CacheManager.instance = null;
      appdata.settings['proxy'] = prevProxy;
      await root.delete(recursive: true);
    }
  });

  test('ComicDetails json keeps subtitle, comments, stars, and maxPage', () {
    final details = ComicDetails.fromJson({
      'title': 'Title',
      'subTitle': 'Author',
      'cover': 'c',
      'tags': <String, dynamic>{},
      'sourceKey': 's',
      'comicId': '1',
      'commentsCount': 7,
      'stars': 4.5,
      'maxPage': 12,
    });
    expect(details.subTitle, 'Author');
    expect(details.commentCount, 7);
    final json = details.toJson();
    expect(json['subtitle'], 'Author');
    expect(json['commentCount'], 7);
    expect(json['stars'], 4.5);
    expect(json['maxPage'], 12);
    final restored = ComicDetails.fromJson(json);
    expect(restored.subTitle, 'Author');
    expect(restored.commentCount, 7);
    expect(restored.stars, 4.5);
    expect(restored.maxPage, 12);
  });

  test('empty grouped chapters have length 0', () {
    expect(const ComicChapters.grouped({}).length, 0);
  });

  test('PageJumpTarget.parse handles missing and extra colons', () {
    expect(PageJumpTarget.parse('src', 'search').page, 'search');
    expect(
      PageJumpTarget.parse('src', 'search:a:b:c').attributes?['text'],
      'a:b:c',
    );
    expect(
      PageJumpTarget.parse('src', 'category:foo:bar').attributes?['category'],
      'foo:bar',
    );
    expect(PageJumpTarget.parse('src', 'category').page, 'category');
  });

  test('history refresh cache is bounded', () {
    HistoryImageProvider.clearRefreshCacheForTesting();
    for (var i = 0; i < 300; i++) {
      HistoryImageProvider.rememberRefreshForTesting('k$i');
    }
    expect(HistoryImageProvider.refreshCacheSizeForTesting, 256);
    HistoryImageProvider.clearRefreshCacheForTesting();
  });

  test(
    'image loader surfaces text payloads instead of swallowing them',
    () async {
      final root = await Directory.systemTemp.createTemp('venera-image-text-');
      App.dataPath = root.path;
      App.cachePath = '${root.path}/cache';
      Directory(App.cachePath).createSync(recursive: true);
      CacheManager.instance = null;
      addTearDown(() async {
        try {
          await CacheManager().ready;
        } catch (_) {}
        CacheManager.instance = null;
        await root.delete(recursive: true);
      });
      final provider = _ProbeImageProvider(
        () async => Uint8List.fromList(utf8.encode('not an image')),
        'text-payload',
      );
      final completer = Completer<Object>();
      final stream = provider.resolve(ImageConfiguration.empty);
      late ImageStreamListener listener;
      listener = ImageStreamListener(
        (image, sync) {
          if (!completer.isCompleted) {
            completer.complete(StateError('decoded unexpectedly'));
          }
        },
        onError: (error, stack) {
          if (!completer.isCompleted) completer.complete(error);
        },
      );
      stream.addListener(listener);
      final error = await completer.future.timeout(const Duration(seconds: 5));
      stream.removeListener(listener);
      expect(error.toString(), contains('Expected image data, but got text'));
    },
  );

  test('handshake failures retry instead of aborting immediately', () async {
    final provider = _ProbeImageProvider(() async {
      throw Exception('handshake failed');
    }, 'handshake-retry');
    final completer = Completer<Object>();
    final stream = provider.resolve(ImageConfiguration.empty);
    late ImageStreamListener listener;
    listener = ImageStreamListener(
      (image, sync) {},
      onError: (error, stack) {
        if (!completer.isCompleted) completer.complete(error);
      },
    );
    stream.addListener(listener);
    await Future<void>.delayed(const Duration(milliseconds: 2300));
    expect(provider.calls, greaterThan(1));
    stream.removeListener(listener);
  });
}

class _HeaderSource extends Fake implements ComicSource {
  _HeaderSource(this.key, this.headers);

  @override
  final String key;

  final Map<String, dynamic> headers;

  @override
  Map<String, dynamic> Function(String url)? get getThumbnailLoadingConfig =>
      (url) => <String, dynamic>{'headers': headers};
}
