import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/pages/comic_details_page/comic_page.dart';
import 'package:venera/pages/image_favorites_page/image_favorites_page.dart';
import 'package:venera/pages/image_favorites_page/type.dart';
import 'package:venera/pages/reader/reader.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/file_type.dart';
import 'package:venera/utils/translations.dart';

import 'support/test_translations.dart';

final _onePxPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==',
);

class _NoDataSync extends Fake implements DataSync {
  @override
  void onDataChanged() {}

  @override
  Future<Res<bool>> uploadData({
    bool force = false,
    bool allowOverwriteNewer = false,
  }) async => const Res(true);
}

class _ManualCompleter extends ImageStreamCompleter {
  int addCount = 0;
  int removeCount = 0;
  ImageStreamListener? lastListener;

  int get activeListeners => addCount - removeCount;

  void pushImage(ui.Image image) {
    setImage(ImageInfo(image: image));
  }

  void pushError(Object error) {
    reportError(exception: error, context: ErrorDescription('test image error'));
  }

  @override
  void addListener(ImageStreamListener listener) {
    addCount++;
    lastListener = listener;
    super.addListener(listener);
  }

  @override
  void removeListener(ImageStreamListener listener) {
    removeCount++;
    super.removeListener(listener);
  }
}

class _ManualImageProvider extends ImageProvider<_ManualImageProvider> {
  _ManualImageProvider(this.completer);

  final _ManualCompleter completer;

  @override
  Future<_ManualImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _ManualImageProvider key,
    ImageDecoderCallback decode,
  ) => completer;
}

class _FakeCommentsSource extends Fake implements ComicSource {
  _FakeCommentsSource(
    this.key, {
    required this.onLoad,
    this.onLoadComicInfo,
  });

  @override
  final String key;

  @override
  String get name => 'FakeComments';

  final Future<Res<List<Comment>>> Function(int page) onLoad;
  final Future<Res<ComicDetails>> Function(String id)? onLoadComicInfo;

  @override
  bool get isLogged => false;

  @override
  bool get enableTagsTranslate => false;

  @override
  CommentsLoader? get commentsLoader =>
      (id, subId, page, replyTo) => onLoad(page);

  @override
  ChapterCommentsLoader? get chapterCommentsLoader =>
      (id, epId, page, replyTo) => onLoad(page);

  @override
  SendCommentFunc? get sendCommentFunc => null;

  @override
  SendChapterCommentFunc? get sendChapterCommentFunc => null;

  @override
  LoadComicFunc? get loadComicInfo => onLoadComicInfo;

  @override
  ComicThumbnailLoader? get loadComicThumbnail => null;

  @override
  LoadComicPagesFunc? get loadComicPages => null;

  @override
  FavoriteData? get favoriteData => null;

  @override
  ArchiveDownloader? get archiveDownloader => null;

  @override
  StarRatingFunc? get starRatingFunc => null;

  @override
  LikeOrUnlikeComicFunc? get likeOrUnlikeComic => null;

  @override
  LikeCommentFunc? get likeCommentFunc => null;

  @override
  VoteCommentFunc? get voteCommentFunc => null;

  @override
  GetImageLoadingConfigFunc get getImageLoadingConfig =>
      (imageKey, cid, eid) async => <String, dynamic>{};

  @override
  GetThumbnailLoadingConfigFunc get getThumbnailLoadingConfig => null;

  @override
  HandleClickTagEvent? get handleClickTagEvent => null;

  @override
  SearchPageData? get searchPageData => null;

  @override
  LinkHandler? get linkHandler => null;
}

void _setupMockChannels(WidgetTester tester, String rootPath) {
  for (final channel in [
    'flutter_memory_info',
    'window_manager',
    'venera/method_channel',
  ]) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      MethodChannel(channel),
      (call) async => call.method == 'isMaximized' ? false : null,
    );
  }
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (_) async => rootPath,
  );
}

Future<ui.Image> _decodeOnePxImage() async {
  final codec = await ui.instantiateImageCodec(_onePxPng);
  final frame = await codec.getNextFrame();
  codec.dispose();
  return frame.image;
}

