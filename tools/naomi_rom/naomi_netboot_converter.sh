#!/bin/bash
# naomi_netboot_converter.sh: NAOMI netboot images to games for the MiSTer NAOMI core.
#
#  1. Put your NAOMI netboot images in games/NAOMI/netboot on the SD card, as they came: .bin (or .dat) files, or
#     .zip, .7z or .rar archives holding them (split ones too: .part1.rar, .r00, .7z.001, .z01), any file names,
#     subfolders allowed. Atomiswave games converted to the NAOMI's netboot format are NAOMI netboot images too.
#  2. Run this script from the Scripts menu.
#
# Each image is checked and stored in games/mame/<set name>.zip, and an .mra for it goes in the folder that holds
# your NAOMI .mra files (the folder that holds the most of them, else _Arcade/_Naomi/_DV1 for the DV1/CRT core,
# NaomiDV1_<date>.rbf, and _Arcade/_Naomi/_HDMI for the HDMI core, NaomiHDMI_<date>.rbf), for each of the two cores
# that is in _Arcade/cores (the DV1 core if neither is), for the core its .mras name:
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
# Speed patches in the .mras (only the images checked, by CRC): the Atomiswave core's rewrites of hot routines for the
# core's CPU, the same results bit for bit. Fist of the North Star's, Knights of Valour's, the Rumble Fishes', Guilty
# Gear X ver. 1.5's, The King of Fighters NeoWave's, Demolish Fist's, Dirty Pigskin Football's, Dolphin Blue's and
# Sega Bass Fishing Challenge's own; the 3D library that Dolphin Blue and 7 more Atomiswave conversions and 9 native
# NAOMI games share (WWF Royal Rumble, Gun Survivor 2, Puyo Puyo Da! and others; Chocomarker its lit-vertex routine
# only); and the sprite and polygon sender of another version of it in 13 more native games (Trigger Heart Exelica,
# Radirgy Noa, Karous, Shikigami no Shiro II and others). And the netboot images' own RAM scan, run every vblank, in
# 10 native games (Under Defeat, Ikaruga, Trizeal, Senko no Ronde and others); and the SDK vertex routine's two-vertex
# path in Virtua Striker 2 Ver. 2000, Virtua Tennis, Virtua NBA and 6 more (Gundam Federation vs. Zeon, Power Stone 2
# and others); the shooters' lit-vertex transform in Ikaruga and Trigger Heart; Demolish Fist's shape sender (the
# Atomiswave core's rewrite) in Border Down, Under Defeat and Senko no Ronde; and the two lit paths of Spikers
# Battle's own vertex routine.
# The report is games/NAOMI/netboot/converter_report.txt. Run it again after an update of this script: the .mras of
# the games converted before are made again (a game tested since moves out of _preliminary).
#
# You need MAME's naomi.zip (the NAOMI BIOS) in games/mame, as for the cartridge games.
#
# Settings, if you need them: naomi_netboot_converter.ini next to this script, lines KEY=value:
#    SOURCE=/media/fat/games/NAOMI/netboot     where the images are
#    ROMS=/media/fat/games/mame                where the zips go
#    TARGET=DV1                                the one core the .mras are for: DV1 (the DV1/CRT core) or HDMI (the
#                                              HDMI core); else each of them that is in _Arcade/cores
#    MRA_DIR=/media/fat/_Arcade/_Naomi/_DV1    your NAOMI .mra folder (_netboot goes in it), for one core (TARGET's,
#                                              else the first one in _Arcade/cores)
#    RBF=NaomiDV1                              the core's name in the .mras, for one core as MRA_DIR (else: the name
#                                              your NAOMI .mras have: NaomiDV1 or its earlier name Naomi, NaomiHDMI)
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

VERSION = '2026-12-27'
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
           'ARCADE': '/media/fat/_Arcade', 'DELETE_ORIGINALS': '1', 'TARGET': '', 'RBF': '', 'PASSWORDS': []}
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


# ------------------------------------------------------------------------- the Atomiswave core's speed patches
# Atomiswave games run some of their hottest routines slowly on the core's SH-4, and the Atomiswave core's .mras
# rewrite them in their places for its CPU, the same results bit for bit (its tools/aw_rom: checked against the games'
# own code in an SH-4 interpreter, in Flycast's frames and in the core's CPU bench; on its board Fist of the North
# Star's intro song keeps in step again, Knights of Valour's IGS logo music is on time; Dolphin Blue's and others':
# the strip library, below). The Rumble Fishes: an entry-flag clear that compared r4 with each of a table's 4,096
# entries (rf_flag.py: a division by 24 instead, about 90 instructions a call for 24,600; 9% of The Rumble Fish's
# attract) and a list search (rf_find.py, 13 instructions an entry for 18), both reading their literals in place;
# here the image's bytes at both checked against the game's RAM in Flycast (work/exp/strip_nm/gen_rf.py) and the
# Atomiswave's tests run on that RAM (its work/exp/rf/rftest.py, findtest.py). Guilty Gear X ver. 1.5: a library search
# of a table of 68-byte entries (gg_find.py: 6 instructions an entry for 13; 56% of the work of its heaviest attract
# stretch; the same 24 words in other games, there 0.5% or less), no literals: the same 48 bytes wherever it is.
# Demolish Fist: a helper that moves a vertex-buffer pointer on by the mode's size (df_adv.py: the mode the game uses
# first, 14 instructions for 17 and three taken branches fewer; called some 3,300 times a field), its literals in place;
# and the strip library's vertex-and-normal routine (strip_vn.py: the division, the multiplies and the second FTRV
# overlapped, the loads and stores in the FTRVs' shadows; 1.32 times faster a real call; no literals, its RTS / NOP stub
# after it, which nothing reaches, its room too). Dolphin Blue: the strip library's plain-vertex routine (strip_vs.py:
# each vertex's division beside the vertex before's multiplies, two vertices a turn; 1.38 times faster a real call),
# its loop in 156 bytes of the clipper's tail that the library's rewrite (below) leaves unreached, and its sea's wave
# routine (dolphin_wave.py: FSCA in place of the called sine, each point's division beside the next one's loads; 2.19
# times faster a call), its literals in place. Demolish Fist's image and Dolphin Blue's two as the Atomiswave core's
# tools build them (mkmra.py CART_PATCHES, with the strip library's: every byte the same, and the programs' bytes
# around each place, the literals among them, the cartridges': work/exp/awnew gen_new.py, lit_check.py); its checks:
# interpreter tests (3,000 random calls each, 0 differ, all mutants caught), Flycast and a board soak; here Flycast
# from boot with and without them, played, 6300 vblanks at 3,000 MHz (2026-12-28): every frame dump the same (20-21),
# Dolphin Blue's RAM the same, Demolish Fist's only in stack and timer readings. The same two strip routines are in
# 11 more conversions and 16 native images, which in play don't call them (Flycast's counts): left as they are.
# Dirty Pigskin Football: its 3D module's two skinning loops (dp_skin.py: the same instructions, with a PREF of each
# output line while FTRV works, the NOPs after branches dropped for room; about 10% faster on the core's bench) and its
# vertex lighting (dp_light.py: the next vertex's square root and record prefetch beside this one's dot products and
# powers; 142.5 to 127.2 clocks a vertex), in the room of a function nothing calls (0x8C0845F0-0x8C084663, its
# literals at 0x8C084638 kept) and called through the caller's literal at 0x8C03B914. Its NAOMI conversion's bytes at
# and around each place, the room's among them, the cartridge's, and none of the conversion's own 44 changed
# halfwords (its loader's hooks) near them or pointing into the room; the image patched as the Atomiswave core's
# mkmra.py CART_PATCHES (work/exp/awnew gen_dp.py: every byte the same).
# Fist of the North Star again: its conversion of hundredths into 128ths, about 1,650 calls a field, each two divisions
# and a remainder by 100 in the compiler's 32-step library (fotns_div.py: two multiplies by the reciprocal of 100,
# exact for every 32-bit input; 23 instructions for 248; the multiplier in the literal word only it reads). The King of
# Fighters NeoWave: a search of a table of 24-byte entries that works each entry's address out again from its index
# (kofnw_find.py: the same reads in the same order, 13 instructions an entry for 18), its literal read in place; its
# NAOMI conversion is of the Japanese release (MAME's kofnwj, its program the same but for 167 bytes, none near it),
# whose table pointer is 0x300 higher, and the rewrite reads it from the same literal as the original. Sega Bass
# Fishing Challenge: Force Five's strip sender rewrite (ff_send.py), which the Atomiswave core fitted to both Bass
# Fishing versions and Extreme Hunting (the same sender at 0x8C02F578, only its two totals' addresses its own): 1.18
# times faster a real call; in its NAOMI conversion (the first version, basschalo) the sender's room the same as the
# Atomiswave game loads it (its CRC) and a tenth of the work in play; the Atomiswave's test (fstest.py -g basschalo) on
# this conversion's RAM in play: 2,000 random calls, 0 differ, its 17 mutants all caught; Flycast at 3,000 MHz from
# boot with and without it, played (2026-12-28): every frame dump (19) and the RAM the same.
# The NAOMI conversions below hold the same programs, at image offset = RAM address - 0x8C000000 (their
# loader copies them from 0x10000 to 0x8C010000): each patched place's original words there, and the programs the same
# but for a few words of the conversion's own, none near a patch (checked 2026-12-27 against the MAME 0.289
# cartridges). The .mra splits the image's slices around each patch, as the Atomiswave core's .mras do; the zip
# is not changed. By the image's CRC (as in its zip), so only the images checked get them.
AW_SPEED_CRC = {0x6B83FC89: 'fotns', 0xE0C849EE: 'kov7sprt', 0xDFC14B7D: 'rumblef', 0x36D0EBE3: 'rumblef2',
                0x265A542A: 'ggx15', 0x748E42B3: 'demofist', 0xFA4743EB: 'kofnw',
                0x9D3FADFF: 'basschalo', 0x1BE5028A: 'dolphin', 0x8AD41FB2: 'dolphin', 0xBCBB1D4D: 'dirtypig'}
