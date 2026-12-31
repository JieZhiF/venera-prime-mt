import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:venera/foundation/app.dart';
import 'package:venera/network/app_dio.dart';
import 'package:venera/network/cookie_jar.dart';

class NetworkCache {
  final Uri uri;

  final Map<String, dynamic> requestHeaders;

  final Map<String, List<String>> responseHeaders;

  final Object? data;

  final DateTime time;

  final int size;

  const NetworkCache({
    required this.uri,
    required this.requestHeaders,
    required this.responseHeaders,
    required this.data,
    required this.time,
    required this.size,
  });
}

class NetworkCacheManager implements Interceptor {
  NetworkCacheManager._();

  static final NetworkCacheManager instance = NetworkCacheManager._();

  factory NetworkCacheManager() => instance;

  final Map<String, NetworkCache> _cache = {};

  int size = 0;

  NetworkCache? getCache(Uri uri) {
    NetworkCache? found;
    for (final cache in _cache.values) {
      if (cache.uri != uri) continue;
      if (found == null || !cache.time.isBefore(found.time)) {
        found = cache;
      }
    }
    return found;
  }

  /// All cached variants for [uri], newest first.
  ///
  /// Cache entries are keyed by URI and request headers, so the same chapter
  /// URL can have more than one stored body.
  List<NetworkCache> cachesForUri(Uri uri) {
    final found = <NetworkCache>[
      for (final cache in _cache.values)
        if (cache.uri == uri) cache,
    ];
    found.sort((a, b) => b.time.compareTo(a.time));
    return found;
  }

  NetworkCache? _getCacheFor(Uri uri, Map<String, dynamic> headers) {
    return _cache[_entryKey(uri, headers)];
  }

  static const _maxCacheSize = 10 * 1024 * 1024;

  static const _ignoredCacheKeyHeaders = {
    'cache-time',
    'prevent-parallel',
    'date',
    'connection',
  };

  static String _entryKey(Uri uri, Map<String, dynamic> headers) {
    final entries = <String, String>{};
    headers.forEach((key, value) {
      final lower = key.toLowerCase();
      if (_ignoredCacheKeyHeaders.contains(lower)) return;
      entries[lower] = value is Iterable
          ? value.map((e) => e.toString()).join(',')
          : value.toString();
    });
    final keys = entries.keys.toList()..sort();
    return '$uri\n${[for (final key in keys) '$key=${entries[key]}'].join('\n')}';
  }

  static Map<String, dynamic> _copyRequestHeaders(
    Map<String, dynamic> headers,
  ) {
    return headers.map((key, value) {
      if (value is List) {
        return MapEntry(key, List<dynamic>.from(value));
      }
      return MapEntry(key, value);
    });
  }

  static Object? _copyData(Object? data) {
    if (data is Uint8List) return Uint8List.fromList(data);
    if (data is List<int>) return List<int>.from(data);
    return data;
  }

  static NetworkCache _copyCache(NetworkCache cache) {
    return NetworkCache(
      uri: cache.uri,
      requestHeaders: _copyRequestHeaders(cache.requestHeaders),
      responseHeaders: _stripSetCookieHeaders(cache.responseHeaders),
      data: _copyData(cache.data),
      time: cache.time,
      size: cache.size,
    );
  }

  void setCache(NetworkCache cache) {
    final stored = _copyCache(cache);
    _removeCacheEntry(stored.uri, stored.requestHeaders);
    if (stored.size > _maxCacheSize) {
      return;
    }
    while (_cache.isNotEmpty && size + stored.size > _maxCacheSize) {
      size -= _cache.values.first.size;
      _cache.remove(_cache.keys.first);
    }
    _cache[_entryKey(stored.uri, stored.requestHeaders)] = stored;
    size += stored.size;
  }

  void _removeCacheEntry(Uri uri, Map<String, dynamic> headers) {
    final key = _entryKey(uri, headers);
    final cache = _cache[key];
    if (cache != null) {
      size -= cache.size;
    }
    _cache.remove(key);
  }

