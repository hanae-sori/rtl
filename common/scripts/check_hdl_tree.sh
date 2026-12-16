#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace HDL Source Tree Check
# ============================================================
# Lists HDL files that are not in the source tree of
# common/rules/DESIGN_RULES.md (Source Tree). Called by
# 'make check-hdl-tree' at the workspace root.
# Usage: check_hdl_tree.sh   (no arguments)
#
# Scans the workspace src/hdl, projects/<name>/src/hdl,
# ip_projects/<kind>/<category>/<name>/src/hdl and, below a first
# level of ip_projects that is not a kind (private, import, ai),
# the former flat place ip_projects/<name>/src/hdl, where every HDL
# file is misplaced; so is every HDL file of a project
# ip_projects/<x>/<c>/<name>/src/hdl whose <x> is not a kind or
# whose <c> is not in the category list. Symbolic links are
# never followed. Each link that is skipped (src, src/hdl,
# projects, ip_projects, a kind or category directory of
# ip_projects, a project directory, its src or src/hdl, or any link
# below a scanned src/hdl) gets a
# "[WARNING] Symbolic link not followed: <path>" line; a link
# below src/hdl with an HDL name is still checked by its name
# like a file.
# HDL files: .v .sv .vh .svh .vhd .vhdl in any letter case.
# A file is in place (any depth below the language directory,
# workspace src/hdl: any depth below <ip_name>/ or common/):
#   workspace src/hdl:
#     <kind>/v_src/<category>/<ip_name>/     .v .sv .vh .svh
#     <kind>/vhd_src/<category>/<ip_name>/   .vhd .vhdl
#     private/v_src/common/, private/vhd_src/common/ (shared code)
#     with <kind> one of private, import, ai and <category> one
#     of the names that common/scripts/hdl_categories.sh accepts
#     from common/scripts/hdl_categories.conf (exact name);
#     <ip_name> common there is the place of the code shared by
#     the IPs of that category, in every kind
#     enc/v_src/<category>/<name>/       u_<name>_<NNN>.v .sv, .vh .svh
#     enc/vhd_src/<category>/<name>/     u_<name>_<NNN>.vhd .vhdl
#     (the shared place of encrypted files, make encryption; not
#     a kind) with <category> of the list and <name> as NAME of
#     make encryption takes it: a letter, then letters, digits, _,
#     and no reserved name of the tree in any letter case (so
#     common is misplaced there, and so is enc/<lang>/common/);
#     a design file only under the name that make encryption
#     writes, directly in <name>/ (<NNN> three digits, the
#     extension in lower case), a header at any depth. The check
#     goes by names only: it does not tell an encrypted file from
#     a plain one.
#   project src/hdl:
#     <kind>/v_src/            .v .sv .vh .svh
#     <kind>/vhd_src/          .vhd .vhdl
#     with <kind> one of enc, instance (system projects) or
#     enc (IP projects: instance/ there is misplaced)
# Every other HDL file is misplaced, for example in a project
# HDL directly below src/hdl, in src/hdl/include, or in a kind
# directory such as src/hdl/private/; in the workspace also
# directly in a language directory or a category directory,
# below a category outside the list, in common/ below import/ or
# ai/, in the former <kind>/<name>/v_src/ layout, and below
# src/hdl/enc/ outside <lang>/<category>/<name>/.
# Only file names are read, never file contents.
# Output: one "MISPLACED: <path>" line per misplaced file (path
# relative to the workspace root, sorted), then the warning
# lines (sorted), then a summary line.
# Exit: 0 no misplaced file, 1 at least one misplaced file,
# 2 usage or environment error (also a category list that
# common/scripts/hdl_categories.sh refuses). Warnings do not
# change it.
# Compatible with macOS Bash 3.2.

# Letter case counts in every pattern, also when BASHOPTS sets it off,
# and the loops expand their patterns, also when an exported SHELLOPTS
# holds noglob.
shopt -u nocasematch
set +f

