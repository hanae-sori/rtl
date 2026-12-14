#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace HDL Encryption (IEEE 1735, Vivado)
# ============================================================
# Usage: run_encrypt.sh   (no arguments)
# Called by the workspace Makefile (make encryption), which passes
# the input as an environment variable, never as shell text:
#   ENC_ARG_FILE   A design file, or the directory of an IP or a
#                  directory in it, below
#                  src/hdl/<kind>/<lang>/<category>/<ip_name>/ of the
#                  workspace; kind private or import. A relative
#                  path is taken from the workspace root. Empty: the
#                  script asks for the path (one line from stdin).
#                  Shared code (src/hdl/private/<lang>/common/ and
#                  src/hdl/<kind>/<lang>/<category>/common/) is
#                  refused: its encryption is NOT IMPLEMENTED.
#
# Encrypts the HDL files (.v .sv .vh .svh in v_src/, .vhd .vhdl in
# vhd_src/; the extension in any letter case) with the encrypt
# command of Vivado (common/tcl/encrypt_hdl.tcl) and puts the
# results, under their names, into the IP project:
#   ip_projects/<kind>/<category>/<ip_name>/src/hdl/enc/<lang>/
# with the path that the file has below the directory of the IP.
#
# The sources are never changed: encrypt overwrites its input, so
# it runs on copies in a work directory below src/hdl/<kind>/
# (outside the language directories), which is removed when the
# script ends. A source that holds a NUL byte or a protect pragma
# is refused (a pragma in the input would be a directive for the
# tool). A result is moved to enc/ only after these checks, and
# only when every file of the run passed them:
#   - Vivado ended with exit status 0;
#   - the result is a regular file, not empty, and differs from
#     the copy before encryption;
#   - it is one protected envelope: its first line is
#     begin_protected, its last line end_protected, each once, and
#     every line is a protect pragma or encoded data;
#   - its pragma lines are those of the key file of the run (one
#     key, the rights), with the lines that the tool adds;
#   - no non-blank line of the source appears in it (compared
#     without the blanks at both ends and a carriage return).
# A file in enc/ is replaced only when it is itself such an
# envelope (a wrapper written by hand is never replaced). Files of
# enc/ whose source no longer exists are not removed.
# The script prints the names of files and verdicts, never a line
# of a source and never the output of the tool (it names the log).
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"

# Names are never expanded as patterns.
set -f
shopt -u nocasematch

# The checks compare bytes; the tool keeps the locale of the caller.
if [[ -n "${LC_ALL+set}" ]]; then
    TOOL_LOCALE=("LC_ALL=$LC_ALL")
else
    TOOL_LOCALE=(-u LC_ALL)
fi
export LC_ALL=C

die() {
    echo "[ERROR] $*" >&2
    exit 1
}

[[ $# -eq 0 ]] || die "Usage: run 'make encryption [FILE=<path>]' at the workspace root."

# ============================================================
# Input path
# ============================================================

INPUT="${ENC_ARG_FILE:-}"
if [[ -z "$INPUT" ]]; then
    echo "Design file or IP directory to encrypt, below"
    echo "src/hdl/private/ or src/hdl/import/ (<lang>/<category>/<ip_name>/...):"
    # At a terminal the line is edited and completed from the
    # workspace root.
    if [[ -t 0 ]]; then
        cd "$RTL_ROOT"
        IFS= read -e -r INPUT || true
    else
        IFS= read -r INPUT || true
    fi
    INPUT="${INPUT%"${INPUT##*[![:space:]]}"}"
fi
[[ -n "$INPUT" ]] || die "No path given."
[[ "$INPUT" == /* ]] || INPUT="$RTL_ROOT/$INPUT"
while [[ "$INPUT" == */ && "$INPUT" != / ]]; do
    INPUT="${INPUT%/}"
done
# The path itself is no link. A link on the way to it is followed:
# the physical path decides.
[[ ! -L "$INPUT" ]] || die "The path is a symbolic link."

if [[ -d "$INPUT" ]]; then
    REAL="$(cd -P -- "$INPUT" 2>/dev/null && pwd -P)" || die "Cannot enter the directory."
    IS_DIR=1
elif [[ -f "$INPUT" ]]; then
    REAL="$(cd -P -- "$(dirname -- "$INPUT")" 2>/dev/null && pwd -P)" ||
        die "Cannot enter the directory of the file."
    REAL="$REAL/$(basename -- "$INPUT")"
    IS_DIR=0
else
    die "No such file or directory (a relative path is taken from the workspace root)."
fi

# <kind>/<lang>/<category>/<ip_name>[/<rest>] of the physical path.
REL="${REAL#"$RTL_ROOT"/src/hdl/}"
[[ "$REL" != "$REAL" ]] ||
    die "Not below the workspace src/hdl/ (physical path)."
IFS=/ read -r KIND LANG_DIR CATEGORY IP_NAME REST <<< "$REL"
REST="${REST:-}"
case "$KIND" in
    private|import) ;;
    ai) die "Sources of the kind ai are uploaded as they are and are not encrypted." ;;
    *)  die "Not below src/hdl/private/ or src/hdl/import/." ;;
