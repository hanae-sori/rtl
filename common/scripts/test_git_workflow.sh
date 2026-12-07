#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Workspace Git Workflow Regression Test
# ============================================================
# Runs the Makefile git-* targets and the Git hooks in a
# temporary repository with a local bare remote. The real
# workspace repository and its remotes are never touched.
# ip_projects/ is an ordinary directory of the one repository:
# REPO= and NAME= have no effect, and a nested repository below
# it is never used.
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tool in git make; do
    command -v "$tool" >/dev/null 2>&1 ||
        { echo "[ERROR] $tool not found."; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_git_test.XXXXXX")" ||
    { echo "[ERROR] Cannot create a temporary directory."; exit 1; }
cleanup() {
    if [[ -n "$TMP" && -d "$TMP" ]]; then
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT

# Isolate the test from the user's Git configuration and from
# variables that redirect Git to another repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
      GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_NAMESPACE \
      GIT_CEILING_DIRECTORIES MSG FORCE NAME
# Variables of make ip (exported by the root Makefile) and of a
# parent make (CR-B-004).
unset CATEGORY KIND PART BOARD MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
export HOME="$TMP/home"
export GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
git config --global user.name "RTL Test"
git config --global user.email "rtl-test@example.invalid"
git config --global init.defaultBranch main
git config --global advice.detachedHead false

REMOTE="$TMP/remote.git"
WORK="$TMP/work"
OTHER="$TMP/other"
OUT="$TMP/out.txt"
TODAY_BRANCH="develop/develop_$(date +%Y%m%d)"

PASS=0
FAIL=0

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

# expect_ok <name> <command...>
expect_ok() {
    local name="$1"; shift
    if "$@" >"$OUT" 2>&1; then report ok "$name"; else report fail "$name"; fi
}

# expect_fail <name> <output pattern> <command...>
expect_fail() {
    local name="$1" pattern="$2"; shift 2
    if "$@" >"$OUT" 2>&1; then
        report fail "$name (unexpected success)"
    elif ! grep -qE "$pattern" "$OUT"; then
        report fail "$name (message '$pattern' not found)"
    else
        report ok "$name"
    fi
}

# expect_eq <name> <expected> <actual>
expect_eq() {
    printf 'expected: %s\nactual  : %s\n' "$2" "$3" >"$OUT"
    if [[ "$2" == "$3" ]]; then report ok "$1"; else report fail "$1"; fi
}

w() { git -C "$WORK" "$@"; }
o() { git -C "$OTHER" "$@"; }
mk() { make -C "$WORK" --no-print-directory "$@"; }

# Advance origin/main from a second clone without hooks.
advance_remote_main() {
    echo "$1" >> "$OTHER/remote_change.txt"
    o add -A
    o commit -qm "chore: remote change $1"
    o push -q origin main
}

# ============================================================
# Setup
# ============================================================

echo "[INFO] Temporary repository: $TMP"

git init -q --bare "$REMOTE"
git -C "$REMOTE" symbolic-ref HEAD refs/heads/main

mkdir -p "$WORK"
cp "$RTL_ROOT/Makefile" "$RTL_ROOT/.gitignore" "$WORK/"
cp -R "$RTL_ROOT/common" "$WORK/"
w init -q
w symbolic-ref HEAD refs/heads/main
w add -A
w commit -qm "chore: initial test workspace"
w remote add origin "$REMOTE"
w push -q -u origin main

git clone -q "$REMOTE" "$OTHER"

# ============================================================
# Hook Installation
# ============================================================

expect_ok "hooks-status before install is INACTIVE" \
    bash -c 'make -C "$1" --no-print-directory git-hooks-status | grep -q "Hook Status: INACTIVE"' _ "$WORK"
expect_ok "git-hooks-install" mk git-hooks-install
expect_eq "core.hooksPath set" "common/hooks" "$(w config --get core.hooksPath)"
expect_ok "hooks-status after install is ACTIVE" \
    bash -c 'make -C "$1" --no-print-directory git-hooks-status | grep -q "Hook Status: ACTIVE"' _ "$WORK"

w config core.hooksPath /some/other/hooks
expect_fail "install refuses other hooksPath without FORCE" "FORCE=1" mk git-hooks-install
expect_ok "install replaces other hooksPath with FORCE=1" mk git-hooks-install FORCE=1
expect_eq "core.hooksPath restored" "common/hooks" "$(w config --get core.hooksPath)"

w config --unset core.hooksPath
printf '#!/bin/sh\nexit 0\n' > "$WORK/.git/hooks/pre-commit"
chmod +x "$WORK/.git/hooks/pre-commit"
expect_fail "install refuses active .git/hooks without FORCE" "will be disabled" mk git-hooks-install
expect_ok "install with FORCE=1 over .git/hooks" mk git-hooks-install FORCE=1
rm -f "$WORK/.git/hooks/pre-commit"

# ============================================================
# main Protection
# ============================================================

echo "main change" >> "$WORK/main_change.txt"
w add -A
expect_fail "pre-commit blocks git commit on main" "Direct commits on main" \
    w commit -m "feat: direct main commit"
expect_fail "git-commit target blocks main" "not allowed" \
    mk git-commit MSG="feat: direct main commit"
w reset -q --hard HEAD
rm -f "$WORK/main_change.txt"

w commit -q --no-verify --allow-empty -m "chore: local-only main commit"
expect_fail "pre-push blocks git push to main" "Direct push to main" \
    w push origin main
expect_eq "remote main unchanged" "$(w rev-parse origin/main)" \
    "$(git -C "$REMOTE" rev-parse main)"
expect_fail "git-push target blocks main" "not allowed" mk git-push
w reset -q --hard origin/main

expect_ok "git fetch allowed on main" w fetch origin
advance_remote_main 1
expect_ok "git pull --ff-only allowed on main" w pull -q --ff-only
expect_eq "main pulled to origin/main" "$(git -C "$REMOTE" rev-parse main)" \
    "$(w rev-parse main)"

# ============================================================
# Development Branch
# ============================================================

echo "dirty" > "$WORK/dirty.txt"
expect_fail "git-new-branch refuses dirty tree" "uncommitted changes" mk git-new-branch
rm -f "$WORK/dirty.txt"

expect_ok "git-new-branch creates today's branch" mk git-new-branch
expect_eq "on today's branch" "$TODAY_BRANCH" "$(w symbolic-ref --short HEAD)"
expect_eq "branch based on origin/main" "$(w rev-parse origin/main)" "$(w rev-parse HEAD)"
expect_ok "git-new-branch again stays on branch" \
    bash -c 'make -C "$1" --no-print-directory git-new-branch | grep -q "Already on"' _ "$WORK"
w switch -q main
expect_ok "git-new-branch reuses existing branch" \
    bash -c 'make -C "$1" --no-print-directory git-new-branch | grep -q "Switching to existing"' _ "$WORK"
expect_eq "back on today's branch" "$TODAY_BRANCH" "$(w symbolic-ref --short HEAD)"

expect_fail "git-commit refuses empty change set" "Nothing to commit" \
    mk git-commit MSG="feat: nothing"

echo "feature" > "$WORK/feature.txt"
expect_fail "git-commit requires MSG" "MSG is required" mk git-commit
expect_fail "git-commit rejects bad message" "must start with" \
    mk git-commit MSG="added feature"

mkdir -p "$WORK/local"
echo "secret" > "$WORK/local/env.sh"
w add -f local/env.sh
expect_fail "git-commit refuses force-added local/ file" "must not be tracked" \
    mk git-commit MSG="feat: add feature"
w rm -q --cached local/env.sh

expect_ok "git-commit commits on develop" mk git-commit MSG="feat(test): add feature"
expect_eq "commit message" "feat(test): add feature" "$(w log -1 --format=%s)"
expect_eq "local/ not committed" "" "$(w ls-files local)"

expect_ok "git-changes runs" mk git-changes
expect_ok "git-push pushes develop" mk git-push
expect_eq "upstream configured" "origin/$TODAY_BRANCH" \
    "$(w rev-parse --abbrev-ref --symbolic-full-name '@{u}')"
expect_eq "remote develop updated" "$(w rev-parse HEAD)" \
    "$(git -C "$REMOTE" rev-parse "$TODAY_BRANCH")"

expect_fail "pre-push blocks HEAD:main from develop" "Direct push to main" \
    w push origin HEAD:main

# ============================================================
# main Synchronization
# ============================================================

advance_remote_main 2
expect_ok "git-sync on develop" mk git-sync
expect_eq "local main fast-forwarded" "$(git -C "$REMOTE" rev-parse main)" \
    "$(w rev-parse main)"
expect_eq "develop branch unchanged" "$TODAY_BRANCH" "$(w symbolic-ref --short HEAD)"
expect_ok "git-sync when up to date" \
    bash -c 'make -C "$1" --no-print-directory git-sync | grep -q "up to date"' _ "$WORK"

w switch -q main
advance_remote_main 3
expect_ok "git-sync on main" mk git-sync
expect_eq "checked-out main fast-forwarded" "$(git -C "$REMOTE" rev-parse main)" \
    "$(w rev-parse HEAD)"

w commit -q --no-verify --allow-empty -m "chore: diverging local commit"
advance_remote_main 4
expect_fail "git-sync refuses diverged main" "Fast-forward is not possible" mk git-sync
w reset -q --hard origin/main

# ============================================================
# One Repository (REPO= and NAME= Ignored)
# ============================================================
# ip_projects/ is an ordinary directory of the workspace
# repository. REPO= has no effect for any value: the git-*
# targets act on the workspace repository, never on a nested
# repository below it (as in a checkout from before the move to
# one repository). git-new-branch ignores NAME; only develop
# branches commit and push, also for an <ip_name> branch.

# Messages of the removed second-repository mode.
OLD_MSGS='Unsupported REPO|Unsupported repository location|Invalid IP project name|IP project directory not found|NAME is required|REPO=ip_projects|not an IP project branch|Changes outside|behind origin/main'
LAST="$TMP/last_output.txt"

# no_old_msgs <log>: <log> has none of the removed messages.
no_old_msgs() {
    if grep -E -- "$OLD_MSGS" "$1"; then echo "removed message printed"; return 1; fi
}

# ws_status <make arguments...>: git-status shows the workspace
# repository (branch main), not the nested one, and no removed
# message.
ws_status() {
    local rc=0
    mk git-status "$@" >"$LAST" 2>&1 || { echo "git-status failed"; rc=1; }
    cat "$LAST"
    grep -q '^## main' "$LAST" || { echo "workspace branch main not shown"; rc=1; }
    if grep -q 'nested_branch' "$LAST"; then echo "nested repository shown"; rc=1; fi
    no_old_msgs "$LAST" || rc=1
    return $rc
}

# A nested repository at ip_projects/ on branch nested_branch.
NESTED="$WORK/ip_projects"
mkdir -p "$NESTED/demo_ip"
echo "nested" >"$NESTED/demo_ip/notes.txt"
git -C "$NESTED" init -q
git -C "$NESTED" symbolic-ref HEAD refs/heads/nested_branch
git -C "$NESTED" add -A
git -C "$NESTED" commit -qm "chore: nested repository"
NESTED_HEAD="$(git -C "$NESTED" rev-parse HEAD)"

expect_ok "git-status without REPO shows the workspace repository" ws_status
for r in ip_projects other ../other "$NESTED" ""; do
    expect_ok "git-status REPO='${r#"$WORK"/}' shows the workspace repository" ws_status REPO="$r"
done
expect_ok "git-status with RTL_GIT_ROOT set shows the workspace repository" \
    env RTL_GIT_ROOT="$NESTED" bash -c 'make -C "$1" --no-print-directory git-status | grep -q "^## main"' _ "$WORK"
expect_ok "git-hooks-status REPO=ip_projects reports the workspace hooks" \
    bash -c 'make -C "$1" --no-print-directory git-hooks-status REPO=ip_projects | grep -q "Hook Status: ACTIVE"' _ "$WORK"
expect_ok "git-hooks-install REPO=ip_projects FORCE=1" mk git-hooks-install REPO=ip_projects FORCE=1
expect_eq "  workspace core.hooksPath" "common/hooks" "$(w config --get core.hooksPath)"
expect_eq "  nested repository has no core.hooksPath" "" \
    "$(git -C "$NESTED" config --get core.hooksPath)"
expect_eq "nested repository HEAD unchanged" "$NESTED_HEAD" "$(git -C "$NESTED" rev-parse HEAD)"
expect_eq "nested repository branch unchanged" "nested_branch" \
    "$(git -C "$NESTED" symbolic-ref --short HEAD)"
rm -rf "$WORK/ip_projects"

# On main: the workspace main is refused, with no REPO= hint.
mkdir -p "$WORK/ip_projects/demo_ip"
echo "x" >"$WORK/ip_projects/demo_ip/notes.txt"
expect_fail "git-commit REPO=ip_projects on main refused (workspace main)" \
    "Direct commit and push on main are not allowed\. Run 'make git-new-branch'\." \
    mk git-commit REPO=ip_projects MSG="feat: on main"
cp "$OUT" "$LAST"
expect_ok "  main refusal: no removed message" no_old_msgs "$LAST"
expect_eq "  main refusal: no commit" "$(w rev-parse origin/main)" "$(w rev-parse HEAD)"
rm -rf "$WORK/ip_projects"

# git-new-branch ignores NAME (and REPO).
for args in "REPO=ip_projects NAME=demo_ip" "NAME=missing_ip" "NAME=demo_ip/sub" \
    "NAME=$TODAY_BRANCH" "REPO=other"; do
    # shellcheck disable=SC2086
    expect_ok "git-new-branch $args" mk git-new-branch $args
    cp "$OUT" "$LAST"
    expect_ok "  $args: no removed message" no_old_msgs "$LAST"
    expect_eq "  $args: on today's develop branch" "$TODAY_BRANCH" "$(w symbolic-ref --short HEAD)"
done
expect_eq "git-new-branch created no IP branch" "" \
    "$(w for-each-ref --format='%(refname:short)' refs/heads | grep -vxF -e main -e "$TODAY_BRANCH")"

# IP projects are committed and pushed with the workspace.
mkdir -p "$WORK/ip_projects/demo_ip/src/tb" "$WORK/ip_projects/demo_ip/docs" \
    "$WORK/ip_projects/other_ip/docs"
: >"$WORK/ip_projects/.gitkeep"
echo "PROJECT_NAME := demo_ip" >"$WORK/ip_projects/demo_ip/Makefile"
echo "# demo_ip" >"$WORK/ip_projects/demo_ip/docs/SPEC.md"
echo "# other_ip" >"$WORK/ip_projects/other_ip/docs/SPEC.md"
printf '%s\n' "// Engineer     : <engineer>" '`timescale 1ns/1ps' 'module tb_demo; endmodule' \
    >"$WORK/ip_projects/demo_ip/src/tb/tb_demo.sv"
expect_ok "git-commit REPO=ip_projects commits two IP projects to the workspace" \
    mk git-commit REPO=ip_projects MSG="feat: add IP projects"
cp "$OUT" "$LAST"
expect_ok "  no removed message (no project scope check)" no_old_msgs "$LAST"
expect_eq "  workspace commit message" "feat: add IP projects" "$(w log -1 --format=%s)"
expect_eq "  files of both IP projects committed" \
    "$(printf '%s\n' ip_projects/.gitkeep ip_projects/demo_ip/Makefile \
        ip_projects/demo_ip/docs/SPEC.md ip_projects/demo_ip/src/tb/tb_demo.sv \
        ip_projects/other_ip/docs/SPEC.md)" \
    "$(w diff-tree -r -z --no-commit-id --name-only --no-renames HEAD | tr '\0' '\n' | LC_ALL=C sort)"
expect_ok "git-push REPO=ip_projects pushes the workspace branch" mk git-push REPO=ip_projects
expect_eq "  remote develop branch updated" "$(w rev-parse HEAD)" \
    "$(git -C "$REMOTE" rev-parse "$TODAY_BRANCH")"

# An <ip_name> branch is not a development branch.
DEMO_MSG="Branch 'demo_ip' is not a development branch \(develop/develop_YYYYMMDD\)\."
w switch -q -c demo_ip
echo "x" >>"$WORK/ip_projects/demo_ip/docs/SPEC.md"
DEMO_HEAD="$(w rev-parse HEAD)"
expect_fail "git-commit refuses the IP branch demo_ip" "$DEMO_MSG" \
    mk git-commit MSG="feat: on an IP branch"
expect_fail "git-commit REPO=ip_projects refuses the IP branch demo_ip" "$DEMO_MSG" \
    mk git-commit REPO=ip_projects MSG="feat: on an IP branch"
expect_eq "  no commit on demo_ip" "$DEMO_HEAD" "$(w rev-parse HEAD)"
w reset -q --hard HEAD
expect_fail "git-push refuses the IP branch demo_ip" "$DEMO_MSG" mk git-push
expect_fail "git-push REPO=ip_projects refuses the IP branch demo_ip" "$DEMO_MSG" \
    mk git-push REPO=ip_projects
expect_eq "  demo_ip not on the remote" "" "$(git -C "$REMOTE" branch --list demo_ip)"
w switch -q "$TODAY_BRANCH"
w branch -q -D demo_ip
expect_eq "workspace tree clean after the one-repository checks" "" "$(w status --porcelain)"

# ============================================================
# RTL Header Engineer Check (git-commit)
# ============================================================
# HDL files (.sv .svh .v .vh) of the one repository, ip_projects/
# included, must use the <engineer> placeholder in the header
# Engineer line.

REAL_NAME="Jane Q Realname"
# HDL files outside the HDL places are refused (protected paths,
# below); the Engineer checks therefore use a testbench place.
CHK="src/tb/common/hdl_check"
w switch -q "$TODAY_BRANCH"
CHK_BASE="$(w rev-parse HEAD)"

# hdl <path> <header line>: write an HDL file with the line.
hdl() {
    mkdir -p "$(dirname "$WORK/$1")"
    printf '%s\n' "$2" '`timescale 1ns/1ps' 'module m; endmodule' >"$WORK/$1"
}

# Drop the test files and return to the last accepted commit.
chk_restore() {
    rm -rf "$WORK/$CHK"
    w reset -q --hard "$CHK_BASE"
}

# commit_refused <path...>: git-commit fails with a hint to the
# header rules, lists every path, never prints the name, and
# leaves HEAD unchanged.
commit_refused() {
    local head path rc=0 log="$TMP/commit_refused.txt"
    head="$(w rev-parse HEAD)"
    if mk git-commit MSG="feat: engineer check" >"$log" 2>&1; then
        echo "unexpected success"; rc=1
    fi
    cat "$log"
    grep -qE 'rtl-header|DESIGN_RULES' "$log" ||
        { echo "no rtl-header/DESIGN_RULES hint"; rc=1; }
    for path in "$@"; do
        grep -qF -- "$path" "$log" || { echo "path not listed: $path"; rc=1; }
    done
    if grep -qF -- "$REAL_NAME" "$log"; then echo "engineer name printed"; rc=1; fi
    [[ "$(w rev-parse HEAD)" == "$head" ]] || { echo "HEAD changed"; rc=1; }
    return $rc
}

# commit_accepted <message>: git-commit succeeds with <message>.
commit_accepted() {
    mk git-commit MSG="$1" || return 1
    [[ "$(w log -1 --format=%s)" == "$1" ]] ||
        { echo "last commit: $(w log -1 --format=%s)"; return 1; }
}

hdl "$CHK/placeholder.sv" "// Engineer     : <engineer>"
expect_ok "git-commit accepts the <engineer> placeholder" \
    commit_accepted "feat: placeholder header"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

hdl "$CHK/tabs.svh" "$(printf '//\tEngineer\t:\t<engineer>\t')"
expect_ok "git-commit accepts placeholder with tabs (.svh)" \
    commit_accepted "feat: placeholder with tabs"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

hdl "$CHK/crlf.v" $'// Engineer     : <engineer>\r'
expect_ok "git-commit accepts placeholder with CR (.v)" \
    commit_accepted "feat: placeholder with CR"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

hdl "$CHK/tight.vh" "//Engineer:<engineer>"
expect_ok "git-commit accepts placeholder without spaces (.vh)" \
    commit_accepted "feat: placeholder without spaces"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

hdl "$CHK/no_header.sv" "// Engineering notes: see docs"
expect_ok "git-commit accepts HDL without an Engineer line" \
    commit_accepted "feat: HDL without engineer line"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

mkdir -p "$WORK/$CHK"
printf '// Engineer     : %s\n' "$REAL_NAME" >"$WORK/$CHK/notes.md"
printf '// Engineer     : %s\n' "$REAL_NAME" >"$WORK/$CHK/notes.txt"
expect_ok "git-commit does not check non-HDL files" \
    commit_accepted "docs: notes with engineer line"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

hdl "$CHK/real.sv" "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses a real name (.sv)" commit_refused "$CHK/real.sv"
chk_restore

hdl "$CHK/real_tabs.sv" "$(printf '//\tEngineer\t:\t%s\t' "$REAL_NAME")"
expect_ok "git-commit refuses a real name with tabs" commit_refused "$CHK/real_tabs.sv"
chk_restore

hdl "$CHK/real_crlf.sv" "// Engineer     : $REAL_NAME"$'\r'
expect_ok "git-commit refuses a real name with CR" commit_refused "$CHK/real_crlf.sv"
chk_restore

hdl "$CHK/inc/defs.svh" "// Engineer     : $REAL_NAME"
hdl "$CHK/legacy.v" "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses real names in .svh and .v" \
    commit_refused "$CHK/inc/defs.svh" "$CHK/legacy.v"
chk_restore

hdl "$CHK/defs.vh" "//Engineer:$REAL_NAME"
expect_ok "git-commit refuses a real name (.vh)" commit_refused "$CHK/defs.vh"
chk_restore

hdl "$CHK/my module.sv" "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses a real name in a file with a space" \
    commit_refused "$CHK/my module.sv"
chk_restore

hdl "$CHK/$(printf 't\303\253st').sv" "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses a real name in a non-ASCII file name" \
    commit_refused "$CHK/$(printf 't\303\253st').sv"
chk_restore

mkdir -p "$WORK/$CHK"
printf '%s\n' "// Engineer     : <engineer>" "// Engineer     : $REAL_NAME" \
    'module m; endmodule' >"$WORK/$CHK/two_lines.sv"
expect_ok "git-commit refuses a second Engineer line with a name" \
    commit_refused "$CHK/two_lines.sv"
chk_restore

hdl "$CHK/extra.sv" "// Engineer     : <engineer> $REAL_NAME"
expect_ok "git-commit refuses text after the placeholder" commit_refused "$CHK/extra.sv"
chk_restore

hdl "$CHK/empty.sv" "// Engineer     :"
expect_ok "git-commit refuses an empty Engineer value" commit_refused "$CHK/empty.sv"
chk_restore

hdl "$CHK/case.sv" "// Engineer     : <Engineer>"
expect_ok "git-commit refuses a placeholder in another case" commit_refused "$CHK/case.sv"
chk_restore

hdl "$CHK/staged.sv" "// Engineer     : <engineer>"
w add "$CHK/staged.sv"
hdl "$CHK/staged.sv" "// Engineer     : $REAL_NAME"
expect_ok "git-commit checks the working tree, not only the index" \
    commit_refused "$CHK/staged.sv"
chk_restore

# Tracked files with a real name, committed without make
# git-commit (e.g. from before the check existed).
for f in legacy_a legacy_b legacy_c; do
    hdl "$CHK/$f.sv" "// Engineer     : $REAL_NAME"
done
w add "$CHK"
w commit -qm "chore: legacy headers"
CHK_BASE="$(w rev-parse HEAD)"

echo "// change" >>"$WORK/$CHK/legacy_a.sv"
expect_ok "git-commit refuses a modified file with a real name" \
    commit_refused "$CHK/legacy_a.sv"
chk_restore

w mv "$CHK/legacy_c.sv" "$CHK/renamed_c.sv"
expect_ok "git-commit refuses a renamed file with a real name" \
    commit_refused "$CHK/renamed_c.sv"
chk_restore

rm -f "$WORK/$CHK/legacy_a.sv"
expect_ok "git-commit allows deleting a file with a real name" \
    commit_accepted "refactor: remove legacy header a"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

w rm -q "$CHK/legacy_b.sv"
expect_ok "git-commit allows a staged deletion of a file with a real name" \
    commit_accepted "refactor: remove legacy header b"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

expect_eq "workspace tree clean after the engineer checks" "" "$(w status --porcelain)"

# ip_projects/ is checked like every other directory.
IPT=ip_projects/demo_ip/src/tb
hdl "$IPT/real_tb.sv" "// Engineer     : $REAL_NAME"
hdl "$IPT/include/real_tb.svh" "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses real names in ip_projects/<ip>/src/tb" \
    commit_refused "$IPT/real_tb.sv" "$IPT/include/real_tb.svh"
expect_ok "  ip_projects refusal: no removed message" no_old_msgs "$TMP/commit_refused.txt"
rm -rf "$WORK/$IPT/real_tb.sv" "$WORK/$IPT/include"; chk_restore
hdl "$IPT/real_r.sv" "// Engineer     : $REAL_NAME"
expect_fail "git-commit REPO=ip_projects refuses a real name in ip_projects/" \
    "rtl-header|DESIGN_RULES" mk git-commit REPO=ip_projects MSG="feat: name"
expect_eq "  no commit" "$CHK_BASE" "$(w rev-parse HEAD)"
rm -f "$WORK/$IPT/real_r.sv"; chk_restore
hdl "$IPT/tb_ph.sv" "// Engineer     : <engineer>"
expect_ok "git-commit accepts the placeholder in ip_projects/<ip>/src/tb" \
    commit_accepted "test: demo testbench with placeholder"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore
expect_eq "workspace tree clean after the ip_projects engineer checks" "" "$(w status --porcelain)"

# ============================================================
# Source Tree Tracking (workspace .gitignore)
# ============================================================
# What may not be read is not tracked (DESIGN_RULES Source
# Tree): below the workspace src/hdl only the language
# directories import/v_src/, import/vhd_src/, ai/v_src/, and
# ai/vhd_src/ (as a whole, A5) and the .gitkeep files of import/
# and ai/ are tracked; the earlier layout <kind>/<name>/<lang>/ and
# files directly below a kind are not; src/hdl/private/ is not
# part of the repository at all, not even its .gitkeep (R1);
# below a system project's src/hdl only HDL files in
# the language directories of instance/; below an IP project's
# src/hdl only .gitkeep files. The root .gitignore alone gives
# this, also for a project without its own .gitignore. Generated
# paths of IP projects (vivado/build, src/hdl/enc, report logs)
# are ignored; their tb, docs, and Makefile are tracked.
# git-commit (git add -A) therefore never stages a file of
# private/ or a misplaced one.

TRK_BASE="$(w rev-parse HEAD)"

# ign_matrix <name> <yes|no> <path...>: the workspace .gitignore
# ignores (yes) or does not ignore (no) each untracked path. Any
# other exit status of check-ignore fails the row.
ign_matrix() {
    local name="$1" want="$2" p got rc wrong=""
    shift 2
    for p in "$@"; do
        rc=0
        w check-ignore -q "$p" >/dev/null 2>&1 || rc=$?
        case "$rc" in
            0) got=yes ;;
            1) got=no ;;
            *) wrong="$wrong $p(check-ignore exit $rc)"; continue ;;
        esac
        [[ "$got" == "$want" ]] || wrong="$wrong $p"
    done
    expect_eq "$name" "" "$wrong"
}

