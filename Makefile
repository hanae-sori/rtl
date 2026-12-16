SHELL := /bin/bash

.DEFAULT_GOAL := help

# ============================================================
# Workspace Configuration
# ============================================================

RTL_ROOT   := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
COMMON_DIR := $(RTL_ROOT)/common
SCRIPT_DIR := $(COMMON_DIR)/scripts
LOCAL_DIR  := $(RTL_ROOT)/local
ENV_FILE   := $(LOCAL_DIR)/env.sh

export NAME BOARD PART CATEGORY KIND LOCAL MSG FORCE ENC STEP

# ============================================================
# Git Environment Isolation
# ============================================================
# External variables that redirect the Git repository,
# index, or object paths are never passed to recipes.
# Git commands always operate on the repository at GIT_ROOT.

GIT_PATH_VARS := GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE \
                 GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
                 GIT_COMMON_DIR GIT_NAMESPACE \
                 GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM

unexport $(GIT_PATH_VARS)

# git-* targets operate on the workspace repository at RTL_ROOT
# only (ip_projects/ is an ordinary directory of it).
GIT_ROOT := $(RTL_ROOT)

GIT := git -C "$(GIT_ROOT)"
GIT_WORKFLOW := "$(SCRIPT_DIR)/git_workflow.sh"

# ============================================================
# Phony Targets
# ============================================================

.PHONY: help
.PHONY: project ip tree test-generator rtl-header test-rtl-header test-lint
.PHONY: test-package test-project-flow test-sim
.PHONY: check-hdl-tree test-hdl-tree test-private-root
.PHONY: ip-private test-ip-private
.PHONY: encryption test-encryption test-enc-top
.PHONY: env-init env env-show
.PHONY: env-cpu env-vivado env-verilator clean-local
.PHONY: git-status git-check git-branch git-pull
.PHONY: git-guard git-remote-guard
.PHONY: git-new-branch git-changes git-commit git-upload-list git-push git-sync
.PHONY: git-hooks-install git-hooks-status git-test

# ============================================================
# Help
# ============================================================

