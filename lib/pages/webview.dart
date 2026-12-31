import 'dart:async';
import 'dart:convert';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kDebugMode, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/network/proxy.dart';
import 'package:venera/utils/ext.dart';
import 'package:venera/utils/translations.dart';

import 'dart:io' as io;

export 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show WebUri, URLRequest;

@visibleForTesting
bool isAllowedExternalWebviewUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

@visibleForTesting
String stripSurroundingQuotes(String value) {
  if (value.length >= 2 &&
      ((value.startsWith("'") && value.endsWith("'")) ||
          (value.startsWith('"') && value.endsWith('"')))) {
    return value.substring(1, value.length - 1);
  }
  return value;
}

@visibleForTesting
String normalizeWebviewCookieUrl(String url) {
  var normalized = url.trim();
  while (normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized;
}

extension WebviewExtension on InAppWebViewController {
  Future<List<io.Cookie>?> getCookies(String url) async {
    final normalized = normalizeWebviewCookieUrl(url);
    if (normalized.isEmpty) {
      return [];
    }
    CookieManager cookieManager = CookieManager.instance(
      webViewEnvironment: AppWebview.webViewEnvironment,
    );
    final cookies = await cookieManager.getCookies(
      url: WebUri(normalized),
      webViewController: this,
    );
    var res = <io.Cookie>[];
    for (var cookie in cookies) {
      var c = io.Cookie(cookie.name, cookie.value);
      c.domain = cookie.domain;
      res.add(c);
    }
    return res;
  }

  Future<String?> getUA() async {
    var res = await evaluateJavascript(source: "navigator.userAgent");
    if (res is String) {
      return stripSurroundingQuotes(res);
    }
    return null;
  }
}

class AppWebview extends StatefulWidget {
  const AppWebview({
    required this.initialUrl,
    this.onTitleChange,
    this.onNavigation,
    this.singlePage = false,
    this.onStarted,
    this.onLoadStop,
    super.key,
  });

  final String initialUrl;

  final void Function(String title, InAppWebViewController controller)?
  onTitleChange;

  final bool Function(String url, InAppWebViewController controller)?
  onNavigation;

  final void Function(InAppWebViewController controller)? onStarted;

  final void Function(InAppWebViewController controller)? onLoadStop;

  final bool singlePage;

  static WebViewEnvironment? webViewEnvironment;
  static Future<WebViewEnvironment>? _windowsEnvironmentFuture;
  static int _androidOpenCount = 0;

  @override
  State<AppWebview> createState() => _AppWebviewState();
}

class _AppWebviewState extends State<AppWebview> {
  InAppWebViewController? controller;

  String title = "Webview";

  double _progress = 0;

  late var future = _createWebviewEnvironment();

  Future<bool> _createWebviewEnvironment() async {
    var proxy = appdata.settings['proxy']?.toString() ?? 'system';
    // WebViewFeature and ProxyController are Android-only plugin APIs.
    // WKWebView uses the platform network configuration on iOS/macOS.
    if (defaultTargetPlatform == TargetPlatform.android &&
        await WebViewFeature.isFeatureSupported(
          WebViewFeature.PROXY_OVERRIDE,
        )) {
      final proxyController = ProxyController.instance();
      await proxyController.clearProxyOverride();
      if (proxy != "system" && proxy != "direct") {
        final proxyUrl = proxy.contains("://") ? proxy : "http://$proxy";
        final uri = Uri.tryParse(proxyUrl);
        if (uri != null && uri.host.isNotEmpty && uri.port > 0) {
          try {
            await proxyController.setProxyOverride(
              settings: ProxySettings(proxyRules: [ProxyRule(url: proxyUrl)]),
            );
          } catch (e, s) {
            Log.error("WebView", "Invalid proxy configuration", s);
          }
        }
      }
    }
    if (!App.isWindows) {
      return true;
    }
    await _ensureWindowsWebViewEnvironment();
    return true;
  }

  static Future<WebViewEnvironment> _ensureWindowsWebViewEnvironment() {
    final existing = AppWebview.webViewEnvironment;
    if (existing != null) {
      return Future.value(existing);
    }
    return AppWebview._windowsEnvironmentFuture ??= () async {
      try {
        final created = await WebViewEnvironment.create(
          settings: WebViewEnvironmentSettings(
            userDataFolder: "${App.dataPath}\\webview",
          ),
        );
        AppWebview.webViewEnvironment = created;
        return created;
      } catch (_) {
        AppWebview._windowsEnvironmentFuture = null;
        rethrow;
      }
    }();
  }

  static Future<void> _restoreAndroidProxyOverride() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (!await WebViewFeature.isFeatureSupported(
      WebViewFeature.PROXY_OVERRIDE,
    )) {
      return;
    }
    try {
      await ProxyController.instance().clearProxyOverride();
    } catch (e, s) {
      Log.error("WebView", "Failed to restore proxy override", s);
    }
  }

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform == TargetPlatform.android) {
      AppWebview._androidOpenCount++;
    }
  }

  @override
  void dispose() {
    if (defaultTargetPlatform == TargetPlatform.android) {
      AppWebview._androidOpenCount--;
      if (AppWebview._androidOpenCount <= 0) {
        AppWebview._androidOpenCount = 0;
        unawaited(_restoreAndroidProxyOverride());
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final actions = [
      Tooltip(
        message: "More",
        child: IconButton(
          icon: const Icon(Icons.more_horiz),
          onPressed: () {
            showMenuX(context, Offset(context.width, context.padding.top), [
              MenuEntry(
                icon: Icons.open_in_browser,
                text: "Open in browser".tl,
                onClick: () async {
                  final currentUrl = await controller?.getUrl();
                  if (currentUrl == null) return;
                  final url = currentUrl.toString();
                  if (!isAllowedExternalWebviewUrl(url)) return;
                  await launchUrlString(url);
                },
              ),
              MenuEntry(
                icon: Icons.copy,
                text: "Copy link".tl,
                onClick: () async {
                  final currentUrl = await controller?.getUrl();
                  if (currentUrl == null) return;
                  await Clipboard.setData(
                    ClipboardData(text: currentUrl.toString()),
                  );
                },
              ),
              MenuEntry(
                icon: Icons.refresh,
                text: "Reload".tl,
                onClick: () => controller?.reload(),
              ),
            ]);
          },
        ),
      ),
    ];

    Widget body = FutureBuilder(
      future: future,
      builder: (context, e) {
        if (e.error != null) {
          return Center(child: Text("Error: ${e.error}"));
        }
        if (!e.hasData) {
          return const SizedBox();
        }
        return createWebviewWithEnvironment(AppWebview.webViewEnvironment);
      },
    );

    body = Stack(
      children: [
        Positioned.fill(child: body),
        if (_progress < 1.0)
          const Positioned.fill(
            child: Center(child: CircularProgressIndicator()),
          ),
      ],
    );

    return Scaffold(
      appBar: Appbar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: actions,
      ),
      body: body,
    );
  }

  Widget createWebviewWithEnvironment(WebViewEnvironment? e) {
    return InAppWebView(
      webViewEnvironment: e,
      initialSettings: InAppWebViewSettings(isInspectable: kDebugMode),
      initialUrlRequest: URLRequest(url: WebUri(widget.initialUrl)),
      onTitleChanged: (c, t) {
        if (mounted) {
          setState(() {
            title = t ?? "Webview";
          });
        }
        widget.onTitleChange?.call(title, controller ?? c);
      },
      shouldOverrideUrlLoading: (c, r) async {
        var res =
            widget.onNavigation?.call(r.request.url?.toString() ?? "", c) ??
            false;
        if (res) {
          return NavigationActionPolicy.CANCEL;
        } else {
          return NavigationActionPolicy.ALLOW;
        }
      },
      onWebViewCreated: (c) {
        controller = c;
        widget.onStarted?.call(c);
      },
      onLoadStop: (c, r) {
        widget.onLoadStop?.call(c);
      },
      onProgressChanged: (c, p) {
        if (mounted) {
          setState(() {
            _progress = p / 100;
          });
        }
      },
    );
  }
}