trk_restore() {
    rm -rf "$WORK/src" "$WORK/projects" "$WORK/ip_projects"
    w reset -q --hard "$TRK_BASE"
}

# mk_src <path> <line>: write a one-line file.
mk_src() { mkdir -p "$(dirname "$WORK/$1")"; printf '%s\n' "$2" >"$WORK/$1"; }
# mk_keep <path>: an empty .gitkeep file.
mk_keep() { mkdir -p "$(dirname "$WORK/$1")"; : >"$WORK/$1"; }

H=src/hdl
ign_matrix "tracking: private/ ignored (also common/)" yes \
    $H/private/t_ip/v_src/a.sv $H/private/t_ip/v_src/include/a.svh $H/private/t_ip/vhd_src/a.vhd \
    $H/private/t_ip/v_src/sub/b.v $H/private/common/v_src/include/rtl_defs.svh \
    $H/private/common/v_src/rst_sync.sv $H/private/t_ip/notes.txt $H/private/t_ip/v_src/NOTES
ign_matrix "tracking: private/ ignored in the new layout, shared code included (A5, B4)" yes \
    $H/private/v_src/cpu/t_ip/a.sv $H/private/v_src/cpu/t_ip/include/a.svh \
    $H/private/vhd_src/bus/t_ip/a.vhd $H/private/v_src/mem/t_ip/sub/b.v \
    $H/private/v_src/common/include/rtl_defs.svh $H/private/v_src/common/include/rtl_func.svh \
    $H/private/v_src/common/rst_sync.sv $H/private/vhd_src/common/c.vhd \
    $H/private/v_src/peripheral/t_ip/notes.txt $H/private/v_src/peripheral/t_ip/LICENSE \
    $H/private/v_src/x.sv $H/private/v_src/dsp/t_ip/a.sv
ign_matrix "tracking: files outside the kinds' language directories ignored" yes \
    $H/x.v $H/NOTES $H/v_src/a.v $H/vhd_src/a.vhd $H/include/a.svh $H/review/v_src/a.v \
    $H/misc/a.sv $H/misc/sub/a.sv $H/import/a.v $H/ai/a.sv $H/import/t_ip/a.v \
    $H/import/t_ip/include/a.svh $H/import/t_ip/other/a.v $H/ai/t_ip/a.sv $H/ai/t_ip/rtl/a.sv \
    $H/Import/t_ip/v_src/a.v $H/AI/t_ip/v_src/a.sv $H/import/t_ip/V_SRC/a.v $H/ai/t_ip/Vhd_src/a.vhd
# A5: the earlier layout <kind>/<name>/{v_src,vhd_src}/ and files
# directly below a kind are ignored; so are language directories in
# another letter case or with a longer name, and the language
# directories below src/hdl/ itself.
# CR-B-012: the key, env, swap, log, and backup names of the earlier
# layout are ignored with their directory; the generic patterns are
# tested in the new language directories (rows below).
ign_matrix "tracking: earlier layout <kind>/<name>/<lang>/ below import/ and ai/ ignored (A5)" yes \
    $H/import/t_ip/v_src/a.v $H/import/t_ip/v_src/include/c.vh $H/import/t_ip/vhd_src/e.vhd \
    $H/import/t_ip/v_src/sub/g.v $H/ai/t_ip/v_src/a.sv $H/ai/t_ip/vhd_src/c.vhd \
    $H/ai/common/v_src/e.sv $H/import/t_ip/v_src/README.md $H/import/t_ip/v_src/.gitkeep \
    $H/ai/t_ip/v_src/include/.gitkeep $H/ai/t_ip/vhd_src/.gitkeep \
    $H/import/t_ip/v_src/x.key $H/import/t_ip/v_src/.env $H/ai/t_ip/v_src/.a.sv.swp \
    $H/ai/t_ip/vhd_src/run.log $H/import/t_ip/vhd_src/k.pem \
    $H/import/t_ip/v_src/x.sv.bak $H/ai/t_ip/v_src/x.v.orig $H/import/t_ip/vhd_src/x.vhd.bak
ign_matrix "tracking: files directly below a kind ignored (A5)" yes \
    $H/import/a.sv $H/ai/b.v $H/import/c.vhd $H/ai/NOTES $H/import/LICENSE $H/ai/README.md
ign_matrix "tracking: language directories in another case or with another name ignored (A5)" yes \
    $H/Import/v_src/cpu/t/a.v $H/AI/v_src/cpu/t/a.sv $H/import/V_SRC/cpu/t/a.v \
    $H/ai/Vhd_src/bus/t/a.vhd $H/import/v_src_old/cpu/t/a.v $H/ai/vhd_srcx/a.vhd \
    $H/import/v_srcs/a.v $H/ai/src/v_src/a.sv $H/v_src/cpu/t/a.v $H/vhd_src/bus/t/a.vhd
ign_matrix "tracking: import/ and ai/ language directories of the new layout not ignored (A5)" no \
    $H/import/v_src/cpu/t_ip/a.v $H/import/v_src/cpu/t_ip/b.sv $H/import/v_src/cpu/t_ip/include/c.vh \
    $H/import/v_src/cpu/t_ip/include/d.svh $H/import/vhd_src/bus/t_ip/e.vhd \
    $H/import/vhd_src/bus/t_ip/f.vhdl $H/import/v_src/cpu/t_ip/sub/g.v $H/ai/v_src/mem/t_ip/a.sv \
    $H/ai/v_src/mem/t_ip/include/b.svh $H/ai/vhd_src/peripheral/t_ip/c.vhd \
    $H/ai/vhd_src/peripheral/t_ip/sub/d.vhd $H/ai/v_src/common/e.sv $H/ai/vhd_src/common/f.vhd \
    $H/import/v_src/common/include/g.svh $H/import/v_src/cpu/t_ip/README.md \
    $H/import/v_src/cpu/t_ip/LICENSE $H/import/vhd_src/bus/t_ip/NOTICE \
    $H/import/v_src/cpu/t_ip/x.mem $H/ai/vhd_src/peripheral/t_ip/x.mem \
    $H/ai/v_src/peripheral/t_ip/include/.gitkeep $H/ai/vhd_src/peripheral/t_ip/.gitkeep \
    $H/import/v_src/bus/t_ip/include/.gitkeep $H/import/vhd_src/bus/t_ip/.gitkeep
# A5 boundary: the language directories are tracked as a whole, so a
# file the tree check lists (directly in <lang>/, an unknown
# category, the wrong language) is still not ignored.
ign_matrix "tracking: import/ and ai/ language directories tracked as a whole (A5 boundary)" no \
    $H/import/v_src/x.sv $H/ai/vhd_src/y.vhd $H/ai/v_src/dsp/t/x.sv $H/import/v_src/cpu/x.sv \
    $H/import/v_src/cpu/t/w.vhd $H/ai/vhd_src/bus/t/w.sv $H/import/v_src/.gitkeep
ign_matrix "tracking: key, env, swap, and log files in the new import/ and ai/ language directories still ignored (A5)" \
    yes $H/import/v_src/cpu/t_ip/x.key $H/import/v_src/cpu/t_ip/.env $H/ai/v_src/mem/t_ip/.a.sv.swp \
    $H/ai/vhd_src/bus/t_ip/run.log $H/import/vhd_src/bus/t_ip/k.pem $H/ai/v_src/x.key
# Tool output below the new import/ and ai/ language directories
# stays ignored, as below instance/ (CR-005).
for t in .Xil xsim.dir obj_dir t.sim; do
    for f in $H/import/v_src/cpu/t_ip/$t/x.v $H/ai/vhd_src/bus/t_ip/sub/$t/x.vhd; do
        mk_src "$f" "x"
    done
done
# shellcheck disable=SC2046
ign_matrix "tracking: tool directories below the import/ and ai/ language directories ignored (A5, CR-005)" yes \
    $(for t in .Xil xsim.dir obj_dir t.sim; do
        printf '%s ' "$H/import/v_src/cpu/t_ip/$t/x.v" "$H/ai/vhd_src/bus/t_ip/sub/$t/x.vhd"; done)
trk_restore
# R1: src/hdl/private/.gitkeep left the skeleton (now ignored, below).
ign_matrix "tracking: skeleton .gitkeep files not ignored" no \
    $H/import/.gitkeep $H/ai/.gitkeep \
    src/fw/.gitkeep src/app/.gitkeep src/tb/common/.gitkeep
# R1: src/hdl/private/ is ignored as a whole, the directory itself
# included. check-ignore can tell a directory-only re-include
# ('!/src/hdl/private/') apart only when the directory exists
# (without it, or with a trailing slash, the path also matches the
# earlier rules), so the fixture creates it first.
# SR-005: also the .env.example files that '!.env.example' re-opened
# below the earlier src/hdl/private/.
for f in $H/private/.gitkeep $H/private/x/.gitkeep $H/private/x/v_src/a.sv \
    $H/private/.env.example $H/private/x/.env.example; do
    mkdir -p "$(dirname "$WORK/$f")"; : >"$WORK/$f"
done
ign_matrix "tracking: src/hdl/private/ ignored as a whole, its .gitkeep files included (R1)" yes \
    $H/private $H/private/.gitkeep $H/private/x $H/private/x/.gitkeep $H/private/x/v_src/a.sv \
    $H/private/.env.example $H/private/x/.env.example
expect_eq "tracking: git status (untracked files shown) lists nothing below src/hdl/private/ (R1)" "" \
    "$(w status --porcelain --untracked-files=all | grep -F " $H/private")"
expect_eq "tracking: git add -A (dry run) adds nothing below src/hdl/private/ (R1)" "" \
    "$(w add -A --dry-run | grep -F "'$H/private")"
trk_restore
# SR-005: with core.ignoreCase true (default on macOS) the earlier
# rules re-opened case variants of src/hdl/private/ for .gitkeep;
# now they are ignored (per-command setting, the repository
# configuration is not changed).
IC_WRONG=""
for p in $H/Private/.gitkeep src/HDL/private/.gitkeep SRC/hdl/private/.gitkeep; do
    git -C "$WORK" -c core.ignoreCase=true check-ignore -q "$p" >/dev/null 2>&1 || IC_WRONG="$IC_WRONG $p"
done
expect_eq "tracking: with core.ignoreCase=true case variants of src/hdl/private/.gitkeep ignored (R1)" "" \
    "$IC_WRONG"
# git does not enter src/hdl/private/<name>/ (SR-001), so a
# .gitkeep there cannot be tracked.
ign_matrix "tracking: .gitkeep below private/<name>/ ignored" yes \
    $H/private/t_ip/v_src/include/.gitkeep $H/private/t_ip/vhd_src/.gitkeep \
    $H/private/t_ip/.gitkeep
ign_matrix "tracking: .gitkeep files of make ip KIND=private ignored (A5)" yes \
    $H/private/v_src/cpu/t_ip/include/.gitkeep $H/private/vhd_src/cpu/t_ip/.gitkeep \
    $H/private/v_src/.gitkeep $H/private/v_src/common/include/.gitkeep
ign_matrix "tracking: src/fw, src/app, and src/tb/common not ignored" no \
    src/fw/t_ip/drv.c src/fw/t_ip/drv.h src/app/t_sys/main.c src/tb/common/include/sim.svh \
    src/tb/common/sv/check.sv
# C1, E1: the .gitkeep files that make ip writes and representative
# driver files of the four platform directories of src/fw/<ip>/.
FW_PLAT="common/t_ip_regs.h standalone/x.c pynq/x.py pynq/__init__.py linux/x.c linux/Kbuild linux/Makefile"
# shellcheck disable=SC2046
ign_matrix "tracking: src/fw/<ip>/{common,standalone}/.gitkeep and platform driver files not ignored (C1, E1)" no \
    src/fw/t_ip/common/.gitkeep src/fw/t_ip/standalone/.gitkeep $(printf 'src/fw/t_ip/%s ' $FW_PLAT)
# Shared code at its V14 places (B4: src/hdl/private/v_src/common/):
# private/ ignored, src/tb/common/ tracked (git add -A, dry run).
for f in $H/private/common/v_src/x.sv $H/private/common/v_src/include/x.svh \
    $H/private/v_src/common/y.sv $H/private/v_src/common/include/y.svh \
    src/tb/common/include/x.svh src/tb/common/sv/x.sv; do
    mk_src "$f" "// Engineer     : <engineer>"
done
w add -A --dry-run >"$TMP/v14_dry.txt" 2>&1
expect_eq "tracking: git add -A (dry run) adds src/tb/common, not private/v_src/common (B4)" \
    "$(printf '%s\n' "add 'src/tb/common/include/x.svh'" "add 'src/tb/common/sv/x.sv'")" \
    "$(LC_ALL=C sort "$TMP/v14_dry.txt")"
trk_restore
ign_matrix "tracking: HDL of a system project without its own .gitignore ignored" yes \
    projects/t_bare/src/hdl/glue.v projects/t_bare/src/hdl/private/v_src/p.sv \
    projects/t_bare/src/hdl/include/g.vh projects/t_bare/src/hdl/instance/glue.v \
    projects/t_bare/src/hdl/instance/vhd_src/wrong.v projects/t_bare/src/hdl/instance/v_src/wrong.vhd \
    projects/t_bare/src/hdl/enc/v_src/top_wrapper.v projects/t_bare/src/hdl/enc/v_src/.gitkeep \
    projects/t_bare/src/hdl/NOTES projects/t_bare/src/hdl/x.mem
ign_matrix "tracking: non-HDL files in a bare system project's instance/ ignored" yes \
    projects/t_bare/src/hdl/instance/v_src/x.mem projects/t_bare/src/hdl/instance/v_src/k.pem \
    projects/t_bare/src/hdl/instance/v_src/.env projects/t_bare/src/hdl/instance/v_src/.a.v.swp \
    projects/t_bare/src/hdl/instance/vhd_src/run.log projects/t_bare/src/hdl/instance/v_src/x.key \
    projects/t_bare/src/hdl/instance/v_src/README.md
ign_matrix "tracking: bare system project instance/ HDL and skeleton not ignored" no \
    projects/t_bare/src/hdl/instance/v_src/a.v projects/t_bare/src/hdl/instance/v_src/b.SV \
    projects/t_bare/src/hdl/instance/v_src/sub/c.vh projects/t_bare/src/hdl/instance/v_src/d.svh \
    projects/t_bare/src/hdl/instance/vhd_src/e.vhd projects/t_bare/src/hdl/instance/vhd_src/f.VHDL \
    projects/t_bare/src/hdl/instance/v_src/.gitkeep projects/t_bare/src/hdl/.gitkeep
