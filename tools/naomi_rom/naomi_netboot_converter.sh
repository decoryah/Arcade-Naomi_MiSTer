#!/bin/bash
# naomi_netboot_converter.sh: NAOMI netboot images to games for the MiSTer NAOMI core.
#
#  1. Put your NAOMI netboot images in games/NAOMI/netboot on the SD card, as they came: .bin (or .dat) files, or
#     .zip, .7z or .rar archives holding them (split ones too: .part1.rar, .r00, .7z.001, .z01), any file names,
#     subfolders allowed. Atomiswave games converted to the NAOMI's netboot format are NAOMI netboot images too.
#  2. Run this script from the Scripts menu.
#
# Each image is checked and stored in games/mame/<set name>.zip, and an .mra for it goes in the folder that holds
# your NAOMI .mra files (the folder that holds the most of them, else _Arcade/_Naomi/_DV1, the DV1/CRT core's,
# NaomiDV1_<date>.rbf), for the core its .mras name:
#    _netboot                  tested on MiSTer: runs
#    _netboot/_preliminary     not tested yet, or tested with a known problem
# The .mra's name ends in what the game is: (Naomi) a NAOMI game, (Atomiswave) an Atomiswave game converted to the
# NAOMI, (Port) a game ported to the NAOMI from another machine.
# A tested image is recognised by its CRC or its build; any other NAOMI netboot image is converted too, as not tested.
# The original is deleted once its zip is written and checked. Files it cannot use (GD-ROM disc images, NAOMI 2,
# broken downloads...) go to games/NAOMI/netboot/_not_converted, the reason in reasons.txt there. Chihiro and Triforce
# games are left where they are, as is an archive with a password none of yours opens, or a split archive with a
# part missing.
# Atomiswave conversions whose loader looks for its cartridge bank where this BIOS doesn't keep it (the "AWNAOMI"
# images, game ID ABC0: a black screen after the NAOMI logo) get 4 bytes of it patched so they start; their zips made
# by an earlier version are made again patched on the next run.
# The report is games/NAOMI/netboot/converter_report.txt. Run it again after an update of this script: the .mras of
# the games converted before are made again (a game tested since moves out of _preliminary).
#
# You need MAME's naomi.zip (the NAOMI BIOS) in games/mame, as for the cartridge games.
#
# Settings, if you need them: naomi_netboot_converter.ini next to this script, lines KEY=value:
#    SOURCE=/media/fat/games/NAOMI/netboot     where the images are
#    ROMS=/media/fat/games/mame                where the zips go
#    MRA_DIR=/media/fat/_Arcade/_Naomi/_DV1    your NAOMI .mra folder (_netboot goes in it)
#    TARGET=DV1                                the core the .mras are for (DV1: the DV1/CRT core, the only one yet)
#    RBF=NaomiDV1                              the core's name in the .mras (else: the name your NAOMI .mras have,
#                                              NaomiDV1 or the core's earlier name, Naomi)
#    DELETE_ORIGINALS=1                        0 keeps the originals
#    PASSWORD=...                              a password your archives use; one line each, as many as you need
#
# Options: --check reads and reports only (writes, moves and deletes nothing; the CRCs from the archives' lists);
# --mra-dir=<folder>, --target=<core>, --rbf=<name> and --source=<folder> as the settings above.
#
# It uses MiSTer's own tools: Python 3, 7za (zip, 7z, gz, xz, bz2, tar), unrar (rar).
# The images hold the games: this script makes no copies for anyone else and downloads nothing.

SCRIPT_PATH="$(readlink -f "$0")"
if ! command -v python3 >/dev/null 2>&1; then
	echo "python3 not found: this script needs MiSTer's Linux (it has Python 3)."
	exit 1
fi
python3 - "$SCRIPT_PATH" "$@" <<'PYTHON'
import os
import re
import shutil
import struct
import subprocess
import sys
import time
import zipfile
import zlib
from xml.sax.saxutils import escape, unescape

VERSION = '2026-12-23'
MARK = 'naomi_netboot_converter'

# ------------------------------------------------------------------------------------------------ the core's layout
# (tools/naomi_rom/mknaomi.py in the NAOMI core's repository)
BASE = 0x24000000                 # the header page: set name, EEPROMs, serial chips
BIOS_AT = BASE + 0x100000
CART = BASE + 0x400000            # the cartridge space
SLICE = 0x2000000                 # 32 MB in each <rom>: Main_MiSTer holds a <rom> in memory before sending it
MAX_SIZE = 284 << 20              # the core's cartridge space
BIOSES = {
    'japan':  ('epr-21576h.ic27', 0xd4895685),
    'usa':    ('epr-21577h.ic27', 0xfdf17452),
    'export': ('epr-21578h.ic27', 0x7b452946),
}
REGION_INDEX = {'japan': 0, 'usa': 1, 'export': 2}
MAIN_X76F100 = ('x76f100_eeprom.bin', 0x3ea24b6a)
# Flycast's ROM board serial chip contents for a game without a dump
ROM_ID_DEFAULT = (bytes([0x19, 0x00, 0xaa, 0x55]) + bytes(8) + b'iyhktmhm' + bytes([0xa1, 0x09]) + b' ' * 30 +
                  b'0' * 16)
ROM_ID_DEFAULT += bytes(0x84 - len(ROM_ID_DEFAULT))

