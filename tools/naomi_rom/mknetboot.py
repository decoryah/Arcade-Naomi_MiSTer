#!/usr/bin/env python3
"""mknetboot.py: an .mra for a NAOMI netboot image (the decrypted .bin a DIMM board is sent), and its zip if needed.

  mknetboot.py <image.bin | image.zip> <setname> "<name>" <bios: japan|usa|export> <out dir> [buttons]

The core loads the image as a cartridge without a key (the M2 board's plain ROM: no 315-5881, no DIMM board, no PIC:
a netboot image is already decrypted), as flash cartridges that run netboot images do.

Given a .bin, it writes <setname>.zip holding the .bin unchanged (stored, not compressed: Main_MiSTer reads the image
in 32 MB slices, each from the file's start, which costs little for a stored file the system keeps in its cache).
Given a .zip that holds the .bin (yours, any name), it only reads it. The .mra (written as "<name>.mra") finds the
image in the zip by its CRC (or name), so any zip holding the same image works. Copy the zip to games/mame and the
.mra to _Arcade/_Manual/_Decoryah/_Naomi. The image holds the game: keep both with your own files, do not share them.

buttons: "names/pad", e.g. "Punch,Kick,Slash,Heavy Slash/Y,B,X,A" (JVS buttons 1 to 6 and a place on the pad).
"""
import os
import struct
import sys
import zipfile
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mknaomi  # noqa: E402

SLICE = mknaomi.PIECE          # 32 MB in each <rom>: Main_MiSTer holds a <rom> in memory before sending it


def from_bin(path, setname, out):
    crc, n = 0, 0
    with open(path, 'rb') as f:
        head = f.read(0x800)
        f.seek(0)
        while True:
            b = f.read(1 << 22)
            if not b:
                break
            crc, n = zlib.crc32(b, crc), n + len(b)
    zname = setname + '.zip'
    member = os.path.basename(path)
    with zipfile.ZipFile(os.path.join(out, zname), 'w', zipfile.ZIP_STORED, allowZip64=True) as z:
        z.write(path, member)
    return zname, member, crc & 0xffffffff, n, head


def from_zip(path):
    z = zipfile.ZipFile(path)
    i = max(z.infolist(), key=lambda i: i.file_size)
    with z.open(i) as f:
        head = f.read(0x800)
    return os.path.basename(path), i.filename, i.CRC, i.file_size, head


def main():
    a = sys.argv[1:]
    if len(a) not in (5, 6):
        sys.exit(__doc__)
    img, setname, name, bios, out = a[:5]
    names, pad = [], []
    if len(a) == 6:
        nm, _, p = a[5].partition('/')
        names, pad = nm.split(','), p.split(',')
    os.makedirs(out, exist_ok=True)
    if img.lower().endswith('.zip'):
        zname, member, crc, n, head = from_zip(img)
    else:
        zname, member, crc, n, head = from_bin(img, setname, out)
    if head[:5] != b'NAOMI':
        sys.exit('%s: no NAOMI header at 0' % member)
    size = (n + 0xFFFFF) & ~0xFFFFF
    if size > 284 << 20:
        sys.exit('%s: %d MB, more than the core\'s 284 MB of cartridge space' % (member, size >> 20))
    if head[0x42c] == 1:
        print('warning: the header asks for the ROM board\'s serial chip (42C = 1), which the core leaves out')
    # the header page as mknaomi.py makes it: key 0, the region's size, the set's name; blank MIE EEPROM; the main
    # board's X76F100 from naomi.zip; Flycast's default ROM board serial chip
    h = struct.pack('<4I', 0x314F414E, 0, size, 0) + setname.encode()[:16].ljust(16, b'\0')
    h += bytes(0x100 - len(h))
    bn, bs, bc = mknaomi.BIOSES[bios]
    xn, xs, xc = mknaomi.MAIN_X76F100
    L = ['<misterromdescription>',
         '  <name>%s</name>' % name,
         '  <setname>%s</setname>' % setname,
         '  <rbf>NaomiDV1</rbf>',
         '  <mameversion>0289</mameversion>']
    if names:
        shown = names + ['-'] * (6 - len(names)) + ['Start', 'Coin', 'Test', 'Service']
        default = pad + ['-'] * (6 - len(pad)) + ['Start', 'Select', '-', '-']
        L.append('  <buttons names="%s" default="%s" count="%d"/>' % (','.join(shown), ','.join(default), len(names)))
    L += ['  <!-- made by tools/naomi_rom/mknetboot.py: the netboot image %s (%d bytes, CRC %08x) from games/mame/%s,'
          % (member, n, crc, zname),
          '       loaded as a cartridge without a key in 32 MB slices; naomi.zip for the BIOS -->',
          '  <rom index="2" zip="naomi.zip" md5="none" address="0x%08X">' % mknaomi.BIOS_AT,
          '    <part name="%s" crc="%08x"/>' % (bn, bc),
          '  </rom>']
    for off in range(0, size, SLICE):
        L.append('  <rom index="2" zip="%s" md5="none" address="0x%08X">' % (zname, mknaomi.CART + off))
        ln = min(SLICE, n - off)
        if ln > 0:
            L.append('    <part name="%s" crc="%08x" offset="0x%X" length="0x%X"/>' % (member, crc, off, ln))
        fill = min(SLICE, size - off) - max(ln, 0)
        if fill > 0:            # the image's end to the next MB: 0xFF, as a cartridge's empty space
            L.append('    <part repeat="0x%X">%s</part>' % (fill, 'FF'))
        L.append('  </rom>')
    L += ['  <nvram index="4" size="32768"/>',
          '  <rom index="1" zip="naomi.zip" md5="none" address="0x%08X">' % mknaomi.BASE,
          '    <part>%s</part>' % mknaomi.hexbytes(h),
          '    <part>%s</part>' % mknaomi.hexbytes(b'\xff' * 0x80),
          '    <part>%s</part>' % mknaomi.hexbytes(bytes(0x80)),
          '    <part name="%s" crc="%08x"/>' % (xn, xc),
          '    <part>%s</part>' % mknaomi.hexbytes(bytes(0x100 - 0x84)),
          '    <part>%s</part>' % mknaomi.hexbytes(mknaomi.ROM_ID_DEFAULT),
          '  </rom>', '</misterromdescription>', '']
    mpath = os.path.join(out, name + '.mra')
    with open(mpath, 'w', newline='\n') as f:
        f.write('\n'.join(L))
    print('%s: %s, %d bytes, CRC %08x, %d slices; %s' % (zname, member, n, crc, (size + SLICE - 1) // SLICE, mpath))


if __name__ == '__main__':
    main()
