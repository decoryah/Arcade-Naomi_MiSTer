#!/usr/bin/env python3
"""mknaomi.py: the NAOMI core's game images and .mra files, from your own MAME 0.289 ROM sets (docs/naomi.md).

  mknaomi.py image <MAME ROM dir> <game> <out.nao>   one image file (for the simulation, sim/sys/run_naomi.sh)
  mknaomi.py mra <out dir: mra>                       a set of .mra files for each build of the core (SETS: _DV1/ and
                                                     _HDMI/, the same but for the <rbf> line), one for each game below
                                                     (a clone of one in _alternatives/_<the parent's name>/, the
                                                     preliminary games in _preliminary/, as the Atomiswave core's)
  mknaomi.py check <MAME ROM dir> <game> <image.nao>  load the game's .mra as Main_MiSTer would and compare every byte
  mknaomi.py eepinfo <MAME ROM dir> [game...]          EEPROM_INFO's entries (the BIOS settings each header asks for)

Both put the same bytes into DDR3 from byte 0x24000000 (rtl/aw_pkg.sv, NAOMI):
  0x000000  the header page: "NAO1", flags (0; bit 0, set by naomi_netboot_converter.sh, is a netboot image: the
            DIMM board, no 4 MB mode), the cartridge region's size, the 315-5881 key, the set's name (16
            bytes); at 0x100 the MIE's EEPROM (128 bytes: the BIOS's settings record for the game, the rest FF),
            at 0x200 the main board's X76F100 (x76f100_eeprom.bin, 132 bytes), at 0x300 the ROM board's X76F100 (the
            game's dump, or Flycast's default). (naomi.zip's main_eeprom.bin is the 93C46 a main board may carry in
            the X76F100's place: not used.)
  0x100000  the BIOS, 2 MB, as the file holds it
  0x400000  the cartridge region as MAME's driver builds it: every part at its offset, the rest 0xFF
The zips are naomi.zip and <game>.zip (a clone's parts are also looked for in its parent's zip: merged or split).
Every part's CRC is checked. The image holds the game: keep it with your ROMs, do not share it.

For the .mra, Main_MiSTer writes the BIOS and the cartridge (index 2, one <rom> of at most 32 MB each) straight into
DDR3, then the header page (index 1), which starts the machine; the core reads the EEPROMs back from it.

PATCHES changes a game's program where the core needs it (Main_MiSTer applies an .mra's <patch> to its <rom> before
writing it to DDR3; the image gets the same bytes). Each patch checks the bytes it replaces. SPEED: the Atomiswave
core's speed patches in the games that share Dolphin Blue's strip library (the netboot converter's table); SPEED_VTX:
the SDK vertex routine's two-vertex path rewritten (the converter's NM_VTX_B) in three games; SPEED_VTX2: the same path
of the routine's newer version (NM_VTX2_B) in three more.
"""
import os
import struct
import sys
import xml.etree.ElementTree as ET
import zipfile
import zlib

BASE = 0x24000000
BIOS_AT = BASE + 0x100000
CART = BASE + 0x400000
PIECE = 0x2000000
FILL_UNIT = 256

# MAME 0.289 naomi.zip: the BIOS images used and the EEPROM defaults
BIOSES = {
    'japan':  ('epr-21576h.ic27', 0x200000, 0xd4895685),
    'usa':    ('epr-21577h.ic27', 0x200000, 0xfdf17452),
    'export': ('epr-21578h.ic27', 0x200000, 0x7b452946),
}
MAIN_X76F100 = ('x76f100_eeprom.bin', 0x84, 0x3ea24b6a)
# Flycast's ROM board serial chip contents when the game has no dump (naomi.cpp, naomi_reg_Init)
ROM_ID_DEFAULT = (bytes([0x19, 0x00, 0xaa, 0x55]) + bytes(8) + b'iyhktmhm' + bytes([0xa1, 0x09]) + b' ' * 30 +
                  b'0' * 16)
ROM_ID_DEFAULT = ROM_ID_DEFAULT + bytes(0x84 - len(ROM_ID_DEFAULT))

# The MIE's EEPROM starts with the BIOS's settings record made for the game, as Flycast's initEeprom
# (naomi_flashrom.cpp) makes it, so that the BIOS finds settings the game's header accepts (a blank EEPROM gets the
# BIOS's defaults, a 2-player cabinet: "GAME ASSIGNMENTS ARE INCORRECT" for a 1-player game). From each EPR's header
# (`mknaomi.py eepinfo`): the game ID (134), the players allowed (429: bit 0 one ... bit 3 four), the orientation (42B:
# 2 vertical), the coin settings for the BIOS's region (1E0 + 16 x region; byte 0 = 1: use them). Where the header allows
# 2 players the cabinet is a 2-player one (Flycast takes 4 where allowed; the core's I/O board has two players).
EEPROM_INFO = {
    'capsnk': ('BBT0', 0x02, 0x01, '01000001010100000201010101010101'),
    'capsnka': ('BBT0', 0x02, 0x01, '01000001010100000201010101010101'),
    'capsnkb': ('BBT0', 0x02, 0x01, '01000001010100000101010101010101'),
    'csmash': ('BCHB', 0x00, 0x01, '00020001000000000101010101010101'),
    'cspike': ('BBU0', 0x02, 0x01, '00020001000000000101010101010101'),
    'doa2m': ('BAL1', 0x00, 0x01, '00020002000000000101010101010101'),
    'ggram2': ('BAJ ', 0x00, 0x00, '00020002000000000101010101010101'),
    'ggx': ('BCA0', 0x00, 0x01, '00020001000000000101010101010101'),
    'gundmct': ('BCV0', 0x01, 0x01, '0100000c010100000101010101010101'),
    'gwing2': ('BCK2', 0x02, 0x01, '01000001010100000101010101010101'),
    'hmgeo': ('BCW0', 0x02, 0x01, '0100000c010101000101010101010101'),
    'marstv': ('BBL0', 0x00, 0x00, '00020002000000000101010101010101'),
    'mvsc2u': ('BBG0', 0x02, 0x01, '01000001010100000101010101010101'),
    'ntvmys': ('BCB0', 0x00, 0x01, '01000001000000000203010101010101'),
    'pjustic': ('BCL0', 0x02, 0x01, '0100000c010100000101010101010101'),
    'pstone': ('BAB0', 0x02, 0x01, '0100000c010101000101010101010101'),
    'pstone2': ('BBJ0', 0x0a, 0x01, '0100000c010100000101010101010101'),
    'puyoda': ('BBB0', 0x00, 0x01, '00020002000000000101010101010101'),
    'slasho': ('BCE0', 0x00, 0x00, '00000001000000000101010101010101'),
    'spawn': ('BAV5', 0x00, 0x01, '0100000c010101000101010101010101'),
    'toukon4': ('BBQ1', 0x00, 0x01, '01000001010101000101010101010101'),
    'toyfight': ('BAR0', 0x00, 0x01, '0002001b000000000302010101010101'),
    'virnba': ('BBF0', 0x00, 0x01, '00020001000000000101010101010101'),
    'vs2_2k': ('BAQ0', 0x00, 0x01, '00020002000000000101010101010101'),
    'vtennis': ('BAY0', 0x00, 0x01, '01000001000000000101010101010101'),
    'wwfroyal': ('BCD0', 0x0a, 0x01, '00020002000000000101010101010101'),
    'zerogu2': ('BDC0', 0x02, 0x01, '00020001000000000101010101010101'),
}
REGION_INDEX = {'japan': 0, 'usa': 1, 'export': 2}


def eeprom_crc(buf):
    """Flycast's eeprom_crc: the BIOS's checksum of an EEPROM record"""
    n = 0xdebdeb00
    for b in buf:
        n = (n & 0xffffff00) + b
        for _ in range(8):
            n = ((n << 1) + 0x10210000 if n & 0x80000000 else n << 1) & 0xffffffff
    for _ in range(8):
        n = ((n << 1) + 0x10210000 if n & 0x80000000 else n << 1) & 0xffffffff
    return n >> 16


