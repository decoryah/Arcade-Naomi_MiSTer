# Working on a board over SSH

Scripts for a MiSTer reached as the SSH host `mister` (a key login as root; `~/.ssh/config` names the address). They
launch games, take screenshots and read the core's state back, so a fault can be looked at and bisected across builds
without anyone at the board. Screenshots need the build with the HDMI scaler; they work under direct video too.

- `use.sh <file.rbf>`: makes a build in `/media/fat/aw_hold` the only Atomiswave core in `_Arcade/cores` (the others
  go to `aw_hold`). A file of the same name already in `cores` must be replaced there directly.
- `shot.sh "<mra name>" <wait s> <n> <gap s> <tag>`: starts a game (`load_core` through `/dev/MiSTer_cmd`), waits,
  takes n screenshots and fetches them into `$AWB/<tag>/`.
- `seq.sh <n> <gap> <tag> [cols]`: n screenshots of the running game, tiled into `<tag>.png` (ffmpeg).
- `tour.sh <tag> <wait> "<mra>"...`: each game in turn, four shots each.
- `dec.sh <dir>` with `diag.py` (builds before 2026-11-29, which had the OSD's Diagnostics overlay): its rows read out of field screenshots (338 x 240) as twelve hex words a
  shot. Diagnostics is switched on for a game by a 16-byte `/media/fat/config/<setname>.CFG` holding the status bits
  (bit 5: byte 0 = 0x20); bit 7 (0x80) switches the second-level cache off.
- The running core's memory is in `/dev/mem`: main RAM at 0x38100000, video memory at 0x39100000, sound RAM at
  0x39900000 (`devmem 0x38100000 32`). What the CPU still holds in its caches is not there yet.
- `awlog.py [n]` (on the board, python3): the register log of a debug build (`AW_DBGLOG`, `rtl/dbg_log.sv`): every
  register access of the CPU with the field it fell in, and at each vertical blank seven counters from the CPU's side
  (addresses FFFF01 to FFFF07: clocks, instructions retired, second-level tokens, line hits, line misses, single hits,
  single misses). `awstat.py [n]` turns those into a line a field: instructions, clocks an instruction, hits, misses,
  STARTRENDERs. A debug build is made by adding `set_global_assignment -name VERILOG_MACRO "AW_DBGLOG=1"` to the qsf.
  The NAOMI core has no room for that one's counters: `NAOMI_DBG=1` builds the same ring (same place, `awlog.py`)
  with only the register accesses, the PC samples (FFFF20), each G1 DMA's end (FFFF30, its SB_GDSTAR) and Holly's
  interrupt level when it changes (FFFF31).
- `awpic.py [-raw] [-from s] [-to s] [-f file]` (on the board, python3): the picture timing build's log
  (`NAOMI_DBGPIC=1`, `rtl/pic_log.sv`, the same ring without the register accesses): STARTRENDER, TA_LIST_INIT, the
  ends of list at the input and in the list builder, the lists built, each field's drawing start and done, the
  vblank-in line and vblank-in raised (the elastic wait between), render done, the swap, each with the system clock's
  count; after each STARTRENDER the CPU's clocks, instructions and bus waits (main RAM, the TA, the rest) and the
  system side's waits (a full TA FIFO, a hand-off, the list builder's input, the CPU's DDR3 reads); from build `jr14`
  on also the main RAM wait on writes, the wait while a miss's lines read ahead arrive, the second-level misses. A line a picture:
  where its time went (the columns in the script's head).
- The debug build also logs, at each vertical blank, the CPU's exceptions (FFFF0A: count, FFFF0B: the last one's PC,
  FFFF0C: EXPEVT, FFFF0D: its access address), the caches' fills and write-backs (FFFF0E, FFFF0F, FFFF10) and, 32 times a field, the last retired PC (FFFF20). `awdump.py <address>
  <bytes>` prints main RAM as 16-bit words and `shdis.py -` disassembles that.
- Also at each vertical blank: the renderer's state (FFFF11 to FFFF14, `holly_pvr`'s debug word: drawings started,
  the buffers shown, waiting and finished, building, rendering, the STARTRENDER state) and the texture copy's
  (FFFF15, `vram_snap`), and the ARM sound CPU's memory accesses and the clocks it waited for them (FFFF16, FFFF17).
  `awpvr.py [n]` prints the renderer's a line a field. `awta.py` tells from a log how the game hands
  its pictures over: each STARTRENDER renders the region of the last TA_LIST_INIT, or one built before it (built a
  field ahead, as Metal Slug 6 does nearly always and KOF XI in some stretches).
- `awslow.py [idle_lo-idle_hi]` (on a debug build's log): what limits a stretch, field by field: instructions, clocks an
  instruction, PC samples outside the game's idle loop (busy to the field's end: the CPU), STARTRENDERs, the renderer's
  drawing clocks against a field (longer: the renderer).
- Main RAM read through `/dev/mem` may be behind the CPU: what its write-back operand cache holds is not written yet.
