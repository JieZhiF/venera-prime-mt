# Venera Prime 2.9.3-MT

> **Venera Prime MT 2.9.3-MT**：基于 `v2.9.2-MT` 的独立共存版本（包名 `com.github.wgh136.venera.prime.mt`，桌面图标与多任务全览标题均为 `Venera Prime MT`，可与官方版 `com.github.wgh136.venera.prime` 共存）。本版本为 MT 分支自行构建，非上游官方发布。
>
> **平台依赖提醒**：本版本新增 `flutter_secure_storage: ^10.3.4`，Linux 构建与运行需要 `libsecret-1-0` / `libsecret-1-dev` 及运行中的 Secret Service（`org.freedesktop.Secret`，如 GNOME Keyring / KWallet）。

## 本次更新

### 全项目代码审查修复与安全加固

- **15 个 P0 与首批 7 个已核实 P1 修复（`bde455d`）**：
  - 安全：漫画源解析器 `parser.dart` 单子路径校验（允许 `foo..bar.js`）；`CookieJarSql` 公共后缀 / IP 校验与 Linux `passCloudflare` host-only 属性保留；`archive_security.dart` 有界流式解压与本地头去重；`comic_source_page.dart` 移除 VS Code `runInShell: true` 并校验 `loginWebsite` origin/host。
  - 数据安全：`history.dart` 损坏恢复同步处理 `-wal`/`-shm` 侧车文件；`cbz.dart` 多章节累计偏移修复；`comic_source_page.dart` 编辑页脏状态保护；`local_comics_page.dart` 批量导出重名去重；`settings/local_favorites.dart` `removeInvalid()` 二次确认；`local_favorites_page.dart` 局部 `selectedLocalFolders` 作用域；`import_comic.dart` `await LocalManager().add()`。
  - 崩溃与高影响 P1：`local_favorites_page.dart` 筛选弹窗 `TabController` 长度；`comic_source_page.dart` Linux WebView 不可用提前返回与防双 pop；`image_favorites_page/type.dart` `TimeRange.end` 使用 `millisecondsSinceEpoch`；`js_engine.dart` 保护 `'settings'` 键；`main.dart` 冷启动 `isAuthPageActive` 与遮罩清理；`follow_updates.dart` `try/finally` 关闭通道与取消排空；`favorites.dart` `addTagTo`/`editTags` 补 `AND type == ?`；`settings/reader.dart` 持久化分漫画设置；`reader/images.dart` + `network/images.dart` 按章节取消与空章节错误态；`components/comic.dart` `ComicTile.block` 安全 toast context。
- **剩余 P1 修复与三项安全加固 Option A（`bf3d87c`）**：
  - **Foundation / JS 隔离（Option A1）**：`JsEngine` 新增不可变 `JsIpcScope`（`forSource` / `fromSourceUrl` / `computeSandbox`）、`JsEngine.createIsolated` 与 `runWithScope`；剪贴板 IPC 默认拒绝；`IsolateJsEngine` 默认运行于 `computeSandbox()`；`js_pool.dart` 改为 `Completer` + 超时 + 错误/退出监听；`headless.dart` 启动失败与参数边界校验；`local.dart` 拒绝 `.`/`..` 章节目录名并延迟 `isDownloaded()` 元数据同步；`image_favorites.dart` isolate 只读打开 `history.db`；`favorites.dart` `moveFavorite()` 事务与计数同步。
  - **漫画源凭据安全存储（Option A2）**：引入 `flutter_secure_storage: ^10.3.4`（`SecureCredentialStore`）；漫画源 `account` 凭据迁移至系统安全存储（先安全写入成功再从 `.data` 剥离，keyring 不可用时保留旧明文不丢数据）；新增 `saveDataWithoutSync()` 并避免仅因凭据写入触发 `DataSync`；`comic_source_page.dart` 重新登录入口同步检查 `source.hasSecureCredentials`。
  - **WebDAV 同步默认脱敏（Option A3）**：`exportAppData(sync: true)` 默认排除 `cookie.db` 及其 `-wal`/`-shm`/`-journal` 侧车文件，并复用 `ComicSource.stripCredentialsFromSourceDataJson` 剥离 `comic_source/*.data` 中的 `account`；同步恢复缺少 `cookie.db` 时保留本地会话；手动本地备份（`sync: false`）保持完整保留 `cookie.db` 与原始 `.data`；非 loopback `http://` WebDAV 端点输出 `Log.warning`。
  - **网络与工具**：`RHttpAdapter` 手动重定向并剥离跨源敏感头 / 精确回填 Cookie；`NetworkCacheManager` 禁存 `no-store`/`private`/`Set-Cookie` 并修复 `HEAD` 复验；`file_downloader` / `ArchiveDownloadTask` 取消与封面边界修复；`cached_image` 并发计数；`local_favorite_image` 原子写与 SHA-256；`image_favorites_provider` 与 `temp_cleanup` 统一兼容 UTF-8 MD5 与旧版 `codeUnits` MD5；`MyLogInterceptor` 表单与敏感字段脱敏；`import_comic` 批量重名去重与 EhViewer 分类校验；`cbz`/`epub` 临时目录原子导出与 `mimetype` 不压缩；`pdf` isolate 错误回传与大图降采样；`data_sync` `dataVersion` 落盘时机、流式上传与下载合并。
  - **组件 / 阅读器 / 页面 / 收藏 / 设置**：补齐 controller / listener / `TapGestureRecognizer` 释放、`mounted` 与 `hasClients` 守卫；修复阅读器空章节索引与手势指针集合计数、`TimeRange.fromString` 拒收 `"null"` 导致预设范围重置、`webview` `isInspectable: kDebugMode` 与 scheme 校验、`explore_page`/`categories_page` 加载与 `TabController` 释放、`settings/reader` 作用域统一、`settings/app` WebDAV 回滚与密码掩码。