class DesktopWebview {
  static Future<bool> isAvailable() => WebviewWindow.isWebviewAvailable();

  final String initialUrl;

  final void Function(String title, DesktopWebview controller)? onTitleChange;

  final void Function(String url, DesktopWebview webview)? onNavigation;

  final void Function(DesktopWebview controller)? onStarted;

  final void Function()? onClose;

  DesktopWebview({
    required this.initialUrl,
    this.onTitleChange,
    this.onNavigation,
    this.onStarted,
    this.onClose,
  });

  Webview? _webview;

  bool _closed = false;

  String? _ua;

  String? title;

  void onMessage(String message) {
    final trimmed = message.trim();
    if (trimmed.isEmpty) return;
    final Object? json;
    try {
      json = jsonDecode(trimmed);
    } catch (_) {
      return;
    }
    if (json is Map && json["id"] == "document_created") {
      final data = json["data"];
      if (data is! Map) return;
      final nextTitle = data["title"]?.toString();
      title = nextTitle;
      _ua = data["ua"]?.toString();
      if (nextTitle != null) {
        onTitleChange?.call(nextTitle, this);
      }
    }
  }

  String? get userAgent => _ua;

  Timer? timer;

  void _runTimer() {
    timer ??= Timer.periodic(const Duration(seconds: 2), (t) async {
      const js = '''
        function collect() {
          if(document.readyState === 'loading') {
            return '';
          }
          let data = {
            id: "document_created",
            data: {
              title: document.title,
              url: location.href,
              ua: navigator.userAgent
            }
          };
          return data;
        }
        collect();
      ''';
      if (_closed || _webview == null) return;
      final res = await evaluateJavascript(js);
      if (_closed || res == null || res.isEmpty) return;
      onMessage(res);
    });
  }

