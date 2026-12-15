#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace Private Root
# ============================================================
# Prints the absolute physical path of the workspace root that
# holds the private code, src/hdl/private/ (common/rules/
# DESIGN_RULES.md, Source Tree), on one line. The only place that
# decides it: used by create_project.sh (make ip KIND=private),
# ip_private.sh (make ip-private), common/make/ip.mk,
# private_paths.sh (make lint, make sim), and run_encrypt.sh
# (make encryption: the place of src/hdl/enc/).
# Usage: private_root.sh   (no arguments)
#
# The workspace root is the directory two levels above this
# script. The answer:
#   - the main working tree of a git repository: that root; its .git
#     must be a directory, not a symbolic link, and the git directory
#     that git reports;
#   - a linked worktree (git worktree add): the root of the main
#     working tree of the same repository, found through the
#     common git directory: the worktree's .git must be a regular
#     file (a git file) whose git directory names it back (the file
#     gitdir there holds the path of that .git file); the common git
#     directory must be <main>/.git, and <main> a
#     working tree whose git directory it is, with the workspace
#     layout (Makefile and common/make/ip.mk, regular files);
#   - a workspace outside every git repository (no .git entry in
#     the root or in any directory above it): that root.
# Refused (nothing on stdout, one [ERROR] line on stderr, exit 1):
#   - a variable of REDIRECT is set (also empty): GIT_DIR,
#     GIT_WORK_TREE and GIT_COMMON_DIR name the repository, the
#     working tree or the common git directory, so git would answer
#     for another tree; GIT_CEILING_DIRECTORIES and
#     GIT_DISCOVERY_ACROSS_FILESYSTEM change where git looks for the
#     repository, so a linked worktree could look like a workspace
#     outside git (its own src/hdl/private/ would be used) or an
#     outer repository could be found; GIT_INDEX_FILE, GIT_NAMESPACE,
#     GIT_OBJECT_DIRECTORY and GIT_ALTERNATE_OBJECT_DIRECTORIES do
#     not change the paths, but make git use the index, refs or
#     objects of something else: git runs in a redirected context
#     (a hook or a tool), so the answer is not trusted;
#   - a bare repository, or a root that git cannot place in a
#     working tree (a .git entry in the root or above it, but git
#     fails, for example on a repository of another owner);
#   - a root that is not the top of its working tree (a copy of
#     the workspace inside another repository);
#   - a main working tree whose .git is not its git directory (a
#     separate git directory, a .git file, a submodule, or a .git
#     that is a symbolic link);
#   - a linked worktree whose .git is not a regular file, whose git
#     directory does not name it back (its gitdir file does not hold
#     the path of this worktree's .git file: for example a worktree
#     that was copied, or moved without git worktree repair), or
#     whose main working tree cannot be told or does not hold the
#     workspace layout;
#   - a path that holds a newline.
# Limit: the git directory that the .git file names is trusted, as
# git trusts it. A worktree entry made by hand in another repository
# whose gitdir file names this worktree back is accepted, and the
# main working tree of that repository is printed: a deliberate
# construction by someone who can write to the worktree (and so to
# this script), not something this script checks.
# Repository configuration that is not in the repository (git -c,
# GIT_CONFIG_PARAMETERS, the global configuration) does not change
# where git finds the working tree (measured with git 2.34: core.worktree
# and core.bare given that way had no effect), so it is not checked.
# Reads no file below a src/hdl/private/. Compatible with macOS
# Bash 3.2.

REDIRECT="GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_CEILING_DIRECTORIES
GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_INDEX_FILE GIT_NAMESPACE
GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES"
NL=$'\n'

fail() { echo "[ERROR] $*" >&2; exit 1; }

