#!/usr/bin/env python3
"""p240check.py <480i.ppm> <240p.ppm>: tile core bench pictures of one frame (tb_core -ta, and -ta -p240, which
shows each line twice). Each 240p line should be close to the average of the two 480i lines it stands for; a line
that takes half its colour from outside its picture (texel rows above a primitive's) stands out from it. Prints the
lines whose mean difference is far above the picture's typical one, and the worst 10-pixel stretch in each."""
import sys


def ppm(path):
    d = open(path, 'rb').read()
    parts, i = [], 0
    while len(parts) < 4:
        while d[i:i + 1].isspace():
            i += 1
        j = i
        while not d[j:j + 1].isspace():
            j += 1
        parts.append(d[i:j]); i = j
    w, h = int(parts[1]), int(parts[2])
    return w, h, d[i + 1:]


w, h, a = ppm(sys.argv[1])
_, _, b = ppm(sys.argv[2])
row = w * 3
lines = []
for n in range(h // 2):
    r0, r1, p = a[2 * n * row:(2 * n + 1) * row], a[(2 * n + 1) * row:(2 * n + 2) * row], b[2 * n * row:(2 * n + 1) * row]
    dev = [abs(p[k] - (r0[k] + r1[k]) / 2) for k in range(row)]
    worst = max(sum(dev[x * 3:(x + 10) * 3]) / 30 for x in range(0, w - 10, 5))
    lines.append((sum(dev) / row, worst, n))
typ = sorted(l[0] for l in lines)[len(lines) // 2]
bad = [l for l in lines if l[1] > 40]
print('typical line difference %.1f; lines with a 10-pixel stretch over 40 off: %d %s' % (
    typ, len(bad), ' '.join('%d(%.0f)' % (n, wv) for _, wv, n in sorted(bad, key=lambda l: -l[1])[:8])))
