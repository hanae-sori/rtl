#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Workspace Project Generator Regression Test
# ============================================================
# Runs make ip / make project and the shared project make
# rules in a temporary copy of the workspace (Makefile,
# common/, boards/). The workspace src/ skeleton is created at
# runtime; the real src/ is never copied. The real workspace
# is never modified. Vivado is not required. Compatible with
# macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tool in make tree git; do
    command -v "$tool" >/dev/null 2>&1 ||
        { echo "[ERROR] $tool not found."; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_generator_test.XXXXXX")" ||
    { echo "[ERROR] Cannot create a temporary directory."; exit 1; }
cleanup() {
    if [[ -n "$TMP" && -d "$TMP" ]]; then
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT

unset NAME BOARD PART VERSION VIVADO_VERSION MAKEFLAGS MAKEOVERRIDES MFLAGS
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS

WS="$TMP/ws"
OUT="$TMP/out.txt"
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
        sed 's/^/       | /' "$OUT"
        FAIL=$((FAIL+1))
    fi
}

expect_ok() {
    local name="$1"; shift
    if "$@" >"$OUT" 2>&1; then report ok "$name"; else report fail "$name"; fi
}

expect_fail() {
    local name="$1" pattern="$2"; shift 2
    if "$@" >"$OUT" 2>&1; then
        report fail "$name (unexpected success)"
    elif ! grep -qE "$pattern" "$OUT"; then
        report fail "$name (message '$pattern' not found)"
    else
        report ok "$name"
    fi
}

expect_eq() {
    printf 'expected: %s\nactual  : %s\n' "$2" "$3" >"$OUT"
    if [[ "$2" == "$3" ]]; then report ok "$1"; else report fail "$1"; fi
}

# expect_grep <name> <pattern> <file>
expect_grep() {
    if grep -qE "$2" "$3" 2>"$OUT"; then
        report ok "$1"
    else
        { echo "pattern: $2"; echo "file   : $3"; cat "$3"; } >"$OUT" 2>&1
        report fail "$1"
    fi
}

# expect_file <name> <path>
expect_file() {
    echo "missing: $2" >"$OUT"
    if [[ -f "$2" ]]; then report ok "$1"; else report fail "$1"; fi
}

mk() { make -C "$WS" --no-print-directory "$@"; }

lines() { printf '%s\n' "$@"; }

# is_dir <path>: yes for a directory (not a link), else no.
is_dir() { if [[ -d "$1" && ! -L "$1" ]]; then echo yes; else echo no; fi; }

file_list() { (cd "$1" && find . -type f | LC_ALL=C sort); }

expected_list() {
    { (cd "$2/common/templates/$1" && find . -type f); echo ./TREE.md; } | LC_ALL=C sort
}

# tree_checksum <dir>: every path (directories too) and every
# file checksum below <dir>.
tree_checksum() {
    (cd "$1" && find . -print | LC_ALL=C sort && find . -type f -exec cksum {} + | LC_ALL=C sort)
}

# Names of the subdirectories of <dir>, one level.
subdirs() {
    (cd "$1" && find . -mindepth 1 -maxdepth 1 -type d | sed 's|^\./||' | LC_ALL=C sort)
}

# Workspace src/ skeleton of the repository (requirements L11). R1:
# src/hdl/private/ is not part of the repository, so the skeleton
# has no src/hdl/private/.gitkeep and a new clone no src/hdl/private/.
SKELETON="hdl/import/.gitkeep
hdl/ai/.gitkeep
fw/.gitkeep
app/.gitkeep
tb/common/.gitkeep"
mk_skeleton() {
    local f
    while IFS= read -r f; do
        mkdir -p "$(dirname "$1/src/$f")"
        : > "$1/src/$f"
    done <<EOF
$SKELETON
EOF
}

src_files() { file_list "$WS/src"; }

# src_added <earlier src_files>: files added below src/ since.
src_added() {
    printf '%s\n' "$1" > "$TMP/src_before.txt"
    src_files > "$TMP/src_now.txt"
    LC_ALL=C comm -13 "$TMP/src_before.txt" "$TMP/src_now.txt"
}

no_stage_left() {
    [[ -z "$(find "$WS/ip_projects" -mindepth 1 -maxdepth 1 -name '.*')" &&
       -z "$(find "$WS/projects" -mindepth 1 -maxdepth 1 -name '.*')" &&
       -z "$(find "$WS/src" -name '.*' ! -name .gitkeep)" ]]
}

COMPAT_FILES="2019_1.tcl
2023_1.tcl
2025_2.tcl"

# check_layout <label> <ip|project> <project directory>:
# per-project layout of requirements V7 and L8.
check_layout() {
    local label="$1" type="$2" dir="$3" top src hdl
    if [[ "$type" == ip ]]; then
        top="$(lines docs package reports src vivado)"
        src="$(lines drivers hdl tb)"
        hdl=""
    else
        top="$(lines docs reports src vivado)"
        src="$(lines app constraints hdl tb)"
        hdl="$(lines instance instance/v_src instance/vhd_src)"
    fi
    expect_eq "$label top-level directories" "$top" "$(subdirs "$dir")"
    expect_eq "$label src directories" "$src" "$(subdirs "$dir/src")"
    expect_eq "$label src/hdl directories" "$hdl" \
        "$(cd "$dir/src/hdl" && find . -mindepth 1 -type d | sed 's|^\./||' | LC_ALL=C sort)"
    expect_eq "$label src/hdl holds only .gitkeep files" "" \
        "$(cd "$dir/src/hdl" && find . -type f ! -name .gitkeep)"
    expect_eq "$label compat files use the version token" "$COMPAT_FILES" \
        "$(cd "$dir/vivado/compat" && ls -A | LC_ALL=C sort)"
    expect_eq "$label no path holds a dotted version" "" \
        "$(cd "$dir" && find . | grep -E '20[0-9][0-9]\.[0-9]')"
    expect_eq "$label no enc directory" "" "$(find "$dir" -name enc)"
}

# expect_ignored <name> <repository> <yes|no> <path...>: git
# ignores (yes) or does not ignore (no) each untracked path. Any
# other exit status of check-ignore fails the row (VE-005).
expect_ignored() {
    local name="$1" repo="$2" want="$3" p got rc wrong=""
    shift 3
    for p in "$@"; do
        rc=0
        git -C "$repo" check-ignore -q "$p" >/dev/null 2>&1 || rc=$?
        case "$rc" in
            0) got=yes ;;
            1) got=no ;;
            *) wrong="$wrong $p(check-ignore exit $rc)"; continue ;;
        esac
        [[ "$got" == "$want" ]] || wrong="$wrong $p"
    done
    expect_eq "$name" "" "$wrong"
}

