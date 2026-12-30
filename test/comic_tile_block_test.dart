import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/read_later.dart';

import 'support/test_translations.dart';

Comic _sampleComic({String id = 'c1', String title = 'SampleAlpha Comic'}) =>
    Comic(
      title,
      '',
      id,
      'ArtistBeta',
      const ['tag-gamma'],
      'desc',
      'local',
      null,
      null,
    );

void main() {
  late Directory root;
  late dynamic prevBlockedWords;
  late dynamic prevShowFav;
  late dynamic prevShowHistory;
  late dynamic prevDisplayMode;
  late dynamic prevWebdav;

  setUp(() async {
    await ensureTestTranslations();
    root = await Directory.systemTemp.createTemp('comic-tile-block-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        );
    prevBlockedWords = appdata.settings['blockedWords'];
    prevShowFav = appdata.settings['showFavoriteStatusOnTile'];
    prevShowHistory = appdata.settings['showHistoryStatusOnTile'];
    prevDisplayMode = appdata.settings['comicDisplayMode'];
    prevWebdav = appdata.settings['webdav'];
    appdata.settings['blockedWords'] = <String>[];
    appdata.settings['showFavoriteStatusOnTile'] = false;
    appdata.settings['showHistoryStatusOnTile'] = false;
    appdata.settings['comicDisplayMode'] = 'detailed';
    appdata.settings['webdav'] = [];
    LocalManager().close();
    ReadLaterManager().close();
    await LocalManager().init();
    await ReadLaterManager().init();
  });

  tearDown(() async {
    LocalManager().close();
    ReadLaterManager().close();
    appdata.settings['blockedWords'] = prevBlockedWords;
    appdata.settings['showFavoriteStatusOnTile'] = prevShowFav;
    appdata.settings['showHistoryStatusOnTile'] = prevShowHistory;
    appdata.settings['comicDisplayMode'] = prevDisplayMode;
    appdata.settings['webdav'] = prevWebdav;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    if (root.existsSync()) {
      await root.delete(recursive: true);
    }
  });

  testWidgets(
    'SimpleComicTile block menu does not crash without SliverGridComics ancestor and shows toast',
    (tester) async {
      final comic = _sampleComic();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          builder: (context, child) => OverlayWidget(child!),
          home: Scaffold(
            body: Center(
              child: SimpleComicTile(comic: comic, withTitle: true),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.longPress(find.byType(SimpleComicTile));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Block'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(OptionChip, 'tag-gamma'));
      await tester.pump();

      await tester.tap(find.widgetWithText(Button, 'Block'));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(appdata.settings['blockedWords'], contains('tag-gamma'));
      expect(find.text('Blocked'), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'ComicTile inside SliverGridComics blocks word, refreshes grid, and shows toast',
    (tester) async {
      final comic = _sampleComic(id: 'c2', title: 'BlockedTarget Title');
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          builder: (context, child) => OverlayWidget(child!),
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                SliverGridComics(comics: [comic]),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(ComicTile), findsOneWidget);

      await tester.longPress(find.byType(ComicTile));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Block'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(OptionChip, 'tag-gamma'));
      await tester.pump();

      await tester.tap(find.widgetWithText(Button, 'Block'));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(appdata.settings['blockedWords'], contains('tag-gamma'));
      expect(find.text('Blocked'), findsOneWidget);
      expect(find.byType(ComicTile), findsNothing);

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpWidget(const SizedBox());
    },
  );
}
