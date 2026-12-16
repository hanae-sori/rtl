# Design Rules

Applies to all RTL design files. Testbench rules:
`TB_RULES.md`.

## Source Tree

Raw sources live in one place, the workspace `src/` directory.
A project holds no copy of them: it names the files it uses by
path (file lists in the project `Makefile` and Tcl), never
through symbolic links.

    src/
    ├── hdl/
    │   ├── private/                        # same layout below every kind:
    │   │   ├── v_src/
    │   │   │   ├── <category>/<ip_name>/   #   .v .sv
    │   │   │   │   └── include/            #   .vh .svh
    │   │   │   ├── <category>/common/      #   shared code of a category
    │   │   │   │   └── include/
    │   │   │   └── common/                 #   shared code, in private/ only
    │   │   └── vhd_src/
    │   │       ├── <category>/<ip_name>/   #   .vhd .vhdl
    │   │       └── <category>/common/
    │   ├── import/
    │   ├── ai/
    │   └── enc/                            # encrypted IPs, main checkout only:
    │       ├── v_src/<category>/<name>/    #   u_<name>_<NNN>.v .sv, headers
    │       └── vhd_src/<category>/<name>/  #   u_<name>_<NNN>.vhd .vhdl
    ├── fw/
    │   └── <kind>/<category>/<ip_name>/    # driver sources of one IP:
    │       ├── common/                     #   register definitions, shared
    │       ├── standalone/                 #   bare-metal driver
    │       ├── pynq/                       #   PYNQ (Python) driver
    │       └── linux/                      #   Linux driver
    ├── app/<project_name>/     # application of one system project
    └── tb/common/              # shared simulation helpers

    <project>/src/hdl/
    ├── enc/                    # not tracked; a wrapper, where one exists
    └── instance/               # system projects only: v_src/, vhd_src/

    ip_projects/<kind>/<category>/<ip_name>/   # IP project
    ip_projects/<kind>/<category>/common/      # shared project of a category

`<category>` places an IP from the SoC point of view: `cpu`,
`bus`, `peripheral`, or `mem`. The list is the file
`common/scripts/hdl_categories.conf`: one name per line, lower
case letters, digits, and `_`; a regular file, not a symbolic
link. `common/scripts/hdl_categories.sh` is its only reader;
the generator, `make check-hdl-tree`, `make lint`, and
`make git-commit` use it
and stop when it refuses the list. The names of the tree
(`common`, `private`, `import`, `ai`, `v_src`, `vhd_src`,
`include`, `enc`, `instance`, `rtl_common`, `src`, `hdl`) are
not allowed as a category. A new category is added to the
list, to this paragraph, to `README.md` (Source Tree), and to
the rows of the regression tests that pin the list on purpose
(`test_create_project.sh`, `test_check_hdl_tree.sh`).
`common` at the place of a category holds code shared by
several IPs; it exists in `private/` only (`v_src/common/`,
`vhd_src/common/`) and is listed as misplaced below `import/`
and `ai/`. `common` at the place of an IP name holds the code
shared by the IPs of one category, in every kind and with the
same shape in the three trees:
`src/hdl/<kind>/{v_src,vhd_src}/<category>/common/` (module
files, headers in `v_src/<category>/common/include/`),
`ip_projects/<kind>/<category>/common/` (the shared project:
documents, testbenches, lint and simulation of those modules),
and `src/fw/<kind>/<category>/common/` (defined, created only
when needed). Its upload follows the kind: `ai` always;
`private` the project, never the HDL; `import` never (the
upload lists refuse the name `common`). There is one shared
project per kind and category. Every other IP name is used once in the
workspace, whatever its kind and category (checked through the
IP projects, below every kind and category of `ip_projects/`
and at the former place `ip_projects/<ip_name>/`); a shared
project never blocks another IP name.

| Directory | Content | Written by | Uploaded |
|---|---|---|---|
| `src/hdl/private/` | Hand-written design code | User | Never |
| `src/hdl/import/` | Public source taken from outside, for review and modification | Placed by the user; may be changed | Only for an IP in the import list |
| `src/hdl/ai/` | Design attempts written with an AI assistant, for evaluation | AI assistant; the user reviews | Always (the language directories) |
| `src/hdl/enc/` | Encrypted files of `private/` and `import/` IPs, below `<lang>/<category>/<name>/`, in the main checkout only | `make encryption` (generated, not tracked) | Not tracked: the root `.gitignore` ignores the whole place; the commit checks refuse force-added files there, an empty `.gitkeep` excepted |
| `<project>/src/hdl/enc/` | Only a plain wrapper of that project, where one exists (`enc/v_src/`); `make encryption` writes nothing there | Written by hand or generated (not tracked) | Never |
| `<project>/src/hdl/instance/` | Simple modules for block design Add Module, in system projects | User or AI assistant | With the system project |

The IP projects and the drivers are sorted like `src/hdl`, by
kind and category: `ip_projects/<kind>/<category>/<ip_name>/`
and `src/fw/<kind>/<category>/<ip_name>/<platform>/`, so the
path alone tells the kind and the category of an IP in each
tree (the former flat places `ip_projects/<ip_name>/` and
`src/fw/<ip_name>/` are not accepted). The project and the
drivers of a `private` or `ai` IP are uploaded always; those
of an `import` IP, with its HDL, only when it is named in the
import list; released IP below `ip/hanaesori/`, whatever the
kind, only when the IP is named in the release list (see
Upload lists below).

- `v_src/` holds `.v` and `.sv` files; the headers (`.vh`,
  `.svh`) of an IP go to its `include/`
  (`v_src/<category>/<ip_name>/include/`). `vhd_src/` holds
  `.vhd` (and `.vhdl`) files. Subdirectories below an IP
  directory are allowed. A project's `enc/` and `instance/`
  have `v_src/` and `vhd_src/` without the category level;
  the shared place `src/hdl/enc/` has them with the category
  and the name of the results (`<lang>/<category>/<name>/`).
