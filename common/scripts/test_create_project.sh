#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Workspace Project Generator Regression Test
# ============================================================
# Runs make ip / make project and the shared project make
# rules in a temporary copy of the workspace (Makefile,
# common/, the board settings boards/*/*/config.tcl). The
# workspace src/ skeleton is created at runtime; the real
# src/ is never copied. The real workspace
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
# make ip refuses a workspace inside another git working tree or
# below a .git entry that git cannot use (private_root.sh): stop
# before any row.
"$SCRIPT_DIR/test_preflight.sh" "$TMP" || exit 1

unset NAME BOARD PART VERSION VIVADO_VERSION CATEGORY KIND LOCAL ENC STEP MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
unset RTL_VIVADO_LOG_DIR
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

# Upload rules I5 (requirements v2): the notice of make ip per kind.
# notice_line <kind> <category> <ip>: the expected line.
notice_line() {
    case "$1" in
        private) printf '%s' "[INFO] KIND=private: src/hdl/private/ is never uploaded; ip_projects/private/$2/$3/ and src/fw/private/$2/$3/ are uploaded with the repository." ;;
        ai) printf '%s' "[INFO] KIND=ai: everything is uploaded with the repository: src/hdl/ai/{v_src,vhd_src}/$2/$3/, ip_projects/ai/$2/$3/ and src/fw/ai/$2/$3/; hand-written design code belongs to KIND=private." ;;
        import) printf '%s' "[INFO] KIND=import: nothing is uploaded until '$3' is in the import list common/scripts/upload_imports.conf (then run make git-upload-list): src/hdl/import/{v_src,vhd_src}/$2/$3/, ip_projects/import/$2/$3/ and src/fw/import/$2/$3/; hand-written design code belongs to KIND=private." ;;
    esac
}
# check_notice <label> <output file> <kind> <category> <ip>: the
# notice of the kind once, no notice of another kind, and no
# "tracked and uploaded" sentence (upload rules I5).
check_notice() {
    local k other=""
    expect_eq "$1: the notice of KIND=$3 once (upload rules I5)" 1 \
        "$(grep -cxF -- "$(notice_line "$3" "$4" "$5")" "$2")"
    for k in private ai import; do
        if [[ "$k" != "$3" ]] && grep -qF "[INFO] KIND=$k: " "$2"; then other="$other $k"; fi
    done
    expect_eq "$1: no notice of another kind (upload rules I5)" "" "$other"
    expect_eq "$1: no 'tracked and uploaded' sentence (upload rules I5)" "" \
        "$(grep -iF 'tracked and uploaded' "$2")"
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

# fw_entries <workspace> <kind>/<category>/<ip>: every path
# (directories too) below src/fw/<kind>/<category>/<ip>/, sorted
# (upload rules R1).
fw_entries() { (cd "$1/src/fw/$2" 2>/dev/null && find . -mindepth 1 -print | LC_ALL=C sort); }
# C1, E1: what make ip creates below src/fw/<kind>/<category>/<ip>/.
FW_NEW="./common
./common/.gitkeep
./standalone
./standalone/.gitkeep"

# Upload rules R1: a stage directory may sit at the kind, category,
# or project level below ip_projects/ (depth 1 to 3).
no_stage_left() {
    [[ -z "$(find "$WS/ip_projects" -mindepth 1 -maxdepth 3 -name '.*' ! -name .gitkeep)" &&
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

# check_ip_tracking <label> <.gitignore> [<project path> [<root
# .gitignore>]]: IP project .gitignore at <project path> (default
# ip_projects/private/peripheral/t_ip, upload rules R1) of the one
# repository, alone and below the workspace .gitignore (default the
# shipped one). In the one repository the project .gitignore always
# sits below the workspace .gitignore, which alone decides below
# src/hdl (SR-001): the src/hdl rows run with the workspace
# .gitignore only.
check_ip_tracking() {
    local label="$1" repo mode d="${3:-ip_projects/private/peripheral/t_ip}" root_gi="${4:-$RTL_ROOT/.gitignore}" r
    r="$d/src/hdl"
    for mode in alone root; do
        repo="$TMP/track_$RANDOM$RANDOM"
        mkdir -p "$repo/$d" && git init -q "$repo"
        [[ "$mode" == root ]] && cp "$root_gi" "$repo/.gitignore"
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

# check_ip_all_ignored <label> <.gitignore> <project path>: below the
# shipped workspace .gitignore every file of the project is ignored
# (an imported IP that is not in the import list, upload rules R2).
check_ip_all_ignored() {
    local label="$1" repo d="$3" r="$3/src/hdl"
    repo="$TMP/track_$RANDOM$RANDOM"
    mkdir -p "$repo/$d" && git init -q "$repo"
    cp "$RTL_ROOT/.gitignore" "$repo/.gitignore"
    cp "$2" "$repo/$d/.gitignore"
    expect_ignored "$label tracking (shipped root, not in the import list): every project file ignored (upload rules R2)" \
        "$repo" yes $d/Makefile $d/.gitignore $d/README.md $d/TREE.md $d/vivado/config.tcl $d/src/tb/tb.sv \
        $d/src/drivers/drv.c $d/docs/SPEC.md $d/package/config.tcl $d/reports/sim/SUMMARY.md $r/.gitkeep
}

# listed_gitignore <out> <import names> <release names>: the root
# .gitignore that make git-upload-list writes for these lists (upload
# rules I3), made in a scratch git copy of the workspace (Makefile,
# .gitignore, common/).
listed_gitignore() {
    local d="$TMP/glw_$RANDOM$RANDOM" n
    mkdir -p "$d"
    cp "$RTL_ROOT/Makefile" "$RTL_ROOT/.gitignore" "$d/"
    cp -R "$RTL_ROOT/common" "$d/"
    git init -q "$d"
    : >"$d/common/scripts/upload_imports.conf"
    : >"$d/common/scripts/upload_releases.conf"
    for n in $2; do echo "$n" >>"$d/common/scripts/upload_imports.conf"; done
    for n in $3; do echo "$n" >>"$d/common/scripts/upload_releases.conf"; done
    make -C "$d" --no-print-directory git-upload-list >"$TMP/glw_out.txt" 2>&1 ||
        { cat "$TMP/glw_out.txt"; return 1; }
    cp "$d/.gitignore" "$1"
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

# copy_boards <dir>: the board settings only. Vendor material
# kept beside them (constraint files, schematics, archives) stays
# out of the test workspaces.
copy_boards() {
    local f d
    for f in "$RTL_ROOT"/boards/*/*/config.tcl; do
        [[ -f "$f" ]] || continue
        d="$1/${f#"$RTL_ROOT"/}"
        mkdir -p "${d%/*}"
        cp "$f" "$d"
    done
}

# ============================================================
# Setup
# ============================================================

echo "[INFO] Temporary workspace: $TMP"

mkdir -p "$WS/ip_projects" "$WS/projects" "$WS/local"
cp "$RTL_ROOT/Makefile" "$WS/"
cp -R "$RTL_ROOT/common" "$WS/"
copy_boards "$WS"
mk_skeleton "$WS"

# Upload rules I3: the root .gitignore with t_ip in the import list.
GI_LISTED_T_IP="$TMP/gi_listed_t_ip"
listed_gitignore "$GI_LISTED_T_IP" t_ip "" >"$OUT" 2>&1 ||
    { cat "$OUT"; echo "[ERROR] fixture: make git-upload-list failed."; exit 1; }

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
    # Upload rules A5: the repository holds no IP, only .gitkeep files
    # below ip_projects/ and src/fw/ (a count, any letter case).
    if [[ "$pv_rc" == 0 ]]; then
        pv_ipf="$(tr '\0' '\n' <"$TMP/ls_c.bin" | LC_ALL=C grep -i -E '^(ip_projects|src/fw)/' |
            LC_ALL=C grep -v -E '(^|/)\.gitkeep$' | grep -c .)"
    else
        pv_ipf="$pv_priv"
    fi
    expect_eq "repository: files other than .gitkeep tracked below ip_projects/ and src/fw/ (count, upload rules A5)" \
        "0" "$pv_ipf"
else
    echo "[NOT TESTED] Tracked skeleton of the repository: not a git work tree."
fi

# ============================================================
# IP Project
# ============================================================

IP="$WS/ip_projects/private/peripheral/t_ip"
SRC0="$(src_files)"
expect_ok "make ip creates project" mk ip NAME=t_ip CATEGORY=peripheral
expect_eq "ip file list matches template" "$(expected_list ip_project "$WS")" "$(file_list "$IP")"
check_layout "ip" ip "$IP"
expect_grep "ip Makefile name" '^PROJECT_NAME := t_ip$' "$IP/Makefile"
# Upload rules R1, I5 (changed-rows.md): the project sits four levels
# below the workspace root.
expect_grep "ip Makefile includes ip.mk four levels up" \
    '^include \$\(dir \$\(abspath \$\(lastword \$\(MAKEFILE_LIST\)\)\)\)\.\./\.\./\.\./\.\./common/make/ip\.mk$' "$IP/Makefile"
# A3: HDL_KIND (default private) and HDL_CATEGORY in the Makefile,
# once each; the HDL_FILES example uses the same values.
check_hdl_vars "ip (KIND default)" "$IP/Makefile" t_ip private peripheral
check_ip_tracking "ip" "$IP/.gitignore"
# Upload rules R2: an ai project is tracked under the same rules with
# the shipped .gitignore; an imported one only when it is in the import
# list, else every file of it is ignored.
check_ip_tracking "ip (ai)" "$IP/.gitignore" ip_projects/ai/mem/t_ip
check_ip_tracking "ip (import, listed)" "$IP/.gitignore" ip_projects/import/bus/t_ip "$GI_LISTED_T_IP"
check_ip_all_ignored "ip (import)" "$IP/.gitignore" ip_projects/import/bus/t_ip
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
    "$(lines ./fw/private/peripheral/t_ip/common/.gitkeep ./fw/private/peripheral/t_ip/standalone/.gitkeep \
        ./hdl/private/v_src/peripheral/t_ip/include/.gitkeep \
        ./hdl/private/vhd_src/peripheral/t_ip/.gitkeep)" "$(src_added "$SRC0")"
expect_eq "ip src/fw/<ip>: only common/.gitkeep and standalone/.gitkeep, no .gitkeep directly below, no pynq/ or linux/ (C1, E1)" \
    "$FW_NEW" "$(fw_entries "$WS" private/peripheral/t_ip)"
expect_eq "ip workspace sources: directories below src/hdl are exactly the new layout (B1, A2)" \
    "$(lines ./ai ./import ./private ./private/v_src ./private/v_src/peripheral \
        ./private/v_src/peripheral/t_ip ./private/v_src/peripheral/t_ip/include ./private/vhd_src \
        ./private/vhd_src/peripheral ./private/vhd_src/peripheral/t_ip)" \
    "$(cd "$WS/src/hdl" && find . -mindepth 1 -type d | LC_ALL=C sort)"
expect_eq "ip workspace sources: the .gitkeep files are empty" "" \
    "$(find "$WS/src" -name .gitkeep -size +0)"
# Upload rules R1 (changed-rows.md): src/fw/peripheral is a place of
# the new shape no more; the old flat places src/fw/<ip>/ and
# ip_projects/<ip>/, and the kind directories of another kind, are
# checked instead.
expect_eq "ip workspace sources: no earlier-layout, import, ai, or app directory" "" \
    "$(ls -d "$WS/src/hdl/private/t_ip" "$WS/src/hdl/import/t_ip" "$WS/src/hdl/ai/t_ip" \
        "$WS/src/hdl/import/v_src" "$WS/src/hdl/ai/v_src" "$WS/src/app/t_ip" \
        "$WS/src/fw/t_ip" "$WS/src/fw/peripheral" "$WS/src/fw/import" "$WS/src/fw/ai" \
        "$WS/ip_projects/t_ip" "$WS/ip_projects/peripheral" "$WS/ip_projects/import" "$WS/ip_projects/ai" \
        2>/dev/null)"
expect_eq "ip project: the directories of ip_projects/ are exactly private/peripheral/t_ip/ (upload rules R1)" \
    "$(lines ./private ./private/peripheral ./private/peripheral/t_ip)" \
    "$(cd "$WS/ip_projects" && find . -mindepth 1 -maxdepth 3 -type d | LC_ALL=C sort)"

expect_ok "make ip with PART" mk ip NAME=t_ip2 CATEGORY=bus PART=xc7a35tcpg236-1
cp "$OUT" "$TMP/part_out.txt"
# Upload rules I5 (changed-rows.md): the default kind now prints what
# is uploaded; it still prints no "tracked and uploaded" sentence.
expect_eq "default KIND (private): no notice about tracked and uploaded sources (D10)" "" \
    "$(grep -iF 'tracked and uploaded' "$TMP/part_out.txt")"
check_notice "default KIND (private)" "$TMP/part_out.txt" private bus t_ip2
expect_grep "ip custom FPGA part" '^set FPGA_PART xc7a35tcpg236-1$' \
    "$WS/ip_projects/private/bus/t_ip2/vivado/config.tcl"
expect_file "ip with PART: workspace sources created" "$WS/src/hdl/private/vhd_src/bus/t_ip2/.gitkeep"

# B3, A2, A3: KIND chooses the kind directory, CATEGORY the
# category directory; every kind (KIND=private given explicitly as
# well) and every category of the list.
for kc in import:cpu ai:mem private:cpu import:peripheral ai:bus private:mem; do
    k="${kc%%:*}"; c="${kc#*:}"; n="t_${k}_${c}"
    S0="$(src_files)"
    expect_ok "make ip KIND=$k CATEGORY=$c" mk ip NAME="$n" CATEGORY="$c" KIND="$k"
    cp "$OUT" "$TMP/kind_out.txt"
    # Upload rules I5 (changed-rows.md): every kind prints what is
    # uploaded (private: the HDL never, the project and the drivers;
    # ai: everything; import: nothing until the import list names it);
    # the "tracked and uploaded" sentence is gone.
    check_notice "KIND=$k" "$TMP/kind_out.txt" "$k" "$c" "$n"
    expect_grep "KIND=$k: src/fw/<kind>/<category>/<ip>/ reported as created (upload rules R1, I5)" \
        "^\[INFO\] Source directory created: (.*/)?src/fw/$k/$c/$n/\$" "$TMP/kind_out.txt"
    expect_eq "KIND=$k CATEGORY=$c: exactly $k/{v_src,vhd_src}/$c/<ip> and fw/$k/$c/<ip>/{common,standalone} created (A2, C1, E1, upload rules R1)" \
        "$(lines "./fw/$k/$c/$n/common/.gitkeep" "./fw/$k/$c/$n/standalone/.gitkeep" \
            "./hdl/$k/v_src/$c/$n/include/.gitkeep" "./hdl/$k/vhd_src/$c/$n/.gitkeep")" "$(src_added "$S0")"
    expect_eq "KIND=$k CATEGORY=$c: src/fw/<kind>/<category>/<ip> holds only common/.gitkeep and standalone/.gitkeep (C1, E1)" \
        "$FW_NEW" "$(fw_entries "$WS" "$k/$c/$n")"
    expect_eq "KIND=$k CATEGORY=$c: project file list matches template" \
        "$(expected_list ip_project "$WS")" "$(file_list "$WS/ip_projects/$k/$c/$n")"
    expect_eq "KIND=$k CATEGORY=$c: nothing at the old flat places ip_projects/<ip>/ and src/fw/<ip>/ (upload rules R1)" \
        "" "$(ls -d "$WS/ip_projects/$n" "$WS/src/fw/$n" 2>/dev/null)"
    check_hdl_vars "KIND=$k CATEGORY=$c" "$WS/ip_projects/$k/$c/$n/Makefile" "$n" "$k" "$c"
done
expect_eq "every kind and category: the .gitkeep files are empty" "" \
    "$(find "$WS/src" -name .gitkeep -size +0)"

BEFORE="$(tree_checksum "$IP")"
SRCB="$(tree_checksum "$WS/src")"
# W3 (S-3) changed this row: make ip on the existing project of the
# same kind and category goes on instead of stopping ("existing project
# is not overwritten", which expected "already exists"); it overwrites
# nothing (the two rows "existing project unchanged" below).
expect_ok "existing project of the same kind and category is continued, not overwritten (W3)" \
    mk ip NAME=t_ip CATEGORY=peripheral
cp "$OUT" "$TMP/cont_out.txt"
expect_grep "  the run says that it continues the project (W3)" '^\[INFO\] Continuing ip: t_ip ' "$TMP/cont_out.txt"
# B5: the IP name is unique whatever its kind and category.
expect_fail "existing project with another KIND and CATEGORY is not overwritten (B5)" "already exists" \
    mk ip NAME=t_ip CATEGORY=mem KIND=ai
expect_fail "existing project with another CATEGORY is not overwritten (B5)" "already exists" \
    mk ip NAME=t_import_cpu CATEGORY=bus KIND=import
expect_eq "existing project unchanged" "$BEFORE" "$(tree_checksum "$IP")"
expect_eq "existing project: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"
# Upload rules R1, I5: the name is unique across the kind and category
# levels of ip_projects/: a project below any kind and category stops
# make ip, which names it, and nothing is created.
IPB="$(tree_checksum "$WS/ip_projects")"
for kc in private:cpu ai:peripheral import:mem import:peripheral; do
    k="${kc%%:*}"; c="${kc#*:}"
    expect_fail "existing project private/peripheral/t_ip: make ip KIND=$k CATEGORY=$c refused, the project named (upload rules R1, I5)" \
        "Project already exists: (.*/)?ip_projects/private/peripheral/t_ip/?\$" mk ip NAME=t_ip CATEGORY="$c" KIND="$k"
done
expect_fail "existing project ai/mem/t_ai_mem: make ip KIND=private CATEGORY=mem refused, the project named (upload rules R1, I5)" \
    "Project already exists: (.*/)?ip_projects/ai/mem/t_ai_mem/?\$" mk ip NAME=t_ai_mem CATEGORY=mem
expect_fail "existing project import/cpu/t_import_cpu: make ip KIND=ai CATEGORY=bus refused (upload rules R1, I5)" \
    "Project already exists: (.*/)?ip_projects/import/cpu/t_import_cpu/?\$" mk ip NAME=t_import_cpu CATEGORY=bus KIND=ai
expect_eq "uniqueness refusals: ip_projects/ unchanged (upload rules R1, I5)" "$IPB" "$(tree_checksum "$WS/ip_projects")"
expect_eq "uniqueness refusals: workspace src unchanged (upload rules R1, I5)" "$SRCB" "$(tree_checksum "$WS/src")"

# An existing project directory stops the command before any
# workspace source directory is created. Upload rules I5: t_pre sits
# at the old flat place ip_projects/<ip>/, which still stops make ip.
mkdir -p "$WS/ip_projects/t_pre/docs"
echo "keep" > "$WS/ip_projects/t_pre/docs/note.md"
SRCB="$(tree_checksum "$WS/src")"
expect_fail "existing project directory stops make ip" "already exists" mk ip NAME=t_pre CATEGORY=bus
expect_fail "existing project directory stops make ip KIND=ai" "already exists" \
    mk ip NAME=t_pre CATEGORY=cpu KIND=ai
expect_eq "stopped make ip creates no workspace source directory" "$SRCB" "$(tree_checksum "$WS/src")"
expect_eq "old flat place: no project made at the new depth (upload rules I5)" "" \
    "$(ls -d "$WS"/ip_projects/*/*/t_pre 2>/dev/null)"
# Upload rules R1, I5: a directory (no Makefile) of the name at the new
# depth, of another or the same kind and category, stops make ip too.
mkdir -p "$WS/ip_projects/ai/mem/t_pre2/docs" "$WS/ip_projects/private/bus/t_pre3/docs"
echo "keep" > "$WS/ip_projects/ai/mem/t_pre2/docs/note.md"
echo "keep" > "$WS/ip_projects/private/bus/t_pre3/docs/note.md"
IPB="$(tree_checksum "$WS/ip_projects")"
expect_fail "existing directory ai/mem/t_pre2 stops make ip CATEGORY=bus (upload rules R1, I5)" \
    "already exists" mk ip NAME=t_pre2 CATEGORY=bus
expect_fail "existing directory private/bus/t_pre3 stops make ip CATEGORY=bus (upload rules I5)" \
    "already exists" mk ip NAME=t_pre3 CATEGORY=bus
expect_eq "existing directories at the new depth: ip_projects/ and src/ unchanged (upload rules R1, I5)" \
    "$IPB:$SRCB" "$(tree_checksum "$WS/ip_projects"):$(tree_checksum "$WS/src")"

# Existing source directories: each left untouched and reported (A2).
VS="src/hdl/private/v_src/bus/t_src"
HS="src/hdl/private/vhd_src/bus/t_src"
mkdir -p "$WS/$VS/include" "$WS/$HS" "$WS/src/fw/private/bus/t_src"
echo "dummy fixture text" > "$WS/$VS/x.sv"
echo "dummy fixture text" > "$WS/$HS/y.vhd"
echo "dummy fixture text" > "$WS/src/fw/private/bus/t_src/drv.c"
VSB="$(tree_checksum "$WS/$VS")"
HSB="$(tree_checksum "$WS/$HS")"
FWB="$(tree_checksum "$WS/src/fw/private/bus/t_src")"
expect_ok "make ip with existing source directories" mk ip NAME=t_src CATEGORY=bus
cp "$OUT" "$TMP/src_exist.txt"
expect_file "existing source directories: project created" "$WS/ip_projects/private/bus/t_src/Makefile"
expect_eq "existing $VS untouched (A2)" "$VSB" "$(tree_checksum "$WS/$VS")"
expect_eq "existing $HS untouched (A2)" "$HSB" "$(tree_checksum "$WS/$HS")"
expect_eq "existing src/fw/<ip> untouched" "$FWB" "$(tree_checksum "$WS/src/fw/private/bus/t_src")"
# D1: today's message form, one line per directory.
expect_grep "existing $VS reported (A2, D1)" \
    "^\[INFO\] Source directory exists, left untouched: (.*/)?$VS/\$" "$TMP/src_exist.txt"
expect_grep "existing $HS reported (A2, D1)" \
    "^\[INFO\] Source directory exists, left untouched: (.*/)?$HS/\$" "$TMP/src_exist.txt"
expect_grep "existing src/fw/<ip> reported (D1)" \
    '^\[INFO\] Source directory exists, left untouched: (.*/)?src/fw/private/bus/t_src/$' "$TMP/src_exist.txt"

# Only src/fw/<ip> exists: both HDL source directories are created.
mkdir -p "$WS/src/fw/private/cpu/t_part"
echo "dummy fixture text" > "$WS/src/fw/private/cpu/t_part/drv.c"
FWB="$(tree_checksum "$WS/src/fw/private/cpu/t_part")"
SRC1="$(src_files)"
expect_ok "make ip with only src/fw/<ip> existing" mk ip NAME=t_part CATEGORY=cpu
expect_eq "missing private/{v_src,vhd_src}/cpu/<ip> created, src/fw/<ip> untouched (A2)" \
    "$(lines ./hdl/private/v_src/cpu/t_part/include/.gitkeep ./hdl/private/vhd_src/cpu/t_part/.gitkeep)" \
    "$(src_added "$SRC1")"
expect_eq "src/fw/<ip> with content unchanged" "$FWB" "$(tree_checksum "$WS/src/fw/private/cpu/t_part")"
expect_eq "src/fw/<ip> with content: no common/ or standalone/ added (C1, E1)" "no no" \
    "$(is_dir "$WS/src/fw/private/cpu/t_part/common") $(is_dir "$WS/src/fw/private/cpu/t_part/standalone")"

# C1, E1: an existing src/fw/<ip>/ is left untouched as a whole and
# reported, also when it is empty, holds only a .gitkeep (the earlier
# layout), or holds only one platform directory.
for fx in empty: old:.gitkeep plat:common/.gitkeep; do
    lb="${fx%%:*}"; f="${fx#*:}"; n="t_fwx_$lb"
    mkdir -p "$WS/src/fw/private/bus/$n"
    if [[ -n "$f" ]]; then
        mkdir -p "$(dirname "$WS/src/fw/private/bus/$n/$f")"; : > "$WS/src/fw/private/bus/$n/$f"
    fi
    FWB="$(tree_checksum "$WS/src/fw/private/bus/$n")"
    SRC1="$(src_files)"
    expect_ok "make ip with an existing src/fw/<ip> ($lb)" mk ip NAME="$n" CATEGORY=bus
    cp "$OUT" "$TMP/fwx_out.txt"
    expect_eq "existing src/fw/<ip> ($lb) untouched as a whole (C1, E1)" "$FWB" \
        "$(tree_checksum "$WS/src/fw/private/bus/$n")"
    expect_eq "existing src/fw/<ip> ($lb): only the HDL source directories created (C1, E1)" \
        "$(lines "./hdl/private/v_src/bus/$n/include/.gitkeep" "./hdl/private/vhd_src/bus/$n/.gitkeep")" \
        "$(src_added "$SRC1")"
    expect_grep "existing src/fw/<ip> ($lb) reported (C1, E1, D1)" \
        "^\[INFO\] Source directory exists, left untouched: (.*/)?src/fw/private/bus/$n/\$" "$TMP/fwx_out.txt"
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
    "$(lines ./fw/private/mem/t_half/common/.gitkeep ./fw/private/mem/t_half/standalone/.gitkeep \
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
    "$(lines ./fw/private/bus/t_kx/common/.gitkeep ./fw/private/bus/t_kx/standalone/.gitkeep \
        ./hdl/private/v_src/bus/t_kx/include/.gitkeep ./hdl/private/vhd_src/bus/t_kx/.gitkeep)" \
    "$(src_added "$SRC1")"

# Reserved name common (shared code) in another letter case (A7).
# Part C (C3) changed the rows "IP name common rejected" and "IP name
# common rejected with KIND=ai": make ip NAME=common now creates the
# shared project of a category (Shared Project of a Category, below).
SRCB="$(tree_checksum "$WS/src")"
IPB="$(tree_checksum "$WS/ip_projects")"
expect_fail "IP name Common rejected" "[Rr]eserved" mk ip NAME=Common CATEGORY=bus
expect_fail "IP name COMMON rejected" "[Rr]eserved" mk ip NAME=COMMON CATEGORY=mem
expect_fail "IP name cOmmon rejected with KIND=import (A7)" "[Rr]eserved" mk ip NAME=cOmmon CATEGORY=cpu KIND=import
expect_fail "IP name Common rejected with KIND=ai (A7)" "[Rr]eserved" mk ip NAME=Common CATEGORY=peripheral KIND=ai
expect_eq "reserved IP names: no project created" "" \
    "$(find "$WS/ip_projects" -iname common)"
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
expect_file "IP name rtl_common_x: project created" "$WS/ip_projects/private/bus/rtl_common_x/Makefile"

SRCB="$(tree_checksum "$WS/src")"
expect_fail "invalid name rejected" "Invalid project name" mk ip NAME=1bad CATEGORY=cpu
expect_fail "empty name rejected" "Invalid project name" mk ip CATEGORY=cpu
expect_fail "name with a path rejected" "Invalid project name" mk ip NAME=../t_up CATEGORY=cpu
expect_fail "invalid part rejected" "Invalid FPGA part" mk ip NAME=t_badpart CATEGORY=cpu PART='Bad Part'
expect_eq "rejected projects not created" "" \
    "$(ls -d "$WS"/ip_projects/*/*/1bad "$WS"/ip_projects/*/*/t_badpart "$WS/t_up" "$WS"/ip_projects/*/t_up \
        "$WS/ip_projects/t_up" 2>/dev/null)"
expect_eq "rejected projects: workspace src unchanged" "$SRCB" "$(tree_checksum "$WS/src")"

# ============================================================
# CATEGORY and KIND Refusals (B2, B3)
# ============================================================
# CATEGORY is required and one of the list in
# common/scripts/hdl_categories.conf, lower case; KIND is private,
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
    "$(ls -d "$WS"/ip_projects/*/*/t_nocat "$WS"/ip_projects/*/*/t_badcat "$WS"/ip_projects/*/*/t_badkind \
        "$WS"/ip_projects/*/*/t_badboth 2>/dev/null)"
expect_eq "CATEGORY and KIND refusals: ip_projects/ unchanged" "$IPB" "$(tree_checksum "$WS/ip_projects")"
expect_eq "CATEGORY and KIND refusals: workspace src unchanged (no directory, no parent)" "$SRCB" \
    "$(tree_checksum "$WS/src")"
expect_ok "CATEGORY and KIND refusals: no temporary stage directories left" no_stage_left

# D2: KIND given empty equals KIND omitted (private); CATEGORY given
# empty equals CATEGORY missing (refused above, also with KIND).
expect_cat_refused "CATEGORY empty with KIND=ai (D2)" mk ip NAME=t_nocat CATEGORY= KIND=ai
expect_cat_refused "CATEGORY empty with KIND empty (D2)" mk ip NAME=t_nocat CATEGORY= KIND=
expect_eq "CATEGORY empty: no project created (D2)" "" "$(ls -d "$WS"/ip_projects/*/*/t_nocat 2>/dev/null)"
expect_ok "KIND empty equals KIND omitted: make ip NAME=t_kempty CATEGORY=cpu KIND= (D2)" \
    mk ip NAME=t_kempty CATEGORY=cpu KIND=
check_hdl_vars "KIND empty (D2)" "$WS/ip_projects/private/cpu/t_kempty/Makefile" t_kempty private cpu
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
    expect_eq "$name: no project created (D10)" "" "$(ls -d "$WS"/ip_projects/*/*/"$n" 2>/dev/null)"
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
check_hdl_vars "command line wins (D10)" "$WS/ip_projects/ai/cpu/t_cl_win/Makefile" t_cl_win ai cpu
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
# prints the notice of KIND=ai. Upload rules I5 (changed-rows.md): the
# notice of KIND=ai is the one of requirements v2.
expect_ok "D13 limit: KIND=ai CATEGORY=cpu in an environment MAKEFLAGS accepted as the command line" \
    env MAKEFLAGS="KIND=ai CATEGORY=cpu" make -C "$WS" --no-print-directory ip NAME=t_env_mf
expect_eq "D13 limit: MAKEFLAGS KIND=ai prints the notice of KIND=ai (D10, D13, upload rules I5)" \
    "1:yes" "$(grep -cxF -- "$(notice_line ai cpu t_env_mf)" "$OUT"):$(is_dir "$WS/src/hdl/ai/v_src/cpu/t_env_mf/include")"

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
expect_eq "failed project not created" "" "$(ls -d "$WS"/ip_projects/*/*/t_bad "$WS/ip_projects/t_bad" 2>/dev/null)"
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
    cp -R "$RTL_ROOT/common" "$1/"
    copy_boards "$1"
    mk_skeleton "$1"
    write_env "$1"
    if [[ "$2" == yes ]]; then mkdir -p "$1/ip_projects"; : >"$1/ip_projects/.gitkeep"; fi
}
mk_in() { local d="$1"; shift; make -C "$d" --no-print-directory "$@"; }
# dry_adds <dir>: paths that git add -A would add, sorted.
dry_adds() { git -C "$1" add -A -n | sed -n "s/^add '\(.*\)'\$/\1/p" | LC_ALL=C sort; }

# Boards: every board of boards/<vendor>/<board>/ is accepted by
# make project, and a board name is used by one vendor only.
WSB="$TMP/ws_boards"
m5_ws "$WSB" yes
mkdir -p "$WSB/projects"
BOARD_NAMES="$(for f in "$RTL_ROOT"/boards/*/*/config.tcl; do
    f="${f%/config.tcl}"; echo "${f##*/}"; done | LC_ALL=C sort)"
expect_eq "board names are unique across vendors" "" \
    "$(printf '%s\n' "$BOARD_NAMES" | uniq -d)"
BOARD_N=0
for b in $BOARD_NAMES; do
    BOARD_N=$((BOARD_N + 1))
    expect_ok "make project accepts board $b" \
        mk_in "$WSB" project NAME="t_brd_$BOARD_N" BOARD="$b"
    expect_grep "project of board $b names it" "^set BOARD $b\$" \
        "$WSB/projects/t_brd_$BOARD_N/vivado/config.tcl"
    expect_grep "board $b sets FPGA_PART" '^set FPGA_PART [^ "{}]+$' \
        "$(ls "$RTL_ROOT"/boards/*/"$b"/config.tcl | head -n 1)"
done

# Local system projects (make project LOCAL=1): the name goes into
# common/scripts/local_projects.conf and into the upload list block
# of the root .gitignore before the project is created; LOCAL comes
# from the command line only; on main the name is not added.
WSL="$TMP/ws_local"
m5_ws "$WSL" yes
mkdir -p "$WSL/projects"
git -C "$WSL" init -q
git -C "$WSL" symbolic-ref HEAD refs/heads/develop/develop_20260101
LOCL="$WSL/common/scripts/local_projects.conf"
# loc_lines <dir>: the project lines of the generated block.
loc_lines() {
    awk '/^# END UPLOAD LISTS$/ { f = 0 } f && /^\/(projects|src\/app)\// { print } /^# BEGIN UPLOAD LISTS / { f = 1 }' \
        "$1/.gitignore"
}
expect_ok "make project LOCAL=1 creates a local project" \
    mk_in "$WSL" project NAME=t_loc BOARD=zedboard LOCAL=1
cp "$OUT" "$TMP/loc_out.txt"
expect_file "  the project exists" "$WSL/projects/t_loc/Makefile"
expect_file "  its application directory exists" "$WSL/src/app/t_loc/.gitkeep"
expect_eq "  the local list holds the name" "t_loc" "$(grep -v '^#' "$LOCL")"
expect_eq "  the comment header of the local list is kept (F3, F5)" \
    "yes:$(grep '^#' "$RTL_ROOT/common/scripts/local_projects.conf")" \
    "$(grep -q '^#' "$LOCL" && echo yes || echo no):$(grep '^#' "$LOCL")"
expect_eq "  the block holds the two lines of the project" \
    "$(printf '%s\n' /projects/t_loc /src/app/t_loc)" "$(loc_lines "$WSL")"
expect_ignored "  git ignores the project and its application sources" "$WSL" yes \
    projects/t_loc/Makefile projects/t_loc/docs/SPEC.md projects/t_loc/src/tb/.gitkeep src/app/t_loc/.gitkeep
expect_eq "  git add -A (dry run) adds no path of the project" "" \
    "$(dry_adds "$WSL" | grep -E '^(projects|src/app)/t_loc/')"
expect_grep "  the output says that the project is not uploaded" \
    "^\[INFO\] LOCAL=1: 't_loc' was added to the local list common/scripts/local_projects\.conf" "$TMP/loc_out.txt"
expect_grep "  the summary says local only" '^Upload   : local only \(not uploaded\)$' "$TMP/loc_out.txt"
expect_ok "make project without LOCAL creates an uploaded project" \
    mk_in "$WSL" project NAME=t_pub BOARD=zedboard
cp "$OUT" "$TMP/loc_pub.txt"
expect_ignored "  git does not ignore it" "$WSL" no projects/t_pub/Makefile src/app/t_pub/.gitkeep
expect_grep "  the summary says uploaded" '^Upload   : with the repository$' "$TMP/loc_pub.txt"
expect_eq "  the local list is unchanged" "t_loc" "$(grep -v '^#' "$LOCL")"
# A name that is in the list already: a local project without LOCAL=1.
printf '%s\n' t_loc2 >>"$LOCL"
mk_in "$WSL" git-upload-list >"$OUT" 2>&1
expect_ok "make project of a listed name, without LOCAL" mk_in "$WSL" project NAME=t_loc2 BOARD=zedboard
cp "$OUT" "$TMP/loc_listed.txt"
expect_grep "  the output says that it is in the local list" \
    "^\[INFO\] 't_loc2' is in the local list" "$TMP/loc_listed.txt"
expect_eq "  the list holds each name once" "$(printf '%s\n' t_loc t_loc2)" "$(grep -v '^#' "$LOCL")"
expect_ok "make project LOCAL=1 of a listed name" mk_in "$WSL" project NAME=T_Loc3 BOARD=zedboard LOCAL=1
expect_eq "  a name with upper case letters is added as it is" \
    "$(printf '%s\n' t_loc t_loc2 T_Loc3)" "$(grep -v '^#' "$LOCL")"
# F2, F5: the name goes below a comment that ends the list without
# a newline, as a line of its own.
printf '# qzxv tail comment, no newline' >>"$LOCL"
expect_ok "make project LOCAL=1 with a comment as the last line of the list, without a newline (F2, F5)" \
    mk_in "$WSL" project NAME=t_tail BOARD=zedboard LOCAL=1
expect_eq "  the name is a line of its own after the comment" \
    "$(printf '%s\n' t_loc t_loc2 T_Loc3 '# qzxv tail comment, no newline' t_tail)" "$(tail -n 5 "$LOCL")"
expect_ignored "  git ignores the project" "$WSL" yes projects/t_tail/Makefile src/app/t_tail/.gitkeep
# Refusals: nothing is created and the list stays.
cp "$LOCL" "$TMP/loc_list_before"
cp "$WSL/.gitignore" "$TMP/loc_gi_before"
loc_unchanged() {
    cmp -s "$TMP/loc_list_before" "$LOCL" && cmp -s "$TMP/loc_gi_before" "$WSL/.gitignore" &&
        [[ ! -e "$WSL/projects/$1" && ! -e "$WSL/src/app/$1" ]]
}
expect_fail "LOCAL from the environment refused" "LOCAL comes from the environment" \
    env LOCAL=1 make -C "$WSL" --no-print-directory project NAME=t_env BOARD=zedboard
expect_ok "  nothing created, list and .gitignore unchanged" loc_unchanged t_env
expect_fail "LOCAL with another value refused" "Invalid LOCAL" \
    mk_in "$WSL" project NAME=t_val BOARD=zedboard LOCAL=yes
expect_ok "  nothing created, list and .gitignore unchanged" loc_unchanged t_val
# F4: while the file of the former name exists beside the local
# list, no project is created, with or without LOCAL=1 (its names
# would be ignored without a word).
LOC_FORMER='A former list file exists: common/scripts/local_projects\.txt'
for c in file link; do
    case "$c" in
        file) printf '%s\n' t_old >"${LOCL%.conf}.txt" ;;
        link) ln -s "$TMP/qzxv_no_such_file" "${LOCL%.conf}.txt" ;;
    esac
    expect_fail "make project LOCAL=1 refused while the former list file exists ($c, F4)" "$LOC_FORMER" \
        mk_in "$WSL" project NAME=t_frm BOARD=zedboard LOCAL=1
    expect_ok "  nothing created, list and .gitignore unchanged" loc_unchanged t_frm
    expect_fail "make project without LOCAL refused while the former list file exists ($c, F4)" "$LOC_FORMER" \
        mk_in "$WSL" project NAME=t_frm2 BOARD=zedboard
    expect_ok "  nothing created, list and .gitignore unchanged" loc_unchanged t_frm2
    expect_fail "make git-upload-list refused while the former list file exists ($c, F4)" "$LOC_FORMER" \
        mk_in "$WSL" git-upload-list
    expect_ok "  list and .gitignore unchanged" loc_unchanged t_frm
    rm -f "${LOCL%.conf}.txt"
done
# loc_files_unchanged: the list and .gitignore as before.
loc_files_unchanged() {
    cmp "$TMP/loc_list_before" "$LOCL" && cmp "$TMP/loc_gi_before" "$WSL/.gitignore"
}
expect_fail "LOCAL=1 of an existing project refused" "Project already exists" \
    mk_in "$WSL" project NAME=t_pub BOARD=zedboard LOCAL=1
expect_ok "  list and .gitignore unchanged" loc_files_unchanged
expect_fail "make ip refuses LOCAL (review CR-008)" "LOCAL applies to make project only" \
    mk_in "$WSL" ip NAME=t_iploc CATEGORY=bus LOCAL=1
expect_eq "  no IP project created" "" "$(ls -d "$WSL"/ip_projects/*/*/t_iploc 2>/dev/null)"
for b in main master; do
    git -C "$WSL" symbolic-ref HEAD "refs/heads/$b"
    expect_fail "LOCAL=1 on $b refused" "create the local project on a development branch" \
        mk_in "$WSL" project NAME=t_main BOARD=zedboard LOCAL=1
    expect_ok "  nothing created, list and .gitignore unchanged" loc_unchanged t_main
done
git -C "$WSL" symbolic-ref HEAD refs/heads/main
expect_ok "a listed name is created on main (no tracked file changes)" \
    mk_in "$WSL" project NAME=t_loc2b BOARD=zedboard
git -C "$WSL" symbolic-ref HEAD refs/heads/develop/develop_20260101
# The block cannot be written (a marker line is missing): the name is
# taken out of the list again and nothing is created.
grep -v '^# END UPLOAD LISTS$' "$WSL/.gitignore" >"$TMP/loc_gi_nomark"
cp "$TMP/loc_gi_nomark" "$WSL/.gitignore"
expect_fail "LOCAL=1 without the marker lines refused" "do not keep 't_nomark' local" \
    mk_in "$WSL" project NAME=t_nomark BOARD=zedboard LOCAL=1
expect_ok "  the list is restored" cmp "$TMP/loc_list_before" "$LOCL"
expect_eq "  nothing created" "" "$(ls -d "$WSL/projects/t_nomark" "$WSL/src/app/t_nomark" 2>/dev/null)"
cp "$TMP/loc_gi_before" "$WSL/.gitignore"
# A later line of .gitignore opens the project again: the block is
# written, the check finds the project not ignored, and the list and
# .gitignore are put back byte for byte (review CR-001, CR-005,
# CR-010).
printf '%s\n' '!/projects/t_neg/' >>"$WSL/.gitignore"
cp "$WSL/.gitignore" "$TMP/loc_gi_neg"
expect_fail "LOCAL=1 refused when a later line opens the project again" "do not keep 't_neg' local" \
    mk_in "$WSL" project NAME=t_neg BOARD=zedboard LOCAL=1
expect_ok "  the list is restored" cmp "$TMP/loc_list_before" "$LOCL"
expect_ok "  .gitignore is restored byte for byte" cmp "$TMP/loc_gi_neg" "$WSL/.gitignore"
expect_eq "  nothing created" "" "$(ls -d "$WSL/projects/t_neg" "$WSL/src/app/t_neg" 2>/dev/null)"
cp "$TMP/loc_gi_before" "$WSL/.gitignore"
# A failure after the name was added (chmod of the staged project
# fails): the list and .gitignore are put back, nothing is created,
# and no temporary file stays (review CR-001, CR-004).
LOC_STUB="$TMP/loc_stub"
LOC_TMPDIR="$TMP/loc_tmpdir"
mkdir -p "$LOC_STUB" "$LOC_TMPDIR"
cat >"$LOC_STUB/chmod" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    */.t_fail*) echo "chmod: stub failure" >&2; exit 1 ;;
esac
exec /bin/chmod "$@"
STUB
/bin/chmod +x "$LOC_STUB/chmod"
expect_fail "LOCAL=1 with a failure after the name was added" "stub failure" \
    env PATH="$LOC_STUB:$PATH" TMPDIR="$LOC_TMPDIR" make -C "$WSL" --no-print-directory \
    project NAME=t_fail BOARD=zedboard LOCAL=1
