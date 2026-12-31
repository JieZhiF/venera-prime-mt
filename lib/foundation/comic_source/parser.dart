part of 'comic_source.dart';

/// return true if ver1 > ver2
bool compareSemVer(String ver1, String ver2) {
  ver1 = ver1.replaceFirst("-", ".");
  ver2 = ver2.replaceFirst("-", ".");
  List<String> v1 = ver1.split('.');
  List<String> v2 = ver2.split('.');

  for (int i = 0; i < 3; i++) {
    int num1 = int.parse(v1[i]);
    int num2 = int.parse(v2[i]);

    if (num1 > num2) {
      return true;
    } else if (num1 < num2) {
      return false;
    }
  }

  var v14 = v1.elementAtOrNull(3);
  var v24 = v2.elementAtOrNull(3);

  if (v14 != v24) {
    if (v14 == null && v24 != "hotfix") {
      return true;
    } else if (v14 == null) {
      return false;
    }
    if (v24 == null) {
      if (v14 == "hotfix") {
        return true;
      }
      return false;
    }
    return v14.compareTo(v24) > 0;
  }

  return false;
}

class ComicSourceParseException implements Exception {
  final String message;

  ComicSourceParseException(this.message);

  @override
  String toString() {
    return message;
  }
}

class ComicSourceParser {
  /// comic source key
  String? _key;

  String? _registryKey;

  bool _retainUnregisteredSource = false;

  bool _registeredSource = false;

  static int _nextTemporaryKey = 0;

  String? _name;

  JsEngine? _engine;

  JsEngine get _js {
    final engine = _engine;
    if (engine == null) {
      throw StateError('Comic source JS runtime is not initialized');
    }
    return engine;
  }

  Future<JsEngine> _startEngine(JsIpcScope scope) async {
    final engine = JsEngine.createIsolated(scope);
    try {
      await engine.ensureInit();
      if (!engine.isRunning) {
        throw ComicSourceParseException('JS engine failed to start');
      }
      return engine;
    } catch (_) {
      engine.dispose();
      rethrow;
    }
  }

  void _disposeEngine() {
    _engine?.dispose();
    _engine = null;
  }

  void _discardJsResult(dynamic result) {
    JSRef.freeRecursive(result);
  }

  dynamic _eval(String js, [String? name]) => _js.runCode(js, name);

  void _evalDiscard(String js, [String? name]) {
    _discardJsResult(_eval(js, name));
  }

  Future<dynamic> _evalAsync(String js) async {
    return await _eval(js);
  }

  Future<void> _evalDiscardAsync(String js) async {
    _discardJsResult(await _evalAsync(js));
  }

  T _withJsValue<T>(String index, T Function(dynamic value) convert) {
    final value = _getValue(index);
    try {
      return convert(value);
    } finally {
      JSRef.freeRecursive(value);
    }
  }

  Future<T> _withAsyncJsResult<T>(
    String js,
    T Function(dynamic res) convert,
  ) async {
    final res = await _evalAsync(js);
    try {
      return convert(res);
    } finally {
      JSRef.freeRecursive(res);
    }
  }

  T _withSyncJsResult<T>(String js, T Function(dynamic res) convert) {
    final res = _eval(js);
    try {
      return convert(res);
    } finally {
      JSRef.freeRecursive(res);
    }
  }

  String? _copyJsString(dynamic value) {
    if (value == null) return null;
    return value is String ? value : value.toString();
  }

  String? _probeString(JsEngine probe, String js) {
    final value = probe.runCode(js);
    try {
      return _copyJsString(value);
    } finally {
      JSRef.freeRecursive(value);
    }
  }

  Map<String, dynamic> _retainJsConfigMap(Map res) {
    // Image configs return JS callbacks that Dart later invokes and frees.
    JSRef.dupRecursive(res);
    return Map<String, dynamic>.from(res);
  }

  String _instantiateSourceJs(String js, String className) {
    return """(() => { $js
        this['temp'] = new $className()
      }).call()
    """;
  }

  static File resolveComicSourceFile(String fileName, {String? baseDir}) {
    if (fileName.isEmpty ||
        fileName.trim().isEmpty ||
        fileName.contains('\x00') ||
        fileName.contains('/') ||
        fileName.contains('\\') ||
        fileName == '.' ||
        fileName == '..' ||
        RegExp(r'^[a-zA-Z]:').hasMatch(fileName)) {
      throw ComicSourceParseException("Invalid file name: $fileName");
    }
    if (!fileName.endsWith("js")) {
      fileName = "$fileName.js";
    }
    final rootDir = Directory(
      baseDir ?? FilePath.join(App.dataPath, "comic_source"),
    );
    final rootPath = rootDir.existsSync()
        ? rootDir.resolveSymbolicLinksSync()
        : rootDir.absolute.path;
    final sep = Platform.pathSeparator;
    final normalizedRoot = rootPath.endsWith(sep)
        ? rootPath.substring(0, rootPath.length - 1)
        : rootPath;
    final expectedPrefix = '$normalizedRoot$sep';

    File resolveAndCheck(String name) {
      final candidate = File(FilePath.join(normalizedRoot, name));
      final candidatePath = candidate.existsSync()
          ? candidate.resolveSymbolicLinksSync()
          : candidate.absolute.path;
      final parentPath = candidate.parent.existsSync()
          ? candidate.parent.resolveSymbolicLinksSync()
          : candidate.parent.absolute.path;
      if (parentPath != normalizedRoot ||
          !candidatePath.startsWith(expectedPrefix) ||
          candidatePath.substring(expectedPrefix.length) != name) {
        throw ComicSourceParseException("Invalid file name: $name");
      }
      return candidate;
    }

    var file = resolveAndCheck(fileName);
    if (file.existsSync()) {
      int i = 0;
      final stem = fileName.split('.').first;
      while (file.existsSync()) {
        file = resolveAndCheck("$stem($i).js");
        i++;
      }
    }
    return file;
  }

  Future<ComicSource> createAndParse(String js, String fileName) async {
    final file = resolveComicSourceFile(fileName);
    await file.writeAsString(js);
    try {
      return await parse(js, file.path);
    } catch (e) {
      await file.delete();
      rethrow;
    }
  }

