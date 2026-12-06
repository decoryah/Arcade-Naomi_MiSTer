# awprof: Atomiswave workload profiler (Flycast-based)

Measures what each Atomiswave game actually asks of the hardware, to size an FPGA
implementation (SH-4 soft core, PowerVR2/CLX2, memory system) before writing RTL.

## What it measures (per 60 Hz vblank)

| Area | Counters |
|---|---|
| SH-4 load | instructions, **idle** instructions (detected wait loops), busy issue cycles (sum of SH-4 issue cycles, i.e. a single-issue, stall-free core) |
| Instruction mix | FP single/double arithmetic, FTRV, FIPR, FSCA/FSRRA, FDIV/FSQRT (single/double), FP moves, memory ops, branches, multiplies, SLEEP |
| Caches | Model of the SH7091 caches: 8 KB I-cache and 16 KB O-cache, direct-mapped, 32 B lines, IIX/OIX/ORA index modes, copy-back/write-through per P0/P1 and CCR. Also models PREF, OCBI/OCBP/OCBWB, MOVCA.L, CCR ICI/OCI and cache address-array writes. Counts misses, line fills and write-backs. |
| Bus traffic | Bytes per region: system RAM (cached and uncached), VRAM, TA FIFO, boot ROM, AICA registers and RAM, Holly/PVR registers, P4 registers, OC-RAM. Store-queue flushes by destination (TA, VRAM, RAM). |
| DMA | Ch2 (TA polygon path vs. texture path), cartridge DMA and PIO bytes, G2 (AICA) DMA |
| PowerVR2 | Renders per frame, render-to-texture, TA bytes. Triangles, strips and vertices for the opaque, punch-through and translucent lists. Modifier volumes and triangles. Screen-space fill per list, clipped to the tile area, which gives overdraw. Textured fill. Auto-sorted translucent triangles. Unique textures and their bytes per frame. |
| Features | Histograms weighted by triangle count: texture format, VQ, mipmaps, twiddled/stride, filter mode, shading instruction, blend modes, fog, offset colour, two-volume, shadow, depth/cull modes, texture sizes. Also every PVR register value seen at render time. |

### Idle detection

The SH-4 runs at its real 200 MHz timing, so the instruction count per vblank depends on how
long the game waits. *Busy* instructions are the ones that matter. An iteration of a loop
(two taken backward branches to the same address) counts as **idle** when all of these hold:

- the general registers and the T bit equal those of the previous iteration;
- there was no "hard" side effect, i.e. no I/O register write, no store-queue flush that
  feeds TA/VRAM or changes RAM, and no cache-array or CCR write;
- either every RAM location written during the iteration holds its original value again,
  or the iteration has exactly the previous iteration's length. The second case catches
  idle loops that store timer or poll values on every pass, such as KOF XI's task scheduler.

From the second consecutive idle iteration on, the iteration's instructions count as idle.
Nested loops are not double counted. Time spent in SLEEP is not an instruction, so it is
excluded automatically.

Validated by tracing (`AWPROF_TRACE_FRAME`): KOF XI's ~750-instruction scheduler loop is
classified idle, while its inner task loops (which advance counters) and real per-frame work
are not.

## Pieces

- `src/awprof.{h,cpp}`: the profiler. It is compiled into Flycast when `-DAWPROF=ON`, which
  also defines `NO_REND`, so rendering is replaced by the TA parser.
- `apply_patches.py`: inserts the hooks into a Flycast checkout (idempotent). The hooks are
  the interpreter loop, the memory handlers, vblank, render pass, cart DMA/PIO, Ch2 DMA,
  G2 DMA, and the libretro entry points (headless, interpreter forced, real SH-4 speed).
  `flycast-awprof.patch` is the resulting diff against upstream `027b1054`.
- `frontend/awrun.c`: a minimal headless libretro frontend. It runs until a given vblank
  count and plays a scripted input sequence:
  - attract mode first;
  - then a repeating 600-frame cycle of coin, start, buttons and left/right;
  - light gun: trigger with an aim point that sweeps the screen;
  - driving: accelerator held.
- `run_all.sh`: profiles all games in parallel.
- `summarize.py`: per-game percentiles, written to `report.md` and `report.json`.
- `contact.py`: tiles the snapshots into contact sheets (needs Pillow).
The 28-game run was made with `run_all.sh 5400 2100 7` and
`summarize.py results --skip 600 --attract 2100`, in the WSL working copy `~/awprof`.
Its outputs:
- per-game verdicts and the full tables: `docs/workload.md` and `docs/workload_tables.md` in the Atomiswave core's repository;
- in `../work/awprof/`, outside the repository:
  - `report.json`;
  - the contact sheets;
  - per-game summaries;
  - the per-vblank CSVs (`per-game/frames-csv.tar.gz`).

