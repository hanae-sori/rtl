#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace Project Generator
# ============================================================
# Creates a project from common/templates/<template>/ and
# replaces @KEY@ placeholders (NAME, TYPE, BOARD, PART, KIND,
# CATEGORY).
# The project is assembled in a temporary directory and moved
# into place only when complete. Existing projects are never
# overwritten. Compatible with macOS Bash 3.2.
#
# Usage:
#   create_project.sh ip <name> <fpga_part> <category> [kind] "" [<enc>] [<step>]
#   create_project.sh project <name> <board> "" "" [<local>]
#
# ip      : ip_projects/<kind>/<category>/<name>/, and in the
#           workspace source tree
#           src/hdl/<kind>/v_src/<category>/<name>/include/,
#           src/hdl/<kind>/vhd_src/<category>/<name>/ and
#           src/fw/<kind>/<category>/<name>/common/ and standalone/
#           (pynq/ and linux/ are created by hand). An empty
#           fpga_part selects the default part. category: one of the
#           names that common/scripts/hdl_categories.sh accepts from
#           common/scripts/hdl_categories.conf (required, exact);
#           kind: private (default), import, ai. A name that exists
#           as an IP project below any kind and category, or at the
#           former place ip_projects/<name>/, is refused. A notice
#           says what is uploaded: private the project and drivers,
#           never the HDL; ai everything; import everything with the
#           next commit when the name is in the import list
#           common/scripts/upload_imports.conf (read through
#           upload_list.sh; a refused list stops the run), else
#           nothing until it is. A name that upload_list.sh refuses
#           (for example upper case letters, non-ASCII letters
#           where the locale lets the name check accept them, or a
#           reserved name of the tree) can be in neither upload list:
#           a warning says so, for the release list with every kind
#           and for the import list with import.
#           The name 'common' (exactly in lower case) creates the
#           shared project of the kind and category,
#           ip_projects/<kind>/<category>/common/, for the modules
#           shared by the IPs of that category: one per kind and
#           category, from the IP template without package/ and with
#           the Makefile and README.md of
#           common/templates/ip_project_common/, with
#           src/hdl/<kind>/v_src/<category>/common/include/ and
#           src/hdl/<kind>/vhd_src/<category>/common/ and no src/fw/
#           directory. It is checked against that place only, and it
#           never blocks another IP name. 'common' in another letter
#           case and 'rtl_common' (any letter case) are reserved.
#           kind private in a linked worktree (git worktree add): the
#           HDL directories src/hdl/private/{v_src,vhd_src}/<category>/<name>/
#           are created in the main checkout, the working tree that
#           holds the private code (private_root.sh, which must answer,
#           else nothing is created); the project and the drivers in
#           this worktree. An existing directory of either name there is
#           left untouched, as in the main checkout, and the output names
#           the directories with their absolute paths. A symbolic link at
#           a directory of the path below the main checkout's root to an
#           HDL directory that is to be created (src, src/hdl,
#           src/hdl/private, the language directory, the category)
#           stops the run before anything is created.
#           An existing project of the same kind and category is
#           continued: the missing source directories are created, and
#           no existing file changes except the wrapper; a part (PART)
#           or an enc (ENC) that differs from the project refuses the
#           run before any change (without PART, a part that cannot be
#           read is shown as unknown). Then the top wrapper
#           <name>_wrapper.v is generated new (ip_wrapper.sh, which
#           runs make_wrapper.sh): for the kind private from the top
#           information u_<name>_top.conf of the encrypted results
#           named by ENC_IPS of the project Makefile (enc:
#           "<category>/<name> ...", written there at creation; default
#           <category>/<name>, refused for a name that make encryption
#           does not take) into the project's src/hdl/enc/v_src/; for
#           ai and import from the sources with
#           common/tcl/hdl_top_info.tcl (Vivado) into
#           src/hdl/<kind>/v_src/<category>/<name>/. A symbolic link on
#           the way from the workspace root to that directory, and a
#           file of the wrapper's name that make ip did not generate,
#           stop the run before any change. When the inputs are not
#           there yet, the run says what to do and ends with exit 0
#           without a wrapper; when the wrapper step fails on what is
#           there, it ends with exit 1 after the rest of the run (Top
#           wrapper below). step: empty (up
#           to the wrapper, and a line that the build step, packaging
#           and release, is NOT IMPLEMENTED), wrapper (up to the
#           wrapper); build is refused (NOT IMPLEMENTED). enc and step
#           are refused for the shared project, enc for ai and import.
#           A shared project (name common) that exists stops the run.
# project : projects/<name>/ and src/app/<name>/. With local 1 the
#           project stays local: its name is added to the local list
#           common/scripts/local_projects.conf (read through
#           upload_list.sh) and the upload list block of the root
#           .gitignore is rewritten (git_workflow.sh upload-list)
#           before the project is created, so that neither directory
#           is uploaded. A name that is in the list already is
#           created as a local project without it. In a git
#           workspace a name is added only on a branch other than
#           main and master: the list and .gitignore are tracked
#           files, committed with the next make git-commit. A
#           local project is refused when git tracks a file below
#           one of its two directories, and a listed name when the
#           block does not ignore them.
# An existing source directory is left untouched (nothing is added
# below it) and reported. A failed run removes what it created,
# except a source directory that got other content meanwhile: it
# stays and is named in a warning; it also puts the local list and
# .gitignore back as they were.

# Names are compared as they are written, whatever shell options
# the environment brings (BASHOPTS).
shopt -u nocasematch

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# The rules of the names of encrypted results (enc_name_ok,
# enc_entry_check).
source "$SCRIPT_DIR/enc_names.sh"

TYPE="${1:-}"
NAME="${2:-}"
OPTION="${3:-}"
CATEGORY="${4:-}"
KIND="${5:-}"
LOCAL="${6:-}"
ENC="${7:-}"
STEP="${8:-}"

DEFAULT_IP_PART="xc7z020clg484-1"
# The kinds, also listed in check_hdl_tree.sh, common/make/ip.mk,
# hdl_categories.sh (reserved names) and git_workflow.sh
# (IP_PATTERN; import and ai are the tracked kinds of its
# READABLE_PATTERN).
KINDS=(private import ai)
CATEGORY_READER="$SCRIPT_DIR/hdl_categories.sh"
UPLOAD_READER="$SCRIPT_DIR/upload_list.sh"
UPLOAD_IMPORTS_FILE="common/scripts/upload_imports.conf"
UPLOAD_RELEASES_FILE="common/scripts/upload_releases.conf"
LOCAL_PROJECTS_FILE="common/scripts/local_projects.conf"

