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
#                      directory in src/hdl/private/ (of the workspace
#                      or of the main checkout) is accepted.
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
#   SIM_ARG_SRC        enc, plain, or empty (SRC).
#   SIM_ARG_ENC_IPS    Entries <category>/<name> of the encrypted
#                      files (ENC_IPS): a category of the list
#                      (common/scripts/hdl_categories.sh) and a name
#                      as make encryption gives it (NAME: a letter,
#                      then letters, digits, _; no reserved name of
#                      the tree in any letter case).
#   SIM_ARG_ENC_DEFAULT  <category>/<ip_name> when ENC_IPS is empty and
#                      not given on the command line, else empty: the
#                      entry of a private project without ENC_IPS, the
#                      default of make ip (not in a shared project).
# Ways:
#   verilator-sv   Verilator, testbench in Verilog/SystemVerilog
#                  (--binary --timing; top SIM_TOP).
#   verilator-cpp  Verilator, testbench in C++ (--cc --exe
#                  --build; top HDL_TOP; design files only).
#   xsim-sv        Vivado simulator, testbench in
#                  Verilog/SystemVerilog (xvlog, xelab, xsim).
#   xsim-enc       Vivado simulator, testbench in
#                  Verilog/SystemVerilog, the design from the
#                  encrypted files of ENC_IPS (xvlog, xvhdl for
#                  VHDL results, xelab, xsim; see below).
# SIMULATOR, TB and SRC select the ways (SRC=plain: the first three,
# SRC=enc: xsim-enc); without them all four run.
# A way without its inputs or its tool is NOT TESTED when several
# ways are selected, and an error when it is the only one.
# src/tb/common/include/sim.svh, where it exists, is compiled
# first in the three ways with a Verilog/SystemVerilog testbench.
# xsim-enc reads the encrypted files in place, below src/hdl/enc/ of
# the root that private_root.sh names (the main checkout in a linked
# worktree); nothing is copied or linked:
#   - Design files: for each entry, the numbered results
#     u_<name>_<NNN>.<ext> directly in
#     src/hdl/enc/v_src/<category>/<name>/ (.v .sv, to xvlog) and
#     src/hdl/enc/vhd_src/<category>/<name>/ (.vhd .vhdl, to xvhdl),
#     in byte order (the number order), except that the .v and .sv
#     results of an entry come in the order of HDL_FILES where it can
#     be told (enc_order: a package before the files that import it),
#     the rest after them. The entries follow each other in the order
#     of ENC_IPS. Before them xvlog gets the files of HDL_FILES that
#     lie in a common place (src/hdl/<kind>/<lang>/common/ or
#     src/hdl/<kind>/<lang>/<category>/common/: shared code, which
#     make encryption does not encrypt), as the other ways take them,
#     and the top wrapper that make ip generates for a private IP
#     (src/hdl/enc/v_src/<ip_name>_wrapper.v of the project, whose
#     first line is the mark of common/scripts/make_wrapper.sh).
#     Every other file of HDL_FILES (the IP's own plain files, plain
#     files of another IP) is left out and counted.
#   - Include directories: for each entry, its directory in v_src/
#     and its include/, where they exist, first; then the include
#     directories that lie in a common place or a testbench place
#     (the project's src/tb, the workspace src/tb/common/). The
#     others (the IP's own include/) are left out.
#   - The way fails before any tool is checked or runs, and its log
#     names the file, when a symbolic link lies on the way from the
#     root to such a directory or below it, a numbered result is not a
#     regular file, or a file below it with an HDL extension (.v .sv
#     .vh .svh .vhd .vhdl, any letter case; also a header that -i
#     reaches) does not start with a begin_protected line (its first
#     non-blank line). Other files there are not read.
#   - NOT TESTED reasons: a project of the kind ai (by its kind or its
#     place), a shared project (its code is shared code, which stays
#     plain), no Verilog/SystemVerilog testbench, ENC_IPS empty (a
#     private project takes the default of SIM_ARG_ENC_DEFAULT, or
#     says why not), an entry without a numbered result (the output
#     names it, the note only when it is the default), the tool (also
#     xvhdl when a VHDL result exists).
#   - The note of its row says what it used: counts of the encrypted
#     files and their directories, of the generated wrapper (only when
#     it was kept), of the plain shared files, and of the plain files
#     left out; no file name, and no entry but the default.
# Design files must be inside the workspace, testbench files in
# the project's src/tb/ or the workspace src/tb/common/; none may
# be a symbolic link.
# In a linked worktree (git worktree add) a design file or an
# include directory below src/hdl/private/ of the worktree is read
# in place from the same relative path below src/hdl/private/ of the
# main checkout (common/scripts/private_paths.sh, private_root.sh),
# and the run is refused when src/hdl/private/ of the worktree holds
# a file.
# Result of a way: PASS when the build and the run end with exit
# code 0 and the output of the run holds a line that starts with
# "SIM_RESULT: PASS" and none that starts with "SIM_RESULT: FAIL";
# else FAIL. The Vivado simulator ends with exit code 0 after
# $fatal and $stop and goes on after $error and a failed assertion
# (measured with 2023.1; Verilator ends with an error code at each
# of them), so in the two xsim ways a line of the run that starts
# with "Fatal: ", "$stop called", "Error: " or
# "ERROR: Assertion failed" (a concurrent assertion) fails the run
# as well.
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

