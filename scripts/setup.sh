
#!/usr/bin/env bash

set -euo pipefail

FRAMEWORK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

BIN_DIR="$HOME/.local/bin"

mkdir -p "$BIN_DIR"

LINK="$BIN_DIR/create_project"
TARGET="$FRAMEWORK_ROOT/scripts/create_project.sh"

if [[ -e "$LINK" || -L "$LINK" ]]; then
    if [[ ! -L "$LINK" ]] ||
       [[ "$(readlink -f "$LINK")" != "$TARGET" ]]; then
        echo "ERROR: Existing command found: $LINK"
        exit 1
    fi
else
    ln -s "$TARGET" "$LINK"
fi

chmod +x "$TARGET"

echo "========================================"
echo "FRAMEWORK SETUP COMPLETE"
echo "========================================"
echo "Framework: $FRAMEWORK_ROOT"
echo "Command  : $LINK"
echo "========================================"

if [[ ":$PATH:" != *":$BIN_DIR:"* ]]; then
    echo ""
    echo "Add the following line to ~/.bashrc:"
    echo 'export PATH="$HOME/.local/bin:$PATH"'
fi

