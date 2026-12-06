#!/usr/bin/env bash

set -euo pipefail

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
# Check Verilator Environment
# ============================================================

if [[ "${ENABLE_VERILATOR}" != "1" ]]; then

    echo "[ERROR] Verilator is disabled on this machine."

    exit 1

fi

if [[ -z "${RTL_VERILATOR_BIN:-}" ]]; then

    echo "[ERROR] RTL_VERILATOR_BIN is not configured."
    echo "Run 'make env-init' first."

    exit 1

fi

if ! command -v "$RTL_VERILATOR_BIN" >/dev/null 2>&1; then

    echo "[ERROR] Verilator executable not found."
    echo "Path: $RTL_VERILATOR_BIN"

    exit 1

fi

# ============================================================
# Prevent Wrapper Recursion
# ============================================================

unset VERILATOR_BIN
unset VERILATOR_RUNNING

# ============================================================
# Execute Verilator
# ============================================================

exec "$RTL_VERILATOR_BIN" "$@"

