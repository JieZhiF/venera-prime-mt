import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/pages/local_comics_page.dart';
import 'package:venera/utils/io.dart';
import 'reader_page_margin_test.dart' as fixture;

class _LongSource implements ComicSource {
  @override
  String get key => 'long-source-issue101';

  @override
  String get name => 'Very Long Comic Source Name For Truncation Test';

  @override
  int get intKey => key.hashCode;

  @override
  bool get enableTagsTranslate => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  testWidgets(
    'category layout moved from top bar into ... menu with expected option order',
    (tester) async {
      await fixture.openReader(tester, 'galleryLeftToRight');
      await tester.pumpWidget(const SizedBox());
      await fixture.settle(tester);

      appdata.implicitData['localCategoryColumns'] = 0;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          builder: (context, child) => WindowFrame(child!),
          home: const LocalComicsPage(),
        ),
      );
      await fixture.settle(tester);

      // No standalone grid_view icon button should remain in the AppBar.
      expect(
        find.descendant(
          of: find.byType(Appbar),
          matching: find.byIcon(Icons.grid_view),
        ),
        findsNothing,
      );

      // Top menu contains Category layout submenu between Sort folders and Favorite status.
      await tester.tap(find.byType(MenuButton).first);
      await tester.pumpAndSettle();
      final sortFoldersY = tester.getTopLeft(find.text('Sort folders')).dy;
      final categoryLayoutY = tester
          .getTopLeft(find.text('Category layout'))
          .dy;
      final favoriteStatusY = tester
          .getTopLeft(find.text('Favorite status'))
          .dy;
      expect(categoryLayoutY, greaterThan(sortFoldersY));
      expect(favoriteStatusY, greaterThan(categoryLayoutY));

      await tester.tap(find.byKey(const ValueKey('local-category-layout-menu')));
      await tester.pumpAndSettle();

      final optionYs = [
        tester.getTopLeft(find.text('Auto wrap')).dy,
        tester.getTopLeft(find.text('Horizontal scrolling')).dy,
        tester.getTopLeft(find.text('1 columns')).dy,
        tester.getTopLeft(find.text('2 columns')).dy,
        tester.getTopLeft(find.text('3 columns')).dy,
        tester.getTopLeft(find.text('4 columns')).dy,
      ];
      for (var i = 1; i < optionYs.length; i++) {
        expect(optionYs[i], greaterThan(optionYs[i - 1]));
      }

      // Selecting an option persists into implicitData['localCategoryColumns'].
      await tester.tap(find.text('2 columns'));
      await fixture.settle(tester);
      expect(appdata.implicitData['localCategoryColumns'], 2);

