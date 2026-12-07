# RTL Workspace

FPGA and RTL development workspace. See `common/rules/` for
the development rules and TREE.md for the directory structure.

## Project Generator

```bash
make ip NAME=<ip_name> CATEGORY=<category> [KIND=<kind>] [PART=<fpga_part>]
                                              # ip_projects/<ip_name>/
make project NAME=<name> BOARD=<board>        # projects/<name>/
make test-generator                           # Generator regression test
```

- Projects are created from `common/templates/ip_project/`
  and `common/templates/project/`. Existing projects are
  never overwritten.
- `make ip` also creates the source directories of the IP in
  the workspace:
  `src/hdl/<kind>/v_src/<category>/<ip_name>/include/`,
  `src/hdl/<kind>/vhd_src/<category>/<ip_name>/`,
  `src/fw/<ip_name>/common/`, and
  `src/fw/<ip_name>/standalone/`. `CATEGORY` is required and
  is one of the names in `common/scripts/hdl_categories.txt`;
  `KIND` is `private` (default), `import`, or `ai`. Both are
  taken from the `make` command line only: a `KIND` or
  `CATEGORY` value that `make` takes from the environment is
  refused. (Not refused: values given through `MAKEFLAGS` or
  `GNUMAKEFLAGS` in the environment, which `make` treats as
  command-line values, and values set in a makefile named in
  `MAKEFILES`.) Another value (also in another
  letter case) stops the run with the list, and nothing is
  created; so does a category list that cannot be used (see
  Source Tree). The sources of `KIND=import` and `KIND=ai`
  are tracked and uploaded (`make ip` says so): hand-written
  design code belongs to `KIND=private`. An IP name is used
  once in the workspace, whatever its kind and category; this
  is checked through `ip_projects/<ip_name>/` only, so a
  source directory of that name left without its project is
  not noticed.
  `make project` also creates `src/app/<name>/`. An existing
  source directory is left untouched. `common` and
  `rtl_common` are not allowed as an IP name, and no name
  whose project the `.gitignore` would ignore as a whole
  (for example `obj_dir`; checked in a git workspace). A
  failed run removes what it created; a source directory
  that got other content meanwhile stays and is named in a
  warning.
- The default IP part is `xc7z020clg484-1`. Boards are
  defined in `boards/<vendor>/<board>/config.tcl`.
- Project Makefiles only set `PROJECT_NAME` (an IP project
  also `HDL_KIND` and `HDL_CATEGORY`, written by `make ip`)
  and include `common/make/ip.mk` or `common/make/project.mk`.

Inside a project:

```bash
make help            # Available targets
make info            # Settings and build paths
make vivado-project  # Create the Vivado project (run_vivado.sh)
```

Build layout (see `common/rules/VIVADO_RULES.md`; `<ver>` is
the Vivado version with `_` instead of the dot, for example
`2023_1`):

```text
vivado/build/<ver>/<BOARD or FPGA_PART>/
├── <PROJECT_NAME>.xpr
├── <PROJECT_NAME>.xsa     # .hdf for Vivado 2019.1
└── <PROJECT_NAME>.sdk/    # SDK / Vitis Classic / Vitis Unified workspace
```

## Source Tree

```text
src/hdl/<kind>/v_src/<category>/<ip_name>/           # .v .sv
src/hdl/<kind>/v_src/<category>/<ip_name>/include/   # .vh .svh
src/hdl/<kind>/vhd_src/<category>/<ip_name>/         # .vhd .vhdl
src/hdl/private/v_src/common/                        # code shared by several IPs
src/fw/<ip_name>/common/                             # register definitions
src/fw/<ip_name>/standalone/                         # bare-metal driver
src/fw/<ip_name>/pynq/                               # PYNQ driver
src/fw/<ip_name>/linux/                              # Linux driver
src/app/<project_name>/                              # application sources
src/tb/common/                                       # shared simulation helpers
```

```bash
make check-hdl-tree   # List HDL files outside the tree (workspace root)
make test-hdl-tree    # Tree check regression test
```

- Raw sources live only in the workspace `src/` directory.
  Projects name the files they use by path (file lists in the
  project `Makefile` and Tcl); they hold no copies and no
  symbolic links.
- Kinds below `src/hdl/`: `private/` (hand-written design
  code), `import/` (outside source for review and
  modification), `ai/` (design attempts written with an AI
  assistant, for evaluation). Below a kind come the language
  directory (`v_src/`, `vhd_src/`), the category, and the IP
  name. The categories are the names in
  `common/scripts/hdl_categories.txt` (now `cpu`, `bus`,
  `peripheral`, `mem`; rules for the list:
  `common/rules/DESIGN_RULES.md`, Source Tree). `common` at
  the place of a category holds code shared by several IPs,
  in `private/` only.
