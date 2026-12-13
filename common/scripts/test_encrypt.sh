#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Workspace HDL Encryption Regression Test
# ============================================================
# Usage: make test-encryption
#
# Runs make encryption (common/scripts/run_encrypt.sh,
# common/tcl/encrypt_hdl.tcl) in a temporary copy of the workspace
# (Makefile, common/) with its own local/env.sh and tiny fixtures
# generated at runtime. The real workspace, src/, ip_projects/, and
# local/env.sh are never read for sources or modified.
# A fake Vivado (a shell script) covers the checks of
# run_encrypt.sh. The cases that need the tool run with the Vivado
# of the real local/env.sh; without it they are NOT TESTED.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tool in make cmp find awk cksum; do
    command -v "$tool" >/dev/null 2>&1 ||
        { echo "[ERROR] $tool not found."; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_encrypt_test.XXXXXX")" ||
    { echo "[ERROR] Cannot create a temporary directory."; exit 1; }
cleanup() {
    if [[ -n "$TMP" && -d "$TMP" ]]; then
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT
# make ip refuses a workspace inside another git working tree
# (private_root.sh): stop before any row.
if (unset GIT_DIR GIT_WORK_TREE GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM
    git -C "$TMP" rev-parse --git-dir) >/dev/null 2>&1; then
    echo "[ERROR] The temporary directory lies inside a git working tree or repository: set TMPDIR outside any."
    exit 1
fi

unset MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
unset CATEGORY KIND NAME PART LOCAL FILE ENC_ARG_FILE RTL_VIVADO_LOG_DIR

TMP_P="$(cd "$TMP" && pwd -P)"
WS="$TMP_P/ws"
PRV="$WS/src/hdl/private/v_src/peripheral/t_enc"
PRV_VHD="$WS/src/hdl/private/vhd_src/peripheral/t_enc"
IMP="$WS/src/hdl/import/v_src/peripheral/t_imp"
IP="$WS/ip_projects/private/peripheral/t_enc"
ENC="$IP/src/hdl/enc"
P="src/hdl/private/v_src/peripheral/t_enc"
FAKE="$TMP_P/fake"
OUT="$TMP/out.txt"
# LAST: the output of the last make encryption run (OUT is rewritten
# by every check). ALL_OUT: the output of all runs.
LAST="$TMP/last.txt"
ALL_OUT="$TMP/all_out.txt"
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
    if grep -qE -- "$2" "$3" 2>"$OUT"; then
        report ok "$1"
    else
        { echo "pattern: $2"; echo "file   : $3"; } >"$OUT"
        report fail "$1"
    fi
}

# expect_no_fixed <name> <string> <file or directory>
expect_no_fixed() {
    if grep -rqF -- "$2" "$3" 2>/dev/null; then
        grep -rnF -- "$2" "$3" >"$OUT"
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

enc() { make -C "$WS" --no-print-directory encryption "$@"; }

# Number of fake Vivado runs so far.
fake_runs() {
    local n=0
    [[ -f "$FAKE/runs" ]] && n="$(wc -l < "$FAKE/runs" | tr -d ' ')"
    printf '%s' "$n"
}

# Names of everything below the sources and the projects, with file
# checksums.
tree_sum() {
    (cd "$WS" && find src ip_projects 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
        if [[ -f "$f" && ! -L "$f" ]]; then cksum "$f"; else echo "$f"; fi
    done)
}

# Work directories left below the workspace src/hdl.
work_dirs() {
    find "$WS/src/hdl" -name 'enc_work.*' | wc -l | tr -d ' '
}

# One protected envelope and nothing else (the form of the result).
is_envelope() {
    local first last
    first="$(awk 'NF { print; exit }' "$1")"
    last="$(awk 'NF { line = $0 } END { print line }' "$1")"
    [[ "$first" =~ ^\`(pragma\ )?protect\ begin_protected$ &&
        "$last" =~ ^\`(pragma\ )?protect\ end_protected$ ]]
}

# expect_envelope <name> <file>
expect_envelope() {
    if [[ -f "$2" && ! -L "$2" ]] && is_envelope "$2"; then
        report ok "$1"
    else
        echo "not an envelope: $2" >"$OUT"
        report fail "$1"
    fi
}

# expect_ok <name> <make arguments...>: the run succeeds, changes no
# source, and leaves no work directory.
expect_ok() {
    local name="$1" before; shift
    before="$(cd "$WS" && find src -type f | LC_ALL=C sort | xargs cksum)"
    if ! enc "$@" >"$OUT" 2>&1; then
        report fail "$name"
    elif [[ "$before" != "$(cd "$WS" && find src -type f | LC_ALL=C sort | xargs cksum)" ]]; then
        echo "a file below src/ changed" >>"$OUT"
        report fail "$name (sources changed)"
    elif [[ "$(work_dirs)" != 0 ]]; then
        report fail "$name (work directory left)"
    else
        report ok "$name"
    fi
    cp "$OUT" "$LAST"
    cat "$OUT" >> "$ALL_OUT"
}

# expect_refused <name> <pattern> <make arguments...>: the run
# fails with the message and changes nothing; <tool> says whether
# the tool may have run (tool) or not (notool).
expect_stop() {
    local tool="$1" name="$2" pattern="$3" before runs; shift 3
    before="$(tree_sum)"
    runs="$(fake_runs)"
    if enc "$@" >"$OUT" 2>&1; then
        report fail "$name (unexpected success)"
    elif ! grep -qE -- "$pattern" "$OUT"; then
        report fail "$name (message '$pattern' not found)"
    elif [[ "$before" != "$(tree_sum)" ]]; then
        report fail "$name (a file or directory changed)"
    elif [[ "$tool" == notool && "$runs" != "$(fake_runs)" ]]; then
        report fail "$name (the tool was started)"
    else
        report ok "$name"
    fi
    cp "$OUT" "$LAST"
    cat "$OUT" >> "$ALL_OUT"
}
expect_refused() { expect_stop notool "$@"; }
expect_failed() { expect_stop tool "$@"; }

# Machine configuration of the temporary workspace:
# write_env <enable_vivado> <vivado_root> [<version>]
write_env() {
    sed -e '/^export ENABLE_VIVADO=/d' -e '/^export VIVADO_VERSION=/d' \
        -e '/^export VIVADO_ROOT=/d' \
        -e 's/@ENABLE_[A-Z_]*@/0/' -e 's/@[A-Z_]*@//' \
        "$WS/common/templates/env.sh.example" > "$WS/local/env.sh"
    {
        printf 'export ENABLE_VIVADO=%s\n' "$1"
        printf 'export VIVADO_VERSION=%s\n' "${3:-2023.1}"
        printf 'export VIVADO_ROOT=%q\n' "$2"
    } >> "$WS/local/env.sh"
}

# ============================================================
# Setup
# ============================================================

echo "[INFO] Temporary workspace: $TMP"

mkdir -p "$WS/local" "$FAKE/root/bin" "$TMP/outside"
: > "$ALL_OUT"
cp "$RTL_ROOT/Makefile" "$WS/"
cp -R "$RTL_ROOT/common" "$WS/"
: > "$WS/common/scripts/upload_imports.txt"
: > "$WS/common/scripts/upload_releases.txt"
: > "$WS/common/scripts/local_projects.txt"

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

# Fake Vivado. It records its arguments, prints a line with the
# word MARK_SRC on stdout and stderr (what the tool prints must never
# reach the output of the script), writes a key file into the work
# directory, and treats the files of the list by the word in
# $FAKE/mode:
#   pass, pass2  each file becomes a protected envelope with the
#                pragma lines of the key file
#   slow         as pass, after three seconds
#   exit3        exit code 3, nothing written
#   late3        as pass, then exit code 3
#   empty        each file becomes empty
#   same         no file is changed
#   plainline    an envelope that holds the last line of the source
#   trimline     as plainline, the line without the blanks at its
#                ends and without a carriage return
#   header       a plain line before the envelope
#   two          two envelopes
#   tail         a line after the envelope
#   onebad       the first file as pass, the others empty
#   extrakey     an envelope with a second key block
#   rights       an envelope with another right than the key file
#   nokey        as pass, without a key file
#   appended     an envelope with text after the data method
#   wrapper      as pass; while it runs, a plain file is written to
#                the path named in $FAKE/wrap_target
: > "$FAKE/root/settings64.sh"
cat > "$FAKE/root/bin/vivado" <<EOF
#!/usr/bin/env bash
FAKE="$FAKE"
EOF
cat >> "$FAKE/root/bin/vivado" <<'EOF'
echo run >> "$FAKE/runs"
printf '%s\n' "$@" > "$FAKE/args"
lang=""; list=""; work=""
while [[ $# -gt 0 ]]; do
    if [[ "$1" == -tclargs ]]; then lang="$2"; list="$3"; work="$4"; break; fi
    shift
done
echo "tool output MARK_SRC"
echo "tool message MARK_SRC" >&2
mode="$(cat "$FAKE/mode")"
[[ "$mode" == exit3 ]] && exit 3
[[ "$mode" == slow ]] && sleep 3
pre='`pragma protect'; key="$work/key.v"
if [[ "$lang" == vhd_src ]]; then pre='`protect'; key="$work/key.vhd"; fi
if [[ "$mode" != nokey ]]; then
    {
        echo "$pre version = 2"
        echo "$pre begin_toolblock"
        echo "$pre key_keyowner = \"T\", key_method = \"rsa\", key_public_key"
        echo "QUJD"
        echo "$pre control t_right = \"false\""
        echo "$pre end_toolblock = \"\""
    } > "$key"
fi
data="QUJDREVGR0g="
[[ "$mode" == pass2 ]] && data="SElKS0xNTk8="
head_lines() {
    echo "$pre begin_protected"
    echo "$pre version = 2"
    echo "$pre begin_toolblock"
    echo "$pre key_keyowner = \"T\", key_method = \"rsa\", key_block"
    echo "QUJE"
    if [[ "$mode" == extrakey ]]; then
        echo "$pre key_keyowner = \"Other\", key_method = \"rsa\", key_block"
        echo "QUJF"
    fi
    if [[ "$mode" == rights ]]; then
        echo "$pre control t_right = \"true\""
    else
        echo "$pre control t_right = \"false\""
    fi
    echo "$pre end_toolblock=\"ZGlnZXN0\""
    if [[ "$mode" == appended ]]; then
        echo "$pre data_method = \"AES128-CBC\" $pre key_keyowner = \"Other\""
    else
        echo "$pre data_method = \"AES128-CBC\""
    fi
    echo "$pre encoding = (enctype = \"BASE64\", line_length = 76, bytes = 8)"
    echo "$pre data_block"
}
envelope() {
    head_lines
    echo "$data"
    echo "$pre end_protected"
}
n=0
while IFS= read -r f; do
    n=$((n+1))
    case "$mode" in
        pass|pass2|late3|slow|extrakey|rights|nokey|appended|wrapper) envelope > "$f" ;;
        empty) : > "$f" ;;
        same) ;;
        plainline|trimline)
            last="$(awk 'NF { line = $0 } END { print line }' "$f")"
            if [[ "$mode" == trimline ]]; then
                last="$(printf '%s' "$last" | tr -d '\r' |
                    sed -e 's/^[[:blank:]]*//' -e 's/[[:blank:]]*$//')"
            fi
            { head_lines; printf '%s\n' "$last"; echo "$pre end_protected"; } > "$f" ;;
        header) { echo '// plain header'; envelope; } > "$f.new"; mv "$f.new" "$f" ;;
        two) { envelope; envelope; } > "$f" ;;
        tail) { envelope; echo 'QUJD'; } > "$f" ;;
        onebad) if [[ "$n" == 1 ]]; then envelope > "$f"; else : > "$f"; fi ;;
    esac
