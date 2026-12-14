#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Workspace Regression Test Preflight
# ============================================================
# Usage: test_preflight.sh <temporary directory>
#
# Called by the regression suites right after they made their
# temporary directory (and set the trap that removes it), before any
# row. The scripts under test (private_root.sh) refuse a workspace
# inside a git working tree or repository, and a workspace below a
# .git entry that git cannot use (an invalid .git file, a repository
# of another owner, a repository across a file-system boundary). A
# temporary directory in such a place turns every row into a
# failure, so the suite stops instead: exit 1 with one [ERROR] line
# on stdout. Exit 0 otherwise. The same test as private_root.sh:
# git finds a repository, or a .git entry (also a dangling symbolic
# link) exists in the physical directory or in any directory above
# it. Reads no file. Compatible with macOS Bash 3.2.

[[ $# -eq 1 && -n "$1" ]] ||
    { echo "[ERROR] Usage: test_preflight.sh <temporary directory>"; exit 1; }
dir="$(cd -P -- "$1" 2>/dev/null && pwd -P)" ||
    { echo "[ERROR] Cannot resolve the temporary directory: $1"; exit 1; }

if (unset GIT_DIR GIT_WORK_TREE GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM
    git -C "$dir" rev-parse --git-dir) >/dev/null 2>&1; then
    echo "[ERROR] The temporary directory lies inside a git working tree or repository: set TMPDIR outside any."
    exit 1
fi

d="$dir"
while :; do
    if [[ -e "$d/.git" || -L "$d/.git" ]]; then
        echo "[ERROR] The temporary directory lies below ${d%/}/, which holds a .git entry that git cannot use: set TMPDIR outside any git working tree or repository."
        exit 1
    fi
    [[ "$d" != / ]] || break
    d="${d%/*}"
    [[ -n "$d" ]] || d=/
done
exit 0