# ------------------------------------------------------------------- the images tested on MiSTer, by CRC or by build
# key, name, BIOS, kind (nb NAOMI, aw Atomiswave conversion, port a port), status (works, problem, untested), note,
# buttons ("names/pad places": JVS buttons 1 to 6 and where they go on the pad). The key: the image's CRC (that file
# only: a hack, a fixed image), or its build, "game ID/date" from its header (any image of that build, whoever made the
# file). Names: MAME's, a version of a game in [ ]; the set and zip names come from them as every image's (games_for).
KNOWN_ROWS = [
    (0x034b1533, 'Capcom Vs. SNK 2 - Mark Of The Millennium 2001 (USA) (GDL-0008)', 'usa', 'nb', 'works', 'some voices distorted', 'Light Punch,Medium Punch,Heavy Punch,Light Kick,Medium Kick,Heavy Kick/Y,X,L,B,A,R'),
    (0x034b1533, 'Capcom Vs. SNK 2 - Millionaire Fighting 2001 (Japan, Rev A) (GDL-0007A)', 'japan', 'nb', 'works', 'some voices distorted', 'Light Punch,Medium Punch,Heavy Punch,Light Kick,Medium Kick,Heavy Kick/Y,X,L,B,A,R'),
    (0xefa49414, 'Guilty Gear X', 'japan', 'nb', 'works', '', 'Punch,Kick,Slash,Heavy Slash/Y,B,X,A'),
    ('BDV0/20010804', 'Capcom Vs. SNK 2 - Mark Of The Millennium 2001 (USA) (GDL-0008)', 'usa', 'nb', 'works', 'some voices distorted', 'Light Punch,Medium Punch,Heavy Punch,Light Kick,Medium Kick,Heavy Kick/Y,X,L,B,A,R'),
    ('BDV0/20010804', 'Capcom Vs. SNK 2 - Millionaire Fighting 2001 (Japan, Rev A) (GDL-0007A)', 'japan', 'nb', 'works', 'some voices distorted', 'Light Punch,Medium Punch,Heavy Punch,Light Kick,Medium Kick,Heavy Kick/Y,X,L,B,A,R'),
    ('BCA0/20000101', 'Guilty Gear X', 'japan', 'nb', 'works', '', 'Punch,Kick,Slash,Heavy Slash/Y,B,X,A'),
    (0x305f21eb, 'Ikaruga', 'usa', 'port', 'works', '', 'Shot,Polarity,Release/B,A,X'),
    (0xd5f90e06, 'Marvel Vs. Capcom 2 - New Age of Heroes (USA, Rev A)', 'usa', 'nb', 'works', "its intro's sound out of step with the pictures", 'Light Punch,Strong Punch,Assist A,Light Kick,Strong Kick,Assist B/Y,X,L,B,A,R'),
    (0x21cd2c52, 'Puyo Pop Fever (World) (GDS-0034)', 'usa', 'nb', 'works', 'its serial chip check is patched out', 'Rotate Left,Rotate Right/B,A'),
    # the owner's test of s30c on the MiSTercade v1 (2026-12-06), the NAOMI images on the share: by build; by CRC a
    # [variant], and images of one build made into different games (18 Wheeler's deluxe and upright)
    (0x96b30dc3, '18 Wheeler - American Pro Trucker (deluxe, Rev A)', 'usa', 'nb', 'works', '', ''),
    (0xbcbde31f, '18 Wheeler - American Pro Trucker (upright)', 'usa', 'nb', 'works', '', ''),
    ('BAE0/19990314', 'Airline Pilots (Japan, Rev A)', 'usa', 'nb', 'works', '', ''),
    ('BQF0/20080229', 'Akatsuki Blitzkampf Ausf. Achse (Japan)', 'usa', 'nb', 'works', 'graphics glitches and distorted sound', ''),
    ('BCQ0/20000831', 'Alien Front (Rev A)', 'usa', 'nb', 'works', '', ''),
    ('SBNY/19981208', 'Asian Dynamite - Dynamite Deka EX', 'usa', 'nb', 'works', '', ''),
    ('BFR0/20021023', 'Azumanga Daioh Puzzle Bobble (GDL-0018)', 'usa', 'nb', 'works', '', ''),
    ('BGH0/20030401', 'Border Down (Rev A) (GDL-0023A)', 'usa', 'nb', 'works', 'distorted sound', ''),
    ('BBU0/20000401', 'Cannon Spike - Gun Spike', 'usa', 'nb', 'works', '', ''),
    ('ABC0/20000804', 'Capcom Vs. SNK - Millennium Fight 2000 (Rev C)', 'usa', 'nb', 'works', '', ''),
    ('BDQ0/20010502', 'Capcom Vs. SNK - Millennium Fight 2000 Pro (Japan) (GDL-0004)', 'japan', 'nb', 'works', '', ''),
    ('BDV0/20010705', 'Capcom Vs. SNK 2', 'usa', 'nb', 'works', 'some voices distorted', ''),
    ('BJB /20040624', 'Chaos Field (Japan) (GDL-0025)', 'usa', 'nb', 'works', '', ''),
    ('BES /20011022', 'Cleopatra Fortune Plus (GDL-0012)', 'usa', 'nb', 'works', '', ''),
    ('BCR0/20000630', 'Confidential Mission (GDS-0001)', 'usa', 'nb', 'works', '', ''),
    ('BCHB/20001228', 'Cosmic Smash (Rev A)', 'usa', 'nb', 'works', '', ''),
    ('BAC0/19990219', 'Crazy Taxi', 'usa', 'nb', 'works', '', ''),
    ('BBV0/20000508', 'Cyber Troopers Virtual-On - Oratorio Tangram M.S.B.S. ver 5.66 2000 Edition', 'usa', 'nb', 'works', 'garbled pictures briefly in its intro', ''),
    (0xf8f3b1fd, 'Dead or Alive 2 (Rev A)', 'usa', 'nb', 'works', 'some distorted or clipped sound', ''),
    (0xf2a41b88, 'Dead or Alive 2 Millennium', 'usa', 'nb', 'works', 'some distorted or clipped sound', ''),
    ('BCM0/20001031', 'Death Crimson OX', 'usa', 'nb', 'works', 'garbled pictures briefly in its intro', ''),
    ('BDT0/20010630', 'Doki Doki Idol Star Seeker (GDL-0005)', 'usa', 'nb', 'works', '', ''),
    ('BAJ /19981208', 'Giant Gram - All Japan Pro Wrestling 2 (Japan)', 'usa', 'nb', 'works', '', ''),
    ('ABC0/20000703', 'Giant Gram 2000', 'usa', 'nb', 'works', '', ''),
    ('BCK2/20000929', 'Giga Wing 2', 'usa', 'nb', 'works', '', ''),
    ('BGB0/20030101', 'Guilty Gear XX #Reload', 'japan', 'nb', 'works', '', ''),
    ('BER0/20020411', 'Guilty Gear XX (GDL-0011)', 'usa', 'nb', 'works', '', ''),
    ('BMX0/20061107', 'Guilty Gear XX Accent Core (Japan) (GDL-0041)', 'usa', 'nb', 'works', '', ''),
    ('BKY0/20050825', 'Guilty Gear XX Slash (Japan, Rev A) (GDL-0033A)', 'usa', 'nb', 'works', '', ''),
    (0x431e0b09, 'Gun Survivor 2 Biohazard Code - Veronica (Japan, BHF1 Ver.E)', 'usa', 'nb', 'problem', 'black screen (the version without the comm patch)', ''),
    (0x7dbe83d3, 'Gun Survivor 2 Biohazard Code - Veronica (Japan, BHF1 Ver.E) [GunSurv2_nocomm]', 'usa', 'nb', 'works', '', ''),
    ('BCW0/20010606', 'Heavy Metal - Geomatrix (Rev B)', 'usa', 'nb', 'works', '', ''),
    ('BEJ0/20011220', 'Ikaruga (GDL-0010)', 'usa', 'nb', 'works', '', ''),
    ('ABC0/20020905', 'Ikaruga', 'usa', 'port', 'works', '', ''),
    ('BQR /20080410', 'Illvelo (Illmatic Envelope) (Japan)', 'usa', 'nb', 'works', '', ''),
    ('BAU0/19990901', 'Jambo! Safari (Rev A)', 'usa', 'nb', 'works', '', ''),
    ('BMJ /20060730', 'Jingi Storm - The Arcade (Japan) (GDL-0037)', 'japan', 'nb', 'works', '', ''),
    ('BMW /20061010', 'Karous (Japan) (GDL-0040)', 'usa', 'nb', 'works', '', ''),
    ('BLD0/20060220', 'Kurukuru Chameleon (Japan) (GDL-0034)', 'usa', 'nb', 'works', 'a garbled logo in its intro', ''),
    ('BEB0/20010919', 'La Keyboard (GDS-0017)', 'usa', 'nb', 'problem', 'stays on Now Loading (its keyboard is not in the core)', ''),
    ('BEC0/20010901', 'Lupin The Third - The Shooting', 'usa', 'nb', 'works', 'intro movie (MPEG) a little choppy', ''),
    ('BEN0/20020124', 'Lupin The Third - The Typing (Rev A) (GDS-0021A)', 'usa', 'nb', 'works', 'intro movie (MPEG) a little choppy', ''),
    ('BQS0/20080531', 'Mamoru-kun wa Norowarete Shimatta! (Japan)', 'usa', 'nb', 'works', 'choppy intro movie (MPEG), its sound most of all', ''),
    (0x4cbbe697, 'Marvel Vs. Capcom 2 - New Age of Heroes (Export, Korea, Rev A)', 'usa', 'nb', 'works', "its intro's sound out of step with the pictures", ''),
    (0xca3afd82, 'Marvel Vs. Capcom 2 - New Age of Heroes (Export, Korea, Rev A) [MarvelVsCapcom2_unlocked]', 'usa', 'nb', 'works', "its intro's sound out of step with the pictures", ''),
    ('BJP0/20050324', 'Melty Blood Act Cadenza (Japan) (GDL-0028)', 'japan', 'nb', 'works', 'choppy intro movie (MPEG), its sound most of all', ''),
    (0xc67afaee, 'Melty Blood Act Cadenza Version B (Japan) (GDL-0039)', 'usa', 'nb', 'works', 'choppy intro movie (MPEG), its sound most of all', ''),
    (0xe35f1909, 'Melty Blood Act Cadenza Version B (Japan) (GDL-0039) [MeltyBloodActCadenzaVerB_v3]', 'usa', 'nb', 'works', 'choppy intro movie (MPEG), its sound most of all', ''),
    ('BCV0/20010301', 'Mobile Suit Gundam - Federation Vs. Zeon', 'usa', 'nb', 'works', '', ''),
    ('BDU0/20010930', 'Mobile Suit Gundam - Federation Vs. Zeon DX (USA, Japan) (GDL-0006)', 'usa', 'nb', 'works', '', ''),
    ('BEU /20020411', 'Moeru Casinyo (Japan) (GDL-0013)', 'usa', 'nb', 'works', 'clipped sound', ''),
    ('BDF0/20010301', 'Monkey Ball (GDS-0008)', 'usa', 'nb', 'works', 'black screen when a game starts (its controller)', ''),
    ('BEX0/20020620', "Musapey's Choco Marker (Rev A) (GDL-0014A)", 'usa', 'nb', 'works', 'distorted or clipped sound', ''),
    ('BNE0/20070101', 'Noukone Puzzle Takoron (Japan) (GDL-0042)', 'japan', 'nb', 'works', '', ''),
    ('BAZ0/19991001', 'OutTrigger', 'usa', 'nb', 'problem', 'stops at "control panel not connected" (its trackball)', ''),
    ('ABC0/19990119', 'Power Stone', 'usa', 'nb', 'works', '', ''),
    ('BBJ0/19990215', 'Power Stone 2', 'usa', 'nb', 'works', '', ''),
    (0x02807a0f, 'Project Justice - Moero! Justice Gakuen (Rev A)', 'usa', 'nb', 'works', '', ''),
    (0xd2b21bf2, 'Project Justice - Moero! Justice Gakuen (Rev A) [ProjectJustice_unlocked]', 'usa', 'nb', 'works', '', ''),
    ('BHB0/20031010', 'Psyvariar 2 - The Will To Fabricate (Japan) (GDL-0024)', 'usa', 'nb', 'works', '', ''),
    (0xb7c27dbc, 'Puyo Pop Fever (World) (GDS-0034) [PuyoPuyoFever_v6]', 'usa', 'nb', 'works', '', ''),
    ('BBB0/19991208', 'Puyo Puyo Da! (Japan)', 'usa', 'nb', 'works', '', ''),
    ('BFP1/20021028', 'Quiz Keitai Q mode (GDL-0017)', 'usa', 'nb', 'works', '', ''),
    ('BKW /20050711', 'Radirgy', 'usa', 'nb', 'works', '', ''),
    ('BSE0/20090611', 'Radirgy Noa (Japan)', 'usa', 'nb', 'works', '', ''),
    (0x512ca0a9, 'Rhythm Tengoku (Japan)', 'japan', 'nb', 'works', '', ''),
    (0x739ecf3f, 'Rhythm Tengoku (Japan) [rhytngk_fix]', 'japan', 'nb', 'works', '', ''),
    ('BBEm/19991203', 'Samba De Amigo (Rev B)', 'usa', 'nb', 'works', 'distorted or clipped sound now and then', ''),
    ('BBS0/20000306', 'Sega Marine Fishing', 'usa', 'nb', 'problem', 'stops at an I/O board error (its reel controller)', ''),
    ('BBZ1/20000921', 'Sega Strike Fighter (Rev A)', 'usa', 'nb', 'works', '', ''),
    ('0BBC/19990916', 'Sega Tetris', 'usa', 'nb', 'works', '', ''),
    (0x6f5c6978, 'Senko no Ronde', 'usa', 'nb', 'works', '', ''),
    ('BMP0/19981208', 'Senko no Ronde Special (Export, Japan) (GDL-0038)', 'usa', 'nb', 'works', '', ''),
    (0xe165e0f3, 'Senko no Ronde [senkonewv6]', 'usa', 'nb', 'works', '', ''),
    ('BGE0/20030410', 'Shikigami no Shiro II - The Castle of Shikigami II (GDL-0021)', 'usa', 'nb', 'works', '', ''),
    ('BBQ1/20000301', 'Shin Nihon Pro Wrestling Toukon Retsuden 4 Arcade Edition (Japan, TRF1 Ver.A)', 'japan', 'nb', 'works', 'choppy movies (MPEG), sound faults', ''),
    ('BPJ0/20070801', 'Shooting Love 2007 (Japan)', 'usa', 'nb', 'works', 'garbled text now and then', ''),
    (0x7a202f13, 'Shootout Pool', 'usa', 'nb', 'problem', 'stops at an I/O board error (its cue controller)', ''),
    (0xb5f91768, 'Shootout Pool [shootout_pool_epr23844_v1]', 'usa', 'nb', 'problem', 'stops at an I/O board error (its cue controller)', ''),
    ('BCX0/20001212', 'Slashout', 'usa', 'nb', 'works', '', ''),
    ('BAV5/19991217', "Spawn - In the Demon's Hand (Rev B)", 'usa', 'nb', 'works', '', ''),
    ('BCZ0/20010301', 'Spikers Battle (GDS-0005)', 'usa', 'nb', 'works', '', ''),
    ('BCU0/20000214', 'Sports Jam (GDS-0003)', 'usa', 'nb', 'works', '', ''),
    (0x2df2e572, 'Street Fighter Zero 3 Upper (Japan) (GDL-0002)', 'japan', 'nb', 'works', '', ''),
    (0x365eed52, 'Street Fighter Zero 3 Upper (Japan) (GDL-0002) [StreetFighterZero3Upper]', 'usa', 'nb', 'works', '', ''),
    ('BKL0/20050423', 'Super Shanghai 2005 (Japan) (GDL-0031)', 'usa', 'nb', 'works', 'choppy intro movie (MPEG), its sound most of all', ''),
    ('BKL0/20050731', 'Super Shanghai 2005 (Japan, Rev A) (GDL-0031A)', 'usa', 'nb', 'works', 'choppy intro movie (MPEG), its sound most of all', ''),
    ('BGC1/20040423', 'Tetris Kiwamemichi (Japan) (GDL-0020)', 'usa', 'nb', 'works', '', ''),
    ('XYZ0/20030401', 'The House of the Dead 2', 'usa', 'nb', 'works', '', ''),
    ('BEP0/20020501', 'The Maze of the Kings (GDS-0022)', 'usa', 'nb', 'works', '', ''),
    ('BBN1/19991213', 'The Typing of the Dead (Rev A)', 'usa', 'nb', 'works', '', ''),
    ('BCJ0/20000808', 'Tokyo Bus Guide (Japan, Rev A)', 'japan', 'nb', 'works', 'shows a motor network error (no motion hardware)', ''),
    ('BAR0/19990722', 'Toy Fighter', 'usa', 'nb', 'works', '', ''),
    ('BMA1/20060501', 'Trigger Heart Exelica (Japan) (GDL-0036)', 'usa', 'nb', 'works', 'its play demo at about a quarter speed', ''),
    ('BJF0/20040910', 'Trizeal (Japan) (GDL-0026)', 'usa', 'nb', 'works', '', ''),
    ('BLH0/19981208', 'Under Defeat (Japan) (GDL-0035)', 'usa', 'nb', 'works', '', ''),
    ('BGF /20030608', 'Usagi - Yamashiro Mahjong Hen (Japan) (GDL-0022)', 'usa', 'nb', 'works', 'small graphics glitches in its intro', ''),
    ('BEH3/20011215', 'Virtua Athletics - Virtua Athlete', 'usa', 'nb', 'works', '', ''),
    ('BDJ0/19990214', 'Virtua Golf - Dynamic Golf', 'usa', 'nb', 'problem', 'stops at an I/O error (its trackball)', ''),
    ('BBF0/20000121', 'Virtua NBA (USA)', 'usa', 'nb', 'works', '', ''),
    ('BAQ0/19990610', 'Virtua Striker 2 Ver. 2000 (Rev C)', 'usa', 'nb', 'works', '', ''),
    ('BDL0/19991101', 'Virtua Tennis - Power Smash', 'usa', 'nb', 'works', '', ''),
    ('BDS0/20010901', 'Virtua Tennis 2 - Power Smash 2 (Rev A)', 'usa', 'nb', 'works', '', ''),
    ('ABC0/20000525', 'WWF Royal Rumble', 'usa', 'nb', 'works', 'choppy intro movie (MPEG), its sound most of all', ''),
    ('BDD4/20010801', 'Wave Runner GP', 'usa', 'nb', 'works', 'shows a drive board error (no motion hardware)', ''),
    ('BDH0/19981208', 'World Series Baseball - Super Major League (GDS-0010)', 'usa', 'nb', 'works', '', ''),
    ('BDC0/20010401', 'Zero Gunner 2', 'usa', 'nb', 'works', '', ''),
    ('BAD0/19990214', 'Zombie Revenge', 'usa', 'nb', 'works', 'sound faults', ''),
    ('BBG0/20000217', 'Marvel Vs. Capcom 2 - New Age of Heroes (USA, Rev A)', 'usa', 'nb', 'works', "its intro's sound out of step with the pictures", ''),
    # the Atomiswave conversions of "AW Header and BIOS Fixed" (game IDs AWnn), tested on the MMS2 (2026-12-03). The
    # owner's black screens of 2026-12-06 were the other family's images (game ID ABC0), which aw_bank_patch mends.
    (0xf4f62e7c, 'Animal Basket', 'usa', 'aw', 'works', '', 'A,B,C,D,E/A,B,X,Y,R'),
    (0x7cefe90f, 'Demolish Fist', 'usa', 'aw', 'works', '', 'Guard,Attack,Jump/Y,B,A'),
    (0xf4f2c7bd, 'Dirty Pigskin Football', 'usa', 'aw', 'works', '', 'Snap/Pass Red/Tackle,Pass Blue/Switch,Turbo/B,Y,A'),
    (0x415fe2c9, 'Dolphin Blue', 'usa', 'aw', 'works', '', 'Shoot,Jump,Special/Y,B,X'),
    (0xe0b0c0ae, 'Faster Than Speed', 'usa', 'aw', 'problem', 'needs a wheel and pedals (no analogue inputs yet)', 'Boost/A'),
    (0x74f75880, 'Force Five', 'usa', 'aw', 'works', '', 'Punch,Kick,-,Guard/Y,B,-,X'),
    (0xff80fc3f, 'Guilty Gear Isuka', 'usa', 'aw', 'works', '', 'Kick,Slash,Heavy Slash,Punch,Turn/B,X,A,Y,R'),
    (0x196431d6, 'Guilty Gear X ver. 1.5', 'usa', 'aw', 'works', '', 'Kick,Slash,Heavy Slash,Punch/B,X,A,Y'),
    (0x1ae8d064, 'Fist Of The North Star', 'usa', 'aw', 'works', '', 'Light Punch,Heavy Punch,Boost,Light Kick,Heavy Kick/Y,X,R,B,A'),
    (0xb181488f, 'Kenju', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Special,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x261b6fdf, 'Knights of Valour - The Seven Spirits', 'usa', 'aw', 'works', '', 'Light Attack,Heavy Attack,Jump/Y,X,B'),
    (0x88785d31, 'Knights of Valour - The Seven Spirits [Dubhe unlocked]', 'usa', 'aw', 'works', '', 'Light Attack,Heavy Attack,Jump/Y,X,B'),
    (0x0fd19260, 'Maximum Speed', 'usa', 'aw', 'problem', 'needs a wheel and pedals (no analogue inputs yet)', '-/-'),
    (0x03a3fbf2, 'Metal Slug 6', 'usa', 'aw', 'problem', 'stops after about a minute', 'Shoot,Jump,Grenade,Slug Attack,Switch Weapon/Y,B,X,A,R'),
    (0x7a3893de, 'Metal Slug 6 [debug]', 'usa', 'aw', 'problem', 'stops after about a minute', 'Shoot,Jump,Grenade,Slug Attack,Switch Weapon/Y,B,X,A,R'),
    (0x0190f3a6, 'Metal Slug 6 [debug, pause]', 'usa', 'aw', 'problem', 'stops after about a minute', 'Shoot,Jump,Grenade,Slug Attack,Switch Weapon/Y,B,X,A,R'),
    (0x780b9b8a, 'Metal Slug 6 [pause]', 'usa', 'aw', 'problem', 'stops after about a minute', 'Shoot,Jump,Grenade,Slug Attack,Switch Weapon/Y,B,X,A,R'),
    (0x910a3b7c, 'Metal Slug 6 [violent]', 'usa', 'aw', 'problem', 'stops after about a minute', 'Shoot,Jump,Grenade,Slug Attack,Switch Weapon/Y,B,X,A,R'),
    (0xe8915350, 'Metal Slug 6 [violent, debug]', 'usa', 'aw', 'problem', 'stops after about a minute', 'Shoot,Jump,Grenade,Slug Attack,Switch Weapon/Y,B,X,A,R'),
    (0x93393328, 'Metal Slug 6 [violent, debug, pause]', 'usa', 'aw', 'problem', 'stops after about a minute', 'Shoot,Jump,Grenade,Slug Attack,Switch Weapon/Y,B,X,A,R'),
    (0xeaa25b04, 'Metal Slug 6 [violent, pause]', 'usa', 'aw', 'problem', 'stops after about a minute', 'Shoot,Jump,Grenade,Slug Attack,Switch Weapon/Y,B,X,A,R'),
    (0x5b5043e0, 'NeoGeo Battle Coliseum', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Tag,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x15803eca, 'NeoGeo Battle Coliseum [unlocked]', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Tag,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0xf56ad69b, 'Salaryman Kintaro', 'usa', 'aw', 'works', '', '-/-'),
    (0x494859f0, 'Samurai Shodown VI', 'usa', 'aw', 'problem', 'stops after about a minute', 'Light Slash,Medium Slash,Heavy Slash,Kick,Special/Y,X,A,B,R'),
    (0x8bd3ce2d, 'Sports Shooting USA', 'usa', 'aw', 'problem', 'needs a light gun (not in the core)', 'Pump/A'),
    (0x32529f35, 'The King of Fighters NeoWave', 'usa', 'aw', 'problem', 'stops after about a minute', 'Light Punch,Strong Punch,Heat Mode,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x4da38d00, 'The King of Fighters NeoWave [characters unlocked]', 'usa', 'aw', 'problem', 'stops after about a minute', 'Light Punch,Strong Punch,Heat Mode,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x4f725ed8, 'The King of Fighters XI', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Blow-off,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x0d3e36cb, 'The King of Fighters XI [all fighters]', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Blow-off,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x5563389a, 'The Rumble Fish 2', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Dodge,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x2bac7ae5, 'The Rumble Fish 2 [unlocked]', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Dodge,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x73cc5521, 'The Rumble Fish', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Dodge,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x7bdee096, 'The Rumble Fish [characters unlocked]', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Dodge,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x6f381b0c, 'Sushi Bar', 'usa', 'aw', 'works', '', 'Rotate Left,Rotate Right,Drop/A,B,X'),
    (0xe5b225a0, 'Sega Bass Fishing Challenge', 'usa', 'aw', 'works', '', 'Rotate Left,Rotate Right/Y,A'),
    (0x134f6bfe, 'Sega Clay Challenge', 'usa', 'aw', 'problem', 'needs a light gun (not in the core)', 'Pump/A'),
    # the other family's images (game ID ABC0, the "AWNAOMI" loader), by their CRC as they came (before aw_bank_patch;
    # the zip's comment has it after the patched one), tested patched on the MMS2 at 115.7 MHz (2026-12-07)
    (0x5a246d6b, 'Animal Basket', 'usa', 'aw', 'works', '', 'A,B,C,D,E/A,B,X,Y,R'),
    (0xfae42151, 'Demolish Fist', 'usa', 'aw', 'works', '', 'Guard,Attack,Jump/Y,B,A'),
    (0x32d17eaf, 'Dirty Pigskin Football', 'usa', 'aw', 'works', '', 'Snap/Pass Red/Tackle,Pass Blue/Switch,Turbo/B,Y,A'),
    (0x15c5c9be, 'Dolphin Blue', 'usa', 'aw', 'works', '', 'Shoot,Jump,Special/Y,B,X'),
    (0x2cce7de9, 'Dolphin Blue', 'usa', 'aw', 'works', '', 'Shoot,Jump,Special/Y,B,X'),     # (another repack: 128 MB)
    (0x0b3f105e, 'Faster Than Speed', 'usa', 'aw', 'works', 'steering and pedals stay centred (no analogue inputs yet)', 'Boost/A'),
    (0x85ae0523, 'Faster Than Speed', 'usa', 'aw', 'works', 'steering and pedals stay centred (no analogue inputs yet)', 'Boost/A'),
    (0x9c74508f, 'Faster Than Speed', 'usa', 'aw', 'works', 'steering and pedals stay centred (no analogue inputs yet)', 'Boost/A'),
    (0xac6f4ce4, 'Faster Than Speed', 'usa', 'aw', 'works', 'steering and pedals stay centred (no analogue inputs yet)', 'Boost/A'),
    (0xe5e99f6b, 'Fist Of The North Star', 'usa', 'aw', 'works', '', 'Light Punch,Heavy Punch,Boost,Light Kick,Heavy Kick/Y,X,R,B,A'),
    (0x0dc9d190, 'Guilty Gear Isuka', 'usa', 'aw', 'works', '', 'Kick,Slash,Heavy Slash,Punch,Turn/B,X,A,Y,R'),
    (0xa83037c8, 'Guilty Gear X ver. 1.5', 'usa', 'aw', 'works', '', 'Kick,Slash,Heavy Slash,Punch/B,X,A,Y'),
    (0x6ea22a0c, 'Knights of Valour - The Seven Spirits', 'usa', 'aw', 'works', '', 'Light Attack,Heavy Attack,Jump/Y,X,B'),
    (0x540aeec7, 'Maximum Speed', 'usa', 'aw', 'works', 'steering and pedals stay centred (no analogue inputs yet)', '-/-'),
    (0x1e326298, 'Metal Slug 6', 'usa', 'aw', 'works', '', 'Shoot,Jump,Grenade,Slug Attack,Switch Weapon/Y,B,X,A,R'),   # (8c9ba216 with 2 bytes at 0x62B52 changed)
    (0x8c9ba216, 'Metal Slug 6', 'usa', 'aw', 'works', '', 'Shoot,Jump,Grenade,Slug Attack,Switch Weapon/Y,B,X,A,R'),
    (0x043b55dc, 'NeoGeo Battle Coliseum', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Tag,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x188e93de, 'Salaryman Kintaro', 'usa', 'aw', 'works', '', '-/-'),
    (0x2b80328b, 'Samurai Shodown VI', 'usa', 'aw', 'works', '', 'Light Slash,Medium Slash,Heavy Slash,Kick,Special/Y,X,A,B,R'),
    (0x47715536, 'Sega Bass Fishing Challenge', 'usa', 'aw', 'works', '', 'Rotate Left,Rotate Right/Y,A'),
    (0xd5527e31, 'Sega Clay Challenge', 'usa', 'aw', 'works', '', 'Pump/A'),
    (0x465bb28e, 'Sega Clay Challenge', 'usa', 'aw', 'problem', 'COIN ERROR, then texture file open error (ga_15.pvr), over and over', 'Pump/A'),
    (0xbc969793, 'Sega Clay Challenge', 'usa', 'aw', 'works', '', 'Pump/A'),
    (0x0c302177, 'Sports Shooting USA', 'usa', 'aw', 'works', '', 'Pump/A'),
    (0xd4568eb4, 'Sports Shooting USA', 'usa', 'aw', 'works', '', 'Pump/A'),
    (0x02c6356d, 'Sports Shooting USA', 'usa', 'aw', 'works', '', 'Pump/A'),
    (0xb3474ed5, 'Sushi Bar', 'usa', 'aw', 'works', '', ''),
    (0x742d2009, 'The King of Fighters NeoWave', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Heat Mode,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x71d7efc2, 'The King of Fighters XI', 'usa', 'aw', 'problem', 'garbled text stays on the screen', 'Light Punch,Strong Punch,Blow-off,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x9fedb4a4, 'The King of Fighters XI', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Blow-off,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0xdda1dcb7, 'The King of Fighters XI', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Blow-off,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x339b87d1, 'The King of Fighters XI', 'usa', 'aw', 'problem', 'garbled text stays on the screen', 'Light Punch,Strong Punch,Blow-off,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x51ab289f, 'The Rumble Fish', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Dodge,Light Kick,Strong Kick/Y,X,R,B,A'),
    (0x52bed176, 'The Rumble Fish 2', 'usa', 'aw', 'works', '', 'Light Punch,Strong Punch,Dodge,Light Kick,Strong Kick/Y,X,R,B,A'),
]
KNOWN = {}
for _r in KNOWN_ROWS:
    KNOWN.setdefault(_r[0], []).append(dict(name=_r[1], bios=_r[2], kind=_r[3], status=_r[4], note=_r[5],
                                            buttons=_r[6]))

# Each game's buttons by its set (the MAME set in its set name, an Atomiswave game's the Atomiswave core's), for an
# image the table above doesn't name buttons for (sets that share a row: spaces between): "names/pad places" as
# there, JVS buttons 1 to 6 ("-" one the game doesn't use), only these can be mapped in the OSD. From MAME 0.289's
# naomi.cpp where it names a game's own inputs, else Flycast's naomi_roms_input.h, the cartridge .mras' (mknaomi.py)
# and the Atomiswave rows above, and for games both name only generically, the games' manuals and instruction cards. A game played with the stick and analogue
# controls alone, or with its other controls on the stick's switches (Crazy Taxi's and Monkey Ball's gears and
# views, Jambo! Safari's lever on player 2's), a keyboard or a mahjong panel: none. A set not here (the puzzle
# and quiz games no source names buttons for): six buttons.
BUTTON_ROWS = {
    # Atomiswave conversions
    'anmlbskt': 'A,B,C,D,E/A,B,X,Y,R',
    'basschal basschalo': 'Rotate Left,Rotate Right/Y,A',
    'claychal': 'Pump/A',
    'demofist': 'Guard,Attack,Jump/Y,B,A',
    'dirtypig': 'Snap/Pass Red/Tackle,Pass Blue/Switch,Turbo/B,Y,A',
    'dolphin': 'Shoot,Jump,Special/Y,B,X',
    'fotns': 'Light Punch,Heavy Punch,Boost,Light Kick,Heavy Kick/Y,X,R,B,A',
    'force5': 'Punch,Kick,-,Guard/Y,B,-,X',
    'ftspeed': 'Boost/A',
    'ggisuka': 'Kick,Slash,Heavy Slash,Punch,Turn/B,X,A,Y,R',
    'ggx15': 'Kick,Slash,Heavy Slash,Punch/B,X,A,Y',
    'kenju': 'Light Punch,Strong Punch,Special,Light Kick,Strong Kick/Y,X,R,B,A',
    'kofnw': 'Light Punch,Strong Punch,Heat Mode,Light Kick,Strong Kick/Y,X,R,B,A',
    'kofxi': 'Light Punch,Strong Punch,Blow-off,Light Kick,Strong Kick/Y,X,R,B,A',
    'kov7sprt': 'Light Attack,Heavy Attack,Jump/Y,X,B',
    'maxspeed': '-/-',
    'mslug6': 'Shoot,Jump,Grenade,Slug Attack,Switch Weapon/Y,B,X,A,R',
    'ngbc': 'Light Punch,Strong Punch,Tag,Light Kick,Strong Kick/Y,X,R,B,A',
    'rumblef': 'Light Punch,Strong Punch,Dodge,Light Kick,Strong Kick/Y,X,R,B,A',
    'rumblef2': 'Light Punch,Strong Punch,Dodge,Light Kick,Strong Kick/Y,X,R,B,A',
    'salmankt': '-/-',
    'samsptk': 'Light Slash,Medium Slash,Heavy Slash,Kick,Special/Y,X,A,B,R',
    'sprtshot': 'Pump/A',
    'sushibar': 'Rotate Left,Rotate Right,Drop/A,B,X',
    # NAOMI games
    '18wheelr 18wheelro 18wheelrt 18wheels 18wheelu': 'Horn/A',
    'alienfnt alienfnta': 'Left Shot,Right Rotate,Right Shot,Left Rotate/L,R,B,Y',
    'alpilot alpilotj': 'Landing Gear,View Change,Flaps/X,Y,A',
    'asndynmt asndynmto': 'Punch,Kick,Jump/Y,B,A',
    'ausfache': 'Light Attack,Medium Attack,Heavy Attack/Y,X,B',
    'azumanga': 'Shoot/A',
    'bdrdown': 'Shot,Laser,Speed/Y,B,A',
    'capsnk capsnka capsnkb': 'Light Punch,Heavy Punch,-,Light Kick,Heavy Kick/Y,X,-,B,A',
    'cfield': 'Shot,Sword,Field Change/Y,B,A',
    'chocomk': 'Button 1,Button 2/B,A',
    'cleoftp': 'Button 1,Button 2/B,A',
    'confmiss': 'Trigger,Reload/B,A',
    'crzytaxi': '-/-',
    'csmash csmasho': 'Smash,Jump/B,A',
    'cspike': 'Shoot,Attack,Mark/Y,B,A',
    'cvs2 cvs2mf': 'Light Punch,Medium Punch,Heavy Punch,Light Kick,Medium Kick,Heavy Kick/Y,X,L,B,A,R',
    'cvsgd': 'Light Punch,Heavy Punch,-,Light Kick,Heavy Kick/Y,X,-,B,A',
    'deathcox deathcoxj deathcoxo': 'Trigger,Reload/B,A',
    'doa2 doa2a doa2m': 'Free,Punch,Kick/Y,B,A',
    'dygolf dygolfp': '-/-',
    'ggram2 gram2000': 'Attack,Hold,Throw,Move/Y,X,B,A',
    'ggx': 'Punch,Kick,Slash,Heavy Slash/Y,B,X,A',
    'ggxx ggxxac ggxxrl ggxxsla': 'Kick,Slash,Heavy Slash,Punch,Dust/B,X,A,Y,R',
    'gundmct gundmgd gundmxgd': 'Shoot,Melee,Jump,Search/Y,X,B,A',
    'gunsur2 gunsur2j gunsur2e': 'Gun Button,Trigger/A,B',
    'gwing2': 'Shot,Bomb/B,A',
    'hmgeo': 'Fire,Attack,Jump,Target/Y,X,B,A',
    'hotd2 hotd2e hotd2o hotd2p': 'Trigger,Reload/B,A',
    'ikaruga': 'Shot,Polarity,Release/B,A,X',
    'illvelo': 'Shot,Doll,Special/Y,B,A',
    'jambo': '-/-',
    'jingystm': 'Guard,Punch,Kick/Y,B,A',
    'karous': 'Shot,Sword,Shield/Y,B,A',
    'keyboard': '-/-',
    'lupinsho lupinshoo': 'Trigger,Reload/B,A',
    'luptype': '-/-',
    'mamonoro': 'Shot,Special/B,A',
    'meltyblo meltyb meltybo': 'Light Attack,Medium Attack,Heavy Attack,Guard,Quick Action/Y,X,B,A,R',
    'mok': 'Trigger,Reload/B,A',
    'monkeyba': '-/-',
    'mvsc2 mvsc2u': 'Light Punch,Strong Punch,Assist A,Light Kick,Strong Kick,Assist B/Y,X,L,B,A,R',
    'otrigger': 'Shoot,Change Weapon,Jump/Y,B,A',
    'pjustic pjustica': 'Light Punch,Heavy Punch,Light Kick,Heavy Kick/Y,X,B,A',
    'pstone': 'Punch,Kick,Jump/Y,B,A',
    'pstone2 pstone2b': 'Attack,Jump,Action/Y,B,A',
    'psyvar2': 'Shot,Bomb/B,A',
    'puyoda': 'Star/A',
    'puyofev puyofevj puyofevp': 'Rotate Left,Rotate Right/B,A',
    'radirgy radirgyo radirgyn': 'Shot,Sword,Shield/Y,B,A',
    # Rhythm Tengoku: its panel's own labels, A and B (its four direction buttons are the stick's directions)
    'rhytngk': 'A Button,B Button/B,A',
    'samba sambaa sambap': 'Maracas Right,Maracas Left/A,Y',
    'senko senkoo': 'Action,Main,Sub/A,Y,B',
    'senkosp': 'Main,Sub,Main + Sub,Action,Over Drive/Y,B,X,A,R',
    'sfz3ugd': 'Light Punch,Medium Punch,Heavy Punch,Light Kick,Medium Kick,Heavy Kick/Y,X,L,B,A,R',
    'sgtetris': 'Rotate 1,Rotate 2/B,A',
    'shikgam2': 'Button 1,Button 2,Button 3/Y,B,A',
    'shootopl': 'View,Bet,-,Cue Roller/Y,X,-,B',
    'sl2007': 'Shot,Bomb,Full Auto/Y,B,A',
    'slasho': 'Blade,Charge,Jump,Shift/Y,X,B,A',
    'smarinef': '-/-',
    'spawn': 'Attack,Jump,Weapon Change,View/Y,B,X,A',
    'spkrbtl': 'Beat,Charge,Jump,Shift/Y,X,B,A',
    # Sports Jam (its manual): SW1 is every event's one button (shoot, swing, dash, OK, kick, receive, accelerate, ice
    # hockey's lower save), SW2 only ice hockey's upper save
    'sprtjam': 'Shoot/Swing/Kick,Upper Save/B,A',
    'sstrkfgt sstrkfgta': 'Gun,Missile,Air Brake,View Change/B,A,X,Y',
    'tokyobus': 'Horn,Reverse,Forward,-,Left Signal,Right Signal/A,Y,X,-,L,R',
    'totd totdo': '-/-',
    'toukon4': 'Submission,Throw,Strike,Special,Change Target/Y,X,R,B,A',
    'toyfight': 'Punch,Kick,Dodge/Y,B,A',
    'trgheart trghearto': 'Shot,Anchor,Bomb/Y,B,A',
    'trizeal': 'Shot,Transform,Bomb/Y,B,A',
    'undefeat': 'Shot,Bomb/B,A',
    'usagiym': '-/-',
    'vathlete vathletep': 'Run 1,Action,Run 2/Y,B,A',
    'virnba virnbao virnbap virnbapa': 'Pass,Shoot/B,A',
    'vonot': 'Left Trigger,Left Turbo,Right Trigger,Right Turbo,Right Stick Up,Right Stick Down/L,Y,R,A,X,B',
    'vs2_2k vs2_2ko': 'Long Pass,Shoot,Short Pass/Y,B,A',
    'vtennis vtenis2c': 'Shot,Lob/B,A',
    'wrungp wrungpo': '-/-',
    'wsbbgd': 'Button A,Button B/B,A',
    'wwfroyal': 'Attack,Grapple,Support/Y,B,A',
    'zerogu2': 'Shot,Turn/B,A',
    'zombrvn zombrvne zombrvno': 'Guard,Attack,Gun/Y,B,A',
}
SET_BUTTONS = {k: v for ks, v in BUTTON_ROWS.items() for k in ks.split()}
GENERIC_BUTTONS = 'Button 1,Button 2,Button 3,Button 4,Button 5,Button 6/Y,X,L,B,A,R'

# MAME 0.289's names (sega/naomi.cpp) for the .mras, made by work/netboot/mamenames/gen.py: a cartridge by its
# header's game ID and date, from the MAME ROMs' own headers (with its first ROM's CRC and size in MB, and where
# revisions share a header the CRCs of its eighths, for an image with a few bytes patched); a GD-ROM game by ID and
# date where checked by hand, else by title; an Atomiswave game by the title in its Atomiswave header (the names of
# the Atomiswave core's .mras, and a few titles by hand)
# MAME_ROWS: (ID, date, first ROM's CRC, its MB, MAME set, description, CRCs of its eighths)
# NB_TITLES: (a NAOMI header's title as norm() makes it, the MAME set): titles checked by hand
# MAME_PARENT: a clone set -> its parent (several revisions an image cannot tell apart: the parent set name)
# AW_NAMES: (the title as norm() makes it, the .mra name, its set name)
MAME_ROWS = [
    ('BBK0', '19991220', 0xbd910478, 4, '18wheelro', '18 Wheeler: American Pro Trucker (deluxe)', 'bc92b6a6ad181d6704d04e1736d1ad19f1c9a572eeff6f27e51cca07504bf849'),
    ('BBK0', '19991220', 0x219b29b0, 4, '18wheelr', '18 Wheeler: American Pro Trucker (deluxe, Rev A)', '59eb44606f3f84692d30af9bbf2221c2d368d52f6769e96e5a9977e0504bf849'),
    ('BBK0', '19991220', 0x67b0122d, 4, '18wheelrt', '18 Wheeler: American Pro Trucker (deluxe, Rev T)', '4940361111e82a10ff4fa988b88407d055a79df69c5080f3e51cca07504bf849'),
    ('BBK0', '19991220', 0xbfaf8302, 4, '18wheels', '18 Wheeler: American Pro Trucker (standard)', '3704374c2dbe96520d3a8c3bab7279e1c6e3f4278f2df5dd5a9977e0504bf849'),
    ('BBK0', '19991220', 0xa540bdee, 4, '18wheelu', '18 Wheeler: American Pro Trucker (upright)', '8c603e9b7546b5c62c2f0e701a58aaddd67ce74c9c5080f3ff139f4b504bf849'),
    ('BAE0', '19990314', 0x08f22bab, 4, 'alpilotj', 'Airline Pilots (Japan, Rev A)', '101b222d5faa365d3498748a79248b0522f8e4b42b30a411147b701b30b6fd7e'),
    ('BAE0', '19990314', 0x56893156, 4, 'alpilot', 'Airline Pilots (World, Rev B)', 'dc6d96608a4ec4e7de6246d779248b0522f8e4b42b30a411147b701b30b6fd7e'),
    ('', '', 0x00000000, 0, 'ausfache', 'Akatsuki Blitzkampf Ausf. Achse (Japan)', ''),
    ('BCQ0', '20000831', 0x0fea04fc, 4, 'alienfnta', 'Alien Front (Rev A)', 'bf41987d5b62faa3085f4d029e76d668604fbdedb9ff9b2ac4f2f1e0bac41a89'),
    ('BCQ0', '20000831', 0x2303d764, 4, 'alienfnt', 'Alien Front (Rev T)', '87c20894105726b450ef6d8b53093fab604fbdedb9ff9b2ac4f2f1e0bac41a89'),
    ('', '', 0x00000000, 0, 'asndynmt', 'Asian Dynamite / Dynamite Deka EX', ''),
    ('', '', 0x00000000, 0, 'asndynmto', 'Asian Dynamite / Dynamite Deka EX (older)', ''),
    ('', '', 0x00000000, 0, 'azumanga', 'Azumanga Daioh Puzzle Bobble (GDL-0018)', ''),
    ('', '', 0x00000000, 0, 'beachspi', 'Beach Spikers (GDS-0014)', ''),
    ('', '', 0x00000000, 0, 'bdrdown', 'Border Down (Rev A) (GDL-0023A)', ''),
    ('BBU0', '20000401', 0xa15c54b5, 4, 'cspike', 'Cannon Spike / Gun Spike', ''),
    ('', '', 0x00000000, 0, 'cvs2', 'Capcom Vs. SNK 2: Mark Of The Millennium 2001 (USA) (GDL-0008)', ''),
    ('', '', 0x00000000, 0, 'cvs2mf', 'Capcom Vs. SNK 2: Millionaire Fighting 2001 (Japan, Rev A) (GDL-0007A)', ''),
    ('BBT0', '20000802', 0x8717da61, 4, 'capsnkb', 'Capcom Vs. SNK: Millennium Fight 2000', ''),
    ('BBT0', '20000804', 0xfe00650f, 4, 'capsnka', 'Capcom Vs. SNK: Millennium Fight 2000 (Rev A)', 'd23a9e7b3162852c5d7d8908cc7611930a6c46fbef2773bc504bf8490cee25fd'),
    ('BBT0', '20000804', 0x3dbf8eb2, 4, 'capsnk', 'Capcom Vs. SNK: Millennium Fight 2000 (Rev C)', '9ce05023af8f41d5ce3b64485e5bb0f691792e4b14e7cac1504bf8498060f9c6'),
    ('', '', 0x00000000, 0, 'cvsgd', 'Capcom Vs. SNK: Millennium Fight 2000 Pro (Japan) (GDL-0004)', ''),
    ('', '', 0x00000000, 0, 'cfield', 'Chaos Field (Japan) (GDL-0025)', ''),
    ('', '', 0x00000000, 0, 'cleoftp', 'Cleopatra Fortune Plus (GDL-0012)', ''),
    ('', '', 0x00000000, 0, 'clubkcyco', 'Club Kart for Cycraft (GDS-0029)', ''),
    ('', '', 0x00000000, 0, 'clubkcyc', 'Club Kart for Cycraft (Rev A) (GDS-0029A)', ''),
    ('', '', 0x00000000, 0, 'clubkprz', 'Club Kart Prize (Export, Japan, Rev A)', ''),
    ('', '', 0x00000000, 0, 'clubkpzb', 'Club Kart Prize Version B (Export, Japan)', ''),
    ('', '', 0x00000000, 0, 'clubkpzbp', 'Club Kart Prize Version B (prototype)', ''),
    ('', '', 0x00000000, 0, 'clubkrto', 'Club Kart: European Session', ''),
    ('', '', 0x00000000, 0, 'clubk2kp', 'Club Kart: European Session (2003, prototype, set 1)', ''),
    ('', '', 0x00000000, 0, 'clubk2kpa', 'Club Kart: European Session (2003, prototype, set 2)', ''),
    ('', '', 0x00000000, 0, 'clubk2k3', 'Club Kart: European Session (2003, Rev A)', ''),
    ('', '', 0x00000000, 0, 'clubkrta', 'Club Kart: European Session (Rev A)', ''),
    ('', '', 0x00000000, 0, 'clubkrtc', 'Club Kart: European Session (Rev C)', ''),
    ('', '', 0x00000000, 0, 'clubkrt', 'Club Kart: European Session (Rev D)', ''),
    ('', '', 0x00000000, 0, 'confmiss', 'Confidential Mission (GDS-0001)', ''),
    ('BCHB', '20001010', 0xf8597496, 4, 'csmasho', 'Cosmic Smash', ''),
    ('BCHB', '20001228', 0xd628dbce, 4, 'csmash', 'Cosmic Smash (Rev A)', ''),
    ('BCG0', '20000909', 0xba0ee505, 4, 'crackndj', "Crackin' DJ", ''),
    ('BDK0', '20010614', 0x54faff5c, 4, 'crakndj2', "Crackin' DJ Part 2 (Japan)", ''),
    ('BAC0', '19990219', 0xf1de77b7, 4, 'crzytaxi', 'Crazy Taxi', ''),
    ('BBV0', '20000508', 0x9852eda2, 4, 'vonot', 'Cyber Troopers Virtual-On: Oratorio Tangram M.S.B.S. ver 5.66 2000 Edition', ''),
    ('BAL1', '19991018', 0x313d0e55, 4, 'doa2', 'Dead or Alive 2', '6a69f138efbbd0455b24a1c2a874ac4a22400c94e6fe122181327f602eaca36d'),
    ('BAL1', '19991018', 0x30f93b5e, 4, 'doa2a', 'Dead or Alive 2 (Rev A)', '51f87770ab5da3ce24291cc5b79dabe522400c94e6fe122181327f602eaca36d'),
    ('BAL1', '19991018', 0x94b16f08, 4, 'doa2m', 'Dead or Alive 2 Millennium', '897f6b4f0571d938ce9decd1482975940e15e39c12a303e4c9c3ac3f8183f977'),
    ('BCM0', '20001031', 0xedc20e44, 4, 'deathcoxo', 'Death Crimson OX (Japan)', '7bfb736817938a89dadb36ce3950110073761c0108d9313262a1349875660aac'),
    ('BCM0', '20001031', 0xb60e113e, 4, 'deathcoxj', 'Death Crimson OX (Japan, Rev A)', '5a70cdf217938a89dadb36ce3950110073761c0108d9313262a1349875660aac'),
    ('BCM0', '20001031', 0x0580a27e, 4, 'deathcox', 'Death Crimson OX (USA)', 'adc533395f992ab4dd128497ac0b7b21ae770388640673e2e10bf8f775660aac'),
    ('BAT ', '19990728', 0x5ae18595, 4, 'shangril', 'Dengen Tenshi Taisen Janshi Shangri-la', ''),
    ('BAX0', '19991001', 0x5e708879, 4, 'derbyoc', 'Derby Owners Club (Japan, Rev B)', ''),
    ('BBX0', '19991001', 0x1e8e067c, 4, 'derbyo2k', 'Derby Owners Club 2000 Ver.2 (Japan, Rev A)', ''),
    ('BDY0', '20010704', 0xfcac20eb, 4, 'derbyoc2', 'Derby Owners Club II Ver.2.1 (Japan, Rev B)', ''),
    ('BEF0', '20011030', 0x56dee69a, 4, 'drbyocwa', 'Derby Owners Club World Edition (Rev A)', 'c9fc94c1c34b27012e7c10b5694bd3b52e77f719c9afa2eb769f4d53ff3b54cf'),
    ('BEF0', '20011030', 0x8df5434b, 4, 'drbyocwb', 'Derby Owners Club World Edition (Rev B)', 'de45f66274a04ab45baa123c9d348dbb64d1d4b1285e39907febea10d75c1d05'),
    ('BEF0', '20011030', 0x50053f82, 4, 'drbyocwc', 'Derby Owners Club World Edition (Rev C)', '3a35308b1818e5c1df7ef51ffd217975504bf849504bf84949695431504bf849'),
    ('BEF0', '20011030', 0x18dc46b7, 4, 'drbyocwt', 'Derby Owners Club World Edition (Rev T)', '36129b479a00c91afd2b71e52c9b8933504bf849504bf849f8c3aa7a504bf849'),
    ('BEF0', '20011030', 0xe6c0cb0c, 4, 'derbyocw', 'Derby Owners Club World Edition EX (Rev D)', '7363a16b516dd1364fea213f1a01ae602a54e583b0a0a877af4df39fc8b9e6a8'),
    ('', '', 0x00000000, 0, 'starseek', 'Doki Doki Idol Star Seeker (GDL-0005)', ''),
    ('', '', 0x00000000, 0, 'dragntra', 'Dragon Treasure (Rev A) (GDS-0030A)', ''),
    ('', '', 0x00000000, 0, 'dragntr', 'Dragon Treasure (Rev B) (GDS-0030B)', ''),
    ('', '', 0x00000000, 0, 'dragntr2', 'Dragon Treasure 2 (Rev A) (GDS-0037A)', ''),
    ('', '', 0x00000000, 0, 'dragntr3', 'Dragon Treasure 3 (Rev A) (GDS-0041A)', ''),
    ('', '', 0x00000000, 0, 'sgdrvsim', 'Driving Simulator', ''),
    ('BBD0', '19991020', 0x6d0e0785, 2, 'dybb99', "Dynamite Baseball '99 (Japan, Rev B)", ''),
    ('BAA0', '19981208', 0xba61e248, 2, 'dybbnao', 'Dynamite Baseball NAOMI (Japan)', ''),
    ('BAM1', '19990705', 0x04e8acec, 4, 'f355', 'Ferrari F355 Challenge (deluxe, no link)', '9121d6be22d891089b4c67ec1d45c08dac65d2a8d7d6ddfd504bf84909c89bd0'),
    ('BAM@', '19990519', 0x298cbe94, 4, 'f355p', 'Ferrari F355 Challenge (private show version)', ''),
    ('BAM1', '19990705', 0xa29edec2, 4, 'f355twin', 'Ferrari F355 Challenge (twin/deluxe)', '6dfbac246290d9db0bc9371b5e99922caf25b4454bbdb02f2aaf09ae504bf849'),
    ('BAM1', '19990705', 0x2c43b053, 4, 'f355twinp', 'Ferrari F355 Challenge (twin/deluxe, preview)', '73e4e67fe02be18b0bd45c14a23b240c504bf8493e602995ee96b999504bf849'),
    ('BCF0', '20000929', 0x36de514c, 4, 'f355twn2', 'Ferrari F355 Challenge 2 - International Course Edition (twin/deluxe)', ''),
    ('BCC0', '20000703', 0x4ca3149c, 4, 'gram2000', 'Giant Gram 2000', ''),
    ('BAJ ', '19981208', 0x0a198278, 2, 'ggram2', 'Giant Gram: All Japan Pro Wrestling 2 (Japan)', ''),
    ('BCK2', '20000929', 0x876b3c97, 2, 'gwing2', 'Giga Wing 2', ''),
    ('BCA0', '20000101', 0xed2d289f, 4, 'ggx', 'Guilty Gear X', ''),
    ('', '', 0x00000000, 0, 'ggxxrlo', 'Guilty Gear XX #Reload (Japan) (GDL-0019)', ''),
    ('', '', 0x00000000, 0, 'ggxxrl', 'Guilty Gear XX #Reload (Japan, Rev A) (GDL-0019A)', ''),
    ('', '', 0x00000000, 0, 'ggxx', 'Guilty Gear XX (GDL-0011)', ''),
    ('', '', 0x00000000, 0, 'ggxxac', 'Guilty Gear XX Accent Core (Japan) (GDL-0041)', ''),
    ('', '', 0x00000000, 0, 'ggxxsla', 'Guilty Gear XX Slash (Japan, Rev A) (GDL-0033A)', ''),
    ('BDE0', '20010627', 0x121ea283, 8, 'gunsur2j', 'Gun Survivor 2 Biohazard Code: Veronica (Japan, BHF1 Ver.E)', 'ddea42167a525b85ba920174a738ea1ccb5947a3a738ea1ca738ea1cefbc0ad9'),
    ('BDE0', '20010627', 0x756e0de6, 8, 'gunsur2', 'Gun Survivor 2 Biohazard Code: Veronica (World, BHF2 Ver.E)', '7bccf287908f48f2aafa60fda738ea1ca80a0e7fa738ea1ca738ea1cefbc0ad9'),
    ('BCW0', '20010606', 0xc5cb0d3b, 4, 'hmgeo', 'Heavy Metal: Geomatrix (Rev B)', ''),
    ('BAH0', '19990923', 0x335c9e25, 2, 'suchie3', 'Idol Janshi Suchie-Pai 3 (Japan)', ''),
    ('', '', 0x00000000, 0, 'ikaruga', 'Ikaruga (GDL-0010)', ''),
    ('', '', 0x00000000, 0, 'illvelo', 'Illvelo (Illmatic Envelope) (Japan)', ''),
    ('', '', 0x00000000, 0, 'initdexpo', 'Initial D Arcade Stage (Export) (GDS-0025)', ''),
    ('', '', 0x00000000, 0, 'initdexp', 'Initial D Arcade Stage (Export, Rev A) (GDS-0025A)', ''),
    ('', '', 0x00000000, 0, 'initdo', 'Initial D Arcade Stage (Japan) (GDS-0020)', ''),
    ('', '', 0x00000000, 0, 'initd', 'Initial D Arcade Stage (Japan, Rev B) (GDS-0020B)', ''),
    ('', '', 0x00000000, 0, 'initdv2e', 'Initial D Arcade Stage Ver. 2 (Export) (GDS-0027)', ''),
    ('', '', 0x00000000, 0, 'initdv2jo', 'Initial D Arcade Stage Ver. 2 (Japan) (GDS-0026)', ''),
    ('', '', 0x00000000, 0, 'initdv2ja', 'Initial D Arcade Stage Ver. 2 (Japan, Rev A) (GDS-0026A)', ''),
    ('', '', 0x00000000, 0, 'initdv2j', 'Initial D Arcade Stage Ver. 2 (Japan, Rev B) (GDS-0026B)', ''),
    ('', '', 0x00000000, 0, 'initdv3e', 'Initial D Arcade Stage Ver. 3 (Export) (GDS-0033)', ''),
    ('', '', 0x00000000, 0, 'initdv3jb', 'Initial D Arcade Stage Ver. 3 (Japan, Rev B) (GDS-0032B)', ''),
    ('', '', 0x00000000, 0, 'initdv3j', 'Initial D Arcade Stage Ver. 3 (Japan, Rev C) (GDS-0032C)', ''),
    ('', '', 0x00000000, 0, 'inidv3ca', 'Initial D Arcade Stage Ver. 3 Cycraft Edition (Export, Rev A) (GDS-0039A)', ''),
    ('', '', 0x00000000, 0, 'inidv3cy', 'Initial D Arcade Stage Ver. 3 Cycraft Edition (Export, Rev B) (GDS-0039B)', ''),
    ('BDP0', '20010706', 0xbc3a1397, 4, 'inunoos', 'Inu no Osanpo / Dog Walking (Japan, Export, Rev A)', ''),
    ('BAU0', '19990901', 0x18f8f3bc, 4, 'jambo', 'Jambo! Safari (Rev A)', ''),
    ('', '', 0x00000000, 0, 'jingystm', 'Jingi Storm - The Arcade (Japan) (GDL-0037)', ''),
    ('', '', 0x00000000, 0, 'karous', 'Karous (Japan) (GDL-0040)', ''),
    ('BBL0', '19991220', 0x6f4acc31, 2, 'marstv', 'Kasei Channel Mars TV (Japan)', ''),
    ('BJG0', '20040512', 0x935453e8, 4, 'kick4csh', "Kick '4' Cash (Export)", ''),
    ('', '', 0x00000000, 0, 'kurucham', 'Kurukuru Chameleon (Japan) (GDL-0034)', ''),
    ('', '', 0x00000000, 0, 'keyboard', 'La Keyboard (GDS-0017)', ''),
    ('', '', 0x00000000, 0, 'lupinshoo', 'Lupin The Third - The Shooting (GDS-0018)', ''),
    ('', '', 0x00000000, 0, 'lupinsho', 'Lupin The Third - The Shooting (Rev A) (GDS-0018A)', ''),
    ('', '', 0x00000000, 0, 'luptype', 'Lupin The Third - The Typing (Rev A) (GDS-0021A)', ''),
    ('', '', 0x00000000, 0, 'mamonoro', 'Mamoru-kun wa Norowarete Shimatta! (Japan)', ''),
    ('', '', 0x00000000, 0, 'manicpnc', 'Manic Panic Ghosts! (USA, Export)', ''),
    ('BBG0', '20000225', 0x5d5b7ad1, 4, 'mvsc2', 'Marvel Vs. Capcom 2: New Age of Heroes (Export, Korea, Rev A)', ''),
    ('BBG0', '20000217', 0x96038276, 4, 'mvsc2u', 'Marvel Vs. Capcom 2: New Age of Heroes (USA, Rev A)', ''),
    ('', '', 0x00000000, 0, 'mazanj', 'Mazan: Flash of the Blade (Japan, MAZ1 Ver.A)', ''),
    ('', '', 0x00000000, 0, 'mazanu', 'Mazan: Flash of the Blade (US, MAZ3 Ver.A)', ''),
    ('', '', 0x00000000, 0, 'mazan', 'Mazan: Flash of the Blade (World, MAZ2 Ver.A)', ''),
    ('', '', 0x00000000, 0, 'meltyblo', 'Melty Blood Act Cadenza (Japan) (GDL-0028)', ''),
    ('', '', 0x00000000, 0, 'meltybld', 'Melty Blood Act Cadenza Ver. A (Japan) (GDL-0028C)', ''),
    ('', '', 0x00000000, 0, 'meltybo', 'Melty Blood Act Cadenza Version B (Japan) (GDL-0039)', ''),
    ('', '', 0x00000000, 0, 'meltyb', 'Melty Blood Act Cadenza Version B2 (Japan) (GDL-0039A)', ''),
    ('', '', 0x00000000, 0, 'mbaao', 'Melty Blood Actress Again (Japan)', ''),
    ('', '', 0x00000000, 0, 'mbaa', 'Melty Blood Actress Again Version A (Japan, Rev A)', ''),
    ('BCV0', '20010301', 0x03e8600d, 4, 'gundmct', 'Mobile Suit Gundam: Federation Vs. Zeon', ''),
    ('', '', 0x00000000, 0, 'gundmgd', 'Mobile Suit Gundam: Federation Vs. Zeon (GDL-0001)', ''),
    ('', '', 0x00000000, 0, 'gundmxgd', 'Mobile Suit Gundam: Federation Vs. Zeon DX (USA, Japan) (GDL-0006)', ''),
    ('', '', 0x00000000, 0, 'moeru', 'Moeru Casinyo (Japan) (GDL-0013)', ''),
    ('', '', 0x00000000, 0, 'monkeyba', 'Monkey Ball (GDS-0008)', ''),
    ('', '', 0x00000000, 0, 'chocomk', "Musapey's Choco Marker (Rev A) (GDL-0014A)", ''),
    ('', '', 0x00000000, 0, 'mushikc', 'Mushiking The King Of Beetle (2K3 2ND Ver. 1.000-, China)', ''),
    ('BHW0', '20020810', 0xdccb210b, 4, 'mushikk', 'Mushiking The King Of Beetle (2K3 2ND Ver. 1.000-, Korea)', '116d8ba34f9b2fbe33636d85504bf849f32f3bee504bf849504bf849504bf849'),
    ('BHW0', '20020810', 0x90e411bf, 4, 'mushikeo', 'Mushiking The King Of Beetle (2K3 2ND Ver. 1.002-, World)', '7defdd2a2509e09748008eb3504bf8498dc0b4ab504bf849504bf849504bf849'),
    ('BHW0', '20020810', 0x5ecf807b, 4, 'mushike', 'Mushiking The King Of Beetle (2K3 2ND Ver. 1.003-, World)', '167b2bca72fe93d2b37b6a59504bf849da85529f504bf849504bf849504bf849'),
    ('', '', 0x00000000, 0, 'mushikep', "Mushiking The King Of Beetle (MUSHIUSA '04 1ST, Prototype)", ''),
    ('', '', 0x00000000, 0, 'mushik2k', 'Mushiking The King Of Beetles - Mushiking II / III / III+ (Ver. 1.000-) (Korea)', ''),
    ('', '', 0x00000000, 0, 'mushi2eo', 'Mushiking The King Of Beetles - Mushiking II / III / III+ (Ver. 1.001) (World)', ''),
    ('', '', 0x00000000, 0, 'mushik2e', 'Mushiking The King Of Beetles - Mushiking II / III / III+ (Ver. 2.001) (World)', ''),
    ('', '', 0x00000000, 0, 'mushik4t', 'Mushiking The King Of Beetles - Mushiking IV / V / VI (Taiwan)', ''),
    ('', '', 0x00000000, 0, 'mushik4e', 'Mushiking The King Of Beetles - Mushiking IV / V / VI (World)', ''),
    ('BGY0', '20030901', 0x4e5d7b69, 4, 'mushi2k3', 'Mushiking The King Of Beetles 2003 Second (Japan)', ''),
    ('BJU0', '20041115', 0xad9237ce, 4, 'mushi2k4', 'Mushiking The King Of Beetles 2004 Second (Japan)', ''),
    ('BKE0', '20050401', 0x9d26e2fc, 4, 'mushi2k5', 'Mushiking The King Of Beetles 2005 First (Japan)', ''),
    ('BLW0', '20060517', 0xd348a3a7, 64, 'mushi2k61', 'Mushiking The King Of Beetles 2006 First (Japan)', ''),
    ('BLW1', '20061030', 0x6e6c6633, 64, 'mushi2k62', 'Mushiking The King Of Beetles 2006 Second (Japan)', ''),
    ('', '', 0x00000000, 0, 'ndcfboxa', 'Naomi DIMM Firmware Update for CF-BOX (4.01) (GDS-0042A)', ''),
    ('', '', 0x00000000, 0, 'ngdup23a', 'Naomi DIMM Firmware Updater (2.13) (GDS-0023A)', ''),
    ('', '', 0x00000000, 0, 'ngdup23c', 'Naomi DIMM Firmware Updater (2.17) (GDS-0023C)', ''),
    ('', '', 0x00000000, 0, 'ngdup23e', 'Naomi DIMM Firmware Updater (3.17) (GDS-0023E)', ''),
    ('', '', 0x00000000, 0, 'ninjaslta', 'Ninja Assault (Asia, NJA4 Ver.A)', ''),
    ('', '', 0x00000000, 0, 'ninjasltj', 'Ninja Assault (Japan, NJA1 Ver.A)', ''),
    ('', '', 0x00000000, 0, 'ninjasltu', 'Ninja Assault (US, NJA3 Ver.A)', ''),
    ('', '', 0x00000000, 0, 'ninjaslt', 'Ninja Assault (World, NJA2 Ver.A)', ''),
    ('BCB0', '20000801', 0x8639d1e5, 2, 'ntvmys', 'Nittere Shiki! Mirai Yosou Studio / NTV Future Forecast Studio (Japan, Rev A)', ''),
    ('', '', 0x00000000, 0, 'takoron', 'Noukone Puzzle Takoron (Japan) (GDL-0042)', ''),
    ('BAW0', '20030703', 0xf127bdab, 4, 'oinori', 'Oinori-daimyoujin Matsuri', ''),
    ('BAZ0', '19991001', 0x3bdafb6a, 4, 'otrigger', 'OutTrigger', ''),
    ('', '', 0x00000000, 0, 'pokasuka', 'Pokasuka Ghost! (Japan)', ''),
    ('BAB0', '19990119', 0x62c7acc0, 2, 'pstone', 'Power Stone', ''),
    ('BBJ0', '19990215', 0x185761d6, 4, 'pstone2', 'Power Stone 2', '6ee824a2778e1efa1d06d016bdc5421f00b013b70ad07c21631dd549504bf849'),
    ('BBJ0', '19990215', 0x3175e60f, 8, 'pstone2b', 'Power Stone 2 (bootleg)', 'd92651b0e725abffad6553bb54bb21c9edb1e1edfbfa3260956bac74956bac74'),
    ('BCL0', '20000929', 0xf4ccf1ec, 4, 'pjustica', 'Project Justice / Moero! Justice Gakuen (Rev A)', '75ac39b9d034ecfe5bf2daf91c224f2688987cd6e543be0e504bf8497e2bd11a'),
    ('BCL0', '20000929', 0xd0dbdf40, 4, 'pjustic', 'Project Justice / Moero! Justice Gakuen (Rev B)', '6a8ac6a6693a806db18076a09375bcda2ebab9f234a2782a504bf8497e2bd11a'),
    ('', '', 0x00000000, 0, 'psyvar2', 'Psyvariar 2 - The Will To Fabricate (Japan) (GDL-0024)', ''),
    ('', '', 0x00000000, 0, 'puyofev', 'Puyo Pop Fever (World) (GDS-0034)', ''),
    ('BBB0', '19991208', 0x3882dd01, 4, 'puyoda', 'Puyo Puyo Da! (Japan)', ''),
    ('', '', 0x00000000, 0, 'puyofevj', 'Puyo Puyo Fever (Japan) (GDS-0031)', ''),
    ('', '', 0x00000000, 0, 'puyofevp', 'Puyo Puyo Fever (prototype ver 0.01)', ''),
    ('BBW0', '20000608', 0x3f76087e, 4, 'qmegamis', 'Quiz Aa! Megami-sama ~Tatakau Tsubasa to Tomoni~ (Japan)', ''),
    ('', '', 0x00000000, 0, 'quizqgd', 'Quiz Keitai Q mode (GDL-0017)', ''),
    ('', '', 0x00000000, 0, 'radirgyo', 'Radirgy (Japan) (GDL-0032)', ''),
    ('', '', 0x00000000, 0, 'radirgy', 'Radirgy (Japan, Rev A) (GDL-0032A)', ''),
    ('', '', 0x00000000, 0, 'radirgyn', 'Radirgy Noa (Japan)', ''),
    ('', '', 0x00000000, 0, 'rhytngk', 'Rhythm Tengoku (Japan)', ''),
    ('BAF2', '19990602', 0x4756bfc5, 4, 'ringouto', 'Ring Out 4x4', '0e28b73aa48274bb504bf849504bf8491da5afbd504bf849c3babcc3504bf849'),
    ('BAF2', '19990602', 0x1d419767, 4, 'ringout', 'Ring Out 4x4 (Rev A)', 'e5bc336da6117f2e504bf849504bf849467e2f90504bf849c3babcc3504bf849'),
    ('BBES', '19991203', 0xad99ba06, 4, 'sambaa', 'Samba De Amigo (Rev A)', ''),
    ('BBEm', '19991203', 0x893116b8, 4, 'samba', 'Samba De Amigo (Rev B)', ''),
    ('BBEu', '20000428', 0xca069449, 4, 'sambap', 'Samba De Amigo (USA, prototype)', ''),
    ('BCP0', '20001203', 0x8b6fed00, 4, 'samba2k', 'Samba de Amigo ver. 2000 (Japan)', ''),
    ('BBS0', '20000306', 0x9d984375, 4, 'smarinef', 'Sega Marine Fishing', ''),
    ('BBZ1', '20000921', 0xf3fd304b, 4, 'sstrkfgt', 'Sega Strike Fighter (Rev A)', ''),
    ('BBZ0', '20011106', 0xc24e4a70, 4, 'sstrkfgta', 'Sega Strike Fighter (Rev A, no training mode)', ''),
    ('0BBC', '19990916', 0x486b2fdf, 2, 'sgtetris', 'Sega Tetris', ''),
    ('', '', 0x00000000, 0, 'mj1a', 'Sega Yonin Uchi Mahjong MJ (Update Disc Ver.1.007, Japan) (CDP-10002A)', ''),
    ('', '', 0x00000000, 0, 'mj1b', 'Sega Yonin Uchi Mahjong MJ (Update Disc Ver.1.008, Japan) (CDP-10002B)', ''),
    ('', '', 0x00000000, 0, 'mj1c', 'Sega Yonin Uchi Mahjong MJ (Update Disc Ver.1.011, Japan) (CDP-10002C)', ''),
    ('', '', 0x00000000, 0, 'mj1d', 'Sega Yonin Uchi Mahjong MJ Network Taisen Ver. (Update Disc Ver.2.000, Japan) (CDP-10002D)', ''),
    ('', '', 0x00000000, 0, 'mj1e', 'Sega Yonin Uchi Mahjong MJ Network Taisen Ver. (Update Disc Ver.2.002, Japan) (CDP-10002E)', ''),
    ('', '', 0x00000000, 0, 'mj1', 'Sega Yonin Uchi Mahjong MJ Network Taisen Ver. (Update Disc Ver.3.000, Japan) (CDP-10002F)', ''),
    ('', '', 0x00000000, 0, 'senkoo', 'Senko no Ronde (Japan) (GDL-0030)', ''),
    ('', '', 0x00000000, 0, 'senko', 'Senko no Ronde (Japan, Rev A) (GDL-0030A)', ''),
    ('', '', 0x00000000, 0, 'senkosp', 'Senko no Ronde Special (Export, Japan) (GDL-0038)', ''),
    ('', '', 0x00000000, 0, 'shaktam', 'Shakatto Tambourine (Rev B) (GDS-0002B)', ''),
    ('', '', 0x00000000, 0, 'shaktamb', 'Shakatto Tambourine Cho Powerup Chu (2K1 AUT) (GDS-0016)', ''),
    ('', '', 0x00000000, 0, 'shaktmsp', 'Shakatto Tambourine Motto Norinori Shinkyoku Tsuika (2K1 SPR) (GDS-0013)', ''),
    ('', '', 0x00000000, 0, 'shikgam2', 'Shikigami no Shiro II / The Castle of Shikigami II (GDL-0021)', ''),
    ('BBQ1', '20000301', 0x862e673d, 8, 'toukon4', 'Shin Nihon Pro Wrestling Toukon Retsuden 4 Arcade Edition (Japan, TRF1 Ver.A)', ''),
    ('BPJ0', '20070801', 0x30f0dcda, 64, 'sl2007', 'Shooting Love 2007 (Japan)', ''),
    ('BEVA', '20020808', 0x5c229638, 4, 'shootopl', 'Shootout Pool', ''),
    ('BGQB', '20041210', 0xd575f311, 4, 'shootplm', 'Shootout Pool Prize (Export) / Shootout Pool The Medal (Japan) Version B', '9013573aed218683e4f0d95a504bf849504bf849504bf84997e34813c73953a7'),
    ('BGQB', '20041210', 0x0ee293cf, 4, 'shootplmp', 'Shootout Pool Prize (Export) / Shootout Pool The Medal (Japan) Version B (prototype)', 'e2e46b14cf9c9396645ce528504bf849504bf849504bf849739f8ea6e1484b7b'),
    ('BGQA', '20021206', 0x622a9ba0, 4, 'shootpl', 'Shootout Pool Prize (Export) / Shootout Pool The Medal (Japan, Rev A)', ''),
    ('BCE0', '20000701', 0x477fa123, 4, 'slasho', 'Slashout', ''),
    ('', '', 0x00000000, 0, 'slashout', 'Slashout (GDS-0004)', ''),
    ('0BFU', '20030430', 0xef7fe4ba, 4, 'anpanman2a', 'Soreike! Anpanman Popcorn Koujou 2 (Rev A)', ''),
    ('0BFU', '20030916', 0x7c810603, 4, 'anpanman2', 'Soreike! Anpanman Popcorn Koujou 2 (Rev C)', ''),
    ('', '', 0x00000000, 0, 'soulsurf', 'Soul Surfer (Rev A)', ''),
    ('BAV5', '19991217', 0x814ff5d1, 4, 'spawn', "Spawn: In the Demon's Hand (Rev B)", ''),
    ('', '', 0x00000000, 0, 'spkrbtl', 'Spikers Battle (GDS-0005)', ''),
    ('', '', 0x00000000, 0, 'sprtjam', 'Sports Jam (GDS-0003)', ''),
    ('BAW0', '19990901', 0xd5893a19, 2, 'shorsel', 'Star Horse (live and backup)', '1cec10d4695f377a461d6d9a4af0edbd50caea37ac6fde52e20eea227535826d'),
    ('BAW0', '19990901', 0x7300bc6c, 4, 'shorsem', 'Star Horse (main screens)', '49787f6fe401914373597864e25d62e3504bf849504bf849504bf849504bf849'),
    ('BAW0', '19990901', 0x7caccc5e, 4, 'shorse', 'Star Horse (satellite)', 'b0b5bab49ec8560918e1e73e90a98774bc7666d5504bf849504bf849504bf849'),
    ('BAW0', '19990901', 0x2d19b6a2, 4, 'shors2k1', 'Star Horse 2001 (satellite, Rev B)', '89938d3c825298eebacd1606c1671f3049846ff47c8d9d0c504bf849504bf849'),
    ('BAW0', '19990901', 0x25fbbf6e, 4, 'shors2k2l', 'Star Horse 2002 (live)', '85dc5e2f46025c1218e1e73ee25d62e3504bf849504bf849504bf849504bf849'),
    ('BAW0', '19990901', 0x23dbad62, 4, 'shors2k2m', 'Star Horse 2002 (main screens)', 'cb99f74a9e73bf0da9ba78a53525a1f4ec18fb1eadd3b87e504bf849504bf849'),
    ('BAW0', '19990901', 0xabf21b86, 4, 'shors2k2s', 'Star Horse 2002 (sound and backup, Rev A)', 'b71d0fc746025c1218e1e73ee25d62e3504bf849504bf849504bf849504bf849'),
    ('BFM0', '20021101', 0x26c53dac, 4, 'shors2k2', 'Star Horse 2002 (sound, Export/Taiwan)', ''),
    ('', '', 0x00000000, 0, 'shorsepb', 'Star Horse Progress (backup data)', ''),
    ('BAW0', '19990901', 0x8df0f545, 4, 'shorsepl', 'Star Horse Progress (live, Rev A)', 'cb914a9f46025c1218e1e73ee25d62e3504bf849504bf849504bf849504bf849'),
    ('BAW0', '20031201', 0x9388f109, 4, 'shorsepm', 'Star Horse Progress (main screens, Rev B)', ''),
    ('BAW0', '20020710', 0x34ef47d2, 4, 'shorsep', 'Star Horse Progress (satellite, Rev A)', ''),
    ('BAW0', '19990901', 0xec61a9e8, 4, 'shorseps', 'Star Horse Progress (sound & backup, Rev A)', 'cbbc3cdb46025c1218e1e73ee25d62e3504bf849504bf849504bf849504bf849'),
    ('BAW0', '20090717', 0x05231d7c, 64, 'shorseprl', 'Star Horse Progress Returns (live and voice)', '98d7dbd631e94b6279f2eb48236d0805e1e9484ce2deb3af170df54db4ef5da9'),
    ('', '', 0x00000000, 0, 'shorseprvl', 'Star Horse Progress Returns (main screen left)', ''),
    ('BAW0', '20090717', 0x038fe419, 64, 'shorseprvr', 'Star Horse Progress Returns (main screen right)', '59f2504eb5b2bc9488d534c70dd2e06621fb1e2ec1e90aafc3c55a1f2b63ce67'),
    ('BAW0', '20090717', 0x156797a4, 64, 'shorsepr', 'Star Horse Progress Returns (satellite)', 'e5d6057c6978493e4bcfeec548d605a14223777691e3175308bc3c48006fefe9'),
    ('', '', 0x00000000, 0, 'shorseprs', 'Star Horse Progress Returns (sound)', ''),
    ('', '', 0x00000000, 0, 'sfz3ugd', 'Street Fighter Zero 3 Upper (Japan) (GDL-0002)', ''),
    ('', '', 0x00000000, 0, 'ss2005o', 'Super Shanghai 2005 (Japan) (GDL-0031)', ''),
    ('', '', 0x00000000, 0, 'ss2005', 'Super Shanghai 2005 (Japan, Rev A) (GDL-0031A)', ''),
    ('0000', '19981208', 0x2733e65a, 4, 'hopper', 'SWP Hopper Board', ''),
    ('', '', 0x00000000, 0, 'tetkiwam', 'Tetris Kiwamemichi (Japan) (GDL-0020)', ''),
    ('', '', 0x00000000, 0, 'hotd2o', 'The House of the Dead 2', ''),
    ('', '', 0x00000000, 0, 'hotd2e', 'The House of the Dead 2 (Export)', ''),
    ('', '', 0x00000000, 0, 'hotd2p', 'The House of the Dead 2 (prototype)', ''),
    ('', '', 0x00000000, 0, 'hotd2', 'The House of the Dead 2 (USA)', ''),
    ('', '', 0x00000000, 0, 'kingrt66p', 'The King of Route 66 (prototype)', ''),
    ('', '', 0x00000000, 0, 'kingrt66', 'The King of Route 66 (Rev A)', ''),
    ('', '', 0x00000000, 0, 'mok', 'The Maze of the Kings (GDS-0022)', ''),
    ('BBN1', '19991213', 0xd848c889, 4, 'totdo', 'The Typing of the Dead', 'a4d776ee453b9671038252102f782ac3a18e9f2d504bf849504bf849504bf849'),
    ('BBN1', '19991213', 0x07d21033, 4, 'totd', 'The Typing of the Dead (Rev A)', '67177770ba125414ec3283f80d05cb6e1c34d13c504bf849504bf849504bf849'),
    ('BCJ0', '20000808', 0x678c3d50, 4, 'tokyobus', 'Tokyo Bus Guide (Japan, Rev A)', ''),
    ('BAP1', '19990807', 0xdbeee93c, 2, 'tduno', 'Touch de Uno! / Unou Nouryoku Check Machine (Japan)', ''),
    ('BBH2', '20000225', 0x1b58f24a, 2, 'tduno2', 'Touch de Uno! 2 (Japan)', ''),
    ('', '', 0x00000000, 0, 'zunou', 'Touch De Zunou (Japan, Rev A)', ''),
    ('BAR0', '19990722', 0xdbc76493, 4, 'toyfight', 'Toy Fighter', ''),
    ('', '', 0x00000000, 0, 'trghearto', 'Trigger Heart Exelica (Japan) (GDL-0036)', ''),
    ('', '', 0x00000000, 0, 'trgheart', 'Trigger Heart Exelica Ver.A (Japan) (GDL-0036A)', ''),
    ('', '', 0x00000000, 0, 'trizeal', 'Trizeal (Japan) (GDL-0026)', ''),
    ('', '', 0x00000000, 0, 'undefeat', 'Under Defeat (Japan) (GDL-0035)', ''),
    ('', '', 0x00000000, 0, 'usagiym', 'Usagi - Yamashiro Mahjong Hen (Japan) (GDL-0022)', ''),
    ('', '', 0x00000000, 0, 'vathlete', 'Virtua Athletics / Virtua Athlete (GDS-0019)', ''),
    ('', '', 0x00000000, 0, 'vathletep', 'Virtua Athletics / Virtua Athlete (prototype)', ''),
    ('', '', 0x00000000, 0, 'vf4o', 'Virtua Fighter 4 (GDS-0012)', ''),
    ('', '', 0x00000000, 0, 'vf4b', 'Virtua Fighter 4 (Rev B) (GDS-0012B)', ''),
    ('', '', 0x00000000, 0, 'vf4cart', 'Virtua Fighter 4 (World)', ''),
    ('', '', 0x00000000, 0, 'vf4', 'Virtua Fighter 4 Version C (GDS-0012C)', ''),
    ('', '', 0x00000000, 0, 'vf4evoa', 'Virtua Fighter 4: Evolution (Japan) (GDS-0024A)', ''),
    ('', '', 0x00000000, 0, 'vf4evob', 'Virtua Fighter 4: Evolution (Version B) (Japan) (GDS-0024B)', ''),
    ('', '', 0x00000000, 0, 'vf4evo', 'Virtua Fighter 4: Evolution (Version B) (Japan) (GDS-0024C)', ''),
    ('', '', 0x00000000, 0, 'vf4evoct', 'Virtua Fighter 4: Evolution (World)', ''),
    ('', '', 0x00000000, 0, 'vf4tuneda', 'Virtua Fighter 4: Final Tuned (Rev A) (GDS-0036A)', ''),
    ('', '', 0x00000000, 0, 'vf4tunedd', 'Virtua Fighter 4: Final Tuned (Ver. A) (GDS-0036D)', ''),
    ('', '', 0x00000000, 0, 'vf4tuned', 'Virtua Fighter 4: Final Tuned (Ver. B) (GDS-0036F)', ''),
    ('BAD0', '19990214', 0x2f391fdf, 4, 'dygolfp', 'Virtua Golf / Dynamic Golf (prototype)', 'bc1b2f4101186705497595402f844340f74dd2829a4fbaf80b7aae82b160e464'),
    ('', '', 0x00000000, 0, 'dygolf', 'Virtua Golf / Dynamic Golf (Rev A) (GDS-0009A)', ''),
    ('BBF0', '19991203', 0xfd91447e, 4, 'virnbao', 'Virtua NBA', ''),
    ('BBF ', '19991020', 0x5bbf7a45, 4, 'virnbap', 'Virtua NBA (prototype)', '7b2722e377a90eb2d8dd90249da7812d769486678bc50d67c832bddb3f65a1fe'),
    ('BBF ', '19991020', 0xb389295a, 4, 'virnbapa', 'Virtua NBA (prototype, 15.11)', '1ccc360ddd63e7ccde5398b60a4ee69a9435ee2d08e1daf13de45a6959618907'),
    ('BBF0', '20000121', 0xce5c3d28, 4, 'virnba', 'Virtua NBA (USA)', ''),
    ('BAQ0', '19990610', 0x9e883138, 4, 'vs2_2ko', 'Virtua Striker 2 Ver. 2000', '8b359d513533f7f3c14830da5bc18c5878805a7157932af3893ac8f62dc29749'),
    ('BAQ0', '19990610', 0x831af08a, 4, 'vs2_2k', 'Virtua Striker 2 Ver. 2000 (Rev C)', '75bf1ee4a58cb9e51dfb25ba504bf84978805a7157932af3893ac8f62dc29749'),
    ('', '', 0x00000000, 0, 'vstrik3', 'Virtua Striker 3 (GDS-0006)', ''),
    ('', '', 0x00000000, 0, 'vstrik3co', 'Virtua Striker 3 (World)', ''),
    ('', '', 0x00000000, 0, 'vstrik3c', 'Virtua Striker 3 (World, Rev B)', ''),
    ('BAY0', '19991101', 0x89781723, 4, 'vtennis', 'Virtua Tennis / Power Smash', ''),
    ('', '', 0x00000000, 0, 'vtennisg', 'Virtua Tennis / Power Smash (GDS-0011)', ''),
    ('BDS0', '20010901', 0xe949004c, 4, 'vtenis2c', 'Virtua Tennis 2 / Power Smash 2 (Rev A)', ''),
    ('', '', 0x00000000, 0, 'vtennis2', 'Virtua Tennis 2 / Power Smash 2 (Rev A) (GDS-0015A)', ''),
    ('BDD4', '20010801', 0xf82c00b5, 4, 'wrungp', 'Wave Runner GP', ''),
    ('BDD3', '20010801', 0xf7a4d5e6, 4, 'wrungpo', 'Wave Runner GP (USA, Rev A)', ''),
    ('', '', 0x00000000, 0, 'wldrider', 'Wild Riders', ''),
    ('', '', 0x00000000, 0, 'wccf310j', 'World Club Champion Football European Clubs 2004-2005 (Asia) (CDV-10013)', ''),
    ('', '', 0x00000000, 0, 'wccf331e', 'World Club Champion Football European Clubs 2004-2005 Ver.1.1 (Export) (CDV-10015)', ''),
    ('', '', 0x00000000, 0, 'wccf331j', 'World Club Champion Football European Clubs 2004-2005 Ver.1.1 (Japan) (CDV-10020)', ''),
    ('', '', 0x00000000, 0, 'wccf341j', 'World Club Champion Football European Clubs 2004-2005 Ver.1.2 (Japan) (CDV-10021)', ''),
    ('', '', 0x00000000, 0, 'wccf322e', 'World Club Champion Football European Clubs 2004-2005 Ver.3.22 (Export) (CDV-10015P)', ''),
    ('', '', 0x00000000, 0, 'wccf420e', 'World Club Champion Football European Clubs 2005-2006 (Export) (CDV-10027)', ''),
    ('', '', 0x00000000, 0, 'wccf400j', 'World Club Champion Football European Clubs 2005-2006 (Japan) (CDV-10025)', ''),
    ('', '', 0x00000000, 0, 'wccf1dup', 'World Club Champion Football Serie A 2001-2002 DIMM FIRM Ver.3.03 (CDP-10003)', ''),
    ('', '', 0x00000000, 0, 'wccf116', 'World Club Champion Football Serie A 2001-2002 Ver.2 (Japan) (CDP-10001C)', ''),
    ('', '', 0x00000000, 0, 'wccf2chk', 'World Club Champion Football Serie A 2002-2003 Drive Checker (CDV-10007)', ''),
    ('', '', 0x00000000, 0, 'wccf212e', 'World Club Champion Football Serie A 2002-2003 Ver.2.12 (Italy) (CDV-10002)', ''),
    ('', '', 0x00000000, 0, 'wccf234j', 'World Club Champion Football Serie A 2002-2003 Ver.2.34 (Japan) (CDV-10008)', ''),
    ('', '', 0x00000000, 0, 'wldkicksj', 'World Kicks (Japan, WK1 Ver.A)', ''),
    ('', '', 0x00000000, 0, 'wldkicksu', 'World Kicks (US, WK3 Ver.A)', ''),
    ('', '', 0x00000000, 0, 'wldkicks', 'World Kicks (World, WK2 Ver.A)', ''),
    ('', '', 0x00000000, 0, 'wldkickspj', 'World Kicks PCB (Japan, WKC1 Ver.A)', ''),
    ('', '', 0x00000000, 0, 'wldkickspw', 'World Kicks PCB (World, WKC2 Ver.A)', ''),
    ('BAS0', '19990712', 0x5784f970, 2, 'smlg99', 'World Series 99 / Super Major League 99', ''),
    ('', '', 0x00000000, 0, 'wsbbgd', 'World Series Baseball / Super Major League (GDS-0010)', ''),
    ('BCD0', '20000525', 0x60e5a6cd, 4, 'wwfroyal', 'WWF Royal Rumble', ''),
    ('BDC0', '20010401', 0xba42267c, 4, 'zerogu2', 'Zero Gunner 2', ''),
    ('BAD0', '19990214', 0x4daa11e9, 2, 'zombrvno', 'Zombie Revenge', '7db03d401526841b53f541acaf07bed5c0d063d7b46420669a80992426e29748'),
    ('BAD0', '19990214', 0xbf43a22d, 2, 'zombrvne', 'Zombie Revenge (Export)', '75ec9cc188cccba15da8eaa1f5ab8d5d763e7687df721c8f537c925d41ee121c'),
    ('BAD0', '19990214', 0xc067af92, 2, 'zombrvn', 'Zombie Revenge (Rev A)', '3cdac71ba230010a4d56bf81843747701b6aa4b350253316dfcdd1ae492b0303'),
    ('BCR0', '20000630', 0x00000000, 0, 'confmiss', 'Confidential Mission (GDS-0001)', ''),
    ('BCY0', '20010111', 0x00000000, 0, 'sfz3ugd', 'Street Fighter Zero 3 Upper (Japan) (GDL-0002)', ''),
    ('BDQ0', '20010502', 0x00000000, 0, 'cvsgd', 'Capcom Vs. SNK: Millennium Fight 2000 Pro (Japan) (GDL-0004)', ''),
    ('BDT0', '20010630', 0x00000000, 0, 'starseek', 'Doki Doki Idol Star Seeker (GDL-0005)', ''),
    ('BDU0', '20010930', 0x00000000, 0, 'gundmxgd', 'Mobile Suit Gundam: Federation Vs. Zeon DX (USA, Japan) (GDL-0006)', ''),
    ('BEB0', '20010919', 0x00000000, 0, 'keyboard', 'La Keyboard (GDS-0017)', ''),
    ('BEJ0', '20011220', 0x00000000, 0, 'ikaruga', 'Ikaruga (GDL-0010)', ''),
    ('BEU ', '20020411', 0x00000000, 0, 'moeru', 'Moeru Casinyo (Japan) (GDL-0013)', ''),
    ('BEX0', '20020620', 0x00000000, 0, 'chocomk', "Musapey's Choco Marker (Rev A) (GDL-0014A)", ''),
    ('BFP1', '20021028', 0x00000000, 0, 'quizqgd', 'Quiz Keitai Q mode (GDL-0017)', ''),
    ('BFR0', '20021023', 0x00000000, 0, 'azumanga', 'Azumanga Daioh Puzzle Bobble (GDL-0018)', ''),
    ('BGB0', '20030101', 0x00000000, 0, 'ggxxrlo', 'Guilty Gear XX #Reload (Japan) (GDL-0019)', ''),
    ('BGB0', '20030101', 0x00000000, 0, 'ggxxrl', 'Guilty Gear XX #Reload (Japan, Rev A) (GDL-0019A)', ''),
    ('BGC1', '20040423', 0x00000000, 0, 'tetkiwam', 'Tetris Kiwamemichi (Japan) (GDL-0020)', ''),
    ('BGE0', '20030410', 0x00000000, 0, 'shikgam2', 'Shikigami no Shiro II / The Castle of Shikigami II (GDL-0021)', ''),
    ('BHD ', '20031101', 0x00000000, 0, 'puyofev', 'Puyo Pop Fever (World) (GDS-0034)', ''),
    ('BKL0', '20050423', 0x00000000, 0, 'ss2005o', 'Super Shanghai 2005 (Japan) (GDL-0031)', ''),
    ('BKL0', '20050731', 0x00000000, 0, 'ss2005', 'Super Shanghai 2005 (Japan, Rev A) (GDL-0031A)', ''),
    ('BMP0', '19981208', 0x00000000, 0, 'senkosp', 'Senko no Ronde Special (Export, Japan) (GDL-0038)', ''),
    ('BMU0', '20061213', 0x00000000, 0, 'meltybo', 'Melty Blood Act Cadenza Version B (Japan) (GDL-0039)', ''),
    ('BNE0', '20070101', 0x00000000, 0, 'takoron', 'Noukone Puzzle Takoron (Japan) (GDL-0042)', ''),
    ('BQF0', '20080229', 0x00000000, 0, 'ausfache', 'Akatsuki Blitzkampf Ausf. Achse (Japan)', ''),
    ('BQS0', '20080531', 0x00000000, 0, 'mamonoro', 'Mamoru-kun wa Norowarete Shimatta! (Japan)', ''),
    ('XYZ0', '20030401', 0x00000000, 0, 'hotd2o', 'The House of the Dead 2', ''),
    ('XYZ0', '20030401', 0x00000000, 0, 'hotd2e', 'The House of the Dead 2 (Export)', ''),
    ('XYZ0', '20030401', 0x00000000, 0, 'hotd2', 'The House of the Dead 2 (USA)', ''),
]
NB_TITLES = [
    ('ROYALRUMBLE', 'wwfroyal'),
]
MAME_PARENT = {
    '18wheelro': '18wheelr',
    '18wheelrt': '18wheelr',
    '18wheels': '18wheelr',
    '18wheelu': '18wheelr',
    'alienfnta': 'alienfnt',
    'anpanman2a': 'anpanman2',
    'asndynmto': 'asndynmt',
    'capsnka': 'capsnk',
    'capsnkb': 'capsnk',
    'clubk2kp': 'clubk2k3',
    'clubk2kpa': 'clubk2k3',
    'clubkcyco': 'clubkcyc',
    'clubkpzbp': 'clubkpzb',
    'clubkrta': 'clubkrt',
    'clubkrtc': 'clubkrt',
    'clubkrto': 'clubkrt',
    'csmasho': 'csmash',
    'cvs2mf': 'cvs2',
    'deathcoxj': 'deathcox',
    'deathcoxo': 'deathcox',
    'doa2': 'doa2m',
    'doa2a': 'doa2m',
    'dragntra': 'dragntr',
    'drbyocwa': 'derbyocw',
    'drbyocwb': 'derbyocw',
    'drbyocwc': 'derbyocw',
    'drbyocwt': 'derbyocw',
    'dygolfp': 'dygolf',
    'f355p': 'f355',
    'f355twinp': 'f355twin',
    'ggxxrlo': 'ggxxrl',
    'gunsur2j': 'gunsur2',
    'hotd2e': 'hotd2',
    'hotd2o': 'hotd2',
    'hotd2p': 'hotd2',
    'inidv3ca': 'inidv3cy',
    'initdexpo': 'initdexp',
    'initdo': 'initd',
    'initdv2e': 'initdv2j',
    'initdv2ja': 'initdv2j',
    'initdv2jo': 'initdv2j',
    'initdv3jb': 'initdv3j',
    'kingrt66p': 'kingrt66',
    'lupinshoo': 'lupinsho',
    'mazanj': 'mazan',
    'mazanu': 'mazan',
    'mbaao': 'mbaa',
    'meltyblo': 'meltybld',
    'meltybo': 'meltyb',
    'mj1a': 'mj1',
    'mj1b': 'mj1',
    'mj1c': 'mj1',
    'mj1d': 'mj1',
    'mj1e': 'mj1',
    'mushi2eo': 'mushik2e',
    'mushik2k': 'mushik2e',
    'mushik4t': 'mushik4e',
    'mushikc': 'mushike',
    'mushikeo': 'mushike',
    'mushikep': 'mushike',
    'mushikk': 'mushike',
    'mvsc2u': 'mvsc2',
    'ninjaslta': 'ninjaslt',
    'ninjasltj': 'ninjaslt',
    'ninjasltu': 'ninjaslt',
    'pjustica': 'pjustic',
    'pokasuka': 'manicpnc',
    'pstone2b': 'pstone2',
    'puyofevj': 'puyofev',
    'puyofevp': 'puyofev',
    'radirgyo': 'radirgy',
    'ringouto': 'ringout',
    'sambaa': 'samba',
    'sambap': 'samba',
    'senkoo': 'senko',
    'shootplmp': 'shootplm',
    'shorsel': 'shorse',
    'shorsem': 'shorse',
    'shorsepb': 'shorsep',
    'shorsepl': 'shorsep',
    'shorsepm': 'shorsep',
    'shorseprl': 'shorsepr',
    'shorseprs': 'shorsepr',
    'shorseprvl': 'shorsepr',
    'shorseprvr': 'shorsepr',
    'shorseps': 'shorsep',
    'ss2005o': 'ss2005',
    'sstrkfgta': 'sstrkfgt',
    'totdo': 'totd',
    'trghearto': 'trgheart',
    'vathletep': 'vathlete',
    'vf4b': 'vf4',
    'vf4evoa': 'vf4evo',
    'vf4evob': 'vf4evo',
    'vf4o': 'vf4',
    'vf4tuneda': 'vf4tuned',
    'vf4tunedd': 'vf4tuned',
    'virnbao': 'virnba',
    'virnbap': 'virnba',
    'virnbapa': 'virnba',
    'vs2_2ko': 'vs2_2k',
    'vstrik3co': 'vstrik3c',
    'wccf331e': 'wccf322e',
    'wccf331j': 'wccf341j',
    'wldkicksj': 'wldkicks',
    'wldkickspj': 'wldkicks',
    'wldkickspw': 'wldkicks',
    'wldkicksu': 'wldkicks',
    'wrungpo': 'wrungp',
    'zombrvne': 'zombrvn',
    'zombrvno': 'zombrvn',
}
AW_NAMES = [
    ('ANIMALBASKET', 'Animal Basket', 'anmlbskt'),
    ('BASKETS', 'Animal Basket', 'anmlbskt'),
    ('ANIMALBASKET', 'Animal Basket (19 Jan 2005)', 'anmlbskta'),
    ('BLOCKPONGPONG', 'Block Pong-Pong', 'blokpong'),
    ('DEMOLISHFIST', 'Demolish Fist', 'demofist'),
    ('DIRTYPIGSKINFOOTBALL', 'Dirty Pigskin Football', 'dirtypig'),
    ('DOLPHINBLUE', 'Dolphin Blue', 'dolphin'),
    ('EXTREMEHUNTING', 'Extreme Hunting', 'xtrmhunt'),
    ('EXTREMEHUNTING2', 'Extreme Hunting 2', 'xtrmhnt2'),
    ('FASTERTHANSPEED', 'Faster Than Speed', 'ftspeed'),
    ('FISTOFTHENORTHSTAR', 'Fist Of The North Star', 'fotns'),
    ('HOKUTONOKEN', 'Fist Of The North Star', 'fotns'),
    ('GUILTYGEARISUKA', 'Guilty Gear Isuka', 'ggisuka'),
    ('GUILTYGEARX15', 'Guilty Gear X ver. 1.5', 'ggx15'),
    ('GUILTYGEARXVER15', 'Guilty Gear X ver. 1.5', 'ggx15'),
    ('KNIGHTSOFVALOURTHESEVENSPIRITS', 'Knights of Valour - The Seven Spirits', 'kov7sprt'),
    ('KNIGHTSOFVALORSEVENSPIRITS', 'Knights of Valour - The Seven Spirits', 'kov7sprt'),
    ('MAXIMUMSPEED', 'Maximum Speed', 'maxspeed'),
    ('METALSLUG6', 'Metal Slug 6', 'mslug6'),
    ('NEOGEOBATTLECOLISEUM', 'NeoGeo Battle Coliseum', 'ngbc'),
    ('NEOGEOBATTLECOLISEUM', 'NeoGeo Battle Coliseum (Japan)', 'ngbcj'),
    ('RANGERMISSION', 'Ranger Mission', 'rangrmsn'),
    ('NETSELECT', 'Salaryman Kintaro', 'salmankt'),
    ('SALARYMANKINTARO', 'Salaryman Kintaro', 'salmankt'),
    ('SAMURAISHODOWNVI', 'Samurai Shodown VI', 'samsptk'),
    ('SAMURAISPIRITS6', 'Samurai Shodown VI', 'samsptk'),
    ('BASSFISHINGSIMULATOR', 'Sega Bass Fishing Challenge', 'basschalo'),
    ('SEGABASSFISHINGCHALLENGE', 'Sega Bass Fishing Challenge', 'basschalo'),
    ('SEGABASSFISHINGCHALLENGEVERSIONA', 'Sega Bass Fishing Challenge Version A', 'basschal'),
    ('SEGACLAYCHALLENGE', 'Sega Clay Challenge', 'claychal'),
    ('SPORTSSHOOTING', 'Sports Shooting USA', 'sprtshot'),
    ('SPORTSSHOOTINGUSA', 'Sports Shooting USA', 'sprtshot'),
    ('SUSHIBAR', 'Sushi Bar', 'sushibar'),
    ('TORETORESUSHI', 'Sushi Bar', 'sushibar'),
    ('THEKINGOFFIGHTERSNEOWAVE', 'The King of Fighters NeoWave', 'kofnw'),
    ('THEKINGOFFIGHTERSNEOWAVE', 'The King of Fighters NeoWave (Japan)', 'kofnwj'),
    ('THEKINGOFFIGHTERSXI', 'The King of Fighters XI', 'kofxi'),
    ('THERUMBLEFISH', 'The Rumble Fish', 'rumblef'),
    ('THERUMBLEFISH', 'The Rumble Fish (prototype)', 'rumblefp'),
    ('THERUMBLEFISH2', 'The Rumble Fish 2', 'rumblef2'),
    ('THERUMBLEFISH2', 'The Rumble Fish 2 (prototype)', 'rumblf2p'),
    ('VICTORYFURLONG', 'Victory Furlong', 'vfurlong'),
    ('WAIWAIDRIVE', 'WaiWai Drive', 'waidrive'),
]


IGNORE_EXT = {'.txt', '.nfo', '.jpg', '.jpeg', '.png', '.gif', '.url', '.md', '.htm', '.html', '.pdf', '.log', '.ini',
              '.sfv', '.md5', '.sha1', '.db', '.xml', '.dat_info'}
DISC_EXT = {'.gdi', '.chd', '.cdi', '.cue', '.iso', '.raw', '.gcm'}
STATUS_TEXT = {'works': 'tested: runs', 'problem': 'tested: known problem', 'untested': 'not tested yet'}
SYSTEM = {'nb': 'Naomi', 'aw': 'Atomiswave', 'port': 'Port'}      # the end of an .mra's name
PREFIX = {'nb': 'nbnm', 'aw': 'nbaw', 'port': 'nbpt'}             # the start of its set name and zip's
OTHER = 'other'                     # another machine's game: left where it is
HEAD = 0x10100                      # an image's start read: its header (and an Atomiswave conversion's at FF00)
PLACEHOLDER = re.compile(r'(SAMPLE GAME( .*)?|AWNAOMI|NAOMI|GAME)$', re.I)     # header titles that are no game's name
REGION_WORD = r'(?:IN\s+)?(?:USA|EXPORT|JAPAN|KOREA|ASIA|EUROPE|AUSTRALIA)(?:\s+VERSION)?'
ARCHIVE_EXT = {'.zip', '.7z', '.rar', '.gz', '.xz', '.bz2', '.tar', '.tgz'}
LOCKED = 'password'


# ------------------------------------------------------------------------------------------------------- settings
def settings(script):
    cfg = {'SOURCE': '/media/fat/games/NAOMI/netboot', 'ROMS': '/media/fat/games/mame', 'MRA_DIR': '',
           'ARCADE': '/media/fat/_Arcade', 'DELETE_ORIGINALS': '1', 'TARGET': 'DV1', 'RBF': '', 'PASSWORDS': []}
    ini = os.path.splitext(script)[0] + '.ini'
    if os.path.exists(ini):
        for line in open(ini, encoding='utf-8', errors='replace'):
            line = line.rstrip('\r\n')
            s = line.strip()
            if not s or s[0] in '#;[' or '=' not in s:
                continue
            k, v = s.split('=', 1)
            k = k.strip().upper()
            if k == 'PASSWORD':
                v = line.split('=', 1)[1]          # a password as written (spaces and quotes are part of it)
                if v and v not in cfg['PASSWORDS']:
                    cfg['PASSWORDS'].append(v)
            elif k in cfg:
                cfg[k] = v.strip().strip('"')
    for k in ('SOURCE', 'ROMS', 'MRA_DIR', 'ARCADE', 'DELETE_ORIGINALS', 'TARGET', 'RBF'):   # NNC_SOURCE=..., for tests
        if 'NNC_' + k in os.environ:
            cfg[k] = os.environ['NNC_' + k]
    return cfg


def say(*a):
    print(*a, flush=True)


# --------------------------------------------------------------------------------------------- the image's header
def clean_title(b):
    """a header's title as a name: plain ASCII, without "IN USA ----", "USA VERSION", "/USA", "(JAPAN)"; '' for a
    placeholder ("SAMPLE GAME IN EXPORT", the Atomiswave loader's "AWNAOMI")"""
    b = b.rstrip(b' \0\xff')
    if not b or not all(32 <= c < 127 for c in b):
        return ''
    t = re.sub(r'\s+', ' ', b.decode('ascii').replace('_', ' ')).strip(' -')
    if PLACEHOLDER.match(t):
        return ''
    for _ in range(2):
        t = re.sub(r'(?:\s+|\s*/\s*)(?:%s|\(%s\))$' % (REGION_WORD, REGION_WORD), '', t, flags=re.I).strip(' -')
    return '' if PLACEHOLDER.match(t) else t


def title_of(h):
    """the header's title: USA, Export, Japan, Korea, Australia, the first that is a name; an Atomiswave
    conversion's (the AWNAOMI loader's) from the Atomiswave header inside it"""
    for k in (1, 2, 0, 3, 4):
        t = clean_title(h[0x30 + 32 * k:0x50 + 32 * k])
        if t:
            return t
    k = h.find(b'SYSTEM_X_APP')
    while 0 <= k and k + 0x50 <= len(h):
        t = h[k + 0x30:k + 0x50]
        if all(32 <= c < 127 or c == 0 for c in t):     # the header (the loader's code has the name in it too)
            return clean_title(t)
        k = h.find(b'SYSTEM_X_APP', k + 1)
    return ''


def stem_of(path):
    """a file's name without its archive and image extensions (Foo_v3.bin.rar, foo.part1.rar, foo.7z.001: Foo_v3, foo)"""
    b = os.path.basename(path)
    while True:
        n = re.sub(r'(\.part\d+)?\.(rar|zip|7z|gz|xz|bz2|tar|tgz|bin|dat|\d{3})$', '', b, flags=re.I)
        if n == b or not n:
            return b
        b = n


def name_from_stem(st):
    """a downloaded file's name as a game's: GuiltyGearXXAccentCore_v6 -> Guilty Gear XX Accent Core v6"""
    if not st:
        return ''
    t = re.sub(r'^gd-?rom[ _-]*', '', st, flags=re.I).replace('_', ' ')
    t = re.sub(r'(?<=[a-z])(?=[A-Z])|(?<=[a-z]{2})(?=\d)|(?<=[A-Z])(?=[A-Z][a-z])', ' ', t)
    return re.sub(r'\s+', ' ', t).strip(' -')


def other_machine(h):
    if h[:4] == b'FATX':
        return 'a Chihiro game: not for the NAOMI core'
    if h[0x1C:0x20] == b'\xc2\x33\x9f\x3d':
        return 'a Triforce game: not for the NAOMI core'
    return None


def recognised(h):
    return h[:5].upper() == b'NAOMI' or h[:12] == b'SYSTEM_X_APP' or other_machine(h) is not None


def disc_reason(name):
    low = os.path.basename(name.lower())
    if os.path.splitext(low)[1] in DISC_EXT or re.match(r'track\d+\.(bin|raw)$', low):
        return 'a GD-ROM disc image: the core needs the game\'s netboot image (a .bin), not the disc'
    return None


def classify(h, n, fname):
    """(None, reason) when the image can't be used, (OTHER, reason) for another machine's game, else (kind, info)"""
    if other_machine(h):
        return OTHER, other_machine(h)
    if len(h) < 0x430 or n < 1 << 20:
        if h[:5].upper() == b'NAOMI':
            return None, 'cut short: %d bytes, too small for a game (the download may be incomplete)' % n
        return None, 'not a NAOMI netboot image (too small for a game)'
    head = h[:16].upper().replace(b' ', b'')
    if head.startswith(b'NAOMI2'):
        return None, 'a NAOMI 2 game: the core runs NAOMI games only'
    if h[:12] == b'SYSTEM_X_APP':
        return None, 'an Atomiswave game in its own format: use the Atomiswave core'
    if h[:5] != b'NAOMI':
        return None, disc_reason(fname) or 'not a NAOMI netboot image (no NAOMI header at its start)'
    if n > MAX_SIZE:
        return None, '%d MB: more than the core\'s %d MB for a game' % (n >> 20, MAX_SIZE >> 20)
    # the boot code the BIOS copies (offset, address, length), to the end marker: some, all within the image
    entry = struct.unpack('<I', h[0x420:0x424])[0]
    first = struct.unpack('<3I', h[0x360:0x36c])
    if entry == 0 or first[0] == 0xFFFFFFFF or first[2] == 0:
        return None, 'not a NAOMI netboot image (no boot code in its header)'
    for k in range(8):
        off, addr, ln = struct.unpack('<3I', h[0x360 + 12 * k:0x36c + 12 * k])
        if off == 0xFFFFFFFF:
            break
        if (off & 0x7FFFFFFF) + ln > n:
            return None, ('cut short: its boot code at %X-%X is past its end (%d bytes); the download may be '
                          'incomplete' % (off, off + ln, n))
    kind = 'aw' if entry == 0x0D000500 else 'nb'      # (the AWNAOMI loader's entry; game ID AWnn or ABC0)
    return kind, dict(title=title_of(h), regions=h[0x428])


# ------------------------------------------------------------------------- the Atomiswave loader's bank, patched
# An Atomiswave conversion starts in its own loader (the first 64 KB, at 0x0D000000, entry 0x0D000500). One family of
# them (DarkSoft's and ArcadeModBios's "AWNAOMI" images, game ID ABC0) looks up a cartridge bank (the 128 MB of a
# multi-game cartridge) each time it starts, from the BIOS's DIP switch byte where another BIOS kept it,
# 0x0C29622A: the rev H BIOS the .mras load doesn't keep it there, the bank comes out wrong, every read of the game's
# ROM lands 128 MB off and the game stops on a black screen after the NAOMI logo (tested on MiSTer, 2026-12-07). The
# fixed images (game ID AWnn) look it up only for a multi-game image. The patch: return (rts; nop) once the loader
# has stored bank 0's base (0xA0000000 at 0x0D000FF0), as for a single game. Only for that loader reading that byte,
# in an image that is no multi-game one (its header's 13F byte 1 or 2).
AW_BANK = re.compile(rb'\x42\x25(.)\xd0\x00\x60\x0f\xca', re.S)   # mov.l r4,@r5; mov.l @(d,PC),r0; mov.b @r0,r0; xor #15,r0
AW_BANK_BYTE = 0x0C29622A
AW_PATCH = b'\x0b\x00\x09\x00'                                    # rts; nop


def aw_bank_patch(h):
    """the offset of the 4 bytes to patch in an image whose loader looks its bank up at 0x0C29622A, else None"""
    if len(h) < 0x800 or h[0x13F] in (1, 2) or struct.unpack('<I', h[0x420:0x424])[0] != 0x0D000500:
        return None
    if struct.unpack('<2I', h[0x360:0x368]) != (0, 0x0D000000):    # the loader: the image's start at 0x0D000000
        return None
    m = AW_BANK.search(h, 0x500, 0x800)
    if not m:
        return None
    p = m.start() + 2
    lit = (p & ~3) + 4 + m.group(1)[0] * 4                          # the mov.l's literal (PC-relative)
    if lit + 4 > len(h) or struct.unpack('<I', h[lit:lit + 4])[0] != AW_BANK_BYTE:
        return None
    return p


def crc_patched(crc, size, off, old, new):
    """the CRC of an image of size bytes and CRC crc with the bytes old at off made new: CRC-32 is affine, so the
    change's CRC alone (the image itself isn't read again)"""
    z = bytes(1 << 22)
    def zeros(c, n):
        while n:
            k = min(n, len(z))
            c, n = zlib.crc32(z[:k] if k < len(z) else z, c), n - k
        return c
    delta = bytes(a ^ b for a, b in zip(old, new))
    d = zeros(zlib.crc32(delta, zeros(0, off)), size - off - len(delta))
    return (crc ^ d ^ zeros(0, size)) & 0xffffffff


class Patched:
    """a file (an opener's context manager) read with data in place of its bytes at off"""
    def __init__(self, cm, off, data):
        self.cm, self.off, self.data, self.pos = cm, off, data, 0

    def __enter__(self):
        self.f = self.cm.__enter__()
        return self

    def __exit__(self, et, ev, tb):
        return self.cm.__exit__(et, ev, tb)

    def read(self, n=-1):
        b = self.f.read(n)
        lo, hi = max(self.off, self.pos), min(self.off + len(self.data), self.pos + len(b))
        if lo < hi:
            b = bytearray(b)
            b[lo - self.pos:hi - self.pos] = self.data[lo - self.off:hi - self.off]
            b = bytes(b)
        self.pos += len(b)
        return b


# ---------------------------------------------------------------------------------------------- the MIE's EEPROM
def eeprom_crc(buf):
    n = 0xdebdeb00
    for b in buf:
        n = (n & 0xffffff00) + b
        for _ in range(8):
            n = ((n << 1) + 0x10210000 if n & 0x80000000 else n << 1) & 0xffffffff
    for _ in range(8):
        n = ((n << 1) + 0x10210000 if n & 0x80000000 else n << 1) & 0xffffffff
    return n >> 16


def mie_eeprom(h, bios):
    """blank (the BIOS makes its defaults: a 2-player cabinet, horizontal) unless the game wants something else: a
    1-player-only or vertical-only game gets the BIOS's settings record made from its header, as Flycast makes it"""
    e = bytearray(b'\xff' * 0x80)
    players, orient = h[0x429], h[0x42B]
    if not ((players and not players & 2) or (orient & 3) == 2):
        return bytes(e)
    cf = h[0x1E0 + 16 * REGION_INDEX[bios]:0x1F0 + 16 * REGION_INDEX[bios]]
    rec = bytearray(16)
    rec[1:5] = h[0x134:0x138]
    rec[5] = 9
    cab = players
    rec[6] = 0x10 if (cab == 0 or cab & 2) else 0x00 if cab & 1 else 0x20 if cab & 4 else 0x30
    if cf[0] == 1:
        rec[0] = (cf[1] & 1) | 0x10
        rec[6] |= 1 if cf[2] == 1 else 0
        rec[7] = (cf[3] - 1) & 0xff
        rec[8], rec[9], rec[10], rec[11] = max(cf[6], 1), max(cf[4], 1), max(cf[5], 1), cf[7]
        for i in range(4):
            rec[12 + i] = cf[8 + 2 * i] | (cf[9 + 2 * i] << 4)
    else:
        rec[0] = 0x11 if orient & 2 else 0x10
        rec[7:12] = bytes([0, 1, 1, 1, 0])
        rec[12:16] = b'\x11' * 4
    crc = struct.pack('<H', eeprom_crc(rec))
    e[0:18] = crc + rec
    e[18:36] = crc + rec
    return bytes(e)


# ------------------------------------------------------------------------------------------------------- the .mra
def hexbytes(b):
    return ' '.join('%02X' % x for x in b)


def buttons_line(spec):
    """the .mra's <buttons> line from "names/pad places": the game's buttons, then Start, Coin, Test and Service; count:
    the buttons it uses (not "-"). A name may hold a "/" (Snap/Pass Red/Tackle): the pad places follow the last one"""
    nm, _, pad = spec.rpartition('/')
    names, pad = nm.split(','), pad.split(',')
    assert len(names) == len(pad) <= 6, spec
    shown = names + ['-'] * (6 - len(names)) + ['Start', 'Coin', 'Test', 'Service']
    default = pad + ['-'] * (6 - len(pad)) + ['Start', 'Select', '-', '-']
    return '<buttons names="%s" default="%s" count="%d"/>' % (escape(','.join(shown), {'"': '&quot;'}),
                                                              ','.join(default), len([n for n in names if n != '-']))


# Games that run slower with the elastic vblank (the core's OSD Elastic vblank, Auto): they draw a picture every two
# vblanks, and holding the interrupt for the scene stretches them (the Atomiswave core's board counts, 2026-12-16: Metal
# Slug 6 40.5 / 21-27, Dirty Pigskin Football 34.4 / 28.0 game frames a second without / with it; NeoGeo Battle
# Coliseum's intro stutters with it there, the owner's test of 2026-12-18). Gun Survivor 2 (2026-12-21, the MMS2 at
# 115.7 MHz, its attract): with it the game gets about 24 vblank interrupts a second, not 60, and its frames come 12 a
# second; without it 27-30 of its 30. The rest of the share's games measured the same way, both settings (work/
# elastic_all.sh, 2026-12-21; a game whose own counter or attract runs faster without it): Alien Front (its frames
# 47.4 / 56.7 a second with / without, the attract about 20 s ahead in 2 min without), Cleopatra Fortune Plus (54.9 /
# 59.0), Death Crimson OX (43.9 / 47.2, the attract 10-20 s ahead) and Kurukuru Chameleon (40.0 / 59.5: held, it
# draws two pictures in three fields), Radirgy Noa (35.1 / 48.7, its play demo over about 30 s sooner), Super Shanghai
# 2005 (38.4 / 52.7, the slowest 10 s 12 / 30; its play demo over in about half the time) and the Atomiswave
# conversion Sega Bass Fishing Challenge (35.0 / 59.9). Psyvariar 2 (2026-12-22, fd14, out of _preliminary that day):
# its frame counter 33-52 / 59 a second, its attract loop (title, play demo, ranking, intro) about 100 s without it,
# over 120 s with it. By the name's start, so that every hack of a game is in.
NO_ELASTIC = ('Metal Slug 6', 'Dirty Pigskin Football', 'NeoGeo Battle Coliseum', 'Gun Survivor 2', 'Alien Front',
              'Cleopatra Fortune Plus', 'Death Crimson OX', 'Kurukuru Chameleon', 'Radirgy Noa',
              'Super Shanghai 2005', 'Sega Bass Fishing Challenge', 'Psyvariar 2')


def mra_text(g):
    """g: setname, name, bios, status, note, buttons, zip, member, crc, size, header, rbf"""
    h, n, crc = g['header'], g['size'], g['crc']
    size = (n + 0xFFFFF) & ~0xFFFFF
    # flags bit 0: a netboot image, so the DIMM board, which has no M2 4 MB mode (the Ikaruga port needs that); bit 1:
    # the elastic vblank off in the OSD's Auto (NO_ELASTIC); bits 4:2: the OSD's Audio level in Auto (0 the core's
    # default, 1 0 dB, 2 -6 dB, 3 -12 dB, 4 -18 dB): the Atomiswave conversions at the Atomiswave core's level, 18 dB
    # lower. Older cores ignore the bits they do not know.
    flags = 1 | (2 if g.get('base', g['name']).startswith(NO_ELASTIC) else 0)
    flags |= (4 << 2) if g['setname'].startswith(PREFIX['aw']) else 0
    page = struct.pack('<4I', 0x314F414E, flags, size, 0) + g['setname'].encode()[:16].ljust(16, b'\0')
    page += bytes(0x100 - len(page))
    bn, bc = BIOSES[g['bios']]
    xn, xc = MAIN_X76F100
    L = ['<misterromdescription>',
         '  <name>%s</name>' % escape(g['name']),
         '  <setname>%s</setname>' % g['setname'],
         '  <rbf>%s</rbf>' % g['rbf'],
         '  <mameversion>0289</mameversion>']
    L.append('  ' + buttons_line(g['buttons'] or GENERIC_BUTTONS))
    note = STATUS_TEXT[g['status']] + (': ' + g['note'] if g['note'] else '')
    c1 = 'made by %s.sh %s: the netboot image %s (%d bytes, CRC %08x) in games/mame/%s;' % (
        MARK, VERSION, escape(g['member']), n, crc, escape(g['zip']))
    c2 = '%s; loaded as a cartridge without a key, in 32 MB slices; naomi.zip for the BIOS' % escape(note)
    L += ['  <!-- %s' % c1.replace('--', '- -'), '       %s -->' % c2.replace('--', '- -'),
          '  <rom index="2" zip="naomi.zip" md5="none" address="0x%08X">' % BIOS_AT,
          '    <part name="%s" crc="%08x"/>' % (bn, bc),
          '  </rom>']
    for off in range(0, size, SLICE):
        L.append('  <rom index="2" zip="%s" md5="none" address="0x%08X">' % (escape(g['zip']), CART + off))
        ln = min(SLICE, n - off)
        if ln > 0:
            L.append('    <part name="%s" crc="%08x" offset="0x%X" length="0x%X"/>' % (escape(g['member']), crc, off, ln))
        fill = min(SLICE, size - off) - max(ln, 0)
        if fill > 0:            # the image's end to the next MB: 0xFF, as a cartridge's empty space
            L.append('    <part repeat="0x%X">FF</part>' % fill)
        if off == 0 and h[0x42C]:
            L.append('    <!-- the header asks for the ROM board\'s serial chip, which the core leaves out: '
                     'the check is patched out -->')
            L.append('    <patch offset="0x42C">00</patch>')
        L.append('  </rom>')
    L += ['  <nvram index="4" size="32768"/>',
          '  <rom index="1" zip="naomi.zip" md5="none" address="0x%08X">' % BASE,
          '    <part>%s</part>' % hexbytes(page),
          '    <part>%s</part>' % hexbytes(mie_eeprom(h, g['bios'])),
          '    <part>%s</part>' % hexbytes(bytes(0x80)),
          '    <part name="%s" crc="%08x"/>' % (xn, xc),
          '    <part>%s</part>' % hexbytes(bytes(0x100 - 0x84)),
          '    <part>%s</part>' % hexbytes(ROM_ID_DEFAULT),
          '  </rom>', '</misterromdescription>', '']
    return '\n'.join(L)


def safe_file_name(s):
    s = re.sub(r'[<>:"/\\|?*\x00-\x1f]', '', s).strip().rstrip('.')
    return s or 'netboot'


def slug(s):
    """a zip's short name from a game's: "Ikaruga (GDL-0010)" -> ikaruga, "Metal Slug 6 [debug]" -> metalslug6"""
    return re.sub(r'[^a-z0-9]', '', re.split(r' [(\[]', s)[0].lower())[:12] or 'game'


# ---------------------------------------------------------------------------------- MAME's name for an image's game
def build_of(h):
    """the image's build: its header's game ID (a zero byte as a space) and date, "BEJ0/20011220\""""
    gid = h[0x134:0x138].decode('latin1').replace('\0', ' ')
    return '%s/%04d%02d%02d' % (gid, h[0x130] | h[0x131] << 8, h[0x132], h[0x133])


def norm(s):
    return re.sub(r'[^A-Z0-9]', '', s.upper().replace('&', 'AND'))


def name_keys(desc):
    """a description's name, to compare with a header's title: before its first " (", and before its subtitle"""
    a = desc.split(' (')[0]
    return {norm(a), norm(re.split(r': | - | / ', a)[0])}


def common_name(descs):
    """what the descriptions of several revisions share: (18 Wheeler: American Pro Trucker)"""
    w = [d.split(' ') for d in descs]
    n = 0
    while all(len(x) > n and x[n] == w[0][n] for x in w):
        n += 1
    t = ' '.join(w[0][:n])
    if t.count('(') > t.count(')'):
        t = t[:t.rindex('(')]
    return t.rstrip(' :,-/')


def mame_name(h, kind, title, prefix=None):
    """(MAME's description of the image's game, its set name, a port?); ('', '', False) if none. An Atomiswave
    game's by the title in its Atomiswave header; else the cartridge or GD-ROM game with the header's ID and date, or
    with its title; several (revisions): the one whose first ROM's CRC is the image's (prefix(MB): the CRC of the
    image's first MB), else what their names share and the parent's set name. A first ROM with a few bytes patched (a
    community fix): the revision most of whose eighths are the image's. The game ID ABC0 (the SDK's placeholder) with a
    MAME game's title: that game's build of the same date (an arcade image given the placeholder: Power Stone, WWF
    Royal Rumble), and when the game's known builds have other dates, a port (Ikaruga's Dreamcast version, 2002-09-05:
    the arcade's BEJ0 is 2001-12-20): the game's name without the arcade's codes, no set"""
    t = norm(title)
    if kind == 'aw':
        hits = sorted({(n, st) for k, n, st in AW_NAMES if t and k == t})
        return (hits[0][0], hits[0][1], False) if hits else ('', '', False)
    gid, date = build_of(h).split('/')
    rows = [r for r in MAME_ROWS if r[0] == gid and r[1] == date] if gid.strip(' \0\xff') and gid != 'ABC0' else []
    if not rows and t:
        rows = [r for r in MAME_ROWS if t in name_keys(r[5]) or (t, r[4]) in NB_TITLES]
        dated = [r for r in rows if r[1]]
        if gid == 'ABC0' and dated:
            if not any(r[1] == date for r in dated):
                return common_name([r[5] for r in rows]).split(' (')[0], '', True
            rows = [r for r in dated if r[1] == date]
    rows = list({r[4]: r for r in rows}.values())
    if len(rows) > 1 and prefix:
        got = {mb: prefix(mb) for mb in {r[3] for r in rows if r[3]}}
        hit = [r for r in rows if r[3] and got[r[3]][0] == r[2]]
        if len(hit) != 1:
            score = {r[4]: sum(got[r[3]][1][i:i + 8] == r[6][i:i + 8] for i in range(0, 64, 8)) for r in rows if r[6]}
            best = max(score.values(), default=0)
            hit = [r for r in rows if score.get(r[4]) == best] if best >= 4 else []
        if len(hit) == 1:
            return hit[0][5], hit[0][4], False
    if len(rows) > 1:
        parents = sorted({MAME_PARENT.get(r[4], r[4]) for r in rows}, key=lambda st: (len(st), st))
        return common_name([r[5] for r in rows]), parents[0], False
    return (rows[0][5], rows[0][4], False) if rows else ('', '', False)


def mame_file_name(desc):
    """a MAME description as a file name: "Giant Gram: All Japan Pro Wrestling 2 (Japan)" gives Giant Gram - All Japan
    Pro Wrestling 2 (Japan)"""
    return re.sub(r'\s*[:/]\s*', ' - ', desc).replace('  ', ' ')


# a name (as an .mra's, without its version in [ ]) -> MAME's set name, the Atomiswave core's for an Atomiswave game
NAME_SET = {mame_file_name(r[5]): r[4] for r in MAME_ROWS}
NAME_SET.update({n: st for k, n, st in AW_NAMES})


def prefix_crcs(opener):
    """prefix(MB): the CRC of the image's first MB, and the CRCs of their eighths in hex (read once each size)"""
    done = {}
    def prefix(mb):
        if mb not in done:
            with opener() as f:
                b = f.read(mb << 20)
            c = len(b) // 8
            done[mb] = (zlib.crc32(b) & 0xffffffff,
                        ''.join('%08x' % (zlib.crc32(b[i * c:(i + 1) * c]) & 0xffffffff) for i in range(8)))
        return done[mb]
    return prefix


def games_for(crc, kind, info, h, src=None, prefix=None, unpatched=None):
    """the .mras an image gets: the table's (by its CRC, or by its build), or one made from its header with MAME's
    name (not tested). src: the name of the file the image first came in (a name when there is none, and for a
    clash); prefix: prefix_crcs, to tell revisions with one header apart; unpatched: the CRC of a patched image as it
    came (the table's key; the names have the patched one's)"""
    mame, mset, port = mame_name(h, kind, info['title'], prefix)
    games = KNOWN.get(unpatched if unpatched is not None else crc) or KNOWN.get(build_of(h))
    if games:
        games = [dict(g) for g in games]
    else:
        title = mame_file_name(mame) if mame else info['title'] or name_from_stem(src) or 'netboot'
        r = info['regions']
        bios = 'usa' if r & 2 else 'export' if r & 4 else 'japan' if r & 1 else 'usa'
        games = [dict(name=title, bios=bios, kind='port' if port else kind, status='untested', note='', buttons='')]
    # the set name (the first one's is the zip's): nbnm_ (a NAOMI game), nbaw_ (an Atomiswave conversion) or nbpt_ (a
    # port), MAME's set name (a game MAME doesn't have, and a port: its name's first 12 letters and digits), the CRC
    for k, g in enumerate(games):
        st = '' if g['kind'] == 'port' else NAME_SET.get(re.split(r' \[', g['name'])[0]) or (mset if k == 0 else '')
        g['setname'] = '%s_%s_%08x' % (PREFIX[g['kind']], st or slug(g['name']), crc)
        g['buttons'] = g['buttons'] or SET_BUTTONS.get(st or slug(g['name']), '')
        if g['setname'] in [x['setname'] for x in games[:k]]:
            g['setname'] += '_%d' % (k + 1)
        g['base'], g['src'] = g['name'], src
        g['name'] += ' (%s)' % SYSTEM[g['kind']]
        if h[0x42C] and not g['note']:
            g['note'] = 'its serial chip check is patched out'
        if unpatched is not None:
            g['note'] = '; '.join(x for x in (g['note'], "its loader's cartridge bank lookup is patched out") if x)
    return games


# --------------------------------------------------------------------------------------------- finding the folders
# the cores the .mras can be for: the core's name in an .mra (its .rbf's name to the date) and the folder its .mras go in
# under _Arcade (an HDMI build will be its own core, with its own folder: _Naomi/_HDMI)
# (and the names it had before, whose .mras are found too: a folder of those gets that name, as the core it has is
# still named so)
TARGETS = {
    'DV1': ('NaomiDV1', os.path.join('_Naomi', '_DV1'), ['Naomi']),
}


def mra_counts(top, names):
    """{folder: {core name: .mras}} for the .mras under top naming one of the cores in names, each counted for the folder
    that holds them (our own subfolders, and an old one put aside, "...OLD", for the folder they are in)"""
    ours = {'_netboot', '_preliminary', '_atomiswave', '_alternatives'}
    tags = [(('<rbf>%s</rbf>' % n).lower().encode(), n) for n in names]
    count = {}
    if not os.path.isdir(top):
        return count
    for d, dirs, files in os.walk(top):
        dirs[:] = [x for x in dirs if not x.startswith('.') and x.lower() not in ('cores', '_organized')]
        for f in files:
            if not f.lower().endswith('.mra'):
                continue
            try:
                with open(os.path.join(d, f), 'rb') as fh:
                    head = fh.read(4096).lower()
            except OSError:
                continue
            for tag, n in tags:
                if tag in head:
                    home = d
                    while home != top and (os.path.basename(home).lower() in ours or
                                           os.path.basename(home).lower().endswith('old')):
                        home = os.path.dirname(home)
                    count.setdefault(home, {})
                    count[home][n] = count[home].get(n, 0) + 1
                    break
    return count


def find_mra_dir(cfg):
    """the .mra folder, why, and the core's name for its .mras: RBF if set, else the name most of the folder's .mras
    have (the target's, or the one it had before), else the target's"""
    rbf, sub, before = TARGETS[cfg['TARGET']]
    names = [cfg['RBF']] if cfg['RBF'] else [rbf] + before

    def name_in(c):
        return max(names, key=lambda n: (c.get(n, 0), n == names[0])) if c else names[0]

    if cfg['MRA_DIR']:
        c = {}
        for v in mra_counts(cfg['MRA_DIR'], names).values():
            for n, k in v.items():
                c[n] = c.get(n, 0) + k
        return cfg['MRA_DIR'], 'set in the settings', name_in(c)
    count = mra_counts(cfg['ARCADE'], names)
    if count:
        best = max(count, key=lambda k: (sum(count[k].values()), -len(k)))
        n = name_in(count[best])
        return best, 'the folder with the most NAOMI .mra files (%d)' % sum(count[best].values()), n
    return os.path.join(cfg['ARCADE'], sub), 'no NAOMI .mra files found: the default', names[0]


NETBOOT = '_netboot'
OUR_FOLDERS = {'_netboot', '_atomiswave'}      # (lower case) _Atomiswave: the first versions'


def mra_folder(mra_dir, status):
    top = os.path.join(mra_dir, NETBOOT)
    return top if status == 'works' else os.path.join(top, '_preliminary')


def canonical_folders(mra_dir):
    """_Netboot (as the first netboot .mras were given out) renamed _netboot, in two steps: the card ignores case"""
    if not os.path.isdir(mra_dir):
        return
    for e in os.listdir(mra_dir):
        if e.lower() == NETBOOT and e != NETBOOT and os.path.isdir(os.path.join(mra_dir, e)):
            tmp = os.path.join(mra_dir, NETBOOT + '.renaming')
            os.rename(os.path.join(mra_dir, e), tmp)
            os.rename(tmp, os.path.join(mra_dir, NETBOOT))
            say('renamed %s to %s' % (e, NETBOOT))


def old_folders_tidied(mra_dir):
    """the folders the .mras were in before (_Atomiswave, _netboot/_preliminary...) removed once empty"""
    if not os.path.isdir(mra_dir):
        return
    for e in os.listdir(mra_dir):
        if e.lower() not in OUR_FOLDERS:
            continue
        for d, dirs, files in os.walk(os.path.join(mra_dir, e), topdown=False):
            if not os.listdir(d) and not (d == os.path.join(mra_dir, e) and e == NETBOOT):
                os.rmdir(d)
                say('removed the empty folder %s' % os.path.relpath(d, mra_dir))


def mra_setname(path):
    """the set name in an .mra ('' if it has none), or None: no such file (or not readable)"""
    try:
        with open(path, 'rb') as f:
            m = re.search(rb'<setname>([^<]*)</setname>', f.read(8192))
    except OSError:
        return None
    return m.group(1).decode('utf-8', 'replace') if m else ''


def same_file(a, b):
    """a and b one file: the names in other letters are one on the card and the share (whose server said two files
    to os.path.samefile: the .mra just written was then deleted as the old one)"""
    if a.lower() == b.lower():
        return True
    try:
        return os.path.samefile(a, b)
    except OSError:
        return False


def with_tag(name, tag):
    """name with [tag] at its end (once: a table name may end with the image's file name already)"""
    return name if name.lower().endswith(' [%s]' % tag.lower()) else '%s [%s]' % (name, tag)


def our_mras(mra_dir):
    """set name -> paths of the .mras this script (or tools/naomi_rom/mknetboot.py) made, in _netboot (or the
    _Atomiswave of the first versions)"""
    idx = {}
    if not os.path.isdir(mra_dir):
        return idx
    for sub in [e for e in os.listdir(mra_dir) if e.lower() in OUR_FOLDERS]:
        for d, dirs, files in os.walk(os.path.join(mra_dir, sub)):
            for f in files:
                if not f.lower().endswith('.mra'):
                    continue
                p = os.path.join(d, f)
                try:
                    t = open(p, 'rb').read(8192).decode('utf-8', 'replace')
                except OSError:
                    continue
                m = re.search(r'<setname>([^<]*)</setname>', t)
                if m and (MARK in t or 'mknetboot.py' in t):
                    idx.setdefault(m.group(1), []).append(p)
    return idx


# ---------------------------------------------------------------------------------------------- reading the images
def which(*names):
    for c in names:
        p = (c if os.path.exists(c) else None) if c.startswith('/') else shutil.which(c)
        if p:
            return p
    return None


SEVEN = which('7z', '7za', '/media/fat/linux/7za', '7zr')     # a full 7z reads .rar too; MiSTer has 7za
UNRAR = which('unrar')


def tool(cmd):
    return subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          universal_newlines=True, errors='replace')