- Driver sources of an IP are sorted by platform below
  `src/fw/<ip_name>/`. `make ip` creates `common/` and
  `standalone/`; `pynq/` and `linux/` are created when that
  driver is started. The register definitions exist once, in
  `common/`. Build outputs of a driver do not belong below
  `src/fw/`: not all of them are covered by an ignore rule
  yet, for example `*.ko` (rules:
  `common/rules/DESIGN_RULES.md`, Source Tree).
- A project's own `src/hdl/` holds `enc/` (encrypted output
  and the wrapper of the encrypted top module; generated, not
  tracked) and, in system projects, `instance/` (modules for
  block design Add Module), each with `v_src/` and
  `vhd_src/`. Rules: `common/rules/DESIGN_RULES.md`, Source
  Tree.
- Project layout: an IP project has `src/drivers/`,
  `src/hdl/`, `src/tb/`; a system project has `src/app/`,
  `src/constraints/`, `src/hdl/`, `src/tb/`.
- Encrypted `enc/` sources as block design module references
  and the `encrypt` rules: see `common/rules/DESIGN_RULES.md`,
  Source Tree (VERIFIED for Vivado 2023.1 on fixtures).
- The Vivado project flow adds every HDL file below the
  project's `src/hdl`; adding raw sources of the workspace
  `src/hdl` by a file list is NOT IMPLEMENTED yet.
- Tracking: hand-written design code is not tracked in this
  repository, so it is never uploaded to GitHub. Every
  `src/hdl` directory is ignored by default (root
  `.gitignore`, section Design Sources). Tracked below the
  workspace `src/hdl`: the language directories `v_src/` and
  `vhd_src/` of `import/` and `ai/` with everything in them,
  and the `.gitkeep` of `import/` and `ai/`; below a system
  project's `src/hdl`:
  the HDL files of `instance/v_src/` and `instance/vhd_src/`;
  below an IP project's `src/hdl`: only its `.gitkeep`.
  Everything else there is ignored. `private/` is ignored as
  a whole: the directory itself is not in the repository, a
  new clone has none, and `make ip` creates it (with
  `KIND=private`, the default). Keep your own
  backup of it. Released IP below `ip/hanaesori/`
  is the exception: its files are tracked wherever they lie
  (Vivado project files, logs, and key files excepted). It
  must hold encrypted HDL only, and that is checked weakly:
  rule 6 of `make git-commit` only looks for a
  `protect begin_protected` line in files with an HDL
  extension. Plain code beside such a block, a plain file
  that quotes that line, and other file types (netlists,
  checkpoints, archives, simulation outputs) are not
  detected. IP packaging (`make package`) is NOT
  IMPLEMENTED: check by hand what you put there.
  `make git-commit` is the second barrier (see Git Workflow,
  Rules enforced).
- Limits of this protection:
  - Any `.gitignore` other than the root one overrides the
    root rules for the paths below it, the `.gitignore` of a
    project included: a `!` line there can re-open a
    `src/hdl`. Keep every `src/hdl` rule in the root
    `.gitignore`, add no `!` lines to other `.gitignore`
    files, and put no `.gitignore` below a `src/hdl`.
  - `git add -f` overrides the `.gitignore` files.
    `make git-commit` still refuses the paths of its rules
    1 to 6 and the files that must not be tracked; other
    ignored files (build and simulation outputs, the lint
    summaries of IP projects) are committed when
    force-added.
  - A direct `git commit` (also from an IDE) skips
    `make git-commit`, and nothing checks the commits at push
    time (NOT IMPLEMENTED): commit with `make git-commit`
    only.
  - A file put into a tracked place by mistake (a readable
    language directory, a testbench, a document) is tracked:
    no check detects design code by its content.
- Board directories (`boards/`) are not a place for HDL:
  `make git-commit` refuses HDL files there.
- `make check-hdl-tree` scans the workspace `src/hdl`,
  `projects/*/src/hdl`, and `ip_projects/*/src/hdl` and
  prints one `MISPLACED: <path>` line per HDL file outside the
  tree (names only, never contents); exit code 1 when it lists
  any. Below the workspace `src/hdl` a file is in place in
  `<kind>/v_src/` or `<kind>/vhd_src/` (the directory of its
  language) below `<category>/<ip_name>/` or, in `private/`
  only, `common/`; a category that is not in the list is
  listed, and without a usable category list the check stops
  with an error. In an IP
  project only `enc/` is in place (`instance/` there is
  listed). It checks the six extensions `.v .sv .vh
  .svh .vhd .vhdl` only, not copies such as `x.sv.bak`.
  Symbolic links are not followed; each one gets a
  `[WARNING]` line.
