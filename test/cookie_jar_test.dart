import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/network/cookie_jar.dart';

void main() {
  test('enforces host-only, domain, secure, and path boundaries', () async {
    final directory = await Directory.systemTemp.createTemp('venera-cookie-');
    final jar = CookieJarSql('${directory.path}/cookies.db');
    final hostCookie = Cookie('host', '1')..path = '/foo';
    final domainCookie = Cookie('domain', '1')
      ..domain = 'example.com'
      ..path = '/';
    final secureCookie = Cookie('secure', '1')
      ..secure = true
      ..path = '/';
    jar.saveFromResponse(Uri.parse('https://sub.example.com/foo'), [
      hostCookie,
      domainCookie,
      secureCookie,
    ]);

    final httpsFoo = jar.loadForRequest(
      Uri.parse('https://sub.example.com/foo'),
    );
    expect(
      httpsFoo.map((cookie) => cookie.name),
      containsAll(['host', 'domain', 'secure']),
    );
    expect(
      jar
          .loadForRequest(Uri.parse('http://sub.example.com/foo'))
          .map((cookie) => cookie.name),
      isNot(contains('secure')),
    );
    expect(
      jar
          .loadForRequest(Uri.parse('https://sub.example.com/foobar'))
          .map((cookie) => cookie.name),
      isNot(contains('host')),
    );
    expect(
      jar
          .loadForRequest(Uri.parse('https://other.example.com/foo'))
          .map((cookie) => cookie.name),
      isNot(contains('host')),
    );
    expect(
      jar
          .loadForRequest(Uri.parse('https://other.example.com/foo'))
          .map((cookie) => cookie.name),
      contains('domain'),
    );
    jar.dispose();
    await directory.delete(recursive: true);
  });

  test('rejects public suffix, single-label, and IP cookie domains', () async {
    final directory = await Directory.systemTemp.createTemp(
      'venera-cookie-domain-',
    );
    final jar = CookieJarSql('${directory.path}/cookies.db');

    expect(CookieJarSql.isValidCookieDomain('example.com'), isTrue);
    expect(CookieJarSql.isValidCookieDomain('.example.co.uk'), isTrue);
    expect(CookieJarSql.isValidCookieDomain('foo.github.io'), isTrue);

    for (final invalid in [
      '',
      'com',
      'uk',
      'localhost',
      'co.uk',
      '.co.uk',
      'com.cn',
      'github.io',
      '.github.io',
      'example..com',
      'example.com.',
      '127.0.0.1',
      '::1',
      '[::1]',
    ]) {
      expect(
        CookieJarSql.isValidCookieDomain(invalid),
        isFalse,
        reason: 'expected $invalid to be rejected',
      );
    }

    jar.saveFromResponse(Uri.parse('https://evil.co.uk/'), [
      Cookie('super_uk', '1')..domain = '.co.uk',
      Cookie('valid_uk', '1')..domain = '.evil.co.uk',
    ]);
    jar.saveFromResponse(Uri.parse('https://evil.github.io/'), [
      Cookie('super_gh', '1')..domain = 'github.io',
      Cookie('valid_gh', '1')..domain = 'evil.github.io',
    ]);
    jar.saveFromResponse(Uri.parse('https://127.0.0.1/'), [
      Cookie('ip_domain', '1')..domain = '127.0.0.1',
      Cookie('ip_host_only', '1'),
    ]);

    expect(
      jar
          .loadForRequest(Uri.parse('https://victim.co.uk/'))
          .map((c) => c.name),
      isNot(contains('super_uk')),
    );
    expect(
      jar
          .loadForRequest(Uri.parse('https://evil.co.uk/'))
          .map((c) => c.name),
      contains('valid_uk'),
    );
    expect(
      jar
          .loadForRequest(Uri.parse('https://victim.github.io/'))
          .map((c) => c.name),
      isNot(contains('super_gh')),
    );
    expect(
      jar
          .loadForRequest(Uri.parse('https://evil.github.io/'))
          .map((c) => c.name),
      contains('valid_gh'),
    );
    final ipCookies = jar
        .loadForRequest(Uri.parse('https://127.0.0.1/'))
        .map((c) => c.name)
        .toList();
    expect(ipCookies, isNot(contains('ip_domain')));
    expect(ipCookies, contains('ip_host_only'));

    jar.dispose();
    await directory.delete(recursive: true);
  });

  test('delete matches cookie path including root slash', () async {
    final directory = await Directory.systemTemp.createTemp(
      'venera-cookie-delete-',
    );
    final jar = CookieJarSql('${directory.path}/cookies.db');
    try {
      jar.saveFromResponse(Uri.parse('https://example.com/'), [
        Cookie('root', '1')..path = '/',
        Cookie('nested', '1')..path = '/foo',
      ]);
      jar.delete(Uri.parse('https://example.com/foo/bar'), 'root');
      expect(
        jar
            .loadForRequest(Uri.parse('https://example.com/foo/bar'))
            .map((cookie) => cookie.name),
        isNot(contains('root')),
      );
      expect(
        jar
            .loadForRequest(Uri.parse('https://example.com/foo'))
            .map((cookie) => cookie.name),
        contains('nested'),
      );
      jar.delete(Uri.parse('https://example.com/foo'), 'nested');
      expect(
        jar
            .loadForRequest(Uri.parse('https://example.com/foo'))
            .map((cookie) => cookie.name),
        isNot(contains('nested')),
      );
    } finally {
      jar.dispose();
      await directory.delete(recursive: true);
    }
  });
}
