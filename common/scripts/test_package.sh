#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Workspace IP Packaging Regression Test
# ============================================================
# Usage: make test-package
#
# Runs make package and make release (common/make/ip.mk,
# common/scripts/run_package.sh, common/tcl/package_ip.tcl) in a
# temporary copy of the workspace (Makefile, common/) with its own
# local/env.sh and tiny fixtures generated at runtime. The real
# workspace, src/, ip_projects/, ip/, and local/env.sh are never
# read for sources or modified.
# A fake Vivado (a shell script) covers the checks of
# run_package.sh. The cases that need the tool run with the Vivado
# of the real local/env.sh; without it they are NOT TESTED.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tool in make cmp diff find; do
    command -v "$tool" >/dev/null 2>&1 ||
        { echo "[ERROR] $tool not found."; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_package_test.XXXXXX")" ||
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

unset HDL_TOP HDL_FILES MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
unset HDL_KIND HDL_CATEGORY CATEGORY KIND NAME PART LOCAL ENC STEP
unset PKG_ARG_PROJECT PKG_ARG_KIND PKG_ARG_CATEGORY PKG_ARG_TOP PKG_ARG_FILES
unset RTL_PKG_TOP RTL_PKG_FILES RTL_PKG_HEADERS RTL_PKG_FW_DIR RTL_PKG_SUMMARY
unset RTL_PKG_IP_NAME RTL_PKG_IP_VERSION RTL_VIVADO_LOG_DIR

TMP_P="$(cd "$TMP" && pwd -P)"
WS="$TMP_P/ws"
PART_NAME="xc7z020clg484-1"
IP="$WS/ip_projects/ai/peripheral/t_pkg"
SRC="$WS/src/hdl/ai/v_src/peripheral/t_pkg"
FW="$WS/src/fw/ai/peripheral/t_pkg"
S='$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/t_pkg'
FAKE="$TMP_P/fake"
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

# expect_absent <name> <path>
expect_absent() {
    if [[ -e "$2" || -L "$2" ]]; then
        ls -ld "$2" >"$OUT" 2>&1
        report fail "$1"
    else
        report ok "$1"
    fi
}

# expect_present <name> <path>
expect_present() {
    if [[ -e "$2" ]]; then
        report ok "$1"
    else
        echo "missing: $2" >"$OUT"
        report fail "$1"
    fi
}

package() { make -C "${PKG_DIR:-$IP}" --no-print-directory package "$@"; }
release() { make -C "${PKG_DIR:-$IP}" --no-print-directory release "$@"; }

# Number of fake Vivado runs so far.
fake_runs() {
    local n=0
    [[ -f "$FAKE/runs" ]] && n="$(wc -l < "$FAKE/runs" | tr -d ' ')"
    printf '%s' "$n"
}

# Names of everything below a directory, with file checksums.
tree_sum() {
    (cd "$1" && find . | LC_ALL=C sort | while IFS= read -r f; do
        if [[ -f "$f" && ! -L "$f" ]]; then cksum "$f"; else echo "$f"; fi
    done)
}

# Machine configuration of the temporary workspace:
# write_env <enable_vivado> <vivado_root> <allow_release> [<version>]
write_env() {
    sed -e '/^export ENABLE_VIVADO=/d' -e '/^export VIVADO_VERSION=/d' \
        -e '/^export VIVADO_ROOT=/d' -e '/^export ALLOW_IP_RELEASE=/d' \
        -e 's/@ENABLE_[A-Z_]*@/0/' -e 's/@[A-Z_]*@//' \
        "$WS/common/templates/env.sh.example" > "$WS/local/env.sh"
    {
        printf 'export ENABLE_VIVADO=%s\n' "$1"
        printf 'export VIVADO_VERSION=%s\n' "${4:-2023.1}"
        printf 'export VIVADO_ROOT=%q\n' "$2"
        printf 'export ALLOW_IP_RELEASE=%s\n' "$3"
    } >> "$WS/local/env.sh"
}

# Project Makefile lines HDL_TOP and HDL_FILES (before the include
# line): set_files <project_dir> <top> <files text>
set_files() {
    local mk="$1/Makefile"
    grep -v -e '^HDL_TOP ' -e '^HDL_FILES ' "$mk" > "$TMP/mk.new"
    {
        grep -v '^include ' "$TMP/mk.new"
        printf 'HDL_TOP   := %s\n' "$2"
        printf 'HDL_FILES  = %s\n' "$3"
        grep '^include ' "$TMP/mk.new"
    } > "$mk"
}

# ============================================================
# Setup
# ============================================================

echo "[INFO] Temporary workspace: $TMP"

mkdir -p "$WS/local" "$FAKE/root/bin" "$TMP/outside"
cp "$RTL_ROOT/Makefile" "$WS/"
cp -R "$RTL_ROOT/common" "$WS/"
: > "$WS/common/scripts/upload_imports.conf"
: > "$WS/common/scripts/upload_releases.conf"
: > "$WS/common/scripts/local_projects.conf"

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
    -x "$VV_ROOT/bin/vivado" ]]; then
    HAVE_VV=1
    echo "[INFO] Vivado: $VV_VERSION"
else
    echo "[INFO] Vivado not available: tool-dependent cases are NOT TESTED."
fi

# Fake Vivado. It records its arguments and the RTL_PKG_* values
# and acts by the word in $FAKE/mode:
#   pass       package with component.xml and the given design
#              files and headers in src/, summary with PASS
#   exit3      exit code 3, nothing written
#   late3      as pass, then exit code 3
#   nosummary  package, no summary, exit code 0
#   integrity  package, summary with FAIL, exit code 0
#   link       as pass, with a symbolic link in the package
#   extra      as pass, with a file in src/ that was not given
#   changed    as pass, with a given file changed in src/
#   stray      as pass, with a file outside the places of a package
#   drvextra   as pass, with a driver file that the sources lack
#   bdextra    as pass, with a bd/bd.tcl that is not the project's
#   xguiother  as pass, with a customization GUI of its own
#   othernote  as pass, but names another directory as its package
#   nonote     as pass, without naming its package
#   nonoteextra  as extra, without naming its package
: > "$FAKE/root/settings64.sh"
cat > "$FAKE/root/bin/vivado" <<EOF
#!/usr/bin/env bash
FAKE="$FAKE"
EOF
cat >> "$FAKE/root/bin/vivado" <<'EOF'
echo run >> "$FAKE/runs"
printf '%s\n' "$@" > "$FAKE/args"
for key in TOP FILES HEADERS FW_DIR SUMMARY IP_NAME IP_VERSION; do
    name="RTL_PKG_$key"
    printf '%s' "${!name-<unset>}" > "$FAKE/env_$key"