# Pathspec modes of the caller would make git check-ignore fail;
# the check below uses the default mode.
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS \
    GIT_ICASE_PATHSPECS

die() { echo "[ERROR] $*"; exit 1; }

usage() {
    echo "Usage: make ip NAME=<name> CATEGORY=<category> [KIND=<kind>] [PART=<fpga_part>]"
    echo "               [ENC=\"<category>/<name> ...\"] [STEP=wrapper]"
    echo "       make project NAME=<name> BOARD=<board> [LOCAL=1]"
    exit 1
}

# Categories of the workspace src/hdl: the names that
# common/scripts/hdl_categories.sh, the only reader of
# common/scripts/hdl_categories.conf, accepts. When it refuses the
# list (its [ERROR] line names the reason), the run stops.
CATEGORIES=()
read_categories() {
    local list line
    list="$("$CATEGORY_READER")" || exit 1
    while IFS= read -r line; do
        CATEGORIES+=("$line")
    done <<< "$list"
}

# Prints the allowed values after an error line.
list_values() {
    printf '  %s\n' "$@"
}

lower() { printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z'; }

# enc_entries <text> <what>: checks a list of <category>/<name> entries
# (ENC of the command line, ENC_IPS of a project Makefile) and sets
# ENTRIES to them, one space between them. <category>: a name of the
# category list; <name>: the rule of NAME of make encryption
# (enc_name_ok of enc_names.sh): a letter, then letters, digits, _, and
# no reserved name of the tree in any letter case. No entry twice
# (letter case ignored).
ENC_CHARS="abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_/ "$'\t'
ENTRIES=""
enc_entries() {
    local text="$1" what="$2" entry value list status seen=" " words=()
    ENTRIES=""
    if [[ "$text" == *[!"$ENC_CHARS"]* ]]; then
        die "$what holds a character other than A-Z a-z 0-9 _ / and blanks; nothing was changed."
    fi
    list="$(printf '%s\n' "${CATEGORIES[@]}")"
    read -r -a words <<< "$text"
    for entry in ${words[@]+"${words[@]}"}; do
        status=0
        enc_entry_check "$entry" "$list" || status=$?
        case "$status" in
            0) ;;
            2)
                echo "[ERROR] $what: unknown category '${entry%%/*}' in '$entry'. Allowed categories:"
                list_values "${CATEGORIES[@]}"
                exit 1 ;;
            3) die "$what: '$entry': ${entry#*/} is not a name that make encryption takes (a letter, then letters, digits, _; no reserved name of the tree); nothing was changed." ;;
            *) die "$what: '$entry' is not <category>/<name>; nothing was changed." ;;
        esac
        value="$(lower "$entry")"
        if [[ "$seen" == *" $value "* ]]; then
            die "$what names '$entry' twice; nothing was changed."
        fi
        seen="$seen$value "
        ENTRIES="${ENTRIES:+$ENTRIES }$entry"
    done
}

# makefile_value <Makefile> <variable>: reads the definitions of a
# variable in the text of a project Makefile (make is not run). MK_DEFS:
# the number of lines that define it (any assignment operator, also
# after export or override); MK_PLAIN is 1 and MK_VALUE its value (a
# comment and the blanks around it removed) when there is one such
# line and it is plain: '<variable> := <value>' or '<variable> =
# <value>' without $ or a continuation.
makefile_value() {
    local file="$1" var="$2" defs status=0
    MK_DEFS=0
    MK_VALUE=""
    MK_PLAIN=""
    defs="$(grep -E "^[[:blank:]]*((export|override)[[:blank:]]+)*$var[[:blank:]]*(:::|::|[:?+!])?=" "$file")" || status=$?
    case "$status" in
        0) ;;
        1) return 0 ;;
        *) die "Cannot read ${file#"$RTL_ROOT"/}; nothing was changed." ;;
    esac
    MK_DEFS="$(printf '%s\n' "$defs" | grep -c .)" || MK_DEFS=0
    [[ "$MK_DEFS" == 1 && "$defs" =~ ^$var[[:blank:]]*:?=(.*)$ ]] || return 0
    MK_VALUE="${BASH_REMATCH[1]%%#*}"
    if [[ "$MK_VALUE" == *'$'* || "$MK_VALUE" == *\\* ]]; then
        MK_VALUE=""
        return 0
    fi
    MK_VALUE="${MK_VALUE#"${MK_VALUE%%[![:blank:]]*}"}"
    MK_VALUE="${MK_VALUE%"${MK_VALUE##*[![:blank:]]}"}"
    MK_PLAIN=1
}

