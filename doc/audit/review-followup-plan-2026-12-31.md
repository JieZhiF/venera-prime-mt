# venera-prime 后续修复计划（2026-12-31）

> 本文档整理自全项目代码审查报告（`lib/` 195 个 Dart 文件，约 82,260 行；原统计 P0 = 15、P1 = 101、P2 = 87）以及本轮 `2.9.3-MT` 修复收尾后的剩余工作。
> 文中标注的行号来自审查基线 `4d2084d`，修复前请先对照当前 `HEAD` 核实。

## 已完成基线（已推送至 `fork/mt`）

- **`bde455d`**：修复全部 **15 个 P0** 与 **7 个首批高影响 P1**。
- **`bf3d87c`**：修复剩余 **P1** 问题，并完成 **Option A1/A2/A3** 安全加固（`JsIpcScope`/`createIsolated`/剪贴板默认拒绝/`computeSandbox`、`flutter_secure_storage` 迁移与 `saveDataWithoutSync`、WebDAV 同步排除 `cookie.db` 并剥离 `account`）。
- **`c6e9b34`**：收窄 **#100** `_resolveInitialSortType()` 迁移范围（仅迁 `null`/空值，保留显式 `time_desc`）；修复 **#99** `*_old` 导入备份不参与重新扫描入库（`.venera_import_backup` 标记、`refresh()` 跳过、`TempCleanupCategory.importBackups` 独立分类与 `zh_CN`/`zh_TW` 词条）。
- **本地未提交文档更新**：`doc/release/release-2.9.3-MT.md`、`doc/guide/import_comic.md`、`doc/guide/js_api.md`、`doc/guide/comic_source.md` 与本计划文件。

---

## 阶段一：架构收尾与发布前核验（建议优先）

- [x] **按源独立 JS 运行时（完成 Option A1 的运行时接线）**
  - 当前 `ComicSourceParser`（`lib/foundation/comic_source/parser.dart`）仍复用共享 `JsEngine()` 默认模式；共享引擎上的 `runZoned`（`runWithScope`）无法可靠覆盖 JS `async/await` / `Promise` 回调，不能替代真正隔离。
  - 方案：按源使用 `JsEngine.createIsolated(scope)` 绑死 `sourceKey`（解决异步归属与跨源数据篡改）；`allowedCookieDomains` 第一阶段先合并 `source.url` + `account.loginWithWebview.url` + 可选源字段 `allowedCookieDomains` 并仅输出 `Log.warning` 观察，确认无误报后再切换为硬拦截。
  - 同步评估剪贴板授权入口（当前默认拒绝）：若存在确需剪贴板能力的合法源，提供显式用户确认弹窗而非放开全局默认权限。
- [x] **全量测试与基线回归核验**
  - 运行全量 `flutter test --no-pub`（在沙箱中需 `NO_PROXY=127.0.0.1,localhost XDG_CONFIG_HOME=/tmp`）与 `PRIME_NATIVE_ZIP_TEST=1 flutter test --no-pub test/data_backup_test.dart`。
  - 排查 `bde455d` 已记录的 `follow_updates_test.dart` 在连续执行时的 `FakeAsync` / `appdata._saveQueue` 既有跨测试卡顿。
- [ ] **`2.9.3-MT` 构建与真机验证**
  - 构建 Android 双 ABI Release APK（`arm64-v8a` / `armeabi-v7a`），核验签名、版本码与原生库清单。
  - Linux 端确认 `libsecret-1-0` / `libsecret-1-dev` 及 `org.freedesktop.Secret` 可用性，验证 `flutter_secure_storage` 写入/读取/keyring 不可用降级。
  - 真机覆盖安装验证：旧明文 `account` 迁移至安全存储且重新登录按钮可用、WebDAV 同步包不含 `cookie.db`/`account` 且恢复时保留本地会话、#100 显式 `time_desc` 保留、#99 `*_old` 备份被 `refresh()` 跳过且清理界面独立展示。