AW_SPEED = {
    # its intro's texture decompressors (fotns_dec.py) and its hundredths-to-128ths conversion (fotns_div.py)
    'fotns': ("its intro's texture decompressors and its hundredths-to-128ths conversion", [
        (0x010598, 'E62FD62FC62FB62FA62F962F862F00E00A1661500B601FC9014001700367625364500B601FC9094001700369655800ED11E0036E'
                  '184E0B2EE3600C300B1600EAAAC7036B71A010471047598901432C8D0143068B6A506B51DA16EB16036D69A0136EDA16EB161049'
                  '038B63511668131608E983600FC909480948036D084D084D0B2DD8600B2D1049038B63511668131608E983600FC909480948036E'
                  '084E084E0B2EE8600B2E45A0DA2EDA16138FEB161049038B63511668131608E983600FC9094809480362084208420B2228600B22'
                  'DA222FA0236ED362EA221049038B63511668131608E983600FC909480948036D084D084D0B2DD8600B2DDA221AA0236E62611663'
                  '1226A1AF10E79D8B67511562171619A02D6262611663122606A010E763511668131607A008E9F4890143EC8F01434B891049F389'
                  '83600FC90840BE0209480948E922DA22A36C236A1047778901436F8F01437D891049768983600FC90840BE0209480948E922DA22'
                  'A36C236A2842CB22222404745234D68F1047017732167360FF7000400B601FC9011685169360FF7008400B601FC90416D3600FC9'
                  '0816D360EA200FC909166A516B501A200FC90B1613600FC90A164360F668F669F66AF66BF66CF66D0B00F66E10472C890143148D'
                  '0143B78DC3621049038B63511668131608E983600FC9094809480362084208420B2228600B22A5AF0900A38DA362665114601616'
                  '0C60A36C01E116309C8BA3622842AB2222240474FE705234018BADAF090048A00900626116631226CEAF10E77A8B675115621716'
                  '96AF2D6262611663122683AF10E763511668131684AF08E910472B890143158D0143018B84AFC3621049038B63511668131608E9'
                  '83600FC9094809480362084208420B2228600B2272AF0900018B6FAFA3626651146016160C60A36CA3622842CB2222240474FF70'
                  '5234018B6AAF090005A00900626116631226CFAF10E7154001895BAF0900A3612841AB212140058912241040FC8F047450AF0900'
                  '0820018B36AF090012241040FC8F047430AF0900000000000F000000F0000000FF000000000F00000F0F0000F00F0000FF0F0000'
                  '00F000000FF00000F0F00000FFF0000000FF00000FFF0000F0FF0000FFFF00001047598901432C8D0143068B6A506B51DA16EB16'
                  '036D09AF136EDA16EB161049038B63511668131608E983600FC909480948036D084D084D0B2DD8600B2D1049038B635116681316'
                  '08E983600FC909480948036E084E084E0B2EE8600B2EE5AEDA2EDA16138FEB161049038B63511668131608E983600FC909480948'
                  '0362084208420B2228600B22DA22CFAE236ED362EA221049038B63511668131608E983600FC909480948036D084D084D0B2DD860'
                  '0B2DDA22BAAE236E626116631226A1AF10E7'),
        (0x010B98, 'E62FD62FC62FB62FA62F962F862F00E00A1661500B601FC9014001700367625364500B601FC90940017003696558FC7FE22F66DC'
                  'C3600C300B1600EA00EB64C7036D675E0AA0090034890143378D01437B8BE662B22F236B222404745234F38F10470177E7163216'
                  '7360FF7000400B601FC9011685169360FF7008400B601FC90416A3600C600816A360CA200C6009166A516B501A200C600B161360'
                  '0C600A16047F4360F668F669F66AF66BF66CF66D0B00F66E626116631226C6AF10E70F891049088983600FC90840DE0209480948'
                  'C922BFAFAA22635116681316F2AF08E910472D8901430D8D014309896651146216162C6228600B2229600B22AAAF0900A8AFF262'
                  'A68DB3626651146016160C60B22F1540008901E00361094103C908200389B2241040FC8F047418210689B224B114B214B3141041'
                  'F98F10748EAF0900626116631226CDAF10E71047398901431B8D0143068B6A506B51AA16CB16036AAEAF136CAA16CB166651146A'
                  '146C1616AC6ACC6CAA2CA8600B2AA9600B2AC8600B2CC9600B2C9BAF0900AA160B8FCB166651146016160C6008611B2009611B20'
                  'AA208DAF036CA362CA226651146016160C6008611B2009611B20036A2A207FAF036C626116631226C1AF10E70101010100000000'
                  'FF00000000FF0000FFFF00000000FF00FF00FF0000FFFF00FFFFFF00000000FFFF0000FF00FF00FFFFFF00FF0000FFFFFF00FFFF'
                  '00FFFFFFFFFFFFFF'),
        (0x15A722, '40D00534FBE20A0164E52D4157011A033B634C33184301430533136008400840084000400A032D4337D20B003C30090009000900'),
        (0x15A824, '1F85EB51'),
    ]),
    # The King of Fighters NeoWave: its table search (kofnw_find.py)
    'kofnw': ("its table search", [
        (0x01C310, '50D7E8E00AA000E572660C366353382303896353326240320789017571522335F28F187004770B00FFE004770B0053600900090009000900'),
    ]),
    # Sega Bass Fishing Challenge (the first version): its strip sender (ff_send.py patches('basschalo'))
    'basschalo': ("its strip sender", [
        (0x02F578, '862F962FA62FB62FC62FD62FE62F44D043620672830263610921F2E22D4603E300E2392600E39DF9004691F591F691F7FDF3CBFF'
                  'EBFF3BDB05EE45684569ED495C398309114800898B684560456A5A4043602DFA06705A4A83002DFB8C3382FA8C3282FBFF7800ED'
                  '456C4560456A99FC99FE99F099F2187750F1ABF7EBF760F2CBF7B22770F38307ED4C42F05C3C4077DC342CFE5A4090F20CFC830C'
                  'EBF790F3CBF72DFAC36990F15A4A2BF72DFB0BF7830782FA207782FB1048D58F636D99FC99FE99F099F2187750F117DCABF7EBF7'
                  '60F2CBF7C22770F3830742F040772CFE90F20CFC90F3EBF790F1CBF710412BF70BF78307A18F20770CD473600CD5426652672C36'
                  '3C3762247225F9FEF9FCFDF3F66EF66DF66CF66BF66AF6690B00F668FF3F0000000000E0000000F040D71C8C3CD71C8C09000900'
                  '09000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900'
                  '09000900090009000900090009000900'
                  ),
    ]),
    # Demolish Fist: its vertex-buffer pointer advance (df_adv.py) and its shape sender (df_send.py: a ninth of its CPU
    # work in its heaviest attract stretch; 1.19 times faster a real call), with the strip library's (below)
    'demofist': ("its vertex-buffer pointer advance, its shape sender and its vertex-and-normal routine", [
        (0x0F0F6C, '10D30FD4316042650D600288068B10755224465558250D8B0B00090001880589038805890488F48BF2AF2075F0AF0875EEAF187504D2'
                  '2B4200E409000900'),
        (0x11A3B8, '862F962FA62FB62FC62FD62FE62F5BFFCBFFDBFFEBFFFBFF62D002609DF70040008B4DF72077762F5FD06920062F03633C33F3E0'
                  '0D4606E009265CDD05E1047504E08DF6456845694562456C456A456E4560456B1D495C3983091D4A5A425C3A2DFA830A5A4C1D4B'
                  '2DFB5C3B5A4E830B2DFC5A4004E02DFD7CF542FA114842FB038DFE7804788B684DF542FC8C3342FD98F896F9A8F2A6F321F800EC'
                  '31F9A8F0B8F2A6F1B6F321F045625A42456231F16C34456E1D4E5C3E02F9830E12F82DFE5A4291F82DFF52F842FE85F642FF1CF9'
                  '0CF8308FC82C1E89A452A9F0A9F1A9F2A8F326273BF7DBF7CBF72BF71BF70BF7D6278307407701ECB36AE36BECFC4DF51048CC8F'
                  'FCFDC82C168BF26210422B8D222F97AFFE74945299F099F199F298F326273BF7BBF7ABF72BF71BF70BF7D6278307D1AF40771389'
                  'A452A36CC9F0C9F1C9F2C8F326273BF7DBF7CBF72BF71BF70BF717DCC627830740778828D58D00ECA369CCFAC8AFDCFBF1527361'
                  '2831FBE66D4110D410D5426652621C363C3262242225087FF9FFF9FEF9FDF9FCF9F5F66EF66DF66CF66BF66AF6697360E0700B00'
                  'F668090038C82B8CFF3F0000000000E0000000F068C82B8C64C82B8C'),
        (0x11CBCC, 'FBFFEBFFDBFFCBFF1474466146634667466233651C75830549FC49FD49FE49FF136600E09DF31FA01800FDF107899BF28BF29307'
                  '207783021041208D1C7223FA2AF2C2F09DF34412D2F11C7535F2FDF583050CF81CF90A362072A2F8A2F95BF24BF2F872ABF2E0F8'
                  '39F039F139F239F439F539F6F0F98DF73664D6AF9DFAF9FCF9FDF9FEF9FFE07336640B006360'),
    ]),
    # Dirty Pigskin Football: its two skinning loops (dp_skin.py) and its vertex lighting (dp_light.py), its room and the
    # caller's literal that calls it
    'dirtypig': ("its two skinning loops and its vertex lighting", [
        (0x086500, '2DD09DF7036248E3004337021A025C32FDFB29F029F129F229F329F429F529F629F729F829F929FA29FB8DFC8DFD8DFE9DFFFDFB'
                  '466115410B8B49F449F549F6FDF546626C32830210416BF25BF24BF2F38B466115410F8B49F449F549F6FDF5466249F06C328302'
                  '104102F602F502F46BF25BF24BF2EF8B46611541118B49F449F549F6FDF5466249F06C32104129F829F929FA4EF86EFA5EF9ABF2'
                  '9BF28BF2ED8B01700037AD8B0B000900090009000900090009000900'),
        (0x08680E, '2DD09DF7036248E3004337021A025C32FDFB29F029F129F229F329F429F529F629F729F829F929FA29FB29FC29FD29FE29FFFDFB'
                  '466115410B8B49F449F549F6FDF546626C32830210416BF25BF24BF2F38B466115410F8B49F449F549F6FDF5466249F06C328302'
                  '104102F602F502F46BF25BF24BF2EF8B46611541118B49F449F549F6FDF5466249F06C32104129F829F929FA4EF86EFA5EF9ABF2'
                  '9BF28BF2ED8B01700037AD8B0B00090009000900090009000900'),
        (0x0845F0, 'CBFFDBFFEBFFFBFF862F69F069F169F28DF38DF86660666169F969FC69FD69FE69FB66688DFF25A04662'),
        (0x084664, '5C32266329F429F529F68DF7EDF5184319436DF75A432DFB43662836F8761846194608E77236048B42661146018B5C36830674F3'
                  '01899DFA73FAA2F4A2F5A2F68DF7EDF400E6036735F7428B7CFA7CF892F83DF88DF7EDF75A0337011A033C3735F7368B72124363'
                  '2833F47318433823268942661146238B5C3663632833184319430943FD7311431A8B7CF8047669F469F569F68DF7EDF56DF782F8'
                  '82F882F882F8B2F83DF85A0337081A06631246625C3226630C72184319435A43ACAF2DFB72F772F772F772F7B2F73DF75A033708'
                  '1A0672126312466211429189F668F9FFF9FEF9FDF9FC0B008DF8'),
        (0x03B914, 'F045088C'),
    ]),
    # Dolphin Blue: the strip library's plain-vertex routine (strip_vs.py: its prologue in its place, its loop in the
    # clipper's unreached tail, inside the strip library's patch there: spliced) and its wave routine (dolphin_wave.py)
    'dolphin': ("its plain-vertex routine and its wave routine", [
        (0x31B558, 'EBFFDBFFCBFF1474466146634667830346623365207549F849F98305207549FA49FB136600E0F07239F439F539F69DF7FDF539F1'
                  '9DFC63FC9DF775F64CFD0A365CFE39F439F539F682FD47AE92FEF473D075F9FCF9FDF9FE0B006360'),
        (0x31B1F6, 'FDF5830520752072CCF09DFC1BF20BF2ACF2BCF310412E8963FC9DF775F6DEF20A364CFD39F139F4EEF35CFE39F539F682FD3BF2'
                  '2BF292FE930720778302FDF52072CCF09DFC1BF20BF2ACF2BCF310411A8963FC9DF775F6DEF20A364CFD39F139F4EEF35CFE39F5'
                  '39F682FD3BF22BF292FEC5AF0900DEF2EEF33BF22BF293072077830294A11072DEF2EEF33BF22BF210729307830210758AA10800'),
        (0x037030, '46C708FC46C708FE46C708FF41D2226331511263322F33650475C0FC9DF000F003FF1B915A412DFD65908D0403E9184933D11262'
                  '35D11C3223670477236B187B5A9AF8E0B6F225FE018D08E0DCF2C3F24D615A4106A0FDF60FA0DCF2E0F7090009000900F0F26CF8'
                  '36F456F522F8B6F29C3425FE4D615A41EE8BC3F280F4FDF680F547F2104A57F7EC8F1070'),
    ]),
    # Guilty Gear X ver. 1.5: its search of a table of 68-byte entries (gg_find.py)
    'ggx15': ("its table search", [
        (0x0D9082, '48240D89536753635825098943611262603207891047FA8F4471BC715367FF730B00FFE05360783003670B0003630900'),
    ]),
    # its vertex lighting, colour packing and lit strip senders (kov_light.py, kov_send.py)
    # The Rumble Fish: its entry-flag clear and list search (rf_flag.py, rf_find.py)
    'rumblef': ("its entry-flag clear and list search", [
        (0x017C32, '4ED7FFE64CDE00E417A000E040E05D03017377A0350509000900090009000900726203652C355263C033EF89114602896033008B436601744470E2622234EF8B'),
        (0x245D2C, 'FC7F24D524D3536143663C31522F58360CE745A033657D67028B416279222124136533A01366'),
        (0x245DB8, '18000B00047F0900'),
        (0x245DCC, '01455236018F10475836F98B6826B2AFFEE70900'),
    ]),
    # The Rumble Fish 2: its entry-flag clear and list search (rf_flag.py, rf_find.py)
    'rumblef2': ("its entry-flag clear and list search", [
        (0x01F522, '4ED7FFE64CDE00E417A000E040E05D03017377A0350509000900090009000900726203652C355263C033EF89114602896033008B436601744470E2622234EF8B'),
        (0x2373AC, 'FC7F24D524D3536143663C31522F58360CE745A033657D67028B416279222124136533A01366'),
        (0x237438, '18000B00047F0900'),
        (0x23744C, '01455236018F10475836F98B6826B2AFFEE70900'),
    ]),
    'kov7sprt': ("its vertex lighting, colour packing and lit strip senders", [
        (0x22BEAE, 'B1A1090009000B00090026D1519212534C328DF729F88DFB39F429F939F528FA38F612676472EDF9449029F14E0029F21ED329F3'
                  '04773263B5F74DFB79F479F5DE8F79F6BCF03EF629F729F83823B2FB29F92EF56BF728FA1DFBB2FB1EF413D2736608765BF7B2FB'
                  'B2FBC98F4BF7BCF0262FB2F0B2F0462F69F20B8869F3FC7768F40A8F78F1AEF49EF34AF68EF23BF67EF1087F2BF666A11AF70364'
                  '7BBF0DF4F1AF68F40900CC70468C688F2D8C14C2228C9C00880009000900'),
        (0x22C1DC, '14D115D3126238F114D328F2F66B20F1F66A3450F669047FF6680820578F1AF20C7F264F0B0009000900090093630C33B3670C37'
                  '0B4232648828E189FF7883600840AE06BE0234D16826F58B1032ED8B44AE9E04CC70468C302E4B8CD85B478C224F25D1F47F4221'
                  '5111621123D38DF13150436220721BF21BF21BF20820088FFC721FD009F209F308F44BF23BF203A02BF21BF21BF21BF278270C8D'
                  '1BF269F1F36069F20C7068F34DF14DF24DF33BF02BF01BF0F211862F13D012D8062F962F8268A62F11D9B62F11DAB5AF11DB1150'
                  '39F2087008F139F325F138F0A08B15F3028D28F405A08DF421F19DF64DF11EF662F495AF4AF20900CC70468C688F2D8CDC71468C'
                  '802F4B8CB8C2228CD870468C5871468C708F2D8CB4BE228C09000900090009000900090009000900090009000900090009000900'
                  '090009000900090009000900090009000900090009000900090009000900090009000900'),
        (0x2711DC, 'E62FD62FC62FB62FA62F962F862FFBFFEBFFDBFFCBFF224FC07F411F541F722F4363067383036360F2E33D4003E40924004491D2'
                  '6922251F00E1136A171FF3613071131F461FF151F452156B156E9DFC084E084E084E2C3E830E114B01894DFCBB6B156C00E3321F'
                  'BC3A084CFE7B084C111F084C2C3C830CF151F452156804E0C6F40848E6F308484CF2084831F22C38830808E086F6C6F5E6F351F6'
                  '04E05CF186F731F1F65041F70C3162F2111F72F106718DF3830111F2F2532CF4FFE1C2F445F31A6938234189C3632073C3648303'
                  '0474C36549FEC36669D3107549FD2476936748FFF3640B4320746CD2F361262164D2F3640B42207462D3036E0B43F35403645EC7'
                  'C36108F4247119F34CF018F23EF40CF3F2612EF320714621E621F25259D0F8710172221FFBF1DBF1EBF1062110E047F114E037F1'
                  '83012071122F104BC36E4DFC988F836C3BA00900E3632073E36483030474E36549FDE36648D3107549FE2476936748FFF3640B43'
                  '20744AD2F361262143D2F3640B42207441D3036D0B43F35403643DC7E36108F5247119F35CF018F23EF50CF3F2612EF320714621'
                  'D62139D0F871FBF1EBF1DBF1062110E057F114E037F183012071122F01E383AF321F83632073836483030474836549FE83662BD3'
                  '107549FD2476936748FFF3640B4320742ED2F361262126D2F3640B42207424D3036E0B43F35403641FC7836108F5247119F35CF0'
                  '18F23EF50CF3F2612EF320714621E6211CD0F871FBF1DBF1EBF1062110E057F114E037F183012071122FF253F75101733C31171F'
                  'F5531043188F351F12D4F75342623C32222411D44263AC333224F260407F264FF9FCF9FDF9FEF9FFF668F669F66AF66BF66CF66D'
                  '0B00F66EE7AE0900FF3F00000000003F3CC2228C70192B8C000000E0000000F0B45B478CB05B478CE412278C8413278C4414278C'
                  '09000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900'
                  '09000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900'
                  '09000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900'
                  '09000900'),
        (0x27EF78, 'E62FD62FC62FB62FA62F962F862FFBFFEBFFDBFFCBFF224FA47F10E0411F551F6B1F722F47FF4363067383036360F2E33D4003E4'
                  '09240044CDD2692200E92B1F936AF3654C75521F4C1FF151F552156C156E9DF3084E084E084E2C3E830E114C028D20E04DF3CB6C'
                  '37FF1563CC3A15655A43156D10E0F6F42DFD5A4515632DFE15655A43084D42FD084D2DF3084D5A452C3D42FE830D2DF242F318E0'
                  '42F2111FFE7C37FF1CE027FF00E8F151F552156B1563084B1565084B5A43084BFC502C3B830B0C3110E0F6F22DF304E05A45D6F5'
                  'E6F62DF1111FB6FA08E05CF8B6F761F8D6F4E6F941F706714CFB830191FB20E051FAF6F672F8A2FB22F322F1B1F828E062F837FF'
                  '4DF624E08DF917FF20E085F967FFFFE22A6788283D8D731FD3632073D36483030474D85349FE382349FD658F48FF90D3D365D366'
                  '10752476F3640B433C7495D2F36126218BD2F3640B423C7489D3036E0B43F254F261F36220711872062129F4E62128F524E05BF1'
                  'F6F64BF128E0FBF1F6F7DBF181D3EBF1362183012071122F6AF201787BF2D36E104C8C8FB36D7AA00900E3622072E36583020475'
                  '59FC38E059F3E85337FF3823498F58FF70D3E366E3652476F36410750B433C7473D2F36126216CD2F3640B423C746AD3036E0B43'
                  'F254F2612071062138E0E621F6F3EBF1DBF1FBF13BF165D2CBF1262183012071122FF35790AF01E833600188028BDC5EA8AFDD50'
                  '5AD3D365D36610752476F3640B433C7460D2F3612621D36E307EE155F36655D23C760B42E26452D3F3640B433C7450D3036E0B43'
                  'F2548BAF090033600188028BED50C4AFEC5E49D3E366E3652476F36410750B433C744DD2F3612621E36530755D1FF36652645155'
                  '42D20B423C7640D3F3640B433C743ED3036E0B43F254A6AF0900B3632073B36483030474F357B85349FD382349FE448F48FF34D3'
                  'B366B3652476F36410750B433C743BD2F36126212FD2F3640B423C742DD3036E0B43F254F261F36220712472062129F5E62128F4'
                  '5BF14BF1FBF1EBF128D3DBF1362183012071122F0178FB538C391043028D3B1FA7AE090022D442639C33322421D44262AC322224'
                  'F2605C7F264FF9FCF9FDF9FEF9FFF668F669F66AF66BF66CF66D0B00F66E33600188028BBC5EC9AFBD500FD3B366B3652476F364'
                  '10750B433C7417D2F3612621B36E307EE155F36609D23C760B42E26406D3F3640B433C7404D3036E0B43F254ACAF0900FF3F0000'
                  '3CC2228C70192B8C721A2B8C000000E0000000F0B45B478CB05B478C18F1278C4AF1278CEEF1278C20F2278C02F3278C46F3278C'
                  '09000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900'
                  '09000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900'
                  '09000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900'
                  '09000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900090009000900'
                  '09000900090009000900090009000900090009000900090009000900090009000900090009000900'),
        (0x2B1970, '7FC749F408F849F582F449F682F548F73DF482F65A003DF582F75A053DF6036618405A073DF75B265B2018407B267B205A071840'
                  '7B2619466826018B0B007B206FC7F4748DF908F29DF804E549F445F9008B9CF485F4008B8CF422F418463DF410455A07F28F7B26'
                  '0B00636009000900090009000900090009000900090009000900'),
    ]),
}

