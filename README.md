# RTL Workspace

FPGA and RTL development workspace. See `common/rules/` for
the development rules and TREE.md for the directory structure.

## Project Generator

```bash
make ip NAME=<ip_name> CATEGORY=<category> [KIND=<kind>] [PART=<fpga_part>]
                                              # ip_projects/<kind>/<category>/<ip_name>/
make project NAME=<name> BOARD=<board> [LOCAL=1]
                                              # projects/<name>/
make test-generator                           # Generator regression test
```

- Projects are created from `common/templates/ip_project/`
  and `common/templates/project/`. Existing projects are
  never overwritten.
- `make ip` creates the IP project
  `ip_projects/<kind>/<category>/<ip_name>/` and the source
  directories of the IP in the workspace:
  `src/hdl/<kind>/v_src/<category>/<ip_name>/include/`,
  `src/hdl/<kind>/vhd_src/<category>/<ip_name>/`,
  `src/fw/<kind>/<category>/<ip_name>/common/`, and
  `src/fw/<kind>/<category>/<ip_name>/standalone/`. `CATEGORY` is required and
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
  Source Tree). What is uploaded depends on the kind (see
  Source Tree, Upload by kind), and `make ip` says so:
  `KIND=private` never the HDL, always the project and the
  drivers; `KIND=ai` everything; `KIND=import` everything
  with the next `make git-commit` when the name is in the
  import list, else nothing until it is (`make ip` reads the
  list through `common/scripts/upload_list.sh` and stops,
  creating nothing, when the list is refused). `make ip`
  accepts names that the upload lists cannot hold (for
  example upper case letters, non-ASCII letters where the
  locale lets `make ip` accept them, or the reserved names;
  see Source Tree, Upload lists); for such a name it
  warns that its released IP cannot be uploaded and, with
  `KIND=import`, that the IP cannot be uploaded as an
  imported IP.
  Hand-written design code belongs to `KIND=private`. An IP name is used
  once in the workspace, whatever its kind and category; this
  is checked through the IP projects only (below every kind
  and category of `ip_projects/`, and at the former place
  `ip_projects/<ip_name>/`), so a source directory of that
  name left without its project is not noticed.
  `make project` also creates `src/app/<name>/`; with
  `LOCAL=1` the project stays local (Source Tree, Local
  system projects). `PART` of `make ip` is a part name of
  letters, digits, and `-` (for example
  `xck26-sfvc784-2LV-c`). An existing
  source directory is left untouched. `common` and
  `rtl_common` are not allowed as an IP name, and no name
  whose project the `.gitignore` would ignore as a whole
  (for example `obj_dir`; checked in a git workspace; the
  default deny of imported IPs, lifted by the import list,
  does not count). A
  failed run removes what it created and, with `LOCAL=1`,
  puts the local list and the `.gitignore` back as they
  were; a source directory that got other content meanwhile
  stays and is named in a warning. `make ip` refuses
  `LOCAL`: an IP stays local by its kind.
- The default IP part is `xc7z020clg484-1`. Boards are
  defined in `boards/<vendor>/<board>/config.tcl`; the
  boards, their board files and constraint files, and what
  of them is uploaded: `boards/README.md`.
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
src/fw/<kind>/<category>/<ip_name>/common/           # register definitions
src/fw/<kind>/<category>/<ip_name>/standalone/       # bare-metal driver
src/fw/<kind>/<category>/<ip_name>/pynq/             # PYNQ driver
src/fw/<kind>/<category>/<ip_name>/linux/            # Linux driver
src/app/<project_name>/                              # application sources
src/tb/common/                                       # shared simulation helpers
ip_projects/<kind>/<category>/<ip_name>/             # IP project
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
- The drivers and the IP projects are sorted the same way:
  `src/fw/<kind>/<category>/<ip_name>/` and
  `ip_projects/<kind>/<category>/<ip_name>/`, so the path
  alone tells the kind and the category of an IP in each of
  the three trees. `make ip` creates all three with the same
  kind and category; no tool checks later that they still
  agree. The former flat places `ip_projects/<ip_name>/` and
  `src/fw/<ip_name>/` are not accepted any more.