expect_ok "  nothing created, list and .gitignore put back" loc_unchanged t_fail
expect_eq "  no temporary file left below projects/ or in TMPDIR" "" \
    "$(ls -A "$WSL/projects" | grep '^\.' ; ls -A "$LOC_TMPDIR")"
expect_ok "LOCAL=1 with the same TMPDIR and no failure" \
    env TMPDIR="$LOC_TMPDIR" make -C "$WSL" --no-print-directory project NAME=t_fail BOARD=zedboard LOCAL=1
expect_eq "  no temporary file left in TMPDIR after a successful run" "" "$(ls -A "$LOC_TMPDIR")"
cp "$LOCL" "$TMP/loc_list_before"
cp "$WSL/.gitignore" "$TMP/loc_gi_before"
# The same failure while the block is behind another list (an import
# name without make git-upload-list): .gitignore comes back byte for
# byte, without the lines of that name (review CR-102).
printf '%s\n' t_pend >>"$WSL/common/scripts/upload_imports.conf"
expect_fail "LOCAL=1 with a failure while the block is behind the import list" "stub failure" \
    env PATH="$LOC_STUB:$PATH" TMPDIR="$LOC_TMPDIR" make -C "$WSL" --no-print-directory \
    project NAME=t_fail2 BOARD=zedboard LOCAL=1
expect_ok "  nothing created, list and .gitignore put back byte for byte" loc_unchanged t_fail2
expect_eq "  .gitignore holds no line of the pending import name" "0" "$(grep -c t_pend "$WSL/.gitignore")"
: >"$WSL/common/scripts/upload_imports.conf"
# The run ends right after the final move (mv renames the staged
# project and then fails, as an interrupt at that point would): the
# project exists, so the name stays in the list and the block and the
# project stays ignored (review CR-101).
cat >"$LOC_STUB/mv" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    */.t_mvw.*|*/.t_mvw2.*|*/.t_mvw3.*) /bin/mv "$@"; exit 130 ;;
esac
exec /bin/mv "$@"
STUB
/bin/chmod +x "$LOC_STUB/mv"
expect_fail "LOCAL=1 ending right after the final move" "stays in the local list" \
    env PATH="$LOC_STUB:$PATH" TMPDIR="$LOC_TMPDIR" make -C "$WSL" --no-print-directory \
    project NAME=t_mvw BOARD=zedboard LOCAL=1
expect_file "  the project exists" "$WSL/projects/t_mvw/Makefile"
expect_eq "  the local list holds the name" "1" "$(grep -cxF t_mvw "$LOCL")"
expect_ignored "  git ignores the project" "$WSL" yes projects/t_mvw/Makefile src/app/t_mvw/.gitkeep
expect_file "  the application directory of the run stays" "$WSL/src/app/t_mvw/.gitkeep"
expect_eq "  no temporary file left in TMPDIR" "" "$(ls -A "$LOC_TMPDIR")"
mv "$LOC_STUB/mv" "$LOC_STUB/mv.off"
cp "$LOCL" "$TMP/loc_list_before"
cp "$WSL/.gitignore" "$TMP/loc_gi_before"
# A name that was put into the list by hand, without
# make git-upload-list: the block does not hold it, so nothing is
# created (review CR-002, SR-002).
printf '%s\n' t_stale >>"$LOCL"
cp "$LOCL" "$TMP/loc_list_stale"
expect_fail "a listed name whose block lines are missing is refused" "run make git-upload-list" \
    mk_in "$WSL" project NAME=t_stale BOARD=zedboard
expect_fail "  also with LOCAL=1" "run make git-upload-list" \
    mk_in "$WSL" project NAME=t_stale BOARD=zedboard LOCAL=1
expect_eq "  nothing created" "" "$(ls -d "$WSL/projects/t_stale" "$WSL/src/app/t_stale" 2>/dev/null)"
expect_ok "  the list is left as it was" cmp "$TMP/loc_list_stale" "$LOCL"
expect_ok "  .gitignore is left as it was" cmp "$TMP/loc_gi_before" "$WSL/.gitignore"
cp "$TMP/loc_list_before" "$LOCL"
# git tracks a file below a directory of the project already: a
# local project is refused (review CR-009).
mkdir -p "$WSL/src/app/t_trk"
echo "int main(void) { return 0; }" >"$WSL/src/app/t_trk/main.c"
git -C "$WSL" add -- src/app/t_trk/main.c
expect_fail "LOCAL=1 refused while git tracks a file below src/app/<name>/" "a local project holds no tracked file" \
    mk_in "$WSL" project NAME=t_trk BOARD=zedboard LOCAL=1
expect_ok "  list and .gitignore unchanged" loc_files_unchanged
expect_eq "  no project created" "" "$(ls -d "$WSL/projects/t_trk" 2>/dev/null)"
git -C "$WSL" rm -q --cached -- src/app/t_trk/main.c
rm -rf "$WSL/src/app/t_trk"
# The same for a name that is in the list and the block already
# (review CR-102).
printf '%s\n' t_trk2 >>"$LOCL"
mk_in "$WSL" git-upload-list >"$OUT" 2>&1
mkdir -p "$WSL/src/app/t_trk2"
echo "int main(void) { return 0; }" >"$WSL/src/app/t_trk2/main.c"
git -C "$WSL" add -f -- src/app/t_trk2/main.c
expect_fail "a listed name refused while git tracks a file below src/app/<name>/" "a local project holds no tracked file" \
    mk_in "$WSL" project NAME=t_trk2 BOARD=zedboard
expect_eq "  no project created" "" "$(ls -d "$WSL/projects/t_trk2" 2>/dev/null)"
git -C "$WSL" rm -q --cached -- src/app/t_trk2/main.c
rm -rf "$WSL/src/app/t_trk2"
cp "$TMP/loc_list_before" "$LOCL"
cp "$TMP/loc_gi_before" "$WSL/.gitignore"
# A name that the list cannot hold (a non-ASCII letter that the
# name check accepts under a UTF-8 locale) is refused before
# anything changes (review CR-007, SR-003).
LOC_UTF8="$(locale -a 2>/dev/null | grep -ixE 'en_US\.utf-?8' | head -n 1)"
LOC_NA="t$(printf '\303\251')"
if [[ -z "$LOC_UTF8" ]]; then
    echo "[NOT TESTED] make project LOCAL=1 with a non-ASCII name: no en_US UTF-8 locale in 'locale -a'."
elif ! env LC_ALL="$LOC_UTF8" bash -c '[[ "$1" =~ ^[a-zA-Z][a-zA-Z0-9_]*$ ]]' _ "$LOC_NA"; then
    echo "[NOT TESTED] make project LOCAL=1 with a non-ASCII name: the name check refuses it under $LOC_UTF8."
else
    expect_fail "LOCAL=1 with a name the local list cannot hold" "cannot hold" \
        env LC_ALL="$LOC_UTF8" make -C "$WSL" --no-print-directory project NAME="$LOC_NA" BOARD=zedboard LOCAL=1
    expect_ok "  nothing created, list and .gitignore unchanged" loc_unchanged "$LOC_NA"
fi
# Shell options from the environment do not change the comparison of
# names (review SR-005): T_LOC is not the listed t_loc.
expect_ok "make project with BASHOPTS=nocasematch in the environment" \
    env BASHOPTS=nocasematch make -C "$WSL" --no-print-directory project NAME=T_LOC BOARD=zedboard
cp "$OUT" "$TMP/loc_nocase.txt"
expect_grep "  a name in another letter case is not taken as listed" '^Upload   : with the repository$' \
    "$TMP/loc_nocase.txt"
# A refused local list stops make project, with and without LOCAL.
printf '%s\n' 'bad name' >>"$LOCL"
expect_fail "a refused local list stops make project" "The local list is refused" \
    mk_in "$WSL" project NAME=t_badlist BOARD=zedboard
expect_eq "  nothing created" "" "$(ls -d "$WSL/projects/t_badlist" "$WSL/src/app/t_badlist" 2>/dev/null)"
cp "$TMP/loc_list_before" "$LOCL"
# Outside a git repository LOCAL=1 adds the name to the list only.
WSLN="$TMP/ws_local_nogit"
m5_ws "$WSLN" yes
mkdir -p "$WSLN/projects"
if git -C "$WSLN" rev-parse --show-toplevel >/dev/null 2>&1; then
    echo "[NOT TESTED] make project LOCAL=1 outside a git repository: the temporary directory is inside one."
else
    expect_ok "make project LOCAL=1 outside a git repository" \
        mk_in "$WSLN" project NAME=t_ng BOARD=zedboard LOCAL=1
    cp "$OUT" "$TMP/loc_nogit.txt"
    expect_eq "  the local list holds the name" "t_ng" "$(grep -v '^#' "$WSLN/common/scripts/local_projects.conf")"
    expect_grep "  the output names make git-upload-list" "run make git-upload-list" "$TMP/loc_nogit.txt"
    printf '%s\n' t_ng2 >>"$WSLN/common/scripts/local_projects.conf"
    expect_ok "make project of a listed name outside a git repository" \
        mk_in "$WSLN" project NAME=t_ng2 BOARD=zedboard
    cp "$OUT" "$TMP/loc_nogit2.txt"
    expect_grep "  the output names make git-upload-list" "run make git-upload-list" "$TMP/loc_nogit2.txt"
    mv "$LOC_STUB/mv.off" "$LOC_STUB/mv"
    # A run that ends right after the final move, outside git: the
    # warning names the list only (review CR-201).
    expect_fail "LOCAL=1 ending right after the final move, no git" \
        "stays in the local list common/scripts/local_projects.conf \(not uploaded\)" \
        env PATH="$LOC_STUB:$PATH" TMPDIR="$LOC_TMPDIR" make -C "$WSLN" --no-print-directory \
        project NAME=t_mvw BOARD=zedboard LOCAL=1
    expect_file "  the project exists (no git)" "$WSLN/projects/t_mvw/Makefile"
    expect_file "  the application directory of the run stays (no git)" "$WSLN/src/app/t_mvw/.gitkeep"
    expect_eq "  the local list holds the name (no git)" "1" \
        "$(grep -cxF t_mvw "$WSLN/common/scripts/local_projects.conf")"
    # Without LOCAL=1 the source directory of a moved project stays too.
    expect_fail "project ending right after the final move" "Error" \
        env PATH="$LOC_STUB:$PATH" TMPDIR="$LOC_TMPDIR" make -C "$WSLN" --no-print-directory \
        project NAME=t_mvw2 BOARD=zedboard
    expect_file "  the project exists (not local)" "$WSLN/projects/t_mvw2/Makefile"
    expect_file "  its application directory stays (not local)" "$WSLN/src/app/t_mvw2/.gitkeep"
    expect_fail "make ip ending right after the final move" "Error" \
        env PATH="$LOC_STUB:$PATH" TMPDIR="$LOC_TMPDIR" make -C "$WSLN" --no-print-directory \
        ip NAME=t_mvw3 CATEGORY=peripheral KIND=ai
    expect_file "  the IP project exists" "$WSLN/ip_projects/ai/peripheral/t_mvw3/Makefile"
    expect_file "  its HDL directory stays" "$WSLN/src/hdl/ai/v_src/peripheral/t_mvw3/include/.gitkeep"
    expect_file "  its driver directory stays" "$WSLN/src/fw/ai/peripheral/t_mvw3/common/.gitkeep"
    rm -f "$LOC_STUB/mv"
    if [[ -n "$LOC_UTF8" ]] && env LC_ALL="$LOC_UTF8" bash -c '[[ "$1" =~ ^[a-zA-Z][a-zA-Z0-9_]*$ ]]' _ "$LOC_NA"; then
        cp "$WSLN/common/scripts/local_projects.conf" "$TMP/loc_nogit_list"
        expect_fail "LOCAL=1 with a name the local list cannot hold, outside a git repository" "cannot hold" \
            env LC_ALL="$LOC_UTF8" make -C "$WSLN" --no-print-directory project NAME="$LOC_NA" BOARD=zedboard LOCAL=1
        expect_ok "  the list is unchanged" cmp "$TMP/loc_nogit_list" "$WSLN/common/scripts/local_projects.conf"
    fi
fi

# FPGA part names with upper case letters (for example a Kria part).
expect_ok "make ip accepts a part with upper case letters" \
    mk_in "$WSL" ip NAME=t_uppart CATEGORY=bus PART=xck26-sfvc784-2LV-c
expect_grep "  the project names the part as given" 'xck26-sfvc784-2LV-c' \
    "$WSL/ip_projects/private/bus/t_uppart/vivado/config.tcl"
expect_fail "a part that starts with '-' is refused" "Invalid FPGA part" \
    mk_in "$WSL" ip NAME=t_badpart2 CATEGORY=bus PART=-xc7
expect_fail "a part with '/' is refused" "Invalid FPGA part" \
    mk_in "$WSL" ip NAME=t_badpart3 CATEGORY=bus PART=xc7/../x

WSN="$TMP/ws_noip"
m5_ws "$WSN" no
SRCB="$(tree_checksum "$WSN/src")"
expect_fail "no ip_projects/: invalid name rejected" "Invalid project name" mk_in "$WSN" ip NAME=1bad CATEGORY=cpu
# Part C (C3) changed this row from NAME=common (now the shared
# project of a category) to rtl_common, which stays reserved.
expect_fail "no ip_projects/: reserved name rejected" "[Rr]eserved" mk_in "$WSN" ip NAME=rtl_common CATEGORY=cpu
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
        "$WSN/src/fw/t_m5" "$WSN/src/fw/private" "$WSN/src/fw/ai" 2>/dev/null)"
expect_ok "no ip_projects/: make ip" mk_in "$WSN" ip NAME=t_m5 CATEGORY=cpu
# Upload rules R1 (changed-rows.md): the project sits below its kind
# and category directories.
expect_eq "no ip_projects/: created with the project only" "private" "$(ls -A "$WSN/ip_projects")"
expect_eq "no ip_projects/: the project below private/cpu/ (upload rules R1)" \
    "$(lines ./private ./private/cpu ./private/cpu/t_m5)" \
    "$(cd "$WSN/ip_projects" && find . -mindepth 1 -maxdepth 3 -type d | LC_ALL=C sort)"
expect_eq "no ip_projects/: project file list matches template" \
    "$(expected_list ip_project "$WSN")" "$(file_list "$WSN/ip_projects/private/cpu/t_m5")"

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
# Upload rules R1 (changed-rows.md): the project is added below its
# kind and category directories.
expect_eq "only .gitkeep: .gitkeep kept, project added" "$(lines .gitkeep private)" \
    "$(ls -A "$WSK/ip_projects" | LC_ALL=C sort)"
expect_eq "only .gitkeep: the project below private/cpu/ (upload rules R1)" \
    "$(lines ./private ./private/cpu ./private/cpu/t_m5)" \
    "$(cd "$WSK/ip_projects" && find . -mindepth 1 -maxdepth 3 -type d | LC_ALL=C sort)"
expect_eq "only .gitkeep: .gitkeep still empty" "0" "$(wc -c <"$WSK/ip_projects/.gitkeep" | tr -d ' ')"
dry_adds "$WSK" >"$TMP/m5_add1.txt"
LC_ALL=C comm -13 "$TMP/m5_add0.txt" "$TMP/m5_add1.txt" >"$TMP/m5_new.txt"
# git does not enter src/hdl/private/ (R1; SR-001 for <ip>/): only
# the src/fw/<ip> skeleton is tracked, its two .gitkeep files (C1, E1).
expect_eq "git add -A (dry run): IP workspace sources tracked as skeleton only, src/fw/<ip>/{common,standalone} (C1, E1)" \
    "$(lines src/fw/private/cpu/t_m5/common/.gitkeep src/fw/private/cpu/t_m5/standalone/.gitkeep)" \
    "$(grep -v '^ip_projects/' "$TMP/m5_new.txt")"
# The IP project rows compare with the clean copy below.

# A5: make ip KIND=ai and KIND=import create .gitkeep files that git
# tracks (git add -A, dry run; check-ignore); git-commit accepts them
# (test_git_workflow.sh). Upload rules R2 (changed-rows.md): an
# imported IP adds nothing until its name is in the import list; then
# its three trees are added.
for kc in ai:mem import:bus; do
    k="${kc%%:*}"; c="${kc#*:}"; n="t_g${k}"
    dry_adds "$WSK" >"$TMP/m5_k0.txt"
    expect_ok "only .gitkeep: make ip KIND=$k CATEGORY=$c" mk_in "$WSK" ip NAME="$n" CATEGORY="$c" KIND="$k"
    dry_adds "$WSK" >"$TMP/m5_k1.txt"
    if [[ "$k" == import ]]; then
        expect_eq "git add -A (dry run): make ip KIND=$k of a name not in the import list adds nothing (upload rules R2, MI-05)" \
            "" "$(LC_ALL=C comm -13 "$TMP/m5_k0.txt" "$TMP/m5_k1.txt")"
        expect_ignored "make ip KIND=$k, not in the import list: its .gitkeep files and project ignored (upload rules R2)" \
            "$WSK" yes "src/hdl/$k/v_src/$c/$n/include/.gitkeep" "src/hdl/$k/vhd_src/$c/$n/.gitkeep" \
            "src/fw/$k/$c/$n/common/.gitkeep" "ip_projects/$k/$c/$n/Makefile"
        printf '%s\n' "$n" >"$WSK/common/scripts/upload_imports.conf"
        expect_ok "fixture: $n in the import list (make git-upload-list)" mk_in "$WSK" git-upload-list
        dry_adds "$WSK" >"$TMP/m5_k1.txt"
        LC_ALL=C comm -13 "$TMP/m5_k0.txt" "$TMP/m5_k1.txt" |
            grep -vxF -e .gitignore -e common/scripts/upload_imports.conf >"$TMP/m5_kn.txt"
    else
        LC_ALL=C comm -13 "$TMP/m5_k0.txt" "$TMP/m5_k1.txt" >"$TMP/m5_kn.txt"
    fi
    expect_eq "git add -A (dry run): make ip KIND=$k adds its two .gitkeep files and those of src/fw/$k/$c/<ip> (A5, C1, E1, upload rules R1, R2)" \
        "$(lines "src/fw/$k/$c/$n/common/.gitkeep" "src/fw/$k/$c/$n/standalone/.gitkeep" \
            "src/hdl/$k/v_src/$c/$n/include/.gitkeep" "src/hdl/$k/vhd_src/$c/$n/.gitkeep")" \
        "$(grep -v '^ip_projects/' "$TMP/m5_kn.txt")"
    expect_eq "git add -A (dry run): make ip KIND=$k adds its project, the same files as for KIND=private (upload rules R2)" \
        "$(grep '^ip_projects/' "$TMP/m5_new.txt" | sed "s|^ip_projects/private/cpu/t_m5/|ip_projects/$k/$c/$n/|")" \
        "$(grep '^ip_projects/' "$TMP/m5_kn.txt")"
    expect_ignored "make ip KIND=$k: its .gitkeep files are not ignored (A5)" "$WSK" no \
        "src/hdl/$k/v_src/$c/$n/include/.gitkeep" "src/hdl/$k/vhd_src/$c/$n/.gitkeep"
done
: >"$WSK/common/scripts/upload_imports.conf"
expect_ok "fixture: the import list emptied again (make git-upload-list)" mk_in "$WSK" git-upload-list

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
# src/hdl/private/{v_src,vhd_src}/cpu/<ip>, or src/fw/private/cpu/<ip> with its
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
    *src/fw/private/cpu/t_sr|*src/fw/private/cpu/t_sr/*) kind=fw ;;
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
        *src/fw/private/cpu/$n/$sub|*src/fw/private/cpu/$n/$sub/*)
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
        "Cannot create source directory: (.*/)?src/fw/private/cpu/$n/\$" "$TMP/fw_fail_$sub.txt"
    expect_eq "$label: nothing of src/fw/<ip>/ left (C1, E1)" "" \
        "$(ls -d "$d/src/fw/private/cpu/$n" "$d/src/fw/$n" 2>/dev/null)"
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
    cp -R "$RTL_ROOT/common" "$WSC/"
    copy_boards "$WSC"
    CLEAN_COPY=no
fi
mk_skeleton "$WSC"
write_env "$WSC"
expect_ok "clean copy: make ip" make -C "$WSC" --no-print-directory ip NAME=t_ip CATEGORY=peripheral
expect_eq "clean copy: ip file list matches its template" \
    "$(expected_list ip_project "$WSC")" "$(file_list "$WSC/ip_projects/private/peripheral/t_ip")"

# The IP project made in the full copy (ignored template files
# present): git add -A adds exactly the files of the clean template.
if [[ "$CLEAN_COPY" == yes ]]; then
    expect_eq "git add -A (dry run): generated IP project tracked as the clean template" \
        "$(expected_list ip_project "$WSC" | sed 's|^\./|ip_projects/private/cpu/t_m5/|')" \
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
    "$(cat "$WS/ip_projects/private/peripheral/t_ip/TREE.md")" "$(cat "$WSC/ip_projects/private/peripheral/t_ip/TREE.md")"
expect_eq "project TREE.md the same with and without ignored template files" \
    "$(cat "$WS/projects/t_sys/TREE.md")" "$(cat "$WSC/projects/t_sys/TREE.md")"
named=""
for pair in "ip_project:ip_projects/private/peripheral/t_ip" "project:projects/t_sys"; do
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
    ip_projects/private/cpu/old_ip/src/hdl/z.sv \
    ip_projects/private/cpu/old_ip/vivado/build/2023_1/xc7z020clg484-1/old_ip.xpr \
    ip_projects/import/bus/u_ip/docs/SPEC.md src/fw/import/bus/u_ip/common/u_ip_regs.h \
    src/hdl/import/v_src/bus/u_ip/u.v src/fw/old_fw/common/x.h ip_projects/private/README.md \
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
    "$(grep -E '── (empty_dir|old_ip|old|rtl_common|t_gone|x|o\.sv|o\.v|u_ip|old_fw)$' "$WST/TREE.md")"
# Upload rules R1 (changed-rows.md): ip_projects/private/ and
# src/fw/private/ are tracked kind directories now; only the src/hdl/
# subtree of TREE.md must not name private/. tree_hdl <TREE.md>: the
# lines below the entry hdl of the top-level entry src.
tree_hdl() {
    awk '/^(├|└)── src$/ { s = 1; next } /^(├|└)── / { s = 0 }
        s && /^(    |│   )(├|└)── hdl$/ { f = 1; next } s && /^(    |│   )(├|└)── / { f = 0 }
        s && f' "$1"
}
expect_ok "fixture: TREE.md has the entry src/hdl" test -n "$(tree_hdl "$WST/TREE.md")"
expect_eq "make tree: src/hdl/private/ not named (R1)" "" "$(tree_hdl "$WST/TREE.md" | grep -E '── private$')"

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
    "$(tree_hdl "$WTC/TREE.md" | grep -E '── private$')"
expect_eq "generated ip TREE.md equals the clean clone (CR-008)" \
    "$(cat "$WTC/ip_projects/private/cpu/t_tr/TREE.md")" "$(cat "$WST/ip_projects/private/cpu/t_tr/TREE.md")"
# Upload rules I5, MI-08: the TREE.md of an imported IP that is not in
# the import list (its project ignored as a whole) lists the files of
# the project as for a private IP, in the checkout and in the clean
# clone.
expect_ok "make ip KIND=import (not in the import list) with ignored template directories present" \
    mk_in "$WST" ip NAME=t_tim CATEGORY=bus KIND=import
expect_ok "make ip KIND=import (not in the import list) in the clean clone" \
    mk_in "$WTC" ip NAME=t_tim CATEGORY=bus KIND=import
expect_ok "fixture: the project of the imported IP is ignored" \
    tg -C "$WTC" check-ignore -q ip_projects/import/bus/t_tim/Makefile
expect_eq "TREE.md of an imported IP not in the import list lists the project files like a private IP (upload rules I5)" \
    "$(sed 's/t_tr/t_tim/g' "$WTC/ip_projects/private/cpu/t_tr/TREE.md")" \
    "$(cat "$WTC/ip_projects/import/bus/t_tim/TREE.md")"
expect_eq "TREE.md of the imported IP: the same with and without ignored template files (CR-008, upload rules I5)" \
    "$(cat "$WTC/ip_projects/import/bus/t_tim/TREE.md")" "$(cat "$WST/ip_projects/import/bus/t_tim/TREE.md")"
expect_ok "fixture: the TREE.md of the imported IP names its Makefile" \
    grep -qE '── Makefile$' "$WTC/ip_projects/import/bus/t_tim/TREE.md"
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
# Upload rules R1 (changed-rows.md): the IP project places of the new
# shape.
for p in ip_projects/private/cpu/obj_dir projects/verilator_out ip_projects/private/cpu/verilator_out \
    ip_projects/ai/bus/obj_dir ip_projects/import/mem/verilator_out projects/obj_dir; do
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
expect_file "ordinary IP name: project created" "$WSI/ip_projects/private/cpu/t_ok/Makefile"
expect_ok "ordinary project name accepted in the git workspace" \
    mk_in "$WSI" project NAME=t_oks BOARD=zedboard
expect_file "ordinary project name: project created" "$WSI/projects/t_oks/Makefile"
# Upload rules I5, MI-04, MI-05: in the git workspace make ip creates an
# IP of every kind, an imported one too although the default deny of
# imports ignores its project; a name that another rule ignores as a
# whole stays refused for every kind.
for kn in ai:t_ok_ai import:t_ok_imp; do
    k="${kn%%:*}"; n="${kn#*:}"
    expect_ok "ordinary IP name accepted in the git workspace with KIND=$k (upload rules I5)" \
        mk_in "$WSI" ip NAME="$n" CATEGORY=cpu KIND="$k"
    expect_file "ordinary IP name with KIND=$k: project created (upload rules I5)" \
        "$WSI/ip_projects/$k/cpu/$n/Makefile"
done
expect_ok "fixture: the default deny of imports ignores the project of t_ok_imp (upload rules R2)" \
    tg -C "$WSI" check-ignore -q ip_projects/import/cpu/t_ok_imp/Makefile
IGB="$(tree_checksum "$WSI/ip_projects"; tree_checksum "$WSI/projects")"
SRCB="$(tree_checksum "$WSI/src")"
expect_fail "make ip NAME=obj_dir KIND=import still refused (kept, CR2-004, upload rules I5)" "$IGN_MSG" \
    mk_in "$WSI" ip NAME=obj_dir CATEGORY=bus KIND=import
expect_fail "make ip NAME=obj_dir KIND=ai still refused (kept, CR2-004, upload rules I5)" "$IGN_MSG" \
    mk_in "$WSI" ip NAME=obj_dir CATEGORY=cpu KIND=ai
expect_fail "make ip NAME=verilator_out KIND=import still refused (kept, CR2-004, upload rules I5)" "$IGN_MSG" \
    mk_in "$WSI" ip NAME=verilator_out CATEGORY=mem KIND=import
expect_eq "ignored project names with KIND=ai and KIND=import: ip_projects/ and projects/ unchanged" "$IGB" \
    "$(tree_checksum "$WSI/ip_projects"; tree_checksum "$WSI/projects")"
expect_eq "ignored project names with KIND=ai and KIND=import: workspace src unchanged" "$SRCB" \
    "$(tree_checksum "$WSI/src")"

# ============================================================
# Upload Lists at make ip (review CR-001, SR-005)
# ============================================================
# I5 (make ip prints what is uploaded) and I1/I2 (the lists hold only
# names upload_list.sh accepts; every tool that needs a list reads it
# through upload_list.sh and stops when it fails). Bound with the
# developer (round 1): make ip accepts the same names as before; for a
# name the lists cannot hold it warns; KIND=import tells whether the
# name is in the import list; a refused import list stops make ip
# KIND=import before anything is created.

UPL_RSN_UPPER='it does not have the form of a list name: a lower case letter, then a-z, 0-9, _'
UPL_RSN_RES='it is a reserved name of the tree'
# Review CR-010: one reason for every name outside the list form,
# upper case and non-ASCII letters alike (developer's binding).
UPL_RSN_NONASCII="$UPL_RSN_UPPER"
# imp_listed_line / imp_cannot_line <category> <ip> [<reason>] and
# rel_warn_line <ip> <reason>: the expected lines.
imp_listed_line() {
    printf '%s' "[INFO] KIND=import: '$2' is in the import list common/scripts/upload_imports.conf: src/hdl/import/{v_src,vhd_src}/$1/$2/, ip_projects/import/$1/$2/ and src/fw/import/$1/$2/ are uploaded with the next make git-commit; hand-written design code belongs to KIND=private."
}
imp_cannot_line() {
    printf '%s' "[WARNING] KIND=import: '$2' cannot be uploaded: the import list common/scripts/upload_imports.conf cannot hold it ($3), so src/hdl/import/{v_src,vhd_src}/$1/$2/, ip_projects/import/$1/$2/ and src/fw/import/$1/$2/ stay local; hand-written design code belongs to KIND=private."
}
rel_warn_line() {
    printf '%s' "[WARNING] '$1' cannot be in the release list common/scripts/upload_releases.conf ($2): a released IP of this name cannot be uploaded."
}
# ul_notices <output file>: every KIND= notice line and every WARNING
# line of a make ip run, in output order.
ul_notices() { grep -E '^\[(INFO|WARNING)\] KIND=|^\[WARNING\] ' "$1" || :; }

