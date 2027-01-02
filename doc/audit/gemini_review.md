# Gemini 审查说明：漫画源重复加载修复

> 本文档给后续审查 / 修复用。先核对仓库现状，再审查代码。不要把本文中的测试数字、因果判断或“已修复”表述直接当成结论。
>
> 仓库：`/home/viola/venera-prime`  
> 分支：`mt`  
> 审查基线：本地提交 `b2376f3`（`2.9.3-MT`）  
> 本次提交：漫画源重复加载修复（提交后以 `git log -1` 为准）

## 任务

用户反馈：安装 / 更新到当前 `2.9.3-MT` 后，原来的 6 个漫画源变成了 12 个。用户原话是“漫画源被加载了两次”。

请审查本次修复是否真正消除了重复登记，并检查有没有引入新的装载、重载、释放或测试问题。确认缺陷后直接修，不要只写评论。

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
2. 再跑：
   - `flutter test --no-pub test/comic_source_load_dedup_test.dart`
   - `flutter test --no-pub test/comic_source_isolated_runtime_test.dart`
   - `flutter test --no-pub`
   - `PRIME_NATIVE_ZIP_TEST=1 flutter test --no-pub test/data_backup_test.dart`
3. 如继续改代码，补上你认为缺失的并发用例，例如装载过程中 `add()` / `remove()`。
4. 有设备时，用包含本次修复的 debug 包装到原 6 源环境，确认冷启动、覆盖安装、手动重载、备份恢复后都仍是 6 个，而不是 12 个。
5. 不要升版、不要打正式发布包、不要推送，除非用户另行明确要求。用户此前要求先打测试包，不是 release 包。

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

- 先读 `AGENTS.md` 与 `doc/release-policy.md`。
- 不要擅自升版、关闭 issue、改已有 Release、推送或发布。
- 真机集成测试必须使用独立 applicationId 的测试包，并先用 `aapt dump badging` 核对包名。
- 测试命令沿用上面的 Flutter 路径和环境变量。

## AI 参与披露

- **AI 模型**：Grok 4.7
- **参与范围**：复现漫画源重复加载、编写回归测试、实现装载串行化与去重、运行自动化测试、撰写本审查说明。具体型号以外的训练细节未提供。
