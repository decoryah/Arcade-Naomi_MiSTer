# NAOMI: a sibling core of the Atomiswave one

Written 2026-11-29 (first version 2026-11-28, from Flycast alone), for the NAOMI core on the `naomi` branch. The
sources: Flycast's NAOMI code (`core/hw/naomi`, `core/hw/maple/maple_jvs.cpp`, `core/hw/holly/sb_mem.cpp`,
`core/hw/sh4/modules/bsc.cpp`, `core/emulator.cpp`, the commit in `ref/README.md`), MAME 0.289's `-listxml` for the
sets, their boards and devices (the binary named in `ref/README.md`; MAME's NAOMI sources are not in `ref/`), the
headers of the owner's cartridge dumps (read on the PC, not copied), and a run of MAME 0.289 on Capcom vs. SNK with
`-log` (the cartridge DMAs it logs). Which games are 2D is general knowledge, not from any source.

## What is shared and what differs

The SH-4, Holly (system block, DMA engines, Maple, PowerVR2) and the AICA are the Atomiswave's parts at the
Atomiswave's clocks (SH-4 200 MHz, Holly and the PowerVR2 100 MHz, the AICA's ARM 22.6 MHz): the Atomiswave is a
NAOMI with a different cartridge slot, smaller memories and its own I/O. So the NAOMI core is the Atomiswave core with
these parts changed:

| | Atomiswave | NAOMI |
|---|---|---|
| Main RAM | 16 MB | 32 MB at 0C000000-0DFFFFFF (Capcom vs. SNK DMAs into 0DF80000 in MAME's run) |
| Video RAM | 8 MB | 16 MB (64-bit path 04000000-04FFFFFF, 32-bit path 05000000-05FFFFFF) |
| Sound RAM | 2 MB | 8 MB at 00800000-00FFFFFF (the ARM's 000000-7FFFFF) |
| BIOS | 128 KB flash at 0, writable | 2 MB mask ROM at 0-1FFFFF, one image per region |
| Backup memory | 128 KB SRAM at 00200000 | 32 KB battery SRAM at 00200000-00207FFF |
| 00600000-006007FF | the Atomiswave's I/O registers | nothing (the Dreamcast's modem area) |
| 005F7000-005F70FF | the Atomiswave cartridge's registers | the NAOMI ROM board's registers (below) |
| Inputs | Atomiswave controllers on Maple | the MIE (315-6146, a Z80 with firmware the BIOS uploads) on Maple port A; JVS I/O board 837-13551 behind it |
| Settings | in the backup SRAM | the MIE's 128-byte serial EEPROM (93C46), read and written over Maple |
| Serial ID chips | one on the cartridge, not modelled | X76F100 on the main board (SH-4 port A) and on the ROM board (board registers) |
| Cartridge | one board, one cipher | M1, M2, M4 boards; GD-ROM through the DIMM board |
| Cartridge DMA | 27 CPU cycles a byte in Flycast | 10 (about 20 MB/s) |
| Video out | 31 kHz 640 × 480 | 31 kHz 640 × 480 by default; 15 kHz interlaced when the MIE's DIP switch says so |

All memories are in DDR3 already, so the larger sizes are a matter of address widths and a new DDR3 layout.

### The SH-4's address map

Area 0 (00000000-03FFFFFF, mirrored in P1/P2), as `sb_mem.cpp` decodes it for NAOMI:

| Address | What |
|---|---|
| 00000000-001FFFFF | BIOS ROM (writes ignored) |
| 00200000-00207FFF | backup SRAM (32 KB); 00208000-003FFFFF nothing |
| 005F6800-005F69FF, 005F6C00-005F6CFF, 005F7400-005F7CFF | Holly's system block, Maple, G1, G2, PVR interface: as the Atomiswave |
| 005F7000-005F70FF | the ROM board |
| 005F8000-005F9FFF | the PowerVR2's registers |
| 00600000-006FFFFF | nothing |
| 00700000-00707FFF, 00710000-0071000B | AICA registers, AICA RTC |
| 00800000-00FFFFFF | sound RAM (8 MB) |
| 01000000-01FFFFFF | G2 external devices (a printer at 01010000 on some boards): nothing for these games |
| 02000000-03FFFFFF | mirror of 00000000-01FFFFFF without BIOS and SRAM |

Area 1 is video memory (16 MB), area 3 main RAM (32 MB), area 4 the tile accelerator, as on the Atomiswave.

### The ROM board's registers (005F7000)

| Address | Name | For a cartridge |
|---|---|---|
| 5F7000, 5F7004 | ROM_OFFSETH, L | PIO offset (bits 30:0, H holds 30:16); bit 15 of H is auto-increment |
| 5F7008 | ROM_DATA | 16-bit PIO read, +2 with auto-increment; past the end FFFF. Writes go to the protection channel |
| 5F700C, 5F7010 | DMA_OFFSETH, L | DMA offset (bits 30:0) |
| 5F7014 | DMA_COUNT | kept and read back; the length is SB_GDLEN |
| 5F7018 to 5F7028 | COMM_* | communication board: idle values |
| 5F703C to 5F704C | DIMM_* | no DIMM board: FFFF, status 7FFF. The BIOS reads 5F703C 316 times at boot in MAME's run of Capcom vs. SNK |
| 5F7050 to 5F7074, 5F70C4 | MBOARD_* | no multiboard: offset and data read 1, the rest FFFF |
| 5F7068 | LED | ignored |
| 5F7078, 5F707C | BOARDID_WRITE, READ | the ROM board's X76F100: SDA bit 0, SCL 1, CS 2, RST 3 out; SDA in at bit 15 |

The DMA is the GD-ROM one (SB_GDSTAR, GDLEN, GDDIR, GDEN, GDST; interrupt bit 14), as on the Atomiswave. The DMA
reads the cartridge from DMA_OFFSET on, which advances with it.
SB_GDSTAR need not be main RAM: Capcom vs. SNK streams its music from the cartridge straight into sound RAM (MAME, the
register read every frame: from the music's start 8 KB at a time to 0x00FCFE00, 0x00FD3E40, 0x00FD1E00, 0x00FD5E40,
about every 0.4 s; a stereo pair of long-stream ADPCM voices plays them, direct out, no DSP). Before build `f` the
core wrote every chunk to main RAM at the same offset: no music, and 32 KB of the game's main RAM overwritten at each
refill. `naomi_cart.sv` now maps the destination as Holly's other DMAs do (`aw_pkg::ddr_map`: main RAM, video memory,
sound RAM; elsewhere the chunk is dropped); `sim/holly/tb_ncart.cpp` sends a quarter of its DMAs to sound RAM and
video memory.

## The BIOS (`naomi.zip`)

`naomi.zip` (MAME 0.289, 10 MB) holds 29 BIOS images, the MIE's EEPROM default and the main board's X76F100 default:

| File | What |
|---|---|
| `epr-21576h.ic27` (and g, e, d, c, b, a, none) | Japan, 2 MB; MAME's first, so its default |
| `epr-21577h.ic27` (g, e, d, a) | USA |
| `epr-21578h.ic27` (g, f, e, d, a) | Export |
| `epr-21579d.ic27`, `epr-21579.ic27` | Korea |
| `epr-21580a.ic27` | Australia |
| development BIOSes, `epr-21576h_multi.ic27` (a region hack) | not used |
| `main_eeprom.bin` (128 bytes, CRC fea29cbb) | the 93C46 a main board carries in the X76F100's place (port A bit 0 says which), the board's serial number as 16-bit words: not used here |
| `x76f100_eeprom.bin` (132 bytes, CRC 3ea24b6a) | the main board's X76F100 |
| `315-6188.ic31` | the main board's Altera configuration: not needed |

The BIOS is a plain ROM: nothing in it is written. The region is the BIOS image's, so the menu text and the game's
language follow the file the MRA picks. All three wanted cartridge games accept every region (header byte 428 FF).
The BIOS copies the cartridge header to 0C01F400, checks it (region, players, 31 or 15 kHz against the MIE's DIP
switch, orientation, and, if byte 42C is 1, the ROM board's serial chip), then copies the game's code with the ROM
board's DMA (up to eight entries at 360: ROM offset, RAM address, length) and jumps to the entry point at 420.

`naomigd.zip` (the GD-ROM sets' parent) holds nine of the same BIOS images and the two EEPROM files; the GD-ROM
games also need their CHD and the DIMM board's PIC key (in the game's zip).

## Backup memory and EEPROMs

| Memory | Where | Holds | Initial contents |
|---|---|---|---|
| 32 KB SRAM | 00200000 | game data (scores, records) | anything: the BIOS and games check it |
| MIE EEPROM, 128 bytes | over Maple (MIE command 86, subcommands 03 read, 0B write) | the BIOS's settings twice with a CRC, then the game's | blank (FF): MAME starts it so; Flycast instead builds one from the header's coin settings when it has none |
| Main board X76F100 | SH-4 port A (PDTRA): write bit 2 SCL, 3 SDA, 4 RST, 5 CS; read SDA at bit 3, bit 0 = 1 (X76F100, not a 93C46) | the board's serial number | `x76f100_eeprom.bin` |
| ROM board X76F100 | BOARDID_WRITE / READ | the cartridge's serial number | the game's dump if MAME has one (`mvsc2u`: `sflash.ic37`); none of the three games checks it (header 42C = 0) |

The X76F100 is a serial flash with a reset answer, a read and a write password and 112 bytes, spoken to bit by bit
(Flycast's `x76f100.cpp`). The 132-byte files are its whole contents, answer and passwords included.

From build `i` the SRAM is kept on the SD card as the Atomiswave core keeps its own (`aw_nvram.sv`, from release
`ai`): the MRA's `<nvram index="4" size="32768"/>` is `config/nvram/<MRA name>.nvm`. A game's load clears the SRAM
first (the last game's data must not stay: before build `d` it did), then Main_MiSTer sends the saved file if there is
one; the core asks for the SRAM back when the OSD opens after the game wrote it (OSD: Autosave NVRAM On, the default)
and on Save NVRAM. The loader clears the OC RAM and the M2 board's RAM itself, after video memory. The MIE's EEPROM
(the BIOS's settings and some games') still starts from the header's copy at every load.

So on a first start (no saved file) a game finds no settings of its own. Guilty Gear X then shows "EEPROM ID or Version Err" (only when
the MIE EEPROM is blank, as in MAME) and "BACKUPRAM ID Err ... Press any key To Start Default Setting" (its ID,
E5E6E7E8, is at SRAM offset 0x218): any button passes each page, and MAME shows both the same way on a first start
(a press of 0.1 to 0.2 s is enough there; the second page takes about 3 s to write its defaults). With the SRAM saved
(build `i` on), the page should come only once: open the OSD after it (or Save NVRAM) so that the core saves it.

## Inputs: the MIE and the JVS I/O board

The BIOS and the games talk to one Maple device on port A, the MIE. Ports B to D answer nothing. Its commands
(Flycast's `BaseMIE` and `MIEImpl`; command and reply codes are Maple frame codes):

| Command | Answer |
|---|---|
| 01 device request | FD, "unknown command" (the real MIE; it never answers 05) |
| 02 all status | the MIE's device status (06) |
| 03 reset, 04 kill | 07 |
| 82 get ID | two 83 frames: "315-6149    COPYRIGHT SEGA ENTERPRISES CO,LTD.  1998" |
| 84 self test | 85 and a zero word |
| 80 upload firmware | the BIOS sends the MIE's Z80 program 24 or 28 bytes a frame (address in bytes 2-3) and wants the sum of the frame's first 28 bytes back (80, one word); then a 07 frame; the last frame has FF in byte 1 and gets only 07. The program itself can be thrown away |
| 86 JVS command, subcommand in its first byte | no data: 64 words of the MIE's memory; 31: the DIP switches (in(5) bit 0 = 1: 31 kHz, F9); 03 / 0B: EEPROM read / write; 01: status, 02 and "6149"; 13: store a request to repeat; 17, 19, 21: send a JVS packet (without, with repeat); 27: several packets; 15: receive the answers; 33, 35: receive then send (the receive is the answer). Answers are 87 frames: the subcommand + 1, the channel, the sense line, then the JVS answer bytes |

Behind it, the JVS I/O board (837-13551: "SEGA ENTERPRISES,LTD.;I/O BD JVS;837-13551") answers the
JVS packets (E0, node, length, commands, checksum): F0 reset, F1 set address, 10 ID, 11 to 13 revisions, 14 the
feature list (2 players, 13 switches each, 2 coin slots, 8 analogue channels, 6 driver outputs), 15 the main board's
ID, 20 read switches (a system byte with test and tilt, then two bytes a player: start, service, up, down, left, right,
buttons 1 to 6 and more), 21 read coins, 22 read analogue (centred), 30 decrement coins, 32 outputs. Every answer
starts with status 01 and each command's report byte 01.

In MAME both are real processors running their own firmware (the MIE's Z80 with `315-6146.bin`, the I/O board's
TMP90PH44 with its `sp5001` ROMs); Flycast answers in C++. The core answers in logic (`naomi_mie.sv`, from
`tools/naomi_mie/mie.c`): the protocol is small and fixed, and the Z80 program the BIOS uploads is not needed.

**A small engine (2026-12-06).** `naomi_mie.sv` was a sequencer of 84 states (863 ALMs, 788 registers in the core's
build); it is now an engine that runs a program, one instruction a clock: A (16 bits), 32 registers in an MLAB, a carry
flag, a loop count, one address for every byte it reads (the frame, its RAM, the EEPROM, the inputs) and one for every
byte it writes (the answer, a channel's answers, its RAM, the EEPROM). `tools/naomi_mie/mkrom.py` assembles the
program (927 instructions of 1,024, its listing in the RTL) into a block RAM; the long strings sit in the corners of the
RAM that holds the channels' answers and node 1's stored request. Out of context (`sim/holly/ooc/naomi_mie_ooc.*`, the
frame, answer and EEPROM block RAMs around it as in `naomi_maple.sv`): 325 ALUTs and 87 registers after synthesis (the
sequencer 1,605 and 699), three block RAMs as before (the program two, the RAM one). Answers are byte for byte as
before (`tb_mie`: 8 million frames); the engine takes longer: at most 1,968 clocks a frame on the bench's frames (1.2
million; the sequencer 1,021), 112 on average (70), at most 7.3% of the frame's bus time (3.2%). `naomi_maple.sv`
counts the bus's time after the answers, so the DMA ends that much later. A reset now also empties every channel's
collected answers, as `mie.c` starts (the sequencer kept them).

**As the real ones answer (2026-12-03).** `mie.c` was Flycast's model; Toukon Retsuden 4 (its JVS setup reads leftover
bytes of a reply buffer, see "More cartridge games") needs the replies' lengths and bytes as the real chips give them.
MAME runs the real firmware: `work/mame/maple/maplelog.lua` logged every Maple frame and answer of seven games
(Toukon 4, Capcom vs. SNK, MvC2, Guilty Gear X, Puyo Puyo Da!, Power Stone 2, Gundam), `replay.c` puts the requests
through `mie.c` (MAME's 15 kHz DIP byte FE and its unconnected analogue values given to it). What changed from
Flycast's model: 86 without data answers 64 words of the MIE's memory (the same in every game); 86 01 two words, 02
and "6149"; Maple 01 FD; a receive's second word 00 FF in(5) FF, its length (19 + bytes) / 4 + 1 words, exactly what
is sent (Flycast's formula announced a word more than it sent); the collected answer's node is where the packet went
(FF when broadcast); the sense line 8E while the board has its address, 8C while not (a reset taking effect at the next
packet that is not a reset; Flycast: always 8E), in 13's answer too; 33 and 35 answer their receive only (with nothing
collected yet: 16 and the node); a send with repeat keeps the stored request repeating, so a receive with nothing
collected gets its fresh answer (Capcom vs. SNK polls 86 15 alone); the I/O board's F1 answer E0 00 03 01 01 05
(Flycast adds a 05) and its ID without " ;Ver1.00;98/10". Of each game's 56 to 5,254 frames, 32 to 55 still differ,
all where the real MIE is busy (the BIOS uploading its program: 80 and 01 answered later or "send again"), MAME's
saved EEPROM, or a frame MAME's MIE had not answered yet. `naomi_mie.sv` follows: its ROM 1,024 entries (the 64
words), five variables more, the sense and repeat state; `tb_mie` compares it with `mie.c` as before, now also each
channel's repeat flag and the address state.

## ROM boards

| Board | Normal reads | Protection channel | Per game |
|---|---|---|---|
| M2 | plain ROM; when the PIO offset's bit 29 is clear, a 4 MB address mode (offset bits 26:22 move up one: `(o & 0x103fffff) \| ((o & 0x07c00000) << 1)`) | offset bit 30 set: writes at 1FFF8, 1FFFA, 1FFFC set the source address and a subkey; a read at 1FFFE returns the next 16 bits through the 315-5881: two 4-round Feistel functions with a key schedule from a 32-bit key, then a Huffman and line-copy decompressor; source in the ROM or in a 64 KB RAM written through 20000 | a 32-bit key |
| M1 | PIO plain; DMA with offset bit 29 clear is XOR-and-shuffle decrypted and decompressed (a 111-byte dictionary, 2 to 3 bit codes) | the same | a 32-bit key |
| M4 | everything is enciphered when offset bit 30 is set: a 16-bit block cipher of two rounds (four 4-bit S-boxes), chained, restarting every 16 words; also an ID at offset 34 and a flash CFI query | | a 16-bit ID and a 2 KB dump of the board's PIC |
| GD-ROM | the game file is DES-decrypted with the PIC's key into the DIMM board's RAM, then read as a flat ROM; the DIMM board has a command and status protocol | | the PIC dump and the CHD |

The header is at ROM offset 0 ("NAOMI", then the maker and the title); an M2 cartridge whose first title is empty
has it at 800000. Header word 138 (ROM mode) non-zero means the BIOS reads with offset bit 29 set, that is not in the
4 MB mode: all three wanted games have 1 there.

A netboot image runs on the DIMM board, which has no 4 MB mode. The netboot converter's .mras set bit 0 of the header
page's flags word (DDR3 0x24000004) for that, and the core then reads every offset as it is, bit 29 or not (2026-12-05).
The Ikaruga port (a Dreamcast disc made to boot from a NAOMI netboot image) needs it: its GD-ROM layer writes the PIO
offset as `(o >> 16 & 0x1FFF) | 0x8000`, with bit 29 always clear, so in the 4 MB mode its reads past 4 MB came from
the wrong place and the board drew nothing. Flycast runs a loose .bin as a plain cartridge, without the mode, which is
why the port runs there. Older .mras (flags 0) keep the 4 MB mode: run the converter again for the new ones.

Cartridge images are laid out as MAME's `rom_board` region: the program ROM (EPR, 4 MB) at 0, the gap to 800000 filled
with FF, then the mask ROMs (MPR) at their offsets. The largest M2 images are 256 MB; M4 goes to 388 MB.

## Video output and the clock

The NAOMI drives a 31 kHz monitor by default: the BIOS and these games program the PowerVR2 for 640 × 480
progressive, as the Atomiswave's games do. With the MIE's monitor DIP switch at 15 kHz the BIOS sets an interlaced
NTSC mode instead, and the BIOS compares the switch with the header's byte 42A (0 = 31 kHz in all three wanted games;
what it does on a mismatch was not looked at). So the core keeps the switch at 31 kHz and makes its 480i or 240p from the 640 × 480 frames, exactly as the
Atomiswave core does; the DV1 build and the HDMI scaler option are unchanged.

The CPU clock is the Atomiswave core's question: these games were written for a 200 MHz SH-4 issuing two
instructions a clock, the core's SH-4 runs at 73.6 to 115.7 MHz at about 1.4 to 1.9 clocks an instruction. Guilty Gear
X is the game Guilty Gear X ver. 1.5 on the Atomiswave grew from, which the core runs at full speed in its attract
loop and 80-90% in its demo at 115.7 MHz (`core.md`, build `p`); Capcom vs. SNK and Marvel vs. Capcom 2 are expected
to be of the same order, MvC2's polygon backgrounds being heavier on the renderer. Not measured yet.

## The wanted games

MAME 0.289 sets (`-listfull`, `-listxml`); size is the `rom_board` region:

| Game | Set (zip) | Board | Image | Key | Header | Picture |
|---|---|---|---|---|---|---|
| Capcom vs. SNK: Millennium Fight 2000 (Rev C) | `capsnk` (`capsnk.zip`) | M2 | 116 MB (EPR 4 MB, 7 × 16 MB) | none | "CAPCOM VS SNK", ID BBT0, code 2 MB from 1000 to 0C021000 | 2D sprites, some polygon backgrounds |
| Capcom vs. SNK (Rev A, and the first version) | `capsnka`, `capsnkb` (clones, in `capsnk.zip`) | M2 | 116 MB | none | | |
| Guilty Gear X | `ggx` (`ggx.zip`) | M2 | 116 MB (EPR 4 MB, 14 × 8 MB) | 00076110 | "GUILTY GEAR X V1.00", ID BCA0, code 768 KB from 0 to 0C020000 | 2D |
| Marvel vs. Capcom 2 (USA, Rev A) | `mvsc2u` (clone, in `mvsc2.zip` as `mvsc2u/`) | M2 | 116 MB (EPR 4 MB, 14 × 8 MB, its own EPR `epr-23062a.ic22`) | 0002C840 | "MARVEL VS CAPCOM2", ID BBG0, code 2.3 MB from 1000 | 2D sprites, 3D backgrounds |
| Marvel vs. Capcom 2 (Export, Korea, Rev A) | `mvsc2` (`mvsc2.zip`) | M1 | 136 MB | C18B6E7C | the same | |
| Puyo Puyo Da! (Japan) | `puyoda` (`puyoda.zip`) | M2 | 168 MB (EPR 4 MB, 20 × 8 MB) | 000ACD40 | Japan BIOS | 2D |
| Puyo Puyo Fever (prototype; the released game) | `puyofevp`; `puyofev` | M1; GD-ROM | | | | not possible yet |
| Guilty Gear XX, #Reload, Slash, Accent Core | `ggxx`, `ggxxrl` / `ggxxrlo`, `ggxxsla`, `ggxxac` | GD-ROM (GDL-0011, 0019A / 0019, 0033A, 0041) | CHD | PIC | | 2D |
| Capcom vs. SNK 2 (USA; Japan) | `cvs2`, `cvs2mf` | GD-ROM (GDL-0008, 0007A) | CHD | PIC | | 2D |
| Capcom vs. SNK Pro | `cvsgd` | GD-ROM (GDL-0004) | CHD | PIC | | 2D |

The key is what MAME and Flycast feed the 315-5881. None of the three headers asks for the ROM board's serial chip.
The owner's MAME 0.289 CHD folder has none of the GD-ROM images.

So the cartridge games are Guilty Gear X, Capcom vs. SNK and Marvel vs. Capcom 2; every later Guilty Gear and Capcom
vs. SNK 2 are GD-ROM. The GD-ROM route is much harder: the DIMM board (its RAM, command protocol and DES decryption,
or a converted image made on the PC and served as a flat ROM, which Main_MiSTer cannot make from a CHD) and games of
200-500 MB, beside the core's 512 MB of DDR3.

### The first target: Capcom vs. SNK (`capsnk`)

- **An M2 cartridge without a key**: neither MAME nor Flycast has a 315-5881 key for it, so it does not use the
  protection channel, and its M2 board is a plain ROM behind PIO and DMA. Guilty Gear X and MvC2 (`mvsc2u`) have keys:
  they need the 315-5881's cipher and decompressor in the ROM board first (that they actually read through it is
  assumed from the keys, not yet traced).
- **One of the owner's wanted games**, a 2D fighter like those the Atomiswave core already runs.
- **Nothing else unusual in its header**: every region, two players, 31 kHz, horizontal, no serial check.

Then Marvel vs. Capcom 2 (`mvsc2u`) and Guilty Gear X, which share the 315-5881; MvC2's Export set (`mvsc2`, M1) is
not needed once `mvsc2u` runs.

### More cartridge games (2026-12-02)

What else the core can take as built (an M2 cartridge, with or without the 315-5881, up to 284 MB; no ROM board
serial chip; two players on the JVS I/O board's switches, no analogue inputs), from all 314 sets of MAME 0.289's
`naomi.cpp` (`-listxml`: the `rom_board` device and region, the controls, the screen; `work/mramore`): 143 M2 sets,
20 M1, 27 M4, 115 GD-ROM, 2 plain. The first survey left out the 3D games (Power Stone, Dead or Alive 2, Virtua
Tennis, Cannon Spike, Project Justice, Spawn, Heavy Metal Geomatrix), from `renderer2d.md`'s first list of what the
renderer lacks: **wrong**, the renderer has had per-pixel depth and perspective-correct textures since the Atomiswave
core's 3D games (`renderer2d.md`, item 5), as Zero Gunner 2's 3D city shows. What it still lacks for 3D: modifier
volumes (shadows), mip levels, render to texture; translucent primitives sorted by their first corner's depth; and
speed (heavy 3D frames take more than a field). So the M2 3D games with joystick and buttons are candidates too; the
rest need other controls (wheels and pedals, light guns, a mahjong panel, a keyboard, card readers, maracas). New
MRAs (`mknaomi.py`, keys from Flycast's `naomi_roms.cpp`, both checked against images built from the owner's sets):

| Game | Set | Board | Image | Key | Header | Picture |
|---|---|---|---|---|---|---|
| Giga Wing 2 | `gwing2` | M2 | 88 MB (EPR 2 MB, loaded twice as Flycast does; 5 × 16 MB) | 000B25D0 | "GIGAWING2 JAPAN", every region (428 FF), no serial chip (42C 00) | 2D sprites over polygon backgrounds, as MvC2. Boots on the board (build `n2`, 101 MHz): its title, INSERT COIN |
| Zero Gunner 2 | `zerogu2` | M2 | 88 MB (EPR 4 MB, 5 × 16 MB) | 0007C010 | every region, no serial chip | polygons throughout. Boots on the board (`n2`, 101 MHz): its attract, the ranking over a 3D city that looks right in the pictures; play not tried |

The 3D games with a joystick and buttons (2026-12-02; `work/mramore/gen.py` wrote their `mknaomi.py` entries from
Flycast's layouts and keys, the BIOS from each header's regions byte, the buttons from Flycast's input names). Every
part's name and CRC is MAME's and every MAME part is used; each `.mra` writes what an image built from the owner's sets
holds. Flycast's list had two slips, corrected from MAME: Nittere Shiki's 2 MB EPR listed as 4 MB (loaded twice here,
as Giga Wing 2's) and its rom13 to rom18 all named `rom11.ic11s`. Expect missing shadows (no modifier volumes) and
slowdown in heavy scenes.

On the board (2026-12-02, build `n2` at 101 MHz, each loaded once and pictured from the frame buffer after about three
minutes: `work/check_19.sh`, `work/board/naomi_19_games_sheet.png`): **15 reach their attract or demo** with their 3D
drawn as it should look in the pictures: Cosmic Smash, Cannon Spike (its demo), Dead or Alive 2 Millennium, Giant Gram
2, Heavy Metal: Geomatrix, Project Justice, Power Stone 2, Slashout, Spawn, Toy Fighter, Virtua Tennis, Virtua NBA,
Virtua Striker 2 Ver. 2000, Mars TV, Nittere Shiki. Four do not, main RAM changing in all four:

- **Mobile Suit Gundam: Federation vs. Zeon**: the BIOS stopped at "CAUTION 51 GAME ASSIGNMENTS ARE INCORRECT" (MAME
  shows the same). Its header allows one player (byte 429 = 01) and a blank MIE EEPROM gets the BIOS's 2-player
  default. **Fixed** (2026-12-02): every `.mra`'s header page now carries the MIE EEPROM with the BIOS's settings
  record made for the game, as Flycast does (`mknaomi.py`'s `EEPROM_INFO` and `mie_eeprom`; the record's CRC as
  Flycast's `eeprom_crc`, checked against four EEPROMs MAME's BIOS wrote). Gundam then runs its attract on the board;
  Capcom vs. SNK, MvC2, Guilty Gear X, Puyo Puyo Da!, Giga Wing 2 and Dead or Alive 2 run as before with it.
- **Power Stone**: loads (its program is in main RAM as in the cartridge) and runs, but never starts a render. (The
  dbg1 build's register log, `work/board/dbg_pstone`, was the BIOS's own JVS init, not the game: found 2026-12-04.)
  The game uploads its own MIE program (Flycast's "CT" one, its crazy_mode) and talks JVS through it; the MIE here
  ignored it, the game found no I/O board and started over. Fixed in cc13fbb (the program recognised by its byte
  sum, `work/pstone1`). On the owner's MiSTercade v1 with `s8` (2026-12-04): Power Stone runs, no glitches, also at
  115.7 MHz (its demo a little slow).
- **Toukon Retsuden 4**: the game's own "I/O BOARD ERROR" (the dbg1 build's picture; with build n2 the screen was
  black at the moment taken). Its Maple traffic (`work/mramore/maple_rd.py` reading the game's Maple DMA lists in
  main RAM): the MIE's answers seen so far are Flycast's (status, the EEPROM write, the JVS reset, set address and
  receive); command 09 (GET_CONDITION) gets "unknown command" (FD), as from Flycast's MIE and MAME's.
  **Found (2026-12-03)**: the error is shown while a flag at 0C2ED7C0 (the number of JVS boards) is 0. The game sets it
  from 8C091848, its JVS bus setup: resets, then for each address "set address" (F1) and a receive, after which it
  checks bytes 17-25 of the Maple library's last reply buffer (8C0902BE: the port record at 0C3D370C, its +8, plus
  21): the sense 8E, byte 3 zero, a length, status 01. Up to three tries (8C091D90). It checks too early: the last
  reply is the "sent" answer to the F1 packet (2 words), so those bytes are what an earlier, longer reply left in that
  buffer (the Maple lists alternate between two). In MAME (`work/mame/maple/watch.lua`, frame by frame) the first try
  finds the EEPROM read there and fails, the second finds the previous try's receive reply and passes (flag 1 at 20 s).
  On the core the replies' lengths differ from the real MIE's, so other leftovers sit there (a DIP switch reply on the
  board: 00 where 8E is wanted) and every try fails.
  **2026-12-04:** Toukon also uploads its own MIE program every start (8C0AF96C-8C0B195C to Z80 8010, 341 frames;
  XXH32 22aa92d9, none of Flycast's; byte sum 0AA9F5, not Power Stone's 06F641), but one that keeps the normal answer
  layout (MAME runs it: a received answer with its node byte, sense 8C/8E), so recognising it changes nothing. What
  differs is timing: the real MIE and I/O board answer slowly (some frames no answer, some FC, busy), the core's within
  microseconds, so other replies land in the buffer the check reads. Next: an interpreter trace of the setup (14-20
  s), the lists the library starts (8C0C86A0) and their reply blocks, replayed through mie.c with both buffers and
  MAME's delays or busy answers, to find which makes bytes 21-29 pass (`work/toukon4`, `fwhash.py`).
  **2026-12-05: the Maple bus's time.** Flycast (the awprof build) runs Toukon past the check to the namco logo at
  40 s (`work/toukon4/fc_sheet.png`); made to end its Maple DMA at once, as the core did (`AWPROF_MAPLEFAST`, a patch
  to its maple_if.cpp), it shows I/O BOARD ERROR as the core does (`fast_sheet.png`). Flycast answers at once too but
  writes the answers to main RAM, clears SB_MDST and raises the end interrupt only after the bus's time (2 Mbit/s
  out, 740 kbit/s back). The core now does the same (e1e4083, `naomi_maple.sv`; `sim/holly/run_maple.sh`). Not yet
  on the board.
  **2026-12-15: the bus's time an OSD option** (94c9527: `Maple bus (speed-up)`, Bus time Real, 1/4 or 1/16;
  `naomi_maple.sv`'s `fast`, the wait counted down 1, 4 or 16 a clock). Many games wait for the bus after every
  picture: the NAOMI library polls SB_MDST (ZG2 0C03F5FE) about 120,000 times, 1.5 ms a picture. In Flycast with
  the bus's time divided (`AWPROF_MAPLEDIV`) Toukon passes its I/O board check divided by 1 and 4 with the SH-4 at
  74, 116 and 200 MHz (8 too at 200), and stops at I/O BOARD ERROR from 8 at 116 and 74 MHz (16 at 200). So Real
  (the default) or 1/4 for it. `run_maple.sh` (`FAST=0..2`) gave the same answers at all three; the DMA ended at
  clock 49,228, 12,508 and 3,328. **Removed** (the owner, 2026-12-16): the board's pass over ten games showed 0 to
  about 4% in heavy scenes. The bus's time is Real again, as before 94c9527 (`fast`, its 1/4/16 step and `FAST`
  gone); OSD bits 18:17 are unused, so a game's saved 1/4 or 1/16 is ignored (a later option on those bits would
  find the old values in the CFGs).
  MAME runs the real MIE and I/O board firmware: `work/mame/maple/maplelog.lua` logs every Maple frame and answer
  (Toukon, Capcom vs. SNK, MvC2, Guilty Gear X, Puyo Puyo Da!, Power Stone 2, Gundam), `replay.c` puts the
  requests through `mie.c`, `jvsdec.py` decodes them. Where the real ones answer otherwise than Flycast's (and so
  ours): 86 00 (no data): 64 words of the MIE's memory (the same in every game); 86 01: two words, 02 and "6149"; a
  receive's length (words) is (bytes + 19) / 4 + 1, one fewer than ours, and its second word 00 FF <DIP byte> FF; the
  receive record's node is the packet's destination (FF when broadcast); the "sent" answers' sense 8C until a board
  has its address, 8E after (ours always 8E); 86 13's second byte the sense (ours 0); 86 33 answers its receive only
  (ours adds a second answer); the I/O board's F1 answer 3 bytes (E0 00 03 01 01 05; ours, as Flycast's, has an extra
  05) and its ID "SEGA ENTERPRISES,LTD.;I/O BD JVS;837-13551" (ours adds " ;Ver1.00;98/10"). Puyo Puyo Da! uses the
  same JVS code and passes on the core by luck of leftovers. The fix: answer as the real ones, byte for byte (mie.c,
  then naomi_mie.sv and its templates, checked by tb_mie; the replays against MAME then show no difference). Open.
  **2026-12-22, two of the preliminary netboot games:** House of the Dead 2 uploads its own MIE program
  (0C144898-0C145887 to 8010, 170 frames), the one Flycast's list calls "HOTD2" (XXH32 ae841e36): the other answer
  layout, as Power Stone's (13 and 17 swapped, no node byte, sense 8E). The core now knows it by its byte sum 06F5BB
  (57a8d4e). Sega Strike Fighter (and Sports Jam, the same early library) keeps a receive answer's bytes 1-16 and
  reads its cabinet number from byte 6 ((~b & 15) >> 1): the real MIE's DIP byte F9 there (MAME) made it 3, and the
  game sat on a black screen with its credit count only. Flycast puts FF there (0), so does the core now (a2f9b65);
  86 31's answer keeps F9. Sega Strike Fighter's own uploaded program (8 KB, sum 0AA7C3) stays in the normal layout,
  as in Flycast.
  Trigger Heart Exelica stopped for good at the end of its play demo (~212 s at 115.7 MHz): it copies its last
  picture back into main RAM with the PVR DMA (SB_PDSTAP 0576A000, SB_PDSTAR 0DA6E060, 614,400 bytes, SB_PDDIR 1)
  and waits in its DMA request queue for the PVR DMA's end (ISTNRM bit 11). The core kept the PVR DMA's registers
  and started nothing. `holly_ch2.sv` now runs it both ways over the texture path, as Flycast's do_pvr_dma
  (e9a26fd); the DMAC's channel 0 is left alone (the game never reads it).
