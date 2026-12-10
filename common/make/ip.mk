# ============================================================
# RTL Workspace Shared Make Rules: IP Projects
# ============================================================
# Included by ip_projects/<kind>/<category>/<name>/Makefile.
# Add IP-specific shared targets (lint, sim, package) here.

PROJECT_TYPE := ip

include $(dir $(lastword $(MAKEFILE_LIST)))common.mk

# ============================================================
# Lint (Verilator)
# ============================================================
# The project Makefile sets:
#   HDL_KIND     Kind of the IP's sources: private, import or ai.
#   HDL_CATEGORY Category of the IP's sources (one of the names
#                that common/scripts/hdl_categories.sh accepts).
#                make ip writes both. make lint stops with an
#                error, before Verilator runs, when either comes
#                from the environment or is not exactly one name of
#                its list (for example empty in a project Makefile
#                written before they existed), or when the reader
#                refuses the category list.
#   HDL_TOP      Top module name.
#   HDL_FILES    Ordered .sv and .v file list, each file named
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
#   $(RTL_SRC_DIR)/hdl/private/v_src/common/include
#   $(RTL_SRC_DIR)/hdl/$(HDL_KIND)/v_src/$(HDL_CATEGORY)/$(PROJECT_NAME)/include
# Both are expanded when make lint runs ('='), from the values of
# HDL_KIND and HDL_CATEGORY that the checks of the lint recipe
# accept (PROJECT_NAME and RTL_SRC_DIR are not checked), also when
# the project Makefile assigns them after its include line; the
# values are stripped as the checks see them (make keeps trailing
# blanks, for example before a comment).
# The values reach run_lint.sh as environment variables, never
# as recipe shell text, so it validates them unchanged.

RTL_SRC_DIR    := $(RTL_ROOT)/src
LINT_INCDIR_CANDIDATES = \
    $(RTL_SRC_DIR)/hdl/private/v_src/common/include \
    $(RTL_SRC_DIR)/hdl/$(strip $(HDL_KIND))/v_src/$(strip $(HDL_CATEGORY))/$(strip $(PROJECT_NAME))/include
LINT_INCDIRS   = $(foreach d,$(LINT_INCDIR_CANDIDATES), \
                    $(patsubst %/.,%,$(wildcard $(d)/.)))
LINT_DEFINES   ?=

# Allowed values of HDL_KIND and HDL_CATEGORY. The kinds are also
# listed in create_project.sh, check_hdl_tree.sh and
# hdl_categories.sh. The categories are the output of
# common/scripts/hdl_categories.sh, the only reader of the list, run
# only when make lint runs: the accepted names, or the word ERROR
# when it refuses the list (its [ERROR] line goes to stderr).
# lint_value_ok: non-empty when the variable named $(1) does not
# come from the environment and holds exactly one word of the list
# $(2). 'override': the command line and 'make -e' cannot replace
# these three variables (the scripts themselves still come from
# SCRIPT_DIR).
override HDL_KINDS      := private import ai
override HDL_CATEGORIES  = $(shell "$(SCRIPT_DIR)/hdl_categories.sh" || echo ERROR)
override lint_value_ok   = $(and $(if $(filter environment,$(firstword $(origin $(1)))),,1),$(filter 1,$(words $($(1)))),$(filter $(2),$($(1))))

.PHONY: lint

lint: export LINT_ARG_PROJECT = $(PROJECT_DIR)
lint: export LINT_ARG_TOP     = $(HDL_TOP)
lint: export LINT_ARG_FILES   = $(HDL_FILES)
lint: export LINT_ARG_DEFINES = $(LINT_DEFINES)
lint: export LINT_ARG_INCDIRS = $(LINT_INCDIRS)
lint:
	@$(if $(call lint_value_ok,HDL_KIND,$(HDL_KINDS)),,$(error HDL_KIND must be set in the project Makefile to one of: $(HDL_KINDS), as make ip writes it (value: '$(HDL_KIND)', from: $(origin HDL_KIND))))
	@$(if $(filter ERROR,$(HDL_CATEGORIES)),$(error The category list is refused (see the [ERROR] line above): common/scripts/hdl_categories.txt))
	@$(if $(call lint_value_ok,HDL_CATEGORY,$(filter-out ERROR,$(HDL_CATEGORIES))),,$(error HDL_CATEGORY must be set in the project Makefile to one of: $(filter-out ERROR,$(HDL_CATEGORIES)) (common/scripts/hdl_categories.txt), as make ip writes it (value: '$(HDL_CATEGORY)', from: $(origin HDL_CATEGORY))))
	@"$(SCRIPT_DIR)/run_lint.sh"

# ============================================================
# Package and Local Release (Vivado)
# ============================================================
# make package: packages the IP (HDL_TOP, HDL_FILES, the headers of
# its include/, package/config.tcl, a standalone driver of
# src/fw) into vivado/build/<ver>/<fpga_part>/package/ and writes
# reports/resource/PACKAGE.md. The sources are packaged as they
# are, so only the kinds import and ai are accepted.
# make release: copies that package to
# ip/hanaesori/<ver>/<ip_name>_v<major>_<minor>/ (ALLOW_IP_RELEASE=1
# in local/env.sh; never over an existing release; never for an IP
# of the release list). Checks: common/scripts/run_package.sh.

.PHONY: package release

package release: export PKG_ARG_PROJECT  = $(PROJECT_DIR)
package release: export PKG_ARG_KIND     = $(strip $(HDL_KIND))
package release: export PKG_ARG_CATEGORY = $(strip $(HDL_CATEGORY))
package release: export PKG_ARG_TOP      = $(HDL_TOP)
package release: export PKG_ARG_FILES    = $(HDL_FILES)

package:
	@"$(SCRIPT_DIR)/run_package.sh" package

release:
	@"$(SCRIPT_DIR)/run_package.sh" release