- Project directories: an IP project
  (`ip_projects/<kind>/<category>/<ip_name>/`)
  has `src/drivers/`, `src/hdl/`, and `src/tb/`; a system
  project (`projects/<project_name>/`) has `src/app/`,
  `src/constraints/`, `src/hdl/`, and `src/tb/`. The `src/hdl`
  of an IP project holds at most `enc/`, that of a system
  project also `instance/`. `make encryption` writes nothing
  into a project's own `src/hdl/enc/`; that directory holds
  only a wrapper of the project, where one exists. `import/`
  and `ai/` are not used inside a project.
- Projects name the files of `src/fw/` and `src/app/` by path
  in the same way; the project's own `src/drivers/` and
  `src/app/` are for files that exist only for that project.
  The testbench of an IP stays in its project (`src/tb/`).
- The driver sources of an IP are sorted by platform below
  `src/fw/<kind>/<category>/<ip_name>/`: `common/` (register offsets and bit
  fields, shared by every driver), `standalone/` (bare-metal
  driver), `pynq/` (PYNQ driver, Python), and `linux/` (Linux
  driver). `make ip` creates `common/` and `standalone/`;
  create `pynq/` and `linux/` when that driver is started.
  No tool checks these names.
  The register definitions of an IP exist once, as the C
  header `common/<ip_name>_regs.h`, which the standalone and
  the Linux driver include by its name
  (`#include "<ip_name>_regs.h"`, the directory given as an
  include path). `make package` copies the header beside
  the standalone driver sources of the package
  (`IP_RULES.md`). How the Python driver takes the same
  values (generated from the header, or compared with it by
  a test) is planned, NOT IMPLEMENTED.
  The form of the Linux driver (kernel module, or user space
  through UIO) is NOT DECIDED; nothing below `linux/` is
  defined yet.
  Files that belong to one system project and its board (PYNQ
  notebooks and overlay code, a board device tree) go to
  `src/app/<project_name>/`, not to `src/fw/`. Generated
  outputs (bitstreams, images, kernel modules, object files)
  go to a build directory that is not tracked, never below
  `src/fw/` or `src/app/`. The general ignore rules cover
  some outputs of a driver build in place (object files,
  archives, ELF files, Python bytecode); ignore rules for
  the others (for example `*.ko`, `*.mod.c`,
  `Module.symvers`, `.ipynb_checkpoints/`) are NOT
  IMPLEMENTED, so `make git-commit` would add such files.
- `make ip NAME=<ip_name> CATEGORY=<category> [KIND=<kind>]`
  creates `ip_projects/<kind>/<category>/<ip_name>/`,
  `src/hdl/<kind>/v_src/<category>/<ip_name>/include/`,
  `src/hdl/<kind>/vhd_src/<category>/<ip_name>/`,
  `src/fw/<kind>/<category>/<ip_name>/common/`, and
  `src/fw/<kind>/<category>/<ip_name>/standalone/`; `<kind>` is `private`
  (default), `import`, or `ai`, and `CATEGORY` is required;
  both come from the `make` command line only (a `KIND` or
  `CATEGORY` value that `make` takes from the environment is
  refused; values given through `MAKEFLAGS` or
  `GNUMAKEFLAGS` in the environment, which `make` treats as
  command-line values, and values set in a makefile named in
  `MAKEFILES` are not refused). `KIND=ai` creates tracked
  places and `KIND=import` places that are tracked once the
  IP is named in the import list: never put hand-written
  design code there.
  `make ip NAME=common CATEGORY=<category> [KIND=<kind>]`
  creates the shared project of that kind and category,
  `ip_projects/<kind>/<category>/common/` (without `package/`:
  it is not one IP and is not packaged or released), with
  `src/hdl/<kind>/v_src/<category>/common/include/` and
  `src/hdl/<kind>/vhd_src/<category>/common/`, and no
  `src/fw/` directory. `common` in another letter case and
  `rtl_common` are refused as IP names.
  `make project` creates `src/app/<project_name>/`; with
  `LOCAL=1` the system project stays local: its name goes
  into `common/scripts/local_projects.conf`, and
  `projects/<project_name>/` and `src/app/<project_name>/`
  are not uploaded (`README.md`, Source Tree, Local system
  projects).
  Put the licence and notice files of imported code into the
  IP's directory below `v_src/` or `vhd_src/`: only the
  language directories are tracked.
- Tracking: hand-written design code (`private/`, and every
  HDL file outside the tree) is not tracked in this
  repository, so it is never uploaded to GitHub; imported
  code (`import/`) only for the IPs of the import list. Every
  `src/hdl` directory is ignored by default. Tracked below
  the workspace `src/hdl`: the language directories of
  `ai/` (`v_src/`, `vhd_src/`, with everything in them), below
  the language directories of `import/` the
  `<category>/<ip_name>/` directories of the IPs of the import
  list, and the `.gitkeep` of `import/` and `ai/` (`private/`
  is ignored as a whole and is not in the repository: a new
  clone has none, `make ip` creates it); below a system
  project's `src/hdl`: the
  HDL files of `instance/v_src/` and `instance/vhd_src/`;
  below an IP project's `src/hdl`: only its `.gitkeep`. Keep
  every `src/hdl` rule in the root `.gitignore`: any other
  `.gitignore` overrides it for the paths below, so add no
  `!` lines to other `.gitignore` files and put no
  `.gitignore` below a `src/hdl`. `make git-commit` refuses
  paths outside these places, HDL files outside the HDL
  places (these, `src/tb/common/`, a project's `src/tb/`,
  `ip/hanaesori/`), the paths of the upload rules below, and
  files with an HDL extension below
  `ip/hanaesori/` that hold no `protect begin_protected`
  line; the pre-commit hook runs the same checks on what a
  direct `git commit` will hold, while the hooks are active
  (`make git-hooks-install`; `--no-verify` skips them, and
  for `git -c core.hooksPath=<dir>` (also that setting given
  through the environment), `--work-tree` or
  `GIT_WORK_TREE` naming another directory, and `--git-dir`
  or `GIT_DIR` naming the repository from another directory
  the hooks of this working tree do not run (git runs those
  of the other directory, if any); the
  commits of `git merge` are checked for the message only,
  and those of `git cherry-pick`, `git revert`, `git am`,
  and `git rebase` run neither pre-commit nor commit-msg, so
  they are not checked; see `README.md`, Source Tree).
  The protected-block
  check is weak: plain code beside a protected block and
  files of other types are not detected, and it refuses a
  plain wrapper (`<top>_wrapper.v`) in a released IP.
  `make package` packages the plain sources of an `import`
  or `ai` IP for a local release (`IP_RULES.md`). Packaging
  of encrypted code is NOT IMPLEMENTED; its design settles
  the wrapper and must copy every packaged file into the IP
  directory (Vivado project directories such as `*.srcs/`
  and `*.gen/` are ignored there). The limits are listed in
  `README.md`, Source Tree; the lint summaries of IP projects
  stay local (`README.md`, IP Lint).
