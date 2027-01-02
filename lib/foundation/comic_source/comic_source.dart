library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/pages/category_comics_page.dart';
import 'package:venera/pages/search_result_page.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/ext.dart';
import 'package:venera/utils/init.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/translations.dart';

import '../js_engine.dart';
import '../log.dart';
import 'secure_credential_store.dart';
import 'source_library.dart';

export 'secure_credential_store.dart';

part 'category.dart';

part 'favorites.dart';

part 'parser.dart';

part 'models.dart';

part 'types.dart';

enum _ComicSourceInitializationState { ready, initializing, error }

const String unknownComicSourceKeyPrefix = 'Unknown:';

bool isUnknownSourceKey(String sourceKey) =>
    sourceKey.startsWith(unknownComicSourceKeyPrefix);

/// Parses a comic's [sourceKey] into a [ComicType], preserving the original
/// numeric type from `"Unknown:<int>"` placeholders produced before comic
/// sources finish loading.
ComicType comicTypeFromSourceKey(String sourceKey) {
  if (sourceKey == 'local') {
    return ComicType.local;
  }
  if (isUnknownSourceKey(sourceKey)) {
    final parsed = int.tryParse(
      sourceKey.substring(unknownComicSourceKeyPrefix.length),
    );
    if (parsed != null) {
      return ComicType(parsed);
    }
  }
  return ComicType.fromKey(sourceKey);
}

/// Resolves the canonical source key for [type], preferring the currently
/// loaded [ComicSource.key], then a non-placeholder [fallbackSourceKey], and
/// finally `"Unknown:<value>"`.
String resolveSourceKeyForComicType(
  ComicType type, {
  String? fallbackSourceKey,
}) {
  if (type == ComicType.local) {
    return 'local';
  }
  final loadedKey = type.comicSource?.key;
  if (loadedKey != null && loadedKey.isNotEmpty) {
    return loadedKey;
  }
  if (fallbackSourceKey != null &&
      fallbackSourceKey.isNotEmpty &&
      !isUnknownSourceKey(fallbackSourceKey)) {
    return fallbackSourceKey;
  }
  return type.sourceKey;
}

class ComicSourceManager with ChangeNotifier, Init {
  final List<ComicSource> _sources = [];
  _ComicSourceInitializationState _initializationState =
      _ComicSourceInitializationState.ready;

  static ComicSourceManager? _instance;

  ComicSourceManager._create();

  factory ComicSourceManager() => _instance ??= ComicSourceManager._create();

  bool get isReady =>
      _initializationState == _ComicSourceInitializationState.ready;

  bool get isInitializing =>
      _initializationState == _ComicSourceInitializationState.initializing;

  bool get hasInitializationError =>
      _initializationState == _ComicSourceInitializationState.error;

  /// Best-effort hint from persisted settings before JS sources finish loading.
  bool get hasConfiguredSources {
    bool nonEmptyList(Object? value) => value is List && value.isNotEmpty;
    return nonEmptyList(appdata.settings['comicSourceOrder']) ||
        nonEmptyList(appdata.settings['searchSources']) ||
        nonEmptyList(appdata.settings['categories']) ||
        nonEmptyList(appdata.settings['explore_pages']);
  }

  void markInitializing() {
    final changed =
        _initializationState != _ComicSourceInitializationState.initializing;
    _initializationState = _ComicSourceInitializationState.initializing;
    if (changed) {
      notifyListeners();
    }
  }

  void markInitialized() {
    _initializationState = _ComicSourceInitializationState.ready;
    notifyListeners();
  }

  void markInitializationFailed() {
    _initializationState = _ComicSourceInitializationState.error;
    notifyListeners();
  }

  @visibleForTesting
  void resetInitializationStateForTesting({
    bool isInitializing = false,
    bool hasInitializationError = false,
  }) {
    assert(!(isInitializing && hasInitializationError));
    if (isInitializing) {
      _initializationState = _ComicSourceInitializationState.initializing;
    } else if (hasInitializationError) {
      _initializationState = _ComicSourceInitializationState.error;
    } else {
      _initializationState = _ComicSourceInitializationState.ready;
    }
    notifyListeners();
  }

  List<ComicSource> all() => List.from(_sources);

  ComicSource? find(String key) =>
      _sources.firstWhereOrNull((element) => element.key == key);

  ComicSource? fromIntKey(int key) =>
      _sources.firstWhereOrNull((element) => element.key.hashCode == key);

