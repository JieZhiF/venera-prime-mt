# Venera Prime 2.8.9-MT

> **Venera Prime MT 2.8.9-MT**：基于 `v2.8.8-MT`（`c03d065`）的独立共存版本（包名 `com.github.wgh136.venera.prime.mt`，桌面图标与多任务全览标题均为 `Venera Prime MT`，可与官方版 `com.github.wgh136.venera.prime` 共存）。本版本为 MT 分支自行构建，非上游官方发布。

## 本次更新

- **Debug 磁盘缓存拆解与防冷启动污染（`d36aa8e`，已同步上游 `2.8.7`）**：
  - 将 Debug 页面的磁盘缓存指标拆开并改用更易懂的说明，方便区分实际占用。
  - 修复冷启动漫画源尚未加载完成时 `ComicSource` 未解析出 key 退化为 `Unknown:<hash>` 并污染缓存的问题。
- **冷启动本地 SAF 封面缓存与初始化门控（关联 [#92](https://github.com/venera-app/venera-prime/issues/92)，`b3006a1`）**：
  - 新增 `ensureSafInitialized()` 并加固 `SAFTaskWorker` 初始化/执行/销毁生命周期，避免冷启动首帧触发 `LateInitializationError` 与 2 秒退避重试。
  - `android://` 本地封面接入 `CacheManager`（独立前缀键 `local_cover:`，共用 `cache.db` 与「清除缓存」入口），消除双重 `exists()` 扫描并在删除漫画时失效缓存。
- **导入弹窗卡死修复、取消支持与原生 SAF 目录扫描（关联 [#93](https://github.com/venera-app/venera-prime/issues/93)，`1374e19`）**：
  - 允许关闭外层 `_ImportComicsWidget` 弹窗，补充 `PopScope` 与启动防护，任务启动后移除外层路由，解决点击「在后台继续」后弹窗卡死及关闭按钮禁用的问题。
  - 6 条导入路径统一开启 `allowCancel` 与 `allowBackground`；`X`/返回键继续保持既有「仅最小化到后台」语义。
  - Android SAF 导入目录扫描改为原生 4 线程 `scanComicDirectory`（`flutter_saf/metadata`）直接查询 `ContentResolver` 并复用首章封面；热缓存 10 本漫画（474 章节、15,205 文件）导入耗时从 `10.29s` 降至 **`4.93s`**（提速 **`2.09×`**）。
- **全应用统一错误提示并保留原始错误内容（关联 [#94](https://github.com/venera-app/venera-prime/issues/94)，`e889b3b`）**：
  - 新增 `formatUserError` 覆盖 WebDAV、网络、HTTP `400–5xx`、`Invalid Status Code`（含无冒号格式）、DNS/TLS/代理/URL/超时/连接中断/非 XML、`SocketException`、`FileSystemException`、`FormatException`、`ArchiveException` 等全部常见错误；统一展示「中文简要说明 + 空行 + `原始错误：<脱敏且去除堆栈行的原始内容>`」。
  - 保持 `AppDio.onError` 原有英文契约（403/404 死图快速失败与 JS 漫画源不受影响），保留 `CloudflareException:` 与 `REMOTE_BACKUP_NEWER:` 透传。
  - `Toast` 移除 `maxLines: 3` 截断并支持滚动；`showDialogMessage` 与 `NetworkError` 改为可滚动可选中文本，完整查看并支持复制原始错误。
  - 修复 `Remote backup is newer` 死翻译，补齐 `zh_CN` / `zh_TW` 通用词条。
- **本地漫画 SAF 目录大小原生批量统计与持久化缓存（关联 [#95](https://github.com/venera-app/venera-prime/issues/95)，`42c5ed1`）**：
  - 新增原生 `directorySize`（`flutter_saf/metadata` 独立 `sizeWorkers(2, 2)` 线程池 + 4 线程 BFS `ContentResolver.query` 读取 `COLUMN_SIZE`），完全绕开 `SAFTaskWorker` 与串行队列。
  - 移除 `update()` 无条件 `_sizes.clear()`，改为模块级 `_LocalComicSizeCache` 并持久化至本机 `appdata.implicitData['local_comic_sizes']`（不参与 WebDAV 同步），重进本地库或重启应用均秒显不重扫；仅在章节增删、`createdAt` 变更、删除漫画或设置页「刷新本地书库」时失效，且带在途代次/身份校验防竞态。
- 本版本包含 [2.8.8-MT](https://github.com/JieZhiF/venera-prime-mt/releases/tag/v2.8.8-MT) 的全部更新。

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

- **静态分析**：本次涉及改动的文件均已通过 `flutter analyze --no-pub`，零告警（`e889b3b`、`42c5ed1` 及此前 `1374e19`、`b3006a1`）。
- **自动化测试**（模拟数据与模拟漫画源，临时 `libsqlite3.so`）：
  - `test/local_comics_page_test.dart`、`test/webdav_error_test.dart`、`test/data_sync_gate_test.dart`、`test/data_sync_burst_test.dart`、`test/app_update_test.dart`：**`26/26` 通过**（含冷启动从 `local_comic_sizes` 恢复、章节变更失效、失败重试、无冒号状态码、防误判正则、凭证脱敏与去堆栈）。
  - 此前 `e889b3b` 前全套错误/导入/超时回归：`31` 通过、`1` 跳过；`1374e19` 相关 5 个测试文件：`22/22` 通过；`b3006a1` 相关 6 个测试文件：`42/42` 通过。
- **双轴 `/code-review`**：`b3006a1`、`1374e19`、`e889b3b`、`42c5ed1` 均通过 Standards + Spec 双轴评审并修复全部关键发现。
- **真机验证**（小米平板 6，`23043RP34C` / `pipa` / `arm64-v8a`，保留数据覆盖安装）：
  - 导入 10 本 SAF 漫画（5.2 GB / 474 章节 / 15,205 文件，`copyToLocal: false`）：热缓存耗时由 `10.29s` 降至 `4.93s`（`2.09×`），`logcat` 无 Venera/Flutter/SAF 异常。
  - 用户已实测确认：错误提示格式（简要说明 + 原始错误）、本地漫画库重进与重启秒显不重扫、导入弹窗均符合预期。
- **构建与签名**：本地构建 Android `arm64-v8a`（`versionCode=2892`）与 `armeabi-v7a`（`versionCode=2891`）正式签名 Release 包；均核验使用同一 `CN=Venera Prime MT, O=JieZhiF` 证书（SHA-256 `2e5b162af4da2dc7a806a0d25643ec9fc85270f09f6f66e6e666d639582f7cd5`）。
- **未覆盖**：`x86_64`、iOS、macOS、Windows、Linux 未构建；`armeabi-v7a` 仅做构建与包/签名核验未真机安装；冷缓存（重启后）新包导入基准及真实第三方 WebDAV 账户未复测。

## AI 参与披露

- **AI 模型**：`Gemini Helium (High)`（具体型号未提供）。
- **参与范围**：真机与数据库排查、修复实现、两轮以上双轴代码评审修复、单元测试、双 ABI 正式构建与核验、上游 Issue（#92 / #93 / #94 / #95）编写、本 Release 说明编写与发布执行。
- 2.8.8-MT 及更早版本的 AI 参与披露见 [2.8.8-MT Release](https://github.com/JieZhiF/venera-prime-mt/releases/tag/v2.8.8-MT)。
