#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace IP Simulation
# ============================================================
# Simulates an IP project. Called by common/make/ip.mk, which
# passes the inputs as environment variables, never as shell
# text:
#   SIM_ARG_PROJECT    Project directory
#                      (ip_projects/<kind>/<category>/<ip_name>).
#   SIM_ARG_SHARED     1 in the shared project of a category
#                      (PROJECT_NAME common), else empty; the
#                      project directory must be named common
#                      exactly when it is 1. There HDL_TOP is the
#                      module from the make command line, the files
#                      come from HDL_FILES_<module>,
#                      SIM_TOP_<module>, SIM_FILES_<module> and
#                      SIM_CPP_FILES_<module>, the testbench files
#                      lie in the project's src/tb/<module>/ or the
#                      workspace src/tb/common/, and the summary is
#                      reports/sim/<module>.md (a module named
#                      SUMMARY, in any letter case, is refused).
#   SIM_ARG_KIND       HDL_KIND of the project Makefile (private,
#                      import or ai). With ai, or in a project below
#                      ip_projects/ai/, no design file and no include
#                      directory in src/hdl/private/ is accepted.
#   SIM_ARG_TOP        Top module of the design (HDL_TOP).
#   SIM_ARG_FILES      .sv and .v design files (HDL_FILES).
#   SIM_ARG_TB_TOP     Top module of the testbench (SIM_TOP).
#   SIM_ARG_TB_FILES   .sv and .v testbench files (SIM_FILES).
#   SIM_ARG_CPP_FILES  .cpp and .cc testbench files
#                      (SIM_CPP_FILES).
#   SIM_ARG_DEFINES    NAME or NAME=VALUE defines (SIM_DEFINES).
#   SIM_ARG_INCDIRS    Include directories.
#   SIM_ARG_SIMULATOR  verilator, xsim, or empty (SIMULATOR).
#   SIM_ARG_TB         sv, cpp, or empty (TB).
# Ways:
#   verilator-sv   Verilator, testbench in Verilog/SystemVerilog
#                  (--binary --timing; top SIM_TOP).
#   verilator-cpp  Verilator, testbench in C++ (--cc --exe
#                  --build; top HDL_TOP; design files only).
#   xsim-sv        Vivado simulator, testbench in
#                  Verilog/SystemVerilog (xvlog, xelab, xsim).
# SIMULATOR and TB select the ways; without them all three run.
# A way without its inputs or its tool is NOT TESTED when several
# ways are selected, and an error when it is the only one.
# src/tb/common/include/sim.svh, where it exists, is compiled
# first in the two sv ways.
# Design files must be inside the workspace, testbench files in
# the project's src/tb/ or the workspace src/tb/common/; none may
# be a symbolic link.
# Result of a way: PASS when the build and the run end with exit
# code 0 and the output of the run holds a line that starts with
# "SIM_RESULT: PASS" and none that starts with "SIM_RESULT: FAIL";
# else FAIL. The Vivado simulator ends with exit code 0 after
# $fatal and $stop and goes on after $error and a failed assertion
# (measured with 2023.1; Verilator ends with an error code at each
# of them), so in xsim-sv a line of the run that starts with
# "Fatal: ", "$stop called", "Error: " or "ERROR: Assertion failed"
# (a concurrent assertion) fails the run as well.
# The simulation runs in its build directory obj_dir/sim_<way>/.
# Outputs (symbolic links are refused):
#   obj_dir/sim_<way>/      Build directory (not tracked).
#   reports/sim/<way>.log   Full log (local, not tracked).
#   reports/sim/SUMMARY.md  Ways, tools, results of this run; no
#                           file name and no log line.
# Exit code 0: no FAIL and at least one PASS.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"

# Lists are split on white space only, never expanded as patterns.
set -f

die() { echo "[ERROR] $*"; exit 1; }

if [[ -z "${SIM_ARG_PROJECT:-}" ]]; then
    echo "Usage: run 'make sim' in an IP project (common/make/ip.mk sets SIM_ARG_*)."
    exit 1
fi

PROJECT_ARG="$SIM_ARG_PROJECT"
SHARED="${SIM_ARG_SHARED:-}"
KIND="${SIM_ARG_KIND:-}"
TOP="${SIM_ARG_TOP:-}"
TB_TOP="${SIM_ARG_TB_TOP:-}"
DEFINES="${SIM_ARG_DEFINES:-}"
INCDIRS="${SIM_ARG_INCDIRS:-}"
SIMULATOR="${SIM_ARG_SIMULATOR:-}"
TB="${SIM_ARG_TB:-}"

