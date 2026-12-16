# ============================================================
# RTL Workspace Names of Encrypted Results
# ============================================================
# Sourced, not run: defines functions only and changes nothing when it
# is sourced (no variable, no shell option, no output). The rules of
# the names below src/hdl/enc/<lang>/<category>/<name>/ for every tool
# that takes such a name: NAME and DEPS of make encryption
# (run_encrypt.sh), ENC of make ip and ENC_IPS of a project Makefile
# (create_project.sh, ip_wrapper.sh, run_sim.sh), and the numbers of the
# design files (enc_designs: run_sim.sh orders the results of
# make sim SRC=enc by them; run_encrypt.sh numbers them itself, by the
# same rule). The callers word their messages themselves. The letters
# are listed one by one, so no locale widens them. Compatible with
# macOS Bash 3.2.

# enc_name_ok <name>: a name of encrypted results: a letter, then
# letters, digits, _, and no reserved name of the tree (common private
# import ai src hdl v_src vhd_src include enc instance rtl_common) in
# any letter case.
enc_name_ok() {
    local rule='^[abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ][abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_]*$'
    [[ "$1" =~ $rule ]] || return 1
    case " $(printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z') " in
        " common "|" private "|" import "|" ai "|" src "|" hdl "|" v_src "|" vhd_src "|" include "|" enc "|" instance "|" rtl_common ")
            return 1 ;;
    esac
    return 0
}

# enc_in_list <word> <list>: the word is one of the lines of the list
# (for example the output of hdl_categories.sh); an empty word is in
# no list.
enc_in_list() {
    local line
    [[ -n "$1" ]] || return 1
    while IFS= read -r line; do
        if [[ "$line" == "$1" ]]; then
            return 0
        fi
    done <<< "$2"
    return 1
}

# enc_entry_check <entry> <category list>: an entry <category>/<name>.
# Returns 0, or 1 when it is not <category>/<name> (no /, more than
# one, or an empty part), 2 when the category is not a line of the
# list, 3 when the name breaks the rule of enc_name_ok.
enc_entry_check() {
    local cat="${1%%/*}" name="${1#*/}"
    if [[ "$1" != */* || "$name" == */* || -z "$cat" || -z "$name" ]]; then
        return 1
    fi
    enc_in_list "$cat" "$2" || return 2
    enc_name_ok "$name" || return 3
}

# enc_result_ok <file name> <name> <v_src|vhd_src>: the file name is a
# numbered result of that name in that language directory:
# u_<name>_<NNN>.<ext>, NNN three digits, <ext> a design extension of
# the language directory in lower case (v sv, vhd vhdl). A name with
# other characters than those of enc_name_ok has no results.
enc_result_ok() {
    local rule='^[abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ][abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_]*$'
    [[ "$2" =~ $rule ]] || return 1
    case "$3" in
        v_src) rule="^u_${2}_[0123456789][0123456789][0123456789]\\.(v|sv)\$" ;;
        vhd_src) rule="^u_${2}_[0123456789][0123456789][0123456789]\\.(vhd|vhdl)\$" ;;
        *) return 1 ;;
    esac
    [[ "$1" =~ $rule ]]
}

# enc_designs <IP directory> <v_src|vhd_src>: sets ENC_DESIGNS to the
# design files below the IP directory in the order in which make
# encryption numbers them (run_encrypt.sh): the paths below the
# directory of every .v .sv (v_src) or .vhd .vhdl (vhd_src) file, any
# letter case, in byte order (LC_ALL=C), without the top wrapper that
# make ip generates (<ip_name>_wrapper.v directly in the directory whose
# first line is the mark of make_wrapper.sh). The file at index i has
# the number i + 1. Names only. Returns 1 with ENC_DESIGNS empty when
# the directory holds a symbolic link, cannot be read in full, or holds
# a name with a line feed (make encryption refuses each).
enc_designs() {
    local dir="$1" lang="$2" list path rel
    local wrapper="${1##*/}_wrapper.v"
    ENC_DESIGNS=()
    [[ -d "$dir" && ! -L "$dir" ]] || return 1
    list="$(find "$dir" -type l -print 2>/dev/null)" && [[ -z "$list" ]] || return 1
    list="$(find "$dir" -type f -print 2>/dev/null | LC_ALL=C sort)" || return 1
    while IFS= read -r path; do
        [[ -n "$path" ]] || continue
        rel="${path#"$dir"/}"
        if [[ "$rel" == "$path" ]]; then
            ENC_DESIGNS=()
            return 1
        fi
        case "$lang/$rel" in
            v_src/*.[vV]|v_src/*.[sS][vV]|vhd_src/*.[vV][hH][dD]|vhd_src/*.[vV][hH][dD][lL]) ;;
            *) continue ;;
        esac
        if [[ "$lang" == v_src && "$rel" == "$wrapper" ]] &&
            bash "$(dirname -- "${BASH_SOURCE[0]}")/make_wrapper.sh" generated "$path" >/dev/null 2>&1; then
            continue
        fi
        ENC_DESIGNS+=("$rel")
    done <<< "$list"
}
