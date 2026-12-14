#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace IP Move to Private
# ============================================================
# Moves one IP of the kind ai or import to the kind private
# (common/rules/DESIGN_RULES.md, Source Tree). Called by
# 'make ip-private NAME=<name>' at the workspace root, in the
# working tree that holds the IP. One way only: nothing moves code
# out of private/.
# Usage: ip_private.sh <name>
#
# The IP is the one project ip_projects/<kind>/<category>/<name>/ of
# this working tree, with <kind> ai or import and <category> a name
# that common/scripts/hdl_categories.sh accepts. Steps, in this
# order, each only when its source exists (1 to 4: one rename of the
# directory with mv, never a copy, never file by file):
#   1. src/hdl/<kind>/v_src/<category>/<name>/
#        -> src/hdl/private/v_src/<category>/<name>/
#   2. src/hdl/<kind>/vhd_src/<category>/<name>/
#        -> src/hdl/private/vhd_src/<category>/<name>/
#   3. ip_projects/<kind>/<category>/<name>/
#        -> ip_projects/private/<category>/<name>/
#   4. src/fw/<kind>/<category>/<name>/
#        -> src/fw/private/<category>/<name>/
#   5. the moved project Makefile: its HDL_KIND line gets the value
#      private, and each text hdl/<kind>/<lang>/<category>/<name>/
#      (<lang> v_src or vhd_src, with the trailing slash) becomes
#      hdl/private/<lang>/<category>/<name>/; no other byte changes.
#      The new text goes to a temporary file in the project directory
#      (with the mode of the Makefile), which is renamed over it.
# src/hdl/private/ is the one of the workspace root that
# private_root.sh names: in a linked worktree (git worktree add) the
# main checkout, while the project and the drivers stay in this
# worktree. Missing parent directories of a destination are created;
# nothing else is created.
# Refused before anything changes (an [ERROR] line, exit 1): a name
# that make ip refuses, the names common (the shared project of a
# category, a place and not one IP) and rtl_common; an IP that is
# private already, has no project, has one at more than one place,
# at the former flat place ip_projects/<name>/, below a first level
# that is not a kind or below a category outside the list; a name
# that is not written on disk exactly as given (a file system that
# ignores letter case); HDL or drivers of the same name at another
# place below src/hdl/{ai,import}/ or src/fw/{ai,import}/; a refused
# category, import or release list; private_root.sh refusing; a
# project Makefile that is missing, not a regular file, not readable
# and writable, holds a NUL or a CR byte, or does not define HDL_KIND
# exactly once as make ip writes it (HDL_KIND := <kind>); a source
# that is not a directory; a destination that exists (anything of
# that name, also when its source does not exist; in a linked
# worktree also src/hdl/private/{v_src,vhd_src}/<category>/<name> of
# the worktree itself); a symbolic link inside a tree to move or at a
# directory of a source or destination path below its root, or a
# destination path through something that is not a directory; a file
# with more than one hard link inside a tree to move; no write
# permission on a tree to move, its parent directory, or the
# directory its destination is created in; a tree and that directory
# on different file systems or mounts (the move would be a copy), a
# mount table that cannot be read or parsed, and on Linux a missing
# /proc/self/mountinfo; on the branch main or master, a tracked file
# below a tree to move; staged changes below the former HDL places,
# or an index entry there with the skip-worktree or assume-unchanged
# flag; a clone whose shallow state git cannot tell.
# A failure after the first change (also an interrupt) stops at
# once: nothing further is changed and nothing is moved back; one
# line per step tells its state (done, nothing to move, failed, not
# done), then what the steps mean (also a failed step whose source
# and destination both exist, or whose destination appeared before its
# mv ran, and an HDL tree that is still at an uploaded
# place), the history and release notices, and the generated outputs
# of the project where it lies now, exit 2. A tree that does not keep
# its device and inode through mv (a copy, not a rename) also stops
# the run ("not a rename"). The HDL moves first and each tree in one
# rename, so a tree is never split between both places while mv
# renames. An error or an interrupt (HUP, INT, PIPE, TERM) after step
# 5, also a failed write of a notice, ends with one line on stderr
# that the move is complete, exit 2.
# Output (paths relative to the workspace root; the absolute path of
# the main checkout on one line, in a linked worktree only): before
# the first change, the former HDL places, which git content output
# must not show from now on, the other working trees that hold them
# (named by branch, never by path; those that cannot be entered as
# not checked), and for an imported IP that is not in the import list
# the number of project and driver files that start to be uploaded;
# then the steps with the number of files per tree, whether a file
# below the former HDL places is tracked or was committed in this
# clone (names and counts only), the history and upload notices, the
# release directories ip/hanaesori/<ver>/<name>_v<major>_<minor>/ of
# the IP (by name, with their place in the release list and the
# number of files git tracks there), the protection notice again, the
# files of the moved project that still name hdl/<kind>/ (by name),
# its summaries reports/*/*.md to regenerate (by name), its generated
# outputs to remove without opening them, and the next steps.
# No content of a file below any src/hdl is read or printed: names,
# counts and paths only. The only file changed is the project
# Makefile. Searched for hdl/<kind>/ (names printed only) are, in the
# moved project, its Makefile, README.md, docs/, src/tb/,
# src/drivers/, package/, and vivado/ without vivado/build/; nothing
# else. The git index is not touched: make git-commit records the
# deletions and additions.
# A tree and the directory its destination is created in are compared
# by device and, where the host has /proc/self/mountinfo (Linux), by
# mount ID; on other hosts a warning says that only the device was
# compared. After each mv the tree must have kept its device and
# inode.
# Limits: a mount or a destination that appears between the checks
# and the rename is not seen; on hosts without /proc/self/mountinfo a
# second mount of the same file system is not seen before the move
# (NOT TESTED); a copy that mv makes where rename(2) fails all the
# same (overlayfs lower-layer directories, quota trees, some FUSE file
# systems) is found only after it was made, and a FUSE file system
# that does not keep inode numbers through a rename stops a true
# rename as "not a rename". Compatible with macOS Bash 3.2 (NOT
# TESTED).

# Names are compared as they are written, globs expand, > writes, and
# process substitution works, whatever shell options the environment
# brings (BASHOPTS, SHELLOPTS, POSIXLY_CORRECT).
shopt -u nocasematch nocaseglob nullglob failglob dotglob
set +o noclobber +o noglob +o posix

# Pathspec modes of the caller would change what git ls-files and git
# rev-list match; the checks below use the default mode.
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS \
    GIT_ICASE_PATHSPECS

NL=$'\n'
IMPORT_LIST="common/scripts/upload_imports.conf"
RELEASE_LIST="common/scripts/upload_releases.conf"