  Future<void> _loadQueue = Future<void>.value();
  Set<String>? _removedKeysDuringLoad;

  Future<T> _enqueueLoad<T>(Future<T> Function() action) {
    final previous = _loadQueue;
    final gate = Completer<void>();
    _loadQueue = gate.future;
    return previous.catchError((_) {}).then((_) => action()).whenComplete(() {
      if (!gate.isCompleted) {
        gate.complete();
      }
    });
  }

  void _disposeLoadedSources({Set<ComicSource>? only}) {
    if (only == null) {
      for (final source in _sources) {
        disposeComicSourceRuntime(source);
      }
      _sources.clear();
      return;
    }
    final remaining = <ComicSource>[];
    for (final source in _sources) {
      if (only.contains(source)) {
        disposeComicSourceRuntime(source);
      } else {
        remaining.add(source);
      }
    }
    _sources
      ..clear()
      ..addAll(remaining);
  }

  void _addLoadedSource(ComicSource source) {
    if (_removedKeysDuringLoad?.contains(source.key) == true ||
        find(source.key) != null) {
      disposeComicSourceRuntime(source);
      return;
    }
    _sources.add(source);
  }

  @override
  Future<void> ensureInit() => _enqueueLoad(super.ensureInit);

  Future<T> _withRemovedKeyTracker<T>(
    Future<T> Function(Set<String> removedKeys) action,
  ) async {
    final removedKeys = <String>{};
    _removedKeysDuringLoad = removedKeys;
    try {
      return await action(removedKeys);
    } finally {
      if (identical(_removedKeysDuringLoad, removedKeys)) {
        _removedKeysDuringLoad = null;
      }
    }
  }

  @override
  @protected
  Future<void> doInit() =>
      _withRemovedKeyTracker((_) => _loadSources(clearExisting: true));

  Future<void> _loadSources({required bool clearExisting}) async {
    ComicSourceLibraryManager.migrateLegacy();
    if (clearExisting) {
      _disposeLoadedSources();
    }
    final path = "${App.dataPath}/comic_source";
    if (!(await Directory(path).exists())) {
      await Directory(path).create(recursive: true);
      return;
    }
    await JsEngine().ensureInit();
    await for (var entity in Directory(path).list()) {
      if (entity is File && entity.path.endsWith(".js")) {
        try {
          var source = await ComicSourceParser().parse(
            await entity.readAsString(),
            entity.absolute.path,
          );
          _addLoadedSource(source);
        } catch (e, s) {
          Log.error("ComicSource", "$e\n$s");
        }
      }
    }
    _sortSourcesByPreference();
  }

  void _sortSourcesByPreference() {
    final raw = appdata.settings['comicSourceOrder'];
    if (raw is! List) return;
    final order = raw.whereType<String>().toList();
    final positions = <String, int>{
      for (var i = 0; i < order.length; i++) order[i]: i,
    };
    _sources.sort((a, b) {
      final ai = positions[a.key];
      final bi = positions[b.key];
      if (ai == null && bi == null) {
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      }
      if (ai == null) return 1;
      if (bi == null) return -1;
      return ai.compareTo(bi);
    });
  }

  Future<void> reorder(String key, int newIndex) async {
    final keys = _sources.map((source) => source.key).toList();
    final oldIndex = keys.indexOf(key);
    if (oldIndex < 0) return;
    keys.removeAt(oldIndex);
    if (newIndex > keys.length) newIndex = keys.length;
    keys.insert(newIndex, key);
    await setOrder(keys);
  }

  Future<void> sortByName() async {
    final keys = _sources.map((source) => source.key).toList();
    keys.sort((a, b) {
      final left = find(a)?.name.toLowerCase() ?? a;
      final right = find(b)?.name.toLowerCase() ?? b;
      return left.compareTo(right);
    });
    await setOrder(keys);
  }

  Future<void> setOrder(List<String> keys) async {
    appdata.settings['comicSourceOrder'] = List<String>.from(keys);
    await appdata.saveData();
    _sortSourcesByPreference();
    notifyListeners();
  }

