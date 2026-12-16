#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# Top Information Regression Test (enc_top.sh, hdl_top_info.tcl)
# ============================================================
# Usage: test_enc_top.sh [all|reader|sv|cand|deps|vhdl|edit]
#   reader  the reader and checker common/scripts/enc_top.sh (no
#           Vivado)
#   sv      common/tcl/hdl_top_info.tcl on a SystemVerilog top in the
#           style of the workspace, also tops that need headers, a
#           module, or a package of the code read in place
#   cand    top candidates: two, TOP given, TOP outside the files of
#           the run, a top with a package of the run, a VHDL top with
#           a package of the code read in place, none, a bad TOP, a
#           bad argument file
#   deps    a missing dependency, an encrypted dependency, TOP of a
#           dependency
#   vhdl    VHDL tops (packager, its comparison with the
#           elaboration, type words, fallback), the atomic write
#   edit    hand edits of an earlier file (T8)
#   all     every part (default); the parts that need Vivado take a
#           few minutes each
#
# Runs in a temporary directory with copies of the scripts under test
# and of the Vivado wrapper (run_vivado.sh, load_env.sh, the env.sh
# template, encrypt_hdl.tcl), its own local/env.sh, and tiny fixtures
# written at runtime. No source of the workspace is read. The parts
# that need the tool run with the Vivado of the real local/env.sh;
# without it they are NOT TESTED.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

PART_ARG="${1:-all}"
case "$PART_ARG" in
    all|reader|sv|cand|deps|vhdl|edit) ;;
    *) echo "[ERROR] Usage: test_enc_top.sh [all|reader|sv|cand|deps|vhdl|edit]"; exit 1 ;;
esac
want() { [[ "$PART_ARG" == all || "$PART_ARG" == "$1" ]]; }

