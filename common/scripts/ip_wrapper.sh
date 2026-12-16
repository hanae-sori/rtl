#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# RTL Workspace IP Top Wrapper Step
# ============================================================
# The step of make ip (create_project.sh) that makes the top wrapper
# <name>_wrapper.v of an IP: make_wrapper.sh generates its text from the
# top information of the IP. Compatible with macOS Bash 3.2.
#
# Usage:
#   ip_wrapper.sh check <kind> <category> <name>
#   ip_wrapper.sh make private <category> <name> "<entries>" <hdl base>
#   ip_wrapper.sh make <ai|import> <category> <name> <top>
#
# The place of the wrapper (WRAP_DIR): the project's src/hdl/enc/v_src/
# for the kind private (nothing is written below src/hdl/private/ or the
# shared src/hdl/enc/), the IP's src/hdl/<kind>/v_src/<category>/<name>/
# for ai and import.
#
# check: run by make ip before any change. Exit 1 with one [ERROR] line
#   that ends with "nothing was changed." when an existing directory on
#   the way from the workspace root to WRAP_DIR is a symbolic link, or
#   when a file of the wrapper's name is there that make ip did not
#   generate (its first line is not the mark of make_wrapper.sh): such
#   a file is never replaced. Else exit 0, nothing printed.
# make: run once by make ip after the project and its source
#   directories. private: <entries> is ENC_IPS of the project
#   ("<category>/<name> ...", the first one with the top), <hdl base>
#   the root that private_root.sh names (the main checkout, also from a
#   linked worktree), whose src/hdl/enc/{v_src,vhd_src}/<category>/<name>/
#   hold the encrypted results u_<name>_<NNN>.<ext> (names only: no
#   content of them is read) and the top information u_<name>_top.conf
#   of the first entry. ai and import: <top> is HDL_TOP of the project
#   Makefile, or - when that line is not one plain line 'HDL_TOP :=
#   <module>'; the top information comes from the sources in place
#   (common/tcl/hdl_top_info.tcl, Vivado). When HDL_TOP is the wrapper
#   itself, the top is the one that the generated wrapper names (its
#   Dependencies line), and without a wrapper the tool chooses it.
#   When something is simply not there yet (no sources, no encrypted
#   results of an entry, no top information file, Vivado disabled), the
#   step says why and what to do, makes no wrapper, and ends with exit
#   0. When it fails on what is there (a refused or doubled top
#   information file, a symbolic link, a name clash, a failed tool run),
#   it prints one [ERROR] line that starts with "No wrapper was made:",
#   makes no wrapper, and ends with exit 1. A wrapper made before is
#   left as it is in both cases. The text goes to a temporary file in
#   WRAP_DIR that replaces the wrapper by a rename (complete or not at
#   all) unless it is equal; the real path of WRAP_DIR is checked again
#   before the temporary file is made and before the rename. The
#   temporary file and the temporary directory of the tool are removed
#   on every exit, also on SIGINT, SIGTERM and SIGHUP.

# Names are compared as they are written, whatever shell options the
# environment brings (BASHOPTS), and are never expanded as patterns
# (the one listing of results switches this off for itself).
shopt -u nocasematch
set -f

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RTL_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# The rules of the names of encrypted results (enc_entry_check,
# enc_result_ok).
source "$SCRIPT_DIR/enc_names.sh"

# The texts of the reasons of common/tcl/hdl_top_info.tcl that make ip
# words for its own settings (test_create_project.sh pins them against
# the tool).
TOOL_NO_TOP="TOP names no module or entity of the design files of the run"
TOOL_GIVE_TOP="give TOP=<module>"
TOOL_GIVE_DEPS="give DEPS=<category>/<name> ..."

usage() {
    echo "[ERROR] Usage: ip_wrapper.sh check <kind> <category> <name> | ip_wrapper.sh make private <category> <name> \"<entries>\" <hdl base> | ip_wrapper.sh make <ai|import> <category> <name> <top>"
    exit 1
}