def mie_eeprom(game):
    """the MIE EEPROM's first contents: blank (FF) but for the BIOS's settings record (bytes 0-35: CRC, 16 bytes,
    the same again); the game's own record (36 on) stays blank for the game to make"""
    e = bytearray(b'\xff' * 0x80)
    if game not in EEPROM_INFO:
        return bytes(e)
    gid, cab, vert, coin = EEPROM_INFO[game]
    cf = bytes.fromhex(coin)
    rec = bytearray(16)                       # EEPROM bytes 2-17
    rec[1:5] = gid.encode()                   # 3-6: the game ID
    rec[5] = 9                                # 7: as Flycast (9 or 0x18)
    rec[6] = 0x10 if (cab == 0 or cab & 2) else 0x00 if cab & 1 else 0x20 if cab & 4 else 0x30   # 8: cabinet
    if cf[0] == 1:                            # the game's own coin defaults
        rec[0] = (cf[1] & 1) | 0x10           # 2: vertical, attract sound on
        rec[6] |= 1 if cf[2] == 1 else 0      # individual coin chutes
        rec[7] = (cf[3] - 1) & 0xff           # 9: coin setting
        rec[8], rec[9], rec[10], rec[11] = max(cf[6], 1), max(cf[4], 1), max(cf[5], 1), cf[7]
        for i in range(4):                    # 14-17: coin sequences
            rec[12 + i] = cf[8 + 2 * i] | (cf[9 + 2 * i] << 4)
    else:                                     # the BIOS's defaults
        rec[0] = 0x11 if vert & 2 else 0x10
        rec[7:12] = bytes([0, 1, 1, 1, 0])
        rec[12:16] = b'\x11' * 4
    crc = struct.pack('<H', eeprom_crc(rec))
    e[0:18] = crc + rec
    e[18:36] = crc + rec
    return bytes(e)