# One repository: ip_projects/ is tracked; generated paths and
# everything below an IP project's src/hdl (except .gitkeep) are
# ignored, also without the project's own .gitignore.
ign_matrix "tracking: IP project sources, docs, and Makefile not ignored" no \
    ip_projects/.gitkeep ip_projects/t_ip/Makefile ip_projects/t_ip/.gitignore \
    ip_projects/t_ip/README.md ip_projects/t_ip/docs/SPEC.md ip_projects/t_ip/src/tb/tb_top.sv \
    ip_projects/t_ip/src/tb/include/tb.svh ip_projects/t_ip/src/drivers/drv.c \
    ip_projects/t_ip/vivado/config.tcl ip_projects/t_ip/vivado/compat/2023_1.tcl \
    ip_projects/t_ip/package/config.tcl \
    ip_projects/t_ip/reports/sim/SUMMARY.md ip_projects/t_ip/reports/STA/SUMMARY.md \
    ip_projects/t_ip/reports/resource/SUMMARY.md ip_projects/t_ip/src/hdl/.gitkeep
ign_matrix "tracking: IP project generated paths ignored" yes \
    ip_projects/t_ip/vivado/build/2023_1/xc7z020clg484-1/t_ip.xpr \
    ip_projects/t_ip/src/hdl/enc/v_src/top_wrapper.v ip_projects/t_ip/src/hdl/enc/v_src/top.sv \
    ip_projects/t_ip/src/hdl/enc/.gitkeep ip_projects/t_ip/reports/lint/lint.log \
    ip_projects/t_ip/reports/sim/wave.vcd ip_projects/t_ip/reports/STA/timing.rpt \
    ip_projects/t_ip/reports/resource/util.rpt
# The IP lint summary names private code: not tracked (SR-003,
# option (c)); git does not enter a directory below an IP
# project's src/hdl (SR-001).
ign_matrix "tracking: IP lint summaries and src/hdl subdirectories ignored" yes \
    ip_projects/t_ip/reports/lint/SUMMARY.md ip_projects/t_ip/reports/lint/notes.md \
    ip_projects/t_ip/src/hdl/sub/.gitkeep ip_projects/t_ip/src/hdl/enc/v_src/.gitkeep
ign_matrix "tracking: system project report summaries not ignored" no \
    projects/t_bare/reports/lint/SUMMARY.md projects/t_bare/reports/sim/SUMMARY.md \
    projects/t_bare/reports/STA/SUMMARY.md
ign_matrix "tracking: HDL of an IP project without its own .gitignore ignored" yes \
    ip_projects/t_bare/src/hdl/top.sv ip_projects/t_bare/src/hdl/private/v_src/p.sv \
    ip_projects/t_bare/src/hdl/include/g.vh ip_projects/t_bare/src/hdl/instance/v_src/a.v \
    ip_projects/t_bare/src/hdl/import/v_src/b.v ip_projects/t_bare/src/hdl/x.mem \
    ip_projects/t_bare/src/hdl/NOTES ip_projects/t_bare/src/hdl/v_src/c.vhd

# git-commit stages only the readable places (A5: the new layout of
# import/ and ai/; private/, the earlier layout, and files directly
# below a kind are not staged).
for f in $H/private/.gitkeep $H/import/.gitkeep $H/ai/.gitkeep \
    $H/private/t_ip/v_src/include/.gitkeep $H/private/t_ip/vhd_src/.gitkeep \
    $H/private/v_src/cpu/t_ip/include/.gitkeep $H/private/vhd_src/cpu/t_ip/.gitkeep \
    $H/ai/v_src/cpu/t_ip/include/.gitkeep $H/ai/vhd_src/cpu/t_ip/.gitkeep \
    $H/import/t_ip/v_src/include/.gitkeep \
    src/fw/t_ip/.gitkeep src/app/t_sys/.gitkeep src/tb/common/.gitkeep \
    ip_projects/t_ip/src/hdl/.gitkeep; do
    mk_keep "$f"
done
hdl "$H/private/t_ip/v_src/p_top.sv" "// Engineer     : $REAL_NAME"
hdl "$H/private/common/v_src/include/p_defs.svh" "// Engineer     : $REAL_NAME"
hdl "$H/private/v_src/cpu/t_ip/p_new.sv" "// Engineer     : $REAL_NAME"
hdl "$H/private/v_src/common/include/p_cdefs.svh" "// Engineer     : $REAL_NAME"
hdl "$H/private/vhd_src/cpu/t_ip/p_ent.vhd" "// Engineer     : $REAL_NAME"
hdl "$H/p_loose.v" "// Engineer     : $REAL_NAME"
hdl "$H/import/t_ip/p_loose.v" "// Engineer     : $REAL_NAME"
hdl "$H/import/t_ip/v_src/o_mod.v" "// Engineer     : $REAL_NAME"
hdl "$H/ai/o_loose.sv" "// Engineer     : $REAL_NAME"
hdl "$H/import/v_src/bus/t_ip/i_mod.v" "// Engineer     : <engineer>"
hdl "$H/ai/v_src/cpu/t_ip/a_mod.sv" "// Engineer     : <engineer>"
mk_src "$H/import/vhd_src/bus/t_ip/LICENSE" "licence text"
mk_src src/fw/t_ip/drv.c "int drv;"
mkdir -p "$WORK/projects/t_sys"
cp "$WORK/common/templates/project/.gitignore" "$WORK/projects/t_sys/.gitignore"
hdl projects/t_sys/src/hdl/instance/v_src/s_glue.v "// Engineer     : <engineer>"
hdl projects/t_sys/src/hdl/enc/v_src/s_top_wrapper.v "// Engineer     : $REAL_NAME"
hdl projects/t_sys/src/hdl/s_loose.v "// Engineer     : $REAL_NAME"
hdl projects/t_bare/src/hdl/b_loose.v "// Engineer     : $REAL_NAME"
hdl ip_projects/t_ip/src/hdl/t_top.sv "// Engineer     : $REAL_NAME"
hdl ip_projects/t_ip/src/hdl/enc/v_src/t_top_wrapper.v "// Engineer     : $REAL_NAME"
hdl ip_projects/t_ip/src/tb/t_tb.sv "// Engineer     : <engineer>"
mk_src ip_projects/t_ip/vivado/build/2023_1/xc7z020clg484-1/t_ip.xpr "generated"
mk_src ip_projects/t_ip/reports/lint/lint.log "full log"
mk_src ip_projects/t_ip/reports/lint/SUMMARY.md "# Lint"
hdl $H/private/common/v_src/c_sync.sv "// Engineer     : $REAL_NAME"
hdl src/tb/common/sv/c_check.sv "// Engineer     : <engineer>"
expect_ok "git-commit with private and misplaced files present" \
    commit_accepted "feat: source tree"
# R1: $H/private/.gitkeep is no longer staged.
expect_eq "git-commit staged only the readable places and the skeleton (A5)" \
    "$(LC_ALL=C sort <<EOF
$H/ai/.gitkeep
$H/ai/v_src/cpu/t_ip/a_mod.sv
$H/ai/v_src/cpu/t_ip/include/.gitkeep
$H/ai/vhd_src/cpu/t_ip/.gitkeep
$H/import/.gitkeep
$H/import/v_src/bus/t_ip/i_mod.v
$H/import/vhd_src/bus/t_ip/LICENSE
ip_projects/t_ip/src/hdl/.gitkeep
ip_projects/t_ip/src/tb/t_tb.sv
projects/t_sys/.gitignore
projects/t_sys/src/hdl/instance/v_src/s_glue.v
src/app/t_sys/.gitkeep
src/fw/t_ip/.gitkeep
src/fw/t_ip/drv.c
src/tb/common/.gitkeep
src/tb/common/sv/c_check.sv
EOF
)" "$(w diff-tree -r -z --no-commit-id --name-only --no-renames HEAD | tr '\0' '\n' | LC_ALL=C sort)"
expect_eq "  nothing below src/hdl/private/ tracked after the commit (R1)" "" "$(w ls-files -- "$H/private")"
trk_restore

# Engineer check on the tracked places of the source tree.
hdl "$H/import/v_src/cpu/t_ip/real_i.sv" "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses a real name in src/hdl/import/v_src/<category>/<ip>" \
    commit_refused "$H/import/v_src/cpu/t_ip/real_i.sv"
trk_restore
hdl "$H/ai/v_src/mem/t_ip/include/real_a.svh" "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses a real name in src/hdl/ai/v_src/<category>/<ip>/include" \
    commit_refused "$H/ai/v_src/mem/t_ip/include/real_a.svh"
trk_restore
hdl "$H/ai/v_src/common/real_c.sv" "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses a real name in src/hdl/ai/v_src/common" \
    commit_refused "$H/ai/v_src/common/real_c.sv"
trk_restore
hdl src/tb/common/sv/real_tb.sv "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses a real name in src/tb/common" \
    commit_refused src/tb/common/sv/real_tb.sv
trk_restore
mkdir -p "$WORK/projects/t_sys"
cp "$WORK/common/templates/project/.gitignore" "$WORK/projects/t_sys/.gitignore"
hdl projects/t_sys/src/hdl/instance/v_src/real_s.v "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses a real name in a system project's instance/v_src" \
    commit_refused projects/t_sys/src/hdl/instance/v_src/real_s.v
trk_restore

# A5 with the generator: make ip KIND=ai and KIND=import create
# .gitkeep files that git-commit stages and accepts; make ip
# KIND=private adds nothing below src/hdl/.
# gen_src <name>: workspace source paths of <name> in the last commit.
trk_last() { w diff-tree -r -z --no-commit-id --name-only --no-renames HEAD | tr '\0' '\n' | LC_ALL=C sort; }
gen_src() { trk_last | grep -E "^src/.*/$1(/|\$)"; }
PH0="// Engineer     : <engineer>"
expect_ok "make ip NAME=t_gai CATEGORY=mem KIND=ai" mk ip NAME=t_gai CATEGORY=mem KIND=ai
expect_ok "git-commit accepts the project and sources of make ip KIND=ai (A5)" \
    commit_accepted "feat: generated ai IP"
expect_eq "  committed the .gitkeep files of ai/{v_src,vhd_src}/mem/<ip> and src/fw/<ip>/{common,standalone} (A5, C1, E1)" \
    "$(printf '%s\n' $H/ai/v_src/mem/t_gai/include/.gitkeep $H/ai/vhd_src/mem/t_gai/.gitkeep \
        src/fw/t_gai/common/.gitkeep src/fw/t_gai/standalone/.gitkeep | LC_ALL=C sort)" "$(gen_src t_gai)"
expect_eq "  committed the IP project (A5)" yes \
    "$(trk_last | grep -qx 'ip_projects/t_gai/Makefile' && echo yes || echo no)"
expect_ok "make ip NAME=t_gim CATEGORY=bus KIND=import" mk ip NAME=t_gim CATEGORY=bus KIND=import
expect_ok "git-commit accepts the project and sources of make ip KIND=import (A5)" \
    commit_accepted "feat: generated import IP"
expect_eq "  committed the .gitkeep files of import/{v_src,vhd_src}/bus/<ip> and src/fw/<ip>/{common,standalone} (A5, C1, E1)" \
    "$(printf '%s\n' src/fw/t_gim/common/.gitkeep src/fw/t_gim/standalone/.gitkeep \
        $H/import/v_src/bus/t_gim/include/.gitkeep $H/import/vhd_src/bus/t_gim/.gitkeep | LC_ALL=C sort)" \
    "$(gen_src t_gim | LC_ALL=C sort)"
expect_ok "make ip NAME=t_gpv CATEGORY=cpu (KIND private)" mk ip NAME=t_gpv CATEGORY=cpu
# CR-B-008: the exit status of git is part of each negative row.
GPV_ST="$(w status --porcelain --untracked-files=all)"; GPV_RC=$?
expect_eq "  git status (exit 0) lists nothing below src/hdl/ after make ip KIND=private (A5)" "0:" \
    "$GPV_RC:$(printf '%s\n' "$GPV_ST" | grep -F " $H/")"
expect_ok "git-commit accepts the project of make ip KIND=private" \
    commit_accepted "feat: generated private IP"
expect_eq "  committed only src/fw/<ip>/{common,standalone}/.gitkeep of the workspace sources (A5, C1, E1)" \
    "$(printf '%s\n' src/fw/t_gpv/common/.gitkeep src/fw/t_gpv/standalone/.gitkeep)" \
    "$(gen_src t_gpv)"
GPV_LS="$(w ls-files -- "$H/private")"; GPV_RC=$?
expect_eq "  git ls-files (exit 0): nothing below src/hdl/private/ tracked (A5)" "0:" "$GPV_RC:$GPV_LS"
w reset -q --hard "$TRK_BASE"
trk_restore

# C1, E1: driver files in the four platform directories of
# src/fw/<ip>/ next to the .gitkeep files of make ip: git-commit
# accepts them and commits exactly these files.
mk_keep src/fw/t_ip/common/.gitkeep
mk_keep src/fw/t_ip/standalone/.gitkeep
for f in $FW_PLAT; do mk_src "src/fw/t_ip/$f" "dummy fixture text"; done
expect_ok "git-commit accepts driver files in src/fw/<ip>/{common,standalone,pynq,linux} (C1, E1)" \
    commit_accepted "feat: platform driver files"
# shellcheck disable=SC2046
expect_eq "  committed exactly the .gitkeep files and the platform driver files (C1, E1)" \
    "$(printf '%s\n' src/fw/t_ip/common/.gitkeep src/fw/t_ip/standalone/.gitkeep \
        $(printf 'src/fw/t_ip/%s ' $FW_PLAT) | LC_ALL=C sort)" "$(trk_last)"
trk_restore

# A5 boundary (D5): files the tree check lists but that lie inside
# the import/ and ai/ language directories are committed (tracked as
# a whole; the tree check reports them). This replaces the earlier
# rule-1 refusal of src/hdl/import/v_src/a.v; the same file name stays
# refused outside the readable places (rule-1 rows below).
mk_src "$H/import/v_src/x_top.sv" "$PH0"
mk_src "$H/import/v_src/a.v" "$PH0"
mk_src "$H/ai/v_src/dsp/t/x.sv" "$PH0"
mk_src "$H/import/v_src/cpu/t/w.vhd" "-- Engineer     : <engineer>"
expect_ok "git-commit accepts files inside the import/ and ai/ language directories in any place (A5 boundary, D5)" \
    commit_accepted "feat: language directories as a whole"
expect_eq "  committed exactly the four files (D5)" \
    "$(printf '%s\n' $H/ai/v_src/dsp/t/x.sv $H/import/v_src/a.v $H/import/v_src/cpu/t/w.vhd \
        $H/import/v_src/x_top.sv | LC_ALL=C sort)" "$(trk_last)"
w reset -q --hard "$TRK_BASE"
trk_restore
# D5: the Engineer check still applies to those files.
hdl "$H/import/v_src/x_real.sv" "// Engineer     : $REAL_NAME"
hdl "$H/ai/v_src/dsp/t/x_real.sv" "// Engineer     : $REAL_NAME"
mkdir -p "$WORK/$H/import/v_src/cpu/t"
printf '%s\n' "-- Engineer     : $REAL_NAME" 'entity e is end entity;' >"$WORK/$H/import/v_src/cpu/t/w_real.vhd"
expect_ok "git-commit refuses real names in files directly in v_src, below an unknown category, and of the wrong language (D5)" \
    commit_refused "$H/import/v_src/x_real.sv" "$H/ai/v_src/dsp/t/x_real.sv" "$H/import/v_src/cpu/t/w_real.vhd"
trk_restore

# A5 migration: a file tracked in the earlier layout (committed
# before the change) is refused when changed, may be deleted, and
# may be moved to the new layout.
mk_src "$H/import/t_old/v_src/o.v" "$PH0"
w add -f -- "$H/import/t_old/v_src/o.v"
w commit -qm "chore: earlier layout file from before the change"
MIG_B="$(w rev-parse HEAD)"
echo "// change" >>"$WORK/$H/import/t_old/v_src/o.v"
expect_fail "git-commit refuses a change of a tracked earlier-layout file (rule 1, A5)" \
    "  $H/import/t_old/v_src/o\\.v: rule 1, " mk git-commit MSG="feat: change earlier layout"
expect_eq "  no commit" "$MIG_B" "$(w rev-parse HEAD)"
w reset -q --hard "$MIG_B"
mkdir -p "$WORK/$H/import/v_src/bus/t_old"
w mv -- "$H/import/t_old/v_src/o.v" "$H/import/v_src/bus/t_old/o.v"
expect_ok "git-commit accepts moving a tracked file from the earlier to the new layout (A5)" \
    commit_accepted "refactor: move to the new layout"
expect_eq "  the commit deletes the earlier path and adds the new one" \
    "$(printf 'A\t%s\nD\t%s' "$H/import/v_src/bus/t_old/o.v" "$H/import/t_old/v_src/o.v")" \
    "$(w diff-tree -r --no-commit-id --name-status --no-renames HEAD | LC_ALL=C sort)"
w reset -q --hard "$TRK_BASE"
trk_restore
expect_eq "workspace tree clean after the tracking checks" "" "$(w status --porcelain)"
expect_eq "HEAD back at the base after the tracking checks" "$TRK_BASE" "$(w rev-parse HEAD)"

# ============================================================
# Protected Paths (workspace .gitignore and git-commit)
# ============================================================
# Review round 0. The .gitignore keeps git out of every place
# where protected code can lie. git-commit refuses, for every
# path the commit adds or changes:
# (1) a path below a src/hdl/ outside the readable language
#     directories (src/hdl/{import,ai}/{v_src,vhd_src}/ since
#     change B, A5; projects/<p>/src/hdl/instance/{v_src,vhd_src}/)
#     that is not a .gitkeep;
# (2) a .gitignore below a src/hdl/, and (round 2, CR2-002) a
#     .gitignore other than the root one that holds a negation
#     line;
# (3) an HDL file (.v .sv .vh .svh .vhd .vhdl, any case) outside
#     those places, src/tb/common/, projects/<p>/src/tb/,
#     ip_projects/<p>/src/tb/, and ip/hanaesori/;
# (4) the local assistant configuration files;
# (5) a path below rtl_common/hdl/;
# (6) (round 2, SR2-004) an HDL file below ip/hanaesori/ without
#     a 'pragma protect' block.
# The message names each path and the rule; nothing is committed.
# Deleted paths are not refused. Refusal listing: one line per
# path, '  <path>: rule <n>, <text>' (n as above; the first rule
# that matches), then the rule message; nothing is staged.

PH="// Engineer     : <engineer>"
PROT_LOG="$TMP/prot_refused.txt"
# Rule message of a protected-path refusal (git_workflow.sh).
PROT_MSG='Refusing to commit paths outside the allowed places'
# Rule number(s) expected for the paths of the next refusal.
PROT_RULE='[1-6]'
# yes: compare the listed paths without regard to letter case.
PROT_ICASE=""

prot_restore() {
    rm -rf "$WORK/src" "$WORK/projects" "$WORK/ip_projects" "$WORK/ip" "$WORK/docs" "$WORK/top.v" \
        "$WORK/boards"
    w reset -q --hard "$TRK_BASE"
}

# dry_added: paths that git add -A would add (dry run), sorted.
dry_added() { w add -A --dry-run | sed -n "s/^add '\(.*\)'\$/\1/p" | LC_ALL=C sort; }

# last_files: paths of the last commit, raw, sorted.
last_files() {
    w diff-tree -r -z --no-commit-id --name-only --no-renames HEAD | tr '\0' '\n' | LC_ALL=C sort
}

# prot_refused <path...>: git-commit fails with the rule message,
# lists every path with a rule of PROT_RULE (letter case ignored when
# PROT_ICASE=yes), leaves HEAD and the index unchanged.
prot_refused() {
    local head idx path rc=0 gf=-F
    [[ "$PROT_ICASE" == yes ]] && gf=-iF
    head="$(w rev-parse HEAD)"
    idx="$(w ls-files -s | cksum)"
    if mk git-commit MSG="feat: protected path" >"$PROT_LOG" 2>&1; then
        echo "unexpected success"; rc=1
    fi
    cat "$PROT_LOG"
    grep -qE -- "$PROT_MSG" "$PROT_LOG" || { echo "message '$PROT_MSG' not found"; rc=1; }
    for path in "$@"; do
        grep "$gf" -- "  $path: rule " "$PROT_LOG" | grep -qE -- ": rule $PROT_RULE, " ||
            { echo "path not listed with rule $PROT_RULE: $path"; rc=1; }
    done
    [[ "$(w rev-parse HEAD)" == "$head" ]] || { echo "HEAD changed"; rc=1; }
    [[ "$(w ls-files -s | cksum)" == "$idx" ]] || { echo "index changed"; rc=1; }
    return $rc
}

# prot_case <name> <rule> <path...>: force-add every path
# (placeholder Engineer line), then git-commit is refused with
# rule <rule> (a bracket expression where rules overlap).
prot_case() {
    local name="$1" p
    PROT_RULE="$2"
    shift 2
    for p in "$@"; do
        mk_src "$p" "$PH"
        w add -f -- "$p"
    done
    expect_ok "$name" prot_refused "$@"
    PROT_RULE='[1-6]'
    prot_restore
}

