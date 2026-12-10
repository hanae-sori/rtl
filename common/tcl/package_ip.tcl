# ============================================================
# RTL Workspace IP Packaging
# ============================================================
# Usage (through common/scripts/run_package.sh, make package):
#   run_vivado.sh -mode batch -source package_ip.tcl \
#       -tclargs <project_dir> <project_name>
#
# Packages the IP of an IP project into
#   vivado/build/<ver>/<FPGA_PART>/package/
# (<ver>: Vivado version with "_" for ".", e.g. 2023_1) from the
# files that run_package.sh checked and passes in the environment:
#   RTL_PKG_TOP      top module
#   RTL_PKG_FILES    design files, one absolute path per line
#   RTL_PKG_HEADERS  header files of the IP, one per line (or empty)
#   RTL_PKG_FW_DIR   src/fw/<kind>/<category>/<ip_name> (or empty)
#   RTL_PKG_SUMMARY  summary file to write (reports/resource/PACKAGE.md)
#   RTL_PKG_IP_NAME, RTL_PKG_IP_VERSION
#                    IP_NAME and IP_VERSION as run_package.sh read them
#   RTL_PKG_OUT_NOTE (optional) file to which the package path is
#                    written before anything is written there
# The sources are copied into the package as they are (no
# encryption). VLNV and version: package/config.tcl. An earlier
# package of the same build directory is replaced.
# Optional files of the project:
#   package/core.tcl  sourced after Vivado inferred the interfaces,
#                     with the variable core (the current core), for
#                     what inference does not do
#   package/bd/bd.tcl block design script of the IP
#   package/xgui/<IP_NAME>_v<major>_<minor>.tcl
#                     customization GUI (replaces the generated one)

source [file join [file dirname [file normalize [info script]]] rtl_common.tcl]

if {[llength $argv] != 2} {
    ::rtl::fail "Usage: -tclargs <project_dir> <project_name>"
}
lassign $argv project_dir name
set project_dir [file normalize $project_dir]

::rtl::load_project $project_dir ip $name

foreach key {RTL_PKG_TOP RTL_PKG_FILES RTL_PKG_HEADERS RTL_PKG_FW_DIR RTL_PKG_SUMMARY
             RTL_PKG_IP_NAME RTL_PKG_IP_VERSION} {
    if {![info exists ::env($key)]} {
        ::rtl::fail "$key is not set (run make package)."
    }
}
set top     $::env(RTL_PKG_TOP)
set files   [split [string trim $::env(RTL_PKG_FILES) "\n"] "\n"]
set headers {}
if {[string trim $::env(RTL_PKG_HEADERS)] ne ""} {
    set headers [split [string trim $::env(RTL_PKG_HEADERS) "\n"] "\n"]
}
set fw_dir  $::env(RTL_PKG_FW_DIR)
set summary $::env(RTL_PKG_SUMMARY)

# ------------------------------------------------------------
# Packaging settings (package/config.tcl)
# ------------------------------------------------------------

set pkg_config [file join $project_dir package config.tcl]
if {![file isfile $pkg_config]} {
    ::rtl::fail "Settings file not found: $pkg_config"
}
namespace eval ::rtl::pkg {
    variable IP_VENDOR ""
    variable IP_LIBRARY ""
    variable IP_NAME ""
    variable IP_VERSION ""
    variable IP_DISPLAY_NAME ""
    variable IP_DESCRIPTION ""
}
namespace eval ::rtl::pkg [list source $pkg_config]

