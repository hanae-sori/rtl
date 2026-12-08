#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace Tree Listing
# ============================================================
# Prints the directory tree of <dir> (root '.') for the TREE.md
# files: 'make tree' and the project generator. Only names are
# listed; no file is read except the .gitignore files.
# Usage: print_tree.sh <dir> [depth]
#
# Git mode, when the workspace root is the top of its own git
# repository and <dir> lies in that repository: only what the
# repository can track below <dir>, that is the tracked files,
# also ones an ignore pattern matches, and the untracked files
# that the .gitignore files do not ignore; each must exist in the
# working tree (git ls-files -c -o). Only the .gitignore files of
# the repository apply: $GIT_DIR/info/exclude and the global
# excludes (core.excludesFile) are not read, so a clean clone
# gives the same list. Directories without such a file are not
# shown. An untracked <dir> works the same way: the generator's
# stage (projects/.<name>.XXXXXX or
# ip_projects/<kind>/<category>/.<name>.XXXXXX) gets the root rules
# for projects/*/ or ip_projects/*/*/*/ and its own .gitignore, as
# the installed project does. An imported IP project
# (<dir> is ip_projects/import/<category>/<name> or a stage there)
# is listed although the root .gitignore ignores it until its name
# is in the import list: the command line re-includes <dir> itself
# (git ls-files -x), and every other rule still applies inside.
# Fallback, outside a git repository, when the workspace root is
# not the top of its own repository, or when <dir> lies in
# another (nested) repository: the file system without the
# generated and machine-specific names of FIXED and the plain
# names (no '/' apart from a trailing one, no '!') of the root
# .gitignore and of <dir>/.gitignore. Only those plain names are
# applied there, so the fallback can differ from git mode both
# ways: it can list more names, because the patterns with a '/'
# (anchored rules such as /ip_projects/rtl_common/) are not
# applied, and fewer, because the negations are not applied (for
# example .env.example, hidden by .env.*, and released IP files
# below ip/hanaesori/ that match a plain pattern such as *.dcp).
# .gitkeep files are never shown; their directories are.
# The output is the same under every locale: tree runs with
# LC_ALL=C (bytewise name order), --charset=UTF-8 (UTF-8 line
# drawing) and -N (names printed as they are).
# Errors go to stderr. Exit: 0 done, 1 error, 2 usage error.
# Needs git and tree 1.8 or later (--fromfile). Compatible with
# macOS Bash 3.2.

usage() {
    echo "Usage: print_tree.sh <dir> [depth]" >&2
    exit 2
}

[[ $# -ge 1 && $# -le 2 ]] || usage
[[ $# -eq 1 || "$2" =~ ^[1-9][0-9]*$ ]] || usage
DEPTH=()
if [[ $# -eq 2 ]]; then
    DEPTH=(-L "$2")
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"

command -v tree >/dev/null 2>&1 ||
    { echo "[ERROR] tree command not found." >&2; exit 1; }
cd -- "$1" 2>/dev/null ||
    { echo "[ERROR] Cannot enter the directory: $1" >&2; exit 1; }

FIXED='.git|.gitkeep|local|build|TREE.md.tmp|.Xil|obj_dir|verilator_out|*.runs|*.cache|*.gen|*.sdk|*.sim|*.srcs'
NL=$'\n'

top="$(git rev-parse --show-toplevel 2>/dev/null)" || top=""
if [[ -n "$top" && "$(cd "$top" && pwd -P)" == "$RTL_ROOT" ]]; then
    # An imported IP project, by its physical path (names without
    # pattern characters only).
    LIFT=()
    here="$(pwd -P)"
    if [[ "${here#"$RTL_ROOT"/}" =~ ^ip_projects/import/[A-Za-z0-9_]+/[.A-Za-z0-9_]+$ ]]; then
        LIFT=(-x "!/${here#"$RTL_ROOT"/}/")
    fi
    # Newlines in names are shown as '?' (tree reads lines).
    git ls-files -z -c -o --exclude-per-directory=.gitignore \
        ${LIFT[@]+"${LIFT[@]}"} -- . |
        while IFS= read -r -d '' f; do
            if [[ -e "$f" || -L "$f" ]]; then
                printf '%s\n' "${f//$NL/?}"
            fi
        done |
        LC_ALL=C tree -a -N --charset=UTF-8 ${DEPTH[@]+"${DEPTH[@]}"} \
            -I .gitkeep --fromfile .
else
    files=()
    for f in "$RTL_ROOT/.gitignore" .gitignore; do
        if [[ -f "$f" ]]; then
            files+=("$f")
        fi
    done
    ignored=""
    if [[ -n "${files[@]+set}" ]]; then
        ignored="$(sed -n -e 's#/$##' -e '/^[^#!/][^/]*$/p' "${files[@]}" |
            paste -s -d '|' -)"
    fi
    LC_ALL=C tree -a -N --charset=UTF-8 ${DEPTH[@]+"${DEPTH[@]}"} \
        -I "$FIXED${ignored:+|$ignored}"
fi
