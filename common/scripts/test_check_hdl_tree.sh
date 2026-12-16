#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Workspace HDL Source Tree Check Regression Test
# ============================================================
# Usage: make test-hdl-tree
#
# Runs common/scripts/check_hdl_tree.sh (make check-hdl-tree)
# in a temporary copy of the workspace (Makefile, common/) with
# fixture files generated at runtime. The fixtures hold dummy
# text only. The real workspace is never modified.
# Compatible with macOS Bash 3.2.
#
# Scanned trees and the places where HDL is in place:
# - workspace src/hdl: <kind>/v_src/<category>/<ip_name>/**,
#   <kind>/vhd_src/<category>/<ip_name>/**, and the shared code
#   private/v_src/common/** and private/vhd_src/common/** (D8:
#   not below import/ or ai/); kind private, import, or ai;
#   category one of the names in common/scripts/hdl_categories.conf
#   (B1, B2, B4, A6); the shared place of encrypted files
#   enc/v_src/<category>/<name>/** and enc/vhd_src/<category>/<name>/**
#   with <name> as NAME of make encryption takes it (S6);
# - projects/<project>/src/hdl: enc/v_src/**, enc/vhd_src/**,
#   instance/v_src/**, instance/vhd_src/**;
# - ip_projects/<kind>/<category>/<ip>/src/hdl: enc/v_src/**, enc/vhd_src/** only
#   (an IP project has no instance/).
# Everything else below a scanned src/hdl is misplaced, and so is
# a file in the wrong language directory.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tool in make; do
    command -v "$tool" >/dev/null 2>&1 ||
        { echo "[ERROR] $tool not found."; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_hdl_tree_test.XXXXXX")" ||
    { echo "[ERROR] Cannot create a temporary directory."; exit 1; }
cleanup() {
    if [[ -n "$TMP" && -d "$TMP" ]]; then
        chmod -R u+rwX "$TMP" 2>/dev/null
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT

unset MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES

WS="$TMP/ws"
CHK="$WS/common/scripts/check_hdl_tree.sh"
RUN="$TMP/run.txt"
MSG="$TMP/msg.txt"
# Written into every fixture file; must never be printed.
TOKEN="hdl_tree_content_token_$$_${RANDOM}${RANDOM}"
RC=0
PASS=0
FAIL=0

# ============================================================
# Test Helpers
# ============================================================

report() {
    if [[ "$1" == ok ]]; then
        echo "[PASS] $2"
        PASS=$((PASS+1))
    else
        echo "[FAIL] $2"
        sed 's/^/       | /' "$MSG"
        FAIL=$((FAIL+1))
    fi
}

# run_chk [args]: run the tree check of the temporary
# workspace; output in $RUN, exit code in $RC.
run_chk() { "$CHK" "$@" >"$RUN" 2>&1; RC=$?; }

# msg_run <line>...: failure details plus the last run.
msg_run() {
    { printf '%s\n' "$@"; echo "--- output (exit $RC) ---"; cat "$RUN"; } >"$MSG"
}

# expect_rc <name> <code>
expect_rc() {
    msg_run "expected exit code: $2"
    if [[ "$RC" == "$2" ]]; then report ok "$1"; else report fail "$1"; fi
}

# expect_out <name> <expected output>: whole output, exactly.
expect_out() {
    msg_run "expected output:" "$2"
    if [[ "$(cat "$RUN")" == "$2" ]]; then report ok "$1"; else report fail "$1"; fi
}

# expect_line <name> <line>: exact line present.
expect_line() {
    msg_run "expected line: $2"
    if grep -qxF -- "$2" "$RUN"; then report ok "$1"; else report fail "$1"; fi
}

# expect_no_text <name> <text>
expect_no_text() {
    msg_run "unexpected text: $2"
    if grep -qF -- "$2" "$RUN"; then report fail "$1"; else report ok "$1"; fi
}

expect_eq() {
    printf 'expected: %s\nactual  : %s\n' "$2" "$3" >"$MSG"
    if [[ "$2" == "$3" ]]; then report ok "$1"; else report fail "$1"; fi
}

# mk_file <path relative to WS>: dummy fixture file.
mk_file() {
    mkdir -p "$(dirname "$WS/$1")"
    printf 'dummy fixture text %s\n' "$TOKEN" > "$WS/$1"
}

# mk_files <list>: one dummy fixture file per line.
mk_files() {
    local f
    while IFS= read -r f; do [[ -n "$f" ]] && mk_file "$f"; done <<EOF
$1
EOF
}

summary_line() { printf '[INFO] HDL tree: %s misplaced file(s).' "$1"; }

# misplaced_case <name> <path>: the only misplaced file is
# reported with its exact line, count 1, exit 1.
misplaced_case() {
    mk_file "$2"
    run_chk
    msg_run "expected exit 1 and output:" "MISPLACED: $2" "$(summary_line 1)"
    if [[ "$RC" == 1 && "$(cat "$RUN")" == "MISPLACED: $2"$'\n'"$(summary_line 1)" ]]; then
        report ok "misplaced: $1"
    else
        report fail "misplaced: $1"
    fi
    rm -f "$WS/$2"
}

# ============================================================
# Setup
# ============================================================

echo "[INFO] Temporary workspace: $TMP"

mkdir -p "$WS/projects" "$WS/ip_projects" "$WS/local" "$TMP/outside"
cp "$RTL_ROOT/Makefile" "$WS/"
cp -R "$RTL_ROOT/common" "$WS/"

if [[ ! -f "$CHK" ]]; then
    echo "[FAIL] common/scripts/check_hdl_tree.sh not found"
    echo
    echo "HDL Tree Check Test: 0 passed, 1 failed"
    exit 1
fi

# Workspace src/hdl, a system project, an IP project.
WH="src/hdl"
PS="projects/t_sys/src/hdl"
PI="ip_projects/private/peripheral/t_ip/src/hdl"

# ============================================================
# Empty Workspace (no src/hdl at all), Skeleton Only
# ============================================================

mkdir -p "$WS/ip_projects/private/cpu/t_empty/docs" "$WS/projects/t_nohdl/src/tb"
echo "doc" > "$WS/ip_projects/private/cpu/t_empty/docs/README.md"
run_chk
expect_rc "no src/hdl: exit 0" 0
expect_out "no src/hdl: summary only" "$(summary_line 0)"

run_chk unexpected_argument
expect_rc "argument rejected: exit 2" 2

# Tracked skeleton of the workspace src/ (requirements L11). R1: no
# src/hdl/private/ (a new clone has none); R3: the check passes.
for f in hdl/import/.gitkeep hdl/ai/.gitkeep fw/.gitkeep \
    app/.gitkeep tb/common/.gitkeep; do
    mkdir -p "$(dirname "$WS/src/$f")"
    : > "$WS/src/$f"
done
expect_eq "fixture: skeleton without src/hdl/private (R1)" "" "$(ls -d "$WS/$WH/private" 2>/dev/null)"
run_chk
expect_rc "src skeleton only, no src/hdl/private: exit 0 (R3)" 0
expect_out "src skeleton only, no src/hdl/private: summary only (R3)" "$(summary_line 0)"
make -C "$WS" --no-print-directory check-hdl-tree >"$RUN" 2>&1; RC=$?
expect_rc "make check-hdl-tree on the skeleton without src/hdl/private: exit 0 (R3)" 0
expect_line "make check-hdl-tree on the skeleton without src/hdl/private: summary (R3)" "$(summary_line 0)"

# A checkout from before R1 still holds src/hdl/private/.gitkeep.
mkdir -p "$WS/$WH/private"
: > "$WS/$WH/private/.gitkeep"
run_chk
expect_rc "earlier skeleton with src/hdl/private/.gitkeep: exit 0" 0
expect_out "earlier skeleton with src/hdl/private/.gitkeep: summary only" "$(summary_line 0)"

# ============================================================
# Correct Tree
# ============================================================

# The .gitkeep skeleton that make ip creates for each kind (A2).
for d in "$WH/private/v_src/peripheral/t_ip/include" "$WH/private/vhd_src/peripheral/t_ip" \
    "$WH/import/v_src/bus/t_ip/include" "$WH/import/vhd_src/bus/t_ip" \
    "$WH/ai/v_src/cpu/t_ip/include" "$WH/ai/vhd_src/cpu/t_ip" \
    "$PS/instance/v_src" "$PS/instance/vhd_src" "$PI"; do
    mkdir -p "$WS/$d"
    : > "$WS/$d/.gitkeep"
done

# B1, B4, A6: every kind, every category of the list, both
# language directories, headers in <ip_name>/include/,
# subdirectories below <ip_name>/ (also one named like a
# category), and the shared code in private/v_src/common/ and
# private/vhd_src/common/ at any depth (D8).
GOOD="$WH/private/v_src/peripheral/t_ip/p_top.sv
$WH/private/v_src/peripheral/t_ip/include/p_defs.svh
$WH/private/v_src/peripheral/t_ip/deep/a/b/c/p_deep.v
$WH/private/vhd_src/peripheral/t_ip/p_ent.vhd
$WH/private/vhd_src/peripheral/t_ip/sub/p_pkg.vhdl
$WH/private/v_src/cpu/t_core/k_top.sv
$WH/private/v_src/bus/t_xbar/include/x_defs.vh
$WH/private/v_src/mem/t_ram/r_top.v
$WH/private/v_src/common/c_sync.sv
$WH/private/v_src/common/include/c_defs.svh
$WH/private/v_src/common/sub/c_deep.v
$WH/private/vhd_src/common/c_pkg.vhd
$WH/import/v_src/bus/t_ip/i_mod.v
$WH/import/v_src/bus/t_ip/include/i_defs.vh
$WH/import/vhd_src/bus/t_ip/i_ent.vhd
$WH/import/v_src/mem/t_mem/m_top.sv
$WH/import/vhd_src/peripheral/t_uart/u_ent.vhdl
$WH/ai/v_src/cpu/t_ip/a_mod.sv
$WH/ai/v_src/cpu/t_ip/include/a_defs.svh
$WH/ai/vhd_src/mem/t_ip/a_ent.vhdl
$WH/ai/v_src/cpu/t_ip/sp dir/a b.sv
$WH/ai/v_src/cpu/t_ip/other/x.sv
$WH/ai/v_src/cpu/t_ip/bus/y.sv
$WH/private/vhd_src/common/sub/c_deep.vhdl
$PS/enc/v_src/t_top_wrapper.v
$PS/enc/v_src/e_top.sv
$PS/enc/v_src/include/e_defs.svh
$PS/enc/vhd_src/e_ent.vhd
$PS/instance/v_src/s_glue.v
$PS/instance/v_src/sub/s_deep.v
$PS/instance/vhd_src/s_ent.vhd
projects/t_old/src/hdl/instance/v_src/o_glue.v
projects/t_new/src/hdl/enc/vhd_src/n_ent.vhdl
$PI/enc/v_src/t_ip_wrapper.v
$PI/enc/v_src/e_ip.sv
$PI/enc/vhd_src/e_ip.vhd
ip_projects/ai/mem/t_aip/src/hdl/enc/v_src/t_aip_wrapper.v
ip_projects/import/bus/t_imp/src/hdl/enc/vhd_src/e_imp.vhd"
mk_files "$GOOD"

# Not HDL, or not below a scanned src/hdl: ignored.
IGNORED="$WH/private/t_ip/README.md
$WH/private/t_ip/notes.txt
$WH/top.sv.bak
$WH/private/t_ip/v_src/x.sv.orig
$WH/private/v_src/peripheral/t_ip/x.sv.orig
$WH/ai/v_src/dsp/t_ip/README.md
$WH/import/v_src/LICENSE
$WH/include/defs.svh.orig
$WH/misc/data.mem
$WH/xsv
src/t_root.sv
src/tb/common/sv/sim_x.sv
src/tb/common/include/sim_x.svh
src/fw/private/peripheral/t_ip/drv_x.v
src/app/t_sys/app_x.sv
ip_projects/private/peripheral/t_ip/src/tb/t_tb.sv
ip_projects/private/peripheral/t_ip/t_root.sv
ip_projects/private/peripheral/t_ip/sub/src/hdl/deep_bad.sv
ip_projects/t_flat/src/tb/tb_flat.sv
ip_projects/t_flat/flat_root.sv
ip_projects/rtl_common/hdl/rst_x.sv
ip_projects/rtl_common/hdl/include/defs_x.svh
projects/t_sys/src/tb/s_tb.sv
projects/t_sys/t_root.v
projects/t_sys/sub/src/hdl/deep_bad.sv
projects/x_top.sv"
mk_files "$IGNORED"
: > "$WS/$PS/.gitkeep"
mkdir -p "$WS/$WH/private/t_ip/dir.sv" "$WS/$PS/dir.v"
: > "$WS/$WH/private/t_ip/dir.sv/.gitkeep"
: > "$WS/$PS/dir.v/.gitkeep"

# Unreadable file in place: names only, no error.
mk_file "$WH/private/v_src/peripheral/t_ip/p_noread.sv"
chmod 000 "$WS/$WH/private/v_src/peripheral/t_ip/p_noread.sv"

run_chk
expect_rc "correct tree: exit 0" 0
expect_out "correct tree: summary only" "$(summary_line 0)"
expect_no_text "correct tree: no file contents printed" "$TOKEN"

(cd / && "$CHK" >"$RUN" 2>&1); RC=$?
expect_out "run from another directory: same result" "$(summary_line 0)"

make -C "$WS" --no-print-directory check-hdl-tree >"$RUN" 2>&1; RC=$?
expect_rc "make check-hdl-tree on correct tree: exit 0" 0
expect_line "make check-hdl-tree on correct tree: summary" "$(summary_line 0)"

# C7, I8 (part C): common at the place of an IP name below a category
# of the list holds the code shared by the IPs of that category, in
# every kind and both language directories (headers in its include/,
# subdirectories allowed). The files stay for the rest of the test
# (no category mem: the category list rows count the files below mem/).
SHARED_OK="$WH/private/v_src/peripheral/common/s_apb.sv
$WH/private/v_src/peripheral/common/include/s_defs.svh
$WH/private/v_src/cpu/common/sub/s_deep.v
$WH/private/vhd_src/bus/common/s_pkg.vhd
$WH/ai/v_src/peripheral/common/a_apb.sv
$WH/ai/v_src/peripheral/common/include/a_defs.svh
$WH/ai/vhd_src/bus/common/a_pkg.vhdl
$WH/ai/vhd_src/cpu/common/sub/a_ent.vhd
$WH/import/v_src/cpu/common/i_c.v
$WH/import/v_src/cpu/common/include/i_c.vh
$WH/import/vhd_src/peripheral/common/sub/i_c.vhd"
mk_files "$SHARED_OK"
run_chk
expect_rc "category common: <kind>/<lang>/<category>/common/ in place in every kind: exit 0 (C7, I8)" 0
expect_out "category common: <kind>/<lang>/<category>/common/ in place in every kind: summary only (C7, I8)" \
    "$(summary_line 0)"
expect_no_text "category common: no file contents printed" "$TOKEN"
make -C "$WS" --no-print-directory check-hdl-tree >"$RUN" 2>&1; RC=$?
expect_rc "make check-hdl-tree with category common in every kind: exit 0 (C7, I8)" 0

# S6: the shared place of encrypted files (make encryption),
# src/hdl/enc/<lang>/<category>/<name>/: numbered design files
# u_<name>_<NNN>.<extension in lower case> directly in <name>/,
# headers at any depth below it under any name (make encryption
# keeps their names, extension case included), both language
# directories, <name> as NAME of make encryption takes it (a letter,
# then letters, digits, _; common_x is no reserved name). The files
# stay for the rest of the test (no category mem, see above).
ENC_OK="$WH/enc/v_src/peripheral/t_ip/u_t_ip_001.sv
$WH/enc/v_src/peripheral/t_ip/u_t_ip_002.v
$WH/enc/v_src/peripheral/t_ip/include/t_ip_defs.svh
$WH/enc/v_src/peripheral/t_ip/sub/include/t_ip_x.vh
$WH/enc/v_src/peripheral/t_ip/include/T_IP_UP.SVH
$WH/enc/vhd_src/bus/t_ip/u_t_ip_001.vhd
$WH/enc/vhd_src/bus/t_ip/u_t_ip_002.vhdl
$WH/enc/v_src/cpu/Core_2/u_Core_2_001.sv
$WH/enc/v_src/cpu/common_x/u_common_x_999.sv"
mk_files "$ENC_OK"
run_chk
expect_rc "shared encrypted place: src/hdl/enc/<lang>/<category>/<name>/ in place: exit 0 (S6)" 0
expect_out "shared encrypted place: src/hdl/enc/<lang>/<category>/<name>/ in place: summary only (S6)" \
    "$(summary_line 0)"
expect_no_text "shared encrypted place: no file contents printed (S6)" "$TOKEN"

# ============================================================
# Category List (one place, B2)
# ============================================================
# The categories are read from common/scripts/hdl_categories.conf
# (one name per line). Only the copy in the temporary workspace
# is changed.

CATS="$WS/common/scripts/hdl_categories.conf"
cp "$CATS" "$TMP/cats.orig" 2>/dev/null || : > "$TMP/cats.orig"
expect_eq "category list: hdl_categories.conf holds exactly cpu, bus, peripheral, mem (B2)" \
    "$(printf '%s\n' bus cpu mem peripheral)" "$(grep -vE '^[[:space:]]*(#|$)' "$TMP/cats.orig" | LC_ALL=C sort)"

# A scratch category added to the list is accepted (the check reads
# the file); without it the same file is listed.
mk_file "$WH/ai/v_src/dsp/t_ip/d_top.sv"
run_chk
expect_out "category list: dsp not in the list, its file listed" \
    "MISPLACED: $WH/ai/v_src/dsp/t_ip/d_top.sv"$'\n'"$(summary_line 1)"
{ grep '^[a-z]' "$TMP/cats.orig"; echo dsp; } > "$CATS"
run_chk
expect_rc "category list: dsp added to the list, exit 0 (one place, B2)" 0
expect_out "category list: dsp added to the list, summary only (one place, B2)" "$(summary_line 0)"
# A category removed from the list is refused: every file below it
# is listed, nothing else (the dsp fixture is removed first).
rm -f "$WS/$WH/ai/v_src/dsp/t_ip/d_top.sv"
grep -vx 'mem' "$TMP/cats.orig" > "$CATS"
run_chk
MEM_BAD="$(printf '%s\n' "$GOOD" | grep -E "^$WH/[a-z]+/(v_src|vhd_src)/mem/" | LC_ALL=C sort)"
expect_eq "fixture: the correct tree holds files below mem/ of three kinds" "3" \
    "$(printf '%s\n' "$MEM_BAD" | grep -c .)"
# Review CR-011: an IP project below a category that is not in the
# list is listed too (the correct tree holds one, of kind ai).
MEM_BAD_IP="$(printf '%s\n' "$GOOD" | grep -E '^ip_projects/[a-z]+/mem/')"
expect_eq "fixture: the correct tree holds one IP project file below mem/" "1" \
    "$(printf '%s\n' "$MEM_BAD_IP" | grep -c .)"
MEM_BAD="$(printf '%s\n' "$MEM_BAD" "$MEM_BAD_IP" | LC_ALL=C sort)"
expect_rc "category list: mem removed from the list, exit 1 (one place, B2)" 1
expect_eq "category list: mem removed from the list, exactly its files listed, IP projects included (one place, B2, review CR-011)" \
    "$(printf '%s\n' "$MEM_BAD" | sed 's/^/MISPLACED: /')"$'\n'"$(summary_line "$(printf '%s\n' "$MEM_BAD" | grep -c .)")" \
    "$(grep '^MISPLACED: ' "$RUN" | LC_ALL=C sort)"$'\n'"$(grep -v '^MISPLACED: ' "$RUN")"
cp "$TMP/cats.orig" "$CATS"
run_chk
expect_out "category list restored: summary only" "$(summary_line 0)"

# D6: a list that is missing, unreadable, or holds no name stops the
# check with exit 2 and a message naming the file, no MISPLACED line
# and no summary line (CR-B-103). Blank lines are ignored.
# refused_problems <output file> <exit status>: the problems of a run
# that must stop on the list (none: empty output).
refused_problems() {
    [[ "$2" == 2 ]] || echo "exit $2, not 2"
    if grep -q '^MISPLACED:' "$1"; then echo "MISPLACED line printed"; fi
    if grep -qF '[INFO] HDL tree:' "$1"; then echo "summary line printed"; fi
}
# d6_case <name>: the run on the correct tree fails closed.
d6_case() {
    local p
    run_chk
    p="$(refused_problems "$RUN" "$RC")"
    grep -qF 'hdl_categories.conf' "$RUN" || p="$p list file not named"
    msg_run "expected exit 2, the list file named, no MISPLACED line, no summary line" "problems: $p"
    if [[ -z "$p" ]]; then
        report ok "category list $1: exit 2, file named, no MISPLACED line, no summary line (D6)"
    else
        report fail "category list $1: exit 2, file named, no MISPLACED line, no summary line (D6)"
    fi
}
rm -f "$CATS"
d6_case missing
make -C "$WS" --no-print-directory check-hdl-tree >"$RUN" 2>&1; RC=$?
D6P="$(refused_problems "$RUN" "$RC")"
grep -qF 'hdl_categories.conf' "$RUN" || D6P="$D6P list file not named"
msg_run "expected exit 2, the list file named, no MISPLACED line, no summary line" "problems: $D6P"
if [[ -z "$D6P" ]]; then
    report ok "make check-hdl-tree, category list missing: exit 2, file named, no MISPLACED line, no summary line (D6)"
else
    report fail "make check-hdl-tree, category list missing: exit 2, file named, no MISPLACED line, no summary line (D6)"
fi
cp "$TMP/cats.orig" "$CATS"
chmod 000 "$CATS"
if [[ -r "$CATS" ]]; then
    echo "[NOT TESTED] category list unreadable (D6): the file stays readable for this user."
else
    d6_case unreadable
fi
chmod 644 "$CATS"
: > "$CATS"
d6_case "empty file"
printf '\n\n\n' > "$CATS"
d6_case "with blank lines only"
printf '  \n\t\n \t \n' > "$CATS"
d6_case "with white-space-only lines"
# shellcheck disable=SC2046
printf '\n%s\n\n%s\n\n\n%s\n%s\n\n' $(grep '^[a-z]' "$TMP/cats.orig") > "$CATS"
run_chk
expect_rc "category list with blank lines among the names: exit 0 (D6)" 0
expect_out "category list with blank lines among the names: summary only (D6)" "$(summary_line 0)"
# F2: comments are dropped. F4: the file of the former name beside a
# good list stops the check (its names would be ignored).
printf '%s\n' '# a head' 'cpu   # a note' '' '   # indented' 'bus#x' '#' peripheral mem > "$CATS"
run_chk
expect_rc "category list with comments: exit 0 (F2)" 0
expect_out "category list with comments: summary only (F2)" "$(summary_line 0)"
cp "$TMP/cats.orig" "$CATS"
for c in file link; do
    case "$c" in
        file) printf '%s\n' cpu bus peripheral mem dsp > "${CATS%.conf}.txt" ;;
        link) ln -s "$TMP/no_such_file" "${CATS%.conf}.txt" ;;
    esac
    d6_case "good, the former file hdl_categories.txt beside it ($c, F4)"
    expect_eq "  the message names the former file ($c, F4)" yes \
        "$(grep -F '[ERROR]' "$RUN" | grep -qF 'common/scripts/hdl_categories.txt' && echo yes || echo no)"
    rm -f "${CATS%.conf}.txt"