help:
	@echo "================================================"
	@echo " RTL Workspace Management"
	@echo "================================================"
	@echo ""
	@echo "[Project Management]"
	@echo " make project NAME=<name> BOARD=<board> [LOCAL=1]"
	@echo "                          : Create FPGA system project projects/<name>/"
	@echo "                            and src/app/<name>/ (LOCAL=1: a local project,"
	@echo "                            never uploaded)"
	@echo " make ip NAME=<name> CATEGORY=<category> [KIND=<kind>] [PART=<fpga_part>]"
	@echo "                          : Create IP project"
	@echo "                            ip_projects/<kind>/<category>/<name>/,"
	@echo "                            src/hdl/<kind>/v_src/<category>/<name>/,"
	@echo "                            src/hdl/<kind>/vhd_src/<category>/<name>/,"
	@echo "                            and src/fw/<kind>/<category>/<name>/"
	@echo "                            {common,standalone}/"
	@echo "                            (categories: common/scripts/hdl_categories.conf;"
	@echo "                            kinds: private (default), import, ai;"
	@echo "                            default part: xc7z020clg484-1)"
	@echo "                            NAME=common: shared project of the category,"
	@echo "                            no src/fw/"
	@echo "                            On an existing project: creates what is"
	@echo "                            missing and the wrapper <name>_wrapper.v"
	@echo "                            [ENC=\"<category>/<name> ...\"]: encrypted results"
	@echo "                            of a private IP (default <category>/<name>)"
	@echo "                            [STEP=wrapper]: end after the wrapper (the build"
	@echo "                            step is NOT IMPLEMENTED)"
	@echo " make ip-private NAME=<name>"
	@echo "                          : Move IP <name> of the kind ai or import to the"
	@echo "                            kind private, one way: its HDL to src/hdl/private/"
	@echo "                            (of the main checkout in a linked worktree), its"
	@echo "                            project and drivers to ip_projects/private/ and"
	@echo "                            src/fw/private/, HDL_KIND and its own source"
	@echo "                            paths in its Makefile"
	@echo " make rtl-header MODULE=<name> FILE=<path> [CLOCK=\"..\"]"
	@echo "                          : Print RTL file header to stdout (no file written)"
	@echo " make test-generator      : Run project generator regression test"
	@echo " make test-rtl-header     : Run RTL header tool regression test"
	@echo " make test-lint           : Run IP lint (make lint) regression test"
	@echo " make test-sim            : Run IP simulation (make sim) regression test"
	@echo " make test-package        : Run IP packaging (make package, make release)"
	@echo "                            regression test"
	@echo " make test-project-flow   : Run system flow (make bitstream, make vitis,"
	@echo "                            make run) regression test"
	@echo " make encryption [FILE=<path>] [NAME=<name>] [TOP=<module>]"
	@echo "                 [DEPS=\"<category>/<name> ...\"]"
	@echo "                          : Encrypt HDL of a private or imported IP with"
	@echo "                            Vivado into src/hdl/enc/<lang>/<category>/<name>/"
	@echo "                            of the main checkout (not tracked; design files"
	@echo "                            become u_<name>_<NNN>.<ext>; NAME: default the"
	@echo "                            IP directory name; asks for the path without FILE)"
	@echo "                            A run on the whole IP directory also writes"
	@echo "                            u_<name>_top.conf (top, parameters, ports; TOP:"
	@echo "                            its top module, DEPS: encrypted IPs it needs)"
	@echo " make test-encryption     : Run HDL encryption regression test"
	@echo " make test-enc-top        : Run top information (u_<name>_top.conf)"
	@echo "                            regression test (about 25 minutes with Vivado)"
	@echo " make check-hdl-tree      : List HDL files outside the src/hdl source tree"
	@echo " make test-hdl-tree       : Run HDL tree check regression test"
	@echo " make test-private-root   : Run private root regression test"
	@echo " make test-ip-private     : Run IP move to private (make ip-private)"
	@echo "                            regression test"
	@echo " make tree                : Update TREE.md"
	@echo ""
	@echo "[Environment Management]"
	@echo " make env-init            : Create or edit local/env.sh"
	@echo " make env                 : Check environment"
	@echo " make env-show            : Show local settings"
	@echo " make env-cpu             : Show CPU and RAM"
	@echo " make env-vivado          : Check Vivado version"
	@echo " make env-verilator       : Check Verilator version"
	@echo " make clean-local         : Remove local logs and env.sh backups"
	@echo ""
	@echo "[Git Management]"
	@echo " make git-status          : Show Git status"
	@echo " make git-check           : Check remote version"
	@echo " make git-branch          : Show Git branches"
	@echo " make git-pull            : Pull current branch"
	@echo " make git-new-branch      : Create or switch to develop/develop_<today>"
	@echo " make git-changes         : Show branch and working tree changes"
	@echo " make git-commit MSG=\"..\" : Stage all changes and commit (develop only)"
	@echo " make git-upload-list     : Rewrite the .gitignore upload list block from"
	@echo "                            common/scripts/upload_imports.conf (imported"
	@echo "                            IPs), upload_releases.conf (released IP) and"
	@echo "                            local_projects.conf (local system projects);"
	@echo "                            private: HDL never, project and drivers always;"
	@echo "                            ai: everything; import: only if listed"
	@echo " make git-push            : Push the development branch (develop only)"
	@echo " make git-sync            : Fast-forward local main to origin/main"
	@echo " make git-hooks-install   : Activate common/hooks (FORCE=1 to replace)"
	@echo " make git-hooks-status    : Show Git hook status"
	@echo " make git-test            : Run Git workflow regression test"
	@echo " (git-* targets require an independent repository;"
	@echo "  git-check, git-pull, git-new-branch, git-push, and"
	@echo "  git-sync require remote 'origin')"
	@echo ""
	@echo "================================================"

