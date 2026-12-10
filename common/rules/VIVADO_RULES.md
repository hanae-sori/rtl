# Vivado Rules

## Supported Versions

| Vivado | SW Tool | Role |
|---|---|---|
| 2019.1 | Xilinx SDK | Compatibility target |
| 2023.1 | Vitis Classic | Reference version |
| 2025.2 | Vitis Unified IDE | Compatibility target |

- The supported list is defined in common/tcl/rtl_common.tcl.
- Unsupported Vivado versions stop with an error.
- Directory and file names never hold the dot of a version:
  `<ver>` below is the version with `.` replaced by `_`
  (2019_1, 2023_1, 2025_2). It is used in
  `vivado/build/<ver>/`, `vivado/compat/<ver>.tcl`, and
  `ip/hanaesori/<ver>/`. Tool
  versions as values (`VIVADO_VERSION`, Tcl comparisons) keep
  the dot.
- Record verification status per project in
  docs/COMPATIBILITY.md. Use NOT TESTED until a version is
  actually verified.

## Version Compatibility Structure

- vivado/config.tcl: Version-independent project settings.
- vivado/compat/<ver>.tcl: Version-specific overrides
  (IP core versions, command differences). Sourced after
  vivado/config.tcl. A missing file for the running version
  stops with an error.
- Keep one authoritative RTL source for all versions.

## Build Directory Layout

    vivado/build/<ver>/<TARGET>/

- TARGET: BOARD for system projects, FPGA_PART for IP
  projects.
- Contents:
  - <PROJECT_NAME>.xpr: Generated Vivado project.
  - <PROJECT_NAME>.xsa: HW export (Vivado 2019.2 and later).
  - <PROJECT_NAME>.hdf: HW export (Vivado 2019.1).
  - <PROJECT_NAME>.sdk/: SDK/Vitis workspace. The same name
    is used for SDK, Vitis Classic, and Vitis Unified.
- vivado/build/ is generated and never committed.
- make vivado-project never overwrites an existing project.
  Remove the build directory manually to recreate it.

## SDK/Vitis

- Do not create vitis/, sw/, or vivado/sw/ directories.
- Keep driver sources in the workspace
  `src/fw/<kind>/<category>/<ip_name>/`
  (the standalone driver for SDK/Vitis in its `standalone/`,
  the register definitions in `common/`)
  and application sources in `src/app/<project_name>/`; a
  project's own src/drivers/ (IP project) and src/app/
  (system project) hold only files of that project (see
  DESIGN_RULES.md, Source Tree).
- Generate workspaces only inside the build directory.
- Implement SDK/Vitis automation in common/make,
  common/tcl, and common/scripts.
- System flow of a system project (automated for Vivado and
  Vitis Classic 2023.1 only): make bitstream (block design
  from vivado/bd.tcl, bitstream, hardware export), make vitis
  (workspace with one platform and the applications of APPS),
  make run APP=<app> (download over JTAG). Settings in
  vivado/config.tcl: APP_PROC, APPS, APP_DRIVERS. Sources are
  linked into the workspace, never copied. xsct runs only
  through common/scripts/run_xsct.sh. An existing project is
  continued and an existing workspace is never overwritten.
  Details and limits: README.md, System Build and Software.
- NOT IMPLEMENTED: Xilinx SDK (2019.1), Vitis Unified
  (2025.2), Versal, MicroBlaze, Linux and PYNQ images.

## Boards

- Board settings: boards/<vendor>/<board>/config.tcl
  (FPGA_PART, BOARD_PART, BOARD_CONNECTIONS, BOARD_PRESETS).
  A board name is used once, whatever its vendor (checked by
  make test-generator). The boards, their board files, and
  their constraint files: boards/README.md.
- BOARD_PART names one version of the board files (Vivado
  2023.1). BOARD_CONNECTIONS is empty except for a board with
  a companion board (a SOM on a carrier card): it is set as
  the project's board_connections. BOARD_PRESETS is reserved.
- Project BOARD_MODE (vivado/config.tcl):
  - part: FPGA part only (default).
  - board_part: Board part and presets. Requires a non-empty
    BOARD_PART and its board files: in the Vivado
    installation, in the user's board store (Vivado Store), or
    in the board's board_files/ directory. The project flow
    adds the last two to the board repository paths.
- Vendor files of a board (constraint files, board files,
  schematics, archives) are tracked only when their licence
  allows redistribution and the root .gitignore names them;
  the others stay local (boards/README.md).

## Shared Build System

- Project Makefiles define PROJECT_NAME and include
  common/make/ip.mk or common/make/project.mk.
- Shared Make rules: common/make/.
- Shared Vivado Tcl functions: common/tcl/.
- Shared shell scripts: common/scripts/.
- Do not copy shared logic into projects.
- Execute Vivado only through common/scripts/run_vivado.sh.
