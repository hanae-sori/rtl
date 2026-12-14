#!/usr/bin/env bash

set -euo pipefail

# Names and paths are compared as they are written, whatever shell
# options the environment brings (BASHOPTS).
shopt -u nocasematch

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
#   hook-pre-commit       Refuse a commit on main, then check what
#                         the index holds against HEAD (the checks
#                         of commit; common/hooks/pre-commit)
#   hook-commit-msg <file>
#                         Check the subject of a commit message
#                         (common/hooks/commit-msg)
#   upload-list           Rewrite the upload list block of the root
#                         .gitignore from the upload lists
#   push                  Push the development branch
#   sync                  Fast-forward local main to origin/main
#   hooks-install [1]     Activate common/hooks (1 = force)
#   hooks-status          Show hook activation status

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
REPO_ROOT="$RTL_ROOT"

HOOKS_DIR="$RTL_ROOT/common/hooks"
HOOKS=(pre-commit pre-push commit-msg)

# Pathspec modes of the caller would change how git reads the
# paths below (check-ignore refuses them); every git call here
# uses the default mode.
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS \
    GIT_ICASE_PATHSPECS
# Replace refs (refs/replace/) would let git read another object than
# the one the commit records (a staged blob, the tree of HEAD). git
# reads core.useReplaceRefs after this variable, so a value of true from
# the configuration (the repository, git -c, GIT_CONFIG_*) turns them on
# again; every git call goes through g(), whose -c
# core.useReplaceRefs=false comes last and wins. The variable stays as
# a second layer.
export GIT_NO_REPLACE_OBJECTS=1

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
# src/hdl, src/hdl/private, rtl_common/hdl, .gitignore, and the
# trees of rules 7 to 9 in any case, the readable places, the IP
# directories and the release directories in lower case only. The
# readable places are the language directories src/hdl/import/v_src/,
# src/hdl/import/vhd_src/, src/hdl/ai/v_src/, src/hdl/ai/vhd_src/
# and projects/<name>/src/hdl/instance/{v_src,vhd_src}/, each with
# everything below it (import and ai: the tracked kinds of the kind
# list in create_project.sh, check_hdl_tree.sh, common/make/ip.mk;
# below import/ rule 7 allows only the IPs of the import list).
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
#     src/tb/common/, projects/<name>/src/tb/,
#     ip_projects/<kind>/<category>/<ip_name>/src/tb/, ip/hanaesori/
#   4 local assistant file: a path component named (in any case)
#     like an entry of the .gitignore section ASSISTANT_SECTION,
#     in the working tree or at HEAD
#   5 below rtl_common/hdl/
#   6 HDL file below ip/hanaesori/ without a protected block (a
#     line with 'protect begin_protected', any case)
#   7 below src/hdl/import/, ip_projects/import/ or src/fw/import/
#     outside an IP of the import list (UPLOAD_IMPORTS, exact name):
#     src/hdl/import/{v_src,vhd_src}/<category>/<ip_name>/,
#     ip_projects/import/<category>/<ip_name>/,
#     src/fw/import/<category>/<ip_name>/; directly below
#     src/hdl/import/ only an empty .gitkeep
#   8 below ip_projects/ or src/fw/ outside
#     <kind>/<category>/<ip_name>/ with the kind private, import or
#     ai (IP_PATTERN); directly below ip_projects/ and src/fw/ only
#     an empty .gitkeep
#   In rules 7 and 8 <category> is a name of the category list
#   (CATEGORIES, exact).
#   9 below ip/ outside a release directory
#     ip/hanaesori/<ver>/<ip>_v<major>_<minor>/ (digits) of an IP of
#     the release list (UPLOAD_RELEASES, exact name); directly below
#     ip/hanaesori/ and ip/hanaesori/<ver>/ only an empty .gitkeep
#  10 projects/<name> or src/app/<name> of a system project of the
#     local list (LOCAL_PROJECTS, exact name), whatever is there (a
#     directory, a symbolic link, a file), and every path below: it
#     stays local
# Rules 7 to 9 refuse the places in another letter case as a whole.
# Besides, the whole commit is refused when the root .gitignore is
# not a regular file or holds a byte other than printable ASCII and
# LF, when an attribute gives it a filter or a working-tree-encoding,
# when an upload list or the category list is refused, or when the
# upload list block of .gitignore differs from the lists.
HDL_DIR_PATTERN='(^|/)[Ss][Rr][Cc]/[Hh][Dd][Ll]/'
PRIVATE_PATTERN='(^|/)[Ss][Rr][Cc]/[Hh][Dd][Ll]/[Pp][Rr][Ii][Vv][Aa][Tt][Ee]/'
READABLE_PATTERN='^(src/hdl/(import|ai)|projects/[^/]+/src/hdl/instance)/(v_src|vhd_src)/'
# The IP trees: ip_projects/<kind>/<category>/<ip_name>/ and
# src/fw/<kind>/<category>/<ip_name>/<platform>/ (the only pattern
# that holds the shape of src/fw; BASH_REMATCH 2 is the kind, 3 the
# category, 4 the IP name), and the imported HDL
# src/hdl/import/{v_src,vhd_src}/<category>/<ip_name>/
# (BASH_REMATCH 2 is the category, 3 the IP name).
IP_PATTERN='^(ip_projects|src/fw)/(private|import|ai)/([^/]+)/([^/]+)/.'
IMPORT_HDL_PATTERN='^src/hdl/import/(v_src|vhd_src)/([^/]+)/([^/]+)/.'
IP_DIR_PATTERN='^([Ii][Pp]_[Pp][Rr][Oo][Jj][Ee][Cc][Tt][Ss]|[Ss][Rr][Cc]/[Ff][Ww])/'
IMPORT_DIR_PATTERN='^([Ss][Rr][Cc]/[Hh][Dd][Ll]|[Ii][Pp]_[Pp][Rr][Oo][Jj][Ee][Cc][Tt][Ss]|[Ss][Rr][Cc]/[Ff][Ww])/[Ii][Mm][Pp][Oo][Rr][Tt]/'
RELEASE_DIR_PATTERN='^[Ii][Pp]/'
RELEASE_NAME_PATTERN='^(.+)_v[0-9]+_[0-9]+$'
RELEASED_PATTERN='^ip/hanaesori/'
# A system project and its application sources: the entry of that
# name and every path below it (BASH_REMATCH 2 is the project
# name).
PROJECT_PATTERN='^(projects|src/app)/([^/]+)(/|$)'
TB_PATTERN='^(src/tb/common|projects/[^/]+/src/tb|ip_projects/(private|import|ai)/[^/]+/[^/]+/src/tb)/'
GITIGNORE_PATTERN='(^|/)\.[Gg][Ii][Tt][Ii][Gg][Nn][Oo][Rr][Ee]$'
RTL_COMMON_HDL_PATTERN='(^|/)[Rr][Tt][Ll]_[Cc][Oo][Mm][Mm][Oo][Nn]/[Hh][Dd][Ll]/'
NEGATION_PATTERN='^[[:space:]]*!'
PROTECTED_PATTERN='protect[[:space:]]+begin_protected'
ASSISTANT_SECTION='Local Assistant Configuration'
ASSISTANT_NAMES=()
# A plain name: no '/' (one trailing '/' is removed first), no
# white space, no pattern or escape character.
PLAIN_NAME_PATTERN='^[^][/*?!\[:space:]]+$'