refuse() { echo "[ERROR] $*; nothing was changed."; exit 1; }

[[ $# -eq 1 ]] || refuse "Usage: make ip-private NAME=<name>"
NAME="$1"

[[ -n "$NAME" ]] || refuse "NAME is required: make ip-private NAME=<name>"
# The name rule of make ip (create_project.sh).
[[ "$NAME" =~ ^[a-zA-Z][a-zA-Z0-9_]*$ ]] ||
    refuse "Invalid IP name: '$NAME' (a letter, then letters, digits and _, as for make ip)"

# From here on names and file text are handled byte by byte.
export LC_ALL=C

case "$(printf '%s' "$NAME" | tr 'A-Z' 'a-z')" in
    common)
        [[ "$NAME" != common ]] ||
            refuse "Reserved IP name: 'common' names the shared project of a category (a place, not one IP): make ip-private does not move it"
        refuse "Reserved IP name: '$NAME' (common and rtl_common, in any letter case, are not IP names)" ;;
    rtl_common)
        refuse "Reserved IP name: '$NAME' (common and rtl_common, in any letter case, are not IP names)" ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" ||
    refuse "Cannot resolve the script directory"
RTL_ROOT="$(cd -P -- "$SCRIPT_DIR/../.." && pwd -P)" ||
    refuse "Cannot resolve the workspace root"

# Categories: the names that common/scripts/hdl_categories.sh, the
# only reader of common/scripts/hdl_categories.conf, accepts.
CATEGORIES=()
list="$("$SCRIPT_DIR/hdl_categories.sh")" ||
    refuse "The category list is refused (see above): common/scripts/hdl_categories.conf"
while IFS= read -r line; do
    CATEGORIES+=("$line")
done <<< "$list"
is_category() {
    local c
    for c in "${CATEGORIES[@]}"; do
        if [[ "$1" == "$c" ]]; then
            return 0
        fi
    done
    return 1
}

# ============================================================
# The IP project
# ============================================================

for d in "$RTL_ROOT"/ip_projects/private/*/"$NAME"; do
    if [[ -e "$d" || -L "$d" ]]; then
        refuse "'$NAME' is private already: ${d#"$RTL_ROOT"/}/ exists"
    fi
done
# The former flat place; a kind name there is the kind directory.
case "$NAME" in
    private|import|ai) ;;
    *)
        if [[ -e "$RTL_ROOT/ip_projects/$NAME" || -L "$RTL_ROOT/ip_projects/$NAME" ]]; then
            refuse "A project '$NAME' lies at the former flat place ip_projects/$NAME/: make ip-private moves only ip_projects/ai/<category>/$NAME/ or ip_projects/import/<category>/$NAME/"
        fi ;;
esac
hits=0
hit=""
places=""
for d in "$RTL_ROOT"/ip_projects/*/*/"$NAME"; do
    if [[ -e "$d" || -L "$d" ]]; then
        hits=$((hits + 1))
        hit="${d#"$RTL_ROOT"/}"
        places="$places  $hit/$NL"
    fi
done
if (( hits == 0 )); then
    refuse "No IP project '$NAME' below ip_projects/ai/ or ip_projects/import/"
fi
if (( hits > 1 )); then
    echo "[ERROR] '$NAME' exists at more than one place below ip_projects/ (an IP name is used once); nothing was changed."
    printf '%s' "$places"
    exit 1
fi
KIND="${hit#ip_projects/}"
KIND="${KIND%%/*}"
CATEGORY="${hit#ip_projects/"$KIND"/}"
CATEGORY="${CATEGORY%%/*}"
case "$KIND" in
    ai|import) ;;
    *) refuse "The project $hit/ lies below a first level that is not a kind (private, import, ai)" ;;
esac
is_category "$CATEGORY" ||
    refuse "The project $hit/ lies below a category that is not in common/scripts/hdl_categories.conf"

PRIVATE_ROOT="$("$SCRIPT_DIR/private_root.sh")" ||
    refuse "Cannot tell the working tree that holds src/hdl/private/ (see above)"
LINKED=""
MAIN_NOTE=""
if [[ "$PRIVATE_ROOT" != "$RTL_ROOT" ]]; then
    LINKED=1
    MAIN_NOTE=" (main checkout)"
fi

# Steps 1 to 4: source and destination (relative to RTL_ROOT and to
# DST_BASE), the where-note of the destination, the state (todo,
# none: nothing to move, done, failed) and the number of files.
SRC_REL=("" "src/hdl/$KIND/v_src/$CATEGORY/$NAME" "src/hdl/$KIND/vhd_src/$CATEGORY/$NAME"
         "ip_projects/$KIND/$CATEGORY/$NAME" "src/fw/$KIND/$CATEGORY/$NAME")
DST_REL=("" "src/hdl/private/v_src/$CATEGORY/$NAME" "src/hdl/private/vhd_src/$CATEGORY/$NAME"
         "ip_projects/private/$CATEGORY/$NAME" "src/fw/private/$CATEGORY/$NAME")
DST_BASE=("" "$PRIVATE_ROOT" "$PRIVATE_ROOT" "$RTL_ROOT" "$RTL_ROOT")
DST_NOTE=("" "$MAIN_NOTE" "$MAIN_NOTE" "" "")
STATE=("" none none none none todo)
COUNT=("" 0 0 0 0)
INO=("" "" "" "" "")
HDL_PLACES=("${SRC_REL[1]}" "${SRC_REL[2]}")
MK_SRC_REL="${SRC_REL[3]}/Makefile"
MK_DST_REL="${DST_REL[3]}/Makefile"

# ============================================================
# Checks (nothing is changed before all of them passed)
# ============================================================

# path_check <base> <rel> <note> [dest]: refuses when an existing
# component of <base>/<rel>, from the first one below <base> down to
# <rel> itself, is a symbolic link, or, with dest, when one above
# <rel> is not a directory. Stops at the first missing component.
path_check() {
    local base="$1" rest="$2" note="$3" dest="${4:-}" path="$1" part
    while [[ -n "$rest" ]]; do
        part="${rest%%/*}"
        if [[ "$rest" == */* ]]; then
            rest="${rest#*/}"
        else
            rest=""
        fi
        path="$path/$part"
        if [[ -L "$path" ]]; then
            refuse "Symbolic link on the path: ${path#"$base"/}$note"
        fi
        if [[ ! -e "$path" ]]; then
            return 0
        fi
        if [[ -n "$dest" && -n "$rest" && ! -d "$path" ]]; then
            refuse "Not a directory on the path: ${path#"$base"/}$note"
        fi
    done
}

# on_disk <dir>: true when <dir> holds an entry named exactly NAME. A
# file system that ignores letter case finds NAME in any case, but a
# glob returns the names as they are written on disk.
on_disk() {
    local e
    for e in "$1"/*; do
        if [[ "${e##*/}" == "$NAME" ]]; then
            return 0
        fi
    done
    return 1
}