done < "$list"
if [[ "$mode" == wrapper ]]; then
    target="$(cat "$FAKE/wrap_target")"
    mkdir -p "$(dirname "$target")"
    echo '// wrapper written during the run' > "$target"
fi
[[ "$mode" == late3 ]] && exit 3
exit 0
EOF
chmod +x "$FAKE/root/bin/vivado"
echo pass > "$FAKE/mode"
write_env 1 "$FAKE/root"

for spec in "t_enc private" "t_imp import" "t_ai ai" "t_bare private"; do
    set -- $spec
    make -C "$WS" --no-print-directory ip "NAME=$1" CATEGORY=peripheral "KIND=$2" \
        >"$TMP/make_ip_$1.txt" 2>&1 ||
        { echo "[ERROR] make ip failed for $1:"; cat "$TMP/make_ip_$1.txt"; exit 1; }
done

# Fixtures. Every source line that must never leave the sources
# holds the word MARK_SRC or is a line of the modules below.
mkdir -p "$PRV/sub"
cat > "$PRV/t_enc.sv" <<'EOF'
// MARK_SRC t_enc
`timescale 1ns/1ps
module t_enc #(parameter int unsigned W = 8) (
    input  wire logic         clk,
    input  wire logic [W-1:0] d_i,
    output logic [W-1:0]      q_o
);
    logic [W-1:0] nxt;
    t_enc_sub #(.W(W)) u_sub (.d_i(d_i), .q_o(nxt));
    always_ff @(posedge clk) q_o <= t_enc_inc(nxt);
`include "t_enc_func.svh"
endmodule
EOF
cat > "$PRV/include/t_enc_func.svh" <<'EOF'
// MARK_SRC t_enc_func
function automatic logic [7:0] t_enc_inc(input logic [7:0] a);
    return a + 8'd1;
