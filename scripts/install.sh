#!/bin/bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
SCRIPT_NAME=${SCRIPT_NAME_OVERRIDE:-$SCRIPT_NAME}

version_gt() {
  local a=${1#v}
  local b=${2#v}
  local a1 a2 a3 b1 b2 b3
  IFS=. read -r a1 a2 a3 <<< "$a"
  IFS=. read -r b1 b2 b3 <<< "$b"
  a1=${a1:-0}; a2=${a2:-0}; a3=${a3:-0}
  b1=${b1:-0}; b2=${b2:-0}; b3=${b3:-0}
  if (( a1 != b1 )); then (( a1 > b1 )); return $?; fi
  if (( a2 != b2 )); then (( a2 > b2 )); return $?; fi
  (( a3 > b3 ))
}

check_for_updates() {
  local current="${REPO_REF:-}"
  [[ "${XSHIP_NO_UPDATE_CHECK:-0}" == "1" || -n "${CI:-}" ]] && return 0
  [[ "$current" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 0
  if [[ "${XSHIP_FORCE_UPDATE_CHECK:-0}" != "1" ]] && ! [[ -t 0 && -t 1 ]]; then
    return 0
  fi
  if [[ "${1:-}" == "docs" && "${2:-}" == "--url" ]]; then
    return 0
  fi
  local arg
  for arg in "$@"; do
    case "$arg" in
      --json|--non-interactive) return 0 ;;
    esac
  done

  local cache_file="${XSHIP_UPDATE_CACHE_FILE:-${XDG_CACHE_HOME:-$HOME/.cache}/xship/latest_version}"
  local cache_ttl="${XSHIP_UPDATE_CACHE_TTL:-86400}"
  [[ "$cache_ttl" =~ ^[0-9]+$ ]] || cache_ttl=86400
  local now
  now=$(date +%s)
  local latest=""
  local cached_at=0

  if [[ -f "$cache_file" ]]; then
    {
      read -r cached_at || true
      read -r latest || true
    } < "$cache_file"
  fi

  local need_refresh=0
  if [[ "${1:-}" == "--version" || "${1:-}" == "-v" ]]; then
    need_refresh=1
  elif [[ ! "$cached_at" =~ ^[0-9]+$ ]] || (( now - cached_at >= cache_ttl )) || [[ ! "$latest" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    need_refresh=1
  elif version_gt "$current" "$latest"; then
    need_refresh=1
  fi

  if (( need_refresh == 1 )); then
    if command -v curl >/dev/null 2>&1; then
      local owner="${REPO_OWNER:-IOSTimor}"
      local repo="${REPO_NAME:-xship}"
      local url="${XSHIP_UPDATE_CHECK_URL:-https://api.github.com/repos/${owner}/${repo}/tags?per_page=20}"
      local body=""
      body=$(curl -fsSL --connect-timeout 2 --max-time 3 -H "Accept: application/vnd.github+json" "$url" 2>/dev/null || true)
      if [[ -n "$body" ]]; then
        local best="" tag=""
        while IFS= read -r tag; do
          [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
          if [[ -z "$best" ]] || version_gt "$tag" "$best"; then
            best="$tag"
          fi
        done < <(printf '%s\n' "$body" | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' | sort -u)
        if [[ -n "$best" ]]; then
          latest="$best"
          mkdir -p "$(dirname "$cache_file")" 2>/dev/null || true
          printf '%s\n%s\n' "$now" "$latest" > "$cache_file" 2>/dev/null || true
        fi
      fi
    fi
  fi

  [[ "$latest" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 0
  version_gt "$latest" "$current" || return 0

  printf 'New version of %s available: %s -> %s\n' "$SCRIPT_NAME" "$current" "$latest" >&2
  if command -v brew >/dev/null 2>&1; then
    printf 'Update now via Homebrew (brew update && brew upgrade %s)? [y/N]: ' "$SCRIPT_NAME" >&2
    local reply=""
    read -r reply || true
    if [[ "$reply" == "y" || "$reply" == "Y" ]]; then
      if brew update && brew upgrade "$SCRIPT_NAME"; then
        local installed_version=""
        if command -v "$SCRIPT_NAME" >/dev/null 2>&1; then
          installed_version=$(XSHIP_NO_UPDATE_CHECK=1 "$SCRIPT_NAME" --version 2>/dev/null | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)
        fi
        if [[ -n "$installed_version" ]] && version_gt "$latest" "$installed_version"; then
          printf 'Homebrew tap still serves %s (latest tag is %s); continuing with %s.\n' "$installed_version" "$latest" "$installed_version" >&2
        else
          printf 'Updated %s to %s.\n' "$SCRIPT_NAME" "$latest" >&2
        fi
        if [[ "${XSHIP_UPDATE_NO_REEXEC:-0}" != "1" ]] && [[ "$installed_version" != "$current" ]] && command -v "$SCRIPT_NAME" >/dev/null 2>&1; then
          XSHIP_NO_UPDATE_CHECK=1 exec "$SCRIPT_NAME" "$@"
        fi
      else
        printf 'Homebrew update failed; continuing with %s.\n' "$current" >&2
      fi
    fi
  else
    printf 'Run `brew update && brew upgrade %s` to update (set XSHIP_NO_UPDATE_CHECK=1 to disable).\n' "$SCRIPT_NAME" >&2
  fi
}

check_for_updates "$@"

if [[ "${1:-}" == "--version" || "${1:-}" == "-v" ]]; then
  echo "${SCRIPT_NAME} ${REPO_REF:-dev}"
  exit 0
fi

# Documentation is available without a project, Ruby, Xcode or repository download.
if [[ "${1:-}" == "docs" ]]; then
  shift
  DOCS_URL="https://github.com/IOSTimor/xship/blob/main/docs/user_guide.md"
  if [[ $# -gt 1 ]]; then
    echo "Usage: ${SCRIPT_NAME} docs [--url|--help]" >&2
    exit 1
  fi
  case "${1:-}" in
    --url)
      printf '%s\n' "$DOCS_URL"
      exit 0
      ;;
    -h|--help)
      echo "Usage: ${SCRIPT_NAME} docs [--url]"
      echo "Open the user guide in your default browser; --url prints the link only."
      exit 0
      ;;
    '') ;;
    *)
      echo "Unknown docs option: $1" >&2
      echo "Usage: ${SCRIPT_NAME} docs [--url|--help]" >&2
      exit 1
      ;;
  esac
  printf '%s\n' "$DOCS_URL"
  if command -v open >/dev/null 2>&1; then
    DOCS_OPENER=open
  elif command -v xdg-open >/dev/null 2>&1; then
    DOCS_OPENER=xdg-open
  else
    echo "No browser opener found. Open the URL above or use '${SCRIPT_NAME} docs --url'." >&2
    exit 1
  fi
  if ! "$DOCS_OPENER" "$DOCS_URL"; then
    echo "Could not open the browser. Open the URL above manually." >&2
    exit 1
  fi
  exit 0
fi

MODE=install
RELEASE_COMMAND=""
case "${1:-}" in
  init) MODE=install; shift ;;
  build) MODE=build; shift ;;
  android) MODE=android; shift ;;
  flutter) MODE=flutter; shift ;;
  inspect) MODE=inspect; shift ;;
  compliance) MODE=compliance; shift ;;
  pgyer) MODE=pgyer; shift ;;
  doctor) MODE=doctor; shift ;;
  history) MODE=history; shift ;;
  ship) MODE=ship; shift ;;
  bump) MODE=bump; shift ;;
  init-ci) MODE=init-ci; shift ;;
  skill) MODE=skill; shift ;;
  testflight|metadata|submit) MODE=release; RELEASE_COMMAND=$1; shift ;;