# Lists are split on white space only, never expanded as patterns;
# names are compared as they are written, whatever shell options the
# environment brings (BASHOPTS).
set -f
shopt -u nocasematch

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
SRC="${SIM_ARG_SRC:-}"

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

# src/hdl/private/: the root that holds it, the ai rule (AI, AI_WHY,
# in_private) and, in a linked worktree, the redirection to the main
# checkout (private_redirect).
source "$SCRIPT_DIR/private_paths.sh"

# ============================================================
# Select Ways
# ============================================================

case "$SIMULATOR" in ""|verilator|xsim) ;; *) die "Invalid SIMULATOR: '$SIMULATOR' (verilator or xsim)" ;; esac
case "$TB" in ""|sv|cpp) ;; *) die "Invalid TB: '$TB' (sv or cpp)" ;; esac
case "$SRC" in ""|enc|plain) ;; *) die "Invalid SRC: '$SRC' (enc or plain)" ;; esac

# Simulator, testbench and sources of a way: <simulator>-<testbench>,
# the plain sources; xsim-enc: xsim, sv, the encrypted files.
ALL_WAYS="verilator-sv verilator-cpp xsim-sv xsim-enc"
WAYS=""
for way in $ALL_WAYS; do
    way_tb="${way#*-}"
    way_src=plain
    if [[ "$way" == xsim-enc ]]; then
        way_tb=sv
        way_src=enc
    fi
    if [[ ( -z "$SIMULATOR" || "$SIMULATOR" == "${way%-*}" ) &&
        ( -z "$TB" || "$TB" == "$way_tb" ) && ( -z "$SRC" || "$SRC" == "$way_src" ) ]]; then
        WAYS="$WAYS $way"
    fi
done
set -- $WAYS
if [[ $# -eq 0 ]]; then
    hint=""
    if [[ "$SRC" == enc ]]; then
        hint="; the encrypted files run in xsim only"
    fi
    die "SIMULATOR=$SIMULATOR with TB=$TB${SRC:+ and SRC=$SRC} is not supported (xsim runs a Verilog/SystemVerilog testbench$hint)."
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
    if [[ "$f" == *.sv || "$f" == *.v ]] && private_redirect file "$f"; then
        HDL+=("$PRIVATE_ABS")
        continue
    fi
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
    if private_redirect dir "$i"; then
        INCDIR_LIST+=("$PRIVATE_ABS")
        continue
    fi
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

# xsim-enc: the entries of ENC_IPS, and which design files and include
# directories it takes plain (shared code and the testbench places)
# or leaves out. The rules of the names: common/scripts/enc_names.sh
# (enc_entry_check, enc_result_ok), shared with make encryption and
# make ip.
source "$SCRIPT_DIR/enc_names.sh"
ENC_ENTRIES=()
CATEGORIES=""
categories() {
    if [[ -z "$CATEGORIES" ]]; then
        CATEGORIES="$("$SCRIPT_DIR/hdl_categories.sh")" ||
            die "The category list is refused (see above), so ENC_IPS cannot be checked."
    fi
}
for e in ${SIM_ARG_ENC_IPS:-}; do
    categories
    rc=0
    enc_entry_check "$e" "$CATEGORIES" || rc=$?
    case "$rc" in
        0) ;;
        2) die "Invalid ENC_IPS entry: '$e' (not a category of common/scripts/hdl_categories.conf)" ;;
        3) die "Invalid ENC_IPS entry: '$e' (the name is a letter, then letters, digits, _, and no reserved name of the tree)" ;;
        *) die "Invalid ENC_IPS entry: '$e' (use <category>/<name>)" ;;
    esac
    case " ${ENC_ENTRIES[*]-} " in
        *" $e "*) die "ENC_IPS names '$e' twice." ;;
    esac
    ENC_ENTRIES+=("$e")