WSU="$TMP/ws_upl"
m5_ws "$WSU" yes
UPLI="$WSU/common/scripts/upload_imports.conf"
printf '%s\n' li lp >"$UPLI"
# ul_ip <label> <expected notice lines> <make ip arguments...>: make ip
# succeeds, the project exists, and its notice and WARNING lines are
# exactly the expected ones.
ul_ip() {
    local label="$1" want="$2" k=private n c a
    shift 2
    for a in "$@"; do
        case "$a" in NAME=*) n="${a#NAME=}" ;; CATEGORY=*) c="${a#CATEGORY=}" ;; KIND=*) k="${a#KIND=}" ;; esac
    done
    expect_ok "$label: make ip succeeds (review CR-001, SR-005)" mk_in "$WSU" ip "$@"
    cp "$OUT" "$TMP/ul_ip_out"
    expect_file "$label: project created" "$WSU/ip_projects/$k/$c/$n/Makefile"
    expect_eq "$label: notice and WARNING lines (review CR-001, SR-005)" "$want" "$(ul_notices "$TMP/ul_ip_out")"
}
ul_ip "KIND=import, name in the import list" "$(imp_listed_line bus li)" ip NAME=li CATEGORY=bus KIND=import
ul_ip "KIND=import, name not in the import list" "$(notice_line import bus nl)" ip NAME=nl CATEGORY=bus KIND=import
ul_ip "KIND=import, a listed name plus a suffix (exact match)" "$(notice_line import cpu li_x)" \
    ip NAME=li_x CATEGORY=cpu KIND=import
ul_ip "KIND=import, a prefix of a listed name (exact match)" "$(notice_line import cpu l)" \
    ip NAME=l CATEGORY=cpu KIND=import
ul_ip "KIND=import, upper-case name" \
    "$(lines "$(imp_cannot_line mem SpiCore "$UPL_RSN_UPPER")" "$(rel_warn_line SpiCore "$UPL_RSN_UPPER")")" \
    ip NAME=SpiCore CATEGORY=mem KIND=import
ul_ip "KIND=import, reserved name include" \
    "$(lines "$(imp_cannot_line mem include "$UPL_RSN_RES")" "$(rel_warn_line include "$UPL_RSN_RES")")" \
    ip NAME=include CATEGORY=mem KIND=import
ul_ip "KIND=private, upper-case name" \
    "$(lines "$(notice_line private cpu Foo)" "$(rel_warn_line Foo "$UPL_RSN_UPPER")")" ip NAME=Foo CATEGORY=cpu
ul_ip "KIND=ai, reserved name src" \
    "$(lines "$(notice_line ai mem src)" "$(rel_warn_line src "$UPL_RSN_RES")")" ip NAME=src CATEGORY=mem KIND=ai
ul_ip "KIND=private, name of the import list (A1: no effect)" "$(notice_line private peripheral lp)" \
    ip NAME=lp CATEGORY=peripheral
# A refused import list (I2, R4): make ip KIND=import stops before it
# creates anything; the reader names the list, never its content;
# another kind does not read the import list.
printf '%s\n' Bad_NAME >"$UPLI"
IPB="$(tree_checksum "$WSU/ip_projects")"
SRCB="$(tree_checksum "$WSU/src")"
UL_RC=0
mk_in "$WSU" ip NAME=ri CATEGORY=cpu KIND=import >"$TMP/ul_ref_out" 2>"$TMP/ul_ref_err" || UL_RC=$?
expect_eq "KIND=import with a refused import list: make ip fails (I2, R4, review SR-005)" fail \
    "$([[ "$UL_RC" -ne 0 ]] && echo fail || echo ok)"
expect_eq "  stdout: the refusal line once (review SR-005)" 1 \
    "$(grep -cxF '[ERROR] The import list is refused (see above; common/scripts/upload_imports.conf); nothing was created.' "$TMP/ul_ref_out")"
expect_eq "  stderr: the reader's [ERROR] line names the list, without its content (I2)" yes:no \
    "$(grep -q '^\[ERROR\].*upload_imports\.conf' "$TMP/ul_ref_err" && echo yes || echo no):$(grep -qi bad_name \
        "$TMP/ul_ref_out" "$TMP/ul_ref_err" && echo yes || echo no)"
expect_eq "  ip_projects/ unchanged" "$IPB" "$(tree_checksum "$WSU/ip_projects")"
expect_eq "  workspace src unchanged" "$SRCB" "$(tree_checksum "$WSU/src")"
ul_ip "KIND=private with a refused import list" "$(notice_line private cpu rp)" ip NAME=rp CATEGORY=cpu
ul_ip "KIND=ai with a refused import list" "$(notice_line ai bus ra)" ip NAME=ra CATEGORY=bus KIND=ai
printf '%s\n' li lp >"$UPLI"
# Review SR-012, CR-014: make ip leaves nothing in TMPDIR (its name
# check uses a temporary file there), after a run that succeeds, after
# a refused import list, and when the list reader is missing.
ULT="$TMP/ul_tmpdir"
mkdir -p "$ULT"
expect_ok "TMPDIR set to an empty directory: make ip KIND=import succeeds (review SR-012, CR-014)" \
    env TMPDIR="$ULT" make -C "$WSU" --no-print-directory ip NAME=tt CATEGORY=cpu KIND=import
expect_eq "  TMPDIR still empty after make ip succeeded (review SR-012, CR-014)" "" "$(ls -A "$ULT")"
printf '%s\n' Bad_NAME >"$UPLI"
UL_RC=0
env TMPDIR="$ULT" make -C "$WSU" --no-print-directory ip NAME=tq CATEGORY=cpu KIND=import >"$TMP/ul_t_out" 2>&1 ||
    UL_RC=$?
expect_eq "TMPDIR set to an empty directory, refused import list: make ip fails (review SR-012, CR-014)" fail \
    "$([[ "$UL_RC" -ne 0 ]] && echo fail || echo ok)"
expect_eq "  TMPDIR still empty after the refused import list (review SR-012, CR-014)" "" "$(ls -A "$ULT")"
printf '%s\n' li lp >"$UPLI"
# The reader missing (I2, R4): make ip cannot check the name against
# the lists and stops before it creates anything, for every kind.
mv "$WSU/common/scripts/upload_list.sh" "$TMP/ul_reader_save"
IPB="$(tree_checksum "$WSU/ip_projects")"
SRCB="$(tree_checksum "$WSU/src")"
for k in private import; do
    UL_RC=0
    env TMPDIR="$ULT" make -C "$WSU" --no-print-directory ip NAME=tm_$k CATEGORY=cpu KIND=$k >"$TMP/ul_m_out" 2>&1 ||
        UL_RC=$?
    expect_eq "upload_list.sh missing: make ip KIND=$k fails with 'Cannot check the name against the upload lists.' (I2, R4)" \
        fail:1 "$([[ "$UL_RC" -ne 0 ]] && echo fail || echo ok):$(grep -cxF \
            '[ERROR] Cannot check the name against the upload lists.' "$TMP/ul_m_out")"
    expect_eq "  nothing created (KIND=$k)" "$IPB:$SRCB" \
        "$(tree_checksum "$WSU/ip_projects"):$(tree_checksum "$WSU/src")"
    expect_eq "  TMPDIR still empty (KIND=$k, review SR-012, CR-014)" "" "$(ls -A "$ULT")"
done
mv "$TMP/ul_reader_save" "$WSU/common/scripts/upload_list.sh"
# Review CR-017 (SR-012): make ip interrupted while its name file
# exists. A stub reader, run at the name check (a call with a file
# argument), sends the signal to its parent, the shell of make ip, and
# exits 0: the signal arrives in that window without any timing. INT
# is not used: a script shell that gets SIGINT while its child exits
# normally may go on (only a terminal sends INT to the whole group).
cp -p "$WSU/common/scripts/upload_list.sh" "$TMP/ul_reader_save"
{
    echo '#!/usr/bin/env bash'
    echo '# Test stub: at the name check, signal the make ip shell.'
    echo 'if [[ $# -ge 2 && -f "$2" ]]; then'
    echo '    echo "name file present: $(basename "$(dirname "$2")")" >>"$UL_STUB_REC"'
    echo '    kill -"$UL_STUB_SIG" "$PPID"'
    echo 'fi'
    echo 'exit 0'
} >"$WSU/common/scripts/upload_list.sh"
chmod 755 "$WSU/common/scripts/upload_list.sh"
IPB="$(tree_checksum "$WSU/ip_projects")"
SRCB="$(tree_checksum "$WSU/src")"
for sig in TERM HUP; do
    rm -f "$TMP/ul_stub_rec"
    UL_RC=0
    env TMPDIR="$ULT" UL_STUB_SIG="$sig" UL_STUB_REC="$TMP/ul_stub_rec" \
        make -C "$WSU" --no-print-directory ip NAME="ts_$(echo "$sig" | tr 'A-Z' 'a-z')" CATEGORY=cpu \
        >"$TMP/ul_s_out" 2>&1 || UL_RC=$?
    expect_eq "fixture: the stub reader sent SIG$sig while the name file existed in TMPDIR (review CR-017)" \
        "name file present: $(basename "$ULT")" "$(cat "$TMP/ul_stub_rec" 2>/dev/null)"
    expect_eq "make ip interrupted by SIG$sig at the name check fails (review CR-017, SR-012)" fail \
        "$([[ "$UL_RC" -ne 0 ]] && echo fail || echo ok)"
    expect_eq "  not the reader-failure path: no 'Cannot check the name' line (SIG$sig)" no \
        "$(grep -q 'Cannot check the name' "$TMP/ul_s_out" && echo yes || echo no)"
    expect_eq "  TMPDIR still empty after SIG$sig (review CR-017, SR-012)" "" "$(ls -A "$ULT")"
    expect_eq "  nothing created (SIG$sig)" "$IPB:$SRCB" \
        "$(tree_checksum "$WSU/ip_projects"):$(tree_checksum "$WSU/src")"
    find "${ULT:?}" -mindepth 1 -maxdepth 1 -name 'rtl_ip_name.*' -exec rm -f -- {} +
done
cp -p "$TMP/ul_reader_save" "$WSU/common/scripts/upload_list.sh"
# Review CR-010 (I1 decision): a name with a non-ASCII letter that
# make ip accepts under a UTF-8 locale gets the true reason, in the
# import warning and in the release warning. Review CR-016: whether
# make ip accepts such a name depends on how the C library treats the
# ranges of its name pattern in that locale, not on the locale being
# installed. The precondition is therefore make ip itself: a name it
# refuses as invalid there gives NOT TESTED (the case cannot occur).
# ul_ip_na <label> <expected notice lines> <make ip arguments...>: as
# ul_ip, after that precondition.
ul_ip_na() {
    local label="$1" want="$2" k=private n c a rc=0
    shift 2
    for a in "$@"; do
        case "$a" in NAME=*) n="${a#NAME=}" ;; CATEGORY=*) c="${a#CATEGORY=}" ;; KIND=*) k="${a#KIND=}" ;; esac
    done
    mk_in "$WSU" ip "$@" >"$TMP/ul_ip_out" 2>&1 || rc=$?
    if [[ "$rc" -ne 0 ]] && grep -q 'Invalid project name' "$TMP/ul_ip_out" && [[ ! -e "$WSU/ip_projects/$k/$c/$n" ]]; then
        echo "[NOT TESTED] $label: make ip does not accept this name under LC_ALL=$LC_ALL (review CR-016)."
        return 0
    fi
    cp "$TMP/ul_ip_out" "$OUT"
    expect_eq "$label: make ip succeeds (review CR-001, SR-005)" 0 "$rc"
    expect_file "$label: project created" "$WSU/ip_projects/$k/$c/$n/Makefile"
    expect_eq "$label: notice and WARNING lines (review CR-001, SR-005)" "$want" "$(ul_notices "$TMP/ul_ip_out")"
}
UL_UTF8="$(locale -a 2>/dev/null | grep -ixE 'en_US\.utf-?8' | head -n 1)"
if [[ -z "$UL_UTF8" ]]; then
    echo "[NOT TESTED] make ip with a non-ASCII name (review CR-010): no en_US UTF-8 locale in 'locale -a'."
else
    UL_LC_SAVE="${LC_ALL-}"
    UL_LC_SET="${LC_ALL+set}"
    export LC_ALL="$UL_UTF8"
    UL_NA1="caf$(printf '\303\251')"
    UL_NA2="$(printf '\303\261')u"
    ul_ip_na "KIND=import, non-ASCII name under $UL_UTF8" \
        "$(lines "$(imp_cannot_line cpu "$UL_NA1" "$UPL_RSN_NONASCII")" "$(rel_warn_line "$UL_NA1" "$UPL_RSN_NONASCII")")" \
        ip NAME="$UL_NA1" CATEGORY=cpu KIND=import
    # Review CR-22005: such a name cannot name encrypted results, so a
    # private IP of that name gives ENC.
    ul_ip_na "KIND=private, non-ASCII name under $UL_UTF8" \
        "$(lines "$(notice_line private mem "$UL_NA2")" "$(rel_warn_line "$UL_NA2" "$UPL_RSN_NONASCII")")" \
        ip NAME="$UL_NA2" CATEGORY=mem ENC=mem/t_na2
    if [[ -e "$WSU/ip_projects/private/mem/$UL_NA2" ]]; then
        UL_NA3="$(printf '\303\261')v"
        UL_IPB="$(tree_checksum "$WSU/ip_projects")"
        expect_fail "KIND=private, non-ASCII name under $UL_UTF8 without ENC: refused (review CR-22005)" \
            'cannot name encrypted results .*give ENC="mem/<name>" .*nothing was changed\.$' \
            mk_in "$WSU" ip NAME="$UL_NA3" CATEGORY=mem
        expect_eq "  ip_projects/ unchanged (review CR-22005)" "$UL_IPB" "$(tree_checksum "$WSU/ip_projects")"
    fi
    if [[ -n "$UL_LC_SET" ]]; then export LC_ALL="$UL_LC_SAVE"; else unset LC_ALL; fi
fi

# ============================================================
# Category List (one place, B2)
# ============================================================
# make ip reads the categories from common/scripts/
# hdl_categories.conf (one name per line). Only the copy in a
# temporary workspace is changed.

WSCAT="$TMP/ws_cat"
m5_ws "$WSCAT" yes
CATF="$WSCAT/common/scripts/hdl_categories.conf"
cp "$CATF" "$TMP/cats.orig" 2>/dev/null || : > "$TMP/cats.orig"
expect_eq "category list: hdl_categories.conf holds exactly cpu, bus, peripheral, mem (B2)" \
    "$(lines bus cpu mem peripheral)" "$(grep -vE '^[[:space:]]*(#|$)' "$TMP/cats.orig" | LC_ALL=C sort)"
expect_eq "category list: a non-empty file with one lower-case name per line below its comment header (B2, F3)" "non-empty:" \
    "$([[ -s "$CATF" ]] && echo non-empty):$(grep -vE '^([a-z]+|#.*)$' "$TMP/cats.orig")"
SRCB="$(tree_checksum "$WSCAT/src")"
expect_cat_refused "category list: dsp refused while not in the list" \
    mk_in "$WSCAT" ip NAME=t_dsp CATEGORY=dsp
expect_eq "category list: refused dsp created nothing" "$SRCB" "$(tree_checksum "$WSCAT/src")"
{ grep '^[a-z]' "$TMP/cats.orig"; echo dsp; } > "$CATF"
expect_listed_refusal "category list: the refusal shows the list of the file, dsp included (B2)" \
    "CATEGORY cpu bus peripheral mem dsp" mk_in "$WSCAT" ip NAME=t_x CATEGORY=xyz
expect_ok "category list: dsp added to the list, make ip accepts it (one place, B2)" \
    mk_in "$WSCAT" ip NAME=t_dsp CATEGORY=dsp
expect_eq "category list: CATEGORY=dsp creates v_src/dsp/<ip>/include and vhd_src/dsp/<ip> (B2)" "yes yes" \
    "$(is_dir "$WSCAT/src/hdl/private/v_src/dsp/t_dsp/include") $(is_dir "$WSCAT/src/hdl/private/vhd_src/dsp/t_dsp")"
check_hdl_vars "category list: CATEGORY=dsp" "$WSCAT/ip_projects/private/dsp/t_dsp/Makefile" t_dsp private dsp
grep -vx 'mem' "$TMP/cats.orig" > "$CATF"
SRCB="$(tree_checksum "$WSCAT/src")"
expect_cat_refused "category list: mem removed from the list, make ip refuses it (one place, B2)" \
    mk_in "$WSCAT" ip NAME=t_mem CATEGORY=mem
expect_eq "category list: refused mem created no project" "" "$(ls -d "$WSCAT"/ip_projects/*/*/t_mem 2>/dev/null)"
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
    expect_fail "$1: make ip refused, message names the file (D6)" 'hdl_categories\.conf' \
        mk_in "$WSCAT" ip NAME=t_d6 CATEGORY=cpu
    expect_eq "$1: no 'Unknown CATEGORY', 'Allowed categories', or 'CATEGORY is required' after the list refusal (D6, CR-B-103)" "" \
        "$(grep -E 'Unknown CATEGORY|Allowed categories|CATEGORY is required' "$OUT")"
    expect_eq "$1: no project created (D6)" "" "$(ls -d "$WSCAT"/ip_projects/*/*/t_d6 2>/dev/null)"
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
printf '\n%s\n\n%s\n\n\n%s\n%s\n\n' $(grep '^[a-z]' "$TMP/cats.orig") > "$CATF"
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
# The hash_* cases: a comment changes nothing about what is refused
# before it (F2). The former* cases: the list is good, and the file
# of its former name (hdl_categories.txt) exists beside it (F4).
D9_CASES="link dir cr upper pct star slash space common private import ai src hdl v_src vhd_src include
enc instance rtl_common hash_space hash_lead hash_cr hash_upper hash_reserved
trail_space trail_tab comments_only byte_cr byte_esc byte_utf8 byte_nul long_line
former former_empty former_link former_dir"
d9_list() {
    local f="$1"
    rm -rf "$f" "${f%.conf}.txt"
    case "$2" in
        hash_space) printf '%s\n' cpu bus peripheral mem 'qzxv space # note' >"$f" ;;
        hash_lead) printf '%s\n' cpu bus peripheral mem ' qzxv # note' >"$f" ;;
        hash_cr) printf '%s\n' cpu bus peripheral mem >"$f"; printf 'qzxv_cr\r # note\n' >>"$f" ;;
        hash_upper) printf '%s\n' cpu bus peripheral mem 'QZXV_UP # note' >"$f" ;;
        hash_reserved) printf '%s\n' cpu bus peripheral mem 'common # qzxv' >"$f" ;;
        # CR-9703: blanks after a name stay refused without a comment;
        # a list of comments holds no name.
        trail_space) printf '%s\n' cpu bus peripheral mem 'qzxv ' >"$f" ;;
        trail_tab) printf 'cpu\nbus\nperipheral\nmem\nqzxv\t\n' >"$f" ;;
        comments_only) printf '%s\n' '# qzxv' '   # qzxv' '#' >"$f" ;;
        # SR-9701, SR-9704: bytes and line length of the whole file.
        byte_cr) printf 'cpu\nbus\nperipheral\nmem # qzxv\r\n' >"$f" ;;
        byte_esc) printf 'cpu\nbus\nperipheral\nmem\n# qzxv \033[2K\n' >"$f" ;;
        byte_utf8) printf 'cpu\nbus\nperipheral\nmem\n# qzxv \303\251\n' >"$f" ;;
        byte_nul) printf 'cpu\nbus\nperipheral\nmem\n# qzxv\000x\n' >"$f" ;;
        long_line) { printf 'cpu\nbus\nperipheral\nmem\nqzxv'; printf '%996s' ''; printf '#\n'; } >"$f" ;;
        former) printf '%s\n' cpu bus peripheral mem >"$f"; printf '%s\n' qzxv_former >"${f%.conf}.txt" ;;
        former_empty) printf '%s\n' cpu bus peripheral mem >"$f"; : >"${f%.conf}.txt" ;;
        former_link) printf '%s\n' cpu bus peripheral mem >"$f"; ln -s "$TMP/qzxv_no_such_file" "${f%.conf}.txt" ;;
        former_dir) printf '%s\n' cpu bus peripheral mem >"$f"; mkdir "${f%.conf}.txt" ;;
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
    case "$3" in
        former*) grep -qF 'hdl_categories.txt' "$1" || echo "former file not named" ;;
    esac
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
rm -rf "$CATF" "${CATF%.conf}.txt"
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
    "0:$(grep '^[a-z]' "$TMP/cats.orig")" "$RC:$(cat "$TMP/r_out")"
expect_eq "reader: the list prints cpu, bus, peripheral, mem (B2, D9)" "$(lines cpu bus peripheral mem)" \
    "$(cat "$TMP/r_out")"
# shellcheck disable=SC2046
printf '\n%s\n\n  \n%s\n\t\n%s\n%s\n\n' $(grep '^[a-z]' "$TMP/cats.orig") > "$CATF"
rdr_run
expect_eq "reader: blank and white-space-only lines ignored (D6, D9)" \
    "0:$(grep '^[a-z]' "$TMP/cats.orig")" "$RC:$(cat "$TMP/r_out")"
# F2, F3: comments are dropped; the shipped list starts with one.
printf '%s\n' '# qzxv head' 'cpu   # qzxv note' '' '   # qzxv' 'bus#qzxv # again' '#' \
    "peripheral$(printf '\t')# qzxv" mem > "$CATF"
rdr_run
expect_eq "reader: comments dropped: a whole line, after a name (with blanks, a tab, or none), # alone (F2)" \
    "0:$(lines cpu bus peripheral mem):" "$RC:$(cat "$TMP/r_out"):$(cat "$TMP/r_err")"
expect_eq "reader: the shipped list starts with a comment header (F3)" "#" "$(head -c 1 "$TMP/cats.orig")"
{ printf 'cpu'; printf '%996s' ''; printf '#\n'; printf '%1000s\n' ''; printf 'bus\n'; } > "$CATF"
rdr_run
expect_eq "reader: lines of exactly 1000 characters are read (boundary, SR-9704)" "0:$(lines cpu bus):" \
    "$RC:$(cat "$TMP/r_out"):$(cat "$TMP/r_err")"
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
    [[ "$(grep -c '^\[ERROR\] ' "$TMP/r_err")" == 1 ]] || D9P="$D9P not-one-error-line"
    [[ "$RC" == 1 ]] || D9P="$D9P exit-not-1"
    { echo "problems: $D9P"; echo "--- stdout"; cat "$TMP/r_out"; echo "--- stderr"; cat "$TMP/r_err"; } >"$OUT"
    if [[ -z "$D9P" ]]; then
        report ok "reader: list refused ($c): non-zero exit, nothing on stdout, file named, no content (D9)"
    else
        report fail "reader: list refused ($c): non-zero exit, nothing on stdout, file named, no content (D9)"
    fi
    rm -rf "$CATF" "${CATF%.conf}.txt"
    cp "$TMP/cats.orig" "$CATF"
done

# ============================================================
# Upload Lists (I1, I2, I5)
# ============================================================
# common/scripts/upload_list.sh is the only reader of the two lists
# common/scripts/upload_imports.conf and upload_releases.conf (one IP
# name per line, blank lines skipped, like hdl_categories.conf). A
# refused list: non-zero exit, nothing on stdout, a message naming
# the file, never the content of a line. Only the copies in a
# temporary workspace are changed.

WSUL="$TMP/ws_ul"
m5_ws "$WSUL" yes
ULR="$WSUL/common/scripts/upload_list.sh"
# ul_file <imports|releases>: the list file of the temporary workspace.
ul_file() {
    case "$1" in
        imports) echo "$WSUL/common/scripts/upload_imports.conf" ;;
        *) echo "$WSUL/common/scripts/upload_releases.conf" ;;
    esac
}
# ul_run <arguments...>: run the reader from another directory; RC,
# $TMP/ul_out, $TMP/ul_err.
ul_run() { RC=0; (cd "$TMP" && "$ULR" "$@") >"$TMP/ul_out" 2>"$TMP/ul_err" || RC=$?; }

for L in imports releases; do
    F="$(ul_file "$L")"
    FN="$(basename "$F")"
    expect_eq "upload list $FN: shipped as a regular file, not a symbolic link (I1)" "yes" \
        "$([[ -f "$RTL_ROOT/common/scripts/$FN" && ! -L "$RTL_ROOT/common/scripts/$FN" ]] && echo yes || echo no)"
    expect_eq "upload list $FN: the shipped list holds no name (A1)" "" \
        "$(grep -vE '^[[:space:]]*(#|$)' "$RTL_ROOT/common/scripts/$FN")"
    ul_run "$L"
    expect_eq "upload list $FN: the shipped list: exit 0, no output (A1, I2)" "0::" \
        "$RC:$(cat "$TMP/ul_out"):$(cat "$TMP/ul_err")"
    cp "$F" "$TMP/ul_orig"
    printf '\n\n' >"$F"
    ul_run "$L"
    expect_eq "upload list $FN: blank lines only: exit 0, no name (I1)" "0:" "$RC:$(cat "$TMP/ul_out")"
    printf '\n%s\n  \n%s\n\t\n%s' t_ip spi m_2 >"$F"
    ul_run "$L"
    expect_eq "upload list $FN: names in file order, blank lines skipped, last line without newline read (I1, I2)" \
        "0:$(lines t_ip spi m_2)" "$RC:$(cat "$TMP/ul_out")"
    printf '%s\n' a a1 a_b z9_ >"$F"
    ul_run "$L"
    expect_eq "upload list $FN: lower case letter, then a-z 0-9 _ accepted (I1 boundary)" \
        "0:$(lines a a1 a_b z9_)" "$RC:$(cat "$TMP/ul_out")"
    # F2: the text from the first # of a line to its end is a comment,
    # dropped with the blanks before it; what is left is a name or
    # nothing.
    printf '%s\n' '# qzxv head' 't_ip   # qzxv note' '' '   # qzxv' 'spi#qzxv # again' '#' \
        "m_2$(printf '\t')# qzxv" >"$F"
    ul_run "$L"
    expect_eq "upload list $FN: comments dropped: a whole line, after a name (with blanks, a tab, or none), # alone (F2)" \
        "0:$(lines t_ip spi m_2):" "$RC:$(cat "$TMP/ul_out"):$(cat "$TMP/ul_err")"
    printf 't_ip\n# qzxv last line without newline' >"$F"
    ul_run "$L"
    expect_eq "upload list $FN: a comment as the last line without a newline (F2)" \
        "0:t_ip:" "$RC:$(cat "$TMP/ul_out"):$(cat "$TMP/ul_err")"
    printf '%s\n' '# qzxv only' '   # qzxv' '#' >"$F"
    ul_run "$L"
    expect_eq "upload list $FN: comments only: exit 0, no name (F2)" "0::" \
        "$RC:$(cat "$TMP/ul_out"):$(cat "$TMP/ul_err")"
    { printf 'm_2'; printf '%996s' ''; printf '#\n'; printf '%1000s\n' ''; } >"$F"
    ul_run "$L"
    expect_eq "upload list $FN: lines of exactly 1000 characters are read (boundary, SR-9704)" "0:m_2:" \
        "$RC:$(cat "$TMP/ul_out"):$(cat "$TMP/ul_err")"
    expect_eq "upload list $FN: the shipped list starts with a comment header (F3)" "#" \
        "$(head -c 1 "$RTL_ROOT/common/scripts/$FN")"
    # Refused lists. Every bad line holds the marker qzxv (any letter
    # case), which must never be printed. The hash_* cases: a comment
    # changes nothing about what is refused before it (F2). The
    # former* cases: the list is good, and the file of its former
    # name (.txt) exists beside it (F4).
    FORMER="${F%.conf}.txt"
    for c in link dir missing upper star qmark bracket bang lslash tslash space dash dot crlf dup \
        hash_space hash_lead hash_cr hash_dup hash_reserved hash_nul hash_upper \
        byte_cr byte_esc byte_vt byte_utf8 byte_del long_line long_blank \
        former former_empty former_link former_dir \
        digit lunder nul common private import ai src hdl v_src vhd_src include enc instance rtl_common; do
        rm -rf "$F" "$FORMER"
        case "$c" in
            hash_space) printf '%s\n' t_ip 'qzxv x # note' >"$F" ;;
            hash_lead) printf '%s\n' t_ip ' qzxv # note' >"$F" ;;
            hash_cr) printf '%s\n' t_ip >"$F"; printf 'qzxv_cr\r # note\n' >>"$F" ;;
            hash_dup) printf '%s\n' 'qzxv_dup # one' t_ip 'qzxv_dup#two' >"$F" ;;
            hash_reserved) printf '%s\n' t_ip 'common # qzxv' >"$F" ;;
            hash_nul) printf 't_ip\n# qzxv\000x\n' >"$F" ;;
            hash_upper) printf '%s\n' t_ip 'QZXV_UP # note' >"$F" ;;
            # SR-9701: a comment holds printable ASCII and tabs only, so
            # that no viewer shows a list other than the one that is read.
            byte_cr) printf 't_ip\nqzxv # note\r\n' >"$F" ;;
            byte_esc) printf 't_ip\n# qzxv \033[2K\n' >"$F" ;;
            byte_vt) printf 't_ip\n# note\013qzxv\n' >"$F" ;;
            byte_utf8) printf 't_ip\n# qzxv \303\251\n' >"$F" ;;
            byte_del) printf 't_ip\n# qzxv \177\n' >"$F" ;;
            # SR-9704: no line of more than 1000 characters.
            long_line) { printf 't_ip\nqzxv'; printf '%996s' ''; printf '#\n'; } >"$F" ;;
            long_blank) { printf 't_ip\n'; printf '%1001s\n' ''; } >"$F" ;;
            former) printf '%s\n' t_ip >"$F"; printf '%s\n' qzxv_former >"$FORMER" ;;
            former_empty) printf '%s\n' t_ip >"$F"; : >"$FORMER" ;;
            former_link) printf '%s\n' t_ip >"$F"; ln -s "$TMP/qzxv_no_such_file" "$FORMER" ;;
            former_dir) printf '%s\n' t_ip >"$F"; mkdir "$FORMER" ;;
            link) printf '%s\n' t_ip qzxv_link >"$TMP/ul_target"; ln -s "$TMP/ul_target" "$F" ;;
            dir) mkdir "$F"; printf '%s\n' t_ip >"$F/x" ;;
            missing) ;;
            upper) printf '%s\n' t_ip QZXV_UP >"$F" ;;
            star) printf '%s\n' t_ip 'qzxv_*' >"$F" ;;
            qmark) printf '%s\n' t_ip 'qzxv?' >"$F" ;;
            bracket) printf '%s\n' t_ip '[q]zxv' >"$F" ;;
            bang) printf '%s\n' t_ip '!qzxv' >"$F" ;;
            lslash) printf '%s\n' t_ip '/qzxv' >"$F" ;;
            tslash) printf '%s\n' t_ip 'qzxv/' >"$F" ;;
            space) printf '%s\n' t_ip 'qzxv x' >"$F" ;;
            dash) printf '%s\n' t_ip 'qzxv-x' >"$F" ;;
            dot) printf '%s\n' t_ip 'qzxv.x' >"$F" ;;
            crlf) printf '%s\n' t_ip >"$F"; printf 'qzxv_cr\r\n' >>"$F" ;;
            dup) printf '%s\n' qzxv_dup t_ip qzxv_dup >"$F" ;;
            digit) printf '%s\n' t_ip 9qzxv >"$F" ;;
            lunder) printf '%s\n' t_ip _qzxv >"$F" ;;
            nul) printf 't_ip\nqzxv\000x\n' >"$F" ;;
            *) printf '%s\n' t_ip "$c" >"$F" ;;
        esac
        ul_run "$L"
        P=""
        [[ "$RC" != 0 ]] || P="$P exit-0"
        [[ ! -s "$TMP/ul_out" ]] || P="$P stdout-not-empty"
        grep -qF "$FN" "$TMP/ul_err" || P="$P list-file-not-named"
        if cat "$TMP/ul_out" "$TMP/ul_err" | grep -qi 'qzxv'; then P="$P content-printed"; fi
        if grep -qF "'$c'" "$TMP/ul_err"; then P="$P reserved-name-printed"; fi
        [[ "$(grep -c '^\[ERROR\] ' "$TMP/ul_err")" == 1 ]] || P="$P not-one-error-line"
        case "$c" in
            former*) grep -qF "${FN%.conf}.txt" "$TMP/ul_err" || P="$P former-file-not-named"
                [[ "$RC" == 1 ]] || P="$P exit-not-1" ;;
        esac
        { echo "problems: $P"; echo "--- stdout"; cat "$TMP/ul_out"; echo "--- stderr"; cat "$TMP/ul_err"; } >"$OUT"
        if [[ -z "$P" ]]; then
            report ok "upload list $FN refused ($c): non-zero exit, nothing on stdout, file named, no content (I1, I2, R4)"
        else
            report fail "upload list $FN refused ($c): non-zero exit, nothing on stdout, file named, no content (I1, I2, R4)"
        fi
    done
    rm -rf "$F" "$FORMER"
    cp "$TMP/ul_orig" "$F"
done
# The optional file argument: the reader checks and prints that file
# (I2, the developer's interface).
printf '%s\n' t_fa spi_x >"$TMP/ul_given.txt"
ul_run imports "$TMP/ul_given.txt"
expect_eq "upload list reader with a file argument prints the names of that file (I2)" \
    "0:$(lines t_fa spi_x)" "$RC:$(cat "$TMP/ul_out")"
printf '%s\n' t_fa QZXV_UP >"$TMP/ul_given_bad.txt"
ul_run releases "$TMP/ul_given_bad.txt"
expect_eq "upload list reader with a refused file argument: non-zero exit, nothing on stdout, file named, no content (I2, R4)" \
    "fail:::yes:no" "$([[ "$RC" != 0 ]] && echo fail || echo ok)::$(cat "$TMP/ul_out"):$(grep -qF ul_given_bad.txt \
        "$TMP/ul_err" && echo yes || echo no):$(grep -qi qzxv "$TMP/ul_err" && echo yes || echo no)"
# F4 speaks of the list itself: a former file beside it does not
# stop the check of a copy given as the file argument.
printf '%s\n' qzxv_former >"$WSUL/common/scripts/upload_imports.txt"
ul_run imports "$TMP/ul_given.txt"
expect_eq "upload list reader with a file argument: a former file beside the list does not stop the check of the copy (F4)" \
    "0:$(lines t_fa spi_x)" "$RC:$(cat "$TMP/ul_out")"
ul_run imports
expect_eq "  the list itself is refused meanwhile (F4)" "fail:" "$([[ "$RC" != 0 ]] && echo fail || echo ok):$(cat "$TMP/ul_out")"
rm -f "$WSUL/common/scripts/upload_imports.txt"
# ul_usage: non-zero exit, nothing on stdout, an [ERROR] line on
# stderr (not a shell error about a missing reader).
ul_usage() {
    printf '%s:%s:%s' "$([[ "$RC" != 0 ]] && echo fail || echo ok)" "$(cat "$TMP/ul_out")" \
        "$(grep -c '^\[ERROR\] ' "$TMP/ul_err")"
}
ul_run
expect_eq "upload list reader without a list name: non-zero exit, nothing on stdout, [ERROR] line (I2)" "fail::1" \
    "$(ul_usage)"
expect_eq "  the usage line names the lists (I2)" \
    "[ERROR] Usage: upload_list.sh <imports|releases|locals> [<file>]" "$(cat "$TMP/ul_err")"
for a in other ips IMPORTS; do
    ul_run "$a"
    expect_eq "upload list reader with the unknown list name '$a': non-zero exit, nothing on stdout, [ERROR] line (I2)" \
        "fail::1" "$(ul_usage)"
done

# The local list (common/scripts/local_projects.conf, list name
# locals): project names, which may hold upper case letters and may
# be a reserved name of the source tree; the other rules are those
# of the two IP lists.
ULL="$WSUL/common/scripts/local_projects.conf"
expect_eq "local list: shipped as a regular file, not a symbolic link" "yes" \
    "$([[ -f "$RTL_ROOT/common/scripts/local_projects.conf" && ! -L "$RTL_ROOT/common/scripts/local_projects.conf" ]] &&
        echo yes || echo no)"
expect_eq "local list: the shipped list holds no name" "" \
    "$(grep -vE '^[[:space:]]*(#|$)' "$RTL_ROOT/common/scripts/local_projects.conf")"
ul_run locals
expect_eq "local list: the shipped list: exit 0, no output" "0::" \
    "$RC:$(cat "$TMP/ul_out"):$(cat "$TMP/ul_err")"
printf '%s\n' kv260_demo EVAL_Board2 '' common a >"$ULL"
ul_run locals
expect_eq "local list: project names in file order, upper case letters and tree names accepted, blank lines skipped" \
    "0:kv260_demo EVAL_Board2 common a:" "$RC:$(tr '\n' ' ' <"$TMP/ul_out" | sed 's/ $//'):$(cat "$TMP/ul_err")"
