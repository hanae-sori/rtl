# ZedBoard

| Item | Value |
|---|---|
| `BOARD` | `zedboard` |
| FPGA part | `xc7z020clg484-1` (Zynq-7000) |
| Board part | `avnet.com:zedboard:part0:1.4` |
| Board files | Avnet, file version 1.4, from the Vivado Store (not tracked) |
| Presets | PS7 preset of the board files, applied by Vivado in `board_part` mode |

## Board files

Install "ZedBoard" of Avnet from the Vivado Store (Tools >
Vivado Store > Boards); see `boards/README.md`, Board files.
Avnet's repository <https://github.com/Avnet/bdf> holds file
version 1.5 (seen 2026-12-09); the configuration here names
1.4, the version in the Vivado 2023.1 store. The repository
states no licence, so the board files are not copied here.

## Local files (not tracked)

| File | Source |
|---|---|
| `constraints/Zedboard-Master.xdc` | <https://github.com/Digilent/digilent-xdc> (`Zedboard-Master.xdc`) |

The constraint file was written by Avnet and carries a notice
that does not allow publication, so it stays local although
the repository that offers it is under the MIT licence. Most
of its lines are comments: remove the comment sign of the
pins a design uses.

## Status

Vivado 2023.1, 2026-12-10: board part found and its part equal
to `FPGA_PART`; project created in `board_part` mode
(`make vivado-project`). NOT TESTED: the preset in a block
design, Vivado 2019.1 and 2025.2, the pin values on the board.
