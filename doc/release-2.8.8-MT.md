# Venera Prime 2.8.8-MT

> **Venera Prime MT 2.8.8-MT**：2.8.7-MT 的补丁版本，仍基于上游 `v2.8.6`（`34d4e63`）的独立共存版本（包名 `com.github.wgh136.venera.prime.mt`，桌面图标与多任务全览标题均为 `Venera Prime MT`，可与官方版 `com.github.wgh136.venera.prime` 共存）。本版本为 MT 分支自行构建，非上游官方发布。本次为 `2.8.8-MT` 补发更新（含 `a1f92c7`、`1a12b53`、`da7c973`）。

## 本次更新

- **冷启动与来源类型复核修复（关联 #91，@suppermanzero）**：
  - 网络下载到本地的 `LocalComic` 保留原始来源 `comicType`，不再被固定当作 `ComicType.local`；修复本地下载条目的收藏/已读角标及加入收藏时的来源类型。
  - 漫画源初始化门控改为仅由首帧 post-frame callback 释放，移除 50ms fallback timer；`ensureComicSourcesInitialized()` 不再绕过首帧门控，headless 模式通过 `init(waitForFirstFrame: false)` 显式立即启动，避免源解析与首帧重叠。
- **冷启动防闪烁、布局稳定与平板侧栏首帧定位（关联 #91，@suppermanzero）**：
  - 新增 `DelayedProgressIndicator`（默认延迟 `200ms`），替代分类、发现、搜索、聚合搜索、收藏及收藏概览在漫画源初始化期的立即转圈，避免快速加载时闪 1–2 帧 spinner。
  - 搜索页统一初始化/错误/就绪的 sliver 结构，按已配置搜索源预留占位高度（空配置时扣除固定 `SliverSearchBar` 高度以对齐空态高度），并在冷启动首次就绪时跳过 `200ms` 搜索选项展开动画；用户主动切换源或勾选聚合搜索时仍保留动画。
  - 收藏概览按已配置网络收藏夹数量预留网格高度（使用共享网格间距常量），未配置网络收藏夹时不再显示初始化转圈。
  - `NaviPane` 首帧直接定位到当前屏幕断点（平板/桌面端直接显示左侧导航栏），修复冷启动时从手机顶部标题栏与底部导航栏动画展开到左侧栏的跳变，并为内容区 `Expanded` 添加稳定 `Key` 以在布局切换时保留页面状态。
  - 主页「漫画源」卡片在初始化或出错且列表为空时隐藏 `0` 计数徽标，并在已配置源的初始化期预留单行标签高度，减少下方卡片位移。
- **设置页清除缓存同时清理内存图片缓存（关联 #49，提出者 @LoliMeoww / 原作者 sakana155）**：
  - 「设置 → 应用 → 清除缓存」在执行 `CacheManager().clear()` 清理磁盘缓存后，同步调用 `PaintingBinding.instance.imageCache.clear()` 和 `clearLiveImages()`，确保异常或纯黑的解码纹理不必重启应用即可清除。注：此前日志核查未见网络或解码报错，真机偶发纯黑图尚未复现，仍待原复现环境升级验证。
