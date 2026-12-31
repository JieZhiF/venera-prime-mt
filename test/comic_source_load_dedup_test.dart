import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';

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
}