esac

# Prefer helpers already bundled beside the launcher; never install a template for release subcommands.
INSTALL_SOURCE=${BASH_SOURCE[0]:-}
if [[ "$MODE" != "install" && -n "$INSTALL_SOURCE" && -f "$INSTALL_SOURCE" ]]; then
  SOURCE_DIR="$(cd "$(dirname "$INSTALL_SOURCE")" && pwd)"
  if [[ "$MODE" == "build" && -f "$SOURCE_DIR/build_local.rb" ]]; then
    exec ruby "$SOURCE_DIR/build_local.rb" "$@"
  elif [[ "$MODE" == "android" && -f "$SOURCE_DIR/build_android.rb" ]]; then
    exec ruby "$SOURCE_DIR/build_android.rb" "$@"
  elif [[ "$MODE" == "flutter" && -f "$SOURCE_DIR/build_flutter.rb" ]]; then
    exec ruby "$SOURCE_DIR/build_flutter.rb" "$@"
  elif [[ "$MODE" == "inspect" && -f "$SOURCE_DIR/inspect_ipa.rb" ]]; then
    exec ruby "$SOURCE_DIR/inspect_ipa.rb" "$@"
  elif [[ "$MODE" == "compliance" && -f "$SOURCE_DIR/compliance.rb" ]]; then
    exec ruby "$SOURCE_DIR/compliance.rb" "$@"
  elif [[ "$MODE" == "pgyer" && -f "$SOURCE_DIR/upload_pgyer.rb" ]]; then
    exec ruby "$SOURCE_DIR/upload_pgyer.rb" "$@"
  elif [[ "$MODE" == "doctor" && -f "$SOURCE_DIR/doctor.rb" ]]; then
    exec ruby "$SOURCE_DIR/doctor.rb" "$@"
  elif [[ "$MODE" == "history" && -f "$SOURCE_DIR/history.rb" ]]; then
    exec ruby "$SOURCE_DIR/history.rb" "$@"
  elif [[ "$MODE" == "ship" && -f "$SOURCE_DIR/ship.rb" ]]; then
    exec ruby "$SOURCE_DIR/ship.rb" "$@"
  elif [[ "$MODE" == "bump" && -f "$SOURCE_DIR/bump.rb" ]]; then
    exec ruby "$SOURCE_DIR/bump.rb" "$@"
  elif [[ "$MODE" == "init-ci" && -f "$SOURCE_DIR/init_ci.rb" ]]; then
    exec ruby "$SOURCE_DIR/init_ci.rb" "$@"
  elif [[ "$MODE" == "skill" && -f "$SOURCE_DIR/skill.rb" ]]; then
    exec ruby "$SOURCE_DIR/skill.rb" "$@"
  elif [[ "$MODE" == "release" && -f "$SOURCE_DIR/release.rb" ]]; then
    exec ruby "$SOURCE_DIR/release.rb" "$RELEASE_COMMAND" "$@"
  fi
