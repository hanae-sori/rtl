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
#   imports   common/scripts/upload_imports.txt: the imported IPs
#             (kind import) whose HDL, drivers and project are
#             uploaded; a name of another kind has no effect
#   releases  common/scripts/upload_releases.txt: the IPs whose
#             release directories ip/hanaesori/<ver>/<ip>_v<major>_<minor>/
#             are uploaded
#   locals    common/scripts/local_projects.txt: the system projects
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
# A list may hold no name (nothing is printed). Blank lines (empty,
# or spaces and tabs only) are skipped; there are no comment lines.
# The list is refused when it is missing, unreadable, a symbolic
# link, or not a regular file, when it holds a NUL byte, or when a
# non-blank line is not an IP name (a lower case letter, then
# a-z 0-9 _; a carriage return makes a line no name), is a reserved
# name (RESERVED), or repeats an earlier name. In the local list a
# name is a project name instead (a letter, then A-Z a-z 0-9 _), and
# no name is reserved. A refused list prints
# nothing on stdout, one [ERROR] line on stderr, and exits 1. The
# messages name the file and the line number, never the content of
# a line.
# Compatible with macOS Bash 3.2.

# Names of the source tree, the kinds, and the reserved IP names
# (as in hdl_categories.sh): never an IP of a list.
RESERVED=" common private import ai src hdl v_src vhd_src include enc instance rtl_common "
BLANK=$' \t'

fail() { echo "[ERROR] $*" >&2; exit 1; }

usage() { fail "Usage: upload_list.sh <imports|releases|locals> [<file>]"; }

[[ $# -eq 1 || $# -eq 2 ]] || usage
case "$1" in
    imports)  LIST_NAME="common/scripts/upload_imports.txt" ;;
    releases) LIST_NAME="common/scripts/upload_releases.txt" ;;
    locals)   LIST_NAME="common/scripts/local_projects.txt" ;;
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

NAMES=()
n=0
while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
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