# read_project: the settings of an existing IP project that make ip
# continues: its part (vivado/config.tcl), ENC_IPS (private) or
# HDL_TOP (ai, import) of its Makefile. A part or an ENC that differs
# from the project, and settings it cannot read, refuse the run before
# any change; without PART, a part that cannot be read is shown as
# unknown.
read_project() {
    local lines proj_part
    if [[ -L "$DEST" || ! -d "$DEST" || -L "$DEST/Makefile" || ! -f "$DEST/Makefile" ]]; then
        die "Project already exists: ${DEST#"$RTL_ROOT"/} is not an IP project that make ip can continue (no regular Makefile); nothing was changed."
    fi
    lines="$(grep -E '^[[:blank:]]*set[[:blank:]]+FPGA_PART([[:blank:]]|$)' "$DEST/vivado/config.tcl" 2>/dev/null)" ||
        lines=""
    if [[ "$lines" =~ ^set\ FPGA_PART[[:blank:]]+([A-Za-z0-9][A-Za-z0-9-]*)[[:blank:]]*$ ]]; then
        proj_part="${BASH_REMATCH[1]}"
    elif [[ -n "$OPTION" ]]; then
        die "Cannot tell the FPGA part of the project (one line 'set FPGA_PART <part>' in ${DEST#"$RTL_ROOT"/}/vivado/config.tcl); nothing was changed."
    else
        proj_part="unknown"
    fi
    if [[ -n "$OPTION" && "$OPTION" != "$proj_part" ]]; then
        die "PART=$OPTION differs from the FPGA part of the project ($proj_part): make ip changes no setting of an existing project; nothing was changed."
    fi
    PART="$proj_part"
    if [[ "$KIND" == private ]]; then
        makefile_value "$DEST/Makefile" ENC_IPS
        if [[ "$MK_DEFS" == 0 || ( -n "$MK_PLAIN" && -z "$MK_VALUE" ) ]]; then
            enc_name_ok "$NAME" ||
                die "${DEST#"$RTL_ROOT"/}/Makefile names no ENC_IPS, and the IP name $NAME cannot name encrypted results (a letter, then letters, digits, _; no reserved name of the tree): add the line 'ENC_IPS := $CATEGORY/<name>' with the name of the results of make encryption; nothing was changed."
            ENC_IPS="$CATEGORY/$NAME"
            ENC_NOTE="[INFO] The project Makefile names no ENC_IPS: the encrypted results are taken from $ENC_IPS."
        elif [[ -n "$MK_PLAIN" ]]; then
            enc_entries "$MK_VALUE" "ENC_IPS of ${DEST#"$RTL_ROOT"/}/Makefile"
            ENC_IPS="$ENTRIES"
        else
            die "ENC_IPS of ${DEST#"$RTL_ROOT"/}/Makefile is not one plain line 'ENC_IPS := <category>/<name> ...'; nothing was changed."
        fi
        if [[ -n "$ENC" && "$ENC" != "$ENC_IPS" ]]; then
            die "ENC=\"$ENC\" differs from ENC_IPS of the project ($ENC_IPS): make ip changes no setting of an existing project; edit ENC_IPS in its Makefile, or leave ENC out; nothing was changed."
        fi
    else
        # WRAP_TOP - : HDL_TOP is not one plain line (the wrapper step
        # fails on it).
        makefile_value "$DEST/Makefile" HDL_TOP
        if [[ -n "$MK_PLAIN" && "$MK_VALUE" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
            WRAP_TOP="$MK_VALUE"
        elif [[ "$MK_DEFS" != 0 && ! ( -n "$MK_PLAIN" && -z "$MK_VALUE" ) ]]; then
            WRAP_TOP=-
        fi
    fi
}

# ============================================================
# Top wrapper
# ============================================================
# After the project and its source directories: the top wrapper
# <name>_wrapper.v (WRAP_FILE), made by ip_wrapper.sh (make_wrapper.sh
# generates its text) from the top information of the IP. When
# something is simply not there yet (no sources, no encrypted results
# of an entry, no top information file, Vivado disabled), the step says
# why and what to do, makes no wrapper, and the run ends with exit 0.
# When the step fails on what is there (a refused or doubled top
# information file, a symbolic link, a name clash, a failed tool run),
# it says why with an [ERROR] line and makes no wrapper (ip_wrapper.sh
# exit 1); the run does the rest and ends with exit 1 after a last line
# that says that the project itself was created or continued
# (WRAP_FAILED). A wrapper made before is left as it is in both cases.
WRAP_FAILED=""

# shown_path <path>: relative to the workspace root below it, else
# absolute.
shown_path() {
    case "$1" in
        "$RTL_ROOT"/*) printf '%s' "${1#"$RTL_ROOT"/}" ;;
        *) printf '%s' "$1" ;;
    esac
}

# The make ip command that generates the wrapper again.
wrapper_command() {
    local cmd="make ip NAME=$NAME CATEGORY=$CATEGORY"
    if [[ "$KIND" != private ]]; then
        cmd="$cmd KIND=$KIND"
    fi
    printf '%s STEP=wrapper' "$cmd"
}

# Workspace source directories are created before the install.
# SRC_DIRS: the directories that this run created, deepest first;
# SRC_FILES: the .gitkeep files that it wrote. On a failure before
# the install the files are removed and the directories removed
# with rmdir (never rm -rf below src/). SRC_INFO: messages, printed
# after the install.
SRC_DIRS=()
SRC_FILES=()
SRC_INFO=()

# Creates a directory (path relative to the base directory) and its
# missing parents one by one, recording each in SRC_DIRS.
# Args: base directory, path.
make_dirs() {
    local base="$1" d="$2" missing=()
    while [[ ! -e "$base/$d" && ! -L "$base/$d" ]]; do
        missing=("$d" ${missing[@]+"${missing[@]}"})
        [[ "$d" == */* ]] || break
        d="${d%/*}"
    done
    for d in ${missing[@]+"${missing[@]}"}; do
        mkdir "$base/$d" || return 1
        SRC_DIRS=("$base/$d" ${SRC_DIRS[@]+"${SRC_DIRS[@]}"})
    done
}

# Creates a workspace source directory with a .gitkeep file in
# each listed subdirectory ('.' for the directory itself), or
# records an existing one and leaves it untouched. Below the main
# checkout (base other than RTL_ROOT: private HDL of a linked
# worktree) the messages name the absolute path.
# Args: base directory (RTL_ROOT or HDL_BASE), path relative to it,
# subdirectories.
make_src_dir() {
    local base="$1" dir="$2" sub path where="$2/"
    shift 2
    if [[ "$base" != "$RTL_ROOT" ]]; then
        where="$base/$dir/"
    fi
    if [[ -e "$base/$dir" || -L "$base/$dir" ]]; then
        if [[ "$base" != "$RTL_ROOT" ]]; then
            SRC_INFO+=("[INFO] Source directory exists in the main checkout, left untouched: $where")
        else
            SRC_INFO+=("[INFO] Source directory exists, left untouched: $dir/")
        fi
        return 0
    fi
    for sub in "$@"; do
        path="$dir"
        if [[ "$sub" != . ]]; then
            path="$dir/$sub"
        fi
        { make_dirs "$base" "$path" && : > "$base/$path/.gitkeep"; } ||
            die "Cannot create source directory: $where"
        SRC_FILES+=("$base/$path/.gitkeep")
    done
    if [[ "$base" != "$RTL_ROOT" ]]; then
        SRC_INFO+=("[INFO] Source directory created in the main checkout: $where")
    else
        SRC_INFO+=("[INFO] Source directory created: $dir/")
    fi
}

list_boards() {
    local file
    for file in "$RTL_ROOT"/boards/*/*/config.tcl; do
        [[ -f "$file" ]] || continue
        file="${file%/config.tcl}"
        echo "  ${file##*/}"
    done
}

# ============================================================
# Argument validation
# ============================================================

if [[ ! "$NAME" =~ ^[a-zA-Z][a-zA-Z0-9_]*$ ]]; then
    echo "[ERROR] Invalid project name: '$NAME'"
    usage