for i in 1 2 3 4; do
    path_check "$RTL_ROOT" "${SRC_REL[$i]}" ""
    if [[ -e "$RTL_ROOT/${SRC_REL[$i]}" ]]; then
        [[ -d "$RTL_ROOT/${SRC_REL[$i]}" ]] ||
            refuse "${SRC_REL[$i]} is not a directory"
        on_disk "$RTL_ROOT/${SRC_REL[$i]%/*}" ||
            refuse "Letter case: no entry of ${SRC_REL[$i]%/*}/ is named exactly '$NAME' (the file system ignores letter case): give NAME as it is written there"
        STATE[$i]=todo
    fi
done

# HDL or drivers of the same name at another place of the former kinds
# would stay where they are uploaded (names only).
elsewhere=""
for d in "$RTL_ROOT"/src/hdl/{ai,import}/{v_src,vhd_src}/*/"$NAME" \
         "$RTL_ROOT"/src/fw/{ai,import}/*/"$NAME"; do
    if [[ -e "$d" || -L "$d" ]]; then
        rel="${d#"$RTL_ROOT"/}"
        if [[ "$rel" != "${SRC_REL[1]}" && "$rel" != "${SRC_REL[2]}" && "$rel" != "${SRC_REL[4]}" ]]; then
            elsewhere="$elsewhere  $rel/$NL"
        fi
    fi
done
if [[ -n "$elsewhere" ]]; then
    echo "[ERROR] HDL or drivers named '$NAME' lie at another place than those of its project (another category or kind), where make ip-private would leave them uploaded; nothing was changed."
    printf '%s' "$elsewhere"
    exit 1
fi

# Nothing below a destination is ever merged into or replaced.
for i in 1 2 3 4; do
    dst="${DST_BASE[$i]}/${DST_REL[$i]}"
    if [[ -e "$dst" || -L "$dst" ]]; then
        refuse "Destination exists: ${DST_REL[$i]}${DST_NOTE[$i]}: make ip-private never moves into, merges with or replaces an existing entry"
    fi
done
if [[ -n "$LINKED" ]]; then
    for rel in "src/hdl/private/v_src/$CATEGORY/$NAME" "src/hdl/private/vhd_src/$CATEGORY/$NAME"; do
        if [[ -e "$RTL_ROOT/$rel" || -L "$RTL_ROOT/$rel" ]]; then
            refuse "Destination exists in this linked worktree: $rel: private code is kept in the main checkout only"
        fi
    done
fi

# A tree and the directory its destination is created in must lie on
# one mount: mv between two mounts copies (also a bind mount or a
# second mount of the same file system, which has the same device).
# Both are compared by device (GNU stat, else BSD stat) and, where the
# host has /proc/self/mountinfo (Linux), by mount ID. The paths are
# physical here (the roots come from pwd -P, and path_check allows no
# symbolic link below them).
dev_of() {
    stat -c %d -- "$1" 2>/dev/null || stat -f %d -- "$1" 2>/dev/null
}

