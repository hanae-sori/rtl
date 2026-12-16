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
# generated at runtime, and in a scratch git repository with a
# linked worktree (the place of the results). The real workspace,
# src/, ip_projects/, and local/env.sh are never read for sources or
# modified.
# A fake Vivado (a shell script) covers the checks of
# run_encrypt.sh. The cases that need the tool run with the Vivado
# of the real local/env.sh; without it they are NOT TESTED.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tool in make cmp find awk cksum git; do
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
# make ip refuses a workspace inside another git working tree or
# below a .git entry that git cannot use (private_root.sh): stop
# before any row.
"$SCRIPT_DIR/test_preflight.sh" "$TMP" || exit 1

unset MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
unset CATEGORY KIND NAME PART LOCAL ENC STEP FILE TOP DEPS ENC_ARG_FILE ENC_ARG_NAME ENC_ARG_TOP ENC_ARG_DEPS \
      RTL_VIVADO_LOG_DIR
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_NAMESPACE \
      GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_OBJECT_DIRECTORY \
      GIT_ALTERNATE_OBJECT_DIRECTORIES

TMP_P="$(cd "$TMP" && pwd -P)"
WS="$TMP_P/ws"
PRV="$WS/src/hdl/private/v_src/peripheral/t_enc"
PRV_VHD="$WS/src/hdl/private/vhd_src/peripheral/t_enc"
IMP="$WS/src/hdl/import/v_src/peripheral/t_imp"
IP="$WS/ip_projects/private/peripheral/t_enc"
P="src/hdl/private/v_src/peripheral/t_enc"
# The shared place of the results (S1) and the destinations of t_enc.
ENC="$WS/src/hdl/enc"
DV="$ENC/v_src/peripheral/t_enc"
DH="$ENC/vhd_src/peripheral/t_enc"
R="src/hdl/enc/v_src/peripheral/t_enc"
FAKE="$TMP_P/fake"
OUT="$TMP/out.txt"
# LAST: the output of the last make encryption run (OUT is rewritten
# by every check). ALL_OUT: the output of all runs.
LAST="$TMP/last.txt"
ALL_OUT="$TMP/all_out.txt"
# The data line of the fake tool in mode pass2.
PASS2_DATA="SElKS0xNTk8="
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

# expect_no_names <name> <file> <text...>: none of the texts is in
# the file.
expect_no_names() {
    local name="$1" file="$2" t hits=""
    shift 2
    for t in "$@"; do
        if grep -qF -- "$t" "$file" 2>/dev/null; then hits="$hits $t"; fi
    done
    expect_eq "$name" "" "$hits"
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

# Number of fake runs of the top information so far.
top_runs() {
    local n=0
    [[ -f "$FAKE/top_runs" ]] && n="$(wc -l < "$FAKE/top_runs" | tr -d ' ')"
    printf '%s' "$n"
}

# Files with a line of a source (MARK_SRC) at the places a run writes
# outside its work directory: the results, the projects, the logs.
plain_outside() {
    (cd "$WS" && find src/hdl/enc ip_projects local -type f -print0 2>/dev/null |
        xargs -0 grep -lF MARK_SRC 2>/dev/null | LC_ALL=C sort)
}

# Names of everything below the sources and the projects, with file
# checksums (src/hdl/enc/ included).
tree_sum() {
    (cd "$WS" && find src ip_projects 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
        if [[ -f "$f" && ! -L "$f" ]]; then cksum "$f"; else echo "$f"; fi
    done)
}

# Checksums of the sources (everything below src/ but the results in
# src/hdl/enc/).
src_sums() {
    (cd "$WS" && find src -path src/hdl/enc -prune -o -type f -print | LC_ALL=C sort | xargs cksum)
}

# Work directories left below the workspace src/hdl.
work_dirs() {
    find "$WS/src/hdl" -name 'enc_work.*' | wc -l | tr -d ' '
}

# Files below the src/hdl of any IP project other than a .gitkeep
# (make encryption writes nothing there, S1).
ip_hdl_files() {
    (cd "$WS" && find ip_projects -path '*/src/hdl/*' -type f ! -name .gitkeep | LC_ALL=C sort)
}

# results_of <directory>: the files below it, relative, sorted.
results_of() {
    (cd "$1" 2>/dev/null && find . -type f | sed 's,^\./,,' | LC_ALL=C sort)
}

# In mode tag the fake tool writes the checksum of each copy as the
# data line: tag_of <result> prints it, src_sum <source> the
# checksum of a source, so a result tells which source it came from.
tag_of() { awk 'f { print; exit } /data_block$/ { f = 1 }' "$1" 2>/dev/null; }
src_sum() { cksum < "$1" | awk '{print $1}'; }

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
    before="$(src_sums)"
    if ! enc "$@" >"$OUT" 2>&1; then
        report fail "$name"
    elif [[ "$before" != "$(src_sums)" ]]; then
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

# Fake Vivado. It records its arguments and its list of files
# ($FAKE/list), prints a line with the word MARK_SRC on stdout and
# stderr (what the tool prints must never reach the output of the
# script), writes a key file into the work directory, and treats the
# files of the list by the word in $FAKE/mode:
#   pass, pass2  each file becomes a protected envelope with the
#                pragma lines of the key file
#   tag          as pass, the data line is the checksum of the copy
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
# The run of the top information (common/tcl/hdl_top_info.tcl) is
# counted in $FAKE/top_runs instead; the fake keeps its arguments
# ($FAKE/top_cmd) and its argument file ($FAKE/top_args), prints
# MARK_SRC on stdout and stderr, and acts by
# the word in $FAKE/topmode:
#   none   no file (exit 2), the reason of no top candidate
#   write  $FAKE/top_conf becomes the file (exit 0); the messages hold
#          an [INFO] line, a [WARNING] line with an ESC byte, and a
#          line of another form
#   plant  as write; while it runs, a plain file is written to the
#          path named in $FAKE/wrap_target
#   error  no file (exit 1), an error line
#   crash  no file and no messages (exit 7)
: > "$FAKE/root/settings64.sh"
cat > "$FAKE/root/bin/vivado" <<EOF
#!/usr/bin/env bash
FAKE="$FAKE"
EOF
cat >> "$FAKE/root/bin/vivado" <<'EOF'
if printf '%s\n' "$@" | grep -q '/hdl_top_info\.tcl$'; then
    echo run >> "$FAKE/top_runs"
    printf '%s\n' "$@" > "$FAKE/top_cmd"
    argf=""
    while [[ $# -gt 0 ]]; do
        if [[ "$1" == -tclargs ]]; then argf="$2"; break; fi
        shift
    done
    cp "$argf" "$FAKE/top_args"
    out="$(sed -n 's/^out //p' "$argf")"
    msgs="$(sed -n 's/^messages //p' "$argf")"
    echo "tool output MARK_SRC"
    echo "tool message MARK_SRC" >&2
    topmode="$(cat "$FAKE/topmode")"
    case "$topmode" in
        none)
            echo '[RESULT] not_written: no top candidate among the files of the run: give TOP=<module>' > "$msgs"
            exit 2 ;;
        write|plant)
            cp "$FAKE/top_conf" "$out"
            {
                echo '[INFO] Top t_x: 0 parameter(s) open, 0 fixed, 1 port(s); 1 elaboration(s).'
                printf '[WARNING] Parameter P is fixed (the wrapper leaves its default): ESC \033[31m here.\n'
                echo 'MARK_SRC a line of another form'
                echo '[RESULT] written'
            } > "$msgs"
            if [[ "$topmode" == plant ]]; then
                echo '// plain file written during the run' > "$(cat "$FAKE/wrap_target")"
            fi
            exit 0 ;;
        error)
            echo '[RESULT] error: the tool failed (see the log of the run)' > "$msgs"
            exit 1 ;;
        *)
            exit 7 ;;
    esac
