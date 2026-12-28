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
#   ./scripts/install.sh [--no-skill]
#   BIN_DIR=/usr/local/bin ./scripts/install.sh

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DEST="${APP_DEST:-/Applications/Prorab.app}"
BIN_DIR="${BIN_DIR:-${HOME}/.local/bin}"
BUILD_ARGS=(release)
INSTALL_SKILL="1"

for arg in "$@"; do
    case "${arg}" in
        --no-skill)
            INSTALL_SKILL="0"
            ;;
        *)
            echo "Unknown option: ${arg}" >&2
            echo "Usage: ./scripts/install.sh [--no-skill]" >&2
            exit 2
            ;;
    esac
done

cd "${ROOT_DIR}"
"${ROOT_DIR}/scripts/fetch-libghostty.sh"
PRORAB_QUIET=1 "${ROOT_DIR}/scripts/build-app.sh" "${BUILD_ARGS[@]}"

rm -rf "${APP_DEST}"
ditto "${ROOT_DIR}/build/Prorab.app" "${APP_DEST}"
touch "${APP_DEST}"

CLI_BIN="${APP_DEST}/Contents/MacOS/prorab"
mkdir -p "${BIN_DIR}"
ln -sf "${CLI_BIN}" "${BIN_DIR}/prorab"

echo "${APP_DEST}"
echo "${BIN_DIR}/prorab"

if [[ "${INSTALL_SKILL}" == "1" ]]; then
    "${CLI_BIN}" skill --install >/dev/null
    echo "${HOME}/.agents/skills/prorab/SKILL.md"
fi

case ":${PATH}:" in
    *":${BIN_DIR}:"*) ;;
    *)
        echo ""
        echo "Add ${BIN_DIR} to PATH in ~/.zshrc:"
        echo "  export PATH=\"${BIN_DIR}:\$PATH\""
        ;;
esac
