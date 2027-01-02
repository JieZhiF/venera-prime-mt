import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/pages/local_comics_page.dart';
import 'package:venera/pages/settings/settings_page.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/translations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final pngBytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgYAAAAAMAASsJTYQAAAAASUVORK5CYII=',
  );

  LocalComic makeComic(String id, String title, DateTime createdAt) =>
      LocalComic(
        id: id,
        title: title,
        subtitle: '',
        tags: const [],
        directory: 'dir_$id',
        chapters: null,
        cover: 'cover.png',
        comicType: ComicType.local,
        downloadedChapters: const [],
        createdAt: createdAt,
      );

  setUpAll(() async {
    await AppTranslation.init();
  });

  Future<void> drainPendingWrites(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump();
  }

  test('LocalSortType parsing and field/direction helpers', () {
    expect(LocalSortType.fromString('unknown'), LocalSortType.name);
    expect(LocalSortField.fromString('unknown'), LocalSortField.name);
    expect(LocalSortType.fromString('time_desc'), LocalSortType.timeDesc);
    expect(LocalSortType.fromString('time_asc'), LocalSortType.timeAsc);
    expect(LocalSortType.fromString('name'), LocalSortType.name);
    expect(LocalSortType.fromString('name_desc'), LocalSortType.nameDesc);
    expect(LocalSortType.fromString('size_desc'), LocalSortType.sizeDesc);
    expect(LocalSortType.fromString('size_asc'), LocalSortType.sizeAsc);

    expect(
      LocalSortType.fromField(LocalSortField.date, descending: true),
      LocalSortType.timeDesc,
    );
    expect(
      LocalSortType.fromField(LocalSortField.date, descending: false),
      LocalSortType.timeAsc,
    );
    expect(
      LocalSortType.fromField(LocalSortField.name, descending: false),
      LocalSortType.name,
    );
    expect(
      LocalSortType.fromField(LocalSortField.name, descending: true),
      LocalSortType.nameDesc,
    );
    expect(
      LocalSortType.fromField(LocalSortField.size, descending: true),
      LocalSortType.sizeDesc,
    );
    expect(
      LocalSortType.fromField(LocalSortField.size, descending: false),
      LocalSortType.sizeAsc,
    );
  });

  test(
    'date orders strictly by createdAt, name uses naturalCompare, and size sorts descending/ascending',
    () async {
      final temp = await Directory.systemTemp.createTemp('local-sort-unit-');
      final storage = Directory('${temp.path}/storage')..createSync();
      App.dataPath = temp.path;
      App.cachePath = '${temp.path}/cache';
      Directory(App.cachePath).createSync();
      File('${temp.path}/local_path').writeAsStringSync(storage.path);

      final local = LocalManager();
      final history = HistoryManager();
      final prevMove = appdata.settings['moveLocalComicAfterRead'];
      appdata.settings['moveLocalComicAfterRead'] = 'none';
      local.close();
      history.close();
      try {
        await local.init();
        await history.init();

        final c1 = makeComic('1', 'chapter10', DateTime(2026, 1, 1, 10, 0));
        final c2 = makeComic('2', 'Chapter2', DateTime(2026, 1, 2, 10, 0));
        final c3 = makeComic('3', 'chapter1', DateTime(2026, 1, 3, 10, 0));
        final c4 = makeComic('4', 'alpha', DateTime(2026, 1, 5, 10, 0));
        final c5 = makeComic('5', 'Beta', DateTime(2026, 1, 5, 10, 0));

        for (final comic in [c1, c2, c3, c4, c5]) {
          await local.add(comic);
        }

        // Reading comic 1 later must NOT move it ahead of newer imports.
        history.addHistory(
          History.fromModel(
            model: c1,
            ep: 1,
            page: 2,
            time: DateTime(2026, 1, 9, 12, 30),
          ),
        );

        expect(
          local.getComics(LocalSortType.timeDesc).map((c) => c.id).toList(),
          ['5', '4', '3', '2', '1'],
        );
        expect(
          local.getRecent().map((c) => c.id).toList(),
          ['5', '4', '3', '2', '1'],
        );
        expect(
          local.getComics(LocalSortType.timeAsc).map((c) => c.id).toList(),
          ['1', '2', '3', '4', '5'],
        );
        expect(
          local
              .search('chapter', sortType: LocalSortType.timeDesc)
              .map((c) => c.id)
              .toList(),
          ['3', '2', '1'],
        );

        // Name uses naturalCompare case-insensitively: alpha, Beta, chapter1, Chapter2, chapter10.
        expect(
          local.getComics(LocalSortType.name).map((c) => c.id).toList(),
          ['4', '5', '3', '2', '1'],
        );
        expect(
          local.getComics(LocalSortType.nameDesc).map((c) => c.id).toList(),
          ['1', '2', '3', '5', '4'],
        );

        // Size sorts known sizes first (large->small or reversed for small->large).
        final sizes = <(String, int), int>{
          ('1', 0): 100,
          ('2', 0): 500,
          ('3', 0): 300,
          ('4', 0): 50,
          // '5' intentionally omitted (unknown while loading)
        };
        expect(
          local
              .getComics(LocalSortType.sizeDesc, sizes: sizes)
              .map((c) => c.id)
              .toList(),
          ['2', '3', '1', '4', '5'],
        );
        expect(
          local
              .getComics(LocalSortType.sizeAsc, sizes: sizes)
              .map((c) => c.id)
              .toList(),
          ['4', '1', '3', '2', '5'],
        );

        // Legacy local_placement.position no longer affects sorting.
        local.library.reorderComics([
          ('1', 0),
          ('2', 0),
          ('3', 0),
          ('4', 0),
          ('5', 0),
        ]);
        expect(
          local.getComics(LocalSortType.timeDesc).map((c) => c.id).toList(),
          ['5', '4', '3', '2', '1'],
        );
      } finally {
        appdata.settings['moveLocalComicAfterRead'] = prevMove;
        local.close();
        history.close();
        await temp.delete(recursive: true);
      }
    },
  );

  test(
    'per-field manual order supports logical insertion, value changes, onRead, deletion compaction, and reset',
    () async {
      final temp = await Directory.systemTemp.createTemp('local-sort-order-');
      final storage = Directory('${temp.path}/storage')..createSync();
      App.dataPath = temp.path;
      App.cachePath = '${temp.path}/cache';
      Directory(App.cachePath).createSync();
      File('${temp.path}/local_path').writeAsStringSync(storage.path);

      final local = LocalManager();
      final prevMove = appdata.settings['moveLocalComicAfterRead'];
      local.close();
      try {
        await local.init();
        final a = makeComic('1', 'Alpha', DateTime(2026, 1, 1));
        final b = makeComic('2', 'Bravo', DateTime(2026, 1, 2));
        final c = makeComic('3', 'Charlie', DateTime(2026, 1, 3));
        for (final comic in [a, b, c]) {
          await local.add(comic);
        }

        // Pin '1' (oldest) at slot 1 in Date order: [3, 1*, 2].
        local.library.saveSortOrder(LocalSortField.date.value, const [
          (id: '3', comicType: 0, pinned: false),
          (id: '1', comicType: 0, pinned: true),
          (id: '2', comicType: 0, pinned: false),
        ]);
        expect(
          local.getComics(LocalSortType.timeDesc).map((x) => x.id).toList(),
          ['3', '1', '2'],
        );
        expect(
          local.getComics(LocalSortType.timeAsc).map((x) => x.id).toList(),
          ['2', '1', '3'],
        );

        // Name order is completely independent.
        expect(
          local.getComics(LocalSortType.name).map((x) => x.id).toList(),
          ['1', '2', '3'],
        );

        // New comic '4' (newest) inserts logically at index 0 for New->Old (and last for Old->New).
        final d = makeComic('4', 'Delta', DateTime(2026, 1, 4));
        await local.add(d);
        expect(
          local.getComics(LocalSortType.timeDesc).map((x) => x.id).toList(),
          ['4', '3', '1', '2'],
        );
        expect(
          local.getComics(LocalSortType.timeAsc).map((x) => x.id).toList(),
          ['2', '1', '3', '4'],
        );

        // Search projects the global sequence without creating its own scope.
        expect(
          local
              .search('e', sortType: LocalSortType.timeDesc)
              .map((x) => x.id)
              .toList(),
          // Delta, Charlie
          ['4', '3'],
        );
        expect(
          local
              .search('a', sortType: LocalSortType.timeDesc)
              .map((x) => x.id)
              .toList(),
          // Delta, Charlie, Alpha, Bravo
          ['4', '3', '1', '2'],
        );

        // Size manual order: pin '2' at slot 0; unpinned comic '1' growing re-sorts logically.
        local.library.saveSortOrder(LocalSortField.size.value, const [
          (id: '2', comicType: 0, pinned: true),
          (id: '4', comicType: 0, pinned: false),
          (id: '3', comicType: 0, pinned: false),
          (id: '1', comicType: 0, pinned: false),
        ]);
        expect(
          local
              .getComics(
                LocalSortType.sizeDesc,
                sizes: const {
                  ('1', 0): 10,
                  ('2', 0): 50,
                  ('3', 0): 100,
                  ('4', 0): 200,
                },
              )
              .map((x) => x.id)
              .toList(),
          ['2', '4', '3', '1'],
        );
        expect(
          local
              .getComics(
                LocalSortType.sizeDesc,
                sizes: const {
                  ('1', 0): 999,
                  ('2', 0): 50,
                  ('3', 0): 100,
                  ('4', 0): 200,
                },
              )
              .map((x) => x.id)
              .toList(),
          ['2', '1', '4', '3'],
        );

        // onRead with 'start' and 'end' only moves inside Date order; createdAt & getRecent stay untouched.
        appdata.settings['moveLocalComicAfterRead'] = 'start';
        local.onRead('2', ComicType.local);
        expect(local.getComics(LocalSortType.timeDesc).first.id, '2');
        expect(local.getRecent().first.id, '4');
        expect(
          local.find('2', ComicType.local)!.createdAt,
          DateTime(2026, 1, 2),
        );
        expect(
          local.getComics(LocalSortType.name).map((x) => x.id).toList(),
          ['1', '2', '3', '4'],
        );

        // New comic imported later still inserts at index 0 for New->Old.
        final e = makeComic('5', 'Echo', DateTime(2026, 1, 5));
        await local.add(e);
        expect(local.getComics(LocalSortType.timeDesc).first.id, '5');
        local.remove('5', ComicType.local);

        // onRead='end' keeps the comic at the very end even after importing a newer comic.
        appdata.settings['moveLocalComicAfterRead'] = 'end';
        local.onRead('2', ComicType.local);
        expect(local.getComics(LocalSortType.timeDesc).last.id, '2');
        final f = makeComic('6', 'Foxtrot', DateTime(2026, 1, 6));
        await local.add(f);
        expect(local.getComics(LocalSortType.timeDesc).first.id, '6');
        expect(local.getComics(LocalSortType.timeDesc).last.id, '2');
        local.remove('6', ComicType.local);

        // When Date direction is timeAsc (Old->New), 'start' moves to visual top
        // (timeAsc.first) and 'end' moves to visual bottom (timeAsc.last).
        final prevSort = appdata.implicitData['local_sort'];
        appdata.implicitData['local_sort'] = LocalSortType.timeAsc.value;
        try {
          appdata.settings['moveLocalComicAfterRead'] = 'start';
          local.onRead('4', ComicType.local);
          expect(local.getComics(LocalSortType.timeAsc).first.id, '4');

          appdata.settings['moveLocalComicAfterRead'] = 'end';
          local.onRead('1', ComicType.local);
          expect(local.getComics(LocalSortType.timeAsc).last.id, '1');
        } finally {
          if (prevSort == null) {
            appdata.implicitData.remove('local_sort');
          } else {
            appdata.implicitData['local_sort'] = prevSort;
          }
        }

        // Deleting a comic removes its order records across all fields and compacts positions.
        local.library.saveSortOrder(LocalSortField.name.value, const [
          (id: '1', comicType: 0, pinned: false),
          (id: '2', comicType: 0, pinned: true),
          (id: '3', comicType: 0, pinned: false),
          (id: '4', comicType: 0, pinned: false),
        ]);
        local.remove('2', ComicType.local);
        for (final field in LocalSortField.values) {
          final order = local.library.sortOrder(field.value);
          expect(order.containsKey(('2', 0)), isFalse);
          final positions = order.values.map((e) => e.position).toList()
            ..sort();
          expect(
            positions,
            List.generate(positions.length, (i) => i),
          );
        }

        // Reset clears all manual orders across all 3 fields.
        local.resetSortOrders();
        for (final field in LocalSortField.values) {
          expect(local.library.hasSortOrder(field.value), isFalse);
        }
      } finally {
        appdata.settings['moveLocalComicAfterRead'] = prevMove;
        local.close();
        await temp.delete(recursive: true);
      }
    },
  );

  testWidgets(
    'LocalComicsPage displays createdAt, toggles per-field sort directions, and renames menu item',
    (tester) async {
      final temp = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('local-sort-ui-'),
      ))!;
      final storage = Directory('${temp.path}/storage');
      await tester.runAsync(() async {
        storage.createSync(recursive: true);
        Directory('${temp.path}/cache').createSync(recursive: true);
        for (final dir in ['d1', 'd2']) {
          Directory('${storage.path}/$dir').createSync();
          File('${storage.path}/$dir/cover.png').writeAsBytesSync(pngBytes);
        }
        App.dataPath = temp.path;
        App.cachePath = '${temp.path}/cache';
        await File('${temp.path}/local_path').writeAsString(storage.path);
      });
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => temp.path,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        (call) async => call.method == 'isMaximized' ? false : null,
      );

      final local = LocalManager();
      final history = HistoryManager();
      final favorites = LocalFavoritesManager();
      final prevSort = appdata.implicitData['local_sort'];
      final prevDirs = appdata.implicitData['local_sort_directions'];
      final prevMigrated = appdata.implicitData['local_sort_migrated_name_v1'];
      final prevMode = appdata.settings['comicDisplayMode'];
      final prevMove = appdata.settings['moveLocalComicAfterRead'];
      appdata.implicitData.remove('local_sort');
      appdata.implicitData.remove('local_sort_directions');
      appdata.implicitData.remove('local_sort_migrated_name_v1');
      appdata.settings['comicDisplayMode'] = 'detailed';
      appdata.settings['moveLocalComicAfterRead'] = 'none';

      final unreadTime = DateTime(2026, 2, 10, 9, 5);
      final readCreatedTime = DateTime(2026, 1, 1, 8, 0);
      final readHistoryTime = DateTime(2026, 3, 15, 14, 25);

      await tester.runAsync(() async {
        local.close();
        history.close();
        favorites.close();
        await local.init();
        await history.init();
        await favorites.init();

        final readComic = LocalComic(
          id: '1',
          title: 'Read Older Download',
          subtitle: '',
          descriptionText: 'Archive note',
          tags: const [],
          directory: 'd1',
          chapters: null,
          cover: 'cover.png',
          comicType: ComicType.local,
          downloadedChapters: const [],
          createdAt: readCreatedTime,
        );
        final unreadComic = LocalComic(
          id: '2',
          title: 'Unread Newer Download',
          subtitle: '',
          tags: const [],
          directory: 'd2',
          chapters: null,
          cover: 'cover.png',
          comicType: ComicType.local,
          downloadedChapters: const [],
          createdAt: unreadTime,
        );
        await local.add(readComic);
        await local.add(unreadComic);
        history.addHistory(
          History.fromModel(
            model: readComic,
            ep: 1,
            page: 3,
            time: readHistoryTime,
          ),
        );
      });

      addTearDown(() async {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          null,
        );
        if (prevSort == null) {
          appdata.implicitData.remove('local_sort');
        } else {
          appdata.implicitData['local_sort'] = prevSort;
        }
        if (prevDirs == null) {
          appdata.implicitData.remove('local_sort_directions');
        } else {
          appdata.implicitData['local_sort_directions'] = prevDirs;
        }
        if (prevMigrated == null) {
          appdata.implicitData.remove('local_sort_migrated_name_v1');
        } else {
          appdata.implicitData['local_sort_migrated_name_v1'] = prevMigrated;
        }
        appdata.settings['comicDisplayMode'] = prevMode;
        appdata.settings['moveLocalComicAfterRead'] = prevMove;
        local.close();
        history.close();
        favorites.close();
        LocalComicsPage.clearSizeCache();
        await tester.runAsync(() => temp.delete(recursive: true));
      });

      await tester.pumpWidget(const MaterialApp(home: LocalComicsPage()));
      await tester.pumpAndSettle();
      await drainPendingWrites(tester);

      // One-time migration switches unset local_sort to name (A -> Z).
      expect(appdata.implicitData['local_sort'], LocalSortType.name.value);
      expect(appdata.implicitData['local_sort_migrated_name_v1'], isTrue);
      expect(
        appdata.implicitData['local_sort_directions']?[LocalSortField.name.value],
        LocalSortField.name.defaultDescending,
      );

      // Default Name A -> Z puts 'Read Older Download' before 'Unread Newer Download'.
      final readTopLeft = tester.getTopLeft(find.text('Read Older Download'));
      final unreadTopLeft = tester.getTopLeft(find.text('Unread Newer Download'));
      expect(
        readTopLeft.dy < unreadTopLeft.dy ||
            (readTopLeft.dy == unreadTopLeft.dy &&
                readTopLeft.dx < unreadTopLeft.dx),
        isTrue,
      );

      // Card shows createdAt, NOT history read time.
      expect(
        find.textContaining(History.formatTime(readCreatedTime)),
        findsOneWidget,
      );
      expect(
        find.textContaining(History.formatTime(readHistoryTime)),
        findsNothing,
      );
      expect(find.textContaining('Archive note'), findsOneWidget);
      expect(
        find.textContaining(History.formatTime(unreadTime)),
        findsOneWidget,
      );

      // "..." menu shows "Adjust current sort order" instead of "Custom order".
      await tester.tap(find.byType(MenuButton).first);
      await tester.pumpAndSettle();
      expect(find.text('Adjust current sort order'), findsOneWidget);
      expect(find.text('Custom order'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Sort dialog splits each row into two parts: field label (Date/Name/Size)
      // and direction chip (New → Old / A → Z / Large → Small).
      await tester.tap(find.byIcon(Icons.sort));
      await tester.pumpAndSettle();
      final dateY = tester.getTopLeft(find.text('Date')).dy;
      final nameY = tester.getTopLeft(find.text('Name')).dy;
      final sizeY = tester.getTopLeft(find.text('Size')).dy;
      expect(dateY, lessThan(nameY));
      expect(nameY, lessThan(sizeY));
      expect(find.text('New → Old'), findsOneWidget);
      expect(find.text('A → Z'), findsOneWidget);
      expect(find.text('Large → Small'), findsOneWidget);

      // Re-tapping currently selected Name row flips direction to Z -> A.
      await tester.tap(find.byKey(const ValueKey('local-sort-name')));
      await tester.pumpAndSettle();
      expect(find.text('Z → A'), findsOneWidget);

      // Tapping unselected Date row selects Date WITHOUT flipping its direction.
      await tester.tap(find.byKey(const ValueKey('local-sort-date')));
      await tester.pumpAndSettle();
      expect(find.text('New → Old'), findsOneWidget);
      // Name remembered Z -> A.
      expect(find.text('Z → A'), findsOneWidget);

      // Tapping the direction pill directly selects Date and flips to Old -> New.
      await tester.tap(find.byKey(const ValueKey('local-sort-dir-date')));
      await tester.pumpAndSettle();
      expect(find.text('Old → New'), findsOneWidget);

      // Switch back to Name (keeps Z -> A) and confirm.
      await tester.tap(find.byKey(const ValueKey('local-sort-name')));
      await tester.pumpAndSettle();
      expect(find.text('Z → A'), findsOneWidget);

      // Confirm persists both local_sort and local_sort_directions.
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      await drainPendingWrites(tester);
      expect(appdata.implicitData['local_sort'], LocalSortType.nameDesc.value);
      expect(appdata.implicitData['local_sort_directions'], {
        'date': false,
        'name': true,
        'size': true,
      });

      // Z -> A puts 'Unread Newer Download' before 'Read Older Download'.
      expect(
        tester.getTopLeft(find.text('Unread Newer Download')).dx <=
            tester.getTopLeft(find.text('Read Older Download')).dx,
        isTrue,
      );

      // Reopening after migration does NOT override a user's subsequent time_desc choice.
      appdata.implicitData['local_sort'] = LocalSortType.timeDesc.value;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(const MaterialApp(home: LocalComicsPage()));
      await tester.pumpAndSettle();
      expect(appdata.implicitData['local_sort'], LocalSortType.timeDesc.value);
      expect(
        tester.getTopLeft(find.text('Unread Newer Download')).dx <=
            tester.getTopLeft(find.text('Read Older Download')).dx,
        isTrue,
      );

      // Empty string local_sort migrates once to name with default direction.
      appdata.implicitData.remove('local_sort_migrated_name_v1');
      appdata.implicitData.remove('local_sort_directions');
      appdata.implicitData['local_sort'] = '  ';
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(const MaterialApp(home: LocalComicsPage()));
      await tester.pumpAndSettle();
      expect(appdata.implicitData['local_sort'], LocalSortType.name.value);
      expect(appdata.implicitData['local_sort_migrated_name_v1'], isTrue);
      expect(
        appdata.implicitData['local_sort_directions']?[LocalSortField.name.value],
        LocalSortField.name.defaultDescending,
      );

      // Users who explicitly saved time_desc keep time_desc on migration.
      appdata.implicitData.remove('local_sort_migrated_name_v1');
      appdata.implicitData['local_sort'] = LocalSortType.timeDesc.value;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(const MaterialApp(home: LocalComicsPage()));
      await tester.pumpAndSettle();
      expect(appdata.implicitData['local_sort'], LocalSortType.timeDesc.value);
      expect(appdata.implicitData['local_sort_migrated_name_v1'], isTrue);
      expect(
        tester.getTopLeft(find.text('Unread Newer Download')).dx <=
            tester.getTopLeft(find.text('Read Older Download')).dx,
        isTrue,
      );

      // Users who previously chose time_asc (not time_desc) keep time_asc on migration.
      appdata.implicitData.remove('local_sort_migrated_name_v1');
      appdata.implicitData['local_sort'] = LocalSortType.timeAsc.value;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(const MaterialApp(home: LocalComicsPage()));
      await tester.pumpAndSettle();
      expect(appdata.implicitData['local_sort'], LocalSortType.timeAsc.value);
      expect(appdata.implicitData['local_sort_migrated_name_v1'], isTrue);
      await tester.pumpWidget(const SizedBox());
      await drainPendingWrites(tester);
    },
  );

  testWidgets(
    'LocalFavoritesSettings exposes Local downloads folder group and confirms reset',
    (tester) async {
      final temp = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('local-sort-settings-'),
      ))!;
      final storage = Directory('${temp.path}/storage');
      await tester.runAsync(() async {
        storage.createSync(recursive: true);
        Directory('${temp.path}/cache').createSync(recursive: true);
        App.dataPath = temp.path;
        App.cachePath = '${temp.path}/cache';
        await File('${temp.path}/local_path').writeAsString(storage.path);
      });
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => temp.path,
      );

      final local = LocalManager();
      final favorites = LocalFavoritesManager();
      await tester.runAsync(() async {
        local.close();
        favorites.close();
        await local.init();
        await favorites.init();
        await local.add(makeComic('1', 'One', DateTime(2026, 1, 1)));
        local.library.saveSortOrder(LocalSortField.date.value, const [
          (id: '1', comicType: 0, pinned: true),
        ]);
      });

      addTearDown(() async {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        local.close();
        favorites.close();
        await tester.runAsync(() => temp.delete(recursive: true));
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: LocalFavoritesSettings()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Reset default sort order'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Local downloads folder'), findsOneWidget);
      expect(find.text('After reading a comic'), findsOneWidget);
      expect(find.text('Reset default sort order'), findsOneWidget);

      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(local.library.hasSortOrder(LocalSortField.date.value), isTrue);

      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Reset'),
        ),
      );
      await tester.pumpAndSettle();
      expect(local.library.hasSortOrder(LocalSortField.date.value), isFalse);
      await tester.pump(const Duration(seconds: 3));
    },
  );

  testWidgets(
    'Adjust current sort order in a folder ignores search filter and preserves global relative order',
    (tester) async {
      final temp = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('local-sort-reorder-'),
      ))!;
      final storage = Directory('${temp.path}/storage');
      await tester.runAsync(() async {
        storage.createSync(recursive: true);
        Directory('${temp.path}/cache').createSync(recursive: true);
        for (final dir in ['dir_1', 'dir_2', 'dir_3', 'dir_4']) {
          Directory('${storage.path}/$dir').createSync();
          File('${storage.path}/$dir/cover.png').writeAsBytesSync(pngBytes);
        }
        App.dataPath = temp.path;
        App.cachePath = '${temp.path}/cache';
        await File('${temp.path}/local_path').writeAsString(storage.path);
      });
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => temp.path,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        (call) async => call.method == 'isMaximized' ? false : null,
      );

      final local = LocalManager();
      final history = HistoryManager();
      final favorites = LocalFavoritesManager();
      final prevSort = appdata.implicitData['local_sort'];
      final prevDirs = appdata.implicitData['local_sort_directions'];
      final prevMigrated = appdata.implicitData['local_sort_migrated_name_v1'];
      appdata.implicitData['local_sort'] = LocalSortType.name.value;
      appdata.implicitData.remove('local_sort_directions');
      appdata.implicitData['local_sort_migrated_name_v1'] = true;

      late int folderId;
      await tester.runAsync(() async {
        local.close();
        history.close();
        favorites.close();
        await local.init();
        await history.init();
        await favorites.init();
        await local.add(makeComic('1', 'Alpha', DateTime(2026, 1, 1)));
        await local.add(makeComic('2', 'Bravo', DateTime(2026, 1, 2)));
        await local.add(makeComic('3', 'Charlie', DateTime(2026, 1, 3)));
        await local.add(makeComic('4', 'Delta', DateTime(2026, 1, 4)));
        local.library.createFolder('F1');
        folderId = local.library.folders.single.id;
        // Folder F1 holds Bravo (2) and Delta (4); global name order is [Alpha, Bravo, Charlie, Delta].
        local.library.move([('2', 0), ('4', 0)], folderId);
      });

      addTearDown(() async {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          null,
        );
        if (prevSort == null) {
          appdata.implicitData.remove('local_sort');
        } else {
          appdata.implicitData['local_sort'] = prevSort;
        }
        if (prevDirs == null) {
          appdata.implicitData.remove('local_sort_directions');
        } else {
          appdata.implicitData['local_sort_directions'] = prevDirs;
        }
        if (prevMigrated == null) {
          appdata.implicitData.remove('local_sort_migrated_name_v1');
        } else {
          appdata.implicitData['local_sort_migrated_name_v1'] = prevMigrated;
        }
        local.close();
        history.close();
        favorites.close();
        LocalComicsPage.clearSizeCache();
        await tester.runAsync(() => temp.delete(recursive: true));
      });

      await tester.pumpWidget(const MaterialApp(home: LocalComicsPage()));
      await tester.pumpAndSettle();
      await drainPendingWrites(tester);

      // Switch to folder F1.
      await tester.tap(find.text('F1'));
      await tester.pumpAndSettle();

      // Activate search to hide Delta — list shows only Bravo.
      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Bravo');
      await tester.pumpAndSettle();
      expect(find.text('Bravo'), findsWidgets);
      expect(find.text('Delta'), findsNothing);

      // Exit search mode to reach "..." menu (or reorder button while keeping folder F1 selected).
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(MenuButton).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Adjust current sort order'));
      await tester.pumpAndSettle();

      // Dialog contains folder F1's complete members (Bravo, Delta) and no Reset button.
      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.text('Bravo')), findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.text('Delta')), findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.text('Alpha')), findsNothing);
      expect(find.descendant(of: dialog, matching: find.text('Reset')), findsNothing);

      // Trigger reorder moving Delta (index 1) before Bravo (index 0).
      final list = tester.widget<ReorderableListView>(
        find.descendant(of: dialog, matching: find.byType(ReorderableListView)),
      );
      list.onReorder!(1, 0);
      await tester.pumpAndSettle();

      await tester.tap(find.descendant(of: dialog, matching: find.text('Save')));
      await tester.pumpAndSettle();

      // Global Name order becomes [Alpha, Delta*, Bravo, Charlie].
      expect(
        local.getComics(LocalSortType.name).map((c) => c.id).toList(),
        ['1', '4', '2', '3'],
      );
      // Date order remains untouched (4, 3, 2, 1).
      expect(
        local.getComics(LocalSortType.timeDesc).map((c) => c.id).toList(),
        ['4', '3', '2', '1'],
      );
      await tester.pumpWidget(const SizedBox());
      await drainPendingWrites(tester);
    },
  );
}
