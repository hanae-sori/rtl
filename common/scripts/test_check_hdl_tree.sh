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
# - workspace src/hdl: <kind>/<name>/v_src/** and
#   <kind>/<name>/vhd_src/**, kind private, import, or ai;
# - projects/<project>/src/hdl: enc/v_src/**, enc/vhd_src/**,
#   instance/v_src/**, instance/vhd_src/**;
# - ip_projects/<ip>/src/hdl: enc/v_src/**, enc/vhd_src/** only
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

unset MAKEFLAGS MAKEOVERRIDES MFLAGS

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
PI="ip_projects/t_ip/src/hdl"

# ============================================================
# Empty Workspace (no src/hdl at all), Skeleton Only
# ============================================================

mkdir -p "$WS/ip_projects/t_empty/docs" "$WS/projects/t_nohdl/src/tb"
echo "doc" > "$WS/ip_projects/t_empty/docs/README.md"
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

for d in "$WH/private/t_ip/v_src/include" "$WH/private/t_ip/vhd_src" \
    "$PS/instance/v_src" "$PS/instance/vhd_src" "$PI"; do
    mkdir -p "$WS/$d"
    : > "$WS/$d/.gitkeep"
done

GOOD="$WH/private/t_ip/v_src/p_top.sv
$WH/private/t_ip/v_src/include/p_defs.svh
$WH/private/t_ip/v_src/deep/a/b/c/p_deep.v
$WH/private/t_ip/vhd_src/p_ent.vhd
$WH/private/t_ip/vhd_src/sub/p_pkg.vhdl
$WH/private/common/v_src/c_sync.sv
$WH/private/common/v_src/include/c_defs.svh
$WH/import/t_ip/v_src/i_mod.v
$WH/import/t_ip/v_src/include/i_defs.vh
$WH/import/t_ip/vhd_src/i_ent.vhd
$WH/ai/t_ip/v_src/a_mod.sv
$WH/ai/t_ip/v_src/include/a_defs.svh
$WH/ai/t_ip/vhd_src/a_ent.vhdl
$WH/ai/t_ip/v_src/sp dir/a b.sv
$WH/ai/common/v_src/a_c.sv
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
$PI/enc/vhd_src/e_ip.vhd"
mk_files "$GOOD"

# Not HDL, or not below a scanned src/hdl: ignored.
IGNORED="$WH/private/t_ip/README.md
$WH/private/t_ip/notes.txt
$WH/top.sv.bak
$WH/private/t_ip/v_src/x.sv.orig
$WH/include/defs.svh.orig
$WH/misc/data.mem
$WH/xsv
src/t_root.sv
src/tb/common/sv/sim_x.sv
src/tb/common/include/sim_x.svh
src/fw/t_ip/drv_x.v
src/app/t_sys/app_x.sv
ip_projects/t_ip/src/tb/t_tb.sv
ip_projects/t_ip/t_root.sv
ip_projects/t_ip/sub/src/hdl/deep_bad.sv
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
mk_file "$WH/private/t_ip/v_src/p_noread.sv"
chmod 000 "$WS/$WH/private/t_ip/v_src/p_noread.sv"

run_chk
expect_rc "correct tree: exit 0" 0
expect_out "correct tree: summary only" "$(summary_line 0)"
expect_no_text "correct tree: no file contents printed" "$TOKEN"

(cd / && "$CHK" >"$RUN" 2>&1); RC=$?
expect_out "run from another directory: same result" "$(summary_line 0)"

make -C "$WS" --no-print-directory check-hdl-tree >"$RUN" 2>&1; RC=$?
expect_rc "make check-hdl-tree on correct tree: exit 0" 0
expect_line "make check-hdl-tree on correct tree: summary" "$(summary_line 0)"

# ============================================================
# Misplaced Files (one at a time)
# ============================================================