endfunction
EOF
cat > "$PRV/sub/t_enc_sub.v" <<'EOF'
// MARK_SRC t_enc_sub
// protect: the word alone in a comment is no pragma
module t_enc_sub #(parameter W = 8) (
    input  wire [W-1:0] d_i,
    output wire [W-1:0] q_o
);
    assign q_o = ~d_i;
endmodule
EOF
echo 'MARK_SRC notes, not HDL' > "$PRV/notes.txt"
cat > "$PRV_VHD/t_enc_v.vhd" <<'EOF'
-- MARK_SRC t_enc_v
library ieee;
use ieee.std_logic_1164.all;
entity t_enc_v is
    port (clk : in std_logic; d_i : in std_logic; q_o : out std_logic);
end entity;
architecture rtl of t_enc_v is
begin
    process (clk) begin
        if rising_edge(clk) then q_o <= d_i; end if;
    end process;
end architecture;
EOF
cp "$PRV/sub/t_enc_sub.v" "$IMP/t_imp.v"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/ai/v_src/peripheral/t_ai/t_ai.v"
cp "$PRV/sub/t_enc_sub.v" "$TMP/outside/t_out.v"

# ============================================================
# Results (fake tool)
# ============================================================

expect_ok "file: relative path" "FILE=$P/t_enc.sv"
expect_envelope "file: result in enc/v_src/ of the IP project" "$ENC/v_src/t_enc.sv"
expect_eq "file: only that file is encrypted" "1" \
    "$(find "$ENC" -type f ! -name .gitkeep | wc -l | tr -d ' ')"
expect_grep "file: the tool gets the language directory" '^v_src$' "$FAKE/args"
expect_grep "file: the tool log goes to the log directory" \
    "^$WS/local/logs/vivado/encrypt_[0-9_]+\.log$" "$FAKE/args"
expect_grep "file: the output names the result" \
    '^\[OK\] ip_projects/private/peripheral/t_enc/src/hdl/enc/v_src/t_enc\.sv$' "$LAST"

rm -f "$ENC/v_src/t_enc.sv"
expect_ok "file: absolute path" "FILE=$PRV/t_enc.sv"
expect_envelope "file: absolute path, result" "$ENC/v_src/t_enc.sv"

expect_ok "directory: IP directory" "FILE=$P"
expect_envelope "directory: file of the IP directory" "$ENC/v_src/t_enc.sv"
expect_envelope "directory: header keeps its place" "$ENC/v_src/include/t_enc_func.svh"
expect_envelope "directory: file of a subdirectory keeps its place" "$ENC/v_src/sub/t_enc_sub.v"
expect_absent "directory: a file without an HDL extension is not taken" "$ENC/v_src/notes.txt"
expect_grep "directory: the output counts the files left out" \
    '^\[INFO\] 1 file\(s\) without an HDL extension' "$LAST"

rm -rf "$ENC/v_src/include" "$ENC/v_src/sub" "$ENC/v_src/t_enc.sv"
expect_ok "directory: subdirectory of the IP" "FILE=$P/include"
expect_envelope "directory: subdirectory, result" "$ENC/v_src/include/t_enc_func.svh"
expect_absent "directory: subdirectory, nothing else" "$ENC/v_src/t_enc.sv"

expect_ok "vhdl: file below vhd_src/" "FILE=src/hdl/private/vhd_src/peripheral/t_enc/t_enc_v.vhd"
expect_envelope "vhdl: result in enc/vhd_src/" "$ENC/vhd_src/t_enc_v.vhd"
expect_grep "vhdl: the tool gets the language directory" '^vhd_src$' "$FAKE/args"

expect_ok "import: IP directory" "FILE=src/hdl/import/v_src/peripheral/t_imp"
expect_envelope "import: result in the project of the imported IP" \
    "$WS/ip_projects/import/peripheral/t_imp/src/hdl/enc/v_src/t_imp.v"

