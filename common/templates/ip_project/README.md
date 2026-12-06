# @NAME@

## Overview

TBD

## Target Environment

| Item | Value |
|---|---|
| Vivado | 2023.1 (reference) |
| FPGA Part | @PART@ |

## Build

```bash
make help            # Show available targets
make info            # Show project settings and build paths
make vivado-project  # Create vivado/build/<ver>/<part>/@NAME@.xpr
make lint            # Verilator lint of HDL_FILES (reports/lint/)
```

## Verification

TBD
