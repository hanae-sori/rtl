# ============================================================
# Kria KV260 Vision AI Starter Kit Board Configuration
# ============================================================
# Sourced by common/tcl/rtl_common.tcl (namespace ::rtl::board).
# Board files and constraint files: BOARD.md.

# FPGA part (K26 SOM). Used in both board modes.
set FPGA_PART xck26-sfvc784-2LV-c

# Board part for BOARD_MODE board_part: the K26 SOM of the kit
# (board files of the Vivado installation, file version 1.4).
set BOARD_PART xilinx.com:kv260_som:part0:1.4

# Connections to companion boards (board_connections): the
# KV260 carrier card on the SOM240_1 connector (file version
# 1.3).
set BOARD_CONNECTIONS {som240_1_connector xilinx.com:kv260_carrier:som240_1_connector:1.3}

# Board presets: the PS preset comes from the board files in
# board_part mode. Reserved for preset Tcl; not used yet.
set BOARD_PRESETS {}