class Pipe:
    """a member read from an archive tool's output; the tool's exit code (its CRC check, a wrong password) checked
    when everything was read"""
    def __init__(self, cmd):
        self.p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.eof = False

    def read(self, n=-1):
        b = self.p.stdout.read(n)
        if not b or n < 0:
            self.eof = True
        return b

    def __enter__(self):
        return self

    def __exit__(self, et, ev, tb):
        if self.eof and et is None:
            self.p.stdout.close()
            if self.p.wait():
                raise IOError('the archive tool found an error (a damaged archive, or a wrong password)')
        else:
            self.p.kill()
            self.p.stdout.close()
            self.p.wait()
        return False


class Image:
    """one image: in a plain file or an archive; crc when the archive's list gives it; extract: to a file of its own
    first (7z, rar)"""
    def __init__(self, label, size, opener, crc=None, extract=None):
        self.label, self.size, self.opener, self.known_crc, self.extract = label, size, opener, crc, extract

    def head(self):
        with self.opener() as f:
            return f.read(HEAD)

    def crc(self):
        c, done = 0, 0
        with self.opener() as f:
            while True:
                b = f.read(1 << 22)
                if not b:
                    break
                c, done = zlib.crc32(b, c), done + len(b)
        return c & 0xffffffff, done


def patched_image(img, off):
    """img read with the loader's bank lookup patched out at off (unpacking it, when it must be, gives the same)"""
    new = Image(img.label, img.size, lambda: Patched(img.opener(), off, AW_PATCH), None, img.extract)
    new.patch = off
    return new


