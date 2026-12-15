#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace HDL Encryption (IEEE 1735, Vivado)
# ============================================================
# Usage: run_encrypt.sh   (no arguments)
# Called by the workspace Makefile (make encryption), which passes
# the input as environment variables, never as shell text:
#   ENC_ARG_FILE   A design file, or the directory of an IP or a
#                  directory in it, below
#                  src/hdl/<kind>/<lang>/<category>/<ip_name>/ of the
#                  workspace; kind private or import. A relative
#                  path is taken from the workspace root. Empty: the
#                  script asks for the path (one line from stdin).
#                  Shared code (src/hdl/private/<lang>/common/ and
#                  src/hdl/<kind>/<lang>/<category>/common/) is
#                  refused: its encryption is NOT IMPLEMENTED.
#   ENC_ARG_NAME   The name of the results (NAME of make). Empty: the
#                  name of the IP directory. A letter, then letters,
#                  digits, _; no reserved name of the tree (common,
#                  private, import, ai, src, hdl, v_src, vhd_src,
#                  include, enc, instance, rtl_common) in any letter
#                  case. An IP directory name that does not fit is
#                  refused with a message that asks for NAME=<name>.
#
# Encrypts the HDL files (.v .sv .vh .svh in v_src/, .vhd .vhdl in
# vhd_src/; the extension in any letter case) with the encrypt
# command of Vivado (common/tcl/encrypt_hdl.tcl) and puts the
# results into the shared place of encrypted files
#   src/hdl/enc/<lang>/<category>/<name>/
# below the workspace root that common/scripts/private_root.sh names
# (the main checkout, also when the script runs in a linked
# worktree; the script stops when it refuses). No IP project is
# needed, and nothing is written below ip_projects/. Names:
#   - a design file (.v .sv in v_src/, .vhd .vhdl in vhd_src/)
#     becomes u_<name>_<NNN>.<ext> (the extension in lower case)
#     directly in that directory. NNN (001 to 999) is the position
#     of its path in the byte-order sort (LC_ALL=C) of the paths of
#     all design files below the language directory of the IP, at
#     any depth, also when the run covers one file or a
#     subdirectory; each language directory counts for itself. The
#     numbers shift when a design file is added or removed. More
#     than 999 design files are refused.
#   - a header (.vh .svh) keeps its name and its path below the IP
#     directory.
# A run on one file or a subdirectory replaces only its own results;
# when the destination holds a file of the same number with another
# design extension, it stops before any change and asks for a run on
# the whole IP directory; when the destination holds more numbered
# results than the IP has design files, or a result numbered above
# that count, it warns and goes on. A run
# on the IP directory itself also removes the files
# u_<name>_<NNN>.<design extension> directly in the destination
# that are not its results, after every check below
# passed and only when each of them is a protected envelope; one
# that is not stops the run before any change. Headers whose source
# no longer exists are not removed.
#
# The sources are never changed: encrypt overwrites its input, so
# it runs on copies, under the names of the results, in a work
# directory below src/hdl/<kind>/ of the workspace that holds the
# source (outside the language directories), which is removed when
# the script ends. A source that holds a NUL byte or a protect
# pragma is refused (a pragma in the input would be a directive for
# the tool). A result is moved only after these checks, and only
# when every file of the run passed them:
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
# A file at the place of a result is replaced only when it is itself
# such an envelope (a file written by hand is never replaced). No
# symbolic link is followed: none below the IP directory, and every
# existing entry from the root down to the place of a result is a
# directory, not a link (the destination's physical path is checked
# too).
# The script prints names of results and verdicts. Once the list of
# files is built it never names a source design file (the messages
# of the checks that build the list keep the names they print, each
# byte outside printable ASCII shown as ?);
# it never prints a line of a source or the output of the tool (it
# names the log).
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

# shown <text>: the text with every byte outside printable ASCII as
# ?, for path parts in messages (names come from the file system).
shown() {
    printf '%s' "$1" | tr -c ' -~' '?'
}

[[ $# -eq 0 ]] || die "Usage: run 'make encryption [FILE=<path>] [NAME=<name>]' at the workspace root."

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
        DESIGN_EXTENSIONS=" v sv "; DESIGN_ALT='v|sv'
        PREFIX='`pragma protect'; KEY_NAME=key.v ;;
    vhd_src)
        EXTENSIONS=" vhd vhdl "; OTHER_EXTENSIONS=" v sv vh svh "
        DESIGN_EXTENSIONS=" vhd vhdl "; DESIGN_ALT='vhd|vhdl'
        PREFIX='`protect'; KEY_NAME=key.vhd ;;
    *) die "Not below a language directory (v_src/ or vhd_src/) of src/hdl/$KIND/." ;;