# the sets (MAME 0.289 -listxml): parent zip, region size, M2 key (Flycast's naomi_roms.cpp), BIOS, parts of the
# rom_board region (name, offset, size, crc), the ROM board's X76F100 dump if MAME has one
GAMES = {
    'capsnk': (None, 0x7800000, 0x00000000, 'usa', [
        ('epr-23511c.ic22', 0x0000000, 0x0400000, 0x3dbf8eb2),
        ('mpr-23504.ic1', 0x0800000, 0x1000000, 0xe01a31d2), ('mpr-23505.ic2', 0x1800000, 0x1000000, 0x3a34d5fe),
        ('mpr-23506.ic3', 0x2800000, 0x1000000, 0x9cbab27d), ('mpr-23507.ic4', 0x3800000, 0x1000000, 0x363c1734),
        ('mpr-23508.ic5', 0x4800000, 0x1000000, 0x0a3590aa), ('mpr-23509.ic6', 0x5800000, 0x1000000, 0x281d633d),
        ('mpr-23510.ic7', 0x6800000, 0x1000000, 0xb856fef5)], None),
    'capsnka': ('capsnk', 0x7800000, 0x00000000, 'usa', [
        ('epr-23511a.ic22', 0x0000000, 0x0400000, 0xfe00650f),
        ('mpr-23504.ic1', 0x0800000, 0x1000000, 0xe01a31d2), ('mpr-23505.ic2', 0x1800000, 0x1000000, 0x3a34d5fe),
        ('mpr-23506.ic3', 0x2800000, 0x1000000, 0x9cbab27d), ('mpr-23507.ic4', 0x3800000, 0x1000000, 0x363c1734),
        ('mpr-23508.ic5', 0x4800000, 0x1000000, 0x0a3590aa), ('mpr-23509.ic6', 0x5800000, 0x1000000, 0x281d633d),
        ('mpr-23510.ic7', 0x6800000, 0x1000000, 0xb856fef5)], None),
    'capsnkb': ('capsnk', 0x7800000, 0x00000000, 'usa', [
        ('epr-23511.ic22', 0x0000000, 0x0400000, 0x8717da61),
        ('mpr-23504.ic1', 0x0800000, 0x1000000, 0xe01a31d2), ('mpr-23505.ic2', 0x1800000, 0x1000000, 0x3a34d5fe),
        ('mpr-23506.ic3', 0x2800000, 0x1000000, 0x9cbab27d), ('mpr-23507.ic4', 0x3800000, 0x1000000, 0x363c1734),
        ('mpr-23508.ic5', 0x4800000, 0x1000000, 0x0a3590aa), ('mpr-23509.ic6', 0x5800000, 0x1000000, 0x281d633d),
        ('mpr-23510.ic7', 0x6800000, 0x1000000, 0xb856fef5)], None),
    'ggx': (None, 0x7800000, 0x00076110, 'japan', [
        ('epr-23356.ic22', 0x0000000, 0x0400000, 0xed2d289f),
        ('mpr-23342.ic1', 0x0800000, 0x0800000, 0x4fd89557), ('mpr-23343.ic2', 0x1000000, 0x0800000, 0x2e4417b6),
        ('mpr-23344.ic3', 0x1800000, 0x0800000, 0x968eea3b), ('mpr-23345.ic4', 0x2000000, 0x0800000, 0x30efe1ec),
        ('mpr-23346.ic5', 0x2800000, 0x0800000, 0xb34d9461), ('mpr-23347.ic6', 0x3000000, 0x0800000, 0x5a254cd1),
        ('mpr-23348.ic7', 0x3800000, 0x0800000, 0xaff43142), ('mpr-23349.ic8', 0x4000000, 0x0800000, 0xe83871c7),
        ('mpr-23350.ic9', 0x4800000, 0x0800000, 0x4237010b), ('mpr-23351.ic10', 0x5000000, 0x0800000, 0xb096f712),
        ('mpr-23352.ic11', 0x5800000, 0x0800000, 0x1a01ab38), ('mpr-23353.ic12s', 0x6000000, 0x0800000, 0xdaa0ca24),
        ('mpr-23354.ic13s', 0x6800000, 0x0800000, 0xcea127f7), ('mpr-23355.ic14s', 0x7000000, 0x0800000, 0xe809685f)],
        None),
    'mvsc2u': ('mvsc2', 0x7800000, 0x0002c840, 'usa', [
        ('epr-23062a.ic22', 0x0000000, 0x0400000, 0x96038276),
        ('mpr-23048.ic1', 0x0800000, 0x0800000, 0x93d7a63a), ('mpr-23049.ic2', 0x1000000, 0x0800000, 0x003dcce0),
        ('mpr-23050.ic3', 0x1800000, 0x0800000, 0x1d6b88a7), ('mpr-23051.ic4', 0x2000000, 0x0800000, 0x01226aaa),
        ('mpr-23052.ic5', 0x2800000, 0x0800000, 0x74bee120), ('mpr-23053.ic6', 0x3000000, 0x0800000, 0xd92d4401),
        ('mpr-23054.ic7', 0x3800000, 0x0800000, 0x78ba02e8), ('mpr-23055.ic8', 0x4000000, 0x0800000, 0x84319604),
        ('mpr-23056.ic9', 0x4800000, 0x0800000, 0xd7386034), ('mpr-23057.ic10', 0x5000000, 0x0800000, 0xa3f087db),
        ('mpr-23058.ic11', 0x5800000, 0x0800000, 0x61a6cc5d), ('mpr-23059.ic12s', 0x6000000, 0x0800000, 0x64808024),
        ('mpr-23060.ic13s', 0x6800000, 0x0800000, 0x67519942), ('mpr-23061.ic14s', 0x7000000, 0x0800000, 0xfb1844c4)],
        ('sflash.ic37', 0x84, 0x37a66f3c)),
    'puyoda': (None, 0x0a800000, 0x000acd40, 'japan', [
        ('epr-22206.ic22', 0x0000000, 0x0400000, 0x3882dd01),
        ('mpr-22186.ic1', 0x0800000, 0x0800000, 0x30b1a1d6), ('mpr-22187.ic2', 0x1000000, 0x0800000, 0x0eae60e5),
        ('mpr-22188.ic3', 0x1800000, 0x0800000, 0x2e651f16), ('mpr-22189.ic4', 0x2000000, 0x0800000, 0x69ec44fc),
        ('mpr-22190.ic5', 0x2800000, 0x0800000, 0xd86bef21), ('mpr-22191.ic6', 0x3000000, 0x0800000, 0xb52364cd),
        ('mpr-22192.ic7', 0x3800000, 0x0800000, 0x08f09148), ('mpr-22193.ic8', 0x4000000, 0x0800000, 0xbe5f58a8),
        ('mpr-22194.ic9', 0x4800000, 0x0800000, 0x2d0370fd), ('mpr-22195.ic10', 0x5000000, 0x0800000, 0xccc8bb28),
        ('mpr-22196.ic11', 0x5800000, 0x0800000, 0xd65aa87b), ('mpr-22197.ic12s', 0x6000000, 0x0800000, 0x2c79608e),
        ('mpr-22198.ic13s', 0x6800000, 0x0800000, 0xb5373909), ('mpr-22199.ic14s', 0x7000000, 0x0800000, 0x4ba34fd9),
        ('mpr-22200.ic15s', 0x7800000, 0x0800000, 0xeb3d4a5e), ('mpr-22201.ic16s', 0x8000000, 0x0800000, 0xdce19598),
        ('mpr-22202.ic17s', 0x8800000, 0x0800000, 0xf3ac92a6), ('mpr-22203.ic18s', 0x9000000, 0x0800000, 0x881d6316),
        ('mpr-22204.ic19s', 0x9800000, 0x0800000, 0x2c5e5140), ('mpr-22205.ic20s', 0xa000000, 0x0800000, 0x7d523ae5)],
        None),
    # 2D sprites over polygon backgrounds, as MvC2; its 2 MB EPR twice (Flycast's reload; MAME's XML lists it once)
    'gwing2': (None, 0x5800000, 0x000b25d0, 'usa', [
        ('epr-22270.ic22', 0x0000000, 0x0200000, 0x876b3c97), ('epr-22270.ic22', 0x0200000, 0x0200000, 0x876b3c97),
        ('mpr-22271.ic1', 0x0800000, 0x1000000, 0x9a072af5), ('mpr-22272.ic2', 0x1800000, 0x1000000, 0x1e816ab1),
        ('mpr-22273.ic3', 0x2800000, 0x1000000, 0xcd633dcf), ('mpr-22274.ic4', 0x3800000, 0x1000000, 0xf8daaaf3),
        ('mpr-22275.ic5', 0x4800000, 0x1000000, 0x61aa1521)], None),
    # polygons throughout (no perspective or per-pixel depth in the core's renderer): a try
    'zerogu2': (None, 0x5800000, 0x0007c010, 'usa', [
        ('epr-23689.ic22', 0x0000000, 0x0400000, 0xba42267c),
        ('mpr-23684.ic1', 0x0800000, 0x1000000, 0x035aec98), ('mpr-23685.ic2', 0x1800000, 0x1000000, 0xd878ff99),
        ('mpr-23686.ic3', 0x2800000, 0x1000000, 0xa61b4d49), ('mpr-23687.ic4', 0x3800000, 0x1000000, 0xe125439a),
        ('mpr-23688.ic5', 0x4800000, 0x1000000, 0x38412edf)], None),
    # 3D games with joystick and buttons (2026-12-02): layouts and keys from Flycast's naomi_roms.cpp, the BIOS from
    # each header's regions byte; work/mramore/gen.py
    'csmash': (None, 0x4800000, 0x28103347, 'usa', [
        ('epr-23428a.ic22', 0x0000000, 0x0400000, 0xd628dbce), ('mpr-23420.ic1', 0x0800000, 0x0800000, 0x9d5991f2),
        ('mpr-23421.ic2', 0x1000000, 0x0800000, 0x6c351db3), ('mpr-23422.ic3', 0x1800000, 0x0800000, 0xa1d4bd29),
        ('mpr-23423.ic4', 0x2000000, 0x0800000, 0x08cbf373), ('mpr-23424.ic5', 0x2800000, 0x0800000, 0xf4404000),
        ('mpr-23425.ic6', 0x3000000, 0x0800000, 0x47f51da2), ('mpr-23426.ic7', 0x3800000, 0x0800000, 0x7f91b13f),
        ('mpr-23427.ic8', 0x4000000, 0x0800000, 0x5851d525)],
        None),
    'cspike': (None, 0x6800000, 0x000e2010, 'usa', [
        ('epr-23210.ic22', 0x0000000, 0x0400000, 0xa15c54b5), ('mpr-23198.ic1', 0x0800000, 0x0800000, 0xce8d3edf),
        ('mpr-23199.ic2', 0x1000000, 0x0800000, 0x0979392a), ('mpr-23200.ic3', 0x1800000, 0x0800000, 0xe4b2db33),
        ('mpr-23201.ic4', 0x2000000, 0x0800000, 0xc55ca0fa), ('mpr-23202.ic5', 0x2800000, 0x0800000, 0x983bb21c),
        ('mpr-23203.ic6', 0x3000000, 0x0800000, 0xf61b8d96), ('mpr-23204.ic7', 0x3800000, 0x0800000, 0x03593ecd),
        ('mpr-23205.ic8', 0x4000000, 0x0800000, 0xe8c9349b), ('mpr-23206.ic9', 0x4800000, 0x0800000, 0x8089d80f),
        ('mpr-23207.ic10', 0x5000000, 0x0800000, 0x39f692a1), ('mpr-23208.ic11', 0x5800000, 0x0800000, 0xb9494f4b),
        ('mpr-23209.ic12s', 0x6000000, 0x0800000, 0x560188c0)],
        None),
    'doa2m': (None, 0xb000000, 0x0008ad01, 'usa', [
        ('doa2verm.ic22', 0x0000000, 0x0400000, 0x94b16f08), ('mpr-22100.ic1', 0x0800000, 0x0800000, 0x92a53e5e),
        ('mpr-22101.ic2', 0x1000000, 0x0800000, 0x14cd7dce), ('mpr-22102.ic3', 0x1800000, 0x0800000, 0x34e778b1),
        ('mpr-22103.ic4', 0x2000000, 0x0800000, 0x6f3db8df), ('mpr-22104.ic5', 0x2800000, 0x0800000, 0xfcc2787f),
        ('mpr-22105.ic6', 0x3000000, 0x0800000, 0x3e2da942), ('mpr-22106.ic7', 0x3800000, 0x0800000, 0x03aceaaf),
        ('mpr-22107.ic8', 0x4000000, 0x0800000, 0x6f1705e4), ('mpr-22108.ic9', 0x4800000, 0x0800000, 0xd34d3d8a),
        ('mpr-22109.ic10', 0x5000000, 0x0800000, 0x00ef44dd), ('mpr-22110.ic11', 0x5800000, 0x0800000, 0xa193b577),
        ('mpr-22111.ic12s', 0x6000000, 0x0800000, 0x55dddebf), ('mpr-22112.ic13s', 0x6800000, 0x0800000, 0xc5ffe564),
        ('mpr-22113.ic14s', 0x7000000, 0x0800000, 0x12e7adf0), ('mpr-22114.ic15s', 0x7800000, 0x0800000, 0xd181d0a0),
        ('mpr-22115.ic16s', 0x8000000, 0x0800000, 0xee2c842d), ('mpr-22116.ic17s', 0x8800000, 0x0800000, 0x224ab770),
        ('mpr-22117.ic18s', 0x9000000, 0x0800000, 0x884a45a9), ('mpr-22118.ic19s', 0x9800000, 0x0800000, 0x8d631cbf),
        ('mpr-22119.ic20s', 0xa000000, 0x0800000, 0xd608fa86), ('mpr-22120.ic21s', 0xa800000, 0x0800000, 0xa30facb4)],
        ('841-0003.sf', 0x84, 0x3a119a17)),
    'ggram2': (None, 0x6000000, 0x28074a61, 'japan', [
        ('epr-21820.ic22', 0x0000000, 0x0200000, 0x0a198278), ('epr-21820.ic22', 0x0200000, 0x0200000, 0x0a198278),
        ('mpr-21821.ic1', 0x0800000, 0x0800000, 0xed127b65), ('mpr-21823.ic3', 0x1800000, 0x0800000, 0xa304b528),
        ('mpr-21824.ic4', 0x2000000, 0x0800000, 0x6cf92c79), ('mpr-21825.ic5', 0x2800000, 0x0800000, 0xebac834e),
        ('mpr-21826.ic6', 0x3000000, 0x0800000, 0xda00dcb6), ('mpr-21827.ic7', 0x3800000, 0x0800000, 0x40874dc1),
        ('mpr-21829.ic9', 0x4800000, 0x0800000, 0xc5553df2), ('mpr-21830.ic10', 0x5000000, 0x0800000, 0xe01ceb86),
        ('mpr-21831.ic11', 0x5800000, 0x0800000, 0x751848d0)],
        None),
    'gundmct': (None, 0xa800000, 0x000e8010, 'usa', [
        ('epr-23638.ic22', 0x0000000, 0x0400000, 0x03e8600d), ('mpr-23628.ic1', 0x0800000, 0x1000000, 0x8668ba2f),
        ('mpr-23629.ic2', 0x1800000, 0x1000000, 0xb60f3048), ('mpr-23630.ic3', 0x2800000, 0x1000000, 0x0b47643f),
        ('mpr-23631.ic4', 0x3800000, 0x1000000, 0xdbd863c9), ('mpr-23632.ic5', 0x4800000, 0x1000000, 0x8c008562),
        ('mpr-23633.ic6', 0x5800000, 0x1000000, 0xca104486), ('mpr-23634.ic7', 0x6800000, 0x1000000, 0x32bf6938),
        ('mpr-23635.ic8', 0x7800000, 0x1000000, 0xf9279277), ('mpr-23636.ic9', 0x8800000, 0x1000000, 0x57199e9f),
        ('mpr-23637.ic10', 0x9800000, 0x1000000, 0x737b5dff)],
        None),
    'hmgeo': (None, 0x6000000, 0x00038510, 'usa', [
        ('epr-23716a.ic22', 0x0000000, 0x0400000, 0xc5cb0d3b), ('mpr-23705.ic1', 0x0800000, 0x0800000, 0x2549b57d),
        ('mpr-23706.ic2', 0x1000000, 0x0800000, 0x9f21865c), ('mpr-23707.ic3', 0x1800000, 0x0800000, 0xba2f42cd),
        ('mpr-23708.ic4', 0x2000000, 0x0800000, 0x19c4e61b), ('mpr-23709.ic5', 0x2800000, 0x0800000, 0x676430b3),
        ('mpr-23710.ic6', 0x3000000, 0x0800000, 0x5d32dba3), ('mpr-23711.ic7', 0x3800000, 0x0800000, 0x650df507),
        ('mpr-23712.ic8', 0x4000000, 0x0800000, 0x154f10ce), ('mpr-23713.ic9', 0x4800000, 0x0800000, 0x2969bac7),
        ('mpr-23714.ic10', 0x5000000, 0x0800000, 0xda462c44), ('mpr-23715.ic11', 0x5800000, 0x0800000, 0xc750abbd)],
        None),
    'pjustic': (None, 0xb800000, 0x000725d0, 'usa', [
        ('epr-23548b.ic22', 0x0000000, 0x0400000, 0xd0dbdf40), ('mpr-23537.ic1', 0x0800000, 0x1000000, 0xa2462770),
        ('mpr-23538.ic2', 0x1800000, 0x1000000, 0xe4480832), ('mpr-23539.ic3', 0x2800000, 0x1000000, 0x97e3f7f5),
        ('mpr-23540.ic4', 0x3800000, 0x1000000, 0xb9e92d21), ('mpr-23541.ic5', 0x4800000, 0x1000000, 0x95b8a9c6),
        ('mpr-23542.ic6', 0x5800000, 0x1000000, 0xdfd490f5), ('mpr-23543.ic7', 0x6800000, 0x1000000, 0x66847ebd),
        ('mpr-23544.ic8', 0x7800000, 0x1000000, 0xd1f5b460), ('mpr-23545.ic9', 0x8800000, 0x1000000, 0x60bd692f),
        ('mpr-23546.ic10', 0x9800000, 0x1000000, 0x85db2248), ('mpr-23547.ic11', 0xa800000, 0x1000000, 0x18b369c7)],
        None),
    'pstone': (None, 0x4800000, 0x000e69c1, 'usa', [
        ('epr-21597.ic22', 0x0000000, 0x0200000, 0x62c7acc0), ('epr-21597.ic22', 0x0200000, 0x0200000, 0x62c7acc0),
        ('mpr-21589.ic1', 0x0800000, 0x0800000, 0x2fa66608), ('mpr-21590.ic2', 0x1000000, 0x0800000, 0x6341b399),
        ('mpr-21591.ic3', 0x1800000, 0x0800000, 0x7f2d99aa), ('mpr-21592.ic4', 0x2000000, 0x0800000, 0x6ebe3b25),
        ('mpr-21593.ic5', 0x2800000, 0x0800000, 0x84366f3e), ('mpr-21594.ic6', 0x3000000, 0x0800000, 0xddfa0467),
        ('mpr-21595.ic7', 0x3800000, 0x0800000, 0x7ab218f7), ('mpr-21596.ic8', 0x4000000, 0x0800000, 0xf27dbdc5)],
        None),
    'pstone2': (None, 0x5000000, 0x000b8dc0, 'usa', [
        ('epr-23127.ic22', 0x0000000, 0x0400000, 0x185761d6), ('mpr-23118.ic1', 0x0800000, 0x0800000, 0xc69f3c3c),
        ('mpr-23119.ic2', 0x1000000, 0x0800000, 0xa80d444d), ('mpr-23120.ic3', 0x1800000, 0x0800000, 0xc285dd64),
        ('mpr-23121.ic4', 0x2000000, 0x0800000, 0x1f3f6505), ('mpr-23122.ic5', 0x2800000, 0x0800000, 0x5e403a12),
        ('mpr-23123.ic6', 0x3000000, 0x0800000, 0x4b71078b), ('mpr-23124.ic7', 0x3800000, 0x0800000, 0x508c0207),
        ('mpr-23125.ic8', 0x4000000, 0x0800000, 0xb9938bbc), ('mpr-23126.ic9', 0x4800000, 0x0800000, 0xfbb0325b)],
        None),
    'slasho': (None, 0x9000000, 0x281a66ca, 'usa', [
        ('epr-23341.ic22', 0x0000000, 0x0400000, 0x477fa123), ('mpr-23324.ic1', 0x0800000, 0x0800000, 0x8624493a),
        ('mpr-23325.ic2', 0x1000000, 0x0800000, 0xf952d0d4), ('mpr-23326.ic3', 0x1800000, 0x0800000, 0x6c5ce16e),
        ('mpr-23327.ic4', 0x2000000, 0x0800000, 0x1b3d02a0), ('mpr-23328.ic5', 0x2800000, 0x0800000, 0x50053662),
        ('mpr-23329.ic6', 0x3000000, 0x0800000, 0x96148e80), ('mpr-23330.ic7', 0x3800000, 0x0800000, 0x15f2f9a1),
        ('mpr-23331.ic8', 0x4000000, 0x0800000, 0xa084ab51), ('mpr-23332.ic9', 0x4800000, 0x0800000, 0x50539e17),
        ('mpr-23333.ic10', 0x5000000, 0x0800000, 0x29891831), ('mpr-23334.ic11', 0x5800000, 0x0800000, 0xc1ad0614),
        ('mpr-23335.ic12s', 0x6000000, 0x0800000, 0xfaeb25ed), ('mpr-23336.ic13s', 0x6800000, 0x0800000, 0x63589d0f),
        ('mpr-23337.ic14s', 0x7000000, 0x0800000, 0x2bc46263), ('mpr-23338.ic15s', 0x7800000, 0x0800000, 0x323e4db2),
        ('mpr-23339.ic16s', 0x8000000, 0x0800000, 0xfd8c2736), ('mpr-23340.ic17s', 0x8800000, 0x0800000, 0x001604f8)],
        None),
    'spawn': (None, 0x5800000, 0x00078d01, 'usa', [
        ('epr-22977b.ic22', 0x0000000, 0x0400000, 0x814ff5d1), ('mpr-22967.ic1', 0x0800000, 0x0800000, 0x78c7d914),
        ('mpr-22968.ic2', 0x1000000, 0x0800000, 0x8c4ae1bb), ('mpr-22969.ic3', 0x1800000, 0x0800000, 0x2928627c),
        ('mpr-22970.ic4', 0x2000000, 0x0800000, 0x12e27ffd), ('mpr-22971.ic5', 0x2800000, 0x0800000, 0x993d2bce),
        ('mpr-22972.ic6', 0x3000000, 0x0800000, 0xe0f75067), ('mpr-22973.ic7', 0x3800000, 0x0800000, 0x698498ca),
        ('mpr-22974.ic8', 0x4000000, 0x0800000, 0x20983c51), ('mpr-22975.ic9', 0x4800000, 0x0800000, 0x0d3c70d1),
        ('mpr-22976.ic10', 0x5000000, 0x0800000, 0x092d8063)],
        None),
    'toukon4': (None, 0x10000000, 0x052e2901, 'japan', [
        ('trf1vera.2f', 0x0000000, 0x0800000, 0x862e673d), ('trf1vera.2d', 0x0800000, 0x0800000, 0x59a935c9),
        ('trf1ma1.4n', 0x1000000, 0x1000000, 0xb1b3ab96), ('trf1ma2.4m', 0x2000000, 0x1000000, 0xa27d3dda),
        ('trf1ma3.4l', 0x3000000, 0x1000000, 0x345ec434), ('trf1ma4.4k', 0x4000000, 0x1000000, 0xfc47a104),
        ('trf1ma5.4j', 0x5000000, 0x1000000, 0xe1bb077d), ('trf1ma6.4h', 0x6000000, 0x1000000, 0xabae4d06),
        ('trf1ma7.4f', 0x7000000, 0x1000000, 0x19d0092a), ('trf1ma8.4e', 0x8000000, 0x1000000, 0x6fbf34ab),
        ('trf1ma9.4d', 0x9000000, 0x1000000, 0x2fa36c5d), ('trf1ma10.4c', 0xa000000, 0x1000000, 0xbc866a37),
        ('trf1ma11.4b', 0xb000000, 0x1000000, 0x68d11482), ('trf1ma12.6p', 0xc000000, 0x1000000, 0xa7c3bd3c),
        ('trf1ma13.6n', 0xd000000, 0x1000000, 0xe52d41fe), ('trf1ma14.6m', 0xe000000, 0x1000000, 0x87cb31a0),
        ('trf1ma15.6l', 0xf000000, 0x1000000, 0x42d318c5)],
        None),
    'toyfight': (None, 0x8000000, 0x2802ca85, 'usa', [
        ('epr-22035.ic22', 0x0000000, 0x0400000, 0xdbc76493), ('mpr-22025.ic1', 0x0800000, 0x0800000, 0x30237202),
        ('mpr-22026.ic2', 0x1000000, 0x0800000, 0xf28e71ff), ('mpr-22027.ic3', 0x1800000, 0x0800000, 0x1a84632d),
        ('mpr-22028.ic4', 0x2000000, 0x0800000, 0x2b34ccba), ('mpr-22029.ic5', 0x2800000, 0x0800000, 0x8162953a),
        ('mpr-22030.ic6', 0x3000000, 0x0800000, 0x5bf5fed6), ('mpr-22031.ic7', 0x3800000, 0x0800000, 0xee7c40cc),
        ('mpr-22032.ic8', 0x4000000, 0x0800000, 0x3c48c9ba), ('mpr-22033.ic9', 0x4800000, 0x0800000, 0x5fe5586e),
        ('mpr-22034.ic10', 0x5000000, 0x0800000, 0x3aa5ce5e)],
        None),
    'vtennis': (None, 0x6000000, 0x2803eb15, 'usa', [
        ('epr-22927.ic22', 0x0000000, 0x0400000, 0x89781723), ('mpr-22916.ic1', 0x0800000, 0x0800000, 0x903873e5),
        ('mpr-22917.ic2', 0x1000000, 0x0800000, 0x5f020fa6), ('mpr-22918.ic3', 0x1800000, 0x0800000, 0x3c3bf533),
        ('mpr-22919.ic4', 0x2000000, 0x0800000, 0x3d8dd003), ('mpr-22920.ic5', 0x2800000, 0x0800000, 0xefd781d4),
        ('mpr-22921.ic6', 0x3000000, 0x0800000, 0x79e75be1), ('mpr-22922.ic7', 0x3800000, 0x0800000, 0x44bd3883),
        ('mpr-22923.ic8', 0x4000000, 0x0800000, 0x9ebdf0f8), ('mpr-22924.ic9', 0x4800000, 0x0800000, 0xecde9d57),
        ('mpr-22925.ic10', 0x5000000, 0x0800000, 0x81057e42), ('mpr-22926.ic11', 0x5800000, 0x0800000, 0x57eec89d)],
        None),
    'virnba': (None, 0xb000000, 0x00000000, 'usa', [
        ('epr-23073.ic22', 0x0000000, 0x0400000, 0xce5c3d28), ('mpr-22928.ic1', 0x0800000, 0x0800000, 0x63245c98),
        ('mpr-22929.ic2', 0x1000000, 0x0800000, 0xeea89d21), ('mpr-22930.ic3', 0x1800000, 0x0800000, 0x2fbefa9a),
        ('mpr-22931.ic4', 0x2000000, 0x0800000, 0x7332e559), ('mpr-22932.ic5', 0x2800000, 0x0800000, 0xef80e18c),
        ('mpr-22933.ic6', 0x3000000, 0x0800000, 0x6a374076), ('mpr-22934.ic7', 0x3800000, 0x0800000, 0x72f3ee15),
        ('mpr-22935.ic8', 0x4000000, 0x0800000, 0x35fda6e9), ('mpr-22936.ic9', 0x4800000, 0x0800000, 0xb26df107),
        ('mpr-22937.ic10', 0x5000000, 0x0800000, 0x477a374b), ('mpr-22938.ic11', 0x5800000, 0x0800000, 0xd59431a4),
        ('mpr-22939.ic12s', 0x6000000, 0x0800000, 0xb31d3e6d), ('mpr-22940.ic13s', 0x6800000, 0x0800000, 0x90a81fbf),
        ('mpr-22941.ic14s', 0x7000000, 0x0800000, 0x8a72a77d), ('mpr-22942.ic15s', 0x7800000, 0x0800000, 0x710f709f),
        ('mpr-22943.ic16s', 0x8000000, 0x0800000, 0xc544f593), ('mpr-22944.ic17s', 0x8800000, 0x0800000, 0xcb096baa),
        ('mpr-22945.ic18s', 0x9000000, 0x0800000, 0xf2f914e8), ('mpr-22946.ic19s', 0x9800000, 0x0800000, 0xc79696c5),
        ('mpr-22947.ic20s', 0xa000000, 0x0800000, 0x5e5eb595), ('mpr-22948.ic21s', 0xa800000, 0x0800000, 0x1b0de917)],
        None),
    'vs2_2k': (None, 0x8000000, 0x28088b08, 'usa', [
        ('epr-21929c.ic22', 0x0000000, 0x0400000, 0x831af08a), ('mpr-21924.ic1', 0x0800000, 0x0800000, 0xf91ef69b),
        ('mpr-21925.ic2', 0x1000000, 0x0800000, 0x40128a67), ('mpr-21911.ic3', 0x1800000, 0x0800000, 0x19708b3c),
        ('mpr-21926.ic4', 0x2000000, 0x0800000, 0xb082379b), ('mpr-21913.ic5', 0x2800000, 0x0800000, 0xa3bc1a47),
        ('mpr-21914.ic6', 0x3000000, 0x0800000, 0xb1dfada7), ('mpr-21915.ic7', 0x3800000, 0x0800000, 0x1c189e28),
        ('mpr-21916.ic8', 0x4000000, 0x0800000, 0x55bcb652), ('mpr-21917.ic9', 0x4800000, 0x0800000, 0x81daa7bc),
        ('mpr-21918.ic10', 0x5000000, 0x0800000, 0xa5cd42ad), ('mpr-21919.ic11', 0x5800000, 0x0800000, 0xcc1a4ed9),
        ('mpr-21920.ic12s', 0x6000000, 0x0800000, 0x9452c5fb), ('mpr-21921.ic13s', 0x6800000, 0x0800000, 0xd6346491),
        ('mpr-21922.ic14s', 0x7000000, 0x0800000, 0xa1901e1e), ('mpr-21923.ic15s', 0x7800000, 0x0400000, 0xd127d9a5)],
        None),
    'wwfroyal': (None, 0x8800000, 0x281627c3, 'usa', [
        ('epr-22261.ic22', 0x0000000, 0x0400000, 0x60e5a6cd), ('mpr-22262.ic1', 0x0800000, 0x1000000, 0xf18c7920),
        ('mpr-22263.ic2', 0x1800000, 0x1000000, 0x5a397a54), ('mpr-22264.ic3', 0x2800000, 0x1000000, 0xedca701e),
        ('mpr-22265.ic4', 0x3800000, 0x1000000, 0x7dfe71a1), ('mpr-22266.ic5', 0x4800000, 0x1000000, 0x3e9ac148),
        ('mpr-22267.ic6', 0x5800000, 0x1000000, 0x67ec1027), ('mpr-22268.ic7', 0x6800000, 0x1000000, 0x536f5eea),
        ('mpr-22269.ic8', 0x7800000, 0x1000000, 0x6c0cf740)],
        None),
    'marstv': (None, 0x8000000, 0x280b8ef5, 'japan', [
        ('epr-22993.ic22', 0x0000000, 0x0200000, 0x6f4acc31), ('epr-22993.ic22', 0x0200000, 0x0200000, 0x6f4acc31),
        ('mpr-22978.ic1', 0x0800000, 0x0800000, 0xaa8778da), ('mpr-22979.ic2', 0x1000000, 0x0800000, 0x9e6a0b10),
        ('mpr-22980.ic3', 0x1800000, 0x0800000, 0x82151ac3), ('mpr-22981.ic4', 0x2000000, 0x0800000, 0x3832e88a),
        ('mpr-22982.ic5', 0x2800000, 0x0800000, 0xdcbee0aa), ('mpr-22983.ic6', 0x3000000, 0x0800000, 0x9abf4bd8),
        ('mpr-22984.ic7', 0x3800000, 0x0800000, 0x9e0b73a0), ('mpr-22985.ic8', 0x4000000, 0x0800000, 0x886b6255),
        ('mpr-22986.ic9', 0x4800000, 0x0800000, 0x3b28e1d5), ('mpr-22987.ic10', 0x5000000, 0x0800000, 0x62cbad4b),
        ('mpr-22988.ic11', 0x5800000, 0x0800000, 0x72b40a0e), ('mpr-22989.ic12s', 0x6000000, 0x0800000, 0xb2cc74e7),
        ('mpr-22990.ic13s', 0x6800000, 0x0800000, 0x653dc7ad), ('mpr-22991.ic14s', 0x7000000, 0x0800000, 0x0c20f313),
        ('mpr-22992.ic15s', 0x7800000, 0x0800000, 0x5eb6c4c6)],
        None),
    'ntvmys': (None, 0x9800000, 0x281a6263, 'japan', [
        # its EPR is 2 MB (Flycast lists 4 MB): twice, as a 2 MB EPR sits on the board
        ('epr-23419a.ic22', 0x0000000, 0x0200000, 0x8639d1e5), ('epr-23419a.ic22', 0x0200000, 0x0200000, 0x8639d1e5),
        ('rom1.ic1s', 0x0800000, 0x0800000, 0x5f11a3ec),
        ('rom2.ic2s', 0x1000000, 0x0800000, 0x0d46bfe5), ('rom3.ic3s', 0x1800000, 0x0800000, 0xac5c846e),
        ('rom4.ic4s', 0x2000000, 0x0800000, 0x6cb2153f), ('rom5.ic5s', 0x2800000, 0x0800000, 0xfd70ef17),
        ('rom6.ic6s', 0x3000000, 0x0800000, 0xe52afefa), ('rom7.ic7s', 0x3800000, 0x0800000, 0x976b929d),
        ('rom8.ic8s', 0x4000000, 0x0800000, 0x7914b241), ('rom9.ic9s', 0x4800000, 0x0800000, 0x2c50b20c),
        ('rom10.ic10s', 0x5000000, 0x0800000, 0xa4b8fbc8), ('rom11.ic11s', 0x5800000, 0x0800000, 0x8a7dbf32),
        ('rom13.ic13s', 0x6800000, 0x0800000, 0x523a20f9), ('rom14.ic14s', 0x7000000, 0x0800000, 0x5ddf6931),
        ('rom15.ic15s', 0x7800000, 0x0800000, 0x1ef1cbed), ('rom16.ic16s', 0x8000000, 0x0800000, 0x82fa259a),
        ('rom17.ic17s', 0x8800000, 0x0800000, 0x6c1207d4), ('rom18.ic18s', 0x9000000, 0x0800000, 0xeb8201b0)],
        None),
}
# Preliminary (2026-12-05, the owner: work in progress, as the Atomiswave core's): their MPEG Sofdec movies need YUV
# and stride textures the renderer does not draw yet (garbage in the movie's place)
# Mirai Yosou Studio (2026-12-06, the owner): it stops at its call-the-staff page (a touch screen and printer the core lacks)
PRELIM = {'ntvmys'}


