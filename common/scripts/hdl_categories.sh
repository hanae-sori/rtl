#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace HDL Category List Reader
# ============================================================
# Reads common/scripts/hdl_categories.conf, the only list of the
# categories of the workspace src/hdl (common/rules/DESIGN_RULES.md,
# Source Tree), and prints its names, one per line, in file order.
# The only reader of the list: used by create_project.sh (make ip),
# check_hdl_tree.sh (make check-hdl-tree) and common/make/ip.mk
# (make lint).
# Usage: hdl_categories.sh   (no arguments)
#
# The text from the first # of a line to its end is a comment: it is
# dropped with the spaces and tabs before it. Blank lines (empty, or
# spaces and tabs only, also after a comment was dropped) are
# skipped. The whole file, comments included, holds only printable
# ASCII characters, tabs, and line feeds, and no line of more than
# 1000 characters. The list
# is refused when it is missing, unreadable, a symbolic link, or not
# a regular file, when it holds no name, or when a non-blank line is
# not a name of the characters a-z 0-9 _ (a carriage return
# included) or is a reserved name (RESERVED). A refused list prints
# nothing on stdout, one [ERROR] line on stderr, and exits 1. The
# messages name the file and the line number, never the content of
# a line. The list was named hdl_categories.txt before: while that
# file exists beside the list, the list is refused.
# Compatible with macOS Bash 3.2.

LIST_NAME="common/scripts/hdl_categories.conf"
# Names of the source tree, the kinds (also listed in
# create_project.sh, check_hdl_tree.sh, common/make/ip.mk), and the
# reserved IP names: never a category.
RESERVED=" common private import ai src hdl v_src vhd_src include enc instance rtl_common "
BLANK=$' \t'

fail() { echo "[ERROR] $*" >&2; exit 1; }

[[ $# -eq 0 ]] || fail "Usage: hdl_categories.sh (no arguments)"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" ||
    fail "Cannot resolve the script directory."
FILE="$SCRIPT_DIR/hdl_categories.conf"
FORMER="$SCRIPT_DIR/hdl_categories.txt"

if [[ -e "$FORMER" || -L "$FORMER" ]]; then
    fail "A former list file exists: ${LIST_NAME%.conf}.txt: move its names to $LIST_NAME and remove it."
fi

if [[ -L "$FILE" ]]; then
    fail "The category list is a symbolic link: $LIST_NAME"
fi
[[ -f "$FILE" ]] ||
    fail "The category list is missing or not a regular file: $LIST_NAME"
[[ -r "$FILE" ]] ||
    fail "Cannot read the category list: $LIST_NAME"
# A comment may hold any text, so the whole file is limited to what
# every viewer shows as it is: a carriage return or an escape
# sequence in a comment could hide a name from a person, or show
# one that is not read.
other="$(LC_ALL=C tr -d '\t\n -~' < "$FILE" | wc -c)" ||
    fail "Cannot read the category list: $LIST_NAME"
(( other == 0 )) ||
    fail "The category list holds a byte other than printable ASCII, a tab, or a line feed: $LIST_NAME"

NAMES=()
n=0
while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    # The expansions below take time that grows with the square of
    # the line length.
    if (( ${#line} > 1000 )); then
        fail "Line $n of $LIST_NAME is longer than 1000 characters."
    fi
    if [[ "$line" == *"#"* ]]; then
        # The comment goes, then the run of blanks before it (what
        # follows the last other character).
        line="${line%%#*}"
        line="${line%"${line##*[!$BLANK]}"}"
    fi
    if [[ -z "${line//[$BLANK]/}" ]]; then
        continue
    fi
    case "$line" in
        *[!abcdefghijklmnopqrstuvwxyz0123456789_]*)
            fail "Line $n of $LIST_NAME is not a category name (a-z, 0-9, _ only)." ;;
    esac
    case "$RESERVED" in
        *" $line "*)
            fail "Line $n of $LIST_NAME holds a reserved name (not a category)." ;;
    esac
    NAMES+=("$line")
done < "$FILE"

[[ -n "${NAMES[@]+set}" ]] ||
    fail "The category list holds no name: $LIST_NAME"

printf '%s\n' "${NAMES[@]}"
