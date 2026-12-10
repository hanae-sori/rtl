# ============================================================
# RTL Workspace Shared Vivado Tcl Functions
# ============================================================
# Loads project, board, and version-specific settings and
# defines the build path rules (common/rules/VIVADO_RULES.md).
# Target versions: Vivado 2019.1, 2023.1 (reference), 2025.2.
# Paths hold the version token <ver>: the version with "." replaced
# by "_" (2023.1 -> 2023_1). Values and comparisons keep the dot.
#
# Settings namespaces:
#   ::rtl::project : vivado/config.tcl and vivado/compat/<ver>.tcl
#   ::rtl::board   : boards/<vendor>/<board>/config.tcl
#   ::rtl::cfg     : resolved values (array)

namespace eval ::rtl {
    variable root [file normalize [file join [file dirname [info script]] .. ..]]
    variable supported_versions {2019.1 2023.1 2025.2}
    variable cfg
    array set cfg {}
}

proc ::rtl::msg {text} {
    puts "INFO: \[RTL\] $text"
}

proc ::rtl::fail {text} {
    error "\[RTL\] $text"
}

# Running Vivado version as <year>.<release> (e.g. 2023.1). A
# script that runs in xsct, which has no version command, sets
# ::rtl::tool_version first (the Vivado version whose build
# directory holds the hardware export).
proc ::rtl::vivado_version {} {
    variable tool_version
    if {[info exists tool_version]} {
        return $tool_version
    }
    if {![regexp {^([0-9]{4}\.[0-9]+)} [version -short] -> ver]} {
        ::rtl::fail "Cannot parse Vivado version: [version -short]"
    }
    return $ver
}

# Version token for paths (2023.1 -> 2023_1).
proc ::rtl::version_token {ver} {
    return [string map {. _} $ver]
}

proc ::rtl::find_board {board} {
    variable root
    set matches [glob -nocomplain -types f \
        [file join $root boards * $board config.tcl]]
    if {[llength $matches] != 1} {
        ::rtl::fail "Board '$board' not found (expected boards/<vendor>/$board/config.tcl)."
    }
    return [lindex $matches 0]
}

# Load all settings of a project into ::rtl::cfg.
# Args: project directory, type (ip | project), project name.
proc ::rtl::load_project {project_dir type name} {
    variable supported_versions
    variable cfg

    set ver [::rtl::vivado_version]
    if {[lsearch -exact $supported_versions $ver] < 0} {
        ::rtl::fail "Vivado $ver is not supported (supported: $supported_versions)."
    }

    set config [file join $project_dir vivado config.tcl]
    set compat [file join $project_dir vivado compat [::rtl::version_token $ver].tcl]
    foreach file [list $config $compat] {
        if {![file isfile $file]} {
            ::rtl::fail "Settings file not found: $file"
        }
    }

    namespace eval ::rtl::project {
        variable TOP ""
        variable FPGA_PART ""
        variable BOARD ""
        variable BOARD_MODE part
        variable APP_PROC ""
        variable APPS {}
        variable APP_DRIVERS {}
        variable APP_TEMPLATE "Empty Application(C)"
    }
    namespace eval ::rtl::project [list source $config]
    namespace eval ::rtl::project [list source $compat]

    array unset cfg
    set cfg(dir)        $project_dir
    set cfg(type)       $type
    set cfg(name)       $name
    set cfg(version)    $ver
    set cfg(board)      ""
    set cfg(board_mode) part
    set cfg(board_part) ""
    set cfg(board_connections) {}
    set cfg(board_repo) ""

    switch -- $type {
        ip {
            set cfg(part)   $::rtl::project::FPGA_PART
            set cfg(target) $cfg(part)
        }
        project {
            set board $::rtl::project::BOARD
            if {$board eq ""} {
                ::rtl::fail "BOARD is not set in $config"
            }
            namespace eval ::rtl::board {
                variable FPGA_PART ""
                variable BOARD_PART ""
                variable BOARD_CONNECTIONS {}
                variable BOARD_PRESETS {}
            }
            set board_config [::rtl::find_board $board]
            namespace eval ::rtl::board [list source $board_config]

            set cfg(board)      $board
            set cfg(board_mode) $::rtl::project::BOARD_MODE
            set cfg(board_part) $::rtl::board::BOARD_PART
            set cfg(board_connections) $::rtl::board::BOARD_CONNECTIONS
            # Board files kept with the board (board_files/), if any.
            set board_repo [file join [file dirname $board_config] board_files]
            if {[file isdirectory $board_repo]} {
                set cfg(board_repo) $board_repo
            }
            set cfg(part)       $::rtl::board::FPGA_PART
            set cfg(target)     $board

            switch -- $cfg(board_mode) {
                part {}
                board_part {
                    if {$cfg(board_part) eq ""} {
                        ::rtl::fail "BOARD_MODE board_part requires BOARD_PART in the $board configuration."
                    }
                }
                default {
                    ::rtl::fail "Invalid BOARD_MODE '$cfg(board_mode)' (expected part or board_part)."
                }
            }
        }
        default {
            ::rtl::fail "Invalid project type '$type' (expected ip or project)."
        }
    }

    if {$cfg(part) eq ""} {
        ::rtl::fail "FPGA_PART is not set."
    }
    set cfg(top) $::rtl::project::TOP
}