# ul_local_refused <name> <content...>: the list with these lines is
# refused: non-zero exit, nothing on stdout, one [ERROR] line that
# names the file and not the line.
ul_local_refused() {
    local name="$1"
    shift
    printf '%s\n' "$@" >"$ULL"
    ul_run locals
    expect_eq "local list refused: $name" "fail::1:yes:no" \
        "$([[ "$RC" != 0 ]] && echo fail || echo ok):$(cat "$TMP/ul_out"):$(grep -c '^\[ERROR\] ' "$TMP/ul_err"):$(grep -qF \
            common/scripts/local_projects.conf "$TMP/ul_err" && echo yes || echo no):$(grep -qi qzxv "$TMP/ul_err" &&
            echo yes || echo no)"
}
ul_local_refused "a name that starts with a digit" ok_name 1qzxv
ul_local_refused "a name that starts with '_'" _qzxv
ul_local_refused "a name with '-'" qzxv-b
ul_local_refused "a name with '/'" qzxv/b
ul_local_refused "a name with a wildcard" 'qzxv*'
ul_local_refused "a name with a space" 'qzxv b'
ul_local_refused "a name with a trailing space" 'qzxv '
ul_local_refused "a name with a leading '!'" '!qzxv'
ul_local_refused "a name with a space before a comment" 'qzxv b # note'
ul_local_refused "a name after a blank, before a comment" ' qzxv # note'
ul_local_refused "a name twice, once before a comment" 'qzxv # one' other qzxv
printf 'ok_name # qzxv\r\n' >"$ULL"
ul_run locals
expect_eq "local list refused: a carriage return inside a comment (SR-9701)" "fail::1:no" \
    "$([[ "$RC" != 0 ]] && echo fail || echo ok):$(cat "$TMP/ul_out"):$(grep -c '^\[ERROR\] ' "$TMP/ul_err"):$(grep -qi qzxv \
        "$TMP/ul_err" && echo yes || echo no)"
printf '# note\r\013qzxv\n' >"$ULL"
ul_run locals
expect_eq "local list refused: a name shown only through control characters in a comment (SR-9701)" "fail::1:no" \
    "$([[ "$RC" != 0 ]] && echo fail || echo ok):$(cat "$TMP/ul_out"):$(grep -c '^\[ERROR\] ' "$TMP/ul_err"):$(grep -qi qzxv \
        "$TMP/ul_err" && echo yes || echo no)"
printf '%s\n' '# qzxv head' 'T_Loc   # qzxv note' '' '   # qzxv' 'kv260#qzxv' '#' >"$ULL"
ul_run locals
expect_eq "local list: comments dropped: a whole line, after a name, # alone (F2)" "0:$(lines T_Loc kv260):" \
    "$RC:$(cat "$TMP/ul_out"):$(cat "$TMP/ul_err")"
for c in file empty link dir; do
    printf '%s\n' ok_name >"$ULL"
    case "$c" in
        file) printf '%s\n' qzxv_former >"${ULL%.conf}.txt" ;;
        empty) : >"${ULL%.conf}.txt" ;;
        link) ln -s "$TMP/qzxv_no_such_file" "${ULL%.conf}.txt" ;;
        dir) mkdir "${ULL%.conf}.txt" ;;
    esac
    ul_run locals
    expect_eq "local list refused: the former file local_projects.txt beside it ($c): nothing on stdout, one [ERROR] line, both files named, no content (F4)" \
        "1::1:yes:yes:no" \
        "$RC:$(cat "$TMP/ul_out"):$(grep -c '^\[ERROR\] ' "$TMP/ul_err"):$(grep -qF \
            common/scripts/local_projects.conf "$TMP/ul_err" && echo yes || echo no):$(grep -qF \
            common/scripts/local_projects.txt "$TMP/ul_err" && echo yes || echo no):$(grep -qi qzxv "$TMP/ul_err" &&
            echo yes || echo no)"
    rm -rf "${ULL%.conf}.txt"
done
ul_local_refused "a name twice" qzxv other qzxv
printf 'qzxv\r\n' >"$ULL"
ul_run locals
expect_eq "local list refused: a carriage return" "fail:" "$([[ "$RC" != 0 ]] && echo fail || echo ok):$(cat "$TMP/ul_out")"
rm -f "$ULL"
ul_run locals
expect_eq "local list refused: missing file" "fail:" "$([[ "$RC" != 0 ]] && echo fail || echo ok):$(cat "$TMP/ul_out")"
ln -s upload_imports.conf "$ULL"
ul_run locals
expect_eq "local list refused: a symbolic link" "fail:" "$([[ "$RC" != 0 ]] && echo fail || echo ok):$(cat "$TMP/ul_out")"
rm -f "$ULL"
: >"$ULL"
# Shell options from the environment do not change the name rules
# (review SR-005).
printf '%s\n' FOO >"$(ul_file imports)"
RC=0
(cd "$TMP" && env BASHOPTS=nocasematch "$ULR" imports) >"$TMP/ul_out" 2>"$TMP/ul_err" || RC=$?
expect_eq "import list: an upper case name is refused also with BASHOPTS=nocasematch in the environment" "fail:" \
    "$([[ "$RC" != 0 ]] && echo fail || echo ok):$(cat "$TMP/ul_out")"
: >"$(ul_file imports)"
# The IP lists keep their own name rule.
printf '%s\n' EVAL_Board2 >"$(ul_file imports)"
ul_run imports
expect_eq "import list: a name with upper case letters is still refused" "fail:" \
    "$([[ "$RC" != 0 ]] && echo fail || echo ok):$(cat "$TMP/ul_out")"
: >"$(ul_file imports)"

# Requirements v2: the import list does not stop make ip (the v1
# refusal of KIND=import with a listed name is gone); a refused list
# stops make git-upload-list (test_git_workflow.sh).
printf '%s\n' t_ul >"$(ul_file imports)"
expect_ok "make ip KIND=import with a name of the import list accepted (upload rules I5)" \
    mk_in "$WSUL" ip NAME=t_ul CATEGORY=cpu KIND=import
expect_file "  project created below import/cpu/ (upload rules R1)" "$WSUL/ip_projects/import/cpu/t_ul/Makefile"
: >"$(ul_file imports)"

# ============================================================
# Shared Project of a Category (part C: C1, C3, I1, I7)
# ============================================================
# make ip NAME=common CATEGORY=<c> [KIND=<k>] creates the shared
# project ip_projects/<kind>/<category>/common/ and the HDL places
# src/hdl/<kind>/v_src/<category>/common/include/ and
# src/hdl/<kind>/vhd_src/<category>/common/, no src/fw/ directory;
# one per kind and category. Every other IP name stays unique in the
# workspace; a shared project and an ordinary IP never block each
# other. CATEGORY stays required, rtl_common stays reserved.

WSS="$TMP/ws_shared"
m5_ws "$WSS" yes
: >"$WSS/common/scripts/upload_imports.conf"
: >"$WSS/common/scripts/upload_releases.conf"
SHP="$WSS/ip_projects"
# sh_src_added <earlier file list of src/>: files added below src/.
sh_src_added() {
    printf '%s\n' "$1" > "$TMP/sh_before.txt"
    file_list "$WSS/src" > "$TMP/sh_now.txt"
    LC_ALL=C comm -13 "$TMP/sh_before.txt" "$TMP/sh_now.txt"
}
sh_state() { tree_checksum "$WSS/ip_projects"; tree_checksum "$WSS/src"; }
# sh_line <output file> <kind> <category>: the lines that name the run
# as the shared project (the word shared) and its kind and category.
sh_line() { grep -i 'shared' "$1" | grep -w -- "$2" | grep -w -- "$3"; }

# An ordinary IP of kind ai and category peripheral first: it does
# not block the shared project of that kind and category (I7).
expect_ok "shared project: fixture, ordinary IP t_sh in ai/peripheral" \
    mk_in "$WSS" ip NAME=t_sh CATEGORY=peripheral KIND=ai
cp "$OUT" "$TMP/sh_ord_out.txt"
expect_eq "shared project: an ordinary make ip does not call itself a shared project (I7)" "" \
    "$(grep -i 'shared project' "$TMP/sh_ord_out.txt")"
# Existing HDL below src/hdl/ai/v_src/cpu/common/ (A2): left untouched.
mkdir -p "$WSS/src/hdl/ai/v_src/cpu/common"
echo "dummy fixture text" > "$WSS/src/hdl/ai/v_src/cpu/common/c_x.sv"
SHX="$(tree_checksum "$WSS/src/hdl/ai/v_src/cpu/common")"

for k in private ai import; do
    S0="$(file_list "$WSS/src")"
    if [[ "$k" == private ]]; then
        expect_ok "shared project: make ip NAME=common CATEGORY=peripheral (KIND default private) (C3, I7)" \
            mk_in "$WSS" ip NAME=common CATEGORY=peripheral
    else
        expect_ok "shared project: make ip NAME=common CATEGORY=peripheral KIND=$k (C3, I7)" \
            mk_in "$WSS" ip NAME=common CATEGORY=peripheral KIND="$k"
    fi
    cp "$OUT" "$TMP/sh_out_$k.txt"
    D="$SHP/$k/peripheral/common"
    expect_file "  KIND=$k: ip_projects/$k/peripheral/common/Makefile (C1, C3, I7)" "$D/Makefile"
    expect_eq "  KIND=$k: exactly src/hdl/$k/v_src/peripheral/common/include/ and src/hdl/$k/vhd_src/peripheral/common/ created, nothing below src/fw/ (C1, C3, I7)" \
        "$(lines "./hdl/$k/v_src/peripheral/common/include/.gitkeep" "./hdl/$k/vhd_src/peripheral/common/.gitkeep")" \
        "$(sh_src_added "$S0")"
    expect_eq "  KIND=$k: no src/fw/$k/peripheral/common/ (C3, I7)" "" \
        "$(ls -d "$WSS/src/fw/$k/peripheral/common" 2>/dev/null)"
    expect_eq "  KIND=$k: the output names the shared project of peripheral and $k (I7)" yes \
        "$([[ -n "$(sh_line "$TMP/sh_out_$k.txt" "$k" peripheral)" ]] && echo yes || echo no)"
    expect_eq "  KIND=$k: no source directory reported for src/fw/ (I7)" "" \
        "$(grep -E 'src/fw/' "$TMP/sh_out_$k.txt" | grep -E '^\[INFO\] Source directory')"
    # I1: the Makefile of the shared project.
    expect_grep "  KIND=$k: Makefile PROJECT_NAME := common (I1)" '^PROJECT_NAME[[:space:]]*:=[[:space:]]*common[[:space:]]*$' \
        "$D/Makefile"
    expect_eq "  KIND=$k: Makefile defines HDL_KIND := $k once (I1)" "HDL_KIND := $k" \
        "$(grep -E '^[[:space:]]*(export[[:space:]]+|override[[:space:]]+)?HDL_KIND[[:space:]]*([:?+!]|::)?=' "$D/Makefile" |
            sed -E 's/[[:space:]]*:=[[:space:]]*/ := /; s/[[:space:]]+$//')"
    expect_eq "  KIND=$k: Makefile defines HDL_CATEGORY := peripheral once (I1)" "HDL_CATEGORY := peripheral" \
        "$(grep -E '^[[:space:]]*(export[[:space:]]+|override[[:space:]]+)?HDL_CATEGORY[[:space:]]*([:?+!]|::)?=' "$D/Makefile" |
            sed -E 's/[[:space:]]*:=[[:space:]]*/ := /; s/[[:space:]]+$//')"
    for v in HDL_FILES SIM_TOP SIM_FILES SIM_CPP_FILES; do
        expect_grep "  KIND=$k: Makefile explains ${v}_<module> in a comment (I1)" "^#.*${v}_" "$D/Makefile"
    done
    expect_eq "  KIND=$k: Makefile sets no HDL_TOP (selected on the command line, I2)" "" \
        "$(grep -E '^[[:space:]]*(export[[:space:]]+|override[[:space:]]+)?HDL_TOP[[:space:]]*([:?+!]|::)?=' "$D/Makefile")"
    expect_grep "  KIND=$k: Makefile includes ip.mk four levels up" \
        '^include \$\(dir \$\(abspath \$\(lastword \$\(MAKEFILE_LIST\)\)\)\)\.\./\.\./\.\./\.\./common/make/ip\.mk$' \
        "$D/Makefile"
    expect_eq "  KIND=$k: no unresolved placeholders" "" "$(grep -rlE '@[A-Z][A-Z_]*@' "$D")"
    expect_eq "  KIND=$k: src/hdl of the project holds only .gitkeep files" "" \
        "$(cd "$D/src/hdl" 2>/dev/null && find . -type f ! -name .gitkeep)"
    # D-1, D-2 (decisions accepted by the Lead; I6: never packaged or
    # released): no package/, a README.md, no release-list warning.
    expect_eq "  KIND=$k: no package/ in the shared project (D-1, I6)" "" "$(ls -d "$D/package" 2>/dev/null)"
    expect_file "  KIND=$k: README.md of the shared project (D-1)" "$D/README.md"
    expect_eq "  KIND=$k: no release-list warning (D-2, I6)" "" \
        "$(grep -F 'release list' "$TMP/sh_out_$k.txt")"
done
expect_ok "fixture: the ordinary IP t_sh has package/ (D-1 baseline)" test -d "$SHP/ai/peripheral/t_sh/package"
# I13 (review CR-2001 c): the Makefile of an ai IP names rst_sync.sv (a
# file of src/hdl/private/) only with the words "kinds private and
# import only", and no active line of it names src/hdl/private/.
TSH_MK="$SHP/ai/peripheral/t_sh/Makefile"
expect_eq "ai IP Makefile: rst_sync.sv only with 'kinds private and import only' (I13)" yes \
    "$(if ! grep -q 'rst_sync' "$TSH_MK" ||
        sed -n 's/^#[[:space:]]*//p' "$TSH_MK" | tr '\n' ' ' | grep -qF 'kinds private and import only'; then
        echo yes; else echo no; fi)"
expect_eq "ai IP Makefile: no active line names src/hdl/private/ (I13)" "" \
    "$(grep -v '^[[:space:]]*#' "$TSH_MK" | grep -F 'hdl/private/')"
expect_eq "shared project: the per-kind notice once for private and ai (upload rules I5)" "1 1" \
    "$(grep -c '^\[INFO\] KIND=private: ' "$TMP/sh_out_private.txt") $(grep -c '^\[INFO\] KIND=ai: ' "$TMP/sh_out_ai.txt")"
# I7, C2: for KIND=import the existing lines on the import list apply;
# the lists cannot hold the name common.
expect_eq "shared project KIND=import: the import list cannot hold 'common' (I7, C2)" 1 \
    "$(grep -cxF -- "$(imp_cannot_line peripheral common "$UPL_RSN_RES")" "$TMP/sh_out_import.txt")"
expect_eq "shared project KIND=import: no 'is in the import list' line (C2)" "" \
    "$(grep -F "'common' is in the import list" "$TMP/sh_out_import.txt")"
expect_eq "shared project: the ordinary IP t_sh of ai/peripheral untouched (I7)" yes \
    "$([[ -f "$SHP/ai/peripheral/t_sh/Makefile" ]] && echo yes || echo no)"

# One per kind and category: a second run is refused, nothing changes.
SHB="$(sh_state)"
for k in private ai import; do
    expect_fail "shared project: second make ip NAME=common CATEGORY=peripheral KIND=$k refused (C3, I7)" \
        "already exists" mk_in "$WSS" ip NAME=common CATEGORY=peripheral KIND="$k"
done
expect_eq "shared project: refused second runs change nothing (C3, I7)" "$SHB" "$(sh_state)"
# Another category of the same kind works again; existing HDL below
# its common/ is left untouched (A2).
S0="$(file_list "$WSS/src")"
expect_ok "shared project: make ip NAME=common CATEGORY=cpu KIND=ai, another category (C3, I7)" \
    mk_in "$WSS" ip NAME=common CATEGORY=cpu KIND=ai
cp "$OUT" "$TMP/sh_out_cpu.txt"
expect_file "  ip_projects/ai/cpu/common/Makefile (C3, I7)" "$SHP/ai/cpu/common/Makefile"
expect_eq "  existing src/hdl/ai/v_src/cpu/common/ untouched (A2, C3)" "$SHX" \
    "$(tree_checksum "$WSS/src/hdl/ai/v_src/cpu/common")"
expect_eq "  only src/hdl/ai/vhd_src/cpu/common/ added (A2, C3, I7)" "./hdl/ai/vhd_src/cpu/common/.gitkeep" \
    "$(sh_src_added "$S0")"
expect_eq "  the output names the shared project of cpu and ai (I7)" yes \
    "$([[ -n "$(sh_line "$TMP/sh_out_cpu.txt" ai cpu)" ]] && echo yes || echo no)"
# A directory of that name without a Makefile stops make ip, as for
# every project.
mkdir -p "$SHP/private/mem/common/docs"
echo "keep" > "$SHP/private/mem/common/docs/note.md"
SHB="$(sh_state)"
expect_fail "shared project: an existing directory ip_projects/private/mem/common/ stops make ip (C3)" \
    "already exists" mk_in "$WSS" ip NAME=common CATEGORY=mem
expect_eq "  nothing changed (C3)" "$SHB" "$(sh_state)"
rm -rf "$SHP/private/mem"
# CATEGORY stays required and checked; KIND is checked; rtl_common
# stays reserved; the letter-case variants of common stay refused.
SHB="$(sh_state)"
expect_cat_refused "shared project: CATEGORY missing (I7)" mk_in "$WSS" ip NAME=common
expect_cat_refused "shared project: CATEGORY missing with KIND=ai (I7)" mk_in "$WSS" ip NAME=common KIND=ai
expect_cat_refused "shared project: CATEGORY empty (I7)" mk_in "$WSS" ip NAME=common CATEGORY=
expect_cat_refused "shared project: CATEGORY=dsp not in the list (I7)" mk_in "$WSS" ip NAME=common CATEGORY=dsp
expect_cat_refused "shared project: CATEGORY=common refused (I7)" mk_in "$WSS" ip NAME=common CATEGORY=common
expect_kind_refused "shared project: KIND=enc refused (I7)" mk_in "$WSS" ip NAME=common CATEGORY=bus KIND=enc
expect_fail "shared project workspace: rtl_common still reserved (I7)" "Reserved IP name: 'rtl_common'" \
    mk_in "$WSS" ip NAME=rtl_common CATEGORY=bus KIND=ai
expect_fail "shared project workspace: Common still refused (A7)" "[Rr]eserved" \
    mk_in "$WSS" ip NAME=Common CATEGORY=bus KIND=ai
expect_eq "shared project: refusals change nothing (I7)" "$SHB" "$(sh_state)"
expect_eq "shared project: no project directory of the refused runs" "" \
    "$(ls -d "$SHP"/*/bus/common "$SHP"/*/dsp "$SHP"/*/common "$SHP"/*/bus/rtl_common "$SHP"/*/bus/Common 2>/dev/null)"
# Uniqueness of the other names (I7): a shared project does not block
# another IP of its kind and category; an ordinary name stays unique.
expect_ok "shared project: another IP t_sh2 in ai/peripheral next to the shared project (I7)" \
    mk_in "$WSS" ip NAME=t_sh2 CATEGORY=peripheral KIND=ai
SHB="$(sh_state)"
expect_fail "shared project workspace: t_sh is still unique (another kind and category) (I7)" \
    "Project already exists: (.*/)?ip_projects/ai/peripheral/t_sh/?\$" mk_in "$WSS" ip NAME=t_sh CATEGORY=bus
# W3 (S-3) changed this row (it expected "already exists"): the project
# of the same kind and category is continued; with no sources it
# changes nothing (next row).
expect_ok "shared project workspace: t_sh2 of the same kind and category is continued next to the shared project (I7, W3)" \
    mk_in "$WSS" ip NAME=t_sh2 CATEGORY=peripheral KIND=ai
expect_eq "  nothing changed (I7)" "$SHB" "$(sh_state)"
expect_eq "shared project: the directories of ip_projects/ (C1, C3)" \
    "$(lines ./ai ./ai/cpu ./ai/cpu/common ./ai/peripheral ./ai/peripheral/common ./ai/peripheral/t_sh \
        ./ai/peripheral/t_sh2 ./import ./import/peripheral ./import/peripheral/common ./private \
        ./private/peripheral ./private/peripheral/common)" \
    "$(cd "$SHP" && find . -mindepth 1 -maxdepth 3 -type d | LC_ALL=C sort)"
expect_eq "shared project: no src/fw/<kind>/<category>/common/ anywhere (C1, C3)" "" \
    "$(ls -d "$WSS"/src/fw/*/*/common 2>/dev/null)"

# Review SR-2004: a symbolic link in the overlay of the shared project
# (common/templates/ip_project_common/, here the copy of the temporary
# workspace) never brings its target into the new project, whether
# make ip refuses or skips it: no file of the project holds the
# target's text and the project holds no link.
OVL="$WSS/common/templates/ip_project_common"
echo "SR2004_LINK_TARGET_TEXT" > "$TMP/sr2004_target.txt"
cp "$OVL/Makefile" "$TMP/sr2004_ovl_makefile"
sr2004_check() {
    local d="$SHP/ai/mem/common"
    expect_eq "  the link target is in no file of the project (SR-2004)" "" \
        "$(grep -rlF SR2004_LINK_TARGET_TEXT "$d" 2>/dev/null)"
    expect_eq "  the project holds no symbolic link (SR-2004)" "" "$(find "$d" -type l 2>/dev/null)"
    rm -rf "$d" "$WSS/src/hdl/ai/v_src/mem/common" "$WSS/src/hdl/ai/vhd_src/mem/common"
}
# sr2004_run <name>: make ip NAME=common CATEGORY=mem KIND=ai. Either
# outcome is allowed, but not a failure for another reason: created
# (the project Makefile exists), or refused with a message on the
# symbolic link and nothing changed.
sr2004_run() {
    local name="$1" rc=0 before
    before="$(sh_state)"
    mk_in "$WSS" ip NAME=common CATEGORY=mem KIND=ai >"$TMP/sr2004_out.txt" 2>&1 || rc=$?
    if [[ $rc -eq 0 ]]; then
        expect_file "$name: created, with its Makefile (SR-2004)" "$SHP/ai/mem/common/Makefile"
    else
        expect_grep "$name: refused, the message names the symbolic link (SR-2004)" '[Ss]ymbolic link' \
            "$TMP/sr2004_out.txt"
        expect_eq "  nothing changed (SR-2004)" "$before" "$(sh_state)"
    fi
}
ln -s "$TMP/sr2004_target.txt" "$OVL/NOTES.md"
sr2004_run "shared project: make ip NAME=common with a link of a new name in the overlay"
sr2004_check
rm -f "$OVL/NOTES.md"
rm -f "$OVL/Makefile"
ln -s "$TMP/sr2004_target.txt" "$OVL/Makefile"
sr2004_run "shared project: make ip NAME=common with the overlay Makefile as a link"
sr2004_check
rm -f "$OVL/Makefile"
cp "$TMP/sr2004_ovl_makefile" "$OVL/Makefile"
expect_eq "fixture: the overlay is restored (SR-2004)" "" "$(find "$OVL" -type l)"

# Review CR-2104: the overlay check fails closed. An overlay that cannot
# be read, or whose Makefile or README.md is missing, unreadable or not
# a regular file, stops make ip NAME=common before anything is created.
# cr2104_refused <name> <pattern>: make ip NAME=common CATEGORY=mem
# KIND=ai is refused with that message and nothing changes.
cr2104_refused() {
    local before
    before="$(sh_state)"
    expect_fail "$1" "$2" mk_in "$WSS" ip NAME=common CATEGORY=mem KIND=ai
    expect_eq "  nothing changed (CR-2104)" "$before" "$(sh_state)"
    # Only after a failure above does the project exist: removed so
    # that the failure is reported once, not again by the next rows.
    rm -rf "$SHP/ai/mem/common" "$WSS/src/hdl/ai/v_src/mem/common" "$WSS/src/hdl/ai/vhd_src/mem/common"
}
# cr2104_file_pat <file>: the refusal for that overlay file.
cr2104_file_pat() { echo "Template file is not a readable regular file: .*ip_project_common/$1\$"; }
# mode_of <path>: its permission bits (GNU or BSD stat).
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
if [[ "$(id -u)" -eq 0 ]]; then
    echo "[NOT TESTED] shared project: unreadable overlay and unreadable overlay Makefile (CR-2104): running as root, mode 000 does not stop reading"
else
    m="$(mode_of "$OVL")"
    chmod 000 "$OVL"
    cr2104_refused "shared project: overlay directory unreadable (mode 000), make ip NAME=common refused (CR-2104)" \
        'Template cannot be read: .*ip_project_common$'
    chmod "$m" "$OVL"
    m="$(mode_of "$OVL/Makefile")"
    chmod 000 "$OVL/Makefile"
    cr2104_refused "shared project: overlay Makefile unreadable (mode 000), make ip NAME=common refused (CR-2104)" \
        "$(cr2104_file_pat Makefile)"
    chmod "$m" "$OVL/Makefile"
fi
for f in Makefile README.md; do
    mv "$OVL/$f" "$TMP/cr2104_$f.off"
    cr2104_refused "shared project: overlay $f missing, make ip NAME=common refused (D-1, CR-2104)" "$(cr2104_file_pat "$f")"
    mkdir "$OVL/$f"
    cr2104_refused "shared project: overlay $f is a directory, make ip NAME=common refused (D-1, CR-2104)" \
        "$(cr2104_file_pat "$f")"
    rmdir "$OVL/$f"
    mv "$TMP/cr2104_$f.off" "$OVL/$f"
done
expect_eq "fixture: the overlay is restored (CR-2104)" "$(cksum < "$TMP/sr2004_ovl_makefile")" \
    "$(cksum < "$OVL/Makefile")"
# Control: with the restored overlay the same run creates the project.
expect_ok "fixture: make ip NAME=common CATEGORY=mem KIND=ai with the restored overlay (SR-2004, CR-2104)" \
    mk_in "$WSS" ip NAME=common CATEGORY=mem KIND=ai
expect_eq "  no file of the project holds the link target (SR-2004)" "" \
    "$(grep -rlF SR2004_LINK_TARGET_TEXT "$SHP/ai/mem/common" 2>/dev/null)"
expect_grep "  the overlay Makefile is used: it explains HDL_FILES_<module> (D-1, CR-2104)" '^#.*HDL_FILES_' \
    "$SHP/ai/mem/common/Makefile"
expect_eq "  no package/ (D-1, CR-2104)" "" "$(ls -d "$SHP/ai/mem/common/package" 2>/dev/null)"
rm -rf "$SHP/ai/mem" "$WSS/src/hdl/ai/v_src/mem/common" "$WSS/src/hdl/ai/vhd_src/mem/common"

# ============================================================
# Top Wrapper, Re-run, ENC and STEP (part S-3: W2 to W6)
# ============================================================
# make ip continues the existing project of an IP of the same kind and
# category (W3): it creates the missing source directories, changes no
# existing file except the generated wrapper, and refuses a PART or an
# ENC that differs from the project before any change. The project
# Makefile of a private IP names its encrypted results in ENC_IPS (W2:
# ENC from the command line, default <category>/<name>). The wrapper
# <name>_wrapper.v (make_wrapper.sh) comes from u_<name>_top.conf of
# the first ENC_IPS entry below src/hdl/enc/ (private) or from the
# sources with Vivado (ai, import) (W4, W5); STEP=wrapper ends there,
# STEP=build is refused (W6). Every encrypted file and top information
# file here is a fake fixture.

WR="$TMP/ws_wrap"
m5_ws "$WR" yes
WRP="$WR/ip_projects/private/peripheral"
MW="$WR/common/scripts/make_wrapper.sh"
WMARK='// Generated by make ip (common/scripts/make_wrapper.sh): do not edit, a hand edit is lost at the next make ip.'
NOT_IMPL='[INFO] The build step of make ip (packaging and release) is NOT IMPLEMENTED: make ip ends after the wrapper, as with STEP=wrapper.'
# wr_paths: every path of the workspace except local/; wr_all: the
# same and the checksum of every file.
wr_paths() { (cd "$WR" && find . -path ./local -prune -o -print | LC_ALL=C sort); }
wr_all() { wr_paths; (cd "$WR" && find . -path ./local -prune -o -type f -exec cksum {} + | LC_ALL=C sort); }
# wr_added <earlier wr_paths>: paths added since.
wr_added() {
    printf '%s\n' "$1" > "$TMP/wr_before.txt"
    wr_paths > "$TMP/wr_now.txt"
    LC_ALL=C comm -13 "$TMP/wr_before.txt" "$TMP/wr_now.txt"
}
# enc_results <lang> <category>/<name> <file name>...: fake encrypted
# results below the workspace src/hdl/enc/.
enc_results() {
    local lang="$1" entry="$2" f
    shift 2
    mkdir -p "$WR/src/hdl/enc/$lang/$entry"
    for f in "$@"; do
        echo "fake fixture text" > "$WR/src/hdl/enc/$lang/$entry/$f"
    done
}
# enc_line <Makefile>: the lines that define ENC_IPS.
enc_line() {
    grep -E '^[[:space:]]*(export[[:space:]]+|override[[:space:]]+)?ENC_IPS[[:space:]]*([:?+!]|::)?=' "$1"
}
# count_line <file> <line>: how often the exact line is in the file.
count_line() { grep -cxF -- "$2" "$1"; }
# wr_last <output file>: its last line that make itself did not print.
wr_last() { grep -v -E '^make(\[[0-9]+\])?: ' "$1" | tail -n 1; }
# The last line of a run whose wrapper step failed on what is there.
wr_fail_line() {
    printf '[ERROR] The project was %s, but its wrapper step failed (see the [ERROR] line above); remove the cause, then run %s.' "$1" "$2"
}

# Top information fixtures (the grammar of enc_top.sh).
CONF_FULL="$TMP/wr_full.conf"
lines '# fake fixture' 'top dev_core' \
    "param DW vector 32'd16 fixed" "param EN vector 1'd1 open" "param ID_CODE vector 8'd165 open" \
    'param MODE string "fast" open' "param N vector 32'd4 fixed" 'param T_HOLD real 2.5 open' \
    'param CNT integer -3 open' "param SV vector 8'sh7f open" \
    'port output arr_o 15 0 4' 'port output asc_o 7 0' 'port output busy_o - -' 'port input clk - -' \
    'port output cube_o 3 0 2x3' 'port input d_i (CNT+10) 0' 'port inout io_b 3 0' \
    'port inout pad_b (CNT+4) 0 2' 'port input rstn - -' > "$CONF_FULL"

# W2: ENC_IPS in the project Makefile of a private IP: the default
# <category>/<name>, or the entries of ENC (one space between them); no
# ENC_IPS line for ai and import, whose wrapper comes from the sources.
expect_ok "wrapper: make ip NAME=t_wa CATEGORY=peripheral (W2)" mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
cp "$OUT" "$TMP/wr_wa.txt"
expect_eq "  ENC_IPS := peripheral/t_wa, one line (W2 default)" "ENC_IPS := peripheral/t_wa" \
    "$(enc_line "$WRP/t_wa/Makefile")"
expect_eq "  no unresolved placeholder (W2)" "" "$(grep -rlE '@[A-Z][A-Z_]*@' "$WRP/t_wa")"
expect_eq "  project file list matches the template (W2)" "$(expected_list ip_project "$WR")" \
    "$(file_list "$WRP/t_wa")"
expect_ok "wrapper: make ip NAME=t_wb with ENC of two entries and extra blanks (W2)" \
    mk_in "$WR" ip NAME=t_wb CATEGORY=peripheral "ENC=  bus/t_wb_core"$'\t'" peripheral/t_wb_regs  "
cp "$OUT" "$TMP/wr_wb.txt"
expect_eq "  ENC_IPS holds the entries, one space between them (W2)" \
    "ENC_IPS := bus/t_wb_core peripheral/t_wb_regs" "$(enc_line "$WRP/t_wb/Makefile")"
for k in ai import; do
    expect_ok "wrapper: make ip NAME=t_w${k}0 KIND=$k (W2)" mk_in "$WR" ip NAME="t_w${k}0" CATEGORY=peripheral KIND="$k"
    cp "$OUT" "$TMP/wr_${k}0.txt"
    expect_eq "  KIND=$k: the Makefile names no ENC_IPS (W2)" "" \
        "$(grep -n 'ENC_IPS' "$WR/ip_projects/$k/peripheral/t_w${k}0/Makefile")"
    expect_eq "  KIND=$k: no unresolved placeholder (W2)" "" \
        "$(grep -rlE '@[A-Z][A-Z_]*@' "$WR/ip_projects/$k/peripheral/t_w${k}0")"
done
expect_ok "wrapper: make ip NAME=common CATEGORY=mem (shared project) (W3)" mk_in "$WR" ip NAME=common CATEGORY=mem
cp "$OUT" "$TMP/wr_common.txt"
expect_eq "  shared project: no ENC_IPS, no wrapper line, no build-step line (W2, W6)" "" \
    "$(grep -n 'ENC_IPS' "$WR/ip_projects/private/mem/common/Makefile"; grep -iE 'wrapper|build step' "$TMP/wr_common.txt")"

# W2, W6: refusals before any change.
WRS="$(wr_all)"
# enc_refused <label> <pattern> <ENC value>
enc_refused() {
    expect_fail "wrapper: ENC=\"$3\" refused: $1 (W2)" "$2" mk_in "$WR" ip NAME=t_wx CATEGORY=bus "ENC=$3"
}
enc_refused "not <category>/<name>" "^\[ERROR\] ENC: 't_x' is not <category>/<name>; nothing was changed\.\$" "t_x"
enc_refused "two slashes" "ENC: 'bus/t_x/y' is not <category>/<name>" "bus/t_x/y"
enc_refused "no category" "ENC: '/t_x' is not <category>/<name>" "/t_x"
enc_refused "no name" "ENC: 'bus/' is not <category>/<name>" "bus/"
enc_refused "a category not in the list" "ENC: unknown category 'dsp' in 'dsp/t_x'" "dsp/t_x"
enc_refused "a category in another letter case" "ENC: unknown category 'Bus' in 'Bus/t_x'" "Bus/t_x"
enc_refused "a name with a leading digit" "ENC: 'bus/1x': 1x is not a name that make encryption takes" "bus/1x"
enc_refused "the reserved name common" "ENC: 'bus/common': common is not a name that make encryption takes" "bus/common"
enc_refused "a reserved name in another letter case" "ENC: 'bus/Enc': Enc is not a name that make encryption takes" "bus/Enc"
enc_refused "an entry twice, letter case ignored" "ENC names 'bus/T_X' twice" "bus/t_x bus/T_X"
enc_refused "a character outside the set" "ENC holds a character other than A-Z a-z 0-9 _ / and blanks" "bus/t-x"
enc_refused "a pattern character" "ENC holds a character other than" "bus/*"
expect_listed_refusal "wrapper: an unknown category in ENC lists the categories (W2)" "ENC cpu bus peripheral mem" \
    mk_in "$WR" ip NAME=t_wx CATEGORY=bus ENC=dsp/t_x
for k in ai import; do
    expect_fail "wrapper: ENC with KIND=$k refused (W2)" "ENC applies to KIND=private only" \
        mk_in "$WR" ip NAME=t_wx CATEGORY=bus KIND="$k" ENC=bus/t_x
done
expect_fail "wrapper: ENC with NAME=common refused (W2)" "ENC and STEP apply to an IP, not to the shared project" \
    mk_in "$WR" ip NAME=common CATEGORY=bus ENC=bus/t_x
expect_fail "wrapper: STEP=wrapper with NAME=common refused (W6)" "ENC and STEP apply to an IP, not to the shared project" \
    mk_in "$WR" ip NAME=common CATEGORY=bus STEP=wrapper
expect_fail "wrapper: ENC from the environment refused (W2)" \
    "ENC comes from the environment: make ip takes ENC from its command line only" \
    env ENC=bus/t_x make -C "$WR" --no-print-directory ip NAME=t_wx CATEGORY=bus
expect_fail "wrapper: STEP from the environment refused (W6)" \
    "STEP comes from the environment: make ip takes STEP from its command line only" \
    env STEP=wrapper make -C "$WR" --no-print-directory ip NAME=t_wx CATEGORY=bus
expect_fail "wrapper: STEP=build refused (W6)" \
    '^\[ERROR\] STEP=build: the build step of make ip \(packaging and release\) is NOT IMPLEMENTED; nothing was changed\.$' \
    mk_in "$WR" ip NAME=t_wx CATEGORY=bus STEP=build
