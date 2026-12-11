# xship 用户操作手册

适用版本：`v2.1.1+`。面向第一次使用 `xship` 的 iOS / Flutter 开发者。

随时执行 `xship docs` 在默认浏览器打开本手册；`xship docs --url` 只输出网址，适合远程终端或 CI。

`xship` 是本项目提供的统一命令行工具，用于原生 iOS / Flutter 本地打 IPA、上传 TestFlight、更新元数据截图及提交 App Store 审核。

## 目录

- [1. 先选你要做的事](#1-先选你要做的事)
- [2. 安装、升级和查看版本](#2-安装升级和查看版本)
- [3. 项目路径怎么填](#3-项目路径怎么填)
- [4. 原生 iOS 本地打 IPA（无需 API 认证）](#4-原生-ios-本地打-ipa无需-api-认证)
- [5. Flutter 独立打包 CI 命令（无需 Fastlane）](#5-flutter-独立打包-ci-命令无需-fastlane)
  - [5.1 上传到蒲公英（Pgyer）](#51-上传到蒲公英pgyer)
- [6. 发布前的一次性配置](#6-发布前的一次性配置)
- [7. 上传 TestFlight](#7-上传-testflight)
- [8. 上传描述和截图](#8-上传描述和截图)
- [9. 提交指定构建审核](#9-提交指定构建审核)
- [10. 一次版本发布的完整顺序](#10-一次版本发布的完整顺序)
- [11. 参数速查](#11-参数速查)
- [12. 常见问题](#12-常见问题)

## 1. 先选你要做的事

| 目的 | 命令 | 需要先初始化项目模板吗 | 需要 Apple 上传认证吗 | 会发生什么 |
|---|---|---|---|---|
| 查看当前版本 | `xship --version` | 不需要 | 不需要 | 输出当前 `xship` 版本号 |
| 打开操作手册 | `xship docs` | 不需要 | 不需要 | 默认浏览器打开本手册 |
| 原生 iOS 打本地包 | `xship build` | 不需要 | 不需要 API Key；仍需 Xcode 签名 | 构建并导出本地 IPA，完成后自动展示版本与域名核对表 |
| Flutter 独立打 IPA | `xship flutter` | 不需要 | 不需要 API Key；仍需 Xcode 签名 | 通过 `flutter build ipa` 导出 IPA，完成后自动展示核对表 |
| 验包（版本/签名/域名） | `xship inspect <xxx.ipa>` | 不需要 | 不需要 | 解析 IPA 版本、签名、环境及内置域名/接口地址，支持 CI 护栏 |
| 上传蒲公英（内测分发） | `xship pgyer <xxx.ipa>` 或 `build/flutter --pgyer` | 不需要 | 不需要 Apple Key；需 `PGYER_API_KEY` | 通过蒲公英 API v2 流式上传 IPA（带实时进度条），输出下载短链与二维码 |
| 初始化发布模板 | `xship init "/项目目录"` | 这是初始化动作 | 初始化时不需要 | 写入 `fastlane/` 发布配置模板 |
| 上传 TestFlight | `xship testflight` | 需要 | 需要 | 构建 App Store 包并上传 |
| 上传描述／截图 | `xship metadata` | 需要 | 需要 | 更新线上素材，不上传 IPA |
| 提交审核 | `xship submit` | 需要 | 需要 | 选择已有构建提交审核，不重新构建 |

只想打本地包（原生 iOS 或 Flutter）：完成第 2～5 节即可。**不必填写 `.env` 或申请 API Key。**

## 2. 安装、升级和查看版本

先安装 macOS、完整 Xcode 和 [Homebrew](https://brew.sh/)，并在 Xcode 中打开过你的 App，确保其能正常构建、签名和归档。

首次安装，一行即可：

```bash
brew install IOSTimor/tap/xship
```

Homebrew 会自动添加 `IOSTimor/homebrew-tap` 并一并安装所需的 Ruby 和 fastlane。工具不会替你创建 Xcode 项目、开发者账号或证书。

升级到最新版：

```bash
brew update
brew upgrade xship
```

> 交互式终端运行命令时，`xship` 每 24 小时会自动检查一次是否有新版本，并在发现新版本时询问是否立即通过 Homebrew 升级；如需关闭可设置 `export XSHIP_NO_UPDATE_CHECK=1`（CI 与 `--non-interactive` 模式下默认不弹窗）。

查看已安装版本及帮助：

```bash
xship --version
xship --help
```

## 3. 项目路径怎么填

本手册里的 `/path/to/app` 是占位符，要替换成**你的 App 源码文件夹**，不是本工具的安装目录。

例如你的目录是：

```text
/Users/yourname/Projects/MyApp/
├── MyApp.xcodeproj
├── MyApp.xcworkspace
├── Podfile
└── MyApp/
```

那么输入：

```bash
xship build "/Users/yourname/Projects/MyApp"
```

路径包含空格时，保留两侧双引号。也可以把 Finder 中的文件夹拖进终端来填入路径。

先进入 App 文件夹后，可以省略路径：

```bash
cd "/Users/yourname/Projects/MyApp"
xship build
```

省略路径始终代表当前终端目录。发布命令需要该目录下有 `fastlane/Fastfile`；如果模板放在 `ios/fastlane`，发布命令应把 `ios/` 作为项目目录。

## 4. 原生 iOS 本地打 IPA（无需 API 认证）

```bash
xship build "/path/to/app"
```

它会优先选择 workspace，读取真实 iOS App scheme、Team 和签名信息。多个候选时会提示选择。默认使用 Release 构建配置、development 导出方式，不上传 Apple，也不会给项目安装发布模板。

成功后查找：

```text
<项目目录>/build/<Scheme>-<时间戳>.ipa
```

### 指定多版本 Xcode（无需 `sudo xcode-select`）

本机同时安装了多个 Xcode（例如 `Xcode-26.3.app` 和 `Xcode-27.2.app`）时，可直接用 `--xcode` 为本次打包指定版本，不改动系统全局设置：

```bash
xship build "/path/to/app" --xcode 26
xship build "/path/to/app" --xcode 27.2
xship build "/path/to/app" --xcode /Applications/Xcode-26.3.app
```

### 预览与常用选项

```bash
# 仅预览识别结果，不实际归档导出
xship build "/path/to/app" --dry-run

# 指定工程入口、导出方式和输出目录
xship build "/path/to/app" --workspace MyApp.xcworkspace --scheme MyApp
xship build "/path/to/app" --export-method ad-hoc --output-dir artifacts/ipa
```

`--project` 和 `--workspace` 只能选一个。development／ad-hoc IPA 的安装设备需要符合签名配置。

## 5. Flutter 独立打包 CI 命令（无需 Fastlane）

`xship flutter` 是专门为 Flutter 项目设计的独立打包命令，直接调用官方 `flutter build ipa --release`，**不需要初始化 `fastlane/`，也不需要 `.env`**。

### 基本用法

```bash
xship flutter "/path/to/flutter-app"
```

### CI / 生产环境完整示例

```bash
xship flutter "/path/to/flutter-app" \
  --export-method app-store \
  --flavor prod \
  --target lib/main_prod.dart \
  --build-name 2.1.0 \
  --build-number 42 \
  --dart-define API_ENV=prod \
  --dart-define-from-file env/prod.json \
  --xcode 26 \
  --output-dir ./build/ipa
```

### 常用开关

- `--export-method`：`development`（默认）、`ad-hoc`、`enterprise`、`app-store`
- `--export-options-plist PATH`：使用自定义 `ExportOptions.plist`（与 `--export-method` 二选一）
- `--xcode VERSION_OR_PATH`：按版本号（如 `26`、`27.2`）或 `.app` 路径指定 Xcode
- `--fvm` / `--flutter-bin PATH`：通过 `fvm flutter` 或指定 Flutter 路径执行
- `--clean` / `--skip-pub-get`：控制构建前是否执行 `flutter clean` 或跳过 `flutter pub get`
- `--dry-run`：仅校验项目并打印即将执行的全部命令，不实际构建

### GitHub Actions 示例

```yaml
- run: brew install IOSTimor/tap/xship
- run: |
    xship flutter . \
      --export-method app-store \
      --build-number ${{ github.run_number }} \
      --output-dir ./artifacts
```

### 5.1 上传到蒲公英（Pgyer）

无需初始化 Fastlane 模板，支持 **单独上传已有 IPA** 或在 `build` / `flutter` 时 **一键打包并上传**，终端实时展示上传进度条、下载短链和二维码链接。

**1）配置蒲公英 API Key（API v2，仅需一个 Key）**

在蒲公英官网「账号设置 → API 信息」获取 API Key，按以下优先级读取（任选一种即可）：

1. 命令行临时传参：`--api-key` / `--pgyer-api-key`
2. 环境变量（推荐，本机 `~/.zshrc` 或 CI Secret）：
   ```bash
   # 单个账号（不询问，直接使用）
   export PGYER_API_KEY="你的蒲公英API_KEY"

   # 多个账号用逗号分隔（上传时自动交互询问选哪一个，可选“名称:key”方便辨认）
   export PGYER_API_KEY="公司:key1,个人:key2"
   ```
3. 项目级配置：在项目目录 `fastlane/.env` 中写入 `PGYER_API_KEY=你的蒲公英API_KEY`

**2）常用操作命令**

```bash
# 单独上传已有 IPA
xship pgyer ./build/MyApp.ipa --desc "修复登录闪退，优化首页加载"

# 设置密码安装 / 指定渠道
xship pgyer ./build/MyApp.ipa --desc "内部测试包" --install-type password --password 1234 --channel qa-team

# 原生 iOS 一键打包并上传蒲公英（注意参数是 --pgyer-desc）
xship build /path/to/app --export-method ad-hoc --pgyer --pgyer-desc "测试包"

# Flutter 一键打包并上传蒲公英
xship flutter /path/to/flutter-app --export-method ad-hoc --pgyer --pgyer-desc "测试包"

# 仅校验参数与 API Key 是否就绪（不实际打包/上传）
xship pgyer ./build/MyApp.ipa --dry-run
xship build /path/to/app --export-method ad-hoc --pgyer --dry-run
```

> 说明：蒲公英内测分发需使用 `ad-hoc`、`enterprise` 或 `development` 导出方式；传入 `--export-method app-store --pgyer` 会在编译前直接拦截报错。

## 6. 发布前的一次性配置

这一步仅用于 `testflight`、`metadata`、`submit`。发布子命令复用项目里的 fastlane lane，不会套用本地 `build` 的自动识别结果。

### 6.1 初始化发布模板

```bash
xship init "/path/to/app"
```

初始化后主要文件如下：

```text
你的 App/
├── Gemfile
├── Makefile
└── fastlane/
    ├── Fastfile
    ├── Appfile
    ├── .env.example
    ├── .env.default
    ├── .env                 # 本地配置，不提交 Git
    ├── metadata/
    └── screenshots/
```

安装器默认拒绝覆盖已有 fastlane 配置。明确需要更新模板时，可传 `--force` 替换工作流代码并保留已有 `.env` 和素材文件。

### 6.2 核对工程配置

打开 **App 项目的** `fastlane/.env`，保留并校正生成的值。例如 CocoaPods 工程：

```dotenv
SCHEME=MyApp
PROJECT=MyApp.xcodeproj
WORKSPACE=MyApp.xcworkspace
CONFIGURATION=Release
```

没有 workspace 的原生工程可将 `WORKSPACE=` 留空。路径相对项目根目录；scheme 必须真实存在，可在项目目录执行 `xcodebuild -list -workspace MyApp.xcworkspace` 核对。

### 6.3 配置认证

详细步骤请看 **[认证信息获取与配置](authentication.md)**，包括 Apple 后台点击路径和完整字段说明。

推荐团队 API Key（Bundle ID、Key ID、Issuer ID、`.p8` 私钥路径）。上传和审核也可以用 Apple ID 登录，但需要处理双重认证／会话。

### 6.4 Ruby 依赖

发布命令遇到 `Gemfile` 时，会在项目目录检查依赖，缺失时执行 `bundle install`，再用 `bundle exec fastlane`。可在项目目录手动检查本地配置：

```bash
bundle install
bundle exec fastlane ios validate_setup
```

## 7. 上传 TestFlight

在已配置的 App 目录执行：

```bash
xship testflight
```

指定版本、构建号和测试说明：

```bash
xship testflight --version 2.0.0 --build-number 42 --changelog "修复已知问题"
```

等待 Apple 构建处理完成，或分发给外部测试组：

```bash
xship testflight --wait
xship testflight --external --groups ExternalTesters
```

外部分发会自动等待处理，必须提供 `--groups`，不能配 `--no-wait`。

## 8. 上传描述和截图

先替换 `fastlane/metadata/` 模板文案、填写真实 URL 并在 `fastlane/screenshots/` 准备截图。只保留你真正维护的语言目录。

上传前可做严格的本地素材检查：

```bash
bundle exec fastlane ios precheck_assets strict:true upload_metadata:true upload_screenshots:true
```

上传描述和截图：

```bash
xship metadata --screenshots

# 只上传文案，不上传截图
xship metadata --no-screenshots

# 只上传截图，不上传文案
xship metadata --no-metadata --screenshots
```

## 9. 提交指定构建审核

在 App Store Connect 确认上传的构建处理完成，并准备审核资料后执行：

```bash
xship submit --version 2.0.0 --build-number 42
```

`--version` 和 `--build-number` 都是必填。默认沿用线上素材，审核通过后手动发布，不重新构建、不再次上传 IPA。

需要同时上传本地素材或审核通过后自动发布时：

```bash
xship submit --version 2.0.0 --build-number 42 --metadata --screenshots --automatic-release
```

## 10. 一次版本发布的完整顺序

```bash
# 1. 可选：先打一个本地测试包（原生 iOS 或 Flutter）
xship build --xcode 26
# 或 Flutter:
# xship flutter --xcode 26

# 2. 构建并上传本次要发布的构建
xship testflight --version 2.0.0 --build-number 42 --wait

# 3. 本地素材准备好后，更新 App Store 描述及截图
xship metadata --screenshots

# 4. 确认远端资料及该构建就绪，再提交审核
xship submit --version 2.0.0 --build-number 42
```

发布子命令可先添加 `--dry-run` 预览执行计划：

```bash
xship testflight --dry-run
xship metadata --screenshots --dry-run
xship submit --version 2.0.0 --build-number 42 --dry-run
```

## 11. 参数速查

所有命令都可使用 `xship COMMAND --help` 查看完整选项。

| 命令 | 主要参数 |
|---|---|
| `--version` / `-v` | 打印当前 `xship` 版本号 |
| `docs` | `--url`（只输出文档链接）、`--help` |
| `init` | `--force`、`--project`、`--workspace`、`--scheme`、`--app-name`、`--skip-generate-env` |
| `build` | `--project` 或 `--workspace`、`--scheme`、`--configuration`、`--xcode`、`--export-method`、`--output-dir`、`--non-interactive`、`--no-provisioning-updates`、`--no-inspect`、`--pgyer`、`--pgyer-api-key`、`--pgyer-desc`、`--pgyer-install-type`、`--pgyer-password`、`--pgyer-channel`、`--no-pgyer-wait`、`--dry-run` |
| `flutter` | `--export-method`、`--export-options-plist`、`--flavor`、`--target`、`--build-name`、`--build-number`、`--dart-define`、`--dart-define-from-file`、`--xcode`、`--non-interactive`、`--fvm`、`--flutter-bin`、`--output-dir`、`--clean`、`--skip-pub-get`、`--no-inspect`、`--pgyer`、`--pgyer-api-key`、`--pgyer-desc`、`--pgyer-install-type`、`--pgyer-password`、`--pgyer-channel`、`--no-pgyer-wait`、`--dry-run` |
| `inspect` | `--forbid-host HOST`（命中则失败）、`--expect-host HOST`（缺失则失败）、`--all-domains`、`--json` |
| `pgyer` | `--api-key`／`--pgyer-api-key`、`--project-dir`、`--desc`／`--pgyer-desc`、`--install-type`（`1`/`public`、`2`/`password`、`3`/`invite`）、`--password`、`--channel`、`--poll-timeout`、`--poll-interval`、`--wait`／`--no-wait`、`--dry-run` |
| `testflight` | `--app-identifier`、`--scheme`、`--project`、`--workspace`、`--configuration`、`--version`、`--build-number`、`--changelog`、`--groups`、`--testers`、`--external`、`--wait`／`--no-wait`、`--non-interactive`、`--dry-run` |
| `metadata` | `--app-identifier`、`--metadata`／`--no-metadata`、`--screenshots`／`--no-screenshots`、`--non-interactive`、`--dry-run` |
| `submit` | 必填 `--version` 和 `--build-number`；可选 `--app-identifier`、`--metadata`、`--screenshots`、`--automatic-release`、`--non-interactive`、`--dry-run` |

## 12. 常见问题

| 现象 | 怎么处理 |
|---|---|
| `command not found: xship` | 执行 `brew install IOSTimor/tap/xship`，确认终端 `PATH` 包含 Homebrew bin |
| Pod / 老项目报 deployment target 不兼容当前 Xcode | 使用 `--xcode 26`（或 `--xcode /Applications/Xcode-26.3.app`）切到对应 Xcode 版本打包 |
| `No Xcode project/workspace found` | 检查路径是否是 App 目录，或用 `--workspace`／`--project` 指向工程 |
| `Not a Flutter project (missing pubspec.yaml)` | `xship flutter` 需要传入 Flutter 根目录（包含 `pubspec.yaml` 和 `ios/`） |
| 出现多个 scheme | 选 App 对应项；CI 中显式提供 `--scheme` |
| `Release setup not found` | 在项目目录执行 `xship init` 并配置 `fastlane/.env` |
| `API key configuration is incomplete` | Key ID、Issuer ID、私钥路径必须一起填写；切换 Apple ID 时把三项一起清空 |
| `.p8` 文件不存在 | 核对路径相对于项目根目录，或改用绝对路径 |
| 签名／profile 错误 | 在 Xcode 检查 Team、证书、profile 和设备；上传 API Key 不等于签名证书 |
| `no screenshot files` | 提供 png/jpg/jpeg 图片；不上传截图可加 `--no-screenshots` |
| submit 提示缺少版本／构建号 | 从 App Store Connect 确认要提交的值，并同时提供 `--version` 和 `--build-number` |
| `Pgyer API key not found` | 配置环境变量 `PGYER_API_KEY`、写入项目 `fastlane/.env`，或传 `--api-key`／`--pgyer-api-key` |
| `Cannot upload an app-store IPA to Pgyer` | 蒲公英不支持直接安装 `app-store` 包，改用 `--export-method ad-hoc`、`enterprise` 或 `development` |

更多背景：[认证指南](authentication.md)、[本地打包说明](one_command_ipa.md)、[发布命令说明](release_commands.md)、[故障排查](troubleshooting.md)。