# mount_table <file>: reads a mount table in the format of
# /proc/self/mountinfo (proc(5)) into MT_ID, MT_PARENT and MT_MP: the
# mount ID, the parent mount ID, and the mount point of each line,
# with its octal escapes (\ooo) decoded. Returns 1 when the file
# cannot be read or a line does not have that format.
MT_ESC_RE='^([^\\]*)\\([0-3][0-7][0-7])(.*)$'
MT_ID=()
MT_PARENT=()
MT_MP=()
mount_table() {
    local id parent devno root mp rest dec ch head tail n=0
    MT_ID=()
    MT_PARENT=()
    MT_MP=()
    while IFS=' ' read -r id parent devno root mp rest || [[ -n "$id" ]]; do
        [[ "$id" =~ ^[0-9]+$ && "$parent" =~ ^[0-9]+$ &&
            "$devno" =~ ^[0-9]+:[0-9]+$ && -n "$root" && "$mp" == /* &&
            " $rest" == *" - "* ]] || return 1
        dec=""
        while [[ "$mp" == *\\* ]]; do
            [[ "$mp" =~ $MT_ESC_RE && "${BASH_REMATCH[2]}" != 000 ]] ||
                return 1
            head="${BASH_REMATCH[1]}"
            tail="${BASH_REMATCH[3]}"
            printf -v ch "\\${BASH_REMATCH[2]}"
            dec="$dec$head$ch"
            mp="$tail"
        done
        MT_ID[n]="$id"
        MT_PARENT[n]="$parent"
        MT_MP[n]="$dec$mp"
        n=$((n + 1))
    done < "$1" || return 1
    (( n > 0 ))
}

# mount_of <path>: prints the mount ID of the table whose mount point
# is the longest one that holds the physical path; of several mounts
# at that point, the one on top (no other one there has it as its
# parent). Returns 1 when no mount holds the path or the top one cannot
# be told.
mount_of() {
    local i j m len=-1 top="" n=0
    local cand=()
    for ((i = 0; i < ${#MT_ID[@]}; i++)); do
        m="${MT_MP[i]}"
        if [[ "$m" == / || "$1" == "$m" || "$1" == "$m"/* ]]; then
            if (( ${#m} > len )); then
                cand=("$i")
                len=${#m}
            elif (( ${#m} == len )); then
                cand=("${cand[@]}" "$i")
            fi
        fi
    done
    (( len >= 0 )) || return 1
    for i in "${cand[@]}"; do
        for j in "${cand[@]}"; do
            if [[ "${MT_PARENT[j]}" == "${MT_ID[i]}" ]]; then
                continue 2
            fi
        done
        top="${MT_ID[i]}"
        n=$((n + 1))
    done
    (( n == 1 )) && echo "$top"
}

# ino_of <path>: the device and the inode number, <dev>:<ino> (GNU
# stat, else BSD stat).
ino_of() {
    stat -c %d:%i -- "$1" 2>/dev/null || stat -f %d:%i -- "$1" 2>/dev/null
}

MT_READ=""
if [[ -e /proc/self/mountinfo ]]; then
    mount_table /proc/self/mountinfo ||
        refuse "Cannot read or parse the mount table /proc/self/mountinfo"
    MT_READ=1
elif [[ "$(uname -s 2>/dev/null)" == Linux ]]; then
    refuse "The mount table /proc/self/mountinfo is missing (is /proc mounted?): without it a second mount of the same file system is not seen, and the move could be a copy"
fi

for i in 1 2 3 4; do
    if [[ "${STATE[$i]}" != todo ]]; then
        continue
    fi
    src="$RTL_ROOT/${SRC_REL[$i]}"
    path_check "${DST_BASE[$i]}" "${DST_REL[$i]}" "${DST_NOTE[$i]}" dest
    links="$(find "$src" -type l -print)" ||
        refuse "Cannot scan ${SRC_REL[$i]}/"
    if [[ -n "$links" ]]; then
        n="$(printf '%s\n' "$links" | wc -l)"
        echo "[ERROR] Symbolic link inside the tree to move: ${SRC_REL[$i]}/ holds $((n)) symbolic link(s); nothing was changed."
        while IFS= read -r l; do
            echo "  ${l#"$RTL_ROOT"/}"
        done <<< "$links"
        exit 1
    fi
    # A file with another name elsewhere keeps its content there.
    links="$(find "$src" ! -type d -links +1 -print)" ||
        refuse "Cannot scan ${SRC_REL[$i]}/"
    if [[ -n "$links" ]]; then
        n="$(printf '%s\n' "$links" | wc -l)"
        echo "[ERROR] Hard link inside the tree to move: ${SRC_REL[$i]}/ holds $((n)) file(s) with more than one link (the content would stay under the other name); nothing was changed."
        while IFS= read -r l; do
            echo "  ${l#"$RTL_ROOT"/}"
        done <<< "$links"
        exit 1
    fi
    # The deepest existing directory of the destination: the parents
    # that are missing are created on its file system.
    d="${DST_BASE[$i]}/${DST_REL[$i]}"
    while [[ ! -e "$d" ]]; do
        d="${d%/*}"
    done
    drel="."
    if [[ "$d" != "${DST_BASE[$i]}" ]]; then
        drel="${d#"${DST_BASE[$i]}"/}"
    fi
    # A rename to another parent writes both parent directories and the
    # directory itself (its .. entry).
    [[ -w "$src" && -w "${src%/*}" ]] ||
        refuse "No write permission on ${SRC_REL[$i]}/ or on its parent directory: moving it needs both"
    [[ -w "$d" ]] ||
        refuse "No write permission on $drel/${DST_NOTE[$i]}, where ${DST_REL[$i]}/ is to be created"
    other="Another file system: ${SRC_REL[$i]}/ and ${DST_REL[$i]}/${DST_NOTE[$i]} lie on different file systems or mounts, so the move would be a copy"
    src_fs="$(dev_of "$src")" && dst_fs="$(dev_of "$d")" ||
        refuse "Cannot tell the file system of ${SRC_REL[$i]}/ or of the place of ${DST_REL[$i]}/${DST_NOTE[$i]}"
    [[ "$src_fs" == "$dst_fs" ]] || refuse "$other"
    if [[ -n "$MT_READ" ]]; then
        src_fs="$(mount_of "$src")" && dst_fs="$(mount_of "$d")" ||
            refuse "Cannot tell the mount of ${SRC_REL[$i]}/ or of the place of ${DST_REL[$i]}/${DST_NOTE[$i]} from /proc/self/mountinfo"
        [[ "$src_fs" == "$dst_fs" ]] || refuse "$other"
    fi
    n="$(find "$src" ! -type d -exec printf '%.0s.' {} + | wc -c)" ||
        refuse "Cannot scan ${SRC_REL[$i]}/"
    COUNT[$i]=$((n))
    INO[$i]="$(ino_of "$src")" ||
        refuse "Cannot tell the inode of ${SRC_REL[$i]}/"
done

# rewrite_makefile <file>: sets NEW_MK to the text of the file after
# step 5 and MK_PATHS to the number of lines whose source paths
# changed. Returns 1 unless exactly one line defines HDL_KIND and it
# is HDL_KIND := <kind> (with the blanks make ip writes or others).
DEF_RE='^[[:blank:]]*((export|override)[[:blank:]]+)*HDL_KIND[[:blank:]]*(:::|::|[:?+!])?='
KIND_RE="^(HDL_KIND[[:blank:]]*:=[[:blank:]]*)$KIND([[:blank:]]*)\$"
NEW_MK=""
MK_PATHS=0
rewrite_makefile() {
    local line new defs=0 plain=0 lang
    NEW_MK=""
    MK_PATHS=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        new="$line"
        if [[ "$line" =~ $DEF_RE ]]; then
            defs=$((defs + 1))
            if [[ "$line" =~ $KIND_RE ]]; then
                plain=$((plain + 1))
                new="${BASH_REMATCH[1]}private${BASH_REMATCH[2]}"
            fi
        else
            for lang in v_src vhd_src; do
                new="${new//"hdl/$KIND/$lang/$CATEGORY/$NAME/"/hdl/private/$lang/$CATEGORY/$NAME/}"
            done
            if [[ "$new" != "$line" ]]; then
                MK_PATHS=$((MK_PATHS + 1))
            fi
        fi
        NEW_MK="$NEW_MK$new$NL"
    done < "$1" || return 1
    # A last line without a newline stays without one.
    if [[ -n "$(tail -c 1 -- "$1")" ]]; then
        NEW_MK="${NEW_MK%"$NL"}"
    fi
    (( defs == 1 && plain == 1 ))
}

MK="$RTL_ROOT/$MK_SRC_REL"
[[ -f "$MK" && ! -L "$MK" ]] ||
    refuse "The project Makefile is missing or not a regular file: $MK_SRC_REL"
[[ -r "$MK" && -w "$MK" ]] ||
    refuse "The project Makefile cannot be read and written: $MK_SRC_REL"
# read drops NUL bytes: such a Makefile could not be kept byte for byte.
# make ip writes LF line ends; a CR would hide the HDL_KIND line.
size="$(wc -c < "$MK")" && kept="$(tr -d '\000' < "$MK" | wc -c)" &&
    nocr="$(tr -d '\r' < "$MK" | wc -c)" ||
    refuse "Cannot read the project Makefile: $MK_SRC_REL"
(( size == kept )) ||
    refuse "The project Makefile holds a NUL byte: $MK_SRC_REL"
(( size == nocr )) ||
    refuse "The project Makefile holds a CR byte (CR line ends; make ip writes LF only): $MK_SRC_REL"
rewrite_makefile "$MK" ||
    refuse "The project Makefile does not set HDL_KIND := $KIND once, as make ip writes it: $MK_SRC_REL"

# git: tracked files on main, and whether the HDL was committed
# (names and hashes only, never printed).
GIT_MODE=""
if command -v git >/dev/null 2>&1 && git -C "$RTL_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    GIT_MODE=1
fi
COMMITTED="not a git repository"
TRACKED=""
OTHER=""
UNCHECKED=""
if [[ -n "$GIT_MODE" ]]; then
    # The full name of the branch, ASCII letter case ignored.
    ref="$(git -C "$RTL_ROOT" symbolic-ref --quiet HEAD 2>/dev/null)" || ref=""
    lref="$(printf '%s' "$ref" | tr 'A-Z' 'a-z')"
    if [[ "$lref" == refs/heads/main || "$lref" == refs/heads/master ]]; then
        branch="${ref#refs/heads/}"
        moving=()
        for i in 1 2 3 4; do
            if [[ "${STATE[$i]}" == todo ]]; then
                moving+=("${SRC_REL[$i]}")
            fi
        done
        tracked="$(git -C "$RTL_ROOT" ls-files -- "${moving[@]}" "$MK_SRC_REL")" ||
            refuse "Cannot list the tracked files of '$NAME'"
        [[ -z "$tracked" ]] ||
            refuse "The current branch is $branch and git tracks files of '$NAME': tracked files would change on $branch; work on a development branch (make git-new-branch)"
    fi
    # Staged changes there would be recorded at the uploaded place by a
    # plain git commit (exit status only).
    status=0
    git --no-replace-objects -C "$RTL_ROOT" diff --cached --quiet --no-ext-diff --no-textconv \
        -- "${HDL_PLACES[@]}" >/dev/null 2>&1 || status=$?
    case "$status" in
        0) ;;
        1) refuse "Staged changes below the former HDL places ${HDL_PLACES[0]}/ and ${HDL_PLACES[1]}/: a plain git commit would record them at the uploaded place; unstage them first (git restore --staged -- <place>)" ;;
        *) refuse "Cannot tell whether changes below the former HDL places are staged (git diff --cached)" ;;
    esac
    seen="$(git -C "$RTL_ROOT" ls-files -v -- "${HDL_PLACES[@]}")" ||
        refuse "Cannot tell whether the HDL of '$NAME' was committed (git ls-files)"
    # git add -A skips an entry with the skip-worktree flag, and one
    # with the assume-unchanged flag may not be refreshed: the commit of
    # the move would leave it tracked (tags only: S, or a lower-case
    # tag).
    flagged=0
    while IFS= read -r line; do
        case "$line" in
            "S "*|[a-z]" "*) flagged=$((flagged + 1)) ;;
        esac
    done <<< "$seen"
    (( flagged == 0 )) ||
        refuse "Index flags below the former HDL places: the skip-worktree or assume-unchanged flag is set on $flagged file(s) in the index (git ls-files -v), so the commit of the move would leave them tracked at the uploaded place; clear the flags first (git update-index --no-skip-worktree -- <file>, git update-index --no-assume-unchanged -- <file>)"
    if [[ -n "$seen" ]]; then
        TRACKED=1
    else
        seen="$(git --no-replace-objects -C "$RTL_ROOT" rev-list --all --reflog --full-history -n 1 -- "${HDL_PLACES[@]}")" ||
            refuse "Cannot tell whether the HDL of '$NAME' was committed (git rev-list)"
    fi
    COMMITTED=no
    if [[ -n "$seen" ]]; then
        COMMITTED=yes
    else
        # git before 2.15 echoes the option it does not know.
        shallow="$(git -C "$RTL_ROOT" rev-parse --is-shallow-repository 2>/dev/null)" ||
            refuse "Cannot tell whether this clone is shallow (git rev-parse)"
        case "$shallow" in
            true) COMMITTED=shallow ;;
            false) ;;
            *) refuse "Cannot tell whether this clone is shallow (git rev-parse)" ;;
        esac
    fi
    # The other working trees that hold a former HDL place (existence
    # only), and those that cannot be entered, named by branch, never
    # by path.
    wl="$(git -C "$RTL_ROOT" worktree list --porcelain 2>/dev/null)" ||
        refuse "Cannot list the working trees of this repository (git worktree list)"
    first=1
    wpath=""
    wlabel=""
    wbare=""
    while IFS= read -r line || [[ -n "$wpath" ]]; do
        case "$line" in
            "worktree "*)
                wpath="${line#worktree }"
                # Kept when the record has no branch or detached line.
                wlabel="a working tree whose HEAD cannot be read" ;;
            "branch refs/heads/"*) wlabel="the working tree of branch ${line#branch refs/heads/}" ;;
            "branch "*) wlabel="the working tree of branch ${line#branch }" ;;
            detached) wlabel="a working tree with a detached HEAD" ;;
            bare) wbare=1 ;;
            "")
                if [[ -n "$wpath" ]]; then
                    if [[ -n "$first" ]]; then
                        wlabel="the main checkout"
                    fi
                    first=""
                    p="$(cd -P -- "$wpath" 2>/dev/null && pwd -P)" || p=""
                    if [[ -z "$wbare" && -z "$p" ]]; then
                        UNCHECKED="$UNCHECKED$wlabel$NL"
                    elif [[ -z "$wbare" && "$p" != "$RTL_ROOT" ]] &&
                       [[ -e "$p/${HDL_PLACES[0]}" || -L "$p/${HDL_PLACES[0]}" ||
                          -e "$p/${HDL_PLACES[1]}" || -L "$p/${HDL_PLACES[1]}" ]]; then
                        OTHER="$OTHER$wlabel$NL"
                    fi
                fi
                wpath=""
                wlabel=""
                wbare="" ;;
        esac
    done <<< "$wl$NL"
fi

LISTED=""
if [[ "$KIND" == import ]]; then
    list="$("$SCRIPT_DIR/upload_list.sh" imports)" ||
        refuse "The import list is refused (see above; $IMPORT_LIST)"
    while IFS= read -r line; do
        if [[ "$line" == "$NAME" ]]; then
            LISTED=1
        fi
    done <<< "$list"
fi

# Release directories of the IP (names only) and whether the release
# list names it: make package packs the plain sources of an ai or
# import IP.
RELEASES=""
REL_DIRS=()
for d in "$RTL_ROOT"/ip/hanaesori/*/"$NAME"_v*; do
    rest="${d##*/}"
    rest="${rest#"$NAME"_v}"
    if [[ ( -e "$d" || -L "$d" ) && "$rest" =~ ^[0-9]+_[0-9]+$ ]]; then
        RELEASES="$RELEASES  ${d#"$RTL_ROOT"/}/$NL"
        REL_DIRS+=("${d#"$RTL_ROOT"/}")
    fi
done
REL_LISTED=""
REL_TRACKED=0
if [[ -n "$RELEASES" ]]; then
    list="$("$SCRIPT_DIR/upload_list.sh" releases)" ||
        refuse "The release list is refused (see above; $RELEASE_LIST)"
    while IFS= read -r line; do
        if [[ "$line" == "$NAME" ]]; then
            REL_LISTED=1
        fi
    done <<< "$list"
    # Files that git tracks there stay uploaded without the list
    # (count only, never printed).
    if [[ -z "$REL_LISTED" && -n "$GIT_MODE" ]]; then
        rtracked="$(git -C "$RTL_ROOT" ls-files -- "${REL_DIRS[@]}")" ||
            refuse "Cannot tell whether git tracks files in the release directories of '$NAME' (git ls-files)"
        if [[ -n "$rtracked" ]]; then
            n="$(printf '%s\n' "$rtracked" | wc -l)"
            REL_TRACKED=$((n))
        fi
    fi
fi

# ============================================================
# Move
# ============================================================

step_text() {
    local mk="$MK_SRC_REL"
    if (( $1 < 5 )); then
        printf '%s/ -> %s/' "${SRC_REL[$1]}" "${DST_REL[$1]}"
        return
    fi
    if [[ "${STATE[3]}" == done ]]; then
        mk="$MK_DST_REL"
    fi
    printf '%s (HDL_KIND := private and the source paths)' "$mk"
}

print_steps() {
    local i
    for i in 1 2 3 4 5; do
        case "${STATE[$i]}" in
            done)
                if (( i < 5 )); then
                    echo "[INFO] Step $i done: $(step_text "$i") (${COUNT[$i]} files)"
                else
                    echo "[INFO] Step 5 done: $MK_DST_REL: HDL_KIND := private, $MK_PATHS other line(s) changed"
                fi ;;
            none)   echo "[INFO] Step $i nothing to move: ${SRC_REL[$i]}/" ;;
            failed)
                if (( i < 5 )); then
                    echo "[ERROR] Step $i failed: $(step_text "$i")"
                elif [[ -n "$MK_CHECK" ]]; then
                    echo "[ERROR] Step 5 failed: $(step_text 5): after the rename the Makefile is not a regular file of the size of the new text; check the project directory by name"
                else
                    echo "[ERROR] Step 5 failed: $(step_text 5): the Makefile is unchanged"
                fi ;;
            *)      echo "[INFO] Step $i not done: $(step_text "$i")" ;;
        esac
    done
}