# each build's set: its folder under <out dir> and its core's name (the rbf's name up to "_<date>")
SETS = {'_DV1': 'NaomiDV1', '_HDMI': 'NaomiHDMI'}


def mra_dir(out, game):
    """where a game's .mra goes under out: _preliminary/ for PRELIM's; a clone of a game here (GAMES' parent) in
    _alternatives/_<the parent's name>/"""
    parent = GAMES[game][0] if GAMES[game][0] in GAMES else None
    d = os.path.join(out, '_preliminary') if (parent or game) in PRELIM else out
    return os.path.join(d, '_alternatives', '_' + NAMES[parent]) if parent else d


# The .mra names (2026-12-05, the owner): MAME 0.289's descriptions, ':' and '/' written ' - ' as the netboot converter's
NAMES = {
    'gwing2': 'Giga Wing 2',
    'zerogu2': 'Zero Gunner 2',
    'csmash': 'Cosmic Smash (Rev A)',
    'cspike': 'Cannon Spike - Gun Spike',
    'doa2m': 'Dead or Alive 2 Millennium',
    'ggram2': 'Giant Gram - All Japan Pro Wrestling 2 (Japan)',
    'gundmct': 'Mobile Suit Gundam - Federation Vs. Zeon',
    'hmgeo': 'Heavy Metal - Geomatrix (Rev B)',
    'pjustic': 'Project Justice - Moero! Justice Gakuen (Rev B)',
    'pstone': 'Power Stone',
    'pstone2': 'Power Stone 2',
    'slasho': 'Slashout',
    'spawn': "Spawn - In the Demon's Hand (Rev B)",
    'toukon4': 'Shin Nihon Pro Wrestling Toukon Retsuden 4 Arcade Edition (Japan, TRF1 Ver.A)',
    'toyfight': 'Toy Fighter',
    'vtennis': 'Virtua Tennis - Power Smash',
    'virnba': 'Virtua NBA (USA)',
    'vs2_2k': 'Virtua Striker 2 Ver. 2000 (Rev C)',
    'wwfroyal': 'WWF Royal Rumble',
    'marstv': 'Kasei Channel Mars TV (Japan)',
    'ntvmys': 'Nittere Shiki! Mirai Yosou Studio - NTV Future Forecast Studio (Japan, Rev A)',
    'capsnk': 'Capcom Vs. SNK - Millennium Fight 2000 (Rev C)',
    'capsnka': 'Capcom Vs. SNK - Millennium Fight 2000 (Rev A)',
    'capsnkb': 'Capcom Vs. SNK - Millennium Fight 2000',
    'ggx': 'Guilty Gear X',
    'mvsc2u': 'Marvel Vs. Capcom 2 - New Age of Heroes (USA, Rev A)',
    'puyoda': 'Puyo Puyo Da! (Japan)',
}
# Each game's buttons, JVS buttons 1 to 6 (the core's A to F), with a default place on a pad (MiSTer's names: A right,
# B bottom, X top, Y left). Only these can be mapped in the OSD. Names from Flycast's naomi_roms_input.h, and where it
# has only generic ones (2026-12-05, the owner: every game's actions named) from the games' manuals, MAME's naomi.cpp
# and the games' own descriptions: Virtua Tennis's Shot and Lob; Giga Wing 2's Shot (held: the reflect barrier) and
# Bomb; Zero Gunner 2's Shot and Turn (both: the option attack); Gundam's Shoot, Melee, Jump and Search (switch target);
# Spawn's Attack, Jump, Weapon Change and View; Power Stone 2's Attack, Jump and Action (Flycast's "Punch, Jump,
# Attack" mislabels it); Toukon Retsuden 4's from its official play page's panel (top row submission, throw, strike;
# bottom row special, change opponent); Puyo Puyo Da!'s Star alone (its four arrows are the stick's directions).
# Mars TV's three buttons are the stick's directions (MAME: up the large or red, left the medium or yellow, right the
# small or blue), and Mirai Yosou Studio is played on a touch screen: no JVS buttons in either.
BUTTONS = {
    'capsnk': (('Light Punch', 'Heavy Punch', '-', 'Light Kick', 'Heavy Kick'), ('Y', 'X', '-', 'B', 'A')),
    'ggx': (('Punch', 'Kick', 'Slash', 'Heavy Slash'), ('Y', 'B', 'X', 'A')),
    'mvsc2u': (('Light Punch', 'Strong Punch', 'Assist A', 'Light Kick', 'Strong Kick', 'Assist B'),
               ('Y', 'X', 'L', 'B', 'A', 'R')),
    'puyoda': (('Star',), ('A',)),
    'gwing2': (('Shot', 'Bomb'), ('B', 'A')),
    'zerogu2': (('Shot', 'Turn'), ('B', 'A')),
    'csmash': (('Smash', 'Jump'), ('B', 'A')),
    'cspike': (('Shoot', 'Attack', 'Mark'), ('Y', 'B', 'A')),
    'doa2m': (('Free', 'Punch', 'Kick'), ('Y', 'B', 'A')),
    'ggram2': (('Attack', 'Hold', 'Throw', 'Move'), ('Y', 'X', 'B', 'A')),
    'gundmct': (('Shoot', 'Melee', 'Jump', 'Search'), ('Y', 'X', 'B', 'A')),
    'hmgeo': (('Fire', 'Attack', 'Jump', 'Target'), ('Y', 'X', 'B', 'A')),
    'pjustic': (('Light Punch', 'Heavy Punch', 'Light Kick', 'Heavy Kick'), ('Y', 'X', 'B', 'A')),
    'pstone': (('Punch', 'Kick', 'Jump'), ('Y', 'B', 'A')),
    'pstone2': (('Attack', 'Jump', 'Action'), ('Y', 'B', 'A')),
    'slasho': (('Blade', 'Charge', 'Jump', 'Shift'), ('Y', 'X', 'B', 'A')),
    'spawn': (('Attack', 'Jump', 'Weapon Change', 'View'), ('Y', 'B', 'X', 'A')),
    'toukon4': (('Submission', 'Throw', 'Strike', 'Special', 'Change Target'), ('Y', 'X', 'R', 'B', 'A')),
    'toyfight': (('Punch', 'Kick', 'Dodge'), ('Y', 'B', 'A')),
    'vtennis': (('Shot', 'Lob'), ('B', 'A')),
    'virnba': (('Pass', 'Shoot'), ('B', 'A')),
    'vs2_2k': (('Long Pass', 'Shoot', 'Short Pass'), ('Y', 'B', 'A')),
    'wwfroyal': (('Attack', 'Grapple', 'Support'), ('Y', 'B', 'A')),
    'marstv': ((), ()),
    'ntvmys': ((), ()),
}
BUTTONS['capsnka'] = BUTTONS['capsnkb'] = BUTTONS['capsnk']