for tool in awk cmp tr wc; do
    command -v "$tool" >/dev/null 2>&1 ||
        { echo "[ERROR] $tool not found."; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_enc_top_test.XXXXXX")" ||
    { echo "[ERROR] Cannot create a temporary directory."; exit 1; }
cleanup() {
    if [[ -n "$TMP" && -d "$TMP" ]]; then
        chmod -R u+rwx "$TMP" 2>/dev/null
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT
unset RTL_VIVADO_LOG_DIR

TMP="$(cd "$TMP" && pwd -P)"
WS="$TMP/ws"
CHECKER="$WS/common/scripts/enc_top.sh"
OUT="$TMP/out.txt"
PASS=0
FAIL=0
SKIP=0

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

not_tested() {
    echo "[NOT TESTED] $1 (Vivado not available)"
    SKIP=$((SKIP+1))
}

expect_eq() {
    printf 'expected: %s\nactual  : %s\n' "$2" "$3" >"$OUT"
    if [[ "$2" == "$3" ]]; then report ok "$1"; else report fail "$1"; fi
}

# expect_grep <name> <pattern> <file>
expect_grep() {
    if grep -qE -- "$2" "$3" 2>/dev/null; then
        report ok "$1"
    else
        { echo "pattern: $2"; echo "file   : $3"; cat "$3" 2>/dev/null; } >"$OUT"
        report fail "$1"
    fi
}

# expect_no_grep <name> <pattern> <file>
expect_no_grep() {
    if grep -qE -- "$2" "$3" 2>/dev/null; then
        { echo "pattern found: $2"; grep -nE -- "$2" "$3"; } >"$OUT"
        report fail "$1"
    else
        report ok "$1"
    fi
}

# expect_absent <name> <path>
expect_absent() {
    if [[ -e "$2" || -L "$2" ]]; then
        ls -ld "$2" >"$OUT" 2>&1
        report fail "$1"
    else
        report ok "$1"
    fi
}

# no_source_line <name> <result> <source...>: no non-blank line of a
# source is a line of the result (both without the blanks at their
# ends and a carriage return), as run_encrypt.sh compares them.
no_source_line() {
    local name="$1" result="$2" status=0
    shift 2
    cat "$@" > "$TMP/sources.txt"
    awk '
        { sub(/\r$/, ""); gsub(/^[ \t]+|[ \t]+$/, "") }
        FILENAME == ARGV[1] { if ($0 != "") src[$0] = 1; next }
        ($0 in src) { print "line of a source: " $0; found = 1 }
        END { exit found ? 3 : 0 }
    ' "$TMP/sources.txt" "$result" >"$OUT" 2>&1 || status=$?
    if [[ "$status" == 0 && -s "$result" ]]; then
        report ok "$name"
    else
        echo "status $status (3: a line of a source; an empty or missing result fails too)" >>"$OUT"
        report fail "$name"
    fi
}

# mk <line...>: the crafted file $TMP/r.conf.
R="$TMP/r.conf"
mk() { printf '%s\n' "$@" > "$R"; }

# check_ok <name> [<file>]: accepted, nothing printed.
check_ok() {
    local file="${2:-$R}" rc=0
    bash "$CHECKER" check "$file" >"$TMP/so" 2>"$TMP/se" || rc=$?
    { echo "exit $rc"; echo "stdout:"; cat "$TMP/so"; echo "stderr:"; cat "$TMP/se"; } >"$OUT"
    if [[ "$rc" == 0 && ! -s "$TMP/so" && ! -s "$TMP/se" ]]; then
        report ok "$1"
    else
        report fail "$1"
    fi
}

# check_refused <name> <pattern> [<file>]: exit 1, nothing on stdout,
# one [ERROR] line on stderr that matches the pattern.
check_refused() {
    local file="${3:-$R}" rc=0 lines
    bash "$CHECKER" check "$file" >"$TMP/so" 2>"$TMP/se" || rc=$?
    lines="$(wc -l < "$TMP/se" | tr -d ' ')"
    { echo "exit $rc"; echo "pattern: $2"; echo "stdout:"; cat "$TMP/so"; echo "stderr:"; cat "$TMP/se"; } >"$OUT"
    if [[ "$rc" == 1 && ! -s "$TMP/so" && "$lines" == 1 ]] &&
        grep -qE -- "^\[ERROR\] .*$2" "$TMP/se"; then
        report ok "$1"
    else
        report fail "$1"
    fi
}

# A valid file; rows change one line of it.
valid() {
    mk "# top information" \
       "top dev_core" \
       "param DW vector 32'd16 open" \
       "param N integer 4 fixed" \
       "param T_HOLD real 2.500000 open" \
       "param ID_CODE vector 8'ha5 open" \
       "param MODE string \"fast\" open" \
       "param G_EN other - fixed" \
       "param NOTE string - fixed" \
       "port input clk - -" \
       "port input d_i (DW-1) 0" \
       "port output arr_o ((4*DW)-1) 0" \
       "port output idx_o 1 0" \
       "port inout io_b 3 0" \
       "port input asc_i 0 3" \
       "$@"
}

# ============================================================
# Setup
# ============================================================

echo "[INFO] Temporary directory: $TMP"
mkdir -p "$WS/common/scripts" "$WS/common/tcl" "$WS/common/templates" "$WS/local" "$TMP/logs"
cp "$RTL_ROOT/common/scripts/enc_top.sh" "$WS/common/scripts/" ||
    { echo "[ERROR] common/scripts/enc_top.sh not found."; exit 1; }
cp "$RTL_ROOT/common/tcl/hdl_top_info.tcl" "$WS/common/tcl/" ||
    { echo "[ERROR] common/tcl/hdl_top_info.tcl not found."; exit 1; }

# Vivado of the real machine configuration. Only these three values
# are read; the subshell keeps every other setting out.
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
HAVE_VV=0
if [[ "$VV_ENABLE" == 1 && -n "$VV_VERSION" && -f "$VV_ROOT/settings64.sh" &&
    -x "$VV_ROOT/bin/vivado" && -f "$RTL_ROOT/common/scripts/run_vivado.sh" ]]; then
    HAVE_VV=1
    cp "$RTL_ROOT/common/scripts/run_vivado.sh" "$RTL_ROOT/common/scripts/load_env.sh" "$WS/common/scripts/"
    cp "$RTL_ROOT/common/tcl/encrypt_hdl.tcl" "$WS/common/tcl/"
    cp "$RTL_ROOT/common/templates/env.sh.example" "$WS/common/templates/"
    {
        sed -e '/^export ENABLE_VIVADO=/d' -e '/^export VIVADO_VERSION=/d' \
            -e '/^export VIVADO_ROOT=/d' \
            -e 's/@ENABLE_[A-Z_]*@/0/' -e 's/@[A-Z_]*@//' \
            "$WS/common/templates/env.sh.example"
        printf 'export ENABLE_VIVADO=1\n'
        printf 'export VIVADO_VERSION=%s\n' "$VV_VERSION"
        printf 'export VIVADO_ROOT=%q\n' "$VV_ROOT"
    } > "$WS/local/env.sh"
    echo "[INFO] Vivado: $VV_VERSION"
else
    echo "[INFO] Vivado not available: the parts of the tool are NOT TESTED."
fi

# ============================================================
# Reader and checker (no Vivado)
# ============================================================

if want reader; then
    valid
    check_ok "reader: a valid file is accepted"

    rc=0
    bash "$CHECKER" records "$R" >"$TMP/rec" 2>"$TMP/se" || rc=$?
    expect_eq "reader: records of a valid file" "0|top dev_core|param DW vector 32'd16 open|param N integer 4 fixed|param T_HOLD real 2.500000 open|param ID_CODE vector 8'ha5 open|param MODE string \"fast\" open|param G_EN other - fixed|param NOTE string - fixed|port input clk - -|port input d_i (DW-1) 0|port output arr_o ((4*DW)-1) 0|port output idx_o 1 0|port inout io_b 3 0|port input asc_i 0 3" \
        "$rc|$(tr '\n' '|' < "$TMP/rec" | sed 's/|$//')"

    # Normalized form: blanks, tabs, comments, blank lines, order.
    printf '%s\n' "  # leading comment" "" \
        $'port\tinput   clk  -   -   # clock' \
        "param   DW vector   32'd16   open" \
        "   " \
        $'top\tdev_x # the top' \
        "port output d_o (DW-1) 0#tight comment" > "$R"
    rc=0
    bash "$CHECKER" records "$R" >"$TMP/rec" 2>"$TMP/se" || rc=$?
    expect_eq "reader: normalized form (one space, no comment, top, params, ports)" \
        "0|top dev_x|param DW vector 32'd16 open|port input clk - -|port output d_o (DW-1) 0" \
        "$rc|$(tr '\n' '|' < "$TMP/rec" | sed 's/|$//')"
    mk "top t" "port output a_o 7 0"
    printf 'port input b_i - -' >> "$R"
    rc=0
    bash "$CHECKER" records "$R" >"$TMP/rec" 2>&1 || rc=$?
    expect_eq "reader: a last line without a line feed is read" \
        "0|top t|port output a_o 7 0|port input b_i - -" "$rc|$(tr '\n' '|' < "$TMP/rec" | sed 's/|$//')"

    # File checks
    check_refused "reader: missing file" "missing or not a regular file: nope\.conf" "$TMP/nope.conf"
    mkdir -p "$TMP/dir.conf"
    check_refused "reader: a directory" "missing or not a regular file" "$TMP/dir.conf"
    valid
    ln -s "$R" "$TMP/link.conf"
    check_refused "reader: a symbolic link" "symbolic link: link\.conf" "$TMP/link.conf"
    if [[ "$(id -u)" != 0 ]]; then
        cp "$R" "$TMP/locked.conf"; chmod 000 "$TMP/locked.conf"
        check_refused "reader: an unreadable file" "Cannot read" "$TMP/locked.conf"
        chmod 644 "$TMP/locked.conf"
    fi
    valid; printf 'top x\0\n' >> "$R"
    check_refused "reader: a NUL byte" "NUL byte"
    valid; printf 'port input c_i - -\r\n' >> "$R"
    check_refused "reader: a carriage return" "other than printable ASCII"
    valid; printf '# caf\303\251\n' >> "$R"
    check_refused "reader: a byte above 127, also in a comment" "other than printable ASCII"
    valid; printf '# \033[2Jhidden\n' >> "$R"
    check_refused "reader: an escape sequence in a comment" "other than printable ASCII"
    cp "$R" "$TMP/$(printf 'bad\001name').conf"
    check_refused "reader: the file name is shown with ? for a control byte" "bad\?name\.conf" "$TMP/$(printf 'bad\001name').conf"
    valid "# $(printf '%0998d' 0)"
    check_ok "reader: a line of 1000 characters is accepted"
    valid "# $(printf '%0999d' 0)"
    check_refused "reader: a line of 1001 characters" "longer than 1000 characters"
    { echo "top t"; i=1; while (( i < 8192 )); do echo "#"; i=$((i+1)); done; } > "$R"
    check_ok "reader: 8192 lines are accepted"
    echo "#" >> "$R"
    check_refused "reader: 8193 lines" "more than 8192 lines"
    { printf 'top t # %0992d\n' 0; i=1; while (( i < 8192 )); do printf '#%0999d\n' 0; i=$((i+1)); done; } > "$R"
    check_ok "reader: 8192 lines of 1000 characters (8200192 bytes) are accepted"
    printf '#' >> "$R"
    check_refused "reader: one byte more (8200193 bytes): refused by its size" \
        "larger than 8192 lines of 1000 characters can be"
    head -c 8200193 /dev/zero | tr '\000' '#' > "$R"
    check_refused "reader: one line of 8200193 bytes: refused by its size, before a line is read" \
        "larger than 8192 lines of 1000 characters can be"

    # Records
    valid "wire a b"
    check_refused "reader: an unknown record" "unknown record \(top, param, port\): wire"
    valid "TOP dev_core"
    check_refused "reader: a record word in upper case" "unknown record.*: TOP"
    valid "top dev_core extra"
    check_refused "reader: a top line with 3 fields" "a top line has 2 fields"
    valid "top other"
    check_refused "reader: two top lines" "a second top line \(the first is line 2\): other"
    mk "param DW integer 8 open" "port input a_i - -"
    check_refused "reader: no top line" "holds no top line"
    mk "# only a comment"
    check_refused "reader: no record at all" "holds no top line"
    valid "param X integer 1 open SECRET_MARK"
    check_refused "reader: a param line with 6 fields" "a param line has 5 fields: param$"
    expect_no_grep "reader: the message holds no other field of the line" "SECRET_MARK" "$TMP/se"
    valid "param X integer 1"
    check_refused "reader: a param line with 4 fields" "a param line has 5 fields"
    valid "port input x_i 3"
    check_refused "reader: a port line with 4 fields" "a port line has 5 fields"

    # Names
    for name in 1abc a-b 'a$b' '\abc' _ok_; do
        valid "port input $name - -"
        if [[ "$name" == _ok_ ]]; then
            check_ok "reader: a name that starts with _ is accepted"
        else
            check_refused "reader: name $name is no Verilog identifier" "not a Verilog identifier, or a keyword"
        fi
    done
    for kw in wire module uwire input integer endgenerate pulsestyle_ondetect; do
        valid "param $kw integer 1 fixed"
        check_refused "reader: keyword $kw as a name" "not a Verilog identifier, or a keyword: $kw\$"
    done
    valid "port input Wire - -" "port input logic - -"
    check_ok "reader: Wire (another letter case) and logic (no Verilog-2001 keyword) are names"
    valid "top module"
    check_refused "reader: keyword as the top" "a second top line|not a Verilog identifier"
    mk "top module"
    check_refused "reader: keyword as the only top" "not a Verilog identifier, or a keyword: module"
    n255="a$(printf '%0254d' 0)"
    valid "port input $n255 - -"
    check_ok "reader: a name of 255 characters is accepted"
    valid "port input ${n255}b_TAIL_MARK - -"
    check_refused "reader: a name of 260 characters" "not a Verilog identifier"
    expect_grep "reader: a long field is cut after 64 characters" "a0{63}\.\.\.\$" "$TMP/se"
    expect_no_grep "reader: the cut field does not show its end" "TAIL_MARK" "$TMP/se"

    # Duplicates
    valid "param DW integer 8 fixed"
    check_refused "reader: a parameter twice" "the name of line 3 again.*: DW"
    valid "port input clk - -"
    check_refused "reader: a port twice" "the name of line 10 again.*: clk"
    valid "port input N - -"
    check_refused "reader: a port with the name of a parameter" "the name of line 4 again.*: N"
    valid "port input CLK - -"
    check_refused "reader: two names that differ only in letter case" "compared without letter case.*: CLK"
    valid "port input dev_core - -"
    check_ok "reader: a port may have the name of the top"

    # Types and defaults
    valid "param X int 1 open"
    check_refused "reader: an unknown type" "unknown parameter type: int"
    valid "param X integer 1 closed"
    check_refused "reader: a state other than open or fixed" "not open or fixed: closed"
    for d in 2147483647 -2147483648 0 -1 7; do
        valid "param X integer $d open"; check_ok "reader: integer default $d"
    done
    for d in 2147483648 -2147483649 007 -0 1e3 +5 12345678901 ''; do
        valid "param X integer $d open"
        if [[ -z "$d" ]]; then
            check_refused "reader: integer without a default" "a param line has 5 fields"
        else
            check_refused "reader: integer default $d" "not an integer default"
        fi
    done
    for d in 2.5 -0.125 1e3 1.5E-07 2.500000 3; do
        valid "param X real $d open"; check_ok "reader: real default $d"
    done
    for d in 1. .5 abc 1e 0x10 "1.5$(printf '%064d' 0)"; do
        valid "param X real $d open"
        check_refused "reader: real default ${d:0:12}" "not a real default"
    done
    for d in "1'd1" "1'd0" "32'd4294967295" "62'd4611686018427387903" "8'hff" "8'sh80" "3'h7" "5'h1f" "8'b0101xz10" "8'sb11111110" "900'b$(printf '%0900d' 0)" "1024'h$(printf '%0256d' 0)"; do
        valid "param X vector $d open"; check_ok "reader: vector default ${d:0:20}"
    done
    for d in "1'd2" "32'd4294967296" "62'd4611686018427387904" "63'd1" "8'sd3" "8'h1ff" "8'hf" "3'h8" "5'h2f" "8'hzz" "8'hFF" "8'b0101" "8'b01012222" "0'd0" "8'D10" "1025'h$(printf '%0257d' 0)" "8'd010" "8'h" "08'd1" "8" "8'd9300000000000000000" "62'd9223372036854775808"; do
        valid "param X vector $d open"
        check_refused "reader: vector default ${d:0:20}" "not a vector default"
    done
    for d in '"fast"' '""' '"a/b.c:d"' "\"it's\""; do
        valid "param X string $d open"; check_ok "reader: string default $d"
    done
    for d in '"a\b"' '"ab' 'ab' '"a"b"' '"'; do
        valid "param X string $d open"
        check_refused "reader: string default $d" "not a string default"
    done
    valid 'param X string "a#b" open'
    check_refused "reader: # in a string starts a comment" "a param line has 5 fields"
    # The default of the type other is always - (the tool writes no
    # value of such a type: it can be a name of the design).
    for d in true "'1'" '"a"' M_RUN 7; do
        valid "param X other $d fixed"
        check_refused "reader: type other with the default $d" "the default of the type other is -: $d\$"
    done
    valid "param X other - open"
    check_refused "reader: type other, open" "a parameter without a default \(-\) is fixed: X"
    valid "param X integer - fixed" "param Y vector - fixed" "param Z other - fixed"
    check_ok "reader: default - with fixed"
    valid "param X integer - open"
    check_refused "reader: default - with open" "a parameter without a default \(-\) is fixed: X"
    valid "param X float - fixed"
    check_refused "reader: default - with an unknown type" "unknown parameter type: float"

    # Ports
    valid "port in x_i - -"
    check_refused "reader: direction in" "not input, output, or inout: in"
    valid "port Input x_i - -"
    check_refused "reader: direction in another letter case" "not input, output, or inout: Input"
    valid "port input x_i - 0"
    check_refused "reader: - and a number" "a scalar port has - -, a vector port two bounds: x_i"
    valid "port input x_i 15 -"
    check_refused "reader: a number and -" "a scalar port has - -"
    valid "port input x_i 999999999 -999999999" "port input y_i 0 0"
    check_ok "reader: bounds of 9 digits and 0 0"
    valid "port input x_i 1234567890 0"
    check_refused "reader: a bound of 10 digits" "not an integer or an expression: 1234567890"
    valid "port input x_i 07 0"
    check_refused "reader: a bound with a leading zero" "not an integer or an expression: 07"
    valid "port input x_i -0 0"
    check_refused "reader: the bound -0" "not an integer or an expression: -0"

    # Expressions
    for e in "DW" "(DW)" "DW-1" "((2*DW)-1)" "DW/2-1" "(T_HOLD*0)" "DW+DW*3/2-0"; do
        valid "port output e_o $e 0"
        if [[ "$e" == "(T_HOLD*0)" ]]; then
            check_ok "reader: expression $e (the checker does not know the type of an open parameter)"
        else
            check_ok "reader: expression $e"
        fi
    done
    for e in "(DW-1" "DW-1)" "DW--1" "-DW" "DW-" "(DW)(N)" "DW*-1" "DW%2" "DW-01" "()" "DW**2" "f(DW)" "DW-1a" "DW<<1" "DW-(-1)"; do
        valid "port output e_o $e 0"
        check_refused "reader: expression $e" "not an integer or an expression"
    done
    deep="$(printf '%.0s(' $(seq 1 32))DW$(printf '%.0s)' $(seq 1 32))"
    valid "port output e_o $deep 0"
    check_ok "reader: 32 open parentheses"
    deep="($deep)"
    valid "port output e_o $deep 0"
    check_refused "reader: 33 open parentheses" "not an integer or an expression"
    valid "port output e_o (X-1) 0"
    check_refused "reader: an expression names a missing parameter" "the expression names no parameter of the file: X"
    valid "port output e_o (N-1) 0"
    check_refused "reader: an expression names a fixed parameter" "the expression names a fixed parameter: N"
    valid "port output e_o 0 (NOTE+1)"
    check_refused "reader: a right bound names a fixed parameter" "the expression names a fixed parameter: NOTE"
    valid "port output e_o (dw-1) 0"
    check_refused "reader: names in expressions keep their letter case" "the expression names no parameter of the file: dw"
    valid "port output e_o (wire-1) 0"
    check_refused "reader: a keyword in an expression" "not an integer or an expression"
    mk "port output e_o (P-1) 0" "top t" "param P integer 4 open"
    check_ok "reader: a parameter after the port that names it"

    # Element counts of a packed port (D4)
    for c in 4 1 4096 2x3 1x1x4096 4096x4096x4096 10x20x300; do
        valid "port output pk_o 15 0 $c"; check_ok "reader: element counts $c"
    done
    valid "port output pk_o (DW-1) 0 4" "port input pk_i 0 7 2x2" "port inout pk_b 0 0 8"
    check_ok "reader: element counts with an expression, an ascending element, 1-bit elements"
    for c in 0 4097 04 4x0 4x04 2x3x4x5 4X2 x4 4x 4xx2 4x-2 -4 +4 DW "(4)" "4*2" "N" "2xN" "4x(DW)" "1e3" "4.0"; do
        valid "port output pk_o 15 0 $c"
        check_refused "reader: element counts $c" "not element counts \(1 to 3 integers from 1 to 4096 joined by x\)"
    done
    valid "port output pk_o - - 4"
    check_refused "reader: element counts on a scalar" "a port with element counts has the two bounds of one element: pk_o"
    valid "port output pk_o 15 0 4 2"
    check_refused "reader: a port line with 7 fields" "a port line has 5 fields, or 6 with element counts: port"
    valid "port output pk_o (N-1) 0 4"
    check_refused "reader: the element bounds name a fixed parameter" "the expression names a fixed parameter: N"
    mk "top t" "param DW vector 32'd16 open" $'port\toutput  pk_o (DW-1)   0\t2x3  # four' "port input c_i 3 0"
    rc=0
    bash "$CHECKER" records "$R" >"$TMP/rec" 2>"$TMP/se" || rc=$?
    expect_eq "reader: records of a port with element counts (normalized)" \
        "0|top t|param DW vector 32'd16 open|port output pk_o (DW-1) 0 2x3|port input c_i 3 0" \
        "$rc|$(tr '\n' '|' < "$TMP/rec" | sed 's/|$//')"

    # Usage
    rc=0; bash "$CHECKER" >/dev/null 2>"$TMP/se" || rc=$?
    expect_eq "reader: no argument" "1" "$rc"
    rc=0; bash "$CHECKER" show "$R" >/dev/null 2>"$TMP/se" || rc=$?
    expect_eq "reader: unknown sub-command" "1" "$rc"
    rc=0; bash "$CHECKER" check "" >/dev/null 2>"$TMP/se" || rc=$?
    expect_eq "reader: empty path" "1" "$rc"
fi

# ============================================================
# The tool (Vivado)
# ============================================================

# fixture <path>: write the file from stdin.
fixture() { mkdir -p "$(dirname "$1")"; cat > "$1"; }

# case_dir <name>: a fresh directory with work/.
case_dir() {
    local d="$TMP/case_$1"
    rm -rf "$d"
    mkdir -p "$d/work" "$d/plain"
    printf '%s' "$d"
}

# args <dir> <line...>: the argument file, with out, work, messages.
args() {
    local d="$1"
    shift
    {
        printf '%s\n' "$@"
        printf 'out %s\nwork %s\nmessages %s\n' "$d/work/top.conf" "$d/work" "$d/messages.txt"
    } > "$d/args.txt"
}

# run_tool <dir>: run the tool; RC is its exit status.
RC=0
run_tool() {
    local d="$1"
    RC=0
    ( cd "$d" && RTL_VIVADO_LOG_DIR="$TMP/logs" "$WS/common/scripts/run_vivado.sh" \
        -mode batch -notrace -source "$WS/common/tcl/hdl_top_info.tcl" \
        -tclargs "$d/args.txt" ) > "$d/tool.out" 2>&1 || RC=$?
    cp "$d/messages.txt" "$OUT" 2>/dev/null || echo "(no messages file)" > "$OUT"
}

# last_result <dir>: the last line of the messages file.
last_result() { tail -n 1 "$1/messages.txt" 2>/dev/null; }

# conf_body <dir>: the records of the written file, comments removed,
# one per line joined with |.
conf_body() {
    bash "$CHECKER" records "$1/work/top.conf" 2>/dev/null | tr '\n' '|' | sed 's/|$//'
}

if want sv; then
    if [[ "$HAVE_VV" != 1 ]]; then
        for name in "sv: written" "sv: records" "sv: packed ports" "sv: comments" "sv: messages" \
            "sv: no source line" "sv: no other name" "sv: code read in place" \
            "sv: a package of the code read in place"; do
            not_tested "$name"
        done
    else
        D="$(case_dir sv)"
        fixture "$D/plain/include/dev_defs.svh" <<'EOF'
`ifndef DEV_DEFS_SVH
`define DEV_DEFS_SVH
`define DEV_WORD_W 32
`endif
EOF
        fixture "$D/plain/u_dev_001.sv" <<'EOF'
//////////////////////////////////////////////////////////////////////////////
// Module       : dev_core
// Engineer     : <engineer>
// Create Date  : 2026-12-16
// Revision     : 1.00
// Clock/Reset  : clk / rstn (asynchronous, active low)
// Dependencies :
//   dev_core
//     dev_sub
//////////////////////////////////////////////////////////////////////////////
`timescale 1ns/1ps
`include "dev_defs.svh"
`default_nettype none

(* dev_note = "kept" *)
module dev_core #(
    // Data
    parameter int unsigned  DW      = 16,       // data width, bits
    parameter int unsigned  N       = 4,        // channels
    // Timing, ns
    parameter real          T_HOLD  = 2.5,
    // Misc
    parameter logic [7:0]   ID_CODE = 8'hA5,
    parameter bit           EN      = 1'b1,
    parameter string        MODE    = "fast",
    parameter int unsigned  ID      = 3
) (
    // Global Signal
    input  wire logic                   clk,
    input  wire logic                   rstn,
    // Native IF
    input  wire logic [DW-1:0]          d_i,
    output logic [$clog2(N)-1:0]        idx_o,
    output logic [N-1:0][DW-1:0]        arr_o,
    output logic [1:0][2:0][3:0]        cube_o,
    output logic [0:1][3:0]             asc_o,
    output logic [`DEV_WORD_W-1:0]      w_o,
    output logic                        busy_o
);
    if (DW > 64) begin : g_chk_dw
        $error("DW above 64 is not supported");
        dev_core_unsupported_dw u_unsupported ();
    end

    logic [DW-1:0] reg_d;
    always_ff @(posedge clk or negedge rstn)
        if (!rstn) reg_d <= '0;
        else       reg_d <= d_i;
    assign idx_o = '0;
    assign arr_o = {N{reg_d}};
    assign cube_o = '0;
    assign asc_o = '0;
    assign w_o   = {ID_CODE, 24'd0};

    dev_sub #(.DW(DW)) u_dev_sub (.clk(clk), .d_i(reg_d), .t_o(busy_o));
endmodule

`default_nettype wire
EOF
        fixture "$D/plain/u_dev_002.sv" <<'EOF'
`timescale 1ns/1ps
`default_nettype none

module dev_sub #(
    parameter int unsigned DW = 8
) (
    input  wire logic          clk,
    input  wire logic [DW-1:0] d_i,
    output logic               t_o
);
    always_ff @(posedge clk) t_o <= ^d_i;
endmodule

`default_nettype wire
EOF
        args "$D" "lang v_src" "file $D/plain/u_dev_001.sv" "file $D/plain/u_dev_002.sv" \
            "incdir $D/plain/include" "label u_dev_top.conf"
        run_tool "$D"
        expect_eq "sv: written (exit 0, last line)" "0|[RESULT] written" "$RC|$(last_result "$D")"
        expect_eq "sv: records (DW and N change ports: fixed; the others open; ID not found; the attribute left out; packed ports with element counts, an ascending one as one vector)" \
            "top dev_core|param DW vector 32'd16 fixed|param EN vector 1'd1 open|param ID_CODE vector 8'd165 open|param MODE string \"fast\" open|param N vector 32'd4 fixed|param T_HOLD real 2.500000 open|port output arr_o 15 0 4|port output asc_o 7 0|port output busy_o - -|port input clk - -|port output cube_o 3 0 2x3|port input d_i 15 0|port output idx_o 1 0|port input rstn - -|port output w_o 31 0" \
            "$(conf_body "$D")"
        expect_grep "sv: an ascending packed port: warning, written whole" \
            "^\[WARNING\] Port asc_o is a packed array whose outer dimensions are not all of the form \[n-1:0\] \(for example \[0:n-1\] or \[n:1\]\): it is written as one vector of its total width, and the wrapper keeps it whole\.\$" "$D/messages.txt"
        expect_no_grep "sv: no such warning for the [n-1:0] packed ports" "^\[WARNING\] Port (arr_o|cube_o) " "$D/messages.txt"
        cp "$D/work/top.conf" "$OUT" 2>/dev/null
        expect_grep "sv: comments name the test values (DW at 32'd8 and 32'd32)" \
            "^param DW vector 32'd16 fixed  # tested at 32'd8 and 32'd32: changes arr_o, d_i\$" "$D/work/top.conf"
        expect_grep "sv: comments name the test values (EN, one other value)" \
            "^param EN vector 1'd1 open  # tested at 1'd0: no port changes\$" "$D/work/top.conf"
        expect_grep "sv: T7 request for DW names its ports" \
            "^\[WARNING\] Parameter DW is fixed .*changes the width of arr_o, d_i\.\$" "$D/messages.txt"
        expect_grep "sv: T7 request for N names its ports and the element counts it changes" \
            "^\[WARNING\] Parameter N is fixed .*changes the width of idx_o; at the test values it changes the element counts of arr_o, which the file holds as numbers only\.\$" "$D/messages.txt"
        expect_grep "sv: the comment of N names both ports" \
            "^param N vector 32'd4 fixed  # tested at 32'd2 and 32'd8: changes arr_o, idx_o\$" "$D/work/top.conf"
        expect_grep "sv: T7 says what to do (expression, open, make encryption, make ip)" \
            "write the widths of those ports as expressions of it.*set it to open, run make encryption on the whole IP directory again.*then run make ip" "$D/messages.txt"
        expect_grep "sv: the attribute is counted, not named" \
            "^\[INFO\] 1 property\(ies\) of the top instance took no value" "$D/messages.txt"
        no_source_line "sv: no source line in the file" "$D/work/top.conf" \
            "$D/plain/u_dev_001.sv" "$D/plain/u_dev_002.sv" "$D/plain/include/dev_defs.svh"
        hits=""
        for t in dev_sub u_dev_sub reg_d dev_note kept g_chk_dw DEV_WORD_W dev_defs u_dev_00 dev_core_unsupported "param ID "; do
            if grep -qE -- "$t" "$D/work/top.conf" "$D/messages.txt"; then hits="$hits [$t]"; fi
        done
        expect_eq "sv: no other name of the design in the file or the messages" "" "$hits"
        expect_absent "sv: no .part file is left" "$D/work/top.conf.part"
        rc=0; bash "$CHECKER" check "$D/work/top.conf" >"$OUT" 2>&1 || rc=$?
        expect_eq "sv: the reader accepts the file" "0" "$rc"

        # A top that needs the code read in place: a macro of a header
        # in an include directory of the shared code in a port width, a
        # function of a header included before endmodule in a port
        # width (the clog2_w pattern), and an instance of a shared
        # module (its file a source), with `default_nettype none.
        D="$(case_dir shr)"
        fixture "$D/shared/include/dev_shdefs.svh" <<'EOF'
`ifndef DEV_SHDEFS_SVH
`define DEV_SHDEFS_SVH
`define DEV_SH_W 6
`endif
EOF
        fixture "$D/shared/include/dev_shfunc.svh" <<'EOF'
function automatic int unsigned dev_clog2w(input int unsigned n);
    int unsigned r;
    r = 0;
    while ((1 << r) < n) r = r + 1;
    return (r < 1) ? 1 : r;
endfunction
EOF
        fixture "$D/shared/u_sy_001.sv" <<'EOF'
`timescale 1ns/1ps
`include "dev_shdefs.svh"
`default_nettype none

module dev_sync #(
    parameter int unsigned STAGES = 2
) (
    input  wire logic clk,
    input  wire logic rstn,
    output logic      rstn_o
);
    logic [STAGES-1:0] ff_r;
    always_ff @(posedge clk or negedge rstn)
        if (!rstn) ff_r <= '0;
        else       ff_r <= {ff_r[STAGES-2:0], 1'b1};
    assign rstn_o = ff_r[STAGES-1];
endmodule

`default_nettype wire
EOF
        fixture "$D/plain/u_sr_001.sv" <<'EOF'
`timescale 1ns/1ps
`include "dev_shdefs.svh"
`default_nettype none

module dev_shr #(
    parameter int unsigned N = 5
) (
    input  wire logic                  clk,
    input  wire logic                  rstn,
    input  wire logic [`DEV_SH_W-1:0]  d_i,
    output logic [dev_clog2w(N)-1:0]   idx_o,
    output logic                       rstn_o
);
    dev_sync u_dev_sync (.clk(clk), .rstn(rstn), .rstn_o(rstn_o));
    assign idx_o = d_i[dev_clog2w(N)-1:0];