- `make tree` writes `TREE.md` from what the repository can
  track (`common/scripts/print_tree.sh`), so ignored
  directories do not appear and the file is the same in a
  fresh clone.

## IP Lint

```bash
make lint                     # In ip_projects/<ip_name>/
make lint LINT_DEFINES=DEBUG  # Optional defines, space-separated NAME or NAME=VALUE
make test-lint                # Lint regression test (workspace root)
```

- The IP project Makefile sets `HDL_TOP` (top module) and
  `HDL_FILES` (ordered `.sv` list, each file named
  explicitly, no globs; project-relative or absolute, inside
  the workspace; other extensions, files outside the
  workspace, symbolic links, and paths starting with `-` or
  `+` are refused). The sources are named below
  `$(RTL_SRC_DIR)` (the workspace `src/`), for example
  `$(RTL_SRC_DIR)/hdl/private/v_src/<category>/<ip_name>/<file>.sv`.
  Use
  `=` for `HDL_FILES` when it uses `$(RTL_SRC_DIR)`, because
  `ip.mk` is included at the end of the Makefile. The lint
  runs only in `ip_projects/<ip_name>/` with a `Makefile`
  (not a name starting with `.`).
- `ip.mk` passes the values to `run_lint.sh` as environment
  variables, not as shell text: `HDL_TOP` must be an
  identifier and each `LINT_DEFINES` entry `NAME` or
  `NAME=VALUE` (letters, digits, `_`); anything else is
  refused. An exported `LINT_DEFINES` is also used and shown
  in the `SUMMARY.md` Defines line.
- Runs `verilator --lint-only -Wall -Wno-fatal --top-module
  <HDL_TOP>` through `common/scripts/run_verilator.sh` in the
  project directory with relative paths. Include directories
  are added automatically, in this order, each only where it
  exists: `src/hdl/private/v_src/common/include` of the
  workspace, then the IP's
  `src/hdl/<HDL_KIND>/v_src/<HDL_CATEGORY>/<ip_name>/include`
  (`HDL_KIND` and `HDL_CATEGORY` of the project Makefile,
  set before the include line of `ip.mk`, as `make ip` writes
  them). `make lint` stops before Verilator runs when
  `HDL_KIND` is not `private`, `import`, or `ai`, when
  `HDL_CATEGORY` is not a name of
  `common/scripts/hdl_categories.txt`, when one of them
  comes from the environment, or when that list cannot be
  used.
- PASS: Verilator exit code 0 and no `%Error` line. Warnings
  never fail the target; they are counted by type and file.
- Outputs in `reports/lint/`: `lint.log` (full log, first line
  `CMD:`, last line `EXIT:`; stays local) and `SUMMARY.md`
  (result, tool version, top, defines, file list, counts,
  one line per warning, no absolute paths; not tracked for
  IP projects, because its warning lines name files and
  identifiers of the design code). Paths of
  the project, the workspace, and the home directory are
  masked (`.`, `<RTL_ROOT>`, `~`) where the path continues
  with `/` or the text ends. If `SUMMARY.md`
  would still contain an absolute path (a `/` followed by a
  path character, also after `-I`, `-y`, `-F`, `-f`, `-v`;
  only `http(s)://` URLs are allowed), a path outside the
  workspace, or the user name (any case, as a word), or the
  user name is unknown, the target fails and keeps the
  previous `SUMMARY.md`. A path outside the workspace is any
  home path (`~`, `~/...`), a `<RTL_ROOT>/...` or relative
  path (file or message, relative to the project directory)
  whose `..` climbs above the workspace, or an existing record
  file whose directory resolves physically outside it (a
  symbolic link followed by `..`). The user name is matched as
  a whole word only: `<user>_x`, `<user>2`, or `x<user>` in
  relative text is not detected, and a user name that is a
  word of the summary text (for example `lint` or `file`)
  always fails.
- When Verilator is disabled or not configured, an input is
  invalid, or `reports`, `reports/lint`, or an output file is
  a symbolic link, the target fails and `reports/lint/` is not
  changed.

## RTL File Headers

```bash
make rtl-header MODULE=<name> FILE=<path> [CLOCK="clk / rstn (asynchronous, active low)"]
make test-rtl-header   # Header tool regression test
```

- Prints the header block of `common/rules/DESIGN_RULES.md`
  to stdout; it never writes files.
- `Engineer` is the `RTL_ENGINEER` value from `local/env.sh`
  when the real path of the directory of `FILE` (symlinks
  resolved) is under the workspace `src/hdl/private/` (never
  tracked), and `<engineer>` for every other path in this
  repository, `ip_projects/` included.
  Paths outside the workspace and a `FILE` that is itself a
  symbolic link are refused.
