#!/usr/bin/env bash

set -euo pipefail

# Names are compared as they are written, whatever shell options the
# environment brings (BASHOPTS), and are never expanded as patterns.
shopt -u nocasematch
set -f
export LC_ALL=C

# ============================================================
# RTL Workspace Top Information Reader (u_<name>_top.conf)
# ============================================================
# Reads the top information file that make encryption writes beside
# the encrypted results (src/hdl/enc/<lang>/<category>/<name>/
# u_<name>_top.conf): the top module, its parameters, and its ports.
# The only reader of these files: every tool reads them through this
# script (run_encrypt.sh before it replaces or removes one,
# common/tcl/hdl_top_info.tcl for the hand edits of an earlier file,
# make ip for the wrapper).
# Usage: enc_top.sh check <file>     exit 0 and print nothing when the
#                                    file is accepted
#        enc_top.sh records <file>   print the records in the
#                                    normalized form below
#
# Records, one per line; the text from a # to the end of the line is
# a comment; fields are separated by spaces or tabs; blank lines are
# skipped:
#   top <module>
#   param <name> <type> <default> <open|fixed>
#   port <input|output|inout> <name> <left> <right> [<counts>]
# <module> and <name>: a Verilog identifier (a letter or _, then
#   letters, digits, _; at most 255 characters; no $ and no escaped
#   name) that is no keyword of Verilog (IEEE 1364-2005, which holds
#   every keyword of 1364-2001 and uwire). Parameters and ports share
#   one name space: no name twice, also not in another letter case
#   (Vivado and VHDL compare some names without letter case).
# <type> and <default>, as the wrapper declares the parameter:
#   integer  32-bit signed: 0 or -?[1-9][0-9]*, -2147483648 to
#            2147483647
#   real     -?digits[.digits][e|E[+|-]digits], at most 64 characters
#   vector   a sized literal of 1 to 1024 bits: <W>'d<decimal>
#            (unsigned, W at most 62, value below 2^W), <W>'h<hex> or
#            <W>'sh<hex> (lower case, exactly one digit per 4 bits,
#            the first digit within the width), <W>'b<bits> or
#            <W>'sb<bits> (0 1 x z, exactly W digits; the line limit
#            holds it below 1000 bits)
#   string   "<text>": printable ASCII without space, ", \ and #
#   other    a type the wrapper cannot pass on; the default is
#            always - (so the parameter is fixed)
#   The default - (any type) means that the value cannot be written
#   here; such a parameter is fixed.
# open:  the wrapper has the parameter and passes it on; fixed: the
#   wrapper leaves the default of the top.
# <left> <right>: - - for a scalar port; else each a decimal integer
#   (0 or -?[1-9] and at most 9 digits) or an expression of integers
#   (0 or [1-9] and at most 9 digits), names of open parameters,
#   + - * / and parentheses, without blanks and without a sign in
#   front of an operand (at most 32 open parentheses).
# <counts>: a packed array port (logic [3:0][15:0] x): the element
#   counts of its outer dimensions, outermost first, 1 to 3 decimal
#   integers from 1 to 4096 joined by x (4, 4x2, 2x3x4); numbers only,
#   never an expression. <left> <right> are then the bounds of one
#   element (never - -), and the port has (product of the counts) x
#   (element width) bits; the reader checks no limit on that total.
#   Each outer dimension is [<count>-1:0]: the wrapper names element
#   <i> (<i>_<j>, ...) by that index.
# Exactly one top line; at most 8192 lines; each line at most 1000
# characters (a larger file is refused before a line is read); the
# whole file only printable ASCII, tabs, and line feeds.
#
# Normalized form (records): the top line first, then the param
# lines, then the port lines, each in file order, the fields
# separated by one space, without comments:
#   top <module>
#   param <name> <type> <default> <open|fixed>
#   port <input|output|inout> <name> <left> <right> [<counts>]
# No field holds a blank, so a caller splits a line at its spaces.
#
# A refused file prints nothing on stdout, one [ERROR] line on stderr,
# and exits 1. A message names the file by its last path component
# and the line number and shows at most the offending field (cut
# after 64 characters); the file holds only printable ASCII, and the
# name of the file is shown with ? for every other byte. A file is
# refused when it is missing, unreadable, a symbolic link, or not a
# regular file, or breaks any rule above.
# Compatible with macOS Bash 3.2.

