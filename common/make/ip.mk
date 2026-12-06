# ============================================================
# RTL Workspace Shared Make Rules: IP Projects
# ============================================================
# Included by ip_projects/<name>/Makefile.
# Add IP-specific shared targets (lint, sim, package) here.

PROJECT_TYPE := ip

include $(dir $(lastword $(MAKEFILE_LIST)))common.mk

# ============================================================
# Lint (Verilator)
# ============================================================
# The project Makefile sets:
#   HDL_TOP      Top module name.
#   HDL_FILES    Ordered .sv file list, each file named
#                explicitly (no globs), project-relative or
#                absolute, inside the workspace (for example
#                below $(RTL_SRC_DIR)/hdl/). Assign it with '='
#                when it uses $(RTL_SRC_DIR): the project
#                Makefile includes this file at its end.
# Optional on the command line:
#   LINT_DEFINES Space-separated NAME or NAME=VALUE defines. An
#                exported LINT_DEFINES is also used ('?='); the
#                SUMMARY.md Defines line shows the value.
# Include directories (LINT_INCDIRS), in this order, each only
# where it exists (DESIGN_RULES.md Source Tree):
#   $(RTL_SRC_DIR)/hdl/private/common/v_src/include
#   $(RTL_SRC_DIR)/hdl/<kind>/$(PROJECT_NAME)/v_src/include
#     for <kind> private, import, ai
# The values reach run_lint.sh as environment variables, never
# as recipe shell text, so it validates them unchanged.

RTL_SRC_DIR    := $(RTL_ROOT)/src
LINT_INCDIR_CANDIDATES := \
    $(RTL_SRC_DIR)/hdl/private/common/v_src/include \
    $(foreach k,private import ai, \
      $(RTL_SRC_DIR)/hdl/$(k)/$(PROJECT_NAME)/v_src/include)
LINT_INCDIRS   := $(foreach d,$(LINT_INCDIR_CANDIDATES), \
                    $(patsubst %/.,%,$(wildcard $(d)/.)))
LINT_DEFINES   ?=

.PHONY: lint

lint: export LINT_ARG_PROJECT = $(PROJECT_DIR)
lint: export LINT_ARG_TOP     = $(HDL_TOP)
lint: export LINT_ARG_FILES   = $(HDL_FILES)
lint: export LINT_ARG_DEFINES = $(LINT_DEFINES)
lint: export LINT_ARG_INCDIRS = $(LINT_INCDIRS)
lint:
	@"$(SCRIPT_DIR)/run_lint.sh"