`include "dev_shfunc.svh"
endmodule

`default_nettype wire
EOF
        for spec in "top dev_shr|TOP given" "|without TOP"; do
            topline="${spec%%|*}"
            args "$D" "lang v_src" "file $D/plain/u_sr_001.sv" "source $D/shared/u_sy_001.sv" \
                "incdir $D/shared/include" ${topline:+"$topline"}
            run_tool "$D"
            expect_eq "sv: code read in place, ${spec#*|}: written" "0|[RESULT] written" "$RC|$(last_result "$D")"
            expect_eq "sv: code read in place, ${spec#*|}: records (the macro, the function, the shared module)" \
                "top dev_shr|param N vector 32'd5 fixed|port input clk - -|port input d_i 5 0|port output idx_o 2 0|port input rstn - -|port output rstn_o - -" \
                "$(conf_body "$D")"
        done
        no_source_line "sv: code read in place: no source line in the file" "$D/work/top.conf" \
            "$D/plain/u_sr_001.sv" "$D/shared/u_sy_001.sv" "$D/shared/include/dev_shdefs.svh" \
            "$D/shared/include/dev_shfunc.svh"
        hits=""
        for t in dev_sync u_dev_sync STAGES ff_r DEV_SH_W dev_shdefs dev_clog2w dev_shfunc; do
            if grep -qE -- "$t" "$D/work/top.conf" "$D/messages.txt"; then hits="$hits [$t]"; fi
        done
        expect_eq "sv: code read in place: no name of it in the file or the messages" "" "$hits"

        # A package of the code read in place (a source), which the top
        # imports in its module header: TOP given and not.
        D="$(case_dir spkg)"
        fixture "$D/shared/u_sp_001.sv" <<'EOF'
