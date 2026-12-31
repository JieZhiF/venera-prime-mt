import 'dart:async' show Future, StreamController;
import 'dart:convert' show utf8;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/network/images.dart';
import 'package:venera/utils/io.dart';
import '../history.dart';
import 'base_image_provider.dart';
import 'image_favorites_provider.dart' as image_provider;

class ImageFavoritesProvider
    extends BaseImageProvider<image_provider.ImageFavoritesProvider> {
  /// Image provider for imageFavorites
  const ImageFavoritesProvider(this.imageFavorite);

  final ImageFavorite imageFavorite;

  int get page => imageFavorite.page;

  String get sourceKey => imageFavorite.sourceKey;

  String get cid => imageFavorite.id;

  String get eid => imageFavorite.eid;

  @override
  Future<Uint8List> load(
    StreamController<ImageChunkEvent>? chunkEvents,
    void Function()? checkStop,
  ) async {
    var imageKey = imageFavorite.imageKey;
    var localImage = await getImageFromLocal();
    checkStop?.call();
    if (localImage != null) {
      return localImage;
    }
    var cacheImage = await readFromCache();
    checkStop?.call();
    if (cacheImage != null) {
      return cacheImage;
    }
    var gotImageKey = false;
    if (imageKey == "") {
      imageKey = await getImageKey();
      checkStop?.call();
      gotImageKey = true;
    }
    Uint8List image;
    try {
      image = await getImageFromNetwork(imageKey, chunkEvents, checkStop);
    } catch (e) {
      if (gotImageKey) {
        rethrow;
      } else {
        checkStop?.call();
        imageKey = await getImageKey();
        checkStop?.call();
        image = await getImageFromNetwork(imageKey, chunkEvents, checkStop);
      }
    }
    await writeToCache(image);
    return image;
  }

  static String cacheFileNameForKey(String key) =>
      md5.convert(utf8.encode(key)).toString();

  static String _legacyCacheFileNameForKey(String key) =>
      md5.convert(key.codeUnits).toString();

  Future<void> writeToCache(Uint8List image) async {
    var fileName = cacheFileNameForKey(key);
    var file = File(FilePath.join(App.cachePath, 'image_favorites', fileName));
    if (!file.existsSync()) {
      file.createSync(recursive: true);
    }
    await file.writeAsBytes(image);
  }

  Future<Uint8List?> readFromCache() async {
    var fileName = cacheFileNameForKey(key);
    var file = File(FilePath.join(App.cachePath, 'image_favorites', fileName));
    if (file.existsSync()) {
      return await file.readAsBytes();
    }
    final legacyName = _legacyCacheFileNameForKey(key);
    if (legacyName != fileName) {
      final legacyFile = File(
        FilePath.join(App.cachePath, 'image_favorites', legacyName),
      );
      if (legacyFile.existsSync()) {
        return await legacyFile.readAsBytes();
      }
    }
    return null;
  }

  /// Delete a image favorite cache
  static Future<void> deleteFromCache(ImageFavorite imageFavorite) async {
    // Current cache keys include chapter identity; also remove the legacy
    // image-only key and legacy truncated codeUnits hash created by older versions.
    final keys = <String>{
      "ImageFavorites ${imageFavorite.imageKey}@${imageFavorite.sourceKey}@${imageFavorite.id}@${imageFavorite.eid}",
      imageFavorite.imageKey,
    };
    final fileNames = <String>{
      for (final key in keys) ...[
        cacheFileNameForKey(key),
        _legacyCacheFileNameForKey(key),
      ],
    };
    for (final fileName in fileNames) {
      final file = File(FilePath.join(App.cachePath, 'image_favorites', fileName));
      if (file.existsSync()) {
        await file.delete();
      }
    }
  }

  Future<Uint8List?> getImageFromLocal() async {
    var localComic = LocalManager().find(cid, ComicType.fromKey(sourceKey));
    if (localComic == null) {
      return null;
    }
    if (localComic.hasChapters &&
        (!localComic.chapters!.ids.contains(eid) ||
            !localComic.downloadedChapters.contains(eid))) {
      return null;
    }
    try {
      var images = await LocalManager().getImages(
        cid,
        ComicType.fromKey(sourceKey),
        eid,
      );
      if (page < 1 || page > images.length) {
        return null;
      }
      return await readLocalFileBytes(images[page - 1]);
    } on FileSystemException {
      // Downloads can be moved or removed outside the app. Keep the usual
      // cache/network fallback available when the recorded file is missing.
      return null;
    }
  }

  Future<Uint8List> getImageFromNetwork(
    String imageKey,
    StreamController<ImageChunkEvent>? chunkEvents,
    void Function()? checkStop,
  ) async {
    await for (var progress
        in ImageDownloader.loadComicImage(imageKey, sourceKey, cid, eid)) {
      checkStop?.call();
      if (chunkEvents != null) {
        chunkEvents.add(ImageChunkEvent(
          cumulativeBytesLoaded: progress.currentBytes,
          expectedTotalBytes: progress.totalBytes,
        ));
      }
      if (progress.imageBytes != null) {
        return progress.imageBytes!;
      }
    }
    throw "Error: Empty response body.";
  }

  Future<String> getImageKey() async {
    String sourceKey = imageFavorite.sourceKey;
    String cid = imageFavorite.id;
    String eid = imageFavorite.eid;
    var page = imageFavorite.page;
    var comicSource = ComicSource.find(sourceKey);
    if (comicSource == null) {
      throw "Error: Comic source not found.";
    }
    final loadComicPages = comicSource.loadComicPages;
    if (loadComicPages == null) {
      throw "Error: Comic source does not support loading pages.";
    }
    var res = await loadComicPages(cid, eid);
    if (res.error) {
      throw res.errorMessage ?? "Error: Failed to load comic pages.";
    }
    final pages = res.data;
    if (page < 1 || page > pages.length) {
      throw RangeError.range(page, 1, pages.length, 'page');
    }
    return pages[page - 1];
  }

  @override
  Future<ImageFavoritesProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  String get key =>
      "ImageFavorites ${imageFavorite.imageKey}@${imageFavorite.sourceKey}@${imageFavorite.id}@${imageFavorite.eid}";
}