# ---------------------------------------------------------- the strip library's sender rewritten (native NAOMI images)
# Many native NAOMI games send their sprites and polygons through one library routine, the same 276 bytes (its literal
# pool included) in each: the triangle-strip sender without depth tests that the Atomiswave core rewrote for Dolphin
# Blue (its tools/aw_rom/dolphin_twin.py), which writes each vertex in register pairs (FSCHG before and after) and
# stores w - 1.0 right after the subtraction. On the core's CPU it takes about 51 clocks a vertex; the rewrite, the
# same results bit for bit (the same words sent in the same order, the counters, the stack, the registers it leaves),
# about 41 (the CPU model on a trace of Trigger Heart Exelica's heaviest attract scene: 9 % less work a frame there).
# Below, the rewrite (its pool's sent-vertex counter zero at +0x110: each game's own word goes there; the read counter
# is that word - 4 in every one) and the images it goes into, by CRC, each at the one copy its program runs: each
# checked 2026-12-27 in Flycast (from boot with and without it, every frame dump the same for 105 s of attract), its
# callers (none reads an FP register the rewrite changes), and nothing outside reaching into it but at its start.
# Jingi Storm (checks its program), Toukon Retsuden 4, Tokyo Bus Guide (their frames differ), Chocomarker (its attract
# drifts two frames) and Usagi (a second program refers into it) are left out; the images that hold the whole library
# get it with the rest of it (below).
NM_STRIP_TWIN = bytes.fromhex(
    'A62F962F862F40D163631923F2E22D4603E22926004600E13CDA1CE09DFB1C7745624568456908485A4908482DF645695C385A49'
    '89F189F242F689F388F811422DF7456800892B6245698CF9084842F75A49084845695C38B1F983082C318BF7FE727BF76BF73BF7'
    '2BF72DFA1BF7A62797F75A49830742FA3C772DF7ACF642F789F189F289F388F88CF9B1F94568456908488BF75A4908482DFA4569'
    '7BF75C3883086BF76C343BF75A492BF742FA1BF7A62797F783072DF73C77ACF6104242F789F189F289F388F88CF9DF8FB1F9A369'
    '21498BF77BF76BF73BF72BF71BF7962797F7830710439B8F3C77E47708D22363FC73226432651C341C35422252237360F668F669'
    '0B00F66AFF3F0000000000E000000000')