- One place for private code: `src/hdl/private/` exists only
  in the main checkout of the repository (its main working
  tree); `common/scripts/private_root.sh` is the only place
  that tells which workspace root that is, and every caller
  stops when it cannot. In a linked worktree
  (`git worktree add`) `make ip` with `KIND=private` creates
  the HDL directories in the main checkout (an existing one is
  left untouched) and the project and the drivers in
  the worktree, and `make lint` and `make sim` read every
  design file and include directory below the worktree's
  `src/hdl/private/` from the same relative path below that
  of the main checkout, in place. Never copy or link private
  code into a worktree: `make lint` and `make sim` refuse to
  run when the worktree's own `src/hdl/private/` holds a file
  or a symbolic link. `make encryption` encrypts a `private`
  IP in the main checkout, and it puts its results into
  `src/hdl/enc/` of the main checkout also when it runs in a
  linked worktree. Details and limits: `README.md`, Source
  Tree.
- Change of kind: `make ip-private NAME=<ip_name>` (workspace
  root, in the working tree that holds the IP) moves one IP of
  the kind `ai` or `import` to `private`, one way: its HDL
  directories to `src/hdl/private/{v_src,vhd_src}/<category>/<ip_name>/`
  (of the main checkout in a linked worktree), its project to
  `ip_projects/private/<category>/<ip_name>/`, its drivers to
  `src/fw/private/<category>/<ip_name>/`, and in its `Makefile`
  `HDL_KIND` and the paths of its own sources; the HDL first,
  each directory with one rename. Before anything changes it
  refuses what it cannot do cleanly (for example a
  destination that exists, a symbolic link, another file
  system, `NAME=common`), and it reads no file below any
  `src/hdl`. Nothing moves code out of `private/`. From the
  move on, the former HDL places
  (`src/hdl/<kind>/{v_src,vhd_src}/<category>/<ip_name>/`)
  count as hand-written code in every content output of git,
  also before the commit, and so do copies of them in other
  working trees: the commit that removes them and every
  earlier commit hold that code, so show them with names and
  counts only. History that is already uploaded is not
  removed. Details and limits:
  `README.md`, Project Generator.
- Upload lists: below `ip_projects/` and `src/fw/` only the
  kind directories `private/`, `import/`, and `ai/` are
  used, and in them only `<category>/<ip_name>/`. The IPs of
  `private/` and `ai/` are tracked; an imported IP
  (`src/hdl/import/{v_src,vhd_src}/<category>/<ip_name>/`,
  `ip_projects/import/<category>/<ip_name>/`,
  `src/fw/import/<category>/<ip_name>/`) only when it is named
  in `common/scripts/upload_imports.conf` (a `private` or `ai`
  IP named there is not affected). Below
  `ip/hanaesori/<ver>/` only the release directories
  `<ip_name>_v<major>_<minor>/` (digits, for example
  `spi_master_v1_0`, below every `<ver>`) of the IPs named in
  `common/scripts/upload_releases.conf` are tracked. The name
  matches exactly: `spi` in a list opens neither `spi_master/`
  nor `spi_master_v1_0/`. Directly below `ip_projects/`,
  `src/fw/`, `src/hdl/import/`, `ip/hanaesori/`, and
  `ip/hanaesori/<ver>/` only an empty `.gitkeep` is uploaded
  (the `.gitignore` tracks a `.gitkeep` there whatever it
  holds; `make git-commit` refuses one with content). Below
  `ip/` only `hanaesori/` is tracked, and `ip_projects/`,
  `src/fw/`, and `ip/` in another letter case are ignored
  as a whole. A third list, `common/scripts/local_projects.conf`,
  names the system projects that stay local (one project name
  per line: a letter, then `A-Z`, `a-z`, `0-9`, `_`; the names
  of the tree are allowed there): `projects/<name>` and
  `src/app/<name>` of such a project, with everything below,
  are ignored through the same generated block, and
  `make git-commit` refuses them. All lists start without a
  name. A list of IPs holds one IP name per line (a lower
  case letter, then `a-z`, `0-9`, `_`). In every list, the
  category list included, the text from the first `#` of a
  line to its end is a comment, dropped with the spaces and
  tabs before it, and blank lines are skipped; a list file
  holds only printable ASCII characters, tabs, and line
  feeds, and no line of more than 1000 characters; a former
  `<name>.txt` beside a list makes its reader refuse the
  list. `make ip` accepts names the IP lists cannot hold
  (for example upper case letters, non-ASCII letters where
  the locale lets `make ip` accept them, or the
  reserved names below other than `common` and
  `rtl_common`): an IP of such a name can be in neither
  list, so it is never uploaded as an imported IP or as a
  release, and `make ip` warns. A list is refused, and the
  tools that need it stop, when it is a symbolic link or not
  a regular file,
  holds a NUL byte, a line that is not a name of its form, a
  name twice, or, in a list of IPs, a reserved name of the tree
  (`common`, `private`, `import`, `ai`, `src`, `hdl`, `v_src`,
  `vhd_src`, `include`, `enc`, `instance`, `rtl_common`).
  `common/scripts/upload_list.sh` is the only
  reader of the lists. After a
  list changes, `make git-upload-list` rewrites the generated
  block between the two marker lines of the root `.gitignore`;
  `make git-commit` refuses a block that differs from the
  lists. Removing a name does not untrack files that are
  already tracked: untrack them with
  `git rm -r --cached -- <path>` and commit with
  `make git-commit`. No check recognizes imported or
  hand-written code by its content: an imported IP created
  with another `KIND` is uploaded under the rule of that
  kind (with `KIND` left at its default, `private`, its
  project and drivers). The limits are listed in
  `README.md`, Source Tree.
