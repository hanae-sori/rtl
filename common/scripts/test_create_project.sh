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

unset NAME BOARD PART VERSION VIVADO_VERSION CATEGORY KIND MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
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

# expect_listed_refusal <name> <words> <command...>: the command
# fails and its output holds every word of <words> (as a word).
expect_listed_refusal() {
    local name="$1" words="$2" wd miss=""
    shift 2
    if "$@" >"$OUT" 2>&1; then
        report fail "$name (unexpected success)"
        return
    fi
    for wd in $words; do
        grep -qw -- "$wd" "$OUT" || miss="$miss $wd"
    done
    if [[ -n "$miss" ]]; then
        echo "not in the message:$miss" >>"$OUT"
        report fail "$name (message without:$miss)"
    else
        report ok "$name"
    fi
}

# B2, B3: a CATEGORY refusal names CATEGORY and shows the list; a
# KIND refusal names KIND and shows the kinds.
expect_cat_refused() {
    local name="$1"; shift
    expect_listed_refusal "$name" "CATEGORY cpu bus peripheral mem" "$@"
}
expect_kind_refused() {
    local name="$1"; shift
    expect_listed_refusal "$name" "KIND private import ai" "$@"
}

# check_hdl_vars <label> <Makefile> <ip> <kind> <category> (A3): the
# Makefile defines HDL_KIND and HDL_CATEGORY once each with ':=',
# and the HDL_FILES example names the same kind and category.
check_hdl_vars() {
    local label="$1" mf="$2" ip="$3" k="$4" c="$5"
    expect_eq "$label: Makefile defines HDL_KIND := $k once (A3)" "HDL_KIND := $k" \
        "$(grep -E '^[[:space:]]*(export[[:space:]]+|override[[:space:]]+)?HDL_KIND[[:space:]]*([:?+!]|::)?=' "$mf" |
            sed -E 's/[[:space:]]*:=[[:space:]]*/ := /; s/[[:space:]]+$//')"
    expect_eq "$label: Makefile defines HDL_CATEGORY := $c once (A3)" "HDL_CATEGORY := $c" \
        "$(grep -E '^[[:space:]]*(export[[:space:]]+|override[[:space:]]+)?HDL_CATEGORY[[:space:]]*([:?+!]|::)?=' "$mf" |
            sed -E 's/[[:space:]]*:=[[:space:]]*/ := /; s/[[:space:]]+$//')"
    expect_grep "$label: HDL_FILES example in src/hdl/$k/v_src/$c/$ip (A3)" \
        "^# HDL_FILES .*\\\$\\(RTL_SRC_DIR\\)/hdl/($k|\\\$\\(HDL_KIND\\))/v_src/($c|\\\$\\(HDL_CATEGORY\\))/$ip/" "$mf"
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

# fw_entries <workspace> <ip>: every path (directories too) below
# src/fw/<ip>/, sorted.
fw_entries() { (cd "$1/src/fw/$2" 2>/dev/null && find . -mindepth 1 -print | LC_ALL=C sort); }
# C1, E1: what make ip creates below src/fw/<ip>/.
FW_NEW="./common
./common/.gitkeep
./standalone
./standalone/.gitkeep"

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
    # A5: nothing of the earlier layout src/hdl/{import,ai}/<name>/
    # {v_src,vhd_src}/ is tracked (a count, any letter case).
    if [[ "$pv_rc" == 0 ]]; then
        pv_old="$(tracked_below 'src/hdl/(import|ai)/[^/]+/(v_src|vhd_src)')"
    else
        pv_old="$pv_priv"
    fi
    expect_eq "repository: paths tracked in the earlier layout src/hdl/{import,ai}/<name>/<lang>/ (count, A5)" \
        "0" "$pv_old"
else
    echo "[NOT TESTED] Tracked skeleton of the repository: not a git work tree."
fi

# ============================================================
# IP Project
# ============================================================

IP="$WS/ip_projects/t_ip"
SRC0="$(src_files)"
expect_ok "make ip creates project" mk ip NAME=t_ip CATEGORY=peripheral
expect_eq "ip file list matches template" "$(expected_list ip_project "$WS")" "$(file_list "$IP")"
check_layout "ip" ip "$IP"
expect_grep "ip Makefile name" '^PROJECT_NAME := t_ip$' "$IP/Makefile"
expect_grep "ip Makefile includes ip.mk two levels up" \
    '^include \$\(dir \$\(abspath \$\(lastword \$\(MAKEFILE_LIST\)\)\)\)\.\./\.\./common/make/ip\.mk$' "$IP/Makefile"
# A3: HDL_KIND (default private) and HDL_CATEGORY in the Makefile,
# once each; the HDL_FILES example uses the same values.
check_hdl_vars "ip (KIND default)" "$IP/Makefile" t_ip private peripheral
check_ip_tracking "ip" "$IP/.gitignore"
expect_grep "ip default FPGA part" '^set FPGA_PART xc7z020clg484-1$' "$IP/vivado/config.tcl"
expect_grep "ip default VLNV name" '^set IP_NAME    t_ip$' "$IP/package/config.tcl"
expect_eq "ip no unresolved placeholders" "" "$(grep -rlE '@[A-Z][A-Z_]*@' "$IP")"
mkdir "$TMP/mode_ref"
expect_eq "ip directory mode follows umask" \
    "$(ls -ld "$TMP/mode_ref" | cut -c1-10)" "$(ls -ld "$IP" | cut -c1-10)"

# Workspace source directories of the IP (requirements L5; B1, B5,
# A2): below the default kind private, v_src/<category>/<ip>/include/
# and vhd_src/<category>/<ip>/, each with an empty .gitkeep, and
# src/fw/<ip>/ without a category level, holding common/ and
# standalone/ with an empty .gitkeep each (C1, E1).
expect_eq "ip workspace sources: exactly private/{v_src,vhd_src}/peripheral/<ip> and fw/<ip>/{common,standalone} (A2, C1, E1)" \
    "$(lines ./fw/t_ip/common/.gitkeep ./fw/t_ip/standalone/.gitkeep \
        ./hdl/private/v_src/peripheral/t_ip/include/.gitkeep \
        ./hdl/private/vhd_src/peripheral/t_ip/.gitkeep)" "$(src_added "$SRC0")"
expect_eq "ip src/fw/<ip>: only common/.gitkeep and standalone/.gitkeep, no .gitkeep directly below, no pynq/ or linux/ (C1, E1)" \
    "$FW_NEW" "$(fw_entries "$WS" t_ip)"
expect_eq "ip workspace sources: directories below src/hdl are exactly the new layout (B1, A2)" \
    "$(lines ./ai ./import ./private ./private/v_src ./private/v_src/peripheral \
        ./private/v_src/peripheral/t_ip ./private/v_src/peripheral/t_ip/include ./private/vhd_src \
        ./private/vhd_src/peripheral ./private/vhd_src/peripheral/t_ip)" \
    "$(cd "$WS/src/hdl" && find . -mindepth 1 -type d | LC_ALL=C sort)"
expect_eq "ip workspace sources: the .gitkeep files are empty" "" \
    "$(find "$WS/src" -name .gitkeep -size +0)"
expect_eq "ip workspace sources: no earlier-layout, import, ai, or app directory" "" \
    "$(ls -d "$WS/src/hdl/private/t_ip" "$WS/src/hdl/import/t_ip" "$WS/src/hdl/ai/t_ip" \
        "$WS/src/hdl/import/v_src" "$WS/src/hdl/ai/v_src" "$WS/src/app/t_ip" \
        "$WS/src/fw/peripheral" 2>/dev/null)"

expect_ok "make ip with PART" mk ip NAME=t_ip2 CATEGORY=bus PART=xc7a35tcpg236-1
expect_eq "default KIND (private): no notice about tracked and uploaded sources (D10)" "" \
    "$(grep -i 'upload' "$OUT")"
