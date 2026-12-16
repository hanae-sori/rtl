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
# make lint refuses a workspace inside another git working tree or
# below a .git entry that git cannot use (private_root.sh): stop
# before any row.
"$SCRIPT_DIR/test_preflight.sh" "$TMP" || exit 1

unset HDL_TOP HDL_FILES LINT_DEFINES MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
# The project Makefile variables and those of make ip (CR-B-003,
# CR-B-004).
unset HDL_KIND HDL_CATEGORY CATEGORY KIND NAME PART LOCAL ENC STEP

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
# Copies for the Makefile of the kind ai (write_mk; part C, I13).
mkdir -p "$WS/src/hdl/ai/v_src/peripheral/t_lint_ai"
cp "$SRC/t_top.sv" "$CMN/c_sub.sv" "$WS/src/hdl/ai/v_src/peripheral/t_lint_ai/"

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
    # Part C (I13): a project of the kind ai lists no file below
    # src/hdl/private/, so its Makefile names the copies of the same
    # two files below src/hdl/ai/v_src/peripheral/t_lint_ai/.
    local src='$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_lint' cmn='$(RTL_SRC_DIR)/hdl/private/v_src/common'
    if [[ "$1" == ai* ]]; then
        src='$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_lint_ai'; cmn="$src"
    fi
    {
        echo "PROJECT_NAME := t_lint"
        [[ "$1" == - ]] || printf 'HDL_KIND     := %s\n' "$1"
        [[ "$2" == - ]] || printf 'HDL_CATEGORY := %s\n' "$2"
        cat <<EOF

HDL_TOP   := t_top
HDL_FILES  = $src/t_top.sv \\
             $cmn/c_sub.sv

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
# Part C (I14) changed these rows: make lint refuses LINT_ARG_* on its
# command line, so the check of run_lint.sh is reached by calling the
# script with the environment that ip.mk exports.
# lint_direct <project dir>
lint_direct() {
    env LINT_ARG_PROJECT="$1" LINT_ARG_SHARED= LINT_ARG_KIND=private LINT_ARG_TOP=t_top \
        LINT_ARG_FILES="$SRC/t_top.sv" LINT_ARG_DEFINES= LINT_ARG_INCDIRS= "$WS/common/scripts/run_lint.sh"
}
for p in "$TMP/outside" "$IP/src" "$PD/.t_hid" "$PD/t_nomk" "$WS/src" "$SRC" "$WS/ip_projects/t_flat" \
    "$WS/ip_projects/private/t_cat" "$WS/ip_projects/private/peripheral/t_lint/sub" "$PD" \
    "$WS/ip_projects/private" "$WS/ip_projects"; do
    expect_fail "project directory ${p#"$TMP"/} rejected" "Not an IP project directory" lint_direct "$p"
done
expect_fail "project directory at the old flat place rejected with the expected shape named (upload rules I6)" \
    "Not an IP project directory \(ip_projects/<kind>/<category>/<ip_name>\)" \
    lint_direct "$WS/ip_projects/t_flat"
expect_fail "project directory as LINT_ARG_PROJECT on the make command line refused by ip.mk (I14)" \
    'LINT_ARG_PROJECT cannot be given on the make command line' lint "LINT_ARG_PROJECT=$WS/ip_projects/t_flat"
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
CATS="$WS/common/scripts/hdl_categories.conf"
cp "$CATS" "$TMP/lint_cats.orig"
grep -vx 'peripheral' "$TMP/lint_cats.orig" > "$CATS"
d3_case "D3 HDL_CATEGORY peripheral removed from the list" HDL_CATEGORY private peripheral
{ cat "$TMP/lint_cats.orig"; echo dsp; } > "$CATS"
write_mk private dsp
rm -f "$TMP/vl_called"
expect_ok "D3 HDL_CATEGORY dsp added to the list: lint runs" lint
expect_eq "D3 HDL_CATEGORY dsp added to the list: Verilator called" yes \
    "$([[ -s "$TMP/vl_called" ]] && echo yes || echo no)"
# F2: a list with comments is read as before.
{ echo '# a comment line'; cat "$TMP/lint_cats.orig"; echo 'dsp   # a note'; } > "$CATS"
write_mk private dsp
rm -f "$TMP/vl_called"
expect_ok "D3 category list with comments, HDL_CATEGORY dsp: lint runs (F2)" lint
expect_eq "D3 category list with comments: Verilator called (F2)" yes \
    "$([[ -s "$TMP/vl_called" ]] && echo yes || echo no)"
D3_BEFORE="$(reports_checksum)"
# A list that cannot be read: no category can be valid.
rm -f "$CATS"
d3_case "D3 category list missing" list private peripheral 'category list is refused.*hdl_categories\.conf'
cp "$TMP/lint_cats.orig" "$CATS"
# F4: the file of the former name beside a good list: no category can
# be valid.
printf '%s\n' cpu bus peripheral mem > "${CATS%.conf}.txt"
d3_case "D3 former category list file beside the list (F4)" list private peripheral \
    'category list is refused.*hdl_categories\.conf'
rm -f "${CATS%.conf}.txt"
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
    grep -qF 'hdl_categories.conf' "$1" || echo "list file not named"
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
# exp_incs <kind> <dir>...: the expected include list: the private
# shared include first, except for the kind ai, which never gets it
# (I12, changes I4 and A3 for ai), then the given directories.
exp_incs() {
    local k="$1"; shift
    [[ "$k" == ai ]] || printf '%s\n' "$CMN_INC"
    printf '%s\n' "$@"
}
# inc_what <kind>: the words of a row name for that list.
inc_what() { if [[ "$1" == ai ]]; then echo "no private shared include (I12), only"; else echo "common, then"; fi; }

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
# private:cpu and import:peripheral (part C, I12) keep the order
# "common, then the IP include" checked in the categories whose ai
# rows changed.
for kc in import:bus ai:cpu import:mem private:mem ai:peripheral private:cpu import:peripheral; do
    k="${kc%%:*}"; c="${kc#*:}"
    mkdir -p "$W/$k/v_src/$c/t_lint/include"
    write_mk "$k" "$c"
    expect_ok "incdir: HDL_KIND=$k HDL_CATEGORY=$c PASS" lint
    # Part C (I12) changed the expected list of the kind ai: no
    # private shared include, although it exists here.
    expect_eq "incdir: HDL_KIND=$k HDL_CATEGORY=$c lists $(inc_what "$k") src/hdl/$k/v_src/$c/t_lint/include (A3)" \
        "$(exp_incs "$k" "$(ip_inc "$k" "$c")")" "$(summary_incdirs)"
    expect_eq "incdir: HDL_KIND=$k HDL_CATEGORY=$c command line in order (A3$([[ "$k" == ai ]] && echo ', I12'))" \
        "$(exp_incs "$k" "$(ip_inc "$k" "$c")")" "$(cmd_incdirs)"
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
    # Part C (I13): the kind ai lists the copies below src/hdl/ai/.
    local src='$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_lint' cmn='$(RTL_SRC_DIR)/hdl/private/v_src/common'
    if [[ "$1" == ai ]]; then
        src='$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_lint_ai'; cmn="$src"
    fi
    cat > "$IP/Makefile" <<EOF
PROJECT_NAME := t_lint

HDL_TOP   := t_top
HDL_FILES  = $src/t_top.sv \\
             $cmn/c_sub.sv

include \$(dir \$(abspath \$(lastword \$(MAKEFILE_LIST))))../../../../common/make/ip.mk

HDL_KIND     := $1
HDL_CATEGORY := $2
EOF
}
# import:cpu (part C, I12) keeps the order "common, then the IP
# include" checked for values assigned after the include line.
mkdir -p "$W/import/v_src/cpu/t_lint/include"
for kc in private:peripheral ai:cpu import:cpu; do
    k="${kc%%:*}"; c="${kc#*:}"
    write_mk_after "$k" "$c"
    expect_ok "incdir: HDL_KIND=$k HDL_CATEGORY=$c assigned after the include line PASS (D11)" lint
    # Part C (I12) changed the expected list of ai/cpu (no private
    # shared include); the kind after the include line decides it.
    expect_eq "incdir: assigned after the include line, include directory of $k/$c used (D11$([[ "$k" == ai ]] && echo ', I12'))" \
        "$(exp_incs "$k" "$(ip_inc "$k" "$c")")" "$(summary_incdirs)"
    expect_eq "incdir: assigned after the include line, command line of $k/$c (D11$([[ "$k" == ai ]] && echo ', I12'))" \
        "$(exp_incs "$k" "$(ip_inc "$k" "$c")")" "$(cmd_incdirs)"
done
rmdir "$W/ai/v_src/cpu/t_lint/include" "$W/import/v_src/cpu/t_lint/include"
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
# Part C (I12) changed the expected list: the generated kind ai gets
# no private shared include.
expect_eq "generated: include directories from the generated HDL_KIND and HDL_CATEGORY, no private shared include for ai (A3, I12)" \
    "$(exp_incs ai ../../../../src/hdl/ai/v_src/mem/t_gen/include)" \
    "$(summary_incdirs "$GEN/reports/lint/SUMMARY.md")"
expect_eq "generated: command line the same (A3, I12)" \
    "$(exp_incs ai ../../../../src/hdl/ai/v_src/mem/t_gen/include)" "$(cmd_incdirs "$GEN/reports/lint/lint.log")"
# The order "common, then the IP include" from a generated Makefile,
# with a project of the kind import (part C, I12 moved it off ai).
GENI="$WS/ip_projects/import/bus/t_geni"
expect_ok "generated: make ip NAME=t_geni CATEGORY=bus KIND=import" \
    make -C "$WS" --no-print-directory ip NAME=t_geni CATEGORY=bus KIND=import
printf '%s\n' 'module t_geni; endmodule' > "$W/import/v_src/bus/t_geni/t_geni.sv"
expect_ok "generated: make lint with the generated import Makefile PASS" \
    make -C "$GENI" --no-print-directory lint HDL_TOP=t_geni "HDL_FILES=../../../../src/hdl/import/v_src/bus/t_geni/t_geni.sv"
expect_eq "generated: import/bus lists common, then its own include (A3, I4)" \
    "$(exp_incs import ../../../../src/hdl/import/v_src/bus/t_geni/include)" \
    "$(summary_incdirs "$GENI/reports/lint/SUMMARY.md")"
expect_eq "generated: import/bus command line the same (A3, I4)" \
    "$(exp_incs import ../../../../src/hdl/import/v_src/bus/t_geni/include)" "$(cmd_incdirs "$GENI/reports/lint/lint.log")"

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
# Shared Project of a Category (part C: C4, C5, C6, I2, I3, I4)
# ============================================================
# The shared project ip_projects/<kind>/<category>/common/ (make ip
# NAME=common) lints one module per run: make lint HDL_TOP=<module>
# takes HDL_FILES_<module> and writes reports/lint/<module>.md; the
# full log keeps its name reports/lint/lint.log; no SUMMARY.md is
# written or changed there; one module's run never changes another
# module's summary. HDL_TOP is taken from the make command line only
# there. Every IP project lists, each only where it exists and in
# this order: src/hdl/private/v_src/common/include, the common/include
# of its kind and category, its own include (in a shared project the
# last two are one directory, given once).

SHW="$WS/ip_projects/ai/peripheral/common"
SHS="$WS/src/hdl/ai/v_src/peripheral/common"
SHS_R='$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/common'
SH_INC="../../../../src/hdl/ai/v_src/peripheral/common/include"
expect_ok "shared: make ip NAME=common CATEGORY=peripheral KIND=ai (C3)" \
    make -C "$WS" --no-print-directory ip NAME=common CATEGORY=peripheral KIND=ai