# ============================================================
# Project Management
# ============================================================

# LOCAL comes from the command line only, like CATEGORY and KIND of
# make ip (same limit): LOCAL=1 keeps the project local (its name
# goes into common/scripts/local_projects.conf).
project:
	@$(if $(filter environment,$(firstword $(origin LOCAL))),$(error LOCAL comes from the environment: make project takes LOCAL from its command line only; unset LOCAL in the shell or give LOCAL=1 on the make command line))
	@"$(SCRIPT_DIR)/create_project.sh" project "$$NAME" "$$BOARD" "" "" "$$LOCAL"

# CATEGORY, KIND, ENC and STEP come from the command line only (also
# through the MAKEFLAGS of a calling make): a value from the
# environment, for example a leftover export, stops make ip before the
# generator runs. Limit: make counts a definition in MAKEFLAGS or
# GNUMAKEFLAGS from the environment as command line, and one in a
# makefile named by MAKEFILES as a file; those pass.
ip:
	@$(if $(strip $(LOCAL)),$(error LOCAL applies to make project only: an IP is kept local by its kind (KIND=import, not named in the import list), see make help and README.md, Source Tree))
	@$(if $(filter environment,$(firstword $(origin CATEGORY))),$(error CATEGORY comes from the environment: make ip takes CATEGORY and KIND from its command line only; unset CATEGORY in the shell or give CATEGORY=<category> on the make command line))
	@$(if $(filter environment,$(firstword $(origin KIND))),$(error KIND comes from the environment: make ip takes CATEGORY and KIND from its command line only; unset KIND in the shell or give KIND=<kind> on the make command line))
	@$(if $(filter environment,$(firstword $(origin ENC))),$(error ENC comes from the environment: make ip takes ENC from its command line only; unset ENC in the shell or give ENC="<category>/<name> ..." on the make command line))
	@$(if $(filter environment,$(firstword $(origin STEP))),$(error STEP comes from the environment: make ip takes STEP from its command line only; unset STEP in the shell or give STEP=wrapper on the make command line))
	@"$(SCRIPT_DIR)/create_project.sh" ip "$$NAME" "$$PART" "$$CATEGORY" "$$KIND" "" "$$ENC" "$$STEP"

# Move one IP of the kind ai or import to the kind private
# (common/scripts/ip_private.sh; one way, no other variable). NAME
# comes from the command line only, with the limit of make ip: a
# value from the environment stops make ip-private before the script
# runs.
ip-private:
	@$(if $(filter environment,$(firstword $(origin NAME))),$(error NAME comes from the environment: make ip-private takes NAME from its command line only; unset NAME in the shell or give NAME=<name> on the make command line))
	@"$(SCRIPT_DIR)/ip_private.sh" "$$NAME"

test-ip-private:
	@"$(SCRIPT_DIR)/test_ip_private.sh"

test-generator:
	@"$(SCRIPT_DIR)/test_create_project.sh"

# Print the DESIGN_RULES.md header block for FILE to stdout.
rtl-header:
	@"$(SCRIPT_DIR)/rtl_header.sh" "$$MODULE" "$$FILE" "$$CLOCK"

test-rtl-header:
	@"$(SCRIPT_DIR)/test_rtl_header.sh"

test-lint:
	@"$(SCRIPT_DIR)/test_lint.sh"

test-sim:
	@"$(SCRIPT_DIR)/test_sim.sh"

test-package:
	@"$(SCRIPT_DIR)/test_package.sh"

test-project-flow:
	@"$(SCRIPT_DIR)/test_project_flow.sh"

