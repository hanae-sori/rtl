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
# Shared project (PROJECT_NAME exactly common:
# ip_projects/<kind>/<category>/common/, the modules shared by the
# IPs of one category): it holds several modules, and make lint
# and make sim take one of them, HDL_TOP=<module>, from the make
# command line only (a value from the environment or a makefile is
# refused; one given through MAKEFLAGS or GNUMAKEFLAGS in the
# environment is a command-line value for make and is not
# refused). The files of the module are HDL_FILES_<module> instead
# of HDL_FILES (SIM_TOP_<module>, SIM_FILES_<module> and
# SIM_CPP_FILES_<module> for make sim, below), and the summaries
# are reports/lint/<module>.md and reports/sim/<module>.md instead
# of SUMMARY.md. The scripts check that the project directory is
# named common exactly when PROJECT_NAME is.
# Include directories (LINT_INCDIRS), in this order, each only
# where it exists (DESIGN_RULES.md Source Tree):
#   $(RTL_SRC_DIR)/hdl/private/v_src/common/include
#   $(RTL_SRC_DIR)/hdl/$(HDL_KIND)/v_src/$(HDL_CATEGORY)/common/include
#   $(RTL_SRC_DIR)/hdl/$(HDL_KIND)/v_src/$(HDL_CATEGORY)/$(PROJECT_NAME)/include
# (in a shared project the last two are one directory, given once).
# With HDL_KIND ai the first one is left out: ai code builds from the
# repository alone (DESIGN_RULES.md Shared RTL Sources), so an ai
# module that includes rtl_defs.svh or rtl_func.svh fails here as
# in a clone.
# They are expanded when make lint runs ('='), from the values of
# HDL_KIND and HDL_CATEGORY that the checks of the lint recipe
# accept (PROJECT_NAME and RTL_SRC_DIR are not checked), also when
# the project Makefile assigns them after its include line; the
# values are stripped as the checks see them (make keeps trailing
# blanks, for example before a comment).
# The values reach run_lint.sh as environment variables, never
# as recipe shell text, so it validates them unchanged. The
# variables that pass them (LINT_ARG_*, SIM_ARG_*, PKG_ARG_*) are set
# here only: lint, sim, package and release stop when one of them is
# given on the make command line (args_check).
# With HDL_KIND ai, or in a project below ip_projects/ai/, lint and
# sim refuse a file of HDL_FILES (or HDL_FILES_<module>) and an
# include directory in src/hdl/private/ (run_lint.sh, run_sim.sh).
# In a linked worktree (git worktree add) src/hdl/private/ is the one
# of the main checkout: a candidate below $(RTL_SRC_DIR)/hdl/private/
# is kept when it exists there (PRIVATE_ROOT, incdir_ok), and the
# scripts read every file and include directory below the worktree's
# src/hdl/private/ there, in place (common/scripts/private_paths.sh).

# args_check: stops a recipe when one of the variables named in $(1)
# comes from the make command line (it would replace the value set
# here); cmdline_args: those names.
override cmdline_args = $(strip $(foreach v,$(1),$(if $(filter command,$(firstword $(origin $(v)))),$(v))))
override args_check   = $(if $(call cmdline_args,$(1)),$(error $(call cmdline_args,$(1)) cannot be given on the make command line: ip.mk sets these values for the scripts))

# IP_SHARED: 1 in a shared project, else empty. shared_top_check:
# stops a lint or sim recipe of a shared project when HDL_TOP is
# not given on the command line; $(1) is the call to show.
override IP_SHARED        = $(if $(and $(filter common,$(PROJECT_NAME)),$(filter 1,$(words $(PROJECT_NAME)))),1)
override shared_top_check = $(if $(IP_SHARED),$(if $(filter-out undefined command,$(firstword $(origin HDL_TOP))),$(error HDL_TOP is given on the make command line only in a shared project (from: $(origin HDL_TOP))),$(if $(strip $(HDL_TOP)),,$(error HDL_TOP is required in a shared project: $(1)))))

