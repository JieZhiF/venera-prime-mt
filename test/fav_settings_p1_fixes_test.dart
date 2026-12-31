import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/background_tasks.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/pages/favorites/favorites_page.dart';
import 'package:venera/pages/settings/settings_page.dart';
import 'package:venera/utils/data_sync.dart';

import 'support/test_translations.dart';

class _NoDataSync extends Fake implements DataSync {
  @override
  void onDataChanged() {}

  @override
  Future<Res<bool>> uploadData({
    bool force = false,
    bool allowOverwriteNewer = false,
  }) async => const Res(true);

  @override
  Future<Res<bool>> downloadData() async => const Res(true);
}

class _ThrowingDataSync extends Fake implements DataSync {
  _ThrowingDataSync({this.throwError, this.result});

  final Object? throwError;
  final Res<bool>? result;
  int uploadCalls = 0;

  @override
  void onDataChanged() {}

  @override
  Future<Res<bool>> uploadData({
    bool force = false,
    bool allowOverwriteNewer = false,
  }) async {
    uploadCalls++;
    if (throwError != null) throw throwError!;
    return result ?? const Res(true);
  }

  @override
  Future<Res<bool>> downloadData() async {
    if (throwError != null) throw throwError!;
    return result ?? const Res(true);
  }
}

class _NullErrorRes extends Res<bool> {
  const _NullErrorRes() : super(null);

  @override
  bool get error => true;

  @override
  String? get errorMessage => null;
}

class _MultiFolderSource implements ComicSource {
  _MultiFolderSource({
    required this.key,
    required this.loadFoldersImpl,
  });

  @override
  final String key;

  final Future<Res<Map<String, String>>> Function() loadFoldersImpl;