# Tracking follows the access definition (DESIGN_RULES Source
# Tree): what may not be read is ignored by git.
# check_sys_tracking <label> <.gitignore>: system project
# .gitignore at projects/t_sys/ below the workspace .gitignore.
check_sys_tracking() {
    local label="$1" repo="$TMP/track_$RANDOM$RANDOM" d=projects/t_sys r=projects/t_sys/src/hdl
    mkdir -p "$repo/$d" && git init -q "$repo"
    cp "$RTL_ROOT/.gitignore" "$repo/.gitignore"
    cp "$2" "$repo/$d/.gitignore"
    expect_ignored "$label tracking: HDL in instance/v_src and instance/vhd_src not ignored" "$repo" no \
        $r/instance/v_src/a.v $r/instance/v_src/b.sv $r/instance/v_src/include/c.vh \
        $r/instance/v_src/include/d.svh $r/instance/vhd_src/e.vhd $r/instance/vhd_src/f.vhdl \
        $r/instance/v_src/sub/g.v $r/instance/vhd_src/sub/h.vhd
    expect_ignored "$label tracking: HDL extensions in any letter case not ignored" "$repo" no \
        $r/instance/v_src/U1.V $r/instance/v_src/U2.SV $r/instance/v_src/include/U3.VH \
        $r/instance/v_src/include/U4.Svh $r/instance/vhd_src/U5.VHD $r/instance/vhd_src/U6.Vhdl
    expect_ignored "$label tracking: .gitkeep in instance/ not ignored" "$repo" no \
        $r/instance/v_src/.gitkeep $r/instance/vhd_src/.gitkeep
    expect_ignored "$label tracking: enc/ ignored (generated)" "$repo" yes \
        $r/enc/v_src/t_top_wrapper.v $r/enc/v_src/t_top.sv $r/enc/vhd_src/t_ent.vhd
    expect_ignored "$label tracking: HDL outside the instance language directories ignored" "$repo" yes \
        $r/glue.v $r/top.sv $r/include/defs.svh $r/private/v_src/p.sv $r/v_src/a.v \
        $r/vhd_src/a.vhd $r/instance/a.v $r/instance/other/a.v $r/import/t_ip/v_src/a.v \
        $r/ai/t_ip/v_src/a.sv $r/review/v_src/a.v $r/Instance/v_src/a.v $r/instance/V_SRC/a.v
    expect_ignored "$label tracking: other files in instance/ ignored" "$repo" yes \
        $r/instance/v_src/notes.txt $r/instance/v_src/a.v.bak $r/instance/v_src/a.sv~ \
        $r/instance/v_src/.a.v.swp $r/instance/v_src/x.key $r/instance/v_src/run.log \
        $r/instance/vhd_src/init.mem $r/instance/v_src/NOTES
    expect_ignored "$label tracking: project files outside src/hdl not ignored" "$repo" no \
        $d/Makefile $d/vivado/config.tcl $d/src/tb/tb.sv $d/src/constraints/top.xdc \
        $d/src/app/main.c $d/docs/SPEC.md $d/reports/lint/SUMMARY.md
    # Tool output directories below instance/ stay ignored (CR-005).
    local t tools=""
    for t in .Xil xsim.dir obj_dir t.sim; do
        mkdir -p "$repo/$r/instance/v_src/$t" "$repo/$r/instance/vhd_src/sub/$t"
        : > "$repo/$r/instance/v_src/$t/x.v"
        : > "$repo/$r/instance/vhd_src/sub/$t/x.vhd"
        tools="$tools $r/instance/v_src/$t/x.v $r/instance/vhd_src/sub/$t/x.vhd"
    done
    # shellcheck disable=SC2086
    expect_ignored "$label tracking: tool directories below instance/ ignored" "$repo" yes $tools
}

# check_ip_tracking <label> <.gitignore>: IP project .gitignore
# at ip_projects/t_ip/ of the one repository, alone and below the
# workspace .gitignore. In the one repository the project
# .gitignore always sits below the workspace .gitignore, which
# alone decides below src/hdl (SR-001): the src/hdl rows run with
# the workspace .gitignore only.
check_ip_tracking() {
    local label="$1" repo mode d=ip_projects/t_ip r=ip_projects/t_ip/src/hdl
    for mode in alone root; do
        repo="$TMP/track_$RANDOM$RANDOM"
        mkdir -p "$repo/$d" && git init -q "$repo"
        [[ "$mode" == root ]] && cp "$RTL_ROOT/.gitignore" "$repo/.gitignore"
        cp "$2" "$repo/$d/.gitignore"
        if [[ "$mode" == root ]]; then
            expect_ignored "$label tracking ($mode): every file below src/hdl ignored" "$repo" yes \
                $r/top.sv $r/sub.v $r/ent.vhd $r/include/defs.svh $r/include/defs.vh $r/NOTES \
                $r/init.mem $r/enc/v_src/t_top_wrapper.v $r/enc/v_src/t_top.sv \
                $r/private/v_src/a.sv $r/import/t_ip/v_src/a.v $r/ai/t_ip/v_src/a.sv \
                $r/instance/v_src/a.v $r/misc/sub/a.sv
        fi
        expect_ignored "$label tracking ($mode): .gitkeep directly in src/hdl not ignored" "$repo" no \
            $r/.gitkeep
        expect_ignored "$label tracking ($mode): project files outside src/hdl not ignored" "$repo" no \
            $d/Makefile $d/vivado/config.tcl $d/src/tb/tb.sv $d/src/drivers/drv.c \
            $d/docs/SPEC.md $d/package/config.tcl
    done
    # git does not enter a directory below an IP project's src/hdl
    # (SR-001), so a .gitkeep there is not tracked.
    expect_ignored "$label tracking (root): .gitkeep below a src/hdl subdirectory ignored" "$repo" yes \
        $r/include/.gitkeep $r/x/.gitkeep $r/enc/v_src/.gitkeep
    expect_ignored "$label tracking (root): generated paths ignored" "$repo" yes \
        $d/vivado/build/2023_1/xc7z020clg484-1/t_ip.xpr $d/reports/lint/lint.log \
        $d/reports/sim/wave.vcd $d/reports/STA/timing.rpt $d/reports/resource/util.rpt
    # The IP lint summary names private code: not tracked (SR-003,
    # option (c)); other report summaries are.
    expect_ignored "$label tracking (root): IP lint summaries ignored" "$repo" yes \
        $d/reports/lint/SUMMARY.md $d/reports/lint/notes.md
    expect_ignored "$label tracking (root): other report summaries and ip_projects/.gitkeep not ignored" \
        "$repo" no $d/reports/sim/SUMMARY.md $d/reports/STA/SUMMARY.md ip_projects/.gitkeep
}

# ignored_names <.gitignore>: plain-name patterns (no wildcard,
# no slash except a trailing one), the names that a generated
# TREE.md leaves out.
ignored_names() {
    sed -e 's/[[:space:]]*$//' -e 's|/$||' "$1" | grep -vE '^(#|!|$)' | grep -vE '[/*?[]'
}

# set_env_version <value>: VIVADO_VERSION in local/env.sh.
set_env_version() {
    sed -i.bak "s/^export VIVADO_VERSION=.*/export VIVADO_VERSION=$1/" "$WS/local/env.sh"
    rm -f "$WS/local/env.sh.bak"
}

write_env() {
    sed -e 's/@ENABLE_VIVADO@/1/' -e 's/@VIVADO_VERSION@/2023.1/' \
        -e 's/@ENABLE_[A-Z_]*@/0/' -e 's/@[A-Z_]*@//' \
        "$1/common/templates/env.sh.example" > "$1/local/env.sh"
}

# ============================================================
# Setup
# ============================================================

echo "[INFO] Temporary workspace: $TMP"

mkdir -p "$WS/ip_projects" "$WS/projects" "$WS/local"
cp "$RTL_ROOT/Makefile" "$WS/"
cp -R "$RTL_ROOT/common" "$RTL_ROOT/boards" "$WS/"
mk_skeleton "$WS"

# Minimal machine configuration for make info.
write_env "$WS"
expect_grep "fixture: local/env.sh sets VIVADO_VERSION=2023.1" \
    '^export VIVADO_VERSION=2023\.1$' "$WS/local/env.sh"
expect_eq "fixture: the skeleton has no src/hdl/private/ (R1)" "" "$(ls -d "$WS/src/hdl/private" 2>/dev/null)"

# The skeleton is the one the branch tracks: every SKELETON path is
# tracked and present, and the branch tracks nothing below
# src/hdl/private/ (R1). Index entries deleted in the work tree do
# not count (the next git add -A removes them). Only the index is
# read, never the directory; only a count is printed.
if git -C "$RTL_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    missing=""
    while IFS= read -r f; do
        if [[ -z "$(git -C "$RTL_ROOT" ls-files -- "src/$f")" || ! -f "$RTL_ROOT/src/$f" ]]; then
            missing="$missing src/$f"
        fi
    done <<EOF