expect_fail "wrapper: STEP=build on an existing project refused (W6)" "STEP=build: the build step of make ip" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral STEP=build
expect_fail "wrapper: STEP=Wrapper refused (W6)" "Unknown STEP: 'Wrapper'" \
    mk_in "$WR" ip NAME=t_wx CATEGORY=bus STEP=Wrapper
expect_fail "wrapper: STEP=all refused (W6)" "Unknown STEP: 'all'" mk_in "$WR" ip NAME=t_wx CATEGORY=bus STEP=all
expect_eq "wrapper: the refusals change nothing (W2, W6)" "$WRS" "$(wr_all)"

# W6: STEP=wrapper prints no build-step line; without STEP one line.
expect_ok "wrapper: make ip NAME=t_wc STEP=wrapper (W6)" mk_in "$WR" ip NAME=t_wc CATEGORY=peripheral STEP=wrapper
cp "$OUT" "$TMP/wr_wc.txt"
expect_eq "  STEP=wrapper: no build-step line (W6)" "" "$(grep -F 'build step' "$TMP/wr_wc.txt")"
expect_eq "  without STEP: the build step NOT IMPLEMENTED, once (W6)" 1 "$(count_line "$TMP/wr_wa.txt" "$NOT_IMPL")"

# W4: nothing there yet: the run says where the sources go and what
# comes next, and ends with exit 0 (the rows above).
expect_eq "  t_wa: no encrypted files yet, said once (W4)" 1 \
    "$(count_line "$TMP/wr_wa.txt" '[INFO] No encrypted files of this IP yet (ENC_IPS: peripheral/t_wa): no wrapper was made.')"
expect_grep "  t_wa: where the sources go (W4)" \
    '^\[INFO\] Put the sources into src/hdl/private/v_src/peripheral/t_wa/ \(VHDL: src/hdl/private/vhd_src/peripheral/t_wa/\) of the main checkout, encrypt there each directory of ENC_IPS' \
    "$TMP/wr_wa.txt"
expect_eq "  t_wa: the next commands, make encryption then make ip (W4, review CR-22005)" \
    "$(lines '[INFO]   make encryption FILE=src/hdl/private/<v_src|vhd_src>/peripheral/<source directory> [NAME=t_wa]' \
        '[INFO]   make ip NAME=t_wa CATEGORY=peripheral STEP=wrapper')" \
    "$(grep -E '^\[INFO\]   make ' "$TMP/wr_wa.txt")"
expect_eq "  t_wb: one make encryption per ENC_IPS entry, with the name of its results (W4, review CR-22005)" \
    "$(lines '[INFO]   make encryption FILE=src/hdl/private/<v_src|vhd_src>/bus/<source directory> [NAME=t_wb_core]' \
        '[INFO]   make encryption FILE=src/hdl/private/<v_src|vhd_src>/peripheral/<source directory> [NAME=t_wb_regs]' \
        '[INFO]   make ip NAME=t_wb CATEGORY=peripheral STEP=wrapper')" \
    "$(grep -E '^\[INFO\]   make ' "$TMP/wr_wb.txt")"
expect_grep "  t_wa: NAME= when the source directory has another name (review CR-22005)" \
    'the first one with the top; NAME= when the source directory has another name than the entry\), then run make ip again:$' \
    "$TMP/wr_wa.txt"
expect_eq "  private: no wrapper, no src/hdl/enc/ in the project or the workspace (W4, W5)" "" \
    "$(ls -d "$WRP/t_wa/src/hdl/enc" "$WRP/t_wb/src/hdl/enc" "$WR/src/hdl/enc" 2>/dev/null)"
for k in ai import; do
    expect_eq "  KIND=$k: no design file yet, said once (W4)" 1 \
        "$(count_line "$TMP/wr_${k}0.txt" "[INFO] No design file in src/hdl/$k/v_src/peripheral/t_w${k}0/ or src/hdl/$k/vhd_src/peripheral/t_w${k}0/ yet: no wrapper was made.")"
    expect_eq "  KIND=$k: the next command (W4)" "[INFO]   make ip NAME=t_w${k}0 CATEGORY=peripheral KIND=$k STEP=wrapper" \
        "$(grep -E '^\[INFO\]   make ' "$TMP/wr_${k}0.txt")"
    expect_eq "  KIND=$k: no wrapper (W4)" "" \
        "$(ls "$WR/src/hdl/$k/v_src/peripheral/t_w${k}0/t_w${k}0_wrapper.v" 2>/dev/null)"
done

# W3: a re-run changes no existing file: the user's changes of the
# project stay, a removed template file is not brought back, and only
# the missing source directory is created.
echo "# a line of the user" >> "$WRP/t_wa/Makefile"
echo "user text" > "$WRP/t_wa/docs/NOTES.md"
rm -f "$WRP/t_wa/docs/SPEC.md"
rm -rf "$WR/src/hdl/private/vhd_src/peripheral/t_wa"
WRB="$(wr_all)"
WRF="$(wr_paths)"
expect_ok "wrapper: re-run of t_wa (W3)" mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
cp "$OUT" "$TMP/wr_rerun.txt"
expect_eq "  only the missing src/hdl/private/vhd_src/peripheral/t_wa/ is created (W3)" \
    "$(lines ./src/hdl/private/vhd_src/peripheral/t_wa ./src/hdl/private/vhd_src/peripheral/t_wa/.gitkeep)" \
    "$(wr_added "$WRF")"
expect_eq "  every other path and file is unchanged, the user's changes kept (W3)" "$WRB" \
    "$(wr_all | grep -vF './src/hdl/private/vhd_src/peripheral/t_wa')"
expect_eq "  the removed docs/SPEC.md is not brought back (W3)" no \
    "$([[ -e "$WRP/t_wa/docs/SPEC.md" ]] && echo yes || echo no)"
expect_eq "  the output: continued, the directories reported (W3)" "1 1 1 1" \
    "$(count_line "$TMP/wr_rerun.txt" '[INFO] Continuing ip: t_wa (the project exists: make ip creates what is missing and generates the wrapper; it changes no other existing file)') $(count_line "$TMP/wr_rerun.txt" '[INFO] Source directory created: src/hdl/private/vhd_src/peripheral/t_wa/') $(count_line "$TMP/wr_rerun.txt" '[INFO] Source directory exists, left untouched: src/hdl/private/v_src/peripheral/t_wa/') $(count_line "$TMP/wr_rerun.txt" 'Project continued successfully.')"
WRB="$(wr_all)"
expect_ok "wrapper: re-run of t_wa with its own PART (W3)" mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral PART=xc7z020clg484-1
expect_ok "wrapper: re-run of t_wa with its own ENC (W3)" mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral ENC=peripheral/t_wa
expect_ok "wrapper: re-run of t_wb with its own ENC in other blanks (W3)" \
    mk_in "$WR" ip NAME=t_wb CATEGORY=peripheral "ENC=bus/t_wb_core   peripheral/t_wb_regs"
expect_fail "wrapper: re-run of t_wa with another PART refused (W3)" \
    'PART=xc7a35tcpg236-1 differs from the FPGA part of the project \(xc7z020clg484-1\): make ip changes no setting of an existing project; nothing was changed\.' \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral PART=xc7a35tcpg236-1
expect_fail "wrapper: re-run of t_wa with another ENC refused (W3)" \
    'ENC="bus/t_wa" differs from ENC_IPS of the project \(peripheral/t_wa\)' \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral ENC=bus/t_wa
expect_fail "wrapper: re-run of t_wb with its entries in another order refused (W3)" "differs from ENC_IPS of the project" \
    mk_in "$WR" ip NAME=t_wb CATEGORY=peripheral "ENC=peripheral/t_wb_regs bus/t_wb_core"
expect_fail "wrapper: re-run of t_wa with another KIND refused, the project named (W3)" \
    "Project already exists: (.*/)?ip_projects/private/peripheral/t_wa/?\$" mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral KIND=ai
cp "$OUT" "$TMP/wr_kind.txt"
expect_eq "  the refusal says which kind and category continue the project (W3)" 1 \
    "$(count_line "$TMP/wr_kind.txt" '[INFO] make ip continues an existing IP project only with its own kind and category: KIND=private CATEGORY=peripheral.')"
expect_fail "wrapper: re-run of t_wa with another CATEGORY refused (W3)" \
    "Project already exists: (.*/)?ip_projects/private/peripheral/t_wa/?\$" mk_in "$WR" ip NAME=t_wa CATEGORY=bus
expect_fail "wrapper: the shared project is not continued (W3)" "Project already exists: (.*/)?ip_projects/private/mem/common/?\$" \
    mk_in "$WR" ip NAME=common CATEGORY=mem
expect_eq "wrapper: these re-runs change nothing (W3)" "$WRB" "$(wr_all)"

# W2, W3: ENC_IPS of an existing project as its Makefile holds it.
cp "$WRP/t_wa/Makefile" "$TMP/wr_mk_keep"
sed 's|^ENC_IPS := .*|ENC_IPS := peripheral/t_wa $(EXTRA)|' "$TMP/wr_mk_keep" > "$WRP/t_wa/Makefile"
expect_fail "wrapper: ENC_IPS that is not plain refuses the re-run (W3)" \
    "ENC_IPS of ip_projects/private/peripheral/t_wa/Makefile is not one plain line 'ENC_IPS := <category>/<name> \.\.\.'; nothing was changed\." \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
{ cat "$TMP/wr_mk_keep"; echo 'ENC_IPS += bus/t_wx'; } > "$WRP/t_wa/Makefile"
expect_fail "wrapper: ENC_IPS defined twice refuses the re-run (W3)" "is not one plain line" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
sed 's|^ENC_IPS := .*|ENC_IPS := dsp/t_wa|' "$TMP/wr_mk_keep" > "$WRP/t_wa/Makefile"
expect_fail "wrapper: ENC_IPS with a category not in the list refuses the re-run (W2, W3)" \
    "ENC_IPS of ip_projects/private/peripheral/t_wa/Makefile: unknown category 'dsp'" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
grep -v '^ENC_IPS' "$TMP/wr_mk_keep" > "$WRP/t_wa/Makefile"
WRB2="$(wr_all)"
expect_ok "wrapper: a project Makefile without ENC_IPS (an earlier make ip) is continued (W3)" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
cp "$OUT" "$TMP/wr_noenc.txt"
expect_eq "  the default entry is taken and said (W2)" 1 \
    "$(count_line "$TMP/wr_noenc.txt" '[INFO] The project Makefile names no ENC_IPS: the encrypted results are taken from peripheral/t_wa.')"
expect_eq "  the Makefile is not changed (W3)" "$WRB2" "$(wr_all)"
# Review CR-22009 (1): the forms of the ENC_IPS line that make ip reads
# as plain (the value is compared with ENC), and those it refuses.
# mk_enc_form <line>...: the Makefile with these lines for ENC_IPS.
mk_enc_form() { { grep -v '^ENC_IPS' "$TMP/wr_mk_keep"; lines "$@"; } > "$WRP/t_wa/Makefile"; }
mk_enc_form 'ENC_IPS := peripheral/t_wa   # the encrypted results'
expect_ok "wrapper: ENC_IPS with a comment after the value is plain (review CR-22009)" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral ENC=peripheral/t_wa
mk_enc_form 'ENC_IPS = peripheral/t_wa'
expect_ok "wrapper: ENC_IPS with = is plain (review CR-22009)" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral ENC=peripheral/t_wa
for form in 'ENC_IPS ?= peripheral/t_wa' 'export ENC_IPS := peripheral/t_wa' 'override ENC_IPS := peripheral/t_wa' \
    ' ENC_IPS := peripheral/t_wa'; do
    mk_enc_form "$form"
    expect_fail "wrapper: ENC_IPS of the form '$form' refuses the re-run (review CR-22009)" "is not one plain line" \
        mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
done
mk_enc_form 'ENC_IPS := peripheral/t_wa \' '    bus/t_wx'
expect_fail "wrapper: ENC_IPS with a continuation line refuses the re-run (review CR-22009)" "is not one plain line" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
cp "$TMP/wr_mk_keep" "$WRP/t_wa/Makefile"

# W4, W5: the private wrapper from u_<name>_top.conf of the first entry.
# make ip reads only the names of the results and the .conf file and
# writes only the wrapper, in the project's src/hdl/enc/v_src/.
enc_results v_src peripheral/t_wa u_t_wa_001.sv u_t_wa_002.v
cp "$CONF_FULL" "$WR/src/hdl/enc/v_src/peripheral/t_wa/u_t_wa_top.conf"
HDLB="$(tree_checksum "$WR/src/hdl")"
WRB="$(wr_all)"
WRF="$(wr_paths)"
WA_W="$WRP/t_wa/src/hdl/enc/v_src/t_wa_wrapper.v"
expect_ok "wrapper: t_wa with its encrypted results and u_t_wa_top.conf (W4, W5)" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral STEP=wrapper
cp "$OUT" "$TMP/wr_gen.txt"
expect_eq "  only the wrapper and its directories are added (W5)" \
    "$(lines ./ip_projects/private/peripheral/t_wa/src/hdl/enc ./ip_projects/private/peripheral/t_wa/src/hdl/enc/v_src \
        ./ip_projects/private/peripheral/t_wa/src/hdl/enc/v_src/t_wa_wrapper.v)" "$(wr_added "$WRF")"
expect_eq "  no other path or file changed (W3, W5)" "$WRB" \
    "$(wr_all | grep -vF './ip_projects/private/peripheral/t_wa/src/hdl/enc')"
expect_eq "  nothing changed below the workspace src/hdl/ (private/, enc/) (W5)" "$HDLB" "$(tree_checksum "$WR/src/hdl")"
expect_eq "  the output names the wrapper and the top (W5)" 1 \
    "$(count_line "$TMP/wr_gen.txt" '[INFO] Wrapper written: ip_projects/private/peripheral/t_wa/src/hdl/enc/v_src/t_wa_wrapper.v (top dev_core). make ip writes it new at every run: a hand edit is lost.')"
cat > "$TMP/wr_golden.v" <<'EOF'
// Generated by make ip (common/scripts/make_wrapper.sh): do not edit, a hand edit is lost at the next make ip.
//////////////////////////////////////////////////////////////////////////////
// Module       : t_wa_wrapper
// Engineer     : <engineer>
// Revision     : 1.00
// Clock/Reset  : those of dev_core
// Dependencies :
//   t_wa_wrapper
//     dev_core
//////////////////////////////////////////////////////////////////////////////
`timescale 1ns/1ps
`default_nettype none

module t_wa_wrapper #(
    parameter [0:0] EN = 1'd1,
    parameter [7:0] ID_CODE = 8'd165,
    parameter MODE = "fast",
    parameter real T_HOLD = 2.5,
    parameter integer CNT = -3,
    parameter signed [7:0] SV = 8'sh7f
) (
    output wire [15:0] arr_o_0,
    output wire [15:0] arr_o_1,
    output wire [15:0] arr_o_2,
    output wire [15:0] arr_o_3,
    output wire [7:0] asc_o,
    output wire busy_o,
    input wire clk,
    output wire [3:0] cube_o_0_0,
    output wire [3:0] cube_o_0_1,
    output wire [3:0] cube_o_0_2,
    output wire [3:0] cube_o_1_0,
    output wire [3:0] cube_o_1_1,
    output wire [3:0] cube_o_1_2,
    input wire [(CNT+10):0] d_i,
    inout wire [3:0] io_b,
    inout wire [(CNT+4):0] pad_b_0,
    inout wire [(CNT+4):0] pad_b_1,
    input wire rstn
);

    // Parameters not passed on (the top keeps its default): DW, N

    dev_core #(
        .EN(EN),
        .ID_CODE(ID_CODE),
        .MODE(MODE),
        .T_HOLD(T_HOLD),
        .CNT(CNT),
        .SV(SV)
    ) u_dev_core (
        .arr_o({arr_o_3, arr_o_2, arr_o_1, arr_o_0}),
        .asc_o(asc_o),
        .busy_o(busy_o),
        .clk(clk),
        .cube_o({cube_o_1_2, cube_o_1_1, cube_o_1_0, cube_o_0_2, cube_o_0_1, cube_o_0_0}),
        .d_i(d_i),
        .io_b(io_b),
        .pad_b({pad_b_1, pad_b_0}),
        .rstn(rstn)
    );

endmodule