esac
case "$LANG_DIR" in
    v_src)
        EXTENSIONS=" v sv vh svh "; OTHER_EXTENSIONS=" vhd vhdl "
        PREFIX='`pragma protect'; KEY_NAME=key.v ;;
    vhd_src)
        EXTENSIONS=" vhd vhdl "; OTHER_EXTENSIONS=" v sv vh svh "
        PREFIX='`protect'; KEY_NAME=key.vhd ;;
    *) die "Not below a language directory (v_src/ or vhd_src/) of src/hdl/$KIND/." ;;
esac
if [[ "$CATEGORY" == common ]]; then
    die "Shared code (src/hdl/$KIND/$LANG_DIR/common/) belongs to no IP project: its encryption is NOT IMPLEMENTED."
fi
if [[ "${IP_NAME:-}" == common ]]; then
    die "Shared code of a category (src/hdl/$KIND/$LANG_DIR/$CATEGORY/common/) belongs to no IP: its encryption is NOT IMPLEMENTED."
fi
[[ -n "${IP_NAME:-}" ]] ||
    die "Give a file or a directory of one IP (src/hdl/$KIND/$LANG_DIR/<category>/<ip_name>/...)."
if [[ "$IS_DIR" == 0 && -z "$REST" ]]; then
    die "Give a file or a directory of one IP (src/hdl/$KIND/$LANG_DIR/<category>/<ip_name>/...)."
fi
NAME_PATTERN='^[A-Za-z0-9_][A-Za-z0-9_.-]*$'
[[ "$IP_NAME" =~ $NAME_PATTERN ]] || die "IP name with other characters than A-Z a-z 0-9 _ . -"

CATEGORIES="$("$SCRIPT_DIR/hdl_categories.sh")" ||
    die "The category list is refused (see above); nothing was encrypted."
found=0
while IFS= read -r line; do
    if [[ "$line" == "$CATEGORY" ]]; then found=1; fi
done <<< "$CATEGORIES"
[[ "$found" == 1 ]] || die "Not a category of common/scripts/hdl_categories.conf: $CATEGORY"

IP_DIR="$RTL_ROOT/src/hdl/$KIND/$LANG_DIR/$CATEGORY/$IP_NAME"

# ============================================================
# IP project and the place of the results
# ============================================================

PROJECT_REL="ip_projects/$KIND/$CATEGORY/$IP_NAME"
PROJECT_DIR="$RTL_ROOT/$PROJECT_REL"
if [[ ! -d "$PROJECT_DIR" || ! -f "$PROJECT_DIR/Makefile" ||
    "$(cd -P -- "$PROJECT_DIR" && pwd -P)" != "$PROJECT_DIR" ]]; then
    die "No IP project $PROJECT_REL (physical path, with a Makefile): create it with make ip."
fi
ENC_REL="$PROJECT_REL/src/hdl/enc/$LANG_DIR"

# plain_below <root> <relative directory>: every existing directory
# from <root> down to the relative one is a directory, not a link.
plain_below() {
    local path="$1" rest="$2" part
    while [[ -n "$rest" ]]; do
        part="${rest%%/*}"
        if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
        path="$path/$part"
        if [[ -L "$path" ]]; then return 1; fi
        if [[ -e "$path" && ! -d "$path" ]]; then return 1; fi
    done
    return 0
}

