# ============================================================
# RTL Workspace Vitis Workspace Creation (Vitis Classic, xsct)
# ============================================================
# Usage (through common/scripts/run_xsct.sh, make vitis):
#   run_xsct.sh create_vitis.tcl <project_dir> <project_name>
#
# Creates the workspace vivado/build/<ver>/<BOARD>/<name>.sdk/
# from the hardware export <name>.xsa of make bitstream: one
# platform (standalone domain on APP_PROC) and one application per
# name in APPS, and builds them. Settings: vivado/config.tcl
# (APP_PROC, APPS, APP_DRIVERS, APP_TEMPLATE).
# Sources are linked, not copied:
#   src/app/<name>/<app>/    the application (an lscript.ld there
#                            is its linker script)
#   src/app/<name>/common/   optional, shared by every application
#   <APP_DRIVERS>/common/ and <APP_DRIVERS>/standalone/ (its src/
#                            when it has one): drivers that the
#                            hardware export does not carry
# Optional vivado/bsp.tcl of the project is sourced after the
# platform was created and before it is generated (bsp config,
# bsp setlib). An existing workspace is never overwritten.
# xsct is Tcl 8.5.

set script_dir [file dirname [file normalize [info script]]]
source [file join $script_dir rtl_common.tcl]

if {[llength $argv] != 2} {
    ::rtl::fail "Usage: create_vitis.tcl <project_dir> <project_name>"
}
foreach {project_dir name} $argv break
set project_dir [file normalize $project_dir]
if {![info exists ::env(VIVADO_VERSION)]} {
    ::rtl::fail "VIVADO_VERSION is not set (run make vitis)."
}
set ::rtl::tool_version $::env(VIVADO_VERSION)

::rtl::load_project $project_dir project $name

set proc_name $::rtl::project::APP_PROC
set apps      $::rtl::project::APPS
set drivers   $::rtl::project::APP_DRIVERS
set template  $::rtl::project::APP_TEMPLATE
set xsa       [::rtl::hw_export_file]
set ws        [::rtl::sdk_dir]
set app_root  [file join $::rtl::root src app $name]

# ---- checks before anything is created ----
if {$proc_name eq ""} {
    ::rtl::fail "APP_PROC is not set in vivado/config.tcl."
}
if {[llength $apps] == 0} {
    ::rtl::fail "APPS is empty in vivado/config.tcl."
}
foreach app $apps {
    if {![regexp {^[A-Za-z][A-Za-z0-9_]*$} $app] || $app eq "common" || $app eq $name} {
        ::rtl::fail "Invalid application name in APPS: '$app' (a letter, then letters, digits, _; not 'common', not the project name)."
    }
    if {[llength [lsearch -all -exact $apps $app]] != 1} {
        ::rtl::fail "APPS names the application '$app' twice."
    }
    # Vitis creates the system project <app>_system beside it.
    if {"${app}_system" eq $name || [lsearch -exact $apps "${app}_system"] >= 0} {
        ::rtl::fail "Invalid application name in APPS: '${app}_system' is the system project of '$app'."
    }
    if {![file isdirectory [file join $app_root $app]]} {
        ::rtl::fail "Application sources not found: src/app/$name/$app"
    }
}
# True when a symbolic link lies on the way from the workspace root
# to the path (given relative to the root).
proc has_link {rel} {
    set walk $::rtl::root
    foreach part [file split $rel] {
        set walk [file join $walk $part]
        if {![catch {file type $walk} type] && $type eq "link"} {
            return 1
        }
    }
    return 0
}
foreach sub [concat $apps common] {
    if {[has_link [file join src app $name $sub]]} {
        ::rtl::fail "Symbolic link on the way to the application sources: src/app/$name/$sub"
    }
}
set driver_dirs {}
foreach dir $drivers {
    if {[file pathtype $dir] ne "relative" || [lsearch -exact [file split $dir] ..] >= 0 ||
        ![regexp {^src/fw/(private|import|ai)/[^/]+/[^/]+$} $dir]} {
        ::rtl::fail "Invalid entry in APP_DRIVERS: '$dir' (expected src/fw/<kind>/<category>/<ip_name>)."
    }
    foreach sub {{} common standalone standalone/src} {
        if {[has_link [file join $dir $sub]]} {
            ::rtl::fail "Symbolic link on the way to the driver sources of APP_DRIVERS: '$dir'"
        }
    }
    set abs [file join $::rtl::root $dir]
    if {![file isdirectory $abs]} {
        ::rtl::fail "Driver directory not found: $dir"
    }
    foreach sub {common standalone} {
        set part [file join $abs $sub]
        if {$sub eq "standalone" && [file isdirectory [file join $part src]]} {
            set part [file join $part src]
        }
        if {[file isdirectory $part]} {
            lappend driver_dirs $part
        }
    }
}
if {![file isfile $xsa]} {
    ::rtl::fail "Hardware export not found: $xsa (run make bitstream first)."
}
if {[file exists $ws]} {
    ::rtl::fail "Workspace already exists: $ws (remove it to create the workspace again)."
}

# ---- platform ----
::rtl::msg "Hardware export: $xsa"
file mkdir $ws
setws $ws
platform create -name $name -hw $xsa -proc $proc_name -os standalone -out $ws
set bsp_script [file join $project_dir vivado bsp.tcl]
if {[file isfile $bsp_script]} {
    ::rtl::msg "Sourcing vivado/bsp.tcl"
    source $bsp_script
}
platform write
platform generate

# ---- applications ----
set common_dir [file join $app_root common]
set elfs {}
foreach app $apps {
    set app_dir [file join $app_root $app]
    app create -name $app -platform $name -proc $proc_name -os standalone -lang c -template $template
    set dirs [list $app_dir]
    if {[file isdirectory $common_dir]} {
        lappend dirs $common_dir
    }
    foreach dir [concat $dirs $driver_dirs] {
        importsources -name $app -path $dir -soft-link
        app config -name $app -add include-path $dir
    }
    set lscript [file join $app_dir lscript.ld]
    if {[file isfile $lscript]} {
        app config -name $app -set linker-script $lscript
    }
    app build -name $app
    set elf [file join $ws $app Debug $app.elf]
    if {![file isfile $elf]} {
        ::rtl::fail "The build did not produce $elf"
    }
    lappend elfs $elf
}
::rtl::msg "Workspace: $ws"
foreach elf $elfs {
    ::rtl::msg "ELF: $elf"
}