expect_grep "ip custom FPGA part" '^set FPGA_PART xc7a35tcpg236-1$' \
    "$WS/ip_projects/t_ip2/vivado/config.tcl"
expect_file "ip with PART: workspace sources created" "$WS/src/hdl/private/vhd_src/bus/t_ip2/.gitkeep"

# D10: notice_words <output>: "yes" for each of the words tracked,
# upload, and KIND=private found in the output of make ip.
notice_words() {
    local w r=""
    for w in tracked upload KIND=private; do
        if grep -qiF -- "$w" "$1"; then r="$r yes"; else r="$r no($w)"; fi
    done
    printf '%s' "${r# }"
}
# B3, A2, A3: KIND chooses the kind directory, CATEGORY the
# category directory; every kind (KIND=private given explicitly as
# well) and every category of the list.
for kc in import:cpu ai:mem private:cpu import:peripheral ai:bus private:mem; do
    k="${kc%%:*}"; c="${kc#*:}"; n="t_${k}_${c}"
    S0="$(src_files)"
    expect_ok "make ip KIND=$k CATEGORY=$c" mk ip NAME="$n" CATEGORY="$c" KIND="$k"
    cp "$OUT" "$TMP/kind_out.txt"
    if [[ "$k" == private ]]; then
        expect_eq "KIND=$k: no notice about tracked and uploaded sources (D10)" "" \
            "$(grep -i 'upload' "$TMP/kind_out.txt")"
    else
        expect_eq "KIND=$k: notice that the sources are tracked and uploaded, KIND=private named (D10)" \
            "yes yes yes" "$(notice_words "$TMP/kind_out.txt")"
    fi
    expect_eq "KIND=$k CATEGORY=$c: exactly $k/{v_src,vhd_src}/$c/<ip> and fw/<ip>/{common,standalone} created (A2, C1, E1)" \
        "$(lines "./fw/$n/common/.gitkeep" "./fw/$n/standalone/.gitkeep" \
            "./hdl/$k/v_src/$c/$n/include/.gitkeep" "./hdl/$k/vhd_src/$c/$n/.gitkeep")" "$(src_added "$S0")"
    expect_eq "KIND=$k CATEGORY=$c: src/fw/<ip> holds only common/.gitkeep and standalone/.gitkeep (C1, E1)" \
        "$FW_NEW" "$(fw_entries "$WS" "$n")"
    expect_eq "KIND=$k CATEGORY=$c: project file list matches template" \
        "$(expected_list ip_project "$WS")" "$(file_list "$WS/ip_projects/$n")"
    check_hdl_vars "KIND=$k CATEGORY=$c" "$WS/ip_projects/$n/Makefile" "$n" "$k" "$c"
done
expect_eq "every kind and category: the .gitkeep files are empty" "" \
    "$(find "$WS/src" -name .gitkeep -size +0)"

BEFORE="$(tree_checksum "$IP")"
SRCB="$(tree_checksum "$WS/src")"
expect_fail "existing project is not overwritten" "already exists" mk ip NAME=t_ip CATEGORY=peripheral
# B5: the IP name is unique whatever its kind and category.
expect_fail "existing project with another KIND and CATEGORY is not overwritten (B5)" "already exists" \
    mk ip NAME=t_ip CATEGORY=mem KIND=ai
expect_fail "existing project with another CATEGORY is not overwritten (B5)" "already exists" \
    mk ip NAME=t_import_cpu CATEGORY=bus KIND=import
expect_eq "existing project unchanged" "$BEFORE" "$(tree_checksum "$IP")"
expect_eq "existing project: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"

# An existing project directory stops the command before any
# workspace source directory is created.
mkdir -p "$WS/ip_projects/t_pre/docs"
echo "keep" > "$WS/ip_projects/t_pre/docs/note.md"
SRCB="$(tree_checksum "$WS/src")"
expect_fail "existing project directory stops make ip" "already exists" mk ip NAME=t_pre CATEGORY=bus
expect_fail "existing project directory stops make ip KIND=ai" "already exists" \
    mk ip NAME=t_pre CATEGORY=cpu KIND=ai
expect_eq "stopped make ip creates no workspace source directory" "$SRCB" "$(tree_checksum "$WS/src")"

# Existing source directories: each left untouched and reported (A2).
VS="src/hdl/private/v_src/bus/t_src"
HS="src/hdl/private/vhd_src/bus/t_src"
mkdir -p "$WS/$VS/include" "$WS/$HS" "$WS/src/fw/t_src"
echo "dummy fixture text" > "$WS/$VS/x.sv"
echo "dummy fixture text" > "$WS/$HS/y.vhd"
echo "dummy fixture text" > "$WS/src/fw/t_src/drv.c"
VSB="$(tree_checksum "$WS/$VS")"
HSB="$(tree_checksum "$WS/$HS")"
FWB="$(tree_checksum "$WS/src/fw/t_src")"
expect_ok "make ip with existing source directories" mk ip NAME=t_src CATEGORY=bus
cp "$OUT" "$TMP/src_exist.txt"
expect_file "existing source directories: project created" "$WS/ip_projects/t_src/Makefile"
expect_eq "existing $VS untouched (A2)" "$VSB" "$(tree_checksum "$WS/$VS")"
expect_eq "existing $HS untouched (A2)" "$HSB" "$(tree_checksum "$WS/$HS")"
expect_eq "existing src/fw/<ip> untouched" "$FWB" "$(tree_checksum "$WS/src/fw/t_src")"
# D1: today's message form, one line per directory.
expect_grep "existing $VS reported (A2, D1)" \
    "^\[INFO\] Source directory exists, left untouched: (.*/)?$VS/\$" "$TMP/src_exist.txt"
expect_grep "existing $HS reported (A2, D1)" \
    "^\[INFO\] Source directory exists, left untouched: (.*/)?$HS/\$" "$TMP/src_exist.txt"
expect_grep "existing src/fw/<ip> reported (D1)" \
    '^\[INFO\] Source directory exists, left untouched: (.*/)?src/fw/t_src/$' "$TMP/src_exist.txt"

# Only src/fw/<ip> exists: both HDL source directories are created.
mkdir -p "$WS/src/fw/t_part"
echo "dummy fixture text" > "$WS/src/fw/t_part/drv.c"
FWB="$(tree_checksum "$WS/src/fw/t_part")"
SRC1="$(src_files)"
expect_ok "make ip with only src/fw/<ip> existing" mk ip NAME=t_part CATEGORY=cpu
expect_eq "missing private/{v_src,vhd_src}/cpu/<ip> created, src/fw/<ip> untouched (A2)" \
    "$(lines ./hdl/private/v_src/cpu/t_part/include/.gitkeep ./hdl/private/vhd_src/cpu/t_part/.gitkeep)" \
    "$(src_added "$SRC1")"
expect_eq "src/fw/<ip> with content unchanged" "$FWB" "$(tree_checksum "$WS/src/fw/t_part")"
expect_eq "src/fw/<ip> with content: no common/ or standalone/ added (C1, E1)" "no no" \
    "$(is_dir "$WS/src/fw/t_part/common") $(is_dir "$WS/src/fw/t_part/standalone")"