# The protection of the former HDL places (K8), before the first
# change and again at the end.
protect_notice() {
    local label
    echo "[WARNING] Protected from now on, also before the commit: the former HDL places hold hand-written code in every content output of git (git diff, git status -v, git add -p, git stash show -p, editor diffs, the commit that removes them and every earlier commit):"
    printf '  %s/\n' "${HDL_PLACES[@]}"
    echo "[WARNING] Show them with names and counts only (--stat, --name-status, or exclude pathspecs)."
    if [[ -n "$TRACKED" ]]; then
        echo "[WARNING] Until the commit of the move, git restore, git checkout or an editor's discard of a former place puts the tracked version back at that uploaded place."
    fi
    while IFS= read -r label; do
        if [[ -n "$label" ]]; then
            echo "[WARNING] The former HDL places also exist in $label: that copy is protected from now on as well. When that tree takes the commit of the move, git removes there the files that the commit deletes, unless that tree changed them; every other file there (files git does not track there, and files changed or added by commits made there) stays until it is removed by hand. Until then a commit made in that tree records its changes there (also changes staged there)."
        fi
    done <<< "$OTHER"
    while IFS= read -r label; do
        if [[ -n "$label" ]]; then
            echo "[WARNING] A working tree could not be checked: $label cannot be entered (moved, removed or not reachable), so it is not known whether it holds a former HDL place."
        fi
    done <<< "$UNCHECKED"
    if [[ "$KIND" == import ]]; then
        echo "[WARNING] A local history kept outside the repository, if one is used for '$NAME', still holds its earlier versions: its diff and log output are protected the same way."
    fi
}