# Upload lists (common/rules/DESIGN_RULES.md, Source Tree), read
# only through their reader upload_list.sh. The lines between the
# two marker lines of the root .gitignore are generated from them
# (upload_block).
UPLOAD_READER="$SCRIPT_DIR/upload_list.sh"
UPLOAD_IMPORTS_FILE="common/scripts/upload_imports.conf"
UPLOAD_RELEASES_FILE="common/scripts/upload_releases.conf"
LOCAL_PROJECTS_FILE="common/scripts/local_projects.conf"
BLOCK_BEGIN='# BEGIN UPLOAD LISTS (generated by make git-upload-list; do not edit)'
BLOCK_END='# END UPLOAD LISTS'
UPLOAD_IMPORTS=()
UPLOAD_RELEASES=()
LOCAL_PROJECTS=()
# Categories of rules 7 and 8: the names that hdl_categories.sh, the
# only reader of common/scripts/hdl_categories.conf, accepts.
CATEGORY_READER="$SCRIPT_DIR/hdl_categories.sh"
CATEGORIES_FILE="common/scripts/hdl_categories.conf"
CATEGORIES=()

# One set of checks (check_paths), two views of the commit. make
# git-commit (VIEW=worktree) checks the working tree, which git add -A
# then stages. The pre-commit hook (VIEW=index) checks the index that
# git gives the hook (GIT_INDEX_FILE; also the temporary index of
# git commit -a or git commit <path>): the paths that differ from
# HEAD, each with its mode and blob there (set_entry); content checks
# read the staged blob, never the working-tree file.
VIEW=worktree
ENTRY_MODE=""
ENTRY_OID=""
CONTENT_FILE=""
BLOB_FILE=""
EMPTY_OID=""
# The files that the checks read from the working tree, through their
# readers (CONTROL_FILES), then the checks themselves (this script, the
# readers) and the hook files that run them (CHECKER_FILES): in the hook
# the index must hold the same bytes (require_staged_controls), so that
# the commit holds what the checks read and the checks that ran.
CONTROL_FILES=(.gitignore "$UPLOAD_IMPORTS_FILE" "$UPLOAD_RELEASES_FILE" "$LOCAL_PROJECTS_FILE" "$CATEGORIES_FILE")
CHECKER_FILES=(common/scripts/git_workflow.sh common/scripts/upload_list.sh common/scripts/hdl_categories.sh
    "${HOOKS[@]/#/common/hooks/}")
# A record of git diff-index --raw --no-abbrev: BASH_REMATCH 1 is the
# mode in the index (000000: the commit deletes the path), 2 the blob.
RAW_PATTERN='^:[0-7]{6} ([0-7]{6}) [0-9a-f]+ ([0-9a-f]+) [A-Z]$'
# The one line of git ls-files -s for a regular file at stage 0:
# BASH_REMATCH 2 is the blob, 3 the path.
STAGE_PATTERN=$'^(100644|100755) ([0-9a-f]+) 0\t(.*)$'

# Every git call of this script goes through g() (no replace refs, see
# GIT_NO_REPLACE_OBJECTS above).
g() { git -c core.useReplaceRefs=false -C "$REPO_ROOT" "$@"; }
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
# Upload Lists
# ============================================================

# read_upload_lists: fill UPLOAD_IMPORTS, UPLOAD_RELEASES and
# LOCAL_PROJECTS with the names that upload_list.sh prints; false
# when it refuses a list (its [ERROR] line names the reason).
read_upload_lists() {
    local list name
    list="$("$UPLOAD_READER" imports)" || return 1
    while IFS= read -r name; do
        if [[ -n "$name" ]]; then
            UPLOAD_IMPORTS+=("$name")
        fi
    done <<< "$list"
    list="$("$UPLOAD_READER" releases)" || return 1
    while IFS= read -r name; do
        if [[ -n "$name" ]]; then
            UPLOAD_RELEASES+=("$name")
        fi
    done <<< "$list"
    list="$("$UPLOAD_READER" locals)" || return 1
    while IFS= read -r name; do
        if [[ -n "$name" ]]; then
            LOCAL_PROJECTS+=("$name")
        fi
    done <<< "$list"
}

# upload_block: print the lines that belong between the marker
# lines, each list sorted bytewise (a name sorts before every name
# that it starts, so the closing lines of a release name never
# follow the opening line of a longer one). Per IP of the import
# list: its HDL, project and driver directories (any category). Per
# IP of the release list: its release directories
# <ip>_v<major>_<minor>/ below every
# <ver>/; the two lines after the opening line close again a name
# with another character than a digit or '_' after '<ip>_v', or
# with more than one '_' there. Per system project of the local
# list: the entries projects/<name> and src/app/<name>, whatever
# they are, ignored as a whole (a later negation cannot open a file
# below an ignored directory).
upload_block() {
    local name
    for name in $(printf '%s\n' ${UPLOAD_IMPORTS[@]+"${UPLOAD_IMPORTS[@]}"} | LC_ALL=C sort); do
        printf '!/src/hdl/import/v_src/*/%s/\n' "$name"
        printf '!/src/hdl/import/vhd_src/*/%s/\n' "$name"
        printf '!/ip_projects/import/*/%s/\n' "$name"
        printf '!/src/fw/import/*/%s/\n' "$name"
    done
    for name in $(printf '%s\n' ${UPLOAD_RELEASES[@]+"${UPLOAD_RELEASES[@]}"} | LC_ALL=C sort); do
        printf '!/ip/hanaesori/*/%s_v[0-9]*_[0-9]*/\n' "$name"
        printf '/ip/hanaesori/*/%s_v*[!0-9_]*/\n' "$name"
        printf '/ip/hanaesori/*/%s_v*_*_*/\n' "$name"
    done
    for name in $(printf '%s\n' ${LOCAL_PROJECTS[@]+"${LOCAL_PROJECTS[@]}"} | LC_ALL=C sort); do
        printf '/projects/%s\n' "$name"
        printf '/src/app/%s\n' "$name"
    done
}

