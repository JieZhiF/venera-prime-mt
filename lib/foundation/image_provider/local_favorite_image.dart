import 'dart:async' show Future;
import 'dart:convert' show utf8;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/network/images.dart';
import 'package:venera/utils/io.dart';
import 'base_image_provider.dart';
import 'local_favorite_image.dart' as image_provider;

class LocalFavoriteImageProvider
    extends BaseImageProvider<image_provider.LocalFavoriteImageProvider> {
  /// Image provider for normal image.
  const LocalFavoriteImageProvider(this.url, this.id, this.intKey);

  final String url;

  final String id;

  final int intKey;

  static int _tempFileCounter = 0;

  static String cacheFileNameForKey(String key) {
    return sha256.convert(utf8.encode(key)).toString();
  }

  static File _cacheFileForKey(String key) {
    return File(
      FilePath.join(App.dataPath, 'favorite_cover', cacheFileNameForKey(key)),
    );
  }

  static File _legacyCacheFileForKey(String key) {
    return File(
      FilePath.join(App.dataPath, 'favorite_cover', key.hashCode.toString()),
    );
  }

  static void delete(String id, int intKey) {
    final key = id + intKey.toString();
    final file = _cacheFileForKey(key);
    if (file.existsSync()) {
      file.deleteSync();
    }
    final legacyFile = _legacyCacheFileForKey(key);
    if (legacyFile.path != file.path && legacyFile.existsSync()) {
      legacyFile.deleteSync();
    }
  }

  static Future<Uint8List?> _readValidCacheFile(File file) async {
    if (!await file.exists()) {
      return null;
    }
    final length = await file.length();
    if (length == 0) {
      await file.deleteIgnoreError();
      return null;
    }
    return await file.readAsBytes();
  }

  static Future<void> _writeCacheAtomically(File target, Uint8List data) async {
    if (data.isEmpty) {
      throw 'Error: Empty response body.';
    }
    await target.parent.create(recursive: true);
    final temp = File(
      '${target.path}.${DateTime.now().microsecondsSinceEpoch}_${_tempFileCounter++}.tmp',
    );
    try {
      await temp.writeAsBytes(data, flush: true);
      await temp.rename(target.path);
    } catch (_) {
      await temp.deleteIgnoreError();
      rethrow;
    }
  }

  @override
  Future<Uint8List> load(chunkEvents, checkStop) async {
    final sourceKey = intKey == 0 ? null : ComicType(intKey).sourceKey;
    final file = _cacheFileForKey(key);
    final cached = await _readValidCacheFile(file);
    if (cached != null) {
      return cached;
    }
    final legacyFile = _legacyCacheFileForKey(key);
    if (legacyFile.path != file.path) {
      final legacyCached = await _readValidCacheFile(legacyFile);
      if (legacyCached != null) {
        return legacyCached;
      }
    }
    checkStop();
    await for (var progress in ImageDownloader.loadThumbnail(url, sourceKey)) {
      checkStop();
      chunkEvents.add(ImageChunkEvent(
        cumulativeBytesLoaded: progress.currentBytes,
        expectedTotalBytes: progress.totalBytes,
      ));
      if (progress.imageBytes != null) {
        var data = progress.imageBytes!;
        if (data.isEmpty) {
          throw "Error: Empty response body.";
        }
        await _writeCacheAtomically(file, data);
        return data;
      }
    }
    throw "Error: Empty response body.";
  }

  @override
  Future<LocalFavoriteImageProvider> obtainKey(
      ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  String get key => id + intKey.toString();
}