# nested_gi <dir...>: a .gitignore that opens everything ('*',
# '!*/', '!*.sv') and two .sv files in each directory.
nested_gi() {
    local d
    for d in "$@"; do
        mkdir -p "$WORK/$d/sub"
        printf '%s\n' '*' '!*/' '!*.sv' >"$WORK/$d/.gitignore"
        printf '%s\n' "$PH" >"$WORK/$d/n.sv"
        printf '%s\n' "$PH" >"$WORK/$d/sub/m.sv"
    done
}

# not_readable <path list>: the paths below a src/hdl/ that are
# outside the readable language directories and not a .gitkeep;
# below a src/hdl/private/ (any depth, any letter case) a .gitkeep
# is protected as well (R2).
not_readable() {
    printf '%s\n' "$1" | grep -E '(^|/)src/hdl/' |
        grep -vE '^src/hdl/(import|ai)/(v_src|vhd_src)/' |
        grep -vE '^projects/[^/]+/src/hdl/instance/(v_src|vhd_src)/' |
        awk '$0 !~ /(^|\/)\.gitkeep$/ || tolower($0) ~ /(^|\/)src\/hdl\/private\//' || true
}

ign_matrix "protected: ip_projects/rtl_common/ ignored (CR-001)" yes \
    ip_projects/rtl_common/hdl/x_sync.sv ip_projects/rtl_common/hdl/include/x_defs.svh \
    ip_projects/rtl_common/hdl/include/x_func.svh ip_projects/rtl_common/tb/include/sim.svh \
    ip_projects/rtl_common/tb/sv/x_chk.sv ip_projects/rtl_common/README.md \
    ip_projects/rtl_common/hdl/.gitkeep
ign_matrix "protected: src/hdl at other depths ignored (CR-004)" yes \
    projects/grp/NEWPROJ/src/hdl/x.v ip_projects/t_ip/sub/src/hdl/deep_bad.sv \
    ip_projects/t_ip/src/tb/src/hdl/x.sv src/tb/common/src/hdl/x.sv
ign_matrix "protected: template src/hdl holds only its skeleton (CR-004)" yes \
    common/templates/project/src/hdl/top.sv common/templates/project/src/hdl/private/p.sv \
    common/templates/project/src/hdl/instance/v_src/a.v common/templates/ip_project/src/hdl/x/y.sv \
    common/templates/ip_project/src/hdl/top.sv
expect_eq "protected: template src/hdl skeleton tracked" \
    "$(printf '%s\n' common/templates/ip_project/src/hdl/.gitkeep \
        common/templates/project/src/hdl/instance/v_src/.gitkeep \
        common/templates/project/src/hdl/instance/vhd_src/.gitkeep)" \
    "$(w ls-files -- common/templates/ip_project/src/hdl common/templates/project/src/hdl | LC_ALL=C sort)"
ign_matrix "protected: backup copies ignored everywhere (SR-004)" yes \
    $H/import/v_src/cpu/t_ip/x.sv.bak $H/ai/v_src/mem/t_ip/x.v.orig $H/import/vhd_src/bus/t_ip/x.vhd.bak \
    $H/ai/v_src/x.sv~ $H/import/vhd_src/bus/t_ip/.x.vhd.swp \
    projects/t_bare/src/hdl/instance/v_src/x.v.orig src/tb/common/sv/x.sv.bak \
    ip_projects/t_ip/src/tb/x.sv.orig docs/notes.md.bak Makefile.orig
ign_matrix "protected: tool directories below a bare project's instance/ ignored (CR-005)" yes \
    projects/t_bare/src/hdl/instance/v_src/.Xil/x.v projects/t_bare/src/hdl/instance/v_src/xsim.dir/x.v \
    projects/t_bare/src/hdl/instance/v_src/obj_dir/x.v projects/t_bare/src/hdl/instance/v_src/t.sim/x.v \
    projects/t_bare/src/hdl/instance/vhd_src/sub/.Xil/x.vhd \
    projects/t_bare/src/hdl/instance/vhd_src/sub/xsim.dir/x.vhd
ign_matrix "protected: tool output below ip/hanaesori/<ver>/<ip>/ ignored (CR-002)" yes \
    ip/hanaesori/2023_1/foo_v1_0/run.log ip/hanaesori/2023_1/foo_v1_0/vivado.jou \
    ip/hanaesori/2023_1/foo_v1_0/.Xil/x.txt ip/hanaesori/2023_1/foo_v1_0/xgui/.Xil/y.txt \
    ip/hanaesori/2023_1/foo_v1_0/sub/package.log
ign_matrix "protected: released IP files not ignored" no \
    ip/hanaesori/2023_1/foo_v1_0/component.xml ip/hanaesori/2023_1/foo_v1_0/xgui/foo_v1_0.tcl \
    ip/hanaesori/2023_1/foo_v1_0/hdl/foo_v1_0.v

# CR2-001 = SR2-001: '!.gitkeep' and '!.env.example' re-open files
# of that name, never a directory of that name below src/hdl
# (root, project, and template .gitignore files). The template
# IP src/hdl holds a tracked .gitkeep file, so only .env.example
# can be a directory there.
mkdir -p "$WORK/projects/t" "$WORK/ip_projects/t"
cp "$WORK/common/templates/project/.gitignore" "$WORK/projects/t/.gitignore"
cp "$WORK/common/templates/ip_project/.gitignore" "$WORK/ip_projects/t/.gitignore"
# R1: $H/private/.gitkeep is no skeleton file any more (ignored).
ign_matrix "protected: skeleton .gitkeep files not ignored (with the template .gitignore files, CR2-001)" no \
    $H/import/.gitkeep $H/ai/.gitkeep projects/t/src/hdl/.gitkeep \
    projects/t/src/hdl/instance/v_src/.gitkeep projects/t/src/hdl/instance/vhd_src/.gitkeep \
    ip_projects/t/src/hdl/.gitkeep
ign_matrix "protected: src/hdl/private/.gitkeep ignored (with the template .gitignore files, R1)" yes \
    $H/private/.gitkeep $H/private/t/.gitkeep
ign_matrix "protected: .env.example files outside src/hdl not ignored (CR2-001)" no \
    .env.example docs/.env.example projects/t/.env.example ip_projects/t/.env.example
dry_added >"$TMP/cr2001_0.txt"
KD_KEEP=""
KD_ENV="common/templates/ip_project/src/hdl/.env.example/x.sv"
for d in $H $H/private projects/t/src/hdl projects/t/src/hdl/instance ip_projects/t/src/hdl \
    common/templates/project/src/hdl common/templates/project/src/hdl/instance; do
    KD_KEEP="$KD_KEEP $d/.gitkeep/x.sv"
    KD_ENV="$KD_ENV $d/.env.example/x.sv"
done
for p in $KD_KEEP $KD_ENV; do mk_src "$p" "$PH"; done
dry_added >"$TMP/cr2001_1.txt"
expect_eq "protected: directories named .gitkeep or .env.example below src/hdl add nothing (CR2-001)" \
    "" "$(LC_ALL=C comm -13 "$TMP/cr2001_0.txt" "$TMP/cr2001_1.txt")"
prot_restore
# shellcheck disable=SC2086
prot_case "git-commit refuses force-added files in directories named .gitkeep (1, CR2-001)" \
    '[13]' $KD_KEEP
# A path below a directory named .env.example is also a forbidden
# file name: the forbidden-file check, which runs first, refuses it.
for p in $KD_ENV; do mk_src "$p" "$PH"; w add -f -- "$p"; done
KD_HEAD="$(w rev-parse HEAD)"
expect_fail "git-commit refuses force-added files in directories named .env.example (CR2-001)" \
    "Refusing to commit" mk git-commit MSG="feat: env example directories"
missing=""
for p in $KD_ENV; do grep -qF -- "  $p" "$OUT" || missing="$missing $p"; done
expect_eq "  every path named" "" "$missing"
expect_eq "  no commit" "$KD_HEAD" "$(w rev-parse HEAD)"
prot_restore
# The template skeleton (initial git add -A with this .gitignore)
# is checked by "protected: template src/hdl skeleton tracked".

# SR-001: a .gitignore that opens everything has no effect where
# git must not enter (git add -A, dry run, before and after).
mkdir -p "$WORK/projects/t_sys" "$WORK/ip_projects/t_ip"
cp "$WORK/common/templates/project/.gitignore" "$WORK/projects/t_sys/.gitignore"
cp "$WORK/common/templates/ip_project/.gitignore" "$WORK/ip_projects/t_ip/.gitignore"
dry_added >"$TMP/sr001_0.txt"
nested_gi $H/private/t projects/t_sys/src/hdl/private projects/t_bare/src/hdl/private \
    ip_projects/t_ip/src/hdl/x $H/private/v_src/cpu/t $H/private/vhd_src
dry_added >"$TMP/sr001_1.txt"
expect_eq "protected: nested .gitignore in src/hdl/private/<name>/, project src/hdl/private/, IP src/hdl/<dir>/ adds nothing (SR-001)" \
    "" "$(LC_ALL=C comm -13 "$TMP/sr001_0.txt" "$TMP/sr001_1.txt")"
# Other places off the readable chain (SR-001 with CR-004; A5: the
# earlier-layout directories <kind>/<name>/ and other directories
# directly below a kind), and (R1) src/hdl/private/ itself: ignored
# as a whole, git does not enter it.
nested_gi $H/misc $H/import/t/other $H/ai/t/rtl $H/import/t $H/ai/t2 $H/import/V_SRC \
    $H/ai/v_src_old projects/t_sys/src/hdl/enc \
    projects/t_sys/src/hdl/instance/other projects/t_sys/src/hdl/misc ip_projects/t_ip/src/hdl/enc \
    ip_projects/t_ip/src/hdl/instance ip_projects/rtl_common ip_projects/rtl_common/hdl \
    projects/grp/NEWPROJ/src/hdl src/tb/common/src/hdl ip_projects/t_ip/src/tb/src/hdl $H/private
dry_added >"$TMP/sr001_2.txt"
expect_eq "protected: nested .gitignore off the readable chain, src/hdl/private/ included, adds nothing (SR-001, CR-004, R1)" \
    "" "$(LC_ALL=C comm -13 "$TMP/sr001_1.txt" "$TMP/sr001_2.txt")"
# Directories on the readable chain must be entered, so a
# .gitignore there takes effect; git-commit is the barrier. The
# src/hdl/.gitignore below re-opens src/hdl/private/ as well.
nested_gi $H/import/v_src/cpu/t $H/ai/vhd_src projects/t_sys/src/hdl/instance projects/t_sys/src/hdl \
    ip_projects/t_ip/src/hdl $H
dry_added >"$TMP/sr001_3.txt"
CHAIN_ADDS="$(LC_ALL=C comm -13 "$TMP/sr001_2.txt" "$TMP/sr001_3.txt")"
echo "[INFO] nested .gitignore on the readable chain: git add -A would add $(printf '%s' "$CHAIN_ADDS" | grep -c .) path(s)"
printf '%s\n' "$CHAIN_ADDS" | grep . | sed 's/^/[INFO]   /'
mk_src docs/chain.md "chain"
CHAIN_HEAD="$(w rev-parse HEAD)"
mk git-commit MSG="docs: nested gitignore" >"$PROT_LOG" 2>&1
CHAIN_COMMITTED=""
[[ "$(w rev-parse HEAD)" == "$CHAIN_HEAD" ]] || CHAIN_COMMITTED="$(last_files)"
expect_eq "protected: nested .gitignore on the readable chain: nothing protected committed (SR-002)" \
    "" "$(not_readable "$CHAIN_COMMITTED")"
missing=""
for p in $(not_readable "$CHAIN_ADDS"); do
    grep -qF -- "  $p: rule " "$PROT_LOG" || missing="$missing $p"
done
expect_eq "protected: nested .gitignore on the readable chain: every added protected path named" \
    "" "$missing"
prot_restore

