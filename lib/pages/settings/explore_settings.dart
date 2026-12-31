part of 'settings_page.dart';

class ExploreSettings extends StatefulWidget {
  const ExploreSettings({super.key});

  @override
  State<ExploreSettings> createState() => _ExploreSettingsState();
}

class _ExploreSettingsState extends State<ExploreSettings> {
  @override
  Widget build(BuildContext context) {
    return SmoothCustomScrollView(
      cacheExtent: SettingsSearchScope.cacheExtentOf(context),
      slivers: [
        SliverAppbar(title: Text("Explore".tl)),
        SelectSetting(
          title: "Display mode of comic tile".tl,
          settingKey: "comicDisplayMode",
          optionTranslation: {"detailed": "Detailed".tl, "brief": "Brief".tl},
        ).toSliver(),
        _SliderSetting(
          title: "Size of comic tile".tl,
          settingsIndex: "comicTileScale",
          interval: 0.05,
          min: 0.5,
          max: 1.5,
        ).toSliver(),
        _PopupWindowSetting(
          title: "Explore Pages".tl,
          builder: setExplorePagesWidget,
        ).toSliver(),
        _PopupWindowSetting(
          title: "Category Pages".tl,
          builder: setCategoryPagesWidget,
        ).toSliver(),
        _PopupWindowSetting(
          title: "Network Favorite Pages".tl,
          builder: setFavoritesPagesWidget,
        ).toSliver(),
        _PopupWindowSetting(
          title: "Search Sources".tl,
          builder: setSearchSourcesWidget,
        ).toSliver(),
        _SwitchSetting(
          title: 'Choose sources for aggregated search'.tl,
          settingKey: 'chooseAggregateSources',
          onChanged: () {
            if (appdata.settings['chooseAggregateSources'] == true &&
                appdata.settings['aggregateSources'] == null) {
              appdata.settings['aggregateSources'] = List<String>.from(
                appdata.settings['searchSources'] as List,
              );
            }
          },
        ).toSliver(),
        _SwitchSetting(
          title: "Show favorite status on comic tile".tl,
          settingKey: "showFavoriteStatusOnTile",
        ).toSliver(),
        _SwitchSetting(
          title: "Show history on comic tile".tl,
          settingKey: "showHistoryStatusOnTile",
        ).toSliver(),
        _SwitchSetting(
          title: "Reverse default chapter order".tl,
          settingKey: "reverseChapterOrder",
        ).toSliver(),
        _PopupWindowSetting(
          title: "Keyword blocking".tl,
          builder: () => const _ManageBlockingWordView(),
        ).toSliver(),
        _PopupWindowSetting(
          title: "Comment keyword blocking".tl,
          builder: () => const _ManageBlockingCommentWordView(),
        ).toSliver(),
        SelectSetting(
          title: "Default Search Target".tl,
          settingKey: "defaultSearchTarget",
          optionTranslation: {
            '_aggregated_': "Aggregated".tl,
            ...(() {
              var map = <String, String>{};
              for (var c in ComicSource.all()) {
                map[c.key] = c.name;
              }
              return map;
            }()),
          },
        ).toSliver(),
        SelectSetting(
          title: "Auto Language Filters".tl,
          settingKey: "autoAddLanguageFilter",
          optionTranslation: {
            'none': "None".tl,
            'chinese': "Chinese",
            'english': "English",
            'japanese': "Japanese",
          },
        ).toSliver(),
        SelectSetting(
          title: "Initial Page".tl,
          settingKey: "initialPage",
          optionTranslation: {
            '0': "Home Page".tl,
            '1': "Favorites Page".tl,
            '2': "Explore Page".tl,
            '3': "Categories Page".tl,
          },
        ).toSliver(),
        SelectSetting(
          title: "Display mode of comic list".tl,
          settingKey: "comicListDisplayMode",
          optionTranslation: {
            "paging": "Paging".tl,
            "Continuous": "Continuous".tl,
          },
        ).toSliver(),
      ],
    );
  }
}