MAX_LINES=8192
MAX_LINE=1000
MAX_NAME=255
MAX_DEPTH=32
LETTERS="abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
DIGITS="0123456789"
BLANK=$' \t'
# Keywords of IEEE 1364-2005 (1364-2001 and uwire).
KEYWORDS=" always and assign automatic begin buf bufif0 bufif1 case casex casez cell cmos config deassign default defparam design disable edge else end endcase endconfig endfunction endgenerate endmodule endprimitive endspecify endtable endtask event for force forever fork function generate genvar highz0 highz1 if ifnone incdir include initial inout input instance integer join large liblist library localparam macromodule medium module nand negedge nmos nor noshowcancelled not notif0 notif1 or output parameter pmos posedge primitive pull0 pull1 pulldown pullup pulsestyle_ondetect pulsestyle_onevent rcmos real realtime reg release repeat rnmos rpmos rtran rtranif0 rtranif1 scalared showcancelled signed small specify specparam strong0 strong1 supply0 supply1 table task time tran tranif0 tranif1 tri tri0 tri1 triand trior trireg unsigned use uwire vectored wait wand weak0 weak1 while wire wor xnor xor "

fail() { echo "[ERROR] $*" >&2; exit 1; }

usage() { fail "Usage: enc_top.sh <check|records> <file>"; }

[[ $# -eq 2 ]] || usage
case "$1" in
    check|records) MODE="$1" ;;
    *) usage ;;
