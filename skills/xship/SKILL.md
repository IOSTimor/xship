---
name: xship
description: Use when building, inspecting, auditing store compliance, versioning, or delivering iOS, Android, or Flutter apps with the local xship CLI—including IPA/APK/AAB builds (`xship build`, `xship android`, `xship flutter`), package inspection and size diffs (`xship inspect --forbid-host`, `--diff`), App Store & Google Play pre-submission compliance audits (`xship compliance`), Pgyer (蒲公英) uploads with Feishu/Bark notifications (`xship pgyer`), preset-driven delivery via `.xship.yml` (`xship ship`), version bumping (`xship bump`), environment/signing diagnostics (`xship doctor`), build history (`xship history`), CI template generation (`xship init-ci`), or Fastlane/TestFlight/App Store release flows (`xship init`, `testflight`, `metadata`, `submit`). Do not use for writing app feature code, scaffolding new Xcode projects, or configuring fastlane match.
---

# xship

Operate the local `xship` CLI to diagnose mobile build environments, export iOS/Android/Flutter packages, inspect artifacts, and run repeatable delivery workflows.

`xship` relies on the local machine's toolchain (Xcode, signing certificates/profiles, Ruby/Fastlane, Flutter/FVM, Android SDK/Gradle) and local credentials (`fastlane/.env` or environment variables). Never fabricate signing assets or hide missing Apple/environment prerequisites.

## Safety Tiers & Approval Gates

Classify every command before running it:

1. **Read-only / Preview (safe to run directly)**
   - `xship doctor [DIR] --json`
   - `xship inspect <PKG> --json`, `xship inspect --diff ...`
   - `xship compliance [DIR_OR_PKG] --json`
   - `xship history [DIR] --json`
   - `xship skill status --json`
   - `xship ship --list [DIR]`
   - Any mutating or release command with `--dry-run`
2. **Local Build / Repo Edits (preview with `--dry-run` first when non-trivial)**
   - `xship build`, `xship android`, `xship flutter` (without `--pgyer`)
   - `xship bump`, `xship init`, `xship ship --init`, `xship init-ci`
3. **External Side Effects / Destructive (require explicit user confirmation after `--dry-run`)**
   - `xship pgyer` or any build with `--pgyer` / `--upload-pgyer`
   - Sending Feishu or Bark notifications (`--notify`, `--bark`)
   - `xship testflight`, `xship metadata`, `xship submit`
   - `xship history --clear`, or `--force` overwrites of existing `fastlane/` / `.xship.yml` / CI files

Never run Tier 3 actions automatically unless the user explicitly asked to upload, notify, submit, or overwrite.

## Workflow

### 1. Verify CLI & Local Environment

Check `xship` availability:

```bash
command -v xship && xship --version
```

- If `xship` is missing:
  - If running inside the `xship` source repo, you may invoke `bash scripts/install.sh <subcommand> ...` after telling the user.
  - Otherwise, instruct the user to install via `brew install IOSTimor/xship/xship` and stop.
- Before building, uploading, or troubleshooting failures, run a read-only health check:

```bash
xship doctor [PROJECT_DIR] --json
```

Surface any blocking errors or expiring provisioning profiles immediately.

### 2. Route to the Right Subcommand

Choose the narrowest subcommand matching the user's goal:

| Goal | Subcommand |
|---|---|
| Check Xcode, profiles, Flutter, Android, Pgyer, or notify readiness | `xship doctor [DIR] --json` |
| Run a `.xship.yml` delivery preset (or initialize/list presets) | `xship ship <PRESET> [DIR]` / `--init` / `--list` |
| Build native iOS `.ipa` locally | `xship build [DIR]` |
| Build native Android `.apk` / `.aab` via Gradle | `xship android [DIR]` |
| Build Flutter iOS and/or Android packages | `xship flutter [DIR] --platform ios\|android\|all` |
| Inspect `.ipa`/`.apk` version, signing, domains, store checks, or size diff | `xship inspect <PKG>` / `--diff last <PKG>` |
| Run Apple App Store & Google Play pre-submission compliance audit (project or `.ipa`/`.apk`) | `xship compliance [DIR_OR_PKG] --json` |
| Upload an existing `.ipa`/`.apk` to Pgyer (蒲公英) + notify | `xship pgyer <PKG>` |
| Bump version or build number across Flutter / Android / iOS | `xship bump [build\|patch\|minor\|major] [DIR]` |
| View local build & upload ledger | `xship history [DIR] --json` |
| Generate GitHub Actions / GitLab CI / Azure Pipelines YAML | `xship init-ci <github\|gitlab\|azure> [DIR]` |
| Install, check, or uninstall the bundled `xship` Agent Skill | `xship skill <install\|status\|uninstall>` |
| Initialize Fastlane template or run TestFlight / metadata / App Store submit | `xship init` / `testflight` / `metadata` / `submit` |

For exact flags, environment variables, and examples, read [`references/commands.md`](references/commands.md).

### 3. Preview with `--dry-run` and `--non-interactive`

- **Always pass `--non-interactive`** on commands that support it (`build`, `android`, `flutter`, `pgyer`, `ship`, `testflight`, `metadata`, `submit`) so execution never hangs on interactive prompts (multiple Xcode installations, multiple schemes, multiple Pgyer keys, or multiple notification targets).
- If `--non-interactive` fails due to ambiguity, read the reported options and re-run with explicit flags (`--xcode`, `--scheme`, `--workspace`, `--project`, `--pgyer-api-key`, `--no-notify`, etc.) or ask the user which target to choose.
- Run `--dry-run` first to verify resolved paths, schemes, versions, and target platforms before executing real builds, version bumps, CI writes, or uploads.

### 4. Execute & Verify Output

- Prefer `--json` on `doctor`, `inspect`, `compliance`, `history`, and `bump` for reliable parsing.
- Use `--result-json <PATH>` on `build`, `android`, or `flutter` when downstream steps need machine-readable artifact metadata.
- When uploading to Pgyer (`--pgyer` or `xship pgyer`), default to `--pgyer-desc auto` (or `--desc auto` for `xship pgyer`) if the user did not supply a custom release note, so testers receive an automatic read-only `git log` summary.
- After producing an `.ipa` or `.apk`, verify it with `xship inspect <PKG> --json` (add `--forbid-host` / `--expect-host` when environment domain guards apply), and also run `xship inspect --diff last <PKG> --json` when prior build history exists so size changes are reported.
- For App Store releases, never invent placeholder metadata or screenshots; report missing Apple-side prerequisites or `fastlane/.env` variables clearly.

### 5. Report Clearly

Summarize:
- **Executed command(s)** and whether it was a `--dry-run` or live run.
- **Artifact & check results**: output file path(s), version/build number, signing/domain/size findings from `inspect`, or upload/release status.
- **Blockers / next steps**: missing env vars, expiring profiles, ambiguous targets, or Tier 3 confirmation needed.

## Operational Guardrails

- Never print or echo secret values (`PGYER_API_KEY`, `PGYER_PASSWORD`, `XSHIP_FEISHU_SECRET`, `.p8` contents, or webhook tokens) in responses or logs.
- Do not introduce `fastlane match` or rewrite working `fastlane/` setups unless explicitly requested.
- If a build fails inside Xcode, Gradle, or Flutter, report the concrete underlying error and suggest `xship doctor` if the failure looks environment-related.
