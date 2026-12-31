import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:dio/io.dart';
import 'package:enough_convert/enough_convert.dart';
import 'package:flutter/foundation.dart' show protected, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:html/parser.dart' as html;
import 'package:html/dom.dart' as dom;
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:pointycastle/api.dart';
import 'package:pointycastle/asn1/asn1_parser.dart';
import 'package:pointycastle/asn1/primitives/asn1_integer.dart';
import 'package:pointycastle/asn1/primitives/asn1_sequence.dart';
import 'package:pointycastle/asymmetric/api.dart';
import 'package:pointycastle/asymmetric/pkcs1.dart';
import 'package:pointycastle/asymmetric/rsa.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/cbc.dart';
import 'package:pointycastle/block/modes/cfb.dart';
import 'package:pointycastle/block/modes/ecb.dart';
import 'package:pointycastle/block/modes/ofb.dart';
import 'package:uuid/uuid.dart';
import 'package:venera/components/js_ui.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/js_pool.dart';
import 'package:venera/network/app_dio.dart';
import 'package:venera/network/cookie_jar.dart';
import 'package:venera/network/proxy.dart';
import 'package:venera/utils/init.dart';

import 'comic_source/comic_source.dart';
import 'consts.dart';
import 'log.dart';

class JavaScriptRuntimeException implements Exception {
  final String message;

  JavaScriptRuntimeException(this.message);

  @override
  String toString() {
    return "JSException: $message";
  }
}

class JsIpcPolicyException implements Exception {
  final String code;
  final String message;

  const JsIpcPolicyException(this.code, this.message);

  @override
  String toString() => 'JsIpcPolicyException($code): $message';
}

/// Immutable Dart-side IPC isolation policy bound to a [JsEngine] runtime or
/// execution zone. Never derived from untrusted JS message fields.
class JsIpcScope {
  static const Set<String> protectedDataKeys = {'setting', 'settings'};

  /// Bound comic source key. When non-null, all source-scoped IPC methods
  /// (`load_data`, `save_data`, `delete_data`, `load_setting`, `isLogged`)
  /// are locked to this key and reject any mismatching JS-supplied `key`.
  final String? sourceKey;

  /// Optional allowlist of lowercase hostnames/domains accessible via `cookie`
  /// IPC. When non-null (including empty), only exact matches or strict
  /// subdomains of entries in this set are permitted.
  final Set<String>? allowedCookieDomains;

  /// When true, cookie hosts outside [allowedCookieDomains] are logged and
  /// still allowed. Used while collecting real-world source traffic before
  /// switching the allowlist to hard enforcement.
  final bool observeCookieDomains;

  /// Explicit static grant for `getClipboard` (default-deny).
  final bool allowClipboardRead;

  /// Explicit static grant for `setClipboard` (default-deny).
  final bool allowClipboardWrite;

  /// Optional dynamic user-gesture/capability check. When non-null, it is
  /// authoritative for clipboard access (`isWrite == false` for read,
  /// `true` for write). Note: closures are not sendable across isolates.
  final bool Function(bool isWrite)? clipboardAccessCheck;

  /// Whether an unbound scope (`sourceKey == null`) may trust caller-supplied
  /// `message['key']`. Defaults to `false`.
  final bool allowCallerSuppliedSourceKey;

  const JsIpcScope({
    this.sourceKey,
    this.allowedCookieDomains,
    this.observeCookieDomains = false,
    this.allowClipboardRead = false,
    this.allowClipboardWrite = false,
    this.clipboardAccessCheck,
    this.allowCallerSuppliedSourceKey = false,
  });

  /// Creates an isolated scope bound to [sourceKey].
  ///
  /// When [allowedCookieDomains] is omitted, cookie access defaults to denied
  /// (empty set) so sources must explicitly declare their allowed domains.
  factory JsIpcScope.forSource(
    String sourceKey, {
    Iterable<String>? allowedCookieDomains,
    bool observeCookieDomains = false,
    bool allowClipboardRead = false,
    bool allowClipboardWrite = false,
    bool Function(bool isWrite)? clipboardAccessCheck,
  }) {
    if (sourceKey.isEmpty) {
      throw ArgumentError.value(sourceKey, 'sourceKey', 'must not be empty');
    }
    final normalizedDomains = <String>{};
    if (allowedCookieDomains != null) {
      for (final domain in allowedCookieDomains) {
        final normalized = normalizeDomain(domain);
        if (normalized != null) {
          normalizedDomains.add(normalized);
        }
      }
    }
    return JsIpcScope(
      sourceKey: sourceKey,
      allowedCookieDomains: Set.unmodifiable(normalizedDomains),
      observeCookieDomains: observeCookieDomains,
      allowClipboardRead: allowClipboardRead,
      allowClipboardWrite: allowClipboardWrite,
      clipboardAccessCheck: clipboardAccessCheck,
      allowCallerSuppliedSourceKey: false,
    );
  }