class Member:
    def __init__(self, name, size, encrypted, crc=None, info=None):
        self.name, self.size, self.encrypted, self.crc, self.info = name, size, encrypted, crc, info


def parse_7z(out):
    ms = []
    body = out.replace('\r', '').split('\n----------\n', 1)
    if len(body) < 2:
        return ms
    for block in re.split(r'\n\s*\n', body[1]):
        kv = {}
        for line in block.splitlines():
            k, sep, v = line.partition(' = ')
            if sep:
                kv[k.strip()] = v.strip()
        if 'Path' not in kv or kv.get('Folder') == '+' or kv.get('Attributes', '').startswith('D'):
            continue
        try:
            size = int(kv.get('Size') or 0)
            crc = int(kv['CRC'], 16) if kv.get('CRC') else None
        except ValueError:
            size, crc = 0, None
        ms.append(Member(kv['Path'], size, kv.get('Encrypted') == '+', crc))
    return ms


def parse_unrar(out):
    raw, cur = [], None
    for line in out.replace('\r', '').splitlines():
        k, sep, v = line.strip().partition(': ')
        if not sep:
            continue
        if k == 'Name':
            cur = {'Name': v}
            raw.append(cur)
        elif cur is not None:
            cur[k] = v
    ms = []
    for c in raw:
        if c.get('Type', 'File') != 'File':
            continue
        try:
            size = int(c.get('Size', '0') or 0)
            crc = int(c['CRC32'], 16) if c.get('CRC32') else None
        except ValueError:
            size, crc = 0, None
        ms.append(Member(c['Name'], size, 'encrypted' in c.get('Flags', '').lower(), crc))
    return ms


