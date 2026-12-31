import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/consts.dart';
import 'package:venera/init.dart';
import 'package:venera/utils/image.dart';
import 'package:venera/utils/file_type.dart';

import 'app_dio.dart';

abstract class ImageDownloader {
  static Map<String, dynamic> _copyHeaders(Object? headers) {
    if (headers is Map) {
      return Map<String, dynamic>.from(headers);
    }
    return <String, dynamic>{};
  }

  static bool _isCacheableSourceKey(String? sourceKey) =>
      sourceKey == null || !isUnknownSourceKey(sourceKey);

  static Future<String?> _resolveSourceKey(String? sourceKey) async {
    if (sourceKey == null ||
        sourceKey == 'local' ||
        !isUnknownSourceKey(sourceKey)) {
      return sourceKey;
    }
    if (ComicSourceManager().isInitializing) {
      try {
        await ensureComicSourcesInitialized();
      } catch (_) {
        // Offline or failed source init should not hang image loads.
      }
    }
    return resolveSourceKeyForComicType(
      comicTypeFromSourceKey(sourceKey),
      fallbackSourceKey: sourceKey,
    );
  }

  static Stream<ImageDownloadProgress> loadThumbnail(
    String url,
    String? sourceKey, [
    String? cid,
  ]) async* {
    sourceKey = await _resolveSourceKey(sourceKey);
    final canCache = _isCacheableSourceKey(sourceKey);
    final cacheKey = "$url@$sourceKey${cid != null ? '@$cid' : ''}";
    final data = canCache ? await CacheManager().readCache(cacheKey) : null;

    if (data != null) {
      if (detectFileType(data).mime.startsWith('image/')) {
        yield ImageDownloadProgress(
          currentBytes: data.length,
          totalBytes: data.length,
          imageBytes: data,
        );
        return;
      } else {
        await CacheManager().delete(cacheKey);
      }
    }

    JSInvokable? onResponseCallback;
    var configs = <String, dynamic>{};
    try {
      if (sourceKey != null) {
        var comicSource = ComicSource.find(sourceKey);
        configs = comicSource?.getThumbnailLoadingConfig?.call(url) ?? {};
      }
      final rawOnResponse = configs.remove('onResponse');
      if (rawOnResponse is JSInvokable) {
        onResponseCallback = rawOnResponse;
      }
      configs['headers'] = _copyHeaders(configs['headers']);
      if (configs['headers']['user-agent'] == null &&
          configs['headers']['User-Agent'] == null) {
        configs['headers']['user-agent'] = webUA;
      }

      final resolvedUrl = (configs['url'] as String?) ?? url;
      if (resolvedUrl.startsWith('cover.') && sourceKey != null) {
        if (cid == null || cid.isEmpty) {
          throw Exception('Missing comic id for cover shortcut');
        }
        var comicSource = ComicSource.find(sourceKey);
        if (comicSource != null) {
          final loader = comicSource.loadComicInfo;
          if (loader == null) {
            throw Exception('Comic source cannot load comic info');
          }
          var comicInfo = await loader(cid);
          if (comicInfo.error) {
            throw Exception(
              comicInfo.errorMessage ?? 'Failed to load comic info',
            );
          }
          final cover = comicInfo.data.cover;
          if (cover.startsWith('cover.')) {
            throw Exception('Cover shortcut recursion');
          }
          yield* loadThumbnail(cover, sourceKey, cid);
          return;
        }
      }

      var dio = AppDio(
        BaseOptions(
          headers: Map<String, dynamic>.from(configs['headers']),
          method: configs['method'] ?? 'GET',
          responseType: ResponseType.stream,
        ),
      );

      String requestUrl = configs['url'] ?? url;
      if (requestUrl.startsWith('//')) {
        requestUrl = 'https:$requestUrl';
      }
      var req = await dio.request<ResponseBody>(
        requestUrl,
        data: configs['data'],
      );
      if ((req.statusCode ?? 0) >= 400) {
        throw Exception("Invalid Status Code: ${req.statusCode}");
      }
      var stream = req.data?.stream ?? (throw "Error: Empty response body.");
      int? expectedBytes = req.data!.contentLength;
      if (expectedBytes == -1) {
        expectedBytes = null;
      }
      final buffer = BytesBuilder(copy: false);
      var receivedBytes = 0;
      await for (var data in stream) {
        buffer.add(data);
        receivedBytes += data.length;
        if (expectedBytes != null) {
          yield ImageDownloadProgress(
            currentBytes: receivedBytes,
            totalBytes: expectedBytes,
          );
        }
      }

      var imageBytes = buffer.takeBytes();

      if (onResponseCallback != null) {
        final callback = onResponseCallback;
        onResponseCallback = null;
        try {
          dynamic result = callback([imageBytes]);
          if (result is Future) {
            result = await result;
          }
          if (result is! List<int>) {
            throw "Error: Invalid onResponse result.";
          }
          imageBytes = result is Uint8List
              ? result
              : Uint8List.fromList(result);
        } finally {
          callback.free();
        }
      }

      if (!detectFileType(imageBytes).mime.startsWith('image/')) {
        throw const FormatException(
          'Thumbnail response or processing result is not an image',
        );
      }
      if (canCache) {
        await CacheManager().writeCache(cacheKey, imageBytes);
      }
      yield ImageDownloadProgress(
        currentBytes: imageBytes.length,
        totalBytes: imageBytes.length,
        imageBytes: imageBytes,
      );
    } finally {
      onResponseCallback?.free();
      JSRef.freeRecursive(configs);
    }
  }