fi

BOARD=""
PART=""
# SHARED: 1 for the shared project of a kind and category
# (NAME=common); OVERLAY: its template files that replace those of
# the IP template.
SHARED=""
OVERLAY=""
# EXISTING: 1 when make ip continues the existing project of the IP.
# ENC_IPS (private) and WRAP_TOP (ai, import): where the top wrapper
# takes its top from (set below for an IP).
EXISTING=""
ENC_NOTE=""
ENC_IPS=""
WRAP_TOP=""

case "$TYPE" in
    ip)
        # Reserved names, any letter case (case-insensitive file
        # systems): common in lower case names the shared project of
        # a category, in another letter case it is refused;
        # rtl_common because the root .gitignore ignores
        # ip_projects/rtl_common/ as a whole.
        case "$(printf '%s' "$NAME" | LC_ALL=C tr 'A-Z' 'a-z')" in
            common)
                [[ "$NAME" == common ]] ||
                    die "Reserved IP name: '$NAME' (common, in lower case, names the shared project of a category)."
                SHARED=1 ;;
            rtl_common)
                die "Reserved IP name: '$NAME' (ip_projects/rtl_common/ is the former place of the shared code and is never tracked)." ;;
        esac
        # Category and kind: exact names (lower case).
        read_categories
        if [[ -z "$CATEGORY" ]]; then
            echo "[ERROR] CATEGORY is required. Allowed categories:"
            list_values "${CATEGORIES[@]}"
            usage
        fi
        found=""
        for value in "${CATEGORIES[@]}"; do
            if [[ "$CATEGORY" == "$value" ]]; then
                found=1
            fi
        done
        if [[ -z "$found" ]]; then
            echo "[ERROR] Unknown CATEGORY: '$CATEGORY'. Allowed categories:"
            list_values "${CATEGORIES[@]}"
            exit 1
        fi
        KIND="${KIND:-private}"
        found=""
        for value in "${KINDS[@]}"; do
            if [[ "$KIND" == "$value" ]]; then
                found=1
            fi
        done
        if [[ -z "$found" ]]; then
            echo "[ERROR] Unknown KIND: '$KIND'. Allowed kinds (default: private):"
            list_values "${KINDS[@]}"
            exit 1
        fi
        # STEP: make ip runs up to the top wrapper of the IP; STEP=wrapper
        # ends there, without STEP a line says that the build step
        # (packaging and release) is NOT IMPLEMENTED.
        case "$STEP" in
            ""|wrapper) ;;
            build) die "STEP=build: the build step of make ip (packaging and release) is NOT IMPLEMENTED; nothing was changed." ;;
            *)
                echo "[ERROR] Unknown STEP: '$STEP'. Allowed: wrapper (build: NOT IMPLEMENTED)"
                exit 1 ;;
        esac
        # ENC: the directories of the encrypted results of a private IP,
        # <category>/<name> below src/hdl/enc/{v_src,vhd_src}/, the
        # first one with the top (ENC_IPS of the project Makefile).
        enc_entries "$ENC" ENC
        ENC="$ENTRIES"
        if [[ -n "$SHARED" && -n "$ENC$STEP" ]]; then
            die "ENC and STEP apply to an IP, not to the shared project of a category (NAME=common); nothing was changed."
        fi
        if [[ -n "$ENC" && "$KIND" != private ]]; then
            die "ENC applies to KIND=private only (the encrypted results of a private IP); KIND=$KIND takes the top of its wrapper from its sources; nothing was changed."
        fi
        DEST="$RTL_ROOT/ip_projects/$KIND/$CATEGORY/$NAME"
        # An IP name is used once in the workspace: an IP project of
        # that name below another kind or category, or at the former
        # place ip_projects/<name>/, refuses it; the project of this
        # kind and category is continued (EXISTING). The shared project
        # is one per kind and category: only its own place counts
        # (checked below).
        if [[ -z "$SHARED" ]]; then
            for other in "$RTL_ROOT/ip_projects/$NAME" "$RTL_ROOT"/ip_projects/*/*/"$NAME"; do
                if [[ "$other" == "$DEST" ]]; then
                    if [[ -e "$other" || -L "$other" ]]; then
                        EXISTING=1
                    fi
                elif [[ -e "$other" || -L "$other" ]]; then
                    rel="${other#"$RTL_ROOT"/ip_projects/}"
                    if [[ "$rel" == */*/* ]]; then
                        echo "[INFO] make ip continues an existing IP project only with its own kind and category: KIND=${rel%%/*} CATEGORY=$(rel="${rel#*/}"; printf '%s' "${rel%%/*}")."
                    fi
                    die "Project already exists: $other"
                fi
            done
        fi
        # Upload lists, read only through upload_list.sh: a name that
        # it refuses in a list of this one name can be in neither list
        # (LIST_PROBLEM says why, classified like the reader, with the
        # explicit letters: not a lower case letter first or a
        # character other than a-z 0-9 _, else a reserved name). The file
        # is removed on every exit from its creation on, also when the
        # run is interrupted (TMPDIR may lie in the workspace).
        # KIND=import reads the import list (LISTED); a refused list
        # stops the run.
        LIST_PROBLEM=""
        name_file=""
        trap 'if [[ -n "$name_file" ]]; then rm -f -- "$name_file"; fi' EXIT
        name_file="$(mktemp "${TMPDIR:-/tmp}/rtl_ip_name.XXXXXX")" ||
            die "Cannot check the name against the upload lists."
        printf '%s\n' "$NAME" > "$name_file" ||
            die "Cannot check the name against the upload lists."
        status=0
        "$UPLOAD_READER" releases "$name_file" > /dev/null 2>&1 || status=$?
        rm -f -- "$name_file"
        name_file=""
        trap - EXIT
        case "$status" in
            0) ;;
            1)
                if [[ "$NAME" != [abcdefghijklmnopqrstuvwxyz]* ||
                      "$NAME" == *[!abcdefghijklmnopqrstuvwxyz0123456789_]* ]]; then
                    LIST_PROBLEM="it does not have the form of a list name: a lower case letter, then a-z, 0-9, _"
                else
                    LIST_PROBLEM="it is a reserved name of the tree"
                fi ;;
            *) die "Cannot check the name against the upload lists." ;;
        esac
        LISTED=""
        if [[ "$KIND" == import ]]; then
            list="$("$UPLOAD_READER" imports)" ||
                die "The import list is refused (see above; $UPLOAD_IMPORTS_FILE); nothing was created."
            while IFS= read -r line; do
                if [[ "$line" == "$NAME" ]]; then
                    LISTED=1
                fi
            done <<< "$list"
        fi
        TEMPLATE="$RTL_ROOT/common/templates/ip_project"
        if [[ -n "$SHARED" ]]; then
            OVERLAY="$RTL_ROOT/common/templates/ip_project_common"
        fi
        PART="${OPTION:-$DEFAULT_IP_PART}"
        [[ "$PART" =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]] ||
            die "Invalid FPGA part: '$PART'"
        # ENC_IPS of a private IP and HDL_TOP of an ai or import IP: from
        # ENC (default <category>/<name>) and the default top <name> for
        # a new project; from the project Makefile for an existing one,
        # whose part, ENC_IPS and HDL_TOP stay as they are.
        # The default entry <category>/<name> needs a name that make
        # encryption takes.
        ENC_IPS="${ENC:-$CATEGORY/$NAME}"
        WRAP_TOP="$NAME"
        if [[ -n "$EXISTING" ]]; then
            read_project
        elif [[ "$KIND" == private && -z "$SHARED" && -z "$ENC" ]] && ! enc_name_ok "$NAME"; then
            die "The IP name $NAME cannot name encrypted results (a letter, then letters, digits, _; no reserved name of the tree), so it is no default for ENC_IPS: give ENC=\"$CATEGORY/<name>\" with the name of the results of make encryption; nothing was changed."
        fi
        ;;
    project)
        DEST="$RTL_ROOT/projects/$NAME"
        TEMPLATE="$RTL_ROOT/common/templates/project"
        BOARD="$OPTION"
        if [[ -z "$BOARD" ]]; then
            echo "[ERROR] BOARD is required. Available boards:"
            list_boards
            usage
        fi
        if [[ ! "$BOARD" =~ ^[a-zA-Z0-9_-]+$ ]] ||
           ! ls "$RTL_ROOT"/boards/*/"$BOARD"/config.tcl >/dev/null 2>&1; then
            echo "[ERROR] Board not found: '$BOARD'. Available boards:"
            list_boards
            exit 1
        fi
        # Local projects (LOCAL_PROJECTS_FILE): LISTED when the name
        # is in the list already, REGISTER when this run adds it.
        [[ -z "$LOCAL" || "$LOCAL" == 1 ]] ||
            die "Invalid LOCAL: '$LOCAL' (LOCAL=1 keeps the project local; leave it out otherwise)."
        list="$("$UPLOAD_READER" locals)" ||
            die "The local list is refused (see above; $LOCAL_PROJECTS_FILE); nothing was created."
        LISTED=""
        while IFS= read -r line; do
            if [[ "$line" == "$NAME" ]]; then
                LISTED=1
            fi
        done <<< "$list"
        REGISTER=""
        if [[ "$LOCAL" == 1 && -z "$LISTED" ]]; then
            REGISTER=1
        fi
        ;;
    *)
        usage
        ;;
esac

[[ -d "$TEMPLATE" ]] || die "Template not found: $TEMPLATE"
[[ -z "$OVERLAY" || -d "$OVERLAY" ]] || die "Template not found: $OVERLAY"
# A link in the overlay would be followed when its file is read (the
# file list of the base template leaves links out). An overlay that
# cannot be read would silently give the files of the base template.
if [[ -n "$OVERLAY" ]]; then
    ovl_links="$(find "$OVERLAY" -type l)" || die "Template cannot be read: $OVERLAY"
    [[ -z "$ovl_links" ]] || die "Template must not hold a symbolic link: $OVERLAY"
    for ovl_file in Makefile README.md; do
        [[ -f "$OVERLAY/$ovl_file" && -r "$OVERLAY/$ovl_file" ]] ||
            die "Template file is not a readable regular file: $OVERLAY/$ovl_file"
    done
fi

if [[ -z "$EXISTING" && ( -e "$DEST" || -L "$DEST" ) ]]; then
    die "Project already exists: $DEST"
fi

# HDL_BASE: where the HDL directories of an IP are created. For the
# kind private it is the root that private_root.sh names: in a linked
# worktree the main checkout, which holds the private code (the
# project and the drivers stay here). There, for an HDL directory that
# is to be created, an existing component of its path below the main
# checkout's root that is a symbolic link stops the run before
# anything is created (no directory is made outside the main
# checkout); an existing HDL directory itself is left untouched.
HDL_BASE="$RTL_ROOT"
if [[ "$TYPE" == ip && "$KIND" == private ]]; then
    private_root="$("$SCRIPT_DIR/private_root.sh")" ||
        die "Cannot tell the working tree that holds src/hdl/private/ (see above); nothing was created."
    if [[ "$private_root" != "$(cd "$RTL_ROOT" && pwd -P)" ]]; then
        HDL_BASE="$private_root"
        for lang in v_src vhd_src; do
            path="$HDL_BASE/src/hdl/private/$lang/$CATEGORY/$NAME"
            if [[ -e "$path" || -L "$path" ]]; then
                continue
            fi
            path="$HDL_BASE"
            for part in src hdl private "$lang" "$CATEGORY"; do
                path="$path/$part"
                if [[ -L "$path" ]]; then
                    die "$path/ of the main checkout is a symbolic link: in a linked worktree make ip creates no HDL directory through a symbolic link; nothing was created."
                fi
                [[ -e "$path" ]] || break
            done
        done
    fi
fi

# WRAP_FILE: the top wrapper <name>_wrapper.v of an IP (not of the
# shared project), the only existing file that make ip replaces: in
# the project's src/hdl/enc/v_src/ for the kind private (nothing is
# written below src/hdl/private/ or the shared src/hdl/enc/), in the
# IP's src/hdl/<kind>/v_src/<category>/<name>/ for ai and import. A
# symbolic link on the way from the workspace root to that directory,
# and a file of that name that make ip did not generate (its first
# line is not the mark of make_wrapper.sh), stop the run here, before
# any change (ip_wrapper.sh check prints the [ERROR] line).
WRAP_FILE=""
if [[ "$TYPE" == ip && -z "$SHARED" ]]; then
    if [[ "$KIND" == private ]]; then
        WRAP_FILE="$DEST/src/hdl/enc/v_src/${NAME}_wrapper.v"
    else
        WRAP_FILE="$RTL_ROOT/src/hdl/$KIND/v_src/$CATEGORY/$NAME/${NAME}_wrapper.v"
    fi
    bash "$SCRIPT_DIR/ip_wrapper.sh" check "$KIND" "$CATEGORY" "$NAME" || exit 1
fi

# A project that the repository would ignore as a whole (for
# example NAME=obj_dir) is refused. Only in git mode, as in
# print_tree.sh: the workspace root is the top of its repository.
# The pattern that decides (check-ignore -v; a negation '!' means
# not ignored) may be the default deny of imported IPs, the line
# /ip_projects/import/*/* of the root .gitignore: that one is lifted
# by the import list and does not count. Nor does the line
# /projects/<name> of the root .gitignore for a system project of
# the local list (the upload list block holds it). Any other pattern
# does.
top="$(git -C "$RTL_ROOT" rev-parse --show-toplevel 2>/dev/null)" || top=""
GIT_MODE=""
if [[ -n "$top" && "$(cd "$top" && pwd -P)" == "$(cd "$RTL_ROOT" && pwd -P)" ]]; then
    GIT_MODE=1
    rel="${DEST#"$RTL_ROOT"/}/Makefile"
    status=0
    match="$(git -C "$RTL_ROOT" check-ignore -v --no-index "$rel")" || status=$?
    if [[ "$status" == 0 ]]; then
        match="${match%%$'\t'*}"
        pattern="${match#*:}"
        pattern="${pattern#*:}"
        if [[ "$pattern" == '!'* ||
              ( "$TYPE" == ip && "$KIND" == import &&
                "$match" =~ ^\.gitignore:[0-9]+:/ip_projects/import/\*/\*$ ) ||
              ( "$TYPE" == project && -n "$LISTED" &&
                "$match" =~ ^\.gitignore:[0-9]+:/projects/"$NAME"$ ) ]]; then
            status=1
        fi
    fi
    case "$status" in
        0) die "Name '$NAME' would be ignored as a whole by the .gitignore rules ($rel); choose another name." ;;
        1) ;;
        *) die "Cannot check the ignore rules for: $rel" ;;
    esac
    if [[ "$TYPE" == project && -n "$REGISTER" ]]; then
        branch="$(git -C "$RTL_ROOT" symbolic-ref --quiet --short HEAD 2>/dev/null)" || branch=""
        if [[ "$branch" == main || "$branch" == master ]]; then
            die "LOCAL=1 changes $LOCAL_PROJECTS_FILE and .gitignore, which are tracked: create the local project on a development branch (make git-new-branch); nothing was created."
        fi
    fi
    if [[ "$TYPE" == project && ( -n "$REGISTER" || -n "$LISTED" ) ]]; then
        # Files that git tracks already stay uploaded, whatever the
        # ignore rules say.
        tracked="$(git -C "$RTL_ROOT" ls-files -- "projects/$NAME" "src/app/$NAME")" ||
            die "Cannot list the tracked files of '$NAME'."
        if [[ -n "$tracked" ]]; then
            die "git tracks files below projects/$NAME or src/app/$NAME: a local project holds no tracked file. Untrack them first (git rm -r --cached -- <directory>, then make git-commit); nothing was created."
        fi
    fi
    if [[ "$TYPE" == project && -n "$LISTED" ]]; then
        # A listed name: the block must hold its lines already.
        if ! git -C "$RTL_ROOT" check-ignore -q --no-index "projects/$NAME/Makefile" ||
           ! git -C "$RTL_ROOT" check-ignore -q --no-index "src/app/$NAME/.gitkeep"; then
            die "'$NAME' is in the local list $LOCAL_PROJECTS_FILE, but the upload list block of .gitignore does not keep it local: run make git-upload-list on a development branch first; nothing was created."
        fi
    fi
