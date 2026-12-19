# venera-prime-nightly

[![flutter](https://img.shields.io/badge/flutter-3.41.4-blue)](https://flutter.dev/)

English | [简体中文](README_zhcn.md)

> **Personal nightly fork** of [venera-app/venera-prime](https://github.com/venera-app/venera-prime) (which itself is an unofficial fork of Venera).
>
> This repository is primarily maintained for my own daily use, allowing me to iterate faster, test fixes, and ship small improvements without waiting for upstream releases. Useful changes and bug fixes will continue to be submitted back to the upstream repository via Pull Requests.

Venera Prime is a local comic reader that uses JavaScript scripts to access your personal comic collection, whether stored locally, on a NAS, or on other personal storage. Please do not use this software for illegal purposes.

## About This Fork
- **Personal use first:** Features, tweaks, and update cadence are tailored to my own workflow.
- **Upstream friendly:** Fixes and broadly useful features are regularly sent back as PRs to [venera-app/venera-prime](https://github.com/venera-app/venera-prime).
- **Use at your own risk:** Since this nightly branch moves faster than upstream, occasional breaking changes or rough edges may occur.

## Features
- Read local comics
- Use JavaScript to create comic sources
- Read comics from network sources
- Manage favorite comics
- Download comics
- View comments, tags, and other information of comics if the source supports
- Login to comment, rate, and other operations if the source supports

## Contributing

Since this is mainly a personal fork, **please consider submitting bug reports, feature requests, and general Pull Requests to the [upstream repository (`venera-app/venera-prime`)](https://github.com/venera-app/venera-prime) first** so everyone benefits.

- Upstream Issues: [venera-app/venera-prime/issues](https://github.com/venera-app/venera-prime/issues/new/choose)
- Upstream PRs: [venera-app/venera-prime/compare](https://github.com/venera-app/venera-prime/compare)

If you still want to contribute changes specifically for this fork, describe what changed and how you tested it. If you used AI, include the model and its role at the end of your submission as described in [AGENTS.md](AGENTS.md#ai-参与披露).

## Build from source
1. Clone the repository
2. Install flutter, see [flutter.dev](https://flutter.dev/docs/get-started/install)
3. Install rust, see [rustup.rs](https://rustup.rs/)
4. Build for your platform: e.g. `flutter build apk`

## Create a new comic source
See [Comic Source](doc/comic_source.md)

## Thanks

### Tags Translation
[EhTagTranslation](https://github.com/EhTagTranslation/Database)

The Chinese translation of the manga tags is from this project.

## Headless Mode
See [Headless Doc](doc/headless_doc.md)