echo pass2 > "$FAKE/mode"
first_sum="$(cksum < "$ENC/v_src/include/t_enc_func.svh")"
expect_ok "again: an encrypted file is replaced" "FILE=$P/include/t_enc_func.svh"
if [[ "$first_sum" != "$(cksum < "$ENC/v_src/include/t_enc_func.svh")" ]]; then
    report ok "again: the result is the new one"
else
    echo "unchanged" > "$OUT"; report fail "again: the result is the new one"
fi
echo pass > "$FAKE/mode"

rm -rf "$ENC/v_src/include"
if printf '%s\n' "$P/include/t_enc_func.svh" | enc >"$OUT" 2>&1 &&
    is_envelope "$ENC/v_src/include/t_enc_func.svh"; then
    report ok "prompt: the path is read from stdin without FILE"
else
    report fail "prompt: the path is read from stdin without FILE"
fi
cp "$OUT" "$LAST"
cat "$OUT" >> "$ALL_OUT"
expect_grep "prompt: the script asks for the path" '^Design file or IP directory to encrypt' "$LAST"

# ============================================================
# Refused inputs (the tool is not started, nothing changes)
# ============================================================

runs="$(fake_runs)"
if FILE="$P/t_enc.sv" enc >"$LAST" 2>&1 </dev/null; then
    cp "$LAST" "$OUT"
    report fail "FILE from the environment is refused (unexpected success)"
else
    expect_grep "FILE from the environment is refused" \
        'FILE is given on the make command line only \(from: environment\)' "$LAST"
fi
if enc >"$LAST" 2>&1 </dev/null; then
    cp "$LAST" "$OUT"
    report fail "no path: refused (unexpected success)"
else
    expect_grep "no path: refused" '^\[ERROR\] No path given\.$' "$LAST"
fi
expect_eq "FILE from the environment, no path: the tool is not started" "$runs" "$(fake_runs)"

mkdir -p "$WS/src/hdl/private/v_src/common/include" "$WS/src/hdl/private/other" \
    "$WS/src/hdl/private/v_src/analog/t_cat" "$WS/src/hdl/private/v_src/peripheral/t_none" \
    "$WS/src/hdl/private/v_src/peripheral/t_bare/empty"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/private/v_src/common/t_shared.v"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/private/other/t_other.v"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/private/v_src/analog/t_cat/t_cat.v"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/private/v_src/peripheral/t_none/t_none.v"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/private/t_top.v"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/tb/common/t_tb.v" 2>/dev/null ||
    { mkdir -p "$WS/src/tb/common"; cp "$PRV/sub/t_enc_sub.v" "$WS/src/tb/common/t_tb.v"; }
echo 'not HDL' > "$WS/src/hdl/private/v_src/peripheral/t_bare/empty/readme.txt"

expect_refused "refused: kind ai" 'kind ai are uploaded as they are' \
    "FILE=src/hdl/ai/v_src/peripheral/t_ai/t_ai.v"
expect_refused "refused: file outside src/hdl" 'Not below the workspace src/hdl/' \
    "FILE=src/tb/common/t_tb.v"
expect_refused "refused: file outside the workspace" 'Not below the workspace src/hdl/' \
    "FILE=$TMP_P/outside/t_out.v"
expect_refused "refused: encrypted output of a project" 'Not below the workspace src/hdl/' \
    "FILE=ip_projects/private/peripheral/t_enc/src/hdl/enc/vhd_src/t_enc_v.vhd"
expect_refused "refused: file directly below the kind" 'Not below a language directory' \
    "FILE=src/hdl/private/t_top.v"
expect_refused "refused: directory that is not a language directory" 'Not below a language directory' \
    "FILE=src/hdl/private/other/t_other.v"
expect_refused "refused: shared code" 'Shared code .* NOT IMPLEMENTED' \
    "FILE=src/hdl/private/v_src/common/t_shared.v"
# I6 (part C): shared code of a category (<category>/common/) is not
# encrypted (NOT IMPLEMENTED, like the category-independent shared
# code), also when the shared project ip_projects/<kind>/<category>/
# common/ exists; the tool is not started and nothing changes.
for k in private import; do
    make -C "$WS" --no-print-directory ip NAME=common CATEGORY=peripheral "KIND=$k" \
        >"$TMP/make_ip_common_$k.txt" 2>&1 ||
        { echo "[ERROR] make ip failed for the shared project of $k:"; cat "$TMP/make_ip_common_$k.txt"; exit 1; }
done
mkdir -p "$WS/src/hdl/private/v_src/peripheral/common/include" "$WS/src/hdl/private/vhd_src/peripheral/common" \
    "$WS/src/hdl/import/v_src/peripheral/common/sub" "$WS/src/hdl/private/v_src/bus/common"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/private/v_src/peripheral/common/c_shr.v"
cp "$PRV/include/t_enc_func.svh" "$WS/src/hdl/private/v_src/peripheral/common/include/c_shr.svh"
cp "$PRV_VHD/t_enc_v.vhd" "$WS/src/hdl/private/vhd_src/peripheral/common/c_shr.vhd"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/import/v_src/peripheral/common/sub/c_imp.v"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/private/v_src/bus/common/c_bus.v"
for f in src/hdl/private/v_src/peripheral/common/c_shr.v src/hdl/private/v_src/peripheral/common \
    src/hdl/private/v_src/peripheral/common/ src/hdl/private/v_src/peripheral/common/include \
    src/hdl/private/v_src/peripheral/common/include/c_shr.svh \
    src/hdl/private/vhd_src/peripheral/common/c_shr.vhd src/hdl/import/v_src/peripheral/common \
    src/hdl/import/v_src/peripheral/common/sub/c_imp.v "$WS/src/hdl/private/v_src/peripheral/common/c_shr.v"; do
    expect_refused "refused: shared code of a category, ${f/#"$WS"/<ws>} (I6)" 'NOT IMPLEMENTED' "FILE=$f"
done
expect_refused "refused: shared code of a category without a shared project (I6)" \
    'NOT IMPLEMENTED' "FILE=src/hdl/private/v_src/bus/common/c_bus.v"