fi

TARGET_DIR=${1:-}
if [[ "$MODE" != "install" && -z "$TARGET_DIR" ]]; then
  TARGET_DIR=.
fi
if [[ "$TARGET_DIR" == "--help" || "$TARGET_DIR" == "-h" ]]; then
  cat <<EOF
Usage: ${SCRIPT_NAME} <COMMAND> [ARGS] [options]

Commands:
  ${SCRIPT_NAME} build [PROJECT_DIR] [options]        原生 iOS 打包导出 IPA（自动识别 Xcode / Scheme）
  ${SCRIPT_NAME} android [PROJECT_DIR] [options]      原生 Android Gradle 打包导出 APK / AAB
  ${SCRIPT_NAME} flutter [PROJECT_DIR] [options]      Flutter 打包（--platform ios|android|all，导出 IPA/APK/AAB）
  ${SCRIPT_NAME} inspect <IPA_OR_APK> [options]       验包：版本/签名/域名/上架雷区，或 --diff 对比双包体积
  ${SCRIPT_NAME} compliance [DIR_OR_PKG] [options]    iOS & Android 上架合规预检（App Store / Google Play 拒审风控）
  ${SCRIPT_NAME} pgyer <IPA_OR_APK_PATH> [options]    上传已有 IPA/APK 到蒲公英（API v2，支持进度条与推送通知）
  ${SCRIPT_NAME} doctor [PROJECT_DIR] [options]       环境一键体检（Xcode/证书/Profile过期预警/Flutter/Android/配置）
  ${SCRIPT_NAME} history [PROJECT_DIR] [options]      查看本地构建与蒲公英发布台账（~/.cache/xship/history.jsonl）
  ${SCRIPT_NAME} ship <PRESET> [PROJECT_DIR]          按 .xship.yml 预设一键交付（支持 --init / --list / 域名门禁）
  ${SCRIPT_NAME} bump [build|patch|minor|major]       跨端版本号递增（Flutter / Android / iOS，支持 --dry-run）
  ${SCRIPT_NAME} init-ci <github|gitlab|azure>        一键生成标准 CI/CD 流水线 YAML 模板
  ${SCRIPT_NAME} skill <install|status|uninstall>     一键安装/同步/查看内置 AI Agent Skill（Gemini/Codex/Agents）
  ${SCRIPT_NAME} init <PROJECT_DIR> [options]         初始化 Fastlane 发布配置模板
  ${SCRIPT_NAME} testflight [PROJECT_DIR] [options]   打包并上传到 TestFlight
  ${SCRIPT_NAME} metadata [PROJECT_DIR] [options]     上传 App Store 应用描述与截图素材
  ${SCRIPT_NAME} submit [PROJECT_DIR] [options]       选择已有构建提交 App Store 审核
  ${SCRIPT_NAME} docs [--url]                         在浏览器打开操作手册（--url 仅输出链接）
  ${SCRIPT_NAME} --version | -v                       查看当前 xship 版本号

