# ============================================================
# ZCU104 Board Configuration
# ============================================================
# Sourced by common/tcl/rtl_common.tcl (namespace ::rtl::board).
# Board files and constraint files: BOARD.md.

# FPGA part. Used in both board modes.
set FPGA_PART xczu7ev-ffvc1156-2-e

# Board part for BOARD_MODE board_part (board files of the
# Vivado installation, file version 1.1).
set BOARD_PART xilinx.com:zcu104:part0:1.1

# Connections to companion boards (board_connections). Empty:
# none.
set BOARD_CONNECTIONS {}

# Board presets: the PS preset comes from the board files in
# board_part mode. Reserved for preset Tcl; not used yet.
set BOARD_PRESETS {}