- Driver sources of an IP are sorted by platform below
  `src/fw/<kind>/<category>/<ip_name>/`. `make ip` creates `common/` and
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
  repository, so it is never uploaded to GitHub; imported code
  only for the IPs of the import list (see Upload by kind).
  Every
  `src/hdl` directory is ignored by default (root
  `.gitignore`, section Design Sources). Tracked below the
  workspace `src/hdl`: the language directories `v_src/` and
  `vhd_src/` of `ai/` with everything in them, the
  `.gitkeep` of `import/` and `ai/`, and below
  `import/v_src/` and `import/vhd_src/` the
  `<category>/<ip_name>/` directories of the IPs in the import
  list; below a system
  project's `src/hdl`:
  the HDL files of `instance/v_src/` and `instance/vhd_src/`;
  below an IP project's `src/hdl`: only its `.gitkeep`.
  Everything else there is ignored. `private/` is ignored as
  a whole: the directory itself is not in the repository, a
  new clone has none, and `make ip` creates it (with
  `KIND=private`, the default). Keep your own
  backup of it. Released IP below `ip/hanaesori/` is
  tracked only in the release directories of the release
  list (see Upload by kind); there its files are tracked
  wherever they lie (Vivado project files, logs, and key
  files excepted). A release that is uploaded
  must hold encrypted HDL only, and that is checked weakly:
  rule 6 of `make git-commit` only looks for a
  `protect begin_protected` line in files with an HDL
  extension. Plain code beside such a block, a plain file
  that quotes that line, and other file types (netlists,
  checkpoints, archives, simulation outputs) are not
  detected. `make package` and `make release` (see IP
  Packaging) build a local release with plain sources and
  refuse an IP of the release list; packaging of encrypted
  code is NOT IMPLEMENTED: check by hand what you put into
  a release that is listed, and never list an IP whose
  release holds plain sources.
  `make git-commit` is the second barrier (see Git Workflow,
  Rules enforced).
- Upload by kind (root `.gitignore`, section IP Projects,
  Drivers, and Released IP; `make git-commit`, rules 7 to 9):

  | Kind | HDL (`src/hdl/<kind>/`) | IP project and drivers |
  |---|---|---|
  | `private` | never | always |
  | `ai` | always | always |
  | `import` | only for an IP in the import list | only for an IP in the import list |

  Inside an IP project its `src/hdl` (`enc/` included),
  generated Vivado projects, build and simulation outputs,
  logs, and the lint summaries are not uploaded; documents,
  the testbench, the Makefile, Tcl, packaging sources, and
  the other report summaries are. Released IP below
  `ip/hanaesori/<ver>/` is uploaded, whatever the kind, only
  in the release directories `<ip_name>_v<major>_<minor>/`
  (digits, for example `spi_master_v1_0`) of the IPs in the
  release list. Directly below `ip_projects/`, `src/fw/`,
  `src/hdl/import/`, `ip/hanaesori/`, and
  `ip/hanaesori/<ver>/` only an empty `.gitkeep` is uploaded:
  the `.gitignore` tracks a `.gitkeep` there whatever it
  holds, and `make git-commit` refuses one with content.
  Below `ip/` only `hanaesori/` is tracked, and
  `ip_projects/`, `src/fw/`, and `ip/` in another letter case
  are ignored as a whole; `make git-commit` refuses all of
  these paths. A path below `ip_projects/` or `src/fw/` outside
  `<kind>/<category>/<ip_name>/` is ignored and refused by
  `make git-commit`, which also refuses a category that is not
  in `common/scripts/hdl_categories.txt` (the `.gitignore`
  does not check the category).
