# Venera Prime 2.8.6

> **Venera Prime MT 2.8.6**：基于上游 `v2.8.5`（`d119763`）构建的独立共存版本（包名 `com.github.wgh136.venera.prime.mt`，桌面图标与多任务全览标题均为 `Venera Prime MT`，可与官方版 `com.github.wgh136.venera.prime` 共存）。

## 本次更新

- **下载队列调度与并发上限 #80**（@suppermanzero）：下载队列改为按源调度（跨源并行、同源串行），不再只恢复队首任务。新增「最大同时下载数」设置（默认 `5`，`0` 表示不限），支持全局暂停/继续与手动暂停状态持久化；下载页顶部显示总速度与运行任务数，每个任务显示当前章节与页进度。手动启动单个任务可突破并发上限并让同源正在运行的任务让位，出错任务不会在其他任务完成后自动启动。
- **章节图集懒加载与预取 #80**（@suppermanzero）：多章下载启动时不再一次性请求全部章节的 `loadComicPages`，改为当前章进入下载时请求，并按下载设置中的「章节预取窗口」（默认 `1`，可调 `1–2`）提前预取后续章节图片地址列表。同一任务同一时刻仅发一个图集请求，取消、暂停或重试会作废旧预取，恢复任务保留已加载图集与页数。
- **下载失败明细与单页/单章重试 #80**（@suppermanzero）：将失败项按类型、章节与页码持久化到队列（移除图片 URL 避免泄露临时链接或膨胀队列文件）。下载页错误弹窗列出具体失败项并支持单页重试、单章重试与重试全部；单页重试仅清除该页错误，保留其他失败项。
- **追加下载**：对已有章节下载任务的漫画点击下载时会进入追加模式，已下载与队列中的章节标记为不可重复选择，确认后仅合入新增章节而不中断当前章。
- **滑动选章边缘自动滚动修复**：修复上游 `d4601ff` 在 `onLongPressMoveUpdate` 持续微动时反复取消并重建定时器、导致拖到列表边缘不自动滚动的问题（关联 PR #72 回归），并补充持续微动回归测试。
- **非空父目录迁移与已有下载选择 #80**（@suppermanzero）：选择非空父目录时默认创建独立 `VeneraPrime` 子目录（忽略 `.nomedia` 等标记文件）；检测到已有书库时弹窗选择「使用已有书库」或「创建独立目录」（同名时递增为 `VeneraPrime (2)` 等，不嵌套 `VeneraPrime/VeneraPrime`）。切换目标目录时若旧目录已有下载，新增「迁移 / 不迁移 / 取消」三选项，选「不迁移」仅切换路径并保留旧文件。迁移校验文件数与总字节数后再提交路径切换，旧目录清理失败会明确提示而非静默忽略。
- **恢复默认内置路径与 SAF 回迁修复**：设置 → 应用中新增「恢复默认内置路径」，便于在 Android 上切回 `files/local`；若内置目录已有文件则提示直接切换。同时修复 `copyDirectoryIsolate` 子 Isolate 缺少 `SAFTaskWorker().init()` 导致无法从 `android://`（SAF）迁回本地目录的问题。
- **SAF 下载性能优化（原生中转 + 跨章节双缓冲批量搬运）**：Android SAF 路径下载图片时先写入原生 `cache/saf_download_staging/<key>/active/<chapter>`；在章节完成边界攒满 `150` 张或 `60 MB`（或全部章节完成）时，原子切换至 `flushing` 并由 Kotlin 后台 `8` 线程通过 `startCopyToSaf` 跨章节批量搬入 SAF（状态轮询 `0.1s`），同时下一批继续下载。`startCopyToSaf` 建目录改为先查后建避免重名目录，搬运前仅列举一次 SAF 根目录，新章节跳过多余 `fileSizes`。在小米平板 6 上测试同一本 98 章 / ~865 MiB 漫画，章节阶段从 `83.8s`（`10.74 MB/s`）降至 `47.09s`（`18.37 MB/s`）。
- **日志双文件独立轮转与异步刷盘 #80**（@suppermanzero）：内存日志上限保持 `500` 条；普通日志 `logs.txt` 上限调整为 `1 MB`（超限轮转覆盖 `logs.old.txt`）；错误日志独立写入 `errors.txt`，上限 `4 MB`（超限轮转覆盖 `errors.old.txt`），避免普通请求日志冲掉错误记录。日志改为内存缓冲与异步批量刷盘以消除 UI 主线程 I/O 阻塞；清除日志时同步删除四个文件，Debug 页提供「记录 Network 成功日志」开关（默认开启，关闭后仍记录 `>=400` 与 `onError`）。
- **Debug 统计面板与诊断工具**：设置 → Debug 新增运行与存储路径状态、下载队列与并发信息、`SAF-Batch`/章节性能明细（下载耗时/均速、单页写均与 P90、搬运耗时/均速、端到端均速、重试/跳过）、日志大小与本会话分项计数、`ImageCache` 与按需磁盘缓存测量，以及查看 `errors.txt`、复制诊断快照、刷盘/清空日志、清理 `ImageCache` 与 `staging` 残留操作。`LogsPage` 菜单同步增加「查看错误日志」。
- **底部提示与弹窗避让系统导航栏 #80**（@suppermanzero）：`showToast` / `showMessage` 底部偏移加入 `MediaQuery.padding.bottom` 并支持额外 `bottomPadding`，搜索页源选择提示增加额外偏移，删除章节弹窗底部按钮补齐底部安全区内边距。
- **手动导入备份完整恢复 #80**（@suppermanzero）：手动导入不再套用 WebDAV 同步排除字段，仅保留 `deviceId` 等本机字段；旧备份缺失或为 `null` 的新设置自动回填默认值，导入完成后展示恢复数量、保留字段与被丢弃的非法字段。WebDAV 同步规则保持不变。
- **本地漫画删除选项记忆与默认**：删除本地漫画弹窗默认勾选「同时删除磁盘上的文件」、默认不勾选「删除本地收藏和历史记录」，并在点击确认后记住上次选择（取消不改写历史选择）。
- **WebDAV 扫码与防误覆盖**：两个摄像头扫码入口导入配置后均弹窗三选一：**跳过 / 上传 / 下载（高亮）**。扫码时暂不开启自动同步，选「跳过」保持关闭以免后续改动误覆盖云端数据；上传前若检测到云端备份版本号高于本机，自动上传直接拦截并记录警告，手动上传（扫码弹窗、WebDAV 设置页、首页同步按钮）弹出二次确认，提供「取消 / 仍要上传 / 下载（高亮）」。
- **详情页与 `LoadingState` 销毁后 `setState` 防护 #81**（@suppermanzero）：在 `_ComicPageState.update()` 入口、`_ComicPageState.onDataLoaded()` 的 `await loadFolders(...)` 后，以及 `LoadingState.retry()` 和 `initState()` 的异步回调中补齐 `if (!mounted) return;`，避免请求返回前退出页面触发 `State.setState` 空值异常。
- **多任务全览标题同步**：`MaterialApp.title` 设为 `Venera Prime MT`，与桌面图标名称保持一致。