MODE="${1:-}"
KIND="${2:-}"
CATEGORY="${3:-}"
NAME="${4:-}"
case "$MODE:$KIND:$#" in
    check:private:4|check:ai:4|check:import:4|make:private:6|make:ai:5|make:import:5) ;;
    *) usage ;;
esac
# The name rule of create_project.sh (make_wrapper.sh checks the name
# again with the explicit letters).
[[ "$NAME" =~ ^[a-zA-Z][a-zA-Z0-9_]*$ ]] || usage
CATEGORIES="$("$SCRIPT_DIR/hdl_categories.sh")" || exit 1
enc_in_list "$CATEGORY" "$CATEGORIES" || usage

if [[ "$KIND" == private ]]; then
    WRAP_REL="ip_projects/private/$CATEGORY/$NAME/src/hdl/enc/v_src"
else
    WRAP_REL="src/hdl/$KIND/v_src/$CATEGORY/$NAME"
fi
WRAP_DIR="$RTL_ROOT/$WRAP_REL"
WRAP_FILE="$WRAP_DIR/${NAME}_wrapper.v"
# REAL_DIR: the physical path that WRAP_DIR must have.
REAL_ROOT="$(cd -P "$RTL_ROOT" && pwd -P)"
REAL_DIR="$REAL_ROOT/$WRAP_REL"

# shown_path <path>: relative to the workspace root below it, else
# absolute (the main checkout of a linked worktree).
shown_path() {
    case "$1" in
        "$RTL_ROOT"/*) printf '%s' "${1#"$RTL_ROOT"/}" ;;
        *) printf '%s' "$1" ;;
    esac
}

# no_link_below <base> <relative path>: no existing component of the
# path below base is a symbolic link. LINK_FOUND: the first one that is.
LINK_FOUND=""
no_link_below() {
    local path="$1" rest="$2/" part
    LINK_FOUND=""
    while [[ -n "$rest" ]]; do
        part="${rest%%/*}"
        rest="${rest#*/}"
        path="$path/$part"
        if [[ -L "$path" ]]; then
            LINK_FOUND="$path"
            return 1
        fi
        [[ -e "$path" ]] || return 0
    done
}

# real_dir_ok: WRAP_DIR is the directory of the wrapper, reached through
# no symbolic link.
real_dir_ok() {
    [[ "$(cd -P "$WRAP_DIR" 2>/dev/null && pwd -P)" == "$REAL_DIR" ]]
}

# The make ip command that generates the wrapper again.
wrapper_command() {
    local cmd="make ip NAME=$NAME CATEGORY=$CATEGORY"
    if [[ "$KIND" != private ]]; then
        cmd="$cmd KIND=$KIND"
    fi
    printf '%s STEP=wrapper' "$cmd"
}

# ============================================================
# check: before any change of make ip
# ============================================================
if [[ "$MODE" == check ]]; then
    if ! no_link_below "$RTL_ROOT" "$WRAP_REL"; then
        echo "[ERROR] $(shown_path "$LINK_FOUND")/ is a symbolic link: make ip writes the top wrapper into $WRAP_REL/ through no symbolic link (remove the link); nothing was changed."
        exit 1
    fi
    if [[ -e "$WRAP_FILE" || -L "$WRAP_FILE" ]] && ! bash "$SCRIPT_DIR/make_wrapper.sh" generated "$WRAP_FILE"; then
        echo "[ERROR] ${WRAP_FILE#"$RTL_ROOT"/} was not generated by make ip (its first line is not the mark of a generated wrapper), and make ip never replaces it: rename or remove it, then run make ip again; nothing was changed."
        exit 1
    fi
    exit 0
fi

# ============================================================
# make
# ============================================================
FAILED=""
WRAP_TMP=""
WRAP_WORK=""
cleanup() {
    if [[ -n "$WRAP_TMP" ]]; then
        rm -f -- "$WRAP_TMP"
    fi
    if [[ -n "$WRAP_WORK" ]]; then
        rm -rf -- "$WRAP_WORK"
    fi
}
trap cleanup EXIT
# on_signal <signal>: after the cleanup the step ends through the
# signal itself, so make ip (and make) see an interrupted step, not a
# failed one.
on_signal() {
    cleanup
    WRAP_TMP=""
    WRAP_WORK=""
    trap - "$1" EXIT
    kill -s "$1" $$
}
trap 'on_signal INT' INT
trap 'on_signal TERM' TERM
trap 'on_signal HUP' HUP