  Future reload({bool sync = false}) async {
    var mutated = false;
    try {
      await _enqueueLoad(
        () => _withRemovedKeyTracker((_) async {
          final sourcesBeforeAwait = Set<ComicSource>.identity()
            ..addAll(_sources);
          await JsEngine().ensureInit();
          _disposeLoadedSources(only: sourcesBeforeAwait);
          mutated = true;
          final addedDuringAwait = _sources
              .where((source) => !sourcesBeforeAwait.contains(source))
              .map((source) => source.key)
              .toList();
          if (addedDuringAwait.isEmpty) {
            JsEngine().runCode("ComicSource.sources = {};");
          } else {
            final keepJson = jsonEncode(addedDuringAwait);
            JsEngine().runCode(
              "(() => { const keep = new Set($keepJson); for (const k of Object.keys(ComicSource.sources || {})) { if (!keep.has(k)) delete ComicSource.sources[k]; } })();",
            );
          }
          await _loadSources(clearExisting: false);
          completeInit();
          if (_initializationState == _ComicSourceInitializationState.error) {
            _initializationState = _ComicSourceInitializationState.ready;
          }
        }),
      );
    } finally {
      if (mutated) {
        notifyListeners();
      }
    }
    if (sync) {
      DataSync.instance?.onDataChanged();
    }
  }

  void add(
    ComicSource source, {
    String? originLibraryId,
    String? sourceFileName,
  }) {
    _removedKeysDuringLoad?.remove(source.key);
    final existingIndex = _sources.indexWhere(
      (element) => element.key == source.key,
    );
    if (existingIndex >= 0) {
      final previous = _sources[existingIndex];
      _sources[existingIndex] = source;
      if (!identical(previous, source)) {
        disposeComicSourceRuntime(previous);
      }
    } else {
      _sources.add(source);
    }
    if (originLibraryId != null) {
      ComicSourceLibraryManager.recordOrigin(
        source.key,
        originLibraryId,
        sourceFileName: sourceFileName,
      );
    }
    notifyListeners();
    DataSync.instance?.onDataChanged();
  }

  void remove(String key) {
    _removedKeysDuringLoad?.add(key);
    final removed = _sources.where((element) => element.key == key).toList();
    _sources.removeWhere((element) => element.key == key);
    for (final source in removed) {
      disposeComicSourceRuntime(source);
    }
    _updateUrls.remove(key);
    ComicSourceLibraryManager.clearProvenance(key);
    notifyListeners();
    DataSync.instance?.onDataChanged();
  }

  bool get isEmpty => _sources.isEmpty;

  /// Key is the source key, value is the version.
  final _availableUpdates = <String, String>{};

  final _updateStates = <String, ComicSourceUpdateState>{};
  final _activeUpdates = <String>{};
  final _cancelRequestedUpdates = <String>{};
  final _updateUrls = <String, String>{};

  Map<String, ComicSourceUpdateState> get updateStates =>
      Map.unmodifiable(_updateStates);

  void setUpdateState(String key, ComicSourceUpdateState state) {
    _updateStates[key] = state;
    notifyListeners();
  }

  bool tryStartUpdate(String key) {
    if (!_activeUpdates.add(key)) {
      return false;
    }
    _cancelRequestedUpdates.remove(key);
    _updateStates[key] = ComicSourceUpdateState.waiting;
    notifyListeners();
    return true;
  }

  void cancelUpdate(String key) {
    if (_activeUpdates.contains(key)) {
      _cancelRequestedUpdates.add(key);
      notifyListeners();
    }
  }

  bool isUpdateCancelled(String key) => _cancelRequestedUpdates.contains(key);

  void finishUpdate(String key) {
    _activeUpdates.remove(key);
    _cancelRequestedUpdates.remove(key);
    _updateStates.remove(key);
    notifyListeners();
  }

  void clearUpdateState(String key) {
    if (_updateStates.remove(key) != null) {
      notifyListeners();
    }
  }

  void replace(ComicSource source) {
    _removedKeysDuringLoad?.remove(source.key);
    final index = _sources.indexWhere((element) => element.key == source.key);
    if (index < 0) {
      _sources.add(source);
    } else {
      final previous = _sources[index];
      _sources[index] = source;
      if (!identical(previous, source)) {
        disposeComicSourceRuntime(previous);
      }
    }
    notifyListeners();
    DataSync.instance?.onDataChanged();
  }

  void setUpdateUrl(String key, String url) {
    _updateUrls[key] = url;
  }

  void clearUpdateCandidates() {
    _updateUrls.clear();
    setAvailableUpdates({});
  }

  String? updateUrlFor(String key) => _updateUrls[key];

