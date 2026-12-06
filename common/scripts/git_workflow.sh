#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace Git Workflow
# ============================================================
# Called by the Makefile git-* targets after git-guard.
# Compatible with macOS Bash 3.2.
#
# Repository: the workspace repository at the workspace root
# (ip_projects/ is an ordinary directory of it).
#
# Branches: develop/develop_YYYYMMDD
#
# Usage: git_workflow.sh <command> [argument]
#   new-branch            Create or switch to the development
#                         branch
#   changes               Show branch and working tree changes
#   commit <message>      Stage all changes and commit
#   push                  Push the development branch
#   sync                  Fast-forward local main to origin/main
#   hooks-install [1]     Activate common/hooks (1 = force)
#   hooks-status          Show hook activation status

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
REPO_ROOT="$RTL_ROOT"

HOOKS_DIR="$RTL_ROOT/common/hooks"
HOOKS=(pre-commit pre-push)

# Pathspec modes of the caller would change how git reads the
# paths below (check-ignore refuses them); every git call here
# uses the default mode.
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS \
    GIT_ICASE_PATHSPECS

NL=$'\n'
C1_SED=$'s/\xc2[\x80-\x9f]/?/g'

# safe <prefix> <value>...: print each value on its own line after
# <prefix>, for listings and messages. Newlines, control characters
# and UTF-8 C1 controls (bytes C2 80..C2 9F) are shown as '?',
# bytewise in any locale. Checks always use the raw values.
safe() {
    local prefix="$1" value
    shift
    for value in "$@"; do
        printf '%s%s\n' "$prefix" "${value//$NL/?}"
    done | LC_ALL=C sed -e 's/[[:cntrl:]]/?/g' -e "$C1_SED"
}

# core.hooksPath is relative to the repository working tree.
HOOKS_PATH="common/hooks"

BRANCH_PREFIX="develop/develop_"
BRANCH_PATTERN='^develop/develop_[0-9]{8}$'
MSG_PATTERN='^(feat|fix|refactor|test|docs|build|chore|perf)(\([^)]+\))?: .+'

# Files that must never be committed, even when force-added.
FORBIDDEN_PATTERN='^local/|(^|/)vivado/build/|\.(lic|pem|key|p12|pfx|log|jou)$|(^|/)\.env(\.|$)|(^|/)id_(rsa|ed25519|ecdsa)'
ALLOWED_PATTERN='(^|/)\.env\.example$'

# Tracked HDL headers keep the engineer placeholder; a personal
# name belongs only in the never-tracked src/hdl/private/
# (rtl_header.sh). HDL files: .v .sv .vh .svh .vhd .vhdl
# in any case. Engineer lines: any non-alphanumeric leader (any
# comment style such as // or --, or none), then the keyword
# Engineer, Engineers or Engineer(s) in any case (LC_ALL=C
# grep -i), then a colon.
# The value after the first colon on the line is exactly
# <engineer>, with spaces or tabs around and an optional
# trailing CR; a leader that contains a colon fails. Code lines
# match too (fail closed): a case item or label such as
# "ENGINEER: ..." is refused unless it holds <engineer>.
HDL_PATTERN='\.([Ss]?[Vv][Hh]?|[Vv][Hh][Dd][Ll]?)$'
ENGINEER_LINE_PATTERN='^[^[:alnum:]]*engineer(s|\(s\))?[[:space:]]*:'
ENGINEER_VALUE_PATTERN=$'^[ \t]*<engineer>[ \t]*\r?$'