## 请更新后验证并反馈

请相关问题的提出者安装 2.8.6，按原步骤复查。若已解决，请在原 issue 确认并关闭仍开放的条目。若问题仍在，请补充版本、系统与设备、漫画源、操作步骤和必要的日志或录屏。已关闭的条目也可留言或重新打开。

请遮盖账号、密码、令牌和 WebDAV 私有地址。关联 issue 不会自动关闭问题，也不代表所有设备、漫画源和服务端均已验证。

## 附件与校验

| 文件 | 架构 | versionCode | 签名 | 文件 SHA-256 |
| --- | --- | :---: | --- | --- |
| `venera-prime-mt-2.8.6-arm64-v8a.apk` | `arm64-v8a` | `2862` | Release（`CN=Venera Prime MT, O=JieZhiF`） | `13ceb6555ae5dc140604e5605af28a0d5ea9c9d1a1caa58c6046438b6124764c` |
| `venera-prime-mt-2.8.6-armeabi-v7a.apk` | `armeabi-v7a` | `2861` | Release（`CN=Venera Prime MT, O=JieZhiF`） | `b70249da5ea3da62a4f8ff63a2b63afab2d1a5df1d99e0a219b462bb15d06b66` |

- **签名证书 SHA-256 指纹**：`2E:5B:16:2A:F4:DA:2D:C7:A8:06:A0:D2:56:43:EC:9F:C8:52:70:F0:9F:6F:66:E6:E6:66:D6:39:58:2F:7C:D5`
- **升级提醒**：本版为首次使用正式签名的发布包；若设备此前安装的是 debug 签名测试包，请先备份数据后卸载重装。