# gitignore_block: print the lines between the marker lines of the
# root .gitignore; false unless each marker line is there exactly
# once (the whole line), BEGIN before END.
gitignore_block() {
    awk -v b="$BLOCK_BEGIN" -v e="$BLOCK_END" '
        $0 == b { nb++; if (ne > 0) bad = 1; inb = 1; next }
        $0 == e { ne++; if (!inb) bad = 1; inb = 0; next }
        inb { print }
        END { if (nb == 1 && ne == 1 && !bad) exit 0; exit 1 }
    ' "$REPO_ROOT/.gitignore"
}

# upload_block_status: 0 when the .gitignore block equals the
# lines that the lists give (byte for byte, blank lines included),
# 1 when it differs, 2 when the marker lines are not there as
# gitignore_block needs them.
upload_block_status() {
    local current expected
    current="$(gitignore_block && echo .)" || return 2
    expected="$(upload_block && echo .)" || return 2
    [[ "$current" == "$expected" ]] || return 1
}

# require_upload_lists <refusal>: read the lists and stop, with
# <refusal> before the reason, when a list is refused.
require_upload_lists() {
    read_upload_lists ||
        die "$1: an upload list is refused (see above; $UPLOAD_IMPORTS_FILE, $UPLOAD_RELEASES_FILE, $LOCAL_PROJECTS_FILE)."
}

# require_categories: fill CATEGORIES and stop the commit when
# hdl_categories.sh refuses the category list (its [ERROR] line
# names the reason).
require_categories() {
    local list name
    list="$("$CATEGORY_READER")" ||
        die "Refusing to commit: the category list is refused (see above; $CATEGORIES_FILE)."
    while IFS= read -r name; do
        if [[ -n "$name" ]]; then
            CATEGORIES+=("$name")
        fi
    done <<< "$list"
}

markers_message() {
    echo ".gitignore must hold the marker lines '$BLOCK_BEGIN' and '$BLOCK_END', once each, in this order"
}

# require_root_gitignore <refusal>: stop, with <refusal> before the
# reason, unless the root .gitignore is a regular file of printable
# ASCII (space to '~') and LF only. Git does not follow a symbolic
# link to a .gitignore in the working tree; it ends a pattern at a
# NUL byte, which the shell drops; and it takes CR inside a line, TAB,
# FF, and invisible or lookalike non-ASCII characters literally,
# which the change notice cannot show. In each case git would apply
# other rules than the checks read or the notice shows. The generated
# block holds only such bytes (list names are letters, 0-9, _).
require_root_gitignore() {
    local other
    [[ -f "$REPO_ROOT/.gitignore" && ! -L "$REPO_ROOT/.gitignore" ]] ||
        die "$1: the root .gitignore is missing, a symbolic link, or not a regular file."
    other="$(LC_ALL=C tr -d ' -~\n' < "$REPO_ROOT/.gitignore" | wc -c)" ||
        die "$1: cannot read the root .gitignore."
    (( other == 0 )) ||
        die "$1: the root .gitignore holds a byte other than printable ASCII and LF (for example NUL, CR, TAB, or a non-ASCII character)."
}

cmd_upload_list() {
    local status git_dir was_local name listed

    require_root_gitignore "Not written"
    require_upload_lists "Not written"
    # The local projects of the block as it is: a name that the new
    # block no longer holds is not kept local any more.
    was_local="$(gitignore_block 2>/dev/null | sed -n 's|^/projects/\([A-Za-z][A-Za-z0-9_]*\)$|\1|p')" || was_local=""
    status=0
    upload_block_status || status=$?
    case "$status" in
        0)
            info ".gitignore: the upload list block is up to date."
            return ;;
        1) ;;
        *) die "Not written: $(markers_message)." ;;
    esac

    # The new file is written in the git dir and moved into place.
    git_dir="$(g rev-parse --absolute-git-dir)" ||
        die "Cannot find the git directory."
    LIST_FILE="$(mktemp "$git_dir/rtl_gitignore.XXXXXX")" ||
        die "Cannot write .gitignore."
    trap 'rm -f -- "$LIST_FILE"' EXIT
    {
        awk -v b="$BLOCK_BEGIN" '{ print } $0 == b { exit }' "$REPO_ROOT/.gitignore" &&
        upload_block &&
        awk -v e="$BLOCK_END" 'f { print } $0 == e { f = 1; print }' "$REPO_ROOT/.gitignore"
    } > "$LIST_FILE" || die "Cannot write .gitignore."
    # mktemp creates the file with mode 600; apply the umask mode.
    chmod "$(printf '%03o' $(( 0666 & ~0$(umask) )))" "$LIST_FILE" &&
        mv -f -- "$LIST_FILE" "$REPO_ROOT/.gitignore" ||
        die "Cannot write .gitignore."
    trap - EXIT
    info ".gitignore: the upload list block was rewritten from $UPLOAD_IMPORTS_FILE, $UPLOAD_RELEASES_FILE and $LOCAL_PROJECTS_FILE."
    for name in $was_local; do
        for listed in ${LOCAL_PROJECTS[@]+"${LOCAL_PROJECTS[@]}"}; do
            if [[ "$listed" == "$name" ]]; then
                continue 2
            fi
        done
        echo "[WARNING] .gitignore: projects/$name and src/app/$name are no longer kept local ($name is not in $LOCAL_PROJECTS_FILE): the next commit uploads them."
    done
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

# set_entry <i>: in the hook (VIEW=index), ENTRY_MODE and ENTRY_OID
# become the mode and blob that the index holds for paths[i] (arrays
# modes and oids of cmd_hook_pre_commit). The helpers below take the path
# being checked and, in the hook, read its entry.
set_entry() {
    ENTRY_MODE="${modes[$1]-}"
    ENTRY_OID="${oids[$1]-}"
}

# regular_entry <path>: the commit carries a regular file there (not
# a symbolic link, a directory or a submodule).
regular_entry() {
    if [[ "$VIEW" == index ]]; then
        [[ "$ENTRY_MODE" == 100644 || "$ENTRY_MODE" == 100755 ]]
    else
        [[ -f "$REPO_ROOT/$1" && ! -L "$REPO_ROOT/$1" ]]
    fi
}

