import 'dart:async' show Future, StreamController, scheduleMicrotask;
import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui show Codec;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/utils/image_codec.dart';

abstract class BaseImageProvider<T extends BaseImageProvider<T>>
    extends ImageProvider<T> {
  const BaseImageProvider();

  static const int maxImagePixel = 2560 * 1440;

  @visibleForTesting
  static TargetImageSize targetSize(
    int width,
    int height, {
    required bool resize,
  }) {
    if (width <= 0 || height <= 0) return TargetImageSize();
    // Avoid oversized GPU textures even when full-resolution pages are enabled.
    var ratio = min(1.0, 8192 / max(width, height));
    if (resize && width / height >= 0.5 && width / height <= 2) {
      ratio = min(ratio, sqrt(maxImagePixel / (width * height)));
    }
    return TargetImageSize(
      width: max(1, (width * ratio).round()),
      height: max(1, (height * ratio).round()),
    );
  }

  @override
  ImageStreamCompleter loadImage(T key, ImageDecoderCallback decode) {
    final chunkEvents = StreamController<ImageChunkEvent>();
    return _CancellableImageStreamCompleter(
      codec: _loadBufferAsync(key, chunkEvents, decode),
      chunkEvents: chunkEvents.stream,
      scale: 1.0,
      informationCollector: () sync* {
        yield DiagnosticsProperty<ImageProvider>(
          'Image provider: $this \n Image key: $key',
          this,
          style: DiagnosticsTreeStyle.errorProperty,
        );
      },
    );
  }

  Future<ui.Codec> _loadBufferAsync(
    T key,
    StreamController<ImageChunkEvent> chunkEvents,
    ImageDecoderCallback decode,
  ) async {
    try {
      int retryTime = 1;

      bool stop = false;

      chunkEvents.onCancel = () {
        stop = true;
      };

      Uint8List? data;
      var failures = 0;

      while (data == null && !stop) {
        try {
          data = await load(chunkEvents, () {
            if (stop) {
              throw const _ImageLoadingStopException();
            }
          });
        } on _ImageLoadingStopException {
          rethrow;
        } catch (e) {
          if (e.toString().contains("Invalid Status Code: 404")) {
            rethrow;
          }
          if (e.toString().contains("Invalid Status Code: 403")) {
            rethrow;
          }
          failures++;
          final handshake = e.toString().contains("handshake");
          final maxFailures = handshake ? 5 : 3;
          retryTime = 1 << failures;
          if (failures > maxFailures || stop) {
            rethrow;
          }
          await _delayUnlessStopped(Duration(seconds: retryTime), () => stop);
        }
      }

      if (stop) {
        throw const _ImageLoadingStopException();
      }

      if (data!.isEmpty) {
        throw Exception("Empty image data");
      }

      try {
        return await decodeImageBytes(
          data,
          decode: decode,
          getTargetSize:
              (enableResize || limitTextureSize) &&
                  decode ==
                      PaintingBinding.instance.instantiateImageCodecWithSize
              ? (w, h) => targetSize(w, h, resize: enableResize)
              : null,
        );
      } catch (e) {
        await CacheManager().delete(diskCacheKey);
        if (data.length < 2 * 1024) {
          // data is too short, it's likely that the data is text, not image
          String? text;
          try {
            text = const Utf8Codec(allowMalformed: false).decoder.convert(data);
          } on FormatException {
            text = null;
          }
          if (text != null) {
            throw Exception("Expected image data, but got text: $text");
          }
        }
        rethrow;
      }
    } on _ImageLoadingStopException {
      rethrow;
    } catch (e, s) {
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
      Log.error("Image Loading", e, s);
      rethrow;
    } finally {
      chunkEvents.close();
    }
  }

  Future<Uint8List> load(
    StreamController<ImageChunkEvent> chunkEvents,
    void Function() checkStop,
  );

  String get key;

  String get diskCacheKey => key;

  @override
  bool operator ==(Object other) {
    return other is BaseImageProvider<T> && key == other.key;
  }

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() {
    return "$runtimeType($key)";
  }

  bool get enableResize => false;
  bool get limitTextureSize => false;

  static Future<void> _delayUnlessStopped(
    Duration duration,
    bool Function() isStopped,
  ) async {
    final end = DateTime.now().add(duration);
    while (DateTime.now().isBefore(end)) {
      if (isStopped()) {
        throw const _ImageLoadingStopException();
      }
      final remaining = end.difference(DateTime.now());
      final slice = remaining < const Duration(milliseconds: 50)
          ? remaining
          : const Duration(milliseconds: 50);
      if (slice > Duration.zero) {
        await Future.delayed(slice);
      }
    }
    if (isStopped()) {
      throw const _ImageLoadingStopException();
    }
  }
}

typedef FileDecoderCallback = Future<ui.Codec> Function(Uint8List);

class _ImageLoadingStopException implements Exception {
  const _ImageLoadingStopException();
}

/// Removing or refreshing an image is an expected cancellation, not a decode
/// failure to report globally after the last listener has detached.
class _CancellableImageStreamCompleter extends MultiFrameImageStreamCompleter {
  _CancellableImageStreamCompleter({
    required super.codec,
    required super.scale,
    super.chunkEvents,
    super.informationCollector,
  });

  @override
  void reportError({
    DiagnosticsNode? context,
    required Object exception,
    StackTrace? stack,
    InformationCollector? informationCollector,
    bool silent = false,
  }) {
    if (exception is _ImageLoadingStopException) return;
    super.reportError(
      context: context,
      exception: exception,
      stack: stack,
      informationCollector: informationCollector,
      silent: silent,
    );
  }
}