wrapper_skip() {
    echo "[WARNING] No wrapper was made: $1."
}

wrapper_fail() {
    echo "[ERROR] No wrapper was made: $1."
    FAILED=1
}

# wrapper_name_ok: the wrapper declares the Verilog module
# <name>_wrapper, so the name must hold the explicit letters only,
# whatever the locale let make ip accept. Checked before the first work
# for a wrapper (the tool run of ai and import, the text of private);
# when nothing is there yet the step ends as before.
wrapper_name_ok() {
    [[ "$NAME" =~ ^[abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ][abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_]*$ ]] && return 0
    wrapper_fail "the IP name $NAME cannot name the Verilog module ${NAME}_wrapper (a letter A-Z or a-z, then A-Z, a-z, 0-9, _)"
    return 1
}

# write_wrapper <top information file>: the text of make_wrapper.sh
# goes to a temporary file in WRAP_DIR, which replaces WRAP_FILE by a
# rename (complete or not at all) unless it is equal. The missing
# directories are made one at a time, each in a parent that is its own
# physical path; those made are removed again when it fails.
write_wrapper() {
    local conf="$1" top i made=() path="$REAL_ROOT" rest="$WRAP_REL/" part err=""
    local moved="no longer the directory of the wrapper (a symbolic link on the way since the start of the run)"
    while [[ -n "$rest" && -z "$err" ]]; do
        part="${rest%%/*}"
        rest="${rest#*/}"
        if [[ "$(cd -P "$path" 2>/dev/null && pwd -P)" != "$path" ]]; then
            err="$(shown_path "$WRAP_DIR")/ is $moved"
            break
        fi
        path="$path/$part"
        if [[ -L "$path" ]]; then
            err="$(shown_path "$WRAP_DIR")/ is $moved"
        elif [[ ! -e "$path" ]]; then
            if mkdir "$path"; then
                made+=("$path")
            else
                err="cannot create $(shown_path "$WRAP_DIR")/"
            fi
        elif [[ ! -d "$path" ]]; then
            err="cannot create $(shown_path "$WRAP_DIR")/"
        fi
    done
    if [[ -n "$err" ]]; then
        wrapper_fail "$err"
    elif ! real_dir_ok; then
        wrapper_fail "$(shown_path "$WRAP_DIR")/ is $moved"
    elif ! WRAP_TMP="$(mktemp "$REAL_DIR/.${NAME}_wrapper.XXXXXX")"; then
        WRAP_TMP=""
        wrapper_fail "cannot create a file in $(shown_path "$WRAP_DIR")/"
    elif ! bash "$SCRIPT_DIR/make_wrapper.sh" text "$conf" "$NAME" "$WRAP_FILE" > "$WRAP_TMP"; then
        wrapper_fail "make_wrapper.sh refused the top information (see above)"
    elif [[ -e "$WRAP_FILE" || -L "$WRAP_FILE" ]] && ! bash "$SCRIPT_DIR/make_wrapper.sh" generated "$WRAP_FILE"; then
        wrapper_fail "$(shown_path "$WRAP_FILE") appeared during the run and was not generated by make ip: it is not replaced"
    else
        top="$(bash "$SCRIPT_DIR/enc_top.sh" records "$conf" | sed -n 's/^top //p')"
        if [[ -f "$WRAP_FILE" ]] && cmp -s "$WRAP_TMP" "$WRAP_FILE"; then
            rm -f "$WRAP_TMP"
            WRAP_TMP=""
            echo "[INFO] Wrapper unchanged: $(shown_path "$WRAP_FILE") (top $top)."
            return 0
        fi
        if ! real_dir_ok; then
            wrapper_fail "$(shown_path "$WRAP_DIR")/ is $moved"
        elif chmod "$(printf '%03o' $(( 0666 & ~0$(umask) )))" "$WRAP_TMP" &&
            mv -f "$WRAP_TMP" "$REAL_DIR/${NAME}_wrapper.v"; then
            WRAP_TMP=""
            echo "[INFO] Wrapper written: $(shown_path "$WRAP_FILE") (top $top). make ip writes it new at every run: a hand edit is lost."
            return 0
        else
            wrapper_fail "cannot write $(shown_path "$WRAP_FILE")"
        fi
    fi
    if [[ -n "$WRAP_TMP" ]]; then
        rm -f "$WRAP_TMP"
        WRAP_TMP=""
    fi
    for (( i = ${#made[@]} - 1; i >= 0; i-- )); do
        rmdir "${made[$i]}" 2>/dev/null || break
    done
}

# private_wrapper <entries> <hdl base>: every entry directory holds an
# encrypted result u_<name>_<NNN>.<ext> below src/hdl/enc/{v_src,vhd_src}/
# of the hdl base, and the first one u_<name>_top.conf that enc_top.sh
# accepts.
private_wrapper() {
    local entries="$1" base="$2" entry cat name lang dir f count any="" missing="" first=1 conf="" confs=0 msg top_entry="" files=()
    # create_project.sh checked the entries (enc_entries).
    for entry in $entries; do
        enc_entry_check "$entry" "$CATEGORIES" || usage
    done
    if [[ -z "$entries" || "$base" != /* || ! -d "$base" ]]; then
        usage
    fi
    for entry in $entries; do
        cat="${entry%%/*}"
        name="${entry#*/}"
        count=0
        for lang in v_src vhd_src; do
            dir="$base/src/hdl/enc/$lang/$cat/$name"
            if ! no_link_below "$base" "src/hdl/enc/$lang/$cat/$name"; then
                wrapper_fail "a symbolic link on the way to $(shown_path "$dir")/"
                return 0
            fi
            [[ -d "$dir" ]] || continue
            # The name is checked (enc_entry_check): only * expands.
            set +f
            files=("$dir"/u_"$name"_*)
            set -f
            for f in "${files[@]}"; do
                enc_result_ok "${f##*/}" "$name" "$lang" || continue
                if [[ -L "$f" ]]; then
                    wrapper_fail "an encrypted result is a symbolic link: $(shown_path "$f")"
                    return 0
                fi
                [[ -f "$f" ]] || continue
                count=$((count + 1))
            done
            f="$dir/u_${name}_top.conf"
            if [[ -n "$first" && ( -e "$f" || -L "$f" ) ]]; then
                conf="$f"
                confs=$((confs + 1))
            fi
        done
        if [[ -n "$first" ]]; then
            top_entry="$entry"
        fi
        first=""
        if (( count > 0 )); then
            any=1
        else
            missing="${missing:+$missing }$entry"
        fi
    done
    if [[ -z "$any" && "$confs" == 0 ]]; then
        echo "[INFO] No encrypted files of this IP yet (ENC_IPS: $entries): no wrapper was made."
        echo "[INFO] Put the sources into $(shown_path "$base/src/hdl/private/v_src/$CATEGORY/$NAME")/ (VHDL: $(shown_path "$base/src/hdl/private/vhd_src/$CATEGORY/$NAME")/) of the main checkout, encrypt there each directory of ENC_IPS (the first one with the top; NAME= when the source directory has another name than the entry), then run make ip again:"
        for entry in $entries; do
            echo "[INFO]   make encryption FILE=src/hdl/private/<v_src|vhd_src>/${entry%%/*}/<source directory> [NAME=${entry#*/}]"
        done
        echo "[INFO]   $(wrapper_command)"
        return 0
    fi
    if [[ -n "$missing" ]]; then
        wrapper_skip "no encrypted file u_<name>_<NNN>.<ext> in src/hdl/enc/{v_src,vhd_src}/<category>/<name>/ for $missing of ENC_IPS; run make encryption on the IP directory of each, then $(wrapper_command)"
        return 0
    fi
    if [[ "$confs" == 0 ]]; then
        wrapper_skip "no top information file u_${top_entry#*/}_top.conf in src/hdl/enc/{v_src,vhd_src}/$top_entry/ (the first entry of ENC_IPS holds the top); run make encryption on the whole IP directory of $top_entry, which writes it, then $(wrapper_command)"
        return 0
    fi
    if [[ "$confs" != 1 ]]; then
        wrapper_fail "u_${top_entry#*/}_top.conf lies in both src/hdl/enc/v_src/$top_entry/ and src/hdl/enc/vhd_src/$top_entry/; remove the one of the language that does not hold the top, then $(wrapper_command)"
        return 0
    fi
    if ! msg="$(bash "$SCRIPT_DIR/enc_top.sh" check "$conf" 2>&1)"; then
        wrapper_fail "$(shown_path "$conf") is refused: $msg"
        return 0
    fi
    wrapper_name_ok || return 0
    write_wrapper "$conf"
}

# source_wrapper <top>: the top information of an ai or import IP comes
# from its sources in place: common/tcl/hdl_top_info.tcl, run with
# Vivado on the design files of one language directory of the IP
# (v_src when it has one, else vhd_src; the generated wrapper is left
# out), with the other language directory and the design files of the
# category's common/ of the same kind as further sources, the include/
# of the IP and of the category's common/, and the top: HDL_TOP
# (default <name>); when HDL_TOP is the wrapper, the top that the
# generated wrapper names, else (no wrapper yet) the choice of the
# tool. The tool elaborates on the first part of the installation. Its
# files are written to a temporary directory outside every src/hdl,
# removed at the end; its Vivado log goes to the usual log place.
source_wrapper() {
    local hdl_top="$1" lang dir rel f vv status=0 reason log_dir log logref ip_files=() other_files=() common_files=() line
    local tool_top top_from give_top
    local mk_rel="ip_projects/$KIND/$CATEGORY/$NAME/Makefile" common_rel="src/hdl/$KIND/{v_src,vhd_src}/$CATEGORY/common/"
    local srcv="src/hdl/$KIND/v_src/$CATEGORY/$NAME" srch="src/hdl/$KIND/vhd_src/$CATEGORY/$NAME"
    local common_v="src/hdl/$KIND/v_src/$CATEGORY/common" common_h="src/hdl/$KIND/vhd_src/$CATEGORY/common"
    if [[ "$hdl_top" != - && ! "$hdl_top" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        usage
    fi
    for dir in "$srcv" "$srch" "$common_v" "$common_h"; do
        if ! no_link_below "$RTL_ROOT" "$dir"; then
            wrapper_fail "a symbolic link on the way to $dir/"
            return 0
        fi
        if [[ -d "$RTL_ROOT/$dir" && -n "$(find "$RTL_ROOT/$dir" -type l)" ]]; then
            wrapper_fail "a symbolic link below $dir/"
            return 0
        fi
    done
    # design_files <directory> <v_src|vhd_src>: the design files below
    # the directory (names only), one per line, sorted; the generated
    # wrapper and names that start with a dot are left out.
    design_files() {
        [[ -d "$RTL_ROOT/$1" ]] || return 0
        find "$RTL_ROOT/$1" -type f | LC_ALL=C sort | while IFS= read -r f; do
            [[ "$f" != "$WRAP_FILE" && "${f##*/}" != .* ]] || continue
            case "$2/${f##*/}" in
                v_src/*.[vV]|v_src/*.[sS][vV]|vhd_src/*.[vV][hH][dD]|vhd_src/*.[vV][hH][dD][lL])
                    printf '%s\n' "$f" ;;
            esac
        done
    }
    lang=v_src
    while IFS= read -r f; do [[ -z "$f" ]] || ip_files+=("$f"); done < <(design_files "$srcv" v_src)
    while IFS= read -r f; do [[ -z "$f" ]] || other_files+=("$f"); done < <(design_files "$srch" vhd_src)
    if [[ ${#ip_files[@]} -eq 0 ]]; then
        lang=vhd_src
        ip_files=(${other_files[@]+"${other_files[@]}"})
        other_files=()
    fi
    if [[ ${#ip_files[@]} -eq 0 ]]; then
        echo "[INFO] No design file in $srcv/ or $srch/ yet: no wrapper was made."
        echo "[INFO] Put the sources there; when the top module is not named $NAME, set HDL_TOP := <module> in $mk_rel; then run make ip again:"
        echo "[INFO]   $(wrapper_command)"
        return 0
    fi
    wrapper_name_ok || return 0
    while IFS= read -r f; do [[ -z "$f" ]] || common_files+=("$f"); done < <(design_files "$common_v" v_src; design_files "$common_h" vhd_src)
    for f in "${ip_files[@]}" ${other_files[@]+"${other_files[@]}"} ${common_files[@]+"${common_files[@]}"}; do
        rel="${f#"$RTL_ROOT"/}"
        if [[ ! "$rel" =~ ^[A-Za-z0-9_][A-Za-z0-9_./-]*$ ]]; then
            wrapper_fail "a design file name with other characters than A-Z a-z 0-9 _ . - below src/hdl/$KIND/ (rename it)"
            return 0
        fi
    done
    if [[ "$hdl_top" == - ]]; then
        wrapper_fail "HDL_TOP of the project Makefile is not one plain line 'HDL_TOP := <module>'"
        return 0
    fi
    # The top for the tool: HDL_TOP; for the wrapper itself the top
    # that the generated wrapper names, or the choice of the tool.
    tool_top="$hdl_top"
    top_from=hdl_top
    if [[ "$hdl_top" == "${NAME}_wrapper" ]]; then
        if [[ -e "$WRAP_FILE" || -L "$WRAP_FILE" ]]; then
            if ! tool_top="$(bash "$SCRIPT_DIR/make_wrapper.sh" top "$WRAP_FILE")"; then
                wrapper_fail "$(shown_path "$WRAP_FILE") names no top that make ip can read (its Dependencies line): remove it, and make ip finds the top"
                return 0
            fi
            top_from=wrapper
        else
            tool_top=""
            top_from=tool
        fi
    fi
    vv="$( (source "$SCRIPT_DIR/load_env.sh" && rtl_load_env > /dev/null 2>&1 &&
        printf '%s %s' "${ENABLE_VIVADO:-0}" "${VIVADO_VERSION:-}") 2>/dev/null)" || vv=""
    if [[ "${vv%% *}" != 1 || -z "${vv#* }" ]]; then
        echo "[INFO] Vivado is disabled on this machine (local/env.sh): the top information of the sources needs it, so no wrapper was made. Run $(wrapper_command) where Vivado is enabled."
        return 0
    fi
    # The log place: RTL_VIVADO_LOG_DIR (a relative value is relative to
    # the workspace root, the directory in which make runs) or
    # local/logs/vivado/, made absolute before Vivado runs in the
    # temporary directory.
    log_dir="${RTL_VIVADO_LOG_DIR:-$RTL_ROOT/local/logs/vivado}"
    if ! mkdir -p "$log_dir" || ! log_dir="$(cd "$log_dir" && pwd)"; then
        wrapper_fail "cannot create the log directory $log_dir/"
        return 0
    fi
    log="$log_dir/wrapper_${NAME}_$(date +%Y%m%d_%H%M%S)_$$"
    WRAP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/rtl_ip_wrapper.XXXXXX")" || {
        WRAP_WORK=""
        wrapper_fail "cannot create a temporary directory"
        return 0
    }
    mkdir "$WRAP_WORK/tool"
    {
        echo "lang $lang"
        printf 'file %s\n' "${ip_files[@]}"
        for f in ${other_files[@]+"${other_files[@]}"} ${common_files[@]+"${common_files[@]}"}; do
            printf 'source %s\n' "$f"
        done
        for dir in "src/hdl/$KIND/v_src/$CATEGORY/$NAME/include" "src/hdl/$KIND/v_src/$CATEGORY/common/include"; do
            if [[ -d "$RTL_ROOT/$dir" ]]; then
                printf 'incdir %s\n' "$RTL_ROOT/$dir"
            fi
        done
        if [[ -n "$tool_top" ]]; then
            printf 'top %s\n' "$tool_top"
        fi
        printf 'out %s\n' "$WRAP_WORK/top.conf"
        printf 'label the top information of %s\n' "$NAME"
        printf 'work %s\n' "$WRAP_WORK/tool"
        printf 'messages %s\n' "$WRAP_WORK/messages.txt"
    } > "$WRAP_WORK/args.txt"
    echo "[INFO] Reading the top of the sources with Vivado (about 1 to 3 minutes)..."
    # The temporary files of Vivado stay in the temporary directory.
    (cd "$WRAP_WORK/tool" && RTL_VIVADO_LOG_DIR="$log_dir" exec "$SCRIPT_DIR/run_vivado.sh" -mode batch -notrace \
        -log "$log.log" -journal "$log.jou" -tempDir "$WRAP_WORK/tool/tmp" \
        -source "$RTL_ROOT/common/tcl/hdl_top_info.tcl" -tclargs "$WRAP_WORK/args.txt") \
        > "$WRAP_WORK/tool.out" 2>&1 || status=$?
    # Only the [WARNING] lines and the result of the tool are shown, each
    # byte outside printable ASCII as ?.
    if [[ -f "$WRAP_WORK/messages.txt" && ! -L "$WRAP_WORK/messages.txt" ]]; then
        { grep -a '^\[WARNING\] ' "$WRAP_WORK/messages.txt" || true; } | LC_ALL=C tr -c ' -~\n' '?'
        reason="$({ sed -n 's/^\[RESULT\] //p' "$WRAP_WORK/messages.txt" || true; } | tail -n 1 | LC_ALL=C tr -c ' -~\n' '?')"
    else
        # The run stopped before the tool (run_vivado.sh, load_env.sh).
        reason="$({ sed -n 's/^\[ERROR\] //p' "$WRAP_WORK/tool.out" || true; } | tail -n 1 | LC_ALL=C tr -c ' -~\n' '?')"
    fi
    logref=""
    if [[ -f "$log.log" ]]; then
        logref=". Log of the run: $(shown_path "$log").log"
    fi
    case "$status" in
        0)
            if ! line="$(bash "$SCRIPT_DIR/enc_top.sh" check "$WRAP_WORK/top.conf" 2>&1)"; then
                wrapper_fail "the top information of the run is refused: $line$logref"
            else
                write_wrapper "$WRAP_WORK/top.conf"
            fi ;;
        2)
            # The advice of the tool, worded for the settings of make ip.
            reason="${reason#not_written: }"
            case "$top_from:$reason" in
                hdl_top:"$TOOL_NO_TOP"*)
                    reason="HDL_TOP := $hdl_top names no module or entity of the design files in src/hdl/$KIND/$lang/$CATEGORY/$NAME/ (the other language directory and $common_rel do not count): set HDL_TOP := <module> in $mk_rel" ;;
                wrapper:"$TOOL_NO_TOP"*)
                    reason="the generated wrapper $(shown_path "$WRAP_FILE") names the top $tool_top, which is no module or entity of the design files in src/hdl/$KIND/$lang/$CATEGORY/$NAME/ (the other language directory and $common_rel do not count): remove that wrapper, and make ip finds the top" ;;
            esac
            case "$top_from" in
                hdl_top) give_top="set HDL_TOP := <module> in $mk_rel" ;;
                wrapper) give_top="remove the generated wrapper $(shown_path "$WRAP_FILE"), which names the top, and make ip finds the top" ;;
                *) give_top="set HDL_TOP := <module> in $mk_rel for one run of make ip (the wrapper then names the top), then set HDL_TOP := ${NAME}_wrapper again" ;;
            esac
            reason="${reason//"$TOOL_GIVE_TOP"/$give_top}"
            reason="${reason//"$TOOL_GIVE_DEPS"/make ip reads the sources of the IP and of $common_rel only}"
            wrapper_fail "$reason$logref" ;;
        *)
            wrapper_fail "the top information tool failed (exit status $status${reason:+: $reason})$logref" ;;
    esac
    rm -rf "$WRAP_WORK"
    WRAP_WORK=""
}

if [[ "$KIND" == private ]]; then
    private_wrapper "$5" "$6"
else
    source_wrapper "$5"
fi
if [[ -n "$FAILED" ]]; then
    exit 1
fi
exit 0