# content_file <path>: set CONTENT_FILE to the file that holds the
# content to check: the working-tree file, or in the hook a copy of
# the staged blob (BLOB_FILE, in the git dir). False in both views
# when the commit carries no regular file there (a symbolic link is
# not followed); a staged blob that cannot be read stops the check
# (exit 2, path listed through safe).
content_file() {
    regular_entry "$1" || return 1
    if [[ "$VIEW" != index ]]; then
        CONTENT_FILE="$REPO_ROOT/$1"
        return 0
    fi
    if ! g cat-file blob "$ENTRY_OID" > "$BLOB_FILE" 2>/dev/null; then
        safe '[ERROR] Refusing to commit: cannot read the staged file: ' "$1" >&2
        exit 2
    fi
    CONTENT_FILE="$BLOB_FILE"
}

# empty_gitkeep <path>: a regular file named .gitkeep of size 0.
empty_gitkeep() {
    [[ "${1##*/}" == .gitkeep ]] || return 1
    if [[ "$VIEW" == index ]]; then
        regular_entry "$1" && [[ "$ENTRY_OID" == "$EMPTY_OID" ]]
    else
        [[ -f "$REPO_ROOT/$1" && ! -L "$REPO_ROOT/$1" && ! -s "$REPO_ROOT/$1" ]]
    fi
}

