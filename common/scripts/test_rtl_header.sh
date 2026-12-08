#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Header Generator Regression Test
# ============================================================
# Usage: make test-rtl-header
#
# Runs common/scripts/rtl_header.sh and make rtl-header in a
# temporary copy of the workspace (Makefile, common/) with its
# own local/env.sh, src/, ip_projects/, and projects/. The real
# workspace and its local/env.sh are never read or modified.
# The Engineer name is printed only for files whose directory is
# below the workspace src/hdl/private/ (symlinks resolved);
# every other workspace path gets <engineer>.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tool in make cmp diff; do
    command -v "$tool" >/dev/null 2>&1 ||
        { echo "[ERROR] $tool not found."; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_header_test.XXXXXX")" ||
    { echo "[ERROR] Cannot create a temporary directory."; exit 1; }
cleanup() {
    if [[ -n "$TMP" && -d "$TMP" ]]; then
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT
# The tool classifies real paths; macOS TMPDIR is a symlink.
TMP="$(cd -P "$TMP" && pwd -P)" || exit 1

# Isolate the test from the caller's environment and from a
# parent make (a sub-make prints directory messages).
unset MODULE FILE CLOCK RTL_ENGINEER MAKELEVEL MAKEFLAGS MFLAGS MAKEOVERRIDES GNUMAKEFLAGS MAKEFILES

WS="$TMP/ws"
TOOL="$WS/common/scripts/rtl_header.sh"
ENV_FILE="$WS/local/env.sh"
TEMPLATE="$WS/common/templates/env.sh.example"
# PRV: hand-written code (name printed); IPD, PJD, VPD: other
# workspace paths (<engineer>).
PRV="$WS/src/hdl/private/demo_ip/v_src"
IPD="$WS/ip_projects/demo_ip/src/hdl"
PJD="$WS/projects/p1/src/hdl"
VPD="$WS/projects/p3/src/hdl/instance/v_src"
OUTSIDE="$TMP/outside"
OUT="$TMP/out.txt"
STDOUT="$TMP/stdout.txt"
STDERR="$TMP/stderr.txt"
EXP1="$TMP/expected1.txt"
EXP2="$TMP/expected2.txt"
RC=0
PASS=0
FAIL=0

# Engineer name with spaces, quotes, and shell metacharacters.
# It must be printed literally, never expanded.
NAME_VALUE="Jane O'Neil \$(id) \`id\`; \"q\" & <x> \\ 50%s"
# Non-ASCII name: "T<e-acute>st <E-diaeresis>ngineer" (UTF-8).
UTF_NAME="$(printf 'T\303\251st \303\213ngineer')"
PH='<engineer>'
DEF_CLOCK='<clock> / <reset> (<type>)'
CLK='clk / rstn (asynchronous, active low)'
BAR="$(printf '%78s' '' | tr ' ' '/')"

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

# run <command...>: stdout, stderr, and exit status kept apart.
run() {
    "$@" >"$STDOUT" 2>"$STDERR"
    RC=$?
}

show() {
    { echo "exit: $RC"; echo "--- stdout"; cat "$STDOUT"
      echo "--- stderr"; cat "$STDERR"; } >"$OUT"
}

in_dir() { local dir="$1"; shift; (cd "$dir" && "$@"); }

mk() { make -C "$WS" --no-print-directory "$@"; }

# block <module> <engineer> <clock> <date>: expected header.
block() {
    printf '%s\n' "$BAR" \
        "// Module       : $1" \
        "// Engineer     : $2" \
        "// Create Date  : $4" \
        "// Revision     : 1.00" \
        "// Clock/Reset  : $3" \
        "// Dependencies :" \
        "//   $1" \
        "$BAR"
}

# expect_block <name> <module> <engineer> <clock> <command...>
# The command succeeds and stdout is exactly the header with
# today's date (either side of midnight).
expect_block() {
    local name="$1" module="$2" engineer="$3" clock="$4" d1 d2
    shift 4
    d1="$(date +%Y-%m-%d)"
    run "$@"
    d2="$(date +%Y-%m-%d)"
    block "$module" "$engineer" "$clock" "$d1" >"$EXP1"
    block "$module" "$engineer" "$clock" "$d2" >"$EXP2"
    show
    if (( RC == 0 )) && { cmp -s "$EXP1" "$STDOUT" || cmp -s "$EXP2" "$STDOUT"; }; then
        report ok "$name"
    else
        { echo "--- diff expected stdout"; diff "$EXP2" "$STDOUT"; } >>"$OUT"
        report fail "$name"
    fi
}

# expect_error <name> <stderr pattern> <command...>
# The command exits 1, stdout is empty, stderr matches.
expect_error() {
    local name="$1" pattern="$2"
    shift 2
    run "$@"
    show
    if (( RC != 1 )); then
        report fail "$name (exit $RC, expected 1)"
    elif [[ -s "$STDOUT" ]]; then
        report fail "$name (stdout not empty)"
    elif ! grep -qE -- "$pattern" "$STDERR"; then
        report fail "$name (stderr '$pattern' not found)"
    else
        report ok "$name"
    fi
}

# expect_make_error <name> <make arguments...>
# make fails, stdout is empty, and stderr has a message.
expect_make_error() {
    local name="$1"
    shift
    run mk "$@"
    show
    if (( RC == 0 )); then
        report fail "$name (unexpected success)"
    elif [[ -s "$STDOUT" ]]; then
        report fail "$name (stdout not empty)"
    elif [[ ! -s "$STDERR" ]]; then
        report fail "$name (no error message)"
    else
        report ok "$name"
    fi
}

expect_eq() {
    printf 'expected: %s\nactual  : %s\n' "$2" "$3" >"$OUT"
    if [[ "$2" == "$3" ]]; then report ok "$1"; else report fail "$1"; fi
}

# expect_absent <name> <path>: the path does not exist.
expect_absent() {
    if [[ -e "$2" || -L "$2" ]]; then
        { echo "path exists: $2"; ls -la "$2"; } >"$OUT" 2>&1
        report fail "$1"
    else
        report ok "$1"
    fi
}

# write_env_raw <line>: local/env.sh from the template with
# <line> in place of the RTL_ENGINEER entry (empty: removed).
write_env_raw() {
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in
            'export RTL_ENGINEER=@RTL_ENGINEER@') line="$1" ;;
            export\ *=@*@) line="${line%%=*}=" ;;
        esac
        printf '%s\n' "$line"
    done <"$TEMPLATE" >"$ENV_FILE"
    chmod 600 "$ENV_FILE"
}

