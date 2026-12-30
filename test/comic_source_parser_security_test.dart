import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';

void main() {
  late Directory root;
  late Directory sourceDir;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('venera-parser-sec-');
    sourceDir = Directory('${root.path}/comic_source');
    await sourceDir.create(recursive: true);
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  test('rejects unsafe comic source filenames', () {
    for (final badName in [
      '',
      '   ',
      '.',
      '..',
      '../evil.js',
      '..\\evil.js',
      'a/../b.js',
      'sub/evil.js',
      'sub\\evil.js',
      '/tmp/evil.js',
      'evil\x00.js',
      'C:evil.js',
    ]) {
      expect(
        () => ComicSourceParser.resolveComicSourceFile(
          badName,
          baseDir: sourceDir.path,
        ),
        throwsA(isA<ComicSourceParseException>()),
        reason: 'expected "$badName" to be rejected',
      );
    }
  });

  test('rejects symlink escaping comic_source directory', () async {
    final outside = File('${root.path}/outside.js')..writeAsStringSync('//');
    final linkPath = '${sourceDir.path}/link.js';
    try {
      Link(linkPath).createSync(outside.path);
    } on FileSystemException {
      // Skip if symlink creation is unsupported in this environment.
      return;
    }
    expect(
      () => ComicSourceParser.resolveComicSourceFile(
        'link.js',
        baseDir: sourceDir.path,
      ),
      throwsA(isA<ComicSourceParseException>()),
    );
  });

  test('resolves valid names and avoids overwriting existing files', () async {
    final first = ComicSourceParser.resolveComicSourceFile(
      'sample',
      baseDir: sourceDir.path,
    );
    expect(first.parent.resolveSymbolicLinksSync(),
        sourceDir.resolveSymbolicLinksSync());
    expect(first.uri.pathSegments.last, 'sample.js');

    await first.writeAsString('// existing');
    final second = ComicSourceParser.resolveComicSourceFile(
      'sample.js',
      baseDir: sourceDir.path,
    );
    expect(second.uri.pathSegments.last, 'sample(0).js');
    expect(second.parent.resolveSymbolicLinksSync(),
        sourceDir.resolveSymbolicLinksSync());

    final doubleDot = ComicSourceParser.resolveComicSourceFile(
      'foo..bar.js',
      baseDir: sourceDir.path,
    );
    expect(doubleDot.uri.pathSegments.last, 'foo..bar.js');
    expect(doubleDot.parent.resolveSymbolicLinksSync(),
        sourceDir.resolveSymbolicLinksSync());
  });
}
