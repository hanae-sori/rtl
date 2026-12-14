#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace Verilator Lint
# ============================================================
# Lints an IP project with Verilator --lint-only -Wall through
# common/scripts/run_verilator.sh. Called by common/make/ip.mk,
# which passes the inputs as environment variables, never as
# shell text:
#   LINT_ARG_PROJECT  Project directory
#                     (ip_projects/<kind>/<category>/<ip_name>).
#   LINT_ARG_SHARED   1 in the shared project of a category
#                     (PROJECT_NAME common), else empty; the
#                     project directory must be named common
#                     exactly when it is 1.
#   LINT_ARG_KIND     HDL_KIND of the project Makefile (private,
#                     import or ai). With ai, or in a project below
#                     ip_projects/ai/, no file and no include
#                     directory in src/hdl/private/ (of the workspace
#                     or of the main checkout) is accepted.
#   LINT_ARG_TOP      Top module (HDL_TOP; in a shared project the
#                     module, from the make command line).
#   LINT_ARG_FILES    .sv and .v files (HDL_FILES; in a shared
#                     project HDL_FILES_<module>).
#   LINT_ARG_DEFINES  NAME or NAME=VALUE defines (LINT_DEFINES).
#   LINT_ARG_INCDIRS  Include directories.
# Files and include directories must be inside the workspace;
# HDL files must not be symbolic links.
# In a linked worktree (git worktree add) a file or an include
# directory below src/hdl/private/ of the worktree is read in place
# from the same relative path below src/hdl/private/ of the main
# checkout (common/scripts/private_paths.sh, private_root.sh), and
# the run is refused when src/hdl/private/ of the worktree holds a
# file; the summary names such a file as the same run in the main
# checkout names it.
# Verilator runs in the project directory with relative paths
# (absolute ones for the files of the main checkout).
# Outputs (symbolic links are refused):
#   reports/lint/lint.log    Full log (local, not tracked).
#   reports/lint/SUMMARY.md  Summary (local, not tracked: the
#                            root .gitignore ignores the *.md of
#                            an IP project's reports/lint/). In a
#                            shared project
#                            reports/lint/<module>.md instead (a
#                            module named SUMMARY, in any letter
#                            case, is refused there).
# PASS: exit code 0 and no %Error line. Warnings never fail.
# Compatible with macOS Bash 3.2 and POSIX awk.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
RTL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"

# Lists are split on white space only, never expanded as patterns.
set -f

if [[ -z "${LINT_ARG_PROJECT:-}" ]]; then
    echo "Usage: run 'make lint' in an IP project (common/make/ip.mk sets LINT_ARG_*)."
    exit 1
fi

PROJECT_ARG="$LINT_ARG_PROJECT"
SHARED="${LINT_ARG_SHARED:-}"
KIND="${LINT_ARG_KIND:-}"
TOP="${LINT_ARG_TOP:-}"
DEFINES="${LINT_ARG_DEFINES:-}"
INCDIRS="${LINT_ARG_INCDIRS:-}"
set -- ${LINT_ARG_FILES:-}

PROJECT_DIR="$(cd -P -- "$PROJECT_ARG" 2>/dev/null && pwd -P)" ||
    { echo "[ERROR] Project directory not found: $PROJECT_ARG"; exit 1; }
# Only ip_projects/<kind>/<category>/<ip_name> (physical path) with
# a Makefile, never a hidden name.
IP_DIR_PATTERN='^[^/.][^/]*/[^/.][^/]*/[^/.][^/]*$'
IP_REL="${PROJECT_DIR#"$RTL_ROOT"/ip_projects/}"
if [[ "$IP_REL" == "$PROJECT_DIR" || ! "$IP_REL" =~ $IP_DIR_PATTERN ||
    ! -f "$PROJECT_DIR/Makefile" ]]; then
    echo "[ERROR] Not an IP project directory (ip_projects/<kind>/<category>/<ip_name>): $PROJECT_ARG"
    exit 1
fi
# The shared project of a category: PROJECT_NAME common and the
# place ip_projects/<kind>/<category>/common, both or neither.
if [[ "$SHARED" != "" && "$SHARED" != 1 ]]; then
    echo "[ERROR] Invalid LINT_ARG_SHARED: '$SHARED'"
    exit 1
fi
if [[ "${IP_REL##*/}" == common && "$SHARED" != 1 ||
      "${IP_REL##*/}" != common && "$SHARED" == 1 ]]; then
    echo "[ERROR] PROJECT_NAME of the project Makefile is common exactly in the shared project ip_projects/<kind>/<category>/common: $PROJECT_ARG"
    exit 1