expect_absent "refused: no enc/ in the shared project (I6)" "$WS/ip_projects/private/peripheral/common/src/hdl/enc/v_src/c_shr.v"
# Kind ai: refused as every ai source is (I6, nothing is encrypted).
mkdir -p "$WS/src/hdl/ai/v_src/peripheral/common"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/ai/v_src/peripheral/common/c_ai.v"
expect_refused "refused: shared code of a category of the kind ai (I6)" 'kind ai .*not encrypted' \
    "FILE=src/hdl/ai/v_src/peripheral/common/c_ai.v"
rm -rf "$WS/src/hdl/ai/v_src/peripheral/common"
# Boundary: an IP whose name only starts with common is an IP.
make -C "$WS" --no-print-directory ip NAME=common_x CATEGORY=peripheral KIND=private \
    >"$TMP/make_ip_common_x.txt" 2>&1 ||
    { echo "[ERROR] make ip failed for common_x:"; cat "$TMP/make_ip_common_x.txt"; exit 1; }
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/private/v_src/peripheral/common_x/c_x.v"
expect_ok "boundary: the IP common_x is encrypted (I6)" "FILE=src/hdl/private/v_src/peripheral/common_x/c_x.v"
expect_envelope "boundary: result in the project of common_x (I6)" \
    "$WS/ip_projects/private/peripheral/common_x/src/hdl/enc/v_src/c_x.v"
rm -rf "$WS/src/hdl/private/v_src/peripheral/common" "$WS/src/hdl/private/vhd_src/peripheral/common" \
    "$WS/src/hdl/import/v_src/peripheral/common" "$WS/src/hdl/import/vhd_src/peripheral/common" \
    "$WS/src/hdl/private/v_src/bus/common" "$WS/src/hdl/private/v_src/peripheral/common_x" "$WS/src/hdl/private/vhd_src/peripheral/common_x" \
    "$WS/ip_projects/private/peripheral/common" "$WS/ip_projects/import/peripheral/common" \
    "$WS/ip_projects/private/peripheral/common_x" "$WS/src/fw/private/peripheral/common_x"
expect_refused "refused: category that is not in the list" 'Not a category of' \
    "FILE=src/hdl/private/v_src/analog/t_cat/t_cat.v"
expect_refused "refused: category directory" 'Give a file or a directory of one IP' \
    "FILE=src/hdl/private/v_src/peripheral"
expect_refused "refused: language directory" 'Not a category of|Give a file or a directory of one IP' \
    "FILE=src/hdl/private/v_src"
expect_refused "refused: kind directory" 'Not below a language directory' \
    "FILE=src/hdl/private"
expect_refused "refused: path that does not exist" 'No such file or directory' \
    "FILE=$P/t_missing.sv"
expect_refused "refused: IP without a project" 'No IP project ip_projects/private/peripheral/t_none' \
    "FILE=src/hdl/private/v_src/peripheral/t_none/t_none.v"
expect_refused "refused: file that is not HDL" 'Not an HDL file of v_src/' \
    "FILE=$P/notes.txt"
expect_refused "refused: directory without HDL files" 'No HDL file of v_src/' \
    "FILE=src/hdl/private/v_src/peripheral/t_bare/empty"

cp "$PRV_VHD/t_enc_v.vhd" "$PRV/sub/t_wrong.vhd"
expect_refused "refused: HDL of the other language in the directory" \
    'HDL file in the wrong language directory .*: sub/t_wrong\.vhd' "FILE=$P"
expect_refused "refused: single file of the other language" \
    'Not an HDL file of v_src/|wrong language directory' "FILE=$P/sub/t_wrong.vhd"
rm -f "$PRV/sub/t_wrong.vhd"

cp "$PRV/sub/t_enc_sub.v" "$PRV/sub/t space.v"
expect_refused "refused: HDL file name with a space" 'HDL file name with other characters' "FILE=$P/sub"
rm -f "$PRV/sub/t space.v"

ln -s t_enc.sv "$PRV/t_link.sv"
expect_refused "refused: file that is a symbolic link" 'The path is a symbolic link' \
    "FILE=$P/t_link.sv"
expect_refused "refused: symbolic link below the directory" 'Symbolic link below the directory' \
    "FILE=$P"
rm -f "$PRV/t_link.sv"
ln -s "$TMP_P/outside" "$WS/src/hdl/private/v_src/peripheral/t_out"
expect_refused "refused: directory that is a symbolic link" 'The path is a symbolic link' \
    "FILE=src/hdl/private/v_src/peripheral/t_out"
expect_refused "refused: directory that is a symbolic link, with a slash at its end" \
    'The path is a symbolic link' "FILE=src/hdl/private/v_src/peripheral/t_out/"
expect_refused "refused: file reached through a link to a place outside src/hdl" \
    'Not below the workspace src/hdl/' "FILE=src/hdl/private/v_src/peripheral/t_out/t_out.v"
rm -f "$WS/src/hdl/private/v_src/peripheral/t_out"

# A link on the way to the file is followed: the physical path
# decides the IP and its project.
ln -s t_enc "$WS/src/hdl/private/v_src/peripheral/t_alias"
rm -f "$ENC/v_src/t_enc.sv"
expect_ok "link on the way: the physical path decides" \
    "FILE=src/hdl/private/v_src/peripheral/t_alias/t_enc.sv"
expect_envelope "link on the way: result in the project of the IP" "$ENC/v_src/t_enc.sv"
rm -f "$WS/src/hdl/private/v_src/peripheral/t_alias"

mkdir -p "$WS/src/hdl/private/v_src/peripheral/t+x"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/private/v_src/peripheral/t+x/t_x.v"
expect_refused "refused: IP name with another character" 'IP name with other characters' \
    "FILE=src/hdl/private/v_src/peripheral/t+x/t_x.v"