class _ManageBlockingWordView extends StatefulWidget {
  const _ManageBlockingWordView();

  @override
  State<_ManageBlockingWordView> createState() =>
      _ManageBlockingWordViewState();
}

class _ManageBlockingWordViewState extends State<_ManageBlockingWordView> {
  @override
  Widget build(BuildContext context) {
    assert(appdata.settings["blockedWords"] is List);
    return PopUpWidgetScaffold(
      title: "Keyword blocking".tl,
      tailing: [
        TextButton.icon(
          icon: const Icon(Icons.add),
          label: Text("Add".tl),
          onPressed: add,
        ),
      ],
      body: ListView.builder(
        itemCount: appdata.settings["blockedWords"].length,
        itemBuilder: (context, index) {
          return ListTile(
            title: Text(appdata.settings["blockedWords"][index]),
            trailing: IconButton(
              icon: const Icon(Icons.close),
              onPressed: () {
                appdata.settings["blockedWords"].removeAt(index);
                appdata.saveData();
                setState(() {});
              },
            ),
          );
        },
      ),
    );
  }

  void add() {
    showDialog(
      context: App.rootContext,
      builder: (context) => _AddKeywordDialog(
        existing: List<String>.from(appdata.settings["blockedWords"]),
        onAdd: (keyword) {
          appdata.settings["blockedWords"].add(keyword);
          appdata.saveData();
          setState(() {});
        },
      ),
    );
  }
}

const _explorePageKeySep = '\u001f';

String explorePageSettingKey(String sourceKey, String title) =>
    '$sourceKey$_explorePageKeySep$title';

String? explorePageTitleFromSettingKey(String key) {
  final index = key.indexOf(_explorePageKeySep);
  if (index < 0) return null;
  return key.substring(index + 1);
}

List<String> normalizeExplorePageSettingKeys(
  List<String> stored,
  Map<String, String> pages,
) {
  final result = <String>[];
  for (final key in stored) {
    if (key.isEmpty) continue;
    if (pages.containsKey(key)) {
      if (!result.contains(key)) result.add(key);
      continue;
    }
    for (final pageKey in pages.keys) {
      if (explorePageTitleFromSettingKey(pageKey) == key &&
          !result.contains(pageKey)) {
        result.add(pageKey);
      }
    }
    // Keep composite keys for sources that are not loaded yet so opening the
    // filter cannot drop their saved explore pages.
    if (explorePageTitleFromSettingKey(key) != null && !result.contains(key)) {
      result.add(key);
    }
  }
  return result;
}

List<String> serializeExplorePageSettingKeys(List<String> keys) {
  final result = <String>[];
  for (final key in keys) {
    if (key.isEmpty || result.contains(key)) continue;
    result.add(key);
  }
  return result;
}

/// Resolve stored explore-page settings, including legacy title-only values.
List<String> resolveExplorePageSettingKeys(
  List<String> stored,
  Map<String, String> pages,
) {
  return [
    for (final key in normalizeExplorePageSettingKeys(stored, pages))
      if (pages.containsKey(key)) key,
  ];
}

bool explorePageSettingEnabled(List<dynamic> stored, String settingKey) {
  if (stored.contains(settingKey)) return true;
  final title = explorePageTitleFromSettingKey(settingKey);
  return title != null && stored.contains(title);
}

Widget setExplorePagesWidget() {
  var pages = <String, String>{};
  for (var c in ComicSource.all()) {
    for (var page in c.explorePages) {
      pages[explorePageSettingKey(c.key, page.title)] = page.title.ts(c.key);
    }
  }
  return _MultiPagesFilter(
    title: "Explore Pages".tl,
    settingsIndex: "explore_pages",
    pages: pages,
  );
}

class _AddKeywordDialog extends StatefulWidget {
  const _AddKeywordDialog({required this.existing, required this.onAdd});