fi
echo run >> "$FAKE/runs"
printf '%s\n' "$@" > "$FAKE/args"
lang=""; list=""; work=""
while [[ $# -gt 0 ]]; do
    if [[ "$1" == -tclargs ]]; then lang="$2"; list="$3"; work="$4"; break; fi
    shift
done
cp "$list" "$FAKE/list" 2>/dev/null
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
        tag)
            { head_lines; cksum < "$f" | awk '{print $1}'; echo "$pre end_protected"; } > "$f.new"
            mv "$f.new" "$f" ;;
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
    echo '// plain file written during the run' > "$target"
fi
[[ "$mode" == late3 ]] && exit 3
exit 0
EOF
chmod +x "$FAKE/root/bin/vivado"
echo pass > "$FAKE/mode"
echo none > "$FAKE/topmode"
write_env 1 "$FAKE/root"

for spec in "t_enc private" "t_imp import" "t_ai ai" "t_bare private"; do
    set -- $spec
    make -C "$WS" --no-print-directory ip "NAME=$1" CATEGORY=peripheral "KIND=$2" \
        >"$TMP/make_ip_$1.txt" 2>&1 ||
        { echo "[ERROR] make ip failed for $1:"; cat "$TMP/make_ip_$1.txt"; exit 1; }
done

# Fixtures. Every source line that must never leave the sources
# holds the word MARK_SRC or is a line of the modules below.
# The design files of t_enc in byte order: sub/t_enc_sub.v (001),
# t_enc.sv (002); the header include/t_enc_func.svh keeps its name.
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

# Names of source design files that no output may show once the
# list of a run is built (S4); extended by the sections below.
SRC_NAMES="t_enc.sv t_enc_sub.v t_enc_v.vhd t_imp.v"

# ============================================================
# Results (fake tool)
# ============================================================

expect_ok "file: relative path" "FILE=$P/t_enc.sv"
expect_envelope "file: result in the shared place src/hdl/enc/<lang>/<category>/<name>/ (S1)" "$DV/u_t_enc_002.sv"
expect_eq "file: only that file is encrypted, under its number in the whole list of the IP (S2, S4)" \
    "v_src/peripheral/t_enc/u_t_enc_002.sv" "$(results_of "$ENC")"
expect_eq "file: nothing below the src/hdl of any IP project (S1)" "" "$(ip_hdl_files)"
expect_grep "file: the tool gets the language directory" '^v_src$' "$FAKE/args"
expect_grep "file: the tool log goes to the log directory" \
    "^$WS/local/logs/vivado/encrypt_[0-9_]+\.log$" "$FAKE/args"
expect_grep "file: the tool gets the copy under the name of the result (S4)" '/u_t_enc_002\.sv$' "$FAKE/list"
expect_grep "file: the output names the result (S4)" "^\[OK\] $R/u_t_enc_002\.sv\$" "$LAST"
expect_grep "file: one line says that the numbers follow the sorted order of the design files (S4)" \
    '^\[INFO\] Design files become u_t_enc_<NNN>\.<ext>: NNN is the position of the file in the sorted order \(LC_ALL=C\) of the 2 design file\(s\) below src/hdl/private/v_src/peripheral/t_enc/' \
    "$LAST"
expect_grep "file: the output names the destination (S4)" "^\[INFO\] Destination: $DV/\$" "$LAST"
expect_no_names "file: the output names no source design file (S4)" "$LAST" t_enc.sv
expect_no_names "file: the list given to the tool names no source (S4)" "$FAKE/list" t_enc.sv

rm -f "$DV/u_t_enc_002.sv"
expect_ok "file: absolute path" "FILE=$PRV/t_enc.sv"
expect_envelope "file: absolute path, result" "$DV/u_t_enc_002.sv"

expect_ok "directory: IP directory" "FILE=$P"
expect_envelope "directory: design file of the IP directory, number 002 (S2)" "$DV/u_t_enc_002.sv"
expect_envelope "directory: design file of a subdirectory, number 001, directly in the destination (S2)" \
    "$DV/u_t_enc_001.v"
expect_envelope "directory: header keeps its name and its place (S2)" "$DV/include/t_enc_func.svh"
expect_eq "directory: exactly these results (S2)" \
    "$(printf '%s\n' include/t_enc_func.svh u_t_enc_001.v u_t_enc_002.sv)" "$(results_of "$DV")"
expect_absent "directory: a file without an HDL extension is not taken" "$DV/notes.txt"
expect_grep "directory: the output counts the files left out" \
    '^\[INFO\] 1 file\(s\) without an HDL extension' "$LAST"
expect_grep "directory: the output counts design files and headers (S4)" \
    "^\[INFO\] 3 file\(s\) encrypted into $R/ \(2 design file\(s\) under numbers, 1 header\(s\) under their names\)" \
    "$LAST"

rm -rf "$DV/include" "$DV/u_t_enc_001.v" "$DV/u_t_enc_002.sv"
expect_ok "directory: subdirectory of the IP" "FILE=$P/include"
expect_envelope "directory: subdirectory, result" "$DV/include/t_enc_func.svh"
expect_absent "directory: subdirectory, nothing else" "$DV/u_t_enc_002.sv"
expect_ok "directory: subdirectory with a design file" "FILE=$P/sub"
expect_envelope "directory: subdirectory, the number comes from the whole list of the IP (S4)" "$DV/u_t_enc_001.v"
expect_absent "directory: subdirectory, the other design file is not encrypted" "$DV/u_t_enc_002.sv"

expect_ok "vhdl: file below vhd_src/" "FILE=src/hdl/private/vhd_src/peripheral/t_enc/t_enc_v.vhd"
expect_envelope "vhdl: result in src/hdl/enc/vhd_src/, numbered in its own language directory (S2)" \
    "$DH/u_t_enc_001.vhd"
expect_grep "vhdl: the tool gets the language directory" '^vhd_src$' "$FAKE/args"
# CR-20013: the same number with the other VHDL extension stops a
# run on a part in vhd_src/ too.
mv "$PRV_VHD/t_enc_v.vhd" "$PRV_VHD/t_enc_v.vhdl"
expect_refused "vhdl: a result of the same number with the other extension stops a run on a part (S4, CR-20013)" \
    'u_t_enc_001\.vhd has the number of u_t_enc_001\.vhdl with another extension' \
    "FILE=src/hdl/private/vhd_src/peripheral/t_enc/t_enc_v.vhdl"
mv "$PRV_VHD/t_enc_v.vhdl" "$PRV_VHD/t_enc_v.vhd"

expect_ok "import: IP directory" "FILE=src/hdl/import/v_src/peripheral/t_imp"
expect_envelope "import: result in the shared place under the name of the imported IP (S1)" \
    "$ENC/v_src/peripheral/t_imp/u_t_imp_001.v"

echo pass2 > "$FAKE/mode"
first_sum="$(cksum < "$DV/include/t_enc_func.svh")"
expect_ok "again: an encrypted file is replaced" "FILE=$P/include/t_enc_func.svh"
if [[ "$first_sum" != "$(cksum < "$DV/include/t_enc_func.svh")" ]]; then
    report ok "again: the result is the new one"
else
    echo "unchanged" > "$OUT"; report fail "again: the result is the new one"
fi
echo pass > "$FAKE/mode"

rm -rf "$DV/include"
if printf '%s\n' "$P/include/t_enc_func.svh" | enc >"$OUT" 2>&1 &&
    is_envelope "$DV/include/t_enc_func.svh"; then
    report ok "prompt: the path is read from stdin without FILE"
else
    report fail "prompt: the path is read from stdin without FILE"
fi
cp "$OUT" "$LAST"
cat "$OUT" >> "$ALL_OUT"
expect_grep "prompt: the script asks for the path" '^Design file or IP directory to encrypt' "$LAST"

expect_ok "directory: IP directory again, every result" "FILE=$P"
tree_rc=0
make -C "$WS" --no-print-directory check-hdl-tree >"$TMP/tree.txt" 2>&1 || tree_rc=$?
cp "$TMP/tree.txt" "$OUT"
expect_eq "make check-hdl-tree lists no result of the shared place: exit 0, summary 0 (S6, CR-20006)" \
    "0 [INFO] HDL tree: 0 misplaced file(s)." "$tree_rc $(grep '^\[INFO\] HDL tree:' "$TMP/tree.txt")"
expect_eq "make check-hdl-tree lists no result of the shared place (S6)" "" \
    "$(grep '^MISPLACED: src/hdl/enc/' "$TMP/tree.txt")"

# ============================================================
# Names and Numbers (fake tool)
# ============================================================
# S2, S4: the IP t_num has no IP project (S1). Its design files sort
# differently in byte order and in the order of a language locale
# (upper and lower case, _, subdirectories), and .v and .sv are
# mixed. In mode tag a result tells its source (tag_of, src_sum).
NUM="$WS/src/hdl/private/v_src/peripheral/t_num"
PN="src/hdl/private/v_src/peripheral/t_num"
DN="$ENC/v_src/peripheral/t_num"
mkdir -p "$NUM/sub" "$NUM/Sub2" "$NUM/include"
for f in a_core.sv B_top.sv _pre.v Sub2/d.V sub/c_sub.v include/x_defs.svh sub/z_h.svh; do
    printf '// MARK_SRC %s\n' "$f" > "$NUM/$f"
done
SRC_NAMES="$SRC_NAMES a_core B_top _pre.v c_sub Sub2"

# A locale that orders a before B (byte order: B before a) runs the
# first numbered run, so a sort in the caller's locale is seen.
LOC=""
for l in en_US.UTF-8 en_US.utf8 en_GB.UTF-8 en_GB.utf8; do
    if [[ "$(printf '%s\n' B a | LC_ALL="$l" sort 2>/dev/null | head -n 1)" == a ]]; then
        LOC="$l"
        break
    fi
done
if [[ -n "$LOC" ]]; then
    echo "[INFO] The first numbered run uses the locale $LOC of the caller."
else
    echo "[INFO] No locale that orders a before B: the numbered runs use the C locale only."
fi
with_loc() { if [[ -n "$LOC" ]]; then LC_ALL="$LOC" "$@"; else "$@"; fi; }

echo tag > "$FAKE/mode"
with_loc expect_ok "numbers: IP directory without an IP project (S1)" "FILE=$PN"
expect_eq "numbers: the numbered design files directly in the destination, the headers under their paths (S2)" \
    "$(printf '%s\n' include/x_defs.svh sub/z_h.svh u_t_num_001.sv u_t_num_002.v u_t_num_003.v \
        u_t_num_004.sv u_t_num_005.v)" "$(results_of "$DN")"
while read -r res src; do
    expect_eq "numbers: $res comes from $src (byte order of the paths, LC_ALL=C; S2)" \
        "$(src_sum "$NUM/$src")" "$(tag_of "$DN/$res")"
done <<EOF
u_t_num_001.sv B_top.sv
u_t_num_002.v Sub2/d.V
u_t_num_003.v _pre.v
u_t_num_004.sv a_core.sv
u_t_num_005.v sub/c_sub.v
include/x_defs.svh include/x_defs.svh
sub/z_h.svh sub/z_h.svh
EOF
# enc_designs of enc_names.sh (the order of make sim SRC=enc) gives
# each design file the number of its result, also in the caller's
# locale.
designs_match() {  # designs_match <IP directory> <destination>: "<design files> <those whose result has their number>"
    local n=0 same=0 src res
    while IFS= read -r src; do
        [[ -n "$src" ]] || continue
        n=$((n+1))
        res="$(printf 'u_%s_%03d.%s' "$(basename "$1")" "$n" "$(printf '%s' "${src##*.}" | tr 'A-Z' 'a-z')")"
        if [[ "$(tag_of "$2/$res")" == "$(src_sum "$1/$src")" ]]; then
            same=$((same+1))
        fi
    done <<< "$(with_loc bash -c 'source "$1" && enc_designs "$2" v_src && printf "%s\n" "${ENC_DESIGNS[@]}"' _ \
        "$WS/common/scripts/enc_names.sh" "$1")"
    echo "$n $same"
}
expect_eq "numbers: enc_designs of enc_names.sh numbers the design files as make encryption does (CR-23001)" \
    "5 5" "$(designs_match "$NUM" "$DN")"
expect_eq "numbers: no IP project was made or needed (S1)" "" "$(ls -d "$WS"/ip_projects/*/*/t_num 2>/dev/null)"
expect_grep "numbers: the output names each numbered result (S4)" "^\[OK\] src/hdl/enc/v_src/peripheral/t_num/u_t_num_005\.v\$" \
    "$LAST"
expect_grep "numbers: the numbers line counts every design file of the IP (S4)" \
    'of the 5 design file\(s\) below src/hdl/private/v_src/peripheral/t_num/' "$LAST"
expect_no_names "numbers: the output names no source design file (S4)" "$LAST" a_core B_top _pre.v c_sub Sub2
expect_no_names "numbers: the list given to the tool names no source design file (S4)" "$FAKE/list" \
    a_core B_top _pre.v c_sub Sub2

# S4: a run on a part takes its numbers from the whole list and
# replaces only its own results.
echo pass2 > "$FAKE/mode"
expect_ok "partial: one file" "FILE=$PN/a_core.sv"
expect_eq "partial: one file, its result has the number of its place in the whole list (004; S4)" \
    "$PASS2_DATA" "$(tag_of "$DN/u_t_num_004.sv")"
expect_eq "partial: one file, the other results are kept (S4)" \
    "$(src_sum "$NUM/B_top.sv") $(src_sum "$NUM/sub/c_sub.v") 7" \
    "$(tag_of "$DN/u_t_num_001.sv") $(tag_of "$DN/u_t_num_005.v") $(results_of "$DN" | wc -l | tr -d ' ')"
expect_eq "partial: no warning while the destination holds no more numbered results than design files (CR-20010)" \
    "0" "$(grep -c '^\[WARNING\]' "$LAST")"
# SR-20101: an entry of the destination whose name holds a line feed
# (x<LF>u_t_num_999.sv), and a directory with a numbered name, are no
# numbered results: no warning.
NL_NAME="x"$'\n'"u_t_num_999.sv"
if cp "$DN/u_t_num_001.sv" "$DN/$NL_NAME" 2>/dev/null; then
    expect_ok "partial: a destination entry whose name holds a line feed" "FILE=$PN/a_core.sv"
    expect_eq "partial: a name with a line feed is not counted, no warning (SR-20101)" \
        "0" "$(grep -c '^\[WARNING\]' "$LAST")"
    rm -f "$DN/$NL_NAME"
else
    echo "[NOT TESTED] partial: a name with a line feed is not counted (SR-20101): the file system refuses the name"
    SKIP=$((SKIP+1))
fi
# CR-20302: an entry whose name starts with a numbered name and a line
# feed (u_t_num_999.sv<LF>x) is no numbered result either: the names
# are read whole.
NL_NAME2="u_t_num_999.sv"$'\n'"x"
if cp "$DN/u_t_num_001.sv" "$DN/$NL_NAME2" 2>/dev/null; then
    expect_ok "partial: a destination entry whose name starts with a numbered name and a line feed" "FILE=$PN/a_core.sv"
    expect_eq "partial: a name that starts with a numbered name and a line feed is not counted, no warning (CR-20302)" \
        "0" "$(grep -c '^\[WARNING\]' "$LAST")"
    rm -f "$DN/$NL_NAME2"
else
    echo "[NOT TESTED] partial: a name that starts with a numbered name and a line feed is not counted (CR-20302): the file system refuses the name"
    SKIP=$((SKIP+1))
fi
mkdir "$DN/u_t_num_009.v"
expect_ok "partial: a directory with a numbered name in the destination" "FILE=$PN/a_core.sv"
expect_eq "partial: a directory with a numbered name is not counted, no warning (SR-20101)" \
    "0" "$(grep -c '^\[WARNING\]' "$LAST")"
rmdir "$DN/u_t_num_009.v"
expect_ok "partial: subdirectory" "FILE=$PN/sub"
expect_eq "partial: subdirectory, its design file has number 005 and its header keeps its path (S4)" \
    "$PASS2_DATA $PASS2_DATA" "$(tag_of "$DN/u_t_num_005.v") $(tag_of "$DN/sub/z_h.svh")"
expect_eq "partial: subdirectory, the other results are kept (S4)" \
    "$(src_sum "$NUM/Sub2/d.V") $(src_sum "$NUM/include/x_defs.svh")" \
    "$(tag_of "$DN/u_t_num_002.v") $(tag_of "$DN/include/x_defs.svh")"
echo tag > "$FAKE/mode"

# A design file that changes its extension keeps its number: a run on
# a part stops while the result with the other extension is there.
mv "$NUM/a_core.sv" "$NUM/a_core.v"
expect_refused "partial: a result of the same number with another extension stops the run (S4)" \
    'u_t_num_004\.sv has the number of u_t_num_004\.v with another extension: run make encryption on the whole IP directory' \
    "FILE=$PN/a_core.v"
# A run on a part removes no leftover.
cp "$DN/u_t_num_001.sv" "$DN/u_t_num_008.v"
expect_ok "partial: a run on a part with a leftover in the destination" "FILE=$PN/Sub2"
expect_envelope "partial: the leftover stays (S4)" "$DN/u_t_num_008.v"
# CR-20010: six numbered results (004.sv, 008.v left) for five design
# files: a warning, and the run goes on. CR-20101: it names both
# remedies. CR-20202: its first clause fits both causes.
expect_grep "partial: more numbered results than design files give a warning with both remedies (CR-20010, CR-20101, CR-20202)" \
    "^\[WARNING\] src/hdl/enc/v_src/peripheral/t_num/ holds 6 numbered result\(s\) for 5 design file\(s\), 1 numbered above 005: some are not results of the present numbering of this IP \(a design file was removed, or another IP has the name t_num\)\. When a design file was removed, a run on the whole IP directory \(FILE=$PN\) renumbers and removes them; when another IP has the name t_num, give that IP or this one another NAME instead \(a run on the whole IP directory would remove the results of the other IP\)\.\$" \
    "$LAST"

# S4: a run on the whole IP directory removes the leftovers that are
# protected envelopes.
expect_ok "whole: IP directory with two leftovers" "FILE=$PN"
expect_eq "whole: the leftovers u_t_num_004.sv and u_t_num_008.v are removed, the results written (S4)" \
    "$(printf '%s\n' include/x_defs.svh sub/z_h.svh u_t_num_001.sv u_t_num_002.v u_t_num_003.v \
        u_t_num_004.v u_t_num_005.v)" "$(results_of "$DN")"
expect_grep "whole: each removed file is named (S4)" \
    "^\[OK\] Removed src/hdl/enc/v_src/peripheral/t_num/u_t_num_004\.sv " "$LAST"
expect_grep "whole: each removed file is named, the second (S4)" \
    "^\[OK\] Removed src/hdl/enc/v_src/peripheral/t_num/u_t_num_008\.v " "$LAST"
expect_eq "whole: u_t_num_004.v comes from a_core.v (S2)" "$(src_sum "$NUM/a_core.v")" "$(tag_of "$DN/u_t_num_004.v")"

# The numbers shift when a design file is removed: _pre.v (003) goes,
# a_core.v takes 003, sub/c_sub.v 004, and 005 is a leftover.
rm -f "$NUM/_pre.v"
expect_ok "whole: a design file was removed" "FILE=$PN"
expect_eq "whole: the numbers shift, the last result is removed (S2, S4)" \
    "$(printf '%s\n' include/x_defs.svh sub/z_h.svh u_t_num_001.sv u_t_num_002.v u_t_num_003.v u_t_num_004.v)" \
    "$(results_of "$DN")"
expect_eq "whole: u_t_num_003.v comes from a_core.v and u_t_num_004.v from sub/c_sub.v (S2)" \
    "$(src_sum "$NUM/a_core.v") $(src_sum "$NUM/sub/c_sub.v")" \
    "$(tag_of "$DN/u_t_num_003.v") $(tag_of "$DN/u_t_num_004.v")"

# A leftover that is no envelope stops the run before any change.
echo '// plain text' > "$DN/u_t_num_009.sv"
echo 'notes' > "$DN/notes.txt"
expect_refused "whole: a leftover that is no protected envelope stops the run before any change (S4)" \
    'Not removed, it is not an encrypted file: src/hdl/enc/v_src/peripheral/t_num/u_t_num_009\.sv' "FILE=$PN"
rm -f "$DN/u_t_num_009.sv"
expect_ok "whole: after the plain leftover was removed by hand" "FILE=$PN"
expect_eq "whole: a file of another name in the destination stays" "notes" "$(cat "$DN/notes.txt" 2>/dev/null)"
# CR-20302: a run on the whole IP directory takes such an entry for no
# leftover: it neither stops at it nor removes it.
if cp "$DN/u_t_num_001.sv" "$DN/$NL_NAME2" 2>/dev/null; then
    expect_ok "whole: a destination entry whose name starts with a numbered name and a line feed (CR-20302)" "FILE=$PN"
    expect_eq "whole: such an entry is no leftover and stays (CR-20302)" "yes" \
        "$([[ -f "$DN/$NL_NAME2" ]] && echo yes)"
    rm -f "$DN/$NL_NAME2"
else
    echo "[NOT TESTED] whole: an entry that starts with a numbered name and a line feed is no leftover (CR-20302): the file system refuses the name"
    SKIP=$((SKIP+1))
fi

# CR-20010: a result numbered above the count of design files is left
# from an earlier numbering, also when there are not more results
# than design files: 001 and 005 for four design files.
rm -f "$DN/u_t_num_002.v" "$DN/u_t_num_003.v" "$DN/u_t_num_004.v"
cp "$DN/u_t_num_001.sv" "$DN/u_t_num_005.v"
expect_ok "partial: a run on a part with a result numbered above the design files" "FILE=$PN/Sub2"
expect_grep "partial: a result numbered above the design files gives a warning (CR-20010)" \
    "^\[WARNING\] src/hdl/enc/v_src/peripheral/t_num/ holds 2 numbered result\(s\) for 4 design file\(s\), 1 numbered above 004: " \
    "$LAST"
expect_ok "whole: the IP directory again after the warning" "FILE=$PN"
expect_eq "whole: the result numbered above the design files is removed" \
    "$(printf '%s\n' include/x_defs.svh notes.txt sub/z_h.svh u_t_num_001.sv u_t_num_002.v u_t_num_003.v \
        u_t_num_004.v)" "$(results_of "$DN")"
# CR-20201: more numbered results than design files and none numbered
# above their count (as when another IP with the name has a number with
# the other design extension): 003.sv beside 003.v for four design
# files.
cp "$DN/u_t_num_001.sv" "$DN/u_t_num_003.sv"
expect_ok "partial: a run on a part with more results than design files, none above" "FILE=$PN/Sub2"
expect_grep "partial: more results than design files and none numbered above give a warning (CR-20201)" \
    "^\[WARNING\] src/hdl/enc/v_src/peripheral/t_num/ holds 5 numbered result\(s\) for 4 design file\(s\), 0 numbered above 004: " \
    "$LAST"
expect_ok "whole: the IP directory again after the second warning" "FILE=$PN"
expect_eq "whole: the result with the other extension is removed" \
    "$(printf '%s\n' include/x_defs.svh notes.txt sub/z_h.svh u_t_num_001.sv u_t_num_002.v u_t_num_003.v \
        u_t_num_004.v)" "$(results_of "$DN")"

# S3: NAME.
expect_ok "name: NAME given on the command line" "FILE=$PN" NAME=n_alt
expect_eq "name: the results are below the given name (S3)" \
    "$(printf '%s\n' include/x_defs.svh sub/z_h.svh u_n_alt_001.sv u_n_alt_002.v u_n_alt_003.v u_n_alt_004.v)" \
    "$(results_of "$ENC/v_src/peripheral/n_alt")"
expect_eq "name: the place of the default name is not touched (S3)" \
    "$(printf '%s\n' include/x_defs.svh notes.txt sub/z_h.svh u_t_num_001.sv u_t_num_002.v u_t_num_003.v \
        u_t_num_004.v)" "$(results_of "$DN")"
runs="$(fake_runs)"
if NAME=t_x enc "FILE=$PN" >"$LAST" 2>&1 </dev/null; then
    cp "$LAST" "$OUT"
    report fail "name: NAME from the environment is refused (unexpected success)"
else
    expect_grep "name: NAME from the environment is refused, with the remedy (S3, CR-20007)" \
        'NAME is not from the command line \(origin: environment\): .*unset NAME in the shell .*or give NAME=<name> on the make command line' \
        "$LAST"
fi
expect_eq "name: NAME from the environment, the tool is not started" "$runs" "$(fake_runs)"
# CR-20009: a NAME set in a makefile named in MAKEFILES is refused
# too; an unset NAME (origin file through the export line of the
# Makefile, empty) is not.
echo 'NAME := n_mk' > "$TMP/name.mk"
if MAKEFILES="$TMP/name.mk" enc "FILE=$PN" >"$LAST" 2>&1 </dev/null; then
    cp "$LAST" "$OUT"
    report fail "name: NAME from a makefile named in MAKEFILES is refused (unexpected success)"
else
    expect_grep "name: NAME from a makefile named in MAKEFILES is refused (CR-20009)" \
        'NAME is not from the command line \(origin: file\)' "$LAST"
fi
expect_eq "name: NAME from MAKEFILES, the tool is not started and nothing is written" "$runs " \
    "$(fake_runs) $(ls -d "$ENC/v_src/peripheral/n_mk" 2>/dev/null)"
expect_ok "name: without NAME the run goes on under the IP directory name (CR-20009)" "FILE=$PN"
expect_grep "name: without NAME, the destination of the IP directory name (CR-20009)" \
    "^\[INFO\] Destination: $DN/\$" "$LAST"
# A NAME in MAKEFLAGS or GNUMAKEFLAGS of the environment counts as a
# command-line value (a documented limit, as for make ip).
MAKEFLAGS='NAME=n_mf' expect_ok "name: NAME through MAKEFLAGS counts as a command-line value (limit, CR-20009)" \
    "FILE=$PN"
expect_envelope "name: NAME through MAKEFLAGS, results below that name (limit, CR-20009)" \
    "$ENC/v_src/peripheral/n_mf/u_n_mf_001.sv"
rm -rf "$ENC/v_src/peripheral/n_mf"
# CR-20013: NAME may hold upper case letters; a letter outside ASCII
# is refused.
expect_ok "name: NAME with upper case letters (S3, CR-20013)" "FILE=$PN" NAME=N_Up
expect_eq "name: NAME with upper case letters, the results keep its case (S3, CR-20013)" \
    "$(printf '%s\n' include/x_defs.svh sub/z_h.svh u_N_Up_001.sv u_N_Up_002.v u_N_Up_003.v u_N_Up_004.v)" \
    "$(results_of "$ENC/v_src/peripheral/N_Up")"
rm -rf "$ENC/v_src/peripheral/N_Up"
expect_refused "name: NAME with a letter outside ASCII is refused (S3, CR-20013)" \
    '^\[ERROR\] NAME must be a letter, then letters, digits, _' "FILE=$PN" "NAME=$(printf 'n\303\244me')"
for n in 1abc _x a-b a.b 'a b' x/y; do
    expect_refused "name: NAME=$n is refused (S3)" '^\[ERROR\] NAME must be a letter, then letters, digits, _' \
        "FILE=$PN" "NAME=$n"
done
for n in common private import ai src hdl v_src vhd_src include enc instance rtl_common Common ENC; do
    expect_refused "name: reserved NAME=$n is refused (S3)" '^\[ERROR\] NAME must be a letter, then letters, digits, _' \
        "FILE=$PN" "NAME=$n"
done
# An IP directory name that cannot name the results asks for NAME.
for d in t-dash 9lives enc Common; do
    mkdir -p "$WS/src/hdl/private/v_src/peripheral/$d"
    cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/private/v_src/peripheral/$d/t_d.v"
    expect_refused "name: the IP directory name $d is refused, NAME= is asked for (S3)" \
        "The IP directory name $d cannot name the results .*give NAME=<name> on the make command line" \
        "FILE=src/hdl/private/v_src/peripheral/$d"
done
expect_ok "name: NAME= for such an IP directory (S3)" "FILE=src/hdl/private/v_src/peripheral/t-dash" NAME=t_dash
expect_envelope "name: NAME= for such an IP directory, result (S3)" "$ENC/v_src/peripheral/t_dash/u_t_dash_001.v"
for d in t-dash 9lives enc Common; do
    rm -rf "$WS/src/hdl/private/v_src/peripheral/$d"
done
rm -rf "$ENC/v_src/peripheral/t_dash" "$ENC/v_src/peripheral/n_alt"

# S2: at most 999 design files. The files are empty and only listed:
# one file is encrypted, and the refusal comes before the tool.
MANY="$WS/src/hdl/private/v_src/peripheral/t_many"
mkdir -p "$MANY"
i=0
while [[ $i -lt 999 ]]; do
    printf -v fn 'f%04d.v' "$i"
    : > "$MANY/$fn"
    i=$((i+1))
done
echo '// MARK_SRC t_many' > "$MANY/f0998.v"
echo pass > "$FAKE/mode"
expect_ok "numbers: 999 design files, one of them encrypted" "FILE=src/hdl/private/v_src/peripheral/t_many/f0998.v"
expect_envelope "numbers: 999 design files, the last file has number 999 (S2)" \
    "$ENC/v_src/peripheral/t_many/u_t_many_999.v"
: > "$MANY/f0999.v"
expect_refused "numbers: 1000 design files are refused before the tool (S2)" \
    'More than 999 design files below src/hdl/private/v_src/peripheral/t_many/' \
    "FILE=src/hdl/private/v_src/peripheral/t_many/f0998.v"
rm -rf "$MANY" "$ENC/v_src/peripheral/t_many"
SRC_NAMES="$SRC_NAMES f0998"

# ============================================================
# Linked Worktree (fake tool)
# ============================================================
# S1: a run in a linked worktree of a scratch repository puts the
# results into src/hdl/enc/ of the main checkout (the root that
# private_root.sh names) and nothing into the worktree; the work
# directory lies below src/hdl/<kind>/ of the worktree, which holds
# the source. git reads the configuration of a home directory inside
# the temporary directory.
GM="$TMP_P/gm"
GW="$TMP_P/gw"
tgit() {
    HOME="$TMP_P/home" XDG_CONFIG_HOME="$TMP_P/home/.config" GIT_CONFIG_NOSYSTEM=1 \
        git -c user.name="RTL Test" -c user.email=rtl-test@example.invalid "$@"
}
mkdir -p "$TMP_P/home/.config" "$GM"
cp "$RTL_ROOT/Makefile" "$GM/"
cp -R "$RTL_ROOT/common" "$GM/"
if { tgit init -q "$GM" && tgit -C "$GM" add -A && tgit -C "$GM" commit -q -m "test: scratch workspace" &&
    tgit -C "$GM" worktree add -q -b t_wt "$GW"; } >"$TMP/wt_fixture.txt" 2>&1; then
    cp "$TMP/wt_fixture.txt" "$OUT"
    report ok "worktree: fixture, a scratch main checkout with a linked worktree"
    mkdir -p "$GW/local" "$GW/src/hdl/import/v_src/peripheral/t_wimp"
    cp "$WS/local/env.sh" "$GW/local/env.sh"
    cp "$PRV/sub/t_enc_sub.v" "$GW/src/hdl/import/v_src/peripheral/t_wimp/t_wimp.v"
    SRC_NAMES="$SRC_NAMES t_wimp.v"
    if make -C "$GW" --no-print-directory encryption FILE=src/hdl/import/v_src/peripheral/t_wimp >"$OUT" 2>&1; then
        report ok "worktree: make encryption runs in a linked worktree (S1)"
    else
        report fail "worktree: make encryption runs in a linked worktree (S1)"
    fi
    cp "$OUT" "$LAST"
    cat "$OUT" >> "$ALL_OUT"
    expect_envelope "worktree: the result is in src/hdl/enc/ of the main checkout (S1)" \
        "$GM/src/hdl/enc/v_src/peripheral/t_wimp/u_t_wimp_001.v"
    expect_absent "worktree: nothing in src/hdl/enc/ of the worktree (S1)" "$GW/src/hdl/enc"
    expect_eq "worktree: no work directory is left in the worktree or the main checkout" "0 0" \
        "$(find "$GW/src" -name 'enc_work.*' | wc -l | tr -d ' ') $(find "$GM" -name 'enc_work.*' | wc -l | tr -d ' ')"
    expect_grep "worktree: the output names the main checkout as the destination (S1)" \
        "^\[INFO\] Destination \(main checkout\): $GM/src/hdl/enc/v_src/peripheral/t_wimp/\$" "$LAST"
else
    cp "$TMP/wt_fixture.txt" "$OUT"
    report fail "worktree: fixture, a scratch main checkout with a linked worktree"
fi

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
mkdir -p "$IP/src/hdl/enc/v_src"
echo '// plain file of the project' > "$IP/src/hdl/enc/v_src/t_enc_wrapper.v"

expect_refused "refused: kind ai" 'kind ai are uploaded as they are' \
    "FILE=src/hdl/ai/v_src/peripheral/t_ai/t_ai.v"
expect_refused "refused: file outside src/hdl" 'Not below the workspace src/hdl/' \
    "FILE=src/tb/common/t_tb.v"
expect_refused "refused: file outside the workspace" 'Not below the workspace src/hdl/' \
    "FILE=$TMP_P/outside/t_out.v"
expect_refused "refused: file of a project's src/hdl/enc/" 'Not below the workspace src/hdl/' \
    "FILE=ip_projects/private/peripheral/t_enc/src/hdl/enc/v_src/t_enc_wrapper.v"
expect_refused "refused: result in the shared place src/hdl/enc/" 'Not below src/hdl/private/ or src/hdl/import/' \
    "FILE=$R/u_t_enc_002.sv"
rm -rf "$IP/src/hdl/enc"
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
expect_absent "refused: no result of shared code in the shared place (I6)" "$ENC/v_src/peripheral/common"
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
SRC_NAMES="$SRC_NAMES c_x.v"
expect_ok "boundary: the IP common_x is encrypted (I6)" "FILE=src/hdl/private/v_src/peripheral/common_x/c_x.v"
expect_envelope "boundary: result in the shared place under the name common_x (I6, S3)" \
    "$ENC/v_src/peripheral/common_x/u_common_x_001.v"
rm -rf "$WS/src/hdl/private/v_src/peripheral/common" "$WS/src/hdl/private/vhd_src/peripheral/common" \
    "$WS/src/hdl/import/v_src/peripheral/common" "$WS/src/hdl/import/vhd_src/peripheral/common" \
    "$WS/src/hdl/private/v_src/bus/common" "$WS/src/hdl/private/v_src/peripheral/common_x" "$WS/src/hdl/private/vhd_src/peripheral/common_x" \
    "$WS/ip_projects/private/peripheral/common" "$WS/ip_projects/import/peripheral/common" \
    "$WS/ip_projects/private/peripheral/common_x" "$WS/src/fw/private/peripheral/common_x" \
    "$ENC/v_src/peripheral/common_x"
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
# S1: an IP without a project is encrypted all the same.
SRC_NAMES="$SRC_NAMES t_none.v"
expect_ok "no IP project: the IP is encrypted (S1)" "FILE=src/hdl/private/v_src/peripheral/t_none/t_none.v"
expect_envelope "no IP project: result in the shared place (S1)" "$ENC/v_src/peripheral/t_none/u_t_none_001.v"
expect_absent "no IP project: none was made (S1)" "$WS/ip_projects/private/peripheral/t_none"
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

# SR-20006: a name that a message prints while the list is built
# shows each byte outside printable ASCII as ?, so a control
# sequence in a file name does not reach the terminal.
ESC_NAME="t_e$(printf '\033')]0;t$(printf '\007').vhd"
cp "$PRV_VHD/t_enc_v.vhd" "$PRV/sub/$ESC_NAME"
expect_refused "refused: a file name with an ESC byte is printed with ? for it (SR-20006)" \
    'HDL file in the wrong language directory .*: sub/t_e\?\]0;t\?\.vhd$' "FILE=$P"
expect_eq "refused: no ESC or BEL byte in the output (SR-20006)" "0" \
    "$(LC_ALL=C grep -c "$(printf '[\033\007]')" "$LAST")"
rm -f "$PRV/sub/$ESC_NAME"
echo 'not HDL' > "$PRV/sub/t_n$(printf '\033')x.txt"
expect_refused "refused: a single file whose name holds an ESC byte is printed with ? for it (SR-20006)" \
    'Not an HDL file of v_src/ .*: sub/t_n\?x\.txt$' "FILE=$P/sub/t_n$(printf '\033')x.txt"
expect_eq "refused: no ESC byte in the output of the single file (SR-20006)" "0" \
    "$(LC_ALL=C grep -c "$(printf '\033')" "$LAST")"
rm -f "$PRV/sub/t_n$(printf '\033')x.txt"
# CR-20103: the same for a category directory whose name holds an
# ESC byte, in the two messages that name the category.
ESC_CAT="c$(printf '\033')x"
mkdir -p "$WS/src/hdl/private/v_src/$ESC_CAT/t_cat" "$WS/src/hdl/private/v_src/$ESC_CAT/common"
expect_refused "refused: a category with an ESC byte is printed with ? for it (CR-20103)" \
    'Not a category of common/scripts/hdl_categories\.conf: c\?x$' "FILE=src/hdl/private/v_src/$ESC_CAT/t_cat"
expect_eq "refused: no ESC byte in the output of the category (CR-20103)" "0" \
    "$(LC_ALL=C grep -c "$(printf '\033')" "$LAST")"
expect_refused "refused: the category of shared code with an ESC byte is printed with ? for it (CR-20103)" \
    'Shared code of a category \(src/hdl/private/v_src/c\?x/common/\) belongs to no IP' \
    "FILE=src/hdl/private/v_src/$ESC_CAT/common"
expect_eq "refused: no ESC byte in the output of the shared code (CR-20103)" "0" \
    "$(LC_ALL=C grep -c "$(printf '\033')" "$LAST")"
rm -rf "$WS/src/hdl/private/v_src/$ESC_CAT"

cp "$PRV/sub/t_enc_sub.v" "$PRV/sub/t space.v"
expect_refused "refused: HDL file name with a space" 'HDL file name with other characters' "FILE=$P/sub"
# S2: the numbers count every design file of the IP, so a name of
# another design file that cannot be listed stops a run on a part.
expect_refused "refused: HDL file name with a space elsewhere in the IP, run on one file (S2)" \
    'HDL file name with other characters' "FILE=$P/t_enc.sv"
rm -f "$PRV/sub/t space.v"

ln -s t_enc.sv "$PRV/t_link.sv"
expect_refused "refused: file that is a symbolic link" 'The path is a symbolic link' \
    "FILE=$P/t_link.sv"
expect_refused "refused: symbolic link below the directory" 'Symbolic link below the directory' \
    "FILE=$P"
expect_refused "refused: symbolic link elsewhere in the IP directory, run on a subdirectory (S2)" \
    'Symbolic link below the IP directory' "FILE=$P/sub"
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
# decides the IP and the name of its results.
ln -s t_enc "$WS/src/hdl/private/v_src/peripheral/t_alias"
rm -f "$DV/u_t_enc_002.sv"
expect_ok "link on the way: the physical path decides" \
    "FILE=src/hdl/private/v_src/peripheral/t_alias/t_enc.sv"
expect_envelope "link on the way: result under the name of the IP directory" "$DV/u_t_enc_002.sv"
rm -f "$WS/src/hdl/private/v_src/peripheral/t_alias"

mkdir -p "$WS/src/hdl/private/v_src/peripheral/t+x"
cp "$PRV/sub/t_enc_sub.v" "$WS/src/hdl/private/v_src/peripheral/t+x/t_x.v"
expect_refused "refused: IP name with another character" 'IP name with other characters' \
    "FILE=src/hdl/private/v_src/peripheral/t+x/t_x.v"
rm -rf "$WS/src/hdl/private/v_src/peripheral/t+x"

# Sources that are refused for their content; the message names the
# result (S4). With sub/t_nul.v the design files are sub/t_enc_sub.v
# (001), sub/t_nul.v (002), t_enc.sv (003); the same for t_prg.v.
# The runs take the IP directory: a run on a part would stop first,
# since the destination holds u_t_enc_002.sv (S4).
SRC_NAMES="$SRC_NAMES t_nul.v t_prg.v t_prg.vhd"
printf 'module t_nul; // \000\nendmodule\n' > "$PRV/sub/t_nul.v"
expect_refused "refused: source with a NUL byte" \
    'Not a text file \(it holds a NUL byte\): u_t_enc_002\.v$' "FILE=$P"
rm -f "$PRV/sub/t_nul.v"
{ echo 'module t_prg (input wire a, output wire b);'; echo '`pragma protect begin'
  echo 'assign b = a;'; echo '`pragma protect end'; echo 'endmodule'; } > "$PRV/sub/t_prg.v"
expect_refused "refused: source with a protected region" \
    'holds protect pragmas and is not encrypted.*: u_t_enc_002\.v$' "FILE=$P"
{ echo '// pragma protect key_keyowner = "Other", key_method = "rsa", key_public_key'
  echo 'module t_prg; endmodule'; } > "$PRV/sub/t_prg.v"
expect_refused "refused: source with a protect pragma in a comment" \
    'holds protect pragmas and is not encrypted' "FILE=$P"
cp "$DV/u_t_enc_002.sv" "$PRV/sub/t_prg.v"
expect_refused "refused: source that is already encrypted" \
    'holds protect pragmas and is not encrypted' "FILE=$P"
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
# sub/T_UP.V sorts before sub/t_enc_sub.v in byte order: 001.
{ cat "$PRV/sub/t_enc_sub.v"; echo '// MARK_SRC upper'; } > "$PRV/sub/T_UP.V"
SRC_NAMES="$SRC_NAMES T_UP.V"
echo tag > "$FAKE/mode"
expect_ok "upper case extension: the file is encrypted" "FILE=$P"
expect_eq "upper case extension: result u_t_enc_001.v, extension in lower case (S2)" \
    "$(printf '%s\n' include/t_enc_func.svh u_t_enc_001.v u_t_enc_002.v u_t_enc_003.sv)" "$(results_of "$DV")"
expect_eq "upper case extension: u_t_enc_001.v comes from sub/T_UP.V (S2)" \
    "$(src_sum "$PRV/sub/T_UP.V")" "$(tag_of "$DV/u_t_enc_001.v")"
rm -f "$PRV/sub/T_UP.V"
echo pass > "$FAKE/mode"
expect_ok "upper case extension: the IP directory again, without the file" "FILE=$P"
expect_eq "upper case extension: the IP directory again, the leftovers are removed (S4)" \
    "$(printf '%s\n' include/t_enc_func.svh u_t_enc_001.v u_t_enc_002.sv)" "$(results_of "$DV")"

if [[ "$(id -u)" != 0 ]]; then
    mkdir -p "$PRV/locked"
    cp "$PRV/sub/t_enc_sub.v" "$PRV/locked/t_locked.v"
    chmod 000 "$PRV/locked"
    expect_refused "refused: directory that cannot be read" \
        'Cannot read every directory below the path' "FILE=$P"
    expect_refused "refused: directory of the IP that cannot be read, run on one file (S2)" \
        'Cannot read every directory of the IP directory' "FILE=$P/t_enc.sv"
    chmod 755 "$PRV/locked"
    rm -rf "$PRV/locked"
fi

# S5: no link and no file on the way from the root to the place of a
# result.
mv "$DV/include" "$TMP/enc_inc"
: > "$DV/include"
expect_refused "refused: a file at the place of a directory of the destination" \
    'Symbolic link or file on the way' "FILE=$P"
rm -f "$DV/include"
mv "$TMP/enc_inc" "$DV/include"
for d in "$ENC" "$ENC/v_src" "$ENC/v_src/peripheral" "$DV"; do
    mv "$d" "$TMP/enc_moved"
    ln -s "$TMP_P/outside" "$d"
    expect_refused "refused: symbolic link on the way to the destination, ${d#"$WS"/} (S5)" \
        'Symbolic link or file on the way' "FILE=$P/t_enc.sv"
    rm -f "$d"
    : > "$d"
    expect_refused "refused: a file on the way to the destination, ${d#"$WS"/} (S5)" \
        'Symbolic link or file on the way' "FILE=$P/t_enc.sv"
    rm -f "$d"
    mv "$TMP/enc_moved" "$d"
done
expect_absent "refused: nothing was written through the links" "$TMP/outside/u_t_enc_002.sv"

# A file written by hand at the place of a result is never replaced.
cp "$DV/include/t_enc_func.svh" "$TMP/kept.svh"
echo '// plain file' > "$DV/include/t_enc_func.svh"
expect_refused "refused: plain file at the place of a header result" \
    "Not replaced, it is not an encrypted file: $R/include/t_enc_func\.svh" "FILE=$P"
cp "$TMP/kept.svh" "$DV/include/t_enc_func.svh"
cp "$DV/u_t_enc_002.sv" "$TMP/kept.sv"
echo '// plain file' > "$DV/u_t_enc_002.sv"
expect_refused "refused: plain file at the place of a numbered result" \
    "Not replaced, it is not an encrypted file: $R/u_t_enc_002\.sv" "FILE=$P/t_enc.sv"
cp "$TMP/kept.sv" "$DV/u_t_enc_002.sv"

write_env 0 "$FAKE/root"
expect_refused "refused: Vivado disabled" 'Vivado is disabled on this machine' "FILE=$P/t_enc.sv"
write_env 1 "$FAKE/root"

# CR-20002: when private_root.sh cannot tell the root that holds
# src/hdl/enc/ (here a .git entry that git cannot use), the run stops
# before the tool and changes nothing.
: > "$WS/.git"
expect_refused "refused: the root that holds src/hdl/enc/ cannot be told (S1, CR-20002)" \
    'Cannot tell the workspace root that holds src/hdl/enc/ \(see above\); nothing was encrypted\.' \
    "FILE=$P/t_enc.sv"
rm -f "$WS/.git"

# ============================================================
# Top Information (fake tool)
# ============================================================
# T1 to T4, T9, T10 as far as run_encrypt.sh carries them: the
# argument file that it gives to common/tcl/hdl_top_info.tcl, the
# checks of the file that the tool writes, and each result of the
# tool. The tool itself is tested by make test-enc-top. The IP t_top
# (private, no IP project) has a line in the form of a comment of the
# file; the shared code of the rows above (src/hdl/private/v_src/
# common/t_shared.v) is still there.
TT="$WS/src/hdl/private/v_src/peripheral/t_top"
TT_VHD="$WS/src/hdl/private/vhd_src/peripheral/t_top"
PT="src/hdl/private/v_src/peripheral/t_top"
DT="$ENC/v_src/peripheral/t_top"
RT="src/hdl/enc/v_src/peripheral/t_top"
CONF_T="$DT/u_t_top_top.conf"
CAT_COMMON="$WS/src/hdl/private/v_src/peripheral/common"
mkdir -p "$TT/include" "$TT_VHD" "$CAT_COMMON/include" "$WS/src/hdl/private/v_src/common/include"
cat > "$TT/t_top.sv" <<'EOF'
// MARK_SRC t_top
# MARK_SRC a line in the form of a comment of the file
module t_top (input wire logic a_i, output logic b_o);
`include "t_top_defs.svh"
    assign b_o = a_i;
endmodule
EOF
echo '// MARK_SRC t_top_defs' > "$TT/include/t_top_defs.svh"
echo '-- MARK_SRC t_top_v' > "$TT_VHD/t_top_v.vhd"
echo '// MARK_SRC c_cat' > "$CAT_COMMON/c_cat.sv"
echo '// MARK_SRC c_cat_defs' > "$CAT_COMMON/include/c_cat.svh"
echo '// MARK_SRC c_defs' > "$WS/src/hdl/private/v_src/common/include/c_defs.svh"
# (Headers keep their names in the results, so t_top_defs is named.)
SRC_NAMES="$SRC_NAMES t_top.sv t_top_v.vhd c_cat"
cat > "$FAKE/top_conf" <<'EOF'
# u_t_top_top.conf (fake tool)
top t_top
port input a_i - -
port output b_o - -
EOF
cp "$FAKE/top_conf" "$TMP/top_conf.valid"
WORKRE="$WS/src/hdl/private/enc_work\\.[A-Za-z0-9]+"

echo none > "$FAKE/topmode"
truns="$(top_runs)"
expect_ok "top: a run on the whole IP directory, no top candidate: the run passes (T2)" "FILE=$PT"
expect_eq "top: the tool of the top information runs once in a run on the whole IP directory (T1)" \
    "$((truns+1))" "$(top_runs)"
expect_envelope "top: no candidate, the results are written (T2)" "$DT/u_t_top_001.sv"
expect_absent "top: no candidate, no u_t_top_top.conf (T2)" "$CONF_T"
expect_grep "top: no candidate, one warning with the reason, what to give, and the log (T2)" \
    "^\[WARNING\] u_t_top_top\.conf was not written: no top candidate among the files of the run: give TOP=<module>\. The encrypted results are written all the same\. Log of the elaboration \(it can name modules and files of the design and of the shared code read in place\): $WS/local/logs/vivado/top_info_[0-9_]+\.log\$" \
    "$LAST"
expect_eq "top: no candidate, exactly one warning (T2)" "1" "$(grep -c '^\[WARNING\]' "$LAST")"
expect_eq "top: the argument file gives the language directory of the run (T4)" "lang v_src" \
    "$(grep '^lang ' "$FAKE/top_args")"
expect_grep "top: the argument file gives the plain copy of the design file in the work directory (T4)" \
    "^file $WORKRE/plain/u_t_top_001\.sv\$" "$FAKE/top_args"
expect_eq "top: one file line per design file of the run (T4)" "1" "$(grep -c '^file ' "$FAKE/top_args")"
expect_eq "top: the include directories: the shared code, the category, then the header copies of the IP (T9)" \
    "$(printf '%s\n' "incdir $WS/src/hdl/private/v_src/common/include" "incdir $CAT_COMMON/include" \
        "incdir @WORK@/plain/include")" \
    "$(grep '^incdir ' "$FAKE/top_args" | sed -E "s,^incdir $WORKRE/,incdir @WORK@/,")"
expect_grep "top: the shared code is read in place (T9)" \
    "^source $WS/src/hdl/private/v_src/common/t_shared\.v\$" "$FAKE/top_args"
expect_grep "top: the shared code of the category is read in place (T9)" \
    "^source $CAT_COMMON/c_cat\.sv\$" "$FAKE/top_args"
expect_grep "top: the other language directory of the IP is read in place (T9)" \
    "^source $TT_VHD/t_top_v\.vhd\$" "$FAKE/top_args"
expect_eq "top: no top, old, or part line without TOP and an earlier file (T2, T8)" "0" \
    "$(grep -c -E '^(top|old|part)( |$)' "$FAKE/top_args")"
expect_grep "top: the tool writes the file into the work directory" \
    "^out $WORKRE/top/u_t_top_top\.conf\$" "$FAKE/top_args"
expect_grep "top: the messages of the tool name the file u_t_top_top.conf" '^label u_t_top_top\.conf$' \
    "$FAKE/top_args"
expect_no_names "top: the output names no source design file (T10)" "$LAST" t_top.sv t_top_v.vhd t_shared.v c_cat.sv
expect_no_fixed "top: nothing that the tool prints reaches the output (T10)" "MARK_SRC" "$LAST"

echo write > "$FAKE/topmode"
expect_ok "top: the tool writes the file: the run passes (T1)" "FILE=$PT"
expect_eq "top: the file is moved into the destination as the tool wrote it (T1)" \
    "$(cat "$TMP/top_conf.valid")" "$(cat "$CONF_T" 2>/dev/null)"
expect_grep "top: the output names the file (T1)" "^\[OK\] $RT/u_t_top_top\.conf\$" "$LAST"
if bash "$WS/common/scripts/enc_top.sh" check "$CONF_T" >"$OUT" 2>&1; then
    report ok "top: the reader accepts the file in the destination (T3)"
else
    report fail "top: the reader accepts the file in the destination (T3)"
fi
expect_grep "top: the [INFO] lines of the tool are passed on (T7)" '^\[INFO\] Top t_x: ' "$LAST"
expect_grep "top: the [WARNING] lines of the tool are passed on, an ESC byte as ? (T7, T10)" \
    '^\[WARNING\] Parameter P is fixed \(the wrapper leaves its default\): ESC \?\[31m here\.$' "$LAST"
expect_eq "top: no ESC byte in the output (T10)" "0" "$(LC_ALL=C grep -c "$(printf '\033')" "$LAST")"
expect_eq "top: no warning of a file that was not written (T1)" "0" "$(grep -c 'was not written' "$LAST")"
expect_no_fixed "top: a line of another form in the messages is not passed on (T10)" "MARK_SRC" "$LAST"
expect_ok "top: again, with the file of the earlier run" "FILE=$PT"
expect_eq "top: the earlier file is given to the tool (T8)" "old $CONF_T" "$(grep '^old ' "$FAKE/top_args")"
expect_eq "top: the temporary directory of Vivado of the top information lies in the work directory (one -tempDir)" "1|1" \
    "$(grep -c -x -e '-tempDir' "$FAKE/top_cmd")|$(sed -n '/^-tempDir$/{n;p;}' "$FAKE/top_cmd" | grep -c -E "^$WORKRE/top/tool/tmp\$")"
expect_eq "top: the temporary directory of Vivado of the encryption lies in the work directory (one -tempDir)" "1|1" \
    "$(grep -c -x -e '-tempDir' "$FAKE/args")|$(sed -n '/^-tempDir$/{n;p;}' "$FAKE/args" | grep -c -E "^$WORKRE/tmp\$")"

truns="$(top_runs)"
conf_sum="$(cksum < "$CONF_T")"
expect_ok "top: a run on a part" "FILE=$PT/t_top.sv"
expect_eq "top: a run on a part does not run the tool and leaves the file (T1)" "$truns $conf_sum" \
    "$(top_runs) $(cksum < "$CONF_T")"
expect_grep "top: a run on a part says that the file is left as it is (T1)" \
    "^\[INFO\] A run on a part does not read the top: $RT/u_t_top_top\.conf is left as it is\.\$" "$LAST"
expect_ok "top: TOP on a run on a part" "FILE=$PT/t_top.sv" TOP=t_top
expect_grep "top: a run on a part says that TOP and DEPS apply to a run on the whole IP directory" \
    '^\[INFO\] TOP and DEPS are used by a run on the whole IP directory only\.$' "$LAST"
expect_eq "top: TOP on a run on a part, the tool does not run" "$truns" "$(top_runs)"
expect_ok "top: a run on a part of an IP without the file" "FILE=src/hdl/private/v_src/peripheral/t_enc/t_enc.sv"
expect_grep "top: a run on a part says that a run on the whole IP directory writes the file (T1)" \
    "^\[INFO\] A run on a part does not read the top: $R/u_t_enc_top\.conf does not exist yet; a run on the whole IP directory \(FILE=$P\) writes it\.\$" \
    "$LAST"

echo none > "$FAKE/topmode"
expect_ok "top: no candidate and an earlier file: the run passes (T2)" "FILE=$PT"
expect_eq "top: no candidate, the earlier file is kept (T2)" "$conf_sum" "$(cksum < "$CONF_T")"
expect_grep "top: no candidate, the earlier file is named as possibly stale (T2)" \
    "^\[WARNING\] u_t_top_top\.conf was not written: no top candidate .* $RT/u_t_top_top\.conf of an earlier run is left as it is and may be stale\. Log " \
    "$LAST"
expect_ok "top: TOP on the command line" "FILE=$PT" TOP=t_top
expect_eq "top: TOP is given to the tool (T2)" "top t_top" "$(grep '^top ' "$FAKE/top_args")"

# VHDL: the other language directory is v_src/ with its headers.
expect_ok "top: a run on the whole VHDL directory" "FILE=src/hdl/private/vhd_src/peripheral/t_top"
expect_eq "top: VHDL, the language directory and the plain copy (T4)" \
    "lang vhd_src|file @WORK@/plain/u_t_top_001.vhd" \
    "$(grep -E '^(lang|file) ' "$FAKE/top_args" | sed -E "s,^file $WORKRE/,file @WORK@/," | tr '\n' '|' | sed 's/|$//')"
expect_grep "top: VHDL, the design file of v_src/ is read in place (T9)" "^source $TT/t_top\.sv\$" "$FAKE/top_args"
expect_grep "top: VHDL, the include directory of v_src/ is read in place (T9)" "^incdir $TT/include\$" "$FAKE/top_args"
rm -rf "$ENC/vhd_src/peripheral/t_top"

# A link in a place that is read in place: the place is left out.
ln -s "$TMP_P/outside" "$CAT_COMMON/lnk"
expect_ok "top: a symbolic link below the shared code of the category" "FILE=$PT"
expect_grep "top: that place is left out with a line (no link is followed)" \
    '^\[INFO\] Not read for u_t_top_top\.conf \(a symbolic link, or a directory that cannot be read\): src/hdl/private/v_src/peripheral/common/$' \
    "$LAST"
expect_eq "top: no file of that place is given to the tool" "0" "$(grep -c "^source $CAT_COMMON/" "$FAKE/top_args")"
rm -f "$CAT_COMMON/lnk"

# TOP and DEPS: from the command line only, and checked before any
# change.
truns="$(top_runs)"
runs="$(fake_runs)"
for v in TOP DEPS; do
    if [[ "$v" == TOP ]]; then val=t_top; else val=peripheral/t_dep; fi
    if env "$v=$val" make -C "$WS" --no-print-directory encryption "FILE=$PT" >"$LAST" 2>&1 </dev/null; then
        cp "$LAST" "$OUT"
        report fail "top: $v from the environment is refused (unexpected success)"
    else
        expect_grep "top: $v from the environment is refused, with the remedy (T2, T9)" \
            "$v is not from the command line \\(origin: environment\\): .*unset $v in the shell .*or give $v=" "$LAST"
    fi
    cat "$LAST" >> "$ALL_OUT"
done
expect_eq "top: TOP and DEPS from the environment, no tool is started" "$runs $truns" "$(fake_runs) $(top_runs)"
expect_refused "top: TOP that is no module name is refused (T2)" '^\[ERROR\] TOP must be a module name' "FILE=$PT" TOP=1x
expect_refused "top: TOP with a blank is refused (T2)" '^\[ERROR\] TOP must be a module name' "FILE=$PT" "TOP=a b"
expect_refused "top: TOP with a line feed is refused (T2)" '^\[ERROR\] TOP must be a module name' "FILE=$PT" \
    "TOP=t_top"$'\n'"part x"

# DEPS: an encrypted IP t_dep in both language directories, with a
# header and a file of another name.
DD="$ENC/v_src/peripheral/t_dep"
mkdir -p "$DD/include" "$ENC/vhd_src/peripheral/t_dep"
cp "$DT/u_t_top_001.sv" "$DD/u_t_dep_001.sv"
cp "$DT/u_t_top_001.sv" "$DD/include/t_dep.svh"
cp "$DT/u_t_top_001.sv" "$ENC/vhd_src/peripheral/t_dep/u_t_dep_001.vhd"
cp "$TMP/top_conf.valid" "$DD/u_t_dep_top.conf"
expect_ok "deps: DEPS with an encrypted IP (T9)" "FILE=$PT" DEPS=peripheral/t_dep
expect_eq "deps: its numbered results of both language directories are given to the tool (T9)" \
    "$(printf 'dep %s\n' "$DD/u_t_dep_001.sv" "$ENC/vhd_src/peripheral/t_dep/u_t_dep_001.vhd")" \
    "$(grep '^dep ' "$FAKE/top_args")"
expect_grep "deps: the directory of its headers is an include directory (T9)" "^incdir $DD/include\$" "$FAKE/top_args"
expect_ok "deps: two entries" "FILE=$PT" "DEPS=peripheral/t_dep peripheral/t_enc"
expect_eq "deps: two entries, the results of both (T9)" "2" \
    "$(grep -c -x -F -e "dep $DD/u_t_dep_001.sv" -e "dep $DV/u_t_enc_002.sv" "$FAKE/top_args")"
for spec in "peripheral|DEPS takes entries <category>/<name>" \
    "peripheral/t_dep/x|DEPS takes entries <category>/<name>" \
    "analog/t_dep|DEPS: not a category of common/scripts/hdl_categories\.conf: analog/t_dep" \
    "peripheral/9x|DEPS: the name must be a letter" \
    "peripheral/common|DEPS: the name must be a letter" \
    "peripheral/t_dep peripheral/t_dep|DEPS names peripheral/t_dep twice" \
    "peripheral/t_top|DEPS names the results of this IP itself: peripheral/t_top" \
    "peripheral/t_nodep|DEPS peripheral/t_nodep: no encrypted design file"; do
    expect_refused "deps: DEPS=${spec%%|*} is refused before any change (T9)" "${spec#*|}" "FILE=$PT" "DEPS=${spec%%|*}"
done
echo '// MARK_SRC plain file' > "$DD/u_t_dep_002.v"
expect_refused "deps: a numbered file of DEPS that is no envelope is refused before any change (T9)" \
    "DEPS peripheral/t_dep: not an encrypted file: src/hdl/enc/v_src/peripheral/t_dep/u_t_dep_002\.v\$" \
    "FILE=$PT" DEPS=peripheral/t_dep
rm -f "$DD/u_t_dep_002.v"
echo '// MARK_SRC plain header' > "$DD/include/t_x.svh"
expect_refused "deps: a header of DEPS that is no envelope is refused before any change (T9)" \
    "DEPS peripheral/t_dep: not an encrypted file: src/hdl/enc/v_src/peripheral/t_dep/include/t_x\.svh\$" \
    "FILE=$PT" DEPS=peripheral/t_dep
rm -f "$DD/include/t_x.svh"
ln -s "$DD/u_t_dep_001.sv" "$DD/u_t_dep_003.sv"
expect_refused "deps: a symbolic link below a place of DEPS is refused (T9)" \
    'DEPS peripheral/t_dep: symbolic link below src/hdl/enc/v_src/peripheral/t_dep/' "FILE=$PT" DEPS=peripheral/t_dep
rm -f "$DD/u_t_dep_003.sv"
ln -s "$DD" "$ENC/v_src/peripheral/t_dlnk"
expect_refused "deps: a place of DEPS that is a symbolic link is refused (T9)" \
    'DEPS peripheral/t_dlnk: symbolic link or file on the way to src/hdl/enc/v_src/peripheral/t_dlnk/' \
    "FILE=$PT" DEPS=peripheral/t_dlnk
rm -f "$ENC/v_src/peripheral/t_dlnk"
# A file of DEPS that becomes plain while the tool runs: DEPS is
# checked again before the first move; the file of the tool is not
# moved, the results are.
echo write > "$FAKE/topmode"
expect_ok "deps: a run that writes the file, before the change of DEPS" "FILE=$PT" DEPS=peripheral/t_dep
conf_sum="$(cksum < "$CONF_T")"
echo plant > "$FAKE/topmode"
echo "$DD/u_t_dep_001.sv" > "$FAKE/wrap_target"
expect_ok "deps: a file of DEPS made plain during the run: the run passes" "FILE=$PT" DEPS=peripheral/t_dep
expect_grep "deps: a file of DEPS made plain during the run: the results are moved" \
    "^\[OK\] $RT/u_t_top_001\.sv\$" "$LAST"
expect_eq "deps: a file of DEPS made plain during the run: the file of the tool is not moved, the earlier file stays" \
    "$conf_sum|0" "$(cksum < "$CONF_T")|$(grep -c "^\[OK\] $RT/u_t_top_top\.conf\$" "$LAST")"
expect_grep "deps: a file of DEPS made plain during the run: one warning says why" \
    "^\[WARNING\] u_t_top_top\.conf was not written: a file of DEPS failed its checks after the tool had read it \(a run of make encryption with the same DEPS names it\)\. The encrypted results are written all the same\. $RT/u_t_top_top\.conf of an earlier run is left as it is and may be stale\. " \
    "$LAST"
cp "$DT/u_t_top_001.sv" "$DD/u_t_dep_001.sv"
echo none > "$FAKE/topmode"

# T4: a file of the name u_t_top_top.conf in the destination is
# replaced only when the reader accepts it; anything else stops a run
# on the whole IP directory before any change.
cp "$CONF_T" "$TMP/conf_kept"
echo '// MARK_SRC plain file' > "$CONF_T"
expect_refused "conf: a plain file named u_t_top_top.conf stops a run on the whole IP directory before any change (T4)" \
    "Not replaced, it is not a top information file that common/scripts/enc_top\.sh accepts: $RT/u_t_top_top\.conf" \
    "FILE=$PT"
expect_ok "conf: a run on a part leaves that plain file" "FILE=$PT/t_top.sv"
expect_eq "conf: the plain file is unchanged" "// MARK_SRC plain file" "$(cat "$CONF_T")"
printf 'top t_top\ntop t_top\n' > "$CONF_T"
expect_refused "conf: a file that the reader refuses (two top lines) stops the run before any change (T3, T4)" \
    "Not replaced, it is not a top information file .*: $RT/u_t_top_top\.conf" "FILE=$PT"
rm -f "$CONF_T"
mkdir "$CONF_T"
expect_refused "conf: a directory named u_t_top_top.conf stops the run before any change (T4)" \
    "Not replaced, it is not a top information file .*: $RT/u_t_top_top\.conf" "FILE=$PT"
rmdir "$CONF_T"
ln -s "$TMP/conf_kept" "$CONF_T"
expect_refused "conf: a symbolic link named u_t_top_top.conf stops the run before any change (T4)" \
    "Not replaced, it is not a top information file .*: $RT/u_t_top_top\.conf" "FILE=$PT"
rm -f "$CONF_T"
# A plain file that appears there while the tool runs stops the run
# before the first move (mode pass2: a moved result would show it).
echo pass2 > "$FAKE/mode"
echo plant > "$FAKE/topmode"
echo "$CONF_T" > "$FAKE/wrap_target"
if enc "FILE=$PT" >"$LAST" 2>&1; then
    cp "$LAST" "$OUT"
    report fail "conf: a plain file written there during the run stops the run (unexpected success)"
else
    expect_grep "conf: a plain file written there during the run stops the run before the first move (T4)" \
        "Not replaced, it is not a top information file .*: $RT/u_t_top_top\.conf" "$LAST"
fi
cat "$LAST" >> "$ALL_OUT"
expect_eq "conf: that file is kept, no result is moved, no work directory (T4)" \
    "// plain file written during the run|QUJDREVGR0g=|0" \
    "$(cat "$CONF_T")|$(tag_of "$DT/u_t_top_001.sv")|$(work_dirs)"
cp "$TMP/conf_kept" "$CONF_T"
conf_sum="$(cksum < "$CONF_T")"

# T3, T4: a file that the tool wrote is moved only when the reader
# accepts it and no line of a plain copy is in it.
echo write > "$FAKE/topmode"
printf 'top t_top\ntop t_top\n' > "$FAKE/top_conf"
expect_ok "check: a file of the tool that the reader refuses: the run passes (T3)" "FILE=$PT"
expect_eq "check: that file is not moved, the earlier file stays, the results are moved (T3)" \
    "$conf_sum|$PASS2_DATA" "$(cksum < "$CONF_T")|$(tag_of "$DT/u_t_top_001.sv")"
expect_grep "check: one warning says why and names the earlier file (T3)" \
    "^\[WARNING\] u_t_top_top\.conf was not written: the file that the tool wrote failed the checks \(the reader, or a line of a source in it\)\. The encrypted results are written all the same\. $RT/u_t_top_top\.conf of an earlier run is left as it is and may be stale\. " \
    "$LAST"
{ echo '# MARK_SRC a line in the form of a comment of the file'; cat "$TMP/top_conf.valid"; } > "$FAKE/top_conf"
expect_ok "check: a file of the tool that holds a line of a source: the run passes (T4)" "FILE=$PT"
expect_eq "check: that file is not moved, the earlier file stays (T4)" "$conf_sum" "$(cksum < "$CONF_T")"
expect_grep "check: one warning says why (T4)" \
    '^\[WARNING\] u_t_top_top\.conf was not written: the file that the tool wrote failed the checks' "$LAST"
expect_no_fixed "check: no line of a source in the file of the destination (T4)" "MARK_SRC" "$CONF_T"
# The same with a line of a design file that the tool read in place
# (the shared code of the category).
cp "$CAT_COMMON/c_cat.sv" "$TMP/c_cat.kept"
echo '# MARK_SRC a line of the shared code in the form of a comment' >> "$CAT_COMMON/c_cat.sv"
{ echo '# MARK_SRC a line of the shared code in the form of a comment'; cat "$TMP/top_conf.valid"; } > "$FAKE/top_conf"
expect_ok "check: a file of the tool that holds a line of a source read in place: the run passes (T4)" "FILE=$PT"
expect_eq "check: that file is not moved, the earlier file stays (a source read in place, T4)" "$conf_sum" "$(cksum < "$CONF_T")"
expect_grep "check: one warning says why (a source read in place, T4)" \
    '^\[WARNING\] u_t_top_top\.conf was not written: the file that the tool wrote failed the checks' "$LAST"
cp "$TMP/c_cat.kept" "$CAT_COMMON/c_cat.sv"
cp "$TMP/top_conf.valid" "$FAKE/top_conf"

# T2: a tool that fails never blocks or loses the results and leaves
# nothing plain outside the work directory.
for spec in "error|the tool failed \(exit status 1: the tool failed \(see the log of the run\)\)" \
    "crash|the tool failed \(exit status 7\)"; do
    m="${spec%%|*}"
    echo "$m" > "$FAKE/topmode"
    echo pass > "$FAKE/mode"
    expect_ok "failure ($m): the run passes (T2)" "FILE=$PT"
    expect_eq "failure ($m): the results are moved, the earlier file stays (T2)" \
        "QUJDREVGR0g=|$conf_sum" "$(tag_of "$DT/u_t_top_001.sv")|$(cksum < "$CONF_T")"
    expect_grep "failure ($m): one warning with the exit status and the earlier file (T2)" \
        "^\[WARNING\] u_t_top_top\.conf was not written: ${spec#*|}\. The encrypted results are written all the same\. $RT/u_t_top_top\.conf of an earlier run is left as it is and may be stale\. " \
        "$LAST"
    expect_eq "failure ($m): no work directory, nothing plain outside it (T2, T4)" "0|" \
        "$(work_dirs)|$(plain_outside)"
done
echo none > "$FAKE/topmode"
echo pass > "$FAKE/mode"
rm -rf "$TT" "$TT_VHD" "$CAT_COMMON" "$DT" "$ENC/v_src/peripheral/t_dep" "$ENC/vhd_src/peripheral/t_dep" \
    "$WS/src/hdl/private/v_src/common/include/c_defs.svh"

# ============================================================
# Generated Top Wrapper (fake tool)
# ============================================================
# The top wrapper that make ip generates (<ip_name>_wrapper.v directly
# in the v_src/ directory of the IP, first line the mark of
# common/scripts/make_wrapper.sh) is no design file of the run: not
# copied, encrypted, numbered, counted for the warning of a run on a
# part, or given to the top information; one line says so: [INFO] for
# the kind import, [WARNING] for the kind private, where make ip never
# writes a wrapper (review SR-22002). A FILE that names it is refused. A
# file of that name without the mark is a design file like any other.
# The IP t_wrp (private): t_wrp.sv (001), t_wrp_wrapper.v, t_wrp_x.sv
# (002 when the wrapper is left out, 003 when it counts).
TW="$WS/src/hdl/private/v_src/peripheral/t_wrp"
TW_VHD="$WS/src/hdl/private/vhd_src/peripheral/t_wrp"
PW="src/hdl/private/v_src/peripheral/t_wrp"
DW="$ENC/v_src/peripheral/t_wrp"
RW="src/hdl/enc/v_src/peripheral/t_wrp"
WMARK='// Generated by make ip (common/scripts/make_wrapper.sh): do not edit, a hand edit is lost at the next make ip.'
mkdir -p "$TW/sub" "$TW_VHD"
echo '// MARK_SRC t_wrp' > "$TW/t_wrp.sv"
echo '// MARK_SRC t_wrp_x' > "$TW/t_wrp_x.sv"
echo '-- MARK_SRC t_wrp_v' > "$TW_VHD/t_wrp_v.vhd"
{ printf '%s\n' "$WMARK"; echo '// MARK_SRC t_wrp_wrapper'; } > "$TW/t_wrp_wrapper.v"
cp "$TW/t_wrp_wrapper.v" "$TMP/wrp_marked.v"
SRC_NAMES="$SRC_NAMES t_wrp.sv t_wrp_x.sv t_wrp_v.vhd"
LEFT_LINE="^\[WARNING\] Left out: $PW/t_wrp_wrapper\.v has the mark of the top wrapper that make ip generates, but make ip never writes a wrapper below src/hdl/private/ \(a copy, or one that make ip-private carried along\): it is not encrypted, numbered, or read for the top information; remove it\.\$"
if bash "$WS/common/scripts/make_wrapper.sh" generated "$TW/t_wrp_wrapper.v"; then
    report ok "wrapper: fixture: make_wrapper.sh generated accepts the wrapper of t_wrp"
else
    echo "the first line is not the mark of make_wrapper.sh" >"$OUT"
    report fail "wrapper: fixture: make_wrapper.sh generated accepts the wrapper of t_wrp"
fi
echo tag > "$FAKE/mode"
echo none > "$FAKE/topmode"

expect_ok "wrapper: a run on the whole IP directory with the generated wrapper" "FILE=$PW"
expect_eq "wrapper: no result of the wrapper, the numbers count the design files without it" \
    "$(printf '%s\n' u_t_wrp_001.sv u_t_wrp_002.sv)" "$(results_of "$DW")"
expect_eq "wrapper: u_t_wrp_002.sv is the result of t_wrp_x.sv" "$(src_sum "$TW/t_wrp_x.sv")" \
    "$(tag_of "$DW/u_t_wrp_002.sv")"
expect_eq "wrapper: enc_designs leaves the generated wrapper out as make encryption does (CR-23101)" "2 2" \
    "$(designs_match "$TW" "$DW")"
expect_eq "wrapper: the wrapper is not copied or encrypted (two files in the list of the tool)" "2" \
    "$(wc -l < "$FAKE/list" | tr -d ' ')"
expect_eq "wrapper: one [WARNING] line says that it was left out and is to be removed (review SR-22002)" "1|0" \
    "$(grep -c -E "$LEFT_LINE" "$LAST")|$(grep -c '^\[INFO\] Left out: ' "$LAST")"
expect_grep "wrapper: the numbers count two design files" "of the 2 design file\(s\) below $PW/" "$LAST"
expect_eq "wrapper: the wrapper is not given to the top information (two file lines, no source line of it)" "2|0" \
    "$(grep -c '^file ' "$FAKE/top_args")|$(grep -c 't_wrp_wrapper' "$FAKE/top_args")"

# A run on a part: the number of t_wrp_x.sv, and the warning of a run on
# a part counts two design files (a third numbered result is above).
cp "$DW/u_t_wrp_001.sv" "$DW/u_t_wrp_003.sv"
expect_ok "wrapper: a run on a part next to the generated wrapper" "FILE=$PW/t_wrp_x.sv"
expect_eq "wrapper: a run on a part, the number does not count the wrapper" "$(src_sum "$TW/t_wrp_x.sv")" \
    "$(tag_of "$DW/u_t_wrp_002.sv")"
expect_grep "wrapper: the warning of a run on a part counts two design files" \
    "^\[WARNING\] $RW/ holds 3 numbered result\(s\) for 2 design file\(s\), 1 numbered above 002: " "$LAST"
expect_eq "wrapper: a run on a part warns once that the wrapper was left out (review SR-22002)" "1" "$(grep -c -E "$LEFT_LINE" "$LAST")"
rm -f "$DW/u_t_wrp_003.sv"

expect_refused "wrapper: FILE naming the generated wrapper is refused before any change" \
    "^\[ERROR\] $PW/t_wrp_wrapper\.v is the top wrapper that make ip generates \(its first line is the mark of common/scripts/make_wrapper\.sh\): it is no design file of the IP and is not encrypted\. Give a design file, or the IP directory \(FILE=$PW\)\.\$" \
    "FILE=$PW/t_wrp_wrapper.v"

# VHDL: v_src/ of the IP is read in place, without the wrapper.
expect_ok "wrapper: a run on the whole VHDL directory of the IP" "FILE=src/hdl/private/vhd_src/peripheral/t_wrp"
expect_eq "wrapper: VHDL, the design files of v_src/ are read in place, the wrapper is not" "2|0" \
    "$(grep -c -E "^source $TW/t_wrp(_x)?\.sv\$" "$FAKE/top_args")|$(grep -c 't_wrp_wrapper' "$FAKE/top_args")"
expect_eq "wrapper: VHDL, one [WARNING] line says that it was left out (review SR-22002)" "1" "$(grep -c -E "$LEFT_LINE" "$LAST")"
rm -rf "$ENC/vhd_src/peripheral/t_wrp"

# The mark alone does not leave a file out: the name and the place
# decide.
cp "$TMP/wrp_marked.v" "$TW/sub/t_wrp_wrapper.v"
expect_ok "wrapper: a marked file of the wrapper's name in a subdirectory" "FILE=$PW"
expect_eq "wrapper: that file is a design file (numbered), the wrapper of the IP directory is not" \
    "$(printf '%s\n' u_t_wrp_001.v u_t_wrp_002.sv u_t_wrp_003.sv)|$(src_sum "$TW/sub/t_wrp_wrapper.v")" \
    "$(results_of "$DW")|$(tag_of "$DW/u_t_wrp_001.v")"
expect_eq "wrapper: enc_designs counts that file and leaves the wrapper out (CR-23101)" "3 3" \
    "$(designs_match "$TW" "$DW")"
rm -f "$TW/sub/t_wrp_wrapper.v"

# A file of the wrapper's name without the mark is a design file.
sed '1s|.*|// written by hand|' "$TMP/wrp_marked.v" > "$TW/t_wrp_wrapper.v"
expect_ok "wrapper: a file of the wrapper's name without the mark" "FILE=$PW"
expect_eq "wrapper: without the mark it is encrypted and numbered like any design file" \
    "$(printf '%s\n' u_t_wrp_001.sv u_t_wrp_002.v u_t_wrp_003.sv)|$(src_sum "$TW/t_wrp_wrapper.v")" \
    "$(results_of "$DW")|$(tag_of "$DW/u_t_wrp_002.v")"
expect_eq "wrapper: enc_designs counts a file of the wrapper's name without the mark (CR-23101)" "3 3" \
    "$(designs_match "$TW" "$DW")"
expect_eq "wrapper: without the mark no line says that it was left out" "0" \
    "$(grep -c -E '^\[(INFO|WARNING)\] Left out: ' "$LAST")"
expect_ok "wrapper: FILE naming a file of the wrapper's name without the mark" "FILE=$PW/t_wrp_wrapper.v"
expect_grep "wrapper: that file is encrypted under its number" "^\[OK\] $RW/u_t_wrp_002\.v\$" "$LAST"
cp "$TMP/wrp_marked.v" "$TW/t_wrp_wrapper.v"
expect_ok "wrapper: the mark back, a run on the whole IP directory" "FILE=$PW"
expect_eq "wrapper: the results are numbered without the wrapper again, the result of the wrapper removed" \
    "$(printf '%s\n' u_t_wrp_001.sv u_t_wrp_002.sv)" "$(results_of "$DW")"

# The kind import: the same.
TWI="$WS/src/hdl/import/v_src/peripheral/t_wrpi"
mkdir -p "$TWI"
echo '// MARK_SRC t_wrpi' > "$TWI/t_wrpi.v"
{ printf '%s\n' "$WMARK"; echo '// MARK_SRC t_wrpi_wrapper'; } > "$TWI/t_wrpi_wrapper.v"
SRC_NAMES="$SRC_NAMES t_wrpi.v"
expect_ok "wrapper: an imported IP with its generated wrapper" "FILE=src/hdl/import/v_src/peripheral/t_wrpi"
expect_eq "wrapper: import, only the design file is encrypted, and an [INFO] line says so (review SR-22002)" \
    "u_t_wrpi_001.v|1|0" \
    "$(results_of "$ENC/v_src/peripheral/t_wrpi")|$(grep -c '^\[INFO\] Left out: src/hdl/import/v_src/peripheral/t_wrpi/t_wrpi_wrapper\.v is the top wrapper that make ip generates (its first line is the mark): it is not encrypted, numbered, or read for the top information\.$' "$LAST")|$(grep -c '^\[WARNING\] Left out: ' "$LAST")"
echo pass > "$FAKE/mode"
rm -rf "$TW" "$TW_VHD" "$TWI" "$DW" "$ENC/v_src/peripheral/t_wrpi"

# ============================================================
# Failed runs (nothing is put into enc/, no work directory stays)
# ============================================================

# src/hdl/enc/v_src/ is empty here, so a result that a failed run
# moved would be seen. An envelope is kept for the leftover rows.
cp "$DV/u_t_enc_002.sv" "$TMP/envelope.sv"
rm -rf "$ENC/v_src"
for case in \
    "exit3:Vivado failed \(exit status 3\); nothing was put into $R/" \
    "late3:Vivado failed \(exit status 3\); nothing was put into $R/" \
    "empty:u_t_enc_002\.sv: no result \(missing or empty\)" \
    "same:u_t_enc_002\.sv: the result equals the source" \
    "plainline:u_t_enc_002\.sv: a line of the source appears in the result" \
    "header:u_t_enc_002\.sv: the result is not one protected envelope" \
    "two:u_t_enc_002\.sv: the result is not one protected envelope" \
    "tail:u_t_enc_002\.sv: the result is not one protected envelope" \
    "extrakey:u_t_enc_002\.sv: the pragma lines of the result are not those of the key file" \
    "rights:u_t_enc_002\.sv: the pragma lines of the result are not those of the key file" \
    "nokey:u_t_enc_002\.sv: the pragma lines of the result are not those of the key file" \
    "appended:u_t_enc_002\.sv: the pragma lines of the result are not those of the key file" \
    "onebad:2 file\(s\) failed the checks; nothing was put into $R/"; do
    echo "${case%%:*}" > "$FAKE/mode"
    expect_failed "failed run (${case%%:*}): message, nothing changes" "${case#*:}" "FILE=$P"
    expect_eq "failed run (${case%%:*}): no result in src/hdl/enc/, no work directory" "0 0" \
        "$(find "$ENC/v_src" -type f 2>/dev/null | wc -l | tr -d ' ') $(work_dirs)"
done

# A source line that the tool gives back without its blanks and
# its carriage return is found. sub/t_crlf.v is design file 001.
SRC_NAMES="$SRC_NAMES t_crlf.v"
printf 'module t_crlf;\r\n  wire a;\r\n  endmodule\r\n' > "$PRV/sub/t_crlf.v"
echo trimline > "$FAKE/mode"
expect_failed "failed run (source line without blanks and carriage return)" \
    'u_t_enc_001\.v: a line of the source appears in the result' "FILE=$P/sub/t_crlf.v"
echo pass > "$FAKE/mode"
expect_ok "source with carriage returns is encrypted" "FILE=$P/sub/t_crlf.v"
rm -f "$PRV/sub/t_crlf.v" "$DV/u_t_enc_001.v"

# A plain file that appears at the place of a result while the tool
# runs is not replaced, and no result is moved.
echo wrapper > "$FAKE/mode"
echo "$DV/u_t_enc_002.sv" > "$FAKE/wrap_target"
if enc "FILE=$P" >"$LAST" 2>&1; then
    cp "$LAST" "$OUT"
    report fail "written during the run: a plain file is not replaced (unexpected success)"
else
    expect_grep "written during the run: a plain file is not replaced" \
        "Not replaced, it is not an encrypted file: $R/u_t_enc_002\.sv" "$LAST"
fi
cat "$LAST" >> "$ALL_OUT"
expect_eq "written during the run: the file is kept, no result is moved, no work directory" \
    "// plain file written during the run 1 0" \
    "$(cat "$DV/u_t_enc_002.sv") $(find "$ENC/v_src" -type f | wc -l | tr -d ' ') $(work_dirs)"
rm -rf "$ENC/v_src"
echo pass > "$FAKE/mode"

# CR-20001: a run on the whole IP directory that fails keeps the
# leftovers (expect_failed compares src/hdl/enc/ too), and a leftover
# that is no envelope any more when the results are moved stops the
# run: no result is moved and nothing is removed.
mkdir -p "$DV"
cp "$TMP/envelope.sv" "$DV/u_t_enc_009.sv"
for m in exit3 onebad; do
    echo "$m" > "$FAKE/mode"
    expect_failed "failed run ($m) with a leftover in the destination: the leftover stays (S4, CR-20001)" \
        'nothing was put into src/hdl/enc/v_src/peripheral/t_enc/' "FILE=$P"
done
echo wrapper > "$FAKE/mode"
echo "$DV/u_t_enc_009.sv" > "$FAKE/wrap_target"
if enc "FILE=$P" >"$LAST" 2>&1; then
    cp "$LAST" "$OUT"
    report fail "leftover written during the run: the run stops (unexpected success)"
else
    expect_grep "leftover written during the run: the run stops before any move (S4, CR-20001)" \
        "Not removed, it is not an encrypted file: $R/u_t_enc_009\.sv" "$LAST"
fi
cat "$LAST" >> "$ALL_OUT"
expect_eq "leftover written during the run: it is kept, no result is moved, no work directory (CR-20001)" \
    "// plain file written during the run u_t_enc_009.sv 0" \
    "$(cat "$DV/u_t_enc_009.sv") $(results_of "$DV") $(work_dirs)"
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
expect_eq "signal: no result in src/hdl/enc/, no work directory" "0 0" \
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
# shellcheck disable=SC2086
expect_no_names "no name of a source design file in any output of the script (S4)" "$ALL_OUT" $SRC_NAMES
expect_eq "nothing below the src/hdl of any IP project after every run (S1)" "" "$(ip_hdl_files)"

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
        "vivado: what xsim shows of an encrypted module" \
        "vivado: u_t_enc_top.conf is written and accepted (T1, T3)" \
        "vivado: u_t_enc_top.conf, top and port (T6)" "vivado: u_t_enc_top.conf holds no source line (T4, T10)" \
        "vivado: a right hand edit survives the next run (T8)" \
        "vivado: TOP chooses, DEPS gives an encrypted IP (T2, T9)"; do
        not_tested "$name"
    done
else
    write_env 1 "$VV_ROOT" "$VV_VERSION"
    # The shared code of the refused rows defines a module of t_enc
    # again, and the top information reads the shared code in place.
    rm -rf "$ENC/v_src" "$ENC/vhd_src" "$WS/local/logs" "$WS/src/hdl/private/v_src/common"
    : > "$ALL_OUT"
    expect_ok "vivado: IP directory is encrypted" "FILE=$P"
    # T1 to T7, T10 with the tool: t_enc has the parameter W, which
    # changes the widths of d_i and q_o.
    CONF_E="$DV/u_t_enc_top.conf"
    if bash "$WS/common/scripts/enc_top.sh" check "$CONF_E" >"$OUT" 2>&1; then
        report ok "vivado: a run on the whole IP directory writes u_t_enc_top.conf, which the reader accepts (T1, T3)"
    else
        report fail "vivado: a run on the whole IP directory writes u_t_enc_top.conf, which the reader accepts (T1, T3)"
    fi
    bash "$WS/common/scripts/enc_top.sh" records "$CONF_E" > "$TMP/conf_e.txt" 2>&1
    expect_grep "vivado: u_t_enc_top.conf names the top t_enc (T2, T6)" '^top t_enc$' "$TMP/conf_e.txt"
    expect_grep "vivado: u_t_enc_top.conf holds the port d_i at the default width (T6)" \
        '^port input d_i 7 0$' "$TMP/conf_e.txt"
    expect_grep "vivado: W changes port widths, so it is fixed (T6, T7)" \
        "^param W vector 32'd8 fixed\$" "$TMP/conf_e.txt"
    expect_grep "vivado: the run asks for the hand edit of W (T7)" \
        '^\[INFO\] To pass on a fixed parameter that changes port widths: in u_t_enc_top\.conf write ' "$LAST"
    cat "$PRV/t_enc.sv" "$PRV/sub/t_enc_sub.v" "$PRV/include/t_enc_func.svh" "$PRV_VHD/t_enc_v.vhd" \
        > "$TMP/enc_src.txt"
    expect_eq "vivado: no line of a source in u_t_enc_top.conf (T4, T10)" "" \
        "$(awk '{ sub(/\r$/, ""); gsub(/^[ \t]+|[ \t]+$/, "") }
            FILENAME == ARGV[1] { if ($0 != "") s[$0] = 1; next } ($0 in s) { print }' \
            "$TMP/enc_src.txt" "$CONF_E")"
    expect_no_names "vivado: u_t_enc_top.conf names no other module and no source file (T10)" "$CONF_E" \
        t_enc_sub t_enc_v t_enc.sv MARK_SRC
    ok=1
    for f in u_t_enc_002.sv include/t_enc_func.svh u_t_enc_001.v; do
        is_envelope "$DV/$f" || ok=0
    done
    expect_eq "vivado: results are envelopes" "1" "$ok"
    expect_ok "vivado: VHDL file is encrypted" \
        "FILE=src/hdl/private/vhd_src/peripheral/t_enc/t_enc_v.vhd"
    expect_envelope "vivado: VHDL result is an envelope" "$DH/u_t_enc_001.vhd"

    # T8 end to end: a right hand edit (W open, the widths of d_i and
    # q_o as expressions of W) survives the next run on the whole IP
    # directory.
    sed -e "s/^param W vector 32'd8 fixed/param W vector 32'd8 open/" \
        -e 's/^port input d_i 7 0$/port input d_i (W-1) 0/' \
        -e 's/^port output q_o 7 0$/port output q_o (W-1) 0/' "$CONF_E" > "$TMP/conf_edit.txt"
    cp "$TMP/conf_edit.txt" "$CONF_E"
    expect_ok "vivado: the IP directory again after a hand edit of u_t_enc_top.conf (T8)" "FILE=$P"
    bash "$WS/common/scripts/enc_top.sh" records "$CONF_E" > "$TMP/conf_e2.txt" 2>&1
    expect_eq "vivado: a right hand edit survives the next run (T8)" \
        "param W vector 32'd8 open|port input d_i (W-1) 0|port output q_o (W-1) 0" \
        "$(grep -E '^(param W |port input d_i |port output q_o )' "$TMP/conf_e2.txt" | tr '\n' '|' | sed 's/|$//')"

    # T2, T9 end to end: the IP t_use has two top candidates, uses t_enc
    # (encrypted above, through DEPS, with its encrypted header) and a
    # shared module with a header (read in place); TOP chooses.
    USE="$WS/src/hdl/private/v_src/peripheral/t_use"
    mkdir -p "$USE" "$WS/src/hdl/private/v_src/common/include"
    cat > "$USE/t_use.sv" <<'EOF'
// MARK_SRC t_use
`timescale 1ns/1ps
module t_use (
    input  wire logic       clk,
    input  wire logic [7:0] a_i,
    output logic [7:0]      b_o,
    output logic            z_o
);
    t_enc u_enc (.clk(clk), .d_i(a_i), .q_o(b_o));
    c_inv u_inv (.x_i(a_i[0]), .y_o(z_o));
endmodule
EOF
    cat > "$USE/t_use_aux.sv" <<'EOF'
// MARK_SRC t_use_aux
module t_use_aux (input wire logic x_i, output logic y_o);
    assign y_o = ~x_i;
endmodule
EOF
    cat > "$WS/src/hdl/private/v_src/common/c_inv.sv" <<'EOF'
// MARK_SRC c_inv
module c_inv (input wire logic x_i, output logic y_o);
`include "c_inv_defs.svh"
    assign y_o = x_i ^ C_INV_ONE;
endmodule
EOF
    echo "localparam logic C_INV_ONE = 1'b1; // MARK_SRC c_inv_defs" \
        > "$WS/src/hdl/private/v_src/common/include/c_inv_defs.svh"
    expect_ok "vivado: TOP and DEPS on the command line" "FILE=src/hdl/private/v_src/peripheral/t_use" \
        TOP=t_use DEPS=peripheral/t_enc
    bash "$WS/common/scripts/enc_top.sh" records "$ENC/v_src/peripheral/t_use/u_t_use_top.conf" \
        > "$TMP/conf_use.txt" 2>&1
    expect_eq "vivado: TOP chooses, DEPS gives an encrypted IP (T2, T9)" \
        "top t_use|port input a_i 7 0|port output b_o 7 0|port input clk - -|port output z_o - -" \
        "$(tr '\n' '|' < "$TMP/conf_use.txt" | sed 's/|$//')"
    expect_no_names "vivado: u_t_use_top.conf names no other module (T10)" \
        "$ENC/v_src/peripheral/t_use/u_t_use_top.conf" t_use_aux t_enc c_inv MARK_SRC
    expect_no_fixed "vivado: no source text in the results" "MARK_SRC" "$ENC"
    expect_no_fixed "vivado: no module name in the results" "t_enc_sub" "$ENC"
    expect_no_fixed "vivado: no source text in the output" "MARK_SRC" "$ALL_OUT"
    expect_no_fixed "vivado: no source text in the logs" "MARK_SRC" "$WS/local/logs"
    # Every log of the runs above, and at least one (CR-20006).
    vv_logs=0
    : > "$TMP/vv_logs.txt"
    for f in "$WS"/local/logs/vivado/encrypt_*.log; do
        if [[ -f "$f" ]]; then
            cat "$f" >> "$TMP/vv_logs.txt"
            vv_logs=$((vv_logs+1))
        fi
    done
    expect_eq "vivado: the runs wrote their logs (CR-20006)" "yes" "$( ((vv_logs >= 1)) && echo yes)"
    expect_no_names "vivado: no name of a renamed source design file in any log (S4, CR-20006)" \
        "$TMP/vv_logs.txt" t_enc.sv t_enc_sub.v t_enc_v.vhd
    expect_grep "vivado: rights of the results, bitstream" \
        'control xilinx_enable_bitstream = "true"' "$DV/u_t_enc_002.sv"
    expect_no_fixed "vivado: rights of the results, simulation is not withheld" \
        "control decryption" "$ENC"
    expect_grep "vivado: rights of the results, no netlist export" \
        'control xilinx_enable_netlist_export = "false"' "$DH/u_t_enc_001.vhd"

    : > "$PRV/sub/t_empty.v"
    expect_failed "vivado: empty source file fails, nothing is replaced" \
        "Vivado failed \(exit status [0-9]+\); nothing was put into $R/" "FILE=$P"
    rm -f "$PRV/sub/t_empty.v"
    expect_eq "vivado: no work directory stays" "0" "$(work_dirs)"

    cat > "$TMP/synth.tcl" <<'EOF'
set enc [lindex $argv 0]
read_verilog -sv [file join $enc u_t_enc_002.sv]
read_verilog [file join $enc u_t_enc_001.v]
synth_design -top t_enc -part xc7z020clg484-1 -mode out_of_context \
    -include_dirs [file join $enc include]
puts "SYNTH_ENC: ports=[llength [get_ports]]"
EOF
    if (cd "$TMP" && RTL_VIVADO_LOG_DIR="$TMP/synth_logs" "$WS/common/scripts/run_vivado.sh" \
        -mode batch -notrace -source "$TMP/synth.tcl" -tclargs "$DV") >"$OUT" 2>&1; then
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
        vv_tool xvlog -sv -i "$DV/include" "$DV/u_t_enc_002.sv" \
            "$DV/u_t_enc_001.v" tb.sv &&
        vv_tool xvhdl "$DH/u_t_enc_001.vhd" &&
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