PROJECT_DIR="$(cd -P -- "$PROJECT_ARG" 2>/dev/null && pwd -P)" ||
    die "Project directory not found: $PROJECT_ARG"
# Only ip_projects/<kind>/<category>/<ip_name> (physical path) with
# a Makefile, never a hidden name.
IP_DIR_PATTERN='^[^/.][^/]*/[^/.][^/]*/[^/.][^/]*$'
IP_REL="${PROJECT_DIR#"$RTL_ROOT"/ip_projects/}"
if [[ "$IP_REL" == "$PROJECT_DIR" || ! "$IP_REL" =~ $IP_DIR_PATTERN ||
    ! -f "$PROJECT_DIR/Makefile" ]]; then
    die "Not an IP project directory (ip_projects/<kind>/<category>/<ip_name>): $PROJECT_ARG"
fi
# The shared project of a category: PROJECT_NAME common and the
# place ip_projects/<kind>/<category>/common, both or neither.
if [[ "$SHARED" != "" && "$SHARED" != 1 ]]; then
    die "Invalid SIM_ARG_SHARED: '$SHARED'"
fi
if [[ "${IP_REL##*/}" == common && "$SHARED" != 1 ||
      "${IP_REL##*/}" != common && "$SHARED" == 1 ]]; then
    die "PROJECT_NAME of the project Makefile is common exactly in the shared project ip_projects/<kind>/<category>/common: $PROJECT_ARG"
fi
case "$KIND" in private|import|ai) ;; *) die "Invalid SIM_ARG_KIND: '$KIND'" ;; esac
cd "$PROJECT_DIR"

# Physical absolute path of an existing file or directory.
abs_path() {
    if [[ -d "$1" ]]; then
        (cd -P -- "$1" && pwd -P)
    else
        printf '%s/%s' "$(cd -P -- "$(dirname -- "$1")" && pwd -P)" "$(basename -- "$1")"
    fi
}

# ai code builds from the repository alone: a project counts as ai by
# its kind value or by its place (ip_projects/ai/), and then no design
# file and no include directory may lie in src/hdl/private/ (physical
# paths, compared also with the physical path of that directory).
AI=""
AI_WHY="of the kind ai"
if [[ "$KIND" == ai ]]; then
    AI=1
elif [[ "${IP_REL%%/*}" == ai ]]; then
    AI=1
    AI_WHY="below ip_projects/ai/ (HDL_KIND $KIND)"
fi
PRIVATE_ROOTS=("$RTL_ROOT/src/hdl/private")
if [[ -n "$AI" && -d "$RTL_ROOT/src/hdl/private" ]]; then
    private_phys="$(cd -P -- "$RTL_ROOT/src/hdl/private" && pwd -P)" ||
        die "Cannot resolve src/hdl/private/ of the workspace."
    PRIVATE_ROOTS+=("$private_phys")