def zips_of(game):
    parent = GAMES[game][0]
    return [game + '.zip'] + ([parent + '.zip'] if parent else [])


def buttons(game):
    names, pad = BUTTONS[game]
    used = len([n for n in names if n != '-'])
    shown = list(names) + ['-'] * (6 - len(names)) + ['Start', 'Coin', 'Test', 'Service']
    default = list(pad) + ['-'] * (6 - len(pad)) + ['Start', 'Select', '-', '-']
    return '  <buttons names="%s" default="%s" count="%d"/>' % (','.join(shown), ','.join(default), used)


def halfwords(s):
    """SH-4 code as a listing shows it (16-bit words, spaces ignored) to the bytes in ROM (little endian)"""
    s = s.replace(' ', '')
    return b''.join(bytes.fromhex(s[i + 2:i + 4] + s[i:i + 2]) for i in range(0, len(s), 4))


# Capcom vs. SNK (all three revisions: the same code at the same addresses; cartridge offset = RAM - 0x0C020000).
# The game polls its inputs at each vertical blank (a callback at 0x0C0218D4: the Maple poll, then 0x0C0212A8 works
# out current/previous/pressed/released, then 0x0C0215AC copies them into the sets the game reads) while its main loop
# (0x0C02E94E) runs a frame when it can. Below 60 frames a second the main loop reads every other poll, and a press
# whose one-poll "pressed" bit falls on a skipped poll is lost: on the core the title and the groove select run at 30
# (docs/naomi.md, "Capcom vs. SNK's groove select"). The patch works the inputs out in the main loop instead, once an
# iteration, so that every press is seen; at 60 frames a second the game sees what it did before:
#   0x190E  the callback keeps the Maple poll; its calls of 0x0C0212A8 and 0x0C0215AC become NOPs
#   0x1570  the auto-repeat routine (the main loop calls it for P1 then P2, before the game logic), written shorter,
#           runs on into 0x0C0215AC after P2's call (P1's poll set address has bit 2 set, P2's not)
#   0x15AC  0x0C0215AC, shorter: it calls 0x0C0212A8 first, then copies P1 and P2 (pressed and released against the
#           last copy, which is what 0x0C0212A8 now gives too); the player areas after, as before
CVS_INPUT = [
    (0x001570,
     'e038 e500 0455 6341 8541 3030 8b12 e03a 034d e51e 7301 0435 024d 622d 3257 8b0b 024d e323 622d 3237 8b06 0455 '
     'e038 6241 a002 0425 e03a 0455 000b 0009',
     'e038 e500 0455 6341 8541 3030 8b0f e03a 034d e51e 7301 0435 633d 3357 8b09 e223 3327 8b06 0455 e038 6241 a002 '
     '0425 e03a 0455 6043 c804 8901 000b 0009'),
    (0x0015AC,
     'd538 d737 d638 6473 2fe6 2fd6 4f22 6351 2431 8551 8141 8552 8142 8554 8144 e038 035d 6543 753c 0435 6361 2531 '
     '8561 8151 8562 8152 8564 8154 e038 036d d62b 0535',
     '2fe6 2fd6 4f22 be79 0009 d536 d434 d636 6143 6011 6351 8111 2131 6207 2239 6337 2039 8114 6023 8112 e038 035d '
     '0135 713c 3560 8fee 753c 6543 753c d62c 0009 0009'),
    (0x00190E, 'bccb 0009 be4b', '0009 0009 0009'),
]
PATCHES = {'capsnk': CVS_INPUT, 'capsnka': CVS_INPUT, 'capsnkb': CVS_INPUT}

