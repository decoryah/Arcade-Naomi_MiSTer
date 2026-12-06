#!/usr/bin/env python3
"""mkfsca.py <flycast>/core/hw/sh4/fsca-table.h <out.bin>: the SH-4's FSCA table for the core.

FSCA FPUL,DRn gives sin and cos of FPUL[15:0] * 2pi / 65536. Flycast answers it from a table measured on an SH-4
(fsca-table.h: 0x8000 sine values over half a period); the other half is the same values negated, and the cosine is
the sine a quarter period on (Flycast, sh4_rom.cpp). The table is not symmetric about the quarter period, so all of
it is kept.

This writes the whole period as the core reads it: 0x10000 little-endian 32-bit floats, entry i = sin(i), 256 KB.
The core reads FSCA's sine at entry FPUL[15:0] and its cosine at entry (FPUL + 0x4000) & 0xFFFF, through its data
bus at physical 0x18000000 (rtl/sh4/int_pipe.sv, FSCA_BASE), where the system puts this file (in DDR3).

The table comes from Flycast's source (GPL-2.0), so it is built from a local Flycast checkout and never committed.
"""
import re
import struct
import sys

src, out = sys.argv[1], sys.argv[2]
vals = [int(x, 16) for x in re.findall(r'0x([0-9A-Fa-f]{8})', open(src).read())]
if len(vals) != 0x8000:
    sys.exit('%s: %d values, expected 32768' % (src, len(vals)))
table = vals + [v ^ 0x80000000 for v in vals]   # the second half negated (float negation: the sign bit, -0 too)
with open(out, 'wb') as f:
    f.write(struct.pack('<65536I', *table))
print('%s: 65536 entries, sin(0x4000) = %08X, sin(0x8000) = %08X' % (out, table[0x4000], table[0x8000]))
