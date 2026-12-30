# Sega Naomi for MiSTer

> **Work in progress.** This is an early release of a core that is still being developed: 24 cartridge games work and
> one more is only preliminary.
>
> **A working core, and partly a proof of concept.** The NAOMI has a very large library of games, and they have not all
> been tested in full: what has been checked is that a game boots and seems to work. Many games cannot reach their full
> speed on the MiSTer platform's DE10-Nano: most of them run technically very well, but with slow gameplay or at least
> heavy slowdowns. Many games need peripherals or controllers the core does not support yet, and there may still be
> glitches and bugs. That said, loads of games work really well, especially if you explore the core's netboot image
> support.
>
> **Two builds, each in a zip of its own:** the DV1 build for direct video (DV1) and the analogue output
> (480i or 240p at 15 kHz for a CRT, or 480p at 31 kHz for VGA monitors and scalers), and, since release 20261229,
> the HDMI build for HDMI displays only (480p through MiSTer's scaler).
>
> **An SDRAM module is needed** since release 20261214 (any size).

**Requires an SDRAM module** (any of MiSTer's sizes), since release 20261214: the sound chip's memory is in it, to make
room on the FPGA. The first release (20261206) needed none.

**This is an FPGA-only core.** The whole NAOMI board (CPU, graphics, sound) runs in the DE10-Nano's FPGA logic.
Nothing is emulated in software: the DE10-Nano's ARM processor does only what it does for every MiSTer core (the menu,
loading the ROMs, the controllers), and no external GPU or add-on processor board is used (no Pinedra GPU).

Sega's NAOMI (1998-2005), the arcade board derived from the Dreamcast (a Hitachi SH-4 CPU at 200 MHz, NEC / VideoLogic
PowerVR2 graphics, Yamaha's AICA sound chip with its ARM7 and 64 voices, the games on ROM cartridges, the inputs through
the MIE and a JVS I/O board), for the MiSTer FPGA platform. The core runs the SH-4 at 73.6 MHz, or overclocked up to
115.7 MHz per game (the CPU clock page), and draws the PowerVR2's pictures with a lean renderer of its own. The board's
memories are in the DE10-Nano's DDR3, but for the sound chip's 8 MB: that is in the SDRAM module, to make room on the
FPGA, so **an SDRAM module is needed** (any of MiSTer's sizes; the core is not expected to work without one).

The core grew out of the [Atomiswave core](https://github.com/decoryah/Arcade-Atomiswave_MiSTer) (by the same author,
for Sammy's Dreamcast-derived board): the SH-4, the renderer, the AICA and the DDR3 memory system are that core's work,
carried over and developed further here. The NAOMI's memories, its M2 ROM board with the 315-5881 decryption chip, the MIE
and the JVS I/O board are this core's own.

The SH-4 is built on [HS3](https://github.com/ika-musume/HS3) (ika-musume's SH-3 core for this FPGA); the rest of the
machine is checked against MAME 0.289 and Flycast. No ROMs are in this repository; you supply your own MAME romset.

## Games

> [!IMPORTANT]
> **The core runs many more games than the 24 cartridges that load straight from MAME's romsets: 72 more run as
> netboot images** (optional), the GD-ROM games and the M1 and M4 boards' cartridges among them. They are the table's
> last two rows; [Netboot images](#netboot-images-optional) says how to make them into games for the core.

| Game | Set | State |
|---|---|---|
| Cannon Spike / Gun Spike | `cspike` | Works |
| Capcom vs. SNK: Millennium Fight 2000 (Rev C) | `capsnk` (Rev A and the first release in `_alternatives/`) | Works |
| Cosmic Smash (Rev A) | `csmash` | Works |
| Dead or Alive 2 Millennium | `doa2m` | Works |
| Giant Gram: All Japan Pro Wrestling 2 (Japan) | `ggram2` | Works |
| Giga Wing 2 | `gwing2` | Works |
| Guilty Gear X | `ggx` | Works |
| Heavy Metal: Geomatrix (Rev B) | `hmgeo` | Works |
| Kasei Channel Mars TV (Japan) | `marstv` | Works |
| Marvel vs. Capcom 2: New Age of Heroes (USA, Rev A) | `mvsc2u` | Works |
| Mobile Suit Gundam: Federation vs. Zeon | `gundmct` | Works |
| Power Stone | `pstone` | Works |
| Power Stone 2 | `pstone2` | Works |
| Project Justice (Rev B) | `pjustic` | Works |
| Puyo Puyo Da! (Japan) | `puyoda` | Works |
| Shin Nihon Pro Wrestling Toukon Retsuden 4 Arcade Edition (Japan) | `toukon4` | Works, MPEG movies choppy |
| Slashout | `slasho` | Works |
| Spawn: In the Demon's Hand (Rev B) | `spawn` | Works |
| Toy Fighter | `toyfight` | Works |
| Virtua NBA (USA) | `virnba` | Works |
| Virtua Striker 2 Ver. 2000 (Rev C) | `vs2_2k` | Works |
| Virtua Tennis / Power Smash | `vtennis` | Works, graphical glitches |
| WWF Royal Rumble | `wwfroyal` | Works, MPEG movies choppy |
| Zero Gunner 2 | `zerogu2` | Works |
| **+ 52 more NAOMI games as netboot images (optional)**: Akatsuki Blitzkampf Ausf. Achse, Alien Front, Asian Dynamite, Azumanga Daioh Puzzle Bobble, Border Down, Capcom vs. SNK Pro, Capcom vs. SNK 2, Chaos Field, Cleopatra Fortune Plus, Cyber Troopers Virtual-On Oratorio Tangram, Dead or Alive 2, Doki Doki Idol Star Seeker, Giant Gram 2000, Guilty Gear XX, Guilty Gear XX #Reload, Guilty Gear XX Accent Core, Guilty Gear XX Slash, Ikaruga, Illvelo, Jingi Storm, Karous, Kurukuru Chameleon, Mamoru-kun wa Norowarete Shimatta!, Melty Blood Act Cadenza (and Version B), Mobile Suit Gundam: Federation vs. Zeon DX, Moeru Casinyo, Musapey's Choco Marker, Noukone Puzzle Takoron, Psyvariar 2, Puyo Pop Fever, Quiz Keitai Q mode, Radirgy, Radirgy Noa, Rhythm Tengoku, Sega Strike Fighter, Sega Tetris, Senko no Ronde (and Special), Shikigami no Shiro II, Shooting Love 2007, Spikers Battle, Sports Jam, Street Fighter Zero 3 Upper, Super Shanghai 2005, Tetris Kiwamemichi, Trigger Heart Exelica, Trizeal, Under Defeat, Usagi: Yamashiro Mahjong Hen, Virtua Athletics, Virtua Tennis 2, World Series Baseball: Super Major League, Zombie Revenge; and the netboot versions of the games above | [netboot](#netboot-images-optional) | Work, some with faults |
| **+ 20 Atomiswave games converted to the NAOMI, as netboot images (optional)**: Animal Basket, Demolish Fist, Dirty Pigskin Football, Dolphin Blue, Fist of the North Star, Force Five, Guilty Gear Isuka, Guilty Gear X ver. 1.5, Kenju, Knights of Valour: The Seven Spirits, Metal Slug 6, NeoGeo Battle Coliseum, Salaryman Kintaro, Samurai Shodown VI, Sega Bass Fishing Challenge, Sushi Bar, The King of Fighters NeoWave, The King of Fighters XI, The Rumble Fish, The Rumble Fish 2 | [netboot](#netboot-images-optional) | Work, some with faults |

**Preliminary** (in `_preliminary/`): Nittere Shiki! Mirai Yosou Studio (`ntvmys`). It boots, but stops at its
call-the-staff page (it expects a touch screen and printer the core lacks).

**Known limits** for all games: the PowerVR2's modifier volumes (shadows) and mip levels are not drawn; translucent
polygons are sorted per tile, each by one depth (the chip sorts them per pixel); heavy 3D scenes take longer than a field,
so those games slow down (a raised CPU clock helps). MPEG (Sofdec) movies play, but their picture and their sound 
are choppy (WWF Royal Rumble's and Toukon Retsuden 4's intros, Melty Blood).

The pictures show only the games above, the cartridges of one type (the M2 ROM board) that load from MAME's sets: not
all the games the core runs. Many more run as netboot images (below), and those are not pictured here. They are the
core's own frame buffer on a MiSTer (480i): each game's title and a moment of its attract demo or of play.

| Game | Title | Gameplay |
|---|---|---|
| Cannon Spike / Gun Spike | ![Cannon Spike / Gun Spike title screen](docs/title_cspike.png) | ![Cannon Spike / Gun Spike gameplay](docs/play_cspike.png) |
| Capcom vs. SNK: Millennium Fight 2000 (Rev C) | ![Capcom vs. SNK: Millennium Fight 2000 (Rev C) title screen](docs/title_capsnk.png) | ![Capcom vs. SNK: Millennium Fight 2000 (Rev C) gameplay](docs/play_capsnk.png) |
| Cosmic Smash (Rev A) | ![Cosmic Smash (Rev A) title screen](docs/title_csmash.png) | ![Cosmic Smash (Rev A) gameplay](docs/play_csmash.png) |
| Dead or Alive 2 Millennium | ![Dead or Alive 2 Millennium title screen](docs/title_doa2m.png) | ![Dead or Alive 2 Millennium gameplay](docs/play_doa2m.png) |
| Giant Gram: All Japan Pro Wrestling 2 (Japan) | ![Giant Gram: All Japan Pro Wrestling 2 (Japan) title screen](docs/title_ggram2.png) | ![Giant Gram: All Japan Pro Wrestling 2 (Japan) gameplay](docs/play_ggram2.png) |
| Giga Wing 2 | ![Giga Wing 2 title screen](docs/title_gwing2.png) | ![Giga Wing 2 gameplay](docs/play_gwing2.png) |
| Guilty Gear X | ![Guilty Gear X title screen](docs/title_ggx.png) | ![Guilty Gear X gameplay](docs/play_ggx.png) |
| Heavy Metal: Geomatrix (Rev B) | ![Heavy Metal: Geomatrix (Rev B) title screen](docs/title_hmgeo.png) | ![Heavy Metal: Geomatrix (Rev B) gameplay](docs/play_hmgeo.png) |
| Kasei Channel Mars TV (Japan) | ![Kasei Channel Mars TV (Japan) title screen](docs/title_marstv.png) | ![Kasei Channel Mars TV (Japan) gameplay](docs/play_marstv.png) |
| Marvel vs. Capcom 2: New Age of Heroes (USA, Rev A) | ![Marvel vs. Capcom 2: New Age of Heroes (USA, Rev A) title screen](docs/title_mvsc2u.png) | ![Marvel vs. Capcom 2: New Age of Heroes (USA, Rev A) gameplay](docs/play_mvsc2u.png) |
| Mobile Suit Gundam: Federation vs. Zeon | ![Mobile Suit Gundam: Federation vs. Zeon title screen](docs/title_gundmct.png) | ![Mobile Suit Gundam: Federation vs. Zeon gameplay](docs/play_gundmct.png) |
| Power Stone | ![Power Stone title screen](docs/title_pstone.png) | ![Power Stone gameplay](docs/play_pstone.png) |
| Power Stone 2 | ![Power Stone 2 title screen](docs/title_pstone2.png) | ![Power Stone 2 gameplay](docs/play_pstone2.png) |
| Project Justice (Rev B) | ![Project Justice (Rev B) title screen](docs/title_pjustic.png) | ![Project Justice (Rev B) gameplay](docs/play_pjustic.png) |
| Puyo Puyo Da! (Japan) | ![Puyo Puyo Da! (Japan) title screen](docs/title_puyoda.png) | ![Puyo Puyo Da! (Japan) gameplay](docs/play_puyoda.png) |
| Shin Nihon Pro Wrestling Toukon Retsuden 4 Arcade Edition (Japan) | ![Toukon Retsuden 4 title screen](docs/title_toukon4.png) | ![Toukon Retsuden 4 gameplay](docs/play_toukon4.png) |
| Slashout | ![Slashout title screen](docs/title_slasho.png) | ![Slashout gameplay](docs/play_slasho.png) |
| Spawn: In the Demon's Hand (Rev B) | ![Spawn: In the Demon's Hand (Rev B) title screen](docs/title_spawn.png) | ![Spawn: In the Demon's Hand (Rev B) gameplay](docs/play_spawn.png) |
| Toy Fighter | ![Toy Fighter title screen](docs/title_toyfight.png) | ![Toy Fighter gameplay](docs/play_toyfight.png) |
| Virtua NBA (USA) | ![Virtua NBA (USA) title screen](docs/title_virnba.png) | ![Virtua NBA (USA) gameplay](docs/play_virnba.png) |
| Virtua Striker 2 Ver. 2000 (Rev C) | ![Virtua Striker 2 Ver. 2000 (Rev C) title screen](docs/title_vs2_2k.png) | ![Virtua Striker 2 Ver. 2000 (Rev C) gameplay](docs/play_vs2_2k.png) |
| Virtua Tennis / Power Smash | ![Virtua Tennis / Power Smash title screen](docs/title_vtennis.png) | ![Virtua Tennis / Power Smash gameplay](docs/play_vtennis.png) |
| WWF Royal Rumble | ![WWF Royal Rumble title screen](docs/title_wwfroyal.png) | ![WWF Royal Rumble gameplay](docs/play_wwfroyal.png) |
| Zero Gunner 2 | ![Zero Gunner 2 title screen](docs/title_zerogu2.png) | ![Zero Gunner 2 gameplay](docs/play_zerogu2.png) |

## Status

The release's DV1 build ran the table's cartridge games, the preliminary one and a set of netboot games (34 in all) at
115.7 MHz on a MiSTer without a freeze, in 480i and in 480p, and the HDMI build the same 34 in 480p; the owner played
them on a MiSTercade v1 with the builds before it (the states above) and the HDMI build on an HDMI monitor. The netboot
games of the table's last two rows were tested on a MiSTer with the converter's earlier builds of the core.

* The whole board is in the FPGA: the SH-4 with its caches, FPU and peripherals; Holly's system block and DMA engines; the
  M2 ROM board with the 315-5881; the MIE (its Maple bus and the Z80 program the BIOS and some games upload) and a JVS I/O
  board with two players; the PowerVR2 as a lean tile renderer (sprites, 3D with depth per pixel, perspective-correct and
  bilinear-filtered textures); the AICA's ARM7 and 64 voices (its DSP effects are not in yet), its 8 MB sound memory in
  the SDRAM module.

**Speed patches in the MRAs** (since release 20261229): in 8 cartridge games (Puyo Puyo Da!, WWF Royal Rumble, Virtua
Striker 2 Ver. 2000, Virtua Tennis, Virtua NBA, Mobile Suit Gundam: Federation vs. Zeon, Power Stone 2 and Zero Gunner
2) and 51 netboot games, some of the games' hottest routines are rewritten to run faster on the core's CPU, with the
same results bit for bit. Each rewrite is checked against the game's own routine in an SH-4 interpreter on the game's
own data (many calls, with deliberately wrong versions caught), run in Flycast against the unpatched game (every
picture the same) and run on a MiSTer at 115.7 MHz, unpatched and patched, to measure the gain; many are the Atomiswave
core's rewrites of the library the two boards' games share. The netboot games get theirs from the converter (run it
once after updating). The MRAs patch the game as it is loaded; the romsets and the netboot zips are not changed.

### Which games it runs

* **Cartridges, of one type: the M2 ROM board**, from MAME 0.289's romsets, with or without the 315-5881 decryption chip,
  up to 284 MB. These are the games in the table above (and their clones). The other ROM boards' cartridges (M1, M4) and
  the GD-ROM games can't be loaded from MAME's sets.
* **Netboot images** (optional, for those who want to go that far): the decrypted game image a netboot setup loads into
  the DIMM board. They exist for the GD-ROM games and for the cartridge games of every ROM board (M1, M2 and M4), so
  through them the core runs many more games, up to 284 MB each. The converter script below turns them into games for
  the core. The core is made for the cartridge games of MAME's romsets; netboot is a bonus.
* **Not supported**: GD-ROM discs (CHDs) and the DIMM board itself, NAOMI 2, Chihiro and Triforce (also as netboot
  images), images over 284 MB, linked play over the communication board, the ROM board's serial chip, and games that
  need other controls than a joystick and buttons (wheels, light guns, mahjong panels, card readers...).

## Install

**Pick the build for your display.** Each release has two zips, one for each build; take one of them.

| | DV1 build | HDMI build |
|---|---|---|
| For | a 15 kHz CRT, a VGA monitor, a 31 kHz arcade monitor, a scaler (RetroTINK, OSSC) | an HDMI display only |
| Connection | direct video (DV1) from the HDMI port, or an I/O board's analogue output | HDMI, through MiSTer's scaler |
| Video | 480i or 240p at 15 kHz, or 480p at 31 kHz (the OSD's Scan rate) | 480p, scaled to the HDMI mode `MiSTer.ini` sets |
| Zip | `Naomi_MiSTer_DV1_<date>.zip` | `Naomi_MiSTer_HDMI_<date>.zip` |
| Core | `_Arcade/cores/NaomiDV1_<date>.rbf` | `_Arcade/cores/NaomiHDMI_<date>.rbf` |
| Games' MRAs | `_Arcade/_Naomi/_DV1/` (with `_alternatives/` and `_preliminary/`) | `_Arcade/_Naomi/_HDMI/` (the same) |
| Netboot games' MRAs (optional) | `_Arcade/_Naomi/_DV1/_netboot/` | `_Arcade/_Naomi/_HDMI/_netboot/` |
| `MiSTer.ini` | `direct_video=1` for direct video, in `[MiSTer]` or in a `[NaomiDV1]` section | `direct_video=0`: in a `[NaomiHDMI]` section if `[MiSTer]` has 1 |

**Don't install the HDMI build on a MiSTer that drives a CRT**, by direct video through an HDMI-to-VGA converter or by
an I/O board. It always puts out 480p, at 31 kHz or more, which a 15 kHz-only CRT can't show and which can damage some
older ones; its analogue output stays off. CRT, VGA, OSSC and RetroTINK users take the DV1 build, which has 480p too.

### Steps

1. An **SDRAM module** on the MiSTer (any size): both builds need it.
2. Unzip your build's zip (from the GitHub release) over the root of the SD card. It holds the core, the games' MRAs and
   the optional netboot converter in `Scripts/`. Delete older `NaomiDV1_*.rbf` or `NaomiHDMI_*.rbf` files from
   `_Arcade/cores/`, and use the MRAs of the same release as the core. (Up to release 20261224 there was only the DV1
   build, in `Naomi_MiSTer_<date>.zip`.)
3. Your MAME 0.289 romsets in `/media/fat/games/mame/`: `naomi.zip` (the BIOS) and the games' zips (merged or split
   sets). No ROMs are included.
4. `MiSTer.ini`, as in the table. The core's name, and so its `MiSTer.ini` section, is `NaomiDV1` or `NaomiHDMI` (since
   release 20261229; it was `Naomi` before).
5. Start a game from the Arcade menu, in `_Naomi/_DV1/` or `_Naomi/_HDMI/`. Loading takes a while: Main_MiSTer unpacks
   the game's ROM, then the BIOS shows its own screens. DV1 build: for 480p at 31 kHz set the OSD's **Scan rate** to
   31 kHz (OSD, below).
6. Netboot images (optional): see below. **After updating the core, run the converter of the same release once**, even
   with nothing new to convert: it writes your converted games' MRAs again, with the release's speed patches and
   per-game settings, and for the HDMI build too once it is installed.

### Both builds on one SD card

They can be installed side by side: each folder's games start their own build (`_DV1/` the DV1 build, `_HDMI/` the
HDMI build), and the two share each game's settings, button maps and high scores. Give each build its own
`direct_video` in its `MiSTer.ini` section, and start the HDMI build only with an HDMI display connected.

### From the repository instead

The DV1 build: `releases/NaomiDV1_<date>.rbf` to `/media/fat/_Arcade/cores/`, and the folder `mra/_DV1/` to
`/media/fat/_Arcade/_Naomi/_DV1/` (any folder of `_Arcade` whose name starts with `_` works). The HDMI build: the same
with `releases/NaomiHDMI_<date>.rbf` and the folder `mra/_HDMI/`, to `/media/fat/_Arcade/_Naomi/_HDMI/`. Keep the RBF's
name and date: MiSTer finds the core by the MRA's `<rbf>` name plus the date. The netboot converter is
`tools/naomi_rom/naomi_netboot_converter.sh`.

### Netboot images (optional)

Not needed for the games above. If you have NAOMI netboot images and want to play them,
`Scripts/naomi_netboot_converter.sh` turns NAOMI netboot images into games for this core:

1. Put your netboot images in `games/NAOMI/netboot/` on the SD card as they came (`.bin` or `.dat` files, or `.zip`,
   `.7z` or `.rar` archives holding them).
2. Run `naomi_netboot_converter` from the Scripts menu.

Each image is checked and stored as a zip in `games/mame/`, named `<prefix>_<set>_<crc>.zip`, for example
`nbnm_ggxx_ea505eb3.zip`: the prefix `nbnm` for a NAOMI game, `nbaw` for an Atomiswave game converted to the NAOMI or
`nbpt` for a game ported to the NAOMI; then MAME's set name for the game (for a game MAME doesn't have, and a port, its
name's first letters); then the image's CRC-32, so that two versions of a game get zips of their own. Its MRA goes in
`_Arcade/_Naomi/_DV1/_netboot/` (tested on a MiSTer) or `_Arcade/_Naomi/_DV1/_netboot/_preliminary/` (not tested yet),
next to the core's MRAs, and with the HDMI build installed (`NaomiHDMI_<date>.rbf` in `_Arcade/cores/`) in
`_Arcade/_Naomi/_HDMI/_netboot/` too. The original image is deleted once its zip is written and checked. The report is
`games/NAOMI/netboot/converter_report.txt`. It needs `naomi.zip` in `games/mame` too.
Some Atomiswave conversions (the "AWNAOMI" ones, game ID `ABC0`) look for their cartridge bank where this BIOS doesn't
keep it, and stop on a black screen after the NAOMI logo; the script patches those 4 bytes so they start. Zips it made
before get patched (and renamed for their new CRC) the next time it runs.
**After updating the core, run the converter of the same release once**, even with nothing new to convert: it makes the
MRAs of the games converted before again, with the release's speed patches, per-game settings (Elastic vblank, Audio
level) and button names.
Settings (folders, archive passwords) go in `naomi_netboot_converter.ini` next to the script: see the script's header.

## Controls

An 8-way joystick per player (players 1 and 2), up to six buttons, Start, Coin, and the board's Test and Service buttons.
Each MRA names the buttons its game uses and maps only those, with a default place on a pad (fighting games: punches on Y
and X, kicks on B and A; Marvel vs. Capcom 2's assists on L and R). Test and Service have no default place: map them in the
OSD's input mapping if you want the games' test menus (or use the OSD's **Service menu** line). Mars TV and Mirai Yosou
Studio use only the joystick and Start.

## Service menu (game settings)

The **Service menu** line in the OSD holds the board's Test button for a quarter of a second: the BIOS opens its test
menu (game settings, coin settings, input and screen tests, bookkeeping). The menu moves with Service and enters and leaves
with Test, so map both in the OSD's input mapping to use it.

## OSD

The two builds' menus differ only in their first lines, the video lines: the DV1 build's video mode, the HDMI build's
scaler. The rest is the same in both. Each game keeps its settings in one file that both builds share, so a line that
one build doesn't have keeps its setting for the other.

| DV1 build | HDMI build |
|---|---|
| **Scan rate** | **Aspect ratio** |
| **Video** | **Scale** |
| **480i fields** | |
| **480i flicker filter** | |
| Flip screen | Flip screen |
| Elastic vblank | Elastic vblank |
| CPU clock (overclock) | CPU clock (overclock) |
| Audio level | Audio level |
| Autosave NVRAM, Save NVRAM | Autosave NVRAM, Save NVRAM |
| Service menu | Service menu |
| Reset | Reset |

### Only in the DV1 build

* **Scan rate**: 15 kHz (the default) or 31 kHz. Choosing 31 kHz first shows a warning: 31 kHz is for VGA monitors,
  scalers (RetroTINK 4K, OSSC) and 31 kHz arcade monitors; a 15 kHz-only CRT shows no picture, and some older ones can
  be damaged. **Switch to 31 kHz** then switches, and the switch is kept only if the OSD is opened within 15 seconds (a
  countdown shows); otherwise the core goes back to 15 kHz by itself. Closing the OSD without switching leaves it at
  15 kHz. A game whose settings were saved at 31 kHz starts at 31 kHz.
* **Video**: at 15 kHz, 480i (the default) or 240p; at 31 kHz, 480p (greyed out: the only one).
* **480i fields** (normal or swapped) and **480i flicker filter** (the games' own vertical filter): greyed out unless
  480i.

### Only in the HDMI build

The HDMI build is always 480p, so it has none of the lines above.

* **Aspect ratio**: Original (4:3), Full Screen, or MiSTer's two custom ratios (`custom_aspect_ratio_1` and `_2` in
  `MiSTer.ini`).
* **Scale**: Normal, V-Integer, HV-Integer, Narrower HV-Integer or HV-Integer+.

### In both builds

* **Flip screen**: the picture turned 180 degrees, for cabinets with the monitor mounted the other way.
* **Elastic vblank** (Auto, On or Off, kept per game): Auto (the default) holds the vblank interrupt while a picture is
  still being sent, so a scene a little too slow costs a little time instead of a whole frame, except in the games it
  slows or makes stutter (Gun Survivor 2, Alien Front, Cleopatra Fortune Plus, Death Crimson OX, Kurukuru Chameleon,
  Radirgy Noa, Super Shanghai 2005, Psyvariar 2, and the Atomiswave conversions Metal Slug 6, Dirty Pigskin Football,
  NeoGeo Battle Coliseum and Sega Bass Fishing Challenge: their MRAs say so); On and Off force it, to try a game the
  other way.
* **CPU clock (overclock)**, a page of its own: **Clock** 73.6 MHz (No OC, safe: the default), 90 MHz (Min OC), 101 MHz
  (Avg OC) or 115.7 MHz (Max OC), kept per game; **Reset to apply**. Above 73.6 MHz the CPU runs faster than the FPGA
  design is verified for: games may hang, restart or show glitches, and then the clock is lowered for that game.
  Overclocking only raises the clock (no voltage) and should not harm the MiSTer, but it is at your own risk. **If a game
  hangs or restarts at a raised clock, switch the MiSTer off and on** before playing on: a failure at 115.7 MHz can leave
  the FPGA's way into memory stuck, and every core then stops at the BIOS's "MAIN MEMORY ERROR" until a power cycle.
* **Audio level**: Auto (the default), 0, -6, -12, -18, +6 or +12 dB, kept per game. Auto is -6 dB in the NAOMI games
  and -18 dB in the Atomiswave conversions, the Atomiswave core's own level (their MRAs say so). 0 dB is the level of
  the Flycast emulator, where some games' loudest sounds distort (Giga Wing 2, Heavy Metal: Geomatrix's announcer): the
  level is applied before the output's limit, so if a game still distorts, lower it. +6 and +12 dB are for quiet games;
  their loudest sounds may reach the limit.
* **Autosave NVRAM**, **Save NVRAM**: the backup memory and EEPROMs (settings, high scores, bookkeeping) to the SD card,
  as `config/nvram/<game>.nvm`; with Autosave on it is saved when the OSD is opened.
* **Service menu**: the board's test menu (game and coin settings, input tests, bookkeeping; Service menu, above).
* **Reset**.

## Timing

The SH-4 on a clock of its own: 73.6 MHz (810 MHz / 11; what timing analysis signs off), 90, 101.25 or 115.7 MHz (810 MHz /
9, 8 or 7), set while the machine is held in reset. The rest of the machine
at 81 MHz. The video: 640 pixels a line at 13.5 MHz, NTSC line timing (858 samples, 15.73 kHz): 480i at 59.94 fields a
second, or 240p at 60.05 Hz (each line the average of the game's two). At 31 kHz, and always in the HDMI build: 480p,
27 MHz, 858 samples a line (31.47 kHz) and 525 lines a frame (59.94 Hz), CEA-861's 480p line and frame lengths; the HDMI
build's picture goes through MiSTer's scaler.

## Build

Quartus Prime Lite 17.0.2 (MiSTer's toolchain): open `Naomi.qpf` or `quartus_sh --flow compile Naomi`. The release is the
DV1 build (`MISTER_DEBUG_NOHDMI`, set in `Naomi.qsf`), `NaomiDV1`, with the sound RAM in the SDRAM module (`AW_SND_SDRAM`,
set there too). The HDMI build, `NaomiHDMI`: `MISTER_DEBUG_NOHDMI` off and `AW_HDMI_ONLY` and `AW_NO_SHADOWMASK` on in
`Naomi.qsf` (both there, commented out), and `.DOWNSCALE("false")` after `.IHRES(1024)` in `sys/sys_top.v`'s scaler. The core fills 89% of the FPGA's logic and 96% of its RAM blocks, so the fitter's seed matters: the
release was placed with seed 3, the fitter told the clocks are tighter than they are (setup uncertainties it alone adds:
0.7 and 1.2 ns on the CPU clock, 0.3 and 0.5 ns on the system clock; the timing analysis then signs off against the real
clocks), and every new placement is first tried on all games at 115.7 MHz
on a MiSTer (`tools/board/`) before it is released. Naomi.qsf and Naomi.sdc carry these settings. The cartridge MRAs
of both builds (`mra/_DV1/`, `mra/_HDMI/`) are written by `python tools/naomi_rom/mknaomi.py mra mra` from MAME 0.289's
`naomi.cpp` sets and Flycast's keys and layouts.

## Simulation (Verilator 5 in WSL)

Each block has a bench of its own under `sim/`, against MAME or Flycast, and the whole machine runs from power-on (the
BIOS, a game's start-up and its first frames). How each part works and what was measured is in `docs/`: `naomi.md` (this
core: the address map, ROM board, MIE and JVS, the builds and board tests), `system.md`, `sh4.md`, `renderer2d.md`,
`aica.md`.

## Release

`python tools/release.py <build dir or RBF> <YYYYMMDDx> [--sta <summaries dir>]` copies a finished build into `releases/`
with its fitter and timing summaries (`--hdmi`: the HDMI build, `releases/NaomiHDMI_<date>.rbf`); `python tools/package.py`
writes one zip per build in the SD card structure (no ROMs): `dist/Naomi_MiSTer_DV1_<date>.zip` (`_Arcade/_Naomi/_DV1/`,
`_Arcade/cores/NaomiDV1_<date>.rbf`, `Scripts/`) and, when `releases/` has an HDMI build, `dist/Naomi_MiSTer_HDMI_<date>.zip`
(`_Arcade/_Naomi/_HDMI/` with the same MRAs asking for `NaomiHDMI`, `_Arcade/cores/NaomiHDMI_<date>.rbf`, `Scripts/`), each
named after its own core's date, and their checksums. Two zips, so that a CRT user never gets the HDMI build by accident.
Each zip's MRAs come from its own folder, `mra/_DV1/` or `mra/_HDMI/`; the two sets differ only in the `<rbf>` line, so
the file and set names (and with them each game's settings and NVRAM) are the same in both. `package.py` stops if an MRA
does not ask for its own build's core exactly once or if the sets differ in anything else.
`dist/` keeps only the latest release and is not in the repository: attach the zips to the GitHub release.

## Credits

* **The [Atomiswave core](https://github.com/decoryah/Arcade-Atomiswave_MiSTer)**: this core derives from its work (the
  SH-4, the PowerVR2 renderer, the AICA, the DDR3 memory system, the board test tools).
* **MAME** (the NAOMI driver `naomi.cpp` by Samuele Zannoli, R. Belmont, ElSemi, David Haywood, Angelo Salese, Olivier
  Galibert and MetalliC; the PowerVR2 by Olivier Galibert; the AICA by ElSemi, Deunan Knute and R. Belmont; BSD-3-Clause):
  the hardware knowledge, the ROM sets' layout and a reference for every comparison.
* **Andreas Naive**: the 315-5881's decryption (MAME's `315-5881_crypt.cpp`), which the core's ROM board follows.
* **Flycast**: the reference the SH-4 (its recorded instruction traces, replayed through the core), the MIE and the AICA
  were checked against; the games' keys and ROM layouts (`naomi_roms.cpp`) and the MIE EEPROM's settings record.
* **ika-musume**: [HS3](https://github.com/ika-musume/HS3), the SH-3 core the SH-4 is built on (BSD-2-Clause).
* **Stefanos Kornilios Mitsis Poiitidis (skmp)**: his model of the SH-4's FIPR and FTRV, measured on a Dreamcast
  (`sh4_fpu_approx.h`, MIT), which the core's vector unit computes bit for bit.
* **The MiSTer framework** (Sorgelig and contributors); the DDR3 arbiter and the scan-out's line fetching follow the
  owner's Gaelco 3D core.

## Licence

GPL-3.0-or-later (`LICENSE`); the SH-4's HS3-derived files BSD-2-Clause (`rtl/sh4/LICENSE.HS3`), the FIPR / FTRV model
MIT.
