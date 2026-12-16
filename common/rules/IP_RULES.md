# IP Rules

Packaging and release of reusable IP. Commands and limits:
`README.md`, IP Packaging.

## Kinds

| Kind | Packaging | Release |
|---|---|---|
| `private` | NOT IMPLEMENTED (`make encryption` fills the shared place `src/hdl/enc/<lang>/<category>/<name>/` of the main checkout; packaging from there does not exist); `make package` refuses it | Encrypted sources only |
| `import`, `ai` | `make package`: sources as they are | `make release`: local release, never uploaded |

- The shared project of a category
  (`ip_projects/<kind>/<category>/common/`) is not one IP:
  `make package` and `make release` refuse it.
- A package made by `make package` holds plain sources. It
  never holds a file of `src/hdl/private/`: an IP that needs
  shared private code (`rst_sync`, `rtl_defs.svh`) is not
  packaged this way.
- A release that is uploaded (its IP is named in
  `common/scripts/upload_releases.conf`) holds encrypted HDL
  only. `make release` refuses an IP of that list, and the
  name of an IP with a plain release is never added to it.

## Settings

`package/config.tcl` of the IP project, each value as one
plain `set` line:

    set IP_VENDOR  hanaesori
    set IP_LIBRARY ip
    set IP_NAME    <ip_name>
    set IP_VERSION <major>.<minor>

- VLNV: `<IP_VENDOR>:<IP_LIBRARY>:<IP_NAME>:<IP_VERSION>`.
  Keep it when an IP is released again; raise `IP_VERSION`
  for every release.
- Optional: `IP_DISPLAY_NAME`, `IP_DESCRIPTION`.
- Optional files: `package/core.tcl` (changes to the core
  after interface inference), `package/bd/bd.tcl`,
  `package/xgui/<IP_NAME>_v<major>_<minor>.tcl`.

## Package

- Design files: `HDL_TOP` and `HDL_FILES` of the project
  Makefile, the list that `make lint` checks. Run `make lint`
  before `make package`.
- Top: the plain Verilog wrapper `<ip_name>_wrapper.v` that
  `make ip ... STEP=wrapper` generates (`DESIGN_RULES.md`,
  Source Tree): `HDL_TOP := <ip_name>_wrapper`, and the file
  in `HDL_FILES` (`make ip` then takes the top of the wrapper
  from the wrapper itself). `make package` refuses an
  `HDL_FILES` that holds no file `<HDL_TOP>.v`.
- Headers: the `.vh` and `.svh` files directly in the IP's
  `include/`; Vivado packages those that the design includes.
- No symbolic links: not on the way to the IP's `include/`
  or driver directory, not as a header, not below the
  driver's `standalone/` and `common/`, not below the
  project's `package/`. A package holds only
  `component.xml`, the checked design files and headers
  (`src/`), the driver, the customization GUI, and
  `bd/bd.tcl`; `package/core.tcl` adds no files and keeps
  the VLNV. Two packaged files never have the same name.
- Device families: the family of the project's `FPGA_PART`;
  further families through `supported_families` in
  `package/core.tcl`.
- Interfaces: name the ports so that Vivado infers them (AXI:
  the Xilinx names, `DESIGN_RULES.md`, Naming).
- Driver: `src/fw/<kind>/<category>/<ip_name>/standalone/`
  with `data/` (`<ip_name>.mdd`, `<ip_name>.tcl`) and `src/`
  (C sources, `Makefile`) becomes
  `drivers/<IP_NAME>_v<major>_<minor>/`;
  `common/<ip_name>_regs.h` is copied into its `src/`.
- Output: `vivado/build/<ver>/<fpga_part>/package/` and the
  summary `reports/resource/PACKAGE.md`.

## Release

- Place: `ip/hanaesori/<ver>/<IP_NAME>_v<major>_<minor>/`
  (`<ver>`: Vivado version with `_` for the dot).
- Only with `ALLOW_IP_RELEASE=1` in `local/env.sh` and after
  the user asked for the release of that IP.
- A released version is never changed or overwritten.
- System projects take IP only from `ip/hanaesori/<ver>/`.
- Record the tool versions an IP was verified with in its
  `docs/COMPATIBILITY.md`.