BEGIN_LINE='^`(pragma[[:space:]]+)?protect[[:space:]]+begin_protected[[:space:]]*$'
END_LINE='^`(pragma[[:space:]]+)?protect[[:space:]]+end_protected[[:space:]]*$'
PRAGMA_START='^`(pragma[[:space:]]+)?protect[[:space:]]'
# A protect pragma anywhere in a line of a source, in any letter
# case, also in the comment form (// pragma protect).
SOURCE_PRAGMA='`(pragma[[:space:]]+)?protect([[:space:]]|$)|pragma[[:space:]]+protect([[:space:]]|$)'

# has_nul <file>
has_nul() {
    ! tr -d '\000' < "$1" | cmp -s - "$1"
}

# is_envelope <file>: one protected envelope and nothing else.
is_envelope() {
    local file="$1" first last
    [[ -f "$file" && ! -L "$file" && -s "$file" ]] || return 1
    if has_nul "$file"; then return 1; fi
    first="$(awk 'NF { print; exit }' "$file")" || return 1
    last="$(awk 'NF { line = $0 } END { print line }' "$file")" || return 1
    [[ "$first" =~ $BEGIN_LINE && "$last" =~ $END_LINE ]] || return 1
    [[ "$(grep -a -c -E "$BEGIN_LINE" "$file")" == 1 ]] || return 1
    [[ "$(grep -a -c -E "$END_LINE" "$file")" == 1 ]] || return 1
    if grep -a -q -v -E -e '^[[:space:]]*$' -e "$PRAGMA_START" \
        -e '^[A-Za-z0-9+/=]+$' "$file"; then
        return 1
    fi
    return 0
}

# pragmas <file>: its protect pragma lines without the values that
# the tool sets (agent version, digest, data method, encoding). Only
# a value of the expected form that ends the line is left out.
pragmas() {
    { grep -a -E "$PRAGMA_START" "$1" || true; } | sed -E \
        -e 's/[[:space:]]+$//' \
        -e 's/(encrypt_agent_info[[:space:]]*=)[[:space:]]*"[^"]*"$/\1/' \
        -e 's,(end_toolblock)[[:space:]]*=[[:space:]]*"[A-Za-z0-9+/=]*"$,\1,' \
        -e 's/(data_method[[:space:]]*=)[[:space:]]*"[A-Za-z0-9-]+"$/\1/' \
        -e 's/(encoding[[:space:]]*=)[[:space:]]*\([^()]*\)$/\1/'
}

# header_ok <result> <key file>: the pragma lines of the result are
# begin_protected, the lines of the key file (the key as a key
# block), the data lines of the tool, and end_protected, in this
# order and nothing else.
header_ok() {
    local expected actual
    [[ -f "$2" && ! -L "$2" && -s "$2" ]] || return 1
    expected="$(
        printf '%s begin_protected\n' "$PREFIX"
        pragmas "$2" | sed -E -e 's/key_public_key$/key_block/'
        printf '%s data_method =\n%s encoding =\n%s data_block\n%s end_protected\n' \
            "$PREFIX" "$PREFIX" "$PREFIX" "$PREFIX"
    )" || return 1
    actual="$(pragmas "$1")" || return 1
    [[ "$actual" == "$expected" ]]
}

# source_line_in <source> <result>: exit status 3 when a non-blank
# line of the source is a line of the result (both without the
# blanks at their ends and a carriage return), 0 when none is.
source_line_in() {
    awk '
        { sub(/\r$/, ""); gsub(/^[ \t]+|[ \t]+$/, "") }
        FILENAME == ARGV[1] { if ($0 != "") src[$0] = 1; next }
        ($0 in src) { found = 1; exit }
        END { exit found ? 3 : 0 }
    ' "$1" "$2"
}

