#!/usr/bin/env bash

set -eo pipefail

# ============================================================
# Workspace Configuration
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# ============================================================
# Load Environment
# ============================================================

source "$SCRIPT_DIR/load_env.sh"
rtl_load_env

# ============================================================
# Check Vivado Environment
# ============================================================

if [[ "${ENABLE_VIVADO}" != "1" ]]; then

    echo "[ERROR] Vivado is disabled on this machine."

    exit 1

fi

if [[ ! -f "$VIVADO_ROOT/settings64.sh" ]]; then

    echo "[ERROR] Vivado settings64.sh not found."
    echo "Path: $VIVADO_ROOT/settings64.sh"

    exit 1

fi

if [[ ! -x "$VIVADO_ROOT/bin/vivado" ]]; then

    echo "[ERROR] Vivado executable not found."
    echo "Path: $VIVADO_ROOT/bin/vivado"

    exit 1

fi

# ============================================================
# Load Vivado Environment
# ============================================================

source "$VIVADO_ROOT/settings64.sh"

# ============================================================
# Vivado Log Management
# ============================================================
# Collect log, journal, and temporary files in one directory
# instead of the current working directory.
# RTL_VIVADO_LOG_DIR overrides the default location.
# Options given by the caller take precedence.

LOG_DIR="${RTL_VIVADO_LOG_DIR:-$RTL_ROOT/local/logs/vivado}"
LOG_BASE="vivado_$(date +%Y%m%d_%H%M%S)_$$"

ADD_LOG=1
ADD_JOURNAL=1
ADD_TEMPDIR=1

for arg in "$@"; do
    case "$arg" in
        -log|-nolog)         ADD_LOG=0 ;;
        -journal|-nojournal) ADD_JOURNAL=0 ;;
        -tempDir)            ADD_TEMPDIR=0 ;;
    esac
done

LOG_ARGS=()

if [[ "$ADD_LOG" == 1 ]]; then
    LOG_ARGS+=(-log "$LOG_DIR/$LOG_BASE.log")
fi

if [[ "$ADD_JOURNAL" == 1 ]]; then
    LOG_ARGS+=(-journal "$LOG_DIR/$LOG_BASE.jou")
fi

if [[ "$ADD_TEMPDIR" == 1 ]]; then
    LOG_ARGS+=(-tempDir "$LOG_DIR/$LOG_BASE.tmp")
fi

if (( ${#LOG_ARGS[@]} > 0 )); then
    mkdir -p "$LOG_DIR"
fi

# ============================================================
# Execute Vivado
# ============================================================

exec "$VIVADO_ROOT/bin/vivado" ${LOG_ARGS[@]+"${LOG_ARGS[@]}"} "$@"

