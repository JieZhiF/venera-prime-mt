import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/network/images.dart';
import 'package:venera/pages/reader/reader.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/translations.dart';

import 'support/test_translations.dart';

class _NoDataSync extends Fake implements DataSync {
  @override
  void onDataChanged() {}

  @override
  Future<Res<bool>> uploadData({
    bool force = false,
    bool allowOverwriteNewer = false,
  }) async => const Res(true);
}

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgYAAAAAMAASsJTYQAAAAASUVORK5CYII=',
);

class _FakeEmptyChapterSource extends Fake implements ComicSource {
  _FakeEmptyChapterSource(this.key);

  @override
  final String key;

  @override
  String get name => 'FakeEmpty';

  @override
  LoadComicPagesFunc? get loadComicPages =>
      (id, ep) async => const Res(<String>[]);

  @override
  ChapterCommentsLoader? get chapterCommentsLoader => null;

  @override
  GetImageLoadingConfigFunc get getImageLoadingConfig =>
      (imageKey, cid, eid) async => <String, dynamic>{};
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

Future<void> _pumpSettleShort(WidgetTester tester, {int ticks = 8}) async {
  for (var i = 0; i < ticks; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  late DataSync? previousSync;

  setUp(() {
    previousSync = DataSync.instance;
    DataSync.instance = _NoDataSync();
  });

  tearDown(() {
    DataSync.instance = previousSync;
    ImageDownloader.cancelAllLoadingImages();
  });

  test(
    'cancelLoadingImagesForChapter cancels only the targeted chapter',
    () async {
      final root = await Directory.systemTemp.createTemp('chapter-cancel-');
      App.dataPath = root.path;
      App.cachePath = root.path;
      CacheManager.instance = null;
      appdata.settings['proxy'] = 'direct';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final pending = <HttpRequest>[];
      final arrived = Completer<void>();
      final sub = server.listen((request) {
        pending.add(request);
        if (pending.length == 3 && !arrived.isCompleted) {
          arrived.complete();
        }
      });
      final base = 'http://127.0.0.1:${server.port}';
      try {
        final targetFuture = ImageDownloader.loadComicImage(
          '$base/shared.png',
          'srcA',
          'c1',
          'e1',
        ).toList();
        final otherEpFuture = ImageDownloader.loadComicImage(
          '$base/shared.png',
          'srcA',
          'c1',
          'e2',
        ).toList();
        final otherComicFuture = ImageDownloader.loadComicImage(
          '$base/other.png',
          'srcA',
          'c2',
          'e1',
        ).toList();

        await arrived.future.timeout(const Duration(seconds: 5));

        ImageDownloader.cancelLoadingImagesForChapter(
          sourceKey: 'srcA',
          cid: 'c1',
          eid: 'e1',
        );

        // Cancelled stream completes cleanly with no bytes.
        final targetEvents = await targetFuture.timeout(
          const Duration(seconds: 5),
        );
        expect(targetEvents.where((e) => e.imageBytes != null), isEmpty);

        // Fulfill all pending server responses; the other two streams succeed.
        for (final req in pending) {
          req.response.add(_png);
          await req.response.close();
        }

        final otherEpEvents = await otherEpFuture.timeout(
          const Duration(seconds: 5),
        );
        final otherComicEvents = await otherComicFuture.timeout(
          const Duration(seconds: 5),
        );
        expect(otherEpEvents.last.imageBytes, _png);
        expect(otherComicEvents.last.imageBytes, _png);
      } finally {
        ImageDownloader.cancelAllLoadingImages();
        await sub.cancel();
        await server.close(force: true);
        CacheManager.instance = null;
        await root.delete(recursive: true);
      }
    },
  );

  for (final mode in ['galleryLeftToRight', 'continuousTopToBottom']) {
    testWidgets(
      'empty chapter renders error state without RangeError in $mode',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await ensureTestTranslations();
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('empty-chapter-$mode-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        _setupMockChannels(tester, root.path);
        appdata.settings['readerMode'] = mode;
        appdata.settings['showSystemStatusBar'] = true;
        appdata.settings['enableTurnPageByVolumeKey'] = false;
        final sourceKey = 'empty_src_$mode';
        final source = _FakeEmptyChapterSource(sourceKey);
        ComicSourceManager().add(source);
        await tester.runAsync(() async {
          File('${root.path}/local_path')
              .writeAsStringSync('${root.path}/local');
          await LocalManager().init();
          await LocalFavoritesManager().init();
          await HistoryManager().init();
        });
        try {
          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: App.rootNavigatorKey,
              builder: (context, child) => WindowFrame(child!),
              home: Reader(
                type: ComicType.fromKey(sourceKey),
                cid: 'empty-comic',
                name: 'Empty Comic',
                chapters: const ComicChapters({'e1': 'Ch 1'}),
                history: History.fromMap({
                  'type': ComicType.fromKey(sourceKey).value,
                  'id': 'empty-comic',
                  'time': DateTime.now().millisecondsSinceEpoch,
                  'title': 'Empty Comic',
                  'subtitle': '',
                  'cover': '',
                  'ep': 1,
                  'page': 1,
                  'readEpisode': ['1'],
                }),
                author: '',
                tags: const [],
              ),
            ),
          );
          await _pumpSettleShort(tester);
          expect(tester.takeException(), isNull);
          expect(find.byType(NetworkError), findsOneWidget);
          expect(find.text('No pages in this chapter'.tl), findsOneWidget);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 2));
          await tester.runAsync(() async {
            ComicSourceManager().remove(sourceKey);
            await root.delete(recursive: true);
          });
        }
      },
    );
  }
}
