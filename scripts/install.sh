#!/usr/bin/env bash
set -euo pipefail

# One-command local installer for Prorab:
#   1. Fetches libghostty-vt if needed
#   2. Builds release Prorab.app (and bundled `prorab` CLI)
#   3. Copies Prorab.app into /Applications/Prorab.app
#   4. Symlinks `prorab` CLI into ~/.local/bin (or BIN_DIR)
#   5. Installs the portable agent SKILL.md into ~/.agents/skills/prorab/SKILL.md
#
# Usage:
#   ./scripts/install.sh [--universal] [--no-skill]
#   BIN_DIR=/usr/local/bin ./scripts/install.sh

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DEST="${APP_DEST:-/Applications/Prorab.app}"
BIN_DIR="${BIN_DIR:-${HOME}/.local/bin}"
BUILD_ARGS=(release)
INSTALL_SKILL="1"

for arg in "$@"; do
    case "${arg}" in
        --universal)
            BUILD_ARGS+=(--universal)
            ;;
        --no-skill)
            INSTALL_SKILL="0"
            ;;
        *)
            echo "Unknown option: ${arg}" >&2
            echo "Usage: ./scripts/install.sh [--universal] [--no-skill]" >&2
            exit 2
            ;;
    esac
done

cd "${ROOT_DIR}"
"${ROOT_DIR}/scripts/fetch-libghostty.sh"
"${ROOT_DIR}/scripts/build-app.sh" "${BUILD_ARGS[@]}"

echo "Installing ${APP_DEST}..."
rm -rf "${APP_DEST}"
ditto "${ROOT_DIR}/build/Prorab.app" "${APP_DEST}"
touch "${APP_DEST}"

CLI_BIN="${APP_DEST}/Contents/MacOS/prorab"
mkdir -p "${BIN_DIR}"
ln -sf "${CLI_BIN}" "${BIN_DIR}/prorab"
echo "Installed CLI symlink: ${BIN_DIR}/prorab -> ${CLI_BIN}"

if [[ "${INSTALL_SKILL}" == "1" ]]; then
    "${CLI_BIN}" skill --install
fi

case ":${PATH}:" in
    *":${BIN_DIR}:"*) ;;
    *)
        echo ""
        echo "Note: ${BIN_DIR} is not on your PATH. Add it to ~/.zshrc:"
        echo "  export PATH=\"${BIN_DIR}:\$PATH\""
        ;;
esac

echo ""
echo "Done! Launch with: open /Applications/Prorab.app"