# Encrypt design files of a private or imported IP with Vivado
# (IEEE 1735) into the shared place src/hdl/enc/<lang>/<category>/
# <name>/ of the main checkout (not tracked; no IP project needed).
# <name> is NAME, else the name of the IP directory. Without FILE the
# script asks for the path. A run on the whole IP directory also
# writes u_<name>_top.conf there: TOP names its top module, DEPS the
# encrypted IPs that its elaboration needs (<category>/<name> ...).
# FILE, NAME, TOP, and DEPS come from the command line only. The
# export line above gives an unset NAME the origin file and an empty
# value, so NAME is refused when it does not come from the command
# line and is not empty (from the environment, or from a makefile
# named in MAKEFILES); TOP and DEPS are refused in the same way.
encryption:
	@$(if $(filter-out undefined command,$(firstword $(origin FILE))),$(error FILE is given on the make command line only (from: $(origin FILE))))
	@$(if $(filter-out command,$(firstword $(origin NAME))),$(if $(value NAME),$(error NAME is not from the command line (origin: $(origin NAME)): make encryption takes NAME from its command line only; unset NAME in the shell (or remove it from the makefile that sets it) or give NAME=<name> on the make command line)))
	@$(if $(filter-out command,$(firstword $(origin TOP))),$(if $(value TOP),$(error TOP is not from the command line (origin: $(origin TOP)): make encryption takes TOP from its command line only; unset TOP in the shell (or remove it from the makefile that sets it) or give TOP=<module> on the make command line)))
	@$(if $(filter-out command,$(firstword $(origin DEPS))),$(if $(value DEPS),$(error DEPS is not from the command line (origin: $(origin DEPS)): make encryption takes DEPS from its command line only; unset DEPS in the shell (or remove it from the makefile that sets it) or give DEPS="<category>/<name> ..." on the make command line)))
	@ENC_ARG_FILE="$$FILE" ENC_ARG_NAME="$$NAME" ENC_ARG_TOP="$$TOP" ENC_ARG_DEPS="$$DEPS" "$(SCRIPT_DIR)/run_encrypt.sh"

test-encryption:
	@"$(SCRIPT_DIR)/test_encrypt.sh"

# Regression test of the top information u_<name>_top.conf
# (common/scripts/enc_top.sh, common/tcl/hdl_top_info.tcl); about 25
# minutes with Vivado. common/scripts/test_enc_top.sh <part> runs one
# part (reader, sv, cand, deps, vhdl, edit).
test-enc-top:
	@"$(SCRIPT_DIR)/test_enc_top.sh"

# List HDL files outside the source tree of
# common/rules/DESIGN_RULES.md (Source Tree). Names only.
check-hdl-tree:
	@"$(SCRIPT_DIR)/check_hdl_tree.sh"

test-hdl-tree:
	@"$(SCRIPT_DIR)/test_check_hdl_tree.sh"

# Regression test of common/scripts/private_root.sh, which tells the
# working tree that holds src/hdl/private/ (scratch repositories only).
test-private-root:
	@"$(SCRIPT_DIR)/test_private_root.sh"

# ============================================================
# Directory Tree
# ============================================================

# TREE.md lists only what the repository can track, the same in
# every clone (common/scripts/print_tree.sh, also used by the
# project generator).
tree:
	@command -v tree >/dev/null 2>&1 || \
		{ echo "[ERROR] tree command not found."; exit 1; }
	@cd "$(RTL_ROOT)" && { \
		echo "# RTL Workspace Directory Structure"; \
		echo ""; \
		echo '~~~text'; \
		"$(SCRIPT_DIR)/print_tree.sh" . 4 || exit 1; \
		echo '~~~'; \
	} > TREE.md.tmp && mv TREE.md.tmp TREE.md
	@echo "[INFO] TREE.md updated."

# ============================================================
# Environment Management
# ============================================================

env-init:
	@"$(SCRIPT_DIR)/create_env.sh"

env:
	@"$(SCRIPT_DIR)/check_env.sh"