$SKELETON
EOF
    expect_eq "repository: every skeleton path is tracked" "" "$missing"
    # Any letter case, as for the R2 check. No pathspec: the
    # GIT_*_PATHSPECS variables of the caller cannot change the
    # result, and a failed ls-files fails the rows (SR-006). The
    # control row counts src/hdl/import/ the same way.
    pv_rc=0
    git -C "$RTL_ROOT" ls-files -c -z >"$TMP/ls_c.bin" || pv_rc=$?
    git -C "$RTL_ROOT" ls-files -d -z >"$TMP/ls_d.bin" || pv_rc=$?
    # tracked_below <dir>: index entries named <dir> or below it, any
    # letter case, that are not deleted in the work tree (a count).
    tracked_below() {
        local k
        for k in c d; do
            tr '\0' '\n' <"$TMP/ls_$k.bin" | LC_ALL=C grep -i -E "^$1(/|\$)" | LC_ALL=C sort >"$TMP/pv_$k.txt"
        done
        LC_ALL=C comm -23 "$TMP/pv_c.txt" "$TMP/pv_d.txt" | grep -c .
    }
    if [[ "$pv_rc" == 0 ]]; then
        pv_priv="$(tracked_below src/hdl/private)"
        pv_imp="$(tracked_below src/hdl/import)"
    else
        pv_priv="git ls-files failed (exit $pv_rc)"
        pv_imp="$pv_priv"
    fi
    case "$pv_imp" in [1-9]*) pv_ctl=yes ;; *) pv_ctl="no: $pv_imp" ;; esac
    expect_eq "repository: paths the branch tracks below src/hdl/private/, any letter case (count, R1)" "0" \
        "$pv_priv"
    expect_eq "repository: the same count finds the tracked src/hdl/import/ (control, SR-006)" "yes" \
        "$pv_ctl"
else
    echo "[NOT TESTED] Tracked skeleton of the repository: not a git work tree."
fi

# ============================================================
# IP Project
# ============================================================

IP="$WS/ip_projects/t_ip"
SRC0="$(src_files)"
expect_ok "make ip creates project" mk ip NAME=t_ip
expect_eq "ip file list matches template" "$(expected_list ip_project "$WS")" "$(file_list "$IP")"
check_layout "ip" ip "$IP"
expect_grep "ip Makefile name" '^PROJECT_NAME := t_ip$' "$IP/Makefile"
expect_grep "ip Makefile includes ip.mk two levels up" \
    '^include \$\(dir \$\(abspath \$\(lastword \$\(MAKEFILE_LIST\)\)\)\)\.\./\.\./common/make/ip\.mk$' "$IP/Makefile"
expect_grep "ip Makefile HDL_FILES example in the workspace src/hdl/private/<ip>" \
    '^# HDL_FILES .*\$\(RTL_SRC_DIR\)/hdl/private/t_ip/v_src/' "$IP/Makefile"
check_ip_tracking "ip" "$IP/.gitignore"
expect_grep "ip default FPGA part" '^set FPGA_PART xc7z020clg484-1$' "$IP/vivado/config.tcl"
expect_grep "ip default VLNV name" '^set IP_NAME    t_ip$' "$IP/package/config.tcl"
expect_eq "ip no unresolved placeholders" "" "$(grep -rlE '@[A-Z][A-Z_]*@' "$IP")"
mkdir "$TMP/mode_ref"
expect_eq "ip directory mode follows umask" \
    "$(ls -ld "$TMP/mode_ref" | cut -c1-10)" "$(ls -ld "$IP" | cut -c1-10)"

# Workspace source directories of the IP (requirements L5).
expect_eq "ip workspace sources: exactly private/<ip> and fw/<ip>" \
    "$(lines ./fw/t_ip/.gitkeep ./hdl/private/t_ip/v_src/include/.gitkeep \
        ./hdl/private/t_ip/vhd_src/.gitkeep)" "$(src_added "$SRC0")"
expect_eq "ip workspace sources: no import, ai, or app directory" "" \
    "$(ls -d "$WS/src/hdl/import/t_ip" "$WS/src/hdl/ai/t_ip" "$WS/src/app/t_ip" 2>/dev/null)"

expect_ok "make ip with PART" mk ip NAME=t_ip2 PART=xc7a35tcpg236-1
expect_grep "ip custom FPGA part" '^set FPGA_PART xc7a35tcpg236-1$' \
    "$WS/ip_projects/t_ip2/vivado/config.tcl"
expect_file "ip with PART: workspace sources created" "$WS/src/hdl/private/t_ip2/vhd_src/.gitkeep"

BEFORE="$(tree_checksum "$IP")"
SRCB="$(tree_checksum "$WS/src")"
expect_fail "existing project is not overwritten" "already exists" mk ip NAME=t_ip
expect_eq "existing project unchanged" "$BEFORE" "$(tree_checksum "$IP")"
expect_eq "existing project: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"

# An existing project directory stops the command before any
# workspace source directory is created.
mkdir -p "$WS/ip_projects/t_pre/docs"
echo "keep" > "$WS/ip_projects/t_pre/docs/note.md"
SRCB="$(tree_checksum "$WS/src")"
expect_fail "existing project directory stops make ip" "already exists" mk ip NAME=t_pre
expect_eq "stopped make ip creates no workspace source directory" "$SRCB" "$(tree_checksum "$WS/src")"

# Existing source directories: left untouched and reported.
mkdir -p "$WS/src/hdl/private/t_src/v_src/include" "$WS/src/hdl/private/t_src/vhd_src" \
    "$WS/src/fw/t_src"
echo "dummy fixture text" > "$WS/src/hdl/private/t_src/v_src/x.sv"
echo "dummy fixture text" > "$WS/src/fw/t_src/drv.c"
PRIVB="$(tree_checksum "$WS/src/hdl/private/t_src")"
FWB="$(tree_checksum "$WS/src/fw/t_src")"
expect_ok "make ip with existing source directories" mk ip NAME=t_src
cp "$OUT" "$TMP/src_exist.txt"
expect_file "existing source directories: project created" "$WS/ip_projects/t_src/Makefile"
expect_eq "existing src/hdl/private/<ip> untouched" "$PRIVB" "$(tree_checksum "$WS/src/hdl/private/t_src")"
expect_eq "existing src/fw/<ip> untouched" "$FWB" "$(tree_checksum "$WS/src/fw/t_src")"
expect_grep "existing src/hdl/private/<ip> reported" '(exist|untouched).*src/hdl/private/t_src/?$' \
    "$TMP/src_exist.txt"
expect_grep "existing src/fw/<ip> reported" '(exist|untouched).*src/fw/t_src/?$' "$TMP/src_exist.txt"

# Only src/fw/<ip> exists: src/hdl/private/<ip> is created.
mkdir -p "$WS/src/fw/t_part"
echo "dummy fixture text" > "$WS/src/fw/t_part/drv.c"
FWB="$(tree_checksum "$WS/src/fw/t_part")"
SRC1="$(src_files)"
expect_ok "make ip with only src/fw/<ip> existing" mk ip NAME=t_part
expect_eq "missing src/hdl/private/<ip> created, src/fw/<ip> untouched" \
    "$(lines ./hdl/private/t_part/v_src/include/.gitkeep ./hdl/private/t_part/vhd_src/.gitkeep)" \
    "$(src_added "$SRC1")"
expect_eq "src/fw/<ip> with content unchanged" "$FWB" "$(tree_checksum "$WS/src/fw/t_part")"