- **WWF Royal Rumble**: runs: its attract is MPEG Sofdec video, and the frames go through the PowerVR2's YUV converter
  (TA_YUV_TEX_BASE 0092D800/0096D800, TA_YUV_TEX_CTRL 0E13: 20 x 15 macroblocks of YUV 4:2:0, by CH2 DMA to
  10800000) and are drawn as YUV textures, neither of which the core has (`holly_ch2.sv` drops the converter's data;
  `aw2d_tex.sv` has no YUV format): the video area shows garbage or black, the text over it ("INSERT COIN(S)") is
  right, its audio streams by G2 DMA. Play after the video not tried. Needs the YUV converter (each 384-byte
  macroblock to a 16 x 16 block of YUV 4:2:2 in video memory, the YUV interrupt after the last) and YUV textures in
  the texture unit. Toukon Retsuden 4 shows MPEG Sofdec's logo too.
  **The converter is in** (2026-12-05, `holly_ch2.sv` with NAOMI, after build `s16`): the CH2 DMA's YUV path converts
  each 384-byte macroblock into video memory as Flycast's `YUV_ConvertMacroBlock`, counts them in TA_YUV_TEX_CNT and
  raises ISTNRM bit 6 after the picture's last (TA_YUV_TEX_CTRL's macroblocks across x down); it starts over on a
  TA_YUV_TEX_BASE, TA_YUV_TEX_CTRL or STARTRENDER write, as Flycast. `s16` on the MMS2 showed why it matters: Toukon
  Retsuden 4 now gets past its I/O BOARD ERROR (the Maple bus's time) and then stood at its MPEG Sofdec intro, the
  same garbled picture for its whole run, main RAM changing: Sofdec waits for that interrupt. `tb_ch2` (`run_ch2.sh`
  NAOMI=1) checks it against Flycast's code: WWF Royal Rumble's 20 x 15 picture in pieces that split macroblocks,
  data past a picture's end, 300 random transfers (930 macroblocks, 158 pictures): every byte of video memory,
  TA_YUV_TEX_CNT and the bit 6 pulses as Flycast; the Atomiswave build of the bench as before. About 300 macroblocks
  a picture (320 x 240) take some 70,000 clocks (0.9 ms). Still missing to show the movies: YUV textures and the
  stride textures their 320-pixel-wide pictures need.
  **YUV textures are in** (2026-12-06, branch `yuv422`, for a build after `s27`; the stride textures were in already):
  `aw2d_tex.sv` decodes YUV422 (format 3) as Flycast does, twiddled and in scan order, with and without a stride (YUV
  with VQ not: no game seen). WWF's attract movie and Toukon Retsuden 4's intro movie, in Flycast frame dumps
  (46 frames), now draw in the tile core's bench as MAME's renderer draws them, the RTL matching the model to the
  pixel. About +330 ALMs and +4 DSP blocks (estimated); details, checks and cost in `renderer2d.md`, "YUV422
  textures". On the main branch since 2026-12-19. **On the board the same day** (`mv14`, below; the
  MMS2 at 115.7 MHz, `work/movies.sh`, a picture every 3 and 4 s through both attracts): WWF's movie and Toukon
  Retsuden 4's, 18 and 16 pictures of them, come out right: no blocks, stripes or wrong colours.
  **Their speed** (the owner on the MiSTercade with `ee14`, 2026-12-22: the movies play, but picture and above all
  sound are choppy in WWF Royal Rumble, Toukon Retsuden 4 and Melty Blood; Lupin's better): the CPU is too slow for
  the decoder, about a quarter to a third of what it needs. In Flycast (200 MHz, WWF's attract movie, states at
  vblanks 4500 and 6000) the decoder keeps the SH-4 busy every vblank, 4.1 and 5.3 million instructions in turn, no
  idle time; 84% of them the inverse DCT at 8C169400-8C16A0B0 (ftrv and fadd), the rest the bitstream at 8C1242F4.
  The CPU bench on 4 million of those instructions (`run_trace.sh -sys`, the DDR3 model): 1.72 clocks an instruction,
  so at 115.7 MHz about 1.1 million a field against the 4.7 million Flycast runs. The FPU's waits (the one background
  slot, MA waits 14.9%, operand waits 10.4%) are a quarter of the clocks: without any of them it would be 1.33 times
  faster, still well under half. The sound streams through the same loop, so it starves with the picture. Not
  fixable short of a much faster CPU; the 3D scenes of the same attract (the bitstream and division code) run at
  about 1.45 clocks an instruction and need about 3.85 million instructions a vblank, near 40% speed.
- **Trizeal** (netboot): its warning screen, the bottom of its title screen and its other text were noise on the board
  (the owner, 2026-12-23), the colours right. Its font is a mipmapped 4-bit palette texture, which the list builder
  read from its smallest levels; the largest one is 4 bytes past a whole number of 8-byte units, so the record carries
  a bit for those 4 bytes (456a200; `renderer2d.md`, "Mipmapped 4-bit palette textures"). In the bench its title
  frame's text now comes out as MAME's renderer draws it, and on the board (build mp7 at 115.7 MHz, 2026-12-23) its
  NOTICE screen and its title's "1ST EXTEND 900000 PTS. / 2ND EXTEND 2700000 PTS. / ©2004 TRIANGLE SERVICE" are clean.

Inputs, speed and play of all 19 are the owner's to try.

| Game | Set | Image | Key | BIOS (regions 428) | Buttons |
|---|---|---|---|---|---|
| Cosmic Smash (Rev A) | `csmash` | 72 MB | 28103347 | USA (FF) | Smash, Jump |
| Cannon Spike | `cspike` | 104 MB | 000E2010 | USA (FF) | Shoot, Attack, Mark |
| Dead or Alive 2 Millennium | `doa2m` | 176 MB | 0008AD01 | USA (17) | Free, Punch, Kick; its ROM board serial chip dump `841-0003.sf` |
| Giant Gram: All Japan Pro Wrestling 2 | `ggram2` | 96 MB | 28074A61 | Japan (01) | Attack, Hold, Throw, Move |
| Mobile Suit Gundam: Federation vs. Zeon | `gundmct` | 168 MB | 000E8010 | USA (FF) | Shoot, Melee, Jump, Search |
| Heavy Metal: Geomatrix (Rev B) | `hmgeo` | 96 MB | 00038510 | USA (FF) | Fire, Attack, Jump, Target |
| Project Justice (Rev B) | `pjustic` | 184 MB | 000725D0 | USA (FF) | Light/Heavy Punch, Light/Heavy Kick |
| Power Stone | `pstone` | 72 MB | 000E69C1 | USA (FF) | Punch, Kick, Jump |
| Power Stone 2 | `pstone2` | 80 MB | 000B8DC0 | USA (0F) | Attack, Jump, Action |
| Slashout | `slasho` | 144 MB | 281A66CA | USA (FF) | Blade, Charge, Jump, Shift |
| Spawn: In the Demon's Hand (Rev B) | `spawn` | 88 MB | 00078D01 | USA (FF) | Attack, Jump, Weapon Change, View |
| Toukon Retsuden 4 Arcade Edition | `toukon4` | 256 MB | 052E2901 | Japan (01) | Submission, Throw, Strike, Special, Change Target |
| Toy Fighter | `toyfight` | 128 MB | 2802CA85 | USA (FF) | Punch, Kick, Dodge |
| Virtua Tennis | `vtennis` | 96 MB | 2803EB15 | USA (FF) | Shot, Lob |
| Virtua NBA (USA) | `virnba` | 176 MB | none (Flycast: "not populated") | USA (FF) | Pass, Shoot |
| Virtua Striker 2 Ver. 2000 (Rev C) | `vs2_2k` | 128 MB | 28088B08 | USA (FF) | Long Pass, Shoot, Short Pass |
| WWF Royal Rumble | `wwfroyal` | 136 MB | 281627C3 | USA (FF) | Attack, Grapple, Support |
| Kasei Channel Mars TV | `marstv` | 128 MB | 280B8EF5 | Japan (01) | none: its three buttons are the stick's up (large, red), left (medium, yellow) and right (small, blue), as MAME |
| Nittere Shiki! Mirai Yosou Studio (Rev A) | `ntvmys` | 152 MB | 281A6263 | Japan (01) | none: played on a touch screen (MAME: ELO touch controller, and a printer), which the core does not have |

Looked at and left out: Alien Front, Ring Out 4x4 and Zombie Revenge read analogue controls (Flycast's descriptors:
axes for steering or the stick), which the core's I/O board answers with the centre only; Virtua Striker 3's cartridge
(`vstrik3c`) is a NAOMI 2 game; OutTrigger (trackball), Virtual-On (twin sticks) and Mazan (a sword) need their own
controls.

Left out, and what would bring them:

- **Sega Tetris** (`sgtetris`, M2, key 2808AE51): its header asks for the ROM board's serial chip (42C 01), which the
  core leaves out for room. Building with `NAOMI_ROMID` (about 144 ALMs) would take it.
- **M1 boards**: Marvel vs. Capcom 2 Export (`mvsc2`), Puyo Puyo Fever's prototype (`puyofevp`), Quiz Aa! Megami-sama
  (`qmegamis`); the rest are 3D or prize games.
- **M4 boards** (a 16-bit block cipher and the PIC's ID): Akatsuki Blitzkampf Ausf. Achse (`ausfache`, 128 MB), Radirgy
  Noa (`radirgyn`, 128 MB), Rhythm Tengoku (`rhytngk`, 256 MB), and three vertical shooters, Illvelo (`illvelo`),
  Mamoru-kun wa Norowarete Shimatta! (`mamonoro`), Shooting Love 2007 (`sl2007`). Melty Blood Actress Again (384 MB)
  and Manic Panic Ghosts! (320 MB) are larger than the core's 284 MB cartridge space.
- **GD-ROM**: most of the later 2D games (the Guilty Gear XX series, Capcom vs. SNK 2 and Pro, Ikaruga, Melty Blood
  Act Cadenza, Trigger Heart Exelica, Karous, Psyvariar 2, Chaos Field, Under Defeat): the DIMM board, below.

## The core: what changes, in order

1. **Memory map and sizes**, behind a `NAOMI` build macro so that the Atomiswave build stays as it is: 32 MB main
   RAM, 16 MB video memory (the renderer's texture addresses, the 32-bit path, the snapshot copy), 8 MB sound RAM
   (the AICA's ARM and its voices), the 2 MB BIOS ROM, the 32 KB SRAM, nothing at 00600000; a new DDR3 layout.
2. **The ROM board**: the registers above with a plain M2 cartridge (PIO, the 4 MB mode, DMA by SB_GDST), the
   board's X76F100, comm, DIMM and multiboard idle values. The main board's X76F100 on the SH-4's port A.
3. **The MIE and one JVS I/O board on Maple port A**, answering from MiSTer's inputs, with the 128-byte EEPROM.
4. **Loading**: a header, the BIOS and `x76f100_eeprom.bin` from `naomi.zip`, the cartridge
   region from the game's zip, as the Atomiswave MRAs do (`tools/naomi_rom/`).
5. **Simulation**: the BIOS from power-on with `capsnk` in `sim/sys/tb_aw.cpp`, against MAME and Flycast.
6. **The 315-5881** for Guilty Gear X and MvC2; then M1, M4; the DIMM board last.

What is kept: the CPU, its caches and clock choices (CPU clock at reset: 73.6, 90, 101, 115.7 MHz), the renderer, the
AICA, 480i and 240p output, the DV1 build without the HDMI scaler.

## The core as built (2026-11-29)

`Naomi.qpf` / `Naomi.qsf` build the shared RTL with the `NAOMI` macro (`files_naomi.qip`); `Naomi.sv` is the top
(OSD "Naomi", `.NAO` images, six buttons, Start, Coin, Test, Service). The Atomiswave build (`Atomiswave.qsf`) is
unchanged by it: every difference is behind `ifdef NAOMI`.

| Part | What it does now |
|---|---|
| Memory map (`aw_pkg.sv`, `aw_bus.sv`) | 32 MB main RAM, 16 MB video memory (both paths; the 32-bit path's bank bit is o[22], o[23] the upper 8 MB, Flycast's `pvr_map32`), 8 MB sound RAM, 2 MB BIOS, 32 KB SRAM, nothing at 00600000. DDR3: header page 0x24000000, BIOS 0x24100000, cartridge 0x24400000 (up to 284 MB), main RAM 0x36000000, video memory 0x38000000, sound RAM 0x39000000, SRAM 0x39800000, the OC RAM 0x39810000; frame buffer, lists and the texture copy as the Atomiswave's |
| The operand cache's RAM | the NAOMI BIOS writes CCR 0x929 (ORA: half the operand cache is RAM at 7C000000-7FFFFFFF) at once; the core's cache has no RAM mode, so that area is uncached and the bus keeps its 8 KB in DDR3 (address bit 13 the area, 11:0 the byte). Correct, slower than the chip |
| Caches | the second-level cache holds the first 16 MB of main RAM; the rest goes past it |
| DMA, PowerVR2, AICA | CH2 into all 16 MB of video memory; the background plane, the frame-buffer copy and FB_W_SOF1 over 16 MB; the AICA's ARM, its instruction and wave caches and the voices over 8 MB |
| Textures | from all 16 MB: `aw2d_tex.sv` and `aw2d_core.sv` take a `TB` parameter (texture byte address bits, 23 by default, `VRAM_W + 3` from `holly_pvr.sv`): the pixel queue's four addresses, the cache's tags (a bit wider), the fetch queue; `vram_snap.sv`'s marks cover 16 MB (64 Kbit). The tile core's bench (random scenes, aliasing scenes) has 0 pixels differing with TB 23 and 24 |
| ROM board (`naomi_cart.sv`) | an M2 cartridge: PIO with auto-increment, the 4 MB mode, G1 DMA from the DMA offset (32 bytes a chunk, zeros past the end), the communication board's idle values, DIMM and multiboard answers, its X76F100, and the 315-5881 (`m2crypt.sv`, below) with the board's 64 KB RAM in DDR3; the key comes from the header (`mknaomi.py`'s table, Flycast's keys). A use of the channel is flagged (`dbg_prot`; the bench prints it) |
| Serial chips (`x76f100.sv`) | Flycast's X76F100 model, on the ROM board's registers and on port A (taken once the port's value has held a clock, since it crosses from the CPU's clock); contents from the header page |
| MIE and JVS (`naomi_maple.sv`, `naomi_mie.sv`) | Holly's Maple DMA as before; frames for bus A go to `naomi_mie.sv`, a small engine running a program of byte operations (`tools/naomi_mie/mkrom.py` assembles it into a block RAM) that answers each frame as `tools/naomi_mie/mie.c` does (Flycast's MIE and 837-13551; an ARM core ran that C here until 2026-12-02, a sequencer of 84 states until 2026-12-06): the frame and answer buffers and the EEPROM in block RAM, node 1's stored request, the channels' answers and their lengths in block RAM, the coin counters in the engine's registers (an MLAB). `sim/holly/tb_mie.cpp` (`run_mie.sh`) runs `mie.c` beside it on random frames (8 million over eight seeds, two with Power Stone's program uploaded first: every answer and the EEPROM alike); only a JVS packet of no bytes, which `mie.c` answers from a byte its last packet left, is answered here with nothing |
| Loading (`tools/naomi_rom/mknaomi.py`) | `image` for the simulation, `mra` for Main_MiSTer, `check` loads an MRA as Main_MiSTer would and compares it with the image. MRAs in `mra/_DV1/` for `capsnk`, `capsnka`, `capsnkb`, `ggx`, `mvsc2u`; the BIOS is the USA one (`epr-21577h`) but for Guilty Gear X (Japan, `epr-21576h`) |

### The 315-5881 (`m2crypt.sv`)

Flycast's `decrypt.cpp` (MAME's 315-5881 code) as a state machine: a ciphered word fetched through the ROM board (the
image's word byte-swapped, or the board's RAM for addresses 0x0100xxxx), two Feistel networks one round a clock (their
S-boxes, key scheduling and bit permutations generated into `rtl/m2crypt_tables.svh` by
`tools/naomi_rom/gen5881.py` from the tables), the word given as Flycast gives it (the decrypted word's low two bits,
the previous word's upper fourteen); block headers; plain blocks a word at a time; compressed blocks a line at a time
through the bit stream and the nine trees, with Flycast's two 512-byte line buffers (the whole line copied to the
previous one at each line's start: bytes past a shorter line keep older values, and runs may copy them). About 28
clocks a word on average with DDR3 answering in a few clocks.

Both line buffers are cleared after reset (Flycast's `cryptoReset`), a 256-clock sweep.

Checked against Flycast's own `decrypt.cpp`, compiled from the local checkout with a stub header
(`sim/holly/m2stub/`):
- `sim/holly/run_m2crypt.sh [tests] [words]`, the engine alone: random keys, subkeys, addresses and ciphered data; 300
  tests of 600 words, 129,863 words, 0 differ.
- `sim/holly/run_ncart.sh [operations] [images]`, the whole ROM board (`naomi_cart.sv` with `m2crypt.sv` behind the
  DDR3 arbiter, NAOMI memory map) against a port of Flycast's NaomiCartridge/M2Cartridge and naomiDmaSched: random
  images of 4 to 120 MB, PIO reads in both modes (past the end too), DMAs in both modes (every byte of main RAM
  written), the channel's subkey/address writes, writes to the board's RAM and runs of decrypted reads from ROM and RAM.
  10 images, 232,518 checks, 0 failed.
Two cases are left out because Flycast's own behaviour there is undefined (it reads past its arrays), which real data
should not cause: a compressed block whose line length is odd, and a plain block right after a compressed one that
leaves the byte position odd; random data makes them often (500 runs stopped), and the bench resets both sides after
one. Not yet run in the whole machine: Guilty Gear X and MvC2 have not been simulated to their game code.

### Simulation

```
python3 tools/naomi_rom/mknaomi.py image "<MAME ROM dir>" capsnk capsnk.nao
sim/sys/run_naomi.sh capsnk.nao -fields 900 -pcs 10 -fastboot -ppm out/r -every 20
```

`run_naomi.sh` builds `tb_aw.cpp` with `NAOMI` (main RAM and video memory dumps at the NAOMI's places, Start as the
JVS key bit) and prints each MIE answer (`maple: MIE answered`: its words, its first word, the frame's first words)
and any use of the protection channel.

How far the BIOS gets with Capcom vs. SNK (the USA BIOS; a field takes 10 to 75 s of simulation here, depending on
what else the PC runs):

| Field | What the BIOS does |
|---|---|
| 0 | the header and the EEPROM page are read, video memory cleared (16 MB) |
| 2 (fast sync until then) | copies itself to main RAM with the caches off and runs there; sets CCR.ORA |
| 10-50 | reads the G2 area at 0101009C (the printer's place: nothing there), the multiboard's UART registers |
| 50-105 | reads the ROM board's X76F100 bit by bit: 2,913 BOARDID writes (MAME's run: 2,914) |
| 105-115 | Maple: resets the MIE, asks its status and ID, uploads the MIE's Z80 program (341 frames, each answered with its sum, as Flycast), reads the DIP switches and the blank EEPROM, then the JVS exchange; reads the cartridge's header by PIO |
| 120-170 | clears video memory through the 32-bit path (2M longword writes) |
| 180 | sets up the tile accelerator (TA_LIST_INIT), waits on the sync generator; writes the AICA's volume and releases its ARM (ARMRST 1, 0) |
| 190-910 | delay loops in main RAM (MAME's screen is black for the first 6 s, about 360 fields), and the JVS I/O board (subcommand 17 packets): two resets (300-320); address 1 (780), ID, command versions and features (790-850, packets 10 to 14), a stored request (13), the coin counters (860-880); from 910 one 27 and one 15 frame each field (the inputs), as long as the run lasts |
| 890-910 | the multiboard's registers (5F7050, 5F7054), the G2 area at 01008000 and 0103FFC4 (nothing) |
| 920-940 | the NAOMI logo's textures go up by CH2 DMA; the screen fades from black to grey (940), the logo shows (1000) |
| 1240 | run r6, before the fix below: "ERROR 03 / BOARD MALFUNCTIONING." under the logo, and the BIOS stops there |

Found and fixed on the way: the BIOS's CCR.ORA (the operand cache as RAM) and SB_MMSEL's reset value (1: the
BIOS never writes it; with 0 every Maple frame came in byte-swapped and the MIE answered "unknown command").

ERROR 03 (run r6): the BIOS's error table (ROM 0x58700: code, message) gives codes 3 and 4 "BOARD
MALFUNCTIONING."; its check at 0C021078 returns 3 when one of the 15 bytes at 0C01F200, the main board's serial
number, is not 0-9 or A-Z without I and O (4: the same for the ROM board's at 0C01F220). The serial comes from the
main board's X76F100 (0C021C18: answer to reset 1900AA55, six 8-byte blocks with the read password "iyhktmhm",
a checksum over bytes 2-47 against bytes 0-1; data bytes 32-47 are the serial, "0000000000000000" in MAME's and
Flycast's image); when that read fails the BIOS uses "NO SERIAL ID.   ", whose space and '.' fail the check. It
failed before any bit was read: the BIOS chooses how to read the chip by the CPU's version register (0xFF000030,
undocumented) and IPRD (0xFFD00010): only an SH7091 (version 040204xx to 040206xx, no IPRD) gets the X76F100 on
port A. The CPU model read 0 there; the NAOMI build now reads 0x040205C1, as Flycast does
(`rtl/sh4/sh4_periph.sv`). Found by reading the BIOS with `tools/naomi_rom/sh4dis.py` (a small SH-4
disassembler).

## On the board

Files (not game material; your own zips stay in `games/mame`):

| File | Where |
|---|---|
| `NaomiDV1_<date>.rbf` (until the first release `Naomi_<date>_DV1.rbf`; direct video and analogue only. The NAOMI core's build is DV1/CRT, without the HDMI scaler, to save room: the owner, 2026-12-06; the scaler is about 1,700 ALMs. An HDMI version may come later as a separate rbf. The first release: s30c, as `NaomiDV1_<date>.rbf`) | `/media/fat/_Arcade/cores/` |
| `mra/_DV1/` (with its `_alternatives/` and `_preliminary/`; `<rbf>NaomiDV1</rbf>`) | `/media/fat/_Arcade/_Naomi/_DV1/` (the release's layout, as the Atomiswave core's `_Arcade/_Atomiswave/_DV1/`; the HDMI build's, `mra/_HDMI/`, the same files but for `<rbf>NaomiHDMI</rbf>`, go to `_Arcade/_Naomi/_HDMI/`. The owner's own board kept `_Arcade/_Manual/_Decoryah/_Naomi/` until then) |
| MAME 0.289 `naomi.zip`, `capsnk.zip`, `ggx.zip`, `mvsc2.zip`, `puyoda.zip` (merged sets; split sets: also `capsnka.zip`, `capsnkb.zip`, `mvsc2u.zip`) | `/media/fat/games/mame/` |

The MRAs are laid out as the Atomiswave core's (2026-12-05, the owner's word): Capcom vs. SNK's two older revisions
(Rev A, and the unrevised set) in `_alternatives/_Capcom Vs. SNK - Millennium Fight 2000 (Rev C)/`; Toukon Retsuden 4 and
WWF Royal Rumble in `_preliminary/`, work in progress: their MPEG (Sofdec) movies need the YUV and stride textures
the renderer does not draw yet, planned after the first public release. `mknaomi.py mra mra` writes this layout (`PRELIM`), a set for each build (`SETS`).
The file names are MAME 0.289's descriptions (2026-12-05, the owner: the same standard as the netboot .mras, without
their "(Naomi)"), ":" and "/" written " - ": "Cannon Spike - Gun Spike", "Capcom Vs. SNK - Millennium Fight 2000 (Rev
C)". A renamed .mra's backup memory is a new file: config/nvram takes the .mra's name, so the scores and settings saved
under the old name stay in the old .nvm until it is renamed to match.

Guilty Gear X stops at "BACKUPRAM ID Err" until a button is pressed (see "Backup memory"; from build `i` only until
its SRAM has been saved once). Puyo Puyo
Da! is a dance game: copy the other dancer's moves with the stick and buttons (MAME lists the generic 8-way stick and
6 buttons for it; its MRA offers all six). The Capcom games' music comes by cartridge DMA straight into sound RAM
(below), fixed in build `f`.

What to expect from Capcom vs. SNK, as MAME shows it (snapshots every 2 s): black for about 6 s, a grey screen, the
NAOMI logo (8-12 s), "LOADING GAME NOW..." for about 20 s, the title, the region warning, the Capcom logos, the
intro (MAME with its default, Japanese, BIOS; the MRA uses the USA one). The core's CPU is about half the original's speed, so the BIOS's phases take longer. Scores and the games'
records (the SRAM) are kept from build `i`; the BIOS's settings (the MIE's EEPROM) not yet. The Test button, or the
OSD's Service menu (from build `i`), opens the BIOS's test menu.

