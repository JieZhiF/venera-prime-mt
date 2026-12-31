import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/utils/channel.dart';
import 'package:venera/utils/error_message.dart';
import 'package:venera/utils/ext.dart';
import 'package:venera/utils/image.dart' as pixels;
import 'package:venera/utils/import_comic.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/latest_chapter.dart';
import 'package:venera/utils/natural_sort.dart';
import 'package:venera/utils/opencc.dart';
import 'package:venera/utils/sevenz_attributes.dart';
import 'package:venera/utils/tags_translation.dart';
import 'package:venera/utils/temp_cleanup.dart';
import 'package:venera/utils/volume.dart';

Future<File> _pack7z(
  Directory root,
  String archiveName, {
  required bool symlink,
}) async {
  File('${root.path}/real.txt').writeAsStringSync('hello\n');
  final entries = <String>['real.txt'];
  if (symlink) {
    await Link('${root.path}/link.txt').create('real.txt');
    entries.add('link.txt');
  }
  final archive = File('${root.path}/$archiveName');
  final packed = await Process.run('7z', [
    'a',
    if (symlink) '-snl',
    archive.path,
    ...entries,
  ], workingDirectory: root.path);
  expect(packed.exitCode, 0, reason: packed.stderr.toString());
  return archive;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('7z preflight accepts regular files and rejects symlinks', () async {
    final root = await Directory.systemTemp.createTemp('venera-7z-preflight-');
    try {
      final plain = await _pack7z(root, 'plain.7z', symlink: false);
      await preflightSevenZSymlinks(plain);

      final linkedRoot = await Directory.systemTemp.createTemp(
        'venera-7z-link-',
      );
      try {
        final linked = await _pack7z(linkedRoot, 'link.7z', symlink: true);
        await expectLater(
          preflightSevenZSymlinks(linked),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('symlink'),
            ),
          ),
        );
      } finally {
        await linkedRoot.delete(recursive: true);
      }
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('empty images reject negative, oversized, and huge pixel counts', () {
    expect(pixels.Image.empty(2, 3).width, 2);
    expect(() => pixels.Image.empty(-1, 1), throwsArgumentError);
    expect(() => pixels.Image.empty(1, -1), throwsArgumentError);
    expect(
      () => pixels.Image.empty(pixels.Image.maxEmptyDimension + 1, 1),
      throwsArgumentError,
    );
    expect(
      () => pixels.Image.empty(8192, 8192),
      throwsArgumentError,
    );
  });

  test('image scripts that return no image fail instead of crashing', () async {
    final encoded = pixels.Image.empty(1, 1).encodePng();
    await expectLater(
      pixels.modifyImageWithScript(
        encoded,
        'function modifyImage(image) { return null; }',
      ),
      throwsA(anything),
    );
  });

  test('user errors redact auth headers, cookies, and sensitive query params', () {
    final formatted = formatUserError(
      const FormatException(
        'GET https://user:s3cret@host/path?access_token=abcd&ok=1 '
        'Authorization: Bearer tok_secret Cookie: sid=abc Set-Cookie: a=b',
      ),
    );
    expect(formatted, isNot(contains('s3cret')));
    expect(formatted, isNot(contains('tok_secret')));
    expect(formatted, isNot(contains('sid=abc')));
    expect(formatted, isNot(contains('abcd')));
    expect(formatted, contains('://***@'));
    expect(formatted, contains('Authorization: ***'));
    expect(formatted, contains('Cookie: ***'));
    expect(formatted, contains('Set-Cookie: ***'));
    expect(formatted, contains('access_token=***'));
    expect(formatted, contains('ok=1'));
  });

  test('channel push rechecks capacity and close is idempotent', () async {
    final channel = Channel<int>(1);
    await channel.push(1);
    var secondPushed = false;
    final pending = channel.push(2).then((_) => secondPushed = true);
    await Future<void>.delayed(Duration.zero);
    expect(secondPushed, isFalse);
    expect(await channel.pop(), 1);
    await pending;
    expect(secondPushed, isTrue);
    expect(await channel.pop(), 2);

    final waiter = channel.pop();
    await channel.push(3);
    expect(await waiter, 3);

    channel.close();
    channel.close();
    expect(await channel.pop(), isNull);
  });

  test('natural compare handles large numeric parts', () {
    expect(naturalCompare('page2', 'page10'), lessThan(0));
    expect(
      naturalCompare('n${'9' * 40}', 'n1${'0' * 40}'),
      lessThan(0),
    );
  });

  test('string helpers bound substrings and keep URL punctuation', () {
    expect('abcd'.subStringOrNull(1, 3), 'bc');
    expect('abcd'.subStringOrNull(5), isNull);
    expect('abcd'.subStringOrNull(2, 1), isNull);
    expect('abcd'.subStringOrNull(-1), isNull);
    expect('https://example.com/a-b|c'.isURL, isTrue);
    expect('https://example.com/a b'.isURL, isFalse);
  });

  test('extensionless files have an empty extension', () {
    expect(File('/tmp/readme').extension, '');
    expect(File('/tmp/page.JPG').extension, 'JPG');
    expect(File('/tmp/.gitignore').extension, 'gitignore');
  });

  test('sanitizeFileName strips ASCII control characters', () {
    expect(sanitizeFileName('a\u0000b\u001fc\u007fd'), 'a b c d');
  });

  test('volume listener ignores missing callbacks', () {
    final listener = VolumeListener();
    listener.onEvent(1);
    listener.onEvent(2);
    var up = 0;
    var down = 0;
    listener.onUp = () => up++;
    listener.onDown = () => down++;
    listener.onEvent(1);
    listener.onEvent(2);
    expect(up, 1);
    expect(down, 1);
  });

  test('OpenCC accepts CRLF dictionary lines', () async {
    await OpenCC.init();
    expect(OpenCC.simplifiedToTraditional('国'), isNot('国'));
  });

  test('namespaced tags keep plural dictionary keys and still strip when needed', () async {
    await TagsTranslation.readData();
    expect(
      TagsTranslation.translationTagWithNamespace('glasses', 'male'),
      TagsTranslation.maleTags['glasses'],
    );
    expect(
      TagsTranslation.translationTagWithNamespace('Glasses', 'male'),
      TagsTranslation.maleTags['glasses'],
    );
  });

  test('grouped latest-chapter fallback uses the first group start', () {
    appdata.settings['detectedChapterReadingOrder'] = <String, dynamic>{
      'group-comic@src@1': true,
    };
    final details = ComicDetails.fromJson({
      'title': 'Grouped',
      'cover': '',
      'tags': <String, dynamic>{},
      'sourceKey': 'src',
      'comicId': 'group-comic',
      'chapters': {
        'vol1': {'a': '1', 'b': '2'},
        'vol2': {'c': '3', 'd': '4'},
      },
    });
    expect(resolveLatestChapter(details).id, 'a');
  });

  test('cleanup shares the import library lock', () async {
    final finish = Completer<void>();
    final events = <String>[];
    final import = ImportComic.withLibraryLock(() async {
      events.add('import');
      await finish.future;
    });
    final cleanup = TempCleanup.withLibraryLock(() async {
      events.add('cleanup');
    });
    await Future<void>.delayed(Duration.zero);
    expect(events, ['import']);
    finish.complete();
    await Future.wait([import, cleanup]);
    expect(events, ['import', 'cleanup']);
  });

  test('direct-access cache paths can be retained independently', () {
    const first = '/tmp/selected_directory_1';
    const second = '/tmp/selected_directory_2';
    IO.retainDirectAccessPath(first);
    IO.retainDirectAccessPath(second);
    expect(IO.hasActiveDirectAccess, isTrue);
    expect(IO.isActiveDirectAccessPath(first), isTrue);
    IO.releaseDirectAccessPath(first);
    expect(IO.isActiveDirectAccessPath(first), isFalse);
    expect(IO.isActiveDirectAccessPath(second), isTrue);
    IO.releaseDirectAccessPath(second);
  });

  test('clipboard byte views keep offset and length', () {
    final bytes = Uint8List.fromList([0, 1, 2, 3, 4]);
    final view = Uint8List.view(bytes.buffer, 1, 3);
    expect(view, [1, 2, 3]);
  });
}