NM_STRIP = {     # image CRC: (image offset of the copy its program runs, its sent-vertex counter)
    0xC503242D: (0x002A6CC, 0x8C1C43D8),     # Trigger Heart Exelica
    0x5CDBED38: (0x001B118, 0x8C117574),     # Radirgy Noa
    0x3EBA13B6: (0x00284FC, 0x8C112A5C),     # Karous
    0x928A4F1D: (0x0027AF4, 0x8C189E38),     # Border Down
    0x1FB3D83E: (0x0028F6C, 0x8C1492D4),     # Chaos Field
    0xAFF6DDFE: (0x001FE5C, 0x8C11EB84),     # Ikaruga
    0x8E52DB7D: (0x00283C8, 0x8C183CF0),     # Illvelo
    0xB918EB16: (0x001B4E0, 0x8C1BF984),     # Mamoru-kun
    0xDCE03859: (0x7CFC6EC, 0x8C22F220),     # Psyvariar 2
    0xE335BAF5: (0x0028510, 0x8C132288),     # Radirgy
    0x253C7C33: (0x001F1F0, 0x8C19EAF0),     # Shikigami no Shiro II
    0xCC5DAF99: (0x0020550, 0x8C2A8E78),     # La Keyboardxyu
    0xF4CDE720: (0x003A2E0, 0x8C170BC8),     # Tetris Kiwamemichi
}

# The netboot images' RAM scan: 16 native images carry a hook in the header's spare bytes (image offset 0x4C0, RAM
# 8C0204C0) that the game's BIOS-call gateway runs once a vblank: it looks through 8C000000-8C01FFFF word by word for
# the DIMM board's old command address (A05F703C), puts A05F7068 in its place, then calls the BIOS function. After
# boot there is nothing left to fix, and the scan costs the core about 14 % of a vblank. The rewrite does the same
# with one taken branch a word and no load wait (209 K clocks a vblank instead of 279 K), and ends with a jump to the
# BIOS function after popping the gateway's frame (the function sees the same registers r4-r7, stack arguments, return
# address and stack pointer). Only the 44 code bytes change: the BIOS checks the header's bytes from 0x4EC.
NM_SCAN_OLD = bytes.fromhex('062F02E309D2284309D02B2322611030018F2C71122204722033F78BF6600B4009000C7F264F0B0009000000')
NM_SCAN_NEW = bytes.fromhex('02E30AD228430AD02B232661203306891030FA8B2C71162204722033F58B1030F889F2500C7F264F2B400900')
NM_SCAN = {      # image CRC: the games not at full speed on the core (the others with the hook are left as they are)
    0x23E89D03: 'Under Defeat', 0x928A4F1D: 'Border Down', 0xAFF6DDFE: 'Ikaruga', 0x3EBA13B6: 'Karous',
    0xE335BAF5: 'Radirgy', 0x4D0EBCFD: 'Trizeal', 0x1FB3D83E: 'Chaos Field', 0xA458A6C8: 'Moeru Casinyo',
    0x6F5C6978: 'Senko no Ronde', 0x1FAC4C68: 'Senko no Ronde Special',
}


