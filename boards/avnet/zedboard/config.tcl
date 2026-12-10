# ============================================================
# ZedBoard Board Configuration
# ============================================================
# Sourced by common/tcl/rtl_common.tcl (namespace ::rtl::board).
# Board files and constraint files: BOARD.md.

# FPGA part. Used in both board modes.
set FPGA_PART xc7z020clg484-1

# Board part for BOARD_MODE board_part. Requires installed
# board files (Avnet, file version 1.4).
set BOARD_PART avnet.com:zedboard:part0:1.4

# Connections to companion boards (board_connections). Empty:
# none.
set BOARD_CONNECTIONS {}

# Board presets: the PS7 preset comes from the board files in
# board_part mode. Reserved for preset Tcl; not used yet.
set BOARD_PRESETS {}