RTL_SRC_DIR    := $(RTL_ROOT)/src
LINT_INCDIR_CANDIDATES = \
    $(if $(filter ai,$(strip $(HDL_KIND))),,$(RTL_SRC_DIR)/hdl/private/v_src/common/include) \
    $(RTL_SRC_DIR)/hdl/$(strip $(HDL_KIND))/v_src/$(strip $(HDL_CATEGORY))/common/include \
    $(if $(IP_SHARED),,$(RTL_SRC_DIR)/hdl/$(strip $(HDL_KIND))/v_src/$(strip $(HDL_CATEGORY))/$(strip $(PROJECT_NAME))/include)
LINT_INCDIRS   = $(foreach d,$(LINT_INCDIR_CANDIDATES),$(call incdir_ok,$(d)))

# PRIVATE_ROOT: the workspace root that holds src/hdl/private/, the
# output of common/scripts/private_root.sh, the only place that tells
# it (the main checkout in a linked worktree, else this workspace),
# run only when make lint or make sim runs; the word ERROR when it
# refuses (its [ERROR] line goes to stderr), which stops the recipe.
# incdir_ok: the candidate $(1) when it exists, else nothing; a
# candidate below $(RTL_SRC_DIR)/hdl/private/ exists when the same
# relative path exists below src/hdl/private/ of PRIVATE_ROOT. The
# candidate is passed as it is: run_lint.sh and run_sim.sh read the
# private tree of the main checkout in place (private_paths.sh).
override PRIVATE_ROOT = $(shell "$(SCRIPT_DIR)/private_root.sh" || echo ERROR)
override incdir_ok    = $(if $(filter $(RTL_SRC_DIR)/hdl/private/%,$(1)),$(if $(wildcard $(PRIVATE_ROOT)/src/hdl/private/$(patsubst $(RTL_SRC_DIR)/hdl/private/%,%,$(1))/.),$(1)),$(patsubst %/.,%,$(wildcard $(1)/.)))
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
lint: export LINT_ARG_SHARED  = $(IP_SHARED)
lint: export LINT_ARG_KIND    = $(strip $(HDL_KIND))
lint: export LINT_ARG_TOP     = $(HDL_TOP)
lint: export LINT_ARG_FILES   = $(if $(IP_SHARED),$(HDL_FILES_$(HDL_TOP)),$(HDL_FILES))
lint: export LINT_ARG_DEFINES = $(LINT_DEFINES)
lint: export LINT_ARG_INCDIRS = $(LINT_INCDIRS)
lint:
	@$(call args_check,LINT_ARG_PROJECT LINT_ARG_SHARED LINT_ARG_KIND LINT_ARG_TOP LINT_ARG_FILES LINT_ARG_DEFINES LINT_ARG_INCDIRS)
	@$(if $(call lint_value_ok,HDL_KIND,$(HDL_KINDS)),,$(error HDL_KIND must be set in the project Makefile to one of: $(HDL_KINDS), as make ip writes it (value: '$(HDL_KIND)', from: $(origin HDL_KIND))))
	@$(if $(filter ERROR,$(HDL_CATEGORIES)),$(error The category list is refused (see the [ERROR] line above): common/scripts/hdl_categories.conf))
	@$(if $(call lint_value_ok,HDL_CATEGORY,$(filter-out ERROR,$(HDL_CATEGORIES))),,$(error HDL_CATEGORY must be set in the project Makefile to one of: $(filter-out ERROR,$(HDL_CATEGORIES)) (common/scripts/hdl_categories.conf), as make ip writes it (value: '$(HDL_CATEGORY)', from: $(origin HDL_CATEGORY))))
	@$(call shared_top_check,make lint HDL_TOP=<module>)
	@$(if $(filter ERROR,$(PRIVATE_ROOT)),$(error The working tree that holds src/hdl/private/ cannot be told (see the [ERROR] line above): common/scripts/private_root.sh))
	@"$(SCRIPT_DIR)/run_lint.sh"