# The SDK vertex routine's two-vertex path rewritten (native NAOMI images): Sega's library routine that takes a model's
# vertices to the TA (FTRV, 1/w by FDIV, FIPR, a store queue, PREF; 864 bytes) is in many games. Its path for lit
# vertices without a specular table (two vertices a turn in register pairs, FSCHG between), the same 334 bytes in each,
# takes about 78 of the core's clocks a vertex; the rewrite, the same results bit for bit (the same words sent in the
# same order, the RAM and every register it leaves: work/exp/vtx vtxtest.py, 1,000 calls of Virtua Striker 2 Ver. 2000's
# and 400 each of Virtua Tennis's and Virtua NBA's), about 71 (the core's trace bench, a match of Virtua Striker 2 Ver.
# 2000: 2.8% fewer clocks a picture). Below, the rewrite (work/exp/vtx/vtx.py b4; the same bytes wherever the routine
# starts on a 16-byte line) and the images it goes into, by CRC, each at the one copy its load table loads; each checked
# 2026-12-28 in Flycast from boot with and without it, and the three cartridge sets the same way (mknaomi.py SPEED_VTX),
# 6300 vblanks: every frame dump the same (19-21 each), the RAM only in timer readings, an interrupt's saved registers
# and the games' own timing counters. Only the games where that path is a tenth of the work or more (Flycast's counts:
# Virtua Striker 2 Ver. 2000 22%, Virtua Tennis and Virtua NBA 11%); Sega Tetris (4%), Toy Fighter, The Typing of the
# Dead, OutTrigger and Jambo! Safari are left as they are.
NM_VTX_B = bytes.fromhex(
    '46632076FDF34260436E8DF201C82074028BE15EE8744C3EE9F46362E9F670F29DF78DF3E9F0FDF54660466110431DFF9DF743F7'
    '658DEDF301C84C31038D0DF243611874F87119F819FA8DF005F3E8F0008B30F28DF3104320752BF621F20BF619F0B0F29DFB2074'
    '8304E07472F672F56BF6FDF94660466E4BF622266362830640761DFFEDF39DFB258D83FB01C84C3E038D0DF2436E1874F87EE9F4'
    'E9F68DF005F318F0008B30F28DF320752BF621F20BF6E9F070F29DF720748304E074B2FAB2F9ABF6FDF5466046618BF622266362'
    '8306ABAF407615400DF20C8FFFE280C8E3630889466001C8466ED68D4C3E436E1874D2AFF87E30748304D0748CF411A0ACF61540'
    '0DF20C8FFFE280C813630889466001C84661968D4C314361187492AFF871E3618DF005F318FA008B30F28DF372F62BF672F5ABF6'
    'F8746BF620754BF62226FDF383060B00207609000900')
# The routine's newer version (Mobile Suit Gundam: Federation vs. Zeon and its DX, Virtua Tennis 2, Power Stone 2, Zero
# Gunner 2, Sega Strike Fighter: the same 874 bytes in each) has the same path, 340 bytes, but for a strip's last vertex,
# whose first word is its store-queue address shifted right (SHAR: the strip's end bit set) instead of -1. NM_VTX2_B:
# the rewrite with that change (vtx.py gb4; the same bytes wherever the routine starts), checked the same way
# (vtxtest.py, 1,000 calls in each of the six games' RAM in play, 0 differ); the core's trace bench, Sega Strike Fighter
# in play: 81.8 clocks a vertex down to 73.2, 7.8% fewer clocks in the trace. The path's share of each game's work in
# play (Flycast, idle loops left out): Sega Strike Fighter 65%, Virtua Tennis 2 24%, Gundam DX 22%, Gundam 19%, Power
# Stone 2 18%, Zero Gunner 2 13%. Each image checked 2026-12-28 in Flycast from boot with and without it, played (coins,
# Start and buttons from vblank 1500), and the three cartridge sets the same way (mknaomi.py SPEED_VTX2), 6300 vblanks:
# every frame dump the same (21 each), the RAM only in timer readings, an interrupt's saved registers, dead stack and
# the tasks' wait states. Asian Dynamite (14%), Monkey Ball (13%) and Cannon Spike (11%) hold it too but have time to
# spare in play: left as they are; Spikers Battle's copy doesn't run (its own version does).
NM_VTX2_B = bytes.fromhex(
    '46632076FDF34260436E8DF201C82074028BE15EE8744C3EE9F46362E9F670F29DF78DF3E9F0FDF54660466110431DFF9DF743F7'
    '668DEDF301C84C31038D0DF243611874F87119F819FA8DF005F3E8F0008B30F28DF3104320752BF621F20BF619F0B0F29DFB2074'
    '8304E07472F672F56BF6FDF94660466E4BF622266362830640761DFFEDF39DFB258D83FB01C84C3E038D0DF2436E1874F87EE9F4'
    'E9F68DF005F318F0008B30F28DF320752BF621F20BF6E9F070F29DF720748304E074B2FAB2F9ABF6FDF5466046618BF622266362'
    '8306ABAF407615400DF263620C8F214280C8E3630889466001C8466ED58D4C3E436E1874D1AFF87E30748304D0748CF412A0ACF6'
    '15400DF263620C8F214280C813630889466001C84661948D4C314361187490AFF871E3618DF005F318FA008B30F28DF372F62BF6'
    '72F5ABF6F8746BF620754BF62226FDF383060B002076090009000900')

NM_VTX = {       # image CRC: the image offset of the path's copy its program runs
    0x9E48899F: 0x0011B28,     # Virtua Striker 2 Ver. 2000
    0xAB243708: 0x008DD88,     # Virtua Tennis
    0xD8D144F6: 0x00A9708,     # Virtua NBA
}
NM_VTX2 = {      # the newer version (NM_VTX2_B): image CRC: the image offset of the path's copy its program runs
    0x1E2663EE: 0x00ED4F2,     # Mobile Suit Gundam: Federation vs. Zeon
    0xF122D46E: 0x0147E52,     # Mobile Suit Gundam: Federation vs. Zeon DX
    0x9D27C387: 0x00C01F2,     # Virtua Tennis 2
    0x7F8D5390: 0x015DDD2,     # Power Stone 2
    0x1FBDCB1D: 0x0039F22,     # Zero Gunner 2
    0x25ED1191: 0x00B65E2,     # Sega Strike Fighter
}
# The shooters' lit-vertex transform (190 bytes, the same in a dozen native shooters: per vertex FTRV, the light's FIPR
# clamped to an ambient floor, 1/(-z) by FDIV, the screen's scale and centre by FMAC, 16 bytes to the store queue, a
# line written back every two vertices, a count of the vertices past the near plane in r0). The core runs its FTRV
# and FDIV one after the other per vertex; NM_TFM_B (work/exp/tfm tfmc.py c5) is the routine rescheduled for that:
# each vertex's stores a turn late, the division into FR7 beside FIPR, the light's preamble in pair moves (the stack's
# saved FR12-FR15 the same words in the same places). Its one caller in each game is a display-list dispatcher that
# reads only r0 after it (the other scratch registers, as the ABI has them, are compared loosely). Checked against the
# game's code in an SH-4 interpreter (tfmtest.py, 1,000 random calls in each game's RAM in play, transfers, line
# write-backs, r0, the saved registers, FPSCR and RAM: 0 differ; six mutants all caught); the core's trace bench,
# Ikaruga in play: 76.0 clocks a vertex down to 68.3. Flycast from boot with and without it, played, 6300 vblanks at
# 3,000 MHz (2026-12-28): every frame dump the same (21 each), the RAM only in timer readings (both games log them),
# the render queue's flags and dead stack. Only where it is a tenth of the work in play or more: Ikaruga 25%,
# Trigger Heart Exelica 12%; the others (Mamonoro, Radirgy Noa, Illvelo, Psyvariar 2 and more) are left as they are.
NM_TFM_B = bytes.fromhex(
    'FDF3EBFFCBFF49FC49FE8DFF1CF03CF2EDF35CF47CF6EDF79CF8BCFAEDFBFDF33CFC7CFDBCFEFC7449F049FF466102FC466302FD'
    '466783034660336202FE20D4187249F849F949FA49FB83021070136610E500E49DF739F439F539F63BF0FDF50BF01BF02BF010C8'
    '028993072077830039F039F139F29DF35C3020E5187283024DF69DF7EDF363F79DF115F682F44A3692F5F5F30089FCF3ACF2BCF1'
    '7CF04EF21041D78F5EF13BF00BF01BF02BF093078300F9FCF9FDF9FEF9FF0B006360')
NM_TFM = {       # image CRC: the image offset of the copy its program runs
    0xAFF6DDFE: 0x00213B0,     # Ikaruga
    0xC503242D: 0x002AB30,     # Trigger Heart Exelica
}
# The shape sender of the library that Demolish Fist (an Atomiswave game) shares with G.rev's shooters: each strip's
# facing triangles to the store queue, a block a vertex. The Atomiswave core's df_send.py rewrote it for Demolish Fist
# (its tools/aw_rom: the edge from the triangle before kept, the next index read a triangle early; 1.19 times faster a
# real call); Border Down, Under Defeat and both Senko no Ronde hold the same 216 code words, only the three data
# addresses in its pool their own. NM_SHAPE_B: that rewrite with Border Down's three (work/exp/bds bd_send.py), each
# game's (nm_shape) its own three in their place; checked with the Atomiswave's test on each game's RAM in play
# (bdtest.py: 1,000 random calls, the store-queue blocks, RAM, r0 and the registers the caller keeps: 0 differ; its 20
# mutants all caught). The one caller in each (a display-list loop's call through a table) is Demolish Fist's compiled
# code, its pools and displacements aside, and reads only r0 and the kept registers after it. Flycast from boot with
# and without it, played, 6300 vblanks at 3,000 MHz (2026-12-28): every frame dump the same (21), the RAM only in dead
# stack, timer readings and the render queue's done flags. Border Down, where it is 19% of the work in play; Under
# Defeat (9%) and the three Senko no Ronde images (up to 3%) the owner's choice.
NM_SHAPE_B = bytes.fromhex(
    '862F962FA62FB62FC62FD62FE62F5BFFCBFFDBFFEBFFFBFF62D002609DF70040008B4DF72077762F5FD06920062F03633C33F3E0'
    '0D4606E009265CDD05E1047504E08DF6456845694562456C456A456E4560456B1D495C3983091D4A5A425C3A2DFA830A5A4C1D4B'
    '2DFB5C3B5A4E830B2DFC5A4004E02DFD7CF542FA114842FB038DFE7804788B684DF542FC8C3342FD98F896F9A8F2A6F321F800EC'
    '31F9A8F0B8F2A6F1B6F321F045625A42456231F16C34456E1D4E5C3E02F9830E12F82DFE5A4291F82DFF52F842FE85F642FF1CF9'
    '0CF8308FC82C1E89A452A9F0A9F1A9F2A8F326273BF7DBF7CBF72BF71BF70BF7D6278307407701ECB36AE36BECFC4DF51048CC8F'
    'FCFDC82C168BF26210422B8D222F97AFFE74945299F099F199F298F326273BF7BBF7ABF72BF71BF70BF7D6278307D1AF40771389'
    'A452A36CC9F0C9F1C9F2C8F326273BF7DBF7CBF72BF71BF70BF717DCC627830740778828D58D00ECA369CCFAC8AFDCFBF1527361'
    '2831FBE66D4110D410D5426652621C363C3262242225087FF9FFF9FEF9FDF9FCF9F5F66EF66DF66CF66BF66AF6697360E0700B00'
    'F6680900209E188CFF3F0000000000E0000000F0389E188C349E188C')
