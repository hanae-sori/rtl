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
#   ENC_ARG_TOP    The top module for the top information below (TOP
#                  of make): a letter or _, then letters, digits, _.
#                  Empty: the choice of the tool among the design
#                  files of the run.
#   ENC_ARG_DEPS   Encrypted IPs that the elaboration of the top needs
#                  (DEPS of make): "<category>/<name> ...", each the
#                  results of an earlier run in
#                  src/hdl/enc/{v_src,vhd_src}/<category>/<name>/
#                  below the root that private_root.sh names. Every
#                  numbered result there must be a protected envelope,
#                  with no link on the way or below; else the run
#                  stops before any change.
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
# The top wrapper that make ip generates (<ip_name>_wrapper.v directly
# in the v_src/ directory of the IP, whose first line is the mark that
# common/scripts/make_wrapper.sh generated accepts) is left out with
# one [INFO] line, for the kind private with one [WARNING] line (make
# ip never writes one there: remove it): it is not copied, encrypted,
# numbered, counted for the warning of a run on a part, or given to
# the top information. A FILE that names it is refused. A file of that
# name without the mark is a design file like any other.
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
#
# Top information: a run on the whole IP directory also writes
# u_<name>_top.conf into the destination: the top module, its
# parameters, and its ports, as records that
# common/scripts/enc_top.sh reads (it is their only reader). After
# every check of the results passed and before the first move,
# common/tcl/hdl_top_info.tcl elaborates the plain copies of the work
# directory with Vivado, with the other language directory of the IP,
# the shared code (src/hdl/private/{v_src,vhd_src}/common/ and
# src/hdl/<kind>/{v_src,vhd_src}/<category>/common/), and the results
# of DEPS, read in place; the elaboration takes the first part of the
# installation. The file is moved with the results only when the reader
# accepts it and no non-blank line of a copy appears in it. When the
# tool writes no file or fails, the results are moved all the same,
# one [WARNING] says why (and asks for TOP= or DEPS= where that
# helps), an earlier file stays and is named as possibly stale, and
# the exit status is 0. A file of that name in the destination is
# replaced only when the reader accepts it; anything else there stops
# a run on the whole IP directory before any change. The script
# passes on only the [INFO] and [WARNING] lines of the tool (names of
# the top, its parameters, and its ports), each byte outside printable
# ASCII as ?; the Vivado log of the elaboration names modules and
# files of the design and stays with the other logs. A run on a part
# does not read the top and leaves the file as it is.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
# The rules of the names of encrypted results (enc_name_ok,
# enc_entry_check, enc_result_ok).
source "$SCRIPT_DIR/enc_names.sh"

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