Common Examples:
  # 1. 原生 iOS / Android 打包（iOS 多 Xcode 自动询问；也可用 --xcode 26 指定）
  ${SCRIPT_NAME} build /path/to/ios-app --export-method ad-hoc --output-dir ./build
  ${SCRIPT_NAME} android /path/to/android-app --variant Release --pgyer --pgyer-desc "Android 测试包"

  # 2. 原生 iOS / Flutter 单端或双端打包并上传蒲公英（--pgyer-desc auto 自动从只读 git log 生成）
  ${SCRIPT_NAME} build /path/to/app --export-method ad-hoc --pgyer --pgyer-desc auto
  ${SCRIPT_NAME} flutter /path/to/app --platform all --export-method ad-hoc --pgyer --pgyer-desc auto

  # 3. 单独上传已有 IPA / APK 到蒲公英（支持 --desc auto / 密码安装 / 飞书或 Bark 通知）
  ${SCRIPT_NAME} pgyer ./build/MyApp.ipa --desc auto --bark "https://api.day.app/你的Key"
  ${SCRIPT_NAME} pgyer ./build/app-release.apk --desc "Android 更新说明" --notify "https://open.feishu.cn/open-apis/bot/v2/hook/xxx"

  # 4. 验包与体积对比（支持 .ipa / .apk、上架雷区检测、--diff last 自动对比上次构建）
  ${SCRIPT_NAME} inspect ./build/MyApp.ipa --forbid-host dev.example.com
  ${SCRIPT_NAME} inspect ./build/app-release.apk
  ${SCRIPT_NAME} inspect --diff last ./build/MyApp.ipa

  # 5. 环境一键体检 & 本地发布台账 & 预设一键交付
  ${SCRIPT_NAME} doctor
  ${SCRIPT_NAME} history --limit 10
  ${SCRIPT_NAME} ship --init && ${SCRIPT_NAME} ship uat --bump build
  ${SCRIPT_NAME} bump patch --dry-run
  ${SCRIPT_NAME} init-ci github --preset uat

  # 6. App Store 发布流程（需先 init 并配置 fastlane/.env）
  ${SCRIPT_NAME} init /path/to/app
  ${SCRIPT_NAME} testflight /path/to/app --version 1.0.0 --build-number 1
  ${SCRIPT_NAME} metadata /path/to/app --screenshots
  ${SCRIPT_NAME} submit /path/to/app --version 1.0.0 --build-number 1

Environment Variables:
  PGYER_API_KEY           蒲公英 API v2 Key（多个用逗号分隔，如 "公司:key1,个人:key2"，也可写在 fastlane/.env）
  PGYER_DESC              默认蒲公英更新说明（命令行 --desc / --pgyer-desc 优先）
  PGYER_INSTALL_TYPE      默认安装方式：1/public（公开）、2/password（密码）、3/invite（邀请）
  PGYER_PASSWORD          默认安装密码（install-type 为 2/password 时使用）
  PGYER_CHANNEL           默认蒲公英渠道短链
  XSHIP_NOTIFY_URL        上传后自动通知地址（飞书/企微/钉钉/Bark，多个逗号分隔，支持 "别名:URL"，多目标自动选择）
  XSHIP_FEISHU_WEBHOOK    飞书群自定义机器人 Webhook（支持 "测试群:URL"，可选配合 XSHIP_FEISHU_SECRET 签名）
  XSHIP_WECOM_WEBHOOK     企业微信群机器人 Webhook（支持逗号分隔与 "别名:URL"）
  XSHIP_DINGTALK_WEBHOOK  钉钉群机器人 Webhook（可选配合 XSHIP_DINGTALK_SECRET 加签校验）
  XSHIP_BARK_URL          Bark iOS 锁屏推送地址或 DeviceKey（支持 "我的手机:URL"，逗号分隔多台设备）
  XSHIP_NO_UPDATE_CHECK   设为 1 可关闭自动检查新版本提示

Tips:
  - 任意命令加 --dry-run 可仅预览执行计划与校验配置，不实际打包或上传
  - 任意命令加 --non-interactive 可用于 CI/脚本（不弹出交互询问）
  - 升级最新版：brew update && brew upgrade ${SCRIPT_NAME}
  - 查看子命令全部参数：${SCRIPT_NAME} <COMMAND> --help
EOF
  exit 0
fi

