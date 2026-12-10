#!/usr/bin/env bash

set -eo pipefail

# ============================================================
# RTL Workspace xsct Wrapper (Vitis Classic)
# ============================================================
# Usage: run_xsct.sh <script.tcl> [<argument> ...]
# Runs xsct of the software tool of local/env.sh. Only Vitis
# Classic 2023.1 is automated; the Xilinx SDK (2019.1) and the
# Vitis Unified IDE (2025.2) are NOT IMPLEMENTED. xsct needs an X
# display: without DISPLAY it runs under xvfb-run.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/load_env.sh"
rtl_load_env

if [[ "${ENABLE_SW_TOOL}" != "1" ]]; then
    echo "[ERROR] The software tool is disabled on this machine."
    exit 1
fi

if [[ "$SW_TOOL" != vitis_classic || "$SW_TOOL_VERSION" != 2023.1 ]]; then
    echo "[ERROR] Only Vitis Classic 2023.1 is automated (SW_TOOL=$SW_TOOL, SW_TOOL_VERSION=$SW_TOOL_VERSION)."
    exit 1
fi

# The scripts take the hardware export from the build directory of
# VIVADO_VERSION.
if [[ "$VIVADO_VERSION" != "$SW_TOOL_VERSION" ]]; then
    echo "[ERROR] VIVADO_VERSION ($VIVADO_VERSION) and SW_TOOL_VERSION ($SW_TOOL_VERSION) differ."
    exit 1
fi

if [[ ! -f "$SW_TOOL_ROOT/settings64.sh" ]]; then
    echo "[ERROR] Vitis settings64.sh not found."
    echo "Path: $SW_TOOL_ROOT/settings64.sh"
    exit 1
fi

if [[ ! -x "$SW_TOOL_ROOT/bin/xsct" ]]; then
    echo "[ERROR] xsct executable not found."
    echo "Path: $SW_TOOL_ROOT/bin/xsct"
    exit 1
fi

source "$SW_TOOL_ROOT/settings64.sh"

if [[ -z "${DISPLAY:-}" ]]; then
    if ! command -v xvfb-run >/dev/null 2>&1; then
        echo "[ERROR] xsct needs an X display: set DISPLAY or install xvfb-run."
        exit 1
    fi
    exec xvfb-run -a "$SW_TOOL_ROOT/bin/xsct" "$@"
fi

exec "$SW_TOOL_ROOT/bin/xsct" "$@"
