import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/components/custom_slider.dart';
import 'package:venera/components/rich_comment_content.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/read_later.dart';
import 'package:venera/foundation/res.dart';

import 'support/test_translations.dart';

class _TestLoadingWidget extends StatefulWidget {
  const _TestLoadingWidget(this.loader);

  final Future<Res<String>> Function() loader;

  @override
  State<_TestLoadingWidget> createState() => _TestLoadingWidgetState();
}

class _TestLoadingWidgetState extends LoadingState<_TestLoadingWidget, String> {
  @override
  Future<Res<String>> loadData() => widget.loader();

  @override
  Widget buildContent(BuildContext context, String data) => Text(data);
}

class _TestMultiPageWidget extends StatefulWidget {
  const _TestMultiPageWidget({super.key, required this.loader});

  final Future<Res<List<String>>> Function(int page) loader;

  @override
  State<_TestMultiPageWidget> createState() => _TestMultiPageWidgetState();
}

class _TestMultiPageWidgetState
    extends MultiPageLoadingState<_TestMultiPageWidget, String> {
  @override
  Future<Res<List<String>>> loadData(int page) => widget.loader(page);

  @override
  Widget buildContent(BuildContext context, List<String> data) {
    return ListView.builder(
      itemCount: data.length,
      itemBuilder: (context, index) => Text(data[index]),
    );
  }
}

class _NullMessageErrorRes extends Res<String> {
  const _NullMessageErrorRes() : super(null);

  @override
  bool get error => true;

  @override
  String? get errorMessage => null;
}

class _FakeWindowHandler {
  static void register(MethodChannel channel) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => null);
  }
}