# Places (common/rules/DESIGN_RULES.md, Source Tree), checked for
# every path that the commit adds or changes; the first rule that
# a path breaks is reported. Matching is bytewise (LC_ALL=C):
# src/hdl, src/hdl/private, rtl_common/hdl and .gitignore in any
# case, the readable places in lower case only. The readable
# places are the language directories src/hdl/import/v_src/,
# src/hdl/import/vhd_src/, src/hdl/ai/v_src/, src/hdl/ai/vhd_src/
# and projects/<name>/src/hdl/instance/{v_src,vhd_src}/, each with
# everything below it (import and ai: the tracked kinds of the kind
# list in create_project.sh, check_hdl_tree.sh, common/make/ip.mk).
#   1 below src/hdl/ outside a readable language directory
#     (ip/hanaesori/ excepted; an empty .gitkeep excepted too,
#     but not below a src/hdl/private/ at any depth and in any
#     case: the workspace src/hdl/private/ is never in the
#     repository. A src/hdl/private/ nested in a readable
#     language directory or below ip/hanaesori/ keeps those
#     two exemptions.)
#   2 .gitignore below src/hdl/, or a .gitignore outside the root
#     with a negation line (first non-blank character '!')
#   3 HDL file outside the HDL places: the readable places,
#     src/tb/common/, <project>/src/tb/, ip/hanaesori/
#   4 local assistant file: a path component named (in any case)
#     like an entry of the .gitignore section ASSISTANT_SECTION,
#     in the working tree or at HEAD
#   5 below rtl_common/hdl/
#   6 HDL file below ip/hanaesori/ without a protected block (a
#     line with 'protect begin_protected', any case)
HDL_DIR_PATTERN='(^|/)[Ss][Rr][Cc]/[Hh][Dd][Ll]/'
PRIVATE_PATTERN='(^|/)[Ss][Rr][Cc]/[Hh][Dd][Ll]/[Pp][Rr][Ii][Vv][Aa][Tt][Ee]/'
READABLE_PATTERN='^(src/hdl/(import|ai)|projects/[^/]+/src/hdl/instance)/(v_src|vhd_src)/'
RELEASED_PATTERN='^ip/hanaesori/'
TB_PATTERN='^(src/tb/common|(projects|ip_projects)/[^/]+/src/tb)/'
GITIGNORE_PATTERN='(^|/)\.[Gg][Ii][Tt][Ii][Gg][Nn][Oo][Rr][Ee]$'
RTL_COMMON_HDL_PATTERN='(^|/)[Rr][Tt][Ll]_[Cc][Oo][Mm][Mm][Oo][Nn]/[Hh][Dd][Ll]/'
NEGATION_PATTERN='^[[:space:]]*!'
PROTECTED_PATTERN='protect[[:space:]]+begin_protected'
ASSISTANT_SECTION='Local Assistant Configuration'
ASSISTANT_NAMES=()
# A plain name: no '/' (one trailing '/' is removed first), no
# white space, no pattern or escape character.
PLAIN_NAME_PATTERN='^[^][/*?!\[:space:]]+$'

g() { git -C "$REPO_ROOT" "$@"; }
die() { echo "[ERROR] $*" >&2; exit 1; }
info() { echo "[INFO] $*"; }

current_branch() {
    g symbolic-ref --quiet --short HEAD ||
        die "Detached HEAD. Check out a branch first."
}

require_clean() {
    if [[ -n "$(g status --porcelain)" ]]; then
        g status --short >&2
        die "Working tree has uncommitted changes. Commit or stash them first."
    fi
}

require_branch() {
    if [[ "$1" == main ]]; then
        die "Direct commit and push on main are not allowed. Run 'make git-new-branch'."
    fi
    [[ "$1" =~ $BRANCH_PATTERN ]] ||
        die "Branch '$(safe '' "$1")' is not a development branch (develop/develop_YYYYMMDD)."
}

# ============================================================
# Branch Management
# ============================================================

cmd_new_branch() {
    local name

    name="${BRANCH_PREFIX}$(date +%Y%m%d)"
    require_clean
    if g show-ref --verify --quiet refs/heads/develop; then
        die "A local branch named 'develop' prevents 'develop/...' branch names. Rename it first."
    fi

    info "Fetching origin."
    g fetch origin

    switch_to_branch "$name"
}

switch_to_branch() {
    local name="$1" current

    current="$(g symbolic-ref --quiet --short HEAD || true)"
    if [[ "$current" == "$name" ]]; then
        info "Already on $name."
    elif g show-ref --verify --quiet "refs/heads/$name"; then
        info "Switching to existing branch: $name"
        g switch "$name"
    elif g show-ref --verify --quiet "refs/remotes/origin/$name"; then
        info "Creating $name from origin/$name"
        g switch --track -c "$name" "origin/$name"
    else
        g rev-parse --verify --quiet refs/remotes/origin/main >/dev/null ||
            die "origin/main not found."
        info "Creating $name from origin/main"
        g switch --no-track -c "$name" origin/main
    fi
}

# ============================================================
# Change Review
# ============================================================