# Workspace src/hdl.
misplaced_case "workspace: directly below src/hdl" "$WH/top.sv"
misplaced_case "workspace: directly in a kind" "$WH/private/x.sv"
misplaced_case "workspace: directly in an IP directory" "$WH/private/t_ip/x.sv"
misplaced_case "workspace: directly in common" "$WH/private/common/c.sv"
misplaced_case "workspace: include without v_src" "$WH/private/t_ip/include/x.svh"
misplaced_case "workspace: other directory in an IP directory" "$WH/ai/t_ip/other/x.sv"
misplaced_case "workspace: language directory directly in a kind" "$WH/private/v_src/x.sv"
misplaced_case "workspace: include directly in a kind" "$WH/import/v_src/include/x.svh"
misplaced_case "workspace: enc is not a workspace kind" "$WH/enc/t_ip/v_src/e.sv"
misplaced_case "workspace: instance is not a workspace kind" "$WH/instance/t_ip/v_src/n.v"
misplaced_case "workspace: former kind name review/" "$WH/review/t_ip/v_src/r.sv"
misplaced_case "workspace: src/hdl/include" "$WH/include/x.svh"
misplaced_case "workspace: unnamed directory" "$WH/misc/u.sv"
misplaced_case "workspace: unnamed directory two levels" "$WH/misc/sub/u.sv"
misplaced_case "workspace: kind name in upper case" "$WH/Private/t_ip/v_src/k.sv"
misplaced_case "workspace: language directory in upper case" "$WH/private/t_ip/V_SRC/k.sv"
misplaced_case "workspace: language directory prefix only (v_src_old)" "$WH/private/t_ip/v_src_old/o.sv"
misplaced_case "workspace: .vhd below v_src" "$WH/private/t_ip/v_src/w.vhd"
misplaced_case "workspace: .vhdl below v_src include" "$WH/ai/t_ip/v_src/include/w.vhdl"
misplaced_case "workspace: .sv below vhd_src" "$WH/private/t_ip/vhd_src/w.sv"
misplaced_case "workspace: .v below vhd_src" "$WH/import/t_ip/vhd_src/w.v"
misplaced_case "workspace: .svh below vhd_src" "$WH/import/t_ip/vhd_src/include/h.svh"
misplaced_case "workspace: .vh directly below src/hdl" "$WH/h.vh"
misplaced_case "workspace: .vhd directly below src/hdl" "$WH/e.vhd"
misplaced_case "workspace: upper-case extension .SV below src/hdl" "$WH/T.SV"
misplaced_case "workspace: upper-case extension .Vhd below v_src" "$WH/private/t_ip/v_src/U.Vhd"
misplaced_case "workspace: upper-case extension .SVH below vhd_src" "$WH/private/t_ip/vhd_src/U.SVH"
misplaced_case "workspace: file name with spaces" "$WH/my dir/a b.sv"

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
misplaced_case "ip project: directly below src/hdl (earlier layout)" "ip_projects/t_leg/src/hdl/leg_top.sv"
misplaced_case "ip project: src/hdl/include (earlier layout)" "ip_projects/t_leg/src/hdl/include/leg.svh"
misplaced_case "ip project: private kind inside a project" "$PI/private/v_src/p.sv"
misplaced_case "ip project: ai kind inside a project" "$PI/ai/v_src/a.sv"
misplaced_case "ip project: .v below enc vhd_src" "$PI/enc/vhd_src/w.v"
misplaced_case "ip project: instance/v_src (no instance in IP projects)" "$PI/instance/v_src/n_mod.v"
misplaced_case "ip project: instance/vhd_src (no instance in IP projects)" "$PI/instance/vhd_src/n_ent.vhd"
misplaced_case "ip project: instance/v_src subdirectory" "$PI/instance/v_src/sub/n_deep.v"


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
mkdir -p "$WS/projects/t_lnksrc" "$WS/ip_projects/t_lnkhdl/src"
ln -s "$TMP/outside/oproj" "$WS/ip_projects/t_lnkproj"
ln -s "$TMP/outside/oproj" "$WS/projects/t_lnksys"
ln -s "$TMP/outside/osrc" "$WS/projects/t_lnksrc/src"
ln -s "$TMP/outside/ohdl" "$WS/ip_projects/t_lnkhdl/src/hdl"
ln -s "$TMP/outside/odir" "$WS/$WH/private/t_lnk"
ln -s "$TMP/outside/odir" "$WS/$PS/instance/lnkdir"
ln -s ../../../private/t_ip/v_src/p_top.sv "$WS/$WH/ai/t_ip/v_src/l_ok.sv"
LINKS="ip_projects/t_lnkproj
projects/t_lnksys
projects/t_lnksrc/src
ip_projects/t_lnkhdl/src/hdl
$WH/private/t_lnk
$PS/instance/lnkdir
$WH/ai/t_ip/v_src/l_ok.sv"
WARN_LINES=()
while IFS= read -r l; do WARN_LINES+=("$(warn_line "$l")"); done <<EOF
$LINKS
EOF

run_chk
expect_lines "links: one warning per link (project, src, src/hdl, directories and HDL file below src/hdl), exit 0" \
    0 "${WARN_LINES[@]}" "$(summary_line 0)"
expect_no_text "links: no file contents printed" "$TOKEN"

# A link with an HDL name in a wrong place is still checked by name.
ln -s private/t_ip/v_src/p_top.sv "$WS/$WH/l_bad.sv"
run_chk
expect_lines "links: misplaced HDL-named link reported by name, exit 1" \
    1 "${WARN_LINES[@]}" "$(warn_line "$WH/l_bad.sv")" "MISPLACED: $WH/l_bad.sv" "$(summary_line 1)"

while IFS= read -r l; do rm -f "$WS/$l"; done <<EOF
$LINKS
$WH/l_bad.sv
EOF
run_chk
expect_out "links removed: summary only" "$(summary_line 0)"

# Linked ip_projects/ and src/ (second workspace): reported, not
# scanned; projects/ is still checked.
WS2="$TMP/ws2"
mkdir -p "$WS2/common/scripts" "$TMP/outside/oip/t_x/src/hdl" "$TMP/outside/osrc2/hdl"
cp "$CHK" "$WS2/common/scripts/"
printf 'dummy %s\n' "$TOKEN" > "$TMP/outside/oip/t_x/src/hdl/bad_ip.sv"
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
ln -s "$TMP/outside/osrc2/hdl" "$WS3/src/hdl"
ln -s "$TMP/outside/over" "$WS3/projects"
"$WS3/common/scripts/check_hdl_tree.sh" >"$RUN" 2>&1; RC=$?
expect_lines "links: linked src/hdl and projects reported and not scanned, exit 0" \
    0 "$(warn_line src/hdl)" "$(warn_line projects)" "$(summary_line 0)"

# ============================================================
# Several Misplaced Files (all trees, sorted)
# ============================================================

# Created in an order different from the sorted one.
BAD="projects/t_sys/src/hdl/zz_glue.v
$WH/private/t_ip/vhd_src/w.sv
ip_projects/t_ab/src/hdl/top.sv
$WH/my dir/a b.sv
$WH/private/v_src/x.sv
projects/t_aa/src/hdl/include/g.vh
$WH/include/defs.svh
$PI/private/v_src/p.sv
$WH/misc/u.sv
$WH/private/t_ip/v_src/w.vhd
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
