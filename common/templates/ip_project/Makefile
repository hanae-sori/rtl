# @NAME@ ip project Makefile
# Shared targets are defined in common/make/ip.mk. Run 'make help'.
# Do not copy shared Make, Tcl, or shell code into this project.

PROJECT_NAME := @NAME@

# Workspace sources of this IP (make ip KIND=, CATEGORY=):
# src/hdl/<HDL_KIND>/v_src/<HDL_CATEGORY>/@NAME@/ and
# src/hdl/<HDL_KIND>/vhd_src/<HDL_CATEGORY>/@NAME@/.
HDL_KIND     := @KIND@
HDL_CATEGORY := @CATEGORY@

# Lint (make lint): top module and ordered file list
# (explicit files, no globs; project-relative or absolute,
# inside the workspace; .sv and .v only). Use '=' for HDL_FILES:
# $(RTL_SRC_DIR) is set by ip.mk, included below. The rst_sync.sv
# line is for the kinds private and import only: a project of the
# kind ai names no file below src/hdl/private/ (lint and sim refuse
# it).
# HDL_TOP   := <top_module>
# HDL_FILES  = $(RTL_SRC_DIR)/hdl/@KIND@/v_src/@CATEGORY@/@NAME@/<top_module>.sv \
#              $(RTL_SRC_DIR)/hdl/private/v_src/common/rst_sync.sv

# Simulation (make sim [SIMULATOR=verilator|xsim] [TB=sv|cpp]):
# testbench files in src/tb/ of this project or in the workspace
# src/tb/common/ (explicit files, no globs). The testbench prints
# a line that starts with "SIM_RESULT: PASS" when every check
# passed, and one that starts with "SIM_RESULT: FAIL" otherwise.
# SIM_TOP   := <testbench_top>
# SIM_FILES  = src/tb/<testbench_top>.sv
# SIM_CPP_FILES = src/tb/<testbench>.cpp

include $(dir $(abspath $(lastword $(MAKEFILE_LIST))))../../../../common/make/ip.mk