- 本版本包含 [2.8.7-MT](https://github.com/JieZhiF/venera-prime-mt/releases/tag/v2.8.7-MT) 的全部更新。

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

- **静态分析**：本次补发涉及的 Dart 文件均已执行 `flutter analyze --no-pub`，0 个问题（`da7c973` 变更的 5 个文件；以及此前 `a1f92c7` 涉及的 10 个文件）。
- **自动化测试**（模拟数据与模拟漫画源，使用临时 `libsqlite3.so` 软链）：
  - `test/issue91_ui_test.dart`：**23/23 通过**（含 `DelayedProgressIndicator` 延迟与销毁取消、`SearchPage` 首帧选项渲染与空配置高度对齐、`FavoritesOverview` 高度预留及 `NaviPane` 首帧断点定位回归）。
  - `test/home_comic_source_card_test.dart` + `test/app_settings_cache_clear_test.dart`：**2/2 通过**（含 `Home` 卡片隐藏 `0` 与精确高度一致、`Clear Cache` 同步清理磁盘与内存 `imageCache`）。
  - `test/explore_initialization_test.dart`、`test/explore_scroll_test.dart`、`test/favorites_menu_test.dart`、`test/home_favorite_navigation_test.dart`：**8/8 通过**；`test/home_favorite_navigation_test.dart` + `test/data_sync_gate_test.dart`：**3/3 通过**。
  - 原 `2.8.8-MT` 提交（`2dc154b`）的测试记录（`issue91` 核心测试、`app_update_test` 等）见此前提交说明；未在 `da7c973` 上重跑完整测试集。
- **构建与签名**：本地构建 Android `arm64-v8a` 与 `armeabi-v7a` 正式签名 Release 包；`aapt2` 核验包名 `com.github.wgh136.venera.prime.mt`、版本 `2.8.8-MT`、versionCode 分别为 `2882` 与 `2881`、应用标签 `Venera Prime MT`；`apksigner` 核验两包使用同一 `CN=Venera Prime MT, O=JieZhiF` 证书（SHA-256 `2e5b162af4da2dc7a806a0d25643ec9fc85270f09f6f66e6e666d639582f7cd5`）；`unzip -l` 核验两包均包含对应 ABI 的 `libflutter.so` 与 `libapp.so`。
- **真机验证**（小米平板 6，`23043RP34C` / Android 14 / `arm64-v8a`，保留数据覆盖安装）：
  - 在 `da7c973` 安装包上测得 **主页（Home）** 初始页冷启动 3 次 `am start -W` TotalTime 为 `495 / 482 / 509 ms`（带录屏 1 次 `676 ms`）；逐帧核查录屏确认左侧导航栏首帧已就位、无手机顶栏/底栏闪现与左侧展开动画、`漫画源` 卡片无 `0` 闪烁且预留 1 行标签高度、`图片收藏 3` 视觉位置稳定，无源初始化转圈或错误空态，`logcat` 无 Flutter/Dart 异常。
  - 稍早构建（`a1f92c7` 前后）已分别录屏冷启动核查 **分类**（`555 / 455 / 481 / 496 ms`）、**收藏**（`559 / 530 ms`，录屏 `582 ms`）、**探索**（录屏 `558 ms`，确认无错误空态），未在 `da7c973` 上重新逐页录屏。
- **未覆盖**：`x86_64`、iOS、macOS、Windows、Linux 未构建；`armeabi-v7a` 仅做构建与包/签名核验未真机安装；`Clear Cache` 按钮真实设备交互、`#49` 偶发黑图真机复现、搜索/聚合搜索冷启动真机录屏、2.8.6 直升 2.8.8、真实第三方漫画源与 WebDAV 真实账户未验证。

## AI 参与披露

- **AI 模型与工具**：`DeepSeek Flash`（`deepseek-flash`，具体版本未提供）；`Gemini 4 Helium (High)`。
- **参与范围**：`DeepSeek Flash` 完成首版 `2.8.8-MT`（`302d257`、`2dc154b`）的复核修复、测试、构建与发布；`Gemini 4 Helium (High)` 完成本轮补发（`a1f92c7`、`1a12b53`、`da7c973`）的 `#91` 防闪烁与布局稳定修复、`NaviPane` 首帧定位修复、主页 `漫画源` 卡片防闪修复、`Clear Cache` 内存图片缓存清理、双轴代码评审、单元测试、双 ABI 正式构建、小米平板 6 实测、发布说明更新与重发执行。
- 2.8.7-MT 原有改动的 AI 参与披露见 [2.8.7-MT Release](https://github.com/JieZhiF/venera-prime-mt/releases/tag/v2.8.7-MT)。