  void open() async {
    _closed = false;
    final webview = await WebviewWindow.create(
      configuration: CreateConfiguration(
        useWindowPositionAndSize: true,
        userDataFolderWindows: "${App.dataPath}\\webview",
        title: "webview",
        proxy: await getProxy(),
      ),
    );
    if (_closed) {
      webview.close();
      return;
    }
    _webview = webview;
    webview.addOnWebMessageReceivedCallback(onMessage);
    webview.setOnNavigation((s) {
      s = stripSurroundingQuotes(s);
      return onNavigation?.call(s, this);
    });
    webview.launch(initialUrl, triggerOnUrlRequestEvent: false);
    _runTimer();
    webview.onClose.then((value) {
      _closed = true;
      _webview = null;
      timer?.cancel();
      timer = null;
      onClose?.call();
    });
    Future.delayed(const Duration(milliseconds: 200), () {
      if (_closed || _webview == null) return;
      onStarted?.call(this);
    });
  }

  Future<String?> evaluateJavascript(String source) async {
    final webview = _webview;
    if (_closed || webview == null) return null;
    return webview.evaluateJavaScript(source);
  }

  Future<Map<String, String>> getCookies(String url) async {
    final webview = _webview;
    if (_closed || webview == null) return {};
    var allCookies = await webview.getAllCookies();
    var res = <String, String>{};
    for (var c in allCookies) {
      if (_cookieMatch(url, c.domain)) {
        res[_removeCode0(c.name)] = _removeCode0(c.value);
      }
    }
    return res;
  }

  String _removeCode0(String s) {
    var codeUints = List<int>.from(s.codeUnits);
    codeUints.removeWhere((e) => e == 0);
    return String.fromCharCodes(codeUints);
  }

  bool _cookieMatch(String url, String domain) {
    domain = _removeCode0(domain);
    var host = Uri.parse(url).host;
    var acceptedHost = _getAcceptedDomains(host);
    return acceptedHost.contains(domain.removeAllBlank);
  }

  List<String> _getAcceptedDomains(String host) {
    var acceptedDomains = <String>[host];
    var hostParts = host.split(".");
    for (var i = 0; i < hostParts.length - 1; i++) {
      acceptedDomains.add(".${hostParts.sublist(i).join(".")}");
    }
    return acceptedDomains;
  }

  void close() {
    _closed = true;
    timer?.cancel();
    timer = null;
    final webview = _webview;
    _webview = null;
    webview?.close();
  }
}