done
run_chk
expect_rc "category list after the former file was removed: exit 0 (F4)" 0
cp "$TMP/cats.orig" "$CATS"

# D9: refused lists. d9_list <file> <case> writes the list file for
# one case; the four valid names come first, the bad line last.
# Every bad line holds the marker qzxv (any letter case), which must
# never appear in the output; a reserved name must not appear quoted.
D9_CASES="link dir cr upper pct star slash space common private import ai src hdl v_src vhd_src include
enc instance rtl_common"
d9_list() {
    local f="$1"
    rm -rf "$f"
    case "$2" in
        link) printf '%s\n' cpu bus peripheral mem qzxv_link >"$TMP/d9_target"
              ln -s "$TMP/d9_target" "$f" ;;
        dir) mkdir "$f"; printf '%s\n' cpu bus peripheral mem >"$f/x" ;;
        cr) printf '%s\n' cpu bus peripheral mem >"$f"; printf 'qzxv_cr\r\n' >>"$f" ;;
        upper) printf '%s\n' cpu bus peripheral mem QZXV_UP >"$f" ;;
        pct) printf '%s\n' cpu bus peripheral mem 'qzxv%pct' >"$f" ;;
        star) printf '%s\n' cpu bus peripheral mem 'qzxv*star' >"$f" ;;
        slash) printf '%s\n' cpu bus peripheral mem 'qzxv/slash' >"$f" ;;
        space) printf '%s\n' cpu bus peripheral mem 'qzxv space' >"$f" ;;
        *) printf '%s\n' cpu bus peripheral mem "$2" >"$f" ;;
    esac
}
# d9_problems <output file> <exit status> <case>: the D9 problems of
# one refused run, none when the output is empty.
d9_problems() {
    [[ "$2" != 0 ]] || echo "exit 0"
    grep -qF 'hdl_categories.conf' "$1" || echo "list file not named"
    if grep -qi 'qzxv' "$1"; then echo "content of the list printed"; fi
    if grep -qF "'$3'" "$1"; then echo "reserved name '$3' printed"; fi
}
# Each case through make check-hdl-tree on the correct tree: exit 2,
# the list file named, no MISPLACED line, no summary line, no content
# of the list.
for c in $D9_CASES; do
    d9_list "$CATS" "$c"
    make -C "$WS" --no-print-directory check-hdl-tree >"$RUN" 2>&1; RC=$?
    D9P="$(d9_problems "$RUN" "$RC" "$c") $(refused_problems "$RUN" "$RC")"
    D9P="${D9P# }"
    msg_run "problems: $D9P"
    if [[ -z "$D9P" ]]; then
        report ok "category list refused ($c): make check-hdl-tree fails closed (exit 2, no MISPLACED or summary line), file named, no content (D9)"
    else
        report fail "category list refused ($c): make check-hdl-tree fails closed (exit 2, no MISPLACED or summary line), file named, no content (D9)"
    fi