done
# A private project without ENC_IPS takes the default of make ip,
# <category>/<ip_name> (ENC_DEFAULT; said in the note), when that is an
# entry that make encryption takes; else ENC_NO_DEFAULT says why not.
ENC_DEFAULT=""
ENC_NO_DEFAULT=""
if [[ ${#ENC_ENTRIES[@]} -eq 0 && -n "${SIM_ARG_ENC_DEFAULT:-}" && "$KIND" == private && "$SHARED" != 1 ]]; then
    categories
    if enc_entry_check "$SIM_ARG_ENC_DEFAULT" "$CATEGORIES"; then
        ENC_ENTRIES=("$SIM_ARG_ENC_DEFAULT")
        ENC_DEFAULT="$SIM_ARG_ENC_DEFAULT"
    else
        # Shown with each other character as ? (the note is one row).
        ENC_NO_DEFAULT="ENC_IPS is empty, and the default $(printf '%s' "$SIM_ARG_ENC_DEFAULT" |
            LC_ALL=C tr -c 'A-Za-z0-9_/' '?') is no entry that make encryption takes"
    fi
fi

# common_place <physical path>: true for shared code, a path in or
# below src/hdl/<kind>/<lang>/common/ or
# src/hdl/<kind>/<lang>/<category>/common/ of this workspace or of the
# main checkout.
COMMON_RULE='^(private|import|ai)/(v_src|vhd_src)/([^/]+/)?common(/|$)'
common_place() {
    local r rel
    for r in "$RTL_ROOT" "$PRIVATE_ROOT"; do
        rel="${1#"$r"/src/hdl/}"
        if [[ "$rel" != "$1" && "$rel" =~ $COMMON_RULE ]]; then
            return 0
        fi
    done
    return 1
}
# The top wrapper that make ip generates for a private IP, the
# project's src/hdl/enc/v_src/<ip_name>_wrapper.v whose first line is
# the mark that common/scripts/make_wrapper.sh generated accepts, is
# made from the top information, not a source of the IP: kept.
ENC_WRAPPER="$PROJECT_DIR/src/hdl/enc/v_src/$(basename -- "$PROJECT_DIR")_wrapper.v"
ENC_PLAIN=()
ENC_WRAP=()
ENC_LEFT=0
for f in "${HDL[@]}"; do
    if common_place "$f"; then
        ENC_PLAIN+=("$f")
    elif [[ "$f" == "$ENC_WRAPPER" ]] &&
        bash "$SCRIPT_DIR/make_wrapper.sh" generated "$f" >/dev/null 2>&1; then
        ENC_WRAP+=("$f")
    else
        ENC_LEFT=$((ENC_LEFT+1))
    fi
done
ENC_PLAIN_INC=()
ENC_LEFT_INC=0
for i in ${INCDIR_LIST[@]+"${INCDIR_LIST[@]}"}; do
    keep=0
    if common_place "$i"; then
        keep=1
    fi
    for p in "${TB_PLACES[@]}"; do
        if [[ "$i" == "$p" || "$i" == "$p"/* ]]; then keep=1; fi
    done
    if [[ $keep -eq 1 ]]; then
        ENC_PLAIN_INC+=("$i")
    else
        ENC_LEFT_INC=$((ENC_LEFT_INC+1))
    fi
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
# xsim_check [<tool>]: also checks that tool (xvhdl).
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
    for tool in xvlog "$@" xelab xsim; do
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
    if [[ "$1" == xsim-* ]] && grep -q -e '^Fatal: ' -e '^\$stop called' "$RUN_OUT"; then
        echo "stopped with \$fatal or \$stop"
    elif [[ "$1" == xsim-* ]] && grep -q -e '^Error: ' -e '^ERROR: Assertion failed' "$RUN_OUT"; then
        echo "\$error or a failed assertion"
    elif grep -q '^SIM_RESULT: FAIL' "$RUN_OUT"; then
        echo "SIM_RESULT: FAIL line"
    elif ! grep -q '^SIM_RESULT: PASS' "$RUN_OUT"; then
        echo "no SIM_RESULT: PASS line"
    fi
}

# enc_scan: the encrypted files of xsim-enc (see the head of this
# file). Sets ENC_V and ENC_VHD (design files), ENC_INC (include
# directories), ENC_DIRS (directories with a numbered result), and
# ENC_NEED (NOT TESTED: an entry without a numbered result; for the
# note) with ENC_NEED_OUT (the same with the entry, for the output) or
# ENC_FAIL (the way stops before the tool runs) with ENC_FAIL_PATH
# (below the root, for the log and the output only). Reads no line of
# a file but the first non-blank one, and prints none.
ENC_BEGIN_LINE='^`(pragma[[:space:]]+)?protect[[:space:]]+begin_protected[[:space:]]*$'
ENC_V=()
ENC_VHD=()
ENC_INC=()
ENC_DIRS=0
ENC_NEED=""
ENC_NEED_OUT=""
ENC_FAIL=""
ENC_FAIL_PATH=""
enc_scan() {
    local e e_cat e_name lang rel dir path part list f base n found first
    for e in "${ENC_ENTRIES[@]}"; do
        e_cat="${e%%/*}"
        e_name="${e#*/}"
        n=0
        for lang in v_src vhd_src; do
            rel="src/hdl/enc/$lang/$e_cat/$e_name"
            path="$PRIVATE_ROOT"
            for part in src hdl enc "$lang" "$e_cat" "$e_name"; do
                path="$path/$part"
                if [[ -L "$path" || ( -e "$path" && ! -d "$path" ) ]]; then
                    ENC_FAIL="a symbolic link or a file on the way to a directory of ENC_IPS"
                    ENC_FAIL_PATH="${path#"$PRIVATE_ROOT"/}"
                    return 0
                fi
            done
            dir="$PRIVATE_ROOT/$rel"
            [[ -d "$dir" ]] || continue
            if ! list="$(find "$dir" -type l -print 2>/dev/null)"; then
                ENC_FAIL="a directory of ENC_IPS cannot be read"
                ENC_FAIL_PATH="$rel"
                return 0
            fi
            if [[ -n "$list" ]]; then
                ENC_FAIL="a symbolic link in a directory of ENC_IPS"
                f="$(printf '%s\n' "$list" | head -n 1)"
                ENC_FAIL_PATH="${f#"$PRIVATE_ROOT"/}"
                return 0
            fi
            # Every file with an HDL extension starts with a
            # begin_protected line.
            if ! list="$(find "$dir" -type f -print 2>/dev/null | LC_ALL=C sort)"; then
                ENC_FAIL="a directory of ENC_IPS cannot be read"
                ENC_FAIL_PATH="$rel"
                return 0
            fi
            while IFS= read -r f; do
                [[ -n "$f" && -f "$f" ]] || continue
                case "$(printf '%s' "${f##*/}" | LC_ALL=C tr 'A-Z' 'a-z')" in
                    *.v|*.sv|*.vh|*.svh|*.vhd|*.vhdl) ;;
                    *) continue ;;
                esac
                first="$(LC_ALL=C awk 'NF { print; exit }' "$f" 2>/dev/null)" || first=""
                if [[ ! "$first" =~ $ENC_BEGIN_LINE ]]; then
                    ENC_FAIL="a file of ENC_IPS is not a protected envelope"
                    ENC_FAIL_PATH="${f#"$PRIVATE_ROOT"/}"
                    return 0
                fi
            done <<< "$list"
            # The numbered results, directly in the directory (a symbolic
            # link among them stopped the way above).
            if ! list="$(find "$dir" -mindepth 1 -maxdepth 1 -print 2>/dev/null | LC_ALL=C sort)"; then
                ENC_FAIL="a directory of ENC_IPS cannot be read"
                ENC_FAIL_PATH="$rel"
                return 0
            fi
            ENC_GOT=()
            while IFS= read -r f; do
                base="${f#"$dir"/}"
                [[ "$base" != "$f" && "$base" != */* ]] && enc_result_ok "$base" "$e_name" "$lang" || continue
                if [[ ! -f "$f" ]]; then
                    ENC_FAIL="a numbered result of ENC_IPS is not a regular file"
                    ENC_FAIL_PATH="$rel/$base"
                    return 0
                fi
                ENC_GOT+=("$f")
                n=$((n+1))
            done <<< "$list"
            if [[ ${#ENC_GOT[@]} -gt 0 ]]; then
                ENC_DIRS=$((ENC_DIRS+1))
                if [[ "$lang" == v_src ]]; then
                    enc_order "$e_cat" "$e_name" "$dir"
                    ENC_V+=("${ENC_GOT[@]}")
                else
                    ENC_VHD+=("${ENC_GOT[@]}")
                fi
            fi
            if [[ "$lang" == v_src ]]; then
                ENC_INC+=("$dir")
                if [[ -d "$dir/include" ]]; then ENC_INC+=("$dir/include"); fi
            fi
        done
        # The note names no entry but the default (the project itself):
        # an entry given on the command line can be the name of an IP
        # that is not uploaded. The output names it.
        if [[ $n -eq 0 && -z "$ENC_NEED" ]]; then
            ENC_NEED_OUT="no numbered result in src/hdl/enc/ for the ENC_IPS entry $e"
            if [[ -n "$ENC_DEFAULT" ]]; then
                ENC_NEED="$ENC_NEED_OUT (the default: the project Makefile names no ENC_IPS)"
                ENC_NEED_OUT=""
            else
                ENC_NEED="an ENC_IPS entry has no numbered result (named in the output)"
            fi
        fi
    done
}

# enc_order <category> <name> <directory of the results>: ENC_GOT, the
# .v and .sv results of an entry in number order, in the order of
# HDL_FILES (a SystemVerilog package before the files that import it),
# the rest after them in number order. The number of a file of
# HDL_FILES is the one make encryption gives it (enc_designs: its place
# among the design files of its IP directory, names only, in the
# checkout the other ways read it from). Number order stays when no
# file of HDL_FILES lies in an IP directory <category>/<name> of the
# kind private or import (an entry made with another NAME=), or when
# the design files there cannot be listed or are not as many as the
# results (results of an earlier state of the IP).
enc_order() {
    local root kind ip="" f rel i ext res g seen out=()
    for f in "${HDL[@]}"; do
        for root in "$RTL_ROOT" "$PRIVATE_ROOT"; do
            for kind in private import; do
                if [[ "$f" == "$root/src/hdl/$kind/v_src/$1/$2/"* ]]; then
                    ip="$root/src/hdl/$kind/v_src/$1/$2"
                    break 3
                fi
            done
        done
    done
    [[ -n "$ip" ]] && enc_designs "$ip" v_src && [[ ${#ENC_DESIGNS[@]} -eq ${#ENC_GOT[@]} ]] || return 0
    for f in "${HDL[@]}" "${ENC_GOT[@]}"; do
        res="$f"
        if [[ "$f" == "$ip/"* ]]; then
            rel="${f#"$ip"/}"
            i=0
            while [[ $i -lt ${#ENC_DESIGNS[@]} && "${ENC_DESIGNS[$i]}" != "$rel" ]]; do i=$((i+1)); done
            ext="$(printf '%s' "${rel##*.}" | LC_ALL=C tr 'A-Z' 'a-z')"
            res="$(printf '%s/u_%s_%03d.%s' "$3" "$2" $((i+1)) "$ext")"
        fi
        # Only results of the entry, each once.
        seen=0
        for g in "${ENC_GOT[@]}"; do
            if [[ "$g" == "$res" ]]; then seen=1; fi
        done
        for g in ${out[@]+"${out[@]}"}; do
            if [[ "$g" == "$res" ]]; then seen=0; fi
        done
        if [[ $seen -eq 1 ]]; then out+=("$res"); fi
    done
    ENC_GOT=("${out[@]}")
}

# counted <number> <singular> <plural>
counted() {
    if [[ "$1" == 1 ]]; then echo "1 $2"; else echo "$1 $3"; fi
}

run_way() {
    local way="$1" tool="" need="" shown="" log="$REPORT_DIR/$1.log" work="obj_dir/sim_$1" note used=""
    local args=() d i

    case "$way" in
        verilator-sv|xsim-sv)
            if [[ -z "$TB_TOP" ]]; then need="SIM_TOP is not set"
            elif [[ ${#TB_FILES[@]} -eq 0 ]]; then need="SIM_FILES is empty"; fi ;;
        verilator-cpp)
            if [[ ${#CPP_FILES[@]} -eq 0 ]]; then need="SIM_CPP_FILES is empty"; fi ;;
        xsim-enc)
            if [[ -n "$AI" ]]; then need="a project $AI_WHY has no encrypted files"
            elif [[ "$SHARED" == 1 ]]; then need="a shared project holds shared code, which stays plain"
            elif [[ -z "$TB_TOP" ]]; then need="SIM_TOP is not set"
            elif [[ ${#TB_FILES[@]} -eq 0 ]]; then need="SIM_FILES is empty"
            elif [[ ${#ENC_ENTRIES[@]} -eq 0 ]]; then need="${ENC_NO_DEFAULT:-ENC_IPS is empty}"
            else
                enc_scan
                if [[ -z "$ENC_FAIL" ]]; then need="$ENC_NEED"; shown="$ENC_NEED_OUT"; fi
            fi ;;
    esac
    # A fault of the encrypted files fails the way also without the tool.
    if [[ -z "$need" && -z "$ENC_FAIL" ]]; then
        case "$way" in
            verilator-*) verilator_check; tool="$VERILATOR_VERSION" ;;
            xsim-enc)
                if [[ ${#ENC_VHD[@]} -gt 0 ]]; then xsim_check xvhdl; else xsim_check; fi
                tool="$XSIM_VERSION" ;;
            xsim-*)      xsim_check; tool="$XSIM_VERSION" ;;
        esac
        need="$REASON"
    fi
    # shown: the reason as the output gives it, where the note does not
    # (an entry of ENC_IPS).
    if [[ -n "$need" ]]; then
        if [[ $SINGLE -eq 1 ]]; then
            die "$way: ${shown:-$need}."
        fi
        if [[ -n "$shown" ]]; then
            echo "[INFO] $way: $shown."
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
    if [[ "$way" == xsim-enc ]]; then
        if [[ -n "$ENC_FAIL" ]]; then
            echo "STOP: $ENC_FAIL: $ENC_FAIL_PATH${LINKED:+ (main checkout)}" >> "$log"
            echo "[ERROR] $way: $ENC_FAIL: $ENC_FAIL_PATH${LINKED:+ (main checkout)}"
            record "$way" "-" FAIL "$ENC_FAIL (named in the log); nothing was compiled"
            return 0
        fi
        used="${ENC_DEFAULT:+ENC_IPS default $ENC_DEFAULT; }encrypted: $(counted $((${#ENC_V[@]} + ${#ENC_VHD[@]})) file files) of $(counted "$ENC_DIRS" directory directories); "
        if [[ ${#ENC_WRAP[@]} -gt 0 ]]; then
            used="${used}generated wrapper: $(counted ${#ENC_WRAP[@]} file files); "
        fi
        used="${used}plain shared: $(counted ${#ENC_PLAIN[@]} file files); plain left out: $(counted "$ENC_LEFT" file files)"
        echo "[INFO] $way: include directories: ${#ENC_INC[@]} of the encrypted files, ${#ENC_PLAIN_INC[@]} of shared code or the testbench, $ENC_LEFT_INC left out"
    fi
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
        xsim-enc)
            # The include directories of the encrypted files come first:
            # the first directory that holds a header name wins
            # (measured), and the IP's own plain include/ is left out.
            args=(-sv)
            for d in ${DEFINE_LIST[@]+"${DEFINE_LIST[@]}"}; do args+=(-d "$d"); done
            for i in ${ENC_INC[@]+"${ENC_INC[@]}"} ${ENC_PLAIN_INC[@]+"${ENC_PLAIN_INC[@]}"}; do args+=(-i "$i"); done
            args+=(${SV_FIRST[@]+"${SV_FIRST[@]}"} ${ENC_PLAIN[@]+"${ENC_PLAIN[@]}"} ${ENC_WRAP[@]+"${ENC_WRAP[@]}"})
            args+=(${ENC_V[@]+"${ENC_V[@]}"} "${TB_FILES[@]}")
            if ! (cd "$work" && step "$PROJECT_DIR/$log" xsim_tool xvlog "${args[@]}") ||
                { [[ ${#ENC_VHD[@]} -gt 0 ]] &&
                    ! (cd "$work" && step "$PROJECT_DIR/$log" xsim_tool xvhdl "${ENC_VHD[@]}"); } ||
                ! (cd "$work" && step "$PROJECT_DIR/$log" xsim_tool xelab "$TB_TOP" -s sim -timescale 1ns/1ps); then
                record "$way" "$tool" FAIL "build failed; $used"; return 0
            fi
            if ! (cd "$work" && run_step "$PROJECT_DIR/$log" xsim_tool xsim sim -runall); then
                record "$way" "$tool" FAIL "run ended with an error; $used"; return 0
            fi ;;
    esac

    note="$(verdict "$way")"
    if [[ -z "$note" ]]; then
        record "$way" "$tool" PASS "$used"
    else
        record "$way" "$tool" FAIL "$note${used:+; $used}"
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
# machine (the workspace, the main checkout, the home directory) and
# no user name (fail closed).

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
grep -qF -e "$RTL_ROOT" -e "$HOME_DIR" -e "$PRIVATE_ROOT" "$SUMMARY_TMP" || st=$?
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
