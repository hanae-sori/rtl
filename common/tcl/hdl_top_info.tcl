# ============================================================
# Top Information of an HDL File Set (u_<name>_top.conf)
# ============================================================
# Usage (through common/scripts/run_encrypt.sh, make encryption):
#   vivado -mode batch -source hdl_top_info.tcl -tclargs <argument file>
#
# Finds the top module of the design files of a run, its parameters,
# and its ports with Vivado, and writes them as the records that
# common/scripts/enc_top.sh reads (u_<name>_top.conf). It reads no
# source itself and copies no line of a source: every value comes
# from the tool (elaborated cells, ports, and the IP packager).
#
# Argument file: one setting per line, "<key> <value>" (the value is
# the rest of the line, blanks included):
#   lang <v_src|vhd_src>   language directory of the run
#   file <path>            a design file of the run (a plain work copy);
#                          at least one; .v .sv .vhd .vhdl
#   source <path>          a further plain source for the elaboration:
#                          the other language directory of the IP,
#                          shared code (repeated, optional)
#   dep <path>             an encrypted dependency file (DEPS=;
#                          repeated, optional)
#   incdir <path>          an include directory (repeated, optional)
#   top <module>           the top (TOP=); a module or entity that a
#                          design file of the run defines, else the
#                          file is not written; empty or missing: the
#                          choice of the tool among the files of the
#                          run (find_top on them alone)
#   out <path>             the file to write: written as <path>.part,
#                          checked with enc_top.sh, then renamed, so it
#                          is written completely or not at all
#   old <path>             an earlier file whose hand edits are taken
#                          over (optional; read through enc_top.sh)
#   label <text>           the name of the file in messages (default:
#                          the last component of out)
#   work <dir>             an existing directory for the files of the
#                          tool (shim, packager output); the caller
#                          removes it
#   messages <path>        the lines for the caller (written at the end)
#
# The messages file holds lines "[INFO] ...", "[WARNING] ..." for the
# caller to print as they are, and as its last line one of
#   [RESULT] written
#   [RESULT] not_written: <reason and what to give>
#   [RESULT] error: <text>
# The same lines go to stdout with the prefix "top_info: " (for the
# log). Read the messages file, not stdout: the tool prints messages
# of the design on stdout as well. The lines name the top, its
# parameters, and its ports, and no other name of the design.
# Exit status: 0 written, 2 not written, 1 error (the messages file
# is written in every case that the arguments allow).
#
# A SystemVerilog or Verilog top:
#   - The design is elaborated with a generated shim module that
#     instantiates the top (synth_design -rtl). The ports are the pins
#     of the instance (bus name, direction, left, right). A packed
#     multi-dimensional port, which the tool shows as one bus per
#     element (x[i], x[i][j]), is written as the bounds of one element
#     and the element counts, after one more elaboration in which
#     a shim wire on each such port shows where each element lies:
#     only an order of [n-1:0] in every outer dimension can be named
#     by counts; any other (for example [0:n-1] or [n:1]) is written
#     as one vector of the total width, with a [WARNING].
#   - The parameters are the properties of the instance that a cell
#     without parameters does not have (taken from a first
#     elaboration of a module without parameters) and that hold a
#     value. A parameter whose name is a property of every cell (for
#     example ID, NAME, TYPE, in any letter case) is not found, nor is
#     a string parameter whose default is empty.
#   - Each parameter is elaborated again at two other values, given
#     to the shim instance (#(.P(v))); the tool refuses a name that is
#     no parameter. When an elaboration fails, the instance does not
#     show the value, or any port differs from the default, the
#     parameter is fixed; else it is open. When no test value
#     elaborates, the default itself is given; when that fails too,
#     the property is no parameter (an attribute) and is left out.
#   - Test values: integer and vector d: d/2 and 2d for a power of
#     two from 2, 2 and 4 for 1, 1 and 2 for 0, d+1 and 2d for other
#     positive d, d-1 and 2d for negative d, then d+1, d-1, d+2, d-2,
#     as far as they fit the type (a 1-bit vector has one other
#     value); a vector with x or z bits: all 0 and all 1. real d: 2d
#     and d+1.0 (1.0 and 2.0 for 0.0). string: "a" and "bb" (another
#     one when the default is one of them).
#   - Hand edits: from the earlier file, a port line whose
#     width is an expression and the open state of a parameter are
#     taken over when every expression gives the measured left and
#     right (of one element for a packed port, whose element counts
#     must equal the measured ones) at the default and at both test
#     values of each parameter it names, and when, for a parameter set
#     open by hand, every port gives the measured left, right, and
#     element counts at both test values of it. A parameter that
#     changes element counts stays fixed: counts are numbers only. An
#     edit that fails is dropped with a [WARNING] that names the line.
# A VHDL top: ports from the elaboration of the entity,
# parameters and width expressions from ipx::infer_core. A width
# expression of the packager is translated into the record form;
# one that does not translate, names a parameter that is not open,
# or does not give the elaborated width at the defaults is written
# as the numbers of the elaboration, and the parameters it names are
# fixed. A VHDL top is always written new (no hand edit is taken
# over). When the packager cannot read the top (for example a
# function in a port width), the top has a port of an array type, or
# the packager's result differs from the elaboration (another entity,
# other port names, or other numbers of a port without a width
# expression, for example a port of an integer range), its generics
# are measured as those of a SystemVerilog top (with an [INFO] line).
# The name of a VHDL top is written as the entity declares it, also
# when TOP gives it in another letter case.
# The elaboration takes the first part that Vivado lists; the code read
# in place and the dependencies are compiled in the order of their
# dependencies (a package before the code that imports it).
#
# Types that the wrapper passes on (measured with Vivado 2023.1, see
# README.md, HDL Encryption): integer, real, vector, string.

namespace eval hti {
    variable msgs {}
    variable msg_file ""
    variable n 0
    variable part ""
    variable work ""
    variable checker [file normalize [file join [file dirname [info script]] .. scripts enc_top.sh]]
    variable shim_name hdl_top_info_shim
    variable shim ""
    variable label ""
    variable elabs 0
    variable measured 0
    variable flat {}
}

# ------------------------------------------------------------
# Messages and the end of the run
# ------------------------------------------------------------

proc hti::say {level text} {
    variable msgs
    lappend msgs "\[$level\] $text"
    puts "top_info: \[$level\] $text"
}

proc hti::finish {code kind {text ""}} {
    variable msgs
    variable msg_file
    set last "\[RESULT\] $kind"
    if {$text ne ""} { append last ": $text" }
    lappend msgs $last
    puts "top_info: $last"
    if {$msg_file ne ""} {
        if {[catch {
            set f [open $msg_file w]
            foreach line $msgs { puts $f $line }
            close $f
        }]} {
            puts "top_info: cannot write the messages file"
            set code 1
        }
    }
    exit $code
}

proc hti::not_written {text} { hti::finish 2 not_written $text }

# ------------------------------------------------------------
# Arguments
# ------------------------------------------------------------

proc hti::read_args {path} {
    variable msg_file
    if {[catch {
        set f [open $path r]
        set text [read $f]
        close $f
    }]} {
        puts "top_info: \[RESULT\] error: cannot read the argument file"
        exit 1
    }
    set a(lang) ""; set a(top) ""; set a(out) ""; set a(old) ""
    set a(label) ""; set a(work) ""; set a(messages) ""
    set a(file) {}; set a(source) {}; set a(dep) {}; set a(incdir) {}
    set bad ""
    foreach line [split $text "\n"] {
        if {$line eq ""} { continue }
        set sp [string first " " $line]
        if {$sp < 0} {
            set key $line; set val ""
        } else {
            set key [string range $line 0 [expr {$sp - 1}]]
            set val [string range $line [expr {$sp + 1}] end]
        }
        switch -- $key {
            file - source - dep - incdir { lappend a($key) $val }
            lang - top - out - old - label - work - messages { set a($key) $val }
            default { set bad "unknown key in the argument file" }
        }
    }
    set msg_file $a(messages)
    if {$msg_file eq ""} {
        puts "top_info: \[RESULT\] error: no messages file in the argument file"
        exit 1
    }
    if {$bad ne ""} { hti::finish 1 error $bad }
    return [array get a]
}