class Archive:
    """zip (Python; 7-Zip for encrypted, split or unusual ones), 7z, gz/xz/bz2/tar, rar (unrar, or a full 7z)"""
    def __init__(self, path, backend):
        self.path, self.backend, self.pw, self.locked, self.z = path, backend, None, False, None

    def pw_arg(self, pw):
        if self.backend == 'unrar':
            return '-p' + pw if pw else '-p-'
        return '-p' + (pw if pw else 'no-password-given')     # never asks; a file without one ignores it

    def members(self, passwords):
        """(members, None) or (None, reason); reason LOCKED when only a password would open the list"""
        if self.backend == 'py':
            return [Member(i.filename, i.file_size, False, i.CRC, i) for i in self.z.infolist() if not i.is_dir()], None
        last = ''
        for pw in [None] + passwords:
            if self.backend == 'unrar':
                r = tool([UNRAR, 'lt', self.pw_arg(pw), self.path])
                ms = parse_unrar(r.stdout) if r.returncode == 0 else None
            else:
                r = tool([SEVEN, 'l', '-slt', self.pw_arg(pw), self.path])
                ms = parse_7z(r.stdout) if r.returncode == 0 else None
            if ms is not None:
                if pw is not None:
                    self.pw, self.locked = pw, True
                return ms, None
            last = r.stdout
            if not re.search(r'(?i)password|encrypt', last):
                break
        if re.search(r'(?i)password|encrypt', last):
            return None, LOCKED
        for pat, what in ((r'(?i)unexpected end|truncated|missing volume|next volume', 'incomplete'),
                          (r'(?i)crc failed|checksum error|data error|headers error|corrupt', 'damaged'),
                          (r'(?i)not archive|can ?not open the file as|is not rar|unknown format', 'not an archive')):
            if re.search(pat, last):
                return None, 'a broken archive (%s): the download may be incomplete' % what
        return None, 'a broken archive: the download may be incomplete'

    def open(self, m, pw):
        if self.backend == 'py':
            return self.z.open(m.info)
        if self.backend == 'unrar':
            return Pipe([UNRAR, 'p', '-inul', self.pw_arg(pw), self.path, m.name])
        return Pipe([SEVEN, 'e', '-so', self.pw_arg(pw), self.path, m.name])

    def extract(self, m, pw, tmpdir):
        """the member to a file of its own in tmpdir (the tool checks its CRC); its path"""
        shutil.rmtree(tmpdir, ignore_errors=True)
        os.makedirs(tmpdir)
        if self.backend == 'unrar':
            r = tool([UNRAR, 'e', '-o+', '-inul', self.pw_arg(pw), self.path, m.name, tmpdir + os.sep])
        else:
            r = tool([SEVEN, 'e', '-y', self.pw_arg(pw), '-o' + tmpdir, self.path, m.name])
        files = [os.path.join(tmpdir, f) for f in os.listdir(tmpdir)]
        if r.returncode or len(files) != 1:
            raise IOError('could not be unpacked (the archive is damaged, or the password is wrong)')
        return files[0]

    def head_with(self, m, pw):
        try:
            with self.open(m, pw) as f:
                return f.read(HEAD)
        except Exception:
            return b''

    def find_password(self, m, passwords):
        """(password, header): the first password that gives a NAOMI or Atomiswave header; (LOCKED, b'') if none"""
        if not (m.encrypted or self.locked):
            return None, self.head_with(m, None)
        tries = []
        for pw in [self.pw, None] + passwords:
            if pw not in tries:
                tries.append(pw)
        for pw in tries:
            h = self.head_with(m, pw)
            if recognised(h):
                return pw, h
        return LOCKED, b''