fi

if [[ -z "$EXISTING" ]]; then
    command -v tree >/dev/null 2>&1 || die "tree command not found."
fi

# ============================================================
# Template rendering
# ============================================================

# A line that starts with @IF_PRIVATE@ is kept (without that mark)
# for an IP of the kind private only: ENC_IPS has no reader for the
# other kinds, whose wrapper comes from their sources.
render() {
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == @IF_PRIVATE@* ]]; then
            [[ "$TYPE" == ip && "$KIND" == private && -z "$SHARED" ]] || continue
            line="${line#@IF_PRIVATE@}"
        fi
        line="${line//@NAME@/$NAME}"
        line="${line//@TYPE@/$TYPE}"
        line="${line//@BOARD@/$BOARD}"
        line="${line//@PART@/$PART}"
        line="${line//@KIND@/$KIND}"
        line="${line//@CATEGORY@/$CATEGORY}"
        line="${line//@ENC_IPS@/$ENC_IPS}"
        printf '%s\n' "$line"
    done < "$1"
}

if [[ -n "$EXISTING" ]]; then
    echo "[INFO] Continuing ${TYPE}: ${NAME} (the project exists: make ip creates what is missing and generates the wrapper; it changes no other existing file)"
else
    echo "[INFO] Creating ${TYPE}: ${NAME}"
