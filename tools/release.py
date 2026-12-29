#!/usr/bin/env python3
"""Make a finished Quartus build a release (as the Atomiswave core's tools/release.py): copy the RBF to
releases/NaomiDV1_<YYYYMMDDx>.rbf (with --hdmi: releases/NaomiHDMI_<YYYYMMDDx>.rbf, the HDMI build) with the fitter's and the timing analyser's summaries (.fit.summary / .sta.summary) from the
same build directory, and print the numbers. MiSTer finds the core by the MRAs' <rbf> name (NaomiDV1) plus the date that follows
it in the file name, so keep both. A release is first qualified at 115.7 MHz on every game on the owner's MiSTer
(../work/check_nb.sh: all cartridge and netboot games, sel 3).

  python tools/release.py <build dir or RBF> <YYYYMMDDx> [--hdmi] [--sta <summaries dir>]

The build directory holds Naomi.rbf (or the RBF named), Naomi.fit.summary and Naomi.sta.summary: a project's output_files/,
or a seed build's directory (../work/exp/N_out with ../work/sta/<tag>/ for the summaries: give the RBF and --sta <dir>).
Exit status 1 if any setup or hold slack at 73.6 MHz is negative (the CPU's clock above that is checked on the board, not here).
"""
import os
import re
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
REL = os.path.join(REPO, 'releases')
CORE = 'NaomiDV1'       # the MRAs' <rbf> (mra/_DV1/); the file is NaomiDV1_<date>.rbf (the DV1 / CRT build, MISTER_DEBUG_NOHDMI)
HDMI = 'NaomiHDMI'      # --hdmi: the HDMI build, NaomiHDMI_<date>.rbf (its MRAs made from mra/_DV1/ by tools/package.py)


def kv(path):
    d = {}
    for line in open(path, errors='replace'):
        if ' : ' in line:
            k, v = line.split(' : ', 1)
            d[k.strip()] = v.strip()
    return d


def main(argv):
    global CORE
    if '--hdmi' in argv:
        argv = [a for a in argv if a != '--hdmi']
        CORE = HDMI
    sta_dir = None
    if '--sta' in argv:
        i = argv.index('--sta')
        sta_dir = argv[i + 1]
        argv = argv[:i] + argv[i + 2:]
    if len(argv) != 2 or not re.fullmatch(r'\d{8}[a-z]{0,2}', argv[1]):
        print(__doc__)
        return 2
    src, date = argv
    rbf = src if src.endswith('.rbf') else os.path.join(src, 'Naomi.rbf')
    bdir = sta_dir or (os.path.dirname(rbf) if src.endswith('.rbf') else src)
    fit, sta = os.path.join(bdir, 'Naomi.fit.summary'), os.path.join(bdir, 'Naomi.sta.summary')
    for p in (rbf, fit, sta):
        if not os.path.exists(p):
            print('missing: ' + p)
            return 1
    os.makedirs(REL, exist_ok=True)
    stem = os.path.join(REL, '%s_%s' % (CORE, date))
    shutil.copyfile(rbf, stem + '.rbf')
    shutil.copyfile(fit, stem + '.fit.summary')
    shutil.copyfile(sta, stem + '.sta.summary')
    f = kv(stem + '.fit.summary')
    worst, cur = {}, None
    for line in open(stem + '.sta.summary', errors='replace'):
        m = re.match(r"Type\s*:\s*(.+?) '(.*)'", line)
        if m:
            cur = (m.group(1), m.group(2))
        m = re.match(r'Slack\s*:\s*(-?[\d.]+)', line)
        if m and cur:
            worst[cur] = min(float(m.group(1)), worst.get(cur, 1e9))
    neg = {k: v for k, v in worst.items() if v < 0}
    tight = sorted(worst.items(), key=lambda x: x[1])[:4]
    print('release %s: %s (%d bytes)' % (date, os.path.basename(stem + '.rbf'), os.path.getsize(stem + '.rbf')))
    print('Quartus %s, fitter %s' % (f.get('Quartus Prime Version', '?'), f.get('Fitter Status', '?')))
    print('Logic %s, RAM blocks %s, DSP %s' % (f.get('Logic utilization (in ALMs)', '?'), f.get('Total RAM Blocks', '?'),
                                               f.get('Total DSP Blocks', '?')))
    print('Timing: %d slack entries, %d negative' % (len(worst), len(neg)))
    print('Tightest: ' + '; '.join('%s %s %.3f ns' % (t, c.split('|')[1] if '|' in c else c, s) for (t, c), s in tight))
    others = sorted(n for n in os.listdir(REL) if n.startswith(CORE + '_') and not n.startswith(os.path.basename(stem)))
    if others:
        print('older files in releases/ (git rm them when this release is out): ' + ', '.join(others))
    return 1 if neg else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
