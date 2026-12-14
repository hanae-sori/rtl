#!/usr/bin/env bash

set -euo pipefail

# Names are compared as they are written, whatever shell options the
# environment brings (BASHOPTS).
shopt -u nocasematch

# ============================================================
# RTL Workspace Upload List Reader
# ============================================================
# Reads one of the three upload lists (common/rules/DESIGN_RULES.md,
# Source Tree) and prints its names, one per line, in file order:
#   imports   common/scripts/upload_imports.conf: the imported IPs
#             (kind import) whose HDL, drivers and project are
#             uploaded; a name of another kind has no effect
#   releases  common/scripts/upload_releases.conf: the IPs whose
#             release directories ip/hanaesori/<ver>/<ip>_v<major>_<minor>/
#             are uploaded
#   locals    common/scripts/local_projects.conf: the system projects
#             that stay local: projects/<name>/ and src/app/<name>/
#             are not uploaded
# The only reader of the lists: used by git_workflow.sh (make
# git-upload-list, make git-commit) and create_project.sh (make ip:
# the import list for KIND=import, and a file of the new IP name
# alone, to tell whether a list can hold that name; make project:
# the local list).
# Usage: upload_list.sh <imports|releases|locals> [<file>]
#   <file>: read this copy of the list instead (for example the
#   version at HEAD); the same rules apply.
#
# A list may hold no name (nothing is printed). The text from the
# first # of a line to its end is a comment: it is dropped with the
# spaces and tabs before it. Blank lines (empty, or spaces and tabs
# only, also after a comment was dropped) are skipped. The whole
# file, comments included, holds only printable ASCII characters,
# tabs, and line feeds, and no line of more than 1000 characters.
# The list is refused when it is missing, unreadable, a symbolic
# link, or not a regular file, when it holds a NUL byte, or when a
# non-blank line is not an IP name (a lower case letter, then
# a-z 0-9 _; a carriage return makes a line no name), is a reserved
# name (RESERVED), or repeats an earlier name. In the local list a
# name is a project name instead (a letter, then A-Z a-z 0-9 _), and
# no name is reserved. A refused list prints
# nothing on stdout, one [ERROR] line on stderr, and exits 1. The
# messages name the file and the line number, never the content of
# a line. The lists were named <name>.txt before: while such a file
# exists beside a list, the list is refused (its names would be
# ignored without a word); a copy given as <file> is not checked.
# Compatible with macOS Bash 3.2.

# Names of the source tree, the kinds, and the reserved IP names
# (as in hdl_categories.sh): never an IP of a list.
RESERVED=" common private import ai src hdl v_src vhd_src include enc instance rtl_common "
BLANK=$' \t'

fail() { echo "[ERROR] $*" >&2; exit 1; }

usage() { fail "Usage: upload_list.sh <imports|releases|locals> [<file>]"; }

[[ $# -eq 1 || $# -eq 2 ]] || usage
case "$1" in
    imports)  LIST_NAME="common/scripts/upload_imports.conf" ;;
    releases) LIST_NAME="common/scripts/upload_releases.conf" ;;
    locals)   LIST_NAME="common/scripts/local_projects.conf" ;;
    *)        usage ;;
esac
KIND="$1"

if [[ $# -eq 2 ]]; then
    FILE="$2"
    LIST_NAME="$2 (copy of $LIST_NAME)"
else
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" ||
        fail "Cannot resolve the script directory."
    FILE="$SCRIPT_DIR/${LIST_NAME##*/}"
    FORMER="${FILE%.conf}.txt"
    if [[ -e "$FORMER" || -L "$FORMER" ]]; then
        fail "A former list file exists: ${LIST_NAME%.conf}.txt: move its names to $LIST_NAME and remove it."
    fi
fi

if [[ -L "$FILE" ]]; then
    fail "The upload list is a symbolic link: $LIST_NAME"
fi
[[ -f "$FILE" ]] ||
    fail "The upload list is missing or not a regular file: $LIST_NAME"
[[ -r "$FILE" ]] ||
    fail "Cannot read the upload list: $LIST_NAME"
# read drops NUL bytes; a list that holds one is refused.
size="$(wc -c < "$FILE")" && kept="$(LC_ALL=C tr -d '\000' < "$FILE" | wc -c)" ||
    fail "Cannot read the upload list: $LIST_NAME"
(( size == kept )) ||
    fail "The upload list holds a NUL byte: $LIST_NAME"
# A comment may hold any text, so the whole file is limited to what
# every viewer shows as it is: a carriage return or an escape
# sequence in a comment could hide a name from a person, or show
# one that is not read.
other="$(LC_ALL=C tr -d '\t\n -~' < "$FILE" | wc -c)" ||
    fail "Cannot read the upload list: $LIST_NAME"
(( other == 0 )) ||
    fail "The upload list holds a byte other than printable ASCII, a tab, or a line feed: $LIST_NAME"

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
    if [[ "$KIND" == locals ]]; then
        case "$line" in
            [abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ]*) ;;
            *) fail "Line $n of $LIST_NAME is not a project name (a letter, then A-Z, a-z, 0-9, _)." ;;
        esac
        case "$line" in
            *[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_]*)
                fail "Line $n of $LIST_NAME is not a project name (a letter, then A-Z, a-z, 0-9, _)." ;;
        esac
    else
        case "$line" in
            [abcdefghijklmnopqrstuvwxyz]*) ;;
            *) fail "Line $n of $LIST_NAME is not an IP name (a lower case letter, then a-z, 0-9, _)." ;;
        esac
        case "$line" in
            *[!abcdefghijklmnopqrstuvwxyz0123456789_]*)
                fail "Line $n of $LIST_NAME is not an IP name (a lower case letter, then a-z, 0-9, _)." ;;
        esac
        case "$RESERVED" in
            *" $line "*)
                fail "Line $n of $LIST_NAME holds a reserved name (not an IP name)." ;;
        esac
    fi
    case " ${NAMES[*]+${NAMES[*]}} " in
        *" $line "*)
            fail "Line $n of $LIST_NAME repeats an earlier name." ;;
    esac
    NAMES+=("$line")
done < "$FILE"

if [[ -n "${NAMES[@]+set}" ]]; then
    printf '%s\n' "${NAMES[@]}"
fi