done
project=""
while [[ $# -gt 0 ]]; do
    if [[ "$1" == -tclargs ]]; then project="$2"; break; fi
    shift
done
mode="$(cat "$FAKE/mode")"
[[ "$mode" == exit3 ]] && exit 3
part="$(sed -n 's/^set FPGA_PART[[:space:]]*//p' "$project/vivado/config.tcl" | head -n 1)"
out="$project/vivado/build/2023_1/$part/package"
if [[ -n "${RTL_PKG_OUT_NOTE:-}" && "$mode" != nonote && "$mode" != nonoteextra ]]; then
    if [[ "$mode" == othernote ]]; then
        mkdir -p "$project/vivado/build/2023_1/t-other/package"
        echo other > "$project/vivado/build/2023_1/t-other/package/t_other.txt"
        echo "vivado/build/2023_1/t-other/package/" > "$RTL_PKG_OUT_NOTE"
    else
        echo "vivado/build/2023_1/$part/package/" > "$RTL_PKG_OUT_NOTE"
    fi
fi
rm -rf "$out"
mkdir -p "$out/src"
echo "<component>$RTL_PKG_IP_NAME $RTL_PKG_IP_VERSION</component>" > "$out/component.xml"
last=""
while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    cp "$f" "$out/src/"
    last="$out/src/${f##*/}"
done <<< "$RTL_PKG_FILES
$RTL_PKG_HEADERS"
[[ "$mode" == link ]] && ln -s /etc/hostname "$out/src/link.v"
[[ "$mode" == extra || "$mode" == nonoteextra ]] && echo "module t_extra; endmodule" > "$out/src/t_extra.v"
[[ "$mode" == changed ]] && echo "// changed" >> "$last"
[[ "$mode" == stray ]] && { mkdir -p "$out/doc"; echo stray > "$out/doc/notes.txt"; }
drv="$out/drivers/${RTL_PKG_IP_NAME}_v${RTL_PKG_IP_VERSION/./_}/src"
[[ "$mode" == drvextra ]] && { mkdir -p "$drv"; echo 'int x;' > "$drv/t_other.c"; }
[[ "$mode" == bdextra ]] && { mkdir -p "$out/bd"; echo '# other' > "$out/bd/bd.tcl"; }
xgui="$out/xgui/${RTL_PKG_IP_NAME}_v${RTL_PKG_IP_VERSION/./_}.tcl"
[[ "$mode" == xguiother ]] && { mkdir -p "$out/xgui"; echo '# other' > "$xgui"; }
[[ "$mode" == nosummary ]] && exit 0
result=PASS
[[ "$mode" == integrity ]] && result=FAIL
{
    echo "# IP Package Summary: $RTL_PKG_IP_NAME"
    echo
    echo "- VLNV      : hanaesori:ip:$RTL_PKG_IP_NAME:$RTL_PKG_IP_VERSION"
    echo "- Tool      : Vivado 2023.1"
    echo "- Integrity : $result"
    echo "- Output    : vivado/build/2023_1/$part/package/"
    echo
    echo "## Packaged Files"
    echo
    (cd "$out" && find . -type f | sed 's|^\./||' | LC_ALL=C sort | sed 's/^/- /')
} > "$RTL_PKG_SUMMARY"
[[ "$mode" == late3 ]] && exit 3
exit 0
EOF
chmod +x "$FAKE/root/bin/vivado"
echo pass > "$FAKE/mode"
write_env 1 "$FAKE/root" 1

# IP projects from the generator: ai (t_pkg), import (t_imp),
# private (t_prv), and a name with upper case letters (T_Up).
for spec in "t_pkg ai" "t_imp import" "t_prv private" "T_Up ai"; do
    set -- $spec
    make -C "$WS" --no-print-directory ip NAME="$1" CATEGORY=peripheral KIND="$2" \
        PART="$PART_NAME" > "$TMP/make_ip_$1.txt" 2>&1 ||
        { echo "[ERROR] make ip failed for $1:"; cat "$TMP/make_ip_$1.txt"; exit 1; }
done
IMP="$WS/ip_projects/import/peripheral/t_imp"
PRV="$WS/ip_projects/private/peripheral/t_prv"
UPP="$WS/ip_projects/ai/peripheral/T_Up"
BUILD="vivado/build/2023_1/$PART_NAME"

# Fixture: a small AXI4-Lite slave (Verilog-2001 top, one
# SystemVerilog submodule, one header) and a standalone driver.
mkdir -p "$FW/standalone/data" "$FW/standalone/src" "$SRC/include/sub" "$SRC/sub"
cat > "$SRC/include/t_pkg_defs.vh" <<'EOF'
`ifndef T_PKG_DEFS_VH
`define T_PKG_DEFS_VH
`define T_PKG_ID 32'h54504b47
`endif
EOF
echo '// header in a subdirectory: not packaged' > "$SRC/include/sub/t_deep.vh"
echo 'not a header' > "$SRC/include/notes.txt"
cat > "$SRC/t_pkg_cnt.sv" <<'EOF'
`timescale 1ns/1ps
`default_nettype none
module t_pkg_cnt #(
    parameter int unsigned W = 8
) (
    input  wire logic     clk,
    input  wire logic     rstn,
    input  wire logic     en_i,
    output logic [W-1:0]  cnt_o
);
    always_ff @(posedge clk)
        if (!rstn)     cnt_o <= '0;
        else if (en_i) cnt_o <= cnt_o + 1'b1;
endmodule
`default_nettype wire
EOF
cat > "$SRC/t_pkg.v" <<'EOF'
`timescale 1ns/1ps
`include "t_pkg_defs.vh"
`default_nettype none
module t_pkg #(
    parameter integer CNT_W = 8
) (
    input  wire        s_axi4_aclk,
    input  wire        s_axi4_aresetn,
    input  wire [3:0]  s_axi4_awaddr,
    input  wire [2:0]  s_axi4_awprot,
    input  wire        s_axi4_awvalid,
    output wire        s_axi4_awready,
    input  wire [31:0] s_axi4_wdata,
    input  wire [3:0]  s_axi4_wstrb,
    input  wire        s_axi4_wvalid,
    output wire        s_axi4_wready,
    output wire [1:0]  s_axi4_bresp,
    output reg         s_axi4_bvalid,
    input  wire        s_axi4_bready,
    input  wire [3:0]  s_axi4_araddr,
    input  wire [2:0]  s_axi4_arprot,
    input  wire        s_axi4_arvalid,
    output wire        s_axi4_arready,
    output reg  [31:0] s_axi4_rdata,
    output wire [1:0]  s_axi4_rresp,
    output reg         s_axi4_rvalid,
    input  wire        s_axi4_rready,
    output wire [CNT_W-1:0] cnt_o
);
    reg [31:0] reg_ctrl;
    wire wr = s_axi4_awvalid & s_axi4_wvalid & ~s_axi4_bvalid;
    wire rd = s_axi4_arvalid & ~s_axi4_rvalid;

    assign s_axi4_awready = wr;
    assign s_axi4_wready  = wr;
    assign s_axi4_arready = rd;
    assign s_axi4_bresp   = 2'b00;
    assign s_axi4_rresp   = 2'b00;

    always @(posedge s_axi4_aclk)
        if (!s_axi4_aresetn) begin
            reg_ctrl      <= 32'd0;
            s_axi4_bvalid <= 1'b0;
            s_axi4_rvalid <= 1'b0;
            s_axi4_rdata  <= 32'd0;
        end else begin
            if (wr) begin
                if (s_axi4_awaddr[3:2] == 2'd1 && s_axi4_wstrb[0]) reg_ctrl <= s_axi4_wdata;
                s_axi4_bvalid <= 1'b1;
            end else if (s_axi4_bready) s_axi4_bvalid <= 1'b0;
            if (rd) begin
                s_axi4_rdata  <= (s_axi4_araddr[3:2] == 2'd0) ? `T_PKG_ID : reg_ctrl;
                s_axi4_rvalid <= 1'b1;
            end else if (s_axi4_rready) s_axi4_rvalid <= 1'b0;
        end

    t_pkg_cnt #(.W(CNT_W)) u_t_pkg_cnt (
        .clk   (s_axi4_aclk),
        .rstn  (s_axi4_aresetn),
        .en_i  (reg_ctrl[0]),
        .cnt_o (cnt_o)
    );
endmodule
`default_nettype wire
EOF
cat > "$FW/common/t_pkg_regs.h" <<'EOF'
#ifndef T_PKG_REGS_H
#define T_PKG_REGS_H
#define T_PKG_ID_OFFSET   0x00
#define T_PKG_CTRL_OFFSET 0x04
#endif
EOF
cat > "$FW/standalone/data/t_pkg.mdd" <<'EOF'
OPTION psf_version = 2.1;

BEGIN DRIVER t_pkg
  OPTION supported_peripherals = (t_pkg);
  OPTION copyfiles = all;
  OPTION VERSION = 1.0;
  OPTION NAME = t_pkg;
END DRIVER
EOF
cat > "$FW/standalone/data/t_pkg.tcl" <<'EOF'
proc generate {drv_handle} {
    xdefine_include_file $drv_handle "xparameters.h" "T_PKG" "NUM_INSTANCES" "DEVICE_ID" "C_S_AXI4_BASEADDR" "C_S_AXI4_HIGHADDR"
}
EOF
cat > "$FW/standalone/src/t_pkg.h" <<'EOF'
#ifndef T_PKG_H
#define T_PKG_H
#include "xil_io.h"
#include "t_pkg_regs.h"
void T_PKG_Enable(UINTPTR base, int on);
#endif
EOF
cat > "$FW/standalone/src/t_pkg.c" <<'EOF'
#include "t_pkg.h"
void T_PKG_Enable(UINTPTR base, int on)
{
    Xil_Out32(base + T_PKG_CTRL_OFFSET, on ? 1U : 0U);
}
EOF
: > "$FW/standalone/src/.gitkeep"
mkdir -p "$FW/standalone/src/.hidden"
echo 'not packaged' > "$FW/standalone/src/.hidden/x.c"

GOOD_FILES="$S/t_pkg_cnt.sv $S/t_pkg.v"
set_files "$IP" t_pkg "$GOOD_FILES"
cp "$IP/Makefile" "$TMP/Makefile.good"

# Sources of the other fixtures: one plain file each.
for spec in "import t_imp" "ai T_Up"; do
    set -- $spec
    mkdir -p "$WS/src/hdl/$1/v_src/peripheral/$2"
    printf 'module %s (input wire a_i, output wire y_o);\n    assign y_o = a_i;\nendmodule\n' "$2" \
        > "$WS/src/hdl/$1/v_src/peripheral/$2/$2.v"
done
set_files "$IMP" t_imp '$(RTL_SRC_DIR)/hdl/import/v_src/peripheral/t_imp/t_imp.v'
set_files "$UPP" T_Up '$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/T_Up/T_Up.v'
mkdir -p "$WS/src/hdl/private/v_src/peripheral/t_prv" "$WS/src/hdl/private/v_src/common"
printf 'module t_prv (input wire a_i, output wire y_o);\n    assign y_o = a_i;\nendmodule\n' \
    > "$WS/src/hdl/private/v_src/peripheral/t_prv/t_prv.v"
cp "$WS/src/hdl/private/v_src/peripheral/t_prv/t_prv.v" "$WS/src/hdl/private/v_src/common/t_shared.v"
set_files "$PRV" t_prv '$(RTL_SRC_DIR)/hdl/private/v_src/peripheral/t_prv/t_prv.v'

# ============================================================
# Usage and place of the project
# ============================================================

expect_fail "usage: no mode" "Usage: run 'make package'" \
    "$WS/common/scripts/run_package.sh"
expect_fail "usage: unknown mode" "Usage: run 'make package'" \
    env PKG_ARG_PROJECT="$IP" "$WS/common/scripts/run_package.sh" publish
expect_fail "usage: no project" "Usage: run 'make package'" \
    "$WS/common/scripts/run_package.sh" package
expect_fail "place: directory outside ip_projects" "Not an IP project directory" \
    env PKG_ARG_PROJECT="$WS/common" PKG_ARG_KIND=ai PKG_ARG_CATEGORY=peripheral \
    "$WS/common/scripts/run_package.sh" package
expect_fail "place: kind directory" "Not an IP project directory" \
    env PKG_ARG_PROJECT="$WS/ip_projects/ai/peripheral" PKG_ARG_KIND=ai \
    PKG_ARG_CATEGORY=peripheral "$WS/common/scripts/run_package.sh" package
expect_fail "place: missing directory" "Project directory not found" \
    env PKG_ARG_PROJECT="$WS/ip_projects/ai/peripheral/none" PKG_ARG_KIND=ai \
    PKG_ARG_CATEGORY=peripheral "$WS/common/scripts/run_package.sh" package

before="$(fake_runs)"
expect_fail "kind: private IP is not packaged" "kind private is not packaged" \
    env PKG_DIR="$PRV" make -C "$PRV" --no-print-directory package
expect_fail "kind: private IP is not released" "kind private is not packaged" \
    make -C "$PRV" --no-print-directory release
expect_fail "kind: HDL_KIND of the Makefile differs from the place" "do not match its place" \
    package HDL_KIND=import
expect_fail "kind: HDL_CATEGORY of the Makefile differs from the place" "do not match its place" \
    package HDL_CATEGORY=bus
expect_fail "kind: a private project that names itself ai" "do not match its place" \
    make -C "$PRV" --no-print-directory package HDL_KIND=ai
expect_eq "kind: Vivado did not run for a refused kind" "$before" "$(fake_runs)"
expect_absent "kind: no build directory in the private project" "$PRV/vivado/build"

# I6 (part C): a shared project ip_projects/<kind>/<category>/common/
# is not one IP: make package and make release are refused there, in
# every kind, before Vivado runs, also with a module given as the top;
# nothing is written below the project or ip/.
for k in ai import private; do
    make -C "$WS" --no-print-directory ip NAME=common CATEGORY=peripheral KIND="$k" \
        PART="$PART_NAME" > "$TMP/make_ip_common_$k.txt" 2>&1 ||
        { echo "[ERROR] make ip failed for the shared project of $k:"; cat "$TMP/make_ip_common_$k.txt"; exit 1; }
done
mkdir -p "$WS/src/hdl/ai/v_src/peripheral/common"
printf 'module c_mod (input wire a_i, output wire y_o);\n    assign y_o = a_i;\nendmodule\n' \
    > "$WS/src/hdl/ai/v_src/peripheral/common/c_mod.v"
SHP_AI="$WS/ip_projects/ai/peripheral/common"
{
    grep -v '^include ' "$SHP_AI/Makefile"
    echo 'HDL_FILES_c_mod = $(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/common/c_mod.v'
    grep '^include ' "$SHP_AI/Makefile"
} > "$TMP/mk.shared" && cp "$TMP/mk.shared" "$SHP_AI/Makefile"
before="$(fake_runs)"
ws_before="$(tree_sum "$WS/ip_projects"; ls -A "$WS/ip" 2>/dev/null)"
for k in ai import private; do
    SHD="$WS/ip_projects/$k/peripheral/common"
    expect_fail "shared project ($k): make package refused (I6)" '[Ss]hared project' \
        make -C "$SHD" --no-print-directory package
    expect_fail "shared project ($k): make release refused (I6)" '[Ss]hared project' \
        make -C "$SHD" --no-print-directory release
done
expect_fail "shared project (ai): make package HDL_TOP=c_mod refused (I6)" '[Ss]hared project' \
    make -C "$SHP_AI" --no-print-directory package HDL_TOP=c_mod
expect_fail "shared project (ai): make package with HDL_TOP and HDL_FILES refused (I6)" '[Ss]hared project' \
    make -C "$SHP_AI" --no-print-directory package HDL_TOP=c_mod \
    'HDL_FILES=$(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/common/c_mod.v'
expect_fail "shared project (ai): make release HDL_TOP=c_mod refused (I6)" '[Ss]hared project' \
    make -C "$SHP_AI" --no-print-directory release HDL_TOP=c_mod
# D-3 (decision accepted by the Lead): PROJECT_NAME common in the
# directory of an ordinary IP is refused as well.
cp "$IP/Makefile" "$TMP/mk.keep_d3"
sed 's/^PROJECT_NAME[[:space:]]*:=.*/PROJECT_NAME := common/' "$TMP/mk.keep_d3" > "$IP/Makefile"
expect_eq "fixture: t_pkg with PROJECT_NAME common" 1 "$(grep -c '^PROJECT_NAME := common$' "$IP/Makefile")"
ws_before_d3="$(tree_sum "$WS/ip_projects")"
expect_fail "ordinary: PROJECT_NAME common in the directory t_pkg, make package refused (D-3, I6)" \
    '[Ss]hared project' make -C "$IP" --no-print-directory package
expect_fail "ordinary: PROJECT_NAME common in the directory t_pkg, make release refused (D-3, I6)" \
    '[Ss]hared project' make -C "$IP" --no-print-directory release
expect_eq "  nothing changed below ip_projects/ (D-3)" "$ws_before_d3" "$(tree_sum "$WS/ip_projects")"
cp "$TMP/mk.keep_d3" "$IP/Makefile"
expect_eq "shared project: Vivado did not run (I6)" "$before" "$(fake_runs)"
expect_eq "shared project: nothing changed below ip_projects/ and ip/ (I6)" "$ws_before" \
    "$(tree_sum "$WS/ip_projects"; ls -A "$WS/ip" 2>/dev/null)"
for k in ai import private; do
    expect_absent "shared project ($k): no build directory (I6)" "$WS/ip_projects/$k/peripheral/common/vivado/build"
done
rm -rf "$WS/ip_projects/ai/peripheral/common" "$WS/ip_projects/import/peripheral/common" \
    "$WS/ip_projects/private/peripheral/common" "$WS/src/hdl/ai/v_src/peripheral/common" \
    "$WS/src/hdl/ai/vhd_src/peripheral/common" "$WS/src/hdl/import/v_src/peripheral/common" \
    "$WS/src/hdl/import/vhd_src/peripheral/common" "$WS/src/hdl/private/v_src/peripheral/common" \
    "$WS/src/hdl/private/vhd_src/peripheral/common"

# ============================================================
# Inputs
# ============================================================

before="$(fake_runs)"
expect_fail "input: HDL_TOP missing" "HDL_TOP is not set" package HDL_TOP=
expect_fail "input: HDL_TOP invalid" "Invalid HDL_TOP" package 'HDL_TOP=t_pkg;x'
expect_fail "input: HDL_FILES empty" "HDL_FILES is empty" package HDL_FILES=
expect_fail "input: VHDL file" "accepts only .sv and .v files" \
    package "HDL_FILES=$WS/src/hdl/ai/vhd_src/peripheral/t_pkg/x.vhd"
expect_fail "input: header in HDL_FILES" "accepts only .sv and .v files" \
    package "HDL_FILES=$SRC/include/t_pkg_defs.vh"
expect_fail "input: missing file" "HDL file not found" \
    package "HDL_FILES=$SRC/none.v"
ln -s "$SRC/t_pkg.v" "$SRC/t_link.v"
expect_fail "input: symbolic link" "must not be a symbolic link" \
    package "HDL_FILES=$SRC/t_link.v"
rm -f "$SRC/t_link.v"
echo 'module t_out; endmodule' > "$TMP/outside/t_out.v"
expect_fail "input: file outside the workspace" "is not packaged" \
    package "HDL_FILES=$TMP/outside/t_out.v"
expect_fail "input: file of the kind private" "is not packaged" \
    package "HDL_FILES=$SRC/t_pkg.v $WS/src/hdl/private/v_src/peripheral/t_prv/t_prv.v"
expect_fail "input: shared private code" "is not packaged" \
    package "HDL_FILES=$SRC/t_pkg.v $WS/src/hdl/private/v_src/common/t_shared.v"
# A directory link below ai/ that leads into private/.
ln -s "$WS/src/hdl/private/v_src/peripheral/t_prv" "$SRC/sub/prv"
expect_fail "input: private file through a directory link" "is not packaged" \
    package "HDL_FILES=$SRC/sub/prv/t_prv.v"
rm -f "$SRC/sub/prv"
mkdir -p "$WS/src/hdl/ai/other" "$IP/src/hdl/enc/v_src" "$IP/src/tb"
echo 'module t_other; endmodule' > "$WS/src/hdl/ai/other/t_other.v"
expect_fail "input: file below ai/ outside the language directories" "is not packaged" \
    package "HDL_FILES=$WS/src/hdl/ai/other/t_other.v"
echo 'module t_enc; endmodule' > "$IP/src/hdl/enc/v_src/t_enc.v"
expect_fail "input: file of the project's own src/hdl" "is not packaged" \
    package "HDL_FILES=src/hdl/enc/v_src/t_enc.v"
echo 'module t_tb; endmodule' > "$IP/src/tb/t_tb.v"
expect_fail "input: testbench file" "is not packaged" \
    package "HDL_FILES=src/tb/t_tb.v"
# Headers: no symbolic link, and none on the way to include/ (a
# link into private/ would give its headers to the tool).
ln -s "$SRC/include/t_pkg_defs.vh" "$SRC/include/t_linked.svh"
expect_fail "input: header that is a symbolic link" "Header must be a regular file" package
rm -f "$SRC/include/t_linked.svh"
mkdir -p "$WS/src/hdl/private/v_src/peripheral/t_prv/include"
echo '// private header' > "$WS/src/hdl/private/v_src/peripheral/t_prv/include/t_secret.vh"
mv "$SRC/include" "$TMP/include.off"
ln -s "$WS/src/hdl/private/v_src/peripheral/t_prv/include" "$SRC/include"
expect_fail "input: include/ is a link into private/" "reached through a symbolic link" package
rm -f "$SRC/include"
mv "$TMP/include.off" "$SRC/include"
# The IP directory itself is a link into private/; the design files
# are named at another place below ai/.
mv "$SRC" "$TMP/src.off"
ln -s "$WS/src/hdl/private/v_src/peripheral/t_prv" "$SRC"
expect_fail "input: IP source directory is a link into private/" "reached through a symbolic link" \
    package "HDL_FILES=$WS/src/hdl/ai/v_src/peripheral/T_Up/T_Up.v" HDL_TOP=T_Up
rm -f "$SRC"
mv "$TMP/src.off" "$SRC"
echo 'not a directory' > "$TMP/include.file"
mv "$SRC/include" "$TMP/include.off"
cp "$TMP/include.file" "$SRC/include"
expect_fail "input: include is a file" "is not a directory" package
rm -f "$SRC/include"
mv "$TMP/include.off" "$SRC/include"

# Two files of one name (the package holds them in one directory).
mkdir -p "$WS/src/hdl/ai/v_src/peripheral/T_Up/sub"
cp "$SRC/t_pkg.v" "$WS/src/hdl/ai/v_src/peripheral/T_Up/sub/t_pkg.v"
expect_fail "input: two design files of one name" "Two packaged files have the name 't_pkg.v'" \
    package "HDL_FILES=$SRC/t_pkg.v $WS/src/hdl/ai/v_src/peripheral/T_Up/sub/t_pkg.v"
rm -rf "$WS/src/hdl/ai/v_src/peripheral/T_Up/sub"

# Driver sources and the project's packaging files: no links.
ln -s "$WS/src/hdl/private/v_src/peripheral/t_prv" "$FW/standalone/src/rtl"
expect_fail "input: directory link below standalone/" "Symbolic link below src/fw/ai/peripheral/t_pkg/standalone" package
rm -f "$FW/standalone/src/rtl"
ln -s "$SRC/t_pkg.v" "$FW/standalone/data/t_linked.v"
expect_fail "input: file link below standalone/" "Symbolic link below src/fw/ai/peripheral/t_pkg/standalone" package
rm -f "$FW/standalone/data/t_linked.v"
ln -s "$FW/standalone/src/t_pkg.h" "$FW/common/t_linked.h"
expect_fail "input: link below common/" "Symbolic link below src/fw/ai/peripheral/t_pkg/standalone" package
rm -f "$FW/common/t_linked.h"
mv "$FW/standalone" "$TMP/standalone.off"
ln -s "$TMP/standalone.off" "$FW/standalone"
expect_fail "input: standalone/ is a link" "Symbolic link below src/fw/ai/peripheral/t_pkg/standalone" package
rm -f "$FW/standalone"
mv "$TMP/standalone.off" "$FW/standalone"
mv "$FW" "$TMP/fw.off"
ln -s "$TMP/fw.off" "$FW"
expect_fail "input: driver directory is a link" "driver directory of the IP is not a directory or is reached" package
rm -f "$FW"
mv "$TMP/fw.off" "$FW"
ln -s "$TMP/outside/t_out.v" "$IP/package/bd/bd.tcl"
expect_fail "input: link below package/ of the project" "Symbolic link below package/" package
rm -f "$IP/package/bd/bd.tcl"
expect_eq "input: Vivado did not run for refused inputs" "$before" "$(fake_runs)"

# Packaging settings.
cp "$IP/package/config.tcl" "$TMP/config.good"
mv "$IP/package/config.tcl" "$TMP/config.off"
expect_fail "config: settings file missing" "Settings file not found" package
for bad in "IP_NAME 1bad" "IP_NAME a-b" "IP_NAME a/b" "IP_VERSION 1" "IP_VERSION 1.0.0" \
    "IP_VERSION v1.0" "IP_VERSION 1.x"; do
    set -- $bad
    sed "s|^set $1 .*|set $1 $2|" "$TMP/config.good" > "$IP/package/config.tcl"
    expect_fail "config: $1 '$2' refused" "Invalid $1" package
done
cp "$TMP/config.good" "$IP/package/config.tcl"
expect_eq "config: Vivado did not run for refused settings" "$before" "$(fake_runs)"

# Outputs must not be symbolic links.
mv "$IP/reports/resource" "$TMP/resource.off"
ln -s "$TMP/outside" "$IP/reports/resource"
expect_fail "output: reports/resource is a symbolic link" "must not be a symbolic link" package
rm -f "$IP/reports/resource"
mv "$TMP/resource.off" "$IP/reports/resource"
ln -s "$TMP/outside" "$IP/reports/resource/PACKAGE.md"
expect_fail "output: PACKAGE.md is a symbolic link" "must not be a symbolic link" package
rm -f "$IP/reports/resource/PACKAGE.md"
mkdir -p "$IP/vivado"
ln -s "$TMP/outside" "$IP/vivado/build"
expect_fail "output: vivado/build is a symbolic link" "must not be a symbolic link" package
rm -f "$IP/vivado/build"
expect_eq "output: Vivado did not run for refused outputs" "$before" "$(fake_runs)"

# W7 (part S-3): the packaged top is a plain Verilog wrapper: HDL_FILES
# must hold a file named <HDL_TOP>.v (the kinds ai and import; private
# is refused as before). Refused before Vivado runs; nothing changes.
mkdir -p "$SRC/svtop"
cp "$SRC/t_pkg_cnt.sv" "$SRC/svtop/t_pkg.sv"
W7_BEFORE="$(tree_sum "$IP"; tree_sum "$IMP")"
expect_fail "top (ai): a SystemVerilog top refused, the message says what to do (W7)" \
    "HDL_FILES holds no file t_pkg_cnt\.v of HDL_TOP: the packaged top is a plain Verilog wrapper\. make ip NAME=t_pkg CATEGORY=peripheral KIND=ai STEP=wrapper generates t_pkg_wrapper\.v; then set HDL_TOP := t_pkg_wrapper and add that file to HDL_FILES in the project Makefile\." \
    package HDL_TOP=t_pkg_cnt "HDL_FILES=$SRC/t_pkg_cnt.sv"
expect_fail "top (ai): HDL_FILES without the file of HDL_TOP refused (W7)" "HDL_FILES holds no file t_pkg\.v of HDL_TOP" \
    package "HDL_FILES=$SRC/t_pkg_cnt.sv"
expect_fail "top (ai): <HDL_TOP>.sv instead of <HDL_TOP>.v refused (W7)" "HDL_FILES holds no file t_pkg\.v of HDL_TOP" \
    package "HDL_FILES=$SRC/t_pkg_cnt.sv $SRC/svtop/t_pkg.sv"
# make release takes only the package of a passed make package run
# (its summary): after a refused top there is none to release.
expect_fail "top (ai): after a refused top make release finds no passed package (W7)" \
    "does not report a passed integrity check" release HDL_TOP=t_pkg_cnt "HDL_FILES=$SRC/t_pkg_cnt.sv"
expect_fail "top (import): a top without its .v file refused (W7)" \
    "HDL_FILES holds no file t_imp_core\.v of HDL_TOP: .* make ip NAME=t_imp CATEGORY=peripheral KIND=import STEP=wrapper generates t_imp_wrapper\.v" \
    make -C "$IMP" --no-print-directory package HDL_TOP=t_imp_core
expect_eq "top: Vivado did not run for a refused top (W7)" "$before" "$(fake_runs)"
expect_eq "top: nothing changed in the projects (W7)" "$W7_BEFORE" "$(tree_sum "$IP"; tree_sum "$IMP")"
rm -rf "$SRC/svtop"

# ============================================================
# Package with the fake Vivado
# ============================================================

echo '// second header' > "$SRC/include/t_pkg_more.svh"
echo '// hidden header' > "$SRC/include/.t_hidden.vh"
expect_ok "fake: make package succeeds" package
cp "$OUT" "$TMP/fake_pass.txt"
expect_grep "fake: message names the kind and plain sources" \
    "Packaging t_pkg 1\.0 \(kind ai, plain sources\)" "$TMP/fake_pass.txt"
expect_eq "fake: Vivado arguments" \
    "-mode batch -notrace -source $WS/common/tcl/package_ip.tcl -tclargs $IP t_pkg" \
    "$(grep -v -e '^-log$' -e '^-journal$' -e '^-tempDir$' -e '/local/logs/vivado/' "$FAKE/args" | tr '\n' ' ' | sed 's/ $//')"
expect_eq "fake: top" "t_pkg" "$(cat "$FAKE/env_TOP")"
expect_eq "fake: design files, absolute, in order" \
    "$SRC/t_pkg_cnt.sv $SRC/t_pkg.v" "$(tr '\n' ' ' < "$FAKE/env_FILES" | sed 's/ $//')"
expect_eq "fake: headers directly in include/, no hidden or other files" \
    "$SRC/include/t_pkg_defs.vh $SRC/include/t_pkg_more.svh" \
    "$(tr '\n' ' ' < "$FAKE/env_HEADERS" | sed 's/ $//')"
# Shell options from the environment do not change the header list.
for opt in failglob dotglob nullglob nocaseglob; do
    expect_ok "fake: make package with BASHOPTS=$opt" env BASHOPTS="$opt" \
        make -C "$IP" --no-print-directory package
    expect_eq "fake: header list with BASHOPTS=$opt" \
        "$SRC/include/t_pkg_defs.vh $SRC/include/t_pkg_more.svh" \
        "$(tr '\n' ' ' < "$FAKE/env_HEADERS" | sed 's/ $//')"
done
mv "$SRC/include" "$TMP/include.off"
mkdir "$SRC/include"
expect_ok "fake: include/ without headers, BASHOPTS=failglob" env BASHOPTS=failglob \
    make -C "$IP" --no-print-directory package
expect_eq "fake: no headers passed" "" "$(cat "$FAKE/env_HEADERS")"
rmdir "$SRC/include"
mv "$TMP/include.off" "$SRC/include"
expect_eq "fake: driver directory" "$FW" "$(cat "$FAKE/env_FW_DIR")"
expect_eq "fake: summary path" "$IP/reports/resource/PACKAGE.md" "$(cat "$FAKE/env_SUMMARY")"
expect_eq "fake: name and version" "t_pkg 1.0" "$(cat "$FAKE/env_IP_NAME") $(cat "$FAKE/env_IP_VERSION")"
expect_present "fake: Vivado log directory in the workspace" "$WS/local/logs/vivado"
rm -f "$SRC/include/t_pkg_more.svh" "$SRC/include/.t_hidden.vh"

expect_ok "fake: import IP is packaged" make -C "$IMP" --no-print-directory package
expect_eq "fake: import IP has no headers" "" "$(cat "$FAKE/env_HEADERS")"
expect_ok "fake: project-relative file names" \
    package 'HDL_FILES=../../../../src/hdl/ai/v_src/peripheral/t_pkg/t_pkg.v'
expect_eq "fake: relative name becomes absolute" "$SRC/t_pkg.v" \
    "$(tr '\n' ' ' < "$FAKE/env_FILES" | sed 's/ $//')"
expect_ok "fake: an ai IP may use import code" \
    package "HDL_FILES=$SRC/t_pkg.v $WS/src/hdl/import/v_src/peripheral/t_imp/t_imp.v"
mv "$FW" "$TMP/fw.off"
expect_ok "fake: IP without a driver directory" package
expect_eq "fake: no driver directory passed" "" "$(cat "$FAKE/env_FW_DIR")"
mv "$TMP/fw.off" "$FW"

# Failures of the tool run. A summary of an earlier run must not
# stand for a failed one.
expect_ok "fake: package again (summary present)" package
expect_grep "fake: summary reports PASS" "^- Integrity : PASS$" "$IP/reports/resource/PACKAGE.md"
# I14 (review CR-2003): a PKG_ARG_* value on the make command line stops
# make package and make release before Vivado runs; the summary stays.
# In the environment the value of ip.mk wins, as before.
before="$(fake_runs)"
sum_before="$(cksum < "$IP/reports/resource/PACKAGE.md")"
for v in PKG_ARG_PROJECT PKG_ARG_KIND PKG_ARG_CATEGORY PKG_ARG_TOP PKG_ARG_FILES PKG_ARG_SHARED; do
    expect_fail "I14: $v on the make command line, make package refused (I14)" \
        "$v cannot be given on the make command line" package "$v=x"
    expect_fail "I14: $v on the make command line, make release refused (I14)" \
        "$v cannot be given on the make command line" release "$v=x"
done
expect_eq "I14: Vivado did not run (I14)" "$before" "$(fake_runs)"
expect_eq "I14: PACKAGE.md unchanged (I14)" "$sum_before" "$(cksum < "$IP/reports/resource/PACKAGE.md")"
expect_absent "I14: nothing released (I14)" "$WS/ip"
# Only after a failure above does ip/ exist: removed so that the
# failure is reported once, not again by the release rows below.
rm -rf "$WS/ip"
before="$(fake_runs)"
# PKG_ARG_SHARED=1 or PKG_ARG_TOP=no_such_top would stop the run if
# they were used.
rm -f "$IP/reports/resource/PACKAGE.md"
expect_ok "I14: PKG_ARG_SHARED=1 PKG_ARG_TOP=no_such_top in the environment, the values of ip.mk win (I14)" \
    env PKG_ARG_SHARED=1 PKG_ARG_TOP=no_such_top make -C "$IP" --no-print-directory package
expect_eq "  Vivado ran once (I14)" "$((before + 1))" "$(fake_runs)"
expect_grep "  summary of that run reports PASS (I14)" "^- Integrity : PASS$" "$IP/reports/resource/PACKAGE.md"
echo exit3 > "$FAKE/mode"
expect_fail "fail: Vivado exit code" "Packaging failed \(Vivado exit 3\)" package
expect_absent "fail: earlier summary removed" "$IP/reports/resource/PACKAGE.md"
expect_fail "fail: release after a failed run" "does not report a passed integrity check" release
expect_absent "fail: nothing released" "$WS/ip"
# The tool stopped before it named its package: the package of the
# earlier run stays, without a summary.
expect_present "fail: the package of the earlier run stays" "$IP/$BUILD/package/component.xml"
echo nosummary > "$FAKE/mode"
expect_fail "fail: no summary" "did not report a passed integrity check" package
PKG_MD="$IP/reports/resource/PACKAGE.md"
# A tool that does not name its package: checked after the run.
echo nonote > "$FAKE/mode"
expect_ok "fake: make package without the package note" package
expect_grep "fake: summary of that run" "^- Integrity : PASS$" "$PKG_MD"
echo nonoteextra > "$FAKE/mode"
expect_fail "fail: refused package of a tool that did not name it" "Unexpected file in the package" package
expect_absent "fail: that package removed" "$IP/$BUILD/package"
echo '# own' > "$IP/package/xgui/t_pkg_v1_0.tcl"
for spec in "integrity:did not report a passed integrity check" \
    "late3:Packaging failed \(Vivado exit 3\)" \
    "link:Symbolic link in the package" \
    "extra:Unexpected file in the package \(not a checked design file or header\): src/t_extra.v" \
    "changed:Unexpected file in the package \(not a checked design file or header\): src/" \
    "stray:Unexpected file in the package: doc/notes.txt" \
    "drvextra:Unexpected file in the package \(not a driver source\): drivers/t_pkg_v1_0/src/t_other.c" \
    "bdextra:Unexpected file in the package \(not the project's package/bd/bd.tcl\): bd/bd.tcl" \
    "xguiother:Unexpected file in the package \(not the project's package/xgui/t_pkg_v1_0.tcl\)" \
    "othernote:does not name the package of this run"; do
    echo pass > "$FAKE/mode"
    expect_ok "fail: good run before mode ${spec%%:*}" package
    echo "${spec%%:*}" > "$FAKE/mode"
    expect_fail "fail: mode ${spec%%:*}" "${spec#*:}" package
    expect_absent "fail: no summary left after mode ${spec%%:*}" "$PKG_MD"
    expect_absent "fail: package removed after mode ${spec%%:*}" "$IP/$BUILD/package"
    expect_fail "fail: release after mode ${spec%%:*}" "does not report a passed integrity check" release
done
expect_absent "fail: the other named directory removed as well" "$IP/vivado/build/2023_1/t-other/package"
rm -rf "$IP/vivado/build/2023_1/t-other"
rm -f "$IP/package/xgui/t_pkg_v1_0.tcl"
expect_absent "fail: nothing released after the failures" "$WS/ip"
echo pass > "$FAKE/mode"
# A driver file that the package holds but the sources do not.
expect_ok "fail: good run before the driver check" package
mkdir -p "$IP/$BUILD/package/drivers/t_pkg_v1_0/src"
echo 'int x;' > "$IP/$BUILD/package/drivers/t_pkg_v1_0/src/t_other.c"
expect_fail "fail: release of a package that differs from its summary" \
    "does not hold the files that reports/resource/PACKAGE.md lists" release
expect_absent "fail: nothing released for the changed package" "$WS/ip"

write_env 0 "$FAKE/root" 1
before="$(fake_runs)"
expect_fail "disabled: make package with ENABLE_VIVADO=0" "Vivado is disabled" package
expect_eq "disabled: Vivado did not run" "$before" "$(fake_runs)"
write_env 1 "$FAKE/root" 1

# ============================================================
# Release
# ============================================================

REL="$WS/ip/hanaesori/2023_1"
expect_ok "release: package for the release" package
PKG_SUM="$(tree_sum "$IP/$BUILD/package")"

write_env 1 "$FAKE/root" 0
expect_fail "release: ALLOW_IP_RELEASE=0" "IP release is not allowed on this machine" release
write_env 0 "$FAKE/root" 1
expect_fail "release: ENABLE_VIVADO=0" "Vivado is disabled" release
write_env 1 "$FAKE/root" 1
expect_absent "release: nothing released while refused" "$WS/ip"

echo t_pkg > "$WS/common/scripts/upload_releases.conf"
expect_fail "release: IP of the release list" "is in the release list" release
echo 'Bad Name' > "$WS/common/scripts/upload_releases.conf"
expect_fail "release: refused release list" "release list is refused" release
printf 't_pkg_v1_0\nt_other\n' > "$WS/common/scripts/upload_releases.conf"
expect_absent "release: nothing released for a listed IP" "$WS/ip"

mv "$IP/$BUILD/package" "$TMP/package.off"
expect_fail "release: no package" "No package found" release
mv "$TMP/package.off" "$IP/$BUILD/package"
cp "$IP/reports/resource/PACKAGE.md" "$TMP/PACKAGE.good"
sed 's/:1\.0$/:1.1/' "$TMP/PACKAGE.good" > "$IP/reports/resource/PACKAGE.md"
expect_fail "release: summary of another version" "does not report a passed integrity check" release
sed 's/:t_pkg:1\.0$/:t_pkg2:1.0/' "$TMP/PACKAGE.good" > "$IP/reports/resource/PACKAGE.md"
expect_fail "release: summary of another name" "does not report a passed integrity check" release
sed 's/^- Tool      : .*/- Tool      : Vivado 2025.2/' "$TMP/PACKAGE.good" > "$IP/reports/resource/PACKAGE.md"
expect_fail "release: summary of another tool version" "does not report a passed integrity check" release
sed 's|^- Output    : .*|- Output    : ../../../../src/hdl/private/|' "$TMP/PACKAGE.good" > "$IP/reports/resource/PACKAGE.md"
expect_fail "release: summary that names another place" "names no package of Vivado 2023.1" release
cp "$TMP/PACKAGE.good" "$IP/reports/resource/PACKAGE.md"
# A stale package of another Vivado version beside a good summary.
mkdir -p "$IP/vivado/build/2025_2/$PART_NAME/package/src"
echo '<component/>' > "$IP/vivado/build/2025_2/$PART_NAME/package/component.xml"
echo 'module t_old; endmodule' > "$IP/vivado/build/2025_2/$PART_NAME/package/src/t_old.v"
write_env 1 "$FAKE/root" 1 2025.2
expect_fail "release: stale package of another Vivado version" "does not report a passed integrity check" release
write_env 1 "$FAKE/root" 1 '2023.1/../x'
expect_fail "release: invalid VIVADO_VERSION" "Invalid VIVADO_VERSION" release
write_env 1 "$FAKE/root" 1
expect_absent "release: nothing released from the stale package" "$WS/ip"
rm -rf "$IP/vivado/build/2025_2"
mv "$IP/$BUILD/package" "$TMP/package.real"
ln -s "$TMP/package.real" "$IP/$BUILD/package"
expect_fail "release: package directory is a symbolic link" "No package found" release
rm -f "$IP/$BUILD/package"
mv "$TMP/package.real" "$IP/$BUILD/package"

mkdir -p "$TMP/ip_real/hanaesori"
ln -s "$TMP/ip_real" "$WS/ip"
expect_fail "release: ip/ is a symbolic link" "must not be a symbolic link" release
rm -f "$WS/ip"
mkdir -p "$WS/ip"
ln -s "$TMP/ip_real/hanaesori" "$WS/ip/hanaesori"
expect_fail "release: ip/hanaesori is a symbolic link" "must not be a symbolic link" release
rm -f "$WS/ip/hanaesori"
expect_eq "release: nothing behind the links" "" "$(find "$TMP/ip_real" -type f)"

mkdir -p "$REL"
ln -s "$TMP/outside" "$REL/t_pkg_v1_0"
expect_fail "release: target is a symbolic link" "Release already exists" release
rm -f "$REL/t_pkg_v1_0"
echo keep > "$REL/t_pkg_v1_0"
expect_fail "release: target is a file" "Release already exists" release
rm -f "$REL/t_pkg_v1_0"

expect_ok "release: make release succeeds" release
cp "$OUT" "$TMP/release.txt"
expect_grep "release: message names the place" \
    "Released \(plain sources, local only\): ip/hanaesori/2023_1/t_pkg_v1_0" "$TMP/release.txt"
expect_grep "release: message says it is not uploaded" "It is not uploaded" "$TMP/release.txt"
expect_eq "release: content equals the package" "$PKG_SUM" "$(tree_sum "$REL/t_pkg_v1_0")"
expect_eq "release: only the release directory below <ver>" "t_pkg_v1_0" "$(ls -A "$REL")"
expect_eq "release: package untouched" "$PKG_SUM" "$(tree_sum "$IP/$BUILD/package")"

REL_SUM="$(tree_sum "$REL/t_pkg_v1_0")"
expect_fail "release: a released version is never overwritten" "Release already exists" release
expect_eq "release: first release unchanged" "$REL_SUM" "$(tree_sum "$REL/t_pkg_v1_0")"

sed 's/^set IP_VERSION .*/set IP_VERSION 1.1/' "$TMP/config.good" > "$IP/package/config.tcl"
expect_fail "release: new version without a new package" "does not report a passed integrity check" release
expect_ok "release: package of version 1.1" package
expect_ok "release: version 1.1 released beside 1.0" release
expect_eq "release: both versions present" "t_pkg_v1_0 t_pkg_v1_1" "$(ls -A "$REL" | tr '\n' ' ' | sed 's/ $//')"
expect_eq "release: version 1.0 still unchanged" "$REL_SUM" "$(tree_sum "$REL/t_pkg_v1_0")"
cp "$TMP/config.good" "$IP/package/config.tcl"

expect_ok "release: import IP packaged" make -C "$IMP" --no-print-directory package
expect_ok "release: import IP released" make -C "$IMP" --no-print-directory release
expect_present "release: import IP release directory" "$REL/t_imp_v1_0/component.xml"
expect_ok "release: IP name with upper case letters packaged" \
    make -C "$UPP" --no-print-directory package
expect_ok "release: IP name with upper case letters released" \
    make -C "$UPP" --no-print-directory release
expect_present "release: directory keeps the letter case" "$REL/T_Up_v1_0/component.xml"

write_env 1 "$FAKE/root" 1 2025.2
expect_fail "release: summary of this Vivado version is needed" "with Vivado 2025.2" release
write_env 1 "$FAKE/root" 1

# ============================================================
# Package with Vivado
# ============================================================

if [[ "$HAVE_VV" != 1 ]]; then
    not_tested "vivado: packaging, release and use of the IP with the tool"
else
    write_env 1 "$VV_ROOT" 1 "$VV_VERSION"
    VER="${VV_VERSION//./_}"
    VBUILD="$IP/vivado/build/$VER/$PART_NAME"
    VREL="$WS/ip/hanaesori/$VER"
    rm -rf "$WS/ip" "$IP/vivado/build"
    cp "$TMP/Makefile.good" "$IP/Makefile"
    printf 'proc init {cellpath otherInfo} {\n}\n' > "$IP/package/bd/bd.tcl"
    printf 'set_property company_url {https://example.invalid/t_pkg} $core\n' > "$IP/package/core.tcl"

    expect_ok "vivado: make package succeeds" package
    cp "$OUT" "$TMP/vv_package.txt"
    SUMMARY="$IP/reports/resource/PACKAGE.md"
    expect_present "vivado: component.xml" "$VBUILD/package/component.xml"
    expect_grep "vivado: summary VLNV" "^- VLNV      : hanaesori:ip:t_pkg:1\.0$" "$SUMMARY"
    expect_grep "vivado: summary integrity PASS" "^- Integrity : PASS$" "$SUMMARY"
    expect_grep "vivado: summary says plain sources" "^- Sources   : plain \(not encrypted\)$" "$SUMMARY"
    expect_grep "vivado: summary driver" "^- Driver    : drivers/t_pkg_v1_0$" "$SUMMARY"
    expect_eq "vivado: packaged files" \
        "bd/bd.tcl component.xml drivers/t_pkg_v1_0/data/t_pkg.mdd drivers/t_pkg_v1_0/data/t_pkg.tcl drivers/t_pkg_v1_0/src/t_pkg.c drivers/t_pkg_v1_0/src/t_pkg.h drivers/t_pkg_v1_0/src/t_pkg_regs.h src/t_pkg.v src/t_pkg_cnt.sv src/t_pkg_defs.vh xgui/t_pkg_v1_0.tcl" \
        "$(sed -n 's/^- \([^ ]*\)$/\1/p' "$SUMMARY" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
    expect_eq "vivado: summary lists what the package holds" \
        "$(cd "$VBUILD/package" && find . -type f | sed 's|^\./||' | LC_ALL=C sort)" \
        "$(sed -n 's/^- \([^ ]*\)$/\1/p' "$SUMMARY" | LC_ALL=C sort)"
    expect_no_fixed "vivado: summary holds no path of this machine" "$TMP_P" "$SUMMARY"
    expect_ok "vivado: packaged source equals the workspace source" \
        cmp "$SRC/t_pkg.v" "$VBUILD/package/src/t_pkg.v"
    expect_grep "vivado: AXI interface inferred" 'spirit:name="aximm"' "$VBUILD/package/component.xml"
    expect_grep "vivado: driver file set" "xilinx_softwaredriver" "$VBUILD/package/component.xml"
    expect_grep "vivado: block design script file set" "xilinx_blockdiagram" "$VBUILD/package/component.xml"
    expect_grep "vivado: package/core.tcl changed the core" "https://example.invalid/t_pkg" "$VBUILD/package/component.xml"
    expect_absent "vivado: work directory removed" "$VBUILD/package_work"
    expect_eq "vivado: nothing but the package in the build directory" "package" "$(ls -A "$VBUILD")"

    # A second run replaces the package; the project's own
    # customization GUI replaces the generated one.
    echo stale > "$VBUILD/package/stale.txt"
    { echo "# hand-written"; cat "$VBUILD/package/xgui/t_pkg_v1_0.tcl"; } > "$IP/package/xgui/t_pkg_v1_0.tcl"
    expect_ok "vivado: second run succeeds" package
    expect_absent "vivado: earlier package replaced" "$VBUILD/package/stale.txt"
    expect_ok "vivado: customization GUI of the project is used" \
        cmp "$IP/package/xgui/t_pkg_v1_0.tcl" "$VBUILD/package/xgui/t_pkg_v1_0.tcl"

    # The tool first names the core after the top module, with
    # version 1.0, and generates a customization GUI of that name:
    # only the one of the IP name and version stays in the package.
    cat > "$SRC/t_pkg_alt.v" <<'EOF'
`timescale 1ns/1ps
module t_pkg_alt (
    input  wire       clk,
    output reg  [3:0] cnt_o
);
    always @(posedge clk) cnt_o <= cnt_o + 4'd1;
endmodule
EOF
    sed 's/^set IP_VERSION .*/set IP_VERSION 1.2/' "$TMP/config.good" > "$IP/package/config.tcl"
    expect_ok "vivado: top module of another name than the IP, version 1.2" \
        package HDL_TOP=t_pkg_alt "HDL_FILES=$SRC/t_pkg_alt.v"
    expect_eq "vivado: only the customization GUI of the IP name and version" "t_pkg_v1_2.tcl" \
        "$(ls -A "$VBUILD/package/xgui" 2>&1 | tr '\n' ' ' | sed 's/ $//')"
    expect_eq "vivado: the core names that file only" "xgui/t_pkg_v1_2.tcl" \
        "$(grep -o 'xgui/[A-Za-z0-9_]*\.tcl' "$VBUILD/package/component.xml" 2>&1 | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//')"
    expect_grep "vivado: summary VLNV of that package" "^- VLNV      : hanaesori:ip:t_pkg:1\.2$" "$SUMMARY"
    cp "$TMP/config.good" "$IP/package/config.tcl"
    expect_ok "vivado: top module of another name, customization GUI of the project" \
        package HDL_TOP=t_pkg_alt "HDL_FILES=$SRC/t_pkg_alt.v"
    expect_eq "vivado: only the customization GUI of the IP name" "t_pkg_v1_0.tcl" \
        "$(ls -A "$VBUILD/package/xgui" 2>&1 | tr '\n' ' ' | sed 's/ $//')"
    expect_ok "vivado: it is the project's customization GUI" \
        cmp "$IP/package/xgui/t_pkg_v1_0.tcl" "$VBUILD/package/xgui/t_pkg_v1_0.tcl"
    rm -f "$SRC/t_pkg_alt.v"

    # Both readers of package/config.tcl must see the same name.
    { cat "$TMP/config.good"; echo 'set IP_NAME t_other'; } > "$IP/package/config.tcl"
    expect_fail "vivado: a second IP_NAME line is refused" "Packaging failed" package
    cp "$OUT" "$TMP/vv_twice.txt"
    expect_grep "vivado: message of the refused settings" "must be plain 'set IP_NAME <name>'" "$TMP/vv_twice.txt"
    expect_absent "vivado: no summary after the refused settings" "$SUMMARY"
    cp "$TMP/config.good" "$IP/package/config.tcl"

    # Failures with the tool: a core that names a missing file, a
    # changed VLNV, and a file that package/core.tcl adds.
    cp "$IP/package/core.tcl" "$TMP/core.good"
    printf 'ipx::add_file src/t_missing.v [ipx::get_file_groups xilinx_anylanguagesynthesis -of_objects $core]\n' \
        > "$IP/package/core.tcl"
    expect_fail "vivado: core that names a missing file" "Packaging failed" package
    cp "$OUT" "$TMP/vv_missing.txt"
    expect_grep "vivado: message names the missing file" "the package does not hold: src/t_missing.v" "$TMP/vv_missing.txt"
    expect_absent "vivado: no summary after the missing file" "$SUMMARY"
    expect_absent "vivado: no package after the missing file" "$VBUILD/package"
    printf 'ipx::add_file xgui/t_extra.tcl [ipx::get_file_groups xilinx_anylanguagesynthesis -of_objects $core]\n' \
        > "$IP/package/core.tcl"
    expect_fail "vivado: core that names a missing file below xgui/" "Packaging failed" package
    cp "$OUT" "$TMP/vv_missing_xgui.txt"
    expect_grep "vivado: message names the missing file below xgui/" "the package does not hold: xgui/t_extra.tcl" \
        "$TMP/vv_missing_xgui.txt"
    expect_absent "vivado: no package after the missing file below xgui/" "$VBUILD/package"
    printf 'ipx::add_file {%s} [ipx::get_file_groups xilinx_anylanguagesynthesis -of_objects $core]\n' \
        "$WS/src/hdl/private/v_src/peripheral/t_prv/include/t_secret.vh" > "$IP/package/core.tcl"
    expect_fail "vivado: core that names a file outside the package" "Packaging failed" package
    cp "$OUT" "$TMP/vv_outside.txt"
    expect_grep "vivado: message names the file outside" "the package does not hold: .*t_secret.vh" "$TMP/vv_outside.txt"
    expect_absent "vivado: no summary after the file outside" "$SUMMARY"
    expect_absent "vivado: no package after the file outside" "$VBUILD/package"
    printf 'set_property name t_renamed $core\n' > "$IP/package/core.tcl"
    expect_fail "vivado: package/core.tcl changes the name" "Packaging failed" package
    cp "$OUT" "$TMP/vv_vlnv.txt"
    expect_grep "vivado: message of the changed VLNV" "must not change the VLNV" "$TMP/vv_vlnv.txt"
    expect_absent "vivado: no summary after the changed VLNV" "$SUMMARY"
    expect_absent "vivado: no package after the changed VLNV" "$VBUILD/package"
    printf 'file mkdir [file join $out doc]\n' > "$IP/package/core.tcl"
    expect_fail "vivado: package/core.tcl does not see the variables of the script" "Packaging failed" package
    cp "$OUT" "$TMP/vv_scope.txt"
    expect_grep "vivado: message of the unknown variable" 'read "out": no such variable' "$TMP/vv_scope.txt"
    # Its own variables do not change the result.
    { cat "$TMP/core.good"; printf 'set name other\nset ip_name other\nset ver_dir other\nset fw_dir ""\n'; } \
        > "$IP/package/core.tcl"
    expect_ok "vivado: package/core.tcl with variables of its own" package
    expect_present "vivado: register header still packaged" "$VBUILD/package/drivers/t_pkg_v1_0/src/t_pkg_regs.h"
    mv "$IP/package/bd" "$TMP/bd.off"
    printf 'file mkdir [file join $::out bd]\nfile copy {%s} [file join $::out bd bd.tcl]\n' \
        "$WS/src/hdl/private/v_src/peripheral/t_prv/include/t_secret.vh" > "$IP/package/core.tcl"
    expect_fail "vivado: bd/bd.tcl that is not the project's" \
        "Unexpected file in the package \(not the project's package/bd/bd.tcl\)" package
    expect_absent "vivado: package with that bd/bd.tcl removed" "$VBUILD/package"
    mv "$TMP/bd.off" "$IP/package/bd"
    printf 'file mkdir [file join $::out doc]\nfile copy {%s} [file join $::out doc t_secret.vh]\n' \
        "$WS/src/hdl/private/v_src/peripheral/t_prv/include/t_secret.vh" > "$IP/package/core.tcl"
    expect_fail "vivado: package/core.tcl adds a file" "Unexpected file in the package: doc/t_secret.vh" package
    expect_absent "vivado: no summary after the added file" "$SUMMARY"
    expect_absent "vivado: package with the added file removed" "$VBUILD/package"
    cp "$TMP/core.good" "$IP/package/core.tcl"

    # Release, then use the IP from the release directory.
    expect_ok "vivado: package for the release" package
    expect_ok "vivado: make release succeeds" release
    expect_eq "vivado: release equals the package" \
        "$(tree_sum "$VBUILD/package")" "$(tree_sum "$VREL/t_pkg_v1_0")"
    cat > "$TMP/use_ip.tcl" <<'EOF'
lassign $argv repo part work
create_project -force use_ip $work -part $part
set_property ip_repo_paths $repo [current_project]
update_ip_catalog
create_bd_design bd
set cell [create_bd_cell -type ip -vlnv hanaesori:ip:t_pkg:1.0 t_pkg_0]
set intf [get_bd_intf_pins t_pkg_0/s_axi4]
puts "USE_IP: mode=[get_property MODE $intf] vlnv=[get_property VLNV $intf]"
puts "USE_IP: cnt=[llength [get_bd_pins t_pkg_0/cnt_o]]"
close_project
EOF
    expect_ok "vivado: released IP is placed in a block design" \
        "$WS/common/scripts/run_vivado.sh" -mode batch -notrace -source "$TMP/use_ip.tcl" \
        -tclargs "$VREL" "$PART_NAME" "$TMP/use_ip"
    cp "$OUT" "$TMP/use_ip.txt"
    expect_grep "vivado: AXI slave interface of the cell" \
        "^USE_IP: mode=Slave vlnv=xilinx.com:interface:aximm_rtl:1.0$" "$TMP/use_ip.txt"
fi

# ============================================================
# Summary
# ============================================================

echo
echo "Package Test: $PASS passed, $FAIL failed, $SKIP not tested"
if (( FAIL > 0 )); then
    exit 1
fi