done
rm -rf "$CATS"
cp "$TMP/cats.orig" "$CATS"
run_chk
expect_out "category list restored after the D9 cases: summary only" "$(summary_line 0)"

# ============================================================
# Misplaced Files (one at a time)
# ============================================================

# Workspace src/hdl.
misplaced_case "workspace: directly below src/hdl" "$WH/top.sv"
misplaced_case "workspace: directly in a kind" "$WH/private/x.sv"
misplaced_case "workspace: directly in an IP directory of the earlier layout <kind>/<name>/" \
    "$WH/private/t_ip/x.sv"
misplaced_case "workspace: directly in <kind>/common/ (no language directory)" "$WH/private/common/c.sv"
misplaced_case "workspace: include without a language directory" "$WH/private/t_ip/include/x.svh"
misplaced_case "workspace: other directory in an IP directory of the earlier layout" "$WH/ai/t_ip/other/x.sv"
# The earlier layout <kind>/<name>/{v_src,vhd_src}/ (before change B)
# and the earlier place of the shared code (B1, B4, A6).
misplaced_case "workspace: earlier layout <kind>/<name>/v_src/ (A6)" "$WH/private/t_ip/v_src/p_old.sv"
misplaced_case "workspace: earlier layout <kind>/<name>/v_src/include/ (A6)" \
    "$WH/import/t_ip/v_src/include/i_old.vh"