# negation_gitignore <path>: a .gitignore outside the root (the
# path has a '/') that holds a negation line. Status only; an
# unreadable file, and one that is not a regular file (a symbolic
# link), counts as one (fail closed).
negation_gitignore() {
    local status=0
    [[ "$1" == */* ]] || return 1
    content_file "$1" || return 0
    LC_ALL=C grep -a -q -E -- "$NEGATION_PATTERN" "$CONTENT_FILE" 2>/dev/null ||
        status=$?
    (( status != 1 ))
}

# protected_hdl <path>: the file holds a protected block. Status
# only, nothing is printed; a missing or unreadable file, and one that
# is not a regular file (a symbolic link), has none.
protected_hdl() {
    content_file "$1" || return 1
    LC_ALL=C grep -a -i -q -E -- "$PROTECTED_PATTERN" "$CONTENT_FILE" 2>/dev/null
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
# magic. A failed check exits with status 2. In the hook the commit
# carries what the index holds: every listed path that it does not
# delete.
committed() {
    local status=0
    if [[ "$VIEW" == index ]]; then
        [[ "$ENTRY_MODE" != 000000 ]]
        return
    fi
    [[ -e "$REPO_ROOT/$1" || -L "$REPO_ROOT/$1" ]] || return 1
    printf './%s\0' "$1" | g check-ignore -q -z --stdin || status=$?
    case "$status" in
        0) return 1 ;;
        1) return 0 ;;
    esac
    safe '[ERROR] Cannot check the ignore rules for: ' "$1" >&2
    exit 2
}

# listed_name <name> <list>...: <name> equals one of the names of
# <list> (exact, bytewise).
listed_name() {
    local want="$1" name
    shift
    for name in "$@"; do
        if [[ "$want" == "$name" ]]; then
            return 0
        fi
    done
    return 1
}

# imported_path <path>: a path that rule 7 allows: inside an IP of
# UPLOAD_IMPORTS in a category of CATEGORIES (lower case places, see
# IP_PATTERN and IMPORT_HDL_PATTERN), or the empty .gitkeep directly
# below src/hdl/import/.
imported_path() {
    local category name
    if [[ "$1" == src/hdl/import/.gitkeep ]]; then
        empty_gitkeep "$1"
        return
    elif [[ "$1" =~ $IMPORT_HDL_PATTERN ]]; then
        category="${BASH_REMATCH[2]}"
        name="${BASH_REMATCH[3]}"
    elif [[ "$1" =~ $IP_PATTERN && "${BASH_REMATCH[2]}" == import ]]; then
        category="${BASH_REMATCH[3]}"
        name="${BASH_REMATCH[4]}"
    else
        return 1
    fi
    listed_name "$category" ${CATEGORIES[@]+"${CATEGORIES[@]}"} &&
        listed_name "$name" ${UPLOAD_IMPORTS[@]+"${UPLOAD_IMPORTS[@]}"}
}

# ip_path <path>: a path that rule 8 allows: inside
# <kind>/<category>/<ip_name>/ below ip_projects/ or src/fw/ (lower
# case, IP_PATTERN) with a category of CATEGORIES, or an empty
# .gitkeep directly below ip_projects/ or src/fw/.
ip_path() {
    case "$1" in
        ip_projects/.gitkeep|src/fw/.gitkeep) empty_gitkeep "$1" ;;
        *) [[ "$1" =~ $IP_PATTERN ]] &&
               listed_name "${BASH_REMATCH[3]}" ${CATEGORIES[@]+"${CATEGORIES[@]}"} ;;
    esac
}

# released_path <path>: a path that rule 9 allows: below
# ip/hanaesori/<ver>/<ip>_v<major>_<minor>/ (lower case) of an IP of
# UPLOAD_RELEASES, or an empty .gitkeep directly below ip/hanaesori/
# or ip/hanaesori/<ver>/.
released_path() {
    local rest ip
    [[ "$1" == ip/hanaesori/* ]] || return 1
    rest="${1#ip/hanaesori/}"
    if [[ "$rest" != */* ]]; then
        empty_gitkeep "$1"
        return
    fi
    rest="${rest#*/}"
    if [[ "$rest" != */* ]]; then
        empty_gitkeep "$1"
        return
    fi
    [[ "${rest%%/*}" =~ $RELEASE_NAME_PATTERN ]] || return 1
    ip="${BASH_REMATCH[1]}"
    listed_name "$ip" ${UPLOAD_RELEASES[@]+"${UPLOAD_RELEASES[@]}"}
}

# local_path <path>: a path that rule 10 refuses: projects/<name>
# or src/app/<name> of a project of LOCAL_PROJECTS, or below it.
local_path() {
    [[ "$1" =~ $PROJECT_PATTERN ]] &&
        listed_name "${BASH_REMATCH[2]}" ${LOCAL_PROJECTS[@]+"${LOCAL_PROJECTS[@]}"}
}

# check_places: list every path of the array paths that breaks a
# place rule (see Places) and that the commit carries; false if any.
# Run it with LC_ALL=C in a subshell.
check_places() {
    local i file rule status=0
    for (( i = 0; i < ${#paths[@]}; i++ )); do
        file="${paths[i]}"
        set_entry "$i"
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
        elif [[ "$file" =~ $IMPORT_DIR_PATTERN ]] && ! imported_path "$file"; then
            rule="7, below an import/ directory outside an IP of the import list ($UPLOAD_IMPORTS_FILE)"
        elif [[ "$file" =~ $IP_DIR_PATTERN ]] && ! ip_path "$file"; then
            rule="8, below ip_projects/ or src/fw/ outside <kind>/<category>/<ip_name>/ (kind private, import or ai; category of $CATEGORIES_FILE)"
        elif [[ "$file" =~ $RELEASE_DIR_PATTERN ]] && ! released_path "$file"; then
            rule="9, below ip/ outside a release directory ip/hanaesori/<ver>/<ip>_v<major>_<minor>/ of an IP of the release list ($UPLOAD_RELEASES_FILE)"
        elif local_path "$file"; then
            rule="10, a system project of the local list ($LOCAL_PROJECTS_FILE): it stays local"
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

# report_list_change <imports|releases|locals> <list file> <git dir>: when the
# staged changes (array staged of cmd_commit or of the hook) hold the list file,
# print the names that the commit adds to and removes from the list
# at HEAD. The version at HEAD is read through upload_list.sh from a
# copy in the git dir; a missing or refused version there counts as
# no name. The lists were named <name>.txt before: when HEAD holds
# no <name>.conf, its <name>.txt is the version at HEAD, so that a
# name lost at the change of the file name shows as removed.
report_list_change() {
    local kind="$1" list="$2" now old="" added removed s found="" head_list
    for s in ${staged[@]+"${staged[@]}"}; do
        if [[ "$s" == "$list" ]]; then
            found=1
        fi
    done
    [[ -n "$found" ]] || return 0
    now="$("$UPLOAD_READER" "$kind")" || die "Cannot read $list."
    LIST_FILE="$(mktemp "$3/rtl_git_list.XXXXXX")" || die "Cannot read $list at HEAD."
    trap 'rm -f -- "$LIST_FILE"' EXIT
    head_list="$list"
    if ! g cat-file -e "HEAD:$list" 2>/dev/null && g cat-file -e "HEAD:${list%.conf}.txt" 2>/dev/null; then
        head_list="${list%.conf}.txt"
    fi
    if g cat-file -e "HEAD:$head_list" 2>/dev/null; then
        g cat-file blob "HEAD:$head_list" > "$LIST_FILE" || die "Cannot read $head_list at HEAD."
        old="$("$UPLOAD_READER" "$kind" "$LIST_FILE" 2>/dev/null)" || {
            echo "[WARNING] $head_list at HEAD is refused by upload_list.sh; every name counts as added."
            old=""
        }
    fi
    rm -f -- "$LIST_FILE"
    trap - EXIT
    added="$(LC_ALL=C comm -13 <(printf '%s\n' "$old" | LC_ALL=C sort) <(printf '%s\n' "$now" | LC_ALL=C sort))"
    removed="$(LC_ALL=C comm -23 <(printf '%s\n' "$old" | LC_ALL=C sort) <(printf '%s\n' "$now" | LC_ALL=C sort))"
    info "This commit changes the upload list $list:"
    if [[ "$head_list" != "$list" ]]; then
        echo "  (compared with $head_list, the former name of the list at HEAD)"
    fi
    if [[ "$kind" == locals ]]; then
        echo "  (a project of this list stays local; a removed name is uploaded again)"
    fi
    if [[ -z "$added$removed" ]]; then
        echo "  (no name added or removed)"
    fi
    while IFS= read -r s; do
        if [[ -n "$s" ]]; then
            echo "  added: $s"
        fi
    done <<< "$added"
    while IFS= read -r s; do
        if [[ -n "$s" ]]; then
            echo "  removed: $s"
        fi
    done <<< "$removed"
}

# outside_block: print the .gitignore text on stdin without the
# lines between the marker lines (the marker lines stay); the whole
# text when the marker lines are not there as gitignore_block needs
# them.
outside_block() {
    awk -v b="$BLOCK_BEGIN" -v e="$BLOCK_END" '
        { line[NR] = $0 }
        $0 == b { nb++; if (ne > 0) bad = 1; bl = NR }
        $0 == e { ne++; if (nb == 0) bad = 1; el = NR }
        END {
            ok = (nb == 1 && ne == 1 && !bad)
            for (i = 1; i <= NR; i++)
                if (!ok || i <= bl || i >= el) print line[i]
        }
    '
}

# report_gitignore_change: when the staged changes (array staged of
# cmd_commit or of the hook) change the root .gitignore outside the upload list
# block, print the lines that the commit adds and removes there, and
# the lines that diff shows at a new place that are not added ones
# (moved; the order matters: the last matching pattern wins). Moved
# lines are sorted and carry no position; of two swapped neighbours
# diff names one. Blank lines are not listed. The block itself was
# compared with the lists. A missing version at HEAD counts as an
# empty file. The texts end with '.' until compared, so that the
# command substitution keeps their trailing blank lines.
report_gitignore_change() {
    local now old added removed moved s found="" status
    for s in ${staged[@]+"${staged[@]}"}; do
        if [[ "$s" == .gitignore ]]; then
            found=1
        fi
    done
    [[ -n "$found" ]] || return 0
    now="$(g cat-file blob :.gitignore | outside_block && echo .)" ||
        die "Cannot read the staged .gitignore."
    now="${now%.}"
    old=""
    if g cat-file -e HEAD:.gitignore 2>/dev/null; then
        old="$(g cat-file blob HEAD:.gitignore | outside_block && echo .)" ||
            die "Cannot read .gitignore at HEAD."
        old="${old%.}"
    fi
    [[ "$now" != "$old" ]] || return 0
    added="$(LC_ALL=C comm -13 <(printf '%s\n' "$old" | LC_ALL=C sort) <(printf '%s\n' "$now" | LC_ALL=C sort))"
    removed="$(LC_ALL=C comm -23 <(printf '%s\n' "$old" | LC_ALL=C sort) <(printf '%s\n' "$now" | LC_ALL=C sort))"
    info "This commit changes the root .gitignore outside the upload list block:"
    found=""
    while IFS= read -r s; do
        if [[ "$s" == *[![:space:]]* ]]; then
            safe '  added: ' "$s"
            found=1
        fi
    done <<< "$added"
    while IFS= read -r s; do
        if [[ "$s" == *[![:space:]]* ]]; then
            safe '  removed: ' "$s"
            found=1
        fi
    done <<< "$removed"
    status=0
    moved="$(LC_ALL=C diff <(printf '%s\n' "$old") <(printf '%s\n' "$now") |
        LC_ALL=C sed -n 's/^> //p' | LC_ALL=C sort)" || status=$?
    (( status <= 1 )) || die "Cannot compare .gitignore with HEAD."
    moved="$(LC_ALL=C comm -23 <(printf '%s\n' "$moved") <(printf '%s\n' "$added"))"
    while IFS= read -r s; do
        if [[ "$s" == *[![:space:]]* ]]; then
            safe '  moved: ' "$s"
            found=1
        fi
    done <<< "$moved"
    if [[ -z "$found" ]]; then
        echo "  (only blank lines changed)"
    fi
}

# require_gitignore_attrs [--cached]: stop unless the attributes give
# the root .gitignore no filter and no working-tree-encoding: git may
# not convert it between the checked bytes and the commit or a later
# checkout. Without --cached they are read from the working tree
# (.gitattributes there, else the index; info/attributes;
# core.attributesFile) as git add -A reads them; with --cached (the
# hook) from the index, as the commit will hold the .gitattributes.
require_gitignore_attrs() {
    local opt="$1" attrs line
    if [[ -n "$opt" ]]; then
        attrs="$(g check-attr "$opt" filter working-tree-encoding -- .gitignore)" ||
            die "Refusing to commit: cannot read the attributes of the root .gitignore."
    else
        attrs="$(g check-attr filter working-tree-encoding -- .gitignore)" ||
            die "Refusing to commit: cannot read the attributes of the root .gitignore."
    fi
    while IFS= read -r line; do
        case "${line##*: }" in
            unspecified|unset) ;;
            *) die "Refusing to commit: an attribute gives the root .gitignore a filter or a working-tree-encoding (git check-attr ${opt:+$opt }filter working-tree-encoding -- .gitignore)." ;;
        esac
    done <<< "$attrs"
}

# check_paths: the checks of the paths of the commit (array paths,
# not empty; in the hook with modes and oids), shared by make
# git-commit and the pre-commit hook: files that must not be tracked,
# the hook files, the upload lists and their block, the category
# list, the places, the Engineer lines. Stops at the first check that
# refuses.
check_paths() {
    local i j n bad file status lower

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

    # Hook files (common/hooks/<name> of HOOKS): git skips a hook file
    # that is not executable, and a commit carries its mode to every
    # later checkout. A changed one stays an executable regular file
    # (in the hook: mode 100755 in the index); deleting one is refused.
    bad=()
    for (( i = 0; i < ${#paths[@]}; i++ )); do
        file="${paths[i]}"
        [[ "$file" == common/hooks/* ]] &&
            listed_name "${file#common/hooks/}" "${HOOKS[@]}" || continue
        set_entry "$i"
        if [[ "$VIEW" == index ]]; then
            [[ "$ENTRY_MODE" == 100755 ]] || bad+=("$file")
        else
            [[ -f "$REPO_ROOT/$file" && ! -L "$REPO_ROOT/$file" &&
               -x "$REPO_ROOT/$file" ]] || bad+=("$file")
        fi
    done
    if [[ -n "${bad[@]+set}" ]]; then
        safe '  ' "${bad[@]}" >&2
        unstage_hint
        die "Refusing to commit hook files that are deleted or not executable regular files (git skips a hook that is not executable; see make git-hooks-status)."
    fi

    # Paths that name a file of CONTROL_FILES or CHECKER_FILES in
    # another ASCII letter case: on a case-insensitive file system such
    # a path is that file, and a checkout could write it over what the
    # checks read or run. Deleting one is allowed, and the exact path is
    # not refused here. One tr for all paths (Bash 3.2 has no ${x,,});
    # NUL-separated, so every name stays whole.
    lower=()
    while IFS= read -r -d '' file; do
        lower+=("$file")
    done < <(printf '%s\0' "${paths[@]}" "${CONTROL_FILES[@]}" "${CHECKER_FILES[@]}" |
             LC_ALL=C tr 'A-Z' 'a-z')
    n=${#paths[@]}
    (( ${#lower[@]} == n + ${#CONTROL_FILES[@]} + ${#CHECKER_FILES[@]} )) ||
        die "Refusing to commit: cannot compare the paths with the control files."
    bad=()
    for (( i = 0; i < n; i++ )); do
        file="${paths[i]}"
        listed_name "$file" "${CONTROL_FILES[@]}" "${CHECKER_FILES[@]}" && continue
        for (( j = n; j < ${#lower[@]}; j++ )); do
            if [[ "${lower[i]}" == "${lower[j]}" ]]; then
                set_entry "$i"
                committed "$file" && bad+=("$file")
                break
            fi
        done
    done
    if [[ -n "${bad[@]+set}" ]]; then
        safe '  ' "${bad[@]}" >&2
        unstage_hint
        die "Refusing to commit paths that differ from a control file, a checker script, or a hook file only in letter case (a case-insensitive file system takes them for that file)."
    fi

    # Upload lists: a refused list or a .gitignore block that differs
    # from the lists stops the whole commit; so does a refused
    # category list.
    require_upload_lists "Refusing to commit"
    require_categories
    status=0
    upload_block_status || status=$?
    case "$status" in
        0) ;;
        1) die "Refusing to commit: the upload list block of .gitignore differs from $UPLOAD_IMPORTS_FILE, $UPLOAD_RELEASES_FILE and $LOCAL_PROJECTS_FILE; run make git-upload-list." ;;
        *) die "Refusing to commit: $(markers_message)." ;;
    esac

    # Places: renames are listed as the old path (removed, not
    # checked) and the new path (checked).
    read_assistant_names
    status=0
    ( LC_ALL=C; check_places ) || status=$?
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
    for (( i = 0; i < ${#paths[@]}; i++ )); do
        file="${paths[i]}"
        set_entry "$i"
        [[ "$file" =~ $HDL_PATTERN ]] && regular_entry "$file" || continue
        committed "$file" || continue
        content_file "$file"
        hdl_engineer_ok "$CONTENT_FILE" || bad+=("$file")
    done
    if [[ -n "${bad[@]+set}" ]]; then
        safe '  ' "${bad[@]}" >&2
        unstage_hint
        die "Workspace HDL: every line whose first word is 'Engineer' followed by ':' (comment or code) must hold '<engineer>'; write the header as '// Engineer : <engineer>' (VHDL: '-- Engineer : <engineer>') (see common/rules/DESIGN_RULES.md Header; make rtl-header)."
    fi
}

cmd_commit() {
    local msg="$1" branch file paths count git_dir status staged base

    branch="$(current_branch)"
    require_branch "$branch"

    [[ -n "$msg" ]] || die 'MSG is required: make git-commit MSG="feat: ..."'
    [[ "$msg" =~ $MSG_PATTERN ]] ||
        die "Commit message must start with feat|fix|refactor|test|docs|build|chore|perf: (e.g. 'feat: add SPI master')."
    # The hooks run at the commit below; refuse before staging.
    require_hook_files
    require_checker_files

    # The root .gitignore first: without its rules (a link, a NUL
    # byte) the listing below would hold the ignored files, and the
    # refusal would name them instead of the cause.
    require_root_gitignore "Refusing to commit"
    # Read before anything is staged.
    require_gitignore_attrs ""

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

    check_paths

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

    # The notices below are printed once: the marker tells the
    # pre-commit hook of this commit not to print them again. It is the
    # digest of the staged listing (hash-object --stdin writes nothing),
    # so it matches only the listing of this commit; it suppresses only
    # the notices, never a check. An internal variable, no interface.
    # Taken before the notices: a change staged after it makes the hook
    # print them.
    base="$(listing_base)" || die "Cannot list staged files."
    RTL_GIT_NOTICES_SHOWN="$(staged_listing "$base" | g hash-object --no-filters --stdin)" ||
        die "Cannot list staged files."
    export RTL_GIT_NOTICES_SHOWN

    report_list_change imports "$UPLOAD_IMPORTS_FILE" "$git_dir"
    report_list_change releases "$UPLOAD_RELEASES_FILE" "$git_dir"
    report_list_change locals "$LOCAL_PROJECTS_FILE" "$git_dir"
    report_gitignore_change

    info "Committing on $branch:"
    safe '  ' "${paths[@]}"
    g commit -m "$msg"
}

# require_staged_controls: stop unless each file of CONTROL_FILES and
# CHECKER_FILES (what the checks read from the working tree, and the
# checks and hook files themselves) is in the index with the same bytes
# (git hash-object --no-filters of the working-tree file against the
# stage 0 blob), a regular file in both, so that the commit holds what
# the checks read and the checks that ran. A data file that is a
# regular file in neither view (missing, or a symbolic link, in both) is
# left to its reader or to require_root_gitignore, which refuse it with
# the cause. A file of CHECKER_FILES is left to the other checks only
# when it is missing in both views (the hook cannot start, the reader
# fails, or require_hook_files refuses it); anything else that is not a
# regular file there (a symbolic link, also one in both views) is
# refused: the commit would carry another checker than the one that
# ran.
require_staged_controls() {
    local f entry want have
    for f in "${CONTROL_FILES[@]}" "${CHECKER_FILES[@]}"; do
        entry="$(g ls-files -s -- ":(literal)$f")" ||
            die "Refusing to commit: cannot list the staged paths."
        want=""
        if [[ "$entry" =~ $STAGE_PATTERN ]]; then
            if [[ "${BASH_REMATCH[3]}" == "$f" ]]; then
                want="${BASH_REMATCH[2]}"
            fi
        fi
        have=""
        if [[ -f "$REPO_ROOT/$f" && ! -L "$REPO_ROOT/$f" ]]; then
            have="$(g hash-object --no-filters -- "$REPO_ROOT/$f")" ||
                die "Refusing to commit: cannot read $f."
        fi
        if [[ -z "$want" && -z "$have" ]]; then
            if listed_name "$f" "${CHECKER_FILES[@]}" &&
               [[ -n "$entry" || -e "$REPO_ROOT/$f" || -L "$REPO_ROOT/$f" ]]; then
                die "Refusing to commit: $f is not a regular file in the index or in the working tree; restore the file."
            fi
            continue
        fi
        [[ "$have" == "$want" ]] ||
            die "Refusing to commit: $f differs between the index and the working tree; stage it or restore it."
    done
}

# usable_hook <path>: an executable regular file, not a symbolic link
# (the test of require_hook_files and hooks-status).
usable_hook() {
    [[ -f "$1" && ! -L "$1" && -x "$1" ]]
}

# require_hook_files: every hook file of HOOKS in the working tree is
# usable. git skips a hook file that is missing or not executable and
# commits all the same, so the hook that runs refuses for the one that
# does not (git commit -a after a chmod of pre-commit alone passes
# commit-msg only; the staged mode that the commit checks see is not
# the file that git runs). Restoring the file always helps; make
# git-hooks-install only sets the executable bit.
require_hook_files() {
    local hook
    for hook in "${HOOKS[@]}"; do
        usable_hook "$HOOKS_DIR/$hook" ||
            die "Refusing to commit: the hook file common/hooks/$hook is missing, not a regular file, or not executable; restore the file or run make git-hooks-install."
    done
}

# require_checker_files: make git-commit, before it stages anything:
# no file of CHECKER_FILES is a symbolic link or another file that is
# not a regular file in the working tree (the rule of
# require_staged_controls in the hook; the hook files are refused
# before, by require_hook_files). A missing script is left to the tool
# or the reader, which cannot run then.
require_checker_files() {
    local f
    for f in "${CHECKER_FILES[@]}"; do
        if [[ -L "$REPO_ROOT/$f" ]] || [[ -e "$REPO_ROOT/$f" && ! -f "$REPO_ROOT/$f" ]]; then
            die "Refusing to commit: $f is not a regular file in the index or in the working tree; restore the file."
        fi
    done
}

# listing_base: print what the staged paths are listed against: HEAD,
# or the empty tree before the first commit.
listing_base() {
    if g rev-parse -q --verify HEAD >/dev/null; then
        echo HEAD
    else
        g hash-object -t tree /dev/null
    fi
}

# staged_listing <base>: the raw records of the staged paths against
# <base> (-z: paths as they are), one path each (--no-renames), full
# blob names, submodules included whatever the configuration says. The
# one listing of hook-pre-commit and of the marker of make git-commit.
staged_listing() {
    g diff-index --cached --raw -z --no-abbrev --no-renames \
        --ignore-submodules=none "$1" --
}

# cmd_hook_pre_commit (common/hooks/pre-commit, which holds no rule):
# no commit on main; then the checks of make git-commit on what the
# commit will hold, the index that git gives the hook against HEAD
# (the empty tree before the first commit). The development branch
# rule stays in make git-commit. Nothing staged against HEAD
# (--allow-empty, a message-only amend): nothing to check. Silent
# unless it refuses or prints the notices of make git-commit.
cmd_hook_pre_commit() {
    local base git_dir meta file digest head_ref count=0
    local paths=() modes=() oids=() staged=()

    # The full ref: with another ref named main (a tag), --short
    # would give heads/main. Compared without regard to letter case:
    # on a case-insensitive file system refs/heads/Main is the file of
    # main (NOT TESTED: macOS). tr, not ${,,}: Bash 3.2.
    head_ref="$(g symbolic-ref --quiet HEAD 2>/dev/null || true)"
    if [[ "$(printf '%s' "$head_ref" | LC_ALL=C tr 'A-Z' 'a-z')" == refs/heads/main ]]; then
        echo "[ERROR] Direct commits on main are not allowed." >&2
        echo "        Create a development branch: make git-new-branch" >&2
        exit 1
    fi
    require_hook_files

    VIEW=index
    git_dir="$(g rev-parse --absolute-git-dir)" ||
        die "Refusing to commit: cannot list the staged paths."
    base="$(listing_base)" ||
        die "Refusing to commit: cannot list the staged paths."
    EMPTY_OID="$(g hash-object -t blob /dev/null)" ||
        die "Refusing to commit: cannot list the staged paths."

    # The listing (staged_listing) and the blob copies live in the git
    # dir.
    BLOB_FILE="$(mktemp "$git_dir/rtl_git_blob.XXXXXX")" ||
        die "Refusing to commit: cannot list the staged paths."
    trap 'rm -f -- "$BLOB_FILE"' EXIT
    LIST_FILE="$(mktemp "$git_dir/rtl_git_files.XXXXXX")" ||
        die "Refusing to commit: cannot list the staged paths."
    trap 'rm -f -- "$BLOB_FILE" "$LIST_FILE"' EXIT
    staged_listing "$base" > "$LIST_FILE" ||
        die "Refusing to commit: cannot list the staged paths."
    # Only to compare with a marker of make git-commit (see below).
    digest=""
    if [[ -n "${RTL_GIT_NOTICES_SHOWN:-}" ]]; then
        digest="$(g hash-object --no-filters --stdin < "$LIST_FILE")" ||
            die "Refusing to commit: cannot list the staged paths."
    fi
    while IFS= read -r -d '' meta; do
        IFS= read -r -d '' file && [[ "$meta" =~ $RAW_PATTERN ]] ||
            die "Refusing to commit: cannot list the staged paths."
        paths+=("$file")
        modes+=("${BASH_REMATCH[1]}")
        oids+=("${BASH_REMATCH[2]}")
        count=$((count + 1))
    done < "$LIST_FILE"
    rm -f -- "$LIST_FILE"
    trap 'rm -f -- "$BLOB_FILE"' EXIT

    (( count > 0 )) || return 0

    # The attributes first (a filter would make the staged bytes
    # differ whatever is staged), then the control files, so that a
    # file deleted or changed on one side only is named as such.
    require_gitignore_attrs ""
    require_gitignore_attrs --cached
    require_staged_controls
    require_root_gitignore "Refusing to commit"
    check_paths

    # The notices of make git-commit (names added to or removed from a
    # list, root .gitignore lines outside the block), from the staged
    # paths, on stderr. make git-commit prints them itself and sets
    # RTL_GIT_NOTICES_SHOWN, the digest of its staged listing, for its
    # own commit: the notices are skipped only when it equals the
    # digest of this listing, so a value set anywhere else does not
    # match. It suppresses only these notices, never a check.
    if [[ -z "$digest" || "$RTL_GIT_NOTICES_SHOWN" != "$digest" ]]; then
        rm -f -- "$BLOB_FILE"
        trap - EXIT
        staged=("${paths[@]}")
        {
            report_list_change imports "$UPLOAD_IMPORTS_FILE" "$git_dir"
            report_list_change releases "$UPLOAD_RELEASES_FILE" "$git_dir"
            report_list_change locals "$LOCAL_PROJECTS_FILE" "$git_dir"
            report_gitignore_change
        } >&2
    fi
}

# cmd_hook_commit_msg <file> (common/hooks/commit-msg, which holds no
# rule): the subject follows the commit convention (MSG_PATTERN), as
# make git-commit requires: the first line of the file that is not
# blank, without its trailing white space. Comment lines count as text:
# git keeps them for -m and -F, and the hook cannot tell whether an
# editor ran, so a comment line before the subject is refused. No
# exception for the commands that run the hook (commit, merge). A
# relative <file> is read from the current directory (git runs the
# hook at the top of the working tree). White space is space, tab and
# CR only, bytewise (C locale), as git counts it: a line of other
# characters that a locale calls blank is the subject.
cmd_hook_commit_msg() {
    local file="$1" line subject="" ws=$' \t\r' LC_ALL=C
    require_hook_files
    [[ -n "$file" && -f "$file" && -r "$file" ]] ||
        die "Refusing to commit: cannot read the commit message file."
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == *[!$ws]* ]]; then
            subject="${line%"${line##*[!$ws]}"}"
            break
        fi
    done < "$file" ||
        die "Refusing to commit: cannot read the commit message file."
    [[ "$subject" =~ $MSG_PATTERN ]] ||
        die "Commit message must start with feat|fix|refactor|test|docs|build|chore|perf: (e.g. 'feat: add SPI master')."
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
    local force="${1:-}" current legacy hook path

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

    # Every hook file is a regular file before any is changed: chmod
    # would follow a symbolic link to its target, and the hooks refuse a
    # link all the same (usable_hook).
    for hook in "${HOOKS[@]}"; do
        path="$HOOKS_DIR/$hook"
        [[ -e "$path" || -L "$path" ]] ||
            die "Hook not found: common/hooks/$hook"
        [[ -f "$path" && ! -L "$path" ]] ||
            die "Hook file common/hooks/$hook is not a regular file; restore it."
    done
    for hook in "${HOOKS[@]}"; do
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
        if usable_hook "$path"; then
            printf '%-14s : executable\n' "$hook"
        elif [[ -f "$path" && ! -L "$path" ]]; then
            printf '%-14s : NOT executable\n' "$hook"
            active=0
        elif [[ -e "$path" || -L "$path" ]]; then
            printf '%-14s : NOT a regular file (restore the file)\n' "$hook"
            active=0
        else
            printf '%-14s : MISSING (restore the file)\n' "$hook"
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
    # The hooks pass on what git gives them: no argument to
    # pre-commit, the message file to commit-msg.
    hook-pre-commit)
        (( $# == 1 )) ||
            die "Refusing to commit: hook-pre-commit takes no argument."
        cmd_hook_pre_commit ;;
    hook-commit-msg)
        (( $# == 2 )) ||
            die "Refusing to commit: hook-commit-msg takes one argument, the commit message file."
        cmd_hook_commit_msg "$2" ;;
    upload-list)   cmd_upload_list ;;
    push)          cmd_push ;;
    sync)          cmd_sync ;;
    hooks-install) cmd_hooks_install "${2:-}" ;;
    hooks-status)  cmd_hooks_status ;;
    *)
        echo "Usage: $0 {new-branch|changes|commit <msg>|hook-pre-commit|hook-commit-msg <file>|upload-list|push|sync|hooks-install [1]|hooks-status}" >&2
        exit 1
        ;;
esac
