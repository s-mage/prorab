#!/usr/bin/env bash
set -euo pipefail

# Locally tests, builds Apple Silicon (arm64) macOS release artifacts, publishes them to GitHub Releases,
# and updates the Casks/prorab.rb file in the Homebrew tap repo.
#
# Usage:
#   ./scripts/publish-release.sh [vX.Y.Z] [--skip-tests] [--skip-tap] [--allow-dirty]
#
# When no tag is passed, derives v<version> from Sources/ProrabCore/ProrabInfo.swift
# and creates/pushes the git tag automatically.
#
# Environment:
#   HOMEBREW_TAP_REPO  Git URL for your tap repo (default: git@github.com:s-mage/homebrew-tap.git)
#   GITHUB_REPO        GitHub repo slug (default: s-mage/prorab)

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GITHUB_REPO="${GITHUB_REPO:-s-mage/prorab}"
HOMEBREW_TAP_REPO="${HOMEBREW_TAP_REPO:-git@github.com:s-mage/homebrew-tap.git}"

TAG=""
if [[ $# -gt 0 && "${1}" != -* ]]; then
    TAG="${1}"
    shift
fi

SKIP_TESTS=0
SKIP_TAP=0
ALLOW_DIRTY=0
for arg in "$@"; do
    case "${arg}" in
        --skip-tests) SKIP_TESTS=1 ;;
        --skip-tap) SKIP_TAP=1 ;;
        --allow-dirty) ALLOW_DIRTY=1 ;;
        -h|--help)
            echo "Usage: $0 [vX.Y.Z] [--skip-tests] [--skip-tap] [--allow-dirty]"
            exit 0
            ;;
        *)
            echo "Unknown option: ${arg}" >&2
            exit 2
            ;;
    esac
done

cd "${ROOT_DIR}"

INFO_FILE="${ROOT_DIR}/Sources/ProrabCore/ProrabInfo.swift"
INFO_VERSION="$(sed -nE 's/^[[:space:]]*public[[:space:]]+static[[:space:]]+let[[:space:]]+version[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "${INFO_FILE}" | head -n 1)"
if [[ -z "${INFO_VERSION}" ]]; then
    echo "Error: could not read ProrabInfo.version from ${INFO_FILE}." >&2
    exit 1
fi

if [[ -z "${TAG}" ]]; then
    TAG="v${INFO_VERSION}"
    echo "==> Using version from ProrabInfo.swift: ${TAG}"
fi

if [[ "${TAG}" != v* ]]; then
    echo "Error: release tag must start with 'v' (e.g. v${INFO_VERSION}), got '${TAG}'." >&2
    exit 2
fi
VERSION="${TAG#v}"

if [[ "${VERSION}" != "${INFO_VERSION}" ]]; then
    echo "Error: release tag '${TAG}' does not match ProrabInfo.version ('${INFO_VERSION}') in ${INFO_FILE}." >&2
    echo "Update ProrabInfo.version first, commit, and re-run." >&2
    exit 2
fi

if ! command -v gh >/dev/null 2>&1; then
    echo "Error: GitHub CLI ('gh') is required. Install with: brew install gh" >&2
    exit 1
fi

if [[ "${ALLOW_DIRTY}" != "1" ]] && [[ -n "$(git status --porcelain)" ]]; then
    echo "Error: git working tree has uncommitted changes. Commit first or pass --allow-dirty." >&2
    exit 1
fi

echo "==> Checking GitHub CLI authentication..."
gh auth status >/dev/null

if [[ "${SKIP_TESTS}" != "1" ]]; then
    echo "==> Running swift test..."
    swift test
fi

echo "==> Building Apple Silicon (arm64) release artifacts for ${TAG}..."
"${ROOT_DIR}/scripts/release.sh" "${TAG}"

