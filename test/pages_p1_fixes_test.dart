import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/pages/auth_page.dart';
import 'package:venera/pages/categories_page.dart';
import 'package:venera/pages/category_comics_page.dart';
import 'package:venera/pages/comic_source_page.dart';
import 'package:venera/pages/explore_page.dart';
import 'package:venera/pages/local_comics_page.dart';
import 'package:venera/pages/search_page.dart';
import 'package:venera/pages/webview.dart';

import 'support/test_translations.dart';

class _FakeComicSource implements ComicSource {
  @override
  final String key;
  @override
  final String name;
  @override
  final List<ExplorePageData> explorePages;
  @override
  final CategoryData? categoryData;
  @override
  final CategoryComicsData? categoryComicsData;
  @override
  Map<String, Map<String, String>>? get translations => null;

  _FakeComicSource({
    required this.key,
    required this.name,
    this.explorePages = const [],
    this.categoryData,
    this.categoryComicsData,
  });

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await ensureTestTranslations();
  });

  group('webview helpers and DesktopWebview safety', () {
    test('isAllowedExternalWebviewUrl allows only http/https with host', () {
      expect(isAllowedExternalWebviewUrl('https://example.com/a'), isTrue);
      expect(isAllowedExternalWebviewUrl('http://localhost:8080'), isTrue);
      expect(isAllowedExternalWebviewUrl('javascript:alert(1)'), isFalse);
      expect(isAllowedExternalWebviewUrl('file:///etc/passwd'), isFalse);
      expect(isAllowedExternalWebviewUrl('intent://foo'), isFalse);
      expect(isAllowedExternalWebviewUrl('https://'), isFalse);
      expect(isAllowedExternalWebviewUrl('   '), isFalse);
    });

    test('stripSurroundingQuotes guards short and mismatched strings', () {
      expect(stripSurroundingQuotes(''), '');
      expect(stripSurroundingQuotes('"'), '"');
      expect(stripSurroundingQuotes("'"), "'");
      expect(stripSurroundingQuotes('"Mozilla"'), 'Mozilla');
      expect(stripSurroundingQuotes("'Mozilla'"), 'Mozilla');
      expect(stripSurroundingQuotes('"Mozilla\''), '"Mozilla\'');
      expect(stripSurroundingQuotes('Mozilla'), 'Mozilla');
    });

    test('normalizeWebviewCookieUrl preserves scheme and trims slashes', () {
      expect(
        normalizeWebviewCookieUrl(' https://example.com/// '),
        'https://example.com',
      );
      expect(
        normalizeWebviewCookieUrl('https://example.com'),
        'https://example.com',
      );
      expect(normalizeWebviewCookieUrl(''), '');
      expect(normalizeWebviewCookieUrl('///'), '');
    });

    test(
      'DesktopWebview safely ignores invalid messages and closed state',
      () async {
        String? observedTitle;
        final webview = DesktopWebview(
          initialUrl: 'https://example.com',
          onTitleChange: (title, _) => observedTitle = title,
        );

        expect(() => webview.onMessage(''), returnsNormally);
        expect(() => webview.onMessage('not-json'), returnsNormally);
        expect(
          () => webview.onMessage('{"id":"document_created","data":"bad"}'),
          returnsNormally,
        );
        expect(observedTitle, isNull);

        webview.onMessage(
          jsonEncode({
            'id': 'document_created',
            'data': {'title': 'Hello', 'ua': 'TestUA'},
          }),
        );
        expect(webview.title, 'Hello');
        expect(webview.userAgent, 'TestUA');
        expect(observedTitle, 'Hello');

        expect(await webview.evaluateJavascript('1+1'), isNull);
        expect(await webview.getCookies('https://example.com'), isEmpty);

        final timer = Timer.periodic(const Duration(seconds: 5), (_) {});
        webview.timer = timer;
        webview.close();
        expect(timer.isActive, isFalse);
        expect(webview.timer, isNull);
      },
    );
  });

  group('extractSourceFileNameFromUrl', () {
    test('extracts clean filename and rejects invalid URLs/segments', () {
      expect(
        extractSourceFileNameFromUrl(
          'https://example.com/sources/demo.js?v=1#top',
        ),
        'demo.js',
      );
      expect(extractSourceFileNameFromUrl('https://example.com/'), isNull);
      expect(extractSourceFileNameFromUrl('///'), isNull);
      expect(extractSourceFileNameFromUrl('file:///tmp/demo.js'), isNull);
      expect(extractSourceFileNameFromUrl('https://example.com/..'), isNull);
      expect(
        extractSourceFileNameFromUrl('https://example.com/%2e%2e%2fbad.js'),
        isNull,
      );
      expect(
        extractSourceFileNameFromUrl('https://user:pass@example.com/a.js'),
        isNull,
      );
    });
  });

  group('SearchOptionWidget safe multi-select jsonDecode', () {
    test('decodeSearchMultiSelectValue handles corrupt JSON gracefully', () {
      expect(decodeSearchMultiSelectValue('["a","b"]'), ['a', 'b']);
      expect(decodeSearchMultiSelectValue('not-json'), isEmpty);
      expect(decodeSearchMultiSelectValue('{}'), isEmpty);
      expect(decodeSearchMultiSelectValue('null'), isEmpty);
      expect(decodeSearchMultiSelectValue(''), isEmpty);
    });

    testWidgets('SearchOptionWidget renders and toggles when value is corrupt', (
      tester,
    ) async {
      String? updated;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SearchOptionWidget(
              option: SearchOptions(
                LinkedHashMap<String, String>.from({
                  'k1': 'One',
                  'k2': 'Two',
                }),
                'Tags',
                'multi-select',
                '[]',
              ),
              value: '{broken-json',
              sourceKey: 'test',
              onChanged: (v) => updated = v,
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('One'));
      await tester.pump();
      expect(updated, '["k1"]');
    });
  });

  group('AuthPage PlatformException and mounted guards', () {
    const channel = MethodChannel('plugins.flutter.io/local_auth');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    testWidgets('catches PlatformException without unlocking', (tester) async {
      var unlocked = false;
      final previousMuted = Log.isMuted;
      Log.isMuted = true;
      addTearDown(() => Log.isMuted = previousMuted);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getAvailableBiometrics') {
              return ['fingerprint'];
            }
            if (call.method == 'deviceSupportsBiometrics') return true;
            if (call.method == 'authenticate') {
              throw PlatformException(
                code: 'auth_in_progress',
                message: 'busy',
              );
            }
            return null;
          });

      await tester.pumpWidget(
        MaterialApp(home: AuthPage(onSuccessfulAuth: () => unlocked = true)),
      );
      await tester.pumpAndSettle();
      expect(unlocked, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('does not call onSuccessfulAuth after unmount', (tester) async {
      var unlocked = false;
      final completer = Completer<bool>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'deviceSupportsBiometrics') return false;
            if (call.method == 'isDeviceSupported') return completer.future;
            return null;
          });

      await tester.pumpWidget(
        MaterialApp(home: AuthPage(onSuccessfulAuth: () => unlocked = true)),
      );
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      completer.complete(false);
      await tester.pump();
      expect(unlocked, isFalse);
      expect(tester.takeException(), isNull);
    });
  });

  group('ExplorePage and CategoriesPage TabController lifecycle', () {
    testWidgets('MultiPart explore loads once across rebuilds', (tester) async {
      var loadCalls = 0;
      final loadCompleter = Completer<Res<List<ExplorePagePart>>>();
      final source = _FakeComicSource(
        name: 'Test Multi',
        key: 'test_multi_p1',
        explorePages: [
          ExplorePageData(
            'MultiPartP1',
            ExplorePageType.singlePageWithMultiPart,
            null,
            null,
            () {
              loadCalls++;
              return loadCompleter.future;
            },
            null,
          ),
        ],
      );
      final originalPages = appdata.settings['explore_pages'];
      ComicSourceManager().add(source);
      appdata.settings['explore_pages'] = ['MultiPartP1'];
      addTearDown(() {
        appdata.settings['explore_pages'] = originalPages;
        ComicSourceManager().remove(source.key);
      });

      final trigger = ValueNotifier<int>(0);
      addTearDown(trigger.dispose);
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          home: NaviPane(
            observer: NaviObserver(),
            navigatorKey: GlobalKey<NavigatorState>(),
            initialPage: 0,
            paneItems: [
              PaneItemEntry(
                label: 'Explore',
                icon: Icons.explore,
                activeIcon: Icons.explore,
              ),
            ],
            paneActions: const [],
            pageBuilder: (_) => ValueListenableBuilder<int>(
              valueListenable: trigger,
              builder: (_, value, __) =>
                  Stack(children: [const ExplorePage(), Text('tick:$value')]),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(loadCalls, 1);

      trigger.value = 1;
      await tester.pump();
      trigger.value = 2;
      await tester.pump();
      expect(loadCalls, 1);

      loadCompleter.complete(const Res(<ExplorePagePart>[]));
      await tester.pumpAndSettle();
      expect(loadCalls, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('CategoriesPage swaps TabController without early dispose', (
      tester,
    ) async {
      final originalCategories = appdata.settings['categories'];
      final s1 = _FakeComicSource(
        name: 'Cat1',
        key: 'cat1_p1',
        categoryData: CategoryData(
          title: 'Cat1',
          categories: const [],
          enableRankingPage: false,
          key: 'cat_key_1',
        ),
      );
      final s2 = _FakeComicSource(
        name: 'Cat2',
        key: 'cat2_p1',
        categoryData: CategoryData(
          title: 'Cat2',
          categories: const [],
          enableRankingPage: false,
          key: 'cat_key_2',
        ),
      );
      ComicSourceManager().add(s1);
      ComicSourceManager().add(s2);
      appdata.settings['categories'] = ['cat_key_1'];
      addTearDown(() {
        appdata.settings['categories'] = originalCategories;
        ComicSourceManager().remove(s1.key);
        ComicSourceManager().remove(s2.key);
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          home: const CategoriesPage(),
        ),
      );
      await tester.pump();

      appdata.settings['categories'] = ['cat_key_1', 'cat_key_2'];
      appdata.settings.notifyListeners();
      await tester.pump();
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  });

  group('CategoryComicsPage mounted guard', () {
    testWidgets('ignores optionsLoader completion after unmount', (
      tester,
    ) async {
      final completer = Completer<Res<List<CategoryComicsOptions>>>();
      final source = _FakeComicSource(
        name: 'CatLoad',
        key: 'cat_load_p1',
        categoryData: CategoryData(
          title: 'CatLoad',
          categories: const [],
          enableRankingPage: false,
          key: 'cat_load_key',
        ),
        categoryComicsData: CategoryComicsData(
          load: (_, __, ___, ____) async => const Res([]),
          optionsLoader: (_, __) => completer.future,
        ),
      );
      ComicSourceManager().add(source);
      addTearDown(() {
        ComicSourceManager().remove(source.key);
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: CategoryComicsPage(
            category: 'all',
            categoryKey: 'cat_load_key',
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      completer.complete(const Res(<CategoryComicsOptions>[]));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('showDeleteChaptersPopWindow safety', () {
    testWidgets('handles null chapters map and closes popup safely', (
      tester,
    ) async {
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('delete-chapters-test-'),
      );
      addTearDown(() async {
        await tester.runAsync(() async {
          if (tempDir != null && tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });
      });
      final comic = LocalComic(
        id: '1',
        title: 'Test Comic',
        subtitle: '',
        tags: const [],
        directory: tempDir!.path,
        chapters: null,
        cover: '',
        comicType: ComicType.local,
        downloadedChapters: const ['ch1'],
        createdAt: DateTime(2026),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDeleteChaptersPopWindow(context, comic),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Unknown Chapter'), findsOneWidget);
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();
      expect(find.text('Unknown Chapter'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
