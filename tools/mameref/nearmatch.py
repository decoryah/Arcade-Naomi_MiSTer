"""nearmatch.py <dir a> <dir b> [tolerance] [out dir]: compares the pictures of the same name in two directories,
forgiving what two correct renderers may do differently.

A pixel of one picture is matched if the other picture has, at the same place or one pixel away, a colour within
the tolerance (default 40 in every channel). Different rounding in the colour arithmetic and edges or texels that
fall one pixel apart pass; a sprite that is missing, moved or wrongly textured does not. Counted both ways.
Per game: pixels that differ by more than 16 in place, and pixels without a match. With an output directory, a
picture of the unmatched pixels per frame that has any.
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
    a_dir, b_dir = sys.argv[1], sys.argv[2]
    tol = int(sys.argv[3]) if len(sys.argv) > 3 else 40
    out = sys.argv[4] if len(sys.argv) > 4 else None
    games = collections.OrderedDict()
    frames = []
    for name in sorted(os.listdir(a_dir)):
        if not name.endswith('.ppm') or not os.path.exists(os.path.join(b_dir, name)):
            continue
        w, h, a = read_ppm(os.path.join(a_dir, name))
        _, _, b = read_ppm(os.path.join(b_dir, name))

        def near(p, q, x, y):
            i = 3 * (y * w + x)
            r, g, bl = p[i], p[i + 1], p[i + 2]
            for yy in range(max(0, y - 1), min(h, y + 2)):
                for xx in range(max(0, x - 1), min(w, x + 2)):
                    j = 3 * (yy * w + xx)
                    if abs(q[j] - r) <= tol and abs(q[j + 1] - g) <= tol and abs(q[j + 2] - bl) <= tol:
                        return True
            return False

        big = un = 0
        mask = bytearray(w * h)
        for y in range(h):
            row = 3 * y * w
            if a[row:row + 3 * w] == b[row:row + 3 * w]:
                continue
            for x in range(w):
                i = row + 3 * x
                m = max(abs(a[i] - b[i]), abs(a[i + 1] - b[i + 1]), abs(a[i + 2] - b[i + 2]))
                if m > 16:
                    big += 1
                    if m > tol and not (near(a, b, x, y) and near(b, a, x, y)):
                        un += 1
                        mask[y * w + x] = 255
        g = games.setdefault(name.split('.')[0], [0, 0, 0])
        g[0] += 1
        g[1] += big
        g[2] += un
        frames.append((un, name[:-4]))
        if out and un:
            os.makedirs(out, exist_ok=True)
            with open(os.path.join(out, name[:-4] + '.pgm'), 'wb') as f:
                f.write(b'P5\n%d %d\n255\n' % (w, h))
                f.write(bytes(mask))
    for g, (n, big, un) in games.items():
        px = n * 640 * 480
        print('%-9s %d frames: %.3f%% differ by more than 16 in place; %.4f%% (%d pixels) have no match within a pixel' % (
            g, n, 100.0 * big / px, 100.0 * un / px, un))
    print('most unmatched:', ', '.join('%s %d' % (n, c) for c, n in sorted(frames, reverse=True)[:6]))


main()