misplaced_case "workspace: earlier layout <kind>/<name>/vhd_src/ (A6)" "$WH/ai/t_ip/vhd_src/a_old.vhd"
misplaced_case "workspace: earlier shared place private/common/v_src/ (B4, A6)" \
    "$WH/private/common/v_src/c_old.sv"
misplaced_case "workspace: earlier shared place private/common/v_src/include/ (B4, A6)" \
    "$WH/private/common/v_src/include/c_old.svh"
# Missing levels below the language directory (A6).
misplaced_case "workspace: file directly in <kind>/v_src/ (A6)" "$WH/private/v_src/x.sv"
misplaced_case "workspace: file directly in <kind>/vhd_src/ (A6)" "$WH/ai/vhd_src/x.vhd"
misplaced_case "workspace: file directly in <kind>/v_src/<category>/ (A6)" "$WH/private/v_src/cpu/x.sv"
misplaced_case "workspace: file directly in <kind>/vhd_src/<category>/ (A6)" "$WH/import/vhd_src/mem/x.vhd"
misplaced_case "workspace: header directly in <kind>/v_src/<category>/ (A6)" "$WH/ai/v_src/bus/h.svh"
misplaced_case "workspace: include at the category position (A6)" "$WH/import/v_src/include/x.svh"
# Categories outside the list (B2, A6).
misplaced_case "workspace: unknown category dsp (A6)" "$WH/ai/v_src/dsp/t_ip/x.sv"
misplaced_case "workspace: unknown category in vhd_src (A6)" "$WH/import/vhd_src/dsp/t_ip/x.vhd"
misplaced_case "workspace: category in upper case CPU (B2)" "$WH/private/v_src/CPU/t_ip/x.sv"
misplaced_case "workspace: category in another letter case Bus (B2)" "$WH/ai/v_src/Bus/t_ip/x.sv"
misplaced_case "workspace: category with a suffix cpux (B2)" "$WH/ai/v_src/cpux/t_ip/x.sv"
misplaced_case "workspace: category prefix periph (B2)" "$WH/import/v_src/periph/t_ip/x.sv"
misplaced_case "workspace: Common in another letter case at the category position (B4)" \
    "$WH/private/v_src/Common/x.sv"
misplaced_case "workspace: category above the language directory" "$WH/private/cpu/v_src/t_ip/x.sv"
misplaced_case "workspace: category at the kind position" "$WH/cpu/v_src/t_ip/x.sv"
misplaced_case "workspace: language directory directly below src/hdl" "$WH/v_src/cpu/t_ip/x.sv"
# S6: src/hdl/enc/ is the shared place of encrypted files (it
# replaces the row that listed it as no workspace kind; its accepted
# places are in the correct tree above). Below it only
# <lang>/<category>/<name>/ is a place, with a category of the list
# and a name that make encryption takes as NAME. Each file below has
# a name that would be in place but for the part that the row tests.
misplaced_case "workspace: file directly below src/hdl/enc/ (S6)" "$WH/enc/u_t_ip_001.sv"
misplaced_case "workspace: file directly in src/hdl/enc/v_src/ (S6)" "$WH/enc/v_src/u_t_ip_001.sv"
misplaced_case "workspace: file directly in src/hdl/enc/<lang>/<category>/ (S6)" "$WH/enc/v_src/cpu/u_t_ip_001.sv"
misplaced_case "workspace: language directory missing below src/hdl/enc/ (S6)" "$WH/enc/cpu/t_ip/u_t_ip_001.sv"
misplaced_case "workspace: enc/<lang>/common/ is not a place (S6)" "$WH/enc/v_src/common/u_t_ip_001.sv"
misplaced_case "workspace: enc/<lang>/common/<name>/ is not a place (S6)" \
    "$WH/enc/vhd_src/common/t_ip/u_t_ip_001.vhd"
misplaced_case "workspace: name common below src/hdl/enc/<lang>/<category>/ (S6)" \
    "$WH/enc/v_src/cpu/common/u_common_001.sv"
misplaced_case "workspace: name Common in another letter case below src/hdl/enc/ (S6)" \
    "$WH/enc/v_src/cpu/Common/u_Common_001.sv"
