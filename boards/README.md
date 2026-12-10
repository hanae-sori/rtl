# Boards

Board settings for system projects (`make project NAME=<name>
BOARD=<board>`), sorted by vendor:

    boards/<vendor>/<board>/
    ├── config.tcl      # FPGA_PART, BOARD_PART, BOARD_CONNECTIONS
    ├── BOARD.md        # sources, versions, local files, status
    ├── constraints/    # master constraint file (pin list)
    ├── board_files/    # board files kept with the board, if any
    ├── docs/           # schematic, bill of materials
    ├── bd/             # reserved (block design Tcl)
    └── presets/        # reserved (preset Tcl)

| Board (`BOARD`) | Vendor directory | FPGA part | Board part |
|---|---|---|---|
| `zedboard` | `avnet/` | `xc7z020clg484-1` | `avnet.com:zedboard:part0:1.4` |
| `arty-a7-100` | `digilent/` | `xc7a100tcsg324-1` | `digilentinc.com:arty-a7-100:part0:1.1` |
| `kv260` | `xilinx/` | `xck26-sfvc784-2LV-c` | `xilinx.com:kv260_som:part0:1.4` and the carrier card |
| `zcu102` | `xilinx/` | `xczu9eg-ffvb1156-2-e` | `xilinx.com:zcu102:part0:3.4` |
| `zcu104` | `xilinx/` | `xczu7ev-ffvc1156-2-e` | `xilinx.com:zcu104:part0:1.1` |
| `vck190` | `xilinx/` | `xcvc1902-vsva2197-2MP-e-S` | `xilinx.com:vck190:part0:3.2` |

A board name is used once, whatever its vendor
(`make test-generator` checks it). The board part versions are
those of Vivado 2023.1; other Vivado versions are NOT TESTED.

## What is uploaded

Vendor material comes under the terms of its vendor. Only
files whose licence allows redistribution are tracked in this
repository; everything else stays on the machine and is
ignored by git (root `.gitignore`, Board Vendor Material):

| Material | Tracked | Reason |
|---|---|---|
| `config.tcl`, `BOARD.md` | Yes | Written for this workspace |
| Arty A7-100 master constraint file and board files | Yes | Digilent, MIT licence (licence files beside them) |
| ZedBoard master constraint file | No | The file carries an Avnet notice that does not allow publication |
| ZedBoard board files | No | No licence statement in the Avnet repository |
| ZCU102, ZCU104, VCK190, K26 and KV260 constraint files, schematics, bills of materials | No | AMD downloads under a design licence, marked confidential and proprietary |
| Downloaded archives (`*.zip` below `boards/`) | No | As their content |

Below `boards/` git ignores everything except
`boards/README.md`, the `config.tcl` and `BOARD.md` of a
board, the `.gitkeep` files, and the files named in the root
`.gitignore`. So a vendor file is ignored wherever it is put
below `boards/`. To track another file, name it in the root
`.gitignore`: a file written for this workspace below `bd/`
or `presets/` when it is added, a vendor file only after
checking its licence.

## Board files

`make vivado-project` in `board_part` mode (`BOARD_MODE` in the
project's `vivado/config.tcl`) looks for the board part in:

1. the Vivado installation (the Xilinx boards of the table),
2. the user's board store, where the Vivado Store puts
   downloaded boards (a batch run does not search it by itself;
   the project flow adds it),
3. `boards/<vendor>/<board>/board_files/`, when it exists.

It stops with "Board part not installed" when the part is in
none of them.

| Board | Board files | Where to get them |
|---|---|---|
| `zcu102`, `zcu104`, `vck190`, `kv260` | Vivado installation | Installed with Vivado 2023.1 |
| `zedboard` | Avnet, file version 1.4 | Vivado: Tools > Vivado Store > Boards, install "ZedBoard" of Avnet. Source: <https://github.com/Xilinx/XilinxBoardStore> (one branch per Vivado version); Avnet's own repository: <https://github.com/Avnet/bdf> |
| `arty-a7-100` | Digilent, file version 1.1, in `board_files/` | Tracked here. Source: <https://github.com/Digilent/vivado-boards> (`new/board_files/arty-a7-100/E.0/1.1/`) |

A board from the Vivado Store is installed per user and per
Vivado version, so it is installed again on every machine.

## Constraint files

The master constraint files list every pin of a board. They are
templates: copy the lines a design needs into the project's
`src/constraints/` and rename the ports; do not add a master
file to a project as it is (the files of the AMD boards have
many active constraint lines).

| Board | File below `constraints/` | Download |
|---|---|---|
| `arty-a7-100` | `Arty-A7-100-Master.xdc` (tracked) | <https://github.com/Digilent/digilent-xdc> |
| `zedboard` | `Zedboard-Master.xdc` | <https://github.com/Digilent/digilent-xdc> |
| `zcu102` | `zcu102_Rev1.0_U1_09152016.xdc` | `zcu102-xdc-rdf0405.zip`, <https://www.amd.com/en/products/adaptive-socs-and-fpgas/evaluation-boards/ek-u1-zcu102-g.html> |
| `zcu104` | `zcu104_Rev1.0_U1_01302018.xdc` | `zcu104-xdc-rdf0438.zip`, <https://www.amd.com/en/products/adaptive-socs-and-fpgas/evaluation-boards/zcu104.html> |
| `vck190` | `vck190-xdc-rdf0571.xdc` | `vck190-xdc-rdf0571.zip`, <https://www.amd.com/en/products/adaptive-socs-and-fpgas/evaluation-boards/vck190.html> |
| `kv260` | `K26_SOM/Kria_K26_SOM_Rev1.xdc`, `KV_Carrier_Card/Kria_KV_CarrierCard_Rev1.xdc` | `xtp685-kria-k26-som-xdc.zip`, `xtp686-kria-k26-carrier-card-xdc.zip`, <https://www.amd.com/en/products/system-on-modules/kria/k26/kv260-vision-starter-kit.html> |

The AMD downloads need an AMD account and the acceptance of
the design licence. On the product page open Documentation
and select "Board Files"; the constraint archive of ZCU102,
ZCU104, and VCK190 is also inside the schematic archive
(`<board>-schematic-xtp*_cluster.zip`), which holds the
schematic and the bill of materials too
(`docs/schematic/`, `docs/bom/`).

Unpack an archive into the directory named in the table
(`unzip <archive> -d constraints` in the board directory). The
files are local: a new clone has none of them, and removing a
working tree removes them.

## Adding a board

1. Create `boards/<vendor>/<board>/` like an existing one; the
   board name holds letters, digits, `_`, and `-`.
2. Set `FPGA_PART` and `BOARD_PART` in `config.tcl`
   (`BOARD_CONNECTIONS` only for a board with a companion
   board, such as a SOM on a carrier card).
3. Write `BOARD.md`, add the board to the tables above, and
   run `make tree`.
4. Check the licence of every vendor file before it is tracked.