NM_SHAPE = {     # image CRC: the image offset of the copy its program runs, its three data addresses (flag, sent, listed)
    0x928A4F1D: (0x0031078, (0x8C189E20, 0x8C189E38, 0x8C189E34)),     # Border Down
    0x23E89D03: (0x002B084, (0x8C10ED54, 0x8C10ED6C, 0x8C10ED68)),     # Under Defeat
    0x6F5C6978: (0x002D5E0, (0x8C1963B4, 0x8C1963CC, 0x8C1963C8)),     # Senko no Ronde [senkov3]
    0xE165E0F3: (0x002D674, (0x8C19EEC0, 0x8C19EED8, 0x8C19EED4)),     # Senko no Ronde [senkonewv6]
    0x1FAC4C68: (0x002D674, (0x8C1A1CAC, 0x8C1A1CC4, 0x8C1A1CC0)),     # Senko no Ronde Special
}


def nm_shape(addrs):
    """NM_SHAPE_B with a game's three data addresses in place of Border Down's"""
    b = NM_SHAPE_B
    for old, new in zip(NM_SHAPE[0x928A4F1D][1], addrs):
        b = b.replace(struct.pack('<I', old), struct.pack('<I', new))
    return b

# Spikers Battle's own version of the SDK vertex routine (in no other image): its two lit paths, one two vertices a turn
# without a table (18% of the game's work in play, Flycast's counts) and one a vertex with the specular table (16%),
# the 606 bytes from the routine's 0x132, rescheduled for the core's FPU (work/exp/spk spk.py sby and sc7b): the two
# vertices' FTRVs, FIPRs and FMULs interleaved and no copies between the halves; a vertex's FIPRs beside its FDIV, its
# stores and the line's write-back before the next FTRV. The same results bit for bit, every register, FPUL, T, the
# FPU's banks, FPSCR and RAM after each call (spktest.py: the game's code against the rewrite in an SH-4 interpreter on
# the game's RAM in play, 4,800 random calls each over four seeds, 0 differ; eight mutants all caught); the core's trace
# bench at three points in play: about 88.7 clocks a vertex down to 77.5 and 95.8 to 83.8, 12% fewer in the routine.
NM_SPK_B = bytes.fromhex(
    '46632076FDF34260436E8DF201C82074028BE15EE8744C3EE9F46362E9F670F29DF78DF3E9F01DFFEDF3466046610CA01043EDF3'
    'B2FA46604661B2F91043ABF68BF62226636283064076FDF54C8D01C84C31028943611874F8718DF8D8F00DF29DF743F785F319F8'
    '018F207530F220748304E07420F18DF31EF3E8F019FA2BF68DF222F30BF619F0B0F29DFBEDF372F64660466E72F510436BF64BF6'
    '2226636283064076FDF9328D01C84C3E0289436E1874F87E8DF4D8F00DF29DFB83FB45F3E9F4018F207530F220748304E07420F1'
    '8DF31EF318F0E9F62BF68DF222F30BF6E9F070F2A5AF9DF71540088B80C8136305894660466163622142A9AF01C89DF743F70DF2'
    '3074E361830413A0D0741540088B80C8E36305894660466E63622142C3AF01C89DFB83FB0DF230748304D0748CF4ACF68DF005F3'
    'D8F0008B30F2114818FA20F18DF3008B1EF372F62BF672F5ABF6636221426BF620754BF6F8742226FDF383060B00207609000900'
    '09000900090009000900090009007FE24663107642607F72FDF3377201C8436E6367038F2074E15EE8744C3EE9F4D077E9F61DF7'
    '9DF7FDF58DF38DFBE9F0E3610DF211501DFF01161260EDF302269DF7104343F746602A8D01C82489436E1C748304FC7EB5F3EDF8'
    'D8F072F60DF2008B30F26BF672F58DF3207520F14BF672266367058F20763DFB5A0027301D8D084038231EF32189E9F4E9F62BF6'
    '1DF79DF78306C8AF1876466E4C3EDBAF830E407721471540058B80C8038946634660CCAF01C8FC74436ECDAFE07E35F1FDF386F3'
    '018FFDF31EF3DDAF38232BF6207718F021478306087638230B00FDF3090009000900')
NM_SPK = {       # image CRC: the image offset of its paths' copy its program runs
    0x1B249370: 0x0072702,     # Spikers Battle
}