- `make git-commit` refuses HDL files (`.sv`,
  `.svh`, `.v`, `.vh`, `.vhd`, `.vhdl`, any case; deleted
  files and symbolic links are skipped) in which any line,
  comment or code, whose first word is `Engineer` followed by
  an ASCII colon does not hold exactly `<engineer>`. Write
  `// Engineer     : <engineer>` (VHDL:
  `-- Engineer     : <engineer>`); the one-line block form
  `/* Engineer : <engineer> */` is refused because of the
  trailing `*/`, and so is a code line such as a case item
  `ENGINEER: ...`. Other forms (`Engineer - name`, a comment
  after code, non-ASCII separators) are not detected. It is
  not a general personal-data scan, and a direct
  `git commit` does not run it.
- Run it from the workspace root. A relative `FILE` is
  relative to the current directory (the workspace root when
  you run make from it). `make -C <dir>` prints
  "Entering directory" lines to stdout, so do not redirect
  its output into a source file; call
  `common/scripts/rtl_header.sh <module> <file> [clock]`
  instead.
- make expands `$` in command-line values: write `$$` for a
  literal `$` in `CLOCK`.

## Git Workflow

Branches:

- `main`: Verified stable versions. Updated only through
  pull requests.
- `develop/develop_YYYYMMDD`: Development and verification.

### Repository

One repository, `hanae-sori/rtl`: workspace, shared rules and
scripts, system projects (`projects/`), IP projects
(`ip_projects/`: file lists, testbenches, docs, report
summaries except lint, packaging), the tracked part of
`src/`, and
released IP. Hand-written design code (`src/hdl/private/`) is
not in it (see Source Tree).

### First-time setup after cloning

```bash
git clone git@github.com:hanae-sori/rtl.git
cd rtl

make git-hooks-install   # Activate main protection hooks
make git-hooks-status    # Expect "Hook Status: ACTIVE"
```

Clone the repository anew: never move a checkout of an
earlier repository of this workspace onto this history in
place (files that were ignored or kept in a nested clone
there would become untracked files here).

If another `core.hooksPath` or active `.git/hooks` hooks
exist, `git-hooks-install` stops and shows them. Review
them, then run `make git-hooks-install FORCE=1`.

### Daily development

```bash
make git-new-branch                  # Create or switch to develop/develop_<today>
make git-changes                     # Review changes
make git-commit MSG="feat: add ..."  # Stage all changes and commit
make git-push                        # Push the branch to origin
```

Then open a pull request from the development branch to
`main` on GitHub. The pull request is reviewed and merged
by the user.

After the pull request is merged:

```bash
make git-sync   # Fast-forward local main to origin/main
```

### Rules enforced

| Action | main | develop/develop_YYYYMMDD |
|---|---|---|
| commit | Blocked (Makefile, pre-commit hook) | Allowed |
| push | Blocked (Makefile, pre-push hook) | Allowed |
| pull / fetch | Allowed (fast-forward only via git-sync) | Allowed |

- The `git-*` targets always act on this repository: a
  `REPO=` value has no effect. `git-commit` and `git-push`
  refuse every branch that is not `develop/develop_YYYYMMDD`,
  also one named after an IP project.
- Commit messages must start with `feat`, `fix`,
  `refactor`, `test`, `docs`, `build`, `chore`, or `perf`
  followed by `: `.
- `git-commit` refuses files that must not be tracked,
  such as `local/`, license, key, and log files.
- `git-commit` refuses paths outside the allowed places
  among the paths that the commit adds or changes, also when
  they were added with `git add -f`, and commits nothing
  then (a tracked path that the commit does not change is
  not checked): (1) a path below any `src/hdl/` outside the
  language directories named under Source Tree (an empty
  `.gitkeep` is allowed, except below a `src/hdl/private/`,
  at any depth and in any letter case; `ip/hanaesori/` is
  exempt); (2) a
  `.gitignore` below a `src/hdl/`, and any `.gitignore`
  other than the root one that holds a `!` line; (3) a file
  with an HDL extension outside those places,
  `src/tb/common/`, a project's `src/tb/`, and
  `ip/hanaesori/`; (4) the local assistant configuration
  named in the root `.gitignore`; (5) a path below
  `rtl_common/hdl/`; (6) a file with an HDL extension below
  `ip/hanaesori/` that holds no `protect begin_protected`
  line (see the limits under Source Tree). Deleting or
  untracking such a path is allowed.
- `git-commit` refuses HDL files with an `Engineer` line
  that is not `<engineer>`
  (detected forms and limits: see RTL File Headers).
- Do not bypass the hooks with `--no-verify`.

### Regression test

```bash
make git-test
```

Runs the Git targets and hooks in a temporary repository
with a local bare remote. The workspace repository and its
remotes are not touched.
