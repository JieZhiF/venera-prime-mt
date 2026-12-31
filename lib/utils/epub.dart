import 'dart:convert';
import 'dart:io' as dart_io;
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:uuid/uuid.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/utils/atomic_file.dart';
import 'package:venera/utils/file_type.dart';
import 'package:venera/utils/io.dart';

class EpubData {
  final String title;

  final String author;

  final File cover;

  final Map<String, List<File>> chapters;

  const EpubData({
    required this.title,
    required this.author,
    required this.cover,
    required this.chapters,
  });
}

String _safeEpubExtension(File file) {
  final normalized = file.path.replaceFirst('file://', '');
  final baseName = normalized.split(RegExp(r'[/\\]')).last;
  final dot = baseName.lastIndexOf('.');
  if (dot <= 0 || dot >= baseName.length - 1) {
    return 'bin';
  }
  final ext = baseName.substring(dot + 1).toLowerCase();
  final sanitized = ext.replaceAll(RegExp(r'[^a-z0-9]'), '');
  if (sanitized.isEmpty) {
    return 'bin';
  }
  return sanitized.length > 10 ? sanitized.substring(0, 10) : sanitized;
}

Future<File> createEpubComic(
  EpubData data,
  String cacheDir,
  String outFilePath,
) {
  final entries = data.chapters.entries
      .map((entry) => (title: entry.key, images: entry.value))
      .toList();
  return createEpubComicFromEntries(
    title: data.title,
    author: data.author,
    cover: data.cover,
    chapters: entries,
    cacheDir: cacheDir,
    outFilePath: outFilePath,
  );
}