[[ $# -eq 0 ]] || die "Usage: run 'make encryption [FILE=<path>] [NAME=<name>] [TOP=<module>] [DEPS=\"<category>/<name> ...\"]' at the workspace root."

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
        DESIGN_EXTENSIONS=" v sv "
        PREFIX='`pragma protect'; KEY_NAME=key.v ;;
    vhd_src)
        EXTENSIONS=" vhd vhdl "; OTHER_EXTENSIONS=" v sv vh svh "
        DESIGN_EXTENSIONS=" vhd vhdl "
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

# The top wrapper that make ip generates: <ip_name>_wrapper.v directly
# in the v_src/ directory of the IP whose first line is the mark that
# common/scripts/make_wrapper.sh generated accepts. It is no design file
# of the IP: it is not copied, encrypted, numbered, counted, or given to
# the top information. A file of that name without the mark is a design
# file like any other.
WRAPPER_NAME="${IP_NAME}_wrapper.v"
WRAPPER_REL="src/hdl/$KIND/v_src/$CATEGORY/$IP_NAME/$WRAPPER_NAME"
WRAPPER_PATH="$RTL_ROOT/$WRAPPER_REL"
WRAPPER_LEFT=0
if [[ -f "$WRAPPER_PATH" && ! -L "$WRAPPER_PATH" ]] &&
    bash "$SCRIPT_DIR/make_wrapper.sh" generated "$WRAPPER_PATH" >/dev/null 2>&1; then
    WRAPPER_LEFT=1
fi
if [[ "$WRAPPER_LEFT" == 1 && "$IS_DIR" == 0 && "$LANG_DIR" == v_src && "$REST" == "$WRAPPER_NAME" ]]; then
    die "$WRAPPER_REL is the top wrapper that make ip generates (its first line is the mark of common/scripts/make_wrapper.sh): it is no design file of the IP and is not encrypted. Give a design file, or the IP directory (FILE=$SRC_REL)."
fi
# is_wrapper <path below the IP directory>: the generated wrapper.
is_wrapper() {
    [[ "$WRAPPER_LEFT" == 1 && "$LANG_DIR" == v_src && "$1" == "$WRAPPER_NAME" ]]
}

# ============================================================
# Name and place of the results
# ============================================================

# enc_name_ok (enc_names.sh): a letter, then letters, digits, _, and
# no reserved name of the tree in any letter case (check_hdl_tree.sh
# applies the same rule to src/hdl/enc/).
ENC_NAME="${ENC_ARG_NAME:-}"
if [[ -n "$ENC_NAME" ]]; then
    enc_name_ok "$ENC_NAME" ||
        die "NAME must be a letter, then letters, digits, _, and no reserved name of the tree (common private import ai src hdl v_src vhd_src include enc instance rtl_common, in any letter case)."
else
    ENC_NAME="$IP_NAME"
    enc_name_ok "$ENC_NAME" ||
        die "The IP directory name $IP_NAME cannot name the results (a letter, then letters, digits, _; no reserved name of the tree): give NAME=<name> on the make command line."
fi

ENC_ROOT="$("$SCRIPT_DIR/private_root.sh")" ||
    die "Cannot tell the workspace root that holds src/hdl/enc/ (see above); nothing was encrypted."
ENC_REL="src/hdl/enc/$LANG_DIR/$CATEGORY/$ENC_NAME"
DEST="$ENC_ROOT/$ENC_REL"

# The top information and its inputs: TOP is one line of the argument
# file of the tool, so only a name passes; each DEPS entry is a
# category of the list and a name of the rule of NAME.
CONF_NAME="u_${ENC_NAME}_top.conf"
CONF="$DEST/$CONF_NAME"
CHECKER="$SCRIPT_DIR/enc_top.sh"
TOP_NAME="${ENC_ARG_TOP:-}"
TOP_RULE='^[A-Za-z_][A-Za-z0-9_]*$'
if [[ -n "$TOP_NAME" && ! "$TOP_NAME" =~ $TOP_RULE ]]; then
    die "TOP must be a module name: a letter or _, then letters, digits, _."
fi
DEPS_LIST=()
for entry in ${ENC_ARG_DEPS:-}; do
    dep_cat="${entry%%/*}"
    dep_name="${entry#*/}"
    status=0
    enc_entry_check "$entry" "$CATEGORIES" || status=$?
    case "$status" in
        0) ;;
        2) die "DEPS: not a category of common/scripts/hdl_categories.conf: $(shown "$entry")" ;;
        3) die "DEPS: the name must be a letter, then letters, digits, _, and no reserved name of the tree: $(shown "$entry")" ;;
        *) die "DEPS takes entries <category>/<name>, separated by spaces: $(shown "$entry")" ;;
    esac
    for seen in ${DEPS_LIST[@]+"${DEPS_LIST[@]}"}; do
        [[ "$seen" != "$entry" ]] || die "DEPS names $entry twice."
    done
    if [[ "$dep_cat" == "$CATEGORY" && "$dep_name" == "$ENC_NAME" ]]; then
        die "DEPS names the results of this IP itself: $entry"
    fi
    DEPS_LIST+=("$entry")