## Build and run (WSL Ubuntu)

```
git clone https://github.com/flyinghead/flycast.git
git -C flycast checkout 027b1054 && git -C flycast submodule update --init --recursive
python3 apply_patches.py flycast src
cmake -S flycast -B build -DLIBRETRO=ON -DAWPROF=ON -DCMAKE_BUILD_TYPE=Release \
      -DUSE_OPENGL=OFF -DUSE_VULKAN=OFF -DUSE_HOST_LIBZIP=OFF -DUSE_LUA=OFF -DUSE_BREAKPAD=OFF -DUSE_OPENMP=OFF
make -C build -j8
gcc -O2 -o awrun frontend/awrun.c -I flycast/core/deps/libretro-common/include -ldl -lm
# roms/ holds MAME romsets incl. awbios.zip; sys/dc/awbios.zip also needed
AWPROF_OUT=results/kofxi ./awrun build/flycast_libretro.so roms/kofxi.zip 6000 2400 sys save
python3 summarize.py results --skip 600 --attract 2400
```

Optional environment variables:
- `AWPROF_SNAP_EVERY=N` writes a flat-shaded PNG of the polygon lists every N frames
  (textured polygons are tinted by texture address) to check what scene the game is in.
- `AWPROF_TILE_EVERY=N` runs the PowerVR2 tile model on every Nth render (off by default; it costs
  about 3× the run time at N=4). `run_all.sh` passes it from `TILE_EVERY`, and takes the results
  directory from `OUT`.
- `AWPROF_DUMP_AT=N,N,...` writes the first render at or after each listed vblank to
  `<prefix>.dump<vblank>.bin`: its polygon lists as the emulator parsed them, the palette, the
  video memory, the chip's registers and the polygon stream as the game sent it (about 8 MB a
  dump; the layout is at the top of the dump code in `src/awprof.cpp`). The 2D renderer's benches
  draw these (`sim/aw2d/frames.sh`) and feed the streams to the list builder (`sim/aw2d/tb_lb.cpp`).
  Two runs of a game do not give the same frames: the emulation is not repeatable to the vblank.

The summary's histograms `op.shape`, `pt.shape` and `tr.shape` (by triangles) and `*.shapearea` (by
drawn area) class every strip: 0 a screen-aligned rectangle at one depth with one colour and a
straight texture, 1 the same with colours that differ between corners, 2 the same with a rotated
texture, 3 any other outline at one depth, 4 depth differs between vertices.
- `AWPROF_TRACE_FRAME` and `AWPROF_TRACE_COUNT` dump an instruction and memory-access trace
  annotated with idle-detector decisions.

With the interpreter, the summary also has `fpscr` (FPSCR at every FPU arithmetic instruction), `regs` (reads and
writes per register address: the SH-4's on-chip registers, its cache and TLB arrays by 16 MB block, Holly, PVR,
AICA and the rest of area 0 outside memory) and `events` (interrupts taken, by INTEVT; exceptions as
0x10000 | EXPEVT; Holly interrupts raised, as 0x20000 | id). `work/sh4/regs.py`, outside the repository, turns
`regs` and `events` into tables.

The AICA's ARM7 runs on Flycast's recompiler unless the core is built with `-DCMAKE_CXX_FLAGS=-DTARGET_NO_AREC
-DCMAKE_C_FLAGS=-DTARGET_NO_AREC` (in its own build directory). Then the interpreter runs it and the summary has
`arm`: instructions fetched, the share in FIQ mode, instruction classes (data processing by opcode, loads and stores,
multiplies, PSR transfers, and the ARMv4 ones an ARM7DI lacks), and the 30 loops with the most instructions, with
their code. `work/awprof/armloops.py` prints it with the loops disassembled. Flycast's interpreter charges 6 clocks an
instruction, so these are instruction counts, not the ARM7's real load. With that build, `AWPROF_ARM_TRACE=<n>,<count>`
writes `<prefix>.armtrace.bin` from the ARM's n-th instruction on: the sound RAM and every register, then each
instruction's state and every load and store (layout at the trace code in `src/awprof.cpp`). The ARM core's bench
(`sim/aica/tb_arm.cpp`) runs against it. A trace holds the game's sound RAM: never commit one.

`AWPROF_AICA_TRACE=<sample>,<count>` writes `<prefix>.aicatrace.bin` from that 44.1 kHz sample on (0 is the chip's
reset, every voice silent): the sound RAM and the registers, then every register write and every write into sound
RAM at the sample it happened in, and the voices' output for each sample (the direct mix and the DSP's 16 inputs).
The SH-4's writes into sound RAM are seen only with the SH-4 on the interpreter. The voice model's replay
(`sim/aica/vreplay.cpp`) runs against it.