cmd_changes() {
    local out

    echo "[Branch and Files] (ahead/behind as of the last fetch)"
    g status --short --branch

    echo
    echo "[Staged Changes]"
    out="$(g --no-pager diff --cached --stat)"
    echo "${out:-  (none)}"

    echo
    echo "[Unstaged Changes]"
    out="$(g --no-pager diff --stat)"
    echo "${out:-  (none)}"
}

# ============================================================
# Commit and Push
# ============================================================

# hdl_engineer_ok <file>: every Engineer header line of the
# file holds the <engineer> placeholder. -a reads files with
# non-UTF-8 bytes as text; LC_ALL=C makes -i locale-independent;
# a read error fails the check (the caller lists the path).
hdl_engineer_ok() {
    local lines line status=0
    lines="$(LC_ALL=C grep -a -i -E -- "$ENGINEER_LINE_PATTERN" "$1" 2>/dev/null)" ||
        status=$?
    (( status <= 1 )) || return 1
    while IFS= read -r line; do
        # The first colon on the line ends the keyword.
        [[ -z "$line" || "${line#*:}" =~ $ENGINEER_VALUE_PATTERN ]] || return 1
    done <<< "$lines"
}

# section_entries: print the entries of the section
# ASSISTANT_SECTION of the .gitignore text on stdin, one per line,
# as written: the lines after the ruler ('# ===...') that closes
# the section header, up to the next ruler (the next section);
# blank and comment lines skipped.
section_entries() {
    awk -v s="# $ASSISTANT_SECTION" '
        index($0, s) == 1 { f = 1; next }
        f == 1 && /^# =+[[:space:]]*$/ { f = 2; next }
        f == 2 && /^# =+[[:space:]]*$/ { exit }
        f == 2 && /^#/ { next }
        f == 2 && /[^[:space:]]/ { print }
    '
}

# read_assistant_names: fill ASSISTANT_NAMES with the names of the
# section ASSISTANT_SECTION of the root .gitignore in the working
# tree and at HEAD (one trailing '/' removed). The working-tree
# section must yield at least one name and only plain names (see
# PLAIN_NAME_PATTERN); entries at HEAD that are not plain names
# are skipped. The names are read, not spelled here.
read_assistant_names() {
    local entries entry name
    entries="$(section_entries < "$REPO_ROOT/.gitignore" 2>/dev/null)" ||
        entries=""
    [[ -n "$entries" ]] ||
        die "Cannot read the local assistant names from .gitignore (section '$ASSISTANT_SECTION')."
    while IFS= read -r entry; do
        name="${entry%/}"
        [[ "$name" =~ $PLAIN_NAME_PATTERN ]] ||
            die "$(safe '' "Not a plain name in the .gitignore section '$ASSISTANT_SECTION': $entry")"
        ASSISTANT_NAMES+=("$name")
    done <<< "$entries"
    entries="$(g cat-file blob HEAD:.gitignore 2>/dev/null | section_entries)" ||
        entries=""
    if [[ -n "$entries" ]]; then
        while IFS= read -r entry; do
            name="${entry%/}"
            if [[ "$name" =~ $PLAIN_NAME_PATTERN ]]; then
                ASSISTANT_NAMES+=("$name")
            fi
        done <<< "$entries"
    fi
}

# assistant_path <path>: a path component equals one of
# ASSISTANT_NAMES, in any case.
assistant_path() {
    local name found=1
    shopt -s nocasematch
    for name in "${ASSISTANT_NAMES[@]}"; do
        if [[ "/$1/" == *"/$name/"* ]]; then
            found=0
            break
        fi
    done
    shopt -u nocasematch
    return "$found"
}

# empty_gitkeep <path>: a regular file named .gitkeep of size 0.
empty_gitkeep() {
    [[ "${1##*/}" == .gitkeep && -f "$REPO_ROOT/$1" &&
       ! -L "$REPO_ROOT/$1" && ! -s "$REPO_ROOT/$1" ]]
}

