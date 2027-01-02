import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/utils/translations.dart';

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

Future<void> _createComicDir(Directory root, String name) async {
  final dir = Directory('${root.path}/$name');
  await dir.create(recursive: true);
  await File('${dir.path}/1.png').writeAsBytes([137, 80, 78, 71]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(AppTranslation.init);

  group('LocalManager import backup detection', () {
    test('isImportBackupDirectoryName matches _old and _old(N) only with sibling base', () {
      const siblings = {'foo', 'foo_old', 'foo_old(1)', 'solo_old', 'bar'};
      expect(LocalManager.isImportBackupDirectoryName('foo_old', siblings), isTrue);
      expect(LocalManager.isImportBackupDirectoryName('foo_old(1)', siblings), isTrue);
      expect(LocalManager.isImportBackupDirectoryName('foo_old(12)', siblings), isTrue);
      expect(LocalManager.isImportBackupDirectoryName('solo_old', siblings), isFalse);
      expect(LocalManager.isImportBackupDirectoryName('_old', siblings), isFalse);
      expect(LocalManager.isImportBackupDirectoryName('foo_old(abc)', siblings), isFalse);
      expect(LocalManager.isImportBackupDirectoryName('foo_backup', siblings), isFalse);
      expect(LocalManager.isImportBackupDirectoryName('foo', siblings), isFalse);
    });

    test('isImportBackupDirectory detects marker even without sibling base', () async {
      final root = await Directory.systemTemp.createTemp('venera-backup-marker-');
      try {
        final marked = Directory('${root.path}/orphan_old');
        await marked.create(recursive: true);
        await File('${marked.path}/${LocalManager.importBackupMarkerFileName}')
            .create();

        final unmarked = Directory('${root.path}/solo_old');
        await unmarked.create(recursive: true);

        expect(
          await LocalManager.isImportBackupDirectory(marked, siblingNames: const {}),
          isTrue,
        );
        expect(
          await LocalManager.isImportBackupDirectory(unmarked, siblingNames: const {}),
          isFalse,
        );
        expect(
          await LocalManager.isImportBackupDirectory(
            unmarked,
            siblingNames: const {'solo', 'solo_old'},
          ),
          isTrue,
        );
      } finally {
        await root.delete(recursive: true);
      }
    });

    test('LocalManager.refresh skips marked and legacy backup dirs but keeps solo_old', () async {
      final dir = await Directory.systemTemp.createTemp('venera-refresh-backup-');
      App.dataPath = dir.path;
      _mockPathProvider(dir.path);
      final manager = LocalManager();
      manager.close();
      await manager.init();
      try {
        final root = Directory(manager.path);
        await _createComicDir(root, 'foo');
        await _createComicDir(root, 'foo_old');
        await _createComicDir(root, 'foo_old(1)');
        await _createComicDir(root, 'solo_old');
        await _createComicDir(root, 'marked_backup');
        await File(
          '${root.path}/marked_backup/${LocalManager.importBackupMarkerFileName}',
        ).create();

        await manager.refresh();
        final dirs = manager
            .getComics(LocalSortType.name)
            .map((comic) => comic.directory)
            .toSet();

        expect(dirs, contains('foo'));
        expect(dirs, contains('solo_old'));
        expect(dirs, isNot(contains('foo_old')));
        expect(dirs, isNot(contains('foo_old(1)')));
        expect(dirs, isNot(contains('marked_backup')));
      } finally {
        manager.close();
        await dir.delete(recursive: true);
      }
    });

    test('LocalManager.refresh keeps already-registered unmarked *_old comic', () async {
      final dir = await Directory.systemTemp.createTemp('venera-known-old-');
      App.dataPath = dir.path;
      _mockPathProvider(dir.path);
      final manager = LocalManager();
      manager.close();
      await manager.init();
      try {
        final root = Directory(manager.path);
        await _createComicDir(root, 'foo');
        await _createComicDir(root, 'foo_old');

        // Register foo_old as a real comic before refresh scans sibling foo.
        await manager.add(
          LocalComic(
            id: 'known-old',
            title: 'Known Old Comic',
            subtitle: '',
            tags: const [],
            directory: 'foo_old',
            chapters: null,
            cover: '1.png',
            comicType: ComicType.local,
            downloadedChapters: const [],
            createdAt: DateTime(2026, 1, 1),
          ),
        );
        // Write updated metadata so the test proves refresh actually rescanned
        // foo_old rather than merely leaving the stale DB row untouched.
        await File('${root.path}/foo_old/metadata.json').writeAsString(
          '{"title":"Updated Old Comic"}',
        );

        await manager.refresh();
        final dirs = manager
            .getComics(LocalSortType.name)
            .map((comic) => comic.directory)
            .toSet();
        expect(dirs, containsAll(['foo', 'foo_old']));
        expect(
          manager.find('known-old', ComicType.local)?.title,
          'Updated Old Comic',
        );
      } finally {
        manager.close();
        await dir.delete(recursive: true);
      }
    });
  });
}
