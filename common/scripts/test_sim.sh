#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Workspace IP Simulation Regression Test
# ============================================================
# Usage: make test-sim
#
# Runs make sim (common/make/ip.mk, common/scripts/run_sim.sh) in
# a temporary copy of the workspace (Makefile, common/) with its
# own local/env.sh and tiny fixtures generated at runtime. The
# real workspace, src/, ip_projects/, and local/env.sh are never
# read for sources or modified.
# Stand-ins for Verilator and the Vivado simulator (shell scripts
# that record their arguments and print a prepared output) cover
# the decisions of run_sim.sh. The cases that need a tool run with
# the Verilator and the Vivado of the real local/env.sh; without
# one of them those cases are NOT TESTED. The encrypted fixtures of
# the way xsim-enc are made with make encryption (Vivado) in the
# temporary workspaces.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tool in make grep sed awk; do
    command -v "$tool" >/dev/null 2>&1 ||
        { echo "[ERROR] $tool not found."; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_sim_test.XXXXXX")" ||
    { echo "[ERROR] Cannot create a temporary directory."; exit 1; }
cleanup() {
    if [[ -n "$TMP" && -d "$TMP" ]]; then
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT
# make sim refuses a workspace inside another git working tree or
# below a .git entry that git cannot use (private_root.sh): stop
# before any row.
"$SCRIPT_DIR/test_preflight.sh" "$TMP" || exit 1

unset HDL_TOP HDL_FILES MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
unset HDL_KIND HDL_CATEGORY CATEGORY KIND NAME PART LOCAL ENC STEP
unset SIM_TOP SIM_FILES SIM_CPP_FILES SIM_DEFINES SIMULATOR TB SIM_BUILD_JOBS
unset SIM_ARG_PROJECT SIM_ARG_TOP SIM_ARG_FILES SIM_ARG_TB_TOP SIM_ARG_TB_FILES
unset SIM_ARG_CPP_FILES SIM_ARG_DEFINES SIM_ARG_INCDIRS SIM_ARG_SIMULATOR SIM_ARG_TB
unset SRC ENC_IPS SIM_ARG_SRC SIM_ARG_ENC_IPS FILE TOP DEPS ENC_ARG_FILE ENC_ARG_NAME ENC_ARG_TOP ENC_ARG_DEPS
unset RTL_VIVADO_LOG_DIR

TMP_P="$(cd "$TMP" && pwd -P)"
WS="$TMP_P/ws"
IP="$WS/ip_projects/ai/peripheral/t_sim"
SRC="$WS/src/hdl/ai/v_src/peripheral/t_sim"
FAKE="$TMP_P/fake"
OUT="$TMP/out.txt"
SUM="$IP/reports/sim/SUMMARY.md"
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
    echo "[NOT TESTED] $1 ($2 not available)"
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
    elif ! grep -qE -- "$pattern" "$OUT"; then
        report fail "$name (message '$pattern' not found)"
    else
        report ok "$name"
    fi
}

# The helpers below write $OUT: read a command output from a copy.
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

sim() { make -C "$IP" --no-print-directory sim "$@"; }

# Result and note of a way in the summary: "<result>|<note>".
row() {
    awk -F' *[|] *' -v w="$1" '$2 == w { print $4 "|" $5 }' "$SUM" 2>/dev/null
}
# Names in the project directory that make ip did not create.
stray() {
    (cd "$IP" && ls | grep -v -e '^Makefile$' -e '^README.md$' -e '^TREE.md$' -e '^docs$' -e '^obj_dir$' \
        -e '^package$' -e '^reports$' -e '^src$' -e '^vivado$' | tr '\n' ' ')
}
results() { printf '%s %s %s' "$(row verilator-sv)" "$(row verilator-cpp)" "$(row xsim-sv)"; }

# Machine configuration of the temporary workspace:
# write_env <enable_verilator> <verilator_bin> <enable_vivado> <vivado_root> [<jobs>]
write_env() {
    sed -e '/^export ENABLE_VIVADO=/d' -e '/^export VIVADO_ROOT=/d' \
        -e '/^export ENABLE_VERILATOR=/d' -e '/^export RTL_VERILATOR_BIN=/d' \
        -e '/^export SIM_BUILD_JOBS=/d' \
        -e 's/@ENABLE_[A-Z_]*@/0/' -e 's/@[A-Z_]*@//' \
        "$WS/common/templates/env.sh.example" > "$WS/local/env.sh"
    {
        printf 'export ENABLE_VERILATOR=%s\n' "$1"
        printf 'export RTL_VERILATOR_BIN=%q\n' "$2"
        printf 'export ENABLE_VIVADO=%s\n' "$3"
        printf 'export VIVADO_ROOT=%q\n' "$4"
        printf 'export SIM_BUILD_JOBS=%s\n' "${5-3}"
    } >> "$WS/local/env.sh"
}
fake_env() { write_env 1 "$FAKE/verilator" 1 "$FAKE/vivado"; }

# Project Makefile lines of the simulation (before the include
# line): set_sim [<line>...]; without lines the full set.
set_sim() {
    local mk="$IP/Makefile"
    grep -v -e '^HDL_TOP ' -e '^HDL_FILES ' -e '^SIM_' -e '^TB ' -e '^SIMULATOR ' "$mk" > "$TMP/mk.new"
    {
        grep -v '^include ' "$TMP/mk.new"
        echo 'HDL_TOP   := t_sim'
        echo 'HDL_FILES  = $(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_sim/t_sim.sv'
        if [[ $# -eq 0 ]]; then
            echo 'SIM_TOP   := tb_t_sim'
            echo 'SIM_FILES  = src/tb/tb_t_sim.sv'
            echo 'SIM_CPP_FILES = src/tb/tb_t_sim.cpp'
        else
            printf '%s\n' "$@"
        fi
        grep '^include ' "$TMP/mk.new"
    } > "$mk"
}

# Prepared output and exit code of the stand-in runs:
# run_output <text> [<way>]; run_rc <code>.
run_output() { printf '%s\n' "$1" > "$FAKE/run_output${2:+_$2}"; }
run_rc() { echo "$1" > "$FAKE/run_rc"; }
fake_reset() {
    rm -f "$FAKE"/run_output* "$FAKE/build_fail" "$FAKE/xvhdl_fail" "$FAKE/verilator_calls" "$FAKE/xsim_calls"
    rm -f "$FAKE/run_cwd" "$FAKE/version_text" "$FAKE/version_fail"
    run_output "SIM_RESULT: PASS"
    run_rc 0
}

# ============================================================
# Setup
# ============================================================

echo "[INFO] Temporary workspace: $TMP"

mkdir -p "$WS/local" "$FAKE/vivado/bin" "$TMP/outside"
cp "$RTL_ROOT/Makefile" "$WS/"
cp -R "$RTL_ROOT/common" "$WS/"
: > "$WS/common/scripts/upload_imports.conf"
: > "$WS/common/scripts/upload_releases.conf"
: > "$WS/common/scripts/local_projects.conf"

# Tools of the real machine configuration. Only these values are
# read; the subshell keeps every other setting out.
REAL_CFG=""
if [[ -f "$RTL_ROOT/local/env.sh" ]]; then
    REAL_CFG="$( (source "$RTL_ROOT/local/env.sh" >/dev/null 2>&1
        printf '%s\n%s\n%s\n%s\n%s\n' "${ENABLE_VERILATOR:-0}" "${RTL_VERILATOR_BIN:-}" \
            "${ENABLE_VIVADO:-0}" "${VIVADO_ROOT:-}" "${VIVADO_VERSION:-}") )"
fi
VL_BIN="$(printf '%s\n' "$REAL_CFG" | sed -n 2p)"
VV_ROOT="$(printf '%s\n' "$REAL_CFG" | sed -n 4p)"
VV_VERSION="$(printf '%s\n' "$REAL_CFG" | sed -n 5p)"
HAVE_VL=0
if [[ "$(printf '%s\n' "$REAL_CFG" | sed -n 1p)" == 1 && -n "$VL_BIN" ]] &&
    "$VL_BIN" --version >/dev/null 2>&1; then
    HAVE_VL=1
    echo "[INFO] Verilator: $("$VL_BIN" --version | sed -n 1p)"
else
    echo "[INFO] Verilator not available: its tool cases are NOT TESTED."
fi
HAVE_VV=0
if [[ "$(printf '%s\n' "$REAL_CFG" | sed -n 3p)" == 1 && -f "$VV_ROOT/settings64.sh" &&
    -x "$VV_ROOT/bin/xsim" ]]; then
    HAVE_VV=1
    echo "[INFO] Vivado simulator: $VV_ROOT"
else
    echo "[INFO] Vivado simulator not available: its tool cases are NOT TESTED."
fi
# The encrypted fixtures of xsim-enc are made with make encryption
# (Vivado itself and its version).
HAVE_ENC=0
if [[ $HAVE_VV -eq 1 && -n "$VV_VERSION" && -x "$VV_ROOT/bin/vivado" && -x "$VV_ROOT/bin/xvhdl" ]]; then
    HAVE_ENC=1
    echo "[INFO] Vivado for the encrypted fixtures: $VV_VERSION"
else
    echo "[INFO] Vivado (encrypt, xvhdl) not available: the xsim-enc tool cases are NOT TESTED."
fi

# Stand-in for Verilator: one line per call in verilator_calls; a
# build writes the program <Mdir>/sim, which prints run_output_<way>
# (else run_output) and ends with the code of run_rc.
cat > "$FAKE/verilator" <<EOF
#!/usr/bin/env bash
FAKE="$FAKE"
EOF
cat >> "$FAKE/verilator" <<'EOF'
if [[ "${1:-}" == --version ]]; then
    if [[ -f "$FAKE/version_text" ]]; then cat "$FAKE/version_text"; else echo "Verilator 9.999 stand-in"; fi
    exit 0
fi
echo "$*" >> "$FAKE/verilator_calls"
[[ -f "$FAKE/build_fail" ]] && { echo "%Error: stand-in build failure"; exit 1; }
mdir=""
while [[ $# -gt 0 ]]; do
    [[ "$1" == -Mdir ]] && mdir="$2"
    shift
done
way="${mdir##*/sim_}"
{
    echo '#!/usr/bin/env bash'
    echo "f=\"$FAKE/run_output_$way\"; [[ -f \"\$f\" ]] || f=\"$FAKE/run_output\""
    echo "echo \"\${PWD##*/}\" >> \"$FAKE/run_cwd\""
    echo 'cat "$f"'
    echo "exit \"\$(cat \"$FAKE/run_rc\")\""
} > "$mdir/sim"
chmod +x "$mdir/sim"
echo "SIM_RESULT: PASS (build output, not the run)"
EOF
chmod +x "$FAKE/verilator"

# Stand-ins for the Vivado simulator tools: one line per call in
# xsim_calls; the run prints run_output_<way> (the way from the name
# of the build directory), else run_output.
: > "$FAKE/vivado/settings64.sh"
for tool in xvlog xvhdl xelab xsim; do
    cat > "$FAKE/vivado/bin/$tool" <<EOF
#!/usr/bin/env bash
FAKE="$FAKE"
TOOL="$tool"
EOF
    cat >> "$FAKE/vivado/bin/$tool" <<'EOF'
if [[ "${1:-}" == -version ]]; then
    if [[ -f "$FAKE/version_fail" ]]; then
        echo "error while loading shared libraries" >&2
        exit 127
    fi
    echo "Vivado Simulator stand-in"
    exit 0
fi
echo "$TOOL $* [cwd ${PWD##*/}]" >> "$FAKE/xsim_calls"
if [[ "$TOOL" == xvlog && -f "$FAKE/build_fail" ]]; then
    echo "ERROR: stand-in build failure"
    exit 1
fi
if [[ "$TOOL" == xvhdl && -f "$FAKE/xvhdl_fail" ]]; then
    echo "ERROR: stand-in VHDL build failure"
    exit 1
fi
if [[ "$TOOL" == xsim ]]; then
    f="$FAKE/run_output_${PWD##*/sim_}"; [[ -f "$f" ]] || f="$FAKE/run_output"
    cat "$f"
    exit "$(cat "$FAKE/run_rc")"
fi
exit 0
EOF
    chmod +x "$FAKE/vivado/bin/$tool"
done

fake_env
expect_ok "setup: make ip" make -C "$WS" --no-print-directory ip NAME=t_sim CATEGORY=peripheral KIND=ai
expect_grep "template: the project Makefile names SIM_TOP" '^# SIM_TOP ' "$IP/Makefile"
expect_grep "template: the project Makefile names SIM_CPP_FILES" '^# SIM_CPP_FILES' "$IP/Makefile"
expect_grep "help: make sim" 'make sim ' <(make -C "$IP" --no-print-directory help 2>&1)

# Fixtures: a counter, a testbench in SystemVerilog and one in C++.
cat > "$SRC/t_sim.sv" <<'EOF'
`timescale 1ns/1ps
module t_sim (
    input  wire logic       clk,
    input  wire logic       rstn,
    input  wire logic       en_i,
    output logic [3:0]      cnt_o
);
    always_ff @(posedge clk or negedge rstn)
        if (!rstn)     cnt_o <= '0;
        else if (en_i) cnt_o <= cnt_o + 1'b1;
endmodule
EOF
mkdir -p "$IP/src/tb" "$WS/src/tb/common/sv"
cat > "$IP/src/tb/tb_t_sim.sv" <<'EOF'
`timescale 1ns/1ps
module tb_t_sim;
    logic clk = 1'b0;
    logic rstn = 1'b0;
    logic en = 1'b0;
    logic [3:0] cnt;
    t_sim u_dut (.clk(clk), .rstn(rstn), .en_i(en), .cnt_o(cnt));
    always #5 clk = ~clk;
`ifdef TB_ASSERT_PROPERTY
    assert property (@(posedge clk) disable iff (!rstn) cnt != 4'd3);
`endif
    initial begin
        #12 rstn = 1'b1;
        @(negedge clk) en = 1'b1;
        repeat (5) @(negedge clk);
`ifdef TB_NEEDS_SIM_SVH
`ifndef RTL_SIM
        $display("SIM_RESULT: FAIL sim.svh was not compiled first");
`endif
`endif
`ifdef TB_FATAL
        $fatal(1, "stopped on purpose");
`endif
`ifdef TB_PASS_THEN_FATAL
        $display("SIM_RESULT: PASS");
        $fatal(1, "stopped after the PASS line");
`endif
`ifdef TB_PASS_THEN_STOP
        $display("SIM_RESULT: PASS");
        $stop;
`endif
`ifdef TB_PASS_THEN_ERROR
        $display("SIM_RESULT: PASS");
        $error("reported after the PASS line");
`endif
`ifdef TB_PASS_THEN_ASSERT
        $display("SIM_RESULT: PASS");
        assert (cnt == 4'd15);
`endif
`ifdef TB_WRITES_FILE
        begin
            int fd;
            fd = $fopen("tb_run_file.txt", "w");
            $fclose(fd);
        end
`endif
`ifdef TB_BREAK
        if (cnt == 4'd9) $display("SIM_RESULT: PASS");
`else
        if (cnt == 4'd5) $display("SIM_RESULT: PASS");
`endif
        else $display("SIM_RESULT: FAIL cnt=%0d", cnt);
        $finish;
    end
endmodule
EOF
cat > "$IP/src/tb/tb_t_sim.cpp" <<'EOF'
#include <cstdio>
#include "Vt_sim.h"
#include "verilated.h"
int main(int argc, char** argv) {
    VerilatedContext ctx;
    ctx.commandArgs(argc, argv);
    Vt_sim top(&ctx);
    top.clk = 0; top.rstn = 0; top.en_i = 0; top.eval();
    top.rstn = 1; top.en_i = 1;
    for (int i = 0; i < 5; i++) { top.clk = 1; top.eval(); top.clk = 0; top.eval(); }
    if (top.cnt_o == 5) std::printf("SIM_RESULT: PASS\n");
    else std::printf("SIM_RESULT: FAIL cnt=%d\n", top.cnt_o);
    top.final();
    return 0;
}
EOF
set_sim

# ============================================================
# Ways, Arguments, Outputs (stand-ins)
# ============================================================

fake_reset
expect_ok "all: make sim without arguments" sim
cp "$OUT" "$TMP/all_out.txt"
expect_eq "all: three ways pass" "PASS| PASS| PASS|" "$(results)"
expect_grep "all: closing line" 'Simulation PASS: 3 passed, 0 failed' "$TMP/all_out.txt"
for way in verilator-sv verilator-cpp xsim-sv; do
    expect_grep "all: log of $way" '^EXIT: 0$' "$IP/reports/sim/$way.log"
done
expect_grep "summary: tool of the Verilator ways" '^[|] verilator-cpp [|] Verilator 9.999 stand-in [|]' "$SUM"
expect_grep "summary: tool of the xsim way" '^[|] xsim-sv [|] Vivado Simulator stand-in [|]' "$SUM"
expect_grep "summary: tops" '^- Testbench top : tb_t_sim$' "$SUM"
expect_eq "summary: no path of this machine, no file name" "0" \
    "$(grep -c -e "$TMP_P" -e 't_sim\.sv' -e 'tb_t_sim\.cpp' "$SUM")"
expect_eq "summary: no log line" "0" "$(grep -c 'SIM_RESULT' "$SUM")"
expect_eq "run: the Verilator programs run in their build directories" "sim_verilator-sv sim_verilator-cpp" \
    "$(tr '\n' ' ' < "$FAKE/run_cwd" | sed 's/ $//')"

SV_CALL="$(grep -e '--binary' "$FAKE/verilator_calls")"
CPP_CALL="$(grep -e '--cc' "$FAKE/verilator_calls")"
expect_eq "verilator-sv: options" \
    "--binary --timing -Wno-fatal -j 3 --top-module tb_t_sim -Mdir obj_dir/sim_verilator-sv -o sim" \
    "${SV_CALL%% +incdir*}"
expect_eq "verilator-sv: design files, then the testbench" \
    "$SRC/t_sim.sv $IP/src/tb/tb_t_sim.sv" "${SV_CALL#*"$IP/src/tb "}"
expect_grep "verilator-sv: include directory of the testbench" "[+]incdir[+]$IP/src/tb " <(echo "$SV_CALL")
expect_eq "verilator-cpp: options" \
    "--cc --exe --build -Wno-fatal -j 3 --top-module t_sim -Mdir obj_dir/sim_verilator-cpp -o sim" \
    "${CPP_CALL%% +incdir*}"
expect_eq "verilator-cpp: design files, then the C++ testbench" \
    "$SRC/t_sim.sv $IP/src/tb/tb_t_sim.cpp" "${CPP_CALL#*"$IP/src/tb "}"
expect_eq "xsim-sv: three tools in the build directory" \
    "xvlog -sv -i $SRC/include -i $IP/src/tb $SRC/t_sim.sv $IP/src/tb/tb_t_sim.sv [cwd sim_xsim-sv]|xelab tb_t_sim -s sim -timescale 1ns/1ps [cwd sim_xsim-sv]|xsim sim -runall [cwd sim_xsim-sv]" \
    "$(tr '\n' '|' < "$FAKE/xsim_calls" | sed 's/|$//')"

# Simulation-only macros and the include directory of the shared
# helpers, where they exist; defines.
mkdir -p "$WS/src/tb/common/include"
echo '`define RTL_SIM' > "$WS/src/tb/common/include/sim.svh"
fake_reset
expect_ok "sim.svh: make sim with the shared macros" sim SIM_DEFINES="A B=2"
SV_CALL="$(grep -e '--binary' "$FAKE/verilator_calls")"
expect_grep "sim.svh: first file of verilator-sv" \
    " $WS/src/tb/common/include/sim.svh $SRC/t_sim.sv $IP/src/tb/tb_t_sim.sv\$" <(echo "$SV_CALL")
expect_eq "sim.svh: not in verilator-cpp" "0" "$(grep -e '--cc' "$FAKE/verilator_calls" | grep -c 'sim\.svh')"
expect_grep "sim.svh: first file of xsim-sv" \
    "^xvlog -sv -d A -d B=2 -i $SRC/include -i $WS/src/tb/common/include -i $IP/src/tb $WS/src/tb/common/include/sim.svh $SRC/t_sim.sv " \
    "$FAKE/xsim_calls"
expect_grep "defines: Verilator" ' [+]define[+]A [+]define[+]B=2 [+]incdir' <(echo "$SV_CALL")
expect_grep "defines: summary" '^- Defines       : A B=2$' "$SUM"
rm -rf "$WS/src/tb/common/include"
expect_fail "defines: invalid define" "Invalid define in SIM_DEFINES" sim SIM_DEFINES='A;B'

write_env 1 "$FAKE/verilator" 1 "$FAKE/vivado" abc
fake_reset
expect_ok "jobs: SIM_BUILD_JOBS that is no number" sim SIMULATOR=verilator TB=sv
expect_grep "jobs: one job" '^--binary --timing -Wno-fatal -j 1 ' "$FAKE/verilator_calls"
fake_env

# ============================================================
# Verdict (stand-ins)
# ============================================================

fake_reset
run_output "no result line"
expect_fail "verdict: no result line" 'Simulation FAIL: 0 passed, 3 failed' sim
expect_eq "verdict: no result line is FAIL in each way" \
    "FAIL|no SIM_RESULT: PASS line FAIL|no SIM_RESULT: PASS line FAIL|no SIM_RESULT: PASS line" "$(results)"
run_output "  SIM_RESULT: PASS"
expect_fail "verdict: result line not at the start of a line" 'Simulation FAIL' sim
run_output "SIM_RESULT: PASS
SIM_RESULT: FAIL second check"
expect_fail "verdict: PASS and FAIL lines" 'Simulation FAIL' sim
expect_eq "verdict: a FAIL line wins" "FAIL|SIM_RESULT: FAIL line" "$(row verilator-cpp)"
run_output "SIM_RESULT: PASS"
run_rc 1
expect_fail "verdict: PASS line with exit code 1" 'Simulation FAIL' sim
expect_eq "verdict: an exit code fails the run" \
    "FAIL|run ended with an error FAIL|run ended with an error FAIL|run ended with an error" "$(results)"
fake_reset
: > "$FAKE/build_fail"
expect_fail "verdict: build failure" 'Simulation FAIL: 0 passed, 3 failed' sim
expect_eq "verdict: build failure in each way" \
    "FAIL|build failed FAIL|build failed FAIL|build failed" "$(results)"
expect_eq "verdict: no run after a failed build" "0" "$(grep -c '^xsim ' "$FAKE/xsim_calls")"
fake_reset
run_output "SIM_RESULT: PASS
Fatal: stopped after the PASS line"
expect_fail "verdict: xsim run that stops with \$fatal after the PASS line" 'Simulation FAIL: 2 passed, 1 failed' sim
expect_eq "verdict: only the xsim way reads that line" "PASS| PASS| FAIL|stopped with \$fatal or \$stop" "$(results)"
run_output "SIM_RESULT: PASS
\$stop called at time : 100 ns"
expect_fail "verdict: xsim run that ends with \$stop" 'Simulation FAIL: 2 passed, 1 failed' sim
run_output "SIM_RESULT: PASS
Error: reported after the PASS line"
expect_fail "verdict: xsim run with an \$error line after the PASS line" 'Simulation FAIL: 2 passed, 1 failed' sim
expect_eq "verdict: only the xsim way reads the \$error line" "PASS| PASS| FAIL|\$error or a failed assertion" "$(results)"
run_output "SIM_RESULT: PASS
ERROR: Assertion failed. "
expect_fail "verdict: xsim run with a failed concurrent assertion" 'Simulation FAIL: 2 passed, 1 failed' sim
expect_eq "verdict: only the xsim way reads the assertion line" "PASS| PASS| FAIL|\$error or a failed assertion" "$(results)"
run_output "SIM_RESULT: PASS
note Fatal: not at the start
Errors: 0
no Error: here
no ERROR: Assertion failed here"
expect_ok "verdict: the words inside a line and a count of errors do not count" sim
expect_ok "run: temporary directory given by a relative name" env TMPDIR=. make -C "$IP" --no-print-directory sim
expect_eq "run: nothing is left in the project directory" "" "$(stray)"
fake_reset
run_output "SIM_RESULT: FAIL only here" verilator-cpp
expect_fail "verdict: one way fails" 'Simulation FAIL: 2 passed, 1 failed' sim
expect_eq "verdict: the other ways keep their result" "PASS| FAIL|SIM_RESULT: FAIL line PASS|" "$(results)"

# ============================================================
# Selection (stand-ins)
# ============================================================

fake_reset
expect_ok "select: SIMULATOR=verilator TB=sv" sim SIMULATOR=verilator TB=sv
expect_eq "select: only verilator-sv runs" "PASS| NOT TESTED|not selected NOT TESTED|not selected" "$(results)"
expect_eq "select: one Verilator call, no xsim call" "1 0" \
    "$(wc -l < "$FAKE/verilator_calls" | tr -d ' ') $([[ -f "$FAKE/xsim_calls" ]] && echo 1 || echo 0)"
fake_reset
expect_ok "select: SIMULATOR=verilator TB=cpp" sim SIMULATOR=verilator TB=cpp
expect_eq "select: only verilator-cpp runs" "NOT TESTED|not selected PASS| NOT TESTED|not selected" "$(results)"
fake_reset
expect_ok "select: SIMULATOR=xsim" sim SIMULATOR=xsim
expect_eq "select: only xsim-sv runs" "NOT TESTED|not selected NOT TESTED|not selected PASS|" "$(results)"
expect_eq "select: no Verilator call" "0" "$([[ -f "$FAKE/verilator_calls" ]] && echo 1 || echo 0)"
fake_reset
expect_ok "select: SIMULATOR=verilator" sim SIMULATOR=verilator
expect_eq "select: both Verilator ways run" "PASS| PASS| NOT TESTED|not selected" "$(results)"
fake_reset
expect_ok "select: TB=sv" sim TB=sv
expect_eq "select: both sv ways run" "PASS| NOT TESTED|not selected PASS|" "$(results)"
expect_ok "select: TB=cpp" sim TB=cpp
expect_eq "select: TB=cpp is verilator-cpp" "NOT TESTED|not selected PASS| NOT TESTED|not selected" "$(results)"
cp "$SUM" "$TMP/sum_before.txt"
expect_fail "select: xsim with a C++ testbench" "SIMULATOR=xsim with TB=cpp is not supported" sim SIMULATOR=xsim TB=cpp
expect_fail "select: unknown simulator" "Invalid SIMULATOR: 'vcs'" sim SIMULATOR=vcs
expect_fail "select: unknown testbench kind" "Invalid TB: 'c'" sim TB=c
expect_fail "select: SIMULATOR from the environment" "given on the make command line only" env SIMULATOR=xsim make -C "$IP" --no-print-directory sim
expect_fail "select: TB from the environment" "given on the make command line only" env TB=cpp make -C "$IP" --no-print-directory sim
set_sim 'SIM_TOP   := tb_t_sim' 'SIM_FILES  = src/tb/tb_t_sim.sv' 'SIM_CPP_FILES = src/tb/tb_t_sim.cpp' 'TB := cpp'
expect_fail "select: TB set in the project Makefile" "given on the make command line only \(from: undefined, file\)" sim
set_sim 'SIM_TOP   := tb_t_sim' 'SIM_FILES  = src/tb/tb_t_sim.sv' 'SIM_CPP_FILES = src/tb/tb_t_sim.cpp' 'SIMULATOR := xsim'
expect_fail "select: SIMULATOR set in the project Makefile" "given on the make command line only \(from: file, undefined\)" sim
set_sim
expect_eq "select: a refused run leaves the summary" "same" "$(cmp -s "$SUM" "$TMP/sum_before.txt" && echo same || echo changed)"

# ============================================================
# Missing Inputs and Tools (stand-ins)
# ============================================================

set_sim 'SIM_TOP   := tb_t_sim' 'SIM_FILES  = src/tb/tb_t_sim.sv'
fake_reset
expect_ok "inputs: no C++ testbench, all ways" sim
expect_eq "inputs: verilator-cpp is NOT TESTED" "PASS| NOT TESTED|SIM_CPP_FILES is empty PASS|" "$(results)"
expect_fail "inputs: no C++ testbench, that way alone" "verilator-cpp: SIM_CPP_FILES is empty" sim TB=cpp
set_sim 'SIM_CPP_FILES = src/tb/tb_t_sim.cpp'
expect_ok "inputs: only a C++ testbench, all ways" sim
expect_eq "inputs: the sv ways are NOT TESTED" "NOT TESTED|SIM_TOP is not set PASS| NOT TESTED|SIM_TOP is not set" "$(results)"
expect_fail "inputs: no testbench top, that way alone" "xsim-sv: SIM_TOP is not set" sim SIMULATOR=xsim SRC=plain
set_sim 'SIM_TOP   := tb_t_sim'
expect_fail "inputs: no testbench at all" "Simulation NOT TESTED: no way could run" sim
expect_eq "inputs: three NOT TESTED rows" \
    "NOT TESTED|SIM_FILES is empty NOT TESTED|SIM_CPP_FILES is empty NOT TESTED|SIM_FILES is empty" "$(results)"
set_sim

write_env 1 "$FAKE/verilator" 0 "$FAKE/vivado"
fake_reset
expect_ok "tools: Vivado disabled, all ways" sim
expect_eq "tools: xsim-sv is NOT TESTED" "PASS| PASS| NOT TESTED|Vivado is disabled on this machine" "$(results)"
expect_eq "tools: no call of a disabled tool" "0" "$([[ -f "$FAKE/xsim_calls" ]] && echo 1 || echo 0)"
expect_fail "tools: Vivado disabled, that way alone" "xsim-sv: Vivado is disabled on this machine" sim SIMULATOR=xsim SRC=plain
write_env 0 "$FAKE/verilator" 1 "$FAKE/vivado"
fake_reset
expect_ok "tools: Verilator disabled, all ways" sim
expect_eq "tools: the Verilator ways are NOT TESTED" \
    "NOT TESTED|Verilator is disabled on this machine NOT TESTED|Verilator is disabled on this machine PASS|" "$(results)"
expect_eq "tools: no call of disabled Verilator" "0" "$([[ -f "$FAKE/verilator_calls" ]] && echo 1 || echo 0)"
write_env 1 "$FAKE/verilator" 1 "$TMP/outside"
expect_ok "tools: Vivado installation missing, all ways" sim
expect_eq "tools: reason in the summary" "NOT TESTED|Vivado settings64.sh not found" "$(row xsim-sv)"
fake_env
fake_reset
: > "$FAKE/version_fail"
expect_ok "tools: Vivado simulator that does not run, all ways" sim
expect_eq "tools: the other ways keep their result" \
    "PASS| PASS| NOT TESTED|xsim does not run (xsim -version failed)" "$(results)"
expect_fail "tools: Vivado simulator that does not run, that way alone" "xsim-sv: xsim does not run" sim SIMULATOR=xsim SRC=plain
expect_eq "tools: no build with that simulator" "0" "$([[ -f "$FAKE/xsim_calls" ]] && echo 1 || echo 0)"
fake_reset

# ============================================================
# Refused Inputs (stand-ins)
# ============================================================

echo 'module tb_out; endmodule' > "$IP/tb_out.sv"
echo 'module tb_out; endmodule' > "$TMP/outside/tb_out.sv"
echo 'module tb_shared; endmodule' > "$WS/src/tb/common/sv/tb_shared.sv"
ln -s tb_t_sim.sv "$IP/src/tb/tb_link.sv"
cp "$IP/src/tb/tb_t_sim.cpp" "$IP/src/tb/tb_t_sim.c"
ln -s "$TMP/outside" "$IP/src/tb/outdir"
fake_reset
set_sim 'SIM_TOP := tb_t_sim' 'SIM_FILES = src/tb/tb_t_sim.sv $(RTL_ROOT)/src/tb/common/sv/tb_shared.sv'
expect_ok "files: testbench file of the shared helpers" sim TB=sv
set_sim 'SIM_TOP := tb_t_sim' 'SIM_FILES = tb_out.sv'
expect_fail "files: testbench file outside src/tb" "SIM_FILES: file outside its place" sim
set_sim 'SIM_TOP := tb_t_sim' "SIM_FILES = $TMP/outside/tb_out.sv"
expect_fail "files: testbench file outside the workspace" "SIM_FILES: file outside its place" sim
set_sim 'SIM_TOP := tb_t_sim' 'SIM_FILES = src/tb/outdir/tb_out.sv'
expect_fail "files: testbench file through a linked directory" "SIM_FILES: file outside its place" sim
set_sim 'SIM_TOP := tb_t_sim' 'SIM_FILES = src/tb/tb_link.sv'
expect_fail "files: testbench file that is a symbolic link" "SIM_FILES: file must not be a symbolic link" sim
set_sim 'SIM_TOP := tb_t_sim' 'SIM_FILES = src/tb/tb_none.sv'
expect_fail "files: testbench file that does not exist" "SIM_FILES: file not found" sim
set_sim 'SIM_TOP := tb_t_sim' 'SIM_FILES = src/tb/tb_t_sim.cpp'
expect_fail "files: C++ file in SIM_FILES" "SIM_FILES accepts only .sv .v files" sim
set_sim 'SIM_CPP_FILES = src/tb/tb_t_sim.c'
expect_fail "files: C file in SIM_CPP_FILES" "SIM_CPP_FILES accepts only .cpp .cc files" sim
set_sim 'SIM_CPP_FILES = src/tb/tb_t_sim.cpp' 'HDL_FILES = '"$TMP/outside/tb_out.sv"
expect_fail "files: design file outside the workspace" "HDL_FILES: file outside its place" sim
set_sim 'SIM_TOP := tb-t' 'SIM_FILES = src/tb/tb_t_sim.sv'
expect_fail "files: invalid testbench top" "Invalid SIM_TOP: 'tb-t'" sim
ln -s t_sim.sv "$SRC/t_link.sv"
set_sim 'SIM_CPP_FILES = src/tb/tb_t_sim.cpp' 'HDL_FILES = $(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_sim/t_link.sv'
expect_fail "files: design file that is a symbolic link" "HDL_FILES: file must not be a symbolic link" sim
rm -f "$SRC/t_link.sv"
set_sim
expect_fail "files: include directory outside the workspace" "Include directory outside the workspace" \
    sim SIM_INCDIRS="$TMP/outside"
expect_fail "files: include directory that does not exist" "Include directory not found" sim SIM_INCDIRS="$WS/none"
# The accepted run above made one Verilator call and three calls
# of the Vivado simulator tools.
expect_eq "files: no tool call for the refused inputs" "1 3" \
    "$(wc -l < "$FAKE/verilator_calls" | tr -d ' ') $(wc -l < "$FAKE/xsim_calls" | tr -d ' ')"

# Simulation-only macros reached through a symbolic link.
mkdir -p "$WS/src/tb/common/include" "$WS/src/tb/common/other"
echo '`define RTL_SIM' > "$WS/src/tb/common/other/sim.svh"
ln -s ../other/sim.svh "$WS/src/tb/common/include/sim.svh"
expect_fail "sim.svh: a symbolic link" "sim.svh must not be a symbolic link" sim
rm -rf "$WS/src/tb/common/include"
ln -s other "$WS/src/tb/common/include"
expect_fail "sim.svh: through a linked directory" "sim.svh is not a file of this workspace" sim
rm -f "$WS/src/tb/common/include"
rm -rf "$WS/src/tb/common/other"

# The summary is refused when it would name this machine or its user.
set_sim
fake_reset
expect_ok "summary: run before the refusals" sim
cp "$SUM" "$TMP/sum_keep.txt"
echo "Verilator 9.999 built in $WS/tools" > "$FAKE/version_text"
expect_fail "summary: tool line with a path of this workspace" "SUMMARY.md not written: it would contain an absolute path" sim
rm -f "$FAKE/version_text"
echo "Verilator 9.999 built by $(id -un)" > "$FAKE/version_text"
expect_fail "summary: tool line with the user name" "SUMMARY.md not written: it would contain the user name" sim
rm -f "$FAKE/version_text"
expect_eq "summary: unchanged after the refusals" "same" "$(cmp -s "$SUM" "$TMP/sum_keep.txt" && echo same || echo changed)"
expect_eq "summary: no temporary file is left" "0" "$(find "$IP/reports/sim" -name '.SUMMARY.md.*' | wc -l | tr -d ' ')"
expect_ok "summary: home directory that is the root directory" env HOME=/ make -C "$IP" --no-print-directory sim
rm -f "$IP/src/tb/tb_link.sv" "$IP/src/tb/outdir" "$IP/src/tb/tb_t_sim.c" "$IP/tb_out.sv"
set_sim

mv "$IP/reports/sim" "$TMP/outside/sim_reports"
ln -s "$TMP/outside/sim_reports" "$IP/reports/sim"
expect_fail "outputs: reports/sim that is a symbolic link" "Simulation output must not be a symbolic link: reports/sim" sim
rm -f "$IP/reports/sim"
mv "$TMP/outside/sim_reports" "$IP/reports/sim"
rm -rf "$IP/obj_dir"
ln -s "$TMP/outside" "$IP/obj_dir"
expect_fail "outputs: obj_dir that is a symbolic link" "Simulation output must not be a symbolic link: obj_dir" sim
rm -f "$IP/obj_dir"

sed 's/^HDL_KIND .*/HDL_KIND := other/' "$IP/Makefile" > "$TMP/mk.kind"
cp "$IP/Makefile" "$TMP/mk.keep"
cp "$TMP/mk.kind" "$IP/Makefile"
expect_fail "kind: a kind that is none of the three" "HDL_KIND must be set in the project Makefile" sim
cp "$TMP/mk.keep" "$IP/Makefile"
expect_fail "place: not an IP project" "Not an IP project directory" \
    env SIM_ARG_PROJECT="$WS" "$WS/common/scripts/run_sim.sh"

# ============================================================
# With the Tools
# ============================================================

# tool_env: the tools of the machine that are available.
tool_env() {
    write_env "$HAVE_VL" "$VL_BIN" "$HAVE_VV" "$VV_ROOT" 2
}
if [[ $HAVE_VL -eq 1 ]]; then
    tool_env
    mkdir -p "$WS/src/tb/common/include"
    echo '`define RTL_SIM' > "$WS/src/tb/common/include/sim.svh"
    expect_ok "verilator: both ways pass" sim SIMULATOR=verilator SIM_DEFINES=TB_NEEDS_SIM_SVH
    expect_eq "verilator: results (sim.svh is compiled first)" "PASS| PASS| NOT TESTED|not selected" "$(results)"
    expect_grep "verilator: the tool in the summary" '^[|] verilator-sv [|] Verilator [0-9]' "$SUM"
    expect_fail "verilator: failing check" 'Simulation FAIL: 1 passed, 1 failed' sim SIMULATOR=verilator SIM_DEFINES=TB_BREAK
    expect_eq "verilator: the sv way fails, the C++ way passes" "FAIL|SIM_RESULT: FAIL line PASS|" \
        "$(row verilator-sv) $(row verilator-cpp)"
    expect_fail "verilator: \$fatal in the testbench" 'Simulation FAIL' sim SIMULATOR=verilator TB=sv SIM_DEFINES=TB_FATAL
    expect_eq "verilator: \$fatal is FAIL" "FAIL" "$(row verilator-sv | cut -d'|' -f1)"
    expect_fail "verilator: \$fatal after the PASS line" 'Simulation FAIL' sim SIMULATOR=verilator TB=sv SIM_DEFINES=TB_PASS_THEN_FATAL
    expect_fail "verilator: \$stop after the PASS line" 'Simulation FAIL' sim SIMULATOR=verilator TB=sv SIM_DEFINES=TB_PASS_THEN_STOP
    expect_fail "verilator: \$error after the PASS line" 'Simulation FAIL' sim SIMULATOR=verilator TB=sv SIM_DEFINES=TB_PASS_THEN_ERROR
    expect_fail "verilator: failed assertion after the PASS line" 'Simulation FAIL' sim SIMULATOR=verilator TB=sv SIM_DEFINES=TB_PASS_THEN_ASSERT
    expect_fail "verilator: failed concurrent assertion" 'Simulation FAIL' sim SIMULATOR=verilator TB=sv SIM_DEFINES=TB_ASSERT_PROPERTY
    expect_ok "verilator: testbench that writes a file" sim SIMULATOR=verilator TB=sv SIM_DEFINES="TB_NEEDS_SIM_SVH TB_WRITES_FILE"
    expect_eq "verilator: the file is in the build directory" "obj_dir/sim_verilator-sv/tb_run_file.txt" \
        "$(cd "$IP" && find . -name tb_run_file.txt | sed 's#^\./##' | tr '\n' ' ' | sed 's/ $//')"
    expect_eq "verilator: nothing new in the project directory" "" "$(stray)"
    rm -rf "$WS/src/tb/common/include"
    expect_fail "verilator: without sim.svh the macro check fails" 'Simulation FAIL' \
        sim SIMULATOR=verilator TB=sv SIM_DEFINES=TB_NEEDS_SIM_SVH
    echo 'module broken (' > "$IP/src/tb/tb_broken.sv"
    set_sim 'SIM_TOP := tb_t_sim' 'SIM_FILES = src/tb/tb_t_sim.sv src/tb/tb_broken.sv'
    expect_fail "verilator: syntax error" 'Simulation FAIL' sim SIMULATOR=verilator TB=sv
    expect_eq "verilator: syntax error is a failed build" "FAIL|build failed" "$(row verilator-sv)"
    rm -f "$IP/src/tb/tb_broken.sv"
    set_sim
else
    not_tested "verilator: both ways, failing check, \$fatal, sim.svh, syntax error" Verilator
fi
if [[ $HAVE_VV -eq 1 ]]; then
    tool_env
    mkdir -p "$WS/src/tb/common/include"
    echo '`define RTL_SIM' > "$WS/src/tb/common/include/sim.svh"
    expect_ok "xsim: the way passes" sim SIMULATOR=xsim SIM_DEFINES=TB_NEEDS_SIM_SVH
    expect_eq "xsim: result (sim.svh is compiled first)" "PASS|" "$(row xsim-sv)"
    expect_grep "xsim: the tool in the summary" '^[|] xsim-sv [|] Vivado Simulator v[0-9]' "$SUM"
    expect_fail "xsim: failing check" 'Simulation FAIL: 0 passed, 1 failed' sim SIMULATOR=xsim SIM_DEFINES=TB_BREAK
    expect_eq "xsim: failing check is FAIL" "FAIL|SIM_RESULT: FAIL line" "$(row xsim-sv)"
    expect_fail "xsim: \$fatal in the testbench" 'Simulation FAIL' sim SIMULATOR=xsim SIM_DEFINES=TB_FATAL
    expect_fail "xsim: \$fatal after the PASS line" 'Simulation FAIL' sim SIMULATOR=xsim SIM_DEFINES=TB_PASS_THEN_FATAL
    expect_eq "xsim: \$fatal after the PASS line is FAIL" "FAIL|stopped with \$fatal or \$stop" "$(row xsim-sv)"
    expect_fail "xsim: \$stop after the PASS line" 'Simulation FAIL' sim SIMULATOR=xsim SIM_DEFINES=TB_PASS_THEN_STOP
    expect_eq "xsim: \$stop after the PASS line is FAIL" "FAIL|stopped with \$fatal or \$stop" "$(row xsim-sv)"
    expect_fail "xsim: \$error after the PASS line" 'Simulation FAIL' sim SIMULATOR=xsim SIM_DEFINES=TB_PASS_THEN_ERROR
    expect_eq "xsim: \$error after the PASS line is FAIL" "FAIL|\$error or a failed assertion" "$(row xsim-sv)"
    expect_fail "xsim: failed assertion after the PASS line" 'Simulation FAIL' sim SIMULATOR=xsim SIM_DEFINES=TB_PASS_THEN_ASSERT
    expect_eq "xsim: failed assertion after the PASS line is FAIL" "FAIL|\$error or a failed assertion" "$(row xsim-sv)"
    expect_fail "xsim: failed concurrent assertion" 'Simulation FAIL' sim SIMULATOR=xsim SIM_DEFINES=TB_ASSERT_PROPERTY
    expect_eq "xsim: failed concurrent assertion is FAIL" "FAIL|\$error or a failed assertion" "$(row xsim-sv)"
    expect_ok "xsim: testbench that writes a file" sim SIMULATOR=xsim SIM_DEFINES="TB_NEEDS_SIM_SVH TB_WRITES_FILE"
    expect_eq "xsim: the file is in the build directory" "1" \
        "$([[ -f "$IP/obj_dir/sim_xsim-sv/tb_run_file.txt" ]] && echo 1 || echo 0)"
    rm -rf "$WS/src/tb/common/include"
    expect_eq "xsim: tool files and the file of the run stay in the build directory" "" "$(stray)"
else
    not_tested "xsim: the way, failing check, \$fatal, sim.svh" "Vivado simulator"
fi
if [[ $HAVE_VL -eq 1 && $HAVE_VV -eq 1 ]]; then
    expect_ok "tools: make sim without arguments" sim
    expect_eq "tools: three ways pass" "PASS| PASS| PASS|" "$(results)"
else
    not_tested "tools: make sim without arguments" "Verilator or the Vivado simulator"
fi

# ============================================================
# Shared Project of a Category (part C: C4, C6, I2, I3, I4, I5)
# ============================================================
# The shared project ip_projects/<kind>/<category>/common/ simulates
# one module per run: make sim HDL_TOP=<module> takes HDL_FILES_,
# SIM_TOP_, SIM_FILES_ and SIM_CPP_FILES_<module>; the testbench files
# are in src/tb/<module>/ of the project or in the workspace
# src/tb/common/; the testbench include directory is src/tb/<module>;
# the summary is reports/sim/<module>.md (no SUMMARY.md); logs and
# build directories keep their names. Include directories (I4): the
# private shared include, the common/include of the kind and category,
# the IP's own include, each only where it exists (in a shared project
# the last two are one directory, given once).

SHW="$WS/ip_projects/ai/peripheral/common"
SHS="$WS/src/hdl/ai/v_src/peripheral/common"
SHS_R='$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/common'
fake_env
expect_ok "shared: make ip NAME=common CATEGORY=peripheral KIND=ai (C3)" \
    make -C "$WS" --no-print-directory ip NAME=common CATEGORY=peripheral KIND=ai
cp "$SHW/Makefile" "$TMP/sh_mk.orig"
# Review CR-2002: make help of the shared project names the module
# argument of make sim.
make -C "$SHW" --no-print-directory help > "$TMP/sh_help.txt" 2>&1
expect_grep "shared: make help names make sim HDL_TOP=<module> (I2, CR-2002)" 'make sim HDL_TOP=<module>' \
    "$TMP/sh_help.txt"
# sh_sim [<line>...]: the generated Makefile with the lines before its
# include line; without lines the modules s_one (sv and C++
# testbench) and s_two (sv testbench only).
sh_sim() {
    {
        grep -v '^include ' "$TMP/sh_mk.orig"
        if [[ $# -eq 0 ]]; then
            echo "HDL_FILES_s_one     = $SHS_R/s_one.sv"
            echo "SIM_TOP_s_one      := tb_s_one"
            echo "SIM_FILES_s_one     = src/tb/s_one/tb_s_one.sv"
            echo "SIM_CPP_FILES_s_one = src/tb/s_one/tb_s_one.cpp"
            echo "HDL_FILES_s_two     = $SHS_R/s_two.sv"
            echo "SIM_TOP_s_two      := tb_s_two"
            echo "SIM_FILES_s_two     = src/tb/s_two/tb_s_two.sv"
        else
            printf '%s\n' "$@"
        fi
        grep '^include ' "$TMP/sh_mk.orig"
    } > "$SHW/Makefile"
}
sh_sim
mkdir -p "$SHS/include" "$SHW/src/tb/s_one" "$SHW/src/tb/s_two"
echo '`define S_W 4' > "$SHS/include/s_defs.svh"
sed -e 's/module t_sim/module s_one/' -e 's/\[3:0\]/[`S_W-1:0]/' "$SRC/t_sim.sv" > "$TMP/s_one.body"
{ echo '`include "s_defs.svh"'; cat "$TMP/s_one.body"; } > "$SHS/s_one.sv"
sed 's/module t_sim/module s_two/' "$SRC/t_sim.sv" > "$SHS/s_two.sv"
sed -e 's/tb_t_sim/tb_s_one/' -e 's/t_sim u_dut/s_one u_dut/' "$IP/src/tb/tb_t_sim.sv" > "$SHW/src/tb/s_one/tb_s_one.sv"
sed -e 's/Vt_sim/Vs_one/g' "$IP/src/tb/tb_t_sim.cpp" > "$SHW/src/tb/s_one/tb_s_one.cpp"
sed -e 's/tb_t_sim/tb_s_two/' -e 's/t_sim u_dut/s_two u_dut/' "$IP/src/tb/tb_t_sim.sv" > "$SHW/src/tb/s_two/tb_s_two.sv"

shsim() { make -C "$SHW" --no-print-directory sim "$@"; }
# shrow <module> <way>: "<result>|<note>" of the way in the module's
# summary.
shrow() { awk -F' *[|] *' -v w="$2" '$2 == w { print $4 "|" $5 }' "$SHW/reports/sim/$1.md" 2>/dev/null; }
shresults() { printf '%s %s %s' "$(shrow "$1" verilator-sv)" "$(shrow "$1" verilator-cpp)" "$(shrow "$1" xsim-sv)"; }
sh_simrep() {
    (cd "$SHW/reports/sim" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)
}
incdirs_of() { tr ' ' '\n' | sed -n 's/^+incdir+//p'; }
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

fake_reset
expect_ok "shared (stand-ins): make sim HDL_TOP=s_one (I2)" shsim HDL_TOP=s_one
cp "$OUT" "$TMP/sh_s_one.txt"
expect_eq "shared (stand-ins): three ways pass for s_one" "PASS| PASS| PASS|" "$(shresults s_one)"
expect_eq "shared (stand-ins): reports/sim/s_one.md written, no SUMMARY.md (C4, I3)" "yes no" \
    "$([[ -f "$SHW/reports/sim/s_one.md" ]] && echo yes || echo no) $([[ -e "$SHW/reports/sim/SUMMARY.md" ]] && echo yes || echo no)"
expect_grep "shared (stand-ins): the summary names the testbench top of s_one (I2)" '^- Testbench top : tb_s_one$' \
    "$SHW/reports/sim/s_one.md"
for way in verilator-sv verilator-cpp xsim-sv; do
    expect_grep "shared (stand-ins): log of $way keeps its name reports/sim/$way.log (I3)" '^EXIT: 0$' \
        "$SHW/reports/sim/$way.log"
done
SV_CALL="$(grep -e '--binary' "$FAKE/verilator_calls")"
CPP_CALL="$(grep -e '--cc' "$FAKE/verilator_calls")"
expect_eq "shared verilator-sv: options with the testbench top of s_one" \
    "--binary --timing -Wno-fatal -j 3 --top-module tb_s_one -Mdir obj_dir/sim_verilator-sv -o sim" \
    "${SV_CALL%% +incdir*}"
expect_eq "shared verilator-sv: include directories: the category common include once, then src/tb/s_one (I4, I5)" \
    "$(printf '%s\n' "$SHS/include" "$SHW/src/tb/s_one")" "$(echo "$SV_CALL" | incdirs_of)"
expect_eq "shared verilator-sv: the files of HDL_FILES_s_one, then SIM_FILES_s_one (I2)" \
    "$SHS/s_one.sv $SHW/src/tb/s_one/tb_s_one.sv" "${SV_CALL#*"$SHW/src/tb/s_one "}"
expect_eq "shared verilator-cpp: the module s_one is the top (I2)" \
    "--cc --exe --build -Wno-fatal -j 3 --top-module s_one -Mdir obj_dir/sim_verilator-cpp -o sim" \
    "${CPP_CALL%% +incdir*}"
expect_eq "shared verilator-cpp: the files of HDL_FILES_s_one, then SIM_CPP_FILES_s_one (I2)" \
    "$SHS/s_one.sv $SHW/src/tb/s_one/tb_s_one.cpp" "${CPP_CALL#*"$SHW/src/tb/s_one "}"
expect_eq "shared xsim-sv: three tools; include directories as for Verilator (I4, I5)" \
    "xvlog -sv -i $SHS/include -i $SHW/src/tb/s_one $SHS/s_one.sv $SHW/src/tb/s_one/tb_s_one.sv [cwd sim_xsim-sv]|xelab tb_s_one -s sim -timescale 1ns/1ps [cwd sim_xsim-sv]|xsim sim -runall [cwd sim_xsim-sv]" \
    "$(tr '\n' '|' < "$FAKE/xsim_calls" | sed 's/|$//')"
S1="$(cksum < "$SHW/reports/sim/s_one.md" 2>/dev/null)"
fake_reset
expect_ok "shared (stand-ins): make sim HDL_TOP=s_two (I2)" shsim HDL_TOP=s_two
expect_eq "shared (stand-ins): s_two has no C++ testbench, its sv ways pass" "PASS| NOT TESTED PASS|" \
    "$(shrow s_two verilator-sv) $(shrow s_two verilator-cpp | cut -d'|' -f1) $(shrow s_two xsim-sv)"
kept "shared (stand-ins): the s_two run left s_one.md unchanged (I3)" "$SHW/reports/sim/s_one.md" "$S1"
expect_grep "shared (stand-ins): verilator-sv of s_two with tb_s_two" '--top-module tb_s_two ' "$FAKE/verilator_calls"
expect_eq "shared (stand-ins): summaries are s_one.md and s_two.md, no SUMMARY.md (C4, I3)" \
    "$(printf '%s\n' s_one.md s_two.md)" "$(cd "$SHW/reports/sim" && ls -A | grep '\.md$' | LC_ALL=C sort)"
expect_eq "shared (stand-ins): logs keep the names <way>.log, the s_two run wrote verilator-sv.log (I3)" "yes|" \
    "$(grep -qx '^EXIT: 0$' "$SHW/reports/sim/verilator-sv.log" 2>/dev/null && grep -q 'tb_s_two' "$SHW/reports/sim/verilator-sv.log" && echo yes || echo no)|$(cd "$SHW/reports/sim" 2>/dev/null && ls -A | grep '\.log$' | grep -vxE '(verilator-sv|verilator-cpp|xsim-sv)\.log')"
expect_eq "shared (stand-ins): build directories keep the names obj_dir/sim_<way> (I3)" "yes|" \
    "$([[ -d "$SHW/obj_dir/sim_verilator-sv" ]] && echo yes || echo no)|$(cd "$SHW/obj_dir" 2>/dev/null && ls -A | grep -vxE 'sim_(verilator-sv|verilator-cpp|xsim-sv)')"
S2="$(cksum < "$SHW/reports/sim/s_two.md" 2>/dev/null)"
fake_reset
expect_ok "shared (stand-ins): make sim HDL_TOP=s_one SIMULATOR=verilator TB=sv" shsim HDL_TOP=s_one SIMULATOR=verilator TB=sv
kept "shared (stand-ins): the s_one run left s_two.md unchanged (I3)" "$SHW/reports/sim/s_two.md" "$S2"
expect_eq "shared (stand-ins): selection works per module" "PASS| NOT TESTED|not selected NOT TESTED|not selected" \
    "$(shresults s_one)"
# I5: the workspace src/tb/common/ is a place of the testbench files.
fake_reset
sh_sim "HDL_FILES_s_one = $SHS_R/s_one.sv" "SIM_TOP_s_one := tb_s_one" \
    'SIM_FILES_s_one = src/tb/s_one/tb_s_one.sv $(RTL_ROOT)/src/tb/common/sv/tb_shared.sv'
expect_ok "shared (stand-ins): a testbench file of the workspace src/tb/common/ (I5)" shsim HDL_TOP=s_one TB=sv
sh_sim

# I2, I5: refused before any tool runs; the summaries stay.
# sh_refused <name> <pattern> <command...>
sh_refused() {
    local name="$1" pat="$2" rb
    shift 2
    fake_reset
    rb="$(sh_simrep)"
    expect_fail "$name" "$pat" "$@"
    expect_eq "  no tool called" "0 0" \
        "$([[ -f "$FAKE/verilator_calls" ]] && echo 1 || echo 0) $([[ -f "$FAKE/xsim_calls" ]] && echo 1 || echo 0)"
    expect_eq "  reports/sim unchanged" "$rb" "$(sh_simrep)"
}
SIM_ENV_UNSET=(-u HDL_TOP -u HDL_FILES -u SIM_TOP -u SIM_FILES -u SIM_CPP_FILES -u SIMULATOR -u TB)
sh_refused "shared: make sim without HDL_TOP refused, the message shows the call (I2)" \
    'make sim HDL_TOP=<module>' shsim
sh_refused "shared: HDL_TOP from the environment refused (I2)" 'HDL_TOP.*command line' \
    env "${SIM_ENV_UNSET[@]}" HDL_TOP=s_one make -C "$SHW" --no-print-directory sim
sh_sim "HDL_TOP := s_one" "HDL_FILES_s_one = $SHS_R/s_one.sv" "SIM_TOP_s_one := tb_s_one" \
    "SIM_FILES_s_one = src/tb/s_one/tb_s_one.sv"
sh_refused "shared: HDL_TOP set in the project Makefile refused (I2)" 'HDL_TOP.*command line' shsim
# CR-2007: the other origins and the empty value, as in lint.
sh_sim "HDL_TOP ?= s_one" "HDL_FILES_s_one = $SHS_R/s_one.sv" "SIM_TOP_s_one := tb_s_one" \
    "SIM_FILES_s_one = src/tb/s_one/tb_s_one.sv"
sh_refused "shared: HDL_TOP set with ?= in the project Makefile refused (I2, CR-2007)" 'HDL_TOP.*command line' shsim
sh_sim "override HDL_TOP := s_one" "HDL_FILES_s_one = $SHS_R/s_one.sv" "SIM_TOP_s_one := tb_s_one" \
    "SIM_FILES_s_one = src/tb/s_one/tb_s_one.sv"
sh_refused "shared: override HDL_TOP in the project Makefile refused, also with HDL_TOP on the command line (I2, CR-2007)" \
    'HDL_TOP.*command line' shsim HDL_TOP=s_one
sh_sim
sh_refused "shared: HDL_TOP from the environment under make -e refused (I2, CR-2007)" 'HDL_TOP.*command line' \
    env "${SIM_ENV_UNSET[@]}" HDL_TOP=s_one make -C "$SHW" --no-print-directory -e sim
sh_refused "shared: make sim HDL_TOP= (empty) refused (I2, CR-2007)" 'make sim HDL_TOP=<module>' shsim HDL_TOP=
sh_refused "shared: a module without HDL_FILES_<module> refused (I2)" 'HDL_FILES_s_none' shsim HDL_TOP=s_none
for t in 1s 's-one' 's.one' 's/one'; do
    sh_refused "shared: malformed module name '$t' refused (I2)" 'HDL_TOP' shsim "HDL_TOP=$t"
done
# D-3 (decision accepted by the Lead): a module named SUMMARY, in any
# letter case, is refused (its summary would be SUMMARY.md, I3); the
# scripts stop when PROJECT_NAME is common and the directory is not, or
# the other way round.
sh_sim "HDL_FILES_SUMMARY = $SHS_R/s_two.sv" "SIM_TOP_SUMMARY := tb_s_two" \
    "SIM_FILES_SUMMARY = src/tb/s_two/tb_s_two.sv" "HDL_FILES_summary = $SHS_R/s_two.sv" \
    "SIM_TOP_summary := tb_s_two" "SIM_FILES_summary = src/tb/s_two/tb_s_two.sv"
for t in SUMMARY summary; do
    sh_refused "shared: module name '$t' refused (D-3, I3)" 'HDL_TOP.*SUMMARY' shsim "HDL_TOP=$t" TB=sv
done
{
    grep -v '^include ' "$TMP/sh_mk.orig" | sed 's/^PROJECT_NAME[[:space:]]*:=.*/PROJECT_NAME := s_two/'
    echo "HDL_TOP   := s_two"
    echo "HDL_FILES  = $SHS_R/s_two.sv"
    echo "SIM_TOP   := tb_s_two"
    echo "SIM_FILES  = src/tb/s_two/tb_s_two.sv"
    grep '^include ' "$TMP/sh_mk.orig"
} > "$SHW/Makefile"
expect_eq "fixture: the shared project directory with PROJECT_NAME s_two" 1 \
    "$(grep -c '^PROJECT_NAME := s_two$' "$SHW/Makefile")"
sh_refused "shared: the directory common with another PROJECT_NAME refused (D-3)" 'PROJECT_NAME.*common' \
    shsim TB=sv
sh_sim
cp "$IP/Makefile" "$TMP/mk.keep_d3"
{
    echo "PROJECT_NAME := common"
    echo "HDL_KIND     := ai"
    echo "HDL_CATEGORY := peripheral"
    echo "HDL_FILES_t_sim = \$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_sim/t_sim.sv"
    echo "SIM_TOP_t_sim  := tb_t_sim"
    echo "SIM_FILES_t_sim = src/tb/t_sim/tb_t_sim.sv"
    echo "include \$(dir \$(abspath \$(lastword \$(MAKEFILE_LIST))))../../../../common/make/ip.mk"
} > "$IP/Makefile"
mkdir -p "$IP/src/tb/t_sim"
cp "$IP/src/tb/tb_t_sim.sv" "$IP/src/tb/t_sim/tb_t_sim.sv"
fake_reset
OB="$(cd "$IP/reports/sim" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)"
expect_fail "ordinary: PROJECT_NAME common in the directory t_sim refused (D-3)" 'PROJECT_NAME.*common' \
    sim HDL_TOP=t_sim TB=sv
expect_eq "  no tool called" "0 0" \
    "$([[ -f "$FAKE/verilator_calls" ]] && echo 1 || echo 0) $([[ -f "$FAKE/xsim_calls" ]] && echo 1 || echo 0)"
expect_eq "  reports/sim unchanged" "$OB" \
    "$(cd "$IP/reports/sim" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)"
rm -rf "$IP/src/tb/t_sim"
cp "$TMP/mk.keep_d3" "$IP/Makefile"
sh_sim "HDL_FILES_s_one = $SHS_R/s_one.sv" "SIM_TOP_s_one := tb_s_one" "SIM_FILES_s_one = src/tb/s_two/tb_s_two.sv"
sh_refused "shared: a testbench file of another module's src/tb/<module>/ refused (I5)" \
    'SIM_FILES(_s_one)?: file outside its place' shsim HDL_TOP=s_one TB=sv
cp "$SHW/src/tb/s_one/tb_s_one.sv" "$SHW/src/tb/tb_flat.sv"
sh_sim "HDL_FILES_s_one = $SHS_R/s_one.sv" "SIM_TOP_s_one := tb_s_one" "SIM_FILES_s_one = src/tb/tb_flat.sv"
sh_refused "shared: a testbench file directly in src/tb/ refused (I5)" \
    'SIM_FILES(_s_one)?: file outside its place' shsim HDL_TOP=s_one TB=sv
rm -f "$SHW/src/tb/tb_flat.sv"
sh_sim "HDL_FILES_s_one = $SHS_R/s_one.sv" "SIM_CPP_FILES_s_one = src/tb/s_two/tb_s_one.cpp"
cp "$SHW/src/tb/s_one/tb_s_one.cpp" "$SHW/src/tb/s_two/tb_s_one.cpp"
sh_refused "shared: a C++ testbench file of another module's src/tb/<module>/ refused (I5)" \
    'SIM_CPP_FILES(_s_one)?: file outside its place' shsim HDL_TOP=s_one TB=cpp
rm -f "$SHW/src/tb/s_two/tb_s_one.cpp"
sh_sim "HDL_FILES_s_one = $TMP/outside/tb_out.sv" "SIM_TOP_s_one := tb_s_one" "SIM_FILES_s_one = src/tb/s_one/tb_s_one.sv"
sh_refused "shared: HDL_FILES_<module> with a file outside the workspace refused like HDL_FILES (I2)" \
    'HDL_FILES(_s_one)?: file outside its place' shsim HDL_TOP=s_one TB=sv
sh_sim
expect_eq "shared: no SUMMARY.md after the refused runs (I3)" no \
    "$([[ -e "$SHW/reports/sim/SUMMARY.md" ]] && echo yes || echo no)"

# SR-2001, CR-2007: reports/sim/<module>.md is tracked; it fails closed
# like SUMMARY.md (a tool line with a path of this workspace or with
# the user name; a symbolic link at its name). The other module's
# summary stays, no SUMMARY.md appears, no temporary file is left.
fake_reset
S1="$(cksum < "$SHW/reports/sim/s_one.md" 2>/dev/null)"
S2="$(cksum < "$SHW/reports/sim/s_two.md" 2>/dev/null)"
sh_tmp_left() { find "$SHW/reports/sim" -name '.*' ! -name .gitkeep -type f | wc -l | tr -d ' '; }
echo "Verilator 9.999 built in $WS/tools" > "$FAKE/version_text"
expect_fail "shared: s_one summary with a path of this workspace fails closed (I3, SR-2001)" \
    's_one\.md not written: it would contain an absolute path' shsim HDL_TOP=s_one
kept "  s_one.md kept (SR-2001)" "$SHW/reports/sim/s_one.md" "$S1"
kept "  s_two.md kept (SR-2001)" "$SHW/reports/sim/s_two.md" "$S2"
expect_eq "  no SUMMARY.md, no temporary file (I3, SR-2001)" "no 0" \
    "$([[ -e "$SHW/reports/sim/SUMMARY.md" ]] && echo yes || echo no) $(sh_tmp_left)"
echo "Verilator 9.999 built by $(id -un)" > "$FAKE/version_text"
expect_fail "shared: s_one summary with the user name fails closed (I3, SR-2001)" \
    's_one\.md not written: it would contain the user name' shsim HDL_TOP=s_one
kept "  s_one.md kept (SR-2001)" "$SHW/reports/sim/s_one.md" "$S1"
kept "  s_two.md kept (SR-2001)" "$SHW/reports/sim/s_two.md" "$S2"
rm -f "$FAKE/version_text"
expect_eq "  no SUMMARY.md, no temporary file (I3, SR-2001)" "no 0" \
    "$([[ -e "$SHW/reports/sim/SUMMARY.md" ]] && echo yes || echo no) $(sh_tmp_left)"
echo "victim" > "$TMP/sh_sim_victim"
mv "$SHW/reports/sim/s_two.md" "$TMP/sh_s_two.keep"
ln -s "$TMP/sh_sim_victim" "$SHW/reports/sim/s_two.md"
fake_reset
expect_fail "shared: reports/sim/s_two.md that is a symbolic link refused (I3, SR-2001)" \
    'Simulation output must not be a symbolic link: reports/sim/s_two\.md' shsim HDL_TOP=s_two
expect_eq "  nothing written through the link (SR-2001)" "victim" "$(cat "$TMP/sh_sim_victim")"
kept "  s_one.md kept (SR-2001)" "$SHW/reports/sim/s_one.md" "$S1"
expect_eq "  no SUMMARY.md, no temporary file (I3, SR-2001)" "no 0" \
    "$([[ -e "$SHW/reports/sim/SUMMARY.md" ]] && echo yes || echo no) $(sh_tmp_left)"
rm -f "$SHW/reports/sim/s_two.md"
mv "$TMP/sh_s_two.keep" "$SHW/reports/sim/s_two.md"

# I12: the kind ai gets no private shared include, also where it
# exists; private and import keep it first (I4). From here on the
# private shared include exists and holds p_only.svh, a header that
# exists nowhere else.
PINC="$WS/src/hdl/private/v_src/common/include"
mkdir -p "$PINC"
printf '`define P_ONLY_W 4\n' > "$PINC/p_only.svh"
fake_reset
expect_ok "I12 shared (stand-ins): make sim HDL_TOP=s_one with the private shared include present" shsim HDL_TOP=s_one
SV_CALL="$(grep -e '--binary' "$FAKE/verilator_calls")"
expect_eq "I12 shared verilator-sv: no private shared include for ai (I12)" \
    "$(printf '%s\n' "$SHS/include" "$SHW/src/tb/s_one")" "$(echo "$SV_CALL" | incdirs_of)"
expect_eq "I12 shared verilator-cpp: no private shared include for ai (I12)" \
    "$(printf '%s\n' "$SHS/include" "$SHW/src/tb/s_one")" "$(grep -e '--cc' "$FAKE/verilator_calls" | incdirs_of)"
expect_grep "I12 shared xsim-sv: no private shared include for ai (I12)" \
    "^xvlog -sv -i $SHS/include -i $SHW/src/tb/s_one $SHS/s_one\\.sv " "$FAKE/xsim_calls"

# I4 in an ordinary IP project (t_sim, ai/peripheral): the common
# include of its kind and category comes before its own include; no
# private shared include for ai (I12; it exists here).
fake_reset
expect_ok "ordinary (stand-ins): make sim with the category common include present" sim TB=sv
SV_CALL="$(grep -e '--binary' "$FAKE/verilator_calls")"
expect_eq "ordinary verilator-sv: include directories category common, own, src/tb; no private shared include (I4, I12)" \
    "$(printf '%s\n' "$SHS/include" "$SRC/include" "$IP/src/tb")" "$(echo "$SV_CALL" | incdirs_of)"
expect_grep "ordinary xsim-sv: include directories category common, own, src/tb; no private shared include (I4, I12)" \
    "^xvlog -sv -i $SHS/include -i $SRC/include -i $IP/src/tb $SRC/t_sim\\.sv " "$FAKE/xsim_calls"
expect_eq "ordinary (stand-ins): the summary is still reports/sim/SUMMARY.md, no <top>.md (I3)" "yes no" \
    "$([[ -f "$SUM" ]] && echo yes || echo no) $([[ -e "$IP/reports/sim/t_sim.md" ]] && echo yes || echo no)"

# I12 with one module in three kinds: t_pa (ai), t_pp (private), t_pi
# (import), each in the category peripheral, whose design includes
# p_only.svh, with an sv and a C++ testbench.
# pinc_ip <kind> <name>
pinc_ip() {
    local k="$1" n="$2"
    local d="$WS/ip_projects/$1/peripheral/$2" s="$WS/src/hdl/$1/v_src/peripheral/$2"
    make -C "$WS" --no-print-directory ip "NAME=$n" CATEGORY=peripheral "KIND=$k" >"$TMP/mk_ip_$n.txt" 2>&1 ||
        return 1
    { echo '`include "p_only.svh"'
      sed -e "s/module t_sim/module $n/" -e 's/\[3:0\]/[`P_ONLY_W-1:0]/' "$SRC/t_sim.sv"; } > "$s/$n.sv"
    mkdir -p "$d/src/tb"
    sed -e "s/tb_t_sim/tb_$n/" -e "s/t_sim u_dut/$n u_dut/" "$IP/src/tb/tb_t_sim.sv" > "$d/src/tb/tb_$n.sv"
    sed -e "s/Vt_sim/V$n/g" "$IP/src/tb/tb_t_sim.cpp" > "$d/src/tb/tb_$n.cpp"
    {
        grep -v -e '^HDL_TOP ' -e '^HDL_FILES ' -e '^SIM_' -e '^include ' "$d/Makefile"
        echo "HDL_TOP   := $n"
        echo "HDL_FILES  = \$(RTL_SRC_DIR)/hdl/$k/v_src/peripheral/$n/$n.sv"
        echo "SIM_TOP   := tb_$n"
        echo "SIM_FILES  = src/tb/tb_$n.sv"
        echo "SIM_CPP_FILES = src/tb/tb_$n.cpp"
        grep '^include ' "$d/Makefile"
    } > "$TMP/mk_$n.full"
    cp "$TMP/mk_$n.full" "$d/Makefile"
}
pdir() { echo "$WS/ip_projects/$1/peripheral/$2"; }
psim() { local d; d="$(pdir "$1" "$2")"; shift 2; make -C "$d" --no-print-directory sim "$@"; }
# prow <kind> <name> <way>: "<result>|<note>" in that project's summary.
prow() {
    awk -F' *[|] *' -v w="$3" '$2 == w { print $4 "|" $5 }' "$(pdir "$1" "$2")/reports/sim/SUMMARY.md" 2>/dev/null
}
expect_ok "fixture: ai project t_pa whose design includes p_only.svh" pinc_ip ai t_pa
expect_ok "fixture: private project t_pp whose design includes p_only.svh" pinc_ip private t_pp
expect_ok "fixture: import project t_pi whose design includes p_only.svh" pinc_ip import t_pi
fake_reset
expect_ok "I12 ordinary ai (stand-ins): make sim of t_pa" psim ai t_pa TB=sv
expect_eq "I12 ordinary ai verilator-sv: category common, own, src/tb; no private shared include (I12)" \
    "$(printf '%s\n' "$SHS/include" "$WS/src/hdl/ai/v_src/peripheral/t_pa/include" "$(pdir ai t_pa)/src/tb")" \
    "$(grep -e '--binary' "$FAKE/verilator_calls" | incdirs_of)"
for kn in private:t_pp import:t_pi; do
    k="${kn%%:*}"; n="${kn#*:}"
    fake_reset
    expect_ok "I12 ordinary $k (stand-ins): make sim of $n" psim "$k" "$n" TB=sv
    expect_eq "I12 ordinary $k verilator-sv: the private shared include first, then own, src/tb (I4)" \
        "$(printf '%s\n' "$PINC" "$WS/src/hdl/$k/v_src/peripheral/$n/include" "$(pdir "$k" "$n")/src/tb")" \
        "$(grep -e '--binary' "$FAKE/verilator_calls" | incdirs_of)"
    expect_grep "I12 ordinary $k xsim-sv: the private shared include first (I4)" \
        "^xvlog -sv -i $PINC -i $WS/src/hdl/$k/v_src/peripheral/$n/include -i $(pdir "$k" "$n")/src/tb " \
        "$FAKE/xsim_calls"
done
# CR-2007, C6, I4: the three-element order "private shared, category
# common, own" in simulation, for private and import.
for kn in private:t_pp import:t_pi; do
    k="${kn%%:*}"; n="${kn#*:}"
    CAT="$WS/src/hdl/$k/v_src/peripheral/common/include"
    mkdir -p "$CAT"
    fake_reset
    expect_ok "ordinary $k (stand-ins): make sim of $n with a category common include" psim "$k" "$n" TB=sv
    expect_eq "ordinary $k verilator-sv: private shared, category common, own, src/tb (C6, I4, CR-2007)" \
        "$(printf '%s\n' "$PINC" "$CAT" "$WS/src/hdl/$k/v_src/peripheral/$n/include" "$(pdir "$k" "$n")/src/tb")" \
        "$(grep -e '--binary' "$FAKE/verilator_calls" | incdirs_of)"
    expect_grep "ordinary $k xsim-sv: private shared, category common, own, src/tb (C6, I4, CR-2007)" \
        "^xvlog -sv -i $PINC -i $CAT -i $WS/src/hdl/$k/v_src/peripheral/$n/include -i $(pdir "$k" "$n")/src/tb " \
        "$FAKE/xsim_calls"
    rmdir "$CAT" "$(dirname "$CAT")" 2>/dev/null
done

# I13 (review CR-2001 c): in a project of the kind ai, make sim refuses
# an HDL_FILES entry (also HDL_FILES_<module>) below src/hdl/private/
# before any tool runs; nothing is written. The same entry is accepted
# in a private and an import project.
I13_PAT='of the kind ai must not name a file below src/hdl/private/'
printf 'module c_prv (input wire logic a_i, output logic y_o);\n    assign y_o = a_i;\nendmodule\n' \
    > "$WS/src/hdl/private/v_src/common/c_prv.sv"
PRV_MK='$(RTL_SRC_DIR)/hdl/private/v_src/common/c_prv.sv'
# p_refused <name> <pattern> <project dir> <make args...>: refused, no
# tool called, reports/sim of that project unchanged.
p_refused() {
    local name="$1" pat="$2" d="$3" rb
    shift 3
    fake_reset
    rb="$(cd "$d/reports/sim" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)"
    expect_fail "$name" "$pat" make -C "$d" --no-print-directory sim "$@"
    expect_eq "  no tool called" "0 0" \
        "$([[ -f "$FAKE/verilator_calls" ]] && echo 1 || echo 0) $([[ -f "$FAKE/xsim_calls" ]] && echo 1 || echo 0)"
    expect_eq "  reports/sim unchanged" "$rb" \
        "$(cd "$d/reports/sim" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)"
}
p_refused "I13 ordinary ai: HDL_FILES with a file of src/hdl/private/ refused (A7, I13)" "$I13_PAT" "$(pdir ai t_pa)" \
    TB=sv "HDL_FILES=\$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_pa/t_pa.sv $PRV_MK"
p_refused "I13 ordinary ai: a path that climbs from src/hdl/ai/ into src/hdl/private/ refused (A7, I13)" "$I13_PAT" \
    "$(pdir ai t_pa)" TB=sv \
    "HDL_FILES=\$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_pa/t_pa.sv \$(RTL_SRC_DIR)/hdl/ai/../private/v_src/common/c_prv.sv"
# Boundary: a directory link below src/hdl/ai/ into src/hdl/private/;
# the check uses the physical path.
ln -s ../../../private/v_src/common "$WS/src/hdl/ai/v_src/peripheral/i13_lnk"
p_refused "I13 ordinary ai: a file reached through a directory link from src/hdl/ai/ into src/hdl/private/ refused (A7, I13)" \
    "$I13_PAT" "$(pdir ai t_pa)" TB=sv \
    "HDL_FILES=\$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_pa/t_pa.sv \$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/i13_lnk/c_prv.sv"
rm -f "$WS/src/hdl/ai/v_src/peripheral/i13_lnk"
sh_sim "HDL_FILES_s_one = $SHS_R/s_one.sv $PRV_MK" "SIM_TOP_s_one := tb_s_one" \
    "SIM_FILES_s_one = src/tb/s_one/tb_s_one.sv"
p_refused "I13 shared ai: HDL_FILES_<module> with a file of src/hdl/private/ refused (A7, I13)" "$I13_PAT" "$SHW" \
    HDL_TOP=s_one TB=sv
sh_sim
for kn in private:t_pp import:t_pi; do
    k="${kn%%:*}"; n="${kn#*:}"
    fake_reset
    expect_ok "I13 ordinary $k: the same file accepted (I4, I13)" \
        psim "$k" "$n" TB=sv "HDL_FILES=\$(RTL_SRC_DIR)/hdl/$k/v_src/peripheral/$n/$n.sv $PRV_MK"
    expect_grep "  the file is on the verilator-sv call (I13)" " $WS/src/hdl/private/v_src/common/c_prv\\.sv " \
        "$FAKE/verilator_calls"
done

# I14 (review CR-2003): a SIM_ARG_* value on the make command line stops
# make sim before any tool runs; no summary changes. In the
# environment the value of ip.mk wins, as before.
# i14_pat <name>: the refusal of ip.mk for that variable.
i14_pat() { printf '%s cannot be given on the make command line' "$1"; }
for v in SIM_ARG_PROJECT SIM_ARG_SHARED SIM_ARG_KIND SIM_ARG_TOP SIM_ARG_FILES SIM_ARG_TB_TOP SIM_ARG_TB_FILES \
    SIM_ARG_CPP_FILES SIM_ARG_DEFINES SIM_ARG_INCDIRS SIM_ARG_SIMULATOR SIM_ARG_TB; do
    p_refused "I14 shared: $v on the make command line refused (I14)" "$(i14_pat "$v")" "$SHW" HDL_TOP=s_one "$v=s_two"
done
p_refused "I14 ordinary ai: SIM_ARG_INCDIRS with the private shared include refused (I12, I14)" \
    "$(i14_pat SIM_ARG_INCDIRS)" "$(pdir ai t_pa)" "SIM_ARG_INCDIRS=$PINC"
p_refused "I14 ordinary private: SIM_ARG_TB_TOP on the make command line refused (I14)" \
    "$(i14_pat SIM_ARG_TB_TOP)" "$(pdir private t_pp)" SIM_ARG_TB_TOP=tb_x
S1="$(cksum < "$SHW/reports/sim/s_one.md" 2>/dev/null)"
S2="$(cksum < "$SHW/reports/sim/s_two.md" 2>/dev/null)"
fake_reset
expect_ok "I14 shared: SIM_ARG_TOP and SIM_ARG_TB_TOP of s_two in the environment, the values of ip.mk win (I14)" \
    env "${SIM_ENV_UNSET[@]}" SIM_ARG_TOP=s_two SIM_ARG_TB_TOP=tb_s_two \
    make -C "$SHW" --no-print-directory sim HDL_TOP=s_one TB=sv SIMULATOR=verilator
expect_grep "  the testbench top is tb_s_one (I14)" '--top-module tb_s_one ' "$FAKE/verilator_calls"
kept "  s_two.md unchanged (I3, I14)" "$SHW/reports/sim/s_two.md" "$S2"
fake_reset
expect_ok "I14 shared: the same under make -e (I14)" \
    env "${SIM_ENV_UNSET[@]}" SIM_ARG_TOP=s_two SIM_ARG_TB_TOP=tb_s_two \
    make -C "$SHW" --no-print-directory -e sim HDL_TOP=s_one TB=sv SIMULATOR=verilator
expect_grep "  the testbench top is tb_s_one (I14)" '--top-module tb_s_one ' "$FAKE/verilator_calls"
kept "  s_two.md unchanged (I3, I14)" "$SHW/reports/sim/s_two.md" "$S2"
# The same module as a module of the ai shared project.
{ echo '`include "p_only.svh"'
  sed -e 's/module t_sim/module s_pinc/' -e 's/\[3:0\]/[`P_ONLY_W-1:0]/' "$SRC/t_sim.sv"; } > "$SHS/s_pinc.sv"
mkdir -p "$SHW/src/tb/s_pinc"
sed -e 's/tb_t_sim/tb_s_pinc/' -e 's/t_sim u_dut/s_pinc u_dut/' "$IP/src/tb/tb_t_sim.sv" > "$SHW/src/tb/s_pinc/tb_s_pinc.sv"
SH_PINC=("HDL_FILES_s_pinc = $SHS_R/s_pinc.sv" "SIM_TOP_s_pinc := tb_s_pinc"
    "SIM_FILES_s_pinc = src/tb/s_pinc/tb_s_pinc.sv")

# I15 (review CR-2101): a project below ip_projects/ai/ is a project of
# the kind ai whatever kind value it gets; run_sim.sh refuses, before
# any tool runs, a design file and an include directory whose physical
# path is below src/hdl/private/. No make variable (HDL_KIND,
# SIM_INCDIRS, SIM_INCDIR_CANDIDATES, LINT_INCDIR_CANDIDATES; command
# line, or the environment with make -e) brings private code or
# headers into an ai project, so no PASS reaches its tracked summary.
# Projects below ip_projects/private/ and ip_projects/import/ are
# unaffected.
# The refusals of run_sim.sh for a project below ip_projects/ai/ with
# the kind value <k> (ai: I13 wording; private or import: I15 wording).
i15_why() { if [[ "$1" == ai ]]; then echo 'of the kind ai'; else echo "below ip_projects/ai/ \\(HDL_KIND $1\\)"; fi; }
i15_file_pat() { echo "HDL_FILES of a project $(i15_why "$1") must not name a file below src/hdl/private/"; }
i15_inc_pat() { echo "Include directory of a project $(i15_why "$1") must not be in src/hdl/private/"; }
# Both a file and an include directory are private: either refusal.
i15_any_pat() { echo "($(i15_file_pat "$1")|$(i15_inc_pat "$1"))"; }
PA_D="$(pdir ai t_pa)"
PA_F="\$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_pa/t_pa.sv"
expect_ok "fixture: the ai project t_pa has a summary before the I15 rows" test -f "$PA_D/reports/sim/SUMMARY.md"
# s15_refused <name> <pattern> <project dir> <command...>: refused, no
# tool called, reports/sim of that project unchanged.
s15_refused() {
    local name="$1" pat="$2" d="$3" rb
    shift 3
    fake_reset
    rb="$(cd "$d/reports/sim" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)"
    expect_fail "$name" "$pat" "$@"
    expect_eq "  no tool called" "0 0" \
        "$([[ -f "$FAKE/verilator_calls" ]] && echo 1 || echo 0) $([[ -f "$FAKE/xsim_calls" ]] && echo 1 || echo 0)"
    expect_eq "  reports/sim unchanged" "$rb" \
        "$(cd "$d/reports/sim" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done)"
}
for k in private import; do
    s15_refused "I15 ordinary ai: make sim HDL_KIND=$k, t_pa includes p_only.svh, refused (A7, I12, I15)" \
        "$(i15_inc_pat "$k")" "$PA_D" psim ai t_pa TB=sv "HDL_KIND=$k"
    s15_refused "I15 ordinary ai: make sim HDL_KIND=$k with a file of src/hdl/private/ refused (A7, I15)" \
        "$(i15_any_pat "$k")" "$PA_D" psim ai t_pa TB=sv "HDL_KIND=$k" "HDL_FILES=$PA_F $PRV_MK"
done
for v in SIM_INCDIRS SIM_INCDIR_CANDIDATES LINT_INCDIR_CANDIDATES; do
    s15_refused "I15 ordinary ai: $v=<private shared include> on the command line refused (A7, I12, I15)" \
        "$(i15_inc_pat ai)" "$PA_D" psim ai t_pa TB=sv "$v=$PINC"
done
for v in SIM_INCDIRS SIM_INCDIR_CANDIDATES; do
    s15_refused "I15 ordinary ai: $v=<private shared include> from the environment with make -e refused (A7, I12, I15)" \
        "$(i15_inc_pat ai)" "$PA_D" env "${SIM_ENV_UNSET[@]}" "$v=$PINC" make -C "$PA_D" --no-print-directory -e sim TB=sv
done
# The shared project of ai/peripheral, module s_pinc.
sh_sim "${SH_PINC[@]}"
s15_refused "I15 shared ai: make sim HDL_KIND=private HDL_TOP=s_pinc refused (A7, I12, I15)" \
    "$(i15_inc_pat private)" "$SHW" shsim HDL_TOP=s_pinc TB=sv HDL_KIND=private
s15_refused "I15 shared ai: SIM_INCDIRS=<private shared include> HDL_TOP=s_pinc refused (A7, I12, I15)" \
    "$(i15_inc_pat ai)" "$SHW" shsim HDL_TOP=s_pinc TB=sv "SIM_INCDIRS=$PINC"
sh_sim
# Direct calls of run_sim.sh: the place decides, also with the kind
# value private.
# sim_call <VAR=value>...: run_sim.sh with the variables that ip.mk
# exports (defaults: the private project t_pp, Verilator, sv
# testbench), then the given ones.
PP_D="$(pdir private t_pp)"
sim_call() {
    env SIM_ARG_PROJECT="$PP_D" SIM_ARG_SHARED= SIM_ARG_KIND=private SIM_ARG_TOP=t_pp \
        SIM_ARG_FILES="$WS/src/hdl/private/v_src/peripheral/t_pp/t_pp.sv" SIM_ARG_TB_TOP=tb_t_pp \
        SIM_ARG_TB_FILES="$PP_D/src/tb/tb_t_pp.sv" SIM_ARG_CPP_FILES= SIM_ARG_DEFINES= SIM_ARG_INCDIRS="$PINC" \
        SIM_ARG_SIMULATOR=verilator SIM_ARG_TB=sv "$@" "$WS/common/scripts/run_sim.sh"
}
# pa_call <VAR=value>...: the same for the ai project t_pa.
pa_call() {
    sim_call SIM_ARG_PROJECT="$PA_D" SIM_ARG_TOP=t_pa SIM_ARG_FILES="$WS/src/hdl/ai/v_src/peripheral/t_pa/t_pa.sv" \
        SIM_ARG_TB_TOP=tb_t_pa SIM_ARG_TB_FILES="$PA_D/src/tb/tb_t_pa.sv" SIM_ARG_INCDIRS= "$@"
}
s15_refused "I15 direct call: kind value private at the place ip_projects/ai/, the private shared include refused (A7, I15)" \
    "$(i15_inc_pat private)" "$PA_D" pa_call SIM_ARG_KIND=private SIM_ARG_INCDIRS="$PINC"
s15_refused "I15 direct call: kind value import at the place ip_projects/ai/, a file of src/hdl/private/ refused (A7, I15)" \
    "$(i15_file_pat import)" "$PA_D" pa_call SIM_ARG_KIND=import \
    SIM_ARG_FILES="$WS/src/hdl/ai/v_src/peripheral/t_pa/t_pa.sv $WS/src/hdl/private/v_src/common/c_prv.sv"
# Controls: private and import projects keep the private file and
# include; an ai project with ai files and the ai category include
# passes.
for kn in private:t_pp import:t_pi; do
    k="${kn%%:*}"; n="${kn#*:}"
    fake_reset
    expect_ok "I15 control: $k project with a file of src/hdl/private/ and the private shared include PASS (I4, I15)" \
        psim "$k" "$n" TB=sv "HDL_FILES=\$(RTL_SRC_DIR)/hdl/$k/v_src/peripheral/$n/$n.sv $PRV_MK"
    expect_eq "  verilator-sv lists the private shared include first (I4)" "$PINC" \
        "$(grep -e '--binary' "$FAKE/verilator_calls" | incdirs_of | head -n 1)"
done
fake_reset
expect_ok "I15 control: private project with SIM_INCDIRS=<private shared include> on the command line PASS (I15)" \
    psim private t_pp TB=sv "SIM_INCDIRS=$PINC"
fake_reset
expect_ok "I15 control: ai project with ai files only and the ai category include PASS (I12, I15)" psim ai t_pa TB=sv
expect_eq "  verilator-sv: category common, own, src/tb; no private shared include (I12)" \
    "$(printf '%s\n' "$SHS/include" "$WS/src/hdl/ai/v_src/peripheral/t_pa/include" "$PA_D/src/tb")" \
    "$(grep -e '--binary' "$FAKE/verilator_calls" | incdirs_of)"
fake_reset
expect_ok "I15 control: direct call, kind value private at a private place with a private file and include PASS (I15)" \
    sim_call SIM_ARG_FILES="$WS/src/hdl/private/v_src/peripheral/t_pp/t_pp.sv $WS/src/hdl/private/v_src/common/c_prv.sv"
expect_grep "  the private file is on the verilator-sv call (I15)" " $WS/src/hdl/private/v_src/common/c_prv\\.sv " \
    "$FAKE/verilator_calls"

# CR-2105: src/hdl/private as a symbolic link to another directory of
# the same workspace: a file named through the link or by its physical
# path, and the include by its physical path, are refused in an ai
# project. The fixture uses absolute paths below the temporary
# workspace only.
mv "$WS/src/hdl/private" "$WS/priv_real"
ln -s "$WS/priv_real" "$WS/src/hdl/private"
s15_refused "CR-2105 ordinary ai: src/hdl/private is a link; a file named through it refused (A7, I13, CR-2105)" \
    "$I13_PAT" "$PA_D" psim ai t_pa TB=sv "HDL_FILES=$PA_F $PRV_MK"
s15_refused "CR-2105 ordinary ai: src/hdl/private is a link; the file named by its physical path refused (A7, I13, CR-2105)" \
    "$I13_PAT" "$PA_D" psim ai t_pa TB=sv "HDL_FILES=$PA_F $WS/priv_real/v_src/common/c_prv.sv"
s15_refused "CR-2105 direct call: src/hdl/private is a link; its include by the physical path refused (A7, I15, CR-2105)" \
    "$(i15_inc_pat ai)" "$PA_D" pa_call SIM_ARG_KIND=ai SIM_ARG_INCDIRS="$WS/priv_real/v_src/common/include"
rm -f "$WS/src/hdl/private"
mv "$WS/priv_real" "$WS/src/hdl/private"
expect_ok "fixture: src/hdl/private restored as a directory (CR-2105)" \
    test -d "$WS/src/hdl/private/v_src/common" -a ! -L "$WS/src/hdl/private"

# CR-2102: the fail-closed checks of the kind and shared values that
# ip.mk passes; only a direct call reaches them. No tool runs, the
# reports stay.
for kv in '' AI 'ai ' Ai; do
    s15_refused "CR-2102 direct call: SIM_ARG_KIND '$kv' refused" "Invalid SIM_ARG_KIND: '$kv'" "$PP_D" \
        sim_call "SIM_ARG_KIND=$kv"
done
s15_refused "CR-2102 direct call: SIM_ARG_SHARED 2 refused" "Invalid SIM_ARG_SHARED: '2'" "$PP_D" \
    sim_call SIM_ARG_SHARED=2

if [[ $HAVE_VL -eq 1 ]]; then
    tool_env
    expect_ok "shared (Verilator): s_one passes in both ways (header of the category common include)" \
        shsim HDL_TOP=s_one SIMULATOR=verilator
    expect_eq "shared (Verilator): s_one results" "PASS| PASS| NOT TESTED|not selected" "$(shresults s_one)"
    expect_fail "shared (Verilator): s_two with a failing check" 'Simulation FAIL' \
        shsim HDL_TOP=s_two SIMULATOR=verilator SIM_DEFINES=TB_BREAK
    expect_eq "shared (Verilator): s_two sv way fails" "FAIL|SIM_RESULT: FAIL line" "$(shrow s_two verilator-sv)"
    expect_eq "shared (Verilator): s_one.md kept its results (I3)" "PASS| PASS| NOT TESTED|not selected" "$(shresults s_one)"
    # I12 with Verilator: the ai module does not find the header of the
    # private shared include (as in a clone); private and import do.
    expect_fail "I12 ordinary ai (Verilator): t_pa does not find the private shared header (A7, I12)" \
        'Simulation FAIL' psim ai t_pa SIMULATOR=verilator
    expect_eq "  verilator-sv and verilator-cpp FAIL (I12)" "FAIL FAIL" \
        "$(prow ai t_pa verilator-sv | cut -d'|' -f1) $(prow ai t_pa verilator-cpp | cut -d'|' -f1)"
    expect_grep "  the log names the missing p_only.svh (I12)" "Cannot find include file.*p_only\\.svh" \
        "$(pdir ai t_pa)/reports/sim/verilator-sv.log"
    for kn in private:t_pp import:t_pi; do
        k="${kn%%:*}"; n="${kn#*:}"
        expect_ok "I12 ordinary $k (Verilator): $n finds the private shared header (I4)" \
            psim "$k" "$n" SIMULATOR=verilator
        expect_eq "  $n results (I4)" "PASS| PASS|" "$(prow "$k" "$n" verilator-sv) $(prow "$k" "$n" verilator-cpp)"
    done
    sh_sim "${SH_PINC[@]}"
    expect_fail "I12 shared ai (Verilator): s_pinc does not find the private shared header (A7, I12)" \
        'Simulation FAIL' shsim HDL_TOP=s_pinc SIMULATOR=verilator TB=sv
    expect_grep "  the log names the missing p_only.svh (I12)" "Cannot find include file.*p_only\\.svh" \
        "$SHW/reports/sim/verilator-sv.log"
    sh_sim
else
    not_tested "shared: s_one and s_two with Verilator" Verilator
    not_tested "I12: ai (ordinary, shared) does not find a private shared header; private and import do" Verilator
fi
if [[ $HAVE_VV -eq 1 ]]; then
    tool_env
    expect_ok "shared (xsim): s_one passes (header of the category common include)" shsim HDL_TOP=s_one SIMULATOR=xsim
    expect_eq "shared (xsim): s_one result" "PASS|" "$(shrow s_one xsim-sv)"
    expect_fail "I12 ordinary ai (xsim): t_pa does not find the private shared header (A7, I12)" \
        'Simulation FAIL' psim ai t_pa SIMULATOR=xsim
    expect_eq "  xsim-sv FAIL (I12)" "FAIL" "$(prow ai t_pa xsim-sv | cut -d'|' -f1)"
    expect_ok "I12 ordinary private (xsim): t_pp finds the private shared header (I4)" psim private t_pp SIMULATOR=xsim
    expect_eq "  t_pp xsim-sv PASS (I4)" "PASS|" "$(prow private t_pp xsim-sv)"
    sh_sim "${SH_PINC[@]}"
    expect_fail "I12 shared ai (xsim): s_pinc does not find the private shared header (A7, I12)" \
        'Simulation FAIL' shsim HDL_TOP=s_pinc SIMULATOR=xsim
    sh_sim
else
    not_tested "shared: s_one with the Vivado simulator" "Vivado simulator"
    not_tested "I12: ai does not find a private shared header with xsim; private does" "Vivado simulator"
fi
fake_env

# ============================================================
# Private Root Itself and Resolve Failure (part L: J9, CR-2202)
# ============================================================
# The ai project t_pa of the temporary workspace (outside git): the
# private root itself as an include directory is refused; when
# src/hdl/private/ cannot be entered, the ai check fails closed
# before any tool runs.

s15_refused "CR-2202 ordinary ai: SIM_INCDIRS=<src/hdl/private itself> refused (A7, I15, J9)" \
    "$(i15_inc_pat ai)" "$PA_D" psim ai t_pa TB=sv "SIM_INCDIRS=$WS/src/hdl/private"
s15_refused "CR-2202 ordinary ai: SIM_INCDIRS=<src/hdl/private/ with a trailing slash> refused (A7, I15, J9)" \
    "$(i15_inc_pat ai)" "$PA_D" psim ai t_pa TB=sv "SIM_INCDIRS=$WS/src/hdl/private/"
if [[ "$(id -u)" == 0 ]]; then
    not_tested "CR-2202 resolve failure: src/hdl/private/ that cannot be entered" "a user other than root"
else
    chmod 000 "$WS/src/hdl/private"
    s15_refused "CR-2202 ordinary ai: src/hdl/private/ cannot be entered: refused before any tool runs (A7, I15, J9)" \
        '\[ERROR\] Cannot resolve src/hdl/private/ of the workspace' "$PA_D" psim ai t_pa TB=sv
    chmod 755 "$WS/src/hdl/private"
fi
fake_reset
expect_ok "CR-2202 control: the ai project t_pa PASS" psim ai t_pa TB=sv

# ============================================================
# Encrypted Files: the Way xsim-enc (part S-4: X1 to X6)
# ============================================================
# The private project t_enc (category peripheral): the plain design
# t_enc.sv includes t_enc_defs.svh (the IP's own include/) and
# t_cmn.svh (the include/ of the category common place) and uses the
# submodule sub/t_enc_sub.v and the shared module c_enc_add.sv of the
# category common place; the VHDL entity t_enc_v.vhd is instantiated
# by the testbench (TB_ENC_VHD). xsim-enc takes the design from
# src/hdl/enc/{v_src,vhd_src}/peripheral/t_enc/ (ENC_IPS
# peripheral/t_enc), the shared module and the shared headers plain,
# and leaves out the IP's own plain files and include/. The stand-in
# rows use fake envelopes (a begin_protected first line); the tool rows
# encrypt the fixture with make encryption.

EP="$WS/ip_projects/private/peripheral/t_enc"
ES="$WS/src/hdl/private/v_src/peripheral/t_enc"
ESH="$WS/src/hdl/private/vhd_src/peripheral/t_enc"
ECAT="$WS/src/hdl/private/v_src/peripheral/common"
EV="$WS/src/hdl/enc/v_src/peripheral/t_enc"
EH="$WS/src/hdl/enc/vhd_src/peripheral/t_enc"
ESUM="$EP/reports/sim/SUMMARY.md"
EUSED="encrypted: 3 files of 2 directories; plain shared: 1 file; plain left out: 2 files"
esim() { make -C "$EP" --no-print-directory sim "$@"; }
# erow <way>: "<result>|<note>" in the summary of t_enc.
erow() { awk -F' *[|] *' -v w="$1" '$2 == w { print $4 "|" $5 }' "$ESUM" 2>/dev/null; }
eresults() { printf '%s %s %s %s' "$(erow verilator-sv)" "$(erow verilator-cpp)" "$(erow xsim-sv)" "$(erow xsim-enc)"; }
# The calls of the Vivado simulator stand-ins, joined with |.
ecalls() { tr '\n' '|' < "$FAKE/xsim_calls" 2>/dev/null | sed 's/|$//'; }
xsim_called() { if [[ -f "$FAKE/xsim_calls" ]]; then echo 1; else echo 0; fi; }
# fake_envelope <file> [<prefix>]: a stand-in for an encrypted file.
fake_envelope() {
    local p="${2:-\`pragma protect}"
    mkdir -p "$(dirname "$1")" &&
        printf '%s begin_protected\n%s data_block\nU1RBTkQtSU4=\n%s end_protected\n' "$p" "$p" "$p" > "$1"
}
estray() {
    (cd "$EP" && ls | grep -v -e '^Makefile$' -e '^README.md$' -e '^TREE.md$' -e '^docs$' -e '^obj_dir$' \
        -e '^package$' -e '^reports$' -e '^src$' -e '^vivado$' | tr '\n' ' ')
}

fake_env
expect_ok "S-4 fixture: make ip NAME=t_enc CATEGORY=peripheral KIND=private" \
    make -C "$WS" --no-print-directory ip NAME=t_enc CATEGORY=peripheral KIND=private
expect_grep "  the project Makefile names its encrypted files in ENC_IPS (make ip)" '^ENC_IPS := peripheral/t_enc$' \
    "$EP/Makefile"
# The shared project of the category (kind private) for CR-23002.
ECP="$WS/ip_projects/private/peripheral/common"
expect_ok "S-4 fixture: make ip NAME=common CATEGORY=peripheral KIND=private" \
    make -C "$WS" --no-print-directory ip NAME=common CATEGORY=peripheral KIND=private
mkdir -p "$ES/sub" "$ES/include" "$ESH" "$ECAT/include" "$EP/src/tb" "$WS/src/tb/common/include"
echo '`define RTL_SIM' > "$WS/src/tb/common/include/sim.svh"
cat > "$ES/t_enc.sv" <<'EOF'
`timescale 1ns/1ps
`include "t_cmn.svh"
`include "t_enc_defs.svh"
module t_enc (
    input  wire logic       clk,
    input  wire logic       rstn,
    input  wire logic       en_i,
    output logic [7:0]      cnt_o,
    output logic            sim_o
);
    logic [7:0] enc_hidden;
    logic [7:0] enc_nxt;
    t_enc_sub #(.STEP(`T_ENC_STEP)) u_sub (.a_i(enc_hidden), .y_o(enc_nxt));
    c_enc_add #(.K(`T_CMN_ADD)) u_add (.a_i(enc_hidden), .y_o(cnt_o));
    always_ff @(posedge clk or negedge rstn)
        if (!rstn)     enc_hidden <= `D_FF '0;
        else if (en_i) enc_hidden <= `D_FF enc_nxt;
`ifdef RTL_SIM
    assign sim_o = 1'b1;
`else
    assign sim_o = 1'b0;
`endif
endmodule
EOF
cat > "$ES/include/t_enc_defs.svh" <<'EOF'
`ifndef T_ENC_DEFS_SVH
`define T_ENC_DEFS_SVH
`define T_ENC_STEP 1
`endif
EOF
cat > "$ES/sub/t_enc_sub.v" <<'EOF'
`timescale 1ns/1ps
module t_enc_sub #(parameter STEP = 1) (
    input  wire [7:0] a_i,
    output wire [7:0] y_o
);
    assign y_o = a_i + STEP;
endmodule
EOF
cat > "$ESH/t_enc_v.vhd" <<'EOF'
library ieee;
use ieee.std_logic_1164.all;
entity t_enc_v is
    port (clk : in std_logic; d_i : in std_logic; q_o : out std_logic);
end entity;
architecture rtl of t_enc_v is
    signal enc_v_hidden : std_logic := '0';
begin
    process (clk) begin
        if rising_edge(clk) then enc_v_hidden <= d_i; end if;
    end process;
    q_o <= enc_v_hidden;
end architecture;
EOF
cat > "$ECAT/include/t_cmn.svh" <<'EOF'
`ifndef T_CMN_SVH
`define T_CMN_SVH
`define T_CMN_ADD 2
`ifndef D_FF
`define D_FF
`endif
`endif
EOF
cat > "$ECAT/c_enc_add.sv" <<'EOF'
`timescale 1ns/1ps
module c_enc_add #(parameter int unsigned K = 1) (
    input  wire logic [7:0] a_i,
    output logic [7:0]      y_o
);
    assign y_o = a_i + 8'(K);
endmodule
EOF
cat > "$EP/src/tb/tb_t_enc.sv" <<'EOF'
`timescale 1ns/1ps
module tb_t_enc;
    logic       clk  = 1'b0;
    logic       rstn = 1'b0;
    logic       en   = 1'b0;
    logic [7:0] cnt;
    logic       sim_flag;
    int         errors = 0;
`ifdef TB_WRAP
    t_enc_wrapper u_wrap (.clk(clk), .rstn(rstn), .en_i(en), .cnt_o(cnt), .sim_o(sim_flag));
`else
    t_enc u_dut (.clk(clk), .rstn(rstn), .en_i(en), .cnt_o(cnt), .sim_o(sim_flag));
`endif
`ifdef TB_ENC_VHD
    logic       v;
    t_enc_v u_vhd (.clk(clk), .d_i(en), .q_o(v));
`endif
    always #5 clk = ~clk;
    initial begin
        #12 rstn = 1'b1;
        @(negedge clk) en = 1'b1;
        repeat (5) @(negedge clk);
`ifdef TB_WRAP
        $display("SIM_PEEK: %0d", tb_t_enc.u_wrap.u_t_enc.enc_hidden);
        if (tb_t_enc.u_wrap.u_t_enc.enc_hidden !== 8'd5) errors++;
`else
        $display("SIM_PEEK: %0d", tb_t_enc.u_dut.enc_hidden);
        if (tb_t_enc.u_dut.enc_hidden !== 8'd5) errors++;
`endif
        if (cnt !== 8'd7) errors++;
        if (sim_flag !== 1'b1) errors++;
`ifdef TB_ENC_VHD
        $display("SIM_PEEK_V: %0b", tb_t_enc.u_vhd.enc_v_hidden);
        if (v !== 1'b1 || tb_t_enc.u_vhd.enc_v_hidden !== 1'b1) errors++;
`endif
`ifdef TB_BREAK
        errors++;
`endif
        if (errors == 0) $display("SIM_RESULT: PASS");
        else             $display("SIM_RESULT: FAIL %0d errors", errors);
        $finish;
    end
endmodule
EOF
cp "$EP/Makefile" "$TMP/enc_mk.orig"
# eset <line>...: the project Makefile of t_enc with these lines before
# its include line.
eset() {
    {
        grep -v -e '^include ' -e '^ENC_IPS' "$TMP/enc_mk.orig"
        printf '%s\n' "$@"
        grep '^include ' "$TMP/enc_mk.orig"
    } > "$EP/Makefile"
}
E_BASE=('HDL_TOP   := t_enc'
    'HDL_FILES  = $(RTL_SRC_DIR)/hdl/private/v_src/peripheral/common/c_enc_add.sv $(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_enc/sub/t_enc_sub.v $(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_enc/t_enc.sv'
    'SIM_TOP   := tb_t_enc'
    'SIM_FILES  = src/tb/tb_t_enc.sv')
E_ENC='ENC_IPS := peripheral/t_enc'
eset "${E_BASE[@]}"

# X4, X5: without results the way is NOT TESTED; the present ways run.
# A private project without ENC_IPS takes the default of make ip,
# <category>/<ip_name>; an empty ENC_IPS on the command line takes none.
E_DEF_NONE="no numbered result in src/hdl/enc/ for the ENC_IPS entry peripheral/t_enc (the default: the project Makefile names no ENC_IPS)"
fake_reset
expect_ok "S-4 X4 (stand-ins): no ENC_IPS line, no results, all ways" esim
expect_eq "  xsim-enc is NOT TESTED for the default entry; the present ways ran (X1, X4)" \
    "PASS| NOT TESTED|SIM_CPP_FILES is empty PASS| NOT TESTED|$E_DEF_NONE" "$(eresults)"
expect_fail "S-4 X4 (stand-ins): no ENC_IPS line, no results, SRC=enc alone is an error" \
    "xsim-enc: no numbered result in src/hdl/enc/ for the ENC_IPS entry peripheral/t_enc \\(the default: the project Makefile names no ENC_IPS\\)\\.$" \
    esim SRC=enc
fake_reset
expect_ok "S-4 X4 (stand-ins): ENC_IPS empty on the make command line, all ways" esim ENC_IPS=
expect_eq "  xsim-enc is NOT TESTED: ENC_IPS is empty (no default)" "NOT TESTED|ENC_IPS is empty" "$(erow xsim-enc)"
expect_fail "S-4 X4 (stand-ins): ENC_IPS empty on the make command line, SRC=enc alone is an error" \
    'xsim-enc: ENC_IPS is empty\.$' esim SRC=enc ENC_IPS=

# The fake encrypted files of t_enc in byte order: u_t_enc_001.v
# (sub/t_enc_sub.v), u_t_enc_002.sv (t_enc.sv), the header
# include/t_enc_defs.svh, the VHDL result u_t_enc_001.vhd, and a file
# without an HDL extension (not read).
fake_envelope "$EV/u_t_enc_001.v"
fake_envelope "$EV/u_t_enc_002.sv"
fake_envelope "$EV/include/t_enc_defs.svh"
fake_envelope "$EH/u_t_enc_001.vhd" '`protect'
printf 'top t_enc\n' > "$EV/u_t_enc_top.conf"
# The default entry of a private project without ENC_IPS (also with
# an empty line, as make ip takes it); none for the kind import, and
# none when the default is no name that make encryption takes.
for line in '' 'ENC_IPS :='; do
    eset "${E_BASE[@]}" ${line:+"$line"}
    fake_reset
    expect_ok "S-4 X2 (stand-ins): make sim SRC=enc, the project Makefile with '$line'" esim SRC=enc
    expect_eq "  the default peripheral/t_enc is taken and said in the note" \
        "PASS|ENC_IPS default peripheral/t_enc; $EUSED" "$(erow xsim-enc)"
done
eset "${E_BASE[@]}"
expect_fail "S-4 X2 (stand-ins): no ENC_IPS line, the kind import: no default" 'xsim-enc: ENC_IPS is empty\.$' \
    esim SRC=enc HDL_KIND=import
expect_fail "S-4 X2 (stand-ins): no ENC_IPS line, a default name that make encryption does not take" \
    "xsim-enc: ENC_IPS is empty, and the default peripheral/src is no entry that make encryption takes" \
    esim SRC=enc PROJECT_NAME=src
eset "${E_BASE[@]}" "$E_ENC"
fake_reset
expect_ok "S-4 X2 (stand-ins): make sim SRC=enc" esim SRC=enc
cp "$OUT" "$TMP/enc_out.txt"
expect_eq "  xvlog (the encrypted include directories first, then shared code and the testbench; sim.svh, the shared module, the encrypted files in byte order, the testbench), xvhdl, xelab, xsim in sim_xsim-enc; the IP's own plain files and include/ left out (X2, X3)" \
    "xvlog -sv -i $EV -i $EV/include -i $PINC -i $ECAT/include -i $WS/src/tb/common/include -i $EP/src/tb $WS/src/tb/common/include/sim.svh $ECAT/c_enc_add.sv $EV/u_t_enc_001.v $EV/u_t_enc_002.sv $EP/src/tb/tb_t_enc.sv [cwd sim_xsim-enc]|xvhdl $EH/u_t_enc_001.vhd [cwd sim_xsim-enc]|xelab tb_t_enc -s sim -timescale 1ns/1ps [cwd sim_xsim-enc]|xsim sim -runall [cwd sim_xsim-enc]" \
    "$(ecalls)"
expect_eq "  only xsim-enc ran; its note counts what it used (X3, X5)" \
    "NOT TESTED|not selected NOT TESTED|not selected NOT TESTED|not selected PASS|$EUSED" "$(eresults)"
expect_grep "  the output counts the include directories (X3)" \
    '^\[INFO\] xsim-enc: include directories: 2 of the encrypted files, 4 of shared code or the testbench, 1 left out$' \
    "$TMP/enc_out.txt"
expect_eq "  the summary has four rows and names no file and no path (X5)" "4 0" \
    "$(grep -c '^| [a-z]*-[a-z]* |' "$ESUM") $(grep -c -e "$TMP_P" -e 'u_t_enc' -e 'enc_add' -e '\.s\?v' "$ESUM")"
expect_grep "  the log of the way (X5)" '^EXIT: 0$' "$EP/reports/sim/xsim-enc.log"
expect_grep "  the tool in the summary (X5)" '^[|] xsim-enc [|] Vivado Simulator stand-in [|]' "$ESUM"

# X5: selection.
fake_reset
expect_ok "S-4 X5 (stand-ins): make sim without arguments tries all four ways" esim
expect_eq "  results" "PASS| NOT TESTED|SIM_CPP_FILES is empty PASS| PASS|$EUSED" "$(eresults)"
fake_reset
expect_ok "S-4 X5 (stand-ins): SIMULATOR=xsim selects both xsim ways" esim SIMULATOR=xsim
expect_eq "  results, no Verilator call" "NOT TESTED|not selected NOT TESTED|not selected PASS| PASS|$EUSED 0" \
    "$(eresults) $([[ -f "$FAKE/verilator_calls" ]] && echo 1 || echo 0)"
fake_reset
expect_ok "S-4 X5 (stand-ins): SRC=plain selects the three present ways" esim SRC=plain
expect_eq "  results, no call in sim_xsim-enc" "PASS| NOT TESTED|SIM_CPP_FILES is empty PASS| NOT TESTED|not selected 0" \
    "$(eresults) $(grep -c 'sim_xsim-enc' "$FAKE/xsim_calls")"
fake_reset
expect_ok "S-4 X5 (stand-ins): TB=sv selects the three ways with a Verilog/SystemVerilog testbench" esim TB=sv
expect_eq "  results" "PASS| NOT TESTED|not selected PASS| PASS|$EUSED" "$(eresults)"
fake_reset
expect_ok "S-4 X5 (stand-ins): SIMULATOR=xsim SRC=enc" esim SIMULATOR=xsim SRC=enc
expect_eq "  only xsim-enc" "NOT TESTED|not selected NOT TESTED|not selected NOT TESTED|not selected PASS|$EUSED" "$(eresults)"
p_refused "S-4 X5: SRC=enc with TB=cpp refused" "SIMULATOR= with TB=cpp and SRC=enc is not supported" "$EP" SRC=enc TB=cpp
p_refused "S-4 X5: SIMULATOR=verilator with SRC=enc refused" "SIMULATOR=verilator with TB= and SRC=enc is not supported" \
    "$EP" SIMULATOR=verilator SRC=enc
p_refused "S-4 X5: an unknown SRC refused" "Invalid SRC: 'both' \(enc or plain\)" "$EP" SRC=both
s15_refused "S-4 X5: SRC from the environment refused" 'SRC is given on the make command line only \(from: environment\)' \
    "$EP" env SRC=enc make -C "$EP" --no-print-directory sim
eset "${E_BASE[@]}" "$E_ENC" 'SRC := enc'
p_refused "S-4 X5: SRC set in the project Makefile refused" 'SRC is given on the make command line only \(from: file\)' "$EP"
eset "${E_BASE[@]}" "$E_ENC"
for v in SIM_ARG_SRC SIM_ARG_ENC_IPS SIM_ARG_ENC_DEFAULT; do
    p_refused "S-4 X5: $v on the make command line refused" "$(i14_pat "$v")" "$EP" "$v=x"
done

# ENC_IPS comes from the project Makefile or the make command line; a
# value from the environment is refused.
ENC_ENV_PAT='ENC_IPS is given in the project Makefile or on the make command line only'
eset "${E_BASE[@]}"
s15_refused "S-4 X5: ENC_IPS from the environment refused" "$ENC_ENV_PAT \\(from: environment\\)" \
    "$EP" env ENC_IPS=peripheral/t_enc make -C "$EP" --no-print-directory sim
eset "${E_BASE[@]}" "$E_ENC"
s15_refused "S-4 X5: ENC_IPS from the environment with make -e refused" "$ENC_ENV_PAT \\(from: environment override\\)" \
    "$EP" env "${SIM_ENV_UNSET[@]}" ENC_IPS=peripheral/t_enc make -C "$EP" --no-print-directory -e sim
fake_reset
expect_ok "S-4 X5 (stand-ins): ENC_IPS of the project Makefile, another value in the environment" \
    env ENC_IPS=peripheral/t_none make -C "$EP" --no-print-directory sim SRC=enc
expect_eq "  the value of the project Makefile is used" "PASS|$EUSED" "$(erow xsim-enc)"
eset "${E_BASE[@]}"
fake_reset
expect_ok "S-4 X5 (stand-ins): ENC_IPS on the make command line" esim SRC=enc ENC_IPS=peripheral/t_enc
expect_eq "  PASS" "PASS|$EUSED" "$(erow xsim-enc)"
eset "${E_BASE[@]}" "$E_ENC"

# CR-23002: a shared project of the kind private holds shared code,
# which stays plain: xsim-enc is NOT TESTED there, also with ENC_IPS.
mkdir -p "$ECP/src/tb/c_enc_add"
printf 'module tb_c_enc_add;\nendmodule\n' > "$ECP/src/tb/c_enc_add/tb_c_enc_add.sv"
{
    grep -v '^include ' "$ECP/Makefile"
    echo 'HDL_FILES_c_enc_add = $(RTL_SRC_DIR)/hdl/private/v_src/peripheral/common/c_enc_add.sv'
    echo 'SIM_TOP_c_enc_add  := tb_c_enc_add'
    echo 'SIM_FILES_c_enc_add = src/tb/c_enc_add/tb_c_enc_add.sv'
    grep '^include ' "$ECP/Makefile"
} > "$TMP/ecp_mk" && cp "$TMP/ecp_mk" "$ECP/Makefile"
fake_reset
expect_ok "S-4 X4 (stand-ins): a shared project of the kind private with ENC_IPS, all ways (CR-23002)" \
    make -C "$ECP" --no-print-directory sim HDL_TOP=c_enc_add TB=sv ENC_IPS=peripheral/t_enc
expect_eq "  xsim-sv runs, xsim-enc NOT TESTED, no call in sim_xsim-enc" \
    "PASS| NOT TESTED|a shared project holds shared code, which stays plain 0" \
    "$(awk -F' *[|] *' '$2 == "xsim-sv" || $2 == "xsim-enc" { printf "%s ", $4 "|" $5 }' "$ECP/reports/sim/c_enc_add.md" |
        sed 's/ $//') $(grep -c 'sim_xsim-enc' "$FAKE/xsim_calls")"
expect_fail "S-4 X4 (stand-ins): the same with SRC=enc alone (CR-23002)" \
    'xsim-enc: a shared project holds shared code, which stays plain\.$' \
    make -C "$ECP" --no-print-directory sim HDL_TOP=c_enc_add SRC=enc ENC_IPS=peripheral/t_enc

# The top wrapper that make ip generates for a private IP (the
# project's src/hdl/enc/v_src/t_enc_wrapper.v, whose first line is the
# mark of make_wrapper.sh) is kept and counted when HDL_FILES names it;
# a file of that name without the mark, and the marked file at another
# place, are left out like the IP's own files; when HDL_FILES does not
# name it, nothing changes.
EW="$EP/src/hdl/enc/v_src/t_enc_wrapper.v"
EWUSED="encrypted: 3 files of 2 directories; generated wrapper: 1 file; plain shared: 1 file; plain left out: 2 files"
W_MARK="$(sed -n "s/^MARK='\\(.*\\)'\$/\\1/p" "$WS/common/scripts/make_wrapper.sh")"
mkdir -p "$EP/src/hdl/enc/v_src"
printf '%s\nmodule t_enc_wrapper;\nendmodule\n' "$W_MARK" > "$EW"
expect_ok "S-4 X3 fixture: the stand-in wrapper has the mark that make_wrapper.sh generated accepts" \
    bash "$WS/common/scripts/make_wrapper.sh" generated "$EW"
eset "${E_BASE[0]}" "${E_BASE[1]} $EW" "${E_BASE[2]}" "${E_BASE[3]}" "$E_ENC"
fake_reset
expect_ok "S-4 X3 (stand-ins): HDL_FILES names the generated wrapper" esim SRC=enc
expect_eq "  xvlog: the wrapper after the shared module, before the encrypted files (X3)" \
    "xvlog -sv -i $EV -i $EV/include -i $PINC -i $ECAT/include -i $WS/src/tb/common/include -i $EP/src/tb $WS/src/tb/common/include/sim.svh $ECAT/c_enc_add.sv $EW $EV/u_t_enc_001.v $EV/u_t_enc_002.sv $EP/src/tb/tb_t_enc.sv [cwd sim_xsim-enc]" \
    "$(grep '^xvlog ' "$FAKE/xsim_calls")"
expect_eq "  the note counts the wrapper (X3)" "PASS|$EWUSED" "$(erow xsim-enc)"
printf 'module t_enc_wrapper;\nendmodule\n' > "$EW"
fake_reset
expect_ok "S-4 X3 (stand-ins): a file of the wrapper's name without the mark" esim SRC=enc
expect_eq "  left out and counted, not on a call (X3)" \
    "0 PASS|encrypted: 3 files of 2 directories; plain shared: 1 file; plain left out: 3 files" \
    "$(grep -c -F "$EW" "$FAKE/xsim_calls") $(erow xsim-enc)"
printf '%s\nmodule t_enc_wrapper;\nendmodule\n' "$W_MARK" > "$EW"
cp "$EW" "$ES/t_enc_wrapper.v"
eset "${E_BASE[0]}" "${E_BASE[1]} \$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_enc/t_enc_wrapper.v" \
    "${E_BASE[2]}" "${E_BASE[3]}" "$E_ENC"
fake_reset
expect_ok "S-4 X3 (stand-ins): the marked wrapper in the IP's source directory" esim SRC=enc
expect_eq "  left out and counted, not on a call (X3)" \
    "0 PASS|encrypted: 3 files of 2 directories; plain shared: 1 file; plain left out: 3 files" \
    "$(grep -c -F "$ES/t_enc_wrapper.v" "$FAKE/xsim_calls") $(erow xsim-enc)"
rm -f "$ES/t_enc_wrapper.v"
eset "${E_BASE[@]}" "$E_ENC"
fake_reset
expect_ok "S-4 X3 (stand-ins): the generated wrapper exists, HDL_FILES does not name it" esim SRC=enc
expect_eq "  nothing changes: not on a call, the note without it (X3)" "0 PASS|$EUSED" \
    "$(grep -c -F "$EW" "$FAKE/xsim_calls") $(erow xsim-enc)"
rm -f "$EW"

# ENC_IPS entries: <category>/<name>, a category of the list and a name
# as make encryption gives it; refused before any tool runs, also when
# xsim-enc is not selected.
for ev in t_enc nocat/t_enc peripheral/common peripheral/COMMON peripheral/1x peripheral/t-enc peripheral/a/b \
    peripheral/ /t_enc; do
    p_refused "S-4 X2: ENC_IPS entry '$ev' refused" "Invalid ENC_IPS entry: '$ev'" "$EP" "ENC_IPS=$ev"
done
p_refused "S-4 X2: an ENC_IPS entry named twice refused" "ENC_IPS names 'peripheral/t_enc' twice" "$EP" \
    "ENC_IPS=peripheral/t_enc peripheral/t_enc"
p_refused "S-4 X2: an invalid ENC_IPS refused also with SRC=plain" "Invalid ENC_IPS entry: 'nocat/t_enc'" "$EP" \
    SRC=plain ENC_IPS=nocat/t_enc

# X4: the NOT TESTED reasons of xsim-enc; each is an error when the way
# is the only one selected.
fake_reset
expect_ok "S-4 X4 (stand-ins): an entry without a numbered result, all ways" esim TB=sv "ENC_IPS=peripheral/t_enc peripheral/t_none"
cp "$OUT" "$TMP/enc_none.txt"
expect_eq "  xsim-enc NOT TESTED, the note without the entry (X4, SR-23001)" \
    "NOT TESTED|an ENC_IPS entry has no numbered result (named in the output)" "$(erow xsim-enc)"
expect_grep "  the output names the entry (SR-23001)" \
    '^\[INFO\] xsim-enc: no numbered result in src/hdl/enc/ for the ENC_IPS entry peripheral/t_none\.$' "$TMP/enc_none.txt"
expect_eq "  the summary does not hold the entry (SR-23001)" "0" "$(grep -c 't_none' "$ESUM")"
expect_fail "S-4 X4 (stand-ins): an entry without a numbered result, SRC=enc alone" \
    "xsim-enc: no numbered result in src/hdl/enc/ for the ENC_IPS entry peripheral/t_none" \
    esim SRC=enc "ENC_IPS=peripheral/t_enc peripheral/t_none"
# A directory with a header, names that are not numbered results of
# t_hdr, and a file without an HDL extension only.
fake_envelope "$WS/src/hdl/enc/v_src/peripheral/t_hdr/include/t_hdr.svh"
fake_envelope "$WS/src/hdl/enc/v_src/peripheral/t_hdr/u_t_hdr_01.sv"
fake_envelope "$WS/src/hdl/enc/v_src/peripheral/t_hdr/u_t_enc_001.sv"
fake_envelope "$WS/src/hdl/enc/v_src/peripheral/t_hdr/u_t_hdr_001.svh"
printf 'top t_hdr\n' > "$WS/src/hdl/enc/v_src/peripheral/t_hdr/u_t_hdr_top.conf"
expect_fail "S-4 X4 (stand-ins): a directory that holds no numbered result of its entry" \
    "xsim-enc: no numbered result in src/hdl/enc/ for the ENC_IPS entry peripheral/t_hdr" esim SRC=enc ENC_IPS=peripheral/t_hdr
rm -rf "$WS/src/hdl/enc/v_src/peripheral/t_hdr"
write_env 1 "$FAKE/verilator" 0 "$FAKE/vivado"
fake_reset
expect_ok "S-4 X4 (stand-ins): Vivado disabled, all ways" esim TB=sv
expect_eq "  both xsim ways NOT TESTED, no xsim call (X4)" \
    "NOT TESTED|Vivado is disabled on this machine NOT TESTED|Vivado is disabled on this machine 0" \
    "$(erow xsim-sv) $(erow xsim-enc) $(xsim_called)"
expect_fail "S-4 X4 (stand-ins): Vivado disabled, SRC=enc alone" "xsim-enc: Vivado is disabled on this machine" esim SRC=enc
fake_env
mv "$FAKE/vivado/bin/xvhdl" "$TMP/xvhdl.keep"
fake_reset
expect_ok "S-4 X4 (stand-ins): no xvhdl in the installation while a VHDL result exists" esim SIMULATOR=xsim
expect_eq "  xsim-sv runs, xsim-enc is NOT TESTED (X4)" "PASS| NOT TESTED|xvhdl not found in the Vivado installation" \
    "$(erow xsim-sv) $(erow xsim-enc)"
mv "$EH" "$TMP/enc_vhd.keep"
fake_reset
expect_ok "S-4 X2 (stand-ins): without a VHDL result xvhdl is not needed" esim SRC=enc
expect_eq "  PASS, no xvhdl call (X2)" \
    "PASS|encrypted: 2 files of 1 directory; plain shared: 1 file; plain left out: 2 files 0" \
    "$(erow xsim-enc) $(grep -c '^xvhdl ' "$FAKE/xsim_calls")"
mv "$TMP/enc_vhd.keep" "$EH"
mv "$TMP/xvhdl.keep" "$FAKE/vivado/bin/xvhdl"
eset 'HDL_TOP   := t_enc' "${E_BASE[1]}" "$E_ENC"
fake_reset
expect_fail "S-4 X4 (stand-ins): no testbench top, all ways" "Simulation NOT TESTED: no way could run" esim
expect_eq "  xsim-enc NOT TESTED (X4)" "NOT TESTED|SIM_TOP is not set" "$(erow xsim-enc)"
expect_fail "S-4 X4 (stand-ins): no testbench top, SRC=enc alone" "xsim-enc: SIM_TOP is not set" esim SRC=enc
eset 'HDL_TOP   := t_enc' "${E_BASE[1]}" 'SIM_TOP   := tb_t_enc' "$E_ENC"
expect_fail "S-4 X4 (stand-ins): no testbench files, SRC=enc alone" "xsim-enc: SIM_FILES is empty" esim SRC=enc
eset "${E_BASE[@]}" "$E_ENC"
fake_reset
expect_ok "S-4 X4 (stand-ins): a project of the kind ai, all ways" sim TB=sv ENC_IPS=peripheral/t_enc
expect_eq "  xsim-enc NOT TESTED (X4)" "NOT TESTED|a project of the kind ai has no encrypted files" "$(row xsim-enc)"
expect_fail "S-4 X4 (stand-ins): a project of the kind ai, SRC=enc alone" \
    "xsim-enc: a project of the kind ai has no encrypted files" sim SRC=enc ENC_IPS=peripheral/t_enc

# X3, X4: a file of ENC_IPS that is not a protected envelope, a symbolic
# link, or a numbered result that is no regular file stops the way
# before any tool runs; the output and the log name the file, the
# summary does not.
# e_stop <name> <reason> <path below the root>: make sim SRC=enc.
e_stop() {
    local name="$1" why="$2" path="$3"
    fake_reset
    expect_fail "$name" 'Simulation FAIL: 0 passed, 1 failed' esim SRC=enc
    cp "$OUT" "$TMP/e_stop.txt"
    expect_grep "  the output names the file" "^\\[ERROR\\] xsim-enc: $why: $path\$" "$TMP/e_stop.txt"
    expect_grep "  the log names the file" "^STOP: $why: $path\$" "$EP/reports/sim/xsim-enc.log"
    expect_eq "  FAIL row without a file name, no xsim tool called" \
        "FAIL|$why (named in the log); nothing was compiled 0" "$(erow xsim-enc) $(xsim_called)"
}
R_ENV="a file of ENC_IPS is not a protected envelope"
R_LNK="a symbolic link in a directory of ENC_IPS"
printf 'module t_plain;\nendmodule\n' > "$TMP/t_plain.sv"
cp "$TMP/t_plain.sv" "$EV/u_t_enc_003.sv"
e_stop "S-4 X4 (stand-ins): a plain file under a numbered name stops the way" "$R_ENV" \
    "src/hdl/enc/v_src/peripheral/t_enc/u_t_enc_003.sv"
# X1: the fault leaves the present ways alone (CR-23005).
fake_reset
expect_ok "S-4 X1 (stand-ins): the same plain file, SRC=plain (CR-23005)" esim SRC=plain
expect_eq "  the three ways pass or are NOT TESTED as without it, xsim-enc not selected, no call in sim_xsim-enc" \
    "PASS| NOT TESTED|SIM_CPP_FILES is empty PASS| NOT TESTED|not selected 0" \
    "$(eresults) $(grep -c 'sim_xsim-enc' "$FAKE/xsim_calls")"
fake_reset
expect_fail "S-4 X1 (stand-ins): the same plain file, all ways (CR-23005)" 'Simulation FAIL: 2 passed, 1 failed' esim
expect_eq "  the three present rows as without it, xsim-enc FAIL" \
    "PASS| NOT TESTED|SIM_CPP_FILES is empty PASS| FAIL|$R_ENV (named in the log); nothing was compiled" "$(eresults)"
write_env 1 "$FAKE/verilator" 0 "$FAKE/vivado"
e_stop "S-4 X4 (stand-ins): the same with Vivado disabled is FAIL, not NOT TESTED" "$R_ENV" \
    "src/hdl/enc/v_src/peripheral/t_enc/u_t_enc_003.sv"
fake_env
rm -f "$EV/u_t_enc_003.sv"
cp "$TMP/t_plain.sv" "$EV/include/t_plain.svh"
e_stop "S-4 X4 (stand-ins): a plain header that -i would reach stops the way" "$R_ENV" \
    "src/hdl/enc/v_src/peripheral/t_enc/include/t_plain.svh"
rm -f "$EV/include/t_plain.svh"
cp "$TMP/t_plain.sv" "$EV/T_PLAIN.SV"
e_stop "S-4 X4 (stand-ins): a plain file with an HDL extension in upper case stops the way" "$R_ENV" \
    "src/hdl/enc/v_src/peripheral/t_enc/T_PLAIN.SV"
rm -f "$EV/T_PLAIN.SV"
cp "$TMP/t_plain.sv" "$EH/u_t_enc_002.vhd"
e_stop "S-4 X4 (stand-ins): a plain VHDL file under a numbered name stops the way" "$R_ENV" \
    "src/hdl/enc/vhd_src/peripheral/t_enc/u_t_enc_002.vhd"
rm -f "$EH/u_t_enc_002.vhd"
ln -s u_t_enc_002.sv "$EV/u_t_enc_003.sv"
e_stop "S-4 X4 (stand-ins): a numbered result that is a symbolic link stops the way" "$R_LNK" \
    "src/hdl/enc/v_src/peripheral/t_enc/u_t_enc_003.sv"
rm -f "$EV/u_t_enc_003.sv"
ln -s .. "$EV/include/up"
e_stop "S-4 X4 (stand-ins): a symbolic link to a directory below the directory stops the way" "$R_LNK" \
    "src/hdl/enc/v_src/peripheral/t_enc/include/up"
rm -f "$EV/include/up"
mkdir "$EV/u_t_enc_004.sv"
e_stop "S-4 X4 (stand-ins): a numbered result that is a directory stops the way" \
    "a numbered result of ENC_IPS is not a regular file" "src/hdl/enc/v_src/peripheral/t_enc/u_t_enc_004.sv"
rmdir "$EV/u_t_enc_004.sv"
mv "$EV" "$WS/enc_real"
ln -s "$WS/enc_real" "$EV"
e_stop "S-4 X4 (stand-ins): the directory of an entry that is a symbolic link stops the way" \
    "a symbolic link or a file on the way to a directory of ENC_IPS" "src/hdl/enc/v_src/peripheral/t_enc"
rm -f "$EV"
mv "$WS/enc_real" "$EV"
mv "$WS/src/hdl/enc" "$WS/enc_top"
ln -s "$WS/enc_top" "$WS/src/hdl/enc"
e_stop "S-4 X4 (stand-ins): src/hdl/enc that is a symbolic link stops the way" \
    "a symbolic link or a file on the way to a directory of ENC_IPS" "src/hdl/enc"
rm -f "$WS/src/hdl/enc"
mv "$WS/enc_top" "$WS/src/hdl/enc"
{ echo ''; cat "$EV/u_t_enc_002.sv"; } > "$EV/u_t_enc_003.sv"
fake_reset
expect_ok "S-4 X4 (stand-ins): an envelope after a blank first line is accepted" esim SRC=enc
expect_eq "  four encrypted files" "PASS|encrypted: 4 files of 2 directories; plain shared: 1 file; plain left out: 2 files" \
    "$(erow xsim-enc)"
rm -f "$EV/u_t_enc_003.sv"

# CR-23001: the .v and .sv results of an entry come in the order of
# HDL_FILES (the number of a source as make encryption gives it), the
# rest after them in number order. Number order stays when the design
# files of the IP and the results differ in count, and for an entry
# whose name is no IP directory of HDL_FILES (made with another NAME=).
# t_enc_pk.sv (003) imports the package of t_enc_pkg.sv (004).
cat > "$TMP/t_enc_pkg.sv" <<'EOF'
`timescale 1ns/1ps
package t_enc_pkg;
    localparam int unsigned PK_STEP = 3;
endpackage
EOF
cat > "$TMP/t_enc_pk.sv" <<'EOF'
`timescale 1ns/1ps
module t_enc_pk
    import t_enc_pkg::*;
(
    output logic [7:0] y_o
);
    assign y_o = 8'(PK_STEP);
endmodule
EOF
cp "$TMP/t_enc_pkg.sv" "$TMP/t_enc_pk.sv" "$ES/"
fake_envelope "$EV/u_t_enc_003.sv"
fake_envelope "$EV/u_t_enc_004.sv"
E_PK="HDL_FILES  = \$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/common/c_enc_add.sv \$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_enc/t_enc_pkg.sv \$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_enc/t_enc.sv \$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_enc/t_enc_pk.sv"
eset "${E_BASE[0]}" "$E_PK" "${E_BASE[2]}" "${E_BASE[3]}" "$E_ENC"
# The design files of the call to xvlog (after sim.svh).
e_files() { grep '^xvlog ' "$FAKE/xsim_calls" | sed -e 's#^.*/sim\.svh ##' -e 's# \[cwd .*$##'; }
fake_reset
expect_ok "S-4 X2 (stand-ins): HDL_FILES names a package before the file that imports it (CR-23001)" esim SRC=enc
expect_eq "  xvlog: the results in the order of HDL_FILES, the one HDL_FILES does not name after them" \
    "$ECAT/c_enc_add.sv $EV/u_t_enc_004.sv $EV/u_t_enc_002.sv $EV/u_t_enc_003.sv $EV/u_t_enc_001.v $EP/src/tb/tb_t_enc.sv" \
    "$(e_files)"
expect_eq "  the counts" "PASS|encrypted: 5 files of 2 directories; plain shared: 1 file; plain left out: 3 files" \
    "$(erow xsim-enc)"
mv "$EV/u_t_enc_003.sv" "$TMP/u_t_enc_003.keep"
fake_reset
expect_ok "S-4 X2 (stand-ins): fewer results than design files (CR-23001)" esim SRC=enc
expect_eq "  xvlog: number order" "$ECAT/c_enc_add.sv $EV/u_t_enc_001.v $EV/u_t_enc_002.sv $EV/u_t_enc_004.sv $EP/src/tb/tb_t_enc.sv" \
    "$(e_files)"
mv "$TMP/u_t_enc_003.keep" "$EV/u_t_enc_003.sv"
mkdir -p "$WS/src/hdl/enc/v_src/peripheral/t_oth"
fake_envelope "$WS/src/hdl/enc/v_src/peripheral/t_oth/u_t_oth_001.sv"
fake_envelope "$WS/src/hdl/enc/v_src/peripheral/t_oth/u_t_oth_002.sv"
fake_reset
expect_ok "S-4 X2 (stand-ins): an entry whose name is no IP directory of HDL_FILES (CR-23001)" esim SRC=enc ENC_IPS=peripheral/t_oth
expect_eq "  xvlog: number order" \
    "$ECAT/c_enc_add.sv $WS/src/hdl/enc/v_src/peripheral/t_oth/u_t_oth_001.sv $WS/src/hdl/enc/v_src/peripheral/t_oth/u_t_oth_002.sv $EP/src/tb/tb_t_enc.sv" \
    "$(e_files)"
rm -rf "$WS/src/hdl/enc/v_src/peripheral/t_oth"
rm -f "$ES/t_enc_pkg.sv" "$ES/t_enc_pk.sv" "$EV/u_t_enc_003.sv" "$EV/u_t_enc_004.sv"
eset "${E_BASE[@]}" "$E_ENC"

# X5: the verdict rules of xsim-sv apply to xsim-enc; the note keeps
# the counts.
fake_reset
run_output "SIM_RESULT: PASS
Fatal: stopped after the PASS line" xsim-enc
expect_fail "S-4 X5 (stand-ins): xsim-enc run that stops with \$fatal after the PASS line" \
    'Simulation FAIL: 1 passed, 1 failed' esim SIMULATOR=xsim
expect_eq "  only xsim-enc reads that line" "PASS| FAIL|stopped with \$fatal or \$stop; $EUSED" \
    "$(erow xsim-sv) $(erow xsim-enc)"
fake_reset
run_output "SIM_RESULT: PASS
ERROR: Assertion failed. " xsim-enc
expect_fail "S-4 X5 (stand-ins): xsim-enc run with a failed concurrent assertion" 'Simulation FAIL' esim SRC=enc
expect_eq "  FAIL" "FAIL|\$error or a failed assertion; $EUSED" "$(erow xsim-enc)"
fake_reset
run_output "no result line" xsim-enc
expect_fail "S-4 X5 (stand-ins): xsim-enc run without a result line" 'Simulation FAIL' esim SRC=enc
expect_eq "  FAIL" "FAIL|no SIM_RESULT: PASS line; $EUSED" "$(erow xsim-enc)"
fake_reset
run_rc 1
expect_fail "S-4 X5 (stand-ins): xsim-enc run with exit code 1" 'Simulation FAIL' esim SRC=enc
expect_eq "  FAIL" "FAIL|run ended with an error; $EUSED" "$(erow xsim-enc)"
fake_reset
: > "$FAKE/build_fail"
expect_fail "S-4 X5 (stand-ins): xvlog fails" 'Simulation FAIL' esim SRC=enc
expect_eq "  build failed, no further call" "FAIL|build failed; $EUSED 1" "$(erow xsim-enc) $(wc -l < "$FAKE/xsim_calls" | tr -d ' ')"
fake_reset
: > "$FAKE/xvhdl_fail"
expect_fail "S-4 X5 (stand-ins): xvhdl fails" 'Simulation FAIL' esim SRC=enc
expect_eq "  build failed, no xelab call" "FAIL|build failed; $EUSED 0" "$(erow xsim-enc) $(grep -c '^xelab ' "$FAKE/xsim_calls")"
fake_reset
for p in reports/sim/xsim-enc.log obj_dir/sim_xsim-enc; do
    rm -rf "${EP:?}/$p"
    mkdir -p "$(dirname "$EP/$p")"
    ln -s "$TMP/outside" "$EP/$p"
    p_refused "S-4 X5: $p that is a symbolic link refused" "Simulation output must not be a symbolic link: $p" "$EP"
    rm -f "${EP:?}/$p"
done

# X1 to X3 with the tools: the fixture encrypted by make encryption.
if [[ $HAVE_ENC -eq 1 ]]; then
    tool_env
    printf 'export VIVADO_VERSION=%s\n' "$VV_VERSION" >> "$WS/local/env.sh"
    rm -rf "$EV" "$EH"
    # The whole v_src directory (with its top information for the
    # wrapper); the VHDL entity as one file (no top information there).
    expect_ok "S-4 X6 (Vivado): make encryption of the fixture, v_src, TOP=t_enc" \
        make -C "$WS" --no-print-directory encryption FILE=src/hdl/private/v_src/peripheral/t_enc TOP=t_enc
    expect_ok "S-4 X6 (Vivado): make encryption of the fixture, the VHDL file" \
        make -C "$WS" --no-print-directory encryption FILE=src/hdl/private/vhd_src/peripheral/t_enc/t_enc_v.vhd
    expect_eq "  the results" "include/t_enc_defs.svh u_t_enc_001.v u_t_enc_002.sv u_t_enc_top.conf |u_t_enc_001.vhd " \
        "$(cd "$EV" && find . -type f | sed 's#^\./##' | grep -E '\.s?vh?$|_top\.conf$' | LC_ALL=C sort | tr '\n' ' ')|$(cd "$EH" &&
            find . -type f | sed 's#^\./##' | grep -E '\.vhdl?$|_top\.conf$' | tr '\n' ' ')"
    expect_ok "S-4 X1 (xsim): encrypted .sv, .v and .vhd, an encrypted and a plain header, sim.svh, a hierarchical reference (X1, X2, X3)" \
        esim SRC=enc SIM_DEFINES=TB_ENC_VHD
    expect_eq "  xsim-enc PASS with its counts" "PASS|$EUSED" "$(erow xsim-enc)"
    expect_grep "  the testbench read the signal inside the encrypted module (X1)" '^SIM_PEEK: 5$' \
        "$EP/reports/sim/xsim-enc.log"
    expect_grep "  the testbench read the signal inside the encrypted VHDL entity (X1)" '^SIM_PEEK_V: 1$' \
        "$EP/reports/sim/xsim-enc.log"
    expect_grep "  the tool in the summary" '^[|] xsim-enc [|] Vivado Simulator v[0-9]' "$ESUM"
    expect_ok "S-4 X1 (xsim): both xsim ways pass with the same testbench" esim SIMULATOR=xsim
    expect_eq "  xsim-sv and xsim-enc PASS" "PASS| PASS|$EUSED" "$(erow xsim-sv) $(erow xsim-enc)"
    # The generated wrapper: make ip writes it from u_t_enc_top.conf; a
    # testbench that instantiates it runs when HDL_FILES names it.
    expect_ok "S-4 X3 (Vivado): make ip STEP=wrapper writes the wrapper of t_enc" \
        make -C "$WS" --no-print-directory ip NAME=t_enc CATEGORY=peripheral KIND=private STEP=wrapper
    expect_ok "  the wrapper carries the mark" bash "$WS/common/scripts/make_wrapper.sh" generated "$EW"
    expect_ok "S-4 X3 (xsim): a testbench that instantiates the generated wrapper" \
        esim SRC=enc SIM_DEFINES="TB_ENC_VHD TB_WRAP" "HDL_FILES=$ECAT/c_enc_add.sv $ES/sub/t_enc_sub.v $ES/t_enc.sv $EW"
    expect_eq "  xsim-enc PASS, the wrapper counted" "PASS|$EWUSED" "$(erow xsim-enc)"
    expect_grep "  the testbench read the signal inside the encrypted module through the wrapper (X1)" '^SIM_PEEK: 5$' \
        "$EP/reports/sim/xsim-enc.log"
    expect_fail "S-4 X3 (xsim): the same testbench when HDL_FILES does not name the wrapper" 'Simulation FAIL' \
        esim SRC=enc SIM_DEFINES="TB_ENC_VHD TB_WRAP"
    expect_eq "  xsim-enc FAIL: the build finds no wrapper" "FAIL|build failed; $EUSED" "$(erow xsim-enc)"
    rm -f "$EW"
    # The IP's own plain files and include/ are left out: a plain design
    # file that does not compile and a plain header with another step
    # break xsim-sv, not xsim-enc.
    cp "$ES/t_enc.sv" "$TMP/t_enc.sv.keep"
    cp "$ES/include/t_enc_defs.svh" "$TMP/t_enc_defs.svh.keep"
    echo 'module t_enc_broken (' >> "$ES/t_enc.sv"
    sed 's/T_ENC_STEP 1/T_ENC_STEP 3/' "$TMP/t_enc_defs.svh.keep" > "$ES/include/t_enc_defs.svh"
    expect_fail "S-4 X3 (xsim): a broken plain design file and a plain header with another value in the IP" \
        'Simulation FAIL: 1 passed, 1 failed' esim SIMULATOR=xsim
    expect_eq "  xsim-sv fails, xsim-enc passes: it used no plain file of the IP (X3)" "FAIL|build failed PASS|$EUSED" \
        "$(erow xsim-sv) $(erow xsim-enc)"
    cp "$TMP/t_enc.sv.keep" "$ES/t_enc.sv"
    cp "$TMP/t_enc_defs.svh.keep" "$ES/include/t_enc_defs.svh"
    expect_fail "S-4 X3 (xsim): a failing check" 'Simulation FAIL' esim SRC=enc SIM_DEFINES=TB_BREAK
    expect_eq "  xsim-enc FAIL" "FAIL|SIM_RESULT: FAIL line; $EUSED" "$(erow xsim-enc)"
    # CR-23001: t_enc_pk.sv (003) imports the package of t_enc_pkg.sv
    # (004); in number order xvlog stops (measured), in the order of
    # HDL_FILES it passes.
    cp "$TMP/t_enc_pkg.sv" "$TMP/t_enc_pk.sv" "$ES/"
    expect_ok "S-4 X6 (Vivado): make encryption of the fixture with a package, v_src, TOP=t_enc" \
        make -C "$WS" --no-print-directory encryption FILE=src/hdl/private/v_src/peripheral/t_enc TOP=t_enc
    expect_ok "S-4 X2 (xsim): HDL_FILES names a package before the file with a lower number that imports it (CR-23001)" \
        esim SRC=enc SIM_DEFINES=TB_ENC_VHD \
        "HDL_FILES=$ECAT/c_enc_add.sv $ES/sub/t_enc_sub.v $ES/t_enc_pkg.sv $ES/t_enc_pk.sv $ES/t_enc.sv"
    expect_eq "  xsim-enc PASS" "PASS|encrypted: 5 files of 2 directories; plain shared: 1 file; plain left out: 4 files" \
        "$(erow xsim-enc)"
    rm -f "$ES/t_enc_pkg.sv" "$ES/t_enc_pk.sv" "$EV/u_t_enc_003.sv" "$EV/u_t_enc_004.sv"
    rm -f "$WS/src/tb/common/include/sim.svh"
    expect_fail "S-4 X3 (xsim): without sim.svh the encrypted file sees no RTL_SIM" 'Simulation FAIL' esim SRC=enc
    expect_eq "  xsim-enc FAIL" "FAIL|SIM_RESULT: FAIL line; $EUSED" "$(erow xsim-enc)"
    expect_eq "S-4 X5 (xsim): tool files and the files of the runs stay in the build directory" "" "$(estray)"
    fake_env
else
    not_tested "S-4 xsim-enc: encryption of the fixture, the way with the tools (X1, X2, X3, X6)" "Vivado (encrypt, xvhdl)"
fi
rm -rf "$WS/src/tb/common/include"
fake_reset

# ============================================================
# Linked Worktree: Private Code from the Main Checkout (part L: L1-L4, J4-J8)
# ============================================================
# A scratch main checkout GM (git init, one commit of a copy of the
# workspace Makefile and common/), a linked worktree GW of it (git
# worktree add), and a copy GC outside git, all below the temporary
# directory and with fake files only. The private tree (a design file
# t_ws.sv, a module c_wprv.sv, the shared header wt_w.svh) exists in
# GM and GC; GW has none. The projects are the same in all three:
# t_ws (private), t_wsi (import, uses the private shared header),
# t_wsa (ai). In GW make sim reads every path below
# GW/src/hdl/private/ from GM/src/hdl/private/ in place, refuses to
# run when GW/src/hdl/private/ holds a file, keeps every other path
# inside GW, and writes the summary that the same run writes in GM.

# Refusal messages of the interface (common/scripts/private_paths.sh,
# common/make/ip.mk, common/scripts/private_root.sh).
SW_J5_PAT='src/hdl/private/ of this linked worktree holds a file or a symbolic link'
SW_MAIN_RES_PAT='Cannot resolve src/hdl/private/ of the main checkout'
sw_root_pat() { echo "\\[ERROR\\] $1 is set: git would be redirected"; }

unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_NAMESPACE GIT_CEILING_DIRECTORIES \
      GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
GM="$TMP_P/wt_main"
GW="$TMP_P/wt_work"
GC="$TMP_P/wt_copy"
SW_OK=1
if ! command -v git >/dev/null 2>&1; then
    SW_OK=0
    not_tested "linked worktree simulation" "git"
fi
sw_git() {
    git -c user.name="RTL Test" -c user.email=rtl-test@example.invalid -c init.defaultBranch=main \
        -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}
sw_base() { mkdir -p "$1" && cp "$RTL_ROOT/Makefile" "$1/" && cp -R "$RTL_ROOT/common" "$1/"; }
# sw_private <workspace>: the fake private tree.
sw_private() {
    local p="$1/src/hdl/private/v_src"
    mkdir -p "$p/common/include" "$p/peripheral/t_ws/include" || return 1
    printf '`define WT_W 4\n' > "$p/common/include/wt_w.svh"
    printf 'module c_wprv (output logic q_o);\n    assign q_o = 1'"'"'b0;\nendmodule\n' > "$p/common/c_wprv.sv"
    sw_design t_ws > "$p/peripheral/t_ws/t_ws.sv"
}
# sw_design <name>: the counter of the fixtures, with the width from
# the private shared header wt_w.svh.
sw_design() {
    echo '`include "wt_w.svh"'
    sed -e "s/module t_sim/module $1/" -e 's/\[3:0\]/[`WT_W-1:0]/' "$SRC/t_sim.sv"
}
# sw_project <workspace> <kind> <name> <design file>: project
# Makefile and testbenches.
sw_project() {
    local d="$1/ip_projects/$2/peripheral/$3"
    mkdir -p "$d/src/tb" || return 1
    sed -e "s/tb_t_sim/tb_$3/" -e "s/t_sim u_dut/$3 u_dut/" "$IP/src/tb/tb_t_sim.sv" > "$d/src/tb/tb_$3.sv"
    sed -e "s/Vt_sim/V$3/g" "$IP/src/tb/tb_t_sim.cpp" > "$d/src/tb/tb_$3.cpp"
    {
        echo "PROJECT_NAME := $3"
        echo "HDL_KIND     := $2"
        echo "HDL_CATEGORY := peripheral"
        echo "HDL_TOP   := $3"
        echo "HDL_FILES  = $4"
        echo "SIM_TOP   := tb_$3"
        echo "SIM_FILES  = src/tb/tb_$3.sv"
        echo "SIM_CPP_FILES = src/tb/tb_$3.cpp"
        echo 'include $(dir $(abspath $(lastword $(MAKEFILE_LIST))))../../../../common/make/ip.mk'
    } > "$d/Makefile"
}
# sw_projects <workspace>: the three projects and the import and ai HDL.
sw_projects() {
    local i="$1/src/hdl/import/v_src/peripheral/t_wsi" a="$1/src/hdl/ai/v_src/peripheral/t_wsa"
    mkdir -p "$i/include" "$a/include" || return 1
    sw_design t_wsi > "$i/t_wsi.sv"
    sed -e "s/module t_sim/module t_wsa/" "$SRC/t_sim.sv" > "$a/t_wsa.sv"
    sw_project "$1" private t_ws '$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_ws/t_ws.sv' &&
    sw_project "$1" import t_wsi '$(RTL_SRC_DIR)/hdl/import/v_src/peripheral/t_wsi/t_wsi.sv' &&
    sw_project "$1" ai t_wsa '$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_wsa/t_wsa.sv'
}
# sw_env <enable_verilator> <verilator_bin> <enable_vivado> <vivado_root>:
# local/env.sh of the three workspaces.
sw_env() {
    local d
    for d in "$GM" "$GW" "$GC"; do
        mkdir -p "$d/local"
        sed -e '/^export ENABLE_VIVADO=/d' -e '/^export VIVADO_ROOT=/d' \
            -e '/^export ENABLE_VERILATOR=/d' -e '/^export RTL_VERILATOR_BIN=/d' \
            -e '/^export SIM_BUILD_JOBS=/d' -e 's/@ENABLE_[A-Z_]*@/0/' -e 's/@[A-Z_]*@//' \
            "$RTL_ROOT/common/templates/env.sh.example" > "$d/local/env.sh"
        printf 'export ENABLE_VERILATOR=%s\nexport RTL_VERILATOR_BIN=%q\nexport ENABLE_VIVADO=%s\nexport VIVADO_ROOT=%q\nexport SIM_BUILD_JOBS=2\n' \
            "$1" "$2" "$3" "$4" >> "$d/local/env.sh"
    done
}
# sw_pd <workspace> <kind>/<name>: the project directory.
sw_pd() { printf '%s/ip_projects/%s/peripheral/%s' "$1" "${2%%/*}" "${2#*/}"; }
wsim() { local p="$1"; shift; make -C "$(sw_pd "$GW" "$p")" --no-print-directory sim "$@"; }
gsim() { local p="$1"; shift; make -C "$(sw_pd "$GM" "$p")" --no-print-directory sim "$@"; }
csim() { local p="$1"; shift; make -C "$(sw_pd "$GC" "$p")" --no-print-directory sim "$@"; }
sw_summary() { grep -v '^- Date ' "$(sw_pd "$1" "$2")/reports/sim/SUMMARY.md" 2>&1; }
sw_tree() {
    (cd "$1" && find . -path ./.git -prune -o -print | LC_ALL=C sort &&
        find . -path ./.git -prune -o -type f -exec cksum {} + | LC_ALL=C sort)
}
sw_no_private() { (cd "$GW" && find src/hdl/private -mindepth 1 2>/dev/null); }
sw_links() { (cd "$GW" && find . -path ./.git -prune -o -type l -print); }
sw_simrep() { (cd "$1/reports/sim" 2>/dev/null && find . -type f | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done); }
# sw_resolve <base>: each path on stdin resolved physically (a relative
# path from <base>).
sw_resolve() {
    local base="$1" a
    while IFS= read -r a; do
        [[ -n "$a" ]] || continue
        [[ "$a" == /* ]] || a="$base/$a"
        if [[ -d "$a" ]]; then
            (cd -P -- "$a" && pwd -P)
        elif [[ -e "$a" ]]; then
            printf '%s/%s\n' "$(cd -P -- "$(dirname -- "$a")" && pwd -P)" "$(basename -- "$a")"
        else
            echo "unresolved: $a"
        fi
    done
}
# Include directories and design files of the last stand-in calls.
sv_incs() { grep -e '--binary' "$FAKE/verilator_calls" | tr ' ' '\n' | sed -n 's/^+incdir+//p'; }
sv_srcs() { grep -e '--binary' "$FAKE/verilator_calls" | tr ' ' '\n' | grep -E '\.s?v$'; }
xv_incs() { grep '^xvlog ' "$FAKE/xsim_calls" | tr ' ' '\n' | awk 'p { print; p = 0; next } $0 == "-i" { p = 1 }'; }
xv_srcs() { grep '^xvlog ' "$FAKE/xsim_calls" | sed 's/ \[cwd [^]]*\]$//' | tr ' ' '\n' | grep -E '\.s?v$'; }
sw_called() {
    echo "$([[ -f "$FAKE/verilator_calls" ]] && echo 1 || echo 0) $([[ -f "$FAKE/xsim_calls" ]] && echo 1 || echo 0)"
}
# sw_refused <name> <pattern> <kind>/<name> <command...>: refused, no
# tool called, reports/sim of that project in GW unchanged, nothing
# changed in GM.
sw_refused() {
    local name="$1" pat="$2" p="$3" rb mb
    shift 3
    fake_reset
    rb="$(sw_simrep "$(sw_pd "$GW" "$p")")"
    mb="$(sw_tree "$GM")"
    expect_fail "$name" "$pat" "$@"
    expect_eq "  no tool called" "0 0" "$(sw_called)"
    expect_eq "  reports/sim unchanged" "$rb" "$(sw_simrep "$(sw_pd "$GW" "$p")")"
    expect_eq "  nothing changed in the main checkout" "$mb" "$(sw_tree "$GM")"
}

if [[ $SW_OK -eq 1 ]]; then
    expect_ok "fixture: scratch main checkout with one commit (J4)" \
        eval 'sw_base "$GM" && sw_git init -q "$GM" && sw_git -C "$GM" add -A &&
            sw_git -C "$GM" commit -q -m "test: scratch workspace"'
    expect_ok "fixture: linked worktree of the scratch main checkout (J4)" \
        sw_git -C "$GM" worktree add -q -b t_wt "$GW"
    expect_ok "fixture: copy outside git (J2)" sw_base "$GC"
    expect_ok "fixture: fake private trees in the main checkout and in the copy (J4)" \
        eval 'sw_private "$GM" && sw_private "$GC"'
    expect_ok "fixture: projects in the three workspaces (J4)" \
        eval 'sw_projects "$GM" && sw_projects "$GW" && sw_projects "$GC"'
    expect_eq "fixture: the worktree's common git directory is the main checkout's" "$GM/.git" \
        "$(cd "$GW" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
    # Guard: every run below must resolve to the scratch main checkout
    # inside this test's temporary directory; stop before any make run
    # otherwise.
    case "$GM|$GW" in
        "$TMP_P"/*"|$TMP_P"/*) ;;
        *) echo "[FAIL] fixture guard: the scratch checkouts are not below the temporary directory; stopped"; exit 1 ;;
    esac
    if [[ "$(cd "$GW" && cd "$(git rev-parse --git-common-dir)" && pwd -P)" != "$GM/.git" ||
        "$(cd "$GM" && cd "$(git rev-parse --show-toplevel)" && pwd -P)" != "$GM" ]]; then
        echo "[FAIL] fixture guard: the worktree does not belong to the scratch main checkout; stopped"
        exit 1
    fi
    expect_eq "fixture: the worktree has no src/hdl/private/" "" "$(ls -d "$GW/src/hdl/private" 2>/dev/null)"
    GC_IN_GIT=0
    if git -C "$GC" rev-parse --git-dir >/dev/null 2>&1; then GC_IN_GIT=1; fi
    sw_env 1 "$FAKE/verilator" 1 "$FAKE/vivado"
    PRIV_M="$GM/src/hdl/private/v_src"
    PD_W="$(sw_pd "$GW" private/t_ws)"

    # L1, J4: the private project t_ws, both sv ways (stand-ins).
    MB="$(sw_tree "$GM")"
    fake_reset
    expect_ok "worktree sim (stand-ins): private project t_ws PASS (L1, J4, J7)" wsim private/t_ws TB=sv
    expect_eq "  verilator-sv: include directories from the main checkout's private tree, then the project's src/tb (L1, J4)" \
        "$(printf '%s\n' "$PRIV_M/common/include" "$PRIV_M/peripheral/t_ws/include" "$PD_W/src/tb")" \
        "$(sv_incs | sw_resolve "$PD_W")"
    expect_eq "  verilator-sv: the design file is the main checkout's, the testbench the worktree's (L1, J4)" \
        "$(printf '%s\n' "$PRIV_M/peripheral/t_ws/t_ws.sv" "$PD_W/src/tb/tb_t_ws.sv")" \
        "$(sv_srcs | sw_resolve "$PD_W")"
    expect_eq "  xsim-sv: the same include directories (L1, J4)" \
        "$(printf '%s\n' "$PRIV_M/common/include" "$PRIV_M/peripheral/t_ws/include" "$PD_W/src/tb")" \
        "$(xv_incs | sw_resolve "$PD_W")"
    expect_eq "  xsim-sv: the same files (L1, J4)" \
        "$(printf '%s\n' "$PRIV_M/peripheral/t_ws/t_ws.sv" "$PD_W/src/tb/tb_t_ws.sv")" \
        "$(xv_srcs | sw_resolve "$PD_W")"
    expect_eq "  nothing below the worktree's own src/hdl/private/, no src/hdl/private/ created (L1, J4)" "" \
        "$(sw_no_private)$(ls -d "$GW/src/hdl/private" 2>/dev/null)"
    expect_eq "  no symbolic link in the worktree (L1, J4)" "" "$(sw_links)"
    expect_eq "  nothing changed in the main checkout (L1, J4)" "$MB" "$(sw_tree "$GM")"
    fake_reset
    expect_ok "main checkout sim (stand-ins): private project t_ws PASS (J2)" gsim private/t_ws TB=sv
    expect_eq "  the summary in the worktree equals the summary in the main checkout (L4, J6)" \
        "$(sw_summary "$GM" private/t_ws)" "$(sw_summary "$GW" private/t_ws)"
    expect_eq "  the worktree summary names no path of the main checkout or the temporary directory (L4, J6)" "" \
        "$(grep -F -e "$GM" -e "$TMP_P" -e "$TMP" "$PD_W/reports/sim/SUMMARY.md")"
    if [[ $GC_IN_GIT -eq 0 ]]; then
        fake_reset
        expect_ok "copy outside git sim (stand-ins): private project t_ws PASS (J2)" csim private/t_ws TB=sv
        expect_eq "  the summary in the main checkout equals the summary outside git (J2)" \
            "$(sw_summary "$GC" private/t_ws)" "$(sw_summary "$GM" private/t_ws)"
    else
        not_tested "copy outside git simulation" "a temporary directory outside git"
    fi
    fake_reset
    expect_ok "worktree sim (stand-ins): verilator-cpp of t_ws PASS (L1, J4, J7)" wsim private/t_ws TB=cpp
    expect_eq "  verilator-cpp: the design file is the main checkout's (L1, J4)" "$PRIV_M/peripheral/t_ws/t_ws.sv" \
        "$(grep -e '--cc' "$FAKE/verilator_calls" | tr ' ' '\n' | grep -E '\.s?v$' | sw_resolve "$PD_W")"

    # L1, L2, J4: import project t_wsi with the private shared header.
    PI_W="$(sw_pd "$GW" import/t_wsi)"
    MB="$(sw_tree "$GM")"
    fake_reset
    expect_ok "worktree sim (stand-ins): import project t_wsi PASS (L1, L2, J4)" wsim import/t_wsi TB=sv
    expect_eq "  the private shared include from the main checkout, its own include and src/tb from the worktree (L1, L2, J4)" \
        "$(printf '%s\n' "$PRIV_M/common/include" "$GW/src/hdl/import/v_src/peripheral/t_wsi/include" "$PI_W/src/tb")" \
        "$(sv_incs | sw_resolve "$PI_W")"
    expect_eq "  its design file from the worktree (L2, J4)" \
        "$(printf '%s\n' "$GW/src/hdl/import/v_src/peripheral/t_wsi/t_wsi.sv" "$PI_W/src/tb/tb_t_wsi.sv")" \
        "$(sv_srcs | sw_resolve "$PI_W")"
    expect_eq "  nothing changed in the main checkout (L1, J4)" "$MB" "$(sw_tree "$GM")"
    fake_reset
    expect_ok "main checkout sim (stand-ins): import project t_wsi PASS (J2)" gsim import/t_wsi TB=sv
    expect_eq "  the summary in the worktree equals the summary in the main checkout (L4, J6)" \
        "$(sw_summary "$GM" import/t_wsi)" "$(sw_summary "$GW" import/t_wsi)"

    # J8 control, I12: the ai project t_wsa gets no private include.
    PA_W="$(sw_pd "$GW" ai/t_wsa)"
    fake_reset
    expect_ok "worktree sim (stand-ins): ai project t_wsa PASS (I12, J8)" wsim ai/t_wsa TB=sv
    expect_eq "  only its own include and src/tb (I12, J8)" \
        "$(printf '%s\n' "$GW/src/hdl/ai/v_src/peripheral/t_wsa/include" "$PA_W/src/tb")" \
        "$(sv_incs | sw_resolve "$PA_W")"

    # J5: directories alone do not count; any file stops make sim
    # before a tool runs, for every kind; the file stays.
    mkdir -p "$GW/src/hdl/private/v_src/peripheral/t_ws/include" "$GW/src/hdl/private/v_src/common/include"
    fake_reset
    expect_ok "worktree sim (stand-ins): empty directories below the worktree's src/hdl/private/ do not stop it (J5)" \
        wsim private/t_ws TB=sv
    expect_eq "  the design file is still the main checkout's (L1, J4)" \
        "$(printf '%s\n' "$PRIV_M/peripheral/t_ws/t_ws.sv" "$PD_W/src/tb/tb_t_ws.sv")" "$(sv_srcs | sw_resolve "$PD_W")"
    printf 'fake fixture text\n' > "$TMP/sw_fake_file"
    for fc in "v_src/peripheral/t_ws/t_ws.sv:a file at the path of a redirected file" ".gitkeep:an empty .gitkeep" \
        "v_src/common/include/wt_w.svh:a header in an include directory"; do
        f="${fc%%:*}"; why="${fc#*:}"
        if [[ "$f" == .gitkeep ]]; then : > "$GW/src/hdl/private/$f"; else cp "$TMP/sw_fake_file" "$GW/src/hdl/private/$f"; fi
        FB="$(cksum < "$GW/src/hdl/private/$f")"
        sw_refused "worktree sim: $why below the worktree's src/hdl/private/ refused (L3, J5, J7)" "$SW_J5_PAT" \
            private/t_ws wsim private/t_ws TB=sv
        expect_eq "  the file is kept unchanged (L3)" "$FB" "$(cksum < "$GW/src/hdl/private/$f" 2>&1)"
        rm -f "$GW/src/hdl/private/$f"
    done
    cp "$TMP/sw_fake_file" "$GW/src/hdl/private/v_src/common/c_wprv.sv"
    for p in import/t_wsi ai/t_wsa; do
        sw_refused "worktree sim: a file below the worktree's src/hdl/private/ refused for $p (L3, J5, J7)" \
            "$SW_J5_PAT" "$p" wsim "$p" TB=sv
    done
    rm -rf "$GW/src/hdl/private"

    # L2, J4: every other path must lie inside the worktree.
    sw_refused "worktree sim: a design file of the main checkout's src/hdl/ai/ refused as outside (L2, J4)" \
        'HDL_FILES: file outside its place|HDL file outside the workspace' private/t_ws wsim private/t_ws TB=sv \
        "HDL_FILES=$GM/src/hdl/ai/v_src/peripheral/t_wsa/t_wsa.sv"
    sw_refused "worktree sim: an include directory of the main checkout's src/hdl/import/ refused as outside the workspace (L2, J4)" \
        'Include directory outside the workspace' private/t_ws wsim private/t_ws TB=sv \
        "SIM_INCDIRS=$GM/src/hdl/import/v_src/peripheral/t_wsi/include"
    sw_refused "worktree sim: a file of the main checkout's private tree named by its absolute path refused as outside (L2, J4)" \
        'HDL_FILES: file outside its place|HDL file outside the workspace' private/t_ws wsim private/t_ws TB=sv \
        "HDL_FILES=$GM/src/hdl/private/v_src/peripheral/t_ws/t_ws.sv"
    sw_refused "worktree sim: the main checkout's private include named by its absolute path refused as outside the workspace (L2, J4)" \
        'Include directory outside the workspace' private/t_ws wsim private/t_ws TB=sv \
        "SIM_INCDIRS=$GM/src/hdl/private/v_src/common/include"
    # L1, J4: the redirected path obeys today's file rules in the main
    # checkout.
    ln -s t_ws.sv "$PRIV_M/peripheral/t_ws/t_lnk.sv"
    sw_refused "worktree sim: a redirected design file missing in the main checkout refused (L1, J4)" \
        'HDL file not found in the main checkout' private/t_ws wsim private/t_ws TB=sv \
        "HDL_FILES=\$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_ws/t_none.sv"
    sw_refused "worktree sim: a redirected design file that is a symbolic link in the main checkout refused (L1, J4)" \
        'must not be a symbolic link' private/t_ws wsim private/t_ws TB=sv \
        "HDL_FILES=\$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_ws/t_lnk.sv"
    rm -f "$PRIV_M/peripheral/t_ws/t_lnk.sv"
    # CR-3004: a lexical .. that climbs out of the redirected prefix is
    # refused (its target, which exists, lies outside the main
    # checkout's private tree); a .. that stays inside is redirected.
    sw_refused "worktree sim: a design file whose .. climbs out of the redirected prefix refused (L2, J4, CR-3004)" \
        'HDL file outside the private tree of the main checkout' private/t_ws wsim private/t_ws TB=sv \
        "HDL_FILES=\$(RTL_SRC_DIR)/hdl/private/v_src/../../ai/v_src/peripheral/t_wsa/t_wsa.sv"
    sw_refused "worktree sim: an include directory whose .. climbs out of the redirected prefix refused (L2, J4, CR-3004)" \
        'Include directory outside the private tree of the main checkout' private/t_ws wsim private/t_ws TB=sv \
        "SIM_INCDIRS=$GW/src/hdl/private/.."
    fake_reset
    expect_ok "worktree sim (stand-ins): a .. that stays inside the redirected prefix is read from the main checkout (L1, J4, CR-3004)" \
        wsim private/t_ws TB=sv "HDL_FILES=\$(RTL_SRC_DIR)/hdl/private/v_src/common/../peripheral/t_ws/t_ws.sv"
    expect_eq "  the design file is the main checkout's (L1, J4, CR-3004)" \
        "$(printf '%s\n' "$PRIV_M/peripheral/t_ws/t_ws.sv" "$PD_W/src/tb/tb_t_ws.sv")" "$(sv_srcs | sw_resolve "$PD_W")"

    # J8: the ai project names no file and no include directory of
    # either private tree.
    AF='$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_wsa/t_wsa.sv'
    SW_AI_ANY="($(i15_file_pat ai)|$(i15_inc_pat ai)|outside)"
    sw_refused "worktree sim ai: a file named by the worktree's private path refused (J8, I13)" \
        "$(i15_file_pat ai)" ai/t_wsa wsim ai/t_wsa TB=sv "HDL_FILES=$AF \$(RTL_SRC_DIR)/hdl/private/v_src/common/c_wprv.sv"
    sw_refused "worktree sim ai: a file named by the main checkout's private path refused (J8, I13)" \
        "$SW_AI_ANY" ai/t_wsa wsim ai/t_wsa TB=sv "HDL_FILES=$AF $GM/src/hdl/private/v_src/common/c_wprv.sv"
    sw_refused "worktree sim ai: an include directory named by the worktree's private path refused (J8, I15)" \
        "$(i15_inc_pat ai)" ai/t_wsa wsim ai/t_wsa TB=sv "SIM_INCDIRS=$GW/src/hdl/private/v_src/common/include"
    sw_refused "worktree sim ai: an include directory named by the main checkout's private path refused (J8, I15)" \
        "$SW_AI_ANY" ai/t_wsa wsim ai/t_wsa TB=sv "SIM_INCDIRS=$GM/src/hdl/private/v_src/common/include"
    sw_refused "worktree sim ai: the worktree's private root itself as an include directory refused (J8, J9, CR-2202)" \
        "$(i15_inc_pat ai)" ai/t_wsa wsim ai/t_wsa TB=sv "SIM_INCDIRS=$GW/src/hdl/private"
    sw_refused "worktree sim ai: HDL_KIND=private in the ai place brings no private include (J8, I15)" \
        "$(i15_inc_pat private)" ai/t_wsa wsim ai/t_wsa TB=sv HDL_KIND=private
    if [[ "$(id -u)" == 0 ]]; then
        not_tested "worktree sim ai: the main checkout's src/hdl/private/ cannot be entered" "a user other than root"
    else
        chmod 000 "$GM/src/hdl/private"
        sw_refused "worktree sim ai: the main checkout's src/hdl/private/ cannot be entered: refused before any tool runs (J8, J9)" \
            "$SW_MAIN_RES_PAT" ai/t_wsa wsim ai/t_wsa TB=sv
        chmod 755 "$GM/src/hdl/private"
    fi

    # P1, J1: when private_root.sh cannot tell the main checkout, make
    # sim stops before any tool runs, for every kind.
    for kv in "GIT_CEILING_DIRECTORIES=$GW" "GIT_DIR=$GM/.git"; do
        for p in private/t_ws import/t_wsi ai/t_wsa; do
            sw_refused "worktree sim: ${kv%%=*} set stops make sim of $p (P1, J1)" "$(sw_root_pat "${kv%%=*}")" "$p" \
                env "$kv" make -C "$(sw_pd "$GW" "$p")" --no-print-directory sim TB=sv
        done
    done
    expect_eq "  nothing below the worktree's own src/hdl/private/ (P1, J1)" "" "$(sw_no_private)"

    # L4, J6: the fail-closed checks of the summary hold in the worktree
    # and cover the main checkout's path.
    fake_reset
    expect_ok "worktree sim (stand-ins): run before the fail-closed rows" wsim private/t_ws TB=sv
    cp "$PD_W/reports/sim/SUMMARY.md" "$TMP/sw_sum_keep.txt"
    for vc in "Verilator 9.999 built in $GM/tools:a path of the main checkout" \
        "Verilator 9.999 built in $GM:the main checkout root" \
        "Verilator 9.999 built in $GM/src/hdl/private/v_src:the main checkout's private tree" \
        "Verilator 9.999 built by $(id -un):the user name"; do
        t="${vc%%:*}"; why="${vc#*:}"
        fake_reset
        echo "$t" > "$FAKE/version_text"
        expect_fail "worktree sim: tool line with $why: SUMMARY.md not written (L4, J6)" \
            'SUMMARY\.md not written: it would contain' wsim private/t_ws TB=sv
        expect_eq "  SUMMARY.md unchanged (L4, J6)" "same" \
            "$(cmp -s "$PD_W/reports/sim/SUMMARY.md" "$TMP/sw_sum_keep.txt" && echo same || echo changed)"
    done
    fake_reset

    # S-4 X2, X6: in the worktree xsim-enc reads the encrypted files below
    # the main checkout's src/hdl/enc/ in place; a src/hdl/enc/ of the
    # worktree itself (here with a plain file, which would stop the way)
    # is not read.
    ENC_M="$GM/src/hdl/enc/v_src/peripheral/t_ws"
    fake_envelope "$ENC_M/u_t_ws_001.sv"
    mkdir -p "$GW/src/hdl/enc/v_src/peripheral/t_ws"
    cp "$TMP/t_plain.sv" "$GW/src/hdl/enc/v_src/peripheral/t_ws/u_t_ws_002.sv"
    MB="$(sw_tree "$GM")"
    fake_reset
    expect_ok "worktree sim (stand-ins): xsim-enc of t_ws from the main checkout's src/hdl/enc/ (S-4 X2, X6)" \
        wsim private/t_ws SRC=enc ENC_IPS=peripheral/t_ws
    expect_eq "  xvlog: the directory of the encrypted files in the main checkout, the private shared include, src/tb; the IP's own include left out" \
        "$(printf '%s\n' "$ENC_M" "$PRIV_M/common/include" "$PD_W/src/tb")" "$(xv_incs | sw_resolve "$PD_W")"
    expect_eq "  xvlog: the encrypted file of the main checkout and the testbench; the IP's plain file left out" \
        "$(printf '%s\n' "$ENC_M/u_t_ws_001.sv" "$PD_W/src/tb/tb_t_ws.sv")" "$(xv_srcs | sw_resolve "$PD_W")"
    expect_eq "  PASS with its counts" "PASS|encrypted: 1 file of 1 directory; plain shared: 0 files; plain left out: 1 file" \
        "$(awk -F' *[|] *' '$2 == "xsim-enc" { print $4 "|" $5 }' "$PD_W/reports/sim/SUMMARY.md")"
    expect_eq "  nothing changed in the main checkout, nothing below the worktree's own src/hdl/private/" "$MB" \
        "$(sw_tree "$GM")$(sw_no_private)"
    cp "$TMP/t_plain.sv" "$ENC_M/u_t_ws_002.sv"
    fake_reset
    expect_fail "worktree sim (stand-ins): a plain file in the main checkout's src/hdl/enc/ stops xsim-enc (S-4 X4)" \
        'Simulation FAIL: 0 passed, 1 failed' wsim private/t_ws SRC=enc ENC_IPS=peripheral/t_ws
    cp "$OUT" "$TMP/out_keep.txt"
    expect_grep "  the output names the file and the main checkout" \
        '^\[ERROR\] xsim-enc: a file of ENC_IPS is not a protected envelope: src/hdl/enc/v_src/peripheral/t_ws/u_t_ws_002\.sv \(main checkout\)$' \
        "$TMP/out_keep.txt"
    expect_eq "  no tool called" "0 0" "$(sw_called)"
    rm -rf "$GW/src/hdl/enc" "$GM/src/hdl/enc"
    fake_reset

    # The tools: the same results in the worktree as in the main
    # checkout.
    if [[ $HAVE_VL -eq 1 ]]; then
        sw_env "$HAVE_VL" "$VL_BIN" "$HAVE_VV" "$VV_ROOT"
        for p in private/t_ws import/t_wsi; do
            expect_ok "worktree sim (Verilator): $p PASS in both Verilator ways (L1, J4, J7)" wsim "$p" SIMULATOR=verilator
            expect_eq "  results PASS PASS (L1, J4)" "PASS| PASS|" \
                "$(awk -F' *[|] *' '$2 == "verilator-sv" || $2 == "verilator-cpp" { printf "%s%s|%s", s, $4, $5; s = " " }' \
                    "$(sw_pd "$GW" "$p")/reports/sim/SUMMARY.md")"
            gsim "$p" SIMULATOR=verilator >"$OUT" 2>&1
            expect_eq "  the summary equals the main checkout's (L4, J6)" "$(sw_summary "$GM" "$p")" "$(sw_summary "$GW" "$p")"
        done
        expect_eq "  nothing below the worktree's own src/hdl/private/ (L1, J4)" "" "$(sw_no_private)"
        sw_env 1 "$FAKE/verilator" 1 "$FAKE/vivado"
    else
        not_tested "worktree sim with Verilator: t_ws and t_wsi" Verilator
    fi
    if [[ $HAVE_VV -eq 1 ]]; then
        sw_env "$HAVE_VL" "$VL_BIN" "$HAVE_VV" "$VV_ROOT"
        expect_ok "worktree sim (xsim): private t_ws PASS (L1, J4, J7)" wsim private/t_ws SIMULATOR=xsim
        expect_eq "  xsim-sv PASS (L1, J4)" "PASS|" \
            "$(awk -F' *[|] *' '$2 == "xsim-sv" { print $4 "|" $5 }' "$PD_W/reports/sim/SUMMARY.md")"
        expect_eq "  nothing below the worktree's own src/hdl/private/ (L1, J4)" "" "$(sw_no_private)"
        if [[ $HAVE_ENC -eq 1 ]]; then
            # A private IP is encrypted in the main checkout (its one
            # design file: no top information is read).
            printf 'export VIVADO_VERSION=%s\n' "$VV_VERSION" >> "$GM/local/env.sh"
            expect_ok "main checkout (Vivado): make encryption of t_ws (S-4 X6)" \
                make -C "$GM" --no-print-directory encryption FILE=src/hdl/private/v_src/peripheral/t_ws/t_ws.sv
            expect_eq "  the result is in the main checkout, the worktree has no src/hdl/enc/" "yes " \
                "$([[ -f "$ENC_M/u_t_ws_001.sv" ]] && echo yes || echo no) $(ls -d "$GW/src/hdl/enc" 2>/dev/null)"
            expect_ok "worktree sim (xsim): xsim-enc of t_ws PASS from the main checkout's encrypted file (S-4 X2, X6)" \
                wsim private/t_ws SRC=enc ENC_IPS=peripheral/t_ws
            expect_eq "  xsim-enc PASS" "PASS|encrypted: 1 file of 1 directory; plain shared: 0 files; plain left out: 1 file" \
                "$(awk -F' *[|] *' '$2 == "xsim-enc" { print $4 "|" $5 }' "$PD_W/reports/sim/SUMMARY.md")"
            expect_eq "  nothing below the worktree's own src/hdl/private/, no symbolic link (S-4 X2)" "" \
                "$(sw_no_private)$(sw_links)"
            rm -rf "$GM/src/hdl/enc"
        else
            not_tested "worktree sim with the Vivado simulator: xsim-enc of t_ws" "Vivado (encrypt, xvhdl)"
        fi
        sw_env 1 "$FAKE/verilator" 1 "$FAKE/vivado"
    else
        not_tested "worktree sim with the Vivado simulator: t_ws" "Vivado simulator"
    fi
    expect_eq "worktree sim: no symbolic link left in the worktree (L1)" "" "$(sw_links)"
fi

# ============================================================
# Result
# ============================================================

echo ""
echo "Simulation Test: $PASS passed, $FAIL failed, $SKIP not tested"
if [[ $FAIL -ne 0 ]]; then
    exit 1
fi