# Remove Vivado logs and env.sh backups before a pull
# request. local/env.sh itself is always preserved.
clean-local:
	@shopt -s nullglob; \
	for path in "$(LOCAL_DIR)/logs" "$(LOCAL_DIR)"/env.sh.*.bak.*; do \
		if [[ -e "$$path" || -L "$$path" ]]; then \
			echo "[INFO] Removing: $${path#$(RTL_ROOT)/}"; \
			rm -rf "$$path"; \
		fi; \
	done
	@echo "[INFO] local/env.sh preserved."

env-show:
	@if [[ ! -f "$(ENV_FILE)" ]]; then \
		echo "[ERROR] local/env.sh not found."; \
		echo "Run 'make env-init' first."; \
		exit 1; \
	fi
	@cat "$(ENV_FILE)"

# ============================================================
# CPU and Memory Information
# ============================================================

env-cpu:
	@echo "================================================"
	@echo " System Resources"
	@echo "================================================"
	@echo "Hostname     : $$(hostname -s)"
	@echo "OS           : $$(uname -s)"
	@echo "Architecture : $$(uname -m)"
	@echo ""
	@case "$$(uname -s)" in \
		Linux) \
			echo "Logical CPU : $$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)"; \
			echo ""; \
			lscpu; \
			echo ""; \
			free -h; \
			;; \
		Darwin) \
			echo "Logical CPU  : $$(sysctl -n hw.logicalcpu)"; \
			echo "Physical CPU : $$(sysctl -n hw.physicalcpu)"; \
			echo "CPU Model    : $$(sysctl -n machdep.cpu.brand_string)"; \
			echo "RAM          : $$(( $$(sysctl -n hw.memsize) / 1024 / 1024 / 1024 )) GiB"; \
			;; \
		*) \
			echo "[ERROR] Unsupported operating system."; \
			exit 1; \
			;; \
	esac
	@echo "================================================"

# ============================================================
# EDA Tool Environment
# ============================================================

env-vivado:
	@"$(SCRIPT_DIR)/run_vivado.sh" -version

env-verilator:
	@"$(SCRIPT_DIR)/run_verilator.sh" --version

# ============================================================
# Git Management
# ============================================================

# Verify that GIT_ROOT is the top level of its own Git
# repository. Stop when no repository exists or when only a
# parent directory repository (e.g. the home directory) is
# found, so that Git never operates on the wrong repository.
git-guard:
	@command -v git >/dev/null 2>&1 || \
		{ echo "[ERROR] git command not found."; exit 1; }
	@root="$$(cd "$(GIT_ROOT)" 2>/dev/null && pwd -P)" || \
		{ echo "[ERROR] Repository directory not found: $(GIT_ROOT)"; exit 1; }; \
	top="$$(git -C "$$root" rev-parse --show-toplevel 2>/dev/null)" || top=""; \
	if [[ -z "$$top" ]]; then \
		echo "[ERROR] Git repository is not initialized."; \
		echo "        Repository root: $$root"; \
		echo "        Initialize the repository manually:"; \
		echo "          cd \"$$root\" && git init -b main"; \
		exit 1; \
	fi; \
	top="$$(cd "$$top" && pwd -P)" || exit 1; \
	if [[ "$$top" != "$$root" ]]; then \
		echo "[ERROR] Parent Git repository detected."; \
		echo "        Repository top : $$top"; \
		echo "        Repository root: $$root"; \
		echo "        Git commands would operate on the parent repository."; \
		echo "        Initialize an independent repository manually:"; \
		echo "          cd \"$$root\" && git init -b main"; \
		exit 1; \
	fi

# Verify that remote 'origin' is registered.
git-remote-guard: git-guard
	@if ! $(GIT) remote get-url origin >/dev/null 2>&1; then \
		echo "[ERROR] Remote 'origin' is not registered."; \
		echo "        Register the remote manually:"; \
		echo "          git -C \"$(GIT_ROOT)\" remote add origin <url>"; \
		exit 1; \
	fi

