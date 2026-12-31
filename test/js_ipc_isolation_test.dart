import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/js_engine.dart';
import 'package:venera/foundation/js_pool.dart';

class _FixtureComicSource implements ComicSource {
  _FixtureComicSource(this.key, {Map<String, dynamic>? initialData})
    : data = initialData ?? <String, dynamic>{};

  @override
  final String key;

  @override
  String get name => 'Fixture $key';

  @override
  final Map<String, dynamic> data;

  @override
  Map<String, Map<String, dynamic>>? settings = {
    'theme': {'default': 'dark'},
  };

  @override
  bool get isLogged => data['account'] != null;

  int saveCalls = 0;

  @override
  Future<void> saveData({bool sync = true}) async {
    saveCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('JsIpcScope policy helpers', () {
    test('normalizeDomain and hostMatchesDomain handle edge cases', () {
      expect(JsIpcScope.normalizeDomain('.Example.COM.'), 'example.com');
      expect(
        JsIpcScope.normalizeDomain('https://sub.example.com/path'),
        'sub.example.com',
      );
      expect(JsIpcScope.normalizeDomain(''), isNull);
      expect(JsIpcScope.normalizeDomain('bad host.com'), isNull);
      expect(JsIpcScope.normalizeDomain('evil.com/path'), isNull);
      expect(JsIpcScope.normalizeDomain('user@example.com'), isNull);

      expect(
        JsIpcScope.hostMatchesDomain('example.com', 'example.com'),
        isTrue,
      );
      expect(
        JsIpcScope.hostMatchesDomain('api.example.com', '.example.com'),
        isTrue,
      );
      expect(
        JsIpcScope.hostMatchesDomain('evil-example.com', 'example.com'),
        isFalse,
      );
      expect(
        JsIpcScope.hostMatchesDomain('example.com', 'api.example.com'),
        isFalse,
      );
      expect(JsIpcScope.hostMatchesDomain('1.2.3.4', '1.2.3.4'), isTrue);
      expect(JsIpcScope.hostMatchesDomain('1.2.3.4', '2.3.4'), isFalse);
    });

    test('forSource rejects empty key and defaults to deny-all cookies and clipboard', () {
      expect(() => JsIpcScope.forSource(''), throwsArgumentError);
      final scope = JsIpcScope.forSource('srcA');
      expect(scope.sourceKey, 'srcA');
      expect(scope.allowedCookieDomains, isEmpty);
      expect(scope.allowClipboardRead, isFalse);
      expect(scope.allowClipboardWrite, isFalse);
      expect(scope.allowCallerSuppliedSourceKey, isFalse);
    });

    test('fromSourceUrl extracts only http/https host plus extra domains', () {
      final scope = JsIpcScope.fromSourceUrl(
        'srcA',
        'https://Comics.Example.com/index',
        extraCookieDomains: const ['cdn.example.net'],
      );
      expect(
        scope.allowedCookieDomains,
        containsAll(['comics.example.com', 'cdn.example.net']),
      );

      final invalid = JsIpcScope.fromSourceUrl('srcB', 'javascript:alert(1)');
      expect(invalid.allowedCookieDomains, isEmpty);
    });
  });

  group('Source data IPC isolation', () {
    late _FixtureComicSource sourceA;
    late _FixtureComicSource sourceB;

    setUp(() {
      final suffix = DateTime.now().microsecondsSinceEpoch;
      sourceA = _FixtureComicSource(
        'ipc-a-$suffix',
        initialData: {
          'token': 'token-a',
          'setting': 'keep-a',
          'settings': {'theme': 'light'},
        },
      );
      sourceB = _FixtureComicSource(
        'ipc-b-$suffix',
        initialData: {
          'token': 'token-b',
          'setting': 'keep-b',
          'settings': {'theme': 'system'},
        },
      );
      ComicSourceManager().add(sourceA);
      ComicSourceManager().add(sourceB);
    });

    test('source-bound scope allows own key or omitted key and denies cross-source key', () {
      final scopeA = JsIpcScope.forSource(sourceA.key);
      final engine = JsEngine();

      expect(
        engine.handleMessageForTesting({
          'method': 'load_data',
          'key': sourceA.key,
          'data_key': 'token',
        }, scope: scopeA),
        'token-a',
      );
      // Omitted JS key still resolves to the Dart-bound sourceKey.
      expect(
        engine.handleMessageForTesting({
          'method': 'load_data',
          'data_key': 'token',
        }, scope: scopeA),
        'token-a',
      );
      expect(
        engine.handleMessageForTesting({
          'method': 'load_setting',
          'setting_key': 'theme',
        }, scope: scopeA),
        'light',
      );
      expect(
        engine.handleMessageForTesting({'method': 'isLogged'}, scope: scopeA),
        isFalse,
      );

      for (final msg in [
        {'method': 'load_data', 'key': sourceB.key, 'data_key': 'token'},
        {
          'method': 'save_data',
          'key': sourceB.key,
          'data_key': 'token',
          'data': 'pwned',
        },
        {'method': 'delete_data', 'key': sourceB.key, 'data_key': 'token'},
        {'method': 'load_setting', 'key': sourceB.key, 'setting_key': 'theme'},
        {'method': 'isLogged', 'key': sourceB.key},
      ]) {
        expect(
          () => engine.handleMessageForTesting(msg, scope: scopeA),
          throwsA(
            isA<JsIpcPolicyException>().having(
              (e) => e.code,
              'code',
              'cross_source_access',
            ),
          ),
        );
      }

      expect(sourceB.data['token'], 'token-b');
      expect(sourceB.saveCalls, 0);
    });

    test('setting and settings remain write-protected under source scope', () {
      final scopeA = JsIpcScope.forSource(sourceA.key);
      final engine = JsEngine();

      for (final blocked in const ['setting', 'settings']) {
        expect(
          () => engine.handleMessageForTesting({
            'method': 'save_data',
            'data_key': blocked,
            'data': 'tampered',
          }, scope: scopeA),
          throwsA('setting is not allowed to be saved'),
        );
        expect(
          () => engine.handleMessageForTesting({
            'method': 'delete_data',
            'data_key': blocked,
          }, scope: scopeA),
          throwsA('setting is not allowed to be deleted'),
        );
      }
      expect(sourceA.data['setting'], 'keep-a');
      expect(sourceA.data['settings'], {'theme': 'light'});
      expect(sourceA.saveCalls, 0);
    });

    test('computeSandbox denies all source data, cookies, and clipboard', () {
      const sandbox = JsIpcScope.computeSandbox();
      final engine = JsEngine();

      expect(
        () => engine.handleMessageForTesting({
          'method': 'load_data',
          'key': sourceA.key,
          'data_key': 'token',
        }, scope: sandbox),
        throwsA(
          isA<JsIpcPolicyException>().having(
            (e) => e.code,
            'code',
            'unbound_source_scope',
          ),
        ),
      );
      expect(
        () => engine.handleMessageForTesting({
          'method': 'cookie',
          'function': 'get',
          'url': 'https://example.com',
        }, scope: sandbox),
        throwsA(
          isA<JsIpcPolicyException>().having(
            (e) => e.code,
            'code',
            'cookie_domain_denied',
          ),
        ),
      );
      expect(
        () => engine.handleMessageForTesting({
          'method': 'getClipboard',
        }, scope: sandbox),
        throwsA(
          isA<JsIpcPolicyException>().having(
            (e) => e.code,
            'code',
            'clipboard_denied',
          ),
        ),
      );
    });

    test('parseProbe allows constructor data access with a caller key', () {
      final engine = JsEngine();
      expect(
        engine.handleMessageForTesting({
          'method': 'load_data',
          'key': sourceA.key,
          'data_key': 'token',
        }, scope: JsIpcScope.parseProbe),
        'token-a',
      );
    });

    test('bindSourceScope tightens a parse probe onto one source key', () {
      final isolated = JsEngine.createIsolated(JsIpcScope.parseProbe);
      try {
        isolated.bindSourceScope(JsIpcScope.forSource(sourceA.key));
        expect(isolated.boundScope?.sourceKey, sourceA.key);
        expect(
          isolated.handleMessageForTesting({
            'method': 'load_data',
            'key': sourceA.key,
            'data_key': 'token',
          }),
          'token-a',
        );
        expect(
          () => isolated.handleMessageForTesting({
            'method': 'load_data',
            'key': sourceB.key,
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
        expect(
          () => isolated.bindSourceScope(JsIpcScope.forSource(sourceB.key)),
          throwsStateError,
        );
      } finally {
        isolated.dispose();
      }
    });

    test('isolated engine enforces immutable boundScope and does not clear singleton on dispose', () {
      final shared = JsEngine();
      final isolated = JsEngine.createIsolated(
        JsIpcScope.forSource(sourceA.key),
      );
      try {
        expect(isolated.boundScope?.sourceKey, sourceA.key);
        expect(
          () => JsEngine.runWithScope(
            JsIpcScope.forSource(sourceB.key),
            () => isolated.handleMessageForTesting({
              'method': 'load_data',
              'key': sourceB.key,
              'data_key': 'token',
            }, scope: JsIpcScope.forSource(sourceB.key)),
          ),
          throwsA(
            isA<JsIpcPolicyException>().having(
              (e) => e.code,
              'code',
              'cross_source_access',
            ),
          ),
        );
      } finally {
        isolated.dispose();
      }
      expect(identical(JsEngine(), shared), isTrue);
    });

    test('runWithScope applies bound scope on shared engine', () async {
      final scopeA = JsIpcScope.forSource(sourceA.key);
      final engine = JsEngine();
      await JsEngine.runWithScope(scopeA, () async {
        await Future<void>.delayed(Duration.zero);
        expect(
          engine.handleMessageForTesting({
            'method': 'load_data',
            'data_key': 'token',
          }),
          'token-a',
        );
        expect(
          () => engine.handleMessageForTesting({
            'method': 'load_data',
            'key': sourceB.key,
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
      });
    });

    test('invalid data_key throws invalid_data_key policy exception', () {
      final scopeA = JsIpcScope.forSource(sourceA.key);
      final engine = JsEngine();
      expect(
        () => engine.handleMessageForTesting({
          'method': 'load_data',
          'data_key': 123,
        }, scope: scopeA),
        throwsA(
          isA<JsIpcPolicyException>().having(
            (e) => e.code,
            'code',
            'invalid_data_key',
          ),
        ),
      );
    });
  });

  group('Cookie IPC domain isolation', () {
    test('denies cross-domain get/set/delete and foreign cookie domains', () {
      final scope = JsIpcScope.forSource(
        'cookie-src',
        allowedCookieDomains: const ['api.example.com'],
      );
      final engine = JsEngine();

      // Cross-origin URL denied.
      for (final fn in const ['get', 'delete']) {
        expect(
          () => engine.handleCookieCallback({
            'function': fn,
            'url': 'https://other.org/path',
          }, scope: scope),
          throwsA(
            isA<JsIpcPolicyException>().having(
              (e) => e.code,
              'code',
              'cookie_domain_denied',
            ),
          ),
        );
      }

      // Valid URL with valid first cookie and forbidden second cookie domain
      // fails atomically before touching CookieJar.
      expect(
        () => engine.handleCookieCallback({
          'function': 'set',
          'url': 'https://api.example.com/login',
          'cookies': [
            {'name': 'ok', 'value': '1', 'domain': 'api.example.com'},
            {'name': 'evil', 'value': '2', 'domain': '.example.com'},
          ],
        }, scope: scope),
        throwsA(
          isA<JsIpcPolicyException>().having(
            (e) => e.code,
            'code',
            'cookie_domain_denied',
          ),
        ),
      );

      // Non-http(s) schemes denied.
      expect(
        () => engine.handleCookieCallback({
          'function': 'get',
          'url': 'file:///etc/passwd',
        }, scope: scope),
        throwsA(
          isA<JsIpcPolicyException>().having(
            (e) => e.code,
            'code',
            'invalid_cookie_url',
          ),
        ),
      );

      // Allowed domain/subdomain passes policy validation (reaches cookie jar check).
      expect(
        () => engine.handleCookieCallback({
          'function': 'get',
          'url': 'https://sub.api.example.com/v1',
        }, scope: scope),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('Clipboard capability gate', () {
    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') {
              return <String, dynamic>{'text': 'secret-clipboard'};
            }
            if (call.method == 'Clipboard.setData') {
              return null;
            }
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    test(
      'denies clipboard read/write by default on shared and scoped engines',
      () {
        final engine = JsEngine();
        for (final msg in const [
          {'method': 'getClipboard'},
          {'method': 'setClipboard', 'text': 'hi'},
        ]) {
          expect(
            () => engine.handleMessageForTesting(msg),
            throwsA(
              isA<JsIpcPolicyException>().having(
                (e) => e.code,
                'code',
                'clipboard_denied',
              ),
            ),
          );
          expect(
            () => engine.handleMessageForTesting(
              msg,
              scope: JsIpcScope.forSource('srcA'),
            ),
            throwsA(
              isA<JsIpcPolicyException>().having(
                (e) => e.code,
                'code',
                'clipboard_denied',
              ),
            ),
          );
        }
      },
    );

    test('allows clipboard only when explicitly granted statically or by dynamic gesture check', () async {
      final engine = JsEngine();

      final readOnly = JsIpcScope.forSource('srcA', allowClipboardRead: true);
      expect(
        await (engine.handleMessageForTesting({
          'method': 'getClipboard',
        }, scope: readOnly) as Future<String?>),
        'secret-clipboard',
      );
      expect(
        () => engine.handleMessageForTesting({
          'method': 'setClipboard',
          'text': 'blocked',
        }, scope: readOnly),
        throwsA(
          isA<JsIpcPolicyException>().having(
            (e) => e.code,
            'code',
            'clipboard_denied',
          ),
        ),
      );

      var userGesture = false;
      final gestureScope = JsIpcScope.forSource(
        'srcA',
        clipboardAccessCheck: (isWrite) => userGesture && isWrite,
      );
      expect(
        () => engine.handleMessageForTesting({
          'method': 'setClipboard',
          'text': 'no-gesture',
        }, scope: gestureScope),
        throwsA(
          isA<JsIpcPolicyException>().having(
            (e) => e.code,
            'code',
            'clipboard_denied',
          ),
        ),
      );
      userGesture = true;
      await (engine.handleMessageForTesting({
        'method': 'setClipboard',
        'text': 'with-gesture',
      }, scope: gestureScope) as Future<void>);
      expect(
        () => engine.handleMessageForTesting({
          'method': 'getClipboard',
        }, scope: gestureScope),
        throwsA(
          isA<JsIpcPolicyException>().having(
            (e) => e.code,
            'code',
            'clipboard_denied',
          ),
        ),
      );
    });
  });

  group('IsolateJsEngine scope validation', () {
    test('rejects non-sendable clipboardAccessCheck before spawning', () {
      expect(
        () => IsolateJsEngine(
          Uint8List(0),
          scope: JsIpcScope.forSource(
            'srcA',
            clipboardAccessCheck: (_) => true,
          ),
        ),
        throwsArgumentError,
      );
    });
  });
}