# write_env <value>: RTL_ENGINEER saved as create_env.sh does.
write_env() {
    local quoted
    printf -v quoted '%q' "$1"
    write_env_raw "export RTL_ENGINEER=$quoted"
}

tree_state() {
    (cd "$1" && find . -print | LC_ALL=C sort &&
        find . -type f -exec cksum {} + | LC_ALL=C sort)
}

# ============================================================
# Setup
# ============================================================

echo "[INFO] Temporary workspace: $TMP"

mkdir -p "$WS" "$OUTSIDE" "$TMP/ws2/projects"
cp "$RTL_ROOT/Makefile" "$WS/"
cp -R "$RTL_ROOT/common" "$WS/"

grep -Fxq 'export RTL_ENGINEER=@RTL_ENGINEER@' "$TEMPLATE" ||
    { echo "[ERROR] Template has no RTL_ENGINEER entry: $TEMPLATE"; exit 1; }

mkdir -p "$WS/local" "$PRV" "$IPD" "$PJD" "$WS/projects/p 2/src/hdl" \
         "$WS/ip_projects/demo ip/src" "$WS/src/hdl/private/demo ip/v_src" \
         "$WS/src/hdl/private2/x" "$WS/src/hdl/Private/demo_ip/v_src" \
         "$WS/src/hdl/import/demo_ip/v_src" "$WS/src/hdl/ai/demo_ip/v_src/include" \
         "$WS/src/tb/common/sv" "$WS/ip_projects/demo_ip/src/tb" "$VPD" \
         "$WS/src/hdl/private/v_src/cpu/demo_ip/include" "$WS/src/hdl/private/v_src/common/include" \
         "$WS/src/hdl/ai/v_src/mem/demo_ip/include" "$WS/src/hdl/import/v_src/bus/demo_ip" \
         "$WS/ip_projects/private/cpu/demo_ip/src/tb" "$WS/ip_projects/import/cpu/demo_ip/src/tb" \
         "$WS/ip_projects/ai/cpu/demo_ip/src/tb" "$WS/ip_projects/private/cpu/demo_ip/src/hdl/enc/v_src"
chmod 700 "$WS/local"
write_env "$NAME_VALUE"

echo "existing content" >"$PRV/existing.sv"
ln -s "$PRV" "$PJD/prvlink"
ln -s ../../src/hdl/private/demo_ip/v_src "$WS/projects/p1/rel_prvlink"
ln -s "$PJD" "$PRV/pjlink"
ln -s "$PRV" "$WS/ip_projects/demo_ip/srclink"
ln -s "$PRV" "$WS/ip_projects/private/cpu/demo_ip/srclink"
ln -s "$IPD" "$PJD/iplink"
ln -s "$OUTSIDE" "$PJD/outlink"
ln -s "$PRV/existing.sv" "$PRV/link.sv"
ln -s "$PRV/missing.sv" "$PRV/dangling.sv"
ln -s "$OUTSIDE/x.sv" "$PJD/outfile.sv"
ln -s "$WS" "$TMP/wslink"

expect_eq "fixture: env.sh decodes to the test name" "$NAME_VALUE" \
    "$(unset RTL_ENGINEER; . "$ENV_FILE"; printf '%s' "${RTL_ENGINEER:-}")"

BEFORE="$(tree_state "$WS")"

# ============================================================
# Output Format
# ============================================================

expect_block "workspace path prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$PJD/foo.sv"
expect_block "src/hdl/private path prints the decoded name literally" foo "$NAME_VALUE" "$DEF_CLOCK" \
    "$TOOL" foo "$PRV/foo.sv"
expect_block "ip_projects path prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$IPD/foo.sv"

expect_literal() {
    local d
    for d in "$(date +%Y-%m-%d)" next; do
        [[ "$d" == next ]] && d="$(date +%Y-%m-%d)"
        run "$TOOL" dev_phy "$PJD/dev_phy.sv" "$CLK"
        cat >"$EXP1" <<EOF
//////////////////////////////////////////////////////////////////////////////
// Module       : dev_phy
// Engineer     : <engineer>
// Create Date  : $d
// Revision     : 1.00
// Clock/Reset  : clk / rstn (asynchronous, active low)
// Dependencies :
//   dev_phy
//////////////////////////////////////////////////////////////////////////////
EOF
        (( RC == 0 )) && cmp -s "$EXP1" "$STDOUT" && return 0
    done
    show
    diff "$EXP1" "$STDOUT" >>"$OUT"
    return 1
}
if expect_literal; then report ok "exact DESIGN_RULES header text"; else report fail "exact DESIGN_RULES header text"; fi

