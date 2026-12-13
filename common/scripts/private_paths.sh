# shellcheck shell=bash
# ============================================================
# RTL Workspace Private Tree Paths (sourced)
# ============================================================
# Sourced by run_lint.sh and run_sim.sh, the one place where both
# decide about src/hdl/private/ (common/rules/DESIGN_RULES.md, Source
# Tree). The caller has set SCRIPT_DIR, RTL_ROOT (physical workspace
# root), PROJECT_DIR (physical, the current directory), IP_REL (the
# project directory below ip_projects/) and KIND (its kind value),
# and defined abs_path (physical absolute path of an existing file or
# directory). Errors print one [ERROR] line and end the caller with
# exit code 1, before the tool runs.
#
# Sets:
#   PRIVATE_ROOT   The workspace root that holds the private code,
#                  from common/scripts/private_root.sh (the run stops
#                  when it refuses): this workspace, or in a linked
#                  worktree the main checkout.
#   LINKED         1 in a linked worktree (PRIVATE_ROOT is another
#                  root), else empty.
#   AI, AI_WHY     AI is 1 when the project counts as ai: by its kind
#                  value or by its place (ip_projects/ai/); AI_WHY
#                  says which, for the messages.
# Checks, in a linked worktree: no file (any entry that is not a
# directory, a symbolic link included) exists below src/hdl/private/
# of the worktree itself: private code is read in place from the main
# checkout only.
# Functions:
#   in_private <physical path>
#       True for src/hdl/private of this workspace or of the main
#       checkout, or a path below one of them (also compared with
#       their physical paths). Used for ai projects.
#   private_redirect <file|dir> <path>
#       In a linked worktree, for a path that names src/hdl/private/ of
#       the worktree or lies below it: refuses it in an ai project, else
#       takes the same relative path below src/hdl/private/ of the main
#       checkout, checks it (a file that is no symbolic link, or a
#       directory, whose physical path lies in that private tree), sets
#       PRIVATE_ABS to its physical path and PRIVATE_MAIN to the
#       physical path of that private tree, and returns 0. Returns 1
#       for every other path and outside a linked worktree: the caller
#       checks such a path as before.
# Whether a path lies below the worktree's src/hdl/private/ is decided
# by its deepest existing directory, resolved physically, followed by
# the rest of the path as written.
# Compatible with macOS Bash 3.2.

private_fail() { echo "[ERROR] $*"; exit 1; }

PRIVATE_ROOT="$("$SCRIPT_DIR/private_root.sh")" ||
    private_fail "Cannot tell the working tree that holds src/hdl/private/ (see above); nothing was run."
LINKED=""
if [[ "$PRIVATE_ROOT" != "$RTL_ROOT" ]]; then
    LINKED=1
fi

# ai code builds from the repository alone: a project counts as ai by
# its kind value or by its place (ip_projects/ai/), and then no design
# file and no include directory may lie in src/hdl/private/ (physical
# paths, compared also with the physical path of that directory), of
# this workspace or of the main checkout.
AI=""
AI_WHY="of the kind ai"
if [[ "$KIND" == ai ]]; then
    AI=1
elif [[ "${IP_REL%%/*}" == ai ]]; then
    AI=1
    AI_WHY="below ip_projects/ai/ (HDL_KIND $KIND)"
fi
PRIVATE_ROOTS=("$RTL_ROOT/src/hdl/private")
if [[ -n "$AI" && -d "$RTL_ROOT/src/hdl/private" ]]; then
    private_phys="$(cd -P -- "$RTL_ROOT/src/hdl/private" && pwd -P)" ||
        private_fail "Cannot resolve src/hdl/private/ of the workspace."
    PRIVATE_ROOTS+=("$private_phys")
fi
if [[ -n "$AI" && -n "$LINKED" ]]; then
    PRIVATE_ROOTS+=("$PRIVATE_ROOT/src/hdl/private")
    if [[ -d "$PRIVATE_ROOT/src/hdl/private" ]]; then
        private_phys="$(cd -P -- "$PRIVATE_ROOT/src/hdl/private" && pwd -P)" ||
            private_fail "Cannot resolve src/hdl/private/ of the main checkout."
        PRIVATE_ROOTS+=("$private_phys")
    fi