# negation_gitignore <path>: a .gitignore outside the root (the
# path has a '/') that holds a negation line. Status only; an
# unreadable file counts as one (fail closed).
negation_gitignore() {
    local status=0
    [[ "$1" == */* ]] || return 1
    LC_ALL=C grep -a -q -E -- "$NEGATION_PATTERN" "$REPO_ROOT/$1" 2>/dev/null ||
        status=$?
    (( status != 1 ))
}

# protected_hdl <path>: the file holds a protected block. Status
# only, nothing is printed; a missing or unreadable file has none.
protected_hdl() {
    LC_ALL=C grep -a -i -q -E -- "$PROTECTED_PATTERN" "$REPO_ROOT/$1" 2>/dev/null
}

# unstage_hint: printed before a refusal; the index is left as it
# is.
unstage_hint() {
    echo "[INFO] Paths staged before stay staged; to unstage one: git restore --staged -- <path>" >&2
}

# committed <path>: the commit carries the path. It exists in the
# working tree and is in the index or not ignored: git add -A
# leaves out an ignored path that is not in the index (after
# git rm --cached, for example); check-ignore skips index entries.
# The ./ prefix keeps a leading ':' from being read as pathspec
# magic. A failed check exits with status 2.
committed() {
    local status=0
    [[ -e "$REPO_ROOT/$1" || -L "$REPO_ROOT/$1" ]] || return 1
    printf './%s\0' "$1" | g check-ignore -q -z --stdin || status=$?
    case "$status" in
        0) return 1 ;;
        1) return 0 ;;
    esac
    safe '[ERROR] Cannot check the ignore rules for: ' "$1" >&2
    exit 2
}

# check_places <path>...: list every path that breaks a place
# rule (see Places) and that the commit carries; false if any.
# Run it with LC_ALL=C in a subshell.
check_places() {
    local file rule status=0
    for file in "$@"; do
        rule=""
        if [[ "$file" =~ $HDL_DIR_PATTERN && ! "$file" =~ $READABLE_PATTERN &&
              ! "$file" =~ $RELEASED_PATTERN ]] &&
           { [[ "$file" =~ $PRIVATE_PATTERN ]] || ! empty_gitkeep "$file"; }; then
            rule="1, below src/hdl/ outside a readable language directory"
        elif [[ "$file" =~ $GITIGNORE_PATTERN ]] &&
             { [[ "$file" =~ $HDL_DIR_PATTERN ]] || negation_gitignore "$file"; }; then
            rule="2, .gitignore below src/hdl/ or with a negation line outside the root"
        elif [[ "$file" =~ $HDL_PATTERN && ! "$file" =~ $READABLE_PATTERN &&
                ! "$file" =~ $TB_PATTERN && ! "$file" =~ $RELEASED_PATTERN ]]; then
            rule="3, HDL file outside the HDL places"
        elif assistant_path "$file"; then
            rule="4, local assistant file"
        elif [[ "$file" =~ $RTL_COMMON_HDL_PATTERN ]]; then
            rule="5, below rtl_common/hdl/"
        elif [[ "$file" =~ $RELEASED_PATTERN && "$file" =~ $HDL_PATTERN ]] &&
             ! protected_hdl "$file"; then
            rule="6, plain HDL in a released IP"
        fi
        if [[ -n "$rule" ]] && committed "$file"; then
            safe '  ' "$file: rule $rule" >&2
            status=1
        fi
    done
    return "$status"
}

# unchecked: list every staged path (array staged of cmd_commit)
# that is not in the checked list (array paths) below a header
# line; false if any. Both arrays are sorted bytewise and paths is
# not empty; run it with LC_ALL=C in a subshell.
unchecked() {
    local s i=0 n=${#paths[@]} status=0
    for s in ${staged[@]+"${staged[@]}"}; do
        while (( i < n )) && [[ "${paths[i]}" < "$s" ]]; do
            i=$((i + 1))
        done
        if (( i >= n )) || [[ "${paths[i]}" != "$s" ]]; then
            if (( status == 0 )); then
                echo "[ERROR] Staged but not checked:" >&2
            fi
            safe '  ' "$s" >&2
            status=1
        fi
    done
    return "$status"
}

cmd_commit() {
    local msg="$1" branch bad file paths count git_dir status staged

    branch="$(current_branch)"
    require_branch "$branch"

    [[ -n "$msg" ]] || die 'MSG is required: make git-commit MSG="feat: ..."'
    [[ "$msg" =~ $MSG_PATTERN ]] ||
        die "Commit message must start with feat|fix|refactor|test|docs|build|chore|perf: (e.g. 'feat: add SPI master')."

    # Changed paths, raw and NUL-separated (the newline output
    # C-quotes non-ASCII, '"' and '\' names). --no-renames lists
    # both paths of a rename. Sort bytewise (LC_ALL=C): a locale
    # collation can rank distinct names equal, and sort -u would
    # drop one of them. Every step is checked explicitly; errexit
    # is not relied on. The list file lives in the git dir, so it
    # never appears in the listings; LIST_FILE is global for the
    # EXIT trap.
    git_dir="$(g rev-parse --absolute-git-dir)" ||
        die "Cannot list changed files."
    LIST_FILE="$(mktemp "$git_dir/rtl_git_files.XXXXXX")" ||
        die "Cannot list changed files."
    trap 'rm -f -- "$LIST_FILE"' EXIT
    {
        g diff --cached --name-only --no-renames -z ||
            die "Cannot list changed files."
        g diff --name-only --no-renames -z ||
            die "Cannot list changed files."
        g ls-files --others --exclude-standard -z ||
            die "Cannot list changed files."
    } > "$LIST_FILE" || die "Cannot list changed files."
    LC_ALL=C sort -zu -o "$LIST_FILE" "$LIST_FILE" ||
        die "Cannot list changed files."

    paths=()
    count=0
    while IFS= read -r -d '' file; do
        paths+=("$file")
        count=$((count+1))
    done < "$LIST_FILE"
    rm -f -- "$LIST_FILE"
    trap - EXIT

    (( count > 0 )) || die "Nothing to commit."

    # Listings print the raw offending paths through safe; the
    # checks use the raw paths. ${bad[@]+set} is empty for an
    # empty array (Bash 3.2 with set -u).
    bad=()
    for file in ${paths[@]+"${paths[@]}"}; do
        if [[ "$file" =~ $FORBIDDEN_PATTERN && ! "$file" =~ $ALLOWED_PATTERN ]]; then
            bad+=("$file")
        fi
    done
    if [[ -n "${bad[@]+set}" ]]; then
        safe '  ' "${bad[@]}" >&2
        unstage_hint
        die "Refusing to commit files that must not be tracked."
    fi

    # Places: renames are listed as the old path (removed, not
    # checked) and the new path (checked).
    read_assistant_names
    status=0
    ( LC_ALL=C; check_places ${paths[@]+"${paths[@]}"} ) || status=$?
    if (( status == 1 )); then
        unstage_hint
        die "Refusing to commit paths outside the allowed places (common/rules/DESIGN_RULES.md, Source Tree)."
    elif (( status != 0 )); then
        exit 1
    fi

    # Workspace HDL files (deleted paths, links, and paths that the
    # commit does not carry skipped): list only the paths, never
    # the line, to keep names out of logs.
    bad=()
    for file in ${paths[@]+"${paths[@]}"}; do
        [[ "$file" =~ $HDL_PATTERN && -f "$REPO_ROOT/$file" &&
           ! -L "$REPO_ROOT/$file" ]] || continue
        committed "$file" || continue
        hdl_engineer_ok "$REPO_ROOT/$file" || bad+=("$file")
    done
    if [[ -n "${bad[@]+set}" ]]; then
        safe '  ' "${bad[@]}" >&2
        unstage_hint
        die "Workspace HDL: every line whose first word is 'Engineer' followed by ':' (comment or code) must hold '<engineer>'; write the header as '// Engineer : <engineer>' (VHDL: '-- Engineer : <engineer>') (see common/rules/DESIGN_RULES.md Header; make rtl-header)."
    fi

    g add -A

    # Everything staged must have been checked above: a path that
    # appeared after the listing is refused (it stays staged).
    LIST_FILE="$(mktemp "$git_dir/rtl_git_files.XXXXXX")" ||
        die "Cannot list staged files."
    trap 'rm -f -- "$LIST_FILE"' EXIT
    g diff --cached --name-only --no-renames -z > "$LIST_FILE" ||
        die "Cannot list staged files."
    LC_ALL=C sort -zu -o "$LIST_FILE" "$LIST_FILE" ||
        die "Cannot list staged files."
    staged=()
    while IFS= read -r -d '' file; do
        staged+=("$file")
    done < "$LIST_FILE"
    rm -f -- "$LIST_FILE"
    trap - EXIT
    status=0
    ( LC_ALL=C; unchecked ) || status=$?
    if (( status != 0 )); then
        unstage_hint
        die "Refusing to commit: the paths above were staged but not checked (they changed while make git-commit ran); run make git-commit again."
    fi

    info "Committing on $branch:"
    safe '  ' "${paths[@]}"
    g commit -m "$msg"
}

cmd_push() {
    local branch

    branch="$(current_branch)"
    require_branch "$branch"

    info "Pushing $branch to origin."
    g push -u origin "$branch"
}

# ============================================================
# Main Synchronization
# ============================================================

cmd_sync() {
    local branch old new

    info "Fetching origin."
    g fetch origin

    new="$(g rev-parse --verify --quiet refs/remotes/origin/main)" ||
        die "origin/main not found."

    if ! old="$(g rev-parse --verify --quiet refs/heads/main)"; then
        info "Creating local main from origin/main."
        g branch --track main origin/main
        return
    fi

    if [[ "$old" == "$new" ]]; then
        info "main is up to date ($(g rev-parse --short "$new"))."
        return
    fi

    g merge-base --is-ancestor "$old" "$new" ||
        die "Local main has commits not in origin/main. Fast-forward is not possible; resolve manually."

    branch="$(g symbolic-ref --quiet --short HEAD || true)"
    if [[ "$branch" == main ]]; then
        g merge --ff-only origin/main
    else
        g update-ref -m "git-sync: fast-forward main" refs/heads/main "$new" "$old"
    fi

    info "main updated: $(g rev-parse --short "$old") -> $(g rev-parse --short "$new")"
}

# ============================================================
# Hook Management
# ============================================================

# Print executable hooks in .git/hooks that core.hooksPath
# would disable.
legacy_hooks() {
    local dir file
    dir="$(g rev-parse --absolute-git-dir)/hooks"
    for file in "$dir"/*; do
        if [[ -f "$file" && -x "$file" && "$file" != *.sample ]]; then
            echo "$file"
        fi
    done
}

cmd_hooks_install() {
    local force="${1:-}" current legacy hook

    current="$(g config --get core.hooksPath || true)"
    legacy="$(legacy_hooks)"

    if [[ "$current" != "$HOOKS_PATH" ]] &&
       [[ -n "$current" || -n "$legacy" ]]; then
        echo "[WARNING] Existing hook configuration found:"
        if [[ -n "$current" ]]; then
            echo "  core.hooksPath = $current"
            echo "  ($(g config --show-origin --get core.hooksPath | cut -f1))"
        fi
        if [[ -n "$legacy" ]]; then
            echo "  Active hooks that will be disabled:"
            printf '    %s\n' "$legacy"
        fi
        if [[ "$force" != 1 ]]; then
            die "Review the settings above, then re-run with FORCE=1 to replace them."
        fi
        info "FORCE=1: replacing existing hook configuration."
    fi

    for hook in "${HOOKS[@]}"; do
        [[ -f "$HOOKS_DIR/$hook" ]] ||
            die "Hook not found: common/hooks/$hook"
        chmod +x "$HOOKS_DIR/$hook"
    done

    g config core.hooksPath "$HOOKS_PATH"
    info "Git hooks activated: core.hooksPath = $HOOKS_PATH"
}

cmd_hooks_status() {
    local current active=1 hook path legacy

    current="$(g config --get core.hooksPath || true)"
    echo "core.hooksPath : ${current:-<unset>}"
    [[ "$current" == "$HOOKS_PATH" ]] || active=0

    for hook in "${HOOKS[@]}"; do
        path="$HOOKS_DIR/$hook"
        if [[ -x "$path" ]]; then
            printf '%-14s : executable\n' "$hook"
        elif [[ -f "$path" ]]; then
            printf '%-14s : NOT executable\n' "$hook"
            active=0
        else
            printf '%-14s : MISSING\n' "$hook"
            active=0
        fi
    done

    legacy="$(legacy_hooks)"
    if [[ -n "$legacy" ]]; then
        echo "Hooks in .git/hooks:"
        printf '  %s\n' "$legacy"
    fi

    if (( active == 1 )); then
        echo "Hook Status: ACTIVE"
    else
        echo "Hook Status: INACTIVE (run 'make git-hooks-install')"
    fi
}

# ============================================================
# Main Entry Point
# ============================================================

case "${1:-}" in
    new-branch)    cmd_new_branch ;;
    changes)       cmd_changes ;;
    commit)        cmd_commit "${2:-}" ;;
    push)          cmd_push ;;
    sync)          cmd_sync ;;
    hooks-install) cmd_hooks_install "${2:-}" ;;
    hooks-status)  cmd_hooks_status ;;
    *)
        echo "Usage: $0 {new-branch|changes|commit <msg>|push|sync|hooks-install [1]|hooks-status}" >&2
        exit 1
        ;;
esac
