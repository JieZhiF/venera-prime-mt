import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/pages/category_comics_page.dart';
import 'package:venera/pages/comic_source_page.dart';
import 'package:venera/pages/follow_updates_page.dart';
import 'package:venera/pages/local_comics_page.dart';
import 'package:venera/pages/ranking_page.dart';

import 'support/test_translations.dart';

class _FakeComicSource implements ComicSource {
  _FakeComicSource({
    required this.key,
    required this.name,
    this.categoryData,
    this.categoryComicsData,
  });

  @override
  final String key;
  @override
  final String name;
  @override
  final CategoryData? categoryData;
  @override
  final CategoryComicsData? categoryComicsData;
  @override
  Map<String, Map<String, String>>? get translations => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await ensureTestTranslations();
  });

  group('follow update date parsing', () {
    test('accepts unpadded dates and rejects impossible calendar days', () {
      expect(parseFollowUpdateTime('2026-8-12'), DateTime(2026, 8, 12));
      expect(
        parseFollowUpdateTime('2026-8-12 9:05:01'),
        DateTime(2026, 8, 12, 9, 5, 1),
      );
      expect(parseFollowUpdateTime('2026-2-31'), isNull);
      expect(parseFollowUpdateTime('2026-02-31'), isNull);
      expect(parseFollowUpdateTime('2026-13-01'), isNull);
      expect(parseFollowUpdateTime('2026-04-31'), isNull);
    });
  });

  group('comic source setting validator', () {
    test('returns null for invalid regular expressions', () {
      expect(parseComicSourceSettingValidator(null), isNull);
      expect(parseComicSourceSettingValidator(r'^\d+$'), isA<RegExp>());
      expect(parseComicSourceSettingValidator('('), isNull);
    });
  });

  group('local comic size backoff', () {
    tearDown(LocalComicsPage.clearSizeCache);

    test(
      'does not immediately retry a persistently failing directory',
      () async {
        LocalComicsPage.clearSizeCache();
        final missing = await Directory.systemTemp.createTemp('size-backoff-');
        addTearDown(() async {
          if (missing.existsSync()) {
            await missing.delete(recursive: true);
          }
        });
        final comic = LocalComic(
          id: 'missing',
          title: 'Missing',
          subtitle: '',
          tags: const [],
          directory: missing.path,
          chapters: null,
          cover: '',
          comicType: ComicType.local,
          downloadedChapters: const [],
          createdAt: DateTime(2026, 1, 1),
        );
        await missing.delete(recursive: true);

        await expectLater(
          LocalComicsPage.debugReadComicSize(comic),
          throwsA(anything),
        );

        missing.createSync();
        File('${missing.path}/page.bin').writeAsBytesSync(List.filled(16, 1));

        await expectLater(
          LocalComicsPage.debugReadComicSize(comic),
          throwsA(anything),
        );

        LocalComicsPage.retryFailedSizeReads();
        expect(await LocalComicsPage.debugReadComicSize(comic), 16);
      },
    );
  });

  group('category and ranking empty options', () {
    testWidgets('CategoryComicsPage leaves loading when options are absent', (
      tester,
    ) async {
      final source = _FakeComicSource(
        key: 'cat_empty_p2',
        name: 'EmptyCat',
        categoryData: CategoryData(
          title: 'EmptyCat',
          categories: const [],
          enableRankingPage: false,
          key: 'cat_empty_key',
        ),
        categoryComicsData: CategoryComicsData(
          load: (_, __, ___, ____) async => const Res([]),
        ),
      );
      ComicSourceManager().add(source);
      addTearDown(() => ComicSourceManager().remove(source.key));

      await tester.pumpWidget(
        const MaterialApp(
          home: CategoryComicsPage(
            category: 'all',
            categoryKey: 'cat_empty_key',
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(ComicList), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('RankingPage guards empty ranking options', (tester) async {
      final source = _FakeComicSource(
        key: 'rank_empty_p2',
        name: 'EmptyRank',
        categoryData: CategoryData(
          title: 'EmptyRank',
          categories: const [],
          enableRankingPage: true,
          key: 'rank_empty_key',
        ),
        categoryComicsData: CategoryComicsData(
          load: (_, __, ___, ____) async => const Res([]),
          rankingData: RankingData(const {}, null, null),
        ),
      );
      ComicSourceManager().add(source);
      addTearDown(() => ComicSourceManager().remove(source.key));

      await tester.pumpWidget(
        const MaterialApp(home: RankingPage(categoryKey: 'rank_empty_key')),
      );
      await tester.pump();
      expect(find.text('No ranking options'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  test('top-level page guards from the P2 plan are present', () {
    expect(
      File('lib/pages/aggregated_search_page.dart')
          .readAsStringSync()
          .contains('error = "Cloudflare verification required".tl;'),
      isFalse,
    );
    expect(
      File('lib/pages/search_page.dart')
          .readAsStringSync()
          .contains('Uri.tryParse'),
      isTrue,
    );
    expect(
      File('lib/pages/main_page.dart')
          .readAsStringSync()
          .contains('_observer.routes.isNotEmpty'),
      isTrue,
    );
    expect(
      File('lib/pages/home_page.dart')
          .readAsStringSync()
          .contains("App.locale.languageCode == 'zh'"),
      isTrue,
    );
    expect(
      File('lib/pages/home_page.dart')
          .readAsStringSync()
          .contains('layout.folders.containsKey(id)'),
      isTrue,
    );
    expect(
      File('lib/pages/source_check.dart')
          .readAsStringSync()
          .contains('result.imageKey!'),
      isFalse,
    );
    expect(
      File('lib/pages/webview.dart')
          .readAsStringSync()
          .contains('_ensureWindowsWebViewEnvironment'),
      isTrue,
    );
    expect(
      File('lib/pages/webview.dart')
          .readAsStringSync()
          .contains('_restoreAndroidProxyOverride'),
      isTrue,
    );
    expect(
      File('lib/pages/comic_source_page.dart')
          .readAsStringSync()
          .contains('Navigator.pop(context);'),
      isTrue,
    );
  });
}