def open_archive(path):
    """(Archive, None) or (None, reason)"""
    low = path.lower()
    ext = os.path.splitext(low)[1]
    if ext == '.zip' and not os.path.exists(path[:-4] + '.z01') and not os.path.exists(path[:-4] + '.Z01'):
        try:
            z = zipfile.ZipFile(path)
            infos = z.infolist()
        except (zipfile.BadZipFile, OSError) as e:
            if not SEVEN:
                return None, 'a broken zip (%s): the download may be incomplete' % e
            return Archive(path, '7z'), None
        plain = all(not i.flag_bits & 1 and i.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED,
                                                                 zipfile.ZIP_BZIP2, zipfile.ZIP_LZMA) for i in infos)
        if plain or not SEVEN:
            a = Archive(path, 'py')
            a.z = z
            if not plain:
                return None, 'encrypted or compressed in a way Python can\'t read, and no 7za was found'
            return a, None
        return Archive(path, '7z'), None
    if ext == '.rar':
        if UNRAR:
            return Archive(path, 'unrar'), None
        if SEVEN:
            return Archive(path, '7z'), None
        return None, 'a .rar, and no unrar was found to open it'
    if not SEVEN:
        return None, 'a %s archive, and no 7-Zip (7za) was found to open it' % ext
    return Archive(path, '7z'), None


