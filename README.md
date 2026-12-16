# RTL Workspace

FPGA and RTL development workspace. See `common/rules/` for
the development rules and TREE.md for the directory structure.

## Project Generator

```bash
make ip NAME=<ip_name> CATEGORY=<category> [KIND=<kind>] [PART=<fpga_part>]
                                              # ip_projects/<kind>/<category>/<ip_name>/
make ip NAME=<ip_name> CATEGORY=<category> ENC="<category>/<name> ..."
                                              # private IP: its encrypted results
make ip NAME=<ip_name> CATEGORY=<category> [KIND=<kind>] STEP=wrapper
                                              # again: the top wrapper only
make ip NAME=common CATEGORY=<category> [KIND=<kind>]
                                              # shared project of a category
make project NAME=<name> BOARD=<board> [LOCAL=1]
                                              # projects/<name>/
make ip-private NAME=<ip_name>                # Move an ai or import IP to private
make test-generator                           # Generator regression test
make test-ip-private                          # IP move regression test
```

- Projects are created from `common/templates/ip_project/`
  and `common/templates/project/`. Existing projects are
  never overwritten: `make ip` continues the project of an
  IP (see below), and every other existing project stops
  the run.
- `make ip` creates the IP project
  `ip_projects/<kind>/<category>/<ip_name>/` and the source
  directories of the IP in the workspace:
  `src/hdl/<kind>/v_src/<category>/<ip_name>/include/`,
  `src/hdl/<kind>/vhd_src/<category>/<ip_name>/`,
  `src/fw/<kind>/<category>/<ip_name>/common/`, and
  `src/fw/<kind>/<category>/<ip_name>/standalone/`. `CATEGORY` is required and
  is one of the names in `common/scripts/hdl_categories.conf`;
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
  `NAME=common` (exactly, in lower case) creates the shared
  project of the kind and category,
  `ip_projects/<kind>/<category>/common/`, for the modules that
  several IPs of that category share (see Source Tree): one per
  kind and category, refused when it exists, checked against
  that place only (it never blocks another IP name, and no
  other IP blocks it). It is made from the IP template without
  `package/` and with the `Makefile` and `README.md` of
  `common/templates/ip_project_common/`, and creates
  `src/hdl/<kind>/v_src/<category>/common/include/` and
  `src/hdl/<kind>/vhd_src/<category>/common/`, no `src/fw/`
  directory; `make ip` says that it is the shared project. With
  `KIND=import` it warns, as for every name the import list
  cannot hold, that nothing of it is uploaded.
  `make project` also creates `src/app/<name>/`; with
  `LOCAL=1` the project stays local (Source Tree, Local
  system projects). `PART` of `make ip` is a part name of
  letters, digits, and `-` (for example
  `xck26-sfvc784-2LV-c`). An existing
  source directory is left untouched. `common` in another
  letter case and `rtl_common` are not allowed as an IP
  name, and no name
  whose project the `.gitignore` would ignore as a whole
  (for example `obj_dir`; checked in a git workspace; the
  default deny of imported IPs, lifted by the import list,
  does not count). A
  failed run removes what it created and, with `LOCAL=1`,
  puts the local list and the `.gitignore` back as they
  were; a source directory that got other content meanwhile
  stays and is named in a warning. `make ip` refuses
  `LOCAL`: an IP stays local by its kind.
- In a linked worktree of the repository (`git worktree add`),
  `make ip` with `KIND=private` (also `NAME=common`) creates
  the HDL directories
  `src/hdl/private/v_src/<category>/<ip_name>/include/` and
  `src/hdl/private/vhd_src/<category>/<ip_name>/` in the main
  checkout, the working tree that holds the private code (see
  Source Tree, Private code in a linked worktree), and names
  them with their absolute paths; the IP project and the
  drivers are created in the worktree, and nothing below the
  worktree's own `src/hdl/private/`. An existing source
  directory there is left untouched, as in the main checkout
  (the sources may have been put there first). When the main
  checkout cannot be told, or when a directory of the path
  below its root to an HDL directory that is to be created
  (`src`, `src/hdl`, `src/hdl/private`, the language
  directory, the category) is a symbolic link, nothing is
  created. The IP name is checked for uniqueness against the
  IP projects of the worktree only, not against the source
  directories of the main checkout.
- `make ip` on the existing project of an IP, with its own
  `KIND` and `CATEGORY`, goes on instead of stopping: it
  creates the source directories that are missing and the top
  wrapper (below), and changes no other existing file; a file
  of the template that was removed from the project is not
  brought back. A `PART` or an `ENC` that differs from the
  project stops the run before any change (given again and
  equal, it is accepted; `make ip` changes no setting of a
  project). When `vivado/config.tcl` of the project holds no
  one line `set FPGA_PART <part>`, a run without `PART` goes on
  and shows the part as unknown, and a run with `PART` stops
  before any change. Another `KIND` or `CATEGORY` stops it as
  before (an IP name is used once), and the output says which ones
  continue the project. An existing shared project
  (`NAME=common`) and an existing system project stop the run
  as before.