fi

PARENT="$(dirname "$DEST")"

# Parent directories that this run creates (deepest first). On exit
# they are removed again while empty, so that a failed run leaves
# nothing behind; a directory that existed before is never removed.
NEW_DIRS=()
dir="$PARENT"
while [[ ! -e "$dir" && ! -L "$dir" ]]; do
    NEW_DIRS+=("$dir")
    dir="$(dirname "$dir")"
done

STAGE=""
REG_TMP=""
REGISTERED=""
cleanup() {
    local d moved="" kept
    # This run moved the project into place and ended before its
    # bookkeeping: the project is complete, its source directories
    # stay.
    if [[ -n "$STAGE" && ! -e "$STAGE" && ( -e "$DEST" || -L "$DEST" ) ]]; then
        moved=1
    fi
    if [[ -n "$REGISTERED" && ( -e "$DEST" || -L "$DEST" ) ]]; then
        # The project is in place (the run ended between the final
        # move and its bookkeeping, or another run created it): the
        # name stays registered, so that the project stays ignored.
        kept="the local list $LOCAL_PROJECTS_FILE"
        if [[ -e "$REG_TMP/gitignore" ]]; then
            kept="$kept and in the upload list block of .gitignore"
        fi
        echo "[WARNING] projects/$NAME exists: '$NAME' stays in $kept (not uploaded)."
    elif [[ -n "$REGISTERED" ]]; then
        # The local list and .gitignore as they were before this run.
        if cp -- "$REG_TMP/list" "$RTL_ROOT/$LOCAL_PROJECTS_FILE" &&
           { [[ ! -e "$REG_TMP/gitignore" ]] ||
             cp -- "$REG_TMP/gitignore" "$RTL_ROOT/.gitignore"; }; then
            :
        else
            echo "[WARNING] $LOCAL_PROJECTS_FILE and .gitignore were not restored; their former content is in $REG_TMP"
            REG_TMP=""
        fi
    fi
    if [[ -n "$REG_TMP" ]]; then
        rm -rf "$REG_TMP"
    fi
    if [[ -n "$moved" ]]; then
        return
    fi
    if [[ -n "$STAGE" ]]; then
        rm -rf "$STAGE"
    fi
    for d in ${SRC_FILES[@]+"${SRC_FILES[@]}"}; do
        rm -f "$d"
    done
    for d in ${SRC_DIRS[@]+"${SRC_DIRS[@]}"}; do
        rmdir "$d" 2>/dev/null ||
            echo "[WARNING] Source directory not removed (not empty): ${d#"$RTL_ROOT"/}/"
    done
    for d in ${NEW_DIRS[@]+"${NEW_DIRS[@]}"}; do
        rmdir "$d" 2>/dev/null || break
    done
}
trap cleanup EXIT

