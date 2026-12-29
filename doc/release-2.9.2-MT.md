# Venera Prime 2.9.2-MT

> **Venera Prime MT 2.9.2-MT**：基于 `v2.9.1-MT`（`85c9685`）的独立共存版本（包名 `com.github.wgh136.venera.prime.mt`，桌面图标与多任务全览标题均为 `Venera Prime MT`，可与官方版 `com.github.wgh136.venera.prime` 共存）。本版本为 MT 分支自行构建，非上游官方发布。
>
> **兼容性提示**：由于本版本更新了 Flutter、AGP / Gradle / Kotlin 及 PDFium 等构建组件，部分设备、系统版本或插件场景可能出现兼容性问题，欢迎反馈并附上版本号、设备/系统信息与相关日志。

## 本次更新

- **消除 SAF 主线程线性扫描与 120Hz 翻页卡顿（`b4fe324`）**：
  - 新增线程安全、有界 LRU 的 `SafDirectoryCache`（含 `dirVersions` / `globalVersion` 与 `putListingIfCurrent()` 防旧扫描覆盖），在 `_list()`、`loadChildren()`、`scanComicDirectory()`（要求 `docId` 完整）填充缓存，并在创建/写入/重命名/删除/拷贝等变更时精准失效。
  - `resolveNode()` 复用缓存 `isDir`（去除逐级 `getUriMime()` 查询），`onOpenPath()` 对子项跳过 `existsUri()`（保留 tree root 校验）；`fopen()` 与 `statDoc()` 增加自愈重试（`fopen()` 仅在 `mode == "r"` 且无 `_uriHandles` 冲突时更新句柄 URI）；`file_io.h` 为普通文件增加 `fstat()` `reserve()` 预留提示（上限 `128 MiB`）。
  - 将 `SAFTaskWorker` 升级为双 isolate 最小在途任务池（含轮询平局打破、`onExit`/`onError`/`onDone` 异常处理、`send()` 防护与 10s `readyPort` 超时清理）。
  - 新增共享异步辅助函数 `readLocalFileBytes()`，替换阅读器与图片提供器（`ReaderImageProvider`、`CachedImageProvider`、`ImageFavoritesProvider`、`LocalManager.getImages()`、`images.dart`/`scaffold.dart`/`waterfall.dart`）中的同步 `File(...)` 与冗余 `exists()` 调用。
  - `PhotoViewGallery.builder` 开启 `allowImplicitScrolling: true`；将预加载移出 `builder()` 并以 `_lastPreCacheSignature` 和 `ImageCache.statusForKey` 去重（本地 `file://` 图库模式向前预加载最多 3 页、连续模式最多 2 页）；`AnimatedPositioned.onEnd` 在工具栏关闭时将 `BackdropFilter` 模糊设为 `0`；Android 启用 `GestureBinding.instance.resamplingEnabled = true`。
  - `HistoryManager` 在正常打开与损坏恢复时统一设置 `PRAGMA busy_timeout = 5000;` 与 `PRAGMA journal_mode = WAL;`，并保护 `updateHistory()` 异步错误，修复与并发 `VACUUM INTO` 备份冲突导致的 `database is locked`。
  - 版本号升级为 `2.9.2-MT+292`（`versionCode`：`arm64-v8a` `22922`，`armeabi-v7a` `12921`）。
- **新增本地漫画章节索引（`venera_chapters.json`）重建功能（`b2de504`）**：
  - 在本地页 **顶部 `...` 菜单**（处理全库）、**多选 `...` 菜单** 和 **单本卡片右键/菜单** 中新增「重建章节索引」。
  - 点击后弹出模式选择框（展示去重后的目标漫画数量），默认「**仅补齐缺失**」（保留已有 `venera_chapters.json`），可选「**全部覆盖重建**」（按数据库当前章节名与顺序重写），支持后台运行、进度条、中途取消与汇总提示（区分已写入、已存在跳过、无章节跳过、目录缺失、记录已移除、失败）。
  - 与 `completeTask`/`deleteComicChapters` 共享 `_runChapterMapTask` 按目录串行队列，目录并发变更时按 `current.baseDir` 二次加锁并重读最新记录；`android://` SAF 路径复用单次 `openFileAsyncOrNull` 句柄，解析返回 `null` 时显式计为失败而不静默回退到原始 `dart:io` `File`；无章节记录的漫画（含单话平铺存储的 PDF 导入漫画）安全跳过且不会误删目录内已有映射文件。
  - 补齐 `zh_CN` / `zh_TW` 词条，结果分隔符改为按语言环境选择（避免污染全局标点字典）。
