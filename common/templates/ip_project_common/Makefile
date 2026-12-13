# @NAME@ ip project Makefile: the shared project of the category
# @CATEGORY@ (kind @KIND@).
# Shared targets are defined in common/make/ip.mk. Run 'make help'.
# Do not copy shared Make, Tcl, or shell code into this project.

PROJECT_NAME := @NAME@

# Workspace sources of the shared modules of this category:
# src/hdl/<HDL_KIND>/v_src/<HDL_CATEGORY>/@NAME@/ and
# src/hdl/<HDL_KIND>/vhd_src/<HDL_CATEGORY>/@NAME@/.
HDL_KIND     := @KIND@
HDL_CATEGORY := @CATEGORY@

# This project holds several modules. Each target takes one module
# from the make command line only:
#   make lint HDL_TOP=<module>
#   make sim  HDL_TOP=<module> [SIMULATOR=verilator|xsim] [TB=sv|cpp]
# Set per module (replace <module> by the module name; letters,
# digits and _, not starting with a digit):
#   HDL_FILES_<module>      Ordered design file list of the module
#                           (explicit .sv and .v files, no globs;
#                           project-relative or absolute, inside the
#                           workspace). Use '=': $(RTL_SRC_DIR) is
#                           set by ip.mk, included below.
#   SIM_TOP_<module>        Top module of its Verilog/SystemVerilog
#                           testbench.
#   SIM_FILES_<module>      Its testbench files, in src/tb/<module>/
#                           of this project or in the workspace
#                           src/tb/common/.
#   SIM_CPP_FILES_<module>  .cpp and .cc files of its C++ testbench
#                           (it drives the module), same places.
# The testbench prints a line that starts with "SIM_RESULT: PASS"
# when every check passed, and one that starts with
# "SIM_RESULT: FAIL" otherwise. Summaries: reports/lint/<module>.md
# and reports/sim/<module>.md. Documents: docs/<module>/.
#
# HDL_FILES_<module>      = $(RTL_SRC_DIR)/hdl/@KIND@/v_src/@CATEGORY@/@NAME@/<module>.sv
# SIM_TOP_<module>       := tb_<module>
# SIM_FILES_<module>      = src/tb/<module>/tb_<module>.sv
# SIM_CPP_FILES_<module>  = src/tb/<module>/tb_<module>.cpp

include $(dir $(abspath $(lastword $(MAKEFILE_LIST))))../../../../common/make/ip.mk
