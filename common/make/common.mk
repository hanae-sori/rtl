# ============================================================
# RTL Workspace Shared Project Make Rules
# ============================================================
# Included through common/make/ip.mk or common/make/project.mk.
# The project Makefile defines PROJECT_NAME (IP projects also
# HDL_KIND, HDL_CATEGORY, HDL_TOP and HDL_FILES for make lint).
# Add shared targets here instead of copying them into projects.

SHELL := /bin/bash

.DEFAULT_GOAL := help

ifndef PROJECT_NAME
$(error PROJECT_NAME is not defined in the project Makefile)
endif

ifndef PROJECT_TYPE
$(error Include common/make/ip.mk or common/make/project.mk, not common.mk)
endif

PROJECT_DIR := $(abspath $(dir $(firstword $(MAKEFILE_LIST))))
RTL_ROOT    := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))../..)
SCRIPT_DIR  := $(RTL_ROOT)/common/scripts
TCL_DIR     := $(RTL_ROOT)/common/tcl

.PHONY: help info vivado-project

help:
	@echo "================================================"
	@echo " $(PROJECT_NAME) ($(PROJECT_TYPE) project)"
	@echo "================================================"
	@echo " make info            : Show project settings and build paths"
	@echo " make vivado-project  : Create the Vivado project"
ifeq ($(PROJECT_TYPE),ip)
# The shared project of a category (IP_SHARED in ip.mk): one module
# per run, not packaged.
ifeq ($(strip $(PROJECT_NAME)),common)
	@echo " make lint HDL_TOP=<module> [LINT_DEFINES=\"..\"]"
	@echo "                      : Verilator lint of one module, HDL_FILES_<module>"
	@echo "                        (reports/lint/<module>.md)"
	@echo " make sim HDL_TOP=<module> [SIMULATOR=verilator|xsim] [TB=sv|cpp] [SRC=enc|plain]"
	@echo "                      : Simulation of one module (reports/sim/<module>.md);"
	@echo "                        a shared project is not packaged or released"
else
	@echo " make lint [LINT_DEFINES=\"..\"]"
	@echo "                      : Verilator lint of HDL_FILES (reports/lint/)"
	@echo " make sim [SIMULATOR=verilator|xsim] [TB=sv|cpp] [SRC=enc|plain]"
	@echo "                      : Simulation (reports/sim/); without arguments"
	@echo "                        Verilator with the SystemVerilog and the C++"
	@echo "                        testbench, and the Vivado simulator with the"
	@echo "                        plain sources and with the encrypted files of"
	@echo "                        ENC_IPS (SRC=plain|enc)"
	@echo " make package         : Package the IP with Vivado (kinds import and ai,"
	@echo "                        plain sources; vivado/build/<ver>/<part>/package/)"
	@echo " make release         : Copy the package to ip/hanaesori/<ver>/ (local)"
endif
endif
ifeq ($(PROJECT_TYPE),project)
	@echo " make bitstream       : Block design (vivado/bd.tcl), bitstream, and"
	@echo "                        hardware export (vivado/build/<ver>/<BOARD>/)"
	@echo " make vitis           : Vitis workspace with the platform and the"
	@echo "                        applications of APPS (Vitis Classic 2023.1)"
	@echo " make run APP=<app>   : Download over JTAG and start the application"
endif
	@echo "================================================"

info:
	@"$(SCRIPT_DIR)/project_info.sh" \
		"$(PROJECT_DIR)" "$(PROJECT_TYPE)" "$(PROJECT_NAME)"

vivado-project:
	@"$(SCRIPT_DIR)/run_vivado.sh" -mode batch \
		-source "$(TCL_DIR)/create_project.tcl" \
		-tclargs "$(PROJECT_DIR)" "$(PROJECT_TYPE)" "$(PROJECT_NAME)"