# CR2-002 (R1): a .gitignore other than the root one overrides the
# root below its directory. A negation there that re-opens src/hdl
# paths: git-commit refuses the re-opened paths (rule 1) and the
# .gitignore itself (rule 2); nothing is committed.
# neg_case <name> <.gitignore> <negation lines> <re-opened path...>
# A project .gitignore starts from its template, src/.gitignore
# from nothing; the lines (newline-separated) are appended.
neg_case() {
    local name="$1" gi="$2" lines="$3" p missing=""
    shift 3
    mkdir -p "$(dirname "$WORK/$gi")"
    case "$gi" in
        projects/*) cp "$WORK/common/templates/project/.gitignore" "$WORK/$gi" ;;
        ip_projects/*) cp "$WORK/common/templates/ip_project/.gitignore" "$WORK/$gi" ;;
        *) : >"$WORK/$gi" ;;
    esac
    printf '%s\n' "$lines" >>"$WORK/$gi"
    for p in "$@"; do mk_src "$p" "$PH"; done
    mk_src docs/neg.md "neg"
    dry_added >"$TMP/neg_dry.txt"
    for p in "$@"; do grep -qxF -- "$p" "$TMP/neg_dry.txt" || missing="$missing $p"; done
    expect_eq "fixture: $name: git add -A (dry run) would add the re-opened paths" "" "$missing"
    PROT_RULE=1
    expect_ok "git-commit refuses $name: the re-opened paths (1, CR2-002)" prot_refused "$@"
    expect_ok "  and lists $gi with rule 2" grep -qF -- "  $gi: rule 2, " "$PROT_LOG"
    PROT_RULE='[1-6]'
    prot_restore
}
neg_case "a project .gitignore with '!src/hdl/*'" projects/t_sys/.gitignore '!src/hdl/*' \
    projects/t_sys/src/hdl/glue.v projects/t_sys/src/hdl/private/v_src/p.sv
neg_case "a project .gitignore with '!*.v'" projects/t_sys/.gitignore '!*.v' \
    projects/t_sys/src/hdl/glue.v
neg_case "an IP .gitignore with '!/src/hdl/private/' and '!/src/hdl/private/**'" \
    ip_projects/t_ip/.gitignore "$(printf '%s\n' '!/src/hdl/private/' '!/src/hdl/private/**')" \
    ip_projects/t_ip/src/hdl/private/v_src/p.sv
neg_case "an IP .gitignore with '!src/hdl/*'" ip_projects/t_ip/.gitignore '!src/hdl/*' \
    ip_projects/t_ip/src/hdl/top.sv
neg_case "src/.gitignore with '!hdl/*'" src/.gitignore '!hdl/*' \
    $H/x.v $H/misc/m.sv
# R1: src/hdl/private/ is ignored as a whole, so a negation must
# name the directory itself ('!/hdl/private/') to re-open it.
neg_case "src/.gitignore with '!/hdl/private/', '!/hdl/private/*/', and '!/hdl/private/**'" \
    src/.gitignore "$(printf '%s\n' '!/hdl/private/' '!/hdl/private/*/' '!/hdl/private/**')" \
    $H/private/t/v_src/p.sv $H/private/y.v
neg_case "src/.gitignore with '!*.v'" src/.gitignore '!*.v' $H/x.v
# R1: negations that do not name src/hdl/private/ itself re-open
# nothing below it (git add -A, dry run).
for r1_neg in "$(printf '%s\n' '!/hdl/private/*/' '!/hdl/private/**')" '!*.v' '!*.sv'; do
    mkdir -p "$WORK/src"
    printf '%s\n' "$r1_neg" >"$WORK/src/.gitignore"
    mk_src $H/private/t/v_src/p.sv "$PH"
    mk_src $H/private/y.v "$PH"
    mk_keep $H/private/.gitkeep
    expect_eq "src/.gitignore with '$(printf '%s' "$r1_neg" | tr '\n' ' ')' re-opens nothing below src/hdl/private/ (R1)" \
        "" "$(dry_added | grep -F "$H/private/")"
    prot_restore
done
# A negation alone is refused, also where it re-opens nothing.
mkdir -p "$WORK/docs"
printf '%s\n' '*.tmp2' '!keep.tmp2' >"$WORK/docs/.gitignore"
mk_src docs/neg.md "neg"
PROT_RULE=2
expect_ok "git-commit refuses a non-root .gitignore with a negation that re-opens nothing (2, CR2-002)" \
    prot_refused docs/.gitignore
PROT_RULE='[1-6]'
prot_restore
# No shipped project file needs '!.gitkeep' any more, so the
# exception of the decision does not apply: such a line is a
# negation like any other.
mkdir -p "$WORK/docs" "$WORK/projects/t_sys"
printf '%s\n' '!.gitkeep' >"$WORK/docs/.gitignore"
printf '%s\n' '/vivado/build/' '!.gitkeep' >"$WORK/projects/t_sys/.gitignore"
PROT_RULE=2
expect_ok "git-commit refuses non-root .gitignore files with '!.gitkeep' (2, CR2-002)" \
    prot_refused docs/.gitignore projects/t_sys/.gitignore
PROT_RULE='[1-6]'
prot_restore
# A non-root .gitignore without a negation commits.
mkdir -p "$WORK/docs" "$WORK/projects/t_sys"
printf '%s\n' '*.tmp2' '/scratch/' >"$WORK/docs/.gitignore"
printf '%s\n' '/vivado/build/' '/obj_dir/' >"$WORK/projects/t_sys/.gitignore"
expect_ok "git-commit commits non-root .gitignore files without a negation (CR2-002)" \
    commit_accepted "chore: local ignore rules"
expect_eq "  committed exactly the two files" \
    "$(printf '%s\n' docs/.gitignore projects/t_sys/.gitignore)" "$(last_files)"
prot_restore
# The shipped project .gitignore files pass.
mkdir -p "$WORK/projects/t_sys" "$WORK/ip_projects/t_ip" "$WORK/projects/EVAL_AD7606BFMCZ"
cp "$WORK/common/templates/project/.gitignore" "$WORK/projects/t_sys/.gitignore"
cp "$WORK/common/templates/ip_project/.gitignore" "$WORK/ip_projects/t_ip/.gitignore"
EVAL_GI="$RTL_ROOT/projects/EVAL_AD7606BFMCZ/.gitignore"
expect_ok "fixture: the EVAL project .gitignore exists" test -f "$EVAL_GI"
cp "$EVAL_GI" "$WORK/projects/EVAL_AD7606BFMCZ/.gitignore"
expect_ok "git-commit commits the template and EVAL project .gitignore files (CR2-002)" \
    commit_accepted "chore: shipped project ignore files"
expect_eq "  committed exactly the three files" \
    "$(printf '%s\n' ip_projects/t_ip/.gitignore projects/EVAL_AD7606BFMCZ/.gitignore \
        projects/t_sys/.gitignore)" "$(last_files)"
prot_restore

# SR-007: a nested repository at ip_projects/ (a checkout from
# before the move) is entered once ip_projects/ has tracked files;
# its protected files are still not added.
NREPO="$WORK/ip_projects"
mkdir -p "$NREPO/rtl_common/hdl/include" "$NREPO/rtl_common/tb/sv" "$NREPO/old_ip/src/hdl/sub" \
    "$NREPO/old_ip/docs"
for f in rtl_common/hdl/x_sync.sv rtl_common/hdl/include/x_defs.svh rtl_common/tb/sv/x_chk.sv \
    old_ip/src/hdl/o_top.sv old_ip/src/hdl/sub/o_sub.v old_ip/docs/SPEC.md; do
    printf '%s\n' "$PH" >"$NREPO/$f"
done
git -C "$NREPO" init -q
git -C "$NREPO" add -A
git -C "$NREPO" commit -qm "chore: old nested checkout"
dry_added >"$TMP/sr007.txt"
echo "[INFO] nested repository at ip_projects/: git add -A would add $(grep -c . "$TMP/sr007.txt") path(s)"
expect_eq "protected: nested repository at ip_projects/: no rtl_common or src/hdl file added (CR-001, SR-007)" \
    "" "$(grep -E '^ip_projects/rtl_common/|/src/hdl/' "$TMP/sr007.txt" | grep -v '/\.gitkeep$')"
prot_restore

# (1) Paths below a src/hdl/ outside the readable places (HDL
# files there are also class (3); the first rule is reported).
prot_case "git-commit refuses force-added src/hdl/private/<name> files (1)" '[13]' \
    $H/private/t/v_src/p.sv $H/private/t/v_src/include/p.svh $H/private/common/v_src/c.sv
# A5: rule 1 (the first rule that matches) for every path below
# src/hdl/ outside the readable language directories, HDL or not.
prot_case "git-commit refuses force-added new-layout src/hdl/private files (rule 1, A5)" 1 \
    $H/private/v_src/cpu/t/p.sv $H/private/v_src/cpu/t/include/p.svh $H/private/vhd_src/bus/t/p.vhd \
    $H/private/v_src/common/c.sv $H/private/v_src/common/include/rtl_defs.svh \
    $H/private/vhd_src/common/c.vhd $H/private/v_src/mem/t/LICENSE
prot_case "git-commit refuses force-added non-HDL files below src/hdl (1)" 1 \
    $H/private/t/notes.txt $H/NOTES $H/private/t/v_src/x.mem projects/t_sys/src/hdl/enc/x.txt \
    ip_projects/t_ip/src/hdl/NOTES
prot_case "git-commit refuses force-added misplaced workspace src/hdl files (1)" '[13]' \
    $H/top.sv $H/misc/u.sv $H/import/t/x.v $H/ai/t/rtl/a.sv $H/include/d.svh
prot_case "git-commit refuses force-added files of the earlier layout below import/ and ai/ (rule 1, A5)" 1 \
    $H/import/t/v_src/a.v $H/import/t/v_src/include/b.svh $H/ai/t/vhd_src/c.vhd \
    $H/ai/common/v_src/d.sv $H/import/t/v_src/README.md $H/ai/t/vhd_src/sub/e.vhdl
prot_case "git-commit refuses force-added files directly below a kind (rule 1, A5)" 1 \
    $H/import/a.sv $H/ai/b.v $H/import/c.vhd $H/ai/NOTES $H/import/LICENSE
prot_case "git-commit refuses force-added files in language directories of another case or name (rule 1, A5)" 1 \
    $H/Import/v_src/cpu/t/a.v $H/ai/V_SRC/cpu/t/a.sv $H/import/v_src_old/cpu/t/a.v \
    $H/ai/vhd_srcx/a.vhd $H/v_src/cpu/t/a.v
# D5: the file name accepted in src/hdl/import/v_src/ stays refused
# (rule 1) in every place outside the readable language directories.
prot_case "git-commit refuses force-added a.v outside the readable places (rule 1, D5)" 1 \
    $H/private/v_src/a.v $H/private/v_src/cpu/t/a.v $H/import/t/v_src/a.v $H/import/a.v $H/v_src/a.v
# D5: rule 3 still applies next to the readable places: the same
# directory names outside src/hdl/ are no HDL places.
prot_case "git-commit refuses HDL in look-alike language directories outside src/hdl (3, D5)" 3 \
    src/import/v_src/cpu/t/a.v src/ai/vhd_src/bus/t/b.vhd src/v_src/cpu/t/c.sv \
    src/hdlx/import/v_src/a.v import/v_src/a.v
prot_case "git-commit refuses force-added project src/hdl files outside instance/ languages (1)" '[13]' \
    projects/t_sys/src/hdl/enc/v_src/w.v projects/t_sys/src/hdl/instance/x.v \
    projects/t_sys/src/hdl/instance/other/x.v projects/t_sys/src/hdl/private/v_src/p.sv \
    projects/t_sys/src/hdl/glue.v projects/grp/NEWPROJ/src/hdl/instance/v_src/x.v
prot_case "git-commit refuses force-added IP project src/hdl files (1)" '[13]' \
    ip_projects/t_ip/src/hdl/t_top.sv ip_projects/t_ip/src/hdl/instance/v_src/n.v \
    ip_projects/t_ip/src/hdl/enc/v_src/e.sv
prot_case "git-commit refuses force-added src/hdl at other depths (1, CR-004)" '[13]' \
    projects/grp/NEWPROJ/src/hdl/x.v ip_projects/t_ip/sub/src/hdl/deep_bad.sv \
    ip_projects/t_ip/src/tb/src/hdl/x.sv src/tb/common/src/hdl/x.sv \
    projects/grp/p/src/hdl/private/v_src/top.sv ip_projects/grp/foo/src/hdl/top.sv
# A .gitkeep is exempt only as an empty regular file: content or a
# link under that name is refused like any other file there.
prot_case "git-commit refuses a non-empty .gitkeep below src/hdl/private/<name> (1)" 1 \
    $H/private/t/v_src/.gitkeep ip_projects/t_ip/src/hdl/sub/.gitkeep \
    $H/private/v_src/cpu/t/include/.gitkeep $H/import/t/v_src/.gitkeep
mkdir -p "$WORK/$H/private/t"
ln -s ../../../../docs/x.md "$WORK/$H/private/t/.gitkeep"
w add -f -- $H/private/t/.gitkeep
PROT_RULE=1
expect_ok "git-commit refuses a symbolic link named .gitkeep below src/hdl (1)" \
    prot_refused $H/private/t/.gitkeep
PROT_RULE='[1-6]'
prot_restore

# R2: git-commit refuses every path below src/hdl/private/ that the
# commit adds or changes, also an empty .gitkeep, also force-added.
# Each path on its own. The README defines the refusal as rule 1,
# and rule 1 is the first that matches these paths (CR-002).
for p in $H/private/.gitkeep $H/private/x/.gitkeep $H/private/x/v_src/include/.gitkeep \
    $H/private/v_src/.gitkeep $H/private/v_src/cpu/t_ip/include/.gitkeep \
    $H/private/vhd_src/cpu/t_ip/.gitkeep $H/private/v_src/common/include/.gitkeep; do
    mk_keep "$p"
    w add -f -- "$p"
    PROT_RULE=1
    expect_ok "git-commit refuses a force-added empty $p (R2)" prot_refused "$p"
    PROT_RULE='[1-6]'
    prot_restore
done
mk_src $H/private/x/v_src/a.sv "$PH"
w add -f -- $H/private/x/v_src/a.sv
PROT_RULE=1
expect_ok "git-commit refuses a force-added $H/private/x/v_src/a.sv (R2)" \
    prot_refused $H/private/x/v_src/a.sv
PROT_RULE='[1-6]'
prot_restore
# The same .gitkeep files of import/ and ai/ stay accepted (R2).
mk_keep $H/import/.gitkeep
mk_keep $H/ai/.gitkeep
expect_ok "git-commit accepts src/hdl/import/.gitkeep and src/hdl/ai/.gitkeep (R2)" \
    commit_accepted "chore: kind directory skeleton"
expect_eq "  committed exactly the two .gitkeep files" \
    "$(printf '%s\n' $H/ai/.gitkeep $H/import/.gitkeep)" "$(last_files)"
prot_restore
# A force-added empty .gitkeep below src/hdl/private/ stops a commit
# that also holds the import/ and ai/ .gitkeep files (R2).
mk_keep $H/import/.gitkeep
mk_keep $H/ai/.gitkeep
mk_keep $H/private/.gitkeep
w add -f -- $H/private/.gitkeep
PROT_RULE=1
expect_ok "git-commit with the three kind .gitkeep files refuses only the private one (R2)" \
    prot_refused $H/private/.gitkeep
PROT_RULE='[1-6]'
expect_eq "  import/ and ai/ .gitkeep not listed as refused" "" \
    "$(grep -F -e "  $H/import/.gitkeep:" -e "  $H/ai/.gitkeep:" "$PROT_LOG")"
prot_restore
# Boundary: the other place rules are unchanged (R2), so a
# force-added empty .gitkeep below src/hdl/ outside private/ is still
# accepted (rule 1 exemption), also for a name that starts with
# 'private'.
R2_KEEP="$H/private2/.gitkeep
$H/privatex/sub/.gitkeep
$H/misc/.gitkeep
$H/import/t/.gitkeep
$H/ai/t/.gitkeep"
while IFS= read -r p; do mk_keep "$p"; w add -f -- "$p"; done <<EOF
$R2_KEEP
EOF
expect_ok "git-commit accepts force-added empty .gitkeep files below src/hdl outside private/ (R2 boundary)" \
    commit_accepted "chore: gitkeep outside private"
expect_eq "  committed exactly those .gitkeep files" \
    "$(printf '%s\n' "$R2_KEEP" | LC_ALL=C sort)" "$(last_files)"
prot_restore

# R1/R2 in a checkout of the earlier main, which tracks the empty
# src/hdl/private/.gitkeep (committed here without git-commit).
mk_keep $H/private/.gitkeep
w add -f -- $H/private/.gitkeep
w commit -qm "chore: earlier skeleton with src/hdl/private/.gitkeep"
MIG_BASE="$(w rev-parse HEAD)"
mk_src docs/mig.md "mig"
expect_ok "git-commit accepts a commit that leaves the tracked src/hdl/private/.gitkeep unchanged (R2)" \
    commit_accepted "docs: unrelated change"
expect_eq "  committed exactly docs/mig.md" "docs/mig.md" "$(last_files)"
w reset -q --hard "$MIG_BASE"; rm -f "$WORK/docs/mig.md"
echo "x" >>"$WORK/$H/private/.gitkeep"
PROT_RULE=1
expect_ok "git-commit refuses a content change of the tracked src/hdl/private/.gitkeep (R2)" \
    prot_refused $H/private/.gitkeep
PROT_RULE='[1-6]'
w reset -q --hard "$MIG_BASE"
if [[ "$(w config --get core.fileMode)" != false ]]; then
    chmod +x "$WORK/$H/private/.gitkeep"
    PROT_RULE=1
    expect_ok "git-commit refuses a mode change of the tracked empty src/hdl/private/.gitkeep (R2)" \
        prot_refused $H/private/.gitkeep
    PROT_RULE='[1-6]'
    w reset -q --hard "$MIG_BASE"
else
    echo "[NOT TESTED] Mode change of src/hdl/private/.gitkeep: core.fileMode is false."
fi
rm -f "$WORK/$H/private/.gitkeep"
expect_ok "git-commit accepts deleting the tracked src/hdl/private/.gitkeep (R1)" \
    commit_accepted "chore: drop src/hdl/private/.gitkeep"
expect_eq "  the commit deletes exactly that file" "$(printf 'D\t%s' $H/private/.gitkeep)" \
    "$(w diff-tree -r --no-commit-id --name-status --no-renames HEAD)"
expect_eq "  nothing below src/hdl/private/ tracked afterwards (R1)" "" "$(w ls-files -- $H/private)"
w reset -q --hard "$MIG_BASE"
w rm -q --cached -- $H/private/.gitkeep
expect_ok "git-commit accepts untracking src/hdl/private/.gitkeep kept on disk (R1)" \
    commit_accepted "chore: untrack src/hdl/private/.gitkeep"
expect_ok "  the file is still on disk" test -f "$WORK/$H/private/.gitkeep"
expect_ok "  the kept file is ignored (R1)" w check-ignore -q $H/private/.gitkeep
expect_eq "  git status lists nothing below src/hdl/private/ (R1)" "" \
    "$(w status --porcelain --untracked-files=all | grep -F " $H/private")"
prot_restore

# R2 (Lead decision on VE-001): every path below a src/hdl/private/
# directory at any depth, with src/hdl/private in any letter case,
# is refused, an empty .gitkeep included (fail closed). Each path on
# its own; rule 1 (CR-002).
# CR-005: on a case-insensitive file system (core.ignoreCase true,
# default macOS) SRC/ and Src/ alias the existing src/ and git may
# record the path with the case of the index: the listing is then
# compared without regard to case (PROT_ICASE).
if [[ "$(w config --get core.ignoreCase)" == true ]]; then
    echo "[INFO] core.ignoreCase is true: the letter-case rows compare the refusal listing case-insensitively."
    PROT_ICASE=yes
fi
for p in src/hdl/Private/.gitkeep src/hdl/PRIVATE/.gitkeep SRC/HDL/private/.gitkeep \
    Src/Hdl/Private/x/.gitkeep ip_projects/t_ip/src/hdl/private/.gitkeep \
    ip_projects/t_ip/src/hdl/Private/sub/.gitkeep projects/t_sys/src/hdl/private/.gitkeep \
    src/tb/common/src/hdl/private/.gitkeep $H/import/t/v_src/src/hdl/private/.gitkeep; do
    mk_keep "$p"
    w add -f -- "$p"
    PROT_RULE=1
    expect_ok "git-commit refuses a force-added empty $p (any case, any depth, R2)" prot_refused "$p"
    PROT_RULE='[1-6]'
    rm -rf "$WORK/SRC" "$WORK/Src"
    prot_restore
done
PROT_ICASE=""
# Boundary: a directory that is not a src/hdl/private/ (another name,
# in any case, or private/ not directly below src/hdl/) keeps the
# rule 1 exemption of an empty .gitkeep (R2).
R2_CASE_KEEP="$H/PRIVATE2/.gitkeep
$H/misc/private/.gitkeep
ip_projects/t_ip/src/hdl/private2/.gitkeep
ip_projects/t_ip/src/hdl/Privatex/.gitkeep"
while IFS= read -r p; do mk_keep "$p"; w add -f -- "$p"; done <<EOF
$R2_CASE_KEEP
EOF
expect_ok "git-commit accepts force-added empty .gitkeep files in directories that are not src/hdl/private/ (R2 boundary, any case)" \
    commit_accepted "chore: gitkeep in other directories"
expect_eq "  committed exactly those .gitkeep files" \
    "$(printf '%s\n' "$R2_CASE_KEEP" | LC_ALL=C sort)" "$(last_files)"
prot_restore
# CR-001: R2 keeps the exemptions of rule 1 unchanged (Lead
# decision). These rows pin the current behaviour, not a goal: a
# nested src/hdl/private/ inside a readable language directory (A5:
# of the new layout; the earlier layout is refused above) and one
# below ip/hanaesori/ are exempt, so an empty .gitkeep there is
# accepted. Each path on its own.
for p in $H/import/v_src/cpu/t/src/hdl/private/.gitkeep ip/hanaesori/2023_1/foo_v1_0/src/hdl/private/.gitkeep; do
    mk_keep "$p"
    w add -f -- "$p"
    case "$p" in
        ip/*) ex="released-IP exemption" ;;
        *) ex="readable-directory exemption" ;;
    esac
    expect_ok "git-commit accepts a force-added empty $p (pins the unchanged $ex of rule 1, R2)" \
        commit_accepted "chore: exempt gitkeep"
    expect_eq "  committed exactly that file" "$p" "$(last_files)"
    prot_restore
done
# (2) A .gitignore below a src/hdl/ (outside the readable places
# also class (1)).
prot_case "git-commit refuses force-added .gitignore files below src/hdl (2)" '[12]' \
    $H/.gitignore $H/private/t/.gitignore $H/import/t/.gitignore ip_projects/t_ip/src/hdl/.gitignore \
    $H/import/.gitignore $H/private/v_src/cpu/t/.gitignore $H/import/t/v_src/.gitignore
prot_case "git-commit refuses force-added .gitignore files in readable language directories (2)" 2 \
    projects/t_sys/src/hdl/instance/v_src/.gitignore $H/import/v_src/cpu/t/.gitignore \
    $H/ai/vhd_src/bus/t/sub/.gitignore $H/import/v_src/.gitignore $H/ai/vhd_src/.gitignore
mkdir -p "$WORK/$H/import/v_src/cpu/t"
echo "# local" >"$WORK/$H/import/v_src/cpu/t/.gitignore"
mk_src docs/gi.md "gi"
GI_HEAD="$(w rev-parse HEAD)"
mk git-commit MSG="docs: gitignore in v_src" >"$OUT" 2>&1
GI_COMMITTED=""
[[ "$(w rev-parse HEAD)" == "$GI_HEAD" ]] || GI_COMMITTED="$(last_files)"
expect_eq "git-commit never commits a .gitignore in a readable language directory (2)" "" \
    "$(printf '%s\n' "$GI_COMMITTED" | grep -F "$H/import/v_src/cpu/t/.gitignore")"
prot_restore
# (3) HDL files outside the HDL places.
prot_case "git-commit refuses HDL outside the HDL places (3)" 3 \
    src/rtl/top.sv src/top.sv top.v docs/x.vhd ip_projects/foo/rtl/top.v \
    ip_projects/foo/package/hdl/top.sv ip_projects/foo/src/top.sv src/tb/x.sv \
    src/fw/t_ip/x.vh src/app/t_sys/x.svh
prot_case "git-commit refuses HDL in any letter case outside the HDL places (3)" 3 \
    projects/t_sys/src/x.SV common/x.VHDL projects/t_sys/docs/x.Vhd \
    ip_projects/foo/rtl/T.SVH ip_projects/foo/rtl/T.VH
prot_case "git-commit refuses HDL below src/HDL (upper case) (1 or 3)" '[13]' \
    src/HDL/private/foo/v_src/top.sv
mk_src src/rtl/plain.sv "$PH"
mk_src ip_projects/foo/rtl/plain.v "$PH"
PROT_RULE=3
expect_ok "git-commit refuses HDL outside the HDL places without force-add (3)" \
    prot_refused src/rtl/plain.sv ip_projects/foo/rtl/plain.v
PROT_RULE='[1-6]'
prot_restore
# (5) rtl_common/hdl/ (HDL files there are also class (3)).
prot_case "git-commit refuses force-added rtl_common/hdl HDL files (3 or 5)" '[35]' \
    ip_projects/rtl_common/hdl/x_sync.sv ip_projects/rtl_common/hdl/include/x_defs.svh
prot_case "git-commit refuses force-added rtl_common/hdl non-HDL files (5)" 5 \
    ip_projects/rtl_common/hdl/README.md ip_projects/rtl_common/hdl/include/x.mem
prot_case "git-commit refuses force-added HDL in rtl_common/tb (3)" 3 \
    ip_projects/rtl_common/tb/sv/x_chk.sv

# (6) HDL below ip/hanaesori/ without a 'pragma protect' block
# (SR2-004). Released IP holds encrypted HDL only; dummy blocks.
# enc_v <path>: Verilog form; enc_vhd <path>: VHDL form.
enc_v() {
    mkdir -p "$(dirname "$WORK/$1")"
    printf '%s\n' '`pragma protect begin_protected' '`pragma protect version = 1' \
        '`pragma protect data_block' 'ZHVtbXkgZGF0YQ==' '`pragma protect end_protected' >"$WORK/$1"
}
enc_vhd() {
    mkdir -p "$(dirname "$WORK/$1")"
    printf '%s\n' '`protect begin_protected' '`protect version = 1' \
        '`protect data_block' 'ZHVtbXkgZGF0YQ==' '`protect end_protected' >"$WORK/$1"
}
REL=ip/hanaesori/2023_1/foo_v1_0
prot_case "git-commit refuses plain HDL below ip/hanaesori (6, SR2-004)" 6 \
    $REL/hdl/top.v $REL/src/hdl/top.sv $REL/hdl/top.vhd
mk_src $REL/hdl/plain.v "$PH"
mk_src $REL/hdl/plain.VHDL "-- plain"
PROT_RULE=6
expect_ok "git-commit refuses plain HDL below ip/hanaesori without force-add (6, SR2-004)" \
    prot_refused $REL/hdl/plain.v $REL/hdl/plain.VHDL
PROT_RULE='[1-6]'
prot_restore
enc_v $REL/hdl/foo_v1_0.v
enc_v $REL/src/hdl/foo_core.sv
enc_vhd $REL/hdl/foo_pkg.vhd
mk_src $REL/component.xml "<component/>"
mk_src $REL/xgui/foo_v1_0.tcl "# xgui"
expect_ok "git-commit commits protected HDL, component.xml, and xgui Tcl below ip/hanaesori (SR2-004)" \
    commit_accepted "feat: released IP files"
expect_eq "  committed exactly the five files" \
    "$(printf '%s\n' $REL/component.xml $REL/hdl/foo_pkg.vhd $REL/hdl/foo_v1_0.v \
        $REL/src/hdl/foo_core.sv $REL/xgui/foo_v1_0.tcl | LC_ALL=C sort)" "$(last_files)"
prot_restore
ign_matrix "protected: Vivado project files below ip/hanaesori ignored (SR2-004)" yes \
    $REL/foo.xpr $REL/proj/foo.xpr $REL/proj/foo.cache/x.txt $REL/proj/foo.runs/x.txt \
    $REL/proj/foo.gen/x.txt $REL/proj/foo.hw/x.txt $REL/proj/foo.sim/x.txt \
    $REL/proj/foo.ip_user_files/x.txt $REL/proj/foo.srcs/sources_1/x.v
ign_matrix "protected: *.srcs/ ignored everywhere (SR2-004)" yes \
    projects/p/vivado/p.srcs/sources_1/new/x.v projects/p/vivado/p.srcs/constrs_1/x.xdc \
    ip_projects/t_ip/vivado/t.srcs/x.v x.srcs/y.txt

# (4) The local assistant configuration files. Their names are
# read from the section "Local Assistant Configuration" of the
# workspace .gitignore, the source git_workflow.sh reads as well:
# three file names (.mcp.json since round 2, SR2-006) and one
# directory name (trailing '/').
assist_raw() {
    awk 'f == 2 && /^# =/ { exit }
         f == 2 && /^[^#!]/ { print }
         f == 1 && /^# =/ { f = 2 }
         /^# Local Assistant Configuration/ { f = 1 }' "$WORK/.gitignore" |
        sed -e 's/[[:space:]]*$//' -e 's|^/||'
}
AS_FILES="$(assist_raw | grep -v '/$' || true)"
AS_DIRS="$(assist_raw | grep '/$' | sed 's|/$||' || true)"
expect_eq "fixture: local assistant names in the workspace .gitignore (3 files, 1 directory)" \
    "3 1" "$(printf '%s\n' "$AS_FILES" | grep -c .) $(printf '%s\n' "$AS_DIRS" | grep -c .)"
# SR2-006: .mcp.json is ignored and refused like the other names.
ign_matrix "protected: .mcp.json ignored at the root, in projects, and below ip/hanaesori (SR2-006)" yes \
    .mcp.json projects/t_sys/.mcp.json ip_projects/t_ip/.mcp.json docs/.mcp.json \
    ip/hanaesori/2023_1/foo_v1_0/.mcp.json ip/hanaesori/2023_1/foo_v1_0/xgui/.mcp.json
prot_case "git-commit refuses force-added .mcp.json files (4, SR2-006)" 4 \
    .mcp.json projects/t_sys/.mcp.json ip_projects/t_ip/.mcp.json \
    ip/hanaesori/2023_1/foo_v1_0/.mcp.json
AS_PATHS=""
AS_REL=""
while IFS= read -r n; do
    [[ -n "$n" ]] || continue
    AS_PATHS="$AS_PATHS $n docs/$n ip_projects/t_ip/$n projects/t_sys/docs/$n"
    AS_REL="$AS_REL ip/hanaesori/2023_1/foo_v1_0/$n ip/hanaesori/2023_1/foo_v1_0/xgui/$n"
done <<EOF
$AS_FILES
EOF
while IFS= read -r n; do
    [[ -n "$n" ]] || continue
    AS_PATHS="$AS_PATHS $n/settings.json projects/t_sys/$n/x.json ip_projects/t_ip/$n/sub/x.md"
    AS_REL="$AS_REL ip/hanaesori/2023_1/foo_v1_0/$n/settings.json"
done <<EOF
$AS_DIRS
EOF
# shellcheck disable=SC2086
ign_matrix "protected: local assistant files below ip/hanaesori/<ver>/<ip>/ ignored (CR-002)" yes $AS_REL
# shellcheck disable=SC2086
prot_case "git-commit refuses force-added local assistant files (4)" 4 $AS_PATHS
# shellcheck disable=SC2086
prot_case "git-commit refuses force-added local assistant files below ip/hanaesori (4)" 4 $AS_REL
AS_ONE="$(printf '%s\n' "$AS_FILES" | sed -n 1p)"
if [[ -n "$AS_ONE" ]]; then
    mk_src "docs/$AS_ONE" "x"
    w add -f -- "docs/$AS_ONE"
    w commit -qm "chore: local assistant file from before the check"
    AS_BASE="$(w rev-parse HEAD)"
    echo "change" >>"$WORK/docs/$AS_ONE"
    PROT_RULE=4
    expect_ok "git-commit refuses a modified tracked local assistant file (4)" prot_refused "docs/$AS_ONE"
    PROT_RULE='[1-6]'
    w reset -q --hard "$AS_BASE"
    rm -f "$WORK/docs/$AS_ONE"
    expect_ok "git-commit allows deleting a tracked local assistant file" \
        commit_accepted "chore: remove local assistant file"
    prot_restore
fi
# Without the names the check cannot run: the commit is refused.
sed 's/^# Local Assistant Configuration/# Local Settings/' "$WORK/.gitignore" >"$TMP/gi_nosec"
cp "$TMP/gi_nosec" "$WORK/.gitignore"
mk_src docs/ok.md "ok"
NS_HEAD="$(w rev-parse HEAD)"
expect_fail "git-commit refuses when the local assistant names cannot be read (fail closed)" \
    "Cannot read the local assistant names" mk git-commit MSG="docs: names missing"
expect_eq "  no commit" "$NS_HEAD" "$(w rev-parse HEAD)"
prot_restore
# Rule 4 matches the names in any letter case; such a name is not
# ignored on a case-sensitive file system, so git add -A adds it.
AS_UP="$(printf '%s' "$AS_ONE" | tr '[:lower:]' '[:upper:]')"
AS_DUP="$(printf '%s\n' "$AS_DIRS" | sed -n 1p | tr '[:lower:]' '[:upper:]')"
expect_ok "fixture: upper-case names differ from the names" \
    test "$AS_UP" != "$AS_ONE" -a "$AS_DUP" != "$(printf '%s\n' "$AS_DIRS" | sed -n 1p)"
mk_src "docs/$AS_UP" "x"
mk_src "projects/t_sys/$AS_DUP/x.json" "x"
PROT_RULE=4
expect_ok "git-commit refuses local assistant names in upper case (4, any letter case)" \
    prot_refused "docs/$AS_UP" "projects/t_sys/$AS_DUP/x.json"
PROT_RULE='[1-6]'
prot_restore

# SR2-005 = CR2-012 (R3): the names are the union of the section
# in HEAD and in the working tree; the reader stops at the next
# section header; a working-tree section that yields no name or
# holds an entry that is not a plain name fails closed.
# assist_edit <empty|other|slash|glob>: rewrite the entries of the
# working-tree section, header kept: drop them all, replace them by
# one other plain name, or give the first a leading slash or a glob.
assist_edit() {
    awk -v mode="$1" '
        s == 2 && /^# =/ { s = 0 }
        s == 2 && /^[^#[:space:]]/ {
            if (mode == "empty") next
            if (mode == "other") { if (!done) print "notes.local"; done = 1; next }
            if (!done) { done = 1; if (mode == "slash") print "/" $0; else print $0 "*"; next }
        }
        s == 1 && /^# =/ { s = 2 }
        /^# Local Assistant Configuration/ { s = 1 }
        { print }' "$WORK/.gitignore" >"$TMP/gi_edit"
    cp "$TMP/gi_edit" "$WORK/.gitignore"
}
AS_FAIL_CLOSED='Cannot read the local assistant names'
AS_NOT_PLAIN="Not a plain name in the \.gitignore section 'Local Assistant Configuration'"
assist_edit empty
expect_eq "fixture: emptied section yields no name" "" "$(assist_raw)"
mk_src "docs/$AS_ONE" "x"
w add -f -- "docs/$AS_ONE"
R3_HEAD="$(w rev-parse HEAD)"
expect_fail "git-commit refuses a force-added assistant file when the section is emptied (SR2-005)" \
    "$AS_FAIL_CLOSED" mk git-commit MSG="docs: section emptied"
expect_eq "  no commit" "$R3_HEAD" "$(w rev-parse HEAD)"
prot_restore
assist_edit empty
mk_src docs/ok.md "ok"
R3_HEAD="$(w rev-parse HEAD)"
expect_fail "git-commit fails closed on an emptied section, also without an assistant file (SR2-005)" \
    "$AS_FAIL_CLOSED" mk git-commit MSG="docs: section emptied, no assistant file"
expect_eq "  no commit" "$R3_HEAD" "$(w rev-parse HEAD)"
prot_restore
assist_edit other
expect_eq "fixture: section with one other plain name" "notes.local" "$(assist_raw)"
mk_src "docs/$AS_ONE" "x"
w add -f -- "docs/$AS_ONE"
# The working-tree section ignores notes.local: force-add it.
mk_src docs/notes.local "x"
w add -f -- docs/notes.local
PROT_RULE=4
expect_ok "git-commit refuses names of HEAD's and of the working tree's section (4, SR2-005)" \
    prot_refused "docs/$AS_ONE" docs/notes.local
PROT_RULE='[1-6]'
prot_restore
assist_edit other
mk_src docs/ok.md "ok"
expect_ok "git-commit accepts a working-tree section with other plain names (SR2-005)" \
    commit_accepted "chore: other local names"
prot_restore
for r3 in slash glob; do
    assist_edit "$r3"
    mk_src docs/ok.md "ok"
    R3_HEAD="$(w rev-parse HEAD)"
    expect_fail "git-commit fails closed on a section entry with a $r3 (SR2-005)" \
        "$AS_NOT_PLAIN" mk git-commit MSG="docs: entry with a $r3"
    expect_eq "  no commit" "$R3_HEAD" "$(w rev-parse HEAD)"
    prot_restore
done
# The pathspec environment variables of git do not change the
# checks (CR2-011): under each of them git-commit behaves as
# without it. One variable at a time (glob and noglob exclude
# each other).
pv_run() { ( export "$1=1"; shift; "$@" ); }
for pv in GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS; do
    mk_src $H/private/t/v_src/pv.sv "$PH"
    w add -f -- $H/private/t/v_src/pv.sv
    PROT_RULE=1
    expect_ok "git-commit with $pv=1 refuses a force-added src/hdl/private path (1, CR2-011)" \
        pv_run "$pv" prot_refused $H/private/t/v_src/pv.sv
    prot_restore
    mk_src src/rtl/pv.v "$PH"
    PROT_RULE=3
    expect_ok "git-commit with $pv=1 refuses untracked HDL outside the HDL places (3, CR2-011)" \
        pv_run "$pv" prot_refused src/rtl/pv.v
    PROT_RULE='[1-6]'
    prot_restore
    mk_src docs/pv.md "pv"
    expect_ok "git-commit with $pv=1 commits a change of allowed files only (CR2-011)" \
        pv_run "$pv" mk git-commit MSG="docs: pathspec variable"
    expect_eq "  committed exactly the allowed file" "docs/pv.md" "$(last_files)"
    prot_restore
done

# SR2-007: a path that appears between the check and the staging is
# not committed unchecked (the staged set must be a subset of the
# checked list). A git shim writes an HDL file outside the HDL
# places right before the real 'git add -A' (not the dry run).
SR7_GIT="$(command -v git)"
SR7_LATE=src/rtl/late.v
SR7_MSG='staged but not checked'
SR7_HINT='to unstage one: git restore --staged -- <path>'
mkdir -p "$TMP/shim_late"
cat >"$TMP/shim_late/git" <<EOF
#!/bin/sh
case " \$* " in
    *" --dry-run "*|*" -n "*) ;;
    *" add -A "*|*" add --all "*)
        mkdir -p "$WORK/src/rtl"
        printf '%s\n' '$PH' >"$WORK/$SR7_LATE" ;;
esac
exec "$SR7_GIT" "\$@"
EOF
chmod +x "$TMP/shim_late/git"
sr7_commit() { ( export PATH="$TMP/shim_late:$PATH"; mk git-commit MSG="docs: late path" ); }
mk_src docs/sr7.md "sr7"
SR7_HEAD="$(w rev-parse HEAD)"
expect_fail "git-commit refuses a staged path that was not checked (SR2-007)" "$SR7_MSG" sr7_commit
cp "$OUT" "$TMP/sr7_out.txt"
# VE-027: the unchecked paths follow their own header line.
expect_eq "  lists exactly the late path below 'Staged but not checked:' (VE-027)" "  $SR7_LATE" \
    "$(sed -n '/^\[ERROR\] Staged but not checked:$/,/^\[INFO\]/{/^  /p;}' "$TMP/sr7_out.txt")"
expect_ok "  fixture: the shim wrote the late path" test -f "$WORK/$SR7_LATE"
expect_eq "  no commit" "$SR7_HEAD" "$(w rev-parse HEAD)"
prot_restore
# The refusal of a force-added path says how to unstage it.
mk_src $H/private/t/v_src/f.sv "$PH"
w add -f -- $H/private/t/v_src/f.sv
expect_ok "git-commit refuses a force-added path" prot_refused $H/private/t/v_src/f.sv
expect_ok "  and prints how to unstage it (SR2-007)" grep -qF -- "$SR7_HINT" "$PROT_LOG"
prot_restore

# One refused path stops the whole commit.
mk_src docs/ok.md "ok"
mk_src $H/import/v_src/cpu/t/ok.v "$PH"
mk_src $H/private/t/v_src/p.sv "$PH"
w add -f -- $H/private/t/v_src/p.sv
expect_ok "git-commit with allowed files and one protected path commits nothing" \
    prot_refused $H/private/t/v_src/p.sv
expect_eq "  allowed files not listed as refused" "" \
    "$(grep -F -e "  docs/ok.md:" -e "  $H/import/v_src/cpu/t/ok.v:" "$PROT_LOG")"
prot_restore
# The same with a force-added new-layout private file (A5).
mk_src docs/ok.md "ok"
mk_src $H/ai/v_src/mem/t/ok.sv "$PH"
mk_src $H/private/v_src/mem/t/p.sv "$PH"
w add -f -- $H/private/v_src/mem/t/p.sv
PROT_RULE=1
expect_ok "git-commit with new-layout allowed files and one new-layout private path commits nothing (A5)" \
    prot_refused $H/private/v_src/mem/t/p.sv
PROT_RULE='[1-6]'
expect_eq "  allowed files not listed as refused (A5)" "" \
    "$(grep -F -e "  docs/ok.md:" -e "  $H/ai/v_src/mem/t/ok.sv:" "$PROT_LOG")"
prot_restore

# Already tracked protected files (committed without git-commit).
for p in $H/private/t/v_src/tr1.sv $H/private/t/.gitignore src/rtl/tr3.v \
    ip_projects/rtl_common/hdl/tr5.svh; do
    mk_src "$p" "$PH"
    w add -f -- "$p"
done
w commit -qm "chore: protected files from before the check"
PROT_BASE="$(w rev-parse HEAD)"
for p in $H/private/t/v_src/tr1.sv $H/private/t/.gitignore src/rtl/tr3.v \
    ip_projects/rtl_common/hdl/tr5.svh; do
    echo "// change" >>"$WORK/$p"
    expect_ok "git-commit refuses a modified tracked $p" prot_refused "$p"
    w reset -q --hard "$PROT_BASE"
done
w mv -- $H/private/t/v_src/tr1.sv $H/private/t/v_src/tr1b.sv
expect_ok "git-commit refuses a tracked protected file renamed in place" \
    prot_refused $H/private/t/v_src/tr1b.sv
w reset -q --hard "$PROT_BASE"
rm -f "$WORK/$H/private/t/v_src/tr1.sv" "$WORK/$H/private/t/.gitignore" "$WORK/src/rtl/tr3.v" \
    "$WORK/ip_projects/rtl_common/hdl/tr5.svh"
expect_ok "git-commit allows deleting tracked protected files" \
    commit_accepted "refactor: remove protected files"
expect_eq "  only the four deletions committed" \
    "$(printf 'D\t%s\n' $H/private/t/.gitignore $H/private/t/v_src/tr1.sv \
        ip_projects/rtl_common/hdl/tr5.svh src/rtl/tr3.v | LC_ALL=C sort)" \
    "$(w diff-tree -r --no-commit-id --name-status --no-renames HEAD | LC_ALL=C sort)"
w reset -q --hard "$PROT_BASE"
w rm -q -- src/rtl/tr3.v
expect_ok "git-commit allows a staged deletion of a tracked protected file" \
    commit_accepted "refactor: remove protected file"
prot_restore

# CR2-003: a tracked protected HDL file with a real name, untracked
# with git rm --cached and kept on disk: the commit carries only
# its removal and is accepted.
hdl $H/private/t/v_src/rn.sv "// Engineer     : $REAL_NAME"
w add -f -- $H/private/t/v_src/rn.sv
w commit -qm "chore: protected file with a real name from before the check"
w rm -q --cached -- $H/private/t/v_src/rn.sv
expect_ok "git-commit accepts untracking a protected file with a real name (CR2-003)" \
    commit_accepted "chore: untrack protected file"
expect_eq "  the commit removes exactly that file" "$(printf 'D\t%s' $H/private/t/v_src/rn.sv)" \
    "$(w diff-tree -r --no-commit-id --name-status --no-renames HEAD)"
expect_ok "  the file is still on disk" test -f "$WORK/$H/private/t/v_src/rn.sv"
expect_ok "  the file is ignored" w check-ignore -q $H/private/t/v_src/rn.sv
prot_restore

# CR2-005: a board hdl/ directory is not an HDL place (rule 3).
mk_src boards/xilinx/zedboard/hdl/b.v "$PH"
PROT_RULE=3
expect_ok "git-commit refuses HDL in a board hdl/ directory (3, CR2-005)" \
    prot_refused boards/xilinx/zedboard/hdl/b.v
PROT_RULE='[1-6]'
prot_restore

# Every allowed place still commits. R1/R2: $H/private/.gitkeep and
# the force-added $H/private/t/v_src/include/.gitkeep are no allowed
# places any more (refused above). R2: $H/ai/.gitkeep listed with
# $H/import/.gitkeep. A5: the readable places of import/ and ai/
# are the new layout (the earlier one is refused above), every
# category, the shared common/, licence and notice files, and the
# .gitkeep files of make ip.
POS="$H/import/v_src/cpu/t/a.v
$H/import/v_src/cpu/t/include/b.svh
$H/import/vhd_src/bus/t/c.vhd
$H/import/v_src/cpu/t/README.md
$H/import/v_src/cpu/t/LICENSE
$H/import/vhd_src/bus/t/NOTICE
$H/ai/v_src/mem/t/sub/d.SV
$H/ai/vhd_src/peripheral/t/e.vhdl
$H/ai/v_src/common/f.sv
$H/import/vhd_src/common/g.vhd
$H/ai/v_src/peripheral/t/include/.gitkeep
$H/ai/vhd_src/peripheral/t/.gitkeep
$H/import/.gitkeep
$H/ai/.gitkeep
projects/t_sys/src/hdl/.gitkeep
projects/t_sys/src/hdl/instance/v_src/f.v
projects/t_sys/src/hdl/instance/vhd_src/g.VHD
projects/t_sys/src/tb/h.sv
projects/t_sys/src/tb/sub/i.vhd
ip_projects/t_ip/src/hdl/.gitkeep
ip_projects/t_ip/src/tb/j.sv
ip_projects/t_ip/src/tb/include/k.svh
src/tb/common/sv/l.sv
src/tb/common/include/m.vh
ip/hanaesori/2023_1/foo_v1_0/hdl/foo_v1_0.v
ip/hanaesori/2023_1/foo_v1_0/component.xml
src/fw/t_ip/drv.c
docs/notes.md"
FORCED_KEEP="ip_projects/t_ip/src/hdl/sub/.gitkeep"
while IFS= read -r p; do
    case "$p" in
        */.gitkeep) mk_keep "$p" ;;
        ip/hanaesori/*.v) enc_v "$p" ;;
        *) mk_src "$p" "$PH" ;;
    esac
done <<EOF
$POS
EOF
while IFS= read -r p; do mk_keep "$p"; w add -f -- "$p"; done <<EOF
$FORCED_KEEP
EOF
expect_ok "git-commit commits every allowed place (and force-added .gitkeep files)" \
    commit_accepted "feat: allowed places"
expect_eq "  committed exactly the allowed files" \
    "$(printf '%s\n%s\n' "$POS" "$FORCED_KEEP" | LC_ALL=C sort)" "$(last_files)"
prot_restore

# SR-004: the Engineer check covers VHDL (.vhd .vhdl, any case).
# vhd <path> <header line>: write a VHDL file with the line.
vhd() {
    mkdir -p "$(dirname "$WORK/$1")"
    printf '%s\n' "$2" 'entity e is end entity;' >"$WORK/$1"
}
vhd "$CHK/v_ok.vhd" "-- Engineer     : <engineer>"
vhd "$CHK/V_OK2.VHDL" "--Engineer:<engineer>"
vhd "$CHK/v_ok3.Vhd" "$(printf -- '--\tEngineer\t:\t<engineer>')"
vhd "$H/import/vhd_src/bus/t/v_ok4.vhdl" "-- Engineer     : <engineer>"
vhd projects/t_sys/src/hdl/instance/vhd_src/v_ok5.vhd "-- Engineer     : <engineer>"
vhd "$CHK/v_none.vhd" "-- Engineering notes: see docs"
expect_ok "git-commit accepts the placeholder in VHDL (.vhd .VHDL .Vhd .vhdl)" \
    commit_accepted "feat: vhdl placeholder"
prot_restore
vhd "$CHK/v_r1.vhd" "-- Engineer     : $REAL_NAME"
expect_ok "git-commit refuses a real name (.vhd)" commit_refused "$CHK/v_r1.vhd"
prot_restore
vhd "$CHK/v_r2.vhdl" "--Engineer:$REAL_NAME"
vhd "$CHK/V_R3.VHD" "-- Engineer     : $REAL_NAME"$'\r'
vhd "$CHK/v_r4.Vhdl" "$(printf -- '--\tEngineer\t:\t%s' "$REAL_NAME")"
expect_ok "git-commit refuses real names (.vhdl, .VHD with CR, .Vhdl with tabs)" \
    commit_refused "$CHK/v_r2.vhdl" "$CHK/V_R3.VHD" "$CHK/v_r4.Vhdl"
prot_restore
vhd "$CHK/v_r5.vhd" "--! Engineer : $REAL_NAME"
vhd "$H/import/vhd_src/bus/t/v_r6.vhd" "-- Engineer     : $REAL_NAME"
vhd projects/t_sys/src/hdl/instance/vhd_src/v_r7.VHDL "-- Engineer     : $REAL_NAME"
expect_ok "git-commit refuses real names in VHDL doc comments and readable places" \
    commit_refused "$CHK/v_r5.vhd" "$H/import/vhd_src/bus/t/v_r6.vhd" \
    projects/t_sys/src/hdl/instance/vhd_src/v_r7.VHDL
prot_restore
expect_eq "workspace tree clean after the protected-path checks" "" "$(w status --porcelain)"
expect_eq "HEAD back at the base after the protected-path checks" "$TRK_BASE" "$(w rev-parse HEAD)"

# ============================================================
# Special File Names (git-commit path checks)
# ============================================================
# Git prints names with non-ASCII bytes, '"', or '\' C-quoted.
# The forbidden-file checks must see the raw names, also below
# ip_projects/.

U_E="$(printf '\303\251')"   # e acute
U_N="$(printf '\303\261')"   # n tilde
U_U="$(printf '\303\274')"   # u diaeresis
SP_LOG="$TMP/special_refused.txt"

# refused_with <pattern> <git-commit arguments...>: git-commit
# fails with <pattern>; HEAD unchanged.
refused_with() {
    local pattern="$1" wh rc=0
    shift
    wh="$(w rev-parse HEAD)"
    if mk git-commit "$@" >"$SP_LOG" 2>&1; then echo "unexpected success"; rc=1; fi
    cat "$SP_LOG"
    grep -qE -- "$pattern" "$SP_LOG" || { echo "message '$pattern' not found"; rc=1; }
    [[ "$(w rev-parse HEAD)" == "$wh" ]] || { echo "HEAD changed"; rc=1; }
    return $rc
}

# committed_files <git function>: paths of the last commit, raw.
committed_files() {
    "$1" diff-tree -r -z --no-commit-id --name-only --no-renames HEAD |
        tr '\0' '\n' | LC_ALL=C sort
}

# forbidden_case <name> <path>: force-added <path> is refused.
forbidden_case() {
    mkdir -p "$(dirname "$WORK/$2")"
    echo "secret" >"$WORK/$2"
    w add -f -- "$2"
    expect_ok "$1" refused_with "must not be tracked" MSG="feat: forbidden file"
    w reset -q --hard "$CHK_BASE"
    rm -f "$WORK/$2"
}

forbidden_case "git-commit refuses force-added ASCII .key" "plain.key"
forbidden_case "git-commit refuses force-added non-ASCII .key" "k${U_E}y.key"
forbidden_case "git-commit refuses force-added non-ASCII local/ file" "local/${U_N}.txt"
forbidden_case "git-commit refuses force-added .pem with a space" "a b.pem"
forbidden_case "git-commit refuses force-added .log with a quote" 'q"uote.log'
forbidden_case "git-commit refuses force-added .jou with a backslash" 'back\slash.jou'
forbidden_case "git-commit refuses force-added non-ASCII .env file" ".env.${U_U}"
expect_eq "workspace tree clean after the forbidden-file checks" "" "$(w status --porcelain)"

mkdir -p "$WORK/$CHK/d${U_U}r"
echo "KEY=value" >"$WORK/$CHK/d${U_U}r/.env.example"
expect_ok "git-commit allows .env.example in a non-ASCII directory" \
    commit_accepted "docs: env example in special directory"
expect_eq ".env.example in a non-ASCII directory committed" "$CHK/d${U_U}r/.env.example" \
    "$(committed_files w)"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

mkdir -p "$WORK/$CHK"
echo "notes" >"$WORK/$CHK/n${U_U}tes.md"
echo "quote" >"$WORK/$CHK/say \"hi\".txt"
echo "backslash" >"$WORK/$CHK/back\\slash.txt"
echo "space" >"$WORK/$CHK/my notes.txt"
hdl "$CHK/m${U_U}d.sv" "// Engineer     : <engineer>"
expect_ok "git-commit allows non-ASCII, quote, backslash, and space names" \
    commit_accepted "docs: special file names"
expect_eq "special-name files committed" \
    "$(printf '%s\n' "$CHK/back\\slash.txt" "$CHK/m${U_U}d.sv" "$CHK/my notes.txt" \
        "$CHK/n${U_U}tes.md" "$CHK/say \"hi\".txt" | LC_ALL=C sort)" \
    "$(committed_files w)"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

hdl "$CHK/q\"x.sv" "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses a real name in a file with a quote in its name" \
    commit_refused "$CHK/q\"x.sv"
chk_restore
expect_eq "workspace tree clean after the special-name checks" "" "$(w status --porcelain)"

# ip_projects/: special names in several IP projects and in
# ip_projects/ itself are committed together (no project scope).
IPW="$WORK/ip_projects"
# ip_restore: drop the ip_projects/ test files and return to the
# last accepted commit.
ip_restore() {
    rm -rf "$IPW/other_ip" "$IPW/demo_ipx" "$IPW/R${U_E}ADME_${U_U}.md" \
        "$IPW/demo_ip/docs/${U_U}n${U_E}.md" "$IPW/demo_ip/docs/say \"hi\".txt" \
        "$IPW/demo_ip/docs/back\\slash.txt" "$IPW/demo_ip/k${U_E}y.key"
    w reset -q --hard "$CHK_BASE"
}

mkdir -p "$IPW/other_ip/docs" "$IPW/demo_ipx"
echo "unicode" >"$IPW/demo_ip/docs/${U_U}n${U_E}.md"
echo "quote" >"$IPW/demo_ip/docs/say \"hi\".txt"
echo "backslash" >"$IPW/demo_ip/docs/back\\slash.txt"
echo "other" >"$IPW/other_ip/docs/${U_U}.md"
echo "prefix" >"$IPW/demo_ipx/${U_U}.txt"
echo "root" >"$IPW/R${U_E}ADME_${U_U}.md"
expect_ok "git-commit accepts special names in several IP projects" \
    commit_accepted "docs: special names in ip_projects"
expect_eq "ip_projects special-name files committed" \
    "$(printf '%s\n' "ip_projects/R${U_E}ADME_${U_U}.md" "ip_projects/demo_ip/docs/${U_U}n${U_E}.md" \
        "ip_projects/demo_ip/docs/back\\slash.txt" "ip_projects/demo_ip/docs/say \"hi\".txt" \
        "ip_projects/demo_ipx/${U_U}.txt" "ip_projects/other_ip/docs/${U_U}.md" | LC_ALL=C sort)" \
    "$(committed_files w)"
CHK_BASE="$(w rev-parse HEAD)"; ip_restore

echo "secret" >"$IPW/demo_ip/k${U_E}y.key"
w add -f -- "ip_projects/demo_ip/k${U_E}y.key"
expect_ok "git-commit refuses a force-added non-ASCII .key in ip_projects/" \
    refused_with "must not be tracked" REPO=ip_projects MSG="feat: project key"
expect_ok "  .key listed with its raw name" grep -qxF -- "  ip_projects/demo_ip/k${U_E}y.key" "$SP_LOG"
ip_restore
expect_eq "workspace tree clean after the ip_projects special-name checks" "" "$(w status --porcelain)"

# ============================================================
# Refusal Listings (git-commit)
# ============================================================
# Each offending path on its own line, indented by two spaces,
# with control characters shown as '?': no raw ESC, CR, or
# newline from a file name reaches the terminal.

ESC="$(printf '\033')"
CR="$(printf '\r')"

# listing_ok <log> <line...>: every <line> is a whole line of the
# log, and the log has no ESC or CR byte.
listing_ok() {
    local log="$1" line rc=0
    shift
    for line in "$@"; do
        grep -qxF -- "$line" "$log" || { echo "line not found: [$line]"; rc=1; }
    done
    if LC_ALL=C grep -q "$ESC" "$log"; then echo "raw ESC in the output"; rc=1; fi
    if LC_ALL=C grep -q "$CR" "$log"; then echo "raw CR in the output"; rc=1; fi
    return $rc
}

forbidden_case "git-commit refuses force-added .key with ESC in its name" "k${ESC}[31my.key"
expect_ok "forbidden listing shows ESC as '?'" listing_ok "$SP_LOG" "  k?[31my.key"
forbidden_case "git-commit refuses force-added .key with a newline in its name" "new"$'\n'"line.key"
expect_ok "forbidden listing shows a newline as '?'" listing_ok "$SP_LOG" "  new?line.key"
forbidden_case "git-commit refuses force-added .key with CR in its name" "cr${CR}.key"
expect_ok "forbidden listing shows CR as '?'" listing_ok "$SP_LOG" "  cr?.key"

for f in m1.key m2.pem "m 3.log"; do
    echo "secret" >"$WORK/$f"
    w add -f -- "$f"
done
expect_ok "git-commit refuses several forbidden files" \
    refused_with "must not be tracked" MSG="feat: forbidden files"
expect_ok "forbidden listing: one indented line per path" \
    listing_ok "$SP_LOG" "  m1.key" "  m2.pem" "  m 3.log"
w reset -q --hard "$CHK_BASE"
rm -f "$WORK/m1.key" "$WORK/m2.pem" "$WORK/m 3.log"

hdl "$CHK/e${ESC}[1mx.sv" "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses a real name in a file with ESC in its name" commit_refused
expect_ok "Engineer listing shows ESC as '?'" \
    listing_ok "$TMP/commit_refused.txt" "  $CHK/e?[1mx.sv"
chk_restore

hdl "$CHK/multi_a.sv" "// Engineer     : $REAL_NAME"
hdl "$CHK/multi_b.svh" "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses several files with real names" \
    commit_refused "$CHK/multi_a.sv" "$CHK/multi_b.svh"
expect_ok "Engineer listing: one indented line per path" \
    listing_ok "$TMP/commit_refused.txt" "  $CHK/multi_a.sv" "  $CHK/multi_b.svh"
chk_restore

hdl "ip_projects/other_ip/src/tb/e${ESC}[1m.sv" "// Engineer     : $REAL_NAME"
hdl ip_projects/other_ip/src/tb/plain.sv "// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses real names in two files of another IP project" commit_refused
expect_ok "ip_projects Engineer listing: indented lines, ESC as '?'" \
    listing_ok "$TMP/commit_refused.txt" "  ip_projects/other_ip/src/tb/e?[1m.sv" \
    "  ip_projects/other_ip/src/tb/plain.sv"
ip_restore

# ============================================================
# Engineer Line Variants (git-commit)
# ============================================================
# The workspace check also covers upper-case extensions,
# indented lines, block comments, and any keyword case.

for ext in SV Svh V VH; do
    hdl "$CHK/upper.$ext" "// Engineer     : $REAL_NAME"
    expect_ok "git-commit refuses a real name (.$ext)" commit_refused "$CHK/upper.$ext"
    chk_restore
done

hdl "$CHK/indent.sv" "  // Engineer     : $REAL_NAME"
expect_ok "git-commit refuses an indented Engineer line" commit_refused "$CHK/indent.sv"
chk_restore
hdl "$CHK/indent_tab.sv" $'\t'"// Engineer     : $REAL_NAME"
expect_ok "git-commit refuses a tab-indented Engineer line" commit_refused "$CHK/indent_tab.sv"
chk_restore
hdl "$CHK/block.sv" "/* Engineer     : $REAL_NAME */"
expect_ok "git-commit refuses a block-comment Engineer line" commit_refused "$CHK/block.sv"
chk_restore
hdl "$CHK/lower.sv" "// engineer     : $REAL_NAME"
expect_ok "git-commit refuses a lower-case keyword" commit_refused "$CHK/lower.sv"
chk_restore
hdl "$CHK/upper_kw.sv" "// ENGINEER     : $REAL_NAME"
expect_ok "git-commit refuses an upper-case keyword" commit_refused "$CHK/upper_kw.sv"
chk_restore
hdl "$CHK/block_ph.sv" "/* Engineer     : <engineer> */"
expect_ok "git-commit refuses a block-comment placeholder" commit_refused "$CHK/block_ph.sv"
chk_restore