- `make ip` generates the top wrapper `<ip_name>_wrapper.v` of
  an IP (`common/scripts/ip_wrapper.sh`, which has
  `common/scripts/make_wrapper.sh` make the text), the plain
  Verilog-2001 top of its package
  (`common/rules/DESIGN_RULES.md`, Source Tree): a first line
  that marks it as generated, the header of
  `common/scripts/rtl_header.sh` with `<engineer>`,
  the open parameters of the IP's top with their defaults
  (`parameter integer`, `parameter real`, `parameter [W-1:0]`,
  `parameter signed [W-1:0]` for a signed literal, a string
  untyped), every port of the top in the order of the
  top information (a packed array port is split into one port
  per element, `<port>_<i>`, `<port>_<i>_<j>`, connected by a
  concatenation in which element 0 is the least significant
  part), and the instance `u_<top>`; no logic. A fixed
  parameter is not passed on (the top keeps its default) and is
  named in a comment. The text is made new at every run: a
  hand edit is lost; an equal text leaves the file as it is,
  and a changed one keeps its Create Date. A file of that name
  whose first line is not the mark is never replaced: the run
  stops before any change and names it, and the file is checked
  again just before the write (a file put there in the moment
  between that check and the rename is replaced). A symbolic
  link on the way from the workspace root to the directory of
  the wrapper (for `KIND=private` the project's
  `src/hdl/enc/v_src/`, for `ai` and `import` the IP's
  `v_src/` directory) stops the run before any change too, and
  the real path of that directory is checked again before the
  temporary file of the text is made there and before it is
  renamed to the wrapper; the temporary file is removed on
  every exit, also when the run is interrupted. The top
  information comes from:
  - `KIND=private`: the encrypted results of the IP below the
    shared `src/hdl/enc/{v_src,vhd_src}/<category>/<name>/` of
    the main checkout, also from a linked worktree (HDL
    Encryption). `ENC_IPS := <category>/<name> ...` in the
    project `Makefile` names their directories, the first one
    with the top information `u_<name>_top.conf`;
    `make ip ENC="<category>/<name> ..."` writes it at creation
    (default `<category>/<ip_name>`). `ENC` comes from the
    command line only, like `KIND`; each entry is a category of
    the list and a name that `make encryption` takes as `NAME`
    (`common/scripts/enc_names.sh` holds that rule for both
    targets); it is refused for `ai`, `import`, and the shared
    project. For an IP name that `make encryption` does not take
    (a reserved name of the tree in any letter case, a letter
    outside A-Z and a-z) there is no default: a new project
    without `ENC` is refused before any change, and so is an
    existing one without the line. `ENC_IPS` is uploaded with
    the project: name no IP whose name must stay off GitHub.
    `make ip` never changes `ENC_IPS` (edit it in the
    `Makefile`); a project without the line (made by an earlier
    `make ip`, or by `make ip-private`) takes the default. The
    wrapper is made when every directory of `ENC_IPS` holds a
    result `u_<name>_<NNN>.<ext>` (an extension of its language
    directory; encrypted headers alone do not count) and the
    first one a `u_<name>_top.conf` that
    `common/scripts/enc_top.sh` accepts; it goes to the
    project's `src/hdl/enc/v_src/` (not tracked). `make ip`
    reads only the names of the results and that file, runs no
    encryption, and writes nothing below the workspace
    `src/hdl/enc/` or `src/hdl/private/` for the wrapper (it
    creates the HDL directories of a private IP there when they
    are missing, as before).
  - `KIND=ai` and `KIND=import`: the design files of the IP in
    place, `src/hdl/<kind>/v_src/<category>/<ip_name>/` (else
    `vhd_src/`), read by `common/tcl/hdl_top_info.tcl` with
    Vivado (`run_vivado.sh`; about one to three minutes per
    run). The other language directory and the category's
    `common/` of the same kind are further sources, the IP's and
    the category's `include/` the include directories; the top
    is `HDL_TOP` of the project `Makefile` (one plain line
    `HDL_TOP := <module>`, default `<ip_name>`); when `HDL_TOP`
    is the wrapper itself (`HDL_TOP := <ip_name>_wrapper`, the
    top of the package), the top is the one that the generated
    wrapper names in its Dependencies lines, and without a
    wrapper the tool finds it. The advice of the tool is worded
    for these settings (for example: remove the generated
    wrapper, which names the top, instead of setting
    `HDL_TOP`). When there is no wrapper and the tool finds
    several top candidates or none, set
    `HDL_TOP := <module>` for one run of `make ip` (the wrapper
    then names the top), then `HDL_TOP := <ip_name>_wrapper`
    again. The wrapper file is never one of the files
    read. The files of the run lie in a temporary directory
    outside every `src/hdl`, removed at the end (it is made
    below `TMPDIR`, default `/tmp`: a `TMPDIR` inside a working
    tree puts it there, and a killed run can leave it); Vivado
    runs there (also its temporary files), so nothing of it
    stays at the workspace root; the Vivado log is
    `local/logs/vivado/wrapper_<ip_name>_<time>_<pid>.log`
    (`RTL_VIVADO_LOG_DIR`, a relative value relative to the
    workspace root, the directory in which make runs), named
    when the run fails. The
    wrapper goes to `src/hdl/<kind>/v_src/<category>/<ip_name>/`
    and is tracked there like the other files of an `ai` IP.
    With `ENABLE_VIVADO=0` the run says that it needs Vivado.
    Not detected, as for lint and simulation (IP Lint): an
    `` `include `` that names a path into `src/hdl/private/`
    (or an absolute path) and a hard link to a file there;
    values of such a header could reach the tracked wrapper.

  When no result or design file is there yet, the run says
  where the sources go and which commands come next
  (`make encryption` for each entry of `ENC_IPS`, then
  `make ip ... STEP=wrapper`). When something else is simply
  not there yet (a directory of `ENC_IPS` without results, no
  `u_<name>_top.conf`, Vivado disabled), a `[WARNING]` or
  `[INFO]` line says why. In these cases no wrapper is made, a
  wrapper made before stays as it is, and the run ends with
  exit status 0. When the wrapper step fails on what is there
  (a refused `u_<name>_top.conf`, one in both language
  directories, a symbolic link on the way to the sources or a
  numbered result that is one, a directory of the wrapper that
  became a symbolic link during the run or cannot be written,
  an `HDL_TOP` line that is not plain, a generated wrapper whose
  top cannot be read, a design file name that the tool cannot
  take, a failed tool run or one that wrote no file, a name
  that the wrapper would declare twice, a top of the wrapper's
  name, an IP name with a letter outside A-Z and a-z, which
  cannot name the module `<ip_name>_wrapper` (checked before
  the tool run of an `ai` or `import` IP and before the text
  of a private one), a bound that names a parameter
  of type real or string or a vector with x or z digits, a
  packed array port of more than 4096 elements, a header
  without `<engineer>`), an
  `[ERROR]` line says why, no wrapper is made, a
  wrapper made before stays as it is, the rest of the run is
  done (the project and its directories stay), and the run
  ends with exit status 1 (through `make`, 2) after a last
  `[ERROR]` line that says that the project was created or
  continued and which command makes the wrapper.
- `STEP` (command line only, like `KIND`): without it `make ip`
  runs up to the wrapper and prints that the build step
  (packaging and release) is NOT IMPLEMENTED; `STEP=wrapper`
  ends after the wrapper without that line; `STEP=build` and
  every other value are refused before any change. Limits: the
  origin check of `ENC` and `STEP` has the limit of `KIND`
  (`MAKEFLAGS`, `MAKEFILES`); the top information of an `ai` or
  `import` IP takes no sources of another place (the run says
  so when the top needs them), and a parameter that changes the
  element counts of a port stays fixed. The wrapper of an
  `import` IP lies in its IP directory: `make encryption` of
  that directory leaves it out (HDL Encryption).
- `make ip-private NAME=<ip_name>`
  (`common/scripts/ip_private.sh`) moves one IP of the kind
  `ai` or `import` to the kind `private`, one way: nothing
  moves code out of `private/`. Run it in the working tree
  that holds the IP. `NAME` comes from the `make` command line
  only (with the limit of `make ip`); the target takes no other
  variable. Steps, in this order, each only when its source
  exists, each directory with one rename (`mv`, never a copy):
  1. `src/hdl/<kind>/v_src/<category>/<ip_name>/` to
     `src/hdl/private/v_src/<category>/<ip_name>/`, and
  2. `src/hdl/<kind>/vhd_src/<category>/<ip_name>/` to
     `src/hdl/private/vhd_src/<category>/<ip_name>/`, both in
     the main checkout when the target runs in a linked
     worktree;
  3. `ip_projects/<kind>/<category>/<ip_name>/` to
     `ip_projects/private/<category>/<ip_name>/`;
  4. `src/fw/<kind>/<category>/<ip_name>/` to
     `src/fw/private/<category>/<ip_name>/`;
  5. in the moved project `Makefile`, `HDL_KIND := <kind>`
     becomes `HDL_KIND := private`, and each text
     `hdl/<kind>/<lang>/<category>/<ip_name>/` (with the
     trailing slash) becomes
     `hdl/private/<lang>/<category>/<ip_name>/`; nothing else
     in that file changes. The new text goes to a temporary
     file in the project directory (with the mode of the
     `Makefile`), which is renamed over the `Makefile`, so a
     failed write leaves the `Makefile` unchanged.

  Missing parent directories of a destination are created.
  The generated top wrapper of the IP (`<ip_name>_wrapper.v`,
  see above) moves with step 1; below `src/hdl/private/`
  `make encryption` leaves it out with a `[WARNING]` (HDL
  Encryption), and `make ip` generates the wrapper of the
  private IP in the project's `src/hdl/enc/v_src/`, so the user
  removes the moved one.
  The target reads no content of a file below any `src/hdl`
  and prints names, counts, and paths only; it does not touch
  the git index (`make git-commit` records the deletions and
  additions). Refused before anything changes: a
  name that `make ip` refuses, `common` (the shared project of
  a category is a place, not one IP; moving one shared module
  to `private` is not built) and `rtl_common`; an IP that is
  private already, that has no project below
  `ip_projects/ai/` or `ip_projects/import/`, or whose name is
  at more than one place, at the former flat place, below a
  first level that is not a kind, or below a category outside
  the list; a name that is not written on disk exactly as
  given (a file system that ignores letter case); HDL or
  drivers of the same name at another place below
  `src/hdl/{ai,import}/` or `src/fw/{ai,import}/`; a
  category, import, or release list that is refused;
  `private_root.sh` refusing; a project `Makefile` that is
  missing, not a regular file, not readable and writable,
  holds a NUL or a CR byte (`make ip` writes LF line ends), or
  does not define `HDL_KIND` exactly once in the form
  `make ip` writes; any of the four destinations
  that exists (anything of that name, also an empty directory
  or a link, also when its source does not exist; in a linked
  worktree also the worktree's own
  `src/hdl/private/{v_src,vhd_src}/<category>/<ip_name>`), so
  nothing below `private/` is merged into, overwritten, or
  deleted; a symbolic link inside a tree to move or at a
  directory of a source or destination path, and a
  destination path through something that is not a
  directory; a file with more than one hard link inside a tree
  to move; no write permission on a tree to move, its parent
  directory, or the directory its destination is created in;
  a tree and that directory on different file systems or
  mounts (the move would be a copy), a mount table that cannot
  be read or parsed, and on Linux a missing
  `/proc/self/mountinfo`; on `main` or `master` (the full
  branch name, ASCII letter case ignored), a tracked file
  below a tree to move; staged changes below the former HDL
  places (a plain `git commit` would record them at the
  uploaded place: unstage them first), and an index entry
  there with the skip-worktree or assume-unchanged flag (the
  commit of the move would leave it tracked there: clear the
  flag with `git update-index --no-skip-worktree` or
  `--no-assume-unchanged`); a clone whose shallow state git
  cannot tell. A failure after the
  first change (also an interrupt) stops at once, changes
  nothing further, moves nothing back, and prints one line per
  step with its state (done, nothing to move, failed, not
  done) and what the steps mean: a former HDL place is
  protected now; a failed step whose source and destination
  both exist, where `mv` may have stopped while copying or
  while removing the source (compare their file lists by name,
  never the content, before either is removed, and never
  remove a name that exists at one place only), or whose
  destination appeared before its `mv` ran (this run did not
  make that entry: remove neither place); for an
  imported IP that is not in the import list, its project or
  drivers, also a copy of them, lie below the kind
  `private`, and the next `make git-commit` uploads them; an
  HDL tree of the kind `ai` or of an import in the import list
  that was not moved is still at its uploaded place, and the
  next `make git-commit` records its changes there. After
  these it prints the history and release lines of a finished
  move (below) and the generated outputs of the project where
  it lies now.
  After each `mv` the tree must have kept its device and
  inode, else the run stops with "not a rename". An `mv` that
  fails when its source is gone and its destination exists
  counts as done (then that check), and the run stops.
  The HDL moves
  first and each tree in one rename, so a tree is never split
  between both places while `mv` renames.
  A move that stopped after a step was done cannot be run
  again: a new run is refused (the refusal names the
  destination that exists, or that the IP is private already).
  Finish it by hand before any commit. In every state,
  compare places by their file lists (names, never the
  content), and never remove a name that exists at one place
  only. Where a step line says that the destination appeared
  before its `mv` ran, this run did not make that entry, and
  it is not a copy of the source: remove neither place, find
  out first what made the entry (for example a second run
  for the same IP in another working tree: steps 1 and 2 of
  every working tree write the private tree of the main
  checkout), and rename the tree only after the entry was
  moved aside (`mv` onto a directory that exists puts the
  tree inside it). After the line "was not a rename" the
  tree is at the destination as a copy, or one level deeper
  inside an entry that appeared there: check both places by
  name and remove nothing until it is known which. Where the
  source and the destination of a failed step whose `mv` ran
  both exist (not after "was not a rename"), the files that
  are still at the source are the originals, and a file of
  the same name at the destination is a copy of it that may
  be cut off. This holds when no other run or program wrote
  below the destination meanwhile (run the target in one
  working tree at a time); otherwise handle the destination
  like one that appeared before its `mv` ran. When the
  source holds every name of the destination, remove the
  destination and rename the tree again. Otherwise (`mv` was
  removing the source after copying it, or moved the tree
  entry by entry) neither place may be complete: move each
  file and each empty directory that is left at the source
  to the same place below the destination (create a
  directory that is missing there), where a file replaces a
  file of the same name, and then remove the directories at
  the source that are empty and exist at the destination as
  well. Rename each remaining tree with one `mv` in the
  order of the steps, each only when nothing exists at its
  destination (check it by name first; an entry there is
  handled like one that appeared before its `mv` ran), from
  the source to the destination its step line names (the HDL
  into `src/hdl/private/` of the main checkout in a linked
  worktree), then change the lines of
  step 5 in the project `Makefile` (`HDL_KIND := private` and
  the source paths), then update the files that still name
  `hdl/<kind>/` and run `make check-hdl-tree` and `make lint`.
  After an end without the stop line or the cut-off line
  (below), check first, by name, the places of every step, the
  release directories
  `ip/hanaesori/<ver>/<ip_name>_v<major>_<minor>/` of the IP,
  whether the HDL was committed (names and counts only), and
  the generated outputs of the project where it lies now
  (`obj_dir/`, `xsim.dir/`, `vivado/build/`,
  `reports/*/*.log`: remove them without opening them):
  their lines were not printed, and once a step was done or
  a failed step left an entry at its destination, a new run
  is refused before it prints them.
  Exit statuses of `ip_private.sh`: 0 done, 1 refused
  (nothing changed), 2 stopped after a change, also when the
  move is complete but an error or an interrupt (`HUP`, `INT`,
  `PIPE`, `TERM`) after step 5 cut off its notices (the last
  line on stderr says so, after any diagnostic of the shell
  or a tool). `HUP`, `INT`, `PIPE`, `TERM`, or another signal
  that ends the shell, before the first change ends the run
  with the shell's status for it (128 plus the signal number),
  and nothing was changed. Other signals that end the shell
  (for example `ALRM`, `USR1`, `USR2`) give that status also
  after the first change, after the stop line or that cut-off
  line. The shell ignores `QUIT`: a tool that receives it
  fails, and during the move the run then stops with 2. An end
  that the shell does not catch (`SIGKILL`, a power loss, a
  signal that it neither traps nor handles) prints neither
  line. While the stop lines or that cut-off line are printed,
  `HUP`, `INT`, and `TERM` are ignored. Through `make`
  both failures give exit 2 (`make` names the status of the
  script in its `Error 1` or `Error 2` line); the last
  `[ERROR]` line tells them apart: it ends with
  `nothing was changed.` or reads
  `make ip-private stopped at step <N>: ...` or, on stderr,
  `make ip-private: the move is complete, but its notices
  were cut off ...`.
  Before the first change it prints the former HDL places,
  which hold hand-written code from now on, also before the
  commit, in every content output of git (`git diff`,
  `git status -v`, `git add -p`, `git stash show -p`, editor
  diffs, the commit that removes them and every earlier one):
  show them with names and counts only (`--stat`,
  `--name-status`, or exclude pathspecs); until that commit,
  `git restore`, `git checkout`, or an editor's discard of a
  former place puts the tracked version back at that uploaded
  place. It names the other working trees of the repository
  that hold a former HDL place ("the main checkout", "the
  working tree of branch <name>"; existence only, never by
  path): that copy is protected as well. When that tree takes
  the commit of the move, git removes there the files that
  the commit deletes, unless that tree changed them; every
  other file there (files that git does not track there,
  such as every file of an imported IP that is not in the
  import list, and files changed or added by commits made
  there) stays until it is removed by hand. Until then a
  commit made in that tree records its changes there, also
  changes staged there (the staged check reads the index of
  this tree only). A registered working tree that cannot be
  entered
  (moved, removed, or not reachable) gets a warning, by label,
  that it could not be checked. For an imported IP
  it adds that a local history kept outside the repository
  still holds the earlier versions, and for one that is not
  in the import list how many files of its project and
  drivers (generated outputs included) start to be uploaded
  with the next
  `make git-commit`: they may hold third-party code and
  licence text (the licence files move with the HDL to
  `private/`), so check them by name before that commit.
  On success it prints the steps with the number of files per
  tree and then: whether a file below the former HDL places is
  tracked or a commit of this clone touched them (all refs and
  the reflog, full history): `HDL committed before: yes`;
  `no`, whose scope is the commits reachable from the refs and
  reflogs of this clone that touched these two places (deleted
  branches whose reflog is gone, earlier places of the IP, and
  other clones are not checked); `cannot tell (shallow
  clone)`; or `not a git
  repository`; whether it was pushed it cannot tell; with
  `yes` or a shallow clone, that the committed versions stay
  in the history, also on the remote; that the HDL is no
  longer uploaded and the project and the drivers always are
  (for an imported IP that is not in the import list: from the
  next `make git-commit` on; a name in the import list stays
  there, and removing it is a separate, approved change); the
  release directories
  `ip/hanaesori/<ver>/<ip_name>_v<major>_<minor>/` of the IP
  by name (a release packaged before the move may hold the
  plain sources; whether the IP is in the release list, which
  decides whether they are uploaded, except for files that git
  tracks there already: their number, which stay uploaded
  although the name is not listed, with the untrack command
  `git rm -r --cached -- <dir>`; `make package` refuses
  the kind `private`); the protection lines again; the files
  of the moved project that still name `hdl/<kind>/` (by name;
  searched are only its `Makefile`, `README.md`, `docs/`,
  `src/tb/`, `src/drivers/`, `package/`, and `vivado/` without
  `vivado/build/`); its summaries `reports/*/*.md` by name, to
  regenerate with `make lint` and `make sim`, not to edit by
  hand; its generated
  outputs (`obj_dir/`, `xsim.dir/`, `reports/*/*.log`,
  `vivado/build/`), which were built from the former code:
  remove them without opening them; its `vivado/build/`, when
  it exists, to regenerate; and the next commands
  (`make check-hdl-tree`, `make lint`, `make git-commit`).
  Paths are relative to the workspace root; in a linked
  worktree one line names the main checkout. Limits: history
  that is already uploaded is not removed; the target neither
  removes nor finds the copies outside this working tree and
  its history: other clones and forks, pull request
  references, a local history store, releases, build outputs,
  and logs (other working trees and branches it names only
  where a former HDL place exists there); no check recognizes
  hand-written code by its content; the move is one way, and
  a failure in the middle is not rolled back; a tree and the
  directory its destination is created in are compared by
  device and, where the host has `/proc/self/mountinfo`
  (Linux), by mount, so a mount or a destination that appears
  between the checks and the rename is not seen, and on other
  hosts a second mount of the same file system (for example a
  bind mount) is not seen before the move (a warning says
  so); where rename(2) fails all the same (overlayfs
  lower-layer directories, quota trees, some FUSE file
  systems), `mv` copies, and the device and inode check finds
  that only after the copy (GNU `mv` then tries each entry
  of the tree on its own, so a failure in the middle can
  leave some names at one place only: read from its source,
  NOT TESTED), and a FUSE file system that does
  not keep inode numbers through a rename can stop a true
  rename as "not a rename"; a `Makefile` that the user can
  write only through its group or other permission bits (or
  an ACL) makes step 5 fail after the renames (the `Makefile`
  is unchanged); after `SIGKILL`, a power loss, or another
  end that the shell does not catch during step
  5 a file `.Makefile.XXXXXX` with `Makefile` text may stay in
  the project directory: remove it before the next commit;
  the programs (`git`, `mv`, `find`, and the
  others) come from the caller's `PATH`, exported shell
  functions, and `BASH_ENV`, and git configuration
  given through the environment is not refused; macOS,
  Bash 3.2, and BSD tools are NOT TESTED.
- The default IP part is `xc7z020clg484-1`. Boards are
  defined in `boards/<vendor>/<board>/config.tcl`; the
  boards, their board files and constraint files, and what
  of them is uploaded: `boards/README.md`.
- Project Makefiles only set `PROJECT_NAME` (an IP project
  also `HDL_KIND` and `HDL_CATEGORY`, written by `make ip`)
  and include `common/make/ip.mk` or `common/make/project.mk`.
  `PROJECT_NAME := common` marks the shared project of a
  category (IP Lint).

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
src/hdl/<kind>/{v_src,vhd_src}/<category>/common/    # code shared in a category
src/hdl/private/v_src/common/                        # code shared by several IPs
src/hdl/enc/{v_src,vhd_src}/<category>/<name>/       # encrypted IP, not tracked
src/fw/<kind>/<category>/<ip_name>/common/           # register definitions
src/fw/<kind>/<category>/<ip_name>/standalone/       # bare-metal driver
src/fw/<kind>/<category>/<ip_name>/pynq/             # PYNQ driver
src/fw/<kind>/<category>/<ip_name>/linux/            # Linux driver
src/app/<project_name>/                              # application sources
src/tb/common/                                       # shared simulation helpers
ip_projects/<kind>/<category>/<ip_name>/             # IP project
ip_projects/<kind>/<category>/common/                # shared project of a category
reports/<topic>/                                     # local experiments, not tracked
```

```bash
make check-hdl-tree   # List HDL files outside the tree (workspace root)
make test-hdl-tree    # Tree check regression test
make test-private-root   # private_root.sh regression test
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
  `common/scripts/hdl_categories.conf` (now `cpu`, `bus`,
  `peripheral`, `mem`; rules for the list:
  `common/rules/DESIGN_RULES.md`, Source Tree). `common` at
  the place of a category holds code shared by several IPs,
  in `private/` only. `common` at the place of an IP name
  holds the code shared by the IPs of one category, in every
  kind and with the same shape in the three trees:
  `src/hdl/<kind>/{v_src,vhd_src}/<category>/common/` (module
  files, headers in `include/`), the shared project
  `ip_projects/<kind>/<category>/common/` (per module the
  documents `docs/<module>/`, the testbench
  `src/tb/<module>/`, and the summaries
  `reports/lint/<module>.md` and `reports/sim/<module>.md`),
  and `src/fw/<kind>/<category>/common/` (defined, created by
  hand when needed). Its upload follows the kind: `ai`
  always, `private` the project and never the HDL, `import`
  never (the upload lists refuse the name `common`). The
  shared project of a `private` category so uploads the names
  of its modules (its Makefile, `reports/sim/<module>.md`,
  `docs/<module>/`, `src/tb/<module>/`), although their HDL
  stays local. An IP changes its kind only from `ai` or
  `import` to `private`, with `make ip-private` (Project
  Generator); nothing moves code out of `private/`.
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
- A project's own `src/hdl/` can hold `enc/` (not tracked)
  and, in system projects, `instance/` (modules for block
  design Add Module), each with `v_src/` and `vhd_src/`.
  `make encryption` writes nothing into a project's own
  `src/hdl/enc/`; that directory holds only a wrapper of the
  project: in an IP project of the kind `private` the top
  wrapper that `make ip` generates (Project Generator). The
  encrypted
  files of the IPs lie in the shared place
  `src/hdl/enc/<lang>/<category>/<name>/` of the main
  checkout (HDL Encryption). Rules:
  `common/rules/DESIGN_RULES.md`, Source Tree.
- Project layout: an IP project has `src/drivers/`,
  `src/hdl/`, `src/tb/`; a system project has `src/app/`,
  `src/constraints/`, `src/hdl/`, `src/tb/`.
- Encrypted `enc/` sources as block design module references
  and the `encrypt` rules: see `common/rules/DESIGN_RULES.md`,
  Source Tree (VERIFIED for Vivado 2023.1 on fixtures).
  `make encryption` puts its results into the shared place
  `src/hdl/enc/` of the main checkout, not into a project
  (HDL Encryption below).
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
  backup of it. The shared place of the encrypted files,
  `src/hdl/enc/`, is ignored as a whole as well, and the
  commit checks refuse a file there that is force-added (an
  empty `.gitkeep` excepted, as below every `src/hdl` outside
  `private/`; HDL Encryption). Released IP below
  `ip/hanaesori/` is tracked only in the release directories
  of the release list (see Upload by kind); there its files
  are tracked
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
  The commit checks (`make git-commit` and the pre-commit
  hook) are the second barrier (see Git Workflow, Rules
  enforced).
- Private code in a linked worktree: `src/hdl/private/` is
  not in the repository, so it exists in one working tree
  only, the main checkout (the main working tree of the
  repository). `common/scripts/private_root.sh` is the only
  place that tells which workspace root holds it: the root
  itself in the main checkout and in a workspace outside git,
  the main checkout in a linked worktree (`git worktree add`),
  found through the common git directory. It refuses, and
  every caller stops, when git is redirected through the
  environment (`GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`,
  `GIT_CEILING_DIRECTORIES`, `GIT_DISCOVERY_ACROSS_FILESYSTEM`,
  `GIT_INDEX_FILE`, `GIT_NAMESPACE`, `GIT_OBJECT_DIRECTORY`,
  `GIT_ALTERNATE_OBJECT_DIRECTORIES`, also when empty; the root
  `Makefile` does not pass them to its recipes, a project
  `Makefile` does), in a bare repository, for a workspace root
  that is not the top of its working tree, for a main checkout
  whose `.git` is not its own git directory (a directory, not a
  symbolic link: a separate git directory, a `.git` file, or a
  submodule is refused), for a linked worktree whose `.git` is
  not a regular file or whose git directory does not name it
  back (its `gitdir` file; a worktree moved by hand needs
  `git worktree repair`), for a main working tree that cannot
  be told or that lacks the workspace layout, and for a `.git`
  entry that git cannot read. The git directory that the
  `.git` file of a worktree names is trusted, as git trusts
  it: a worktree entry made by hand in another repository
  whose `gitdir` file names the worktree back is accepted, and
  the main working tree of that repository is used (a limit,
  not a check; making one takes write access to the
  worktree). A copy of the workspace below
  the top of another repository's working tree is refused, so
  `make ip` with `KIND=private`, `make lint`, and `make sim`
  stop there; the regression tests build their workspaces
  below `TMPDIR` (default `/tmp`), which must therefore lie
  outside every git working tree. In a linked worktree `make ip` (`KIND=private`)
  creates the HDL directories in the main checkout (Project
  Generator), and `make lint` and `make sim` read every design
  file and include directory below the worktree's
  `src/hdl/private/` from the same relative path below that of
  the main checkout, in place: no copy and no link. Every other
  path must lie inside the worktree, as before; a path that
  names the main checkout directly is outside the workspace.
  They refuse to run when the worktree's own
  `src/hdl/private/` holds a file or a symbolic link (empty
  directories are allowed). `make package` is not changed:
  packaging refuses the kind `private`. A `private` IP is
  encrypted in the main checkout, and `make encryption` puts
  its results into `src/hdl/enc/` of the main checkout also
  when it runs in a linked worktree (HDL Encryption). Limits:
  a worktree has no local assistant
  configuration of its own (it is not tracked), so the read
  restrictions that the main checkout has for the private code
  do not reach the full logs (`reports/lint/lint.log`,
  `reports/sim/<way>.log`) and the build directories
  (`obj_dir/`) of a worktree, which hold text of that code:
  only the rules keep them from being read. No check
  recognizes hand-written code by its content.
- Upload by kind (root `.gitignore`, section IP Projects,
  Drivers, and Released IP; `make git-commit`, rules 7 to 9):

  | Kind | HDL (`src/hdl/<kind>/`) | IP project and drivers |
  |---|---|---|
  | `private` | never | always |
  | `ai` | always | always |
  | `import` | only for an IP in the import list | only for an IP in the import list |

  After `make ip-private` an IP is uploaded as a `private`
  one: its HDL no longer, its project and drivers always (an
  imported IP that is not in the import list: from the next
  commit on; they may hold third-party code and licence text,
  so check them by name before that commit). What was
  committed before stays in the history.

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
  in `common/scripts/hdl_categories.conf` (the `.gitignore`
  does not check the category).
- Upload lists, three tracked files:
  - `common/scripts/upload_imports.conf`: the imported IPs
    whose HDL, IP project, and drivers are uploaded. A
    `private` or `ai` IP named there is not affected.
  - `common/scripts/upload_releases.conf`: the IPs whose
    release directories are uploaded.
  - `common/scripts/local_projects.conf`: the system projects
    that stay local (see Local system projects below). This
    list closes what the other two open: a name in it is not
    uploaded.

  All start without a name. In the local list, one project
  name per line (a letter, then `A-Z`, `a-z`, `0-9`, `_`;
  the names of the tree are allowed). In the first two, one
  IP name per line (a lower case
  letter, then `a-z`, `0-9`, `_`). In every list (the
  category list included) the text from the first `#` of a
  line to its end is a comment, dropped with the spaces and
  tabs before it, and blank lines are skipped. A list file,
  its comments included, holds only printable ASCII
  characters, tabs, and line feeds, and no line of more
  than 1000 characters: a control character in a comment
  could show a person another list than the one that is
  read. A name turned into a comment is a name removed.
  The lists
  were named `<name>.txt` before: while such a file exists
  beside a list, its reader refuses the list (the names in
  the former file would be ignored without a word): move
  them to the `.conf` file and remove the former one. The
  name form of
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
  Drivers, and Released IP) and refuses a refused list. For
  each system project whose lines leave the block (its name
  is no longer in the local list) it prints a `[WARNING]`
  line: the next commit uploads that project. Then
  commit the list, the `.gitignore`, and the files with
  `make git-commit`, which prints the names that the commit
  adds to or removes from a list, and the lines that it adds
  to or removes from the root `.gitignore` outside the
  generated block, and the lines that diff shows at a new
  place there (moved; without their position, and of two
  swapped neighbours only one). The pre-commit hook prints
  the same notice, on stderr, for a direct `git commit`
  (`make git-commit` prints it once). Removing a name does
  not untrack files that are already tracked; untrack them
  (for a release, its release directories instead) and
  commit with `make git-commit`:

  ```bash
  git rm -r --cached --ignore-unmatch -- \
      src/hdl/import/v_src/<category>/<ip_name> \
      src/hdl/import/vhd_src/<category>/<ip_name> \
      ip_projects/import/<category>/<ip_name> \
      src/fw/import/<category>/<ip_name>
  ```
- Local system projects: a system project named in
  `common/scripts/local_projects.conf` (one project name per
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
  Removing a name (also by turning its line into a comment)
  uploads the project with the next commit;
  it needs the same approval as a name added to the other
  two lists. A local project exists only in the working tree
  where it was created, and `TREE.md` does not list it.
- Local experiment results go to the top-level `reports/`,
  sorted by topic (`reports/<topic>/`: images, logs, notes;
  not the `reports/` of a project). It is never tracked (root
  `.gitignore`, section Reports) and exists only in the
  working tree where it was made: it is in no clone, and
  removing that working tree deletes it. Only the root
  `.gitignore` keeps it out; the commit checks have no rule
  for it (only their general ones apply: they refuse, for
  example, files named `*.log` and HDL files), so
  `git add -f` would get every other file there through (an
  image, a note, a waveform, a log under another name):
  force-add nothing there.
- Limits of this protection:
  - Any `.gitignore` other than the root one overrides the
    root rules for the paths below it, the `.gitignore` of a
    project included: a `!` line there can re-open a
    `src/hdl` or, below `ip_projects/`, `src/fw/`, or
    `ip/hanaesori/`, what the upload rules keep out. Keep
    every `src/hdl` rule in the root
    `.gitignore`, add no `!` lines to other `.gitignore`
    files, and put no `.gitignore` below a `src/hdl`.
  - `git add -f` overrides the `.gitignore` files. The
    commit checks still refuse the paths of rules 1 to 10
    and the files that must not be tracked; other ignored
    files (build and simulation outputs, the lint summaries
    of IP projects) are committed when force-added.
  - A direct `git commit` (also from an IDE that runs the git
    command line: NOT TESTED) is checked only while the hooks
    are active (`make git-hooks-install`, once per clone; see
    Git Workflow). git skips a hook file that is missing or
    not executable (for example one checked out without the
    executable bit) and shows at most a hint; the other hook
    then refuses the commit, but when neither runs nothing is
    checked. No hook runs for `git commit --no-verify`. The
    hooks of this working tree do not run (git runs those of
    the other directory, if any) for
    `git -c core.hooksPath=<dir> commit`, for the same setting
    given through the environment (`GIT_CONFIG_PARAMETERS`,
    `GIT_CONFIG_COUNT` with `GIT_CONFIG_KEY_<n>` and
    `GIT_CONFIG_VALUE_<n>`, `--config-env`), and, as
    `core.hooksPath` is relative to the working tree of the
    command, for `--work-tree`, `GIT_WORK_TREE`, or
    `core.worktree` in the repository configuration naming
    another directory and for `--git-dir` or `GIT_DIR` naming
    this repository from another directory. Measured:
    `--no-verify`, `-c core.hooksPath`, `--work-tree`, and
    `GIT_DIR`; the other forms are NOT TESTED. Measured with
    git 2.34.1: `git commit` runs both hooks; the commits made by
    `git merge` are checked for the message only (a
    pre-merge-commit hook is NOT IMPLEMENTED); the commits
    made by `git cherry-pick`, `git revert`, `git am`, and
    `git rebase` run neither pre-commit nor commit-msg, so
    they are not checked (measured forms:
    `git revert --no-edit`, `git cherry-pick` and
    `git rebase` without an editor). Any command other than
    `git commit` and `git merge` that creates commits
    (plumbing such as `git commit-tree`, `git stash`, the
    sequencer) is not checked. Nothing checks the commits at
    push time (NOT IMPLEMENTED). For such a commit only the
    `.gitignore` keeps hand-written code, unlisted imported
    IPs, and unlisted releases out.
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
  - The checks read the root `.gitignore`, the upload lists,
    and the category list in the working tree, through their
    readers. The pre-commit hook refuses a commit whose index
    does not hold the same bytes for each of these files,
    also where index flags such as assume-unchanged or
    skip-worktree hide the difference (stage it or restore
    it). Without the hooks, `make git-commit` stages them with
    `git add -A` and compares nothing (index flags can make
    them differ); a change of these files while the checks
    run is not detected.
  - The hooks and the checks they run
    (`common/scripts/git_workflow.sh`, `upload_list.sh`,
    `hdl_categories.sh`) are files of the working tree, and
    the programs they run (`bash`, `git`, `grep`, `sed`, `awk`,
    `sort`, `diff`, `tr`, and others) are those found on the
    `PATH` of the caller: a local edit of the files, or another
    program of such a name on that `PATH`, is equal to
    `--no-verify`, and a change of the files that is committed
    consistently (the same bytes in the index and the working
    tree) is accepted and reaches every later checkout. Review
    every change below `common/hooks/` and of these three
    scripts. `make git-hooks-status` does not detect such an
    edit: ACTIVE means only that the three hook files are
    executable regular files and that `core.hooksPath` is
    `common/hooks`.
  - The letter-case rule (Rules enforced) compares ASCII
    letters only and is NOT TESTED on a file system that
    ignores letter case.
  - The pre-commit hook checks an intent-to-add entry
    (`git add -N`) like a staged path, although git does not
    put it into the commit: one at a path that must not be
    tracked refuses the commit until it is unstaged.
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
  language) below `<category>/<ip_name>/` (also
  `<category>/common/`, in every kind) or, in `private/`
  only, `common/`; below `enc/` (the shared place of
  `make encryption`) in `enc/v_src/` or `enc/vhd_src/` below
  `<category>/<name>/`, where `<name>` follows the rule of
  `NAME` (HDL Encryption; `common` and the other reserved
  names are listed), a design file only as
  `u_<name>_<NNN>.<ext>` (three digits, the extension in
  lower case) directly in `<name>/`, a header at any depth
  (the check goes by names only: it does not tell an
  encrypted file from a plain one); a category that is not
  in the list is listed, and without a usable category list
  the check stops with an error. In an IP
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
make lint HDL_TOP=<module>    # In a shared project ip_projects/<kind>/<category>/common/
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
  in the `SUMMARY.md` Defines line. The variables that carry
  the values (`LINT_ARG_*`, and `SIM_ARG_*` and `PKG_ARG_*` of
  `make sim`, `make package` and `make release`) are set by
  `ip.mk` only: each of these targets stops before its script
  runs when one of them is given on the make command line.
- Runs `verilator --lint-only -Wall -Wno-fatal --top-module
  <HDL_TOP>` through `common/scripts/run_verilator.sh` in the
  project directory with relative paths. Include directories
  are added automatically, in this order, each only where it
  exists: `src/hdl/private/v_src/common/include` of the
  workspace, then the shared headers of the category
  `src/hdl/<HDL_KIND>/v_src/<HDL_CATEGORY>/common/include`,
  then the IP's
  `src/hdl/<HDL_KIND>/v_src/<HDL_CATEGORY>/<ip_name>/include`
  (`HDL_KIND` and `HDL_CATEGORY` of the project Makefile,
  set before the include line of `ip.mk`, as `make ip` writes
  them; in the shared project the last two are one
  directory, given once). With `HDL_KIND` `ai` the first one,
  `src/hdl/private/v_src/common/include`, is left out: `ai`
  code builds from the repository alone
  (`common/rules/DESIGN_RULES.md`, Shared RTL Sources), so an
  `ai` module that includes `rtl_defs.svh` or `rtl_func.svh`
  fails here as it would in a clone. `run_lint.sh` enforces
  this whatever the make variables say: in a project whose
  `HDL_KIND` is `ai` or that lies below `ip_projects/ai/`, it
  refuses an `HDL_FILES` entry and an include directory in
  `src/hdl/private/` (physical paths, also through a symbolic
  link to that directory; in a linked worktree that of the
  worktree and that of the main checkout). The comparison keeps the letter
  case: on a file system that ignores letter case, a path
  spelled in another case may not be detected (NOT TESTED).
  A symbolic link inside an accepted directory (an include
  directory, the project's `src/tb`, or the project directory)
  that points into `src/hdl/private/` is not detected:
  Verilator follows it when it searches for a header or a
  module, and `make git-commit` would commit such a link in a
  tracked place, with its target path as its content. Other places that are not uploaded are not refused
  (`common/rules/DESIGN_RULES.md`, Shared RTL Sources).
  In a linked worktree (Source Tree, Private code in a linked
  worktree) a candidate below `src/hdl/private/` is used where
  it exists in the main checkout, and `run_lint.sh` reads it
  and every `HDL_FILES` entry below the worktree's
  `src/hdl/private/` there, in place; `SUMMARY.md` names them
  as the same run in the main checkout does (for example
  `../../../../src/hdl/private/...`), so the two summaries are
  the same and neither holds the path of the main checkout.
  The shared headers of a category in another kind (for
  example `src/hdl/ai/v_src/<category>/common/include` for a
  `private` IP) are not on the include path. `make lint` stops
  before Verilator runs when
  `HDL_KIND` is not `private`, `import`, or `ai`, when
  `HDL_CATEGORY` is not a name of
  `common/scripts/hdl_categories.conf`, when one of them
  comes from the environment, or when that list cannot be
  used. Apart from the `ai` refusal above, it does not compare
  them with the kind and the category in the path of the
  project: a project moved to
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
  masked (`.`, `<RTL_ROOT>`, `~`), and in a linked worktree
  the private tree of the main checkout is named as in the
  main checkout, where the path continues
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
- Shared project (`PROJECT_NAME := common`,
  `ip_projects/<kind>/<category>/common/`, made by
  `make ip NAME=common`): it holds several modules, so
  `make lint HDL_TOP=<module>` lints one of them with the
  file list `HDL_FILES_<module>` of the project Makefile (same
  rules as `HDL_FILES`; a module without it is an error) and
  writes its summary to `reports/lint/<module>.md` (format of
  `SUMMARY.md`, same checks); no `SUMMARY.md` is written there,
  so a module named `SUMMARY` in any letter case is refused,
  and the run of one module never changes the summary of
  another. The full log keeps its name, `reports/lint/lint.log`
  (the next run overwrites it). `HDL_TOP` is taken from the
  make command line only (a value from the environment or the
  Makefile is refused, and without it the target says how to
  call it; one given through `MAKEFLAGS` or `GNUMAKEFLAGS` in
  the environment counts as a command-line value). The target
  stops when `PROJECT_NAME` is `common` and the project
  directory is not, or the other way round. Module names that
  differ only in letter case are not supported (on a file
  system that ignores letter case they share one summary and
  one testbench directory). Run one `make lint` or `make sim`
  at a time in a shared project: the modules share the logs,
  which a run reads back by their names.

## IP Simulation

    make sim                              # all four ways (IP project)
    make sim SIMULATOR=verilator TB=sv    # Verilator, Verilog/SystemVerilog testbench
    make sim SIMULATOR=verilator TB=cpp   # Verilator, C++ testbench
    make sim SIMULATOR=xsim               # Vivado simulator: xsim-sv and xsim-enc
    make sim SRC=plain                    # the three ways with the plain sources
    make sim SRC=enc                      # xsim-enc: the IP's encrypted files
    make sim HDL_TOP=<module> [...]       # one module of a shared project
    make test-sim                         # Simulation regression test (workspace root)

`make sim` simulates an IP with the design files of `HDL_FILES`
and the testbench that the project Makefile names:

| Variable | Meaning |
|---|---|
| `SIM_TOP` | Top module of the Verilog/SystemVerilog testbench |
| `SIM_FILES` | Its `.sv` and `.v` files, each named explicitly |
| `SIM_CPP_FILES` | `.cpp` and `.cc` files of the C++ testbench; it drives the design top `HDL_TOP` |
| `SIM_DEFINES` | Space-separated `NAME` or `NAME=VALUE` defines (also on the command line) |
| `ENC_IPS` | Entries `<category>/<name>` of the encrypted files that `xsim-enc` reads below `src/hdl/enc/` (the line `ENC_IPS := ...` that `make ip` writes for a private IP, Project Generator; also on the command line, not from the environment); a private project without a value in its Makefile takes the default of `make ip`, `<category>/<ip_name>`; else empty: `xsim-enc` is NOT TESTED |

| Way | Tool and options | Top |
|---|---|---|
| `verilator-sv` | Verilator `--binary --timing` | `SIM_TOP` |
| `verilator-cpp` | Verilator `--cc --exe --build`, design files only | `HDL_TOP` |
| `xsim-sv` | Vivado simulator: `xvlog -sv`, `xelab` (default time scale 1ns/1ps), `xsim -runall` | `SIM_TOP` |
| `xsim-enc` | As `xsim-sv`, the design from the encrypted files of `ENC_IPS` (`xvlog -sv`, `xvhdl` for VHDL results) | `SIM_TOP` |

- `SIMULATOR` (`verilator`, `xsim`), `TB` (`sv`, `cpp`) and
  `SRC` (`plain`, `enc`) select the ways and come from the
  make command line only (a value from the environment or a
  makefile is refused; one given through `MAKEFLAGS` or
  `GNUMAKEFLAGS` in the environment is a command-line value
  for make and is not refused);
  one of them alone selects every way it fits (`TB=cpp` is
  `verilator-cpp`, `SIMULATOR=xsim` is `xsim-sv` and
  `xsim-enc`, `SRC=plain` the three ways with the plain
  sources, `SRC=enc` is `xsim-enc`), and without them all
  four run. `xsim` with `TB=cpp`, and `SRC=enc` with
  `SIMULATOR=verilator` or `TB=cpp`, are refused: Verilator
  cannot read encrypted files, so there is no Verilator way
  for them.
- A way whose inputs are missing (`SIM_TOP` or `SIM_FILES`
  for the three sv ways, `SIM_CPP_FILES` for the C++ way,
  and for `xsim-enc` the reasons below) or
  whose tool is disabled, not installed, or does not start
  is NOT TESTED when several ways are selected, and an error
  when it is the only one selected. A disabled tool is never
  started.
- Result of a way: PASS when the build and the run end with
  exit code 0 and the output of the run holds a line that
  starts with `SIM_RESULT: PASS` and none that starts with
  `SIM_RESULT: FAIL`; else FAIL (also without a result line).
  The Vivado simulator ends with exit code 0 after `$fatal`
  and `$stop` and goes on after `$error` and a failed
  assertion (measured with 2023.1; Verilator ends with an
  error code at each of them), so in the two xsim ways a line
  of the run that starts with `Fatal: `, `$stop called`,
  `Error: ` or `ERROR: Assertion failed` fails the run as
  well (what the Vivado simulator does not show, for example
  `$fatal(0);` and deferred assertions: `TB_RULES.md`). The
  target ends with exit code 0
  when no way failed and at least one passed. A run has no
  time limit: a testbench ends itself (`TB_RULES.md`).
- Testbench files lie in the project's `src/tb/` or in the
  workspace `src/tb/common/`; design files inside the
  workspace; none is a symbolic link (also not `sim.svh`).
  `run_sim.sh` refuses design files and include directories
  in `src/hdl/private/` for an `ai` project as `run_lint.sh`
  does (see IP Lint), and in a linked worktree it reads the
  design files and include directories below the worktree's
  `src/hdl/private/` from the main checkout as `make lint`
  does (testbench files stay in the places above); the
  summary is the same as that of the same run in the main
  checkout.
  Include directories:
  those of `make lint` (for `HDL_KIND` `ai` without
  `src/hdl/private/v_src/common/include`), then
  `src/tb/common/include` and the
  project's `src/tb`, each only where it exists (`xsim-enc`:
  below). Where `src/tb/common/include/sim.svh` exists, the
  three sv ways compile it first (see
  `common/rules/DESIGN_RULES.md`, Shared RTL Sources); the C++
  way does not.
- `xsim-enc` takes the design from the files that
  `make encryption` encrypted (an IP of the kind `private` or
  `import`; HDL Encryption) and the testbench as `xsim-sv`
  does:
  - Design files: for each entry of `ENC_IPS`, the numbered
    results `u_<name>_<NNN>.<ext>` directly in
    `src/hdl/enc/v_src/<category>/<name>/` (to `xvlog`) and
    `src/hdl/enc/vhd_src/<category>/<name>/` (to `xvhdl`, this
    way only), read in place below the main
    checkout (also from a linked worktree; nothing is copied
    or linked). Order: the tools need a package (and in VHDL
    an entity that `entity work.<name>` instantiates) before
    the files that use it, else the build fails (measured with
    2023.1: `xvlog` and `xvhdl` stop; a VHDL component
    instantiation passes in any order). The `.v` and `.sv`
    results of an entry whose name is the IP directory of
    files of `HDL_FILES` (the default `NAME` of
    `make encryption`) come in the order of `HDL_FILES`: the
    number of each file is computed as `make encryption`
    gives it (its place among the design files of its IP
    directory, by name, in the checkout the other ways read
    it from; `enc_designs` of `common/scripts/enc_names.sh`),
    and the results that `HDL_FILES` does not name follow in
    number order. The results stay in number order (byte
    order of their names) when the design files of the IP
    and the results differ in count (results of an earlier
    state: run `make encryption` on the whole IP directory),
    for an entry made with another `NAME=`, and for every
    VHDL result (`HDL_FILES` names no VHDL file): name such
    files so that the number order is the order the tools
    need, or use component instantiation. Between the groups:
    `xvlog` gets the shared code and the wrapper (below) first,
    then the entries in the order of `ENC_IPS`, then the
    testbench; `xvhdl` runs after it, so name an entry that
    holds a package before the entries that use it.
    Shared code stays plain: the files of
    `HDL_FILES` in a `common` place
    (`src/hdl/<kind>/<lang>/common/`,
    `src/hdl/<kind>/<lang>/<category>/common/`, which
    `make encryption` refuses) are taken as in the other ways.
    So is the top wrapper that `make ip` generates for a
    private IP (`src/hdl/enc/v_src/<ip_name>_wrapper.v` of the
    project with the mark of `make_wrapper.sh` as its first
    line), when `HDL_FILES` names it: a testbench that
    instantiates the wrapper needs it. Every other file of
    `HDL_FILES` (the IP's own plain files, plain files of
    another IP, a file of the wrapper's name without the mark
    or at another place) is left out, so no plain file of the
    IP comes from `HDL_FILES` (the generated wrapper is told
    by its first line only, below); a module that no file of
    the way defines stops the elaboration.
  - Include directories: the directory of each entry in
    `v_src/` and its `include/` first (the encrypted headers
    keep their names; the first directory that holds a name
    wins), then those of the other ways that lie in a `common`
    place or in a testbench place (`src/tb/common/`, the
    project's `src/tb`). The IP's own `include/` is left out.
    The simulator searches the directory it runs in before
    them; the build directory is emptied before each run.
  - Before any tool is checked or started, the way fails, and
    the output and its log name the file (the summary does
    not), when a file with an HDL extension (any letter case;
    headers included) below such a directory does not start
    with a `begin_protected` line, a numbered result is not a
    regular file, or a symbolic link lies on the way to such a
    directory or below it. This check is weak: it reads only
    the first non-blank line of a file and does not check the
    envelope further (`make encryption` checks its results),
    and a plain header without an HDL extension there is not
    detected. Likewise the generated wrapper is told by its
    place and its first line only: a hand-edited wrapper that
    kept the mark is compiled plain as it is, whatever it
    holds (`make ip` writes it anew from the top information).
  - NOT TESTED (an error when it is the only selected way): a
    project of the kind `ai` (by its kind or its place), a
    shared project (below), no
    `SIM_TOP` or `SIM_FILES`, `ENC_IPS` empty, an entry
    without a numbered result (the output names the entry;
    the note names only the default entry, the project
    itself, since an entry on the command line can name an IP
    that is not uploaded), Vivado disabled or not
    installed, no `xvhdl` while a VHDL result exists. A
    project of the kind `private` whose `Makefile` gives
    `ENC_IPS` no value (no line, as in a project of an earlier
    `make ip` or of `make ip-private`, or an empty one) takes
    the default of `make ip`, `<category>/<ip_name>`
    (`HDL_CATEGORY` and `PROJECT_NAME`; not in a shared
    project); the note and a NOT TESTED reason say so, and a
    default that is no name `make encryption` takes is NOT
    TESTED with that reason. `import` needs the line, and an
    empty `ENC_IPS` on the command line takes no default. An
    entry that is not `<category>/<name>`
    with a category of the list and a name as
    `make encryption` takes it as `NAME`, an entry named twice,
    and an `ENC_IPS` from the environment (also with
    `make -e`) are refused before any way runs.
  - The note of its row counts what it used (after the
    default entry, when it was taken): the encrypted
    files and their directories, the generated wrapper (only
    when it was kept), the plain shared files, and the plain
    files left out; the output also counts the include
    directories. No file name, and no entry of `ENC_IPS` but
    the default.
  - The way proves the IP's encrypted files, not a design
    without any plain file: shared code, the generated
    wrapper, the testbench, and
    `src/tb/common/include/sim.svh` are plain in it. Its raw
    log `reports/sim/xsim-enc.log` and its build directory
    `obj_dir/sim_xsim-enc/` stay local like the other raw
    logs: the messages of the tools name the modules, VHDL
    entities and architectures of the encrypted files and the
    headers they include, and a failed compilation also names
    macros and tokens of the inside with line numbers (no
    whole source line was seen; measured with 2023.1). The
    simulator shows no scope or signal of an encrypted
    module; a testbench reads one through a hierarchical
    reference (HDL Encryption, Encrypted Files in the Vivado
    Simulator).
- Each way builds and runs in `obj_dir/sim_<way>/` (not
  tracked): a file that the testbench opens by a relative
  name is read and written there, and the Vivado simulator
  writes its own files there. Outputs beside it: the full logs
  `reports/sim/<way>.log` (first lines `CMD:`, `EXIT:` after
  each step; they stay local), and `reports/sim/SUMMARY.md`
  (tracked): date, tops, defines, and one row per way with
  the tool, the result, and a note. The summary holds the
  result of the last run (a way that was not selected is
  listed as NOT TESTED), no file name and no log line.
- `SIM_BUILD_JOBS` of `local/env.sh` sets the build jobs of
  Verilator.
- Shared project (see IP Lint): `make sim HDL_TOP=<module>
  [SIMULATOR=verilator|xsim] [TB=sv|cpp] [SRC=enc|plain]`
  simulates one module
  with
  `HDL_FILES_<module>`, `SIM_TOP_<module>`,
  `SIM_FILES_<module>`, and `SIM_CPP_FILES_<module>` of the
  project Makefile in place of the four variables above
  (`SIM_DEFINES` stays one for the project). `HDL_TOP` comes
  from the make command line only, as for `make lint`. The
  testbench files of the module lie in the project's
  `src/tb/<module>/` or in the workspace `src/tb/common/`, and
  `src/tb/<module>` takes the place of the project's `src/tb`
  among the include directories. The summary is
  `reports/sim/<module>.md` (format of `SUMMARY.md`); no
  `SUMMARY.md` is written there (a module named `SUMMARY` in
  any letter case is refused). The logs
  `reports/sim/<way>.log` and the build directories
  `obj_dir/sim_<way>/` keep their names (the next run
  overwrites them), so one `make sim` runs at a time there;
  module names that differ only in letter case are not
  supported (see IP Lint). `xsim-enc` in a shared project of
  the kind `private` or `import` is NOT TESTED, also with
  `ENC_IPS` (its code is shared code, which stays plain;
  `make encryption` refuses it).
- Verified with Verilator 5.053 and the Vivado simulator
  2023.1 on a small test IP; `xsim-enc` with Vivado 2023.1 on
  a fixture that `make test-sim` encrypts: an encrypted
  SystemVerilog module, its Verilog submodule, an encrypted
  header, a plain header and a plain module of the category's
  `common` place, a VHDL entity, and the wrapper that
  `make ip` generates, with hierarchical references into the
  encrypted module (also through the wrapper) and the VHDL
  entity, and a package that a file with a lower number
  imports. NOT TESTED: the order of the results in a linked
  worktree (the stand-ins check it in the main checkout
  only), other tool versions, macOS, VHDL in the
  plain ways (NOT IMPLEMENTED: `HDL_FILES` and `SIM_FILES`
  take `.sv` and `.v`), VHDL-2008 results in `xsim-enc`
  (`xvhdl` runs without `--2008`), the encrypted files of a
  real IP, waveform output (NOT IMPLEMENTED). An IP of the
  kind `private` simulates in the main checkout and in its
  linked worktrees (Source Tree); in another clone its sources
  and its encrypted files do not exist.
- `make test-sim` checks the selection, the refusals, and the
  result rule with stand-ins for the tools, and runs the ways
  with the tools that the machine has (otherwise those rows
  are NOT TESTED); for `xsim-enc` it encrypts its fixture with
  `make encryption` and generates its wrapper with `make ip`
  (Vivado).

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
- The top of the package is a plain Verilog wrapper
  (`common/rules/DESIGN_RULES.md`, Source Tree): `HDL_FILES`
  must hold a file named `<HDL_TOP>.v`, else the target stops
  before Vivado runs. `make ip` with `STEP=wrapper` (and the
  `NAME`, `CATEGORY`, and `KIND` of the IP) generates
  `<ip_name>_wrapper.v` in the IP's source directory (Project
  Generator); then set `HDL_TOP := <ip_name>_wrapper` and add
  that file to `HDL_FILES` (the next `make ip` takes the top
  of the wrapper from the wrapper itself). The check goes by
  the file name only.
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
  code is NOT IMPLEMENTED. A module of the category's shared
  code of `import` or `ai`
  (`src/hdl/<kind>/v_src/<category>/common/`) in `HDL_FILES`
  passes these checks like the IP's own files (packaging of
  such a module is NOT TESTED); the headers of its
  `include/` are not given to Vivado (NOT IMPLEMENTED).
- `make package` and `make release` are refused in a shared
  project (`ip_projects/<kind>/<category>/common/`, or
  `PROJECT_NAME := common`): it is not one IP.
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
  target fails, no summary is left, and the package that the
  run wrote is removed, when Vivado fails, the integrity check
  does not pass (a core that names a file the package does not
  hold counts as failed), or the content check above refuses
  the package. A run that stops earlier (an input check, the
  settings) may leave the package of an earlier run; without
  the summary `make release` refuses it.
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

## HDL Encryption

```bash
make encryption                   # Asks for the path (workspace root)
make encryption FILE=<path>       # A design file or an IP directory
make encryption FILE=<path> NAME=<name>
                                  # The same, results under <name>
make encryption FILE=<IP directory> TOP=<module> DEPS="<category>/<name> ..."
                                  # The top module and the encrypted IPs
                                  # for u_<name>_top.conf (below)
make test-encryption              # Encryption regression test
make test-enc-top                 # Top information regression test
```

- `make encryption` encrypts design files of one IP with the
  `encrypt` command of Vivado (IEEE 1735 version 2;
  `common/scripts/run_encrypt.sh`,
  `common/tcl/encrypt_hdl.tcl`) and puts the results into the
  shared place `src/hdl/enc/` of the workspace; no IP project
  is needed, and none is written:

      src/hdl/<kind>/<lang>/<category>/<ip_name>/<design file>
        -> src/hdl/enc/<lang>/<category>/<name>/u_<name>_<NNN>.<ext>
      src/hdl/<kind>/<lang>/<category>/<ip_name>/<path of a header>
        -> src/hdl/enc/<lang>/<category>/<name>/<path of a header>

  `src/hdl/enc/` is generated and never tracked: the root
  `.gitignore` ignores it as a whole, and the commit checks
  refuse a file there that is force-added (an empty
  `.gitkeep` excepted). It exists in the main checkout only:
  a run in a linked worktree puts its results into
  `src/hdl/enc/` of the main checkout (the root that
  `common/scripts/private_root.sh` names) and nothing into
  the worktree, and the last line of a run that succeeded
  names the destination. A run is complete by itself: it
  creates no wrapper and needs none. `make encryption`
  writes nothing into a project's own `src/hdl/enc/`; that
  directory holds only a wrapper of the project, where one
  exists: the top wrapper of a private IP, which `make ip`
  generates from the results and `u_<name>_top.conf`
  (Project Generator). Results of the earlier version of the
  target in a project's `src/hdl/enc/<lang>/` (under the names
  of their sources) are not moved: remove them by hand.
- Names: a design file (`.v .sv` below `v_src/`, `.vhd
  .vhdl` below `vhd_src/`) becomes `u_<name>_<NNN>.<ext>`,
  directly in the destination. `<ext>` is its extension in
  lower case; `<NNN>` (three digits, from 001) is its
  position in the list of all design files below the IP
  directory of its language, sorted by their paths in byte
  order (`LC_ALL=C`), whatever part of the IP a run takes.
  So the names of the results show neither the names of the
  design files nor their directories. The numbers hide the
  names from a directory listing only: the module in each
  file keeps its name (the name of its source file), and
  Vivado shows it; a file list of the IP project gives the
  order; the size of a result follows the size of its
  source. A number shifts when a design file is added or
  removed, or renamed so that its place in the order
  changes: after such a change, run the target on the whole
  IP directory, and check every file list that names a
  `u_<name>_<NNN>` file. An IP directory with more than 999
  design files is refused. A header (`.vh .svh`) keeps its
  name and its path below the IP directory, so an
  `` `include `` of an encrypted header still finds it. The
  output has one line that says how the numbers are given;
  once the list of a run is made, it names the results
  only, never a source design file.
- The top wrapper that `make ip` generates for an `import` IP
  (Project Generator), or that `make ip-private` moved below
  `src/hdl/private/`, is no design file of a run: a file named
  exactly `<ip_name>_wrapper.v` (the name of the IP directory)
  directly in the `v_src/` directory of the IP whose first
  line is the mark of `common/scripts/make_wrapper.sh` is not
  copied, encrypted, numbered, counted for the warning of a
  run on a part, or given to the top information (also not
  as a source of a run on `vhd_src/`); one `[INFO]` line
  names it, for the kind `private` a `[WARNING]` line that
  says to remove it (`make ip` never writes a wrapper there:
  it is a copy, or the one that `make ip-private` carried
  along). A `FILE` that names it is refused. A file of
  that name without the mark, or a marked file at another
  place, is a design file like any other.
- `<name>` is `NAME`, else the name of the IP directory.
  `NAME` comes from the make command line only: a value that
  is not empty and comes from anywhere else (the
  environment, a makefile named in `MAKEFILES`) is refused,
  and the message says how to unset it; one given through
  `MAKEFLAGS` or `GNUMAKEFLAGS` in the environment counts as
  a command-line value and is not; an empty value counts as
  not given. It is a letter, then letters, digits, `_`, and no
  reserved name of the tree (`common private import ai src
  hdl v_src vhd_src include enc instance rtl_common`, in any
  letter case). An IP directory whose name does not fit (for
  example with a `-`) is refused, and the message asks for
  `NAME=<name>`.
- A run on one file or on a subdirectory of the IP encrypts
  only those files and replaces only their results; the
  other results stay. It stops before any change when the
  destination holds the same number with the other design
  extension of the language (a design file whose extension
  changed, for example from `.sv` to `.v`): run the target
  on the whole IP directory then. It prints a `[WARNING]`
  line, and goes on, when the destination holds more
  numbered results than the IP has design files of the
  language, or a result numbered above that count (a design
  file was removed, or another IP has the same `<name>`).
  When a design file was removed, a run on the whole IP
  directory renumbers and removes them; when another IP has
  that `<name>`, give that IP or this one another `NAME`
  instead (a run on the whole IP directory would remove the
  results of the other IP). The results that the IP which
  gets another `NAME` left under the former `<name>` stay
  there: the numbered ones until a run on the whole directory
  of the IP that keeps the name removes or replaces them, the
  headers until they are removed by hand. Fewer results are
  not warned about, since an IP may be encrypted part by
  part, and a number that an added design file shifted is
  not detected. A run on the whole IP directory also
  removes the files `u_<name>_<NNN>.<ext>` (design
  extensions) that it did not write, the results of design
  files that are gone or renumbered, after every result was
  moved, and names each one in the output; when such a file
  is not a protected envelope, the run stops before any
  change. Other files in the destination stay.
- `FILE` is one design file, the directory of an IP, or a
  directory in it; a relative path is taken from the
  workspace root. Without `FILE` the target asks for the
  path and reads one line. `FILE` comes from the make command
  line only (a value that make takes from the environment is
  refused; one given through `MAKEFLAGS` or `GNUMAKEFLAGS` in
  the environment counts as a command-line value and is not).
  In a directory every HDL file is taken, also in
  its subdirectories (`.v .sv .vh .svh` below `v_src/`,
  `.vhd .vhdl` below `vhd_src/`, the extension in any letter
  case); other files are left out and counted (not those
  whose name starts with a dot). Give the directory of the
  other language in a second run.
- Only the kinds `private` and `import` are encrypted, and
  only an IP below a category of the list (an IP project is
  not needed). Refused before Vivado starts: the kind `ai`,
  a path outside the language directories, shared code
  (`src/hdl/private/v_src/common/` and the shared code of a
  category, `src/hdl/<kind>/<lang>/<category>/common/`; NOT
  IMPLEMENTED: it belongs to no IP), a symbolic link (the path
  itself, a file or directory below the directory or
  anywhere in the IP directory, since the numbers count all
  its design files, and a link or a file on the way from the
  root that holds `src/hdl/enc/`, the main checkout in a
  linked worktree, to the place of a result), a directory
  that cannot be read (also elsewhere in the IP directory),
  an HDL file of the other language, an HDL file name with
  other characters than `A-Z a-z 0-9 _ . -` (for a design
  file anywhere in the IP directory), a
  source that holds a NUL byte, a source that holds a protect
  pragma in any letter case (the tool can take one as a
  directive, for example for a region or a second key; the
  comment form `// pragma protect` is refused with it; so a
  file that is already encrypted is refused too), a `NAME`
  or an IP directory name that does not fit, and a file in
  the destination that would be replaced and is not a
  protected envelope (for example a file written there by
  hand). A symbolic link on the way to the path is followed:
  the physical path decides the IP and the default `<name>`.
- The sources are never changed. `encrypt` overwrites its
  input, so it runs on copies in a work directory
  `src/hdl/<kind>/enc_work.<random>/`, which is removed when
  the target ends, also after a failure or a signal (the
  target then ends when Vivado has ended); the copies there
  carry the names of the results, so the file list of the
  tool and its log name no source design file (a module
  name, which is the name of its file, can still appear in
  a message of the tool there: NOT VERIFIED). Nothing is
  moved to the destination, and nothing is removed there,
  unless Vivado ended with exit status 0 and every
  file of the run passed these checks: the result is not
  empty and differs from the source; it is one protected
  envelope (first non-blank line `begin_protected`, last
  `end_protected`, each once, and nothing but protect pragmas
  and encoded data between them); its pragma lines are those
  of the key file of the run, so it has one key and the
  rights below; no non-blank line of the source appears in
  it (compared without the blanks at both ends and a
  carriage return). The places in the destination and the
  files to remove are checked again before the results are
  moved. When a move or a removal itself fails (for example
  a full disk), the target says how far the destination was
  updated: how many results were moved or, for a removal,
  that every result was moved and how many of the files to
  remove were removed before.
- Key and rights: the active public key of the running Vivado
  (`data/pubkey/xilinxt_*_active.*` of the installation;
  `xilinxt_2022_10` in Vivado 2023.1). Granted: synthesis,
  implementation, bitstream generation, and simulation with
  the simulator of Vivado (xsim; what it shows of the files:
  Encrypted Files in the Vivado Simulator below). Not
  granted: a view of the configuration, modification,
  probing (debug probes in hardware), and netlist export.
  The files hold the key of Vivado only: Verilator refuses
  them, and other simulators are NOT TESTED. A key for
  another tool and other rights are NOT IMPLEMENTED (the
  rights are the lines of `common/tcl/encrypt_hdl.tcl`).
  `encrypt` is a licensed command of Vivado: without that
  licence the run fails.
- What the protection is: the source text is hidden from
  people and from tools other than Vivado. What it is not:
  the key that opens the files is part of every Vivado
  installation that knows this key name, so everyone with
  such an installation can use the IP in a design; no
  licence binds the use. The tool chooses the data method
  (AES-128 in CBC mode in Vivado 2023.1). IEEE 1735 has
  published weaknesses (CERT/CC VU#739007); version 2 with a
  rights digest, used here, addresses the change of rights,
  not every attack on the data. Module names, ports, and
  parameters stay visible to a user of Vivado. A Vivado
  version that lacks the key name cannot read the files
  (other versions are NOT TESTED). Do not take the encrypted
  files as a defence against a determined attacker.
- The target prints file names and verdicts, never a line of
  a source and never the output of the tool (of the top
  information only the lines described below); in the names
  that it prints while the list of a run is made, each byte
  outside printable ASCII is shown as `?`. The Vivado log
  is `local/logs/vivado/encrypt_<time>_<pid>.log`; it holds
  the number of files and, for a file that the tool refused,
  the name of its result and the message of the tool.
- Limits: `src/hdl/private/` and `src/hdl/enc/` exist in one
  working tree only, the main checkout (linked worktrees read
  `src/hdl/private/` there for `make lint` and `make sim`
  only, Source Tree), so a `private` IP is encrypted there; a
  design file that includes the shared header
  `rtl_defs.svh`, which this target does not encrypt, is not
  complete in `src/hdl/enc/` on its own (open, with the
  packaging of `private` IPs); two IPs that get the same
  `<name>` in one language and category (one IP name in two
  kinds, or one `NAME` given to two IPs), and the same IP
  run from two working trees (one version of an imported IP
  in each), write to the same place: the target does not
  record which IP or working tree a place belongs to, so the
  last run replaces and, on a whole IP directory, removes
  the results of the other (a run on a part warns only when
  more numbered results lie there than the IP has design
  files, or one numbered above that count); two runs on one
  destination are not serialized, so run one at a time per
  destination in the whole workspace, and let nothing else
  write there during a run (a file put at the place of a
  result or of `u_<name>_top.conf` after the last check is
  overwritten, and a link to a directory put there gets the
  file); the names of the
  headers and of their directories stay visible; a result
  whose source is gone or renumbered stays until a run on
  the whole IP directory removes it; `make sim` reads the
  results of the entries of `ENC_IPS` in its way `xsim-enc`
  (IP Simulation); `make lint`, `make package`, and the
  Vivado project flow do not read `src/hdl/enc/` yet (NOT
  IMPLEMENTED); plain copies exist on
  disk during a run: in the work directory, which a killed
  run leaves behind (`make check-hdl-tree` lists its HDL
  files), and in the temporary directory that Vivado makes
  below `~/.Xilinx/` for the files it encrypts (its messages
  name them there, under the names of the results) and
  removes at its end (whether a killed Vivado leaves it is
  NOT VERIFIED); packaging from `src/hdl/enc/` is not made by
  this target.
- Verified with Vivado 2023.1 on a small fixture: a
  SystemVerilog module, its Verilog submodule, a function
  header that the module includes, and a VHDL entity are
  encrypted under the names of their results; the encrypted
  module, submodule, and header are
  synthesized out of context, and all four are simulated
  with xsim below a plain testbench. NOT TESTED: Vivado
  2019.1 and 2025.2, implementation and bitstream of
  encrypted sources, whether Vivado enforces the rights that
  are not granted, a real IP, macOS host.
- `make test-encryption` runs the checks with a stand-in for
  Vivado (also from a linked worktree of a scratch
  repository) and, when Vivado is enabled in
  `local/env.sh`, the encryption itself, the top information,
  the synthesis, and the simulation (about six minutes);
  without Vivado that part is NOT TESTED.

### Top Information (u_<name>_top.conf)

- A run on the whole IP directory also writes
  `u_<name>_top.conf` into the destination, beside the
  results: the top module, its parameters, and its ports, so
  that a wrapper can be written without the sources. The
  file holds the top name, the parameters, and the ports as
  plain text, in the shared place that is not tracked.
  `common/tcl/hdl_top_info.tcl` writes it in the same target,
  with Vivado, after the results passed their checks and
  before they are moved, from the plain copies of the work
  directory. `common/scripts/enc_top.sh` is its only reader
  and checker: `enc_top.sh check <file>` (exit 0, or one
  `[ERROR]` line) and `enc_top.sh records <file>` (the records
  without comments); every tool reads the file through it.
- An example as the tool writes it (the first lines are
  comments of the file; the comment of a parameter names its
  test values and the ports they change):

      # u_dev_top.conf: top module, parameters, and ports of the encrypted files of this directory.
      # (four more lines of comments)
      top dev_core
      param DW vector 32'd16 fixed  # tested at 32'd8 and 32'd32: changes arr_o, d_i
      param EN vector 1'd1 open  # tested at 1'd0: no port changes
      param MODE string "fast" open  # tested at "a" and "bb": no port changes
      param T_HOLD real 2.500000 open  # tested at 5.000000 and 3.500000: no port changes
      port output arr_o 15 0 4
      port input clk - -
      port output cube_o 3 0 2x3
      port input d_i 15 0
      port input rstn - -

- Records, one per line; `#` starts a comment; fields are
  separated by spaces or tabs; printable ASCII only, at most
  1000 characters a line and 8192 lines; a regular file, no
  symbolic link:
  - `top <module>`: exactly one.
  - `param <name> <type> <default> <open|fixed>`. `open`: the
    wrapper has the parameter and passes it on; `fixed`: the
    wrapper leaves the default of the top. Types: `integer`
    (32-bit signed), `real`, `vector` (unsigned: `<W>'d<N>` up
    to 32 bits, for example `int unsigned` as `32'd<N>`, else
    `<W>'h...`; signed: `<W>'sh...`; with `x` or `z` bits:
    `<W>'b...` or `<W>'sb...`; a SystemVerilog enumeration
    parameter is a vector of its width, as Vivado shows it),
    `string` (`"<text>"`, no blank, `"`, `\`, or `#` in the
    text), `other` (a type the wrapper cannot pass on, always
    `fixed`, default always `-`). The default `-` means it
    cannot be written (`fixed` only).
  - `port <input|output|inout> <name> <left> <right>
    [<counts>]`: `- -` for a scalar; otherwise integers or
    expressions of `open` parameters (integers, names,
    `+ - * /`, parentheses, no blanks; for example `(DW-1)`).
    `<counts>` marks a packed multi-dimensional port: the
    element counts of its outer dimensions, outermost first,
    1 to 3 integers from 1 to 4096 joined by `x` (`4`, `2x3`);
    `<left> <right>` are then those of one element, and each
    outer dimension is `[<count>-1:0]`. A packed port with an
    outer dimension in another order (for example `[0:n-1]` or
    `[n:1]`) is written as one vector of its total width with
    a `[WARNING]`; the wrapper keeps it whole.
  - Names are Verilog identifiers and no keyword of Verilog
    (IEEE 1364-2005, compared with letter case); a parameter
    or port name appears once (compared without letter case).
    The reader refuses anything else, also an expression that
    names a parameter that is missing or `fixed`.
- The top: `TOP=<module>`, a module or entity that a design
  file of the run defines (a module of the code read in place
  or of `DEPS` gives no file); without it the top that Vivado
  finds among the design files of the run alone (`find_top`):
  the only module or entity that none of them instantiates. A
  package of the run beside the top is no candidate; a run
  with a package alone gives no file (measured). Both ways
  also take a top that needs the code read in place: a macro
  or a function of its headers in a port width, a package of
  it in the header of the module or entity, an instance of one
  of its modules (measured). A VHDL entity is written under
  the name it declares, also when `TOP` gives it in another
  letter case.
  `TOP` and `DEPS` come from the make command line only, like
  `NAME`, and are used by a run on the whole IP directory only.
- SystemVerilog or Verilog top: the tool elaborates
  (`synth_design -rtl`) a generated module that instantiates
  the top; the ports and the parameters are those of that
  instance. It elaborates again with two test values of each
  parameter (one for a 1-bit parameter); a parameter is
  `fixed` when such an elaboration fails or a port changes its
  direction, width, or element counts, else `open`. VHDL top:
  the generics and the width expressions come from the IP
  packager (`ipx::infer_core`), checked at the defaults; when
  the packager cannot read the top, the top has a port of an
  array type, or the result of the packager differs from the
  elaboration (another entity, other ports, or other bounds of
  a port without a width expression, for example a port
  `integer range 0 to G`, which the packager gives 32 bits),
  the generics are measured as for a SystemVerilog top (an
  `[INFO]` line says so); a generic that Vivado shows there as
  a vector, of an `unsigned` or an enumeration type for
  example, is a `vector` (the bits; the position of the
  literal), which a Verilog wrapper passes on (measured with
  Vivado synthesis; the Vivado simulator NOT TESTED).
- What the tool reads in place (never copied, never into the
  file): the other language directory of the same IP; the
  shared code of `src/hdl/private/{v_src,vhd_src}/common/` and
  of `src/hdl/<kind>/{v_src,vhd_src}/<category>/common/` (the
  modules, and the directories of the headers as include
  directories), as far as they exist; a place with a symbolic
  link on the way or below is left out with an `[INFO]` line.
  For each entry of `DEPS="<category>/<name> ..."` the
  numbered results (and the directories of the headers) of
  `src/hdl/enc/{v_src,vhd_src}/<category>/<name>/` below the
  root that `common/scripts/private_root.sh` names, so that a
  top that instantiates another encrypted IP elaborates. An
  entry is a category of the list and a name of the rule of
  `NAME`; each of its numbered results and headers must be a
  regular file and a protected envelope, with no link on the
  way or below. A bad entry, an entry given twice, the IP
  itself, or an entry without a numbered result stops the run
  before any change. The elaboration takes the first part of
  the installation and compiles the files in the order of
  their dependencies (a package before the code that imports
  it).
- The file is moved with the results only when the reader
  accepts it, no non-blank line of a copy of the run or of a
  design file read in place appears in it, and the files of
  `DEPS` pass their checks again after the tool read them.
  When the tool writes no file (no top
  candidate, several, an elaboration that fails, a port that
  the file cannot hold) or fails, the results are moved all
  the same, one `[WARNING]` says why and what to give (`TOP=`,
  `DEPS=`), an earlier file stays and is named as possibly
  stale, and the exit status is 0. A file of that name in the
  destination is replaced only when the reader accepts it; a
  plain file, a directory, a link, or a file that the reader
  refuses there stops a run on the whole IP directory before
  any change (`enc_top.sh check` on it tells why). A run on a
  part does not read the top: one `[INFO]` line says that the
  file is left as it is, or that it does not exist yet. The
  removal of leftovers never removes it.
- Fixed parameters and hand edits: for each `fixed`
  parameter a `[WARNING]` line says why. When one changes
  port widths (a SystemVerilog or Verilog top), an `[INFO]`
  line asks for the hand edit: write the widths of those ports
  as expressions of it, set it to `open`, run
  `make encryption` on the whole IP directory again, then
  `make ip`. For the example above:

      param DW vector 32'd16 open
      port output arr_o (DW-1) 0 4
      port input d_i (DW-1) 0

  The next run takes over a port line whose bound is an
  expression, and the `open` state of a parameter, when every
  expression gives the measured bounds (of one element for a
  packed port, whose counts must be the measured ones) at the
  default and at both test values of each parameter that it
  names, and every port agrees at both test values of a
  parameter set `open`; an edit that fails is dropped with a
  `[WARNING]` that names the line. A VHDL top is always
  written new.
- Output and logs: the target passes on the `[INFO]` and
  `[WARNING]` lines of the tool, which name the top, its
  parameters, and its ports and nothing else of the design
  (each byte outside printable ASCII as `?`; the type of a
  VHDL generic that the wrapper cannot pass on is named only
  when it is a standard type of VHDL). The Vivado log of the
  elaboration, `local/logs/vivado/top_info_<time>_<pid>.log`,
  and its journal (`.jou`) name modules and files of the
  design and of the code read in place, also of the shared
  code below `src/hdl/private/`, which every run on the whole
  IP directory reads, whatever the kind of the IP. They stay
  local with the other logs of the target and are not opened
  by anyone who must not read that code, like the raw logs of
  `make lint` and `make sim`; the same holds for the
  temporary directory of Vivado of the run, which lies in the
  work directory and goes with it (a killed run can leave it
  there). The `[WARNING]` of a file that was not written
  names the log.
- Limits: a parameter whose name is a property of every cell
  in Vivado (for example `ID`, `NAME`, `TYPE`, in any letter
  case) is not found, nor is a string parameter with an empty
  default: the wrapper leaves their defaults. Whether a
  parameter changes a width is tested at two values only. The
  ports are in alphabetical order, and so are the parameters
  except those of a VHDL top read through the packager, which
  keep the order of the declaration. Real defaults are
  written as Vivado shows them (`2.500000`). A top or a port
  whose name holds a `$` or is escaped gets no file (the
  reader refuses such names). Packed ports: at most 3 outer
  dimensions and
  4096 elements in each; the order of the elements is checked
  at the defaults only. For a VHDL top the width expressions
  of the packager are checked at the defaults only, and
  VHDL-2008 is not set for the elaboration. A module of the
  IP that has the name of a module of the code read in place
  or of `DEPS` (which of the two Vivado then takes is NOT
  TESTED): give each module a name of its own. Unpacked array,
  interface, and struct ports, Vivado 2019.1 and 2025.2, a
  real IP, and a macOS host are NOT TESTED. A run on the
  whole IP directory takes 1 to 3 minutes more, longer with
  many parameters.
- `make test-enc-top` tests the reader (without Vivado) and,
  with Vivado, the tool: SystemVerilog tops with packed ports,
  top candidates and `TOP`, an encrypted dependency, VHDL tops
  through the packager and its fallback, and hand edits (about
  25 minutes; `common/scripts/test_enc_top.sh <part>` runs one
  of the parts reader, sv, cand, deps, vhdl, edit). `make
  test-encryption` tests how the target carries the file, with
  a stand-in for the tool and, with Vivado, end to end.

### Encrypted Files in the Vivado Simulator

Measured with Vivado 2023.1 on a small fixture: a plain
testbench `tb`, a plain wrapper in it (`u_wrap`), an encrypted
module in the wrapper (`u_top`), and an encrypted submodule in
that module (`u_sec_sub`).

![The Vivado simulator with an encrypted module and submodule below a plain wrapper](common/rules/images/hdl_encryption_xsim.png)

- The simulator shows nothing of an encrypted module. The Scope
  window and `get_scopes` list the testbench and the wrapper
  only; `add_wave -r /` and `log_wave -r /` take the signals of
  those two; a path into an encrypted instance is refused, also
  when it is correct (`add_wave`: "Nothing was found", the red
  line in the console of the figure; `get_value`: "No such HDL
  object").
- The names inside an encrypted module (signals, instances,
  functions) are in no file that the compilation and the
  simulation write. The name of an encrypted module and the
  name of a file that it includes are (logs, library, waveform
  database).
- A testbench reads a signal inside an encrypted module through
  a hierarchical reference when its author knows the names of
  the instances and of the signal:

      wire [3:0] peek_sub_cnt = tb.u_wrap.u_top.u_sec_sub.sec_sub_cnt;

  `peek_sub_cnt` is a signal of the testbench and is shown like
  any other (the lowest group of the figure: a register, a
  counter, and a flag of the encrypted submodule); `$display`
  of such a reference prints the value. A name that does not
  exist stops the elaboration ("is not declared under prefix");
  the tool suggests no name.
- So the author of an IP debugs its encrypted files with such
  references, and someone without the sources has to guess the
  names. The right `xilinx_enable_probing` of the key concerns
  debug probes in hardware, not these references. No setting of
  the key file that refuses them and keeps the simulation was
  found (`encrypt` refuses `control runtime_visibility =
  "false"`).
- `make test-encryption` checks the three statements on its own
  fixture (no scope of an encrypted module or VHDL entity, the
  refused path, the value through a hierarchical reference).
  A reference from a SystemVerilog testbench into a signal of
  an encrypted VHDL entity reads its value as well (measured
  with 2023.1; `make test-sim` checks it in `xsim-enc`, IP
  Simulation). NOT TESTED: writing through such a reference
  (`force`), `$dumpvars`, VPI, Vivado 2019.1 and 2025.2.

## System Build and Software

A system project (`projects/<project_name>/`) is built and run
with three targets. They are automated for Vivado and Vitis
Classic 2023.1 only.

```bash
cd projects/<project_name>
make bitstream        # block design, bitstream, hardware export
make vitis            # Vitis workspace: platform and applications
make run APP=<app>    # download over JTAG and start <app>
```

Settings (`vivado/config.tcl` of the project):

| Setting | Meaning |
|---|---|
| `APP_PROC` | Processor of the platform and the applications, for example `ps7_cortexa9_0` or `psu_cortexa53_0` |
| `APPS` | Applications; each name is a directory `src/app/<project_name>/<app>/` of the workspace (a letter, then letters, digits, `_`; not `common` and not the project name) |
| `APP_DRIVERS` | Driver sources that the applications compile: workspace paths `src/fw/<kind>/<category>/<ip_name>` (their `common/` and `standalone/`, or `standalone/src/` when it exists). Leave an IP out when its packaged IP carries the driver: the platform builds that one |

Files of the project that the targets use:

| File | Use |
|---|---|
| `vivado/bd.tcl` | Required by `make bitstream`: creates exactly one block design with at least one cell. It is sourced once, when the project has no block design yet. Its last command must not give the value 1, 2, or 3: scripts of `write_bd_tcl` return these values on an error, and the target stops |
| `vivado/bsp.tcl` | Optional: sourced by `make vitis` after the platform was created and before it is generated (`bsp config`, `bsp setlib`). NOT TESTED with the tool |
| `vivado/run_<app>.tcl` | Optional: sourced by `make run` after the application was started (for example to read results over JTAG) |
| `src/app/<project_name>/<app>/lscript.ld` | Optional linker script of the application |
| `src/app/<project_name>/common/` | Optional sources shared by every application |

- `make bitstream` creates the Vivado project when it does not
  exist (as `make vivado-project` does), registers
  `ip/hanaesori/<ver>/` as the IP repository, sources
  `vivado/bd.tcl`, validates the block design, makes its
  wrapper the top, runs synthesis and implementation up to the
  bitstream (`FPGA_BUILD_JOBS` runs, `VIVADO_MAX_THREADS`
  threads), prints the worst setup and hold slack, and writes
  `<project_name>.xsa` with the bitstream into
  `vivado/build/<ver>/<BOARD>/`. An existing project is
  continued, never recreated: remove the build directory to
  build from the start. The target does not fail on negative
  slack: read the `TIMING:` line. It stops for a Vivado
  version other than 2023.1. The hardware export is written
  when the runs ran, when it is missing, and when it is
  older than the bitstream; a run that builds nothing keeps
  it, because every export differs from the one before (it
  holds the time it was written).
- A run that stops in the block design step (a cell whose IP
  is not released yet, an error of `vivado/bd.tcl`, a failed
  validation) leaves a block design without its wrapper in
  the project. The next `make bitstream` refuses such a
  project: remove the build directory and run it again. When
  `ip/hanaesori/<ver>/` does not exist, the target says that
  no released IP is registered.
- `VIVADO_MAX_THREADS` limits the threads of the session and
  of the runs it starts: Vivado writes the value into the
  scripts of the runs (measured with the value 3: synthesis,
  the out-of-context runs, and implementation reported 3).
- `make vitis` needs that hardware export. It creates the
  workspace `<project_name>.sdk/` beside it: one platform with
  a standalone domain on `APP_PROC`, and one application per
  name of `APPS`. Sources are linked into the applications, not
  copied. An existing workspace is never overwritten: remove
  `<project_name>.sdk/` to create it again, also after a run
  that failed (it leaves the workspace) and after
  `make bitstream` wrote a new hardware export. The ELF of an
  application is `<project_name>.sdk/<app>/Debug/<app>.elf`.
- The links are made file by file when the workspace is
  created: a source file added later needs a new workspace,
  and of two files with one name in the linked directories
  (and the application template) the one linked last is
  used. `APPS` names each application once, and no
  application has the name `<app>_system` of another one's
  system project. No symbolic link may lie on the way to the
  application directories or to the driver sources of
  `APP_DRIVERS`; links inside those directories are not
  checked.
- `make run APP=<app>` programs the bitstream of the platform,
  initializes the processing system, and downloads and starts
  the application; the board is connected over JTAG to this
  machine. Zynq-7000 (`ps7_cortexa9_*`): `ps7_init`. Zynq
  UltraScale+ (`psu_cortexa53_*`): JTAG boot mode, then the
  FSBL of the platform (the PMU firmware is not loaded). The
  application is left running. Bitstream, hardware
  description, and initialization are those of the platform,
  as `make vitis` took them: the target stops when the
  hardware export in the build directory differs from the
  platform's. It expects exactly one board on the JTAG
  cables of this machine: with several boards the targets
  are not told apart (NOT IMPLEMENTED).
- The software tool is taken from `local/env.sh`
  (`ENABLE_SW_TOOL=1`, `SW_TOOL=vitis_classic`,
  `SW_TOOL_VERSION=2023.1`, `SW_TOOL_ROOT`; `VIVADO_VERSION`
  must be the same version). Without an X display the tool is
  started through `xvfb-run`.
- Verified with Vivado and Vitis 2023.1 on a small design (a
  processing system and one packaged AXI4-Lite IP with a
  driver): `make bitstream` and `make vitis` for `zedboard`
  and `kv260`, both with `BOARD_MODE board_part`; for
  `zedboard` also a rerun of a finished and of an unfinished
  project, and a workspace with two applications, shared
  sources, a driver of `APP_DRIVERS`, and a linker script.
  NOT TESTED:
  `make run` on a board (both families), `BOARD_MODE part`,
  other boards, `vivado/bsp.tcl`, more than one processor.
- NOT IMPLEMENTED: Versal, MicroBlaze and Cortex-R5
  applications, Xilinx SDK (Vivado 2019.1), Vitis Unified
  (2025.2), boot images, Linux and PYNQ images.
- `make test-project-flow` checks the targets, the tool
  wrapper, and the decisions and command sequences of the
  three scripts with stand-ins for the tools (the scripts run
  in `tclsh`; without it those rows are NOT TESTED). The
  tools themselves are not part of it: project creation, the
  block design, the runs, the platform, the applications,
  and the download.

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
  not a general personal-data scan. The pre-commit hook runs
  the same check on the staged content of a direct
  `git commit` (see Git Workflow, Rules enforced).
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

make git-hooks-install   # Activate the hooks (main protection, commit checks)
make git-hooks-status    # Expect "Hook Status: ACTIVE"
```

The hooks (`common/hooks/`: `pre-commit`, `commit-msg`,
`pre-push`) are activated through `core.hooksPath` in the
repository configuration: once per clone. Linked worktrees
share that setting, and each working tree runs the hooks of
its own checkout (a working tree on an older commit runs the
older hooks).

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
  followed by `: `. The commit-msg hook checks the subject of
  every commit that runs it (`git commit`, `git merge`; see
  the limits under Source Tree), merge messages included: the
  first line of the message that is not blank must follow
  the convention (blank: space, tab, and CR only, bytewise in
  any locale). Comment lines count as text: a message
  whose first line that is not blank is a comment line is
  refused, also where the editor would have removed it, and
  with `core.commentChar` set to a letter a subject that git
  removes as a comment line passes the hook (limit).
- The commit checks below are one implementation
  (`common/scripts/git_workflow.sh`), run twice: by
  `make git-commit` on the working tree before it stages all
  changes (`git add -A`), and by the pre-commit hook on what
  the commit will hold: the paths that differ between HEAD
  and the index that git gives the hook (also for
  `git commit -a` and `git commit <path>`), with their staged
  content, never the working-tree file. A refusal prints the
  same message in both. The hook also refuses a commit when
  the index does not hold the root `.gitignore`, an upload
  list, the category list, the checks themselves
  (`common/scripts/git_workflow.sh`, `upload_list.sh`,
  `hdl_categories.sh`), or a hook file with the same bytes as
  the working tree (the checks and the hook files as regular
  files in both: a symbolic link is refused, also one in
  both; `make git-commit` refuses such a link of the working
  tree before it stages anything), so that the commit
  carries what the checks read and the checks that ran
  (the cost: a direct
  commit is refused while one of these files has changes
  that are not staged), when an attribute in the index gives
  the root `.gitignore` a `filter` or a
  `working-tree-encoding`, and
  when the checks cannot run (the script is missing or not
  executable, a staged path or file cannot be read). A commit
  with nothing staged against HEAD (`--allow-empty`, a
  message-only amend) has nothing to check. The rule that a
  commit is made on `develop/develop_YYYYMMDD` stays in
  `make git-commit`; the hook refuses `main` only, in any
  letter case: a branch named `Main` or `MAIN` is refused
  also where it is another branch (on a file system that
  ignores letter case it is the ref of `main`; NOT TESTED on
  macOS).
- `git-commit` refuses files that must not be tracked,
  such as `local/`, license, key, and log files, also when
  the commit deletes one: a tracked file of this kind cannot
  be untracked by a checked commit, with `make git-commit`
  or with the hook (limit, as before).
- `git-commit` refuses a commit that deletes a hook file
  (`common/hooks/pre-commit`, `commit-msg`, `pre-push`) or
  changes one into anything other than an executable regular
  file: git skips a hook that is not executable, and the
  commit would carry that mode to every later checkout.
  `make git-commit` and each hook that runs also refuse a
  commit while one of these files in the working tree is
  missing, not a regular file, or not executable (restore
  the file or run `make git-hooks-install`, which only sets
  the executable bit and refuses a hook file that is missing
  or not a regular file). `make git-hooks-status` shows a
  hook file that is missing, not a regular file (a symbolic
  link included; for these two it says to restore the file),
  or not executable, by the same test.
- `git-commit` refuses a path that the commit adds or changes
  and that differs only in ASCII letter case from the root
  `.gitignore`, an upload list, the category list, one of the
  three scripts, or a hook file (for example
  `common/scripts/GIT_WORKFLOW.sh` or
  `common/hooks/Pre-commit`): a file system that ignores
  letter case takes it for that file. Deleting such a path is
  allowed.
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
  other than the root one that holds a `!` line (one that is
  not a regular file, a symbolic link for example, counts as
  one); (3) a file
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
  `<category>` is a name of `common/scripts/hdl_categories.conf`.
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
  refusal). Both print this notice: `make git-commit` before
  it commits, and the pre-commit hook, on stderr, for a
  direct `git commit` (not again for the commit of
  `make git-commit`, which passes the digest of its staged
  paths to its hook in `RTL_GIT_NOTICES_SHOWN`: an internal
  variable, not an interface; another value prints the
  notice, and no value skips a check).
- `git-commit` refuses HDL files with an `Engineer` line
  that is not `<engineer>`
  (detected forms and limits: see RTL File Headers).
- Do not bypass the hooks with `--no-verify` or the other
  forms that run the hooks of another directory or none (they
  skip the commit checks of the hooks; the list: Source
  Tree, limits).

### Regression test

```bash
make git-test
```

Runs the Git targets and hooks in a temporary repository
with a local bare remote. The workspace repository and its
remotes are not touched.