# C1, E1: an existing src/fw/<ip>/ is left untouched as a whole and
# reported, also when it is empty, holds only a .gitkeep (the earlier
# layout), or holds only one platform directory.
for fx in empty: old:.gitkeep plat:common/.gitkeep; do
    lb="${fx%%:*}"; f="${fx#*:}"; n="t_fwx_$lb"
    mkdir -p "$WS/src/fw/$n"
    if [[ -n "$f" ]]; then mkdir -p "$(dirname "$WS/src/fw/$n/$f")"; : > "$WS/src/fw/$n/$f"; fi
    FWB="$(tree_checksum "$WS/src/fw/$n")"
    SRC1="$(src_files)"
    expect_ok "make ip with an existing src/fw/<ip> ($lb)" mk ip NAME="$n" CATEGORY=bus
    cp "$OUT" "$TMP/fwx_out.txt"
    expect_eq "existing src/fw/<ip> ($lb) untouched as a whole (C1, E1)" "$FWB" \
        "$(tree_checksum "$WS/src/fw/$n")"
    expect_eq "existing src/fw/<ip> ($lb): only the HDL source directories created (C1, E1)" \
        "$(lines "./hdl/private/v_src/bus/$n/include/.gitkeep" "./hdl/private/vhd_src/bus/$n/.gitkeep")" \
        "$(src_added "$SRC1")"
    expect_grep "existing src/fw/<ip> ($lb) reported (C1, E1, D1)" \
        "^\[INFO\] Source directory exists, left untouched: (.*/)?src/fw/$n/\$" "$TMP/fwx_out.txt"
done

# Existing v_src/<category>/<ip>/ without include/: left untouched as
# a whole; the missing vhd_src/<category>/<ip>/ and src/fw/<ip>/ are
# created (A2).
mkdir -p "$WS/src/hdl/private/v_src/mem/t_half"
echo "dummy fixture text" > "$WS/src/hdl/private/v_src/mem/t_half/y.sv"
VSB="$(tree_checksum "$WS/src/hdl/private/v_src/mem/t_half")"
SRC1="$(src_files)"
expect_ok "make ip with a partial src/hdl/private/v_src/<category>/<ip>" mk ip NAME=t_half CATEGORY=mem
cp "$OUT" "$TMP/half_out.txt"
expect_eq "partial v_src/<category>/<ip> gets no file (A2)" "$VSB" \
    "$(tree_checksum "$WS/src/hdl/private/v_src/mem/t_half")"
expect_eq "partial v_src/<category>/<ip>: no include/ added (D1)" "no" \
    "$(is_dir "$WS/src/hdl/private/v_src/mem/t_half/include")"
expect_grep "partial v_src/<category>/<ip> reported as existing (D1)" \
    '^\[INFO\] Source directory exists, left untouched: (.*/)?src/hdl/private/v_src/mem/t_half/$' \
    "$TMP/half_out.txt"
expect_eq "partial v_src/<category>/<ip>: vhd_src/<category>/<ip> and src/fw/<ip>/{common,standalone} created (A2, C1, E1)" \
    "$(lines ./fw/t_half/common/.gitkeep ./fw/t_half/standalone/.gitkeep \
        ./hdl/private/vhd_src/mem/t_half/.gitkeep)" "$(src_added "$SRC1")"

# A directory of the same IP name in another kind or category is not
# a source directory of the run: left untouched, the chosen ones
# are created (A2).
mkdir -p "$WS/src/hdl/ai/v_src/bus/t_kx/include" "$WS/src/hdl/private/v_src/cpu/t_kx"
echo "dummy fixture text" > "$WS/src/hdl/ai/v_src/bus/t_kx/a.sv"
echo "dummy fixture text" > "$WS/src/hdl/private/v_src/cpu/t_kx/b.sv"
OKB="$(tree_checksum "$WS/src/hdl/ai/v_src/bus/t_kx"; tree_checksum "$WS/src/hdl/private/v_src/cpu/t_kx")"
SRC1="$(src_files)"
expect_ok "make ip with the IP name present in another kind and category" mk ip NAME=t_kx CATEGORY=bus
expect_eq "other kind and category of the same name untouched (A2)" "$OKB" \
    "$(tree_checksum "$WS/src/hdl/ai/v_src/bus/t_kx"; tree_checksum "$WS/src/hdl/private/v_src/cpu/t_kx")"
expect_eq "the chosen kind and category created (A2, C1, E1)" \
    "$(lines ./fw/t_kx/common/.gitkeep ./fw/t_kx/standalone/.gitkeep \
        ./hdl/private/v_src/bus/t_kx/include/.gitkeep ./hdl/private/vhd_src/bus/t_kx/.gitkeep)" \
    "$(src_added "$SRC1")"

# Reserved name common (shared code), in any letter case (A7).
SRCB="$(tree_checksum "$WS/src")"
IPB="$(tree_checksum "$WS/ip_projects")"
expect_fail "IP name common rejected" "[Rr]eserved" mk ip NAME=common CATEGORY=cpu
expect_fail "IP name Common rejected" "[Rr]eserved" mk ip NAME=Common CATEGORY=bus
expect_fail "IP name COMMON rejected" "[Rr]eserved" mk ip NAME=COMMON CATEGORY=mem
expect_fail "IP name common rejected with KIND=ai (A7)" "[Rr]eserved" mk ip NAME=common CATEGORY=peripheral KIND=ai
expect_fail "IP name cOmmon rejected with KIND=import (A7)" "[Rr]eserved" mk ip NAME=cOmmon CATEGORY=cpu KIND=import
expect_eq "reserved IP names: no project created" "" \
    "$(ls -d "$WS/ip_projects/common" "$WS/ip_projects/Common" "$WS/ip_projects/COMMON" \
        "$WS/ip_projects/cOmmon" 2>/dev/null)"
expect_eq "reserved IP names: ip_projects/ unchanged" "$IPB" "$(tree_checksum "$WS/ip_projects")"
expect_eq "reserved IP names: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"
expect_ok "IP name with common as a prefix accepted" mk ip NAME=common_ip CATEGORY=cpu
expect_file "IP name common_ip: own source directory" "$WS/src/hdl/private/vhd_src/cpu/common_ip/.gitkeep"

# Reserved IP name rtl_common (former place of the shared code,
# never tracked; LD-001), in any letter case (A7). System projects may
# use the name.
IPB="$(tree_checksum "$WS/ip_projects")"
SRCB="$(tree_checksum "$WS/src")"
for n in rtl_common RTL_Common RTL_COMMON; do
    expect_fail "IP name $n rejected" "Reserved IP name: '$n'" mk ip NAME="$n" CATEGORY=bus
done
expect_fail "IP name rtl_common rejected with KIND=ai (A7)" "Reserved IP name: 'rtl_common'" \
    mk ip NAME=rtl_common CATEGORY=mem KIND=ai
expect_eq "reserved IP name rtl_common: ip_projects/ unchanged" "$IPB" "$(tree_checksum "$WS/ip_projects")"
expect_eq "reserved IP name rtl_common: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"
expect_ok "IP name with rtl_common as a prefix accepted" mk ip NAME=rtl_common_x CATEGORY=bus
expect_file "IP name rtl_common_x: project created" "$WS/ip_projects/rtl_common_x/Makefile"

SRCB="$(tree_checksum "$WS/src")"
expect_fail "invalid name rejected" "Invalid project name" mk ip NAME=1bad CATEGORY=cpu
expect_fail "empty name rejected" "Invalid project name" mk ip CATEGORY=cpu
expect_fail "name with a path rejected" "Invalid project name" mk ip NAME=../t_up CATEGORY=cpu
expect_fail "invalid part rejected" "Invalid FPGA part" mk ip NAME=t_badpart CATEGORY=cpu PART='Bad Part'
expect_eq "rejected projects not created" "" \
    "$(ls -d "$WS/ip_projects/1bad" "$WS/ip_projects/t_badpart" "$WS/t_up" 2>/dev/null)"
expect_eq "rejected projects: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"

# ============================================================
# CATEGORY and KIND Refusals (B2, B3)
# ============================================================
# CATEGORY is required and one of the list in
# common/scripts/hdl_categories.txt, lower case; KIND is private,
# import, or ai, lower case. A refusal exits non-zero, shows the
# allowed list, and creates nothing.