## 验证范围

使用 Flutter 3.41.4 / Dart 3.11.1（Linux / WSL）执行静态分析、单元测试与 Android 双架构正式签名 Release 构建：

- **已验证**：
  - `dart analyze`：本轮全部改动与新增 Dart 文件均为 `No issues found!`，`assets/translation.json` JSON 校验通过；
  - `flutter test`：队列调度、章节懒加载与追加下载、双文件日志轮转、备份恢复、目录检测与不迁移切换、滑动选章边缘微动自动滚动、下载重试、WebDAV 备份策略、`LoadingState` `mounted` 保护等相关回归测试通过（各批单测分别为 `32 passed`、`4 passed`、`11 passed / 1 skipped`）；
  - `aapt2 dump badging` & `apksigner verify --print-certs`：`arm64-v8a` 与 `armeabi-v7a` 两个正式包均核验包名 `com.github.wgh136.venera.prime.mt`、标签 `Venera Prime MT`、`versionCode` 与证书 SHA-256 指纹一致；
  - **Android `arm64-v8a` 真机验证**（小米平板 6 `23043RP34C`，先前 debug 签名同源代码包）：双包共存启动、双文件日志轮转（`logs.txt` 1 MB + `errors.txt` 独立记录）、SAF 双缓冲批量搬运速度对比（同一本 98 章 / 2,127 页 / `865.19 MB`：`47.09s` / `18.37 MB/s`）。
- **未验证 / 未构建**：
  - **Windows 版本：未编译、未测试**（WSL Linux 环境不支持交叉编译 Flutter Windows `.exe`，且本机未安装 Windows Flutter / Visual Studio / Cargo 工具链）；
  - **Android `armeabi-v7a`：仅完成正式签名 Release 编译、`aapt2` 与 `apksigner` 核验，未进行真机安装与功能测试**；
  - **iOS / macOS / Linux：未编译、未测试**；
  - 正式签名包尚未在真机上完成从旧 debug 包的迁移/重装、WebDAV 实测上传拦截与多收藏夹详情页退出场景的人工复查。

## AI 参与披露

- **AI 模型与工具**：`Gemini Helium (High)`（`Antigravity`）
- **参与范围**：
  - **代码实现**：修复 PR #72 滑动选章边缘自动滚动回归；实现 Issue #80 全部 7 项需求与追加下载；实现 SAF 原生缓存中转与跨章节双缓冲批量搬运；实现迁移时已有下载可选「迁移 / 不迁移 / 取消」、恢复默认内置路径与 `copyDirectoryIsolate` SAF 初始化修复；实现本地漫画删除选项记忆与默认不勾选收藏/历史；实现双文件独立日志轮转与 Debug 统计面板；实现 WebDAV 扫码三选一弹窗与防误覆盖保护；修复 Issue #81 `mounted` 检查；同步 `Venera Prime MT` 标题与共存构建配置。
  - **排查与性能分析**：无线 ADB 连接小米平板 6，分析掉帧原因（主线程同步日志 I/O 与大目录迁移扫描/清理）、编写外部 ADB 速度监测脚本并结合 Debug Snapshot 与目录时间戳完成四代 SAF 性能对比。
  - **测试与校验**：编写并运行回归单元测试（`issue80_features_test.dart`、`loading_mounted_guard_test.dart` 等）、`dart analyze`、`assets/translation.json` 校验。
  - **构建与发布准备**：生成正式签名密钥并配置本地 `key.properties`（未入库），构建双架构 APK，使用 `aapt2` / `apksigner` 核验并计算 SHA-256，起草本 Release 说明并协助推送 `mt` 分支与发布。