REPO_OWNER=${REPO_OWNER:-IOSTimor}
REPO_NAME=${REPO_NAME:-xship}
REPO_REF=${REPO_REF:-main}
ARCHIVE_URL=${ARCHIVE_URL:-"https://codeload.github.com/${REPO_OWNER}/${REPO_NAME}/tar.gz/${REPO_REF}"}
LOCAL_ARCHIVE_PATH=${LOCAL_ARCHIVE_PATH:-}
RAW_INSTALL_URL="https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/main/scripts/install.sh"

if [[ -z "$TARGET_DIR" ]]; then
  if [[ "$SCRIPT_NAME" == "install.sh" || "$SCRIPT_NAME" == "bash" ]]; then
    echo "Usage: curl -fsSL ${RAW_INSTALL_URL} | bash -s -- /path/to/your/ios-project [options]"
  else
    echo "Usage: ${SCRIPT_NAME} /path/to/your/ios-project [options]"
  fi
  echo "Options: --force --project NAME.xcodeproj --workspace NAME.xcworkspace --scheme NAME --app-name NAME --skip-generate-env"
  exit 1
fi

if ! command -v tar >/dev/null 2>&1; then
  echo "tar is required but was not found"
  exit 1
fi

if [[ -n "$LOCAL_ARCHIVE_PATH" ]]; then
  if [[ ! -f "$LOCAL_ARCHIVE_PATH" ]]; then
    echo "LOCAL_ARCHIVE_PATH does not exist: $LOCAL_ARCHIVE_PATH"
    exit 1
  fi
else
  if ! command -v curl >/dev/null 2>&1; then
    echo "curl is required but was not found"
    exit 1
  fi
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/xship-install.XXXXXX")"
cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

ARCHIVE_PATH="$WORK_DIR/template.tar.gz"

if [[ -n "$LOCAL_ARCHIVE_PATH" ]]; then
  cp "$LOCAL_ARCHIVE_PATH" "$ARCHIVE_PATH"
else
  curl -fsSL "$ARCHIVE_URL" -o "$ARCHIVE_PATH"
fi

tar -xzf "$ARCHIVE_PATH" -C "$WORK_DIR"

EXTRACTED_DIR="$(find "$WORK_DIR" -mindepth 1 -maxdepth 1 -type d | head -n 1)"

if [[ -z "$EXTRACTED_DIR" || ! -d "$EXTRACTED_DIR/ios-newapp-template" ]]; then
  echo "Downloaded archive did not contain ios-newapp-template"
  exit 1
fi

if [[ "$MODE" == "build" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/build_local.rb" ]]; then
    echo "This version does not include the iOS local builder" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/build_local.rb" "$@"
elif [[ "$MODE" == "android" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/build_android.rb" ]]; then
    echo "This version does not include the Android Gradle builder" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/build_android.rb" "$@"
elif [[ "$MODE" == "flutter" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/build_flutter.rb" ]]; then
    echo "This version does not include the Flutter IPA builder" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/build_flutter.rb" "$@"
elif [[ "$MODE" == "inspect" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/inspect_ipa.rb" ]]; then
    echo "This version does not include the IPA inspector" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/inspect_ipa.rb" "$@"
elif [[ "$MODE" == "compliance" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/compliance.rb" ]]; then
    echo "This version does not include xship compliance" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/compliance.rb" "$@"
elif [[ "$MODE" == "pgyer" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/upload_pgyer.rb" ]]; then
    echo "This version does not include the Pgyer uploader" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/upload_pgyer.rb" "$@"
elif [[ "$MODE" == "doctor" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/doctor.rb" ]]; then
    echo "This version does not include xship doctor" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/doctor.rb" "$@"
elif [[ "$MODE" == "history" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/history.rb" ]]; then
    echo "This version does not include xship history" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/history.rb" "$@"
elif [[ "$MODE" == "ship" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/ship.rb" ]]; then
    echo "This version does not include xship ship" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/ship.rb" "$@"
elif [[ "$MODE" == "bump" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/bump.rb" ]]; then
    echo "This version does not include xship bump" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/bump.rb" "$@"
elif [[ "$MODE" == "init-ci" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/init_ci.rb" ]]; then
    echo "This version does not include xship init-ci" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/init_ci.rb" "$@"
elif [[ "$MODE" == "skill" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/skill.rb" ]]; then
    echo "This version does not include xship skill" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/skill.rb" "$@"
elif [[ "$MODE" == "release" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/release.rb" ]]; then
    echo "This template version does not include release subcommands" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/release.rb" "$RELEASE_COMMAND" "$@"
else
  bash "$EXTRACTED_DIR/ios-newapp-template/scripts/create_project.sh" "$@"
fi