mkdir -p "$WORK/$CHK"
printf '%s\n' "$(printf '%78s' '' | tr ' ' '/')" \
    "// Module       : dev_phy" "// Engineer     : <engineer>" \
    "// Create Date  : 2026-01-15" "// Revision     : 1.00" \
    "// Clock/Reset  : clk / rstn (asynchronous, active low)" \
    "// Dependencies :" "//   dev_phy" "//   $REAL_NAME" \
    "// Engineering notes: x" "// engineering notes: y" \
    "$(printf '%78s' '' | tr ' ' '/')" 'module dev_phy; endmodule' \
    >"$WORK/$CHK/full_header.sv"
expect_ok "git-commit accepts a full header with tree and notes lines" \
    commit_accepted "feat: full placeholder header"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

printf '%s\n' "// ENGINEER     : $REAL_NAME" >"$IPW/demo_ip/src/tb/upper.SV"
printf '%s\n' "/* Engineer     : $REAL_NAME */" "  // engineer : $REAL_NAME" \
    >"$IPW/demo_ip/src/tb/block.Svh"
expect_ok "git-commit refuses names in any form in ip_projects/" \
    commit_refused ip_projects/demo_ip/src/tb/block.Svh ip_projects/demo_ip/src/tb/upper.SV
rm -f "$IPW/demo_ip/src/tb/upper.SV" "$IPW/demo_ip/src/tb/block.Svh"; ip_restore