# Existing src/hdl/private/<ip> without vhd_src/: the directory is
# left untouched as a whole.
mkdir -p "$WS/src/hdl/private/t_half/v_src"
echo "dummy fixture text" > "$WS/src/hdl/private/t_half/v_src/y.sv"
PRIVB="$(tree_checksum "$WS/src/hdl/private/t_half")"
expect_ok "make ip with a partial src/hdl/private/<ip>" mk ip NAME=t_half
expect_eq "partial src/hdl/private/<ip> gets no file" "$PRIVB" \
    "$(tree_checksum "$WS/src/hdl/private/t_half")"
expect_file "partial src/hdl/private/<ip>: src/fw/<ip> created" "$WS/src/fw/t_half/.gitkeep"

# Reserved name common (shared code), in any letter case.
SRCB="$(tree_checksum "$WS/src")"
expect_fail "IP name common rejected" "[Rr]eserved" mk ip NAME=common
expect_fail "IP name Common rejected" "[Rr]eserved" mk ip NAME=Common
expect_fail "IP name COMMON rejected" "[Rr]eserved" mk ip NAME=COMMON
expect_eq "reserved IP names: no project created" "" \
    "$(ls -d "$WS/ip_projects/common" "$WS/ip_projects/Common" "$WS/ip_projects/COMMON" 2>/dev/null)"
expect_eq "reserved IP names: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"
expect_ok "IP name with common as a prefix accepted" mk ip NAME=common_ip
expect_file "IP name common_ip: own source directory" "$WS/src/hdl/private/common_ip/vhd_src/.gitkeep"

# Reserved IP name rtl_common (former place of the shared code,
# never tracked; LD-001), in any letter case. System projects may
# use the name.
IPB="$(tree_checksum "$WS/ip_projects")"
SRCB="$(tree_checksum "$WS/src")"
for n in rtl_common RTL_Common RTL_COMMON; do
    expect_fail "IP name $n rejected" "Reserved IP name: '$n'" mk ip NAME="$n"
done
expect_eq "reserved IP name rtl_common: ip_projects/ unchanged" "$IPB" "$(tree_checksum "$WS/ip_projects")"
expect_eq "reserved IP name rtl_common: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"
expect_ok "IP name with rtl_common as a prefix accepted" mk ip NAME=rtl_common_x
expect_file "IP name rtl_common_x: project created" "$WS/ip_projects/rtl_common_x/Makefile"

SRCB="$(tree_checksum "$WS/src")"
expect_fail "invalid name rejected" "Invalid project name" mk ip NAME=1bad
expect_fail "empty name rejected" "Invalid project name" mk ip
expect_fail "name with a path rejected" "Invalid project name" mk ip NAME=../t_up
expect_fail "invalid part rejected" "Invalid FPGA part" mk ip NAME=t_badpart PART='Bad Part'
expect_eq "rejected projects not created" "" \
    "$(ls -d "$WS/ip_projects/1bad" "$WS/ip_projects/t_badpart" "$WS/t_up" 2>/dev/null)"
expect_eq "rejected projects: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"

# ============================================================
# System Project
# ============================================================

SRCB="$(tree_checksum "$WS/src")"
expect_fail "project requires BOARD" "BOARD is required" mk project NAME=t_sys
expect_fail "unknown board rejected" "Board not found" mk project NAME=t_sys BOARD=nope
expect_eq "rejected system project not created" "" "$(ls -A "$WS/projects")"
expect_eq "rejected system project: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"

# System projects live directly below projects/: the Vivado
# version is only in vivado/build/<ver>/ and vivado/compat/.
SYS="$WS/projects/t_sys"
SRC0="$(src_files)"
expect_ok "make project creates project" mk project NAME=t_sys BOARD=zedboard
expect_eq "project directly below projects/ (no version directory)" "t_sys" "$(subdirs "$WS/projects")"
expect_eq "project file list matches template" "$(expected_list project "$WS")" "$(file_list "$SYS")"
check_layout "project" project "$SYS"
expect_grep "project Makefile name" '^PROJECT_NAME := t_sys$' "$SYS/Makefile"
expect_grep "project Makefile includes project.mk two levels up" \
    '^include \$\(dir \$\(abspath \$\(lastword \$\(MAKEFILE_LIST\)\)\)\)\.\./\.\./common/make/project\.mk$' \
    "$SYS/Makefile"