  SourceProvenance? provenanceFor(String key) =>
      ComicSourceLibraryManager.provenanceFor(key);

  void updateProvenance(String key, SourceProvenance provenance) {
    ComicSourceLibraryManager.setProvenance(key, provenance);
    notifyListeners();
  }

  void updateAvailableUpdates(Map<String, String> updates) {
    _availableUpdates.addAll(updates);
    notifyListeners();
  }

  void setAvailableUpdates(Map<String, String> updates) {
    _availableUpdates
      ..clear()
      ..addAll(updates);
    notifyListeners();
  }

  void removeAvailableUpdate(String key) {
    if (_availableUpdates.remove(key) != null) {
      notifyListeners();
    }
  }

  Map<String, String> get availableUpdates => Map.from(_availableUpdates);

  void notifyStateChange() {
    notifyListeners();
  }
}

enum ComicSourceUpdateState {
  waiting,
  downloading,
  parsing,
  writing,
  success,
  failed,
  canceled,
}

class ComicSource {
  static List<ComicSource> all() => ComicSourceManager().all();

  static ComicSource? find(String key) => ComicSourceManager().find(key);

  static ComicSource? fromIntKey(int key) =>
      ComicSourceManager().fromIntKey(key);

  static bool get isEmpty => ComicSourceManager().isEmpty;

  /// Name of this source.
  final String name;

  /// Identifier of this source.
  final String key;

  /// Same persisted mapping as [ComicType.fromKey].
  int get intKey {
    return key.hashCode;
  }

  /// Account config.
  final AccountConfig? account;

  /// Category data used to build a static category tags page.
  final CategoryData? categoryData;

  /// Category comics data used to build a comics page with a category tag.
  final CategoryComicsData? categoryComicsData;

  /// Favorite data used to build favorite page.
  final FavoriteData? favoriteData;

  /// Explore pages.
  final List<ExplorePageData> explorePages;

  /// Search page.
  final SearchPageData? searchPageData;

  /// Load comic info.
  final LoadComicFunc? loadComicInfo;

  final ComicThumbnailLoader? loadComicThumbnail;

  /// Load comic pages.
  final LoadComicPagesFunc? loadComicPages;

  final GetImageLoadingConfigFunc? getImageLoadingConfig;

  final Map<String, dynamic> Function(String imageKey)?
  getThumbnailLoadingConfig;

  var data = <String, dynamic>{};

  bool _hasSecureCredentials = false;

  bool get hasSecureCredentials => _hasSecureCredentials;

  void markHasSecureCredentials(bool value) {
    _hasSecureCredentials = value;
  }

  bool get isLogged => data["account"] != null || _hasSecureCredentials;

  static String stripCredentialsFromSourceDataJson(String raw) =>
      SecureCredentialStore.stripCredentialsFromSourceDataJson(raw);

  final String filePath;

  final String url;

  final String version;

  final CommentsLoader? commentsLoader;

  final SendCommentFunc? sendCommentFunc;

  final ChapterCommentsLoader? chapterCommentsLoader;

  final SendChapterCommentFunc? sendChapterCommentFunc;

  final RegExp? idMatcher;

  final LikeOrUnlikeComicFunc? likeOrUnlikeComic;

  final VoteCommentFunc? voteCommentFunc;

  final LikeCommentFunc? likeCommentFunc;

  final Map<String, Map<String, dynamic>>? settings;

  final Map<String, Map<String, String>>? translations;

  final HandleClickTagEvent? handleClickTagEvent;

  /// Callback when a tag suggestion is selected in search.
  final TagSuggestionSelectFunc? onTagSuggestionSelected;

  final LinkHandler? linkHandler;

  final bool enableTagsSuggestions;

  final bool enableTagsTranslate;

  final StarRatingFunc? starRatingFunc;

  final ArchiveDownloader? archiveDownloader;

  // Reloaded source instances share the same file and temporary filenames.
  // Serialize reads and writes by path, and let a failed save release the queue.
  static final _dataFileOperations = <String, Future<void>>{};

  Future<void> _withDataFile(Future<void> Function(File) operation) {
    final file = File("${App.dataPath}/comic_source/$key.data");
    final previous = _dataFileOperations[file.path] ?? Future<void>.value();
    final result = previous.then((_) => operation(file));
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _dataFileOperations[file.path] = settled;
    unawaited(
      settled.then((_) {
        if (identical(_dataFileOperations[file.path], settled)) {
          _dataFileOperations.remove(file.path);
        }
      }),
    );
    return result;
  }