      // Cleanup.
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await fixture.settle(tester);
    },
  );

  testWidgets(
    'compact local ComicTile omits Spacer, caps tags at two rows, and renders meta row without overflow',
    (tester) async {
      await fixture.openReader(tester, 'galleryLeftToRight');
      await tester.pumpWidget(const SizedBox());
      await fixture.settle(tester);

      final previousMode = appdata.settings['comicDisplayMode'];
      final previousFavBadge = appdata.settings['showFavoriteStatusOnTile'];
      final previousHistoryBadge = appdata.settings['showHistoryStatusOnTile'];
      appdata.settings['comicDisplayMode'] = 'detailed';
      appdata.settings['showFavoriteStatusOnTile'] = false;
      appdata.settings['showHistoryStatusOnTile'] = false;
      addTearDown(() {
        appdata.settings['comicDisplayMode'] = previousMode;
        appdata.settings['showFavoriteStatusOnTile'] = previousFavBadge;
        appdata.settings['showHistoryStatusOnTile'] = previousHistoryBadge;
      });

      final comic = Comic(
        'Compact Local Title',
        '',
        '1',
        'Author',
        [
          'tag-one',
          'tag-two',
          'tag-three',
          'tag-four',
          'tag-five',
          'tag-six',
          'tag-seven',
          'tag-eight',
          'tag-nine',
          'tag-ten',
        ],
        '',
        'local',
        null,
        null,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 560,
              height: 152,
              child: ComicTile(
                comic: comic,
                descriptionOverride: '2026-12-31 00:17',
                descriptionBody: 'Short description',
                metaTrailing: const Text('Local · 12.3 MB'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(Spacer), findsNothing);
      expect(find.text('2026-12-31 00:17'), findsOneWidget);
      expect(find.text('Local · 12.3 MB'), findsOneWidget);
      expect(find.text('Short description'), findsOneWidget);

      // Verify the tag container stays capped at 2 rows (21 * 2 + 3 = 45px).
      final wrapRect = tester.getRect(find.byType(Wrap));
      expect(wrapRect.height, lessThanOrEqualTo(45.5));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'brief mode still renders metaTrailing when subtitle and description are empty',
    (tester) async {
      await fixture.openReader(tester, 'galleryLeftToRight');
      await tester.pumpWidget(const SizedBox());
      await fixture.settle(tester);

      final previousMode = appdata.settings['comicDisplayMode'];
      final previousFavBadge = appdata.settings['showFavoriteStatusOnTile'];
      final previousHistoryBadge = appdata.settings['showHistoryStatusOnTile'];
      appdata.settings['comicDisplayMode'] = 'brief';
      appdata.settings['showFavoriteStatusOnTile'] = false;
      appdata.settings['showHistoryStatusOnTile'] = false;
      addTearDown(() {
        appdata.settings['comicDisplayMode'] = previousMode;
        appdata.settings['showFavoriteStatusOnTile'] = previousFavBadge;
        appdata.settings['showHistoryStatusOnTile'] = previousHistoryBadge;
      });

      final comic = Comic(
        'Brief Local Title',
        '',
        '1',
        '',
        const [],
        '',
        'local',
        null,
        null,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 180,
              height: 260,
              child: ComicTile(
                comic: comic,
                descriptionOverride: '',
                metaTrailing: const Text('Local · 9.1 MB'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Local · 9.1 MB'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact local ComicTile keeps full timestamp visible on tablet tile width',
    (tester) async {
      await fixture.openReader(tester, 'galleryLeftToRight');
      await tester.pumpWidget(const SizedBox());
      await fixture.settle(tester);

      final previousMode = appdata.settings['comicDisplayMode'];
      final previousFavBadge = appdata.settings['showFavoriteStatusOnTile'];
      final previousHistoryBadge = appdata.settings['showHistoryStatusOnTile'];
      appdata.settings['comicDisplayMode'] = 'detailed';
      appdata.settings['showFavoriteStatusOnTile'] = false;
      appdata.settings['showHistoryStatusOnTile'] = false;
      addTearDown(() {
        appdata.settings['comicDisplayMode'] = previousMode;
        appdata.settings['showFavoriteStatusOnTile'] = previousFavBadge;
        appdata.settings['showHistoryStatusOnTile'] = previousHistoryBadge;
      });

      final comic = Comic(
        'Tablet Column Title',
        '',
        '1',
        'Author',
        const ['tag-one'],
        '',
        'local',
        null,
        null,
      );

      // Even when DefaultTextStyle carries extra letterSpacing (like Material 3
      // bodyMedium or custom system fonts on tablets), the left timestamp must
      // NOT be truncated when plenty of row width remains.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DefaultTextStyle(
              style: const TextStyle(fontSize: 14, letterSpacing: 1.5),
              child: SizedBox(
                width: 600,
                height: 152,
                child: ComicTile(
                  comic: comic,
                  descriptionOverride: '2026-12-29 12:34',
                  descriptionBody: 'Short description',
                  metaTrailing: const Text(
                    'Local · 865.35 MB',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    softWrap: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final dateFinder = find.text('2026-12-29 12:34');
      expect(dateFinder, findsOneWidget);
      final renderParagraph = tester.renderObject<RenderParagraph>(dateFinder);
      expect(renderParagraph.didExceedMaxLines, isFalse);

      final trailingFinder = find.text('Local · 865.35 MB');
      expect(trailingFinder, findsOneWidget);
      final trailingParagraph = tester.renderObject<RenderParagraph>(
        trailingFinder,
      );
      expect(trailingParagraph.didExceedMaxLines, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'LocalComicsPage renders compact inline meta row on phone and caps width on ultra-wide tablet card',
    (tester) async {
      await fixture.openReader(tester, 'galleryLeftToRight');
      await tester.pumpWidget(const SizedBox());
      await fixture.settle(tester);

      final previousMode = appdata.settings['comicDisplayMode'];
      final previousScale = appdata.settings['comicTileScale'];
      final previousFavBadge = appdata.settings['showFavoriteStatusOnTile'];
      final previousHistoryBadge = appdata.settings['showHistoryStatusOnTile'];
      final previousCardLayout = appdata.implicitData['localCardLayout'];
      appdata.settings['comicDisplayMode'] = 'detailed';
      appdata.settings['comicTileScale'] = 1.0;
      appdata.settings['showFavoriteStatusOnTile'] = false;
      appdata.settings['showHistoryStatusOnTile'] = false;
      appdata.implicitData['localCardLayout'] = 'auto';
      LocalComicsPage.clearSizeCache();
      addTearDown(() {
        appdata.settings['comicDisplayMode'] = previousMode;
        appdata.settings['comicTileScale'] = previousScale;
        appdata.settings['showFavoriteStatusOnTile'] = previousFavBadge;
        appdata.settings['showHistoryStatusOnTile'] = previousHistoryBadge;
        appdata.implicitData['localCardLayout'] = previousCardLayout;
        LocalComicsPage.clearSizeCache();
      });

      final local = LocalManager();
      final comic = local.getComics(LocalSortType.name).single;
      late int comicBytes;
      await tester.runAsync(() async {
        comicBytes = await readDirectorySize(comic.baseDir);
      });
      final sizeLabel = bytesToReadableString(comicBytes);
      final timeLabel = History.formatTime(comic.createdAt);

      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      Future<void> pumpAtSize(
        Size size, {
        double textScale = 1.0,
        String? waitForText,
        bool resetTree = false,
      }) async {
        tester.view.physicalSize = size;
        if (resetTree) {
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
        }
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(textScale),
              ),
              child: WindowFrame(child!),
            ),
            home: const LocalComicsPage(),
          ),
        );
        final finder = find.textContaining(waitForText ?? sizeLabel);
        for (var i = 0; i < 40 && finder.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
        await fixture.settle(tester);
      }

      // 1. Auto mode on phone portrait (390dp): compact inline meta row, no footer.
      await pumpAtSize(const Size(390, 844));
      var grid = tester.widget<SliverGridComics>(
        find.byType(SliverGridComics),
      );
      expect(grid.itemWrapper, isNull);
      expect(grid.metaTrailingBuilder, isNotNull);
      expect(grid.metaRowBuilder, isNotNull);
      expect(grid.descriptionBodyBuilder, isNotNull);

      final phoneTimeCenterY = tester.getCenter(find.text(timeLabel)).dy;
      final phoneSizeFinder = find.textContaining(sizeLabel);
      expect(phoneSizeFinder, findsOneWidget);
      final phoneMetaCenterY = tester.getCenter(phoneSizeFinder).dy;
      expect((phoneTimeCenterY - phoneMetaCenterY).abs(), lessThanOrEqualTo(2));
      final phoneSizeParagraph = tester.renderObject<RenderParagraph>(
        phoneSizeFinder,
      );
      expect(phoneSizeParagraph.didExceedMaxLines, isFalse);
      expect(phoneSizeParagraph.text.style?.fontSize, 12.0);
      expect(phoneSizeParagraph.text.style?.color?.a, 1.0);
      expect(tester.takeException(), isNull);

      // 2. Auto mode on ultra-wide single-column tablet (700dp): classic v2.8.9.
      await pumpAtSize(const Size(700, 1024));
      grid = tester.widget<SliverGridComics>(find.byType(SliverGridComics));
      expect(grid.itemWrapper, isNotNull);
      expect(grid.metaRowBuilder, isNull);
      expect(grid.metaTrailingBuilder, isNull);
      expect(tester.takeException(), isNull);

      // 3. Auto mode on dual-column width (740dp window so content >= 720dp
      // after WindowFrame insets; cardWidth ~= 370dp <= 540): stays compact.
      await pumpAtSize(const Size(740, 1024));
      grid = tester.widget<SliverGridComics>(find.byType(SliverGridComics));
      expect(grid.itemWrapper, isNull);
      expect(grid.metaRowBuilder, isNotNull);
      expect(tester.takeException(), isNull);

      // 4. Switch Card layout via ... menu to Compact on 700dp tablet:
      // persists selection and caps content/meta width at 460dp.
      await pumpAtSize(const Size(700, 1024));
      await tester.tap(find.byType(MenuButton).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-card-layout-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-card-layout-compact')));
      await fixture.settle(tester);
      expect(appdata.implicitData['localCardLayout'], 'compact');

      grid = tester.widget<SliverGridComics>(find.byType(SliverGridComics));
      expect(grid.itemWrapper, isNull);
      expect(grid.metaRowBuilder, isNotNull);
      final tabletTimeRect = tester.getRect(find.text(timeLabel));
      final tabletMetaRect = tester.getRect(find.text('Local · $sizeLabel'));
      expect(
        (tabletTimeRect.center.dy - tabletMetaRect.center.dy).abs(),
        lessThanOrEqualTo(2),
      );
      expect(tabletMetaRect.right - tabletTimeRect.left, lessThanOrEqualTo(460.5));
      expect(tester.takeException(), isNull);

      // 5. Classic mode forced on phone (390dp): uses itemWrapper footer row.
      await tester.tap(find.byType(MenuButton).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-card-layout-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-card-layout-classic')));
      await fixture.settle(tester);
      expect(appdata.implicitData['localCardLayout'], 'classic');
      await pumpAtSize(const Size(390, 844));
      grid = tester.widget<SliverGridComics>(find.byType(SliverGridComics));
      expect(grid.itemWrapper, isNotNull);
      expect(grid.metaRowBuilder, isNull);
      expect(tester.takeException(), isNull);

      // Switch back to Compact via menu for desktop & narrow/large-font checks.
      await tester.tap(find.byType(MenuButton).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-card-layout-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-card-layout-compact')));
      await fixture.settle(tester);
      expect(appdata.implicitData['localCardLayout'], 'compact');

      // 6. Desktop width (560dp): full timestamp + source · size inline.
      await pumpAtSize(const Size(560, 800));
      final desktopTimeCenterY = tester.getCenter(find.text(timeLabel)).dy;
      final desktopMetaFinder = find.text('Local · $sizeLabel');
      expect(desktopMetaFinder, findsOneWidget);
      expect(
        (desktopTimeCenterY - tester.getCenter(desktopMetaFinder).dy).abs(),
        lessThanOrEqualTo(2),
      );
      expect(tester.takeException(), isNull);

      // 7. Narrow phone + large font: size stays readable without overflow.
      await pumpAtSize(const Size(360, 800), textScale: 1.6);
      final largeFontSizeFinder = find.textContaining(sizeLabel);
      expect(largeFontSizeFinder, findsOneWidget);
      final largeFontSizeParagraph = tester.renderObject<RenderParagraph>(
        largeFontSizeFinder,
      );
      expect(largeFontSizeParagraph.didExceedMaxLines, isFalse);
      expect(tester.takeException(), isNull);

      // 8. Long source name in both detailed & brief modes: source ellipsizes
      // while size text remains completely readable with zero overflow.
      final longSource = _LongSource();
      ComicSourceManager().add(longSource);
      addTearDown(() => ComicSourceManager().remove(longSource.key));
      await tester.runAsync(() async {
        local.remove(comic.id, comic.comicType);
        await local.add(
          LocalComic(
            id: comic.id,
            title: comic.title,
            subtitle: '',
            tags: const ['tag-one'],
            directory: comic.directory,
            chapters: comic.chapters,
            cover: comic.cover,
            comicType: ComicType(longSource.intKey),
            downloadedChapters: comic.downloadedChapters,
            createdAt: comic.createdAt,
          ),
        );
      });
      await pumpAtSize(const Size(520, 800), resetTree: true);
      final detailedSourceFinder = find.text(longSource.name);
      final detailedSizeFinder = find.text(' · $sizeLabel');
      expect(detailedSourceFinder, findsOneWidget);
      expect(detailedSizeFinder, findsOneWidget);
      expect(
        tester
            .renderObject<RenderParagraph>(detailedSizeFinder)
            .didExceedMaxLines,
        isFalse,
      );
      expect(tester.takeException(), isNull);

      // Brief mode with 250dp cover width (500dp / 2 at scale 1.5): forces
      // long source to ellipsize while keeping full size text readable.
      appdata.settings['comicDisplayMode'] = 'brief';
      appdata.settings['comicTileScale'] = 1.5;
      await pumpAtSize(const Size(500, 800), resetTree: true);
      final briefSourceFinder = find.text(longSource.name);
      final briefSizeFinder = find.text(' · $sizeLabel');
      expect(briefSourceFinder, findsOneWidget);
      expect(briefSizeFinder, findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(briefSizeFinder).didExceedMaxLines,
        isFalse,
      );
      expect(tester.takeException(), isNull);
      appdata.settings['comicDisplayMode'] = 'detailed';
      appdata.settings['comicTileScale'] = 1.0;

      // 9. Unavailable + large font on narrow phone: prioritizes full size text,
      // drops source/separator cleanly, no overflow.
      final backupDir = '${comic.baseDir}_issue101_bak';
      await tester.runAsync(() async {
        Directory(comic.baseDir).renameSync(backupDir);
        local.remove(comic.id, ComicType(longSource.intKey));
        await local.add(
          LocalComic(
            id: comic.id,
            title: comic.title,
            subtitle: '',
            tags: const ['tag-one'],
            directory: comic.directory,
            chapters: comic.chapters,
            cover: comic.cover,
            comicType: ComicType(99),
            downloadedChapters: comic.downloadedChapters,
            createdAt: comic.createdAt,
          ),
        );
      });
      addTearDown(() async {
        if (Directory(backupDir).existsSync() &&
            !Directory(comic.baseDir).existsSync()) {
          Directory(backupDir).renameSync(comic.baseDir);
        }
      });
      LocalComicsPage.clearSizeCache();
      // At 1.5x in the wide 1em Ahem font, "Unavailable" (11ch * 12 * 1.5
      // = 198dp) fits on a 360dp card while forcing timestamp/source drop.
      await pumpAtSize(
        const Size(360, 800),
        textScale: 1.5,
        waitForText: 'Unavailable',
        resetTree: true,
      );
      final unavailFinder = find.textContaining('Unavailable');
      expect(unavailFinder, findsOneWidget);
      final unavailParagraph = tester.renderObject<RenderParagraph>(
        unavailFinder,
      );
      expect(unavailParagraph.didExceedMaxLines, isFalse);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        if (Directory(backupDir).existsSync() &&
            !Directory(comic.baseDir).existsSync()) {
          Directory(backupDir).renameSync(comic.baseDir);
        }
      });
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await fixture.settle(tester);
    },
  );
}