esac
if [[ "$CATEGORY" == common ]]; then
    die "Shared code (src/hdl/$KIND/$LANG_DIR/common/) belongs to no IP project: its encryption is NOT IMPLEMENTED."
fi
if [[ "${IP_NAME:-}" == common ]]; then
    die "Shared code of a category (src/hdl/$KIND/$LANG_DIR/$(shown "$CATEGORY")/common/) belongs to no IP: its encryption is NOT IMPLEMENTED."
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
[[ "$found" == 1 ]] || die "Not a category of common/scripts/hdl_categories.conf: $(shown "$CATEGORY")"

IP_DIR="$RTL_ROOT/src/hdl/$KIND/$LANG_DIR/$CATEGORY/$IP_NAME"
SRC_REL="src/hdl/$KIND/$LANG_DIR/$CATEGORY/$IP_NAME"
# A run on the IP directory itself (it also removes leftovers).
WHOLE=0
if [[ "$IS_DIR" == 1 && -z "$REST" ]]; then WHOLE=1; fi

# ============================================================
# Name and place of the results
# ============================================================

# name_ok <name>: a letter, then letters, digits, _, and no reserved
# name of the tree in any letter case (check_hdl_tree.sh applies
# the same rule to src/hdl/enc/).
RESERVED=" common private import ai src hdl v_src vhd_src include enc instance rtl_common "
RESULT_NAME_RULE='^[A-Za-z][A-Za-z0-9_]*$'
name_ok() {
    [[ "$1" =~ $RESULT_NAME_RULE ]] || return 1
    [[ "$RESERVED" != *" $(printf '%s' "$1" | tr 'A-Z' 'a-z') "* ]]
}
ENC_NAME="${ENC_ARG_NAME:-}"
if [[ -n "$ENC_NAME" ]]; then
    name_ok "$ENC_NAME" ||
        die "NAME must be a letter, then letters, digits, _, and no reserved name of the tree (common private import ai src hdl v_src vhd_src include enc instance rtl_common, in any letter case)."
else
    ENC_NAME="$IP_NAME"
    name_ok "$ENC_NAME" ||
        die "The IP directory name $IP_NAME cannot name the results (a letter, then letters, digits, _; no reserved name of the tree): give NAME=<name> on the make command line."
fi

ENC_ROOT="$("$SCRIPT_DIR/private_root.sh")" ||
    die "Cannot tell the workspace root that holds src/hdl/enc/ (see above); nothing was encrypted."
ENC_REL="src/hdl/enc/$LANG_DIR/$CATEGORY/$ENC_NAME"
DEST="$ENC_ROOT/$ENC_REL"
LEFTOVER_RULE="^u_${ENC_NAME}_[0-9][0-9][0-9]\\.($DESIGN_ALT)\$"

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

# check_target <result>: no link and no file on the way from the root
# to the place of the result, the destination is the expected
# physical directory, and the place is free or holds an encrypted
# file that may be replaced.
check_target() {
    local rel="$1" dir="" target
    [[ "$rel" != */* ]] || dir="/${rel%/*}"
    plain_below "$ENC_ROOT" "$ENC_REL$dir" ||
        die "Symbolic link or file on the way to $ENC_REL$dir/"
    if [[ -d "$DEST" && "$(cd -P -- "$DEST" 2>/dev/null && pwd -P)" != "$DEST" ]]; then
        die "The destination is not the directory $DEST (physical path)."
    fi
    target="$DEST/$rel"
    if [[ -e "$target" || -L "$target" ]] && ! is_envelope "$target"; then
        die "Not replaced, it is not an encrypted file: $ENC_REL/$rel"
    fi
}

# check_number <result>: in a run on a part of the IP, no file of the
# same number with another design extension lies in the destination.
check_number() {
    local base="${1%.*}" ext="${1##*.}" other
    for other in $DESIGN_EXTENSIONS; do
        [[ "$other" != "$ext" ]] || continue
        if [[ -e "$DEST/$base.$other" || -L "$DEST/$base.$other" ]]; then
            die "$ENC_REL/$base.$other has the number of $1 with another extension: run make encryption on the whole IP directory (FILE=$SRC_REL)."
        fi
    done
}

# find_leftovers: in a run on the whole IP directory, LEFTOVERS lists
# the files u_<name>_<NNN>.<design extension> directly in the
# destination that are not results of the run; each must be a
# protected envelope.
LEFTOVERS=()
find_leftovers() {
    local path base
    LEFTOVERS=()
    [[ "$WHOLE" == 1 && -d "$DEST" ]] || return 0
    find "$DEST" -mindepth 1 -maxdepth 1 > "$WORK/dest.txt" 2>/dev/null ||
        die "Cannot read the destination $ENC_REL/."
    sort "$WORK/dest.txt" > "$WORK/dest_sorted.txt"
    while IFS= read -r path; do
        base="${path#"$DEST"/}"
        [[ "$base" != "$path" && "$base" != */* ]] || continue
        [[ "$base" =~ $LEFTOVER_RULE ]] || continue
        [[ "$RESULT_SET" != *" $base "* ]] || continue
        is_envelope "$path" ||
            die "Not removed, it is not an encrypted file: $ENC_REL/$base (a run on the whole IP directory removes the results that no design file has any more)"
        LEFTOVERS+=("$base")
    done < "$WORK/dest_sorted.txt"
}