# ------------------------------------------------------------------------------ the triangle-strip library rewritten
# Dolphin Blue's 3D library (its triangle-strip routine, the near-plane clipper that calls back into it, a second strip
# routine without depth tests, a routine that blends weighted vertices into records and one that takes lit vertices to
# screen space) is in 13 more Atomiswave conversions and native NAOMI images: the same bytes but for 12 literal
# addresses, one into its code and the others into two data areas, each with a shift of its own. The Atomiswave core
# rewrote all five for its CPU, the same results bit for bit (its tools/aw_rom: dolphin_vtx.py, dolphin_clip.py,
# dolphin_twin.py, strip_v2.py, partly in the rewritten clipper's unreached tail, and strip_v3.py; 1.2 to 1.8 times as
# fast a call; on its board Dolphin Blue draws 3.7% more pictures). STRIP_RUNS: the longs the rewrites change in Dolphin
# Blue's library, by offset from its start (0x8C31AB58). An image's: each long of the table whose value is an address
# in Dolphin Blue's code (0x8C31AB58-0x8C31B3B8), area A (0x8C3F2000-0x8C3F3000) or area B (0x8C36BB0C) moved by the
# image's shift (its library's RAM address - 0x8C31AB58, its area A word - 0x8C3F21D0, its area B word - 0x8C36BB0C), as
# the Atomiswave core's strip_ports.py does. Each image checked 2026-12-27 (work/exp/strip_nm/gen_lib.py): its library
# Dolphin Blue's but for those longs, each range moved by one shift; the table so moved the same as the Atomiswave
# core's own tools write for those places; no caller reading fr0-fr11 after any of the five (the Atomiswave's fpscan.py:
# the strip routine and the second share one call), nothing outside the library reaching into the bytes they change
# (the outside hits all literal-pool words), and Flycast from boot with and without them, the image as these .mras
# build it, 6300 vblanks: every frame dump the same (19-21 each), the RAM only in the stack, timer readings, half-filled
# buffers and the library's own timing counters. Native images: WWF Royal Rumble, Puyo Puyo Da!, Death Crimson OX,
# Gun Survivor 2 (two), Lupin the Third: The Shooting and The Typing, Shootout Pool (two), Virtua Athletics, Wave
# Runner GP; the native images with only its second strip routine (another version of the library): NM_STRIP, above.
STRIP_WHAT = 'its strip library (triangle strips, near-plane clipper, lit and blended vertices)'
STRIP_RUNS = [   # (offset from the library's start, the bytes)
    (0x018, '224F63631923F2E22D4603E22926004600E100E277D878D94CF39DF2456A456B4560084B5A40084B45602DFA5C3B5A40114A'
            '0089AB6A32FAAC3208E0B6F52DFB456CFE7A4560084C32FB5A40084C45602DFC5C3C5A4008E032FCC6F700EE2DFD32FD0900'
            '456D4560084D5A4045602DFE084D5A405C3D08E0D6F932FEE82E5689C36009F42DFF09F6047008F808F11C7732FF8BF7DBF7'
            '05F9CBF721F17BF7718B6BF74BF725F918E017F76F89862783072077017E6C34CCFA4360C36B0670D36C8300DCFBECFCFCFD'
            '7CF5104ACA8F9CF7E82E1489D36009F409F6047008F808F11C7721F18BF7FBF7EBF79BF76BF74BF718E017F79627EC318307'
            '0171207710438C8B3ED33ED4326542661C352C36522362247360264FF668F669F66AF66BF66CF66DF66EF9FCF9FDF9FE0B00'
            'F9FF8DF005F5218B05F71C8B05F91A8B25F5188925F7168925F91489B36009F409F6047008F808F11C7721F18BF7BBF7ABF7'
            '5BF76BF74BF718E017F786278307207787AF01EE2DFF10A032FF2DFF11A032FF0900090009006BF74BF718E017F796278307'
            '2077EC31017100EE05F5018B55F2078905F7018B75F2038905F9838B95F2818B'),
    (0x204, '62AF0367'),
    (0x234, 'EBFFAD90'),
    (0x23C, '0C3F56D156D31262'),
    (0x248, 'B5A1090008E046F39DF253DE33F253D3E8FA53D238F1ACFF28F012FF979DACFDFC3DD36B247B02FDB36C247C0CE0E6FE10E0'
            'E6FC08E047FD48F167FB87FC04E0E1F157FD9DFA77FBF3FA97FC46F343514252C1F3101D4151231D426258F4141D251DE1F4'
            '53515252101B56F55151231BC1F55262141B9DFB251BD3FB68F663516252E1F6101C6151231C66F76262141CC1F7251C20E0'
            '27FD22F108E056F09DF830D322F33263F3680C78A2F1836900EE03F866F0B2F39DF918E017FD1CE037FD03F982F420E087FB'
            '82F59DF005F22901A2F405F82902B2F502EA3360238892F6290320E097FC92F705F918E047FB29066B2A004AA2F62B2A004A'
            '1B2AB2F763611CE057FB18E067FC1CE077FCC36BD36C336D014A29021032268B2822078B2361C36BA3600188F48F247CB2A0'
            '0900C263C154C2553229C3534119C4545219C555331944195519017EE9AF2479F8FE9C00A0213F8C0000010058213F8C8C21'
            '3F8C90213F8C882E3F8C20E0B6F4C6F14CF09DF34DF041F118E0B6F5C6F61CE030F0B6F7C6F808E0B6F9C6FA13F051F604E0'
            'B6FBC6F1B26371F8C2643365294591FAD82D1E8FB1F16EF5B8F2C8F38EF7B11FAEF921F31EFBECF4CCF63EF2FCF008E05EF4'
            'DCF097F97EF604E0B7F99DF10CE017F92AF914E047F910E067F9017E9CAF24796EF54366294619458EF719465A455836AEF9'
            '336529451EFB5C652DF15A46436629462DF46C665A4558362DF6336519455A465C652DF8436619465A456C662DFA583608E0'
            '97F95A4604E02DF9B7F93C654C605A4503662DFB58365A462DF25A402DF34EF13AFF08E08EF637FFECF89EFACCF92EFBFCF0'
            '3DF15EF8DCF05A033DF628437EF918435A053DFA28455B235A053DFB18455B239DF20CE027F95A0514E087F95B2310E097F9'
            '3229017E44AF24793FD3326228220489B26348E036086CE0360888F49DF54DF53AD54CF350F3815182521517835124178452'
            '13178551221724E086F61117736620766CF73BF650F74BF65227830783642474207741514252151743512417445213174551'
            '221748E086F81117736620768CF97BF650F96BF652278307E3600388178D20776CE086FA83646C74ACFB50FB415142521517'
            '435124174452131745512217111773662076BBF6ABF652278307207783644874415142521517435124174452131745512217'
            '111710D3736620769BF68BF6322783070ED420774262B366EC3222240D9173601C3FF9FCF9FDF9FEF9FFF668F669F66AF66B'
            'F66CF66D0B00F66E080109000CBB368C000000E0000000F0D0213F8C9DF739F439F539F63350FDF50F652940084508457C35'
            '830539F039F139F204738DF35A402DF9336082F91B7092F6830092F50C7592F45364EDF36BF55BF54BF59DF739F439F539F6'
            '33500F652940084508457C3592F31041FDF5DC8F3AF44365F4755CA3F4739DF739F439F539F68DF3FDF539F039F139F23664'
            '4F6508450845EDF37C35294483055A4428F7336059F11B702DF072F059F259F74EF159F483006EF75EF23EF44BF57BF52BF5'
            '1041DA8F1BF534A309003BF7'),
    (0x74C, '862F40D163631923F2E22D4603E22926004600E13CDA1CE09DFB1C7745624568456908485A4908482DF645695C385A4989F1'
            '89F242F689F388F811422DF7456800892B6245698CF9084842F75A49084845695C38B1F983082C318BF7FE727BF76BF73BF7'
            '2BF72DFA1BF7A62797F75A49830742FA3C772DF7ACF642F789F189F289F388F88CF9B1F94568456908488BF75A4908482DFA'
            '45697BF75C3883086BF76C343BF75A492BF742FA1BF7A62797F783072DF73C77ACF6104242F789F189F289F388F88CF9DF8F'
            'B1F9A36921498BF77BF76BF73BF72BF71BF7962797F7830710439B8F3C77E47708D22363FC73226432651C341C3542225223'
            '7360F668F6690B00F66AFF3F0000000000E0D0213F8C'),
    (0xC7C, '00E6018803890088038BAFAC28F8E0AC09009DF739F439F539F6FDF539F039F139F236648DF34F6508450845EDF37C352944'
            '83055A4428F7336059F11B702DF072F059F259F76EF79DF665F773F64EF158F48300008901765EF253643EF482F1F0F4F5F4'
            '92F26BF562F262F1B0F2A0F10089FCF44AF49DF739F439F539F61041FDF52BF5CA8F1BF5F4735A04F9FCF9FDF9FEF9FF0B00'
            '6360090009000900090009000900090009000900090009000900'),
    (0xF2C, '49F049F149F28DF3FDF3EBFFCBFF1CF43CF6EDF45CF87CFAEDF89CFCBCFEEDFC49FC466146634667466249F8FDF3C2F7C2FB'
            'C2FF7CFCBCFE49FA49FB00E000E639F439F539F639F039F239F39DF19DF7FDF533658305EDF39DF0ACF29DF7187583050170'
            '63F0D5F382F4018D1072DCF315F692F5018D3BF20176BCF34EF20BF239F45EF339F539F639F0FDF53BF22BF239F239F301C8'
            '038F1041930720778302D98F107201C8018993078302E873F9FC'),
]
STRIP_LIB = {    # by CRC: (the library's image offset, its RAM address, area A's word, area B's word)
    0x1BE5028A: (0x031AB58, 0x8C31AB58, 0x8C3F21D0, 0x8C36BB0C),     # Dolphin Blue
    0x8AD41FB2: (0x031AB58, 0x8C31AB58, 0x8C3F21D0, 0x8C36BB0C),     # Dolphin Blue
    0x748E42B3: (0x0105A94, 0x8C105A94, 0x8C2BC868, 0x8C12F230),     # Demolish Fist
    0xA4C12CCA: (0x013E918, 0x8C13E918, 0x8C244204, 0x8C193BE8),     # Maximum Speed
    0xDFC14B7D: (0x01E9E38, 0x8C1E9E38, 0x8C4095F4, 0x8C261514),     # The Rumble Fish
    0x36D0EBE3: (0x01DB4B8, 0x8C1DB4B8, 0x8C3C58F0, 0x8C252C04),     # The Rumble Fish 2
    0x5CA48EE9: (0x0101E78, 0x8C101E78, 0x8C348924, 0x8C12EF74),     # Faster Than Speed
    0x6CBF9282: (0x0101E78, 0x8C101E78, 0x8C348924, 0x8C12EF74),     # Faster Than Speed
    0x7565C72E: (0x0101E78, 0x8C101E78, 0x8C348924, 0x8C12EF74),     # Faster Than Speed
    0xFBF4D253: (0x0101E78, 0x8C101E78, 0x8C348924, 0x8C12EF74),     # Faster Than Speed
    0xE0C849EE: (0x025B784, 0x8C25B784, 0x8C475BB4, 0x8C2D96D0),     # Knights of Valour
    0x5A3CED56: (0x016E0BC, 0x8C16E0BC, 0x8C27B494, 0x8C1E2D88),     # Sports Shooting USA
    0x825A4295: (0x016E0BC, 0x8C16E0BC, 0x8C27B494, 0x8C1E2D88),     # Sports Shooting USA
    0x8CAC568F: (0x016E0BC, 0x8C16E0BC, 0x8C27B494, 0x8C1E2D88),     # Sports Shooting USA
    0x62B02128: (0x01187A4, 0x8C1387A4, 0x8C25EA48, 0x8C166F58),     # WWF Royal Rumble
    0x3A55075D: (0x00E76D8, 0x8C1076D8, 0x8C7CCC2C, 0x8C17B4C4),     # Puyo Puyo Da!
    0xFD2DB5C3: (0x00C5468, 0x8C0E5468, 0x8C86A600, 0x8C16A4A4),     # Death Crimson OX
    0x431E0B09: (0x023CDC0, 0x8C25CDC0, 0x8C457894, 0x8C2A34B8),     # Gun Survivor 2
    0x7DBE83D3: (0x023CDC0, 0x8C25CDC0, 0x8C457894, 0x8C2A34B8),     # Gun Survivor 2
    0xDAF1874D: (0x0070C1C, 0x8C090C1C, 0x8CBD6198, 0x8C0FA6FC),     # Lupin the Third: The Shooting
    0xDF175E4C: (0x007D000, 0x8C09D000, 0x8CC04D38, 0x8C106B3C),     # Lupin the Third: The Typing
    0x7A202F13: (0x0099248, 0x8C0B9248, 0x8C1967D8, 0x8C0D584C),     # Shootout Pool
    0xB5F91768: (0x0099248, 0x8C0B9248, 0x8C1967D8, 0x8C0D584C),     # Shootout Pool
    0x3D57379C: (0x012AD70, 0x8C14AD70, 0x8C25BC78, 0x8C1A2E1C),     # Virtua Athletics
    0xD6F825FB: (0x0095200, 0x8C0B5200, 0x8DDEC92C, 0x8C114CA8),     # Wave Runner GP
}
STRIP_LIT = {    # only the lit-vertex routine (the table's runs from +0xF2C): Chocomarker's attract drifts in Flycast with
                 # the other rewrites, as with the second strip routine alone; with this one alone every frame the same
    0x8A2CF0FA: (0x00E64B0, 0x8C1064B0, 0x8CA2FA18, 0x8C18A7EC),     # Chocomarker
}