  Future<ComicSource> parse(
    String js,
    String filePath, {
    bool allowExistingKey = false,
    bool registerSource = true,
  }) async {
    js = js.replaceAll("\r\n", "\n");
    var line1 = js
        .split('\n')
        .firstWhereOrNull((e) => e.trim().startsWith("class "))
        ?.trim();
    if (line1 == null ||
        !line1.startsWith("class ") ||
        !line1.contains("extends ComicSource")) {
      throw ComicSourceParseException("Invalid Content");
    }
    var className = line1.split("class")[1].split("extends ComicSource").first;
    className = className.trim();
    final instantiateJs = _instantiateSourceJs(js, className);

    String? loginUrl;
    List<String>? extraCookieDomains;
    String? sourceUrl;
    JsEngine? probe = await _startEngine(JsIpcScope.parseProbe);
    final probeEngine = probe;
    try {
      _discardJsResult(probeEngine.runCode(instantiateJs, className));
      _name =
          _probeString(probeEngine, "this['temp'].name") ??
          (throw ComicSourceParseException('name is required'));
      final probedKeyValue = probeEngine.runCode("this['temp'].key");
      late final String probedKey;
      try {
        if (probedKeyValue is! String) {
          throw ComicSourceParseException('key is required');
        }
        probedKey = probedKeyValue;
      } finally {
        JSRef.freeRecursive(probedKeyValue);
      }
      if (_probeString(probeEngine, "this['temp'].version") == null) {
        throw ComicSourceParseException('version is required');
      }
      var minAppVersion = _probeString(
        probeEngine,
        "this['temp'].minAppVersion",
      );
      sourceUrl = _probeString(probeEngine, "this['temp'].url");
      loginUrl = _probeString(
        probeEngine,
        "this['temp'].account && this['temp'].account.loginWithWebview && this['temp'].account.loginWithWebview.url",
      );
      final declaredDomains = probeEngine.runCode(
        "this['temp'].allowedCookieDomains",
      );
      try {
        if (declaredDomains is List) {
          extraCookieDomains = [
            for (final domain in declaredDomains)
              if (domain != null) domain.toString(),
          ];
        }
      } finally {
        JSRef.freeRecursive(declaredDomains);
      }
      if (minAppVersion != null) {
        if (compareSemVer(minAppVersion, App.version.split('-').first)) {
          throw ComicSourceParseException(
            "minAppVersion @version is required".tlParams({
              "version": minAppVersion,
            }),
          );
        }
      }
      for (var source in ComicSource.all()) {
        if (source.key == probedKey && !allowExistingKey) {
          throw ComicSourceParseException("key($probedKey) already exists");
        }
      }
      _key = probedKey;
      _checkKeyValidation();

      probeEngine.bindSourceScope(
        JsIpcScope.forComicSource(
          sourceKey: probedKey,
          sourceUrl: sourceUrl,
          loginUrl: loginUrl,
          extraCookieDomains: extraCookieDomains,
        ),
      );
      _engine = probeEngine;
      probe = null;
    } catch (_) {
      _disposeEngine();
      rethrow;
    } finally {
      probe?.dispose();
    }

    var key = _key!;
    var version = _withSyncJsResult(
      "this['temp'].version",
      (value) => _copyJsString(value) ?? "1.0.0",
    );
    var url = _withSyncJsResult(
      "this['temp'].url",
      (value) => _copyJsString(value) ?? "",
    );

    _registryKey =
        "__venera_parse_${_nextTemporaryKey++}_${DateTime.now().microsecondsSinceEpoch}";

    _evalDiscard("""
      ComicSource.sources.$_registryKey = this['temp'];
    """);

    try {
      var source = ComicSource(
        _name!,
        key,
        _loadAccountConfig(),
        _loadCategoryData(),
        _loadCategoryComicsData(),
        _loadFavoriteData(),
        _loadExploreData(),
        _loadSearchData(),
        _parseSettings(),
        _parseLoadComicFunc(),
        _parseThumbnailLoader(),
        _parseLoadComicPagesFunc(),
        _parseImageLoadingConfigFunc(),
        _parseThumbnailLoadingConfigFunc(),
        filePath,
        url,
        version,
        _parseCommentsLoader(),
        _parseSendCommentFunc(),
        _parseChapterCommentsLoader(),
        _parseSendChapterCommentFunc(),
        _parseLikeFunc(),
        _parseVoteCommentFunc(),
        _parseLikeCommentFunc(),
        _parseIdMatch(),
        _parseTranslation(),
        _parseClickTagEvent(),
        _parseTagSuggestionSelectFunc(),
        _parseLinkHandler(),
        _getValue("search.enableTagsSuggestions") ?? false,
        _getValue("comic.enableTagsTranslate") ?? false,
        _parseStarRatingFunc(),
        _parseArchiveDownloader(),
      );
      if (_engine != null) {
        attachComicSourceJsEngine(source, _engine!);
      }

      await source.loadData();

      if (registerSource) {
        registerParsedSource();
      } else {
        _retainUnregisteredSource = true;
      }

      return source;
    } catch (_) {
      _cleanupTemporarySource();
      if (!_registeredSource) {
        _disposeEngine();
      }
      rethrow;
    } finally {
      _cleanupTemporarySource();
    }
  }

  void registerParsedSource() {
    if (_key == null || _registryKey == null || _registeredSource) return;
    final temporaryKey = _registryKey!;
    final sourceKey = _key!;
    _evalDiscard("""
      ComicSource.sources.$sourceKey = ComicSource.sources.$temporaryKey;
      delete ComicSource.sources.$temporaryKey;
    """);
    _registryKey = sourceKey;
    _registeredSource = true;
    _retainUnregisteredSource = false;
    if (_checkExists("init")) {
      final engine = _js;
      Future.delayed(const Duration(milliseconds: 50), () {
        if (!engine.isRunning) return;
        // Keep one source's optional startup hook from becoming an unhandled
        // promise rejection that affects the rest of the source registry.
        JSRef.freeRecursive(
          engine.runCode("""
          (async function() {
            try {
              await ComicSource.sources.$_registryKey.init();
            } catch (error) {
              console.error("Comic source init failed ($_key): " + error);
            }
          })();
        """),
        );
      });
    }
  }