- `make check-hdl-tree` (workspace root) lists HDL files (the
  six extensions `.v .sv .vh .svh .vhd .vhdl`) that are
  outside the tree, also one in the wrong language directory,
  by name only: below the workspace `src/hdl` everything
  outside `<kind>/v_src/` and `<kind>/vhd_src/` or, there, not
  below `<category>/<ip_name>/` (`<category>/common/`
  included, in every kind) or, in `private/` only,
  `common/` (a category that is not in the list included);
  below `src/hdl/enc/` everything outside `enc/v_src/` and
  `enc/vhd_src/` or, there, not below `<category>/<name>/` (a
  category of the list, `<name>` by the rule of `NAME` of
  `make encryption`, so `common` is listed), and there a
  design file under another name than `u_<name>_<NNN>.<ext>`
  (three digits, the extension in lower case) directly in
  `<name>/` (headers at any depth; the check goes by names
  only and does not tell an encrypted file from a plain one);
  below a system project's `src/hdl` everything outside the
  language directories of `enc/` and `instance/`; below an IP
  project's `src/hdl`
  (`ip_projects/<kind>/<category>/<ip_name>/src/hdl`)
  everything outside those of `enc/`; at the former flat
  place `ip_projects/<ip_name>/src/hdl` (a first level that
  is not a kind) everything, and so in an IP project below
  such a first level or below a category outside the list.
- The Vivado project flow (`make vivado-project`,
  `::rtl::add_sources`) adds every HDL file below the
  project's `src/hdl` to one fileset. Adding raw sources of
  the workspace `src/hdl` by a file list is NOT IMPLEMENTED
  yet.