package dev_spkg;
    localparam int unsigned DEV_SW = 5;
    typedef logic [DEV_SW-1:0] dev_sword_t;
endpackage
EOF
        fixture "$D/plain/u_si_001.sv" <<'EOF'
`default_nettype none
module dev_simp
    import dev_spkg::*;
(
    input  wire logic [DEV_SW-1:0] c_i,
    output dev_sword_t             c_o
);
    assign c_o = c_i;
endmodule
`default_nettype wire
EOF
        for spec in "top dev_simp|TOP given" "|without TOP"; do
            topline="${spec%%|*}"
            args "$D" "lang v_src" "file $D/plain/u_si_001.sv" "source $D/shared/u_sp_001.sv" \
                ${topline:+"$topline"}
            run_tool "$D"
            expect_eq "sv: a package of the code read in place, ${spec#*|}: written" \
                "0|[RESULT] written" "$RC|$(last_result "$D")"
            expect_eq "sv: a package of the code read in place, ${spec#*|}: records" \
                "top dev_simp|port input c_i 4 0|port output c_o 4 0" "$(conf_body "$D")"
            expect_no_grep "sv: a package of the code read in place, ${spec#*|}: not named in the file" \
                "dev_spkg|DEV_SW|dev_sword_t" "$D/work/top.conf"
            expect_no_grep "sv: a package of the code read in place, ${spec#*|}: not named in the messages" \
                "dev_spkg|DEV_SW|dev_sword_t" "$D/messages.txt"
        done
    fi
