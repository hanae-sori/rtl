#!/usr/bin/env bash

set -uo pipefail

# ============================================================
# RTL Workspace IP Kind Move Regression Test
# ============================================================
# Usage: make test-ip-private
#
# Runs make ip-private NAME=<ip> (common/scripts/ip_private.sh). It
# moves one IP of the kind ai or import to the kind private: the HDL
# to the private tree that private_root.sh names, the project to
# ip_projects/private/, the drivers to src/fw/private/, and HDL_KIND
# and the IP's own source paths in the project Makefile. Every run
# is in a scratch workspace that this test creates below a temporary
# directory: main checkouts (git init), linked worktrees (git
# worktree add), copies outside git, and a main checkout on a second
# file system when one is found (RTL_TEST_OTHER_FS_DIR, else
# XDG_RUNTIME_DIR). Every file is fake: the HDL, driver and
# document files hold marker strings, so that a row can show that no
# content reaches the output. A failure after the first change is
# injected by a stand-in for mv in PATH, failing git and stat calls and
# another host system by stand-ins for git, stat and uname in the same
# directory (this test only). The real
# workspace is never the workspace of a run; git reads the
# configuration of a home directory inside the temporary directory.
# The lint and sim rows use the Verilator of the real local/env.sh;
# without it those rows are NOT TESTED. The rows that need file modes are NOT
# TESTED as root. Also tested: common/scripts/test_preflight.sh, the
# preflight of the regression suites (CR-3101).
# Compatible with macOS Bash 3.2.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

for tool in git make cksum find awk sed sort cmp diff; do
    command -v "$tool" >/dev/null 2>&1 ||
        { echo "[ERROR] $tool not found."; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_ip_private_test.XXXXXX")" ||
    { echo "[ERROR] Cannot create a temporary directory."; exit 1; }
# OTHER_TMP: the one directory this test makes on a second file system
# (below OTHER_BASE, name prefix OTHER_PREFIX); cleanup removes only
# that directory, after checking its path.
OTHER_TMP=""
OTHER_BASE=""
OTHER_PREFIX="rtl_ip_private_fs."
cleanup() {
    local d
    for d in "$TMP" "$OTHER_TMP"; do
        if [[ "$d" == "$OTHER_TMP" && -n "$d" ]]; then
            case "$d" in
                "$OTHER_BASE/$OTHER_PREFIX"*) ;;
                *) echo "[WARNING] Not removed (unexpected path): $d"; continue ;;
            esac
            case "${d#"$OTHER_BASE/$OTHER_PREFIX"}" in
                */*|"") echo "[WARNING] Not removed (unexpected path): $d"; continue ;;
            esac
        fi
        if [[ -n "$d" && -d "$d" && ! -L "$d" ]]; then
            chmod -R u+rwx "$d" 2>/dev/null
            rm -rf "$d"
        fi
    done
}
trap cleanup EXIT
# make ip-private refuses a workspace inside another git working tree
# or below a .git entry that git cannot use (private_root.sh): stop
# before any row.
"$SCRIPT_DIR/test_preflight.sh" "$TMP" || exit 1

# Verilator from the real machine configuration. Only these two
# values are read; the subshell keeps every other setting out.
VL_ENABLE=0
VL_BIN=""
if [[ -f "$RTL_ROOT/local/env.sh" ]]; then
    VL_CFG="$( (source "$RTL_ROOT/local/env.sh" >/dev/null 2>&1
        printf '%s\n%s\n' "${ENABLE_VERILATOR:-0}" "${RTL_VERILATOR_BIN:-}") )"
    VL_ENABLE="$(printf '%s\n' "$VL_CFG" | sed -n 1p)"
    VL_BIN="$(printf '%s\n' "$VL_CFG" | sed -n 2p)"
fi
HAVE_VL=0
if [[ "$VL_ENABLE" == 1 && -n "$VL_BIN" ]] && command -v "$VL_BIN" >/dev/null 2>&1; then
    HAVE_VL=1
    echo "[INFO] Verilator: $VL_BIN"
else
    echo "[INFO] Verilator not available: the lint and sim rows are NOT TESTED."
fi

# The caller's git and make environment never reaches a run: every
# row sets the variables it tests itself.
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_NAMESPACE \
      GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_OBJECT_DIRECTORY \
      GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM \
      GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_PREFIX \
      GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
unset MAKEFLAGS MAKEOVERRIDES MFLAGS GNUMAKEFLAGS MAKEFILES
unset NAME BOARD PART CATEGORY KIND LOCAL MSG FORCE TO FILE MODULE CLOCK ENC STEP
unset HDL_TOP HDL_FILES HDL_KIND HDL_CATEGORY LINT_DEFINES
unset IPP_FAIL_SRC IPP_FAIL_DST IPP_COPY_SRC IPP_RO_SRC IPP_RODIR_SRC IPP_SIG_SRC IPP_MV_LOG \
      IPP_PARTIAL_SRC IPP_CUT_DST IPP_CUT_PID IPP_ENV_LOG IPP_GIT_WORD IPP_GIT_MODE IPP_GIT_PART IPP_STAT_FAIL \
      IPP_UNAME IPP_MKDIR_DST IPP_COPYRM_SRC IPP_COPYFAIL_SRC IPP_RENFAIL_SRC IPP_SPAWN_SRC IPP_SPAWN_DIR \
      IPP_TERMFAIL_DST IPP_RM_TERM IPP_SORT_TERM
unset POSIXLY_CORRECT
export HOME="$TMP/home"
export XDG_CONFIG_HOME="$HOME/.config"
export GIT_CONFIG_NOSYSTEM=1
mkdir -p "$XDG_CONFIG_HOME"
git config --global user.name "RTL Test"
git config --global user.email "rtl-test@example.invalid"
git config --global init.defaultBranch main
git config --global advice.detachedHead false
git config --global commit.gpgsign false

TMP_P="$(cd "$TMP" && pwd -P)"
OUT="$TMP/out.txt"
PASS=0
FAIL=0
SKIP=0
IS_ROOT=0
if [[ "$(id -u)" == 0 ]]; then IS_ROOT=1; fi

# Every marker string starts with MARK. It is in the content of the
# fake HDL, driver and document files only, never in a name.
MARK="QZXV7"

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

# expect_count <name> <count> <line> <file>: the whole line is in
# <file> exactly <count> times.
expect_count() {
    local n
    n="$(grep -cxF -- "$3" "$4" 2>/dev/null)"
    { echo "line    : $3"; echo "expected: $2 time(s)"; echo "actual  : ${n:-0}"; echo "file:"; sed 's/^/  /' "$4"; } \
        >"$OUT" 2>&1
    if [[ "${n:-0}" == "$2" ]]; then report ok "$1"; else report fail "$1"; fi
}

lines() { printf '%s\n' "$@"; }

# ere <text>: the text as an extended regular expression that matches
# it literally.
ere() { printf '%s' "$1" | sed 's/[]\.*^$+?(){}|[]/\\&/g'; }
# inode <path>: the inode number of the entry itself.
inode() { ls -di "$1" 2>/dev/null | awk '{ print $1 }'; }
# files_in <dir>: the number of entries below <dir> that are not
# directories.
files_in() { (cd "$1" 2>/dev/null && find . ! -type d | wc -l | tr -d ' '); }
# line_no <text> <file>: the number of the first line that starts
# with the text, else 0.
line_no() { awk -v t="$1" 'index($0, t) == 1 { print NR; f = 1; exit } END { if (!f) print 0 }' "$2"; }
# block_after <line> <file>: the lines that start with two blanks
# right after the given whole line.
block_after() { awk -v t="$1" 'f && /^  / { print; next } f { exit } $0 == t { f = 1 }' "$2"; }

# ============================================================
# Workspace State
# ============================================================

# snap <dir> <file prefix>: below <dir> (its .git excluded) every path
# (.n), every link with its target (.l), every file with its checksum
# and size (.c: path, checksum, size), and in a git working tree its
# index entries, HEAD, staged changes (names only), references and
# local configuration (.g).
snap() {
    (cd "$1" && find . -path ./.git -prune -o -print) | LC_ALL=C sort >"$2.n"
    (cd "$1" && find . -path ./.git -prune -o -type l -print | while IFS= read -r l; do
        printf '%s -> %s\n' "$l" "$(readlink "$l")"; done) | LC_ALL=C sort >"$2.l"
    (cd "$1" && find . -path ./.git -prune -o -type f -exec cksum {} +) | awk '{ print $3, $1, $2 }' |
        LC_ALL=C sort >"$2.c"
    if [[ -e "$1/.git" || -L "$1/.git" ]]; then
        { git -C "$1" ls-files -s; git -C "$1" rev-parse HEAD; git -C "$1" diff --cached --name-status
          git -C "$1" for-each-ref; git -C "$1" config --local --list; } >"$2.g" 2>&1
    else
        : >"$2.g"
    fi
}

# same_state <name> <prefix a> <prefix b>: the four parts are equal;
# the differences go to the failure output.
same_state() {
    local name="$1" a="$2" b="$3" x
    : >"$TMP/same_state.txt"
    for x in n l c g; do
        if ! cmp -s "$a.$x" "$b.$x"; then
            echo "differs ($x):" >>"$TMP/same_state.txt"
            diff "$a.$x" "$b.$x" >>"$TMP/same_state.txt"
        fi
    done
    cp "$TMP/same_state.txt" "$OUT"
    if [[ -s "$OUT" ]]; then report fail "$name"; else report ok "$name"; fi
}

# remap <mode> <map file> <state file>: the state lines whose path (the
# first field) is a tree of the map ("old new step" per line) or below
# it. remap: those lines get the new prefix, the others stay; drop:
# those lines are left out; pick: only those lines, with the new
# prefix.
remap() {
    awk -v mode="$1" '
        FILENAME == ARGV[1] { o[++n] = $1; w[n] = $2; next }
        {
            p = $1; hit = 0
            for (i = 1; i <= n; i++)
                if (p == o[i] || index(p, o[i] "/") == 1) { hit = i; break }
            if (mode == "remap") { if (hit) $1 = w[hit] substr(p, length(o[hit]) + 1); print }
            else if (mode == "drop") { if (!hit) print }
            else if (hit) { $1 = w[hit] substr(p, length(o[hit]) + 1); print }
        }' "$2" "$3"
}

# ancestors <map file>: every directory above each new path of the map
# (below the root), as ./a, ./a/b, ...
ancestors() {
    awk '{ n = split($2, s, "/"); q = s[1]; for (i = 2; i < n; i++) { q = q "/" s[i]; print q } }' "$1"
}

# ============================================================
# Runs
# ============================================================

# TMPDIR of every run: it must stay empty.
RUN_TMP="$TMP/run_tmp"
mkdir -p "$RUN_TMP"
# IPP_ENV: VAR=value words added to the environment of the next runs.
IPP_ENV=()

# ipp <workspace> [make arguments...]: make ip-private in <workspace>;
# stdout in $TMP/ipp_out, stderr in $TMP/ipp_err, both in
# $TMP/ipp_all, exit status in IPP_RC.
ipp() {
    local ws="$1"
    shift
    IPP_RC=0
    env TMPDIR="$RUN_TMP" ${IPP_ENV[@]+"${IPP_ENV[@]}"} make -C "$ws" --no-print-directory ip-private "$@" \
        >"$TMP/ipp_out" 2>"$TMP/ipp_err" || IPP_RC=$?
    cat "$TMP/ipp_out" "$TMP/ipp_err" >"$TMP/ipp_all"
}

# ipp_direct <workspace> [arguments...]: its ip_private.sh called
# directly, in the workspace root.
ipp_direct() {
    local ws="$1"
    shift
    IPP_RC=0
    (cd "$ws" && env TMPDIR="$RUN_TMP" ${IPP_ENV[@]+"${IPP_ENV[@]}"} "$ws/common/scripts/ip_private.sh" "$@") \
        >"$TMP/ipp_out" 2>"$TMP/ipp_err" || IPP_RC=$?
    cat "$TMP/ipp_out" "$TMP/ipp_err" >"$TMP/ipp_all"
}

ipp_show() {
    { echo "exit  : $IPP_RC"; echo "stdout:"; cat "$TMP/ipp_out"; echo "stderr:"; cat "$TMP/ipp_err"; } >"$OUT"
}

# check_refused <name> <pattern> [exit status]: the last run was
# refused: exit status not 0 (or the given one), an [ERROR] line that
# matches <pattern> and ends with "nothing was changed.", no marker
# string in the output.
check_refused() {
    ipp_show
    if [[ $IPP_RC -eq 0 ]]; then
        report fail "$1 (unexpected success)"
    elif [[ -n "${3:-}" && $IPP_RC -ne $3 ]]; then
        report fail "$1 (exit $IPP_RC, not $3)"
    elif ! grep -qE -- "^\\[ERROR\\] .*($2).*nothing was changed\\.\$" "$TMP/ipp_all"; then
        report fail "$1 (no [ERROR] line with '$2' that ends with 'nothing was changed.')"
    elif grep -qF -- "$MARK" "$TMP/ipp_all"; then
        report fail "$1 (marker string in the output)"
    else
        report ok "$1"
    fi
}

# STATE_ALSO: a second tree whose state a refusal must keep (the main
# checkout of a linked worktree), or empty.
STATE_ALSO=""

refusal_before() {
    snap "$1" "$TMP/rb1"
    if [[ -n "$STATE_ALSO" ]]; then snap "$STATE_ALSO" "$TMP/rb2"; fi
}
refusal_after() {
    snap "$1" "$TMP/ra1"
    same_state "  nothing changed in the workspace: names, link targets, checksums, index, HEAD (M4)" \
        "$TMP/rb1" "$TMP/ra1"
    if [[ -n "$STATE_ALSO" ]]; then
        snap "$STATE_ALSO" "$TMP/ra2"
        same_state "  nothing changed in the main checkout (M4)" "$TMP/rb2" "$TMP/ra2"
    fi
    expect_eq "  nothing left in the TMPDIR of the run" "" "$(ls -A "$RUN_TMP")"
}

# expect_refused <name> <pattern> <workspace> [make arguments...]:
# make ip-private is refused before any change (M2, M4).
expect_refused() {
    local name="$1" pat="$2" ws="$3"
    shift 3
    refusal_before "$ws"
    ipp "$ws" "$@"
    check_refused "$name" "$pat"
    refusal_after "$ws"
}

# expect_refused_direct <name> <pattern> <workspace> [arguments...]:
# ip_private.sh called directly is refused with exit status 1 before
# any change.
expect_refused_direct() {
    local name="$1" pat="$2" ws="$3"
    shift 3
    refusal_before "$ws"
    ipp_direct "$ws" "$@"
    check_refused "$name" "$pat" 1
    refusal_after "$ws"
}

# A stand-in for mv, first in PATH for the rows that use it: the real
# mv, except that a move whose source ends with IPP_FAIL_SRC, or whose
# destination ends with IPP_FAIL_DST, fails without moving; that a
# move whose source ends with IPP_COPY_SRC copies the tree and removes
# the source (a new inode, as mv does across file systems); and that
# after a move whose source ends with IPP_RO_SRC the Makefile in its
# destination becomes read-only, after one whose source ends with
# IPP_RODIR_SRC its destination directory (step 5 cannot write), and
# after one whose source ends with IPP_SIG_SRC the caller gets TERM.
# A move whose source ends with IPP_PARTIAL_SRC makes its destination
# with one empty file and fails, the source left in place (a copy that
# broke off). Before a move whose destination ends with IPP_MKDIR_DST
# that destination is replaced by an empty directory (mv then puts the
# source into it). After a move whose destination ends with IPP_CUT_DST the
# process IPP_CUT_PID (the reader of the caller's stdout) is ended,
# and the stand-in waits until it has exited. A move whose source ends
# with IPP_COPYRM_SRC copies the tree, removes the first file of the
# source (C order) and fails (a full copy whose removal of the source
# broke off); one whose source ends with IPP_COPYFAIL_SRC copies the
# tree, removes the source and fails; one whose source ends with
# IPP_RENFAIL_SRC renames and then fails; after one whose source ends
# with IPP_SPAWN_SRC the directory IPP_SPAWN_DIR appears (an entry made
# by another process). Before a move whose destination ends with
# IPP_TERMFAIL_DST the caller gets TERM, and the move fails.
# Each call is logged (source -> destination) to IPP_MV_LOG, and the
# POSIXLY_CORRECT and SHELLOPTS it sees to IPP_ENV_LOG.
SHIM="$TMP/shim"
mkdir -p "$SHIM"
REAL_MV="$(command -v mv)"
REAL_RM="$(command -v rm)"
REAL_SORT="$(command -v sort)"
cat >"$SHIM/mv" <<EOF
#!/bin/sh
src=""
dst=""
for a in "\$@"; do src="\$dst"; dst="\$a"; done
if [ -n "\${IPP_MV_LOG:-}" ]; then printf '%s -> %s\n' "\$src" "\$dst" >>"\$IPP_MV_LOG"; fi
if [ -n "\${IPP_ENV_LOG:-}" ]; then
    printf 'POSIXLY_CORRECT=%s SHELLOPTS=%s\n' "\${POSIXLY_CORRECT-unset}" "\${SHELLOPTS-unset}" >>"\$IPP_ENV_LOG"
fi
if [ -n "\${IPP_FAIL_SRC:-}" ]; then
    case "\$src" in *"\$IPP_FAIL_SRC") echo "mv: stand-in failure" >&2; exit 1 ;; esac
fi
if [ -n "\${IPP_PARTIAL_SRC:-}" ]; then
    case "\$src" in *"\$IPP_PARTIAL_SRC")
        mkdir "\$dst" && : >"\$dst/partial.tmp"; echo "mv: stand-in failure after a partial copy" >&2; exit 1 ;;
    esac
fi
if [ -n "\${IPP_FAIL_DST:-}" ]; then
    case "\$dst" in *"\$IPP_FAIL_DST") echo "mv: stand-in failure" >&2; exit 1 ;; esac
fi
if [ -n "\${IPP_COPY_SRC:-}" ]; then
    case "\$src" in *"\$IPP_COPY_SRC") cp -R -p -- "\$src" "\$dst" && rm -rf -- "\$src"; exit \$? ;; esac
fi
if [ -n "\${IPP_MKDIR_DST:-}" ]; then
    case "\$dst" in *"\$IPP_MKDIR_DST") rm -f -- "\$dst" && mkdir -- "\$dst" || exit 1 ;; esac
fi
if [ -n "\${IPP_COPYRM_SRC:-}" ]; then
    case "\$src" in *"\$IPP_COPYRM_SRC")
        cp -R -p -- "\$src" "\$dst" && f="\$(find "\$src" -type f | LC_ALL=C "$REAL_SORT" | head -n 1)" &&
            "$REAL_RM" -f -- "\$f"
        echo "mv: stand-in failure while removing the source" >&2
        exit 1 ;;
    esac
fi
if [ -n "\${IPP_COPYFAIL_SRC:-}" ]; then
    case "\$src" in *"\$IPP_COPYFAIL_SRC")
        cp -R -p -- "\$src" "\$dst" && "$REAL_RM" -rf -- "\$src"
        echo "mv: stand-in failure after a copy" >&2
        exit 1 ;;
    esac
fi
if [ -n "\${IPP_TERMFAIL_DST:-}" ]; then
    case "\$dst" in *"\$IPP_TERMFAIL_DST") kill -TERM "\$PPID"; echo "mv: stand-in failure" >&2; exit 1 ;; esac
fi
"$REAL_MV" "\$@" || exit \$?
if [ -n "\${IPP_RENFAIL_SRC:-}" ]; then
    case "\$src" in *"\$IPP_RENFAIL_SRC") echo "mv: stand-in failure after the rename" >&2; exit 1 ;; esac
fi
if [ -n "\${IPP_SPAWN_SRC:-}" ] && [ -n "\${IPP_SPAWN_DIR:-}" ]; then
    case "\$src" in *"\$IPP_SPAWN_SRC") mkdir -p -- "\$IPP_SPAWN_DIR" ;; esac
fi
if [ -n "\${IPP_RO_SRC:-}" ]; then
    case "\$src" in *"\$IPP_RO_SRC") chmod 444 "\$dst/Makefile" ;; esac
fi
if [ -n "\${IPP_RODIR_SRC:-}" ]; then
    case "\$src" in *"\$IPP_RODIR_SRC") chmod 555 "\$dst" ;; esac
fi
if [ -n "\${IPP_SIG_SRC:-}" ]; then
    case "\$src" in *"\$IPP_SIG_SRC") kill -TERM "\$PPID" ;; esac
fi
if [ -n "\${IPP_CUT_DST:-}" ] && [ -n "\${IPP_CUT_PID:-}" ]; then
    case "\$dst" in *"\$IPP_CUT_DST")
        kill -TERM "\$IPP_CUT_PID" 2>/dev/null
        n=0
        while [ \$n -lt 500 ] && [ -r "/proc/\$IPP_CUT_PID/status" ] &&
            ! grep -q '^State:[[:space:]]*Z' "/proc/\$IPP_CUT_PID/status" 2>/dev/null; do
            sleep 0.01
            n=\$((n + 1))
        done ;;
    esac
fi
exit 0
EOF
chmod +x "$SHIM/mv"
# Stand-ins for git, stat and uname in the same directory: the real
# program, except that git fails (exit 128), or prints the word back
# with exit 0 as a git without that option does (IPP_GIT_MODE=echo),
# when one argument equals IPP_GIT_WORD, and fails when one argument
# holds IPP_GIT_PART; that stat fails when its format holds %i and its
# path ends with IPP_STAT_FAIL; and that uname prints IPP_UNAME.
REAL_GIT="$(command -v git)"
REAL_STAT="$(command -v stat)"
REAL_UNAME="$(command -v uname)"
cat >"$SHIM/git" <<EOF
#!/bin/sh
if [ -n "\${IPP_GIT_WORD:-}" ]; then
    for a in "\$@"; do
        if [ "\$a" = "\$IPP_GIT_WORD" ]; then
            if [ "\${IPP_GIT_MODE:-fail}" = echo ]; then printf '%s\n' "\$a"; exit 0; fi
            echo "git: stand-in failure" >&2
            exit 128
        fi
    done
fi
if [ -n "\${IPP_GIT_PART:-}" ]; then
    for a in "\$@"; do
        case "\$a" in *"\$IPP_GIT_PART"*) echo "git: stand-in failure" >&2; exit 128 ;; esac
    done
fi
exec "$REAL_GIT" "\$@"
EOF
cat >"$SHIM/stat" <<EOF
#!/bin/sh
if [ -n "\${IPP_STAT_FAIL:-}" ]; then
    last=""
    for a in "\$@"; do last="\$a"; done
    case "\$*" in *%i*)
        case "\$last" in *"\$IPP_STAT_FAIL") echo "stat: stand-in failure" >&2; exit 1 ;; esac ;;
    esac
fi
exec "$REAL_STAT" "\$@"
EOF
cat >"$SHIM/uname" <<EOF
#!/bin/sh
if [ -n "\${IPP_UNAME:-}" ]; then printf '%s\n' "\$IPP_UNAME"; exit 0; fi
exec "$REAL_UNAME" "\$@"
EOF
# Stand-ins for rm and sort: the real program, except that rm sends TERM
# to its caller first when IPP_RM_TERM is set and an argument names the
# temporary Makefile (.Makefile.*), and sort does so when IPP_SORT_TERM
# is set (a signal at a fixed point of the stop sequence or of the
# notices).
cat >"$SHIM/rm" <<EOF
#!/bin/sh
if [ -n "\${IPP_RM_TERM:-}" ]; then
    for a in "\$@"; do
        case "\$a" in */.Makefile.*) kill -TERM "\$PPID"; break ;; esac
    done
fi
exec "$REAL_RM" "\$@"
EOF
cat >"$SHIM/sort" <<EOF
#!/bin/sh
if [ -n "\${IPP_SORT_TERM:-}" ]; then kill -TERM "\$PPID"; fi
exec "$REAL_SORT" "\$@"
EOF
chmod +x "$SHIM/git" "$SHIM/stat" "$SHIM/uname" "$SHIM/rm" "$SHIM/sort"

# ============================================================
# Fixtures
# ============================================================

# The base workspace: a copy of the workspace under test (Makefile,
# .gitignore, common/), the src/ skeleton, ip_projects/.gitkeep and a
# local/env.sh with the Verilator settings of this machine.
BASE="$TMP/base"
mkdir -p "$BASE/local"
cp "$RTL_ROOT/Makefile" "$RTL_ROOT/.gitignore" "$BASE/"
cp -R "$RTL_ROOT/common" "$BASE/"
for f in src/hdl/import/.gitkeep src/hdl/ai/.gitkeep src/fw/.gitkeep src/app/.gitkeep src/tb/common/.gitkeep \
    ip_projects/.gitkeep; do
    mkdir -p "$(dirname "$BASE/$f")"
    : >"$BASE/$f"
done
write_env() {
    mkdir -p "$1/local"
    sed -e '/^export ENABLE_VERILATOR=/d' -e '/^export RTL_VERILATOR_BIN=/d' \
        -e 's/@ENABLE_[A-Z_]*@/0/' -e 's/@[A-Z_]*@//' \
        "$RTL_ROOT/common/templates/env.sh.example" >"$1/local/env.sh"
    printf 'export ENABLE_VERILATOR=%s\nexport RTL_VERILATOR_BIN=%q\n' "$HAVE_VL" "$VL_BIN" >>"$1/local/env.sh"
}
write_env "$BASE"

# new_ws <dir>: a copy of the base workspace (outside git).
new_ws() { cp -R "$BASE" "$1"; }