# Whether the HDL was committed, and the history (known before the
# move; also printed after a stop).
committed_notice() {
    case "$COMMITTED" in
        yes) echo "[INFO] HDL committed before: yes (a file below a former HDL place is tracked, or a commit of this clone touched these places)." ;;
        no)  echo "[INFO] HDL committed before: no (no file below the former HDL places is tracked, and no commit reachable from the refs and reflogs of this clone touched these two places; deleted branches whose reflog is gone, earlier places of the IP and other clones are not checked)." ;;
        shallow) echo "[INFO] HDL committed before: cannot tell (shallow clone): no file below the former HDL places is tracked, and the history of this clone is incomplete." ;;
        *)   echo "[INFO] HDL committed before: not a git repository (no history to check)." ;;
    esac
    echo "[INFO] Whether it was pushed cannot be told by this target."
    if [[ "$COMMITTED" == yes || "$COMMITTED" == shallow ]]; then
        echo "[WARNING] History: the versions committed below the former HDL places stay in the history of the repository, and on the remote once pushed; make ip-private removes nothing from the history."
    fi
}

# The release directories of the IP (known before the move; also
# printed after a stop).
release_notice() {
    if [[ -z "$RELEASES" ]]; then
        return 0
    fi
    echo "[WARNING] Releases of '$NAME' exist:"
    printf '%s' "$RELEASES"
    if [[ -n "$REL_LISTED" ]]; then
        echo "[WARNING] A release packaged before the move may hold the plain sources. '$NAME' is named in the release list $RELEASE_LIST, so these release directories are uploaded; make package refuses the kind private."
    elif (( REL_TRACKED > 0 )); then
        echo "[WARNING] A release packaged before the move may hold the plain sources. '$NAME' is not named in the release list $RELEASE_LIST, but git tracks $REL_TRACKED file(s) in these release directories: they stay uploaded although the name is not listed (untrack them with git rm -r --cached -- <dir>, then make git-commit); make package refuses the kind private."
    else
        echo "[WARNING] A release packaged before the move may hold the plain sources. '$NAME' is not named in the release list $RELEASE_LIST, so they are not uploaded; make package refuses the kind private."
    fi
}