fi

if want cand; then
    if [[ "$HAVE_VV" != 1 ]]; then
        for name in "cand: two candidates" "cand: TOP given" "cand: earlier file refused" \
            "cand: TOP of the code read in place" "cand: TOP that exists nowhere" \
            "cand: a top module that imports a package" \
            "cand: a package of the code read in place (VHDL), TOP in upper case" \
            "cand: no candidate" "cand: bad TOP" "cand: bad argument file"; do
            not_tested "$name"
        done
    else
        D="$(case_dir two)"
        fixture "$D/plain/u_ab_001.sv" <<'EOF'
`default_nettype none
module dev_a (input wire logic a_i, output logic a_o);
    assign a_o = a_i;
endmodule
`default_nettype wire
EOF
        fixture "$D/plain/u_ab_002.sv" <<'EOF'
`default_nettype none
module dev_b #(parameter int unsigned W = 2) (input wire logic [W-1:0] b_i, output logic b_o);
    assign b_o = ^b_i;
endmodule
`default_nettype wire
EOF
        echo "keep" > "$D/work/top.conf"
        args "$D" "lang v_src" "file $D/plain/u_ab_001.sv" "file $D/plain/u_ab_002.sv"
        run_tool "$D"
        expect_eq "cand: two candidates: not written (exit 2) with TOP=" \
            "2|[RESULT] not_written: 2 top candidates among the files of the run: give TOP=<module>" \
            "$RC|$(last_result "$D")"
        expect_eq "cand: two candidates: an existing file is not touched" "keep" "$(cat "$D/work/top.conf")"
        expect_no_grep "cand: two candidates: no candidate is named" "dev_a|dev_b" "$D/messages.txt"

        printf 'top dev_b\nport input b_i (W-1) 0\n' > "$D/old.conf"
        args "$D" "lang v_src" "file $D/plain/u_ab_001.sv" "file $D/plain/u_ab_002.sv" "top dev_b" \
            "old $D/old.conf"
        run_tool "$D"
        expect_eq "cand: TOP given: written" "0|[RESULT] written" "$RC|$(last_result "$D")"
        expect_eq "cand: TOP given: records" \
            "top dev_b|param W vector 32'd2 fixed|port input b_i 1 0|port output b_o - -" "$(conf_body "$D")"
        expect_grep "cand: an earlier file that the reader refuses: warning, nothing taken over" \
            "^\[WARNING\] The earlier file is refused by the reader \(.*expression names no parameter of the file: W\); its hand edits are not taken over\.\$" "$D/messages.txt"

        # TOP must be defined in a design file of the run: a module of
        # the code read in place, or a name that exists nowhere, gives
        # no file.
        fixture "$D/shared/u_sh_001.sv" <<'EOF'
`default_nettype none
module dev_shared #(parameter int unsigned SW = 3) (input wire logic [SW-1:0] s_i, output logic s_o);
    assign s_o = &s_i;
endmodule
`default_nettype wire
EOF
        echo "keep" > "$D/work/top.conf"
        for spec in "dev_shared|a module of the code read in place" "dev_none|a name that exists nowhere"; do
            args "$D" "lang v_src" "file $D/plain/u_ab_001.sv" "file $D/plain/u_ab_002.sv" \
                "source $D/shared/u_sh_001.sv" "top ${spec%%|*}"
            run_tool "$D"
            expect_eq "cand: TOP is ${spec#*|}: not written (exit 2)" \
                "2|[RESULT] not_written: TOP names no module or entity of the design files of the run (shared code, DEPS, and the other language directory do not count)" \
                "$RC|$(last_result "$D")"
            expect_eq "cand: TOP is ${spec#*|}: an existing file is not touched" "keep" "$(cat "$D/work/top.conf")"
            expect_no_grep "cand: TOP is ${spec#*|}: no name in the messages" "dev_shared|dev_none|SW|s_i" "$D/messages.txt"
        done

        # A top module that imports a package of the run: the package
        # is no candidate (measured), so no TOP is needed. Its file
        # sorts after the one of the top (<ip>.sv, <ip>_pkg.sv): the
        # tool updates the compile order.
        D="$(case_dir pkg)"
        fixture "$D/plain/u_pg_001.sv" <<'EOF'
`default_nettype none
module dev_ptop
    import dev_pkg::*;
(
    input  wire logic [DEV_W-1:0] d_i,
    output logic                  p_o
);
    assign p_o = ^d_i;
endmodule
`default_nettype wire
EOF
        fixture "$D/plain/u_pg_002.sv" <<'EOF'
package dev_pkg;
    localparam int unsigned DEV_W = 4;
endpackage
EOF
        args "$D" "lang v_src" "file $D/plain/u_pg_001.sv" "file $D/plain/u_pg_002.sv"
        run_tool "$D"
        expect_eq "cand: a top module that imports a package of the run: written without TOP" \
            "0|[RESULT] written" "$RC|$(last_result "$D")"
        expect_eq "cand: a top module that imports a package of the run: records" \
            "top dev_ptop|port input d_i 3 0|port output p_o - -" "$(conf_body "$D")"
        expect_no_grep "cand: a top module that imports a package of the run: the package is not named" \
            "dev_pkg|DEV_W" "$D/work/top.conf"

        # A VHDL entity with a port of a type of a package of the code
        # read in place: the packager cannot read it, so the top is
        # measured as a SystemVerilog top. TOP in upper case is written
        # as the entity declares it (VHDL compares names without letter
        # case).
        D="$(case_dir vpkg)"
        fixture "$D/shared/u_vp_001.vhd" <<'EOF'
library ieee;
use ieee.std_logic_1164.all;

package dev_vpkg is
  constant C_VW : natural := 4;
  subtype dev_vword_t is std_logic_vector(C_VW - 1 downto 0);
end package dev_vpkg;
EOF
        fixture "$D/plain/u_vi_001.vhd" <<'EOF'
library ieee;
use ieee.std_logic_1164.all;
use work.dev_vpkg.all;

entity dev_vimp is
  port (
    v_i : in  dev_vword_t;
    v_o : out std_logic
  );
end entity dev_vimp;

architecture rtl of dev_vimp is
begin
  v_o <= v_i(0);
end architecture rtl;
EOF
        for spec in "top DEV_VIMP|TOP in upper case" "|without TOP"; do
            topline="${spec%%|*}"
            args "$D" "lang vhd_src" "file $D/plain/u_vi_001.vhd" "source $D/shared/u_vp_001.vhd" \
                ${topline:+"$topline"}
            run_tool "$D"
            expect_eq "cand: a package of the code read in place (VHDL), ${spec#*|}: written" \
                "0|[RESULT] written" "$RC|$(last_result "$D")"
            expect_eq "cand: a package of the code read in place (VHDL), ${spec#*|}: records (the name as declared)" \
                "top dev_vimp|port input v_i 3 0|port output v_o - -" "$(conf_body "$D")"
            expect_grep "cand: a package of the code read in place (VHDL), ${spec#*|}: the fallback says so" \
                "^\[INFO\] The IP packager could not read the VHDL top" "$D/messages.txt"
            expect_no_grep "cand: a package of the code read in place (VHDL), ${spec#*|}: not named in the file" \
                "dev_vpkg|C_VW|dev_vword_t" "$D/work/top.conf"
            expect_no_grep "cand: a package of the code read in place (VHDL), ${spec#*|}: not named in the messages" \
                "dev_vpkg|C_VW|dev_vword_t" "$D/messages.txt"
        done

        D="$(case_dir none)"
        fixture "$D/plain/u_pk_001.sv" <<'EOF'