BASE_NAME="Prorab-${TAG}-macos-arm64"
DMG_PATH="${ROOT_DIR}/dist/${BASE_NAME}.dmg"
ZIP_PATH="${ROOT_DIR}/dist/${BASE_NAME}.zip"
SUMS_PATH="${ROOT_DIR}/dist/SHA256SUMS"
ZIP_SHA256="$(awk -v file="${BASE_NAME}.zip" '$2 == file { print $1 }' "${SUMS_PATH}")"

if [[ -z "${ZIP_SHA256}" ]]; then
    echo "Error: could not read SHA-256 for ${BASE_NAME}.zip from ${SUMS_PATH}." >&2
    exit 1
fi

echo "==> Ensuring git tag ${TAG} is created and pushed..."
if ! git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null; then
    git tag -a "${TAG}" -m "Prorab ${TAG}"
fi
git push origin HEAD
git push origin "${TAG}"

echo "==> Publishing GitHub Release ${TAG} on ${GITHUB_REPO}..."
if gh release view "${TAG}" --repo "${GITHUB_REPO}" >/dev/null 2>&1; then
    gh release upload "${TAG}" \
        "${DMG_PATH}" \
        "${ZIP_PATH}" \
        "${SUMS_PATH}" \
        --repo "${GITHUB_REPO}" \
        --clobber
else
    gh release create "${TAG}" \
        "${DMG_PATH}" \
        "${ZIP_PATH}" \
        "${SUMS_PATH}" \
        --repo "${GITHUB_REPO}" \
        --title "Prorab ${TAG}" \
        --generate-notes
fi

if [[ "${SKIP_TAP}" != "1" ]]; then
    echo "==> Updating Homebrew tap (${HOMEBREW_TAP_REPO})..."
    TAP_DIR="$(mktemp -d /tmp/prorab-homebrew-tap.XXXXXX)"
    trap 'rm -rf "${TAP_DIR}"' EXIT

    if ! git clone "${HOMEBREW_TAP_REPO}" "${TAP_DIR}"; then
        echo "" >&2
        echo "Could not clone ${HOMEBREW_TAP_REPO}." >&2
        echo "If you have not created the tap repo yet, run:" >&2
        echo "  gh repo create s-mage/homebrew-tap --public --description 'Homebrew tap for s-mage projects'" >&2
        echo "Then re-run: $0 ${TAG} --skip-tests" >&2
        exit 1
    fi

    mkdir -p "${TAP_DIR}/Casks"
    cat > "${TAP_DIR}/Casks/prorab.rb" <<RUBY
cask "prorab" do
  version "${VERSION}"
  sha256 "${ZIP_SHA256}"

  url "https://github.com/${GITHUB_REPO}/releases/download/v#{version}/Prorab-v#{version}-macos-arm64.zip"
  name "Prorab"
  desc "Native macOS Foreman Procfile GUI powered by libghostty-vt"
  homepage "https://github.com/${GITHUB_REPO}"

  depends_on macos: ">= :sonoma"
  depends_on arch: :arm64

  app "Prorab.app"
  binary "#{appdir}/Prorab.app/Contents/MacOS/prorab"

  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-dr", "com.apple.quarantine", "#{appdir}/Prorab.app"],
                   must_succeed: false
  end

  caveats <<~EOS
    To install the optional coding-agent skill:
      prorab skill --install
  EOS

  zap trash: [
    "~/Library/Application Support/Prorab",
    "~/Library/Logs/Prorab",
  ]
end
RUBY

    (
        cd "${TAP_DIR}"
        git add Casks/prorab.rb
        if git diff --cached --quiet; then
            echo "Homebrew cask already up to date at v${VERSION}."
        else
            git commit -m "prorab ${VERSION}"
            git push origin HEAD
            echo "Pushed Casks/prorab.rb (${VERSION}, sha256=${ZIP_SHA256})."
        fi
    )
fi

echo ""
echo "Done! Released Prorab ${TAG}:"
echo "  GitHub:   https://github.com/${GITHUB_REPO}/releases/tag/${TAG}"
if [[ "${SKIP_TAP}" != "1" ]]; then
    echo "  Homebrew: brew install --cask s-mage/tap/prorab"
fi
