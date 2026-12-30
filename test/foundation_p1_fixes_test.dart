import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/follow_updates.dart';
import 'package:venera/foundation/js_engine.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/main.dart';
import 'package:venera/pages/auth_page.dart';
import 'package:venera/utils/translations.dart';

class _TestComicSource implements ComicSource {
  _TestComicSource(this.key);

  @override
  final String key;

  @override
  String get name => 'Test Source $key';

  @override
  bool get enableTagsTranslate => false;

  @override
  final Map<String, dynamic> data = {'setting': 'keep', 'settings': {'a': 1}};

  int saveCalls = 0;

  @override
  Future<void> saveData() async {
    saveCalls++;
  }

  Completer<void>? gate;
  int loadCalls = 0;

  @override
  LoadComicFunc get loadComicInfo => (id) async {
    loadCalls++;
    await gate?.future;
    return Res(
      ComicDetails.fromJson({
        'title': 'Comic $id',
        'cover': '',
        'tags': <String, dynamic>{},
        'sourceKey': key,
        'comicId': id,
        'updateTime': '2026-10-08',
        'chapters': {'c1': 'Ch 1'},
      }),
    );
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _mockPathProvider(String path) {
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (_) async => path);
  for (final method in const [
    'getApplicationSupportPath',
    'getApplicationDocumentsPath',
    'getApplicationCachePath',
    'getTemporaryPath',
    'getExternalStoragePath',
  ]) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
          'dev.flutter.pigeon.path_provider_android.PathProviderApi.$method',
          (_) async => const StandardMessageCodec().encodeMessage([path]),
        );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(AppTranslation.init);

  test('JsEngine blocks save_data and delete_data for setting/settings', () {
    final source = _TestComicSource('js-guard-fixture-${DateTime.now().microsecondsSinceEpoch}');
    ComicSourceManager().add(source);
    final engine = JsEngine();

    for (final blockedKey in const ['setting', 'settings']) {
      expect(
        () => engine.handleMessageForTesting({
          'method': 'save_data',
          'key': source.key,
          'data_key': blockedKey,
          'data': 'tampered',
        }),
        throwsA('setting is not allowed to be saved'),
      );
      expect(
        () => engine.handleMessageForTesting({
          'method': 'delete_data',
          'key': source.key,
          'data_key': blockedKey,
        }),
        throwsA('setting is not allowed to be deleted'),
      );
    }

    expect(source.data['setting'], 'keep');
    expect(source.data['settings'], {'a': 1});
    expect(source.saveCalls, 0);

    engine.handleMessageForTesting({
      'method': 'save_data',
      'key': source.key,
      'data_key': 'customKey',
      'data': 'ok',
    });
    expect(source.data['customKey'], 'ok');
    expect(source.saveCalls, 1);

    engine.handleMessageForTesting({
      'method': 'delete_data',
      'key': source.key,
      'data_key': 'customKey',
    });
    expect(source.data.containsKey('customKey'), isFalse);
    expect(source.saveCalls, 2);
  });

  test('LocalFavoritesManager addTagTo and editTags filter by type', () async {
    final dir = await Directory.systemTemp.createTemp('venera-fav-tags-');
    App.dataPath = dir.path;
    _mockPathProvider(dir.path);
    final manager = LocalFavoritesManager();
    manager.close();
    await manager.init();
    try {
      manager.createFolder('SharedIds');
      const typeA = ComicType(101);
      const typeB = ComicType(202);
      manager.addComic(
        'SharedIds',
        FavoriteItem(
          id: '12345',
          name: 'Comic A',
          coverPath: '',
          author: 'A',
          type: typeA,
          tags: ['alpha'],
        ),
      );
      manager.addComic(
        'SharedIds',
        FavoriteItem(
          id: '12345',
          name: 'Comic B',
          coverPath: '',
          author: 'B',
          type: typeB,
          tags: ['beta'],
        ),
      );

      manager.addTagTo('SharedIds', '12345', typeA, 'added');
      expect(
        manager.getComic('SharedIds', '12345', typeA).tags,
        containsAll(['added', 'alpha']),
      );
      expect(
        manager.getComic('SharedIds', '12345', typeB).tags,
        equals(['beta']),
      );

      manager.editTags('12345', 'SharedIds', ['only-b'], typeB);
      expect(
        manager.getComic('SharedIds', '12345', typeA).tags,
        containsAll(['added', 'alpha']),
      );
      expect(
        manager.getComic('SharedIds', '12345', typeB).tags,
        equals(['only-b']),
      );
    } finally {
      manager.close();
      await dir.delete(recursive: true);
    }
  });

  test('follow_updates closes stream cleanly when cancelled mid-batch', () async {
    final dir = await Directory.systemTemp.createTemp('venera-follow-cancel-');
    App.dataPath = dir.path;
    _mockPathProvider(dir.path);
    final snapshot = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(appdata.toJson())),
    );
    final manager = LocalFavoritesManager();
    manager.close();
    await manager.init();
    const folder = 'CancelDrain';
    manager.createFolder(folder);
    manager.prepareTableForFollowUpdates(folder, false);
    final source = _TestComicSource('follow-cancel-${DateTime.now().microsecondsSinceEpoch}');
    source.gate = Completer<void>();
    ComicSourceManager().add(source);
    try {
      for (var i = 0; i < 12; i++) {
        manager.addComic(
          folder,
          FavoriteItem(
            id: '$i',
            name: 'Comic $i',
            coverPath: '',
            author: '',
            type: ComicType.fromKey(source.key),
            tags: const [],
          ),
        );
      }

      var cancelled = false;
      final done = Completer<void>();
      final sub = updateFolder(
        folder,
        true,
        shouldCancel: () => cancelled,
      ).listen(
        (_) {},
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
      );

      // Wait briefly so workers enter the gated loadComicInfo call and producer
      // pushes into the bounded channel.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      cancelled = true;
      source.gate!.complete();

      await done.future.timeout(const Duration(seconds: 10));
      await sub.cancel();
    } finally {
      if (source.gate != null && !source.gate!.isCompleted) {
        source.gate!.complete();
      }
      manager.close();
      appdata.restoreMemorySnapshot(snapshot);
      await dir.delete(recursive: true);
    }
  });

  testWidgets('MyApp cold-start AuthPage does not stack duplicate on hidden', (
    tester,
  ) async {
    final previousErrorWidgetBuilder = ErrorWidget.builder;
    addTearDown(() => ErrorWidget.builder = previousErrorWidgetBuilder);
    final snapshot = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(appdata.toJson())),
    );
    final authChannel = const MethodChannel('plugins.flutter.io/local_auth');
    final authCompleter = Completer<bool>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      authChannel,
      (call) async {
        if (call.method == 'isDeviceSupported') return true;
        if (call.method == 'getAvailableBiometrics') return const <String>[];
        if (call.method == 'authenticate') return authCompleter.future;
        return false;
      },
    );
    try {
      appdata.settings['authorizationRequired'] = true;
      await tester.pumpWidget(const MyApp());
      await tester.pump();
      expect(find.byType(AuthPage), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pumpAndSettle();

      // Only the initial cold-start AuthPage should be present.
      expect(find.byType(AuthPage), findsOneWidget);

      // Unmount while hideContentOverlay may be inserted to confirm dispose cleans up.
      await tester.pumpWidget(const SizedBox());
    } finally {
      if (!authCompleter.isCompleted) authCompleter.complete(false);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        authChannel,
        null,
      );
      appdata.restoreMemorySnapshot(snapshot);
    }
  });
}