# A symlinked .sv is stored as its link target, not checked.
mkdir -p "$TMP/outside_hdl" "$WORK/$CHK"
printf '// Engineer     : %s\n' "$REAL_NAME" >"$TMP/outside_hdl/real.sv"
ln -s "$TMP/outside_hdl/real.sv" "$WORK/$CHK/link.sv"
expect_ok "git-commit commits a symlinked .sv without checking the target" \
    commit_accepted "feat: symlinked HDL"
expect_eq "symlinked .sv committed as a link" 120000 \
    "$(w ls-files -s -- "$CHK/link.sv" | cut -d' ' -f1)"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

# ============================================================
# Locale Collation (git-commit)
# ============================================================
# Names that collate equal in a UTF-8 locale (glibc) must still
# all be checked.

UTF8_LOC=""
if locale -a 2>/dev/null | grep -qiE '^en_US\.utf-?8$'; then
    UTF8_LOC="en_US.UTF-8"
else
    UTF8_LOC="$(locale -a 2>/dev/null | grep -iE '\.utf-?8$' | grep -viE '^(c|posix)\.' | head -n 1)"
fi

# commit_refused_loc <path...>: commit_refused under UTF8_LOC.
commit_refused_loc() { ( export LC_ALL="$UTF8_LOC"; commit_refused "$@" ); }

# collate_case <name> <first file> <first line> <second file>
#              <second line> [listed path]
collate_case() {
    local name="$1"
    mkdir -p "$WORK/$CHK/p"
    hdl "$2" "$3"
    hdl "$4" "$5"
    expect_ok "$name" commit_refused_loc ${6:+"$6"}
    chk_restore
}

if [[ -n "$UTF8_LOC" ]]; then
    echo "[INFO] Collation locale: $UTF8_LOC"
    HA="$(printf '\352\260\200')"   # Hangul GA
    HB="$(printf '\353\202\230')"   # Hangul NA
    LA="$(printf '\351')"           # Latin-1 e acute (not UTF-8)
    LB="$(printf '\376')"           # Latin-1 thorn (not UTF-8)
    collate_case "git-commit checks Hangul names that collate equal (second has the name)" \
        "$CHK/p/$HA.sv" "// Engineer     : <engineer>" \
        "$CHK/p/$HB.sv" "// Engineer     : $REAL_NAME" "$CHK/p/$HB.sv"
    collate_case "git-commit checks Hangul names that collate equal (first has the name)" \
        "$CHK/p/$HB.sv" "// Engineer     : <engineer>" \
        "$CHK/p/$HA.sv" "// Engineer     : $REAL_NAME" "$CHK/p/$HA.sv"
    collate_case "git-commit checks Latin-1 names that collate equal (second has the name)" \
        "$CHK/p/$LA.sv" "// Engineer     : <engineer>" \
        "$CHK/p/$LB.sv" "// Engineer     : $REAL_NAME" ""
    collate_case "git-commit checks Latin-1 names that collate equal (first has the name)" \
        "$CHK/p/$LB.sv" "// Engineer     : <engineer>" \
        "$CHK/p/$LA.sv" "// Engineer     : $REAL_NAME" ""
else
    echo "[NOT TESTED] Locale collation cases: no UTF-8 locale in 'locale -a'."
fi

# ============================================================
# Listing Failure (git-commit)
# ============================================================
# A failing file listing must refuse the commit (fail closed).
# A PATH shim makes only 'sort -z' fail.

REAL_SORT="$(command -v sort)"
mkdir -p "$TMP/shim"
cat >"$TMP/shim/sort" <<EOF
#!/bin/sh
for a in "\$@"; do
    case "\$a" in
        -z|-zu|-uz|--zero-terminated)
            echo "sort shim: failing on \$a" >&2; exit 2 ;;
    esac
done
exec "$REAL_SORT" "\$@"
EOF
chmod +x "$TMP/shim/sort"

# shim_refused [shim dir]: git-commit with the failing command is
# refused with an error message and leaves HEAD unchanged.
shim_refused() {
    local head rc=0 log="$TMP/shim_refused.txt" dir="${1:-$TMP/shim}"
    head="$(w rev-parse HEAD)"
    if ( export PATH="$dir:$PATH"; mk git-commit MSG="feat: listing failure" ) >"$log" 2>&1; then
        echo "unexpected success"; rc=1
    fi
    cat "$log"
    grep -q 'ERROR' "$log" || { echo "no [ERROR] message"; rc=1; }
    [[ "$(w rev-parse HEAD)" == "$head" ]] || { echo "HEAD changed"; rc=1; }
    return $rc
}

hdl "$CHK/shim.sv" "// Engineer     : $REAL_NAME"
expect_ok "git-commit fails closed when the file listing fails (HDL)" shim_refused
w reset -q --hard "$CHK_BASE"; chk_restore
echo "secret" >"$WORK/shim.key"
w add -f -- shim.key
expect_ok "git-commit fails closed when the file listing fails (forbidden file)" shim_refused
w reset -q --hard "$CHK_BASE"; rm -f "$WORK/shim.key"

# git shims: one listing command fails, the others work. Another
# change keeps the remaining list non-empty.
REAL_GIT="$(command -v git)"
# git_shim <dir> <case pattern of the failing arguments>
git_shim() {
    mkdir -p "$1"
    cat >"$1/git" <<EOF
#!/bin/sh
case " \$* " in
    $2) echo "git shim: failing: \$*" >&2; exit 128 ;;
esac
exec "$REAL_GIT" "\$@"
EOF
    chmod +x "$1/git"
}
git_shim "$TMP/shim_cached" '*" diff --cached --name-only "*'
git_shim "$TMP/shim_unstaged" '*" diff --name-only "*'
git_shim "$TMP/shim_others" '*" ls-files --others "*'

mkdir -p "$WORK/$CHK"
echo "secret" >"$WORK/$CHK/staged.key"
w add -f -- "$CHK/staged.key"
echo "note" >"$WORK/$CHK/note.txt"
expect_ok "git-commit fails closed when 'git diff --cached' fails" shim_refused "$TMP/shim_cached"
expect_ok "'git diff --cached' failure prints [ERROR] Cannot list changed files." \
    grep -qxF "[ERROR] Cannot list changed files." "$TMP/shim_refused.txt"
chk_restore

hdl "$CHK/tracked.sv" "// Engineer     : <engineer>"
expect_ok "fixture: tracked placeholder file" commit_accepted "feat: tracked placeholder file"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore
hdl "$CHK/tracked.sv" "// Engineer     : $REAL_NAME"
echo "note" >"$WORK/$CHK/note.txt"
expect_ok "git-commit fails closed when 'git diff' (unstaged) fails" shim_refused "$TMP/shim_unstaged"
expect_ok "'git diff' failure prints [ERROR] Cannot list changed files." \
    grep -qxF "[ERROR] Cannot list changed files." "$TMP/shim_refused.txt"
chk_restore

hdl "$CHK/untracked.sv" "// Engineer     : $REAL_NAME"
expect_ok "git-commit fails closed when 'git ls-files --others' fails" shim_refused "$TMP/shim_others"
expect_ok "'git ls-files --others' failure prints [ERROR] Cannot list changed files." \
    grep -qxF "[ERROR] Cannot list changed files." "$TMP/shim_refused.txt"
chk_restore
expect_eq "workspace tree clean after the round-1 checks" "" "$(w status --porcelain)"

# ============================================================
# Commit Listing and Echoed Input (git-commit, git-new-branch)
# ============================================================
# The "Committing on" listing shows raw names, indented by two
# spaces, control characters as '?'. Error messages that echo
# user input show control characters as '?'.

# commit_listed <message> <line...>: git-commit succeeds with
# <message>; its output has each <line> and no ESC or CR byte.
commit_listed() {
    local msg="$1" log="$TMP/commit_listed.txt"
    shift
    mk git-commit MSG="$msg" >"$log" 2>&1 || { cat "$log"; echo "git-commit failed"; return 1; }
    cat "$log"
    [[ "$(w log -1 --format=%s)" == "$msg" ]] ||
        { echo "last commit: $(w log -1 --format=%s)"; return 1; }
    listing_ok "$log" "$@"
}

mkdir -p "$WORK/$CHK"
echo "notes" >"$WORK/$CHK/n${U_U}tes.txt"
expect_ok "Committing on listing shows a non-ASCII name raw" \
    commit_listed "docs: non-ASCII listing" "[INFO] Committing on $TODAY_BRANCH:" \
    "  $CHK/n${U_U}tes.txt"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

mkdir -p "$WORK/$CHK"
echo "esc" >"$WORK/$CHK/e${ESC}[1m.txt"
expect_ok "Committing on listing shows ESC as '?'" \
    commit_listed "docs: ESC listing" "  $CHK/e?[1m.txt"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

mkdir -p "$WORK/$CHK"
echo "newline" >"$WORK/$CHK/new"$'\n'"line.txt"
expect_ok "Committing on listing shows a newline as '?'" \
    commit_listed "docs: newline listing" "  $CHK/new?line.txt"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore
expect_eq "workspace tree clean after the listing checks" "" "$(w status --porcelain)"