- `instance/`: modules for block design Add Module (module
  references). The file that defines the referenced module
  must be plain Verilog (`.v`) or VHDL (`.vhd`): Vivado
  module references do not accept SystemVerilog or VHDL-2008
  at the top level (UG994, Vivado 2023.1, "Limitations of the
  Module Reference Feature"). Simple code with literal
  values: no `rtl_defs.svh` or `rtl_func.svh`, no delay hooks.
- `enc/`, verified with Vivado 2023.1 on small fixtures (block
  design validated, out-of-context synthesis completed): an
  IEEE 1735 encrypted Verilog or VHDL source can be a module
  reference directly, and an encrypted SystemVerilog module
  can sit below a plain Verilog wrapper. NOT TESTED: Vivado
  2019.1 and 2025.2, implementation, simulation, AXI
  interface inference, other parameter types,
  multi-dimensional ports, larger hierarchies below the
  reference, several instances, IP packaging of encrypted
  sources (a block design with a module reference cannot be
  packaged as an IP, UG994).
- Every encrypted top module has its wrapper, a project's
  `src/hdl/enc/v_src/<top>_wrapper.v`, the module that is
  referenced (Add Module) or packaged; it is required when
  the top is SystemVerilog (module references need a Verilog
  or VHDL top). The wrapper is plain Verilog-2001 with literal
  values, no `rtl_defs.svh` or `rtl_func.svh` (ports: see
  Types and Statements). It holds only the instance of the
  top module and the port and parameter mapping, no logic.
  Its header's `Dependencies` lists only `<top>_wrapper` and
  `<top>`, and no comment is copied from `private/`.
- Apart from the wrappers (a project's `src/hdl/enc/v_src/`),
  files in the shared `src/hdl/enc/` are encrypted as a
  whole (no plain header region); headers they include are
  encrypted too; no plain `.vh` or `.svh` from `private/` goes
  into `src/hdl/enc/`.
- A fully encrypted file shows no module name or port as
  text; Vivado shows the cell's pins (direction, width) and
  parameters. Interface descriptions come from Vivado Tcl or
  the author of the code.
- `encrypt` (Vivado 2023.1) overwrites its input; a failed
  run leaves it empty (observed). Use version 2 pragmas (a
  key file with the version, common block, and tool block; a
  public key alone is refused).
- Never run `encrypt` on the original file, and never put an
  unencrypted copy of `private/` code into `src/hdl/enc/` or
  a project's `enc/`. Make the copy in a separate work
  directory below `src/hdl/private/` (outside `v_src/` and
  `vhd_src/`), run `encrypt` on that copy, and
  check the exit status, that the result is not empty, that
  it differs from the copy before encryption (kept in the
  work directory), and that no non-blank line of that copy
  other than `pragma protect` lines appears in it; only then
  move the result to `src/hdl/enc/` and remove the work
  directory. The check is done by a script that prints only
  a verdict, or by the author. `src/hdl/enc/` holds only
  encrypted files. `make encryption` writes nothing into a
  project's own `src/hdl/enc/`; that directory holds only a
  wrapper of the project, where one exists.
- `make encryption [FILE=<path>] [NAME=<name>] [TOP=<module>]
  [DEPS="<category>/<name> ..."]` (workspace
  root) is that script, for the kinds `private` and `import`:
  it takes one design file, or the directory of an IP or a
  directory in it (below
  `src/hdl/<kind>/<lang>/<category>/<ip_name>/`; without
  `FILE` it asks for the path), encrypts every HDL file there
  as a whole, and moves the results to the shared place
  `src/hdl/enc/<lang>/<category>/<name>/` of the main
  checkout (also from a linked worktree; not tracked; no IP
  project is needed, and none is written). A design file
  becomes `u_<name>_<NNN>.<ext>` there: `<ext>` is its
  extension in lower case, `<NNN>` its position (001 to 999)
  among all design files below the IP directory of its
  language, sorted by path in byte order (`LC_ALL=C`), so a
  number shifts when a design file is added, removed, or
  renamed: check every file list that names such a file
  after a run. A header keeps its name and its path below the
  IP directory. The numbers hide the names from a directory
  listing only: the module in each file keeps its name (the
  name of its source file), and Vivado shows it; a file list
  of the IP project gives the order; the size of a result
  follows the size of its source. `<name>` is `NAME` (from
  the make command line only), else the name of the IP
  directory; it is a letter, then letters, digits, `_`, and
  no reserved name of the tree in any letter case, and an IP
  directory whose name does not fit is refused with a request
  for `NAME=`. A run on a part of the IP replaces only its own
  results, stops when the same number lies there with the
  other design extension, and warns when the destination
  holds more numbered results than the IP has design files,
  or a result numbered above that count; a run on the whole
  IP directory also removes the numbered results that it did
  not write, and stops before any change when one of them is
  not a protected envelope. A run is complete by itself; it
  writes nothing into a project. Results of the earlier
  version of the target in a project's `src/hdl/enc/<lang>/`
  are not moved: remove them by hand. Its work directory is
  `src/hdl/<kind>/enc_work.<random>/`.
  A run on the whole IP directory also writes
  `u_<name>_top.conf` there: the top module (`TOP`, else the
  choice of the tool), its parameters (`open`: a wrapper
  passes it on; `fixed`: a wrapper leaves its default), and
  its ports, as plain text in that untracked shared place.
  Vivado elaborates the plain copies of the work directory for
  it, with the other language directory of the IP, the shared
  code, and the encrypted IPs named in `DEPS` read in place;
  `common/scripts/enc_top.sh` is the only reader of the file.
  The Vivado log of that elaboration
  (`local/logs/vivado/top_info_*.log`), its `.jou`, and the
  temporary directory of Vivado of the run name modules and
  files, also of the shared code below `src/hdl/private/`,
  for every kind: they stay local and are not opened by
  anyone who must not read that code.
  When the tool writes no file, the results are moved all the
  same with a `[WARNING]`; a file there that the reader refuses
  stops such a run before any change. Ports whose widths a
  `fixed` parameter changes can be written by hand as
  expressions of it; the next run keeps the edit when it
  checks out (`README.md`, HDL Encryption, Top Information).
  It refuses a source that holds a protect pragma (the tool
  can take one as a directive) or a NUL byte. It also
  checks that each result is one protected envelope from its
  first to its last line with the pragma lines of its key
  file (one key, the rights), moves nothing unless every
  file of the run passed, and replaces or removes a file in
  the destination only when that file is itself such an
  envelope. The key is the public key of the running Vivado;
  the rights are synthesis, implementation, bitstream
  generation, and simulation with xsim, not a view of the
  configuration, probing (debug probes in hardware), netlist
  export, or modification (`common/tcl/encrypt_hdl.tcl`). In
  xsim an encrypted module shows no scope and no signal, but
  a testbench whose author knows the names reads a signal
  inside it through a hierarchical reference. The
  encryption hides the source text from people and from
  other tools; everyone with a Vivado installation that
  knows the key can use the files in a design. Shared code
  (`src/hdl/private/v_src/common/` and
  `src/hdl/<kind>/<lang>/<category>/common/`) is refused: its
  encryption for an IP is NOT IMPLEMENTED. Limits: two IPs
  that get the same `<name>` in one language and category,
  and the same IP run from two working trees, write to the
  same place (the last run wins; a run on a part warns only
  when more numbered results lie there than the IP has
  design files, or one numbered above that count); two runs
  on one destination are not serialized, so run one at a
  time per destination in the whole workspace; the names of
  headers and of their directories stay visible; the tools
  that would use the results (`make lint`, `make sim`,
  `make package`) do not read `src/hdl/enc/` yet (NOT
  IMPLEMENTED). The details and limits are in `README.md`,
  HDL Encryption.

## Shared RTL Sources

Code shared by several IPs has the reserved name `common`:

    src/hdl/private/v_src/common/include/rtl_defs.svh  # macros
    src/hdl/private/v_src/common/include/rtl_func.svh  # common functions
    src/hdl/private/v_src/common/rst_sync.sv           # reset synchronizer
    src/hdl/<kind>/v_src/<category>/common/            # modules shared in a category
    src/hdl/<kind>/v_src/<category>/common/include/    # their headers
    src/tb/common/include/sim.svh                      # simulation-only macros
    src/tb/common/sv/sim_setuphold_check.sv            # testbench setup/hold checker

- Include paths (Verilator `-I`, xvlog `-i`, Vivado
  `include_dirs`): `src/hdl/private/v_src/common/include`,
  then the shared headers of the category
  (`src/hdl/<kind>/v_src/<category>/common/include`, the kind
  and category of the IP), then the `include` of the IP
  (`src/hdl/<kind>/v_src/<category>/<ip_name>/include`; in the
  shared project the same directory as the one before, given
  once). Code of the kind `ai` gets the last two only (see the
  last bullet of this section).
- Modules shared by the IPs of one category lie in
  `src/hdl/<kind>/{v_src,vhd_src}/<category>/common/` of the
  kind of their code, one module per file as everywhere. Their
  shared project `ip_projects/<kind>/<category>/common/` (made
  with `make ip NAME=common`) holds per module the documents
  `docs/<module>/`, the testbench `src/tb/<module>/`, and the
  summaries `reports/lint/<module>.md` (not tracked) and
  `reports/sim/<module>.md`; its Makefile names the files of
  each module (`HDL_FILES_<module>`, `SIM_TOP_<module>`,
  `SIM_FILES_<module>`, `SIM_CPP_FILES_<module>`), and
  `make lint HDL_TOP=<module>` and `make sim HDL_TOP=<module>`
  take one module (`README.md`, IP Lint and IP Simulation).
  An IP that uses such a module adds its file to its own
  `HDL_FILES`.
- Add `rst_sync.sv` to the file list of designs that use it.
- Design files never include `sim.svh`. Simulation flows
  compile it first; it defines `RTL_SIM` and the delay hooks.
- A released IP that is uploaded (release list) contains no
  raw HDL: shared headers and modules used by an IP are
  encrypted with its RTL at packaging. A local release of an
  `import` or `ai` IP holds its sources as they are and
  nothing of the shared code (`IP_RULES.md`).
- Add shared macros only to `rtl_defs.svh` and shared
  functions only to `rtl_func.svh`.
- `make lint` and `make sim` (IP projects) add these include
  paths, each only where it exists; `make sim` adds
  `src/tb/common/include` and the project's `src/tb` (in the
  shared project its `src/tb/<module>`) and
  compiles `sim.svh` first where it exists. `make package`
  takes the headers directly in the IP's own `include/` and
  refuses files of `private/`; the headers of the category's
  `common/include/` are not packaged (NOT IMPLEMENTED). Planned, not implemented yet:
  include-path setup in the Vivado project flow. Until then,
  pass the include paths manually there.
- System projects (`projects/`) are block designs. Their own
  simple modules (`instance/`) are tracked in the workspace
  repository; they use IP only as packaged IP from
  `ip/hanaesori/` and never copy IP or shared sources. Such
  modules do not include `rtl_defs.svh` or `rtl_func.svh` and
  use no delay hooks. Rules that need the shared code do not
  apply: use `$clog2` (guard n = 1) instead of `clog2_w`, and
  take reset synchronization from the block design (for
  example Processor System Reset) instead of `rst_sync`. The
  other rules apply.
- Design code of the kind `ai` (`src/hdl/ai/`, its
  `<category>/common/` included) is self-contained in the same
  way: it is always uploaded, so it must build from the
  repository alone, and `src/hdl/private/` is not in the
  repository. It does not include `rtl_defs.svh` or
  `rtl_func.svh` and uses no delay hooks; it uses `$clog2`
  (guard n = 1) instead of `clog2_w`; its file lists name no
  file of `src/hdl/private/` (no `rst_sync.sv`: reset
  synchronization in `ai` code is its own or comes from the
  block design). It may include the headers
  of `ai/` (the IP's own `include/` and that of its category's
  `common/`). Never copy text of `src/hdl/private/`
  (`rtl_defs.svh`, `rtl_func.svh`, `rst_sync.sv` included) into
  `ai/`; write what is needed anew from the rules of this file.
  The File Layout below, the delay hooks, and the
  `clog2_w` rule apply to it with these exceptions. In an IP
  project whose `HDL_KIND` is `ai` (the shared project
  included), `make lint` and `make sim` leave out
  `src/hdl/private/v_src/common/include`, so an `ai` module that
  includes `rtl_defs.svh` or `rtl_func.svh` fails on this server
  as it would in a clone. Whatever the make variables say,
  `run_lint.sh` and `run_sim.sh` refuse, in a project whose
  `HDL_KIND` is `ai` or that lies below `ip_projects/ai/`, an
  `HDL_FILES` (or `HDL_FILES_<module>`) entry and an include
  directory in `src/hdl/private/` (in a linked worktree that
  of the worktree and that of the main checkout; limits:
  `README.md`, IP Lint). Nothing else is checked: an `ai`
  project can still name other places that are never uploaded
  (the `common` of `import`, an imported IP that is not in the
  import list, a project's `src/hdl/enc/`, the shared place
  `src/hdl/enc/`); such code builds
  here and fails in a clone. No check reads the code, so an
  `include` whose text names a path into `src/hdl/private/` is
  not detected either, and neither is a symbolic link inside
  an accepted directory (an include directory, the project's
  `src/tb`, or the project directory) that points into
  `src/hdl/private/`: the tools follow it, and `make git-commit`
  would commit such a link with its target path.

## File Layout

- One module per file; the file name is the module name.
- File order (design code of the kind `ai` and the modules of
  `instance/` leave out the `rtl_defs.svh` and `rtl_func.svh`
  lines, see Shared RTL Sources):

  ```systemverilog
  // header block (see Header)
  `timescale 1ns/1ps
  `include "rtl_defs.svh"
  `default_nettype none

  module <name> #( ... ) ( ... );
      ...
  `include "rtl_func.svh"        // only if used
  `include "<name>_func.svh"     // only if the module has functions
  endmodule

  `default_nettype wire
  ```

- No `` `define `` in design files except include guards in
  headers. Shared macros belong in `rtl_defs.svh`.

## Header

Every design file starts with this block. No description
field: the module, its ports, and `docs/` describe it.

    //////////////////////////////////////////////////////////////////////////////
    // Module       : dev_phy
    // Engineer     : <engineer>
    // Create Date  : 2026-01-15
    // Revision     : 1.00
    // Clock/Reset  : clk / rstn (asynchronous, active low)
    // Dependencies :
    //   dev_phy
    //////////////////////////////////////////////////////////////////////////////

- `Engineer`: `make rtl-header MODULE=<name> FILE=<path>
  [CLOCK="..."]` prints the header block to stdout. Its
  `Engineer` field is the `RTL_ENGINEER` value from
  `local/env.sh` (set with `make env-init`) when the real
  path of FILE's directory (symlinks resolved) is under the
  workspace `src/hdl/private/` (never tracked), and
  `<engineer>` for every other path in the repository:
  `src/hdl/import/`, `src/hdl/ai/`, testbenches, and the
  modules of system projects. Paths outside the workspace
  and a FILE that is itself a symbolic link are refused. In
  tracked HDL the line is `// Engineer     : <engineer>` (a
  line comment; VHDL: `-- Engineer     : <engineer>`).