  void removeCache(Uri uri) {
    final keys = _cache.entries
        .where((entry) => entry.value.uri == uri)
        .map((entry) => entry.key)
        .toList();
    for (final key in keys) {
      size -= _cache[key]!.size;
      _cache.remove(key);
    }
  }

  void clear() {
    _cache.clear();
    size = 0;
  }

  static String? _headerValue(Map<String, dynamic> headers, String name) {
    final lower = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == lower) {
        return entry.value?.toString();
      }
    }
    return null;
  }

  static void _stripInternalHeaders(Map<String, dynamic> headers) {
    headers.removeWhere((key, _) => key.toLowerCase() == 'cache-time');
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    if (err.requestOptions.method != "GET") {
      return handler.next(err);
    }
    return handler.next(err);
  }

  static Map<String, List<String>> _stripSetCookieHeaders(
    Map<String, List<String>> headers,
  ) {
    final cleaned = <String, List<String>>{};
    headers.forEach((key, value) {
      final lower = key.toLowerCase();
      if (lower == 'set-cookie' || lower == 'set-cookie2') {
        return;
      }
      cleaned[key] = List<String>.from(value);
    });
    return cleaned;
  }

  static bool _isCacheControlUncacheable(Headers headers) {
    final values = headers['cache-control'];
    if (values == null || values.isEmpty) return false;
    for (final header in values) {
      for (final rawDirective in header.split(',')) {
        final directive = rawDirective.trim().toLowerCase();
        final name = directive.split('=').first.trim();
        if (name == 'no-store' || name == 'private') {
          return true;
        }
      }
    }
    return false;
  }

  static bool _isSameOrigin(Uri a, Uri b) {
    int effectivePort(Uri uri) => uri.hasPort
        ? uri.port
        : (uri.scheme.toLowerCase() == 'https' ? 443 : 80);
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        effectivePort(a) == effectivePort(b);
  }

  static Headers _buildCachedHeaders(NetworkCache cache) {
    return Headers.fromMap(_stripSetCookieHeaders(cache.responseHeaders))
      ..set('venera-cache', 'true');
  }

  @visibleForTesting
  static RequestOptions buildHeadRevalidationOptionsForTesting(
    RequestOptions options,
  ) => _buildHeadRevalidationOptions(options);

  static RequestOptions _buildHeadRevalidationOptions(RequestOptions options) {
    final headers = Map<String, dynamic>.from(options.headers);
    headers.removeWhere((key, _) => key.toLowerCase() == 'cache-time');
    if (options.extra.containsKey(CookieManagerSql.extraOriginalCookieHeader)) {
      headers.removeWhere((key, _) => key.toLowerCase() == 'cookie');
      final originalCookie =
          options.extra[CookieManagerSql.extraOriginalCookieHeader];
      if (originalCookie != null && originalCookie.toString().isNotEmpty) {
        headers['cookie'] = originalCookie;
      }
    } else if (App.isInitialized && SingleInstanceCookieJar.instance != null) {
      headers.removeWhere((key, _) => key.toLowerCase() == 'cookie');
    }
    final extra = Map<String, dynamic>.from(options.extra)
      ..remove(CookieManagerSql.extraOriginalCookieHeader);
    return options.copyWith(
      method: 'HEAD',
      headers: headers,
      responseType: ResponseType.bytes,
      extra: extra,
    );
  }

  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    if (options.method != "GET") {
      return handler.next(options);
    }
    var cache = _getCacheFor(options.uri, options.headers);
    final cacheTime = _headerValue(options.headers, 'cache-time');
    if (cache == null ||
        !compareHeaders(options.headers, cache.requestHeaders)) {
      _stripInternalHeaders(options.headers);
      return handler.next(options);
    } else {
      if (cacheTime == 'no') {
        _stripInternalHeaders(options.headers);
        _removeCacheEntry(options.uri, cache.requestHeaders);
        return handler.next(options);
      }
    }
    var time = DateTime.now();
    var diff = time.difference(cache.time);
    if (cacheTime == 'long' && diff < const Duration(hours: 6)) {
      return handler.resolve(
        Response(
          requestOptions: options,
          data: _copyData(cache.data),
          headers: _buildCachedHeaders(cache),
          statusCode: 200,
        ),
      );
    } else if (diff < const Duration(seconds: 5)) {
      return handler.resolve(
        Response(
          requestOptions: options,
          data: _copyData(cache.data),
          headers: _buildCachedHeaders(cache),
          statusCode: 200,
        ),
      );
    } else if (diff < const Duration(hours: 2)) {
      var o = _buildHeadRevalidationOptions(options);
      var dio = AppDio();
      try {
        var response = await dio.fetch<Object?>(o);
        if (response.statusCode == 200 &&
            compareHeaders(cache.responseHeaders, response.headers.map)) {
          return handler.resolve(
            Response(
              requestOptions: options,
              data: _copyData(cache.data),
              headers: _buildCachedHeaders(cache),
              statusCode: 200,
            ),
          );
        }
      } catch (_) {
        // A failed freshness check should fall back to the original GET.
      } finally {
        dio.close();
      }
    }
    _removeCacheEntry(options.uri, cache.requestHeaders);
    _stripInternalHeaders(options.headers);
    handler.next(options);
  }

  static bool compareHeaders(Map<String, dynamic> a, Map<String, dynamic> b) {
    a = Map.from(a);
    b = Map.from(b);
    const shouldIgnore = {
      'cache-time',
      'prevent-parallel',
      'date',
      'x-varnish',
      'cf-ray',
      'connection',
      'vary',
      'content-encoding',
      'report-to',
      'server-timing',
      'set-cookie',
      'set-cookie2',
      'cf-cache-status',
      'cf-request-id',
    };
    a.removeWhere((key, _) => shouldIgnore.contains(key.toLowerCase()));
    b.removeWhere((key, _) => shouldIgnore.contains(key.toLowerCase()));
    if (a.length != b.length) {
      return false;
    }
    for (var key in a.keys) {
      if (a[key] is List && b[key] is List) {
        if (a[key].length != b[key].length) {
          return false;
        }
        for (var i = 0; i < a[key].length; i++) {
          if (a[key][i] != b[key][i]) {
            return false;
          }
        }
      } else if (a[key] != b[key]) {
        return false;
      }
    }
    return true;
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    if (response.requestOptions.method != "GET") {
      return handler.next(response);
    }
    if (response.statusCode != null && response.statusCode! >= 400) {
      return handler.next(response);
    }
    if (_isCacheControlUncacheable(response.headers)) {
      _removeCacheEntry(response.realUri, response.requestOptions.headers);
      return handler.next(response);
    }
    final targetUri = response.realUri;
    if (response.redirects.isNotEmpty &&
        !_isSameOrigin(response.requestOptions.uri, targetUri)) {
      return handler.next(response);
    }
    var size = _calculateSize(response.data);
    if (size != null && size < 1024 * 1024 && size > 0) {
      var cache = NetworkCache(
        uri: targetUri,
        requestHeaders: _copyRequestHeaders(response.requestOptions.headers),
        responseHeaders: _stripSetCookieHeaders(response.headers.map),
        data: _copyData(response.data),
        time: DateTime.now(),
        size: size,
      );
      setCache(cache);
    }
    handler.next(response);
  }

  static int? _calculateSize(Object? data) {
    if (data == null) {
      return 0;
    }
    if (data is List<int>) {
      return data.length;
    }
    if (data is Uint8List) {
      return data.length;
    }
    if (data is String) {
      if (data.trim().isEmpty) {
        return 0;
      }
      if (data.length < 512 && data.contains("IP address")) {
        return 0;
      }
      return data.length * 4;
    }
    if (data is Map) {
      return data.toString().length * 4;
    }
    return null;
  }
}
