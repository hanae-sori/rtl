#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/load_env.sh"
rtl_load_env
ERRORS=0
fail() { echo "[ERROR] $*"; ERRORS=$((ERRORS+1)); }
echo '=== RTL Workspace Environment ==='
echo "Machine: $MACHINE_NAME"
echo "OS: $(uname -s) / $(uname -m)"
echo "Root: $RTL_ROOT"
case "$(uname -s)" in
    Linux) CPU_COUNT="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)"; free -h ;;
    Darwin) CPU_COUNT="$(sysctl -n hw.logicalcpu)"; echo "RAM: $(( $(sysctl -n hw.memsize) / 1024 / 1024 / 1024 )) GiB" ;;
    *) echo '[ERROR] Unsupported OS'; exit 1 ;;
esac
echo "Logical CPU: $CPU_COUNT"
echo '[Vivado]'
if [[ "$ENABLE_VIVADO" == 1 ]]; then
    echo "Version: $VIVADO_VERSION"
    echo "Root: $VIVADO_ROOT"
    if [[ -x "$VIVADO_ROOT/bin/vivado" && -f "$VIVADO_ROOT/settings64.sh" ]]; then
        echo 'Status: FOUND'
    else
        fail 'Vivado not found'
    fi
else
    echo 'Status: DISABLED'
fi
echo '[Software Development Tool]'
if [[ "$ENABLE_SW_TOOL" == 1 ]]; then
    echo "Tool: $SW_TOOL $SW_TOOL_VERSION"
    echo "Root: $SW_TOOL_ROOT"
    [[ -d "$SW_TOOL_ROOT" ]] || fail 'SDK/Vitis directory not found'
else
    echo 'Status: DISABLED'
fi
echo '[Verilator]'
if [[ "$ENABLE_VERILATOR" == 1 ]]; then
    if command -v "$RTL_VERILATOR_BIN" >/dev/null 2>&1; then
        echo "Path: $(command -v "$RTL_VERILATOR_BIN")"
        if ! (unset VERILATOR_BIN VERILATOR_RUNNING; "$RTL_VERILATOR_BIN" --version); then
            fail 'Verilator version check failed'
        fi
    else
        fail 'Verilator not found'
    fi
else
    echo 'Status: DISABLED'
fi
echo '[Common Development Tools]'
for tool in git make tree bash; do
    if command -v "$tool" >/dev/null 2>&1; then
        echo "$tool: FOUND ($(command -v "$tool"))"
    else
        fail "$tool not found"
        if [[ "$tool" == tree && "$(uname -s)" == Darwin ]]; then
            echo '        Install with: brew install tree'
        fi
    fi
done
echo '[Build Configuration]'
echo "FPGA Jobs: $FPGA_BUILD_JOBS"
echo "Vivado Threads: $VIVADO_MAX_THREADS"
echo "SIM Jobs: $SIM_BUILD_JOBS"
echo "IP Release: $ALLOW_IP_RELEASE"
check_integer() {
    local name="$1" value="$2" minimum="$3" maximum="$4"
    if [[ ! "$value" =~ ^(0|[1-9][0-9]{0,3})$ ]]; then
        fail "$name must be an integer"
    elif (( value < minimum || value > maximum )); then
        fail "$name must be between $minimum and $maximum"
    fi
}
check_integer SIM_BUILD_JOBS "$SIM_BUILD_JOBS" 1 1024
if [[ "$ENABLE_VIVADO" == 1 ]]; then
    check_integer FPGA_BUILD_JOBS "$FPGA_BUILD_JOBS" 1 1024
    check_integer VIVADO_MAX_THREADS "$VIVADO_MAX_THREADS" 1 8
else
    [[ "$FPGA_BUILD_JOBS" == 0 && "$VIVADO_MAX_THREADS" == 0 ]] || fail 'Vivado jobs must be zero when disabled'
    [[ "$ALLOW_IP_RELEASE" == 0 ]] || fail 'IP release requires Vivado'
fi
if [[ "$SIM_BUILD_JOBS" =~ ^[1-9][0-9]{0,3}$ ]] && (( SIM_BUILD_JOBS > CPU_COUNT )); then
    echo '[WARNING] SIM_BUILD_JOBS exceeds logical CPU count'
fi
if (( ERRORS == 0 )); then
    echo 'Environment Check: PASS'
else
    echo "Environment Check: FAIL ($ERRORS errors)"
    exit 1
fi