// no module
EOF
        args "$D" "lang v_src" "file $D/plain/u_pk_001.sv"
        run_tool "$D"
        expect_eq "cand: no candidate: not written (exit 2) with TOP=" \
            "2|[RESULT] not_written: no top candidate among the files of the run: give TOP=<module>" \
            "$RC|$(last_result "$D")"
        expect_absent "cand: no candidate: no file" "$D/work/top.conf"

        # The tool names a package as a candidate (measured): the
        # elaboration fails, and the run asks for TOP= as well.
        fixture "$D/plain/u_pk_001.sv" <<'EOF'
package dev_pkg;
    localparam int unsigned DEV_W = 8;
endpackage
EOF
        run_tool "$D"
        expect_eq "cand: a package only: not written (exit 2), asks for TOP=" \
            "2|[RESULT] not_written: the elaboration of the top failed (a module of another place missing: give DEPS=<category>/<name> ...; another top: give TOP=<module>); see the log of the run" \
            "$RC|$(last_result "$D")"
        expect_no_grep "cand: a package only: the package is not named" "dev_pkg" "$D/messages.txt"

        args "$D" "lang v_src" "file $D/plain/u_pk_001.sv" "top 1bad"
        run_tool "$D"
        expect_eq "cand: a TOP that is no module name: not written (exit 2)" \
            "2|[RESULT] not_written: TOP is not a module name (a letter or _, then letters, digits, _)" \
            "$RC|$(last_result "$D")"

        args "$D" "lang verilog" "file $D/plain/u_pk_001.sv"
        run_tool "$D"
        expect_eq "cand: a bad argument file: error (exit 1)" \
            "1|[RESULT] error: lang is not v_src or vhd_src" "$RC|$(last_result "$D")"
    fi
fi

if want deps; then
    if [[ "$HAVE_VV" != 1 ]]; then
        for name in "deps: missing dependency" "deps: encrypted dependency" "deps: TOP of a dependency"; do
            not_tested "$name"
        done
    else
        D="$(case_dir deps)"
        fixture "$D/plain/u_ct_001.sv" <<'EOF'
`default_nettype none
module dev_ctop #(
    parameter int unsigned DW = 8
) (
    input  wire logic          clk,
    input  wire logic [DW-1:0] d_i,
    output logic               t_o
);
    dev_ext #(.DW(DW)) u_dev_ext (.clk(clk), .d_i(d_i), .t_o(t_o));
endmodule
`default_nettype wire
EOF
        fixture "$D/dep/u_ext_001.sv" <<'EOF'
`default_nettype none
module dev_ext #(
    parameter int unsigned DW = 4
) (
    input  wire logic          clk,
    input  wire logic [DW-1:0] d_i,
    output logic               t_o
);
    always_ff @(posedge clk) t_o <= ^d_i;
endmodule
`default_nettype wire
EOF
        cp "$D/dep/u_ext_001.sv" "$D/plain_ext.sv"
        echo "keep" > "$D/work/top.conf"
        args "$D" "lang v_src" "file $D/plain/u_ct_001.sv"
        run_tool "$D"
        expect_eq "deps: a missing dependency: not written (exit 2) with DEPS= and TOP=" \
            "2|[RESULT] not_written: the elaboration of the top failed (a module of another place missing: give DEPS=<category>/<name> ...; another top: give TOP=<module>); see the log of the run" \
            "$RC|$(last_result "$D")"
        expect_eq "deps: a missing dependency: an existing file is not touched" "keep" "$(cat "$D/work/top.conf")"
        expect_no_grep "deps: a missing dependency: the module is not named" "dev_ext" "$D/messages.txt"

        # The dependency, encrypted with the workspace key method.
        printf '%s\n' "$D/dep/u_ext_001.sv" > "$D/dep_list.txt"
        rc=0
        ( cd "$D" && RTL_VIVADO_LOG_DIR="$TMP/logs" "$WS/common/scripts/run_vivado.sh" -mode batch -notrace \
            -source "$WS/common/tcl/encrypt_hdl.tcl" -tclargs v_src "$D/dep_list.txt" "$D/dep" ) \
            > "$D/encrypt.out" 2>&1 || rc=$?
        if [[ "$rc" == 0 ]] && grep -q 'begin_protected' "$D/dep/u_ext_001.sv" &&
            ! grep -q 'module' "$D/dep/u_ext_001.sv"; then
            report ok "deps: the dependency is encrypted (fixture)"
        else
            tail -n 5 "$D/encrypt.out" > "$OUT"
            report fail "deps: the dependency is encrypted (fixture)"
        fi
        args "$D" "lang v_src" "file $D/plain/u_ct_001.sv" "dep $D/dep/u_ext_001.sv"
        run_tool "$D"
        expect_eq "deps: an encrypted dependency: written" "0|[RESULT] written" "$RC|$(last_result "$D")"
        expect_eq "deps: an encrypted dependency: records" \
            "top dev_ctop|param DW vector 32'd8 fixed|port input clk - -|port input d_i 7 0|port output t_o - -" \
            "$(conf_body "$D")"
        expect_no_grep "deps: an encrypted dependency: not named in the file or the messages" "dev_ext|u_ext" "$D/work/top.conf"
        expect_no_grep "deps: an encrypted dependency: not named in the messages" "dev_ext|u_ext" "$D/messages.txt"
        no_source_line "deps: no source line in the file" "$D/work/top.conf" "$D/plain/u_ct_001.sv" "$D/plain_ext.sv"
        cp "$D/work/top.conf" "$D/before.conf"
        args "$D" "lang v_src" "file $D/plain/u_ct_001.sv" "dep $D/dep/u_ext_001.sv" "top dev_ext"
        run_tool "$D"
        expect_eq "deps: TOP is the module of a dependency: not written (exit 2)" \
            "2|[RESULT] not_written: TOP names no module or entity of the design files of the run (shared code, DEPS, and the other language directory do not count)" \
            "$RC|$(last_result "$D")"
        if cmp -s "$D/before.conf" "$D/work/top.conf"; then
            report ok "deps: TOP is the module of a dependency: the existing file is unchanged"
        else
            report fail "deps: TOP is the module of a dependency: the existing file is unchanged"
        fi
    fi
fi

if want vhdl; then
    if [[ "$HAVE_VV" != 1 ]]; then
        for name in "vhdl: packager" "vhdl: integer range port" "vhdl: two entities" "vhdl: types" \
            "vhdl: fallback" "vhdl: array port" "vhdl: atomic write"; do
            not_tested "$name"
        done
    else
        D="$(case_dir vhdl)"
        fixture "$D/plain/u_vc_001.vhd" <<'EOF'
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity dev_vcore is
  generic (
    G_DW  : integer := 8;
    G_N   : natural := 3;
    G_P   : positive := 2;
    G_EN  : boolean := true;
    G_SL  : std_logic := '1';
    G_ID  : std_logic_vector(7 downto 0) := x"3C";
    G_R   : real := 1.5;
    G_S   : string := "abc"
  );
  port (
    clk   : in    std_logic;
    din   : in    std_logic_vector(G_DW-1 downto 0);
    dout  : out   std_logic_vector(2*G_DW-1 downto 0);
    prod  : out   std_logic_vector(G_P*G_DW-1 downto 0);
    half  : out   std_logic_vector(G_DW/2-1 downto 0);
    cnt   : out   unsigned(G_N-1 downto 0);
    asc   : in    std_logic_vector(0 to 3);
    bio   : inout std_logic_vector(3 downto 0);
    Flag  : out   std_logic
  );
end entity dev_vcore;

architecture rtl of dev_vcore is
  signal s_hidden : std_logic;
begin
  s_hidden <= '1' when G_EN else G_SL;
  dout <= din & din;
  prod <= (others => '0');
  half <= (others => '0');
  cnt  <= (others => '0');
  bio  <= (others => 'Z');
  Flag <= s_hidden;
