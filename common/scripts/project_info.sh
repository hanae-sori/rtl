#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace Project Information
# ============================================================
# Shows project settings and the build path rules
# (common/rules/VIVADO_RULES.md). Called by common/make.
# Usage: project_info.sh <project_dir> <ip|project> <name>
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

PROJECT_DIR="$1"
TYPE="$2"
NAME="$3"
CONFIG="$PROJECT_DIR/vivado/config.tcl"

# Value of a simple "set KEY value" line in a Tcl settings file.
tcl_value() {
    local value
    value="$(sed -n "s/^set $2[[:space:]][[:space:]]*//p" "$1" | head -n 1)"
    value="${value%%[[:space:]]*}"
    value="${value#\"}"; value="${value%\"}"
    value="${value#\{}"; value="${value%\}}"
    printf '%s' "$value"
}

[[ -f "$CONFIG" ]] || { echo "[ERROR] Not found: $CONFIG"; exit 1; }

VERSION="<VERSION>"
if [[ -f "$RTL_ROOT/local/env.sh" ]]; then
    source "$SCRIPT_DIR/load_env.sh"
    rtl_load_env
    if [[ "$ENABLE_VIVADO" == 1 ]]; then
        VERSION="$VIVADO_VERSION"
    fi
fi

BOARD=""
if [[ "$TYPE" == project ]]; then
    BOARD="$(tcl_value "$CONFIG" BOARD)"
    BOARD_MODE="$(tcl_value "$CONFIG" BOARD_MODE)"
    BOARD_CONFIG="$(ls "$RTL_ROOT"/boards/*/"$BOARD"/config.tcl 2>/dev/null | head -n 1 || true)"
    if [[ -n "$BOARD_CONFIG" ]]; then
        PART="$(tcl_value "$BOARD_CONFIG" FPGA_PART)"
    else
        PART="<board '$BOARD' not found>"
    fi
    TARGET="$BOARD"
else
    PART="$(tcl_value "$CONFIG" FPGA_PART)"
    TARGET="$PART"
fi

HW_EXT=xsa
if [[ "$VERSION" == 2019.1 ]]; then
    HW_EXT=hdf
fi

# Paths hold the version token (2023.1 -> 2023_1).
BUILD_DIR="vivado/build/${VERSION//./_}/$TARGET"

echo "================================================"
echo " $NAME"
echo "================================================"
echo "Type          : $TYPE"
if [[ "$TYPE" == project ]]; then
    echo "Board         : $BOARD (mode: $BOARD_MODE)"
fi
echo "FPGA Part     : $PART"
echo "Vivado        : $VERSION"
echo "Build Dir     : $BUILD_DIR/"
echo "Project File  : $BUILD_DIR/$NAME.xpr"
if [[ "$TYPE" == project ]]; then
    echo "HW Export     : $BUILD_DIR/$NAME.$HW_EXT"
    echo "SDK Workspace : $BUILD_DIR/$NAME.sdk/"
fi
echo "================================================"