esac
FILE="$2"
[[ -n "$FILE" ]] || usage
LABEL="$(printf '%s' "${FILE##*/}" | tr -c ' -~' '?')"

if [[ -L "$FILE" ]]; then
    fail "The top information file is a symbolic link: $LABEL"
fi
[[ -f "$FILE" ]] ||
    fail "The top information file is missing or not a regular file: $LABEL"
[[ -r "$FILE" ]] ||
    fail "Cannot read the top information file: $LABEL"
# read drops NUL bytes; a file that holds one is refused.
size="$(wc -c < "$FILE")" && kept="$(tr -d '\000' < "$FILE" | wc -c)" ||
    fail "Cannot read the top information file: $LABEL"
(( size == kept )) ||
    fail "The top information file holds a NUL byte: $LABEL"
# The largest file of MAX_LINES lines of MAX_LINE characters; checked
# before any line is read.
(( size <= MAX_LINES * (MAX_LINE + 1) )) ||
    fail "The top information file is larger than $MAX_LINES lines of $MAX_LINE characters can be: $LABEL"
other="$(tr -d '\t\n -~' < "$FILE" | wc -c)" ||
    fail "Cannot read the top information file: $LABEL"
(( other == 0 )) ||
    fail "The top information file holds a byte other than printable ASCII, a tab, or a line feed: $LABEL"

# shown <field>: the field, cut after 64 characters.
shown() {
    if (( ${#1} > 64 )); then
        printf '%s...' "${1:0:64}"
    else
        printf '%s' "$1"
    fi
}

# bad <text> <field>: refuse the current line.
bad() { fail "Line $n of $LABEL: $1: $(shown "$2")"; }

# is_name <text>: a Verilog identifier that is no keyword.
is_name() {
    local s="$1"
    (( ${#s} >= 1 && ${#s} <= MAX_NAME )) || return 1
    case "$s" in
        [${LETTERS}_]*) ;;
        *) return 1 ;;
    esac
    case "$s" in
        *[!${LETTERS}${DIGITS}_]*) return 1 ;;
    esac
    case "$KEYWORDS" in
        *" $s "*) return 1 ;;
    esac
    return 0
}

# is_int <text> <max digits>: 0 or [1-9] and at most <max> digits.
is_uint() {
    local s="$1"
    [[ "$s" == 0 ]] && return 0
    (( ${#s} >= 1 && ${#s} <= $2 )) || return 1
    case "$s" in
        [123456789]*) ;;
        *) return 1 ;;
    esac
    case "$s" in
        *[!${DIGITS}]*) return 1 ;;
    esac
    return 0
}

# integer_ok <text>: a decimal 32-bit signed value.
integer_ok() {
    local s="$1" mag
    if [[ "$s" == -* ]]; then
        mag="${s#-}"
        [[ "$mag" != 0 ]] || return 1
        is_uint "$mag" 10 || return 1
        (( 10#$mag <= 2147483648 )) || return 1
    else
        is_uint "$s" 10 || return 1
        (( 10#$s <= 2147483647 )) || return 1
    fi
    return 0
}

REAL_RULE='^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$'
real_ok() {
    (( ${#1} <= 64 )) && [[ "$1" =~ $REAL_RULE ]]
}

VECTOR_RULE="^([123456789][0-9]{0,3})'(s?)([dhb])([0-9a-z]+)\$"
vector_ok() {
    local w s base digits count first limit
    [[ "$1" =~ $VECTOR_RULE ]] || return 1
    w="${BASH_REMATCH[1]}"; s="${BASH_REMATCH[2]}"
    base="${BASH_REMATCH[3]}"; digits="${BASH_REMATCH[4]}"
    (( 10#$w <= 1024 )) || return 1
    case "$base" in
        b)
            case "$digits" in *[!01xz]*) return 1 ;; esac
            (( ${#digits} == 10#$w )) || return 1
            ;;
        h)
            case "$digits" in *[!0123456789abcdef]*) return 1 ;; esac
            count=$(( (10#$w + 3) / 4 ))
            (( ${#digits} == count )) || return 1
            first=$(( 16#${digits:0:1} ))
            limit=$(( 1 << (10#$w - 4 * (count - 1)) ))
            (( first < limit )) || return 1
            ;;
        d)
            [[ -z "$s" ]] || return 1
            (( 10#$w <= 62 )) || return 1
            is_uint "$digits" 19 || return 1
            # 19 digits from 2^63 on wrap to a negative number.
            (( 10#$digits >= 0 )) || return 1
            (( 10#$digits < (1 << 10#$w) )) || return 1
            ;;
    esac
    return 0
}

string_ok() {
    local s="$1" inner
    (( ${#s} >= 2 )) || return 1
    [[ "$s" == \"*\" ]] || return 1
    inner="${s:1:${#s}-2}"
    case "$inner" in
        *[\"\\#\ ]*) return 1 ;;
    esac
    return 0
}

# counts_ok <field>: 1 to 3 integers from 1 to 4096 joined by x.
COUNTS_RULE='^[123456789][0-9]{0,3}(x[123456789][0-9]{0,3}){0,2}$'
counts_ok() {
    local c IFS=x
    [[ "$1" =~ $COUNTS_RULE ]] || return 1
    for c in $1; do
        (( 10#$c <= 4096 )) || return 1
    done
    return 0
}

# expr_ok <field>: an expression of the grammar above. EXPR_IDS: the
# names it holds, separated and enclosed by spaces.
EXPR_IDS=" "
expr_ok() {
    local s="$1" want=operand depth=0 tok
    EXPR_IDS=" "
    while [[ -n "$s" ]]; do
        if [[ "$want" == operand ]]; then
            case "$s" in
                "("*)
                    depth=$((depth + 1))
                    (( depth <= MAX_DEPTH )) || return 1
                    s="${s:1}"
                    ;;
                [${DIGITS}]*)
                    tok="${s%%[!${DIGITS}]*}"
                    is_uint "$tok" 9 || return 1
                    s="${s:${#tok}}"
                    want=operator
                    ;;
                [${LETTERS}_]*)
                    tok="${s%%[!${LETTERS}${DIGITS}_]*}"
                    is_name "$tok" || return 1
                    EXPR_IDS="$EXPR_IDS$tok "
                    s="${s:${#tok}}"
                    want=operator
                    ;;
                *) return 1 ;;
            esac
        else
            case "$s" in
                [-+*/]*)
                    s="${s:1}"
                    want=operand
                    ;;
                ")"*)
                    (( depth > 0 )) || return 1
                    depth=$((depth - 1))
                    s="${s:1}"
                    ;;
                *) return 1 ;;
            esac
        fi
    done
    [[ "$want" == operator && "$depth" == 0 ]]
}

# bound_ok <field>: an integer or an expression; IDS collects the
# names of the expressions of the line.
bound_ok() {
    local s="$1" mag
    if [[ "$s" == -* ]]; then
        mag="${s#-}"
        if [[ "$mag" != 0 ]] && is_uint "$mag" 9; then return 0; fi
    elif is_uint "$s" 9; then
        return 0
    fi
    expr_ok "$s" || return 1
    IDS="$IDS${EXPR_IDS# }"
    return 0
}

TOP=""
TOP_LINE=0
P_NAME=(); P_TYPE=(); P_DEF=(); P_STATE=()
R_DIR=(); R_NAME=(); R_LEFT=(); R_RIGHT=(); R_COUNTS=(); R_LINE=(); R_IDS=()
# PARAMS: " <name>:<state> " of every parameter.
PARAMS=" "
# NAMES: "<name> <line>" of every parameter and port, one per line.
NAMES=""
n=0
while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    (( n <= MAX_LINES )) ||
        fail "$LABEL holds more than $MAX_LINES lines."
    (( ${#line} <= MAX_LINE )) ||
        fail "Line $n of $LABEL is longer than $MAX_LINE characters."
    line="${line%%#*}"
    if [[ -z "${line//[$BLANK]/}" ]]; then
        continue
    fi
    F=()
    IFS="$BLANK" read -r -a F <<< "$line"
    case "${F[0]}" in
        top)
            (( ${#F[@]} == 2 )) || bad "a top line has 2 fields" "${F[0]}"
            [[ -z "$TOP" ]] || bad "a second top line (the first is line $TOP_LINE)" "${F[1]}"
            is_name "${F[1]}" || bad "not a Verilog identifier, or a keyword" "${F[1]}"
            TOP="${F[1]}"
            TOP_LINE=$n
            ;;
        param)
            (( ${#F[@]} == 5 )) || bad "a param line has 5 fields" "${F[0]}"
            name="${F[1]}"; type="${F[2]}"; def="${F[3]}"; state="${F[4]}"
            is_name "$name" || bad "not a Verilog identifier, or a keyword" "$name"
            case "$state" in
                open|fixed) ;;
                *) bad "not open or fixed" "$state" ;;
            esac
            if [[ "$def" == - ]]; then
                case "$type" in
                    integer|real|vector|string|other) ;;
                    *) bad "unknown parameter type" "$type" ;;
                esac
                [[ "$state" == fixed ]] ||
                    bad "a parameter without a default (-) is fixed" "$name"
            else
                case "$type" in
                    integer) integer_ok "$def" || bad "not an integer default" "$def" ;;
                    real)    real_ok "$def" || bad "not a real default" "$def" ;;
                    vector)  vector_ok "$def" || bad "not a vector default" "$def" ;;
                    string)  string_ok "$def" || bad "not a string default" "$def" ;;
                    other)   bad "the default of the type other is -" "$def" ;;
                    *) bad "unknown parameter type" "$type" ;;
                esac
            fi
            P_NAME+=("$name"); P_TYPE+=("$type"); P_DEF+=("$def"); P_STATE+=("$state")
            PARAMS="$PARAMS$name:$state "
            NAMES="$NAMES$name $n"$'\n'
            ;;
        port)
            (( ${#F[@]} == 5 || ${#F[@]} == 6 )) ||
                bad "a port line has 5 fields, or 6 with element counts" "${F[0]}"
            dir="${F[1]}"; name="${F[2]}"; left="${F[3]}"; right="${F[4]}"
            counts="${F[5]:-}"
            case "$dir" in
                input|output|inout) ;;
                *) bad "not input, output, or inout" "$dir" ;;
            esac
            is_name "$name" || bad "not a Verilog identifier, or a keyword" "$name"
            IDS=" "
            if [[ "$left" == - || "$right" == - ]]; then
                [[ "$left" == - && "$right" == - ]] ||
                    bad "a scalar port has - -, a vector port two bounds" "$name"
                [[ -z "$counts" ]] ||
                    bad "a port with element counts has the two bounds of one element" "$name"
            else
                bound_ok "$left" || bad "not an integer or an expression" "$left"
                bound_ok "$right" || bad "not an integer or an expression" "$right"
            fi
            if [[ -n "$counts" ]]; then
                counts_ok "$counts" ||
                    bad "not element counts (1 to 3 integers from 1 to 4096 joined by x)" "$counts"
            fi
            R_DIR+=("$dir"); R_NAME+=("$name"); R_LEFT+=("$left"); R_RIGHT+=("$right")
            R_COUNTS+=("$counts"); R_LINE+=("$n"); R_IDS+=("$IDS")
            NAMES="$NAMES$name $n"$'\n'
            ;;
        *)
            bad "unknown record (top, param, port)" "${F[0]}"
            ;;
    esac
done < "$FILE"

[[ -n "$TOP" ]] || fail "$LABEL holds no top line."

# Every name in an expression is an open parameter.
i=0
while (( i < ${#R_NAME[@]} )); do
    n="${R_LINE[$i]}"
    for id in ${R_IDS[$i]}; do
        case "$PARAMS" in
            *" $id:open "*) ;;
            *" $id:fixed "*) bad "the expression names a fixed parameter" "$id" ;;
            *) bad "the expression names no parameter of the file" "$id" ;;
        esac
    done
    i=$((i + 1))
done

# No name twice, compared without letter case.
dup="$(printf '%s' "$NAMES" | awk '
    { k = tolower($1) }
    (k in seen) { print $2 " " seen[k] " " $1; exit }
    { seen[k] = $2 }
')" || fail "Cannot compare the names of $LABEL."
if [[ -n "$dup" ]]; then
    read -r n first name <<< "$dup"
    bad "the name of line $first again (names are compared without letter case)" "$name"
fi

if [[ "$MODE" == records ]]; then
    printf 'top %s\n' "$TOP"
    i=0
    while (( i < ${#P_NAME[@]} )); do
        printf 'param %s %s %s %s\n' "${P_NAME[$i]}" "${P_TYPE[$i]}" "${P_DEF[$i]}" "${P_STATE[$i]}"
        i=$((i + 1))
    done
    i=0
    while (( i < ${#R_NAME[@]} )); do
        if [[ -n "${R_COUNTS[$i]}" ]]; then
            printf 'port %s %s %s %s %s\n' "${R_DIR[$i]}" "${R_NAME[$i]}" "${R_LEFT[$i]}" "${R_RIGHT[$i]}" "${R_COUNTS[$i]}"
        else
            printf 'port %s %s %s %s\n' "${R_DIR[$i]}" "${R_NAME[$i]}" "${R_LEFT[$i]}" "${R_RIGHT[$i]}"
        fi
        i=$((i + 1))
    done
fi
exit 0
