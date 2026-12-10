# ============================================================
# RTL Workspace Application Download and Run (xsct, JTAG)
# ============================================================
# Usage (through common/scripts/run_xsct.sh, make run APP=<app>):
#   run_xsct.sh run_app.tcl <project_dir> <project_name> <app>
#
# Programs the bitstream, initializes the processing system, and
# downloads and starts <app> of the workspace that make vitis
# created (vivado/build/<ver>/<BOARD>/<project_name>.sdk/). The
# board is connected over JTAG to this machine (hw_server is
# started by xsct when none is running).
#   ps7_cortexa9_*   Zynq-7000: ps7_init of the platform
#   psu_cortexa53_*  Zynq UltraScale+: JTAG boot mode, then the
#                    FSBL of the platform
# Other processors are NOT IMPLEMENTED. Bitstream, hardware
# description and initialization are those of the platform; the
# script stops when the hardware export of the build directory
# differs from the platform's. One board on the JTAG cables is
# expected. Optional
# vivado/run_<app>.tcl of the project is sourced after the
# application was started (for example to read results). The
# application is left running.
# xsct is Tcl 8.5.

set script_dir [file dirname [file normalize [info script]]]
source [file join $script_dir rtl_common.tcl]

if {[llength $argv] != 3} {
    ::rtl::fail "Usage: run_app.tcl <project_dir> <project_name> <app> (make run APP=<app>)"
}
foreach {project_dir name app} $argv break
set project_dir [file normalize $project_dir]
if {![info exists ::env(VIVADO_VERSION)]} {
    ::rtl::fail "VIVADO_VERSION is not set (run make run)."
}
set ::rtl::tool_version $::env(VIVADO_VERSION)

::rtl::load_project $project_dir project $name

set proc_name $::rtl::project::APP_PROC
if {[lsearch -exact $::rtl::project::APPS $app] < 0} {
    ::rtl::fail "APP must be one of APPS in vivado/config.tcl ($::rtl::project::APPS): '$app'"
}
set ws  [::rtl::sdk_dir]
set elf [file join $ws $app Debug $app.elf]
set hw  [file join $ws $name hw]
# The platform holds the hardware export, bitstream and
# initialization of the time make vitis ran.
set xsa [file join $hw $name.xsa]
set bits [glob -nocomplain -directory $hw *.bit]
foreach file [list [::rtl::hw_export_file] $elf $xsa] {
    if {![file isfile $file]} {
        ::rtl::fail "Not found: $file (run make bitstream and make vitis first)."
    }
}
proc same_file {a b} {
    if {[file size $a] != [file size $b]} {
        return 0
    }
    set data {}
    foreach file [list $a $b] {
        set fh [open $file r]
        fconfigure $fh -translation binary
        lappend data [read $fh]
        close $fh
    }
    return [string equal [lindex $data 0] [lindex $data 1]]
}
if {![same_file [::rtl::hw_export_file] $xsa]} {
    ::rtl::fail "The hardware export changed after make vitis: remove [file tail $ws]/ in the build directory and run make vitis again."
}
if {[llength $bits] != 1} {
    ::rtl::fail "Expected one bitstream in $hw (found [llength $bits])."
}
set bit [lindex $bits 0]

switch -glob -- $proc_name {
    ps7_cortexa9_* {
        set init [file join $hw ps7_init.tcl]
        if {![file isfile $init]} {
            ::rtl::fail "Not found: $init"
        }
        connect
        targets -set -nocase -filter {name =~ "APU*"}
        rst -system
        after 3000
        targets -set -nocase -filter {name =~ "xc7z*"}
        fpga -file $bit
        targets -set -nocase -filter {name =~ "APU*"}
        loadhw -hw $xsa -mem-ranges [list {0x40000000 0xbfffffff}] -regs
        configparams force-mem-access 1
        uplevel #0 [list source $init]
        uplevel #0 ps7_init
        uplevel #0 ps7_post_config
        targets -set -nocase -filter {name =~ "*A9*#0"}
        dow $elf
        configparams force-mem-access 0
        con
    }
    psu_cortexa53_* {
        set fsbl [file join $ws $name export $name sw $name boot fsbl.elf]
        if {![file isfile $fsbl]} {
            ::rtl::fail "Not found: $fsbl"
        }
        connect
        # JTAG boot mode, whatever the boot mode pins say.
        targets -set -nocase -filter {name =~ "PSU"}
        mwr 0xffca0010 0x0
        mwr 0xff5e0200 0x0100
        rst -system
        after 3000
        targets -set -nocase -filter {name =~ "PSU"}
        fpga -file $bit
        targets -set -nocase -filter {name =~ "APU*"}
        loadhw -hw $xsa -mem-ranges [list {0x80000000 0xbfffffff} \
            {0x400000000 0x5ffffffff} {0x1000000000 0x7fffffffff}] -regs
        configparams force-mem-access 1
        targets -set -nocase -filter {name =~ "*A53*#0"}
        rst -processor
        dow $fsbl
        set bp [bpadd -addr &XFsbl_Exit]
        con -block -timeout 60
        bpremove $bp
        rst -processor
        dow $elf
        configparams force-mem-access 0
        con
    }
    default {
        ::rtl::fail "make run is NOT IMPLEMENTED for the processor '$proc_name' (ps7_cortexa9_*, psu_cortexa53_*)."
    }
}
::rtl::msg "Started: $elf"

set hook [file join $project_dir vivado run_$app.tcl]
if {[file isfile $hook]} {
    ::rtl::msg "Sourcing vivado/run_$app.tcl"
    source $hook
}