void main() {
  late DataSync? previousSync;

  setUp(() {
    previousSync = DataSync.instance;
    DataSync.instance = _NoDataSync();
  });

  tearDown(() {
    DataSync.instance = previousSync;
  });

  group('readImageProviderBytes', () {
    testWidgets('completes once on duplicate frames and removes listener', (
      tester,
    ) async {
      final completer = _ManualCompleter();
      final provider = _ManualImageProvider(completer);
      final image = (await tester.runAsync(_decodeOnePxImage))!;
      final image2 = (await tester.runAsync(_decodeOnePxImage))!;

      final bytes = await tester.runAsync(() async {
        final future = readImageProviderBytes(provider);
        expect(completer.addCount, greaterThan(0));

        completer.pushImage(image);
        completer.pushImage(image2);

        final result = await future.timeout(const Duration(seconds: 5));
        expect(completer.removeCount, completer.addCount);
        return result;
      });
      expect(bytes, isNotNull);
      expect(bytes, isNotEmpty);
      image2.dispose();
    });

    testWidgets('completes with error and removes listener on image error', (
      tester,
    ) async {
      final completer = _ManualCompleter();
      final provider = _ManualImageProvider(completer);

      final future = readImageProviderBytes(provider);
      final afterAdd = completer.removeCount;
      expect(completer.addCount, greaterThan(0));

      completer.pushError(Exception('boom'));

      await expectLater(
        future.timeout(const Duration(seconds: 5)),
        throwsA(isA<Exception>()),
      );
      expect(completer.removeCount, afterAdd + 1);
    });
  });

  group('ComicImage lifecycle', () {
    testWidgets('ignores late error and frame after unmount without assert', (
      tester,
    ) async {
      final completer = _ManualCompleter();
      final provider = _ManualImageProvider(completer);
      final image = (await tester.runAsync(_decodeOnePxImage))!;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComicImage(
              image: provider,
              width: 100,
              height: 100,
            ),
          ),
        ),
      );
      final removesBeforeDispose = completer.removeCount;
      await tester.pumpWidget(const SizedBox());

      // Late listener invocations after dispose must not trigger setState or assertions.
      expect(completer.removeCount, greaterThan(removesBeforeDispose));
      final savedListener = completer.lastListener!;
      savedListener.onError?.call(StateError('late error'), StackTrace.empty);
      savedListener.onImage(ImageInfo(image: image), false);
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('Comment pages loadMore guard & mounted safety', () {
    testWidgets('ChapterCommentsPage guards concurrent loadMore requests', (
      tester,
    ) async {
      await ensureTestTranslations();
      appdata.settings['blockedCommentWords'] = <String>[];
      final requestedPages = <int>[];
      final page2Completer = Completer<Res<List<Comment>>>();
      final source = _FakeCommentsSource(
        'test_ch_comments',
        onLoad: (page) async {
          requestedPages.add(page);
          if (page == 1) {
            return Res([
              Comment.fromJson({
                'userName': 'Alice',
                'avatar': null,
                'content': 'First comment',
                'time': '2026-01-01',
                'replyCount': 0,
                'id': 'c1',
                'score': 0,
              }),
            ], subData: 2);
          }
          return page2Completer.future;
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ChapterCommentsPage(
            comicId: '1',
            epId: 'e1',
            source: source,
            comicTitle: 'Comic',
            chapterTitle: 'Chapter 1',
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // Trigger rebuilds while page 2 is still in flight.
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(requestedPages.where((p) => p == 2).length, 1);

      // Unmount before page 2 completes.
      await tester.pumpWidget(const SizedBox());
      page2Completer.complete(const Res([], subData: 2));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('CommentsPage guards concurrent loadMore and unmount', (
      tester,
    ) async {
      await ensureTestTranslations();
      appdata.settings['blockedCommentWords'] = <String>[];
      final requestedPages = <int>[];
      final page2Completer = Completer<Res<List<Comment>>>();
      final source = _FakeCommentsSource(
        'test_comic_comments',
        onLoad: (page) async {
          requestedPages.add(page);
          if (page == 1) {
            return Res([
              Comment.fromJson({
                'userName': 'Bob',
                'avatar': null,
                'content': 'Hello',
                'time': '2026-01-01',
                'replyCount': 0,
                'id': 'c1',
                'score': 0,
              }),
            ], subData: 2);
          }
          return page2Completer.future;
        },
      );
      final details = ComicDetails.fromJson({
        'sourceKey': source.key,
        'comicId': '1',
        'title': 'Comic',
        'subtitle': 'Sub',
        'cover': '',
        'description': 'Desc',
        'tags': <String, List<String>>{},
      });

      await tester.pumpWidget(
        MaterialApp(
          home: CommentsPage(data: details, source: source),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(requestedPages.where((p) => p == 2).length, 1);

      await tester.pumpWidget(const SizedBox());
      page2Completer.complete(const Res([], subData: 2));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('ComicPage details P1 fixes', () {
    testWidgets(
      'handles non-ISO time with T/Z, out-of-range group history, theme rebuild, and dispose',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await ensureTestTranslations();
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('comic-page-p1-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        _setupMockChannels(tester, root.path);
        appdata.settings['blockedCommentWords'] = <String>[];
        appdata.settings['hideDuplicateChapters'] = false;

        final sourceKey = 'comic_page_p1_src';
        final chapters = ComicChapters.fromJson({
          'Vol 1': {'e1': 'Ch 1'},
          'Vol 2': {'e2': 'Ch 2'},
        });
        final source = _FakeCommentsSource(
          sourceKey,
          onLoad: (_) async => const Res([]),
          onLoadComicInfo: (id) async => Res(
            ComicDetails.fromJson({
              'sourceKey': sourceKey,
              'comicId': id,
              'title': 'Grouped Comic',
              'subtitle': 'Author',
              'cover': '',
              'description': 'Desc',
              'tags': <String, List<String>>{},
              'uploadTime': 'Today 12:00',
              'updateTime': 'TZ-invalid',
              'chapters': chapters.toJson(),
            }),
          ),
        );
        ComicSourceManager().add(source);
        await tester.runAsync(() async {
          File('${root.path}/local_path')
              .writeAsStringSync('${root.path}/local');
          await LocalManager().init();
          await LocalFavoritesManager().init();
          await HistoryManager().init();
          HistoryManager().addHistory(
            History.fromMap({
              'type': ComicType.fromKey(sourceKey).value,
              'id': 'c1',
              'time': DateTime.now().millisecondsSinceEpoch,
              'title': 'Grouped Comic',
              'subtitle': 'Author',
              'cover': '',
              'ep': 99,
              'page': 1,
              'group': 99,
              'readEpisode': ['99-99'],
            }),
          );
        });
        try {
          Widget buildApp(Brightness brightness) => MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            theme: ThemeData(brightness: brightness),
            builder: (context, child) => WindowFrame(child!),
            home: ComicPage(
              id: 'c1',
              sourceKey: sourceKey,
              cover: '',
              title: 'Grouped Comic',
            ),
          );

          await tester.pumpWidget(buildApp(Brightness.light));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 100));
          expect(tester.takeException(), isNull);
          expect(find.text('Today 12:00'), findsOneWidget);
          expect(find.text('TZ-invalid'), findsOneWidget);

          // Trigger didChangeDependencies via theme brightness change.
          await tester.pumpWidget(buildApp(Brightness.dark));
          await tester.pump(const Duration(milliseconds: 100));
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox());
          for (var i = 0; i < 5; i++) {
            await tester.pump(const Duration(seconds: 5));
          }
          await tester.runAsync(() async {
            ComicSourceManager().remove(sourceKey);
            LocalManager().close();
            LocalFavoritesManager().close();
            HistoryManager().close();
            await root.delete(recursive: true);
          });
        }
      },
    );
  });

  group('ImageFavoritesPage & PhotoView P1 fixes', () {
    testWidgets(
      'ImageFavoritesPhotoView handles empty images, scroll signal, and disposes cleanly',
      (tester) async {
        await ensureTestTranslations();
        final emptyComic = ImageFavoritesComic(
          'c1',
          const [],
          'Empty Fav',
          'src',
          const [],
          const [],
          DateTime(2026, 1, 1),
          'Author',
          const {},
          '',
          0,
        );
        final dummyFav = ImageFavorite(
          1,
          'k1',
          null,
          'e1',
          'c1',
          1,
          'src',
          'Ch 1',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ImageFavoritesPhotoView(
                comic: emptyComic,
                imageFavorite: dummyFav,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('0/0'), findsNWidgets(2));

        // Send pointer scroll signal while images list is empty.
        final event = const PointerScrollEvent(
          position: Offset(100, 100),
          scrollDelta: Offset(0, 50),
        );
        await tester.sendEventToBinding(event);
        await tester.pump();
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    test('fileType.ext already includes leading dot (no double dot)', () {
      final pngType = detectFileType(_onePxPng);
      expect(pngType.ext.startsWith('.'), isTrue);
      expect('1${pngType.ext}', '1.png');
    });

    test('TimeRange.fromString parses null-end preset ranges', () {
      expect(
        TimeRange.fromString(TimeRange.lastWeek.toString()),
        TimeRange.lastWeek,
      );
    });

    testWidgets(
      'ImageFavoritesPage ANDs time and num filters and handles maxPageFromEp == 0',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await ensureTestTranslations();
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('img-fav-p1-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        _setupMockChannels(tester, root.path);
        final oldTime = DateTime.now().subtract(const Duration(days: 400));
        final recentTime = DateTime.now().subtract(const Duration(days: 1));
        appdata.implicitData['image_favorites_sort'] =
            ImageFavoriteSortType.favoritesCompareComicPages.value;
        appdata.implicitData['image_favorites_time_filter'] =
            TimeRange.lastWeek.toString();
        appdata.implicitData['image_favorites_number_filter'] = 1;

        await tester.runAsync(() async {
          File('${root.path}/local_path')
              .writeAsStringSync('${root.path}/local');
          await LocalManager().init();
          await HistoryManager().init();
          ImageFavoriteManager().init();
          ImageFavoriteManager().addOrUpdateOrDelete(
            ImageFavoritesComic(
              'old-many',
              [
                ImageFavoritesEp(
                  'e1',
                  1,
                  [
                    ImageFavorite(1, 'a', false, 'e1', 'old-many', 1, 's', '1'),
                    ImageFavorite(2, 'b', false, 'e1', 'old-many', 1, 's', '1'),
                  ],
                  'Ch 1',
                  0,
                ),
              ],
              'OldMany',
              's',
              const [],
              const [],
              oldTime,
              'Author',
              const {},
              '',
              0,
            ),
          );
          ImageFavoriteManager().addOrUpdateOrDelete(
            ImageFavoritesComic(
              'new-many',
              [
                ImageFavoritesEp(
                  'e1',
                  1,
                  [
                    ImageFavorite(1, 'c', false, 'e1', 'new-many', 1, 's', '1'),
                    ImageFavorite(2, 'd', false, 'e1', 'new-many', 1, 's', '1'),
                  ],
                  'Ch 1',
                  0,
                ),
              ],
              'NewMany',
              's',
              const [],
              const [],
              recentTime,
              'Author',
              const {},
              '',
              0,
            ),
          );
        });
        try {
          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: App.rootNavigatorKey,
              builder: (context, child) => WindowFrame(child!),
              home: const Scaffold(body: ImageFavoritesPage()),
            ),
          );
          await tester.pump(const Duration(milliseconds: 100));
          expect(tester.takeException(), isNull);
          // OldMany has 2 images (> 1) but is outside lastWeek time filter.
          expect(find.text('OldMany'), findsNothing);
          expect(find.text('NewMany'), findsOneWidget);

          // Open sort dialog, switch to Custom with unselected dates, confirm.
          await tester.tap(find.byIcon(Icons.sort_rounded));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Filter'.tl));
          await tester.pumpAndSettle();
          await tester.tap(find.text(TimeRangeType.lastWeek.value.tl));
          await tester.pumpAndSettle();
          await tester.tap(find.text(TimeRangeType.custom.value.tl));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Confirm'.tl));
          await tester.pump();
          expect(tester.takeException(), isNull);
          // Dialog stays open instead of crashing on null start/end.
          expect(find.text('Confirm'.tl), findsOneWidget);
        } finally {
          await tester.pumpWidget(const SizedBox());
          for (var i = 0; i < 5; i++) {
            await tester.pump(const Duration(seconds: 5));
          }
          await tester.runAsync(() async {
            LocalManager().close();
            HistoryManager().close();
            await root.delete(recursive: true);
          });
        }
      },
    );
  });

  group('Reader chapter bounds & gesture P1 fixes', () {
    testWidgets(
      'Reader clamps out-of-range chapter and ignores ungrouped initialChapterGroup',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await ensureTestTranslations();
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('reader-bounds-p1-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        _setupMockChannels(tester, root.path);
        appdata.settings['readerMode'] = 'galleryLeftToRight';
        appdata.settings['showSystemStatusBar'] = true;
        appdata.settings['enableTurnPageByVolumeKey'] = false;
        appdata.settings['enableClockAndBatteryInfoInReader'] = false;
        appdata.settings['enableTapToTurnPages'] = false;
        appdata.settings['enableDoubleTapToZoom'] = false;
        appdata.settings['enableLongPressToZoom'] = true;

        late LocalComic comic;
        const chapters = ComicChapters({'ep1': 'Ch 1', 'ep2': 'Ch 2'});
        await tester.runAsync(() async {
          File('${root.path}/local_path')
              .writeAsStringSync('${root.path}/local');
          for (final ep in ['ep1', 'ep2']) {
            final dir = Directory('${root.path}/local/c/$ep')
              ..createSync(recursive: true);
            File('${dir.path}/1.png').writeAsBytesSync(_onePxPng);
          }
          await LocalManager().init();
          await LocalFavoritesManager().init();
          await HistoryManager().init();
          comic = LocalComic(
            id: 'bounds-comic',
            title: 'Bounds Comic',
            subtitle: '',
            tags: const [],
            directory: 'c',
            chapters: chapters,
            cover: 'ep1/1.png',
            comicType: ComicType.local,
            downloadedChapters: const ['ep1', 'ep2'],
            createdAt: DateTime.now(),
          );
          await LocalManager().add(comic);
        });
        try {
          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: App.rootNavigatorKey,
              builder: (context, child) => WindowFrame(child!),
              home: Reader(
                type: ComicType.local,
                cid: comic.id,
                name: comic.title,
                chapters: chapters,
                initialChapter: 99,
                initialChapterGroup: 5,
                history: History.fromMap({
                  'type': ComicType.local.value,
                  'id': comic.id,
                  'time': DateTime.now().millisecondsSinceEpoch,
                  'title': comic.title,
                  'subtitle': '',
                  'cover': '',
                  'ep': 99,
                  'page': 1,
                  'readEpisode': ['99'],
                }),
                author: '',
                tags: const [],
              ),
            ),
          );
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 100));
          expect(tester.takeException(), isNull);

          // Send Offset.zero pointer down/up sequence to confirm pointer tracking
          // does not go negative and long-press followed by tap behaves cleanly.
          final gZero = await tester.startGesture(Offset.zero);
          await gZero.up();
          await tester.pump(const Duration(milliseconds: 50));

          final gHold = await tester.startGesture(const Offset(500, 300));
          await tester.pump(const Duration(milliseconds: 350));
          await gHold.up();
          await tester.pump(const Duration(milliseconds: 50));

          await tester.tapAt(const Offset(500, 300));
          await tester.pump(const Duration(milliseconds: 250));
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 2));
          await tester.runAsync(() async {
            LocalManager().close();
            LocalFavoritesManager().close();
            HistoryManager().close();
            await root.delete(recursive: true);
          });
        }
      },
    );
  });
}