# vivado/build/<ver>/<BOARD or FPGA_PART>/
proc ::rtl::build_dir {} {
    variable cfg
    return [file join $cfg(dir) vivado build \
        [::rtl::version_token $cfg(version)] $cfg(target)]
}

# HW export file: .hdf for Vivado 2019.1, .xsa for later versions.
proc ::rtl::hw_export_file {} {
    variable cfg
    set ext xsa
    if {[package vcompare $cfg(version) 2019.1] <= 0} {
        set ext hdf
    }
    return [file join [::rtl::build_dir] $cfg(name).$ext]
}

# SDK/Vitis workspace (same name for SDK, Vitis Classic, and
# Vitis Unified).
proc ::rtl::sdk_dir {} {
    variable cfg
    return [file join [::rtl::build_dir] $cfg(name).sdk]
}

# Released IP of the running Vivado version: ip/hanaesori/<ver>/.
proc ::rtl::ip_repo_dir {} {
    variable root
    variable cfg
    return [file join $root ip hanaesori [::rtl::version_token $cfg(version)]]
}

# Files under a directory (recursive) matching glob patterns.
proc ::rtl::find_files {dir patterns} {
    set result {}
    if {![file isdirectory $dir]} {
        return $result
    }
    foreach pattern $patterns {
        foreach file [glob -nocomplain -types f -directory $dir $pattern] {
            lappend result $file
        }
    }
    foreach sub [glob -nocomplain -types d -directory $dir *] {
        set result [concat $result [::rtl::find_files $sub $patterns]]
    }
    return [lsort $result]
}

# Register src/hdl, src/tb, and src/constraints of the project
# in the current project. Returns the number of HDL design files.
# Raw sources of the workspace src/hdl are not added (file lists
# in the Vivado flow: planned, NOT IMPLEMENTED).
proc ::rtl::add_sources {} {
    variable cfg
    set hdl_patterns {*.v *.sv *.vh *.svh *.vhd *.vhdl}

    set hdl [::rtl::find_files [file join $cfg(dir) src hdl] $hdl_patterns]
    set tb  [::rtl::find_files [file join $cfg(dir) src tb] $hdl_patterns]
    set xdc [::rtl::find_files [file join $cfg(dir) src constraints] {*.xdc}]

    if {[llength $hdl] > 0} {
        add_files -norecurse -fileset sources_1 $hdl
    }
    if {[llength $tb] > 0} {
        add_files -norecurse -fileset sim_1 $tb
    }
    if {[llength $xdc] > 0} {
        add_files -norecurse -fileset constrs_1 $xdc
    }
    ::rtl::msg "Sources: [llength $hdl] HDL, [llength $tb] testbench, [llength $xdc] constraint files."
    return [llength $hdl]
}
