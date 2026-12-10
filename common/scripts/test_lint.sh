#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Workspace Lint Regression Test
# ============================================================
# Usage: make test-lint
#
# Runs make lint (common/make/ip.mk, common/scripts/run_lint.sh)
# in a temporary copy of the workspace (Makefile, common/) with
# its own local/env.sh and tiny .sv fixtures generated at
# runtime: an IP whose sources are in the workspace
# src/hdl/private/v_src/peripheral/<ip>/ (HDL_KIND private,
# HDL_CATEGORY peripheral) with shared code in
# src/hdl/private/v_src/common/. The real workspace, src/,
# ip_projects/, and local/env.sh are never read for sources or
# modified. The
# Verilator binary is taken from the real local/env.sh; without
# it, the tool-dependent cases are NOT TESTED. Fake Verilator
# scripts cover the version, exit code, and masking cases.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tool in make cksum; do
    command -v "$tool" >/dev/null 2>&1 ||
        { echo "[ERROR] $tool not found."; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_lint_test.XXXXXX")" ||
    { echo "[ERROR] Cannot create a temporary directory."; exit 1; }
cleanup() {
    if [[ -n "$TMP" && -d "$TMP" ]]; then
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT

unset HDL_TOP HDL_FILES LINT_DEFINES MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
# The project Makefile variables and those of make ip (CR-B-003,
# CR-B-004).
unset HDL_KIND HDL_CATEGORY CATEGORY KIND NAME PART LOCAL

WS="$TMP/ws"
IP="$WS/ip_projects/private/peripheral/t_lint"
# Sources of t_lint and shared code (workspace src/hdl, B1, B4).
SRC="$WS/src/hdl/private/v_src/peripheral/t_lint"
CMN="$WS/src/hdl/private/v_src/common"
# $SRC as seen from the project directory.
S="../../../../src/hdl/private/v_src/peripheral/t_lint"
S_RE='\.\./\.\./\.\./\.\./src/hdl/private/v_src/peripheral/t_lint'
LOG="$IP/reports/lint/lint.log"
SUMMARY="$IP/reports/lint/SUMMARY.md"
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
    echo "[NOT TESTED] $1 (Verilator not available)"
    SKIP=$((SKIP+1))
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
    if grep -qE -- "$2" "$3" 2>"$OUT"; then
        report ok "$1"
    else
        { echo "pattern: $2"; echo "file   : $3"; } >"$OUT"
        report fail "$1"
    fi
}

# expect_no_fixed <name> <string> <file>
expect_no_fixed() {
    if grep -qF -- "$2" "$3" 2>/dev/null; then
        grep -nF -- "$2" "$3" >"$OUT"
        report fail "$1"
    else
        report ok "$1"
    fi
}

lint() { make -C "$IP" --no-print-directory lint "$@"; }

# Count of a type in the "Warnings by Type" table, 0 if absent.
type_count() {
    local n
    n="$(grep -F "| $1 | " "$SUMMARY" | head -n 1 | sed 's/.* | \([0-9][0-9]*\) |$/\1/')"
    printf '%s' "${n:-0}"
}

summary_field() {
    sed -n "s/^- $1 *: //p" "$SUMMARY" | head -n 1
}

reports_checksum() {
    (cd "$IP/reports/lint" && find . -type f | sort | while IFS= read -r f; do cksum "$f"; done)
}

# SUMMARY.md without the Date line.
summary_nodate() {
    grep -v '^- Date ' "$SUMMARY"
}

# ============================================================
# Setup
# ============================================================

echo "[INFO] Temporary workspace: $TMP"

mkdir -p "$WS/local" "$SRC/include" "$CMN/include" \
    "$IP/src/hdl/enc/v_src" "$IP/reports/lint" "$WS/projects/t_sys" \
    "$TMP/outside" "$TMP/bin" "$TMP/home_real"
cp "$RTL_ROOT/Makefile" "$WS/"
cp -R "$RTL_ROOT/common" "$WS/"
# Physical paths, as run_lint.sh sees them.
TMP_P="$(cd "$TMP" && pwd -P)"
WS_P="$TMP_P/ws"
IP_P="$WS_P/ip_projects/private/peripheral/t_lint"

# Verilator from the real machine configuration. Only these two
# values are read; the subshell keeps every other setting out.
VL_ENABLE=0
VL_BIN=""
if [[ -f "$RTL_ROOT/local/env.sh" ]]; then
    VL_CFG="$( (source "$RTL_ROOT/local/env.sh" >/dev/null 2>&1
        printf '%s\n%s\n' "${ENABLE_VERILATOR:-0}" "${RTL_VERILATOR_BIN:-}") )"
    VL_ENABLE="$(printf '%s\n' "$VL_CFG" | sed -n 1p)"
    VL_BIN="$(printf '%s\n' "$VL_CFG" | sed -n 2p)"
fi
HAVE_VL=0
if [[ "$VL_ENABLE" == 1 && -n "$VL_BIN" ]] && command -v "$VL_BIN" >/dev/null 2>&1; then
    HAVE_VL=1
    echo "[INFO] Verilator: $VL_BIN"
else
    echo "[INFO] Verilator not available: tool-dependent cases are NOT TESTED."
fi

# Machine configuration of the temporary workspace.
write_env() {
    sed -e '/^export ENABLE_VERILATOR=/d' -e '/^export RTL_VERILATOR_BIN=/d' \
        -e 's/@ENABLE_[A-Z_]*@/0/' -e 's/@[A-Z_]*@//' \
        "$WS/common/templates/env.sh.example" > "$WS/local/env.sh"
    printf 'export ENABLE_VERILATOR=%s\n' "$1" >> "$WS/local/env.sh"
    printf 'export RTL_VERILATOR_BIN=%q\n' "${2-$VL_BIN}" >> "$WS/local/env.sh"
}
write_env "$HAVE_VL"

# Fake shared code (src/hdl/private/v_src/common).
cat > "$CMN/include/t_defs.svh" <<'EOF'
`ifndef T_DEFS_SVH
`define T_DEFS_SVH
`define T_W 8
`endif
EOF
cat > "$CMN/include/t_cwarn.svh" <<'EOF'
function automatic logic [3:0] c_trunc(input logic [7:0] v);
    return v;