misplaced_case "workspace: reserved name enc below src/hdl/enc/ (S6)" "$WH/enc/v_src/bus/enc/u_enc_001.v"
misplaced_case "workspace: reserved name rtl_common below src/hdl/enc/ (S6)" \
    "$WH/enc/vhd_src/bus/rtl_common/u_rtl_common_001.vhd"
misplaced_case "workspace: name with a hyphen below src/hdl/enc/ (S6)" "$WH/enc/v_src/cpu/t-ip/u_t-ip_001.sv"
misplaced_case "workspace: name with a leading digit below src/hdl/enc/ (S6)" "$WH/enc/v_src/cpu/9ip/u_9ip_001.sv"
misplaced_case "workspace: name with a leading _ below src/hdl/enc/ (S6)" "$WH/enc/v_src/cpu/_ip/u__ip_001.sv"
misplaced_case "workspace: category outside the list below src/hdl/enc/ (S6)" "$WH/enc/v_src/dsp/t_ip/u_t_ip_001.sv"
misplaced_case "workspace: category in another letter case below src/hdl/enc/ (S6)" \
    "$WH/enc/v_src/CPU/t_ip/u_t_ip_001.sv"
misplaced_case "workspace: .vhd below src/hdl/enc/v_src/ (S6)" "$WH/enc/v_src/cpu/t_ip/u_t_ip_001.vhd"
misplaced_case "workspace: .sv below src/hdl/enc/vhd_src/ (S6)" "$WH/enc/vhd_src/cpu/t_ip/u_t_ip_001.sv"
misplaced_case "workspace: .svh below src/hdl/enc/vhd_src/ (S6)" "$WH/enc/vhd_src/bus/t_ip/include/h.svh"
misplaced_case "workspace: Enc in another letter case is not the shared place (S6)" \
    "$WH/Enc/v_src/cpu/t_ip/u_t_ip_001.sv"
# SR-20002: below <name>/ a design file is in place only under the
# name that make encryption writes, so a plain copy under its own
# name is listed (by name only: the check reads no content and does
# not tell an encrypted file from a plain one).
misplaced_case "workspace: design file under its own name below src/hdl/enc/ (SR-20002)" \
    "$WH/enc/v_src/cpu/t_ip/core.sv"
misplaced_case "workspace: design file under its own name below src/hdl/enc/vhd_src/ (SR-20002)" \
    "$WH/enc/vhd_src/bus/t_ip/core.vhd"
misplaced_case "workspace: numbered design file with an upper case extension below src/hdl/enc/ (SR-20002)" \
    "$WH/enc/v_src/cpu/common_x/u_common_x_001.V"
misplaced_case "workspace: numbered VHDL file with an upper case extension below src/hdl/enc/ (SR-20002)" \
    "$WH/enc/vhd_src/bus/t_ip/u_t_ip_001.VHD"
misplaced_case "workspace: two digits in a numbered name below src/hdl/enc/ (SR-20002)" \
    "$WH/enc/v_src/cpu/t_ip/u_t_ip_01.sv"
misplaced_case "workspace: four digits in a numbered name below src/hdl/enc/ (SR-20002)" \
    "$WH/enc/v_src/cpu/t_ip/u_t_ip_0001.sv"
misplaced_case "workspace: text after the number below src/hdl/enc/ (SR-20002)" \
    "$WH/enc/v_src/cpu/t_ip/u_t_ip_001_x.sv"
misplaced_case "workspace: numbered name of another name below src/hdl/enc/ (SR-20002)" \
    "$WH/enc/v_src/cpu/t_ip/u_other_001.sv"
misplaced_case "workspace: numbered name in another letter case below src/hdl/enc/ (SR-20002)" \
    "$WH/enc/v_src/cpu/Core_2/u_core_2_001.sv"
misplaced_case "workspace: numbered design file in a subdirectory below src/hdl/enc/ (SR-20002)" \
    "$WH/enc/v_src/cpu/t_ip/sub/u_t_ip_001.sv"
# CR-20102: the digits of the number are listed, so a digit of
# another script is no digit there, also in a UTF-8 locale of the
# caller (a range [0-9] can take it there).
U8=""
for l in en_US.UTF-8 en_US.utf8 en_GB.UTF-8 en_GB.utf8; do
    if [[ "$(printf '\331\241' | LC_ALL="$l" wc -m 2>/dev/null | tr -d ' ')" == 1 ]]; then
        U8="$l"
        break
    fi
done
if [[ -n "$U8" ]]; then
    LC_ALL="$U8" misplaced_case \
        "workspace: a digit outside ASCII in the number below src/hdl/enc/, locale $U8 (CR-20102)" \
        "$WH/enc/v_src/cpu/t_ip/u_t_ip_$(printf '\331\241')23.sv"
else
    echo "[NOT TESTED] a digit outside ASCII in the number below src/hdl/enc/ (CR-20102): no UTF-8 locale of en_US or en_GB."
fi
# SR-20102: an exported BASHOPTS with nocasematch does not make the
# letter case of the extension count as equal (bash reads BASHOPTS
# at startup; it is read-only in this shell, so env passes it).
mk_file "$WH/enc/v_src/cpu/t_ip/u_t_ip_001.SV"
env BASHOPTS=nocasematch "$CHK" >"$RUN" 2>&1
RC=$?
msg_run "expected exit 1 and output:" "MISPLACED: $WH/enc/v_src/cpu/t_ip/u_t_ip_001.SV" "$(summary_line 1)"
if [[ "$RC" == 1 && "$(cat "$RUN")" == "MISPLACED: $WH/enc/v_src/cpu/t_ip/u_t_ip_001.SV"$'\n'"$(summary_line 1)" ]]; then
    report ok "misplaced: workspace: upper case extension below src/hdl/enc/ with BASHOPTS=nocasematch exported (SR-20102)"
else
    report fail "misplaced: workspace: upper case extension below src/hdl/enc/ with BASHOPTS=nocasematch exported (SR-20102)"
fi
rm -f "$WS/$WH/enc/v_src/cpu/t_ip/u_t_ip_001.SV"
# CR-20301: an exported SHELLOPTS with noglob does not turn off the
# patterns of the loops over the projects (bash reads SHELLOPTS at
# startup; it is read-only in this shell, so env passes it).
mk_file "$PS/x.v"
env SHELLOPTS=noglob "$CHK" >"$RUN" 2>&1
RC=$?
msg_run "expected exit 1 and output:" "MISPLACED: $PS/x.v" "$(summary_line 1)"
if [[ "$RC" == 1 && "$(cat "$RUN")" == "MISPLACED: $PS/x.v"$'\n'"$(summary_line 1)" ]]; then
    report ok "misplaced: system project HDL directly below src/hdl with SHELLOPTS=noglob exported (CR-20301)"
else
    report fail "misplaced: system project HDL directly below src/hdl with SHELLOPTS=noglob exported (CR-20301)"
fi
rm -f "$WS/$PS/x.v"
# S-2: the top information u_<name>_top.conf that make encryption
# writes beside the results is no HDL file and is not listed.
mk_file "$WH/enc/v_src/cpu/t_ip/u_t_ip_top.conf"
mk_file "$WH/enc/vhd_src/bus/t_ip/u_t_ip_top.conf"
run_chk
expect_rc "workspace: u_<name>_top.conf below src/hdl/enc/<lang>/<category>/<name>/ is not listed: exit 0 (S-2)" 0
expect_out "workspace: u_<name>_top.conf below src/hdl/enc/<lang>/<category>/<name>/ is not listed: summary only (S-2)" \
    "$(summary_line 0)"