  void discardParsedSource() {
    if (_registeredSource) return;
    if (_registryKey != null && _engine != null && _engine!.isRunning) {
      _evalDiscard("delete ComicSource.sources.$_registryKey;");
    }
    _retainUnregisteredSource = false;
    _disposeEngine();
  }

  void _cleanupTemporarySource() {
    if (_registryKey != null &&
        !_registeredSource &&
        !_retainUnregisteredSource) {
      if (_engine != null && _engine!.isRunning) {
        _evalDiscard("delete ComicSource.sources.$_registryKey;");
      }
    }
  }

  _checkKeyValidation() {
    // 仅允许数字和字母以及下划线
    if (!_key!.contains(RegExp(r"^[a-zA-Z0-9_]+$"))) {
      throw ComicSourceParseException("key $_key is invalid");
    }
  }

  bool _checkExists(String index) {
    try {
      return _js.runCode(
            "ComicSource.sources.$_registryKey.$index !== null "
            "&& ComicSource.sources.$_registryKey.$index !== undefined",
          ) ==
          true;
    } catch (_) {
      return false;
    }
  }

  dynamic _getValue(String index) {
    try {
      return _js.runCode("ComicSource.sources.$_registryKey.$index");
    } catch (_) {
      return null;
    }
  }

  AccountConfig? _loadAccountConfig() {
    if (!_checkExists("account")) {
      return null;
    }

    Future<Res<bool>> Function(String account, String pwd)? login;

    if (_checkExists("account.login")) {
      login = (account, pwd) async {
        try {
          await _evalDiscardAsync("""
          ComicSource.sources.$_registryKey.account.login(${jsonEncode(account)},
          ${jsonEncode(pwd)})
        """);
          var source = ComicSource.find(_key!)!;
          final stored = await SecureCredentialStore.instance
              .saveAccountCredentials(_key!, account, pwd);
          if (stored) {
            source.markHasSecureCredentials(true);
            source.data.remove("account");
          } else {
            source.data["account"] = <String>[account, pwd];
          }
          await source.saveDataWithoutSync();
          return const Res(true);
        } catch (e, s) {
          Log.error("Network", "$e\n$s");
          return Res.error(e.toString());
        }
      };
    }

    void logout() {
      _evalDiscard("ComicSource.sources.$_registryKey.account.logout()");
    }

    bool Function(String url, String title)? checkLoginStatus;

    void Function()? onLoginSuccess;

    if (_checkExists('account.loginWithWebview')) {
      checkLoginStatus = (url, title) {
        return _withSyncJsResult("""
            ComicSource.sources.$_registryKey.account.loginWithWebview.checkStatus(
              ${jsonEncode(url)}, ${jsonEncode(title)})
          """, (res) => res == true);
      };

      if (_checkExists('account.loginWithWebview.onLoginSuccess')) {
        onLoginSuccess = () {
          _evalDiscard("""
            ComicSource.sources.$_registryKey.account.loginWithWebview.onLoginSuccess()
          """);
        };
      }
    }

    Future<bool> Function(List<String>)? validateCookies;

    if (_checkExists('account.loginWithCookies?.validate')) {
      validateCookies = (cookies) async {
        try {
          return await _withAsyncJsResult("""
            ComicSource.sources.$_registryKey.account.loginWithCookies.validate(${jsonEncode(cookies)})
          """, (res) => res == true);
        } catch (e, s) {
          Log.error("Network", "$e\n$s");
          return false;
        }
      };
    }

    return AccountConfig(
      login,
      _withJsValue("account.loginWithWebview?.url", _copyJsString),
      _withJsValue("account.registerWebsite", _copyJsString),
      logout,
      checkLoginStatus,
      onLoginSuccess,
      _withJsValue(
        "account.loginWithCookies?.fields",
        (fields) => ListOrNull.from(fields),
      ),
      validateCookies,
    );
  }