check_sys_tracking "project" "$SYS/.gitignore"
# Existing system projects of the repository follow the same rules.
for gi in "$RTL_ROOT"/projects/*/.gitignore; do
    [[ -f "$gi" ]] || continue
    check_sys_tracking "existing $(basename "$(dirname "$gi")")" "$gi"
done
expect_grep "project board" '^set BOARD zedboard$' "$SYS/vivado/config.tcl"
expect_grep "project default board mode" '^set BOARD_MODE part$' "$SYS/vivado/config.tcl"
expect_eq "project no unresolved placeholders" "" "$(grep -rlE '@[A-Z][A-Z_]*@' "$SYS")"
expect_eq "no sw or vitis directory" "" "$(find "$SYS" -type d \( -name sw -o -name vitis \))"
expect_eq "project workspace source: exactly src/app/<project>" "./app/t_sys/.gitkeep" \
    "$(src_added "$SRC0")"

# A failed make project leaves nothing behind: no project and
# no workspace source.
echo 'value @UNKNOWN_KEY@' > "$WS/common/templates/project/bad.txt"
PRB="$(tree_checksum "$WS/projects")"
SRCB="$(tree_checksum "$WS/src")"
expect_fail "unresolved placeholder rejected (project)" "Unresolved template placeholders" \
    mk project NAME=t_badp BOARD=zedboard
rm -f "$WS/common/templates/project/bad.txt"
expect_eq "failed make project: projects unchanged" "$PRB" "$(tree_checksum "$WS/projects")"
expect_eq "failed make project: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"

# The Vivado version of local/env.sh does not change where make
# project puts the project, and make project does not check it.
set_env_version 2019.1
expect_ok "make project with VIVADO_VERSION 2019.1" mk project NAME=t_v19 BOARD=zedboard
expect_file "VIVADO_VERSION 2019.1: projects/<project>" "$WS/projects/t_v19/Makefile"
set_env_version 2022.2
expect_ok "make project does not check the Vivado version" mk project NAME=t_v22 BOARD=zedboard
expect_file "VIVADO_VERSION 2022.2: projects/<project>" "$WS/projects/t_v22/Makefile"
set_env_version ""
expect_ok "make project with an empty VIVADO_VERSION" mk project NAME=t_vempty BOARD=zedboard
expect_file "empty VIVADO_VERSION: projects/<project>" "$WS/projects/t_vempty/Makefile"
set_env_version 2023.1
# VERSION is no make project argument: whether it is ignored or
# refused, no version directory appears.
if mk project NAME=t_vx BOARD=zedboard VERSION=2019_1 >"$OUT" 2>&1; then
    echo "[INFO] make project VERSION=2019_1: accepted"
else
    echo "[INFO] make project VERSION=2019_1: refused ($(head -n 1 "$OUT"))"
fi
expect_eq "VERSION=2019_1 creates no version directory" "" \
    "$(cd "$WS/projects" && find . -mindepth 1 -maxdepth 1 -name '20*')"
expect_eq "projects/ holds no version directory" "" \
    "$(cd "$WS/projects" && find . -mindepth 1 -maxdepth 1 -name '20[0-9][0-9][._]*')"
expect_eq "no project file below a version directory" "" \
    "$(find "$WS/projects" -mindepth 3 -maxdepth 3 -name Makefile)"

# Existing system project.
BEFORE="$(tree_checksum "$SYS")"
SRCB="$(tree_checksum "$WS/src")"
expect_fail "existing system project is not overwritten" "already exists" \
    mk project NAME=t_sys BOARD=zedboard
expect_eq "existing system project unchanged" "$BEFORE" "$(tree_checksum "$SYS")"
expect_eq "existing system project: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"

# Existing src/app/<project>: left untouched and reported.
mkdir -p "$WS/src/app/t_app"
echo "dummy fixture text" > "$WS/src/app/t_app/main.c"
APPB="$(tree_checksum "$WS/src/app/t_app")"
expect_ok "make project with an existing src/app/<project>" mk project NAME=t_app BOARD=zedboard
cp "$OUT" "$TMP/app_exist.txt"
expect_file "existing src/app/<project>: project created" "$WS/projects/t_app/Makefile"
expect_eq "existing src/app/<project> untouched" "$APPB" "$(tree_checksum "$WS/src/app/t_app")"
expect_grep "existing src/app/<project> reported" '(exist|untouched).*src/app/t_app/?$' \
    "$TMP/app_exist.txt"

# rtl_common is reserved for IP projects only (LD-001).
expect_ok "system project named rtl_common accepted" mk project NAME=rtl_common BOARD=zedboard
expect_file "system project rtl_common created" "$WS/projects/rtl_common/Makefile"

# ============================================================
# Failure Cleanup
# ============================================================

echo 'value @UNKNOWN_KEY@' > "$WS/common/templates/ip_project/bad.txt"
SRCB="$(tree_checksum "$WS/src")"
expect_fail "unresolved placeholder rejected" "Unresolved template placeholders" mk ip NAME=t_bad
rm -f "$WS/common/templates/ip_project/bad.txt"
expect_eq "failed project not created" "" "$(ls -d "$WS/ip_projects/t_bad" 2>/dev/null)"
expect_eq "failed make ip: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"
expect_ok "no temporary stage directories left" no_stage_left

# ============================================================
# ip_projects/ in the One Repository
# ============================================================
# make ip works whether ip_projects/ is missing or holds only the
# tracked .gitkeep; a failed run leaves ip_projects/ as it was.
# Below the workspace .gitignore every generated IP project file
# is tracked (git add -A, dry run).

# m5_ws <dir> <yes|no>: workspace copy, with ip_projects/.gitkeep
# (yes) or without ip_projects/ (no).
m5_ws() {
    mkdir -p "$1/local"
    cp "$RTL_ROOT/Makefile" "$RTL_ROOT/.gitignore" "$1/"
    cp -R "$RTL_ROOT/common" "$RTL_ROOT/boards" "$1/"
    mk_skeleton "$1"
    write_env "$1"
    if [[ "$2" == yes ]]; then mkdir -p "$1/ip_projects"; : >"$1/ip_projects/.gitkeep"; fi
}
mk_in() { local d="$1"; shift; make -C "$d" --no-print-directory "$@"; }
# dry_adds <dir>: paths that git add -A would add, sorted.
dry_adds() { git -C "$1" add -A -n | sed -n "s/^add '\(.*\)'\$/\1/p" | LC_ALL=C sort; }

WSN="$TMP/ws_noip"
m5_ws "$WSN" no
SRCB="$(tree_checksum "$WSN/src")"
expect_fail "no ip_projects/: invalid name rejected" "Invalid project name" mk_in "$WSN" ip NAME=1bad
expect_fail "no ip_projects/: reserved name rejected" "[Rr]eserved" mk_in "$WSN" ip NAME=common
echo 'value @UNKNOWN_KEY@' > "$WSN/common/templates/ip_project/bad.txt"
expect_fail "no ip_projects/: failed make ip" "Unresolved template placeholders" mk_in "$WSN" ip NAME=t_m5
rm -f "$WSN/common/templates/ip_project/bad.txt"
expect_eq "no ip_projects/: failed runs leave no ip_projects/" "" "$(ls -d "$WSN/ip_projects" 2>/dev/null)"
expect_eq "no ip_projects/: failed runs leave the workspace src unchanged" "$SRCB" \
    "$(tree_checksum "$WSN/src")"
expect_ok "no ip_projects/: make ip" mk_in "$WSN" ip NAME=t_m5
expect_eq "no ip_projects/: created with the project only" "t_m5" "$(ls -A "$WSN/ip_projects")"
expect_eq "no ip_projects/: project file list matches template" \
    "$(expected_list ip_project "$WSN")" "$(file_list "$WSN/ip_projects/t_m5")"

WSK="$TMP/ws_keep"
m5_ws "$WSK" yes
git -C "$WSK" init -q
expect_eq "fixture: git workspace without src/hdl/private/ (R1)" "" "$(ls -d "$WSK/src/hdl/private" 2>/dev/null)"
dry_adds "$WSK" >"$TMP/m5_add0.txt"
expect_ok "fixture: ip_projects/.gitkeep would be tracked" grep -qxF ip_projects/.gitkeep "$TMP/m5_add0.txt"
KEEPB="$(tree_checksum "$WSK/ip_projects")"
SRCB="$(tree_checksum "$WSK/src")"
echo 'value @UNKNOWN_KEY@' > "$WSK/common/templates/ip_project/bad.txt"
expect_fail "only .gitkeep: failed make ip" "Unresolved template placeholders" mk_in "$WSK" ip NAME=t_m5
rm -f "$WSK/common/templates/ip_project/bad.txt"
expect_eq "only .gitkeep: failed make ip leaves ip_projects/ unchanged" "$KEEPB" \
    "$(tree_checksum "$WSK/ip_projects")"
expect_eq "only .gitkeep: failed make ip leaves the workspace src unchanged" "$SRCB" \
    "$(tree_checksum "$WSK/src")"
expect_ok "only .gitkeep: make ip" mk_in "$WSK" ip NAME=t_m5
# R3: make ip creates src/hdl/private/<ip>/ in a workspace that has
# no src/hdl/private/, and git status shows nothing below it.
expect_eq "make ip without src/hdl/private/: v_src/include/ and vhd_src/ created (R3)" "yes yes" \
    "$(is_dir "$WSK/src/hdl/private/t_m5/v_src/include") $(is_dir "$WSK/src/hdl/private/t_m5/vhd_src")"
expect_eq "make ip without src/hdl/private/: git status lists nothing below src/hdl/private/ (R3)" "" \
    "$(git -C "$WSK" status --short --untracked-files=all | grep -F 'src/hdl/private')"
expect_eq "only .gitkeep: .gitkeep kept, project added" "$(lines .gitkeep t_m5)" \
    "$(ls -A "$WSK/ip_projects" | LC_ALL=C sort)"
expect_eq "only .gitkeep: .gitkeep still empty" "0" "$(wc -c <"$WSK/ip_projects/.gitkeep" | tr -d ' ')"
dry_adds "$WSK" >"$TMP/m5_add1.txt"
LC_ALL=C comm -13 "$TMP/m5_add0.txt" "$TMP/m5_add1.txt" >"$TMP/m5_new.txt"
# git does not enter src/hdl/private/ (R1; SR-001 for <ip>/): only
# the src/fw/<ip> skeleton is tracked.
expect_eq "git add -A (dry run): IP workspace sources tracked as skeleton only" \
    "src/fw/t_m5/.gitkeep" \
    "$(grep -v '^ip_projects/' "$TMP/m5_new.txt")"
# The IP project rows compare with the clean copy below.

# A failure after the project is installed leaves nothing behind
# (CR-003): a regular file where the workspace source directory
# of the project must be made.
# fail_clean <label> <dir> <regular file> <make arguments...>
fail_clean() {
    local label="$1" d="$2" f="$3" pb sb
    shift 3
    m5_ws "$d" yes
    mkdir -p "$d/projects"
    rm -rf "${d:?}/$f"
    echo "dummy fixture text" > "$d/$f"
    pb="$(tree_checksum "$d/ip_projects"; tree_checksum "$d/projects")"
    sb="$(tree_checksum "$d/src")"
    expect_fail "$label: make fails" "Cannot create source directory" mk_in "$d" "$@"
    expect_eq "$label: ip_projects/ and projects/ unchanged" "$pb" \
        "$(tree_checksum "$d/ip_projects"; tree_checksum "$d/projects")"
    expect_eq "$label: src/ unchanged" "$sb" "$(tree_checksum "$d/src")"
    expect_eq "$label: no stage directory left" "" \
        "$(find "$d/ip_projects" "$d/projects" "$d/src" -name '.*' ! -name .gitkeep)"
}
fail_clean "src/fw a regular file (make ip)" "$TMP/ws_fwfile" src/fw ip NAME=t_fw
fail_clean "src/hdl/private a regular file (make ip)" "$TMP/ws_pvfile" src/hdl/private ip NAME=t_pv
fail_clean "src/app a regular file (make project)" "$TMP/ws_appfile" src/app \
    project NAME=t_ap BOARD=zedboard

# SR2-010: on a failure after source directories were made, the
# run removes only what it wrote: a directory that meanwhile got
# another file stays (with its parents), with a warning; the other
# directories it made are removed. A mkdir shim lets the first
# source directory of the second kind (src/hdl/private/<ip> or
# src/fw/<ip>) fail, after dropping a file into the directory last
# made of the first kind (as a concurrent run would).
WSR="$TMP/ws_sr10"
m5_ws "$WSR" yes
mkdir -p "$WSR/projects" "$TMP/shim_mkdir"
REAL_MKDIR="$(command -v mkdir)"
cat >"$TMP/shim_mkdir/mkdir" <<EOF
#!/bin/sh
for a in "\$@"; do last="\$a"; done
case "\$last" in
    *src/hdl/private/t_sr|*src/hdl/private/t_sr/*) kind=hdl ;;
    *src/fw/t_sr|*src/fw/t_sr/*) kind=fw ;;
    *) exec "$REAL_MKDIR" "\$@" ;;
esac
first="\$(sed -n 1p "$TMP/sr10_state" 2>/dev/null)"
if [ -n "\$first" ] && [ "\$first" != "\$kind" ]; then
    d="\$(sed -n '\$p' "$TMP/sr10_state")"
    echo "dummy fixture text" >"\$d/late.txt" || exit 1
    echo "\$d/late.txt" >"$TMP/sr10_drop"
    echo "mkdir shim: failing on \$last" >&2
    exit 1
fi
"$REAL_MKDIR" "\$@" || exit \$?
[ -n "\$first" ] || echo "\$kind" >"$TMP/sr10_state"
case "\$last" in /*) echo "\$last" ;; *) echo "\$(pwd)/\$last" ;; esac >>"$TMP/sr10_state"
EOF
chmod +x "$TMP/shim_mkdir/mkdir"
(cd "$WSR" && find src -print | LC_ALL=C sort) >"$TMP/sr10_before.txt"
PB10="$(tree_checksum "$WSR/ip_projects"; tree_checksum "$WSR/projects")"
expect_fail "make ip fails when a source directory cannot be made (SR2-010)" \
    "Cannot create source directory" env PATH="$TMP/shim_mkdir:$PATH" \
    make -C "$WSR" --no-print-directory ip NAME=t_sr
cp "$OUT" "$TMP/sr10_out.txt"
expect_ok "fixture: the shim dropped a file into a directory of the run" test -s "$TMP/sr10_drop"
SR10_DROP="$(cat "$TMP/sr10_drop" 2>/dev/null)"
SR10_REL="${SR10_DROP#"$WSR"/}"
expect_ok "the dropped file survives (SR2-010)" test -f "$SR10_DROP"
# Expected below src/: what was there before, plus the dropped file
# and every directory from it up to the first one that existed
# before (src/hdl/private/ itself does not exist before the run
# since R1).
SR10_KEEP=""
d="$(dirname "$SR10_REL")"
while [[ "$d" == src/* ]] && ! grep -qxF -- "$d" "$TMP/sr10_before.txt"; do
    SR10_KEEP="$SR10_KEEP $d"
    d="$(dirname "$d")"
done
# shellcheck disable=SC2086
expect_eq "only the directories holding the dropped file stay below src/ (SR2-010)" \
    "$({ cat "$TMP/sr10_before.txt"; printf '%s\n' $SR10_KEEP "$SR10_REL"; } | LC_ALL=C sort)" \
    "$(cd "$WSR" && find src -print | LC_ALL=C sort)"
echo "[INFO] SR2-010: file dropped into $(dirname "$SR10_REL")/"
SR10_MADE="$(sed -n '2,$p' "$TMP/sr10_state" 2>/dev/null | sed "s|^$WSR/||")"
SR10_GONE=""
while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    case " $SR10_KEEP " in *" $d "*) ;; *) SR10_GONE="$SR10_GONE $d" ;; esac
done <<EOF
$SR10_MADE
EOF
echo "[INFO] SR2-010: directories made by the run and expected removed:${SR10_GONE:- none}"
expect_ok "fixture: the run made a directory that does not hold the dropped file" test -n "$SR10_GONE"
missing=""
for d in $SR10_KEEP; do
    grep -qE "\[WARNING\] Source directory not removed \(not empty\): (.*/)?$d/\$" "$TMP/sr10_out.txt" ||
        missing="$missing $d"
