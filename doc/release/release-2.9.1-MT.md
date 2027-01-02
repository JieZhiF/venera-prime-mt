# Venera Prime 2.9.1-MT

> **Venera Prime MT 2.9.1-MT**：基于 `v2.9.0-MT` 的独立共存版本（包名 `com.github.wgh136.venera.prime.mt`，桌面图标与多任务全览标题均为 `Venera Prime MT`，可与官方版 `com.github.wgh136.venera.prime` 共存）。本版本为 MT 分支自行构建，非上游官方发布。

## 本次更新

- **升级 Flutter 工具链至 `3.50.4` / Dart `3.14.4`（`ec870f3`、`a99a716`、`d4178b1`）**：
  - 将 Flutter SDK 升级至 `3.50.4`（经 `3.47.9` 过渡），对齐 AGP 9 / Gradle 9.5 与 Android / iOS 工具链配置。
  - 放宽 `packages/avif_native` 的 `code_assets` / `hooks` 依赖上限以兼容 `hooks 2.2.0` 与 `code_assets 2.2.0`。
  - 在 `.github/workflows/main.yml` 的 `Build_Linux` 与 `Build_Linux_ARM64` 补充安装 `clang`，供 `pdfium_dart 0.4.5` 编译 `pdfrx_pdfium_gate.c`。
- **新增 PDF 漫画导入支持（路线 A，导入期转存为本地图片目录，`b8b7cfb`、`0813d23`）**：
  - 新增「一个 PDF 文件」与「多个 PDF 文件」导入入口，位于归档选项与 EhViewer 之间；与归档选项语义一致，默认转存至本地库目录并隐藏「复制到本地存储目录」。
  - **高速无损直提与原生编码**：满足单对象、无旋转、无批注、无透明、无裁剪且为 `DeviceGray`/`DeviceRGB` 的 `DCTDecode` JPEG 页直接无损提取原始字节流；非 JPEG 单纯单图页按原生分辨率提取；其余页面自动回退 `page.render()`（白底、上限 `4096×4096`）。Android 端 `≤ 800 万像素` 非 JPEG 页走 `venera/image_encode`（`Bitmap.compress`），超限或异常自动退回纯 Dart `Isolate.run`，并在 Activity 销毁期保护回调。
  - **加密 PDF 密码处理**：单本导入遇到加密 PDF 时弹出密码框（支持显示/隐藏密码、回车提交、输错重试提示、取消时静默清理）；批量导入跳过加密 PDF（不污染任务错误列表），完成后弹窗汇总被跳过的文件名，提示单个导入输入密码。
  - **兼容性与边界修复**：修复 `selectFile` 扩展名大小写敏感问题（支持 `.PDF`）；注册 `%PDF-` 魔数识别；引入 `PdfImportException` 避免已翻译 PDF 错误被 `formatUserError` 改写为通用格式错误；`android://` SAF 源改为异步流式拷贝（`SAFTaskWorker`，`256 KiB` 分块，不再阻塞 UI 且支持中途取消），未知文件长度不再误报空文件；像素上限判断改用防 `uint32` 乘积溢出的除法比较；`sanitizeFileName` 增加 UTF-8 字节上限（255 字节，按 rune 边界截断）与 Windows 保留设备名前缀保护；补加 `pdfium_flutter ^0.4.4` 以协同 iOS 15+ / macOS 12+ 的 XCFramework 链接。
- **修复删除本地漫画文件未清历史时的 ID 复用串记录问题（`464a31e`）**：
  - `LocalManager.findValidId(ComicType.local)` 改为同时扫描 `HistoryManager().getAllTimes()` 中的本地记录 ID，避免仅删除文件未清阅读历史时，新导入漫画继承已删除漫画的旧进度（如 `13/272`）。
- 本版本包含 [2.9.0-MT](https://github.com/JieZhiF/venera-prime-mt/releases/tag/v2.9.0-MT) 的全部更新。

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

- **静态分析**：改动 Dart 文件（`lib/utils/file_type.dart`、`lib/utils/io.dart`、`lib/utils/pdf_import.dart`、`lib/utils/import_comic.dart`、`test/pdf_import_test.dart`）经 `flutter analyze --no-pub --no-fatal-infos` 检查无 error/warning（仅既有的 `material.dart` 弃用 `info`）。
- **自动化测试**（模拟数据与内联合成 PDF，`flutter test --no-pub -j 1`）：
  - `test/file_type_test.dart`、`test/pdf_import_test.dart`、`test/import_comic_test.dart`、`test/local_find_valid_id_test.dart`：**`30/30` 通过**（覆盖 `PdfImportException` 译文保留、`DCTDecode` 无损直提、旋转页 `page.render()` 回退、RC4-128 加密 PDF 跳过/重试/取消、`uint32` 溢出防护、`sanitizeFileName` UTF-8 截断与保留名、`findValidId` 防撞）。
- **多轮代码与兼容性审查**：已完成两轴 `/code-review` 与独立跨平台兼容性审计，发现的问题均已修复并提交。
- **构建与签名核验**：本地构建 Android 双 ABI 正式签名 Release 包并经 `aapt2 dump badging`、`apksigner verify --print-certs`、`sha256sum` 及原生库结构核验（所有 15 个 `.so` 均已打入；`arm64-v8a` 全部 `PT_LOAD` 对齐为 `0x4000` 或 `0x10000`）：
  - `venera-prime-mt-2.9.1-MT-arm64-v8a.apk`：`com.github.wgh136.venera.prime.mt`，`versionName=2.9.1-MT`，`versionCode=12912`，`minSdk=24`，`targetSdk=36`，`26,391,237` 字节，SHA-256 `95063b3739ae8589d24a08660a83adf88062fcaa8f4649fa809996d39590187f`。
  - `venera-prime-mt-2.9.1-MT-armeabi-v7a.apk`：`com.github.wgh136.venera.prime.mt`，`versionName=2.9.1-MT`，`versionCode=12911`，`minSdk=24`，`targetSdk=36`，`25,043,911` 字节，SHA-256 `ea3b6bf7f5fb748f6a96a4094d8029ee2f199d40387ec6eb506ed46803fb0ee8`。
  - 证书：`CN=Venera Prime MT, O=JieZhiF`（SHA-256 `2e5b162af4da2dc7a806a0d25643ec9fc85270f09f6f66e6e666d639582f7cd5`，与 `v2.9.0-MT` 一致；`versionCode` 均高于 `v2.9.0-MT` 的 `2902`/`2901`，支持保留数据覆盖安装）。
- **真机与未覆盖**：
  - `arm64-v8a` 同提交代码（`0813d23`）已在 Xiaomi Pad 6（`23043RP34C` / `pipa`）安装并由用户完成导入与密码弹窗实测确认。
  - `armeabi-v7a` 仅完成构建与元数据/签名/原生库核验，未真机安装。
  - `x86_64`、iOS（`pdfium_flutter` XCFramework 链接）、macOS、Windows、Linux x64/ARM64 本次未在本机或 CI 完整构建验证；全量 559+ 测试套件未在 `0813d23` 上重新全跑。

## AI 参与披露

- **AI 模型**：Antigravity（具体型号未提供）。
- **参与范围**：`ec870f3`、`a99a716`、`464a31e`、`d4178b1`、`b8b7cfb`、`0813d23` 的实现、双轴审查与独立兼容性审计修复、单元测试、双 ABI Release 构建核验与本 Release 说明编写。