- `make git-commit` refuses tracked HDL (Verilog,
  SystemVerilog, and VHDL files) in which any line,
  comment or code, whose first word is `Engineer` followed by
  an ASCII colon does not hold exactly `<engineer>`. Other
  forms (such as `Engineer - name`, a comment after code, or
  a non-ASCII colon) are not detected, other text is not
  checked, and a direct `git commit` is checked only by the
  pre-commit hook (hooks active; not for `--no-verify` and
  the other forms named under Source Tree). Ask the
  user when `RTL_ENGINEER` is not set. Never write a personal
  name into workspace documents.
- `Create Date`: YYYY-MM-DD, the date the file was first
  created.
- `Revision`: 1.00 until the first release. After a release,
  add one line per revision below it:
  `//              1.01 YYYY-MM-DD <change>`.
- `Clock/Reset`: clock and reset ports and the reset type.
- `Dependencies`: tree of this module and its submodules
  (instance module names, two spaces per level):

      //   top_ip
      //     bus_slv
      //     rst_sync
      //     dev_ctrl
      //       dev_phy

## Module Structure

Order inside a module:

1. Parameters, grouped with a comment per group and the unit
   of each value. Timing parameters of the top module are
   given in ns as `real` with a `T_` prefix and converted to
   clock cycles (`CYC_` localparams). Submodules take these
   cycle counts as `CYC_` parameters from their parent.
