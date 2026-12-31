import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/components/custom_slider.dart';
import 'package:venera/components/js_ui.dart';
import 'package:venera/components/rich_comment_content.dart';
import 'package:venera/components/search_results_list.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/read_later.dart';
import 'package:venera/foundation/res.dart';

import 'support/test_translations.dart';

class _JsUiHost with JsUiApi {}

class _TestMultiPageWidget extends StatefulWidget {
  const _TestMultiPageWidget({required this.loader});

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
      itemBuilder: (context, index) =>
          SizedBox(height: 80, child: Text(data[index])),
    );
  }
}

Future<void> _initComicManagers(WidgetTester tester, Directory root) async {
  App.dataPath = root.path;
  App.cachePath = root.path;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (_) async => root.path,
  );
  await tester.runAsync(() async {
    LocalManager().close();
    ReadLaterManager().close();
    HistoryManager().close();
    await LocalManager().init();
    await ReadLaterManager().init();
    await HistoryManager().init();
  });
}

void main() {
  setUpAll(() async {
    await ensureTestTranslations();
  });

  group('comic.dart p2', () {
    late Directory root;
    late dynamic prevShowFav;
    late dynamic prevShowHistory;
    late dynamic prevDisplayMode;
    late dynamic prevListMode;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('components-p2-comic-');
      prevShowFav = appdata.settings['showFavoriteStatusOnTile'];
      prevShowHistory = appdata.settings['showHistoryStatusOnTile'];
      prevDisplayMode = appdata.settings['comicDisplayMode'];
      prevListMode = appdata.settings['comicListDisplayMode'];
      appdata.settings['showFavoriteStatusOnTile'] = false;
      appdata.settings['showHistoryStatusOnTile'] = true;
      appdata.settings['comicDisplayMode'] = 'detailed';
      appdata.settings['comicListDisplayMode'] = 'paging';
    });

    tearDown(() async {
      LocalManager().close();
      ReadLaterManager().close();
      HistoryManager().close();
      appdata.settings['showFavoriteStatusOnTile'] = prevShowFav;
      appdata.settings['showHistoryStatusOnTile'] = prevShowHistory;
      appdata.settings['comicDisplayMode'] = prevDisplayMode;
      appdata.settings['comicListDisplayMode'] = prevListMode;
      if (root.existsSync()) {
        await root.delete(recursive: true);
      }
    });

    testWidgets(
      'empty badge does not throw and history page 0 is not mutated',
      (tester) async {
        await _initComicManagers(tester, root);
        final comic = Comic(
          'History Comic',
          '',
          'hist-1',
          'Author',
          const [],
          'desc',
          'local',
          null,
          null,
        );
        HistoryManager().addHistory(
          History.fromMap({
            'id': comic.id,
            'title': comic.title,
            'subtitle': '',
            'cover': '',
            'type': ComicType.local.value,
            'time': DateTime.now().millisecondsSinceEpoch,
            'ep': 1,
            'page': 0,
            'maxPage': 4,
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 360,
                height: 140,
                child: ComicTile(comic: comic, badge: ''),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(HistoryManager().find(comic.id, ComicType.local)!.page, 0);
      },
    );

    testWidgets(
      'ComicList loads outside build and ignores stale cursor pages',
      (tester) async {
        await _initComicManagers(tester, root);
        appdata.settings['comicListDisplayMode'] = 'continuous';
        final first = Completer<Res<List<Comic>>>();
        var loads = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicList(
                loadNext: (cursor) {
                  loads++;
                  if (cursor == null) return first.future;
                  return Future.value(
                    Res(<Comic>[
                      Comic(
                        'Next',
                        '',
                        'n1',
                        '',
                        const [],
                        '',
                        'local',
                        null,
                        null,
                      ),
                    ], subData: cursor),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        first.complete(
          Res(<Comic>[
            Comic('First', '', 'f1', '', const [], '', 'local', null, null),
          ], subData: 'again'),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(loads, 1);
      },
    );

    testWidgets('RatingWidget clamps to maxRating and updates from widget', (
      tester,
    ) async {
      double? reported;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: RatingWidget(
                padding: 2,
                maxRating: 5,
                value: 1,
                selectable: true,
                size: 40,
                onRatingUpdate: (value) => reported = value,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.star_border).last, warnIfMissed: false);
      await tester.pump();
      expect(reported, isNotNull);
      expect(reported, inInclusiveRange(0, 5));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: RatingWidget(
                padding: 2,
                maxRating: 5,
                value: 4,
                selectable: true,
                size: 40,
                onRatingUpdate: (value) => reported = value,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('window_frame p2', () {
    test('loadFromFile accepts integer JSON numbers', () async {
      final root = await Directory.systemTemp.createTemp('window-placement-');
      addTearDown(() async {
        if (root.existsSync()) await root.delete(recursive: true);
      });
      App.dataPath = root.path;
      await File('${root.path}/window_placement').writeAsString(
        jsonEncode({
          'width': 800,
          'height': 600,
          'x': 12,
          'y': 24,
          'isMaximized': false,
        }),
      );

      final placement = await WindowPlacement.loadFromFile();
      expect(placement.rect, const Rect.fromLTWH(12, 24, 800, 600));
      expect(placement.isMaximized, isFalse);
    });

    test('loop is reentry-safe and stopLoop cancels the timer', () {
      WindowPlacement.stopLoop();
      WindowPlacement.loop();
      final first = WindowPlacement.timer;
      expect(first, isNotNull);
      WindowPlacement.loop();
      expect(identical(WindowPlacement.timer, first), isTrue);
      WindowPlacement.stopLoop();
      expect(WindowPlacement.timer, isNull);
    });
  });

  group('navigation_bar p2', () {
    test('NaviObserver.didPop tolerates an empty route stack', () {
      final observer = NaviObserver();
      observer.didPop(
        MaterialPageRoute<void>(builder: (_) => const SizedBox()),
        null,
      );
      expect(observer.routes, isEmpty);
    });

    testWidgets('long side labels do not overflow the expanded rail', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: NaviPane(
            observer: NaviObserver(),
            navigatorKey: GlobalKey<NavigatorState>(),
            paneItems: [
              PaneItemEntry(
                label: 'A very long navigation label that should ellipsize',
                icon: Icons.home_outlined,
                activeIcon: Icons.home,
              ),
            ],
            paneActions: const [],
            pageBuilder: (_) => const SizedBox.expand(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('button p2', () {
    testWidgets(
      'initial isLoading is shown and keyboard activates the button',
      (tester) async {
        var presses = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Button.filled(
                isLoading: true,
                onPressed: () => presses++,
                child: const Text('Save'),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('Save'), findsNothing);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Button.filled(
                onPressed: () => presses++,
                child: const Text('Save'),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(presses, 1);
        expect(
          tester.getSemantics(find.byType(Button)).flagsCollection.isButton,
          isTrue,
        );
      },
    );
  });

  group('scroll p2', () {
    testWidgets('hidden scrollbar ignores pointers', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppScrollBar(
              controller: controller,
              child: ListView.builder(
                controller: controller,
                itemCount: 40,
                itemBuilder: (_, i) =>
                    SizedBox(height: 48, child: Text('Item $i')),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      controller.jumpTo(20);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));

      final ignore = tester.widgetList<IgnorePointer>(
        find.byType(IgnorePointer),
      );
      expect(ignore.any((widget) => widget.ignoring), isTrue);
    });
  });

  group('message p2', () {
    testWidgets('disposing OverlayWidget cancels toast timers', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => OverlayWidget(child!),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () =>
                    showToast(message: 'Hello', context: context, seconds: 5),
                child: const Text('Toast'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Toast'));
      await tester.pump();
      expect(find.text('Hello'), findsOneWidget);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump(const Duration(seconds: 6));
      expect(tester.takeException(), isNull);
    });
  });

  group('js_ui p2', () {
    testWidgets(
      'loading dialogs are released if cancelLoading is never called',
      (tester) async {
        final host = _JsUiHost();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const Scaffold(body: SizedBox()),
          ),
        );
        final id = host.handleUIMessage({'function': 'showLoading'});
        expect(id, isA<int>());
        await tester.pump();
        host.disposeLoadingDialogs();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('rich_comment_content p2', () {
    testWidgets('quoted attributes with spaces still parse', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: RichCommentContent(
              text: '<span style="font-weight: bold">Bolded</span>',
            ),
          ),
        ),
      );
      await tester.pump();
      final text = tester.widget<SelectableText>(find.byType(SelectableText));
      final span = text.textSpan!;
      expect(span.toPlainText(), 'Bolded');
      expect(
        span.children?.whereType<TextSpan>().any(
          (child) => child.style?.fontWeight == FontWeight.bold,
        ),
        isTrue,
      );
    });
  });

  group('select p2', () {
    testWidgets(
      'AnimatedCheckIcon animates without a redundant listener crash',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: AnimatedCheckIcon(size: 18))),
        );
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.check), findsOneWidget);
        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('flyout p2', () {
    testWidgets('controller unbinds on dispose and flyout stays on screen', (
      tester,
    ) async {
      final controller = FlyoutController();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomRight,
              child: Flyout(
                controller: controller,
                flyoutBuilder: (_) =>
                    const FlyoutContent(title: 'Menu', actions: []),
                child: const SizedBox(width: 24, height: 24),
              ),
            ),
          ),
        ),
      );
      controller.show();
      await tester.pumpAndSettle();
      expect(find.text('Menu'), findsOneWidget);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      expect(() => controller.show(), throwsA(anything));
    });
  });

  group('pop_up_widget p2', () {
    testWidgets('showPopUpWidget returns null when dismissed', (tester) async {
      late Future<String?> result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  result = showPopUpWidget<String>(
                    context,
                    const Scaffold(body: Text('Popup')),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Popup'), findsOneWidget);
      Navigator.of(
        tester.element(find.text('Popup')),
        rootNavigator: true,
      ).pop();
      await tester.pumpAndSettle();
      expect(await result, isNull);
    });
  });

  group('loading p2', () {
    testWidgets('pagination triggers within one pixel of the end', (
      tester,
    ) async {
      var pages = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: _TestMultiPageWidget(
              loader: (page) async {
                pages++;
                return Res(List.generate(8, (i) => 'p$page-$i'), subData: 3);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(pages, 1);

      final list = tester.widget<ListView>(find.byType(ListView));
      final controller =
          list.controller ??
          PrimaryScrollController.of(tester.element(find.byType(ListView)));
      controller.jumpTo(controller.position.maxScrollExtent - 0.4);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(pages, greaterThan(1));
    });
  });

  group('search_results_list p2', () {
    testWidgets(
      'jump dialog disposes its controller after the exit animation',
      (tester) async {
        appdata.settings['comicListDisplayMode'] = 'paging';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SearchResultsList(
                header: const SizedBox(),
                onVisiblePage: (_) {},
                loadPage: (page) async => const Res(<Comic>[], subData: 3),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.textContaining('P1'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(TextField), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(TextField), findsNothing);
      },
    );
  });

  group('custom_slider p2', () {
    testWidgets('arrow keys change the value through the provided focus node', (
      tester,
    ) async {
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);
      var value = 4.0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => CustomSlider(
                min: 0,
                max: 10,
                value: value,
                divisions: 10,
                focusNode: focusNode,
                onChanged: (next) => setState(() => value = next),
              ),
            ),
          ),
        ),
      );
      focusNode.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(value, 5);
    });
  });
}