`default_nettype wire
EOF
grep -v '^// Create Date  : ' "$WA_W" > "$TMP/wr_actual.v"
expect_ok "  the wrapper text, Create Date left out (W5)" diff -u "$TMP/wr_golden.v" "$TMP/wr_actual.v"
expect_eq "  one Create Date line of the form YYYY-MM-DD, the fourth of the header (W5)" "1 // Create Date  :" \
    "$(grep -cE '^// Create Date  : [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$WA_W") $(sed -n 5p "$WA_W" | cut -c1-17)"
# The same, row by row, for the parts that a wrong generator would get
# wrong first.
expect_eq "  the first line is the mark (W5)" "$WMARK" "$(sed -n 1p "$WA_W")"
expect_eq "  the Engineer field is <engineer> (W5)" 1 "$(count_line "$WA_W" '// Engineer     : <engineer>')"
expect_eq "  a fixed parameter is not passed on: DW and N are neither declared nor connected (W5)" "" \
    "$(grep -nE '(parameter .* (DW|N) =|\.(DW|N)\()' "$WA_W")"
expect_eq "  the fixed parameters named in one comment line (W5)" 1 \
    "$(count_line "$WA_W" '    // Parameters not passed on (the top keeps its default): DW, N')"
expect_eq "  element 0 is the least significant part: one dimension (W5)" 1 \
    "$(count_line "$WA_W" '        .arr_o({arr_o_3, arr_o_2, arr_o_1, arr_o_0}),')"
expect_eq "  element 0_0 is the least significant part: two dimensions (W5)" 1 \
    "$(count_line "$WA_W" '        .cube_o({cube_o_1_2, cube_o_1_1, cube_o_1_0, cube_o_0_2, cube_o_0_1, cube_o_0_0}),')"
expect_eq "  no logic: no assign, always or reg (W5)" "" "$(grep -nwE '^[[:space:]]*(assign|always|reg)' "$WA_W")"
expect_eq "  the wrapper is accepted by make check-hdl-tree (W5)" "0" \
    "$(make -C "$WR" --no-print-directory check-hdl-tree >/dev/null 2>&1; echo $?)"

# W5: generated new at every run: equal text leaves the file as it is;
# a changed top information rewrites it and keeps its Create Date; a
# hand edit is lost.
WAS="$(cksum < "$WA_W")"
expect_ok "wrapper: second run of t_wa (W5)" mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral STEP=wrapper
cp "$OUT" "$TMP/wr_same.txt"
expect_eq "  the wrapper is unchanged, and said so (W5)" "1|$WAS" \
    "$(count_line "$TMP/wr_same.txt" '[INFO] Wrapper unchanged: ip_projects/private/peripheral/t_wa/src/hdl/enc/v_src/t_wa_wrapper.v (top dev_core).')|$(cksum < "$WA_W")"
sed 's|^// Create Date  : .*|// Create Date  : 2020-01-02|' "$WA_W" > "$TMP/wr_dated.v" && cp "$TMP/wr_dated.v" "$WA_W"
sed "s|^param DW vector 32'd16 fixed|param DW vector 32'd16 open|" "$CONF_FULL" \
    > "$WR/src/hdl/enc/v_src/peripheral/t_wa/u_t_wa_top.conf"
expect_ok "wrapper: t_wa after its top information changed (W5)" mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral STEP=wrapper
cp "$OUT" "$TMP/wr_changed.txt"
expect_eq "  written again: DW is a parameter now, the Create Date kept (W5)" "1 1 1" \
    "$(grep -c 'Wrapper written: ' "$TMP/wr_changed.txt") $(count_line "$WA_W" "    parameter [31:0] DW = 32'd16,") $(count_line "$WA_W" '// Create Date  : 2020-01-02')"
echo "// hand edit" >> "$WA_W"
expect_ok "wrapper: t_wa after a hand edit of the generated wrapper (W5)" mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral STEP=wrapper
expect_eq "  the hand edit is lost (W5)" "" "$(grep -n 'hand edit' "$WA_W" | grep -v '^1:')"
cp "$CONF_FULL" "$WR/src/hdl/enc/v_src/peripheral/t_wa/u_t_wa_top.conf"
expect_ok "fixture: t_wa back to the full top information" mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral STEP=wrapper

# W5: a file of the wrapper's name that make ip did not generate is
# never replaced: the run stops before any change and names it (here a
# missing source directory proves that nothing was created).
sed '1s|.*|// written by hand|' "$WA_W" > "$TMP/wr_hand.v" && cp "$TMP/wr_hand.v" "$WA_W"
rm -rf "$WR/src/hdl/private/vhd_src/peripheral/t_wa"
WRB="$(wr_all)"
expect_fail "wrapper: a hand-written t_wa_wrapper.v stops the run (W5)" \
    '^\[ERROR\] ip_projects/private/peripheral/t_wa/src/hdl/enc/v_src/t_wa_wrapper\.v was not generated by make ip \(its first line is not the mark of a generated wrapper\), and make ip never replaces it: rename or remove it, then run make ip again; nothing was changed\.$' \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
expect_eq "  the file and the workspace are unchanged, the missing directory not created (W5)" "$WRB" "$(wr_all)"
sed '1s|$| |' "$TMP/wr_golden.v" > "$WA_W"
expect_fail "wrapper: the mark with a trailing blank is not the mark (W5)" "was not generated by make ip" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
rm -f "$WA_W"
mkdir "$WA_W"
expect_fail "wrapper: a directory of the wrapper's name stops the run (W5)" "was not generated by make ip" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
rmdir "$WA_W"
cp "$TMP/wr_golden.v" "$TMP/wr_marked.v"
ln -s "$TMP/wr_marked.v" "$WA_W"
expect_fail "wrapper: a symbolic link of the wrapper's name stops the run, even to a marked file (W5)" \
    "was not generated by make ip" mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
expect_eq "  the link and its target are unchanged (W5)" "yes|$(cksum < "$TMP/wr_golden.v")" \
    "$([[ -L "$WA_W" ]] && echo yes || echo no)|$(cksum < "$TMP/wr_marked.v")"
rm -f "$WA_W"
# Review CR-22001: a port by a unified diff carries no file mode; make
# ip runs both wrapper scripts through bash, so a mode without x does
# not matter.
chmod 644 "$WR/common/scripts/ip_wrapper.sh" "$WR/common/scripts/make_wrapper.sh"
expect_ok "wrapper: t_wa with ip_wrapper.sh and make_wrapper.sh not executable (review CR-22001)" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
expect_eq "  the wrapper is written (review CR-22001)" "1|$(cksum < "$TMP/wr_golden.v")" \
    "$(grep -c '^\[INFO\] Wrapper written: ' "$OUT")|$(grep -v '^// Create Date  : ' "$WA_W" | cksum)"
chmod 755 "$WR/common/scripts/ip_wrapper.sh" "$WR/common/scripts/make_wrapper.sh"
rm -f "$WA_W"
expect_ok "fixture: t_wa wrapper generated again" mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral

# Review SR-22001 / CR-22002: a symbolic link on the way from the
# workspace root to the directory of the wrapper stops the run before
# any change, wherever it points: to the project's src/tb/, to a
# directory of src/hdl/ai/, or to one below src/hdl/private/ (fake
# fixtures). wr_all covers the targets, which lie in the workspace.
LNK_AI="$WR/src/hdl/ai/v_src/peripheral/t_lnk"
LNK_PV="$WR/src/hdl/private/v_src/peripheral/t_lnk"
mkdir -p "$LNK_AI" "$LNK_PV"
echo "fake fixture text" > "$LNK_AI/t_lnk.sv"
echo "fake fixture text" > "$LNK_PV/t_lnk.sv"
# wa_link <place below the project> <target> <label>
wa_link() {
    local before
    mv "$WRP/t_wa/$1" "$TMP/wr_lnk_saved"
    ln -s "$2" "$WRP/t_wa/$1"
    before="$(wr_all)"
    expect_fail "wrapper: t_wa with $1 a symbolic link to $3: refused before any change (review SR-22001)" \
        "^\\[ERROR\\] ip_projects/private/peripheral/t_wa/$1/ is a symbolic link: make ip writes the top wrapper into ip_projects/private/peripheral/t_wa/src/hdl/enc/v_src/ through no symbolic link \\(remove the link\\); nothing was changed\\.\$" \
        mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral
    expect_eq "  nothing changed, nothing created at the target (review SR-22001)" "$before" "$(wr_all)"
    rm -f "$WRP/t_wa/$1"
    mv "$TMP/wr_lnk_saved" "$WRP/t_wa/$1"
}
for place in src src/hdl src/hdl/enc src/hdl/enc/v_src; do
    wa_link "$place" "$LNK_AI" "an ai directory"
    wa_link "$place" "$LNK_PV" "a directory below src/hdl/private/"
done
for place in src/hdl src/hdl/enc src/hdl/enc/v_src; do
    wa_link "$place" "$WRP/t_wa/src/tb" "the project's src/tb/"
done
rm -rf "$LNK_AI" "$LNK_PV"

# Review SR-22001 / CR-22002, CR-22003 / SR-22004, CR-22009 (4): the
# wrapper step after make_wrapper.sh has made the text (a stand-in of
# rtl_header.sh, which make_wrapper.sh runs, acts after the real one):
# a symbolic link put on the way before the rename, a directory that
# cannot be written, an interrupted run. The top information changes,
# so that the text differs from the wrapper.
RH="$WR/common/scripts/rtl_header.sh"
cp -p "$RH" "$WR/common/scripts/rtl_header.real.sh"
lines '#!/usr/bin/env bash' '# fake fixture: the real header, then the action of the test' 'set -euo pipefail' \
    ": > $(printf '%q' "$TMP/wr_hdr_called")" \
    'bash "$(dirname "$0")/rtl_header.real.sh" "$@"' \
    "read -r act dir < $(printf '%q' "$TMP/wr_hdr_act") || :" \
    'case "$act" in' \
    "    swap) mv \"\$dir\" $(printf '%q' "$TMP/wr_swapped") && ln -s $(printf '%q' "$TMP/wr_swapped") \"\$dir\" ;;" \
    '    lock) chmod 555 "$dir" ;;' \
    "    sleep) : > $(printf '%q' "$TMP/wr_hdr_sleeping"); sleep 60 ;;" \
    'esac' > "$RH"
WA_D="$WRP/t_wa/src/hdl/enc/v_src"
WA_CONF="$WR/src/hdl/enc/v_src/peripheral/t_wa/u_t_wa_top.conf"
sed "s|^param DW vector 32'd16 fixed|param DW vector 32'd16 open|" "$CONF_FULL" > "$WA_CONF"
WAS="$(cksum < "$WA_W")"
echo "swap $WA_D" > "$TMP/wr_hdr_act"
expect_fail "wrapper: t_wa with its directory swapped for a symbolic link before the rename: the run fails (review SR-22001)" \
    '^\[ERROR\] No wrapper was made: ip_projects/private/peripheral/t_wa/src/hdl/enc/v_src/ is no longer the directory of the wrapper \(a symbolic link on the way since the start of the run\)\.$' \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral STEP=wrapper
expect_eq "  the target holds the wrapper made before only: no new text, no temporary file (review SR-22001)" \
    "t_wa_wrapper.v|$WAS" "$(ls -A "$TMP/wr_swapped" | tr '\n' ' ' | sed 's/ $//')|$(cksum < "$TMP/wr_swapped/t_wa_wrapper.v")"
rm -f "$WA_D"
mv "$TMP/wr_swapped" "$WA_D"
echo none > "$TMP/wr_hdr_act"
if [[ "$(id -u)" -eq 0 ]]; then
    echo "[NOT TESTED] The wrapper step in a directory that cannot be written (review CR-22009): the test runs as root."
else
    echo "lock $WA_D" > "$TMP/wr_hdr_act"
    expect_fail "wrapper: t_wa whose directory cannot be written at the rename: the run fails (review CR-22009)" \
        '^\[ERROR\] No wrapper was made: cannot write ip_projects/private/peripheral/t_wa/src/hdl/enc/v_src/t_wa_wrapper\.v\.$' \
        mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral STEP=wrapper
    chmod 755 "$WA_D"
    expect_eq "  the wrapper made before stays (review CR-22009)" "$WAS" "$(cksum < "$WA_W")"
    # The temporary file cannot be removed from such a directory either.
    find "$WA_D" -name '.t_wa_wrapper.*' -exec rm -f {} +
    echo none > "$TMP/wr_hdr_act"
    chmod 555 "$WA_D"
    expect_fail "wrapper: t_wa whose directory cannot be written before the temporary file: the run fails (review CR-22009)" \
        '^\[ERROR\] No wrapper was made: cannot create a file in ip_projects/private/peripheral/t_wa/src/hdl/enc/v_src/\.$' \
        mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral STEP=wrapper
    chmod 755 "$WA_D"
    expect_eq "  the wrapper made before stays, nothing added (review CR-22009)" "$WAS|t_wa_wrapper.v" \
        "$(cksum < "$WA_W")|$(ls -A "$WA_D")"
fi
if command -v timeout >/dev/null 2>&1; then
    # timeout sends SIGTERM to the process group of make after 15 s,
    # while the stand-in sleeps between the temporary file and the rename.
    echo sleep > "$TMP/wr_hdr_act"
    rm -f "$TMP/wr_hdr_sleeping"
    WR_RC=0
    timeout -s TERM 15 make -C "$WR" --no-print-directory ip NAME=t_wa CATEGORY=peripheral STEP=wrapper \
        >"$TMP/wr_int.txt" 2>&1 || WR_RC=$?
    echo none > "$TMP/wr_hdr_act"
    if [[ -e "$TMP/wr_hdr_sleeping" ]]; then
        expect_eq "wrapper: t_wa interrupted between the temporary file and the rename: no temporary file stays (review CR-22003, SR-22004)" \
            "fail|$WAS|t_wa_wrapper.v" \
            "$([[ "$WR_RC" -ne 0 ]] && echo fail || echo ok)|$(cksum < "$WA_W")|$(ls -A "$WA_D")"
    else
        echo "[NOT TESTED] An interrupted wrapper step (review CR-22003): the run did not reach the stand-in of rtl_header.sh within 15 s."
    fi
else
    echo "[NOT TESTED] An interrupted wrapper step (review CR-22003): no timeout command on this machine."
fi
# SIGINT to the whole process group of make, as a terminal sends it,
# while the stand-in sleeps between the temporary file and the rename:
# the step ends through the signal, so make ip prints no end line of a
# failed wrapper step (review CR-22103). perl starts make in a process
# group of its own with SIGINT at its default (a job of a script shell
# ignores SIGINT).
if command -v perl >/dev/null 2>&1; then
    echo sleep > "$TMP/wr_hdr_act"
    rm -f "$TMP/wr_hdr_sleeping"
    perl -e '$SIG{INT} = "DEFAULT"; setpgrp(0, 0); exec(@ARGV) or exit 127' -- \
        make -C "$WR" --no-print-directory ip NAME=t_wa CATEGORY=peripheral STEP=wrapper >"$TMP/wr_sigint.txt" 2>&1 &
    WR_PID=$!
    for (( i = 0; i < 150; i++ )); do
        [[ ! -e "$TMP/wr_hdr_sleeping" ]] || break
        sleep 0.1
    done
    if [[ -e "$TMP/wr_hdr_sleeping" ]]; then
        kill -s INT -- "-$WR_PID" 2>/dev/null || :
    else
        kill -s TERM -- "-$WR_PID" 2>/dev/null || :
    fi
    WR_RC=0
    wait "$WR_PID" || WR_RC=$?
    echo none > "$TMP/wr_hdr_act"
    if [[ -e "$TMP/wr_hdr_sleeping" ]]; then
        expect_eq "wrapper: t_wa interrupted by SIGINT between the temporary file and the rename: the run ends through the signal, no line of a failed wrapper step, no temporary file (review CR-22103)" \
            "fail|0|$WAS|t_wa_wrapper.v" \
            "$([[ "$WR_RC" -ne 0 ]] && echo fail || echo ok)|$(grep -c 'wrapper step failed' "$TMP/wr_sigint.txt")|$(cksum < "$WA_W")|$(ls -A "$WA_D")"
    else
        echo "[NOT TESTED] SIGINT during the wrapper step (review CR-22103): the run did not reach the stand-in of rtl_header.sh within 15 s."
    fi
else
    echo "[NOT TESTED] SIGINT during the wrapper step (review CR-22103): no perl on this machine."
fi
# An IP name with a letter outside A-Z a-z that the name check of a
# UTF-8 locale accepts cannot name the module <name>_wrapper: with the
# results and the top information of t_wa there, the step says so
# before it writes anything (review CR-22102).
if [[ -n "$LOC_UTF8" ]] && env LC_ALL="$LOC_UTF8" bash -c '[[ "$1" =~ ^[a-zA-Z][a-zA-Z0-9_]*$ ]]' _ "$LOC_NA"; then
    expect_fail "wrapper: the step for an IP name with a non-ASCII letter (review CR-22102)" \
        "^\\[ERROR\\] No wrapper was made: the IP name $LOC_NA cannot name the Verilog module ${LOC_NA}_wrapper " \
        env LC_ALL="$LOC_UTF8" bash "$WR/common/scripts/ip_wrapper.sh" make private peripheral "$LOC_NA" peripheral/t_wa "$WR"
    expect_eq "  nothing made for that name (review CR-22102)" "" "$(ls -d "$WR/ip_projects/private/peripheral/$LOC_NA" 2>/dev/null)"
else
    echo "[NOT TESTED] The wrapper step for an IP name with a non-ASCII letter (review CR-22102): no UTF-8 locale whose name check accepts it."
fi
cp -p "$WR/common/scripts/rtl_header.real.sh" "$RH"
rm -f "$WR/common/scripts/rtl_header.real.sh"
cp "$CONF_FULL" "$WA_CONF"
expect_ok "fixture: t_wa wrapper back to the full top information" mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral STEP=wrapper

# Review CR-22008: the part of an existing project is read only to
# compare it with PART: without PART a part that cannot be read is shown
# as unknown; with PART the run is refused.
mv "$WRP/t_wa/vivado/config.tcl" "$TMP/wr_config.tcl"
expect_ok "wrapper: t_wa without vivado/config.tcl, no PART: continued (review CR-22008)" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral STEP=wrapper
expect_eq "  the part is shown as unknown (review CR-22008)" 1 "$(count_line "$OUT" 'FPGA Part: unknown')"
WRB="$(wr_all)"
expect_fail "wrapper: t_wa without vivado/config.tcl, with PART: refused (review CR-22008)" \
    "^\\[ERROR\\] Cannot tell the FPGA part of the project \\(one line 'set FPGA_PART <part>' in ip_projects/private/peripheral/t_wa/vivado/config\\.tcl\\); nothing was changed\\.\$" \
    mk_in "$WR" ip NAME=t_wa CATEGORY=peripheral PART=xc7z020clg484-1
expect_eq "  nothing changed (review CR-22008)" "$WRB" "$(wr_all)"
mv "$TMP/wr_config.tcl" "$WRP/t_wa/vivado/config.tcl"

# W4: every ENC_IPS entry needs an encrypted result u_<name>_<NNN>.<ext>
# (an extension of its language directory), and the first entry a
# u_<name>_top.conf that enc_top.sh accepts; else no wrapper. Exit 0
# when a part is simply not there yet (no results of an entry, no
# u_<name>_top.conf); exit 1 when the step fails on what is there (a
# refused or doubled u_<name>_top.conf, a link, a name that make_wrapper.sh
# refuses), after the rest of the run, with a last line that says that
# the project was continued (D9).
WB_W="$WRP/t_wb/src/hdl/enc/v_src/t_wb_wrapper.v"
WB_C="$WR/src/hdl/enc/v_src/bus/t_wb_core"
enc_results v_src bus/t_wb_core u_t_wb_core_001.sv
cp "$CONF_FULL" "$WB_C/u_t_wb_core_top.conf"
enc_results v_src peripheral/t_wb_regs u_t_wb_regs_001.vhd u_t_wb_regs_01.v u_t_wb_regs_002.V u_t_wb_regs_003.sv.bak
mkdir -p "$WR/src/hdl/enc/v_src/peripheral/t_wb_regs/u_t_wb_regs_004.v"
# wb_run <label> <skip|fail> <pattern of the expected line>
wb_run() {
    if [[ "$2" == skip ]]; then
        expect_ok "wrapper: t_wb with $1: exit 0 (W4, D9)" mk_in "$WR" ip NAME=t_wb CATEGORY=peripheral STEP=wrapper
        cp "$OUT" "$TMP/wr_wb_run.txt"
        expect_eq "  the project is continued successfully (W4, D9)" 1 \
            "$(count_line "$TMP/wr_wb_run.txt" 'Project continued successfully.')"
    else
        expect_fail "wrapper: t_wb with $1: the run fails (W4, D9)" "^\[ERROR\] No wrapper was made: " \
            mk_in "$WR" ip NAME=t_wb CATEGORY=peripheral STEP=wrapper
        cp "$OUT" "$TMP/wr_wb_run.txt"
        expect_eq "  after the rest of the run, the last line says that the project was continued (D9)" \
            "1|$(wr_fail_line continued 'make ip NAME=t_wb CATEGORY=peripheral STEP=wrapper')" \
            "$(count_line "$TMP/wr_wb_run.txt" 'Project continued; its wrapper step failed.')|$(wr_last "$TMP/wr_wb_run.txt")"
    fi
    expect_grep "  the run says why there is no wrapper (W4)" "$3" "$TMP/wr_wb_run.txt"
    expect_eq "  no wrapper (W4)" no "$([[ -e "$WB_W" ]] && echo yes || echo no)"
}
wb_run "no result of the second entry (only names of another language, digits, extension or type)" skip \
    '^\[WARNING\] No wrapper was made: no encrypted file u_<name>_<NNN>\.<ext> in src/hdl/enc/\{v_src,vhd_src\}/<category>/<name>/ for peripheral/t_wb_regs of ENC_IPS; run make encryption on the IP directory of each, then make ip NAME=t_wb CATEGORY=peripheral STEP=wrapper\.$'
enc_results vhd_src peripheral/t_wb_regs u_t_wb_regs_001.vhd
rm -f "$WB_C/u_t_wb_core_top.conf"
cp "$CONF_FULL" "$WR/src/hdl/enc/v_src/peripheral/t_wb_regs/u_t_wb_regs_top.conf"
wb_run "no u_t_wb_core_top.conf in the first entry (one in the second)" skip \
    '^\[WARNING\] No wrapper was made: no top information file u_t_wb_core_top\.conf in src/hdl/enc/\{v_src,vhd_src\}/bus/t_wb_core/ \(the first entry of ENC_IPS holds the top\)'
rm -f "$WR/src/hdl/enc/v_src/peripheral/t_wb_regs/u_t_wb_regs_top.conf"
cp "$CONF_FULL" "$WB_C/u_t_wb_core_top.conf"
mkdir -p "$WR/src/hdl/enc/vhd_src/bus/t_wb_core"
cp "$CONF_FULL" "$WR/src/hdl/enc/vhd_src/bus/t_wb_core/u_t_wb_core_top.conf"
wb_run "u_t_wb_core_top.conf in both language directories" fail \
    '^\[ERROR\] No wrapper was made: u_t_wb_core_top\.conf lies in both src/hdl/enc/v_src/bus/t_wb_core/ and src/hdl/enc/vhd_src/bus/t_wb_core/'
rm -rf "$WR/src/hdl/enc/vhd_src/bus"
{ cat "$CONF_FULL"; echo 'port input clk - -'; } > "$WB_C/u_t_wb_core_top.conf"
wb_run "a u_t_wb_core_top.conf that enc_top.sh refuses" fail \
    '^\[ERROR\] No wrapper was made: src/hdl/enc/v_src/bus/t_wb_core/u_t_wb_core_top\.conf is refused: \[ERROR\] '
ln -sf "$CONF_FULL" "$WB_C/u_t_wb_core_top.conf"
wb_run "a u_t_wb_core_top.conf that is a symbolic link" fail \
    '^\[ERROR\] No wrapper was made: src/hdl/enc/v_src/bus/t_wb_core/u_t_wb_core_top\.conf is refused: \[ERROR\] '
rm -f "$WB_C/u_t_wb_core_top.conf"
sed 's/^top dev_core$/top T_WB_Wrapper/' "$CONF_FULL" > "$WB_C/u_t_wb_core_top.conf"
wb_run "a top of the wrapper's name (letter case ignored)" fail \
    '^\[ERROR\] No wrapper was made: make_wrapper\.sh refused the top information \(see above\)\.$'
expect_grep "  make_wrapper.sh names the reason (W5)" \
    '^\[ERROR\] The top module T_WB_Wrapper has the name of the wrapper t_wb_wrapper: rename the top module or the IP\.$' \
    "$TMP/wr_wb_run.txt"
sed 's/^port input rstn - -$/port input arr_o_1 - -/' "$CONF_FULL" > "$WB_C/u_t_wb_core_top.conf"
wb_run "a port that the wrapper would declare twice (an element port of arr_o)" fail \
    '^\[ERROR\] No wrapper was made: make_wrapper\.sh refused the top information \(see above\)\.$'
expect_grep "  make_wrapper.sh names the clash (W5)" '^\[ERROR\] The wrapper would declare the name arr_o_1 twice' \
    "$TMP/wr_wb_run.txt"
cp "$CONF_FULL" "$WB_C/u_t_wb_core_top.conf"
# Review CR-22006: a numbered result that is a symbolic link is a
# failure, not a result that is missing.
ln -s u_t_wb_regs_001.vhd "$WR/src/hdl/enc/vhd_src/peripheral/t_wb_regs/u_t_wb_regs_002.vhd"
wb_run "an encrypted result that is a symbolic link (review CR-22006)" fail \
    '^\[ERROR\] No wrapper was made: an encrypted result is a symbolic link: src/hdl/enc/vhd_src/peripheral/t_wb_regs/u_t_wb_regs_002\.vhd\.$'
rm -f "$WR/src/hdl/enc/vhd_src/peripheral/t_wb_regs/u_t_wb_regs_002.vhd"
mv "$WR/src/hdl/enc/vhd_src/peripheral/t_wb_regs" "$TMP/wr_regs_dir"
ln -s "$TMP/wr_regs_dir" "$WR/src/hdl/enc/vhd_src/peripheral/t_wb_regs"
wb_run "an ENC_IPS directory that is a symbolic link" fail \
    '^\[ERROR\] No wrapper was made: a symbolic link on the way to src/hdl/enc/vhd_src/peripheral/t_wb_regs/\.$'
rm -f "$WR/src/hdl/enc/vhd_src/peripheral/t_wb_regs"
mv "$TMP/wr_regs_dir" "$WR/src/hdl/enc/vhd_src/peripheral/t_wb_regs"
HDLB="$(tree_checksum "$WR/src/hdl")"
expect_ok "wrapper: t_wb complete (a .vhd result of the second entry) (W4, W5)" \
    mk_in "$WR" ip NAME=t_wb CATEGORY=peripheral STEP=wrapper
expect_eq "  the wrapper is written, its top dev_core (W5)" "yes 1" \
    "$([[ -f "$WB_W" ]] && echo yes || echo no) $(grep -c '^    dev_core #($' "$WB_W")"
expect_eq "  nothing changed below the workspace src/hdl/ (W5)" "$HDLB" "$(tree_checksum "$WR/src/hdl")"
# Review CR-22009 (5): the top information of the first entry in its
# vhd_src/ (a VHDL top).
mkdir -p "$WR/src/hdl/enc/vhd_src/bus/t_wb_core"
mv "$WB_C/u_t_wb_core_top.conf" "$TMP/wr_wb_conf"
lines 'top dev_vh' 'port input clk - -' 'port output q_o 7 0' > "$WR/src/hdl/enc/vhd_src/bus/t_wb_core/u_t_wb_core_top.conf"
expect_ok "wrapper: t_wb with u_t_wb_core_top.conf in vhd_src/ only (review CR-22009)" \
    mk_in "$WR" ip NAME=t_wb CATEGORY=peripheral STEP=wrapper
expect_eq "  the wrapper is written from it (review CR-22009)" "1 1" \
    "$(count_line "$OUT" '[INFO] Wrapper written: ip_projects/private/peripheral/t_wb/src/hdl/enc/v_src/t_wb_wrapper.v (top dev_vh). make ip writes it new at every run: a hand edit is lost.') $(count_line "$WB_W" '    dev_vh u_dev_vh (')"
rm -rf "$WR/src/hdl/enc/vhd_src/bus"
mv "$TMP/wr_wb_conf" "$WB_C/u_t_wb_core_top.conf"
expect_ok "fixture: t_wb wrapper back to dev_core" mk_in "$WR" ip NAME=t_wb CATEGORY=peripheral STEP=wrapper
WBS="$(cksum < "$WB_W")"
rm -f "$WR/src/hdl/enc/vhd_src/peripheral/t_wb_regs/u_t_wb_regs_001.vhd"
wb_run_keep() {
    expect_ok "wrapper: t_wb with $1 after a wrapper was made (W4)" mk_in "$WR" ip NAME=t_wb CATEGORY=peripheral STEP=wrapper
    cp "$OUT" "$TMP/wr_wb_run.txt"
    expect_grep "  the run says why there is no new wrapper (W4)" "$2" "$TMP/wr_wb_run.txt"
    expect_eq "  the wrapper made before stays as it is (W5)" "$WBS" "$(cksum < "$WB_W")"
}
wb_run_keep "a result of the second entry removed" 'No wrapper was made: no encrypted file .* for peripheral/t_wb_regs of ENC_IPS'
enc_results vhd_src peripheral/t_wb_regs u_t_wb_regs_001.vhd
{ cat "$CONF_FULL"; echo 'port input clk - -'; } > "$WB_C/u_t_wb_core_top.conf"
expect_fail "wrapper: t_wb with a refused u_t_wb_core_top.conf after a wrapper was made: the run fails (W4, D9)" \
    '^\[ERROR\] No wrapper was made: src/hdl/enc/v_src/bus/t_wb_core/u_t_wb_core_top\.conf is refused: ' \
    mk_in "$WR" ip NAME=t_wb CATEGORY=peripheral STEP=wrapper
cp "$OUT" "$TMP/wr_wb_run.txt"
expect_eq "  the wrapper made before stays, and the run says so before its last line (W5, D9)" \
    "$WBS|1|$(wr_fail_line continued 'make ip NAME=t_wb CATEGORY=peripheral STEP=wrapper')" \
    "$(cksum < "$WB_W")|$(count_line "$TMP/wr_wb_run.txt" '[INFO] The wrapper of an earlier run is left as it is: ip_projects/private/peripheral/t_wb/src/hdl/enc/v_src/t_wb_wrapper.v')|$(wr_last "$TMP/wr_wb_run.txt")"
cp "$CONF_FULL" "$WB_C/u_t_wb_core_top.conf"

# W5, make_wrapper.sh alone: what it accepts as generated, and the
# tops it refuses (exit 1, one [ERROR] line, nothing on stdout).
MWT="$WR/src/hdl/ai/v_src/peripheral/t_mw/t_mw_wrapper.v"
mkdir -p "$(dirname "$MWT")" "$TMP/wr_gen_dir"
# mw_gen <label> <0|1> <file>
mw_gen() {
    local rc=0
    "$MW" generated "$3" >"$OUT" 2>&1 || rc=$?
    echo "exit status $rc, output: $(cat "$OUT")" >"$OUT"
    if [[ "$rc" == "$2" && "$(cat "$OUT")" == "exit status $rc, output: " ]]; then
        report ok "make_wrapper.sh generated: $1 (W5)"
    else
        report fail "make_wrapper.sh generated: $1 (W5)"
    fi
}
cp "$TMP/wr_golden.v" "$TMP/wr_gen_dir/marked.v"
printf '%s' "$WMARK" > "$TMP/wr_gen_dir/mark_only.v"
{ echo "// another first line"; cat "$TMP/wr_golden.v"; } > "$TMP/wr_gen_dir/second.v"
sed '1s/$/\r/' "$TMP/wr_golden.v" > "$TMP/wr_gen_dir/crlf.v"
: > "$TMP/wr_gen_dir/empty.v"
ln -s "$TMP/wr_gen_dir/marked.v" "$TMP/wr_gen_dir/link.v"
mw_gen "a file whose first line is the mark" 0 "$TMP/wr_gen_dir/marked.v"
mw_gen "the mark alone without a line feed" 0 "$TMP/wr_gen_dir/mark_only.v"
mw_gen "the mark on the second line" 1 "$TMP/wr_gen_dir/second.v"
mw_gen "the mark with a carriage return" 1 "$TMP/wr_gen_dir/crlf.v"
mw_gen "an empty file" 1 "$TMP/wr_gen_dir/empty.v"
mw_gen "a symbolic link to a marked file" 1 "$TMP/wr_gen_dir/link.v"
mw_gen "a directory" 1 "$TMP/wr_gen_dir"
mw_gen "a missing file" 1 "$TMP/wr_gen_dir/none.v"
# mw_refused <label> <pattern> <conf lines>...
mw_refused() {
    local label="$1" pat="$2" rc=0
    shift 2
    lines "$@" > "$TMP/wr_mw.conf"
    "$MW" text "$TMP/wr_mw.conf" t_mw "$MWT" >"$TMP/wr_mw_out.txt" 2>"$TMP/wr_mw_err.txt" || rc=$?
    { echo "exit status $rc"; echo "stdout:"; cat "$TMP/wr_mw_out.txt"; echo "stderr:"; cat "$TMP/wr_mw_err.txt"; } >"$OUT"
    if [[ "$rc" == 1 && ! -s "$TMP/wr_mw_out.txt" && "$(grep -c . "$TMP/wr_mw_err.txt")" == 1 ]] &&
        grep -qE -- "$pat" "$TMP/wr_mw_err.txt"; then
        report ok "make_wrapper.sh text: $label refused (W5)"
    else
        report fail "make_wrapper.sh text: $label refused (W5)"
    fi
}
mw_refused "a top of the wrapper's name" '^\[ERROR\] The top module t_mw_wrapper has the name of the wrapper t_mw_wrapper' \
    'top t_mw_wrapper' 'port input clk - -'
mw_refused "an element port of the name of another port" \
    '^\[ERROR\] The wrapper would declare the name d_1 twice' \
    'top dev_x' 'port input d 7 0 2' 'port input d_1 - -'
mw_refused "an element port of the name of another port, letter case ignored" 'declare the name d_0 twice' \
    'top dev_x' 'port input D_0 - -' 'port input d 7 0 2'
mw_refused "an element port of the name of an open parameter" 'declare the name q_0_1 twice' \
    'top dev_x' 'param Q_0_1 integer 1 open' 'port output q 3 0 2x2'
mw_refused "a port of the instance name u_<top>" 'declare the name u_dev_x twice' \
    'top dev_x' 'port input u_dev_x - -'
mw_refused "a packed port of more than 4096 elements" 'Port big has more than 4096 elements \(4096x2\)' \
    'top dev_x' 'port input big 0 0 4096x2'
mw_refused "a top information file that enc_top.sh refuses" '^\[ERROR\] ' 'top dev_x' 'wire clk'
mkdir -p "$WR/src/hdl/private/v_src/peripheral/t_mw"
lines 'top dev_x' 'port input clk - -' > "$TMP/wr_mw.conf"
rc=0
"$MW" text "$TMP/wr_mw.conf" t_mw "$WR/src/hdl/private/v_src/peripheral/t_mw/t_mw_wrapper.v" \
    >"$TMP/wr_mw_out.txt" 2>"$OUT" || rc=$?
expect_eq "make_wrapper.sh text: a target below src/hdl/private/ (no <engineer>) refused, nothing printed (W5)" "1 0" \
    "$rc $(wc -c < "$TMP/wr_mw_out.txt" | tr -d ' ')"
rm -rf "$WR/src/hdl/private/v_src/peripheral/t_mw"
expect_eq "make_wrapper.sh text: no file was written (W5)" "" "$(ls -A "$(dirname "$MWT")")"
# Without parameters: no parameter list and an instance without one.
lines 'top dev_x' 'port input clk - -' 'port output y_o 1 0' > "$TMP/wr_mw.conf"
expect_ok "make_wrapper.sh text: a top without parameters (W5)" "$MW" text "$TMP/wr_mw.conf" t_mw "$MWT"
cp "$OUT" "$TMP/wr_mw_noparam.v"
expect_eq "  module and instance without a parameter list, no comment on fixed parameters (W5)" "1 1 0" \
    "$(count_line "$TMP/wr_mw_noparam.v" 'module t_mw_wrapper (') $(count_line "$TMP/wr_mw_noparam.v" '    dev_x u_dev_x (') $(grep -c 'not passed on' "$TMP/wr_mw_noparam.v")"
# Parameter values at the ends of the grammar of enc_top.sh.
lines 'top dev_x' 'param P_MIN integer -2147483648 open' 'param P_R real -1.5e-3 open' \
    "param P_B vector 4'b10xz open" "param P_SB vector 4'sb1010 open" "param P_H vector 12'h0a5 open" \
    'param P_S string "a_b" open' 'param P_O other - fixed' 'param P_U integer - fixed' \
    'port input clk - -' 'port output y_o (P_H+1) 0' 'port output z_o 0 0 2x2x2' > "$TMP/wr_mw.conf"
expect_ok "make_wrapper.sh text: parameter values at the ends of the grammar (W5)" "$MW" text "$TMP/wr_mw.conf" t_mw "$MWT"
cp "$OUT" "$TMP/wr_mw_edge.v"
expect_eq "  the parameter declarations (W5)" \
    "$(lines '    parameter integer P_MIN = -2147483648,' '    parameter real P_R = -1.5e-3,' \
        "    parameter [3:0] P_B = 4'b10xz," "    parameter signed [3:0] P_SB = 4'sb1010," \
        "    parameter [11:0] P_H = 12'h0a5," '    parameter P_S = "a_b"')" \
    "$(grep -E '^    parameter ' "$TMP/wr_mw_edge.v")"
expect_eq "  three dimensions: element 0_0_0 is the least significant part (W5)" 1 \
    "$(count_line "$TMP/wr_mw_edge.v" '        .z_o({z_o_1_1_1, z_o_1_1_0, z_o_1_0_1, z_o_1_0_0, z_o_0_1_1, z_o_0_1_0, z_o_0_0_1, z_o_0_0_0})')"
expect_eq "  the fixed parameters of type other and without a value are named, not passed on (W5)" 1 \
    "$(count_line "$TMP/wr_mw_edge.v" '    // Parameters not passed on (the top keeps its default): P_O, P_U')"
# Review CR-22011: a bound names open parameters of type integer, or
# vectors without x or z digits, only (a Verilog-2001 range).
mw_refused "a bound with a parameter of type real (review CR-22011)" \
    '^\[ERROR\] Port y_o has a bound with the parameter R of type real: a range of the wrapper takes integer parameters and vectors without x or z only\.$' \
    'top dev_x' 'param R real 1.5 open' 'port output y_o (R+1) 0'
mw_refused "a bound with a parameter of type string (review CR-22011)" \
    '^\[ERROR\] Port y_o has a bound with the parameter S of type string: ' \
    'top dev_x' 'param S string "a" open' 'port input clk - -' 'port output y_o 7 S'
mw_refused "a bound with a vector parameter with z digits (review CR-22011)" \
    '^\[ERROR\] Port y_o has a bound with the parameter V, a vector with x or z digits: a range of the wrapper takes integer parameters and vectors without x or z only\.$' \
    'top dev_x' "param V vector 4'b10z1 open" 'port output y_o V 0 2'
mw_refused "a bound with a vector parameter with x digits (review CR-22011)" 'the parameter V, a vector with x or z digits' \
    'top dev_x' "param V vector 4'b1x01 open" 'port output y_o (V-1) 0'
# Review CR-22009 (6), (7): a top without ports; ascending bounds and a
# packed array port of ascending elements.
mkdir -p "$TMP/wr_vl/np" "$TMP/wr_vl/up"
lines 'top dev_np' 'param P integer 1 open' > "$TMP/wr_mw.conf"
expect_ok "make_wrapper.sh text: a top without ports (review CR-22009)" "$MW" text "$TMP/wr_mw.conf" t_mw "$MWT"
cp "$OUT" "$TMP/wr_vl/np/t_mw_wrapper.v"
expect_eq "  an empty port list in the module and the instance (review CR-22009)" \
    "$(lines 'module t_mw_wrapper #(' '    parameter integer P = 1' ') (' ');' '' '    dev_np #(' '        .P(P)' \
        '    ) u_dev_np (' '    );' '' 'endmodule')" \
    "$(sed -n '/^module /,/^endmodule$/p' "$TMP/wr_vl/np/t_mw_wrapper.v")"
lines 'top dev_up' 'port output up_o 0 7' 'port input upa_i 0 3 2' > "$TMP/wr_mw.conf"
expect_ok "make_wrapper.sh text: ascending bounds (review CR-22009)" "$MW" text "$TMP/wr_mw.conf" t_mw "$MWT"
cp "$OUT" "$TMP/wr_vl/up/t_mw_wrapper.v"
expect_eq "  the bounds as the file holds them, element 0 the least significant part (review CR-22009)" \
    "$(lines '    output wire [0:7] up_o,' '    input wire [0:3] upa_i_0,' '    input wire [0:3] upa_i_1' \
        '        .up_o(up_o),' '        .upa_i({upa_i_1, upa_i_0})')" \
    "$(grep -E '^    (output|input) |^        \.' "$TMP/wr_vl/up/t_mw_wrapper.v")"
# Review CR-22004: make_wrapper.sh top prints the top that a generated
# wrapper names (its Dependencies line), else exit 1 and nothing.
# mw_top <label> <exit status> <output> <file>
mw_top() {
    local rc=0 out
    out="$("$MW" top "$4" 2>&1)" || rc=$?
    expect_eq "make_wrapper.sh top: $1 (review CR-22004)" "$2|$3" "$rc|$out"
}
sed 's|^//     dev_core$|//     1dev|' "$TMP/wr_golden.v" > "$TMP/wr_gen_dir/bad_top.v"
sed 's|^//   t_wa_wrapper$|//   t_wa_other|' "$TMP/wr_golden.v" > "$TMP/wr_gen_dir/bad_dep.v"
sed 's|^//     dev_core$|//     dev_core x|' "$TMP/wr_golden.v" > "$TMP/wr_gen_dir/two_words.v"
mw_top "a generated wrapper" 0 dev_core "$TMP/wr_gen_dir/marked.v"
mw_top "a file without the mark" 1 "" "$TMP/wr_gen_dir/second.v"
mw_top "a symbolic link to a generated wrapper" 1 "" "$TMP/wr_gen_dir/link.v"
mw_top "a top that is no module name" 1 "" "$TMP/wr_gen_dir/bad_top.v"
mw_top "a Dependencies line without a line <name>_wrapper" 1 "" "$TMP/wr_gen_dir/bad_dep.v"
mw_top "a top line with a second word" 1 "" "$TMP/wr_gen_dir/two_words.v"
mw_top "a missing file" 1 "" "$TMP/wr_gen_dir/none.v"

# W5: each generated wrapper passes verilator --lint-only -Wall with a
# stub of its top (.v files read as Verilog-2001, through the
# workspace's run_verilator.sh). Verilator of the real machine
# configuration; only these two values are read.
WVL_ENABLE=0
WVL_BIN=""
if [[ -f "$RTL_ROOT/local/env.sh" ]]; then
    WVL_CFG="$( (source "$RTL_ROOT/local/env.sh" >/dev/null 2>&1
        printf '%s\n%s\n' "${ENABLE_VERILATOR:-0}" "${RTL_VERILATOR_BIN:-}") )"
    WVL_ENABLE="$(printf '%s\n' "$WVL_CFG" | sed -n 1p)"
    WVL_BIN="$(printf '%s\n' "$WVL_CFG" | sed -n 2p)"
fi
mkdir -p "$TMP/wr_vl"
cat > "$TMP/wr_vl/dev_core.sv" <<'EOF'
`timescale 1ns/1ps
// verilator lint_off UNUSEDSIGNAL
// verilator lint_off UNUSEDPARAM
// verilator lint_off UNDRIVEN
module dev_core #(
    parameter logic [31:0]        DW      = 32'd16,
    parameter logic [0:0]         EN      = 1'd1,
    parameter logic [7:0]         ID_CODE = 8'd165,
    parameter string              MODE    = "fast",
    parameter logic [31:0]        N       = 32'd4,
    parameter real                T_HOLD  = 2.5,
    parameter integer             CNT     = -3,
    parameter logic signed [7:0]  SV      = 8'sh7f
) (
    output logic [3:0][15:0]      arr_o,
    output logic [7:0]            asc_o,
    output logic                  busy_o,
    input  wire logic             clk,
    output logic [1:0][2:0][3:0]  cube_o,
    input  wire logic [CNT+10:0]  d_i,
    inout  wire [3:0]             io_b,
    inout  wire [1:0][CNT+4:0]    pad_b,
    input  wire logic             rstn
);
endmodule
// verilator lint_on UNUSEDSIGNAL
// verilator lint_on UNUSEDPARAM
// verilator lint_on UNDRIVEN
EOF
cat > "$TMP/wr_vl/dev_x.sv" <<'EOF'
`timescale 1ns/1ps
// verilator lint_off UNUSEDSIGNAL
// verilator lint_off UNUSEDPARAM
// verilator lint_off UNDRIVEN
module dev_x #(
    parameter integer             P_MIN = -2147483648,
    parameter real                P_R   = -1.5e-3,
    parameter logic [3:0]         P_B   = 4'b10xz,
    parameter logic signed [3:0]  P_SB  = 4'sb1010,
    parameter logic [11:0]        P_H   = 12'h0a5,
    parameter string              P_S   = "a_b",
    parameter integer             P_O   = 0,
    parameter integer             P_U   = 0
) (
    input  wire logic                   clk,
    output logic [P_H+1:0]              y_o,
    output logic [1:0][1:0][1:0][0:0]   z_o
);
endmodule
// verilator lint_on UNUSEDSIGNAL
// verilator lint_on UNUSEDPARAM
// verilator lint_on UNDRIVEN
EOF
cp "$TMP/wr_mw_edge.v" "$TMP/wr_vl/t_mw_wrapper.v"
# Stubs of the review CR-22009 rows (6), (7).
cat > "$TMP/wr_vl/dev_np.sv" <<'EOF'
`timescale 1ns/1ps
// verilator lint_off UNUSEDPARAM
module dev_np #(
    parameter integer P = 1
) ();
endmodule
// verilator lint_on UNUSEDPARAM
EOF
cat > "$TMP/wr_vl/dev_up.sv" <<'EOF'
`timescale 1ns/1ps
// verilator lint_off UNUSEDSIGNAL
// verilator lint_off UNDRIVEN
module dev_up (
    output logic [0:7]       up_o,
    input  wire logic [1:0][0:3] upa_i
);
endmodule
// verilator lint_on UNUSEDSIGNAL
// verilator lint_on UNDRIVEN
EOF
# Review CR-22009: the element order through a simulation. The stub
# drives each element with its own value (element i of arr_o: i + 1,
# element i_j of cube_o: 3i + j + 1, the elements of up_o 5 and 10, an
# ascending element range); the testbench reads the element ports of
# the generated wrapper one by one.
WVB="$TMP/wr_vlb"
mkdir -p "$WVB"
lines 'top dev_ord' 'port output arr_o 7 0 4' 'port output cube_o 3 0 2x3' 'port output up_o 0 3 2' > "$TMP/wr_ord.conf"
expect_ok "make_wrapper.sh text: the wrapper of the element order fixture (review CR-22009)" \
    "$MW" text "$TMP/wr_ord.conf" t_ord "$(dirname "$MWT")/t_ord_wrapper.v"
cp "$OUT" "$WVB/t_ord_wrapper.v"
cat > "$WVB/dev_ord.sv" <<'EOF'
`timescale 1ns/1ps
module dev_ord (
    output logic [3:0][7:0]      arr_o,
    output logic [1:0][2:0][3:0] cube_o,
    output logic [1:0][0:3]      up_o
);
    for (genvar i = 0; i < 4; i++) begin : g_a
        assign arr_o[i] = 8'(i + 1);
    end
    for (genvar i = 0; i < 2; i++) begin : g_c
        for (genvar j = 0; j < 3; j++) begin : g_cj
            assign cube_o[i][j] = 4'(3 * i + j + 1);
        end
    end
    assign up_o[0] = 4'd5;
    assign up_o[1] = 4'd10;