# ============================================================
# Local project: list and .gitignore block
# ============================================================

# The name goes into the list and the block before anything of the
# project is created, so that no state exists in which the project
# is there and not ignored. The new list replaces the old one only
# when the reader accepts it. From then on every failure, also an
# interrupted run, puts the list and .gitignore back byte for byte
# (cleanup); the copies are kept outside the workspace tree places.
if [[ "$TYPE" == project && -n "$REGISTER" ]]; then
    list_path="$RTL_ROOT/$LOCAL_PROJECTS_FILE"
    REG_TMP="$(mktemp -d "${TMPDIR:-/tmp}/rtl_local_project.XXXXXX")" ||
        die "Cannot change $LOCAL_PROJECTS_FILE; nothing was created."
    # A last line without a newline gets one first.
    {
        cat -- "$list_path"
        if [[ -s "$list_path" && -n "$(tail -c 1 "$list_path")" ]]; then
            echo
        fi
        printf '%s\n' "$NAME"
    } > "$REG_TMP/new" ||
        die "Cannot change $LOCAL_PROJECTS_FILE; nothing was created."
    "$UPLOAD_READER" locals "$REG_TMP/new" > /dev/null 2>&1 ||
        die "The local list $LOCAL_PROJECTS_FILE cannot hold '$NAME' (a project name there: a letter, then A-Z, a-z, 0-9, _); nothing was created."
    cp -- "$list_path" "$REG_TMP/list" ||
        die "Cannot change $LOCAL_PROJECTS_FILE; nothing was created."
    if [[ -n "$GIT_MODE" ]]; then
        cp -- "$RTL_ROOT/.gitignore" "$REG_TMP/gitignore" ||
            die "Cannot change $LOCAL_PROJECTS_FILE; nothing was created."
    fi
    REGISTERED=1
    cp -- "$REG_TMP/new" "$list_path" ||
        die "Cannot change $LOCAL_PROJECTS_FILE; nothing was created."
    if [[ -n "$GIT_MODE" ]]; then
        if ! "$SCRIPT_DIR/git_workflow.sh" upload-list ||
           ! git -C "$RTL_ROOT" check-ignore -q --no-index "projects/$NAME/Makefile" ||
           ! git -C "$RTL_ROOT" check-ignore -q --no-index "src/app/$NAME/.gitkeep"; then
            die "The .gitignore rules do not keep '$NAME' local (see above); nothing was created."
        fi
    fi
fi

