import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/pages/comic_source_page.dart';
import 'package:venera/pages/local_comics_page.dart';
import 'package:venera/pages/settings/settings_page.dart';
import 'package:venera/utils/translations.dart';

import 'support/test_translations.dart';

void main() {
  group('isLoginWebsiteMatch', () {
    test('allows exact host, subdomains, and sibling subdomains', () {
      expect(
        isLoginWebsiteMatch('https://example.com/login', 'https://example.com'),
        isTrue,
      );
      expect(
        isLoginWebsiteMatch(
          'https://example.com/login',
          'https://auth.example.com/done',
        ),
        isTrue,
      );
      expect(
        isLoginWebsiteMatch(
          'https://login.example.com',
          'https://www.example.com/home',
        ),
        isTrue,
      );
      expect(
        isLoginWebsiteMatch(
          'http://login.example.com',
          'https://www.example.com/home',
        ),
        isTrue,
      );
    });

    test('handles multi-label public suffixes safely', () {
      expect(
        isLoginWebsiteMatch(
          'https://auth.example.co.uk/login',
          'https://www.example.co.uk',
        ),
        isTrue,
      );
      expect(
        isLoginWebsiteMatch(
          'https://example.co.uk/login',
          'https://evil.co.uk/login',
        ),
        isFalse,
      );
      expect(
        isLoginWebsiteMatch(
          'https://login.github.io/app',
          'https://evil.github.io/app',
        ),
        isFalse,
      );
      expect(
        isLoginWebsiteMatch(
          'https://login.github.io/app',
          'https://sub.login.github.io/app',
        ),
        isTrue,
      );
    });

    test('rejects unrelated hosts, downgrades, ports, IPs, and bad schemes', () {
      expect(
        isLoginWebsiteMatch('https://example.com/login', 'https://evil.com'),
        isFalse,
      );
      expect(
        isLoginWebsiteMatch(
          'https://example.com/login',
          'https://notexample.com',
        ),
        isFalse,
      );
      expect(
        isLoginWebsiteMatch('https://example.com/login', 'http://example.com'),
        isFalse,
      );
      expect(
        isLoginWebsiteMatch(
          'https://example.com/login',
          'https://example.com:8443',
        ),
        isFalse,
      );
      expect(
        isLoginWebsiteMatch('https://example.com/login', 'file:///etc/passwd'),
        isFalse,
      );
      expect(
        isLoginWebsiteMatch(
          'https://example.com/login',
          'javascript:alert(1)',
        ),
        isFalse,
      );
      expect(
        isLoginWebsiteMatch('http://127.0.0.1:8080/login', 'http://127.0.0.1:8080/ok'),
        isTrue,
      );
      expect(
        isLoginWebsiteMatch('http://127.0.0.1:8080/login', 'http://127.0.0.1:9090/ok'),
        isFalse,
      );
    });
  });

  group('deduplicatedExportFileName', () {
    test('appends incrementing suffixes for collisions and ignores case', () {
      final used = <String>{};
      expect(
        deduplicatedExportFileName(title: 'My Comic', ext: '.cbz', usedNames: used),
        'My Comic.cbz',
      );
      expect(
        deduplicatedExportFileName(title: 'My Comic', ext: '.cbz', usedNames: used),
        'My Comic (2).cbz',
      );
      expect(
        deduplicatedExportFileName(title: 'my comic', ext: '.cbz', usedNames: used),
        'my comic (3).cbz',
      );
    });

    test('deduplicates titles that collide after 100-char truncation', () {
      final used = <String>{};
      final prefix = 'a' * 100;
      final first = deduplicatedExportFileName(
        title: '${prefix}1',
        ext: '.pdf',
        usedNames: used,
      );
      final second = deduplicatedExportFileName(
        title: '${prefix}2',
        ext: '.pdf',
        usedNames: used,
      );
      expect(first, '$prefix.pdf');
      expect(second, endsWith(' (2).pdf'));
      expect(second.length, lessThanOrEqualTo(100 + '.pdf'.length));
      expect(first, isNot(equals(second)));
    });
  });

  testWidgets(
    'LocalFavoritesSettings asks confirmation before deleting unavailable items',
    (tester) async {
      await ensureTestTranslations();
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('local-fav-confirm-'),
      ))!;
      App.dataPath = root.path;
      App.cachePath = root.path;
      const pathProviderChannel = MethodChannel(
        'plugins.flutter.io/path_provider',
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathProviderChannel,
        (call) async => root.path,
      );
      final manager = LocalFavoritesManager();
      await tester.runAsync(() => manager.init());
      manager.createFolder('F');
      manager.addComic(
        'F',
        FavoriteItem(
          id: 'missing-1',
          name: 'Missing Comic',
          coverPath: '',
          author: 'Author',
          type: const ComicType(999999),
          tags: const [],
        ),
      );
      addTearDown(() async {
        manager.close();
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pathProviderChannel,
          null,
        );
        await tester.runAsync(() async {
          if (root.existsSync()) await root.delete(recursive: true);
        });
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          home: const Scaffold(body: LocalFavoritesSettings()),
        ),
      );
      await tester.pumpAndSettle();

      final target = find.text('Delete all unavailable local favorite items'.tl);
      await tester.scrollUntilVisible(
        target,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      final deleteButton = find.descendant(
        of: find.ancestor(of: target, matching: find.byType(ListTile)),
        matching: find.text('Delete'.tl),
      );
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Cancel'.tl),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(manager.getFolderComics('F'), hasLength(1));
    },
  );
}
