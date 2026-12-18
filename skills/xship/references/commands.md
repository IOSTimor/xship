# xship CLI Reference

Quick reference for `xship` subcommands, flags, and environment variables.

## 1. Environment & History

### `xship doctor [PROJECT_DIR]`
Check Xcode, signing profiles (including expiration warnings), Flutter, Android, Pgyer, and notification readiness.
- `--warn-days DAYS`: profile expiration warning threshold (default: `30`)
- `--strict`: exit non-zero on warnings
- `--json`: JSON health report

### `xship history [PROJECT_DIR]`
Inspect local build and Pgyer upload ledger (`~/.cache/xship/history.jsonl`).
- `--limit N`: max records (default: `20`)
- `--platform ios|android`: filter by platform
- `--all`: show across all projects
- `--json`: JSON output
- `--clear`: clear ledger (destructive; require confirmation)

### `xship docs [--url]`
Open the public user guide in the default browser (`--url` prints the URL only without opening a browser).

### `xship skill <install|status|uninstall>`
Install, inspect, or remove the bundled `xship` Agent Skill across Gemini/Antigravity, Codex, and Agents global directories (defaults to symlinking the Homebrew `opt/xship` path so `brew upgrade xship` keeps the skill up to date automatically).
- `--target auto|gemini|codex|agents|all`: target skill directory (default: `auto`)
- `--copy`: copy files instead of creating a symlink
- `--force`: overwrite an existing skill directory or symlink
- `--dry-run`: preview planned changes without modifying files
- `--json`: output structured status/result as JSON

## 2. Preset Delivery & Versioning

### `xship ship <PRESET> [PROJECT_DIR]`
Run a named preset from `.xship.yml` (`bump -> pre_build -> build -> host guard -> upload -> post_build`).
- `--init`: create starter `.xship.yml` (add `--force` to overwrite)
- `--list`: list presets in `.xship.yml`
- `--config PATH`: custom YAML config path
- `--bump build|patch|minor|major`: override version bump
- `--xcode VERSION_OR_PATH`, `--build-name VERSION`, `--build-number NUMBER`
- `--pgyer-desc TEXT` (supports `auto`, `auto:5`, `auto:<tag>`)
- `--no-notify`, `--non-interactive`, `--dry-run`

### `xship bump [build|patch|minor|major] [PROJECT_DIR]`
Increment version or build number for Flutter, Android, or iOS.
- `--type auto|flutter|ios|android`
- `--module NAME`: Android Gradle module (default: `app`)
- `--version X.Y.Z`, `--build NUMBER`: explicit overrides
- `--dry-run`, `--json`

## 3. Local Builds

### `xship build [PROJECT_DIR]` (Native iOS)
Export a local `.ipa`.
- `--project PATH`, `--workspace PATH`, `--scheme NAME`, `--configuration NAME` (default: `Release`)
- `--xcode VERSION_OR_PATH`: e.g. `26`, `27.2`, or `/Applications/Xcode.app`
- `--export-method development|ad-hoc|enterprise|app-store`
- `--output-dir PATH`, `--no-provisioning-updates`, `--no-inspect`
- `--result-json PATH`, `--non-interactive`, `--dry-run`
- Pgyer/notify options: `--pgyer`, `--pgyer-api-key KEY`, `--pgyer-desc TEXT`, `--pgyer-install-type 1|2|3|public|password|invite`, `--pgyer-password PWD`, `--pgyer-channel SHORTCUT`, `--no-pgyer-wait`, `--notify URL`, `--bark URL_OR_KEY`, `--feishu-secret SECRET`, `--no-notify`

### `xship android [PROJECT_DIR]` (Native Android)
Build `.apk` or `.aab` via `./gradlew`.
- `--format apk|appbundle` (default: `apk`)
- `--variant NAME` (default: `Release`), `--module NAME` (default: `app`), `--task TASK`
- `--clean`, `--gradle-arg ARG` (repeatable), `--output-dir PATH`, `--no-inspect`
- `--result-json PATH`, `--non-interactive`, `--dry-run`
- Supports the same `--pgyer*` and `--notify` / `--bark` / `--feishu-secret` / `--no-notify` flags as `xship build`.

