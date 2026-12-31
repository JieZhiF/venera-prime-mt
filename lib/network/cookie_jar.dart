import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/network/app_dio.dart' show RHttpAdapter;

class CookieJarSql {
  late Database _db;
  bool _isOpen = false;

  final String path;

  CookieJarSql(this.path) {
    init();
  }

  void init() {
    if (_isOpen) return;
    _db = sqlite3.open(path);
    _isOpen = true;
    _db.execute('''
      CREATE TABLE IF NOT EXISTS cookies (
        name TEXT NOT NULL,
        value TEXT NOT NULL,
        domain TEXT NOT NULL,
        path TEXT,
        expires INTEGER,
        secure INTEGER,
        httpOnly INTEGER,
        hostOnly INTEGER NOT NULL DEFAULT 1,
        PRIMARY KEY (name, domain, path)
      );
    ''');
    final columns = _db.select('PRAGMA table_info(cookies);');
    if (!columns.any((row) => row['name'] == 'hostOnly')) {
      _db.execute(
        'ALTER TABLE cookies ADD COLUMN hostOnly INTEGER NOT NULL DEFAULT 1;',
      );
    }
  }

  static const _multiLabelPublicSuffixes = <String>{
    'co.uk', 'org.uk', 'gov.uk', 'ac.uk', 'net.uk', 'me.uk', 'ltd.uk', 'plc.uk',
    'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'edu.cn', 'ac.cn',
    'bj.cn', 'sh.cn', 'gd.cn', 'hk.cn', 'mo.cn', 'tw.cn',
    'co.jp', 'ne.jp', 'or.jp', 'go.jp', 'ac.jp', 'ad.jp', 'ed.jp', 'gr.jp', 'lg.jp',
    'com.au', 'net.au', 'org.au', 'edu.au', 'gov.au', 'id.au',
    'co.nz', 'net.nz', 'org.nz', 'govt.nz', 'ac.nz',
    'com.br', 'net.br', 'org.br', 'gov.br', 'edu.br',
    'co.in', 'net.in', 'org.in', 'gov.in', 'ac.in',
    'co.kr', 'ne.kr', 'or.kr', 'go.kr', 'ac.kr', 're.kr',
    'com.tw', 'net.tw', 'org.tw', 'gov.tw', 'edu.tw', 'idv.tw',
    'com.hk', 'net.hk', 'org.hk', 'gov.hk', 'edu.hk', 'idv.hk',
    'com.sg', 'net.sg', 'org.sg', 'gov.sg', 'edu.sg',
    'com.ru', 'net.ru', 'org.ru',
    'co.za', 'org.za', 'gov.za', 'ac.za',
    'com.mx', 'net.mx', 'org.mx', 'gob.mx', 'edu.mx',
    'com.ar', 'net.ar', 'org.ar', 'gob.ar', 'edu.ar',
    'com.tr', 'net.tr', 'org.tr', 'gov.tr', 'edu.tr',
    'co.il', 'org.il', 'ac.il', 'gov.il',
    'co.id', 'or.id', 'ac.id', 'go.id', 'web.id',
    'co.th', 'or.th', 'ac.th', 'go.th', 'in.th',
    'com.vn', 'net.vn', 'org.vn', 'gov.vn', 'edu.vn',
    'com.ph', 'net.ph', 'org.ph', 'gov.ph',
    'com.my', 'net.my', 'org.my', 'gov.my', 'edu.my',
    'com.pl', 'net.pl', 'org.pl', 'gov.pl',
    'com.es', 'org.es', 'gob.es', 'edu.es',
    'eu.org',
    'github.io', 'gitlab.io', 'pages.dev', 'workers.dev', 'web.app',
    'firebaseapp.com', 'appspot.com', 'herokuapp.com', 'vercel.app',
    'netlify.app', 'cloudfront.net', 'amazonaws.com', 'azurewebsites.net',
    'myshopify.com', 'blogspot.com', 'wordpress.com', 'tumblr.com',
    'fastly.net', 'fly.dev', 'onrender.com', 'railway.app', 'itch.io',
    'glitch.me', 'codepen.io', 'repl.co', 'notion.site',
  };