# ------------------------------------------------------------------------------- the files, split archives grouped
def gather(src):
    """[(path, volumes, missing)]: each file or archive once; volumes: an archive's parts (all go together);
    missing: a reason when the first part of a split archive isn't there"""
    out = []
    for d, dirs, files in os.walk(src):
        dirs[:] = sorted(x for x in dirs if not x.startswith('.') and x != '_not_converted')
        names = sorted(f for f in files if not f.startswith('.') and f != 'converter_report.txt' and
                       os.path.splitext(f.lower())[1] not in IGNORE_EXT)
        low = {f.lower(): f for f in names}
        done = set()
        for f in names:
            if f in done:
                continue
            fl = f.lower()
            vols, first = [f], True
            m = re.match(r'(.*)\.part(\d+)\.rar$', fl)
            if m:
                vols = [x for x in names if re.match(re.escape(m.group(1)) + r'\.part\d+\.rar$', x.lower())]
                first = any(int(re.match(r'.*\.part(\d+)\.rar$', x.lower()).group(1)) == 1 for x in vols)
            elif re.match(r'.*\.r\d\d$', fl) and fl[:-4] + '.rar' in low:
                continue                            # with its .rar
            elif re.match(r'.*\.z\d\d$', fl) and fl[:-4] + '.zip' in low:
                continue                            # with its .zip
            elif fl.endswith('.rar'):
                vols = [f] + [x for x in names if re.match(re.escape(fl[:-4]) + r'\.r\d\d$', x.lower())]
            elif fl.endswith('.zip'):
                vols = [f] + [x for x in names if re.match(re.escape(fl[:-4]) + r'\.z\d\d$', x.lower())]
            elif re.match(r'.*\.\d{3}$', fl):
                vols = [x for x in names if re.match(re.escape(fl[:-4]) + r'\.\d{3}$', x.lower())]
                first = fl[:-4] + '.001' in low
            elif re.match(r'.*\.(r|z)\d\d$', fl):
                first = False
            done.update(vols)
            vols = sorted(vols, key=lambda x: x.lower())
            if first and re.match(r'.*\.part\d+\.rar$', fl):
                path = os.path.join(d, [x for x in vols if int(re.match(r'.*\.part(\d+)\.rar$', x.lower()).group(1)) == 1][0])
            elif first and re.match(r'.*\.\d{3}$', fl):
                path = os.path.join(d, low[fl[:-4] + '.001'])
            else:
                path = os.path.join(d, f)
            out.append((path, [os.path.join(d, x) for x in vols],
                        None if first else 'a part of a split archive whose first part is missing'))
    return out


# --------------------------------------------------------------------------------------------------- the zip
def zip_holds(path, crc, size):
    try:
        with zipfile.ZipFile(path) as z:
            for i in z.infolist():
                if i.CRC == crc and i.file_size == size:
                    return i.filename
    except (zipfile.BadZipFile, OSError):
        pass
    return None


def first_src(path):
    """the name of the file a zip's image first came in: from the zip's comment; for a zip of the first versions (no
    comment), its member's name, unless that is only the set name"""
    try:
        with zipfile.ZipFile(path) as z:
            c = z.comment.decode('utf-8', 'replace').split(' ', 2)
            m = stem_of(max(z.infolist(), key=lambda i: i.file_size).filename)
    except (zipfile.BadZipFile, OSError, ValueError):
        return None
    if c[0] == MARK:
        return c[2] if len(c) > 2 else None
    return None if m.lower() == os.path.basename(path)[:-4].lower() else m


def zip_unpatched(path):
    """the CRC a patched image had as it came, from its zip's comment ("<CRC>/<CRC as it came>"), else None"""
    try:
        with zipfile.ZipFile(path) as z:
            c = z.comment.decode('utf-8', 'replace').split(' ', 2)
    except (zipfile.BadZipFile, OSError, ValueError):
        return None
    if c[0] == MARK and len(c) > 1 and re.match(r'[0-9a-f]{8}/[0-9a-f]{8}$', c[1]):
        return int(c[1][9:], 16)
    return None