# ============================================================
# Simulation (Verilator, Vivado simulator)
# ============================================================
# make sim [SIMULATOR=verilator|xsim] [TB=sv|cpp] [SRC=enc|plain]
#   make sim                              all four ways
#   make sim SIMULATOR=verilator TB=sv    Verilator, Verilog/SystemVerilog testbench
#   make sim SIMULATOR=verilator TB=cpp   Verilator, C++ testbench
#   make sim SIMULATOR=xsim               Vivado simulator, Verilog/SystemVerilog
#                                         testbench, both xsim ways
#   make sim SRC=plain                    the three ways with the plain sources
#   make sim SRC=enc                      Vivado simulator, the encrypted files of
#                                         ENC_IPS (xsim-enc)
# SIMULATOR, TB and SRC come from the make command line only (a value
# from the environment or a makefile is refused; one given through
# MAKEFLAGS or GNUMAKEFLAGS in the environment is a command-line
# value for make and is not refused). The project
# Makefile sets, beside the lint variables (an exported variable of
# the same name is used where the Makefile sets none, as for
# LINT_DEFINES; the files are checked in either case):
#   SIM_TOP        Top module of the Verilog/SystemVerilog testbench.
#   SIM_FILES      Its .sv and .v files, each named explicitly, in
#                  the project's src/tb/ or the workspace
#                  src/tb/common/.
#   SIM_CPP_FILES  .cpp and .cc files of the C++ testbench (it
#                  drives the design top HDL_TOP), same places.
#   SIM_DEFINES    Space-separated NAME or NAME=VALUE defines.
#   ENC_IPS        Space-separated entries <category>/<name>: the
#                  encrypted files that make encryption put into
#                  src/hdl/enc/{v_src,vhd_src}/<category>/<name>/ of
#                  the main checkout, the design of the way xsim-enc
#                  (with the files of HDL_FILES in a common place and
#                  the generated wrapper; the IP's other plain files
#                  are left out). From the project Makefile (make ip
#                  writes it for a private IP) or the command line; a
#                  value from the environment is refused. A private
#                  project without a value in its Makefile takes the
#                  default of make ip, $(HDL_CATEGORY)/$(PROJECT_NAME).
# In a shared project (see Lint) make sim HDL_TOP=<module> takes
# SIM_TOP_<module>, SIM_FILES_<module> and SIM_CPP_FILES_<module>,
# whose files lie in the project's src/tb/<module>/ or the
# workspace src/tb/common/; SIM_DEFINES stays one for the project.
# Include directories: those of lint, then
# $(RTL_SRC_DIR)/tb/common/include and the project's src/tb (in a
# shared project its src/tb/<module>), each only where it exists
# (xsim-enc puts the directories of ENC_IPS first and keeps of these
# only those of shared code and of the testbench).
# Result rule, outputs and the ways: common/scripts/run_sim.sh.

SIM_TOP        ?=
SIM_FILES      ?=
SIM_CPP_FILES  ?=
SIM_DEFINES    ?=
ENC_IPS        ?=
SIM_INCDIR_CANDIDATES = $(LINT_INCDIR_CANDIDATES) \
    $(RTL_SRC_DIR)/tb/common/include \
    $(PROJECT_DIR)/src/tb$(if $(IP_SHARED),/$(HDL_TOP))
SIM_INCDIRS    = $(foreach d,$(SIM_INCDIR_CANDIDATES),$(call incdir_ok,$(d)))

.PHONY: sim