  static bool isValidCookieDomain(String domain) {
    final normalized = domain.replaceFirst(RegExp(r'^\.'), '').toLowerCase();
    if (normalized.isEmpty ||
        normalized.endsWith('.') ||
        normalized.contains('..') ||
        !normalized.contains('.')) {
      return false;
    }
    final ipCandidate = normalized.replaceAll(RegExp(r'^\[|\]$'), '');
    if (InternetAddress.tryParse(ipCandidate) != null) {
      return false;
    }
    if (_multiLabelPublicSuffixes.contains(normalized)) {
      return false;
    }
    return true;
  }

  void saveFromResponse(Uri uri, List<Cookie> cookies) {
    final host = uri.host.toLowerCase();
    for (var cookie in cookies) {
      final hasDomain = cookie.domain != null && cookie.domain!.isNotEmpty;
      final domainName = hasDomain
          ? cookie.domain!.replaceFirst(RegExp(r'^\.'), '').toLowerCase()
          : host;
      if (hasDomain &&
          (!isValidCookieDomain(domainName) ||
              (domainName != host && !host.endsWith('.$domainName')))) {
        continue;
      }
      final domain = hasDomain ? '.$domainName' : domainName;
      _db.execute(
        '''
        INSERT OR REPLACE INTO cookies
          (name, value, domain, path, expires, secure, httpOnly, hostOnly)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
      ''',
        [
          cookie.name,
          cookie.value,
          domain,
          cookie.path ?? "/",
          cookie.expires?.millisecondsSinceEpoch,
          cookie.secure ? 1 : 0,
          cookie.httpOnly ? 1 : 0,
          hasDomain ? 0 : 1,
        ],
      );
    }
  }

  List<Cookie> _loadWithDomain(String domain) {
    var rows = _db.select(
      '''
      SELECT name, value, domain, path, expires, secure, httpOnly, hostOnly
      FROM cookies
      WHERE domain = ?;
    ''',
      [domain],
    );

    return rows
        .map(
          (row) => Cookie(row["name"] as String, row["value"] as String)
            ..domain = row["domain"] as String
            ..path = row["path"] as String
            ..expires = row["expires"] == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(row["expires"] as int)
            ..secure = row["secure"] == 1
            ..httpOnly = row["httpOnly"] == 1,
        )
        .toList();
  }

  List<String> _getAcceptedDomains(String host) {
    var acceptedDomains = <String>[host];
    var hostParts = host.split(".");
    for (var i = 0; i < hostParts.length - 1; i++) {
      acceptedDomains.add(".${hostParts.sublist(i).join(".")}");
    }
    return acceptedDomains;
  }

  List<Cookie> loadForRequest(Uri uri) {
    // if uri.host is example.example.com, acceptedDomains will be [".example.example.com", ".example.com", "example.com"]
    var acceptedDomains = _getAcceptedDomains(uri.host);

    var cookies = <Cookie>[];
    for (var domain in acceptedDomains) {
      cookies.addAll(_loadWithDomain(domain));
    }

    // check expires
    var expires = cookies.where(
      (cookie) =>
          cookie.expires != null && cookie.expires!.isBefore(DateTime.now()),
    );
    for (var cookie in expires) {
      _db.execute(
        '''
        DELETE FROM cookies
        WHERE name = ? AND domain = ? AND path = ?;
      ''',
        [cookie.name, cookie.domain, cookie.path],
      );
    }

    return cookies
        .where(
          (element) =>
              !expires.contains(element) &&
              (uri.scheme == 'https' || element.secure != true) &&
              _checkPathMatch(uri, element.path),
        )
        .toList();
  }

  bool _checkPathMatch(Uri uri, String? cookiePath) {
    if (cookiePath == null) {
      return true;
    }

    if (cookiePath == uri.path) {
      return true;
    }

    if (cookiePath == "/") {
      return true;
    }

    if (cookiePath.endsWith("/")) {
      return uri.path.startsWith(cookiePath);
    }

    return uri.path.startsWith('$cookiePath/');
  }

  void saveFromResponseCookieHeader(Uri uri, List<String> cookieHeader) {
    var cookies = <Cookie>[];
    for (var header in cookieHeader) {
      try {
        var cookie = Cookie.fromSetCookieValue(header);
        cookies.add(cookie);
      } catch (_) {
        Log.warning("Network", "Invalid Set-Cookie header");
        continue;
      }
    }
    saveFromResponse(uri, cookies);
  }