done
expect_eq "every directory left is named in a warning (SR2-010)" "" "$missing"
expect_eq "no project left behind (SR2-010)" "$PB10" \
    "$(tree_checksum "$WSR/ip_projects"; tree_checksum "$WSR/projects")"

# ============================================================
# Shared Project Make Rules
# ============================================================

pm() { make -C "$1" --no-print-directory "${@:2}"; }

expect_ok "ip make help" pm "$IP" help
pm "$IP" info >"$TMP/ip_info.txt" 2>&1
expect_grep "ip Vivado version value keeps the dot" '^Vivado *: 2023\.1$' "$TMP/ip_info.txt"
expect_grep "ip build dir uses the version token" 'vivado/build/2023_1/xc7z020clg484-1/$' "$TMP/ip_info.txt"
expect_grep "ip project file" 'vivado/build/2023_1/xc7z020clg484-1/t_ip\.xpr$' "$TMP/ip_info.txt"
expect_eq "ip info: no dotted build directory" "" "$(grep -E 'build/20[0-9][0-9]\.' "$TMP/ip_info.txt")"

expect_ok "project make help" pm "$SYS" help
pm "$SYS" info >"$TMP/sys_info.txt" 2>&1
expect_grep "project Vivado version value keeps the dot" '^Vivado *: 2023\.1$' "$TMP/sys_info.txt"
expect_grep "project build dir uses the version token" 'vivado/build/2023_1/zedboard/$' "$TMP/sys_info.txt"
expect_grep "project board part" 'FPGA Part *: xc7z020clg484-1$' "$TMP/sys_info.txt"
expect_grep "project HW export (xsa)" 'vivado/build/2023_1/zedboard/t_sys\.xsa$' "$TMP/sys_info.txt"
expect_grep "project SDK workspace" 'vivado/build/2023_1/zedboard/t_sys\.sdk/$' "$TMP/sys_info.txt"
expect_eq "project info: no dotted build directory" "" \
    "$(grep -E 'build/20[0-9][0-9]\.' "$TMP/sys_info.txt")"

set_env_version 2019.1
pm "$SYS" info >"$TMP/sys_info_2019.txt" 2>&1
expect_grep "2019.1: version value keeps the dot" '^Vivado *: 2019\.1$' "$TMP/sys_info_2019.txt"
expect_grep "2019.1: HW export (hdf) in build/2019_1" 'vivado/build/2019_1/zedboard/t_sys\.hdf$' \
    "$TMP/sys_info_2019.txt"
set_env_version 2025.2
pm "$SYS" info >"$TMP/sys_info_2025.txt" 2>&1
expect_grep "2025.2: version value keeps the dot" '^Vivado *: 2025\.2$' "$TMP/sys_info_2025.txt"
expect_grep "2025.2: HW export (xsa) in build/2025_2" 'vivado/build/2025_2/zedboard/t_sys\.xsa$' \
    "$TMP/sys_info_2025.txt"