fi
case "$KIND" in
    private|import|ai) ;;
    *) echo "[ERROR] Invalid LINT_ARG_KIND: '$KIND'"; exit 1 ;;
esac
cd "$PROJECT_DIR"

# Relative path from PROJECT_DIR to an absolute path.
rel_path() {
    local target="$1" base="$PROJECT_DIR" up=""
    while [[ "$target" != "$base" && "$target" != "$base"/* ]]; do
        base="${base%/*}"
        up="../$up"
    done
    if [[ "$target" == "$base" ]]; then
        printf '%s' "${up:-.}"
    else
        printf '%s%s' "$up" "${target#"$base"/}"
    fi
}

# Physical absolute path of an existing file or directory.
abs_path() {
    if [[ -d "$1" ]]; then
        (cd -P -- "$1" && pwd -P)
    else
        printf '%s/%s' "$(cd -P -- "$(dirname -- "$1")" && pwd -P)" "$(basename -- "$1")"
    fi
}

# True for an absolute path inside the workspace.
in_workspace() {
    [[ "$1" == "$RTL_ROOT" || "$1" == "$RTL_ROOT"/* ]]
}

# src/hdl/private/: the root that holds it, the ai rule (AI, AI_WHY,
# in_private) and, in a linked worktree, the redirection to the main
# checkout (private_redirect).
source "$SCRIPT_DIR/private_paths.sh"

# ============================================================
# Check Inputs
# ============================================================

if [[ -z "$TOP" ]]; then
    echo "[ERROR] HDL_TOP is not set in the project Makefile."
    exit 1
fi
if [[ ! "$TOP" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    echo "[ERROR] Invalid HDL_TOP: '$TOP'"
    exit 1
fi
if [[ "$SHARED" == 1 && "$(printf '%s' "$TOP" | LC_ALL=C tr 'A-Z' 'a-z')" == summary ]]; then
    echo "[ERROR] HDL_TOP '$TOP' is not allowed in a shared project: its summary would be reports/lint/SUMMARY.md."
    exit 1
fi

if [[ $# -eq 0 ]]; then
    if [[ "$SHARED" == 1 ]]; then
        echo "[ERROR] HDL_FILES_$TOP is empty or not set in the project Makefile."
    else
        echo "[ERROR] HDL_FILES is empty in the project Makefile."
    fi
    exit 1
fi

# FILES and INCDIR_LIST: the names of the summary; FILES_TOOL: the
# files that Verilator gets. They differ only for a file of the main
# checkout's private tree (linked worktree): Verilator gets its
# physical path, the summary the name that the same run in the main
# checkout shows.
FILES=()
FILES_TOOL=()
for f in "$@"; do
    if [[ "$f" != *.sv && "$f" != *.v ]]; then
        echo "[ERROR] HDL_FILES accepts only .sv and .v files: $f"
        exit 1
    fi
    if private_redirect file "$f"; then
        FILES+=("$(rel_path "$RTL_ROOT${PRIVATE_ABS#"$PRIVATE_ROOT"}")")
        FILES_TOOL+=("$PRIVATE_ABS")
        continue
    fi
    # Its physical location could be outside the workspace.
    if [[ -L "$f" ]]; then
        echo "[ERROR] HDL file must not be a symbolic link: $f"
        exit 1
    fi
    if [[ ! -f "$f" ]]; then
        echo "[ERROR] HDL file not found: $f"
        exit 1
    fi
    abs="$(abs_path "$f")"
    if ! in_workspace "$abs"; then
        echo "[ERROR] HDL file outside the workspace: $f"
        exit 1
    fi
    if [[ -n "$AI" ]] && in_private "$abs"; then
        echo "[ERROR] HDL_FILES of a project $AI_WHY must not name a file below src/hdl/private/: $f"
        exit 1
    fi
    rel="$(rel_path "$abs")"
    # Verilator would read such a name as an option or plusarg.
    if [[ "$rel" == [-+]* ]]; then
        echo "[ERROR] HDL file path must not start with '-' or '+': $rel"
        exit 1
    fi
    FILES+=("$rel")
    FILES_TOOL+=("$rel")
done

VL_ARGS=(--lint-only -Wall -Wno-fatal)

DEFINE_LIST=""
for d in $DEFINES; do
    if [[ ! "$d" =~ ^[A-Za-z_][A-Za-z0-9_]*(=[A-Za-z0-9_]+)?$ ]]; then
        echo "[ERROR] Invalid define in LINT_DEFINES: '$d' (use NAME or NAME=VALUE)"
        exit 1
    fi
    VL_ARGS+=("+define+$d")
    DEFINE_LIST="$DEFINE_LIST $d"
done

INCDIR_LIST=()
for i in $INCDIRS; do
    if private_redirect dir "$i"; then
        INCDIR_LIST+=("$(rel_path "$RTL_ROOT${PRIVATE_ABS#"$PRIVATE_ROOT"}")")
        VL_ARGS+=("+incdir+$PRIVATE_ABS")
        continue
    fi
    if [[ ! -d "$i" ]]; then
        echo "[ERROR] Include directory not found: $i"
        exit 1
    fi
    abs="$(abs_path "$i")"
    if ! in_workspace "$abs"; then
        echo "[ERROR] Include directory outside the workspace: $i"
        exit 1
    fi
    if [[ -n "$AI" ]] && in_private "$abs"; then
        echo "[ERROR] Include directory of a project $AI_WHY must not be in src/hdl/private/: $i"
        exit 1
    fi
    rel="$(rel_path "$abs")"
    INCDIR_LIST+=("$rel")
    VL_ARGS+=("+incdir+$rel")
done

VL_ARGS+=(--top-module "$TOP" "${FILES_TOOL[@]}")

REPORT_DIR="reports/lint"
LOG="$REPORT_DIR/lint.log"
SUMMARY="$REPORT_DIR/SUMMARY.md"
if [[ "$SHARED" == 1 ]]; then
    SUMMARY="$REPORT_DIR/$TOP.md"
fi
SUMMARY_NAME="${SUMMARY##*/}"

# Outputs stay inside the project: no symbolic links.
for p in reports "$REPORT_DIR" "$LOG" "$SUMMARY"; do
    if [[ -L "$p" ]]; then
        echo "[ERROR] Lint output must not be a symbolic link: $p"
        exit 1
    fi
done

# User name for the summary check (fail closed without it).
USER_NAME="$(id -un 2>/dev/null || true)"
if [[ -z "$USER_NAME" ]]; then
    echo "[ERROR] Cannot get the user name (id -un) for the $SUMMARY_NAME check. reports/lint/ is unchanged."
    exit 1
fi

# ============================================================
# Check Verilator
# ============================================================
# reports/lint/ is not touched before Verilator is available.

if ! VERSION="$("$SCRIPT_DIR/run_verilator.sh" --version 2>&1)"; then
    printf '%s\n' "$VERSION"
    echo "[ERROR] Verilator is not available. reports/lint/ is unchanged."
    exit 1
fi
# Locale or tool warnings may come first: take the version line.
VERSION="$(printf '%s\n' "$VERSION" | awk '/^Verilator / && !found { gsub(/\r/, ""); print; found = 1 }')"
if [[ -z "$VERSION" ]]; then
    echo "[ERROR] No 'Verilator ' line in the --version output. reports/lint/ is unchanged."
    exit 1
fi

# ============================================================
# Run Verilator
# ============================================================

VL="$(rel_path "$SCRIPT_DIR/run_verilator.sh")"

mkdir -p "$REPORT_DIR"

echo "[INFO] Linting $TOP (${#FILES[@]} files) in $PROJECT_DIR"
# A new file: a hard-linked lint.log is not written through.
rm -f "$LOG"
echo "CMD: $VL ${VL_ARGS[*]}" > "$LOG"
rc=0
"$VL" "${VL_ARGS[@]}" >> "$LOG" 2>&1 || rc=$?
echo "EXIT: $rc" >> "$LOG"

# ============================================================
# Parse Log
# ============================================================
# One record per %Warning / %Error header line (continuation
# lines are dropped): kind, type, file, line, col, message.
# Absolute workspace and home paths are masked.

TAB="$(printf '\t')"

# Home directory, normalized and physical.
HOME_L=""
HOME_P=""
if [[ -n "${HOME:-}" && -d "$HOME" ]]; then
    HOME_L="$(cd "$HOME" && pwd -L)"
    HOME_P="$(cd "$HOME" && pwd -P)"
fi

# The private tree of the main checkout (linked worktree, only when a
# file or an include directory was read there) is named as the same
# run in the main checkout names it.
PRIV_SHOW=""
if [[ -n "$PRIVATE_MAIN" ]]; then
    PRIV_SHOW="$(rel_path "$RTL_ROOT${PRIVATE_MAIN#"$PRIVATE_ROOT"}")"
fi

PARSED="$(LINT_PROJ="$PROJECT_DIR" LINT_ROOT="$RTL_ROOT" \
    LINT_PRIV="$PRIVATE_MAIN" LINT_PRIV_SHOW="$PRIV_SHOW" \
    LINT_HOME_P="$HOME_P" LINT_HOME_L="$HOME_L" awk -v OFS="$TAB" '
# Replaces a path prefix only where the path continues with "/" or
# the text ends (not "/ws2", "/ws+old", "/ws copy" for "/ws": those
# stay absolute and fail closed).
function repl(s, from, to,   i, n, c, out) {
    n = length(from)
    if (n < 2) return s
    out = ""
    while ((i = index(s, from)) > 0) {
        c = substr(s, i + n, 1)
        if (c == "" || c == "/") out = out substr(s, 1, i - 1) to
        else out = out substr(s, 1, i + n - 1)
        s = substr(s, i + n)
    }
    return out s
}
function mask(s) {
    s = repl(s, ENVIRON["LINT_PROJ"], ".")
    s = repl(s, ENVIRON["LINT_ROOT"], "<RTL_ROOT>")
    s = repl(s, ENVIRON["LINT_PRIV"], ENVIRON["LINT_PRIV_SHOW"])
    s = repl(s, ENVIRON["LINT_HOME_P"], "~")
    s = repl(s, ENVIRON["LINT_HOME_L"], "~")
    return repl(s, ENVIRON["HOME"], "~")
}
/^%(Warning|Error)/ {
    if ($0 ~ /^%Error: (Exiting due to|Cannot continue)/) next
    kind = ($0 ~ /^%Warning/) ? "W" : "E"
    i = index($0, ": ")
    if (i == 0) { tag = substr($0, 2); rest = "" }
    else { tag = substr($0, 2, i - 2); rest = substr($0, i + 2) }
    j = index(tag, "-")
    type = j ? substr(tag, j + 1) : "-"
    file = "-"; line = 0; col = 0
    if (match(rest, /^[^ :]+:[0-9]+:[0-9]+: /)) {
        split(substr(rest, 1, RLENGTH - 2), a, ":")
        file = a[1]; line = a[2]; col = a[3]
        rest = substr(rest, RLENGTH + 1)
    }
    print kind, type, mask(file), line, col, mask(rest)
}' "$LOG")"

count() { printf '%s\n' "$PARSED" | grep -c "^$1$TAB" || true; }
ERRORS="$(count E)"
WARNINGS="$(count W)"

RESULT=PASS
if [[ "$rc" -ne 0 || "$ERRORS" -ne 0 ]]; then
    RESULT=FAIL
fi

# Count table of one record column: "| value | count |".
count_table() {
    printf '%s\n' "$PARSED" | awk -F"$TAB" -v k="$1" '$1 == "W" { print $k }' |
        LC_ALL=C sort | uniq -c | awk '{ print "| " $2 " | " $1 " |" }'
}

# One line per record of a kind, sorted by type, file, line, col.
record_lines() {
    printf '%s\n' "$PARSED" | awk -F"$TAB" -v k="$1" '$1 == k' |
        LC_ALL=C sort -t "$TAB" -k2,2 -k3,3 -k4,4n -k5,5n |
        awk -F"$TAB" '{
            loc = ($3 == "-") ? "-" : $3 ":" $4 ":" $5
            print $2 " | " loc " | " $6
        }'
}

# ============================================================
# Write Summary
# ============================================================
# Written to a temporary file and moved into place only when it
# holds no absolute path, no path outside the workspace, and no
# user name (fail closed).

# Temporary files left by a killed run.
set +f
rm -f -- "$REPORT_DIR/.$SUMMARY_NAME".??????
set -f
SUMMARY_TMP="$(mktemp "$REPORT_DIR/.$SUMMARY_NAME.XXXXXX")"
trap 'rm -f "$SUMMARY_TMP"' EXIT

{
    echo "# Lint Summary: $(basename -- "$PROJECT_DIR")"
    echo ""
    echo "Generated by \`make lint\` (common/scripts/run_lint.sh)."
    echo "The full log reports/lint/lint.log stays local."
    echo ""
    echo "- Result   : $RESULT"
    echo "- Date     : $(date +%Y-%m-%d)"
    echo "- Tool     : $VERSION"
    echo "- Options  : --lint-only -Wall -Wno-fatal"
    echo "- Top      : $TOP"
    echo "- Defines  :${DEFINE_LIST:- (none)}"
    echo "- Exit     : $rc"
    echo "- Errors   : $ERRORS"
    echo "- Warnings : $WARNINGS"
    echo ""
    echo "## Files"
    echo ""
    for f in "${FILES[@]}"; do
        echo "- $f"
    done
    echo ""
    echo "Include directories:"
    echo ""
    for i in ${INCDIR_LIST[@]+"${INCDIR_LIST[@]}"}; do
        echo "- $i"
    done
    echo ""
    echo "## Warnings by Type"
    echo ""
    echo "| Type | Count |"
    echo "|---|---|"
    count_table 2
    echo ""
    echo "## Warnings by File"
    echo ""
    echo "| File | Count |"
    echo "|---|---|"
    count_table 3
    echo ""
    echo "## Warnings"
    echo ""
    echo "TYPE | file:line:col | message"
    echo ""
    echo '~~~text'
    record_lines W
    echo '~~~'
    if [[ "$ERRORS" -ne 0 ]]; then
        echo ""
        echo "## Errors"
        echo ""
        echo '~~~text'
        record_lines E
        echo '~~~'
    fi
} > "$SUMMARY_TMP"

fail_closed() {
    echo "[ERROR] $SUMMARY_NAME not written: it would contain $1."
    echo "[ERROR] Check $PROJECT_DIR/$LOG. $SUMMARY is unchanged."
    exit 1
}

# Path tokens of the record file and message fields must stay
# inside RTL_ROOT: a home path ("~", "~/..." : the home directory is
# outside the workspace once masked) fails; "<RTL_ROOT>/..." starts
# at depth 0, a relative path at depth 4
# (ip_projects/<kind>/<category>/<ip_name>);
# a ".." below depth 0 fails. Absolute paths are left to the scan.
OUTSIDE="$(printf '%s\n' "$PARSED" | awk -F"$TAB" '
function outside(s,   n, t, k, m, c, d, j) {
    n = split(s, t, /[^A-Za-z0-9_.~\/<>-]+/)
    for (k = 1; k <= n; k++) {
        sub(/^-[IyFfv]/, "", t[k])
        if (t[k] == "~" || substr(t[k], 1, 2) == "~/") return 1
        if (substr(t[k], 1, 1) == "/") continue
        d = 4
        if (substr(t[k], 1, 10) == "<RTL_ROOT>") { d = 0; t[k] = substr(t[k], 11) }
        m = split(t[k], c, "/")
        for (j = 1; j <= m; j++) {
            if (c[j] == "..") d--
            else if (c[j] != "" && c[j] != ".") d++
            if (d < 0) return 1
        }
    }
    return 0
}
outside($3) || outside($6) { found = 1 }
END { if (found) print "outside" }')"
if [[ -n "$OUTSIDE" ]]; then
    fail_closed "a path outside the workspace"
fi
# Existing record files resolved physically (a symbolic link to a
# directory followed by "..").
while IFS= read -r f; do
    case "$f" in "<RTL_ROOT>"*) f="$RTL_ROOT${f#"<RTL_ROOT>"}" ;; esac
    if [[ -n "$f" && -e "$f" ]] && ! in_workspace "$(abs_path "$f")"; then
        fail_closed "a path outside the workspace"
    fi
done <<EOF
$(printf '%s\n' "$PARSED" | awk -F"$TAB" '$3 != "-" { print $3 }' | LC_ALL=C sort -u)
EOF

# Absolute paths: any "/" followed by a path character that does
# not continue a relative path, after https URLs and the masks are
# removed. Only grep status 1 (no match) is clean.
SCAN="$(sed -e 's#https\{0,1\}://[^[:space:]]*##g' \
    -e 's#<RTL_ROOT>/##g' -e 's#~/##g' "$SUMMARY_TMP")"
st=0
printf '%s\n' "$SCAN" |
    LC_ALL=C grep -E "(^|[^A-Za-z0-9_.~-]|-[IyFfv])/+[^[:space:]'\"*)]" >/dev/null || st=$?
if [[ $st -ne 1 ]]; then
    fail_closed "an absolute path"
fi
st=0
grep -qiwF -- "$USER_NAME" "$SUMMARY_TMP" || st=$?
if [[ $st -ne 1 ]]; then
    fail_closed "the user name"
fi
chmod 644 "$SUMMARY_TMP"
mv -f "$SUMMARY_TMP" "$SUMMARY"

echo "[INFO] Log    : $PROJECT_DIR/$LOG"
echo "[INFO] Summary: $PROJECT_DIR/$SUMMARY"
if [[ "$RESULT" == PASS ]]; then
    echo "[INFO] Lint PASS: $ERRORS errors, $WARNINGS warnings."
    exit 0
fi
grep '^%Error' "$LOG" || true
echo "[ERROR] Lint FAIL: $ERRORS errors, $WARNINGS warnings, Verilator exit $rc."
exit 1