foreach key {IP_VENDOR IP_LIBRARY} {
    if {![regexp {^[A-Za-z][A-Za-z0-9_.]*$} [set ::rtl::pkg::$key]]} {
        ::rtl::fail "Invalid $key in $pkg_config."
    }
}
if {![regexp {^[A-Za-z][A-Za-z0-9_]*$} $::rtl::pkg::IP_NAME]} {
    ::rtl::fail "Invalid IP_NAME in $pkg_config."
}
if {![regexp {^([0-9]+)\.([0-9]+)$} $::rtl::pkg::IP_VERSION -> major minor]} {
    ::rtl::fail "Invalid IP_VERSION in $pkg_config (expected <major>.<minor>, digits)."
}
set ip_name $::rtl::pkg::IP_NAME
set ip_ver  $::rtl::pkg::IP_VERSION
# run_package.sh checked the name against the release list: both
# readers of package/config.tcl must see the same values.
if {$ip_name ne $::env(RTL_PKG_IP_NAME) || $ip_ver ne $::env(RTL_PKG_IP_VERSION)} {
    ::rtl::fail "IP_NAME and IP_VERSION in $pkg_config must be plain 'set IP_NAME <name>' and 'set IP_VERSION <major>.<minor>' lines, each once."
}
set vlnv    "$::rtl::pkg::IP_VENDOR:$::rtl::pkg::IP_LIBRARY:$ip_name:$ip_ver"
set ver_dir "${ip_name}_v${major}_${minor}"
set display $::rtl::pkg::IP_DISPLAY_NAME
if {$display eq ""} {
    set display $ver_dir
}
set description $::rtl::pkg::IP_DESCRIPTION
if {$description eq ""} {
    set description $display
}

# ------------------------------------------------------------
# Temporary project and package
# ------------------------------------------------------------

set build_dir [::rtl::build_dir]
set out  [file join $build_dir package]
set work [file join $build_dir package_work]
set out_rel "vivado/build/[::rtl::version_token $::rtl::cfg(version)]/$::rtl::cfg(part)/package/"
# run_package.sh removes the package of a run that fails: name it
# before anything is written there.
if {[info exists ::env(RTL_PKG_OUT_NOTE)] && $::env(RTL_PKG_OUT_NOTE) ne ""} {
    set fh [open $::env(RTL_PKG_OUT_NOTE) w]
    puts $fh $out_rel
    close $fh
}

# Both directories are outputs of this script only.
foreach dir [list $out $work] {
    if {[file exists $dir] && ![file isdirectory $dir]} {
        ::rtl::fail "Not a directory: $dir"
    }
    file delete -force $dir
}
file mkdir $work

::rtl::msg "Packaging $vlnv (Vivado $::rtl::cfg(version), part $::rtl::cfg(part), top $top)"
create_project -force package_work $work -part $::rtl::cfg(part)
add_files -norecurse -fileset sources_1 $files
if {[llength $headers] > 0} {
    add_files -norecurse -fileset sources_1 $headers
    set_property file_type {Verilog Header} [get_files $headers]
}
set_property top $top [get_filesets sources_1]
update_compile_order -fileset sources_1

ipx::package_project -root_dir $out -vendor $::rtl::pkg::IP_VENDOR \
    -library $::rtl::pkg::IP_LIBRARY -taxonomy /UserIP -import_files -force
set core [ipx::current_core]
set_property name         $ip_name     $core
set_property version      $ip_ver      $core
set_property display_name $display     $core
set_property description  $description $core
set_property vendor_display_name $::rtl::pkg::IP_VENDOR $core

# package_project generated a customization GUI under the name it
# inferred (the top module, version 1.0): drop it, from the core and
# from the package. The one of the configured name is generated
# below. This runs before package/core.tcl, so a file that the
# project adds is not touched here.
foreach group [ipx::get_file_groups -of_objects $core] {
    foreach file [ipx::get_files -of_objects $group] {
        set rel [get_property name $file]
        if {[regexp {^xgui/[A-Za-z0-9_]+\.tcl$} $rel]} {
            ipx::remove_file $rel $group
            file delete -force [file join $out $rel]
        }
    }
}

set core_own [file join $project_dir package core.tcl]
if {[file isfile $core_own]} {
    ::rtl::msg "Sourcing package/core.tcl"
    # In a scope of its own: it sees the variable core only, and
    # its variables do not change those of this script.
    apply {{core path} {source $path}} $core $core_own
    # The release directory and the release list check use the name
    # and version of package/config.tcl.
    if {[get_property vendor $core] ne $::rtl::pkg::IP_VENDOR ||
        [get_property library $core] ne $::rtl::pkg::IP_LIBRARY ||
        [get_property name $core] ne $ip_name ||
        [get_property version $core] ne $ip_ver} {
        ::rtl::fail "package/core.tcl must not change the VLNV ($vlnv)."
    }
}

# ------------------------------------------------------------
# Standalone driver (src/fw/<kind>/<category>/<ip_name>/)
# ------------------------------------------------------------
# standalone/data and standalone/src become
# drivers/<ip_name>_v<major>_<minor>/; the register definitions
# common/<ip_name>_regs.h go beside the driver sources.