pm "$IP" info >"$TMP/ip_info_2025.txt" 2>&1
expect_grep "2025.2: ip build dir uses the version token" 'vivado/build/2025_2/xc7z020clg484-1/$' \
    "$TMP/ip_info_2025.txt"
expect_eq "2019.1 and 2025.2 info: no dotted build directory" "" \
    "$(cat "$TMP/sys_info_2019.txt" "$TMP/sys_info_2025.txt" "$TMP/ip_info_2025.txt" |
        grep -E 'build/20[0-9][0-9]\.')"
set_env_version 2023.1

expect_ok "make -f from another directory (ip)" \
    make -f "$IP/Makefile" -C "$TMP" --no-print-directory help
expect_ok "make -f from another directory (system project)" \
    make -f "$SYS/Makefile" -C "$TMP" --no-print-directory info

# ============================================================
# Templates Without Ignored Files
# ============================================================
# A clean clone has no file that the workspace .gitignore
# ignores (for example local assistant configuration). Copy
# common/ and boards/ without such files and generate both
# project types there.

WSC="$TMP/ws_clean"
mkdir -p "$WSC/ip_projects" "$WSC/projects" "$WSC/local"
cp "$RTL_ROOT/Makefile" "$WSC/"
if git -C "$RTL_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    (cd "$RTL_ROOT" &&
        git -c core.quotepath=off ls-files -c -- common boards | LC_ALL=C sort > "$TMP/ls_c.txt" &&
        git -c core.quotepath=off ls-files -c -i --exclude-standard -- common boards |
            LC_ALL=C sort > "$TMP/ls_ci.txt" &&
        git -c core.quotepath=off ls-files -o -i --exclude-standard -- common boards \
            > "$TMP/ls_oi.txt" &&
        { LC_ALL=C comm -23 "$TMP/ls_c.txt" "$TMP/ls_ci.txt"
          git -c core.quotepath=off ls-files -o --exclude-standard -- common boards; }) |
    while IFS= read -r f; do
        [[ -f "$RTL_ROOT/$f" ]] || continue
        mkdir -p "$WSC/$(dirname "$f")"
        cp -p "$RTL_ROOT/$f" "$WSC/$f"
    done
    LEFT_OUT="$(cat "$TMP/ls_ci.txt" "$TMP/ls_oi.txt" | grep -c .)"
    echo "[INFO] Ignored files left out of the clean copy: $LEFT_OUT"
    present=""
    while IFS= read -r f; do
        [[ -n "$f" && -e "$WSC/$f" ]] && present="$present $f"
    done < <(cat "$TMP/ls_ci.txt" "$TMP/ls_oi.txt")
    expect_eq "clean copy holds no ignored file" "" "$present"
    CLEAN_COPY=yes
else
    echo "[INFO] Not a git work tree: the clean copy is a plain copy."
    cp -R "$RTL_ROOT/common" "$RTL_ROOT/boards" "$WSC/"
    CLEAN_COPY=no
fi
mk_skeleton "$WSC"
write_env "$WSC"
expect_ok "clean copy: make ip" make -C "$WSC" --no-print-directory ip NAME=t_ip
expect_eq "clean copy: ip file list matches its template" \
    "$(expected_list ip_project "$WSC")" "$(file_list "$WSC/ip_projects/t_ip")"

# The IP project made in the full copy (ignored template files
# present): git add -A adds exactly the files of the clean template.
if [[ "$CLEAN_COPY" == yes ]]; then
    expect_eq "git add -A (dry run): generated IP project tracked as the clean template" \
        "$(expected_list ip_project "$WSC" | sed 's|^\./|ip_projects/t_m5/|')" \
        "$(grep '^ip_projects/' "$TMP/m5_new.txt")"
else
    echo "[NOT TESTED] git add -A of the generated IP project: no clean copy (not a git work tree)."
fi
expect_ok "clean copy: make project" make -C "$WSC" --no-print-directory project NAME=t_sys BOARD=zedboard
expect_eq "clean copy: project file list matches its template" \
    "$(expected_list project "$WSC")" "$(file_list "$WSC/projects/t_sys")"

# The generated TREE.md is the same with and without ignored
# template files, and names no ignored file.
expect_eq "ip TREE.md the same with and without ignored template files" \
    "$(cat "$WS/ip_projects/t_ip/TREE.md")" "$(cat "$WSC/ip_projects/t_ip/TREE.md")"
expect_eq "project TREE.md the same with and without ignored template files" \
    "$(cat "$WS/projects/t_sys/TREE.md")" "$(cat "$WSC/projects/t_sys/TREE.md")"
named=""
for pair in "ip_project:ip_projects/t_ip" "project:projects/t_sys"; do
    while IFS= read -r n; do
        [[ -n "$n" ]] || continue
        grep -qF -- "$n" "$WS/${pair#*:}/TREE.md" && named="$named ${pair#*:}:$n"
    done < <(ignored_names "$WS/common/templates/${pair%%:*}/.gitignore")
done
expect_eq "generated TREE.md names no plain-name pattern of its .gitignore" "" "$named"

# ============================================================
# Directory Trees in a Checkout With Ignored Files
# ============================================================
# make tree and the TREE.md of a generated project list only what
# the repository can track: in a checkout with ignored
# directories present the result equals the clean clone (CR-008).
# Outside a git repository a fallback still writes TREE.md.

mkdir -p "$TMP/githome"
tg() {
    env HOME="$TMP/githome" GIT_CONFIG_NOSYSTEM=1 git -c user.name="RTL Test" \
        -c user.email=rtl-test@example.invalid -c init.defaultBranch=main "$@"
}
WST="$TMP/ws_tree"
WTC="$TMP/ws_tree_clone"
m5_ws "$WST" yes
mkdir -p "$WST/projects"
: > "$WST/projects/.gitkeep"
tg -C "$WST" init -q
tg -C "$WST" add -A
tg -C "$WST" commit -qm "chore: tree fixture"
tg clone -q "$WST" "$WTC"
mkdir -p "$WTC/local"
write_env "$WTC"
expect_eq "clean clone: no src/hdl/private/ (R1)" "" "$(ls -d "$WTC/src/hdl/private" 2>/dev/null)"
# Ignored directories and files of the full checkout only.
for f in src/hdl/private/x/v_src/x.sv src/hdl/private/x/v_src/include/x.svh \
    ip_projects/rtl_common/hdl/y.sv ip_projects/old_ip/src/hdl/z.sv \
    ip_projects/old_ip/vivado/build/2023_1/xc7z020clg484-1/old_ip.xpr \
    projects/t_gone/vivado/build/2023_1/zedboard/t_gone.xpr local/logs/vivado/v.log \
    common/templates/ip_project/vivado/build/old/x.txt common/templates/project/vivado/build/old/x.txt \
    common/templates/ip_project/reports/lint/lint.log; do
    mkdir -p "$(dirname "$WST/$f")"
    echo "dummy fixture text" > "$WST/$f"
done
mkdir -p "$WST/src/hdl/private/empty_dir"
# The empty .gitkeep that the branch tracked before R1 (CR-006).
: > "$WST/src/hdl/private/.gitkeep"
expect_eq "tree checkout: every added fixture is ignored (no untracked trackable file)" "" \
    "$(tg -C "$WST" status --porcelain)"

expect_ok "make tree with ignored directories present" mk_in "$WST" tree
expect_ok "make tree in the clean clone" mk_in "$WTC" tree
expect_eq "make tree: TREE.md equals the clean clone (CR-008)" \
    "$(cat "$WTC/TREE.md")" "$(cat "$WST/TREE.md")"