IPB="$(tree_checksum "$WS/ip_projects")"
SRCB="$(tree_checksum "$WS/src")"
expect_cat_refused "CATEGORY missing" mk ip NAME=t_nocat
expect_cat_refused "CATEGORY missing with KIND=ai" mk ip NAME=t_nocat KIND=ai
expect_cat_refused "CATEGORY empty" mk ip NAME=t_nocat CATEGORY=
for c in dsp common include v_src x CPU Cpu Bus PERIPHERAL Mem cpux cp periph ../cpu cpu/x ./cpu \
    'cpu bus' 'cpu,bus' '*' 'c?u'; do
    expect_cat_refused "CATEGORY='$c' refused (B2)" mk ip NAME=t_badcat CATEGORY="$c"
done
expect_cat_refused "CATEGORY=dsp refused with KIND=import (B2)" mk ip NAME=t_badcat CATEGORY=dsp KIND=import
for k in instance enc review common include v_src Private PRIVATE AI Ai Import priv ../private private/x \
    'ai import' '*'; do
    expect_kind_refused "KIND='$k' refused (B3)" mk ip NAME=t_badkind CATEGORY=cpu KIND="$k"
done
if mk ip NAME=t_badboth CATEGORY=dsp KIND=enc >"$OUT" 2>&1; then
    report fail "CATEGORY=dsp KIND=enc refused (unexpected success)"
else
    report ok "CATEGORY=dsp KIND=enc refused"
fi
expect_eq "CATEGORY and KIND refusals: no project created" "" \
    "$(ls -d "$WS/ip_projects/t_nocat" "$WS/ip_projects/t_badcat" "$WS/ip_projects/t_badkind" \
        "$WS/ip_projects/t_badboth" 2>/dev/null)"
expect_eq "CATEGORY and KIND refusals: ip_projects/ unchanged" "$IPB" "$(tree_checksum "$WS/ip_projects")"
expect_eq "CATEGORY and KIND refusals: workspace src unchanged (no directory, no parent)" "$SRCB" \
    "$(tree_checksum "$WS/src")"
expect_ok "CATEGORY and KIND refusals: no temporary stage directories left" no_stage_left

# D2: KIND given empty equals KIND omitted (private); CATEGORY given
# empty equals CATEGORY missing (refused above, also with KIND).
expect_cat_refused "CATEGORY empty with KIND=ai (D2)" mk ip NAME=t_nocat CATEGORY= KIND=ai
expect_cat_refused "CATEGORY empty with KIND empty (D2)" mk ip NAME=t_nocat CATEGORY= KIND=
expect_eq "CATEGORY empty: no project created (D2)" "" "$(ls -d "$WS/ip_projects/t_nocat" 2>/dev/null)"
expect_ok "KIND empty equals KIND omitted: make ip NAME=t_kempty CATEGORY=cpu KIND= (D2)" \
    mk ip NAME=t_kempty CATEGORY=cpu KIND=
check_hdl_vars "KIND empty (D2)" "$WS/ip_projects/t_kempty/Makefile" t_kempty private cpu
expect_eq "KIND empty: private v_src/cpu/<ip>/include and vhd_src/cpu/<ip> created (D2)" "yes yes" \
    "$(is_dir "$WS/src/hdl/private/v_src/cpu/t_kempty/include") $(is_dir "$WS/src/hdl/private/vhd_src/cpu/t_kempty")"
expect_eq "KIND empty: nothing below import/ or ai/ for the IP (D2)" "" \
    "$(ls -d "$WS"/src/hdl/import/*/*/t_kempty "$WS"/src/hdl/ai/*/*/t_kempty 2>/dev/null)"

# ============================================================
# KIND and CATEGORY from the Command Line Only (D10)
# ============================================================
# make ip takes KIND and CATEGORY from its command line only: a value
# from the environment is refused (a message saying that the variable
# comes from the environment, nothing created), also a valid one and
# also under make -e; values on the command line of make ip, or on that
# of a make that calls make ip, are taken.

# CR-B-204: under make -e an exported variable of the caller's shell
# would replace the root Makefile's own assignments (SHELL excepted,
# make never takes it from the environment); the rows remove them.
MK_ENV_UNSET=(-u RTL_ROOT -u COMMON_DIR -u SCRIPT_DIR -u LOCAL_DIR -u ENV_FILE -u GIT_PATH_VARS
    -u GIT_ROOT -u GIT -u GIT_WORKFLOW)
# env_refused <name> <variable> <ip name> <env VAR=value...> -- <make args...>
env_refused() {
    local name="$1" var="$2" n="$3" ipb srcb
    shift 3
    local ev=()
    while [[ "$1" != -- ]]; do ev+=("$1"); shift; done
    shift
    ipb="$(tree_checksum "$WS/ip_projects")"
    srcb="$(tree_checksum "$WS/src")"
    expect_fail "$name: refused, message says $var comes from the environment (D10)" \
        "($var) comes from the environment" \
        env "${MK_ENV_UNSET[@]}" "${ev[@]}" make -C "$WS" --no-print-directory ip NAME="$n" "$@"
    expect_eq "$name: no project created (D10)" "" "$(ls -d "$WS/ip_projects/$n" 2>/dev/null)"
    expect_eq "$name: ip_projects/ unchanged (D10)" "$ipb" "$(tree_checksum "$WS/ip_projects")"
    expect_eq "$name: src/ unchanged, nothing below src/hdl/ai (D10)" "$srcb:" \
        "$(tree_checksum "$WS/src"):$(ls -d "$WS"/src/hdl/ai/*/*/"$n" 2>/dev/null)"
}
env_refused "KIND=ai in the environment, CATEGORY=cpu on the command line" KIND t_env_k \
    KIND=ai -- CATEGORY=cpu
env_refused "KIND=private in the environment, CATEGORY=cpu on the command line" KIND t_env_kp \
    KIND=private -- CATEGORY=cpu
env_refused "CATEGORY=cpu in the environment, KIND=ai on the command line" CATEGORY t_env_c \
    CATEGORY=cpu -- KIND=ai
env_refused "CATEGORY=cpu in the environment, no KIND" CATEGORY t_env_c2 CATEGORY=cpu --
env_refused "KIND=ai and CATEGORY=cpu in the environment" "KIND|CATEGORY" t_env_kc \
    KIND=ai CATEGORY=cpu --
# An empty value from the environment still comes from the
# environment.
env_refused "KIND empty in the environment, CATEGORY=cpu on the command line" KIND t_env_ke \
    KIND= -- CATEGORY=cpu
env_refused "CATEGORY empty in the environment, KIND=ai on the command line" CATEGORY t_env_ce \
    CATEGORY= -- KIND=ai
# make -e: origin "environment override".
env_refused "make -e, KIND=ai in the environment, CATEGORY=cpu on the command line" KIND t_env_ek \
    KIND=ai -- -e CATEGORY=cpu
env_refused "make -e, CATEGORY=cpu in the environment, KIND=ai on the command line" CATEGORY t_env_ec \
    CATEGORY=cpu -- -e KIND=ai
# Controls: the same values on the command line.
expect_ok "KIND=ai CATEGORY=cpu on the command line accepted (D10)" mk ip NAME=t_cl_kc CATEGORY=cpu KIND=ai
expect_eq "KIND=ai CATEGORY=cpu on the command line: ai/{v_src,vhd_src}/cpu/<ip> created (D10)" "yes yes" \
    "$(is_dir "$WS/src/hdl/ai/v_src/cpu/t_cl_kc/include") $(is_dir "$WS/src/hdl/ai/vhd_src/cpu/t_cl_kc")"