  @override
  FavoriteData get favoriteData => FavoriteData(
    key: key,
    title: 'Multi Folder Test',
    multiFolder: true,
    loadComic: (page, [folder]) async => const Res(<Comic>[]),
    loadNext: null,
    loadFolders: ([comicId]) => loadFoldersImpl(),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SlowComicSource implements ComicSource {
  @override
  String get key => 'fav-p1-slow';

  Completer<void>? gate;

  @override
  LoadComicFunc get loadComicInfo => (id) async {
    await gate?.future;
    return Res(
      ComicDetails.fromJson({
        'title': 'Updated $id',
        'cover': '',
        'tags': <String, dynamic>{},
        'sourceKey': key,
        'comicId': id,
      }),
    );
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await ensureTestTranslations();
  });

  group('validateFolderName', () {
    test('rejects reserved names and accepts normal names', () async {
      final root = await Directory.systemTemp.createTemp('validate-folder-');
      App.dataPath = root.path;
      App.cachePath = root.path;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => root.path,
          );
      final manager = LocalFavoritesManager();
      manager.close();
      await manager.init();
      try {
        expect(validateFolderName('folder_order'), isNotNull);
        expect(validateFolderName('folder_sync'), isNotNull);
        expect(validateFolderName('^_^[%local_all%]^_^'), isNotNull);
        expect(validateFolderName('ValidFolder'), isNull);
      } finally {
        manager.close();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              null,
            );
        await root.delete(recursive: true);
      }
    });
  });

  group('ReaderSettings scope isolation', () {
    testWidgets(
      'readerScrollSpeed and longPressZoomPosition visibility follow comic scope',
      (tester) async {
        final snapshot = Map<String, dynamic>.from(
          jsonDecode(jsonEncode(appdata.toJson())),
        );
        final prevSync = DataSync.instance;
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('reader-scope-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        DataSync.instance = _NoDataSync();
        const comicId = 'scope-comic';
        const sourceKey = 'scope-source';
        addTearDown(() async {
          appdata.restoreMemorySnapshot(snapshot);
          DataSync.instance = prevSync;
          await tester.runAsync(() => root.delete(recursive: true));
        });

        // Global is gallery + longPress disabled, comic is continuous + longPress enabled.
        appdata.settings['readerMode'] = 'galleryLeftToRight';
        appdata.settings['enableLongPressToZoom'] = false;
        appdata.settings['deviceId'] = '';
        appdata.settings.setEnabledComicSpecificSettings(
          comicId,
          sourceKey,
          true,
        );
        appdata.settings.setReaderSetting(
          comicId,
          sourceKey,
          'readerMode',
          'continuousTopToBottom',
        );
        appdata.settings.setReaderSetting(
          comicId,
          sourceKey,
          'enableLongPressToZoom',
          true,
        );
        appdata.settings.setReaderSetting(
          comicId,
          sourceKey,
          'readerScreenPicNumberForLandscape',
          3,
        );
        appdata.settings['readerScreenPicNumberForLandscape'] = 4;

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ReaderSettings(comicId: comicId, comicSource: sourceKey),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('Mouse scroll speed'),
          300,
        );
        expect(find.text('Mouse scroll speed'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Long press zoom position'),
          300,
        );
        expect(find.text('Long press zoom position'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'showChapterComments off clears showChapterCommentsAtEnd in device scope',
      (tester) async {
        final snapshot = Map<String, dynamic>.from(
          jsonDecode(jsonEncode(appdata.toJson())),
        );
        final prevSync = DataSync.instance;
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('reader-device-scope-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        DataSync.instance = _NoDataSync();
        addTearDown(() async {
          appdata.restoreMemorySnapshot(snapshot);
          DataSync.instance = prevSync;
          await tester.runAsync(() => root.delete(recursive: true));
        });

        appdata.settings['deviceId'] = 'dev-scope-1';
        appdata.settings['showChapterComments'] = true;
        appdata.settings['showChapterCommentsAtEnd'] = true;
        appdata.settings['readerMode'] = 'galleryLeftToRight';
        appdata.settings.setEnabledDeviceSpecificSettings(true);
        appdata.settings.setDeviceReaderSetting('showChapterComments', true);
        appdata.settings.setDeviceReaderSetting(
          'showChapterCommentsAtEnd',
          true,
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ReaderSettings(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final tile = find.widgetWithText(ListTile, 'Show Chapter Comments');
        await tester.scrollUntilVisible(tile, 300);
        await tester.pumpAndSettle();
        final toggle = find.descendant(of: tile, matching: find.byType(Switch));
        await tester.tap(toggle);
        await tester.pumpAndSettle();

        expect(
          appdata.settings.getDeviceReaderSetting('showChapterCommentsAtEnd'),
          isFalse,
        );
        expect(appdata.settings['showChapterCommentsAtEnd'], isTrue);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  group('WebDAV and Proxy settings', () {
    testWidgets(
      'WebDAV password is obscured, toggleable, persists across rebuilds, and restores on throw',
      (tester) async {
        final snapshot = Map<String, dynamic>.from(
          jsonDecode(jsonEncode(appdata.toJson())),
        );
        final prevImplicit = Map<String, dynamic>.from(appdata.implicitData);
        final prevSync = DataSync.instance;
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('webdav-p1-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        appdata.settings['webdav'] = [
          'https://old.example.com/dav',
          'olduser',
          'oldpass',
        ];
        appdata.implicitData['webdavAutoSync'] = false;
        final throwingSync = _ThrowingDataSync(
          throwError: StateError('boom'),
        );
        DataSync.instance = throwingSync;
        addTearDown(() async {
          appdata.restoreMemorySnapshot(snapshot);
          appdata.implicitData
            ..clear()
            ..addAll(prevImplicit);
          DataSync.instance = prevSync;
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showWebdavSettings(context),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        final passwordField = find.widgetWithText(TextField, 'Password');
        expect(
          tester.widget<TextField>(passwordField).obscureText,
          isTrue,
        );
        final initialController =
            tester.widget<TextField>(passwordField).controller;
        await tester.enterText(passwordField, 'newsecret');
        await tester.pump();

        // Toggle password visibility -> rebuilds with same controller.
        await tester.tap(
          find.descendant(
            of: passwordField,
            matching: find.byIcon(Icons.visibility_off),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(passwordField).obscureText,
          isFalse,
        );
        expect(
          tester.widget<TextField>(passwordField).controller,
          same(initialController),
        );
        expect(initialController!.text, 'newsecret');

        final continueFinder = find.text('Continue');
        await tester.ensureVisible(continueFinder);
        await tester.pumpAndSettle();
        await tester.tap(continueFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(throwingSync.uploadCalls, 1);
        expect(appdata.settings['webdav'], [
          'https://old.example.com/dav',
          'olduser',
          'oldpass',
        ]);
        expect(appdata.implicitData['webdavAutoSync'], isFalse);

        // Button must not remain stuck in loading state.
        final continueButton = tester.widget<Button>(
          find.ancestor(
            of: find.text('Continue'),
            matching: find.byType(Button),
          ),
        );
        expect(continueButton.isLoading, isFalse);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets(
      'WebDAV Continue handles Res.error with null errorMessage without crashing',
      (tester) async {
        final snapshot = Map<String, dynamic>.from(
          jsonDecode(jsonEncode(appdata.toJson())),
        );
        final prevImplicit = Map<String, dynamic>.from(appdata.implicitData);
        final prevSync = DataSync.instance;
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('webdav-null-err-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        appdata.settings['webdav'] = [
          'https://old.example.com/dav',
          'u',
          'p',
        ];
        final nullErrorSync = _ThrowingDataSync(
          result: const _NullErrorRes(),
        );
        DataSync.instance = nullErrorSync;
        addTearDown(() async {
          appdata.restoreMemorySnapshot(snapshot);
          appdata.implicitData
            ..clear()
            ..addAll(prevImplicit);
          DataSync.instance = prevSync;
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showWebdavSettings(context),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        final continueFinder = find.text('Continue');
        await tester.ensureVisible(continueFinder);
        await tester.pumpAndSettle();
        await tester.tap(continueFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(nullErrorSync.uploadCalls, 1);
        expect(tester.takeException(), isNull);
        expect(appdata.settings['webdav'], [
          'https://old.example.com/dav',
          'u',
          'p',
        ]);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets('Proxy password field is obscured and reuses controllers', (
      tester,
    ) async {
      final snapshot = Map<String, dynamic>.from(
        jsonDecode(jsonEncode(appdata.toJson())),
      );
      appdata.settings['proxy'] = 'user:pass@127.0.0.1:7890';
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

      final passwordField = find.widgetWithText(TextFormField, 'Password');
      expect(passwordField, findsOneWidget);
      final textFieldFinder = find.descendant(
        of: passwordField,
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(textFieldFinder).obscureText, isTrue);
      final initialController =
          tester.widget<TextField>(textFieldFinder).controller;

      await tester.tap(
        find.descendant(
          of: passwordField,
          matching: find.byIcon(Icons.visibility_off),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.widget<TextField>(textFieldFinder).obscureText, isFalse);
      expect(
        tester.widget<TextField>(textFieldFinder).controller,
        same(initialController),
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('LogsPage and Cache Limit', () {
    testWidgets('LogsPage renders and filters cleanly with persistent controller', (
      tester,
    ) async {
      Log.addLog(LogLevel.info, 'test', 'hello');
      await tester.pumpWidget(
        const MaterialApp(home: LogsPage()),
      );
      await tester.pumpAndSettle();
      final listView = tester.widget<ListView>(find.byType(ListView));
      final initialController = listView.controller;
      expect(initialController, isNotNull);

      await tester.tap(find.byIcon(Icons.filter_list_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.text('error').last);
      await tester.pumpAndSettle();

      final listViewAfter = tester.widget<ListView>(find.byType(ListView));
      expect(listViewAfter.controller, same(initialController));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Cache Limit rejects 0 and oversized values without throwing', (
      tester,
    ) async {
      final snapshot = Map<String, dynamic>.from(
        jsonDecode(jsonEncode(appdata.toJson())),
      );
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('cache-limit-p1-'),
      ))!;
      App.dataPath = root.path;
      App.cachePath = root.path;
      LocalManager().path = root.path;
      CacheManager.instance?.close();
      CacheManager.instance = null;
      appdata.settings['cacheSize'] = 200;
      addTearDown(() async {
        CacheManager.instance?.close();
        CacheManager.instance = null;
        appdata.restoreMemorySnapshot(snapshot);
        await tester.runAsync(() => root.delete(recursive: true));
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          home: const Scaffold(body: AppSettings()),
        ),
      );
      await tester.pump();

      final row = find.widgetWithText(ListTile, 'Cache Limit');
      await tester.scrollUntilVisible(row, 200);
      await tester.pump();
      await tester.tap(find.descendant(of: row, matching: find.text('Set')));
      await tester.pumpAndSettle();

      final field = find.byType(TextField);
      await tester.enterText(field, '0');
      await tester.tap(find.text('Confirm'));
      await tester.pump();
      expect(appdata.settings['cacheSize'], 200);
      expect(tester.takeException(), isNull);

      await tester.enterText(field, '999999999999999999999999');
      await tester.tap(find.text('Confirm'));
      await tester.pump();
      expect(appdata.settings['cacheSize'], 200);
      expect(tester.takeException(), isNull);

      await tester.enterText(field, '256');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(appdata.settings['cacheSize'], 256);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('Favorites P1 fixes', () {
    testWidgets(
      'FavoritesPage preserves saved All folder and falls back safely for missing network folder',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('fav-page-p1-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        );
        final prevImplicit = Map<String, dynamic>.from(appdata.implicitData);
        final snapshot = Map<String, dynamic>.from(
          jsonDecode(jsonEncode(appdata.toJson())),
        );
        appdata.settings['favorites'] = <String>[];
        final manager = LocalFavoritesManager();
        manager.close();
        await tester.runAsync(() => manager.init());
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

        // 1. Saved All folder label must not be wiped to null.
        appdata.implicitData['favoriteFolder'] = {
          'name': '^_^[%local_all%]^_^',
          'isNetwork': false,
        };
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const Scaffold(body: FavoritesPage()),
          ),
        );
        await tester.pumpAndSettle();
        final dynamic state1 = tester.state(find.byType(FavoritesPage));
        expect(state1.folder, '^_^[%local_all%]^_^');
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();

        // 2. Missing network folder resets via post-frame callback without build mutation errors.
        appdata.implicitData['favoriteFolder'] = {
          'name': 'nonexistent-source',
          'isNetwork': true,
        };
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const Scaffold(body: FavoritesPage()),
          ),
        );
        await tester.pump();
        await tester.pumpAndSettle();
        final dynamic state2 = tester.state(find.byType(FavoritesPage));
        expect(state2.folder, isNull);
        expect(state2.isNetwork, isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'updateComicsInfo returns null when cancelled instead of empty list',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('fav-update-cancel-'),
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
        final source = _SlowComicSource()..gate = Completer<void>();
        ComicSourceManager().add(source);
        manager.createFolder('F1');
        manager.addComics('F1', [
          FavoriteItem(
            id: '1',
            name: 'Keep me',
            coverPath: '',
            author: '',
            type: ComicType.fromKey(source.key),
            tags: const [],
          ),
        ]);
        addTearDown(() async {
          ComicSourceManager().remove(source.key);
          manager.close();
          BackgroundTasks.instance.clearFinished();
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const Scaffold(),
          ),
        );
        final future = updateComicsInfo('F1');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final task = BackgroundTasks.instance.latest(favoriteInfoTaskKey('F1'))!;
        task.requestCancel();
        source.gate!.complete();
        await tester.pump();
        final res = await future;
        expect(res, isNull);
        expect(manager.getFolderComics('F1').single.name, 'Keep me');
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'mobile folder drawer does not overwrite favPage.folderList',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('fav-drawer-p1-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final manager = LocalFavoritesManager();
        manager.close();
        await tester.runAsync(() => manager.init());
        final snapshot = Map<String, dynamic>.from(
          jsonDecode(jsonEncode(appdata.toJson())),
        );
        appdata.settings['favorites'] = <String>[];
        addTearDown(() async {
          manager.close();
          appdata.restoreMemorySnapshot(snapshot);
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const Scaffold(body: FavoritesPage()),
          ),
        );
        await tester.pumpAndSettle();
        final dynamic state = tester.state(find.byType(FavoritesPage));
        final persistentFolderList = state.folderList;
        expect(persistentFolderList, isNotNull);

        state.showFolderSelector();
        await tester.pumpAndSettle();
        expect(state.folderList, same(persistentFolderList));

        App.rootPop();
        await tester.pumpAndSettle();
        expect(state.folderList, same(persistentFolderList));
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'NetworkFavoritePage multi-folder loads once across parent rebuilds',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('net-fav-p1-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        final manager = LocalFavoritesManager();
        manager.close();
        await tester.runAsync(() => manager.init());
        final snapshot = Map<String, dynamic>.from(
          jsonDecode(jsonEncode(appdata.toJson())),
        );
        var loadCalls = 0;
        final source = _MultiFolderSource(
          key: 'multi-p1-test',
          loadFoldersImpl: () async {
            loadCalls++;
            return const Res({'a': 'Folder A', 'b': 'Folder B'});
          },
        );
        ComicSourceManager().add(source);
        appdata.settings['favorites'] = [source.key];
        appdata.implicitData['favoriteFolder'] = {
          'name': source.key,
          'isNetwork': true,
        };
        addTearDown(() async {
          ComicSourceManager().remove(source.key);
          manager.close();
          appdata.restoreMemorySnapshot(snapshot);
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const Scaffold(body: FavoritesPage()),
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pumpAndSettle();
        expect(loadCalls, 1);
        expect(find.text('Folder A'), findsOneWidget);
        expect(find.text('Folder B'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
