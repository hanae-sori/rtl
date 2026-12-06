#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL File Header Generator
# ============================================================
# Prints the design file header block of
# common/rules/DESIGN_RULES.md (Header) to stdout. Never writes
# or creates files. Compatible with macOS Bash 3.2.
#
# Engineer field, by the real path of the target file:
#   src/hdl/private/...  RTL_ENGINEER from local/env.sh (hand-
#                        written design code, never tracked)
#   other workspace      <engineer> (never a personal name),
#                        ip_projects/ included
#   outside RTL_ROOT     refused
#
# Usage: rtl_header.sh <module> <file> [clock]
#   module  Module name (letters, digits, '_')
#   file    Target file path; its directory must exist
#   clock   Clock/Reset text (default: a placeholder)

# Relative directories (script location, FILE) must resolve
# against the current directory only.
unset CDPATH

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ENV_FILE="$RTL_ROOT/local/env.sh"

# ASCII identifier, letters listed explicitly: a range such as
# [a-z] also matches non-ASCII letters in some locales.
LETTERS='abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ'
MODULE_PATTERN="^[_$LETTERS][_${LETTERS}0123456789]*\$"
NL=$'\n'
C1_SED=$'s/\xc2[\x80-\x9f]/?/g'
BORDER='//////////////////////////////////////////////////////////////////////////////'
CLOCK_PLACEHOLDER='<clock> / <reset> (<type>)'
ENGINEER_PLACEHOLDER='<engineer>'

die() { echo "[ERROR] $*" >&2; exit 1; }

# safe <prefix> <value>...: print each value on its own line after
# <prefix>, for messages. Newlines, control characters and UTF-8
# C1 controls (bytes C2 80..C2 9F) are shown as '?', bytewise in
# any locale (same helper as git_workflow.sh).
safe() {
    local prefix="$1" value
    shift
    for value in "$@"; do
        printf '%s%s\n' "$prefix" "${value//$NL/?}"
    done | LC_ALL=C sed -e 's/[[:cntrl:]]/?/g' -e "$C1_SED"
}

# has_cntrl <text>: the text contains a character that safe masks
# (also true when sed fails: fail closed).
has_cntrl() { [[ "$(safe '' "$1")" != "$1" ]]; }

usage() {
    die "Usage: make rtl-header MODULE=<name> FILE=<path> [CLOCK=\"<text>\"]"
}

# ============================================================
# Argument validation
# ============================================================

(( $# <= 3 )) || usage

MODULE="${1:-}"
FILE="${2:-}"
CLOCK="${3:-}"

[[ -n "$MODULE" && -n "$FILE" ]] || usage

[[ "$MODULE" =~ $MODULE_PATTERN ]] ||
    die "Invalid module name '$(safe '' "$MODULE")' (letters, digits, '_'; no leading digit)."

if has_cntrl "$CLOCK"; then
    die "Clock/Reset text must not contain control characters."
fi

# ============================================================
# Target classification (real paths)
# ============================================================

if has_cntrl "$FILE"; then
    die "FILE must not contain control characters."
fi
if [[ "$FILE" == */ ]]; then
    die "FILE must name a file, not a directory: $FILE"
fi
if [[ -L "$FILE" ]]; then
    die "Refusing a symbolic link: $FILE"
fi
if [[ -e "$FILE" && ! -f "$FILE" ]]; then
    die "Not a regular file: $FILE"
fi

DIR="$(dirname -- "$FILE")"
# "./" keeps cd from reading a directory named "-" as $OLDPWD.
case "$DIR" in
    /*) CD_DIR="$DIR" ;;
    *)  CD_DIR="./$DIR" ;;
esac
# The trailing '.' keeps a newline at the end of the real path,
# which $(...) would strip; the check below refuses it.
REAL_DIR="$(cd -P -- "$CD_DIR" 2>/dev/null && pwd -P && echo .)" ||
    die "Directory not found: $DIR"
REAL_DIR="${REAL_DIR%.}"
REAL_DIR="${REAL_DIR%?}"
if has_cntrl "$REAL_DIR"; then
    die "The real directory path contains control characters: $DIR"
fi
REAL_FILE="$REAL_DIR/$(basename -- "$FILE")"
REAL_ROOT="$(cd -P -- "$RTL_ROOT" && pwd -P)"

case "$REAL_FILE" in
    "$REAL_ROOT"/src/hdl/private/*) MODE=private ;;
    "$REAL_ROOT"/*)                 MODE=workspace ;;
    *) die "Outside the RTL workspace ($REAL_ROOT): $FILE" ;;
esac

# ============================================================
# Engineer
# ============================================================

ENGINEER="$ENGINEER_PLACEHOLDER"
if [[ "$MODE" == private ]]; then
    [[ -f "$ENV_FILE" ]] ||
        die "local/env.sh not found. Run 'make env-init' to set the engineer name."
    bash -n "$ENV_FILE" 2>/dev/null ||
        die "local/env.sh has a syntax error. Run 'make env-init' to regenerate it."
    # env.sh stores the value printf %q quoted: decode it by
    # sourcing in a subshell, never using an inherited value.
    # The trailing '.' keeps trailing newlines for the check; a
    # failed subshell (e.g. set -u in env.sh) yields no value.
    ENGINEER="$(
        unset RTL_ENGINEER
        source "$ENV_FILE" >/dev/null 2>&1
        printf '%s.' "${RTL_ENGINEER:-}"
    )" || ENGINEER=""
    ENGINEER="${ENGINEER%.}"
    if [[ -z "$ENGINEER" ]] || has_cntrl "$ENGINEER"; then
        die "RTL_ENGINEER in local/env.sh is empty or invalid. Run 'make env-init' to set the engineer name."
    fi
fi

# ============================================================
# Header
# ============================================================

TODAY="$(date +%Y-%m-%d)"

printf '%s\n' \
    "$BORDER" \
    "// Module       : $MODULE" \
    "// Engineer     : $ENGINEER" \
    "// Create Date  : $TODAY" \
    "// Revision     : 1.00" \
    "// Clock/Reset  : ${CLOCK:-$CLOCK_PLACEHOLDER}" \
    "// Dependencies :" \
    "//   $MODULE" \
    "$BORDER"