set driver_files {}
if {$fw_dir ne ""} {
    set drv_data [file join $fw_dir standalone data]
    set drv_src  [file join $fw_dir standalone src]
    if {[file isdirectory $drv_data] && [file isdirectory $drv_src]} {
        set drv_rel [file join drivers $ver_dir]
        # File by file: hidden files and directories (.gitkeep,
        # editor files) stay out of the package.
        foreach part {data src} {
            set from [file join $fw_dir standalone $part]
            foreach file [::rtl::find_files $from {*}] {
                set rel [file join $drv_rel $part \
                    [string range $file [expr {[string length $from] + 1}] end]]
                file mkdir [file dirname [file join $out $rel]]
                file copy $file [file join $out $rel]
                lappend driver_files $rel
            }
        }
        set regs [file join $fw_dir common ${name}_regs.h]
        if {[file isfile $regs]} {
            set rel [file join $drv_rel src ${name}_regs.h]
            file mkdir [file dirname [file join $out $rel]]
            file copy $regs [file join $out $rel]
            lappend driver_files $rel
        }
        set group [ipx::add_file_group -type software_driver {} $core]
        foreach rel $driver_files {
            ipx::add_file $rel $group
        }
    }
}

# ------------------------------------------------------------
# Block design script (package/bd/bd.tcl), customization GUI,
# checks, summary
# ------------------------------------------------------------

set bd_own [file join $project_dir package bd bd.tcl]
if {[file isfile $bd_own]} {
    file mkdir [file join $out bd]
    file copy -force $bd_own [file join $out bd bd.tcl]
    set group [ipx::add_file_group -type block_diagram {} $core]
    ipx::add_file bd/bd.tcl $group
}

ipx::create_xgui_files $core
# A hand-written customization GUI of the project replaces the
# generated one of the same name.
set xgui_name "${ip_name}_v${major}_${minor}.tcl"
set xgui_own  [file join $project_dir package xgui $xgui_name]
if {[file isfile $xgui_own]} {
    file copy -force $xgui_own [file join $out xgui $xgui_name]
}
ipx::update_checksums $core
# check_integrity passes a core that names a file which does not
# exist or lies outside the package: look at the files of every
# file group as well.
set missing {}
foreach group [ipx::get_file_groups -of_objects $core] {
    foreach file [ipx::get_files -of_objects $group] {
        set rel [get_property name $file]
        if {[file pathtype $rel] ne "relative" ||
            [lsearch -exact [file split $rel] ..] >= 0 ||
            ![file isfile [file join $out $rel]]} {
            lappend missing $rel
        }
    }
}
set integrity FAIL
if {![catch {ipx::check_integrity $core} result] && $result ne "0" && [llength $missing] == 0} {
    set integrity PASS
}
ipx::save_core $core
ipx::unload_core $core
close_project
file delete -force $work

set packaged {}
foreach file [::rtl::find_files $out {*}] {
    lappend packaged [string range $file [expr {[string length $out] + 1}] end]
}
set xml [file join $out component.xml]
if {![file isfile $xml]} {
    ::rtl::fail "Packaging produced no component.xml."
}

set fh [open $summary w]
puts $fh "# IP Package Summary: $ip_name"
puts $fh ""
puts $fh "- Date      : [clock format [clock seconds] -format {%Y-%m-%d %H:%M:%S}]"
puts $fh "- VLNV      : $vlnv"
puts $fh "- Top       : $top"
puts $fh "- Tool      : Vivado $::rtl::cfg(version)"
puts $fh "- Part      : $::rtl::cfg(part)"
puts $fh "- Sources   : plain (not encrypted)"
puts $fh "- Driver    : [expr {[llength $driver_files] > 0 ? "drivers/$ver_dir" : "(none)"}]"
puts $fh "- Integrity : $integrity"
puts $fh "- Output    : $out_rel"
puts $fh ""
puts $fh "## Packaged Files"
puts $fh ""
foreach rel $packaged {
    puts $fh "- $rel"
}
close $fh

if {$integrity ne "PASS"} {
    if {[llength $missing] > 0} {
        ::rtl::msg "Files of the core that the package does not hold: $missing"
    }
    ::rtl::fail "IP integrity check failed (see the messages above)."
}
::rtl::msg "IP packaged: $out"
