# Venera Prime 2.8.8-MT

> **Venera Prime MT 2.8.8-MT**：2.8.7-MT 的补丁版本，仍基于上游 `v2.8.6`（`34d4e63`）的独立共存版本（包名 `com.github.wgh136.venera.prime.mt`，桌面图标与多任务全览标题均为 `Venera Prime MT`，可与官方版 `com.github.wgh136.venera.prime` 共存）。本版本为 MT 分支自行构建，非上游官方发布。

## 本次更新

- **冷启动与来源类型复核修复（#91 后续）**（@suppermanzero）：
  - 网络下载到本地的 `LocalComic` 保留原始来源 `comicType`，不再被固定当作 `ComicType.local`；修复本地下载条目的收藏/已读角标及加入收藏时的来源类型。
  - 漫画源初始化门控改为仅由首帧 post-frame callback 释放，移除 50ms fallback timer；`ensureComicSourcesInitialized()` 不再绕过首帧门控，headless 模式通过 `init(waitForFirstFrame: false)` 显式立即启动，避免源解析与首帧重叠。
- 本版本包含 [2.8.7-MT](https://github.com/JieZhiF/venera-prime-mt/releases/tag/v2.8.7-MT) 的全部更新；相对 2.8.7-MT 的增量仅为上述复核修复与版本号更新。

## 请更新后验证并反馈

- 请关联 issue 的提出者安装本次版本，按原来的复现步骤复查。
- 已解决时，请在原 issue 中确认；仍存在时，请在原 issue 提供版本号、系统与设备、漫画源、复现步骤，以及必要的日志或录屏。
- 日志、截图和录屏请遮盖账号、密码、令牌及 WebDAV 私有地址等敏感信息。
- 关联 issue 不代表所有设备、漫画源及服务端都已验证，也不会自动关闭这些 issue。

### 历史待确认问题

| 相关 issue | 提出者 | 请复查的行为 |
| --- | --- | --- |
| #75 | @Placidh | 此前版本已包含章节内容裁剪相关改动；请升级后按原需求复查只阅读章节中间部分、跳过广告页的行为是否符合预期。 |

## 验证范围

- 静态分析：本次涉及的 4 个 Dart 文件（`lib/components/comic.dart`、`lib/init.dart`、`lib/headless.dart`、`lib/foundation/app.dart`）执行 `flutter analyze --no-pub`，0 个问题。
- 自动化测试：issue91 相关两个测试文件共 32 项通过（含新增 LocalComic 类型与首帧门控回归测试）；`app_update_test` 12 项通过；`local_comics_page_test`、`local_cleanup_background_test`、`read_later_test`、`favorites_and_follow_enhancements_test` 共 17 项通过；`release_workflow_test` 与 `about_settings_test` 共 12 项通过（版本号/发布说明一致性、About 页与 Telegram 群名称未改动）。以上均为单独运行时通过；曾把 issue91 与 app_update 测试放在同一命令并行执行一次，UI 测试出现 2 项 pending Timer 失败，单独重跑通过，未复现。未在完整测试集上重新运行。
- 构建：Android `arm64-v8a` 与 `armeabi-v7a` 正式签名 Release 包；`aapt2` 核验包名 `com.github.wgh136.venera.prime.mt`、版本 `2.8.8-MT`、versionCode 分别为 2882 与 2881、应用标签 `Venera Prime MT`；`apksigner` 核验两包使用同一 `CN=Venera Prime MT` 证书。两个 APK 均包含对应 ABI 的 `libflutter.so` 与 `libapp.so`。
- 真机：小米平板 6（`23043RP34C` / Android 14 / `arm64-v8a`），保留数据覆盖安装 2.8.8-MT。分类初始页（6 个源，当前 Picacg）冷启动 4 次 `am start -W` TotalTime 为 `545 / 500 / 518 / 528 ms`；未见 `No Category Pages` 错误空态，2.8.8 录屏中没有看到 spinner 闪一两帧。此前已完成 2.8.6→2.8.7 与 2.8.7→2.8.8 的升级安装；未单独验证 2.8.6 直接升级到 2.8.8，未在 2.8.8 上重测 Home 初始页。
- 未覆盖：`x86_64`、iOS、macOS、Windows、Linux 未构建；搜索、聚合搜索、收藏等页面在冷启动时的视觉观察，真实第三方漫画源，WebDAV 真实账户，以及上述场景以外的真机行为未验证。

## AI 参与披露

- **AI 模型与工具**：`DeepSeek Flash`（`deepseek-flash`，具体版本未提供）。
- **参与范围**：复核 issue #91 评论、实现修复、编写并运行测试、版本号与发布说明、Android 构建、真机验证与发布执行。
- 2.8.7-MT 原有改动的 AI 参与披露见 [2.8.7-MT Release](https://github.com/JieZhiF/venera-prime-mt/releases/tag/v2.8.7-MT)。