# ------------------------------------------------------------
# Expressions of the record form: integers (0 or [1-9], at most 9
# digits), names, + - * /, parentheses, no blanks, no sign in front
# of an operand, at most 32 open parentheses. A tree:
# {num <v>} {id <name>} {op <o> <left> <right>}.
# ------------------------------------------------------------

proc hti::parse_expr {text} {
    if {$text eq "" || [regexp {[^0-9A-Za-z_+*/()-]} $text]} { error "characters" }
    set toks [regexp -all -inline {[0-9]+|[A-Za-z_][A-Za-z0-9_]*|[-+*/()]} $text]
    if {[join $toks ""] ne $text} { error "tokens" }
    set pos 0
    set tree [hti::p_sum $toks pos 0]
    if {$pos != [llength $toks]} { error "trailing" }
    return $tree
}

proc hti::p_sum {toks posv depth} {
    upvar 1 $posv pos
    set left [hti::p_prod $toks pos $depth]
    while {$pos < [llength $toks] && [lindex $toks $pos] in {+ -}} {
        set o [lindex $toks $pos]
        incr pos
        set right [hti::p_prod $toks pos $depth]
        set left [list op $o $left $right]
    }
    return $left
}

proc hti::p_prod {toks posv depth} {
    upvar 1 $posv pos
    set left [hti::p_atom $toks pos $depth]
    while {$pos < [llength $toks] && [lindex $toks $pos] in {* /}} {
        set o [lindex $toks $pos]
        incr pos
        set right [hti::p_atom $toks pos $depth]
        set left [list op $o $left $right]
    }
    return $left
}

proc hti::p_atom {toks posv depth} {
    upvar 1 $posv pos
    if {$pos >= [llength $toks]} { error "end" }
    set t [lindex $toks $pos]
    incr pos
    if {$t eq "("} {
        if {$depth >= 32} { error "depth" }
        set inner [hti::p_sum $toks pos [expr {$depth + 1}]]
        if {$pos >= [llength $toks] || [lindex $toks $pos] ne ")"} { error "paren" }
        incr pos
        return $inner
    }
    if {[regexp {^(0|[1-9][0-9]{0,8})$} $t]} { return [list num $t] }
    if {[regexp {^[A-Za-z_][A-Za-z0-9_]*$} $t]} { return [list id $t] }
    error "operand"
}

proc hti::expr_names {tree} {
    switch -- [lindex $tree 0] {
        num { return {} }
        id  { return [list [lindex $tree 1]] }
        op  { return [concat [hti::expr_names [lindex $tree 2]] [hti::expr_names [lindex $tree 3]]] }
    }
}

# pair_index <list key value ...> <key>: the index of <key> at an even
# place of the list, or -1.
proc hti::pair_index {pairs key} {
    set i [lsearch -exact $pairs $key]
    while {$i >= 0 && $i % 2 != 0} {
        set i [lsearch -exact -start [expr {$i + 1}] $pairs $key]
    }
    return $i
}

# eval_expr <tree> <env list name value ...>: integer arithmetic of
# Verilog (the quotient is truncated toward zero).
proc hti::eval_expr {tree env} {
    switch -- [lindex $tree 0] {
        num { return [lindex $tree 1] }
        id {
            set i [hti::pair_index $env [lindex $tree 1]]
            if {$i < 0} { error "unknown name" }
            return [lindex $env [expr {$i + 1}]]
        }
        op {
            set a [hti::eval_expr [lindex $tree 2] $env]
            set b [hti::eval_expr [lindex $tree 3] $env]
            switch -- [lindex $tree 1] {
                + { return [expr {$a + $b}] }
                - { return [expr {$a - $b}] }
                * { return [expr {$a * $b}] }
                / {
                    if {$b == 0} { error "division by zero" }
                    set q [expr {abs($a) / abs($b)}]
                    if {($a < 0) != ($b < 0)} { set q [expr {-$q}] }
                    return $q
                }
            }
        }
    }
    error "tree"
}

# bound_value <field> <env>: the value of a left or right field
# (integer or expression); error when it has none.
proc hti::bound_value {field env} {
    if {[regexp {^-?[0-9]+$} $field]} { return $field }
    return [hti::eval_expr [hti::parse_expr $field] $env]
}

proc hti::is_expr {field} {
    expr {$field ne "-" && ![regexp {^-?[0-9]+$} $field]}
}

# ------------------------------------------------------------
# Values: tool text, record default, shim literal, test values
# ------------------------------------------------------------

# bits_of <value> <width>: two's complement, most significant first.
proc hti::bits_of {v w} {
    set s ""
    for {set i [expr {$w - 1}]} {$i >= 0} {incr i -1} {
        append s [expr {($v >> $i) & 1}]
    }
    return $s
}

# value_of_bits <bits> <signed>: the integer of a 0/1 string.
proc hti::value_of_bits {bits signed} {
    set v 0
    foreach b [split $bits ""] { set v [expr {$v * 2 + $b}] }
    set w [string length $bits]
    if {$signed && [string index $bits 0] eq "1"} { set v [expr {$v - (1 << $w)}] }
    return $v
}

