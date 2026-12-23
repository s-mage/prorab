#!/usr/bin/env bash
set -euo pipefail

# Builds Prorab via Swift Package Manager and wraps it in a local ad-hoc signed .app bundle.
# This avoids maintaining an opaque Xcode .xcodeproj file while still giving us a real macOS app
# (required later for notifications, bundle identity, and XCFramework embedding).

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-debug}"
if [[ $# -gt 0 ]]; then
    shift
fi
EXTRA_SWIFTPM_ARGS=("$@")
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

cat > "${CONTENTS_DIR}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>ProrabApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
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
    <string>0.1.0</string>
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
echo "Built app: ${APP_DIR}"
echo "Bundled CLI: ${MACOS_DIR}/prorab"
