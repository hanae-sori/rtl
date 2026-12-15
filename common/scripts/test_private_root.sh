#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Workspace Private Root Regression Test
# ============================================================
# Usage: make test-private-root
#
# Runs common/scripts/private_root.sh, which tells the workspace
# root that holds the private tree (src/hdl/private/), in scratch
# repositories that the test creates below a temporary directory:
# a main checkout (git init, one commit of a copy of the workspace
# Makefile and common/) with linked worktrees (git worktree add),
# a copy outside git, a bare repository with a linked worktree,
# and a workspace below the top of a working tree. The private
# trees hold fake files only. The real workspace is never the
# workspace of a run; git reads the configuration of a home
# directory inside the temporary directory.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tool in git cksum; do
    command -v "$tool" >/dev/null 2>&1 ||
        { echo "[ERROR] $tool not found."; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_private_root_test.XXXXXX")" ||
    { echo "[ERROR] Cannot create a temporary directory."; exit 1; }
cleanup() {
    if [[ -n "$TMP" && -d "$TMP" ]]; then
        chmod -R u+rwx "$TMP" 2>/dev/null
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT

# The caller's git environment never reaches a run: every row sets
# the variables it tests itself.
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_NAMESPACE \
      GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_OBJECT_DIRECTORY \
      GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM \
      GIT_CONFIG_NOSYSTEM GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_PREFIX
unset MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
export HOME="$TMP/home"
export XDG_CONFIG_HOME="$HOME/.config"
mkdir -p "$XDG_CONFIG_HOME"
git config --global user.name "RTL Test"
git config --global user.email "rtl-test@example.invalid"
git config --global init.defaultBranch main
git config --global advice.detachedHead false

OUT="$TMP/out.txt"
PASS=0
FAIL=0
SKIP=0

# ============================================================
# Test Helpers
# ============================================================

report() {
    if [[ "$1" == ok ]]; then
        echo "[PASS] $2"
        PASS=$((PASS+1))
    else
        echo "[FAIL] $2"
        sed 's/^/       | /' "$OUT"
        FAIL=$((FAIL+1))
    fi
}

not_tested() {
    echo "[NOT TESTED] $1 ($2)"
    SKIP=$((SKIP+1))
}

expect_ok() {
    local name="$1"; shift
    if "$@" >"$OUT" 2>&1; then report ok "$name"; else report fail "$name"; fi
}

expect_eq() {
    printf 'expected: %s\nactual  : %s\n' "$2" "$3" >"$OUT"
    if [[ "$2" == "$3" ]]; then report ok "$1"; else report fail "$1"; fi
}

# new_ws <dir>: a workspace copy (Makefile, common/) in <dir>.
new_ws() {
    mkdir -p "$1" && cp "$RTL_ROOT/Makefile" "$1/" && cp -R "$RTL_ROOT/common" "$1/"
}

# new_repo <dir>: <dir> becomes a main checkout with one commit.
new_repo() {
    git init -q "$1" && git -C "$1" add -A && git -C "$1" commit -q -m "test: scratch workspace"
}

# fake_private <workspace>: fake files below its src/hdl/private/.
fake_private() {
    mkdir -p "$1/src/hdl/private/v_src/peripheral/t_fake/include" "$1/src/hdl/private/v_src/common"
    echo "fake fixture text" > "$1/src/hdl/private/v_src/peripheral/t_fake/t_fake.sv"
    echo "fake fixture text" > "$1/src/hdl/private/v_src/common/c_fake.sv"
}

# pr <cwd> <workspace> [VAR=value...]: private_root.sh of
# <workspace>, run in <cwd> with the given variables; stdout in
# $TMP/pr_out, stderr in $TMP/pr_err, exit code in PR_RC.
pr() {
    local cwd="$1" ws="$2"
    shift 2
    PR_RC=0
    (cd "$cwd" && env "$@" "$ws/common/scripts/private_root.sh") >"$TMP/pr_out" 2>"$TMP/pr_err" || PR_RC=$?
}

pr_show() {
    { echo "exit  : $PR_RC"; echo "stdout:"; cat "$TMP/pr_out"; echo "stderr:"; cat "$TMP/pr_err"; } >"$OUT"
}

# expect_root <name> <cwd> <workspace> <expected root> [VAR=value...]:
# exit 0 and stdout is exactly one line, the expected root.
expect_root() {
    local name="$1" cwd="$2" ws="$3" want="$4"
    shift 4
    pr "$cwd" "$ws" "$@"
    pr_show
    echo "expected stdout: $want" >>"$OUT"
    if [[ $PR_RC -eq 0 && "$(cat "$TMP/pr_out")" == "$want" && "$(wc -l <"$TMP/pr_out" | tr -d ' ')" == 1 ]]; then
        report ok "$name"
    else
        report fail "$name"
    fi
}

# expect_refused <name> <pattern> <cwd> <workspace> [VAR=value...]:
# refused as the interface says (J1): exit 1, nothing on stdout (no
# path for a caller to take), and on stderr exactly one line, an
# [ERROR] line that matches <pattern>.
expect_refused() {
    local name="$1" pat="$2" cwd="$3" ws="$4" re='^\[ERROR\] '
    shift 4
    [[ -z "$pat" ]] || re="^\\[ERROR\\] .*($pat)"
    pr "$cwd" "$ws" "$@"
    pr_show
    if [[ $PR_RC -eq 0 ]]; then
        report fail "$name (unexpected success)"
    elif [[ $PR_RC -ne 1 ]]; then
        report fail "$name (exit $PR_RC, not 1)"
    elif [[ -s "$TMP/pr_out" ]]; then
        report fail "$name (output on stdout)"
    elif [[ "$(wc -l <"$TMP/pr_err" | tr -d ' ')" != 1 ]] || ! grep -qE -- "$re" "$TMP/pr_err"; then
        report fail "$name (not one [ERROR] line with '$pat' on stderr)"
    else
        report ok "$name"
    fi
}

# tree_sum <dir>: every path and every file checksum below <dir>
# (its .git excluded).
tree_sum() {
    (cd "$1" && find . -path ./.git -prune -o -print | LC_ALL=C sort &&
        find . -path ./.git -prune -o -type f -exec cksum {} + | LC_ALL=C sort)
}

# ============================================================
# Setup
# ============================================================

echo "[INFO] Temporary directory: $TMP"
TMP_P="$(cd "$TMP" && pwd -P)"

# Scratch main checkout m with the linked worktrees w (branch) and
# wd (detached), fake private files in m and in w.
M="$TMP/m"
W="$TMP/w"
WD="$TMP/wd"
M_P="$TMP_P/m"
W_P="$TMP_P/w"
expect_ok "fixture: scratch main checkout with one commit" eval 'new_ws "$M" && new_repo "$M"'
expect_ok "fixture: linked worktree on a branch" git -C "$M" worktree add -q -b t_wt "$W"
expect_ok "fixture: linked worktree with a detached HEAD" git -C "$M" worktree add -q --detach "$WD"
expect_eq "fixture: w is a linked worktree of m (common git directory)" "$M_P/.git" \
    "$(cd "$W" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
fake_private "$M"
fake_private "$W"
ln -s "$M" "$TMP/m_link"
ln -s "$W" "$TMP/w_link"

# A copy outside git (none of its parents is a work tree).
C="$TMP/c"
C_P="$TMP_P/c"
new_ws "$C"
fake_private "$C"
ln -s "$C" "$TMP/c_link"
C_IN_GIT=0
if git -C "$C" rev-parse --is-inside-work-tree >/dev/null 2>&1 ||
    git -C "$C" rev-parse --git-dir >/dev/null 2>&1; then
    C_IN_GIT=1
fi

MB="$(tree_sum "$M")"
WB="$(tree_sum "$W")"

# ============================================================
# Main Checkout and Linked Worktrees (J1, P1)
# ============================================================

expect_root "main checkout: prints the main checkout root (J1)" "$M" "$M" "$M_P"
expect_root "main checkout, called from a subdirectory: the same root (J1)" "$M/common/scripts" "$M" "$M_P"
expect_root "main checkout, called from outside the workspace: the same root (J1)" "$TMP" "$M" "$M_P"
expect_root "linked worktree: prints the main checkout root (J1, P1)" "$W" "$W" "$M_P"
expect_root "linked worktree, called from a subdirectory: the main checkout root (J1, P1)" \
    "$W/common/scripts" "$W" "$M_P"
expect_root "linked worktree, called from outside the workspace: the main checkout root (J1, P1)" "$TMP" "$W" "$M_P"
expect_root "linked worktree with a detached HEAD: the main checkout root (J1, P1)" "$WD" "$WD" "$M_P"
pr "$M" "$M"; ROOT_M="$(cat "$TMP/pr_out")"
pr "$W" "$W"; ROOT_W="$(cat "$TMP/pr_out")"
expect_eq "main checkout and linked worktree print the same root, the main checkout's (J1, P1)" "$M_P|$M_P" \
    "$ROOT_M|$ROOT_W"
expect_root "main checkout reached through a symbolic link: the physical root (J1)" \
    "$TMP/m_link" "$TMP/m_link" "$M_P"
expect_root "linked worktree reached through a symbolic link: the physical main checkout root (J1)" \
    "$TMP/w_link" "$TMP/w_link" "$M_P"
expect_eq "no run changed a file of the main checkout or of the worktree" "$MB|$WB" \
    "$(tree_sum "$M")|$(tree_sum "$W")"

# ============================================================
# Outside Git (J1, J2)
# ============================================================

if [[ $C_IN_GIT -eq 0 ]]; then
    expect_root "copy outside git: prints its own root (J1, J2)" "$C" "$C" "$C_P"
    expect_root "copy outside git, called from a subdirectory: its own root (J1, J2)" \
        "$C/common/scripts" "$C" "$C_P"
    expect_root "copy outside git reached through a symbolic link: its physical root (J1)" \
        "$TMP/c_link" "$TMP/c_link" "$C_P"
else
    not_tested "copy outside git prints its own root" "the temporary directory is inside a git work tree"
fi
# A workspace path that holds a newline cannot be printed on one line.
NL="$TMP/n_l"$'\n'"x"
new_ws "$NL"
if [[ $C_IN_GIT -eq 0 ]]; then
    expect_refused "copy outside git whose path holds a newline is refused (J1)" "newline" "$NL" "$NL"
else
    not_tested "copy outside git whose path holds a newline" "the temporary directory is inside a git work tree"
fi

# ============================================================
# Git Redirected through the Environment (J1, P1)
# ============================================================
# Each variable is refused with a value that names a real place of
# the scratch repository: in the linked worktree, in the main
# checkout, and in the copy outside git (there a variable could make
# the copy look like a working tree of m). Without the refusal,
# GIT_CEILING_DIRECTORIES would hide the repository of the linked
# worktree and the worktree's own root would come out.

ENV_CASES=(
    "GIT_DIR=$M_P/.git"
    "GIT_COMMON_DIR=$M_P/.git"
    "GIT_WORK_TREE=$W_P"
    "GIT_INDEX_FILE=$TMP_P/index"
    "GIT_NAMESPACE=t_ns"
    "GIT_CEILING_DIRECTORIES=$TMP_P"
    "GIT_CEILING_DIRECTORIES=$W_P:$M_P"
    "GIT_DISCOVERY_ACROSS_FILESYSTEM=1"
    "GIT_OBJECT_DIRECTORY=$M_P/.git/objects"
    "GIT_ALTERNATE_OBJECT_DIRECTORIES=$M_P/.git/objects"
)
i=0
for kv in "${ENV_CASES[@]}"; do
    i=$((i + 1))
    v="${kv%%=*}"
    expect_refused "linked worktree: $v set is refused, no path printed (case $i; J1, P1)" "$v is set" "$W" "$W" "$kv"
    expect_refused "linked worktree, called from a subdirectory: $v set is refused (case $i; J1, P1)" "$v is set" \
        "$W/common/scripts" "$W" "$kv"
    expect_refused "main checkout: $v set is refused, no path printed (case $i; J1, P1)" "$v is set" "$M" "$M" "$kv"
    if [[ $C_IN_GIT -eq 0 ]]; then
        expect_refused "copy outside git: $v set is refused, no path printed (case $i; J1, P1)" "$v is set" "$C" "$C" "$kv"
    fi
done
# Set but empty counts as set (the interface: "also empty").
for v in GIT_DIR GIT_CEILING_DIRECTORIES GIT_WORK_TREE; do
    expect_refused "linked worktree: $v set to the empty value is refused (J1, P1)" "$v is set" "$W" "$W" "$v="
done
pr "$W/common/scripts" "$W" "GIT_CEILING_DIRECTORIES=$W_P"
expect_eq "linked worktree with GIT_CEILING_DIRECTORIES at its root, called from a subdirectory: the worktree's own root is not printed (J1, P1)" "" \
    "$(grep -xF -e "$W_P" -e "$W" "$TMP/pr_out")"
# Control: a git variable that does not redirect git is not refused.
expect_root "linked worktree with GIT_EDITOR, GIT_PAGER, GIT_AUTHOR_NAME and GIT_COMMITTER_NAME set: not refused, the main checkout root (J1)" \
    "$W" "$W" "$M_P" GIT_EDITOR=true GIT_PAGER=cat "GIT_AUTHOR_NAME=RTL Test" "GIT_COMMITTER_NAME=RTL Test"
# No arguments are accepted.
PR_RC=0
(cd "$W" && "$W/common/scripts/private_root.sh" "$W") >"$TMP/pr_out" 2>"$TMP/pr_err" || PR_RC=$?
pr_show
if [[ $PR_RC -eq 1 && ! -s "$TMP/pr_out" ]] && grep -qE '^\[ERROR\] Usage' "$TMP/pr_err"; then
    report ok "an argument is refused, nothing on stdout (J1)"
else
    report fail "an argument is refused, nothing on stdout (J1)"
fi


# ============================================================
# Bare Repositories (J1)
# ============================================================

expect_ok "fixture: bare clone of m with a linked worktree" \
    eval 'git clone -q --bare "$M" "$TMP/bare.git" && git -C "$TMP/bare.git" worktree add -q -b t_bw "$TMP/bw"'
fake_private "$TMP/bw"
expect_refused "linked worktree of a bare repository is refused (J1)" "bare" "$TMP/bw" "$TMP/bw"

# A main repository marked bare (core.bare) with a linked worktree.
MBARE="$TMP/mb"
expect_ok "fixture: main checkout with core.bare true and a linked worktree" \
    eval 'new_ws "$MBARE" && new_repo "$MBARE" && git -C "$MBARE" worktree add -q -b t_wb "$TMP/wb" &&
        git -C "$MBARE" config core.bare true'
expect_refused "linked worktree of a repository with core.bare true is refused (J1)" "" "$TMP/wb" "$TMP/wb"

# ============================================================
# Ambiguous or Unknown Main Checkout (J1)
# ============================================================

# The workspace is a subdirectory of a working tree.
OUTER="$TMP/outer"
expect_ok "fixture: a repository whose working tree holds the workspace in ws/" \
    eval 'new_ws "$OUTER/ws" && new_repo "$OUTER" && git -C "$OUTER" worktree add -q -b t_ow "$TMP/outer_w"'
expect_refused "workspace below the top of a main checkout is refused (J1)" "not the top" "$OUTER/ws" "$OUTER/ws"
expect_refused "workspace below the top of a linked worktree is refused (J1)" "not the top" \
    "$TMP/outer_w/ws" "$TMP/outer_w/ws"

# The main checkout does not hold the workspace: its working tree is
# on an empty orphan branch, the workspace lives only in the linked
# worktree.
ME="$TMP/me"
expect_ok "fixture: main checkout on an empty orphan branch, workspace in a linked worktree" \
    eval 'new_ws "$ME" && new_repo "$ME" && git -C "$ME" worktree add -q -b t_we "$TMP/we" &&
        git -C "$ME" checkout -q --orphan t_empty && git -C "$ME" rm -rqf . &&
        test ! -e "$ME/Makefile" -a ! -e "$ME/common"'
expect_refused "main checkout without the workspace layout is refused (J1)" "workspace layout" "$TMP/we" "$TMP/we"

# The main checkout was moved away: the worktree's git directory link
# dangles. Not to be taken for a copy outside git.
MM="$TMP/mm"
expect_ok "fixture: linked worktree whose main checkout was moved" \
    eval 'new_ws "$MM" && new_repo "$MM" && git -C "$MM" worktree add -q -b t_wm "$TMP/wm" &&
        mv "$MM" "$TMP/mm_moved"'
expect_refused "linked worktree whose main checkout is gone is refused, not taken for a copy (J1)" "" \
    "$TMP/wm" "$TMP/wm"

# Separate git directory (git init --separate-git-dir): the main
# checkout's .git is a file, so neither the main checkout nor its
# linked worktree is accepted (SR-3001: fail closed).
MS="$TMP/ms"
expect_ok "fixture: main checkout with a separate git directory and a linked worktree" \
    eval 'new_ws "$MS" && git init -q --separate-git-dir "$TMP/ms.git" "$MS" && git -C "$MS" add -A &&
        git -C "$MS" commit -q -m "test: scratch" && git -C "$MS" worktree add -q -b t_ws "$TMP/ws2"'
expect_refused "separate git directory: the main checkout is refused (J1, SR-3001)" \
    "is not its own \.git directory" "$MS" "$MS"
expect_refused "separate git directory: the linked worktree is refused (J1, SR-3001)" \
    "is not the \.git directory of a working tree" "$TMP/ws2" "$TMP/ws2"

# A main checkout whose .git is a symbolic link to its git directory:
# refused (SR-3001: only a .git directory that is no link is a main
# checkout).
ML="$TMP/ml"
expect_ok "fixture: main checkout whose .git is a symbolic link to its git directory" \
    eval 'new_ws "$ML" && new_repo "$ML" && mv "$ML/.git" "$TMP/ml_gitdir" && ln -s "$TMP/ml_gitdir" "$ML/.git" &&
        git -C "$ML" rev-parse --git-dir >/dev/null'
expect_refused "main checkout whose .git is a symbolic link is refused (J1, SR-3001)" \
    "is not its own \.git directory" "$ML" "$ML"

# A worktree's .git file rewritten to name another git directory
# (SR-3001): its back-pointer (<git dir>/gitdir) does not name this
# worktree, so the answer is refused, never the other tree.
# (a) The worktree's .git names the main checkout's .git directory.
W_A="$TMP/w_sa"
expect_ok "fixture: linked worktree whose .git file names the main checkout's .git" \
    eval 'git -C "$M" worktree add -q -b t_sa "$W_A" && printf "gitdir: %s\n" "$M_P/.git" >"$W_A/.git"'
expect_refused "linked worktree whose .git file names the main .git is refused, not taken for a main checkout (J1, SR-3001)" \
    "is not its own \.git directory" "$W_A" "$W_A"
# (b) The worktree's .git names the admin directory of a worktree of
# another repository that holds the workspace layout.
XR="$TMP/xr"
W_B="$TMP/w_sb"
expect_ok "fixture: another repository with a linked worktree, and a worktree of m whose .git file names its admin directory" \
    eval 'new_ws "$XR" && new_repo "$XR" && git -C "$XR" worktree add -q -b t_xw "$TMP/xw" &&
        git -C "$M" worktree add -q -b t_sb "$W_B" &&
        printf "gitdir: %s\n" "$(cd "$TMP/xw" && cd "$(git rev-parse --git-dir)" && pwd -P)" >"$W_B/.git"'
expect_refused "linked worktree whose .git file names another repository's worktree is refused, not that repository (J1, SR-3001)" \
    "does not name it back" "$W_B" "$W_B"
expect_root "control: the other repository's own worktree still prints its main checkout (J1)" "$TMP/xw" "$TMP/xw" \
    "$TMP_P/xr"

# ============================================================
# Moved, Copied and Changed Worktrees (J1, SR-3001, CR-3103)
# ============================================================
# Each case is a new linked worktree of m. git still finds the git
# directory of a worktree that was moved by hand (without git
# worktree repair) or copied, but that git directory names the
# former place back: refused. A .git entry that is not a regular
# file (a symbolic link to the git file or to the git directory, an
# empty directory) and a git directory without its gitdir file are
# refused. A gitdir file that holds a path relative to the git
# directory (the form of git 2.48 and later with
# worktree.useRelativePaths) is accepted.

# git_dir_of <worktree>: the physical git directory git uses there.
git_dir_of() { (cd "$1" && cd "$(git rev-parse --git-dir)" && pwd -P); }

expect_ok "fixture: linked worktree moved by hand, git still finds its git directory" \
    eval 'git -C "$M" worktree add -q -b t_mv "$TMP/w_mv" && mv "$TMP/w_mv" "$TMP/w_mv2" &&
        git -C "$TMP/w_mv2" rev-parse --git-dir >/dev/null'
expect_refused "linked worktree moved by hand without git worktree repair is refused (J1, CR-3103)" \
    "does not name it back" "$TMP/w_mv2" "$TMP/w_mv2"
expect_ok "fixture: git worktree repair in the moved worktree" git -C "$TMP/w_mv2" worktree repair
expect_root "control: the moved worktree after git worktree repair prints the main checkout root (J1, CR-3103)" \
    "$TMP/w_mv2" "$TMP/w_mv2" "$M_P"

expect_ok "fixture: copy of a linked worktree (cp -R), git still finds the git directory" \
    eval 'git -C "$M" worktree add -q -b t_cp "$TMP/w_cp" && cp -R "$TMP/w_cp" "$TMP/w_cp2" &&
        git -C "$TMP/w_cp2" rev-parse --git-dir >/dev/null'
expect_refused "copy of a linked worktree is refused (J1, CR-3103)" "does not name it back" "$TMP/w_cp2" "$TMP/w_cp2"
expect_root "control: the original of the copied worktree prints the main checkout root (J1, CR-3103)" \
    "$TMP/w_cp" "$TMP/w_cp" "$M_P"

expect_ok "fixture: linked worktree whose .git is a symbolic link to its git file" \
    eval 'git -C "$M" worktree add -q -b t_gl "$TMP/w_gl" && mv "$TMP/w_gl/.git" "$TMP/w_gl_gitfile" &&
        ln -s "$TMP/w_gl_gitfile" "$TMP/w_gl/.git" && git -C "$TMP/w_gl" rev-parse --git-dir >/dev/null'
expect_refused "linked worktree whose .git is a symbolic link to its git file is refused (J1, CR-3103)" \
    "is not a regular file" "$TMP/w_gl" "$TMP/w_gl"

expect_ok "fixture: linked worktree whose .git is a symbolic link to its git directory" \
    eval 'git -C "$M" worktree add -q -b t_gd "$TMP/w_gd" && T_GD="$(git_dir_of "$TMP/w_gd")" &&
        rm "$TMP/w_gd/.git" && ln -s "$T_GD" "$TMP/w_gd/.git" &&
        test "$(git_dir_of "$TMP/w_gd")" = "$T_GD"'
expect_refused "linked worktree whose .git is a symbolic link to its git directory is refused (J1, CR-3103)" \
    "is not a regular file" "$TMP/w_gd" "$TMP/w_gd"

expect_ok "fixture: linked worktree whose .git file was replaced by an empty directory" \
    eval 'git -C "$M" worktree add -q -b t_ge "$TMP/w_ge" && rm "$TMP/w_ge/.git" && mkdir "$TMP/w_ge/.git"'
if [[ $C_IN_GIT -eq 0 ]]; then
    expect_refused "linked worktree whose .git is an empty directory is refused, not taken for a copy outside git (J1, CR-3103)" \
        "git cannot tell the working tree of the workspace, but .*/w_ge/\.git exists" "$TMP/w_ge" "$TMP/w_ge"
else
    expect_refused "linked worktree whose .git is an empty directory is refused (J1, CR-3103)" "" "$TMP/w_ge" "$TMP/w_ge"
fi

expect_ok "fixture: linked worktree whose git directory has no gitdir file, git still finds it" \
    eval 'git -C "$M" worktree add -q -b t_ng "$TMP/w_ng" && rm "$(git_dir_of "$TMP/w_ng")/gitdir" &&
        git -C "$TMP/w_ng" rev-parse --git-dir >/dev/null'
expect_refused "linked worktree whose git directory has no gitdir file is refused (J1, CR-3103)" \
    "does not name it back" "$TMP/w_ng" "$TMP/w_ng"

# <common>/worktrees/<id>/../../../.. is the directory that holds m.
expect_ok "fixture: linked worktree whose gitdir file holds a path relative to the git directory" \
    eval 'git -C "$M" worktree add -q -b t_rel "$TMP/w_rel" &&
        printf "%s\n" "../../../../w_rel/.git" >"$(git_dir_of "$TMP/w_rel")/gitdir"'
expect_root "linked worktree with a relative gitdir file prints the main checkout root (J1, CR-3103)" \
    "$TMP/w_rel" "$TMP/w_rel" "$M_P"
expect_ok "fixture: linked worktree whose .git file and gitdir file both hold relative paths" \
    eval 'git -C "$M" worktree add -q -b t_rel2 "$TMP/w_rel2" && T_RD="$(git_dir_of "$TMP/w_rel2")" &&
        printf "%s\n" "../../../../w_rel2/.git" >"$T_RD/gitdir" &&
        printf "gitdir: ../m/.git/worktrees/%s\n" "${T_RD##*/}" >"$TMP/w_rel2/.git" &&
        test "$(git_dir_of "$TMP/w_rel2")" = "$T_RD"'
expect_root "linked worktree with relative .git and gitdir files prints the main checkout root (J1, CR-3103)" \
    "$TMP/w_rel2" "$TMP/w_rel2" "$M_P"
expect_root "the relative form called from a subdirectory: the main checkout root (J1, CR-3103)" \
    "$TMP/w_rel2/common/scripts" "$TMP/w_rel2" "$M_P"

# ============================================================
# Git Not Usable (J1)
# ============================================================
# A git command that fails stops the script: never a root taken
# from a guess.

mkdir -p "$TMP/badgit"
printf '#!/bin/sh\necho "fatal: stand-in failure" >&2\nexit 128\n' > "$TMP/badgit/git"
chmod +x "$TMP/badgit/git"
expect_refused "linked worktree with a failing git is refused (J1)" "" "$W" "$W" "PATH=$TMP/badgit:$PATH"
expect_refused "main checkout with a failing git is refused (J1)" "" "$M" "$M" "PATH=$TMP/badgit:$PATH"

# ============================================================
# No File below a Private Tree Is Read (J1)
# ============================================================

if [[ "$(id -u)" == 0 ]]; then
    not_tested "private trees not readable: root reads them anyway" "running as root"
else
    chmod 000 "$M/src/hdl/private" "$W/src/hdl/private"
    expect_root "main checkout with an unreadable src/hdl/private: the same root (J1)" "$M" "$M" "$M_P"
    expect_root "linked worktree with unreadable private trees (its own and the main one): the main checkout root (J1)" \
        "$W" "$W" "$M_P"
    if [[ $C_IN_GIT -eq 0 ]]; then
        chmod 000 "$C/src/hdl/private"
        expect_root "copy outside git with an unreadable src/hdl/private: its own root (J1)" "$C" "$C" "$C_P"
        chmod 755 "$C/src/hdl/private"
    fi
    chmod 755 "$M/src/hdl/private" "$W/src/hdl/private"
fi
expect_eq "no run changed a file of the main checkout or of the worktree (end)" "$MB|$WB" \
    "$(tree_sum "$M")|$(tree_sum "$W")"

# ============================================================
# One Place for Each Decision (P1, J1, J9: CR-2203)
# ============================================================
# Static checks of the workspace scripts under test (no HDL is
# read): only private_root.sh asks git where the common git
# directory is; its callers name it; the ai and private-tree checks
# of lint and simulation exist in one sourced file.

# active_files <fixed text> <file...>: the files whose lines outside
# comments hold the text, as names.
active_files() {
    local t="$1" f
    shift
    for f in "$@"; do
        if grep -v '^[[:space:]]*#' "$f" | grep -F -- "$t" >/dev/null; then echo "${f##*/}"; fi
    done
}
SCRIPTS=()
for f in "$RTL_ROOT"/common/scripts/*.sh "$RTL_ROOT"/common/make/*.mk "$RTL_ROOT/Makefile"; do
    case "${f##*/}" in test_*) continue ;; esac
    SCRIPTS+=("$f")
done
expect_eq "only private_root.sh asks git for the common git directory (P1, J1)" "private_root.sh" \
    "$(active_files 'git-common-dir' "${SCRIPTS[@]}" | tr '\n' ' ' | sed 's/ $//')"
expect_eq "create_project.sh, ip.mk, ip_private.sh, private_paths.sh and run_encrypt.sh call private_root.sh (J1, K, S1)" \
    "create_project.sh ip.mk ip_private.sh private_paths.sh run_encrypt.sh" \
    "$(for f in "${SCRIPTS[@]}"; do
        grep -v '^[[:space:]]*#' "$f" | grep -E '(^|[^A-Za-z0-9_])private_root\.sh' >/dev/null && echo "${f##*/}"; done |
        grep -vx 'private_root\.sh' | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
expect_eq "run_lint.sh and run_sim.sh source private_paths.sh (J9, CR-2203)" "run_lint.sh run_sim.sh" \
    "$(for f in "${SCRIPTS[@]}"; do
        grep -qE '^[[:space:]]*(source|\.)[[:space:]].*private_paths\.sh' "$f" && echo "${f##*/}"; done |
        LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
expect_eq "the ai decision (by kind value or by place) exists in one script, private_paths.sh (J9, CR-2203)" \
    "private_paths.sh" "$(active_files 'below ip_projects/ai/ (HDL_KIND' "${SCRIPTS[@]}" | tr '\n' ' ' | sed 's/ $//')"
expect_eq "the private-tree test (in_private) is defined in one script, private_paths.sh (J9, CR-2203)" \
    "private_paths.sh" \
    "$(for f in "${SCRIPTS[@]}"; do
        grep -qE '^[[:space:]]*(function[[:space:]]+)?in_private[[:space:]]*(\(\))?[[:space:]]*\{?[[:space:]]*$' "$f" &&
            echo "${f##*/}"; done | tr '\n' ' ' | sed 's/ $//')"
expect_eq "the worktree file check (J5) exists in one script, private_paths.sh (J9, CR-2203)" "private_paths.sh" \
    "$(active_files 'holds a file or a symbolic link' "${SCRIPTS[@]}" | tr '\n' ' ' | sed 's/ $//')"

# ============================================================
# Summary
# ============================================================

echo
echo "Private Root Test: $PASS passed, $FAIL failed, $SKIP not tested"
if (( FAIL > 0 )); then
    exit 1
fi