# is_design <path below the IP directory>: a design file of the
# language directory (not a header).
is_design() {
    case "$LANG_DIR/$1" in
        v_src/*.[vV]|v_src/*.[sS][vV]) return 0 ;;
        vhd_src/*.[vV][hH][dD]|vhd_src/*.[vV][hH][dD][lL]) return 0 ;;
    esac
    return 1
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
        die "HDL file in the wrong language directory (see make check-hdl-tree): $(shown "$rel")"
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
    [[ "$skipped" == 0 ]] || die "Not an HDL file of $LANG_DIR/ (${EXTENSIONS# }): $(shown "$REST")"
fi
[[ ${#FILES[@]} -gt 0 ]] || die "No HDL file of $LANG_DIR/ (${EXTENSIONS# }) found."

# The numbers count every design file of the IP's language
# directory, also when the run covers a part of it, so the whole
# directory is read (names only) whatever the path of the run.
find "$IP_DIR" -type l > "$WORK/ip_links.txt" 2>/dev/null ||
    die "Cannot read every directory of the IP directory (the numbers count all its design files)."
[[ ! -s "$WORK/ip_links.txt" ]] ||
    die "Symbolic link below the IP directory (the numbers count all its design files)."
find "$IP_DIR" -type f > "$WORK/ip_found.txt" 2>/dev/null ||
    die "Cannot read every directory of the IP directory (the numbers count all its design files)."
LC_ALL=C sort "$WORK/ip_found.txt" > "$WORK/ip_sorted.txt"
DESIGN=()
while IFS= read -r path; do
    [[ "$path" == "$IP_DIR"/* ]] || die "Unexpected name below the directory."
    rel="${path#"$IP_DIR"/}"
    if is_design "$rel"; then
        if [[ ! "$rel" =~ $FILE_PATTERN || "$rel" == *//* || "/$rel/" == */../* ]]; then
            die "HDL file name with other characters than A-Z a-z 0-9 _ . - below the IP directory."
        fi
        DESIGN+=("$rel")
    fi
done < "$WORK/ip_sorted.txt"
[[ ${#DESIGN[@]} -le 999 ]] ||
    die "More than 999 design files below $SRC_REL/: the names of the results hold three digits (u_<name>_<NNN>)."

# RESULTS: the name of the result of each file of FILES, at the same
# index. Both lists are sorted in byte order and the design files of
# FILES are a part of DESIGN, so one pass finds each number.
RESULTS=()
RESULT_SET=" "
designs=0
j=0
for rel in "${FILES[@]}"; do
    if is_design "$rel"; then
        while [[ $j -lt ${#DESIGN[@]} && "${DESIGN[$j]}" != "$rel" ]]; do
            j=$((j+1))
        done
        [[ $j -lt ${#DESIGN[@]} ]] ||
            die "The design files of the IP changed while they were listed; nothing was encrypted."
        j=$((j+1))
        ext="$(printf '%s' "${rel##*.}" | tr 'A-Z' 'a-z')"
        result="$(printf 'u_%s_%03d.%s' "$ENC_NAME" "$j" "$ext")"
        RESULT_SET="$RESULT_SET$result "
        designs=$((designs+1))
    else
        result="$rel"
    fi
    RESULTS+=("$result")
done
echo "[INFO] Design files become u_${ENC_NAME}_<NNN>.<ext>: NNN is the position of the file in the sorted order (LC_ALL=C) of the ${#DESIGN[@]} design file(s) below $SRC_REL/, so it shifts when a design file is added or removed; headers keep their names."

for result in "${RESULTS[@]}"; do
    check_target "$result"
    if [[ "$WHOLE" != 1 && "$RESULT_SET" == *" $result "* ]]; then
        check_number "$result"
    fi
done
find_leftovers

# A run on a part cannot tell an old number from a new one. More
# numbered results in the destination than design files of the IP,
# or a result numbered above that count, means that some are not
# results of the present numbering of this IP (left from an earlier
# one, or another IP has the name): a warning, the run goes on.
# Regular files directly in the destination only; a line that is not
# a whole path (a name with a line feed) is skipped, as in
# find_leftovers.
if [[ "$WHOLE" != 1 && -d "$DEST" ]] &&
    find "$DEST" -mindepth 1 -maxdepth 1 -type f > "$WORK/dest_part.txt" 2>/dev/null; then
    numbered=0
    above=0
    while IFS= read -r path; do
        entry="${path#"$DEST"/}"
        [[ "$entry" != "$path" && "$entry" != */* ]] || continue
        if [[ "$entry" =~ $LEFTOVER_RULE ]]; then
            numbered=$((numbered+1))
            entry="${entry#"u_${ENC_NAME}_"}"
            if [[ $((10#${entry%%.*})) -gt ${#DESIGN[@]} ]]; then
                above=$((above+1))
            fi
        fi
    done < "$WORK/dest_part.txt"
    if [[ $numbered -gt ${#DESIGN[@]} || $above -gt 0 ]]; then
        echo "[WARNING] $ENC_REL/ holds $numbered numbered result(s) for ${#DESIGN[@]} design file(s), $above numbered above $(printf '%03d' "${#DESIGN[@]}"): some are not results of the present numbering of this IP (a design file was removed, or another IP has the name $ENC_NAME). When a design file was removed, a run on the whole IP directory (FILE=$SRC_REL) renumbers and removes them; when another IP has the name $ENC_NAME, give that IP or this one another NAME instead (a run on the whole IP directory would remove the results of the other IP)."
    fi
fi

# ============================================================
# Copies
# ============================================================

LIST="$WORK/list.txt"
: > "$LIST"
i=0
for rel in "${FILES[@]}"; do
    result="${RESULTS[$i]}"
    i=$((i+1))
    src_dir="$IP_DIR"
    [[ "$rel" != */* ]] || src_dir="$IP_DIR/${rel%/*}"
    if [[ "$result" == */* ]]; then
        mkdir -p "$WORK/plain/${result%/*}" "$WORK/enc/${result%/*}"
    fi
    if [[ "$(cd -P -- "$src_dir" 2>/dev/null && pwd -P)" != "$src_dir" ||
        ! -f "$IP_DIR/$rel" || -L "$IP_DIR/$rel" ]]; then
        die "Symbolic link, or not a file any more: $result"
    fi
    cp -- "$IP_DIR/$rel" "$WORK/plain/$result" 2>/dev/null || die "Cannot read the source of: $result"
    cp -- "$WORK/plain/$result" "$WORK/enc/$result"
    if has_nul "$WORK/plain/$result"; then
        die "Not a text file (it holds a NUL byte): $result"
    fi
    status=0
    grep -a -q -i -E "$SOURCE_PRAGMA" "$WORK/plain/$result" || status=$?
    case "$status" in
        0) die "The file holds protect pragmas and is not encrypted (already encrypted, or prepared for another flow): $result" ;;
        1) ;;
        *) die "Cannot read the copy of: $result" ;;
    esac
    printf '%s\n' "$WORK/enc/$result" >> "$LIST"
done

# ============================================================
# Vivado
# ============================================================

LOG_DIR="${RTL_VIVADO_LOG_DIR:-$RTL_ROOT/local/logs/vivado}"
LOG="$LOG_DIR/encrypt_$(date +%Y%m%d_%H%M%S)_$$"
mkdir -p "$LOG_DIR"
LOG_NOTE="Log (it may name files of the design): $LOG.log"

echo "[INFO] Encrypting ${#FILES[@]} file(s) of $SRC_REL with Vivado $VIVADO_VERSION"
status=0
env "${TOOL_LOCALE[@]}" "$SCRIPT_DIR/run_vivado.sh" -mode batch -notrace \
    -log "$LOG.log" -journal "$LOG.jou" \
    -source "$RTL_ROOT/common/tcl/encrypt_hdl.tcl" \
    -tclargs "$LANG_DIR" "$LIST" "$WORK" >"$WORK/tool.out" 2>&1 || status=$?
if [[ "$status" != 0 ]]; then
    grep -a -E '^\[ERROR\] ' "$WORK/tool.out" >&2 || true
    die "Vivado failed (exit status $status); nothing was put into $ENC_REL/. $LOG_NOTE"
fi

# ============================================================
# Checks: every file, before any result is moved
# ============================================================

bad=0
refuse() {
    echo "[ERROR] $1: $2" >&2
    bad=$((bad+1))
}
for result in "${RESULTS[@]}"; do
    plain="$WORK/plain/$result"
    encrypted="$WORK/enc/$result"
    if [[ ! -f "$encrypted" || -L "$encrypted" || ! -s "$encrypted" ]]; then
        refuse "$result" "no result (missing or empty)"
        continue
    fi
    if cmp -s "$plain" "$encrypted"; then
        refuse "$result" "the result equals the source"
        continue
    fi
    if ! is_envelope "$encrypted"; then
        refuse "$result" "the result is not one protected envelope"
        continue
    fi
    if ! header_ok "$encrypted" "$WORK/$KEY_NAME"; then
        refuse "$result" "the pragma lines of the result are not those of the key file (key, rights)"
        continue
    fi
    status=0
    source_line_in "$plain" "$encrypted" || status=$?
    case "$status" in
        0) ;;
        3) refuse "$result" "a line of the source appears in the result" ;;
        *) refuse "$result" "the lines of the source could not be compared" ;;
    esac
done
[[ "$bad" == 0 ]] ||
    die "$bad file(s) failed the checks; nothing was put into $ENC_REL/. $LOG_NOTE"

# ============================================================
# Move the results, then remove the leftovers
# ============================================================

# The places are checked again: the run of the tool took time.
for result in "${RESULTS[@]}"; do
    check_target "$result"
    if [[ "$WHOLE" != 1 && "$RESULT_SET" == *" $result "* ]]; then
        check_number "$result"
    fi
done
find_leftovers
moved=0
partly() {
    if [[ "$moved" == 0 ]]; then
        die "Cannot write $ENC_REL/$1; no result was put into $ENC_REL/."
    fi
    die "Cannot write $ENC_REL/$1: $moved of ${#FILES[@]} file(s) were moved before, so $ENC_REL/ is partly updated. Run the target again."
}
for result in "${RESULTS[@]}"; do
    target="$DEST/$result"
    dir="$(dirname -- "$target")"
    mkdir -p -- "$dir" 2>/dev/null || partly "$result"
    if [[ "$(cd -P -- "$dir" 2>/dev/null && pwd -P)" != "$dir" ]]; then partly "$result"; fi
    if [[ -d "$target" || -L "$target" ]]; then partly "$result"; fi
    mv -f -- "$WORK/enc/$result" "$target" 2>/dev/null || partly "$result"
    moved=$((moved+1))
    echo "[OK] $ENC_REL/$result"
done
removed=0
for base in ${LEFTOVERS[@]+"${LEFTOVERS[@]}"}; do
    rm -f -- "$DEST/$base" 2>/dev/null ||
        die "Cannot remove $ENC_REL/$base; every result of the run was moved, and $removed of ${#LEFTOVERS[@]} leftover file(s) were removed before."
    removed=$((removed+1))
    echo "[OK] Removed $ENC_REL/$base (not a result of this run)"
done
if [[ "$skipped" != 0 ]]; then
    echo "[INFO] $skipped file(s) without an HDL extension of $LANG_DIR/ were not encrypted."
fi
echo "[INFO] ${#FILES[@]} file(s) encrypted into $ENC_REL/ ($designs design file(s) under numbers, $((${#FILES[@]} - designs)) header(s) under their names); the sources are unchanged."
if [[ "$removed" != 0 ]]; then
    echo "[INFO] $removed leftover file(s) removed from $ENC_REL/."
fi
if [[ "$ENC_ROOT" != "$RTL_ROOT" ]]; then
    echo "[INFO] Destination (main checkout): $DEST/"
else
    echo "[INFO] Destination: $DEST/"
fi
