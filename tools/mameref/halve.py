"""halve.py <mode> <src dir> <out dir>: 240p pictures made from 480-line ones, each output line shown twice.
mode even: the even lines (what drawing one field every frame gives); mode avg: each line pair averaged (the ideal
a 240p picture of a 480-line game approaches)."""
import os
import sys

mode, src, out = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(out, exist_ok=True)
for name in sorted(os.listdir(src)):
    if not name.endswith('.ppm'):
        continue
    d = open(os.path.join(src, name), 'rb').read()
    parts = d.split(b'\n', 3)
    w, h = map(int, parts[1].split())
    px = parts[3]
    row = 3 * w
    res = bytearray(len(px))
    for y in range(0, h, 2):
        a = px[y * row:(y + 1) * row]
        if mode == 'avg':
            b = px[(y + 1) * row:(y + 2) * row]
            a = bytes((a[i] + b[i] + 1) >> 1 for i in range(row))
        res[y * row:(y + 1) * row] = a
        res[(y + 1) * row:(y + 2) * row] = a
    with open(os.path.join(out, name), 'wb') as f:
        f.write(b'P6\n%d %d\n255\n' % (w, h) + bytes(res))