# generated_notice <project> <what>: the generated outputs of the
# project (names only).
generated_notice() {
    local f generated=""
    for f in "$1/obj_dir" "$1/xsim.dir" "$1/vivado/build"; do
        if [[ -e "$f" || -L "$f" ]]; then
            generated="$generated  ${f#"$RTL_ROOT"/}/$NL"
        fi
    done
    for f in "$1"/reports/*/*.log; do
        if [[ -e "$f" || -L "$f" ]]; then
            generated="$generated  ${f#"$RTL_ROOT"/}$NL"
        fi
    done
    if [[ -n "$generated" ]]; then
        echo "[WARNING] Generated outputs of $2 were built from the former code and may quote it: remove them without opening them:"
        printf '%s' "$generated"
    fi
}

PHASE=""
CUR=0
NOT_RENAME=""
DST_BEFORE=""
MK_TMP=""
MK_MV=""
MK_CHECK=""
# settle <i>: the state of step i after its mv failed or was
# interrupted, told from the file system (a rename either happened or
# not): source gone and destination present is a done step, which
# must have kept its device and inode; else the step failed.
settle() {
    STATE[$1]=failed
    if [[ ! -e "$RTL_ROOT/${SRC_REL[$1]}" && ! -L "$RTL_ROOT/${SRC_REL[$1]}" ]] &&
       [[ -e "${DST_BASE[$1]}/${DST_REL[$1]}" ]]; then
        STATE[$1]=done
        if [[ "$(ino_of "${DST_BASE[$1]}/${DST_REL[$1]}")" != "${INO[$1]}" ]]; then
            NOT_RENAME=$1
        fi
    fi
}
stop() {
    local i src dst proj what
    # A write error or a second signal from here on must not change the
    # exit status or cut the lines below.
    set +e
    trap '' HUP INT PIPE TERM
    PHASE=""
    if [[ -n "$MK_TMP" && -e "$MK_TMP" ]]; then
        rm -f -- "$MK_TMP"
    fi
    print_steps
    if [[ -n "$NOT_RENAME" ]]; then
        echo "[ERROR] Step $NOT_RENAME was not a rename: ${DST_REL[$NOT_RENAME]}/${DST_NOTE[$NOT_RENAME]} does not hold the directory that was ${SRC_REL[$NOT_RENAME]}/ (another inode: mv copied it, or an entry appeared there before the move); check both places by name, without opening the files."
    fi
    # mv copies where it cannot rename, and removes the source after
    # the copy: a failed step may have left both places, either one
    # complete.
    for i in 1 2 3 4; do
        src="$RTL_ROOT/${SRC_REL[$i]}"
        dst="${DST_BASE[$i]}/${DST_REL[$i]}"
        if [[ "$i" == "$DST_BEFORE" ]]; then
            echo "[WARNING] Step $i failed before its mv ran: ${DST_REL[$i]}/${DST_NOTE[$i]} appeared after the checks; this run neither made that entry nor moved ${SRC_REL[$i]}/ (the entry is not a copy of it made by this run): remove neither place, and check the entry by name, without opening the files."
        elif [[ "${STATE[$i]}" == failed && "$i" != "$NOT_RENAME" ]] &&
             [[ -e "$src" || -L "$src" ]] && [[ -e "$dst" || -L "$dst" ]]; then
            echo "[WARNING] Step $i failed while both ${SRC_REL[$i]}/ and ${DST_REL[$i]}/${DST_NOTE[$i]} exist: mv may have stopped while copying or while removing the source; compare their file lists by name (never the content) before either is removed, and never remove a name that exists at one place only."
        fi
    done
    for i in 1 2; do
        if [[ "${STATE[$i]}" == done ]]; then
            echo "[WARNING] After step $i: ${SRC_REL[$i]}/ is protected now: git content output must not show it (names and counts only)."
        fi
    done
    if [[ "$KIND" == import && -z "$LISTED" ]]; then
        for i in 3 4; do
            dst="${DST_BASE[$i]}/${DST_REL[$i]}"
            if [[ "${STATE[$i]}" == done ]] ||
               [[ "${STATE[$i]}" == failed && ( -e "$dst" || -L "$dst" ) ]]; then
                echo "[WARNING] After step $i: ${DST_REL[$i]}/ is below the kind private now: the next make git-commit uploads it ('$NAME' is not in the import list)."
            fi
        done
    fi
    # An HDL tree that was not moved from an uploaded place.
    if [[ "$KIND" == ai || -n "$LISTED" ]]; then
        for i in 1 2; do
            src="$RTL_ROOT/${SRC_REL[$i]}"
            if [[ "${STATE[$i]}" != done && "${STATE[$i]}" != none ]] &&
               [[ -e "$src" || -L "$src" ]]; then
                echo "[WARNING] ${SRC_REL[$i]}/ is still at the uploaded place (step $i not done): the next make git-commit records its changes there; finish the move by hand before any commit."
            fi
        done
    fi
    committed_notice
    release_notice
    proj="$RTL_ROOT/${SRC_REL[3]}"
    what="the project"
    if [[ "${STATE[3]}" == done ]]; then
        proj="$RTL_ROOT/${DST_REL[3]}"
        what="the moved project"
    fi
    generated_notice "$proj" "$what"
    echo "[ERROR] make ip-private stopped at step $CUR: nothing further was changed and nothing was moved back (see the steps above)."
    exit 2
}
# HUP, INT, PIPE or TERM (the traps below) or an unexpected error
# during the steps: the running step is told from the file system
# (settle). After step 5 any such failure or signal ends with status 2
# and one line of this script on stderr, after the shell's own
# diagnostic. Other signals that end the shell (for example ALRM,
# USR1) run this as well, but the status stays the shell's (128 plus
# the signal number); the shell ignores QUIT; SIGKILL and signals the
# shell does not handle end it without running this.
on_exit() {
    if [[ "$PHASE" == notices ]]; then
        PHASE=""
        trap '' HUP INT PIPE TERM
        echo "[ERROR] make ip-private: the move is complete, but its notices were cut off (an error or an interrupt after step 5)." >&2 || true
        exit 2
    fi
    if [[ "$PHASE" != move ]]; then
        return
    fi
    if (( CUR < 5 )) && [[ "${STATE[$CUR]}" == todo ]]; then
        settle "$CUR"
    elif (( CUR == 5 )) && [[ "${STATE[5]}" == todo ]]; then
        STATE[5]=failed
        # The temporary file is gone only when it was renamed over the
        # Makefile.
        if [[ -n "$MK_MV" && -n "$MK_TMP" && ! -e "$MK_TMP" ]]; then
            STATE[5]=done
            MK_TMP=""
        fi
    fi
    stop
}
trap on_exit EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 141' PIPE
trap 'exit 143' TERM

echo "[INFO] Moving '$NAME' from the kind $KIND to the kind private (category $CATEGORY)."
if [[ -n "$LINKED" ]]; then
    echo "[INFO] Main checkout (holds src/hdl/private/): $PRIVATE_ROOT"
fi
if [[ -z "$MT_READ" ]]; then
    echo "[WARNING] Only the device was compared: this host has no /proc/self/mountinfo, so a second mount of the same file system is not seen before the move (the inode check after each move stops the run then)."
fi
protect_notice
if [[ "$KIND" == import && -z "$LISTED" ]]; then
    upload="from step 3 on, its IP project (${COUNT[3]} files, generated outputs included) lies below the kind private and is uploaded"
    if [[ "${STATE[4]}" == todo ]]; then
        upload="from steps 3 and 4 on, its IP project (${COUNT[3]} files, generated outputs included) and its drivers (${COUNT[4]} files, generated outputs included) lie below the kind private and are uploaded"
    fi
    echo "[WARNING] Upload: '$NAME' is not in the import list $IMPORT_LIST: $upload with the next make git-commit. They may hold third-party code and licence text: check them by name before that commit."
fi

PHASE=move
for i in 1 2 3 4; do
    if [[ "${STATE[$i]}" != todo ]]; then
        continue
    fi
    CUR=$i
    src="$RTL_ROOT/${SRC_REL[$i]}"
    dst="${DST_BASE[$i]}/${DST_REL[$i]}"
    if [[ -e "$dst" || -L "$dst" ]]; then
        DST_BEFORE=$i
        STATE[$i]=failed
        stop
    fi
    if ! mkdir -p -- "${dst%/*}" || ! mv -- "$src" "$dst"; then
        settle "$i"
        stop
    fi
    # A rename keeps the inode; a copy (or a move into an entry that
    # appeared at the destination) does not.
    if [[ -e "$src" || -L "$src" || "$(ino_of "$dst")" != "${INO[$i]}" ]]; then
        STATE[$i]=failed
        if [[ ! -e "$src" && ! -L "$src" ]]; then
            STATE[$i]=done
        fi
        NOT_RENAME=$i
        stop
    fi
    STATE[$i]=done
done
# Step 5: the new text goes to a temporary file in the project
# directory (cp -p keeps the mode of the Makefile), which is checked
# and renamed over the Makefile. After the rename the temporary file
# must be gone and the Makefile a regular file of the new size (a
# directory or a link to one put there takes the file into it).
CUR=5
MK="$RTL_ROOT/$MK_DST_REL"
if [[ -f "$MK" && ! -L "$MK" ]] && rewrite_makefile "$MK" &&
   MK_TMP="$(mktemp "${MK%/*}/.Makefile.XXXXXX")" &&
   cp -p -- "$MK" "$MK_TMP" && printf '%s' "$NEW_MK" > "$MK_TMP" &&
   n="$(wc -c < "$MK_TMP")" && (( n == ${#NEW_MK} )) &&
   MK_MV=1 && mv -f -- "$MK_TMP" "$MK"; then
    if [[ ! -e "$MK_TMP" && ! -L "$MK_TMP" && -f "$MK" && ! -L "$MK" ]] &&
       n="$(wc -c < "$MK")" && (( n == ${#NEW_MK} )); then
        STATE[5]=done
        PHASE=notices
        MK_TMP=""
    else
        MK_CHECK=1
        STATE[5]=failed
        stop
    fi
else
    STATE[5]=failed
    stop
fi
print_steps

# ============================================================
# Notices
# ============================================================

committed_notice
echo "[INFO] Upload: the HDL of '$NAME' is not uploaded from now on (src/hdl/private/ never is)."
uploaded="${DST_REL[3]}/"
if [[ "${STATE[4]}" == done ]]; then
    uploaded="$uploaded and ${DST_REL[4]}/"
fi
echo "[INFO] Upload: the IP project and the drivers are uploaded with the repository from now on (kind private): $uploaded."
if [[ "$KIND" == import && -n "$LISTED" ]]; then
    echo "[INFO] '$NAME' is still in the import list $IMPORT_LIST (it has no effect on a private IP): removing it is a separate, approved change (then make git-upload-list)."
elif [[ "$KIND" == import ]]; then
    echo "[WARNING] Upload: '$NAME' is not in the import list $IMPORT_LIST: its IP project and drivers were not uploaded so far and are uploaded with the next make git-commit."
fi
release_notice
protect_notice

# Files of the moved project that still name the former kind (names
# only). Only its source places are searched: never its src/hdl, nor
# tool outputs, which have their own lines.
PROJ="$RTL_ROOT/${DST_REL[3]}"
stale=""
search() {
    local status=0
    grep -qF -e "hdl/$KIND/" -- "$1" 2>/dev/null || status=$?
    case "$status" in
        0) stale="$stale  ${1#"$RTL_ROOT"/}$NL" ;;
        1) ;;
        *) stale="$stale  ${1#"$RTL_ROOT"/} (cannot be read)$NL" ;;
    esac
}
for f in "$PROJ/Makefile" "$PROJ/README.md"; do
    if [[ -f "$f" && ! -L "$f" ]]; then
        search "$f"
    fi
done
for d in docs src/tb src/drivers package vivado; do
    if [[ -d "$PROJ/$d" && ! -L "$PROJ/$d" ]]; then
        while IFS= read -r -d '' f; do
            search "$f"
        done < <(find "$PROJ/$d" -path '*/vivado/build' -prune -o -type f -print0)
    fi
done
if [[ -n "$stale" ]]; then
    echo "[INFO] To do: update the files of the moved project that still name hdl/$KIND/ (file lists, documents):"
    printf '%s' "$stale" | sort
else
    echo "[INFO] No file of the moved project names hdl/$KIND/ any more."
fi
# The summaries of make lint and make sim (names only).
summaries=""
for f in "$PROJ"/reports/*/*.md; do
    if [[ -f "$f" && ! -L "$f" ]]; then
        summaries="$summaries  ${f#"$RTL_ROOT"/}$NL"
    fi
done
if [[ -n "$summaries" ]]; then
    echo "[INFO] To do: regenerate the summaries of the moved project with make lint and make sim; do not edit them by hand:"
    printf '%s' "$summaries"
fi
generated_notice "$PROJ" "the moved project"
if [[ -e "$PROJ/vivado/build" || -L "$PROJ/vivado/build" ]]; then
    echo "[INFO] To do: remove ${DST_REL[3]}/vivado/build/ and regenerate it (make vivado-project): it was made with the former paths."
fi
next="make check-hdl-tree"
if [[ -n "$LINKED" ]]; then
    next="$next (here, and in the main checkout for src/hdl/private/)"
fi
next="$next, make lint in ${DST_REL[3]}/"
if [[ -n "$GIT_MODE" ]]; then
    next="$next, make git-commit MSG=\"...\" (it records the deletions and additions)"
fi
echo "[INFO] Next: $next."
PHASE=""
