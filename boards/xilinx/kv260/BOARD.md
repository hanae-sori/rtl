# Kria KV260 Vision AI Starter Kit

| Item | Value |
|---|---|
| `BOARD` | `kv260` |
| FPGA part | `xck26-sfvc784-2LV-c` (K26 SOM, Zynq UltraScale+) |
| Board part | `xilinx.com:kv260_som:part0:1.4` |
| Board connection | `som240_1_connector xilinx.com:kv260_carrier:som240_1_connector:1.3` (carrier card) |
| Board files | Vivado 2023.1 installation: `kv260_som` 1.4, `kv260_carrier` 1.3 |
| Presets | PS preset of the board files, applied by Vivado in `board_part` mode |

The kit is a K26 SOM on the KV260 carrier card. The board part
is the SOM; `BOARD_CONNECTIONS` in `config.tcl` attaches the
carrier card, so the interfaces of both appear in the block
design.

## Local files (not tracked)

AMD downloads under a design licence (AMD account); see
`boards/README.md`, Constraint files.

| File | Archive |
|---|---|
| `constraints/K26_SOM/Kria_K26_SOM_Rev1.xdc`, `readme.txt` | `xtp685-kria-k26-som-xdc.zip` |
| `constraints/KV_Carrier_Card/Kria_KV_CarrierCard_Rev1.xdc`, `readme.txt` | `xtp686-kria-k26-carrier-card-xdc.zip` |

The SOM file maps the device pins to the SOM connector pins,
the carrier card file the connector pins to the functions of
the carrier card. Their lines are active unless commented
out: copy the lines a design needs.

## Status

Vivado 2023.1, 2026-12-10: board part found and its part equal
to `FPGA_PART`; project created in `board_part` mode with the
carrier card connection (`make vivado-project`; the project
holds the board connection). NOT TESTED: the preset and the
carrier card interfaces in a block design, Vivado 2025.2 (the
kit is not supported by Vivado 2019.1), the pin values on the
board.