done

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
# protected envelope. The names are read whole (find -print0), so a
# name with a line feed is no numbered name; the numbered names, which
# hold no line feed, are then taken in sorted order.
LEFTOVERS=()
find_leftovers() {
    local path base
    LEFTOVERS=()
    [[ "$WHOLE" == 1 && -d "$DEST" ]] || return 0
    find "$DEST" -mindepth 1 -maxdepth 1 -print0 > "$WORK/dest.txt" 2>/dev/null ||
        die "Cannot read the destination $ENC_REL/."
    : > "$WORK/dest_names.txt"
    while IFS= read -r -d '' path; do
        base="${path#"$DEST"/}"
        [[ "$base" != "$path" && "$base" != */* ]] || continue
        enc_result_ok "$base" "$ENC_NAME" "$LANG_DIR" || continue
        [[ "$RESULT_SET" != *" $base "* ]] || continue
        printf '%s\n' "$base" >> "$WORK/dest_names.txt"
    done < "$WORK/dest.txt"
    sort "$WORK/dest_names.txt" > "$WORK/dest_sorted.txt"
    while IFS= read -r base; do
        is_envelope "$DEST/$base" ||
            die "Not removed, it is not an encrypted file: $ENC_REL/$base (a run on the whole IP directory removes the results that no design file has any more)"
        LEFTOVERS+=("$base")
    done < "$WORK/dest_sorted.txt"
}

# check_conf: in a run on the whole IP directory, a file at the place
# of u_<name>_top.conf is replaced only when the reader accepts it (its
# message is not shown: the file may hold anything).
check_conf() {
    [[ "$WHOLE" == 1 ]] || return 0
    if [[ -e "$CONF" || -L "$CONF" ]] && ! bash "$CHECKER" check "$CONF" >/dev/null 2>&1; then
        die "Not replaced, it is not a top information file that common/scripts/enc_top.sh accepts: $ENC_REL/$CONF_NAME (run common/scripts/enc_top.sh check on it to see why; correct it or move it away)"
    fi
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

# ============================================================
# Top information: inputs and the run of the tool
# ============================================================

# check_deps: in a run on the whole IP directory, DEP_FILES lists the
# numbered results u_<name>_<NNN>.<design extension> directly in
# src/hdl/enc/{v_src,vhd_src}/<category>/<name>/ of each entry of DEPS
# (below the root that private_root.sh names), and DEP_INCS the
# directories there that hold headers (.vh .svh, which the encrypted
# files may include). Each of these files is a regular file and a
# protected envelope, no link lies on the way or below, and an entry
# has a numbered result; else the run stops before any change.
DEP_FILES=()
DEP_INCS=()
check_deps() {
    local entry lang rel dir path base numbered
    DEP_FILES=()
    DEP_INCS=()
    [[ "$WHOLE" == 1 ]] || return 0
    for entry in ${DEPS_LIST[@]+"${DEPS_LIST[@]}"}; do
        numbered=0
        for lang in v_src vhd_src; do
            rel="src/hdl/enc/$lang/$entry"
            dir="$ENC_ROOT/$rel"
            plain_below "$ENC_ROOT" "$rel" ||
                die "DEPS $entry: symbolic link or file on the way to $rel/"
            [[ -d "$dir" ]] || continue
            find "$dir" -type l > "$WORK/dep_links.txt" 2>/dev/null ||
                die "DEPS $entry: cannot read every directory below $rel/."
            [[ ! -s "$WORK/dep_links.txt" ]] || die "DEPS $entry: symbolic link below $rel/"
            find "$dir" -type f -print0 > "$WORK/dep_found.txt" 2>/dev/null ||
                die "DEPS $entry: cannot read every directory below $rel/."
            : > "$WORK/dep_files.txt"
            : > "$WORK/dep_incs.txt"
            while IFS= read -r -d '' path; do
                base="${path#"$dir"/}"
                if enc_result_ok "$base" "${entry#*/}" "$lang"; then
                    is_envelope "$path" || die "DEPS $entry: not an encrypted file: $rel/$base"
                    printf '%s\n' "$path" >> "$WORK/dep_files.txt"
                elif [[ "$lang" == v_src && ( "$base" == *.[vV][hH] || "$base" == *.[sS][vV][hH] ) ]]; then
                    if [[ ! "$base" =~ $FILE_PATTERN || "$base" == *//* || "/$base/" == */../* ]]; then
                        die "DEPS $entry: header name with other characters than A-Z a-z 0-9 _ . - below $rel/"
                    fi
                    is_envelope "$path" || die "DEPS $entry: not an encrypted file: $rel/$base"
                    printf '%s\n' "$(dirname -- "$path")" >> "$WORK/dep_incs.txt"
                fi
            done < "$WORK/dep_found.txt"
            sort "$WORK/dep_files.txt" > "$WORK/dep_sorted.txt"
            while IFS= read -r path; do
                DEP_FILES+=("$path")
                numbered=$((numbered+1))
            done < "$WORK/dep_sorted.txt"
            sort -u "$WORK/dep_incs.txt" > "$WORK/dep_sorted.txt"
            while IFS= read -r path; do
                DEP_INCS+=("$path")
            done < "$WORK/dep_sorted.txt"
        done
        [[ "$numbered" -gt 0 ]] ||
            die "DEPS $entry: no encrypted design file u_${entry#*/}_<NNN>.<ext> in src/hdl/enc/v_src/$entry/ or src/hdl/enc/vhd_src/$entry/ (run make encryption on the whole directory of that IP first)."
    done
}

# add_inc <directory>: adds it to INC_DIRS once.
SRC_FILES=()
INC_DIRS=()
add_inc() {
    local d
    for d in ${INC_DIRS[@]+"${INC_DIRS[@]}"}; do
        [[ "$d" != "$1" ]] || return 0
    done
    INC_DIRS+=("$1")
}

# read_place <root> <relative directory>: adds the design files (.v
# .sv .vhd .vhdl) below the directory to SRC_FILES and the directories
# that hold headers (.vh .svh) to INC_DIRS; the tool reads them in
# place. A directory with a link on the way or below, or with an HDL
# file name of other characters, is left out with an [INFO] line (it
# never stops the run).
read_place() {
    local root="$1" rel="$2" dir="$1/$2" path name
    [[ -e "$dir" || -L "$dir" ]] || return 0
    if ! plain_below "$root" "$rel" || [[ ! -d "$dir" ]] ||
        ! find "$dir" -type l > "$WORK/place_links.txt" 2>/dev/null ||
        [[ -s "$WORK/place_links.txt" ]] ||
        ! find "$dir" -type f -print0 > "$WORK/place_found.txt" 2>/dev/null; then
        echo "[INFO] Not read for $CONF_NAME (a symbolic link, or a directory that cannot be read): $(shown "$rel")/"
        return 0
    fi
    : > "$WORK/place_files.txt"
    : > "$WORK/place_incs.txt"
    while IFS= read -r -d '' path; do
        name="${path#"$dir"/}"
        case "$name" in
            *.[vV]|*.[sS][vV]|*.[vV][hH][dD]|*.[vV][hH][dD][lL]|*.[vV][hH]|*.[sS][vV][hH]) ;;
            *) continue ;;
        esac
        # The generated wrapper in v_src/ of a VHDL run.
        if [[ "$WRAPPER_LEFT" == 1 && "$path" == "$WRAPPER_PATH" ]]; then
            continue
        fi
        if [[ ! "$name" =~ $FILE_PATTERN || "$name" == *//* || "/$name/" == */../* ]]; then
            echo "[INFO] Not read for $CONF_NAME (an HDL file name with other characters than A-Z a-z 0-9 _ . -): $(shown "$rel")/"
            return 0
        fi
        case "$name" in
            *.[vV][hH]|*.[sS][vV][hH]) printf '%s\n' "$(dirname -- "$path")" >> "$WORK/place_incs.txt" ;;
            *) printf '%s\n' "$path" >> "$WORK/place_files.txt" ;;
        esac
    done < "$WORK/place_found.txt"
    sort "$WORK/place_files.txt" > "$WORK/place_sorted.txt"
    while IFS= read -r path; do
        SRC_FILES+=("$path")
    done < "$WORK/place_sorted.txt"
    sort -u "$WORK/place_incs.txt" > "$WORK/place_sorted.txt"
    while IFS= read -r path; do
        add_inc "$path"
    done < "$WORK/place_sorted.txt"
}

# conf_clean <file>: no non-blank line of a plain copy of the run, or
# of a design file that the tool read in place (SRC_FILES), is a line
# of the file.
conf_clean() {
    local result path
    for result in "${RESULTS[@]}"; do
        source_line_in "$WORK/plain/$result" "$1" || return 1
    done
    for path in ${SRC_FILES[@]+"${SRC_FILES[@]}"}; do
        source_line_in "$path" "$1" || return 1
    done
}

# top_info: runs common/tcl/hdl_top_info.tcl on the plain copies of
# the work directory. TOP_STATE becomes written when the file that it
# wrote ($WORK/top/u_<name>_top.conf) passed the reader and the check
# for source lines; else TOP_WHY holds the reason. The [INFO] and
# [WARNING] lines of the tool are printed, each byte outside printable
# ASCII as ?. It never stops the run.
TOP_STATE=""
TOP_WHY=""
TOP_LOG=""
top_info() {
    local dir="$WORK/top" args="$WORK/top/args.txt" other result inc path status=0 last=""
    if [[ "$designs" == 0 ]]; then
        TOP_WHY="the run has no design file"
        return 0
    fi
    mkdir "$dir" "$dir/tool"
    if [[ "$LANG_DIR" == v_src ]]; then other=vhd_src; else other=v_src; fi
    SRC_FILES=()
    INC_DIRS=()
    # In the order of the include paths of DESIGN_RULES.md (Shared RTL
    # Sources): the shared code, that of the category, then the IP.
    read_place "$ENC_ROOT" "src/hdl/private/v_src/common"
    read_place "$ENC_ROOT" "src/hdl/private/vhd_src/common"
    read_place "$RTL_ROOT" "src/hdl/$KIND/v_src/$CATEGORY/common"
    read_place "$RTL_ROOT" "src/hdl/$KIND/vhd_src/$CATEGORY/common"
    read_place "$RTL_ROOT" "src/hdl/$KIND/$other/$CATEGORY/$IP_NAME"
    for result in "${RESULTS[@]}"; do
        if [[ "$RESULT_SET" != *" $result "* ]]; then
            inc="$WORK/plain"
            [[ "$result" != */* ]] || inc="$WORK/plain/${result%/*}"
            add_inc "$inc"
        fi
    done
    for inc in ${DEP_INCS[@]+"${DEP_INCS[@]}"}; do
        add_inc "$inc"
    done
    {
        printf 'lang %s\n' "$LANG_DIR"
        for result in "${RESULTS[@]}"; do
            if [[ "$RESULT_SET" == *" $result "* ]]; then
                printf 'file %s\n' "$WORK/plain/$result"
            fi
        done
        for path in ${SRC_FILES[@]+"${SRC_FILES[@]}"}; do
            printf 'source %s\n' "$path"
        done
        for path in ${DEP_FILES[@]+"${DEP_FILES[@]}"}; do
            printf 'dep %s\n' "$path"
        done
        for inc in ${INC_DIRS[@]+"${INC_DIRS[@]}"}; do
            printf 'incdir %s\n' "$inc"
        done
        if [[ -n "$TOP_NAME" ]]; then printf 'top %s\n' "$TOP_NAME"; fi
        if [[ -f "$CONF" ]]; then printf 'old %s\n' "$CONF"; fi
        printf 'out %s\n' "$dir/$CONF_NAME"
        printf 'label %s\n' "$CONF_NAME"
        printf 'work %s\n' "$dir/tool"
        printf 'messages %s\n' "$dir/messages.txt"
    } > "$args"

    TOP_LOG="$LOG_DIR/top_info_$(date +%Y%m%d_%H%M%S)_$$"
    echo "[INFO] Reading the top of $SRC_REL for $CONF_NAME with Vivado $VIVADO_VERSION (elaborated on the first part of the installation)"
    # The temporary files of Vivado stay in the work directory, which
    # is removed at the end.
    (cd "$dir/tool" && exec env "${TOOL_LOCALE[@]}" "$SCRIPT_DIR/run_vivado.sh" -mode batch -notrace \
        -log "$TOP_LOG.log" -journal "$TOP_LOG.jou" -tempDir "$dir/tool/tmp" \
        -source "$RTL_ROOT/common/tcl/hdl_top_info.tcl" \
        -tclargs "$args") >"$dir/tool.out" 2>&1 || status=$?
    if [[ -f "$dir/messages.txt" && ! -L "$dir/messages.txt" ]]; then
        { grep -a -E '^\[(INFO|WARNING)\] ' "$dir/messages.txt" || true; } | tr -c ' -~\n' '?'
        last="$({ grep -a -E '^\[RESULT\] ' "$dir/messages.txt" || true; } | tail -n 1 | tr -c ' -~\n' '?')"
    fi
    case "$status:$last" in
        "0:[RESULT] written")
            path="$dir/$CONF_NAME"
            if [[ -f "$path" && ! -L "$path" ]] && bash "$CHECKER" check "$path" >/dev/null 2>&1 &&
                conf_clean "$path"; then
                TOP_STATE=written
            else
                TOP_WHY="the file that the tool wrote failed the checks (the reader, or a line of a source in it)"
            fi ;;
        "2:[RESULT] not_written: "*)
            TOP_WHY="${last#"[RESULT] not_written: "}" ;;
        *"[RESULT] error: "*)
            TOP_WHY="the tool failed (exit status $status: ${last#"[RESULT] error: "})" ;;
        *)
            TOP_WHY="the tool failed (exit status $status)" ;;
    esac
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
        if is_wrapper "${path#"$IP_DIR"/}"; then
            continue
        fi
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
    if is_wrapper "$rel"; then
        continue
    fi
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
if [[ "$WRAPPER_LEFT" == 1 && ( "$LANG_DIR" == v_src || "$WHOLE" == 1 ) ]]; then
    if [[ "$KIND" == private ]]; then
        # make ip writes the wrapper of a private IP into its project,
        # never here: this one is a copy or a leftover of make ip-private.
        echo "[WARNING] Left out: $WRAPPER_REL has the mark of the top wrapper that make ip generates, but make ip never writes a wrapper below src/hdl/private/ (a copy, or one that make ip-private carried along): it is not encrypted, numbered, or read for the top information; remove it."
    else
        echo "[INFO] Left out: $WRAPPER_REL is the top wrapper that make ip generates (its first line is the mark): it is not encrypted, numbered, or read for the top information."
    fi
fi

for result in "${RESULTS[@]}"; do
    check_target "$result"
    if [[ "$WHOLE" != 1 && "$RESULT_SET" == *" $result "* ]]; then
        check_number "$result"
    fi
done
find_leftovers
check_conf
check_deps

# A run on a part cannot tell an old number from a new one. More
# numbered results in the destination than design files of the IP,
# or a result numbered above that count, means that some are not
# results of the present numbering of this IP (left from an earlier
# one, or another IP has the name): a warning, the run goes on.
# Regular files directly in the destination only; the names are read
# whole (find -print0), so a name with a line feed is no numbered
# name, as in find_leftovers.
if [[ "$WHOLE" != 1 && -d "$DEST" ]] &&
    find "$DEST" -mindepth 1 -maxdepth 1 -type f -print0 > "$WORK/dest_part.txt" 2>/dev/null; then
    numbered=0
    above=0
    while IFS= read -r -d '' path; do
        entry="${path#"$DEST"/}"
        [[ "$entry" != "$path" && "$entry" != */* ]] || continue
        if enc_result_ok "$entry" "$ENC_NAME" "$LANG_DIR"; then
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
    -log "$LOG.log" -journal "$LOG.jou" -tempDir "$WORK/tmp" \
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
# Top information (a run on the whole IP directory)
# ============================================================

# The tool reads the plain copies in $WORK/plain/, the copies that the
# checks above compared with the results: the encryption ran on the
# copies in $WORK/enc/ only, so these are still the plain sources.
if [[ "$WHOLE" == 1 ]]; then
    top_info
fi
# DEPS are checked again after the tool read them: a file there that
# fails the checks now drops the top information, never the results.
if [[ "$TOP_STATE" == written ]]; then
    set +e
    ( set -e; check_deps ) >/dev/null 2>&1
    status=$?
    set -e
    if [[ "$status" != 0 ]]; then
        TOP_STATE=""
        TOP_WHY="a file of DEPS failed its checks after the tool had read it (a run of make encryption with the same DEPS names it)"
    fi
fi

# ============================================================
# Move the results, then remove the leftovers
# ============================================================

# The places are checked again: the runs of the tools took time.
for result in "${RESULTS[@]}"; do
    check_target "$result"
    if [[ "$WHOLE" != 1 && "$RESULT_SET" == *" $result "* ]]; then
        check_number "$result"
    fi
done
find_leftovers
check_conf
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
# The top information follows the results; a file that cannot be
# moved leaves the results as they are (a warning below).
if [[ "$TOP_STATE" == written ]]; then
    if [[ -d "$CONF" || -L "$CONF" ]] ||
        ! mv -f -- "$WORK/top/$CONF_NAME" "$CONF" 2>/dev/null; then
        TOP_STATE=""
        TOP_WHY="it could not be moved into $ENC_REL/"
    else
        echo "[OK] $ENC_REL/$CONF_NAME"
    fi
fi
removed=0
for base in ${LEFTOVERS[@]+"${LEFTOVERS[@]}"}; do
    rm -f -- "$DEST/$base" 2>/dev/null ||
        die "Cannot remove $ENC_REL/$base; every result of the run was moved, and $removed of ${#LEFTOVERS[@]} leftover file(s) were removed before."
    removed=$((removed+1))
    echo "[OK] Removed $ENC_REL/$base (not a result of this run)"
done
if [[ "$WHOLE" == 1 && "$TOP_STATE" != written ]]; then
    stale=""
    if [[ -e "$CONF" || -L "$CONF" ]]; then
        stale=" $ENC_REL/$CONF_NAME of an earlier run is left as it is and may be stale."
    fi
    log_note=""
    if [[ -n "$TOP_LOG" ]]; then
        log_note=" Log of the elaboration (it can name modules and files of the design and of the shared code read in place): $TOP_LOG.log"
    fi
    echo "[WARNING] $CONF_NAME was not written: $TOP_WHY. The encrypted results are written all the same.$stale$log_note"
fi
if [[ "$skipped" != 0 ]]; then
    echo "[INFO] $skipped file(s) without an HDL extension of $LANG_DIR/ were not encrypted."
fi
echo "[INFO] ${#FILES[@]} file(s) encrypted into $ENC_REL/ ($designs design file(s) under numbers, $((${#FILES[@]} - designs)) header(s) under their names); the sources are unchanged."
if [[ "$removed" != 0 ]]; then
    echo "[INFO] $removed leftover file(s) removed from $ENC_REL/."
fi
if [[ "$WHOLE" != 1 ]]; then
    if [[ -e "$CONF" || -L "$CONF" ]]; then
        echo "[INFO] A run on a part does not read the top: $ENC_REL/$CONF_NAME is left as it is."
    else
        echo "[INFO] A run on a part does not read the top: $ENC_REL/$CONF_NAME does not exist yet; a run on the whole IP directory (FILE=$SRC_REL) writes it."
    fi
    if [[ -n "$TOP_NAME" || -n "${DEPS_LIST[0]+set}" ]]; then
        echo "[INFO] TOP and DEPS are used by a run on the whole IP directory only."
    fi
fi
if [[ "$ENC_ROOT" != "$RTL_ROOT" ]]; then
    echo "[INFO] Destination (main checkout): $DEST/"
else
    echo "[INFO] Destination: $DEST/"
fi
