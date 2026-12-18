#!/bin/bash

set -euo pipefail

FORMULA_PATH=${FORMULA_PATH:-Formula/xship.rb}
PLUGIN_MANIFEST_PATH_EXPLICIT=${PLUGIN_MANIFEST_PATH+set}
PLUGIN_MANIFEST_PATH=${PLUGIN_MANIFEST_PATH:-.codex-plugin/plugin.json}
INSTALL_SCRIPT_PATH=${INSTALL_SCRIPT_PATH:-scripts/install.sh}
COMMON_LIB_SCRIPT_PATH=${COMMON_LIB_SCRIPT_PATH:-scripts/lib/xship_common.rb}
BUILDER_SCRIPT_PATH=${BUILDER_SCRIPT_PATH:-scripts/build_local.rb}
ANDROID_BUILDER_SCRIPT_PATH=${ANDROID_BUILDER_SCRIPT_PATH:-scripts/build_android.rb}
FLUTTER_BUILDER_SCRIPT_PATH=${FLUTTER_BUILDER_SCRIPT_PATH:-scripts/build_flutter.rb}
INSPECTOR_SCRIPT_PATH=${INSPECTOR_SCRIPT_PATH:-scripts/inspect_ipa.rb}
COMPLIANCE_SCRIPT_PATH=${COMPLIANCE_SCRIPT_PATH:-scripts/compliance.rb}
PGYER_SCRIPT_PATH=${PGYER_SCRIPT_PATH:-scripts/upload_pgyer.rb}
NOTIFIER_SCRIPT_PATH=${NOTIFIER_SCRIPT_PATH:-scripts/notify.rb}
DOCTOR_SCRIPT_PATH=${DOCTOR_SCRIPT_PATH:-scripts/doctor.rb}
HISTORY_SCRIPT_PATH=${HISTORY_SCRIPT_PATH:-scripts/history.rb}
CHANGELOG_SCRIPT_PATH=${CHANGELOG_SCRIPT_PATH:-scripts/changelog.rb}
BUMP_SCRIPT_PATH=${BUMP_SCRIPT_PATH:-scripts/bump.rb}
SHIP_SCRIPT_PATH=${SHIP_SCRIPT_PATH:-scripts/ship.rb}
INIT_CI_SCRIPT_PATH=${INIT_CI_SCRIPT_PATH:-scripts/init_ci.rb}
RELEASE_SCRIPT_PATH=${RELEASE_SCRIPT_PATH:-scripts/release.rb}
SKILL_SCRIPT_PATH=${SKILL_SCRIPT_PATH:-scripts/skill.rb}
SKILL_MD_PATH=${SKILL_MD_PATH:-skills/xship/SKILL.md}
SKILL_OPENAI_YAML_PATH=${SKILL_OPENAI_YAML_PATH:-skills/xship/agents/openai.yaml}
SKILL_COMMANDS_MD_PATH=${SKILL_COMMANDS_MD_PATH:-skills/xship/references/commands.md}
REPO_OWNER=${REPO_OWNER:-IOSTimor}
REPO_NAME=${REPO_NAME:-xship}
VERSION=${1:-}

portable_sed_in_place() {
  local expression=$1
  local file_path=$2

  if sed --version >/dev/null 2>&1; then
    sed -i "$expression" "$file_path"
  else
    sed -i '' "$expression" "$file_path"
  fi
}

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Usage: bash scripts/update_homebrew_formula.sh <version>"
  exit 1
fi

