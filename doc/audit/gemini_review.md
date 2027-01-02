# Gemini 审查说明：漫画源重复加载修复

> 本文档给后续审查 / 修复用。先核对仓库现状，再审查代码。不要把本文中的测试数字、因果判断或“已修复”表述直接当成结论。
>
> 仓库：`/home/viola/venera-prime`  
> 分支：`mt`  
> 审查基线：本地提交 `b2376f3`（`2.9.3-MT`）  
> 本次提交：`f818115` 漫画源重复加载修复  
> 原始计划：`doc/audit/review-followup-plan-2026-12-31.md`（下文附录全文）

## 任务

用户反馈：安装 / 更新到当前 `2.9.3-MT` 后，原来的 6 个漫画源变成了 12 个。用户原话是“漫画源被加载了两次”。

请同时审查两件事：

1. 本次 `f818115` 是否真正消除了漫画源重复登记，有没有引入新的装载、重载、释放或测试问题。
2. 附录中的原始计划 `doc/audit/review-followup-plan-2026-12-31.md`：哪些项已经在 `b2376f3` 及更早提交里做完，哪些仍未完成，哪些勾选状态已经过时。

确认缺陷后直接修，不要只写评论。计划里的行号来自基线 `4d2084d`，不能直接当当前行号用。计划文件里阶段二的 P2 条目目前仍全部是 `[ ]`，但 `b2376f3` 声称已经做完剩余审查修复。必须以当前代码核对，不能只看勾选。

## 用户侧现象

- 更新前：用户已安装 6 个漫画源。
- 更新后：列表变成 12 个，数量正好翻倍。
- 真机日志、截图、是否开启 WebDAV、是否点过“重新加载漫画源”，本次都没有拿到。
- 当前没有连接 ADB 设备。`adb devices` 为空。

因此，“6 变 12”目前只在单元测试里复现了“同一批脚本被登记两次”，还没有在用户设备上复验。

## 已复现的缺陷

在修复前，下面两条路径都会把 6 个脚本变成 12 条 `ComicSource`：

1. `ComicSourceManager.init()` 与 `ComicSourceManager.reload()` 同时执行
2. 两次 `ComicSourceManager.reload()` 同时执行

单独执行一次 `reload()` 时，结果是 6 个，不会翻倍。

复现命令：

```bash
export PATH="/home/viola/.local/flutter-3.50.4/bin:$PATH"
export NO_PROXY=127.0.0.1,localhost
export XDG_CONFIG_HOME=/tmp
flutter test --no-pub test/comic_source_load_dedup_test.dart
```

修复前，后两个 overlapping 用例失败，实际长度为 12。修复后，该文件 3 个用例通过。

## 原因判断

`ComicSourceManager.doInit()` 会扫描 `${App.dataPath}/comic_source/*.js`，解析后直接 `_sources.add(source)`。它原来既不清空已装入列表，也不按 `key` 去重。

`reload()` 会先清空再 `doInit()`，但 `init()` / `reload()` 之间没有互斥。两条装载路径重叠时：

1. 两边都会看到同一批 `.js` 文件
2. `ComicSourceParser.parse()` 的“key 已存在”检查发生在写入 `_sources` 之前
3. 两边都可能在对方写入前通过检查
4. 两边都执行 `_sources.add(source)`
5. 6 个文件变成 12 条记录

顺序执行时，第二次 `parse()` 通常会因为 key 已存在而失败，所以不一定翻倍。翻倍需要装载重叠。

启动路径在 `lib/init.dart`：首次走 `manager.init()`，失败重试走 `manager.reload()`。`reload()` 的其他调用点包括：

- `lib/utils/data.dart`：备份恢复且替换了 `comic_source` 后 `reload()`
- `lib/pages/comic_source_page.dart`：编辑源文件后重载
- `lib/pages/settings/debug.dart`、`lib/components/window_frame.dart`：手动重载

