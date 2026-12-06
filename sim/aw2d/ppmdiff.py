"""ppmdiff.py <dir a> <dir b> [out dir]: compares the pictures of the same name in two directories.

Per picture: pixels that differ and pixels that differ by more than 16 in a channel; per game the sums. With an
output directory, a picture of where they differ (white: more than 16, grey: less) is written per frame that differs.
"""
import collections
import os
import sys


def read_ppm(path):
    d = open(path, 'rb').read()
    parts = d.split(b'\n', 3)
    w, h = map(int, parts[1].split())
    return w, h, parts[3]


def main():
    a, b = sys.argv[1], sys.argv[2]
    out = sys.argv[3] if len(sys.argv) > 3 else None
    games = collections.OrderedDict()
    for name in sorted(os.listdir(a)):
        if not name.endswith('.ppm') or not os.path.exists(os.path.join(b, name)):
            continue
        w, h, pa = read_ppm(os.path.join(a, name))
        _, _, pb = read_ppm(os.path.join(b, name))
        n = big = 0
        mask = bytearray(w * h)
        if pa != pb:
            for i in range(w * h):
                if pa[3 * i:3 * i + 3] != pb[3 * i:3 * i + 3]:
                    n += 1
                    m = max(abs(pa[3 * i + k] - pb[3 * i + k]) for k in range(3))
                    mask[i] = 255 if m > 16 else 96
                    big += m > 16
        g = games.setdefault(name.split('.')[0], [0, 0, 0, 0])
        g[0] += 1
        g[1] += n
        g[2] += big
        g[3] = max(g[3], n)
        print('%-28s %7d differ (%.3f%%), %7d by more than 16' % (name[:-4], n, 100.0 * n / (w * h), big))
        if out and n:
            os.makedirs(out, exist_ok=True)
            with open(os.path.join(out, name[:-4] + '.pgm'), 'wb') as f:
                f.write(b'P5\n%d %d\n255\n' % (w, h))
                f.write(bytes(mask))
    print()
    for g, (frames, n, big, worst) in games.items():
        print('%-10s %d frames: %.3f%% of the pixels differ, %.3f%% by more than 16; worst frame %.3f%%' % (
            g, frames, 100.0 * n / (frames * 640 * 480), 100.0 * big / (frames * 640 * 480), 100.0 * worst / (640 * 480)))


main()
