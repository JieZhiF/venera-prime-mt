import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';

import 'support/source_fixture.dart';

String _sourceJs(int index) {
  return '''
class LoadDedupSource$index extends ComicSource {
  name = "Load Dedup $index"
  key = "load_dedup_$index"
  version = "1.0.0"
  minAppVersion = "1.0.0"
  url = "https://comics.example.com"
}
''';
}

ComicSource _fakeSource(String key, {String name = 'Fake'}) => sourceFixture(
  name: name,
  key: key,
  url: 'https://comics.example.com',
  version: '1.0.0',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  Future<void> writeSources(int count) async {
    final dir = Directory('${root.path}/comic_source');
    await dir.create(recursive: true);
    for (var i = 0; i < count; i++) {
      await File('${dir.path}/load_dedup_$i.js').writeAsString(_sourceJs(i));
    }
  }

  Future<void> clearLoadedSources() async {
    for (final source in ComicSource.all().toList()) {
      ComicSourceManager().remove(source.key);
    }
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('source-load-dedup-');
    App.dataPath = root.path;
    appdata.settings['comicSourceLibrariesMigrated'] = true;
    await writeSources(6);
    await clearLoadedSources();
  });

  tearDown(() async {
    await clearLoadedSources();
    await root.delete(recursive: true);
  });

  test('loading installed scripts registers each source once', () async {
    await ComicSourceManager().reload();
    expect(ComicSource.all(), hasLength(6));
    expect(ComicSource.all().map((source) => source.key).toSet(), hasLength(6));
  });

  test(
    'overlapping startup load and reload keep one entry per source key',
    () async {
      final manager = ComicSourceManager();
      manager.resetInitForTesting();
      await Future.wait([manager.init(), manager.reload()]);
      expect(ComicSource.all(), hasLength(6));
      expect(
        ComicSource.all().map((source) => source.key).toSet(),
        hasLength(6),
      );
    },
  );

  test('overlapping reloads keep one entry per source key', () async {
    final manager = ComicSourceManager();
    await Future.wait([manager.reload(), manager.reload()]);
    expect(ComicSource.all(), hasLength(6));
    expect(ComicSource.all().map((source) => source.key).toSet(), hasLength(6));
  });

  test('reload before init marks initialization complete', () async {
    final manager = ComicSourceManager();
    manager.resetInitForTesting();
    await manager.reload();
    final afterReload = ComicSource.all();
    expect(afterReload, hasLength(6));
    await manager.init();
    final afterInit = ComicSource.all();
    expect(afterInit, hasLength(6));
    for (var i = 0; i < 6; i++) {
      expect(identical(afterInit[i], afterReload[i]), isTrue);
    }
  });

  test('add with existing key replaces instead of duplicating', () {
    final manager = ComicSourceManager();
    final first = _fakeSource('dup_key', name: 'First');
    final second = _fakeSource('dup_key', name: 'Second');
    manager.add(first);
    manager.add(second);
    final matches = ComicSource.all()
        .where((source) => source.key == 'dup_key')
        .toList();
    expect(matches, hasLength(1));
    expect(identical(matches.single, second), isTrue);
  });

  test('add during reload is preserved and not wiped', () async {
    final manager = ComicSourceManager();
    final added = _fakeSource('added_during_reload', name: 'Added');
    final future = manager.reload();
    await Future<void>.delayed(Duration.zero);
    manager.add(added);
    await future;
    expect(ComicSource.find('added_during_reload'), same(added));
    expect(ComicSource.all(), hasLength(7));
  });

  test('remove during reload prevents resurrection of removed key', () async {
    final manager = ComicSourceManager();
    final future = manager.reload();
    await Future<void>.delayed(Duration.zero);
    manager.remove('load_dedup_0');
    await future;
    expect(ComicSource.find('load_dedup_0'), isNull);
    expect(ComicSource.all(), hasLength(5));
  });

  test(
    'failed load propagates error and does not block subsequent reload',
    () async {
      final manager = ComicSourceManager();
      manager.resetInitForTesting();
      final badRoot = Directory('${root.path}/bad_root');
      await badRoot.create();
      await File('${badRoot.path}/comic_source').writeAsString('not a dir');
      App.dataPath = badRoot.path;

      await expectLater(manager.init(), throwsA(isA<FileSystemException>()));

      App.dataPath = root.path;
      await manager.reload();
      expect(ComicSource.all(), hasLength(6));
    },
  );

  test(
    'listener calling ensureInit during reload notification does not deadlock',
    () async {
      final manager = ComicSourceManager();
      Completer<void>? nestedInit;
      void listener() {
        if (nestedInit == null) {
          nestedInit = Completer<void>();
          manager.ensureInit().then(
            (_) => nestedInit!.complete(),
            onError: nestedInit!.completeError,
          );
        }
      }

      manager.addListener(listener);
      try {
        await manager.reload().timeout(const Duration(seconds: 5));
        await nestedInit?.future.timeout(const Duration(seconds: 5));
      } finally {
        manager.removeListener(listener);
      }
      expect(ComicSource.all(), hasLength(6));
    },
  );
}