- 本版本包含 [2.9.1-MT](https://github.com/JieZhiF/venera-prime-mt/releases/tag/v2.9.1-MT) 的全部更新。

## 请更新后验证并反馈

- 请关联 issue 的提出者安装本次版本，按原来的复现步骤复查。
- 已解决时，请在原 issue 中确认，并及时关闭尚未关闭的 issue。
- 仍存在时，请在原 issue 提供版本号、系统与设备、漫画源、复现步骤，以及必要的日志或录屏；已关闭的问题也可继续留言或重新打开。
- 日志、截图和录屏请遮盖账号、密码、令牌及 WebDAV 私有地址等敏感信息。
- 关联 issue 不代表所有设备、漫画源及服务端都已验证，也不会自动关闭这些 issue。

### 历史待确认问题

| 相关 issue | 提出者 | 请复查的行为 |
| --- | --- | --- |
| #75 | @Placidh | 此前版本已包含章节内容裁剪相关改动；请升级后按原需求复查只阅读章节中间部分、跳过广告页的行为是否符合预期。 |

## 验证范围

- **静态分析**：改动与新增 Dart 文件经 `flutter analyze` 检查均为 0 error、0 warning（仅既有的 Flutter 3.47+ 弃用 `info`）。
- **自动化测试**（模拟数据与临时目录）：
  - `b4fe324`：9 个 Dart 测试文件（`local_cover_cache_test`、`reader_page_layout_test`、`reader_image_reload_test`、`reader_waterfall_test`、`reader_scrubbing_test`、`reader_book_spread_test`、`saf_download_mode_switch_test`、`saf_download_options_test`、`read_local_file_bytes_test`）**`35/35` 通过**；Kotlin 单元测试 `SafDirectoryCacheTest` **`7/7` 通过**。
  - `b2de504`：4 个 Dart 测试文件（`local_comics_page_test`、`local_chapter_names_test`、`local_comics_sort_test`、`issues_82_83_89_90_test`）**`26/26` 通过**（覆盖补齐/覆盖模式、预取消、记录已移除、SAF `openFile` 返回 `null` 与单次复用、顶部/多选/单卡菜单及空库提示）。
- **双轴 `code-review`**：`b4fe324` 与 `b2de504` 均已执行 Standards + Spec 双轴评审并完成二次修复。
- **构建与签名核验**：本地构建 Android 双 ABI 正式签名 Release 包（未加 `--no-pub`），经 `aapt2 dump badging`、`apksigner verify --print-certs`、`sha256sum` 与 APK 内原生库清单核验（两端均含 `15` 个对应 ABI `.so`）：
  - `venera-prime-mt-2.9.2-MT-arm64-v8a.apk`：`com.github.wgh136.venera.prime.mt`，`versionName=2.9.2-MT`，`versionCode=22922`，`targetSdk=36`，`26,413,469` 字节，SHA-256 `d46d4405595e619a4b40352597c4f4777af4c03802a6ac549636b854e03559bc`。
  - `venera-prime-mt-2.9.2-MT-armeabi-v7a.apk`：`com.github.wgh136.venera.prime.mt`，`versionName=2.9.2-MT`，`versionCode=12921`，`targetSdk=36`，`25,074,263` 字节，SHA-256 `35f91b1d988e6db98001554cf65e3b1efbfe3a9bd1eefc780cdfcf7cfe6c8a6a`。
  - 证书：`CN=Venera Prime MT, O=JieZhiF`（SHA-256 `2e5b162af4da2dc7a806a0d25643ec9fc85270f09f6f66e6e666d639582f7cd5`，与 `v2.9.1-MT` 一致；`versionCode` 高于 `v2.9.1-MT` 的 `12912`/`12911`，支持保留数据覆盖安装）。
- **真机验证与未覆盖**：
  - `b4fe324` 已在平板 `23043RP34C`（`pipa`，Android 14，120Hz，272 页 SAF PDF `乳香四溢的暑假`）对比实测：`Choreographer: Skipped frames` `204/77 -> 0`、`99th percentile` `1,700 ms -> 20 ms`、`Janky frames` `7.50% (6/80) -> 2.34% (10/427)`、末 120 帧最慢 `vsyncDelay` `1,725.3 ms -> 0.0 ms`。
  - 最终 `2.9.2-MT` `arm64-v8a` APK（含 `b2de504`）已覆盖安装至上述平板并保留官方版 `com.github.wgh136.venera.prime`；已确认单话 PDF 漫画执行「全部覆盖重建」时按预期提示「无章节跳过」。
  - **未覆盖**：`armeabi-v7a` 仅完成构建与元数据/签名/原生库核验，未真机安装；多章节漫画在 `android://` SAF 目录下的 `venera_chapters.json` 写入/覆盖尚未真机实测；`x86_64`、iOS、macOS、Windows、Linux 未构建；全量测试套件未重跑。

## AI 参与披露

- **AI 模型**：`Gemini 4 Helium High`。
- **参与范围**：`b4fe324` 与 `b2de504` 的真机排查、方案设计、代码实现、双轴 `code-review` 与二次修复、自动化测试、双 ABI Release 构建核验与本 Release 说明编写发布。