  List<ExplorePageData> _loadExploreData() {
    if (!_checkExists("explore")) {
      return const [];
    }
    var length = _js.runCode(
      "ComicSource.sources.$_registryKey.explore.length",
    );
    var pages = <ExplorePageData>[];
    for (int i = 0; i < length; i++) {
      final String title = _withJsValue(
        "explore[$i].title",
        (value) => value as String,
      );
      final String type = _withJsValue(
        "explore[$i].type",
        (value) => value as String,
      );
      Future<Res<List<ExplorePagePart>>> Function()? loadMultiPart;
      Future<Res<List<Comic>>> Function(int page)? loadPage;
      Future<Res<List<Comic>>> Function(String? next)? loadNext;
      Future<Res<List<Object>>> Function(int index)? loadMixed;
      if (type == "singlePageWithMultiPart") {
        loadMultiPart = () async {
          try {
            return await _withAsyncJsResult(
              "ComicSource.sources.$_registryKey.explore[$i].load()",
              (res) => Res(
                List.from(
                  res.keys
                      .map(
                        (e) => ExplorePagePart(
                          e,
                          (res[e] as List)
                              .map<Comic>((e) => Comic.fromJson(e, _key!))
                              .toList(),
                          null,
                        ),
                      )
                      .toList(),
                ),
              ),
            );
          } catch (e, s) {
            Log.error("Data Analysis", "$e\n$s");
            return Res.error(e.toString());
          }
        };
      } else if (type == "multiPageComicList") {
        if (_checkExists("explore[$i].load")) {
          loadPage = (int page) async {
            try {
              return await _withAsyncJsResult(
                "ComicSource.sources.$_registryKey.explore[$i].load(${jsonEncode(page)})",
                (res) => Res(
                  List.generate(
                    res["comics"].length,
                    (index) => Comic.fromJson(res["comics"][index], _key!),
                  ),
                  subData: res["maxPage"],
                ),
              );
            } catch (e, s) {
              Log.error("Network", "$e\n$s");
              return Res.error(e.toString());
            }
          };
        } else {
          loadNext = (next) async {
            try {
              return await _withAsyncJsResult(
                "ComicSource.sources.$_registryKey.explore[$i].loadNext(${jsonEncode(next)})",
                (res) => Res(
                  List.generate(
                    res["comics"].length,
                    (index) => Comic.fromJson(res["comics"][index], _key!),
                  ),
                  subData: res["next"],
                ),
              );
            } catch (e, s) {
              Log.error("Network", "$e\n$s");
              return Res.error(e.toString());
            }
          };
        }
      } else if (type == "multiPartPage") {
        loadMultiPart = () async {
          try {
            return await _withAsyncJsResult(
              "ComicSource.sources.$_registryKey.explore[$i].load()",
              (res) => Res(
                List.from(
                  (res as List).map((e) {
                    return ExplorePagePart(
                      e['title'],
                      (e['comics'] as List).map((e) {
                        return Comic.fromJson(e, _key!);
                      }).toList(),
                      PageJumpTarget.parse(_key!, e['viewMore']),
                    );
                  }),
                ),
              ),
            );
          } catch (e, s) {
            Log.error("Data Analysis", "$e\n$s");
            return Res.error(e.toString());
          }
        };
      } else if (type == 'mixed') {
        loadMixed = (index) async {
          try {
            return await _withAsyncJsResult(
              "ComicSource.sources.$_registryKey.explore[$i].load(${jsonEncode(index)})",
              (res) {
                var list = <Object>[];
                for (var data in (res['data'] as List)) {
                  if (data is List) {
                    list.add(
                      data.map((e) => Comic.fromJson(e, _key!)).toList(),
                    );
                  } else if (data is Map) {
                    list.add(
                      ExplorePagePart(
                        data['title'],
                        (data['comics'] as List).map((e) {
                          return Comic.fromJson(e, _key!);
                        }).toList(),
                        data['viewMore'],
                      ),
                    );
                  }
                }
                return Res(list, subData: res['maxPage']);
              },
            );
          } catch (e, s) {
            Log.error("Network", "$e\n$s");
            return Res.error(e.toString());
          }
        };
      }
      pages.add(
        ExplorePageData(
          title,
          switch (type) {
            "singlePageWithMultiPart" =>
              ExplorePageType.singlePageWithMultiPart,
            "multiPartPage" => ExplorePageType.singlePageWithMultiPart,
            "multiPageComicList" => ExplorePageType.multiPageComicList,
            "mixed" => ExplorePageType.mixed,
            _ => throw ComicSourceParseException(
              "Unknown explore page type $type",
            ),
          },
          loadPage,
          loadNext,
          loadMultiPart,
          loadMixed,
        ),
      );
    }
    return pages;
  }

  CategoryData? _loadCategoryData() {
    var doc = _getValue("category");

    if (doc?["title"] == null) {
      JSRef.freeRecursive(doc);
      return null;
    }

    try {
      final String title = doc["title"];
      final bool? enableRankingPage = doc["enableRankingPage"];

      var categoryParts = <BaseCategoryPart>[];

      for (var c in doc["parts"]) {
        if (c["categories"] != null && c["categories"] is! List) {
          continue;
        }
        List? categories = c["categories"];
        if (categories == null ||
            categories.isEmpty ||
            categories.first is Map) {
          // new format
          final String name = c["name"];
          final String type = c["type"];
          final cs = categories
              ?.map(
                (e) => CategoryItem(
                  e['label'],
                  PageJumpTarget.parse(_key!, e['target']),
                ),
              )
              .toList();
          if (type != "dynamic" && (cs == null || cs.isEmpty)) {
            continue;
          }
          if (type == "fixed") {
            categoryParts.add(FixedCategoryPart(name, cs!));
          } else if (type == "random") {
            categoryParts.add(
              RandomCategoryPart(name, cs!, c["randomNumber"] ?? 1),
            );
          } else if (type == "dynamic" && categories == null) {
            var loader = c["loader"];
            if (loader is! JSInvokable) {
              throw "DynamicCategoryPart loader must be a function";
            }
            categoryParts.add(
              DynamicCategoryPart(name, JSAutoFreeFunction(loader), _key!),
            );
          }
        } else {
          // old format
          final String name = c["name"];
          final String type = c["type"];
          final List<String> tags = List.from(c["categories"]);
          final String itemType = c["itemType"];
          List<String>? categoryParams = ListOrNull.from(c["categoryParams"]);
          final String? groupParam = c["groupParam"];
          if (groupParam != null) {
            categoryParams = List.filled(tags.length, groupParam);
          }
          var cs = <CategoryItem>[];
          for (int i = 0; i < tags.length; i++) {
            PageJumpTarget target;
            if (itemType == 'category') {
              target = PageJumpTarget(_key!, 'category', {
                "category": tags[i],
                "param": categoryParams?.elementAtOrNull(i),
              });
            } else if (itemType == 'search') {
              target = PageJumpTarget(_key!, 'search', {"keyword": tags[i]});
            } else if (itemType == 'search_with_namespace') {
              target = PageJumpTarget(_key!, 'search', {
                "keyword": "$name:${tags[i]}",
              });
            } else {
              target = PageJumpTarget(_key!, itemType, null);
            }
            cs.add(CategoryItem(tags[i], target));
          }
          if (type == "fixed") {
            categoryParts.add(FixedCategoryPart(name, cs));
          } else if (type == "random") {
            categoryParts.add(
              RandomCategoryPart(name, cs, c["randomNumber"] ?? 1),
            );
          }
        }
      }

      return CategoryData(
        title: title,
        categories: categoryParts,
        enableRankingPage: enableRankingPage ?? false,
        key: title,
      );
    } finally {
      JSRef.freeRecursive(doc);
    }
  }

