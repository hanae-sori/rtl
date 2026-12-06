#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TEMPLATE="$RTL_ROOT/common/templates/env.sh.example"
ENV_FILE="$RTL_ROOT/local/env.sh"

# Input helpers (compatible with macOS Bash 3.2).
ask() {
    local value
    read -r -p "$1 [$2]: " value || exit 1
    printf '%s' "${value:-$2}"
}

ask_int() {
    local value
    while true; do
        value="$(ask "$1" "$2")" || exit 1
        if [[ "$value" =~ ^(0|[1-9][0-9]{0,3})$ ]] &&
           (( value >= $3 && value <= $4 )); then
            printf '%s' "$value"
            return
        fi
        echo "[ERROR] Enter an integer from $3 to $4." >&2
    done
}

# Engineer name written into RTL file headers: not empty and no
# control characters (a newline would end the header comment).
engineer_ok() {
    local re='[[:cntrl:]]'
    [[ -n "$1" && ! "$1" =~ $re ]]
}

ask_engineer() {
    local value default="$1"
    engineer_ok "$default" || default=""
    while true; do
        value="$(ask 'Engineer name for RTL headers' "$default")" || exit 1
        if engineer_ok "$value"; then
            printf '%s' "$value"
            return
        fi
        echo "[ERROR] Enter a name without control characters." >&2
    done
}

ask_yes() {
    local value
    while true; do
        value="$(ask "$1 (y/n)" "$2")" || exit 1
        case "$value" in
            y|Y|yes|YES) return 0 ;;
            n|N|no|NO) return 1 ;;
            *) echo "[ERROR] Enter y or n." >&2 ;;
        esac
    done
}

min() { if (( $1 < $2 )); then echo "$1"; else echo "$2"; fi; }
max() { if (( $1 > $2 )); then echo "$1"; else echo "$2"; fi; }

# Detect machine resources.
OS="$(uname -s)"
ARCH="$(uname -m)"
HOST="$(hostname -s)"
case "$OS" in
    Linux)
        CPU_COUNT="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)"
        RAM_GB="$(awk '/^MemTotal:/ {printf "%d", $2/1024/1024}' /proc/meminfo)"
        ;;
    Darwin)
        CPU_COUNT="$(sysctl -n hw.logicalcpu)"
        RAM_GB=$(( $(sysctl -n hw.memsize) / 1024 / 1024 / 1024 ))
        ;;
    *) echo "[ERROR] Unsupported OS: $OS"; exit 1 ;;
esac

REC_SIM="$(min 48 "$(max 1 "$(min "$((CPU_COUNT*80/100))" "$((RAM_GB/2))")")")"
REC_FPGA="$(min 8 "$(max 1 "$(min "$((CPU_COUNT/8))" "$((RAM_GB/16))")")")"
THREAD_LIMIT=8
if (( RAM_GB < 32 )); then THREAD_LIMIT=4; fi
REC_THREADS="$(min "$CPU_COUNT" "$THREAD_LIMIT")"

KEYS=(MACHINE_NAME RTL_ENGINEER ENABLE_VIVADO VIVADO_VERSION VIVADO_ROOT
      ENABLE_SW_TOOL SW_TOOL SW_TOOL_VERSION SW_TOOL_ROOT
      ENABLE_VERILATOR RTL_VERILATOR_BIN FPGA_BUILD_JOBS
      VIVADO_MAX_THREADS SIM_BUILD_JOBS ALLOW_IP_RELEASE)

[[ -f "$TEMPLATE" ]] || { echo "[ERROR] Template not found: $TEMPLATE"; exit 1; }
for key in "${KEYS[@]}"; do
    grep -Fxq "export $key=@$key@" "$TEMPLATE" || {
        echo "[ERROR] Missing template entry: $key"; exit 1;
    }
done