  /// Collects cookie hosts from a source homepage, login page, and any extra
  /// declarations. Invalid values are ignored.
  static Set<String> collectAllowedCookieDomains({
    String? sourceUrl,
    String? loginUrl,
    Iterable<Object?>? extraDomains,
  }) {
    final domains = <String>{};

    void addHttpUrl(String? raw) {
      if (raw == null || raw.isEmpty) return;
      final parsed = Uri.tryParse(raw);
      if (parsed != null &&
          (parsed.scheme == 'http' || parsed.scheme == 'https') &&
          parsed.host.isNotEmpty) {
        final host = normalizeDomain(parsed.host);
        if (host != null) domains.add(host);
      }
    }

    void addDomainOrUrl(Object? raw) {
      if (raw is! String || raw.isEmpty) return;
      final parsed = Uri.tryParse(raw);
      if (parsed != null &&
          (parsed.scheme == 'http' || parsed.scheme == 'https') &&
          parsed.host.isNotEmpty) {
        final host = normalizeDomain(parsed.host);
        if (host != null) domains.add(host);
        return;
      }
      final normalized = normalizeDomain(raw);
      if (normalized != null) domains.add(normalized);
    }

    addHttpUrl(sourceUrl);
    addHttpUrl(loginUrl);
    if (extraDomains != null) {
      for (final domain in extraDomains) {
        addDomainOrUrl(domain);
      }
    }
    return domains;
  }

  /// Creates a source-bound scope deriving its initial cookie domain allowlist
  /// from [sourceUrl] (if it is a valid `http`/`https` URL).
  factory JsIpcScope.fromSourceUrl(
    String sourceKey,
    String? sourceUrl, {
    Iterable<String>? extraCookieDomains,
    bool observeCookieDomains = false,
    bool allowClipboardRead = false,
    bool allowClipboardWrite = false,
    bool Function(bool isWrite)? clipboardAccessCheck,
  }) {
    return JsIpcScope.forSource(
      sourceKey,
      allowedCookieDomains: collectAllowedCookieDomains(
        sourceUrl: sourceUrl,
        extraDomains: extraCookieDomains,
      ),
      observeCookieDomains: observeCookieDomains,
      allowClipboardRead: allowClipboardRead,
      allowClipboardWrite: allowClipboardWrite,
      clipboardAccessCheck: clipboardAccessCheck,
    );
  }

  /// Runtime scope for a loaded comic source.
  ///
  /// Cookie domains start from [sourceUrl], [loginUrl], and optional source
  /// declarations. Enforcement stays in observe-only mode until traffic is
  /// confirmed, so undeclared third-party hosts keep working while warnings
  /// are collected.
  factory JsIpcScope.forComicSource({
    required String sourceKey,
    String? sourceUrl,
    String? loginUrl,
    Iterable<Object?>? extraCookieDomains,
    bool observeCookieDomains = true,
  }) {
    return JsIpcScope.forSource(
      sourceKey,
      allowedCookieDomains: collectAllowedCookieDomains(
        sourceUrl: sourceUrl,
        loginUrl: loginUrl,
        extraDomains: extraCookieDomains,
      ),
      observeCookieDomains: observeCookieDomains,
    );
  }

  /// Restricted sandbox for background `compute(...)` worker isolates:
  /// no source data access, no cookie access, and no clipboard access.
  const JsIpcScope.computeSandbox()
    : sourceKey = null,
      allowedCookieDomains = const <String>{},
      observeCookieDomains = false,
      allowClipboardRead = false,
      allowClipboardWrite = false,
      clipboardAccessCheck = null,
      allowCallerSuppliedSourceKey = false;

  /// Temporary scope used only while reading source metadata before the
  /// dedicated runtime is bound to a Dart-enforced [sourceKey].
  ///
  /// Constructors may call loadData/saveData with `this.key` before the runtime
  /// is rebound to a Dart-enforced source key. Cookie access stays unrestricted
  /// because some sources touch the network while evaluating class fields; the
  /// bound runtime applies the observe-only allowlist.
  /// Parse-time cookie hosts are logged because the allowlist is not known yet.
  static const JsIpcScope parseProbe = JsIpcScope(
    allowCallerSuppliedSourceKey: true,
    allowedCookieDomains: null,
    observeCookieDomains: true,
    allowClipboardRead: false,
    allowClipboardWrite: false,
  );