  CategoryComicsData? _loadCategoryComicsData() {
    if (!_checkExists("categoryComics")) return null;

    List<CategoryComicsOptions>? options;
    if (_checkExists("categoryComics.optionList")) {
      options = <CategoryComicsOptions>[];
      final optionList = _getValue("categoryComics.optionList") ?? [];
      try {
        for (var element in optionList) {
          LinkedHashMap<String, String> map = LinkedHashMap<String, String>();
          for (var option in element["options"]) {
            if (option.isEmpty || !option.contains("-")) {
              continue;
            }
            var split = option.split("-");
            var key = split.removeAt(0);
            var value = split.join("-");
            map[key] = value;
          }
          options.add(
            CategoryComicsOptions(
              element["label"] ?? "",
              map,
              List.from(element["notShowWhen"] ?? []),
              element["showWhen"] == null
                  ? null
                  : List.from(element["showWhen"]),
            ),
          );
        }
      } finally {
        JSRef.freeRecursive(optionList);
      }
    }

    CategoryOptionsLoader? optionLoader;
    if (_checkExists("categoryComics.optionLoader")) {
      optionLoader = (category, param) async {
        try {
          dynamic res = _js.runCode("""
          ComicSource.sources.$_registryKey.categoryComics.optionLoader(
            ${jsonEncode(category)}, ${jsonEncode(param)})
        """);
          if (res is Future) {
            res = await res;
          }
          try {
            if (res is! List) {
              return Res.error(
                "Invalid data:\nExpected: List\nGot: ${res.runtimeType}",
              );
            }
            var options = <CategoryComicsOptions>[];
            for (var element in res) {
              if (element is! Map) {
                return Res.error(
                  "Invalid option data:\nExpected: Map\nGot: ${element.runtimeType}",
                );
              }
              LinkedHashMap<String, String> map =
                  LinkedHashMap<String, String>();
              for (var option in element["options"] ?? []) {
                if (option.isEmpty || !option.contains("-")) {
                  continue;
                }
                var split = option.split("-");
                var key = split.removeAt(0);
                var value = split.join("-");
                map[key] = value;
              }
              options.add(
                CategoryComicsOptions(
                  element["label"] ?? "",
                  map,
                  List.from(element["notShowWhen"] ?? []),
                  element["showWhen"] == null
                      ? null
                      : List.from(element["showWhen"]),
                ),
              );
            }
            return Res(options);
          } finally {
            JSRef.freeRecursive(res);
          }
        } catch (e) {
          Log.error("Data Analysis", "Failed to load category options.\n$e");
          return Res.error(e.toString());
        }
      };
    }

    RankingData? rankingData;
    if (_checkExists("categoryComics.ranking")) {
      var options = <String, String>{};
      final rankingOptions = _getValue("categoryComics.ranking.options");
      try {
        for (var option in rankingOptions) {
          if (option.isEmpty || !option.contains("-")) {
            continue;
          }
          var split = option.split("-");
          var key = split.removeAt(0);
          var value = split.join("-");
          options[key] = value;
        }
      } finally {
        JSRef.freeRecursive(rankingOptions);
      }
      Future<Res<List<Comic>>> Function(String option, int page)? load;
      Future<Res<List<Comic>>> Function(String option, String? next)?
      loadWithNext;
      if (_checkExists("categoryComics.ranking.load")) {
        load = (option, page) async {
          try {
            return await _withAsyncJsResult(
              """
            ComicSource.sources.$_registryKey.categoryComics.ranking.load(
              ${jsonEncode(option)}, ${jsonEncode(page)})
          """,
              (res) {
                return Res(
                  List.generate(
                    res["comics"].length,
                    (index) => Comic.fromJson(res["comics"][index], _key!),
                  ),
                  subData: res["maxPage"],
                );
              },
            );
          } catch (e, s) {
            Log.error("Network", "$e\n$s");
            return Res.error(e.toString());
          }
        };
      } else {
        loadWithNext = (option, next) async {
          try {
            return await _withAsyncJsResult(
              """
            ComicSource.sources.$_registryKey.categoryComics.ranking.loadWithNext(
              ${jsonEncode(option)}, ${jsonEncode(next)})
          """,
              (res) {
                return Res(
                  List.generate(
                    res["comics"].length,
                    (index) => Comic.fromJson(res["comics"][index], _key!),
                  ),
                  subData: res["next"],
                );
              },
            );
          } catch (e, s) {
            Log.error("Network", "$e\n$s");
            return Res.error(e.toString());
          }
        };
      }
      rankingData = RankingData(options, load, loadWithNext);
    }

    if (options == null && optionLoader == null) {
      options = [];
    }

    return CategoryComicsData(
      options: options,
      optionsLoader: optionLoader,
      load: (category, param, options, page) async {
        try {
          return await _withAsyncJsResult(
            """
              ComicSource.sources.$_registryKey.categoryComics.load(
                ${jsonEncode(category)},
                ${jsonEncode(param)},
                ${jsonEncode(options)},
                ${jsonEncode(page)}
              )
            """,
            (res) {
              return Res(
                List.generate(
                  res["comics"].length,
                  (index) => Comic.fromJson(res["comics"][index], _key!),
                ),
                subData: res["maxPage"],
              );
            },
          );
        } catch (e, s) {
          Log.error("Network", "$e\n$s");
          return Res.error(e.toString());
        }
      },
      rankingData: rankingData,
    );
  }

  SearchPageData? _loadSearchData() {
    if (!_checkExists("search")) return null;
    var options = <SearchOptions>[];
    final optionList = _getValue("search.optionList") ?? [];
    try {
      for (var element in optionList) {
        LinkedHashMap<String, String> map = LinkedHashMap<String, String>();
        for (var option in element["options"]) {
          if (option.isEmpty || !option.contains("-")) {
            continue;
          }
          var split = option.split("-");
          var key = split.removeAt(0);
          var value = split.join("-");
          map[key] = value;
        }
        options.add(
          SearchOptions(
            map,
            element["label"],
            element['type'] ?? 'select',
            element['default'] == null ? null : jsonEncode(element['default']),
          ),
        );
      }
    } finally {
      JSRef.freeRecursive(optionList);
    }

    SearchFunction? loadPage;

    SearchNextFunction? loadNext;

    if (_checkExists('search.load')) {
      loadPage = (keyword, page, searchOption) async {
        try {
          return await _withAsyncJsResult(
            """
          ComicSource.sources.$_registryKey.search.load(
            ${jsonEncode(keyword)}, ${jsonEncode(searchOption)}, ${jsonEncode(page)})
        """,
            (res) {
              return Res(
                List.generate(
                  res["comics"].length,
                  (index) => Comic.fromJson(res["comics"][index], _key!),
                ),
                subData: res["maxPage"],
              );
            },
          );
        } catch (e, s) {
          Log.error("Network", "$e\n$s");
          return Res.error(e.toString());
        }
      };
    } else {
      loadNext = (keyword, next, searchOption) async {
        try {
          return await _withAsyncJsResult(
            """
          ComicSource.sources.$_registryKey.search.loadNext(
            ${jsonEncode(keyword)}, ${jsonEncode(searchOption)}, ${jsonEncode(next)})
        """,
            (res) {
              return Res(
                List.generate(
                  res["comics"].length,
                  (index) => Comic.fromJson(res["comics"][index], _key!),
                ),
                subData: res["next"],
              );
            },
          );
        } catch (e, s) {
          Log.error("Network", "$e\n$s");
          return Res.error(e.toString());
        }
      };
    }

    return SearchPageData(options, loadPage, loadNext);
  }