expect_ok "KIND=ai on the command line wins over KIND=import in the environment (D10)" \
    env KIND=import make -C "$WS" --no-print-directory ip NAME=t_cl_win CATEGORY=cpu KIND=ai
expect_eq "command line wins: ai/v_src/cpu/<ip> created, nothing below import (D10)" "yes:" \
    "$(is_dir "$WS/src/hdl/ai/v_src/cpu/t_cl_win/include"):$(ls -d "$WS"/src/hdl/import/*/*/t_cl_win 2>/dev/null)"
check_hdl_vars "command line wins (D10)" "$WS/ip_projects/t_cl_win/Makefile" t_cl_win ai cpu
# make ip called from another make: the values on the command line of
# the calling make (passed through MAKEFLAGS), and on the command line
# of the recipe.
cat > "$TMP/outer.mk" <<'EOF'
sub_flags:
	@$(MAKE) -C "$(OUTER_WS)" --no-print-directory ip NAME=t_sub_f
sub_args:
	@$(MAKE) -C "$(OUTER_WS)" --no-print-directory ip NAME=t_sub_a CATEGORY=mem KIND=import
EOF
expect_ok "make ip from another make with CATEGORY=cpu KIND=ai on that make's command line (D10)" \
    make -f "$TMP/outer.mk" --no-print-directory sub_flags OUTER_WS="$WS" CATEGORY=cpu KIND=ai
expect_eq "make ip from another make (command line of the caller): ai/{v_src,vhd_src}/cpu/<ip> created (D10)" \
    "yes yes" "$(is_dir "$WS/src/hdl/ai/v_src/cpu/t_sub_f/include") $(is_dir "$WS/src/hdl/ai/vhd_src/cpu/t_sub_f")"
expect_ok "make ip from another make with CATEGORY and KIND on the recipe's command line (D10)" \
    make -f "$TMP/outer.mk" --no-print-directory sub_args OUTER_WS="$WS"
expect_eq "make ip from another make (recipe command line): import/{v_src,vhd_src}/mem/<ip> created (D10)" \
    "yes yes" "$(is_dir "$WS/src/hdl/import/v_src/mem/t_sub_a/include") $(is_dir "$WS/src/hdl/import/vhd_src/mem/t_sub_a")"
# D13 (documented limit): values in a MAKEFLAGS taken from the
# environment count as the command line; make ip accepts them and still
# prints the tracked-kind notice for KIND=ai.
expect_ok "D13 limit: KIND=ai CATEGORY=cpu in an environment MAKEFLAGS accepted as the command line" \
    env MAKEFLAGS="KIND=ai CATEGORY=cpu" make -C "$WS" --no-print-directory ip NAME=t_env_mf
expect_eq "D13 limit: MAKEFLAGS KIND=ai prints the notice that the sources are tracked and uploaded (D10, D13)" \
    "yes yes yes:yes" "$(notice_words "$OUT"):$(is_dir "$WS/src/hdl/ai/v_src/cpu/t_env_mf/include")"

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
expect_fail "unresolved placeholder rejected" "Unresolved template placeholders" mk ip NAME=t_bad CATEGORY=cpu
expect_fail "unresolved placeholder rejected (KIND=ai)" "Unresolved template placeholders" \
    mk ip NAME=t_bad CATEGORY=mem KIND=ai
expect_fail "unresolved placeholder rejected (KIND=import, new category directory)" \
    "Unresolved template placeholders" mk ip NAME=t_bad CATEGORY=bus KIND=import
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
expect_fail "no ip_projects/: invalid name rejected" "Invalid project name" mk_in "$WSN" ip NAME=1bad CATEGORY=cpu
expect_fail "no ip_projects/: reserved name rejected" "[Rr]eserved" mk_in "$WSN" ip NAME=common CATEGORY=cpu
# B3: refusals in a workspace without ip_projects/ and without
# src/hdl/private/ leave no project and no parent directory.
expect_cat_refused "no ip_projects/: CATEGORY missing" mk_in "$WSN" ip NAME=t_m5
expect_cat_refused "no ip_projects/: CATEGORY unknown" mk_in "$WSN" ip NAME=t_m5 CATEGORY=dsp
expect_cat_refused "no ip_projects/: CATEGORY unknown with KIND=ai" mk_in "$WSN" ip NAME=t_m5 CATEGORY=dsp KIND=ai
expect_kind_refused "no ip_projects/: KIND unknown" mk_in "$WSN" ip NAME=t_m5 CATEGORY=cpu KIND=enc
expect_kind_refused "no ip_projects/: KIND in upper case" mk_in "$WSN" ip NAME=t_m5 CATEGORY=cpu KIND=AI
echo 'value @UNKNOWN_KEY@' > "$WSN/common/templates/ip_project/bad.txt"
expect_fail "no ip_projects/: failed make ip" "Unresolved template placeholders" \
    mk_in "$WSN" ip NAME=t_m5 CATEGORY=cpu
expect_fail "no ip_projects/: failed make ip KIND=ai" "Unresolved template placeholders" \
    mk_in "$WSN" ip NAME=t_m5 CATEGORY=mem KIND=ai
rm -f "$WSN/common/templates/ip_project/bad.txt"
expect_eq "no ip_projects/: failed runs leave no ip_projects/" "" "$(ls -d "$WSN/ip_projects" 2>/dev/null)"
expect_eq "no ip_projects/: failed runs leave the workspace src unchanged" "$SRCB" \
    "$(tree_checksum "$WSN/src")"
expect_eq "no ip_projects/: failed runs leave no src/hdl/private/ and no language directory (B3)" "" \
    "$(ls -d "$WSN/src/hdl/private" "$WSN/src/hdl/ai/v_src" "$WSN/src/hdl/ai/vhd_src" \
        "$WSN/src/fw/t_m5" 2>/dev/null)"
expect_ok "no ip_projects/: make ip" mk_in "$WSN" ip NAME=t_m5 CATEGORY=cpu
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
expect_fail "only .gitkeep: failed make ip" "Unresolved template placeholders" \
    mk_in "$WSK" ip NAME=t_m5 CATEGORY=cpu
rm -f "$WSK/common/templates/ip_project/bad.txt"
expect_eq "only .gitkeep: failed make ip leaves ip_projects/ unchanged" "$KEEPB" \
    "$(tree_checksum "$WSK/ip_projects")"
expect_eq "only .gitkeep: failed make ip leaves the workspace src unchanged" "$SRCB" \
    "$(tree_checksum "$WSK/src")"
expect_ok "only .gitkeep: make ip" mk_in "$WSK" ip NAME=t_m5 CATEGORY=cpu
# R3: make ip creates src/hdl/private/{v_src,vhd_src}/<category>/<ip>/
# in a workspace that has no src/hdl/private/, and git status shows
# nothing below it.
expect_eq "make ip without src/hdl/private/: v_src/cpu/<ip>/include/ and vhd_src/cpu/<ip>/ created (R3, A2)" \
    "yes yes" \
    "$(is_dir "$WSK/src/hdl/private/v_src/cpu/t_m5/include") $(is_dir "$WSK/src/hdl/private/vhd_src/cpu/t_m5")"
expect_eq "make ip without src/hdl/private/: git status lists nothing below src/hdl/private/ (R3)" "" \
    "$(git -C "$WSK" status --short --untracked-files=all | grep -F 'src/hdl/private')"
expect_ignored "make ip KIND=private: its .gitkeep files are ignored (A5)" "$WSK" yes \
    src/hdl/private/v_src/cpu/t_m5/include/.gitkeep src/hdl/private/vhd_src/cpu/t_m5/.gitkeep
expect_eq "only .gitkeep: .gitkeep kept, project added" "$(lines .gitkeep t_m5)" \
    "$(ls -A "$WSK/ip_projects" | LC_ALL=C sort)"