for required_file in "$FORMULA_PATH" "$INSTALL_SCRIPT_PATH" "$COMMON_LIB_SCRIPT_PATH" "$BUILDER_SCRIPT_PATH" "$ANDROID_BUILDER_SCRIPT_PATH" "$FLUTTER_BUILDER_SCRIPT_PATH" "$INSPECTOR_SCRIPT_PATH" "$COMPLIANCE_SCRIPT_PATH" "$PGYER_SCRIPT_PATH" "$NOTIFIER_SCRIPT_PATH" "$DOCTOR_SCRIPT_PATH" "$HISTORY_SCRIPT_PATH" "$CHANGELOG_SCRIPT_PATH" "$BUMP_SCRIPT_PATH" "$SHIP_SCRIPT_PATH" "$INIT_CI_SCRIPT_PATH" "$RELEASE_SCRIPT_PATH" "$SKILL_SCRIPT_PATH" "$SKILL_MD_PATH" "$SKILL_OPENAI_YAML_PATH" "$SKILL_COMMANDS_MD_PATH"; do
  if [[ ! -f "$required_file" ]]; then
    echo "Required file not found: $required_file"
    exit 1
  fi
done

COMMON_SHA=$(shasum -a 256 "$COMMON_LIB_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*xship_common.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/lib/xship_common.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*xship-common/,/^  end$/s|^    sha256.*|    sha256 \"${COMMON_SHA}\"|" "$FORMULA_PATH"

BUILDER_SHA=$(shasum -a 256 "$BUILDER_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*build_local.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/build_local.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*local-ipa-builder/,/^  end$/s|^    sha256.*|    sha256 \"${BUILDER_SHA}\"|" "$FORMULA_PATH"

ANDROID_SHA=$(shasum -a 256 "$ANDROID_BUILDER_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*build_android.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/build_android.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*android-gradle-builder/,/^  end$/s|^    sha256.*|    sha256 \"${ANDROID_SHA}\"|" "$FORMULA_PATH"

FLUTTER_SHA=$(shasum -a 256 "$FLUTTER_BUILDER_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*build_flutter.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/build_flutter.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*flutter-ipa-builder/,/^  end$/s|^    sha256.*|    sha256 \"${FLUTTER_SHA}\"|" "$FORMULA_PATH"

INSPECTOR_SHA=$(shasum -a 256 "$INSPECTOR_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*inspect_ipa.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/inspect_ipa.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*ipa-inspector/,/^  end$/s|^    sha256.*|    sha256 \"${INSPECTOR_SHA}\"|" "$FORMULA_PATH"

COMPLIANCE_SHA=$(shasum -a 256 "$COMPLIANCE_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*compliance.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/compliance.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*xship-compliance/,/^  end$/s|^    sha256.*|    sha256 \"${COMPLIANCE_SHA}\"|" "$FORMULA_PATH"

PGYER_SHA=$(shasum -a 256 "$PGYER_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*upload_pgyer.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/upload_pgyer.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*pgyer-uploader/,/^  end$/s|^    sha256.*|    sha256 \"${PGYER_SHA}\"|" "$FORMULA_PATH"

NOTIFIER_SHA=$(shasum -a 256 "$NOTIFIER_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*notify.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/notify.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*xship-notifier/,/^  end$/s|^    sha256.*|    sha256 \"${NOTIFIER_SHA}\"|" "$FORMULA_PATH"

DOCTOR_SHA=$(shasum -a 256 "$DOCTOR_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*doctor.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/doctor.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*xship-doctor/,/^  end$/s|^    sha256.*|    sha256 \"${DOCTOR_SHA}\"|" "$FORMULA_PATH"

HISTORY_SHA=$(shasum -a 256 "$HISTORY_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*history.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/history.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*xship-history/,/^  end$/s|^    sha256.*|    sha256 \"${HISTORY_SHA}\"|" "$FORMULA_PATH"

CHANGELOG_SHA=$(shasum -a 256 "$CHANGELOG_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*changelog.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/changelog.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*xship-changelog/,/^  end$/s|^    sha256.*|    sha256 \"${CHANGELOG_SHA}\"|" "$FORMULA_PATH"

BUMP_SHA=$(shasum -a 256 "$BUMP_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*bump.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/bump.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*xship-bump/,/^  end$/s|^    sha256.*|    sha256 \"${BUMP_SHA}\"|" "$FORMULA_PATH"

SHIP_SHA=$(shasum -a 256 "$SHIP_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*ship.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/ship.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*xship-ship/,/^  end$/s|^    sha256.*|    sha256 \"${SHIP_SHA}\"|" "$FORMULA_PATH"

INIT_CI_SHA=$(shasum -a 256 "$INIT_CI_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*init_ci.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/init_ci.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*xship-init-ci/,/^  end$/s|^    sha256.*|    sha256 \"${INIT_CI_SHA}\"|" "$FORMULA_PATH"

RELEASE_SHA=$(shasum -a 256 "$RELEASE_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*release.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/release.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource .*release-commands/,/^  end$/s|^    sha256.*|    sha256 \"${RELEASE_SHA}\"|" "$FORMULA_PATH"

SKILL_SHA=$(shasum -a 256 "$SKILL_SCRIPT_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*skill.rb\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/skill.rb\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource \"xship-skill\"/,/^  end$/s|^    sha256.*|    sha256 \"${SKILL_SHA}\"|" "$FORMULA_PATH"

SKILL_MD_SHA=$(shasum -a 256 "$SKILL_MD_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*SKILL.md\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/skills/xship/SKILL.md\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource \"xship-skill-md\"/,/^  end$/s|^    sha256.*|    sha256 \"${SKILL_MD_SHA}\"|" "$FORMULA_PATH"

SKILL_OPENAI_SHA=$(shasum -a 256 "$SKILL_OPENAI_YAML_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*openai.yaml\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/skills/xship/agents/openai.yaml\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource \"xship-skill-openai-yaml\"/,/^  end$/s|^    sha256.*|    sha256 \"${SKILL_OPENAI_SHA}\"|" "$FORMULA_PATH"

SKILL_COMMANDS_SHA=$(shasum -a 256 "$SKILL_COMMANDS_MD_PATH" | awk '{print $1}')
portable_sed_in_place "s|^    url .*commands.md\"|    url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/skills/xship/references/commands.md\"|" "$FORMULA_PATH"
portable_sed_in_place "/^  resource \"xship-skill-commands-md\"/,/^  end$/s|^    sha256.*|    sha256 \"${SKILL_COMMANDS_SHA}\"|" "$FORMULA_PATH"

SHA=$(shasum -a 256 "$INSTALL_SCRIPT_PATH" | awk '{print $1}')

portable_sed_in_place "s|^  url \".*\"|  url \"https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/v${VERSION}/scripts/install.sh\"|" "$FORMULA_PATH"
portable_sed_in_place "s|^      export REPO_REF=.*|      export REPO_REF=\"v${VERSION}\"|" "$FORMULA_PATH"
portable_sed_in_place "s|^  version \".*\"|  version \"${VERSION}\"|" "$FORMULA_PATH"
portable_sed_in_place "s|^  sha256 \".*\"|  sha256 \"${SHA}\"|" "$FORMULA_PATH"

if [[ "$FORMULA_PATH" == "Formula/xship.rb" ]]; then
  mkdir -p templates/homebrew-tap/Formula
  cp "$FORMULA_PATH" templates/homebrew-tap/Formula/xship.rb
fi

if [[ ( "$FORMULA_PATH" == "Formula/xship.rb" || -n "$PLUGIN_MANIFEST_PATH_EXPLICIT" ) && -f "$PLUGIN_MANIFEST_PATH" ]]; then
  portable_sed_in_place "s|^  \"version\": \".*\"|  \"version\": \"${VERSION}\"|" "$PLUGIN_MANIFEST_PATH"
  echo "Updated $PLUGIN_MANIFEST_PATH"
fi

echo "Updated $FORMULA_PATH"
echo "Publish tag v${VERSION} with these exact installer bytes before distributing the formula."
echo "  version: $VERSION"
echo "  sha256:  $SHA"