rm -rf "$WS/src/hdl/private/v_src/peripheral/t+x"

# Sources that are refused for their content.
printf 'module t_nul; // \000\nendmodule\n' > "$PRV/sub/t_nul.v"
expect_refused "refused: source with a NUL byte" \
    'Not a text file \(it holds a NUL byte\): sub/t_nul\.v' "FILE=$P/sub/t_nul.v"
rm -f "$PRV/sub/t_nul.v"
{ echo 'module t_prg (input wire a, output wire b);'; echo '`pragma protect begin'
  echo 'assign b = a;'; echo '`pragma protect end'; echo 'endmodule'; } > "$PRV/sub/t_prg.v"
expect_refused "refused: source with a protected region" \
    'holds protect pragmas and is not encrypted.*: sub/t_prg\.v' "FILE=$P"
{ echo '// pragma protect key_keyowner = "Other", key_method = "rsa", key_public_key'
  echo 'module t_prg; endmodule'; } > "$PRV/sub/t_prg.v"
expect_refused "refused: source with a protect pragma in a comment" \
    'holds protect pragmas and is not encrypted' "FILE=$P/sub/t_prg.v"
cp "$ENC/v_src/t_enc.sv" "$PRV/sub/t_prg.v"
expect_refused "refused: source that is already encrypted" \
    'holds protect pragmas and is not encrypted' "FILE=$P/sub/t_prg.v"
rm -f "$PRV/sub/t_prg.v"
{ echo 'entity t_prg is end entity;'; echo '`protect begin'; echo 'architecture a of t_prg is begin end;'
  echo '`protect end'; } > "$PRV_VHD/t_prg.vhd"
expect_refused "refused: VHDL source with a protected region" \
    'holds protect pragmas and is not encrypted' \
    "FILE=src/hdl/private/vhd_src/peripheral/t_enc/t_prg.vhd"
{ echo 'entity t_prg is end entity;'; echo '`PROTECT BEGIN'; echo 'architecture a of t_prg is begin end;'
  echo '`Protect End'; } > "$PRV_VHD/t_prg.vhd"
expect_refused "refused: VHDL source with a protected region, upper case" \
    'holds protect pragmas and is not encrypted' \
    "FILE=src/hdl/private/vhd_src/peripheral/t_enc/t_prg.vhd"
rm -f "$PRV_VHD/t_prg.vhd"

# Extensions in another letter case are HDL files too.
cp "$PRV_VHD/t_enc_v.vhd" "$PRV/sub/T_W.VHD"
expect_refused "refused: HDL of the other language, upper case extension" \
    'HDL file in the wrong language directory .*: sub/T_W\.VHD' "FILE=$P"
rm -f "$PRV/sub/T_W.VHD"
cp "$PRV/sub/t_enc_sub.v" "$PRV/sub/T_UP.V"
expect_ok "upper case extension: the file is encrypted" "FILE=$P/sub"
expect_envelope "upper case extension: result" "$ENC/v_src/sub/T_UP.V"
rm -f "$PRV/sub/T_UP.V" "$ENC/v_src/sub/T_UP.V"

if [[ "$(id -u)" != 0 ]]; then
    mkdir -p "$PRV/locked"
    cp "$PRV/sub/t_enc_sub.v" "$PRV/locked/t_locked.v"
    chmod 000 "$PRV/locked"
    expect_refused "refused: directory that cannot be read" \
        'Cannot read every directory below the path' "FILE=$P"
    chmod 755 "$PRV/locked"
    rm -rf "$PRV/locked"
fi

mv "$ENC/v_src/sub" "$TMP/enc_sub"
: > "$ENC/v_src/sub"
expect_refused "refused: a file at the place of a directory of enc/" \
    'Symbolic link or file on the way' "FILE=$P"
rm -f "$ENC/v_src/sub"
mv "$TMP/enc_sub" "$ENC/v_src/sub"

# A plain file in enc/ (for example the wrapper) is never replaced.
cp "$ENC/v_src/include/t_enc_func.svh" "$TMP/kept.svh"
echo '// plain wrapper' > "$ENC/v_src/include/t_enc_func.svh"
expect_refused "refused: plain file at the place of the result" \
    'Not replaced, it is not an encrypted file: .*enc/v_src/include/t_enc_func\.svh' "FILE=$P"
cp "$TMP/kept.svh" "$ENC/v_src/include/t_enc_func.svh"

mv "$ENC/v_src" "$TMP/enc_v_src"
ln -s "$TMP_P/outside" "$ENC/v_src"
expect_refused "refused: enc/v_src/ is a symbolic link" 'Symbolic link or file on the way' \
    "FILE=$P/t_enc.sv"
rm -f "$ENC/v_src"
mv "$TMP/enc_v_src" "$ENC/v_src"

write_env 0 "$FAKE/root"
expect_refused "refused: Vivado disabled" 'Vivado is disabled on this machine' "FILE=$P/t_enc.sv"
write_env 1 "$FAKE/root"

# ============================================================
# Failed runs (nothing is put into enc/, no work directory stays)
# ============================================================

# enc/v_src/ is empty here, so a result that a failed run moved
# would be seen.
rm -rf "$ENC/v_src"
for case in \
    "exit3:Vivado failed \(exit status 3\); nothing was put into enc/" \
    "late3:Vivado failed \(exit status 3\); nothing was put into enc/" \
    "empty:t_enc\.sv: no result \(missing or empty\)" \
    "same:t_enc\.sv: the result equals the source" \
    "plainline:t_enc\.sv: a line of the source appears in the result" \
    "header:t_enc\.sv: the result is not one protected envelope" \
    "two:t_enc\.sv: the result is not one protected envelope" \
    "tail:t_enc\.sv: the result is not one protected envelope" \
    "extrakey:t_enc\.sv: the pragma lines of the result are not those of the key file" \
    "rights:t_enc\.sv: the pragma lines of the result are not those of the key file" \
    "nokey:t_enc\.sv: the pragma lines of the result are not those of the key file" \
    "appended:t_enc\.sv: the pragma lines of the result are not those of the key file" \
    "onebad:2 file\(s\) failed the checks; nothing was put into enc/"; do
    echo "${case%%:*}" > "$FAKE/mode"
    expect_failed "failed run (${case%%:*}): message, nothing changes" "${case#*:}" "FILE=$P"
    expect_eq "failed run (${case%%:*}): no result in enc/, no work directory" "0 0" \
        "$(find "$ENC/v_src" -type f 2>/dev/null | wc -l | tr -d ' ') $(work_dirs)"
