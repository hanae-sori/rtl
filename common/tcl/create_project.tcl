# ============================================================
# RTL Workspace Vivado Project Creation
# ============================================================
# Usage (through common/make, make vivado-project):
#   run_vivado.sh -mode batch -source create_project.tcl \
#       -tclargs <project_dir> <ip|project> <project_name>
#
# Creates vivado/build/<ver>/<BOARD or FPGA_PART>/<name>.xpr
# (<ver>: Vivado version with "_" for ".", e.g. 2023_1)
# and registers src/hdl, src/tb, and src/constraints.
# An existing generated project is never overwritten.

source [file join [file dirname [file normalize [info script]]] rtl_common.tcl]

if {[llength $argv] != 3} {
    ::rtl::fail "Usage: -tclargs <project_dir> <ip|project> <project_name>"
}
lassign $argv project_dir type name

::rtl::load_project [file normalize $project_dir] $type $name

set build_dir [::rtl::build_dir]
set xpr [file join $build_dir $name.xpr]

if {[file exists $xpr]} {
    ::rtl::fail "Vivado project already exists: $xpr (remove the build directory manually to recreate it)."
}

if {$::rtl::cfg(board_mode) eq "board_part"} {
    # Board files outside the Vivado installation: the user's board
    # store (boards installed from the Vivado Store; a batch run does
    # not search it by itself) and the board_files/ of the board.
    set repos [get_param board.repoPaths]
    if {![catch {get_property -quiet LOCAL_ROOT_DIR [xhub::get_xstores xilinx_board_store]} store] &&
        $store ne "" && [file isdirectory $store]} {
        lappend repos $store
    }
    if {$::rtl::cfg(board_repo) ne ""} {
        lappend repos $::rtl::cfg(board_repo)
    }
    set_param board.repoPaths $repos
    if {[llength [get_board_parts -quiet $::rtl::cfg(board_part)]] == 0} {
        ::rtl::fail "Board part not installed: $::rtl::cfg(board_part)"
    }
}

::rtl::msg "Vivado $::rtl::cfg(version), part $::rtl::cfg(part), board mode $::rtl::cfg(board_mode)"
file mkdir $build_dir
create_project $name $build_dir -part $::rtl::cfg(part)

if {$::rtl::cfg(board_mode) eq "board_part"} {
    set_property board_part $::rtl::cfg(board_part) [current_project]
    if {[llength $::rtl::cfg(board_connections)] > 0} {
        set_property board_connections $::rtl::cfg(board_connections) [current_project]
    }
}

set hdl_count [::rtl::add_sources]
if {$::rtl::cfg(top) ne "" && $hdl_count > 0} {
    set_property top $::rtl::cfg(top) [get_filesets sources_1]
}

close_project
::rtl::msg "Project created: $xpr"