rm -f "$WS/$WH/enc/v_src/cpu/t_ip/u_t_ip_top.conf" "$WS/$WH/enc/vhd_src/bus/t_ip/u_t_ip_top.conf"
misplaced_case "workspace: instance is not a workspace kind" "$WH/instance/v_src/cpu/t_ip/n.v"
misplaced_case "workspace: former kind name review/" "$WH/review/v_src/cpu/t_ip/r.sv"
misplaced_case "workspace: src/hdl/include" "$WH/include/x.svh"
misplaced_case "workspace: unnamed directory" "$WH/misc/u.sv"
misplaced_case "workspace: unnamed directory two levels" "$WH/misc/sub/u.sv"
misplaced_case "workspace: kind name in upper case" "$WH/Private/v_src/cpu/t_ip/k.sv"
misplaced_case "workspace: language directory in upper case" "$WH/private/V_SRC/cpu/t_ip/k.sv"
misplaced_case "workspace: language directory prefix only (v_src_old)" "$WH/private/v_src_old/cpu/t_ip/o.sv"
misplaced_case "workspace: .vhd below v_src" "$WH/private/v_src/peripheral/t_ip/w.vhd"
misplaced_case "workspace: .vhdl below v_src include" "$WH/ai/v_src/cpu/t_ip/include/w.vhdl"
misplaced_case "workspace: .sv below vhd_src" "$WH/private/vhd_src/peripheral/t_ip/w.sv"
misplaced_case "workspace: .v below vhd_src" "$WH/import/vhd_src/bus/t_ip/w.v"
misplaced_case "workspace: .svh below vhd_src" "$WH/import/vhd_src/bus/t_ip/include/h.svh"
misplaced_case "workspace: .vhd below v_src/common (A6)" "$WH/private/v_src/common/w.vhd"
misplaced_case "workspace: .sv below vhd_src/common (A6)" "$WH/private/vhd_src/common/w.sv"
# D8 (revises D4): common/ at the category position is in place only
# below private/; below import/ and ai/ every HDL file in common/ is
# listed, in either language (the D4 rows that accepted them are
# replaced by these).
misplaced_case "workspace: ai/v_src/common/ is not a place (D8)" "$WH/ai/v_src/common/a_c.sv"
misplaced_case "workspace: ai/vhd_src/common/sub/ is not a place (D8)" "$WH/ai/vhd_src/common/sub/a_c_pkg.vhdl"
misplaced_case "workspace: import/v_src/common/ is not a place (D8)" "$WH/import/v_src/common/i_c.v"
misplaced_case "workspace: import/v_src/common/include/ is not a place (D8)" "$WH/import/v_src/common/include/i_c.svh"
misplaced_case "workspace: import/vhd_src/common/ is not a place (D8)" "$WH/import/vhd_src/common/i_c_pkg.vhd"
misplaced_case "workspace: .vhd below import/v_src/common (D8)" "$WH/import/v_src/common/w.vhd"
misplaced_case "workspace: .svh below import/vhd_src/common/include (D8)" "$WH/import/vhd_src/common/include/w.svh"
misplaced_case "workspace: .sv below ai/vhd_src/common/sub (D8)" "$WH/ai/vhd_src/common/sub/w.sv"
misplaced_case "workspace: .vhdl below ai/v_src/common/include (D8)" "$WH/ai/v_src/common/include/w.vhdl"
misplaced_case "workspace: Common below import/v_src (D8)" "$WH/import/v_src/Common/x.v"
# C7, I8 (part C): the place of a category is still defined in
# private/ only (the D8 rows above), whatever is in place below
# <category>/common/; common below a category that is not in the list
# is listed in every kind; the language rules hold below
# <category>/common/ too.
misplaced_case "workspace: ai/v_src/common/ still not a place next to ai/v_src/<category>/common/ (C7, I8)" \
    "$WH/ai/v_src/common/include/a_c2.svh"
misplaced_case "workspace: import/vhd_src/common/ still not a place next to import/vhd_src/<category>/common/ (C7, I8)" \
    "$WH/import/vhd_src/common/i_c2.vhd"
misplaced_case "workspace: common below an unknown category, private (C7, I8)" "$WH/private/v_src/dsp/common/x.sv"
misplaced_case "workspace: common below an unknown category, ai (C7, I8)" "$WH/ai/v_src/dsp/common/include/x.svh"
misplaced_case "workspace: common below an unknown category, import vhd_src (C7, I8)" \
    "$WH/import/vhd_src/dsp/common/x.vhd"
misplaced_case "workspace: common below a category in another letter case (C7, I8)" "$WH/ai/v_src/Peripheral/common/x.sv"
misplaced_case "workspace: common directly in the language directory of a kind is not a category common (C7, I8)" \
    "$WH/import/v_src/common/sub/x.v"
misplaced_case "workspace: .vhd below <kind>/v_src/<category>/common (C7, I8)" "$WH/ai/v_src/peripheral/common/w.vhd"
misplaced_case "workspace: .sv below <kind>/vhd_src/<category>/common (C7, I8)" "$WH/private/vhd_src/bus/common/w.sv"
misplaced_case "workspace: .svh below <kind>/vhd_src/<category>/common/include (C7, I8)" \
    "$WH/import/vhd_src/peripheral/common/include/w.svh"
misplaced_case "workspace: common directly below the kind is not a place (C7, I8)" "$WH/ai/common/v_src/peripheral/x.sv"
misplaced_case "workspace: .vh directly below src/hdl" "$WH/h.vh"
misplaced_case "workspace: .vhd directly below src/hdl" "$WH/e.vhd"
misplaced_case "workspace: upper-case extension .SV below src/hdl" "$WH/T.SV"
misplaced_case "workspace: upper-case extension .Vhd below v_src" "$WH/private/v_src/peripheral/t_ip/U.Vhd"
misplaced_case "workspace: upper-case extension .SVH below vhd_src" "$WH/private/vhd_src/peripheral/t_ip/U.SVH"
misplaced_case "workspace: file name with spaces" "$WH/my dir/a b.sv"
misplaced_case "workspace: unknown category with spaces in the names" "$WH/ai/v_src/my cat/t ip/a b.sv"

# System project below projects/.
misplaced_case "project: directly below src/hdl" "$PS/glue.v"
misplaced_case "project: src/hdl/include" "$PS/include/g.vh"
misplaced_case "project: private kind inside a project" "$PS/private/v_src/p.sv"
misplaced_case "project: import kind inside a project" "$PS/import/v_src/i.v"
misplaced_case "project: ai kind inside a project" "$PS/ai/v_src/a.sv"
misplaced_case "project: directly in instance" "$PS/instance/n.v"
misplaced_case "project: directly in enc" "$PS/enc/e.sv"
misplaced_case "project: other directory in enc" "$PS/enc/other/e.sv"
misplaced_case "project: instance in upper case" "$PS/Instance/v_src/n.v"
misplaced_case "project: .vhd below instance v_src" "$PS/instance/v_src/w.vhd"
misplaced_case "project: .sv below enc vhd_src" "$PS/enc/vhd_src/w.sv"
misplaced_case "project: another project" "projects/t_old/src/hdl/top.v"

# IP project, also the earlier layout of an existing IP.
misplaced_case "ip project: directly below src/hdl (earlier layout)" "ip_projects/private/cpu/t_leg/src/hdl/leg_top.sv"
misplaced_case "ip project: src/hdl/include (earlier layout)" "ip_projects/private/cpu/t_leg/src/hdl/include/leg.svh"
# Upload rules R1, I6: the src/hdl of a project of every kind is
# scanned at the new depth.
misplaced_case "ip project of kind ai: directly below src/hdl (upload rules I6)" "ip_projects/ai/mem/t_aip/src/hdl/a_top.sv"
misplaced_case "ip project of kind import: src/hdl/include (upload rules I6)" \
    "ip_projects/import/bus/t_imp/src/hdl/include/i.svh"
misplaced_case "ip project: private kind inside a project" "$PI/private/v_src/p.sv"
misplaced_case "ip project: ai kind inside a project" "$PI/ai/v_src/a.sv"
misplaced_case "ip project: .v below enc vhd_src" "$PI/enc/vhd_src/w.v"
misplaced_case "ip project: instance/v_src (no instance in IP projects)" "$PI/instance/v_src/n_mod.v"
misplaced_case "ip project: instance/vhd_src (no instance in IP projects)" "$PI/instance/vhd_src/n_ent.vhd"
misplaced_case "ip project: instance/v_src subdirectory" "$PI/instance/v_src/sub/n_deep.v"
# Review CR-003 (A5, I6): an IP project left at the old flat place
# ip_projects/<ip>/ (the first level is not a kind): every HDL file
# below its src/hdl is listed, enc/ included, once. Its HDL outside
# src/hdl stays out of the scan (IGNORED above: src/tb/, the root).
misplaced_case "ip project at the old flat place: below src/hdl (A5, review CR-003)" "ip_projects/t_flat/src/hdl/flat_x.sv"
misplaced_case "ip project at the old flat place: enc/v_src (A5, review CR-003)" \
    "ip_projects/t_flat/src/hdl/enc/v_src/t_flat_wrapper.v"