`DataSync` 在启用时会于构造阶段调用 `downloadData()`，恢复备份时可能走到 `ComicSourceManager().reload()`。这是一个可疑的启动重叠来源，但还没有用用户数据证实。

`b2376f3` 把每个源改到独立 JS 运行时后，单个源解析更慢，启动装载窗口更长，重叠更容易出现。这能解释为什么问题在这次更新后被用户看到，但不是已经在真机上核对过的结论。

## 本次改动

未改版本号。`pubspec.yaml` 仍是 `2.9.3-MT+293`，`lib/foundation/app.dart` 仍是 `2.9.3-MT`。

### `lib/foundation/comic_source/comic_source.dart`

- `ensureInit()` 与 `reload()` 进入同一条装载队列，避免 `init` / `reload` 交叉执行。
- `doInit()` 开始时释放并清空已装入源，避免失败重试或重复进入时在旧列表上继续追加。
- 装载写入改为 `_addLoadedSource()`：相同 `key` 不再追加第二条，并释放被丢弃实例的运行时。
- `reload()` 成功后调用 `completeInit()`，避免“先 reload、后 init”再次装载。
- `add()` 遇到相同 `key` 时改为替换，并释放旧实例运行时。

### `lib/utils/init.dart`

- 新增 `completeInit()`，供 `reload()` 标记初始化完成。
- 新增 `@visibleForTesting resetInitForTesting()`，让回归测试能在单例上重新走 `init()`。

### `test/comic_source_load_dedup_test.dart`

- 单次装载 6 个脚本，结果必须是 6。
- `init()` 与 `reload()` 重叠后，结果必须是 6，且 key 不重复。
- 两次 `reload()` 重叠后，结果必须是 6，且 key 不重复。

## 请重点审查的风险

这些点不要默认已经正确。

1. **装载队列是否覆盖全部入口**  
   `doInit()` 本身不入队。现在依赖 `ensureInit()` 和 `reload()` 入队。检查是否还有代码直接调用 `doInit()`，或绕过队列改 `_sources`。

2. **`add()` / `remove()` / `replace()` 与装载并发**  
   安装漫画源走 `ComicSourceManager().add()`，不在装载队列里。如果用户在 `doInit()` 扫描期间安装或删除源，仍可能出现丢失、替换或运行时被提前释放。请判断这是不是必须一起修。

3. **`doInit()` 开头清空列表的副作用**  
   以前 `init()` 不会清掉已经 `add()` 进去的测试假源。现在一旦真正执行 `doInit()`，内存中的源会被全部释放。全量测试已通过，但仍要确认有没有依赖“init 前先 add 假源”的路径。

4. **`add()` 从追加改为同 key 替换**  
   这改变了旧行为。确认安装、更新、测试假源有没有依赖“同一个 key 可以同时存在两条”。

5. **`completeInit()` 与失败重试**  
   `reload()` 只有在 `doInit()` 成功返回后才 `completeInit()`。确认 `doInit()` 中途抛错、部分源解析失败、以及 `lib/init.dart` 的 retry `reload()` 之后，`_isInit`、`isReady`、`isInitializing` 仍然一致。

6. **`resetInitForTesting()` 放在通用 `Init` mixin 上**  
   所有使用 `Init` 的管理器都获得了这个测试方法。确认没有生产代码调用它，也没有把其他管理器的初始化状态意外清掉。

7. **队列失败后是否还能继续装载**  
   `_enqueueLoad()` 用 `catchError` 吞掉前一次失败，只为让后续装载继续。确认调用方仍能收到原始错误，且失败不会把队列卡死。

8. **解析期重复 key 检查仍然不是并发安全的**  
   `parser.dart` 仍在 `ComicSource.all()` 上检查 key。现在主要靠队列和 `_addLoadedSource()` 兜底。如果以后有人再次让两条装载并行，解析器本身仍可能先创建出两份运行时。