expect_eq "only .gitkeep: .gitkeep still empty" "0" "$(wc -c <"$WSK/ip_projects/.gitkeep" | tr -d ' ')"
dry_adds "$WSK" >"$TMP/m5_add1.txt"
LC_ALL=C comm -13 "$TMP/m5_add0.txt" "$TMP/m5_add1.txt" >"$TMP/m5_new.txt"
# git does not enter src/hdl/private/ (R1; SR-001 for <ip>/): only
# the src/fw/<ip> skeleton is tracked, its two .gitkeep files (C1, E1).
expect_eq "git add -A (dry run): IP workspace sources tracked as skeleton only, src/fw/<ip>/{common,standalone} (C1, E1)" \
    "$(lines src/fw/t_m5/common/.gitkeep src/fw/t_m5/standalone/.gitkeep)" \
    "$(grep -v '^ip_projects/' "$TMP/m5_new.txt")"
# The IP project rows compare with the clean copy below.

# A5: make ip KIND=ai and KIND=import create .gitkeep files that git
# tracks (git add -A, dry run; check-ignore); git-commit accepts them
# (test_git_workflow.sh).
for kc in ai:mem import:bus; do
    k="${kc%%:*}"; c="${kc#*:}"; n="t_g${k}"
    dry_adds "$WSK" >"$TMP/m5_k0.txt"
    expect_ok "only .gitkeep: make ip KIND=$k CATEGORY=$c" mk_in "$WSK" ip NAME="$n" CATEGORY="$c" KIND="$k"
    dry_adds "$WSK" >"$TMP/m5_k1.txt"
    expect_eq "git add -A (dry run): make ip KIND=$k adds its two .gitkeep files and those of src/fw/<ip> (A5, C1, E1)" \
        "$(lines "src/fw/$n/common/.gitkeep" "src/fw/$n/standalone/.gitkeep" \
            "src/hdl/$k/v_src/$c/$n/include/.gitkeep" "src/hdl/$k/vhd_src/$c/$n/.gitkeep")" \
        "$(LC_ALL=C comm -13 "$TMP/m5_k0.txt" "$TMP/m5_k1.txt" | grep -v '^ip_projects/')"
    expect_ignored "make ip KIND=$k: its .gitkeep files are not ignored (A5)" "$WSK" no \
        "src/hdl/$k/v_src/$c/$n/include/.gitkeep" "src/hdl/$k/vhd_src/$c/$n/.gitkeep"
done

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
    mkdir -p "$(dirname "$d/$f")"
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
fail_clean "src/fw a regular file (make ip)" "$TMP/ws_fwfile" src/fw ip NAME=t_fw CATEGORY=cpu
fail_clean "src/hdl/private a regular file (make ip)" "$TMP/ws_pvfile" src/hdl/private ip NAME=t_pv CATEGORY=cpu
# A2: the language directories and the category level of the new
# layout. Whichever of v_src/ and vhd_src/ the run makes first, one
# of the two rows fails after the other tree was made.
fail_clean "src/hdl/private/v_src a regular file (make ip, A2)" "$TMP/ws_vfile" src/hdl/private/v_src \
    ip NAME=t_vf CATEGORY=bus
fail_clean "src/hdl/private/vhd_src a regular file (make ip, A2)" "$TMP/ws_hfile" src/hdl/private/vhd_src \
    ip NAME=t_hf CATEGORY=bus
fail_clean "src/hdl/private/vhd_src/<category> a regular file (make ip, A2)" "$TMP/ws_cfile" \
    src/hdl/private/vhd_src/mem ip NAME=t_cf CATEGORY=mem
fail_clean "src/hdl/ai a regular file (make ip KIND=ai, A2)" "$TMP/ws_aifile" src/hdl/ai \
    ip NAME=t_ai CATEGORY=cpu KIND=ai
fail_clean "src/hdl/import/vhd_src a regular file (make ip KIND=import, A2)" "$TMP/ws_ihfile" \
    src/hdl/import/vhd_src ip NAME=t_ih CATEGORY=peripheral KIND=import
fail_clean "src/app a regular file (make project)" "$TMP/ws_appfile" src/app \
    project NAME=t_ap BOARD=zedboard

# SR2-010: on a failure after source directories were made, the
# run removes only what it wrote: a directory that meanwhile got
# another file stays (with its parents), with a warning; the other
# directories it made are removed. A mkdir shim lets the first
# source directory of the second kind (the HDL directories
# src/hdl/private/{v_src,vhd_src}/cpu/<ip>, or src/fw/<ip> with its
# platform directories) fail, after dropping a file into the
# directory last made of the first kind (as a concurrent run would).
# The shim records every directory argument of a call: a guard in
# case the generator passes several directories to one mkdir call
# (today it makes one directory per call; C1).
WSR="$TMP/ws_sr10"
m5_ws "$WSR" yes
mkdir -p "$WSR/projects" "$TMP/shim_mkdir"
REAL_MKDIR="$(command -v mkdir)"
cat >"$TMP/shim_mkdir/mkdir" <<EOF
#!/bin/sh
for a in "\$@"; do last="\$a"; done
case "\$last" in
    *src/hdl/private/v_src/cpu/t_sr|*src/hdl/private/v_src/cpu/t_sr/*) kind=hdl ;;
    *src/hdl/private/vhd_src/cpu/t_sr|*src/hdl/private/vhd_src/cpu/t_sr/*) kind=hdl ;;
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
for a in "\$@"; do
    case "\$a" in -*) ;; /*) echo "\$a" ;; *) echo "\$(pwd)/\$a" ;; esac
done >>"$TMP/sr10_state"
EOF
chmod +x "$TMP/shim_mkdir/mkdir"
(cd "$WSR" && find src -print | LC_ALL=C sort) >"$TMP/sr10_before.txt"
PB10="$(tree_checksum "$WSR/ip_projects"; tree_checksum "$WSR/projects")"
expect_fail "make ip fails when a source directory cannot be made (SR2-010)" \
    "Cannot create source directory" env PATH="$TMP/shim_mkdir:$PATH" \
    make -C "$WSR" --no-print-directory ip NAME=t_sr CATEGORY=cpu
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

# C1, E1: a run that fails while making src/fw/<ip>/common/ or
# src/fw/<ip>/standalone/ leaves nothing of src/fw/<ip>/ (rollback):
# src/ and the project directories stay as before. A mkdir shim
# refuses that directory in any argument of a call.
# fw_fail <label> <workspace> <ip> <platform directory>
fw_fail() {
    local label="$1" d="$2" n="$3" sub="$4" pb sb rc=0
    m5_ws "$d" yes
    mkdir -p "$d/projects" "$TMP/shim_fw_$sub"
    rm -f "$TMP/fw_hit_$sub"
    cat >"$TMP/shim_fw_$sub/mkdir" <<EOF
#!/bin/sh
for a in "\$@"; do
    case "\$a" in
        *src/fw/$n/$sub|*src/fw/$n/$sub/*)
            echo "\$a" >>"$TMP/fw_hit_$sub"
            echo "mkdir shim: failing on \$a" >&2
            exit 1 ;;
    esac
done
exec "$REAL_MKDIR" "\$@"
EOF
    chmod +x "$TMP/shim_fw_$sub/mkdir"
    pb="$(tree_checksum "$d/ip_projects"; tree_checksum "$d/projects")"
    sb="$(tree_checksum "$d/src")"
    env PATH="$TMP/shim_fw_$sub:$PATH" make -C "$d" --no-print-directory ip NAME="$n" CATEGORY=cpu \
        >"$TMP/fw_fail_$sub.txt" 2>&1 || rc=$?
    expect_eq "$label: make ip fails (C1, E1)" "failed" "$([[ "$rc" != 0 ]] && echo failed || echo "exit 0")"
    expect_ok "fixture: the shim refused src/fw/<ip>/$sub" test -s "$TMP/fw_hit_$sub"
    expect_grep "$label: message names src/fw/<ip>/ (C1, E1)" \
        "Cannot create source directory: (.*/)?src/fw/$n/\$" "$TMP/fw_fail_$sub.txt"
    expect_eq "$label: nothing of src/fw/<ip>/ left (C1, E1)" "" "$(ls -d "$d/src/fw/$n" 2>/dev/null)"
    expect_eq "$label: src/ unchanged (C1, E1)" "$sb" "$(tree_checksum "$d/src")"
    expect_eq "$label: ip_projects/ and projects/ unchanged (C1, E1)" "$pb" \
        "$(tree_checksum "$d/ip_projects"; tree_checksum "$d/projects")"
}
fw_fail "src/fw/<ip>/common cannot be made" "$TMP/ws_fwc" t_fwc common
fw_fail "src/fw/<ip>/standalone cannot be made" "$TMP/ws_fws" t_fws standalone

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
expect_ok "clean copy: make ip" make -C "$WSC" --no-print-directory ip NAME=t_ip CATEGORY=peripheral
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
# Ignored directories and files of the full checkout only: also the
# new layout of src/hdl/private/, the earlier layout below import/
# and ai/, and files directly below a kind (A5).
for f in src/hdl/private/x/v_src/x.sv src/hdl/private/x/v_src/include/x.svh \
    src/hdl/private/v_src/cpu/x/x.sv src/hdl/private/v_src/common/include/x.svh \
    src/hdl/private/vhd_src/mem/x/x.vhd src/hdl/import/old/v_src/o.sv src/hdl/ai/old/vhd_src/o.vhd \
    src/hdl/import/o.sv src/hdl/ai/o.v \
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
    "$(grep -E '── (empty_dir|old_ip|old|rtl_common|t_gone|x|o\.sv|o\.v)$' "$WST/TREE.md")"