# check_target <path below the IP directory>: the place of its
# result is free, or holds an encrypted file that may be replaced.
check_target() {
    local rel="$1" dir="" target
    [[ "$rel" != */* ]] || dir="/${rel%/*}"
    plain_below "$PROJECT_DIR" "src/hdl/enc/$LANG_DIR$dir" ||
        die "Symbolic link or file on the way to $ENC_REL$dir/"
    target="$RTL_ROOT/$ENC_REL/$rel"
    if [[ -e "$target" || -L "$target" ]] && ! is_envelope "$target"; then
        die "Not replaced, it is not an encrypted file: $ENC_REL/$rel"
    fi
}

# No copy is made on a machine that cannot encrypt.
source "$SCRIPT_DIR/load_env.sh"
rtl_load_env
if [[ "${ENABLE_VIVADO:-0}" != 1 || -z "${VIVADO_VERSION:-}" ]]; then
    die "Vivado is disabled on this machine (local/env.sh)."
fi

# ============================================================
# Work directory
# ============================================================

WORK="$(mktemp -d "$RTL_ROOT/src/hdl/$KIND/enc_work.XXXXXX")" ||
    die "Cannot create the work directory below src/hdl/$KIND/."
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' HUP INT TERM
mkdir "$WORK/plain" "$WORK/enc"

# ============================================================
# Files
# ============================================================

FILE_PATTERN='^[A-Za-z0-9_][A-Za-z0-9_./-]*$'
FILES=()
skipped=0
# add_file <path below the IP directory>
add_file() {
    local rel="$1" ext=""
    if [[ "${rel##*/}" == *.* ]]; then
        ext="$(printf '%s' "${rel##*.}" | tr 'A-Z' 'a-z')"
    fi
    [[ "$ext" =~ ^[a-z]+$ ]] || ext=""
    if [[ -n "$ext" && "$EXTENSIONS" == *" $ext "* ]]; then
        if [[ ! "$rel" =~ $FILE_PATTERN || "$rel" == *//* || "/$rel/" == */../* ]]; then
            die "HDL file name with other characters than A-Z a-z 0-9 _ . - below the IP directory."
        fi
        FILES+=("$rel")
    elif [[ -n "$ext" && "$OTHER_EXTENSIONS" == *" $ext "* ]]; then
        die "HDL file in the wrong language directory (see make check-hdl-tree): $rel"
    elif [[ "${rel##*/}" != .* ]]; then
        # Not counted: names that start with a dot (.gitkeep).
        skipped=$((skipped+1))
    fi
}

if [[ "$IS_DIR" == 1 ]]; then
    find "$REAL" -type l > "$WORK/links.txt" 2>/dev/null ||
        die "Cannot read every directory below the path."
    [[ ! -s "$WORK/links.txt" ]] || die "Symbolic link below the directory."
    find "$REAL" -type f > "$WORK/found.txt" 2>/dev/null ||
        die "Cannot read every directory below the path."
    sort "$WORK/found.txt" > "$WORK/sorted.txt"
    while IFS= read -r path; do
        [[ "$path" == "$IP_DIR"/* ]] || die "Unexpected name below the directory."
        add_file "${path#"$IP_DIR"/}"
    done < "$WORK/sorted.txt"
else
    add_file "$REST"
    [[ "$skipped" == 0 ]] || die "Not an HDL file of $LANG_DIR/ (${EXTENSIONS# }): $REST"
fi
[[ ${#FILES[@]} -gt 0 ]] || die "No HDL file of $LANG_DIR/ (${EXTENSIONS# }) found."

for rel in "${FILES[@]}"; do
    check_target "$rel"
done

# ============================================================
# Copies
# ============================================================

LIST="$WORK/list.txt"
: > "$LIST"
for rel in "${FILES[@]}"; do
    src_dir="$IP_DIR"
    if [[ "$rel" == */* ]]; then
        src_dir="$IP_DIR/${rel%/*}"
        mkdir -p "$WORK/plain/${rel%/*}" "$WORK/enc/${rel%/*}"
    fi
    if [[ "$(cd -P -- "$src_dir" 2>/dev/null && pwd -P)" != "$src_dir" ||
        ! -f "$IP_DIR/$rel" || -L "$IP_DIR/$rel" ]]; then
        die "Symbolic link, or not a file any more: $rel"
    fi
    cp -- "$IP_DIR/$rel" "$WORK/plain/$rel" 2>/dev/null || die "Cannot read the source: $rel"
    cp -- "$WORK/plain/$rel" "$WORK/enc/$rel"
    if has_nul "$WORK/plain/$rel"; then
        die "Not a text file (it holds a NUL byte): $rel"
    fi
    status=0
    grep -a -q -i -E "$SOURCE_PRAGMA" "$WORK/plain/$rel" || status=$?
    case "$status" in
        0) die "The file holds protect pragmas and is not encrypted (already encrypted, or prepared for another flow): $rel" ;;
        1) ;;
        *) die "Cannot read the copy of: $rel" ;;
    esac
    printf '%s\n' "$WORK/enc/$rel" >> "$LIST"
done

# ============================================================
# Vivado
# ============================================================

LOG_DIR="${RTL_VIVADO_LOG_DIR:-$RTL_ROOT/local/logs/vivado}"
LOG="$LOG_DIR/encrypt_$(date +%Y%m%d_%H%M%S)_$$"
mkdir -p "$LOG_DIR"
LOG_NOTE="Log (it may name files of the design): $LOG.log"

echo "[INFO] Encrypting ${#FILES[@]} file(s) of src/hdl/$KIND/$LANG_DIR/$CATEGORY/$IP_NAME with Vivado $VIVADO_VERSION"
status=0
env "${TOOL_LOCALE[@]}" "$SCRIPT_DIR/run_vivado.sh" -mode batch -notrace \
    -log "$LOG.log" -journal "$LOG.jou" \
    -source "$RTL_ROOT/common/tcl/encrypt_hdl.tcl" \
    -tclargs "$LANG_DIR" "$LIST" "$WORK" >"$WORK/tool.out" 2>&1 || status=$?
if [[ "$status" != 0 ]]; then
    grep -a -E '^\[ERROR\] ' "$WORK/tool.out" >&2 || true
    die "Vivado failed (exit status $status); nothing was put into enc/. $LOG_NOTE"
fi

# ============================================================
# Checks: every file, before any result is moved
# ============================================================

bad=0
refuse() {
    echo "[ERROR] $1: $2" >&2
    bad=$((bad+1))
}
for rel in "${FILES[@]}"; do
    plain="$WORK/plain/$rel"
    result="$WORK/enc/$rel"
    if [[ ! -f "$result" || -L "$result" || ! -s "$result" ]]; then
        refuse "$rel" "no result (missing or empty)"
        continue
    fi
    if cmp -s "$plain" "$result"; then
        refuse "$rel" "the result equals the source"
        continue
    fi
    if ! is_envelope "$result"; then
        refuse "$rel" "the result is not one protected envelope"
        continue
    fi
    if ! header_ok "$result" "$WORK/$KEY_NAME"; then
        refuse "$rel" "the pragma lines of the result are not those of the key file (key, rights)"
        continue
    fi
    status=0
    source_line_in "$plain" "$result" || status=$?
    case "$status" in
        0) ;;
        3) refuse "$rel" "a line of the source appears in the result" ;;
        *) refuse "$rel" "the lines of the source could not be compared" ;;
    esac