end architecture rtl;
EOF
        # TOP in upper case: the file holds the name as the entity
        # declares it.
        printf 'top dev_vcore\nparam G_DW integer 8 open\nport input din (G_DW-1) 0\n' > "$D/old.conf"
        args "$D" "lang vhd_src" "file $D/plain/u_vc_001.vhd" "old $D/old.conf" "top DEV_VCORE"
        run_tool "$D"
        expect_eq "vhdl: packager: written" "0|[RESULT] written" "$RC|$(last_result "$D")"
        expect_eq "vhdl: packager: records (types, expressions, numbers of the elaboration; the name as declared)" \
            "top dev_vcore|param G_DW integer 8 open|param G_N integer 3 open|param G_P integer 2 open|param G_EN vector 1'd1 open|param G_SL vector 1'd1 open|param G_ID vector 8'd60 open|param G_R real 1.5 open|param G_S string \"abc\" open|port output Flag - -|port input asc 0 3|port inout bio 3 0|port input clk - -|port output cnt (G_N-1) 0|port input din (G_DW-1) 0|port output dout ((2*G_DW)-1) 0|port output half ((G_DW/2)-1) 0|port output prod ((G_P*G_DW)-1) 0" \
            "$(conf_body "$D")"
        expect_grep "vhdl: packager: an earlier file is not taken over" \
            "^\[INFO\] A VHDL top is written new" "$D/messages.txt"
        expect_no_grep "vhdl: packager: no internal name" "s_hidden|rtl\b" "$D/work/top.conf"
        no_source_line "vhdl: packager: no source line in the file" "$D/work/top.conf" "$D/plain/u_vc_001.vhd"
        expect_no_grep "vhdl: packager: no lines on hand edits in the comments (a VHDL top is written new)" \
            "opened by hand|hand edit|edit\)" "$D/work/top.conf"
        expect_no_grep "vhdl: packager: no fallback" "^\[INFO\] (The IP packager could not|The result of the IP packager)" \
            "$D/messages.txt"

        # A port of an integer range: the packager gives it 32 bits
        # without a width expression (measured), so its result differs
        # from the elaboration and the generics are measured.
        D="$(case_dir vrng)"
        fixture "$D/plain/u_vr_001.vhd" <<'EOF'
library ieee;
use ieee.std_logic_1164.all;

entity dev_vrng is
  generic (
    G_MAX : integer := 15;
    G_W   : integer := 8
  );
  port (
    clk   : in  std_logic;
    d_i   : in  std_logic_vector(G_W-1 downto 0);
    cnt_o : out integer range 0 to G_MAX
  );
end entity dev_vrng;

architecture rtl of dev_vrng is
begin
  cnt_o <= 3;
end architecture rtl;
EOF
        args "$D" "lang vhd_src" "file $D/plain/u_vr_001.vhd"
        run_tool "$D"
        expect_eq "vhdl: an integer range port: written" "0|[RESULT] written" "$RC|$(last_result "$D")"
        expect_eq "vhdl: an integer range port: records (G_MAX fixed, the numbers of the elaboration)" \
            "top dev_vrng|param G_MAX integer 15 fixed|param G_W integer 8 fixed|port input clk - -|port output cnt_o 3 0|port input d_i 7 0" \
            "$(conf_body "$D")"
        expect_grep "vhdl: an integer range port: the fallback says so" \
            "^\[INFO\] The result of the IP packager differs from the elaboration" "$D/messages.txt"
        expect_grep "vhdl: an integer range port: G_MAX is fixed because it changes cnt_o" \
            "^\[WARNING\] Parameter G_MAX is fixed .*cnt_o" "$D/messages.txt"

        # Two entities and TOP the second: the packager reads the first
        # (measured), so its result is not used.
        D="$(case_dir vtwo)"
        fixture "$D/plain/u_vt_001.vhd" <<'EOF'
library ieee;
use ieee.std_logic_1164.all;

entity dev_vea is
  generic (
    G_A : integer := 4
  );
  port (
    a_i : in  std_logic_vector(G_A-1 downto 0);
    a_o : out std_logic
  );
end entity dev_vea;

architecture rtl of dev_vea is
begin
  a_o <= a_i(0);
end architecture rtl;

library ieee;
use ieee.std_logic_1164.all;

entity dev_veb is
  generic (
    G_B : integer := 6;
    G_C : integer := 2
  );
  port (
    b_i : in  std_logic_vector(G_B-1 downto 0);
    c_i : in  std_logic_vector(G_C-1 downto 0);
    b_o : out std_logic
  );
end entity dev_veb;

architecture rtl of dev_veb is
begin
  b_o <= b_i(0) xor c_i(0);
end architecture rtl;
EOF
        args "$D" "lang vhd_src" "file $D/plain/u_vt_001.vhd" "top dev_veb"
        run_tool "$D"
        expect_eq "vhdl: two entities, TOP the second: written" "0|[RESULT] written" "$RC|$(last_result "$D")"
        expect_eq "vhdl: two entities, TOP the second: records of the second" \
            "top dev_veb|param G_B integer 6 fixed|param G_C integer 2 fixed|port input b_i 5 0|port output b_o - -|port input c_i 1 0" \
            "$(conf_body "$D")"
        expect_grep "vhdl: two entities, TOP the second: the fallback says so" \
            "^\[INFO\] The result of the IP packager differs from the elaboration" "$D/messages.txt"
        expect_no_grep "vhdl: two entities, TOP the second: nothing of the first entity in the file" \
            "dev_vea|G_A|a_i|a_o" "$D/work/top.conf"
        expect_no_grep "vhdl: two entities, TOP the second: nothing of the first entity in the messages" \
            "dev_vea|G_A|a_i|a_o" "$D/messages.txt"

        # Generics of types that the wrapper cannot pass on: the
        # warning names a standard type of VHDL, else a fixed phrase;
        # the default is always -.
        D="$(case_dir vtyp)"
        fixture "$D/plain/u_vy_001.vhd" <<'EOF'
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package dev_tpkg is
  constant C_DW : integer := 6;
  subtype dev_byte_t is integer range 0 to 255;
end package dev_tpkg;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.dev_tpkg.all;

entity dev_vtyp is
  generic (
    G_U   : unsigned(7 downto 0) := x"A5";
    G_CH  : character := 'x';
    G_BV  : bit_vector(3 downto 0) := "1010";
    G_BY  : dev_byte_t := 7;
    G_SLV : std_logic_vector(C_DW-1 downto 0) := "000011"
  );
  port (
    x_i : in  std_logic;
    y_o : out std_logic
  );
end entity dev_vtyp;

architecture rtl of dev_vtyp is
begin
  y_o <= not x_i;
end architecture rtl;
EOF
        args "$D" "lang vhd_src" "file $D/plain/u_vy_001.vhd"
        run_tool "$D"
        expect_eq "vhdl: types: written" "0|[RESULT] written" "$RC|$(last_result "$D")"
        expect_eq "vhdl: types: records (other types with the default -, declaration order)" \
            "top dev_vtyp|param G_U other - fixed|param G_CH other - fixed|param G_BV other - fixed|param G_BY other - fixed|param G_SLV vector 6'd3 open|port input x_i - -|port output y_o - -" \
            "$(conf_body "$D")"
        for spec in "G_U|unsigned" "G_CH|character" "G_BV|bit_vector" "G_BY|a type of the design"; do
            expect_grep "vhdl: types: the warning of ${spec%%|*} names its type as \"${spec#*|}\"" \
                "^\[WARNING\] Parameter ${spec%%|*} is fixed \(the wrapper leaves its default\): its type \(${spec#*|}\) cannot be passed on by the wrapper\.\$" \
                "$D/messages.txt"
        done
        expect_no_grep "vhdl: types: no name of the package, the subtype, or the constant in the file" \
            "dev_tpkg|dev_byte_t|C_DW" "$D/work/top.conf"
        expect_no_grep "vhdl: types: no name of the package, the subtype, or the constant in the messages" \
            "dev_tpkg|dev_byte_t|C_DW" "$D/messages.txt"

        # The fallback with an integer range port, an unsigned and an
        # enumeration generic: Vivado shows both generics as vectors (the
        # bits; the position of the literal), and a Verilog-2001 wrapper
        # passes such values on (measured), so they are open vectors.
        D="$(case_dir vfall)"
        fixture "$D/plain/u_vf_001.vhd" <<'EOF'
library ieee;
use ieee.std_logic_1164.all;

package dev_fpkg is
  type dev_mode_t is (M_IDLE, M_RUN, M_STOP);
  function f_bits (n : natural) return natural;
end package dev_fpkg;

package body dev_fpkg is
  function f_bits (n : natural) return natural is
    variable r : natural := 1;
  begin
    while 2**r < n loop
      r := r + 1;
    end loop;
    return r;
  end function f_bits;
end package body dev_fpkg;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.dev_fpkg.all;

entity dev_vfn is
  generic (
    G_K    : natural := 5;
    G_EN   : boolean := false;
    G_U    : unsigned(3 downto 0) := "0101";
    G_MODE : dev_mode_t := M_RUN
  );
  port (
    clk    : in  std_logic;
    lg     : out std_logic_vector(f_bits(G_K)-1 downto 0);
    q      : out std_logic;
    cnt_o  : out integer range 0 to 15;
    u_o    : out std_logic_vector(3 downto 0);
    m_o    : out std_logic_vector(1 downto 0)
  );
end entity dev_vfn;