endfunction
EOF
cat > "$CMN/c_sub.sv" <<'EOF'
`default_nettype none
module c_sub (
    input  wire logic             clk,
    input  wire logic [`T_W-1:0]  d_i,
    output logic      [`T_W-1:0]  q_o
);
    always_ff @(posedge clk) q_o <= d_i;
endmodule
`default_nettype wire
EOF

# Include directory of the IP (src/hdl/private/v_src/peripheral/t_lint).
cat > "$SRC/include/t_local.svh" <<'EOF'
`define T_LOCAL_ONE 1'b1
EOF
cat > "$SRC/include/t_lwarn.svh" <<'EOF'
function automatic logic [1:0] l_trunc(input logic [5:0] v);
    return v;
endfunction
EOF
cat > "$SRC/include/t_err.svh" <<'EOF'
function automatic logic e_bad(input logic v)
    return v
endfunction
EOF
cp "$SRC/include/t_lwarn.svh" "$SRC/include/t_abswarn.svh"

# Clean design: shared header, project header, shared submodule.
# LINT_T_DEF adds one unused, undriven signal (UNUSEDSIGNAL; the
# name must not match the Verilator default unused regexp *unused*).
cat > "$SRC/t_top.sv" <<'EOF'
`include "t_defs.svh"
`include "t_local.svh"
`default_nettype none
module t_top (
    input  wire logic             clk,
    input  wire logic [`T_W-1:0]  d_i,
    output logic      [`T_W-1:0]  q_o,
    output logic                  one_o
);
`ifdef LINT_T_DEF
    logic dbg_sig;
`endif
    assign one_o = `T_LOCAL_ONE;
    c_sub u_c_sub (.clk(clk), .d_i(d_i), .q_o(q_o));
endmodule
`default_nettype wire
EOF

# Known warnings: UNUSEDSIGNAL in the top, WIDTHTRUNC and two
# WIDTHEXPAND in the submodule.
cat > "$SRC/t_warn.sv" <<'EOF'
`default_nettype none
module t_warn (
    input  wire logic       clk,
    input  wire logic [3:0] d_i,
    input  wire logic       spare_i,
    output logic      [3:0] q_o,
    output logic      [3:0] r_o,
    output logic      [3:0] s_o
);
    w_sub u_w_sub (.clk(clk), .d_i(d_i), .q_o(q_o), .r_o(r_o), .s_o(s_o));
endmodule
`default_nettype wire
EOF
cat > "$SRC/w_sub.sv" <<'EOF'
`default_nettype none
module w_sub (
    input  wire logic       clk,
    input  wire logic [3:0] d_i,
    output logic      [3:0] q_o,
    output logic      [3:0] r_o,
    output logic      [3:0] s_o
);
    always_ff @(posedge clk) q_o <= d_i + 5'd1;
    always_ff @(posedge clk) r_o <= 3'd2;
    always_ff @(posedge clk) s_o <= 2'd1;
endmodule
`default_nettype wire
EOF
cat > "$SRC/t_syntax.sv" <<'EOF'
module t_syntax (
    input  wire logic clk
;
endmodule
EOF
cat > "$SRC/t_noinc.sv" <<'EOF'
`include "t_missing_header.svh"
module t_noinc (
    input  wire logic clk
);
endmodule
EOF
cat > "$IP/src/hdl/enc/v_src/t_top_wrapper.v" <<'EOF'
module t_top_wrapper;
endmodule
EOF
# Verilog files (.v): a plain Verilog-2001 module, a SystemVerilog
# top that instantiates it, and a Verilog file that uses a
# SystemVerilog keyword as a name.
cat > "$SRC/t_vmod.v" <<'EOF'
`default_nettype none
module t_vmod (
    input  wire clk,
    input  wire d_i,
    output reg  q_o
);
    always @(posedge clk) q_o <= d_i;
endmodule
`default_nettype wire
EOF
cat > "$SRC/t_vtop.sv" <<'EOF'
`default_nettype none
module t_vtop (
    input  wire logic clk,
    input  wire logic d_i,
    output logic      q_o
);
    t_vmod u_t_vmod (.clk(clk), .d_i(d_i), .q_o(q_o));
endmodule
`default_nettype wire
EOF
cat > "$SRC/t_vkey.v" <<'EOF'
module t_vkey (
    input  wire c_i,
    output wire q_o
);
    wire logic;
    assign logic = c_i;
    assign q_o = logic;
endmodule
EOF

# Warnings inside headers of both include directories.
cat > "$SRC/t_hdr.sv" <<'EOF'
`default_nettype none
module t_hdr (
    input  wire logic [7:0] a_i,
    input  wire logic [5:0] b_i,
    output logic      [3:0] x_o,
    output logic      [1:0] y_o
);
    assign x_o = c_trunc(a_i);
    assign y_o = l_trunc(b_i);
`include "t_cwarn.svh"
`include "t_lwarn.svh"
endmodule
`default_nettype wire
EOF
# Syntax error inside a header.
cat > "$SRC/t_errhdr.sv" <<'EOF'
`default_nettype none
module t_errhdr (
    input  wire logic a_i,
    output logic      y_o
);
    assign y_o = a_i;
`include "t_err.svh"
endmodule
`default_nettype wire
EOF
# Header included by its absolute (physical) path: Verilator
# reports absolute locations, run_lint.sh masks them.
cat > "$SRC/t_abs.sv" <<EOF
\`default_nettype none
module t_abs (
    input  wire logic [5:0] b_i,
    output logic      [1:0] y_o
);
    assign y_o = l_trunc(b_i);
\`include "$WS_P/src/hdl/private/v_src/peripheral/t_lint/include/t_abswarn.svh"
endmodule
\`default_nettype wire
EOF
# Header outside the workspace, included by a relative path that
# climbs out of it (resolved from the project directory).
cp "$SRC/include/t_lwarn.svh" "$TMP/outside/o_warn.svh"
cat > "$SRC/t_rel.sv" <<'EOF'
`default_nettype none
module t_rel (
    input  wire logic [5:0] b_i,
    output logic      [1:0] y_o
);
    assign y_o = l_trunc(b_i);
`include "../../../../../outside/o_warn.svh"
endmodule
`default_nettype wire
EOF
# The same header through an absolute path that climbs out of the
# workspace (reported verbatim), and through a symbolic link to an
# outside directory followed by "..".
mkdir -p "$TMP/outside/o_dir"
ln -s "$TMP/outside/o_dir" "$SRC/include/o_lnkdir"
for m in "t_absout:$WS_P/../outside/o_warn.svh" "t_symdir:o_lnkdir/../o_warn.svh"; do
    cat > "$SRC/${m%%:*}.sv" <<EOF
\`default_nettype none
module ${m%%:*} (
    input  wire logic [5:0] b_i,
    output logic      [1:0] y_o
);
    assign y_o = l_trunc(b_i);
\`include "${m#*:}"
endmodule
\`default_nettype wire
EOF
done
# Errors whose messages contain '/' but no path.
cat > "$SRC/t_slash.sv" <<'EOF'
`default_nettype none
module t_slash (input wire logic [3:0] a_i, output logic [3:0] y_o);
    assign y_o = / a_i;
endmodule
`default_nettype wire
EOF
cat > "$SRC/t_vlt.sv" <<'EOF'
`default_nettype none
module t_vlt (input wire logic [3:0] a_i, output logic [3:0] y_o);
    // verilator lint_off NOSUCHCODE
    assign y_o = a_i;
endmodule
`default_nettype wire
EOF
# Names Verilator would read as an option or plusarg.
cp "$SRC/t_top.sv" "$IP/-t_dash.sv"
cp "$SRC/t_top.sv" "$IP/+define+T_PLUS.sv"
mkdir -p "$IP/-inc"
# File outside the workspace, and a symbolic link to it.
cp "$SRC/t_top.sv" "$TMP/outside/o_top.sv"
ln -s "$TMP/outside/o_top.sv" "$SRC/t_lnk.sv"

# Fake 'id' commands: no user name, and fixed user names.
mkdir -p "$TMP/id_none" "$TMP/id_rtl" "$TMP/id_tuser"
printf '#!/bin/sh\nexit 1\n' > "$TMP/id_none/id"
printf '#!/bin/sh\necho rtl\n' > "$TMP/id_rtl/id"
printf '#!/bin/sh\necho tuser\n' > "$TMP/id_tuser/id"
chmod +x "$TMP/id_none/id" "$TMP/id_rtl/id" "$TMP/id_tuser/id"
lint_id() { local d="$1"; shift; env PATH="$TMP/$d:$PATH" make -C "$IP" --no-print-directory lint "$@"; }

# System project (projects/<name>): its help has no lint
# target.
cat > "$WS/projects/t_sys/Makefile" <<'EOF'
PROJECT_NAME := t_sys
include $(dir $(abspath $(lastword $(MAKEFILE_LIST))))../../common/make/project.mk
EOF

# Fake Verilator scripts: --version prints "Verilator 9.999 fake"
# (after locale warnings on stderr for vl_noise); a lint run
# prints the given lines and exits with the given code.
fake_vl() {
    local name="$1" rc="$2"; shift 2
    {
        echo '#!/bin/sh'
        echo 'if [ "$1" = "--version" ]; then'
        echo '    echo "perl: warning: Setting locale failed." >&2'
        echo '    echo "Verilator 9.999 fake"'
        echo '    exit 0'
        echo 'fi'
        for l in "$@"; do printf "echo '%s'\n" "$l"; done
        echo "exit $rc"
    } > "$TMP/bin/$name"
    chmod +x "$TMP/bin/$name"
}
fake_vl vl_noise 0 "%Warning-FAKE: src/hdl/t_top.sv:1:1: fake warning"
fake_vl vl_rc3 3 "%Warning-FAKE: src/hdl/t_top.sv:1:1: fake warning"
fake_vl vl_err0 0 "%Error: src/hdl/t_top.sv:2:3: fake error"
fake_vl vl_fatal 1 "%Error: src/hdl/t_top.sv:2:3: fake error" \
    "%Error: Cannot continue" "%Error: Exiting due to 1 error(s)"
ln -s home_real "$TMP/home_link"
fake_vl vl_abs 0 \
    "%Warning-ABSP: $IP_P/src/hdl/t_top.sv:3:1: project $IP_P/src/hdl" \
    "%Warning-ABSR: $WS_P/common/x.sv:4:1: workspace $WS_P/common" \
    "%Warning-ABSS: ${IP_P}2/s.sv:8:1: sibling ${IP_P}2" \
    "%Warning-ABSW: $WS_P/src/hdl/private/v_src/peripheral/t_lint/w.sv:5:1: source $WS_P/src/hdl" \
    "    3 | secret_source_line_text;"
# Home paths are masked as "~" and then fail closed (outside the
# workspace): physical, normalized, and literal forms.
fake_vl vl_home_h 0 "%Warning-ABSH: $TMP_P/home_real/h.sv:5:1: physical home"
fake_vl vl_home_l 0 "%Warning-ABSL: src/hdl/t_top.sv:6:1: normalized home $TMP/home_link/l.sv"
fake_vl vl_home_n 0 "%Warning-ABSN: $TMP//home_link/n.sv:7:1: literal home"
# Message with '/' but no path (quotes: not through fake_vl).
cat > "$TMP/bin/vl_slash" <<'EOF'
#!/bin/sh
if [ "$1" = "--version" ]; then echo "Verilator 9.999 fake"; exit 0; fi
cat <<'MSG'
%Warning-SLASH: src/hdl/t_top.sv:1:1: unexpected '/' in '/*verilator lint_off X*/', a / b
MSG
exit 0
EOF
chmod +x "$TMP/bin/vl_slash"
fake_vl vl_opt 0 "%Warning-ABSO: /opt/vendor/lib/y.sv:6:1: other absolute path"
fake_vl vl_user 0 "%Warning-USR: src/hdl/t_top.sv:1:1: owner $(id -un)"
fake_vl vl_ucase 0 "%Warning-USR: src/hdl/t_top.sv:1:1: owner TUSER"
fake_vl vl_climb 0 "%Warning-CLIMB: src/hdl/../../../../../../../outside/y.svh:1:1: climbs out"
fake_vl vl_url 0 "%Warning-URL: src/hdl/t_top.sv:1:1: see https://verilator.org/warn/URL"
printf '#!/bin/sh\necho "perl: warning: no version here"\nexit 0\n' > "$TMP/bin/vl_nover"
printf '#!/bin/sh\nif [ "$1" = "--version" ]; then printf "Verilator 9.999 cr\\r\\n"; fi\nexit 0\n' \
    > "$TMP/bin/vl_cr"
chmod +x "$TMP/bin/vl_nover" "$TMP/bin/vl_cr"

# write_mk <kind> <category>: the project Makefile with HDL_KIND
# and HDL_CATEGORY as the generator writes them (A3); "-" leaves
# the line out (D3).
write_mk() {
    {
        echo "PROJECT_NAME := t_lint"
        [[ "$1" == - ]] || printf 'HDL_KIND     := %s\n' "$1"
        [[ "$2" == - ]] || printf 'HDL_CATEGORY := %s\n' "$2"
        cat <<EOF

HDL_TOP   := t_top
HDL_FILES  = \$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_lint/t_top.sv \\
             \$(RTL_SRC_DIR)/hdl/private/v_src/common/c_sub.sv

include \$(dir \$(abspath \$(lastword \$(MAKEFILE_LIST))))../../../../common/make/ip.mk
EOF
    } > "$IP/Makefile"
}
write_mk private peripheral

WARN_FILES="HDL_FILES=$S/t_warn.sv $S/w_sub.sv"

# Values of the ip.mk variables (an extra makefile after the
# project Makefile).
printf 'print-var: ; @printf "%%s\\n" "$(RTL_SRC_DIR)" "$(RTL_COMMON_DIR)"\n' > "$TMP/print.mk"

# ============================================================
# Help
# ============================================================

make -C "$IP" --no-print-directory help >"$TMP/help.txt" 2>&1
expect_grep "ip make help lists lint" 'make lint' "$TMP/help.txt"
make -C "$WS/projects/t_sys" --no-print-directory help >"$TMP/help_sys.txt" 2>&1
expect_grep "system project help works" 'make info' "$TMP/help_sys.txt"
expect_no_fixed "system project help has no lint" "lint" "$TMP/help_sys.txt"

make -C "$IP" --no-print-directory -f Makefile -f "$TMP/print.mk" print-var >"$TMP/vars.txt" 2>&1
expect_eq "RTL_SRC_DIR is the workspace src/" "$WS_P/src" \
    "$(cd "$(sed -n 1p "$TMP/vars.txt")" 2>/dev/null && pwd -P)"
expect_eq "RTL_COMMON_DIR no longer defined" "" "$(sed -n 2p "$TMP/vars.txt")"

# ============================================================
# Input Checks (no Verilator run, reports untouched)
# ============================================================

echo "previous summary" > "$SUMMARY"
BEFORE="$(reports_checksum)"

expect_fail "missing HDL_TOP rejected" "HDL_TOP is not set" lint HDL_TOP=
expect_fail "invalid HDL_TOP rejected" "Invalid HDL_TOP" lint 'HDL_TOP=t-top'
expect_fail "empty HDL_FILES rejected" "HDL_FILES is empty" lint HDL_FILES=
expect_fail ".svh file rejected" "only \.sv and \.v files: .*t_local\.svh" \
    lint "HDL_FILES=$S/t_top.sv $S/include/t_local.svh"
expect_fail ".vhd file rejected" "only \.sv and \.v files: .*t_x\.vhd" \
    lint "HDL_FILES=$S/t_top.sv $S/t_x.vhd"
expect_fail ".V (upper case) file rejected" "only \.sv and \.v files" \
    lint "HDL_FILES=$S/t_top.sv $S/t_x.V"
expect_fail ".v.bak file rejected" "only \.sv and \.v files" \
    lint "HDL_FILES=$S/t_top.sv $S/t_x.v.bak"
expect_fail "missing file rejected" "HDL file not found: $S_RE/t_none\.sv" \
    lint "HDL_FILES=$S/t_top.sv $S/t_none.sv"
expect_fail "missing file through RTL_SRC_DIR rejected" \
    "HDL file not found: .*/src/hdl/private/v_src/peripheral/t_lint/t_none2\.sv" \
    lint 'HDL_FILES=$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_lint/t_none2.sv'
expect_fail "bad define rejected" "Invalid define in LINT_DEFINES: '1BAD'" \
    lint "LINT_DEFINES=OK 1BAD"
expect_fail "bad define value rejected" "Invalid define" lint 'LINT_DEFINES=A=b;c'
# A listed include directory that does not exist is refused
# (run_lint.sh); a missing project directory is not listed by
# ip.mk (see Include Directories).
expect_fail "missing listed include directory rejected" \
    "Include directory not found: .*/peripheral/t_lint/include\.none$" \
    lint "LINT_INCDIRS=$SRC/include.none"

# Shell metacharacters reach run_lint.sh unchanged and are
# rejected there; nothing is executed.
expect_fail "HDL_TOP with \$ rejected" "Invalid HDL_TOP: 't\\\$x'" lint 'HDL_TOP=t$$x'
expect_fail "define with backtick rejected" "Invalid define in LINT_DEFINES: 'A.B'" lint 'LINT_DEFINES=A`B'
expect_fail "define with double quote rejected" "Invalid define in LINT_DEFINES: 'A=\"x\"'" \
    lint 'LINT_DEFINES=A="x"'
expect_fail "define with quote injection rejected" "Invalid define" \
    lint "LINT_DEFINES=A\"; touch $TMP/marker_quote; \""
expect_fail "define with command substitution rejected" "Invalid define" \
    lint "LINT_DEFINES=X\$\$(touch $TMP/marker_subst)"
expect_eq "no command run from LINT_DEFINES" "" \
    "$(ls "$TMP"/marker_* 2>/dev/null)"
expect_fail "glob in HDL_FILES not expanded" "HDL file not found: $S_RE/t_to\\*\\.sv" \
    lint "HDL_FILES=$S/t_to*.sv"

# Paths outside the workspace or read as options.
expect_fail "file outside workspace rejected" "HDL file outside the workspace: .*/outside/o_top\\.sv" \
    lint HDL_TOP=t_top "HDL_FILES=$TMP/outside/o_top.sv"
expect_fail "include dir outside workspace rejected" "Include directory outside the workspace" \
    lint "LINT_INCDIRS=$TMP/outside"
expect_fail "file name starting with - rejected" "must not start with '-' or '\\+': -t_dash\\.sv" \
    lint HDL_FILES=-t_dash.sv
expect_fail "file name starting with + rejected" "must not start with .*: \\+define\\+T_PLUS\\.sv" \
    lint "HDL_FILES=$IP/+define+T_PLUS.sv"
expect_fail "symlinked HDL file rejected" \
    "HDL file must not be a symbolic link: $S_RE/t_lnk\\.sv" \
    lint "HDL_FILES=$S/t_lnk.sv"

# Project directory: only ip_projects/<kind>/<category>/<ip_name>
# with a Makefile (upload rules R1, I6), not a hidden name, not a
# directory of the workspace src/, not the old flat place
# ip_projects/<ip_name>/ or a path without the category level
# (upload rules A5, I6). The kind and category directories get a
# Makefile too: a project directory one or two levels below
# ip_projects/ is refused for its depth, not for a missing Makefile.
PD="$WS/ip_projects/private/peripheral"
mkdir -p "$PD/.t_hid" "$PD/t_nomk" "$WS/ip_projects/t_flat" "$WS/ip_projects/private/t_cat" \
    "$WS/ip_projects/private/peripheral/t_lint/sub"
cp "$IP/Makefile" "$PD/.t_hid/"
cp "$IP/Makefile" "$WS/ip_projects/t_flat/"
cp "$IP/Makefile" "$WS/ip_projects/private/t_cat/"
cp "$IP/Makefile" "$WS/ip_projects/private/peripheral/t_lint/sub/"
cp "$IP/Makefile" "$PD/"
cp "$IP/Makefile" "$WS/ip_projects/private/"
cp "$IP/Makefile" "$SRC/"
for p in "$TMP/outside" "$IP/src" "$PD/.t_hid" "$PD/t_nomk" "$WS/src" "$SRC" "$WS/ip_projects/t_flat" \
    "$WS/ip_projects/private/t_cat" "$WS/ip_projects/private/peripheral/t_lint/sub" "$PD" \
    "$WS/ip_projects/private" "$WS/ip_projects"; do
    expect_fail "project directory ${p#"$TMP"/} rejected" "Not an IP project directory" \
        lint "LINT_ARG_PROJECT=$p"
done
expect_fail "project directory at the old flat place rejected with the expected shape named (upload rules I6)" \
    "Not an IP project directory \(ip_projects/<kind>/<category>/<ip_name>\)" \
    lint "LINT_ARG_PROJECT=$WS/ip_projects/t_flat"
expect_eq "nothing written outside the workspace" "" "$(ls "$TMP/outside" | grep -v '^o_')"
expect_eq "no reports in rejected project directories" "" \
    "$(cd "$WS/ip_projects" && ls -d private/peripheral/.t_hid/reports private/peripheral/t_nomk/reports \
        t_flat/reports private/t_cat/reports private/peripheral/t_lint/sub/reports private/peripheral/reports \
        private/reports reports ../src/reports ../src/hdl/private/v_src/peripheral/t_lint/reports 2>/dev/null)"
rm -f "$SRC/Makefile" "$PD/Makefile" "$WS/ip_projects/private/Makefile"
rm -rf "$PD/.t_hid" "$PD/t_nomk" "$WS/ip_projects/t_flat" "$WS/ip_projects/private/t_cat" \
    "$WS/ip_projects/private/peripheral/t_lint/sub"

expect_fail "unknown user name rejected" "Cannot get the user name" lint_id id_none

write_env 0
expect_fail "ENABLE_VERILATOR=0 rejected" "Verilator is disabled" lint
cp "$OUT" "$TMP/disabled.txt"
expect_grep "ENABLE_VERILATOR=0 reports unchanged message" "reports/lint/ is unchanged" "$TMP/disabled.txt"
write_env 1 "$TMP/no_such_verilator"
expect_fail "missing Verilator binary rejected" "Verilator executable not found" lint
write_env 1 "$TMP/bin/vl_nover"
expect_fail "version without Verilator line rejected" "No 'Verilator ' line" lint
write_env "$HAVE_VL"

expect_eq "reports unchanged after rejected runs" "$BEFORE" "$(reports_checksum)"

# ============================================================
# Project Makefile Variables (D3)
# ============================================================
# make lint in an IP project whose Makefile lacks HDL_KIND or
# HDL_CATEGORY, or holds a value outside the kinds or the category
# list, stops with a non-zero exit before Verilator runs, with a
# message that names the variable; no report is written.

# vl_mark: a fake Verilator that records every call.
cat > "$TMP/bin/vl_mark" <<EOF
#!/bin/sh
echo called >> "$TMP/vl_called"
if [ "\$1" = "--version" ]; then echo "Verilator 9.999 fake"; exit 0; fi
exit 0
EOF
chmod +x "$TMP/bin/vl_mark"
write_env 1 "$TMP/bin/vl_mark"
# The reports are restored after this section (later checks compare
# them with the state before).
rm -rf "$TMP/d3_reports.save"
cp -R "$IP/reports/lint" "$TMP/d3_reports.save"
rm -f "$TMP/vl_called"
expect_ok "D3 control: valid HDL_KIND and HDL_CATEGORY, lint runs" lint
expect_eq "D3 control: the fake Verilator was called" yes \
    "$([[ -s "$TMP/vl_called" ]] && echo yes || echo no)"
D3_BEFORE="$(reports_checksum)"
# d3_case <name> <variable> <kind|-> <category|-> [<pattern>]: lint
# is refused with "<variable> must be set in the project Makefile"
# (<variable> an ERE alternative), or with <pattern> when given.
d3_case() {
    local name="$1" var="$2" pat="${5:-($2) must be set in the project Makefile}" rb
    write_mk "$3" "$4"
    rm -f "$TMP/vl_called"
    rb="$(reports_checksum)"
    expect_fail "$name: refused, message '$pat'" "$pat" lint
    expect_eq "$name: Verilator not run" no "$([[ -e "$TMP/vl_called" ]] && echo yes || echo no)"
    expect_eq "$name: reports unchanged" "$rb" "$(reports_checksum)"
}
d3_case "D3 HDL_KIND missing" HDL_KIND - peripheral
d3_case "D3 HDL_KIND empty" HDL_KIND "" peripheral
d3_case "D3 HDL_CATEGORY missing" HDL_CATEGORY private -
d3_case "D3 HDL_CATEGORY empty" HDL_CATEGORY private ""
d3_case "D3 both missing" "HDL_KIND|HDL_CATEGORY" "-" "-"
for k in instance enc review common Private AI priv "private ai" "%"; do
    d3_case "D3 HDL_KIND '$k'" HDL_KIND "$k" peripheral
done
for c in dsp CPU Bus periph cpux common include v_src "cpu bus" "%" "../cpu"; do
    d3_case "D3 HDL_CATEGORY '$c'" HDL_CATEGORY private "$c"
done
# The category list is the one in the workspace copy (B2): a name
# removed from it is refused, an added one is accepted.
CATS="$WS/common/scripts/hdl_categories.txt"
cp "$CATS" "$TMP/lint_cats.orig"
grep -vx 'peripheral' "$TMP/lint_cats.orig" > "$CATS"
d3_case "D3 HDL_CATEGORY peripheral removed from the list" HDL_CATEGORY private peripheral
{ cat "$TMP/lint_cats.orig"; echo dsp; } > "$CATS"
write_mk private dsp
rm -f "$TMP/vl_called"
expect_ok "D3 HDL_CATEGORY dsp added to the list: lint runs" lint
expect_eq "D3 HDL_CATEGORY dsp added to the list: Verilator called" yes \
    "$([[ -s "$TMP/vl_called" ]] && echo yes || echo no)"
D3_BEFORE="$(reports_checksum)"
# A list that cannot be read: no category can be valid.
rm -f "$CATS"
d3_case "D3 category list missing" list private peripheral 'category list is refused.*hdl_categories\.txt'
cp "$TMP/lint_cats.orig" "$CATS"
# CR-B-107: the lists the check uses cannot be replaced from the command
# line, nor from the environment under make -e.
# CR-B-204: under make -e an exported variable of the caller's shell
# would replace the assignments of the project Makefile, common.mk and
# ip.mk (SHELL excepted, make never takes it from the environment); the
# rows run make without them.
MK_ENV_UNSET=(-u PROJECT_NAME -u HDL_TOP -u HDL_FILES -u PROJECT_TYPE -u PROJECT_DIR -u RTL_ROOT
    -u SCRIPT_DIR -u TCL_DIR -u RTL_SRC_DIR -u LINT_INCDIR_CANDIDATES -u LINT_INCDIRS -u LINT_DEFINES
    -u LINT_ARG_PROJECT -u LINT_ARG_TOP -u LINT_ARG_FILES -u LINT_ARG_DEFINES -u LINT_ARG_INCDIRS)
# d3_list_case <name> <variable> <kind> <category> <env VAR=value...> -- <make args...>
d3_list_case() {
    local name="$1" var="$2" rb
    write_mk "$3" "$4"
    shift 4
    local ev=()
    while [[ "$1" != -- ]]; do ev+=("$1"); shift; done
    shift
    rm -f "$TMP/vl_called"
    rb="$(reports_checksum)"
    expect_fail "$name: refused, message '$var must be set in the project Makefile'" \
        "$var must be set in the project Makefile" \
        env "${MK_ENV_UNSET[@]}" ${ev[@]+"${ev[@]}"} make -C "$IP" --no-print-directory lint "$@"
    expect_eq "$name: Verilator not run" no "$([[ -e "$TMP/vl_called" ]] && echo yes || echo no)"
    expect_eq "$name: reports unchanged" "$rb" "$(reports_checksum)"
}
d3_list_case "CR-B-107 HDL_CATEGORY=dsp with HDL_CATEGORIES=dsp on the command line" HDL_CATEGORY \
    private dsp -- HDL_CATEGORIES=dsp
d3_list_case "CR-B-107 HDL_KIND=enc with HDL_KINDS=enc on the command line" HDL_KIND \
    enc peripheral -- HDL_KINDS=enc
d3_list_case "CR-B-107 HDL_CATEGORY=dsp with HDL_CATEGORIES=dsp in the environment, make -e" HDL_CATEGORY \
    private dsp HDL_CATEGORIES=dsp -- -e
d3_list_case "CR-B-107 HDL_KIND=enc with HDL_KINDS=enc in the environment, make -e" HDL_KIND \
    enc peripheral HDL_KINDS=enc -- -e
d3_list_case "CR-B-107 HDL_KIND=enc with the check function lint_value_ok=1 on the command line" HDL_KIND \
    enc peripheral -- lint_value_ok=1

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
# make lint with a list the reader refuses (D6, D9, CR-B-001):
# missing, unreadable, empty, blank lines only, and the D9 cases. A
# non-zero exit, the list file named, Verilator not called, reports
# unchanged, no content of the list.
write_mk private peripheral
for c in missing unreadable empty blank $D9_CASES; do
    case "$c" in
        missing) rm -f "$CATS" ;;
        unreadable) cp "$TMP/lint_cats.orig" "$CATS"; chmod 000 "$CATS"
            if [[ -r "$CATS" ]]; then
                chmod 644 "$CATS"
                echo "[NOT TESTED] make lint with an unreadable category list: the file stays readable for this user."
                SKIP=$((SKIP+1))
                continue
            fi ;;
        empty) : >"$CATS" ;;
        blank) printf '\n  \n\t\n\n' >"$CATS" ;;
        *) d9_list "$CATS" "$c" ;;
    esac
    rm -f "$TMP/vl_called"
    RB="$(reports_checksum)"
    RC=0
    lint >"$TMP/d9_lint.txt" 2>&1 || RC=$?
    [[ "$c" != unreadable ]] || chmod 644 "$CATS"
    D9P="$(d9_problems "$TMP/d9_lint.txt" "$RC" "$c")"
    [[ ! -e "$TMP/vl_called" ]] || D9P="$D9P verilator-called"
    [[ "$(reports_checksum)" == "$RB" ]] || D9P="$D9P reports-changed"
    { echo "problems: $D9P"; cat "$TMP/d9_lint.txt"; } >"$OUT"
    if [[ -z "$D9P" ]]; then
        report ok "category list refused ($c): make lint fails closed before Verilator, file named, reports unchanged (D9)"
    else
        report fail "category list refused ($c): make lint fails closed before Verilator, file named, reports unchanged (D9)"
    fi
    rm -rf "$CATS"
    cp "$TMP/lint_cats.orig" "$CATS"
