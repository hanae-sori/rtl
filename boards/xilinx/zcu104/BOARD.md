# ZCU104

| Item | Value |
|---|---|
| `BOARD` | `zcu104` |
| FPGA part | `xczu7ev-ffvc1156-2-e` (Zynq UltraScale+) |
| Board part | `xilinx.com:zcu104:part0:1.1` |
| Board files | Vivado 2023.1 installation, file version 1.1 |
| Presets | PS preset of the board files, applied by Vivado in `board_part` mode |

## Local files (not tracked)

AMD downloads under a design licence (AMD account); see
`boards/README.md`, Constraint files.

| File | Archive (inside `zcu104-schematic-xtp484_cluster.zip`) |
|---|---|
| `constraints/zcu104_Rev1.0_U1_01302018.xdc`, `readme.txt` | `zcu104-xdc-rdf0438.zip` |
| `docs/schematic/` (schematic, PDF) | `zcu104-schematic-xtp484.zip` |
| `docs/bom/` (bill of materials) | `zcu104-bom-rdf0437.zip` |

The schematic source archive (`zcu104-schematic-source-rdf0436.zip`)
is not unpacked. Most constraint lines of the file are active
(not commented out): copy the lines a design needs.

## Status

Vivado 2023.1, 2026-12-10: board part found and its part equal
to `FPGA_PART`; project created in `board_part` mode
(`make vivado-project`). NOT TESTED: the preset in a block
design, Vivado 2019.1 and 2025.2 (their board file versions
may differ), the pin values on the board.