reset_defaults() {
    local bin
    MACHINE_NAME="$HOST"
    # Keep a configured name as the default when reconfiguring.
    RTL_ENGINEER="${RTL_ENGINEER:-}"
    ENABLE_VIVADO=0
    VIVADO_VERSION=""
    VIVADO_ROOT=""
    ENABLE_SW_TOOL=0
    SW_TOOL="none"
    SW_TOOL_VERSION=""
    SW_TOOL_ROOT=""
    ENABLE_VERILATOR=1
    RTL_VERILATOR_BIN="$(command -v verilator || true)"
    if [[ -z "$RTL_VERILATOR_BIN" ]]; then
        # Homebrew locations (Apple Silicon, Intel) outside PATH.
        for bin in /opt/homebrew/bin/verilator /usr/local/bin/verilator; do
            if [[ -x "$bin" ]]; then
                RTL_VERILATOR_BIN="$bin"
                break
            fi
        done
    fi
    RTL_VERILATOR_BIN="${RTL_VERILATOR_BIN:-verilator}"
    FPGA_BUILD_JOBS=0
    VIVADO_MAX_THREADS=0
    SIM_BUILD_JOBS="$REC_SIM"
    ALLOW_IP_RELEASE=0
}

show_config() {
    echo
    echo "[Current Configuration]"
    for key in "${KEYS[@]}"; do
        printf '%-21s : %s\n' "$key" "${!key}"
    done
}

recommend_sw() {
    local year="${1%%.*}"
    if (( year < 2019 )) || [[ "$1" == "2019.1" ]]; then
        echo sdk
    elif (( year < 2024 )); then
        echo vitis_classic
    else
        echo vitis_unified
    fi
}

# Installation path detection.
# Standard roots cover both the <root>/<Tool>/<ver> and the
# <root>/<ver>/<Tool> installation layouts.
STD_ROOTS=(/tools/Xilinx /opt/Xilinx "$HOME/Xilinx")

