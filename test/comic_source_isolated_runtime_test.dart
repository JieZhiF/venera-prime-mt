import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/js_engine.dart';

String _sourceJs({
  required String className,
  required String key,
  required String name,
  String url = 'https://comics.example.com',
  String extra = '',
}) {
  return '''
class $className extends ComicSource {
  name = "$name"
  key = "$key"
  version = "1.0.0"
  minAppVersion = "1.0.0"
  url = "$url"
  $extra
}
''';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('source-isolated-runtime-');
    App.dataPath = root.path;
    await Directory('${root.path}/comic_source').create(recursive: true);
  });

  tearDown(() async {
    for (final source in ComicSource.all().toList()) {
      ComicSourceManager().remove(source.key);
    }
    await root.delete(recursive: true);
  });

  test('collectAllowedCookieDomains merges homepage, login, and extras', () {
    expect(
      JsIpcScope.collectAllowedCookieDomains(
        sourceUrl: 'https://Comics.Example.com/index',
        loginUrl: 'https://login.example.net/auth',
        extraDomains: const ['cdn.example.org', '  ', 12],
      ),
      containsAll([
        'comics.example.com',
        'login.example.net',
        'cdn.example.org',
      ]),
    );
  });

  test('observeCookieDomains logs and still allows undeclared hosts', () {
    final scope = JsIpcScope.forComicSource(
      sourceKey: 'observe-src',
      sourceUrl: 'https://comics.example.com',
    );
    expect(scope.observeCookieDomains, isTrue);
    expect(
      scope.validateCookieUri('https://cdn.other.test/asset').host,
      'cdn.other.test',
    );
  });

  test('forComicSource can still hard-deny when observation is off', () {
    final scope = JsIpcScope.forComicSource(
      sourceKey: 'deny-src',
      sourceUrl: 'https://comics.example.com',
      observeCookieDomains: false,
    );
    expect(
      () => scope.validateCookieUri('https://cdn.other.test/asset'),
      throwsA(
        isA<JsIpcPolicyException>().having(
          (e) => e.code,
          'code',
          'cookie_domain_denied',
        ),
      ),
    );
  });

  test('parser allows constructor loadData on the probe runtime', () async {
    final parser = ComicSourceParser();
    final source = await parser.parse(
      _sourceJs(
        className: 'CtorLoadSource',
        key: 'ctor_load',
        name: 'Ctor Load',
        extra: '''
  constructor() {
    super();
    this.loadData("token");
  }
''',
      ),
      '${root.path}/comic_source/ctor_load.js',
    );
    expect(source.key, 'ctor_load');
    ComicSourceManager().remove(source.key);
  });

  test('parser loads each source onto a dedicated bound runtime', () async {
    final parserA = ComicSourceParser();
    final parserB = ComicSourceParser();
    final sourceA = await parserA.parse(
      _sourceJs(
        className: 'IsolatedSourceA',
        key: 'isolated_a',
        name: 'Isolated A',
        extra: '''
  allowedCookieDomains = ["cdn.example.com"]
  comic = {
    loadInfo: async (id) => ({ title: id, comicId: id, cover: "", tags: {} }),
    loadEp: async (id, ep) => ({ images: [] }),
    onImageLoad: (imageKey, comicId, ep) => ({
      url: imageKey,
      onResponse: (data) => data
    }),
    onThumbnailLoad: (imageKey) => ({
      url: imageKey,
      onResponse: (data) => data
    })
  }
''',
      ),
      '${root.path}/comic_source/isolated_a.js',
    );
    final sourceB = await parserB.parse('''
 class IsolatedSourceB extends ComicSource {
  name = "Isolated B"
  key = "isolated_b"
  version = "1.0.0"
  minAppVersion = "1.0.0"
  url = "https://other.example.com"
}
''', '${root.path}/comic_source/isolated_b.js');
    ComicSourceManager().add(sourceA);
    ComicSourceManager().add(sourceB);
    sourceA.data['token'] = 'token-a';
    sourceB.data['token'] = 'token-b';

    final engineA = comicSourceJsEngine(sourceA);
    final engineB = comicSourceJsEngine(sourceB);
    expect(engineA, isNotNull);
    expect(engineB, isNotNull);
    expect(identical(engineA, engineB), isFalse);
    expect(identical(engineA, JsEngine()), isFalse);
    expect(engineA!.boundScope?.sourceKey, 'isolated_a');
    expect(engineB!.boundScope?.sourceKey, 'isolated_b');
    expect(
      engineA.boundScope?.allowedCookieDomains,
      containsAll(['comics.example.com', 'cdn.example.com']),
    );
    expect(engineA.runCode('boundSourceKey'), 'isolated_a');
    expect(engineB.runCode('boundSourceKey'), 'isolated_b');

    expect(
      engineA.runCode('ComicSource.sources.isolated_a.loadData("token")'),
      'token-a',
    );
    expect(
      () => engineA.handleMessageForTesting({
        'method': 'load_data',
        'key': 'isolated_b',
        'data_key': 'token',
      }),
      throwsA(
        isA<JsIpcPolicyException>().having(
          (e) => e.code,
          'code',
          'cross_source_access',
        ),
      ),
    );
    expect(sourceB.data['token'], 'token-b');

    final info = await sourceA.loadComicInfo!('comic-1');
    expect(info.error, isFalse);
    expect(info.data.title, 'comic-1');

    final imageConfig = await sourceA.getImageLoadingConfig!(
      'https://comics.example.com/1.jpg',
      'comic-1',
      '1',
    );
    final imageCallback = imageConfig['onResponse'];
    expect(imageCallback, isA<JSInvokable>());
    final imageBytes = (imageCallback as JSInvokable)([
      Uint8List.fromList([1, 2, 3]),
    ]);
    expect(List<int>.from(imageBytes as List), [1, 2, 3]);
    imageCallback.free();

    final thumbConfig = sourceA.getThumbnailLoadingConfig!(
      'https://comics.example.com/cover.jpg',
    );
    final thumbCallback = thumbConfig['onResponse'];
    expect(thumbCallback, isA<JSInvokable>());
    final thumbBytes = (thumbCallback as JSInvokable)([
      Uint8List.fromList([4, 5]),
    ]);
    expect(List<int>.from(thumbBytes as List), [4, 5]);
    thumbCallback.free();

    expect(
      () => engineA.handleMessageForTesting({'method': 'getClipboard'}),
      throwsA(
        isA<JsIpcPolicyException>().having(
          (e) => e.code,
          'code',
          'clipboard_denied',
        ),
      ),
    );
  });

  test(
    'removing a parsed source closes its runtime without throwing',
    () async {
      final parser = ComicSourceParser();
      final source = await parser.parse(
        _sourceJs(
          className: 'DisposableSource',
          key: 'disposable_src',
          name: 'Disposable',
          extra: '''
  settings = {
    demo: {
      title: "Demo",
      type: "callback",
      buttonText: "Run",
      callback: () => {}
    }
  }
  comic = {
    loadInfo: async (id) => ({ title: id, comicId: id }),
    loadEp: async (id, ep) => ({ images: [] })
  }
''',
        ),
        '${root.path}/comic_source/disposable_src.js',
      );
      ComicSourceManager().add(source);
      expect(comicSourceJsEngine(source)?.isRunning, isTrue);
      ComicSourceManager().remove(source.key);
      expect(comicSourceJsEngine(source), isNull);
      expect(ComicSource.find(source.key), isNull);
    },
  );

  test('replace and remove dispose previous source runtimes', () async {
    final firstFile = File('${root.path}/comic_source/reload_src.js');
    await firstFile.writeAsString(
      _sourceJs(
        className: 'ReloadSource',
        key: 'reload_src',
        name: 'Reload Source',
      ),
    );
    final first = await ComicSourceParser().parse(
      await firstFile.readAsString(),
      firstFile.path,
    );
    ComicSourceManager().add(first);
    final firstEngine = comicSourceJsEngine(first);
    expect(firstEngine, isNotNull);
    expect(identical(firstEngine, JsEngine()), isFalse);
    expect(firstEngine!.isRunning, isTrue);

    final replacement = await ComicSourceParser().parse(
      _sourceJs(
        className: 'ReloadSourceV2',
        key: 'reload_src',
        name: 'Reload Source V2',
      ),
      firstFile.path,
      allowExistingKey: true,
    );
    ComicSourceManager().replace(replacement);
    expect(firstEngine.isRunning, isFalse);
    expect(comicSourceJsEngine(first), isNull);
    final replacementEngine = comicSourceJsEngine(replacement);
    expect(replacementEngine?.isRunning, isTrue);
    expect(identical(replacementEngine, firstEngine), isFalse);

    ComicSourceManager().remove(replacement.key);
    expect(replacementEngine!.isRunning, isFalse);
    expect(comicSourceJsEngine(replacement), isNull);
    expect(ComicSource.find('reload_src'), isNull);
  });

  test('parser accepts a class line with leading spaces', () async {
    final source = await ComicSourceParser().parse('''
 class LeadingSpaceSource extends ComicSource {
  name = "Leading Space"
  key = "leading_space_src"
  version = "1.0.0"
  minAppVersion = "1.0.0"
  url = "https://comics.example.com"
}
''', '${root.path}/comic_source/leading_space_src.js');
    expect(source.key, 'leading_space_src');
    expect(source.name, 'Leading Space');
  });

  test(
    'parser skips empty category lists and interpolates namespace tags',
    () async {
      final source = await ComicSourceParser().parse(
        _sourceJs(
          className: 'CategoryParserSource',
          key: 'category_parser_src',
          name: 'Category Parser',
          extra: '''
  category = {
    title: "Categories",
    parts: [
      {
        name: "Empty",
        type: "fixed",
        categories: []
      },
      {
        name: "Artist",
        type: "fixed",
        itemType: "search_with_namespace",
        categories: ["alice", "bob"]
      }
    ]
  }
''',
        ),
        '${root.path}/comic_source/category_parser_src.js',
      );
      expect(source.categoryData, isNotNull);
      expect(source.categoryData!.categories, hasLength(1));
      final part = source.categoryData!.categories.single;
      expect(part.title, 'Artist');
      expect(
        part.categories.map((item) => item.target.attributes?['keyword']),
        ['Artist:alice', 'Artist:bob'],
      );
    },
  );

  test('parse probe allows constructor data access before the bound runtime starts', () {
    expect(JsIpcScope.parseProbe.allowCallerSuppliedSourceKey, isTrue);
    expect(JsIpcScope.parseProbe.sourceKey, isNull);
    final engine = JsEngine();
    expect(
      engine.handleMessageForTesting({
        'method': 'load_data',
        'key': 'any_source',
        'data_key': 'token',
      }, scope: JsIpcScope.parseProbe),
      isNull,
    );
  });
}