done
[[ "$bad" == 0 ]] ||
    die "$bad file(s) failed the checks; nothing was put into enc/. $LOG_NOTE"

# ============================================================
# Move the results
# ============================================================

# The places are checked again: the run of the tool took time.
for rel in "${FILES[@]}"; do
    check_target "$rel"
done
moved=0
partly() {
    if [[ "$moved" == 0 ]]; then
        die "Cannot write $ENC_REL/$1; no result was put into enc/."
    fi
    die "Cannot write $ENC_REL/$1: $moved of ${#FILES[@]} file(s) were moved before, so enc/ is partly updated. Run the target again."
}
for rel in "${FILES[@]}"; do
    target="$RTL_ROOT/$ENC_REL/$rel"
    mkdir -p "$(dirname -- "$target")" 2>/dev/null || partly "$rel"
    if [[ -d "$target" || -L "$target" ]]; then partly "$rel"; fi
    mv -f -- "$WORK/enc/$rel" "$target" 2>/dev/null || partly "$rel"
    moved=$((moved+1))
    echo "[OK] $ENC_REL/$rel"
done
if [[ "$skipped" != 0 ]]; then
    echo "[INFO] $skipped file(s) without an HDL extension of $LANG_DIR/ were not encrypted."
fi
echo "[INFO] ${#FILES[@]} file(s) encrypted into $ENC_REL/ (the sources are unchanged)."
