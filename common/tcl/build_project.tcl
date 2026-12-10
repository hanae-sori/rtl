# ============================================================
# RTL Workspace System Build
# ============================================================
# Usage (through common/make, make bitstream):
#   run_vivado.sh -mode batch -source build_project.tcl \
#       -tclargs <project_dir> <project_name>
#
# Builds a system project in vivado/build/<ver>/<BOARD>/:
#   1. creates the Vivado project when it does not exist
#      (create_project.tcl),
#   2. registers the released IP of this Vivado version
#      (ip/hanaesori/<ver>/) as the IP repository,
#   3. sources vivado/bd.tcl of the project, which creates one
#      block design (skipped when the project has one already),
#      validates and saves it and makes its wrapper the top,
#   4. runs synthesis and implementation up to the bitstream
#      (FPGA_BUILD_JOBS parallel runs, VIVADO_MAX_THREADS threads),
#   5. writes the hardware export <project_name>.xsa with the
#      bitstream.
# An existing project is continued, never recreated: remove the
# build directory to build from the start. A project whose block
# design step did not finish (no wrapper as the top) is refused.
# Vivado 2023.1 only.

set script_dir [file dirname [file normalize [info script]]]
source [file join $script_dir rtl_common.tcl]

if {[llength $argv] != 2} {
    ::rtl::fail "Usage: -tclargs <project_dir> <project_name>"
}
lassign $argv project_dir name
set project_dir [file normalize $project_dir]

::rtl::load_project $project_dir project $name
if {$::rtl::cfg(version) ne "2023.1"} {
    ::rtl::fail "The system build is automated for Vivado 2023.1 only (running: Vivado $::rtl::cfg(version))."
}

set build_dir [::rtl::build_dir]
set xpr [file join $build_dir $name.xpr]
set bd_script [file join $project_dir vivado bd.tcl]

if {![file exists $xpr]} {
    if {![file isfile $bd_script]} {
        ::rtl::fail "Block design script not found: $bd_script"
    }
    set argv [list $project_dir project $name]
    source [file join $script_dir create_project.tcl]
}

# Positive integer from the machine configuration, else a default.
proc env_count {key default} {
    if {[info exists ::env($key)] && [string is integer -strict $::env($key)] && $::env($key) > 0} {
        return $::env($key)
    }
    return $default
}
# Vivado writes a value that differs from its default into the
# scripts of the runs it starts, so the runs use the same limit.
set_param general.maxThreads [expr {min([env_count VIVADO_MAX_THREADS 2], 32)}]

open_project $xpr

set repo [::rtl::ip_repo_dir]
if {[file isdirectory $repo]} {
    set_property ip_repo_paths [list $repo] [current_project]
    update_ip_catalog -rebuild
    ::rtl::msg "IP repository: ip/hanaesori/[file tail $repo]"
} else {
    ::rtl::msg "No released IP for this Vivado version: ip/hanaesori/[file tail $repo]/ does not exist."
}
set build_rel "vivado/build/[::rtl::version_token $::rtl::cfg(version)]/$::rtl::cfg(target)"

# ------------------------------------------------------------
# Block design
# ------------------------------------------------------------

set bd_files [get_files -quiet *.bd]
if {[llength $bd_files] > 0} {
    # A block design of an earlier run. That run finished the steps
    # below only when the wrapper of the design is the top.
    set bd_name [file rootname [file tail [lindex $bd_files 0]]]
    if {[llength $bd_files] != 1 ||
        [get_property top [current_fileset]] ne "${bd_name}_wrapper" ||
        [llength [get_files -quiet "*/${bd_name}_wrapper.*"]] == 0} {
        ::rtl::fail "The project holds a block design of an unfinished run (its wrapper is not the top): remove $build_rel/ and run make bitstream again."
    }
} else {
    if {![file isfile $bd_script]} {
        ::rtl::fail "Block design script not found: $bd_script"
    }
    ::rtl::msg "Sourcing vivado/bd.tcl"
    # Scripts of write_bd_tcl return 1, 2 or 3 when a check or a
    # cell fails.
    set rc [source $bd_script]
    if {$rc in {1 2 3}} {
        ::rtl::fail "vivado/bd.tcl reported an error (return value $rc)."
    }
    set bd_files [get_files -quiet *.bd]
    if {[llength $bd_files] != 1} {
        ::rtl::fail "vivado/bd.tcl must create exactly one block design (found [llength $bd_files])."
    }
    set bd_file [lindex $bd_files 0]
    open_bd_design $bd_file
    if {[llength [get_bd_cells -quiet]] == 0} {
        ::rtl::fail "The block design of vivado/bd.tcl has no cell."
    }
    validate_bd_design
    save_bd_design
    set wrapper [make_wrapper -files $bd_file -top]
    add_files -norecurse $wrapper
    set_property top [file rootname [file tail $wrapper]] [current_fileset]
    update_compile_order -fileset sources_1
}

# ------------------------------------------------------------
# Bitstream and hardware export
# ------------------------------------------------------------

set impl [get_runs impl_1]
set launched 0
if {[get_property PROGRESS $impl] ne "100%" || [get_property NEEDS_REFRESH $impl]} {
    if {[get_property PROGRESS [get_runs synth_1]] ne "0%"} {
        reset_run synth_1
    }
    set jobs [env_count FPGA_BUILD_JOBS 2]
    ::rtl::msg "launch_runs impl_1 -to_step write_bitstream -jobs $jobs"
    launch_runs impl_1 -to_step write_bitstream -jobs $jobs
    wait_on_run impl_1
    set launched 1
}
if {[get_property PROGRESS $impl] ne "100%"} {
    ::rtl::fail "Implementation did not finish: [get_property STATUS $impl]"
}
set wns [get_property STATS.WNS $impl]
set whs [get_property STATS.WHS $impl]
puts "TIMING: WNS=$wns ns WHS=$whs ns"
if {([string is double -strict $wns] && $wns < 0) || ([string is double -strict $whs] && $whs < 0)} {
    puts "WARNING: \[RTL\] Timing is not met (WNS=$wns ns, WHS=$whs ns)."
}

# An export holds the time it was written: it is written only when
# it is missing or older than the result, so that a run that builds
# nothing leaves the export of the software workspace as it is.
set xsa [::rtl::hw_export_file]
set bit [lindex [glob -nocomplain -directory [get_property DIRECTORY $impl] *.bit] 0]
if {$launched || ![file isfile $xsa] ||
    ($bit ne "" && [file mtime $bit] > [file mtime $xsa])} {
    write_hw_platform -fixed -include_bit -force $xsa
    ::rtl::msg "Hardware export: $xsa"
} else {
    ::rtl::msg "Hardware export (unchanged): $xsa"
}
close_project
