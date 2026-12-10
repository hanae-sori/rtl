# ZCU102

| Item | Value |
|---|---|
| `BOARD` | `zcu102` |
| FPGA part | `xczu9eg-ffvb1156-2-e` (Zynq UltraScale+) |
| Board part | `xilinx.com:zcu102:part0:3.4` |
| Board files | Vivado 2023.1 installation, file version 3.4 |
| Presets | PS preset of the board files, applied by Vivado in `board_part` mode |

## Local files (not tracked)

AMD downloads under a design licence (AMD account); see
`boards/README.md`, Constraint files.

| File | Archive (inside `zcu102-schematic-xtp454_cluster.zip`) |
|---|---|
| `constraints/zcu102_Rev1.0_U1_09152016.xdc`, `readme.txt` | `zcu102-xdc-rdf0405.zip` |
| `docs/schematic/` (schematic, PDF) | `zcu102-schematic-xtp454.zip` |
| `docs/bom/` (bill of materials) | `zcu102-bom-rdf0404.zip` |

The schematic source archive (`zcu102-schematic-source-rdf0403.zip`)
is not unpacked. Most constraint lines of the file are active
(not commented out): copy the lines a design needs.

## Status

Vivado 2023.1, 2026-12-10: board part found and its part equal
to `FPGA_PART`; project created in `board_part` mode
(`make vivado-project`). NOT TESTED: the preset in a block
design, Vivado 2019.1 and 2025.2 (their board file versions
may differ), the pin values on the board.