# Speed patches (2026-12-28): the cartridge games whose program holds the strip library the Atomiswave core rewrote for
# the core's CPU (Dolphin Blue's: triangle strips, near-plane clipper, lit and blended vertices; the same results bit
# for bit, 1.2 to 1.8 times as fast a call). The netboot converter writes the same rewrites into the .mras of these
# games' netboot images, whose program is the cartridge's at the same offsets; so they are its, from its STRIP_RUNS,
# STRIP_LIB and strip_lib(), read from naomi_netboot_converter.sh beside this file (one table for both). By game: the
# netboot image's CRC in its STRIP_LIB, the CRC-32 of the cartridge bytes the rewrites replace (checked before they
# are written). Toukon Retsuden 4 holds the library too but is left out, as from the converter: patched, 10 s after
# boot (Flycast, 2026-12-28) it writes out what the original doesn't, a 16-pixel character every 8 fields (likely a
# check of its program, as Jingi Storm's); the original at 180 or 220 MHz only draws its pictures earlier or later.
SPEED = {'puyoda': (0x3A55075D, 0x4A84DD6E), 'wwfroyal': (0x62B02128, 0x0040FF59)}
SPEED_WHAT = ("the Atomiswave core's speed patches: its strip library (triangle strips, near-plane clipper, lit and "
              "blended vertices), rewritten for the core's CPU")