  static bool _isIpLiteral(String host) {
    return host.contains(':') ||
        RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host);
  }

  static String? normalizeDomain(String raw) {
    var value = raw.trim().toLowerCase();
    if (value.isEmpty) return null;
    if (value.contains('://')) {
      final parsed = Uri.tryParse(value);
      if (parsed == null || parsed.host.isEmpty) return null;
      value = parsed.host.toLowerCase();
    }
    value = value.replaceAll(RegExp(r'^\.+|\.+$'), '');
    if (value.isEmpty ||
        value.contains('/') ||
        value.contains('@') ||
        value.contains('?') ||
        value.contains('#') ||
        RegExp(r'\s').hasMatch(value)) {
      return null;
    }
    if (value.startsWith('[') && value.endsWith(']')) {
      value = value.substring(1, value.length - 1);
    }
    return value.isEmpty ? null : value;
  }

  static bool hostMatchesDomain(String host, String allowedDomain) {
    final normalizedHost = normalizeDomain(host);
    final normalizedAllowed = normalizeDomain(allowedDomain);
    if (normalizedHost == null || normalizedAllowed == null) {
      return false;
    }
    if (normalizedHost == normalizedAllowed) {
      return true;
    }
    if (_isIpLiteral(normalizedHost) || _isIpLiteral(normalizedAllowed)) {
      return false;
    }
    return normalizedHost.endsWith('.$normalizedAllowed');
  }

  String resolveSourceKey(Object? callerKey) {
    if (sourceKey != null) {
      if (callerKey != null && callerKey != sourceKey) {
        throw JsIpcPolicyException(
          'cross_source_access',
          'Source "$sourceKey" cannot access data for source "$callerKey".',
        );
      }
      return sourceKey!;
    }
    if (!allowCallerSuppliedSourceKey) {
      throw const JsIpcPolicyException(
        'unbound_source_scope',
        'Source data access requires a Dart-bound source scope.',
      );
    }
    if (callerKey is! String || callerKey.isEmpty) {
      throw const JsIpcPolicyException(
        'invalid_source_key',
        'Source key must be a non-empty string.',
      );
    }
    return callerKey;
  }

  Uri validateCookieUri(Object? rawUrl, {String? cookieDomain}) {
    if (rawUrl is! String || rawUrl.isEmpty) {
      throw const JsIpcPolicyException(
        'invalid_cookie_url',
        'Cookie URL must be a non-empty string.',
      );
    }
    final uri = Uri.tryParse(rawUrl);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw JsIpcPolicyException(
        'invalid_cookie_url',
        'Cookie URL must use http or https with a valid host: $rawUrl',
      );
    }
    final allowed = allowedCookieDomains;
    if (allowed == null && observeCookieDomains) {
      Log.warning(
        'JsEngine',
        'Cookie domain observe: unbound runtime accessed cookies for host "${uri.host}".',
      );
    }
    if (allowed != null) {
      final hostAllowed = allowed.any(
        (domain) => hostMatchesDomain(uri.host, domain),
      );
      if (!hostAllowed) {
        _denyOrObserveCookieDomain(
          'Source "${sourceKey ?? 'sandbox'}" cannot access cookies for host "${uri.host}".',
        );
      }
      if (cookieDomain != null && cookieDomain.isNotEmpty) {
        final normalizedCookieDomain = normalizeDomain(cookieDomain);
        final domainAllowed =
            normalizedCookieDomain != null &&
            allowed.any(
              (domain) => hostMatchesDomain(normalizedCookieDomain, domain),
            );
        if (!domainAllowed) {
          _denyOrObserveCookieDomain(
            'Source "${sourceKey ?? 'sandbox'}" cannot set cookie domain "$cookieDomain".',
          );
        }
      }
    }
    return uri;
  }

  void _denyOrObserveCookieDomain(String message) {
    if (observeCookieDomains) {
      Log.warning('JsEngine', 'Cookie domain observe: $message');
      return;
    }
    throw JsIpcPolicyException('cookie_domain_denied', message);
  }

  void ensureClipboardAllowed({required bool isWrite}) {
    final check = clipboardAccessCheck;
    final permitted = check != null
        ? check(isWrite)
        : (isWrite ? allowClipboardWrite : allowClipboardRead);
    if (!permitted) {
      throw JsIpcPolicyException(
        'clipboard_denied',
        '${isWrite ? 'setClipboard' : 'getClipboard'} requires explicit permission or user gesture.',
      );
    }
  }
}

const _ipcScopeZoneKey = #veneraJsIpcScope;

class JsEngine with _JSEngineApi, JsUiApi, Init {
  factory JsEngine() => _cache ?? (_cache = JsEngine._create());

  /// Creates a dedicated, isolated JS runtime immutably bound to [scope].
  ///
  /// The returned instance is not stored in the shared singleton cache, and
  /// its [dispose] does not clear [JsEngine()].
  factory JsEngine.createIsolated(JsIpcScope scope) {
    final engine = JsEngine._create(boundScope: scope);
    _isolatedEngines.add(engine);
    return engine;
  }

  /// Recreates Dio clients on the shared engine and every live isolated runtime.
  static void resetAllDio() {
    JsEngine().resetDio();
    for (final engine in List<JsEngine>.of(_isolatedEngines)) {
      engine.resetDio();
    }
  }

  static JsEngine? _cache;

  static const JsIpcScope _defaultUnboundScope = JsIpcScope(
    allowCallerSuppliedSourceKey: true,
    allowedCookieDomains: null,
    allowClipboardRead: false,
    allowClipboardWrite: false,
  );

  static final Set<JsEngine> _isolatedEngines = <JsEngine>{};

  JsIpcScope? _boundScope;

  JsEngine._create({this._boundScope});

  JsIpcScope? get boundScope => _boundScope;

  JsIpcScope _effectiveScope([JsIpcScope? override]) {
    final boundScope = _boundScope;
    if (boundScope != null) {
      return boundScope;
    }
    if (override != null) {
      return override;
    }
    final zoneScope = Zone.current[_ipcScopeZoneKey];
    if (zoneScope is JsIpcScope) {
      return zoneScope;
    }
    return _defaultUnboundScope;
  }

  /// Runs [action] inside a zone carrying [scope] on the shared engine.
  ///
  /// Has no effect on isolated engines created via [JsEngine.createIsolated],
  /// whose Dart-bound [boundScope] is always enforced.
  static T runWithScope<T>(JsIpcScope scope, T Function() action) {
    return runZoned(action, zoneValues: {_ipcScopeZoneKey: scope});
  }

  FlutterQjs? _engine;

  bool _closed = true;

  bool get isRunning => !_closed && _engine != null;

  Dio? _dio;

  Dio? _ioDio;

  String? _ioDioProxy;

  bool _ioDioReady = false;

  Future<Dio>? _ioDioFuture;

  static void reset() {
    final old = _cache;
    _cache = null;
    old?.dispose();
    JsEngine().init();
  }

  void resetDio() {
    _closeHttpClients();
    _dio = _createAppDio();
  }

  Dio _createAppDio() {
    return AppDio(
      BaseOptions(
        responseType: ResponseType.plain,
        validateStatus: (status) => true,
      ),
    );
  }

  void _closeDio(Dio? dio) {
    if (dio == null) return;
    try {
      dio.close(force: true);
    } catch (_) {}
  }