[[ $# -eq 0 ]] || fail "Usage: private_root.sh (no arguments)"

for v in $REDIRECT; do
    if [[ -n "${!v+set}" ]]; then
        fail "$v is set: git would be redirected through the environment, so the working tree that holds src/hdl/private/ cannot be told. Unset it."
    fi
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" ||
    fail "Cannot resolve the script directory."
RTL_ROOT="$(cd -P -- "$SCRIPT_DIR/../.." && pwd -P)" ||
    fail "Cannot resolve the workspace root."
[[ "$RTL_ROOT" != *"$NL"* ]] ||
    fail "The workspace path holds a newline."

# Physical path of a directory given relative to the workspace root
# (or absolute).
phys_dir() { (cd -P -- "$RTL_ROOT" && cd -P -- "$1" && pwd -P); }

# Outside every repository: no .git entry in the root or above it.
if ! command -v git >/dev/null 2>&1 ||
   ! git -C "$RTL_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    d="$RTL_ROOT"
    while :; do
        if [[ -e "$d/.git" || -L "$d/.git" ]]; then
            fail "git cannot tell the working tree of the workspace, but ${d%/}/.git exists (git missing, or a repository git refuses)."
        fi
        [[ "$d" != / ]] || break
        d="${d%/*}"
        [[ -n "$d" ]] || d=/
    done
    printf '%s\n' "$RTL_ROOT"
    exit 0
fi

bare="$(git -C "$RTL_ROOT" rev-parse --is-bare-repository)" ||
    fail "git cannot tell whether the repository of the workspace is bare."
[[ "$bare" == false ]] ||
    fail "The workspace lies in a bare repository: no working tree holds src/hdl/private/."
top="$(git -C "$RTL_ROOT" rev-parse --show-toplevel 2>/dev/null)" && [[ -n "$top" ]] ||
    fail "git cannot tell the top of the working tree of the workspace."
top="$(phys_dir "$top")" ||
    fail "Cannot resolve the top of the working tree of the workspace."
[[ "$top" == "$RTL_ROOT" ]] ||
    fail "The workspace root is not the top of its git working tree (the top is another directory), so the working tree that holds src/hdl/private/ cannot be told."

git_dir="$(git -C "$RTL_ROOT" rev-parse --git-dir)" &&
    git_dir="$(phys_dir "$git_dir")" ||
    fail "Cannot resolve the git directory of the workspace."
common="$(git -C "$RTL_ROOT" rev-parse --git-common-dir)" &&
    common="$(phys_dir "$common")" ||
    fail "Cannot resolve the common git directory of the workspace."

# The main working tree: its .git is the git directory itself.
if [[ "$git_dir" == "$common" ]]; then
    [[ -d "$RTL_ROOT/.git" && ! -L "$RTL_ROOT/.git" && "$git_dir" == "$RTL_ROOT/.git" ]] ||
        fail "The git directory of the workspace is not its own .git directory (a separate git directory, a .git file or a symbolic link), so the working tree that holds src/hdl/private/ cannot be told."
    printf '%s\n' "$RTL_ROOT"
    exit 0
fi

# A linked worktree: its git directory is <common>/worktrees/<id>, and
# the main working tree is the directory that holds <common> as .git.
[[ "$git_dir" == "$common"/worktrees/* ]] ||
    fail "The git directory of this worktree is not below the common git directory, so its main working tree cannot be told."
# Its .git is a git file, and the git directory names it back: the file
# gitdir there holds the path of that .git file (absolute, or relative
# to the git directory).
[[ -f "$RTL_ROOT/.git" && ! -L "$RTL_ROOT/.git" ]] ||
    fail "The .git entry of this worktree is not a regular file (a git file), so its main working tree cannot be told."
back=""
if [[ -f "$git_dir/gitdir" && ! -L "$git_dir/gitdir" ]]; then
    { IFS= read -r back < "$git_dir/gitdir"; } 2>/dev/null || true
fi
[[ "$back" == */.git ]] &&
    back_dir="$({ cd -P -- "$git_dir" && cd -P -- "${back%/.git}" && pwd -P; } 2>/dev/null)" &&
    [[ "$back_dir" == "$RTL_ROOT" ]] ||
    fail "The git directory of this worktree does not name it back (its gitdir file does not hold the path of this worktree's .git file), so its main working tree cannot be told."
[[ "${common##*/}" == .git ]] ||
    fail "The common git directory of this worktree is not the .git directory of a working tree (a bare repository or a separate git directory), so its main working tree cannot be told."
main="${common%/.git}"
[[ -n "$main" && "$main" != *"$NL"* ]] ||
    fail "The main working tree of this worktree cannot be told."
mbare="$(git -C "$main" rev-parse --is-bare-repository 2>/dev/null)" &&
    [[ "$mbare" == false ]] &&
    mtop="$(git -C "$main" rev-parse --show-toplevel 2>/dev/null)" &&
    mtop="$(phys_dir "$mtop")" &&
    [[ "$mtop" == "$main" ]] &&
    mgd="$(git -C "$main" rev-parse --git-dir 2>/dev/null)" &&
    mgd="$(cd -P -- "$main" && cd -P -- "$mgd" && pwd -P)" &&
    [[ "$mgd" == "$common" ]] ||
    fail "The directory that holds the common git directory of this worktree is not its main working tree, so the working tree that holds src/hdl/private/ cannot be told."
for f in Makefile common/make/ip.mk; do
    [[ -f "$main/$f" && ! -L "$main/$f" ]] ||
        fail "The main working tree of this worktree does not hold the workspace layout ($f is not a regular file there)."
done
printf '%s\n' "$main"