endmodule
EOF
cat > "$WVB/tb_ord.sv" <<'EOF'
`timescale 1ns/1ps
module tb_ord;
    wire [7:0] a0, a1, a2, a3;
    wire [3:0] c00, c01, c02, c10, c11, c12;
    wire [0:3] u0, u1;
    integer errors = 0;
    t_ord_wrapper u_dut (
        .arr_o_0(a0), .arr_o_1(a1), .arr_o_2(a2), .arr_o_3(a3),
        .cube_o_0_0(c00), .cube_o_0_1(c01), .cube_o_0_2(c02),
        .cube_o_1_0(c10), .cube_o_1_1(c11), .cube_o_1_2(c12),
        .up_o_0(u0), .up_o_1(u1)
    );
    initial begin
        #1;
        if (a0 !== 8'd1 || a1 !== 8'd2 || a2 !== 8'd3 || a3 !== 8'd4) begin
            $display("ORD arr_o %0d %0d %0d %0d", a0, a1, a2, a3);
            errors = errors + 1;
        end
        if (c00 !== 4'd1 || c01 !== 4'd2 || c02 !== 4'd3 || c10 !== 4'd4 || c11 !== 4'd5 || c12 !== 4'd6) begin
            $display("ORD cube_o %0d %0d %0d %0d %0d %0d", c00, c01, c02, c10, c11, c12);
            errors = errors + 1;
        end
        if (u0 !== 4'd5 || u1 !== 4'd10) begin
            $display("ORD up_o %0d %0d", u0, u1);
            errors = errors + 1;
        end
        if (errors == 0) $display("SIM_RESULT: PASS");
        else             $display("SIM_RESULT: FAIL %0d errors", errors);
        $finish;
    end
endmodule
EOF
if [[ "$WVL_ENABLE" == 1 && -n "$WVL_BIN" ]] && command -v "$WVL_BIN" >/dev/null 2>&1; then
    printf 'export ENABLE_VERILATOR=1\nexport RTL_VERILATOR_BIN=%q\n' "$WVL_BIN" >> "$WR/local/env.sh"
    # wr_lint <top> <file>...: the wrapper file first, so that the
    # lint_off lines of a stub cover only the stub.
    wr_lint() {
        local top="$1"
        shift
        (cd "$TMP/wr_vl" && "$WR/common/scripts/run_verilator.sh" --lint-only -Wall \
            +1364-2001ext+v +1800-2017ext+sv --top-module "$top" "$@")
    }
    expect_ok "wrapper lint: t_wa_wrapper.v with a stub of dev_core, -Wall, Verilog-2001 (W5)" \
        wr_lint t_wa_wrapper "$WA_W" "$TMP/wr_vl/dev_core.sv"
    expect_ok "wrapper lint: t_wb_wrapper.v with a stub of dev_core (W5)" \
        wr_lint t_wb_wrapper "$WB_W" "$TMP/wr_vl/dev_core.sv"
    expect_ok "wrapper lint: the wrapper with parameter values at the ends of the grammar (W5)" \
        wr_lint t_mw_wrapper "$TMP/wr_vl/t_mw_wrapper.v" "$TMP/wr_vl/dev_x.sv"
    # The lint does see a wrong wrapper: a SystemVerilog word in it.
    sed 's/^    input wire clk,$/    input logic clk,/' "$WA_W" > "$TMP/wr_vl/t_wa_wrapper.v"
    expect_fail "wrapper lint: a wrapper with a SystemVerilog type fails the Verilog-2001 lint (W5)" "logic" \
        wr_lint t_wa_wrapper "$TMP/wr_vl/t_wa_wrapper.v" "$TMP/wr_vl/dev_core.sv"
    expect_ok "wrapper lint: the wrapper of a top without ports (review CR-22009)" \
        wr_lint t_mw_wrapper "$TMP/wr_vl/np/t_mw_wrapper.v" "$TMP/wr_vl/dev_np.sv"
    expect_ok "wrapper lint: the wrapper with ascending bounds (ASCRANGE off) (review CR-22009)" \
        wr_lint t_mw_wrapper -Wno-ASCRANGE "$TMP/wr_vl/up/t_mw_wrapper.v" "$TMP/wr_vl/dev_up.sv"
    expect_ok "wrapper simulation: the element order fixture builds with verilator --binary (review CR-22009)" \
        "$WR/common/scripts/run_verilator.sh" --binary --timing -Wno-fatal +1364-2001ext+v +1800-2017ext+sv \
        --top-module tb_ord -Mdir "$WVB/obj" "$WVB/t_ord_wrapper.v" "$WVB/dev_ord.sv" "$WVB/tb_ord.sv"
    expect_ok "  the simulation runs (review CR-22009)" "$WVB/obj/Vtb_ord"
    expect_eq "  each element port carries its element: SIM_RESULT: PASS and no FAIL (review CR-22009)" "1|0" \
        "$(grep -c '^SIM_RESULT: PASS' "$OUT")|$(grep -c '^SIM_RESULT: FAIL' "$OUT")"
else
    echo "[NOT TESTED] Lint of the generated wrappers with Verilator: Verilator is not enabled in local/env.sh."
fi

# W4 (ai, import) without Vivado: the checks before the tool, and a
# tool that cannot run (local/env.sh of this workspace enables Vivado
# without an installation).
AI0="$WR/src/hdl/ai/v_src/peripheral/t_wai0"
AI0_W="$AI0/t_wai0_wrapper.v"
echo "module t_wai0; endmodule // fake fixture" > "$AI0/t_wai0.sv"
mkdir -p "$TMP/wr_tmpdir"
WRB="$(wr_all)"
expect_fail "wrapper: t_wai0 with a source, Vivado not installed: the run fails (W4, D9)" \
    '^\[ERROR\] No wrapper was made: the top information tool failed \(exit status 1: Vivado settings64\.sh not found\.\)\.$' \
    env TMPDIR="$TMP/wr_tmpdir" make -C "$WR" --no-print-directory ip NAME=t_wai0 CATEGORY=peripheral KIND=ai
cp "$OUT" "$TMP/wr_ai_fail.txt"
expect_eq "  the rest of the run is done: the build-step line, the summary with the kind, then the last line (D9)" \
    "1|1|1|$(wr_fail_line continued 'make ip NAME=t_wai0 CATEGORY=peripheral KIND=ai STEP=wrapper')" \
    "$(grep -c '^\[INFO\] The build step of make ip (packaging and release) is NOT IMPLEMENTED' "$TMP/wr_ai_fail.txt")|$(count_line "$TMP/wr_ai_fail.txt" 'Project continued; its wrapper step failed.')|$(count_line "$TMP/wr_ai_fail.txt" 'Kind     : ai')|$(wr_last "$TMP/wr_ai_fail.txt")"
expect_eq "  no line of a wrapper made before (W5, D9)" 0 \
    "$(grep -c 'The wrapper of an earlier run' "$TMP/wr_ai_fail.txt")"
expect_eq "  the run said that it reads the sources with Vivado (W4)" 1 \
    "$(count_line "$TMP/wr_ai_fail.txt" '[INFO] Reading the top of the sources with Vivado (about 1 to 3 minutes)...')"
expect_eq "  no wrapper, nothing changed outside local/, the temporary directory removed (W4)" "|$WRB|" \
    "$(ls "$AI0_W" 2>/dev/null)|$(wr_all)|$(ls -A "$TMP/wr_tmpdir")"
sed -i.bak 's/^export ENABLE_VIVADO=.*/export ENABLE_VIVADO=0/' "$WR/local/env.sh"
rm -f "$WR/local/env.sh.bak"
expect_ok "wrapper: t_wai0 with ENABLE_VIVADO=0 (W4)" mk_in "$WR" ip NAME=t_wai0 CATEGORY=peripheral KIND=ai STEP=wrapper
cp "$OUT" "$TMP/wr_ai_off.txt"
expect_eq "  Vivado disabled: said, no wrapper, nothing changed (W4)" "1||$WRB" \
    "$(count_line "$TMP/wr_ai_off.txt" '[INFO] Vivado is disabled on this machine (local/env.sh): the top information of the sources needs it, so no wrapper was made. Run make ip NAME=t_wai0 CATEGORY=peripheral KIND=ai STEP=wrapper where Vivado is enabled.')|$(ls "$AI0_W" 2>/dev/null)|$(wr_all)"
sed -i.bak 's/^export ENABLE_VIVADO=.*/export ENABLE_VIVADO=1/' "$WR/local/env.sh"
rm -f "$WR/local/env.sh.bak"
AI0_MK="$WR/ip_projects/ai/peripheral/t_wai0/Makefile"
cp "$AI0_MK" "$TMP/wr_ai0_mk"
{ grep -v '^include ' "$TMP/wr_ai0_mk"; echo 'HDL_TOP = $(PROJECT_NAME)'; grep '^include ' "$TMP/wr_ai0_mk"; } > "$AI0_MK"
expect_fail "wrapper: t_wai0 with an HDL_TOP that is not plain: the run fails (W4, D9)" \
    "^\\[ERROR\\] No wrapper was made: HDL_TOP of the project Makefile is not one plain line 'HDL_TOP := <module>'\\.\$" \
    mk_in "$WR" ip NAME=t_wai0 CATEGORY=peripheral KIND=ai
cp "$OUT" "$TMP/wr_ai_top.txt"
expect_eq "  the tool not run, the last line (W4, D9)" \
    "0|$(wr_fail_line continued 'make ip NAME=t_wai0 CATEGORY=peripheral KIND=ai STEP=wrapper')" \
    "$(grep -c 'Reading the top' "$TMP/wr_ai_top.txt")|$(wr_last "$TMP/wr_ai_top.txt")"
cp "$TMP/wr_ai0_mk" "$AI0_MK"
echo "fake fixture text" > "$AI0/a b.sv"
expect_fail "wrapper: t_wai0 with a design file name with a blank: the run fails (W4, D9)" \
    '^\[ERROR\] No wrapper was made: a design file name with other characters than A-Z a-z 0-9 _ \. - below src/hdl/ai/ \(rename it\)\.$' \
    mk_in "$WR" ip NAME=t_wai0 CATEGORY=peripheral KIND=ai
rm -f "$AI0/a b.sv"
ln -s t_wai0.sv "$AI0/t_link.sv"
expect_fail "wrapper: t_wai0 with a symbolic link below its source directory: the run fails (W4, D9)" \
    '^\[ERROR\] No wrapper was made: a symbolic link below src/hdl/ai/v_src/peripheral/t_wai0/\.$' \
    mk_in "$WR" ip NAME=t_wai0 CATEGORY=peripheral KIND=ai
rm -f "$AI0/t_link.sv"
# A new project whose wrapper step fails: the project is created all the
# same, and the last line says so.
AI1="$WR/src/hdl/ai/v_src/peripheral/t_wai1"
mkdir -p "$AI1"
ln -s "$TMP/outside_nowhere" "$AI1/t_dangling.sv"
expect_fail "wrapper: a new project t_wai1 whose source directory holds a symbolic link: the run fails (D9)" \
    '^\[ERROR\] No wrapper was made: a symbolic link below src/hdl/ai/v_src/peripheral/t_wai1/\.$' \
    mk_in "$WR" ip NAME=t_wai1 CATEGORY=peripheral KIND=ai
cp "$OUT" "$TMP/wr_ai1.txt"
expect_eq "  the project is created, and the last line says so (D9)" \
    "yes|1|$(wr_fail_line created 'make ip NAME=t_wai1 CATEGORY=peripheral KIND=ai STEP=wrapper')" \
    "$([[ -f "$WR/ip_projects/ai/peripheral/t_wai1/Makefile" ]] && echo yes || echo no)|$(count_line "$TMP/wr_ai1.txt" 'Project created; its wrapper step failed.')|$(wr_last "$TMP/wr_ai1.txt")"
rm -f "$AI1/t_dangling.sv"
expect_ok "wrapper: t_wai1 again without the link: nothing there yet, exit 0 (W4, D9)" \
    mk_in "$WR" ip NAME=t_wai1 CATEGORY=peripheral KIND=ai
cp "$OUT" "$TMP/wr_ai1b.txt"
expect_grep "  no design file yet (W4)" '^\[INFO\] No design file in src/hdl/ai/v_src/peripheral/t_wai1/ or ' "$TMP/wr_ai1b.txt"
echo "// written by hand" > "$AI0_W"
WRB="$(wr_all)"
expect_fail "wrapper: a hand-written t_wai0_wrapper.v stops the run (W5)" \
    '^\[ERROR\] src/hdl/ai/v_src/peripheral/t_wai0/t_wai0_wrapper\.v was not generated by make ip' \
    mk_in "$WR" ip NAME=t_wai0 CATEGORY=peripheral KIND=ai
expect_eq "  nothing changed (W5)" "$WRB" "$(wr_all)"
rm -f "$AI0_W"
mkdir -p "$WR/src/hdl/import/v_src/peripheral/t_wimport0"
echo "// written by hand" > "$WR/src/hdl/import/v_src/peripheral/t_wimport0/t_wimport0_wrapper.v"
expect_fail "wrapper: a hand-written t_wimport0_wrapper.v stops the run (W5)" \
    '^\[ERROR\] src/hdl/import/v_src/peripheral/t_wimport0/t_wimport0_wrapper\.v was not generated by make ip' \
    mk_in "$WR" ip NAME=t_wimport0 CATEGORY=peripheral KIND=import
rm -f "$WR/src/hdl/import/v_src/peripheral/t_wimport0/t_wimport0_wrapper.v"
echo "entity t_wimport0 is end entity; -- fake fixture" > "$WR/src/hdl/import/vhd_src/peripheral/t_wimport0/t_wimport0.vhd"
expect_fail "wrapper: t_wimport0 with a VHDL source only, Vivado not installed (W4, D9)" \
    '^\[ERROR\] No wrapper was made: the top information tool failed ' \
    mk_in "$WR" ip NAME=t_wimport0 CATEGORY=peripheral KIND=import
cp "$OUT" "$TMP/wr_imp.txt"
expect_eq "  the VHDL file counts as a design file: the tool is run (W4)" "1 0" \
    "$(grep -c 'Reading the top of the sources with Vivado' "$TMP/wr_imp.txt") $(grep -c 'No design file' "$TMP/wr_imp.txt")"

# Review SR-22001: for ai and import, a symbolic link on the way to the
# IP's v_src/ directory stops the run before any change too.
mv "$AI0" "$TMP/wr_ai0_dir"
ln -s "$TMP/wr_ai0_dir" "$AI0"
WRB="$(wr_all)"
WRT="$(tree_checksum "$TMP/wr_ai0_dir")"
expect_fail "wrapper: t_wai0 with its source directory a symbolic link: refused before any change (review SR-22001)" \
    '^\[ERROR\] src/hdl/ai/v_src/peripheral/t_wai0/ is a symbolic link: make ip writes the top wrapper into src/hdl/ai/v_src/peripheral/t_wai0/ through no symbolic link \(remove the link\); nothing was changed\.$' \
    mk_in "$WR" ip NAME=t_wai0 CATEGORY=peripheral KIND=ai
expect_eq "  nothing changed, nothing created at the target (review SR-22001)" "$WRB|$WRT" \
    "$(wr_all)|$(tree_checksum "$TMP/wr_ai0_dir")"
rm -f "$AI0"
mv "$TMP/wr_ai0_dir" "$AI0"
mv "$WR/src/hdl/ai" "$TMP/wr_ai_dir"
ln -s "$TMP/wr_ai_dir" "$WR/src/hdl/ai"
WRB="$(wr_all)"
WRT="$(tree_checksum "$TMP/wr_ai_dir")"
expect_fail "wrapper: t_wai0 with src/hdl/ai a symbolic link: refused before any change (review SR-22001)" \
    '^\[ERROR\] src/hdl/ai/ is a symbolic link: make ip writes the top wrapper into src/hdl/ai/v_src/peripheral/t_wai0/ through no symbolic link \(remove the link\); nothing was changed\.$' \
    mk_in "$WR" ip NAME=t_wai0 CATEGORY=peripheral KIND=ai
expect_eq "  nothing changed, nothing created at the target (review SR-22001)" "$WRB|$WRT" \
    "$(wr_all)|$(tree_checksum "$TMP/wr_ai_dir")"
rm -f "$WR/src/hdl/ai"
mv "$TMP/wr_ai_dir" "$WR/src/hdl/ai"

# Reviews CR-22004, CR-22007, CR-22009 (2), (3), CR-22013, SR-22001:
# the wrapper step of an ai IP with a stand-in of run_vivado.sh, which
# keeps the argument file and the log path, writes a log, and then (fv
# mode): writes a top information file (conf), gives a reason of
# hdl_top_info.tcl (reason; exit 2), or swaps the IP's directory for a
# symbolic link and writes the file (swap). The reasons are taken from
# the text of hdl_top_info.tcl, so that a change of its wording fails
# these rows. The stand-in of rtl_header.sh notes each run of
# make_wrapper.sh.
HTI="$WR/common/tcl/hdl_top_info.tcl"
IPW="$WR/common/scripts/ip_wrapper.sh"
RV="$WR/common/scripts/run_vivado.sh"
cp -p "$RV" "$TMP/fv_run_vivado.sh"
cp -p "$RH" "$WR/common/scripts/rtl_header.real.sh"
lines '#!/usr/bin/env bash' '# fake fixture: the real header, noted' 'set -euo pipefail' \
    ": > $(printf '%q' "$TMP/wr_hdr_called")" \
    'bash "$(dirname "$0")/rtl_header.real.sh" "$@"' > "$RH"
lines '#!/usr/bin/env bash' '# fake fixture: a stand-in of run_vivado.sh for the wrapper step' 'set -euo pipefail' \
    'log=""; args=""' \
    'while (( $# > 0 )); do' \
    '    case "$1" in -log) log="$2"; shift ;; -tclargs) args="$2"; shift ;; esac' \
    '    shift' \
    'done' \
    "cp \"\$args\" $(printf '%q' "$TMP/fv_args.txt")" \
    "printf '%s\\n' \"\$log\" > $(printf '%q' "$TMP/fv_log.txt")" \
    'echo "fake fixture log" > "$log"' \
    'out="$(sed -n "s/^out //p" "$args")"' \
    'msg="$(sed -n "s/^messages //p" "$args")"' \
    "read -r mode dir < $(printf '%q' "$TMP/fv_mode")" \
    'case "$mode" in' \
    "    conf) cp $(printf '%q' "$TMP/fv_conf") \"\$out\"; echo '[RESULT] written: fake' > \"\$msg\" ;;" \
    "    reason) { printf '[RESULT] not_written: '; cat $(printf '%q' "$TMP/fv_reason"); } > \"\$msg\"; exit 2 ;;" \
    "    swap) mv \"\$dir\" $(printf '%q' "$TMP/fv_swapped"); ln -s $(printf '%q' "$TMP/fv_swapped") \"\$dir\"" \
    "          cp $(printf '%q' "$TMP/fv_conf") \"\$out\"; echo '[RESULT] written: fake' > \"\$msg\" ;;" \
    'esac' > "$RV"
lines 'top t_core' 'port input clk - -' 'port output q_o 7 0' > "$TMP/fv_conf"
# ai0_top <HDL_TOP line or nothing>: the Makefile of t_wai0 with it.
ai0_top() { { grep -v '^include ' "$TMP/wr_ai0_mk"; lines "$@"; grep '^include ' "$TMP/wr_ai0_mk"; } > "$AI0_MK"; }
# fv_run <label> <expected exit: ok|fail> [VAR=value ...]: make ip for
# t_wai0 (STEP=wrapper) with the stand-in; the output in $TMP/fv_out.txt.
fv_run() {
    local label="$1" want="$2"
    shift 2
    rm -f "$TMP/fv_args.txt" "$TMP/fv_log.txt" "$TMP/wr_hdr_called"
    if [[ "$want" == ok ]]; then
        expect_ok "$label" env "$@" make -C "$WR" --no-print-directory ip NAME=t_wai0 CATEGORY=peripheral KIND=ai STEP=wrapper
    else
        expect_fail "$label" '^\[ERROR\] No wrapper was made: ' \
            env "$@" make -C "$WR" --no-print-directory ip NAME=t_wai0 CATEGORY=peripheral KIND=ai STEP=wrapper
    fi
    cp "$OUT" "$TMP/fv_out.txt"
}
# fv_top: the top line of the kept argument file, or "none".
fv_top() { sed -n 's/^top //p' "$TMP/fv_args.txt" | grep . || echo none; }
AI0_REL="src/hdl/ai/v_src/peripheral/t_wai0"
AI0_MKREL="ip_projects/ai/peripheral/t_wai0/Makefile"
COMMON_REL='src/hdl/ai/{v_src,vhd_src}/peripheral/common/'
# CR-22009 (2): a plain HDL_TOP of another module is given to the tool.
ai0_top 'HDL_TOP := t_core'
echo conf > "$TMP/fv_mode"
fv_run "wrapper: t_wai0 with HDL_TOP := t_core (stand-in tool) (review CR-22009)" ok
expect_eq "  the tool gets top t_core and the design file, the wrapper is written (review CR-22009)" \
    "t_core|1|1" \
    "$(fv_top)|$(count_line "$TMP/fv_args.txt" "file $AI0/t_wai0.sv")|$(count_line "$TMP/fv_out.txt" "[INFO] Wrapper written: $AI0_REL/t_wai0_wrapper.v (top t_core). make ip writes it new at every run: a hand edit is lost.")"
AI0S="$(cksum < "$AI0_W")"
# CR-22004: with HDL_TOP := t_wai0_wrapper the top comes from the
# generated wrapper; without one the tool chooses it.
ai0_top 'HDL_TOP := t_wai0_wrapper'
fv_run "wrapper: t_wai0 with HDL_TOP := t_wai0_wrapper and its generated wrapper (review CR-22004)" ok
expect_eq "  the tool gets the top that the wrapper names, the wrapper is unchanged (review CR-22004)" \
    "t_core|$AI0S|1" \
    "$(fv_top)|$(cksum < "$AI0_W")|$(count_line "$TMP/fv_out.txt" "[INFO] Wrapper unchanged: $AI0_REL/t_wai0_wrapper.v (top t_core).")"
mv "$AI0_W" "$TMP/fv_wrapper.v"
fv_run "wrapper: t_wai0 with HDL_TOP := t_wai0_wrapper and no wrapper (review CR-22004)" ok
expect_eq "  the tool gets no top and chooses it (review CR-22004)" "none|1" \
    "$(fv_top)|$(grep -c 'Wrapper written: ' "$TMP/fv_out.txt")"
sed 's|^//     t_core$|//     9top|' "$TMP/fv_wrapper.v" > "$AI0_W"
fv_run "wrapper: t_wai0 with HDL_TOP := t_wai0_wrapper and a generated wrapper without a readable top (review CR-22004)" fail
expect_eq "  the run says to remove it, the tool is not run (review CR-22004)" "1|no" \
    "$(count_line "$TMP/fv_out.txt" "[ERROR] No wrapper was made: $AI0_REL/t_wai0_wrapper.v names no top that make ip can read (its Dependencies line): remove it, and make ip finds the top.")|$([[ -e "$TMP/fv_args.txt" ]] && echo yes || echo no)"
cp "$TMP/fv_wrapper.v" "$AI0_W"
# CR-22013: the texts that make ip words for its settings are texts of
# hdl_top_info.tcl.
for v in TOOL_NO_TOP TOOL_GIVE_TOP TOOL_GIVE_DEPS; do
    p="$(sed -n "s/^$v=\"\\(.*\\)\"\$/\\1/p" "$IPW")"
    expect_eq "ip_wrapper.sh: $v is a text of hdl_top_info.tcl (review CR-22013)" "yes" \
        "$([[ -n "$p" ]] && grep -qF -- "$p" "$HTI" && echo yes || echo no)"
done
# tcl_reason <words>: the first reason of hdl_top_info.tcl that holds them.
tcl_reason() { sed -n 's/^[[:space:]]*hti::not_written "\(.*\)"$/\1/p' "$HTI" | grep -F -- "$1" | sed -n 1p; }
R_NOTOP="$(tcl_reason 'TOP names no module')"
R_CAND="$(tcl_reason 'top candidates among' | sed 's/^\[llength \$tops\] /2 /')"
R_NONE="$(tcl_reason 'no top candidate')"
R_ELAB="$(tcl_reason 'the elaboration of the top failed')"
expect_eq "fixture: the four reasons are texts of hdl_top_info.tcl (review CR-22013)" "yes yes yes yes" \
    "$(for r in "$R_NOTOP" "$R_CAND" "$R_NONE" "$R_ELAB"; do [[ -n "$r" ]] && printf 'yes ' || printf 'no '; done | sed 's/ $//')"
echo reason > "$TMP/fv_mode"
# fv_reason <label> <reason> <expected line without the log reference>
fv_reason() {
    printf '%s\n' "$2" > "$TMP/fv_reason"
    fv_run "wrapper: t_wai0, the tool says: $1 (review CR-22009, CR-22013)" fail
    expect_eq "  the advice is worded for make ip, the log named (review CR-22009, CR-22013)" "$3. Log of the run: " \
        "$(grep -F '[ERROR] No wrapper was made: ' "$TMP/fv_out.txt" | sed 's|local/logs/vivado/wrapper_t_wai0_[0-9_]*\.log\.$||')"
}
ai0_top 'HDL_TOP := t_core'
fv_reason "HDL_TOP names no module" "$R_NOTOP" \
    "[ERROR] No wrapper was made: HDL_TOP := t_core names no module or entity of the design files in $AI0_REL/ (the other language directory and $COMMON_REL do not count): set HDL_TOP := <module> in $AI0_MKREL"
fv_reason "the elaboration failed, HDL_TOP a module" "$R_ELAB" \
    "[ERROR] No wrapper was made: the elaboration of the top failed (a module of another place missing: make ip reads the sources of the IP and of $COMMON_REL only; another top: set HDL_TOP := <module> in $AI0_MKREL); see the log of the run"
ai0_top 'HDL_TOP := t_wai0_wrapper'
fv_reason "the top of the wrapper names no module" "$R_NOTOP" \
    "[ERROR] No wrapper was made: the generated wrapper $AI0_REL/t_wai0_wrapper.v names the top t_core, which is no module or entity of the design files in $AI0_REL/ (the other language directory and $COMMON_REL do not count): remove that wrapper, and make ip finds the top"
fv_reason "the elaboration failed, the top from the wrapper" "$R_ELAB" \
    "[ERROR] No wrapper was made: the elaboration of the top failed (a module of another place missing: make ip reads the sources of the IP and of $COMMON_REL only; another top: remove the generated wrapper $AI0_REL/t_wai0_wrapper.v, which names the top, and make ip finds the top); see the log of the run"
expect_eq "  the wrapper made before stays (review CR-22004)" "$AI0S" "$(cksum < "$AI0_W")"
rm -f "$AI0_W"
fv_reason "several top candidates, no wrapper" "$R_CAND" \
    "[ERROR] No wrapper was made: 2 top candidates among the files of the run: set HDL_TOP := <module> in $AI0_MKREL for one run of make ip (the wrapper then names the top), then set HDL_TOP := t_wai0_wrapper again"
fv_reason "no top candidate, no wrapper" "$R_NONE" \
    "[ERROR] No wrapper was made: no top candidate among the files of the run: set HDL_TOP := <module> in $AI0_MKREL for one run of make ip (the wrapper then names the top), then set HDL_TOP := t_wai0_wrapper again"
expect_eq "  without a wrapper no advice says to put one back (review CR-22101)" 0 \
    "$(grep -c 'put back' "$TMP/fv_out.txt")"
# CR-22007, CR-22106: a relative RTL_VIVADO_LOG_DIR is relative to the
# workspace root (the directory in which make runs, also with make -C);
# the log stays there.
ai0_top 'HDL_TOP := t_core'
printf '%s\n' "$R_NOTOP" > "$TMP/fv_reason"
fv_run "wrapper: t_wai0 with a relative RTL_VIVADO_LOG_DIR (review CR-22007)" fail RTL_VIVADO_LOG_DIR=wr_rel_logs
FV_LOG="$(cat "$TMP/fv_log.txt")"
expect_eq "  the tool gets an absolute log path there, the log stays, the run names it (review CR-22007)" \
    "yes|yes|1" \
    "$([[ "$FV_LOG" == "$WR/wr_rel_logs/wrapper_t_wai0_"*.log ]] && echo yes || echo no)|$([[ -f "$FV_LOG" ]] && echo yes || echo no)|$(grep -c "Log of the run: wr_rel_logs/wrapper_t_wai0_[0-9_]*\\.log\\.\$" "$TMP/fv_out.txt")"
rm -rf "$WR/wr_rel_logs"
# SR-22001: the IP's directory swapped for a symbolic link while the
# tool runs: no temporary file is made there (make_wrapper.sh does not
# run), no wrapper is written.
echo "swap $AI0" > "$TMP/fv_mode"
fv_run "wrapper: t_wai0 with its directory swapped for a symbolic link during the tool run: the run fails (review SR-22001)" fail
expect_eq "  the run says so; make_wrapper.sh did not run; the target holds its include/ and design file only (review SR-22001)" \
    "1|no|include t_wai0.sv" \
    "$(count_line "$TMP/fv_out.txt" "[ERROR] No wrapper was made: $AI0_REL/ is no longer the directory of the wrapper (a symbolic link on the way since the start of the run).")|$([[ -e "$TMP/wr_hdr_called" ]] && echo yes || echo no)|$(ls -A "$TMP/fv_swapped" | tr '\n' ' ' | sed 's/ $//')"
rm -f "$AI0"
mv "$TMP/fv_swapped" "$AI0"
cp -p "$TMP/fv_run_vivado.sh" "$RV"
cp -p "$WR/common/scripts/rtl_header.real.sh" "$RH"
rm -f "$WR/common/scripts/rtl_header.real.sh"
cp "$TMP/wr_ai0_mk" "$AI0_MK"

# Review CR-22005: a private IP whose name cannot name encrypted results
# (a reserved name of the tree, in any letter case) needs ENC.
WRB="$(wr_all)"
expect_fail "wrapper: make ip NAME=Include (private) without ENC: refused before any change (review CR-22005)" \
    '^\[ERROR\] The IP name Include cannot name encrypted results \(a letter, then letters, digits, _; no reserved name of the tree\), so it is no default for ENC_IPS: give ENC="bus/<name>" with the name of the results of make encryption; nothing was changed\.$' \
    mk_in "$WR" ip NAME=Include CATEGORY=bus
expect_eq "  nothing changed (review CR-22005)" "$WRB" "$(wr_all)"
expect_ok "wrapper: make ip NAME=Include with ENC=bus/t_inc (review CR-22005)" mk_in "$WR" ip NAME=Include CATEGORY=bus ENC=bus/t_inc
expect_eq "  ENC_IPS := bus/t_inc, the hint names the results t_inc (review CR-22005)" \
    "ENC_IPS := bus/t_inc|[INFO]   make encryption FILE=src/hdl/private/<v_src|vhd_src>/bus/<source directory> [NAME=t_inc]" \
    "$(enc_line "$WR/ip_projects/private/bus/Include/Makefile")|$(grep -F '[INFO]   make encryption ' "$OUT")"
cp "$WR/ip_projects/private/bus/Include/Makefile" "$TMP/wr_inc_mk"
grep -v '^ENC_IPS' "$TMP/wr_inc_mk" > "$WR/ip_projects/private/bus/Include/Makefile"
WRB="$(wr_all)"
expect_fail "wrapper: the project Include without ENC_IPS: refused before any change (review CR-22005)" \
    "^\\[ERROR\\] ip_projects/private/bus/Include/Makefile names no ENC_IPS, and the IP name Include cannot name encrypted results \\(a letter, then letters, digits, _; no reserved name of the tree\\): add the line 'ENC_IPS := bus/<name>' with the name of the results of make encryption; nothing was changed\\.\$" \
    mk_in "$WR" ip NAME=Include CATEGORY=bus
expect_eq "  nothing changed (review CR-22005)" "$WRB" "$(wr_all)"
cp "$TMP/wr_inc_mk" "$WR/ip_projects/private/bus/Include/Makefile"

# ============================================================
# Linked Worktree: Private HDL in the Main Checkout (part P: P2, P3, J2, J3)
# ============================================================
# A scratch main checkout (git init, one commit of a workspace copy)
# and a linked worktree of it (git worktree add), both below the
# temporary directory; their private trees hold fake files only.
# make ip KIND=private in the worktree creates the HDL directories
# below the main checkout's src/hdl/private/ and the project and the
# drivers in the worktree, nothing below the worktree's own
# src/hdl/private/. An existing entry of that name below the main
# checkout's private tree (directory, file or link) is reported and
# left untouched, as in the main checkout; the other language
# directory and the project are created (J3 as corrected). A failing
# run removes only what it made (rollback). KIND=ai and KIND=import
# behave as in the main checkout, and the main checkout keeps
# today's behaviour.

unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_NAMESPACE GIT_CEILING_DIRECTORIES \
      GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
GM="$TMP/wt_main"
GW="$TMP/wt_work"
m5_ws "$GM" yes
expect_ok "fixture: scratch main checkout with one commit (J3)" \
    eval 'tg -C "$GM" init -q && tg -C "$GM" add -A && tg -C "$GM" commit -qm "chore: scratch workspace"'
expect_ok "fixture: linked worktree of the scratch main checkout (J3)" \
    tg -C "$GM" worktree add -q -b develop/develop_20260101 "$GW"
mkdir -p "$GW/local"
write_env "$GW"
GM_P="$(cd "$GM" && pwd -P)"
GW_P="$(cd "$GW" && pwd -P)"
expect_eq "fixture: the worktree's common git directory is the main checkout's (J3)" "$GM_P/.git" \
    "$(cd "$GW" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
# Guard: every run below must resolve to the scratch main checkout
# inside this test's temporary directory; stop before any make run
# otherwise.
TMP_PHYS="$(cd "$TMP" && pwd -P)"
case "$GM_P|$GW_P" in
    "$TMP_PHYS"/*"|$TMP_PHYS"/*) ;;
    *) echo "[FAIL] fixture guard: the scratch checkouts are not below the temporary directory; stopped"; exit 1 ;;
esac
if [[ "$(cd "$GW" && cd "$(git rev-parse --git-common-dir)" && pwd -P)" != "$GM_P/.git" ||
    "$(cd "$GM" && cd "$(git rev-parse --show-toplevel)" && pwd -P)" != "$GM_P" ]]; then
    echo "[FAIL] fixture guard: the worktree does not belong to the scratch main checkout; stopped"
    exit 1
fi
expect_eq "fixture: neither checkout has src/hdl/private/ yet (R1)" "" \
    "$(ls -d "$GM/src/hdl/private" "$GW/src/hdl/private" 2>/dev/null)"

# wt_files <dir>: every path (directories and links too) below
# <dir>, its .git excluded.
wt_files() { (cd "$1" && find . -path ./.git -prune -o -print | LC_ALL=C sort); }
# wt_sum <dir>: wt_files and the checksum of every file.
wt_sum() { wt_files "$1"; (cd "$1" && find . -path ./.git -prune -o -type f -exec cksum {} + | LC_ALL=C sort); }
# wt_added <earlier wt_files> <dir>: paths added below <dir> since.
wt_added() {
    printf '%s\n' "$1" > "$TMP/wt_before.txt"
    wt_files "$2" > "$TMP/wt_now.txt"
    LC_ALL=C comm -13 "$TMP/wt_before.txt" "$TMP/wt_now.txt"
}
# wt_no_private: nothing below the worktree's own src/hdl/private/.
wt_no_private() { (cd "$GW" && find src/hdl/private -mindepth 1 2>/dev/null); }
# wt_links: symbolic links in the worktree (its .git excluded).
wt_links() { (cd "$GW" && find . -path ./.git -prune -o -type l -print); }
# names_main_place <output file> <path below the workspace>: a line of
# the output names the HDL place with the main checkout's root.
names_main_place() {
    if grep -F -- "$2" "$1" | grep -qF -e "$GM_P" -e "$GM"; then echo yes; else echo no; fi
}

# P3, J3: KIND=private in the worktree.
GMF="$(wt_files "$GM")"
GWF="$(wt_files "$GW")"
expect_ok "worktree: make ip NAME=t_wp CATEGORY=peripheral KIND=private (P3, J3)" \
    mk_in "$GW" ip NAME=t_wp CATEGORY=peripheral KIND=private
cp "$OUT" "$TMP/wt_out_private.txt"
expect_eq "  the HDL directories (with their .gitkeep) are created below the main checkout's src/hdl/private/, nothing else in the main checkout (P3, J3)" \
    "$(lines ./src/hdl/private ./src/hdl/private/v_src ./src/hdl/private/v_src/peripheral \
        ./src/hdl/private/v_src/peripheral/t_wp ./src/hdl/private/v_src/peripheral/t_wp/include \
        ./src/hdl/private/v_src/peripheral/t_wp/include/.gitkeep ./src/hdl/private/vhd_src \
        ./src/hdl/private/vhd_src/peripheral ./src/hdl/private/vhd_src/peripheral/t_wp \
        ./src/hdl/private/vhd_src/peripheral/t_wp/.gitkeep)" "$(wt_added "$GMF" "$GM")"
expect_eq "  they are directories, not links (P3, J3)" "yes yes" \
    "$(is_dir "$GM/src/hdl/private/v_src/peripheral/t_wp/include") $(is_dir "$GM/src/hdl/private/vhd_src/peripheral/t_wp")"
expect_eq "  nothing below the worktree's own src/hdl/private/ (J3)" "" "$(wt_no_private)"
expect_eq "  no src/hdl/private/ in the worktree at all (J3)" "" "$(ls -d "$GW/src/hdl/private" 2>/dev/null)"
expect_eq "  the project and the drivers are created in the worktree, nothing else (P3, J3)" "" \
    "$(wt_added "$GWF" "$GW" | grep -vE '^\./(ip_projects/private(/peripheral(/t_wp(/.*)?)?)?|src/fw/private(/peripheral(/t_wp(/.*)?)?)?)$')"
expect_eq "  project file list matches the template (J3)" "$(expected_list ip_project "$GW")" \
    "$(file_list "$GW/ip_projects/private/peripheral/t_wp")"
expect_eq "  src/fw/private/peripheral/t_wp holds only common/.gitkeep and standalone/.gitkeep (J3)" \
    "$FW_NEW" "$(fw_entries "$GW" private/peripheral/t_wp)"
check_hdl_vars "worktree KIND=private" "$GW/ip_projects/private/peripheral/t_wp/Makefile" t_wp private peripheral
check_notice "worktree KIND=private" "$TMP/wt_out_private.txt" private peripheral t_wp
expect_eq "  the output names the HDL place in the main checkout (J3)" "yes yes" \
    "$(names_main_place "$TMP/wt_out_private.txt" src/hdl/private/v_src/peripheral/t_wp) $(names_main_place "$TMP/wt_out_private.txt" src/hdl/private/vhd_src/peripheral/t_wp)"
expect_eq "  no symbolic link in the worktree (J3)" "" "$(wt_links)"
expect_eq "  no created file of the worktree holds the main checkout's path (J6)" "" \
    "$(grep -rlF -e "$GM_P" -e "$GM" "$GW/ip_projects/private/peripheral/t_wp" "$GW/src/fw/private/peripheral/t_wp")"

# The default kind is private: the same in the worktree.
GMF="$(wt_files "$GM")"
GWF="$(wt_files "$GW")"
expect_ok "worktree: make ip NAME=t_wd CATEGORY=cpu (KIND default private) (P3, J3)" \
    mk_in "$GW" ip NAME=t_wd CATEGORY=cpu
expect_eq "  the HDL directories are created below the main checkout's private tree (P3, J3)" \
    "$(lines ./src/hdl/private/v_src/cpu ./src/hdl/private/v_src/cpu/t_wd ./src/hdl/private/v_src/cpu/t_wd/include \
        ./src/hdl/private/v_src/cpu/t_wd/include/.gitkeep ./src/hdl/private/vhd_src/cpu \
        ./src/hdl/private/vhd_src/cpu/t_wd ./src/hdl/private/vhd_src/cpu/t_wd/.gitkeep)" "$(wt_added "$GMF" "$GM")"
expect_eq "  nothing below the worktree's own src/hdl/private/ (J3)" "" "$(wt_no_private)"
expect_file "  the project is in the worktree (P3, J3)" "$GW/ip_projects/private/cpu/t_wd/Makefile"

# J3, part C: the shared project NAME=common of the kind private.
GMF="$(wt_files "$GM")"
GWF="$(wt_files "$GW")"
expect_ok "worktree: make ip NAME=common CATEGORY=bus KIND=private (J3, C3)" \
    mk_in "$GW" ip NAME=common CATEGORY=bus KIND=private
cp "$OUT" "$TMP/wt_out_common.txt"
expect_eq "  the shared HDL directories are created below the main checkout's private tree (J3, C1)" \
    "$(lines ./src/hdl/private/v_src/bus ./src/hdl/private/v_src/bus/common ./src/hdl/private/v_src/bus/common/include \
        ./src/hdl/private/v_src/bus/common/include/.gitkeep ./src/hdl/private/vhd_src/bus \
        ./src/hdl/private/vhd_src/bus/common ./src/hdl/private/vhd_src/bus/common/.gitkeep)" "$(wt_added "$GMF" "$GM")"
expect_eq "  only the shared project in the worktree, no src/fw/ (J3, C3)" "" \
    "$(wt_added "$GWF" "$GW" | grep -vE '^\./ip_projects/private/bus(/common(/.*)?)?$')"
expect_file "  ip_projects/private/bus/common/Makefile (J3, C3)" "$GW/ip_projects/private/bus/common/Makefile"
expect_eq "  nothing below the worktree's own src/hdl/private/ (J3)" "" "$(wt_no_private)"
expect_eq "  the output names the shared HDL place in the main checkout (J3)" yes \
    "$(names_main_place "$TMP/wt_out_common.txt" src/hdl/private/v_src/bus/common)"

# J3 (as corrected by the Lead, 2026-12-13): an entry of the name below
# the main checkout's private tree behaves in the worktree as in the
# main checkout today: make ip reports that it exists, leaves it
# untouched (nothing in it created, changed or deleted), creates the
# other language directory below the main checkout's private tree and
# the project (and drivers) in the worktree. Entries: an empty
# directory (v_src or vhd_src), a directory with a file, a regular
# file, a link to a directory, a dangling link; also for NAME=common.
mkdir -p "$GM/src/hdl/private/v_src/mem/t_wx1" "$GM/src/hdl/private/vhd_src/mem/t_wx2" \
    "$GM/src/hdl/private/v_src/mem/t_wx3" "$GM/src/hdl/private/v_src/mem/common" "$TMP/wt_target"
echo "fake fixture text" > "$GM/src/hdl/private/v_src/mem/t_wx3/x.sv"
echo "fake fixture text" > "$GM/src/hdl/private/v_src/mem/t_wx4"
ln -s "$TMP/wt_target" "$GM/src/hdl/private/vhd_src/mem/t_wx5"
ln -s "$TMP/wt_none" "$GM/src/hdl/private/v_src/mem/t_wx6"
# names_main_exist <output file> <path below the workspace>: an [INFO]
# line reports the entry as existing and left untouched and names it
# with the main checkout's root.
names_main_exist() {
    if grep -E '^\[INFO\] .*exists.*left untouched' "$1" | grep -F -- "$2" | grep -qF -e "$GM_P/" -e "$GM/"; then
        echo yes
    else
        echo no
    fi
}
# entry_state <path>: the type, link target and content of one entry.
entry_state() {
    if [[ -L "$1" ]]; then
        echo "link $(readlink "$1")"
    elif [[ -d "$1" ]]; then
        echo dir
        wt_sum "$1"
    elif [[ -f "$1" ]]; then
        echo "file $(cksum < "$1")"
    else
        echo none
    fi
}
for cs in "t_wx1:v_src:an empty v_src directory" "t_wx2:vhd_src:an empty vhd_src directory" \
    "t_wx3:v_src:a v_src directory with a file" "t_wx4:v_src:a regular file" \
    "t_wx5:vhd_src:a link to a directory" "t_wx6:v_src:a dangling link" "common:v_src:an empty v_src/mem/common directory"; do
    n="${cs%%:*}"; rest="${cs#*:}"; lang="${rest%%:*}"; why="${rest#*:}"
    if [[ "$lang" == v_src ]]; then other=vhd_src; else other=v_src; fi
    ex="$GM/src/hdl/private/$lang/mem/$n"
    EXS="$(entry_state "$ex")"
    GMS="$(wt_sum "$GM")"
    GWF="$(wt_files "$GW")"
    expect_ok "worktree: make ip NAME=$n CATEGORY=mem KIND=private with $why of the name below the main checkout's private tree (J3)" \
        mk_in "$GW" ip NAME="$n" CATEGORY=mem KIND=private
    cp "$OUT" "$TMP/wt_out_exist.txt"
    expect_eq "  the existing entry is left untouched (J3)" "$EXS" "$(entry_state "$ex")"
    expect_eq "  the output reports it as existing, left untouched, below the main checkout (J3)" yes \
        "$(names_main_exist "$TMP/wt_out_exist.txt" "src/hdl/private/$lang/mem/$n")"
    expect_eq "  nothing else changed in the main checkout, only src/hdl/private/$other/mem/$n added (J3)" \
        "$(printf '%s\n' "$GMS" | grep -vE "/src/hdl/private/$other/mem/$n(/|\$)")" \
        "$(wt_sum "$GM" | grep -vE "/src/hdl/private/$other/mem/$n(/|\$)")"
    expect_eq "  src/hdl/private/$other/mem/$n is a directory of the main checkout (J3)" yes \
        "$(is_dir "$GM/src/hdl/private/$other/mem/$n")"
    if [[ "$n" == common ]]; then
        expect_eq "  only the shared project in the worktree (J3, C3)" "" \
            "$(wt_added "$GWF" "$GW" | grep -vE '^\./ip_projects/private(/mem(/common(/.*)?)?)?$')"
    else
        expect_eq "  only the project and the drivers in the worktree (J3)" "" \
            "$(wt_added "$GWF" "$GW" | grep -vE "^\./(ip_projects/private(/mem(/$n(/.*)?)?)?|src/fw/private(/mem(/$n(/.*)?)?)?)\$")"
        expect_file "  the project is in the worktree (J3)" "$GW/ip_projects/private/mem/$n/Makefile"
    fi
    expect_eq "  nothing below the worktree's own src/hdl/private/ (J3)" "" "$(wt_no_private)"
done
expect_eq "  the link targets are untouched (J3)" "no|" \
    "$([[ -e "$TMP/wt_none" || -L "$TMP/wt_none" ]] && echo yes || echo no)|$(ls -A "$TMP/wt_target")"

# CR-3002: a run in the worktree that fails after it made HDL
# directories below the main checkout's private tree removes there
# only what it made. A mkdir shim lets the first directory of
# src/fw/private/cpu/<ip> fail; with "drop" it first drops a fake file
# into the HDL directory made last (as a concurrent run would).
# wt_rollback_shim <ip> <drop|nodrop>
wt_rollback_shim() {
    local n="$1" drop="$2"
    rm -f "$TMP/wrb_state_$n" "$TMP/wrb_drop_$n"
    mkdir -p "$TMP/shim_wrb_$n"
    cat >"$TMP/shim_wrb_$n/mkdir" <<EOF
#!/bin/sh
for a in "\$@"; do last="\$a"; done
case "\$last" in
    *src/hdl/private/v_src/cpu/$n|*src/hdl/private/v_src/cpu/$n/*|*src/hdl/private/vhd_src/cpu/$n|*src/hdl/private/vhd_src/cpu/$n/*)
        "$REAL_MKDIR" "\$@" || exit \$?
        echo "\$last" >>"$TMP/wrb_state_$n"
        exit 0 ;;
    *src/fw/private/cpu/$n|*src/fw/private/cpu/$n/*)
        if [ "$drop" = drop ]; then
            d="\$(sed -n '\$p' "$TMP/wrb_state_$n" 2>/dev/null)"
            [ -n "\$d" ] || exit 1
            echo "dummy fixture text" >"\$d/late.txt" || exit 1
            echo "\$d/late.txt" >"$TMP/wrb_drop_$n"
        fi
        echo "mkdir shim: failing on \$last" >&2
        exit 1 ;;
esac
exec "$REAL_MKDIR" "\$@"
EOF
    chmod +x "$TMP/shim_wrb_$n/mkdir"
}
wt_rollback_shim t_wrb drop
GMF="$(wt_files "$GM")"
GMS="$(wt_sum "$GM")"
GWS="$(wt_sum "$GW")"
expect_fail "worktree: make ip KIND=private fails after it made HDL directories in the main checkout (CR-3002)" \
    "Cannot create source directory" env PATH="$TMP/shim_wrb_t_wrb:$PATH" \
    make -C "$GW" --no-print-directory ip NAME=t_wrb CATEGORY=cpu KIND=private
cp "$OUT" "$TMP/wrb_out.txt"
expect_ok "fixture: the run made HDL directories in the main checkout" test -s "$TMP/wrb_state_t_wrb"
expect_ok "fixture: the shim dropped a file into a directory the run made there" test -s "$TMP/wrb_drop_t_wrb"
WRB_DROP="$(cat "$TMP/wrb_drop_t_wrb" 2>/dev/null)"
expect_ok "  the dropped file survives (CR-3002)" test -f "$WRB_DROP"
WRB_REL="./${WRB_DROP#"$GM_P"/}"
# The directories from the dropped file up to the first one that
# existed before the run.
WRB_KEEP=""
d="$(dirname "$WRB_REL")"
while [[ "$d" == ./src/* ]] && ! printf '%s\n' "$GMF" | grep -qxF -- "$d"; do
    WRB_KEEP="$WRB_KEEP $d"
    d="$(dirname "$d")"
done
# shellcheck disable=SC2086
expect_eq "  the main checkout holds what it held before, plus the dropped file and its directories (CR-3002)" \
    "$({ printf '%s\n' "$GMF"; printf '%s\n' $WRB_KEEP "$WRB_REL"; } | LC_ALL=C sort)" "$(wt_files "$GM")"
WRB_AFTER="$(wt_sum "$GM" | grep -vF -e "$WRB_REL")"
for d in $WRB_KEEP; do
    WRB_AFTER="$(printf '%s\n' "$WRB_AFTER" | grep -vxF -- "$d")"
done
expect_eq "  no file that existed before changed in the main checkout (CR-3002)" "$GMS" "$WRB_AFTER"
missing=""
for d in $WRB_KEEP; do
    grep -qxF "[WARNING] Source directory not removed (not empty): $GM_P/${d#./}/" "$TMP/wrb_out.txt" ||
        missing="$missing $d"
done
expect_eq "  every directory left is named in a warning with the main checkout's path (CR-3002)" "" "$missing"
expect_eq "  nothing below the worktree's own src/hdl/private/ (CR-3002)" "" "$(wt_no_private)"
expect_eq "  the worktree is unchanged: no project and no drivers left (CR-3002)" "$GWS" "$(wt_sum "$GW")"

# CR-3002: an existing v_src directory of the name stays unchanged
# after the rollback; the vhd_src directory the run made is removed.
mkdir -p "$GM/src/hdl/private/v_src/cpu/t_wrb2"
echo "fake fixture text" >"$GM/src/hdl/private/v_src/cpu/t_wrb2/keep.sv"
wt_rollback_shim t_wrb2 nodrop
GMS="$(wt_sum "$GM")"
GWS="$(wt_sum "$GW")"
expect_fail "worktree: make ip KIND=private with an existing v_src directory of the name fails later (CR-3002)" \
    "Cannot create source directory" env PATH="$TMP/shim_wrb_t_wrb2:$PATH" \
    make -C "$GW" --no-print-directory ip NAME=t_wrb2 CATEGORY=cpu KIND=private
expect_eq "fixture: the run made src/hdl/private/vhd_src/cpu/t_wrb2 in the main checkout" \
    "$GM_P/src/hdl/private/vhd_src/cpu/t_wrb2" "$(sed -n 1p "$TMP/wrb_state_t_wrb2" 2>/dev/null)"
expect_eq "  the main checkout is unchanged: the existing directory untouched, the run's directory removed (CR-3002)" \
    "$GMS" "$(wt_sum "$GM")"
expect_eq "  nothing below the worktree's own src/hdl/private/ (CR-3002)" "" "$(wt_no_private)"
expect_eq "  the worktree is unchanged (CR-3002)" "$GWS" "$(wt_sum "$GW")"

# CR-3003: in a linked worktree make ip KIND=private refuses, before
# anything is created, when an existing path component from the main
# checkout's root down to an HDL directory to be made is a symbolic
# link: nothing may be written outside the main checkout. A second
# scratch pair (main checkout and worktree) keeps the first one
# clean. In the main checkout and outside git the link is followed as
# today (J2).
GM3="$TMP/wt3_main"
GW3="$TMP/wt3_work"
m5_ws "$GM3" yes
expect_ok "fixture: second scratch main checkout with a linked worktree (CR-3003)" \
    eval 'tg -C "$GM3" init -q && tg -C "$GM3" add -A && tg -C "$GM3" commit -qm "chore: scratch workspace" &&
        tg -C "$GM3" worktree add -q -b develop/develop_20260102 "$GW3"'
mkdir -p "$GW3/local"
write_env "$GW3"
GM3_P="$(cd "$GM3" && pwd -P)"
expect_eq "fixture: the second worktree belongs to the second scratch main checkout (CR-3003)" "$GM3_P/.git" \
    "$(cd "$GW3" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
case "$GM3_P" in
    "$TMP_PHYS"/*) ;;
    *) echo "[FAIL] fixture guard: the second scratch checkout is not below the temporary directory; stopped"; exit 1 ;;
esac
# link_case <n> <component below the main checkout root> <setup>: the
# component becomes a link to an empty directory outside the main
# checkout ($TMP/wt3_tgt_<n>); make ip NAME=t_wlk<n> in the worktree
# must be refused with nothing created anywhere.
link_case() {
    local n="$1" comp="$2" why="$3" tgt="$TMP/wt3_tgt_$1" gms gws
    mkdir -p "$tgt" "$(dirname "$GM3/$comp")"
    ln -s "$tgt" "$GM3/$comp"
    gms="$(wt_sum "$GM3")"
    gws="$(wt_sum "$GW3")"
    expect_fail "worktree: make ip KIND=private with $why refused (CR-3003)" "$(wt_link_pat "$comp")" \
        mk_in "$GW3" ip NAME="t_wlk$n" CATEGORY=cpu KIND=private
    expect_eq "  nothing created at the link target outside the main checkout (CR-3003)" "" "$(ls -A "$tgt")"
    expect_eq "  nothing changed in the main checkout (CR-3003)" "$gms" "$(wt_sum "$GM3")"
    expect_eq "  nothing changed in the worktree, no project (CR-3003)" "$gws" "$(wt_sum "$GW3")"
    expect_eq "  nothing below the worktree's own src/hdl/private/ (CR-3003)" "" \
        "$( (cd "$GW3" && find src/hdl/private -mindepth 1 2>/dev/null) )"
    rm -f "$GM3/$comp"
}
# wt_link_pat <component>: the refusal names the linked component.
wt_link_pat() {
    echo "^\\[ERROR\\] $GM3_P/$1/ of the main checkout is a symbolic link: in a linked worktree make ip creates no HDL directory through a symbolic link; nothing was created\\.\$"
}
link_case 1 src/hdl/private "src/hdl/private/ of the main checkout a symbolic link"
link_case 2 src/hdl/private/v_src "src/hdl/private/v_src of the main checkout a symbolic link"
mkdir -p "$GM3/src/hdl/private/v_src"
link_case 3 src/hdl/private/vhd_src/cpu \
    "src/hdl/private/vhd_src/cpu of the main checkout a symbolic link (the second HDL directory)"
mkdir -p "$TMP/wt3_hdl_parent"
mv "$GM3/src/hdl" "$TMP/wt3_hdl_parent/hdl"
GM3_HDL_SUM="$(wt_sum "$TMP/wt3_hdl_parent/hdl")"
ln -s "$TMP/wt3_hdl_parent/hdl" "$GM3/src/hdl"
GMS="$(wt_sum "$GM3")"
GWS="$(wt_sum "$GW3")"
expect_fail "worktree: make ip KIND=private with src/hdl of the main checkout a symbolic link refused (CR-3003)" \
    "$(wt_link_pat src/hdl)" mk_in "$GW3" ip NAME=t_wlk4 CATEGORY=cpu KIND=private
expect_eq "  nothing created at the link target outside the main checkout (CR-3003)" "$GM3_HDL_SUM" \
    "$(wt_sum "$TMP/wt3_hdl_parent/hdl")"
expect_eq "  nothing changed in the main checkout (CR-3003)" "$GMS" "$(wt_sum "$GM3")"
expect_eq "  nothing changed in the worktree, no project (CR-3003)" "$GWS" "$(wt_sum "$GW3")"
rm -f "$GM3/src/hdl"
mv "$TMP/wt3_hdl_parent/hdl" "$GM3/src/hdl"
# CR-3104: the same refusal for the category directory below a
# language directory, for a dangling link (its target is missing),
# and for src itself.
link_case 6 src/hdl/private/v_src/cpu \
    "src/hdl/private/v_src/cpu of the main checkout a symbolic link (the category directory, CR-3104)"
ln -s "$TMP/wt3_missing_7" "$GM3/src/hdl/private/v_src/cpu"
GMS="$(wt_sum "$GM3")"
GWS="$(wt_sum "$GW3")"
expect_fail "worktree: make ip KIND=private with src/hdl/private/v_src/cpu of the main checkout a dangling symbolic link refused (CR-3104)" \
    "$(wt_link_pat src/hdl/private/v_src/cpu)" mk_in "$GW3" ip NAME=t_wlk7 CATEGORY=cpu KIND=private
expect_eq "  the link target is still missing: nothing created there (CR-3104)" no \
    "$(if [[ -e "$TMP/wt3_missing_7" || -L "$TMP/wt3_missing_7" ]]; then echo yes; else echo no; fi)"
expect_eq "  nothing changed in the main checkout (CR-3104)" "$GMS" "$(wt_sum "$GM3")"
expect_eq "  nothing changed in the worktree, no project (CR-3104)" "$GWS" "$(wt_sum "$GW3")"
rm -f "$GM3/src/hdl/private/v_src/cpu"
mkdir -p "$TMP/wt3_src_parent"
mv "$GM3/src" "$TMP/wt3_src_parent/src"
GM3_SRC_SUM="$(wt_sum "$TMP/wt3_src_parent/src")"
ln -s "$TMP/wt3_src_parent/src" "$GM3/src"
GMS="$(wt_sum "$GM3")"
GWS="$(wt_sum "$GW3")"
expect_fail "worktree: make ip KIND=private with src of the main checkout a symbolic link refused (CR-3104)" \
    "$(wt_link_pat src)" mk_in "$GW3" ip NAME=t_wlk8 CATEGORY=cpu KIND=private
expect_eq "  nothing created at the link target outside the main checkout (CR-3104)" "$GM3_SRC_SUM" \
    "$(wt_sum "$TMP/wt3_src_parent/src")"
expect_eq "  nothing changed in the main checkout (CR-3104)" "$GMS" "$(wt_sum "$GM3")"
expect_eq "  nothing changed in the worktree, no project (CR-3104)" "$GWS" "$(wt_sum "$GW3")"
rm -f "$GM3/src"
mv "$TMP/wt3_src_parent/src" "$GM3/src"
# A link that is the leaf entry itself keeps the corrected J3: it is
# reported and left untouched.
mkdir -p "$TMP/wt3_tgt_leaf" "$GM3/src/hdl/private/v_src/cpu"
ln -s "$TMP/wt3_tgt_leaf" "$GM3/src/hdl/private/v_src/cpu/t_wlk5"
expect_ok "worktree: make ip KIND=private with the leaf entry a symbolic link: left untouched (J3, CR-3003)" \
    mk_in "$GW3" ip NAME=t_wlk5 CATEGORY=cpu KIND=private
expect_eq "  nothing created at the leaf link's target (J3, CR-3003)" "" "$(ls -A "$TMP/wt3_tgt_leaf")"
expect_eq "  the vhd_src directory is made in the main checkout (J3)" yes \
    "$(is_dir "$GM3/src/hdl/private/vhd_src/cpu/t_wlk5")"
# J2: the main checkout and a workspace outside git follow the link as
# today.
mkdir -p "$TMP/wt3_tgt_main"
rm -rf "$GM3/src/hdl/private/v_src"
ln -s "$TMP/wt3_tgt_main" "$GM3/src/hdl/private/v_src"
expect_ok "main checkout: make ip KIND=private with src/hdl/private/v_src a symbolic link as today (J2, CR-3003)" \
    mk_in "$GM3" ip NAME=t_wlm CATEGORY=cpu KIND=private
expect_eq "  the HDL directory is made through the link, as today (J2)" yes "$(is_dir "$TMP/wt3_tgt_main/cpu/t_wlm/include")"
rm -f "$GM3/src/hdl/private/v_src"
GC3="$TMP/wt3_copy"
m5_ws "$GC3" yes
mkdir -p "$TMP/wt3_tgt_copy" "$GC3/src/hdl/private"
ln -s "$TMP/wt3_tgt_copy" "$GC3/src/hdl/private/v_src"
expect_ok "workspace outside git: make ip KIND=private with src/hdl/private/v_src a symbolic link as today (J2, CR-3003)" \
    mk_in "$GC3" ip NAME=t_wlc CATEGORY=cpu KIND=private
expect_eq "  the HDL directory is made through the link, as today (J2)" yes "$(is_dir "$TMP/wt3_tgt_copy/cpu/t_wlc/include")"

# J3: KIND=ai and KIND=import in the worktree as in the main checkout:
# everything in the worktree, nothing in the main checkout.
for k in ai import; do
    GMS="$(wt_sum "$GM")"
    GWF="$(wt_files "$GW")"
    NP0="$(wt_no_private)"
    expect_ok "worktree: make ip NAME=t_w$k CATEGORY=peripheral KIND=$k (J3)" \
        mk_in "$GW" ip NAME="t_w$k" CATEGORY=peripheral KIND="$k"
    cp "$OUT" "$TMP/wt_out_$k.txt"
    expect_eq "  KIND=$k: nothing changed in the main checkout (J3)" "$GMS" "$(wt_sum "$GM")"
    expect_eq "  KIND=$k: the HDL directories, the project and the drivers in the worktree (J3)" "" \
        "$(wt_added "$GWF" "$GW" | grep -vE "^\./(ip_projects/$k(/peripheral(/t_w$k(/.*)?)?)?|src/fw/$k(/peripheral(/t_w$k(/.*)?)?)?|src/hdl/$k/(v_src|vhd_src)(/peripheral(/t_w$k(/.*)?)?)?)\$")"
    expect_eq "  KIND=$k: src/hdl/$k/{v_src,vhd_src}/peripheral/t_w$k are directories in the worktree (J3)" "yes yes" \
        "$(is_dir "$GW/src/hdl/$k/v_src/peripheral/t_w$k/include") $(is_dir "$GW/src/hdl/$k/vhd_src/peripheral/t_w$k")"
    check_notice "worktree KIND=$k" "$TMP/wt_out_$k.txt" "$k" peripheral "t_w$k"
    expect_eq "  KIND=$k: nothing added below the worktree's own src/hdl/private/ (J3)" "$NP0" "$(wt_no_private)"
done

# P1 with git redirected through the environment. The workspace
# Makefile never passes these variables to its recipes (Git
# Environment Isolation), so make ip KIND=private still puts the HDL
# directories into the real main checkout and nothing below the
# worktree's own src/hdl/private/ (with GIT_CEILING_DIRECTORIES the
# worktree must not be taken for a workspace outside git). Called
# directly with such a variable, create_project.sh stops on the
# refusal of private_root.sh and creates nothing anywhere.
i=0
for kv in "GIT_CEILING_DIRECTORIES=$GW_P" "GIT_CEILING_DIRECTORIES=$(dirname "$GW_P")" "GIT_DIR=$GM_P/.git" \
    "GIT_WORK_TREE=$GW_P"; do
    i=$((i + 1))
    v="${kv%%=*}"
    GMF="$(wt_files "$GM")"
    expect_ok "worktree: make ip KIND=private with $v set (case $i): the variable does not reach the scripts (P1, J3)" \
        env "$kv" make -C "$GW" --no-print-directory ip NAME="t_wenv$i" CATEGORY=cpu KIND=private
    expect_eq "  the HDL directories are created below the real main checkout's private tree (P1, J3)" \
        "$(lines "./src/hdl/private/v_src/cpu/t_wenv$i" "./src/hdl/private/v_src/cpu/t_wenv$i/include" \
            "./src/hdl/private/v_src/cpu/t_wenv$i/include/.gitkeep" "./src/hdl/private/vhd_src/cpu/t_wenv$i" \
            "./src/hdl/private/vhd_src/cpu/t_wenv$i/.gitkeep")" "$(wt_added "$GMF" "$GM")"
    expect_eq "  nothing below the worktree's own src/hdl/private/ (P1, J3)" "" "$(wt_no_private)"
    GMS="$(wt_sum "$GM")"
    GWS="$(wt_sum "$GW")"
    expect_fail "worktree: create_project.sh called directly with $v set refused (case $i; P1, J1, J3)" \
        'Cannot tell the working tree that holds src/hdl/private/' \
        env "$kv" "$GW/common/scripts/create_project.sh" ip "t_wdir$i" "" cpu private
    cp "$OUT" "$TMP/wt_out_env.txt"
    expect_grep "  the refusal of private_root.sh is shown (P1, J1)" "^\[ERROR\] $v is set" "$TMP/wt_out_env.txt"
    expect_eq "  nothing changed in the main checkout (P1, J3)" "$GMS" "$(wt_sum "$GM")"
    expect_eq "  nothing changed in the worktree (P1, J3)" "$GWS" "$(wt_sum "$GW")"
done

# J2: in the main checkout (a git repository) make ip keeps today's
# behaviour: the HDL directories in its own src/hdl/private/, an
# existing one left untouched and reported.
GMF="$(wt_files "$GM")"
GWS="$(wt_sum "$GW")"
expect_ok "main checkout: make ip NAME=t_wm CATEGORY=bus KIND=private (J2)" mk_in "$GM" ip NAME=t_wm CATEGORY=bus KIND=private
expect_eq "  the HDL directories, the project and the drivers in the main checkout (J2)" "" \
    "$(wt_added "$GMF" "$GM" | grep -vE '^\./(ip_projects/private(/bus(/t_wm(/.*)?)?)?|src/fw/private(/bus(/t_wm(/.*)?)?)?|src/hdl/private(/(v_src|vhd_src)(/bus(/t_wm(/.*)?)?)?)?)$')"
expect_eq "  the HDL directories are created (J2)" "yes yes" \
    "$(is_dir "$GM/src/hdl/private/v_src/bus/t_wm/include") $(is_dir "$GM/src/hdl/private/vhd_src/bus/t_wm")"
expect_eq "  nothing changed in the worktree (J2)" "$GWS" "$(wt_sum "$GW")"
VXB="$(wt_sum "$GM/src/hdl/private/v_src/mem/t_wx3")"
expect_ok "main checkout: make ip NAME=t_wx3 CATEGORY=mem with an existing v_src/mem/t_wx3 (J2, A2)" \
    mk_in "$GM" ip NAME=t_wx3 CATEGORY=mem
cp "$OUT" "$TMP/wt_out_main_exist.txt"
expect_eq "  the existing directory is untouched (J2, A2)" "$VXB" "$(wt_sum "$GM/src/hdl/private/v_src/mem/t_wx3")"
expect_grep "  and reported as today (J2, D1)" \
    '^\[INFO\] Source directory exists, left untouched: (.*/)?src/hdl/private/v_src/mem/t_wx3/$' \
    "$TMP/wt_out_main_exist.txt"

# W4, W5 (part S-3) in the worktree: make ip KIND=private takes the
# encrypted results and u_<name>_top.conf below src/hdl/enc/ of the
# main checkout and writes the wrapper into the worktree's project;
# nothing changes in the main checkout or below the worktree's
# src/hdl/private/ and src/hdl/enc/.
GMS="$(wt_sum "$GM")"
GWF="$(wt_files "$GW")"
expect_ok "worktree: make ip again for t_wp without encrypted files (W3, W4)" \
    mk_in "$GW" ip NAME=t_wp CATEGORY=peripheral KIND=private
cp "$OUT" "$TMP/wt_wrap_none.txt"
expect_eq "  the run names the source place of the main checkout (W4)" yes \
    "$(names_main_place "$TMP/wt_wrap_none.txt" src/hdl/private/v_src/peripheral/t_wp)"
expect_eq "  nothing changed in the main checkout or the worktree (W3, W4)" "$GMS|$GWF" "$(wt_sum "$GM")|$(wt_files "$GW")"
mkdir -p "$GM/src/hdl/enc/v_src/peripheral/t_wp"
echo "fake fixture text" > "$GM/src/hdl/enc/v_src/peripheral/t_wp/u_t_wp_001.sv"
cp "$CONF_FULL" "$GM/src/hdl/enc/v_src/peripheral/t_wp/u_t_wp_top.conf"
GMS="$(wt_sum "$GM")"
GWF="$(wt_files "$GW")"
expect_ok "worktree: make ip NAME=t_wp KIND=private STEP=wrapper with the results in the main checkout (W4, W5)" \
    mk_in "$GW" ip NAME=t_wp CATEGORY=peripheral KIND=private STEP=wrapper
expect_eq "  only the wrapper and its directories are added in the worktree (W5)" \
    "$(lines ./ip_projects/private/peripheral/t_wp/src/hdl/enc ./ip_projects/private/peripheral/t_wp/src/hdl/enc/v_src \
        ./ip_projects/private/peripheral/t_wp/src/hdl/enc/v_src/t_wp_wrapper.v)" "$(wt_added "$GWF" "$GW")"
expect_eq "  the main checkout is unchanged (W5)" "$GMS" "$(wt_sum "$GM")"
expect_eq "  nothing below the worktree's own src/hdl/private/ or src/hdl/enc/ (W5)" "" \
    "$(wt_no_private; ls -d "$GW/src/hdl/enc" 2>/dev/null)"
expect_eq "  the wrapper instantiates the top of the main checkout's u_t_wp_top.conf (W5)" 1 \
    "$(grep -c '^    dev_core #($' "$GW/ip_projects/private/peripheral/t_wp/src/hdl/enc/v_src/t_wp_wrapper.v")"

# ============================================================
# Top Wrapper of ai and import IPs with Vivado (part S-3: W4, W5)
# ============================================================
# The top information of an ai or import IP comes from its sources in
# place (common/tcl/hdl_top_info.tcl through run_vivado.sh). Vivado of
# the real machine configuration; only these three values are read.
# Each run takes about one minute.
VV_ENABLE=0
VV_ROOT=""
VV_VERSION=""
if [[ -f "$RTL_ROOT/local/env.sh" ]]; then
    VV_CFG="$( (source "$RTL_ROOT/local/env.sh" >/dev/null 2>&1
        printf '%s\n%s\n%s\n' "${ENABLE_VIVADO:-0}" "${VIVADO_ROOT:-}" "${VIVADO_VERSION:-}") )"
    VV_ENABLE="$(printf '%s\n' "$VV_CFG" | sed -n 1p)"
    VV_ROOT="$(printf '%s\n' "$VV_CFG" | sed -n 2p)"
    VV_VERSION="$(printf '%s\n' "$VV_CFG" | sed -n 3p)"
fi
if [[ "$VV_ENABLE" == 1 && "$VV_VERSION" == 2023.1 && -f "$VV_ROOT/settings64.sh" && -x "$VV_ROOT/bin/vivado" ]]; then
    WV="$TMP/ws_wrap_vivado"
    m5_ws "$WV" yes
    {
        printf 'export ENABLE_VIVADO=1\nexport VIVADO_ROOT=%q\nexport VIVADO_VERSION=%s\n' "$VV_ROOT" "$VV_VERSION"
        if [[ "$WVL_ENABLE" == 1 && -n "$WVL_BIN" ]] && command -v "$WVL_BIN" >/dev/null 2>&1; then
            printf 'export ENABLE_VERILATOR=1\nexport RTL_VERILATOR_BIN=%q\n' "$WVL_BIN"
        fi
    } >> "$WV/local/env.sh"
    VA="$WV/src/hdl/ai/v_src/peripheral/t_va"
    VC="$WV/src/hdl/ai/v_src/peripheral/common"
    mkdir -p "$VA/include" "$VC"
    # Fixture: a SystemVerilog top with a header of its include/, a
    # packed array port, and a module of its category's common/.
    cat > "$VA/include/t_va_defs.svh" <<'EOF'
`ifndef T_VA_DEFS_SVH
`define T_VA_DEFS_SVH
`define T_VA_INIT 8'h5a
`endif
EOF
    cat > "$VC/c_inc.sv" <<'EOF'
`timescale 1ns/1ps
`default_nettype none
module c_inc (
    input  wire logic [7:0] a_i,
    output logic      [7:0] y_o
);
    assign y_o = a_i + 8'd1;
endmodule
`default_nettype wire
EOF
    cat > "$VA/t_va.sv" <<'EOF'
