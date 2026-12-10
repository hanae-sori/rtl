# @NAME@: Vivado project settings (version independent).
# Version-specific settings: vivado/compat/<ver>.tcl
# Build directory: vivado/build/<ver>/<BOARD>/
# (<ver>: Vivado version with "_" for ".", e.g. 2023_1)

# Top-level module. Empty: selected automatically by Vivado.
set TOP ""

# Board directory name: boards/<vendor>/<BOARD>/
set BOARD @BOARD@

# Board mode:
#   part       : FPGA part from the board configuration (default).
#   board_part : Board part and board presets (requires board files).
set BOARD_MODE part

# Block design: make bitstream sources vivado/bd.tcl when the
# project has no block design yet.

# Software (make vitis, make run; Vitis Classic 2023.1).
# Processor of the platform and the applications, for example
# ps7_cortexa9_0 (Zynq-7000) or psu_cortexa53_0 (Zynq UltraScale+).
set APP_PROC ""
# Applications: one name per directory src/app/@NAME@/<app>/ of
# the workspace (a letter, then letters, digits, _). The directory
# src/app/@NAME@/common/, when it exists, is shared by all of them.
set APPS {}
# Driver sources that the applications compile, for IPs whose
# driver is not part of the packaged IP: workspace paths
# src/fw/<kind>/<category>/<ip_name> (its common/ and standalone/).
set APP_DRIVERS {}