  final List<String> existing;
  final void Function(String keyword) onAdd;

  @override
  State<_AddKeywordDialog> createState() => _AddKeywordDialogState();
}

class _AddKeywordDialogState extends State<_AddKeywordDialog> {
  final controller = TextEditingController();
  String? error;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ContentDialog(
      title: "Add keyword".tl,
      content: TextField(
        controller: controller,
        decoration: InputDecoration(
          border: const OutlineInputBorder(),
          label: Text("Keyword".tl),
          errorText: error,
        ),
        onChanged: (s) {
          if (error != null) {
            setState(() {
              error = null;
            });
          }
        },
      ).paddingHorizontal(12),
      actions: [
        Button.filled(
          onPressed: () {
            final keyword = controller.text.trim();
            if (keyword.isEmpty) {
              setState(() {
                error = "Keyword cannot be empty".tl;
              });
              return;
            }
            if (widget.existing.contains(keyword) ||
                widget.existing.contains(controller.text)) {
              setState(() {
                error = "Keyword already exists".tl;
              });
              return;
            }
            widget.onAdd(keyword);
            context.pop();
          },
          child: Text("Add".tl),
        ),
      ],
    );
  }
}

Widget setCategoryPagesWidget() {
  var pages = <String, String>{};
  for (var c in ComicSource.all()) {
    if (c.categoryData != null) {
      pages[c.categoryData!.key] = c.categoryData!.title;
    }
  }
  return _MultiPagesFilter(
    title: "Category Pages".tl,
    settingsIndex: "categories",
    pages: pages,
  );
}

Widget setFavoritesPagesWidget() {
  var pages = <String, String>{};
  for (var c in ComicSource.all()) {
    if (c.favoriteData != null) {
      pages[c.favoriteData!.key] = c.favoriteData!.title;
    }
  }
  return _MultiPagesFilter(
    title: "Network Favorite Pages".tl,
    settingsIndex: "favorites",
    pages: pages,
  );
}

Widget setSearchSourcesWidget() {
  var pages = <String, String>{};
  for (var c in ComicSource.all()) {
    if (c.searchPageData != null) {
      pages[c.key] = c.name;
    }
  }
  return _MultiPagesFilter(
    title: "Search Sources".tl,
    settingsIndex: "searchSources",
    pages: pages,
  );
}

class _ManageBlockingCommentWordView extends StatefulWidget {
  const _ManageBlockingCommentWordView();

  @override
  State<_ManageBlockingCommentWordView> createState() =>
      _ManageBlockingCommentWordViewState();
}

class _ManageBlockingCommentWordViewState
    extends State<_ManageBlockingCommentWordView> {
  @override
  Widget build(BuildContext context) {
    assert(appdata.settings["blockedCommentWords"] is List);
    return PopUpWidgetScaffold(
      title: "Comment keyword blocking".tl,
      tailing: [
        TextButton.icon(
          icon: const Icon(Icons.add),
          label: Text("Add".tl),
          onPressed: add,
        ),
      ],
      body: ListView.builder(
        itemCount: appdata.settings["blockedCommentWords"].length,
        itemBuilder: (context, index) {
          return ListTile(
            title: Text(appdata.settings["blockedCommentWords"][index]),
            trailing: IconButton(
              icon: const Icon(Icons.close),
              onPressed: () {
                appdata.settings["blockedCommentWords"].removeAt(index);
                appdata.saveData();
                setState(() {});
              },
            ),
          );
        },
      ),
    );
  }

  void add() {
    showDialog(
      context: App.rootContext,
      builder: (context) => _AddKeywordDialog(
        existing: List<String>.from(appdata.settings["blockedCommentWords"]),
        onAdd: (keyword) {
          appdata.settings["blockedCommentWords"].add(keyword);
          appdata.saveData();
          setState(() {});
        },
      ),
    );
  }
}