  String loadForRequestCookieHeader(Uri uri) {
    var cookies = loadForRequest(uri);
    var map = <String, Cookie>{};
    for (var cookie in cookies) {
      if (map.containsKey(cookie.name)) {
        if (cookie.domain![0] != '.' && map[cookie.name]!.domain![0] == '.') {
          map[cookie.name] = cookie;
        } else if (cookie.domain!.length > map[cookie.name]!.domain!.length) {
          map[cookie.name] = cookie;
        }
      } else {
        map[cookie.name] = cookie;
      }
    }
    return map.entries
        .map((cookie) => "${cookie.value.name}=${cookie.value.value}")
        .join("; ");
  }

  void delete(Uri uri, String name) {
    var acceptedDomains = _getAcceptedDomains(uri.host);
    final requestUri = uri.path.isEmpty ? uri.replace(path: '/') : uri;
    for (var domain in acceptedDomains) {
      for (final cookie in _loadWithDomain(domain)) {
        if (cookie.name != name) continue;
        if (!_checkPathMatch(requestUri, cookie.path)) continue;
        _db.execute(
          '''
        DELETE FROM cookies
        WHERE name = ? AND domain = ? AND path = ?;
      ''',
          [cookie.name, cookie.domain, cookie.path],
        );
      }
    }
  }

  void deleteUri(Uri uri) {
    var acceptedDomains = _getAcceptedDomains(uri.host);
    for (var domain in acceptedDomains) {
      _db.execute(
        '''
        DELETE FROM cookies
        WHERE domain = ?;
      ''',
        [domain],
      );
    }
  }

  void deleteAll() {
    _db.execute('''
      DELETE FROM cookies;
    ''');
  }

  void dispose() {
    if (!_isOpen) return;
    _db.dispose();
    _isOpen = false;
  }
}

class SingleInstanceCookieJar extends CookieJarSql {
  factory SingleInstanceCookieJar(String path) =>
      instance ??= SingleInstanceCookieJar._create(path);

  SingleInstanceCookieJar._create(super.path);

  static SingleInstanceCookieJar? instance;

  static Future<SingleInstanceCookieJar> createInstance() async {
    if (instance != null) {
      return instance!;
    }
    var dataPath = (await getApplicationSupportDirectory()).path;
    instance = SingleInstanceCookieJar("$dataPath/cookie.db");
    return instance!;
  }
}

class CookieManagerSql extends Interceptor {
  static const extraOriginalCookieHeader = '_venera_orig_cookie_header';

  final CookieJarSql cookieJar;

  CookieManagerSql(this.cookieJar);

  static String? _findCookieHeaderKey(Map<String, dynamic> headers) {
    for (final key in headers.keys) {
      if (key.toLowerCase() == 'cookie') return key;
    }
    return null;
  }

  static List<String> _setCookieHeaders(Headers headers) {
    final values = <String>[];
    headers.map.forEach((key, value) {
      final lower = key.toLowerCase();
      if (lower == 'set-cookie' || lower == 'set-cookie2') {
        values.addAll(value);
      }
    });
    return values;
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final existingKey = _findCookieHeaderKey(options.headers);
    final existingValue = existingKey == null
        ? null
        : options.headers[existingKey];
    options.extra[extraOriginalCookieHeader] = existingValue;

    var cookies = cookieJar.loadForRequestCookieHeader(options.uri);
    if (cookies.isNotEmpty) {
      if (existingValue != null && existingValue.toString().isNotEmpty) {
        cookies = "$existingValue; $cookies";
      }
      if (existingKey != null && existingKey != 'cookie') {
        options.headers.remove(existingKey);
      }
      options.headers["cookie"] = cookies;
    }
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final redirectSetCookies =
        response.extra[RHttpAdapter.extraRedirectSetCookies];
    if (redirectSetCookies is Iterable) {
      for (final entry in redirectSetCookies) {
        if (entry is MapEntry<Uri, List<String>>) {
          cookieJar.saveFromResponseCookieHeader(entry.key, entry.value);
        }
      }
    }
    cookieJar.saveFromResponseCookieHeader(
      response.realUri,
      _setCookieHeaders(response.headers),
    );
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    handler.next(err);
  }
}