- Upload lists, three tracked files:
  - `common/scripts/upload_imports.txt`: the imported IPs
    whose HDL, IP project, and drivers are uploaded. A
    `private` or `ai` IP named there is not affected.
  - `common/scripts/upload_releases.txt`: the IPs whose
    release directories are uploaded.
  - `common/scripts/local_projects.txt`: the system projects
    that stay local (see Local system projects below). This
    list closes what the other two open: a name in it is not
    uploaded.

  All start empty. In the local list, one project name per
  line (a letter, then `A-Z`, `a-z`, `0-9`, `_`; the names of
  the tree are allowed). In the first two, one IP name per line (a lower case
  letter, then `a-z`, `0-9`, `_`). In every list blank lines
  are skipped, and there are no comments. The name form of
  the IP lists is not that of
  `make ip`, which also accepts names the lists cannot hold
  (for example upper case letters, non-ASCII letters where
  the locale lets `make ip` accept them, or the
  reserved names of the tree other than `common` and
  `rtl_common`, such as `include`): an IP of such a name
  can be in neither list, so it is never uploaded as an
  imported IP or as a release. The match is exact: `spi`
  opens neither `spi_master/` nor
  `spi_master_v1_0/`. A list that is a symbolic link or not
  a regular file, or holds a NUL byte, a line that is not
  a name of its form, a name twice, or, in a list of IPs, a
  reserved name of the tree,
  is refused,
  and the tools that need it stop (rules:
  `common/rules/DESIGN_RULES.md`, Source Tree;
  `common/scripts/upload_list.sh` is the only reader).

  ```bash
  make git-upload-list   # Rewrite the .gitignore block from the lists
  ```

  After changing a list, run `make git-upload-list`: it
  rewrites only the generated block between the two marker
  lines of the root `.gitignore` (section IP Projects,
  Drivers, and Released IP) and refuses a refused list. Then
  commit the list, the `.gitignore`, and the files with
  `make git-commit`, which prints the names that the commit
  adds to or removes from a list, and the lines that it adds
  to or removes from the root `.gitignore` outside the
  generated block, and the lines that diff shows at a new
  place there (moved; without their position, and of two
  swapped neighbours only one). Removing a name does not
  untrack files that are already tracked; untrack them (for
  a release, its release directories instead) and commit
  with `make git-commit`:

  ```bash
  git rm -r --cached --ignore-unmatch -- \
      src/hdl/import/v_src/<category>/<ip_name> \
      src/hdl/import/vhd_src/<category>/<ip_name> \
      ip_projects/import/<category>/<ip_name> \
      src/fw/import/<category>/<ip_name>
  ```
- Local system projects: a system project named in
  `common/scripts/local_projects.txt` (one project name per
  line: a letter, then letters, digits, `_`; the match is
  exact) is not uploaded: `make git-upload-list` writes
  `/projects/<name>` and `/src/app/<name>` into the
  generated block (whatever is there: a directory, a
  symbolic link, a file), and `make git-commit` refuses
  these two entries and every path below them, also when
  force-added (rule 10).

  ```bash
  make project NAME=<name> BOARD=<board> LOCAL=1
  ```

  adds the name to the list, rewrites the block, and then
  creates the project, so the project never exists without
  its ignore lines; a run that fails after that puts both
  files back as they were, unless the project is already in
  its place (then the name stays registered and a warning
  says so). `LOCAL` comes from the make
  command line only. A name that is in the list already is
  created as a local project without `LOCAL=1`, in a git
  workspace only when the block holds its lines (else: run
  `make git-upload-list` first). A local project is refused
  while git tracks a file below one of its two directories,
  and a name the list cannot hold (for example a non-ASCII
  letter that the locale lets `make project` accept) is
  refused with `LOCAL=1`. On `main` (or
  `master`) the name is not added: the list and the
  `.gitignore` are tracked files; commit them on the
  development branch with the next `make git-commit`, which
  prints the names added to and removed from the list. The
  name is visible in both files; the project is not. A
  project that was created before its name was in the list
  is uploaded like every other project: add the name, run
  `make git-upload-list`, and untrack what is tracked
  (`git rm -r --cached --ignore-unmatch -- projects/<name> src/app/<name>`).
  Removing a name uploads the project with the next commit;
  it needs the same approval as a name added to the other
  two lists. A local project exists only in the working tree
  where it was created, and `TREE.md` does not list it.