# Collect directories into CANDIDATES that contain
# settings64.sh and the version as a path component,
# without duplicates. Args: version directory...
collect_candidates() {
    local ver="$1" dir known
    shift
    CANDIDATES=()
    for dir in "$@"; do
        [[ -n "$dir" && -f "$dir/settings64.sh" ]] || continue
        dir="$(cd "$dir" && pwd)"
        case "$dir/" in */"$ver"/*) ;; *) continue ;; esac
        for known in ${CANDIDATES[@]+"${CANDIDATES[@]}"}; do
            [[ "$known" == "$dir" ]] && continue 2
        done
        CANDIDATES+=("$dir")
    done
}

# Vivado: current setting, VIVADOPATH (shell profile),
# XILINX_VIVADO, PATH, then standard roots.
detect_vivado() {
    local ver="$1" keep="$2" bin root list
    bin="$(command -v vivado 2>/dev/null || true)"
    if [[ -n "$bin" ]]; then
        bin="$(dirname "$(dirname "$bin")")"
    fi
    list=("$keep" "${VIVADOPATH:-}" "${XILINX_VIVADO:-}" "$bin")
    for root in "${STD_ROOTS[@]}"; do
        list+=("$root/Vivado/$ver" "$root/$ver/Vivado")
    done
    collect_candidates "$ver" "${list[@]}"
}

# SDK/Vitis: current setting, VITISPATH (shell profile),
# XILINX_VITIS, XILINX_SDK, then standard roots.
detect_sw() {
    local ver="$1" keep="$2" root list
    list=("$keep" "${VITISPATH:-}" "${XILINX_VITIS:-}" "${XILINX_SDK:-}")
    for root in "${STD_ROOTS[@]}"; do
        list+=("$root/Vitis/$ver" "$root/$ver/Vitis"
               "$root/SDK/$ver" "$root/$ver/SDK")
    done
    collect_candidates "$ver" "${list[@]}"
}

# Ask for a path, offering detected candidates first.
# Args: prompt manual-default candidate...
ask_path() {
    local prompt="$1" default="$2" count=0 choice dir
    shift 2
    if (( $# > 0 )); then
        echo "Detected installations:" >&2
        for dir in "$@"; do
            count=$((count+1))
            echo "  $count. $dir" >&2
        done
        echo "  $((count+1)). Enter path manually" >&2
        choice="$(ask_int Selection 1 1 "$((count+1))")" || exit 1
        if (( choice <= count )); then
            shift "$((choice-1))"
            printf '%s' "$1"
            return
        fi
    fi
    ask "$prompt" "$default"
}

configure_tools() {
    local old_ver="$VIVADO_VERSION" old_root="$VIVADO_ROOT"
    local old_sw="$SW_TOOL" old_sw_root="$SW_TOOL_ROOT"
    local old_enabled="$ENABLE_VIVADO"
    local profile default_profile default_ver default_root default_sw default_sw_root

    default_profile=3
    if [[ "$OS" == Linux && "$ARCH" == x86_64 ]]; then
        default_profile=1
        if [[ "$ENABLE_VIVADO" == 1 && "$VIVADO_VERSION" != 2023.1 ]]; then
            default_profile=2
        elif [[ "$ENABLE_VIVADO" == 0 && "$1" == edit ]]; then
            default_profile=3
        fi
    fi

    echo
    echo "Select development environment:"
    echo "  1. Vivado 2023.1 (Reference)"
    echo "  2. Custom Vivado Version"
    echo "  3. Verilator Only"
    profile="$(ask_int Profile "$default_profile" 1 3)"

    if [[ "$profile" == 3 ]]; then
        ENABLE_VIVADO=0; VIVADO_VERSION=""; VIVADO_ROOT=""
        ENABLE_SW_TOOL=0; SW_TOOL=none; SW_TOOL_VERSION=""; SW_TOOL_ROOT=""
        FPGA_BUILD_JOBS=0; VIVADO_MAX_THREADS=0; ALLOW_IP_RELEASE=0
        return
    fi

    if [[ "$OS" != Linux || "$ARCH" != x86_64 ]]; then
        echo "[ERROR] This Vivado profile requires Linux x86_64."
        if [[ "$1" == edit ]]; then return 0; fi
        return 1
    fi

    ENABLE_VIVADO=1
    if [[ "$profile" == 1 ]]; then
        VIVADO_VERSION=2023.1
    else
        default_ver="${old_ver:-2023.1}"
        while true; do
            VIVADO_VERSION="$(ask 'Vivado version' "$default_ver")"
            [[ "$VIVADO_VERSION" =~ ^[1-9][0-9]{3}\.[0-9]+$ ]] && break
            echo "[ERROR] Expected version such as 2025.2."
        done
    fi

    default_root="/opt/Xilinx/Vivado/$VIVADO_VERSION"
    default_sw="$(recommend_sw "$VIVADO_VERSION")"
    if [[ "$old_ver" == "$VIVADO_VERSION" ]]; then
        default_root="${old_root:-$default_root}"
        default_sw="$old_sw"
    fi

    detect_vivado "$VIVADO_VERSION" "$default_root"
    VIVADO_ROOT="$(ask_path 'Vivado installation path' "$default_root" \
        ${CANDIDATES[@]+"${CANDIDATES[@]}"})"
    if [[ ! -f "$VIVADO_ROOT/settings64.sh" ]]; then
        echo "[WARNING] settings64.sh not found."
    fi

    while true; do
        SW_TOOL="$(ask 'SW tool (sdk/vitis_classic/vitis_unified/none)' "$default_sw")"
        case "$SW_TOOL" in
            sdk|vitis_classic|vitis_unified|none) break ;;
            *) echo "[ERROR] Invalid SW tool." ;;
        esac
    done

    ENABLE_SW_TOOL=0; SW_TOOL_VERSION=""; SW_TOOL_ROOT=""
    if [[ "$SW_TOOL" != none ]]; then
        ENABLE_SW_TOOL=1; SW_TOOL_VERSION="$VIVADO_VERSION"
        if [[ "$SW_TOOL" == sdk ]]; then
            default_sw_root="/opt/Xilinx/SDK/$SW_TOOL_VERSION"
        else
            default_sw_root="/opt/Xilinx/Vitis/$SW_TOOL_VERSION"
        fi
        if [[ "$old_ver" == "$VIVADO_VERSION" && "$old_sw" == "$SW_TOOL" ]]; then
            default_sw_root="${old_sw_root:-$default_sw_root}"
        fi
        detect_sw "$SW_TOOL_VERSION" "$default_sw_root"
        SW_TOOL_ROOT="$(ask_path 'SDK/Vitis installation path (none to disable)' \
            "$default_sw_root" ${CANDIDATES[@]+"${CANDIDATES[@]}"})"
        if [[ "$SW_TOOL_ROOT" == none ]]; then
            ENABLE_SW_TOOL=0; SW_TOOL=none; SW_TOOL_VERSION=""; SW_TOOL_ROOT=""
        elif [[ ! -d "$SW_TOOL_ROOT" ]]; then
            echo "[WARNING] SDK/Vitis directory not found."
        fi
    fi

    if [[ "$old_enabled" != 1 || "$old_ver" != "$VIVADO_VERSION" ]]; then
        FPGA_BUILD_JOBS="$REC_FPGA"
        VIVADO_MAX_THREADS="$REC_THREADS"
        ALLOW_IP_RELEASE=0
    fi
}

configure_jobs() {
    echo
    echo "[Recommended Build Configuration]"
    if [[ "$ENABLE_VIVADO" == 1 ]]; then
        echo "FPGA Jobs      : $REC_FPGA"
        echo "Vivado Threads : $REC_THREADS"
        FPGA_BUILD_JOBS="$(ask_int 'FPGA build jobs' "$FPGA_BUILD_JOBS" 1 1024)"
        VIVADO_MAX_THREADS="$(ask_int 'Vivado max threads' "$VIVADO_MAX_THREADS" 1 8)"
    else
        FPGA_BUILD_JOBS=0; VIVADO_MAX_THREADS=0
    fi
    echo "Simulation Jobs: $REC_SIM"
    SIM_BUILD_JOBS="$(ask_int 'Simulation build jobs' "$SIM_BUILD_JOBS" 1 1024)"
}

configure_release() {
    local default=n
    if [[ "$ENABLE_VIVADO" != 1 ]]; then
        ALLOW_IP_RELEASE=0
        echo "[INFO] IP release disabled (no Vivado)."
        return
    fi
    [[ "$ALLOW_IP_RELEASE" == 1 ]] && default=y
    if ask_yes 'Allow official IP release?' "$default"; then
        ALLOW_IP_RELEASE=1
    else
        ALLOW_IP_RELEASE=0
    fi
}

configure_all() {
    reset_defaults
    MACHINE_NAME="$(ask 'Machine name' "$MACHINE_NAME")"
    RTL_ENGINEER="$(ask_engineer "$RTL_ENGINEER")"
    configure_tools new
    RTL_VERILATOR_BIN="$(ask 'Verilator executable' "$RTL_VERILATOR_BIN")"
    configure_jobs
    configure_release
}

save_config() {
    local tmp backup line key quoted
    if ! engineer_ok "$RTL_ENGINEER"; then
        RTL_ENGINEER="$(ask_engineer "")"
    fi
    show_config
    if ! ask_yes 'Save configuration?' y; then
        echo "[INFO] Cancelled. Existing file unchanged."
        return
    fi

    mkdir -p "$RTL_ROOT/local"
    chmod 700 "$RTL_ROOT/local"
    tmp="$(mktemp "$RTL_ROOT/local/.env.XXXXXX")"
    (
        trap 'rm -f "$tmp"' EXIT
        while IFS= read -r line || [[ -n "$line" ]]; do
            for key in "${KEYS[@]}"; do
                if [[ "$line" == "export $key=@$key@" ]]; then
                    printf -v quoted '%q' "${!key}"
                    line="export $key=$quoted"
                    break
                fi
            done
            printf '%s\n' "$line"
        done < "$TEMPLATE" > "$tmp"
        bash -n "$tmp"
        if [[ -e "$ENV_FILE" ]]; then
            backup="$(mktemp "$ENV_FILE.$(date +%Y%m%d_%H%M%S).bak.XXXXXX")"
            # Copy without -p to keep the 600 mode set by mktemp.
            cp "$ENV_FILE" "$backup"
            echo "[INFO] Backup: $backup"
        fi
        mv -f "$tmp" "$ENV_FILE"
        echo "[INFO] Saved: $ENV_FILE"
    )
    echo "Run 'make env' to check the environment."
}

edit_config() {
    local choice
    while true; do
        echo
        echo "Edit configuration:"
        echo "  1. Machine name          ($MACHINE_NAME)"
        echo "  2. Vivado / SDK / Vitis   (${VIVADO_VERSION:-disabled})"
        echo "  3. Verilator executable  ($RTL_VERILATOR_BIN)"
        echo "  4. Build jobs             ($FPGA_BUILD_JOBS / $VIVADO_MAX_THREADS / $SIM_BUILD_JOBS)"
        echo "  5. Official IP release    ($ALLOW_IP_RELEASE)"
        echo "  6. Engineer name          (${RTL_ENGINEER:-not set})"
        echo "  7. Show pending configuration"
        echo "  8. Save and exit"
        echo "  9. Cancel without saving"
        choice="$(ask_int Selection 8 1 9)"
        case "$choice" in
            1) MACHINE_NAME="$(ask 'Machine name' "$MACHINE_NAME")" ;;
            2) configure_tools edit ;;
            3) RTL_VERILATOR_BIN="$(ask 'Verilator executable' "$RTL_VERILATOR_BIN")" ;;
            4) configure_jobs ;;
            5) configure_release ;;
            6) RTL_ENGINEER="$(ask_engineer "$RTL_ENGINEER")" ;;
            7) show_config ;;
            8) save_config; return ;;
            9) echo "[INFO] Cancelled. Existing file unchanged."; return ;;
        esac
    done
}

# Main entry point.
echo "========================================"
echo " RTL Workspace Environment Generator"
echo "========================================"
echo "Hostname     : $HOST"
echo "OS           : $OS"
echo "Architecture : $ARCH"
echo "Logical CPU  : $CPU_COUNT"
echo "RAM          : $RAM_GB GiB"

reset_defaults
if [[ -L "$ENV_FILE" ]]; then
    echo "[ERROR] Refusing to replace a symbolic link: $ENV_FILE"
    exit 1
fi

if [[ -f "$ENV_FILE" ]]; then
    # Source only trusted, locally generated configuration.
    bash -n "$ENV_FILE"
    unset VERILATOR_BIN
    source "$ENV_FILE"
    # Migrate legacy workspace configuration.
    if [[ -n "${VERILATOR_BIN:-}" ]]; then
        RTL_VERILATOR_BIN="$VERILATOR_BIN"
    fi
    unset VERILATOR_BIN
    while true; do
        echo
        echo "Existing environment configuration found."
        echo "  1. Edit selected settings"
        echo "  2. Reconfigure from scratch"
        echo "  3. Show current configuration"
        echo "  4. Exit without changes"
        choice="$(ask_int Selection 1 1 4)"
        case "$choice" in
            1) edit_config; break ;;
            2) configure_all; save_config; break ;;
            3) show_config ;;
            4) break ;;
        esac
    done
else
    configure_all
    save_config
fi