9. **真机触发条件未证实**  
   请不要把“WebDAV 恢复与启动装载重叠”写成已证实原因。它只是与代码路径相符的候选。若用户没开同步，也要继续找其他重叠调用。

10. **旧 debug 包不含本次修复**  
    `build/release-assets/venera-prime-mt-2.9.3-MT-arm64-v8a-debug.apk` 是修复前构建的。不能用它验证这次改动。

## 建议复查步骤

1. 阅读本次提交 diff，不要只看本文。
2. 对照附录原始计划，逐项核对当前代码，不要沿用计划文件里的旧行号和旧勾选。
3. 再跑：
   - `flutter test --no-pub test/comic_source_load_dedup_test.dart`
   - `flutter test --no-pub test/comic_source_isolated_runtime_test.dart`
   - `flutter test --no-pub`
   - `PRIME_NATIVE_ZIP_TEST=1 flutter test --no-pub test/data_backup_test.dart`
4. 如继续改代码，补上你认为缺失的并发用例，例如装载过程中 `add()` / `remove()`。
5. 有设备时，用包含本次修复的 debug 包装到原 6 源环境，确认冷启动、覆盖安装、手动重载、备份恢复后都仍是 6 个，而不是 12 个。
6. 不要升版、不要打正式发布包、不要推送，除非用户另行明确要求。用户此前要求先打测试包，不是 release 包。

## 本次实际验证

环境：Flutter `3.50.4`，`PATH` 含 `/home/viola/.local/flutter-3.50.4/bin`，`NO_PROXY=127.0.0.1,localhost`，`XDG_CONFIG_HOME=/tmp`。

- `dart analyze lib/foundation/comic_source/comic_source.dart lib/utils/init.dart test/comic_source_load_dedup_test.dart`：无问题
- `flutter test --no-pub test/comic_source_load_dedup_test.dart test/comic_source_isolated_runtime_test.dart test/issue91_core_test.dart`：通过
- 全量 `flutter test --no-pub`：**848** 通过，**16** 跳过
- `PRIME_NATIVE_ZIP_TEST=1 flutter test --no-pub test/data_backup_test.dart`：**2/2** 通过

未执行：

- 真机覆盖安装与 6 源复验
- 重新构建包含本次修复的 debug APK
- release APK
- 推送远程

`b2376f3` 当时记录的全量结果是 845 通过、16 跳过。本次多出的 3 个通过项来自新增的 `comic_source_load_dedup_test.dart`。

## 前序提交，供对照

`b2376f3` `[2.9.3] fix: isolate comic-source runtimes and finish remaining review repairs`

该提交很大：124 个文件，约 +10092 / -3553。主要内容是按源独立 JS 运行时、剩余审查修复，以及把版本升到 `2.9.3-MT`。用户随后用测试包装机，并报告漫画源数量翻倍。审查本次修复时，请同时确认独立运行时改动没有另外造成“磁盘上出现双份脚本”或“界面把同一源画了两次”。本次单元测试只证明了内存列表会在重叠装载时翻倍；没有检查用户设备上的 `comic_source` 目录。

## 约束

- 先读 `AGENTS.md` 与 `doc/release/release-policy.md`。
- 不要擅自升版、关闭 issue、改已有 Release、推送或发布。
- 真机集成测试必须使用独立 applicationId 的测试包，并先用 `aapt dump badging` 核对包名。
- 测试命令沿用上面的 Flutter 路径和环境变量。

## 附录：原始计划全文

下面全文照录 `doc/audit/review-followup-plan-2026-12-31.md`。这是 2026-12-31 的原始后续计划，不是按当前 `HEAD` 重写后的状态。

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

## AI 参与披露

- **AI 模型**：Grok 4.7
- **参与范围**：复现漫画源重复加载、编写回归测试、实现装载串行化与去重、运行自动化测试、撰写本审查说明，并附录 2026-12-31 原始后续计划。具体型号以外的训练细节未提供。
