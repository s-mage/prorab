#!/usr/bin/env bash
set -euo pipefail

# Builds Prorab via Swift Package Manager and wraps it in a local ad-hoc signed .app bundle.
# Usage:
#   ./scripts/build-app.sh [debug|release] [--universal] [extra swift build args...]
#
# Environment:
#   VERSION    Override CFBundleShortVersionString (default: 0.3.1)
#   UNIVERSAL  Set to 1 to build a universal (arm64 + x86_64) binary

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="debug"
if [[ $# -gt 0 && "${1}" != -* ]]; then
    CONFIG="${1}"
    shift
fi

UNIVERSAL_BUILD="${UNIVERSAL:-0}"
EXTRA_SWIFTPM_ARGS=()
for arg in "$@"; do
    if [[ "${arg}" == "--universal" ]]; then
        UNIVERSAL_BUILD="1"
    else
        EXTRA_SWIFTPM_ARGS+=("${arg}")
    fi
done

if [[ "${UNIVERSAL_BUILD}" == "1" ]]; then
    EXTRA_SWIFTPM_ARGS=(--arch arm64 --arch x86_64 ${EXTRA_SWIFTPM_ARGS[@]+"${EXTRA_SWIFTPM_ARGS[@]}"})
fi

APP_VERSION="${VERSION:-0.3.1}"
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
BIN_DIR="$(swift build -c "${CONFIG}" ${EXTRA_SWIFTPM_ARGS[@]+"${EXTRA_SWIFTPM_ARGS[@]}"} --show-bin-path)"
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

codesign --force --sign - --deep "${APP_DIR}"
touch "${APP_DIR}"
echo "Built app: ${APP_DIR} (v${APP_VERSION})"
echo "Bundled CLI: ${MACOS_DIR}/prorab"
