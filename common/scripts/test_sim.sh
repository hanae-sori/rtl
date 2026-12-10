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
# one of them those cases are NOT TESTED.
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

unset HDL_TOP HDL_FILES MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
unset HDL_KIND HDL_CATEGORY CATEGORY KIND NAME PART LOCAL
unset SIM_TOP SIM_FILES SIM_CPP_FILES SIM_DEFINES SIMULATOR TB SIM_BUILD_JOBS
unset SIM_ARG_PROJECT SIM_ARG_TOP SIM_ARG_FILES SIM_ARG_TB_TOP SIM_ARG_TB_FILES
unset SIM_ARG_CPP_FILES SIM_ARG_DEFINES SIM_ARG_INCDIRS SIM_ARG_SIMULATOR SIM_ARG_TB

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
    rm -f "$FAKE"/run_output* "$FAKE/build_fail" "$FAKE/verilator_calls" "$FAKE/xsim_calls"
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
: > "$WS/common/scripts/upload_imports.txt"
: > "$WS/common/scripts/upload_releases.txt"
: > "$WS/common/scripts/local_projects.txt"

# Tools of the real machine configuration. Only these values are
# read; the subshell keeps every other setting out.
REAL_CFG=""
if [[ -f "$RTL_ROOT/local/env.sh" ]]; then
    REAL_CFG="$( (source "$RTL_ROOT/local/env.sh" >/dev/null 2>&1
        printf '%s\n%s\n%s\n%s\n' "${ENABLE_VERILATOR:-0}" "${RTL_VERILATOR_BIN:-}" \
            "${ENABLE_VIVADO:-0}" "${VIVADO_ROOT:-}") )"
fi
VL_BIN="$(printf '%s\n' "$REAL_CFG" | sed -n 2p)"
VV_ROOT="$(printf '%s\n' "$REAL_CFG" | sed -n 4p)"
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
# xsim_calls.
: > "$FAKE/vivado/settings64.sh"
for tool in xvlog xelab xsim; do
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
if [[ "$TOOL" == xsim ]]; then
    f="$FAKE/run_output_xsim-sv"; [[ -f "$f" ]] || f="$FAKE/run_output"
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
expect_fail "inputs: no testbench top, that way alone" "xsim-sv: SIM_TOP is not set" sim SIMULATOR=xsim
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
expect_fail "tools: Vivado disabled, that way alone" "xsim-sv: Vivado is disabled on this machine" sim SIMULATOR=xsim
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
expect_fail "tools: Vivado simulator that does not run, that way alone" "xsim-sv: xsim does not run" sim SIMULATOR=xsim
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
# Result
# ============================================================

echo ""
echo "Simulation Test: $PASS passed, $FAIL failed, $SKIP not tested"
if [[ $FAIL -ne 0 ]]; then
    exit 1
fi
