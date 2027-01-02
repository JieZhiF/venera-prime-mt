# Venera Prime 2.9.0-MT

> **Venera Prime MT 2.9.0-MT**：基于 `v2.8.9-MT`（`4475eae`）的独立共存版本（包名 `com.github.wgh136.venera.prime.mt`，桌面图标与多任务全览标题均为 `Venera Prime MT`，可与官方版 `com.github.wgh136.venera.prime` 共存）。本版本为 MT 分支自行构建，非上游官方发布。

## 本次更新

- **本地漫画收藏筛选收进顶部菜单（关联 [#96](https://github.com/venera-app/venera-prime/issues/96)，提出者 @suppermanzero，`984f48b`、`3cb8556`）**：
  - 移除本地漫画页常驻的「全部 / 已收藏 / 未收藏」筛选条与内联展开箭头，恢复原有分类标签排版。
  - 在顶部 `...` 菜单的「分类排序」后新增「收藏状态」子菜单（默认「全部」，当前项显示勾选，支持系统返回键回到上级菜单，不持久化以免重进后误筛）。
  - 交换顶部 `...` 菜单按钮与 `grid_view` 分类布局图标位置；补齐 `zh_CN` / `zh_TW` 词条。
- **设置搜索直达定位、英文别名高亮与跳转动画优化（关联 [#97](https://github.com/venera-app/venera-prime/issues/97)，`4ad0706`、`ead635c`）**：
  - 点击设置搜索结果后直接跳到对应设置项位置（不再需要手动滑动）；搜索「Auto Sync Data」等 WebDAV 子项时自动打开弹窗一次并高亮对应条目（关闭后不重复弹出）。
  - 通过英文键名、关键词或跨字段英文副标题命中时，在搜索结果和详情页同步以橙色高亮中文化标题。
  - 单栏跳转前收起搜索框焦点，复用并释放 `SlidePageTransitionBuilder` 的 `CurvedAnimation`，将全屏 `PhysicalModel` 阴影改为仅过渡期边缘渐变，`BlurEffect` 在 `blur <= 0` 时短路且不重建子树，`SliverAppbar` 仅在重叠/滚动时启用模糊，并收窄多处 `MediaQuery.of` 调用；REDMI K90 MAX 120Hz 实测：有键盘跳转掉帧率从 `5.9–44.4%` 降至 **`2.4–12.9%`**，无键盘 `med_fence` 从 `2.3–4.1ms` 降至 **`2.0–2.6ms`**。
- **本地漫画默认排序改为按日期降序并展示日期（`c0b25ef`）**：
  - 默认排序改为 `timeDesc`：优先按最后观看时间降序，未观看记录按下载/导入时间降序（最后导入排在最上），主页本地书架预览同步该顺序。
  - 排序选项顺序调整为「日期降序 → 日期 → 名称」；在本地漫画卡片上按 `YYYY-MM-DD HH:mm` 格式展示日期（不修改 `LocalComic.description`、不对主页 `SimpleComicTile` 叠加日期、不强制迁移既有 `local_sort` / `local_custom_order` 偏好）。
- **下载漫画持久化 `venera_chapters.json` 章节名映射（关联 [#98](https://github.com/venera-app/venera-prime/issues/98)，`c137c74`）**：
  - 不重命名章节文件夹，在每本已下载漫画根目录写入 `venera_chapters.json`（按原图源顺序保存已下载章节的 `目录名 -> 章节标题`，支持特殊/无编号标题如「动画化纪念」原样保留并维持原位）。
  - `completeTask` 写入时按目录串行并重读数据库最新记录（POSIX 路径使用 `atomicWriteString` 原子替换），`deleteComicChapters` 删除后同步更新或删空清理，`restoreDownloadBackup` 恢复备份时补写；目录名清洗冲突时保留首条并记录 `Log.warning`。
  - `ImportComic` 与 `LocalManager.refresh()` 读取映射文件恢复章节标题与原顺序（刷新已有 `ComicType.local` 漫画时也会重排并保留用户自定义标题）；缺失、超 2 MB 或畸形文件安全退回目录名。
  - 边界说明：修复前已重新导入为 `ComicType.local` 且无映射文件的漫画无法自动恢复原始服务端章节名；当前映射按 `allChapters` 扁平记录，不含分组名；`android://` SAF 写入沿用 `openFileAsync` + `writeAsBytes`。
- 本版本包含 [2.8.9-MT](https://github.com/JieZhiF/venera-prime-mt/releases/tag/v2.8.9-MT) 的全部更新。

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

- **静态分析**：`c137c74` 改动文件经 `dart analyze` 检查无告警；此前 `c0b25ef` 改动文件亦通过 `dart analyze`。
- **自动化测试**（模拟数据与模拟漫画源）：
  - `c137c74` 相关 6 个测试文件（`local_chapter_names_test`、`local_refresh_test`、`import_comic_test`、`local_comics_sort_test`、`download_backup_test`、`local_comics_page_test`）：**`26` 通过、`1` 跳过**（原有用例跳过）。
  - 此前 `c0b25ef` 相关 5 个测试文件：**`24/24` 通过**。
- **双轴 `/code-review`**：`984f48b`、`4ad0706`、`c0b25ef`、`c137c74`（两轮）均已执行 Standards + Spec 双轴评审并修复发现的问题。
- **构建与签名核验**：本地构建 Android 双 ABI 正式签名 Release 包并经 `aapt2 dump badging`、`apksigner verify --print-certs` 与 `sha256sum` 核验：
  - `venera-prime-mt-2.9.0-MT-arm64-v8a.apk`：`com.github.wgh136.venera.prime.mt`，`versionName=2.9.0-MT`，`versionCode=2902`，`23,045,328` 字节，SHA-256 `d167a7a5fda2e260e38e4e43e2614ddad8094be6ddc48568af2245c23393636d`。
  - `venera-prime-mt-2.9.0-MT-armeabi-v7a.apk`：`com.github.wgh136.venera.prime.mt`，`versionName=2.9.0-MT`，`versionCode=2901`，`22,111,246` 字节，SHA-256 `8e180a8f0f6385317e0cbe29bbda64d7396beaf5595f77a6d783260239dc9b6c`。
  - 证书：`CN=Venera Prime MT, O=JieZhiF`（SHA-256 `2e5b162af4da2dc7a806a0d25643ec9fc85270f09f6f66e6e666d639582f7cd5`，与 `v2.8.9-MT` 一致，支持保留数据覆盖安装）。
- **真机与未覆盖**：
  - `3cb8556`（#96）与 `4ad0706` / `ead635c`（#97）此前已在 REDMI K90 MAX 上安装并验证；**本次最终 `2.9.0-MT` APK（含 `c0b25ef` 与 `c137c74`）尚未安装真机复测**。
  - `armeabi-v7a` 仅做构建与包/签名核验，未真机安装；`x86_64`、iOS、macOS、Windows、Linux 未构建；真实第三方漫画源与 `android://` SAF 写路径 `venera_chapters.json` 尚未在真机完整复测。

## AI 参与披露

- **AI 模型**：`Gemini 4 Helium (High)`。
- **参与范围**：`3cb8556`、`4ad0706`、`ead635c`、`c0b25ef`、`c137c74` 的排查、实现、多轮双轴评审与修复、单元测试、上游 Issue（#97 / #98）编写、双 ABI Release 构建核验与本 Release 说明编写发布。（`984f48b` 初始实现披露见该提交信息。）