2. ANSI ports, grouped in this order with a comment per group:
   Global Signal (clock, reset), bus interfaces (AXI), native
   interfaces, external interfaces.
3. Elaboration checks of parameters (see Types and
   Statements), right after the ports.
4. Localparams and types.
5. Internal signals.
6. Logic (`assign`, `always_ff`, `always_comb`) and
   instances, grouped by function: an instance may sit next to
   the logic that drives or uses it.
7. Function header includes, just before `endmodule`.

```systemverilog
module dev_phy #(
    // Device IF
    parameter int unsigned  DW          = 16,   // data width, bits
    // Device Timing, clock cycles
    parameter int unsigned  CYC_HOLD    = 4
) (
    // Global Signal
    input  wire logic           clk,
    input  wire logic           rstn,
    // Native IF
    input  wire logic           req_i,
    output logic                busy_o,
    // External Device
    output logic                M_DEV_WRn_o,
    output logic    [DW-1:0]    M_DEV_D_o,
    input  wire logic [DW-1:0]  M_DEV_D_i,
    output logic                M_DEV_D_t
);
```

## Naming

| Item | Rule | Example |
|---|---|---|
| Input / output port | `_i` / `_o` suffix | `req_i`, `busy_o` |
| Tri-state control | `_t` suffix (see Tri-State) | `M_DEV_D_t` |
| Active-low signal | `n` after the name, before the suffix | `rstn`, `M_DEV_CSn_o` |
| External master interface | `M_` prefix | `M_DEV_RDn_o` |
| AXI interface | Xilinx names, no suffix: `s_axi4_*`, `m_axi4_*` | `s_axi4_awvalid` |
| Clock / reset | `clk`, `rstn`; AXI `s_axi4_aclk`, `s_axi4_aresetn` | |
| Register (state) | `reg_` | `reg_state` |
| Synchronizer / delay flop | `ff_` | `ff_busy` |
| Rising / falling edge pulse | `pe_` / `ne_` | `ne_busy` |
| Counter / index | `cnt_` / `idx_` | `cnt_cyc`, `idx_sel` |
| Next-state value (`always_comb`) | `nxt_` | `nxt_done` |
| Instance | `u_` | `u_dev_phy` |
| Parameter, localparam | upper case | `NUM_CH`, `CYC_HOLD` |
| Type (`typedef`) | `_t` suffix | `state_t` |

- AXI ports keep the Xilinx names because Vivado infers the
  AXI interface from them.
- `_t` on a signal or port means tri-state control only; on a
  `typedef` name it means a type. Never name a signal like a
  type or a type like a tri-state port.

## Types and Statements

- `logic` for all signals; input ports `input wire logic`.
- Typed parameters: `int unsigned`, `real`, `logic [N-1:0]`.
- `always_ff` for flip-flops, `always_comb` for combinational
  logic. No `always @*`, no latches.
- FSMs: `typedef enum logic [N-1:0] { ... } state_t;`.
- Sized counters and constants; widths from `$clog2` or
  `clog2_w`.
- Multi-dimensional ports are allowed in `.sv` files and must
  be packed (`output logic [N-1:0][M-1:0][W-1:0] data_o`): a
  Verilog-2001 file cannot connect an unpacked array port
  (Vivado Synth 8-9210). The Vivado-only wrapper (`.v`) splits
  a packed port into one port per element, `<port>_<i>_<j>`
  (planned: wrapper generator).
- Parameters that a design does not support changing (for
  example a fixed device channel count) are checked at
  elaboration: `$error` plus an instance of a module that does
  not exist, so every tool stops. Vivado lets `-generic`
  override a `localparam` in a parameter port list.

## Reset

- Low-speed peripheral logic (for example EMIF, SPI, I2C):
  asynchronous active-low reset. Release it synchronously
  with `rst_sync` (asynchronous assert, `STAGES`-flop
  synchronous deassert) in the module that owns the clock.

  ```systemverilog
  always_ff @(posedge clk or negedge rstn)
      if (!rstn) reg_x <= `D_FF '0;
      else       reg_x <= `D_FF nxt_x;
  ```

- High-speed interfaces (for example AXI): synchronous reset.
  `s_axi4_aresetn` is used as a synchronous reset in the
  `s_axi4_aclk` domain.

  ```systemverilog
  always_ff @(posedge s_axi4_aclk)
      if (!s_axi4_aresetn) reg_x <= `D_FF '0;
      else                 reg_x <= `D_FF nxt_x;
  ```

