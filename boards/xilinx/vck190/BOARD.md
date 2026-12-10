# VCK190

| Item | Value |
|---|---|
| `BOARD` | `vck190` |
| FPGA part | `xcvc1902-vsva2197-2MP-e-S` (Versal AI Core, production board) |
| Board part | `xilinx.com:vck190:part0:3.2` |
| Board files | Vivado 2023.1 installation, production board, file version 3.2 |
| Presets | CIPS preset of the board files, applied by Vivado in `board_part` mode |

## Local files (not tracked)

AMD downloads under a design licence (AMD account); see
`boards/README.md`, Constraint files.

| File | Archive (inside `vck190-schematic-xtp610_cluster.zip`) |
|---|---|
| `constraints/vck190-xdc-rdf0571.xdc` | `vck190-xdc-rdf0571.zip` |
| `docs/schematic/` (schematic, PDF) | `vck190-schematic-xtp610.zip` |
| `docs/bom/` (bill of materials) | `vck190-bom-rdf0570.zip` |

The schematic source archive (`vck190-schematic-source-rdf0569.zip`)
is not unpacked. Most constraint lines of the file are active
(not commented out): copy the lines a design needs.

## Status

Vivado 2023.1, 2026-12-10: board part found and its part equal
to `FPGA_PART`; project created in `board_part` mode
(`make vivado-project`). NOT TESTED: the preset in a block
design, Vivado 2025.2 (the board is not supported by Vivado
2019.1), the pin values on the board.