if [[ $# -ne 0 ]]; then
    echo "Usage: check_hdl_tree.sh (no arguments; run 'make check-hdl-tree')"
    exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" ||
    { echo "[ERROR] Cannot resolve the script directory."; exit 2; }
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)" ||
    { echo "[ERROR] Cannot resolve the workspace root."; exit 2; }
cd "$RTL_ROOT" ||
    { echo "[ERROR] Cannot enter the workspace root: $RTL_ROOT"; exit 2; }

# Categories of the workspace src/hdl: the names that
# common/scripts/hdl_categories.sh, the only reader of
# common/scripts/hdl_categories.conf, accepts. When it refuses the
# list (its [ERROR] line names the reason), the check stops.
CATEGORIES=()
list="$("$SCRIPT_DIR/hdl_categories.sh")" || exit 2
while IFS= read -r line; do
    CATEGORIES+=("$line")
done <<< "$list"

LIST="$(mktemp "${TMPDIR:-/tmp}/check_hdl_tree.XXXXXX")" ||
    { echo "[ERROR] Cannot create a temporary file."; exit 2; }
trap 'rm -f "$LIST"' EXIT

# True for a name of the category list.
is_category() {
    local c
    for c in "${CATEGORIES[@]}"; do
        if [[ "$1" == "$c" ]]; then
            return 0
        fi
    done
    return 1
}

# True for a name that make encryption takes as NAME (the same rule
# as in run_encrypt.sh): a letter, then letters, digits, _, and no
# reserved name of the tree in any letter case. The letters are
# listed, so the locale of the caller does not widen the rule.
ENC_ALPHA='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz'
ENC_NAME_RULE="^[$ENC_ALPHA][${ENC_ALPHA}0123456789_]*\$"
enc_name_ok() {
    [[ "$1" =~ $ENC_NAME_RULE ]] || return 1
    case " $(printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z') " in
        " common "|" private "|" import "|" ai "|" src "|" hdl "|" v_src "|\
        " vhd_src "|" include "|" enc "|" instance "|" rtl_common ") return 1 ;;
    esac
    return 0
}