- [ ] **确认并提交文档改动**（`doc/release/release-2.9.3-MT.md` 等）后再推进 `v2.9.3-MT` 发布。

---

## 阶段二：P2 修复清单（按无冲突模块拆分，便于并行推进）

> 若使用多 agent / `/swarm` 并行执行，以下 7 个分组的文件所有权互不重叠，可沿用与 P1 相同的分工模式。

### 1. Foundation（`lib/foundation/*.dart`、`lib/init.dart`）

- [ ] `lib/foundation/favorites.dart:845,864`：`createFolder(renameWhenInvalidName: true)` 循环检查改为 `existsFolder('$prevName$i')`，避免重名冲突报错。
- [ ] `lib/foundation/favorites.dart:1338,1349,1357,1372`：`deleteComicWithId` / `batchDeleteComics` 改用实际删除行数或重算 `counts[folder]`，并在事务提交且无其他文件夹引用 `(id, type)` 后再删封面缓存。
- [ ] `lib/foundation/js_engine.dart:235,251`：`_http` 复用/关闭 `Dio` 与 `IOHttpClientAdapter`，移除无条件 `LogInterceptor()`，修正 `Log.error(title, content)` 反转参数并对敏感信息脱敏。
- [ ] `lib/foundation/js_engine.dart:88,119,307`：`doInit()` 失败时重置 `_closed = true` 并释放半初始化 `_engine`（避免后续 `init()` 静默早退）。
- [ ] `lib/foundation/js_pool.dart:131`：`jsFunc.invoke(message.args)` 包裹 `try/finally { jsFunc.free(); }`；`JSPool.init()` 失败后允许重试（`RetryableInitialization`）。
- [ ] `lib/foundation/app_page_route.dart:280,463`：`_BackSwipeRecognizer._reset()` 保存并传入真实 pointer ID 而非硬编码 `0`，空校验 `implicitView`。
- [ ] `lib/foundation/app.dart:47-48`：`App.locale` 复用 `main.dart` 的安全语言标签解析，避免 `split('-')[1]` 越界。
- [ ] `lib/foundation/image_favorites.dart:95,245,290,368`：保护空列表索引、以 `(eid, ep)` 一致匹配删除、`fromRow` 兼容可空列、单行损坏不应让 `getAll()` 吞掉全部记录。
- [ ] `lib/foundation/history.dart:92,121`：`History.fromMap` 读取 `chapter_group`；`fromRow` 安全处理可空 `readEpisode`。
- [ ] `lib/foundation/local.dart:877`：损坏 DB 恢复 `renameSync` 前先检查 `existsSync()`。
- [ ] `lib/init.dart:136`：保存 Windows 心跳 `Timer.periodic` 引用，避免重试 `init()` 重复创建定时器。
- [ ] `lib/foundation/cache_manager.dart:397-402`：`close()` 用 `try/finally` 包裹对 `_reconciling`/`_cleaning` 的 await，确保 `_closed` 与 `_db.dispose()` 必执行。
- [ ] `lib/foundation/follow_updates.dart:43`：前置检查 `comicSource.loadComicInfo == null`，避免无效 3×2s 重试。

### 2. Source & Network（`lib/foundation/comic_source/**`、`lib/foundation/image_provider/**`、`lib/network/**`）