`AWPROF_SH4_TRACE=<n>,<count>` writes `<prefix>.sh4trace.bin` from the SH-4's n-th instruction on (the interpreter's
count, as in the per-vblank CSV's `instr` column; `../work/sh4/instr_at.py` gives the count where a vblank starts):
the main RAM, the 2 MB of area 0 (the BIOS), every register and the cache and store-queue registers, the UTLB (its
64 entries as the arrays read, and Flycast's store-queue remap), then for each instruction the registers before it and
its loads and stores, the interrupts and exceptions taken, every DMA block written into RAM (cartridge, Maple, G2, PVR,
DMAC, store queues), for each store-queue transfer the address Flycast sent it to, and for each channel-2 DMA the
bytes it read out of RAM (so a core with caches can be checked to have written them back). The SH-4 core's trace bench
(`sim/sh4/tb_trace.cpp`) runs against it. A trace holds the game's RAM and BIOS: never commit one.

## Timing on the board (for the hybrid option)

This measures how fast the DE10-Nano's own Cortex-A9 emulates each game's SH-4, AICA and tile accelerator with
Flycast's recompiler and no rendering: the software half of a hybrid core (the Atomiswave core's `docs/architecture.md`, option 2).

The same core is used with the profiler off:
- `AWPROF_DYNAREC=1` leaves Flycast's recompiler on (the profiling runs force the interpreter);
- without `AWPROF_OUT` the profiler records nothing, and only counts vblanks for the input script;
- `AWRUN_TIMES=<file>` makes `awrun` write the wall-clock time of every vblank to `<file>` and one line of totals to
  `<file>.summary`.

