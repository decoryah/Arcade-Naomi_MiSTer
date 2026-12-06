#!/usr/bin/env python3
"""Build the release zip in MiSTer's SD card structure from the repository (as the Atomiswave core's tools/package.py):

  _Arcade/_Naomi/_DV1/<title>.mra                  the DV1 / CRT build's MRAs (mra/_DV1/), with _alternatives/ and
                                                   _preliminary/ (as the Atomiswave core's _Arcade/_Atomiswave/_DV1/)
  _Arcade/cores/NaomiDV1_<YYYYMMDDx>.rbf           the core (releases/NaomiDV1_*.rbf, the newest)
  Scripts/naomi_netboot_converter.sh               the optional netboot converter (tools/naomi_rom/), run from MiSTer's
                                                   Scripts menu; its MRAs go to _Arcade/_Naomi/_DV1/_netboot/

  python tools/package.py [YYYYMMDDx]        (default: the newest NaomiDV1 RBF in releases/)

Writes dist/Naomi_MiSTer_<YYYYMMDDx>.zip (dist/ is not in the repository: attach the zip to the GitHub release) and prints the
SHA-256 of the zip and the RBF for the release notes (dist/RELEASE_NOTES_<YYYYMMDDx>.md, written by hand). dist/ keeps only the
latest release: the zips and notes of other dates are removed. Unzip the zip over the root of the SD card. No ROMs are in it:
the MAME 0.289 romsets (naomi.zip and the games' zips) go to /media/fat/games/mame/.
"""
import glob
import hashlib
import os
import re
import sys
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
DIST = os.path.join(REPO, 'dist')
CORE = 'NaomiDV1'                                  # the MRAs' <rbf>
MRAS = os.path.join(REPO, 'mra', '_DV1')
MRA_DEST = '_Arcade/_Naomi/_DV1/'
SCRIPT = os.path.join(REPO, 'tools', 'naomi_rom', 'naomi_netboot_converter.sh')
ZIP = 'Naomi_MiSTer_%s.zip'


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def newest(date=None):
    rbfs = sorted(r for r in glob.glob(os.path.join(REPO, 'releases', CORE + '_*.rbf'))
                  if re.search(CORE + r'_\d{8}[a-z]{0,2}\.rbf$', r))
    if date:
        rbfs = [r for r in rbfs if r.endswith('%s_%s.rbf' % (CORE, date))]
    return rbfs[-1] if rbfs else None


def main(argv):
    rbf = newest(argv[0] if argv else None)
    if not rbf:
        print('no releases/%s_YYYYMMDDx.rbf' % CORE)
        return 1
    date = re.search(r'_(\d{8}[a-z]{0,2})\.rbf$', rbf).group(1)
    mras = sorted(glob.glob(os.path.join(MRAS, '**', '*.mra'), recursive=True),
                  key=lambda p: (os.path.dirname(p).lower(), os.path.basename(p).lower()))
    bad = [m for m in mras if '<rbf>%s</rbf>' % CORE not in open(m, encoding='utf-8', errors='replace').read()]
    if bad:
        print('MRAs without <rbf>%s</rbf>: %s' % (CORE, ', '.join(os.path.basename(b) for b in bad)))
        return 1
    os.makedirs(DIST, exist_ok=True)
    out = os.path.join(DIST, ZIP % date)
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
        for full in mras:
            z.write(full, MRA_DEST + os.path.relpath(full, MRAS).replace(os.sep, '/'))
        z.write(rbf, '_Arcade/cores/' + os.path.basename(rbf))
        if os.path.exists(SCRIPT):
            z.write(SCRIPT, 'Scripts/' + os.path.basename(SCRIPT))
    print('%d MRAs + %s%s' % (len(mras), os.path.basename(rbf), ' + the netboot converter' if os.path.exists(SCRIPT) else ''))
    with zipfile.ZipFile(out) as z:
        for n in z.namelist():
            print('  ' + n)
    for old in glob.glob(os.path.join(DIST, ZIP % '*')) + glob.glob(os.path.join(DIST, 'RELEASE_*_*.md')):
        if re.search(r'_\d{8}[a-z]{0,2}\.(zip|md)$', old) and not re.search(r'_%s\.(zip|md)$' % re.escape(date), old):
            os.remove(old)
            print('removed older %s' % os.path.basename(old))
    notes = os.path.join(DIST, 'RELEASE_NOTES_%s.md' % date)
    if not os.path.exists(notes):
        print('(no %s yet: write it)' % os.path.relpath(notes, REPO))
    print('SHA-256:')
    for p in (out, rbf):
        print('%s  %s' % (sha256(p), os.path.basename(p)))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