# make_refused <pattern> <make arguments...>: make fails and its
# output (in SP_LOG) matches <pattern>.
make_refused() {
    local pattern="$1"
    shift
    if mk "$@" >"$SP_LOG" 2>&1; then cat "$SP_LOG"; echo "unexpected success"; return 1; fi
    cat "$SP_LOG"
    grep -qE -- "$pattern" "$SP_LOG" || { echo "message '$pattern' not found"; return 1; }
}

# NAME is ignored: a NAME with ESC is not echoed.
expect_ok "git-new-branch ignores a NAME with ESC" \
    mk git-new-branch REPO=ip_projects NAME="bad${ESC}[31m"
cp "$OUT" "$SP_LOG"
expect_ok "  NAME with ESC: no ESC byte in the output" listing_ok "$SP_LOG"
expect_eq "  NAME with ESC: still on today's branch" "$TODAY_BRANCH" "$(w symbolic-ref --short HEAD)"

# ============================================================
# Round 2: Temporary Files of git-commit
# ============================================================
# From here on git-commit runs with TMPDIR set to an empty
# sandbox directory, which must stay empty. No rtl_git_files.*
# list file may remain in a .git directory after any exit.

ORIG_TMPDIR="${TMPDIR-}"
SANDBOX_TMPDIR="$TMP/tmpdir_sandbox"
mkdir -p "$SANDBOX_TMPDIR"
export TMPDIR="$SANDBOX_TMPDIR"

# no_list_files: no list file in the .git directory or in the
# sandbox TMPDIR, and the sandbox TMPDIR is empty.
no_list_files() {
    local left
    left="$(find "$WORK/.git" "$SANDBOX_TMPDIR" -maxdepth 1 \
        -name 'rtl_git_files.*' 2>/dev/null)"
    [[ -z "$left" ]] || { echo "left over: $left"; return 1; }
    [[ -z "$(ls -A "$SANDBOX_TMPDIR")" ]] ||
        { echo "TMPDIR not empty:"; ls -A "$SANDBOX_TMPDIR"; return 1; }
}

# in_locale <locale> <command...>
in_locale() { ( export LC_ALL="$1"; shift; "$@" ); }

# not_in_log <log> <text>: <text> does not occur in <log>.
not_in_log() {
    if LC_ALL=C grep -qF -- "$2" "$1"; then echo "found in output: $2"; return 1; fi
}

mkdir -p "$WORK/$CHK"
echo "accepted" >"$WORK/$CHK/tmp_accepted.txt"
expect_ok "temp files: accepted commit" commit_accepted "docs: temp file check accepted"
expect_ok "temp files: none left after an accepted commit" no_list_files
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

hdl "$CHK/tmp_refused.sv" "// Engineer     : $REAL_NAME"
expect_ok "temp files: refused commit" commit_refused "$CHK/tmp_refused.sv"
expect_ok "temp files: none left after a refused commit" no_list_files
chk_restore

hdl "$CHK/tmp_shim.sv" "// Engineer     : $REAL_NAME"
for shim in shim shim_cached shim_unstaged shim_others; do
    expect_ok "temp files: $shim failure refused" shim_refused "$TMP/$shim"
    expect_ok "temp files: none left after the $shim failure" no_list_files
done
chk_restore

mkdir -p "$TMP/shim_mktemp"
printf '#!/bin/sh\necho "mktemp shim: failing" >&2\nexit 1\n' >"$TMP/shim_mktemp/mktemp"
chmod +x "$TMP/shim_mktemp/mktemp"
hdl "$CHK/tmp_mktemp.sv" "// Engineer     : <engineer>"
expect_ok "mktemp failure refused, HEAD unchanged" shim_refused "$TMP/shim_mktemp"
expect_ok "mktemp failure prints [ERROR] Cannot list changed files." \
    grep -qxF "[ERROR] Cannot list changed files." "$TMP/shim_refused.txt"
expect_ok "temp files: none left after the mktemp failure" no_list_files
chk_restore

# SIGTERM while the list is sorted: the list file is removed too.
REAL_SORT2="$(command -v sort)"
mkdir -p "$TMP/shim_kill"
cat >"$TMP/shim_kill/sort" <<EOF
#!/bin/sh
for a in "\$@"; do
    case "\$a" in
        -z|-zu|-uz|--zero-terminated) kill -TERM "\$PPID"; sleep 1; exit 1 ;;
    esac
done
exec "$REAL_SORT2" "\$@"
EOF
chmod +x "$TMP/shim_kill/sort"
# killed_refused: git-commit is stopped by the signal; HEAD unchanged.
killed_refused() {
    local head
    head="$(w rev-parse HEAD)"
    if ( export PATH="$TMP/shim_kill:$PATH"; mk git-commit MSG="feat: killed" ) 2>&1; then
        echo "unexpected success"; return 1
    fi
    [[ "$(w rev-parse HEAD)" == "$head" ]] || { echo "HEAD changed"; return 1; }
}
hdl "$CHK/tmp_kill.sv" "// Engineer     : <engineer>"
expect_ok "SIGTERM during the listing stops the commit" killed_refused
expect_ok "temp files: none left after SIGTERM" no_list_files
chk_restore

# TMPDIR inside the worktree: the list file is never listed.
mkdir -p "$WORK/$CHK/tmp_in_tree"
echo "in tree" >"$WORK/$CHK/in_tree.txt"
export TMPDIR="$WORK/$CHK/tmp_in_tree"
expect_ok "TMPDIR in the worktree: commit succeeds" commit_listed "docs: TMPDIR in worktree" \
    "  $CHK/in_tree.txt"
export TMPDIR="$SANDBOX_TMPDIR"
expect_ok "TMPDIR in the worktree: no list file in the listing" \
    not_in_log "$TMP/commit_listed.txt" "rtl_git_files"
expect_eq "TMPDIR in the worktree: only the changed file committed" "$CHK/in_tree.txt" \
    "$(committed_files w)"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore
expect_ok "temp files: none left after the worktree TMPDIR commit" no_list_files

# ============================================================
# Round 2: Engineer Line Leaders and Values (git-commit)
# ============================================================
# Any non-alphanumeric leader before the keyword, plural forms,
# and every value other than exactly <engineer> are refused.

# leader_case <name> <file> <line...>: <file> with <line...> is refused.
leader_case() {
    local name="$1" file="$2"
    shift 2
    mkdir -p "$(dirname "$WORK/$file")"
    printf '%s\n' "$@" 'module m; endmodule' >"$WORK/$file"
    expect_ok "$name" commit_refused "$file"
    chk_restore
}

leader_case "git-commit refuses '/// Engineer'" "$CHK/l1.sv" "/// Engineer : $REAL_NAME"
leader_case "git-commit refuses '//! Engineer'" "$CHK/l2.sv" "//! Engineer : $REAL_NAME"
leader_case "git-commit refuses '/** Engineer ... */'" "$CHK/l3.sv" "/** Engineer : $REAL_NAME */"
leader_case "git-commit refuses '//* Engineer'" "$CHK/l4.sv" "//* Engineer : $REAL_NAME"
leader_case "git-commit refuses '//-- Engineer'" "$CHK/l5.sv" "//-- Engineer : $REAL_NAME"
leader_case "git-commit refuses ' * Engineer' in a block" "$CHK/l6.sv" \
    "/*" " * Module   : m" " * Engineer : $REAL_NAME" " */"
leader_case "git-commit refuses a bare 'Engineer' line in a block" "$CHK/l7.sv" \
    "/*" "Engineer : $REAL_NAME" "*/"
leader_case "git-commit refuses '// Engineers'" "$CHK/l8.sv" "// Engineers : $REAL_NAME"
leader_case "git-commit refuses '// Engineer(s)'" "$CHK/l9.sv" "// Engineer(s) : $REAL_NAME"

mkdir -p "$WORK/$CHK"
printf '%s\n' "/*" " * Module   : m" " * Engineer : <engineer>" " */" \
    "// Engineering notes: x" 'module m; endmodule' >"$WORK/$CHK/block_ok.sv"
expect_ok "git-commit accepts ' * Engineer : <engineer>' in a block" \
    commit_accepted "feat: block placeholder header"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

mkdir -p "$WORK/$CHK"
printf '%s\n' '`timescale 1ns/1ps' '`default_nettype none' \
    'module body_m #(' \
    '    parameter int unsigned ENGINEER_W = 8   // data width, bits' \
    ') (' \
    '    input  wire logic                  clk,' \
    '    input  wire logic                  rstn,' \
    '    output logic [ENGINEER_W-1:0]      q_o' \
    ');' \
    '    typedef enum logic [1:0] { IDLE, RUN } state_t;' \
    '    state_t reg_state;' \
    '    always_ff @(posedge clk or negedge rstn)' \
    '        if (!rstn) reg_state <= IDLE;' \
    '        else case (reg_state)' \
    '            IDLE:    reg_state <= RUN;   // start: next state' \
    '            default: reg_state <= IDLE;' \
    '        endcase' \
    "    assign q_o = '0;" \
    'endmodule' '`default_nettype wire' >"$WORK/$CHK/body_m.sv"
expect_ok "git-commit accepts a normal SystemVerilog body" \
    commit_accepted "feat: normal SystemVerilog body"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

leader_case "git-commit refuses names with any leader in ip_projects/" \
    ip_projects/demo_ip/src/tb/leaders.sv "/// Engineer : $REAL_NAME" "/*" \
    " * Engineer : $REAL_NAME" " */" "// Engineer(s) : $REAL_NAME"
rm -f "$IPW/demo_ip/src/tb/leaders.sv"

# Values, under C and the UTF-8 locale.
HANGUL_NAME="$(printf '\352\260\200\353\202\230 \355\205\214\354\212\244\355\212\270')"
CP949_NAME="$(printf '\305\327\275\272\306\256')"
LOCS="C"
if [[ -n "$UTF8_LOC" ]]; then
    LOCS="C $UTF8_LOC"
else
    echo "[NOT TESTED] UTF-8 locale variants: no UTF-8 locale in 'locale -a'."
fi
for loc in $LOCS; do
    hdl "$CHK/v1.sv" "// Engineer     : $REAL_NAME: <engineer>"
    expect_ok "git-commit refuses a name before a second colon ($loc)" \
        in_locale "$loc" commit_refused "$CHK/v1.sv"
    chk_restore
    hdl "$CHK/v2.sv" "// Engineer     : $REAL_NAME <engineer>"
    expect_ok "git-commit refuses text before the placeholder ($loc)" \
        in_locale "$loc" commit_refused "$CHK/v2.sv"
    chk_restore
    hdl "$CHK/v3.sv" "// Engineer     : $HANGUL_NAME"
    expect_ok "git-commit refuses a Hangul name ($loc)" in_locale "$loc" commit_refused "$CHK/v3.sv"
    expect_ok "  Hangul name not printed ($loc)" not_in_log "$TMP/commit_refused.txt" "$HANGUL_NAME"
    chk_restore
    hdl "$CHK/v4.sv" "// Engineer     : $CP949_NAME"
    expect_ok "git-commit refuses a non-UTF-8 (CP949) name ($loc)" \
        in_locale "$loc" commit_refused "$CHK/v4.sv"
    expect_ok "  CP949 name not printed ($loc)" not_in_log "$TMP/commit_refused.txt" "$CP949_NAME"
    chk_restore
done

# Integration with rtl_header.sh (workspace path).
mkdir -p "$WORK/$CHK"
GEN_HDR="$("$WORK/common/scripts/rtl_header.sh" gen_m "$WORK/$CHK/gen_m.sv" \
    "clk / rstn (asynchronous, active low)" 2>&1)"
expect_ok "rtl_header.sh prints the <engineer> header in the sandbox workspace" \
    grep -qxF "// Engineer     : <engineer>" <(printf '%s\n' "$GEN_HDR")
printf '%s\n' "$GEN_HDR" '`timescale 1ns/1ps' 'module gen_m; endmodule' >"$WORK/$CHK/gen_m.sv"
expect_ok "git-commit accepts the rtl_header.sh output" commit_accepted "feat: generated header"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore
mkdir -p "$WORK/$CHK"
printf '%s\n' "${GEN_HDR/<engineer>/$REAL_NAME}" '`timescale 1ns/1ps' 'module gen_e; endmodule' \
    >"$WORK/$CHK/gen_e.sv"
expect_ok "git-commit refuses the header with a hand-edited name" commit_refused "$CHK/gen_e.sv"
expect_ok "refusal message shows '// Engineer : <engineer>'" \
    grep -qF "// Engineer : <engineer>" "$TMP/commit_refused.txt"
chk_restore

# ============================================================
# Round 2: C1 Controls and Unreadable Files (git-commit)
# ============================================================

C1="$(printf '\302\233')"     # U+009B (CSI) in UTF-8
HANGUL_FILE="$(printf '\352\260\200\353\202\230')"

# listing_c1_ok <log> <line...>: listing_ok, and no C2 9B pair.
listing_c1_ok() {
    listing_ok "$@" || return 1
    if LC_ALL=C grep -q "$C1" "$1"; then echo "raw C2 9B in the output"; return 1; fi
}

for loc in $LOCS; do
    mkdir -p "$WORK/$CHK"
    # Content per locale: the second pass changes committed files.
    echo "c1 $loc" >"$WORK/$CHK/c${C1}x.txt"
    echo "hangul $loc" >"$WORK/$CHK/$HANGUL_FILE.txt"
    expect_ok "Committing on listing with C2 9B and Hangul names ($loc)" \
        in_locale "$loc" commit_listed "docs: C1 listing $loc"
    expect_ok "  C2 9B shown as '?', Hangul raw ($loc)" listing_c1_ok "$TMP/commit_listed.txt" \
        "  $CHK/c?x.txt" "  $CHK/$HANGUL_FILE.txt"
    CHK_BASE="$(w rev-parse HEAD)"; chk_restore

    echo "secret" >"$WORK/c${C1}x.key"
    w add -f -- "c${C1}x.key"
    expect_ok "git-commit refuses a forbidden name with C2 9B ($loc)" \
        in_locale "$loc" refused_with "must not be tracked" MSG="feat: C1 key"
    expect_ok "  forbidden listing: C2 9B shown as '?' ($loc)" listing_c1_ok "$SP_LOG" "  c?x.key"
    w reset -q --hard "$CHK_BASE"; rm -f "$WORK/c${C1}x.key"

    hdl "$CHK/c${C1}x.sv" "// Engineer     : $REAL_NAME"
    expect_ok "git-commit refuses a real name in a file with C2 9B ($loc)" \
        in_locale "$loc" commit_refused
    expect_ok "  Engineer listing: C2 9B shown as '?' ($loc)" \
        listing_c1_ok "$TMP/commit_refused.txt" "  $CHK/c?x.sv"
    chk_restore
done

if [[ "$(id -u)" != 0 ]]; then
    hdl "$CHK/u${ESC}[1m.sv" "// Engineer     : <engineer>"
    chmod 000 "$WORK/$CHK/u${ESC}[1m.sv"
    expect_ok "git-commit refuses an unreadable .sv" commit_refused
    expect_ok "  unreadable .sv: listed sanitized, no ESC" \
        listing_ok "$TMP/commit_refused.txt" "  $CHK/u?[1m.sv"
    expect_ok "  unreadable .sv: no grep diagnostic" not_in_log "$TMP/commit_refused.txt" "grep:"
    chmod 644 "$WORK/$CHK/u${ESC}[1m.sv"
    chk_restore
else
    echo "[NOT TESTED] Unreadable file case: running as root."
fi

expect_ok "temp files: none left after the round-2 checks" no_list_files
expect_eq "workspace tree clean after the round-2 checks" "" "$(w status --porcelain)"
if [[ -n "$ORIG_TMPDIR" ]]; then export TMPDIR="$ORIG_TMPDIR"; else unset TMPDIR; fi

# ============================================================
# Round 3: 'Engineer' as the First Word (git-commit)
# ============================================================
# Every line whose first word is Engineer followed by ':' is
# checked, in comments and in code; the message says so.

mkdir -p "$WORK/$CHK"
printf '%s\n' 'module role_m (input wire logic clk);' \
    '    typedef enum logic [1:0] { IDLE, ENGINEER } role_t;' \
    '    role_t reg_role;' \
    '    always_ff @(posedge clk)' \
    '        case (reg_role)' \
    '            ENGINEER: reg_role <= IDLE;' \
    '            default:  reg_role <= ENGINEER;' \
    '        endcase' \
    'endmodule' >"$WORK/$CHK/role_bad.sv"
expect_ok "git-commit refuses a code line 'ENGINEER: reg_role <= IDLE;'" \
    commit_refused "$CHK/role_bad.sv"
expect_ok "  message shows '// Engineer : <engineer>'" \
    grep -qF "// Engineer : <engineer>" "$TMP/commit_refused.txt"
expect_ok "  message covers comment or code lines" \
    grep -qF "comment or code" "$TMP/commit_refused.txt"
chk_restore

mkdir -p "$WORK/$CHK"
printf '%s\n' 'module role_ok #(' \
    '    parameter int unsigned ENGINEER_W = 8   // width, bits' \
    ') (' \
    '    input  wire logic                 clk,' \
    '    output logic [ENGINEER_W-1:0]     q_o' \
    ');' \
    '    typedef enum logic [1:0] { IDLE, ENGINEER } role_t;' \
    '    role_t reg_role;' \
    '    always_ff @(posedge clk)' \
    '        case (reg_role)' \
    '            IDLE:    reg_role <= ENGINEER;' \
    '            default: reg_role <= IDLE;' \
    '        endcase' \
    "    assign q_o = '0;" \
    'endmodule' >"$WORK/$CHK/role_ok.sv"
expect_ok "git-commit accepts 'IDLE: reg_role <= ENGINEER;' and ENGINEER_W" \
    commit_accepted "feat: role state machine"
CHK_BASE="$(w rev-parse HEAD)"; chk_restore

TR_LOC="$(locale -a 2>/dev/null | grep -iE '^tr_TR\.utf-?8$' | head -n 1)"
if [[ -n "$TR_LOC" ]]; then
    hdl "$CHK/tr_upper.sv" "// ENGINEER     : $REAL_NAME"
    expect_ok "git-commit refuses '// ENGINEER' ($TR_LOC)" \
        in_locale "$TR_LOC" commit_refused "$CHK/tr_upper.sv"
    chk_restore
    hdl "$CHK/tr_lower.sv" "// engineer     : $REAL_NAME"
    expect_ok "git-commit refuses '// engineer' ($TR_LOC)" \
        in_locale "$TR_LOC" commit_refused "$CHK/tr_lower.sv"
    chk_restore
else
    echo "[NOT TESTED] tr_TR locale variants: no tr_TR UTF-8 locale in 'locale -a'."
fi

# ============================================================
# Round 3: Branch Names with C1 Controls (git-commit)
# ============================================================
# Git allows U+009B in ref names; messages that echo the branch
# show it as '?'.

C1_BRANCH="develop/x${C1}y"
if w switch -q -c "$C1_BRANCH" 2>/dev/null; then
    expect_ok "git-commit refuses a branch name with C2 9B" \
        make_refused "not a development branch" git-commit MSG="feat: C1 branch"
    expect_ok "  C2 9B branch: no C2 9B printed" listing_c1_ok "$SP_LOG"
    expect_eq "  C2 9B branch: no commit" "$CHK_BASE" "$(w rev-parse HEAD)"
    w switch -q "$TODAY_BRANCH"
    w branch -q -D "$C1_BRANCH"
else
    echo "[NOT TESTED] Workspace branch name with C2 9B: git refused the ref name."
fi
expect_eq "back on today's branch after the C2 9B branch" "$TODAY_BRANCH" \
    "$(w symbolic-ref --short HEAD)"

# A branch name that is not a develop name (the earlier IP branch
# form) with C2 9B, also with REPO=ip_projects.
C1_IP_BRANCH="x${C1}y"
if w switch -q -c "$C1_IP_BRANCH" 2>/dev/null; then
    expect_ok "git-commit REPO=ip_projects refuses a branch name with C2 9B" \
        make_refused "not a development branch" git-commit REPO=ip_projects MSG="feat: C1 branch"
    expect_ok "  C2 9B IP-style branch: no C2 9B printed" listing_c1_ok "$SP_LOG"
    expect_eq "  C2 9B IP-style branch: no commit" "$CHK_BASE" "$(w rev-parse HEAD)"
    w switch -q "$TODAY_BRANCH"
    w branch -q -D "$C1_IP_BRANCH"
else
    echo "[NOT TESTED] IP-style branch name with C2 9B: git refused the ref name."
fi
expect_ok "git-new-branch ignores a NAME with C2 9B" \
    mk git-new-branch REPO=ip_projects NAME="bad${C1}x"
cp "$OUT" "$SP_LOG"
expect_ok "  NAME with C2 9B: no C2 9B printed" listing_c1_ok "$SP_LOG"
expect_eq "on today's branch after the C2 9B NAME" "$TODAY_BRANCH" "$(w symbolic-ref --short HEAD)"
expect_eq "workspace tree clean after the round-3 checks" "" "$(w status --porcelain)"

# ============================================================
# Summary
# ============================================================

echo
echo "Git Workflow Test: $PASS passed, $FAIL failed"
if (( FAIL > 0 )); then
    exit 1
fi