  Future<bool> _writeDataFileAtomically(File file, String content) async {
    // Compare with committed data, including after reload or a failed write.
    // Repeated cookie/token saves must not trigger another full backup.
    if (await file.exists() && await file.readAsString() == content) {
      return false;
    }
    var tempFile = File("${file.path}.tmp");
    var backupFile = File("${file.path}.bak");
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    await tempFile.writeAsString(content, flush: true);
    await backupFile.deleteIgnoreError();
    if (await file.exists()) {
      // Backup export reads from another isolate. Keep the committed path
      // present until the adjacent temporary file atomically replaces it.
      await file.copy(backupFile.path);
    }
    try {
      await tempFile.rename(file.path);
      await backupFile.deleteIgnoreError();
    } catch (_) {
      if (!await file.exists() && await backupFile.exists()) {
        await backupFile.rename(file.path);
      }
      rethrow;
    }
    return true;
  }

  Future<void> loadData() => _withDataFile((file) async {
    if (await file.exists()) {
      try {
        var content = await file.readAsString();
        if (content.trim().isEmpty) {
          Log.warning(
            "ComicSource",
            "Ignore empty data file for $key: ${file.path}",
          );
          return;
        }
        var decoded = jsonDecode(content);
        if (decoded is! Map) {
          Log.warning(
            "ComicSource",
            "Ignore invalid data file for $key: expected Map, got ${decoded.runtimeType}",
          );
          return;
        }
        data = Map<String, dynamic>.from(decoded);
        if (SecureCredentialStore.isCredentialList(data['account'])) {
          final legacy = data['account'] as List;
          final migrated = await SecureCredentialStore.instance
              .saveAccountCredentials(
                key,
                legacy[0] as String,
                legacy[1] as String,
              );
          if (migrated) {
            _hasSecureCredentials = true;
            data.remove('account');
            await _writeDataFileAtomically(file, jsonEncode(data));
          }
        }
      } catch (e, s) {
        Log.error(
          "ComicSource",
          "Failed to load data for $key from ${file.path}\n$e\n$s",
        );
      }
    }
  });

  Future<void> saveData() => _saveData(sync: true);

  Future<void> saveDataWithoutSync() => _saveData(sync: false);

  Future<void> _saveData({required bool sync}) async {
    // Capture this request before waiting: callers may mutate nested values
    // while another save is in flight.
    final rawAccount = data['account'];
    final hasLegacyCreds = SecureCredentialStore.isCredentialList(rawAccount);
    final List<String>? creds = hasLegacyCreds
        ? <String>[(rawAccount as List)[0] as String, rawAccount[1] as String]
        : null;
    final clearedAccount =
        data.containsKey('account') && data['account'] == null;
    final content = jsonEncode(data);
    String? contentWithoutAccount;
    if (hasLegacyCreds) {
      final stripped = Map<String, dynamic>.from(data)..remove('account');
      contentWithoutAccount = jsonEncode(stripped);
    }
    await _withDataFile((file) async {
      String contentToWrite = content;
      var shouldSync = sync;
      if (creds != null) {
        final stored = await SecureCredentialStore.instance
            .saveAccountCredentials(key, creds[0], creds[1]);
        if (stored) {
          _hasSecureCredentials = true;
          if (identical(data['account'], rawAccount)) {
            data.remove('account');
          }
          contentToWrite = contentWithoutAccount!;
        } else {
          // Keyring unavailable/locked: keep legacy credentials in .data so
          // login data is not lost, and do not trigger DataSync upload.
          shouldSync = false;
        }
      } else if (clearedAccount && (_hasSecureCredentials || account != null)) {
        await SecureCredentialStore.instance.deleteAccountCredentials(key);
        _hasSecureCredentials = false;
      }
      final changed = await _writeDataFileAtomically(file, contentToWrite);
      if (changed && shouldSync) {
        DataSync().uploadData();
      }
    });
  }

  Future<bool> reLogin() async {
    var creds = await SecureCredentialStore.instance.loadAccountCredentials(
      key,
    );
    if (creds == null &&
        SecureCredentialStore.isCredentialList(data["account"])) {
      final legacy = data["account"] as List;
      creds = <String>[legacy[0] as String, legacy[1] as String];
    }
    if (creds == null) {
      return false;
    }
    var res = await account!.login!(creds[0], creds[1]);
    if (res.error) {
      Log.error("Failed to re-login", res.errorMessage ?? "Error");
    }
    return !res.error;
  }