# And (2026-12-28) the games whose program holds the SDK vertex routine with the two-vertex path the converter's NM_VTX
# rewrites (its NM_VTX_B, the same bytes; the netboot images of these games have it too, Virtua Tennis's at another
# offset): by game, the cartridge offset of that path's one copy. The bytes it replaces are the same in each (CRC-32
# SPEED_VTX_OLD).
SPEED_VTX = {'vs2_2k': 0x11B28, 'vtennis': 0x8DEE8, 'virnba': 0xA9708}
SPEED_VTX_OLD = 0x9F4F1F59
SPEED_VTX_WHAT = "a speed patch: the SDK vertex routine's two-vertex path, rewritten for the core's CPU"
# And (2026-12-28) the cartridge sets whose program holds the routine's newer version (the converter's NM_VTX2_B; the
# netboot images of these games have it at the same offsets): by game, the cartridge offset of that path's one copy
# the load table loads. The bytes it replaces are the same in each (CRC-32 SPEED_VTX2_OLD).
SPEED_VTX2 = {'gundmct': 0xED4F2, 'pstone2': 0x15DDD2, 'zerogu2': 0x39F22}
SPEED_VTX2_OLD = 0xB13DA3B1
_strip = {}


def _converter():
    """the converter's tables (STRIP_WHAT to speed_patches, NM_VTX_B and NM_VTX2_B), read once"""
    if not _strip:
        src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'naomi_netboot_converter.sh'),
                   encoding='utf-8').read()
        _strip['struct'] = struct
        exec(src[src.index('\nSTRIP_WHAT = '):src.index('\ndef speed_patches')], _strip)
        exec(src[src.index('\nNM_VTX_B = '):src.index('\nNM_VTX = ')], _strip)
    return _strip


def speed(game):
    """[(cartridge offset, bytes)]: the game's speed patches (SPEED, SPEED_VTX, SPEED_VTX2)"""
    if game in SPEED_VTX:
        return [(SPEED_VTX[game], _converter()['NM_VTX_B'])]
    if game in SPEED_VTX2:
        return [(SPEED_VTX2[game], _converter()['NM_VTX2_B'])]
    if game not in SPEED:
        return []
    return _converter()['strip_lib'](SPEED[game][0])


def apply_patches(game, cart):
    """the game's patches applied to its cartridge region (a bytearray), each checked against the bytes it replaces"""
    for off, old, new in PATCHES.get(game, []):
        old, new = halfwords(old), halfwords(new)
        assert len(old) == len(new), (game, hex(off))
        if cart[off:off + len(old)] != old:
            sys.exit('%s: the program at cartridge offset %X is not what the patch expects' % (game, off))
        cart[off:off + len(new)] = new
    ps = speed(game)
    if ps:
        if zlib.crc32(b''.join(bytes(cart[o:o + len(d)]) for o, d in ps)) != (
                SPEED[game][1] if game in SPEED else SPEED_VTX_OLD if game in SPEED_VTX else SPEED_VTX2_OLD):
            sys.exit('%s: the program is not what the speed patches expect' % game)
        for o, d in ps:
            cart[o:o + len(d)] = d


def header(game):
    parent, size, key, bios, parts, romid = GAMES[game]
    h = struct.pack('<4I', 0x314F414E, 0, size, key) + game.encode().ljust(16, b'\0')
    return h + bytes(0x100 - len(h))


def segments(game):
    """the cartridge region as (offset, length, part or None for a gap)"""
    parent, size, key, bios, parts, romid = GAMES[game]
    segs, pos = [], 0
    for name, off, ln, crc in sorted(parts, key=lambda p: p[1]):
        assert off >= pos, game
        if off > pos:
            segs.append((pos, off - pos, None))
        segs.append((off, ln, (name, crc)))
        pos = off + ln
    if pos < size:
        segs.append((pos, size - pos, None))
    return segs


