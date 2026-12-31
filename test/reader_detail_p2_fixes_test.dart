import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/pages/comment_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('comment helpers', () {
    setUp(() {
      appdata.settings['blockedCommentWords'] = <String>[];
    });

    test('shouldBlockComment matches blocked words case-insensitively', () {
      appdata.settings['blockedCommentWords'] = ['Spoiler'];
      final blocked = Comment.fromJson({
        'userName': 'A',
        'content': 'this has a spoiler inside',
      });
      final allowed = Comment.fromJson({
        'userName': 'B',
        'content': 'plain comment',
      });
      expect(shouldBlockComment(blocked), isTrue);
      expect(shouldBlockComment(allowed), isFalse);
    });

    test('canReplyToComment requires replyCount and id', () {
      expect(
        canReplyToComment(
          Comment.fromJson({
            'userName': 'A',
            'content': 'hello',
            'replyCount': 2,
            'id': 'c1',
          }),
        ),
        isTrue,
      );
      expect(
        canReplyToComment(
          Comment.fromJson({'userName': 'A', 'content': 'hello', 'id': 'c1'}),
        ),
        isFalse,
      );
    });
  });

  test('reader retry path reloads through ComicImage.reload', () {
    final source = File('lib/pages/reader/comic_image.dart').readAsStringSync();
    expect(source.contains('unawaited(reload())'), isTrue);
    expect(
      source.contains('_resolveImage();'),
      isTrue,
      reason: 'reload still resolves after cache invalidation',
    );
  });

  test('reader dispose flushes history and cancels startup callbacks', () {
    final source = File('lib/pages/reader/reader.dart').readAsStringSync();
    expect(source.contains('_startupReadTimer?.cancel()'), isTrue);
    expect(source.contains('_flushHistoryUpdate()'), isTrue);
  });

  test('continuous scroll chapter prep defers setState', () {
    final source = File('lib/pages/reader/images.dart').readAsStringSync();
    expect(source.contains('_schedulePrepareChapterUpdate'), isTrue);
    expect(source.contains('addPostFrameCallback'), isTrue);
  });

  test('waterfall selectImage asks for the tapped image', () {
    final source = File('lib/pages/reader/scaffold.dart').readAsStringSync();
    expect(
      source.contains('imageViewController is _WaterfallModeState'),
      isTrue,
    );
    expect(source.contains('needsSelection = true'), isTrue);
  });

  test('thumbnails do not reset pagination in didChangeDependencies', () {
    final source = File('lib/pages/comic_details_page/thumbnails.dart')
        .readAsStringSync();
    expect(source.contains('if (_initialized) return;'), isTrue);
    expect(source.contains('loadNext();'), isTrue);
    expect(
      source.contains('if (index == thumbnails.length - 1 && error == null)'),
      isFalse,
    );
  });

  test('image favorites item refreshes images in didUpdateWidget', () {
    final source = File(
      'lib/pages/image_favorites_page/image_favorites_item.dart',
    ).readAsStringSync();
    expect(source.contains('void didUpdateWidget'), isTrue);
    expect(
      source.contains('if (widget.imageFavoritesComic.images.isEmpty) return;'),
      isTrue,
    );
  });
}
