# xship

[English](#english) | [中文](#中文)

在终端执行 `xship docs` 可直接打开操作手册；无图形界面可执行 `xship docs --url`。

**第一次使用：先看 [用户操作手册](docs/user_guide.md)。只打本地包无需 API 认证；上传和审核的配置见 [认证指南](docs/authentication.md)。**

| 我想做什么 | 从这里开始 |
|---|---|
| 安装、理解项目路径、打第一个 IPA | [完整上手指南](docs/user_guide.md) |
| 获取 Key ID、Issuer ID、`.p8` 或使用 Apple ID | [认证获取与配置](docs/authentication.md) |
| 上传 TestFlight、文案截图、提交指定构建 | [发布子命令](docs/release_commands.md) |
| 了解本地打包选项和签名要求 | [本地 IPA 说明](docs/one_command_ipa.md) |


## English

iOS & Flutter local IPA builder and App Store release CLI.

[![MIT License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)
[![Validate](https://img.shields.io/github/actions/workflow/status/IOSTimor/xship/validate-template.yml?branch=main&label=validate)](https://github.com/IOSTimor/xship/actions/workflows/validate-template.yml)
[![Latest Release](https://img.shields.io/github/v/release/IOSTimor/xship?label=latest%20release)](https://github.com/IOSTimor/xship/releases)
[![Homebrew](https://img.shields.io/badge/homebrew-formula-orange)](https://raw.githubusercontent.com/IOSTimor/xship/main/Formula/xship.rb)

This repository focuses on release automation only. It does not generate an Xcode project, manage certificates with `match`, or hide Apple-side prerequisites.

### What It Solves

- Standardize fastlane setup across existing iOS projects
- Export local IPAs without mixing in upload logic
- Support TestFlight, metadata upload, review submission, and first release flows
- Install the template through `git clone`, `curl | bash`, or Homebrew
- Reduce setup mistakes with asset prechecks and safer installer behavior

### One-command local IPA

From this repository's root, build an existing iOS app without installing the template or filling `.env`:

```bash
bash scripts/install.sh build /path/to/your/ios-project
```

The helper prefers an app workspace, reads real schemes and signing settings from Xcode, and exports to the app's `build/` directory. It prompts if several apps are possible; use `--non-interactive --scheme MyApp` in CI. If fastlane is missing and Homebrew is available, it installs fastlane. Your app's existing Fastfile and environment files are preserved. Xcode signing and project dependencies must already be configured.

Preview discovery with `--dry-run`. See [the complete one-command guide](docs/one_command_ipa.md). With Homebrew, use `xship build /path/to/your/ios-project` directly; Ruby, fastlane and the builder are installed together.

### Standalone Flutter iOS / Android CI command (v2.0.0+)

Build Flutter iOS (`.ipa`) and/or Android (`.apk` / `.aab`) packages independently without Fastlane or `.env`:

```bash
xship flutter /path/to/your/flutter-app \
  --platform all \
  --export-method ad-hoc \
  --flavor prod \
  --build-name 2.0.0 \
  --build-number 42 \
  --output-dir ./build/artifacts
```

Supports `--platform ios|android|all`, `--android-format apk|appbundle`, `--split-per-abi`, `--export-options-plist`, `--target`, repeatable `--dart-define` / `--dart-define-from-file`, `--xcode 26|27|/Applications/Xcode.app`, `--fvm`, `--flutter-bin`, `--clean`, `--skip-pub-get`, and `--dry-run`.

### Upload IPA / APK to Pgyer (蒲公英) & Notifications

Upload an existing `.ipa` or `.apk` with streaming progress via Pgyer API v2, or append `--pgyer` to `xship build` / `xship android` / `xship flutter` to build, upload, and notify Feishu / Bark in one command:

```bash
export PGYER_API_KEY="work:key1,personal:key2"   # single key or comma-separated multiple keys
export XSHIP_FEISHU_WEBHOOK="https://open.feishu.cn/open-apis/bot/v2/hook/xxx"
export XSHIP_FEISHU_SECRET="optional_feishu_secret"
export XSHIP_BARK_URL="https://api.day.app/your_device_key"

# Upload an existing IPA or Android APK
xship pgyer ./build/MyApp.ipa --desc "QA build"
xship pgyer ./build/app-release.apk --desc "Android QA build"

# Build and upload directly (iOS, Android, or dual-platform Flutter)
xship build /path/to/ios-app --export-method ad-hoc --pgyer --pgyer-desc "QA build"
xship android /path/to/android-app --variant Release --pgyer --pgyer-desc "Android QA"
xship flutter /path/to/flutter-app --platform all --export-method ad-hoc --pgyer --pgyer-desc "QA build"
```

API key lookup order: `--pgyer-api-key` > `PGYER_API_KEY` env var > project `fastlane/.env`. When multiple notification targets are configured (supports `"label:url"`), interactive terminals prompt you to pick targets (`1`, `1,2`, `all`, or `0` for none) once before building/uploading. Supports `--install-type`, `--password`, `--channel`, `--notify`, `--bark`, `--feishu-secret`, `--no-notify`, `--no-wait`, and `--dry-run`.

### Inspect Packages & Environment Doctor

```bash
# Inspect IPA or APK (version, signing, embedded domains, iOS store warnings)
xship inspect ./build/MyApp.ipa --forbid-host dev.example.com
xship inspect ./build/app-release.apk

# Compare package sizes against an older build or automatically against the last build in history
xship inspect --diff ./old.ipa ./new.ipa
xship inspect --diff last ./build/MyApp.ipa

# Check local environment & view local build/release history
xship doctor
xship history --limit 10

# Preset-driven delivery (.xship.yml), version bumping, and CI/CD templates
xship ship --init && xship ship uat --bump build
xship bump patch --dry-run
xship init-ci github --preset uat
```

### Quick Start

Install with Homebrew:

```bash
brew install IOSTimor/xship/xship
xship init /path/to/your/ios-project
```

Or install with `curl`:

```bash
curl -fsSL https://raw.githubusercontent.com/IOSTimor/xship/main/scripts/install.sh | bash -s -- init /path/to/your/ios-project
```

This assumes the tap repository is published as `IOSTimor/homebrew-xship`. See [docs/homebrew_tap.md](docs/homebrew_tap.md).

Then inside your target iOS project:

```bash
bundle install
bundle exec fastlane lanes
bundle exec fastlane ios validate_setup
bundle exec fastlane ios precheck_assets
bundle exec fastlane ios local_build scheme:"MyApp" export_method:"development"
```

The installer creates `fastlane/.env` when missing. An existing root `.env` is imported once; edit `fastlane/.env` afterward. Existing environment files and assets are preserved, including with `--force`.

### Core Workflows

- `local_build`: export a local IPA only
- `testflight_only`: build and upload to TestFlight without review submission
- `submit_review`: submit an existing build for App Store review
- `release_existing`: run the release flow for an existing App Store Connect app
- `release_new`: optionally create the app and run the first release flow
- `metadata_only`: upload metadata and screenshots without a binary
- `precheck_assets`: verify local metadata and screenshot readiness before upload
- `validate_setup`: inspect inferred paths and local template readiness

### Installation Options

Install with `git clone`:

```bash
git clone https://github.com/IOSTimor/xship.git
cd xship/ios-newapp-template
bash scripts/create_project.sh /path/to/your/ios-project
```

Forced install when the target project already has `fastlane/`:

```bash
curl -fsSL https://raw.githubusercontent.com/IOSTimor/xship/main/scripts/install.sh | bash -s -- /path/to/your/ios-project --force
```

```bash
xship init /path/to/your/ios-project --force
```

The installer refuses to overwrite an existing `fastlane/` setup unless you explicitly pass `--force` or `FORCE_OVERWRITE=true`.

If detection is ambiguous, set the values explicitly:

```bash
xship init /path/to/your/ios-project \
  --project MyApp.xcodeproj \
  --workspace MyApp.xcworkspace \
  --scheme MyApp \
  --app-name MyApp
```

### Minimum Required Inputs

Fill at least these values in `fastlane/.env`:

```dotenv
APP_IDENTIFIER=com.example.app
SCHEME=MyApp
PROJECT=MyApp.xcodeproj
TEAM_ID=ABCDE12345
```

For upload and release flows, also provide App Store Connect authentication:

```dotenv
APP_STORE_KEY_ID=
APP_STORE_ISSUER_ID=
APP_STORE_KEY_FILE=./fastlane/AuthKey_XXXXXXX.p8
```

`release_existing` and `release_new` upload the binary by default. Metadata and screenshots require explicit `upload_metadata:true` / `upload_screenshots:true`; replace all starter copy before opting in. For existing-build review, use `build_number` and `version` to select a specific build.

### Commands You Will Actually Use

Local IPA:

```bash
bundle exec fastlane ios local_build scheme:"MyApp" export_method:"development"
```

Existing app release:

```bash
bundle exec fastlane ios release_existing \
  scheme:"MyApp" \
  app_identifier:"com.example.app" \
  version:"1.0.0" \
  build_number:"1"
```

TestFlight only:

```bash
bundle exec fastlane ios testflight_only \
  scheme:"MyApp" \
  app_identifier:"com.example.app" \
  version:"1.0.0" \
  build_number:"1"
```

Review submission:

```bash
bundle exec fastlane ios submit_review \
  app_identifier:"com.example.app" \
  upload_metadata:true \
  upload_screenshots:true
```

### Use This If

- your iOS app already builds and signs correctly in Xcode
- you want a reusable fastlane setup instead of a custom one-off script
- you want a template focused on release automation, not project generation

### Do Not Use This If

- you need a full Xcode app scaffold
- you want `match` included by default
- you expect this repository to replace Apple-side setup, signing, or App Store Connect permissions

### Project Layout

```text
.
├── docs/
│   ├── fastlane_ios_onboarding_guide.md
│   ├── releases/
│   └── troubleshooting.md
├── Formula/
└── ios-newapp-template/
    ├── Gemfile
    ├── Makefile
    ├── fastlane/
    │   ├── .env.example
    │   ├── .env.default
    │   ├── Appfile
    │   ├── Fastfile
    │   ├── metadata/
    │   └── screenshots/
    └── scripts/
```

### AI Agent Skill & Codex Plugin

This repository ships a first-class Agent Skill ([skills/xship/SKILL.md](skills/xship/SKILL.md)) and a Codex plugin manifest ([.codex-plugin/plugin.json](.codex-plugin/plugin.json)) so AI coding agents can safely drive your local `xship` CLI (`doctor`, `build`, `android`, `flutter`, `inspect`, `pgyer`, `ship`, `bump`, `init-ci`, and App Store release flows) with `--dry-run`, `--non-interactive`, and confirmation gates.

- **Prerequisite**: install `xship` locally (`brew install IOSTimor/xship/xship`) and ensure Xcode/Flutter/Android signing works on your machine.
- **Install the Skill**: run `xship skill install` (auto-symlinks the bundled skill into your local Gemini/Antigravity, Codex, or Agents global skills directories so `brew upgrade xship` keeps it synced automatically; use `xship skill status` to verify), or load this repository as a Codex plugin.

### More Docs

- Onboarding: [docs/fastlane_ios_onboarding_guide.md](docs/fastlane_ios_onboarding_guide.md)
- FAQ / Troubleshooting: [docs/troubleshooting.md](docs/troubleshooting.md)
- Release notes draft: [docs/releases/v1.2.1.md](docs/releases/v1.2.1.md)
- Homebrew tap notes: [docs/homebrew_tap.md](docs/homebrew_tap.md)
- Tap repo templates: [templates/homebrew-tap/README.md](templates/homebrew-tap/README.md)
- Tap repo scaffold script: [scripts/prepare_homebrew_tap_repo.sh](scripts/prepare_homebrew_tap_repo.sh)
- Contributing: [CONTRIBUTING.md](CONTRIBUTING.md)
- Security: [SECURITY.md](SECURITY.md)

## 中文

适用于“签名已经由 Xcode 管理”的 iOS 项目的可复用 `fastlane` 发布模板。

[![MIT License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)
[![Validate](https://img.shields.io/github/actions/workflow/status/IOSTimor/xship/validate-template.yml?branch=main&label=validate)](https://github.com/IOSTimor/xship/actions/workflows/validate-template.yml)
[![Latest Release](https://img.shields.io/github/v/release/IOSTimor/xship?label=latest%20release)](https://github.com/IOSTimor/xship/releases)
[![Homebrew](https://img.shields.io/badge/homebrew-formula-orange)](https://raw.githubusercontent.com/IOSTimor/xship/main/Formula/xship.rb)

这个仓库只解决一件事：发布自动化。它不会生成 Xcode 工程，不会引入 `match`，也不会假装 Apple 侧前置条件已经帮你处理好了。

### 它解决什么问题

- 为已有 iOS 工程快速建立统一的 fastlane 发布结构
- 把本地 IPA 导出和上传流程拆开，避免耦合
- 支持 TestFlight、metadata 上传、审核提交和新应用首发
- 支持 `git clone`、`curl | bash`、Homebrew 三种安装方式
- 通过预检查和安全安装策略减少接入错误

### 一条命令打本地 IPA

在本仓库根目录运行，无需先接入模板或填写 `.env`：

```bash
bash scripts/install.sh build /你的/iOS项目目录
```

会自动优先选择 workspace，读取 Xcode 的真实 scheme、Team 和签名配置，输出到目标项目的 `build/`。存在多个 App 时提示选择；CI 可使用 `--non-interactive --scheme MyApp`。若缺少 fastlane 且已安装 Homebrew，会自动安装 fastlane。已有 Fastfile 和环境配置不会改写，Xcode 签名及项目依赖仍需正常。

添加 `--dry-run` 可先查看识别结果。详见[一键打包说明](docs/one_command_ipa.md)。Homebrew v1.3.1 起可直接执行 `xship build /你的/iOS项目目录`，Ruby、fastlane 和打包脚本会一并安装。

### 打包上传到蒲公英（Pgyer）与自动推送通知

支持通过蒲公英 API v2 单独上传已有 IPA / APK，或在 `xship build` / `xship android` / `xship flutter` 后加 `--pgyer` 一键打包上传，终端实时显示上传进度条与下载短链，并可选自动推送 **飞书群机器人（支持 Secret 签名校验）** 或 **Bark（iOS 锁屏推送，点击直达下载页）**：

```bash
export PGYER_API_KEY="公司:key1,个人:key2"   # 单个 key 不询问，多个逗号分隔时自动交互选择
export XSHIP_FEISHU_WEBHOOK="https://open.feishu.cn/open-apis/bot/v2/hook/你的hook"
export XSHIP_FEISHU_SECRET="可选签名Secret"
export XSHIP_BARK_URL="https://api.day.app/你的DeviceKey"

# 单独上传已有 IPA 或 Android APK
xship pgyer ./build/MyApp.ipa --desc "修复登录问题"
xship pgyer ./build/app-release.apk --desc "Android 测试包"

# 原生 iOS / 原生 Android / Flutter 双端一键打包并上传
xship build /你的/iOS项目目录 --export-method ad-hoc --pgyer --pgyer-desc "测试包"
xship android /你的/Android项目目录 --variant Release --pgyer --pgyer-desc "Android 测试包"
xship flutter /你的/Flutter项目目录 --platform all --export-method ad-hoc --pgyer --pgyer-desc "双端测试包"
```

认证读取优先级：`--pgyer-api-key` > 环境变量 `PGYER_API_KEY` > 项目 `fastlane/.env`。当同时配置多个通知目标（支持 `"别名:URL"`，如飞书 + Bark 或多台手机）时，交互式终端会在开始打包/上传前询问选择推送对象（支持单选、逗号多选、`all` 或 `0` 不推送）。支持 `--install-type`、`--password`、`--channel`、`--notify`、`--bark`、`--feishu-secret`、`--no-notify`、`--no-wait` 和 `--dry-run`。

### 验包、体积对比与环境体检

```bash
# 验包（支持 .ipa / .apk，含 iOS 上架雷区检测与 CI 域名护栏）
xship inspect ./build/MyApp.ipa --forbid-host dev.example.com
xship inspect ./build/app-release.apk

# 双包体积对比（或 --diff last 自动对比本地台账中的上一次构建）
xship inspect --diff ./old.ipa ./new.ipa
xship inspect --diff last ./build/MyApp.ipa

# 环境一键体检 & 本地发布台账（支持 --pgyer-desc auto 只读提取 Git 增量更新说明）
xship doctor
xship history --limit 10

# 项目预设一键交付（.xship.yml，含域名门禁与双端聚合通知）、跨端版本递增、CI 模板生成
xship ship --init && xship ship uat --bump build
xship bump patch --dry-run
xship init-ci github --preset uat
```

### 快速开始

使用 `curl` 一键安装：

```bash
curl -fsSL https://raw.githubusercontent.com/IOSTimor/xship/main/scripts/install.sh | bash -s -- /path/to/your/ios-project
```

或者先通过 Homebrew 安装命令：

```bash
brew install IOSTimor/xship/xship
xship init /path/to/your/ios-project
```

这要求 tap 仓库以 `IOSTimor/homebrew-xship` 发布，详情见 [docs/homebrew_tap.md](docs/homebrew_tap.md)。

然后进入目标 iOS 工程：

```bash
bundle install
bundle exec fastlane lanes
bundle exec fastlane ios validate_setup
bundle exec fastlane ios precheck_assets
bundle exec fastlane ios local_build scheme:"MyApp" export_method:"development"
```

安装脚本会在缺失时创建 `fastlane/.env`。已有根目录 `.env` 会在首次迁移时导入，之后请编辑 `fastlane/.env`。即使使用 `--force`，已有环境文件和素材也会保留。

### 核心工作流

- `local_build`：只导出本地 IPA
- `testflight_only`：只构建并上传到 TestFlight
- `submit_review`：基于已有构建提交审核
- `release_existing`：发布到已存在的 App Store Connect 应用
- `release_new`：可选先创建应用，再执行首发
- `metadata_only`：只上传 metadata 和 screenshots
- `precheck_assets`：预检查 metadata 和截图是否准备好
- `validate_setup`：检查当前模板识别到的路径和本地准备情况

### 安装方式

使用 `git clone`：

```bash
git clone https://github.com/IOSTimor/xship.git
cd xship/ios-newapp-template
bash scripts/create_project.sh /path/to/your/ios-project
```

如果目标工程已经有 `fastlane/`，明确强制覆盖时：

```bash
curl -fsSL https://raw.githubusercontent.com/IOSTimor/xship/main/scripts/install.sh | bash -s -- /path/to/your/ios-project --force
```

```bash
xship init /path/to/your/ios-project --force
```

安装脚本默认不会覆盖已有 `fastlane/`，只有显式传 `--force` 或设置 `FORCE_OVERWRITE=true` 才会覆盖。

如果自动探测不适合你的工程，也可以手动指定：

```bash
xship init /path/to/your/ios-project \
  --project MyApp.xcodeproj \
  --workspace MyApp.xcworkspace \
  --scheme MyApp \
  --app-name MyApp
```

### 最少要填的配置

在 `fastlane/.env` 中至少补这些值：

```dotenv
APP_IDENTIFIER=com.example.app
SCHEME=MyApp
PROJECT=MyApp.xcodeproj
TEAM_ID=ABCDE12345
```

如果要上传或发布，还要补 App Store Connect 认证信息：

```dotenv
APP_STORE_KEY_ID=
APP_STORE_ISSUER_ID=
APP_STORE_KEY_FILE=./fastlane/AuthKey_XXXXXXX.p8
```

`release_existing` 和 `release_new` 默认只上传二进制。上传素材需显式设置 `upload_metadata:true` / `upload_screenshots:true`，并先替换示例内容。提交已有构建时，可通过 `build_number` 和 `version` 指定构建。

### 最常用命令

本地 IPA：

```bash
bundle exec fastlane ios local_build scheme:"MyApp" export_method:"development"
```

已有 App 发布：

```bash
bundle exec fastlane ios release_existing \
  scheme:"MyApp" \
  app_identifier:"com.example.app" \
  version:"1.0.0" \
  build_number:"1"
```

只传 TestFlight：

```bash
bundle exec fastlane ios testflight_only \
  scheme:"MyApp" \
  app_identifier:"com.example.app" \
  version:"1.0.0" \
  build_number:"1"
```

提交审核：

```bash
bundle exec fastlane ios submit_review \
  app_identifier:"com.example.app" \
  upload_metadata:true \
  upload_screenshots:true
```

### 适合使用的情况

- 你的 iOS 工程已经能在 Xcode 正常签名和构建
- 你希望有一套可复用的 fastlane 模板，而不是一次性脚本
- 你只想解决发布自动化，不想把仓库变成工程脚手架

### 不适合使用的情况

- 你想要完整的 Xcode 工程脚手架
- 你默认就需要 `match`
- 你希望这个仓库代替 Apple 侧配置、签名配置或权限配置

### 项目结构

```text
.
├── docs/
│   ├── fastlane_ios_onboarding_guide.md
│   ├── releases/
│   └── troubleshooting.md
├── Formula/
└── ios-newapp-template/
    ├── Gemfile
    ├── Makefile
    ├── fastlane/
    │   ├── .env.example
    │   ├── .env.default
    │   ├── Appfile
    │   ├── Fastfile
    │   ├── metadata/
    │   └── screenshots/
    └── scripts/
```

### AI Agent Skill 与 Codex 插件

本仓库内置标准 Agent Skill（[skills/xship/SKILL.md](skills/xship/SKILL.md)）和 Codex 插件清单（[.codex-plugin/plugin.json](.codex-plugin/plugin.json)），可让 AI 编程助手基于本机 `xship` CLI 安全执行环境体检、打包导出、验包与体积对比、蒲公英上传、飞书/Bark 通知及 App Store 发布流程（内置 `--dry-run`、`--non-interactive` 与高危操作确认门禁）。

- **前置条件**：先在本机安装 `xship`（`brew install IOSTimor/xship/xship`），并确保本地 Xcode / Flutter / Android 签名环境可用。
- **安装使用**：执行 `xship skill install` 即可一键将内置 Skill 软链到本机 Gemini/Antigravity、Codex 或 Agents 全局技能目录（后续 `brew upgrade xship` 自动同步最新版；可执行 `xship skill status` 查看状态），或在 Codex 中作为插件加载本仓库。

### 更多文档

- 上手指南: [docs/fastlane_ios_onboarding_guide.md](docs/fastlane_ios_onboarding_guide.md)
- FAQ / 故障排查: [docs/troubleshooting.md](docs/troubleshooting.md)
- Release 草稿: [docs/releases/v1.2.1.md](docs/releases/v1.2.1.md)
- Homebrew Tap 说明: [docs/homebrew_tap.md](docs/homebrew_tap.md)
- Tap 仓库模板: [templates/homebrew-tap/README.md](templates/homebrew-tap/README.md)
- Tap 仓库脚手架脚本: [scripts/prepare_homebrew_tap_repo.sh](scripts/prepare_homebrew_tap_repo.sh)
- 参与贡献: [CONTRIBUTING.md](CONTRIBUTING.md)
- 安全策略: [SECURITY.md](SECURITY.md)

## Development checks

```bash
python3 -m unittest discover -s tests -v
```

The tests use temporary projects and action doubles. If fastlane is installed, they also check actual dotenv loading. No test builds an app or uploads to Apple. CI runs the suite on macOS and Linux.

## Unified CLI commands (v2.0.0+)

```bash
xship init /path/to/app
xship build /path/to/ios-app
xship flutter /path/to/flutter-app --export-method app-store --build-number 42
xship inspect ./build/MyApp.ipa --forbid-host dev.example.com
xship testflight /path/to/app
xship metadata /path/to/app --screenshots
xship submit /path/to/app --version 2.0.0 --build-number 42
xship docs
```

Release commands use your project's existing fastlane setup. Initialize once with `xship init /path/to/app`, configure `fastlane/.env`, and prepare real metadata/screenshots before uploading. `submit` requires the exact version/build and defaults to using remote assets and manual release after approval. Append `--dry-run` to preview without contacting Apple. See [发布子命令说明](docs/release_commands.md).
