import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:venera/foundation/history.dart';

import 'appdata.dart';
import 'favorites.dart';
import 'local.dart';
import 'read_later.dart';
import 'reading_statistics.dart';

export "widget_utils.dart";
export "context.dart";

class _App {
  final version = "2.9.3-MT";

  bool get isAndroid => Platform.isAndroid;

  bool get isIOS => Platform.isIOS;

  bool get isWindows => Platform.isWindows;

  bool get isLinux => Platform.isLinux;

  bool get isMacOS => Platform.isMacOS;

  bool get isDesktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  bool get isMobile => Platform.isAndroid || Platform.isIOS;

  // Whether the app has been initialized.
  // If current Isolate is main Isolate, this value is always true.
  bool isInitialized = false;

  Locale get locale {
    Locale deviceLocale = PlatformDispatcher.instance.locale;
    if (deviceLocale.languageCode == "zh" &&
        deviceLocale.scriptCode == "Hant") {
      deviceLocale = const Locale("zh", "TW");
    }
    if (appdata.settings['language'] != 'system') {
      final parsed = _localeFromLanguageTag(appdata.settings['language']);
      if (parsed != null) {
        return parsed;
      }
    }
    return deviceLocale;
  }

  /// Parse a language tag without assuming a country subtag is present.
  /// Known tags match [main.dart]; other tags keep a country code when given.
  static Locale? _localeFromLanguageTag(Object? language) {
    if (language is! String || language.isEmpty || language == 'system') {
      return null;
    }
    return switch (language) {
      'zh-CN' => const Locale('zh', 'CN'),
      'zh-TW' => const Locale('zh', 'TW'),
      'en-US' => const Locale('en', 'US'),
      _ => () {
        final parts = language
            .split('-')
            .where((part) => part.isNotEmpty)
            .toList();
        if (parts.isEmpty) {
          return null;
        }
        if (parts.length == 1) {
          return Locale(parts.first);
        }
        return Locale(parts.first, parts[1]);
      }(),
    };
  }

  late String dataPath;
  late String cachePath;
  String? externalStoragePath;

  final rootNavigatorKey = GlobalKey<NavigatorState>();

  GlobalKey<NavigatorState>? mainNavigatorKey;

  BuildContext get rootContext => rootNavigatorKey.currentContext!;

  final Appdata data = appdata;

  final HistoryManager history = HistoryManager();

  final LocalFavoritesManager favorites = LocalFavoritesManager();

  final LocalManager local = LocalManager();

  final ReadLaterManager readLater = ReadLaterManager();

  final ReadingStatisticsManager readingStatistics = ReadingStatisticsManager();

  void rootPop() {
    rootNavigatorKey.currentState?.maybePop();
  }

  void pop() {
    if (rootNavigatorKey.currentState?.canPop() ?? false) {
      rootNavigatorKey.currentState?.pop();
    } else if (mainNavigatorKey?.currentState?.canPop() ?? false) {
      mainNavigatorKey?.currentState?.pop();
    }
  }

  Future<void> init() async {
    cachePath = (await getApplicationCacheDirectory()).path;
    dataPath = (await getApplicationSupportDirectory()).path;
    if (isAndroid) {
      externalStoragePath = (await getExternalStorageDirectory())!.path;
    }
    isInitialized = true;
  }

  Future<void> initComponents() async {
    // Keep core storage initialization ordered so a failed component cannot
    // race a retry while the other database handles are still opening.
    await data.init();
    await history.init();
    await favorites.init();
    await local.init();
    await readLater.init();
    await readingStatistics.init();
  }

  void closeComponents() {
    readingStatistics.close();
    readLater.close();
    local.close();
    favorites.close();
    history.close();
  }

  Function? _forceRebuildHandler;

  void registerForceRebuild(Function handler) {
    _forceRebuildHandler = handler;
  }

  void forceRebuild() {
    _forceRebuildHandler?.call();
  }
}

// ignore: non_constant_identifier_names
final App = _App();