Future<File> createEpubComicFromEntries({
  required String title,
  required String author,
  required File cover,
  required List<({String title, List<File> images})> chapters,
  required String cacheDir,
  required String outFilePath,
}) async {
  final workingDir = await Directory(cacheDir).createTemp('epub-');
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final tempOut = File('$outFilePath.$stamp.tmp');
  final backupOut = File('$outFilePath.$stamp.bak');
  try {
    String xml(String text) => const HtmlEscape().convert(text);

    // mimetype (must be first and uncompressed per EPUB OCF spec)
    final mimetypeFile = workingDir.joinFile('mimetype');
    await mimetypeFile.writeAsString('application/epub+zip');

    // META-INF
    final metaInfDir = Directory(FilePath.join(workingDir.path, 'META-INF'));
    await metaInfDir.create();
    final containerFile = File(FilePath.join(metaInfDir.path, 'container.xml'));
    await containerFile.writeAsString('''
<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
  ''');

    final oebpsDir = Directory(FilePath.join(workingDir.path, 'OEBPS'));
    await oebpsDir.create();

    // copy images, create html files
    final imageDir = Directory(FilePath.join(oebpsDir.path, 'images'));
    await imageDir.create();
    final coverExt = _safeEpubExtension(cover);
    final coverMime = FileType.fromExtension(coverExt).mime;
    await cover.copyMem(imageDir.joinFile('cover.$coverExt').path);
    int imgIndex = 0;
    int chapterIndex = 0;
    var manifestStrBuilder = StringBuffer();
    manifestStrBuilder.writeln(
      '        <item id="cover_image" href="OEBPS/images/cover.${xml(coverExt)}" media-type="${xml(coverMime)}"/>',
    );
    manifestStrBuilder.writeln(
      '        <item id="toc" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
    );
    for (final chapter in chapters) {
      var images = <String>[];
      for (final image in chapter.images) {
        final ext = _safeEpubExtension(image);
        final fileName = 'img$imgIndex.$ext';
        await image.copyMem(imageDir.joinFile(fileName).path);
        images.add('images/$fileName');
        var mime = FileType.fromExtension(ext).mime;
        manifestStrBuilder.writeln(
          '        <item id="img$imgIndex" href="OEBPS/images/${xml(fileName)}" media-type="${xml(mime)}"/>',
        );
        imgIndex++;
      }
      var html = File(FilePath.join(oebpsDir.path, '$chapterIndex.html'));
      await html.writeAsString('''
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" 
    "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
    <title>${xml(chapter.title)}</title>
    <style type="text/css">
        img { 
            max-width: 100%;
            height: auto;
        }
        body {
            margin: 0;
            padding: 0;
        }
    </style>
</head>
<body>
    <h1>${xml(chapter.title)}</h1>
    <div>
${images.map((e) => '        <img src="${xml(e)}" alt="${xml(e)}"/>').join('\n')}
    </div>
</body>
</html>
    ''');
      manifestStrBuilder.writeln(
        '        <item id="chapter$chapterIndex" href="OEBPS/$chapterIndex.html" media-type="application/xhtml+xml"/>',
      );
      chapterIndex++;
    }

    // content.opf
    final contentOpf = File(FilePath.join(workingDir.path, 'content.opf'));
    final uuid = const Uuid().v4();
    var spineStrBuilder = StringBuffer();
    for (var i = 0; i < chapterIndex; i++) {
      var idRef = 'idref="chapter$i"';
      spineStrBuilder.writeln('        <itemref $idRef/>');
    }
    await contentOpf.writeAsString('''
<?xml version="1.0" encoding="UTF-8"?>
<package version="3.0" 
    xmlns="http://www.idpf.org/2007/opf"
    xmlns:dc="http://purl.org/dc/elements/1.1/">
    <metadata>
        <dc:title>${xml(title)}</dc:title>
        <dc:creator>${xml(author)}</dc:creator>
        <dc:identifier id="book_id">urn:uuid:$uuid</dc:identifier>
        <meta name="cover" content="cover_image"/>
    </metadata>
    <manifest>
${manifestStrBuilder.toString()}       
    </manifest>
    <spine toc="toc">
${spineStrBuilder.toString()}
    </spine>
</package>
  ''');

    // toc.ncx
    final tocNcx = File(FilePath.join(workingDir.path, 'toc.ncx'));
    var navMapStrBuilder = StringBuffer();
    var playOrder = 2;
    for (var i = 0; i < chapterIndex; i++) {
      navMapStrBuilder.writeln(
        '        <navPoint id="chapter$i" playOrder="$playOrder">',
      );
      navMapStrBuilder.writeln(
        '            <navLabel><text>${xml(chapters[i].title)}</text></navLabel>',
      );
      navMapStrBuilder.writeln('            <content src="OEBPS/$i.html"/>');
      navMapStrBuilder.writeln('        </navPoint>');
      playOrder++;
    }

    await tocNcx.writeAsString('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE ncx PUBLIC "-//NISO//DTD ncx 2005-1//EN" "http://www.daisy.org/z3986/2005/ncx-2005-1.dtd">
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx" version="2005-1">
    <head>
        <meta name="dtb:uid" content="urn:uuid:$uuid"/>
        <meta name="dtb:depth" content="1"/>
        <meta name="dtb:totalPageCount" content="0"/>
        <meta name="dtb:maxPageNumber" content="0"/>
    </head>
    <docTitle>
        <text>${xml(title)}</text>
    </docTitle>
    <navMap>
${navMapStrBuilder.toString()}
    </navMap>
</ncx>
  ''');

    final encoder = ZipFileEncoder();
    encoder.create(tempOut.path);
    try {
      await encoder.addFile(
        dart_io.File(mimetypeFile.path),
        'mimetype',
        ZipFileEncoder.store,
      );
      await encoder.addFile(
        dart_io.File(containerFile.path),
        'META-INF/container.xml',
      );
      await encoder.addFile(dart_io.File(contentOpf.path), 'content.opf');
      await encoder.addFile(dart_io.File(tocNcx.path), 'toc.ncx');
      final imageEntities = await imageDir.list().toList();
      imageEntities.sort((a, b) => a.name.compareTo(b.name));
      for (final entity in imageEntities) {
        if (entity is File) {
          await encoder.addFile(
            dart_io.File(entity.path),
            'OEBPS/images/${entity.name}',
          );
        }
      }
      for (var i = 0; i < chapterIndex; i++) {
        final htmlPath = FilePath.join(oebpsDir.path, '$i.html');
        await encoder.addFile(dart_io.File(htmlPath), 'OEBPS/$i.html');
      }
    } finally {
      await encoder.close();
    }

    final outputFile = File(outFilePath);
    await atomicReplaceWithBackup(
      target: outputFile,
      temporary: tempOut,
      backup: backupOut,
    );
    return outputFile;
  } finally {
    await tempOut.deleteIgnoreError();
    await backupOut.deleteIgnoreError();
    await workingDir.deleteIgnoreError(recursive: true);
  }
}

Future<File> createEpubWithLocalComic(
  LocalComic comic,
  String outFilePath,
) async {
  var chapters = <({String title, List<String> paths})>[];
  if (comic.chapters == null) {
    chapters.add((
      title: comic.title,
      paths: await LocalManager().getImages(comic.id, comic.comicType, 1),
    ));
  } else {
    for (var chapter in comic.downloadedChapters) {
      chapters.add((
        title: comic.chapters![chapter]!,
        paths: await LocalManager().getImages(
          comic.id,
          comic.comicType,
          chapter,
        ),
      ));
    }
  }
  // SAF File objects own native handles via finalizers. Transfer paths only,
  // and acquire fresh handles inside the worker isolate.
  final title = comic.title;
  final author = comic.subtitle;
  final coverPath = comic.coverFile.path;
  final cacheDir = App.cachePath;

  return Isolate.run(
    () => overrideIO(() async {
      return createEpubComicFromEntries(
        title: title,
        author: author,
        cover: File(coverPath),
        chapters: chapters
            .map(
              (chapter) => (
                title: chapter.title,
                images: chapter.paths
                    .map((path) => File(path.replaceFirst('file://', '')))
                    .toList(),
              ),
            )
            .toList(),
        cacheDir: cacheDir,
        outFilePath: outFilePath,
      );
    }),
  );
}