- **按源独立 JS 运行时与剩余审查修复**：
  - 每个漫画源使用独立 `JsEngine.createIsolated` 运行时，并在 Dart 侧绑死 `sourceKey`。解析时只实例化一次源类；构造函数可通过 `this.key` 读写自己的数据，随后再收紧到对应源。Cookie 域名按 `url` + `loginWithWebview.url` + 可选 `allowedCookieDomains` 观察告警，当前仍允许未声明主机。剪贴板保持默认拒绝。
  - 继续修复 Foundation、网络、工具、组件、阅读器、页面、收藏与设置中的 P2 问题，包括收藏计数、历史分组字段、下载封面原子写入、代理字符串解析、探索页按 `(sourceKey, page.title)` 建键、本地体积失败仅在显式刷新时重试，以及窗口关闭仅在 `windowManager.close()` 失败时 `exit(0)`。
  - 复查后继续修复：Windows 分享临时文件保留到分享目标读取完成；未加载漫画源的探索页设置不会在打开筛选框后被写丢；压缩包大小探测在服务器忽略 Range 时立即取消响应流；并发 JS `dart:io` 请求复用同一 Dio；章节导航会检查同一 URL 的全部缓存变体；自定义图片处理函数在仍有页面使用时不会被提前释放。
  - 版本号升级为 `2.9.3-MT+293`。Android 分包 `versionCode` 继续沿用 `2.9.2-MT` 的 ABI 分段规则，保证高于已发布的 `22922` / `12921`。

### Issue 后续修复与改进（`51c7571..c6e9b34`）

- **Issue #100 排序迁移与按字段记住方向（`4d2084d`、`c6e9b34`）**：
  - `4d2084d`：支持按字段记住排序方向、默认名称排序与串行保存队列。
  - `c6e9b34`：收窄 `_resolveInitialSortType()` 一次性迁移范围——仅在 `local_sort` 为 `null` 或空字符串时迁移至 `LocalSortType.name`，保留用户显式选择并确认过的 `time_desc`（仍写入 `local_sort_migrated_name_v1 = true`）。
- **Issue #99 导入暂存清理与 `*_old` 备份隔离（`c369c74`、`c6e9b34`）**：
  - `c369c74`：分阶段导入清理，以及紧凑卡片与排序改进（#101）。
  - `c6e9b34`：复制导入替换同名目录后写入 `.venera_import_backup` 标记（重命名失败或 `CommittedImportDir.rollback()` 时自动删除）；`LocalManager.refresh()` 与 `_looksLikeExistingLibrary()` 跳过带标记目录及同级存在 `<base>` 的 `<base>_old` / `<base>_old(<n>)` 备份目录（避免误伤独立存在的 `*_old` 漫画）；清理界面新增 `TempCleanupCategory.importBackups`（`safeByDefault: false`，删除需二次确认），不计入也不参与「重新扫描入库」；补齐 `zh_CN` / `zh_TW` 词条。
- **阅读器与 CI**：
  - `3314dee`、`362dd3d`：图库模式相邻页复用 `PhotoViewController` 并封装控制器与缩放状态。
  - `101809f`：Android 构建 CI 升级 JDK 至 21 以适配 AGP 9 lint。
- 本版本包含 [2.9.2-MT](https://github.com/JieZhiF/venera-prime-mt/releases/tag/v2.9.2-MT) 的全部更新。

## 请更新后验证并反馈

- 请关联 issue 的提出者安装本次版本，按原来的复现步骤复查。
- 已解决时，请在原 issue 中确认，并及时关闭尚未关闭的 issue。
- 仍存在时，请在原 issue 提供版本号、系统与设备、漫画源、复现步骤，以及必要的日志或录屏；已关闭的问题也可继续留言或重新打开。
- 日志、截图和录屏请遮盖账号、密码、令牌及 WebDAV 私有地址等敏感信息。
- 关联 issue 不代表所有设备、漫画源及服务端都已验证，也不会自动关闭这些 issue。

## 验证范围

- **静态分析**（Flutter `3.50.4`）：本轮修改与新增 Dart 文件检查为 0 error、0 warning（仅既有 `deprecated_member_use` 等 `info`）。
- **自动化测试**（模拟数据与临时目录）：
  - 全量 `flutter test --no-pub`：**845** 通过，**16** 跳过。
  - `PRIME_NATIVE_ZIP_TEST=1 flutter test --no-pub test/data_backup_test.dart`：**2/2** 通过。
- **尚未验证**：Android 正式包构建结果见本次本地构建记录；真机覆盖安装、`flutter_secure_storage` 的 Android Keystore / Linux keyring 迁移、WebDAV 真实账户同步、以及 `armeabi-v7a` 真机安装尚未执行。GitHub CLI 当前未登录，历史 issue 的 OPEN/CLOSED 状态未在本次重新核对，因此未列入历史待确认表。`x86_64`、iOS、macOS、Windows、Linux 未构建。

## AI 参与披露

- **AI 模型**：`Gemini Helium (High)`。
- **参与范围**：`bde455d`、`bf3d87c`、`c6e9b34` 的代码审查、问题修复、Option A 安全加固、简繁词条补全、独立核验测试、Issue 回复与本草稿文档编写。
- **AI 模型**：`Grok 4.7`。
- **参与范围**：按源独立 JS 运行时接线、P2/P3 与复查缺陷修复、自动化测试、版本号与本说明更新，以及本地 Android 构建核验。