def write_zip(img, dest, member, crc, src=None, unpatched=None):
    tmp = os.path.join(os.path.dirname(dest), '.' + os.path.basename(dest) + '.part')
    if os.path.exists(tmp):
        os.remove(tmp)
    zi = zipfile.ZipInfo(member, date_time=time.localtime(time.time())[:6])
    zi.compress_type = zipfile.ZIP_STORED
    zi.file_size = img.size
    t0, done, last = time.time(), 0, 0
    try:
        with zipfile.ZipFile(tmp, 'w', zipfile.ZIP_STORED, allowZip64=True) as z:
            z.comment = ('%s %08x%s %s' % (MARK, crc, '' if unpatched is None else '/%08x' % unpatched,
                                          src or '')).strip().encode('utf-8', 'replace')[:1000]
            with img.opener() as src, z.open(zi, 'w') as dst:
                while True:
                    b = src.read(1 << 22)
                    if not b:
                        break
                    dst.write(b)
                    done += len(b)
                    if done - last >= 32 << 20:
                        last = done
                        say('    writing %3d%%' % (100 * done // max(img.size, 1)))
        with open(tmp, 'rb+') as f:     # on the card before it is read back
            os.fsync(f.fileno())
        # the check before the original goes: the member's CRC and size as read back
        with zipfile.ZipFile(tmp) as z:
            i = z.getinfo(member)
            if i.CRC != crc or i.file_size != img.size:
                raise IOError('the zip\'s CRC or size is not the image\'s')
            c = 0
            with z.open(i) as f:
                while True:
                    b = f.read(1 << 22)
                    if not b:
                        break
                    c = zlib.crc32(b, c)
            if c & 0xffffffff != crc:
                raise IOError('the zip read back differs from the image')
        os.replace(tmp, dest)
    except BaseException:
        if os.path.exists(tmp):
            os.remove(tmp)
        raise
    return time.time() - t0


class zip_member:
    """a zip's member, opened for reading (closing the zip with it)"""
    def __init__(self, path, name):
        self.z = zipfile.ZipFile(path)
        self.f = self.z.open(name)

    def __enter__(self):
        return self.f

    def __exit__(self, et, ev, tb):
        self.f.close()
        self.z.close()


class Stop(Exception):
    pass


# -------------------------------------------------------------------------------------------------------- the run
class Run:
    def __init__(self, cfg, check):
        self.cfg, self.check = cfg, check
        self.src, self.roms = cfg['SOURCE'], cfg['ROMS']
        self.passwords = cfg['PASSWORDS']
        self.delete = cfg['DELETE_ORIGINALS'].lower() not in ('0', 'no', 'false')
        self.nc = os.path.join(self.src, '_not_converted')
        self.tmp = os.path.join(self.src, '.converter_tmp')
        self.results = []                   # (group, name, note)
        self.mra_dir, why, self.rbf = find_mra_dir(cfg)
        say('NAOMI .mra folder: %s\n  (%s); the core: %s' % (self.mra_dir, why, self.rbf))
        if not check:
            canonical_folders(self.mra_dir)
        self.ours = our_mras(self.mra_dir)
        self.written = set()
        self.games = {}                     # .mra path -> (the game it is, its name in it): mra_game's, read once

    def mra_game(self, path):
        """the game an .mra of ours is (the table's or the header's name, without the [file name] or [CRC] this script
        put in it to tell two images of the game apart; a table name's own [violent] stays) and the name in it"""
        if path not in self.games:
            try:
                t = open(path, 'rb').read(8192).decode('utf-8', 'replace')
            except OSError:
                return None, None
            m = re.search(r'<name>([^<]*)</name>', t)
            name = unescape(m.group(1)) if m else ''
            game = re.sub(r' \((Naomi|Atomiswave|Port)\)$', '', name)
            b = re.match(r'(.*) \[([^\]]*)\]$', game)
            if b:
                s = re.search(r'<setname>([^<]*)</setname>', t)
                s = s.group(1) if s else ''
                tags = set(re.findall(r'_([0-9a-f]{8})(?:_\d+)?$', s))
                for z in re.findall(r'zip="([^"|]*)"', t):
                    if z.lower() not in ('naomi.zip', 'awbios.zip'):
                        tags.add(first_src(os.path.join(self.roms, z)) or '')
                        break
                if b.group(2) in tags:
                    game = b.group(1)
            self.games[path] = (game, name)
        return self.games[path]

    def tagged(self, g):
        """g's name with the file its image came in (or its CRC) in it, as for two images of one game"""
        return '%s (%s)' % (with_tag(g['base'], g['src'] or '%08x' % g['crc']), SYSTEM[g['kind']])

    def twins_tagged(self, g):
        """g's name, and the other images' of its game made so too: when two or more images are of one game, each one's
        .mra has the file its image came in (or its CRC) in its name, the first one's as the later ones'"""
        key = lambda n: re.sub(r'( \[[^\]]*\])+$', '', n or '').lower()     # (a table name's [violent] too)
        twins = [(s, p) for s, paths in self.ours.items() if s != g['setname'] for p in paths
                 if key(self.mra_game(p)[0]) == key(g['base'])]
        if not twins:
            return
        g['name'] = self.tagged(g)
        for s, p in twins:
            game, name = self.mra_game(p)
            if name != '%s (%s)' % (game, name.rsplit(' (', 1)[-1][:-1]):
                continue                                    # (it has its file name in it already)
            t = open(p, encoding='utf-8', errors='replace').read()
            z = next((z for z in re.findall(r'zip="([^"|]*)"', t) if z.lower() not in ('naomi.zip', 'awbios.zip')), '')
            src = first_src(os.path.join(self.roms, z)) if z else None
            crc = re.search(r'_([0-9a-f]{8})(?:_\d+)?$', s)
            new = '%s (%s)' % (with_tag(game, src or (crc.group(1) if crc else s)), name.rsplit(' (', 1)[-1][:-1])
            q = os.path.join(os.path.dirname(p), safe_file_name(new) + '.mra')
            if mra_setname(q) not in (None, s) and crc:
                new = '%s [%s] (%s)' % (game, crc.group(1), name.rsplit(' (', 1)[-1][:-1])
                q = os.path.join(os.path.dirname(p), safe_file_name(new) + '.mra')
            say('    %s: now %s (another image of the game is here too)' % (os.path.basename(p), os.path.basename(q)))
            if self.check:
                continue
            with open(q + '.renaming', 'w', newline='\n', encoding='utf-8') as f:
                f.write(t.replace('<name>%s</name>' % escape(name), '<name>%s</name>' % escape(new), 1))
            os.remove(p)
            os.rename(q + '.renaming', q)
            self.ours[s] = [q if x == p else x for x in self.ours[s]]
            self.games.pop(p, None)
            self.games[q] = (game, new)

    def zip_of(self, crc, size):
        """a zip made before that holds this image (*_<CRC>.zip: this version's name, or an earlier version's): its
        file name and the name of the file the image first came in (the .mra's name follows that, when the image
        has no title); or None, None"""
        if not os.path.isdir(self.roms):
            return None, None
        for f in sorted(os.listdir(self.roms)):
            p = os.path.join(self.roms, f)
            if f.lower().endswith('_%08x.zip' % crc) and zip_holds(p, crc, size):
                return f, first_src(p)
        return None, None

    def adopt(self, old, want, crc, size):
        """a zip this script made under an earlier version's name: renamed to this version's (its .mras go: they are
        made again), or removed when a zip of the new name holds the same image; the name it goes by now"""
        po, pw = os.path.join(self.roms, old), os.path.join(self.roms, want)
        taken = os.path.exists(pw) and not same_file(po, pw)
        if taken and not zip_holds(pw, crc, size):
            return old                                  # the name is another file's: the old one stays
        if self.check:
            say('    games/mame/%s would be %s' % (old, 'removed (%s holds it)' % want if taken else 'renamed ' + want))
            return old
        for p in self.mras_of_zip(old):
            os.remove(p)
        if taken:
            os.remove(po)
            say('    games/mame/%s removed: %s holds the same image' % (old, want))
        else:
            os.rename(po, pw + '.renaming')             # (through another name: the card ignores case)
            os.rename(pw + '.renaming', pw)
            say('    games/mame/%s renamed %s' % (old, want))
        return want

    def mras_of_zip(self, zname):
        """this script's .mras that load zname"""
        out = []
        for p in sorted({p for paths in self.ours.values() for p in paths}):
            try:
                t = open(p, encoding='utf-8', errors='replace').read()
            except OSError:
                continue
            if any(zname.lower() in z.lower().split('|') for z in re.findall(r'zip="([^"]*)"', t)):
                out.append(p)
        return out

    def convert(self, img, h, srcname=None):
        """one image: identify, zip, .mra; (True, None), (False, reason) or (OTHER, reason). srcname: the name of
        the file it came in"""
        kind, info = classify(h, img.size, img.label)
        if kind is None:
            return False, info
        if kind == OTHER:
            return OTHER, info
        say('  %s: %s, %d MB' % (img.label, info['title'] or '(no title)', img.size >> 20))
        if img.known_crc is None and img.extract:
            img = self.unpack(img)          # (no CRC in the archive's list, as an AES zip's: from the file unpacked)
        if img.known_crc is not None:       # the archive's list: the tool checks it as it unpacks, write_zip again
            crc, n = img.known_crc, img.size
        else:
            say('    CRC...')
            crc, n = img.crc()
            if n != img.size:
                return False, 'read %d of its %d bytes: the file is damaged' % (n, img.size)
        unpatched, off = None, aw_bank_patch(h) if kind == 'aw' else None
        if off is not None:
            unpatched, crc = crc, crc_patched(crc, n, off, h[off:off + 4], AW_PATCH)
            img, h = patched_image(img, off), h[:off] + AW_PATCH + h[off + 4:]
            say("    its loader's cartridge bank lookup patched out")
        old, first = self.zip_of(crc, n)
        games = games_for(crc, kind, info, h, first or srcname, prefix_crcs(img.opener), unpatched)
        # the zip: games/mame/<first set name>.zip, or that name and the CRC if another file has the name
        zname = games[0]['setname'] + '.zip'
        if old and old != zname:
            zname = self.adopt(old, zname, crc, n)
        dest = os.path.join(self.roms, zname)
        member = zip_holds(dest, crc, n) if os.path.exists(dest) else None
        if os.path.exists(dest) and not member:
            zname = '%s_%08x.zip' % (games[0]['setname'], crc)
            dest = os.path.join(self.roms, zname)
            member = zip_holds(dest, crc, n) if os.path.exists(dest) else None
        already = bool(member)
        if already:
            say('    already in games/mame/%s' % zname)
        elif self.check:
            member = games[0]['setname'] + '.bin'
            say('    would write games/mame/%s' % zname)
        else:
            member = games[0]['setname'] + '.bin'
            os.makedirs(self.roms, exist_ok=True)
            if shutil.disk_usage(self.roms).free < n + (64 << 20):
                raise Stop('Not enough free space for games/mame/%s (%d MB needed). Stopped.' % (zname, (n >> 20) + 64))
            src = self.unpack(img) if img.extract else img
            if src.size != n:
                raise IOError('unpacked %d bytes, the archive says %d' % (src.size, n))
            try:
                secs = write_zip(src, dest, member, crc, srcname, unpatched)
            finally:
                shutil.rmtree(self.tmp, ignore_errors=True)
            say('    games/mame/%s written and checked (%d s)' % (zname, secs))
        for g in games:
            g.update(zip=zname, member=member, crc=crc, size=n, header=h)
            self.place(g, already)
        return True, None

    def unpack(self, img):
        """an archive's member to a file of its own (in .converter_tmp, gone after its zip is written)"""
        if shutil.disk_usage(self.src).free < img.size + (64 << 20):
            raise Stop('Not enough free space to unpack %s (%d MB needed). Stopped.' % (img.label, (img.size >> 20) + 64))
        say('    unpacking')
        path = img.extract()
        new = Image(img.label, os.path.getsize(path), lambda: open(path, 'rb'), img.known_crc)
        return patched_image(new, img.patch) if getattr(img, 'patch', None) is not None else new

    def place(self, g, already=False, quiet=False):
        folder = mra_folder(self.mra_dir, g['status'])
        self.twins_tagged(g)
        path = os.path.join(folder, safe_file_name(g['name']) + '.mra')
        other = mra_setname(path)
        if other is not None and other != g['setname']:
            # another game has the name still (two versions of one, or two from files of one name): its file name, or
            # its CRC, in it
            g['name'] = self.tagged(g) if g['name'] == '%s (%s)' % (g['base'], SYSTEM[g['kind']]) else \
                '%s [%08x] (%s)' % (g['base'], g['crc'], SYSTEM[g['kind']])
            path = os.path.join(folder, safe_file_name(g['name']) + '.mra')
        if not self.check:
            os.makedirs(folder, exist_ok=True)
            # the card's and the share's file systems ignore case: the name in other letters is this file, and
            # writing it would keep its old letters
            if os.path.basename(path) not in os.listdir(folder) and mra_setname(path) == g['setname']:
                os.remove(path)
            with open(path, 'w', newline='\n', encoding='utf-8') as f:
                f.write(mra_text(dict(g, rbf=self.rbf)))
            for old in self.ours.get(g['setname'], []):     # the same game's .mra elsewhere (moved, renamed)
                # (still this game's: another game's .mra may have that name now, in other letters)
                if mra_setname(old) == g['setname'] and not same_file(old, path):
                    os.remove(old)
            self.ours[g['setname']] = [path]
            self.games[path] = (g['base'], g['name'])
        self.written.add(g['setname'])
        if not quiet:
            self.results.append((g['status'], g['name'], '; '.join(x for x in (g['note'], 'already converted' if already
                                                                                    else '') if x)))

    def not_converted(self, path, vols, reason):
        self.results.append(('failed', os.path.relpath(path, self.src), reason))
        say('  not converted: %s' % reason)
        if self.check:
            return
        os.makedirs(self.nc, exist_ok=True)
        for v in vols:
            dest = os.path.join(self.nc, os.path.basename(v))
            k = 1
            while os.path.exists(dest):
                b, e = os.path.splitext(os.path.basename(v))
                dest = os.path.join(self.nc, '%s (%d)%s' % (b, k, e))
                k += 1
            shutil.move(v, dest)
        with open(os.path.join(self.nc, 'reasons.txt'), 'a', encoding='utf-8') as f:
            f.write('%s  %s: %s\n' % (time.strftime('%Y-%m-%d %H:%M'), os.path.basename(path), reason))

    def left(self, path, reason, group='left'):
        self.results.append((group, os.path.relpath(path, self.src), reason))
        say('  left in place: %s' % reason)

    def one_file(self, path):
        """a plain file: (ok, reason)"""
        img = Image(os.path.basename(path), os.path.getsize(path), lambda: open(path, 'rb'))
        return self.convert(img, img.head(), stem_of(path))

    def one_archive(self, path, vols):
        a, reason = open_archive(path)
        if not a:
            self.not_converted(path, vols, reason)
            return
        ms, reason = a.members(self.passwords)
        if ms is None:
            if reason == LOCKED:
                self.left(path, 'password protected: add its password to naomi_netboot_converter.ini '
                                '(a line PASSWORD=...) and run this again' if not self.passwords else
                                'password protected, and none of the passwords in naomi_netboot_converter.ini opens it')
            else:
                self.not_converted(path, vols, reason)
            return
        cands = [m for m in ms if m.size >= 1 << 20 and os.path.splitext(m.name.lower())[1] not in IGNORE_EXT]
        if not cands:
            self.not_converted(path, vols, 'nothing in it big enough to be a game')
            return
        fails, locked, others = [], [], []
        for m in cands:
            r = disc_reason(m.name)
            if r:
                pw, h = a.find_password(m, self.passwords)
                if pw != LOCKED and other_machine(h):
                    others.append((m.name, other_machine(h)))
                else:
                    fails.append((m.name, r))
                continue
            pw, h = a.find_password(m, self.passwords)
            if pw == LOCKED:
                locked.append(m.name)
                continue
            if a.backend == 'py':
                img = Image(m.name, m.size, lambda m=m: a.open(m, None), m.crc)
            else:
                img = Image(m.name, m.size, lambda m=m, pw=pw: a.open(m, pw), m.crc,
                            None if self.check else (lambda m=m, pw=pw: a.extract(m, pw, self.tmp)))
            try:
                ok, why = self.convert(img, h, stem_of(path) if len(cands) == 1 else stem_of(m.name))
            except (OSError, zipfile.BadZipFile, EOFError, zlib.error) as e:
                ok, why = False, 'could not be read (%s): the archive may be damaged' % e
            if ok == OTHER:
                others.append((m.name, why))
            elif not ok:
                fails.append((m.name, why))
        many = len(cands) > 1
        if others and not locked:
            self.left(path, '; '.join(('%s: %s' % f) if many else f[1] for f in others), OTHER)
        elif locked:
            self.left(path, ('%s: ' % ', '.join(locked) if many else '') +
                      ('password protected: add its password to naomi_netboot_converter.ini (a line PASSWORD=...) '
                       'and run this again' if not self.passwords else
                       'password protected, and none of the passwords in naomi_netboot_converter.ini opens it'))
        elif fails:
            self.not_converted(path, vols, '; '.join(('%s: %s' % f) if many else f[1] for f in fails))
        elif self.delete and not self.check:
            for v in vols:
                os.remove(v)
            say('  original deleted')

    def refresh(self):
        """the .mras of the games converted before, made again (this script's table may know them better now)"""
        if not os.path.isdir(self.roms):
            return
        todo = []
        for f in sorted(os.listdir(self.roms)):
            if not f.lower().endswith('.zip'):
                continue
            p = os.path.join(self.roms, f)
            try:
                with zipfile.ZipFile(p) as z:
                    if not z.comment.startswith(MARK.encode()) and f[:-4] not in self.ours:
                        continue
                    i = max(z.infolist(), key=lambda i: i.file_size)
                    with z.open(i) as fh:
                        h = fh.read(HEAD)
            except (zipfile.BadZipFile, OSError, ValueError):
                continue
            kind, info = classify(h, i.file_size, i.filename)
            if kind is None or kind == OTHER:
                continue
            member, crc, unpatched = i.filename, i.CRC, zip_unpatched(p)
            off = aw_bank_patch(h) if kind == 'aw' else None
            if off is not None:             # made before the patch: made again, patched
                done = self.patch_zip(f, i, h, off)
                if done:
                    f, member, h, crc, unpatched = done
                    p = os.path.join(self.roms, f)
            prefix = prefix_crcs(lambda p=p, n=member: zip_member(p, n))
            games = games_for(crc, kind, info, h, first_src(p), prefix, unpatched)
            if f != games[0]['setname'] + '.zip':        # a name of an earlier version's: this version's
                f = self.adopt(f, games[0]['setname'] + '.zip', crc, i.file_size)
            todo.append((f, member, crc, i.file_size, h, games))
        for f, member, crc, size, h, games in todo:     # (every old name's .mras gone first: they would take the names)
            for g in games:
                if g['setname'] in self.written:
                    continue
                g.update(zip=f, member=member, crc=crc, size=size, header=h)
                self.place(g, quiet=True)

    def patch_zip(self, f, i, h, off):
        """a zip made before the loader's bank lookup was patched out: made again patched (as the image would be now),
        the old zip and its .mras gone; (zip name, member, header, CRC, CRC as it came), or None (check only, no
        room)"""
        p = os.path.join(self.roms, f)
        n = i.file_size
        crc = crc_patched(i.CRC, n, off, h[off:off + 4], AW_PATCH)
        h = h[:off] + AW_PATCH + h[off + 4:]
        kind, info = classify(h, n, i.filename)
        src = first_src(p)
        img = patched_image(Image(i.filename, n, lambda: zip_member(p, i.filename)), off)
        games = games_for(crc, kind, info, h, src, prefix_crcs(img.opener), i.CRC)
        zname = games[0]['setname'] + '.zip'
        dest = os.path.join(self.roms, zname)
        member = zip_holds(dest, crc, n) if os.path.exists(dest) else None
        if os.path.exists(dest) and not member:         # the name is another file's
            zname = '%s_%08x.zip' % (games[0]['setname'], crc)
            dest = os.path.join(self.roms, zname)
            member = zip_holds(dest, crc, n) if os.path.exists(dest) else None
        if self.check:
            say("games/mame/%s: would be made again as %s, its loader's cartridge bank lookup patched out" % (f, zname))
            return None
        if not member:
            if shutil.disk_usage(self.roms).free < n + (64 << 20):
                say('games/mame/%s: not patched, not enough free space (%d MB needed)' % (f, (n >> 20) + 64))
                return None
            member = games[0]['setname'] + '.bin'
            say("games/mame/%s: its loader's cartridge bank lookup patched out" % f)
            secs = write_zip(img, dest, member, crc, src, i.CRC)
            say('    games/mame/%s written and checked (%d s)' % (zname, secs))
        for m in self.mras_of_zip(f):
            os.remove(m)
        os.remove(p)
        say('    games/mame/%s removed' % f)
        return zname, member, h, crc, i.CRC

    def go(self):
        if not os.path.isdir(self.src):
            if not self.check:
                os.makedirs(self.src, exist_ok=True)
            say('\nPut your NAOMI netboot images in %s and run this again.' % self.src)
        shutil.rmtree(self.tmp, ignore_errors=True) if not self.check else None
        items = gather(self.src) if os.path.isdir(self.src) else []
        say('%d file(s) in %s\n' % (len(items), self.src))
        for path, vols, missing in items:
            say(os.path.relpath(path, self.src))
            try:
                if missing:
                    self.left(path, missing)
                elif os.path.splitext(path.lower())[1] in ARCHIVE_EXT or re.match(r'.*\.\d{3}$', path.lower()):
                    self.one_archive(path, vols)
                elif disc_reason(path):
                    with open(path, 'rb') as f:
                        om = other_machine(f.read(HEAD))
                    if om:
                        self.left(path, om, OTHER)
                    else:
                        self.not_converted(path, vols, disc_reason(path))
                else:
                    try:
                        ok, why = self.one_file(path)
                    except (OSError, EOFError) as e:
                        ok, why = False, 'could not be read (%s): the file may be damaged' % e
                    if ok == OTHER:
                        self.left(path, why, OTHER)
                    elif not ok:
                        self.not_converted(path, vols, why)
                    elif self.delete and not self.check:
                        os.remove(path)
                        say('  original deleted')
            except Stop as e:
                say(str(e))
                self.results.append(('stop', os.path.relpath(path, self.src), str(e)))
                break
        if not self.check:
            self.refresh()
            old_folders_tidied(self.mra_dir)
            shutil.rmtree(self.tmp, ignore_errors=True)
            for d, dirs, files in os.walk(self.src, topdown=False):      # emptied subfolders
                if d != self.src and not os.listdir(d):
                    os.rmdir(d)
        self.report()

    def report(self):
        heads = [('works', 'Tested on MiSTer, runs'), ('problem', 'Tested, known problem (in _preliminary)'),
                 ('untested', 'Not tested yet (in _preliminary)'),
                 ('left', 'Left in place (fix what it says, then run this again)'),
                 (OTHER, 'Not NAOMI games, left in place'),
                 ('failed', 'Not converted (moved to _not_converted)'), ('stop', 'Stopped')]
        L = ['NAOMI netboot converter %s, %s%s' % (VERSION, time.strftime('%Y-%m-%d %H:%M'),
                                                      ' (check only: nothing written)' if self.check else ''),
             '.mra folder: %s' % self.mra_dir]
        for key, title in heads:
            rows = [r for r in self.results if r[0] == key]
            if not rows:
                continue
            L += ['', '%s: %d' % (title, len(rows))]
            for _, name, note in rows:
                L.append('  %s%s' % (name, (' - ' + note) if note else ''))
        if not self.results:
            L += ['', 'Nothing to convert.']
        text = '\n'.join(L) + '\n'
        say('\n' + text)
        if not self.check and os.path.isdir(self.src):
            with open(os.path.join(self.src, 'converter_report.txt'), 'w', encoding='utf-8') as f:
                f.write(text)


def main():
    script, args = sys.argv[1], sys.argv[2:]
    check = '--check' in args
    cfg = settings(script)
    for a in args:
        for opt, k in (('--source=', 'SOURCE'), ('--mra-dir=', 'MRA_DIR'), ('--target=', 'TARGET'), ('--rbf=', 'RBF')):
            if a.startswith(opt):
                cfg[k] = a.split('=', 1)[1]
    cfg['TARGET'] = cfg['TARGET'].upper()
    if cfg['TARGET'] not in TARGETS:
        say('unknown target %s: one of %s' % (cfg['TARGET'], ', '.join(sorted(TARGETS))))
        sys.exit(1)
    say('NAOMI netboot converter %s%s' % (VERSION, ' (check only)' if check else ''))
    Run(cfg, check).go()


main()
PYTHON