cp "$SHW/Makefile" "$TMP/sh_mk.orig"
# sh_mk [<line>...]: the generated Makefile with the lines before its
# include line; without lines the modules m_one, m_two, m_bad (a
# VHDL file), m_out (a file outside the workspace), m_empty (empty).
sh_mk() {
    {
        grep -v '^include ' "$TMP/sh_mk.orig"
        if [[ $# -eq 0 ]]; then
            echo "HDL_FILES_m_one   = $SHS_R/m_one.sv"
            echo "HDL_FILES_m_two   = $SHS_R/m_two.sv $SHS_R/m_sub.sv"
            echo "HDL_FILES_m_bad   = $SHS_R/m_bad.vhd"
            echo "HDL_FILES_m_out   = $TMP/outside/o_top.sv"
            echo "HDL_FILES_m_empty ="
        else
            printf '%s\n' "$@"
        fi
        grep '^include ' "$TMP/sh_mk.orig"
    } > "$SHW/Makefile"
}
sh_mk
# Review CR-2002: make help of the shared project names the module
# argument and offers no package or release.
make -C "$SHW" --no-print-directory help > "$TMP/sh_help.txt" 2>&1
expect_grep "shared: make help names make lint HDL_TOP=<module> (I2, CR-2002)" 'make lint HDL_TOP=<module>' \
    "$TMP/sh_help.txt"
expect_eq "shared: make help offers no make package or make release (I6, CR-2002)" "" \
    "$(grep -E 'make (package|release)' "$TMP/sh_help.txt")"
mkdir -p "$SHS/include"
cat > "$SHS/include/c_defs.svh" <<'EOF'
`ifndef C_DEFS_SVH
`define C_DEFS_SVH
`define C_W 4
`endif
EOF
cat > "$SHS/m_one.sv" <<'EOF'
`include "c_defs.svh"
`default_nettype none
module m_one (
    input  wire logic             clk,
    input  wire logic [`C_W-1:0]  d_i,
    output logic      [`C_W-1:0]  q_o
);
    always_ff @(posedge clk) q_o <= d_i;
endmodule
`default_nettype wire
EOF
cat > "$SHS/m_sub.sv" <<'EOF'
`default_nettype none
module m_sub (
    input  wire logic       clk,
    input  wire logic [3:0] d_i,
    output logic      [3:0] q_o
);
    always_ff @(posedge clk) q_o <= d_i + 5'd1;
endmodule
`default_nettype wire
EOF
cat > "$SHS/m_two.sv" <<'EOF'
`default_nettype none
module m_two (
    input  wire logic       clk,
    input  wire logic [3:0] d_i,
    output logic      [3:0] q_o
);
    m_sub u_m_sub (.clk(clk), .d_i(d_i), .q_o(q_o));
endmodule
`default_nettype wire
EOF
echo 'entity m_bad is end entity;' > "$SHS/m_bad.vhd"

shlint() { make -C "$SHW" --no-print-directory lint "$@"; }
sh_reports() {
    (cd "$SHW/reports/lint" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)
}
sh_field() { sed -n "s/^- $2 *: //p" "$SHW/reports/lint/$1.md" | head -n 1; }
# sh_files <module>: the design files listed in its summary.
sh_files() { sed -n '/^## Files$/,/^Include directories:$/p' "$SHW/reports/lint/$1.md" | sed -n 's/^- //p'; }
called() { [[ -s "$TMP/vl_called" ]] && echo yes || echo no; }
# kept <name> <file> <checksum before>: the file existed before the run
# and still has that checksum (a missing file never passes).
kept() {
    if [[ -z "$3" || ! -f "$2" ]]; then
        printf 'file missing before or after the run: %s\n' "$2" >"$OUT"
        report fail "$1"
    else
        expect_eq "$1" "$3" "$(cksum < "$2")"
    fi
}

write_env 1 "$TMP/bin/vl_mark"
rm -f "$TMP/vl_called"
expect_ok "shared (fake): make lint HDL_TOP=m_one (C5, I2)" shlint HDL_TOP=m_one
expect_eq "shared (fake): Verilator called for m_one" yes "$(called)"
expect_eq "shared (fake): reports/lint/m_one.md written, no SUMMARY.md (C4, C5, I3)" "yes no" \
    "$([[ -f "$SHW/reports/lint/m_one.md" ]] && echo yes || echo no) $([[ -e "$SHW/reports/lint/SUMMARY.md" ]] && echo yes || echo no)"
expect_eq "shared (fake): m_one.md names the top m_one (C5)" "m_one" "$(sh_field m_one Top)"
expect_eq "shared (fake): m_one.md lists exactly the files of HDL_FILES_m_one (C5)" \
    "../../../../src/hdl/ai/v_src/peripheral/common/m_one.sv" "$(sh_files m_one)"
expect_grep "shared (fake): the full log keeps its name reports/lint/lint.log (C5, I3)" \
    '--top-module m_one \.\./\.\./\.\./\.\./src/hdl/ai/v_src/peripheral/common/m_one\.sv$' \
    <(head -n 1 "$SHW/reports/lint/lint.log")
# I4, I12: the common/include of the category, once (it is the
# project's own include as well); the kind ai gets no private shared
# include, although it exists here (part C, I12, changed these rows).
expect_eq "shared (fake): include directories: the category common include once, no private shared include for ai (C6, I4, I12)" \
    "$(exp_incs ai "$SH_INC")" "$(summary_incdirs "$SHW/reports/lint/m_one.md")"
expect_eq "shared (fake): command line the same, the category one once (C6, I4, I12)" \
    "$(exp_incs ai "$SH_INC")" "$(cmd_incdirs "$SHW/reports/lint/lint.log")"
expect_ok "fixture: the private shared include exists during the shared rows" test -d "$CMN/include"
# The order "private shared, then the category common include once"
# with a shared project of the kind private (part C, I12 moved it off
# ai).
SHP_P="$WS/ip_projects/private/bus/common"
expect_ok "shared private: make ip NAME=common CATEGORY=bus KIND=private (C3)" \
    make -C "$WS" --no-print-directory ip NAME=common CATEGORY=bus KIND=private
printf '%s\n' 'module p_one; endmodule' > "$W/private/v_src/bus/common/p_one.sv"
{
    grep -v '^include ' "$SHP_P/Makefile"
    echo 'HDL_FILES_p_one = $(RTL_SRC_DIR)/hdl/private/v_src/bus/common/p_one.sv'
    grep '^include ' "$SHP_P/Makefile"
} > "$TMP/mk.shp"
cp "$TMP/mk.shp" "$SHP_P/Makefile"
expect_ok "shared private (fake): make lint HDL_TOP=p_one" make -C "$SHP_P" --no-print-directory lint HDL_TOP=p_one
expect_eq "shared private (fake): include directories: private shared, then the category common include once (C6, I4)" \
    "$(exp_incs private ../../../../src/hdl/private/v_src/bus/common/include)" \
    "$(summary_incdirs "$SHP_P/reports/lint/p_one.md")"
expect_eq "shared private (fake): command line the same (C6, I4)" \
    "$(exp_incs private ../../../../src/hdl/private/v_src/bus/common/include)" \
    "$(cmd_incdirs "$SHP_P/reports/lint/lint.log")"
rm -f "$W/private/v_src/bus/common/p_one.sv"
M1="$(cksum < "$SHW/reports/lint/m_one.md" 2>/dev/null)"
rm -f "$TMP/vl_called"
expect_ok "shared (fake): make lint HDL_TOP=m_two (C5, I2)" shlint HDL_TOP=m_two
expect_eq "shared (fake): reports/lint/m_two.md written (C4, C5)" "m_two" "$(sh_field m_two Top)"
expect_eq "shared (fake): m_two.md lists the two files of HDL_FILES_m_two in order (C5)" \
    "$(printf '%s\n' ../../../../src/hdl/ai/v_src/peripheral/common/m_two.sv \
        ../../../../src/hdl/ai/v_src/peripheral/common/m_sub.sv)" "$(sh_files m_two)"
kept "shared (fake): the m_two run left m_one.md unchanged (I3)" "$SHW/reports/lint/m_one.md" "$M1"
expect_grep "shared (fake): lint.log now holds the m_two run (C5, I3)" '--top-module m_two ' \
    <(head -n 1 "$SHW/reports/lint/lint.log")
M2="$(cksum < "$SHW/reports/lint/m_two.md" 2>/dev/null)"
expect_ok "shared (fake): make lint HDL_TOP=m_one again" shlint HDL_TOP=m_one
kept "shared (fake): the m_one run left m_two.md unchanged (I3)" "$SHW/reports/lint/m_two.md" "$M2"
# Fail closed per module (I3): a summary that would hold an absolute
# path is not written; the module's earlier summary and the other
# module's summary stay; no SUMMARY.md, no temporary file.
M1="$(cksum < "$SHW/reports/lint/m_one.md" 2>/dev/null)"
fake_vl vl_form 0 "%Warning-FORM: src/hdl/x.sv:1:1: see [/opt/v]"
write_env 1 "$TMP/bin/vl_form"
expect_fail "shared (fake): m_one summary with an absolute path fails closed (I3)" \
    'm_one\.md not written: it would contain an absolute path' shlint HDL_TOP=m_one
kept "  m_one.md kept (I3)" "$SHW/reports/lint/m_one.md" "$M1"
kept "  m_two.md kept (I3)" "$SHW/reports/lint/m_two.md" "$M2"
expect_eq "  reports/lint/ holds lint.log, m_one.md, m_two.md only, no SUMMARY.md (I3)" \
    "$(printf '%s\n' lint.log m_one.md m_two.md)" "$(ls -A "$SHW/reports/lint" | grep -vx '\.gitkeep' | LC_ALL=C sort)"
# CR-2007: the user name and a path outside the workspace fail closed
# for <module>.md as for SUMMARY.md.
write_env 1 "$TMP/bin/vl_user"
expect_fail "shared (fake): m_one summary with the user name fails closed (I3, CR-2007)" \
    'm_one\.md not written: it would contain the user name' shlint HDL_TOP=m_one
kept "  m_one.md kept (I3)" "$SHW/reports/lint/m_one.md" "$M1"
kept "  m_two.md kept (I3)" "$SHW/reports/lint/m_two.md" "$M2"
expect_eq "  reports/lint/ holds lint.log, m_one.md, m_two.md only, no SUMMARY.md, no temporary file (I3)" \
    "$(printf '%s\n' lint.log m_one.md m_two.md)" "$(ls -A "$SHW/reports/lint" | grep -vx '\.gitkeep' | LC_ALL=C sort)"
write_env 1 "$TMP/bin/vl_climb"
expect_fail "shared (fake): m_one summary with a path outside the workspace fails closed (I3, CR-2007)" \
    'm_one\.md not written: it would contain a path outside the workspace' shlint HDL_TOP=m_one
kept "  m_one.md kept (I3)" "$SHW/reports/lint/m_one.md" "$M1"
kept "  m_two.md kept (I3)" "$SHW/reports/lint/m_two.md" "$M2"
expect_eq "  reports/lint/ holds lint.log, m_one.md, m_two.md only, no SUMMARY.md, no temporary file (I3)" \
    "$(printf '%s\n' lint.log m_one.md m_two.md)" "$(ls -A "$SHW/reports/lint" | grep -vx '\.gitkeep' | LC_ALL=C sort)"
write_env 1 "$TMP/bin/vl_mark"
# CR-2007: <module>.md that is a symbolic link is refused; nothing is
# written through the link; the other summary stays.
echo "victim" > "$TMP/sh_victim"
mv "$SHW/reports/lint/m_two.md" "$TMP/sh_m_two.keep"
ln -s "$TMP/sh_victim" "$SHW/reports/lint/m_two.md"
expect_fail "shared (fake): reports/lint/m_two.md that is a symbolic link refused (I3, CR-2007)" \
    'must not be a symbolic link: reports/lint/m_two\.md' shlint HDL_TOP=m_two
expect_eq "  nothing written through the link" "victim" "$(cat "$TMP/sh_victim")"
kept "  m_one.md kept (I3)" "$SHW/reports/lint/m_one.md" "$M1"
expect_eq "  no SUMMARY.md (I3)" no "$([[ -e "$SHW/reports/lint/SUMMARY.md" ]] && echo yes || echo no)"
rm -f "$SHW/reports/lint/m_two.md"
mv "$TMP/sh_m_two.keep" "$SHW/reports/lint/m_two.md"
expect_eq "shared (fake): reports/lint/ holds lint.log, m_one.md, m_two.md only (C4, I3)" \
    "$(printf '%s\n' lint.log m_one.md m_two.md)" "$(ls -A "$SHW/reports/lint" | grep -vx '\.gitkeep' | LC_ALL=C sort)"
# A SUMMARY.md that is there is not changed by a module run (I3).
echo "previous summary" > "$SHW/reports/lint/SUMMARY.md"
expect_ok "shared (fake): make lint HDL_TOP=m_one with a SUMMARY.md present" shlint HDL_TOP=m_one
expect_eq "shared (fake): SUMMARY.md unchanged (I3)" "previous summary" "$(cat "$SHW/reports/lint/SUMMARY.md")"
rm -f "$SHW/reports/lint/SUMMARY.md"

# I2: refused before Verilator runs; the reports stay as they are.
# sh_refused <name> <pattern> <command...>
sh_refused() {
    local name="$1" pat="$2" rb
    shift 2
    rm -f "$TMP/vl_called"
    rb="$(sh_reports)"
    expect_fail "$name" "$pat" "$@"
    expect_eq "  Verilator not run" no "$([[ -e "$TMP/vl_called" ]] && echo yes || echo no)"
    expect_eq "  reports unchanged" "$rb" "$(sh_reports)"
}
sh_refused "shared: make lint without HDL_TOP refused, the message shows the call (I2)" \
    'make lint HDL_TOP=<module>' shlint
sh_refused "shared: make lint HDL_TOP= (empty) refused (I2)" 'make lint HDL_TOP=<module>' shlint HDL_TOP=
sh_refused "shared: HDL_TOP from the environment refused (I2)" 'HDL_TOP.*command line' \
    env "${MK_ENV_UNSET[@]}" HDL_TOP=m_one make -C "$SHW" --no-print-directory lint
sh_refused "shared: HDL_TOP from the environment under make -e refused (I2)" 'HDL_TOP.*command line' \
    env "${MK_ENV_UNSET[@]}" HDL_TOP=m_one make -C "$SHW" --no-print-directory -e lint
sh_mk "HDL_TOP := m_one" "HDL_FILES_m_one = $SHS_R/m_one.sv"
sh_refused "shared: HDL_TOP set in the project Makefile refused (I2)" 'HDL_TOP.*command line' shlint
sh_mk "HDL_TOP ?= m_one" "HDL_FILES_m_one = $SHS_R/m_one.sv"
sh_refused "shared: HDL_TOP set with ?= in the project Makefile refused (I2)" 'HDL_TOP.*command line' shlint
sh_mk "override HDL_TOP := m_one" "HDL_FILES_m_one = $SHS_R/m_one.sv"
sh_refused "shared: override HDL_TOP in the project Makefile refused, also with HDL_TOP on the command line (I2)" \
    'HDL_TOP.*command line' shlint HDL_TOP=m_one
sh_mk
sh_refused "shared: a module without HDL_FILES_<module> refused (I2)" 'HDL_FILES_m_none' shlint HDL_TOP=m_none
sh_refused "shared: a module whose HDL_FILES_<module> is empty refused (I2)" 'HDL_FILES_m_empty' \
    shlint HDL_TOP=m_empty
for t in 1m 'm-one' 'm.one' 'm$$x' 'm one' 'm/one' '../m_one'; do
    sh_refused "shared: malformed module name '$t' refused (I2)" 'HDL_TOP' shlint "HDL_TOP=$t"
done
sh_refused "shared: HDL_FILES_<module> with a VHDL file refused like HDL_FILES (I2)" \
    'only \.sv and \.v files' shlint HDL_TOP=m_bad
sh_refused "shared: HDL_FILES_<module> with a file outside the workspace refused like HDL_FILES (I2)" \
    'HDL file outside the workspace' shlint HDL_TOP=m_out
expect_eq "shared: no SUMMARY.md after the refused runs (I3)" no \
    "$([[ -e "$SHW/reports/lint/SUMMARY.md" ]] && echo yes || echo no)"
# Boundary: module names of the allowed form, a leading _ and capitals.
sh_mk "HDL_FILES__m_u = $SHS_R/m_one.sv" "HDL_FILES_M_Cap2 = $SHS_R/m_one.sv"
expect_ok "shared (fake): module name with a leading _ accepted (I2)" shlint HDL_TOP=_m_u
expect_ok "shared (fake): module name with capitals and digits accepted (I2)" shlint HDL_TOP=M_Cap2
expect_eq "shared (fake): their summaries _m_u.md and M_Cap2.md (C5)" "yes yes" \
    "$([[ -f "$SHW/reports/lint/_m_u.md" ]] && echo yes || echo no) $([[ -f "$SHW/reports/lint/M_Cap2.md" ]] && echo yes || echo no)"
rm -f "$SHW/reports/lint/_m_u.md" "$SHW/reports/lint/M_Cap2.md"
# D-3 (decision accepted by the Lead): a module named SUMMARY, in any
# letter case, is refused in a shared project (its summary would be
# SUMMARY.md, I3).
sh_mk "HDL_FILES_SUMMARY = $SHS_R/m_one.sv" "HDL_FILES_Summary = $SHS_R/m_one.sv" \
    "HDL_FILES_summary = $SHS_R/m_one.sv"
for t in SUMMARY Summary summary; do
    sh_refused "shared: module name '$t' refused (D-3, I3)" 'HDL_TOP.*SUMMARY' shlint "HDL_TOP=$t"
done
expect_eq "shared: no summary file of a SUMMARY module (D-3, I3)" "" \
    "$(ls -A "$SHW/reports/lint" | grep -ix 'summary\.md')"
# D-3: the scripts stop when PROJECT_NAME is common and the directory
# is not, or the other way round.
{
    grep -v '^include ' "$TMP/sh_mk.orig" | sed 's/^PROJECT_NAME[[:space:]]*:=.*/PROJECT_NAME := m_one/'
    echo "HDL_TOP   := m_one"
    echo "HDL_FILES  = $SHS_R/m_one.sv"
    grep '^include ' "$TMP/sh_mk.orig"
} > "$SHW/Makefile"
expect_eq "fixture: the shared project directory with PROJECT_NAME m_one" 1 \
    "$(grep -c '^PROJECT_NAME := m_one$' "$SHW/Makefile")"
sh_refused "shared: the directory common with another PROJECT_NAME refused (D-3)" 'PROJECT_NAME.*common' shlint
sh_refused "  also with HDL_TOP on the command line (D-3)" 'PROJECT_NAME.*common' shlint HDL_TOP=m_one
sh_mk
{
    echo "PROJECT_NAME := common"
    echo "HDL_KIND     := private"
    echo "HDL_CATEGORY := peripheral"
    echo "HDL_FILES_t_top = \$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_lint/t_top.sv"
    echo "include \$(dir \$(abspath \$(lastword \$(MAKEFILE_LIST))))../../../../common/make/ip.mk"
} > "$IP/Makefile"
rm -f "$TMP/vl_called"
LB="$(cd "$IP/reports/lint" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)"
expect_fail "ordinary: PROJECT_NAME common in the directory t_lint refused (D-3)" 'PROJECT_NAME.*common' \
    lint HDL_TOP=t_top
expect_eq "  Verilator not run" no "$([[ -e "$TMP/vl_called" ]] && echo yes || echo no)"
expect_eq "  reports unchanged, no t_top.md" "$LB" \
    "$(cd "$IP/reports/lint" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)"
write_mk private peripheral

# C5, C6, I4 in an ordinary IP project (t_lint): the summary stays
# reports/lint/SUMMARY.md; the common/include of its kind and category
# comes between the private shared include and its own include; the
# common/include of another kind or category, and common/include
# below vhd_src/, are not listed.
mkdir -p "$W/private/v_src/peripheral/common/include" "$W/ai/v_src/bus/common/include" \
    "$W/import/v_src/peripheral/common/include" "$W/private/v_src/bus/common/include" \
    "$W/private/vhd_src/peripheral/common/include"
CAT_INC="../../../../src/hdl/private/v_src/peripheral/common/include"
write_mk private peripheral
rm -f "$SUMMARY"
expect_ok "ordinary (fake): make lint with a category common include" lint
expect_eq "ordinary (fake): include directories in the order private shared, category common, own (C6, I4)" \
    "$(printf '%s\n' "$CMN_INC" "$CAT_INC" "$PRIV_INC")" "$(summary_incdirs)"
expect_eq "ordinary (fake): command line in the same order (C6, I4)" \
    "$(printf '%s\n' "$CMN_INC" "$CAT_INC" "$PRIV_INC")" "$(cmd_incdirs)"
expect_eq "ordinary (fake): summary is still reports/lint/SUMMARY.md, no <top>.md (C5)" "yes no" \
    "$([[ -f "$SUMMARY" ]] && echo yes || echo no) $([[ -e "$IP/reports/lint/t_top.md" ]] && echo yes || echo no)"
mkdir -p "$W/ai/v_src/bus/t_lint/include"
write_mk ai bus
expect_ok "ordinary (fake): HDL_KIND=ai HDL_CATEGORY=bus with a category common include" lint
# Part C (I12) changed this row: no private shared include for ai.
expect_eq "ordinary (fake): ai/bus lists its own category common include only, no private shared include (C6, I4, I12)" \
    "$(exp_incs ai ../../../../src/hdl/ai/v_src/bus/common/include "$(ip_inc ai bus)")" \
    "$(summary_incdirs)"
expect_eq "ordinary (fake): ai/bus command line the same (C6, I12)" \
    "$(exp_incs ai ../../../../src/hdl/ai/v_src/bus/common/include "$(ip_inc ai bus)")" "$(cmd_incdirs)"
rm_empty "$W/ai/v_src/bus/t_lint/include"
write_mk private peripheral
mv "$W/private/v_src/peripheral/common/include" "$TMP/cat_inc.off"
expect_ok "ordinary (fake): category common include missing, skipped" lint
expect_eq "ordinary (fake): without the category common include the list is as before (C6)" \
    "$(printf '%s\n' "$CMN_INC" "$PRIV_INC")" "$(summary_incdirs)"
mv "$TMP/cat_inc.off" "$W/private/v_src/peripheral/common/include"
: > "$TMP/cat_inc_file"
rmdir "$W/private/v_src/peripheral/common/include"
cp "$TMP/cat_inc_file" "$W/private/v_src/peripheral/common/include"
expect_ok "ordinary (fake): a regular file named include below the category common" lint
expect_eq "ordinary (fake): a regular file named include is not listed (C6)" \
    "$(printf '%s\n' "$CMN_INC" "$PRIV_INC")" "$(summary_incdirs)"
rm -f "$W/private/v_src/peripheral/common/include"
mkdir -p "$W/private/v_src/peripheral/common/include"

# I13 (review CR-2001 c): in a project of the kind ai, make lint refuses
# an HDL_FILES entry (also HDL_FILES_<module>) below src/hdl/private/
# before Verilator runs; nothing is written. The same entry is accepted
# in a private and an import project.
I13_PAT='of the kind ai must not name a file below src/hdl/private/'
write_env 1 "$TMP/bin/vl_mark"
# i13_refused <name> <project dir> <make args...>: refused, Verilator
# not run, reports/lint of that project unchanged.
i13_refused() {
    local name="$1" d="$2" rb
    shift 2
    rm -f "$TMP/vl_called"
    rb="$(cd "$d/reports/lint" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)"
    expect_fail "$name" "$I13_PAT" make -C "$d" --no-print-directory "$@"
    expect_eq "  Verilator not run" no "$([[ -e "$TMP/vl_called" ]] && echo yes || echo no)"
    expect_eq "  reports/lint unchanged" "$rb" \
        "$(cd "$d/reports/lint" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)"
}
PRV_REL="../../../../src/hdl/private/v_src/common/c_sub.sv"
i13_refused "I13 ordinary ai: HDL_FILES with a file of src/hdl/private/ refused (A7, I13)" "$GEN" \
    lint HDL_TOP=t_gen "HDL_FILES=../../../../src/hdl/ai/v_src/mem/t_gen/t_gen.sv $PRV_REL"
i13_refused "I13 ordinary ai: the same file given through \$(RTL_SRC_DIR) refused (A7, I13)" "$GEN" \
    lint HDL_TOP=t_gen 'HDL_FILES=$(RTL_SRC_DIR)/hdl/ai/v_src/mem/t_gen/t_gen.sv $(RTL_SRC_DIR)/hdl/private/v_src/common/c_sub.sv'
i13_refused "I13 ordinary ai: a path that climbs from src/hdl/ai/ into src/hdl/private/ refused (A7, I13)" "$GEN" \
    lint HDL_TOP=t_gen "HDL_FILES=../../../../src/hdl/ai/../private/v_src/common/c_sub.sv"
# Boundary: a directory link below src/hdl/ai/ into src/hdl/private/;
# the check uses the physical path.
ln -s ../../../private/v_src/common "$W/ai/v_src/peripheral/i13_lnk"
i13_refused "I13 ordinary ai: a file reached through a directory link from src/hdl/ai/ into src/hdl/private/ refused (A7, I13)" \
    "$GEN" lint HDL_TOP=t_gen \
    "HDL_FILES=../../../../src/hdl/ai/v_src/mem/t_gen/t_gen.sv ../../../../src/hdl/ai/v_src/peripheral/i13_lnk/c_sub.sv"
rm -f "$W/ai/v_src/peripheral/i13_lnk"
sh_mk "HDL_FILES_m_prv = $SHS_R/m_one.sv \$(RTL_SRC_DIR)/hdl/private/v_src/common/c_sub.sv"
i13_refused "I13 shared ai: HDL_FILES_<module> with a file of src/hdl/private/ refused (A7, I13)" "$SHW" \
    lint HDL_TOP=m_prv
sh_mk
rm -f "$TMP/vl_called"
expect_ok "I13 ordinary private: the same file accepted (I4, I13)" lint
expect_eq "  Verilator run" yes "$(called)"
expect_grep "  SUMMARY.md lists the file of src/hdl/private/" "^- \\.\\./\\.\\./\\.\\./\\.\\./src/hdl/private/v_src/common/c_sub\\.sv\$" \
    "$SUMMARY"
rm -f "$TMP/vl_called"
expect_ok "I13 ordinary import: the same file accepted (I4, I13)" \
    make -C "$GENI" --no-print-directory lint HDL_TOP=t_geni \
    "HDL_FILES=../../../../src/hdl/import/v_src/bus/t_geni/t_geni.sv $PRV_REL"
expect_eq "  Verilator run" yes "$(called)"

# I14 (review CR-2003): a LINT_ARG_* value on the make command line
# stops make lint; Verilator is not run; no summary changes. The same
# names in the environment keep today's behaviour: the value of ip.mk
# wins.
# i14_pat <name>: the refusal of ip.mk for that variable.
i14_pat() { printf '%s cannot be given on the make command line' "$1"; }
for v in LINT_ARG_PROJECT LINT_ARG_SHARED LINT_ARG_TOP LINT_ARG_FILES LINT_ARG_DEFINES LINT_ARG_INCDIRS \
    LINT_ARG_KIND; do
    sh_refused "I14 shared: $v on the make command line refused (I14)" "$(i14_pat "$v")" shlint HDL_TOP=m_one "$v=m_two"
done
sh_refused "I14 shared: HDL_TOP=m_one LINT_ARG_TOP=m_two does not write m_two.md (I3, I14)" "$(i14_pat LINT_ARG_TOP)" \
    shlint HDL_TOP=m_one LINT_ARG_TOP=m_two
I13_PAT="$(i14_pat LINT_ARG_INCDIRS)" i13_refused \
    "I14 ordinary ai: LINT_ARG_INCDIRS with the private shared include refused (I12, I14)" "$GEN" \
    lint HDL_TOP=t_gen "HDL_FILES=../../../../src/hdl/ai/v_src/mem/t_gen/t_gen.sv" \
    "LINT_ARG_INCDIRS=../../../../src/hdl/private/v_src/common/include"
I13_PAT="$(i14_pat LINT_ARG_TOP)" i13_refused \
    "I14 ordinary private: LINT_ARG_TOP on the make command line refused (I14)" "$IP" lint LINT_ARG_TOP=c_sub
M1="$(cksum < "$SHW/reports/lint/m_one.md" 2>/dev/null)"
M2="$(cksum < "$SHW/reports/lint/m_two.md" 2>/dev/null)"
rm -f "$TMP/vl_called"
expect_ok "I14 shared: LINT_ARG_TOP=m_two in the environment, the value of ip.mk wins (I14)" \
    env "${MK_ENV_UNSET[@]}" LINT_ARG_TOP=m_two make -C "$SHW" --no-print-directory lint HDL_TOP=m_one
expect_eq "  m_one.md names m_one; m_two.md unchanged (I3)" "m_one $M2" \
    "$(sh_field m_one Top) $(cksum < "$SHW/reports/lint/m_two.md" 2>/dev/null)"
expect_ok "I14 shared: the same under make -e (I14)" \
    env "${MK_ENV_UNSET[@]}" LINT_ARG_TOP=m_two make -C "$SHW" --no-print-directory -e lint HDL_TOP=m_one
expect_eq "  m_one.md names m_one; m_two.md unchanged (I3)" "m_one $M2" \
    "$(sh_field m_one Top) $(cksum < "$SHW/reports/lint/m_two.md" 2>/dev/null)"

# I15 (review CR-2101): a project below ip_projects/ai/ is a project of
# the kind ai whatever kind value it gets; run_lint.sh refuses, before
# Verilator runs, a design file and an include directory whose physical
# path is below src/hdl/private/. So no make variable (HDL_KIND,
# LINT_INCDIRS, LINT_INCDIR_CANDIDATES; command line, or the
# environment with make -e) brings private code or headers into an ai
# project. Projects below ip_projects/private/ and ip_projects/import/
# are unaffected.
# The refusals of run_lint.sh for a project below ip_projects/ai/ with
# the kind value <k> (ai: I13 wording; private or import: I15 wording).
i15_why() { if [[ "$1" == ai ]]; then echo 'of the kind ai'; else echo "below ip_projects/ai/ \\(HDL_KIND $1\\)"; fi; }
i15_file_pat() { echo "HDL_FILES of a project $(i15_why "$1") must not name a file below src/hdl/private/"; }
i15_inc_pat() { echo "Include directory of a project $(i15_why "$1") must not be in src/hdl/private/"; }
# Both a file and an include directory are private: either refusal.
i15_any_pat() { echo "($(i15_file_pat "$1")|$(i15_inc_pat "$1"))"; }
PINC_ABS="$WS/src/hdl/private/v_src/common/include"
GEN_FILE="../../../../src/hdl/ai/v_src/mem/t_gen/t_gen.sv"
# A module of the ai project that includes p_only.svh, a header that
# exists only in the private shared include.
printf '`define P_ONLY_W 4\n' > "$CMN/include/p_only.svh"
printf '`include "p_only.svh"\nmodule t_p15 (output logic [`P_ONLY_W-1:0] q_o);\n    assign q_o = '"'"'0;\nendmodule\n' \
    > "$W/ai/v_src/mem/t_gen/t_p15.sv"
P15_FILE="../../../../src/hdl/ai/v_src/mem/t_gen/t_p15.sv"
# lint_reports <project dir>: checksums of its reports/lint files.
lint_reports() {
    (cd "$1/reports/lint" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)
}
# i15_refused <name> <pattern> <project dir> <command...>: refused,
# Verilator not run, reports/lint of that project unchanged.
i15_refused() {
    local name="$1" pat="$2" d="$3" rb
    shift 3
    rm -f "$TMP/vl_called"
    rb="$(lint_reports "$d")"
    expect_fail "$name" "$pat" "$@"
    expect_eq "  Verilator not run" no "$([[ -e "$TMP/vl_called" ]] && echo yes || echo no)"
    expect_eq "  reports/lint unchanged" "$rb" "$(lint_reports "$d")"
}
mkg() { make -C "$GEN" --no-print-directory "$@"; }
expect_ok "fixture: the ai project t_gen has a summary before the I15 rows" test -f "$GEN/reports/lint/SUMMARY.md"
for k in private import; do
    i15_refused "I15 ordinary ai: make lint HDL_KIND=$k with a file of src/hdl/private/ refused (A7, I15)" \
        "$(i15_any_pat "$k")" "$GEN" mkg lint "HDL_KIND=$k" HDL_TOP=t_gen "HDL_FILES=$GEN_FILE $PRV_REL"
    i15_refused "I15 ordinary ai: make lint HDL_KIND=$k with a module that includes p_only.svh refused (A7, I12, I15)" \
        "$(i15_inc_pat "$k")" "$GEN" mkg lint "HDL_KIND=$k" HDL_TOP=t_p15 "HDL_FILES=$P15_FILE"
done
for v in LINT_INCDIRS LINT_INCDIR_CANDIDATES; do
    i15_refused "I15 ordinary ai: $v=<private shared include> on the command line refused (A7, I12, I15)" \
        "$(i15_inc_pat ai)" "$GEN" mkg lint HDL_TOP=t_p15 "HDL_FILES=$P15_FILE" "$v=$PINC_ABS"
    i15_refused "I15 ordinary ai: $v=<private shared include> from the environment with make -e refused (A7, I12, I15)" \
        "$(i15_inc_pat ai)" "$GEN" env "${MK_ENV_UNSET[@]}" "$v=$PINC_ABS" \
        make -C "$GEN" --no-print-directory -e lint HDL_TOP=t_p15 "HDL_FILES=$P15_FILE"
done
# The shared project of ai/peripheral.
expect_ok "fixture: the shared ai project has m_one.md before the I15 rows" test -f "$SHW/reports/lint/m_one.md"
i15_refused "I15 shared ai: make lint HDL_KIND=private HDL_TOP=m_one refused (the private shared include) (A7, I15)" \
    "$(i15_inc_pat private)" "$SHW" shlint HDL_KIND=private HDL_TOP=m_one
sh_mk "HDL_FILES_m_prv = $SHS_R/m_one.sv \$(RTL_SRC_DIR)/hdl/private/v_src/common/c_sub.sv"
i15_refused "I15 shared ai: make lint HDL_KIND=import with HDL_FILES_<module> naming a file of src/hdl/private/ refused (A7, I15)" \
    "$(i15_any_pat import)" "$SHW" shlint HDL_KIND=import HDL_TOP=m_prv
sh_mk
i15_refused "I15 shared ai: LINT_INCDIRS=<private shared include> on the command line refused (A7, I15)" \
    "$(i15_inc_pat ai)" "$SHW" shlint HDL_TOP=m_one "LINT_INCDIRS=$PINC_ABS"
i15_refused "I15 shared ai: LINT_INCDIR_CANDIDATES=<private shared include> with make -e refused (A7, I15)" \
    "$(i15_inc_pat ai)" "$SHW" env "${MK_ENV_UNSET[@]}" "LINT_INCDIR_CANDIDATES=$PINC_ABS" \
    make -C "$SHW" --no-print-directory -e lint HDL_TOP=m_one
# Direct calls of run_lint.sh: the place decides, also with the kind
# value private.
# lint_call <VAR=value>...: run_lint.sh with the variables that ip.mk
# exports (defaults: the private project t_lint), then the given ones.
lint_call() {
    env LINT_ARG_PROJECT="$IP" LINT_ARG_SHARED= LINT_ARG_KIND=private LINT_ARG_TOP=t_top \
        LINT_ARG_FILES="$SRC/t_top.sv" LINT_ARG_DEFINES= LINT_ARG_INCDIRS= "$@" "$WS/common/scripts/run_lint.sh"
}
i15_refused "I15 direct call: kind value private at the place ip_projects/ai/, a file of src/hdl/private/ refused (A7, I15)" \
    "$(i15_file_pat private)" "$GEN" lint_call LINT_ARG_PROJECT="$GEN" LINT_ARG_KIND=private LINT_ARG_TOP=t_gen \
    LINT_ARG_FILES="$W/ai/v_src/mem/t_gen/t_gen.sv $CMN/c_sub.sv"
i15_refused "I15 direct call: kind value private at the place ip_projects/ai/, the private shared include refused (A7, I15)" \
    "$(i15_inc_pat private)" "$GEN" lint_call LINT_ARG_PROJECT="$GEN" LINT_ARG_KIND=private LINT_ARG_TOP=t_p15 \
    LINT_ARG_FILES="$W/ai/v_src/mem/t_gen/t_p15.sv" LINT_ARG_INCDIRS="$PINC_ABS"
i15_refused "I15 direct call: kind value import at the place ip_projects/ai/, the private shared include refused (A7, I15)" \
    "$(i15_inc_pat import)" "$GEN" lint_call LINT_ARG_PROJECT="$GEN" LINT_ARG_KIND=import LINT_ARG_TOP=t_p15 \
    LINT_ARG_FILES="$W/ai/v_src/mem/t_gen/t_p15.sv" LINT_ARG_INCDIRS="$PINC_ABS"
# Controls: private and import projects keep the private file and
# include; an ai project with ai files and the ai category include
# passes.
rm -f "$TMP/vl_called"
expect_ok "I15 control: private project with a file of src/hdl/private/ and the private shared include PASS (I4, I15)" lint
expect_eq "  Verilator run" yes "$(called)"
expect_eq "  the private shared include is listed first (I4)" "$CMN_INC" "$(summary_incdirs | head -n 1)"
rm -f "$TMP/vl_called"
expect_ok "I15 control: private project with LINT_INCDIRS=<private shared include> on the command line PASS (I15)" \
    lint "LINT_INCDIRS=$PINC_ABS"
expect_eq "  Verilator run" yes "$(called)"
rm -f "$TMP/vl_called"
expect_ok "I15 control: import project with a file of src/hdl/private/ and the private shared include PASS (I4, I15)" \
    make -C "$GENI" --no-print-directory lint HDL_TOP=t_geni \
    "HDL_FILES=../../../../src/hdl/import/v_src/bus/t_geni/t_geni.sv $PRV_REL"
expect_eq "  Verilator run" yes "$(called)"
expect_eq "  the private shared include is listed first (I4)" "$CMN_INC" "$(summary_incdirs "$GENI/reports/lint/SUMMARY.md" | head -n 1)"
mkdir -p "$W/ai/v_src/mem/common/include"
rm -f "$TMP/vl_called"
expect_ok "I15 control: ai project with ai files only and the ai category include PASS (I12, I15)" \
    mkg lint HDL_TOP=t_p15 "HDL_FILES=$P15_FILE"
expect_eq "  Verilator run" yes "$(called)"
expect_eq "  the ai category common include, then its own include; no private shared include (I12)" \
    "$(printf '%s\n' ../../../../src/hdl/ai/v_src/mem/common/include ../../../../src/hdl/ai/v_src/mem/t_gen/include)" \
    "$(summary_incdirs "$GEN/reports/lint/SUMMARY.md")"
rm_empty "$W/ai/v_src/mem/common/include"
rm -f "$TMP/vl_called"
expect_ok "I15 control: direct call, kind value private at a private place with a private file PASS (I15)" \
    lint_call LINT_ARG_FILES="$SRC/t_top.sv $CMN/c_sub.sv" LINT_ARG_INCDIRS="$PINC_ABS"
expect_eq "  Verilator run" yes "$(called)"

# CR-2105: src/hdl/private as a symbolic link to another directory of
# the same workspace: a file named through the link and a file named
# by its physical path are refused in an ai project. The fixture uses
# absolute paths below the temporary workspace only.
mv "$WS/src/hdl/private" "$WS/priv_real"
ln -s "$WS/priv_real" "$WS/src/hdl/private"
i15_refused "CR-2105 ordinary ai: src/hdl/private is a link; a file named through it refused (A7, I13, CR-2105)" \
    "$I13_PAT" "$GEN" mkg lint HDL_TOP=t_gen \
    'HDL_FILES=$(RTL_SRC_DIR)/hdl/ai/v_src/mem/t_gen/t_gen.sv $(RTL_SRC_DIR)/hdl/private/v_src/common/c_sub.sv'
i15_refused "CR-2105 ordinary ai: src/hdl/private is a link; the file named by its physical path refused (A7, I13, CR-2105)" \
    "$I13_PAT" "$GEN" mkg lint HDL_TOP=t_gen "HDL_FILES=$GEN_FILE $WS/priv_real/v_src/common/c_sub.sv"
i15_refused "CR-2105 direct call: src/hdl/private is a link; its include by the physical path refused (A7, I15, CR-2105)" \
    "$(i15_inc_pat ai)" "$GEN" lint_call LINT_ARG_PROJECT="$GEN" LINT_ARG_KIND=ai LINT_ARG_TOP=t_p15 \
    LINT_ARG_FILES="$W/ai/v_src/mem/t_gen/t_p15.sv" LINT_ARG_INCDIRS="$WS/priv_real/v_src/common/include"
rm -f "$WS/src/hdl/private"
mv "$WS/priv_real" "$WS/src/hdl/private"
expect_ok "fixture: src/hdl/private restored as a directory (CR-2105)" \
    test -d "$WS/src/hdl/private/v_src/common" -a ! -L "$WS/src/hdl/private"
rm -f "$CMN/include/p_only.svh" "$W/ai/v_src/mem/t_gen/t_p15.sv"

# CR-2102: the fail-closed checks of the kind and shared values that
# ip.mk passes; only a direct call reaches them. Verilator does not
# run, the reports stay.
for kv in '' AI 'ai ' Ai; do
    i15_refused "CR-2102 direct call: LINT_ARG_KIND '$kv' refused" "Invalid LINT_ARG_KIND: '$kv'" "$IP" \
        lint_call "LINT_ARG_KIND=$kv"
done
i15_refused "CR-2102 direct call: LINT_ARG_SHARED 2 refused" "Invalid LINT_ARG_SHARED: '2'" "$IP" \
    lint_call LINT_ARG_SHARED=2

if [[ "$HAVE_VL" != 1 ]]; then
    for c in "shared: m_one with the category header" "shared: m_two warnings" \
        "shared: m_one.md unchanged by m_two" "ordinary: header through the category common include" \
        "I12: ai (ordinary, shared) does not find a private shared header; private and import do"; do
        not_tested "$c"
    done
else
    write_env 1
    expect_ok "shared (Verilator): m_one with the header of the category common include PASS (C6)" \
        shlint HDL_TOP=m_one
    expect_grep "shared (Verilator): m_one.md Result PASS (C5)" '^- Result   : PASS$' "$SHW/reports/lint/m_one.md"
    M1="$(cksum < "$SHW/reports/lint/m_one.md" 2>/dev/null)"
    expect_ok "shared (Verilator): m_two with its submodule PASS (C5)" shlint HDL_TOP=m_two
    expect_eq "shared (Verilator): m_two.md lists the WIDTHTRUNC of its submodule m_sub (C5)" 1 \
        "$(grep -cE '^WIDTHTRUNC \| \.\./\.\./\.\./\.\./src/hdl/ai/v_src/peripheral/common/m_sub\.sv:' \
            "$SHW/reports/lint/m_two.md")"
    kept "shared (Verilator): m_one.md unchanged by the m_two run (I3)" "$SHW/reports/lint/m_one.md" "$M1"
    mv "$SHS/include" "$TMP/sh_inc.off"
    expect_fail "shared (Verilator): without the category common include the header is missing" "Lint FAIL" \
        shlint HDL_TOP=m_one
    mv "$TMP/sh_inc.off" "$SHS/include"
    # An ordinary IP includes a header of its category common include.
    printf '`define T_CAT_ONE 1'"'"'b1\n' > "$W/private/v_src/peripheral/common/include/t_cat_h.svh"
    cat > "$SRC/t_cat_top.sv" <<'EOF'
`include "t_cat_h.svh"
`default_nettype none
module t_cat_top (
    output logic one_o
);
    assign one_o = `T_CAT_ONE;
endmodule
`default_nettype wire
EOF
    expect_ok "ordinary (Verilator): header through the category common include PASS (C6)" \
        lint HDL_TOP=t_cat_top "HDL_FILES=$S/t_cat_top.sv"
    expect_grep "ordinary (Verilator): SUMMARY.md Result PASS (C5)" '^- Result   : PASS$' "$SUMMARY"
    write_mk ai peripheral
    # Part C (I13): the ai project lints a copy below src/hdl/ai/ (it
    # may not list a file below src/hdl/private/).
    cp "$SRC/t_cat_top.sv" "$W/ai/v_src/peripheral/t_lint_ai/t_cat_top.sv"
    expect_fail "ordinary (Verilator): the category common include of another kind is not used (C6)" "Lint FAIL" \
        lint HDL_TOP=t_cat_top "HDL_FILES=../../../../src/hdl/ai/v_src/peripheral/t_lint_ai/t_cat_top.sv"
    expect_grep "  the header t_cat_h.svh is listed as missing (C6)" "t_cat_h\\.svh" "$SUMMARY"
    write_mk private peripheral
    rm -f "$SRC/t_cat_top.sv" "$W/private/v_src/peripheral/common/include/t_cat_h.svh" \
        "$W/ai/v_src/peripheral/t_lint_ai/t_cat_top.sv"

    # I12: a header that exists only in the private shared include is
    # not found from the kind ai (ordinary and shared project), as in a
    # clone; the same module of the kind private or import finds it
    # (I4); the category common include of ai still works.
    printf '`define P_ONLY_W 4\n' > "$CMN/include/p_only.svh"
    p_mod() {
        printf '`include "p_only.svh"\n`default_nettype none\nmodule %s (\n' "$1"
        printf '    input  wire logic [`P_ONLY_W-1:0] d_i,\n    output logic      [`P_ONLY_W-1:0] q_o\n);\n'
        printf '    assign q_o = ~d_i;\nendmodule\n`default_nettype wire\n'
    }
    GEN_F="../../../../src/hdl/ai/v_src/mem/t_gen/t_pinc.sv"
    p_mod t_pinc > "$W/ai/v_src/mem/t_gen/t_pinc.sv"
    expect_fail "I12 ordinary ai (Verilator): a header only in the private shared include is not found (A7, I12)" \
        "Lint FAIL" make -C "$GEN" --no-print-directory lint HDL_TOP=t_pinc "HDL_FILES=$GEN_F"
    expect_grep "  the log names the missing p_only.svh (I12)" "Cannot find include file.*p_only\\.svh" \
        "$GEN/reports/lint/lint.log"
    mkdir -p "$W/ai/v_src/mem/common/include"
    printf '`define P_ONLY_W 4\n' > "$W/ai/v_src/mem/common/include/p_only.svh"
    expect_ok "I12 ordinary ai (Verilator): the header in the ai category common include is found (C6, I12)" \
        make -C "$GEN" --no-print-directory lint HDL_TOP=t_pinc "HDL_FILES=$GEN_F"
    expect_grep "  SUMMARY.md Result PASS (C6, I12)" '^- Result   : PASS$' "$GEN/reports/lint/SUMMARY.md"
    rm -f "$W/ai/v_src/mem/common/include/p_only.svh"
    rm_empty "$W/ai/v_src/mem/common/include"
    p_mod t_pinc > "$SRC/t_pinc.sv"
    expect_ok "I12 ordinary private (Verilator): the same module finds the private shared header (I4)" \
        lint HDL_TOP=t_pinc "HDL_FILES=$S/t_pinc.sv"
    expect_ok "fixture: make ip NAME=t_ilint CATEGORY=mem KIND=import" \
        make -C "$WS" --no-print-directory ip NAME=t_ilint CATEGORY=mem KIND=import
    p_mod t_pinc > "$W/import/v_src/mem/t_ilint/t_pinc.sv"
    expect_ok "I12 ordinary import (Verilator): the same module finds the private shared header (I4)" \
        make -C "$WS/ip_projects/import/mem/t_ilint" --no-print-directory lint HDL_TOP=t_pinc \
        "HDL_FILES=../../../../src/hdl/import/v_src/mem/t_ilint/t_pinc.sv"
    p_mod m_pinc > "$SHS/m_pinc.sv"
    sh_mk "HDL_FILES_m_pinc = $SHS_R/m_pinc.sv"
    expect_fail "I12 shared ai (Verilator): a header only in the private shared include is not found (A7, I12)" \
        "Lint FAIL" shlint HDL_TOP=m_pinc
    expect_grep "  the log names the missing p_only.svh (I12)" "Cannot find include file.*p_only\\.svh" \
        "$SHW/reports/lint/lint.log"
    sh_mk
    rm -f "$CMN/include/p_only.svh" "$SRC/t_pinc.sv" "$W/ai/v_src/mem/t_gen/t_pinc.sv" \
        "$W/import/v_src/mem/t_ilint/t_pinc.sv" "$SHS/m_pinc.sv"
fi
rm_empty "$W/private/v_src/peripheral/common/include" "$W/ai/v_src/bus/common/include" \
    "$W/import/v_src/peripheral/common/include" "$W/private/v_src/bus/common/include" \
    "$W/private/vhd_src/peripheral/common/include"
write_env "$HAVE_VL"

# ============================================================
# Private Root Itself and Resolve Failure (part L: J9, CR-2202)
# ============================================================
# The ai project t_gen of the temporary workspace (outside git): the
# private root itself as an include directory, with and without a
# trailing slash, is refused; when src/hdl/private/ cannot be
# entered, the ai check fails closed before Verilator runs.

write_env 1 "$TMP/bin/vl_mark"
i15_refused "CR-2202 ordinary ai: LINT_INCDIRS=<src/hdl/private itself> refused (A7, I15, J9)" \
    "$(i15_inc_pat ai)" "$GEN" mkg lint HDL_TOP=t_gen "HDL_FILES=$GEN_FILE" "LINT_INCDIRS=$WS/src/hdl/private"
i15_refused "CR-2202 ordinary ai: LINT_INCDIRS=<src/hdl/private/ with a trailing slash> refused (A7, I15, J9)" \
    "$(i15_inc_pat ai)" "$GEN" mkg lint HDL_TOP=t_gen "HDL_FILES=$GEN_FILE" "LINT_INCDIRS=$WS/src/hdl/private/"
i15_refused "CR-2202 ordinary ai: LINT_INCDIRS=<src/hdl/private as a relative path> refused (A7, I15, J9)" \
    "$(i15_inc_pat ai)" "$GEN" mkg lint HDL_TOP=t_gen "HDL_FILES=$GEN_FILE" "LINT_INCDIRS=../../../../src/hdl/private"
if [[ "$(id -u)" == 0 ]]; then
    not_tested "CR-2202 resolve failure: src/hdl/private/ that cannot be entered (running as root)"
else
    chmod 000 "$WS/src/hdl/private"
    i15_refused "CR-2202 ordinary ai: src/hdl/private/ cannot be entered: refused before Verilator runs (A7, I15, J9)" \
        '\[ERROR\] Cannot resolve src/hdl/private/ of the workspace' "$GEN" mkg lint HDL_TOP=t_gen "HDL_FILES=$GEN_FILE"
    chmod 755 "$WS/src/hdl/private"
fi
rm -f "$TMP/vl_called"
expect_ok "CR-2202 control: the ai project t_gen with its own file PASS" mkg lint HDL_TOP=t_gen "HDL_FILES=$GEN_FILE"
expect_eq "  Verilator run" yes "$(called)"
write_env "$HAVE_VL"

# ============================================================
# Linked Worktree: Private Code from the Main Checkout (part L: L1-L4, J4-J6, J8, J9)
# ============================================================
# A scratch main checkout GM (git init, one commit of a copy of the
# workspace Makefile and common/), a linked worktree GW of it (git
# worktree add), and a copy GC outside git, all below the temporary
# directory and with fake files only. The private tree exists in GM
# and GC; GW has none. The projects are the same in all three:
# t_wl (private), t_wi (import, uses the private shared header and
# module), t_wa (ai). In GW make lint reads every path below
# GW/src/hdl/private/ from GM/src/hdl/private/ in place, refuses to
# run when GW/src/hdl/private/ holds a file, keeps every other path
# inside GW, and writes the summary that the same run writes in GM.

# Refusal messages of the interface (common/scripts/private_paths.sh,
# common/make/ip.mk, common/scripts/private_root.sh).
WT_J5_PAT='src/hdl/private/ of this linked worktree holds a file or a symbolic link'
WT_MAIN_RES_PAT='Cannot resolve src/hdl/private/ of the main checkout'
# wt_root_pat <variable>: private_root.sh refused the variable, and
# make lint stopped on it.
wt_root_pat() { echo "\\[ERROR\\] $1 is set: git would be redirected"; }

unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_NAMESPACE GIT_CEILING_DIRECTORIES \
      GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
GM="$TMP/wt_main"
GW="$TMP/wt_work"
GC="$TMP/wt_copy"
GM_P="$TMP_P/wt_main"
GW_P="$TMP_P/wt_work"
WT_OK=1
if ! command -v git >/dev/null 2>&1; then
    WT_OK=0
    not_tested "linked worktree lint: git not found"
fi
wt_git() {
    git -c user.name="RTL Test" -c user.email=rtl-test@example.invalid -c init.defaultBranch=main \
        -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}
# wt_base <dir>: Makefile and common/ of the workspace under test.
wt_base() { mkdir -p "$1" && cp "$RTL_ROOT/Makefile" "$1/" && cp -R "$RTL_ROOT/common" "$1/"; }
# wt_private <workspace>: the fake private tree (copies of this test's
# fixtures).
wt_private() {
    local p="$1/src/hdl/private/v_src"
    mkdir -p "$p/common/include" "$p/peripheral/t_wl/include" &&
    cp "$CMN/include/t_defs.svh" "$CMN/include/t_cwarn.svh" "$p/common/include/" &&
    cp "$CMN/c_sub.sv" "$p/common/" &&
    cp "$SRC/t_top.sv" "$SRC/t_warn.sv" "$SRC/w_sub.sv" "$SRC/t_hdr.sv" "$p/peripheral/t_wl/" &&
    cp "$SRC/include/t_local.svh" "$SRC/include/t_lwarn.svh" "$p/peripheral/t_wl/include/"
}
# wt_mk <workspace> <kind> <name> <top> <files...>: a project Makefile.
wt_mk() {
    local ws="$1" k="$2" n="$3" t="$4" f
    shift 4
    mkdir -p "$ws/ip_projects/$k/peripheral/$n"
    {
        echo "PROJECT_NAME := $n"
        echo "HDL_KIND     := $k"
        echo "HDL_CATEGORY := peripheral"
        echo "HDL_TOP   := $t"
        printf 'HDL_FILES  ='
        for f in "$@"; do printf ' %s' "$f"; done
        echo
        echo 'include $(dir $(abspath $(lastword $(MAKEFILE_LIST))))../../../../common/make/ip.mk'
    } > "$ws/ip_projects/$k/peripheral/$n/Makefile"
}
# wt_projects <workspace>: the three projects and the import and ai HDL.
wt_projects() {
    local ws="$1" i="$1/src/hdl/import/v_src/peripheral/t_wi" a="$1/src/hdl/ai/v_src/peripheral/t_wa"
    mkdir -p "$i/include" "$a/include" || return 1
    cat > "$i/t_itop.sv" <<'EOF'
`include "t_defs.svh"
`default_nettype none
module t_itop (
    input  wire logic             clk,
    input  wire logic [`T_W-1:0]  d_i,
    output logic      [`T_W-1:0]  q_o
);
    c_sub u_c_sub (.clk(clk), .d_i(d_i), .q_o(q_o));
endmodule
`default_nettype wire
EOF
    cat > "$a/t_atop.sv" <<'EOF'
`default_nettype none
module t_atop (
    input  wire logic       clk,
    input  wire logic [3:0] d_i,
    output logic      [3:0] q_o
);
    always_ff @(posedge clk) q_o <= d_i;
endmodule
`default_nettype wire
EOF
    wt_mk "$ws" private t_wl t_top '$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_wl/t_top.sv' \
        '$(RTL_SRC_DIR)/hdl/private/v_src/common/c_sub.sv'
    wt_mk "$ws" import t_wi t_itop '$(RTL_SRC_DIR)/hdl/import/v_src/peripheral/t_wi/t_itop.sv' \
        '$(RTL_SRC_DIR)/hdl/private/v_src/common/c_sub.sv'
    wt_mk "$ws" ai t_wa t_atop '$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_wa/t_atop.sv'
}
# wt_env <enable> <bin>: local/env.sh of the three workspaces.
wt_env() {
    local d
    for d in "$GM" "$GW" "$GC"; do
        mkdir -p "$d/local"
        sed -e '/^export ENABLE_VERILATOR=/d' -e '/^export RTL_VERILATOR_BIN=/d' \
            -e 's/@ENABLE_[A-Z_]*@/0/' -e 's/@[A-Z_]*@//' \
            "$RTL_ROOT/common/templates/env.sh.example" > "$d/local/env.sh"
        printf 'export ENABLE_VERILATOR=%s\nexport RTL_VERILATOR_BIN=%q\n' "$1" "$2" >> "$d/local/env.sh"
    done
}
# Lint of project <kind>/<name> in GW, GM, GC.
# wt_pd <kind>/<name>: the project directory below the workspace.
wt_pd() { printf 'ip_projects/%s/peripheral/%s' "${1%%/*}" "${1#*/}"; }
wtl() { local p="$1"; shift; make -C "$GW/$(wt_pd "$p")" --no-print-directory lint "$@"; }
gml() { local p="$1"; shift; make -C "$GM/$(wt_pd "$p")" --no-print-directory lint "$@"; }
gcl() { local p="$1"; shift; make -C "$GC/$(wt_pd "$p")" --no-print-directory lint "$@"; }
# wt_summary <workspace> <kind>/<name>: its SUMMARY.md without the Date.
wt_summary() { grep -v '^- Date ' "$1/$(wt_pd "$2")/reports/lint/SUMMARY.md" 2>&1; }
wt_tree() {
    (cd "$1" && find . -path ./.git -prune -o -print | LC_ALL=C sort &&
        find . -path ./.git -prune -o -type f -exec cksum {} + | LC_ALL=C sort)
}
wt_no_private() { (cd "$GW" && find src/hdl/private -mindepth 1 2>/dev/null); }
wt_links() { (cd "$GW" && find . -path ./.git -prune -o -type l -print); }
wt_called() { [[ -s "$TMP/wt_called" ]] && echo yes || echo no; }
# wt_resolved: the include directories and design files of the last
# fake run, resolved physically from its working directory.
wt_resolved() {
    local cwd a
    cwd="$(cat "$TMP/wt_cwd" 2>/dev/null)"
    while IFS= read -r a; do
        case "$a" in
            +incdir+*)
                a="${a#+incdir+}"
                (cd "$cwd" && cd -P -- "$a" 2>/dev/null && pwd -P) || echo "unresolved: $a" ;;
            *.sv|*.v)
                (cd "$cwd" && cd -P -- "$(dirname -- "$a")" 2>/dev/null &&
                    printf '%s/%s\n' "$(pwd -P)" "$(basename -- "$a")") || echo "unresolved: $a" ;;
        esac
    done < "$TMP/wt_args"
}
# wt_refused <name> <pattern> <kind>/<name> <command...>: refused, no
# Verilator run, reports/lint of that project in GW unchanged, nothing
# changed in GM.
wt_refused() {
    local name="$1" pat="$2" p="$3" rb mb
    shift 3
    rm -f "$TMP/wt_called"
    rb="$(lint_reports "$GW/$(wt_pd "$p")")"
    mb="$(wt_tree "$GM")"
    expect_fail "$name" "$pat" "$@"
    expect_eq "  Verilator not run" no "$(wt_called)"
    expect_eq "  reports/lint unchanged" "$rb" "$(lint_reports "$GW/$(wt_pd "$p")")"
    expect_eq "  nothing changed in the main checkout" "$mb" "$(wt_tree "$GM")"
}

# Fake Verilator of this section: records its working directory and
# arguments; one warning per design file and per include directory
# (a header in it), named as given; an error for a missing one.
cat > "$TMP/bin/vl_wt" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then echo "Verilator 9.999 fake"; exit 0; fi
echo called >> "$TMP/wt_called"
pwd -P > "$TMP/wt_cwd"
: > "$TMP/wt_args"
for a in "\$@"; do printf '%s\n' "\$a" >> "$TMP/wt_args"; done
for a in "\$@"; do
    case "\$a" in
        +incdir+*) d="\${a#+incdir+}"
            if [ -d "\$d" ]; then echo "%Warning-WTINC: \$d/wt_hdr.svh:1:1: include directory seen"
            else echo "%Error: include directory not found"; fi ;;
        *.sv|*.v)
            if [ -f "\$a" ]; then echo "%Warning-WTFILE: \$a:1:1: design file seen"
            else echo "%Error: design file not found"; fi ;;
    esac
done
exit 0
EOF
chmod +x "$TMP/bin/vl_wt"

if [[ $WT_OK -eq 1 ]]; then
    expect_ok "fixture: scratch main checkout with one commit (J4)" \
        eval 'wt_base "$GM" && wt_git init -q "$GM" && wt_git -C "$GM" add -A &&
            wt_git -C "$GM" commit -q -m "test: scratch workspace"'
    expect_ok "fixture: linked worktree of the scratch main checkout (J4)" \
        wt_git -C "$GM" worktree add -q -b t_wt "$GW"
    expect_ok "fixture: copy outside git (J2)" wt_base "$GC"
    expect_ok "fixture: fake private trees in the main checkout and in the copy (J4)" \
        eval 'wt_private "$GM" && wt_private "$GC"'
    expect_ok "fixture: projects in the three workspaces (J4)" \
        eval 'wt_projects "$GM" && wt_projects "$GW" && wt_projects "$GC"'
    expect_eq "fixture: the worktree's common git directory is the main checkout's" "$GM_P/.git" \
        "$(cd "$GW" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
    # Guard: every run below must resolve to the scratch main checkout
    # inside this test's temporary directory; stop before any make run
    # otherwise.
    case "$GM_P|$GW_P" in
        "$TMP_P"/*"|$TMP_P"/*) ;;
        *) echo "[FAIL] fixture guard: the scratch checkouts are not below the temporary directory; stopped"; exit 1 ;;
    esac
    if [[ "$(cd "$GW" && cd "$(git rev-parse --git-common-dir)" && pwd -P)" != "$GM_P/.git" ||
        "$(cd "$GM" && cd "$(git rev-parse --show-toplevel)" && pwd -P)" != "$GM_P" ]]; then
        echo "[FAIL] fixture guard: the worktree does not belong to the scratch main checkout; stopped"
        exit 1
    fi
    expect_eq "fixture: the worktree has no src/hdl/private/" "" "$(ls -d "$GW/src/hdl/private" 2>/dev/null)"
    GC_IN_GIT=0
    if git -C "$GC" rev-parse --git-dir >/dev/null 2>&1; then GC_IN_GIT=1; fi
    ln -s "$GW" "$TMP/wt_link"
    wt_env 1 "$TMP/bin/vl_wt"
    PRIV_M="$GM_P/src/hdl/private/v_src"

    # L1, J4: private project t_wl.
    MB="$(wt_tree "$GM")"
    rm -f "$TMP/wt_called"
    expect_ok "worktree lint (fake): private project t_wl PASS (L1, J4)" wtl private/t_wl
    expect_eq "  its include directories and files are read in place below the main checkout's private tree (L1, J4)" \
        "$(printf '%s\n' "$PRIV_M/common/include" "$PRIV_M/peripheral/t_wl/include" \
            "$PRIV_M/peripheral/t_wl/t_top.sv" "$PRIV_M/common/c_sub.sv")" "$(wt_resolved)"
    expect_eq "  no error from the tool: every file and include directory found (L1, J4)" "0" \
        "$(grep -c '^%Error' "$GW/ip_projects/private/peripheral/t_wl/reports/lint/lint.log")"
    expect_eq "  nothing below the worktree's own src/hdl/private/, no src/hdl/private/ created (L1, J4)" "" \
        "$(wt_no_private)$(ls -d "$GW/src/hdl/private" 2>/dev/null)"
    expect_eq "  no symbolic link in the worktree (L1, J4)" "" "$(wt_links)"
    expect_eq "  nothing changed in the main checkout (L1, J4)" "$MB" "$(wt_tree "$GM")"
    expect_ok "main checkout lint (fake): private project t_wl PASS (J2)" gml private/t_wl
    expect_eq "  the summary in the worktree equals the summary in the main checkout (L4, J6)" \
        "$(wt_summary "$GM" private/t_wl)" "$(wt_summary "$GW" private/t_wl)"
    expect_eq "  the worktree summary names no path of the main checkout or the temporary directory (L4, J6)" "" \
        "$(grep -F -e "$GM_P" -e "$GM" -e "$TMP_P" -e "$TMP" "$GW/ip_projects/private/peripheral/t_wl/reports/lint/SUMMARY.md")"
    expect_grep "  the summary names the files as src/hdl/private/ of the workspace (J6)" \
        '^- \.\./\.\./\.\./\.\./src/hdl/private/v_src/peripheral/t_wl/t_top\.sv$' \
        "$GW/ip_projects/private/peripheral/t_wl/reports/lint/SUMMARY.md"
    if [[ $GC_IN_GIT -eq 0 ]]; then
        expect_ok "copy outside git lint (fake): private project t_wl PASS (J2)" gcl private/t_wl
        expect_eq "  the summary in the main checkout equals the summary outside git (J2)" \
            "$(wt_summary "$GC" private/t_wl)" "$(wt_summary "$GM" private/t_wl)"
    else
        not_tested "copy outside git lint: the temporary directory is inside a git work tree"
    fi

    # L1, J4: other forms of a path below the worktree's src/hdl/private/.
    for form in "../../../../src/hdl/private/v_src/peripheral/t_wl" "$GW/src/hdl/private/v_src/peripheral/t_wl" \
        "$GW/src/hdl/ai/../private/v_src/peripheral/t_wl"; do
        rm -f "$TMP/wt_called"
        expect_ok "worktree lint (fake): HDL_FILES as ${form#"$TMP"/} read from the main checkout (L1, J4)" \
            wtl private/t_wl "HDL_FILES=$form/t_top.sv"
        expect_eq "  the file is the main checkout's (L1, J4)" \
            "$(printf '%s\n' "$PRIV_M/common/include" "$PRIV_M/peripheral/t_wl/include" "$PRIV_M/peripheral/t_wl/t_top.sv")" \
            "$(wt_resolved)"
    done
    rm -f "$TMP/wt_called"
    expect_ok "worktree lint (fake): LINT_INCDIRS=<the worktree's private include, absolute> read from the main checkout (L1, J4)" \
        wtl private/t_wl "LINT_INCDIRS=$GW/src/hdl/private/v_src/peripheral/t_wl/include"
    expect_eq "  the include directory is the main checkout's (L1, J4)" "$PRIV_M/peripheral/t_wl/include" \
        "$(wt_resolved | sed -n 1p)"
    rm -f "$TMP/wt_called"
    expect_ok "worktree reached through a symbolic link, lint (fake): t_wl PASS, files from the main checkout (L1, J4)" \
        make -C "$TMP/wt_link/ip_projects/private/peripheral/t_wl" --no-print-directory lint
    expect_eq "  the files are the main checkout's (L1, J4)" \
        "$(printf '%s\n' "$PRIV_M/common/include" "$PRIV_M/peripheral/t_wl/include" \
            "$PRIV_M/peripheral/t_wl/t_top.sv" "$PRIV_M/common/c_sub.sv")" "$(wt_resolved)"

    # L1, L2, J4: import project t_wi with the private shared header
    # and module; its own files stay those of the worktree.
    MB="$(wt_tree "$GM")"
    rm -f "$TMP/wt_called"
    expect_ok "worktree lint (fake): import project t_wi PASS (L1, L2, J4)" wtl import/t_wi
    expect_eq "  private shared include and module from the main checkout, its own include and file from the worktree (L1, L2, J4)" \
        "$(printf '%s\n' "$PRIV_M/common/include" "$GW_P/src/hdl/import/v_src/peripheral/t_wi/include" \
            "$GW_P/src/hdl/import/v_src/peripheral/t_wi/t_itop.sv" "$PRIV_M/common/c_sub.sv")" "$(wt_resolved)"
    expect_eq "  nothing below the worktree's own src/hdl/private/ (L1, J4)" "" "$(wt_no_private)"
    expect_eq "  nothing changed in the main checkout (L1, J4)" "$MB" "$(wt_tree "$GM")"
    expect_ok "main checkout lint (fake): import project t_wi PASS (J2)" gml import/t_wi
    expect_eq "  the summary in the worktree equals the summary in the main checkout (L4, J6)" \
        "$(wt_summary "$GM" import/t_wi)" "$(wt_summary "$GW" import/t_wi)"

    # J8 control, I12: the ai project t_wa gets no private include,
    # also where the main checkout has one.
    rm -f "$TMP/wt_called"
    expect_ok "worktree lint (fake): ai project t_wa with ai files only PASS (I12, J8)" wtl ai/t_wa
    expect_eq "  only its own include and file, from the worktree (I12, J8)" \
        "$(printf '%s\n' "$GW_P/src/hdl/ai/v_src/peripheral/t_wa/include" "$GW_P/src/hdl/ai/v_src/peripheral/t_wa/t_atop.sv")" \
        "$(wt_resolved)"

    # J5: directories alone below the worktree's own src/hdl/private/
    # do not count.
    mkdir -p "$GW/src/hdl/private/v_src/peripheral/t_wl/include" "$GW/src/hdl/private/v_src/common/include"
    rm -f "$TMP/wt_called"
    expect_ok "worktree lint (fake): empty directories below the worktree's src/hdl/private/ do not stop it (J5)" \
        wtl private/t_wl
    expect_eq "  the files are still the main checkout's (L1, J4)" \
        "$(printf '%s\n' "$PRIV_M/common/include" "$PRIV_M/peripheral/t_wl/include" \
            "$PRIV_M/peripheral/t_wl/t_top.sv" "$PRIV_M/common/c_sub.sv")" "$(wt_resolved)"
    expect_eq "  the directories stay empty (L1)" "" "$(cd "$GW/src/hdl/private" && find . -type f)"

    # L3, J5: any file below the worktree's own src/hdl/private/ stops
    # lint before Verilator runs, for every kind; the file stays.
    printf 'fake fixture text\n' > "$TMP/wt_fake_file"
    for fc in "v_src/peripheral/t_wl/t_top.sv:a file at the path of a redirected file" \
        ".gitkeep:an empty .gitkeep" "v_src/common/include/t_defs.svh:a header in an include directory" \
        "notes:a file without an extension directly below it"; do
        f="${fc%%:*}"; why="${fc#*:}"
        mkdir -p "$(dirname "$GW/src/hdl/private/$f")"
        if [[ "$f" == .gitkeep ]]; then : > "$GW/src/hdl/private/$f"; else cp "$TMP/wt_fake_file" "$GW/src/hdl/private/$f"; fi
        FB="$(cksum < "$GW/src/hdl/private/$f")"
        wt_refused "worktree lint: $why below the worktree's src/hdl/private/ refused (L3, J5)" "$WT_J5_PAT" \
            private/t_wl wtl private/t_wl
        expect_eq "  the file is kept unchanged (L3)" "$FB" "$(cksum < "$GW/src/hdl/private/$f" 2>&1)"
        rm -f "$GW/src/hdl/private/$f"
    done
    cp "$TMP/wt_fake_file" "$GW/src/hdl/private/v_src/common/c_sub.sv"
    for p in import/t_wi ai/t_wa; do
        wt_refused "worktree lint: a file below the worktree's src/hdl/private/ refused for $p (L3, J5)" "$WT_J5_PAT" \
            "$p" wtl "$p"
    done
    ln -s "$TMP/outside/o_top.sv" "$GW/src/hdl/private/v_src/l_link.sv"
    rm -f "$GW/src/hdl/private/v_src/common/c_sub.sv"
    wt_refused "worktree lint: a symbolic link to a file below the worktree's src/hdl/private/ refused (L3, J5)" \
        "$WT_J5_PAT" private/t_wl wtl private/t_wl
    rm -f "$GW/src/hdl/private/v_src/l_link.sv"
    rm -rf "$GW/src/hdl/private"

    # L2, J4: every other path must lie inside the worktree: the main
    # checkout named directly outside its private tree, and any other
    # path outside the worktree, stay "outside the workspace".
    wt_refused "worktree lint: a design file of the main checkout's src/hdl/ai/ refused as outside the workspace (L2, J4)" \
        'HDL file outside the workspace' private/t_wl wtl private/t_wl \
        "HDL_FILES=../../../../src/hdl/private/v_src/peripheral/t_wl/t_top.sv $GM/src/hdl/ai/v_src/peripheral/t_wa/t_atop.sv"
    wt_refused "worktree lint: a design file of the main checkout's src/hdl/import/ refused as outside the workspace (L2, J4)" \
        'HDL file outside the workspace' import/t_wi wtl import/t_wi \
        "HDL_FILES=$GM/src/hdl/import/v_src/peripheral/t_wi/t_itop.sv"
    wt_refused "worktree lint: an include directory of the main checkout's src/hdl/import/ refused as outside the workspace (L2, J4)" \
        'Include directory outside the workspace' private/t_wl wtl private/t_wl \
        "LINT_INCDIRS=$GM/src/hdl/import/v_src/peripheral/t_wi/include"
    wt_refused "worktree lint: the main checkout root as an include directory refused as outside the workspace (L2, J4)" \
        'Include directory outside the workspace' private/t_wl wtl private/t_wl "LINT_INCDIRS=$GM"
    wt_refused "worktree lint: a file outside both checkouts refused as outside the workspace (L2, J4)" \
        'HDL file outside the workspace' private/t_wl wtl private/t_wl "HDL_FILES=$TMP/outside/o_top.sv"
    # Q1 of the interface: the main checkout's private tree named
    # directly (not through the worktree's src/hdl/private/ prefix).
    wt_refused "worktree lint: a file of the main checkout's private tree named by its absolute path refused as outside the workspace (L2, J4)" \
        'HDL file outside the workspace' private/t_wl wtl private/t_wl \
        "HDL_FILES=$GM/src/hdl/private/v_src/peripheral/t_wl/t_top.sv"
    wt_refused "worktree lint: a file of the main checkout's private tree named by a relative path out of the worktree refused (L2, J4)" \
        'HDL file outside the workspace' private/t_wl wtl private/t_wl \
        "HDL_FILES=../../../../../wt_main/src/hdl/private/v_src/peripheral/t_wl/t_top.sv"
    wt_refused "worktree lint: the main checkout's private include named by its absolute path refused as outside the workspace (L2, J4)" \
        'Include directory outside the workspace' private/t_wl wtl private/t_wl \
        "LINT_INCDIRS=$GM/src/hdl/private/v_src/common/include"
    ln -s "$GM/src/hdl/private/v_src/common/include" "$GW/src/hdl/import/v_src/peripheral/t_wi/p_link"
    wt_refused "worktree lint: a link in the worktree to the main checkout's private include refused as outside the workspace (L2, J4)" \
        'Include directory outside the workspace' import/t_wi wtl import/t_wi \
        "LINT_INCDIRS=$GW/src/hdl/import/v_src/peripheral/t_wi/p_link"
    rm -f "$GW/src/hdl/import/v_src/peripheral/t_wi/p_link"

    # L1, J4: the redirected path obeys today's file rules in the main
    # checkout: it must exist there, a design file must not be a
    # symbolic link, and its physical path must stay in the main
    # checkout's private tree.
    ln -s t_top.sv "$GM/src/hdl/private/v_src/peripheral/t_wl/t_lnk.sv"
    ln -s "$TMP/outside" "$GM/src/hdl/private/v_src/peripheral/t_wl/o_dir"
    wt_refused "worktree lint: a redirected file missing in the main checkout refused (L1, J4)" \
        'HDL file not found in the main checkout' private/t_wl wtl private/t_wl \
        "HDL_FILES=../../../../src/hdl/private/v_src/peripheral/t_wl/t_none.sv"
    wt_refused "worktree lint: a redirected include directory missing in the main checkout refused (L1, J4)" \
        'Include directory not found in the main checkout' private/t_wl wtl private/t_wl \
        "LINT_INCDIRS=$GW/src/hdl/private/v_src/peripheral/t_wl/include.none"
    wt_refused "worktree lint: a redirected design file that is a symbolic link in the main checkout refused (L1, J4)" \
        'HDL file must not be a symbolic link' private/t_wl wtl private/t_wl \
        "HDL_FILES=../../../../src/hdl/private/v_src/peripheral/t_wl/t_lnk.sv"
    wt_refused "worktree lint: a redirected file whose physical path leaves the main checkout's private tree refused (L1, L2, J4)" \
        'outside the private tree of the main checkout|outside the workspace' private/t_wl wtl private/t_wl \
        "HDL_FILES=../../../../src/hdl/private/v_src/peripheral/t_wl/o_dir/o_top.sv"
    wt_refused "worktree lint: a redirected include directory whose physical path leaves the main checkout's private tree refused (L1, L2, J4)" \
        'outside the private tree of the main checkout|outside the workspace' private/t_wl wtl private/t_wl \
        "LINT_INCDIRS=$GW/src/hdl/private/v_src/peripheral/t_wl/o_dir"
    rm -f "$GM/src/hdl/private/v_src/peripheral/t_wl/t_lnk.sv" "$GM/src/hdl/private/v_src/peripheral/t_wl/o_dir"

    # CR-3004: a lexical .. that climbs out of the redirected prefix is
    # refused (its target, which exists, lies outside the main
    # checkout's private tree); a .. that stays inside is redirected.
    wt_refused "worktree lint: a design file whose .. climbs out of the redirected prefix refused (L2, J4, CR-3004)" \
        'HDL file outside the private tree of the main checkout' private/t_wl wtl private/t_wl \
        "HDL_FILES=../../../../src/hdl/private/v_src/../../ai/v_src/peripheral/t_wa/t_atop.sv"
    wt_refused "worktree lint: an include directory whose .. climbs out of the redirected prefix refused (L2, J4, CR-3004)" \
        'Include directory outside the private tree of the main checkout' private/t_wl wtl private/t_wl \
        "LINT_INCDIRS=$GW/src/hdl/private/.."
    rm -f "$TMP/wt_called"
    expect_ok "worktree lint (fake): a .. that stays inside the redirected prefix is read from the main checkout (L1, J4, CR-3004)" \
        wtl private/t_wl "HDL_FILES=../../../../src/hdl/private/v_src/common/../peripheral/t_wl/t_top.sv"
    expect_eq "  the file is the main checkout's (L1, J4, CR-3004)" \
        "$(printf '%s\n' "$PRIV_M/common/include" "$PRIV_M/peripheral/t_wl/include" "$PRIV_M/peripheral/t_wl/t_top.sv")" \
        "$(wt_resolved)"

    # J8: the ai project t_wa in the worktree names no file and no
    # include directory of either private tree.
    AF='$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_wa/t_atop.sv'
    WT_AI_ANY="($(i15_file_pat ai)|$(i15_inc_pat ai)|outside the workspace)"
    wt_refused "worktree lint ai: a file named by the worktree's private path (make variable form) refused (J8, I13)" \
        "$(i15_file_pat ai)" ai/t_wa wtl ai/t_wa "HDL_FILES=$AF \$(RTL_SRC_DIR)/hdl/private/v_src/common/c_sub.sv"
    wt_refused "worktree lint ai: a file named by the worktree's private path (relative) refused (J8, I13)" \
        "$(i15_file_pat ai)" ai/t_wa wtl ai/t_wa "HDL_FILES=$AF ../../../../src/hdl/private/v_src/common/c_sub.sv"
    wt_refused "worktree lint ai: a file named by the worktree's private path (absolute) refused (J8, I13)" \
        "$(i15_file_pat ai)" ai/t_wa wtl ai/t_wa "HDL_FILES=$AF $GW/src/hdl/private/v_src/common/c_sub.sv"
    wt_refused "worktree lint ai: a file named by the main checkout's private path refused (J8, I13)" \
        "$WT_AI_ANY" ai/t_wa wtl ai/t_wa "HDL_FILES=$AF $GM/src/hdl/private/v_src/common/c_sub.sv"
    wt_refused "worktree lint ai: an include directory named by the worktree's private path refused (J8, I15)" \
        "$(i15_inc_pat ai)" ai/t_wa wtl ai/t_wa "LINT_INCDIRS=$GW/src/hdl/private/v_src/common/include"
    wt_refused "worktree lint ai: an include directory named by the main checkout's private path refused (J8, I15)" \
        "$WT_AI_ANY" ai/t_wa wtl ai/t_wa "LINT_INCDIRS=$GM/src/hdl/private/v_src/common/include"
    wt_refused "worktree lint ai: the worktree's private root itself as an include directory refused (J8, J9, CR-2202)" \
        "$(i15_inc_pat ai)" ai/t_wa wtl ai/t_wa "LINT_INCDIRS=$GW/src/hdl/private"
    wt_refused "worktree lint ai: the worktree's private root with a trailing slash refused (J8, J9, CR-2202)" \
        "$(i15_inc_pat ai)" ai/t_wa wtl ai/t_wa "LINT_INCDIRS=$GW/src/hdl/private/"
    wt_refused "worktree lint ai: the main checkout's private root as an include directory refused (J8, J9, CR-2202)" \
        "$WT_AI_ANY" ai/t_wa wtl ai/t_wa "LINT_INCDIRS=$GM/src/hdl/private"
    wt_refused "worktree lint ai: HDL_KIND=private in the ai place brings no private include (J8, I15)" \
        "$(i15_inc_pat private)" ai/t_wa wtl ai/t_wa HDL_KIND=private
    if [[ "$(id -u)" == 0 ]]; then
        not_tested "worktree lint ai: the main checkout's src/hdl/private/ cannot be entered (running as root)"
    else
        chmod 000 "$GM/src/hdl/private"
        wt_refused "worktree lint ai: the main checkout's src/hdl/private/ cannot be entered: refused before Verilator runs (J8, J9)" \
            "$WT_MAIN_RES_PAT" ai/t_wa wtl ai/t_wa
        chmod 755 "$GM/src/hdl/private"
    fi

    # P1, J1: when private_root.sh cannot tell the main checkout, lint
    # stops before Verilator runs (git redirected through the
    # environment), for every kind; GIT_CEILING_DIRECTORIES at the
    # worktree root would otherwise hide its repository.
    for kv in "GIT_CEILING_DIRECTORIES=$GW_P" "GIT_DIR=$GM_P/.git" "GIT_WORK_TREE=$GW_P"; do
        for p in private/t_wl import/t_wi ai/t_wa; do
            wt_refused "worktree lint: ${kv%%=*} set stops lint of $p (P1, J1)" "$(wt_root_pat "${kv%%=*}")" "$p" \
                env "$kv" make -C "$GW/$(wt_pd "$p")" --no-print-directory lint
        done
    done
    expect_eq "  nothing below the worktree's own src/hdl/private/ (P1, J1)" "" "$(wt_no_private)"

    # L4, J6: the fail-closed checks of the summary hold in the worktree
    # and cover the main checkout's path.
    fake_vl vl_wtm1 0 "%Warning-ABSM: $GM_P/common/x.sv:4:1: file of the main checkout"
    fake_vl vl_wtm2 0 "%Warning-ABSM: src/hdl/t_top.sv:1:1: main checkout root $GM_P"
    fake_vl vl_wtm3 0 "%Warning-ABSM: src/hdl/t_top.sv:1:1: main checkout ai $GM_P/src/hdl/ai/v_src/x.sv"
    fake_vl vl_wtm4 0 "%Warning-ABSM: src/hdl/t_top.sv:1:1: main checkout parent $GM_P/../wt_main/common/x.sv"
    fake_vl vl_wtu 0 "%Warning-USR: src/hdl/t_top.sv:1:1: owner $(id -un)"
    fake_vl vl_wtp 0 "%Warning-ABSP: $GM_P/src/hdl/private/v_src/peripheral/t_wl/w.sv:5:1: private file of the main checkout"
    WS_SUM="$GW/ip_projects/private/peripheral/t_wl/reports/lint/SUMMARY.md"
    for vc in "vl_wtm1:a file of the main checkout" "vl_wtm2:the main checkout root in a message" \
        "vl_wtm3:a path of the main checkout's src/hdl/ai/ in a message" \
        "vl_wtm4:a climbing path of the main checkout in a message" "vl_wtu:the user name"; do
        v="${vc%%:*}"; why="${vc#*:}"
        wt_env 1 "$TMP/bin/$v"
        SB="$(cksum < "$WS_SUM")"
        expect_fail "worktree lint: $why: SUMMARY.md not written (L4, J6)" \
            'SUMMARY\.md not written: it would contain' wtl private/t_wl
        expect_eq "  SUMMARY.md unchanged (L4, J6)" "$SB" "$(cksum < "$WS_SUM")"
    done
    wt_env 1 "$TMP/bin/vl_wtp"
    SB="$(cksum < "$WS_SUM")"
    expect_ok "worktree lint: a warning naming a private file of the main checkout by its absolute path PASS (L4, J6)" \
        wtl private/t_wl
    expect_grep "  SUMMARY.md rewritten with the PASS (L4, J6)" '^- Result   : PASS$' "$WS_SUM"
    expect_eq "  SUMMARY.md is a new one (L4, J6)" "changed" "$([[ "$(cksum < "$WS_SUM")" != "$SB" ]] && echo changed || echo same)"
    expect_grep "  the summary names the file as the main checkout run does (L4, J6)" \
        '\.\./\.\./\.\./\.\./src/hdl/private/v_src/peripheral/t_wl/w\.sv' "$WS_SUM"
    expect_eq "  the summary holds no path of the main checkout or the temporary directory (L4, J6)" "" \
        "$(grep -F -e "$GM_P" -e "$TMP_P" "$WS_SUM")"
    wt_env 1 "$TMP/bin/vl_wt"

    # Real Verilator: the same results in the worktree as in the main
    # checkout, with warnings inside private files and headers.
    if [[ "$HAVE_VL" == 1 ]]; then
        wt_env 1 "$VL_BIN"
        S_W="../../../../src/hdl/private/v_src/peripheral/t_wl"
        for c in "t_top:$S_W/t_top.sv ../../../../src/hdl/private/v_src/common/c_sub.sv" "t_warn:$S_W/t_warn.sv $S_W/w_sub.sv" \
            "t_hdr:$S_W/t_hdr.sv"; do
            t="${c%%:*}"; f="${c#*:}"
            wtl private/t_wl HDL_TOP="$t" "HDL_FILES=$f" >"$TMP/wt_vl_out.txt" 2>&1
            gml private/t_wl HDL_TOP="$t" "HDL_FILES=$f" >"$OUT" 2>&1
            expect_eq "worktree lint (Verilator): $t gives the summary of the main checkout (L1, L4, J4, J6)" \
                "$(wt_summary "$GM" private/t_wl)" "$(wt_summary "$GW" private/t_wl)"
            expect_eq "  no main checkout or temporary path in it (L4, J6)" "" \
                "$(grep -F -e "$GM_P" -e "$TMP_P" "$WS_SUM")"
        done
        expect_grep "  the t_hdr warnings name the private headers as in the main checkout (J6)" \
            '\.\./\.\./\.\./\.\./src/hdl/private/v_src/common/include/t_cwarn\.svh' "$WS_SUM"
        expect_ok "worktree lint (Verilator): t_top PASS (L1, J4)" wtl private/t_wl
        expect_ok "worktree lint (Verilator): import t_wi finds the private shared header and module PASS (L1, J4)" \
            wtl import/t_wi
        gml import/t_wi >"$OUT" 2>&1
        expect_eq "  the summary equals the main checkout's (J6)" \
            "$(wt_summary "$GM" import/t_wi)" "$(wt_summary "$GW" import/t_wi)"
        expect_ok "worktree lint (Verilator): ai t_wa PASS (I12, J8)" wtl ai/t_wa
        expect_eq "  nothing below the worktree's own src/hdl/private/ (L1, J4)" "" "$(wt_no_private)"
    else
        not_tested "worktree lint with Verilator: t_top, t_warn, t_hdr, t_wi, t_wa"
    fi
    expect_eq "worktree lint: no symbolic link left in the worktree (L1)" "" "$(wt_links)"
fi
write_env "$HAVE_VL"

# ============================================================
# Summary
# ============================================================

echo
echo "Lint Test: $PASS passed, $FAIL failed, $SKIP not tested"
if (( FAIL > 0 )); then
    exit 1
fi