- Limits of this protection:
  - Any `.gitignore` other than the root one overrides the
    root rules for the paths below it, the `.gitignore` of a
    project included: a `!` line there can re-open a
    `src/hdl` or, below `ip_projects/`, `src/fw/`, or
    `ip/hanaesori/`, what the upload rules keep out. Keep
    every `src/hdl` rule in the root
    `.gitignore`, add no `!` lines to other `.gitignore`
    files, and put no `.gitignore` below a `src/hdl`.
  - `git add -f` overrides the `.gitignore` files.
    `make git-commit` still refuses the paths of its rules
    1 to 10 and the files that must not be tracked; other
    ignored files (build and simulation outputs, the lint
    summaries of IP projects) are committed when
    force-added.
  - A direct `git commit` (also from an IDE) skips
    `make git-commit`, and nothing checks the commits at push
    time (NOT IMPLEMENTED): commit with `make git-commit`
    only. Only the `.gitignore` then keeps hand-written code,
    unlisted imported IPs, and unlisted releases out.
  - A file put into a tracked place by mistake (a readable
    language directory, a testbench, a document, an uploaded
    IP project or driver directory) is tracked: no check
    detects hand-written or imported code by its content. An
    imported IP created with the wrong `KIND` is uploaded
    under the rule of that kind: with `KIND` left at its
    default (`private`) its IP project and drivers, with
    `KIND=ai` also its HDL.
  - Removing a name from a list does not untrack the files
    that are already tracked (see Upload lists).
  - `make git-commit` checks the root `.gitignore` in the
    working tree; that the staged one holds the same bytes is
    not checked (NOT IMPLEMENTED): index flags such as
    assume-unchanged or skip-worktree, or a change during the
    commit, can make them differ.
- Board directories (`boards/`) are not a place for HDL:
  `make git-commit` refuses HDL files there.
