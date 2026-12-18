# homebrew-xship

Homebrew tap for [`xship`](https://github.com/IOSTimor/xship) — iOS & Flutter local IPA builder and App Store release CLI.

新用户从 [xship 用户操作手册](https://github.com/IOSTimor/xship/blob/main/docs/user_guide.md) 开始；账号配置请看 [认证指南](https://github.com/IOSTimor/xship/blob/main/docs/authentication.md)。

## Install

```bash
brew install IOSTimor/xship/xship
```

## Upgrade

```bash
brew update
brew upgrade xship
```

## Commands

```bash
xship init /path/to/your/ios-project       # Initialize fastlane release config
xship build /path/to/your/ios-project      # Build a local native iOS IPA
xship flutter /path/to/your/flutter-app    # Build a Flutter iOS IPA (CI-friendly)
xship testflight /path/to/app              # Build and upload to TestFlight
xship metadata /path/to/app --screenshots  # Upload metadata and screenshots
xship submit /path/to/app --version 2.0.0 --build-number 42
xship docs                                 # Open user guide
```

Append `--dry-run` to preview without contacting Apple or running Flutter/Xcode; run `xship COMMAND --help` for full options.

## Formula Source

- source repo: `IOSTimor/xship`
- source file: `Formula/xship.rb`

Scaffold this tap repository locally from the main repository:

```bash
bash scripts/prepare_homebrew_tap_repo.sh /path/to/homebrew-xship IOSTimor homebrew-xship
```