expect_eq "make tree: no ignored-only directory named" "" \
    "$(grep -E '── (empty_dir|old_ip|rtl_common|t_gone|x)$' "$WST/TREE.md")"
expect_eq "make tree: src/hdl/private/ not named (R1)" "" "$(grep -E '── private$' "$WST/TREE.md")"

expect_ok "make ip with ignored template directories present" mk_in "$WST" ip NAME=t_tr
expect_ok "make ip in the clean clone" mk_in "$WTC" ip NAME=t_tr
# R3: in the clean clone (no src/hdl/private/) make ip creates
# src/hdl/private/<ip>/, git status shows nothing below it, and
# make tree does not name it.
expect_eq "clean clone: make ip creates src/hdl/private/<ip>/v_src/include/ and vhd_src/ (R3)" "yes yes" \
    "$(is_dir "$WTC/src/hdl/private/t_tr/v_src/include") $(is_dir "$WTC/src/hdl/private/t_tr/vhd_src")"
expect_eq "clean clone: git status after make ip lists nothing below src/hdl/private/ (R3)" "" \
    "$(tg -C "$WTC" status --short --untracked-files=all | grep -F 'src/hdl/private')"
expect_ok "clean clone: make tree after make ip (R3)" mk_in "$WTC" tree
expect_eq "clean clone: TREE.md after make ip does not name src/hdl/private/ (R1)" "" \
    "$(grep -E '── private$' "$WTC/TREE.md")"
expect_eq "generated ip TREE.md equals the clean clone (CR-008)" \
    "$(cat "$WTC/ip_projects/t_tr/TREE.md")" "$(cat "$WST/ip_projects/t_tr/TREE.md")"
expect_ok "make project with ignored template directories present" \
    mk_in "$WST" project NAME=t_trs BOARD=zedboard
expect_ok "make project in the clean clone" mk_in "$WTC" project NAME=t_trs BOARD=zedboard
expect_eq "generated project TREE.md equals the clean clone (CR-008)" \
    "$(cat "$WTC/projects/t_trs/TREE.md")" "$(cat "$WST/projects/t_trs/TREE.md")"

# CR2-010: the listing does not depend on the locale. make tree and
# print_tree.sh write the same bytes under LC_ALL=C, under LC_ALL of
# a UTF-8 locale, and under LANG of that locale, for names whose
# order and charset differ between C and UTF-8.
LOC_UTF8=""
if locale -a 2>/dev/null | grep -qiE '^en_US\.utf-?8$'; then
    LOC_UTF8="en_US.UTF-8"
else
    LOC_UTF8="$(locale -a 2>/dev/null | grep -iE '\.utf-?8$' | grep -viE '^(c|posix)\.' | head -n 1)"
fi
if [[ -n "$LOC_UTF8" ]]; then
    echo "[INFO] UTF-8 locale for the tree rows: $LOC_UTF8"
    LOC_NAMES="B.md a.md _c.md c-d.md Zeta.md $(printf '\303\251').md $(printf '\355\225\234').md"
    mkdir -p "$WST/docs/loc"
    for n in $LOC_NAMES; do echo "dummy fixture text" > "$WST/docs/loc/$n"; done
    # shellcheck disable=SC2086
    expect_ok "fixture: the names sort differently under C and $LOC_UTF8" \
        test "$(printf '%s\n' $LOC_NAMES | LC_ALL=C sort)" != \
        "$(printf '%s\n' $LOC_NAMES | LC_ALL="$LOC_UTF8" sort)"
    # loc_run <C|utf8|lang> <command...>: run with the locale setting.
    loc_run() {
        local how="$1"; shift
        (
            unset LANG LC_ALL LC_COLLATE LC_CTYPE
            case "$how" in
                C) export LC_ALL=C ;;
                utf8) export LC_ALL="$LOC_UTF8" ;;
                lang) export LANG="$LOC_UTF8" ;;
            esac
            "$@"
        )
    }
    pt_wst() { (cd "$WST" && common/scripts/print_tree.sh docs); }
    for how in C utf8 lang; do
        expect_ok "make tree ($how)" loc_run "$how" make -C "$WST" --no-print-directory tree
        cp "$WST/TREE.md" "$TMP/tree_$how.md"
        expect_ok "print_tree.sh docs ($how)" loc_run "$how" pt_wst
        cp "$OUT" "$TMP/pt_$how.txt"
    done
    expect_ok "make tree lists the fixture names" grep -qF "Zeta.md" "$TMP/tree_C.md"
    expect_ok "print_tree.sh lists the fixture names" grep -qF "Zeta.md" "$TMP/pt_C.txt"
    for how in utf8 lang; do
        expect_ok "make tree: same bytes under C and $how (CR2-010)" \
            cmp "$TMP/tree_C.md" "$TMP/tree_$how.md"
        expect_ok "print_tree.sh: same bytes under C and $how (CR2-010)" \
            cmp "$TMP/pt_C.txt" "$TMP/pt_$how.txt"
    done
else
    echo "[NOT TESTED] Locale independence of the tree listing: no UTF-8 locale in 'locale -a'."
fi

if git -C "$WS" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "[NOT TESTED] make tree outside a git repository: the temporary workspace is inside one."
else
    rm -f "$WS/TREE.md"
    expect_ok "make tree outside a git repository (fallback)" mk tree
    expect_eq "make tree fallback: TREE.md written" yes \
        "$([[ -s "$WS/TREE.md" ]] && echo yes || echo no)"
fi

# ============================================================
# Ignored Project Names
# ============================================================
# CR2-004: a project whose Makefile the workspace .gitignore would
# ignore is refused in a git workspace, and nothing is created.

IGN_MSG='would be ignored as a whole by the \.gitignore rules'
WSI="$TMP/ws_ign"
m5_ws "$WSI" yes
mkdir -p "$WSI/projects"
tg -C "$WSI" init -q
for p in ip_projects/obj_dir projects/verilator_out ip_projects/verilator_out projects/obj_dir; do
    expect_ok "fixture: the workspace .gitignore ignores $p/Makefile" \
        tg -C "$WSI" check-ignore -q --no-index "$p/Makefile"
done
IGB="$(tree_checksum "$WSI/ip_projects"; tree_checksum "$WSI/projects")"
SRCB="$(tree_checksum "$WSI/src")"
expect_fail "make ip NAME=obj_dir refused (CR2-004)" "$IGN_MSG" mk_in "$WSI" ip NAME=obj_dir
expect_fail "make project NAME=verilator_out refused (CR2-004)" "$IGN_MSG" \
    mk_in "$WSI" project NAME=verilator_out BOARD=zedboard
expect_fail "make ip NAME=verilator_out refused (CR2-004)" "$IGN_MSG" mk_in "$WSI" ip NAME=verilator_out
expect_fail "make project NAME=obj_dir refused (CR2-004)" "$IGN_MSG" \
    mk_in "$WSI" project NAME=obj_dir BOARD=zedboard
expect_eq "ignored project names: ip_projects/ and projects/ unchanged" "$IGB" \
    "$(tree_checksum "$WSI/ip_projects"; tree_checksum "$WSI/projects")"
expect_eq "ignored project names: workspace src unchanged" "$SRCB" "$(tree_checksum "$WSI/src")"
expect_ok "ordinary IP name accepted in the git workspace" mk_in "$WSI" ip NAME=t_ok
expect_file "ordinary IP name: project created" "$WSI/ip_projects/t_ok/Makefile"
expect_ok "ordinary project name accepted in the git workspace" \
    mk_in "$WSI" project NAME=t_oks BOARD=zedboard
expect_file "ordinary project name: project created" "$WSI/projects/t_oks/Makefile"

# ============================================================
# Summary
# ============================================================

echo
echo "Project Generator Test: $PASS passed, $FAIL failed"
if (( FAIL > 0 )); then
    exit 1
fi
