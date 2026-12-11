#!/bin/bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
SCRIPT_NAME=${SCRIPT_NAME_OVERRIDE:-$SCRIPT_NAME}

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
  flutter) MODE=flutter; shift ;;
  inspect) MODE=inspect; shift ;;
  pgyer) MODE=pgyer; shift ;;
  testflight|metadata|submit) MODE=release; RELEASE_COMMAND=$1; shift ;;
esac

# Prefer helpers already bundled beside the launcher; never install a template for release subcommands.
INSTALL_SOURCE=${BASH_SOURCE[0]:-}
if [[ "$MODE" != "install" && -n "$INSTALL_SOURCE" && -f "$INSTALL_SOURCE" ]]; then
  SOURCE_DIR="$(cd "$(dirname "$INSTALL_SOURCE")" && pwd)"
  if [[ "$MODE" == "build" && -f "$SOURCE_DIR/build_local.rb" ]]; then
    exec ruby "$SOURCE_DIR/build_local.rb" "$@"
  elif [[ "$MODE" == "flutter" && -f "$SOURCE_DIR/build_flutter.rb" ]]; then
    exec ruby "$SOURCE_DIR/build_flutter.rb" "$@"
  elif [[ "$MODE" == "inspect" && -f "$SOURCE_DIR/inspect_ipa.rb" ]]; then
    exec ruby "$SOURCE_DIR/inspect_ipa.rb" "$@"
  elif [[ "$MODE" == "pgyer" && -f "$SOURCE_DIR/upload_pgyer.rb" ]]; then
    exec ruby "$SOURCE_DIR/upload_pgyer.rb" "$@"
  elif [[ "$MODE" == "release" && -f "$SOURCE_DIR/release.rb" ]]; then
    exec ruby "$SOURCE_DIR/release.rb" "$RELEASE_COMMAND" "$@"
  fi
fi

TARGET_DIR=${1:-}
if [[ "$MODE" != "install" && -z "$TARGET_DIR" ]]; then
  TARGET_DIR=.
fi
if [[ "$TARGET_DIR" == "--help" || "$TARGET_DIR" == "-h" ]]; then
  echo "Usage: ${SCRIPT_NAME} init /path/to/your/ios-project [options]"
  echo "Version: ${SCRIPT_NAME} --version|-v"
  echo "Docs: ${SCRIPT_NAME} docs [--url]"
  echo "Build: ${SCRIPT_NAME} build [PROJECT_DIRECTORY] [options]"
  echo "Flutter: ${SCRIPT_NAME} flutter [PROJECT_DIRECTORY] [options]"
  echo "Inspect: ${SCRIPT_NAME} inspect <IPA_PATH> [options]"
  echo "Pgyer: ${SCRIPT_NAME} pgyer <IPA_PATH> [options]"
  echo "Release: ${SCRIPT_NAME} testflight|metadata|submit [PROJECT_DIRECTORY] [options]"
  echo "Use ${SCRIPT_NAME} COMMAND --help for command-specific options."
  echo "Options: --force --project PATH --workspace PATH --scheme NAME --app-name NAME --skip-generate-env"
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
elif [[ "$MODE" == "pgyer" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/upload_pgyer.rb" ]]; then
    echo "This version does not include the Pgyer uploader" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/upload_pgyer.rb" "$@"
elif [[ "$MODE" == "release" ]]; then
  if [[ ! -f "$EXTRACTED_DIR/scripts/release.rb" ]]; then
    echo "This template version does not include release subcommands" >&2
    exit 1
  fi
  ruby "$EXTRACTED_DIR/scripts/release.rb" "$RELEASE_COMMAND" "$@"
else
  bash "$EXTRACTED_DIR/ios-newapp-template/scripts/create_project.sh" "$@"
fi