# parse_value <property type> <text>: {int v} {vec w signed bits}
# {real text} {str text}.
proc hti::parse_value {ptype text} {
    if {$ptype eq "int" && [regexp {^-?[0-9]+$} $text]} { return [list int $text] }
    if {[regexp {^([0-9]+)'(s?)b([01xzXZ]+)$} $text -> w s bits]} {
        if {$w == [string length $bits]} {
            return [list vec $w [expr {$s eq "s"}] [string tolower $bits]]
        }
    }
    if {[regexp {^-?[0-9]+\.[0-9]+$} $text]} { return [list real $text] }
    return [list str $text]
}

# A parameter: a dict with name, kind (int vec real str), the parsed
# default, type, default (record text), literal (shim text of the
# default), tests (list of {literal expected shown}).

proc hti::hex_of_bits {bits} {
    set w [string length $bits]
    set pad [expr {(4 - $w % 4) % 4}]
    set b "[string repeat 0 $pad]$bits"
    set h ""
    for {set i 0} {$i < [string length $b]} {incr i 4} {
        append h [format %x [hti::value_of_bits [string range $b $i [expr {$i + 3}]] 0]]
    }
    return $h
}

proc hti::string_shown {t} {
    expr {[regexp {^[!-~]*$} $t] && ![regexp {["\\#]} $t]}
}

proc hti::verilog_string {t} {
    return "\"[string map {\\ \\\\ \" \\\"} $t]\""
}

proc hti::int_candidates {d lo hi} {
    set c {}
    if {$d >= 2 && ($d & ($d - 1)) == 0} {
        lappend c [expr {$d / 2}] [expr {$d * 2}]
    } elseif {$d == 1} {
        lappend c 2 4
    } elseif {$d == 0} {
        lappend c 1 2
    } elseif {$d > 0} {
        lappend c [expr {$d + 1}] [expr {$d * 2}]
    } else {
        lappend c [expr {$d - 1}] [expr {$d * 2}]
    }
    lappend c [expr {$d + 1}] [expr {$d - 1}] [expr {$d + 2}] [expr {$d - 2}]
    set out {}
    foreach v $c {
        if {$v < $lo || $v > $hi || $v == $d || [lsearch -exact $out $v] >= 0} { continue }
        lappend out $v
        if {[llength $out] == 2} { break }
    }
    return $out
}

# describe <name> <property type> <text>: the dict of a parameter.
proc hti::describe {name ptype text {vhdl 0}} {
    set pv [hti::parse_value $ptype $text]
    set kind [lindex $pv 0]
    set tests {}
    # A VHDL boolean shows as TRUE or FALSE; the wrapper passes it as
    # one bit (measured).
    if {$vhdl && $kind eq "str" && [lindex $pv 1] in {TRUE FALSE}} {
        set b [expr {[lindex $pv 1] eq "TRUE"}]
        set o [expr {1 - $b}]
        set shown [lindex {FALSE TRUE} $o]
        return [dict create name $name kind str type vector default "1'd$b" literal "1'b$b" \
            tests [list [list "1'b$o" [list str $shown] "1'd$o"]]]
    }
    switch -- $kind {
        int {
            set d [lindex $pv 1]
            if {$d < -2147483648 || $d > 2147483647} {
                return [dict create name $name kind str type other default - literal $text tests {}]
            }
            set type integer
            set default $d
            set literal "32'sb[hti::bits_of $d 32]"
            foreach v [hti::int_candidates $d -2147483648 2147483647] {
                lappend tests [list "32'sb[hti::bits_of $v 32]" [list int $v] $v]
            }
        }
        vec {
            lassign $pv _ w signed bits
            set s ""
            if {$signed} { set s s }
            set literal "$w'${s}b$bits"
            if {[regexp {[xz]} $bits]} {
                set type vector
                # The binary form fits a line up to 256 bits.
                set default -
                if {$w <= 256} { set default $literal }
                foreach b [list [string repeat 0 $w] [string repeat 1 $w]] {
                    if {$b ne $bits} { lappend tests [list "$w'${s}b$b" [list vec $w $b] "$w'${s}b$b"] }
                }
            } else {
                set d [hti::value_of_bits $bits $signed]
                if {$signed} {
                    set lo [expr {-(1 << ($w - 1))}]; set hi [expr {(1 << ($w - 1)) - 1}]
                } else {
                    set lo 0; set hi [expr {(1 << $w) - 1}]
                }
                if {$signed && $w == 32} {
                    set type integer
                    set default $d
                } else {
                    set type vector
                    if {$w > 1024} {
                        set default -
                    } elseif {!$signed && $w <= 32} {
                        set default "$w'd$d"
                    } else {
                        set default "$w'${s}h[hti::hex_of_bits $bits]"
                    }
                }
                foreach v [hti::int_candidates $d $lo $hi] {
                    set vb [hti::bits_of $v $w]
                    if {$type eq "integer"} {
                        set shown $v
                    } elseif {!$signed && $w <= 32} {
                        set shown "$w'd$v"
                    } else {
                        set shown "$w'${s}h[hti::hex_of_bits $vb]"
                    }
                    lappend tests [list "$w'${s}b$vb" [list vec $w $vb] $shown]
                }
            }
        }
        real {
            set t [lindex $pv 1]
            set type real
            set default -
            if {[string length $t] <= 64} { set default $t }
            set literal $t
            set d [expr {double($t)}]
            if {$d == 0.0} {
                set vals [list 1.0 2.0]
            } else {
                set vals [list [expr {$d * 2.0}] [expr {$d + 1.0}] [expr {$d + 2.0}]]
            }
            set seen [list [format %.6f $d]]
            foreach v $vals {
                set f [format %.6f $v]
                if {[lsearch -exact $seen $f] >= 0} { continue }
                lappend seen $f
                lappend tests [list $f [list real $f] $f]
                if {[llength $tests] == 2} { break }
            }
        }
        str {
            set t [lindex $pv 1]
            set type string
            set default -
            if {[hti::string_shown $t] && [string length $t] <= 256} { set default "\"$t\"" }
            set literal [hti::verilog_string $t]
            foreach v {a bb c} {
                if {$v eq $t} { continue }
                lappend tests [list "\"$v\"" [list str $v] "\"$v\""]
                if {[llength $tests] == 2} { break }
            }
        }
    }
    return [dict create name $name kind $kind type $type default $default literal $literal tests $tests]
}

# same_value <expected> <property type> <text>: the instance shows
# the expected value.
proc hti::same_value {expected ptype text} {
    set got [hti::parse_value $ptype $text]
    switch -- [lindex $expected 0] {
        int {
            set v [lindex $expected 1]
            switch -- [lindex $got 0] {
                int { return [expr {[lindex $got 1] == $v}] }
                vec {
                    lassign $got _ w s bits
                    if {$w != 32 || [regexp {[xz]} $bits]} { return 0 }
                    return [expr {[hti::value_of_bits $bits 1] == $v}]
                }
            }
            return 0
        }
        vec {
            set w [lindex $expected 1]
            set bits [lindex $expected 2]
            if {[lindex $got 0] eq "vec"} {
                return [expr {[lindex $got 1] == $w && [lindex $got 3] eq $bits}]
            }
            # After an override the instance may show a value of up to
            # 32 bits as a decimal integer (measured).
            if {[lindex $got 0] eq "int" && $w <= 32 && ![regexp {[xz]} $bits]} {
                set m [expr {1 << $w}]
                return [expr {(([lindex $got 1] % $m) + $m) % $m == [hti::value_of_bits $bits 0]}]
            }
            return 0
        }
        real {
            if {[lindex $got 0] ne "real"} { return 0 }
            set a [expr {double([lindex $got 1])}]
            set b [expr {double([lindex $expected 1])}]
            return [expr {abs($a - $b) <= 1e-6 * max(1.0, abs($b))}]
        }
        str { return [expr {$text eq [lindex $expected 1]}] }
    }
    return 0
}

# ------------------------------------------------------------
# Tool steps
# ------------------------------------------------------------

proc hti::file_type {path} {
    switch -- [string tolower [file extension $path]] {
        .v    { return Verilog }
        .sv   { return SystemVerilog }
        .vhd - .vhdl { return VHDL }
    }
    return ""
}

proc hti::add {paths} {
    foreach p $paths {
        set t [hti::file_type $p]
        if {$t eq ""} { hti::finish 1 error "a file of the argument file has no design extension (.v .sv .vhd .vhdl)" }
        if {![file isfile $p]} { hti::finish 1 error "a file of the argument file does not exist" }
        add_files -norecurse [list $p]
        set_property file_type $t [get_files -of_objects [current_fileset] [list $p]]
    }
}

proc hti::elab {top} {
    variable n
    variable part
    variable elabs
    incr n
    incr elabs
    set t0 [clock milliseconds]
    set rc [catch {synth_design -rtl -top $top -part $part -name hti_$n} msg]
    puts "top_info: elaboration $n: [expr {$rc == 0 ? "ok" : "failed"}] ([expr {[clock milliseconds] - $t0}] ms)"
    if {$rc != 0} {
        catch {close_design}
        return 0
    }
    return 1
}

proc hti::write_shim {top overrides} {
    variable shim
    variable shim_name
    set body "module $shim_name ();\n    $top"
    if {[llength $overrides] > 0} {
        set items {}
        foreach {name literal} $overrides { lappend items ".$name\($literal\)" }
        append body " #([join $items {, }])"
    }
    append body " u_top ();\nendmodule\n"
    set f [open $shim w]
    puts -nonewline $f $body
    close $f
}

# read_ports <objects> <name property>: a list {name dir left right
# counts} in the order of the objects; error text on a port the file
# cannot hold. counts is empty but for a packed multi-dimensional
# port: its buses (one per element, <name>[i] or <name>[i][j]) give
# the bounds of one element and the number of indices in each outer
# dimension, joined by x.
proc hti::read_ports {objs nameprop} {
    set order {}
    array set dir {}
    array set buses {}
    foreach o $objs {
        set d [string tolower [get_property DIRECTION $o]]
        switch -- $d {
            in { set d input }
            out { set d output }
            inout { set d inout }
            default { error "a port of the direction [string toupper $d]" }
        }
        set bus [get_property BUS_NAME $o]
        if {$bus eq ""} {
            set name [get_property $nameprop $o]
            if {[info exists dir($name)]} { continue }
            lappend order $name
            set dir($name) $d
            set buses($name) scalar
            continue
        }
        set base [lindex [split $bus "\["] 0]
        if {![info exists dir($base)]} {
            lappend order $base
            set dir($base) $d
            set buses($base) {}
        } elseif {$dir($base) ne $d} {
            error "the elements of a port have other directions"
        }
        if {[lsearch -exact $buses($base) $bus] < 0} {
            lappend buses($base) $bus
            set range($bus) [list [get_property BUS_START $o] [get_property BUS_STOP $o] [get_property BUS_WIDTH $o]]
        }
    }
    set out {}
    foreach name $order {
        if {$buses($name) eq "scalar"} {
            lappend out [list $name $dir($name) - - {}]
        } elseif {[llength $buses($name)] == 1 && [lindex $buses($name) 0] eq $name} {
            lassign $range($name) l r
            lappend out [list $name $dir($name) $l $r {}]
        } else {
            lappend out [hti::packed_port $name $dir($name) $buses($name) [array get range]]
        }
    }
    return $out
}

# packed_port <name> <dir> <buses> <ranges>: the port record of a packed
# array from the names and ranges of its element buses.
proc hti::packed_port {name dir buses ranges} {
    array set range $ranges
    set er [lrange $range([lindex $buses 0]) 0 1]
    set nlev -1
    foreach b $buses {
        set rest [string range $b [string length $name] end]
        if {![regexp {^(\[-?[0-9]+\])+$} $rest]} { error "port $name has an element of an unknown form" }
        set idx {}
        foreach {m v} [regexp -all -inline {\[(-?[0-9]+)\]} $rest] { lappend idx $v }
        if {$nlev < 0} {
            set nlev [llength $idx]
            for {set k 0} {$k < $nlev} {incr k} { set seen($k) {} }
        }
        if {[llength $idx] != $nlev} { error "the elements of port $name have other dimensions" }
        if {[lrange $range($b) 0 1] ne $er} { error "the elements of port $name have other ranges" }
        for {set k 0} {$k < $nlev} {incr k} {
            if {[lsearch -exact $seen($k) [lindex $idx $k]] < 0} { lappend seen($k) [lindex $idx $k] }
        }
    }
    if {$nlev > 3} { error "port $name has more than 3 outer dimensions" }
    set counts {}
    set product 1
    for {set k 0} {$k < $nlev} {incr k} {
        set c [llength $seen($k)]
        if {$c > 4096} { error "port $name has more than 4096 elements in a dimension" }
        lappend counts $c
        set product [expr {$product * $c}]
    }
    if {$product != [llength $buses]} { error "the elements of port $name do not fill its dimensions" }
    return [list $name $dir {*}$er [join $counts x]]
}

proc hti::counts_product {counts} {
    set p 1
    foreach c [split $counts x] { set p [expr {$p * $c}] }
    return $p
}

# shape <ports>: the ports, each packed port that the order check
# refused written as one vector of the total width.
proc hti::shape {ports} {
    variable flat
    set out {}
    foreach p $ports {
        lassign $p name dir l r counts
        if {$counts ne "" && [lsearch -exact $flat $name] >= 0} {
            set total [expr {[hti::counts_product $counts] * (abs($l - $r) + 1)}]
            set p [list $name $dir [expr {$total - 1}] 0 {}]
        }
        lappend out $p
    }
    return $out
}

# check_order <top> <ports>: one elaboration with a shim wire on every
# packed port. Element <i>[<j>...] of a port written with counts must
# lie at bit (<i>*<count j>...+<j>...) x (element width) of the flat
# port, that is, every outer dimension is [n-1:0]. A port that is not
# so goes to the list flat.
proc hti::check_order {top ports} {
    variable shim
    variable shim_name
    variable flat
    set packed {}
    foreach p $ports { if {[lindex $p 4] ne ""} { lappend packed $p } }
    if {[llength $packed] == 0} { return }
    set decl {}
    set conn {}
    set i 0
    foreach p $packed {
        lassign $p name dir l r counts
        set total [expr {[hti::counts_product $counts] * (abs($l - $r) + 1)}]
        lappend decl "    $dir wire \[[expr {$total - 1}]:0\] hti_p_$i"
        lappend conn ".$name\(hti_p_$i\)"
        incr i
    }
    set f [open $shim w]
    puts -nonewline $f "module $shim_name (\n[join $decl ",\n"]\n);\n    $top u_top ([join $conn {, }]);\nendmodule\n"
    close $f
    set names {}
    foreach p $packed { lappend names [lindex $p 0] }
    if {![hti::elab $shim_name]} {
        foreach name $names { lappend flat $name }
        hti::say WARNING "The element order of the packed port(s) [hti::port_list $names] could not be measured: each is written as one vector of its total width, and the wrapper keeps it whole."
        return
    }
    set pins [get_pins -of_objects [get_cells u_top]]
    set i 0
    foreach p $packed {
        lassign $p name dir l r counts
        set w [expr {abs($l - $r) + 1}]
        set cl [split $counts x]
        set found 0
        set ok 1
        foreach pin $pins {
            set bus [get_property BUS_NAME $pin]
            if {[lindex [split $bus "\["] 0] ne $name} { continue }
            # The bit at the right bound lies at the right end of its
            # element.
            if {[get_property REF_PIN_NAME $pin] ne "$bus\[$r\]"} { continue }
            set idx {}
            foreach {m v} [regexp -all -inline {\[(-?[0-9]+)\]} [string range $bus [string length $name] end]] { lappend idx $v }
            set pos 0
            foreach v $idx c $cl { set pos [expr {$pos * $c + $v}] }
            set net [get_nets -quiet -of_objects $pin]
            if {![regexp "^hti_p_${i}(_\[A-Za-z\]\[A-Za-z0-9_\]*)?\\\[(\[0-9\]+)\\\]\$" $net -> _ bit] || $bit != $pos * $w} {
                set ok 0
            }
            incr found
        }
        if {$found != [hti::counts_product $counts]} { set ok 0 }
        if {!$ok} {
            lappend flat $name
            hti::say WARNING "Port $name is a packed array whose outer dimensions are not all of the form \[n-1:0\] (for example \[0:n-1\] or \[n:1\]): it is written as one vector of its total width, and the wrapper keeps it whole."
        }
        incr i
    }
    close_design
}

# changed_ports <ports a> <ports b>: the names whose direction or
# bounds differ, or that exist in one list only.
proc hti::changed_ports {a b} {
    array set pa {}
    foreach p $a { set pa([lindex $p 0]) [lrange $p 1 3] }
    set out {}
    foreach p $b {
        set name [lindex $p 0]
        if {![info exists pa($name)] || $pa($name) ne [lrange $p 1 3]} { lappend out $name }
        unset -nocomplain pa($name)
    }
    foreach name [array names pa] { lappend out $name }
    return $out
}

# changed_counts <ports a> <ports b>: the names in both lists whose
# element counts differ.
proc hti::changed_counts {a b} {
    array set pa {}
    foreach p $a { set pa([lindex $p 0]) [lindex $p 4] }
    set out {}
    foreach p $b {
        set name [lindex $p 0]
        if {[info exists pa($name)] && $pa($name) ne [lindex $p 4]} { lappend out $name }
    }
    return $out
}

proc hti::port_list {names} {
    if {[llength $names] <= 12} { return [join $names ", "] }
    return "[join [lrange $names 0 11] {, }] and [expr {[llength $names] - 12}] more"
}

proc hti::prop_types {cell} {
    set out {}
    foreach line [split [report_property -return_string $cell] "\n"] {
        if {[regexp {^(\S+)\s+(\S+)\s+(true|false)} $line -> name type]} {
            lappend out [string tolower $name] $type
        }
    }
    return $out
}

proc hti::ptype {types name} {
    set i [hti::pair_index $types [string tolower $name]]
    if {$i < 0} { return "" }
    return [lindex $types [expr {$i + 1}]]
}

# ------------------------------------------------------------
# The file
# ------------------------------------------------------------

# reader_error <text>: the [ERROR] line of the reader (exec adds a
# line of its own).
proc hti::reader_error {text} {
    foreach line [split $text "\n"] {
        if {[string match {\[ERROR\] *} $line]} { return $line }
    }
    return "the reader could not be run"
}

# write_file <out> <lines>: <out>.part, the check of the reader, the
# rename. Returns "" or the message of the reader, which names the
# file by its label.
proc hti::write_file {out lines} {
    variable checker
    variable label
    set part "$out.part"
    file delete -force $part
    set f [open $part w]
    foreach line $lines { puts $f $line }
    close $f
    if {[catch {exec bash $checker check $part 2>@1} msg]} {
        file delete -force $part
        return [string map [list [file tail $part] $label] [hti::reader_error $msg]]
    }
    file rename -force $part $out
    return ""
}

# old_records <path>: the records of the earlier file through the
# reader, or an error with its message.
proc hti::old_records {path} {
    variable checker
    if {[catch {exec bash $checker records $path 2>@1} out]} {
        error [hti::reader_error $out]
    }
    return [split [string trim $out] "\n"]
}

# header <label> <vhdl>: the comment lines of the file; the lines on
# hand edits only for a SystemVerilog or Verilog top (a VHDL top is
# always written new).
proc hti::header {label vhdl} {
    set lines [list \
        "# $label: top module, parameters, and ports of the encrypted files of this directory." \
        "# Written by make encryption (common/tcl/hdl_top_info.tcl); read through common/scripts/enc_top.sh." \
        "# param: open = the wrapper has the parameter and passes it on; fixed = the wrapper leaves the default of the top."]
    if {!$vhdl} {
        lappend lines \
            "# A fixed parameter that changes port widths can be opened by hand: write the widths of those ports as" \
            "# expressions of it, set it to open, and run make encryption on the whole IP directory again (it checks the edit)."
    }
    return $lines
}

# ------------------------------------------------------------
# SystemVerilog or Verilog top
# ------------------------------------------------------------

proc hti::sv_top {top base old {vhdl 0}} {
    variable label
    variable measured
    set measured 1
    hti::write_shim $top {}
    if {![hti::elab hdl_top_info_shim]} {
        hti::not_written "the elaboration of the top failed (a module of another place missing: give DEPS=<category>/<name> ...; another top: give TOP=<module>); see the log of the run"
    }
    set cell [get_cells u_top]
    if {[catch {hti::read_ports [get_pins -of_objects $cell] REF_PIN_NAME} ports0]} {
        catch {close_design}
        hti::not_written "the top has a port that the file cannot hold ($ports0)"
    }
    set types [hti::prop_types $cell]
    set params {}
    foreach p [list_property $cell] {
        if {[lsearch -exact $base [string tolower $p]] >= 0} { continue }
        set v [get_property $p $cell]
        if {$v eq ""} { continue }
        lappend params [hti::describe $p [hti::ptype $types $p] $v $vhdl]
    }
    close_design
    hti::check_order $top $ports0
    set ports0 [hti::shape $ports0]

    # Test elaborations: one parameter at a time.
    set kept {}
    set dropped 0
    foreach pd $params {
        set name [dict get $pd name]
        set results {}
        set any 0
        foreach t [dict get $pd tests] {
            lassign $t literal expected shown
            hti::write_shim $top [list $name $literal]
            if {![hti::elab hdl_top_info_shim]} {
                lappend results [list $shown failed {}]
                continue
            }
            set c [get_cells u_top]
            set pt [hti::ptype [hti::prop_types $c] $name]
            set got [get_property $name $c]
            set ok [hti::same_value $expected $pt $got]
            if {!$ok} { puts "top_info: log: $name given $literal, shown <$pt> <$got>" }
            if {[catch {hti::shape [hti::read_ports [get_pins -of_objects $c] REF_PIN_NAME]} pts]} { set pts {} ; set ok 0 }
            close_design
            if {!$ok} {
                lappend results [list $shown not_taken {}]
                continue
            }
            set any 1
            lappend results [list $shown ok $pts]
        }
        if {!$any} {
            # No test value elaborated: is it a parameter at all?
            hti::write_shim $top [list $name [dict get $pd literal]]
            if {![hti::elab hdl_top_info_shim]} {
                incr dropped
                continue
            }
            close_design
        }
        dict set pd results $results
        lappend kept $pd
    }
    set params $kept
    if {$dropped > 0} {
        hti::say INFO "$dropped property(ies) of the top instance took no value and are no parameters (attributes, or a name in another letter case); they are left out."
    }

    # The state of each parameter.
    set final {}
    foreach pd $params {
        set reasons {}
        set changed {}
        set counts {}
        set state open
        if {[dict get $pd type] ni {integer real vector string}} {
            lappend reasons "its type cannot be passed on by the wrapper"
        }
        if {[dict get $pd default] eq "-"} {
            lappend reasons "its default cannot be written in the file"
        }
        if {[llength [dict get $pd tests]] == 0} {
            lappend reasons "no test value could be chosen"
        }
        foreach r [dict get $pd results] {
            lassign $r shown status pts
            switch -- $status {
                failed { lappend reasons "the elaboration failed at the test value $shown" }
                not_taken { lappend reasons "the instance did not show the test value $shown" }
                ok {
                    foreach c [hti::changed_ports $ports0 $pts] {
                        if {[lsearch -exact $changed $c] < 0} { lappend changed $c }
                    }
                    foreach c [hti::changed_counts $ports0 $pts] {
                        if {[lsearch -exact $counts $c] < 0} { lappend counts $c }
                    }
                }
            }
        }
        if {[llength $changed] > 0} {
            lappend reasons "at the test values it changes the width of [hti::port_list $changed]"
        }
        if {[llength $counts] > 0} {
            lappend reasons "at the test values it changes the element counts of [hti::port_list $counts], which the file holds as numbers only"
        }
        if {[llength $reasons] > 0} { set state fixed }
        dict set pd state $state
        dict set pd reasons $reasons
        dict set pd changed $changed
        dict set pd counts $counts
        lappend final $pd
    }
    set params $final

    # Port text: the measured numbers.
    set ptext {}
    foreach p $ports0 { lappend ptext [lindex $p 0] [lrange $p 2 3] }
    array set text $ptext

    if {$old ne ""} {
        hti::take_over $old $ports0 params text
    }

    # Records
    set lines [hti::header $label $vhdl]
    lappend lines "top $top"
    foreach pd $params {
        set tested {}
        set all_ok 1
        foreach r [dict get $pd results] {
            switch -- [lindex $r 1] {
                ok        { lappend tested [lindex $r 0] }
                failed    { lappend tested "[lindex $r 0] (elaboration failed)"; set all_ok 0 }
                not_taken { lappend tested "[lindex $r 0] (value not shown)"; set all_ok 0 }
            }
        }
        set note "# tested at [join $tested { and }]"
        if {[llength $tested] == 0} { set note "# not tested"; set all_ok 0 }
        set touched [dict get $pd changed]
        foreach c [dict get $pd counts] { if {[lsearch -exact $touched $c] < 0} { lappend touched $c } }
        if {[llength $touched] > 0} {
            append note ": changes [hti::port_list [lsort $touched]]"
        } elseif {$all_ok} {
            append note ": no port changes"
        }
        set rec "param [dict get $pd name] [dict get $pd type] [dict get $pd default] [dict get $pd state]"
        set line "$rec  $note"
        if {[string length $line] > 1000} { set line $rec }
        lappend lines $line
    }
    foreach p $ports0 {
        set name [lindex $p 0]
        lassign $text($name) l r
        lappend lines [string trimright "port [lindex $p 1] $name $l $r [lindex $p 4]"]
    }
    return [list $lines $params [llength $ports0]]
}

# take_over <old path> <ports> <params var> <text var>: the hand
# edits of the earlier file.
proc hti::take_over {old ports0 paramsv textv} {
    upvar 1 $paramsv params
    upvar 1 $textv text
    if {[catch {hti::old_records $old} recs]} {
        hti::say WARNING "The earlier file is refused by the reader ($recs); its hand edits are not taken over."
        return
    }
    # Measured values per parameter: env at the default, and the
    # ports at each test value.
    set env {}
    array set numeric {}
    foreach pd $params {
        set name [dict get $pd name]
        set nv [hti::numeric_default $pd]
        if {$nv ne ""} { lappend env $name $nv; set numeric($name) 1 }
    }
    array set dirs {}
    foreach p $ports0 {
        set dirs([lindex $p 0]) [lindex $p 1]
        set meas([lindex $p 0]) [lrange $p 2 3]
        set mcounts([lindex $p 0]) [lindex $p 4]
    }

    # Old hand edits.
    set old_open {}
    array set old_line {}
    set cand_expr {}
    foreach rec $recs {
        set f [split $rec " "]
        switch -- [lindex $f 0] {
            param {
                if {[lindex $f 4] eq "open"} {
                    lappend old_open [lindex $f 1]
                    set old_line([lindex $f 1]) $rec
                }
            }
            port {
                lassign $f _ d name l r counts
                if {![hti::is_expr $l] && ![hti::is_expr $r]} { continue }
                if {![info exists dirs($name)] || $dirs($name) ne $d} {
                    hti::say WARNING "Hand edit dropped: \"$rec\": the top has no $d port of this name any more."
                    continue
                }
                if {[lindex $meas($name) 0] eq "-"} {
                    hti::say WARNING "Hand edit dropped: \"$rec\": the port is a scalar now."
                    continue
                }
                if {$counts ne $mcounts($name)} {
                    set now "no element counts"
                    if {$mcounts($name) ne ""} { set now "the element counts $mcounts($name)" }
                    hti::say WARNING "Hand edit dropped: \"$rec\": the tool measured $now."
                    continue
                }
                lappend cand_expr [list $name $l $r $rec]
            }
        }
    }

    # Parameters set open by hand.
    set open {}
    set taken_params {}
    foreach pd $params {
        set name [dict get $pd name]
        if {[dict get $pd state] eq "open"} { lappend open $name; continue }
        if {[lsearch -exact $old_open $name] < 0} { continue }
        set why ""
        if {[dict get $pd type] ni {integer real vector string} || [dict get $pd default] eq "-"} {
            set why "its type or default cannot be passed on"
        } elseif {[llength [dict get $pd results]] < [llength [dict get $pd tests]] || [llength [dict get $pd tests]] == 0} {
            set why "no test value"
        } else {
            foreach r [dict get $pd results] {
                if {[lindex $r 1] ne "ok"} { set why "the elaboration failed or the instance did not take the test value [lindex $r 0]" }
            }
        }
        if {$why eq "" && ![info exists numeric($name)]} {
            set why "it has no integer value for a width"
        }
        if {$why ne ""} {
            hti::say WARNING "Hand edit dropped: \"$old_line($name)\": $why; it stays fixed."
            continue
        }
        lappend open $name
        lappend taken_params $name
    }
    foreach name $old_open {
        set found 0
        foreach pd $params { if {[dict get $pd name] eq $name} { set found 1 } }
        if {!$found} { hti::say WARNING "Hand edit dropped: \"$old_line($name)\": the top has no parameter of this name (or the tool does not show it)." }
    }

    # Iterate until nothing more is dropped.
    set changed 1
    while {$changed} {
        set changed 0
        set keep {}
        foreach ce $cand_expr {
            lassign $ce name l r rec
            set why [hti::check_expr $name $l $r $params $open $env meas]
            if {$why ne ""} {
                hti::say WARNING "Hand edit dropped: \"$rec\": $why."
                set changed 1
                continue
            }
            lappend keep $ce
        }
        set cand_expr $keep
        # Port text with the kept expressions.
        array unset cur
        foreach p $ports0 { set cur([lindex $p 0]) [lrange $p 2 3] }
        foreach ce $cand_expr { set cur([lindex $ce 0]) [lrange $ce 1 2] }
        set keep_open {}
        foreach name $open {
            if {[lsearch -exact $taken_params $name] < 0} { lappend keep_open $name; continue }
            set why [hti::check_param $name $params $ports0 [array get cur] $env]
            if {$why ne ""} {
                hti::say WARNING "Hand edit dropped: \"$old_line($name)\": $why; it stays fixed."
                set changed 1
                set i [lsearch -exact $taken_params $name]
                set taken_params [lreplace $taken_params $i $i]
                continue
            }
            lappend keep_open $name
        }
        set open $keep_open
    }

    # Apply.
    set out {}
    foreach pd $params {
        if {[lsearch -exact $taken_params [dict get $pd name]] >= 0} {
            dict set pd state open
            dict set pd reasons {}
        }
        lappend out $pd
    }
    set params $out
    set names {}
    foreach ce $cand_expr {
        set text([lindex $ce 0]) [lrange $ce 1 2]
        lappend names [lindex $ce 0]
    }
    if {[llength $names] > 0 || [llength $taken_params] > 0} {
        set m "Hand edits taken over from the earlier file:"
        if {[llength $names] > 0} { append m " width expressions of [hti::port_list $names]" }
        if {[llength $taken_params] > 0} {
            if {[llength $names] > 0} { append m ";" }
            append m " [join $taken_params {, }] open"
        }
        hti::say INFO "$m."
    }
}

# vector_int <text>: the integer of a vector default <W>'d<N> or
# <W>'[s]h<hex>, or "".
proc hti::vector_int {t} {
    if {[regexp {^([0-9]+)'d([0-9]+)$} $t -> w v]} { return $v }
    if {[regexp {^([0-9]+)'(s?)h([0-9a-f]+)$} $t -> w s h]} {
        set v [expr {"0x$h" + 0}]
        if {$s eq "s" && ($v >> ($w - 1)) & 1} { set v [expr {$v - (1 << $w)}] }
        return $v
    }
    return ""
}

# numeric_default <param>: the integer value of the default, or "".
proc hti::numeric_default {pd} {
    switch -- [dict get $pd type] {
        integer { return [dict get $pd default] }
        vector { return [hti::vector_int [dict get $pd default]] }
    }
    return ""
}

# test_values <param>: list {value ports} of its test elaborations
# (integer values only).
proc hti::test_values {pd} {
    set out {}
    foreach r [dict get $pd results] {
        lassign $r shown status pts
        if {$status ne "ok"} { continue }
        set v [hti::vector_int $shown]
        if {$v eq ""} { set v $shown }
        if {![regexp {^-?[0-9]+$} $v]} { continue }
        lappend out [list $v $pts]
    }
    return $out
}

proc hti::env_with {env name value} {
    set out {}
    foreach {k v} $env {
        if {$k eq $name} { lappend out $k $value } else { lappend out $k $v }
    }
    return $out
}

proc hti::port_bounds {pts name} {
    foreach p $pts { if {[lindex $p 0] eq $name} { return [lrange $p 2 3] } }
    return ""
}

# check_expr: "" when the expressions of a port give the measured
# bounds at the default and at the test values of each name.
proc hti::check_expr {name l r params open env measv} {
    upvar 1 $measv meas
    set names {}
    foreach field [list $l $r] {
        if {![hti::is_expr $field]} { continue }
        if {[catch {hti::parse_expr $field} tree]} { return "not an expression of the record form" }
        foreach id [hti::expr_names $tree] { if {[lsearch -exact $names $id] < 0} { lappend names $id } }
    }
    foreach id $names {
        if {[lsearch -exact $open $id] < 0} { return "$id is no open parameter" }
        set i [lsearch -exact $env $id]
        if {$i < 0 || $i % 2 != 0} { return "$id has no integer value" }
    }
    if {[catch {list [hti::bound_value $l $env] [hti::bound_value $r $env]} got] || $got ne $meas($name)} {
        return "at the defaults it gives [hti::show_pair $got] where the tool measured [join $meas($name) {, }]"
    }
    foreach id $names {
        set pd {}
        foreach q $params { if {[dict get $q name] eq $id} { set pd $q } }
        set tv [hti::test_values $pd]
        if {[llength $tv] < [llength [dict get $pd tests]] || [llength $tv] == 0} {
            return "$id has no measured test value"
        }
        foreach t $tv {
            lassign $t v pts
            set want [hti::port_bounds $pts $name]
            set e2 [hti::env_with $env $id $v]
            if {[catch {list [hti::bound_value $l $e2] [hti::bound_value $r $e2]} got] || $got ne $want} {
                return "at $id=$v it gives [hti::show_pair $got] where the tool measured [join $want {, }]"
            }
        }
    }
    return ""
}

proc hti::show_pair {got} {
    if {[llength $got] == 2} { return [join $got ", "] }
    return "no value"
}

# check_param: "" when, with the parameter open, every port gives the
# measured bounds at both of its test values.
proc hti::check_param {name params ports0 cur env} {
    array set c $cur
    set pd {}
    foreach q $params { if {[dict get $q name] eq $name} { set pd $q } }
    foreach t [hti::test_values $pd] {
        lassign $t v pts
        if {[llength $pts] != [llength $ports0]} { return "at $name=$v the top has other ports" }
        set e2 [hti::env_with $env $name $v]
        foreach p $ports0 {
            set pn [lindex $p 0]
            set want [hti::port_bounds $pts $pn]
            if {$want eq ""} { return "at $name=$v the top has no port $pn" }
            foreach q $pts {
                if {[lindex $q 0] eq $pn && [lindex $q 4] ne [lindex $p 4]} {
                    return "at $name=$v the port $pn has other element counts"
                }
            }
            lassign $c($pn) l r
            if {$l eq "-"} {
                if {$want ne {- -}} { return "at $name=$v the port $pn is no scalar" }
                continue
            }
            if {[catch {list [hti::bound_value $l $e2] [hti::bound_value $r $e2]} got] || $got ne $want} {
                return "at $name=$v the port $pn has [join $want {, }], the file gives [hti::show_pair $got]"
            }
        }
    }
    return ""
}

# ------------------------------------------------------------
# VHDL top
# ------------------------------------------------------------

# vhdl_type <value_format> <data_type> <value> <length>:
# {type default} of the record.
proc hti::vhdl_param {format dtype value len} {
    switch -- $format {
        long {
            if {$dtype eq "integer" && [regexp {^-?[0-9]+$} $value] && $value >= -2147483648 && $value <= 2147483647} {
                return [list integer $value]
            }
        }
        float {
            if {[regexp {^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$} $value] && [string length $value] <= 64} {
                return [list real $value]
            }
        }
        string {
            if {$dtype eq "string"} {
                if {[hti::string_shown $value] && [string length $value] <= 256} {
                    return [list string "\"$value\""]
                }
                return [list string -]
            }
        }
        bool {
            # A Verilog-2001 wrapper passes a boolean as 1'b0 or 1'b1
            # (measured; a string "FALSE" arrives as TRUE).
            switch -- [string tolower $value] {
                true  { return [list vector 1'd1] }
                false { return [list vector 1'd0] }
            }
        }
        bitString {
            if {$dtype eq "std_logic" && [regexp {^"([01])"$} $value -> b]} {
                return [list vector "1'd$b"]
            }
            if {[regexp {^std_logic_vector} $dtype] && [regexp {^"([01]+)"$} $value -> bits] && [string length $bits] == $len && $len >= 1 && $len <= 1024} {
                if {$len <= 32} {
                    return [list vector "$len'd[hti::value_of_bits $bits 0]"]
                }
                return [list vector "$len'h[hti::hex_of_bits $bits]"]
            }
        }
    }
    # The value of another type (for example an enumeration literal) is
    # not written: no wrapper uses it, and it can be a name of the
    # design.
    return [list other -]
}

# vhdl_type_word <data type>: the name of a standard type of VHDL, or
# "a type of the design"; no name of the design is shown.
proc hti::vhdl_type_word {dtype} {
    set w ""
    regexp {^([A-Za-z_][A-Za-z0-9_]*)} $dtype -> w
    set w [string tolower $w]
    if {$w in {bit bit_vector boolean character integer natural positive real signed std_logic std_logic_vector std_ulogic std_ulogic_vector string time unsigned}} {
        return $w
    }
    return "a type of the design"
}

# vhdl_fallback <why> <top> <base> <old>: the measurement of a
# SystemVerilog top, with an [INFO] line that says why; the result of
# vhdl_top.
proc hti::vhdl_fallback {why top base old} {
    hti::say INFO "$why: its generics are measured as those of a SystemVerilog top, so a generic that changes a port width is fixed."
    if {$old ne ""} {
        hti::say INFO "A VHDL top is written new: hand edits of the earlier file are not taken over."
    }
    return [concat [hti::sv_top $top $base {} 1] [list $top]]
}

# vhdl_expr <packager dependency>: the record form, or "".
proc hti::vhdl_expr {dep} {
    set e [regsub -all {spirit:decode\(id\('MODELPARAM_VALUE\.([A-Za-z_][A-Za-z0-9_]*)'\)\)} $dep {\1}]
    set e [string map {" " ""} $e]
    if {[catch {hti::parse_expr $e}]} { return "" }
    return $e
}

# vhdl_top <top> <files> <old> <base>: {lines params nports top}; top
# is the name as the entity declares it (VHDL compares names without
# letter case, and TOP may be given in another one).
proc hti::vhdl_top {top files old base} {
    variable work
    variable label
    if {![hti::elab $top]} {
        hti::not_written "the elaboration of the top failed (a module of another place missing: give DEPS=<category>/<name> ...; another top: give TOP=<module>); see the log of the run"
    }
    # The elaborated design shows the declared name (measured).
    set declared ""
    catch {set declared [get_property TOP [current_design]]}
    if {[string equal -nocase $declared $top]} { set top $declared }
    if {[catch {hti::read_ports [get_ports] NAME} ports0]} {
        catch {close_design}
        hti::not_written "the top has a port that the file cannot hold ($ports0)"
    }
    close_design
    set packed {}
    foreach p $ports0 { if {[lindex $p 4] ne ""} { lappend packed [lindex $p 0] } }
    if {[llength $packed] > 0} {
        # A port of an array type: the measurement of a SystemVerilog
        # top, which writes element counts.
        return [hti::vhdl_fallback "The VHDL top has a port of an array type ([hti::port_list $packed])" $top $base $old]
    }
    set ipd [file join $work ipx]
    file mkdir $ipd
    if {[catch {ipx::infer_core -vendor local -library local -name top_info -taxonomy /UserIP -root_dir $ipd -files $files} msg]} {
        # For example a function in a port width (IP_Flow 19-627).
        return [hti::vhdl_fallback "The IP packager could not read the VHDL top (see the log of the run)" $top $base $old]
    }
    set core [ipx::current_core]
    set params {}
    foreach hp [ipx::get_hdl_parameters -of_objects $core] {
        lassign [hti::vhdl_param [get_property value_format $hp] [get_property data_type $hp] [get_property value $hp] [get_property value_bit_string_length $hp]] type default
        set pd [dict create name [get_property name $hp] type $type default $default state open reasons {} changed {}]
        if {$type ni {integer real vector string}} {
            dict set pd state fixed
            dict lappend pd reasons "its type ([hti::vhdl_type_word [get_property data_type $hp]]) cannot be passed on by the wrapper"
        } elseif {$default eq "-"} {
            dict set pd state fixed
            dict lappend pd reasons "its default cannot be written in the file"
        }
        lappend params $pd
    }
    # The packager reads the entity it chooses among the files and
    # gives an integer port (integer range 0 to G) 32 bits (measured):
    # its result counts only when its model is the top, its ports are
    # those of the elaboration, and every bound without a width
    # expression is the elaborated one (a scalar port: 0 0).
    set same 1
    set model ""
    catch {set model [get_property model_name [ipx::get_file_groups xilinx_anylanguagesynthesis -of_objects $core]]}
    if {![string equal -nocase $model $top]} { set same 0 }
    set deps {}
    set pnames {}
    foreach p [ipx::get_ports -of_objects $core] {
        set pn [string tolower [get_property name $p]]
        lappend pnames $pn
        lappend deps $pn [list [get_property size_left_dependency $p] [get_property size_right_dependency $p] \
            [get_property size_left $p] [get_property size_right $p]]
    }
    ipx::unload_core $core
    set enames {}
    foreach p $ports0 {
        lappend enames [string tolower [lindex $p 0]]
        set i [hti::pair_index $deps [string tolower [lindex $p 0]]]
        if {$i < 0} { set same 0; continue }
        lassign [lindex $deps [expr {$i + 1}]] dl dr sl sr
        lassign [lrange $p 2 3] el er
        if {$el eq "-"} { set el 0; set er 0 }
        if {($dl eq "" && $sl ne $el) || ($dr eq "" && $sr ne $er)} { set same 0 }
    }
    if {[lsort $pnames] ne [lsort $enames]} { set same 0 }
    if {!$same} {
        return [hti::vhdl_fallback "The result of the IP packager differs from the elaboration (another entity, other ports, or other widths, for example a port of an integer range)" $top $base $old]
    }

    # Integer values of the defaults.
    set env {}
    foreach pd $params {
        if {[dict get $pd type] eq "integer"} { lappend env [dict get $pd name] [dict get $pd default] }
    }
    # Expressions per port; the names they hold.
    array set text {}
    array set uses {}
    foreach p $ports0 {
        set name [lindex $p 0]
        set text($name) [lrange $p 2 3]
        set uses($name) {}
        set i [hti::pair_index $deps [string tolower $name]]
        if {$i < 0 || [lindex $p 2] eq "-"} { continue }
        lassign [lindex $deps [expr {$i + 1}]] dl dr
        if {$dl eq "" && $dr eq ""} { continue }
        set fields [lrange $p 2 3]
        set ok 1
        set names {}
        set k 0
        foreach dep [list $dl $dr] {
            if {$dep ne ""} {
                set e [hti::vhdl_expr $dep]
                if {$e eq ""} {
                    set ok 0
                    foreach m [regexp -all -inline {MODELPARAM_VALUE\.([A-Za-z_][A-Za-z0-9_]*)} $dep] {
                        if {![string match MODELPARAM_VALUE.* $m] && [lsearch -exact $names $m] < 0} { lappend names $m }
                    }
                    continue
                }
                foreach id [hti::expr_names [hti::parse_expr $e]] { if {[lsearch -exact $names $id] < 0} { lappend names $id } }
                lset fields $k $e
            }
            incr k
        }
        set uses($name) $names
        if {$ok} {
            if {[catch {list [hti::bound_value [lindex $fields 0] $env] [hti::bound_value [lindex $fields 1] $env]} got] || $got ne [lrange $p 2 3]} {
                set ok 0
            }
        }
        if {$ok} {
            set text($name) $fields
        } else {
            set uses($name) [concat $names __untranslated__]
        }
    }
    # A parameter that an expression names stays open only when every
    # expression that names it is written and names open parameters
    # only; iterate.
    set changed 1
    while {$changed} {
        set changed 0
        set out {}
        foreach pd $params {
            set name [dict get $pd name]
            if {[dict get $pd state] eq "open"} {
                foreach p $ports0 {
                    set pn [lindex $p 0]
                    if {[lsearch -exact $uses($pn) $name] < 0} { continue }
                    set bad 0
                    if {[lsearch -exact $uses($pn) __untranslated__] >= 0} { set bad 1 }
                    foreach id $uses($pn) {
                        if {$id eq "__untranslated__"} { continue }
                        foreach q $params {
                            if {[dict get $q name] eq $id && [dict get $q state] ne "open"} { set bad 1 }
                        }
                        set found 0
                        foreach q $params { if {[dict get $q name] eq $id} { set found 1 } }
                        if {!$found} { set bad 1 }
                    }
                    if {$bad} {
                        dict set pd state fixed
                        dict lappend pd reasons "the width of port $pn cannot be written as an expression of open parameters"
                        set changed 1
                    }
                }
            }
            lappend out $pd
        }
        set params $out
        # Ports whose expression names a fixed parameter: the numbers.
        foreach p $ports0 {
            set pn [lindex $p 0]
            foreach id $uses($pn) {
                set st ""
                foreach q $params { if {[dict get $q name] eq $id} { set st [dict get $q state] } }
                if {$st ne "open" && $text($pn) ne [lrange $p 2 3]} {
                    set text($pn) [lrange $p 2 3]
                }
            }
        }
    }
    set out {}
    foreach pd $params {
        set ch {}
        foreach p $ports0 {
            if {[lsearch -exact $uses([lindex $p 0]) [dict get $pd name]] >= 0} { lappend ch [lindex $p 0] }
        }
        dict set pd changed $ch
        lappend out $pd
    }
    set params $out
    if {$old ne ""} {
        hti::say INFO "A VHDL top is written new: hand edits of the earlier file are not taken over."
    }
    set lines [hti::header $label 1]
    lappend lines "top $top"
    foreach pd $params {
        lappend lines "param [dict get $pd name] [dict get $pd type] [dict get $pd default] [dict get $pd state]"
    }
    foreach p $ports0 {
        set name [lindex $p 0]
        lassign $text($name) l r
        lappend lines "port [lindex $p 1] $name $l $r"
    }
    return [list $lines $params [llength $ports0] $top]
}

# ------------------------------------------------------------
# Main
# ------------------------------------------------------------

proc hti::main {argfile} {
    variable part
    variable work
    variable shim
    variable label
    variable checker
    variable elabs
    variable measured
    array set a [hti::read_args $argfile]
    if {$a(lang) ni {v_src vhd_src}} { hti::finish 1 error "lang is not v_src or vhd_src" }
    if {[llength $a(file)] == 0} { hti::finish 1 error "no design file of the run" }
    if {$a(out) eq "" || $a(work) eq "" || ![file isdirectory $a(work)]} {
        hti::finish 1 error "out or work missing"
    }
    if {![file isfile $checker]} { hti::finish 1 error "common/scripts/enc_top.sh not found" }
    set work $a(work)
    set label $a(label)
    if {$label eq ""} { set label [file tail $a(out)] }
    set shim [file join $work hdl_top_info_shim.sv]
    if {$a(top) ne "" && ![regexp {^[A-Za-z_][A-Za-z0-9_]*$} $a(top)]} {
        hti::not_written "TOP is not a module name (a letter or _, then letters, digits, _)"
    }
    set part [lindex [get_parts] 0]
    create_project -in_memory -part $part

    # The properties of a cell without parameters, before any design
    # adds its own; the shim file stays in the file set, empty until
    # the top is known.
    set f [open $shim w]
    puts $f "module hdl_top_info_base ();\n    hdl_top_info_leaf u_leaf ();\nendmodule\nmodule hdl_top_info_leaf ();\nendmodule"
    close $f
    add_files -norecurse [list $shim]
    set_property file_type SystemVerilog [get_files -of_objects [current_fileset] [list $shim]]
    if {![hti::elab hdl_top_info_base]} { hti::finish 1 error "the elaboration of a module without parameters failed" }
    set base {}
    foreach p [list_property [get_cells u_leaf]] { lappend base [string tolower $p] }
    close_design
    set f [open $shim w]
    close $f

    # The top among the files of the run alone.
    hti::add $a(file)
    if {[llength $a(incdir)] > 0} { set_property include_dirs $a(incdir) [current_fileset] }
    set top $a(top)
    if {$top ne ""} {
        # Vivado keeps a top that the file set defines after the
        # compile order is updated, and else takes its own (measured):
        # TOP must be defined in a design file of the run, not in
        # shared code, DEPS, or the other language directory.
        set got ""
        catch {
            set_property top $top [current_fileset]
            update_compile_order -fileset [current_fileset]
            set got [get_property top [current_fileset]]
        }
        if {$got ne $top} {
            hti::not_written "TOP names no module or entity of the design files of the run (shared code, DEPS, and the other language directory do not count)"
        }
    } else {
        if {[catch {find_top -fileset [current_fileset]} tops]} { set tops {} }
        if {[llength $tops] == 0} {
            hti::not_written "no top candidate among the files of the run: give TOP=<module>"
        }
        if {[llength $tops] > 1} {
            hti::not_written "[llength $tops] top candidates among the files of the run: give TOP=<module>"
        }
        set top [lindex $tops 0]
    }

    hti::add $a(source)
    hti::add $a(dep)
    # The elaboration compiles the files in the order in which they were
    # added until the compile order is updated (measured): a package of
    # the code read in place must come before the code that imports it.
    set_property top $top [current_fileset]
    update_compile_order -fileset [current_fileset]
    if {$a(lang) eq "v_src"} {
        lassign [hti::sv_top $top $base $a(old)] lines params nports
    } else {
        lassign [hti::vhdl_top $top $a(file) $a(old) $base] lines params nports top
    }

    set why [hti::write_file $a(out) $lines]
    if {$why ne ""} {
        hti::not_written "the records would not be accepted by the reader: $why"
    }

    # The request for every fixed parameter.
    set nopen 0
    set nfixed 0
    set way4 0
    foreach pd $params {
        if {[dict get $pd state] eq "open"} { incr nopen; continue }
        incr nfixed
        hti::say WARNING "Parameter [dict get $pd name] is fixed (the wrapper leaves its default): [join [dict get $pd reasons] {; }]."
        if {[llength [dict get $pd changed]] > 0 && $a(lang) eq "v_src"} { set way4 1 }
    }
    set m "Top $top: $nopen parameter(s) open, $nfixed fixed, $nports port(s); $elabs elaboration(s)."
    if {$measured} { append m " The test values of each parameter are in the comments of $label." }
    hti::say INFO $m
    if {$way4} {
        hti::say INFO "To pass on a fixed parameter that changes port widths: in $label write the widths of those ports as expressions of it (integers, names of open parameters, + - * /, parentheses, no blanks; for example (DW-1)), set it to open, run make encryption on the whole IP directory again (it checks the edit at the default and at both test values), then run make ip."
    }
    hti::finish 0 written
}

if {[llength $argv] != 1} {
    puts "top_info: \[RESULT\] error: usage: hdl_top_info.tcl <argument file>"
    exit 1
}
if {[catch {hti::main [lindex $argv 0]} err]} {
    puts "top_info: internal error: $::errorInfo"
    hti::finish 1 error "the tool failed (see the log of the run)"
}