  void _closeHttpClients() {
    _closeDio(_dio);
    _dio = null;
    _closeDio(_ioDio);
    _ioDio = null;
    _ioDioProxy = null;
    _ioDioReady = false;
    _ioDioFuture = null;
  }

  Future<Dio> _ensureIoDio() async {
    while (true) {
      final proxy = await getProxy();
      if (_ioDio != null && _ioDioReady && _ioDioProxy == proxy) {
        return _ioDio!;
      }
      final pending = _ioDioFuture;
      if (pending != null) {
        await pending;
        continue;
      }
      final open = _openIoDio();
      _ioDioFuture = open;
      try {
        return await open;
      } finally {
        if (identical(_ioDioFuture, open)) {
          _ioDioFuture = null;
        }
      }
    }
  }

  Future<Dio> _openIoDio() async {
    final proxy = await getProxy();
    if (_ioDio != null && _ioDioReady && _ioDioProxy == proxy) {
      return _ioDio!;
    }
    _closeDio(_ioDio);
    final dio = Dio(
      BaseOptions(
        responseType: ResponseType.plain,
        validateStatus: (status) => true,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => createProxyHttpClient(proxy),
    );
    final cookieJar = _cookieJar ?? SingleInstanceCookieJar.instance;
    if (cookieJar != null) {
      dio.interceptors.add(CookieManagerSql(cookieJar));
    }
    _ioDio = dio;
    _ioDioProxy = proxy;
    _ioDioReady = true;
    return dio;
  }

  /// Tightens a parse-probe runtime onto [scope] without reconstructing the source.
  void bindSourceScope(JsIpcScope scope) {
    if (_boundScope?.sourceKey != null) {
      throw StateError('JS runtime is already bound to a source');
    }
    final sourceKey = scope.sourceKey;
    if (sourceKey == null || sourceKey.isEmpty) {
      throw ArgumentError.value(scope.sourceKey, 'sourceKey', 'must be bound');
    }
    _boundScope = scope;
    final engine = _engine;
    if (engine == null) return;
    final defineBoundKey = engine.evaluate(
      "(k) => { Object.defineProperty(globalThis, 'boundSourceKey', { value: k, writable: false, configurable: false, enumerable: false }); }",
    );
    (defineBoundKey as JSInvokable)([sourceKey]);
    defineBoundKey.free();
  }

  static Uint8List? _jsInitCache;

  static void cacheJsInit(Uint8List jsInit) {
    _jsInitCache = jsInit;
  }

  @override
  @protected
  Future<void> doInit() async {
    if (!_closed) {
      return;
    }
    try {
      if (App.isInitialized) {
        _cookieJar ??= await SingleInstanceCookieJar.createInstance();
      }
      _dio ??= _createAppDio();
      _closed = false;
      _engine = FlutterQjs();
      _engine!.dispatch();
      var setGlobalFunc = _engine!.evaluate(
        "(key, value) => { this[key] = value; }",
      );
      (setGlobalFunc as JSInvokable)(["sendMessage", _messageReceiver]);
      setGlobalFunc(["appVersion", App.version]);
      setGlobalFunc.free();
      final boundKey = _boundScope?.sourceKey;
      if (boundKey != null) {
        final defineBoundKey = _engine!.evaluate(
          "(k) => { Object.defineProperty(globalThis, 'boundSourceKey', { value: k, writable: false, configurable: false, enumerable: false }); }",
        );
        (defineBoundKey as JSInvokable)([boundKey]);
        defineBoundKey.free();
      }
      Uint8List jsInit;
      if (_jsInitCache != null) {
        jsInit = _jsInitCache!;
      } else {
        var buffer = await rootBundle.load("assets/init.js");
        jsInit = buffer.buffer.asUint8List();
        _jsInitCache = jsInit;
      }
      JSRef.freeRecursive(
        _engine!.evaluate(utf8.decode(jsInit), name: "<init>"),
      );
    } catch (e, s) {
      Log.error('JS Engine', 'JS Engine Init Error:\n$e\n$s');
      final engine = _engine;
      _engine = null;
      _closed = true;
      if (engine != null) {
        try {
          engine.close();
        } catch (_) {}
        try {
          engine.port.close();
        } catch (_) {}
      }
      _closeHttpClients();
      rethrow;
    }
  }

  @visibleForTesting
  Object? handleMessageForTesting(dynamic message, {JsIpcScope? scope}) =>
      _messageReceiverWithScope(message, scope);

  Object? _messageReceiver(dynamic message) =>
      _messageReceiverWithScope(message);

  Object? _messageReceiverWithScope(
    dynamic message, [
    JsIpcScope? scopeOverride,
  ]) {
    try {
      if (message is Map<dynamic, dynamic>) {
        if (message["method"] == null) return null;
        String method = message["method"] as String;
        final scope = _effectiveScope(scopeOverride);
        switch (method) {
          case "log":
            String level = message["level"];
            Log.addLog(
              switch (level) {
                "error" => LogLevel.error,
                "warning" => LogLevel.warning,
                "info" => LogLevel.info,
                _ => LogLevel.warning,
              },
              message["title"],
              message["content"].toString(),
            );
          case 'load_data':
            final key = scope.resolveSourceKey(message["key"]);
            final dataKey = message["data_key"];
            if (dataKey is! String) {
              throw const JsIpcPolicyException(
                'invalid_data_key',
                'data_key must be a string.',
              );
            }
            return ComicSource.find(key)?.data[dataKey];
          case 'save_data':
            final key = scope.resolveSourceKey(message["key"]);
            final dataKey = message["data_key"];
            if (dataKey is! String) {
              throw const JsIpcPolicyException(
                'invalid_data_key',
                'data_key must be a string.',
              );
            }
            if (JsIpcScope.protectedDataKeys.contains(dataKey)) {
              throw "setting is not allowed to be saved";
            }
            var data = message["data"];
            var source = ComicSource.find(key);
            if (source == null) {
              throw JsIpcPolicyException(
                'source_not_found',
                'Comic source "$key" was not found.',
              );
            }
            source.data[dataKey] = data;
            source.saveData();
          case 'delete_data':
            final key = scope.resolveSourceKey(message["key"]);
            final dataKey = message["data_key"];
            if (dataKey is! String) {
              throw const JsIpcPolicyException(
                'invalid_data_key',
                'data_key must be a string.',
              );
            }
            if (JsIpcScope.protectedDataKeys.contains(dataKey)) {
              throw "setting is not allowed to be deleted";
            }
            var source = ComicSource.find(key);
            source?.data.remove(dataKey);
            source?.saveData();
          case 'http':
            return _http(Map.from(message));
          case 'html':
            return handleHtmlCallback(Map.from(message));
          case 'convert':
            return _convert(Map.from(message));
          case "random":
            return _random(
              message["min"] ?? 0,
              message["max"] ?? 1,
              message["type"],
            );
          case "cookie":
            return handleCookieCallback(Map.from(message), scope: scope);
          case "uuid":
            return const Uuid().v1();
          case "load_setting":
            final key = scope.resolveSourceKey(message["key"]);
            String settingKey = message["setting_key"];
            var source = ComicSource.find(key);
            if (source == null) {
              throw JsIpcPolicyException(
                'source_not_found',
                'Comic source "$key" was not found.',
              );
            }
            var savedSettings = source.data["settings"];
            if (savedSettings is Map && savedSettings[settingKey] != null) {
              return savedSettings[settingKey];
            }
            var settingDefinitions = source.settings ?? const {};
            var definition = settingDefinitions[settingKey];
            if (definition != null) {
              var defaultValue = (definition as dynamic)["default"];
              if (defaultValue != null) {
                return defaultValue;
              }
            }
            Log.warning(
              "JsEngine",
              "Setting not found for comic source $key: $settingKey",
            );
            return null;
          case "isLogged":
            final key = scope.resolveSourceKey(message["key"]);
            var source = ComicSource.find(key);
            if (source == null) {
              throw JsIpcPolicyException(
                'source_not_found',
                'Comic source "$key" was not found.',
              );
            }
            return source.isLogged;
          // temporary solution for [setTimeout] function
          // TODO: implement [setTimeout] in quickjs project
          case "delay":
            return Future.delayed(Duration(milliseconds: message["time"]));
          case "UI":
            return handleUIMessage(Map.from(message));
          case "getLocale":
            return "${App.locale.languageCode}_${App.locale.countryCode}";
          case "getPlatform":
            return Platform.operatingSystem;
          case "setClipboard":
            scope.ensureClipboardAllowed(isWrite: true);
            return Clipboard.setData(ClipboardData(text: message["text"]));
          case "getClipboard":
            scope.ensureClipboardAllowed(isWrite: false);
            return Future.sync(() async {
              var res = await Clipboard.getData(Clipboard.kTextPlain);
              return res?.text;
            });
          case "compute":
            final func = message["function"];
            final args = message["args"];
            if (func is JSInvokable) {
              func.free();
              throw "Function must be a string";
            }
            if (func is! String) {
              throw "Function must be a string";
            }
            if (args != null && args is! List) {
              throw "Args must be a list";
            }
            return JSPool().execute(func, args ?? []);
        }
      }
      return null;
    } catch (e, s) {
      Log.error(
        "JsEngine",
        "Failed to handle message: ${_redactJsMessage(message)}\n$e\n$s",
      );
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _http(Map<String, dynamic> req) async {
    Response? response;
    String? error;

    try {
      var headers = Map<String, dynamic>.from(req["headers"] ?? {});
      var extra = Map<String, dynamic>.from(req["extra"] ?? {});
      if (headers["user-agent"] == null && headers["User-Agent"] == null) {
        headers["User-Agent"] = webUA;
      }
      var dio = _dio ??= _createAppDio();
      if (headers['http_client'] == "dart:io") {
        dio = await _ensureIoDio();
      }
      response = await dio.request(
        req["url"],
        data: req["data"],
        options: Options(
          method: req['http_method'],
          responseType: req["bytes"] == true
              ? ResponseType.bytes
              : ResponseType.plain,
          headers: headers,
          extra: extra,
        ),
      );
    } catch (e) {
      error = _redactHttpError(e);
    }

    Map<String, String> headers = {};

    response?.headers.forEach(
      (name, values) => headers[name] = values.join(','),
    );

    dynamic body = response?.data;
    if (body is! Uint8List && body is List<int>) {
      body = Uint8List.fromList(body);
    }

    return {
      "status": response?.statusCode,
      "headers": headers,
      "body": body,
      "error": error,
    };
  }

  dynamic runCode(String js, [String? name]) {
    return _engine!.evaluate(js, name: name);
  }

  void dispose() {
    if (identical(_cache, this)) {
      _cache = null;
    }
    _isolatedEngines.remove(this);
    _closed = true;
    disposeLoadingDialogs();
    _closeHttpClients();
    final engine = _engine;
    _engine = null;
    if (engine == null) {
      return;
    }
    try {
      engine.close();
    } catch (e) {
      // flutter_qjs destroys leftover Dart-held JS refs, then reports them.
      // Source callbacks stay reachable until GC, so close must still finish.
      Log.warning(
        'JS Engine',
        'Closed JS runtime with leftover references: $e',
      );
    }
    try {
      engine.port.close();
    } catch (_) {}
  }
}

const _sensitiveJsLogKeys = {
  'authorization',
  'proxy-authorization',
  'cookie',
  'cookies',
  'set-cookie',
  'set-cookie2',
  'password',
  'passwd',
  'pwd',
  'token',
  'access_token',
  'refresh_token',
  'secret',
  'api_key',
  'apikey',
  'session',
  'credential',
  'credentials',
};

bool _isSensitiveJsLogKey(Object? key) {
  if (key is! String) return false;
  final lower = key.toLowerCase();
  return _sensitiveJsLogKeys.contains(lower) ||
      lower.contains('token') ||
      lower.contains('password') ||
      lower.contains('secret') ||
      lower.contains('cookie') ||
      lower.contains('authorization');
}

Object? _redactJsLogValue(Object? value) {
  if (value is Map) {
    return {
      for (final entry in value.entries)
        entry.key: _isSensitiveJsLogKey(entry.key)
            ? '********'
            : _redactJsLogValue(entry.value),
    };
  }
  if (value is List) {
    return [for (final item in value) _redactJsLogValue(item)];
  }
  if (value is String) {
    final parsed = Uri.tryParse(value);
    if (parsed != null &&
        (parsed.scheme == 'http' || parsed.scheme == 'https') &&
        parsed.host.isNotEmpty) {
      return MyLogInterceptor.safeUrl(value);
    }
    return value;
  }
  return value;
}

String _redactJsMessage(Object? message) {
  try {
    return _redactJsLogValue(message).toString();
  } catch (_) {
    return '<unprintable js message>';
  }
}

String _redactHttpError(Object error) {
  if (error is DioException) {
    final url = MyLogInterceptor.safeUrl(error.requestOptions.uri.toString());
    final detail = error.message ?? error.error?.toString() ?? error.type.name;
    return '${error.type.name} $url: $detail';
  }
  return error.toString();
}

mixin class _JSEngineApi {
  CookieJarSql? _cookieJar;

  final _documents = <int, DocumentWrapper>{};

  Object? handleHtmlCallback(Map<String, dynamic> data) {
    switch (data["function"]) {
      case "parse":
        if (_documents.length > 8) {
          var shouldDelete = _documents.keys.first;
          Log.warning(
            "JS Engine",
            "Too many documents, deleting the oldest: $shouldDelete\n"
                "Current documents: ${_documents.keys}",
          );
          _documents.remove(shouldDelete);
        }
        _documents[data["key"]] = DocumentWrapper.parse(data["data"]);
        return null;
      case "querySelector":
        var key = data["key"];
        return _documents[key]!.querySelector(data["query"]);
      case "querySelectorAll":
        var key = data["key"];
        return _documents[key]!.querySelectorAll(data["query"]);
      case "getText":
        return _documents[data["doc"]]!.elementGetText(data["key"]);
      case "getAttributes":
        var res = _documents[data["doc"]]!.elementGetAttributes(data["key"]);
        return res;
      case "dom_querySelector":
        var doc = _documents[data["doc"]]!;
        return doc.elementQuerySelector(data["key"], data["query"]);
      case "dom_querySelectorAll":
        var doc = _documents[data["doc"]]!;
        return doc.elementQuerySelectorAll(data["key"], data["query"]);
      case "getChildren":
        var doc = _documents[data["doc"]]!;
        return doc.elementGetChildren(data["key"]);
      case "getNodes":
        var doc = _documents[data["doc"]]!;
        return doc.elementGetNodes(data["key"]);
      case "getInnerHTML":
        var doc = _documents[data["doc"]]!;
        return doc.elementGetInnerHTML(data["key"]);
      case "getParent":
        var doc = _documents[data["doc"]]!;
        return doc.elementGetParent(data["key"]);
      case "node_text":
        return _documents[data["doc"]]!.nodeGetText(data["key"]);
      case "node_type":
        return _documents[data["doc"]]!.nodeType(data["key"]);
      case "node_to_element":
        return _documents[data["doc"]]!.nodeToElement(data["key"]);
      case "dispose":
        var docKey = data["key"];
        _documents.remove(docKey);
        return null;
      case "getClassNames":
        return _documents[data["doc"]]!.getClassNames(data["key"]);
      case "getId":
        return _documents[data["doc"]]!.getId(data["key"]);
      case "getLocalName":
        return _documents[data["doc"]]!.getLocalName(data["key"]);
      case "getElementById":
        return _documents[data["key"]]!.getElementById(data["id"]);
      case "getPreviousSibling":
        return _documents[data["doc"]]!.getPreviousSibling(data["key"]);
      case "getNextSibling":
        return _documents[data["doc"]]!.getNextSibling(data["key"]);
    }
    return null;
  }

  dynamic handleCookieCallback(Map<String, dynamic> data, {JsIpcScope? scope}) {
    final effectiveScope = scope ?? const JsIpcScope();
    switch (data["function"]) {
      case "set":
        final rawCookies = data["cookies"];
        if (rawCookies is! List) {
          throw const JsIpcPolicyException(
            'invalid_cookies',
            'cookies must be a list.',
          );
        }
        final baseUri = effectiveScope.validateCookieUri(data["url"]);
        final parsedCookies = <Cookie>[];
        for (final entry in rawCookies) {
          if (entry is! Map) {
            throw const JsIpcPolicyException(
              'invalid_cookies',
              'Each cookie must be a map.',
            );
          }
          final domain = entry['domain'];
          if (domain != null && domain is! String) {
            throw const JsIpcPolicyException(
              'invalid_cookie_domain',
              'Cookie domain must be a string.',
            );
          }
          if (domain != null) {
            effectiveScope.validateCookieUri(data["url"], cookieDomain: domain);
          }
          final c = Cookie(entry["name"], entry["value"]);
          if (domain != null) {
            c.domain = domain;
          }
          parsedCookies.add(c);
        }
        if (_cookieJar == null) {
          throw StateError('Cookie jar is not initialized.');
        }
        _cookieJar!.saveFromResponse(baseUri, parsedCookies);
        return null;
      case "get":
        final uri = effectiveScope.validateCookieUri(data["url"]);
        if (_cookieJar == null) {
          throw StateError('Cookie jar is not initialized.');
        }
        var cookies = _cookieJar!.loadForRequest(uri);
        return cookies
            .map(
              (e) => {
                "name": e.name,
                "value": e.value,
                "domain": e.domain,
                "path": e.path,
                "expires": e.expires,
                "max-age": e.maxAge,
                "secure": e.secure,
                "httpOnly": e.httpOnly,
                "session": e.expires == null,
              },
            )
            .toList();
      case "delete":
        final uri = effectiveScope.validateCookieUri(data["url"]);
        if (_cookieJar == null) {
          throw StateError('Cookie jar is not initialized.');
        }
        _cookieJar!.deleteUri(uri);
        return null;
    }
  }

  void clearCookies(List<String> domains, {JsIpcScope? scope}) async {
    for (var domain in domains) {
      final uri = scope != null
          ? scope.validateCookieUri(domain)
          : Uri.tryParse(domain);
      if (uri == null) continue;
      _cookieJar!.deleteUri(uri);
    }
  }

  Object? _convert(Map<String, dynamic> data) {
    String type = data["type"];
    var value = data["value"];
    bool isEncode = data["isEncode"];
    try {
      switch (type) {
        case "utf8":
          return isEncode ? utf8.encode(value) : utf8.decode(value);
        case "gbk":
          final codec = const GbkCodec();
          return isEncode
              ? Uint8List.fromList(codec.encode(value))
              : codec.decode(value);
        case "base64":
          return isEncode ? base64Encode(value) : base64Decode(value);
        case "md5":
          return Uint8List.fromList(md5.convert(value).bytes);
        case "sha1":
          return Uint8List.fromList(sha1.convert(value).bytes);
        case "sha256":
          return Uint8List.fromList(sha256.convert(value).bytes);
        case "sha512":
          return Uint8List.fromList(sha512.convert(value).bytes);
        case "hmac":
          var key = data["key"];
          var hash = data["hash"];
          var hmac = Hmac(switch (hash) {
            "md5" => md5,
            "sha1" => sha1,
            "sha256" => sha256,
            "sha512" => sha512,
            _ => throw "Unsupported hash: $hash",
          }, key);
          if (data['isString'] == true) {
            return hmac.convert(value).toString();
          } else {
            return Uint8List.fromList(hmac.convert(value).bytes);
          }
        case "aes-ecb":
          var key = data["key"];
          var cipher = ECBBlockCipher(AESEngine());
          cipher.init(isEncode, KeyParameter(key));
          var offset = 0;
          var result = Uint8List(value.length);
          while (offset < value.length) {
            offset += cipher.processBlock(value, offset, result, offset);
          }
          return result;
        case "aes-cbc":
          var key = data["key"];
          var iv = data["iv"];
          var cipher = CBCBlockCipher(AESEngine());
          cipher.init(isEncode, ParametersWithIV(KeyParameter(key), iv));
          var offset = 0;
          var result = Uint8List(value.length);
          while (offset < value.length) {
            offset += cipher.processBlock(value, offset, result, offset);
          }
          return result;
        case "aes-cfb":
          var key = data["key"];
          var iv = data["iv"];
          var blockSize = data["blockSize"];
          var cipher = CFBBlockCipher(AESEngine(), blockSize);
          cipher.init(isEncode, ParametersWithIV(KeyParameter(key), iv));
          var offset = 0;
          var result = Uint8List(value.length);
          while (offset < value.length) {
            offset += cipher.processBlock(value, offset, result, offset);
          }
          return result;
        case "aes-ofb":
          var key = data["key"];
          var blockSize = data["blockSize"];
          var cipher = OFBBlockCipher(AESEngine(), blockSize);
          cipher.init(isEncode, KeyParameter(key));
          var offset = 0;
          var result = Uint8List(value.length);
          while (offset < value.length) {
            offset += cipher.processBlock(value, offset, result, offset);
          }
          return result;
        case "rsa":
          if (!isEncode) {
            var key = data["key"];
            final cipher = PKCS1Encoding(RSAEngine());
            cipher.init(
              false,
              PrivateKeyParameter<RSAPrivateKey>(_parsePrivateKey(key)),
            );
            return _processInBlocks(cipher, value);
          }
          return null;
        default:
          return value;
      }
    } catch (e, s) {
      Log.error("JS Engine", "Failed to convert $type: $e", s);
      return null;
    }
  }

  RSAPrivateKey _parsePrivateKey(String privateKeyString) {
    List<int> privateKeyDER = base64Decode(privateKeyString);
    var asn1Parser = ASN1Parser(privateKeyDER as Uint8List);
    final topLevelSeq = asn1Parser.nextObject() as ASN1Sequence;
    final privateKey = topLevelSeq.elements![2];

    asn1Parser = ASN1Parser(privateKey.valueBytes!);
    final pkSeq = asn1Parser.nextObject() as ASN1Sequence;

    final modulus = pkSeq.elements![1] as ASN1Integer;
    final privateExponent = pkSeq.elements![3] as ASN1Integer;
    final p = pkSeq.elements![4] as ASN1Integer;
    final q = pkSeq.elements![5] as ASN1Integer;

    return RSAPrivateKey(
      modulus.integer!,
      privateExponent.integer!,
      p.integer!,
      q.integer!,
    );
  }

  Uint8List _processInBlocks(AsymmetricBlockCipher engine, Uint8List input) {
    final numBlocks =
        input.length ~/ engine.inputBlockSize +
        ((input.length % engine.inputBlockSize != 0) ? 1 : 0);

    final output = Uint8List(numBlocks * engine.outputBlockSize);

    var inputOffset = 0;
    var outputOffset = 0;
    while (inputOffset < input.length) {
      final chunkSize = (inputOffset + engine.inputBlockSize <= input.length)
          ? engine.inputBlockSize
          : input.length - inputOffset;

      outputOffset += engine.processBlock(
        input,
        inputOffset,
        chunkSize,
        output,
        outputOffset,
      );

      inputOffset += chunkSize;
    }

    return (output.length == outputOffset)
        ? output
        : output.sublist(0, outputOffset);
  }

  num _random(num min, num max, String type) {
    if (type == "double") {
      return min + (max - min) * math.Random().nextDouble();
    }
    return (min + (max - min) * math.Random().nextDouble()).toInt();
  }
}

class DocumentWrapper {
  final dom.Document doc;

  DocumentWrapper.parse(String doc) : doc = html.parse(doc);

  var elements = <dom.Element>[];

  var nodes = <dom.Node>[];

  int? querySelector(String query) {
    var element = doc.querySelector(query);
    if (element == null) return null;
    elements.add(element);
    return elements.length - 1;
  }

  List<int> querySelectorAll(String query) {
    var res = doc.querySelectorAll(query);
    var keys = <int>[];
    for (var element in res) {
      elements.add(element);
      keys.add(elements.length - 1);
    }
    return keys;
  }

  String? elementGetText(int key) {
    return elements[key].text;
  }

  Map<String, String> elementGetAttributes(int key) {
    return elements[key].attributes.map(
      (key, value) => MapEntry(key.toString(), value),
    );
  }

  String? elementGetInnerHTML(int key) {
    return elements[key].innerHtml;
  }

  int? elementGetParent(int key) {
    var res = elements[key].parent;
    if (res == null) return null;
    elements.add(res);
    return elements.length - 1;
  }

  int? elementQuerySelector(int key, String query) {
    var res = elements[key].querySelector(query);
    if (res == null) return null;
    elements.add(res);
    return elements.length - 1;
  }

  List<int> elementQuerySelectorAll(int key, String query) {
    var res = elements[key].querySelectorAll(query);
    var keys = <int>[];
    for (var element in res) {
      elements.add(element);
      keys.add(elements.length - 1);
    }
    return keys;
  }

  List<int> elementGetChildren(int key) {
    var res = elements[key].children;
    var keys = <int>[];
    for (var element in res) {
      elements.add(element);
      keys.add(elements.length - 1);
    }
    return keys;
  }

  List<int> elementGetNodes(int key) {
    var res = elements[key].nodes;
    var keys = <int>[];
    for (var node in res) {
      nodes.add(node);
      keys.add(nodes.length - 1);
    }
    return keys;
  }

  String? nodeGetText(int key) {
    return nodes[key].text;
  }

  String nodeType(int key) {
    return switch (nodes[key].nodeType) {
      dom.Node.ELEMENT_NODE => "element",
      dom.Node.TEXT_NODE => "text",
      dom.Node.COMMENT_NODE => "comment",
      dom.Node.DOCUMENT_NODE => "document",
      _ => "unknown",
    };
  }

  int? nodeToElement(int key) {
    if (nodes[key] is dom.Element) {
      elements.add(nodes[key] as dom.Element);
      return elements.length - 1;
    }
    return null;
  }

  List<String> getClassNames(int key) {
    return (elements[key]).classes.toList();
  }

  String? getId(int key) {
    return (elements[key]).id;
  }

  String? getLocalName(int key) {
    return (elements[key]).localName;
  }

  int? getElementById(String id) {
    var element = doc.getElementById(id);
    if (element == null) return null;
    elements.add(element);
    return elements.length - 1;
  }

  int? getPreviousSibling(int key) {
    var res = elements[key].previousElementSibling;
    if (res == null) return null;
    elements.add(res);
    return elements.length - 1;
  }

  int? getNextSibling(int key) {
    var res = elements[key].nextElementSibling;
    if (res == null) return null;
    elements.add(res);
    return elements.length - 1;
  }
}

class JSAutoFreeFunction {
  final JSInvokable func;

  /// Automatically free the function when it's not used anymore
  JSAutoFreeFunction(this.func) {
    func.dup();
    finalizer.attach(this, func);
  }

  dynamic call(List<dynamic> args) {
    return func(args);
  }

  static final finalizer = Finalizer<JSInvokable>((func) {
    func.destroy();
  });
}