# True for a path below src/hdl that is in place.
# Args: path relative to src/hdl, tree (source | system | ip |
# flat; nothing is in place in flat).
in_place() {
    local rel="$1" tree="$2" kind lang category name base
    case "$rel" in
        */*) ;;
        *) return 1 ;;
    esac
    kind="${rel%%/*}"
    rel="${rel#*/}"
    if [[ "$tree" == source ]]; then
        # The kinds, also listed in create_project.sh,
        # common/make/ip.mk and hdl_categories.sh, and enc, the
        # shared place of encrypted files (not a kind).
        case "$kind" in
            private|import|ai|enc) ;;
            *) return 1 ;;
        esac
        # <lang>/common/<file...> or
        # <lang>/<category>/<ip_name>/<file...> (<ip_name> common:
        # the shared code of the category, in every kind)
        case "$rel" in
            */*/*) ;;
            *) return 1 ;;
        esac
        category="${rel#*/}"
        category="${category%%/*}"
        if [[ "$kind" == enc ]]; then
            # enc/<lang>/<category>/<name>/<file...>: a design file
            # only as u_<name>_<NNN>.<extension in lower case>
            # directly in <name>/, a header at any depth. The digits
            # are listed, so the locale of the caller does not widen
            # the rule.
            is_category "$category" || return 1
            case "$rel" in
                */*/*/*) ;;
                *) return 1 ;;
            esac
            name="${rel#*/*/}"
            base="${name#*/}"
            name="${name%%/*}"
            enc_name_ok "$name" || return 1
            case "$base" in
                *.[vV][hH]|*.[sS][vV][hH]) ;;
                "u_${name}_"[0123456789][0123456789][0123456789].v) ;;
                "u_${name}_"[0123456789][0123456789][0123456789].sv) ;;
                "u_${name}_"[0123456789][0123456789][0123456789].vhd) ;;
                "u_${name}_"[0123456789][0123456789][0123456789].vhdl) ;;
                *) return 1 ;;
            esac
        elif [[ "$category" == common ]]; then
            # Shared code: below private/ only (B4).
            [[ "$kind" == private ]] || return 1
        else
            is_category "$category" || return 1
            case "$rel" in
                */*/*/*) ;;
                *) return 1 ;;
            esac
        fi
    else
        case "$tree/$kind" in
            system/enc|system/instance|ip/enc) ;;
            *) return 1 ;;
        esac
        # <lang>/<file...>
        case "$rel" in
            */*) ;;
            *) return 1 ;;
        esac
    fi
    lang="${rel%%/*}"
    case "$rel" in
        *.[vV]|*.[sS][vV]|*.[vV][hH]|*.[sS][vV][hH]) [[ "$lang" == v_src ]] ;;
        *) [[ "$lang" == vhd_src ]] ;;
    esac
}

MISPLACED=""
WARNINGS=""
COUNT=0
NL='
'

# Records a symbolic link that the scan does not follow.
skip_link() {
    WARNINGS="${WARNINGS}[WARNING] Symbolic link not followed: $1$NL"
}

# Scans one src/hdl directory.
# Args: tree (source | system | ip | flat), then the directories from the
# first one not yet checked for a link down to src/hdl itself.
# The scan stops at the first symbolic link among them.
scan_hdl() {
    local tree="$1" dir hdl="" f
    shift
    for dir in "$@"; do
        if [[ -L "$dir" ]]; then
            skip_link "$dir"
            return 0
        fi
        hdl="$dir"
    done
    if [[ ! -d "$hdl" ]]; then
        return 0
    fi
    find "$hdl" \( -type f -o -type l \) -print0 > "$LIST" ||
        { echo "[ERROR] Cannot scan: $hdl"; exit 2; }
    while IFS= read -r -d '' f; do
        if [[ -L "$f" ]]; then
            skip_link "$f"
        fi
        case "$f" in
            *.[vV]|*.[sS][vV]|*.[vV][hH]|*.[sS][vV][hH]) ;;
            *.[vV][hH][dD]|*.[vV][hH][dD][lL]) ;;
            *) continue ;;
        esac
        if ! in_place "${f#"$hdl"/}" "$tree"; then
            MISPLACED="${MISPLACED}MISPLACED: $f$NL"
            COUNT=$((COUNT + 1))
        fi
    done < "$LIST"
}

# Workspace source tree.
scan_hdl source src src/hdl

# System projects: projects/<name>/src/hdl.
if [[ -L projects ]]; then
    skip_link projects
else
    for project in projects/*; do
        if [[ ! -e "$project" && ! -L "$project" ]]; then
            continue
        fi
        scan_hdl system "$project" "$project/src" "$project/src/hdl"
    done
fi

# IP projects: ip_projects/<kind>/<category>/<name>/src/hdl (any
# kind and category directory). Below a first level that is not a
# kind, also the former flat place <name>/src/hdl, as a whole; the
# loop below then skips <name>/src as a category. A project below a
# first level that is not a kind or below a category outside the
# list is scanned like the flat place (all its HDL misplaced).
if [[ -L ip_projects ]]; then
    skip_link ip_projects
else
    for kind in ip_projects/*; do
        if [[ -L "$kind" ]]; then
            skip_link "$kind"
            continue
        fi
        # The kinds, also listed in create_project.sh,
        # common/make/ip.mk and hdl_categories.sh.
        flat=""
        case "${kind#ip_projects/}" in
            private|import|ai) ;;
            *)
                flat="$kind/src"
                scan_hdl flat "$flat" "$flat/hdl" ;;
        esac
        for category in "$kind"/*; do
            if [[ "$category" == "$flat" ]]; then
                continue
            fi
            if [[ -L "$category" ]]; then
                skip_link "$category"
                continue
            fi
            ip_tree=ip
            if [[ -n "$flat" ]] || ! is_category "${category##*/}"; then
                ip_tree=flat
            fi
            for project in "$category"/*; do
                if [[ ! -e "$project" && ! -L "$project" ]]; then
                    continue
                fi
                scan_hdl "$ip_tree" "$project" "$project/src" "$project/src/hdl"
            done
        done
    done
fi

printf '%s' "$MISPLACED" | LC_ALL=C sort
printf '%s' "$WARNINGS" | LC_ALL=C sort
echo "[INFO] HDL tree: $COUNT misplaced file(s)."

if [[ $COUNT -ne 0 ]]; then
    exit 1
fi
