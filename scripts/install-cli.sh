#!/usr/bin/env bash
set -euo pipefail

# Symlinks the bundled `vilicus` CLI onto your PATH (default: ~/.local/bin/vilicus).
# Usage: ./scripts/install-cli.sh [target-bin-dir]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI_BIN="${ROOT_DIR}/build/Vilicus.app/Contents/MacOS/vilicus"
TARGET_DIR="${1:-${HOME}/.local/bin}"

if [[ ! -x "${CLI_BIN}" ]]; then
    echo "CLI binary not found at ${CLI_BIN}. Run ./scripts/build-app.sh first." >&2
    exit 1
fi

mkdir -p "${TARGET_DIR}"
ln -sf "${CLI_BIN}" "${TARGET_DIR}/vilicus"
echo "Installed symlink: ${TARGET_DIR}/vilicus -> ${CLI_BIN}"

case ":${PATH}:" in
    *":${TARGET_DIR}:"*) ;;
    *)
        echo "Note: ${TARGET_DIR} is not on your PATH. Add it to ~/.zshrc:"
        echo "  export PATH=\"${TARGET_DIR}:\$PATH\""
        ;;
esac