def pieces(game):
    """the segments grouped into <rom>s of at most PIECE bytes (gaps split as needed)"""
    out, cur, cur_len = [], [], 0
    for off, ln, part in segments(game):
        while ln:
            room = PIECE - cur_len
            if room == 0 or (part and ln > room):
                out.append(cur)
                cur, cur_len, room = [], 0, PIECE
            take = ln if part else min(ln, room)
            cur.append((off, take, part))
            cur_len += take
            off += take
            ln -= take
    if cur:
        out.append(cur)
    return out


def hexbytes(b):
    return ' '.join('%02X' % x for x in b)


def mra(game, core='NaomiDV1'):
    parent, size, key, bios, parts, romid = GAMES[game]
    zl = '|'.join(zips_of(game))
    bn, bs, bc = BIOSES[bios]
    L = ['<misterromdescription>',
         '  <name>%s</name>' % NAMES[game],
         '  <setname>%s</setname>' % game,
         '  <rbf>%s</rbf>' % core,         # the build's core, _Arcade/cores/<core>_<date>.rbf (SETS)
         '  <mameversion>0289</mameversion>'] + ([buttons(game)] if game in BUTTONS else []) + [
         '  <!-- made by tools/naomi_rom/mknaomi.py: the BIOS and the cartridge into DDR3, then the header page with the',
         '       EEPROMs, which starts the machine; your own ROM sets in games/mame (%s and naomi.zip) -->' % ', '.join(zips_of(game)),
         '  <rom index="2" zip="naomi.zip" md5="none" address="0x%08X">' % BIOS_AT,
         '    <part name="%s" crc="%08x"/>' % (bn, bc),
         '  </rom>']
    fill_hex = hexbytes(b'\xff' * FILL_UNIT)
    for pc in pieces(game):
        L.append('  <rom index="2" zip="%s" md5="none" address="0x%08X">' % (zl, CART + pc[0][0]))
        for off, ln, part in pc:
            if part:
                L.append('    <part name="%s" crc="%08x"/>' % part)
            else:
                L.append('    <part repeat="0x%X">%s</part>' % (ln // FILL_UNIT, fill_hex))
        start, end = pc[0][0], pc[-1][0] + pc[-1][1]
        mine = [p for p in PATCHES.get(game, []) if start <= p[0] < end]
        if mine:
            L.append('    <!-- a patch to the game\'s program (tools/naomi_rom/mknaomi.py, PATCHES): see docs/naomi.md -->')
        for off, old, new in mine:
            L.append('    <patch offset="0x%X">%s</patch>' % (off - start, hexbytes(halfwords(new))))
        sp = [(o, d) for o, d in speed(game) if start <= o < end]
        if sp:
            L.append('    <!-- %s (tools/naomi_rom/mknaomi.py, %s) -->' % (
                (SPEED_WHAT, 'SPEED') if game in SPEED else
                (SPEED_VTX_WHAT, 'SPEED_VTX2' if game in SPEED_VTX2 else 'SPEED_VTX')))
        for o, d in sp:
            assert o + len(d) <= end, (game, hex(o))
            L.append('    <patch offset="0x%X">%s</patch>' % (o - start, hexbytes(d)))
        L.append('  </rom>')
    L += ['  <!-- the backup SRAM (scores and records) from and to config/nvram/<this file name>.nvm,',
          '       before the header (the core clears the SRAM when a load begins, then takes the file if there is one) -->',
          '  <nvram index="4" size="32768"/>']
    L += ['  <rom index="1" zip="naomi.zip|%s" md5="none" address="0x%08X">' % (zl, BASE),
          '    <part>%s</part>' % hexbytes(header(game)),
          '    <part>%s</part>' % hexbytes(mie_eeprom(game)),
          '    <part>%s</part>' % hexbytes(bytes(0x80)),
          '    <part name="%s" crc="%08x"/>' % (MAIN_X76F100[0], MAIN_X76F100[2]),
          '    <part>%s</part>' % hexbytes(bytes(0x100 - 0x84))]
    if romid:
        L.append('    <part name="%s" crc="%08x"/>' % (romid[0], romid[2]))
    else:
        L.append('    <part>%s</part>' % hexbytes(ROM_ID_DEFAULT))
    L += ['  </rom>', '</misterromdescription>', '']
    return '\n'.join(L)


class Zips:
    def __init__(self, romdir):
        self.romdir, self.z = romdir, {}

    def part(self, zipnames, name, crc):
        for zn in zipnames:
            p = os.path.join(self.romdir, zn)
            if zn not in self.z:
                self.z[zn] = zipfile.ZipFile(p) if os.path.exists(p) else None
            z = self.z[zn]
            if not z:
                continue
            for i in z.infolist():
                if i.CRC == crc or os.path.basename(i.filename) == name:
                    d = z.read(i)
                    if zlib.crc32(d) & 0xffffffff != crc:
                        sys.exit('%s in %s: CRC mismatch' % (name, zn))
                    return d
        sys.exit('%s (%08x) not found in %s' % (name, crc, ', '.join(zipnames)))


def image(romdir, game, out):
    parent, size, key, bios, parts, romid = GAMES[game]
    z = Zips(romdir)
    page = bytearray(header(game) + bytes(0x100000 - 0x100))
    page[0x100:0x180] = mie_eeprom(game)
    page[0x200:0x284] = z.part(['naomi.zip'], MAIN_X76F100[0], MAIN_X76F100[2])
    page[0x300:0x384] = z.part(zips_of(game), romid[0], romid[2]) if romid else ROM_ID_DEFAULT
    bn, bs, bc = BIOSES[bios]
    b = z.part(['naomi.zip'], bn, bc)
    cart = bytearray(b'\xff') * size
    for name, off, ln, crc in parts:
        d = z.part(zips_of(game), name, crc)
        assert len(d) == ln, name
        cart[off:off + ln] = d
    apply_patches(game, cart)
    with open(out, 'wb') as f:
        f.write(page)
        f.write(b + bytes(0x300000 - len(b)))
        f.write(cart)
    print('%s: %s, %d MB' % (out, NAMES[game], (0x400000 + size) >> 20))


def check(romdir, game, img_path):
    img = open(img_path, 'rb').read()
    z = Zips(romdir)
    root = ET.fromstring(mra(game))
    for rom in root.findall('rom'):
        addr = int(rom.get('address'), 0)
        zl = (rom.get('zip') or '').split('|')
        buf = bytearray()
        for p in rom.findall('part'):
            if p.get('name'):
                buf += z.part(zl, p.get('name'), int(p.get('crc'), 16))
            else:
                buf += bytes.fromhex(p.text.replace(' ', '')) * int(p.get('repeat', '1'), 0)
        for p in rom.findall('patch'):                  # as Main_MiSTer: into the <rom>'s data, after its parts
            d = bytes.fromhex(p.text.replace(' ', ''))
            po = int(p.get('offset'), 0)
            buf[po:po + len(d)] = d
        o = addr - BASE
        if bytes(buf) != img[o:o + len(buf)]:
            bad = next(i for i in range(len(buf)) if o + i >= len(img) or buf[i] != img[o + i])
            sys.exit('%s: <rom> at %08X differs from the image at byte %X' % (game, addr, bad))
        print('  <rom index="%s"> at %08X: %7.2f MB, equal' % (rom.get('index'), addr, len(buf) / 1048576))
    print('%s: the .mra writes what the image holds' % game)


def eepinfo(romdir, games):
    """EEPROM_INFO's entries, from the EPRs' headers"""
    z = Zips(romdir)
    for game in games:
        parts = sorted(GAMES[game][4], key=lambda p: p[1])
        d = z.part(zips_of(game), parts[0][0], parts[0][3])
        r = REGION_INDEX[GAMES[game][3]]
        print("    '%s': ('%s', 0x%02x, 0x%02x, '%s')," % (game, d[0x134:0x138].decode('latin-1'), d[0x429], d[0x42b],
                                                     d[0x1e0 + 16 * r:0x1f0 + 16 * r].hex()))


def main():
    a = sys.argv[1:]
    if len(a) == 4 and a[0] == 'image':
        image(a[1], a[2], a[3])
    elif len(a) == 2 and a[0] == 'mra':
        for sub, core in SETS.items():
            for game in sorted(GAMES):
                d = mra_dir(os.path.join(a[1], sub), game)
                os.makedirs(d, exist_ok=True)
                path = os.path.join(d, NAMES[game] + '.mra')
                with open(path, 'w', newline='\n') as f:
                    f.write(mra(game, core))
                print('%s: %d <rom>s' % (path, len(pieces(game)) + 2))
    elif len(a) == 4 and a[0] == 'check':
        check(a[1], a[2], a[3])
    elif len(a) >= 2 and a[0] == 'eepinfo':
        eepinfo(a[1], a[2:] or sorted(GAMES))
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main()