  /// Get settings dynamically from JavaScript source.
  /// This allows sources to use getters for dynamic settings that can change at runtime.
  static Map<String, Map<String, dynamic>> mergeDynamicSettings(
    Map<String, Map<String, dynamic>>? fallback,
    Map<dynamic, dynamic> dynamicSettings,
  ) {
    final newMap = <String, Map<String, dynamic>>{};
    for (var e in dynamicSettings.entries) {
      if (e.key is! String) {
        continue;
      }
      final key = e.key as String;
      if (e.value is Map) {
        newMap[key] = <String, dynamic>{
          for (var e2 in (e.value as Map).entries)
            if (e2.key is String) e2.key as String: e2.value,
        };
        continue;
      }

      // Some sources replace a descriptor with a runtime scalar value.
      // Keep the descriptor so the setting remains editable and visible.
      final descriptor = fallback?[key];
      if (descriptor != null) {
        newMap[key] = <String, dynamic>{...descriptor, 'default': e.value};
      }
    }
    return newMap;
  }

  Map<String, Map<String, dynamic>>? getSettingsDynamic() {
    try {
      final engine = comicSourceJsEngine(this);
      if (engine == null || !engine.isRunning) {
        return settings;
      }
      var value = engine.runCode("ComicSource.sources.$key.settings");
      try {
        if (value is Map) {
          final newMap = mergeDynamicSettings(settings, value);
          for (var setting in newMap.values) {
            for (var entry in setting.entries) {
              var v = entry.value;
              if (v is JSInvokable) {
                setting[entry.key] = JSAutoFreeFunction(v);
              }
            }
          }
          return newMap;
        }
        return null;
      } finally {
        JSRef.freeRecursive(value);
      }
    } catch (e) {
      Log.error("ComicSource", "Failed to get dynamic settings: $e");
      return settings;
    }
  }

  ComicSource(
    this.name,
    this.key,
    this.account,
    this.categoryData,
    this.categoryComicsData,
    this.favoriteData,
    this.explorePages,
    this.searchPageData,
    this.settings,
    this.loadComicInfo,
    this.loadComicThumbnail,
    this.loadComicPages,
    this.getImageLoadingConfig,
    this.getThumbnailLoadingConfig,
    this.filePath,
    this.url,
    this.version,
    this.commentsLoader,
    this.sendCommentFunc,
    this.chapterCommentsLoader,
    this.sendChapterCommentFunc,
    this.likeOrUnlikeComic,
    this.voteCommentFunc,
    this.likeCommentFunc,
    this.idMatcher,
    this.translations,
    this.handleClickTagEvent,
    this.onTagSuggestionSelected,
    this.linkHandler,
    this.enableTagsSuggestions,
    this.enableTagsTranslate,
    this.starRatingFunc,
    this.archiveDownloader,
  );
}

final Expando<JsEngine> _comicSourceJsEngines = Expando<JsEngine>(
  'comic-source-js-engine',
);

JsEngine? comicSourceJsEngine(ComicSource source) =>
    _comicSourceJsEngines[source];

void attachComicSourceJsEngine(ComicSource source, JsEngine engine) {
  _comicSourceJsEngines[source] = engine;
}

void disposeComicSourceRuntime(ComicSource source) {
  final engine = _comicSourceJsEngines[source];
  _comicSourceJsEngines[source] = null;
  engine?.dispose();
}

class AccountConfig {
  final LoginFunction? login;

  final String? loginWebsite;

  final String? registerWebsite;

  final void Function() logout;

  final List<AccountInfoItem> infoItems;

  final bool Function(String url, String title)? checkLoginStatus;

  final void Function()? onLoginWithWebviewSuccess;

  final List<String>? cookieFields;

  final Future<bool> Function(List<String>)? validateCookies;

  const AccountConfig(
    this.login,
    this.loginWebsite,
    this.registerWebsite,
    this.logout,
    this.checkLoginStatus,
    this.onLoginWithWebviewSuccess,
    this.cookieFields,
    this.validateCookies,
  ) : infoItems = const [];
}

class AccountInfoItem {
  final String title;
  final String Function()? data;
  final void Function()? onTap;
  final WidgetBuilder? builder;

