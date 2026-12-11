# ============================================================
# HDL Encryption (IEEE 1735 version 2)
# ============================================================
# Usage (through common/scripts/run_encrypt.sh, make encryption):
#   vivado -mode batch -source encrypt_hdl.tcl \
#       -tclargs <v_src|vhd_src> <list file> <work directory>
#
# Encrypts every file named in the list file (one path per line) in
# place. The files are copies in the work directory: encrypt
# overwrites its input and leaves it empty when it fails. The script
# reads no design file itself. It prints counts and, for a file that
# fails, its name and the message of the tool (into the log of the
# run; run_encrypt.sh does not show it).
#
# Key: the active public key of the running Vivado
# (data/pubkey/xilinxt_*_active.v or .vhd), written into a version 2
# key file in the work directory together with the rights below. Only
# Vivado can read the result.
#
# Rights: synthesis, implementation, bitstream generation, and
# simulation (xsim) in Vivado. Not granted: a view of the
# configuration, modification, probing (debug probes in hardware),
# and netlist export. The key file holds no "control decryption"
# line: such a line with activity==simulation withholds the
# simulation.

if {[llength $argv] != 3} {
    puts "ERROR: usage: encrypt_hdl.tcl <v_src|vhd_src> <list file> <work directory>"
    exit 1
}
lassign $argv lang_dir list_file work_dir

switch -- $lang_dir {
    v_src   { set lang verilog; set prefix "`pragma protect"; set key_ext .v }
    vhd_src { set lang vhdl;    set prefix "`protect";        set key_ext .vhd }
    default { puts "ERROR: unknown language directory"; exit 1 }
}

set pub_dir [file join $::env(XILINX_VIVADO) data pubkey]
set pub_files [glob -nocomplain -directory $pub_dir -types f "xilinxt_*_active$key_ext"]
if {[llength $pub_files] != 1} {
    puts "ERROR: expected one active public key (xilinxt_*_active$key_ext) in data/pubkey of Vivado, found [llength $pub_files]"
    exit 1
}
set in [open [lindex $pub_files 0] r]
set pub_key [string trim [read $in]]
close $in

set key_file [file join $work_dir "key$key_ext"]
set out [open $key_file w]
puts $out "$prefix version = 2"
puts $out "$prefix encrypt_agent = \"XILINX\""
puts $out "$prefix encrypt_agent_info = \"Xilinx Encryption Tool\""
puts $out "$prefix begin_commonblock"
puts $out "$prefix control error_handling = \"delegated\""
puts $out "$prefix control runtime_visibility = \"delegated\""
puts $out "$prefix control child_visibility = \"delegated\""
puts $out "$prefix end_commonblock"
puts $out "$prefix begin_toolblock"
puts $out "$prefix rights_digest_method = \"sha256\""
puts $out $pub_key
puts $out "$prefix control xilinx_configuration_visible = \"false\""
puts $out "$prefix control xilinx_enable_modification = \"false\""
puts $out "$prefix control xilinx_enable_probing = \"false\""
puts $out "$prefix control xilinx_enable_netlist_export = \"false\""
puts $out "$prefix control xilinx_enable_bitstream = \"true\""
puts $out "$prefix end_toolblock = \"\""
close $out

set in [open $list_file r]
set files [split [string trim [read $in]] "\n"]
close $in

set failed 0
foreach path $files {
    if {$path eq ""} { continue }
    if {[catch {encrypt -key $key_file -lang $lang $path} msg]} {
        incr failed
        puts "encrypt_hdl: failed: [file tail $path]: $msg"
    }
}
puts "encrypt_hdl: [llength $files] file(s), $failed failed"
if {$failed != 0} { exit 1 }
exit 0
