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
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/pages/favorites/favorites_page.dart';
import 'package:venera/pages/settings/settings_page.dart';

import 'support/source_fixture.dart';
import 'support/test_translations.dart';

class _FavoriteSource implements ComicSource {
  _FavoriteSource({required this.key, required this.name, required this.title});

  @override
  final String key;

  @override
  final String name;

  final String title;

  @override
  FavoriteData get favoriteData => FavoriteData(
    key: key,
    title: title,
    multiFolder: false,
    loadComic: (page, [folder]) async => const Res(<Comic>[]),
    loadNext: null,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<Directory> _initFavorites(WidgetTester tester, String prefix) async {
  final root = (await tester.runAsync(
    () => Directory.systemTemp.createTemp(prefix),
  ))!;
  App.dataPath = root.path;
  App.cachePath = root.path;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (_) async => root.path,
  );
  final manager = LocalFavoritesManager();
  manager.close();
  await tester.runAsync(() => manager.init());
  LocalManager().path = root.path;
  await tester.runAsync(() => LocalManager().init());
  return root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await ensureTestTranslations();
  });

  test('settings search includes cleanup and debug cache entries', () {
    final cleanup = searchSettingsEntries(
      'Clean import leftovers and temp files',
    );
    expect(
      cleanup.any(
        (r) => r.entry.titleKey == 'Clean import leftovers and temp files',
      ),
      isTrue,
    );

    final logs = searchSettingsEntries('Logs, Memory & Cache');
    expect(logs.any((r) => r.entry.titleKey == 'Logs, Memory & Cache'), isTrue);
  });

  test('explore page keys stay unique across sources with the same title', () {
    final pages = <String, String>{
      explorePageSettingKey('src-a', 'Latest'): 'Latest A',
      explorePageSettingKey('src-b', 'Latest'): 'Latest B',
    };
    expect(pages.length, 2);
    expect(normalizeExplorePageSettingKeys(['Latest'], pages), [
      explorePageSettingKey('src-a', 'Latest'),
      explorePageSettingKey('src-b', 'Latest'),
    ]);
    expect(serializeExplorePageSettingKeys(pages.keys.toList()), [
      explorePageSettingKey('src-a', 'Latest'),
      explorePageSettingKey('src-b', 'Latest'),
    ]);
    final unloaded = explorePageSettingKey('src-missing', 'Hidden');
    expect(normalizeExplorePageSettingKeys([unloaded], pages), [unloaded]);
    expect(resolveExplorePageSettingKeys([unloaded], pages), isEmpty);
  });

  group('Proxy parsing', () {
    Future<void> openProxy(WidgetTester tester, String proxy) async {
      final snapshot = Map<String, dynamic>.from(
        jsonDecode(jsonEncode(appdata.toJson())),
      );
      appdata.settings['proxy'] = proxy;
      addTearDown(() {
        appdata.restoreMemorySnapshot(snapshot);
      });
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          home: const Scaffold(body: NetworkSettings()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Proxy'));
      await tester.pumpAndSettle();
    }

    String fieldText(WidgetTester tester, String label) {
      final field = find.widgetWithText(TextFormField, label);
      return tester.widget<TextFormField>(field).controller!.text;
    }

    testWidgets('parses passwords containing colons', (tester) async {
      await openProxy(tester, 'user:p:ss@127.0.0.1:7890');
      expect(fieldText(tester, 'Host'), '127.0.0.1');
      expect(fieldText(tester, 'Port'), '7890');
      expect(fieldText(tester, 'Username'), 'user');
      expect(fieldText(tester, 'Password'), 'p:ss');
    });

    testWidgets('parses passwords containing @', (tester) async {
      await openProxy(tester, 'user:p@ss@127.0.0.1:7890');
      expect(fieldText(tester, 'Host'), '127.0.0.1');
      expect(fieldText(tester, 'Port'), '7890');
      expect(fieldText(tester, 'Username'), 'user');
      expect(fieldText(tester, 'Password'), 'p@ss');
    });

    testWidgets('parses IPv6 host literals', (tester) async {
      await openProxy(tester, '[::1]:8080');
      expect(fieldText(tester, 'Host'), '::1');
      expect(fieldText(tester, 'Port'), '8080');
    });
  });

  testWidgets('sortFolders does not rewrite order when cancelled', (
    tester,
  ) async {
    final root = await _initFavorites(tester, 'fav-sort-p2-');
    final snapshot = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(appdata.toJson())),
    );
    final manager = LocalFavoritesManager();
    manager.createFolder('Alpha');
    manager.createFolder('Beta');
    manager.updateOrder(['Alpha', 'Beta']);
    addTearDown(() async {
      manager.close();
      appdata.restoreMemorySnapshot(snapshot);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      await tester.runAsync(() => root.delete(recursive: true));
    });

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.rootNavigatorKey,
        home: const Scaffold(body: SizedBox()),
      ),
    );
    final future = sortFolders();
    await tester.pumpAndSettle();
    expect(find.text('Alpha'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await future;
    expect(manager.folderNames, ['Alpha', 'Beta']);
  });

  testWidgets(
    'local folder names are not replaced by colliding source titles',
    (tester) async {
      final root = await _initFavorites(tester, 'fav-collide-p2-');
      final snapshot = Map<String, dynamic>.from(
        jsonDecode(jsonEncode(appdata.toJson())),
      );
      final prevImplicit = Map<String, dynamic>.from(appdata.implicitData);
      final manager = LocalFavoritesManager();
      const sourceKey = 'collide-src';
      manager.createFolder(sourceKey);
      final source = _FavoriteSource(
        key: sourceKey,
        name: 'Source Name',
        title: 'Network Favorites Title',
      );
      ComicSourceManager().add(source);
      appdata.settings['favorites'] = [sourceKey];
      appdata.implicitData['favoriteFolder'] = null;
      addTearDown(() async {
        ComicSourceManager().remove(sourceKey);
        manager.close();
        appdata.restoreMemorySnapshot(snapshot);
        appdata.implicitData
          ..clear()
          ..addAll(prevImplicit);
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        await tester.runAsync(() => root.delete(recursive: true));
      });

      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          home: const Scaffold(body: FavoritesPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(sourceKey), findsWidgets);
      expect(find.text('Network Favorites Title'), findsWidgets);
    },
  );

  testWidgets('keyword blocking rejects empty strings', (tester) async {
    final snapshot = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(appdata.toJson())),
    );
    appdata.settings['blockedWords'] = <String>[];
    addTearDown(() {
      appdata.restoreMemorySnapshot(snapshot);
    });

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.rootNavigatorKey,
        home: const Scaffold(body: ExploreSettings()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Keyword blocking'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Keyword blocking'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Button, 'Add').last);
    await tester.pumpAndSettle();
    expect(appdata.settings['blockedWords'], isEmpty);
    expect(find.text('Keyword cannot be empty'), findsOneWidget);
  });

  testWidgets('explore page settings list both sources with the same title', (
    tester,
  ) async {
    final snapshot = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(appdata.toJson())),
    );
    final sourceA = sourceFixture(
      name: 'Source A',
      key: 'explore-a-p2',
      explore: [
        ExplorePageData(
          'Latest',
          ExplorePageType.singlePageWithMultiPart,
          null,
          null,
          () async => const Res(<ExplorePagePart>[]),
          null,
        ),
      ],
    );
    final sourceB = sourceFixture(
      name: 'Source B',
      key: 'explore-b-p2',
      explore: [
        ExplorePageData(
          'Latest',
          ExplorePageType.singlePageWithMultiPart,
          null,
          null,
          () async => const Res(<ExplorePagePart>[]),
          null,
        ),
      ],
    );
    ComicSourceManager().add(sourceA);
    ComicSourceManager().add(sourceB);
    appdata.settings['explore_pages'] = <String>[];
    addTearDown(() {
      ComicSourceManager().remove(sourceA.key);
      ComicSourceManager().remove(sourceB.key);
      appdata.restoreMemorySnapshot(snapshot);
    });

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.rootNavigatorKey,
        home: Scaffold(body: setExplorePagesWidget()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
    expect(find.byType(SingleChildScrollView), findsWidgets);
  });

  testWidgets('default folder dropdown refreshes after folder creation', (
    tester,
  ) async {
    final root = await _initFavorites(tester, 'fav-dropdown-p2-');
    final snapshot = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(appdata.toJson())),
    );
    final manager = LocalFavoritesManager();
    addTearDown(() async {
      manager.close();
      appdata.restoreMemorySnapshot(snapshot);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      await tester.runAsync(() => root.delete(recursive: true));
    });

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: LocalFavoritesSettings())),
    );
    await tester.pumpAndSettle();
    expect(find.text('FreshFolder'), findsNothing);
    manager.createFolder('FreshFolder');
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Default favorite folder'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    final tile = find.ancestor(
      of: find.text('Default favorite folder'),
      matching: find.byType(ListTile),
    );
    await tester.tap(find.descendant(of: tile, matching: find.byType(Select)));
    await tester.pumpAndSettle();
    expect(find.text('FreshFolder'), findsWidgets);
  });

  testWidgets('linked-folder sync labels do not overflow on a narrow screen', (
    tester,
  ) async {
    final root = await _initFavorites(tester, 'fav-overflow-p2-');
    final snapshot = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(appdata.toJson())),
    );
    final prevImplicit = Map<String, dynamic>.from(appdata.implicitData);
    final manager = LocalFavoritesManager();
    manager.createFolder('Linked');
    final source = _FavoriteSource(
      key: 'overflow-src',
      name: 'A Very Long Comic Source Name For Overflow',
      title: 'Overflow Source',
    );
    ComicSourceManager().add(source);
    manager.linkFolderToNetwork('Linked', source.key, 'remote-folder');
    addTearDown(() async {
      ComicSourceManager().remove(source.key);
      manager.close();
      appdata.restoreMemorySnapshot(snapshot);
      appdata.implicitData
        ..clear()
        ..addAll(prevImplicit);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      await tester.runAsync(() => root.delete(recursive: true));
    });

    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.rootNavigatorKey,
        home: const Scaffold(body: FavoritesPage(initialLocalFolder: 'Linked')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.sync));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('reorder reverse updates the parent comic list', (tester) async {
    final root = await _initFavorites(tester, 'fav-reorder-p2-');
    final snapshot = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(appdata.toJson())),
    );
    final prevImplicit = Map<String, dynamic>.from(appdata.implicitData);
    final manager = LocalFavoritesManager();
    manager.createFolder('Reorder');
    manager.addComics('Reorder', [
      FavoriteItem(
        id: 'c1',
        name: 'First Comic',
        coverPath: '',
        author: 'A',
        type: ComicType.local,
        tags: const [],
      ),
      FavoriteItem(
        id: 'c2',
        name: 'Second Comic',
        coverPath: '',
        author: 'B',
        type: ComicType.local,
        tags: const [],
      ),
    ]);
    addTearDown(() async {
      manager.close();
      appdata.restoreMemorySnapshot(snapshot);
      appdata.implicitData
        ..clear()
        ..addAll(prevImplicit);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      await tester.runAsync(() => root.delete(recursive: true));
    });

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.rootNavigatorKey,
        home: const Scaffold(
          body: FavoritesPage(initialLocalFolder: 'Reorder'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('favorites-folder-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reorder').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.swap_vert));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 250));
    expect(manager.getFolderComics('Reorder').map((e) => e.id).toList(), [
      'c2',
      'c1',
    ]);
  });
}
