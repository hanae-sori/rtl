#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace HDL Category List Reader
# ============================================================
# Reads common/scripts/hdl_categories.txt, the only list of the
# categories of the workspace src/hdl (common/rules/DESIGN_RULES.md,
# Source Tree), and prints its names, one per line, in file order.
# The only reader of the list: used by create_project.sh (make ip),
# check_hdl_tree.sh (make check-hdl-tree) and common/make/ip.mk
# (make lint).
# Usage: hdl_categories.sh   (no arguments)
#
# Blank lines (empty, or spaces and tabs only) are skipped. The list
# is refused when it is missing, unreadable, a symbolic link, or not
# a regular file, when it holds no name, or when a non-blank line is
# not a name of the characters a-z 0-9 _ (a carriage return
# included) or is a reserved name (RESERVED). A refused list prints
# nothing on stdout, one [ERROR] line on stderr, and exits 1. The
# messages name the file and the line number, never the content of
# a line.
# Compatible with macOS Bash 3.2.

LIST_NAME="common/scripts/hdl_categories.txt"
# Names of the source tree, the kinds (also listed in
# create_project.sh, check_hdl_tree.sh, common/make/ip.mk), and the
# reserved IP names: never a category.
RESERVED=" common private import ai src hdl v_src vhd_src include enc instance rtl_common "
BLANK=$' \t'

fail() { echo "[ERROR] $*" >&2; exit 1; }

[[ $# -eq 0 ]] || fail "Usage: hdl_categories.sh (no arguments)"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" ||
    fail "Cannot resolve the script directory."
FILE="$SCRIPT_DIR/hdl_categories.txt"

if [[ -L "$FILE" ]]; then
    fail "The category list is a symbolic link: $LIST_NAME"
fi
[[ -f "$FILE" ]] ||
    fail "The category list is missing or not a regular file: $LIST_NAME"
[[ -r "$FILE" ]] ||
    fail "Cannot read the category list: $LIST_NAME"

NAMES=()
n=0
while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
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