fi
# True for a physical path that is src/hdl/private or lies below it.
in_private() {
    local r
    for r in "${PRIVATE_ROOTS[@]}"; do
        if [[ "$1" == "$r" || "$1" == "$r"/* ]]; then
            return 0
        fi
    done
    return 1
}

# ============================================================
# Select Ways
# ============================================================

case "$SIMULATOR" in ""|verilator|xsim) ;; *) die "Invalid SIMULATOR: '$SIMULATOR' (verilator or xsim)" ;; esac
case "$TB" in ""|sv|cpp) ;; *) die "Invalid TB: '$TB' (sv or cpp)" ;; esac

ALL_WAYS="verilator-sv verilator-cpp xsim-sv"
WAYS=""
for way in $ALL_WAYS; do
    if [[ ( -z "$SIMULATOR" || "$SIMULATOR" == "${way%-*}" ) &&
        ( -z "$TB" || "$TB" == "${way#*-}" ) ]]; then
        WAYS="$WAYS $way"
    fi
done
set -- $WAYS
if [[ $# -eq 0 ]]; then
    die "SIMULATOR=$SIMULATOR with TB=$TB is not supported (xsim runs a Verilog/SystemVerilog testbench)."
fi
SINGLE=0
if [[ $# -eq 1 ]]; then
    SINGLE=1
fi

# ============================================================
# Check Inputs
# ============================================================

NAME_PATTERN='^[A-Za-z_][A-Za-z0-9_]*$'
[[ -n "$TOP" ]] || die "HDL_TOP is not set in the project Makefile."
[[ "$TOP" =~ $NAME_PATTERN ]] || die "Invalid HDL_TOP: '$TOP'"
if [[ "$SHARED" == 1 && "$(printf '%s' "$TOP" | LC_ALL=C tr 'A-Z' 'a-z')" == summary ]]; then
    die "HDL_TOP '$TOP' is not allowed in a shared project: its summary would be reports/sim/SUMMARY.md."
fi
if [[ -n "$TB_TOP" && ! "$TB_TOP" =~ $NAME_PATTERN ]]; then
    die "Invalid SIM_TOP: '$TB_TOP'"
fi

# check_file <variable> <file> <extensions> <place>...: sets CHECKED
# to the physical path. The file is no symbolic link and lies in
# one of the places (directories, physical paths).
CHECKED=""
check_file() {
    local var="$1" f="$2" exts="$3" ext ok=0 abs place
    shift 3
    for ext in $exts; do
        if [[ "$f" == *"$ext" ]]; then ok=1; fi
    done
    [[ $ok -eq 1 ]] || die "$var accepts only $exts files: $f"
    [[ ! -L "$f" ]] || die "$var: file must not be a symbolic link: $f"
    [[ -f "$f" ]] || die "$var: file not found: $f"
    abs="$(abs_path "$f")"
    for place in "$@"; do
        if [[ "$abs" == "$place"/* ]]; then
            CHECKED="$abs"
            return 0
        fi
    done
    die "$var: file outside its place ($(printf '%s ' "$@" | sed "s#$RTL_ROOT/##g; s# \$##")): $f"
}

HDL=()
for f in ${SIM_ARG_FILES:-}; do
    check_file HDL_FILES "$f" ".sv .v" "$RTL_ROOT"
    if [[ -n "$AI" ]] && in_private "$CHECKED"; then
        die "HDL_FILES of a project $AI_WHY must not name a file below src/hdl/private/: $f"
    fi
    HDL+=("$CHECKED")
done
if [[ ${#HDL[@]} -eq 0 ]]; then
    if [[ "$SHARED" == 1 ]]; then
        die "HDL_FILES_$TOP is empty or not set in the project Makefile."
    fi
    die "HDL_FILES is empty in the project Makefile."
fi

TB_PLACES=("$PROJECT_DIR/src/tb" "$RTL_ROOT/src/tb/common")
if [[ "$SHARED" == 1 ]]; then
    TB_PLACES=("$PROJECT_DIR/src/tb/$TOP" "$RTL_ROOT/src/tb/common")
fi
TB_FILES=()
for f in ${SIM_ARG_TB_FILES:-}; do
    check_file SIM_FILES "$f" ".sv .v" "${TB_PLACES[@]}"
    TB_FILES+=("$CHECKED")
done
CPP_FILES=()
for f in ${SIM_ARG_CPP_FILES:-}; do
    check_file SIM_CPP_FILES "$f" ".cpp .cc" "${TB_PLACES[@]}"
    CPP_FILES+=("$CHECKED")
done

DEFINE_LIST=()
DEFINE_TEXT=""
for d in $DEFINES; do
    if [[ ! "$d" =~ ^[A-Za-z_][A-Za-z0-9_]*(=[A-Za-z0-9_]+)?$ ]]; then
        die "Invalid define in SIM_DEFINES: '$d' (use NAME or NAME=VALUE)"
    fi
    DEFINE_LIST+=("$d")
    DEFINE_TEXT="$DEFINE_TEXT $d"
done

INCDIR_LIST=()
for i in $INCDIRS; do
    [[ -d "$i" ]] || die "Include directory not found: $i"
    abs="$(abs_path "$i")"
    if [[ "$abs" != "$RTL_ROOT"/* ]]; then
        die "Include directory outside the workspace: $i"
    fi
    if [[ -n "$AI" ]] && in_private "$abs"; then
        die "Include directory of a project $AI_WHY must not be in src/hdl/private/: $i"
    fi
    INCDIR_LIST+=("$abs")
done

# Simulation-only macros, compiled first in the sv ways: the file
# of the workspace itself, never one reached through a link.
SIM_SVH="$RTL_ROOT/src/tb/common/include/sim.svh"
SV_FIRST=()
if [[ -L "$SIM_SVH" ]]; then
    die "src/tb/common/include/sim.svh must not be a symbolic link."
elif [[ -e "$SIM_SVH" ]]; then
    if [[ ! -f "$SIM_SVH" || "$(abs_path "$SIM_SVH")" != "$SIM_SVH" ]]; then
        die "src/tb/common/include/sim.svh is not a file of this workspace (a symbolic link on the way)."
    fi
    SV_FIRST=("$SIM_SVH")
fi

REPORT_DIR="reports/sim"
SUMMARY="$REPORT_DIR/SUMMARY.md"
if [[ "$SHARED" == 1 ]]; then
    SUMMARY="$REPORT_DIR/$TOP.md"
fi
SUMMARY_NAME="${SUMMARY##*/}"
for p in reports "$REPORT_DIR" "$SUMMARY" obj_dir; do
    [[ ! -L "$p" ]] || die "Simulation output must not be a symbolic link: $p"
done
for way in $ALL_WAYS; do
    for p in "$REPORT_DIR/$way.log" "obj_dir/sim_$way"; do
        [[ ! -L "$p" ]] || die "Simulation output must not be a symbolic link: $p"
    done
done

# ============================================================
# Tools
# ============================================================

source "$SCRIPT_DIR/load_env.sh"
rtl_load_env

# The two checks set REASON (empty: the tool can run) and the
# version line of the tool.
REASON=""
VERILATOR_VERSION=""
verilator_check() {
    local out
    REASON=""
    if [[ "${ENABLE_VERILATOR:-0}" != "1" ]]; then
        REASON="Verilator is disabled on this machine"
    elif ! out="$("$SCRIPT_DIR/run_verilator.sh" --version 2>&1)"; then
        REASON="Verilator is not available"
    else
        VERILATOR_VERSION="$(printf '%s\n' "$out" | awk '/^Verilator / && !found { gsub(/\r/, ""); print; found = 1 }')"
        if [[ -z "$VERILATOR_VERSION" ]]; then
            REASON="Verilator prints no version line"
        fi
    fi
}

# The Vivado simulator tools run with the settings of the Vivado
# installation, as common/scripts/run_vivado.sh loads them.
XSIM_VERSION=""
xsim_tool() {
    local tool="$1"
    shift
    (
        set +eu
        source "$VIVADO_ROOT/settings64.sh" >/dev/null 2>&1
        exec "$VIVADO_ROOT/bin/$tool" "$@"
    )
}
xsim_check() {
    local tool
    REASON=""
    if [[ "${ENABLE_VIVADO:-0}" != "1" ]]; then
        REASON="Vivado is disabled on this machine"
        return 0
    fi
    if [[ ! -f "${VIVADO_ROOT:-}/settings64.sh" ]]; then
        REASON="Vivado settings64.sh not found"
        return 0
    fi
    for tool in xvlog xelab xsim; do
        if [[ ! -x "$VIVADO_ROOT/bin/$tool" ]]; then
            REASON="$tool not found in the Vivado installation"
            return 0
        fi
    done
    local out
    if ! out="$(xsim_tool xsim -version 2>/dev/null)"; then
        REASON="xsim does not run (xsim -version failed)"
        return 0
    fi
    XSIM_VERSION="$(printf '%s\n' "$out" | awk 'NF && !found { gsub(/\r/, ""); print; found = 1 }')"
    if [[ -z "$XSIM_VERSION" ]]; then
        REASON="xsim prints no version line"
    fi
}

JOBS="${SIM_BUILD_JOBS:-1}"
if [[ ! "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
    JOBS=1
fi

# ============================================================
# Run
# ============================================================

RESULTS=""          # "<way>|<tool>|<result>|<note>" lines
N_PASS=0
N_FAIL=0
RUN_OUT="$(mktemp "${TMPDIR:-/tmp}/rtl_sim_run.XXXXXX")"
[[ "$RUN_OUT" == /* ]] || RUN_OUT="$PWD/$RUN_OUT"     # the runs change directory
SUMMARY_TMP=""
trap 'rm -f "$RUN_OUT" ${SUMMARY_TMP:+"$SUMMARY_TMP"}' EXIT

record() {
    RESULTS="$RESULTS$1|$2|$3|$4
"
    case "$3" in
        PASS) N_PASS=$((N_PASS+1)) ;;
        FAIL) N_FAIL=$((N_FAIL+1)) ;;
    esac
    echo "[INFO] $1: $3${4:+ ($4)}"
}

# step <log> <command...>: runs the command, appends its output to
# the log; returns its exit code.
step() {
    local log="$1" rc=0
    shift
    echo "CMD: $*" >> "$log"
    "$@" >> "$log" 2>&1 || rc=$?
    echo "EXIT: $rc" >> "$log"
    return $rc
}

# run_step <log> <command...>: as step, for the simulation itself;
# keeps the output of the run for the verdict.
run_step() {
    local log="$1" rc=0
    shift
    echo "CMD: $*" >> "$log"
    "$@" > "$RUN_OUT" 2>&1 || rc=$?
    cat "$RUN_OUT" >> "$log"
    echo "EXIT: $rc" >> "$log"
    return $rc
}

# verdict <way>
verdict() {
    if [[ "$1" == xsim-sv ]] && grep -q -e '^Fatal: ' -e '^\$stop called' "$RUN_OUT"; then
        echo "stopped with \$fatal or \$stop"
    elif [[ "$1" == xsim-sv ]] && grep -q -e '^Error: ' -e '^ERROR: Assertion failed' "$RUN_OUT"; then
        echo "\$error or a failed assertion"
    elif grep -q '^SIM_RESULT: FAIL' "$RUN_OUT"; then
        echo "SIM_RESULT: FAIL line"
    elif ! grep -q '^SIM_RESULT: PASS' "$RUN_OUT"; then
        echo "no SIM_RESULT: PASS line"
    fi
}

run_way() {
    local way="$1" tool="" need="" log="$REPORT_DIR/$1.log" work="obj_dir/sim_$1" note
    local args=() d i

    case "$way" in
        verilator-sv|xsim-sv)
            if [[ -z "$TB_TOP" ]]; then need="SIM_TOP is not set"
            elif [[ ${#TB_FILES[@]} -eq 0 ]]; then need="SIM_FILES is empty"; fi ;;
        verilator-cpp)
            if [[ ${#CPP_FILES[@]} -eq 0 ]]; then need="SIM_CPP_FILES is empty"; fi ;;
    esac
    if [[ -z "$need" ]]; then
        case "$way" in
            verilator-*) verilator_check; tool="$VERILATOR_VERSION" ;;
            xsim-*)      xsim_check; tool="$XSIM_VERSION" ;;
        esac
        need="$REASON"
    fi
    if [[ -n "$need" ]]; then
        if [[ $SINGLE -eq 1 ]]; then
            die "$way: $need."
        fi
        record "$way" "-" "NOT TESTED" "$need"
        return 0
    fi

    mkdir -p "$REPORT_DIR"
    # New files: a hard-linked log is not written through.
    rm -f "$log"
    rm -rf "$work"
    mkdir -p "$work"
    : > "$log"
    : > "$RUN_OUT"
    echo "[INFO] $way: simulating in $PROJECT_DIR"

    case "$way" in
        verilator-sv)
            args=(--binary --timing -Wno-fatal -j "$JOBS" --top-module "$TB_TOP" -Mdir "$work" -o sim)
            for d in ${DEFINE_LIST[@]+"${DEFINE_LIST[@]}"}; do args+=("+define+$d"); done
            for i in ${INCDIR_LIST[@]+"${INCDIR_LIST[@]}"}; do args+=("+incdir+$i"); done
            args+=(${SV_FIRST[@]+"${SV_FIRST[@]}"} "${HDL[@]}" "${TB_FILES[@]}")
            if ! step "$log" "$SCRIPT_DIR/run_verilator.sh" "${args[@]}"; then
                record "$way" "$tool" FAIL "build failed"; return 0
            fi
            if ! (cd "$work" && run_step "$PROJECT_DIR/$log" ./sim); then
                record "$way" "$tool" FAIL "run ended with an error"; return 0
            fi ;;
        verilator-cpp)
            args=(--cc --exe --build -Wno-fatal -j "$JOBS" --top-module "$TOP" -Mdir "$work" -o sim)
            for d in ${DEFINE_LIST[@]+"${DEFINE_LIST[@]}"}; do args+=("+define+$d"); done
            for i in ${INCDIR_LIST[@]+"${INCDIR_LIST[@]}"}; do args+=("+incdir+$i"); done
            args+=("${HDL[@]}" "${CPP_FILES[@]}")
            if ! step "$log" "$SCRIPT_DIR/run_verilator.sh" "${args[@]}"; then
                record "$way" "$tool" FAIL "build failed"; return 0
            fi
            if ! (cd "$work" && run_step "$PROJECT_DIR/$log" ./sim); then
                record "$way" "$tool" FAIL "run ended with an error"; return 0
            fi ;;
        xsim-sv)
            args=(-sv)
            for d in ${DEFINE_LIST[@]+"${DEFINE_LIST[@]}"}; do args+=(-d "$d"); done
            for i in ${INCDIR_LIST[@]+"${INCDIR_LIST[@]}"}; do args+=(-i "$i"); done
            args+=(${SV_FIRST[@]+"${SV_FIRST[@]}"} "${HDL[@]}" "${TB_FILES[@]}")
            # The tools write their own files into the build directory.
            if ! (cd "$work" && step "$PROJECT_DIR/$log" xsim_tool xvlog "${args[@]}") ||
                ! (cd "$work" && step "$PROJECT_DIR/$log" xsim_tool xelab "$TB_TOP" -s sim -timescale 1ns/1ps); then
                record "$way" "$tool" FAIL "build failed"; return 0
            fi
            if ! (cd "$work" && run_step "$PROJECT_DIR/$log" xsim_tool xsim sim -runall); then
                record "$way" "$tool" FAIL "run ended with an error"; return 0
            fi ;;
    esac

    note="$(verdict "$way")"
    if [[ -z "$note" ]]; then
        record "$way" "$tool" PASS ""
    else
        record "$way" "$tool" FAIL "$note"
    fi
}

for way in $ALL_WAYS; do
    case " $WAYS " in
        *" $way "*) run_way "$way" ;;
        *) RESULTS="$RESULTS$way|-|NOT TESTED|not selected
" ;;
    esac
done

# ============================================================
# Write Summary
# ============================================================
# Ways, tools and results only. Written to a temporary file and
# moved into place only when it holds no absolute path of this
# machine and no user name (fail closed).

mkdir -p "$REPORT_DIR"
USER_NAME="$(id -un 2>/dev/null || true)"
[[ -n "$USER_NAME" ]] || die "Cannot get the user name (id -un) for the $SUMMARY_NAME check. $SUMMARY is unchanged."
set +f
rm -f -- "$REPORT_DIR/.$SUMMARY_NAME".??????
set -f
SUMMARY_TMP="$(mktemp "$REPORT_DIR/.$SUMMARY_NAME.XXXXXX")"
{
    echo "# Simulation Summary: $(basename -- "$PROJECT_DIR")"
    echo ""
    echo "Generated by \`make sim\` (common/scripts/run_sim.sh): the result of the"
    echo "last run. The full logs reports/sim/<way>.log stay local."
    echo ""
    echo "- Date          : $(date +%Y-%m-%d)"
    echo "- Design top    : $TOP"
    echo "- Testbench top : ${TB_TOP:-(none)}"
    echo "- Defines       :${DEFINE_TEXT:- (none)}"
    echo ""
    echo "| Way | Tool | Result | Note |"
    echo "|---|---|---|---|"
    printf '%s' "$RESULTS" | awk -F'|' '{ print "| " $1 " | " $2 " | " $3 " | " $4 " |" }'
} > "$SUMMARY_TMP"
# The home directory counts only when it is longer than "/".
HOME_DIR="${HOME:-}"
if [[ ${#HOME_DIR} -lt 2 ]]; then
    HOME_DIR="$RTL_ROOT"
fi
st=0
grep -qF -e "$RTL_ROOT" -e "$HOME_DIR" "$SUMMARY_TMP" || st=$?
[[ $st -eq 1 ]] || die "$SUMMARY_NAME not written: it would contain an absolute path. $SUMMARY is unchanged."
st=0
grep -qiwF -- "$USER_NAME" "$SUMMARY_TMP" || st=$?
[[ $st -eq 1 ]] || die "$SUMMARY_NAME not written: it would contain the user name. $SUMMARY is unchanged."
chmod 644 "$SUMMARY_TMP"
mv -f "$SUMMARY_TMP" "$SUMMARY"
SUMMARY_TMP=""

echo "[INFO] Logs   : $PROJECT_DIR/$REPORT_DIR/<way>.log"
echo "[INFO] Summary: $PROJECT_DIR/$SUMMARY"
if [[ $N_FAIL -gt 0 ]]; then
    echo "[ERROR] Simulation FAIL: $N_PASS passed, $N_FAIL failed."
    exit 1
fi
if [[ $N_PASS -eq 0 ]]; then
    echo "[ERROR] Simulation NOT TESTED: no way could run."
    exit 1
fi
echo "[INFO] Simulation PASS: $N_PASS passed, 0 failed."
exit 0
