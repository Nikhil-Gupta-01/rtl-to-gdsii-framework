
#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# FRAMEWORK LOCATION
# ============================================================

SCRIPT_PATH="$(realpath "${BASH_SOURCE[0]}")"

FRAMEWORK_ROOT="$(cd "$(dirname "$SCRIPT_PATH")/.." && pwd)"

TEMPLATE_DIR="$FRAMEWORK_ROOT/templates"

# ============================================================
# USAGE
# ============================================================

usage() {
    echo "Usage:"
    echo "  $0 <design_name> [rtl_top] [tb_top]"
    echo ""
    echo "Example:"
    echo "  $0 sync_fifo"
    echo "  $0 uart uart_top tb_uart"
}

if [[ $# -lt 1 || $# -gt 3 ]]; then
    usage
    exit 1
fi

# ============================================================
# PROJECT CONFIGURATION
# ============================================================

DESIGN="$1"
RTL_TOP="${2:-$DESIGN}"
TB_TOP="${3:-tb_$RTL_TOP}"

CLOCK_PORT="${CLOCK_PORT:-clk}"
CLOCK_PERIOD="${CLOCK_PERIOD:-10.000}"

PROJECT_DIR="$PWD/$DESIGN"

# ============================================================
# VALIDATE INPUTS
# ============================================================

for name in "$DESIGN" "$RTL_TOP" "$TB_TOP" "$CLOCK_PORT"; do
    if [[ ! "$name" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]]; then
        echo "ERROR: Invalid identifier: $name"
        exit 1
    fi
done

if [[ ! "$CLOCK_PERIOD" =~ ^[0-9]+([.][0-9]+)?$ ]] ||
   [[ ! "$CLOCK_PERIOD" =~ [1-9] ]]; then
    echo "ERROR: Invalid clock period"
    exit 1
fi

if [[ -e "$PROJECT_DIR" || -L "$PROJECT_DIR" ]]; then
    echo "ERROR: Project already exists:"
    echo "$PROJECT_DIR"
    exit 1
fi

if [[ ! -d "$TEMPLATE_DIR" ]]; then
    echo "ERROR: Template directory not found"
    exit 1
fi

# ============================================================
# CREATE PROJECT
# ============================================================

mkdir -- "$PROJECT_DIR"

mkdir -p \
    "$PROJECT_DIR/rtl" \
    "$PROJECT_DIR/tb" \
    "$PROJECT_DIR/tests" \
    "$PROJECT_DIR/scripts" \
    "$PROJECT_DIR/constraint" \
    "$PROJECT_DIR/openlane" \
    "$PROJECT_DIR/docs"

# ============================================================
# COPY MASTER TEMPLATES
# ============================================================

cp "$TEMPLATE_DIR/Makefile" "$PROJECT_DIR/"
cp "$TEMPLATE_DIR/config.yaml" "$PROJECT_DIR/"

cp "$TEMPLATE_DIR/gitignore.template" \
   "$PROJECT_DIR/.gitignore"

cp -a "$TEMPLATE_DIR/scripts/." \
      "$PROJECT_DIR/scripts/"

cp -a "$TEMPLATE_DIR/constraint/." \
      "$PROJECT_DIR/constraint/"

cp -a "$TEMPLATE_DIR/openlane/." \
      "$PROJECT_DIR/openlane/"

cp -a "$TEMPLATE_DIR/docs/." \
      "$PROJECT_DIR/docs/"

# ============================================================
# REPLACE PLACEHOLDERS
# ============================================================

while IFS= read -r -d '' file; do

    sed -i \
        -e "s/__DESIGN__/$DESIGN/g" \
        -e "s/__RTL_TOP__/$RTL_TOP/g" \
        -e "s/__TB_TOP__/$TB_TOP/g" \
        -e "s/__CLOCK_PORT__/$CLOCK_PORT/g" \
        -e "s/__CLOCK_PERIOD__/$CLOCK_PERIOD/g" \
        "$file"

done < <(
    find "$PROJECT_DIR" -type f -print0
)

# ============================================================
# CREATE SOURCE PLACEHOLDERS
# ============================================================

printf '// TODO: Implement %s RTL\n' "$RTL_TOP" \
    > "$PROJECT_DIR/rtl/$RTL_TOP.sv"

printf '// TODO: Implement %s testbench\n' "$TB_TOP" \
    > "$PROJECT_DIR/tb/$TB_TOP.sv"

printf '// TODO: Implement randomized regression testbench\n' \
    > "$PROJECT_DIR/tb/${TB_TOP}_regression.sv"

touch "$PROJECT_DIR/tests/.gitkeep"

# ============================================================
# PROJECT README
# ============================================================

cat > "$PROJECT_DIR/README.md" <<EOF
# $DESIGN

SystemVerilog RTL design project.

## Design Information

- RTL top: \`$RTL_TOP\`
- Testbench top: \`$TB_TOP\`
- Target clock period: $CLOCK_PERIOD ns

## Engineering Flow

The project uses the centralized RTL-to-GDSII framework.

## Implementation Status

RTL implementation and verification pending.
EOF

# ============================================================
# SUMMARY
# ============================================================

echo ""
echo "========================================"
echo "PROJECT CREATED SUCCESSFULLY"
echo "========================================"
echo "Design        : $DESIGN"
echo "RTL top       : $RTL_TOP"
echo "TB top        : $TB_TOP"
echo "Clock port    : $CLOCK_PORT"
echo "Clock period  : $CLOCK_PERIOD ns"
echo "Project       : $PROJECT_DIR"
echo "Framework     : $FRAMEWORK_ROOT"
echo "========================================"
echo ""
echo "Next steps:"
echo "  cd $PROJECT_DIR"
echo "  make validate"
echo "  make help"
echo ""

