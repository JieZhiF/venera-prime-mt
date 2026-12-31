import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/image_provider/cached_image.dart';
import 'package:venera/foundation/image_provider/image_favorites_provider.dart';
import 'package:venera/foundation/image_provider/local_favorite_image.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/network/app_dio.dart';
import 'package:venera/network/cache.dart';
import 'package:venera/network/cookie_jar.dart';
import 'package:venera/network/download.dart';
import 'package:venera/network/file_downloader.dart';
import 'package:venera/network/images.dart';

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

class _CapturingResponseHandler extends ResponseInterceptorHandler {
  Response<dynamic>? forwarded;

  @override
  void next(Response<dynamic> response) {
    forwarded = response;
  }
}

class _FakePagesSource extends Fake implements ComicSource {
  _FakePagesSource(this.key, this._loader);

  @override
  final String key;

  final LoadComicPagesFunc _loader;

  @override
  LoadComicPagesFunc? get loadComicPages => _loader;
}

class _RetryStopImageFavoritesProvider extends ImageFavoritesProvider {
  _RetryStopImageFavoritesProvider(super.imageFavorite, this.onGetImageKey);

  final Future<String> Function() onGetImageKey;

  @override
  Future<Uint8List?> getImageFromLocal() async => null;

  @override
  Future<Uint8List?> readFromCache() async => null;

  @override
  Future<Uint8List> getImageFromNetwork(
    String imageKey,
    chunkEvents,
    checkStop,
  ) async {
    throw StateError('network failed');
  }

  @override
  Future<String> getImageKey() => onGetImageKey();
}

