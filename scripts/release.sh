#!/usr/bin/env bash
set -euo pipefail

# Packages a universal (arm64 + x86_64), ad-hoc signed macOS release of Prorab:
#   - dist/Prorab-<tag>-macos-universal.dmg  (drag-and-drop with /Applications link)
#   - dist/Prorab-<tag>-macos-universal.zip
#   - dist/SHA256SUMS
#
# Usage:
#   ./scripts/release.sh [vX.Y.Z]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LATEST_TAG="$(git -C "${ROOT_DIR}" tag --list 'v*' --sort=-v:refname | head -n 1 || true)"
TAG="${1:-${LATEST_TAG:-v0.2.0}}"
VERSION="${TAG#v}"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${ROOT_DIR}/build/Prorab.app"
BASE_NAME="Prorab-${TAG}-macos-universal"
ZIP_PATH="${DIST_DIR}/${BASE_NAME}.zip"
DMG_PATH="${DIST_DIR}/${BASE_NAME}.dmg"

cd "${ROOT_DIR}"
"${ROOT_DIR}/scripts/fetch-libghostty.sh"
VERSION="${VERSION}" "${ROOT_DIR}/scripts/build-app.sh" release --universal

echo "Verifying universal binaries and code signature..."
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
hdiutil create \
    -volname "Prorab ${TAG}" \
    -srcfolder "${DMG_STAGE}" \
    -ov \
    -format UDZO \
    "${DMG_PATH}" >/dev/null

(
    cd "${DIST_DIR}"
    shasum -a 256 "${BASE_NAME}.dmg" "${BASE_NAME}.zip" > SHA256SUMS
)

echo ""
echo "Release artifacts ready in ${DIST_DIR}:"
ls -lh "${DIST_DIR}"
cat "${DIST_DIR}/SHA256SUMS"
