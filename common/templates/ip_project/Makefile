# @NAME@ ip project Makefile
# Shared targets are defined in common/make/ip.mk. Run 'make help'.
# Do not copy shared Make, Tcl, or shell code into this project.

PROJECT_NAME := @NAME@

# Lint (make lint): top module and ordered .sv file list
# (explicit files, no globs; project-relative or absolute,
# inside the workspace; .sv only). Use '=' for HDL_FILES:
# $(RTL_SRC_DIR) is set by ip.mk, included below.
# HDL_TOP   := <top_module>
# HDL_FILES  = $(RTL_SRC_DIR)/hdl/private/@NAME@/v_src/<top_module>.sv \
#              $(RTL_SRC_DIR)/hdl/private/common/v_src/rst_sync.sv

include $(dir $(abspath $(lastword $(MAKEFILE_LIST))))../../common/make/ip.mk