class _AllowLoopbackHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CookieManagerSql redirects', () {
    test(
      'saves intermediate redirect cookies under hop URI and final cookies under realUri',
      () async {
        final dir = await Directory.systemTemp.createTemp('venera-redir-cookie-');
        final jar = CookieJarSql('${dir.path}/cookies.db');
        final manager = CookieManagerSql(jar);
        try {
          final startUri = Uri.parse('https://origin-a.example/start');
          final finalUri = Uri.parse('https://origin-b.example/final');
          final response = Response<String>(
            requestOptions: RequestOptions(path: startUri.toString()),
            redirects: [RedirectRecord(302, 'GET', finalUri)],
            isRedirect: true,
            statusCode: 200,
            headers: Headers.fromMap({
              'set-cookie': ['final_sid=b123; Path=/'],
            }),
            extra: {
              RHttpAdapter.extraRedirectSetCookies: [
                MapEntry<Uri, List<String>>(startUri, [
                  'hop_sid=a456; Path=/',
                ]),
              ],
            },
          );
          final handler = _CapturingResponseHandler();
          manager.onResponse(response, handler);

          expect(handler.forwarded, same(response));
          final originACookies = jar
              .loadForRequest(Uri.parse('https://origin-a.example/'))
              .map((c) => '${c.name}=${c.value}')
              .toList();
          final originBCookies = jar
              .loadForRequest(Uri.parse('https://origin-b.example/'))
              .map((c) => '${c.name}=${c.value}')
              .toList();
          expect(originACookies, ['hop_sid=a456']);
          expect(originBCookies, ['final_sid=b123']);
        } finally {
          jar.dispose();
          await dir.delete(recursive: true);
        }
      },
    );

    test('onRequest merges Cookie header case-insensitively and stores original', () async {
      final dir = await Directory.systemTemp.createTemp('venera-cookie-case-');
      final jar = CookieJarSql('${dir.path}/cookies.db');
      final manager = CookieManagerSql(jar);
      try {
        final uri = Uri.parse('https://case.example/path');
        jar.saveFromResponse(uri, [Cookie('jar_c', '1')..path = '/']);
        final options = RequestOptions(
          path: uri.toString(),
          headers: {'Cookie': 'caller_c=2'},
        );
        final handler = _CapturingRequestHandler();
        manager.onRequest(options, handler);

        final cookieKeys = options.headers.keys
            .where((key) => key.toLowerCase() == 'cookie')
            .toList();
        expect(cookieKeys, hasLength(1));
        expect(options.headers['cookie'], 'caller_c=2; jar_c=1');
        expect(
          options.extra[CookieManagerSql.extraOriginalCookieHeader],
          'caller_c=2',
        );
      } finally {
        jar.dispose();
        await dir.delete(recursive: true);
      }
    });
  });

  group('NetworkCacheManager security & revalidation', () {
    setUp(() => NetworkCacheManager().clear());
    tearDown(() => NetworkCacheManager().clear());

    test('ignores Cache-Control no-store and private responses', () {
      final cache = NetworkCacheManager();
      for (final directive in ['no-store', 'private', 'max-age=60, no-store']) {
        final uri = Uri.parse('https://cache.example/${directive.hashCode}');
        cache.setCache(
          NetworkCache(
            uri: uri,
            requestHeaders: const {},
            responseHeaders: const {},
            data: 'old',
            time: DateTime.now(),
            size: 12,
          ),
        );
        final response = Response<String>(
          requestOptions: RequestOptions(path: uri.toString()),
          statusCode: 200,
          data: 'secret',
          headers: Headers.fromMap({
            'cache-control': [directive],
          }),
        );
        cache.onResponse(response, _CapturingResponseHandler());
        expect(
          cache.getCache(uri),
          isNull,
          reason: 'directive "$directive" should not be cached',
        );
      }
    });

    test('strips Set-Cookie on store and on replay', () {
      final cache = NetworkCacheManager();
      final uri = Uri.parse('https://cache.example/login-page');
      final response = Response<String>(
        requestOptions: RequestOptions(path: uri.toString()),
        statusCode: 200,
        data: 'ok',
        headers: Headers.fromMap({
          'set-cookie': ['sid=secret; HttpOnly'],
          'set-cookie2': ['sid2=secret'],
          'x-custom': ['keep'],
        }),
      );
      cache.onResponse(response, _CapturingResponseHandler());
      final stored = cache.getCache(uri);
      expect(stored, isNotNull);
      expect(stored!.responseHeaders.containsKey('set-cookie'), isFalse);
      expect(stored.responseHeaders.containsKey('set-cookie2'), isFalse);
      expect(stored.responseHeaders['x-custom'], ['keep']);

      // Also verify direct setCache containing Set-Cookie is stripped on replay.
      cache.setCache(
        NetworkCache(
          uri: uri,
          requestHeaders: const {},
          responseHeaders: {
            'Set-Cookie': ['stale=1'],
            'x-custom': ['keep'],
          },
          data: 'ok',
          time: DateTime.now(),
          size: 8,
        ),
      );
      final reqHandler = _CapturingRequestHandler();
      cache.onRequest(RequestOptions(path: uri.toString()), reqHandler);
      expect(reqHandler.resolved, isNotNull);
      expect(reqHandler.resolved!.headers.map.containsKey('set-cookie'), isFalse);
      expect(reqHandler.resolved!.headers.value('venera-cache'), 'true');
    });

    test('skips caching cross-origin redirects and keys same-origin by realUri', () {
      final cache = NetworkCacheManager();
      final start = Uri.parse('https://a.example/start');
      final other = Uri.parse('https://b.example/final');
      cache.onResponse(
        Response<String>(
          requestOptions: RequestOptions(path: start.toString()),
          redirects: [RedirectRecord(302, 'GET', other)],
          isRedirect: true,
          statusCode: 200,
          data: 'cross-origin',
        ),
        _CapturingResponseHandler(),
      );
      expect(cache.getCache(start), isNull);
      expect(cache.getCache(other), isNull);

      final same = Uri.parse('https://a.example/final');
      cache.onResponse(
        Response<String>(
          requestOptions: RequestOptions(path: start.toString()),
          redirects: [RedirectRecord(302, 'GET', same)],
          isRedirect: true,
          statusCode: 200,
          data: 'same-origin',
        ),
        _CapturingResponseHandler(),
      );
      expect(cache.getCache(start), isNull);
      expect(cache.getCache(same)?.data, 'same-origin');
    });

    test('HEAD revalidation restores original cookie, strips cache-time, uses bytes', () {
      final options = RequestOptions(
        path: 'https://cache.example/item',
        method: 'GET',
        responseType: ResponseType.stream,
        headers: {
          'cookie': 'caller=1; jar=2',
          'cache-time': 'long',
          'x-test': 'yes',
        },
        extra: {CookieManagerSql.extraOriginalCookieHeader: 'caller=1'},
      );
      final head = NetworkCacheManager.buildHeadRevalidationOptionsForTesting(
        options,
      );
      expect(head.method, 'HEAD');
      expect(head.responseType, ResponseType.bytes);
      expect(head.headers['cookie'], 'caller=1');
      expect(head.headers.containsKey('cache-time'), isFalse);
      expect(head.headers['x-test'], 'yes');
      expect(
        head.extra.containsKey(CookieManagerSql.extraOriginalCookieHeader),
        isFalse,
      );

      final noCallerCookie = RequestOptions(
        path: 'https://cache.example/item',
        headers: {'cookie': 'jar=2'},
        extra: {CookieManagerSql.extraOriginalCookieHeader: null},
      );
      final head2 = NetworkCacheManager.buildHeadRevalidationOptionsForTesting(
        noCallerCookie,
      );
      expect(head2.headers.containsKey('cookie'), isFalse);
    });
  });

  group('FileDownloader fixes', () {
    test(
      'already-complete resume emits isFinished: true and removes .download',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final payload = List<int>.filled(64, 7);
        final subscription = server.listen((request) async {
          if (request.method == 'HEAD') {
            request.response.headers.contentLength = payload.length;
            request.response.headers.set('accept-ranges', 'bytes');
            await request.response.close();
          } else {
            request.response.statusCode = HttpStatus.internalServerError;
            await request.response.close();
          }
        });
        final dir = await Directory.systemTemp.createTemp('venera-fd-done-');
        final savePath = '${dir.path}/archive.zip';
        final statusPath = '$savePath.download';
        await File(savePath).writeAsBytes(payload);
        await File(statusPath).writeAsString('0-${payload.length}-${payload.length}');
        final oldProxy = appdata.settings['proxy'];
        appdata.settings['proxy'] = 'direct';
        try {
          final downloader = FileDownloader(
            'http://127.0.0.1:${server.port}/archive.zip',
            savePath,
          );
          final events = await HttpOverrides.runWithHttpOverrides(
            () => downloader.start().toList(),
            _AllowLoopbackHttpOverrides(),
          );
          expect(events, isNotEmpty);
          expect(events.last.isFinished, isTrue);
          expect(events.last.downloadedBytes, payload.length);
          expect(File(statusPath).existsSync(), isFalse);
        } finally {
          appdata.settings['proxy'] = oldProxy;
          await subscription.cancel();
          await server.close(force: true);
          await dir.delete(recursive: true);
        }
      },
    );

    test('single-stream download cancels cleanly without hanging or erroring', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final started = Completer<void>();
      final subscription = server.listen((request) async {
        if (request.method == 'HEAD') {
          request.response.headers.contentLength = 1024;
          await request.response.close();
          return;
        }
        request.response.headers.contentLength = 1024;
        request.response.add(List<int>.filled(64, 1));
        await request.response.flush();
        if (!started.isCompleted) started.complete();
        // Hold stream open until client cancels.
        await Future<void>.delayed(const Duration(seconds: 5));
        try {
          await request.response.close();
        } catch (_) {}
      });
      final dir = await Directory.systemTemp.createTemp('venera-fd-single-');
      final savePath = '${dir.path}/file.bin';
      final oldProxy = appdata.settings['proxy'];
      appdata.settings['proxy'] = 'direct';
      final downloader = FileDownloader(
        'http://127.0.0.1:${server.port}/file.bin',
        savePath,
      );
      final errors = <Object>[];
      final done = Completer<void>();
      final streamSub = HttpOverrides.runWithHttpOverrides(
        () => downloader.start().listen(
          (_) {},
          onError: errors.add,
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
        ),
        _AllowLoopbackHttpOverrides(),
      );
      try {
        await started.future.timeout(const Duration(seconds: 5));
        await downloader.stop().timeout(const Duration(seconds: 3));
        await done.future.timeout(const Duration(seconds: 3));
        expect(errors, isEmpty);
      } finally {
        await streamSub.cancel();
        appdata.settings['proxy'] = oldProxy;
        await subscription.cancel();
        await server.close(force: true);
        await dir.delete(recursive: true);
      }
    });
  });

  group('ArchiveDownloadTask.findCoverInDirectory', () {
    test('returns empty string for empty or subdirectory-only directories', () async {
      final dir = await Directory.systemTemp.createTemp('venera-cover-empty-');
      try {
        expect(ArchiveDownloadTask.findCoverInDirectory(dir), '');
        await Directory('${dir.path}/chapter1').create();
        expect(ArchiveDownloadTask.findCoverInDirectory(dir), '');
        await File('${dir.path}/b.png').writeAsBytes([1]);
        await File('${dir.path}/a.png').writeAsBytes([2]);
        expect(ArchiveDownloadTask.findCoverInDirectory(dir), 'a.png');
        await File('${dir.path}/cover.jpg').writeAsBytes([3]);
        expect(ArchiveDownloadTask.findCoverInDirectory(dir), 'cover.jpg');
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  group('CachedImageProvider concurrency guard', () {
    test('does not decrement loadingCount when checkStop throws while waiting', () async {
      final previous = CachedImageProvider.loadingCount;
      CachedImageProvider.loadingCount = 8;
      try {
        final provider = const CachedImageProvider('https://example.test/a.png');
        await expectLater(
          provider.load(
            StreamController(),
            () => throw StateError('stopped'),
          ),
          throwsA(isA<StateError>()),
        );
        expect(CachedImageProvider.loadingCount, 8);
      } finally {
        CachedImageProvider.loadingCount = previous;
      }
    });
  });

  group('LocalFavoriteImageProvider', () {
    test('uses deterministic SHA-256 key and does not poison cache with 0 bytes', () async {
      final dir = await Directory.systemTemp.createTemp('venera-fav-cover-');
      final prevProxy = appdata.settings['proxy'];
      App.dataPath = dir.path;
      App.cachePath = '${dir.path}/cache';
      CacheManager.instance = null;
      appdata.settings['proxy'] = 'direct';

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });

      try {
        const id = 'comic-1';
        const intKey = 42;
        const key = '$id$intKey';
        final expectedName = sha256.convert(utf8.encode(key)).toString();
        expect(LocalFavoriteImageProvider.cacheFileNameForKey(key), expectedName);

        final provider = LocalFavoriteImageProvider(
          'http://127.0.0.1:${server.port}/missing.png',
          id,
          intKey,
        );
        await expectLater(
          provider.load(StreamController(), () {}),
          throwsA(anything),
        );
        final cacheFile = File('${dir.path}/favorite_cover/$expectedName');
        expect(cacheFile.existsSync(), isFalse);

        // Verify delete removes both new SHA-256 and legacy hashCode files.
        await cacheFile.create(recursive: true);
        final legacyFile = File(
          '${dir.path}/favorite_cover/${key.hashCode}',
        );
        await legacyFile.create(recursive: true);
        LocalFavoriteImageProvider.delete(id, intKey);
        expect(cacheFile.existsSync(), isFalse);
        expect(legacyFile.existsSync(), isFalse);
      } finally {
        await subscription.cancel();
        await server.close(force: true);
        CacheManager.instance = null;
        appdata.settings['proxy'] = prevProxy;
        await dir.delete(recursive: true);
      }
    });
  });

  group('ImageFavoritesProvider fixes', () {
    test('uses UTF-8 MD5 to avoid collisions on non-ASCII characters', () {
      const a = '漫画A'; // U+6F2B U+753B
      const b = '嬫画A'; // shares low byte 0x2B with U+6F2B
      expect(
        md5.convert(a.codeUnits).toString(),
        md5.convert(b.codeUnits).toString(),
      );
      expect(
        ImageFavoritesProvider.cacheFileNameForKey(a),
        isNot(ImageFavoritesProvider.cacheFileNameForKey(b)),
      );
    });

    test('load calls checkStop before retrying getImageKey', () async {
      final favorite = ImageFavorite(
        1,
        'https://example.test/page.png',
        false,
        'ep1',
        'cid1',
        1,
        'src',
        'ep1',
      );
      var keyCalls = 0;
      var stopChecks = 0;
      final provider = _RetryStopImageFavoritesProvider(favorite, () async {
        keyCalls++;
        return 'new-key';
      });
      await expectLater(
        provider.load(null, () {
          stopChecks++;
          if (stopChecks == 3) {
            throw StateError('cancelled before retry');
          }
        }),
        throwsA(isA<StateError>()),
      );
      expect(keyCalls, 0);
    });

    test('getImageKey validates res.error and page bounds', () async {
      final source = _FakePagesSource('img-fav-err-src', (cid, eid) async {
        if (eid == 'err') return const Res.error('boom');
        return const Res(['p1', 'p2']);
      });
      ComicSourceManager().add(source);
      try {
        final errFav = ImageFavorite(
          1,
          '',
          false,
          'err',
          'cid',
          1,
          source.key,
          'err',
        );
        await expectLater(
          ImageFavoritesProvider(errFav).getImageKey(),
          throwsA('boom'),
        );

        final oobFav = ImageFavorite(
          3,
          '',
          false,
          'ok',
          'cid',
          1,
          source.key,
          'ok',
        );
        await expectLater(
          ImageFavoritesProvider(oobFav).getImageKey(),
          throwsA(isA<RangeError>()),
        );

        final validFav = ImageFavorite(
          2,
          '',
          false,
          'ok',
          'cid',
          1,
          source.key,
          'ok',
        );
        expect(await ImageFavoritesProvider(validFav).getImageKey(), 'p2');
      } finally {
        ComicSourceManager().remove(source.key);
      }
    });
  });

  group('ImageDownloader fixes', () {
    test('loadThumbnail rejects non-image payload and does not cache it', () async {
      final root = await Directory.systemTemp.createTemp('venera-thumb-mime-');
      final prevProxy = appdata.settings['proxy'];
      App.dataPath = root.path;
      App.cachePath = '${root.path}/cache';
      CacheManager.instance = null;
      appdata.settings['proxy'] = 'direct';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        request.response.write('<html>not an image</html>');
        await request.response.close();
      });
      try {
        final url = 'http://127.0.0.1:${server.port}/bad.png';
        await expectLater(
          ImageDownloader.loadThumbnail(url, null).toList(),
          throwsA(isA<FormatException>()),
        );
        expect(await CacheManager().readCache('$url@null'), isNull);
      } finally {
        await subscription.cancel();
        await server.close(force: true);
        CacheManager.instance = null;
        appdata.settings['proxy'] = prevProxy;
        await root.delete(recursive: true);
      }
    });

    test('loadComicImage cancels underlying request when all listeners cancel', () async {
      final root = await Directory.systemTemp.createTemp('venera-stream-cancel-');
      final prevProxy = appdata.settings['proxy'];
      App.dataPath = root.path;
      App.cachePath = '${root.path}/cache';
      CacheManager.instance = null;
      appdata.settings['proxy'] = 'direct';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final started = Completer<void>();
      final clientDisconnected = Completer<void>();
      final subscription = server.listen((request) async {
        request.response.headers.contentLength = 1024 * 1024;
        request.response.add(List<int>.filled(64, 9));
        await request.response.flush();
        if (!started.isCompleted) started.complete();
        try {
          await request.response.done.timeout(const Duration(seconds: 3));
        } catch (_) {}
        if (!clientDisconnected.isCompleted) clientDisconnected.complete();
      });
      try {
        final url = 'http://127.0.0.1:${server.port}/slow.png';
        final sub = ImageDownloader.loadComicImage(
          url,
          null,
          'c',
          'e',
        ).listen((_) {});
        await started.future.timeout(const Duration(seconds: 5));
        await sub.cancel();
        await clientDisconnected.future.timeout(const Duration(seconds: 5));
      } finally {
        ImageDownloader.cancelAllLoadingImages();
        await subscription.cancel();
        await server.close(force: true);
        CacheManager.instance = null;
        appdata.settings['proxy'] = prevProxy;
        await root.delete(recursive: true);
      }
    });
  });

  group('MyLogInterceptor redaction', () {
    test('redacts sensitive keys in form-encoded, JSON, and FormData bodies', () {
      final form = MyLogInterceptor.safeValue(
        'user=alice&pwd=secret1&api_key=k123&x-api-key=xk&session=s9&page=2',
      ) as String;
      expect(form, contains('user=alice'));
      expect(form, contains('page=2'));
      expect(form, contains('pwd=********'));
      expect(form, contains('api_key=********'));
      expect(form, contains('x-api-key=********'));
      expect(form, contains('session=********'));
      expect(form, isNot(contains('secret1')));
      expect(form, isNot(contains('k123')));

      final jsonStr = MyLogInterceptor.safeValue(
        jsonEncode({'user': 'bob', 'session_id': 'abc', 'sid': 'xyz'}),
      ) as String;
      expect(jsonStr, contains('"user":"bob"'));
      expect(jsonStr, contains('"session_id":"********"'));
      expect(jsonStr, contains('"sid":"********"'));
      expect(jsonStr, isNot(contains('abc')));
      expect(jsonStr, isNot(contains('xyz')));

      final fd = FormData.fromMap({'user': 'carol', 'api_key': 'secret2'});
      final safeFd = MyLogInterceptor.safeValue(fd) as Map;
      final fields = safeFd['fields'] as List;
      expect(fields, contains('user=carol'));
      expect(fields, contains('api_key=********'));
    });

    test('redacts expanded sensitive query parameters in safeUrl', () {
      final safe = MyLogInterceptor.safeUrl(
        'https://example.test/api?api_key=1&x-api-key=2&session=3&sid=4&query=visible',
      );
      expect(safe, contains('query=visible'));
      expect(safe, isNot(contains('api_key=1')));
      expect(safe, isNot(contains('x-api-key=2')));
      expect(safe, isNot(contains('session=3')));
      expect(safe, isNot(contains('sid=4')));
    });
  });
}