  LoadComicFunc? _parseLoadComicFunc() {
    return (id) async {
      try {
        return await _withAsyncJsResult(
          """
          ComicSource.sources.$_registryKey.comic.loadInfo(${jsonEncode(id)})
        """,
          (res) {
            if (res is! Map) throw "Invalid data";
            final map = <String, dynamic>{
              for (final entry in res.entries)
                entry.key.toString(): entry.value,
            };
            map['comicId'] = id;
            map['sourceKey'] = _key;
            return Res(ComicDetails.fromJson(map));
          },
        );
      } catch (e, s) {
        Log.error("Network", "$e\n$s");
        return Res.error(e.toString());
      }
    };
  }

  LoadComicPagesFunc? _parseLoadComicPagesFunc() {
    return (id, ep) async {
      try {
        return await _withAsyncJsResult("""
          ComicSource.sources.$_registryKey.comic.loadEp(${jsonEncode(id)}, ${jsonEncode(ep)})
        """, (res) => Res(List.from(res["images"])));
      } catch (e, s) {
        Log.error("Network", "$e\n$s");
        return Res.error(e.toString());
      }
    };
  }

  FavoriteData? _loadFavoriteData() {
    if (!_checkExists("favorites")) return null;

    final bool multiFolder = _getValue("favorites.multiFolder");
    final bool? isOldToNewSort = _getValue("favorites.isOldToNewSort");
    final bool? singleFolderForSingleComic = _getValue(
      "favorites.singleFolderForSingleComic",
    );

    Future<Res<T>> retryZone<T>(Future<Res<T>> Function() func) async {
      if (!ComicSource.find(_key!)!.isLogged) {
        return const Res.error("Not login");
      }
      var res = await func();
      if (res.error && res.errorMessage!.contains("Login expired")) {
        var reLoginRes = await ComicSource.find(_key!)!.reLogin();
        if (!reLoginRes) {
          return const Res.error("Login expired and re-login failed");
        } else {
          return func();
        }
      }
      return res;
    }

    Future<Res<bool>> addOrDelFavFunc(
      String comicId,
      String folderId,
      bool isAdding,
      String? favId,
    ) async {
      func() async {
        try {
          await _evalDiscardAsync("""
            ComicSource.sources.$_registryKey.favorites.addOrDelFavorite(
              ${jsonEncode(comicId)}, ${jsonEncode(folderId)}, ${jsonEncode(isAdding)})
          """);
          return const Res(true);
        } catch (e, s) {
          Log.error("Network", "$e\n$s");
          return Res<bool>.error(e.toString());
        }
      }

      return retryZone(func);
    }

    Future<Res<List<Comic>>> Function(int page, [String? folder])? loadComic;

    Future<Res<List<Comic>>> Function(String? next, [String? folder])? loadNext;

    if (_checkExists("favorites.loadComics")) {
      loadComic = (int page, [String? folder]) async {
        Future<Res<List<Comic>>> func() async {
          try {
            return await _withAsyncJsResult(
              """
            ComicSource.sources.$_registryKey.favorites.loadComics(
              ${jsonEncode(page)}, ${jsonEncode(folder)})
          """,
              (res) {
                return Res(
                  List.generate(
                    res["comics"].length,
                    (index) => Comic.fromJson(res["comics"][index], _key!),
                  ),
                  subData: res["maxPage"],
                );
              },
            );
          } catch (e, s) {
            Log.error("Network", "$e\n$s");
            return Res.error(e.toString());
          }
        }

        return retryZone(func);
      };
    }

    if (_checkExists("favorites.loadNext")) {
      loadNext = (String? next, [String? folder]) async {
        Future<Res<List<Comic>>> func() async {
          try {
            return await _withAsyncJsResult(
              """
            ComicSource.sources.$_registryKey.favorites.loadNext(
              ${jsonEncode(next)}, ${jsonEncode(folder)})
          """,
              (res) {
                return Res(
                  List.generate(
                    res["comics"].length,
                    (index) => Comic.fromJson(res["comics"][index], _key!),
                  ),
                  subData: res["next"],
                );
              },
            );
          } catch (e, s) {
            Log.error("Network", "$e\n$s");
            return Res.error(e.toString());
          }
        }

        return retryZone(func);
      };
    }

    Future<Res<Map<String, String>>> Function([String? comicId])? loadFolders;

    Future<Res<bool>> Function(String name)? addFolder;

    Future<Res<bool>> Function(String key)? deleteFolder;

    if (multiFolder) {
      loadFolders = ([String? comicId]) async {
        Future<Res<Map<String, String>>> func() async {
          try {
            return await _withAsyncJsResult(
              """
            ComicSource.sources.$_registryKey.favorites.loadFolders(${jsonEncode(comicId)})
          """,
              (res) {
                List<String>? subData;
                if (res["favorited"] != null) {
                  subData = List.from(res["favorited"]);
                }
                return Res(Map.from(res["folders"]), subData: subData);
              },
            );
          } catch (e, s) {
            Log.error("Network", "$e\n$s");
            return Res.error(e.toString());
          }
        }

        return retryZone(func);
      };
      if (_checkExists("favorites.addFolder")) {
        addFolder = (name) async {
          try {
            await _evalDiscardAsync("""
            ComicSource.sources.$_registryKey.favorites.addFolder(${jsonEncode(name)})
          """);
            return const Res(true);
          } catch (e, s) {
            Log.error("Network", "$e\n$s");
            return Res.error(e.toString());
          }
        };
      }
      if (_checkExists("favorites.deleteFolder")) {
        deleteFolder = (key) async {
          try {
            await _evalDiscardAsync("""
            ComicSource.sources.$_registryKey.favorites.deleteFolder(${jsonEncode(key)})
          """);
            return const Res(true);
          } catch (e, s) {
            Log.error("Network", "$e\n$s");
            return Res.error(e.toString());
          }
        };
      }
    }

    return FavoriteData(
      key: _key!,
      title: _name!,
      multiFolder: multiFolder,
      loadComic: loadComic,
      loadNext: loadNext,
      loadFolders: loadFolders,
      addFolder: addFolder,
      deleteFolder: deleteFolder,
      addOrDelFavorite: addOrDelFavFunc,
      isOldToNewSort: isOldToNewSort,
      singleFolderForSingleComic: singleFolderForSingleComic ?? false,
    );
  }

