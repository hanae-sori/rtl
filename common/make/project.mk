# ============================================================
# RTL Workspace Shared Make Rules: FPGA System Projects
# ============================================================
# Included by projects/<name>/Makefile.
# Add system-specific shared targets (bd, build, export) here.

PROJECT_TYPE := project

include $(dir $(lastword $(MAKEFILE_LIST)))common.mk

# ============================================================
# System Build (Vivado) and Software (Vitis Classic)
# ============================================================
# make bitstream: Vivado project (created when missing), block
#   design from vivado/bd.tcl, bitstream, and hardware export
#   <PROJECT_NAME>.xsa in vivado/build/<ver>/<BOARD>/.
# make vitis: workspace <PROJECT_NAME>.sdk/ there, with the
#   platform and the applications of APPS (vivado/config.tcl).
# make run APP=<app>: download over JTAG and start the application.
# The values reach the scripts as arguments and environment
# variables, never as recipe shell text.

.PHONY: bitstream vitis run

bitstream:
	@"$(SCRIPT_DIR)/run_vivado.sh" -mode batch -notrace \
		-source "$(TCL_DIR)/build_project.tcl" \
		-tclargs "$(PROJECT_DIR)" "$(PROJECT_NAME)"

vitis:
	@"$(SCRIPT_DIR)/run_xsct.sh" "$(TCL_DIR)/create_vitis.tcl" \
		"$(PROJECT_DIR)" "$(PROJECT_NAME)"

run: export RUN_ARG_APP = $(APP)
run:
	@"$(SCRIPT_DIR)/run_xsct.sh" "$(TCL_DIR)/run_app.tcl" \
		"$(PROJECT_DIR)" "$(PROJECT_NAME)" "$$RUN_ARG_APP"