Build the package in WSL (needs Arm's GNU toolchain 10.3-2021.07 `arm-none-linux-gnueabihf` under `~/tools/armgcc`):

```
bash board/build_arm.sh /mnt/c/repos/atomiswave-mister/work/awtime
```

The package holds `awrun`, `flycast_libretro.so`, `run_board.sh` and `lib/`, the toolchain's C library: the core
needs glibc 2.33, so it runs with its own loader and libraries instead of the board's. Put the MAME sets and
`awbios.zip` in `roms/`.

On the board:
1. Copy the package folder to the SD card, for example as `/media/fat/awtime`.
2. Log in over SSH (or press F9 in the MiSTer menu for the console) and run:
   ```
   cd /media/fat/awtime
   ./run_board.sh
   ```
   Arguments: `./run_board.sh [vblanks] [attract_vblanks] [game ...]`, default 4200 and 1200, all sets in `roms/`.
   Each game runs once per emulated SH-4 clock in `CLOCKS` (default `"200 100"`, set through `AWPROF_SH4_CLOCK`).
   Leave the MiSTer menu running; a real hybrid would share the board with it too.
3. Copy the `results` folder back and run `python3 boardtimes.py <results> --renders clock_renders.json`.
   Each line of `results/summary.txt` reads:

| Field | Meaning |
|---|---|
| `speed_all_pct` | emulation speed over the run after the first 600 vblanks; 100 = full speed |
| `speed_attract_pct`, `speed_play_pct` | the same before and after the input script starts |
| `worst_second_pct` | the slowest 60 consecutive vblanks |
| `ms_p50`, `ms_p99` | time per vblank; 16.7 ms is full speed |
| `slow_vblanks_pct` | share of vblanks that took longer than 16.7 ms |

**Why two clocks.** Flycast executes the game's idle wait loops like any other code, and they are most of what it
executes: 84–89% of KOF XI's instructions. At half the SH-4 clock the game does the same work per frame and half
the waiting, so `work = 2 × T(100) − T(200)` per vblank is what an emulator that skips idle loops would spend.
`boardtimes.py` computes it over 60-vblank windows. It only holds while the game keeps its frame rate at the lower
clock; `clock_renders.json` (renders per game at each clock, counted on the PC, in `work/awprof/`) checks that: all
games keep 94% or more of their frames at 100 MHz except KOF NeoWave (78%) and Samurai Shodown VI (83%).

A game is a hybrid candidate if its work load in the worst second stays well under 100%, since the board would
also have to feed the FPGA renderer. A full run of 28 games at two clocks takes about two to three hours.

First board result (2026-11-22): KOF XI at 200 MHz runs at 52% of full speed (worst second 41%).

On the PC (x86-64, same build with the recompiler) KOF XI runs at 400% and with the interpreter at 51%.

Four things the board run needs, found when the first two packages failed there:
- **`-marm`.** Arm's toolchain compiles to Thumb by default, and Flycast's ARM32 recompilers call C functions with
  an ARM-state `bl`; vixl then stops with "Ill-formed 'bl' instruction".
- **No VFPv4.** The recompiler emits `vfma` for the SH-4's FMAC. The Cortex-A9 has VFPv3 only, so `apply_patches.py`
  replaces it with `vmla` in this build (unfused: it rounds twice, which does not matter for timing).
- **No floating point in `awrun`'s run loop.** The recompiler does not preserve the callee-saved VFP registers
  (d8-d15) across `retro_run`, so the frontend keeps time in integer microseconds.

- **The cartridge out of RAM.** Flycast holds the whole cartridge in memory: 320 MB for KOF XI, NGBC and Samurai
  Shodown VI, about 130 MB for most others, on top of about 80 MB for the emulator. The board's Linux has about
  500 MB, and the kernel killed KOF XI after 2,400 vblanks (exit 137). With `AWPROF_ROM_FILE=<path>` the core maps
  the cartridge from that file instead, so its pages can be dropped; `awrun` calls `sync()` after loading so the
  write-back is over before timing starts. `run_board.sh` sets it to `romcache.bin` in the package folder and
  removes the file after each game, so the SD card needs 320 MB free.

The core writes fatal errors to stdout and then aborts; `awrun` runs unbuffered so they reach the log.

The package can be tested without a board under `qemu-arm-static -cpu cortex-a9` (Ubuntu's `qemu-user-static`):
all 28 sets run 2400 vblanks there. Speeds measured under qemu mean nothing.

## AICA sampling

A hook in `AICA_Sample()` (`sgc_if.cpp`) runs at every 44.1 kHz output sample and reports, for the channels that
are playing: the count, the sample format, low-pass filter and LFO use, the DSP send, and the pitch step. It also
reports the DSP program in MPRO (non-zero steps, steps that read or write the delay memory) and whether the ARM7 is
out of reset. The profiler sums these per vblank in the `au_` columns; columns ending in `_max` and the `au_dsp_`
columns hold the largest value of the vblank. Pitch-step columns are 22.10 fixed point (1024 = one wave sample per
output sample). The sum of the ADPCM channels' pitch steps is the number of ADPCM nibbles to decode per output sample.

## PowerVR2 tile model

For a modelled render the profiler rasterises the captured polygon lists into 32×32 tiles:

- **Opaque pass.** Depth test per pixel (1/w, the polygon's depth mode). The winner of each pixel
  is shaded once.
- **Translucent pass.** Auto-sorted polygons are tested against the opaque depth. The model counts
  the visible fragments per pixel; a tile needs as many peel passes as its deepest pixel, and the
  translucent list of the tile is charged again on every pass.
- **Texel reads.** Each shaded textured pixel produces the VRAM addresses the TSP would read:
  twiddled, non-twiddled and stride layouts, the mip level from the per-pixel gradients and the
  mip bias, 1 texel for point sampling and 4 for bilinear. VQ textures read the index byte and
  the 8-byte codebook entry. Palette lookups are not VRAM reads.
- **Caches.** The address stream runs through five caches of 32-byte lines: 64, 256, 1024 and
  4096 lines direct-mapped, and 4096 lines 4-way LRU. Misses × 32 bytes is the VRAM traffic.

CSV columns start with `tm_`; `summarize.py` turns them into ISP and TSP clocks with the constants
at its top (`ISP_SETUP`, `PVR_CLOCK`, `TEX_LINE`). Histograms `tm.tile_passes`, `tm.pixel_layers`
and `tm.miplevel` go to the per-game summary.

Not modelled: modifier volumes, the punch-through list, tile clipping, culling, trilinear
filtering, render-to-texture passes. The clock costs are assumptions, not chip measurements.

## Limits

- **Timing source.** Flycast's SH-4 timing model is the reference. It is dual-issue (paired
  instructions cost no extra cycle) and has no cache-miss stalls, so tight idle loops can run
  ~6.7M instructions per 60 Hz vblank. A game that is CPU bound on real hardware could show
  different frame pacing. Busy instruction counts do not depend on this; the idle share does.
- **Cycle estimate.** `summarize.py` measures per *game frame*: the vblanks from one render
  to the next, so a 30 fps game gets a two-vblank budget. More than 4 vblanks without a
  render counts as loading and is reported separately. The estimate is the sum of SH-4
  issue cycles (a single-issue core with no dependency stalls), plus 20 cycles per cache-line
  miss outside idle loops. It is a lower bound for a real soft core.
- **Region mapping.** Physical addresses assume the MMU is off. The `mmu_at` column shows
  whether any game enables address translation.
- **Coverage.** The input script reaches gameplay in most fighters. It does not reach later
  stages or 2-player play, and it does not play rhythm, fishing or medal games
  meaningfully. Peak scenes can be heavier than what was captured.
- **AICA.** The ARM7's instruction load is not measured. Flycast runs it for a fixed number of cycles per sample.