  CommentsLoader? _parseCommentsLoader() {
    if (!_checkExists("comic.loadComments")) return null;
    return (id, subId, page, replyTo) async {
      try {
        return await _withAsyncJsResult(
          """
          ComicSource.sources.$_registryKey.comic.loadComments(
            ${jsonEncode(id)}, ${jsonEncode(subId)}, ${jsonEncode(page)}, ${jsonEncode(replyTo)})
        """,
          (res) {
            return Res(
              (res["comments"] as List)
                  .map((e) => Comment.fromJson(e))
                  .toList(),
              subData: res["maxPage"],
            );
          },
        );
      } catch (e, s) {
        Log.error("Network", "$e\n$s");
        return Res.error(e.toString());
      }
    };
  }

  SendCommentFunc? _parseSendCommentFunc() {
    if (!_checkExists("comic.sendComment")) return null;
    return (id, subId, content, replyTo) async {
      Future<Res<bool>> func() async {
        try {
          await _evalDiscardAsync("""
          ComicSource.sources.$_registryKey.comic.sendComment(
              ${jsonEncode(id)}, ${jsonEncode(subId)}, ${jsonEncode(content)}, ${jsonEncode(replyTo)})
          """);
          return const Res(true);
        } catch (e, s) {
          Log.error("Network", "$e\n$s");
          return Res.error(e.toString());
        }
      }

      var res = await func();
      if (res.error && res.errorMessage!.contains("Login expired")) {
        var reLoginRes = await ComicSource.find(_key!)!.reLogin();
        if (!reLoginRes) {
          return const Res.error("Login expired and re-login failed");
        } else {
          return func();
        }
      }
      return res;
    };
  }

  ChapterCommentsLoader? _parseChapterCommentsLoader() {
    if (!_checkExists("comic.loadChapterComments")) return null;
    return (comicId, epId, page, replyTo) async {
      try {
        return await _withAsyncJsResult(
          """
          ComicSource.sources.$_registryKey.comic.loadChapterComments(
            ${jsonEncode(comicId)}, ${jsonEncode(epId)}, ${jsonEncode(page)}, ${jsonEncode(replyTo)})
        """,
          (res) {
            return Res(
              (res["comments"] as List)
                  .map((e) => Comment.fromJson(e))
                  .toList(),
              subData: res["maxPage"],
            );
          },
        );
      } catch (e, s) {
        Log.error("Network", "$e\n$s");
        return Res.error(e.toString());
      }
    };
  }

  SendChapterCommentFunc? _parseSendChapterCommentFunc() {
    if (!_checkExists("comic.sendChapterComment")) return null;
    return (comicId, epId, content, replyTo) async {
      Future<Res<bool>> func() async {
        try {
          await _evalDiscardAsync("""
          ComicSource.sources.$_registryKey.comic.sendChapterComment(
              ${jsonEncode(comicId)}, ${jsonEncode(epId)}, ${jsonEncode(content)}, ${jsonEncode(replyTo)})
          """);
          return const Res(true);
        } catch (e, s) {
          Log.error("Network", "$e\n$s");
          return Res.error(e.toString());
        }
      }

      var res = await func();
      if (res.error && res.errorMessage!.contains("Login expired")) {
        var reLoginRes = await ComicSource.find(_key!)!.reLogin();
        if (!reLoginRes) {
          return const Res.error("Login expired and re-login failed");
        } else {
          return func();
        }
      }
      return res;
    };
  }

  GetImageLoadingConfigFunc? _parseImageLoadingConfigFunc() {
    if (!_checkExists("comic.onImageLoad")) {
      return null;
    }
    return (imageKey, comicId, ep) async {
      var res = _js.runCode("""
          ComicSource.sources.$_registryKey.comic.onImageLoad(
            ${jsonEncode(imageKey)}, ${jsonEncode(comicId)}, ${jsonEncode(ep)})
        """);
      if (res is Future) {
        res = await res;
      }
      try {
        if (res is Map) {
          return _retainJsConfigMap(res);
        }
        return res;
      } finally {
        if (res is Map) {
          JSRef.freeRecursive(res);
        }
      }
    };
  }

  GetThumbnailLoadingConfigFunc? _parseThumbnailLoadingConfigFunc() {
    if (!_checkExists("comic.onThumbnailLoad")) {
      return null;
    }
    return (imageKey) {
      var res = _js.runCode("""
          ComicSource.sources.$_registryKey.comic.onThumbnailLoad(${jsonEncode(imageKey)})
        """);
      try {
        if (res is! Map) {
          Log.error("Network", "function onThumbnailLoad return invalid data");
          throw "function onThumbnailLoad return invalid data";
        }
        return _retainJsConfigMap(res);
      } finally {
        JSRef.freeRecursive(res);
      }
    };
  }

  ComicThumbnailLoader? _parseThumbnailLoader() {
    if (!_checkExists("comic.loadThumbnails")) {
      return null;
    }
    return (id, next) async {
      try {
        return await _withAsyncJsResult(
          """
          ComicSource.sources.$_registryKey.comic.loadThumbnails(${jsonEncode(id)}, ${jsonEncode(next)})
        """,
          (res) {
            return Res(
              List<String>.from(res['thumbnails']),
              subData: res['next'],
            );
          },
        );
      } catch (e, s) {
        Log.error("Network", "$e\n$s");
        return Res.error(e.toString());
      }
    };
  }

