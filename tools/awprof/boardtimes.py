#!/usr/bin/env python3
"""Turn the board's two-clock timing runs (board/run_board.sh) into the cost of each game's real work.

usage: python3 boardtimes.py <results_dir> [--renders clock_renders.json] [--skip 600] [--attract 1200]

Per vblank the emulator spends  T(c) = work + idle * c  where c is the emulated SH-4 clock: the game's
own work per frame does not depend on the clock, the time it spins in its wait loop does. Two runs give
    work = 2 * T(100) - T(200)                     (in general: (c_hi*T_lo - c_lo*T_hi) / (c_hi - c_lo))
which is what an emulator that skips idle loops would spend. This holds only while the game keeps its
frame rate at the lower clock; --renders gives the PC's render counts per clock to check that.
Times are compared over windows of 60 vblanks at the same position in both runs.
"""
import argparse
import csv
import json
import os
import re

VBLANK_MS = 1000.0 / 60.0
WIN = 60


def load(path):
    with open(path) as f:
        return [float(r['ms']) for r in csv.DictReader(f)]


def windows(ms, lo, hi):
    return [sum(ms[i:i + WIN]) / WIN for i in range(lo, hi - WIN + 1, WIN)]


def pct(vals, p):
    if not vals:
        return 0.0
    s = sorted(vals)
    return s[min(len(s) - 1, int(len(s) * p / 100.0))]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('results')
    ap.add_argument('--renders')
    ap.add_argument('--skip', type=int, default=600)
    ap.add_argument('--attract', type=int, default=1200)
    args = ap.parse_args()

    runs = {}
    for name in os.listdir(args.results):
        m = re.match(r'(.+)_(\d+)\.times\.csv$', name)
        if m:
            runs.setdefault(m.group(1), {})[int(m.group(2))] = load(os.path.join(args.results, name))
    renders = json.load(open(args.renders)) if args.renders else {}

    print('Speed = emulation speed as % of real time (100 = full speed). "Work only" = estimate with the idle loops')
    print('removed. Load = work as % of one vblank; the worst second is the heaviest 60 vblanks after the input script starts.\n')
    print('| Game | speed at each clock | work-only speed, mean | work load mean | work load p95 | worst second | frames kept at low clock |')
    print('|---|---|---|---|---|---|---|')
    out = []
    for g in sorted(runs):
        cs = sorted(runs[g])
        if len(cs) < 2:
            ms = runs[g][cs[0]]
            w = windows(ms, args.skip, len(ms))
            out.append((1e9, '| %s | %d: %.0f%% | (one clock only) | | | | |' % (g, cs[0], 100 * VBLANK_MS / (sum(w) / len(w)))))
            continue
        lo, hi = cs[0], cs[-1]
        n = min(len(runs[g][lo]), len(runs[g][hi]))
        wl = windows(runs[g][lo], args.skip, n)
        wh = windows(runs[g][hi], args.skip, n)
        work = [max(0.0, (hi * a - lo * b) / (hi - lo)) for a, b in zip(wl, wh)]
        first_play = max(0, (args.attract - args.skip) // WIN)
        play = work[first_play:] or work
        mean = sum(work) / len(work)
        kept = ''
        if g in renders and str(hi) in renders[g] and str(lo) in renders[g] and renders[g][str(hi)]:
            kept = '%.0f%%' % (100.0 * renders[g][str(lo)] / renders[g][str(hi)])
        speeds = ', '.join('%d: %.0f%%' % (c, 100 * VBLANK_MS / (sum(w) / len(w)))
                           for c, w in ((hi, wh), (lo, wl)))
        out.append((mean, '| %s | %s | %.0f%% | %.0f%% | %.0f%% | %.0f%% | %s |' % (
            g, speeds, 100 * VBLANK_MS / mean if mean > 0 else 0, 100 * mean / VBLANK_MS,
            100 * pct(work, 95) / VBLANK_MS, 100 * max(play) / VBLANK_MS, kept)))
    for _, line in sorted(out):
        print(line)


if __name__ == '__main__':
    main()