misplaced_case "ip project at the old flat place: deep below src/hdl (A5, review CR-003)" \
    "ip_projects/t_flat/src/hdl/a/b/deep.vhd"
misplaced_case "ip project at the old flat place: header in src/hdl/include (A5, review CR-003)" \
    "ip_projects/t_flat/src/hdl/include/f.svh"
misplaced_case "ip project below a kind name in another letter case (Private/src/hdl, review CR-003)" \
    "ip_projects/Private/src/hdl/p.sv"
misplaced_case "ip project named like a category at the first level (cpu/src/hdl, review CR-003)" \
    "ip_projects/cpu/src/hdl/c.v"
# Review CR-011 (A5, I6): an IP project at the full depth below a first
# level that is not a kind, or below a category that is not in the
# list, is outside R1: its HDL is listed, enc/ included (the place of
# encrypted output and the wrapper in a valid project).
misplaced_case "ip project below a kind name in another letter case: enc/v_src (Private/cpu/<ip>, review CR-011)" \
    "ip_projects/Private/cpu/t_cx/src/hdl/enc/v_src/t_cx_wrapper.v"
misplaced_case "ip project below a first level of an old name: enc/v_src (t_old/cpu/<ip>, review CR-011)" \
    "ip_projects/t_old/cpu/t_oy/src/hdl/enc/v_src/t_oy_wrapper.v"
misplaced_case "ip project below a category not in the list: enc/v_src (private/badcat/<ip>, review CR-011)" \
    "ip_projects/private/badcat/t_bz/src/hdl/enc/v_src/t_bz_wrapper.v"
misplaced_case "ip project below a category in another letter case: enc/vhd_src (ai/CPU/<ip>, review CR-011)" \
    "ip_projects/ai/CPU/t_cu/src/hdl/enc/vhd_src/t_cu.vhd"
misplaced_case "ip project of kind import below a category not in the list: enc/v_src (review CR-011)" \
    "ip_projects/import/badcat/t_ib/src/hdl/enc/v_src/t_ib.sv"
misplaced_case "ip project below a category not in the list: directly below src/hdl (review CR-011)" \
    "ip_projects/private/badcat/t_bz/src/hdl/t_bz_top.sv"
# C1, C7 (part C): the shared project ip_projects/<kind>/<category>/
# common/ is scanned like every IP project (its src/hdl holds no
# HDL outside enc/).
misplaced_case "shared project: directly below its src/hdl (C1, C7)" "ip_projects/ai/peripheral/common/src/hdl/c_top.sv"
misplaced_case "shared project: src/hdl/include (C1, C7)" "ip_projects/private/bus/common/src/hdl/include/c.svh"
misplaced_case "shared project below a category not in the list: enc/v_src (C1, C7)" \
    "ip_projects/import/dsp/common/src/hdl/enc/v_src/c_wrapper.v"
# Boundary: the same enc/ file of a project of a valid kind and
# category stays in place (the correct tree above holds such files).
mk_file "ip_projects/ai/cpu/t_ok/src/hdl/enc/v_src/t_ok_wrapper.v"
run_chk
expect_rc "valid kind and category: enc/v_src in place: exit 0 (review CR-011 boundary)" 0
expect_out "valid kind and category: enc/v_src in place: summary only (review CR-011 boundary)" "$(summary_line 0)"
rm -f "$WS/ip_projects/ai/cpu/t_ok/src/hdl/enc/v_src/t_ok_wrapper.v"


# Unreadable misplaced file: reported by name.
mk_file "$WH/noread.sv"
chmod 000 "$WS/$WH/noread.sv"
run_chk
msg_run "expected exit 1 and the line for the unreadable file"
if [[ "$RC" == 1 && "$(cat "$RUN")" == "MISPLACED: $WH/noread.sv"$'\n'"$(summary_line 1)" ]]; then
    report ok "misplaced: unreadable file reported by name"
else
    report fail "misplaced: unreadable file reported by name"
fi
chmod 644 "$WS/$WH/noread.sv"
rm -f "$WS/$WH/noread.sv"

# Unreadable directory below a scanned src/hdl: environment error.
for d in "$WH/ai" "$PS/instance" "$PI/enc"; do
    chmod 000 "$WS/$d"
    run_chk
    chmod 755 "$WS/$d"
    expect_rc "unreadable directory $d: exit 2" 2
    expect_no_text "unreadable directory $d: no file contents printed" "$TOKEN"
done

# ============================================================
# Symbolic Links (not followed, reported)
# ============================================================

# warn_line <path>: the warning line for a link.
warn_line() { printf '[WARNING] Symbolic link not followed: %s' "$1"; }

# expect_lines <name> <exit code> <line>...: the output holds
# exactly these lines in any order, the summary line (last
# argument) last.
expect_lines() {
    local name="$1" rc="$2" last
    shift 2
    last="${!#}"
    msg_run "expected exit $rc, these lines (any order), summary last:" "$@"
    if [[ "$RC" == "$rc" && "$(tail -n 1 "$RUN")" == "$last" &&
          "$(LC_ALL=C sort "$RUN")" == "$(printf '%s\n' "$@" | LC_ALL=C sort)" ]]; then
        report ok "$name"
    else
        report fail "$name"
    fi
}

# Link targets outside the scanned trees hold misplaced HDL.
mkdir -p "$TMP/outside/odir" "$TMP/outside/oproj/src/hdl" "$TMP/outside/osrc/hdl" \
    "$TMP/outside/ohdl" "$TMP/outside/over/t_x/src/hdl"
for f in odir/x_out.sv oproj/src/hdl/bad_lnk.sv osrc/hdl/bad_src.sv ohdl/bad_hdl.sv \
    over/t_x/src/hdl/bad_ver.sv; do
    printf 'dummy %s\n' "$TOKEN" > "$TMP/outside/$f"
done
mkdir -p "$WS/projects/t_lnksrc" "$WS/ip_projects/private/peripheral/t_lnkhdl/src"
ln -s "$TMP/outside/oproj" "$WS/ip_projects/private/peripheral/t_lnkproj"
ln -s "$TMP/outside/oproj" "$WS/projects/t_lnksys"
ln -s "$TMP/outside/osrc" "$WS/projects/t_lnksrc/src"
ln -s "$TMP/outside/ohdl" "$WS/ip_projects/private/peripheral/t_lnkhdl/src/hdl"
ln -s "$TMP/outside/odir" "$WS/$WH/private/v_src/peripheral/t_lnk"
ln -s "$TMP/outside/odir" "$WS/$PS/instance/lnkdir"
ln -s ../../../../private/v_src/peripheral/t_ip/p_top.sv "$WS/$WH/ai/v_src/cpu/t_ip/l_ok.sv"
LINKS="ip_projects/private/peripheral/t_lnkproj
projects/t_lnksys
projects/t_lnksrc/src
ip_projects/private/peripheral/t_lnkhdl/src/hdl
$WH/private/v_src/peripheral/t_lnk
$PS/instance/lnkdir
$WH/ai/v_src/cpu/t_ip/l_ok.sv"
WARN_LINES=()
while IFS= read -r l; do WARN_LINES+=("$(warn_line "$l")"); done <<EOF
$LINKS
EOF

run_chk
expect_lines "links: one warning per link (project, src, src/hdl, directories and HDL file below src/hdl), exit 0" \
    0 "${WARN_LINES[@]}" "$(summary_line 0)"
expect_no_text "links: no file contents printed" "$TOKEN"