fi
# True for a physical path that is src/hdl/private or lies below it.
in_private() {
    local r
    for r in "${PRIVATE_ROOTS[@]}"; do
        if [[ "$1" == "$r" || "$1" == "$r"/* ]]; then
            return 0
        fi
    done
    return 1
}

# phys_form <absolute path>: the deepest existing directory of the
# path resolved physically, then the rest as written.
phys_form() {
    local d="$1" rest="" phys
    while [[ "$d" == */ && "$d" != / ]]; do
        d="${d%/}"
    done
    until [[ -d "$d" ]]; do
        rest="${d##*/}${rest:+/$rest}"
        d="${d%/*}"
        while [[ "$d" == */ ]]; do
            d="${d%/}"
        done
        [[ -n "$d" ]] || d=/
    done
    phys="$(cd -P -- "$d" && pwd -P)" || return 1
    [[ "$phys" != / ]] || phys=""
    printf '%s%s' "$phys" "${rest:+/$rest}"
}

# The worktree's own src/hdl/private, as written and in physical form.
OWN_PRIVATE=("$RTL_ROOT/src/hdl/private")
if [[ -n "$LINKED" ]]; then
    own_phys="$(phys_form "$RTL_ROOT/src/hdl/private")" ||
        private_fail "Cannot resolve src/hdl/private/ of this linked worktree."
    OWN_PRIVATE+=("$own_phys")
    if [[ -e "$RTL_ROOT/src/hdl/private" || -L "$RTL_ROOT/src/hdl/private" ]]; then
        held="$(find "$RTL_ROOT/src/hdl/private" ! -type d -print 2>/dev/null)" ||
            private_fail "Cannot check src/hdl/private/ of this linked worktree for files."
        [[ -z "$held" ]] ||
            private_fail "src/hdl/private/ of this linked worktree holds a file or a symbolic link: in a linked worktree private code is read in place from the main checkout only."
    fi
fi

PRIVATE_ABS=""
PRIVATE_MAIN=""
private_redirect() {
    local type="$1" p="$2" full w rel="" hit="" t abs
    PRIVATE_ABS=""
    [[ -n "$LINKED" ]] || return 1
    [[ "$p" == /* ]] || p="$PROJECT_DIR/$p"
    full="$(phys_form "$p")" || return 1
    for w in "${OWN_PRIVATE[@]}"; do
        if [[ "$full" == "$w" ]]; then
            hit=1
        elif [[ "$full" == "$w"/* ]]; then
            hit=1
            rel="${full#"$w"/}"
        fi
        [[ -z "$hit" ]] || break
    done
    [[ -n "$hit" ]] || return 1
    if [[ -n "$AI" ]]; then
        if [[ "$type" == file ]]; then
            private_fail "HDL_FILES of a project $AI_WHY must not name a file below src/hdl/private/: $2"
        fi
        private_fail "Include directory of a project $AI_WHY must not be in src/hdl/private/: $2"
    fi
    t="$PRIVATE_ROOT/src/hdl/private${rel:+/$rel}"
    if [[ "$type" == file ]]; then
        [[ ! -L "$t" ]] ||
            private_fail "HDL file must not be a symbolic link (main checkout): $2"
        [[ -f "$t" ]] ||
            private_fail "HDL file not found in the main checkout: $2"
    else
        [[ -d "$t" ]] ||
            private_fail "Include directory not found in the main checkout: $2"
    fi
    PRIVATE_MAIN="$(cd -P -- "$PRIVATE_ROOT/src/hdl/private" && pwd -P)" ||
        private_fail "Cannot resolve src/hdl/private/ of the main checkout."
    abs="$(abs_path "$t")"
    if [[ ! ( "$abs" == "$PRIVATE_MAIN" || "$abs" == "$PRIVATE_MAIN"/* ) ||
          "$abs" != "$PRIVATE_ROOT"/* ]]; then
        if [[ "$type" == file ]]; then
            private_fail "HDL file outside the private tree of the main checkout: $2"
        fi
        private_fail "Include directory outside the private tree of the main checkout: $2"
    fi
    PRIVATE_ABS="$abs"
}
