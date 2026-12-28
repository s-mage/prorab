#!/usr/bin/env bash
set -euo pipefail

# Packages an Apple Silicon (arm64), ad-hoc signed macOS release of Prorab:
#   - dist/Prorab-<tag>-macos-arm64.dmg  (drag-and-drop with /Applications link)
#   - dist/Prorab-<tag>-macos-arm64.zip
#   - dist/SHA256SUMS
#
# Usage:
#   ./scripts/release.sh [vX.Y.Z]
#
# When no tag is passed, derives v<version> from Sources/ProrabCore/ProrabInfo.swift.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INFO_FILE="${ROOT_DIR}/Sources/ProrabCore/ProrabInfo.swift"
INFO_VERSION="$(sed -nE 's/^[[:space:]]*public[[:space:]]+static[[:space:]]+let[[:space:]]+version[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "${INFO_FILE}" | head -n 1)"
if [[ -z "${INFO_VERSION}" ]]; then
    echo "Error: could not read ProrabInfo.version from ${INFO_FILE}." >&2
    exit 1
fi
TAG="${1:-v${INFO_VERSION}}"
if [[ "${TAG}" != v* ]]; then
    TAG="v${TAG}"
fi
VERSION="${TAG#v}"
if [[ "${VERSION}" != "${INFO_VERSION}" ]]; then
    echo "Warning: building ${TAG}, but ${INFO_FILE} has version ${INFO_VERSION}." >&2
fi
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${ROOT_DIR}/build/Prorab.app"
BASE_NAME="Prorab-${TAG}-macos-arm64"
ZIP_PATH="${DIST_DIR}/${BASE_NAME}.zip"
DMG_PATH="${DIST_DIR}/${BASE_NAME}.dmg"

cd "${ROOT_DIR}"
"${ROOT_DIR}/scripts/fetch-libghostty.sh"
VERSION="${VERSION}" "${ROOT_DIR}/scripts/build-app.sh" release

echo "Verifying arm64 binaries and code signature..."
lipo -archs "${APP_BUNDLE}/Contents/MacOS/ProrabApp"
lipo -archs "${APP_BUNDLE}/Contents/MacOS/prorab"
codesign --verify --deep --strict "${APP_BUNDLE}"

rm -rf "${DIST_DIR}"
mkdir -p "${DIST_DIR}"

echo "Creating ${ZIP_PATH}..."
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"

DMG_STAGE="$(mktemp -d /tmp/prorab-dmg.XXXXXX)"
trap 'rm -rf "${DMG_STAGE}"' EXIT
ditto "${APP_BUNDLE}" "${DMG_STAGE}/Prorab.app"
ln -s /Applications "${DMG_STAGE}/Applications"

echo "Creating ${DMG_PATH}..."
rm -f "${DMG_PATH}"
if diskutil image create from --help 2>&1 | grep -q -- '--volumeName'; then
    diskutil image create from \
        --volumeName "Prorab ${TAG}" \
        --format UDZO \
        "${DMG_STAGE}" \
        "${DMG_PATH}" >/dev/null
else
    hdiutil create \
        -volname "Prorab ${TAG}" \
        -srcfolder "${DMG_STAGE}" \
        -ov \
        -format UDZO \
        "${DMG_PATH}" >/dev/null
fi

(
    cd "${DIST_DIR}"
    shasum -a 256 "${BASE_NAME}.dmg" "${BASE_NAME}.zip" > SHA256SUMS
)

echo ""
echo "Release artifacts ready in ${DIST_DIR}:"
ls -lh "${DIST_DIR}"
cat "${DIST_DIR}/SHA256SUMS"