# A link with an HDL name in a wrong place is still checked by name.
ln -s private/v_src/peripheral/t_ip/p_top.sv "$WS/$WH/l_bad.sv"
run_chk
expect_lines "links: misplaced HDL-named link reported by name, exit 1" \
    1 "${WARN_LINES[@]}" "$(warn_line "$WH/l_bad.sv")" "MISPLACED: $WH/l_bad.sv" "$(summary_line 1)"

while IFS= read -r l; do rm -f "$WS/$l"; done <<EOF
$LINKS
$WH/l_bad.sv
EOF
run_chk
expect_out "links removed: summary only" "$(summary_line 0)"

# Review CR-003: at the old flat place, a linked src/ or src/hdl is
# reported and not scanned (the targets hold misplaced HDL).
mkdir -p "$WS/ip_projects/t_flnk" "$WS/ip_projects/t_flnk2/src"
ln -s "$TMP/outside/osrc" "$WS/ip_projects/t_flnk/src"
ln -s "$TMP/outside/ohdl" "$WS/ip_projects/t_flnk2/src/hdl"
run_chk
expect_lines "links: linked src/ and src/hdl of a project at the old flat place reported and not scanned (review CR-003)" \
    0 "$(warn_line ip_projects/t_flnk/src)" "$(warn_line ip_projects/t_flnk2/src/hdl)" "$(summary_line 0)"
expect_no_text "links: flat-place links, no file contents printed" "$TOKEN"
rm -rf "$WS/ip_projects/t_flnk" "$WS/ip_projects/t_flnk2"
run_chk
expect_out "flat-place links removed: summary only" "$(summary_line 0)"

# Linked ip_projects/ and src/ (second workspace): reported, not
# scanned; projects/ is still checked.
WS2="$TMP/ws2"
mkdir -p "$WS2/common/scripts" "$TMP/outside/oip/private/cpu/t_x/src/hdl" "$TMP/outside/osrc2/hdl"
# The check, the list reader (D9), and the category list (B2) form
# the tool.
cp "$CHK" "$WS2/common/scripts/"
cp "$CATS" "$WS/common/scripts/hdl_categories.sh" "$WS2/common/scripts/" 2>/dev/null || :
printf 'dummy %s\n' "$TOKEN" > "$TMP/outside/oip/private/cpu/t_x/src/hdl/bad_ip.sv"
printf 'dummy %s\n' "$TOKEN" > "$TMP/outside/osrc2/hdl/bad_ws.sv"
ln -s "$TMP/outside/oip" "$WS2/ip_projects"
ln -s "$TMP/outside/osrc2" "$WS2/src"
mkdir -p "$WS2/projects/t_p/src/hdl"
printf 'dummy %s\n' "$TOKEN" > "$WS2/projects/t_p/src/hdl/top.sv"
"$WS2/common/scripts/check_hdl_tree.sh" >"$RUN" 2>&1; RC=$?
expect_lines "links: linked ip_projects and src reported and not scanned, projects/ checked" \
    1 "MISPLACED: projects/t_p/src/hdl/top.sv" "$(warn_line ip_projects)" \
    "$(warn_line src)" "$(summary_line 1)"

# Linked src/hdl and projects/ (third workspace).
WS3="$TMP/ws3"
mkdir -p "$WS3/common/scripts" "$WS3/src" "$WS3/ip_projects"
cp "$CHK" "$WS3/common/scripts/"
cp "$CATS" "$WS/common/scripts/hdl_categories.sh" "$WS3/common/scripts/" 2>/dev/null || :
ln -s "$TMP/outside/osrc2/hdl" "$WS3/src/hdl"
ln -s "$TMP/outside/over" "$WS3/projects"
"$WS3/common/scripts/check_hdl_tree.sh" >"$RUN" 2>&1; RC=$?
expect_lines "links: linked src/hdl and projects reported and not scanned, exit 0" \
    0 "$(warn_line src/hdl)" "$(warn_line projects)" "$(summary_line 0)"

# Upload rules R1, I6: a linked kind or category directory below
# ip_projects/ (fourth workspace) is reported and not scanned; a
# misplaced file in a real project of the same workspace is listed.
WS4="$TMP/ws4"
mkdir -p "$WS4/common/scripts" "$WS4/ip_projects/import" "$WS4/ip_projects/private/cpu/t_r/src/hdl" \
    "$TMP/outside/okind/mem/t_k/src/hdl" "$TMP/outside/ocat/t_c/src/hdl"
cp "$CHK" "$WS4/common/scripts/"
cp "$CATS" "$WS/common/scripts/hdl_categories.sh" "$WS4/common/scripts/" 2>/dev/null || :
printf 'dummy %s\n' "$TOKEN" > "$TMP/outside/okind/mem/t_k/src/hdl/bad_kind.sv"
printf 'dummy %s\n' "$TOKEN" > "$TMP/outside/ocat/t_c/src/hdl/bad_cat.sv"
printf 'dummy %s\n' "$TOKEN" > "$WS4/ip_projects/private/cpu/t_r/src/hdl/r.sv"
ln -s "$TMP/outside/okind" "$WS4/ip_projects/ai"
ln -s "$TMP/outside/ocat" "$WS4/ip_projects/import/lnkcat"
"$WS4/common/scripts/check_hdl_tree.sh" >"$RUN" 2>&1; RC=$?
expect_lines "links: linked kind and category directories below ip_projects reported and not scanned (upload rules I6)" \
    1 "MISPLACED: ip_projects/private/cpu/t_r/src/hdl/r.sv" "$(warn_line ip_projects/ai)" \
    "$(warn_line ip_projects/import/lnkcat)" "$(summary_line 1)"
expect_no_text "links: linked kind and category directories, no file contents printed" "$TOKEN"

# ============================================================
# Several Misplaced Files (all trees, sorted)
# ============================================================

# Created in an order different from the sorted one.
BAD="projects/t_sys/src/hdl/zz_glue.v
$WH/private/vhd_src/peripheral/t_ip/w.sv
ip_projects/ai/mem/t_ab/src/hdl/top.sv
$WH/my dir/a b.sv
$WH/private/v_src/x.sv
projects/t_aa/src/hdl/include/g.vh
$WH/include/defs.svh
$PI/private/v_src/p.sv
$WH/misc/u.sv
$WH/private/v_src/peripheral/t_ip/w.vhd
$WH/ai/v_src/dsp/t_ip/u.sv
$WH/import/t_ip/v_src/o.v
$WH/ai/v_src/cpu/c.sv
projects/t_sys/src/hdl/ai/v_src/a.sv
$WH/T.SV"
mk_files "$BAD"
N="$(printf '%s\n' "$BAD" | wc -l | tr -d ' ')"
EXPECTED="$(printf '%s\n' "$BAD" | LC_ALL=C sort | sed 's/^/MISPLACED: /')"$'\n'"$(summary_line "$N")"

(export LC_ALL=C; "$CHK" >"$RUN" 2>&1); RC=$?
expect_rc "several misplaced: exit 1" 1
expect_out "several misplaced: sorted lines and count (LC_ALL=C)" "$EXPECTED"
expect_no_text "several misplaced: no file contents printed" "$TOKEN"

run_chk
expect_rc "several misplaced, default locale: exit 1" 1
expect_eq "several misplaced, default locale: same lines" \
    "$(printf '%s\n' "$EXPECTED" | LC_ALL=C sort)" "$(LC_ALL=C sort "$RUN")"

make -C "$WS" --no-print-directory check-hdl-tree >"$RUN" 2>&1; RC=$?
msg_run "expected a non-zero exit code"
if [[ "$RC" != 0 ]]; then report ok "make check-hdl-tree on misplaced files: fails"
else report fail "make check-hdl-tree on misplaced files: fails"; fi
expect_line "make check-hdl-tree on misplaced files: MISPLACED line" "MISPLACED: $WH/T.SV"
expect_line "make check-hdl-tree on misplaced files: summary" "$(summary_line "$N")"

# ============================================================
# Summary
# ============================================================

echo
echo "HDL Tree Check Test: $PASS passed, $FAIL failed"
if (( FAIL > 0 )); then
    exit 1
fi
