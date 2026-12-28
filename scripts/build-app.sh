#!/usr/bin/env bash
set -euo pipefail

# Builds Prorab (Apple Silicon / arm64) via Swift Package Manager and wraps it in a local ad-hoc signed .app bundle.
# Usage:
#   ./scripts/build-app.sh [debug|release] [extra swift build args...]
#
# Environment:
#   VERSION       Override CFBundleShortVersionString (default: ProrabInfo.version)
#   PRORAB_QUIET  Set to 1 to suppress the final artifact line when invoked by another script

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="debug"
if [[ $# -gt 0 && "${1}" != -* ]]; then
    CONFIG="${1}"
    shift
fi

EXTRA_SWIFTPM_ARGS=(--arch arm64 "$@")

INFO_FILE="${ROOT_DIR}/Sources/ProrabCore/ProrabInfo.swift"
DEFAULT_VERSION="$(sed -nE 's/^[[:space:]]*public[[:space:]]+static[[:space:]]+let[[:space:]]+version[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "${INFO_FILE}" | head -n 1)"
if [[ -z "${DEFAULT_VERSION}" ]]; then
    echo "Error: could not read ProrabInfo.version from ${INFO_FILE}." >&2
    exit 1
fi

APP_VERSION="${VERSION:-${DEFAULT_VERSION}}"
APP_VERSION="${APP_VERSION#v}"
APP_DIR="${ROOT_DIR}/build/Prorab.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${ROOT_DIR}"
if [[ ! -d "${ROOT_DIR}/Vendor/ghostty-vt.xcframework" ]]; then
    echo "Missing Vendor/ghostty-vt.xcframework. Run ./scripts/fetch-libghostty.sh first." >&2
    exit 1
fi

swift build -c "${CONFIG}" ${EXTRA_SWIFTPM_ARGS[@]+"${EXTRA_SWIFTPM_ARGS[@]}"}
BIN_DIR="$(swift build -c "${CONFIG}" ${EXTRA_SWIFTPM_ARGS[@]+"${EXTRA_SWIFTPM_ARGS[@]}"} --show-bin-path 2>/dev/null)"
APP_BIN="${BIN_DIR}/ProrabApp"
CLI_BIN="${BIN_DIR}/prorab"

rm -rf "${APP_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${APP_BIN}" "${MACOS_DIR}/ProrabApp"
cp "${CLI_BIN}" "${MACOS_DIR}/prorab"
if [[ -f "${ROOT_DIR}/skills/prorab/SKILL.md" ]]; then
    cp "${ROOT_DIR}/skills/prorab/SKILL.md" "${RESOURCES_DIR}/SKILL.md"
fi
if [[ -f "${ROOT_DIR}/assets/AppIcon.icns" ]]; then
    cp "${ROOT_DIR}/assets/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

# Compile adaptive macOS 26+ Icon Composer bundle into Assets.car when Xcode actool is ready,
# falling back to a prebuilt assets/Assets.car when present.
if [[ -d "${ROOT_DIR}/assets/AppIcon.icon" ]] && command -v xcrun >/dev/null 2>&1 && xcrun --find actool >/dev/null 2>&1 && xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
    ACTOOL_OUT="$(mktemp -d /tmp/prorab-actool.XXXXXX)"
    if xcrun actool \
        --compile "${ACTOOL_OUT}" \
        --platform macosx \
        --target-device mac \
        --minimum-deployment-target 14.0 \
        --app-icon AppIcon \
        --output-partial-info-plist "${ACTOOL_OUT}/partial.plist" \
        "${ROOT_DIR}/assets/AppIcon.icon" >/dev/null 2>&1 && [[ -f "${ACTOOL_OUT}/Assets.car" ]]
    then
        cp "${ACTOOL_OUT}/Assets.car" "${RESOURCES_DIR}/Assets.car"
    fi
    rm -rf "${ACTOOL_OUT}"
fi
if [[ ! -f "${RESOURCES_DIR}/Assets.car" && -f "${ROOT_DIR}/assets/Assets.car" ]]; then
    cp "${ROOT_DIR}/assets/Assets.car" "${RESOURCES_DIR}/Assets.car"
fi

ICON_NAME_PLIST=""
if [[ -f "${RESOURCES_DIR}/Assets.car" ]]; then
    ICON_NAME_PLIST=$'\n    <key>CFBundleIconName</key>\n    <string>AppIcon</string>'
fi

cat > "${CONTENTS_DIR}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>ProrabApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>${ICON_NAME_PLIST}
    <key>CFBundleIdentifier</key>
    <string>local.prorab.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Prorab</string>
    <key>CFBundleDisplayName</key>
    <string>Prorab</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

if ! SIGN_OUT="$(codesign --force --sign - --deep "${APP_DIR}" 2>&1)"; then
    printf '%s\n' "${SIGN_OUT}" >&2
    exit 1
fi
touch "${APP_DIR}"

if [[ "${PRORAB_QUIET:-0}" != "1" ]]; then
    echo "build/Prorab.app (v${APP_VERSION})"
fi