  static final _loadingImages =
      <String, _StreamWrapper<ImageDownloadProgress>>{};

  /// Cancel all loading images.
  static void cancelAllLoadingImages() {
    for (var wrapper in _loadingImages.values) {
      wrapper.cancel();
    }
    _loadingImages.clear();
  }

  /// Cancel in-flight image downloads belonging to a single comic chapter.
  static void cancelLoadingImagesForChapter({
    required String? sourceKey,
    required String cid,
    required String eid,
  }) {
    final suffix = '@$sourceKey@$cid@$eid';
    final keysToCancel = _loadingImages.keys
        .where((key) => key.endsWith(suffix))
        .toList();
    for (final key in keysToCancel) {
      _loadingImages.remove(key)?.cancel();
    }
  }

  /// Invalidate both an in-flight download and its processed disk cache.
  static Future<void> invalidateComicImage(
    String imageKey,
    String? sourceKey,
    String cid,
    String eid,
  ) async {
    final rawKey = '$imageKey@$sourceKey@$cid@$eid';
    _loadingImages.remove(rawKey)?.cancel();
    final resolvedSourceKey = await _resolveSourceKey(sourceKey);
    final resolvedKey = '$imageKey@$resolvedSourceKey@$cid@$eid';
    if (resolvedKey != rawKey) {
      _loadingImages.remove(resolvedKey)?.cancel();
      await CacheManager().delete(resolvedKey);
    }
    await CacheManager().delete(rawKey);
  }

  /// Load a comic image from the network or cache.
  /// The function will prevent multiple requests for the same image.
  static Stream<ImageDownloadProgress> loadComicImage(
    String imageKey,
    String? sourceKey,
    String cid,
    String eid,
  ) {
    final cacheKey = "$imageKey@$sourceKey@$cid@$eid";
    if (_loadingImages.containsKey(cacheKey)) {
      return _loadingImages[cacheKey]!.stream;
    }
    late final _StreamWrapper<ImageDownloadProgress> stream;
    stream = _StreamWrapper<ImageDownloadProgress>(
      _loadComicImage(
        imageKey,
        sourceKey,
        cid,
        eid,
        isCurrent: () =>
            identical(_loadingImages[cacheKey], stream) && !stream.isClosed,
      ),
      (wrapper) {
        if (identical(_loadingImages[cacheKey], wrapper)) {
          _loadingImages.remove(cacheKey);
        }
      },
    );
    _loadingImages[cacheKey] = stream;
    return stream.stream;
  }

  static Stream<ImageDownloadProgress> loadComicImageUnwrapped(
    String imageKey,
    String? sourceKey,
    String cid,
    String eid, {
    bool cacheResult = true,
    bool useCache = true,
  }) {
    return _loadComicImage(
      imageKey,
      sourceKey,
      cid,
      eid,
      cacheResult: cacheResult,
      useCache: useCache,
    );
  }