  LikeOrUnlikeComicFunc? _parseLikeFunc() {
    if (!_checkExists("comic.likeComic")) {
      return null;
    }
    return (id, isLiking) async {
      try {
        await _evalDiscardAsync("""
          ComicSource.sources.$_registryKey.comic.likeComic(${jsonEncode(id)}, ${jsonEncode(isLiking)})
        """);
        return const Res(true);
      } catch (e, s) {
        Log.error("Network", "$e\n$s");
        return Res.error(e.toString());
      }
    };
  }

  VoteCommentFunc? _parseVoteCommentFunc() {
    if (!_checkExists("comic.voteComment")) {
      return null;
    }
    return (id, subId, commentId, isUp, isCancel) async {
      try {
        return await _withAsyncJsResult("""
          ComicSource.sources.$_registryKey.comic.voteComment(${jsonEncode(id)}, ${jsonEncode(subId)}, ${jsonEncode(commentId)}, ${jsonEncode(isUp)}, ${jsonEncode(isCancel)})
        """, (res) => Res(res is num ? res.toInt() : 0));
      } catch (e, s) {
        Log.error("Network", "$e\n$s");
        return Res.error(e.toString());
      }
    };
  }

  LikeCommentFunc? _parseLikeCommentFunc() {
    if (!_checkExists("comic.likeComment")) {
      return null;
    }
    return (id, subId, commentId, isLiking) async {
      try {
        return await _withAsyncJsResult("""
          ComicSource.sources.$_registryKey.comic.likeComment(${jsonEncode(id)}, ${jsonEncode(subId)}, ${jsonEncode(commentId)}, ${jsonEncode(isLiking)})
        """, (res) => Res(res is num ? res.toInt() : 0));
      } catch (e, s) {
        Log.error("Network", "$e\n$s");
        return Res.error(e.toString());
      }
    };
  }

  Map<String, Map<String, dynamic>> _parseSettings() {
    var value = _getValue("settings");
    try {
      if (value is Map) {
        var newMap = <String, Map<String, dynamic>>{};
        for (var e in value.entries) {
          if (e.key is! String) {
            continue;
          }
          var v = <String, dynamic>{};
          for (var e2 in e.value.entries) {
            if (e2.key is! String) {
              continue;
            }
            var v2 = e2.value;
            if (v2 is JSInvokable) {
              v2 = JSAutoFreeFunction(v2);
            }
            v[e2.key] = v2;
          }
          newMap[e.key] = v;
        }
        return newMap;
      }
      return {};
    } finally {
      JSRef.freeRecursive(value);
    }
  }

  RegExp? _parseIdMatch() {
    if (!_checkExists("comic.idMatch")) {
      return null;
    }
    return _withJsValue("comic.idMatch", (value) => RegExp(value as String));
  }

  Map<String, Map<String, String>>? _parseTranslation() {
    if (!_checkExists("translation")) {
      return null;
    }
    var data = _getValue("translation");
    try {
      var res = <String, Map<String, String>>{};
      for (var e in data.entries) {
        res[e.key] = Map<String, String>.from(e.value);
      }
      return res;
    } finally {
      JSRef.freeRecursive(data);
    }
  }

  HandleClickTagEvent? _parseClickTagEvent() {
    if (!_checkExists("comic.onClickTag")) {
      return null;
    }
    return (namespace, tag) {
      return _withSyncJsResult(
        """
          ComicSource.sources.$_registryKey.comic.onClickTag(${jsonEncode(namespace)}, ${jsonEncode(tag)})
        """,
        (res) {
          if (res is! Map) {
            return null;
          }
          var r = Map<String, dynamic>.from(res);
          r.removeWhere((key, value) => value == null);
          return PageJumpTarget.parse(_key!, r);
        },
      );
    };
  }

  TagSuggestionSelectFunc? _parseTagSuggestionSelectFunc() {
    if (!_checkExists("search.onTagSuggestionSelected")) {
      return null;
    }
    return (namespace, tag) {
      return _withSyncJsResult("""
          ComicSource.sources.$_registryKey.search.onTagSuggestionSelected(
            ${jsonEncode(namespace)}, ${jsonEncode(tag)})
        """, (res) => res is String ? res : "$namespace:$tag");
    };
  }

  LinkHandler? _parseLinkHandler() {
    if (!_checkExists("comic.link")) {
      return null;
    }
    List<String> domains = _withJsValue(
      "comic.link.domains",
      (value) => List<String>.from(value),
    );
    linkToId(String link) {
      return _withSyncJsResult("""
          ComicSource.sources.$_registryKey.comic.link.linkToId(${jsonEncode(link)})
        """, _copyJsString);
    }

    return LinkHandler(domains, linkToId);
  }

  StarRatingFunc? _parseStarRatingFunc() {
    if (!_checkExists("comic.starRating")) {
      return null;
    }
    return (id, rating) async {
      try {
        await _evalDiscardAsync("""
          ComicSource.sources.$_registryKey.comic.starRating(${jsonEncode(id)}, ${jsonEncode(rating)})
        """);
        return const Res(true);
      } catch (e, s) {
        Log.error("Network", "$e\n$s");
        return Res.error(e.toString());
      }
    };
  }

  ArchiveDownloader? _parseArchiveDownloader() {
    if (!_checkExists("comic.archive")) {
      return null;
    }
    return ArchiveDownloader(
      (cid) async {
        try {
          return await _withAsyncJsResult(
            """
              ComicSource.sources.$_registryKey.comic.archive.getArchives(${jsonEncode(cid)})
            """,
            (res) {
              return Res(
                (res as List).map((e) => ArchiveInfo.fromJson(e)).toList(),
              );
            },
          );
        } catch (e, s) {
          Log.error("Network", "$e\n$s");
          return Res.error(e.toString());
        }
      },
      (cid, aid) async {
        try {
          return await _withAsyncJsResult("""
              ComicSource.sources.$_registryKey.comic.archive.getDownloadUrl(${jsonEncode(cid)}, ${jsonEncode(aid)})
            """, (res) => Res(res as String));
        } catch (e, s) {
          Log.error("Network", "$e\n$s");
          return Res.error(e.toString());
        }
      },
    );
  }
}