run "$TOOL" foo "$PRV/foo.sv" "$CLK"
show
expect_eq "stdout has exactly 9 lines" 9 "$(wc -l <"$STDOUT" | tr -d ' ')"
expect_eq "first line is 78 '/'" "$BAR" "$(sed -n 1p "$STDOUT")"
expect_eq "last line is 78 '/'" "$BAR" "$(sed -n 9p "$STDOUT")"
expect_eq "bar length is 78" 78 "$(sed -n 1p "$STDOUT" | tr -d '\n' | wc -c | tr -d ' ')"
D1="$(date +%Y-%m-%d)"
DATE_LINE="$(sed -n 's/^\/\/ Create Date  : //p' "$STDOUT")"
D2="$(date +%Y-%m-%d)"
if [[ "$DATE_LINE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] &&
   [[ "$DATE_LINE" == "$D1" || "$DATE_LINE" == "$D2" ]]; then
    report ok "Create Date is today (YYYY-MM-DD)"
else
    printf 'date line: %s\ntoday   : %s / %s\n' "$DATE_LINE" "$D1" "$D2" >"$OUT"
    report fail "Create Date is today (YYYY-MM-DD)"
fi
expect_eq "Revision is 1.00" "// Revision     : 1.00" "$(sed -n 5p "$STDOUT")"

expect_block "clock given" foo "$PH" "$CLK" "$TOOL" foo "$PJD/foo.sv" "$CLK"
expect_block "empty clock prints the placeholder" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$PJD/foo.sv" ""
CLK_META='clk $(id) `id`; "q" '"'s'"' %s \n 100% \\'
expect_block "clock with shell and printf metacharacters printed literally" foo "$PH" "$CLK_META" \
    "$TOOL" foo "$PJD/foo.sv" "$CLK_META"
expect_block "module name with leading underscore" _x9 "$PH" "$DEF_CLOCK" \
    "$TOOL" _x9 "$PJD/x.sv"
expect_block "module name with upper case and digits" Top_Mod2 "$PH" "$DEF_CLOCK" \
    "$TOOL" Top_Mod2 "$PJD/x.sv"

# ============================================================
# Path Classification
# ============================================================

expect_block "relative src/hdl/private path from the root" foo "$NAME_VALUE" "$DEF_CLOCK" \
    in_dir "$WS" "$TOOL" foo src/hdl/private/demo_ip/v_src/foo.sv
expect_block "relative ip_projects path from the root prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    in_dir "$WS" "$TOOL" foo ip_projects/demo_ip/src/hdl/foo.sv
expect_block "relative workspace path from the root" foo "$PH" "$DEF_CLOCK" \
    in_dir "$WS" "$TOOL" foo projects/p1/src/hdl/foo.sv
expect_block "bare file name inside src/hdl/private" foo "$NAME_VALUE" "$DEF_CLOCK" \
    in_dir "$PRV" "$TOOL" foo foo.sv
expect_block "./ file name inside src/hdl/private" foo "$NAME_VALUE" "$DEF_CLOCK" \
    in_dir "$PRV" "$TOOL" foo ./foo.sv
expect_block "bare file name inside ip_projects prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    in_dir "$IPD" "$TOOL" foo foo.sv
expect_block "relative .. path from projects into src/hdl/private" foo "$NAME_VALUE" "$DEF_CLOCK" \
    in_dir "$PJD" "$TOOL" foo ../../../../src/hdl/private/demo_ip/v_src/foo.sv
expect_block "absolute .. path into src/hdl/private" foo "$NAME_VALUE" "$DEF_CLOCK" \
    "$TOOL" foo "$PJD/../../../../src/hdl/private/demo_ip/v_src/foo.sv"
expect_block ".. path leaving src/hdl/private prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$PRV/../../../../../projects/p1/src/hdl/foo.sv"
expect_block ".. path from src/hdl/private into import prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$PRV/../../../import/demo_ip/v_src/foo.sv"
expect_block "file directly in src/hdl/private/" foo "$NAME_VALUE" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/private/foo.sv"
expect_block "file directly in src/hdl/ prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/foo.sv"
expect_block "file directly in ip_projects/ prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/ip_projects/foo.sv"
expect_block "file at the workspace root prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/foo.sv"
expect_block "src/hdl/private2/ is not src/hdl/private/" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/private2/x/foo.sv"
expect_block "src/hdl/Private/ (other letter case) prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/Private/demo_ip/v_src/foo.sv"
expect_block "src/hdl/import path prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/import/demo_ip/v_src/foo.sv"
expect_block "src/hdl/ai path prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/ai/demo_ip/v_src/include/foo.svh"
# Change B layout src/hdl/<kind>/<lang>/<category>/<ip>/ (one level
# deeper): the rule is "below src/hdl/private/", whatever the depth.
expect_block "src/hdl/private/v_src/<category>/<ip> path prints the name (B1)" foo "$NAME_VALUE" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/private/v_src/cpu/demo_ip/foo.sv"
expect_block "src/hdl/private/v_src/<category>/<ip>/include path prints the name (B1)" foo "$NAME_VALUE" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/private/v_src/cpu/demo_ip/include/foo.svh"
expect_block "src/hdl/private/v_src/common/include path prints the name (B4)" foo "$NAME_VALUE" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/private/v_src/common/include/foo.svh"
expect_block "src/hdl/ai/v_src/<category>/<ip> path prints <engineer> (B1)" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/ai/v_src/mem/demo_ip/foo.sv"
expect_block "src/hdl/ai/v_src/<category>/<ip>/include path prints <engineer> (B1)" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/ai/v_src/mem/demo_ip/include/foo.svh"
expect_block "src/hdl/import/v_src/<category>/<ip> path prints <engineer> (B1)" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/import/v_src/bus/demo_ip/foo.sv"
expect_block "src/tb/common path prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/tb/common/sv/foo.sv"
expect_block "IP testbench below ip_projects prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/ip_projects/demo_ip/src/tb/foo.sv"
# Upload rules R1, I6: IP projects at ip_projects/<kind>/<category>/<ip>/
# of every kind print <engineer>; a link from there into
# src/hdl/private/ prints the name.
for k in private import ai; do
    expect_block "IP testbench below ip_projects/$k/<category>/<ip>/src/tb prints <engineer> (upload rules I6)" \
        foo "$PH" "$DEF_CLOCK" "$TOOL" foo "$WS/ip_projects/$k/cpu/demo_ip/src/tb/foo.sv"
done
expect_block "wrapper below ip_projects/private/<category>/<ip>/src/hdl/enc/v_src prints <engineer> (upload rules I6)" \
    foo "$PH" "$DEF_CLOCK" "$TOOL" foo "$WS/ip_projects/private/cpu/demo_ip/src/hdl/enc/v_src/foo_wrapper.v"
expect_block "symlinked dir from ip_projects/<kind>/<category>/<ip> into src/hdl/private prints the name (upload rules I6)" \
    foo "$NAME_VALUE" "$DEF_CLOCK" "$TOOL" foo "$WS/ip_projects/private/cpu/demo_ip/srclink/foo.sv"
expect_block "workspace path with a space" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/projects/p 2/src/hdl/foo.sv"
expect_block "src/hdl/private path with a space" foo "$NAME_VALUE" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/private/demo ip/v_src/foo.sv"
expect_block "ip_projects path with a space prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/ip_projects/demo ip/src/foo.sv"
expect_block "symlinked dir into src/hdl/private (absolute link)" foo "$NAME_VALUE" "$DEF_CLOCK" \
    "$TOOL" foo "$PJD/prvlink/foo.sv"
expect_block "symlinked dir into src/hdl/private (relative link)" foo "$NAME_VALUE" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/projects/p1/rel_prvlink/foo.sv"
expect_block "symlinked dir from ip_projects into src/hdl/private" foo "$NAME_VALUE" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/ip_projects/demo_ip/srclink/foo.sv"
expect_block "symlinked dir from src/hdl/private into projects" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$PRV/pjlink/foo.sv"
expect_block "symlinked dir into ip_projects prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$PJD/iplink/foo.sv"
expect_block "workspace reached through a symlinked root (src/hdl/private)" foo "$NAME_VALUE" "$DEF_CLOCK" \
    "$TMP/wslink/common/scripts/rtl_header.sh" foo "$TMP/wslink/src/hdl/private/demo_ip/v_src/foo.sv"
expect_block "workspace reached through a symlinked root (ip_projects)" foo "$PH" "$DEF_CLOCK" \
    "$TMP/wslink/common/scripts/rtl_header.sh" foo "$TMP/wslink/ip_projects/demo_ip/src/hdl/foo.sv"
expect_block "workspace reached through a symlinked root (projects)" foo "$PH" "$DEF_CLOCK" \
    "$TMP/wslink/common/scripts/rtl_header.sh" foo "$TMP/wslink/projects/p1/src/hdl/foo.sv"
expect_block "system project below projects/ prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$VPD/foo.v"

SUM="$(cksum <"$PRV/existing.sv")"
expect_block "existing regular file" foo "$NAME_VALUE" "$DEF_CLOCK" \
    "$TOOL" foo "$PRV/existing.sv"
expect_eq "existing file unchanged" "$SUM" "$(cksum <"$PRV/existing.sv")"

# ============================================================
# Argument and Path Errors
# ============================================================

ANY='.'
expect_error "no arguments" "$ANY" "$TOOL"
expect_error "missing file argument" "$ANY" "$TOOL" foo
expect_error "empty module" "$ANY" "$TOOL" "" "$PJD/foo.sv"
expect_error "empty file" "$ANY" "$TOOL" foo ""
expect_error "module starting with a digit" "$ANY" "$TOOL" 9abc "$PJD/foo.sv"
expect_error "module with a space" "$ANY" "$TOOL" "a b" "$PJD/foo.sv"
expect_error "module with ';'" "$ANY" "$TOOL" "a;b" "$PJD/foo.sv"
expect_error "module with '-'" "$ANY" "$TOOL" "a-b" "$PJD/foo.sv"
expect_error "module with an embedded newline" "$ANY" "$TOOL" $'ab\ncd' "$PJD/foo.sv"
expect_error "module with a trailing newline" "$ANY" "$TOOL" $'abc\n' "$PJD/foo.sv"
expect_error "module with a non-ASCII letter" "$ANY" "$TOOL" "$(printf 'm\303\266d')" "$PJD/foo.sv"
expect_error "clock with ESC" "$ANY" "$TOOL" foo "$PJD/foo.sv" $'clk\e[31m'
expect_error "clock with a newline" "$ANY" "$TOOL" foo "$PJD/foo.sv" $'clk\n// x'
expect_error "clock with a tab" "$ANY" "$TOOL" foo "$PJD/foo.sv" $'clk\trstn'
expect_error "directory does not exist" "$ANY" "$TOOL" foo "$PJD/nodir/foo.sv"
expect_error "parent is a regular file" "$ANY" "$TOOL" foo "$WS/Makefile/foo.sv"
expect_error "FILE is a symlink to an existing file" "$ANY" "$TOOL" foo "$PRV/link.sv"
expect_error "FILE is a dangling symlink" "$ANY" "$TOOL" foo "$PRV/dangling.sv"
expect_error "FILE is a symlink to outside the root" "$ANY" "$TOOL" foo "$PJD/outfile.sv"
expect_error "symlinked dir to outside the root" "$ANY" "$TOOL" foo "$PJD/outlink/foo.sv"
expect_error "path outside the root" "$ANY" "$TOOL" foo "$OUTSIDE/foo.sv"
expect_error "parent directory of the root" "$ANY" "$TOOL" foo "$TMP/foo.sv"
expect_error "sibling directory with the root name as prefix" "$ANY" \
    "$TOOL" foo "$TMP/ws2/projects/foo.sv"
expect_error "relative .. path escaping the root" "$ANY" \
    in_dir "$WS" "$TOOL" foo ../outside/foo.sv
expect_error "ip_projects .. path escaping the root" "$ANY" \
    "$TOOL" foo "$IPD/../../../../../outside/foo.sv"
expect_error "src/hdl/private .. path escaping the root" "$ANY" \
    "$TOOL" foo "$PRV/../../../../../../outside/foo.sv"
SYS_TMP_FILE="/tmp/rtl_header_test_$$_outside.sv"
expect_error "path in /tmp" "$ANY" "$TOOL" foo "$SYS_TMP_FILE"
expect_absent "path in /tmp not created" "$SYS_TMP_FILE"

# ============================================================
# Engineer Name from local/env.sh
# ============================================================

expect_block "inherited RTL_ENGINEER does not override env.sh" foo "$NAME_VALUE" "$DEF_CLOCK" \
    env RTL_ENGINEER=Other "$TOOL" foo "$PRV/foo.sv"
expect_block "inherited RTL_ENGINEER not used for workspace paths" foo "$PH" "$DEF_CLOCK" \
    env RTL_ENGINEER=Other "$TOOL" foo "$PJD/foo.sv"
expect_block "inherited RTL_ENGINEER not used for ip_projects paths" foo "$PH" "$DEF_CLOCK" \
    env RTL_ENGINEER=Other "$TOOL" foo "$IPD/foo.sv"

write_env "$UTF_NAME"
expect_block "non-ASCII name (printf %q, current locale)" foo "$UTF_NAME" "$DEF_CLOCK" \
    "$TOOL" foo "$PRV/foo.sv"
write_env_raw "export RTL_ENGINEER=\$'T\\303\\251st \\303\\213ngineer'"
expect_block "non-ASCII name (\$'\\ooo' form)" foo "$UTF_NAME" "$DEF_CLOCK" \
    "$TOOL" foo "$PRV/foo.sv"

ENV_ERR='make env-init'
rm -f "$ENV_FILE"
expect_error "env.sh missing" "$ENV_ERR" "$TOOL" foo "$PRV/foo.sv"
expect_error "env.sh missing, inherited RTL_ENGINEER not used" "$ENV_ERR" \
    env RTL_ENGINEER=Other "$TOOL" foo "$PRV/foo.sv"
expect_block "env.sh missing: workspace path still prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$PJD/foo.sv"
expect_block "env.sh missing: ip_projects path still prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$IPD/foo.sv"

write_env_raw ""
expect_error "RTL_ENGINEER missing from env.sh" "$ENV_ERR" "$TOOL" foo "$PRV/foo.sv"
expect_error "RTL_ENGINEER missing, inherited RTL_ENGINEER not used" "$ENV_ERR" \
    env RTL_ENGINEER=Other "$TOOL" foo "$PRV/foo.sv"
expect_block "RTL_ENGINEER missing: src/hdl/import path still prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$WS/src/hdl/import/demo_ip/v_src/foo.sv"
write_env_raw "# export RTL_ENGINEER=Commented\\ Name"
expect_error "commented-out RTL_ENGINEER" "$ENV_ERR" "$TOOL" foo "$PRV/foo.sv"
write_env_raw "export RTL_ENGINEER="
expect_error "empty RTL_ENGINEER (no value)" "$ENV_ERR" "$TOOL" foo "$PRV/foo.sv"
write_env ""
expect_error "empty RTL_ENGINEER ('')" "$ENV_ERR" "$TOOL" foo "$PRV/foo.sv"
expect_error "empty RTL_ENGINEER, inherited RTL_ENGINEER not used" "$ENV_ERR" \
    env RTL_ENGINEER=Other "$TOOL" foo "$PRV/foo.sv"
expect_block "empty RTL_ENGINEER: ip_projects path still prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$IPD/foo.sv"
write_env $'Jane\nDoe'
expect_error "RTL_ENGINEER with a newline" "$ENV_ERR" "$TOOL" foo "$PRV/foo.sv"
write_env $'Jane\e[31mDoe'
expect_error "RTL_ENGINEER with ESC" "$ENV_ERR" "$TOOL" foo "$PRV/foo.sv"
write_env $'Jane\tDoe'
expect_error "RTL_ENGINEER with a tab" "$ENV_ERR" "$TOOL" foo "$PRV/foo.sv"

write_env "$NAME_VALUE"

# ============================================================
# make rtl-header
# ============================================================

run "$TOOL" foo "$PRV/foo.sv" "$CLK"
cp "$STDOUT" "$TMP/script_out.txt"
run mk rtl-header MODULE=foo FILE="$PRV/foo.sv" CLOCK="$CLK"
show
if (( RC == 0 )) && cmp -s "$TMP/script_out.txt" "$STDOUT"; then
    report ok "make rtl-header output equals script output"
else
    { echo "--- diff script make"; diff "$TMP/script_out.txt" "$STDOUT"; } >>"$OUT"
    report fail "make rtl-header output equals script output"
fi

expect_block "make rtl-header src/hdl/private path" foo "$NAME_VALUE" "$DEF_CLOCK" \
    mk rtl-header MODULE=foo FILE="$PRV/foo.sv"
expect_block "make rtl-header ip_projects path prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    mk rtl-header MODULE=foo FILE="$IPD/foo.sv"
expect_block "make rtl-header workspace path with CLOCK" foo "$PH" "$CLK" \
    mk rtl-header MODULE=foo FILE="$PJD/foo.sv" CLOCK="$CLK"
expect_block "make rtl-header empty CLOCK" foo "$PH" "$DEF_CLOCK" \
    mk rtl-header MODULE=foo FILE="$PJD/foo.sv" CLOCK=
expect_block "make rtl-header from the root, relative FILE (no extra lines)" foo "$NAME_VALUE" "$DEF_CLOCK" \
    in_dir "$WS" make rtl-header MODULE=foo FILE=src/hdl/private/demo_ip/v_src/foo.sv
expect_block "make rtl-header from the root, src/hdl/private/v_src/<category>/<ip> FILE (B1)" foo "$NAME_VALUE" "$DEF_CLOCK" \
    in_dir "$WS" make rtl-header MODULE=foo FILE=src/hdl/private/v_src/cpu/demo_ip/foo.sv
expect_block "make rtl-header from the root, src/hdl/ai/v_src/<category>/<ip> FILE (B1)" foo "$PH" "$DEF_CLOCK" \
    in_dir "$WS" make rtl-header MODULE=foo FILE=src/hdl/ai/v_src/mem/demo_ip/foo.sv
expect_block "make rtl-header FILE with a space" foo "$PH" "$DEF_CLOCK" \
    mk rtl-header MODULE=foo FILE="$WS/projects/p 2/src/hdl/foo.sv"
expect_block "make rtl-header from the root, ip_projects FILE" foo "$PH" "$DEF_CLOCK" \
    in_dir "$WS" make rtl-header MODULE=foo FILE=ip_projects/demo_ip/src/hdl/foo.sv
expect_block "make rtl-header ignores inherited RTL_ENGINEER" foo "$NAME_VALUE" "$DEF_CLOCK" \
    env RTL_ENGINEER=Other make -C "$WS" --no-print-directory rtl-header MODULE=foo FILE="$PRV/foo.sv"
CLK_QUOTE="x\"; touch $TMP/pwned_clock; echo 'y"
expect_block "make rtl-header CLOCK with quotes printed literally" foo "$PH" "$CLK_QUOTE" \
    mk rtl-header MODULE=foo FILE="$PJD/foo.sv" CLOCK="$CLK_QUOTE"
expect_absent "make rtl-header CLOCK runs no command" "$TMP/pwned_clock"

expect_make_error "make rtl-header without MODULE" rtl-header FILE="$PJD/foo.sv"
expect_make_error "make rtl-header without FILE" rtl-header MODULE=foo
expect_make_error "make rtl-header invalid MODULE" rtl-header MODULE="9abc" FILE="$PJD/foo.sv"
expect_make_error "make rtl-header MODULE with quotes" \
    rtl-header MODULE="x\"; touch $TMP/pwned_module; echo 'y" FILE="$PJD/foo.sv"
expect_absent "make rtl-header MODULE runs no command" "$TMP/pwned_module"
expect_make_error "make rtl-header FILE outside the root" rtl-header MODULE=foo FILE="$OUTSIDE/foo.sv"

# ============================================================
# No Files Written
# ============================================================

for f in "$PRV/foo.sv" "$IPD/foo.sv" "$PJD/foo.sv" "$PJD/dev_phy.sv" "$PJD/x.sv" \
         "$WS/foo.sv" "$WS/src/hdl/foo.sv" "$WS/src/hdl/private/foo.sv" "$WS/ip_projects/foo.sv" \
         "$PRV/missing.sv"; do
    expect_absent "not created: ${f#$WS/}" "$f"
done
expect_eq "nothing created outside the root" "" "$(ls -A "$OUTSIDE")"
expect_eq "workspace tree unchanged" "$BEFORE" "$(tree_state "$WS")"

# ============================================================
# env.sh That Cannot Be Read
# ============================================================
# A syntax error or a failing source (set -u) gives the
# make env-init error; nothing from env.sh is printed.

# expect_not_printed <name> <text>: the last run printed no <text>.
expect_not_printed() {
    show
    if grep -qF -- "$2" "$STDOUT" "$STDERR"; then report fail "$1"; else report ok "$1"; fi
}

unset UNSET_VAR
write_env_raw 'export RTL_ENGINEER=(('
expect_error "env.sh with a syntax error in RTL_ENGINEER" "$ENV_ERR" "$TOOL" foo "$PRV/foo.sv"
write_env_raw "export RTL_ENGINEER=Jane\\ Q\\ Syntaxname"$'\n''export BROKEN=(('
expect_error "env.sh with a syntax error on another line" "$ENV_ERR" "$TOOL" foo "$PRV/foo.sv"
expect_not_printed "syntax error: name not printed" "Syntaxname"
expect_block "env.sh with a syntax error: ip_projects path prints <engineer>" foo "$PH" "$DEF_CLOCK" \
    "$TOOL" foo "$IPD/foo.sv"
expect_not_printed "syntax error: name not printed (ip_projects)" "Syntaxname"
write_env_raw "export RTL_ENGINEER=Jane\\ Q\\ Unsetname; : \$UNSET_VAR"
expect_error "env.sh that fails under set -u" "$ENV_ERR" "$TOOL" foo "$PRV/foo.sv"
expect_not_printed "set -u failure: name not printed" "Unsetname"
write_env "$NAME_VALUE"

# ============================================================
# FILE Name Checks
# ============================================================
# Control characters and a trailing '/' are refused; a directory
# part '-' is a directory named '-', never $OLDPWD.

# "d<newline>" and "d" both exist: stripping the newline from the
# directory part would resolve to the wrong directory.
mkdir -p "$PJD/d"$'\n' "$PJD/d" "$PRV/-"
expect_error "FILE with a newline (directory exists)" "$ANY" "$TOOL" foo "$PJD/d"$'\n'"/x.sv"
expect_error "FILE with a tab" "$ANY" "$TOOL" foo "$PJD/x"$'\t'"z.sv"
expect_error "FILE with ESC" "$ANY" "$TOOL" foo "$PJD/e"$'\e'"[1m.sv"
expect_error "relative FILE with a tab" "$ANY" in_dir "$PJD" "$TOOL" foo "x"$'\t'"z.sv"
expect_error "FILE ending with '/' (no such file)" "$ANY" "$TOOL" foo "$PJD/x.sv/"
expect_error "relative FILE ending with '/'" "$ANY" in_dir "$PJD" "$TOOL" foo "x.sv/"
expect_error "FILE symlink with a trailing '/'" "$ANY" "$TOOL" foo "$PRV/link.sv/"
expect_error "FILE dangling symlink with a trailing '/'" "$ANY" "$TOOL" foo "$PRV/dangling.sv/"
expect_error "FILE directory with a trailing '/'" "$ANY" "$TOOL" foo "$PJD/"
expect_error "FILE symlinked directory with a trailing '/'" "$ANY" "$TOOL" foo "$PJD/iplink/"
expect_block "directory '-' is relative to the current directory" foo "$NAME_VALUE" "$DEF_CLOCK" \
    in_dir "$PRV" env OLDPWD="$PJD" "$TOOL" foo -/x.sv
expect_error "directory '-' missing: not \$OLDPWD" "[Dd]irectory not found" \
    in_dir "$PJD" env OLDPWD="$PRV" "$TOOL" foo -/x.sv

for f in "$PJD/d"$'\n'"/x.sv" "$PJD/d/x.sv" "$PJD/x"$'\t'"z.sv" "$PJD/e"$'\e'"[1m.sv" \
         "$PJD/x.sv" "$PRV/-/x.sv" "$PJD/-"; do
    expect_absent "not created: $(printf '%s' "${f#$WS/}" | tr '[:cntrl:]' '?')" "$f"
done
rmdir "$PJD/d"$'\n' "$PJD/d" "$PRV/-"
expect_eq "workspace tree unchanged after the FILE checks" "$BEFORE" "$(tree_state "$WS")"

# ============================================================
# Echoed Input in Error Messages
# ============================================================
# Messages that echo user input show control characters as '?':
# no ESC byte reaches the terminal.

ESC="$(printf '\033')"

# expect_no_esc <name>: the last run printed no ESC byte.
expect_no_esc() {
    show
    if LC_ALL=C grep -q "$ESC" "$STDOUT" "$STDERR"; then report fail "$1"; else report ok "$1"; fi
}

expect_error "MODULE with ESC" "$ANY" "$TOOL" "a${ESC}[31mb" "$PJD/foo.sv"
expect_no_esc "MODULE with ESC: no ESC byte in the output"
expect_error "FILE with ESC (output check)" "$ANY" "$TOOL" foo "$PJD/e${ESC}[1m.sv"
expect_no_esc "FILE with ESC: no ESC byte in the output"
expect_error "clock with ESC (output check)" "$ANY" "$TOOL" foo "$PJD/foo.sv" "clk${ESC}[31m"
expect_no_esc "clock with ESC: no ESC byte in the output"
expect_make_error "make rtl-header MODULE with ESC" rtl-header MODULE="a${ESC}[31mb" FILE="$PJD/foo.sv"
expect_no_esc "make rtl-header MODULE with ESC: no ESC byte in the output"
expect_make_error "make rtl-header FILE with ESC" rtl-header MODULE=foo FILE="$PJD/e${ESC}[1m.sv"
expect_no_esc "make rtl-header FILE with ESC: no ESC byte in the output"
expect_absent "FILE with ESC not created" "$PJD/e${ESC}[1m.sv"

# ============================================================
# UTF-8 C1 Controls (C2 80..C2 9F)
# ============================================================
# MODULE, FILE, CLOCK, and RTL_ENGINEER with U+009B are refused
# in any locale, and no C2 9B pair is printed. A Hangul name
# (continuation bytes 80..9F) is printed unchanged.

C1="$(printf '\302\233')"
HANGUL_NAME="$(printf '\352\260\200\353\202\230 \355\205\214\354\212\244\355\212\270')"
UTF8_LOC=""
if locale -a 2>/dev/null | grep -qiE '^en_US\.utf-?8$'; then
    UTF8_LOC="en_US.UTF-8"
else
    UTF8_LOC="$(locale -a 2>/dev/null | grep -iE '\.utf-?8$' | grep -viE '^(c|posix)\.' | head -n 1)"
fi
LOCS="C"
if [[ -n "$UTF8_LOC" ]]; then
    LOCS="C $UTF8_LOC"
    echo "[INFO] UTF-8 locale: $UTF8_LOC"
else
    echo "[NOT TESTED] UTF-8 locale variants: no UTF-8 locale in 'locale -a'."
fi

# expect_no_c1 <name>: the last run printed no C2 9B pair.
expect_no_c1() {
    show
    if LC_ALL=C grep -q "$C1" "$STDOUT" "$STDERR"; then report fail "$1"; else report ok "$1"; fi
}

for loc in $LOCS; do
    expect_error "MODULE with C2 9B ($loc)" "$ANY" env LC_ALL="$loc" "$TOOL" "a${C1}b" "$PJD/foo.sv"
    expect_no_c1 "  MODULE with C2 9B: no C2 9B printed ($loc)"
    expect_error "FILE with C2 9B ($loc)" "$ANY" env LC_ALL="$loc" "$TOOL" foo "$PJD/c${C1}x.sv"
    expect_no_c1 "  FILE with C2 9B: no C2 9B printed ($loc)"
    expect_error "CLOCK with C2 9B ($loc)" "$ANY" \
        env LC_ALL="$loc" "$TOOL" foo "$PJD/foo.sv" "clk${C1}x"
    expect_no_c1 "  CLOCK with C2 9B: no C2 9B printed ($loc)"
    write_env "Jane${C1}Doe"
    expect_error "RTL_ENGINEER with C2 9B ($loc)" "$ENV_ERR" \
        env LC_ALL="$loc" "$TOOL" foo "$PRV/foo.sv"
    expect_no_c1 "  RTL_ENGINEER with C2 9B: no C2 9B printed ($loc)"
    write_env "$HANGUL_NAME"
    expect_block "Hangul RTL_ENGINEER printed unchanged ($loc)" foo "$HANGUL_NAME" "$DEF_CLOCK" \
        env LC_ALL="$loc" "$TOOL" foo "$PRV/foo.sv"
    write_env "$NAME_VALUE"
done
expect_absent "FILE with C2 9B not created" "$PJD/c${C1}x.sv"
expect_eq "workspace tree unchanged after the C1 checks" "$BEFORE" "$(tree_state "$WS")"

# ============================================================
# Round 3: Control Check Fails Closed
# ============================================================
# When the masking helper (sed) fails, values are treated as
# unsafe: the tool refuses and prints no header and no name.

mkdir -p "$TMP/shim_sed"
printf '#!/bin/sh\necho "sed shim: failing" >&2\nexit 1\n' >"$TMP/shim_sed/sed"
chmod +x "$TMP/shim_sed/sed"
expect_error "sed failure: src/hdl/private path refused" "$ANY" \
    env PATH="$TMP/shim_sed:$PATH" "$TOOL" foo "$PRV/foo.sv"
expect_not_printed "  sed failure: name not printed" "O'Neil"
expect_error "sed failure: CLOCK value refused" "$ANY" \
    env PATH="$TMP/shim_sed:$PATH" "$TOOL" foo "$PRV/foo.sv" "$CLK"
expect_not_printed "  sed failure (CLOCK): name not printed" "O'Neil"
expect_error "sed failure: workspace path refused" "$ANY" \
    env PATH="$TMP/shim_sed:$PATH" "$TOOL" foo "$PJD/foo.sv"

TR_LOC="$(locale -a 2>/dev/null | grep -iE '^tr_TR\.utf-?8$' | head -n 1)"
if [[ -n "$TR_LOC" ]]; then
    expect_block "MODULE with upper-case I ($TR_LOC)" FIFO_I "$PH" "$DEF_CLOCK" \
        env LC_ALL="$TR_LOC" "$TOOL" FIFO_I "$PJD/x.sv"
    expect_error "MODULE with dotless i ($TR_LOC)" "$ANY" \
        env LC_ALL="$TR_LOC" "$TOOL" "$(printf 'f\304\261fo')" "$PJD/x.sv"
else
    echo "[NOT TESTED] tr_TR locale variants: no tr_TR UTF-8 locale in 'locale -a'."
fi
expect_eq "workspace tree unchanged after the round-3 checks" "$BEFORE" "$(tree_state "$WS")"

# ============================================================
# Summary
# ============================================================

echo
echo "RTL Header Test: $PASS passed, $FAIL failed"
if (( FAIL > 0 )); then
    exit 1
fi