def strip_lib(crc):
    """[(image offset, bytes)]: the strip library's rewrites in the image's library (STRIP_LIT: its lit-vertex
    routine's only)"""
    off, lib, a, b = STRIP_LIB[crc] if crc in STRIP_LIB else STRIP_LIT[crc]
    out = []
    for at, hx in STRIP_RUNS:
        if crc in STRIP_LIT and at < 0xF2C:
            continue
        d = bytearray.fromhex(hx)
        for i in range(0, len(d), 4):
            v = struct.unpack_from('<I', d, i)[0]
            for lo, hi, sh in ((0x8C31AB58, 0x8C31B3B8, lib - 0x8C31AB58), (0x8C3F2000, 0x8C3F3000, a - 0x8C3F21D0),
                               (0x8C36BB0C, 0x8C36BB10, b - 0x8C36BB0C)):
                if lo <= v < hi:
                    struct.pack_into('<I', d, i, (v + sh) & 0xffffffff)
                    break
        out.append((off + at, bytes(d)))
    return out


def spliced(ps):
    """sorted patches, one that starts inside the one before written over it (Dolphin Blue's plain-vertex loop in the
    clipper's tail, whose first word the strip library's patch, in whole longs, rewrites as it was)"""
    out = []
    for o, b in ps:
        if out and o < out[-1][0] + len(out[-1][1]):
            po, pb = out[-1]
            out[-1] = (po, pb[:o - po] + b + pb[o - po + len(b):])
        else:
            out.append((o, b))
    return out


def speed_patches(crc):
    """(what, [(image offset, bytes)]) of an image's speed patches, by its CRC (as in its zip)"""
    what, ps = [], []
    aw = crc in AW_SPEED_CRC
    if crc in AW_SPEED_CRC:
        w, sp = AW_SPEED[AW_SPEED_CRC[crc]]
        what.append(w)
        ps += [(p, bytes.fromhex(hx)) for p, hx in sp]
    if crc in STRIP_LIB:
        aw = aw or STRIP_LIB[crc][1] - STRIP_LIB[crc][0] == 0x8C000000      # an Atomiswave conversion's image
        what.append(STRIP_WHAT)
        ps += strip_lib(crc)
    if crc in STRIP_LIT:
        what.append('its lit-vertex routine')
        ps += strip_lib(crc)
    if crc in NM_STRIP:
        off, sent = NM_STRIP[crc]
        what.append('its triangle-strip sender')
        ps.append((off, NM_STRIP_TWIN[:0x110] + struct.pack('<I', sent)))
    if crc in NM_SCAN:
        what.append("the netboot hook's RAM scan")
        ps.append((0x4C0, NM_SCAN_NEW))
    if crc in NM_VTX or crc in NM_VTX2:
        what.append("the SDK vertex routine's two-vertex path")
        ps.append((NM_VTX[crc], NM_VTX_B) if crc in NM_VTX else (NM_VTX2[crc], NM_VTX2_B))
    if crc in NM_TFM:
        what.append('its lit-vertex transform')
        ps.append((NM_TFM[crc], NM_TFM_B))
    if crc in NM_SHAPE:
        what.append('its shape sender')
        ps.append((NM_SHAPE[crc][0], nm_shape(NM_SHAPE[crc][1])))
    if crc in NM_SPK:
        what.append("its vertex routine's two lit paths")
        ps.append((NM_SPK[crc], NM_SPK_B))
    if not ps:
        return '', []
    ps = spliced(sorted(ps))
    if crc in NM_SPK and len(what) == 1:
        return "speed patch: its vertex routine's two lit paths", ps
    if (crc in NM_VTX or crc in NM_VTX2) and len(what) == 1:
        return "speed patch: the SDK vertex routine's two-vertex path", ps
    if (crc in NM_SCAN or crc in NM_SHAPE) and len(what) > 1:
        return 'speed patches: %s' % '; '.join(
            {'its triangle-strip sender': 'its triangle-strip sender (the library routine the Atomiswave core '
                                          'rewrote for Dolphin Blue)',
             'its shape sender': "its shape sender (the Atomiswave core's rewrite for Demolish Fist)"}.get(w, w)
            for w in what), ps
    if crc in NM_SCAN:
        return "speed patch: the netboot hook's RAM scan", ps
    if crc in NM_SHAPE and len(what) == 1:
        return "speed patch: its shape sender (the Atomiswave core's rewrite for Demolish Fist)", ps
    if aw:
        return "Atomiswave core's speed patch%s: %s" % ('es' if len(what) > 1 or crc in STRIP_LIB else '',
                                                        '; '.join(what)), ps
    if crc in STRIP_LIB:
        return "speed patches: %s; the Atomiswave core's rewrite for Dolphin Blue)" % STRIP_WHAT[:-1], ps
    if crc in STRIP_LIT:
        return ("speed patch: its lit-vertex routine (the strip library's, the Atomiswave core's rewrite)", ps)
    if crc in NM_TFM:
        return ("speed patches: its triangle-strip sender (the library routine the Atomiswave core rewrote for Dolphin "
                "Blue); its lit-vertex transform", ps) if crc in NM_STRIP else ('speed patch: its lit-vertex transform', ps)
    return ("speed patch: its triangle-strip sender (the library routine the Atomiswave core rewrote for Dolphin Blue)", ps)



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
            what, sp = speed_patches(crc)
            sp = [(p - off, d) for p, d in sp if off <= p < off + ln]     # this slice's (none crosses a slice's end)
            if sp:
                L.append("    <!-- the %s, rewritten for the core's CPU -->" % escape(what))
            at = 0
            for p, d in sp:         # the image up to each patch, then the patch's bytes
                assert p + len(d) <= ln
                L.append('    <part name="%s" crc="%08x" offset="0x%X" length="0x%X"/>' % (escape(g['member']), crc, off + at, p - at))
                L.append('    <part>%s</part>' % hexbytes(d))
                at = p + len(d)
            L.append('    <part name="%s" crc="%08x" offset="0x%X" length="0x%X"/>' % (escape(g['member']), crc, off + at, ln - at))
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
# under _Arcade (the HDMI build is a core of its own, with its own folder)
# (and the names it had before, whose .mras are found too: a folder of those gets that name, as the core it has is
# still named so)
TARGETS = {
    'DV1': ('NaomiDV1', os.path.join('_Naomi', '_DV1'), ['Naomi']),
    'HDMI': ('NaomiHDMI', os.path.join('_Naomi', '_HDMI'), []),
}


def installed_targets(cfg):
    """the cores in _Arcade/cores (a core by its name before too: Naomi_<date>.rbf is the DV1 core), in TARGETS' order;
    the DV1 core if none is"""
    try:
        files = os.listdir(os.path.join(cfg['ARCADE'], 'cores'))
    except OSError:
        files = []
    found = []
    for t, (rbf, sub, before) in TARGETS.items():
        pat = re.compile(r'(%s)_\d{8}[a-z]{0,2}\.rbf$' % '|'.join(re.escape(n) for n in [rbf] + before), re.I)
        if any(pat.match(f) for f in files):
            found.append(t)
    return found or ['DV1']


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
        self.also = []                      # the other installed cores' runs: their folders get every game's .mra too
        self.known = set()                  # (theirs) the set names the first core's folder has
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
                    if not z.comment.startswith(MARK.encode()) and f[:-4] not in self.ours and f[:-4] not in self.known:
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

    def stale_removed(self):
        """(another core's folder) this script's .mras whose zip is gone from games/mame (renamed or made again by this
        run for the first core's folder, whose .mras of it went then, or deleted): removed, before the games' .mras are
        made again here (an old one would keep its name from the new one)"""
        for s, paths in list(self.ours.items()):
            for p in paths:
                try:
                    t = open(p, encoding='utf-8', errors='replace').read()
                except OSError:
                    continue
                zips = [z for a in re.findall(r'zip="([^"]*)"', t) for z in a.split('|')
                        if z.lower() not in ('naomi.zip', 'awbios.zip')]
                if zips and not any(os.path.exists(os.path.join(self.roms, z)) for z in zips):
                    os.remove(p)
                    say('  %s removed: its zip is gone' % os.path.relpath(p, self.mra_dir))
        self.ours = our_mras(self.mra_dir)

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
            for r in self.also:     # the other installed cores' folders: every converted game's .mra there too
                say('\n.mras for %s in %s' % (r.rbf, r.mra_dir))
                r.stale_removed()
                r.known = set(self.ours)
                r.refresh()
                old_folders_tidied(r.mra_dir)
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
        for r in self.also:
            L.append('.mra folder for %s too: %s%s' % (r.rbf, r.mra_dir, '' if self.check else
                                                        ' (%d games)' % len(r.written)))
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
    if cfg['TARGET']:
        cfg['TARGET'] = cfg['TARGET'].upper()
        if cfg['TARGET'] not in TARGETS:
            say('unknown target %s: one of %s' % (cfg['TARGET'], ', '.join(sorted(TARGETS))))
            sys.exit(1)
        targets = [cfg['TARGET']]
    else:
        targets = installed_targets(cfg)
        if cfg['MRA_DIR'] or cfg['RBF']:
            targets = targets[:1]           # a folder or a core's name set: for one core
    say('NAOMI netboot converter %s%s' % (VERSION, ' (check only)' if check else ''))
    run = Run(dict(cfg, TARGET=targets[0]), check)
    run.also = [Run(dict(cfg, TARGET=t), check) for t in targets[1:]]
    run.go()


main()
PYTHON