- `make check-hdl-tree` scans the workspace `src/hdl`,
  `projects/*/src/hdl`,
  `ip_projects/<kind>/<category>/<ip_name>/src/hdl`, and the
  former flat place `ip_projects/<ip_name>/src/hdl` (a first
  level that is not a kind; every HDL file there is listed,
  as in a project below such a first level or below a
  category outside the list),
  and prints one `MISPLACED: <path>` line per HDL file outside the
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
make lint                     # In ip_projects/<kind>/<category>/<ip_name>/
make lint LINT_DEFINES=DEBUG  # Optional defines, space-separated NAME or NAME=VALUE
make test-lint                # Lint regression test (workspace root)
```

- The IP project Makefile sets `HDL_TOP` (top module) and
  `HDL_FILES` (ordered list of `.sv` and `.v` files, each named
  explicitly, no globs; project-relative or absolute, inside
  the workspace; other extensions, files outside the
  workspace, symbolic links, and paths starting with `-` or
  `+` are refused). The sources are named below
  `$(RTL_SRC_DIR)` (the workspace `src/`), for example
  `$(RTL_SRC_DIR)/hdl/private/v_src/<category>/<ip_name>/<file>.sv`.
  A `.v` file is read like a `.sv` file, as SystemVerilog
  (the default language of Verilator): a Verilog file that
  uses a SystemVerilog keyword as a name (for example
  `wire logic;`) is reported as a syntax error (measured
  with Verilator 5.053).
  Use
  `=` for `HDL_FILES` when it uses `$(RTL_SRC_DIR)`, because
  `ip.mk` is included at the end of the Makefile. The lint
  runs only in `ip_projects/<kind>/<category>/<ip_name>/`
  with a `Makefile` (no part starting with `.`).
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
  used. It does not compare them with the kind and the
  category in the path of the project: a project moved to
  another kind or category lints with the include directory
  that its Makefile names.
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

## IP Packaging

```bash
make package                  # In ip_projects/<kind>/<category>/<ip_name>/
make release                  # Copy the package to ip/hanaesori/<ver>/
make test-package             # Packaging regression test (workspace root)
```

- `make package` packages the IP with Vivado
  (`common/scripts/run_package.sh`,
  `common/tcl/package_ip.tcl`) from `HDL_TOP` and `HDL_FILES`
  of the project Makefile (the file list of `make lint`) and
  from `package/config.tcl`: `IP_VENDOR`, `IP_LIBRARY`,
  `IP_NAME`, and `IP_VERSION` (`<major>.<minor>`, digits), each
  as one plain `set` line; optional `IP_DISPLAY_NAME` and
  `IP_DESCRIPTION`.
- The sources go into the package as they are: nothing is
  encrypted. So only the kinds `import` and `ai` are packaged.
  An IP below `ip_projects/private/` is refused, and so is
  every file of `HDL_FILES` that is not below the language
  directories of the workspace `src/hdl/import/` or
  `src/hdl/ai/` (a file of `src/hdl/private/`, the shared
  code included, a file of the project, a symbolic link). The
  headers (`.vh`, `.svh`) directly in the IP's `include/` are
  given to Vivado with the design files; it packages those
  that the design includes. Packaging of encrypted `private`
  code is NOT IMPLEMENTED.
- No symbolic link may lie on the way to the IP's `include/`
  or its driver directory, be a header, or lie below the
  driver's `standalone/` and `common/` or the project's
  `package/`: the target stops before Vivado runs. After the
  run the package may hold only `component.xml`, `src/` (each
  file equal to a checked design file or header), the driver,
  the customization GUI (the generated one, or the project's),
  and the project's `bd/bd.tcl`. Two packaged files must not
  have the same name: the package holds design files and
  headers in one directory. A package that holds anything
  else is removed, and the target fails. NOT
  DETECTED: a hard link to a file of another place, and code
  that was copied into `import/` or `ai/` by hand.
- Vivado infers the interfaces from the port names (for
  example AXI4-Lite with its clock and reset). Optional files
  of the project: `package/core.tcl` (sourced after the
  inference with the variable `core`, for what inference does
  not do; it runs in a scope of its own, must not add files,
  and must not change the VLNV),
  `package/bd/bd.tcl` (block design script of the IP), and
  `package/xgui/<IP_NAME>_v<major>_<minor>.tcl` (it replaces
  the generated customization GUI).
- The package supports the device family of the project's
  `FPGA_PART`. Name further families in `package/core.tcl`,
  for example
  `set_property supported_families {zynq Production zynquplus Production} $core`.
- Driver: when `standalone/data/` and `standalone/src/` both
  exist below `src/fw/<kind>/<category>/<ip_name>/`, their
  files become `drivers/<IP_NAME>_v<major>_<minor>/` of the
  package (hidden files are left out), and
  `common/<ip_name>_regs.h` is copied beside the driver
  sources.
- Output: `vivado/build/<ver>/<fpga_part>/package/` (not
  tracked; every run replaces it) and
  `reports/resource/PACKAGE.md` (VLNV, tool version, result
  of the integrity check, list of the packaged files). The
  target fails, and no summary and no package are left, when
  Vivado fails, the integrity check does not pass (a core that
  names a file the package does not hold counts as failed),
  or the content check above refuses the package.
- `make release` copies that package to
  `ip/hanaesori/<ver>/<IP_NAME>_v<major>_<minor>/`. It needs
  `ALLOW_IP_RELEASE=1` and `ENABLE_VIVADO=1` in
  `local/env.sh` (`VIVADO_VERSION` names `<ver>`) and a
  summary that reports a passed integrity check for the same
  name, version, and Vivado version. The package is the one
  that the summary names, and it must hold exactly the files
  that the summary lists; the content of the files is not
  checked again, so run it right after `make package` and
  change nothing below `vivado/build/` by hand. It never
  overwrites a release (raise
  `IP_VERSION`), and it refuses an IP that is named in the
  release list: such a release is uploaded and must hold
  encrypted sources. The result is a local release: the root
  `.gitignore` ignores it because its name is not in the
  release list. Never add the name of an IP with a plain
  release to that list.
- Verified with Vivado 2023.1 on a small AXI4-Lite IP
  (Verilog top, SystemVerilog submodule, header, driver): the
  package passes the integrity check, and the released IP is
  placed in a block design with its AXI interface. NOT
  TESTED: Vivado 2019.1 and 2025.2, VHDL sources
  (`HDL_FILES` takes `.sv` and `.v`), synthesis of a design
  that uses the IP, the driver in a BSP.
- `make test-package` runs the checks with a stand-in for
  Vivado and, when Vivado is enabled in `local/env.sh`, the
  packaging itself (about one minute); without Vivado that
  part is NOT TESTED.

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
(`ip_projects/<kind>/<category>/<ip_name>/`: file lists,
testbenches, docs, report summaries except lint, packaging)
and drivers (`src/fw/<kind>/<category>/<ip_name>/`) of the
kinds `private` and `ai`, the tracked part of `src/`, and the
released IP of the IPs in the release list. Hand-written
design code (`src/hdl/private/`) is not in it; imported IPs
(HDL, project, and drivers) only once named in the import
list (see Source Tree, Upload by kind).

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
make git-upload-list                 # After a change of an upload list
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
  `src/tb/common/`, a project's `src/tb/` (an IP project's at
  `ip_projects/<kind>/<category>/<ip_name>/src/tb/`), and
  `ip/hanaesori/`; (4) the local assistant configuration
  named in the root `.gitignore`; (5) a path below
  `rtl_common/hdl/`; (6) a file with an HDL extension below
  `ip/hanaesori/` that holds no `protect begin_protected`
  line (see the limits under Source Tree); (7) a path below
  `src/hdl/import/`, `ip_projects/import/`, or
  `src/fw/import/` outside
  `src/hdl/import/{v_src,vhd_src}/<category>/<ip_name>/`,
  `ip_projects/import/<category>/<ip_name>/`, and
  `src/fw/import/<category>/<ip_name>/` of an IP of the
  import list (directly below `src/hdl/import/`, only an
  empty `.gitkeep`); (8) a path below `ip_projects/` or
  `src/fw/` outside `<kind>/<category>/<ip_name>/` with the
  kind `private`, `import`, or `ai` (directly below, only an
  empty `.gitkeep`); (9) a path below `ip/` outside a release
  directory `ip/hanaesori/<ver>/<ip_name>_v<major>_<minor>/`
  of an IP of the release list (directly below
  `ip/hanaesori/` and `<ver>/`, only an empty `.gitkeep`);
  (10) `projects/<name>` or `src/app/<name>` of a system
  project of the local list, and every path below. In rules 7 and 8
  `<category>` is a name of `common/scripts/hdl_categories.txt`.
  Rules 7 and 9 compare the IP name exactly, and rules 7 to 9
  refuse these places in another letter case. Deleting or
  untracking such a path is allowed.
- `git-commit` refuses the whole commit when the root
  `.gitignore` is missing, a symbolic link (git does not
  follow it), not a regular file, or holds a byte other than
  printable ASCII and LF (the root `.gitignore` is plain
  ASCII with LF line ends: git ends a pattern at a NUL and
  takes CR, TAB, and invisible characters literally; checked
  first, before the paths are listed), when an attribute
  gives the root `.gitignore` a `filter` or a
  `working-tree-encoding` (checked before anything is
  staged, as `git check-attr` reads the attributes from the
  working tree), when an upload list
  or the category list is refused, or when the generated
  block of the root `.gitignore` differs from the lists (run
  `make git-upload-list`; it refuses such a root
  `.gitignore` too). When the commit changes a list,
  it prints the names added and removed before it commits,
  and when it changes the root `.gitignore` outside the
  generated block, the lines added and removed there and the
  lines that moved (see Upload lists; a notice, not a
  refusal).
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