git-status: git-guard
	@$(GIT) status -sb
	@echo ""
	@echo "[Current Commit]"
	@if $(GIT) rev-parse --verify -q HEAD >/dev/null; then \
		$(GIT) log -1 --oneline; \
	else \
		echo "(no commits yet)"; \
	fi

git-check: git-remote-guard
	@$(GIT) fetch origin
	@echo ""
	@$(GIT) status -sb
	@echo ""
	@if ! $(GIT) rev-parse --verify -q refs/remotes/origin/main >/dev/null; then \
		echo "[ERROR] origin/main not found (remote is empty or main not pushed)."; \
		exit 1; \
	fi
	@if ! $(GIT) rev-parse --verify -q HEAD >/dev/null; then \
		echo "[ERROR] No local commits yet. Nothing to compare with origin/main."; \
		exit 1; \
	fi
	@echo "[Local / Remote Main Difference]"
	@echo " Local-only / Remote-only commits:"
	@counts="$$($(GIT) rev-list --left-right --count HEAD...origin/main)" || exit 1; \
	echo "$$counts"; \
	set -- $$counts; \
	if (( $$1 == 0 && $$2 == 0 )); then state="up to date"; \
	elif (( $$2 == 0 )); then state="ahead (local-only commits)"; \
	elif (( $$1 == 0 )); then state="behind (fast-forward possible)"; \
	else state="diverged (fast-forward not possible)"; \
	fi; \
	echo " Status: $$state"
	@echo ""
	@echo "[Remote Main Commit]"
	@$(GIT) log -1 --oneline origin/main

git-branch: git-guard
	@$(GIT) branch -a -v

git-pull: git-remote-guard
	@branch="$$($(GIT) symbolic-ref -q --short HEAD)" || \
		{ echo "[ERROR] Detached HEAD. Check out a branch before pulling."; exit 1; }; \
	if ! upstream="$$($(GIT) rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)"; then \
		echo "[ERROR] No upstream branch configured for '$$branch'."; \
		echo "        Set the upstream branch manually:"; \
		echo "          git -C \"$(GIT_ROOT)\" branch --set-upstream-to=origin/$$branch"; \
		exit 1; \
	fi; \
	echo "[INFO] Pulling '$$branch' from '$$upstream' (fast-forward only)."; \
	if ! $(GIT) pull --ff-only; then \
		if $(GIT) rev-parse --verify -q '@{u}' >/dev/null && \
		   ! $(GIT) merge-base --is-ancestor HEAD '@{u}'; then \
			echo "[ERROR] Fast-forward pull not possible (local and remote have diverged). Resolve manually."; \
		else \
			echo "[ERROR] git pull failed."; \
		fi; \
		exit 1; \
	fi

# ============================================================
# Git Development Workflow
# ============================================================
# Development branches: develop/develop_YYYYMMDD.
# Direct commits and pushes on main are blocked; main is
# updated only through pull requests.

git-new-branch: git-remote-guard
	@$(GIT_WORKFLOW) new-branch

git-changes: git-guard
	@$(GIT_WORKFLOW) changes

git-commit: git-guard
	@$(GIT_WORKFLOW) commit "$$MSG"

# Rewrite the upload list block of the root .gitignore from
# common/scripts/upload_imports.conf, upload_releases.conf and
# local_projects.conf.
git-upload-list: git-guard
	@$(GIT_WORKFLOW) upload-list

git-push: git-remote-guard
	@$(GIT_WORKFLOW) push

git-sync: git-remote-guard
	@$(GIT_WORKFLOW) sync

git-hooks-install: git-guard
	@$(GIT_WORKFLOW) hooks-install "$$FORCE"

git-hooks-status: git-guard
	@$(GIT_WORKFLOW) hooks-status

git-test:
	@"$(SCRIPT_DIR)/test_git_workflow.sh"

