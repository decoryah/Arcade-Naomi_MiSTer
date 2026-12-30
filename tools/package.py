#!/usr/bin/env python3
"""Build the release zips in MiSTer's SD card structure from the repository (as the Atomiswave core's tools/package.py), one
zip per build, so that a CRT user never gets the HDMI build by accident (the owner, 2026-12-27):

  Naomi_MiSTer_DV1_<YYYYMMDDx>.zip     the DV1 / CRT build (direct video, analogue output; 480i, 240p, 480p)
    _Arcade/_Naomi/_DV1/<title>.mra           its MRAs (mra/_DV1/), with _alternatives/ and _preliminary/
    _Arcade/cores/NaomiDV1_<YYYYMMDDx>.rbf    its core (releases/NaomiDV1_*.rbf, the newest)
    Scripts/naomi_netboot_converter.sh        the optional netboot converter (tools/naomi_rom/), run from MiSTer's
                                              Scripts menu; its MRAs go to _netboot/ in each installed build's folder
  Naomi_MiSTer_HDMI_<YYYYMMDDx>.zip    the HDMI build (480p through the scaler, to HDMI only), if releases/ has one
    _Arcade/_Naomi/_HDMI/<title>.mra          its MRAs (mra/_HDMI/): as the DV1 build's, only their <rbf> line asks
                                              for NaomiHDMI
    _Arcade/cores/NaomiHDMI_<YYYYMMDDx>.rbf   its core (releases/NaomiHDMI_*.rbf, the newest)
    Scripts/naomi_netboot_converter.sh        the same converter

  python tools/package.py [DV1 YYYYMMDDx] [HDMI YYYYMMDDx]     (default: the newest RBF of each in releases/)

Writes the zips to dist/ (each named after its own core's date; dist/ is not in the repository: attach the zips to the
GitHub release) and prints the SHA-256 of the zips and the RBFs for the release notes (dist/RELEASE_NOTES_<DV1 YYYYMMDDx>.md,
written by hand). dist/ keeps only the latest release: the zips and notes of other dates are removed. Both sets of MRAs are
written by tools/naomi_rom/mknaomi.py (the same file names and set names, so both builds share each game's settings and
NVRAM); it stops if they differ in more than the <rbf> line. Unzip one zip over the root of the SD card. No ROMs are in
them: the MAME 0.289 romsets (naomi.zip and the games' zips) go to /media/fat/games/mame/.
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
SETS = [('DV1', '_DV1', 'NaomiDV1'), ('HDMI', '_HDMI', 'NaomiHDMI')]    # zip name, MRA folder (mra/ and the zip), core
SCRIPT = os.path.join(REPO, 'tools', 'naomi_rom', 'naomi_netboot_converter.sh')
ZIP = 'Naomi_MiSTer_%s_%s.zip'                                       # zip name, the core's date
DATE = r'_(\d{8}[a-z]{0,2})\.rbf$'


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def newest(core, date=None):
    rbfs = sorted(r for r in glob.glob(os.path.join(REPO, 'releases', core + '_*.rbf'))
                  if re.search(core + DATE, r))
    if date:
        rbfs = [r for r in rbfs if r.endswith('%s_%s.rbf' % (core, date))]
    return rbfs[-1] if rbfs else None


def rbf_line(core):
    return ('<rbf>%s</rbf>' % core).encode()


def mra_set(sub, core):
    """mra/<sub>/'s files, {path in it: (full path, bytes)}; each must ask for its own build's core, once"""
    top = os.path.join(REPO, 'mra', sub)
    files = {}
    for full in glob.glob(os.path.join(top, '**', '*.mra'), recursive=True):
        with open(full, 'rb') as f:
            data = f.read()
        if data.count(b'<rbf>') != 1 or data.count(rbf_line(core)) != 1:
            sys.exit('%s does not ask for %s (once)' % (os.path.relpath(full, REPO), core))
        files[os.path.relpath(full, top).replace(os.sep, '/')] = (full, data)
    if not files:
        sys.exit('no MRAs in mra/%s (run tools/naomi_rom/mknaomi.py mra mra)' % sub)
    return files


def same_sets(mras):
    """stops unless every build's set has the first one's files, the same but for the <rbf> line"""
    name0, sub0, core0 = SETS[0]
    for name, sub, core in SETS[1:]:
        for n in sorted(set(mras[name0]) | set(mras[name])):
            if n not in mras[name0] or n not in mras[name]:
                sys.exit('%s is only in mra/%s (run tools/naomi_rom/mknaomi.py mra mra)' % (n, sub0 if n in mras[name0] else sub))
            if mras[name0][n][1].replace(rbf_line(core0), rbf_line(core)) != mras[name][n][1]:
                sys.exit('%s differs between mra/%s and mra/%s (run tools/naomi_rom/mknaomi.py mra mra)' % (n, sub0, sub))


def main(argv):
    mras = {name: mra_set(sub, core) for name, sub, core in SETS}
    same_sets(mras)
    rbfs = {}
    for i, (name, sub, core) in enumerate(SETS):
        rbfs[name] = newest(core, argv[i] if len(argv) > i else None)
        if len(argv) > i and not rbfs[name]:
            print('no releases/%s_%s.rbf' % (core, argv[i]))
            return 1
    if not rbfs['DV1']:
        print('no releases/NaomiDV1_YYYYMMDDx.rbf')
        return 1
    date = re.search(DATE, rbfs['DV1']).group(1)              # the release's date (its notes)
    os.makedirs(DIST, exist_ok=True)
    outs = []
    for name, sub, core in SETS:
        rbf = rbfs[name]
        if not rbf:
            print('%s: no releases/%s_*.rbf, no zip' % (name, core))
            continue
        out = os.path.join(DIST, ZIP % (name, re.search(DATE, rbf).group(1)))
        with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
            for n in sorted(mras[name], key=lambda n: (os.path.dirname(n).lower(), os.path.basename(n).lower())):
                full, data = mras[name][n]
                info = zipfile.ZipInfo('_Arcade/_Naomi/%s/%s' % (sub, n), date_time=zipfile.ZipInfo.from_file(full).date_time)
                info.compress_type = zipfile.ZIP_DEFLATED
                z.writestr(info, data)
            z.write(rbf, '_Arcade/cores/' + os.path.basename(rbf))
            if os.path.exists(SCRIPT):
                z.write(SCRIPT, 'Scripts/' + os.path.basename(SCRIPT))
        with zipfile.ZipFile(out) as z:             # the zip's own check: its MRAs all ask for its own core
            names = z.namelist()
            wrong = [n for n in names if n.endswith('.mra') and rbf_line(core) not in z.read(n)]
        if wrong:
            print('%s: %d MRAs do not ask for %s' % (os.path.basename(out), len(wrong), core))
            return 1
        outs.append(out)
        print('%s: %s, %d MRAs + %s%s' % (name, os.path.basename(out), len(mras[name]), os.path.basename(rbf),
                                          ' + the netboot converter' if os.path.exists(SCRIPT) else ''))
        for n in names:
            print('  ' + n)
    for old in glob.glob(os.path.join(DIST, 'Naomi_MiSTer_*.zip')) + glob.glob(os.path.join(DIST, 'RELEASE_*_*.md')):
        # only another release's dated files (a draft or other notes stay)
        if re.search(r'_\d{8}[a-z]{0,2}\.(zip|md)$', old) and old not in outs and not old.endswith('_%s.md' % date):
            os.remove(old)
            print('removed older %s' % os.path.basename(old))
    notes = os.path.join(DIST, 'RELEASE_NOTES_%s.md' % date)
    if not os.path.exists(notes):
        print('(no %s yet: write it)' % os.path.relpath(notes, REPO))
    print('SHA-256:')
    for p in outs + [rbfs[n] for n, _, _ in SETS if rbfs[n]]:
        print('%s  %s' % (sha256(p), os.path.basename(p)))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