## Tri-State

- A bidirectional signal uses three ports: `<name>_i`
  (input), `<name>_o` (output), `<name>_t` (tri-state control).
- `<name>_t = 1`: output disabled (high-Z, input direction).
  `<name>_t = 0`: output driven. This is the polarity of the
  Xilinx IOBUF `T` pin.
- `<name>_t` has the width of `<name>_o`, or one bit when the
  whole bus changes direction together.
- IP modules do not instantiate IOBUFs or use `inout`. The
  top-level or board design connects the `_i`/`_o`/`_t`
  ports to an IOBUF.
- The `_i`/`_o`/`_t` names match the Xilinx IP convention and
  the Vivado tri-state interface (TRI_I/TRI_O/TRI_T).

## Common Headers

| File | Contents | Where to include |
|---|---|---|
| `rtl_defs.svh` | Macros: data widths, `MAX`/`MIN`, target selection, delay hooks | Top of every design file, after `` `timescale `` |
| `rtl_func.svh` | Common functions (`clog2_w`) | Inside the module, just before `endmodule` |

### Macros (`rtl_defs.svh`)

| Macro | Value |
|---|---|
| `` `BYTE_W `` / `` `HWORD_W `` / `` `WORD_W `` / `` `DWORD_W `` | 8 / 16 / 32 / 64 bits (ARM/AXI terminology) |
| `` `MAX(a, b) `` / `` `MIN(a, b) `` | Larger / smaller value |
| `` `D_COMB `` / `` `D_FF `` | Delay hooks; empty unless `sim.svh` defines them |

- Parenthesize every macro argument and the whole result.
- `MAX`/`MIN` evaluate an argument twice: pass constants or
  side-effect-free expressions only. Both arguments must have
  the same signedness; a mixed comparison is unsigned, so
  `` `MAX(-1, 8'd0) `` returns 32'hFFFF_FFFF.

### Delay Hooks

- `` assign `D_COMB y = a & b; `` for combinational outputs and
  `` q <= `D_FF d; `` for flip-flops. `always_comb` cannot
  contain delays.
- Use `` `D_COMB `` only on an `assign` that contains logic
  (an operator, a mux, a comparison). A pure alias or port
  pass-through (`assign x_o = reg_x;`) has no delay hook;
  otherwise signals that leave a flop at the same time arrive
  at different times.
- Use `` `D_FF `` only on a whole vector or packed array, or on
  an element with a constant or genvar index. Compute
  loop-indexed updates in `always_comb` into a `nxt_` signal
  and assign it once:

  ```systemverilog
  always_comb begin
      nxt_done = reg_done;
      for (int i = 0; i < N; i++)
          if (ne_busy[i]) nxt_done[i] = 1'b1;
  end
  always_ff @(posedge clk or negedge rstn)
      if (!rstn) reg_done <= `D_FF '0;
      else       reg_done <= `D_FF nxt_done;
  ```

  Verilator 5.053 drops delayed nonblocking assignments to
  elements indexed by a loop variable and to whole unpacked
  arrays; xsim handles them. Keep multi-dimensional storage
  packed (`logic [N-1:0][M-1:0][W-1:0]`).
- `sim.svh` defaults (ns): `D_FF` 0.1, `D_COMB` 0.05. Setup
  and hold limits for `sim_setuphold_check`: `SIM_T_SETUP`
  0.2, `SIM_T_HOLD` 0.05. They stay far below one 200 MHz
  clock period (5 ns).

### Target Selection

| Macro | Use |
|---|---|
| `TARGET_XILINX` | Default. RAM is implemented with Xilinx BRAM. |
| `TARGET_FAB` | `+define+TARGET_FAB`. RAM is replaced by the fab RAM library models in simulation (planned: no RAM wrapper or fab model exists yet). |

- Select the target only on the tool command line
  (`+define+`, `-d`, `-verilog_define`), never with
  `` `define `` in source. `rtl_defs.svh` then defines exactly
  one of them; defining both stops compilation.
- Select RAM implementations with
  `` `ifdef TARGET_FAB ... `else ... `endif ``.
- Xilinx BRAM is synchronous only. An asynchronous-read RAM
  for `TARGET_XILINX` uses a dual-port BRAM whose read clock is
  the inverted write clock, or a clock of another phase. This
  creates half-cycle (or phase-offset) timing paths: the read
  address must be stable before the read edge, and the paths
  must be covered by the timing constraints.
- Small asynchronous-read memories can also use distributed
  (LUT) RAM, `(* ram_style = "distributed" *)`, which reads
  asynchronously without a second clock edge.

## Functions

- Do not declare functions in the middle of a module body.
- Common functions:
  `src/hdl/private/v_src/common/include/rtl_func.svh`.
- Module-specific functions:
  `src/hdl/<kind>/v_src/<category>/<ip_name>/include/<module>_func.svh`.
- Include function headers inside the module, just before
  `endmodule`. Functions may still be called earlier, also in
  ANSI port widths:

  ```systemverilog
  module foo #(parameter int unsigned N = 8) (
      output logic [clog2_w(N)-1:0] idx_o
  );
      ...
  `include "rtl_func.svh"
  `include "foo_func.svh"
  endmodule
  ```

  Verified with Verilator 5.053, xsim 2023.1, and Vivado 2023.1
  (RTL elaboration and out-of-context synthesis). Vivado
  2019.1, 2025.2, and the IP packager are not tested yet.
- Function headers have no include guard: each module that
  includes them needs its own copy.
- Declare functions `automatic`, with explicit argument and
  return types.
- Use `clog2_w(n)` for index widths: it equals `$clog2(n)` but
  is at least 1, so `n = 1` does not create a `[-1:0]` range.
  Use `$clog2` only where 0 is a valid result.