- [ ] `lib/network/cloudflare.dart:66,134,165-169`：`cookie` 头大小写无关查找；停止记录完整 `<head>` HTML；`evaluateJavascript` 安全转型。
- [ ] `lib/network/cookie_jar.dart:195-206,259`：`delete(uri, name)` 覆盖路径匹配（避免漏删 `/`）；大小写无关处理 `cookie` 头。
- [ ] `lib/network/cache.dart:36,89-96`：转发远端前移除 `cache-time` 内部头；评估缓存键对 auth/header 的区分与防御性拷贝。
- [ ] `lib/network/proxy.dart:30-36,75`：遇到不支持的代理 scheme（如 `socks5://`）或非法配置时记录告警/提示，避免静默直连。
- [ ] `lib/network/file_downloader.dart:111,277,369`：`HEAD` 与单流下载加 `Accept-Encoding: identity`，并在 `HEAD` 405 或缺 `Content-Length` 时回退 `GET`。
- [ ] `lib/network/images.dart:71-76,260`：`cover.` 快捷路径移除 `cid!` 强解包并检查 `comicInfo.error`/防递归；拷贝 `configs['headers']`。
- [ ] `lib/network/download.dart:1390,1405,1748-1775,2144-2168,2254-2260`：统一跳过页计数与完成校验错误文案。
- [ ] `lib/network/download.dart:1997-2002`：封面写入改为临时文件 + 原子替换，防止中断留下损坏文件。
- [ ] `lib/network/download.dart:2739-2747,2989-2999`：`ArchiveDownloadTask._taskKey` 从 31-bit FNV-1a 升级为 SHA-256；`fromJson` 恢复 `_createdDownloadDirectory` 并校验 `archiveUrl` scheme。
- [ ] `lib/foundation/comic_source/parser.dart:105,111,513,566`：修 `line1` 前导空格判定；`minAppVersion`/重复校验前置；空 `categories` 防护；修 `"$name:${tags[i]}"`。
- [ ] `lib/foundation/comic_source/models.dart:201-249,424,508-529`：对齐 `ComicDetails.toJson`/`fromJson` 字段名并补 `stars`/`maxPage`；修空分组 `.reduce`；`PageJumpTarget.parse` 处理缺 `:` 与多 `:`。
- [ ] `lib/foundation/comic_source/source_library.dart:186`：`bindUnassignedSource` 同时拦截 `..` 和 `\`。
- [ ] `lib/foundation/image_provider/base_image_provider.dart:86-94,125`：修复 `"handshake"` 重试位移 bug、`Future.delayed` 响应 `stop`、避免诊断异常被自身 `catch` 吞掉。
- [ ] `lib/foundation/image_provider/history_image_provider.dart:28,99-101`：限制 `_sourceRefreshAt` 静态映射大小；刷新失败不应抑制重试 6 小时。
- [ ] `lib/foundation/image_provider/reader_image.dart:74`：缓存编译后的 `customImageProcessing` JS 函数，避免逐页重复 eval。

### 3. Utils（`lib/utils/**`）

- [ ] `lib/utils/archive_security.dart:205-244`：`extract7z` 在解压前预检 symlink（与 `extractZip` 对齐）。
- [ ] `lib/utils/image.dart:329,368`：JS `emptyImage` 限制最大宽高与非负检查；保护 `newImage == null`。
- [ ] `lib/utils/error_message.dart:17,83`：扩展脱敏正则，覆盖 `Authorization`、`Cookie`、`Set-Cookie` 与敏感查询参数。
- [ ] `lib/utils/temp_cleanup.dart:395,414,618-634`：清理循环内与 `ImportComic.withLibraryLock` 协同避免快照陈旧，保护 `selected_directory` 窗口期。
- [ ] `lib/utils/io.dart:84,455-457,476-481,651,805`：修无扩展名路径 `.extension`；`_finalizer` 传 `recursive: true`；独立 `directAccess` 目录；清理 `saveFile`/Windows 分享临时文件；`sanitizeFileName` 剔除控制字符。
- [ ] `lib/utils/tags_translation.dart:77-78`：修正丢弃返回值的 `text.replaceLast('s', '');`。
- [ ] `lib/utils/latest_chapter.dart:126`：回退循环按累计 `start` 计算而非硬编码 `1`。
- [ ] `lib/utils/channel.dart:21-28,46-49,54-56`：`push()` 唤醒后重检容量并通知 `_pushCompleter`；防止双 `close()` 抛 `StateError`。
- [ ] `lib/utils/volume.dart:22,24`：`onUp!()` / `onDown!()` 改为 `?.call()`。
- [ ] `lib/utils/opencc.dart:16-18`：用 `runes.length != 2` 并 strip `\r`。
- [ ] `lib/utils/natural_sort.dart:16-17,23`：缓存 `RegExp`，大数字用 `BigInt.tryParse`。
- [ ] `lib/utils/ext.dart:64,87`：`subStringOrNull` 补边界检查；修正 `_isURL` 字符类中未转义的 `-|`。
- [ ] `lib/utils/download_backup.dart:51` & `lib/utils/data.dart:302,309,318`：大 SAF 文件避免整包 `readAsBytesSync()`；`_validateBackupSources` 避免重复读取两次文件。

### 4. Components（`lib/components/**`）

- [ ] `lib/components/comic.dart:922,955`：`_ReadingHistoryPainter.paint()` 释放或缓存 `TextPainter`。
- [ ] `lib/components/comic.dart:220,900,1500-1508,1537,1583`：移除 `build()` 中对 `history!.page` 的原地修改；空 `badge` 防护；`ComicList` 移出 `build()` 触发加载并补取消/游标保护。
- [ ] `lib/components/comic.dart:1815,1819`：`RatingWidget` 按 `widget.maxRating` clamp，回调移出 `setState`，补 `didUpdateWidget`。
- [ ] `lib/components/window_frame.dart:85,488,516`：`WindowPlacement.loop()` 补可取消引用与防重入；`loadFromFile()` 用 `(n as num).toDouble()`；评估平滑退出替代直接 `exit(0)`。
- [ ] `lib/components/navigation_bar.dart:193,372,384,594,632,649`：去静态 `panStartAtEdge`；`didPop` 防空与遍历副本；`_SideNaviWidget` 长文本加 `Expanded`/`Flexible`；去掉 `currentState!` 强解包。
- [ ] `lib/components/button.dart:146-149`：`initState` 同步 `widget.isLoading`；补 `Semantics(button: true)` 与键盘激活。
- [ ] `lib/components/scroll.dart:59,250,415-425`：`_isMouseScroll` 改为实例态；隐藏滚动条加 `IgnorePointer`；增加桌面端滑块高度余量。
- [ ] `lib/components/message.dart:24,115-137`：`OverlayWidgetState` 销毁时取消 `showToast` `Timer` 并清理 `OverlayEntry`。
- [ ] `lib/components/js_ui.dart:121`：防止 `_loadingDialogControllers` 未调用 `cancelLoading` 时常驻泄漏。
- [ ] `lib/components/code.dart:181`：缓存 `Highlighter` 与高亮结果，避免光标移动时全量重算。
- [ ] `lib/components/rich_comment_content.dart:107,181`：`handleLink()` 避免无条件 pop；属性解析支持带空格的引号值。
- [ ] `lib/components/select.dart:240`：移除 `AnimatedCheckIconState` 冗余的 `setState(() {})` 监听。
- [ ] `lib/components/flyout.dart:64,72,117`：补 `didUpdateWidget`/`dispose` 解绑并 clamp `left`/`top >= 0`。
- [ ] `lib/components/pop_up_widget.dart:95`：`showPopUpWidget<T>` 返回类型改为 `Future<T?>`。
- [ ] `lib/components/loading.dart:350`：用容差比较代替 `pixels == maxScrollExtent` 触发分页。
- [ ] `lib/components/search_results_list.dart:203`：延后至弹窗退场完成后再 dispose `TextEditingController`。
- [ ] `lib/components/custom_slider.dart:73,134,173`：接入 `focusNode` 键盘/无障碍支持，删除死分支，使用主题色。

### 5. Reader / Comic Details / Image Favorites（`lib/pages/reader/**`、`lib/pages/comic_details_page/**`、`lib/pages/image_favorites_page/**`）

- [ ] `lib/pages/image_favorites_page/image_favorites_item.dart:31,108`：`didUpdateWidget` 刷新 `imageFavorites`；空 `images` 防护。
- [ ] `lib/pages/comic_details_page/thumbnails.dart:31,106`：`didChangeDependencies` 勿重置分页数据；移出 `itemBuilder` 触发加载并补 `mounted`。
- [ ] `lib/pages/reader/reader.dart:572`：`dispose()` 中取消或 flush `_updateHistoryTimer` 与启动延迟回调。
- [ ] `lib/pages/reader/images.dart:1224-1231,1649-1662`：`_ContinuousModeState` 滚动监听更新改为 post-frame，避免 `setState during build`。
- [ ] `lib/pages/reader/comic_image.dart:331`：重试按钮改为调用 `reload()` 以失效损坏缓存。
- [ ] `lib/pages/comic_details_page/comic_page.dart:122-125` & `lib/pages/reader/scaffold.dart:1182-1230`：瀑布流 `selectImage()` 返回实际点击图片索引；抽离重复评论逻辑并对齐 `comment.id != null` 回复判定。

### 6. Top-level Pages（`lib/pages/*.dart`）

- [ ] `lib/pages/local_comics_page.dart:214,316,388,391`：大小排序中对持续失败目录退避，仅在显式刷新时清除 `_failedKeys`（避免重试风暴）。
- [ ] `lib/pages/local_comics_page.dart:1342`：`metaTrailingBuilder` 改用纯布局组件或缓存，避免每次 build 分配 `TextPainter`。
- [ ] `lib/pages/category_comics_page.dart:70,114` & `lib/pages/ranking_page.dart:26`：空 `options` 防护；`data.options` 与 `data.optionsLoader` 均为空时退出加载态。
- [ ] `lib/pages/aggregated_search_page.dart:233`：移出 `build()` 中对 `error` 字段的直接赋值。
- [ ] `lib/pages/webview.dart:103,121`：Windows 单例复用 `WebViewEnvironment`；Android 关闭时恢复进程级 proxy override。
- [ ] `lib/pages/home_page.dart:76,1633`：保护未知 `homeLayout.order` ID；`_ChartLine` 中文标签翻译条件统一为 `languageCode == 'zh'`。
- [ ] `lib/pages/search_page.dart:190,631`：改用 `Uri.tryParse` 并使用搜索快照而非实时 `controller.text`。
- [ ] `lib/pages/main_page.dart:32`：保护 `_observer.routes.last` 为空场景。
- [ ] `lib/pages/source_check.dart:133,178`：移除 `result.imageKey!` 强解包；弹窗关闭时置 `stop = true` 或明确提示后台继续。
- [ ] `lib/pages/comic_source_page.dart:698,1871`：桌面端「Reload Configs」关闭弹窗；`RegExp(item.value['validator'])` 纳入 `try/catch`。
- [ ] `lib/pages/follow_updates_page.dart:205`：收紧日期正则并校验真实日历日期（防 `2026-2-31` 进位）。

### 7. Favorites & Settings（`lib/pages/favorites/**`、`lib/pages/settings/**`）

- [ ] 释放剩余未 dispose 控制器：`favorite_actions.dart:48`、`network_favorites_page.dart:457`、`explore_settings.dart:171,316`、`network.dart:456-457,503`（含 `removeAt`）、`local_favorites_page.dart:260,965`、`setting_components.dart:546`。
- [ ] `lib/pages/favorites/side_bar.dart:179,190` & `lib/pages/favorites/local_favorites_page.dart:829`：`.then(...)` 回调补 `mounted` 守卫。
- [ ] `lib/pages/settings/settings_search.dart:937,943,1185,1191`：补录「Clean import leftovers and temp files」与「Logs, Memory & Cache」检索项。
- [ ] `lib/pages/favorites/favorites_overview.dart:235` & `lib/pages/favorites/side_bar.dart:249`：避免本地收藏夹与漫画源 key 同名时误显示源标题。
- [ ] `lib/pages/favorites/local_favorites_page.dart:1216,1220,1274` & `lib/pages/settings/setting_components.dart:641`：修复窄屏横向溢出与多源复选框缺少滚动容器。
- [ ] `lib/pages/favorites/local_favorites_page.dart:1005,1082`：`_ReorderComicsPage` 改用稳定 `(id, type)` `Key`，反转按钮补调用 `widget.onReorder(comics)`。
- [ ] `lib/pages/settings/explore_settings.dart:201,220,346`：禁止空字符串关键词屏蔽；`setExplorePagesWidget` 按 `(sourceKey, page.title)` 建键避免跨源覆盖。
- [ ] `lib/pages/settings/local_favorites.dart:62,116`：默认/追更收藏夹下拉框同步监听 `LocalFavoritesManager()`。
- [ ] `lib/pages/settings/network.dart:293-305`：`parseProxyString` 改用 `Uri.tryParse` 以兼容含 `@`/`:` 的密码及 IPv6 `[::1]:8080`。
- [ ] `lib/pages/favorites/favorite_actions.dart:339`：`sortFolders()` 取消或无变更时不无条件写回 `folder_order`。

---

## 阶段三：P3 清理与长期治理

- [x] `lib/foundation/log.dart:311`：为 `LogItem` 实现 `operator ==`（或显式字段比较）使去重逻辑生效。
- [x] `lib/foundation/favorites.dart:106,1621`：`tags.removeWhere((e) => e.isEmpty)`；将 `keyword = "%$keyword%"` 移出 `for (var table in folderNames)` 循环。
- [x] `lib/main.dart:327`：`ErrorWidget.builder` 移至启动时设置一次。
- [x] `lib/utils/clipboard_image.dart:20`：`Uint8List.view(data.buffer, data.offsetInBytes, data.lengthInBytes)` 并去强解包。
- [x] `lib/utils/pdf_import.dart:368-376`：记录原生 `encodeJpeg` 回退原因日志。
- [x] `lib/network/app_dio.dart:361` & `cloudflare.dart:48`：评估按 host 收窄 `ignoreBadCertificate`；`CloudflareException` 保留原始 `requestOptions`/`response`/`stackTrace`。
  - 结论：`rhttp` 只有客户端级 `verifyCertificates`，无法按 host 收窄；保持 Debug 全局开关，并补充启用后的风险说明。`CloudflareException` 已保留原始请求元数据。
- [x] **长期架构**：
  - 评估在 `analysis_options.yaml` 逐步启用 `use_build_context_synchronously`、`cancel_subscriptions`、`close_sinks`。
    - 已启用 `close_sinks` 与 `cancel_subscriptions`（后者先修 `app_dio.dart` / `images.dart` 两处）。`use_build_context_synchronously` 仍关闭：当前约 66 处 info，需单独清扫。
  - [x] 将 `settings/reader.dart` 的读写/可见性规则收敛为统一 scope helper，防止后续新增设置项再次绕过分漫画/分设备作用域。
  - 评估将持久化的 `key.hashCode`（`ComicType` ID）升级为稳定哈希方案（需设计旧库迁移策略）。
    - 结论：现有书库、历史、收藏、统计与备份都持久化了旧整数；当前 82 个已知源 key 无碰撞。P3 只记录约束，不改哈希、不做迁移。
- [x] **待人工确认**：`lib/pages/settings/about.dart:86,112` 更新 API 仓库（`JieZhiF/venera-prime-mt`）与项目链接（`venera-app/venera-prime`）是否符合 MT 分支发布预期。
  - 已确认：关于页 GitHub 按钮继续打开上游 `https://github.com/venera-app/venera-prime`。检查更新仍读取 MT 仓库 `JieZhiF/venera-prime-mt`。