  AccountInfoItem({required this.title, this.data, this.onTap, this.builder});
}

class LoadImageRequest {
  String url;

  Map<String, String> headers;

  LoadImageRequest(this.url, this.headers);
}

class ExplorePageData {
  final String title;

  final ExplorePageType type;

  final ComicListBuilder? loadPage;

  final ComicListBuilderWithNext? loadNext;

  final Future<Res<List<ExplorePagePart>>> Function()? loadMultiPart;

  /// return a `List` contains `List<Comic>` or `ExplorePagePart`
  final Future<Res<List<Object>>> Function(int index)? loadMixed;

  ExplorePageData(
    this.title,
    this.type,
    this.loadPage,
    this.loadNext,
    this.loadMultiPart,
    this.loadMixed,
  );
}

class ExplorePagePart {
  final String title;

  final List<Comic> comics;

  /// If this is not null, the [ExplorePagePart] will show a button to jump to new page.
  ///
  /// Value of this field should match the following format:
  ///   - search:keyword
  ///   - category:categoryName
  ///
  /// End with `@`+`param` if the category has a parameter.
  final PageJumpTarget? viewMore;

  const ExplorePagePart(this.title, this.comics, this.viewMore);
}

enum ExplorePageType {
  multiPageComicList,
  singlePageWithMultiPart,
  mixed,
  override,
}

typedef SearchFunction = Future<Res<List<Comic>>> Function(
  String keyword,
  int page,
  List<String> searchOption,
);

typedef SearchNextFunction = Future<Res<List<Comic>>> Function(
  String keyword,
  String? next,
  List<String> searchOption,
);

class SearchPageData {
  /// If this is not null, the default value of search options will be first element.
  final List<SearchOptions>? searchOptions;

  final SearchFunction? loadPage;

  final SearchNextFunction? loadNext;

  const SearchPageData(this.searchOptions, this.loadPage, this.loadNext);
}

class SearchOptions {
  final LinkedHashMap<String, String> options;

  final String label;

  final String type;

  final String? defaultVal;

  const SearchOptions(this.options, this.label, this.type, this.defaultVal);

  String get defaultValue => defaultVal ?? options.keys.firstOrNull ?? "";
}

typedef CategoryComicsLoader = Future<Res<List<Comic>>> Function(
  String category,
  String? param,
  List<String> options,
  int page,
);

typedef CategoryOptionsLoader =
    Future<Res<List<CategoryComicsOptions>>> Function(
      String category,
      String? param,
    );

class CategoryComicsData {
  /// options
  final List<CategoryComicsOptions>? options;

  final CategoryOptionsLoader? optionsLoader;

  /// [category] is the one clicked by the user on the category page.
  ///
  /// if [BaseCategoryPart.categoryParams] is not null, [param] will be not null.
  ///
  /// [Res.subData] should be maxPage or null if there is no limit.
  final CategoryComicsLoader load;

  final RankingData? rankingData;

  const CategoryComicsData({
    this.options,
    this.optionsLoader,
    required this.load,
    this.rankingData,
  });
}

class RankingData {
  final Map<String, String> options;

  final Future<Res<List<Comic>>> Function(String option, int page)? load;

  final Future<Res<List<Comic>>> Function(String option, String? next)?
  loadWithNext;

  const RankingData(this.options, this.load, this.loadWithNext);
}

class CategoryComicsOptions {
  // The label will not be displayed if it is empty.
  final String label;

  /// Use a [LinkedHashMap] to describe an option list.
  /// key is for loading comics, value is the name displayed on screen.
  /// Default value will be the first of the Map.
  final LinkedHashMap<String, String> options;

  /// If [notShowWhen] contains category's name, the option will not be shown.
  final List<String> notShowWhen;

  final List<String>? showWhen;

  const CategoryComicsOptions(
    this.label,
    this.options,
    this.notShowWhen,
    this.showWhen,
  );
}

class LinkHandler {
  final List<String> domains;

  final String? Function(String url) linkToId;

  const LinkHandler(this.domains, this.linkToId);
}

class ArchiveDownloader {
  final Future<Res<List<ArchiveInfo>>> Function(String cid) getArchives;

  final Future<Res<String>> Function(String cid, String aid) getDownloadUrl;

  const ArchiveDownloader(this.getArchives, this.getDownloadUrl);
}