# tg: git without hooks, for the fixture commits.
tg() { git -c core.hooksPath=/dev/null "$@"; }

# new_repo <dir> [branch]: <dir> becomes a main checkout with one
# commit of everything it holds on main, then switches to <branch>
# (default develop/develop_20260101; main stays on main).
new_repo() {
    local b="${2:-develop/develop_20260101}"
    tg init -q "$1" && tg -C "$1" add -A && tg -C "$1" commit -q -m "chore: scratch workspace" &&
        { [[ "$b" == main ]] || tg -C "$1" checkout -q -b "$b"; }
}

# commit_all <dir> <message>: commit everything that git add -A takes.
commit_all() { tg -C "$1" add -A && tg -C "$1" commit -q -m "$2"; }

# fake_sv <file> <module>: a small module; its first line holds a
# marker.
fake_sv() {
    cat >"$1" <<EOF
// ${MARK}V $2 fixture text
\`default_nettype none
module $2 (
    input  wire logic       clk,
    input  wire logic [3:0] d_i,
    output logic      [3:0] q_o
);
    always_ff @(posedge clk) q_o <= d_i;
endmodule
\`default_nettype wire
EOF
}

# fake_v <v_src tree> <ip>: the fake files of a v_src tree (the
# directories of make ip: <tree>/include/.gitkeep).
fake_v() {
    mkdir -p "$1/include" "$1/sub" && : >"$1/include/.gitkeep" && fake_sv "$1/$2.sv" "$2" &&
        fake_sv "$1/sub/${2}_sub.sv" "${2}_sub" && printf '// %sI %s header\n' "$MARK" "$2" >"$1/include/${2}_defs.svh"
}

# add_ip <workspace> <kind> <category> <ip> [langs] [drivers]: make ip,
# then fake files. langs: both (default), v, vhd, keep (the empty
# directories of make ip with their .gitkeep), none (no HDL
# directory); drivers: fw (default) or nofw (no src/fw directory).
# With a v_src tree the project Makefile gets HDL_TOP and HDL_FILES
# of the IP's own file; docs/SPEC.md gets a line that names the former
# HDL place (not with keep).
add_ip() {
    local ws="$1" k="$2" c="$3" n="$4" langs="${5:-both}" fw="${6:-fw}"
    local v="$ws/src/hdl/$k/v_src/$c/$n" h="$ws/src/hdl/$k/vhd_src/$c/$n"
    local p="$ws/ip_projects/$k/$c/$n" f="$ws/src/fw/$k/$c/$n"
    make -C "$ws" --no-print-directory ip NAME="$n" CATEGORY="$c" KIND="$k" >"$TMP/add_ip.txt" 2>&1 ||
        { cat "$TMP/add_ip.txt"; return 1; }
    case "$langs" in
        both|v) fake_v "$v" "$n" || return 1 ;;
    esac
    case "$langs" in
        both|vhd)
            printf -- '-- %sH %s fixture text\nentity %s_ctrl is\nend entity;\n' "$MARK" "$n" "$n" \
                >"$h/${n}_ctrl.vhd" || return 1 ;;
    esac
    case "$langs" in
        v) rm -rf "$h" ;;
        vhd) rm -rf "$v" ;;
        none) rm -rf "$v" "$h" ;;
    esac
    if [[ "$fw" == fw ]]; then
        printf '/* %sF %s registers */\n' "$MARK" "$n" >"$f/common/${n}_regs.h" &&
        printf '/* %sF %s driver */\n' "$MARK" "$n" >"$f/standalone/${n}.c" || return 1
    else
        rm -rf "$f"
    fi
    if [[ "$langs" != keep ]]; then
        printf 'Sources: src/hdl/%s/v_src/%s/%s/%s.sv (%sD)\n' "$k" "$c" "$n" "$n" "$MARK" >>"$p/docs/SPEC.md"
    fi
    case "$langs" in
        both|v)
            awk -v k="$k" -v c="$c" -v n="$n" '
                /^include / {
                    print "HDL_TOP   := " n
                    print "HDL_FILES  = $(RTL_SRC_DIR)/hdl/" k "/v_src/" c "/" n "/" n ".sv"
                }
                { print }' "$p/Makefile" >"$TMP/add_ip.mk" && cat "$TMP/add_ip.mk" >"$p/Makefile" ;;
    esac
}

# add_tb <project dir> <ip>: a testbench of the fake module in the
# project's src/tb/ (it prints SIM_RESULT: PASS when the flop works),
# with SIM_TOP and SIM_FILES in the project Makefile.
add_tb() {
    cat >"$1/src/tb/tb_$2.sv" <<EOF
module tb_$2;
    logic       clk = 1'b0;
    logic [3:0] d   = 4'h5;
    logic [3:0] q;
    $2 u_dut (.clk(clk), .d_i(d), .q_o(q));
    always #5 clk = ~clk;
    initial begin
        @(posedge clk);
        @(posedge clk);
        #1;
        if (q == 4'h5) \$display("SIM_RESULT: PASS");
        else           \$display("SIM_RESULT: FAIL");
        \$finish;
    end
endmodule
EOF
    awk -v n="$2" '/^include / { print "SIM_TOP   := tb_" n; print "SIM_FILES  = src/tb/tb_" n ".sv" } { print }' \
        "$1/Makefile" >"$TMP/add_tb.mk" && cat "$TMP/add_tb.mk" >"$1/Makefile"
}

# fresh <name>: W becomes a new copy of the template main checkout
# F_MAIN, $TMP/<name>; the copy of the previous fresh call is removed.
FRESH_LAST=""
fresh() {
    if [[ -n "$FRESH_LAST" && -d "$FRESH_LAST" ]]; then
        chmod -R u+rwx "$FRESH_LAST" 2>/dev/null
        rm -rf "$FRESH_LAST"
    fi
    W="$TMP/$1"
    cp -R "$F_MAIN" "$W"
    FRESH_LAST="$W"
}

# IP trees, relative to a workspace root: map_lines <kind> <category>
# <ip>: "old new step" per tree (steps 1 to 4 of M3).
map_lines() {
    lines "./src/hdl/$1/v_src/$2/$3 ./src/hdl/private/v_src/$2/$3 1" \
        "./src/hdl/$1/vhd_src/$2/$3 ./src/hdl/private/vhd_src/$2/$3 2" \
        "./ip_projects/$1/$2/$3 ./ip_projects/private/$2/$3 3" \
        "./src/fw/$1/$2/$3 ./src/fw/private/$2/$3 4"
}

# move_before <workspace> <hdl root> <kind> <category> <ip>: the state
# of both trees before a move (the HDL root is the workspace, or the
# main checkout of a linked worktree), the trees that exist, their
# inodes and file counts, the number of Makefile lines that name the
# IP's own HDL paths, and the tracked files.
move_before() {
    MV_WS="$1"; MV_HR="$2"; MV_K="$3"; MV_C="$4"; MV_N="$5"
    snap "$MV_WS" "$TMP/mb_ws"
    if [[ "$MV_HR" != "$MV_WS" ]]; then snap "$MV_HR" "$TMP/mb_hr"; fi
    map_lines "$MV_K" "$MV_C" "$MV_N" >"$TMP/mv_all_steps"
    awk 'FILENAME == ARGV[1] { have[$1] = 1; next } ($1 in have)' "$TMP/mb_ws.n" "$TMP/mv_all_steps" >"$TMP/mv_exist"
    MV_INODES=()
    MV_COUNT=()
    local o w s
    while read -r o w s; do
        MV_INODES[$s]="$(inode "$MV_WS/$o")"
        MV_COUNT[$s]="$(files_in "$MV_WS/$o")"
    done <"$TMP/mv_exist"
    MV_PATHS="$(grep -c -e "hdl/$MV_K/v_src/$MV_C/$MV_N/" -e "hdl/$MV_K/vhd_src/$MV_C/$MV_N/" \
        "$MV_WS/ip_projects/$MV_K/$MV_C/$MV_N/Makefile" 2>/dev/null)"
    if [[ -e "$MV_WS/.git" ]]; then git -C "$MV_WS" ls-files >"$TMP/mv_tracked"; else : >"$TMP/mv_tracked"; fi
    MV_PARENTS_ALSO=""
    MV_COPIED=""
}

# move_check <label> <done steps>: after move_before and a run, the
# trees of the done steps (of 1 to 4, among those that exist) are at
# their new place with every name and checksum, the others at their
# former place; nothing else was created, changed or removed (the
# missing parents of a new place, and of the destination of the step
# in MV_PARENTS_ALSO, excepted); the index and HEAD are unchanged;
# each moved tree kept its inode (renamed, not copied; the tree of the
# step in MV_COPIED got a new one instead); the project
# Makefile is unchanged unless step 5 is done (its edit has its own
# rows); nothing is left in the TMPDIR of the run; no marker string
# in the output.
move_check() {
    local label="$1" done=" $2 " x o w s now was
    awk -v d="$done" 'index(d, " " $3 " ")' "$TMP/mv_exist" >"$TMP/mv_done"
    awk -v d=" $MV_PARENTS_ALSO " 'index(d, " " $3 " ")' "$TMP/mv_all_steps" >"$TMP/mv_parents"
    grep -E ' [12]$' "$TMP/mv_done" >"$TMP/mv_hdl"
    grep -E ' [34]$' "$TMP/mv_done" >"$TMP/mv_ws"
    if [[ "$MV_HR" == "$MV_WS" ]]; then
        for x in n l c; do remap remap "$TMP/mv_done" "$TMP/mb_ws.$x" >"$TMP/me_ws.$x"; done
        { ancestors "$TMP/mv_done"; ancestors "$TMP/mv_parents"; } >>"$TMP/me_ws.n"
    else
        for x in n l c; do
            remap drop "$TMP/mv_hdl" "$TMP/mb_ws.$x" >"$TMP/me_tmp"
            remap remap "$TMP/mv_ws" "$TMP/me_tmp" >"$TMP/me_ws.$x"
            { cat "$TMP/mb_hr.$x"; remap pick "$TMP/mv_hdl" "$TMP/mb_ws.$x"; } >"$TMP/me_hr.$x"
        done
        { ancestors "$TMP/mv_ws"; grep -E ' [34]$' "$TMP/mv_parents" | ancestors /dev/stdin; } >>"$TMP/me_ws.n"
        { ancestors "$TMP/mv_hdl"; grep -E ' [12]$' "$TMP/mv_parents" | ancestors /dev/stdin; } >>"$TMP/me_hr.n"
        LC_ALL=C sort -u -o "$TMP/me_hr.n" "$TMP/me_hr.n"
        for x in l c; do LC_ALL=C sort -o "$TMP/me_hr.$x" "$TMP/me_hr.$x"; done
        cp "$TMP/mb_hr.g" "$TMP/me_hr.g"
    fi
    LC_ALL=C sort -u -o "$TMP/me_ws.n" "$TMP/me_ws.n"
    for x in l c; do LC_ALL=C sort -o "$TMP/me_ws.$x" "$TMP/me_ws.$x"; done
    cp "$TMP/mb_ws.g" "$TMP/me_ws.g"
    snap "$MV_WS" "$TMP/ma_ws"
    if [[ "$done" == *" 5 "* ]]; then
        for x in me_ws ma_ws; do
            awk -v m="./ip_projects/private/$MV_C/$MV_N/Makefile" '$1 != m' "$TMP/$x.c" >"$TMP/me_tmp" &&
                cp "$TMP/me_tmp" "$TMP/$x.c"
        done
    fi
    same_state "  $label: the trees of the done steps are at the new place as a whole, the others at the former place; nothing else changed in the workspace; index and HEAD unchanged (M3, M5, M6)" \
        "$TMP/me_ws" "$TMP/ma_ws"
    if [[ "$MV_HR" != "$MV_WS" ]]; then
        snap "$MV_HR" "$TMP/ma_hr"
        same_state "  $label: the moved HDL trees are below the main checkout's private tree, nothing else changed there (M3, M8)" \
            "$TMP/me_hr" "$TMP/ma_hr"
        expect_eq "  $label: nothing below the worktree's own src/hdl/private/ (M8)" "" \
            "$( (cd "$MV_WS" && find src/hdl/private -mindepth 1 2>/dev/null) )"
    fi
    now=""
    was=""
    while read -r o w s; do
        if [[ $s -le 2 ]]; then x="$(inode "$MV_HR/$w")"; else x="$(inode "$MV_WS/$w")"; fi
        if [[ "$s" == "$MV_COPIED" ]]; then
            if [[ "$x" != "${MV_INODES[$s]}" ]]; then x=new; fi
            now="$now $x"
            was="$was new"
        else
            now="$now $x"
            was="$was ${MV_INODES[$s]}"
        fi
    done <"$TMP/mv_done"
    expect_eq "  $label: each moved tree kept its inode: renamed, not copied (M5)" "$was" "$now"
    expect_eq "  $label: nothing left in the TMPDIR of the run" "" "$(ls -A "$RUN_TMP")"
    expect_eq "  $label: no marker string in the output (M5)" "" "$(grep -F -- "$MARK" "$TMP/ipp_all")"
}

# expect_moved <label>: the run after move_before succeeded (exit 0)
# and every existing tree moved (move_check with every step).
expect_moved() {
    ipp_show
    if [[ $IPP_RC -eq 0 ]]; then report ok "$1: exit 0"; else report fail "$1: exit 0"; fi
    cp "$TMP/ipp_out" "$TMP/moved_out"
    move_check "$1" "1 2 3 4 5"
}

# Expected step lines (M6, M7) of the IP of move_before.
st_src() {
    case "$1" in
        1) echo "src/hdl/$MV_K/v_src/$MV_C/$MV_N" ;;
        2) echo "src/hdl/$MV_K/vhd_src/$MV_C/$MV_N" ;;
        3) echo "ip_projects/$MV_K/$MV_C/$MV_N" ;;
        4) echo "src/fw/$MV_K/$MV_C/$MV_N" ;;
    esac
}
st_dst() {
    case "$1" in
        1) echo "src/hdl/private/v_src/$MV_C/$MV_N" ;;
        2) echo "src/hdl/private/vhd_src/$MV_C/$MV_N" ;;
        3) echo "ip_projects/private/$MV_C/$MV_N" ;;
        4) echo "src/fw/private/$MV_C/$MV_N" ;;
    esac
}
# st <step> <done|none|failed|not> [old|new]: the expected line; for
# step 5 the place of the Makefile (default: old).
st() {
    local mk="ip_projects/$MV_K/$MV_C/$MV_N/Makefile"
    if [[ "${3:-}" == new ]]; then mk="ip_projects/private/$MV_C/$MV_N/Makefile"; fi
    if [[ $1 -lt 5 ]]; then
        case "$2" in
            done) echo "[INFO] Step $1 done: $(st_src "$1")/ -> $(st_dst "$1")/ (${MV_COUNT[$1]} files)" ;;
            none) echo "[INFO] Step $1 nothing to move: $(st_src "$1")/" ;;
            failed) echo "[ERROR] Step $1 failed: $(st_src "$1")/ -> $(st_dst "$1")/" ;;
            not) echo "[INFO] Step $1 not done: $(st_src "$1")/ -> $(st_dst "$1")/" ;;
        esac
    else
        case "$2" in
            done) echo "[INFO] Step 5 done: $mk: HDL_KIND := private, $MV_PATHS other line(s) changed" ;;
            failed) echo "[ERROR] Step 5 failed: $mk (HDL_KIND := private and the source paths): the Makefile is unchanged" ;;
            not) echo "[INFO] Step 5 not done: $mk (HDL_KIND := private and the source paths)" ;;
        esac
    fi
}
# step_lines: the step lines of the last run.
step_lines() { grep -E '^\[(INFO|ERROR)\] Step [1-5] (done|nothing to move|failed|not done):' "$TMP/ipp_out"; }

# commit_expect <tracked files before> <kind> <category> <ip>: the
# name-status lines (no renames) of the commit of the move: D for
# each file that was tracked below the four trees, A for each of those
# below the project and the drivers, at the new place.
commit_expect() {
    awk -v k="$2" -v c="$3" -v n="$4" '
        BEGIN {
            t[1] = "src/hdl/" k "/v_src/" c "/" n "/"; t[2] = "src/hdl/" k "/vhd_src/" c "/" n "/"
            t[3] = "ip_projects/" k "/" c "/" n "/"; t[4] = "src/fw/" k "/" c "/" n "/"
            w[3] = "ip_projects/private/" c "/" n "/"; w[4] = "src/fw/private/" c "/" n "/"
        }
        {
            for (i = 1; i <= 4; i++)
                if (index($0, t[i]) == 1) {
                    print "D\t" $0
                    if (i >= 3) print "A\t" w[i] substr($0, length(t[i]) + 1)
                }
        }' "$1" | LC_ALL=C sort
}
# commit_names <dir>: the name-status lines of its HEAD commit.
commit_names() { git -C "$1" show --no-renames --name-status --format= HEAD | grep -v '^$' | LC_ALL=C sort; }

# Notices of a successful run (M7).
L_YES="[INFO] HDL committed before: yes (a file below a former HDL place is tracked, or a commit of this clone touched these places)."
L_NO="[INFO] HDL committed before: no (no file below the former HDL places is tracked, and no commit reachable from the refs and reflogs of this clone touched these two places; deleted branches whose reflog is gone, earlier places of the IP and other clones are not checked)."
L_SHALLOW="[INFO] HDL committed before: cannot tell (shallow clone): no file below the former HDL places is tracked, and the history of this clone is incomplete."
L_NOGIT="[INFO] HDL committed before: not a git repository (no history to check)."
L_PUSHED="[INFO] Whether it was pushed cannot be told by this target."
L_HIST="[WARNING] History: the versions committed below the former HDL places stay in the history of the repository, and on the remote once pushed; make ip-private removes nothing from the history."
# The protection notice (K8), before the first change and at the end
# (SR-8001, SR-8004, SR-8009).
L_PROT="[WARNING] Protected from now on, also before the commit: the former HDL places hold hand-written code in every content output of git (git diff, git status -v, git add -p, git stash show -p, editor diffs, the commit that removes them and every earlier commit):"
L_SHOW="[WARNING] Show them with names and counts only (--stat, --name-status, or exclude pathspecs)."
L_RESTORE="[WARNING] Until the commit of the move, git restore, git checkout or an editor's discard of a former place puts the tracked version back at that uploaded place."
l_other() { echo "[WARNING] The former HDL places also exist in $1: that copy is protected from now on as well. When that tree takes the commit of the move, git removes there the files that the commit deletes, unless that tree changed them; every other file there (files git does not track there, and files changed or added by commits made there) stays until it is removed by hand. Until then a commit made in that tree records its changes there (also changes staged there)."; }
# A registered working tree that cannot be entered (SR-8103); in the
# protection notice, so before the first change and at the end.
l_unchecked() { echo "[WARNING] A working tree could not be checked: $1 cannot be entered (moved, removed or not reachable), so it is not known whether it holds a former HDL place."; }
N_UNCHECKED=2
l_lochist() { echo "[WARNING] A local history kept outside the repository, if one is used for '$1', still holds its earlier versions: its diff and log output are protected the same way."; }
# l_upfirst <ip> <project files> [<driver files>]: the upload warning
# of an imported IP that is not in the import list, before the first
# change, with drivers or without (SR-8006, CR-8107).
l_upfirst() {
    if [[ $# -ge 3 ]]; then
        echo "[WARNING] Upload: '$1' is not in the import list common/scripts/upload_imports.conf: from steps 3 and 4 on, its IP project ($2 files, generated outputs included) and its drivers ($3 files, generated outputs included) lie below the kind private and are uploaded with the next make git-commit. They may hold third-party code and licence text: check them by name before that commit."
    else
        echo "[WARNING] Upload: '$1' is not in the import list common/scripts/upload_imports.conf: from step 3 on, its IP project ($2 files, generated outputs included) lies below the kind private and is uploaded with the next make git-commit. They may hold third-party code and licence text: check them by name before that commit."
    fi
}
# After a stop: the consequence of each finished step (SR-8001).
l_after_hdl() { echo "[WARNING] After step $1: $2/ is protected now: git content output must not show it (names and counts only)."; }
l_after_up() { echo "[WARNING] After step $1: $2/ is below the kind private now: the next make git-commit uploads it ('$3' is not in the import list)."; }
# After a stop (SR-8101, SR-8110, SR-8201): a failed step whose source
# and destination both exist; a failed step whose destination appeared
# before its mv ran; an HDL tree of an uploaded kind that did not move.
l_both() { echo "[WARNING] Step $1 failed while both $2/ and $3/ exist: mv may have stopped while copying or while removing the source; compare their file lists by name (never the content) before either is removed, and never remove a name that exists at one place only."; }
l_appeared() { echo "[WARNING] Step $1 failed before its mv ran: $3/ appeared after the checks; this run neither made that entry nor moved $2/ (the entry is not a copy of it made by this run): remove neither place, and check the entry by name, without opening the files."; }
l_still() { echo "[WARNING] $2/ is still at the uploaded place (step $1 not done): the next make git-commit records its changes there; finish the move by hand before any commit."; }
L_GEN_OLD="[WARNING] Generated outputs of the project were built from the former code and may quote it: remove them without opening them:"
# The tool summaries of the moved project (SR-8109).
L_SUMS="[INFO] To do: regenerate the summaries of the moved project with make lint and make sim; do not edit them by hand:"
# Notices after the move cannot be written (SR-8106); on stderr.
L_CUT="[ERROR] make ip-private: the move is complete, but its notices were cut off (an error or an interrupt after step 5)."
L_GEN="[WARNING] Generated outputs of the moved project were built from the former code and may quote it: remove them without opening them:"
L_DEVONLY="[WARNING] Only the device was compared: this host has no /proc/self/mountinfo, so a second mount of the same file system is not seen before the move (the inode check after each move stops the run then)."
l_moving() { echo "[INFO] Moving '$3' from the kind $1 to the kind private (category $2)."; }
l_up_hdl() { echo "[INFO] Upload: the HDL of '$1' is not uploaded from now on (src/hdl/private/ never is)."; }
l_up_proj() { echo "[INFO] Upload: the IP project and the drivers are uploaded with the repository from now on (kind private): $1."; }
l_listed() { echo "[INFO] '$1' is still in the import list common/scripts/upload_imports.conf (it has no effect on a private IP): removing it is a separate, approved change (then make git-upload-list)."; }
l_unlisted() { echo "[WARNING] Upload: '$1' is not in the import list common/scripts/upload_imports.conf: its IP project and drivers were not uploaded so far and are uploaded with the next make git-commit."; }
l_todo() { echo "[INFO] To do: update the files of the moved project that still name hdl/$1/ (file lists, documents):"; }
l_clean() { echo "[INFO] No file of the moved project names hdl/$1/ any more."; }
l_build() { echo "[INFO] To do: remove ip_projects/private/$1/$2/vivado/build/ and regenerate it (make vivado-project): it was made with the former paths."; }
l_next() { echo "[INFO] Next: make check-hdl-tree, make lint in ip_projects/private/$1/$2/, make git-commit MSG=\"...\" (it records the deletions and additions)."; }
l_next_wt() { echo "[INFO] Next: make check-hdl-tree (here, and in the main checkout for src/hdl/private/), make lint in ip_projects/private/$1/$2/, make git-commit MSG=\"...\" (it records the deletions and additions)."; }
l_next_nogit() { echo "[INFO] Next: make check-hdl-tree, make lint in ip_projects/private/$1/$2/."; }

# check_tree <label> <dir>: make check-hdl-tree there lists nothing.
check_tree() {
    local rc=0
    make -C "$2" --no-print-directory check-hdl-tree >"$TMP/tree_out" 2>&1 || rc=$?
    expect_eq "$1" "0|[INFO] HDL tree: 0 misplaced file(s)." "$rc|$(cat "$TMP/tree_out")"
}

# The template main checkout F_MAIN (branch develop/develop_20260101,
# everything committed): the ai IP spi_master (both languages, with
# drivers) and the ai IP uart_lite (category bus).
F_MAIN="$TMP/f_main"
expect_ok "fixture: template main checkout with the ai IPs spi_master and uart_lite, committed" \
    eval 'new_ws "$F_MAIN" && add_ip "$F_MAIN" ai peripheral spi_master && add_ip "$F_MAIN" ai bus uart_lite &&
        new_repo "$F_MAIN"'
expect_eq "fixture: the ai HDL, the project and the drivers of spi_master are tracked" "yes yes yes" \
    "$(for p in src/hdl/ai/v_src/peripheral/spi_master ip_projects/ai/peripheral/spi_master \
        src/fw/ai/peripheral/spi_master; do
        if [[ -n "$(git -C "$F_MAIN" ls-files -- "$p")" ]]; then echo yes; else echo no; fi; done | tr '\n' ' ' |
        sed 's/ $//')"
case "$(cd "$F_MAIN" && pwd -P)" in
    "$TMP_P"/*) ;;
    *) echo "[FAIL] fixture guard: the template main checkout is not below the temporary directory; stopped"; exit 1 ;;
esac
MK_REL="ip_projects/ai/peripheral/spi_master/Makefile"

# ============================================================
# Interface (M1, A3)
# ============================================================

make -C "$BASE" --no-print-directory help >"$TMP/help.txt" 2>&1
expect_count "make help lists make ip-private NAME=<name> (M1)" 1 " make ip-private NAME=<name>" "$TMP/help.txt"
expect_eq "make help lists make test-ip-private (M1)" 1 "$(grep -cE '^ make test-ip-private +: ' "$TMP/help.txt")"

fresh i_env
refusal_before "$W"
IPP_ENV=(NAME=spi_master)
ipp "$W"
IPP_ENV=()
ipp_show
if [[ $IPP_RC -ne 0 ]] &&
    grep -qF 'NAME comes from the environment: make ip-private takes NAME from its command line only' "$TMP/ipp_all"
then
    report ok "NAME from the environment is refused (M1, K1)"
else
    report fail "NAME from the environment is refused (M1, K1)"
fi
refusal_after "$W"
fresh i_none
expect_refused "no NAME is refused (M1, M2)" 'NAME is required: make ip-private NAME=<name>' "$W"
fresh i_args
expect_refused_direct "ip_private.sh without an argument is refused (M1)" 'Usage: make ip-private NAME=<name>' "$W"
expect_refused_direct "ip_private.sh with two arguments is refused (M1)" 'Usage: make ip-private NAME=<name>' "$W" \
    spi_master private
expect_refused_direct "ip_private.sh called directly, a name without a project: exit 1 (M1, M2)" \
    "No IP project 'spi_slave' below ip_projects/ai/ or ip_projects/import/" "$W" spi_slave

# ============================================================
# Names (M2, C9)
# ============================================================
# Each row in a fresh copy of the template: the name is refused
# before anything is looked up or changed.

i=0
for n in '/' '.' '..' 'a b' 'a/b' 'spi_master/..' '*' '-x' '1spi' 'spi-master'; do
    i=$((i + 1))
    fresh "n_bad$i"
    expect_refused "NAME='$n' is refused, a name make ip refuses (M2)" \
        "$(ere "Invalid IP name: '$n' (a letter, then letters, digits and _, as for make ip)")" "$W" "NAME=$n"
done
fresh n_empty
expect_refused "NAME= (empty) is refused (M2)" 'NAME is required' "$W" NAME=
# White space around a name: make strips it on its command line, so
# these go to the script directly.
i=0
for n in ' spi_master' 'spi_master ' $'spi\tmaster'; do
    i=$((i + 1))
    fresh "n_ws$i"
    expect_refused_direct "a name with white space (case $i) is refused (M2)" \
        "$(ere "Invalid IP name: '$n' (a letter, then letters, digits and _, as for make ip)")" "$W" "$n"
done
# A name that ends with a newline: the message spans two lines.
fresh n_nl
refusal_before "$W"
ipp_direct "$W" $'spi_master\n'
ipp_show
if [[ $IPP_RC -eq 1 ]] && [[ "$(sed -n 1p "$TMP/ipp_out")" == "[ERROR] Invalid IP name: 'spi_master" ]] &&
    grep -qxF "' (a letter, then letters, digits and _, as for make ip); nothing was changed." "$TMP/ipp_out"; then
    report ok "a name that ends with a newline is refused (M2)"
else
    report fail "a name that ends with a newline is refused (M2)"
fi
refusal_after "$W"
# C9: common names a place (the shared project of a category), also
# when such a project exists; rtl_common is reserved; any letter case.
fresh n_common
expect_ok "fixture: the shared project ip_projects/ai/peripheral/common/ (make ip NAME=common)" \
    make -C "$W" --no-print-directory ip NAME=common CATEGORY=peripheral KIND=ai
expect_refused "NAME=common is refused: a place, not one IP, also beside a shared project of that name (C9)" \
    "$(ere "Reserved IP name: 'common' names the shared project of a category (a place, not one IP): make ip-private does not move it")" \
    "$W" NAME=common
for n in Common COMMON rtl_common RTL_Common; do
    fresh "n_$n"
    expect_refused "NAME=$n is refused: reserved in any letter case (C9)" \
        "$(ere "Reserved IP name: '$n' (common and rtl_common, in any letter case, are not IP names)")" "$W" "NAME=$n"
done

# ============================================================
# Places (M2)
# ============================================================

fresh p_priv_other_cat
mkdir -p "$W/ip_projects/private/cpu/spi_master"
expect_refused "already private (another category) is refused (M2)" \
    "'spi_master' is private already: ip_projects/private/cpu/spi_master/ exists" "$W" NAME=spi_master
fresh p_priv_file
mkdir -p "$W/ip_projects/private/peripheral"
: >"$W/ip_projects/private/peripheral/spi_master"
expect_refused "a file of that name in ip_projects/private/<category>/ is refused (M2, M4)" \
    "'spi_master' is private already: ip_projects/private/peripheral/spi_master/ exists" "$W" NAME=spi_master
fresh p_priv_link
mkdir -p "$W/ip_projects/private/peripheral"
ln -s "$TMP/p_missing" "$W/ip_projects/private/peripheral/spi_master"
expect_refused "a dangling link of that name in ip_projects/private/<category>/ is refused (M2, M4)" \
    "'spi_master' is private already: ip_projects/private/peripheral/spi_master/ exists" "$W" NAME=spi_master
fresh p_none
expect_refused "no project of that name is refused (M2)" \
    "No IP project 'spi_slave' below ip_projects/ai/ or ip_projects/import/" "$W" NAME=spi_slave
fresh p_two_kinds
mkdir -p "$W/ip_projects/import/peripheral/spi_master"
expect_refused "a project of that name below ai/ and import/ is refused (M2)" \
    "$(ere "'spi_master' exists at more than one place below ip_projects/ (an IP name is used once)")" \
    "$W" NAME=spi_master
expect_eq "  the refusal names both places by path (M2)" \
    "$(lines "  ip_projects/ai/peripheral/spi_master/" "  ip_projects/import/peripheral/spi_master/")" \
    "$(grep -E '^  ip_projects/' "$TMP/ipp_out")"
fresh p_two_cats
mkdir -p "$W/ip_projects/ai/cpu/spi_master"
expect_refused "a project of that name in two categories is refused (M2)" \
    "'spi_master' exists at more than one place below ip_projects/" "$W" NAME=spi_master
fresh p_flat_also
mkdir -p "$W/ip_projects/spi_master"
expect_refused "a project at the former flat place ip_projects/<ip>/ beside the ai one is refused (M2)" \
    "A project 'spi_master' lies at the former flat place ip_projects/spi_master/" "$W" NAME=spi_master
W="$TMP/p_flat_only"
new_ws "$W"
mkdir -p "$W/ip_projects/spi_flat"
: >"$W/ip_projects/spi_flat/Makefile"
expect_refused "a project at the former flat place only is refused (M2)" \
    "A project 'spi_flat' lies at the former flat place ip_projects/spi_flat/" "$W" NAME=spi_flat
# A kind in another letter case only where the file system tells the
# cases apart.
: >"$TMP/case_probe"
TOPS="foo"
if [[ ! -e "$TMP/CASE_PROBE" ]]; then TOPS="foo AI Ai"; fi
for top in $TOPS; do
    fresh "p_kind_$top"
    mkdir -p "$W/ip_projects/$top/peripheral"
    mv "$W/ip_projects/ai/peripheral/spi_master" "$W/ip_projects/$top/peripheral/spi_master"
    expect_refused "a project below ip_projects/$top/ (not a kind) is refused (M2)" \
        "$(ere "The project ip_projects/$top/peripheral/spi_master/ lies below a first level that is not a kind")" \
        "$W" NAME=spi_master
done
# A NAME in another letter case than the IP's directories: on a file
# system that ignores letter case every lookup finds them, and only the
# names on disk tell (CR-8001); elsewhere there is no such project.
fresh p_name_case
if [[ -e "$TMP/CASE_PROBE" ]]; then
    expect_refused "NAME=SPI_Master for spi_master on a file system that ignores letter case: refused (M2, CR-8001)" \
        "$(ere "Letter case: no entry of src/hdl/ai/v_src/peripheral/ is named exactly 'SPI_Master' (the file system ignores letter case): give NAME as it is written there")" \
        "$W" NAME=SPI_Master
else
    not_tested "NAME in another letter case than the IP's directories, on a file system that ignores letter case (CR-8001)" \
        "the file system of the temporary directory tells letter cases apart"
    expect_refused "NAME=SPI_Master for spi_master, letter cases told apart: no such project (M2, CR-8001)" \
        "No IP project 'SPI_Master' below ip_projects/ai/ or ip_projects/import/" "$W" NAME=SPI_Master
fi
fresh p_cat
mkdir -p "$W/ip_projects/ai/dsp"
mv "$W/ip_projects/ai/peripheral/spi_master" "$W/ip_projects/ai/dsp/spi_master"
expect_refused "a project below a category that is not in the list is refused (M2, K4)" \
    "The project ip_projects/ai/dsp/spi_master/ lies below a category that is not in common/scripts/hdl_categories\\.conf" \
    "$W" NAME=spi_master
fresh p_catlist
echo "Bad-Name" >>"$W/common/scripts/hdl_categories.conf"
expect_refused "a category list that hdl_categories.sh refuses stops the target (M2)" \
    "$(ere "The category list is refused (see above): common/scripts/hdl_categories.conf")" "$W" NAME=spi_master
# HDL or drivers of the same name at another place of the former kinds
# (another category or kind) would stay uploaded: refused, names only
# (CR-8009).
P_ELSE="$(ere "HDL or drivers named 'spi_master' lie at another place than those of its project (another category or kind), where make ip-private would leave them uploaded")"
else_case() {
    local tag="$1" rel="$2" what="$3"
    fresh "p_else_$tag"
    mkdir -p "$(dirname "$W/$rel")"
    case "$what" in
        dir) mkdir "$W/$rel" && printf '// %sV elsewhere\n' "$MARK" >"$W/$rel/x.sv" ;;
        file) printf '%s\n' "$MARK" >"$W/$rel" ;;
        dangling) ln -s "$TMP/p_else_missing" "$W/$rel" ;;
    esac
    expect_refused "the same IP name at $rel ($what): refused (M2, CR-8009)" "$P_ELSE" "$W" NAME=spi_master
    expect_eq "  the refusal names that place only, by path (CR-8009)" "  $rel/" "$(grep -E '^  ' "$TMP/ipp_out")"
}
else_case kind src/hdl/import/v_src/peripheral/spi_master dir
else_case cat src/hdl/ai/vhd_src/bus/spi_master dir
else_case fwkind src/fw/import/peripheral/spi_master dir
else_case fwcat src/fw/ai/mem/spi_master file
else_case link src/hdl/ai/v_src/cpu/spi_master dangling
fresh p_else_two
mkdir -p "$W/src/hdl/import/vhd_src/cpu/spi_master" "$W/src/fw/import/bus/spi_master"
expect_refused "the same IP name at two other places: refused (M2, CR-8009)" "$P_ELSE" "$W" NAME=spi_master
expect_eq "  both places by path (CR-8009)" \
    "$(lines "  src/fw/import/bus/spi_master/" "  src/hdl/import/vhd_src/cpu/spi_master/")" \
    "$(grep -E '^  ' "$TMP/ipp_out" | LC_ALL=C sort)"
fresh p_else_priv
mkdir -p "$W/src/hdl/private/v_src/cpu/spi_master_x" "$W/src/hdl/ai/v_src/cpu/spi_master_x" "$W/src/fw/ai/cpu/spi_masterx"
move_before "$W" "$W" ai peripheral spi_master
ipp "$W" NAME=spi_master
expect_moved "control: other names that start with the IP name: moved (CR-8009)"

F_IMP="$TMP/f_imp"
expect_ok "fixture: main checkout with the imported IP i2c_ctrl (not in the import list)" \
    eval 'new_ws "$F_IMP" && add_ip "$F_IMP" import cpu i2c_ctrl && new_repo "$F_IMP"'
W="$TMP/p_implist"
cp -R "$F_IMP" "$W"
echo "Bad-Name" >>"$W/common/scripts/upload_imports.conf"
expect_refused "an import list that upload_list.sh refuses stops the target for an imported IP (M7)" \
    "$(ere "The import list is refused (see above; common/scripts/upload_imports.conf)")" "$W" NAME=i2c_ctrl

# ============================================================
# Destinations (M4, K4)
# ============================================================
# Anything of the name of a destination refuses the move: a
# directory (also an empty one), a file, a symbolic link (also a
# dangling one); also when the tree that would go there does not
# exist.

dest_case() {
    local tag="$1" rel="$2" what="$3"
    fresh "d_$tag"
    mkdir -p "$(dirname "$W/$rel")"
    case "$what" in
        dir) mkdir "$W/$rel" ;;
        file) : >"$W/$rel" ;;
        dangling) ln -s "$TMP/d_missing_$tag" "$W/$rel" ;;
        link) mkdir -p "$W/.target_$tag" && ln -s "$W/.target_$tag" "$W/$rel" ;;
    esac
    expect_refused "destination $rel exists ($what): refused (M4, K4)" \
        "Destination exists: $rel: make ip-private never moves into, merges with or replaces an existing entry" \
        "$W" NAME=spi_master
}
for what in dir file dangling link; do
    dest_case "v_$what" src/hdl/private/v_src/peripheral/spi_master "$what"
done
dest_case vhd_dir src/hdl/private/vhd_src/peripheral/spi_master dir
dest_case vhd_file src/hdl/private/vhd_src/peripheral/spi_master file
for what in dir file dangling; do
    dest_case "fw_$what" src/fw/private/peripheral/spi_master "$what"
done
fresh d_nosrc_vhd
rm -rf "$W/src/hdl/ai/vhd_src/peripheral/spi_master"
mkdir -p "$W/src/hdl/private/vhd_src/peripheral/spi_master"
expect_refused "destination src/hdl/private/vhd_src/<category>/<ip> exists, the IP has no vhd_src tree: refused (M4, K4)" \
    "Destination exists: src/hdl/private/vhd_src/peripheral/spi_master: " "$W" NAME=spi_master
fresh d_nosrc_fw
rm -rf "$W/src/fw/ai/peripheral/spi_master"
mkdir -p "$W/src/fw/private/peripheral/spi_master"
expect_refused "destination src/fw/private/<category>/<ip> exists, the IP has no drivers: refused (M4, K4)" \
    "Destination exists: src/fw/private/peripheral/spi_master: " "$W" NAME=spi_master

# A destination path through something that is not a directory, and a
# source that is not a directory.
for rel in src/hdl/private src/hdl/private/v_src src/fw/private src/fw/private/peripheral ip_projects/private; do
    fresh "d_nd_$(echo "$rel" | tr '/' '_')"
    mkdir -p "$(dirname "$W/$rel")"
    : >"$W/$rel"
    expect_refused "destination path through the file $rel: refused (M4)" "Not a directory on the path: $rel; " \
        "$W" NAME=spi_master
done
for rel in src/hdl/ai/v_src/peripheral/spi_master src/fw/ai/peripheral/spi_master; do
    fresh "d_sf_$(echo "$rel" | tr '/' '_')"
    rm -rf "${W:?}/$rel"
    : >"$W/$rel"
    expect_refused "source $rel is a file, not a directory: refused (M4)" "$rel is not a directory; " "$W" NAME=spi_master
done

# ============================================================
# Symbolic Links (M4, K4)
# ============================================================

# Inside a tree to move: a link to a file, a dangling link, a link to
# a directory.
link_in() {
    local tag="$1" tree="$2" entry="$3" target="$4"
    fresh "l_in_$tag"
    ln -s "$target" "$W/$tree/$entry"
    expect_refused "a symbolic link inside $tree/ ($tag) is refused (M4)" \
        "$(ere "Symbolic link inside the tree to move: $tree/ holds 1 symbolic link(s)")" "$W" NAME=spi_master
    expect_eq "  the refusal names the link by path (M4)" "  $tree/$entry" "$(grep -E '^  ' "$TMP/ipp_out")"
}
link_in v src/hdl/ai/v_src/peripheral/spi_master alias.sv spi_master.sv
link_in v_deep src/hdl/ai/v_src/peripheral/spi_master sub/alias.sv ../spi_master.sv
link_in vhd src/hdl/ai/vhd_src/peripheral/spi_master gone.vhd "$TMP/l_missing"
link_in proj ip_projects/ai/peripheral/spi_master src/tb/shared ../../../../../../src/tb
link_in fw src/fw/ai/peripheral/spi_master common/other_regs.h spi_master_regs.h

# At a component of a source path, from the first one below the
# workspace root down to the tree itself: the directory is moved to a
# hidden directory at the root (no glob of the target sees it) and
# the link points there.
link_at() {
    local tag="$1" rel="$2"
    fresh "l_at_$tag"
    mv "$W/$rel" "$W/.real_$tag"
    ln -s "$W/.real_$tag" "$W/$rel"
    expect_refused "a symbolic link at the source component $rel is refused (M4)" \
        "Symbolic link on the path: $rel; " "$W" NAME=spi_master
}
i=0
for rel in src src/hdl src/hdl/ai src/hdl/ai/v_src src/hdl/ai/v_src/peripheral src/hdl/ai/v_src/peripheral/spi_master \
    src/hdl/ai/vhd_src/peripheral/spi_master ip_projects ip_projects/ai ip_projects/ai/peripheral \
    ip_projects/ai/peripheral/spi_master src/fw src/fw/ai src/fw/ai/peripheral src/fw/ai/peripheral/spi_master; do
    i=$((i + 1))
    link_at "s$i" "$rel"
done
# At a component of a destination path: a link to an empty directory
# of the workspace, and a dangling link.
link_dst() {
    local tag="$1" rel="$2" how="$3"
    fresh "l_dst_$tag"
    mkdir -p "$(dirname "$W/$rel")"
    if [[ "$how" == dangling ]]; then
        ln -s "$TMP/l_dst_missing_$tag" "$W/$rel"
    else
        mkdir -p "$W/.target_$tag"
        ln -s "$W/.target_$tag" "$W/$rel"
    fi
    expect_refused "a symbolic link ($how) at the destination component $rel is refused (M4)" \
        "Symbolic link on the path: $rel; " "$W" NAME=spi_master
}
i=0
for rel in src/hdl/private src/hdl/private/v_src src/hdl/private/v_src/peripheral src/hdl/private/vhd_src \
    src/hdl/private/vhd_src/peripheral ip_projects/private ip_projects/private/peripheral src/fw/private \
    src/fw/private/peripheral; do
    i=$((i + 1))
    link_dst "d$i" "$rel" dir
done
link_dst dd1 src/hdl/private dangling
link_dst dd2 src/fw/private/peripheral dangling
# A file of a tree to move with another name (a hard link), outside the
# tree or inside it: the content would stay under the other name
# (SR-8012).
link_hard() {
    local tag="$1" tree="$2" entry="$3" other="$4" n="$5"
    fresh "l_hard_$tag"
    ln "$W/$tree/$entry" "$W/$other"
    expect_refused "a hard link of a file of $tree/ ($tag) is refused (M4, SR-8012)" \
        "$(ere "Hard link inside the tree to move: $tree/ holds $n file(s) with more than one link (the content would stay under the other name)")" \
        "$W" NAME=spi_master
}
link_hard v_out src/hdl/ai/v_src/peripheral/spi_master spi_master.sv .hl_spi_master.sv 1
expect_eq "  the refusal names the file by path (SR-8012)" "  src/hdl/ai/v_src/peripheral/spi_master/spi_master.sv" \
    "$(grep -E '^  ' "$TMP/ipp_out")"
link_hard fw_in src/fw/ai/peripheral/spi_master common/spi_master_regs.h \
    src/fw/ai/peripheral/spi_master/standalone/regs_copy.h 2
expect_eq "  the refusal names both names inside the tree by path (SR-8012)" \
    "$(lines "  src/fw/ai/peripheral/spi_master/common/spi_master_regs.h" \
        "  src/fw/ai/peripheral/spi_master/standalone/regs_copy.h")" "$(grep -E '^  ' "$TMP/ipp_out" | LC_ALL=C sort)"
link_hard proj ip_projects/ai/peripheral/spi_master docs/SPEC.md .hl_spec.md 1
link_hard vhd src/hdl/ai/vhd_src/peripheral/spi_master spi_master_ctrl.vhd src/hdl/ai/vhd_src/peripheral/x.vhd 1

# No write permission on a tree to move, on its parent directory, or on
# the deepest existing directory of a destination: refused before any
# change (CR-8012); not as root, who may write anyway.
perm_case() {
    local tag="$1" dir="$2" pat="$3"
    fresh "m_perm_$tag"
    mkdir -p "$W/$dir"
    chmod 555 "$W/$dir"
    expect_refused "no write permission on $dir ($tag): refused (M4, CR-8012)" "$(ere "$pat")" "$W" NAME=spi_master
    chmod 755 "$W/$dir"
}
if [[ $IS_ROOT -eq 0 ]]; then
    perm_case v_tree src/hdl/ai/v_src/peripheral/spi_master \
        "No write permission on src/hdl/ai/v_src/peripheral/spi_master/ or on its parent directory: moving it needs both"
    perm_case fw_parent src/fw/ai/peripheral \
        "No write permission on src/fw/ai/peripheral/spi_master/ or on its parent directory: moving it needs both"
    perm_case proj_tree ip_projects/ai/peripheral/spi_master \
        "No write permission on ip_projects/ai/peripheral/spi_master/ or on its parent directory: moving it needs both"
    perm_case hdl_dst src/hdl \
        "No write permission on src/hdl/, where src/hdl/private/v_src/peripheral/spi_master/ is to be created"
    perm_case fw_dst src/fw/private/peripheral \
        "No write permission on src/fw/private/peripheral/, where src/fw/private/peripheral/spi_master/ is to be created"
else
    not_tested "no write permission on a tree to move, its parent or a destination directory (CR-8012)" "running as root"
fi

# Control: a symbolic link above the workspace root is not a
# component below it.
fresh l_above
ln -s "$W" "$TMP/l_above_link"
move_before "$W" "$W" ai peripheral spi_master
ipp "$TMP/l_above_link" NAME=spi_master
expect_moved "control: the workspace reached through a symbolic link above its root"
expect_eq "  the output holds no absolute path (M7)" "" "$(grep -F -e "$TMP" -e "$TMP_P" "$TMP/ipp_all")"

# ============================================================
# Project Makefile (M3 step 5, M4)
# ============================================================

MK_TPL="$F_MAIN/$MK_REL"
# mk_refused <tag> <what> <pattern>: the project Makefile of a fresh
# copy is changed as <tag> says; the move is refused.
mk_refused() {
    local tag="$1" why="$2" pat="$3" M
    fresh "mk_$tag"
    M="$W/$MK_REL"
    case "$tag" in
        missing) rm -f "$M" ;;
        dir) rm -f "$M" && mkdir "$M" ;;
        link) mv "$M" "$M.real" && ln -s Makefile.real "$M" ;;
        nokind) grep -v '^HDL_KIND' "$MK_TPL" >"$M" ;;
        import) sed 's/^\(HDL_KIND[[:space:]]*:=[[:space:]]*\)ai$/\1import/' "$MK_TPL" >"$M" ;;
        comment) sed 's/^HDL_KIND[[:space:]]*:=[[:space:]]*ai$/# HDL_KIND := ai/' "$MK_TPL" >"$M" ;;
        twice) awk '{ print } /^HDL_KIND/ { print }' "$MK_TPL" >"$M" ;;
        cond) sed 's/^HDL_KIND[[:space:]]*:=[[:space:]]*ai$/HDL_KIND ?= ai/' "$MK_TPL" >"$M" ;;
        nul) { cat "$MK_TPL"; printf 'X\000Y\n'; } >"$M" ;;
        crlf) sed 's/$/\r/' "$MK_TPL" >"$M" ;;
        cr1) { cat "$MK_TPL"; printf '# a comment\r\n'; } >"$M" ;;
        ro) chmod 444 "$M" ;;
    esac
    case "$tag" in
        nokind|import|comment|twice|cond|nul|crlf|cr1)
            if cmp -s "$M" "$MK_TPL"; then
                echo "the fixture change of the Makefile ($tag) did not apply" >"$OUT"
                report fail "fixture: project Makefile $why"
            fi ;;
    esac
    expect_refused "project Makefile $why: refused (M3, M4)" "$pat" "$W" NAME=spi_master
}
P_KIND="$(ere "The project Makefile does not set HDL_KIND := ai once, as make ip writes it: $MK_REL")"
mk_refused missing "missing" "The project Makefile is missing or not a regular file: $MK_REL"
mk_refused dir "a directory" "The project Makefile is missing or not a regular file: $MK_REL"
mk_refused link "a symbolic link" \
    "$(ere "Symbolic link inside the tree to move: ip_projects/ai/peripheral/spi_master/ holds 1")"
mk_refused nokind "without a HDL_KIND line" "$P_KIND"
mk_refused import "with HDL_KIND := import in an ai project" "$P_KIND"
mk_refused comment "with HDL_KIND := ai in a comment only" "$P_KIND"
mk_refused twice "with HDL_KIND := ai twice" "$P_KIND"
mk_refused cond "with HDL_KIND ?= ai" "$P_KIND"
mk_refused nul "with a NUL byte" "The project Makefile holds a NUL byte: $MK_REL"
P_CR="$(ere "The project Makefile holds a CR byte (CR line ends; make ip writes LF only): $MK_REL")"
mk_refused crlf "with CR LF line ends (CR-8010)" "$P_CR"
mk_refused cr1 "with one CR byte at the end of a comment line (CR-8010)" "$P_CR"
if [[ $IS_ROOT -eq 0 ]]; then
    mk_refused ro "not writable" "The project Makefile cannot be read and written: $MK_REL"
else
    not_tested "project Makefile not writable" "running as root"
fi

# M3 step 5: exactly the two kinds of text change, byte for byte.
fresh mk_edit
cat >"$W/$MK_REL" <<'EOF'
# spi_master ip project Makefile (kind ai: see below)
PROJECT_NAME := spi_master

HDL_KIND     := ai
HDL_CATEGORY := peripheral

HDL_TOP   := spi_master
HDL_FILES  = $(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/spi_master/spi_master.sv \
             $(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/spi_master/sub/spi_master_sub.sv \
             $(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/common/shared_mod.sv \
             $(RTL_SRC_DIR)/hdl/ai/v_src/bus/uart_lite/uart_lite.sv \
             $(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/spi_master_x/spi_x.sv \
             $(RTL_SRC_DIR)/hdl/ai/v_src/bus/spi_master/spi_bus.sv \
             $(RTL_SRC_DIR)/hdl/import/v_src/peripheral/spi_master/spi_imp.sv \
             $(RTL_SRC_DIR)/hdl/private/v_src/common/rst_sync.sv
VHD_NOTE   = $(RTL_SRC_DIR)/hdl/ai/vhd_src/peripheral/spi_master/spi_master_ctrl.vhd
INC_NOTE   = ../../../../src/hdl/ai/v_src/peripheral/spi_master/include/ ../../../../src/hdl/ai/v_src/peripheral/spi_master/include/x.svh
NO_SLASH   = $(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/spi_master
# Former file: src/hdl/ai/v_src/peripheral/spi_master/spi_master.sv (a path in a comment)
# The kind ai is self-contained; HDL_KIND := ai is set above.
OTHER_KIND := ai

include $(dir $(abspath $(lastword $(MAKEFILE_LIST))))../../../../common/make/ip.mk
EOF
cat >"$TMP/mk_edit_expected" <<'EOF'
# spi_master ip project Makefile (kind ai: see below)
PROJECT_NAME := spi_master

HDL_KIND     := private
HDL_CATEGORY := peripheral

HDL_TOP   := spi_master
HDL_FILES  = $(RTL_SRC_DIR)/hdl/private/v_src/peripheral/spi_master/spi_master.sv \
             $(RTL_SRC_DIR)/hdl/private/v_src/peripheral/spi_master/sub/spi_master_sub.sv \
             $(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/common/shared_mod.sv \
             $(RTL_SRC_DIR)/hdl/ai/v_src/bus/uart_lite/uart_lite.sv \
             $(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/spi_master_x/spi_x.sv \
             $(RTL_SRC_DIR)/hdl/ai/v_src/bus/spi_master/spi_bus.sv \
             $(RTL_SRC_DIR)/hdl/import/v_src/peripheral/spi_master/spi_imp.sv \
             $(RTL_SRC_DIR)/hdl/private/v_src/common/rst_sync.sv
VHD_NOTE   = $(RTL_SRC_DIR)/hdl/private/vhd_src/peripheral/spi_master/spi_master_ctrl.vhd
INC_NOTE   = ../../../../src/hdl/private/v_src/peripheral/spi_master/include/ ../../../../src/hdl/private/v_src/peripheral/spi_master/include/x.svh
NO_SLASH   = $(RTL_SRC_DIR)/hdl/ai/v_src/peripheral/spi_master
# Former file: src/hdl/private/v_src/peripheral/spi_master/spi_master.sv (a path in a comment)
# The kind ai is self-contained; HDL_KIND := ai is set above.
OTHER_KIND := ai

include $(dir $(abspath $(lastword $(MAKEFILE_LIST))))../../../../common/make/ip.mk
EOF
move_before "$W" "$W" ai peripheral spi_master
ipp "$W" NAME=spi_master
expect_moved "Makefile edit fixture"
STEP5="step 5: HDL_KIND := private and the IP's own hdl/ai/<lang>/<category>/<ip>/ paths change (also two on a line, one in a comment); other IPs, other kinds, other categories, the shared common/, a path without the trailing slash and all other text stay, byte for byte (M3)"
if cmp -s "$TMP/mk_edit_expected" "$W/ip_projects/private/peripheral/spi_master/Makefile"; then
    report ok "  $STEP5"
else
    diff "$TMP/mk_edit_expected" "$W/ip_projects/private/peripheral/spi_master/Makefile" >"$OUT" 2>&1
    report fail "  $STEP5"
fi
expect_eq "  the step 5 line counts the 5 lines whose paths changed (M7)" \
    "5|[INFO] Step 5 done: ip_projects/private/peripheral/spi_master/Makefile: HDL_KIND := private, 5 other line(s) changed" \
    "$MV_PATHS|$(step_lines | grep '^\[INFO\] Step 5 ')"
expect_eq "  the by-hand list names the Makefile, which still names hdl/ai/ (M7)" \
    "$(lines "  ip_projects/private/peripheral/spi_master/Makefile" "  ip_projects/private/peripheral/spi_master/docs/SPEC.md")" \
    "$(block_after "$(l_todo ai)" "$TMP/moved_out" | LC_ALL=C sort)"
# A last line without a newline stays without one.
fresh mk_nonl
printf '%s' "$(cat "$MK_TPL")" >"$W/$MK_REL"
printf '%s' "$(sed -e 's/^\(HDL_KIND[[:space:]]*:=[[:space:]]*\)ai$/\1private/' \
    -e 's#hdl/ai/v_src/peripheral/spi_master/#hdl/private/v_src/peripheral/spi_master/#g' \
    -e 's#hdl/ai/vhd_src/peripheral/spi_master/#hdl/private/vhd_src/peripheral/spi_master/#g' "$W/$MK_REL")" \
    >"$TMP/mk_nonl_expected"
ipp "$W" NAME=spi_master
ipp_show
if [[ $IPP_RC -eq 0 ]] && cmp -s "$TMP/mk_nonl_expected" "$W/ip_projects/private/peripheral/spi_master/Makefile"; then
    report ok "a Makefile whose last line has no newline: edited, still without the last newline (M3)"
else
    diff "$TMP/mk_nonl_expected" "$W/ip_projects/private/peripheral/spi_master/Makefile" >>"$OUT" 2>&1
    report fail "a Makefile whose last line has no newline: edited, still without the last newline (M3)"
fi

# ============================================================
# Git: Branch main, Private Root (M4)
# ============================================================

# On main a move that would change tracked files is refused: the
# project tracked, only one driver file, only the Makefile, only one
# HDL file.
P_MAIN="$(ere "The current branch is main and git tracks files of 'spi_master': tracked files would change on main")"
W="$TMP/b_all"
new_ws "$W" && add_ip "$W" ai peripheral spi_master && new_repo "$W" main
expect_refused "on main with the IP tracked: refused (M4)" "$P_MAIN" "$W" NAME=spi_master
for what in fw mk hdl; do
    W="$TMP/b_$what"
    new_ws "$W" && new_repo "$W" main && add_ip "$W" ai peripheral spi_master
    case "$what" in
        fw) f=src/fw/ai/peripheral/spi_master/common/spi_master_regs.h ;;
        mk) f=ip_projects/ai/peripheral/spi_master/Makefile ;;
        hdl) f=src/hdl/ai/v_src/peripheral/spi_master/spi_master.sv ;;
    esac
    tg -C "$W" add -- "$f" && tg -C "$W" commit -q -m "chore: one file"
    expect_refused "on main with only $f tracked: refused (M4)" "$P_MAIN" "$W" NAME=spi_master
done
# The same on master (CR-8002); control: a branch whose name only
# starts with main is a development branch.
P_MASTER="$(ere "The current branch is master and git tracks files of 'spi_master': tracked files would change on master")"
W="$TMP/b_master"
expect_ok "fixture: the ai IP spi_master committed, the current branch master" \
    eval 'new_ws "$W" && add_ip "$W" ai peripheral spi_master && new_repo "$W" master'
expect_refused "on master with the IP tracked: refused (M4, CR-8002)" "$P_MASTER" "$W" NAME=spi_master
W="$TMP/b_main2"
expect_ok "fixture: the ai IP spi_master committed, the current branch main2" \
    eval 'new_ws "$W" && add_ip "$W" ai peripheral spi_master && new_repo "$W" main2'
move_before "$W" "$W" ai peripheral spi_master
ipp "$W" NAME=spi_master
expect_moved "control: on the branch main2 with the IP tracked: moved (M4, CR-8002)"
# The full name of the branch counts, letter case ignored: a tag named
# main does not hide the branch main, and Main or MASTER are main and
# master (CR-8013).
W="$TMP/b_tag"
expect_ok "fixture: the ai IP spi_master committed on main, and a tag named main" \
    eval 'new_ws "$W" && add_ip "$W" ai peripheral spi_master && new_repo "$W" main && tg -C "$W" tag main &&
        test "$(git -C "$W" symbolic-ref --short HEAD)" = heads/main'
expect_refused "on main with a tag named main: refused (M4, CR-8013)" "$P_MAIN" "$W" NAME=spi_master
for b in Main MASTER; do
    W="$TMP/b_case_$b"
    expect_ok "fixture: the ai IP spi_master committed, the current branch $b" \
        eval 'new_ws "$W" && add_ip "$W" ai peripheral spi_master && new_repo "$W" "$b"'
    expect_refused "on $b (another letter case) with the IP tracked: refused (M4, CR-8013)" \
        "$(ere "The current branch is $b and git tracks files of 'spi_master': tracked files would change on $b")" \
        "$W" NAME=spi_master
done

# Staged changes below the former HDL places: after the move a plain
# git commit would record them at the uploaded place (SR-8003).
P_STAGED="$(ere "Staged changes below the former HDL places src/hdl/ai/v_src/peripheral/spi_master/ and src/hdl/ai/vhd_src/peripheral/spi_master/: a plain git commit would record them at the uploaded place; unstage them first (git restore --staged -- <place>)")"
fresh g_staged_mod
printf '// %sV staged edit\n' "$MARK" >>"$W/src/hdl/ai/v_src/peripheral/spi_master/spi_master.sv"
tg -C "$W" add -- src/hdl/ai/v_src/peripheral/spi_master/spi_master.sv
expect_refused "a staged change of an HDL file: refused (SR-8003)" "$P_STAGED" "$W" NAME=spi_master
fresh g_staged_add
printf -- '-- %sH staged file\n' "$MARK" >"$W/src/hdl/ai/vhd_src/peripheral/spi_master/spi_master_new.vhd"
tg -C "$W" add -- src/hdl/ai/vhd_src/peripheral/spi_master/spi_master_new.vhd
expect_refused "a staged new file below the vhd_src place: refused (SR-8003)" "$P_STAGED" "$W" NAME=spi_master
fresh g_staged_rm
tg -C "$W" rm -q --cached -- src/hdl/ai/v_src/peripheral/spi_master/sub/spi_master_sub.sv
expect_refused "a staged removal (git rm --cached) below the v_src place: refused (SR-8003)" "$P_STAGED" "$W" NAME=spi_master
fresh g_unstaged
printf '// %sV edit, not staged\n' "$MARK" >>"$W/src/hdl/ai/v_src/peripheral/spi_master/spi_master.sv"
printf 'staged note\n' >>"$W/ip_projects/ai/peripheral/spi_master/docs/SPEC.md"
tg -C "$W" add -- ip_projects/ai/peripheral/spi_master/docs/SPEC.md
move_before "$W" "$W" ai peripheral spi_master
ipp "$W" NAME=spi_master
expect_moved "control: an edit below a former HDL place that is not staged, and a staged change of the project: moved (SR-8003)"

# An index entry below a former HDL place with the skip-worktree or the
# assume-unchanged flag: git add -A would not record its removal, so it
# would stay tracked at the uploaded place (SR-8105); the flags are
# read as tags only, and a failing call refuses as well.
P_FLAGGED="$(ere "Index flags below the former HDL places: the skip-worktree or assume-unchanged flag is set on 1 file(s) in the index (git ls-files -v), so the commit of the move would leave them tracked at the uploaded place; clear the flags first (git update-index --no-skip-worktree -- <file>, git update-index --no-assume-unchanged -- <file>)")"
P_FLAGS_FAIL="$(ere "Cannot tell whether the HDL of 'spi_master' was committed (git ls-files)")"
FLAGS_WORD=-v
for flag in skip-worktree assume-unchanged; do
    fresh "g_$flag"
    tg -C "$W" update-index "--$flag" -- src/hdl/ai/v_src/peripheral/spi_master/sub/spi_master_sub.sv
    expect_refused "an index entry below a former HDL place with the $flag flag: refused (SR-8105)" "$P_FLAGGED" \
        "$W" NAME=spi_master
    expect_eq "  the refusal names no file (SR-8105)" "" "$(grep -F 'spi_master_sub' "$TMP/ipp_all")"
done
# Both flags on one entry: git ls-files -v shows the tag s (SR-8105).
fresh g_both_flags
tg -C "$W" update-index --skip-worktree -- src/hdl/ai/v_src/peripheral/spi_master/sub/spi_master_sub.sv
tg -C "$W" update-index --assume-unchanged -- src/hdl/ai/v_src/peripheral/spi_master/sub/spi_master_sub.sv
expect_eq "fixture: an index entry below a former HDL place with both flags has the tag s" s \
    "$(git -C "$W" ls-files -v -- src/hdl/ai/v_src/peripheral/spi_master/sub/spi_master_sub.sv | cut -c1)"
expect_refused "an index entry below a former HDL place with both flags (tag s): refused (SR-8105)" "$P_FLAGGED" \
    "$W" NAME=spi_master
expect_eq "  the refusal names no file (SR-8105)" "" "$(grep -F 'spi_master_sub' "$TMP/ipp_all")"
fresh g_fail_flags
IPP_ENV=(PATH="$SHIM:$PATH" IPP_GIT_WORD="$FLAGS_WORD")
expect_refused "the index flags cannot be read (the git call fails): refused (SR-8105)" "$P_FLAGS_FAIL" "$W" NAME=spi_master
IPP_ENV=()

# A git call that fails, and a git that does not know the shallow
# option (git before 2.15 prints it back with exit 0), refuse before
# any change: nothing is taken as clean, complete or alone (CR-8101,
# CR-8102). The stand-in for git is first in PATH.
fresh g_fail_cached
IPP_ENV=(PATH="$SHIM:$PATH" IPP_GIT_WORD=--cached)
expect_refused "git diff --cached fails (an exit status above 1): refused (CR-8102)" \
    "$(ere "Cannot tell whether changes below the former HDL places are staged (git diff --cached)")" "$W" NAME=spi_master
fresh g_fail_wt
IPP_ENV=(PATH="$SHIM:$PATH" IPP_GIT_WORD=worktree)
expect_refused "git worktree list fails: refused (CR-8102)" \
    "$(ere "Cannot list the working trees of this repository (git worktree list)")" "$W" NAME=spi_master
IPP_ENV=()
for mode in fail echo; do
    fresh "g_shallow_$mode"
    expect_ok "fixture: the ai IP spi_nc, never committed (the shallow test is reached)" \
        eval 'add_ip "$W" ai peripheral spi_nc &&
            test -z "$(git -C "$W" rev-list --all --reflog -n 1 -- src/hdl/ai/v_src/peripheral/spi_nc)"'
    case "$mode" in
        fail) what="git rev-parse --is-shallow-repository fails: refused (CR-8102)" ;;
        echo) what="a git that prints --is-shallow-repository back with exit 0 (no such option): refused, not taken as a complete clone (CR-8101)" ;;
    esac
    IPP_ENV=(PATH="$SHIM:$PATH" IPP_GIT_WORD=--is-shallow-repository IPP_GIT_MODE="$mode")
    expect_refused "$what" "$(ere "Cannot tell whether this clone is shallow (git rev-parse)")" "$W" NAME=spi_nc
    IPP_ENV=()
done
# The inode of a tree to move cannot be told (the stand-in for stat
# fails for it): refused before any change (CR-8102).
fresh g_fail_ino
IPP_ENV=(PATH="$SHIM:$PATH" IPP_STAT_FAIL=src/hdl/ai/v_src/peripheral/spi_master)
expect_refused "the inode of a tree to move cannot be told: refused (CR-8102)" \
    "$(ere "Cannot tell the inode of src/hdl/ai/v_src/peripheral/spi_master/")" "$W" NAME=spi_master
IPP_ENV=()

# Other working trees that hold a former HDL place: named by their
# branch, the main checkout by that name, never by path (SR-8004).
OM="$TMP/om_main"
OW1="$TMP/om_side"
OW2="$TMP/om_old"
OW3="$TMP/om_det"
expect_ok "fixture: main checkout with the ai IP spi_oth committed; worktrees on a branch with it, on main without it, detached with it" \
    eval 'new_ws "$OM" && new_repo "$OM" && add_ip "$OM" ai peripheral spi_oth && commit_all "$OM" "feat: fixture" &&
        tg -C "$OM" worktree add -q -b develop/develop_20260107 "$OW1" &&
        tg -C "$OM" worktree add -q -b develop/develop_20260108 "$OW2" main &&
        tg -C "$OM" worktree add -q --detach "$OW3" develop/develop_20260101 &&
        test -d "$OW1/src/hdl/ai/v_src/peripheral/spi_oth" && test ! -e "$OW2/src/hdl/ai/v_src/peripheral/spi_oth"'
snap "$OW1" "$TMP/ow1_before"
move_before "$OM" "$OM" ai peripheral spi_oth
ipp "$OM" NAME=spi_oth
cp "$TMP/ipp_out" "$TMP/om_out"
expect_moved "main checkout with other working trees that hold the IP"
expect_eq "  each other working tree that holds a former HDL place, by branch, twice (before the first change and at the end); not the one without it (SR-8004)" \
    "$(lines "$(l_other "a working tree with a detached HEAD")" "$(l_other "a working tree with a detached HEAD")" \
        "$(l_other "the working tree of branch develop/develop_20260107")" \
        "$(l_other "the working tree of branch develop/develop_20260107")")" \
    "$(grep -F '[WARNING] The former HDL places also exist in ' "$TMP/om_out" | LC_ALL=C sort)"
expect_eq "  the output holds no absolute path (SR-8004)" "" "$(grep -F -e "$TMP" -e "$TMP_P" "$TMP/ipp_all")"
snap "$OW1" "$TMP/ow1_after"
same_state "  nothing changed in the other working tree (existence only) (SR-8004)" "$TMP/ow1_before" "$TMP/ow1_after"
PM="$TMP/pm_main"
PW="$TMP/pm_work"
expect_ok "fixture: main checkout with the ai IP spi_pm committed, a linked worktree on another branch that holds it too" \
    eval 'new_ws "$PM" && new_repo "$PM" && add_ip "$PM" ai peripheral spi_pm && commit_all "$PM" "feat: fixture" &&
        tg -C "$PM" worktree add -q -b develop/develop_20260109 "$PW" && write_env "$PW"'
move_before "$PW" "$PM" ai peripheral spi_pm
ipp "$PW" NAME=spi_pm
cp "$TMP/ipp_out" "$TMP/pm_out"
expect_moved "linked worktree whose main checkout holds the IP at the former place"
expect_count "  the main checkout is named, before the first change and at the end (SR-8004)" 2 \
    "$(l_other "the main checkout")" "$TMP/pm_out"
expect_eq "  no other tree is named (SR-8004)" 2 "$(grep -cF '[WARNING] The former HDL places also exist in ' "$TMP/pm_out")"
PM_P="$(cd "$PM" && pwd -P)"
expect_eq "  the only absolute path is that of the main checkout line (M7, SR-8004)" \
    "[INFO] Main checkout (holds src/hdl/private/): $PM_P" "$(grep -F -e "$TMP" -e "$TMP_P" "$TMP/ipp_all")"
# A registered working tree whose directory was moved away cannot be
# checked: a warning that names it by its branch, never by path
# (SR-8103).
QM="$TMP/qm_main"
QW="$TMP/qm_gone"
expect_ok "fixture: main checkout with the ai IP spi_q committed; a worktree on a branch, its directory then moved away" \
    eval 'new_ws "$QM" && new_repo "$QM" && add_ip "$QM" ai peripheral spi_q && commit_all "$QM" "feat: fixture" &&
        tg -C "$QM" worktree add -q -b develop/develop_20260112 "$QW" && mv "$QW" "$TMP/qm_gone_moved"'
move_before "$QM" "$QM" ai peripheral spi_q
ipp "$QM" NAME=spi_q
cp "$TMP/ipp_out" "$TMP/qm_out"
expect_moved "main checkout with a registered working tree whose directory is gone"
expect_count "  that tree could not be checked: named by its branch, before the first change and at the end (SR-8103)" \
    "$N_UNCHECKED" "$(l_unchecked "the working tree of branch develop/develop_20260112")" "$TMP/qm_out"
expect_eq "  no other line names a working tree (SR-8103)" "" \
    "$(grep -E '^\[WARNING\] (The former HDL places also exist in|A working tree could not be checked)' "$TMP/qm_out" |
        grep -vxF "$(l_unchecked "the working tree of branch develop/develop_20260112")")"
expect_eq "  the output holds no absolute path (SR-8103)" "" "$(grep -F -e "$TMP" -e "$TMP_P" "$TMP/ipp_all")"
# A working tree whose HEAD cannot be read (its HEAD file in the
# repository emptied): its record has no branch or detached line; it
# gets a label of its own, so that neither line is dropped. One such
# tree holds the IP, the other's directory was moved away (SR-8203).
HM="$TMP/rh_main"
HW1="$TMP/rh_side"
HW2="$TMP/rh_gone"
L_NOHEAD="a working tree whose HEAD cannot be read"
expect_ok "fixture: main checkout with the ai IP spi_rh committed; two worktrees on branches with their HEAD files emptied, the directory of the second moved away" \
    eval 'new_ws "$HM" && new_repo "$HM" && add_ip "$HM" ai peripheral spi_rh && commit_all "$HM" "feat: fixture" &&
        tg -C "$HM" worktree add -q -b develop/develop_20260113 "$HW1" &&
        tg -C "$HM" worktree add -q -b develop/develop_20260114 "$HW2" &&
        a1="$(git -C "$HW1" rev-parse --absolute-git-dir)" && a2="$(git -C "$HW2" rev-parse --absolute-git-dir)" &&
        test -f "$a1/HEAD" && test -f "$a2/HEAD" && : >"$a1/HEAD" && : >"$a2/HEAD" &&
        mv "$HW2" "$TMP/rh_gone_moved" && test -d "$HW1/src/hdl/ai/v_src/peripheral/spi_rh" &&
        test "$(git -C "$HM" worktree list --porcelain | grep -c "^branch ")" -eq 1'
move_before "$HM" "$HM" ai peripheral spi_rh
ipp "$HM" NAME=spi_rh
cp "$TMP/ipp_out" "$TMP/rh_out"
expect_moved "main checkout with working trees whose HEAD cannot be read"
expect_count "  the tree that holds the IP is named by that label, before the first change and at the end (SR-8203)" 2 \
    "$(l_other "$L_NOHEAD")" "$TMP/rh_out"
expect_count "  the tree that cannot be entered is named by that label, before the first change and at the end (SR-8203)" \
    "$N_UNCHECKED" "$(l_unchecked "$L_NOHEAD")" "$TMP/rh_out"
expect_eq "  no other line names a working tree (SR-8203)" "" \
    "$(grep -E '^\[WARNING\] (The former HDL places also exist in|A working tree could not be checked)' "$TMP/rh_out" |
        grep -vxF -e "$(l_other "$L_NOHEAD")" -e "$(l_unchecked "$L_NOHEAD")")"
expect_eq "  the output holds no absolute path (SR-8203)" "" "$(grep -F -e "$TMP" -e "$TMP_P" "$TMP/ipp_all")"

# private_root.sh refuses: the workspace below the top of another
# repository; a worktree whose main checkout was moved away; git
# redirected through the environment of a direct call.
OUTER="$TMP/outer"
expect_ok "fixture: a repository whose working tree holds the workspace in ws/" \
    eval 'mkdir -p "$OUTER" && new_ws "$OUTER/ws" && add_ip "$OUTER/ws" ai peripheral spi_outer && new_repo "$OUTER"'
expect_refused "workspace below the top of another repository: refused, the main checkout cannot be told (M4)" \
    "$(ere "Cannot tell the working tree that holds src/hdl/private/ (see above)")" "$OUTER/ws" NAME=spi_outer
expect_eq "  the refusal of private_root.sh is shown (M4)" 1 \
    "$(grep -c '^\[ERROR\] The workspace root is not the top of its git working tree' "$TMP/ipp_err")"
GMM="$TMP/mm_main"
GWM="$TMP/mm_work"
expect_ok "fixture: a linked worktree with the ai IP spi_mm, whose main checkout is then moved away" \
    eval 'new_ws "$GMM" && new_repo "$GMM" && tg -C "$GMM" worktree add -q -b develop/develop_20260111 "$GWM" &&
        write_env "$GWM" && add_ip "$GWM" ai peripheral spi_mm && commit_all "$GWM" "feat: fixture" &&
        mv "$GMM" "$TMP/mm_main_moved"'
STATE_ALSO="$TMP/mm_main_moved"
expect_refused "linked worktree whose main checkout was moved away: refused (M4)" \
    "$(ere "Cannot tell the working tree that holds src/hdl/private/ (see above)")" "$GWM" NAME=spi_mm
STATE_ALSO=""

# ============================================================
# Linked Worktree: Refusals (M4, M8)
# ============================================================
# A scratch main checkout GM and a linked worktree GW that holds the
# ai IP spi_wr (committed on the worktree's branch). Each obstacle is
# removed after its row; the state of both trees is compared.

GM="$TMP/wmain"
GW="$TMP/wwork"
expect_ok "fixture: scratch main checkout and a linked worktree with the ai IP spi_wr" \
    eval 'new_ws "$GM" && new_repo "$GM" && tg -C "$GM" worktree add -q -b develop/develop_20260102 "$GW" &&
        write_env "$GW" && add_ip "$GW" ai peripheral spi_wr && commit_all "$GW" "feat: fixture"'
GM_P="$(cd "$GM" && pwd -P)"
GW_P="$(cd "$GW" && pwd -P)"
expect_eq "fixture: the worktree's common git directory is the main checkout's" "$GM_P/.git" \
    "$(cd "$GW" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
case "$GM_P|$GW_P" in
    "$TMP_P"/*"|$TMP_P"/*) ;;
    *) echo "[FAIL] fixture guard: the scratch checkouts are not below the temporary directory; stopped"; exit 1 ;;
esac
STATE_ALSO="$GM"
mkdir -p "$GW/src/hdl/private/v_src/peripheral/spi_wr"
expect_refused "worktree: its own src/hdl/private/v_src/<category>/<ip> exists: refused (M4)" \
    "Destination exists in this linked worktree: src/hdl/private/v_src/peripheral/spi_wr: private code is kept in the main checkout only" \
    "$GW" NAME=spi_wr
rm -rf "${GW:?}/src/hdl/private"
mkdir -p "$GW/src/hdl/private/vhd_src/peripheral"
: >"$GW/src/hdl/private/vhd_src/peripheral/spi_wr"
expect_refused "worktree: its own src/hdl/private/vhd_src/<category>/<ip> exists (a file): refused (M4)" \
    "Destination exists in this linked worktree: src/hdl/private/vhd_src/peripheral/spi_wr: " "$GW" NAME=spi_wr
rm -rf "${GW:?}/src/hdl/private"
mkdir -p "$GM/src/hdl/private/v_src/peripheral/spi_wr"
expect_refused "worktree: the main checkout's destination exists: refused (M4)" \
    "$(ere "Destination exists: src/hdl/private/v_src/peripheral/spi_wr (main checkout): make ip-private never moves into")" \
    "$GW" NAME=spi_wr
rm -rf "${GM:?}/src/hdl/private"
mkdir -p "$GM/.real_private"
ln -s "$GM/.real_private" "$GM/src/hdl/private"
expect_refused "worktree: src/hdl/private of the main checkout a symbolic link: refused (M4)" \
    "$(ere "Symbolic link on the path: src/hdl/private (main checkout); ")" "$GW" NAME=spi_wr
rm -f "$GM/src/hdl/private"
rmdir "$GM/.real_private"
mv "$GM/src" "$GM/.real_src"
ln -s "$GM/.real_src" "$GM/src"
expect_refused "worktree: src of the main checkout a symbolic link: refused (M4)" \
    "$(ere "Symbolic link on the path: src (main checkout); ")" "$GW" NAME=spi_wr
rm -f "$GM/src"
mv "$GM/.real_src" "$GM/src"
for kv in "GIT_DIR=$GM_P/.git" "GIT_CEILING_DIRECTORIES=$TMP_P" "GIT_WORK_TREE=$GW_P"; do
    IPP_ENV=("$kv")
    expect_refused_direct "worktree: ip_private.sh called directly with ${kv%%=*} set: refused by private_root.sh (M4)" \
        "$(ere "Cannot tell the working tree that holds src/hdl/private/ (see above)")" "$GW" spi_wr
    IPP_ENV=()
done
if [[ $IS_ROOT -eq 0 ]]; then
    chmod 555 "$GM/src/hdl"
    expect_refused "worktree: no write permission on src/hdl of the main checkout: refused (M4, CR-8012)" \
        "$(ere "No write permission on src/hdl/ (main checkout), where src/hdl/private/v_src/peripheral/spi_wr/ is to be created")" \
        "$GW" NAME=spi_wr
    chmod 755 "$GM/src/hdl"
else
    not_tested "worktree: no write permission on src/hdl of the main checkout (CR-8012)" "running as root"
fi
STATE_ALSO=""

# ============================================================
# Other File System (M4)
# ============================================================
# The main checkout on a second file system, its linked worktree in
# the temporary directory: the HDL would be copied, not renamed.

# The second place: RTL_TEST_OTHER_FS_DIR when set (a value that cannot
# be used fails the row), else XDG_RUNTIME_DIR when set. It is used
# only when it is a directory (not a link) of the user running the
# test, writable, and on another device than the temporary directory.
# One mktemp directory is made there; cleanup removes exactly that one.
fs_id() { stat -c '%d' -- "$1" 2>/dev/null || stat -f '%d' -- "$1" 2>/dev/null; }
# other_usable <dir>: prints why <dir> cannot be used, or nothing.
other_usable() {
    if [[ ! -d "$1" || -L "$1" ]]; then echo "not a directory"
    elif [[ ! -O "$1" ]]; then echo "not owned by the user running the test"
    elif [[ ! -w "$1" ]]; then echo "not writable"
    elif [[ "$(fs_id "$1")" == "$(fs_id "$TMP")" ]]; then echo "on the device of the temporary directory"
    fi
}
FS_ROW="worktree and main checkout on different file systems"
FS_WHY=""
if [[ -n "${RTL_TEST_OTHER_FS_DIR:-}" ]]; then
    OTHER_BASE="${RTL_TEST_OTHER_FS_DIR%/}"
    FS_WHY="$(other_usable "$OTHER_BASE")"
    if [[ -n "$FS_WHY" ]]; then
        echo "RTL_TEST_OTHER_FS_DIR=$RTL_TEST_OTHER_FS_DIR: $FS_WHY" >"$OUT"
        report fail "$FS_ROW: RTL_TEST_OTHER_FS_DIR cannot be used (M4, A1)"
        OTHER_BASE=""
    fi
elif [[ -n "${XDG_RUNTIME_DIR:-}" ]]; then
    OTHER_BASE="${XDG_RUNTIME_DIR%/}"
    FS_WHY="$(other_usable "$OTHER_BASE")"
    if [[ -n "$FS_WHY" ]]; then
        FS_WHY="XDG_RUNTIME_DIR $FS_WHY"
        OTHER_BASE=""
    fi
else
    FS_WHY="neither RTL_TEST_OTHER_FS_DIR nor XDG_RUNTIME_DIR is set"
fi
if [[ -n "$OTHER_BASE" ]]; then
    OTHER_TMP="$(mktemp -d "$OTHER_BASE/${OTHER_PREFIX}XXXXXX")" || { OTHER_TMP=""; FS_WHY="mktemp failed"; }
fi
if [[ -n "$OTHER_TMP" ]] && "$SCRIPT_DIR/test_preflight.sh" "$OTHER_TMP" >/dev/null; then
    echo "[INFO] Second file system: $OTHER_TMP"
    GFM="$OTHER_TMP/main"
    GFW="$TMP/fs_work"
    expect_ok "fixture: main checkout on a second file system, linked worktree with the ai IP spi_fs" \
        eval 'new_ws "$GFM" && new_repo "$GFM" && tg -C "$GFM" worktree add -q -b develop/develop_20260105 "$GFW" &&
            write_env "$GFW" && add_ip "$GFW" ai peripheral spi_fs && commit_all "$GFW" "feat: fixture"'
    STATE_ALSO="$GFM"
    expect_refused "worktree and main checkout on different file systems: refused before any change (M4)" \
        "$(ere "Another file system: src/hdl/ai/v_src/peripheral/spi_fs/ and src/hdl/private/v_src/peripheral/spi_fs/ (main checkout) lie on different file systems or mounts, so the move would be a copy")" \
        "$GFW" NAME=spi_fs
    STATE_ALSO=""
elif [[ -n "$OTHER_TMP" ]]; then
    "$SCRIPT_DIR/test_preflight.sh" "$OTHER_TMP" >"$OUT" 2>&1
    report fail "$FS_ROW: the second place lies in a git working tree (M4)"
elif [[ -z "${RTL_TEST_OTHER_FS_DIR:-}" ]]; then
    not_tested "$FS_ROW" "$FS_WHY"
fi

# ============================================================
# Mounts (M4)
# ============================================================
# In a private user and mount namespace (unshare -rm; nothing outside
# it changes) a bind mount on the way of a tree makes another mount of
# the same device, and a tmpfs another device: the move would be a
# copy. The state is compared outside the namespace, where the mounts
# do not exist. Workspaces outside git with the ai IP spi_mnt.

UNS_WHY=""
if ! command -v unshare >/dev/null 2>&1 || ! command -v mount >/dev/null 2>&1; then
    UNS_WHY="unshare or mount not found"
elif [[ ! -r /proc/self/mountinfo ]]; then
    UNS_WHY="no /proc/self/mountinfo (the target compares the device only)"
elif ! unshare -rm true >/dev/null 2>&1; then
    UNS_WHY="unshare -rm (user and mount namespace) refused on this host"
fi
# uns_run <workspace> <setup>: <setup> (bash text, \$1 is the
# workspace) and then make ip-private NAME=spi_mnt in the namespace;
# outputs as ipp.
uns_run() {
    IPP_RC=0
    env TMPDIR="$RUN_TMP" unshare -rm bash -c "$2"' && exec make -C "$1" --no-print-directory ip-private NAME=spi_mnt' \
        uns "$1" >"$TMP/ipp_out" 2>"$TMP/ipp_err" || IPP_RC=$?
    cat "$TMP/ipp_out" "$TMP/ipp_err" >"$TMP/ipp_all"
}
uns_refused() {
    local tag="$1" name="$2" pat="$3" setup="$4"
    W="$TMP/u_$tag"
    cp -R "$F_UNS" "$W"
    refusal_before "$W"
    uns_run "$W" "$setup"
    check_refused "$name" "$pat"
    refusal_after "$W"
}
P_FW_MNT="$(ere "Another file system: src/fw/ai/cpu/spi_mnt/ and src/fw/private/cpu/spi_mnt/ lie on different file systems or mounts, so the move would be a copy")"
if [[ -z "$UNS_WHY" ]]; then
    F_UNS="$TMP/f_uns"
    expect_ok "fixture: workspace outside git with the ai IP spi_mnt and an empty src/fw/private/" \
        eval 'new_ws "$F_UNS" && add_ip "$F_UNS" ai cpu spi_mnt && mkdir -p "$F_UNS/src/fw/private"'
    uns_refused src "a bind mount at the driver tree itself (same device): refused (M4)" "$P_FW_MNT" \
        'mount --bind "$1/src/fw/ai/cpu/spi_mnt" "$1/src/fw/ai/cpu/spi_mnt"'
    uns_refused above "a bind mount above the driver tree (same device): refused (M4)" "$P_FW_MNT" \
        'mount --bind "$1/src/fw/ai" "$1/src/fw/ai"'
    uns_refused dst "a bind mount at the existing part of the driver destination (same device): refused (M4)" \
        "$P_FW_MNT" 'mount --bind "$1/src/fw/private" "$1/src/fw/private"'
    uns_refused tmpfs "a tmpfs at the existing part of the driver destination (another device): refused (M4)" \
        "$P_FW_MNT" 'mount -t tmpfs none "$1/src/fw/private"'
    uns_refused table "a mount table that cannot be parsed: refused, fail closed (M4)" \
        "$(ere "Cannot read or parse the mount table /proc/self/mountinfo")" \
        'mount -t tmpfs none /proc && mkdir -p /proc/self && printf "junk\n" >/proc/self/mountinfo'
    uns_refused noproc "Linux without the mount table (/proc hidden): refused, not the device check only (M4, CR-8007)" \
        "$(ere "The mount table /proc/self/mountinfo is missing (is /proc mounted?): without it a second mount of the same file system is not seen, and the move could be a copy")" \
        'mount -t tmpfs none /proc'
    # A host without the mount table that is not Linux (the stand-in for
    # uname): the device check only, with a warning before the first
    # change; the move completes (CR-8007, CR-8102). /dev/fd keeps
    # working, as on such hosts: /proc/self/fd is linked to the fd
    # directory of a second view of the real /proc.
    W="$TMP/u_darwin"
    cp -R "$F_UNS" "$W"
    mkdir -p "$TMP/u_realproc"
    move_before "$W" "$W" ai cpu spi_mnt
    uns_run "$W" "mount --rbind /proc \"$TMP/u_realproc\" && mount -t tmpfs none /proc && mkdir /proc/self &&
        ln -s \"$TMP/u_realproc/self/fd\" /proc/self/fd && export PATH=\"$SHIM:\$PATH\" IPP_UNAME=Darwin"
    cp "$TMP/ipp_out" "$TMP/u_darwin_out"
    expect_moved "a host without /proc/self/mountinfo that is not Linux: moved after the device check (CR-8007, CR-8102)"
    expect_count "  the device-only warning, once (CR-8007, CR-8102)" 1 "$L_DEVONLY" "$TMP/u_darwin_out"
    expect_eq "  it comes after the move line and before the protection notice (CR-8102)" yes \
        "$(a="$(line_no "[INFO] Moving " "$TMP/u_darwin_out")"; b="$(line_no "$L_DEVONLY" "$TMP/u_darwin_out")"
            c="$(line_no "$L_PROT" "$TMP/u_darwin_out")"
            if [[ $a -gt 0 && $a -lt $b && $b -lt $c ]]; then echo yes; else echo "no ($a $b $c)"; fi)"
    W="$TMP/u_all"
    cp -R "$F_UNS" "$W"
    move_before "$W" "$W" ai cpu spi_mnt
    uns_run "$W" 'mount --bind "$1" "$1"'
    expect_moved "control: the whole workspace on one bind mount: moved (M4)"
else
    not_tested "bind mounts and a tmpfs on the way of a tree, and an unparsable mount table" "$UNS_WHY"
fi

# ============================================================
# Moves in a Main Checkout and outside Git (M3, M5, M7, M8)
# ============================================================

# A1: the ai IP spi_master (both languages, drivers, committed) with
# a vivado/build/ of the project; the stand-in for mv logs its calls.
fresh a_main
mkdir -p "$W/ip_projects/ai/peripheral/spi_master/vivado/build/2023_1"
printf 'src/hdl/ai/v_src/peripheral/spi_master/spi_master.sv %sB\n' "$MARK" \
    >"$W/ip_projects/ai/peripheral/spi_master/vivado/build/2023_1/sources.txt"
move_before "$W" "$W" ai peripheral spi_master
: >"$TMP/mv_log"
IPP_ENV=(PATH="$SHIM:$PATH" IPP_MV_LOG="$TMP/mv_log")
ipp "$W" NAME=spi_master
IPP_ENV=()
A="$TMP/a_main_out"
cp "$TMP/ipp_out" "$A"
N=spi_master
expect_moved "main checkout, the ai IP with both languages and drivers"
W_P="$(cd "$W" && pwd -P)"
expect_eq "  one mv per tree, the tree root as its source; then one rename of a temporary file in the project directory over the Makefile (M5, CR-8006)" \
    "$(lines "WS/src/hdl/ai/v_src/peripheral/$N -> WS/src/hdl/private/v_src/peripheral/$N" \
        "WS/src/hdl/ai/vhd_src/peripheral/$N -> WS/src/hdl/private/vhd_src/peripheral/$N" \
        "WS/ip_projects/ai/peripheral/$N -> WS/ip_projects/private/peripheral/$N" \
        "WS/src/fw/ai/peripheral/$N -> WS/src/fw/private/peripheral/$N" \
        "WS/ip_projects/private/peripheral/$N/TMPFILE -> WS/ip_projects/private/peripheral/$N/Makefile")" \
    "$(awk -v p="$W_P/" '{ gsub(p, "WS/"); sub("/[.]Makefile[.][A-Za-z0-9]+ ->", "/TMPFILE ->"); print }' "$TMP/mv_log")"
expect_eq "  the step lines: four trees with their file counts, then the Makefile (M6, M7)" \
    "$(st 1 done; st 2 done; st 3 done; st 4 done; st 5 done new)" "$(step_lines)"
MKA="$W/ip_projects/private/peripheral/$N/Makefile"
expect_eq "  Makefile: HDL_KIND := private, as make ip writes it (M3)" "HDL_KIND     := private" "$(grep '^HDL_KIND' "$MKA")"
expect_eq "  Makefile: HDL_FILES names the file at its private place (M3)" \
    'HDL_FILES  = $(RTL_SRC_DIR)/hdl/private/v_src/peripheral/spi_master/spi_master.sv' "$(grep '^HDL_FILES' "$MKA")"
expect_eq "  Makefile: no path of the IP below hdl/ai/ left (M3)" "" "$(grep -F "hdl/ai/v_src/peripheral/$N/" "$MKA")"
expect_eq "  Makefile: no marker string (M5)" "" "$(grep -F -- "$MARK" "$MKA")"
expect_eq "  the output holds no absolute path (M7)" "" "$(grep -F -e "$TMP" -e "$TMP_P" "$TMP/ipp_all")"
expect_count "  the first line names the move (M7)" 1 "$(l_moving ai peripheral "$N")" "$A"
expect_count "  committed before: yes, the HDL is tracked (M7, K7)" 1 "$L_YES" "$A"
expect_count "  the target cannot tell whether it was pushed (M7, K7)" 1 "$L_PUSHED" "$A"
expect_count "  the history notice, with yes (M7, K7)" 1 "$L_HIST" "$A"
expect_count "  upload: the HDL is not uploaded from now on (M7)" 1 "$(l_up_hdl "$N")" "$A"
expect_count "  upload: the project and the drivers are uploaded from now on (M7)" 1 \
    "$(l_up_proj "ip_projects/private/peripheral/$N/ and src/fw/private/peripheral/$N/")" "$A"
expect_eq "  no import list notice for an ai IP (M7)" "" "$(grep -F 'import list' "$A")"
expect_eq "  no release notice without a release directory (M7)" "" "$(grep -F 'Releases of' "$A")"
expect_count "  the protection notice, before the first change and at the end (M7, K8, SR-8001)" 2 "$L_PROT" "$A"
expect_eq "  it names both former HDL places by path (M7, K8)" \
    "$(lines "  src/hdl/ai/v_src/peripheral/$N/" "  src/hdl/ai/vhd_src/peripheral/$N/")" "$(block_after "$L_PROT" "$A")"
expect_count "  names and counts only (M7, K8)" 2 "$L_SHOW" "$A"
expect_count "  the HDL is tracked: a restore before the commit puts it back at the uploaded place (SR-8009)" 2 \
    "$L_RESTORE" "$A"
expect_eq "  no other working tree, no local history line for an ai IP (SR-8004)" "" \
    "$(grep -E '^\[WARNING\] (The former HDL places also exist|A local history)' "$A")"
expect_count "  the by-hand notice for files that still name hdl/ai/ (M7)" 1 "$(l_todo ai)" "$A"
expect_eq "  it lists docs/SPEC.md by name only: not the edited Makefile, nothing of vivado/build/ (M7)" \
    "  ip_projects/private/peripheral/$N/docs/SPEC.md" "$(block_after "$(l_todo ai)" "$A")"
expect_count "  generated outputs: remove them without opening them (M7, SR-8005)" 1 "$L_GEN" "$A"
expect_eq "  they are vivado/build/ only, by name (M7, SR-8005)" "  ip_projects/private/peripheral/$N/vivado/build/" \
    "$(block_after "$L_GEN" "$A")"
expect_count "  vivado/build/ of the project: remove and regenerate (M7)" 1 "$(l_build peripheral "$N")" "$A"
expect_count "  the next commands (M7)" 1 "$(l_next peripheral "$N")" "$A"
# The whole output, line by line: before the first change the move and
# the protection notice; the steps; committed, pushed, history, upload;
# the protection notice again; by hand, generated outputs, next.
PROT_A1="$(lines "$L_PROT" "  src/hdl/ai/v_src/peripheral/$N/" "  src/hdl/ai/vhd_src/peripheral/$N/" "$L_SHOW" "$L_RESTORE")"
expect_eq "  the whole output in the order of M7 and SR-8001 (M7, SR-8001)" \
    "$(lines "$(l_moving ai peripheral "$N")" "$PROT_A1" \
        "$(st 1 done; st 2 done; st 3 done; st 4 done; st 5 done new)" "$L_YES" "$L_PUSHED" "$L_HIST" "$(l_up_hdl "$N")" \
        "$(l_up_proj "ip_projects/private/peripheral/$N/ and src/fw/private/peripheral/$N/")" "$PROT_A1" \
        "$(l_todo ai)" "  ip_projects/private/peripheral/$N/docs/SPEC.md" \
        "$L_GEN" "  ip_projects/private/peripheral/$N/vivado/build/" "$(l_build peripheral "$N")" \
        "$(l_next peripheral "$N")")" "$(cat "$A")"
expect_eq "  nothing on stderr" "" "$(cat "$TMP/ipp_err")"
# M8 after the move.
check_tree "  after the move make check-hdl-tree lists nothing (M8)" "$W"
cp "$TMP/mv_tracked" "$TMP/a_main_tracked"
expect_ok "  fixture: make git-hooks-install" make -C "$W" --no-print-directory git-hooks-install
expect_ok "  make git-commit records the move (M8)" \
    make -C "$W" --no-print-directory git-commit MSG="refactor: move spi_master to the kind private"
expect_eq "  the commit deletes the tracked ai HDL, project and drivers and adds the project and drivers at the private place, nothing else (M8)" \
    "$(commit_expect "$TMP/a_main_tracked" ai peripheral "$N")" "$(commit_names "$W")"
expect_eq "  git tracks nothing below src/hdl/private/ (M8)" "" "$(git -C "$W" ls-files -- src/hdl/private)"
expect_eq "  the working tree is clean after the commit (M8)" "" "$(git -C "$W" status --porcelain)"

# A2: an imported IP that is not in the import list (nothing of it is
# tracked).
W="$TMP/a_imp"
cp -R "$F_IMP" "$W"
expect_eq "fixture: nothing of the imported IP i2c_ctrl is tracked" "" \
    "$(git -C "$W" ls-files -- src/hdl/import ip_projects/import src/fw/import | grep -v '\.gitkeep$')"
move_before "$W" "$W" import cpu i2c_ctrl
ipp "$W" NAME=i2c_ctrl
A="$TMP/a_imp_out"
cp "$TMP/ipp_out" "$A"
expect_moved "main checkout, an imported IP not in the import list"
expect_eq "  the step lines (M7)" "$(st 1 done; st 2 done; st 3 done; st 4 done; st 5 done new)" "$(step_lines)"
expect_count "  committed before: no (M7, K7)" 1 "$L_NO" "$A"
expect_count "  the target cannot tell whether it was pushed (M7)" 1 "$L_PUSHED" "$A"
expect_eq "  no history notice with no (M7)" "" "$(grep -F '[WARNING] History:' "$A")"
expect_count "  upload: not in the import list, uploaded with the next commit (M7)" 1 "$(l_unlisted i2c_ctrl)" "$A"
L_UP_IMP="$(l_upfirst i2c_ctrl "${MV_COUNT[3]}" "${MV_COUNT[4]}")"
expect_count "  the upload warning with the number of project and driver files that start to be uploaded (SR-8006, CR-8107)" 1 \
    "$L_UP_IMP" "$A"
expect_eq "  it comes before the first change, after the protection notice (SR-8001, SR-8006)" yes \
    "$(a="$(line_no "$L_PROT" "$A")"; b="$(line_no "$L_UP_IMP" "$A")"; c="$(line_no "[INFO] Step 1 " "$A")"
        if [[ $a -gt 0 && $a -lt $b && $b -lt $c ]]; then echo yes; else echo "no ($a $b $c)"; fi)"
expect_count "  the local history notice of an imported IP, before the first change and at the end (SR-8004)" 2 \
    "$(l_lochist i2c_ctrl)" "$A"
expect_eq "  nothing was tracked: no restore notice (SR-8009)" "" "$(grep -F "$L_RESTORE" "$A")"
expect_eq "  no notice that the name is still in the list (M7)" "" "$(grep -F 'is still in the import list' "$A")"
expect_count "  the by-hand notice for hdl/import/ (M7)" 1 "$(l_todo import)" "$A"
expect_eq "  no vivado/build/ notice without vivado/build/ (M7)" "" "$(grep -F 'vivado/build/' "$A")"
check_tree "  after the move make check-hdl-tree lists nothing (M8)" "$W"
expect_ok "  fixture: make git-hooks-install" make -C "$W" --no-print-directory git-hooks-install
expect_ok "  make git-commit uploads the project and the drivers now (M7, M8)" \
    make -C "$W" --no-print-directory git-commit MSG="refactor: move i2c_ctrl to the kind private"
commit_names "$W" >"$TMP/a_imp_commit"
expect_eq "  the commit adds the Makefile, docs/SPEC.md and the driver files (M7, M8)" "A A A A" \
    "$(for p in ip_projects/private/cpu/i2c_ctrl/Makefile ip_projects/private/cpu/i2c_ctrl/docs/SPEC.md \
        src/fw/private/cpu/i2c_ctrl/common/i2c_ctrl_regs.h src/fw/private/cpu/i2c_ctrl/standalone/i2c_ctrl.c; do
        awk -v p="$p" '$2 == p { print $1 }' "$TMP/a_imp_commit"; done | tr '\n' ' ' | sed 's/ $//')"
expect_eq "  every path of the commit is an addition below ip_projects/private/ or src/fw/private/ (M8)" "" \
    "$(grep -vE "^A$(printf '\t')(ip_projects/private/cpu/i2c_ctrl/|src/fw/private/cpu/i2c_ctrl/)" "$TMP/a_imp_commit")"
# A2b: an imported IP without drivers that is not in the import list:
# the upload warning names the IP project only, from step 3 on (CR-8107).
W="$TMP/a_imp_nofw"
expect_ok "fixture: main checkout with the imported IP i2c_nofw without drivers (not in the import list)" \
    eval 'new_ws "$W" && add_ip "$W" import cpu i2c_nofw both nofw && new_repo "$W" && test ! -e "$W/src/fw/import/cpu/i2c_nofw"'
move_before "$W" "$W" import cpu i2c_nofw
ipp "$W" NAME=i2c_nofw
expect_moved "main checkout, an imported IP without drivers, not in the import list"
expect_count "  the upload warning: from step 3 on, the IP project with its number of files, no drivers (CR-8107)" 1 \
    "$(l_upfirst i2c_nofw "${MV_COUNT[3]}")" "$TMP/ipp_out"
expect_eq "  no warning names drivers or steps 3 and 4 (CR-8107)" "" \
    "$(grep -F "[WARNING] Upload: 'i2c_nofw'" "$TMP/ipp_out" | grep -F -e 'its drivers' -e 'steps 3 and 4')"

# A3: an imported IP that is in the import list (tracked).
W="$TMP/a_impl"
expect_ok "fixture: main checkout with the imported IP gpio_lite, named in the import list, committed" \
    eval 'new_ws "$W" && echo gpio_lite >"$W/common/scripts/upload_imports.conf" && tg init -q "$W" &&
        make -C "$W" --no-print-directory git-upload-list >/dev/null && add_ip "$W" import bus gpio_lite &&
        tg -C "$W" add -A && tg -C "$W" commit -q -m "chore: scratch" && tg -C "$W" checkout -q -b develop/develop_20260101 &&
        test -n "$(git -C "$W" ls-files -- src/hdl/import/v_src/bus/gpio_lite)"'
move_before "$W" "$W" import bus gpio_lite
ipp "$W" NAME=gpio_lite
A="$TMP/a_impl_out"
cp "$TMP/ipp_out" "$A"
expect_moved "main checkout, an imported IP in the import list"
expect_count "  committed before: yes (M7)" 1 "$L_YES" "$A"
expect_count "  the history notice (M7)" 1 "$L_HIST" "$A"
expect_count "  the name is still in the import list: a separate, approved change (M7)" 1 "$(l_listed gpio_lite)" "$A"
expect_eq "  no not-listed notice (M7)" "" "$(grep -F 'is not in the import list' "$A")"
expect_eq "  the import list is unchanged (M7)" "gpio_lite" "$(cat "$W/common/scripts/upload_imports.conf")"
expect_count "  the local history notice of an imported IP, before the first change and at the end (SR-8004)" 2 \
    "$(l_lochist gpio_lite)" "$A"
expect_eq "  no upload warning before the first change for a listed import (SR-8006)" "" \
    "$(grep -F "[WARNING] Upload: 'gpio_lite' is not in the import list" "$A")"

# A3b: release directories of the IP exist (M7, added): listed by name
# only, in the release notice; names that are not a release of the IP
# are not listed.
fresh a_rel
for d in ip/hanaesori/2023_1/spi_master_v1_0 ip/hanaesori/2025_2/spi_master_v2_10 \
    ip/hanaesori/2023_1/spi_master_x_v1_0 ip/hanaesori/2023_1/spi_master_v1 ip/hanaesori/2023_1/spi_master_v1_0a \
    ip/hanaesori/2023_1/uart_lite_v1_0; do
    mkdir -p "$W/$d"
    printf '<component>%sR %s</component>\n' "$MARK" "${d##*/}" >"$W/$d/component.xml"
done
ln -s "$TMP/a_rel_missing" "$W/ip/hanaesori/2023_1/spi_master_v3_0"
move_before "$W" "$W" ai peripheral spi_master
ipp "$W" NAME=spi_master
A="$TMP/a_rel_out"
cp "$TMP/ipp_out" "$A"
expect_moved "main checkout, the ai IP with release directories"
L_REL="[WARNING] Releases of 'spi_master' exist:"
L_REL2="[WARNING] A release packaged before the move may hold the plain sources. 'spi_master' is not named in the release list common/scripts/upload_releases.conf, so they are not uploaded; make package refuses the kind private."
L_REL2L="[WARNING] A release packaged before the move may hold the plain sources. 'spi_master' is named in the release list common/scripts/upload_releases.conf, so these release directories are uploaded; make package refuses the kind private."
# l_rel_tracked <ip> <n>: release directories that git tracks although
# the name is not in the release list (SR-8104).
l_rel_tracked() { echo "[WARNING] A release packaged before the move may hold the plain sources. '$1' is not named in the release list common/scripts/upload_releases.conf, but git tracks $2 file(s) in these release directories: they stay uploaded although the name is not listed (untrack them with git rm -r --cached -- <dir>, then make git-commit); make package refuses the kind private."; }
expect_count "  the release notice (M7)" 1 "$L_REL" "$A"
expect_eq "  it lists the release directories of the IP by name, also a dangling link, and nothing else (M7)" \
    "$(lines "  ip/hanaesori/2023_1/spi_master_v1_0/" "  ip/hanaesori/2023_1/spi_master_v3_0/" \
        "  ip/hanaesori/2025_2/spi_master_v2_10/")" "$(block_after "$L_REL" "$A" | LC_ALL=C sort)"
expect_count "  the plain sources, not in the release list, and make package (M7, SR-8010)" 1 "$L_REL2" "$A"
expect_eq "  no line that says it is listed (SR-8010)" "" "$(grep -F "$L_REL2L" "$A")"
expect_eq "  the release notice comes after the upload notices and before the protection notice at the end (M7)" yes \
    "$(a="$(line_no "[INFO] Upload: the IP project" "$A")"; b="$(line_no "$L_REL" "$A")"
        c="$(awk -v t="$L_PROT" '$0 == t { n = NR } END { print n + 0 }' "$A")"
        if [[ $a -gt 0 && $a -lt $b && $b -lt $c ]]; then echo yes; else echo "no ($a $b $c)"; fi)"
# The same IP named in the release list (SR-8010).
fresh a_rel_listed
mkdir -p "$W/ip/hanaesori/2023_1/spi_master_v1_0"
printf '<component>%sR spi_master_v1_0</component>\n' "$MARK" >"$W/ip/hanaesori/2023_1/spi_master_v1_0/component.xml"
echo spi_master >"$W/common/scripts/upload_releases.conf"
ipp "$W" NAME=spi_master
ipp_show
if [[ $IPP_RC -eq 0 ]]; then report ok "the ai IP with a release, named in the release list: moved (M7, SR-8010)"; else
    report fail "the ai IP with a release, named in the release list: moved (M7, SR-8010)"; fi
expect_count "  the notice says that the release directories are uploaded (SR-8010)" 1 "$L_REL2L" "$TMP/ipp_out"
expect_eq "  no line that says it is not listed (SR-8010)" "" "$(grep -F "$L_REL2" "$TMP/ipp_out")"
expect_eq "  the release directory by name (M7)" "  ip/hanaesori/2023_1/spi_master_v1_0/" \
    "$(block_after "$L_REL" "$TMP/ipp_out")"
expect_eq "  no marker string in the output (M5)" "" "$(grep -F -- "$MARK" "$TMP/ipp_all")"
# A release directory that git tracks although the name is not in the
# release list (listed once, then removed; or force-added): it stays
# uploaded; the notice says so with the number of tracked files and
# the untrack command, names no file (SR-8104).
fresh a_rel_tracked
expect_ok "fixture: a release directory of spi_master with two files, tracked (force-added), the name not in the release list" \
    eval 'mkdir -p "$W/ip/hanaesori/2023_1/spi_master_v1_0/xgui" &&
        printf "<component>%sR spi_master_v1_0</component>\n" "$MARK" >"$W/ip/hanaesori/2023_1/spi_master_v1_0/component.xml" &&
        printf "# %sR gui\n" "$MARK" >"$W/ip/hanaesori/2023_1/spi_master_v1_0/xgui/spi_master_v1_0.tcl" &&
        tg -C "$W" add -f -- ip/hanaesori/2023_1/spi_master_v1_0 && tg -C "$W" commit -q -m "chore: release" &&
        test "$(git -C "$W" ls-files -- ip/hanaesori | wc -l | tr -d " ")" = 2 &&
        test -z "$(grep -v "^#" "$W/common/scripts/upload_releases.conf")"'
move_before "$W" "$W" ai peripheral spi_master
ipp "$W" NAME=spi_master
A="$TMP/a_rel_tracked_out"
cp "$TMP/ipp_out" "$A"
expect_moved "the ai IP with a tracked release directory, the name not in the release list"
expect_count "  the notice: 2 tracked files stay uploaded although the name is not listed, with the untrack command (SR-8104)" 1 \
    "$(l_rel_tracked spi_master 2)" "$A"
expect_eq "  it replaces the not-uploaded line (SR-8104)" "" "$(grep -F "$L_REL2" "$A")"
expect_eq "  it names no file of the release (SR-8104)" "" "$(grep -F -e component.xml -e xgui "$TMP/ipp_all")"
expect_eq "  the release is still tracked: nothing untracked by the target (SR-8104)" 2 \
    "$(git -C "$W" ls-files -- ip/hanaesori | wc -l | tr -d ' ')"
expect_eq "control: an untracked release directory gets no tracked-release line (SR-8104)" "" \
    "$(grep -F 'stay uploaded although' "$TMP/a_rel_out")"
# Outside git the release notice is the not-listed one, unchanged.
W="$TMP/a_rel_nogit"
expect_ok "fixture: workspace outside git with the ai IP spi_relng and a release directory of it" \
    eval 'new_ws "$W" && add_ip "$W" ai peripheral spi_relng && mkdir -p "$W/ip/hanaesori/2023_1/spi_relng_v1_0" &&
        printf "<component>%sR</component>\n" "$MARK" >"$W/ip/hanaesori/2023_1/spi_relng_v1_0/component.xml"'
ipp "$W" NAME=spi_relng
expect_eq "outside git, a release directory: moved; the not-listed notice, no tracked-release line (SR-8104)" "0|1|" \
    "$IPP_RC|$(grep -cxF "$(printf '%s' "$L_REL2" | sed 's/spi_master/spi_relng/g')" "$TMP/ipp_out")|$(grep -F 'stay uploaded although' "$TMP/ipp_out")"
# The git call that counts the tracked files of the release directories
# fails (the stand-in for git fails for a release path): refused before
# any change (SR-8104, CR-8102).
fresh a_rel_lsfail
mkdir -p "$W/ip/hanaesori/2023_1/spi_master_v1_0"
printf '<component>%sR</component>\n' "$MARK" >"$W/ip/hanaesori/2023_1/spi_master_v1_0/component.xml"
IPP_ENV=(PATH="$SHIM:$PATH" IPP_GIT_PART=spi_master_v1_0)
expect_refused "the tracked files of the release directories cannot be counted (the git call fails): refused (SR-8104, CR-8102)" \
    "$(ere "Cannot tell whether git tracks files in the release directories of 'spi_master' (git ls-files)")" \
    "$W" NAME=spi_master
IPP_ENV=()

fresh a_rel_badlist
mkdir -p "$W/ip/hanaesori/2023_1/spi_master_v1_0"
echo "Bad-Name" >"$W/common/scripts/upload_releases.conf"
expect_refused "a release list that upload_list.sh refuses stops the target when releases exist (M7, SR-8010)" \
    "$(ere "The release list is refused (see above; common/scripts/upload_releases.conf)")" "$W" NAME=spi_master

# A4: outside git, the ai IP with v_src only.
W="$TMP/a_nogit"
expect_ok "fixture: workspace outside git with the ai IP spi_rom (v_src only, drivers)" \
    eval 'new_ws "$W" && add_ip "$W" ai mem spi_rom v'
move_before "$W" "$W" ai mem spi_rom
ipp "$W" NAME=spi_rom
A="$TMP/a_nogit_out"
cp "$TMP/ipp_out" "$A"
expect_moved "outside git, the ai IP with v_src only"
expect_eq "  the step lines: no vhd_src tree, nothing to move (M3, M7)" \
    "$(st 1 done; st 2 none; st 3 done; st 4 done; st 5 done new)" "$(step_lines)"
expect_count "  committed before: not a git repository (M7)" 1 "$L_NOGIT" "$A"
expect_eq "  no history notice (M7)" "" "$(grep -F '[WARNING] History:' "$A")"
expect_count "  the next commands without make git-commit (M7)" 1 "$(l_next_nogit mem spi_rom)" "$A"
expect_eq "  the private tree is the workspace's own (M8)" yes \
    "$(if [[ -d "$W/src/hdl/private/v_src/mem/spi_rom" ]]; then echo yes; else echo no; fi)"
check_tree "  after the move make check-hdl-tree lists nothing (M8)" "$W"

# A5: vhd_src only, no drivers; A6: no HDL directory; A7: the empty
# directories of make ip only.
W="$TMP/a_vhd"
expect_ok "fixture: main checkout with the ai IP spi_vhd (vhd_src only, no drivers), committed" \
    eval 'new_ws "$W" && add_ip "$W" ai cpu spi_vhd vhd nofw && new_repo "$W"'
move_before "$W" "$W" ai cpu spi_vhd
ipp "$W" NAME=spi_vhd
A="$TMP/a_vhd_out"
cp "$TMP/ipp_out" "$A"
expect_moved "main checkout, the ai IP with vhd_src only and no drivers"
expect_eq "  the step lines (M3, M7)" "$(st 1 none; st 2 done; st 3 done; st 4 none; st 5 done new)" "$(step_lines)"
expect_count "  upload: the project only, there are no drivers (M7)" 1 \
    "$(l_up_proj "ip_projects/private/cpu/spi_vhd/")" "$A"
expect_eq "  no parent of a destination without a source is created: src/fw/private/ and src/hdl/private/v_src/ are absent (M3)" \
    "yes yes" "$(if [[ ! -e "$W/src/fw/private" ]]; then echo yes; else echo no; fi) $(if [[ ! -e "$W/src/hdl/private/v_src" ]]; then echo yes; else echo no; fi)"
W="$TMP/a_nohdl"
expect_ok "fixture: main checkout with the ai IP spi_nohdl (no HDL directory), committed" \
    eval 'new_ws "$W" && add_ip "$W" ai bus spi_nohdl none && new_repo "$W"'
move_before "$W" "$W" ai bus spi_nohdl
ipp "$W" NAME=spi_nohdl
A="$TMP/a_nohdl_out"
cp "$TMP/ipp_out" "$A"
expect_moved "main checkout, the ai IP without HDL"
expect_eq "  the step lines (M3, M7)" "$(st 1 none; st 2 none; st 3 done; st 4 done; st 5 done new)" "$(step_lines)"
expect_count "  committed before: no (M7)" 1 "$L_NO" "$A"
expect_eq "  no src/hdl/private/ is created (M3)" yes "$(if [[ ! -e "$W/src/hdl/private" ]]; then echo yes; else echo no; fi)"
W="$TMP/a_keep"
expect_ok "fixture: main checkout with the ai IP spi_keep (only the directories of make ip), committed" \
    eval 'new_ws "$W" && add_ip "$W" ai peripheral spi_keep keep && new_repo "$W"'
move_before "$W" "$W" ai peripheral spi_keep
ipp "$W" NAME=spi_keep
A="$TMP/a_keep_out"
cp "$TMP/ipp_out" "$A"
expect_moved "main checkout, the ai IP with the empty HDL directories of make ip"
expect_eq "  the step lines: one .gitkeep per HDL tree (M3, M7)" \
    "$(st 1 done; st 2 done; st 3 done; st 4 done; st 5 done new)|1 1" "$(step_lines)|${MV_COUNT[1]} ${MV_COUNT[2]}"
expect_count "  committed before: yes, the .gitkeep files are tracked (M7)" 1 "$L_YES" "$A"
expect_count "  no file of the moved project names hdl/ai/ any more (M7)" 1 "$(l_clean ai)" "$A"

# A8: a category added to the list is accepted (read through
# hdl_categories.sh); outside git.
W="$TMP/a_dsp"
expect_ok "fixture: workspace outside git, the category dsp added to the list, the ai IP spi_dsp" \
    eval 'new_ws "$W" && echo dsp >>"$W/common/scripts/hdl_categories.conf" && add_ip "$W" ai dsp spi_dsp'
move_before "$W" "$W" ai dsp spi_dsp
ipp "$W" NAME=spi_dsp
expect_moved "a category of the list that make ip accepts, added to the fixture list (M2)"

# Shell options that bash takes from the environment do not change the
# move (CR-8005): noclobber and noglob through SHELLOPTS, the glob and
# match options through BASHOPTS. Posix mode, through POSIXLY_CORRECT
# or SHELLOPTS, is turned off as well (CR-8103): the programs the
# target runs (the stand-in for mv logs what it sees) get neither
# POSIXLY_CORRECT nor posix in SHELLOPTS.
n=0
for opts in "SHELLOPTS=noclobber:noglob" "BASHOPTS=nocasematch:nocaseglob:nullglob:failglob:dotglob:extglob:globstar" \
    "POSIXLY_CORRECT=1" "SHELLOPTS=posix"; do
    n=$((n + 1))
    fresh "e_$n"
    move_before "$W" "$W" ai peripheral spi_master
    : >"$TMP/e_env_log"
    IPP_ENV=("$opts")
    id="CR-8005"
    case "$opts" in
        POSIXLY_CORRECT=*|SHELLOPTS=posix) IPP_ENV=("$opts" PATH="$SHIM:$PATH" IPP_ENV_LOG="$TMP/e_env_log"); id="CR-8103" ;;
    esac
    ipp "$W" NAME=spi_master
    IPP_ENV=()
    cp "$TMP/ipp_out" "$TMP/e_out"
    expect_moved "$opts in the environment of make: moved (M3, $id)"
    expect_eq "  the step lines and HDL_KIND := private ($id)" \
        "$(st 1 done; st 2 done; st 3 done; st 4 done; st 5 done new)|HDL_KIND     := private" \
        "$(step_lines)|$(grep '^HDL_KIND' "$W/ip_projects/private/peripheral/spi_master/Makefile")"
    case "$opts" in
        POSIXLY_CORRECT=*|SHELLOPTS=posix)
            expect_eq "  posix mode is off for the programs it runs: five mv calls, none with POSIXLY_CORRECT or posix in SHELLOPTS (CR-8103)" \
                "5|" "$(wc -l <"$TMP/e_env_log" | tr -d ' ')|$(grep -vE '^POSIXLY_CORRECT=unset SHELLOPTS=' "$TMP/e_env_log"; grep -E '[=:]posix(:|$)' "$TMP/e_env_log")" ;;
    esac
done

# A9: on main with nothing tracked; A10: a repository without a
# commit.
W="$TMP/a_main_untracked"
expect_ok "fixture: main checkout on main, the ai IP spi_new not committed" \
    eval 'new_ws "$W" && new_repo "$W" main && add_ip "$W" ai peripheral spi_new'
move_before "$W" "$W" ai peripheral spi_new
ipp "$W" NAME=spi_new
cp "$TMP/ipp_out" "$TMP/a_mu_out"
expect_moved "on main, nothing of the IP tracked: moved (M4)"
expect_count "  committed before: no (M7)" 1 "$L_NO" "$TMP/a_mu_out"
W="$TMP/a_nocommit"
expect_ok "fixture: a repository without a commit, the ai IP spi_first" \
    eval 'new_ws "$W" && tg init -q "$W" && add_ip "$W" ai peripheral spi_first'
move_before "$W" "$W" ai peripheral spi_first
ipp "$W" NAME=spi_first
cp "$TMP/ipp_out" "$TMP/a_nc_out"
expect_moved "a repository without a commit: moved (M4)"
expect_count "  committed before: no (M7)" 1 "$L_NO" "$TMP/a_nc_out"

# A11: the HDL was committed and then untracked; A12: committed on
# another branch only.
W="$TMP/a_untracked"
expect_ok "fixture: the HDL of spi_hist committed, then untracked by a later commit" \
    eval 'new_ws "$W" && add_ip "$W" ai cpu spi_hist && new_repo "$W" &&
        tg -C "$W" rm -r -q --cached -- src/hdl/ai/v_src/cpu/spi_hist src/hdl/ai/vhd_src/cpu/spi_hist &&
        tg -C "$W" commit -q -m "chore: untrack" && test -z "$(git -C "$W" ls-files -- src/hdl/ai/v_src/cpu/spi_hist)"'
move_before "$W" "$W" ai cpu spi_hist
ipp "$W" NAME=spi_hist
cp "$TMP/ipp_out" "$TMP/a_ut_out"
expect_moved "the HDL committed before, not tracked now"
expect_count "  committed before: yes, from the history (M7, K7)" 1 "$L_YES" "$TMP/a_ut_out"
expect_count "  the history notice (M7, K7)" 1 "$L_HIST" "$TMP/a_ut_out"
W="$TMP/a_side"
expect_ok "fixture: the HDL of spi_side committed on another branch only, the same files untracked here" \
    eval 'new_ws "$W" && new_repo "$W" && add_ip "$W" ai cpu spi_side && tg -C "$W" checkout -q -b side &&
        tg -C "$W" add -- src/hdl/ai/v_src/cpu/spi_side && tg -C "$W" commit -q -m "feat: side" &&
        tg -C "$W" checkout -q develop/develop_20260101 && fake_v "$W/src/hdl/ai/v_src/cpu/spi_side" spi_side &&
        test -z "$(git -C "$W" ls-files -- src/hdl/ai/v_src/cpu/spi_side)"'
move_before "$W" "$W" ai cpu spi_side
ipp "$W" NAME=spi_side
cp "$TMP/ipp_out" "$TMP/a_sd_out"
expect_moved "the HDL committed on another branch only"
expect_count "  committed before: yes, ever committed in this repository (M7, K7)" 1 "$L_YES" "$TMP/a_sd_out"
# A13: committed only on a branch that was deleted afterwards: the
# commit is reachable through the reflog only (CR-8004).
W="$TMP/a_gone"
expect_ok "fixture: the HDL of spi_gone committed only on a deleted branch (reachable through the reflog only)" \
    eval 'new_ws "$W" && new_repo "$W" && add_ip "$W" ai cpu spi_gone && tg -C "$W" checkout -q -b side &&
        tg -C "$W" add -- src/hdl/ai/v_src/cpu/spi_gone && tg -C "$W" commit -q -m "feat: side" &&
        tg -C "$W" checkout -q develop/develop_20260101 && tg -C "$W" branch -q -D side &&
        fake_v "$W/src/hdl/ai/v_src/cpu/spi_gone" spi_gone &&
        test -z "$(git -C "$W" rev-list --all -n 1 -- src/hdl/ai/v_src/cpu/spi_gone)" &&
        test -n "$(git -C "$W" rev-list --all --reflog -n 1 -- src/hdl/ai/v_src/cpu/spi_gone)"'
move_before "$W" "$W" ai cpu spi_gone
ipp "$W" NAME=spi_gone
cp "$TMP/ipp_out" "$TMP/a_gone_out"
expect_moved "the HDL committed on a deleted branch only"
expect_count "  committed before: yes, from the reflog (M7, K7, CR-8004)" 1 "$L_YES" "$TMP/a_gone_out"
expect_count "  the history notice (M7, K7, CR-8004)" 1 "$L_HIST" "$TMP/a_gone_out"
# A14: added and removed again on a side branch that was merged with a
# merge commit, then deleted, its reflog expired: git's default history
# simplification follows only the first parent there (SR-8002).
W="$TMP/a_merged"
expect_ok "fixture: the HDL of spi_mrg added and removed on a side branch, merged, the branch deleted, the reflogs expired" \
    eval 'new_ws "$W" && new_repo "$W" && add_ip "$W" ai cpu spi_mrg && tg -C "$W" checkout -q -b side &&
        tg -C "$W" add -- src/hdl/ai/v_src/cpu/spi_mrg && tg -C "$W" commit -q -m "feat: add" &&
        tg -C "$W" rm -r -q -- src/hdl/ai/v_src/cpu/spi_mrg && tg -C "$W" commit -q -m "chore: remove" &&
        tg -C "$W" checkout -q develop/develop_20260101 && tg -C "$W" merge -q --no-ff -m "chore: merge" side &&
        tg -C "$W" branch -q -D side && tg -C "$W" reflog expire --expire=now --all &&
        fake_v "$W/src/hdl/ai/v_src/cpu/spi_mrg" spi_mrg &&
        test -z "$(git -C "$W" rev-list --all --reflog -n 1 -- src/hdl/ai/v_src/cpu/spi_mrg)" &&
        test -n "$(git -C "$W" rev-list --all --reflog --full-history -n 1 -- src/hdl/ai/v_src/cpu/spi_mrg)"'
move_before "$W" "$W" ai cpu spi_mrg
ipp "$W" NAME=spi_mrg
cp "$TMP/ipp_out" "$TMP/a_mrg_out"
expect_moved "the HDL added and removed on a merged side branch"
expect_count "  committed before: yes, through the merged branch (M7, K7, SR-8002)" 1 "$L_YES" "$TMP/a_mrg_out"
expect_count "  the history notice (M7, K7, SR-8002)" 1 "$L_HIST" "$TMP/a_mrg_out"
# A15: a shallow clone whose only commit does not hold the HDL: the
# history cannot be told (SR-8002).
W="$TMP/a_shallow"
expect_ok "fixture: a shallow clone (depth 1) of a repository whose last commit untracked the HDL of spi_shl" \
    eval 'new_ws "$TMP/a_shallow_src" && add_ip "$TMP/a_shallow_src" ai cpu spi_shl && new_repo "$TMP/a_shallow_src" &&
        tg -C "$TMP/a_shallow_src" rm -r -q --cached -- src/hdl/ai/v_src/cpu/spi_shl src/hdl/ai/vhd_src/cpu/spi_shl &&
        tg -C "$TMP/a_shallow_src" commit -q -m "chore: untrack" &&
        git clone -q --depth 1 "file://$TMP/a_shallow_src" "$W" && write_env "$W" &&
        fake_v "$W/src/hdl/ai/v_src/cpu/spi_shl" spi_shl && mkdir -p "$W/src/hdl/ai/vhd_src/cpu/spi_shl" &&
        printf -- "-- %sH spi_shl\n" "$MARK" >"$W/src/hdl/ai/vhd_src/cpu/spi_shl/spi_shl_ctrl.vhd" &&
        test "$(git -C "$W" rev-parse --is-shallow-repository)" = true &&
        test -z "$(git -C "$W" ls-files -- src/hdl/ai/v_src/cpu/spi_shl src/hdl/ai/vhd_src/cpu/spi_shl)"'
move_before "$W" "$W" ai cpu spi_shl
ipp "$W" NAME=spi_shl
cp "$TMP/ipp_out" "$TMP/a_shl_out"
expect_moved "a shallow clone, the HDL not tracked"
expect_count "  committed before: cannot tell (shallow clone) (M7, K7, SR-8002)" 1 "$L_SHALLOW" "$TMP/a_shl_out"
expect_count "  the history notice (M7, K7, SR-8002)" 1 "$L_HIST" "$TMP/a_shl_out"
expect_eq "  no line that says no (SR-8002)" "" "$(grep -F '[INFO] HDL committed before: no' "$TMP/a_shl_out")"
# A16: a replacement object (git replace) hides the commit that added
# the HDL: the history is read without replacements (SR-8014).
W="$TMP/a_replace"
expect_ok "fixture: the HDL of spi_rep committed, then untracked; the commit that added it replaced by one without it" \
    eval 'new_ws "$W" && new_repo "$W" && add_ip "$W" ai cpu spi_rep && commit_all "$W" "feat: add" &&
        tg -C "$W" rm -r -q --cached -- src/hdl/ai/v_src/cpu/spi_rep src/hdl/ai/vhd_src/cpu/spi_rep &&
        tg -C "$W" commit -q -m "chore: untrack" &&
        rep="$(git -C "$W" commit-tree -p HEAD~2 -m "feat: add" "HEAD^{tree}")" && tg -C "$W" replace HEAD~1 "$rep" &&
        test -z "$(git -C "$W" rev-list --all --reflog --full-history -n 1 -- src/hdl/ai/v_src/cpu/spi_rep src/hdl/ai/vhd_src/cpu/spi_rep)" &&
        test -n "$(git -C "$W" --no-replace-objects rev-list --all --reflog --full-history -n 1 -- src/hdl/ai/v_src/cpu/spi_rep)"'
move_before "$W" "$W" ai cpu spi_rep
ipp "$W" NAME=spi_rep
cp "$TMP/ipp_out" "$TMP/a_rep_out"
expect_moved "the commit that added the HDL hidden by a replacement object"
expect_count "  committed before: yes, the replacement is not followed (M7, K7, SR-8014)" 1 "$L_YES" "$TMP/a_rep_out"

# ============================================================
# Moves in a Linked Worktree (M3, M7, M8, A2)
# ============================================================
# Worktrees of GM: the HDL goes to the main checkout's private tree,
# the project and the drivers stay in the worktree.

GW2="$TMP/wwork2"
expect_ok "fixture: second linked worktree with the ai IP spi_wt and its testbench, committed" \
    eval 'tg -C "$GM" worktree add -q -b develop/develop_20260103 "$GW2" && write_env "$GW2" &&
        add_ip "$GW2" ai peripheral spi_wt && add_tb "$GW2/ip_projects/ai/peripheral/spi_wt" spi_wt &&
        commit_all "$GW2" "feat: fixture"'
move_before "$GW2" "$GM" ai peripheral spi_wt
ipp "$GW2" NAME=spi_wt
A="$TMP/a_wt_out"
cp "$TMP/ipp_out" "$A"
expect_moved "linked worktree, the ai IP with both languages and drivers"
expect_eq "  the step lines name the private tree by its relative path (M7)" \
    "$(st 1 done; st 2 done; st 3 done; st 4 done; st 5 done new)" "$(step_lines)"
expect_eq "  exactly one line holds an absolute path: the main checkout's, on its own line (M7)" \
    "[INFO] Main checkout (holds src/hdl/private/): $GM_P" "$(grep -F -e "$TMP" -e "$TMP_P" "$TMP/ipp_all")"
expect_count "  the next commands name both trees for make check-hdl-tree (M7)" 1 "$(l_next_wt peripheral spi_wt)" "$A"
check_tree "  after the move make check-hdl-tree in the worktree lists nothing (M8)" "$GW2"
check_tree "  after the move make check-hdl-tree in the main checkout lists nothing (M8)" "$GM"
WTP="$GW2/ip_projects/private/peripheral/spi_wt"
if [[ $HAVE_VL -eq 1 ]]; then
    expect_ok "  make lint of the moved project in the worktree passes (M8, L1)" \
        make -C "$WTP" --no-print-directory lint
    expect_eq "  its summary says PASS (M8)" "PASS" \
        "$(sed -n 's/^- Result *: //p' "$WTP/reports/lint/SUMMARY.md" | head -n 1)"
    expect_eq "  the summary holds no marker string and no path of the main checkout (M5, L4)" "" \
        "$(grep -F -e "$MARK" -e "$GM_P" "$WTP/reports/lint/SUMMARY.md")"
    expect_eq "  lint created nothing below the worktree's own src/hdl/private/ (L1)" "" \
        "$( (cd "$GW2" && find src/hdl/private -mindepth 1 2>/dev/null) )"
    expect_ok "  make sim (Verilator, testbench in SystemVerilog) of the moved project in the worktree passes (M8)" \
        make -C "$WTP" --no-print-directory sim SIMULATOR=verilator TB=sv
    expect_eq "  its summary says PASS for that way (M8)" 1 \
        "$(grep -cE '^\| verilator-sv \| [^|]* \| PASS \|' "$WTP/reports/sim/SUMMARY.md")"
    expect_eq "  the summary holds no marker string and no path of the main checkout (M5)" "" \
        "$(grep -F -e "$MARK" -e "$GM_P" "$WTP/reports/sim/SUMMARY.md")"
    expect_eq "  sim created nothing below the worktree's own src/hdl/private/ (M8)" "" \
        "$( (cd "$GW2" && find src/hdl/private -mindepth 1 2>/dev/null) )"
else
    not_tested "make lint of the moved project in a linked worktree (M8)" "Verilator not available"
    not_tested "make sim of the moved project in a linked worktree (M8)" "Verilator not available"
fi
expect_ok "  fixture: make git-hooks-install in the worktree" make -C "$GW2" --no-print-directory git-hooks-install
expect_ok "  make git-commit in the worktree records the move (M8)" \
    make -C "$GW2" --no-print-directory git-commit MSG="refactor: move spi_wt to the kind private"
# The simulation summary of the run above is a tracked report summary.
expect_eq "  the commit deletes the tracked ai HDL, project and drivers and adds the project and drivers at the private place, with the new simulation summary (M8)" \
    "$({ commit_expect "$TMP/mv_tracked" ai peripheral spi_wt
        if [[ $HAVE_VL -eq 1 ]]; then printf 'A\tip_projects/private/peripheral/spi_wt/reports/sim/SUMMARY.md\n'; fi; } |
        LC_ALL=C sort)" "$(commit_names "$GW2")"
expect_eq "  git tracks nothing below src/hdl/private/ (M8)" "" "$(git -C "$GW2" ls-files -- src/hdl/private)"

# GIT_CEILING_DIRECTORIES in the environment of make does not reach
# the script: the HDL still goes to the real main checkout.
GW3="$TMP/wwork3"
expect_ok "fixture: third linked worktree with the ai IP spi_ceil, committed" \
    eval 'tg -C "$GM" worktree add -q -b develop/develop_20260104 "$GW3" && write_env "$GW3" &&
        add_ip "$GW3" ai bus spi_ceil && commit_all "$GW3" "feat: fixture"'
move_before "$GW3" "$GM" ai bus spi_ceil
IPP_ENV=("GIT_CEILING_DIRECTORIES=$TMP_P")
ipp "$GW3" NAME=spi_ceil
IPP_ENV=()
expect_moved "linked worktree with GIT_CEILING_DIRECTORIES set for make: it does not reach the script (M8)"

# ============================================================
# No Content Read (M5)
# ============================================================
# The HDL and driver files cannot be read (mode 000): the move works
# all the same, and the files keep their mode.

if [[ $IS_ROOT -eq 0 ]]; then
    fresh c_unreadable
    for t in src/hdl/ai/v_src/peripheral/spi_master src/hdl/ai/vhd_src/peripheral/spi_master \
        src/fw/ai/peripheral/spi_master; do
        find "$W/$t" -type f -exec chmod 000 {} +
    done
    names_before="$(for t in v_src vhd_src; do (cd "$W/src/hdl/ai/$t/peripheral/spi_master" && find . | LC_ALL=C sort); done
        (cd "$W/src/fw/ai/peripheral/spi_master" && find . | LC_ALL=C sort))"
    n000="$(find "$W/src/hdl/ai" "$W/src/fw/ai" -type f -perm 000 | wc -l | tr -d ' ')"
    ipp "$W" NAME=spi_master
    ipp_show
    if [[ $IPP_RC -eq 0 ]]; then report ok "HDL and driver files that cannot be read: moved (M5)"; else
        report fail "HDL and driver files that cannot be read: moved (M5)"; fi
    expect_eq "  every name at the new place (M5)" "$names_before" \
        "$(for t in v_src vhd_src; do (cd "$W/src/hdl/private/$t/peripheral/spi_master" && find . | LC_ALL=C sort); done
            (cd "$W/src/fw/private/peripheral/spi_master" && find . | LC_ALL=C sort))"
    expect_eq "  the files are still mode 000 (M5)" "$n000" \
        "$(find "$W/src/hdl/private" "$W/src/fw/private" -type f -perm 000 | wc -l | tr -d ' ')"
    expect_eq "  no read error in the output (M5)" "" "$(grep -iE 'permission denied|cannot (open|read)' "$TMP/ipp_all")"
else
    not_tested "HDL and driver files that cannot be read" "running as root"
fi
# Files below the project's own src/hdl/ (encrypted output and its
# wrapper): never searched, also when they name hdl/ai/ or cannot be
# read (CR-8003).
fresh c_enc
ENC="$W/ip_projects/ai/peripheral/spi_master/src/hdl/enc/v_src"
mkdir -p "$ENC"
printf '// %sE wrapper of src/hdl/ai/v_src/peripheral/spi_master/spi_master.sv\n' "$MARK" >"$ENC/spi_master_wrapper.v"
printf '// %sE src/hdl/ai/v_src/peripheral/spi_master/\n' "$MARK" >"$ENC/spi_master_enc.v"
if [[ $IS_ROOT -eq 0 ]]; then chmod 000 "$ENC/spi_master_enc.v"; fi
ipp "$W" NAME=spi_master
ipp_show
if [[ $IPP_RC -eq 0 ]]; then report ok "files below the project's own src/hdl/enc/ that name hdl/ai/: moved (M5, CR-8003)"; else
    report fail "files below the project's own src/hdl/enc/ that name hdl/ai/: moved (M5, CR-8003)"; fi
expect_eq "  the by-hand list names docs/SPEC.md only, nothing below the project's src/hdl/ (M5, K5, CR-8003)" \
    "  ip_projects/private/peripheral/spi_master/docs/SPEC.md" "$(block_after "$(l_todo ai)" "$TMP/ipp_out")"
expect_eq "  no line about a file that cannot be read (M5, CR-8003)" "" "$(grep -F 'cannot be read' "$TMP/ipp_all")"
expect_eq "  no marker string in the output (M5, CR-8003)" "" "$(grep -F -- "$MARK" "$TMP/ipp_all")"
if [[ $IS_ROOT -eq 0 ]]; then
    expect_eq "  the file below enc/ that cannot be read moved with the project, still mode 000 (M5)" 1 \
        "$(find "$W/ip_projects/private/peripheral/spi_master/src/hdl/enc/v_src" -type f -perm 000 | wc -l | tr -d ' ')"
else
    not_tested "a file below the project's src/hdl/enc/ that cannot be read" "running as root"
fi
# The by-hand search reads only the source places of the project
# (Makefile, README.md, docs/, src/tb/, src/drivers/, package/,
# vivado/ without vivado/build/); the tool summaries (reports/*/*.md)
# get a line to regenerate them (SR-8109), and generated outputs
# (obj_dir/, xsim.dir/, reports/*/*.log, vivado/build/) their own
# line, by name (SR-8005). Every file below names hdl/ai/; with
# Verilator the outputs of make lint and make sim run before the move
# are there too.
fresh c_gen
CP="$W/ip_projects/ai/peripheral/spi_master"
add_tb "$CP" spi_master
GEN_LINT=skip
if [[ $HAVE_VL -eq 1 ]]; then
    GEN_LINT=0
    make -C "$CP" --no-print-directory lint >"$TMP/c_gen_lint.txt" 2>&1 || GEN_LINT=$?
    make -C "$CP" --no-print-directory sim SIMULATOR=verilator TB=sv >"$TMP/c_gen_sim.txt" 2>&1 || GEN_LINT=$?
fi
for f in README.md src/tb/tb_files.f src/drivers/note.c package/component.tcl vivado/sources.tcl reports/sim/NOTES.md \
    obj_dir/sim_fake/Vtb.cpp xsim.dir/work/tb.sdb reports/lint/old.log reports/sim/fake.log reports/lint/sub/deep.md \
    misc/notes.txt vivado/build/2023_1/sources.txt; do
    mkdir -p "$(dirname "$CP/$f")"
    printf 'src/hdl/ai/v_src/peripheral/spi_master/spi_master.sv %sG\n' "$MARK" >>"$CP/$f"
done
# The expected lists, at the new place: the source places that name
# hdl/ai/; each summary reports/*/*.md (C order), whatever it names;
# and the generated outputs that exist.
NP="ip_projects/private/peripheral/spi_master"
for f in README.md docs/SPEC.md src/tb/tb_files.f src/drivers/note.c package/component.tcl vivado/sources.tcl; do
    echo "  $NP/$f"
done | LC_ALL=C sort -u >"$TMP/c_gen_todo"
(cd "$CP" && LC_ALL=C ls -d reports/*/*.md | sed "s#^#  $NP/#") >"$TMP/c_gen_sums"
{ for d in obj_dir xsim.dir vivado/build; do echo "  $NP/$d/"; done
  (cd "$CP" && ls -d reports/*/*.log | LC_ALL=C sort | sed "s#^#  $NP/#"); } >"$TMP/c_gen_out"
ipp "$W" NAME=spi_master
ipp_show
if [[ $IPP_RC -eq 0 ]]; then report ok "a project with source places and generated outputs that name hdl/ai/: moved (M5, SR-8005)"; else
    report fail "a project with source places and generated outputs that name hdl/ai/: moved (M5, SR-8005)"; fi
if [[ $HAVE_VL -eq 1 ]]; then
    expect_eq "  fixture: make lint and make sim ran before the move" 0 "$GEN_LINT"
    expect_eq "  fixture: their outputs exist: obj_dir/, reports/lint/lint.log, a simulation log" "yes yes yes" \
        "$(P="$W/$NP"; for t in obj_dir reports/lint/lint.log; do if [[ -e "$P/$t" ]]; then echo yes; else echo no; fi; done |
            tr '\n' ' '; if ls "$P"/reports/sim/*.log 2>/dev/null | grep -qv '/fake\.log$'; then echo yes; else echo no; fi)"
else
    not_tested "the outputs of make lint and make sim made before the move" "Verilator not available"
fi
expect_eq "  the by-hand list: the source places only, not reports/*/*.md, obj_dir/, xsim.dir/, reports/*/*.log, reports/*/*/, vivado/build/ or other directories (M7, SR-8005, SR-8109)" \
    "$(cat "$TMP/c_gen_todo")" "$(block_after "$(l_todo ai)" "$TMP/ipp_out" | LC_ALL=C sort)"
expect_count "  the summaries line: regenerate them, do not edit them by hand (SR-8109)" 1 "$L_SUMS" "$TMP/ipp_out"
expect_eq "  it names each reports/*/*.md by name, in C order (SR-8109)" \
    "$(cat "$TMP/c_gen_sums")" "$(block_after "$L_SUMS" "$TMP/ipp_out")"
expect_eq "  it comes after the by-hand list and before the generated outputs line (SR-8109)" yes \
    "$(a="$(line_no "$(l_todo ai)" "$TMP/ipp_out")"; b="$(line_no "$L_SUMS" "$TMP/ipp_out")"
        c="$(line_no "$L_GEN" "$TMP/ipp_out")"
        if [[ $a -gt 0 && $a -lt $b && $b -lt $c ]]; then echo yes; else echo "no ($a $b $c)"; fi)"
expect_count "  the generated outputs line (M7, SR-8005)" 1 "$L_GEN" "$TMP/ipp_out"
expect_eq "  it names obj_dir/, xsim.dir/, vivado/build/ and each reports/*/*.log, by name (SR-8005)" \
    "$(cat "$TMP/c_gen_out")" "$(block_after "$L_GEN" "$TMP/ipp_out")"
expect_eq "  no line about a file that cannot be read (M5)" "" "$(grep -F 'cannot be read' "$TMP/ipp_all")"
expect_eq "  no marker string in the output (M5)" "" "$(grep -F -- "$MARK" "$TMP/ipp_all")"
# Without generated outputs there is no such line (the template).
fresh c_nogen
ipp "$W" NAME=spi_master
expect_eq "control: no generated outputs, no generated outputs line (SR-8005)" "0|" \
    "$IPP_RC|$(grep -F "$L_GEN" "$TMP/ipp_out")"
expect_eq "control: no reports/*/*.md, no summaries line (SR-8109)" "" "$(grep -F "$L_SUMS" "$TMP/ipp_out")"

# ============================================================
# Failure after the First Change (M6, K6)
# ============================================================
# The stand-in for mv makes the move of one tree fail (steps 1 to 4),
# or makes step 5 fail (the moved Makefile read-only, the project
# directory read-only, or the rename over the Makefile refused). The
# script stops at once with exit status 2, prints one line per step,
# then after the steps (SR-8001, SR-8101, SR-8110): a partial copy at
# the destination of a failed step, the consequence of each finished
# step, each HDL tree that is still at an uploaded place, the committed
# lines, the release lines, the generated outputs where the project
# lies now, and the stop line. It moves nothing back, and no tree is
# split. The protection notice came before the first change.

# fail_case <step> <done steps> <states of steps 1 to 5> <place of the
# Makefile in the step 5 line: old|new> <tag> [VAR=value...]: a copy
# of the template FC_TPL with the IP FC_K FC_C FC_N; the failure is
# injected by the stand-in for mv: the VAR=value words given, else the
# move of the tree of <step> fails, or at step 5 the moved Makefile
# becomes read-only. FC_UNLISTED: the IP is an import that is not in
# the import list. FC_EXTRA: a line expected between the step lines
# and the consequences. FC_COPIED: the step whose tree the stand-in
# copies. FC_PARTIAL: the failed step whose source and destination
# both exist after the run (the both-places line); its destination is
# one empty file made by the stand-in (a copy that broke off), or with
# FC_COPYRM set the full copy whose source lost one file. FC_APPEARED:
# the failed step whose destination appeared before its mv ran (an
# empty directory). FC_MKCHECK: step 5 fails in the check after
# the rename (the Makefile place is a directory then): that variant of
# the step 5 line. FC_COMMITTED: the committed lines of the
# template. FC_GEN: a generated output directory made in the project
# before the run. FC_REL: a release directory made before the run.
FC_TPL="$F_MAIN"
FC_K=ai
FC_C=peripheral
FC_N=spi_master
FC_UNLISTED=""
FC_EXTRA=""
FC_COPIED=""
FC_PARTIAL=""
FC_COPYRM=""
FC_APPEARED=""
FC_MKCHECK=""
FC_COMMITTED="$(lines "$L_YES" "$L_PUSHED" "$L_HIST")"
FC_GEN=""
FC_REL=""
fail_case() {
    local step="$1" done="$2" states="$3" mkp="$4" tag="$5" expect tail i s
    shift 5
    W="$TMP/x_$tag"
    cp -R "$FC_TPL" "$W"
    if [[ -n "$FC_GEN" ]]; then
        mkdir -p "$W/ip_projects/$FC_K/$FC_C/$FC_N/$FC_GEN"
        printf '// %sG generated\n' "$MARK" >"$W/ip_projects/$FC_K/$FC_C/$FC_N/$FC_GEN/Vtb.cpp"
    fi
    if [[ -n "$FC_REL" ]]; then
        mkdir -p "$W/$FC_REL"
        printf '<component>%sR</component>\n' "$MARK" >"$W/$FC_REL/component.xml"
    fi
    move_before "$W" "$W" "$FC_K" "$FC_C" "$FC_N"
    MV_COPIED="$FC_COPIED"
    expect=""
    i=0
    for s in $states; do
        i=$((i + 1))
        expect="$expect$(st "$i" "$s" "$mkp")$NL"
    done
    expect="${expect%"$NL"}"
    if [[ -n "$FC_MKCHECK" ]]; then
        expect="${expect%"$NL"*}$NL[ERROR] Step 5 failed: ip_projects/private/$FC_C/$FC_N/Makefile (HDL_KIND := private and the source paths): after the rename the Makefile is not a regular file of the size of the new text; check the project directory by name"
    fi
    tail="$FC_EXTRA${FC_EXTRA:+$NL}"
    if [[ -n "$FC_PARTIAL" ]]; then
        tail="$tail$(l_both "$FC_PARTIAL" "$(st_src "$FC_PARTIAL")" "$(st_dst "$FC_PARTIAL")")$NL"
    fi
    if [[ -n "$FC_APPEARED" ]]; then
        tail="$tail$(l_appeared "$FC_APPEARED" "$(st_src "$FC_APPEARED")" "$(st_dst "$FC_APPEARED")")$NL"
    fi
    for i in 1 2; do
        case " $done " in *" $i "*) tail="$tail$(l_after_hdl "$i" "$(st_src "$i")")$NL" ;; esac
    done
    if [[ -n "$FC_UNLISTED" ]]; then
        for i in 3 4; do
            case " $done " in *" $i "*) tail="$tail$(l_after_up "$i" "$(st_dst "$i")" "$FC_N")$NL" ;; esac
            if [[ "$FC_PARTIAL" == "$i" ]]; then tail="$tail$(l_after_up "$i" "$(st_dst "$i")" "$FC_N")$NL"; fi
        done
    else
        for i in 1 2; do
            case " $done " in *" $i "*) ;; *) tail="$tail$(l_still "$i" "$(st_src "$i")")$NL" ;; esac
        done
    fi
    tail="$tail$FC_COMMITTED$NL"
    if [[ -n "$FC_REL" ]]; then tail="$tail$L_REL$NL  $FC_REL/$NL$L_REL2$NL"; fi
    if [[ -n "$FC_GEN" ]]; then
        case " $done " in
            *" 3 "*) tail="$tail$L_GEN$NL  $(st_dst 3)/$FC_GEN/$NL" ;;
            *) tail="$tail$L_GEN_OLD$NL  $(st_src 3)/$FC_GEN/$NL" ;;
        esac
    fi
    tail="$tail[ERROR] make ip-private stopped at step $step: nothing further was changed and nothing was moved back (see the steps above)."
    if [[ $# -gt 0 ]]; then
        IPP_ENV=(PATH="$SHIM:$PATH" "$@")
    elif [[ $step -lt 5 ]]; then
        IPP_ENV=(PATH="$SHIM:$PATH" "IPP_FAIL_SRC=$(st_src "$step")")
    else
        IPP_ENV=(PATH="$SHIM:$PATH" "IPP_RO_SRC=$(st_src 3)")
    fi
    if [[ $step -lt 5 ]]; then MV_PARENTS_ALSO="$step"; fi
    ipp_direct "$W" "$FC_N"
    IPP_ENV=()
    ipp_show
    if [[ $IPP_RC -eq 2 ]]; then report ok "failure at step $step ($tag): exit 2 (M6)"; else
        report fail "failure at step $step ($tag): exit 2 (M6)"; fi
    expect_eq "  one line per step with its state (M6)" "$expect" "$(step_lines)"
    expect_count "  the stop line names the step (M6)" 1 \
        "[ERROR] make ip-private stopped at step $step: nothing further was changed and nothing was moved back (see the steps above)." \
        "$TMP/ipp_out"
    expect_eq "  after the steps: partial copies, the consequence of each finished step, HDL still at an uploaded place, committed lines, generated outputs, then the stop line (M6, SR-8001, SR-8101, SR-8110)" \
        "$tail" "$(awk 'f { print } /^\[(INFO|ERROR)\] Step 5 / { f = 1 }' "$TMP/ipp_out")"
    expect_eq "  the protection notice once, before the first step line (M6, SR-8001)" "1 yes" \
        "$(grep -cxF "$L_PROT" "$TMP/ipp_out") $(a="$(line_no "$L_PROT" "$TMP/ipp_out")"
            b="$(awk '/^\[(INFO|ERROR)\] Step 1 / { print NR; exit }' "$TMP/ipp_out")"
            if [[ $a -gt 0 && $a -lt ${b:-0} ]]; then echo yes; else echo "no ($a ${b:-0})"; fi)"
    expect_eq "  no notice of a finished move: no upload, by-hand or next lines (M6, M7, SR-8101)" "" \
        "$(grep -E '^\[(INFO|WARNING)\] (Upload: the |To do|No file of the moved|Next)' "$TMP/ipp_out")"
    if [[ -n "$FC_PARTIAL$FC_APPEARED" ]]; then
        expect_eq "  no line speaks of a partial copy to remove (SR-8201)" "" "$(grep -F 'partial copy' "$TMP/ipp_out")"
    fi
    if [[ -n "$FC_COPYRM" ]]; then
        # Names and counts only: the copy holds every file of the
        # former tree, its source one file less; both are left as they
        # are. The missing file is then put back from the copy, and the
        # copy removed, for the state check of the rest.
        expect_eq "  the full copy at $(st_dst "$FC_PARTIAL")/ and the source less one file are left as they are (SR-8201)" \
            "${MV_COUNT[$FC_PARTIAL]}|$((MV_COUNT[$FC_PARTIAL] - 1))" \
            "$(files_in "$W/$(st_dst "$FC_PARTIAL")")|$(files_in "$W/$(st_src "$FC_PARTIAL")")"
        cp -R -p "$W/$(st_dst "$FC_PARTIAL")/." "$W/$(st_src "$FC_PARTIAL")/"
        rm -rf "${W:?}/$(st_dst "$FC_PARTIAL")"
    elif [[ -n "$FC_PARTIAL" ]]; then
        expect_eq "  the partial copy is still at $(st_dst "$FC_PARTIAL")/: the target removes nothing (M6, SR-8110)" \
            "./partial.tmp" "$( (cd "$W/$(st_dst "$FC_PARTIAL")" 2>/dev/null && find . ! -type d) )"
        rm -rf "${W:?}/$(st_dst "$FC_PARTIAL")"
    fi
    if [[ -n "$FC_APPEARED" ]]; then
        expect_eq "  the entry that appeared at $(st_dst "$FC_APPEARED")/ is left as it is, empty (SR-8201)" "dir|0" \
            "$(P="$W/$(st_dst "$FC_APPEARED")"; if [[ -d "$P" && ! -L "$P" ]]; then printf dir; else printf other; fi
                printf '|%s' "$(files_in "$P")")"
        rm -rf "${W:?}/$(st_dst "$FC_APPEARED")"
    fi
    if [[ -n "$FC_MKCHECK" ]]; then
        # Names only: the directory holds the temporary file of the
        # target; the target removes nothing. The former Makefile is put
        # back for the state check of the rest.
        expect_eq "  the Makefile place is a directory with the temporary file in it, left as it is (CR-8104)" "dir|1" \
            "$(P="$W/ip_projects/private/$FC_C/$FC_N/Makefile"; if [[ -d "$P" && ! -L "$P" ]]; then printf dir; else printf other; fi
                printf '|%s' "$(find "$P" -mindepth 1 -name '.Makefile.??????' 2>/dev/null | wc -l | tr -d ' ')")"
        rm -rf "${W:?}/ip_projects/private/$FC_C/$FC_N/Makefile"
        cp -p "$FC_TPL/ip_projects/$FC_K/$FC_C/$FC_N/Makefile" "$W/ip_projects/private/$FC_C/$FC_N/Makefile"
    fi
    move_check "failure at step $step" "$done"
}
NL=$'\n'
fail_case 1 "" "failed not not not not" old first
fail_case 2 "1" "done failed not not not" old vhd
fail_case 3 "1 2" "done done failed not not" old project
fail_case 4 "1 2 3" "done done done failed not" new drivers
# SR-8110, SR-8201: the move of a tree breaks off after it made its
# destination (the stand-in makes it with one file and fails): a line
# says that both places exist and asks to compare them by name, and the
# target removes nothing.
FC_PARTIAL=1
fail_case 1 "" "failed not not not not" old partial_hdl "IPP_PARTIAL_SRC=src/hdl/ai/v_src/peripheral/spi_master"
FC_PARTIAL=3
fail_case 3 "1 2" "done done failed not not" old partial_project "IPP_PARTIAL_SRC=ip_projects/ai/peripheral/spi_master"
# SR-8201: the stand-in copies the whole v_src tree, removes one file of
# its source and fails (a copy across file systems that broke off while
# removing the source): the same line, not the advice to remove a
# partial copy; the copy is the complete tree.
FC_PARTIAL=1
FC_COPYRM=1
fail_case 1 "" "failed not not not not" old copyrm_hdl "IPP_COPYRM_SRC=src/hdl/ai/v_src/peripheral/spi_master"
FC_COPYRM=""
FC_PARTIAL=""
# SR-8201: the destination of step 2 appears after step 1 (another
# process makes it), before the mv of step 2 runs: that is said instead.
FC_APPEARED=2
fail_case 2 "1" "done failed not not not" old appeared "IPP_SPAWN_SRC=src/hdl/ai/v_src/peripheral/spi_master" \
    "IPP_SPAWN_DIR=$TMP/x_appeared/src/hdl/private/vhd_src/peripheral/spi_master"
FC_APPEARED=""
# SR-8101: generated outputs of the project, listed where the project
# lies after the stop (the former place before step 3, else the new);
# the release lines as after a finished move.
FC_GEN=obj_dir
FC_REL=ip/hanaesori/2023_1/spi_master_v1_0
fail_case 3 "1 2" "done done failed not not" old gen_old
FC_REL=""
fail_case 4 "1 2 3" "done done done failed not" new gen_new
FC_GEN=""
MK_ORIG="$F_MAIN/$MK_REL"
MK_ORIG_DIR="$F_MAIN/ip_projects/ai/peripheral/spi_master"
if [[ $IS_ROOT -eq 0 ]]; then
    fail_case 5 "1 2 3 4" "done done done done failed" new makefile
    expect_eq "  the Makefile at the new place still says HDL_KIND := ai (M6)" "HDL_KIND     := ai" \
        "$(grep '^HDL_KIND' "$W/ip_projects/private/peripheral/spi_master/Makefile")"
    # CR-8006: the project directory read-only after step 3 (no
    # temporary file can be made), and the rename of the new text over
    # the Makefile refused (the temporary file exists then).
    fail_case 5 "1 2 3 4" "done done done done failed" new makefile_dir "IPP_RODIR_SRC=$(st_src 3)"
    expect_eq "  the Makefile is byte for byte the former one; no other file in the project directory (CR-8006)" "same|$(ls -A "$MK_ORIG_DIR")" \
        "$(if cmp -s "$MK_ORIG" "$W/ip_projects/private/peripheral/spi_master/Makefile"; then echo same; else echo differs; fi)|$(ls -A "$W/ip_projects/private/peripheral/spi_master")"
else
    not_tested "failure at step 5 (Makefile or project directory not writable)" "running as root"
fi
fail_case 5 "1 2 3 4" "done done done done failed" new makefile_mv "IPP_FAIL_DST=/Makefile"
expect_eq "  the Makefile is byte for byte the former one; the temporary file is removed (CR-8006)" "same|$(ls -A "$MK_ORIG_DIR")" \
    "$(if cmp -s "$MK_ORIG" "$W/ip_projects/private/peripheral/spi_master/Makefile"; then echo same; else echo differs; fi)|$(ls -A "$W/ip_projects/private/peripheral/spi_master")"
# CR-8104: the rename of step 5 succeeds, but the Makefile place is a
# directory (the stand-in for mv makes it just before the fifth move, so
# mv puts the new text into it): the check after the rename fails, exit
# 2, the variant of the step 5 line, the stop sequence complete.
FC_MKCHECK=1
fail_case 5 "1 2 3 4" "done done done done failed" new makefile_dir_after "IPP_MKDIR_DST=/Makefile"
FC_MKCHECK=""
# CR-8007: the stand-in copies the vhd_src tree and removes the source
# (a new inode, as mv does across file systems): not a rename, exit 2.
FC_COPIED=2
FC_EXTRA="[ERROR] Step 2 was not a rename: src/hdl/private/vhd_src/peripheral/spi_master/ does not hold the directory that was src/hdl/ai/vhd_src/peripheral/spi_master/ (another inode: mv copied it, or an entry appeared there before the move); check both places by name, without opening the files."
fail_case 2 "1 2" "done done not not not" old copy "IPP_COPY_SRC=src/hdl/ai/vhd_src/peripheral/spi_master"
# SR-8201: the same copy, but mv then returns 1: the source is gone and
# the destination there, so the step is done (not failed); the inode
# check then finds the copy: not a rename, exit 2.
fail_case 2 "1 2" "done done not not not" old copy_fail "IPP_COPYFAIL_SRC=src/hdl/ai/vhd_src/peripheral/spi_master"
FC_COPIED=""
FC_EXTRA=""
# SR-8201: mv renames the vhd_src tree and then returns 1: the source is
# gone, the destination there with the former inode, so the step is
# done, not failed (no both-places or not-a-rename line), and the run
# stops there as after an interrupt (SR-8013).
fail_case 2 "1 2" "done done not not not" old renfail "IPP_RENFAIL_SRC=src/hdl/ai/vhd_src/peripheral/spi_master"
# SR-8013: TERM right after the move of the vhd_src tree: the trap
# tells the state from the file system and stops with exit 2.
fail_case 2 "1 2" "done done not not not" old signal "IPP_SIG_SRC=src/hdl/ai/vhd_src/peripheral/spi_master"
# CR-8204: TERM while the stop sequence prints (a stand-in for rm sends
# it when the stop removes the temporary Makefile of a failed step 5):
# ignored, the stop sequence complete, exit 2. Once as the only signal,
# once as the second (the first comes from the stand-in for mv at the
# rename over the Makefile, which then fails).
fail_case 5 "1 2 3 4" "done done done done failed" new term_in_stop "IPP_FAIL_DST=/Makefile" IPP_RM_TERM=1
expect_eq "  the Makefile is byte for byte the former one; the temporary file is removed (CR-8204)" "same|$(ls -A "$MK_ORIG_DIR")" \
    "$(if cmp -s "$MK_ORIG" "$W/ip_projects/private/peripheral/spi_master/Makefile"; then echo same; else echo differs; fi)|$(ls -A "$W/ip_projects/private/peripheral/spi_master")"
fail_case 5 "1 2 3 4" "done done done done failed" new term_twice "IPP_TERMFAIL_DST=/Makefile" IPP_RM_TERM=1
expect_eq "  the Makefile is byte for byte the former one; the temporary file is removed (CR-8204)" "same|$(ls -A "$MK_ORIG_DIR")" \
    "$(if cmp -s "$MK_ORIG" "$W/ip_projects/private/peripheral/spi_master/Makefile"; then echo same; else echo differs; fi)|$(ls -A "$W/ip_projects/private/peripheral/spi_master")"
# SR-8106: stdout is cut right after the rename of step 5 (the stand-in
# for mv ends the reader of a FIFO and waits until it has exited): the
# move is complete, the notices cannot be written. With SIGPIPE ignored
# the write fails; with SIGPIPE at its default (as in | head) the
# signal ends the run. Either way exit 2, not 1 (refused, nothing
# changed) or 141, and the script's own line is the last stderr line
# (a diagnostic of the shell may come before it, without content).
PIPE_IGNORED=0
if [[ -r /proc/self/status ]]; then
    SIG_IGN_MASK="$(awk '/^SigIgn:/ { print $2 }' /proc/self/status)"
    if (( (16#${SIG_IGN_MASK:-0} >> 12) & 1 )); then PIPE_IGNORED=1; fi
fi
for pipe in ignored default; do
    if [[ ! -r /proc/self/status ]] || ! command -v mkfifo >/dev/null 2>&1; then
        not_tested "stdout cut after step 5, SIGPIPE $pipe (SR-8106)" "no /proc/self/status or no mkfifo: the cut cannot be timed"
        continue
    fi
    if [[ $pipe == default && $PIPE_IGNORED -eq 1 ]]; then
        not_tested "stdout cut after step 5, SIGPIPE $pipe (SR-8106)" "SIGPIPE is ignored in the environment of this test"
        continue
    fi
    fresh "s_cut_$pipe"
    move_before "$W" "$W" ai peripheral spi_master
    mkfifo "$TMP/s_cut_fifo"
    cat <"$TMP/s_cut_fifo" >"$TMP/s_cut_out" &
    CUT_PID=$!
    IPP_RC=0
    (if [[ $pipe == ignored ]]; then trap '' PIPE; fi
        cd "$W" && exec env TMPDIR="$RUN_TMP" PATH="$SHIM:$PATH" IPP_CUT_DST=/Makefile IPP_CUT_PID="$CUT_PID" \
            "$W/common/scripts/ip_private.sh" spi_master) >"$TMP/s_cut_fifo" 2>"$TMP/ipp_err" || IPP_RC=$?
    wait "$CUT_PID" 2>/dev/null
    cp "$TMP/s_cut_out" "$TMP/ipp_out"
    cat "$TMP/ipp_out" "$TMP/ipp_err" >"$TMP/ipp_all"
    ipp_show
    if [[ $IPP_RC -eq 2 ]]; then report ok "stdout cut after step 5, SIGPIPE $pipe (a notice cannot be written): exit 2 (SR-8106)"; else
        report fail "stdout cut after step 5, SIGPIPE $pipe (a notice cannot be written): exit 2 (SR-8106)"; fi
    expect_count "  stderr: the move is complete, the notices were cut off, once (SR-8106)" 1 "$L_CUT" "$TMP/ipp_err"
    expect_eq "  it is the last stderr line; a diagnostic of the shell may come before it (SR-8106)" "$L_CUT" \
        "$(tail -n 1 "$TMP/ipp_err")"
    expect_eq "  no stderr line names a path below a src/hdl (SR-8106)" "" "$(grep -F 'src/hdl/' "$TMP/ipp_err")"
    expect_eq "  the output up to the cut holds the move line and no step line (SR-8106)" "1|" \
        "$(grep -c '^\[INFO\] Moving ' "$TMP/ipp_out")|$(step_lines)"
    move_check "stdout cut after step 5, SIGPIPE $pipe" "1 2 3 4 5"
    rm -f "$TMP/s_cut_fifo"
done
# CR-8202: stdout is cut right after the rename of step 1, and step 2
# then fails: the stop sequence cannot be written. Either SIGPIPE
# variant ends with exit 2 (not 1: refused, nothing changed; not 141),
# step 1 stays done, nothing is moved back, and stderr does not say
# that the move is complete.
for pipe in ignored default; do
    if [[ ! -r /proc/self/status ]] || ! command -v mkfifo >/dev/null 2>&1; then
        not_tested "stdout cut during a stop, SIGPIPE $pipe (CR-8202)" "no /proc/self/status or no mkfifo: the cut cannot be timed"
        continue
    fi
    if [[ $pipe == default && $PIPE_IGNORED -eq 1 ]]; then
        not_tested "stdout cut during a stop, SIGPIPE $pipe (CR-8202)" "SIGPIPE is ignored in the environment of this test"
        continue
    fi
    fresh "s_cutstop_$pipe"
    move_before "$W" "$W" ai peripheral spi_master
    MV_PARENTS_ALSO=2
    mkfifo "$TMP/s_cut_fifo"
    cat <"$TMP/s_cut_fifo" >"$TMP/s_cut_out" &
    CUT_PID=$!
    IPP_RC=0
    (if [[ $pipe == ignored ]]; then trap '' PIPE; fi
        cd "$W" && exec env TMPDIR="$RUN_TMP" PATH="$SHIM:$PATH" IPP_CUT_DST=src/hdl/private/v_src/peripheral/spi_master \
            IPP_CUT_PID="$CUT_PID" IPP_FAIL_SRC=src/hdl/ai/vhd_src/peripheral/spi_master \
            "$W/common/scripts/ip_private.sh" spi_master) >"$TMP/s_cut_fifo" 2>"$TMP/ipp_err" || IPP_RC=$?
    wait "$CUT_PID" 2>/dev/null
    cp "$TMP/s_cut_out" "$TMP/ipp_out"
    cat "$TMP/ipp_out" "$TMP/ipp_err" >"$TMP/ipp_all"
    ipp_show
    if [[ $IPP_RC -eq 2 ]]; then report ok "stdout cut during a stop after step 1, SIGPIPE $pipe (the stop sequence cannot be written): exit 2 (CR-8202)"; else
        report fail "stdout cut during a stop after step 1, SIGPIPE $pipe (the stop sequence cannot be written): exit 2 (CR-8202)"; fi
    expect_eq "  stderr does not say that the move is complete (CR-8202)" "" "$(grep -F "$L_CUT" "$TMP/ipp_err")"
    expect_eq "  fixture: the cut came before the stop sequence (no step line reached the reader) (CR-8202)" "" \
        "$(step_lines)"
    move_check "stdout cut during a stop after step 1, SIGPIPE $pipe" "1"
    rm -f "$TMP/s_cut_fifo"
done
# CR-8202: TERM during the notices of a finished move (a stand-in for
# sort, which runs only for the by-hand list there, sends it): exit 2
# and the script's cut-off line last on stderr.
fresh s_term_notices
move_before "$W" "$W" ai peripheral spi_master
IPP_ENV=(PATH="$SHIM:$PATH" IPP_SORT_TERM=1)
ipp_direct "$W" spi_master
IPP_ENV=()
ipp_show
if [[ $IPP_RC -eq 2 ]]; then report ok "TERM during the notices of a finished move: exit 2 (CR-8202)"; else
    report fail "TERM during the notices of a finished move: exit 2 (CR-8202)"; fi
expect_count "  fixture: the by-hand list was reached (sort runs there)" 1 "$(l_todo ai)" "$TMP/ipp_out"
expect_count "  stderr: the move is complete, the notices were cut off, once (CR-8202)" 1 "$L_CUT" "$TMP/ipp_err"
expect_eq "  it is the last stderr line (CR-8202)" "$L_CUT" "$(tail -n 1 "$TMP/ipp_err")"
expect_eq "  no stop line (CR-8202)" "" "$(grep -F 'make ip-private stopped' "$TMP/ipp_all")"
move_check "TERM during the notices" "1 2 3 4 5"

# An imported IP that is not in the import list: after step 3 or 4 the
# project and the drivers lie below the kind private (SR-8001).
FC_TPL="$F_IMP"
FC_K=import
FC_C=cpu
FC_N=i2c_ctrl
FC_UNLISTED=1
FC_COMMITTED="$(lines "$L_NO" "$L_PUSHED")"
fail_case 4 "1 2 3" "done done done failed not" new imp_drivers
expect_count "  the upload warning came before the first change (SR-8001, SR-8006, CR-8107)" 1 \
    "$(l_upfirst i2c_ctrl "${MV_COUNT[3]}" "${MV_COUNT[4]}")" "$TMP/ipp_out"
# SR-8110: the drivers' move breaks off after it made the destination:
# the partial-copy line and, since that place is uploaded now, the
# upload consequence for step 4 too.
FC_PARTIAL=4
fail_case 4 "1 2 3" "done done done failed not" new imp_partial "IPP_PARTIAL_SRC=src/fw/import/cpu/i2c_ctrl"
FC_PARTIAL=""
if [[ $IS_ROOT -eq 0 ]]; then
    fail_case 5 "1 2 3 4" "done done done done failed" new imp_makefile
else
    not_tested "failure at step 5 of an imported IP (Makefile not writable)" "running as root"
fi
# An imported IP in the import list: its HDL places are uploaded, so a
# tree that did not move is named as still there (SR-8101).
F_IMPL="$TMP/f_impl"
expect_ok "fixture: main checkout with the imported IP gpio_fl, named in the import list, committed" \
    eval 'new_ws "$F_IMPL" && echo gpio_fl >"$F_IMPL/common/scripts/upload_imports.conf" && tg init -q "$F_IMPL" &&
        make -C "$F_IMPL" --no-print-directory git-upload-list >/dev/null && add_ip "$F_IMPL" import bus gpio_fl &&
        tg -C "$F_IMPL" add -A && tg -C "$F_IMPL" commit -q -m "chore: scratch" &&
        tg -C "$F_IMPL" checkout -q -b develop/develop_20260101 &&
        test -n "$(git -C "$F_IMPL" ls-files -- src/hdl/import/vhd_src/bus/gpio_fl)"'
FC_TPL="$F_IMPL"
FC_C=bus
FC_N=gpio_fl
FC_UNLISTED=""
FC_COMMITTED="$(lines "$L_YES" "$L_PUSHED" "$L_HIST")"
fail_case 2 "1" "done failed not not not" old impl_vhd
FC_TPL="$F_MAIN"
FC_K=ai
FC_C=peripheral
FC_N=spi_master
FC_UNLISTED=""
FC_COMMITTED="$(lines "$L_YES" "$L_PUSHED" "$L_HIST")"
# In a linked worktree: the project cannot be moved after the HDL went
# to the main checkout.
GW4="$TMP/wwork4"
expect_ok "fixture: fourth linked worktree with the ai IP spi_wf, committed" \
    eval 'tg -C "$GM" worktree add -q -b develop/develop_20260106 "$GW4" && write_env "$GW4" &&
        add_ip "$GW4" ai peripheral spi_wf && commit_all "$GW4" "feat: fixture"'
move_before "$GW4" "$GM" ai peripheral spi_wf
IPP_ENV=(PATH="$SHIM:$PATH" "IPP_FAIL_SRC=ip_projects/ai/peripheral/spi_wf")
MV_PARENTS_ALSO=3
ipp_direct "$GW4" spi_wf
IPP_ENV=()
ipp_show
if [[ $IPP_RC -eq 2 ]]; then report ok "worktree, failure at step 3: exit 2 (M6)"; else
    report fail "worktree, failure at step 3: exit 2 (M6)"; fi
expect_eq "  one line per step with its state (M6)" \
    "$(st 1 done; st 2 done; st 3 failed; st 4 not; st 5 not)" "$(step_lines)"
expect_eq "  after the steps: the consequence of steps 1 and 2, the committed lines, then the stop line (M6, SR-8001, SR-8101)" \
    "$(lines "$(l_after_hdl 1 src/hdl/ai/v_src/peripheral/spi_wf)" "$(l_after_hdl 2 src/hdl/ai/vhd_src/peripheral/spi_wf)" \
        "$L_YES" "$L_PUSHED" "$L_HIST" \
        "[ERROR] make ip-private stopped at step 3: nothing further was changed and nothing was moved back (see the steps above).")" \
    "$(awk 'f { print } /^\[(INFO|ERROR)\] Step 5 / { f = 1 }' "$TMP/ipp_out")"
move_check "worktree, failure at step 3: the HDL in the main checkout, the project and drivers in the worktree" "1 2"

# ============================================================
# Test Preflight (CR-3101)
# ============================================================
# common/scripts/test_preflight.sh: exit 0 for a plain directory;
# exit 1 with one [ERROR] line inside a git working tree or
# repository, and below a .git entry that git cannot use.

PF="$RTL_ROOT/common/scripts/test_preflight.sh"
pf() { PF_RC=0; "$PF" "$@" >"$TMP/pf_out" 2>&1 || PF_RC=$?; }
mkdir -p "$TMP/pf/plain/a" "$TMP/pf/badfile/t" "$TMP/pf/badlink/t" "$TMP/pf/emptydir/t"
printf 'not a git file\n' >"$TMP/pf/badfile/.git"
ln -s "$TMP/pf/missing" "$TMP/pf/badlink/.git"
mkdir -p "$TMP/pf/emptydir/.git"
ln -s "$TMP/pf/plain" "$TMP/pf/plain_link"
pf "$TMP/pf/plain/a"
expect_eq "preflight: a plain directory passes, no output (CR-3101)" "0|" "$PF_RC|$(cat "$TMP/pf_out")"
pf "$TMP/pf/plain_link"
expect_eq "preflight: a plain directory reached through a symbolic link passes (CR-3101)" "0|" "$PF_RC|$(cat "$TMP/pf_out")"
P_GIT="[ERROR] The temporary directory lies inside a git working tree or repository: set TMPDIR outside any."
mkdir -p "$F_MAIN/local/pf_tmp"
pf "$F_MAIN/local/pf_tmp"
expect_eq "preflight: inside a git working tree: refused (CR-3101)" "1|$P_GIT" "$PF_RC|$(cat "$TMP/pf_out")"
mkdir -p "$F_MAIN/.git/pf_tmp"
pf "$F_MAIN/.git/pf_tmp"
expect_eq "preflight: inside a .git directory: refused (CR-3101)" "1|$P_GIT" "$PF_RC|$(cat "$TMP/pf_out")"
for c in badfile badlink emptydir; do
    pf "$TMP/pf/$c/t"
    expect_eq "preflight: below a .git entry that git cannot use ($c): refused, the directory named (CR-3101)" \
        "1|[ERROR] The temporary directory lies below $TMP_P/pf/$c/, which holds a .git entry that git cannot use: set TMPDIR outside any git working tree or repository." \
        "$PF_RC|$(cat "$TMP/pf_out")"
done
pf
expect_eq "preflight: no argument: refused (CR-3101)" "1|[ERROR] Usage: test_preflight.sh <temporary directory>" \
    "$PF_RC|$(cat "$TMP/pf_out")"
# The suites that run make ip, lint, sim, packaging or this target
# call the shared preflight and keep no copy of the former check.
SUITES="test_create_project.sh test_lint.sh test_sim.sh test_package.sh test_encrypt.sh test_ip_private.sh"
expect_eq "preflight: each of the six suites calls test_preflight.sh once (CR-3101)" "1 1 1 1 1 1" \
    "$(for s in $SUITES; do grep -c '^"$SCRIPT_DIR/test_preflight.sh" "$TMP" || exit 1$' "$RTL_ROOT/common/scripts/$s"; done |
        tr '\n' ' ' | sed 's/ $//')"
expect_eq "preflight: none keeps its own git test of TMP (CR-3101)" "" \
    "$(for s in $SUITES; do grep -l 'git -C "$TMP" rev-parse --git-d[i]r' "$RTL_ROOT/common/scripts/$s"; done)"

# ============================================================
# Summary
# ============================================================

echo
echo "IP Private Test: $PASS passed, $FAIL failed, $SKIP not tested"
if (( FAIL > 0 )); then
    exit 1
fi
