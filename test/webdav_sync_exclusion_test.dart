import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/network/cookie_jar.dart';
import 'package:venera/utils/data.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('isCookieDatabaseFileName matches cookie.db and all sidecars', () {
    expect(isCookieDatabaseFileName('cookie.db'), isTrue);
    expect(isCookieDatabaseFileName('cookie.db-wal'), isTrue);
    expect(isCookieDatabaseFileName('cookie.db-shm'), isTrue);
    expect(isCookieDatabaseFileName('cookie.db-journal'), isTrue);
    expect(isCookieDatabaseFileName('sub/COOKIE.DB-WAL'), isTrue);
    expect(isCookieDatabaseFileName('history.db'), isFalse);
    expect(isCookieDatabaseFileName('cookie_notes.json'), isFalse);
  });

  test(
    'stripCredentialsFromSourceDataJson removes account and keeps non-secret fields',
    () {
      final raw = jsonEncode({
        'account': ['alice', 'super-secret'],
        'settings': {'quality': 'high', 'pageSize': 20},
        'customFlag': true,
      });
      final stripped = jsonDecode(
        stripCredentialsFromSourceDataJson(raw),
      ) as Map<String, dynamic>;
      expect(stripped.containsKey('account'), isFalse);
      expect(stripped['settings'], {'quality': 'high', 'pageSize': 20});
      expect(stripped['customFlag'], isTrue);
    },
  );

  test(
    'sync export excludes cookie.db/sidecars and strips account from .data; manual backup retains them',
    () async {
      final root = await Directory.systemTemp.createTemp('sync-excl-export-');
      final prevVersion = appdata.settings['dataVersion'];
      Database? cookieDb;
      try {
        App.dataPath = root.path;
        App.cachePath = '${root.path}/cache';
        Directory(App.cachePath).createSync();
        for (final name in ['history.db', 'local_favorite.db']) {
          sqlite3.open('${root.path}/$name').dispose();
        }
        // Create a real WAL-mode cookie.db (generating real -wal/-shm sidecars).
        cookieDb = sqlite3.open('${root.path}/cookie.db');
        cookieDb.execute('PRAGMA journal_mode = WAL;');
        cookieDb.execute('PRAGMA wal_autocheckpoint = 0;');
        cookieDb.execute(
          'CREATE TABLE cookies (name TEXT, value TEXT, domain TEXT, path TEXT, expires INTEGER, secure INTEGER, httpOnly INTEGER);',
        );
        cookieDb.execute(
          "INSERT INTO cookies VALUES ('sid', 'secret-cookie', 'example.test', '/', 0, 1, 1);",
        );
        expect(File('${root.path}/cookie.db-wal').existsSync(), isTrue);

        final sourceDir = Directory('${root.path}/comic_source')..createSync();
        File('${sourceDir.path}/demo.data').writeAsStringSync(
          jsonEncode({
            'account': ['bob', 'hunter2'],
            'settings': {'theme': 'dark'},
            'lastTab': 2,
          }),
        );
        File('${sourceDir.path}/cookie.db-wal').writeAsBytesSync([9, 9]);

        // Sync export must exclude cookie.db + sidecars and strip account.
        final syncZip = await exportAppData(true);
        try {
          final archive = ZipDecoder().decodeBytes(await syncZip.readAsBytes());
          final names = archive.files.map((f) => f.name).toSet();
          expect(names.any(isCookieDatabaseFileName), isFalse);
          expect(names, contains('history.db'));
          expect(names, contains('local_favorite.db'));
          expect(names, contains('appdata.json'));
          expect(names, contains('comic_source/demo.data'));

          final sourceJson = jsonDecode(
            utf8.decode(archive.find('comic_source/demo.data')!.readBytes()!),
          ) as Map<String, dynamic>;
          expect(sourceJson.containsKey('account'), isFalse);
          expect(sourceJson['settings'], {'theme': 'dark'});
          expect(sourceJson['lastTab'], 2);

          final manifest = jsonDecode(
            utf8.decode(archive.find('manifest.json')!.readBytes()!),
          ) as Map<String, dynamic>;
          expect(
            (manifest['files'] as List).cast<String>().any(
              isCookieDatabaseFileName,
            ),
            isFalse,
          );
        } finally {
          await syncZip.delete();
        }

        // Manual local backup retains cookie.db and raw .data for offline restore.
        final manualZip = await exportAppData(false);
        try {
          final archive = ZipDecoder().decodeBytes(
            await manualZip.readAsBytes(),
          );
          expect(archive.find('cookie.db'), isNotNull);
          final sourceJson = jsonDecode(
            utf8.decode(archive.find('comic_source/demo.data')!.readBytes()!),
          ) as Map<String, dynamic>;
          expect(sourceJson['account'], ['bob', 'hunter2']);
        } finally {
          await manualZip.delete();
        }
      } finally {
        cookieDb?.dispose();
        appdata.settings['dataVersion'] = prevVersion;
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'sync import without cookie.db leaves local cookie.db untouched',
    () async {
      final root = await Directory.systemTemp.createTemp('sync-excl-import-');
      final cache = Directory('${root.path}/cache')..createSync();
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, (call) async => root.path);
      SingleInstanceCookieJar? cookies;
      try {
        App.dataPath = root.path;
        App.cachePath = cache.path;
        for (final name in ['history.db', 'local_favorite.db']) {
          sqlite3.open('${root.path}/$name').dispose();
        }
        cookies = SingleInstanceCookieJar('${root.path}/cookie.db');
        final uri = Uri.parse('https://example.test/login');
        cookies.saveFromResponse(uri, [Cookie('session', 'keep-me-alive')]);

        // Export a sync archive (which omits cookie.db).
        final syncZip = await exportAppData(true);
        try {
          final archive = ZipDecoder().decodeBytes(await syncZip.readAsBytes());
          expect(archive.find('cookie.db'), isNull);

          await importAppData(syncZip, sync: true);
          expect(cookies.loadForRequest(uri).single.value, 'keep-me-alive');
        } finally {
          await syncZip.delete();
        }
      } finally {
        cookies?.dispose();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProvider, null);
        await root.delete(recursive: true);
      }
    },
  );
}