### Qualification

A build qualifies when its timing is met and every game runs at 115.7 MHz (Clock's sel 3) on the MMS2, the board held
for the whole run (`work/check_t4.sh`, from 2026-12-13): each game is loaded, then main RAM's first MB is read every
5 s; a game whose memory stays still has stopped. From 2026-12-17 (the owner: "Info only, run last", after `kz3` froze
in Ikaruga (Port), which he14 runs) the list is `work/check_t6.sh`'s: the **32 real games pass or fail** the build (the
seven NAOMI netboot images, then every MRA in `_DV1` and `_DV1/_preliminary`), then **Ikaruga (Port) last, as
information only**: the Dreamcast port's freeze is reported but does not fail the build. A run is stopped at the first
confirmed failure among the 32: a game that stands still, then one known-good game after it, which rules out a wedged
board (the owner, 2026-12-17).

### Builds

| Build | What | Fit and timing |
|---|---|---|
| `Naomi_20261129a_DV1.rbf` (commit 37010d0) | the first: everything above but the CPU-side OC RAM (replaced on the board by `b`) | 41,467 of 41,910 ALMs (99%), 476 of 553 RAM blocks, 86 DSP blocks. The 81 MHz system clock **misses by 2.2 ns** (nearly all of it one path: a texture or AICA request through the DDR3 arbiter's choice into the bridge's token queue, which the Atomiswave build meets by 0.04 ns); the CPU's clock meets 73.6 MHz. Not tried on the board |
| `Naomi_20261129b_DV1.rbf` (commit 4c3a897) | `a`, the DMA write token a clock later, the X76F100s and the MIE EEPROM in RAMs (the two X76F100s alone took 1,940 ALMs as registers), the CPU-side OC RAM (replaced on the board by `c`) | 38,975 ALMs (93%), 488 RAM blocks. The system clock **misses by 1.63 ns** (TNS -540), now in the renderer's texture unit (`aw2d_core`/`aw2d_tex`: the texture address into the pixel queue's RAM, the codebook check into the stage registers), which the 16 MB widening lengthened; the CPU's clock misses 73.6 MHz by 0.22 ns (it runs at 101 MHz by default anyway, above what analysis signs off, as the Atomiswave releases do). Not tried on the board |
| `Naomi_20261129c_DV1.rbf` (commit 14a6860) | `b` with the CPU version register (the fix for ERROR 03 above) (replaced on the board by `d`) | 38,954 ALMs (93%), 488 RAM blocks. The system clock misses by 1.65 ns (TNS -970), the CPU clock 73.6 MHz by 0.42 ns: the same paths as `b`, and more than the texture unit (also the line buffer's `vx` to `xh`, the AICA's voice step and its ARM, each by more than 1.1 ns): a full device rather than one long path. **The owner's test**: the games boot; the sound is distorted most of the time, many graphics glitches, 115.7 MHz could not be chosen, Guilty Gear X stops at "Backupram ID err" |
| `Naomi_20261129d_DV1.rbf` (commit 4ce3f20, the merge of release `ag`) | `c` with the Atomiswave release `ag` (perspective textures, the faster list builder and drawing, the bridge's registered invalidation) and the SRAM cleared at every load (replaced on the board by `f`) | 39,091 ALMs (93%), 501 RAM blocks, 86 DSP blocks. The system clock **misses by 0.046 ns** (TNS -0.075: two paths, at the worst-case corner), the CPU clock **meets** 73.6 MHz by 0.30 ns. **The owner's test**: MvC2: voices but no music; backgrounds coming and going (the black characters in the intro's line-up are the game's own, the owner said then; on 2026-12-02 the owner checked the real game and corrected it: they should not be black, see `n2`); the ranking page's title lacks the animation that runs inside its big letters in the real game (likely a modifier volume with two-volume polygons, which the renderer skips: `renderer2d.md`), no floor in the demo; the title "3D-ish" and very slow, the character select and play slow. Capcom vs. SNK: a horrible screeching in the intro, things missing, play at about 40%, effects and voices but no music. Puyo Puyo Da!: pictures, sound and speed fine. Guilty Gear X: at "BACKUPRAM ID Err" (a press passes it in MAME). 115.7 MHz worked in none |
| `Naomi_20261129e_DV1.rbf` (commit 4ce3f20, fitter seed 3) | `d` placed again, for 115.7 MHz | 39,076 ALMs, 501 RAM blocks. Timing **met** on every clock: system 0.051 ns, CPU 0.217 ns to spare at 73.6 MHz. Not tried on the board |
| `Naomi_20261129f_DV1.rbf` (commit e2654b2, seed 1) | `d` with the cartridge DMA writing to sound RAM and video memory as well as main RAM (the Capcom games' music) | 39,122 ALMs (93%), 501 RAM blocks. The system clock misses by 0.121 ns; the CPU clock has **0.436 ns** to spare at 73.6 MHz, the most of any NAOMI build (release `ag`: 0.38). **On the board.** Checked there over SSH (`work/naomi/check_board.sh`: the CFG's clock, `/dev/mem` samples, the frame buffer): Capcom vs. SNK runs at 101 and at **115.7 MHz** (the attract to its score ranking at 115.7); the music's sound RAM (0x7CFE00) now fills as the game streams (with `d` it never changed). Replaced on the board by `j`. **The owner's test**: 115.7 MHz works in all four games. MvC2: music fixed; the first characters of the intro's line-up sometimes scrambled; the title's animation slowish, parts of the MARVEL and CAPCOM words perhaps missing; the ranking page's title and the animation inside it missing; the play's floor still missing; the fighters quite slow. Capcom vs. SNK: music works; the Capcom logo's sound strange; the title's animation slow; play looks and sounds perfect but quite slow. Guilty Gear X: almost full speed, especially at 115.7 MHz. Puyo Puyo Da!: played perfectly until it froze after a lost battle |
| `Naomi_20261129g_DV1.rbf` (commit e2654b2, seed 3) | `f` placed again | 39,084 ALMs. The system clock misses by 0.064 ns, the CPU clock has only 0.106 ns to spare: `f` stays on the board for 115.7 MHz; `g` not installed |
| `Naomi_20261129h_DV1.rbf` (commit 5f60f82, seed 1) | `f` and main's release `ai` merged (the list builder 2.4-2.7x faster, its writes in bursts, FIPR and FTRV as the chip, triangles to 32,768 pixels; no Diagnostics overlay, Memory cache switch or image loader; a Service menu line) | **40,977 ALMs (98%)**, 503 RAM blocks, 89 DSP blocks: main's faster list builder costs about 1,850 ALMs, and the NAOMI's own parts (the MIE with its ARM 1,473, the M2 board 1,299, the main board's X76F100 146) leave no room. The system clock misses by 0.419 ns, the CPU clock 73.6 MHz by 0.098 ns. Tried on the board over SSH: Capcom vs. SNK runs at 101 MHz (its music stream starting about 50 s sooner after the load than with `f`), but at 115.7 MHz it stays at "LOADING GAME NOW...": `f` put back |
| (`i`, commit a0e93f5, seed 1) | `h` and the backup SRAM saved to the SD card | **did not fit**: 41,426 ALMs (99%), nodes left unplaced |
| `Naomi_20261130j_DV1.rbf` (commit 82b3ef9, seed 1) | `i` and main's dca705d (the texture filter's last stage for timing; the DV1 build without the scandoubler, video_freak and the scaler's OSD lines) | 41,344 ALMs (99%), 476 RAM blocks. The system clock misses by 0.226 ns, the CPU clock 73.6 MHz by 0.007 ns. **On the board** in place of `f`. Checked there over SSH: Capcom vs. SNK runs at 101 and at **115.7 MHz** (its intro, the music streaming into sound RAM, then the Capcom logo); the other games and the SRAM saving (it needs the OSD) not yet tried |
| (`k`, seed 1) | `j` in its own repository, with the Atomiswave core's changes up to its first release (20261130) and after, copied as files (three-way from the Atomiswave sources at dca705d): the sound CPU's data reads through a 64-word cache (tagged for the NAOMI's 8 MB here), the framework's audio filter left out for room (`MISTER_DISABLE_AUDIO_FILTER`, about 440 ALMs), translucent pixels with alpha 0 keeping the depth (NeoGeo Battle Coliseum's black blocks), the 240p vertical filter kept within each primitive's texel rows, float colours read, the list builder's far corners (its entry cache tied off for room), NVRAM's 13 ms watchdog; the OSD's CPU clock in a page of its own with the owner's labels, 73.6 MHz first and the default, and the 480i lines greyed out at 240p. Not taken: the 115.7 MHz SDC constraint and the direct-video output register (the Atomiswave release is built without both). Those changes cost about 1,000 ALMs more than `j` had free (the list builder's float colours and sub-pixel cull about 480, its far corners about 970; the audio filter gives back 440), so the NAOMI's own parts are trimmed: the MIE's processor is `aica_arm` with LITE (one register bank, no FIQ, SWI, MRS/MSR, multiply or shift by a register; alone 998 ALMs and no DSP block against 1,261 and two; its firmware's answer rows 256 bytes apart so that it needs no multiply, `build.sh` refusing what LITE lacks), the ROM board's X76F100 only with `NAOMI_ROMID` (144 ALMs; no game of the core's reads it: header byte 42C is 0 in all four), and the cartridge DMA's chunk buffers in LUT RAM instead of 576 flip-flops | **did not fit**: the fitter needed 4,200 LABs of 4,191 |
| `Naomi_20261202l_DV1.rbf` (seed 1) | `k` with more room: the MIE in logic (`naomi_mie.sv`), `sh4_periph`'s kept registers in an MLAB, the X76F100's bytes in a block RAM | **40,587 ALMs (97%)**, 472 RAM blocks, 79 DSP blocks. The system clock misses by 0.039 ns, the CPU clock 73.6 MHz by 0.090 ns. Not yet on the board |
| `Naomi_20261202l2_DV1.rbf` (seed 1, not in the repository) | `l` with the Atomiswave release `au6`'s list builder (no far corners, no entry cache) | 39,864 ALMs (95%): the far corners cost about 720 ALMs here. The system clock met (0.185 ns), the CPU clock 0.573 ns short. Kept as a fallback, not installed |
| `Naomi_20261202m_DV1.rbf` (seed 1), `..m4..` (seed 4) | `l` with the OSD's menu text in a block RAM | 40,405 ALMs (96%; seed 4 40,955): the CPU clock 0.693 ns short at 73.6 MHz (seed 4: 0.405), the system clock 0.089 (seed 4: 0.671); `l`'s placement better for both. Not installed |
| `Naomi_20261202n_DV1.rbf` (commit 3846398, seed 1) | `m` with the MIE's short answers from ROM templates | **40,471 ALMs (97%)**: the MIE's logic 778 (`l`: 866), `hps_io` 423 (532). The system clock **met** (0.150 ns), the CPU **0.024 ns** short at 73.6 MHz. Second choice (`work/candidates`) |
| `Naomi_20261202n2_DV1.rbf` (commit 3846398, seed 2) | `n` placed again | 40,987 ALMs (98%; the same design packed differently: 40,303 registers against 40,212). Timing **met** on every clock: the system clock 0.214 ns, the CPU 0.025 ns to spare at 73.6 MHz, the first NAOMI build since `e` to meet both. **On the board** in place of `j` (2026-12-02, the owner's go). Checked there over SSH (`work/check_n2.sh`: each game 120 s after its load, then a minute of samples and three frame-buffer pictures, `work/board/n2_*`): at 101.25 MHz and at **115.7 MHz** all four run: Capcom vs. SNK to its title (INSERT COIN), MvC2 its intro line-up (101) and the title's CAPCOM rings (115.7) with the music streaming, Puyo Puyo Da! its attract (how to play); Guilty Gear X waits at its first-start page "EEPROM ID or Version Err" (the MIE's EEPROM from the header, as before; a button passes it). **The owner's test** (2026-12-02): everything plays pretty well; MvC2's floors and backgrounds now visible (the far corners), and the ranking page's big title with the animation inside its letters fixed (the float colours); the audio good in all four; the demos' play slightly slow. MvC2's intro line-up wrong: the first characters with light blocks on them, the next ones faded and with other characters' sprites mixed in, the last ones almost always all black (the real game's are not), and white planes flashing over the whole scene; the spirals and rings right; a blue box shortly on the screen when the title spins to the front at the intro's end; white planes flashing on the ranking after the demo fight too, under the characters and the rankings. Capcom vs. SNK: the groove select hard to choose with the controllers, while the turbo/normal choice after it works |
| `Naomi_20261202o_DV1.rbf` (commit 2965d75, seed 2) | `n2` with the list builder culling by orientation ("MvC2's intro and culling" below) | 40,247 ALMs (96%). The system clock met (0.519 ns); the CPU clock **0.443 ns short** at 73.6 MHz (TNS -2.468): placement, the change is the list builder's. The worst-case CPU clock 71.3 MHz (`n2`: 73.8): not a candidate, kept in `work/not_picked` |
| `Naomi_20261202o1_DV1.rbf` (commit 2965d75, seed 1) | `o` placed again | 40,393 ALMs (96%). The system clock met (0.483 ns); the CPU clock **0.562 ns short** (TNS -4.054; worst case 70.7 MHz): not a candidate (`work/not_picked`). Its 400 worst CPU paths all end at the write port of `sh4_periph`'s kept-register LUT RAM (from `l` on): the cache's request address, the register decode, the RAM's read and the merge in one clock. Commit ee15290 writes the word back the clock after, from registers (`tb_periph` against the version before: 9M clocks, 0 differ) |
| `Naomi_20261203p_DV1.rbf` (commit ee15290, seed 2) | `o` with that write-back | **39,658 ALMs (95%)**. The periph's write port is off the worst paths (12 of the 400 worst CPU paths end there); the CPU clock **0.187 ns short** (worst case 72.6 MHz; 14 paths inside the pipeline, `int_pipe` and its FPU), the system clock **0.173 ns short** (one path, `aw2d_core` into the texture unit). Not a candidate (`work/not_picked`) |
| `Naomi_20261203p1_DV1.rbf` (commit ee15290, seed 1) | `p` placed again | 39,752 ALMs (95%). The CPU clock **met** (0.119 ns to spare: worst case 74.2 MHz, above `n2`'s 73.8), the system clock **0.080 ns short** (TNS -0.530). Not a candidate (`work/not_picked`, md5 549dd081086a05b5010e116fd7c4a7aa) |
| `Naomi_20261203p3_DV1.rbf` (commit ee15290, seed 3) | `p` placed again | 39,682 ALMs (95%). The system clock met (0.226 ns), the CPU clock **0.182 ns short** (TNS -1.682; worst case 72.6 MHz). Not a candidate (`work/not_picked`, md5 7572d0386235bb5c927bcd2c91587307) |
| `Naomi_20261203r1_DV1.rbf`, `..r2..`, `..r3..` (ee15290 + 682252d, seeds 1-3; built as 92c2795 in `work/exp/N`, without the MIE change 3e39ec3) | `p` with the texture unit taking the line requests before a codebook (682252d: the codebook's sixteen tag compares off `p`'s worst system-clock path and the walker's `i_ready`; renderer benches: all 108 game frames and the random scenes RTL against model, 0 pixels differ, clocks a field within 0.03%) | 39,669-39,750 ALMs (95%). None meets both clocks: r1 the CPU **0.457 ns** short (71.2 MHz) and the system clock **0.625**; r2 the CPU **0.196** (72.5 MHz) and the system clock **0.102**; r3 the CPU **0.209** (72.5 MHz), the system clock met (0.210; the codebook path gone from its worst paths). r3's worst CPU paths are not `p`'s (the branch and address unit's `br_mode_agu`, `ifid_valid_agu` from `mawb.gpr1_data`; `o_LMMIO_HIT` into `mawb.gpr0_data`): the CPU is at its limit everywhere, each placement fails somewhere else. Not candidates (`work/not_picked`; md5 c016bef4..., c7f552bc..., 304ed473...) |
| `Naomi_20261203r1oc_DV1.rbf`, `..r2oc..`, `..r3oc..` (as `r1`-`r3`) | `r1`-`r3` with the fitter alone seeing the CPU clock 0.3 ns and the system clock 0.2 ns tighter (`work/rbuild.sh` OC=0.3 OCS=0.2: extra setup uncertainty under `quartus_fit` only, as the Atomiswave session's `seedsOC.sh`; the timing analysis signs off without it) | 39,662-39,699 ALMs (95%). None meets both clocks: r1oc the CPU **0.170 ns** short (72.7 MHz) and the system clock **0.024**; r2oc the CPU **0.008** (73.55 MHz) and the system clock **0.260**; r3oc the CPU **0.241** (72.3 MHz), the system clock met (0.193). Against the same seeds without it the CPU 0.15 ns and the system clock 0.14 better on average, but each seed moved its own way (r2's system clock and both of r3's clocks worse): within the seeds' spread. Not candidates (`work/not_picked`; md5 f2adca14ced0a0d88713f0c546385dfd, 1f09579caa7df3fb11ffd36ee95a112f, 026d2d5ac51b7863cec2942ae9e94c23). Not continued: `q` below has the culling too and meets every clock |
| `Naomi_20261203q_DV1.rbf` (commit 3e39ec3, seed 2) | `p` with the MIE answering as the real MIE and the 837-13551 I/O board do (for Toukon Retsuden 4's I/O BOARD ERROR) and the MIE EEPROM presets | 39,986 ALMs (95%). Timing **met** on every clock: the CPU 0.048 ns to spare at 73.6 MHz, the system clock 0.470, hold 0.252 and 0.270. Both compiles (queued twice by mistake, in one clone) died right after "Fitter was successful": quartus_fit "ended unexpectedly", out of memory with three fits at once on the 16 GB PC. The second's fit database was written, and the assembler and timing analysis were run on it alone (`work/qfinish.sh`). **On the board** in place of `n2` (2026-12-04, the owner's go; md5 42d9ca87875ad39cd51db5480adba802), checked with `work/check_q.sh` (see "Build `q` on the board" below): every game as on `n2` or better (WWF Royal Rumble now shows its title), Toukon Retsuden 4 still at I/O BOARD ERROR, and **MvC2 at 115.7 MHz stops after its attract's first demo fight** (three loads of three; at 101.25 MHz it plays the whole attract, and `n2` at 115.7 MHz plays on): not a candidate |
| `Naomi_20261204s2_DV1.rbf` (commit b02f210, seed 2) | `q` with the Atomiswave port of 2026-12-04 (below: the FPU in the background, the wave cache, the clock switch for the PLL reconfiguration, ...) | **41,466 ALMs (99%)**, 505 RAM blocks (`q`: 39,986 and 473). In synthesis the FPU's background work costs 1,083 LUTs, the wave cache 1,169 and 24 RAM blocks, the clock switch gives back 1,110; the rest is the fitter's (the texture unit +150 LUTs in synthesis, +1,678 placed). The CPU clock met (0.106 ns), the system clock **0.511 ns short** (TNS -1.5), three paths, none the port's: hps_io's joystick into the MIE's switches (`b1`), and DDR3's read data into the sound CPU's instruction cache (`ic_wd`), both distance on a full chip. Not a candidate, not installed (md5 in `work/exp/N2_out`) |
| `Naomi_20261204s3_DV1.rbf` (commit 3307587, seed 2) | `s2` with the Atomiswave core's next four commits (eface52: the far triangles' order, ADPCM and key rate scaling as the chip, the 125 MHz test clock), the CH2 FIFO in an MLAB and the joysticks registered (53e951f) | **39,910 ALMs (95%)**, 505 RAM blocks: fewer ALMs than `q` with the whole port in (the CH2 DMA 319 LUTs and 221 registers in synthesis, against 930 and 2,264). Timing **met** on every clock: the CPU 0.225 ns to spare at 73.6 MHz (the most since `f`), the system clock 0.013, hold 0.155. The fit took 69 minutes (`s2`'s 182). md5 3c1f2dac9a6e9e283267fb6442a4c90a. On the board (2026-12-04, below): as `q` or better, **MvC2 runs on at 115.7 MHz**, WWF Royal Rumble's whole title; the 125 MHz test clock runs none of the four 2D games |
| `Naomi_20261204s4_DV1.rbf` (commit 59be4a0, seed 2) | `s3` with the Atomiswave core's next five commits (59be4a0: the far triangles' first corner again, three CPU paths cut, the ADPCM step a clock later) | **39,792 ALMs (95%)**, 505 RAM blocks. Timing **met** on every clock with more to spare than `s3`: the CPU 0.324 ns at 73.6 MHz, the system clock 0.263, hold 0.221; recovery, removal and pulse widths all positive. The fit took 51 minutes. md5 d20c4e55b4de3be3660052ef287443da. On the board (below): worse than `s3` overclocked on the MMS2 (Mars TV at 101.25 MHz, the 2D games at 115.7), CvS and MvC2 right at 115.7 on the owner's MiSTercade v1 |
| `Naomi_20261204s5_DV1.rbf` (commit 0f2f91a, seed 2) | `s4` with the CPU cuts held out (s3's CPU), the 240p logo's TA_ITP_CURRENT, the Audio level, the test clock still in | 39,736 ALMs (95%). Timing **missed**: the system clock 0.481 ns short, the CPU 0.358 (s3's CPU sources, which met 0.225 in `s3`: where the fitter put things). The fit took 121 minutes. Not a candidate, not on the board |
| `Naomi_20261204s6_DV1.rbf` (commit 786480a, seed 2) | `s5` with MvC2's line-up fix (0c445c7), the user tile clip (4dc6864), the 125 MHz test clock taken out | 39,737 ALMs (95%). Timing **missed** by a hair: the system clock 0.083 ns short, the CPU 0.121 to spare, hold 0.197. The fit took 58 minutes. md5 fd2872d76c9e7f0ecb833514bacc32d9. Not a candidate, not on the board |
| `Naomi_20261204s7_DV1.rbf` (commit 52e9bb1, seed 2) | `s6` with Power Stone 2's sliver depth (d4d85d4) and Power Stone's MIE program (cc13fbb) | Timing **missed**: the CPU 0.191 ns short (`work/sta/s7/rptcpu.txt`: the forwarded operand `fwd_lane_a[0]` to `ifid_valid_agu`, `fetch_pc`, `hz_st_id`: the paths the Atomiswave's d8d22dd and dd5abdb cut, held out here since 9ba53b5 and back in 4c79cb3), the system clock 0.364 to spare. The fit took 48 minutes. md5 b4ad5143724bd5bc1b4f67ece5a96a51. Not a candidate |
| `Naomi_20261204s8_DV1.rbf` (commit 4c79cb3, seed 2) | `s7` with the Atomiswave's CPU cuts back in (4c79cb3: the CPU's sources as `s4`'s): everything since `s4` (the 240p logo, the Audio level, MvC2's line-up, the user tile clip, Power Stone 2's sliver depth, Power Stone's MIE program, no 125 MHz test clock) | **41,017 ALMs (98%)**, 505 RAM blocks: the fitter's packing, not more logic (registers 38,193, 379 fewer than `s7`'s; 811 ALMs recoverable by dense packing, packing difficulty "High"). Timing **met** on every clock: the CPU 0.333 ns to spare at 73.6 MHz (the most of the `s` builds), the system clock 0.439, hold 0.129; recovery 4.488, removal 4.248, pulse width 0.617. The fit took 54 minutes. md5 7a9e37c193529fab48d171fdf7f1ee10. On the share in place of `s3`/`s4` (2026-12-04 19:41, the owner's go, for the MiSTercade v1). On the MMS2 (below): all 27 runs going, the four 2D games at 115.7 MHz too, Power Stone and Mars TV running; MvC2's line-up still mixed (fixed after it, f7762c9) |
| `Naomi_20261204s9_DV1.rbf` (commit f7762c9, seed 2) | `s8` with render done stretched for the CPU's clock (f7762c9: MvC2's line-up) | 39,830 ALMs (95%), 81 DSP blocks (+2). Timing **missed** by 5 ps: the system clock -0.005 ns (one path, the texture unit's `rq_wp` into the DDR3 arbiter's `o_addr`: not the change's; `work/sta/s9`), the CPU 0.002 to spare. The fit took 37 minutes. md5 3c4c5e43af82d88f3feac330eb043800. Not a candidate |
| `Naomi_20261204s10_DV1.rbf` (commit f7762c9, seed 1) | `s9` placed again | 39,893 ALMs (95%). Timing **missed**: the CPU 0.373 ns short, the system clock 0.043 to spare. The fit took 42 minutes. md5 9063075bfc8c6358f2fb1e0098c39c99. Not a candidate |
| `Naomi_20261204s11_DV1.rbf` (commit f7762c9, seed 3) | `s9` placed again | 39,807 ALMs (95%), 505 RAM blocks, 81 DSP blocks. Timing **met** on every clock: the CPU 0.184 ns to spare at 73.6 MHz, the system clock 0.215, hold 0.180; recovery 4.621, removal 4.204, pulse width 0.617. The fit took 42 minutes. md5 0530e51cc5853d65726919c076fc754e. On the share in place of `s8` (2026-12-05 00:41, the owner's go); MvC2's line-up whole on the MMS2 and on the owner's MiSTercade v1. The 27-game check (`work/check_s11.sh`, sheets `work/board/s11_sheet_a.png`, `s11_sheet_b.png`): every run going, the four 2D games at 115.7 MHz too, as `s8`. **A candidate** (`work/candidates`) |
| `Naomi_20261205s12_DV1.rbf` (commit b8e8a5c, seed 3) | `s11` with the Atomiswave's renderer speed-up (b8e8a5c: its 1a6979c) | **Did not fit**: the fitter wanted 4,210 LABs of the 5CSEBA6's 4,191 (41,722 ALMs placed before it gave up). Synthesis: the CPU 18,530 LUTs, the renderer's list builder 7,949 and tile core 7,715, the AICA 9,373; the NAOMI's own Maple 1,821, MIE 1,536, cartridge 1,574 and 315-5881 877. Seed 2 next (`s13`); room to be found if it does not fit |
| `Naomi_20261205s13_DV1.rbf` (commit b8e8a5c, seed 2) | `s12` placed again | **41,392 ALMs (99%)**, 505 RAM blocks, 81 DSP blocks. Timing **met** on every clock: the CPU 0.373 ns to spare at 73.6 MHz, the system clock 0.505, hold 0.255; recovery 3.950, removal 5.020, pulse width 0.617. The fit took 67 minutes. md5 922270621ee6684fbe87980f797598f6. Not on the board yet (the owner's go needed) |
| `Naomi_20261205s14_DV1.rbf` (commit c7761af, seed 2) | `s13` with the far corners to 2^31 pixels (3824940) | **Did not fit**: 4,197 LABs wanted of 4,191 (41,601 ALMs placed). Next: `s15` with the Atomiswave's CPU room (1188926) |
| `Naomi_20261205s15_DV1.rbf` (commit c75e588, seed 2) | `s14` with the Atomiswave's CPU room and the FPU's early start (1188926) and the Maple bus's time (e1e4083) | **39,798 ALMs (95%)**, about 1,600 fewer than `s13` though it adds the far range and the Maple buffer; 513 RAM blocks (93%), 82 DSP blocks. Timing **met**: the system clock 0.044 ns to spare, the CPU 0.608 at 73.6 MHz, the ARM side 3.159; hold 0.250. The fit took 87 minutes. md5 42407ff5b98a16470ad427ba2be2d3d1. On the share in place of `s16` (2026-12-05 09:20, the owner: "Yes, test s15"). **All 23 games run at 115.7 MHz** on the MMS2 (`work/check_s15q.sh`, every game at sel 3 only: 12 samples of the first MB of main RAM in a minute and three frame-buffer pictures each; logs `work/board/s15q_log_q.txt`, `s15q_log_r.txt`, sheet `work/board/s15q_sheet.png`): CvS and MvC2 (which froze on `s16`) to their titles, Toukon Retsuden 4 past its I/O BOARD ERROR to the attract fight, GGX at its first-start EEPROM page and Mirai Yosou Studio at its call-the-staff page as on every build, the rest their attracts. So `s16`'s freeze at 115.7 came with its FPU speed work or G2 bus time (or their placement), not with anything `s15` has. **A candidate** (`work/candidates`) |
| `Naomi_20261205s16_DV1.rbf` (commit cabc153, seed 2) | `s15` with the G2 DMA's bus time (06b9ca4: the Atomiswave's 4792cc5) and the Atomiswave's FPU speed work (cabc153: a545d0c, 520865d, 528743c, d1ed3c8) | **40,373 ALMs (96%)**, 575 more than `s15` (the divider); 513 RAM blocks, 83 DSP blocks. Timing **met**: the CPU 0.121 ns to spare at 73.6 MHz, the system clock 0.043, the ARM side 5.543; hold 0.196. The fit took 61 minutes (87 with the wait for a fitter). md5 6a7171ee86eb2d6d54ef708fdfbb8ebf. On the MMS2 (2026-12-05 morning, the owner's go): CvS, MvC2, GGX and Puyo Da run at 101.25 MHz, but at **115.7 MHz CvS and MvC2 freeze** at once: the picture all black in every frame (md5 4c520c03bcbb2c468619920e2b3ef8c7, as before the BIOS draws anything), the first MB of main RAM going between two values only (CvS 08fec22b and 85d42389, MvC2 3dd80bcb and b0f2ea69) where a running game changes it every 5 s (`work/board/s16_log_a.txt`, pictures `s16_capsnk_116`, `s16_mvsc2u_116`). **Fails** the 115.7 rule (every game at 115.7, as the Atomiswave's builds); taken off the share for `s15`, which has neither the FPU speed work nor the G2 bus time, to tell whether the freeze is the new logic or this placement |
| `Naomi_20261205s17_DV1.rbf` (commit 812730c, seed 2) | `s16` with the YUV converter (812730c) | **41,177 ALMs (98%)**, about 800 more than `s16` (the converter); 515 RAM blocks (93%), 84 DSP blocks. Timing: the CPU **0.095 ns short** at 73.6 MHz (TNS -0.355), the system clock 0.099 to spare, the ARM side 5.774; hold 0.169. The fit took 61 minutes. md5 eb5fa94324cad6defade7a44183d8262. Its sign-off miss does not decide it (the Atomiswave's qualified `20261205m-s4` was 0.30 ns short): to the board at 115.7 MHz, CvS and MvC2 first, as `s16`'s speed work wants a placement that runs there (the owner, 2026-12-05: the speed work in as soon as possible). `s18`: the same, seed 3 |
| `Naomi_20261205s18_DV1.rbf` (commit 812730c, seed 3) | `s17` placed again (built in the second clone, `work/sbuild_n.sh`) | **39,693 ALMs (95%)**, the same design packed 1,500 ALMs smaller than `s17` (40,382 registers against 39,763); 515 RAM blocks, 84 DSP blocks. Setup **met** on every clock: the CPU 0.323 ns to spare at 73.6 MHz, the system clock 0.252, the ARM side 3.927; hold: the system clock **0.003 ns short** (TNS -0.060), the CPU 0.265. The fit took 71 minutes. md5 b97d1d4bd7aa6701d32bc4e8a04c06d8. The speed work's best placement so far. Its hold miss (`work/sta/s18q`, all four corners): 20 paths, all from the cartridge's `d_n[1]` (a duplicate) into the write-address registers of `naomi_cart`'s 8-beat MLAB buffer `d_in`, 0.003 ns short in the slow 100 C corner and 0.024 at slow -40 C, met in both fast corners (+0.014, +0.037); a miss there could put a beat of a cartridge read in the wrong entry, which the board's games would show as bad data. On the share in place of `s15` (2026-12-05 11:45, the owner: "Yes, test s18"); on the MMS2 at 115.7 MHz (`work/check116.sh s18 q`): MvC2 runs (its intro whirl moving), but **CvS freezes**: the picture stands still (three pictures a second apart the same, the title without its CREDIT(S) line) while the first MB of main RAM changes every 5 s. Again (`work/cvs_late.sh s18b`): stopped on another frame (the intro's zoomed letter), six pictures over 25 s all the same. **Fails**; `s15` back on the share at 12:05. Two placements of the speed work (`s16` at the boot, `s18` in the intro) have now stopped CvS at 115.7 where `s15` runs it. Back on the share at the owner's ask ("I want to test s18 too", 12:10) for the MiSTercade v1, where the owner found MvC2 running at 115.7 and CvS and Project Justice running too (the clock not said), the speed work a clear gain, but Toukon Retsuden 4 black after the NAOMI logo. The other 21 games on the MMS2 at 115.7 (`work/check116.sh s18 r`, log `work/board/s18_log_r.txt`, sheet `work/board/s18_sheet.png`): **14 stand still** (one picture in three where `s15` had three; main RAM still changing from the Maple bus's DMA, all of it still in Project Justice, Power Stone and Virtua NBA): Puyo Puyo Da!, Toukon Retsuden 4 (at its attract fight's GAME OVER, where its first Sofdec movie would start), Cannon Spike, Dead or Alive 2, Giant Gram 2, Project Justice (its title), Power Stone (in play), Power Stone 2, Slashout, Spawn, Toy Fighter, Virtua Tennis, Virtua NBA, Virtua Striker 2; Cosmic Smash, Gundam, WWF Royal Rumble, Mars TV, Mirai Yosou Studio and GGX's first-start page as on `s15`. Each stops at a different place, and CvS at two different places in two runs. The SH-4 recordings on `s18`'s CPU at five memory timings (`work/latsweep3.sh`, `latsweep_w1..3.txt`: memlat 3, 8, 5 with gaps of 2, 13 with gaps of 3, the system model) all pass, 45 of 45, so no race with the memory's timing either: a placement too slow at 115.7 on this board's chip. Its worst CPU paths (`work/sta/s18q/top3_paths.txt`, `cpu_tagu.txt`, `cpu_fpuop.txt`): SR's IMASK through the interrupt accept, `early_d_req_valid`, `idex_allow` and `ifid_ld_dat` into the next instruction's hazard ids (`hz_a_id`, `hz_st_id`), 0.323; the running T flag through the branch AGU into the same tail, 0.401; FCMP in MA's operand select, compare and T, 0.453. The Atomiswave session (whose build `m` has this CPU and qualified at 115.7 on the same MMS2) shortens that tail next (the hazard ids as a late select of per-arm values); `s15` stays the candidate |
| `Naomi_20261205s19_DV1.rbf` (commit cabc153, seed 3) | `s16` placed again (the speed work without the YUV converter) | 40,359 ALMs (96%), 513 RAM blocks, 83 DSP blocks. Timing **missed**: the CPU 0.412 ns short at 73.6 MHz (TNS -3.146), the system clock 0.253 short (TNS -4.487); hold met (0.186, 0.266). The fit took 55 minutes. md5 2789ca4ca457d389121a54d5c5e69420. Not for the board. Next: `s20` (812730c, seed 4), a second placement of `s18`'s design |
| `Naomi_20261205s20_DV1.rbf` (commit 812730c, seed 4) | `s18` placed again | 40,732 ALMs (97%), 515 RAM blocks, 84 DSP blocks. Timing **missed**: the system clock 0.454 ns short (TNS -3.267); the CPU 0.411 to spare at 73.6 MHz; hold met (0.246, 0.274). The fit took 100 minutes. md5 46f3a480ef5043c1e3a79aa8b589f07a. Not for the board (and its CPU is `s18`'s; the next speed-work build waits for the Atomiswave's shorter hazard-id path) |

Next for timing: build `d` comes within 0.05 ns of the system clock's 81 MHz. If the board shows faults the timing
could explain, other fitter seeds first; then a register in the texture unit's address path (with the renderer's
benches), or textures from 8 MB again (`TB` 23) for games that do not need more.

Where the NAOMI's additions go (build `a`): the ROM board 2,105 ALMs (its 315-5881 532, its X76F100 954), the MIE
2,050 (its ARM about 1,200), the main board's X76F100 987.

### Build `q` on the board (2026-12-04)

`work/check_q.sh` (with `check_board2.sh`: the frame buffer cleared after the load, the load-finished line, main RAM
sampled for a minute from 120 s, three pictures; `work/board/q_*`, sheets `q_sheet_a.png`, `q_sheet_b.png`):
- Capcom vs. SNK, Guilty Gear X and Puyo Puyo Da! at 101.25 and 115.7 MHz as on `n2` (CvS's title, GGX's first-start
  page, Puyo's attract).
- MvC2 at 101.25 MHz: the intro, GAME FEATURES at 3 minutes, its demo fights, the CAPCOM logo again at 6 minutes (the
  music streaming all along). At **115.7 MHz it stops after its first demo fight**, three loads of three: the picture
  held (a darkened stage, INSERT COIN(S)), the music's sound RAM no longer written, main RAM still changing (the CPU
  runs on), by 110 to 150 s after the load. `n2` at 115.7 MHz, loaded between them, played on into its next demo fight
  (335 s). Like the Atomiswave FPU builds that froze at 115.7 MHz (a path too slow for the overclock, docs/sh4.md
  there), but at the same moment each time.
- Toukon Retsuden 4: still the game's I/O BOARD ERROR: the MIE answering as the real one does (3e39ec3) did not fix it.
- Gundam and the other 3D games (Cosmic Smash, Cannon Spike, DOA2 Millennium, Giant Gram 2, Heavy Metal, Project
  Justice, Power Stone 2, Slashout, Spawn, Toy Fighter, Virtua Tennis, Virtua NBA, Virtua Striker 2, Mars TV, Mirai
  Yosou Studio) load and run their attracts; Power Stone still stops at the NAOMI logo; **WWF Royal Rumble now shows
  its title** (RUMBLE, INSERT COIN(S): on `n2` nothing). The credits some show (Gundam 5, Cannon Spike 7, Cosmic Smash
  5) are the owner's own, kept in their saved SRAM since the owner played them (2026-12-03 00:38 to 01:12).

### The Atomiswave port of 2026-12-04 (build `s2`)

The owner (2026-12-04): take the Atomiswave core's fixes and improvements that affect the NAOMI, with an eye on room,
and get more 2D and lighter 3D games to full speed. Commit 42410fa copies the Atomiswave repository's changes from
ece3455 (the last port) to 3d8bed4 as files, three-way from its sources, with the SH-4 at its 61b9a54 (the FPU of its
release 20261203f, qualified there at 115.7 MHz; the FPU's early start, a18fce1/3d8bed4, left out: it needs room):
- SH-4: FPU arithmetic and FTRV finish in the background, an FPU move waits only for its register (Demolish Fist's
  busy code 1.109x, Knights of Valour 1.094x on the Atomiswave).
- CPU clock: the PLL makes all four clocks at once and a clock switch picks one (`cpu_clk.sv`), so the PLL
  reconfiguration block (`pll_cfg`, about 600 ALMs, "Left as they are" in "Room" below) is gone with the four choices
  kept.
- AICA: the voices' wave reads through `aica_wcache.sv` (four ways, 16 KB, reading ahead), sized here for 8 MB (SA
  23); LP read and cleared as one. The NAOMI keeps Flycast's output level (the owner's `n2` test: audio good); the
  Atomiswave core went 18 dB lower by its owner's ear.
- PVR: four 8 MB list buffers at 0x3A400000; a picture's palette copied at its STARTRENDER; the renderer's copy of
  video memory with two sets of marks (only what was written before the STARTRENDER), sized for the NAOMI's 16 MB
  (`vram_snap.sv` VW 21) at 0x3C400000-0x3D400000.
- List builder and texture unit: a far-cornered rectangle of one look drawn; both pixels' lane addresses side by side.

The benches on the merged sources (the NAOMI sizes where a bench has them):

| Bench | Result |
|---|---|
| `tb_fpu` | 2.6 million operations, 0 differ |
| `tb_trace` (20 recordings, -fsca) | 16 pass; the 4 older recordings (dolphin_f1426, kov7sprt_f1999, kofxi_f2950, samsptk_f2950) stop where they stopped before the port, their re-recordings pass |
| HS3 `cpu_core_tb` | 122 tests pass |
| `tb_aicawave` (8 MB) | 284,321 passes compared, 0 differ |
| `tb_aicamem` (2 MB and 8 MB) | 2 million clocks, 0 words differ |
| `tb_voices` (7 traces), `tb_vdp` | 0 differ (on the Atomiswave repo's sources, it turned out: below) |
| `regress.sh` (renderer) | every frame and random run RTL = model; 54 of 54 pictures equal to the reference |
| `tb_snap` (8 MB and 16 MB) | 0 wrong |
| `tb_pvr` -palafter, -srlate | 0 pixels differ |

Three benches were fixed on the way (4c1939b): `tb_aicawave` expected the Atomiswave level and sound RAM's
place (now `NAOMI` by default, `AW=1` for the other); `tb_snap` was sized for 8 MB (now `VW`, 21 by default);
`tb_voices -lpread` missed the engine's one-clock `done` when it fell in an LP read's own clocks and then waited out its
timeout (a million clocks) for that sample, so its runs never finished (the Atomiswave bench has the same; told). And
every bench script here built into `~/build_aw`, the Atomiswave session's folders: now `~/build_naomi`.

The Atomiswave core's next four commits, the same way (eface52): far triangles sorted by their corner in range and a
pixel that adds nothing keeping the depth (Knights of Valour's summon there); ADPCM's step terms and key rate scaling
as the chip has them (caique-rtl's measurements); the OSD's **Test clock** (Off / 125 MHz, "may not work": a PLL of its
own in place of Clock's choice, status bit 13; the timers stay exact). Benches: `tb_voices -hw` on five traces of a
million samples, `tb_vstep`, `tb_vregs`, `tb_vdp`, `tb_aicawave` 0 differ; `tb_bus` 35,401 of 35,401; `regress.sh` as
above.

Build `s2` (the table above) came out at 99% and 0.511 ns short on the system clock. In its synthesis report the CH2
DMA's 32-beat FIFO (`holly_ch2.sv`, marked for an MLAB) was "uninferred due to unsupported read-during-write behavior":
2,048 flip-flops and their read multiplexers, about 1,000 ALMs (the Atomiswave core has the same; told). With
`no_rw_check`, as `afifo.sv` and `aw_bus.sv` have, it is an MLAB: the head is never read where a beat is written while
it is used (the FIFO path reads it only when not empty and asks for no more than fills it; the texture path writes a
chunk out only after all its beats came). And the joysticks are registered once in `Naomi.sv` before they go to the MIE
(s2's worst path, hps_io to the MIE's switches).

The Atomiswave core's next five commits, the same way (59be4a0, 1b5d2bf to cb14425; its 9a1b749 is 53e951f here):
far triangles sorted by their first corner again (its 0399eb5's corner in range hid Knights of Valour's beast and
holed its swirl; the pixel that adds nothing still leaves the depth), three of its failing CPU paths cut with the same
logic (the instruction cache's write collision found after the edge, MAC's alignment check from the operand's own low
bits, SHAD/SHLD's result at EX/MA's last select), an ADPCM decode's step size taken the clock after its read (a
system-clock path), `tb_voices`' LP reads; and `docs/sh4.md` gets the Atomiswave's sections since 2026-11-29 (the FPU
in the background and the rest, in `rtl` here since the first port). Benches: HS3 122/122, `tb_cache` 27/27, the FPU 0
differ; the trace bench on Demolish Fist, Isuka, KOF XI and The Rumble Fish in the same clocks as before; `tb_vstep`
(2 million voices), `tb_vdp`, `tb_vregs` 0 differ; `tb_voices -hw` on the four `aica7` traces 0 differ; the list
builder's four streams 0 words differ. Demolish Fist's trace past a million samples (further than the Atomiswave's
runs go) has 44,989 samples a step off in the mix before the output stage from sample 1,543,127, every voice's state
equal; the same before the port, on the Atomiswave's sources and against the plain Flycast model: an old difference,
some 15 bits below the output's last (the Atomiswave session traces it).

The AICA benches `run_voices`, `run_vstep`, `run_vdp`, `run_vregs`, `run_arm`, `run_intc`, `run_vreplay` and
`run_fpu` had built `/mnt/c/repos/atomiswave-mister/mister`'s sources, not these (`aica_vstep.sv` differs: 23-bit
sound addresses here), so their results above were the Atomiswave's; and `run_trace`, `run_cachetb`, `run_fpu` looked
for `ref/skmp_fpu` beside this repository, which has none. Both fixed (356eaa6: `R=` this repository, `REF=` the
Atomiswave's `ref`); the results in the paragraph above are on the NAOMI's own sources.

### The Atomiswave's CPU speed work of 2026-12-05 (build `s16`)

The owner (2026-12-05, overnight): when the Atomiswave session does more speed work, take it into the NAOMI core too.
Its four CPU commits of the night (a545d0c, 520865d, 528743c, d1ed3c8) cut the waits around the FPU; the NAOMI's
`int_pipe.sv`, `int_pipe_pkg.sv` and `sh4_fpu.sv` were its 54ffedc's exactly, so they are taken whole with the trace
bench's `tb_trace.cpp`, `trace_top.sv` and the new `fpu_pair.sv` (`run_fpu.sh` keeps the NAOMI's paths):
- an FPU value reader waits only for an older packet that writes what it reads (a register mask), not for any FPU
  packet ahead; FCMP holds only T's readers;
- FDIV, FSQRT and FSRRA run in a divider of their own (a second `sh4_fpu` with only those built in), so the adder and
  multiplier go on beside a division;
- FCMP compares in MA from the register reads (it took two clocks in the unit);
- a scalar FPU operation takes a load's or WB move's word straight from WB instead of waiting in ID.

Benches on the NAOMI's sources (`work/cpucheck.sh`, `work/cpuverdicts.sh`): `tb_fpu` 0 differ (FIPR, FTRV, 324,947
cancelled operations 0 wrong); HS3's `cpu_core_tb` 122 pass; every SH-4 recording as before (the four old ones stop
where they always did), their clocks against `s15`'s CPU: Knights of Valour -11.4%, Dolphin Blue -6.0%, Demolish
Fist -2.8%, The Rumble Fish -2.8%, The Rumble Fish 2 -2.4% and -0.7%, Metal Slug 6 -1.3%, KOF XI -0.3%, the others
-0.1%: the Atomiswave's own figures. The 3D games' FPU-heavy code gains most; the 2D games' busy code little.

On the Atomiswave's board (its build `20261205m-s4`, the same CPU with its own room work): qualified at 115.7 MHz in
all 27 of its games and Knights of Valour's tower intro, though its CPU was 0.30 ns short at the 73.6 MHz sign-off;
its active core from 2026-12-05 08:32. Its night's lesson holds here too: the sign-off slack has not told which
placements run at 115.7 MHz (three of its builds that met timing froze games there), so `s16` (CPU +0.121 ns) is
proven only by the NAOMI's own games at 115.7 MHz on the board (`work/run_s16_morning.sh`).

### The Atomiswave's work of 2026-12-06 to 12-11, and sound RAM in the SDRAM module (2026-12-11)

The owner (2026-12-11): take the Atomiswave's new speed work and its other commits into the NAOMI core, and put the
sound RAM in the SDRAM module to save room. Its commits 4642540..40a9162 were merged file by file (three-way, base
4642540), not copied whole:
- the TA FIFO (`ta_fifo.sv`): a whole picture's TA words in a 1 MB ring in DDR3 (NAOMI: byte 0x3A200000, `TAF_BASE`),
  bursts of 128 words, end-of-list interrupts as the word is taken;
- the PVR draws the next picture ahead of the list builder, render done at its time (`holly_pvr.sv`, `vram_snap.sv`);
- translucent triangles sorted per tile; a translucent pixel never puts the depth back, a mostly transparent one
  leaves it as it was; the early depth check (hidden runs of 8 or 4 pixels a clock); 1535 entries a tile; the list
  builder's timing changes (`aw2d_lb.sv` keeps the NAOMI's user tile clip beside the per-tile sort);
- the CPU: WB's FPU moves wait in MA, FMAC ordered from the exponents, FIPR/FTRV a clock shorter;
- the DDR3 arbiter's URGW (the CPU's waiting writes stop new reads); writes over reads stays off (`ddr_wovr` 0), as
  in the Atomiswave's release builds;
- Flip screen in the OSD (`O[16]`; status[14] is the NAOMI's Audio level, until 2026-12-19: `O[28:26]` from then, Auto / 0 / -6 / -12 /
  -18 dB, from 2026-12-22 also +6 and +12 dB (5 and 6: the owner, some games are quiet; `aica_top`'s `out_att` signed,
  the product shifted a place or two less before the same clamp; `tb_aicawave` with sound RAM in SDRAM at -att -2 to 3:
  60,321 samples compared each, 0 differ), Auto the header page's flags bits 4:2, else `AUD_DEF` in `Naomi.sv`, -6 dB, the owner's choice; naomi_netboot_converter.sh gives
  every Atomiswave conversion -18 dB, the Atomiswave core's output); the elastic vblank always on (from
  2026-12-17 the OSD's Elastic vblank, `O[25:24]` Auto / On / Off, as the Atomiswave's 6f833fc and d062daf: Auto off
  where the header page's flags bit 1 is set, which naomi_netboot_converter.sh's NO_ELASTIC sets for Metal Slug 6
  and Dirty Pigskin Football);
- the NVRAM upload's read request a clock after its compare.
Not taken: the Atomiswave's SH-4 peripherals room change (5ed6bba): the NAOMI has its own (283362e, ee15290).

Sound RAM in the SDRAM module (`AW_SND_SDRAM`, on in `Naomi.qsf`; the core now needs the SDRAM board): the voices and
the ARM read the chip straight (no wave cache, no ARM data cache; about 1,000 ALMs on the Atomiswave). `aica_sdram.sv`
takes the RAM's width as `SW`: the NAOMI's 8 MB is halfword h at bank h[21:20], row h[19:9] (11-bit rows: A11/A12
carry DQM), column h[8:0]. The SH-4's bus and the G2 DMA reach it by address; the cartridge's G1 DMA (master 10)
still goes to DDR3 only, which is right if the games' G1 DMA writes only main RAM (not seen otherwise).

Benches on the merged sources: `tb_asdram` 2 MB, 8 MB and 8 MB with a busy ARM: 0 wrong; `tb_aicawave` with sound
RAM in DDR3 and in SDRAM: 0 differ (SDRAM 0 timing errors); `ta_fifo` default and small: pass; `tb_scan` 480i and
240p, and Flip: ok; `tb_snap` 16 MB and 8 MB: 0 wrong; `work/cpucheck.sh`: `tb_fpu` 0 differ, every recording 0
differ (the four old ones stop where they always did), HS3 122 pass; `sim/aw2d/regress.sh`: every check 0 differ.
Capcom vs. SNK on the whole machine, old sources against the merged ones with `AW_SND_SDRAM`: the same picture at
every 30th field through 240 (the run was stopped there by a WSL restart).

### Room and builds `t1`-`t6` (2026-12-12/13)

The owner (2026-12-12): more room, 93% being ideal for new builds, but no speed feature off unless the NAOMI's games
lose nothing by it (the early depth check, the FPU divider, the TA FIFO, the picture ahead and the per-tile sort stay).
Taken: the background's colour and depth and the bus's line buffer in MLABs (c402386); the framework's DC blocker out
(889055d, the owner: "You can switch it off"); the texel format and `c_fill` registered in the texture unit (70c288c:
from `ctl` straight they were the system clock's worst path, 11.9 ns; a clock late is safe as `ctl`'s bits 32-60
change only in S_SWAP after the drain). Quartus's ALM count moves several hundred ALMs fit to fit with the same
design (the fitter duplicates logic around failing paths), so compare per entity (`.fit.rpt`'s resource table).

| Build | Sources, seed | Result |
|---|---|---|
| `t1` | cbab771, 9 | 41,218 ALMs (98%). The system clock 0.292 ns short, the CPU 0.297 to spare |
| `t3` | 889055d, 9 | 41,554 ALMs (99%): the fitter grew the texture unit by 528 around the failing path. The system clock 0.281 short |
| `t4` | 70c288c, 9 | **40,637 ALMs (97%)**. Timing **met**: the system clock 0.047, the CPU 0.194, hold met. On the MMS2 at 115.7 MHz (`work/check_t4.sh`, all 33 games: the 8 netboot images and every MRA in `_DV1` and `_DV1/_preliminary`, the board held for the whole run, the owner's go): 29 run; Cosmic Smash, Giant Gram 2, Gundam and Toy Fighter stop (black, main RAM still). Again (`t4r`): the first three run, **Gundam stops again**. **Fails** the 115.7 rule: a placement too slow on this chip, as `s16`/`s18` |
| `t5` | 70c288c, 4 | 41,166 ALMs (98%). The CPU 0.321 ns short. Not for the board |
| `t6` | 70c288c, 11 | 40,610 ALMs (97%). The CPU 0.691 short, the system clock 0.598. Not for the board |
| `t7`, `t9`, `t11` | 70c288c, seeds 1, 3, 5, the fitter alone seeing the CPU clock 0.5 ns and the system clock 0.15 ns tighter (as the Atomiswave's qualified builds) | 97-98%. None met: `t7` 0.024 ns short, `t9` 0.137, `t11` 0.288 |
| `t8` | 70c288c, seed 2, as `t7` | 41,172 ALMs (98%). Timing **met**: the CPU 0.156 ns, the system clock 0.031, hold 0.208. On the MMS2 at 115.7 MHz (`work/check_t4.sh t8`, 2026-12-13 12:40-14:25): **all 33 games run**, Gundam to its title. **A candidate** (`work/candidates`, md5 be02fe61dfcf3b5fc3ffeb7fe418add4) |

Logs `work/board/t4_log_q.txt`, `t4r_log_q.txt`; reports `work/sta/t3`, `t4`; results `work/exp/N2_out`, `N_out`.
The music check of `check_board2.sh` reads sound RAM in DDR3 and means nothing with `AW_SND_SDRAM`.
Seed builds can also run on the owner's second PC (Quartus 17.0.2 Lite): `work/remote_pkg/naomi_70c288c.zip` holds the
sources and `seeds.sh` (the same fitter-only over-constraint; seeds 8-13 handed over).

### The Capcom games' music, and builds `t13`-`t49` and `pc5` (2026-12-13/14)

The owner on `t8` (2026-12-13): intro music missing in almost all games (Project Justice and Power Stone 2: no title
music), sound effects mostly working but crackling at times (Giga Wing 2 a lot), the NAOMI logo's sound perfect; the
Atomiswave core does not have it. The cause: with sound RAM in the SDRAM module (`AW_SND_SDRAM`) only the CPU's bus
(master 1) and G2 (11) were routed there by address; the ROM board's G1 DMA (master 9) still wrote sound RAM's old
place in DDR3, which nothing reads any more. The Capcom games stream their music from the cartridge into sound RAM so
(Capcom vs. SNK: 8 KB at a time to 0x00FCFE00 and on, MAME). The Atomiswave's cartridge DMA (`aw_cart.sv`) writes only
main RAM (`MAIN_BASE`), so its core never had the path.
- ce26a7d: `aica_sdram` with `NP` beat ports (the NAOMI 3: the cartridge's G1 DMA too); `tb_asdram` with `NP=3` PASS.
- aac2019: the cartridge's sound RAM choice and word straight from the chunk's address bits (`m_snd`, `m_soff`), not
  from `m_addr`; `tb_ncart` checks them on every access (0 disagree in 196,834).
- 8f77f9f: `ce26a7d`'s builds failed the system clock on the voices' read address, the kept pair's compare, `ask_v`,
  the row mux and 3.9 ns to `sd_a` in the pins' registers; the ACTIVE's row and bank now come from who asks
  (`ask_vr`), and the ARM and the beat ports wait while a voice asks (`tb_asdram`: voices 7.06 -> 7.09 clocks each,
  longest 24 as before).

| Builds | Sources, fitter over-constraint (CPU, system) | Result |
|---|---|---|
| `t13`-`t24`, and seeds 8, 10-13 on the second PC | ce26a7d, 0.5, 0.15 | none met; the best 0.347 ns short. Worst system paths: the voices to `sd_a` |
| `t25`-`t32` | 8f77f9f, 0.5, 0.15 | none met: the system clock met in three, the CPU short in all (0.11-0.75), its own paths (`int_pipe`'s forwarding to T) |
| `t33`-`t49`, and seeds 9-14 on the second PC | 8f77f9f, 0.5 or 0.7, 0.15 to 0.4 | none met: with the CPU at 0.7 it met in half of them, but then the system clock missed (the texture unit, the voices to `sd_cmd`), and the other way round |
| `pc5` | 8f77f9f, seed 5 on the second PC, 0.7, 0.3 | 40,538 ALMs (97%). Timing **met**: the CPU 0.377 ns, the system clock 0.061, hold 0.228. On the MMS2 at 115.7 MHz (`work/check_t4.sh pc5`, 2026-12-14 16:54-18:41): **all 33 games run**. On the share as `NaomiDV1_20261214.rbf`; the owner checks the music by ear |

A failed build's worst paths: `work/sta/<tag>/paths.txt` (from `t31`). The fitter's time grows with the
over-constraint: 50-60 minutes a seed at 0.5/0.15, 90-140 at 0.7/0.3 (here with three fits at once).

### Builds `fx1`-`fz9`, room, and 125 MHz as Clock's fifth choice (2026-12-15/16)

The 2026-12-15 speed work (`docs/sh4.md`: the Maple bus option, FDIV in 8 clocks, FIPR's slot, FMAC's zero sign, then
the T base) placed at 97-99%; none met:

| Build | Sources, seed, fitter over-constraint (CPU, system) | Result |
|---|---|---|
| `fx1` | a94f42c, 5, 0.7, 0.3 | 41,047 ALMs (98%). The CPU 0.683 ns short (123 of 168 failing paths from the FPU register file's read address through the FCMP into `r_t`), the system clock 0.232 |
| `fx2` | a94f42c, 3, 0.5, 0.15 | 40,669 ALMs (97%). The system clock 0.462 short (`hold` -> `aw_nvram`'s read -> the arbiter's grant -> `m_busy[13]` -> the TA FIFO's `bres`), the CPU 0.098 (DT's T: a forwarded operand through the adder into `r_t`) |
| `fy5` | f12be1a, 5, 0.7, 0.3 | 41,427 ALMs (99%). The CPU 0.209 short, the system clock 0.103, one path each |
| `fz9` | f12be1a, 9, 0.6, 0.15 | 41,407 ALMs (99%). The CPU 0.554 short, the system clock 0.326 |
| `fy9`, `fz3` | f12be1a, 9 and 3 | stopped in the fit for 34b61f4; its `ga5`, `gb3` stopped in synthesis for 50430f2 |

Per entity (`fy5` against `t49`): the 8-clock FDIV 313 ALMs, 460 LUTs and 6 DSP blocks of `u_fdiv`; the rest of
`int_pipe` about 99 LUTs (FIPR's slot, the T path); the renderer's +233 to +327 ALMs packing (only +98 LUTs).

The owner (2026-12-16): "Yes, try without FDIV", "I want us to have that 125MHz option" (it never had a good
build to be tried in), and room first, "to make all above work and meet timings with the upcoming build". So:
- FDIV back to two bits a clock (96fdb9b): -313 ALMs, -6 DSP blocks.
- 125 MHz back (c92dbe2, reverting s6's 9a92648), first as the separate Test clock of s3/s4, then, the owner the same
  night: "Don't keep 125MHz as a test clock like before. Put it under same switch": **Clock's fifth choice** (50430f2),
  "125 MHz: May not work". Its own PLL (`rtl/pll/pll_cpu125.v`: 810 MHz has no divider for it) into `cpu_clk.sv`'s
  multiplexer as a fifth clock; `Naomi.sdc` keeps it asynchronous to the rest and exclusive with the other four, and
  analyses none of its paths (only 73.64 MHz's). For the boards that may run it (made for the MiSTercade v1 and v2);
  not running on the MMS2 is fine (the owner, 2026-12-04 and 12-16). Five choices need three bits, and bit 10 beside
  the old 9:8 is Autosave NVRAM (grown into it, an old CFG with Autosave Off would land on 125 MHz unasked), so Clock
  is status 21:19 now (CFG byte 2, bits 3-5), bits no core used before: every game's saved clock reads 73.6 MHz once
  on the new core. Bits 9:8 and 13 stay unused, as old CFGs and scripts still set them. The board scripts
  (`check_board*.sh`, `pics.sh`, `fx/rate_maple.sh`, `rate_series.sh`, `rate_probe.sh`) write both places, for old
  cores and new: byte 1 bits 0-1 (and bit 5 for sel 4) and byte 2 bits 3-5. **Out again** (2026-12-19, the owner: it
  hangs on the MiSTercade, on `lf14` as on `he14`): four choices, Clock back in status 9:8 where the release 20261214
  has it, so its users keep their saved clocks; 21:19 left unused.
- The running T's late values at `r_t`'s input and DT's T from Rn == 1 (7e92e0f), and one adder each for the ALU and
  DIV1 (34b61f4: yosys's count 299 adder cells and 228 LUTs -> 68 and 146), `docs/sh4.md`.

What else could go, looked over (2026-12-16), nothing that keeps every feature and the speed: the framework's options
are all off already (ALSA, YC, the adaptive scanlines, the audio filter, the DC blocker, HDMI, the downscaler's
filter); the debug logic is all under `AW_DBGLOG`; `u_fdiv` builds only its three operations; the PVR's registers
are in an M10K; `aw_nvram` (saves), `video_calc` (the DV1 pixel repetition) and the OSD are needed; the 12 RAMs the
map report leaves in logic are all small. What would free room at a cost (the owner's call): the background divider
`u_fdiv` (FDIV, FSQRT, FSRRA in the main unit again) 594 ALMs; the second-level cache 498 ALMs and 140 M10K; one
divider for the list builder's dz/dx and dz/dy in place of two, about 250; FIPR's slot about 100.

Placed from 2026-12-16 01:04, 50430f2 (all of the above): `ha*` in `N2` with the fitter's over-constraint 0.7 / 0.3
ns (seeds 5, 9, 2, 4, 7), `hb*` in `N` with 0.5 / 0.15 (seeds 3, 6, 8, 1, 11), each a seed at a time until one meets
every clock (`work/fx/sweep2.sh`: a missed seed's paths into `work/sta/<tag>`); for the second PC
`work/remote_pkg/naomi_50430f2.zip` (seeds 12-17).

| Build | Setup slack: CPU / system (ns) | ALMs | On the board at 115.7 MHz |
|---|---|---|---|
| `ha5` (0.7 / 0.3, seed 5) | -0.131 / -0.231 | | (missed) |
| `hb3` (0.5 / 0.15, seed 3) | **+0.173 / +0.012**, every hold met (+0.249) | 40,310 (96%), 542 M10K, 87 DSP | **ERROR 03** on 2 boots of 3 |

`hb3` meets every clock, the first build since `pc5`, about 1,100 ALMs smaller than `fy5`/`fz9` (f12be1a). The
qualification (`check_t4.sh`, 2026-12-16 02:19) stopped at its first two games: Ikaruga (Port) and Ikaruga (GDL-0010,
netboot) both stopped in the BIOS at "ERROR 03 / BOARD MALFUNCTIONING", the main board's serial number read from the
X76F100 failing (run r6 above), where `pc5` runs both at 115.7 MHz. Ikaruga (Port) alone on `hb3`: normal at 73.6 MHz
(the attract), normal again at 115.7 (02:29). No other board run in `work/board` ever showed that screen. The clock
switch takes the same 115.7 MHz clock at sel 3 as before 125 MHz came in (its multiplexer has a fifth input, nothing
else changed for sel 0-3); `hb3`'s worst CPU paths at 73.6 MHz are the usual ones (the cache's read data into the
register write-back, +0.173; the branch target into the PC, +0.180), none in the new T logic or adder. So an
intermittent failure of this placement at the overclock, and not one the CPU's slack at 73.6 MHz foretells: `t8`
(+0.156) and `s30c` (+0.020) ran every game at 115.7 MHz. Port A reaches the X76F100 through two flip-flops a bit
(`cpu_bridge.sv`) and a filter that takes a value held for two system clocks (`aw_sys.sv`); between the CPU and
system clocks (asynchronous) nothing bounds those bits' routing, so their skew is the placement's: a suspect, not
checked (`hb3`'s database was overwritten before it could be). Not qualified. The seeds went on (`work/fx/sweep3.sh`)
for a while with a floor of `pc5`'s +0.377 on the CPU's slack, from a candidates rule the owner never made. The
owner (2026-12-16): "I have only said both cpu and system should be positive. More the better. And ofc every game
should run in 115MHz at least." So any placement that meets every clock (setup and hold) is one to qualify, its rbf
kept; of several, the one with the most CPU slack first. On 125 MHz the owner guessed timing might need to be met
with more to spare. Scaled from `s30c` (every game at 115.7 MHz with +0.020 at 73.6: paths of 13.56 model-ns run in
8.64 ns), 8.00 ns would want paths of about 12.56, a CPU slack near +1.0 ns at 73.6 MHz; no recent build is near.

| Build | CPU / system (ns) | | Build | CPU / system (ns) |
|---|---|---|---|---|
| `ha9` (0.7 / 0.3) | +0.128 / +0.187, met (39,921 ALMs) | | `hc2` (0.8 / 0.15) | -0.255 / -0.237 |
| `hb6` (0.5 / 0.15) | +0.463 / -0.687 | | `hc4` | +0.178 / -0.621 |
| `hb8` | +0.144 / -0.069 | | `hc7` | +0.089 / -0.223 |
| `hb1` | -0.015 / -0.710 | | | |
| `hb11` | +0.074 / -0.371 | | | |

Nine placements, two meeting every clock, both with the CPU under +0.2; the misses are mostly the system clock
(the texture unit's and the list builder's paths into M10Ks), and in `ha9` and `hc2` the CPU's worst path is
`bgf_dst` (the background divider's destination) into `r_t`.

More placements (2026-12-16 06:50-13:40), CPU / system: at 0.6 / 0.3 `hd2` +0.295 / -0.453, `hd4` +0.188 / -0.174,
`hd5` -0.085 / -0.365, `hd7` +0.275 / +0.248 but a system-clock hold of -0.072 (TNS -1.44), `hd9` +0.259 / -0.180,
`hd13` +0.177 / -0.333, `he16` +0.234 / -0.306, and **`he14` +0.159 / +0.006, every clock met** (hold +0.241; 40,312
ALMs); at 0.7 / 0.3 `ha2` -0.287 / +0.021, `ha4` -0.044 / -0.336, `ha7` +0.229 / -0.495, `ha11` -0.719 / -0.605;
`ha9` rebuilt in `N` as `ha9r` came out the same to the picosecond (+0.128 / +0.187, 39,921 ALMs: a seed and
its settings give the same placement in either clone). 23 placements of 50430f2, three meeting every clock.

**`he14` qualified** (`work/check_t4.sh he14`, 2026-12-16 12:19-14:06): all 33 games at 115.7 MHz, main RAM
changing on 12 samples of 12 in each, both Ikaruga games included; a contact sheet of every game's last picture
beside `pc5`'s showed the same states. On the share since 14:16 as `NaomiDV1_20261216.rbf`, `pc5` kept in
`work/exp/keep`; `work/candidates/Naomi_20261216he14_DV1.rbf`. **`ha9r` did not** (asked for by the owner after
`he14`, 14:06): Ikaruga (Port) and Ikaruga (GDL-0010) both stayed on a black picture, main RAM unchanged from the
first sample, which is earlier than `hb3`'s ERROR 03 (the BIOS's logo never drawn); the board read `ha9r`'s rbf
whole (md5 checked on the board), and `he14` run on Ikaruga (Port) right after ran normally, so neither a stale
read of the share nor the board (no DDR3 wedge). Three placements met every clock and passed or failed at 115.7
MHz with no order in their slack at 73.6 MHz: `ha9r` +0.128 failed, `he14` +0.159 passed, `hb3` +0.173 failed.
Later placements of 50430f2, all missing: `hd15` +0.118 / -0.223, `hd17` -0.009 / -1.091, `he18` +0.291 / -0.407,
`he20` +0.128 / -0.019 (the sweeps stopped at 16:20 for the next change).

**The list builder's one divider** (54a7c63, the owner's choice of room trim, 2026-12-16): an attribute's two steps
divided in turn by one `aw2d_lb_div` instead of side by side by two. yosys (`synth_intel_alm`, the module alone):
555 fewer LUT and adder cells, 201 fewer registers, about 300 ALMs. Same lists word for word (`tb_lb`: 116 captured
3D frames, the 865 other captured streams, random streams with the memory busy and the stream gapped). The cost is the list
builder's time in 3D pictures, where the division was the longest of an attribute's steps: +28 to +38% in the heavy
frames (Demolish Fist's heaviest 1.21 -> 1.67 million clocks, Dolphin Blue's 0.94 -> 1.24, Bass Fishing's 1.20 ->
1.59, Extreme Hunting 2's 0.23 -> 0.31), +4% in The Rumble Fish's fights and Clay Challenge. Whether a game waits
for it on the board is what the picture timing build below shows (the TA's FIFO in DDR3 holds up to 512K words, and
the release takes its end-of-list interrupts at the input, so the CPU waits on it only through a full FIFO, a
picture's hand-off, or a STARTRENDER whose lists are not built yet). **Dropped** (the owner, 2026-12-16 evening,
reverted on main): the picture timing build (`jq14`, below; `speed.md`, "What a heavy picture waits on") showed the
list builder's tail after the CPU's last end of list at 5-14% of a heavy picture in Confidential Mission, Cannon
Spike and CvS, 24% in Virtua Tennis, so a third longer would cost those pictures about 2 to 8%. Its two placements
missed or were stopped: `ja14` (seed 14, 0.6 / 0.3) +0.248 / -0.192 (40,049 ALMs, 263 fewer than `he14`), `jb3`
stopped.

**The picture timing build** (`NAOMI_DBGPIC=1`, not for release; `rtl/pic_log.sv`, `tools/board/awpic.py`): where a
heavy picture's time goes. `dbg_log.sv`'s ring (byte 0x39C00000, 2^17 records after the count word, as `awlog.py`
reads it) without the register accesses. Each record is {field[6:0], 1, address[23:0], data[31:0]}; an event's
data is the system clock's count when it is logged (32 bits at 81 MHz, a clock or a few after the event):

| Address | Event | | Address | Event |
|---|---|---|---|---|
| FFFF40 | STARTRENDER | | FFFF47 | the scan-out at the vblank-in line |
| FFFF41 | TA_LIST_INIT | | FFFF48 | vblank-in raised (after the elastic wait) |
| FFFF42 | the lists built (the list builder's last word written) | | FFFF49 | render done raised (Flycast's delay, stretched) |
| FFFF43, FFFF44 | a field's drawing starts (FFFF44: a render to texture's) | | FFFF4A | the waiting picture shown from this blank |
| FFFF45, FFFF46 | that drawing done | | FFFF50+l, FFFF58+l | an end of list l at the TA's input, in the list builder (l: 0 opaque, 1 its modifiers, 2 translucent, 3 its modifiers, 4 punch-through) |

After each STARTRENDER 13 counters follow, running from reset (32 bits, wrapping), the CPU's as they were at the
STARTRENDER (crossed as held copies): FFFF60 the CPU's clocks, FFFF61 its instructions retired, FFFF62-64 the
clocks its bus waited (a request not taken, or a read's first beat not back) for main RAM, the TA's area
(10000000-13FFFFFF) and the rest; then in system clocks FFFF65 the TA's input waiting on a full FIFO, FFFF66 on a
picture's hand-off, FFFF67 words waiting at the list builder's input, FFFF68 the CPU bus's DDR3 reads waiting for
the arbiter, FFFF69 for their first beat; then the CPU's again (from a second build, `jr14`, 2026-12-16: the main
RAM wait split): FFFF6A the clocks of FFFF62 on a write (its request not taken), FFFF6B those while a second-level
miss's lines read ahead arrive behind the CPU's back (`sh4_l2.sv`'s `bk_act`), FFFF6C the second-level cache's misses
(line and single reads not found). `awpic.py` makes a line a picture (STARTRENDER to STARTRENDER): its time,
the vblank-in lines in it and the elastic wait, the next scene's sending (its TA_LIST_INIT to its last end of list
at the input) and the list builder's lag behind that, STARTRENDER to the swap, the first field's drawing, render
done, the CPU's clock, clocks an instruction and bus waits, and the system side's waits; then the sums. Checked by
`sim/sys/tb_piclog.cpp` (random events, waits and bus traffic on the two clocks: each event logged once, at most
three clocks late; each STARTRENDER's counters as counted).

**The second-level cache over all 32 MB (2026-12-16).** `jr3` on the board (`speed.md`, "The main RAM wait split"):
in Confidential Mission, Cannon Spike and Capcom vs. SNK a read miss costs a flat 90-120 CPU clocks at every load,
and heavy pictures have about four times the misses; in Virtua Tennis it is 250-400 clocks, with its CPU's DDR3 reads
two to three times those of the others per miss. `sh4_l2.sv` held only main RAM's first 16 MB on the NAOMI (written
for the Atomiswave's 16 MB): every read of 0D000000-0DFFFFFF went past it to DDR3, without reading ahead and not
counted as a miss, and VT's data lie above its code (0C020000-0C420000). Now its tags are the address's bits 24:16
(line numbers bits 24:5, a set's tags' word 21 bits: one more M10K) and `cpu_bridge.sv` sends the other masters'
writes as tokens for all 32 MB. `sim/sys/run_bus.sh` with `VDEFS=+define+NAOMI` (new: the NAOMI build, main RAM's 32 MB
and its mirrors alone, the other masters' writes there): the old and the new cache pass at 72 and 115.7 MHz, read
ahead and down (l2mode 0-2, 200,000 transactions, about 450,000 checks, 10,000 foreign writes each); the Atomiswave
build of the bench passes as before.

**Off again: the 32 MB cache behind `NAOMI_L2_32M` (2026-12-17).** `kx14` (91196c7 with `ddr_wovr` 3'b011, seed 14:
system clock 0.000, CPU +0.122, put to the qualification on the owner's word) stood still at 115.7 MHz in Ikaruga
(GDL-0010), Puyo Pop Fever, Puyo Puyo Da!, Guilty Gear X (netboot), Capcom vs. SNK and Cosmic Smash: main RAM's first
MB unchanged on all 12 samples, on the BIOS's logo or a blank screen. Ikaruga (Port), both Capcom vs. SNK 2, Marvel vs.
Capcom 2 (netboot) and Cannon Spike ran (the run was stopped there). At 73.6 MHz (sel 0, a one-off the owner allowed)
the four netboot games ran, so it is the clock, not the logic. The games that ran keep to main RAM's first 16 MB (the
port is a Dreamcast disc); in the others the tags' new bit, the address's bit 24, changes, and the path from the tags'
RAM through the hit to the CPU's answer (+1.06 ns at 73.64 MHz in the model, where the core's worst is +0.12) does not
hold at 115.7. The 32 MB form is kept behind the macro `NAOMI_L2_32M` (not in `Naomi.qsf`; the bench with
`VDEFS="+define+NAOMI +define+NAOMI_L2_32M"`); the build holds the first 16 MB as before. It needs its hit path cut
(the hit registered: a CPU clock more per hit) before it goes on the board again.

**Writes over reads off again (2026-12-17).** `kz3` (daa1291: the 16 MB cache, `ddr_wovr` 3'b011, render done's count
over two clocks and CH2's `pend` chosen last; seed 3: CPU +0.311, system +0.345) stood still at 115.7 MHz on its first
game, Ikaruga (Port), which `kx14` ran and he14 (`ddr_wovr` off) runs: main RAM's first MB unchanged on all 12 samples,
a picture of the game's demo left on the screen. Ikaruga (GDL-0010) after it ran (10 of 10 changes), so not a wedged
board; the run was stopped there. The one release change `kx14` and `kz3` share against he14 is writes over reads,
which had never been on the board alone (`kw3` and `kw14` missed timing). A pass at 73.6 MHz does not clear it: a write
overtaking a read can be a race that only shows at some ratio of the CPU's clock to the memory's (the CPU and its
write-backs 1.6 times as fast at 115.7). So `kx14`'s verdict on the 32 MB cache is open too. `ddr_wovr` is 3'b000 again
until it is cleared. Run again on the 32 real games without the port (`kz3r`, `work/check_t5.sh`, 11:18-11:32, the
owner asked): Ikaruga (GDL-0010) and Puyo Pop Fever ran, **Puyo Puyo Da! stood still** on its attract's ranking
screen (main RAM still on all 12 samples; he14: 11 of 11 changes), Capcom vs. SNK 2 (USA) ran after it, and the run
was stopped: kz3 fails. `kx14` stood still in Puyo Puyo Da! too (a grey screen there). **The diagnostic** (the
owner's word, 12:34-12:40, `work/diag_puyoda.sh`, one board lock): `la3` (5d63a4e: kz3's timing fixes and the
16 MB cache with `ddr_wovr` 3'b000; a diagnostic, never a candidate: its system clock 0.295 ns short at sign-off,
the texture cache's tag writes) **ran Puyo Puyo Da!** at 115.7 MHz, 11 of 11 changes, into the attract's demo
(stage 1); he14 right after it on the same board, 11 of 11. That points to writes over reads as what froze `kx14` and
`kz3` there (one run of one game, on another placement: `la14`'s qualification, if it meets timing, is the test).
`la14` missed the system clock (-0.280 ns), so no qualification. On the Atomiswave no 115.7 MHz freeze ever followed
the switch: its one test in one placement (20261210e_sw) froze the same games either way, so two frozen placements
with it on against two good ones with it off is what placement alone can give. **The switch build** (`wsw3`: 787da2d
with `NAOMI_WOVRSW`, seed 3, both clocks met, system +0.096 ns, CPU +0.408 ns; `work/check_wsw.sh`, one board lock,
2026-12-17 16:44-17:33): at 115.7 MHz, Puyo Puyo Da! with it on three times and off twice, then Ikaruga
GDL-0010, Puyo Pop Fever, Guilty Gear X, Capcom Vs. SNK (Rev C) and Cosmic Smash each on and off, all 11 of 11; he14
on Puyo Puyo Da! after them, 11 of 11. Nothing stood still either way in this placement, where `kz3` and `kx14`
(with it on) stood still in Puyo Puyo Da! and `kx14` in the other five too: weak evidence that writes over reads is
not the cause, no proof. `wsw3` also has the DDR3 port terminator's fix (94a7197), which `kz3` and `kx14` lacked: its
old copy miscounts a burst whose last beat meets waitrequest, which writes over reads makes likelier (write bursts
while reads are in flight), and the miscount bites at the next reset, a game's load. Writes over reads comes back
only in a release candidate that passes the 115.7 MHz qualification on its own placement.
**What it buys** (wsw3, 2026-12-17 20:07-22:44, `work/rate_wsw.sh`, `rate_wsw2.sh`: 480i, attract, 300 s, 115.7 MHz;
the game's counter a second over the run, then over the slowest third of its 10 s windows, off against on): Cannon
Spike 47.8 / 37.3 against 49.6 / 41.3 (+3.8%, heavy +10.7%), Sega Tetris 55.1 / 51.4 against 56.5 / 52.5 (+2.5%,
+2.2%), Giant Gram 2000 54.8 and 55.5 against 56.7 and 56.6 (+2.5%; bit 0 alone 55.9, bit 1 alone 55.0), Moeru
Casinyo 49.3 / 36.8 against 51.1 / 39.8 (+3.7%, +8.2%). In the same placement Capcom Vs. SNK Pro (GDL-0004) and Heavy
Metal: Geomatrix stood still in their intros either way, and Giant Gram stood still with it on in one run of three
(about 130 s after the load); Puyo Puyo Da! ran right after each, and he14 runs all three (Giant Gram through 300 s).
With it off, wsw3's logic in play is he14's but for render done a clock later (391f544): the cartridge cache's 32 MB
form is behind a macro, CH2's and the TA FIFO's counts are the same sums, the Bus time at Real is the same count, and
the DDR3 port's terminator acts only while the HPS holds the reset. So those two are wsw3's placement, most likely.
The qualification (`work/check_t6.sh`) gained both games: Capcom Vs. SNK Pro second, Giant Gram third with its samples
after 300 s (34 real games).

**`mv3` and `mv14`** (2026-12-19, 7800884: `lf14`'s code with the 8-clock FDIV, YUV422 textures and the 240p render to
texture; 0.6 / 0.3 ns): `mv3` (seed 3) meets every clock, CPU +0.345, system +0.223, hold +0.222, 39,950 ALMs (95%),
546 M10K, 102 DSP. **Not qualified** (`work/check_t6.sh mv3`, 16:15-16:28): Ikaruga (GDL-0010) ran, then Capcom Vs. SNK
Pro stood still in its title's logo and Giant Gram 2000 stood still, main RAM the same in 12 samples of 12 in both;
`lf14` on Capcom Vs. SNK Pro right after on the same board, 12 of 12. `mv14` (seed 14) misses the system clock by 0.116
ns on one register (`aw2d_tex`'s `c6[2][28]`; the next path off it meets it), so never a candidate, but the same code
on another placement: Capcom Vs. SNK Pro, Giant Gram 2000 (300 s) and Toy Fighter ran, 12 of 12 each. So `mv3`'s
placement froze them, not the new code; `wsw3`, which froze the same two, was seed 3 too. `mv3`'s divider is not near
its limit (+1.29 ns to its nearest register; the CPU's worst paths go from `fpscr_r` into the decoded instruction).

**Room, double precision, the cache over 32 MB** (2026-12-19/20). `fw11` and `fw14` (82706c0: `mv3`'s code with its
late paths cut; seeds 11 and 14) missed the system clock, by 0.530 ns on 18 paths and by 0.113 ns on two; 165d8f3 cuts
those (the texture unit's stall, its request and palette format from registers, the save flag). Then, for one build:
- the Atomiswave's room work of 19-20 December (29ce51b to 332c839 without c1dc37f, and 351d49b), merged file by file:
  about 2,500 ALMs by its synthesis estimates;
- its 753e699 (a triangle's line ends where an edge leaves it: 2.92% fewer renderer clocks there);
- its double precision for Faster Than Speed (`sh4_dpu.sv`; FSQRT and FCNVDS stay illegal with PR = 1; FDIV joined it on
  2026-12-22 for gcc's division helpers, `__udivsi3_i4` and `__sdivsi3_i4`, which Rhythm Tengoku calls; its result
  reached the register only after a second fix the same day, `fw_dbl_of` in `int_pipe.sv`, found by
  `sim/sh4/tb_divfp.cpp`: the helper had given 0 for every quotient, and the game's allocator then linked a list
  over its own code until an illegal instruction at 0C110760). The unit
  also waits for a FIPR under way (the NAOMI's slot), and a single FCMP's T reaches the running T a clock later, from a
  register, which the advance rails (the NAOMI's) take with the rest;
- the second-level cache over all 32 MB of main RAM again (`sh4_l2.sv`), no macro: **header flags bit 5** (the page's
  flags word, 0x20) keeps it to the first 16 MB. No .mra sets it. It is there so that one build can be tried both ways
  on the board: `kx14`'s freezes (above) came with writes over reads on and without the DDR3 terminator's fix, so they
  say nothing certain about the cache. `run_bus.sh` passes with it clear and set.

**`na14`** (174f504, all of the above, seed 14, over-constraint 0.6/0.4 ns): met every clock, the CPU by 0.105 ns and the
system by 0.333, hold 0.148; 38,579 ALMs (92%; `fw14` 39,360, 94%), 547 RAM blocks, 101 DSP blocks. In simulation the
whole machine runs Capcom vs. SNK from reset, with a second reset under way, and Giga Wing 2 into its own code. **Not
qualified** (`work/check_t6.sh na14`, 2026-12-20 10:06-10:12): Ikaruga (GDL-0010) and Capcom Vs. SNK Pro stood still at
boot at 115.7 MHz, a black screen, main RAM's first MB going between two values only; the run was stopped there. `lf14`
ran Ikaruga after a restart of the MiSTer, 12 of 12 (no DDR3 wedge). Open: this placement, or the 32 MB cache (`kx14`,
with it, stood still in Ikaruga too). `tn11` tells them apart, then `work/diag_tn11.sh` (header flag 0x20).

**Giga Wing 2's square bullets** (2026-12-20, the owner's finding: glitches on the shots). Its round bullets are in the
punch-through list, which the core drew as opaque: the texels around the circle, alpha 0, came out pink. The tile core
now has that list's alpha test (PT_ALPHA_REF at STARTRENDER; `renderer2d.md`). Checked on the PC: 6.8 million pixels of
random scenes with such primitives 0 different from the model, the list builder's random sets 0 words, and the game's
attract now with its bullets as MAME draws them. Of 186 saved frames of games only this one's hold the list. Not seen on
the board yet.

**`pt11`** (1b6f368, with the bullets, seed 11, 0.6/0.4 ns) missed: the CPU +0.447 ns, the system clock -0.084 ns, at one
register only (everything else +0.203 and better); 37,916 ALMs (90%). The register is the texture unit's "a request
waits" (`tx_ne`), reached from the machine's reset and, at -0.044 ns, from the cartridge's DMA state through the memory
arbiter. The reset's path could not do harm, the other is a real one, so no exception in `Naomi.sdc`: its two next values
now stand ready and the memory's answer only picks one (`d5698fa`, the same values in every clock). Build `tn11`, seed 11,
has it.

**`tn11`** (d5698fa, seed 11, 0.6/0.4 ns): met every clock, the widest margins so far: the CPU +0.600 ns, the system clock
+0.425, hold +0.171; 37,899 ALMs (90%), 547 RAM blocks, 101 DSP blocks. Not on the board yet. `tn14` (the same, seed
14) missed: the CPU -0.042 ns (system +0.361).

**Not the MLABs, most likely.** Two new Dreamcast builds with the same CPU stop at boot at 115.7 MHz too (one runs at
101.25). `sh4_fpr.sv`, and since 418cd14 the store queue and the write-back buffer, are MLABs read in the clock after a
write, a path Quartus does not analyse unless MLAB_ADD_TIMING_CONSTRAINTS_FOR_MIXED_PORT_FEED_THROUGH_MODE_SETTING_DONT_CARE
is on at the fit (on a finished fit `quartus_sta` shows nothing new: the arc is not in the netlist). But the Dreamcast
session's CPU self-test (integer, FPU, store queue, caches) ran some 20,000 times on both of its builds at 115.7 MHz
without an error. Not covered by it: interrupts, DMA, Holly and the TA, the bridge under that load.

**The cache's answer, from the Dreamcast core** (2026-12-20): later self-tests found two CPU faults in its builds at
115.7 MHz. One: a bit of the last missed word in a load that hits, right after a store: the pipe's choice between the
two words (`rsp_hit_d`) waited for the operand cache's tag compare. `sh4_cache.sv` here had the same lines. The choice is
now the registered answer's valid bit (`5dbe3ec`); the two answers are never up together (a `$fatal` in simulation), so
every clock is the same: 32 of 32 recorded games to the clock, HS3's 122 tests, the cache bench's 27. The other fault
(single bits of a pushed register, while the instruction line fills) has no known path yet. Whether either is what stopped
`na14` is not known. In `tn11`, without the change, the tag compare reaches the load's register with 1.63 ns to spare
at 73.6 MHz; the valid bit has 2.2 ns or more to any register. Build `ca11` (seed 11, 0.6/0.4 ns) has the change.
The Dreamcast session reports its build with the same change running at 115.7 MHz on the MMS2 (one seed, 2026-12-20:
self-tests without an error, the BIOS, 15 games, its 5-game qualification), its CPU clock +1.118 ns against +0.331.
Its guess for the other fault: the stored register's path into `idex.store_value` (register number, bank, bypass), a risk
at 115.7 MHz under about +1 ns at 73.6 MHz; not proven.

| Build | CPU | System | CPU endpoints under 0.8 / 1.0 ns | Tag compare to a load | To `idex.store_value` |
|---|---|---|---|---|---|
| `tn11` (d5698fa, seed 11, 0.6/0.4 ns) | +0.600 | +0.425 | 7 / 32 | +1.63 | +0.62 |
| `ca11` (5dbe3ec, seed 11, 0.6/0.4 ns) | +0.112 | +0.069 | 80 / 163 | +3.21 | +1.34 |
| `cb11` (5dbe3ec, seed 11, 1.2/0.5 ns) | +0.500 | +0.193 | 23 / 58 | +2.56 | +1.06 |
| `cb14` (5dbe3ec, seed 14, 1.2/0.5 ns) | +0.809 | **-0.076** | 0 / 4 | +2.90 | +1.62 |
| `dd14` (cba3622, seed 14, 1.2/0.5 ns) | +0.952 | +0.239 | 0 / 1 | +2.13 | +1.47 |
| `ee14` (64a03f5, seed 14, 1.2/0.5 ns) | +0.496 | +0.196 | 4 / 31 | +2.72 | +1.16 |

`ca11` met every clock (37,973 ALMs, 91%; hold +0.246): both suspected paths are better than in `tn11`, but its tightest
ones, the bypass into the next fetch address, are as tight as `na14`'s worst was, and `na14` stopped. `tn11` ended exactly at
its over-constraint, so `cb11` asked for 1.2 / 0.5 ns on the same sources. It met every clock (37,968 ALMs, 91%; 547 RAM
blocks, 101 DSP blocks; hold +0.173): the first with the change and some margin everywhere (`lf14`, which runs at
115.7 MHz: the CPU +0.409, the system +0.211).

`cb14` (the same, seed 14) has the best CPU side of all and missed the system clock by 0.076 ns, in two groups of paths;
everything else there had +0.30 ns or more. Both went through the DDR3 arbiter's choice of reader without needing it:
the vblank copy's state and the CPU bus's address into the list builder's write queue, a master that never reads
(`aw2d_ddrarb.sv`: each master's busy now takes the read's grant with its own request, so that choice is gone for a
master without one); and into the DDR3 word of the DMA engines' writes for the second-level cache (`aw_sys.sv`: whose
word it is now comes from the arbiter's register `w_own`, not the grant). The same values in every clock: the arbiter
proven equal to the old one (yosys, all 607 of its outputs and registers), and the second rests on the check at the
arbiter (`$fatal`: `w_own` is the master whose write beat is taken), which simulation has run since 2026-12-05.

**`cb11` on the board: not qualified** (`work/check_t6.sh cb11`, the MMS2 at 115.7 MHz, 2026-12-20 18:55-19:22). Ikaruga
(GDL-0010) and Capcom Vs. SNK Pro, where `na14` stood still, ran (12 of 12), as did Giant Gram 2000 through 300 s, Toy
Fighter and Puyo Pop Fever. **Puyo Puyo Da! stood still** from the first sample on (main RAM's first MB the same 12 times,
a black screen; `lf14` runs it). Capcom vs. SNK 2 ran after it, so the board's DDR3 was not wedged; the run was stopped
there. Open, as with `na14`: this placement, or the 32 MB cache (`kx14`, which also had it, stood still in this game too,
and so did `kz3` without it).

**The freeze comes and goes** (`work/diag_cb11.sh`, 19:30-19:39, at 115.7 MHz): loaded again, `cb11` ran Puyo Puyo Da!,
12 of 12; with the cache kept to the first 16 MB (header flag 0x20) it ran too, and so did `lf14`. One run each says
nothing about the cache then, and one pass of the list says less than it seemed to: a build can be lucky. So
`work/loop_load.sh <tag> <rbf> <pairs>` loads this game again and again, in turn with the 32 and the 16 MB cache, counts
the stuck loads and keeps main RAM of each.

**`dd14`** (cba3622, seed 14, 1.2/0.5 ns): met every clock, the CPU with the widest margin so far (+0.952 ns), the system
+0.239, hold +0.121; 38,676 ALMs (92%), 547 RAM blocks, 101 DSP blocks.

**The freeze was the start-up, not the placement** (2026-12-20, 19:48-20:12, `loop_load.sh dd14`): Puyo Puyo Da! loaded
24 times at 115.7 MHz stood still 8 times, 4 of 12 with the 32 MB cache and 4 of 12 with 16 MB, so neither the cache nor
the CPU's margin has to do with it. A frozen load's main RAM was the previous load's, untouched, and markers put in DDR3
(`loop_look.py`) showed that nothing at all was written from the load's beginning: not `aw_nvram.sv`'s clear, its first
step, and not the clearing of video memory that follows the header's read; Main_MiSTer had written the image and the
header as always. The cause: the DDR3 arbiter's and the scan-out's reset was `~pll_locked` alone. Main_MiSTer holds the
FPGA's DDR3 ports in reset while it configures the FPGA and opens them just after. With the reset seen, the scan-out's
first read comes 16.6 ms later and is safe; with the PLL locked before the registers start there is no reset, the
scan-out reads at once, the read is lost at the closed port, and the arbiter waits for its data for ever and holds every
write behind it. `tb_aw.cpp -nomemrst -portlate 500` does exactly that: the header never read, 0 beats written; with the
reset held past the port's opening the machine starts. That the PLL locks that early on the board is inferred, not
measured. Fixed in `64a03f5`: the reset is held with MiSTer's RESET and 1,024 clocks after it, as the Dreamcast core's
already was. The Atomiswave core has the same line. How often it strikes differs by build (`lf14` passed its 34 games;
`cb11` froze once in 9 loads) and is not known for the release 20261214, which has it too. Earlier freezes blamed on a
placement after one load may have been this one: `kx14` and `kz3` stood still in this very game.

| A frozen load | tells |
|---|---|
| main RAM as the last game left it, nothing written | the start-up (this one): load again |
| main RAM going between a few values, or still with the game's own contents | the machine ran: a placement's or a logic fault |

**`ee14`** (64a03f5, the start-up fix, seed 14, 1.2/0.5 ns): met every clock, the CPU +0.496, the system +0.196, hold
+0.251; 38,507 ALMs (92%), 547 RAM blocks, 101 DSP blocks. **The same 24 loads (2026-12-20, 22:25-22:43, at 115.7 MHz):
none stood still**, 12 of 12 with the 32 MB cache and 12 of 12 with 16 MB; in every load `aw_nvram.sv`'s clear came
within 0.4 s and video memory's clear at 17 s, as in a good load before. `dd14` stood still in 8 of 24, so the fix is
the one: no stuck load in 24 where 8 were expected.

**`ee14` qualifies** (`work/check_t6.sh ee14`, the MMS2 at 115.7 MHz, 2026-12-20 22:44 to 2026-12-21 00:42): all 34
real games ran, 12 different samples of main RAM of 12 in each but Nittere Shiki! Mirai Yosou Studio, 4 of 12 with
the picture changing, its usual few states (`lf14` 7, `he14` 6, `pc5` 5); Ikaruga (Port), for information, 12 of 12.
Puyo Puyo Da! ran both as netboot image and cartridge. On the share as `NaomiDV1_20261220.rbf` in place of `lf14`.
`ee11` (the same, seed 11) missed the system clock by 0.263 ns (CPU +0.614).

Whole-machine simulation at 115.7 MHz (no delays in it): Ikaruga (GDL-0010) for 260 fields from the BIOS's start and
Capcom vs. SNK Pro for 60: no stop and no check fired, but only as far as the BIOS's delay loops, before any picture.

### Fixes from the Atomiswave and Dreamcast cores after the release 20261224 (2026-12-25)

The owner (2026-12-25): the safe fixes first, of a list of what the two cores have that this one lacks. Each is the
same logic as there, copied as files:
- the store queues and the write-back buffer in registers again (0c42934: the Atomiswave's 50f1569). Not the MLABs of
  418cd14: the timing check does not see a word read in the clock after its write. The Atomiswave's builds with them
  froze at 115.7 MHz (Knights of Valour, about 50 s into its attract). The room of 418cd14 is given back;
- no data request beside an older instruction that faults in EX (3f80e2f: the Dreamcast core's lock-up fix of
  2026-12-24, found with Windows CE's lazy FPU switch). A load or store fired beside it was killed in WB after the
  cache had taken it; a miss's answer then waited for a consumer that was gone, and the CPU stopped. A NAOMI game
  that hits an illegal or FPU-disabled instruction could meet it;
- the renderer's 10. to 12. in `renderer2d.md` (translucent polygons drawn as sent when the game asks, no second draw
  of lists already drawn, a render to texture waiting for the last one's both parities) and the tile core's narrower
  texture-coordinate stages (the Atomiswave's 5fc737e, 4e209e8, e8854d5, c9c76b0).

Not taken (to be discussed): fog, the effect DSP, dual issue, the Dreamcast's early vblank, 480p, and the
Atomiswave's 200064b (left out on purpose earlier). The Atomiswave's 9d9cc2a (ADDC/SUBC on one carry chain) is in here
already in the NAOMI's own form (34b61f4).

Benches against 0c42934's sources: the 32 CPU recordings give the same results (the same four known stops; KOF XI,
Knights of Valour, Metal Slug 6 and Faster Than Speed to the clock), HS3's 122 tests pass; with presort off,
`regress.sh` gives the same text and `pvr_all.sh` the same 58 lines.

| Build | CPU | System | Hold | ALMs | DSP | On the MMS2 at 115.7 MHz (`work/check_t6.sh`) |
|---|---|---|---|---|---|---|
| `sf7` (c9a4133, seed 7) | +0.004 | +0.071 | +0.254 | 38,722 (92%) | 97 | qualifies (09:42-11:39): all 34 real games, Ikaruga (Port) too |
| `sf14` (c9a4133, seed 14) | +0.807 | +0.051 | +0.246 | 38,819 (93%) | 97 | qualifies (11:39-13:35): the same |

Both 547 RAM blocks (99%); `mp7`, the release, had 38,140 ALMs and 101 DSP blocks: the store queues in registers cost
about 600 ALMs, the narrower tile core gives back 4 DSP blocks. `sf14` is on the share as `NaomiDV1_20261225.rbf`
(13:36), its CPU side the widest of the two; `sf7` was there from 11:39.

### Dual issue, from bonna79's fork (2026-12-25)

78378cb takes the Atomiswave core's dual issue (fetch ahead and the fold, bonna79's work in their fork of the
Atomiswave core, issue #6 there): the front end can bring two instructions a clock, and a simple second instruction
(MOV #imm, ADD #imm, MOV Rm,Rn, NOP) issues with the one before it. `sh4.md`, "Speed work: two instructions a clock",
has how it works. The 32 CPU recordings give the same results as c9a4133 (the same four known stops) and HS3's 122
tests pass; the recordings' CPU clocks for the same instructions drop 0.1 to 4.5%, Block Pong-Pong's logo 14.3%.

| Build | CPU | System | Hold | ALMs | DSP | On the MMS2 at 115.7 MHz (`work/check_t6.sh`) |
|---|---|---|---|---|---|---|
| `di7` (78378cb, seed 7) | +0.178 | +0.061 | +0.249 | 39,037 (93%) | 97 | not run |
| `di14` (78378cb, seed 14) | +0.558 | +0.217 | +0.149 | 39,051 (93%) | 97 | qualifies (17:50-20:22): all 34 real games, Ikaruga (Port) too |

Dual issue costs about 230-315 ALMs against `sf14`/`sf7`, no RAM or DSP blocks. `di14`'s main run was stopped after
Zero Gunner 2 (32 games) on a misread: Virtua NBA and Virtua Tennis gave one picture three times, but the three are
taken 1 s apart and both games held a screen (the title; a player's close-up), main RAM changing in all 12 samples.
Both then ran 300 s each through their whole attracts (`rate_series.sh`), and the last two of the list, Mirai Yosou
Studio (5 of 12, as always) and Ikaruga (Port), ran after them. `di14` is on the share as `NaomiDV1_20261225.rbf`
since 20:22.

What it buys on the board (2026-12-25, `work/rate_ab.sh`: each game's attract at 115.7 MHz in 480i, 300 s, on `sf14`
and on `di14`; each counter group's rate a second over the run, its slowest 10 s in brackets, `lib_table.py`):

| Game | `sf14` | `di14` |
|---|---|---|
| Capcom vs. SNK | 54.7 [45], 53.1 [42], 49.6 [36] | 55.1 [45], 53.3 [42], 50.0 [38] |
| Toukon Retsuden 4 | 59.5 [56] | 59.7 [50], 59.6 [49], 59.5 [48] |
| Marvel vs. Capcom 2 | 59.5 [58], 56.2 [50] | 59.5 [58], 56.5 [51] |
| Giant Gram 2000 | 58.1 [46], 56.6 [43], 54.7 [40] | 58.0 [48], 56.5 [45], 54.7 [42] |
| Heavy Metal: Geomatrix | 57.4 [49], 54.8 [43], 52.7 [41] | 57.5 [48], 55.0 [44], 52.9 [41] |
| Power Stone | 59.7 [58], 52.7 [41] | 59.7 [58], 53.0 [42] |
| Cannon Spike | 52.2 [40], 49.8 [36] | 52.6 [40], 50.1 [36] |
| Zero Gunner 2 | 53.0 [35], 50.5 [30] | 53.4 [36], 50.8 [30] |
| Virtua Tennis | 45.8 [31], 41.4 [26], 37.0 [27] | 46.1 [32], 41.7 [27], 37.3 [26] |
| Virtua NBA | 49.1 [37] | 49.3 [32] |

The game counters run 0.2 to 0.4 a second faster on `di14` in nine of the ten games (0.4-0.8%; Giant Gram 2000 the
same), the slowest 10 s up or down by a few (the attract's heaviest stretch is not the same seconds in two runs).
Much less than the trace bench's 1-4% fewer clocks; likely because a picture that misses its vblank waits for the
next one, so only the pictures within a few % of the deadline gain, and the bench leaves out the memory, the renderer
and the Maple bus (not measured).

### 480p (31 kHz), from the Atomiswave core (2026-12-25)

The Atomiswave's three commits, as files (5ea5681, 2676fb1, 9ef8fb3; nothing fixed in them since, its session said):

- `aw2d_scanout.sv` (the NAOMI's was the Atomiswave's 151eeac to the byte, so taken whole): three clocks a pixel, and
  480p, the board's own VGA timing (858 samples a line at 27 MHz, 525 lines). The sync generator's tick (`ce_spg`) is
  13.5 MHz in every mode, so the game's timing is the same.
- `holly_pvr.sv` (merged: the NAOMI's own changes and the series apart): in 480p a second frame buffer, a new
  picture drawn into the one not shown, both parities of every picture (the second chained right after the first
  when both and the copy fit before the next blank). And, in every mode, the sync generator's resync window is only
  the lines just before the scan-out's blank (`in_step`): before, about half the starts settled with the vertical
  blank interrupt half a 15 kHz line before the blank in every other field, and a game starting its drawing there
  showed 60 pictures a second as 30 (the Atomiswave's Dolphin Blue).
- `aw_pkg.sv`: `FB2_BASE` at byte 0x3D400000, 2 MB, just above the NAOMI's 16 MB video memory copy (the Atomiswave's
  0x3CC00000 is inside it here); nothing else uses that area.
- The menu (the owner's design on the Atomiswave): Scan rate 15 kHz / 31 kHz (status 1, never used here). 31 kHz
  shows a warning and Switch to 31 kHz (status 29); the switch is kept only if the OSD is opened within 15 s (the
  info box counts down), else the core goes back to 15 kHz and puts its settings back itself (`aw_scanrate.sv`,
  `hps_io`'s `status_set`). A kept switch is status 30, saved with the settings; status 31 is the greyed Video 480p
  line. The Atomiswave's bits 21-23 are taken here (the old clock field, the switch build's two bits). The menu text
  grows from 903 to 1,692 bytes (DV1). In 480p the scandoubler is off (the HDMI build).

Benches: `sim/aw2d/run_scan2.sh` (15 kHz: the new scan-out and e73f835's the same at every clock over six runs of
14 fields with the modes changed at random; 480p: twelve checks and four mode switches) passes;
`sim/scanrate/run_scanrate.sh`, with the NAOMI's bits, 20 checks pass. Against e73f835's sources (15 kHz): `tb_pvr
-spg` the same in all three modes, and `pvr_all.sh` the same 58 lines (every frame 0 pixels off its reference).

Builds of 9fe4afa (seeds 1-6 on the second PC with `work/fx/mkkit2.sh`'s kits, 38-45 min each; reports in
`work/sta/sr<N>`):

| Build | CPU | System | Hold | ALMs | DSP | On the MMS2 at 115.7 MHz (`work/check_t6.sh`) |
|---|---|---|---|---|---|---|
| `sr1` (seed 1) | +0.174 | +0.208 | +0.240 | 39,158 (93%) | 97 | not run |
| `sr2` (seed 2) | +0.474 | +0.076 | +0.190 | 39,276 (94%) | 97 | not run |
| `sr3` (seed 3) | +0.070 | +0.574 | +0.251 | 39,274 (94%) | 97 | not run |
| `sr4` (seed 4) | +0.345 | -0.119 | +0.227 | 39,596 (94%) | 97 | missed |
| `sr5` (seed 5) | +0.228 | +0.190 | +0.247 | 39,202 (94%) | 97 | the candidate (`work/exp/Naomi_20261225sr5_DV1.rbf`, md5 8b7f92a4); on the share as `NaomiDV1_20261226.rbf` since 2026-12-26 01:19 (`di14` in `work/exp/keep`). Qualifies in 480i (02:36-05:17, held 03:06-03:48 between games for the Dreamcast's and the owner's tests: `sr5` the first 8 games, `sr5b` the other 27): all 34 real games, Ikaruga (Port) too; Mirai Yosou Studio 3 RAM states of 12, cycling to the end (5-7 on earlier builds). Qualifies in 480p (`sr5p`, `P480=1`, 10:32-12:33): all 34 real games and Ikaruga (Port), every one 11-12 main RAM states of 12 but Mirai (5, cycling); Gundam and Virtua Tennis 1 picture in the first frame buffer but 2 and 3 in the second |
| `sr6` (seed 6) | +0.587 | -0.094 | +0.250 | 39,268 (94%) | 97 | missed |
| `sr7` (seed 7, here, 168 min) | +0.520 | -0.156 | +0.203 | 39,307 (94%) | 97 | missed |
| `sr14` (seed 14, here, 155 min) | +0.053 | -0.061 | +0.240 | 39,173 (93%) | 97 | missed |

480p costs about 150-550 ALMs against `di14` and one RAM block (548 of 553), no DSP.

**Every build with 9fe4afa's 480p (`sr5`, `or1`, `or5`, the room-pass trees) shakes still pictures in 480p** (the Atomiswave
session, 2026-12-26, seen by the owner on the Atomiswave in 480p: FotNS's title text, Dolphin Blue's bars): when a picture's
second parity cannot be drawn before the next blank, the scan-out fills its rows with the mean of the rows above and
below, and the parity drawn alternates picture to picture, so every still edge moves half a row a frame. 480i and
240p are not affected. The Atomiswave's fix (the frame-buffer writer marks unchanged pixels; the scan-out takes a
missing row from the other buffer where it is unchanged) is ported from its a8c0787 (2026-12-26: whole aw2d_fbw.sv,
aw2d_scanout.sv, tb_fbw, tb_scan2, holly_pvr's hunks; both benches pass here as there; +4 RAM blocks, in the HDMI build
LUT RAM instead: om and sm under AW_HDMI_ONLY). The writer's reads are PVR master 1, the arbiter's master 3, whose
writes pass reads (ddr_wovr bit 0, on by default): without that a 480p parity takes up to twice as long.

`sr5` and the others have the Atomiswave's 480p red shadow: none of the 24 `HDMI_TX_D` pins has its bit in the pin's
output register (the fit report's Output Pins table, column Output Register), since sys_top's DV chain is folded into
a RAM shift register. 01eb59f turns that off for `hdmi_out_d[*]` (`Naomi.qsf`). Builds of 01eb59f:

| Build | CPU | System | Hold | ALMs | DSP | Output Register | On the MMS2 |
|---|---|---|---|---|---|---|---|
| `or5` (seed 5, here, 225 min next to `or1`) | +0.670 | -0.033 | | 39,336 (94%) | 97 | 24 of 24 | missed |
| `or1` (seed 1, here, 336 min, its fit waited for `or5`'s) | +0.085 | +0.228 | +0.190 | 39,355 (94%) | 97 | 24 of 24 | **fails** (`work/exp/Naomi_20261226or1_DV1.rbf`, md5 cdd0691b; reports in `work/sta/or1`; 548 of 553 RAM blocks). 480i qualification 12:33-14:17: 28 games pass (Giant Gram 2000, Cannon Spike, DOA2, Slashout caught on still screens, 1 picture, RAM 12 of 12), then Virtua NBA stands on its title (main RAM 2 states of 12, flipping; every earlier build 12 of 12), Virtua Striker 2 after it runs (12 of 12): stopped there. Virtua NBA alone twice more on `or1` (`or1v`): 3 and 1 RAM states, the title; on `sr5` right after (`sr5v`) 12 of 12, 3 pictures. So `or1`'s placement is too slow at 115.7 MHz for it (the CPU is signed off at 73.6 MHz only, Naomi.sdc; its +0.085 there is the thinnest of these builds) |

### The Atomiswave's room pass of 2026-12-26

Ported as files (the Atomiswave's `work/coord/room_20261226`, patches 0001-0026, and its f374a63, 948a47d, f00d8a8,
de2decc), each part benched against its base by a helper, then the whole against 01eb59f (`work/roomcheck2.sh`):
system glue 0007/0008/0010 (0e2ce0d), FPU 0002/0003 (4767c05), 0006/0009/0016 (3186c47), CPU and cache f374a63 and
0011-0015/0017 (4a47bd7), sound de2decc's voices part and 0023-0025 (30813e0; the NAOMI has no sound DSP), and the
renderer: 948a47d (holly_pvr's registers read back from its store, without the fog normalisers), f00d8a8 (the early
depth copy as `bram_be`, -16 RAM blocks), 0004, 0018-0021, and 0022 (ISP_BACKGND_D read back from the store, `wr_bd`,
merged into 948a47d's `wr_*` flags). The whole against 01eb59f: holly_sb 46 of 46, the bus bench 45,360 of 45,360 (its
log the same but for warnings), the CPU's recordings and HS3 the same, the renderer's regression the same (text and 14
pictures), all 58 frame dumps through holly_pvr with 0 pixels differ and the same clocks. Speed: no cycle changes.

### The HDMI build (2026-12-26)

A second rbf, HDMI only (no analogue output, no direct video, no shadow mask), as the Atomiswave's (875917b, 20afc32):
`Naomi.qsf`'s `MISTER_DEBUG_NOHDMI` line commented out and its two `AW_` lines in (935e3c1). `work/hdmi/mkfit.sh <dir>
[seed]` copies the working tree to `E:/naomi_sim/hdmi/<dir>` so set (and `DOWNSCALE("false")`, as the Atomiswave's
fits); `work/hdmi/fitrun.sh <dir>` builds it in a slot. The owner's rule for its room: no game may lose speed (no
smaller L2, caches or renderer buffers).

`fit1` (the room pass without its sound and renderer parts, seed 2) needed 583 of 553 RAM blocks: the scaler 36, the
HDMI OSD 5. Three savings in parts only the HDMI build has, none in the core:
- the scaler's two DDR3 burst buffers (`i_dpram`, `o_dpram`, 32 x 128 bits, 4 RAM blocks each) in LUT RAM
  (`sys/ascal.vhd`: ramstyle "MLAB, no_rw_check"): -8;
- the scaler's output lines up to 2048 pixels (`.OHRES(2048)` in `sys/sys_top.v`; the default 2304 adds a 256-pixel
  part to each of the four line buffers): -4. Every MiSTer video mode but 2560x1440 is at most 2048 wide, and 2304
  cannot show 2560 either;
- the scaler's and the HDMI OSD's short delay chains kept registers (`AUTO_SHIFT_REGISTER_RECOGNITION OFF` on
  `ascal:ascal` and `osd:hdmi_osd`, `Naomi.qsf`): -4.

| Build | RAM blocks | ALMs | DSP | CPU | System | Scaler (pll_hdmi) | Hold |
|---|---|---|---|---|---|---|---|
| `fit2` (the whole room pass, the three savings, seed 2, 262 min) | 549 of 553 | 40,185 (96%) | 112 of 112 | -0.031 | -0.587 | -0.676 | +0.223 |

It fits. Its timing is missed: the system's worst path is one route of 11.9 ns (aw2d_core `s_cur[4][6]` to
`row[4][6]`, one logic level, the next path +0.046), the CPU's `gpr_2r2w` to `agu_base_q[16]`, the scaler's
`o_adrs_pre` to `o_adrs[12]`. The Atomiswave's HDMI fits miss the same clocks by seed (scaler -0.08 to -0.55, system
-0.09 to -0.30): seeds, once the 480p fix is in. `fit2` has the 480p shake (above) and is no candidate.

| `fit3` (6bbdb64: `fit2` and the 480p fix, its two new buffers in LUT RAM, seed 3, 214 min) | 549 of 553 | 41,182 (98%) | 112 of 112 | -0.106 | +0.276 | -1.065 | +0.233 |

`fit3`'s scaler misses are all inside ascal (`o_v_poly_phase_a5` to its duplicate, no logic between them, 7.27 ns of
wire; then `o_adrs_pre` to `o_adrs`, 117 paths), at 98% of the ALMs: the HDMI-only parts take 3,675 ALMs (the scaler
1,905, `pll_hdmi_adj` 539, the HDMI OSD 516, `pll_cfg_hdmi` 199), the 480p fix's LUT RAM about 200.

**The HDMI build is 480p only** (the owner, 2026-12-27, the Atomiswave's plan: "just straight 480p to HDMI output and
nothing to change in OSD on that front"; NAOMI's layout confirmed by the owner). The core always runs its 31 kHz mode
into the scaler: no `aw_scanrate` (p480 is 1), 240p, field swap and the flicker filter constants, ascal without
interlace handling (`INTER("false")`, `HDMI_BOB_DEINT` 0). Its menu: Aspect ratio, Scale, Flip screen, Elastic vblank,
the CPU clock page, -, Audio level, Autosave NVRAM, Save NVRAM, Service menu, -, Reset (no Scan rate, its warning and
Switch lines and countdown, Video, 480i fields, 480i flicker filter or HDMI deinterlace). Every line keeps its DV1
bit, and the `_HDMI` MRAs keep the set names, so both builds share each game's settings and NVRAM; the HDMI build
neither reads nor writes the scan-rate bits (1-4, 6, 29-31). The DV1 build is the same as before (its preprocessed
text differs only in three wires named for the same expressions).

| `fit5` (a992b9d, the HDMI build 480p only, the same HDMI design as b803e12, seed 2, 144 min) | 548 of 553 | 40,050 (96%) | 110 of 112 | +0.553 | +0.040 | +0.010 | +0.178 |

`fit5` is the first NAOMI HDMI build that meets timing on every clock, with 24 of 24 `HDMI_TX_D` pins in output
registers: 1,132 ALMs, 1 RAM block and 2 DSP blocks fewer than `fit3`. The scaler's clock went from -1.065 to +0.010,
the CPU's from -0.106 to +0.553. On the board (2026-12-27 07:13-09:18, at 115.7 MHz, loaded through the `_DV1` MRAs
under the test core's file name) it ran all 34 real games and Ikaruga (Port) in its 480p.

**Each build has its own core name** (the owner, 2026-12-27, as for the Atomiswave): `NaomiHDMI` and `NaomiDV1`
(`Naomi` only for the build with both outputs), CONF_STR's first field. MiSTer.ini sections go by that name or the set
name, so `[NaomiHDMI]` can turn `direct_video` off for the HDMI build while `[MiSTer]` has it on; `[Naomi*]` covers
both. For MRA loads Main_MiSTer names the CFG, the button maps and the gun calibration by the set name and the NVRAM
and `.dip` by the MRA file name (the Atomiswave session, from Main_MiSTer's source, not yet seen on a board), so the
builds share them as long as the `_HDMI` MRAs keep the `_DV1` file names, set names and `<nvram>` lines. Builds
before this change (up to `ps1`/`ps2`) are named `Naomi`; an old `[Naomi]` section needs `[NaomiDV1]` or `[Naomi*]`.

### Build `s3` on the board (2026-12-04)

`work/check_s3.sh` (`check_q.sh`'s games, and a part c: the 125 MHz test clock, CFG byte 1 bit 5; `check_board2.sh`
now clears that bit for the other runs), pictures in `work/board/s3_*`, sheets `s3_sheet_a.png` and `s3_sheet_b.png`:
- Capcom vs. SNK, Guilty Gear X (its first-start page), Puyo Puyo Da!, Toukon Retsuden 4 (I/O BOARD ERROR) and
  Gundam as on `q`.
- **MvC2 at 115.7 MHz runs on**: three minutes from the load, main RAM changing at every look, the attract's
  underwater intro and INSERT COIN(S) at the end, where `q` stopped after its first demo fight each time. At 101.25
  MHz its GAME FEATURES page as before. The other three 2D games at 115.7 MHz ran their three minutes too.
- The 17 3D games as on `q`: each runs its attract (main RAM changing), Power Stone still stops at the NAOMI logo,
  Mirai Yosou Studio shows its call-the-staff page cycling as on `q`, and **WWF Royal Rumble draws its whole title**
  (ROYAL RUMBLE with the wrestlers; `q` drew part of the letters).
- At **125 MHz** (the test clock): Capcom vs. SNK's main RAM changes but it draws nothing; MvC2, Guilty Gear X and
  Puyo Puyo Da! stop (main RAM still, black). Cosmic Smash at 101.25 MHz right after ran, so the board's DDR3 was not
  wedged. On the Atomiswave some games ran at 125 MHz and Isuka restarted. The owner
  (2026-12-04): fine that 125 MHz does not work on the owner's board (an MMS2; it did not with the Atomiswave core
  either); it is there for boards that may run it, the MiSTercade v1 and v2.

The Atomiswave session's warning the same morning: its three builds with the CH2 FIFO in an MLAB froze KOF XI at
115.7 MHz on the board, its build without it did not; it is bisecting. On the NAOMI `s3` has that change (53e951f)
and its four 2D games ran clean at 115.7 MHz. The CH2 DMA is on the system clock, which every build met: at 115.7
MHz only the CPU's domain runs past what timing signs off, so such a change can matter there only through where the
fitter places the CPU, as any change can. Unproven at 115.7 MHz until its bisect is in.

### Build `s8` on the board (2026-12-04)

`work/check_s8.sh` (as `s4`'s without the 125 MHz part; sheets `work/board/s8_sheet_a.png`, `s8_sheet_b.png`), on the
MMS2 (s8 also on the owner's MiSTercade v1 from 19:41, findings in the list below):
- Every run's main RAM changing: all 27 running. **All four 2D games run at 115.7 MHz** on the MMS2 (CvS's ranking,
  MvC2's title, GGX's first-start page, Puyo Da's stage), where `s4` failed all four there; at 101.25 as before.
- The 17 3D games each in their attract; **Power Stone in its demo**, **Mars TV starts** (`s4` left it black).
- Toukon Retsuden 4: black in all three pictures, main RAM changing (`s4`: I/O BOARD ERROR): still not playing.
- MvC2's line-up on the board: `work/mvc2cap` (the list below): video memory itself holds the mixed characters.

### Build `s4` on the board, and the owner's MiSTercade v1 (2026-12-04)

`work/check_s4.sh` (parts a and b as `s3`'s; sheets `work/board/s4_sheet_a.png`, `s4_sheet_b.png`), on the MMS2:
- At 101.25 MHz as `s3` (CvS, MvC2's GAME FEATURES, GGX's first-start page, Puyo Da, Toukon 4's I/O BOARD ERROR, Gundam,
  16 of the 17 3D games), but **Kasei Channel Mars TV did not start** (black, main RAM still from the first look; `s3`
  ran it).
- At 115.7 MHz worse than `s3`: Capcom vs. SNK runs (main RAM changing) but draws nothing, MvC2 stays on LOADING GAME
  NOW..., Guilty Gear X and Puyo Puyo Da! stop at once (main RAM still, the same CRC for both).

The owner's MiSTercade v1 with the same `s4`: Capcom vs. SNK and MvC2 run at 115.7 MHz; the 125 MHz test clock did
not work there either, and with `s3` (no CPU cuts) it ran Slashout for a while, then froze. So what runs past the 73.6
MHz sign-off is the board's as much as the build's, and the MMS2 has the less margin. The Atomiswave session's builds
that froze at 115.7 MHz on the MMS2 have the same two CPU path cuts as `s4` (its d8d22dd, dd5abdb; its builds
without them did not freeze, nor did `s3`, which has the CH2 FIFO in an MLAB but not the cuts): exact in logic, but
d8d22dd's instruction cache compare moves to the RAM's output side. Held out here (9ba53b5) until the Atomiswave's
test of them alone.

The owner's other findings on the MiSTercade v1 the same day (the first three on `s4`; from Slashout on on `s3`: `s4`
was put back on the share at 13:09, but an `install_board.sh` of `s3` queued earlier and stopped only in its wrapper
still waited for the board lock, and at 13:13 it put `s3` back over `s4`; found at 19:40, when `s8` replaced it):
- **The NAOMI logo's background flashing at 240p**: TA_ITP_CURRENT was missing (read 0). The BIOS puts each
  picture's background plane at TA_ITP_CURRENT and alternates two TA regions (0x400000 and 0), so every other picture
  took its background from 0x800000, black: at 240p white and black in turn, at 480i one field's lines black. Fixed
  (98bf901, as Flycast: TA_ISP_BASE from TA_LIST_INIT on); checked with `holly_pvr` replaying the BIOS's loop on
  Flycast's logo dumps (`work/p240logo/tb_p240.cpp`). With `s8` on the owner's MiSTercade v1: the logo right, also at
  240p.
- **Capcom vs. SNK 2 (netboot) clipping**: the NAOMI's output is the mix at Flycast's level, clamped, and loud scenes
  go past full scale (the Atomiswave core measured up to 3.5 times and went 18 dB lower). Now the OSD's **Audio
  level** (0, -6, -12, -18 dB; 0 dB by default, as before), the master volume's factor lowered before the clamp.
- **MvC2's line-up still wrong** (glitched characters, characters half one and half another while the veil is gone).
  MvC2 rewrites one whole 128 KB character texture (one of five slots, uncached stores) about 16 us after render done,
  every 7 to 9 frames (measured with a Flycast copy logging every video-memory write). When a STARTRENDER came while the
  last picture's copy pass still waited for a drawing, the next pass took both mark sets and ran after that picture's
  render done, copying the next character half written: twiddled, so split down the middle of the quad (the `n2` board
  grab of B.B. Hood's quad shows it). Render done now waits while such a pass is owed or running (0c445c7); a drawing
  that keeps up changes nothing. `work/mvc2mix/tb_mix` (the heaviest line-up frame, DDR3 models): 4 mixed drawings in
  20 at 60/100 and 70/120 before, none after. **On the board (`s8`, the owner's video) the line-up is as bad as
  ever**: nearly every character in strips of others, so this is not the main fault. **The main fault** (2026-12-04,
  `work/mvc2cap`): `grab.py` streamed the MMS2's frame buffer, the five slots in video memory and the same in the
  renderer's copy, twice a second through the line-up (`s8` at 101.25 MHz). The copy equals video memory (or is one
  upload behind, as it should be); video memory itself holds the mix: every upload writes the whole 128 KB, but its
  first 64 KB is the new character and its second 64 KB the character that slot had before (slot 1: Jill | noise,
  Iceman | Jill, Hulk | Iceman). No cartridge DMA around the uploads (Flycast's counters): the CPU copies a character it
  prepares in main RAM, at render done, while its main loop is still preparing it. Flycast with its CPU slowed
  (`AWPROF_XCYC` 13, 1.85 times slower, `work/mvc2mix/slowdump.sh`) mixed the slots the same way; with render done 1.9
  times later as well (`AWPROF_RDMUL`, a patch to its spg.cpp) all 40 slots were whole characters. Fixed in f7762c9:
  render done's delay stretched by how much slower this CPU is than the SH-4 Flycast counts for (holly_pvr.sv). **On the
  board with `s11`** (2026-12-05, the MMS2 at 101.25 MHz, the same capture): all 59 characters the line-up uploaded are
  whole in video memory (`work/mvc2cap/seq11_sheet.jpg`; `s8`: every one mixed), and the frame buffer shows them whole. Our renderer draws Flycast's 67 line-up frames correctly (`work/mvc2cap/fc/ref_all.jpg`).
  **The ranking's white flashes** (the owner, at 240p: "white glitch flashing behind the character on the right";
  2026-12-05, `work/mvc2cap/cap_burst.sh`: the MMS2's frame buffer seven times a second at 240p): as the ranking's
  characters slide in, besides the game's own pink-white speed lines, hard-edged white wedges and blocks (a corner
  at the top left, a block low on the right behind Ryu). Flycast's frames of that moment (5708-5772, `rkfc2`) drawn
  by the RTL bench show the same white shapes; MAME (`mameref`) draws the brown cloud backdrop there
  (`work/mvc2cap/ours_vs_mame_rank.jpg`). The bench leaves out 18 primitives "with a coordinate out of range":
  the whirl's perspective backdrop has corners 2^20 to 2^24 pixels off screen, and the list builder keeps a far corner
  only below 2^23 pixels (`farCoord`, exponents 141-149; `aw2d_lb.sv` `c2_fok`); a dropped triangle leaves
  ISP_BACKGND's white (00FFFFFF). The Atomiswave's list builder is the same (told 2026-12-05; its scan: Knights of
  Valour drops 8,125 triangles in 97 captured frames, Demolish Fist 2,146, corners up to 2^27 pixels). Not fixed yet:
  widening the scale alone would round the in-range corner to 32 pixels at 2^27; the fix keeps that corner exact and
  normalises only the far edges' direction (exponents to 157, a 5-bit scale). The Atomiswave session does it in its
  list builder first (Knights of Valour's summon); it is to be ported here. The fine speckles: not in the frame buffer at 480i or 240p at up to seven grabs a
  second (isolated bright pixels only where our renderer and MAME draw the same art details).
  **The speckles since the far fix** (the owner, 2026-12-05, `s18` on the MiSTercade v1: white pixels flashing on the
  ranking, one white pixel on the smooth backdrop in his photo): the RTL bench's pictures of Flycast's ranking frames with
  the far fix (`work/mvc2cap/far`, 5732, 5756, 5772) have 2 to 3 pure white pixels each (ISP_BACKGND's 00FFFFFF; at
  least 80 brighter than all eight neighbours), at other places every frame; MAME's of the same frame none. Pixels no
  triangle covers: likely cracks between strip neighbours sharing an edge to a far corner, each triangle rounding that
  corner at its own far scale (`fs_r`, the largest of its own far corners') and measuring its edges from its own
  corner 0, so the shared edge differs by a hair and a pixel centre in the sliver passes neither. **Fixed in `s27`**
  (the Atomiswave's 485c42e, ported in 7bbed90: a scaled edge's steps rounded up, so neighbours overlap instead of
  leaving a sliver): Flycast's ranking frames (`rkfc2`, every fourth, 17 frames) drawn by the tile core bench
  (`work/crk/crkrun.sh`), isolated pure white pixels before it (`s18`'s renderer) 14 in 7 frames (1 to 3 each), with it
  0 (2026-12-06, `work/crk/s27_vs_crk0.txt`).
- **Slashout: the stage map over the screen in play** (the owner's photo: green, see-through). The game draws the whole
  map every frame, four translucent polygon groups and a sprite with user clip mode 2 after a User Tile Clip of tiles
  15-18 x 10-13 (the minimap's box), then the full screen again; the list builder ignored user clipping. Now done
  (4dc6864: the rectangle from the type-1 parameter, each global and sprite parameter's PCW 17:16 mode, entries left
  out of the tiles outside it, or inside for mode 3; +41 ALMs). RTL equal to the model on 945 dumps; the lists change
  only in Slashout's play and Puyo Puyo Da!'s ranking (clipped to its window too). With `s8` on the owner's MiSTercade
  v1: the map gone (2026-12-04).
- **Heavy Metal: Geomatrix's intro song fades early; Toy Fighter's title song stops in the demo.** Not the AICA: the
  songs are fixed streams (Heavy Metal's 48.95 s of ADPCM, its fade in the data; Toy Fighter's sequence 52.95 s) and
  the 3D attract scenes run long on the core's slower CPU. Flycast with its SH-4 slowed shows both exactly: Heavy
  Metal's movie (45 s at full speed) takes 49 s at Flycast's 60 MHz and 58.5 s at 50 MHz; Toy Fighter's demo needs
  about 150 MHz of Flycast's for full speed (91 s at 70-100 MHz against 51 s). Key rate scaling, the DSP, the timers
  and volume ruled out (`work/hmgeo/notes.txt`). The main goal's speed work, not a sound fix. On `lf14` (NaomiDV1_20261218.rbf,
  elastic vblank Auto, which is on for this game) Heavy Metal's sound is in step with its picture; its announcer's
  "Round 1" and "Fight" are slightly distorted in the demo, the same with the elastic vblank off (the owner,
  2026-12-19). Much better at Audio level -6 dB (the owner, the same day): the mix past full scale at 0 dB, as in Giga
  Wing 2 and Capcom vs. SNK 2.
- **Power Stone 2's intro: two blue dots** in the middle of the screen where its credits text comes now and then:
  the sea showing through the black ground plane: two slivers at the horizon whose depth steps saturated in the list
  builder (d4d85d4: the step rescaled instead; about +129 ALMs; 58 of 58 frames equal to the model's picture).
  With `s8` the dots are gone (the owner, 2026-12-04), but **bigger blue patches** come with each credit (the owner's
  video IMG_8380, photo of PROGRAMMING): the bench draws them too (`work/pstone2/s8/cr`, dump 2760, with the depth fix
  or without: older than it). At those pixels the translucent list is a black fade triangle not covering them, the
  credit's text rectangle (it writes its depth), and a second black fade triangle (82%) reaching from the horizon to the
  bottom of the screen: sorted by its first corner's depth (near) it comes after the text, is behind it at the text's
  pixels (depth 0x395C0B69 against 0x3ACCCCCD) and fails, so the glyph's faint edges stay blended over the undarkened
  sea (light blue: the "Y" and "y" of Yoshiyuki where they dip under the horizon). The chip sorts per pixel (skmp's
  refsw: layer peeling; a translucent polygon's own depth mode ignored) and draws that fade before the text. The
  per-primitive sort (`aw2d_core.sv`, by the first corner's depth) is the design's known trade-off (see
  `renderer2d.md`, Demolish Fist's glow and the KOV beast); not changed yet. MAME draws this frame all black.
  **Fixed** (the owner, 2026-12-14, on `pc5`: the credits' colour bug gone): most likely the Atomiswave's per-tile
  translucency sort, ported in cbab771 (in every build from `t1`), which puts the fade before the text.
- **Power Stone** stops at the NAOMI logo: its own MIE program (above, "ROM boards"; cc13fbb). Runs with `s8`.

### MvC2's intro and culling (2026-12-02)

The owner's test of `n2` found MvC2's intro line-up wrong (light blocks on the first characters, the next ones faded
and mixed up, the last ones black, white planes flashing over the scene), a blue box as the title spins in at the
intro's end, and white planes under the ranking after the demo fight.

**How it was looked at.** MAME (a Lua script taking a snapshot each
second) gave the intro's timeline. Flycast's profiler (`../atomiswave-mister/work/awprof/tool`, its WSL build in
`~/awprof`, run with the recompiler: `AWPROF_DYNAREC=1`, about 130 frames a second) dumped whole frames
(`AWPROF_DUMP_AT`: polygon stream, palette, the 16 MB of video memory, registers) from the owner's own `mvsc2.zip`
and `naomi.zip`, copied into `/tmp/naomi/awp` in WSL: 49 frames of the line-up, the title's spin, the demo fight and
the ranking. Each frame was drawn by this core's list builder and tile core RTL (`sim/aw2d`, the benches now with
`TB` 24: 16 MB of texture memory) and by MAME's renderer (`tools/mameref`, now taking a 16 MB dump). The two agree:
the polygons, textures and palettes are read right. Neither culled, and that was it.

**The cause: culling.** MvC2 asks the chip to cull triangles by orientation (the ISP word's cull mode: 2 drops a
triangle whose area is negative, 3 one whose area is positive; every other triangle of a strip turns the other way).
The Atomiswave games' 2D frames hardly do, so the list builder never culled. In MvC2 (`work/rnd/cull.py` counts what
the chip drops, `cullq.py` whether whole strips go):
- the line-up: the sky dome's triangles that cross behind the camera (corners hundreds of thousands to millions of
  pixels off screen). Since build `k` the list builder draws triangles with far corners (the floors), so these came
  in too: 15 to 18 translucent triangles a frame laid over the whole scene, a whitish veil that fades the characters
  and flashes as the camera moves;
- the title spinning in: up to 1,284 triangles a frame, the back faces of its letters and pieces (MAME, which does
  not cull, draws them as magenta fragments over the water);
- the ranking and the stages: a few hundred back faces of their models.
In the frames where everything should show (the rings, 2,120 triangles of both modes) the rule drops none, and in the
title's frames it drops whole strips (182 in one frame, none in part but one sub-pixel strip folded on itself).

**The fix** (`aw2d_lb.sv`, `lbmodel.h`): the triangle's determinant (its corners as sent; the far corners' turning
round and scale keep the sign) against the mode, flipped for a strip's odd triangles; a sprite's two triangles as a
strip's first. Not done: the mode's "small" test (area below FPU_CULL_VAL, 0.02 pixels here), which a triangle that
covers a pixel centre rarely meets. Checked: 90 random streams (the bench's ISP words are random, so all four modes),
the 49 MvC2 frames and the 469 Atomiswave frames, the RTL equal to the model word for word; the line-up's pictures
before and after in `work/rnd/rnd2` (the veil gone, the colours full).

**Capcom vs. SNK culls even more**: 5,595 triangles on screen by orientation in 14 attract frames (Flycast, every
600 frames from 1,200; and 67 slivers that mode 1's small test drops): its title's and intro's city, where MAME, which
does not cull, scatters red fragments over the buildings (`work/rnd/cvs`). Guilty Gear X and Puyo Puyo Da! ask for
none (14 frames each). The list builder and tile core RTL equal their models in all 42. MvC2's 49 frames: 11,283 on
screen by orientation, 3,062 slivers.

**The Atomiswave games do not cull by orientation** (corrected 2026-12-02 by the Atomiswave session): every one of
its captures uses cull modes 0 and 1 only. What `cull.py` counted there (1,452 on screen in the 80 frames of
`~/awprof/dumps3g`, 1,855 in Demolish Fist's intro) is mode 1's small test, slivers below FPU_CULL_VAL, which neither
core does and which rarely cover a pixel centre. The culling was ported to the Atomiswave repository anyway (9877d65):
its RTL equals the model on all 544 Atomiswave streams and it changes none of their pictures.

**Left as the game's own:** the last characters of the line-up are dark silhouettes in MAME and Flycast too, from a
new board's memory: most likely the hidden characters, which the arcade game unlocks over time. The "mixed-up"
characters on the board's picture are partly the line-up's own overlap and the two fields of a moving scene; to be
looked at again on the board with the veil gone. A small teal triangle stays at the start of the second loop's
line-up (frame 7,800): one of the sky's far-corner triangles that is not culled, drawn where MAME shows water.

### Capcom vs. SNK's groove select (2026-12-02)

The owner: at the groove select the stick's up and down only rarely move the cursor; the turbo/normal choice later
takes the stick every time; build `j` (the MIE as an ARM running `mie.c`) did the same, so the hardware MIE did not
bring it.

What was ruled out:
- **The game's protocol.** MAME (`work/mame/lineup/maplelist.lua`, the Maple command list read from SB_MDSTAR each
  frame) shows one transfer a frame on the title, the groove select and the character select alike: MIE command
  86, subcommand 15 (the stored JVS request's answer), with the same answer. Nothing singles the groove select out.
- **Maple DMA started at vertical blank** (SB_MDTSEL 1, which the core does not do): SB_MDTSEL stays 0 throughout
  (`mdtsel.lua`); the game starts every transfer itself.
- **The renderer's speed.** The groove select's frames (Flycast) take 0.55 to 0.6 million clocks a field of the 1.35
  million there are, and the list builder a quarter million.
- (Not ruled out after all, see "The cause" below: **a slower CPU.** Flycast's profiler with a scripted gamepad
  (`work/naorun/naorun.c`, the frontend with an input file) and its SH-4 at 70 MHz ran the groove select at 30 frames a
  second and took 13 taps of 13; they all began on even frames, which there happened to be the ones the game reads.)
- **Background loading.** The cartridge DMA there is the music's 8 KB every 44 frames, as elsewhere.

**On the board** (build `n2`, 101.25 MHz, 2026-12-02 21:30-21:45, the owner's go; `work/groove`): a virtual gamepad
through `/dev/uinput` with the owner's pad's identity (`vpad.py`: "Xbox 360 Wireless Receiver", 045e:02a1, so MiSTer
applies the owner's own `capsnkb` map), driven from the PC, and the game's Maple answers read from main RAM
(`mapleprobe3.py`, read only, 28,000 samples a second). On the core this set keeps its Maple list at 0x0C2A54A0 and
its answers at 0x0C2A4CA0 (`findlist.py`): each poll writes 0xFFFFFFFF into the answer, sends 86 15 (the JVS data
comes back, word 0 0x0F200087) and then 86 21 (send with the stored request; its short answer overwrites the data
about a millisecond later).
- **The MIE delivers.** About 45 data answers a second on the groove select and the character select; every press
  shows in them for as long as it is held (Start 0x80, Down 0x10, Up 0x20 in P1's first byte, word 8), the 300 ms taps
  too. The input path, the hardware MIE included, is not where presses are lost.
- **The game drops them.** On the groove select a held Down (begun during the screen's opening banner), a held Up from
  CAPCOM, then three Down taps moved the cursor to SNK at last; two Up taps from SNK then did nothing. Start on the title
  also took a 2.6 s hold. The character select took a 300 ms Down tap at once.
- **The groove select runs slowly on the core:** its countdown went down at about 0.4 of real time (two counts in
  4.5 s; Flycast at 200 MHz: one a second). The answers still come about 45 times a second, so the game polls the
  inputs more often than its menu logic runs there; a press the menu does not see during its own tick is lost if the
  game works out "newly pressed" per poll.

**The cause** (Flycast, `work/naorun`, 2026-12-02 night): the game works out "newly pressed" at every poll (each
vertical blank) and its menus read only the latest poll's, once a game frame. At 60 frames a second every poll is
read; at 30, every other one, and a press whose first poll is one the menu skips is lost however long it is held.
- **Start on the title**, Flycast's SH-4 at 55 MHz (the title at 30 frames a second): an 8-frame Start beginning on
  frame 9001 or 9003 started the game at once; on 9000 or 9002 it was lost, as was a 30-frame hold from 9000 (`cvs8`,
  `cvs9`).
- **The groove select**, 85 MHz (30 frames a second there): the 8-frame taps beginning on even frames (Down at 7600, Up
  7700, Down 8000, Up 8200) all moved the cursor; the Down beginning on 7801 did not (`cvs11`).
- **The speed the game needs** (`cvs10`, Flycast's own SH-4 timing): the title holds 60 frames a second from 85 MHz;
  the groove select runs at 30 at 85 and 100 MHz, 57 at 115 and 60 at 130. Flycast counts the chip's clocks (paired
  issue, memory cycles: about one an instruction or fewer); the core takes about 1.4 clocks an instruction, so
  101.25 MHz is roughly Flycast's 70 MHz or less and 115.7 MHz its 80 or less: the groove select stays at 30 frames
  a second (or below) on the core at every clock, and about half the presses, or more, are lost. The title is near the
  line at 115.7 MHz; without culling the core also drew it slower than a field (above), so culling and 115.7 MHz help
  Start there.
- On real hardware (200 MHz, two instructions a clock at best) both screens hold 60 frames a second, so the game's
  way of reading never shows.

A cure on the core's side would need a CPU about half again as fast. Short of that, a change to the game's input
code: below.

**The patch** (2026-12-03, the owner: "Try the patch"; `tools/naomi_rom/mknaomi.py`, `PATCHES`, written into the three
CvS MRAs as `<patch>` lines, which Main_MiSTer applies to the cartridge's first `<rom>` before writing it to DDR3).
How the game reads its inputs (capsnkb; capsnk and capsnka have the same code at the same addresses, only their data
addresses differ; MAME's RAM frame by frame around a press, `work/mame/lineup/edge.lua`, and MAME's `unidasm`):
- a vertical-blank callback (0x0C0218D4, registered at 0x0C021E7A) does the Maple poll (0x0C11F600: the JVS answer
  parsed into RAM), then 0x0C0212A8: for each input set (system switches, coins, P1 at 0x0C23464C, P2 0x3C after it)
  previous = current, current = the new state, pressed = current & ~previous, released = previous & ~current; then
  0x0C0215AC copies P1 and P2 into the sets the game reads (0x0C23473C, and per player at 0x0C2349A0 + 0x4CE, with
  the facing-adjusted sets after it);
- the main loop (0x0C02E94E) calls the auto-repeat routine 0x0C021570 for P1 and P2 (a held input repeats after 36
  iterations, then every 6: why the long hold on the board got through at last), then the game logic, and clears
  the vertical-blank counter 0x0C1E1738.

The patch moves the working-out and the copy into the main loop, once an iteration, before the game logic; the
callback keeps only the Maple poll. Every input set the game has is then worked out once a game frame, which at 60
frames a second is exactly what the game did, and below 60 every press held at one of the game's reads is seen (only a
tap shorter than a game frame, 33 ms at 30 frames a second, can still slip between two). 130 bytes in three
places (101 of them change): the callback's two calls become NOPs (0x0C02190E); the auto-repeat routine, written
three instructions shorter,
runs on into the copy after P2's call (P1's set address has bit 2 set, P2's not, in all three revisions); the copy,
shorter (one loop for both players), calls the working-out first. Moving only the copy fixed the groove select but not
Start on the title, which reads the poll's own set.

Checked:
- Flycast, the patched Rev C, the runs that lost presses before: all four title Starts (frames 9000 to 9003, 55 MHz)
  start the game; on the groove select (85 MHz) the taps beginning on odd frames move the cursor too (`work/naorun`,
  `cvsp.sh`).
- MAME, the patched capsnkb at full speed against the unpatched: the groove select's Down, Up and a 3-frame Down tap,
  coins, the test switch (LOADING TEST MODE NOW, the NAOMI system menu): every snapshot the same byte for byte
  (`fullspeed.lua`, `testmode.lua`).
- `mknaomi.py check` for the three sets: the MRA, its patches applied as Main_MiSTer does, writes what the image holds;
  capsnkb's program is byte for byte the EPROM patched for the tests above.
- The game's own test menu (GAME TEST MODE) is a program of its own in the EPROM (the header's test entry: ROM
  0x200000, 256 KB, loaded to 0x0C020000) with its own copy of these routines; the patch does not touch it.
On the board since 2026-12-03 (the three MRAs only, with `n2`; the owner's go) for the owner's test; the MRAs they
replaced are in `work/groove/board_mra`.

### Room (2026-12-02)

The owner: trim what is feasible for room, now and for what comes, keeping what a player sees and uses. The
Atomiswave core's changes after its release `ai` (the list builder's float colours, sub-pixel cull and far corners
about 1,450 ALMs, the sound CPU's cache) left build `k` 9 LABs short of fitting. What was taken out, each checked
against what it replaces:

| Where | Before (build `j`) | After (build `l`) | How | Checked |
|---|---|---|---|---|
| The MIE (`naomi_maple`) | 1,601 ALMs, an ARM with 8 KB of RAM | 1,019 | `naomi_mie.sv`: the answers in logic (and later its short answers from ROM templates) | `tb_mie` against `mie.c`: 4 million frames; the machine's 386 MIE answers as before |
| `sh4_periph` | 980 | 692 | 43 registers only kept and read back in a 64-word MLAB | `tb_periph` against the old module: 30 million clocks |
| The M2 board (`naomi_cart`) | 1,281 | 1,012 | the DMA chunk in MLABs; the ROM board's X76F100 only with `NAOMI_ROMID` (no game of the core's reads it) | `tb_ncart` as before |
| The framework's audio filter | 436 | 0 | `MISTER_DISABLE_AUDIO_FILTER`, as the Atomiswave core | |
| The main board's X76F100 | its bytes in an MLAB | a block RAM | (its read is registered) | |
| The OSD's menu text | a ROM in logic (in `hps_io`, 532) | a block RAM | the framework's `CONF_STR_BRAM` (from build `m`) | |

Left as they are: the CPU clock's PLL reconfiguration (`pll_cfg`, about 620 ALMs) keeps the four clock choices (two
would do without it: the owner's call; gone since the Atomiswave port of 2026-12-04, whose PLL makes the four clocks at
once and a clock switch picks one, 650 ALMs back with the four choices kept); the 315-5881 (528, already in block RAM where it can be); the renderer, the
CPU and the sound chip are the Atomiswave core's.

## Netboot images (the owner's idea; working as plain cartridges since 2026-12-02)

Ikaruga, Guilty Gear XX, Under Defeat, Capcom vs. SNK 2 and the other GD-ROM games, as netboot runs them: you supply
the decrypted game image (as a netboot setup uses), the core loads it from the SD card into DDR3 and presents it as the
DIMM board does, with no GD-ROM drive, no Ethernet and no DES.

**It needs no change to the core.** A NAOMI netboot image is a cartridge image (the "NAOMI" header at 0, the boot code
at the offset the header gives), as flash cartridges that run netboot images rely on. `tools/naomi_rom/mknetboot.py`
writes an `.mra` that loads it as an M2 cartridge without a key, with the BIOS and the header page as `mknaomi.py`
makes them, from a zip holding the `.bin` unchanged (yours, or one it makes, stored): the `.mra` finds the image by
its CRC and reads it in 32 MB slices (`offset` and `length`; Main_MiSTer holds each `<rom>` in memory before sending
it). Each slice reads the file from its start, but the system's cache keeps it: Capcom vs. SNK 2 loads in 14.8 s from
the whole image, 15.8 s from the earlier zip of compressed 32 MB pieces, cold or warm (`work/netboot/loadtime.py`:
`load_core` to the header page in DDR3; Guilty Gear X's MAME set 12.8 s). The owner's three
images (`work/netboot`, not in the repository), on the board with build `n2` at 101 MHz:

| Image | Size | What it is | On the board |
|---|---|---|---|
| `SNKGD_SL.BIN` | 152 MB | Capcom vs. SNK 2 (GD-ROM, GDL-0008), USA BIOS | runs: its attract fights, INSERT COIN. The image holds every region's title (its header: Japan, USA, Export, Korea, Australia; "MILLIONAIRE FIGHTING 2001" and "MARK OF THE MILLENNIUM 2001"), the BIOS picks: "Capcom vs. SNK 2 Millionaire Fighting 2001 (netboot).mra" is the same zip with the Japanese BIOS (epr-21576h, set `cvs2nbj`, 2026-12-05 for the owner): its intro runs on the MMS2 with `s11` |
| `epr-23062a_hack.bin` | 120 MB | MvC2's cartridge with 178 KB of its EPR patched (the 315-5881's data, decrypted) | runs: its copyright page, the music streaming |
| `ggx_v2p.bin` | 120 MB | Guilty Gear X's cartridge with 932 KB of its EPR patched | runs: its first-start EEPROM page, as the cartridge set |

The "upload" a netboot setup does over Ethernet is Main_MiSTer's load from the SD card or a network share into DDR3:
no network in the core. Limits: the core's 284 MB of cartridge space (a netboot guide counts all but five NAOMI and NAOMI 2 games
within a 256 MB DIMM); a game that talks to the DIMM board itself (its network or media commands) would need the DIMM board's
registers answered, as the netboot community's "fixed for DIMM" images avoid. Play, inputs and saves of these three
not yet tried by the owner.

**Open: Capcom vs. SNK 2 sometimes stopped at "LOADING GAME NOW..."** (main RAM's first MB unchanged for a
minute after; 2 of 5 loads from the whole image, 1 of 3 from the zip of pieces, at 73.6 and 101 MHz; 19:13 to 19:26 on
2026-12-02). Looked into the same evening, then set aside (the owner's call: it took too long):
- "LOADING GAME NOW..." is the game's own screen, not the BIOS's: the BIOS has copied the 2 MB at 0x1000 and jumped to
  it; the game then loads its files (a table at 0C16A5A4: image offset, length, 32-byte aligned) by G1 DMA, waiting on
  SB_GDST (its routine at 0C136210 also writes DMA_OFFSETH with 0xA000 set before and 0xC000 after; both are harmless
  here).
- No fault was found in `naomi_cart.sv`, `holly_sb.sv`, the second-level cache's tokens, the DDR3 arbiter or the sound
  CPU's data cache by reading them.
- Two later stops (20:00 at the title, 20:10 at the Capcom logo) were not the core's: the NAOMI sessions all locked
  the board as "naomi", so `board.sh` let one in while another held it; another session's game load ran over the
  20:10 one, and a 1.6 GB copy to the same network share ran during the 20:00 load (whose cartridge region was not
  checked). The 19:13-19:26 stops had no such overlap that anyone found.
- With the board to itself, 13 loads in a row ran 4 to 5 minutes each with no stop (`work/cvs2_watch*.sh`: main RAM,
  the frame buffer, sound RAM and video memory compared every 10 s; a stop is 60 s with neither main RAM nor the frame
  buffer changing), and the cartridge region in DDR3 equalled the image after each of the 9 checked.
So either the stops were the board's shared use or a load gone wrong, or the hang is rarer than it looked. If it comes
back: the `NAOMI_DBG=1` build's register log (`tools/board/README.md`) shows what the CPU waits on; check the
cartridge region against the image first (`work/netboot/cvs2_mb_crc.txt` holds its CRC per MB).

**What it could save.** With netboot images the core needs no GD-ROM drive, DIMM board, DES, M1 or M4 decryption (none
of them is built), and the cartridge games can come as netboot images too. The plain M2 path stays (the BIOS reads a
DIMM board's memory through the same ROM board registers). What could go is the 315-5881 (`m2crypt.sv`, about 530
ALMs and its tables, and the protection channel in `naomi_cart.sv`): only MAME's sets of Guilty Gear X, MvC2, Puyo
Puyo Da!, Giga Wing 2 and Zero Gunner 2 use it. Dropping it would mean those five only from netboot images with the
protection patched out (as the two above), not from MAME sets: the owner's call.

No security PIC is needed (the owner's question, 2026-12-02, about the "zero key" PIC netboot setups use): a real DIMM
board will not run without a PIC, and netboot setups fit one whose DES key is all zeros (a PIC16F628A image with the
key 0000000000000000 and the loader name ABC.BIN), because the netboot tools send the decrypted image and set the zero
key, which the DIMM firmware takes as "no decryption". The core plays the DIMM board itself, so it simply holds the
decrypted image and decrypts nothing: no per-game PIC, no DES, no PIC file in the MRA. Should the BIOS or a game ask
the DIMM board about its PIC, the core can answer as a zero-key PIC would.

### Atomiswave conversions and two more netboot images (2026-12-03)

The owner's Atomiswave-to-NAOMI conversions ("AW Header and BIOS Fixed": 35 images, and 2 marked "not tested") and two
netboot images (Ikaruga, `ikaruga-dc.bin`; Puyo Pop Fever, `puyo_fever.bin`), each made into a stored zip and an `.mra`
by `mknetboot.py` (`work/netboot/batch.py`, USA BIOS, the Atomiswave core's button names). Sets `awn00` to `awn23` by
the conversion's AW number (suffixes: `u` unlocked, `d` debug, `p` pause, `v` violent), `ikarugadc`, `puyofevnb`. The
conversions' `.mra`s go in `_Arcade/_NAOMI/_Atomiswave` (the core is found from that subfolder), the netboot
images' (these two and the three of 2026-12-02) in `_Arcade/_NAOMI/_Netboot` (`_netboot` since 2026-12-05; both folders so named on the owner's word,
2026-12-04). Images 40 to 240 MB.

Button names (2026-12-05, the owner: every game's buttons named for mapping): where the Atomiswave core had none, from
the games' I/O tests and how-to screens, Flycast's input lists and presses tried in the emulator (`work/netboot/btn_aw.py`
sets them in `batch.py` and on the MRAs made): Dirty Pigskin Football Pass Red, Pass Blue, Turbo; Faster Than Speed
Boost (shifting is the stick); Maximum Speed none (the stick shifts); Force Five Punch, Kick, Guard (buttons 1, 2, 4);
Kenju Light/Strong Punch, Special, Light/Strong Kick (button 3's action not seen, named as the Atomiswave fighters'
third); Bass Fishing Simulator Rotate Left, Rotate Right; Sega Clay Challenge Pump and Sports Shooting USA Gun Down (the
gun's tilt switch; both need a light gun the core does not have); Sushi Bar Rotate Left (A), Rotate Right (B), Drop
(C). Animal Basket (A to E) and Salaryman Kintaro (Buttons 1 to 5) keep generic names: nothing certain found.

How a conversion boots: the header's loader (64 or 128 KB to 0D000000, entry 0D000500, the same code in every one)
clears video memory, then reads the game through the ROM board's PIO with auto-increment from offset 0x2000FF00 (4.5 MB
to 0C00FF00, then 1 MB from +16 MB to 0D010000) and jumps to 0C010200. A header byte 13F of 1 or 2 would pick a 128 or
256 MB bank of the image by two DIP switches (a byte the BIOS keeps at 0C2961FD); it is 0 in all 37.

Puyo Pop Fever's header asks for the ROM board's serial chip (42C = 1), which only a `NAOMI_ROMID` build has: on the
board the BIOS shows **BOARD MALFUNCTIONING** with its logo.

On the board (build `n2`, 101.25 MHz, `work/check_awc.sh`: 60 s after the load, main RAM sampled, three pictures of
the frame buffer; the unclear ones again after 150 s, and the stopped ones retried; pictures in `work/board/g19*_<set>`,
the sheet `work/board/awc_sheet_all.png`):

| Game | Set | Size | Result |
|---|---|---|---|
| Animal Basket | `awn16` | 64 MB | runs: its attract |
| Demolish Fist | `awn14` | 128 MB | runs: its 3D attract (the first try stopped before drawing; see below) |
| Dirty Pigskin Football | `awn13` | 128 MB | runs: its 3D attract (the first try stopped, right after Demolish Fist's) |
| Dolphin Blue | `awn00` | 128 MB | runs: its 3D attract, CREDIT(S) 0 |
| Faster Than Speed | `awn10` | 144 MB | runs, at its wheel and pedal setup page (the core has no analogue inputs) |
| Force Five | `awn18` | 128 MB | runs: its 3D attract, INSERT COIN(S) |
| Guilty Gear Isuka | `awn01` | 144 MB | runs: its attract, INSERT COIN(S) |
| Guilty Gear X ver. 1.5 | `awn20` | 128 MB | runs: INSERT COIN |
| Fist of the North Star | `awn15` | 128 MB | runs: INSERT COIN |
| Kenju | `awn23` | 128 MB | runs: its 3D attract |
| Knights of Valour, and Dubhe unlocked | `awn03`, `awn03u` | 128 MB | run: its attract, INSERT COIN(S) |
| Maximum Speed | `awn09` | 144 MB | runs, at its wheel and pedal setup page |
| Metal Slug 6 (all eight: debug, pause, violent) | `awn08*` | 240 MB | the Japan-only WARNING page at 60 s, main RAM changing; **black and stopped at 150 s** (looked at on `awn08`) |
| NeoGeo Battle Coliseum, and unlocked | `awn04`, `awn04u` | 240 MB | white at 60 s; at 150 s its attract (CREDIT(S) 0), running |
| Salaryman Kintaro (Net Select) | `awn07` | 144 MB | runs: its attract |
| Samurai Shodown VI | `awn06` | 240 MB | white at 60 s, main RAM changing (twice); **black and stopped at 150 s** |
| Sports Shooting USA | `awn11` | 128 MB | runs: its attract, CREDIT(S) 0 |
| The King of Fighters NeoWave, and unlocked | `awn05`, `awn05u` | 128 MB | "Now Loading..." at 60 s, main RAM changing; **stopped black** at 150 s, and at 60 s on the retry (`awn05`) |
| The King of Fighters XI, and all fighters | `awn02`, `awn02u` | 240 MB | runs: its logos at 60 s, the SCORE RANKING at 150 s |
| The Rumble Fish 2, and unlocked | `awn19`, `awn19u` | 192 MB | run: its attract, INSERT COIN(S) |
| The Rumble Fish, and characters unlocked | `awn17`, `awn17u` | 128 MB | run: INSERT COIN(S) |
| Sushi Bar (Tore Tore Sushi) | `awn12` | 128 MB | runs: its attract, INSERT COIN(S) |
| Bass Fishing Simulator ("not tested") | `awn22` | 128 MB | runs: its title, INSERT COIN(S) |
| Sega Clay Challenge ("not tested") | `awn21` | 128 MB | runs: its attract |
| Ikaruga (netboot) | `ikarugadc` | 40 MB | **stops before drawing anything**, twice: the load finished (header page and cartridge checked), main RAM's first MB unchanged from 60 s on |
| Puyo Pop Fever (netboot) | `puyofevnb` | 200 MB | BOARD MALFUNCTIONING (the serial chip, above) |

So 26 of the 37 conversion sets (21 of 24 games) reach their attract or title (two at the wheel setup page), and 11 sets of 3 games
(Metal Slug 6, Samurai Shodown VI, KOF NeoWave) stop after their first minute. Ikaruga stops at once; Puyo needs the
serial chip.

How a stop looks: the frame buffer stays as it was cleared and main RAM's first MB no longer changes. Twice the game
loaded right after a stopped one stopped with **the same CRC** as the one before (Dirty Pigskin after Demolish Fist,
Puyo after Ikaruga): it never wrote main RAM, so the core did not start or stopped at once, and the game after it ran
again. Each MRA's load finished every time (`check_board2.sh` now reads the header page's set name and the
cartridge's own header after the load). The three that stop late run their first minute every time, then stop; Ikaruga's
header loads three pieces (0xB3C0 bytes to 0C020000, 0xFAF40 to 0D100000, 0x40 from the header's own page to
0D001600), where every other image here has one. Next: the `NAOMI_DBG` register log on Ikaruga and on Metal Slug 6.

### Puyo Pop Fever's serial chip, patched out (2026-12-05)

With header byte 42C set to 0 (no ROM board serial chip wanted) Puyo Pop Fever's netboot image runs in Flycast with no
serial chip at all: NOW CHECKING, the SEGA / SONIC TEAM page, PRESS START BUTTON, its attract (`work/netboot/nbfly.sh`,
`nbx_puyo_42c`; as it is, BOARD MALFUNCTIONING, ERROR 04). The core without `NAOMI_ROMID` reads no chip either, so the
.mra carries `<patch offset="0x42C">00</patch>` in its first slice. Not yet tried in the core.

### The converter script (2026-12-05, the owner's decisions)

Netboot images come from random places in random archives and names, and can't be given out, so the core gives out a
script instead: `tools/naomi_rom/naomi_netboot_converter.sh`, run on the MiSTer from the Scripts menu (bash around
Python 3.9, MiSTer's own; no hash list needed). The owner's decisions: the images go in `games/NAOMI/netboot`, the zips
in `games/mame`, the original is deleted once its zip is written and checked; tested images that run get their .mra in
`_netboot`, the not tested and the known problems in `_netboot/_preliminary`; the .mra folder found on each card (people
keep NAOMI .mras in different places: the owner's db puts them in `_Arcade/_Decoryah/_Naomi`).

What it does:
- **Reads** plain images (.bin, .dat, any name), .zip, .7z, .rar, .gz/.xz/.bz2/.tar, split archives (.part1.rar,
  .r00, .7z.001, .z01: all the parts go together) and archives with passwords (`PASSWORD=` lines in
  `naomi_netboot_converter.ini`, each tried; the first that gives a NAOMI header is the one): Python's zipfile for plain
  zips, MiSTer's `/media/fat/linux/7za` (p7zip 16.02: 7z, zip with ZipCrypto or AES) and `/usr/bin/unrar` (5.91).
- **Checks** each image's header: "NAOMI" (else not a netboot image), "NAOMI2" (NAOMI 2: no), SYSTEM_X_APP (an
  Atomiswave image: its own core), GD-ROM disc files (.gdi, .chd, .cdi, trackNN.bin: not netboot images), at most 284
  MB, boot code in the header and inside the image (a cut-short download fails here).
- **Knows** the images tested on the board by CRC (`KNOWN_ROWS`: set name, name, BIOS, buttons, status works / problem /
  untested and a note), from `mknetboot.py`'s .mras of 2026-12-02/03 and the board results above; an image it doesn't
  know gets a set name `nb_<title>_<crc>`, its header's title + " (netboot)", the USA BIOS where the header allows it,
  status not tested. Atomiswave conversions (game ID AWnn, entry 0D000500) go in `_Atomiswave` (the owner's plan for
  them is still to come).
- **Writes** `games/mame/<set name>.zip` (stored, the image unchanged, the zip comment `naomi_netboot_converter <crc>`;
  another file with that name: `<set name>_<crc>.zip`), synced and read back with its CRC checked before the original
  goes; the .mra as `mknetboot.py`'s (32 MB slices, 0xFF to the MB, the header page) plus the 42C patch where the header
  wants the serial chip, and the BIOS settings record (as `mknaomi.py`'s) only for a 1-player-only or vertical-only game.
- **Leaves in place** an archive no password opens and a split archive whose first part is missing (fixable, then run
  again); **moves** everything else it can't use to `_not_converted` with the reason in `reasons.txt`.
- **Runs again** safely: an image already in games/mame is only checked (its original deleted, no second .mra); the
  .mras of all the zips it made are made again from its table, so after an update a game tested since moves out of
  `_preliminary`; an older .mra of the same set (its own, or `mknetboot.py`'s) elsewhere in `_netboot` / `_Atomiswave`
  is removed; `_Netboot` is renamed `_netboot` (in two steps: the card ignores case).
- `--check` reads and reports only (the archives' listed CRCs, no unpacking): for looking through a folder first.

Tested (`work/netboot/nnctest`: `mkfix.py` makes a card from the owner's images, `run.sh` runs it in WSL with Windows
7-Zip behind a wrapper, `verify.py` rebuilds each .mra's cartridge region as Main_MiSTer loads it): a plain .bin in a
subfolder, a 7z with its file list encrypted, an AES zip, a 7z in 100 MB volumes, a stored zip, a 7z with an unknown
password, NAOMI 2, Atomiswave, .gdi, track03.bin, a cut-short image, a broken zip, a RAR part without its first part, a
taken zip name, the old `_Netboot`: each as described; the six .mras' cartridge regions equal their images (Puyo's with
42C zeroed), and equal the board-tested `mknetboot.py` .mras but for the comment, the member's name and Puyo's patch.
Not yet tried: `unrar` on the MiSTer itself (WSL has none; RAR went through 7-Zip), and the script on the MiSTer.

**One folder, the machine in the name (2026-12-05, the owner).** Every .mra in `_netboot` (and `_netboot/_preliminary`),
its name ending in what the game is: (Naomi), (Atomiswave) an Atomiswave game converted to the NAOMI, (Port) a game
ported to the NAOMI from another machine (by the table only: an image's header doesn't say). "(netboot)" is gone from the
names. The first versions' `_Atomiswave` .mras are made again in `_netboot` (the zips of `mknetboot.py`'s .mras count as
the script's own: their set names) and the emptied old folders removed. **Chihiro and Triforce images are left where
they are** ("shouldn't go through"): a Chihiro image starts with an Xbox FATX file system, a Triforce one is a GameCube
disc (C2339F3D at 1C); the report lists them apart. NAOMI 2 images ("Naomi2" in the owner's downloads) still go to
`_not_converted`. Two fixes on the way: an archive member without a CRC in the list (an AES zip's) got none after it was
unpacked (a crash); a member with one is no longer read through once just for its CRC (the tool checks it as it
unpacks, and the zip written is checked against it), a whole decompression less for each image on the MiSTer. The
fixture card (`mkfix.py`) has a Chihiro image in a 7z, a Triforce image, a "Naomi2" image and an old-layout
`_Atomiswave` .mra with its zip: each as described, the seven .mras' cartridge regions equal to their images.

**The share's own downloads (2026-12-05).** A first `--check` of the owner's `games/NAOMI/netboot` (212 files, on the
MMS2) showed what random downloads look like, and the script now handles them:
- The community Atomiswave conversions (the "AWNAOMI" loader) have game ID `ABC0`, maker "DARKSOFT RULEZ" or
  "WWW.ARCADEMODBIOS.COM" and "AWNAOMI" as every title: they were taken for NAOMI games. An Atomiswave conversion is now
  any image with the loader's entry 0D000500, and its name comes from the Atomiswave header inside it (`SYSTEM_X_APP`,
  usually at FF00, the title at +30; KOF XI's and Isuka's at 2400 have none). The header read is 0x10100 bytes.
- Titles are cleaned: dashes around them ("-IKARUGA-", "------- STAR SEEKER ------"), a region at the end ("IN USA --",
  "/USA", "(USA)", "USA VERSION"); "SAMPLE GAME ..." (a placeholder some builds keep) counts as none. With none, the
  name is the file's (`GuiltyGearXXAccentCore_v6.bin.rar` gives "Guilty Gear XX Accent Core v6").
- Two images with one name (two versions of a game) are told apart by the file each came in: "IKARUGA [ikaruga_v2]
  (Naomi)". The zip's comment keeps that file's name (`naomi_netboot_converter <crc> <file>`), as the original is
  deleted and a later run makes the .mras again. Set names of Atomiswave conversions start `aw_`.
- A disc image's member (.iso, .gdi) is looked at first: a Triforce disc in a .7z or .rar is left in place with the
  other machines' games, not moved to `_not_converted`.

Fixture card: an `ABC0` Atomiswave conversion with its title only at FF00, a "SAMPLE GAME IN USA" image named from its
file, a second "-IKARUGA-" (the clash), a Triforce .iso in a 7z: each as described, all ten .mras' cartridge regions
equal to their images, a second and third run stable.

**The owner's folders (2026-12-05).** The NAOMI .mras moved from `_Arcade/_NAOMI` to `_Arcade/_Manual/_Decoryah/_Naomi`
(the owner's word: next to the Atomiswave core's `_Atomiswave` there), and the first versions' Atomiswave conversions'
.mras (`_Naomi/_Atomiswave`, `mknetboot.py`'s) put aside as `_Naomi/_AtomiswaveOLD` ("they are going away"): the
script leaves a folder of another name alone, so they are not made again in `_netboot`. In finding the .mra folder, a
subfolder whose name ends in "OLD" counts for the folder it is in (its 37 .mras outnumbered `_Naomi`'s own).
Later that day, on the owner's word, `_AtomiswaveOLD` and the 37 zips only its .mras loaded (`awn00.zip` to `awn23.zip`,
6.3 GB in games/mame; no other .mra on the share used them) were deleted; `naomi.zip` stays.

**MAME's names, and "tested" by build (2026-12-05, the owner: "Naming of the mra's should follow MAME naming").** An
image's .mra is named with MAME 0.289's description (`:` and `/` written as ` - `, as the cartridge .mras), then
(Naomi) / (Atomiswave). The script carries a table made by `work/netboot/mamenames` (`mamehdr.py`, `chunks.py`,
`gen.py`, `inject.py`) from the saved `-listxml` (`work/mramore/all.xml`) and the MAME ROMs (read only):
- a cartridge by its header's game ID and date (0x134, 0x130), read from MAME's own first ROM (133 of the 307 sets
  have a plain header there); where revisions share a header (20 headers, 60 sets), by the first ROM's CRC, or with a
  few bytes patched (the community's fixes: the 18 Wheeler DX image is `18wheelr` with 8 bytes changed) the revision
  most of whose eighths (8 CRCs of 512 KB) are the image's;
- a GD-ROM game (no CHDs here: MAME's discs can't be read for their headers) by ID and date where checked by hand
  (`curated.json`: 22 builds; an ID padded with a zero byte counts as a space, "BHD\0"), else by its header's title
  against the description's name (before " (", or before its subtitle), or a title checked by hand (an image whose
  ID is the placeholder ABC0: "ROYAL RUMBLE" is `wwfroyal`);
- several still (two revisions of a disc): what their names share ("Lupin The Third - The Shooting");
- an Atomiswave conversion by the title in its Atomiswave header against the Atomiswave core's .mra names, with a
  few by hand (nine: "HOKUTO NO KEN", "NETSELECT", "TORE TORE SUSHI"...). The header is the "SYSTEM_X_APP"
  whose title is text: the AWNAOMI loader's code has the word too (at 0x2400 in some images, before the header at
  0xFF00), and taking that one gave no title.
None found: the header's title, cleaned, or the file's name, as before. On the share's 147 images (dry run,
`t9.py`): all named from MAME or the Atomiswave core; a handful by what revisions share ("Capcom Vs. SNK 2",
"Radirgy", "The House of the Dead 2", "Guilty Gear XX #Reload": the disc's revision can't be told without it).

The tested table (`KNOWN_ROWS`) takes a build too ("BDV0/20010804"): a game tested on MiSTer counts for every image of
that build, whoever made the file, so after an update it leaves `_preliminary` for everyone; a row by CRC is kept for
one file that differs (a hack, a fixed image). The table's
names are MAME's too (Capcom Vs. SNK 2's two, Ikaruga, Marvel Vs. Capcom 2, Puyo Pop Fever; three Atomiswave rows
as the Atomiswave core names them: Sega Bass Fishing Challenge, Salaryman Kintaro, Sushi Bar); a run moves an .mra
to its new name (the old one goes).

**One naming rule for every image** (2026-12-05, the owner: the tested games' zips `cvs2nb`, `ggxnb`, `ikarugadc`,
`mvsc2nb`, `puyofevnb` and their names "(v2p)", "(hack)", "[21cd2c52]" did not follow the rest; then: MAME's short
names in the zips, a prefix per kind, the CRC always). The .mra: MAME's name, a second image of one name with its
file's name in [ ] (an Atomiswave conversion's versions too: "Metal Slug 6 [violent]"). The set name and the zip:
`nbnm_` (a NAOMI game), `nbaw_` (an Atomiswave conversion) or `nbpt_` (a port), MAME's set name (the Atomiswave
core's .mra's for an Atomiswave game; several revisions the image can't tell apart: the parent's, `MAME_PARENT`; a game
MAME doesn't have, and a port: the name's first 12 letters and digits), and the image's CRC:
`nbnm_cvs2_034b1533.zip`, `nbaw_anmlbskt_5a246d6b.zip`, `nbpt_ikaruga_305f21eb.zip`. A second .mra of one image
takes its own name's set (Capcom Vs. SNK 2's Japan one: `nbnm_cvs2mf_034b1533`, in `nbnm_cvs2_034b1533.zip`). The
tested table keeps no set names, only names, BIOS, kind, status, notes and buttons. On the share all 146 images have a
MAME set: 132 one, 14 several revisions (`cvs2`/`cvs2mf`, `hotd2`/`hotd2o`/`hotd2e`...).

**Ports.** A port's image has an ordinary NAOMI header (the BIOS needs one), so the format doesn't tell it from an
arcade game. The sign: the game ID ABC0 (the SDK's placeholder) with a MAME game's title, and a date none of that
game's known builds has. Four of the share's five ABC0 NAOMI images are arcade games given the placeholder, each with
its arcade build's date (Power Stone BAB0 1999-01-19, WWF Royal Rumble BCD0 2000-05-25, Capcom Vs. SNK BBT0
2000-08-04, Giant Gram 2000 BCC0 2000-07-03): `mame_name` now names them from that build only. The fifth, "IKARUGA"
by TREASURE, 2002-09-05 (the Dreamcast version's release date; the arcade's GD-ROM is BEJ0 2001-12-20, added to the
curated builds), is the Dreamcast Ikaruga made to boot on a NAOMI: "Ikaruga (Port)", where it was named as the arcade
game before. A GD-ROM game MAME has no build for can't be told this way (no date to compare): it stays a NAOMI game.

A run renames a zip of an earlier version's name to the rule's (its .mras go first, then are made again; when a zip of
the new name holds the same image, the old one goes): the share's 146 so, twice. A zip of the first versions has no
comment: the file name in [ ] is its member's (`puyo_fever`). Capcom Vs. SNK 2's Japan .mra carries MAME's Japanese
set's name (`cvs2mf`, GDL-0007A) though the image is the USA disc's build (GDL-0008), shown with the Japan BIOS.
Tested on the fake card (`work/netboot/nnctest`): the renames, a duplicate removed, every .mra's cartridge equal to its
image, a second run changing nothing.