expect_eq "make tree: src/hdl/private/ not named (R1)" "" "$(grep -E '── private$' "$WST/TREE.md")"

expect_ok "make ip with ignored template directories present" mk_in "$WST" ip NAME=t_tr CATEGORY=cpu
expect_ok "make ip in the clean clone" mk_in "$WTC" ip NAME=t_tr CATEGORY=cpu
# R3: in the clean clone (no src/hdl/private/) make ip creates
# src/hdl/private/{v_src,vhd_src}/<category>/<ip>/, git status shows
# nothing below it, and make tree does not name it.
expect_eq "clean clone: make ip creates src/hdl/private/{v_src/cpu/<ip>/include,vhd_src/cpu/<ip>}/ (R3, A2)" \
    "yes yes" \
    "$(is_dir "$WTC/src/hdl/private/v_src/cpu/t_tr/include") $(is_dir "$WTC/src/hdl/private/vhd_src/cpu/t_tr")"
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
expect_fail "make ip NAME=obj_dir refused (CR2-004)" "$IGN_MSG" mk_in "$WSI" ip NAME=obj_dir CATEGORY=cpu
expect_fail "make project NAME=verilator_out refused (CR2-004)" "$IGN_MSG" \
    mk_in "$WSI" project NAME=verilator_out BOARD=zedboard
expect_fail "make ip NAME=verilator_out refused (CR2-004)" "$IGN_MSG" mk_in "$WSI" ip NAME=verilator_out CATEGORY=cpu
expect_fail "make project NAME=obj_dir refused (CR2-004)" "$IGN_MSG" \
    mk_in "$WSI" project NAME=obj_dir BOARD=zedboard
expect_eq "ignored project names: ip_projects/ and projects/ unchanged" "$IGB" \
    "$(tree_checksum "$WSI/ip_projects"; tree_checksum "$WSI/projects")"
expect_eq "ignored project names: workspace src unchanged" "$SRCB" "$(tree_checksum "$WSI/src")"
expect_ok "ordinary IP name accepted in the git workspace" mk_in "$WSI" ip NAME=t_ok CATEGORY=cpu
expect_file "ordinary IP name: project created" "$WSI/ip_projects/t_ok/Makefile"
expect_ok "ordinary project name accepted in the git workspace" \
    mk_in "$WSI" project NAME=t_oks BOARD=zedboard
expect_file "ordinary project name: project created" "$WSI/projects/t_oks/Makefile"

# ============================================================
# Category List (one place, B2)
# ============================================================
# make ip reads the categories from common/scripts/
# hdl_categories.txt (one name per line). Only the copy in a
# temporary workspace is changed.

WSCAT="$TMP/ws_cat"
m5_ws "$WSCAT" yes
CATF="$WSCAT/common/scripts/hdl_categories.txt"
cp "$CATF" "$TMP/cats.orig" 2>/dev/null || : > "$TMP/cats.orig"
expect_eq "category list: hdl_categories.txt holds exactly cpu, bus, peripheral, mem (B2)" \
    "$(lines bus cpu mem peripheral)" "$(grep -v '^[[:space:]]*$' "$TMP/cats.orig" | LC_ALL=C sort)"
expect_eq "category list: a non-empty file with one lower-case name per line (B2)" "non-empty:" \
    "$([[ -s "$CATF" ]] && echo non-empty):$(grep -vE '^[a-z]+$' "$TMP/cats.orig")"
SRCB="$(tree_checksum "$WSCAT/src")"
expect_cat_refused "category list: dsp refused while not in the list" \
    mk_in "$WSCAT" ip NAME=t_dsp CATEGORY=dsp
expect_eq "category list: refused dsp created nothing" "$SRCB" "$(tree_checksum "$WSCAT/src")"
{ grep . "$TMP/cats.orig"; echo dsp; } > "$CATF"
expect_listed_refusal "category list: the refusal shows the list of the file, dsp included (B2)" \
    "CATEGORY cpu bus peripheral mem dsp" mk_in "$WSCAT" ip NAME=t_x CATEGORY=xyz
expect_ok "category list: dsp added to the list, make ip accepts it (one place, B2)" \
    mk_in "$WSCAT" ip NAME=t_dsp CATEGORY=dsp
expect_eq "category list: CATEGORY=dsp creates v_src/dsp/<ip>/include and vhd_src/dsp/<ip> (B2)" "yes yes" \
    "$(is_dir "$WSCAT/src/hdl/private/v_src/dsp/t_dsp/include") $(is_dir "$WSCAT/src/hdl/private/vhd_src/dsp/t_dsp")"
check_hdl_vars "category list: CATEGORY=dsp" "$WSCAT/ip_projects/t_dsp/Makefile" t_dsp private dsp
grep -vx 'mem' "$TMP/cats.orig" > "$CATF"
SRCB="$(tree_checksum "$WSCAT/src")"
expect_cat_refused "category list: mem removed from the list, make ip refuses it (one place, B2)" \
    mk_in "$WSCAT" ip NAME=t_mem CATEGORY=mem
expect_eq "category list: refused mem created no project" "" "$(ls -d "$WSCAT/ip_projects/t_mem" 2>/dev/null)"
expect_eq "category list: refused mem created nothing below src/" "$SRCB" "$(tree_checksum "$WSCAT/src")"
cp "$TMP/cats.orig" "$CATF"