done

# A source line that the tool gives back without its blanks and
# its carriage return is found.
printf 'module t_crlf;\r\n  wire a;\r\n  endmodule\r\n' > "$PRV/sub/t_crlf.v"
echo trimline > "$FAKE/mode"
expect_failed "failed run (source line without blanks and carriage return)" \
    'sub/t_crlf\.v: a line of the source appears in the result' "FILE=$P/sub/t_crlf.v"
echo pass > "$FAKE/mode"
expect_ok "source with carriage returns is encrypted" "FILE=$P/sub/t_crlf.v"
rm -f "$PRV/sub/t_crlf.v" "$ENC/v_src/sub/t_crlf.v"

# A plain file that appears at the place of a result while the tool
# runs (a wrapper) is not replaced, and no result is moved.
echo wrapper > "$FAKE/mode"
echo "$ENC/v_src/t_enc.sv" > "$FAKE/wrap_target"
if enc "FILE=$P" >"$LAST" 2>&1; then
    cp "$LAST" "$OUT"
    report fail "written during the run: a plain file is not replaced (unexpected success)"
else
    expect_grep "written during the run: a plain file is not replaced" \
        'Not replaced, it is not an encrypted file: .*enc/v_src/t_enc\.sv' "$LAST"
fi
cat "$LAST" >> "$ALL_OUT"
expect_eq "written during the run: the file is kept, no result is moved, no work directory" \
    "// wrapper written during the run 1 0" \
    "$(cat "$ENC/v_src/t_enc.sv") $(find "$ENC/v_src" -type f | wc -l | tr -d ' ') $(work_dirs)"
rm -rf "$ENC/v_src"
echo pass > "$FAKE/mode"

# TERM while the tool runs: the script ends after the tool, moves
# nothing, and removes the work directory.
echo slow > "$FAKE/mode"
make -C "$WS" --no-print-directory encryption "FILE=$P" >"$LAST" 2>&1 &
run_pid=$!
sleep 1
started="$(work_dirs)"
kill -TERM "$run_pid" 2>/dev/null
wait "$run_pid" 2>/dev/null
tries=0
while [[ "$(work_dirs)" != 0 && "$tries" -lt 20 ]]; do
    sleep 1
    tries=$((tries+1))
done
expect_eq "signal: the run was stopped while its work directory existed" "1" "$started"
expect_eq "signal: no result in enc/, no work directory" "0 0" \
    "$(find "$ENC/v_src" -type f 2>/dev/null | wc -l | tr -d ' ') $(work_dirs)"
cat "$LAST" >> "$ALL_OUT"
echo pass > "$FAKE/mode"
expect_ok "after the failed runs: the IP directory is encrypted" "FILE=$P"
echo exit3 > "$FAKE/mode"
expect_failed "failed run: message with the log" 'Vivado failed' "FILE=$P"
echo pass > "$FAKE/mode"
expect_grep "failed run: the message names the log" \
    "Log \(it may name files of the design\): $WS/local/logs/vivado/encrypt_[0-9_]+\.log$" "$LAST"

expect_no_fixed "no source line in any output of the script" "MARK_SRC" "$ALL_OUT"

# A work directory that a killed run leaves behind holds plain
# copies: the tree check names its files.
mkdir -p "$WS/src/hdl/private/enc_work.left/plain"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/private/enc_work.left/plain/t_left.v"
make -C "$WS" --no-print-directory check-hdl-tree >"$LAST" 2>&1
expect_grep "a work directory left behind is listed by make check-hdl-tree" \
    'src/hdl/private/enc_work\.left/plain/t_left\.v' "$LAST"
rm -rf "$WS/src/hdl/private/enc_work.left"

# ============================================================
# Vivado
# ============================================================

if [[ "$HAVE_VV" != 1 ]]; then
    for name in "vivado: IP directory is encrypted" "vivado: results are envelopes" \
        "vivado: VHDL file is encrypted" "vivado: no source text in the results" \
        "vivado: no source text in the logs" "vivado: rights of the results" \
        "vivado: empty source file fails" "vivado: the encrypted IP is synthesized" \
        "vivado: the encrypted IP is simulated with xsim" \
        "vivado: what xsim shows of an encrypted module"; do
        not_tested "$name"
    done
else
    write_env 1 "$VV_ROOT" "$VV_VERSION"
    rm -rf "$ENC/v_src" "$ENC/vhd_src" "$WS/local/logs"
    : > "$ALL_OUT"
    expect_ok "vivado: IP directory is encrypted" "FILE=$P"
    ok=1
    for f in t_enc.sv include/t_enc_func.svh sub/t_enc_sub.v; do
        is_envelope "$ENC/v_src/$f" || ok=0
    done
    expect_eq "vivado: results are envelopes" "1" "$ok"
    expect_ok "vivado: VHDL file is encrypted" \
        "FILE=src/hdl/private/vhd_src/peripheral/t_enc/t_enc_v.vhd"
    expect_envelope "vivado: VHDL result is an envelope" "$ENC/vhd_src/t_enc_v.vhd"
    expect_no_fixed "vivado: no source text in the results" "MARK_SRC" "$ENC"
    expect_no_fixed "vivado: no module name in the results" "t_enc_sub" "$ENC"
    expect_no_fixed "vivado: no source text in the output" "MARK_SRC" "$ALL_OUT"
    expect_no_fixed "vivado: no source text in the logs" "MARK_SRC" "$WS/local/logs"
    expect_grep "vivado: rights of the results, bitstream" \
        'control xilinx_enable_bitstream = "true"' "$ENC/v_src/t_enc.sv"
    expect_no_fixed "vivado: rights of the results, simulation is not withheld" \
        "control decryption" "$ENC"
    expect_grep "vivado: rights of the results, no netlist export" \
        'control xilinx_enable_netlist_export = "false"' "$ENC/vhd_src/t_enc_v.vhd"

    : > "$PRV/sub/t_empty.v"
    expect_failed "vivado: empty source file fails, nothing is replaced" \
        'Vivado failed \(exit status [0-9]+\); nothing was put into enc/' "FILE=$P"
    rm -f "$PRV/sub/t_empty.v"
    expect_eq "vivado: no work directory stays" "0" "$(work_dirs)"

    cat > "$TMP/synth.tcl" <<'EOF'
