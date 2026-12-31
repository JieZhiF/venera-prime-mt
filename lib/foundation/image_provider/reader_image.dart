import 'dart:async' show Future;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:venera/foundation/js_engine.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/network/images.dart';
import 'package:venera/utils/io.dart';

import 'base_image_provider.dart';
import 'reader_image.dart' as image_provider;

import 'package:venera/foundation/appdata.dart';

class ReaderImageProvider
    extends BaseImageProvider<image_provider.ReaderImageProvider> {
  /// Image provider for normal image.
  const ReaderImageProvider(
    this.imageKey,
    this.sourceKey,
    this.cid,
    this.eid,
    this.page, {
    this.enableResize = false,
  });

  final String imageKey;

  final String? sourceKey;

  final String cid;

  final String eid;

  final int page;

  @override
  final bool enableResize;

  @override
  bool get limitTextureSize => defaultTargetPlatform == TargetPlatform.android;

  static String? _cachedProcessingScript;
  static JSInvokable? _cachedProcessingFunc;
  static int _processingFuncRefs = 0;
  static final _retiredProcessingFuncs = <JSInvokable>[];

  static void _destroyProcessingFunc(JSInvokable? func) {
    if (func == null) return;
    try {
      func.destroy();
    } catch (_) {}
  }

  static void _retireProcessingFunc(JSInvokable? func) {
    if (func == null) return;
    if (_processingFuncRefs > 0) {
      _retiredProcessingFuncs.add(func);
      return;
    }
    _destroyProcessingFunc(func);
  }

  static JSInvokable? _compiledProcessingFunc(String script) {
    if (_cachedProcessingFunc != null && _cachedProcessingScript == script) {
      return _cachedProcessingFunc;
    }
    _retireProcessingFunc(_cachedProcessingFunc);
    _cachedProcessingFunc = null;
    _cachedProcessingScript = script;
    final func = JsEngine().runCode('''
          (() => {
            $script
            return typeof processImage === 'function' ? processImage : null;
          })()
        ''');
    if (func is JSInvokable) {
      func.dup();
      _cachedProcessingFunc = func;
      return func;
    }
    return null;
  }

  static JSInvokable? _acquireProcessingFunc(String script) {
    final func = _compiledProcessingFunc(script);
    if (func != null) {
      _processingFuncRefs++;
    }
    return func;
  }

  static void _releaseProcessingFunc() {
    if (_processingFuncRefs > 0) {
      _processingFuncRefs--;
    }
    if (_processingFuncRefs > 0) return;
    for (final retired in _retiredProcessingFuncs) {
      _destroyProcessingFunc(retired);
    }
    _retiredProcessingFuncs.clear();
  }

  @override
  Future<Uint8List> load(chunkEvents, checkStop) async {
    Uint8List? imageBytes;
    if (imageKey.startsWith('file://')) {
      try {
        imageBytes = await readLocalFileBytes(imageKey);
      } on FileSystemException {
        throw "Error: File not found.";
      }
    } else {
      await for (var event in ImageDownloader.loadComicImage(
        imageKey,
        sourceKey,
        cid,
        eid,
      )) {
        checkStop();
        chunkEvents.add(
          ImageChunkEvent(
            cumulativeBytesLoaded: event.currentBytes,
            expectedTotalBytes: event.totalBytes,
          ),
        );
        if (event.imageBytes != null) {
          imageBytes = event.imageBytes;
          break;
        }
      }
    }
    if (imageBytes == null) {
      throw "Error: Empty response body.";
    }
    if (appdata.settings['enableCustomImageProcessing']) {
      final script =
          appdata.settings['customImageProcessing']?.toString() ?? '';
      final func = _acquireProcessingFunc(script);
      if (func == null) {
        return imageBytes;
      }
      try {
        var result = func([imageBytes, cid, eid, page, sourceKey]);
        if (result is Uint8List) {
          imageBytes = result;
        } else if (result is Future) {
          var futureResult = await result;
          if (futureResult is Uint8List) {
            imageBytes = futureResult;
          }
        } else if (result is Map) {
          var image = result['image'];
          if (image is Uint8List) {
            imageBytes = image;
          } else if (image is Future) {
            JSAutoFreeFunction? onCancel;
            if (result['onCancel'] is JSInvokable) {
              onCancel = JSAutoFreeFunction(result['onCancel']);
            }
            if (onCancel == null) {
              var futureImage = await image;
              if (futureImage is Uint8List) {
                imageBytes = futureImage;
              }
            } else {
              dynamic futureImage;
              Object? processingError;
              StackTrace? processingStack;
              var finished = false;
              image.then<void>(
                (value) {
                  futureImage = value;
                  finished = true;
                },
                onError: (Object error, StackTrace stack) {
                  processingError = error;
                  processingStack = stack;
                  finished = true;
                },
              );
              while (!finished) {
                try {
                  checkStop();
                } catch (e) {
                  onCancel([]);
                  rethrow;
                }
                await Future.delayed(Duration(milliseconds: 50));
              }
              if (processingError != null) {
                Error.throwWithStackTrace(processingError!, processingStack!);
              }
              if (futureImage is Uint8List && futureImage.isNotEmpty) {
                imageBytes = futureImage;
              }
            }
          }
        }
      } catch (e, s) {
        Log.error('Custom Image Processing', 'Failed to process image: $e', s);
      } finally {
        _releaseProcessingFunc();
      }
    }
    checkStop();
    return imageBytes!;
  }

  @override
  Future<ReaderImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  String get diskCacheKey => "$imageKey@$sourceKey@$cid@$eid";

  @override
  String get key => "$imageKey@$sourceKey@$cid@$eid@$page@$enableResize";
}
