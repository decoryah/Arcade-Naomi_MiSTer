#!/usr/bin/env python3
"""mkquarter.py <out.hex>: the quarter-wave sine table of the core's FSCA unit (rtl/fsca_unit.sv).

1024 entries, entry k = round(sin(k * 2pi / 4096) * 2^30) as 31-bit hex, one per line ($readmemh). The unit
interpolates linearly between entries (16 FSCA angles a step), which is within about 2^-21 of the sine; the chip's own
FSCA is within about 2^-22. This is computed here, not taken from any emulator.
"""
import math
import sys

with open(sys.argv[1], 'w') as f:
    for k in range(1024):
        f.write('%08x\n' % round(math.sin(k * 2 * math.pi / 4096) * (1 << 30)))