set enc [lindex $argv 0]
read_verilog -sv [file join $enc t_enc.sv]
read_verilog [file join $enc sub t_enc_sub.v]
synth_design -top t_enc -part xc7z020clg484-1 -mode out_of_context \
    -include_dirs [file join $enc include]
puts "SYNTH_ENC: ports=[llength [get_ports]]"
EOF
    if (cd "$TMP" && RTL_VIVADO_LOG_DIR="$TMP/synth_logs" "$WS/common/scripts/run_vivado.sh" \
        -mode batch -notrace -source "$TMP/synth.tcl" -tclargs "$ENC/v_src") >"$OUT" 2>&1; then
        cp "$OUT" "$TMP/synth.txt"
        expect_grep "vivado: the encrypted IP (module, submodule, header) is synthesized" \
            '^SYNTH_ENC: ports=17$' "$TMP/synth.txt"
    else
        tail -n 30 "$OUT" > "$TMP/synth.txt"; cp "$TMP/synth.txt" "$OUT"
        report fail "vivado: the encrypted IP (module, submodule, header) is synthesized"
    fi

    # The simulation right: xsim compiles, elaborates, and runs the
    # encrypted files below a plain testbench. What xsim shows of
    # them (README.md, Encrypted Files in the Vivado Simulator): no
    # scope and no object of an encrypted instance, but the value of
    # a signal that the testbench names by a hierarchical reference.
    mkdir -p "$TMP/xsim"
    cat > "$TMP/xsim/tb.sv" <<'EOF'
`timescale 1ns/1ps
module tb;
    logic       clk = 1'b0;
    logic [7:0] d   = 8'h0F;
    logic [7:0] q;
    logic       dv  = 1'b1;
    logic       qv;
    t_enc   u_dut (.clk(clk), .d_i(d), .q_o(q));
    t_enc_v u_vhd (.clk(clk), .d_i(dv), .q_o(qv));
    always #5 clk = ~clk;
    initial begin
        repeat (3) @(posedge clk);
        #1;
        $display("SIM_PEEK: %h", tb.u_dut.nxt);
        if (q === 8'hF1 && qv === 1'b1) $display("SIM_RESULT: PASS");
        else $display("SIM_RESULT: FAIL q=%h qv=%b", q, qv);
        $finish;
    end
endmodule
EOF
    cat > "$TMP/xsim/run.tcl" <<'EOF'
puts "SIM_SCOPES: [get_scopes -r /tb/*]"
if {[catch {get_value /tb/u_dut/nxt} msg]} {
    puts "SIM_DIRECT: refused"
} else {
    puts "SIM_DIRECT: $msg"
}
run -all
quit
EOF
    vv_tool() { ( source "$VV_ROOT/settings64.sh" >/dev/null 2>&1; exec "$VV_ROOT/bin/$1" "${@:2}" ); }
    if (cd "$TMP/xsim" &&
        vv_tool xvlog -sv -i "$ENC/v_src/include" "$ENC/v_src/t_enc.sv" \
            "$ENC/v_src/sub/t_enc_sub.v" tb.sv &&
        vv_tool xvhdl "$ENC/vhd_src/t_enc_v.vhd" &&
        vv_tool xelab tb -s sim -timescale 1ns/1ps -debug typical &&
        vv_tool xsim sim -tclbatch run.tcl) >"$OUT" 2>&1; then
        cp "$OUT" "$TMP/xsim.txt"
        expect_grep "vivado: the encrypted IP (module, submodule, header, VHDL entity) is simulated with xsim" \
            '^SIM_RESULT: PASS$' "$TMP/xsim.txt"
        scopes="$(grep '^SIM_SCOPES:' "$TMP/xsim.txt" | head -n 1)"
        case "$scopes" in
            *u_dut*|*u_vhd*) shown="an encrypted instance is listed" ;;
            */tb/*)          shown="none" ;;
            *)               shown="no scope of the testbench is listed" ;;
        esac
        printf '%s\n' "$scopes" > "$TMP/xsim_scopes.txt"
        expect_eq "vivado: xsim lists no scope of an encrypted instance" "none" "$shown"
        expect_grep "vivado: xsim refuses the path of a signal inside an encrypted module" \
            '^SIM_DIRECT: refused$' "$TMP/xsim.txt"
        expect_grep "vivado: a testbench reads a signal inside an encrypted module by its hierarchical name" \
            '^SIM_PEEK: f0$' "$TMP/xsim.txt"
    else
        tail -n 30 "$OUT" > "$TMP/xsim.txt"; cp "$TMP/xsim.txt" "$OUT"
        report fail "vivado: the encrypted IP (module, submodule, header, VHDL entity) is simulated with xsim"
    fi
fi

# ============================================================
# Summary
# ============================================================

echo
echo "Encryption Test: $PASS passed, $FAIL failed, $SKIP not tested"
if (( FAIL > 0 )); then
    exit 1
fi