  static Stream<ImageDownloadProgress> _loadComicImage(
    String imageKey,
    String? sourceKey,
    String cid,
    String eid, {
    bool cacheResult = true,
    bool useCache = true,
    bool Function()? isCurrent,
  }) async* {
    sourceKey = await _resolveSourceKey(sourceKey);
    final canCache = _isCacheableSourceKey(sourceKey);
    final cacheKey = "$imageKey@$sourceKey@$cid@$eid";
    final data = useCache && canCache
        ? await CacheManager().readCache(cacheKey)
        : null;

    if (data != null) {
      if (detectFileType(data).mime.startsWith('image/')) {
        yield ImageDownloadProgress(
          currentBytes: data.length,
          totalBytes: data.length,
          imageBytes: data,
        );
        return;
      } else {
        await CacheManager().delete(cacheKey);
      }
    }

    var configs = <String, dynamic>{};
    if (sourceKey != null) {
      var comicSource = ComicSource.find(sourceKey);
      configs =
          (await comicSource?.getImageLoadingConfig?.call(
            imageKey,
            cid,
            eid,
          )) ??
          {};
    }
    var retryLimit = 5;
    try {
      while (true) {
        JSInvokable? onResponseCallback;
        JSInvokable? onLoadFailedCallback;
        try {
          final rawOnResponse = configs.remove('onResponse');
          if (rawOnResponse is JSInvokable) {
            onResponseCallback = rawOnResponse;
          }
          final rawOnLoadFailed = configs.remove('onLoadFailed');
          if (rawOnLoadFailed is JSInvokable) {
            onLoadFailedCallback = rawOnLoadFailed;
          }

          configs['headers'] = _copyHeaders(configs['headers']);
          configs['headers']['user-agent'] ??=
              configs['headers']['User-Agent'] ?? webUA;

          var dio = AppDio(
            BaseOptions(
              headers: Map<String, dynamic>.from(configs['headers'] as Map),
              method: configs['method'] ?? 'GET',
              responseType: ResponseType.stream,
            ),
          );

          var req = await dio.request<ResponseBody>(
            configs['url'] ?? imageKey,
            data: configs['data'],
          );
          if ((req.statusCode ?? 0) >= 400) {
            throw Exception("Invalid Status Code: ${req.statusCode}");
          }
          var stream =
              req.data?.stream ?? (throw "Error: Empty response body.");
          int? expectedBytes = req.data!.contentLength;
          if (expectedBytes == -1) {
            expectedBytes = null;
          }
          final buffer = BytesBuilder(copy: false);
          var receivedBytes = 0;
          await for (var data in stream) {
            buffer.add(data);
            receivedBytes += data.length;
            yield ImageDownloadProgress(
              currentBytes: receivedBytes,
              totalBytes: expectedBytes,
            );
          }

          var imageData = buffer.takeBytes();

          if (onResponseCallback != null) {
            final callback = onResponseCallback;
            onResponseCallback = null;
            try {
              dynamic result = callback([imageData]);
              if (result is Future) result = await result;
              if (result is! List<int>)
                throw "Error: Invalid onResponse result.";
              imageData = result is Uint8List
                  ? result
                  : Uint8List.fromList(result);
            } finally {
              callback.free();
            }
          }

          if (configs['modifyImage'] != null) {
            var newData = await modifyImageWithScript(
              imageData,
              configs['modifyImage'],
            );
            imageData = newData;
          }

          if (!detectFileType(imageData).mime.startsWith('image/')) {
            throw const FormatException(
              'Image response or processing result is not an image',
            );
          }
          if (cacheResult && canCache && (isCurrent?.call() ?? true)) {
            await CacheManager().writeCache(cacheKey, imageData);
          }
          yield ImageDownloadProgress(
            currentBytes: imageData.length,
            totalBytes: imageData.length,
            imageBytes: imageData,
          );
          return;
        } catch (e) {
          if (retryLimit < 0 || onLoadFailedCallback == null) {
            rethrow;
          }
          final callback = onLoadFailedCallback;
          onLoadFailedCallback = null;
          Map<String, dynamic>? newConfig;
          try {
            dynamic result = callback([]);
            if (result is Future) {
              result = await result;
            }
            if (result is Map<String, dynamic>) {
              newConfig = result;
            }
          } finally {
            callback.free();
          }
          if (newConfig == null) {
            rethrow;
          }
          JSRef.freeRecursive(configs);
          configs = newConfig;
          retryLimit--;
        } finally {
          onResponseCallback?.free();
          onLoadFailedCallback?.free();
        }
      }
    } finally {
      JSRef.freeRecursive(configs);
    }
  }
}

/// A wrapper class for a stream that
/// allows multiple listeners to listen to the same stream.
class _StreamWrapper<T> {
  final Stream<T> _stream;

  final List<StreamController<T>> controllers = [];

  final void Function(_StreamWrapper<T> wrapper) onClosed;

  StreamSubscription<T>? _subscription;

  bool isClosed = false;

  _StreamWrapper(this._stream, this.onClosed) {
    _listen();
  }

  void _listen() {
    _subscription = _stream.listen(
      (data) {
        if (isClosed) return;
        for (var controller in List<StreamController<T>>.from(controllers)) {
          if (!controller.isClosed) {
            controller.add(data);
          }
        }
      },
      onError: (Object e, StackTrace st) {
        for (var controller in List<StreamController<T>>.from(controllers)) {
          if (!controller.isClosed) {
            controller.addError(e, st);
          }
        }
        _finish();
      },
      onDone: _finish,
      cancelOnError: true,
    );
  }

  void _finish() {
    if (isClosed) return;
    isClosed = true;
    final cancel = _subscription?.cancel();
    _subscription = null;
    if (cancel != null) {
      unawaited(cancel.catchError((Object _) {}));
    }
    for (var controller in List<StreamController<T>>.from(controllers)) {
      if (!controller.isClosed) {
        controller.close();
      }
    }
    controllers.clear();
    onClosed(this);
  }

  Stream<T> get stream {
    if (isClosed) {
      throw Exception('Stream is closed');
    }
    var controller = StreamController<T>();
    controllers.add(controller);
    controller.onCancel = () {
      controllers.remove(controller);
      if (controllers.isEmpty) {
        cancel();
      }
    };
    return controller.stream;
  }

  void cancel() {
    _finish();
  }
}

class ImageDownloadProgress {
  final int currentBytes;

  final int? totalBytes;

  final Uint8List? imageBytes;

  const ImageDownloadProgress({
    required this.currentBytes,
    required this.totalBytes,
    this.imageBytes,
  });
}
