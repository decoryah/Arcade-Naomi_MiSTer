#!/usr/bin/env python3
"""vram2png.py vram.bin [sof stride lines out.png]: VRAM as tb_aw.cpp -dumpvram writes it (8 MB, 64-bit path layout).
Without more arguments: lists the 1280-byte rows of the 32-bit path's view that are not one value throughout (where
something was drawn). With them: an RGB565 picture of `lines` rows of 640 pixels from 32-bit address `sof`, `stride`
bytes apart."""
import sys, zlib, struct
v = open(sys.argv[1], 'rb').read()

def view32(o):
    o &= 0x7FFFFF
    return (o & 3) | ((o & 0x3FFFFC) << 1) | (((o >> 22) & 1) << 2)

def rd16(o):
    p = view32(o)
    return v[p] | (v[p + 1] << 8)

if len(sys.argv) < 3:
    runs = []
    for row in range(0x800000 // 1280):
        b = row * 1280
        vals = set(rd16(b + 2 * x) for x in range(0, 640, 8))
        if len(vals) > 1:
            if runs and runs[-1][1] == row - 1: runs[-1][1] = row
            else: runs.append([row, row])
    for a, b in runs: print('rows %5d..%5d  (32-bit address %06X..%06X)' % (a, b, a * 1280, b * 1280 + 1279))
    sys.exit(0)
sof, stride, lines = int(sys.argv[2], 0), int(sys.argv[3], 0), int(sys.argv[4], 0)
raw = bytearray()
for y in range(lines):
    raw.append(0)
    for x in range(640):
        p = rd16(sof + y * stride + 2 * x)
        r, g, b = (p >> 11) & 31, (p >> 5) & 63, p & 31
        raw += bytes(((r << 3) | (r >> 2), (g << 2) | (g >> 4), (b << 3) | (b >> 2)))
def chunk(t, b): return struct.pack('>I', len(b)) + t + b + struct.pack('>I', zlib.crc32(t + b) & 0xffffffff)
open(sys.argv[5], 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 640, lines, 8, 2, 0, 0, 0)) +
                              chunk(b'IDAT', zlib.compress(bytes(raw), 6)) + chunk(b'IEND', b''))