sim: export SIM_ARG_PROJECT   = $(PROJECT_DIR)
sim: export SIM_ARG_SHARED    = $(IP_SHARED)
sim: export SIM_ARG_KIND      = $(strip $(HDL_KIND))
sim: export SIM_ARG_TOP       = $(HDL_TOP)
sim: export SIM_ARG_FILES     = $(if $(IP_SHARED),$(HDL_FILES_$(HDL_TOP)),$(HDL_FILES))
sim: export SIM_ARG_TB_TOP    = $(if $(IP_SHARED),$(SIM_TOP_$(HDL_TOP)),$(SIM_TOP))
sim: export SIM_ARG_TB_FILES  = $(if $(IP_SHARED),$(SIM_FILES_$(HDL_TOP)),$(SIM_FILES))
sim: export SIM_ARG_CPP_FILES = $(if $(IP_SHARED),$(SIM_CPP_FILES_$(HDL_TOP)),$(SIM_CPP_FILES))
sim: export SIM_ARG_DEFINES   = $(SIM_DEFINES)
sim: export SIM_ARG_INCDIRS   = $(SIM_INCDIRS)
sim: export SIM_ARG_SIMULATOR = $(SIMULATOR)
sim: export SIM_ARG_TB        = $(TB)
sim: export SIM_ARG_SRC       = $(SRC)
sim: export SIM_ARG_ENC_IPS   = $(ENC_IPS)
sim: export SIM_ARG_ENC_DEFAULT = $(if $(or $(strip $(ENC_IPS)),$(filter command,$(firstword $(origin ENC_IPS)))),,$(strip $(HDL_CATEGORY))/$(strip $(PROJECT_NAME)))
sim:
	@$(call args_check,SIM_ARG_PROJECT SIM_ARG_SHARED SIM_ARG_KIND SIM_ARG_TOP SIM_ARG_FILES SIM_ARG_TB_TOP SIM_ARG_TB_FILES SIM_ARG_CPP_FILES SIM_ARG_DEFINES SIM_ARG_INCDIRS SIM_ARG_SIMULATOR SIM_ARG_TB SIM_ARG_SRC SIM_ARG_ENC_IPS SIM_ARG_ENC_DEFAULT)
	@$(if $(filter-out undefined command,$(firstword $(origin SIMULATOR)) $(firstword $(origin TB))),$(error SIMULATOR and TB are given on the make command line only (from: $(origin SIMULATOR), $(origin TB))))
	@$(if $(filter-out undefined command,$(firstword $(origin SRC))),$(error SRC is given on the make command line only (from: $(origin SRC))))
	@$(if $(filter environment,$(firstword $(origin ENC_IPS))),$(error ENC_IPS is given in the project Makefile or on the make command line only (from: $(origin ENC_IPS))))
	@$(if $(call lint_value_ok,HDL_KIND,$(HDL_KINDS)),,$(error HDL_KIND must be set in the project Makefile to one of: $(HDL_KINDS), as make ip writes it (value: '$(HDL_KIND)', from: $(origin HDL_KIND))))
	@$(if $(filter ERROR,$(HDL_CATEGORIES)),$(error The category list is refused (see the [ERROR] line above): common/scripts/hdl_categories.conf))
	@$(if $(call lint_value_ok,HDL_CATEGORY,$(filter-out ERROR,$(HDL_CATEGORIES))),,$(error HDL_CATEGORY must be set in the project Makefile to one of: $(filter-out ERROR,$(HDL_CATEGORIES)) (common/scripts/hdl_categories.conf), as make ip writes it (value: '$(HDL_CATEGORY)', from: $(origin HDL_CATEGORY))))
	@$(call shared_top_check,make sim HDL_TOP=<module> [SIMULATOR=verilator|xsim] [TB=sv|cpp] [SRC=enc|plain])
	@$(if $(filter ERROR,$(PRIVATE_ROOT)),$(error The working tree that holds src/hdl/private/ cannot be told (see the [ERROR] line above): common/scripts/private_root.sh))
	@"$(SCRIPT_DIR)/run_sim.sh"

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
# Both are refused in a shared project (see Lint): it is not one IP.

.PHONY: package release

package release: export PKG_ARG_PROJECT  = $(PROJECT_DIR)
package release: export PKG_ARG_SHARED   = $(IP_SHARED)
package release: export PKG_ARG_KIND     = $(strip $(HDL_KIND))
package release: export PKG_ARG_CATEGORY = $(strip $(HDL_CATEGORY))
package release: export PKG_ARG_TOP      = $(HDL_TOP)
package release: export PKG_ARG_FILES    = $(HDL_FILES)

package:
	@$(call args_check,PKG_ARG_PROJECT PKG_ARG_SHARED PKG_ARG_KIND PKG_ARG_CATEGORY PKG_ARG_TOP PKG_ARG_FILES)
	@"$(SCRIPT_DIR)/run_package.sh" package

release:
	@$(call args_check,PKG_ARG_PROJECT PKG_ARG_SHARED PKG_ARG_KIND PKG_ARG_CATEGORY PKG_ARG_TOP PKG_ARG_FILES)
	@"$(SCRIPT_DIR)/run_package.sh" release