`timescale 1ns/1ps
`include "t_va_defs.svh"
`default_nettype none
module t_va #(
    parameter int unsigned N    = 4,
    parameter logic [7:0]  INIT = `T_VA_INIT
) (
    input  wire logic         clk,
    input  wire logic         rstn,
    output logic [N-1:0][7:0] q_o,
    output logic [7:0]        v_o
);
    logic [7:0] nxt_v;
    c_inc u_c_inc (.a_i(v_o), .y_o(nxt_v));
    always_ff @(posedge clk)
        if (!rstn) v_o <= INIT;
        else       v_o <= nxt_v;
    for (genvar i = 0; i < N; i++) begin : g_q
        assign q_o[i] = v_o + 8'(i);
    end
endmodule
`default_nettype wire
EOF
    VA_W="$VA/t_va_wrapper.v"
    VA_MK="$WV/ip_projects/ai/peripheral/t_va/Makefile"
    mkdir -p "$TMP/wv_tmpdir"
    VSB="$(tree_checksum "$VA"; tree_checksum "$VC")"
    WV_TOP="$(ls -A "$WV" | grep -v -x -e ip_projects -e local)"
    expect_ok "vivado: make ip NAME=t_va KIND=ai with its sources in place (W4, W5)" \
        env TMPDIR="$TMP/wv_tmpdir" make -C "$WV" --no-print-directory ip NAME=t_va CATEGORY=peripheral KIND=ai
    cp "$OUT" "$TMP/wv_out1.txt"
    expect_eq "  the wrapper is written in the IP's source directory (W5)" 1 \
        "$(count_line "$TMP/wv_out1.txt" '[INFO] Wrapper written: src/hdl/ai/v_src/peripheral/t_va/t_va_wrapper.v (top t_va). make ip writes it new at every run: a hand edit is lost.')"
    expect_eq "  the sources are unchanged, only the wrapper is added (W5)" "$VSB" \
        "$(tree_checksum "$VA" | grep -v 't_va_wrapper\.v'; tree_checksum "$VC")"
    expect_eq "  the first line is the mark, the Engineer <engineer> (W5)" "$WMARK|1" \
        "$(sed -n 1p "$VA_W")|$(count_line "$VA_W" '// Engineer     : <engineer>')"
    expect_eq "  INIT open with its value, N fixed and named, q_o split with element 0 least significant (W5)" "1 1 1 1" \
        "$(count_line "$VA_W" "    parameter [7:0] INIT = 8'd90") $(count_line "$VA_W" '    // Parameters not passed on (the top keeps its default): N') $(count_line "$VA_W" '    output wire [7:0] q_o_3,') $(count_line "$VA_W" '        .q_o({q_o_3, q_o_2, q_o_1, q_o_0}),')"
    expect_eq "  the temporary directory is removed, the Vivado log is in local/logs/vivado/ (W4)" "|1" \
        "$(ls -A "$TMP/wv_tmpdir")|$(ls "$WV/local/logs/vivado" | grep -c '^wrapper_t_va_.*\.log$')"
    expect_eq "  nothing of Vivado at the workspace root (its files stay in the temporary directory) (W4)" \
        "$WV_TOP" "$(ls -A "$WV" | grep -v -x -e ip_projects -e local)"
    if [[ "$WVL_ENABLE" == 1 && -n "$WVL_BIN" ]] && command -v "$WVL_BIN" >/dev/null 2>&1; then
        wv_lint() {
            (cd "$TMP/wr_vl" && "$WV/common/scripts/run_verilator.sh" --lint-only -Wall +1364-2001ext+v \
                +1800-2017ext+sv --top-module t_va_wrapper "-I$VA/include" "$VA_W" "$VA/t_va.sv" "$VC/c_inc.sv")
        }
        expect_ok "  the wrapper passes the lint with the sources, -Wall, Verilog-2001 (W5)" wv_lint
    else
        echo "[NOT TESTED] Lint of the wrapper of t_va: Verilator is not enabled in local/env.sh."
    fi
    # Review CR-22009: Vivado elaborates the generated wrapper over its
    # top (synth_design -rtl, on the first part of the installation);
    # no port width mismatch (Synth 8-689, 8-7023).
    mkdir -p "$TMP/wv_rtl"
    lines '# fake fixture: elaborate the generated wrapper over its top' \
        'read_verilog [lindex $argv 0]' 'read_verilog -sv [lrange $argv 2 end]' \
        'synth_design -rtl -top t_va_wrapper -part [lindex [get_parts] 0] -include_dirs [list [lindex $argv 1]]' \
        'puts "WV_RTL_DONE"' > "$TMP/wv_rtl/rtl.tcl"
    wv_rtl() {
        (cd "$TMP/wv_rtl" && "$WV/common/scripts/run_vivado.sh" -mode batch -notrace -log "$TMP/wv_rtl/rtl.log" \
            -journal "$TMP/wv_rtl/rtl.jou" -source "$TMP/wv_rtl/rtl.tcl" \
            -tclargs "$VA_W" "$VA/include" "$VC/c_inc.sv" "$VA/t_va.sv")
    }
    WV_T0="$SECONDS"
    expect_ok "vivado: synth_design -rtl of t_va_wrapper.v over t_va (review CR-22009)" wv_rtl
    echo "[INFO] synth_design -rtl of the wrapper: $((SECONDS - WV_T0)) s"
    expect_eq "  elaborated, no port width mismatch (review CR-22009)" "1|0" \
        "$(grep -c '^WV_RTL_DONE' "$OUT")|$(grep -c -E 'Synth 8-(689|7023)' "$TMP/wv_rtl/rtl.log")"
    # The user makes the wrapper the top: the next run takes the top from
    # the generated wrapper (review CR-22004) and reads the sources
    # without the wrapper.
    VAS="$(cksum < "$VA_W")"
    cp "$VA_MK" "$TMP/wv_mk"
    { grep -v '^include ' "$TMP/wv_mk"; echo 'HDL_TOP := t_va_wrapper'; grep '^include ' "$TMP/wv_mk"; } > "$VA_MK"
    expect_ok "vivado: make ip NAME=t_va again with HDL_TOP := t_va_wrapper (W4, W5)" \
        mk_in "$WV" ip NAME=t_va CATEGORY=peripheral KIND=ai STEP=wrapper
    cp "$OUT" "$TMP/wv_out2.txt"
    expect_eq "  the wrapper does not wrap itself: unchanged, top t_va (W5)" "1|$VAS" \
        "$(count_line "$TMP/wv_out2.txt" '[INFO] Wrapper unchanged: src/hdl/ai/v_src/peripheral/t_va/t_va_wrapper.v (top t_va).')|$(cksum < "$VA_W")"
    { grep -v '^include ' "$TMP/wv_mk"; echo 'HDL_TOP := t_none'; grep '^include ' "$TMP/wv_mk"; } > "$VA_MK"
    expect_fail "vivado: make ip NAME=t_va with an HDL_TOP that is no module: the run fails (W4, D9)" \
        '^\[ERROR\] No wrapper was made: ' mk_in "$WV" ip NAME=t_va CATEGORY=peripheral KIND=ai STEP=wrapper
    cp "$OUT" "$TMP/wv_out3.txt"
    expect_grep "  no wrapper: the reason says what to set, and names the log (W4)" \
        '^\[ERROR\] No wrapper was made: HDL_TOP := t_none names no module or entity of the design files in src/hdl/ai/v_src/peripheral/t_va/ \(the other language directory and src/hdl/ai/\{v_src,vhd_src\}/peripheral/common/ do not count\): set HDL_TOP := <module> in ip_projects/ai/peripheral/t_va/Makefile\. Log of the run: local/logs/vivado/wrapper_t_va_[0-9_]+\.log\.$' \
        "$TMP/wv_out3.txt"
    expect_eq "  the wrapper made before stays, the last line says that the project was continued (W5, D9)" \
        "$VAS|$(wr_fail_line continued 'make ip NAME=t_va CATEGORY=peripheral KIND=ai STEP=wrapper')" \
        "$(cksum < "$VA_W")|$(wr_last "$TMP/wv_out3.txt")"
    cp "$TMP/wv_mk" "$VA_MK"
else
    echo "[NOT TESTED] Wrapper of an ai IP from its sources with Vivado: no Vivado 2023.1 in local/env.sh."
fi

# ============================================================
# Summary
# ============================================================

echo
echo "Project Generator Test: $PASS passed, $FAIL failed"
if (( FAIL > 0 )); then
    exit 1
fi