architecture rtl of dev_vfn is
begin
  lg    <= (others => '0');
  q     <= '1' when G_EN else '0';
  cnt_o <= 0;
  u_o   <= std_logic_vector(G_U);
  m_o   <= std_logic_vector(to_unsigned(dev_mode_t'pos(G_MODE), 2));
end architecture rtl;
EOF
        args "$D" "lang vhd_src" "file $D/plain/u_vf_001.vhd"
        run_tool "$D"
        expect_eq "vhdl: fallback (a function in a port width): written" "0|[RESULT] written" "$RC|$(last_result "$D")"
        expect_eq "vhdl: fallback: records (G_K fixed, the boolean passed as one bit, the unsigned and the enumeration as vectors, the integer range port as its bits)" \
            "top dev_vfn|param G_EN vector 1'd0 open|param G_K integer 5 fixed|param G_MODE vector 2'd1 open|param G_U vector 4'd5 open|port input clk - -|port output cnt_o 3 0|port output lg 2 0|port output m_o 1 0|port output q - -|port output u_o 3 0" \
            "$(conf_body "$D")"
        expect_grep "vhdl: fallback: the boolean was tested at 1'd1" \
            "^param G_EN vector 1'd0 open  # tested at 1'd1: no port changes\$" "$D/work/top.conf"
        expect_grep "vhdl: fallback: the enumeration was tested at two other positions" \
            "^param G_MODE vector 2'd1 open  # tested at 2'd2 and 2'd0: no port changes\$" "$D/work/top.conf"
        expect_grep "vhdl: fallback: the unsigned was tested at two other values" \
            "^param G_U vector 4'd5 open  # tested at 4'd6 and 4'd10: no port changes\$" "$D/work/top.conf"
        expect_grep "vhdl: fallback: says so" "^\[INFO\] The IP packager could not read the VHDL top" "$D/messages.txt"
        expect_no_grep "vhdl: fallback: no way-4 request (a VHDL top is written new)" "To pass on a fixed parameter" "$D/messages.txt"
        expect_no_grep "vhdl: fallback: no name of the package, function, type, or literals in the messages" \
            "dev_fpkg|f_bits|dev_mode_t|M_IDLE|M_RUN|M_STOP" "$D/messages.txt"
        expect_no_grep "vhdl: fallback: no name of the package, function, type, or literals in the file" \
            "dev_fpkg|f_bits|dev_mode_t|M_IDLE|M_RUN|M_STOP" "$D/work/top.conf"

        D="$(case_dir varr)"
        fixture "$D/plain/u_va_001.vhd" <<'EOF'
library ieee;
use ieee.std_logic_1164.all;

package dev_apkg is
  type dev_arr_t is array (natural range <>) of std_logic_vector(7 downto 0);
end package dev_apkg;

library ieee;
use ieee.std_logic_1164.all;
use work.dev_apkg.all;

entity dev_varr is
  generic (
    G_W : integer := 4
  );
  port (
    clk : in  std_logic;
    arr : out dev_arr_t(3 downto 0);
    v   : out std_logic_vector(G_W-1 downto 0)
  );
end entity dev_varr;

architecture rtl of dev_varr is
begin
  arr <= (others => (others => '0'));
  v   <= (others => '0');
end architecture rtl;
EOF
        args "$D" "lang vhd_src" "file $D/plain/u_va_001.vhd"
        run_tool "$D"
        expect_eq "vhdl: an array port: written" "0|[RESULT] written" "$RC|$(last_result "$D")"
        expect_eq "vhdl: an array port: element counts (D4), measured as a SystemVerilog top" \
            "top dev_varr|param G_W integer 4 fixed|port output arr 7 0 4|port input clk - -|port output v 3 0" \
            "$(conf_body "$D")"
        expect_grep "vhdl: an array port: says so" \
            "^\[INFO\] The VHDL top has a port of an array type \(arr\): its generics are measured as those of a SystemVerilog top" "$D/messages.txt"
        expect_no_grep "vhdl: an array port: no name of the package or type" "dev_apkg|dev_arr_t" "$D/messages.txt"

        D="$(case_dir atomic)"
        fixture "$D/plain/u_kw_001.vhd" <<'EOF'
library ieee;
use ieee.std_logic_1164.all;

entity dev_kw is
  port (
    clk : in  std_logic;
    reg : out std_logic
  );
end entity dev_kw;

architecture rtl of dev_kw is
begin
  reg <= clk;
end architecture rtl;
EOF
        printf 'top old_top\nport input a_i - -\n' > "$D/work/top.conf"
        cp "$D/work/top.conf" "$D/before.conf"
        args "$D" "lang vhd_src" "file $D/plain/u_kw_001.vhd"
        run_tool "$D"
        expect_eq "vhdl: a port name the reader refuses (reg): not written (exit 2)" \
            "2|[RESULT] not_written: the records would not be accepted by the reader: [ERROR] Line 6 of top.conf: not a Verilog identifier, or a keyword: reg" \
            "$RC|$(last_result "$D")"
        if cmp -s "$D/before.conf" "$D/work/top.conf"; then
            report ok "vhdl: atomic write: the existing file is unchanged"
        else
            diff "$D/before.conf" "$D/work/top.conf" > "$OUT" 2>&1
            report fail "vhdl: atomic write: the existing file is unchanged"
        fi
        expect_absent "vhdl: atomic write: no .part file is left" "$D/work/top.conf.part"
    fi
fi

if want edit; then
    if [[ "$HAVE_VV" != 1 ]]; then
        for name in "edit: correct edit taken over" "edit: wrong edit dropped" "edit: element counts"; do
            not_tested "$name"
        done
    else
        D="$(case_dir edit)"
        fixture "$D/plain/u_ed_001.sv" <<'EOF'
`timescale 1ns/1ps
`default_nettype none

module dev_ed #(
    parameter int unsigned DW = 8,
    parameter int unsigned M  = 3,
    parameter int unsigned K  = 1
) (
    input  wire logic            clk,
    input  wire logic [DW-1:0]   d_i,
    output logic [M-1:0]         m_o,
    output logic [3:0][DW-1:0]   pk_o,
    output logic [2*DW-1:0]      w_o
);
    assign m_o = '0;
    assign pk_o = {4{d_i}};
    assign w_o = {d_i, d_i} ^ {(2*DW){K[0]}};
endmodule

`default_nettype wire
EOF
        fixture "$D/old.conf" <<'EOF'
top dev_ed
param DW vector 32'd8 open
param K vector 32'd1 open
param M vector 32'd3 open
port input clk - -
port input d_i (DW-1) 0
port output m_o (M-2) 0
port output pk_o (DW-1) 0 4
port output w_o (2*DW-1) 0
EOF
        args "$D" "lang v_src" "file $D/plain/u_ed_001.sv" "old $D/old.conf" "label u_ed_top.conf"
        run_tool "$D"
        expect_eq "edit: written" "0|[RESULT] written" "$RC|$(last_result "$D")"
        expect_eq "edit: the correct edits (DW, the element bounds of pk_o) are taken over, the wrong one (M) is not" \
            "top dev_ed|param DW vector 32'd8 open|param K vector 32'd1 open|param M vector 32'd3 fixed|port input clk - -|port input d_i (DW-1) 0|port output m_o 2 0|port output pk_o (DW-1) 0 4|port output w_o (2*DW-1) 0" \
            "$(conf_body "$D")"
        expect_grep "edit: the wrong port line is named in a warning" \
            "^\[WARNING\] Hand edit dropped: \"port output m_o \(M-2\) 0\": at the defaults it gives 1, 0 where the tool measured 2, 0\.\$" "$D/messages.txt"
        expect_grep "edit: the param line set open by hand is named in a warning" \
            "^\[WARNING\] Hand edit dropped: \"param M vector 32'd3 open\": at M=4 the port m_o has 3, 0, the file gives 2, 0; it stays fixed\.\$" "$D/messages.txt"
        expect_grep "edit: the edits taken over are named" \
            "^\[INFO\] Hand edits taken over from the earlier file: width expressions of d_i, pk_o, w_o; DW open\.\$" "$D/messages.txt"

        # The same file with an edit that is right at the default only,
        # and other element counts for pk_o.
        sed -e 's/^port input d_i (DW-1) 0$/port input d_i (DW\/2+3) 0/' \
            -e 's/^port output pk_o (DW-1) 0 4$/port output pk_o (DW-1) 0 2/' "$D/old.conf" > "$D/old2.conf"
        args "$D" "lang v_src" "file $D/plain/u_ed_001.sv" "old $D/old2.conf" "label u_ed_top.conf"
        run_tool "$D"
        expect_eq "edit: an expression right at the default only is dropped, and DW with it" \
            "top dev_ed|param DW vector 32'd8 fixed|param K vector 32'd1 open|param M vector 32'd3 fixed|port input clk - -|port input d_i 7 0|port output m_o 2 0|port output pk_o 7 0 4|port output w_o 15 0" \
            "$(conf_body "$D")"
        expect_grep "edit: a line with other element counts is dropped and named" \
            "^\[WARNING\] Hand edit dropped: \"port output pk_o \(DW-1\) 0 2\": the tool measured the element counts 4\.\$" "$D/messages.txt"
        expect_grep "edit: the expression right at the default only is named" \
            "^\[WARNING\] Hand edit dropped: \"port input d_i \(DW/2\+3\) 0\": at DW=4 it gives 5, 0 where the tool measured 3, 0\.\$" "$D/messages.txt"
        expect_grep "edit: an expression that names a dropped parameter goes too" \
            "^\[WARNING\] Hand edit dropped: \"port output w_o \(2\*DW-1\) 0\": DW is no open parameter\.\$" "$D/messages.txt"
    fi
fi

# ============================================================
# Summary
# ============================================================

echo
echo "Top Information Test ($PART_ARG): $PASS passed, $FAIL failed, $SKIP not tested"
if (( FAIL > 0 )); then
    exit 1
fi