# An existing project gets no file of the template.
if [[ -z "$EXISTING" ]]; then
    mkdir -p "$PARENT"
    STAGE="$(mktemp -d "$PARENT/.${NAME}.XXXXXX")"

    # The shared project is not packaged: no package/; a file of the
    # overlay replaces the template file of the same path.
    while IFS= read -r rel; do
        rel="${rel#./}"
        src="$TEMPLATE/$rel"
        if [[ -n "$OVERLAY" ]]; then
            [[ "$rel" != package/* ]] || continue
            if [[ -f "$OVERLAY/$rel" ]]; then
                src="$OVERLAY/$rel"
            fi
        fi
        mkdir -p "$STAGE/$(dirname "$rel")"
        render "$src" > "$STAGE/$rel"
    done < <(cd "$TEMPLATE" && find . -type f | sort)

    if grep -rnE '@[A-Z][A-Z_]*@' "$STAGE"; then
        die "Unresolved template placeholders (see above)."
    fi

    # ========================================================
    # TREE.md
    # ========================================================

    # TREE.md lists only what the repository can track
    # (print_tree.sh, same rule as 'make tree'); it lists itself.
    touch "$STAGE/TREE.md"
    {
        echo "# ${NAME} Directory Structure"
        echo
        echo '~~~text'
        "$SCRIPT_DIR/print_tree.sh" "$STAGE"
        echo '~~~'
    } > "$STAGE/TREE.md"
fi

# ============================================================
# Workspace source directories
# ============================================================

if [[ "$TYPE" == ip ]]; then
    make_src_dir "$HDL_BASE" "src/hdl/$KIND/v_src/$CATEGORY/$NAME" include
    make_src_dir "$HDL_BASE" "src/hdl/$KIND/vhd_src/$CATEGORY/$NAME" .
    if [[ -z "$SHARED" ]]; then
        make_src_dir "$RTL_ROOT" "src/fw/$KIND/$CATEGORY/$NAME" common standalone
    fi
else
    make_src_dir "$RTL_ROOT" "src/app/$NAME" .
fi

# ============================================================
# Install
# ============================================================

if [[ -z "$EXISTING" ]]; then
    # mktemp creates the stage with mode 700; apply the umask mode.
    chmod "$(printf '%03o' $(( 0777 & ~0$(umask) )))" "$STAGE"

    # Only messages and the wrapper follow the move.
    if [[ -e "$DEST" || -L "$DEST" ]]; then
        die "Project already exists: $DEST"
    fi
    mv "$STAGE" "$DEST"
fi
STAGE=""
REGISTERED=""
SRC_DIRS=()
SRC_FILES=()

printf '%s\n' ${SRC_INFO[@]+"${SRC_INFO[@]}"}
# Upload by kind (root .gitignore, make git-commit).
if [[ "$TYPE" == ip ]]; then
    if [[ -n "$SHARED" ]]; then
        echo "[INFO] Shared project of the category $CATEGORY and the kind $KIND: ip_projects/$KIND/$CATEGORY/common/ holds the documents, testbenches and lint of the modules in src/hdl/$KIND/{v_src,vhd_src}/$CATEGORY/common/ (make lint HDL_TOP=<module>, make sim HDL_TOP=<module>); it is not packaged or released."
    fi
    case "$KIND" in
        private)
            echo "[INFO] KIND=private: src/hdl/private/ is never uploaded; ip_projects/private/$CATEGORY/$NAME/ and src/fw/private/$CATEGORY/$NAME/ are uploaded with the repository." ;;
        ai)
            echo "[INFO] KIND=ai: everything is uploaded with the repository: src/hdl/ai/{v_src,vhd_src}/$CATEGORY/$NAME/, ip_projects/ai/$CATEGORY/$NAME/ and src/fw/ai/$CATEGORY/$NAME/; hand-written design code belongs to KIND=private." ;;
        import)
            if [[ -n "$LIST_PROBLEM" ]]; then
                echo "[WARNING] KIND=import: '$NAME' cannot be uploaded: the import list $UPLOAD_IMPORTS_FILE cannot hold it ($LIST_PROBLEM), so src/hdl/import/{v_src,vhd_src}/$CATEGORY/$NAME/, ip_projects/import/$CATEGORY/$NAME/ and src/fw/import/$CATEGORY/$NAME/ stay local; hand-written design code belongs to KIND=private."
            elif [[ -n "$LISTED" ]]; then
                echo "[INFO] KIND=import: '$NAME' is in the import list $UPLOAD_IMPORTS_FILE: src/hdl/import/{v_src,vhd_src}/$CATEGORY/$NAME/, ip_projects/import/$CATEGORY/$NAME/ and src/fw/import/$CATEGORY/$NAME/ are uploaded with the next make git-commit; hand-written design code belongs to KIND=private."
            else
                echo "[INFO] KIND=import: nothing is uploaded until '$NAME' is in the import list $UPLOAD_IMPORTS_FILE (then run make git-upload-list): src/hdl/import/{v_src,vhd_src}/$CATEGORY/$NAME/, ip_projects/import/$CATEGORY/$NAME/ and src/fw/import/$CATEGORY/$NAME/; hand-written design code belongs to KIND=private."
            fi ;;
    esac
    # The shared project is never released.
    if [[ -n "$LIST_PROBLEM" && -z "$SHARED" ]]; then
        echo "[WARNING] '$NAME' cannot be in the release list $UPLOAD_RELEASES_FILE ($LIST_PROBLEM): a released IP of this name cannot be uploaded."
    fi
elif [[ -n "$REGISTER" ]]; then
    if [[ -n "$GIT_MODE" ]]; then
        echo "[INFO] LOCAL=1: '$NAME' was added to the local list $LOCAL_PROJECTS_FILE and to the upload list block of .gitignore: projects/$NAME/ and src/app/$NAME/ are not uploaded. Commit the two changed files with the next make git-commit."
    else
        echo "[INFO] LOCAL=1: '$NAME' was added to the local list $LOCAL_PROJECTS_FILE. This workspace is not a git repository: run make git-upload-list once it is one, before the first commit."
    fi
elif [[ -n "$LISTED" ]]; then
    if [[ -n "$GIT_MODE" ]]; then
        echo "[INFO] '$NAME' is in the local list $LOCAL_PROJECTS_FILE: projects/$NAME/ and src/app/$NAME/ are not uploaded."
    else
        echo "[INFO] '$NAME' is in the local list $LOCAL_PROJECTS_FILE. This workspace is not a git repository: run make git-upload-list once it is one, before the first commit."
    fi
else
    echo "[INFO] projects/$NAME/ and src/app/$NAME/ are uploaded with the repository (LOCAL=1 keeps a project local)."
fi

# The top wrapper (STEP=wrapper ends here; without STEP the build
# step would follow).
if [[ -n "$WRAP_FILE" ]]; then
    if [[ "$KIND" == private ]]; then
        if [[ -n "$ENC_NOTE" ]]; then
            echo "$ENC_NOTE"
        fi
        bash "$SCRIPT_DIR/ip_wrapper.sh" make private "$CATEGORY" "$NAME" "$ENC_IPS" "$HDL_BASE" ||
            WRAP_FAILED=1
    else
        bash "$SCRIPT_DIR/ip_wrapper.sh" make "$KIND" "$CATEGORY" "$NAME" "$WRAP_TOP" ||
            WRAP_FAILED=1
    fi
    if [[ -z "$STEP" ]]; then
        echo "[INFO] The build step of make ip (packaging and release) is NOT IMPLEMENTED: make ip ends after the wrapper, as with STEP=wrapper."
    fi
fi

echo
echo "========================================"
if [[ -n "$WRAP_FAILED" && -n "$EXISTING" ]]; then
    echo "Project continued; its wrapper step failed."
elif [[ -n "$WRAP_FAILED" ]]; then
    echo "Project created; its wrapper step failed."
elif [[ -n "$EXISTING" ]]; then
    echo "Project continued successfully."
else
    echo "Project created successfully."
fi
echo "Type     : $TYPE"
echo "Name     : $NAME"
if [[ "$TYPE" == ip ]]; then
    echo "Kind     : $KIND"
    echo "Category : $CATEGORY"
    echo "FPGA Part: $PART"
else
    echo "Board    : $BOARD"
    if [[ -n "$REGISTER$LISTED" ]]; then
        echo "Upload   : local only (not uploaded)"
    else
        echo "Upload   : with the repository"
    fi
fi
echo "Path     : $DEST"
echo "========================================"

# A wrapper step that failed on what is there: the project itself was
# created or continued, the run ends with exit 1.
if [[ -n "$WRAP_FAILED" ]]; then
    if [[ -f "$WRAP_FILE" ]]; then
        echo "[INFO] The wrapper of an earlier run is left as it is: $(shown_path "$WRAP_FILE")"
    fi
    if [[ -n "$EXISTING" ]]; then
        what=continued
    else
        what=created
    fi
    echo "[ERROR] The project was $what, but its wrapper step failed (see the [ERROR] line above); remove the cause, then run $(wrapper_command)."
    exit 1
fi