done
# D11: HDL_KIND and HDL_CATEGORY from the environment are refused
# (each alone and both, with valid values; also under make -e against
# a valid project Makefile), Verilator not called. The message names
# the variable and its origin ("from: environment", also
# "from: environment override").
# d11_case <name> <variable> <kind|-> <category|-> <VAR=value...> [-- <make args...>]
d11_case() {
    local name="$1" var="$2" rb
    write_mk "$3" "$4"
    shift 4
    local ev=()
    while [[ $# -gt 0 && "$1" != -- ]]; do ev+=("$1"); shift; done
    [[ $# -eq 0 ]] || shift
    rm -f "$TMP/vl_called"
    rb="$(reports_checksum)"
    expect_fail "$name: refused, message names $var and 'from: environment'" \
        "($var) must be set in the project Makefile.*from: environment" \
        env "${MK_ENV_UNSET[@]}" ${ev[@]+"${ev[@]}"} make -C "$IP" --no-print-directory lint "$@"
    expect_eq "$name: Verilator not run" no "$([[ -e "$TMP/vl_called" ]] && echo yes || echo no)"
    expect_eq "$name: reports unchanged" "$rb" "$(reports_checksum)"
}
d11_case "D11 HDL_KIND and HDL_CATEGORY only in the environment" "HDL_KIND|HDL_CATEGORY" - - \
    HDL_KIND=private HDL_CATEGORY=peripheral
d11_case "D11 HDL_KIND only in the environment" HDL_KIND - peripheral HDL_KIND=private
d11_case "D11 HDL_CATEGORY only in the environment" HDL_CATEGORY private - HDL_CATEGORY=peripheral
d11_case "D11 HDL_KIND=ai in the environment, HDL_CATEGORY in the Makefile" HDL_KIND - cpu HDL_KIND=ai
d11_case "D11 make -e, HDL_KIND=private in the environment, valid Makefile" HDL_KIND private peripheral \
    HDL_KIND=private -- -e
d11_case "D11 make -e, HDL_CATEGORY=peripheral in the environment, valid Makefile" HDL_CATEGORY \
    private peripheral HDL_CATEGORY=peripheral -- -e
rm -f "$TMP/vl_called"
write_mk private peripheral
write_env "$HAVE_VL"
rm -rf "$IP/reports/lint"
cp -R "$TMP/d3_reports.save" "$IP/reports/lint"
expect_eq "D3: reports restored for the next checks" "$BEFORE" "$(reports_checksum)"

# ============================================================
# Symbolic Links (outputs refused before any write)
# ============================================================

echo "victim" > "$TMP/victim"
for p in reports/lint/SUMMARY.md reports/lint/lint.log; do
    mv "$IP/$p" "$IP/$p.off" 2>/dev/null
    ln -s "$TMP/victim" "$IP/$p"
    expect_fail "symlinked $p refused" "must not be a symbolic link: $p" lint
    rm -f "$IP/$p"
    mv "$IP/$p.off" "$IP/$p" 2>/dev/null
done
mv "$IP/reports/lint" "$TMP/lint_dir"
ln -s "$TMP/lint_dir" "$IP/reports/lint"
expect_fail "symlinked reports/lint refused" "must not be a symbolic link: reports/lint$" lint
rm -f "$IP/reports/lint"
mv "$TMP/lint_dir" "$IP/reports/lint"
mv "$IP/reports" "$TMP/reports_dir"
ln -s "$TMP/reports_dir" "$IP/reports"
expect_fail "symlinked reports refused" "must not be a symbolic link: reports$" lint
rm -f "$IP/reports"
mv "$TMP/reports_dir" "$IP/reports"
expect_eq "symlink target unchanged" "victim" "$(cat "$TMP/victim")"
expect_eq "reports unchanged after symlink runs" "$BEFORE" "$(reports_checksum)"

# ============================================================
# Fake Verilator Runs
# ============================================================

write_env 1 "$TMP/bin/vl_noise"
expect_ok "fake: locale warnings before version PASS" lint
expect_eq "fake: Tool line is the Verilator line" "Verilator 9.999 fake" "$(summary_field Tool)"
expect_ok "fake: include directory starting with - PASS" lint LINT_INCDIRS=-inc
expect_grep "fake: include directory - listed" '^- -inc$' "$SUMMARY"

# User name checked as a word, any case: 'rtl' is not 'rtl_x'.
mkdir -p "$WS/src/hdl/private/v_src/peripheral/rtl_x/include"
expect_ok "fake: short user name rtl with rtl_x paths PASS" \
    lint_id id_rtl "LINT_INCDIRS=$WS/src/hdl/private/v_src/peripheral/rtl_x/include"
expect_grep "fake: summary lists rtl_x" 'rtl_x/' "$SUMMARY"
rm -rf "$WS/src/hdl/private/v_src/peripheral/rtl_x"

# Leftover temporary summary removed; hard-linked lint.log not
# written through.
touch "$IP/reports/lint/.SUMMARY.md.stale1"
echo "victim-log" > "$TMP/victim_log"
rm -f "$LOG"
ln "$TMP/victim_log" "$LOG"
expect_ok "fake: run with stale temp and hard-linked lint.log PASS" lint
expect_eq "fake: stale temporary summary removed" "" "$(ls -A "$IP/reports/lint" | grep '^\.SUMMARY')"
expect_eq "fake: hard-link partner of lint.log unchanged" "victim-log" "$(cat "$TMP/victim_log")"

write_env 1 "$TMP/bin/vl_cr"
expect_ok "fake: version line ending in CR PASS" lint
expect_eq "fake: CR removed from Tool line" "Verilator 9.999 cr" "$(summary_field Tool)"

write_env 1 "$TMP/bin/vl_url"
expect_ok "fake: URL in a message is not an absolute path" lint
write_env 1 "$TMP/bin/vl_slash"
expect_ok "fake: '/' without a path character is not an absolute path" lint
expect_grep "fake: '/' message written" "^SLASH \| src/hdl/t_top\.sv:1:1 \| unexpected '/' in " "$SUMMARY"

write_env 1 "$TMP/bin/vl_rc3"
expect_fail "fake: exit 3 without %Error FAIL" "Lint FAIL" lint
expect_eq "fake: exit 3 Result" "FAIL" "$(summary_field Result)"
expect_eq "fake: exit 3 Exit" "3" "$(summary_field Exit)"
expect_eq "fake: exit 3 Errors" "0" "$(summary_field Errors)"

write_env 1 "$TMP/bin/vl_err0"
expect_fail "fake: %Error with exit 0 FAIL" "Lint FAIL" lint
expect_eq "fake: %Error with exit 0 Result" "FAIL" "$(summary_field Result)"
expect_eq "fake: %Error with exit 0 Errors" "1" "$(summary_field Errors)"

write_env 1 "$TMP/bin/vl_fatal"
expect_fail "fake: fatal follow-up lines FAIL" "Lint FAIL" lint
expect_eq "fake: Cannot continue and Exiting not counted" "1" "$(summary_field Errors)"
expect_no_fixed "fake: no Cannot continue row" "Cannot continue" "$SUMMARY"

write_env 1 "$TMP/bin/vl_abs"
expect_ok "fake: absolute paths masked PASS" env HOME="$TMP//home_link" \
    make -C "$IP" --no-print-directory lint
expect_grep "fake: project path masked" '^ABSP \| \./src/hdl/t_top\.sv:3:1 \| project \./src/hdl$' "$SUMMARY"
expect_grep "fake: workspace path masked" '^ABSR \| <RTL_ROOT>/common/x\.sv:4:1 \| workspace <RTL_ROOT>/common$' "$SUMMARY"
expect_grep "fake: sibling of project path not masked as project" \
    '^ABSS \| <RTL_ROOT>/ip_projects/private/peripheral/t_lint2/s\.sv:8:1 \| sibling <RTL_ROOT>/ip_projects/private/peripheral/t_lint2$' "$SUMMARY"
expect_grep "fake: workspace src path masked" \
    '^ABSW \| <RTL_ROOT>/src/hdl/private/v_src/peripheral/t_lint/w\.sv:5:1 \| source <RTL_ROOT>/src/hdl$' "$SUMMARY"
for s in "$TMP" "$TMP_P" "secret_source_line_text"; do
    expect_no_fixed "fake: summary has no '$s'" "$s" "$SUMMARY"
done

BEFORE="$(reports_checksum)"
cp "$SUMMARY" "$TMP/summary_masked.md"
write_env 1 "$TMP/bin/vl_opt"
expect_fail "fake: other absolute path fails closed" "SUMMARY.md not written" lint
expect_no_fixed "fake: /opt path not written" "/opt/vendor" "$SUMMARY"
write_env 1 "$TMP/bin/vl_user"
expect_fail "fake: user name fails closed" "SUMMARY.md not written" lint
write_env 1 "$TMP/bin/vl_ucase"
expect_fail "fake: upper-case user name fails closed" "it would contain the user name" lint_id id_tuser
# Home paths: masked, then a path outside the workspace.
for h in h l n; do
    write_env 1 "$TMP/bin/vl_home_$h"
    expect_fail "fake: home path ($h) fails closed as outside" "it would contain a path outside the workspace" \
        env HOME="$TMP//home_link" make -C "$IP" --no-print-directory lint
done
# Workspace siblings ("<ws>+old", "<ws> copy") are not masked: absolute.
fake_vl vl_form 0 "%Warning-FORM: ${WS_P}+old/x.sv:1:1: sibling"
write_env 1 "$TMP/bin/vl_form"
expect_fail "fake: workspace sibling +old stays absolute and fails closed" "it would contain an absolute path" lint
fake_vl vl_form 0 "%Warning-FORM: src/hdl/t_top.sv:1:1: see ${WS_P} copy/x.sv"
write_env 1 "$TMP/bin/vl_form"
expect_fail "fake: workspace sibling ' copy' stays absolute and fails closed" "it would contain an absolute path" lint
# Climbing paths in the message and through <RTL_ROOT>/...
for m in 'see ./../../../../../outside/y' 'see -I../../../../../outside' "see $WS_P/ip_projects/../../outside/y"; do
    fake_vl vl_form 0 "%Warning-FORM: src/hdl/t_top.sv:1:1: $m"
    write_env 1 "$TMP/bin/vl_form"
    n="${m#see }"
    expect_fail "fake: climbing message path '${n/#"$WS_P"/<ws>}' fails closed" \
        "it would contain a path outside the workspace" lint
done
fake_vl vl_form 0 "%Warning-FORM: $WS_P/../outside/y.svh:1:1: absolute climb"
write_env 1 "$TMP/bin/vl_form"
expect_fail "fake: <RTL_ROOT>/.. file fails closed" "it would contain a path outside the workspace" lint
# Absolute paths after any delimiter, and '//'.
for m in '[/opt/v]' '</opt/v>' '{/opt/v}' '`/opt/v`' 'a;/opt/v' '//opt/v' \
    '+incdir+/opt/v' '-I/opt/v' '-y/opt/v' '-F/opt/v' 'file:///opt/v'; do
    fake_vl vl_form 0 "%Warning-FORM: src/hdl/t_top.sv:1:1: see $m"
    write_env 1 "$TMP/bin/vl_form"
    expect_fail "fake: absolute path in '$m' fails closed" "it would contain an absolute path" lint
done
fake_vl vl_form 0 "%Warning-FORM: //opt/v/x.sv:1:1: double slash file"
write_env 1 "$TMP/bin/vl_form"
expect_fail "fake: file starting with // fails closed" "it would contain an absolute path" lint
write_env 1 "$TMP/bin/vl_climb"
expect_fail "fake: relative path climbing out fails closed" "it would contain a path outside the workspace" lint
expect_eq "fake: SUMMARY.md kept after fail closed" "$(cksum < "$TMP/summary_masked.md")" "$(cksum < "$SUMMARY")"
expect_eq "fake: no temporary summary left" "" "$(ls -A "$IP/reports/lint" | grep -v -e '^SUMMARY\.md$' -e '^lint\.log$')"
write_env "$HAVE_VL"
rm -f "$SUMMARY"

# ============================================================
# Include Directories (fake Verilator)
# ============================================================
# A3: ip.mk lists, each only where it exists and in this order:
# src/hdl/private/v_src/common/include, then
# src/hdl/<HDL_KIND>/v_src/<HDL_CATEGORY>/<PROJECT_NAME>/include
# (workspace src/), HDL_KIND and HDL_CATEGORY from the project
# Makefile. A missing directory is skipped without an error. No
# other directory is listed: not the earlier layout
# (src/hdl/<kind>/<ip>/v_src/include,
# src/hdl/private/common/v_src/include), not the IP's directory of
# another kind or category, not another IP, not common/ of import/
# or ai/, not vhd_src/, not instance/ or enc/, not the earlier
# ip_projects/rtl_common/hdl/include or the project's own src/hdl.

# summary_incdirs [summary]: include directories listed in SUMMARY.md.
summary_incdirs() {
    sed -n '/^Include directories:$/,/^## /p' "${1:-$SUMMARY}" | sed -n 's/^- //p'
}
# cmd_incdirs [log]: include directories on the logged command line.
cmd_incdirs() {
    head -n 1 "${1:-$LOG}" | tr ' ' '\n' | sed -n 's/^+incdir+//p'
}

W="$WS/src/hdl"
CMN_INC="../../../../src/hdl/private/v_src/common/include"
# ip_inc <kind> <category>: the include directory of t_lint as listed.
ip_inc() { printf '../../../../src/hdl/%s/v_src/%s/t_lint/include' "$1" "$2"; }
PRIV_INC="$(ip_inc private peripheral)"

# rm_empty <dir>...: remove each empty fixture directory and its
# empty parents inside the temporary workspace (rmdir only).
rm_empty() {
    local d
    for d in "$@"; do
        while [[ "$d" == "$WS"/* ]] && rmdir "$d" 2>/dev/null; do d="$(dirname "$d")"; done
    done
}

write_env 1 "$TMP/bin/vl_noise"
expect_ok "incdir: fixture layout PASS" lint
expect_eq "incdir: fixture layout (private, peripheral) lists common and the IP include (A3)" \
    "$(printf '%s\n' "$CMN_INC" "$PRIV_INC")" "$(summary_incdirs)"
expect_eq "incdir: fixture layout, command line in the same order (A3)" \
    "$(printf '%s\n' "$CMN_INC" "$PRIV_INC")" "$(cmd_incdirs)"

# Directories that must not be listed for HDL_KIND=private,
# HDL_CATEGORY=peripheral.
DECOYS="$WS/ip_projects/rtl_common/hdl/include
$IP/src/hdl/include
$IP/src/hdl/private/v_src/include
$IP/src/hdl/import/v_src/include
$IP/src/hdl/ai/v_src/include
$IP/src/hdl/instance/v_src/include
$W/private/t_lint/v_src/include
$W/import/t_lint/v_src/include
$W/ai/t_lint/v_src/include
$W/private/common/v_src/include
$W/import/v_src/peripheral/t_lint/include
$W/ai/v_src/peripheral/t_lint/include
$W/private/v_src/bus/t_lint/include
$W/private/v_src/cpu/t_lint/include
$W/private/v_src/mem/t_lint/include
$W/private/v_src/peripheral/t_lint2/include
$W/private/v_src/peripheral/t_lin/include
$W/private/v_src/include
$W/private/v_src/peripheral/include
$W/import/v_src/common/include
$W/ai/v_src/common/include
$W/private/vhd_src/peripheral/t_lint/include
$W/private/vhd_src/common/include
$W/instance/v_src/peripheral/t_lint/include
$W/enc/v_src/peripheral/t_lint/include"
while IFS= read -r d; do mkdir -p "$d"; done <<EOF
$DECOYS
EOF
expect_ok "incdir: with decoy directories PASS" lint
expect_eq "incdir: decoys present, only common and the include of HDL_KIND/HDL_CATEGORY listed (A3)" \
    "$(printf '%s\n' "$CMN_INC" "$PRIV_INC")" "$(summary_incdirs)"
expect_eq "incdir: decoys present, command line in order (A3)" \
    "$(printf '%s\n' "$CMN_INC" "$PRIV_INC")" "$(cmd_incdirs)"
for d in rtl_common "/t_lint/src/hdl/" "/t_lint/v_src/" "private/common/" "/import/" "/ai/" \
    "/bus/" "/cpu/" "/mem/" t_lint2 "/t_lin/" vhd_src instance "/enc/" "v_src/include" \
    "peripheral/include"; do
    expect_eq "incdir: '$d' not listed" "" "$( (summary_incdirs; cmd_incdirs) | grep -F -- "$d")"
done
expect_eq "incdir: the project's src/hdl/include not listed" "" \
    "$( (summary_incdirs; cmd_incdirs) | grep -xE '(\./)?src/hdl/include')"

# Every kind and every category (A3): the Makefile values choose the
# IP include directory; the decoys stay in place.
for kc in import:bus ai:cpu import:mem private:mem ai:peripheral; do
    k="${kc%%:*}"; c="${kc#*:}"
    mkdir -p "$W/$k/v_src/$c/t_lint/include"
    write_mk "$k" "$c"
    expect_ok "incdir: HDL_KIND=$k HDL_CATEGORY=$c PASS" lint
    expect_eq "incdir: HDL_KIND=$k HDL_CATEGORY=$c lists common, then src/hdl/$k/v_src/$c/t_lint/include (A3)" \
        "$(printf '%s\n' "$CMN_INC" "$(ip_inc "$k" "$c")")" "$(summary_incdirs)"
    expect_eq "incdir: HDL_KIND=$k HDL_CATEGORY=$c command line in order (A3)" \
        "$(printf '%s\n' "$CMN_INC" "$(ip_inc "$k" "$c")")" "$(cmd_incdirs)"
done
write_mk private peripheral

# D11: a Makefile value wins over the environment (origin file): lint
# runs with the Makefile values and their include directory.
mkdir -p "$W/ai/v_src/cpu/t_lint/include"
expect_ok "incdir: Makefile private/peripheral with HDL_KIND=ai HDL_CATEGORY=cpu in the environment PASS (D11)" \
    env HDL_KIND=ai HDL_CATEGORY=cpu make -C "$IP" --no-print-directory lint
expect_eq "incdir: the Makefile values choose the include directory, not the environment (D11)" \
    "$(printf '%s\n' "$CMN_INC" "$PRIV_INC")" "$(summary_incdirs)"
# D11: values assigned after the include line of ip.mk are the ones
# checked and used for the include directories.
# write_mk_after <kind> <category>: the assignments after the include.
write_mk_after() {
    cat > "$IP/Makefile" <<EOF
PROJECT_NAME := t_lint

HDL_TOP   := t_top
HDL_FILES  = \$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_lint/t_top.sv \\
             \$(RTL_SRC_DIR)/hdl/private/v_src/common/c_sub.sv

include \$(dir \$(abspath \$(lastword \$(MAKEFILE_LIST))))../../../../common/make/ip.mk

HDL_KIND     := $1
HDL_CATEGORY := $2
EOF
}
for kc in private:peripheral ai:cpu; do
    k="${kc%%:*}"; c="${kc#*:}"
    write_mk_after "$k" "$c"
    expect_ok "incdir: HDL_KIND=$k HDL_CATEGORY=$c assigned after the include line PASS (D11)" lint
    expect_eq "incdir: assigned after the include line, include directory of $k/$c used (D11)" \
        "$(printf '%s\n' "$CMN_INC" "$(ip_inc "$k" "$c")")" "$(summary_incdirs)"
    expect_eq "incdir: assigned after the include line, command line of $k/$c (D11)" \
        "$(printf '%s\n' "$CMN_INC" "$(ip_inc "$k" "$c")")" "$(cmd_incdirs)"
done
rmdir "$W/ai/v_src/cpu/t_lint/include"
# CR-B-101 (D11): make keeps trailing blanks of a value (for example
# before a comment); the include directories are built from the value
# the check accepted: exactly common and the IP include, never the
# kind or category directory itself.
for kc in 'private # kind:peripheral' 'private:peripheral   ' 'private  # k:peripheral # c'; do
    write_mk "${kc%%:*}" "${kc#*:}"
    expect_ok "incdir: Makefile values with trailing blanks or a comment ('$kc') PASS (CR-B-101)" lint
    expect_eq "incdir: trailing blanks or a comment ('$kc'): exactly common and the IP include listed (CR-B-101)" \
        "$(printf '%s\n' "$CMN_INC" "$PRIV_INC")" "$(summary_incdirs)"
    expect_eq "incdir: trailing blanks or a comment ('$kc'): command line exactly common and the IP include (CR-B-101)" \
        "$(printf '%s\n' "$CMN_INC" "$PRIV_INC")" "$(cmd_incdirs)"
done
write_mk private peripheral

# Missing directories are skipped, each on its own (A3).
mv "$SRC/include" "$TMP/private_inc.off"
expect_ok "incdir: missing IP include directory skipped" lint
cp "$OUT" "$TMP/inc_skip.txt"
expect_no_fixed "incdir: no include error for a missing IP include directory" \
    "Include directory not found" "$TMP/inc_skip.txt"
expect_eq "incdir: missing IP include directory: only common listed (A3)" "$CMN_INC" "$(summary_incdirs)"
mv "$TMP/private_inc.off" "$SRC/include"
mv "$CMN/include" "$TMP/cmn_inc.off"
expect_ok "incdir: missing common include directory skipped" lint
cp "$OUT" "$TMP/inc_skip2.txt"
expect_no_fixed "incdir: no include error for a missing common include directory" \
    "Include directory not found" "$TMP/inc_skip2.txt"
expect_eq "incdir: missing common include directory: only the IP include listed (A3)" \
    "$PRIV_INC" "$(summary_incdirs)"

mv "$SRC/include" "$TMP/private_inc.off"
expect_ok "incdir: no include directory at all PASS" lint
cp "$OUT" "$TMP/inc_none.txt"
expect_no_fixed "incdir: no include directory, no include error" \
    "Include directory not found" "$TMP/inc_none.txt"
expect_eq "incdir: no include directory listed (decoys present)" "" "$(summary_incdirs)"
expect_eq "incdir: no include directory on the command line (decoys present)" "" "$(cmd_incdirs)"

# Boundary: a regular file named include is not a directory.
: > "$SRC/include"
: > "$CMN/include"
expect_ok "incdir: regular files named include skipped" lint
expect_eq "incdir: regular files named include not listed" "" "$(summary_incdirs)"
rm -f "$SRC/include" "$CMN/include"
mv "$TMP/private_inc.off" "$SRC/include"
mv "$TMP/cmn_inc.off" "$CMN/include"
while IFS= read -r d; do rm_empty "$d"; done <<EOF
$DECOYS
EOF
rm_empty "$W/import/v_src/bus/t_lint/include" "$W/ai/v_src/cpu/t_lint/include" \
    "$W/import/v_src/mem/t_lint/include"

# R3: a workspace without src/hdl/private/ at all (a new clone
# before make ip; sources below src/hdl/ai/): make lint runs and
# lists only the include directory that exists.
AI_INC="$(ip_inc ai cpu)"
write_mk ai cpu
mkdir -p "$W/ai/v_src/cpu/t_lint/include"
printf '%s\n' 'module t_ai_only; endmodule' > "$W/ai/v_src/cpu/t_lint/t_ai_only.sv"
mv "$W/private" "$TMP/private_all.off"
expect_ok "incdir: no src/hdl/private at all PASS (R3)" \
    lint HDL_TOP=t_ai_only "HDL_FILES=../../../../src/hdl/ai/v_src/cpu/t_lint/t_ai_only.sv"
cp "$OUT" "$TMP/inc_nopriv.txt"
expect_no_fixed "incdir: no src/hdl/private, no include error (R3)" \
    "Include directory not found" "$TMP/inc_nopriv.txt"
expect_eq "incdir: no src/hdl/private, only the ai/cpu include listed (R3, A3)" "$AI_INC" "$(summary_incdirs)"
expect_eq "incdir: no src/hdl/private, only the ai/cpu include on the command line (R3, A3)" "$AI_INC" \
    "$(cmd_incdirs)"
rmdir "$W/ai/v_src/cpu/t_lint/include"
expect_ok "incdir: no src/hdl/private and no include directory PASS (R3)" \
    lint HDL_TOP=t_ai_only "HDL_FILES=../../../../src/hdl/ai/v_src/cpu/t_lint/t_ai_only.sv"
expect_eq "incdir: no src/hdl/private and no include directory: none listed (R3)" "" "$(summary_incdirs)"
mv "$TMP/private_all.off" "$W/private"
rm -f "$W/ai/v_src/cpu/t_lint/t_ai_only.sv"
rm_empty "$W/ai/v_src/cpu/t_lint"
write_mk private peripheral

# A3: the Makefile that make ip writes drives make lint.
GEN="$WS/ip_projects/ai/mem/t_gen"
expect_ok "generated: make ip NAME=t_gen CATEGORY=mem KIND=ai" \
    make -C "$WS" --no-print-directory ip NAME=t_gen CATEGORY=mem KIND=ai
expect_grep "generated: Makefile sets HDL_KIND := ai (A3)" '^HDL_KIND[[:space:]]*:=[[:space:]]*ai[[:space:]]*$' \
    "$GEN/Makefile"
expect_grep "generated: Makefile sets HDL_CATEGORY := mem (A3)" \
    '^HDL_CATEGORY[[:space:]]*:=[[:space:]]*mem[[:space:]]*$' "$GEN/Makefile"
mkdir -p "$W/ai/v_src/mem/t_gen"
printf '%s\n' 'module t_gen; endmodule' > "$W/ai/v_src/mem/t_gen/t_gen.sv"
expect_ok "generated: make lint with the generated Makefile PASS" \
    make -C "$GEN" --no-print-directory lint HDL_TOP=t_gen "HDL_FILES=../../../../src/hdl/ai/v_src/mem/t_gen/t_gen.sv"
expect_eq "generated: include directories from the generated HDL_KIND and HDL_CATEGORY (A3)" \
    "$(printf '%s\n' "$CMN_INC" ../../../../src/hdl/ai/v_src/mem/t_gen/include)" \
    "$(summary_incdirs "$GEN/reports/lint/SUMMARY.md")"

write_env "$HAVE_VL"
rm -f "$SUMMARY"

# ============================================================
# Verilator Runs
# ============================================================

if [[ "$HAVE_VL" != 1 ]]; then
    for c in "clean design" "known warnings" "submodule warning through top" \
        "syntax error" "missing include header" "LINT_DEFINES passed" \
        "summary has no absolute path" "header warnings" "error in header" \
        "absolute include masked" "relative include outside" "determinism" \
        "absolute include climbing outside" "symlinked include directory with .." \
        "'/' in error messages" \
        "ENABLE_VERILATOR=0 keeps real SUMMARY.md" \
        "incdir: header through common include" \
        "incdir: header through ai include" "incdir: header through import include" \
        "incdir: header of another kind not used" \
        "incdir: project-internal kind include not used" \
        "incdir: instance include not used" "incdir: earlier include directories not used" \
        "incdir: no include directory lint" "incdir: lint without src/hdl/private (R3)" \
        ".v file alone" ".sv top with a .v submodule" ".v file with a SystemVerilog keyword as a name"; do
        not_tested "$c"
    done
else
    # Clean design: sources below src/hdl/private/v_src/peripheral/
    # t_lint, shared header and submodule below
    # src/hdl/private/v_src/common.
    expect_ok "clean design PASS" lint
    expect_grep "clean summary written" '^- Result   : PASS$' "$SUMMARY"
    expect_eq "clean 0 errors" "0" "$(summary_field Errors)"
    expect_eq "clean 0 warnings" "0" "$(summary_field Warnings)"
    expect_eq "clean no defines" "(none)" "$(summary_field Defines)"
    expect_grep "clean top" '^- Top      : t_top$' "$SUMMARY"
    expect_grep "clean tool version" '^- Tool     : Verilator ' "$SUMMARY"
    expect_grep "file list relative to the project" \
        '^- \.\./\.\./\.\./\.\./src/hdl/private/v_src/peripheral/t_lint/t_top\.sv$' "$SUMMARY"
    expect_grep "file list common relative" '^- \.\./\.\./\.\./\.\./src/hdl/private/v_src/common/c_sub\.sv$' "$SUMMARY"
    expect_grep "include dir common relative" \
        '^- \.\./\.\./\.\./\.\./src/hdl/private/v_src/common/include$' "$SUMMARY"
    expect_grep "include dir of the IP relative" \
        '^- \.\./\.\./\.\./\.\./src/hdl/private/v_src/peripheral/t_lint/include$' "$SUMMARY"
    expect_no_fixed "no rtl_common include directory" "rtl_common" "$SUMMARY"
    expect_grep "log first line is CMD" '^CMD: ' <(head -n 1 "$LOG")
    expect_grep "log CMD uses -Wall and --top-module" \
        '--lint-only -Wall -Wno-fatal .*--top-module t_top \.\./\.\./\.\./\.\./src/hdl/private/v_src/peripheral/t_lint/t_top\.sv \.\./\.\./\.\./\.\./src/hdl/private/v_src/common/c_sub\.sv$' \
        <(head -n 1 "$LOG")
    expect_eq "log last line is EXIT: 0" "EXIT: 0" "$(tail -n 1 "$LOG")"

    # Verilog files (.v) are accepted next to .sv files; they are
    # read as SystemVerilog, like a .sv file.
    expect_ok ".v file alone PASS" lint HDL_TOP=t_vmod "HDL_FILES=$S/t_vmod.v"
    expect_grep ".v summary PASS" '^- Result   : PASS$' "$SUMMARY"
    expect_eq ".v 0 errors" "0" "$(summary_field Errors)"
    expect_grep ".v file listed in the summary" "^- $S_RE/t_vmod\\.v\$" "$SUMMARY"
    expect_ok ".sv top with a .v submodule PASS" lint HDL_TOP=t_vtop "HDL_FILES=$S/t_vtop.sv $S/t_vmod.v"
    expect_eq ".sv with .v: 0 errors" "0" "$(summary_field Errors)"
    expect_fail ".v file with a SystemVerilog keyword as a name FAIL" "Lint FAIL" \
        lint HDL_TOP=t_vkey "HDL_FILES=$S/t_vkey.v"
    expect_grep ".v keyword summary FAIL" '^- Result   : FAIL$' "$SUMMARY"

    # Known warnings and a submodule warning through the top.
    expect_ok "known warnings PASS" lint HDL_TOP=t_warn "$WARN_FILES"
    expect_grep "warnings summary PASS" '^- Result   : PASS$' "$SUMMARY"
    expect_eq "warnings 0 errors" "0" "$(summary_field Errors)"
    expect_eq "warnings total" "4" "$(summary_field Warnings)"
    expect_eq "UNUSEDSIGNAL count" "1" "$(type_count UNUSEDSIGNAL)"
    expect_eq "WIDTHTRUNC count" "1" "$(type_count WIDTHTRUNC)"
    expect_eq "WIDTHEXPAND count" "2" "$(type_count WIDTHEXPAND)"
    expect_eq "by file: top" "1" "$(type_count "$S/t_warn.sv")"
    expect_eq "submodule warning through top" "3" "$(type_count "$S/w_sub.sv")"
    expect_grep "warning line format" \
        "^UNUSEDSIGNAL \\| $S_RE/t_warn\\.sv:[0-9]+:[0-9]+ \\| Signal is not used: .spare_i.\$" "$SUMMARY"

    # Syntax error.
    expect_fail "syntax error FAIL" "Lint FAIL" lint HDL_TOP=t_syntax "HDL_FILES=$S/t_syntax.sv"
    expect_grep "syntax error summary FAIL" '^- Result   : FAIL$' "$SUMMARY"
    expect_grep "syntax error listed" "^- \\| $S_RE/t_syntax\\.sv:[0-9]+:[0-9]+ \\| " "$SUMMARY"
    expect_grep "syntax error log EXIT non-zero" '^EXIT: [1-9][0-9]*$' <(tail -n 1 "$LOG")

    # Missing include header.
    expect_fail "missing include header FAIL" "Lint FAIL" lint HDL_TOP=t_noinc "HDL_FILES=$S/t_noinc.sv"
    expect_grep "missing include summary FAIL" '^- Result   : FAIL$' "$SUMMARY"
    expect_grep "missing include listed" 't_missing_header\.svh' "$SUMMARY"
    for s in "$TMP" "$(cd "$TMP" && pwd -P)" "$HOME" "Looked in" "With current working directory"; do
        expect_no_fixed "failed summary has no '$s'" "$s" "$SUMMARY"
    done

    # LINT_DEFINES.
    expect_ok "LINT_DEFINES PASS" lint "LINT_DEFINES=LINT_T_DEF LINT_T_VAL=3"
    expect_eq "LINT_DEFINES in summary" "LINT_T_DEF LINT_T_VAL=3" "$(summary_field Defines)"
    expect_grep "LINT_DEFINES in command" '\+define\+LINT_T_DEF \+define\+LINT_T_VAL=3 ' <(head -n 1 "$LOG")
    expect_eq "LINT_DEFINES changes the design" "1" "$(type_count UNUSEDSIGNAL)"

    # No absolute paths in a passing summary with warnings.
    expect_ok "warnings rerun" lint HDL_TOP=t_warn "$WARN_FILES"
    for s in "$TMP" "$(cd "$TMP" && pwd -P)" "$HOME" "$RTL_ROOT"; do
        expect_no_fixed "summary has no '$s'" "$s" "$SUMMARY"
    done
    expect_eq "summary has no line starting with /" "" "$(grep -n '^/' "$SUMMARY")"
    expect_eq "summary has no source excerpt" "" "$(grep -nE '^ *[0-9]+ \| ' "$SUMMARY")"

    # Determinism: rerun, project cwd, cwd /, symlinked
    # workspace path, locales (a broken locale adds warnings
    # before the version line).
    summary_nodate > "$TMP/sum_base.md"
    for c in rerun cwd root link lc_c lc_broken; do
        case "$c" in
            rerun) lint HDL_TOP=t_warn "$WARN_FILES" ;;
            cwd) (cd "$IP" && make --no-print-directory lint HDL_TOP=t_warn "$WARN_FILES") ;;
            root) (cd / && lint HDL_TOP=t_warn "$WARN_FILES") ;;
            link) ln -s "$WS" "$TMP/ws_link"
                make -C "$TMP/ws_link/ip_projects/private/peripheral/t_lint" --no-print-directory \
                    lint HDL_TOP=t_warn "$WARN_FILES" ;;
            lc_c) LC_ALL=C lint HDL_TOP=t_warn "$WARN_FILES" ;;
            lc_broken) LC_ALL=xx_XX.UTF-8 lint HDL_TOP=t_warn "$WARN_FILES" ;;
        esac >"$OUT" 2>&1
        rc=$?
        summary_nodate > "$TMP/sum_$c.md"
        if [[ $rc -eq 0 ]] && diff "$TMP/sum_base.md" "$TMP/sum_$c.md" >>"$OUT" 2>&1; then
            report ok "deterministic: $c"
        else
            report fail "deterministic: $c"
        fi
    done
    expect_no_fixed "symlinked path name not in summary" "ws_link" "$SUMMARY"

    # Warnings inside headers of both include directories.
    expect_ok "header warnings PASS" lint HDL_TOP=t_hdr "HDL_FILES=$S/t_hdr.sv"
    expect_grep "IP header warning location" \
        "^WIDTHTRUNC \\| $S_RE/include/t_lwarn\\.svh:[0-9]+:[0-9]+ \\| " "$SUMMARY"
    expect_grep "common header warning location" \
        '^WIDTHTRUNC \| \.\./\.\./\.\./\.\./src/hdl/private/v_src/common/include/t_cwarn\.svh:[0-9]+:[0-9]+ \| ' "$SUMMARY"

    # Syntax error inside a header.
    expect_fail "error in header FAIL" "Lint FAIL" lint HDL_TOP=t_errhdr "HDL_FILES=$S/t_errhdr.sv"
    expect_grep "error located in header" "^- \\| $S_RE/include/t_err\\.svh:[0-9]+:[0-9]+ \\| " "$SUMMARY"
    expect_eq "error in header counted once" "1" "$(summary_field Errors)"

    # Header included by its absolute path (workspace src/).
    expect_ok "absolute include PASS" lint HDL_TOP=t_abs "HDL_FILES=$S/t_abs.sv"
    expect_grep "absolute include location masked" \
        '^WIDTHTRUNC \| <RTL_ROOT>/src/hdl/private/v_src/peripheral/t_lint/include/t_abswarn\.svh:[0-9]+:[0-9]+ \| ' \
        "$SUMMARY"
    for s in "$TMP" "$TMP_P" "$HOME"; do
        expect_no_fixed "absolute include summary has no '$s'" "$s" "$SUMMARY"
    done

    # Header included by a relative path climbing out of the workspace.
    BEFORE="$(cksum < "$SUMMARY")"
    expect_fail "relative include outside fails closed" "it would contain a path outside the workspace" \
        lint HDL_TOP=t_rel "HDL_FILES=$S/t_rel.sv"
    expect_eq "relative include outside keeps SUMMARY.md" "$BEFORE" "$(cksum < "$SUMMARY")"

    # Absolute include climbing out through the workspace path, and
    # an include through a symlinked directory followed by "..".
    for t in t_absout t_symdir; do
        expect_fail "$t include outside fails closed" "it would contain a path outside the workspace" \
            lint HDL_TOP=$t "HDL_FILES=$S/$t.sv"
        expect_eq "$t include outside keeps SUMMARY.md" "$BEFORE" "$(cksum < "$SUMMARY")"
    done

    # Errors whose messages contain '/' but no path: SUMMARY written.
    for t in t_slash t_vlt; do
        expect_fail "$t error FAIL" "Lint FAIL" lint HDL_TOP=$t "HDL_FILES=$S/$t.sv"
        expect_grep "$t summary FAIL" '^- Result   : FAIL$' "$SUMMARY"
        expect_grep "$t error listed" "^- \\| $S_RE/$t\\.sv:[0-9]+:[0-9]+ \\| .*'/" "$SUMMARY"
    done

    # ENABLE_VERILATOR=0 keeps a real SUMMARY.md.
    BEFORE="$(reports_checksum)"
    write_env 0
    expect_fail "ENABLE_VERILATOR=0 after a run" "Verilator is disabled" lint
    write_env 1
    expect_eq "ENABLE_VERILATOR=0 keeps real SUMMARY.md" "$BEFORE" "$(reports_checksum)"

    # The shared header is found only through the common include
    # directory.
    mv "$CMN/include" "$TMP/cmn_inc.off"
    expect_fail "incdir: without the common include the shared header is missing" "Lint FAIL" lint
    expect_grep "incdir: shared header listed as missing" 't_defs\.svh' "$SUMMARY"
    mv "$TMP/cmn_inc.off" "$CMN/include"
    expect_ok "incdir: header through common include PASS" lint

    # Headers found through the include directory of the IP in the
    # kind and category of the Makefile (A3; not next to the design
    # file); without the directory the header is missing and
    # Verilator still runs.
    for kc in ai:cpu import:bus; do
        k="${kc%%:*}"; c="${kc#*:}"
        KD="$WS/src/hdl/$k/v_src/$c/t_lint"
        mkdir -p "$KD/include"
        printf '`define T_%s_ONE 1'"'"'b1\n' "$k" > "$KD/include/t_${k}_h.svh"
        cat > "$KD/t_${k}_top.sv" <<EOF
\`include "t_${k}_h.svh"
\`default_nettype none
module t_${k}_top (
    output logic one_o
);
    assign one_o = \`T_${k}_ONE;
endmodule
\`default_nettype wire
EOF
        write_mk "$k" "$c"
        expect_ok "incdir: header through $k include PASS (HDL_KIND=$k HDL_CATEGORY=$c, A3)" \
            lint HDL_TOP=t_${k}_top "HDL_FILES=../../../../src/hdl/$k/v_src/$c/t_lint/t_${k}_top.sv"
        mv "$KD/include" "$TMP/${k}_inc.off"
        expect_fail "incdir: without $k include the header is missing" "Lint FAIL" \
            lint HDL_TOP=t_${k}_top "HDL_FILES=../../../../src/hdl/$k/v_src/$c/t_lint/t_${k}_top.sv"
        expect_grep "incdir: $k header listed as missing" "t_${k}_h\\.svh" "$SUMMARY"
        mv "$TMP/${k}_inc.off" "$KD/include"
        # The include directory of another kind (or category) is not
        # used: with the Makefile of private/peripheral the header is
        # missing.
        write_mk private peripheral
        expect_fail "incdir: header of another kind not used ($k/$c with HDL_KIND=private, A3)" "Lint FAIL" \
            lint HDL_TOP=t_${k}_top "HDL_FILES=../../../../src/hdl/$k/v_src/$c/t_lint/t_${k}_top.sv"
        expect_grep "incdir: $k header listed as missing with HDL_KIND=private" "t_${k}_h\\.svh" "$SUMMARY"
        write_mk "$k" bus
        [[ "$c" == bus ]] && write_mk "$k" cpu
        expect_fail "incdir: header of another category not used ($k/$c with another HDL_CATEGORY, A3)" \
            "Lint FAIL" lint HDL_TOP=t_${k}_top "HDL_FILES=../../../../src/hdl/$k/v_src/$c/t_lint/t_${k}_top.sv"
        write_mk private peripheral
    done

    # R3: Verilator runs in a workspace without src/hdl/private/ at
    # all; only the existing include directory is passed.
    mv "$WS/src/hdl/private" "$TMP/private_all.off"
    write_mk ai cpu
    expect_ok "incdir: lint without src/hdl/private (R3) PASS" \
        lint HDL_TOP=t_ai_top "HDL_FILES=../../../../src/hdl/ai/v_src/cpu/t_lint/t_ai_top.sv"
    expect_eq "incdir: lint without src/hdl/private (R3): only the ai/cpu include listed (A3)" \
        "$(ip_inc ai cpu)" "$(summary_incdirs)"
    write_mk private peripheral
    mv "$TMP/private_all.off" "$WS/src/hdl/private"

    # Include directories inside the project (the dropped layout
    # src/hdl/<kind>/v_src/include) and instance/ are not used.
    for k in private instance; do
        mkdir -p "$IP/src/hdl/$k/v_src/include"
        printf '`define T_P%s_ONE 1'"'"'b1\n' "$k" > "$IP/src/hdl/$k/v_src/include/t_p${k}_h.svh"
        cat > "$SRC/t_p${k}_top.sv" <<EOF
\`include "t_p${k}_h.svh"
module t_p${k}_top (
    output logic one_o
);
    assign one_o = \`T_P${k}_ONE;
endmodule
EOF
        expect_fail "incdir: project-internal $k include not used" "Lint FAIL" \
            lint HDL_TOP=t_p${k}_top "HDL_FILES=$S/t_p${k}_top.sv"
        expect_grep "incdir: project-internal $k header listed as missing" "t_p${k}_h\\.svh" "$SUMMARY"
        rm -rf "$IP/src/hdl/$k" "$SRC/t_p${k}_top.sv"
    done

    # The earlier include directories (the project's src/hdl/include,
    # ip_projects/rtl_common/hdl/include, and the layout before
    # change B: src/hdl/private/<ip>/v_src/include and
    # src/hdl/private/common/v_src/include) are not used.
    mkdir -p "$IP/src/hdl/include" "$WS/ip_projects/rtl_common/hdl/include" \
        "$WS/src/hdl/private/t_lint/v_src/include" "$WS/src/hdl/private/common/v_src/include"
    printf '`define T_E1_ONE 1'"'"'b1\n' > "$IP/src/hdl/include/t_e1_h.svh"
    printf '`define T_E2_ONE 1'"'"'b1\n' > "$WS/ip_projects/rtl_common/hdl/include/t_e2_h.svh"
    printf '`define T_E3_ONE 1'"'"'b1\n' > "$WS/src/hdl/private/t_lint/v_src/include/t_e3_h.svh"
    printf '`define T_E4_ONE 1'"'"'b1\n' > "$WS/src/hdl/private/common/v_src/include/t_e4_h.svh"
    for e in e1 e2 e3 e4; do
        cat > "$SRC/t_${e}_top.sv" <<EOF
\`include "t_${e}_h.svh"
module t_${e}_top (
    output logic one_o
);
    assign one_o = \`T_$(printf '%s' "$e" | tr 'a-z' 'A-Z')_ONE;
endmodule
EOF
        expect_fail "incdir: earlier include directories not used ($e)" "Lint FAIL" \
            lint HDL_TOP=t_${e}_top "HDL_FILES=$S/t_${e}_top.sv"
        expect_grep "incdir: earlier include header listed as missing ($e)" "t_${e}_h\\.svh" "$SUMMARY"
        rm -f "$SRC/t_${e}_top.sv"
    done
    rm -rf "$IP/src/hdl/include" "$WS/ip_projects/rtl_common" "$WS/src/hdl/private/t_lint" \
        "$WS/src/hdl/private/common"

    # No include directory at all.
    mv "$CMN/include" "$TMP/cmn_inc.off"
    mv "$SRC/include" "$TMP/private_inc.off"
    expect_ok "incdir: no include directory lint PASS" \
        lint HDL_TOP=t_warn "$WARN_FILES"
    cp "$OUT" "$TMP/inc_none_vl.txt"
    expect_no_fixed "incdir: no include directory, no include error" \
        "Include directory not found" "$TMP/inc_none_vl.txt"
    mv "$TMP/private_inc.off" "$SRC/include"
    mv "$TMP/cmn_inc.off" "$CMN/include"
fi

# ============================================================
# Summary
# ============================================================

echo
echo "Lint Test: $PASS passed, $FAIL failed, $SKIP not tested"
if (( FAIL > 0 )); then
    exit 1
fi