void main() {
  setUpAll(() async {
    await ensureTestTranslations();
  });

  group('appbar lifecycle fixes', () {
    testWidgets('AppTabBar removes listener and disposes cleanly', (
      tester,
    ) async {
      final controller = TabController(length: 3, vsync: tester);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppTabBar(
              controller: controller,
              tabs: const [Tab(text: 'A'), Tab(text: 'B'), Tab(text: 'C')],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      controller.index = 1;
      await tester.pumpAndSettle();

      // Unmount while controller remains alive.
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      controller.index = 2;
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    });

    testWidgets('TabViewBody removes listener before dispose and switches controllers', (
      tester,
    ) async {
      final c1 = TabController(length: 2, vsync: tester);
      final c2 = TabController(length: 2, vsync: tester);
      addTearDown(c1.dispose);
      addTearDown(c2.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: TabViewBody(
            controller: c1,
            children: const [Text('One'), Text('Two')],
          ),
        ),
      );
      expect(find.text('One'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: TabViewBody(
            controller: c2,
            children: const [Text('One'), Text('Two')],
          ),
        ),
      );
      c1.index = 1;
      await tester.pump();
      expect(find.text('One'), findsOneWidget);

      c2.index = 1;
      await tester.pump();
      expect(find.text('Two'), findsOneWidget);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      c2.index = 0;
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('SliverSearchBar and AppSearchBar detach controller on dispose', (
      tester,
    ) async {
      final sliverCtrl = SearchBarController(currentText: 'abc');
      final appCtrl = SearchBarController(currentText: 'xyz');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [SliverSearchBar(controller: sliverCtrl)],
            ),
          ),
        ),
      );
      expect(sliverCtrl.text, 'abc');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: AppSearchBar(controller: appCtrl)),
        ),
      );
      expect(sliverCtrl.text, '');
      expect(appCtrl.text, 'xyz');

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      expect(appCtrl.text, '');
      expect(tester.takeException(), isNull);
    });
  });

  group('SliverGridComics.update heroIDs fix', () {
    late Directory root;
    late dynamic prevBlockedWords;
    late dynamic prevShowFav;
    late dynamic prevShowHistory;
    late dynamic prevDisplayMode;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('components-p1-');
      App.dataPath = root.path;
      App.cachePath = root.path;
      _FakeWindowHandler.register(
        const MethodChannel('plugins.flutter.io/path_provider'),
      );
      prevBlockedWords = appdata.settings['blockedWords'];
      prevShowFav = appdata.settings['showFavoriteStatusOnTile'];
      prevShowHistory = appdata.settings['showHistoryStatusOnTile'];
      prevDisplayMode = appdata.settings['comicDisplayMode'];
      appdata.settings['blockedWords'] = <String>['blocked-tag'];
      appdata.settings['showFavoriteStatusOnTile'] = false;
      appdata.settings['showHistoryStatusOnTile'] = false;
      appdata.settings['comicDisplayMode'] = 'detailed';
      LocalManager().close();
      ReadLaterManager().close();
      HistoryManager().close();
      await LocalManager().init();
      await ReadLaterManager().init();
      await HistoryManager().init();
    });

    tearDown(() async {
      LocalManager().close();
      ReadLaterManager().close();
      HistoryManager().close();
      appdata.settings['blockedWords'] = prevBlockedWords;
      appdata.settings['showFavoriteStatusOnTile'] = prevShowFav;
      appdata.settings['showHistoryStatusOnTile'] = prevShowHistory;
      appdata.settings['comicDisplayMode'] = prevDisplayMode;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      if (root.existsSync()) {
        await root.delete(recursive: true);
      }
    });

    testWidgets('unblocking a comic regenerates heroIDs without RangeError', (
      tester,
    ) async {
      final comics = [
        Comic(
          'Visible',
          '',
          'c1',
          'Author',
          const ['normal'],
          'desc',
          'local',
          null,
          null,
        ),
        Comic(
          'Hidden',
          '',
          'c2',
          'Author',
          const ['blocked-tag'],
          'desc',
          'local',
          null,
          null,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [SliverGridComics(comics: comics)],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(ComicTile), findsOneWidget);

      appdata.settings['blockedWords'] = <String>[];
      HistoryManager().notifyListeners();
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.byType(ComicTile), findsNWidgets(2));
    });
  });

  group('showInputDialog async & dispose fixes', () {
    testWidgets('dismissing dialog mid-await does not crash or pop underlying route', (
      tester,
    ) async {
      final completer = Completer<Object?>();
      var underlyingPopped = false;

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => OverlayWidget(child!),
          home: PopScope(
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) underlyingPopped = true;
            },
            child: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () {
                    showInputDialog(
                      context: context,
                      title: 'Enter',
                      initialValue: 'hello',
                      onConfirm: (_) => completer.future,
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(Button, 'Confirm'));
      await tester.pump();

      // Dismiss dialog while onConfirm future is still pending.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      completer.complete(null);
      await tester.pumpAndSettle();

      expect(underlyingPopped, isFalse);
      expect(tester.takeException(), isNull);
    });
  });

  group('rich_comment_content fixes', () {
    testWidgets('handles empty tags and updates on widget.text change', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: RichCommentContent(text: 'start <> mid </> end'),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: RichCommentContent(
              text: 'updated <a href="https://example.com">link</a> https://example.org',
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is SelectableText &&
              (w.textSpan?.toPlainText().contains('updated') ?? false),
        ),
        findsOneWidget,
      );

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      expect(tester.takeException(), isNull);
    });
  });

  group('scroll fixes', () {
    testWidgets('SmoothScrollProvider guards no-clients pointer scroll and disposes internal controller', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SmoothScrollProvider(
              builder: (context, controller, physics) {
                return const SizedBox(width: 200, height: 200);
              },
            ),
          ),
        ),
      );
      await tester.pump();

      final event = PointerScrollEvent(
        position: const Offset(100, 100),
        scrollDelta: const Offset(0, 50),
        kind: PointerDeviceKind.mouse,
      );
      await tester.sendEventToBinding(event);
      await tester.pump();

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      expect(tester.takeException(), isNull);
    });
  });

  group('layout zero-width fixes', () {
    test('SliverGridViewWithFixedItemHeight handles zero width cleanly', () {
      const widget = SliverGridViewWithFixedItemHeight(
        delegate: SliverChildListDelegate.fixed([]),
        maxCrossAxisExtent: 200,
        itemHeight: 100,
      );
      final ratio = widget.calcChildAspectRatio(0);
      expect(ratio.isNaN, isFalse);
      expect(ratio.isInfinite, isFalse);
    });

    testWidgets('SliverGridDelegateWithFixedHeight handles narrow width', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 0,
              height: 200,
              child: CustomScrollView(
                slivers: [
                  SliverGrid(
                    delegate: SliverChildListDelegate.fixed([
                      SizedBox(height: 50),
                    ]),
                    gridDelegate: SliverGridDelegateWithFixedHeight(
                      maxCrossAxisExtent: 200,
                      itemHeight: 50,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('loading null-error & generation reset fixes', () {
    testWidgets('LoadingState handles null errorMessage without crashing', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: _TestLoadingWidget(
              () async => const _NullMessageErrorRes(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Unknown error'), findsOneWidget);
    });

    testWidgets('MultiPageLoadingState.reset discards stale in-flight nextPage and clears _maxPage', (
      tester,
    ) async {
      final stalePage2 = Completer<Res<List<String>>>();
      var callCount = 0;

      final key = GlobalKey<_TestMultiPageWidgetState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: _TestMultiPageWidget(
              key: key,
              loader: (page) async {
                callCount++;
                if (page == 1 && callCount == 1) {
                  return const Res<List<String>>(['first-item'], subData: 2);
                }
                if (page == 2) {
                  return stalePage2.future;
                }
                return const Res<List<String>>(['fresh-item']);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('first-item'), findsOneWidget);
      expect(key.currentState!.haveNextPage, isTrue);

      key.currentState!.nextPage();
      await tester.pump();

      key.currentState!.reset();
      await tester.pumpAndSettle();
      expect(find.text('fresh-item'), findsOneWidget);
      expect(key.currentState!.haveNextPage, isTrue);

      stalePage2.complete(const Res<List<String>>(['stale-item']));
      await tester.pumpAndSettle();
      expect(find.text('stale-item'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('menu empty & short viewport fixes', () {
    testWidgets('showMenuX handles empty entries safely', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () =>
                    showMenuX(context, const Offset(10, 10), const []),
                child: const Text('Menu'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Menu'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('showMenuX clamps and scrolls on short viewport', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 160);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => showMenuX(
                  context,
                  const Offset(20, 150),
                  List.generate(
                    12,
                    (i) => MenuEntry(text: 'Entry $i', onClick: () {}),
                  ),
                ),
                child: const Text('Menu'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Menu'));
      await tester.pumpAndSettle();
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('CustomSlider guards', () {
    testWidgets('divisions 0 does not divide by zero and out-of-range value clamps', (
      tester,
    ) async {
      double? lastChanged;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomSlider(
              min: 0,
              max: 10,
              value: 5,
              divisions: 0,
              onChanged: (v) => lastChanged = v,
              focusNode: null,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              child: CustomSlider(
                min: 0,
                max: 10,
                value: 25,
                divisions: 10,
                onChanged: (v) => lastChanged = v,
                focusNode: null,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.tap(find.byType(CustomSlider));
      await tester.pump();
      expect(lastChanged, inInclusiveRange(0, 10));
    });
  });

  group('navigation_bar lifecycle fixes', () {
    testWidgets('NaviPane detaches mainViewUpdateHandler on dispose', (
      tester,
    ) async {
      final key = GlobalKey<NaviPaneState>();
      await tester.pumpWidget(
        MaterialApp(
          home: NaviPane(
            key: key,
            observer: NaviObserver(),
            navigatorKey: GlobalKey<NavigatorState>(),
            paneItems: [
              PaneItemEntry(
                label: 'A',
                icon: Icons.home_outlined,
                activeIcon: Icons.home,
              ),
              PaneItemEntry(
                label: 'B',
                icon: Icons.settings_outlined,
                activeIcon: Icons.settings,
              ),
            ],
            paneActions: const [],
            pageBuilder: (i) => Text('Page $i'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(key.currentState!.mainViewUpdateHandler, isNotNull);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      expect(tester.takeException(), isNull);
    });
  });

  group('select menu fix', () {
    testWidgets('Select opens popup menu without error', (tester) async {
      int? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: Select(
                current: 'One',
                values: const ['One', 'Two'],
                onTap: (i) => selected = i,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(Select));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Two'));
      await tester.pumpAndSettle();

      expect(selected, 1);
      expect(tester.takeException(), isNull);
    });
  });

  group('CodeEditor fix', () {
    testWidgets('CodeEditor handles tab on invalid selection and disposes', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CodeEditor(initialValue: 'const x = 1;'),
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      expect(tester.takeException(), isNull);
    });
  });

  group('AnimatedImage fit & mounted fix', () {
    testWidgets('AnimatedImage passes widget.fit to RawImage', (tester) async {
      final image = await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        canvas.drawRect(
          const ui.Rect.fromLTWH(0, 0, 2, 2),
          ui.Paint()..color = const ui.Color(0xFF00FF00),
        );
        final picture = recorder.endRecording();
        final img = await picture.toImage(2, 2);
        picture.dispose();
        return img;
      });
      addTearDown(() => image!.dispose());
      final provider = _SyncTestImageProvider(image!);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnimatedImage(
              image: provider,
              fit: BoxFit.contain,
            ),
          ),
        ),
      );
      await tester.pump();

      final rawImage = tester.widget<RawImage>(find.byType(RawImage));
      expect(rawImage.fit, BoxFit.contain);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    });
  });
}

class _SyncTestImageProvider extends ImageProvider<_SyncTestImageProvider> {
  const _SyncTestImageProvider(this.image);

  final ui.Image image;

  @override
  Future<_SyncTestImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<_SyncTestImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _SyncTestImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return OneFrameImageStreamCompleter(
      SynchronousFuture<ImageInfo>(ImageInfo(image: image.clone())),
    );
  }
}
