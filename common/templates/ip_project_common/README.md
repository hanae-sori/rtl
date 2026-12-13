# @NAME@

## Overview

Shared project of the category `@CATEGORY@` (kind `@KIND@`): the
modules that several IPs of this category use. Their sources are in
the workspace `src/hdl/@KIND@/v_src/@CATEGORY@/@NAME@/` (headers in
its `include/`) and `src/hdl/@KIND@/vhd_src/@CATEGORY@/@NAME@/`.
This project is not one IP: it is not packaged or released.

| Module | Documents | Testbench | Summaries |
|---|---|---|---|
| TBD | `docs/<module>/` | `src/tb/<module>/` | `reports/lint/<module>.md`, `reports/sim/<module>.md` |

## Build

```bash
make help                     # Show available targets
make lint HDL_TOP=<module>    # Verilator lint of HDL_FILES_<module>
make sim HDL_TOP=<module>     # Simulation of the module
```

## Verification

TBD