### `xship flutter [PROJECT_DIR]` (Flutter iOS / Android)
Build Flutter `.ipa` and/or `.apk`/`.aab`.
- `--platform ios|android|all` (default: `ios`)
- `--android-format apk|appbundle`, `--split-per-abi`
- `--export-method development|ad-hoc|enterprise|app-store`, `--export-options-plist PATH`
- `--flavor NAME`, `--target PATH`, `--build-name VERSION`, `--build-number NUMBER`
- `--dart-define KEY=VALUE` (repeatable), `--dart-define-from-file PATH` (repeatable)
- `--flutter-arg ARG` (repeatable), `--flutter-bin PATH`, `--fvm`, `--xcode VERSION_OR_PATH`
- `--clean`, `--skip-pub-get`, `--output-dir PATH`, `--no-inspect`
- `--result-json PATH`, `--non-interactive`, `--dry-run`
- Supports the same `--pgyer*` and `--notify` / `--bark` / `--feishu-secret` / `--no-notify` flags as `xship build`.

## 4. Package Inspection & Pgyer Upload

### `xship inspect <IPA_OR_APK_PATH>`
Inspect version, signing, embedded domains, store checks, or compare sizes.
- `--forbid-host HOST`: fail if domain/subdomain is embedded (repeatable)
- `--expect-host HOST`: fail if domain/subdomain is missing (repeatable)
- `--diff <OLD_PKG> <NEW_PKG>` or `--diff last <NEW_PKG>`
- `--verbose`, `--all-domains`, `--json`

### `xship compliance [PROJECT_DIR_OR_PKG]`
Run Apple App Store (iOS) and Google Play (Android) pre-submission compliance checks on a project directory (iOS/Android/Flutter) or exported `.ipa`/`.apk` (`CLEAR` / `WARN` / `BLOCKED`).
- `--platform auto|ios|android|all`: target platform(s) (default: `auto`)
- `--min-target-sdk N`: minimum Google Play `targetSdkVersion` (default: `35`)
- `--strict`: exit non-zero on warnings in addition to blockers
- `--json`: JSON compliance report with guideline IDs and fixes

### `xship pgyer <IPA_OR_APK_PATH>`
Upload an existing `.ipa` or `.apk` to Pgyer API v2.
- `--api-key KEY`, `--build-type ios|android`, `--project-dir PATH`
- `--desc TEXT` (supports `auto` / `auto:5` / `auto:<tag>`)
- `--install-type 1|2|3|public|password|invite`, `--password PWD`, `--channel SHORTCUT`
- `--poll-timeout SEC` (default: `180`), `--poll-interval SEC` (default: `3`), `--no-wait`
- `--notify URL`, `--bark URL_OR_KEY`, `--feishu-secret SECRET`, `--no-notify`
- `--non-interactive`, `--dry-run`

## 5. CI & App Store / Fastlane Releases

### `xship init-ci <github|gitlab|azure> [PROJECT_DIR]`
Generate non-interactive CI/CD pipeline YAML.
- `--preset NAME`, `--output PATH`, `--force`, `--dry-run`

### `xship init <PROJECT_DIR>`
Install standardized Fastlane release template into an existing iOS project (preserves existing `.env` and assets; requires `--force` to overwrite `fastlane/`).
- `--project PATH`, `--workspace PATH`, `--scheme NAME`, `--app-name NAME`, `--force`

### `xship testflight | metadata | submit [PROJECT_DIR]`
Run App Store Connect release lanes via an existing Fastlane setup (`fastlane/.env` with `APP_STORE_KEY_ID`, `APP_STORE_ISSUER_ID`, `APP_STORE_KEY_FILE`).
- Common flags (all three): `--app-identifier BUNDLE_ID`, `--dry-run`, `--non-interactive`
- `testflight`: `--scheme NAME`, `--project PATH`, `--workspace PATH`, `--configuration NAME`, `--version VERSION`, `--build-number NUMBER`, `--groups GROUPS`, `--testers EMAILS`, `--changelog TEXT`, `--external`, `--[no-]wait`
- `metadata`: `--[no-]metadata` (default on), `--[no-]screenshots` (auto-detect)
- `submit`: `--version VERSION` (required), `--build-number NUMBER` (required), `--[no-]metadata` (default off), `--[no-]screenshots` (default off), `--automatic-release`

## 6. Common Environment Variables

- `PGYER_API_KEY`: single key or comma-separated labeled keys (`"work:key1,personal:key2"`); falls back to `fastlane/.env`
- `PGYER_DESC`, `PGYER_INSTALL_TYPE`, `PGYER_PASSWORD`, `PGYER_CHANNEL`
- `XSHIP_NOTIFY_URL`, `XSHIP_FEISHU_WEBHOOK`, `XSHIP_FEISHU_SECRET`, `XSHIP_WECOM_WEBHOOK`, `XSHIP_DINGTALK_WEBHOOK`, `XSHIP_BARK_URL`
- `XSHIP_NO_UPDATE_CHECK=1`: disable update check prompt
