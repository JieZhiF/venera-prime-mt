import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/pages/local_comics_page.dart';
import 'reader_page_margin_test.dart' as fixture;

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
}