# D6: a list that is missing, unreadable, or holds no name stops
# make ip with a non-zero exit and a message naming the file; make
# ip creates nothing. Blank lines are ignored.
IPB="$(tree_checksum "$WSCAT/ip_projects")"
SRCB="$(tree_checksum "$WSCAT/src")"
# d6_refused <name>: make ip CATEGORY=cpu is refused with the list
# file named, and nothing is created.
d6_refused() {
    expect_fail "$1: make ip refused, message names the file (D6)" 'hdl_categories\.txt' \
        mk_in "$WSCAT" ip NAME=t_d6 CATEGORY=cpu
    expect_eq "$1: no 'Unknown CATEGORY', 'Allowed categories', or 'CATEGORY is required' after the list refusal (D6, CR-B-103)" "" \
        "$(grep -E 'Unknown CATEGORY|Allowed categories|CATEGORY is required' "$OUT")"
    expect_eq "$1: no project created (D6)" "" "$(ls -d "$WSCAT/ip_projects/t_d6" 2>/dev/null)"
    expect_eq "$1: ip_projects/ unchanged (D6)" "$IPB" "$(tree_checksum "$WSCAT/ip_projects")"
    expect_eq "$1: src/ unchanged (D6)" "$SRCB" "$(tree_checksum "$WSCAT/src")"
}
rm -f "$CATF"
d6_refused "category list missing"
cp "$TMP/cats.orig" "$CATF"
chmod 000 "$CATF"
if [[ -r "$CATF" ]]; then
    echo "[NOT TESTED] category list unreadable (D6): the file stays readable for this user."
else
    d6_refused "category list unreadable"
fi
chmod 644 "$CATF"
: > "$CATF"
d6_refused "category list empty file"
printf '\n\n\n' > "$CATF"
d6_refused "category list with blank lines only"
printf '  \n\t\n \t \n' > "$CATF"
d6_refused "category list with white-space-only lines"
# Blank lines among the names are ignored.
# shellcheck disable=SC2046
printf '\n%s\n\n%s\n\n\n%s\n%s\n\n' $(grep . "$TMP/cats.orig") > "$CATF"
expect_listed_refusal "category list with blank lines: the refusal lists the four names (D6)" \
    "CATEGORY cpu bus peripheral mem" mk_in "$WSCAT" ip NAME=t_x CATEGORY=xyz
expect_ok "category list with blank lines: make ip CATEGORY=mem accepted (D6)" \
    mk_in "$WSCAT" ip NAME=t_blank CATEGORY=mem
expect_eq "category list with blank lines: v_src/mem/<ip>/include and vhd_src/mem/<ip> created (D6)" "yes yes" \
    "$(is_dir "$WSCAT/src/hdl/private/v_src/mem/t_blank/include") $(is_dir "$WSCAT/src/hdl/private/vhd_src/mem/t_blank")"
cp "$TMP/cats.orig" "$CATF"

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
    grep -qF 'hdl_categories.txt' "$1" || echo "list file not named"
    if grep -qi 'qzxv' "$1"; then echo "content of the list printed"; fi
    if grep -qF "'$3'" "$1"; then echo "reserved name '$3' printed"; fi
}
# Each case through make ip CATEGORY=cpu: a non-zero exit, the list
# file named, nothing created, no content of the list.
D9N=0
for c in $D9_CASES; do
    D9N=$((D9N+1))
    d9_list "$CATF" "$c"
    IPB="$(tree_checksum "$WSCAT/ip_projects")"
    SRCB="$(tree_checksum "$WSCAT/src")"
    RC=0
    mk_in "$WSCAT" ip NAME="t_d9_$D9N" CATEGORY=cpu >"$TMP/d9_ip.txt" 2>&1 || RC=$?
    D9P="$(d9_problems "$TMP/d9_ip.txt" "$RC" "$c")"
    if grep -qE 'Unknown CATEGORY|Allowed categories|CATEGORY is required' "$TMP/d9_ip.txt"; then
        D9P="$D9P generator-category-refusal"
    fi
    [[ "$(tree_checksum "$WSCAT/ip_projects")" == "$IPB" ]] || D9P="$D9P ip_projects-changed"
    [[ "$(tree_checksum "$WSCAT/src")" == "$SRCB" ]] || D9P="$D9P src-changed"
    { echo "problems: $D9P"; cat "$TMP/d9_ip.txt"; } >"$OUT"
    if [[ -z "$D9P" ]]; then
        report ok "category list refused ($c): make ip fails closed, file named, nothing created, no content, no CATEGORY refusal (D9)"
    else
        report fail "category list refused ($c): make ip fails closed, file named, nothing created, no content, no CATEGORY refusal (D9)"
    fi
done
rm -rf "$CATF"
cp "$TMP/cats.orig" "$CATF"

# D9: the one reader, common/scripts/hdl_categories.sh (no
# arguments): the validated names on stdout, one per line, in file
# order; a refused list: nothing on stdout, a non-zero exit, a
# message naming the file and never the content of a line.
RDR="$WSCAT/common/scripts/hdl_categories.sh"
# rdr_run: run the reader from another directory; RC, $TMP/r_out, $TMP/r_err.
rdr_run() { RC=0; (cd "$TMP" && "$RDR") >"$TMP/r_out" 2>"$TMP/r_err" || RC=$?; }
rdr_run
expect_eq "reader: the list prints exactly its names in file order, exit 0 (D9)" \
    "0:$(grep . "$TMP/cats.orig")" "$RC:$(cat "$TMP/r_out")"
expect_eq "reader: the list prints cpu, bus, peripheral, mem (B2, D9)" "$(lines cpu bus peripheral mem)" \
    "$(cat "$TMP/r_out")"
# shellcheck disable=SC2046
printf '\n%s\n\n  \n%s\n\t\n%s\n%s\n\n' $(grep . "$TMP/cats.orig") > "$CATF"
rdr_run
expect_eq "reader: blank and white-space-only lines ignored (D6, D9)" \
    "0:$(grep . "$TMP/cats.orig")" "$RC:$(cat "$TMP/r_out")"
printf '%s\n' zeta alpha m_2 > "$CATF"
rdr_run
expect_eq "reader: names printed in file order, not sorted (D9)" "0:$(lines zeta alpha m_2)" \
    "$RC:$(cat "$TMP/r_out")"
printf 'cpu\nbus\nperipheral\nmem' > "$CATF"
rdr_run
expect_eq "reader: a last line without a final newline is read, the four names printed (CR-B-104)" \
    "0:$(lines cpu bus peripheral mem)" "$RC:$(cat "$TMP/r_out")"
cp "$TMP/cats.orig" "$CATF"
for c in missing unreadable empty blank $D9_CASES; do
    case "$c" in
        missing) rm -f "$CATF" ;;
        unreadable) cp "$TMP/cats.orig" "$CATF"; chmod 000 "$CATF"
            if [[ -r "$CATF" ]]; then
                chmod 644 "$CATF"
                echo "[NOT TESTED] reader with an unreadable list: the file stays readable for this user."
                continue
            fi ;;
        empty) : >"$CATF" ;;
        blank) printf '\n  \n\t\n\n' >"$CATF" ;;
        *) d9_list "$CATF" "$c" ;;
    esac
    rdr_run
    [[ "$c" != unreadable ]] || chmod 644 "$CATF"
    cat "$TMP/r_out" "$TMP/r_err" >"$TMP/r_all"
    D9P="$(d9_problems "$TMP/r_all" "$RC" "$c")"
    [[ ! -s "$TMP/r_out" ]] || D9P="$D9P stdout-not-empty"
    { echo "problems: $D9P"; echo "--- stdout"; cat "$TMP/r_out"; echo "--- stderr"; cat "$TMP/r_err"; } >"$OUT"
    if [[ -z "$D9P" ]]; then
        report ok "reader: list refused ($c): non-zero exit, nothing on stdout, file named, no content (D9)"
    else
        report fail "reader: list refused ($c): non-zero exit, nothing on stdout, file named, no content (D9)"
    fi
    rm -rf "$CATF"
    cp "$TMP/cats.orig" "$CATF"
done

# ============================================================
# Summary
# ============================================================

echo
echo "Project Generator Test: $PASS passed, $FAIL failed"
if (( FAIL > 0 )); then
    exit 1
fi
