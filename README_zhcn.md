# venera-prime-nightly

[![flutter](https://img.shields.io/badge/flutter-3.41.4-blue)](https://flutter.dev/)

[English](README.md) | 简体中文

> 本仓库是 [venera-app/venera-prime](https://github.com/venera-app/venera-prime) 的**个人自用 Nightly 分支**（`venera-prime` 本身是 Venera 的第三方非官方分支）。
>
> 这个版本主要用于我自己日常使用，方便更快地迭代、测试修复和合入小改进，而不用等待上游发版。有价值的改动和问题修复，我也会持续通过 Pull Request 提交回上游仓库。

Venera Prime 是一款本地漫画阅读器，支持使用 JavaScript 脚本访问你的个人漫画收藏（无论是本地存储、NAS 还是其他个人存储设备）。请勿将本软件用于任何非法用途。

## 关于本分支
- **个人自用优先：** 功能调整、细节改动和更新节奏以我自己的使用习惯为准。
- **积极回馈上游：** 问题修复和具有通用性的功能会定期通过 PR 提交回 [venera-app/venera-prime](https://github.com/venera-app/venera-prime)。
- **风险自担：** 由于 Nightly 分支迭代比上游更快，偶尔可能会出现兼容性变化或尚未打磨完善的地方。

## 功能特性
- 阅读本地漫画
- 使用 JavaScript 编写漫画源
- 阅读网络漫画源
- 管理收藏漫画
- 下载漫画
- 查看漫画的评论、标签等信息（需漫画源支持）
- 登录账号进行评论、评分等操作（需漫画源支持）

## 参与贡献

由于本仓库主要用于个人自用，**建议优先向 [上游仓库（`venera-app/venera-prime`）](https://github.com/venera-app/venera-prime) 提交 Bug 反馈、功能建议和通用 Pull Request**，以便让所有用户受益。

- 上游 Issues：[venera-app/venera-prime/issues](https://github.com/venera-app/venera-prime/issues/new/choose)
- 上游 PRs：[venera-app/venera-prime/compare](https://github.com/venera-app/venera-prime/compare)

如果你确实想针对本分支提交修改，请在提交时说明改动内容和测试方式。如果使用了 AI 辅助，请按照 [AGENTS.md](AGENTS.md#ai-参与披露) 的说明在提交末尾注明所使用的模型及其作用。

## 从源码构建
1. 克隆本仓库
2. 安装 Flutter，参考 [flutter.dev](https://flutter.dev/docs/get-started/install)
3. 安装 Rust，参考 [rustup.rs](https://rustup.rs/)
4. 构建对应平台版本，例如：`flutter build apk`

## 创建新漫画源
请参阅 [漫画源文档](doc/comic_source.md)

## 致谢

### 标签翻译
[EhTagTranslation](https://github.com/EhTagTranslation/Database)

本项目中的漫画标签中文翻译来自该项目。

## 无头模式（Headless Mode）
请参阅 [Headless 文档](doc/headless_doc.md)
