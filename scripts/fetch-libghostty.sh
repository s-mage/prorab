#!/usr/bin/env bash
set -euo pipefail

# Fetches and verifies the prebuilt static libghostty-vt XCFramework for macOS.
# Docs: https://lib.ghostty.org/vt/
# Releases: https://release.files.ghostty.org/libghostty-vt/

VERSION="1.1.0"
EXPECTED_SHA256="b5f38b438b152a9814ecb17b97b8303e61a56533613034f4486af4395def236a"
ARCHIVE="ghostty-vt-${VERSION}.xcframework.zip"
URL="https://release.files.ghostty.org/libghostty-vt/${VERSION}/${ARCHIVE}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR_DIR="${ROOT_DIR}/Vendor"
TARGET_DIR="${VENDOR_DIR}/ghostty-vt.xcframework"

mkdir -p "${VENDOR_DIR}"

if [[ -d "${TARGET_DIR}" ]]; then
    echo "libghostty-vt ${VERSION} already present at ${TARGET_DIR}"
    exit 0
fi

ARCHIVE_PATH="${VENDOR_DIR}/${ARCHIVE}"
echo "Downloading ${URL}..."
curl -fL --retry 3 -o "${ARCHIVE_PATH}" "${URL}"

ACTUAL_SHA256="$(shasum -a 256 "${ARCHIVE_PATH}" | awk '{print $1}')"
if [[ "${ACTUAL_SHA256}" != "${EXPECTED_SHA256}" ]]; then
    echo "SHA-256 mismatch for ${ARCHIVE}!" >&2
    echo "  Expected: ${EXPECTED_SHA256}" >&2
    echo "  Actual:   ${ACTUAL_SHA256}" >&2
    rm -f "${ARCHIVE_PATH}"
    exit 1
fi

echo "Verified SHA-256 (${ACTUAL_SHA256}). Extracting..."
unzip -q -o "${ARCHIVE_PATH}" -d "${VENDOR_DIR}"
rm -f "${ARCHIVE_PATH}"

echo "Ready: ${TARGET_DIR}"
