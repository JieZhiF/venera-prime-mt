import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/utils/data_sync.dart';

import 'support/source_fixture.dart';

class _InMemorySecureBackend implements SecureCredentialBackend {
  final Map<String, String> values = {};
  bool failRead = false;
  bool failWrite = false;
  bool failDelete = false;

  @override
  Future<String?> read({required String key}) async {
    if (failRead) throw StateError('keyring locked');
    return values[key];
  }

  @override
  Future<void> write({required String key, required String value}) async {
    if (failWrite) throw StateError('keyring unavailable');
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    if (failDelete) throw StateError('keyring unavailable');
    values.remove(key);
  }
}

class _CountingSync extends Fake implements DataSync {
  int uploads = 0;

  @override
  Future<Res<bool>> uploadData({
    bool force = false,
    bool allowOverwriteNewer = false,
  }) async {
    uploads++;
    return const Res(true);
  }
}

ComicSource _sourceWithAccount(
  Future<Res<bool>> Function(String, String) onLogin, {
  String key = 'secure_src',
}) {
  return ComicSource(
    'Secure Source',
    key,
    AccountConfig(
      onLogin,
      null,
      null,
      () {},
      null,
      null,
      null,
      null,
    ),
    null,
    null,
    null,
    const [],
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    '/tmp/$key.js',
    '',
    '1.0.0',
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    false,
    false,
    null,
    null,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late _InMemorySecureBackend backend;
  late _CountingSync sync;
  late DataSync? previousSync;

  setUp(() async {
    previousSync = DataSync.instance;
    root = await Directory.systemTemp.createTemp('credential-security-');
    App.dataPath = root.path;
    backend = _InMemorySecureBackend();
    SecureCredentialStore.setInstanceForTesting(
      SecureCredentialStore(backend: backend),
    );
    sync = _CountingSync();
    DataSync.instance = sync;
  });

  tearDown(() async {
    DataSync.instance = previousSync;
    SecureCredentialStore.resetInstanceForTesting();
    await root.delete(recursive: true);
  });

  group('SecureCredentialStore', () {
    test('saves, loads, and deletes account credentials', () async {
      final store = SecureCredentialStore.instance;
      expect(await store.loadAccountCredentials('src1'), isNull);
      expect(
        await store.saveAccountCredentials('src1', 'alice', 's3cr3t'),
        isTrue,
      );
      expect(await store.loadAccountCredentials('src1'), ['alice', 's3cr3t']);
      expect(await store.deleteAccountCredentials('src1'), isTrue);
      expect(await store.loadAccountCredentials('src1'), isNull);
    });

    test('handles unavailable or locked keyring gracefully', () async {
      final store = SecureCredentialStore.instance;
      backend.failWrite = true;
      expect(
        await store.saveAccountCredentials('src1', 'alice', 's3cr3t'),
        isFalse,
      );
      backend.failWrite = false;
      expect(
        await store.saveAccountCredentials('src1', 'alice', 's3cr3t'),
        isTrue,
      );

      backend.failRead = true;
      expect(await store.loadAccountCredentials('src1'), isNull);
      backend.failRead = false;

      backend.failDelete = true;
      expect(await store.deleteAccountCredentials('src1'), isFalse);
      backend.failDelete = false;
      expect(await store.loadAccountCredentials('src1'), ['alice', 's3cr3t']);
    });

    test('stripCredentialsFromSourceDataJson strips account and keeps settings', () {
      final raw = jsonEncode({
        'account': ['alice', 's3cr3t'],
        'settings': {'theme': 'dark', 'pageSize': 20},
        'custom': 'keep-me',
      });
      final stripped = jsonDecode(
        SecureCredentialStore.stripCredentialsFromSourceDataJson(raw),
      ) as Map<String, dynamic>;
      expect(stripped.containsKey('account'), isFalse);
      expect(stripped['settings'], {'theme': 'dark', 'pageSize': 20});
      expect(stripped['custom'], 'keep-me');

      // Re-export through ComicSource alias produces identical result.
      expect(
        ComicSource.stripCredentialsFromSourceDataJson(raw),
        SecureCredentialStore.stripCredentialsFromSourceDataJson(raw),
      );

      // Malformed or non-object JSON is returned untouched.
      expect(
        SecureCredentialStore.stripCredentialsFromSourceDataJson('not-json'),
        'not-json',
      );
      expect(
        SecureCredentialStore.stripCredentialsFromSourceDataJson('[1,2,3]'),
        '[1,2,3]',
      );
    });
  });

  group('ComicSource credential migration and persistence', () {
    test('loadData migrates legacy plaintext account to secure store without sync', () async {
      final source = sourceFixture();
      final dataFile = File('${root.path}/comic_source/${source.key}.data');
      await dataFile.parent.create(recursive: true);
      await dataFile.writeAsString(
        jsonEncode({
          'account': ['alice', 'legacy-pwd'],
          'settings': {'lang': 'en'},
        }),
      );

      await source.loadData();

      expect(source.hasSecureCredentials, isTrue);
      expect(source.isLogged, isTrue);
      expect(source.data.containsKey('account'), isFalse);
      expect(source.data['settings'], {'lang': 'en'});
      expect(
        await SecureCredentialStore.instance.loadAccountCredentials(source.key),
        ['alice', 'legacy-pwd'],
      );
      final persisted = jsonDecode(await dataFile.readAsString()) as Map;
      expect(persisted.containsKey('account'), isFalse);
      expect(persisted['settings'], {'lang': 'en'});
      expect(sync.uploads, 0);
    });

    test('loadData keeps legacy plaintext account when keyring fails', () async {
      backend.failWrite = true;
      final source = sourceFixture();
      final dataFile = File('${root.path}/comic_source/${source.key}.data');
      await dataFile.parent.create(recursive: true);
      await dataFile.writeAsString(
        jsonEncode({
          'account': ['bob', 'keep-safe'],
          'settings': {'lang': 'ja'},
        }),
      );

      await source.loadData();

      expect(source.hasSecureCredentials, isFalse);
      expect(source.isLogged, isTrue);
      expect(source.data['account'], ['bob', 'keep-safe']);
      final persisted = jsonDecode(await dataFile.readAsString()) as Map;
      expect(persisted['account'], ['bob', 'keep-safe']);
      expect(sync.uploads, 0);
    });

    test('saveData strips credentials from disk, reLogin reads secure store, logout deletes', () async {
      String? loggedUser;
      String? loggedPwd;
      final source = _sourceWithAccount((u, p) async {
        loggedUser = u;
        loggedPwd = p;
        return const Res(true);
      });
      final dataFile = File('${root.path}/comic_source/${source.key}.data');

      source.data = {
        'account': ['carol', 'pw-123'],
        'settings': {'auto': true},
      };
      await source.saveDataWithoutSync();

      expect(source.hasSecureCredentials, isTrue);
      expect(source.isLogged, isTrue);
      expect(source.data.containsKey('account'), isFalse);
      final persisted = jsonDecode(await dataFile.readAsString()) as Map;
      expect(persisted.containsKey('account'), isFalse);
      expect(persisted['settings'], {'auto': true});
      expect(sync.uploads, 0);

      // Re-login uses secure store even after reload with no in-memory account.
      final reloaded = _sourceWithAccount((u, p) async {
        loggedUser = u;
        loggedPwd = p;
        return const Res(true);
      });
      await reloaded.loadData();
      expect(await reloaded.reLogin(), isTrue);
      expect(loggedUser, 'carol');
      expect(loggedPwd, 'pw-123');

      // Logout clears secure store entry.
      reloaded.data['account'] = null;
      await reloaded.saveData();
      expect(reloaded.hasSecureCredentials, isFalse);
      expect(
        await SecureCredentialStore.instance.loadAccountCredentials(source.key),
        isNull,
      );
    });
  });
}
