# ============================================================
# RTL Workspace Shared Make Rules: FPGA System Projects
# ============================================================
# Included by projects/<name>/Makefile.
# Add system-specific shared targets (bd, build, export) here.

PROJECT_TYPE := project

include $(dir $(lastword $(MAKEFILE_LIST)))common.mk
