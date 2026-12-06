#!/usr/bin/env python3
"""Tile awprof polygon snapshots (<game>.snapNNNNNN.png) into contact sheets.

usage: contact.py <results_dir> <out_prefix> [games_per_sheet]
Needs Pillow.
"""
import glob
import os
import re
import sys

from PIL import Image, ImageDraw

results, out = sys.argv[1], sys.argv[2]
per_sheet = int(sys.argv[3]) if len(sys.argv) > 3 else 7
TW, TH, LABEL_W = 160, 120, 110

games = {}
for p in glob.glob(os.path.join(results, '*.snap*.png')):
    m = re.match(r'(.+)\.snap(\d+)\.png$', os.path.basename(p))
    if m:
        games.setdefault(m.group(1), []).append((int(m.group(2)), p))
names = sorted(games)
cols = max(len(v) for v in games.values()) if games else 0

for s in range(0, len(names), per_sheet):
    chunk = names[s:s + per_sheet]
    img = Image.new('RGB', (LABEL_W + cols * (TW + 2), 14 + len(chunk) * (TH + 2)), (24, 24, 24))
    d = ImageDraw.Draw(img)
    for c in range(cols):
        d.text((LABEL_W + c * (TW + 2) + 2, 1), 'col %d' % c, fill=(160, 160, 160))
    for r, g in enumerate(chunk):
        y = 14 + r * (TH + 2)
        d.text((4, y + TH // 2 - 6), g, fill=(230, 230, 230))
        for c, (frame, p) in enumerate(sorted(games[g])):
            try:
                t = Image.open(p).convert('RGB').resize((TW, TH))
            except Exception:
                continue
            x = LABEL_W + c * (TW + 2)
            img.paste(t, (x, y))
            d.text((x + 2, y + TH - 12), str(frame), fill=(255, 255, 0))
    path = '%s_%d.png' % (out, s // per_sheet + 1)
    img.save(path)
    print(path)
