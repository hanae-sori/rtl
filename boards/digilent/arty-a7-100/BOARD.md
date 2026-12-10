# Arty A7-100T

| Item | Value |
|---|---|
| `BOARD` | `arty-a7-100` |
| FPGA part | `xc7a100tcsg324-1` (Artix-7) |
| Board part | `digilentinc.com:arty-a7-100:part0:1.1` |
| Board files | Digilent, board revision E.0, file version 1.1, in `board_files/` (tracked) |
| Presets | IP presets of the board files (`preset.xml`, `mig.prj`), applied by Vivado in `board_part` mode |

## Tracked vendor files

| File | Source | Licence |
|---|---|---|
| `board_files/arty-a7-100/E.0/1.1/` | <https://github.com/Digilent/vivado-boards>, `new/board_files/arty-a7-100/E.0/1.1/` (commit `d8d43ed`, taken 2026-12-09) | MIT, `board_files/LICENSE-vivado-boards.txt` |
| `constraints/Arty-A7-100-Master.xdc` | <https://github.com/Digilent/digilent-xdc> (commit `c8644a9`, taken 2026-12-09) | MIT, `constraints/LICENSE-digilent-xdc.txt` |

The files are unchanged copies. The project flow adds
`board_files/` to the board repository paths, so the board
needs no installation in Vivado.

Every line of the constraint file is a comment: remove the
comment sign of the pins a design uses and rename the ports.
It covers board revisions D and E.

## Status

Vivado 2023.1, 2026-12-10: board part found through
`board_files/` and its part equal to `FPGA_PART`; project
created in `board_part` mode (`make vivado-project`).
NOT TESTED: the presets in a block design, Vivado 2019.1 and
2025.2, the pin values on the board.
