# A lean 2D renderer for 480i: experiment

Written 2026-11-22. The full PowerVR2 does not fit the DE10-Nano beside a CPU and a sound chip
(`architecture.md`: the one working implementation is 36k ALMs, and a 480i core has room for about 15k). This
experiment asks a narrower question: how small is a renderer that draws only what the flat 2D games draw, one field
at a time?

**Result so far: the renderer exists as RTL, a list builder (2,167 ALMs) and a drawing core (3,220 ALMs), both
closing at 81 MHz. One after the other they draw real frames of all ten games in simulation from the polygon stream
the game sent, each within a field's time, at 480i or 240p, with bilinear filtering where the game asks for it.**
Against MAME's PowerVR2 renderer on the same frames, 99.98% of the pixels match within a pixel and a small colour
tolerance, and the clusters that do not are MAME's errors, not this design's. With the slowest memory tried, the
heaviest captured frame takes 94% of a field to draw. A first build for the board plays captured frames through the
renderer (in the Atomiswave core's repository); it has not been tried on the board yet. The CPU, the sound chip and the rest of the core are
still estimates.

## Why a 2D renderer is enough for some games

The profiler now classifies every polygon strip by shape (`tools/awprof/src/awprof.cpp`, the `*.shape` histograms;
all 28 games, 4,200 vblanks each with the recompiler, data in `work/awprof/shape-run/`). Share of the drawn area:

| Game | Plain sprites | Sprites with colour gradients | Other shapes at one depth | True 3D | CPU verdict at 100 MHz |
|---|---|---|---|---|---|
| Salaryman Kintaro | 100.0% | | | | fits |
| KOF NeoWave | 99.7% | | 0.3% | | brief slowdowns |
| Metal Slug 6 | 99.5% | 0.5% | | | fits |
| Victory Furlong | 98.5% | 1.5% | | | fits (weak coverage) |
| Animal Basket | 98.4% | | 1.6% | | fits |
| Guilty Gear Isuka | 97.4% | | 2.6% | | brief slowdowns |
| Guilty Gear X ver. 1.5 | 97.2% | 0.5% | 2.2% | 0.1% | needs about 150 MHz |
| Fist of the North Star | 94.1% | | 3.8% | 2.0% | needs more than 150 MHz |
| WaiWai Drive | 89.5% | | 10.5% | | fits |
| Sushi Bar | 86.9% | | 13.1% | | fits |
| Samurai Shodown VI | 84.6% | | 12.9% | 2.5% | fits (tight) |
| KOF XI | 80.9% | 16.4% | 2.7% | | fits (tight) |

- A **plain sprite** is a screen-aligned rectangle at one depth, with one colour and the texture's axes along the
  screen's. The first three columns together are everything that has one depth per polygon: no perspective is needed
  and sorting per polygon is exact.
- The other 16 games draw 23% to 80% of their area as true 3D and are out of scope.
- So ten games are both flat and within reach of a 100 MHz CPU: the eight that fit and the two with brief slowdowns.

The same games are uniform in what they ask of the chip (`work/awprof`, existing profile):

- **Shading:** "modulate alpha" on every textured polygon.
- **Blending:** source alpha with inverse source alpha on nearly all translucent polygons; additive in the Guilty
  Gear games; opaque polygons write directly.
- **Depth test:** greater-or-equal everywhere; no punch-through lists.
- **Texture formats:** ARGB1555, RGB565, ARGB4444, 4- and 8-bit palettes, VQ; almost all twiddled.
- **Scale:** 80–100% of the sprite area is drawn at exactly one texel per pixel, so point sampling loses little even
  where the games ask for bilinear filtering.

## What was built

### The tile core

`rtl/aw2d_core.sv` and `rtl/aw2d_tex.sv`. For each 32×32 tile it reads the tile's list, sorts the translucent
entries far to near, and draws each primitive a pixel a clock into a tile buffer in block RAM, then sends the tile
out while the next one is drawn. With `LINE_STEP = 2` it draws only the current field's 16 lines of a tile.

- **Primitives:** screen-aligned rectangles and triangles with one depth, affine texture coordinates, and optional
  colour gradients. They arrive prepared by the list builder: bounding box, first values, steps per pixel and per
  line.
- **Texture unit:** the formats above, clamp, repeat and flip, twiddled or scan order, point sampled or bilinear
  filtered, through a direct-mapped cache of 1,024 lines of 32 bytes. A queue of 64 pixels sits between the walker
  and the cache: the walker asks for a pixel's lines as soon as it knows the addresses and keeps going, several
  lines can be on their way at once, and the pixel waits in the queue until its lines are there.
- **Bilinear filtering:** the four texels around the sample point, weighed by the fractions of u and v (8 bits
  each), one pixel a clock. Across v it is the two rows' products summed, `h0 * (256 - fv) + h1 * fv`, not
  `h0 * 256 + (h1 - h0) * fv`: the same value to the bit, with no subtraction in front of the multiplier, so one DSP
  block takes it straight from the registers (build `am` placed the other form with one multiplier feeding the next and
  missed the system clock by 2.4 ns). The cache is four lanes of 16 bits; in a twiddled texture the four texels always lie in
  different lanes, or share a lane's word. A texture in scan order costs a clock more where two texels need one lane
  at two words. The back of the unit keeps each texel as soon as its line is there, so two texels whose lines share
  a cache place do not wait for each other. A point-sampled pixel, or one whose fraction is zero, fetches one texel.
- **Codebooks:** a VQ texture's codebook is kept whole, the last sixteen used, in a memory of their own. A field of
  these games uses up to 50 VQ textures; keeping sixteen means at most about 80 loads a field.
- **Records:** primitives are set up ahead of the walker. Records are fetched into four buffers, a request going out
  as soon as the last one is taken (the board's DDR3 arbiter keeps up to 8 reads on their way), and the next
  primitive is unpacked two words a clock into a second set of the walker's registers while the current one is
  walked. A primitive whose settings for the stages after the walker are the current one's (texture, blend and depth
  modes: most triangles of a model) takes over in the clock the walker leaves the last one; its depth exponent and
  perspective shifts travel with each pixel. Any other waits until the last one's pixels are through. A pixel about
  to read its place in the tile buffer while a pixel just ahead of it still owes a write there holds the stages before
  the read for a clock or two. The texture unit is told early which codebook comes next.
- **Pixel path:** shading (decal, modulate, modulate alpha), offset colour, the eight depth tests, the eight blend
  factors on both sides.
- **Not in it:** mip levels (a mipmapped texture is drawn from its largest level only), fog, bump textures, YUV textures with VQ (YUV422 without: 2026-12-06, below), modifier
  volumes, render to texture.

### The list builder

`rtl/aw2d_lb.sv`. It reads the polygon stream the game sends to the tile accelerator, 32 bits at a time, and writes
what the tile core reads: a record per primitive, an entry per primitive and tile, a header per tile.

- **Reads:** polygons with packed or intensity colours, with or without a texture, with float or 16-bit texture
  coordinates; sprites. That is every format the nine games sent (table below). Modifier volumes are skipped.
  Polygons with float colours, an offset intensity or two volumes are read past and not drawn.
- **Makes:** a strip of exactly four vertices that is a screen-aligned rectangle, and whose fourth vertex continues
  the texture coordinates and colours of the first three, becomes one rectangle. Every other strip becomes
  triangles. A sprite becomes one rectangle if it is screen-aligned, else two triangles. A primitive takes the
  depth of its first vertex.
- **Arithmetic:** all fixed point. Positions in 1/256 pixel, texture coordinates in 1/4096 texel, the record's
  steps and first values with 16 fraction bits. One multiplier and one divider do a primitive's sums in turn: per
  attribute four products and two 25-clock divisions for the steps, two more products for the first value.
- **Lists:** every tile has a block of 1024 entries in the list memory (128 at first). Opaque entries fill it
  upwards and translucent ones downwards, so both can grow as the polygons arrive; the counts sit in a small memory
  and become the headers at the picture's end. A tile holds at most 1023 entries; the longest list in the 2D games'
  captured frames is 113 (Maximum Speed), in the 3D ones 771 (Demolish Fist).
- **Culling** by orientation (the ISP word's cull modes 2 and 3, a strip's odd triangles the other way round) since
  2026-12-02, for MvC2 (`naomi.md`, "MvC2's intro and culling"); its "small" test is not done.
- **The punch-through list's alpha test** since 2026-12-20 (`aw2d_core.sv`, the record's bit 61): a pixel of less
  alpha than PT_ALPHA_REF is not drawn; the list's depth test is greater-or-equal and its depth always written, as
  Flycast has them. Before, the list was drawn as opaque. No Atomiswave game sends it; Giga Wing 2's round bullets are
  in it and came out as squares. In 240p half the threshold (a pixel averages two texel rows, a clear texel taking its
  partner's colour).
- **Not in it:** user clipping (the nine games ask for none, see below), the background plane (the bench gives the
  core its colour). A triangle with a corner beyond 1,024 pixels from the origin is left out, because its edge
  values would not fit the core's 32 bits; no captured frame has one.

`sim/aw2d/lbmodel.h` is the list builder in software, bit for bit. It was written first and tried on the frames,
then the RTL was written to match it.

## Measurements

### What the games send

The profiler's frame dumps now also hold the polygon stream as the game sent it (`AWPROF_DUMP_AT`,
`work/aw2d/tascan.py`). Six frames a game:

| Game | Stream a frame | Vertex formats | Polygons asking for bilinear filtering | Farthest coordinate |
|---|---|---|---|---|
| Samurai Shodown VI | 99 KB | packed colour, with and without texture | 42% | 3,112 |
| Sushi Bar | 29 KB | intensity with texture; packed without | none | 904 |
| Guilty Gear Isuka | 24 KB | packed colour, with and without texture | none | 1,267 |
| KOF XI | 20 KB | packed colour, with and without texture | 22% | 1,088 |
| Metal Slug 6 | 19 KB | packed colour, with and without texture | none | 767 |
| KOF NeoWave | 17 KB | intensity and packed with texture; packed without; sprites | none | 1,536 |
| Salaryman Kintaro | 7 KB | packed colour with texture | all | 640 |
| WaiWai Drive | 6 KB | intensity with texture | 46% | 1,476 |
| Victory Furlong | 6 KB | packed colour, with and without texture | all | 658 |

- **Lists:** every vertex is in the opaque or the translucent list. Some games open the punch-through and
  modifier volume lists and send nothing in them.
- **Strips:** 98% have four vertices; KOF XI and Samurai Shodown VI also send strips of eight and more.
- **Culling and clipping:** no polygon asks for culling by orientation or for user clipping.
- **Coordinates:** more than half of Samurai Shodown VI's vertices fall between sixteenths of a pixel (it scales
  its sprites); the other games mostly use whole pixels.

### The tile core alone

**Random scenes** (`sim/aw2d/run.sh`, Verilator): 300 to 2,500 rectangles and triangles over twelve textures in
every format, both fields, with and without pauses in the memories, with large textures and steep texture steps
(`-alias`), and with forty textures of which most are VQ (`-books`). 40 scenes, 12.3 million pixels compared with
the model in `sim/aw2d/tb_core.cpp`: 0 differ. The model is this design's own arithmetic, so the bench shows the
logic does what was intended, not that the picture is a PowerVR2's.

**Real frames, lists made in software** (`sim/aw2d/frames.sh`). The bench turns the emulator's parsed polygon lists
into the core's records with floating-point code. This was the first way the frames were drawn, before the list
builder existed.

- **Frames:** two captures of six frames each from KOF XI, KOF NeoWave, Metal Slug 6, Samurai Shodown VI, Guilty
  Gear Isuka, Sushi Bar, WaiWai Drive, Salaryman Kintaro and Victory Furlong: titles, menus and play. The second
  capture holds the polygon streams too; its frames are not the first one's, because two runs of the emulator do
  not match to the vblank. Animal Basket is missing, because it does not run under the profiler's recompiler.
- **RTL against the model:** 0 pixels differ in all 108 frames.
- **Coverage:** no frame holds a texture format the core lacks. Two triangles in one frame of the first capture
  are not at one depth.
- **Pictures:** in `work/aw2d/regress_lb/`. Characters, backgrounds, HUDs, translucent overlays and hit effects are
  all where they belong, by eye. One Samurai Shodown VI menu frame shows a blue frame that may or may not be the
  game's own highlight.

### The list builder

**RTL against its model** (`sim/aw2d/run_lb.sh`), every word written to the list memory:

- **Random streams:** 54 streams, 3.9 million words in, 99,000 primitives. They hold every format including the
  ones not drawn, sprites both ways, strips of one to nine vertices, strips never ended, coordinates far off
  screen, infinities and not-a-numbers, tiles filled to the limit, and pauses on both sides. 3.7 million words of
  list memory compared: 0 differ.
- **Game streams:** the 54 frames of the second capture: 0 words differ. They make 7,511 rectangles and 749
  triangles. 1,107 primitives are left out: 903 cover no pixel centre on screen and 204 have no area. None is out
  of range, none uses a format the builder does not read.

**Both blocks, one after the other** (`sim/aw2d/chain.sh`). The list builder's RTL turns each frame's stream into a
list memory, and the tile core's RTL draws the picture from it.

- All 54 frames: the core's picture equals its model's, 0 pixels differ.
- The two blocks have not been in one simulation together. The list memory goes from one bench to the other as
  a file.

**Against the floating-point path.** The same 54 frames drawn both ways, pixels that differ:

| Game | Pixels that differ | Worst frame |
|---|---|---|
| Metal Slug 6, Salaryman Kintaro, Victory Furlong | none | none |
| KOF XI | 0.004% | 0.014% |
| Samurai Shodown VI | 0.005% | 0.017% |
| Guilty Gear Isuka | 0.039% | 0.081% |
| WaiWai Drive | 0.045% | 0.206% |
| Sushi Bar | 0.049% | 0.118% |
| KOF NeoWave | 0.089% | 0.177% |

- The pixels that differ are single ones: along the edges of rotated sprites, at texel borders of scaled
  sprites where a pixel centre falls exactly between two texels, and steps of one in Sushi Bar's colour gradients.
  No sprite is missing or misplaced.
- Position precision mattered here. With positions in 1/16 pixel Samurai Shodown VI differed in 0.43% of its
  pixels; 1/256 pixel brought that to 0.005%.

### Against MAME

`tools/mameref/` draws a frame dump with MAME's own PowerVR2 renderer. Its `build.sh` cuts the renderer out of MAME's
`src/mame/sega/powervr2.cpp` (BSD-3-Clause; not in this repository, fetched into `ref/mame-pvr2`) at build time:
the stream parser, the texture readers and the rasteriser run as MAME wrote them, fed the dump's polygon stream,
video memory, palette and registers. `compare.sh` draws all 54 frames four ways and compares them with this
design's pictures (the list builder and tile core RTL; the stream path above).

MAME does two things differently by choice, so they were tried both ways:

- **Order of translucent polygons.** All nine games ask the chip to sort translucent polygons (the profile's
  `autosort_passes` equals every pass). MAME draws them in the order they were sent. Victory Furlong's title, for
  one, loses a button's face that way. Given its strips sorted far to near, MAME agrees with this design there.
- **Bilinear filtering.** MAME has it behind a debug switch, off by default; the harness can turn it on.

Pixels that differ by more than 16 in a channel, this design against MAME in each variant:

| Game | Bilinear, order as sent | One texel, order as sent (MAME's default) | Bilinear, sorted | One texel, sorted |
|---|---|---|---|---|
| Salaryman Kintaro | 1.83% | 0.000% | 1.83% | 0.000% |
| KOF XI | 2.61% | 0.633% | 1.98% | 0.003% |
| WaiWai Drive | 4.38% | 1.431% | 3.21% | 0.028% |
| KOF NeoWave | 0.12% | 0.121% | 0.05% | 0.050% |
| Metal Slug 6 | 0.18% | 0.180% | 0.10% | 0.100% |
| Guilty Gear Isuka | 0.22% | 0.216% | 0.18% | 0.177% |
| Sushi Bar | 0.36% | 0.363% | 0.32% | 0.320% |
| Samurai Shodown VI | 6.42% | 1.106% | 6.29% | 0.970% |
| Victory Furlong | 7.17% | 3.410% | 5.00% | 1.248% |

**Against the variant that does what this design does** (one texel, sorted), a pixel counts as matched if the
other picture has, at the same place or one pixel away, a colour within 40 in every channel (`nearmatch.py`).
3,666 of the 16.6 million pixels have no match, 0.02%. They are of three kinds:

- **MAME's colour gradients on triangles with a level edge.** In `render_tri_sorted`, when the top two vertices
  share a line, the colour's change down the triangle is set to zero (the steps for the long edge test `dy01`
  instead of `dy02`). The triangle keeps its top colour all the way down. Guilty Gear Isuka's life bars (2,210
  pixels) and a Metal Slug 6 HUD panel (943) are such triangles; this design draws the gradient. MAME 0.289 has
  the same code.
- **Texel ties in scaled textures.** Samurai Shodown VI's map screen stretches a 1,024-texel texture over 640
  pixels, so some pixel centres fall exactly on a texel border. MAME divides by a depth of about 10⁻⁵ per pixel
  and lands on the texel before; this design's fixed point lands on the border's texel. 386 pixels, scattered.
- **A few dozen others** in KOF NeoWave, WaiWai Drive and Sushi Bar, at sprite edges.

**Small differences everywhere.** 38–100% of each game's pixels differ by a few steps. MAME multiplies colours as
x × y / 256 and turns its float colours into bytes by × 256, so white times a texel loses one step and every blend
another; this design uses x × y / 255, which keeps white times a texel exact. Which of the two the chip does is not
known from either; only a real board can say.

**What bilinear filtering changes**, in MAME's own pictures (sorted, bilinear against one texel), pixels that
differ by more than 16: Samurai Shodown VI 6.1% (worst frame much more: it scales its map and portraits), Victory
Furlong 3.7%, WaiWai Drive 3.2%, KOF XI 2.0%, Salaryman Kintaro 1.8%; the other four games none. The harness's
bilinear arithmetic is a stand-in for MAME's `rgbaint_t`, written for it, so these figures are approximate.

### Speed

**Tile core.** Clocks for one field, heaviest frame of each game in the first capture, by the memories' delay to
their first word, with bilinear filtering where the game asks for it. A field lasts 1,350k clocks at 81 MHz.

| Frame | Pixels walked | 4 clocks | 8 clocks | 24 clocks | 24, point sampled | 24, second design | 24, first design |
|---|---|---|---|---|---|---|---|
| Samurai Shodown VI, fight | 969k | 1,188k | 1,198k | 1,271k | 1,257k | 1,381k | 2,532k |
| KOF NeoWave, character select | 954k | 1,056k | 1,062k | 1,102k | 1,096k | 1,332k | 1,600k |
| Sushi Bar | 851k | 912k | 915k | 934k | 931k | 962k | 1,031k |
| Metal Slug 6 | 583k | 655k | 659k | 694k | 689k | 787k | 976k |
| KOF XI, play | 546k | 642k | 642k | 670k | 665k | 686k | 2,127k |
| Victory Furlong | 568k | 632k | 634k | 660k | 656k | 763k | 1,258k |
| Guilty Gear Isuka | 484k | 574k | 578k | 611k | 607k | 716k | 960k |
| Salaryman Kintaro | 476k | 532k | 534k | 555k | 550k | 561k | 1,178k |
| WaiWai Drive | 435k | 505k | 507k | 532k | 526k | 536k | 1,420k |
| Animal Basket (second capture) | | | | 337k | | | |

The three designs, in order:

1. **Every cache miss stopped the pipeline.** KOF XI spent three quarters of a field waiting.
2. **A queue of pixels between the walker and the cache**, with overlapping requests. That left two costs visible in
   the bench's count of clocks per state (`-dump` without `-quiet`): the pipeline still waited for every codebook
   line of a VQ texture (217k clocks a field in the KOF NeoWave frame), and every primitive paid the memory's
   delay for its record (175k in Samurai Shodown VI, which has 5,058 primitive-tile pairs).
3. **Whole codebooks in their own memory, and the next record fetched early.** The codebook wait in the KOF NeoWave
   frame fell to 2k clocks a field, with 69 codebooks loaded.

**Primitives set up ahead (2026-12-04).** Dolphin Blue's 3D stages draw about 21,800 small primitive pieces a
field, and each paid about 44 clocks before its first pixel: its record fetched only after the last one was
unpacked, unpacked a word a clock, and a wait until the last primitive's pixels were through. That was 42% of the
time. With the set-up ahead (the records bullet above), its first stage's 59 captured frames (memory delay 24) take
1,220k clocks a field on average instead of 1,912k (median 1,278k from 2,065k, worst 2,194k from 3,163k), 21 of them
over a field's 1,350k instead of 48; walking is now 85% of their time. The 2D games' heaviest frames gain up to 8%
(Samurai Shodown VI, 1,030k from 1,118k at delay 24), the others less than 1%. The bench's list memory takes
requests while earlier ones' words are still coming, as the board's arbiter does. The tile core alone: 5,126 ALMs
(204 more), 81 MHz with 1.08 ns to spare at the slow corners.

What is left is mostly the design's floor: one clock for every pixel of every primitive, also the pixels hidden
behind something opaque. Samurai Shodown VI and KOF NeoWave walk six screens' worth in a field, about 80% of their
time now. The rest is the end of each primitive, where the core waits for the queue to empty before the next
primitive's settings replace the current ones (143k clocks a field in Samurai Shodown VI).

A late line once went wrong here: a real frame, not a random scene, found that a line arriving after its place in
the cache had been promised to another could be read half overwritten. The fix is in the texture unit's comments;
the bench's `-alias` scenes now provoke it.

**List builder.** The longest stream captured (Samurai Shodown VI, 914 primitives, 156 KB) takes 183k clocks with a
list memory that never makes it wait: 14% of a field, about 200 clocks a primitive. It works while the game sends
the stream, so its time is not taken from the tile core's field.

### Size and clock

`sim/aw2d/ooc/`, Quartus 17.0.2 Lite, 5CSEBA6U23I7, default settings, each block alone in the device. The clock is
the slower of the two slow corners (−40 °C here); the constraint is 81 MHz.

| | Tile core | List builder |
|---|---|---|
| ALMs | 3,220 (texture unit 1,844 of them) | 2,167 |
| Block memory | 824 kbit: texture cache and codebooks 262 kbit each | 7 kbit |
| DSP blocks | 26 | 4 |
| Fmax | 84.9 MHz | 84.1 MHz |

- The tile core was 1,656 ALMs before the pixel queue, 1,747 before the codebook memory and 2,145 before bilinear
  filtering. Filtering doubled the texture unit: four tag copies front and back, four lanes, four palette copies,
  the filter's twelve products. Its first compile missed the clock (71 MHz): the walker's coordinates ran through
  the increment, the wrap, the twiddle and the address sum into the cache tags in one clock. A register stage after
  the wrap fixed it.
- The list builder grew from 2,074 to 2,167 ALMs with 240p, and its Fmax fell from 90.7 to 84.1 MHz.
- An earlier version of this page gave the tile core's Fmax at the warm corner only (87.8 MHz); the cold corner
  was 85.8 MHz then.
- The list builder's first compile missed the clock on one path, the rectangle test, which is now spread over five
  clocks.

## Bilinear filtering, 240p and the board build

### Bilinear filtering

Five of the ten games ask for it: Salaryman Kintaro and Victory Furlong on every textured polygon, WaiWai Drive,
Samurai Shodown VI and KOF XI on part of them. The tile core now does it at a pixel a clock (above). Checks, all on the
final sources (`sim/aw2d/regress.sh`):

- **Random scenes:** 40 scenes, 12.3 million pixels, half the textured primitives filtered: 0 pixels differ from the
  model. The model filters as `h = c(u0) · (256 − fu) + c(u1) · fu` per row, then across rows, rounded once.
- **Game frames:** all 108, through both RTL blocks: 0 pixels differ from the model.
- **A livelock the random scenes found.** In the first version, a pixel waited until all four of its lines were in
  the cache at once. Two lines that share a cache place, at a texture's wrap or with sizes that line up, then pushed
  each other out for ever: 14 million line fetches in one field. The back of the texture unit now keeps each texel as
  soon as its line is there. The same scene then fetched 7,492 lines.
- **Cost in time:** about 1% of a field in the heaviest frames (the table above).

**Against MAME with filtering** (`tools/mameref/compare.sh`, MAME's pictures with bilinear filtering where the game
asks and the translucent strips sorted). Pixels that differ by more than 16, before and after:

| Game | Ours point sampled | Ours filtered |
|---|---|---|
| Samurai Shodown VI | 6.29% | 0.07% |
| WaiWai Drive | 3.21% | 0.84% |
| KOF XI | 1.98% | 0.39% |
| Salaryman Kintaro | 1.83% | 1.14% |
| Victory Furlong | 5.00% | 5.00% |

- **Victory Furlong does not change, and its differences are MAME's.** Its sprites are drawn a texel a pixel with
  every sample point on a texel's centre. There the filter's fraction is zero and the texel comes out unchanged, as
  ours does. MAME's floating-point coordinates land a hair off the centres, and its filter mixes in some of the next
  texel. At sprite edges that next texel is the transparent key colour, and MAME's picture shows red and magenta
  fringes.
- **Salaryman Kintaro and WaiWai Drive** keep about 1% of pixels with no match within a pixel. They were not traced
  one by one. The filter's rounding differs from MAME's: MAME's own filter could not be compiled here, so the
  harness has a stand-in for it.
- The other four games ask for no filtering and do not change.

### 240p

Marty_MiSTer, an FM Towns Marty core, offers 240p next to its console's 480i. Here 240p costs no drawing time, because
the renderer already draws one field's lines: in 240p it draws the even lines every frame, and the scan-out runs
progressive. These games draw their art at 480 lines, though, so drawing every other line breaks thin horizontal
strokes. The ideal 240p picture averages each pair of lines. Drawing both lines would double the work, so the list
builder (`p240`) instead samples each line pair at its middle, and the tile core filters every texture vertically
there. A sprite drawn a texel a pixel then shows the exact average of its two lines. In translucent primitives a
texel with alpha 0 takes its partner's colour first (record bit 55), so an edge becomes half sprite, half background,
as the average would, not tinted by the colour the game keyed out.

Pixels that differ by more than 16 from the ideal (the 480i picture averaged in pairs), six frames a game:

| Game | Even lines only | 240p as built |
|---|---|---|
| Salaryman Kintaro | 35.1% | 0.5% |
| Guilty Gear Isuka | 23.0% | 0.6% |
| Samurai Shodown VI | 19.1% | 9.7% |
| Sushi Bar | 18.1% | 1.2% |
| WaiWai Drive | 13.3% | 1.2% |
| KOF NeoWave | 12.9% | 4.1% |
| KOF XI | 10.3% | 1.6% |
| Victory Furlong | 6.5% | 0.1% |
| Metal Slug 6 | 2.3% | 0.2% |

- **What is left:** Samurai Shodown VI scales its map screen by 1.6 texels a pixel; there a sample between two lines
  is not their average. KOF NeoWave's thin railings are geometry, not texture, and break up as with even lines.
- **Checks:** the list builder's RTL equals its model in 240p on every random and game stream, and the tile core's
  RTL equals its model on every frame.
- **Cost:** 240p takes the same time as 480i.

### The board build

In the Atomiswave core's repository, not this one: `Atomiswave.sv` with `rtl/aw2d_sys.sv` around the two blocks, a frame player. It loads a frame image
(polygon stream, palette, video memory) into DDR3, builds the lists, and draws a field at every vertical blank into a
frame buffer in DDR3. A scan-out shows the frame buffer at 480i or 240p, NTSC line timing, 13.5 MHz pixels. The
framework (`sys/`), the PLL, the DDR3 arbiter and the diagnostic overlay come from the owner's Gaelco 3D core.

- **Simulation** (the Atomiswave repository's `sim/aw2d/tb_sys.cpp`, a DDR3 model with random busy clocks and a 20–40 clock read delay): the
  video output equals the tile core bench's picture exactly, on five frames in both modes, with the image fast
  loaded or streamed in. A scan-out bug was found this way and fixed: a field's first three lines were fetched with
  the previous field's row parity. Then all 58 captured frames, in both modes, six fields each, with the DDR3 model
  busy 15% of the time and 30 clocks late (`../work/aw2d/sys_all.sh`): 116 runs, every one exact, no late field.
- **Quartus:** 13,703 ALMs (33%), 208 M10K, 53 DSP blocks. The 81 MHz clock meets setup with 0.40 ns to spare and
  hold with 0.25 ns.

| Block, in the board build | ALMs |
|---|---|
| Tile core | 3,456 |
| List builder | 2,321 |
| DDR3 arbiter, frame-buffer writer, scan-out | 427 |
| The player's controller | 372 |
| Framework without the scaler | about 4,250 |
| HDMI scaler | 1,879 |

## What a 2D core would add up to

For a CRT-only build of the ten games, with the measured parts in place:

| Block | ALMs | Basis |
|---|---|---|
| Framework without the scaler | 4,250 | measured in the board build |
| SH-4 integer core | 7,500 | HS3's measured blocks plus store queues |
| FPU arithmetic | 1,214 | measured alone (`rtl/sh4_fpu.sv`, `sh4.md`) |
| FPU registers and moves | 800 | estimate |
| AICA's ARM | 1,265 | measured alone (`rtl/aica_arm.sv`, `aica.md`) |
| AICA's voices, DSP, timers | 5,200 | estimate |
| Glue | 3,000 | estimate |
| 2D renderer: tile core | 3,460 | measured in the board build |
| 2D renderer: list builder | 2,320 | measured in the board build |
| 2D renderer: DDR3 arbiter, frame-buffer writer, scan-out | 430 | measured in the board build |
| 2D renderer: registers, the stream from the CPU, lists for two pictures | 1,000 | estimate |
| **Total** | **30,440** | **73% of 41,910** |
| with the HDMI scaler | 32,320 | 77% |

More than half of that total (57%) is still estimated, and the two largest estimated blocks (the SH-4 integer core and the
AICA's voices) are projects of their own.

## What is not shown yet

- **A real board.** The pictures agree with MAME's renderer, which is itself an emulation with known errors. The
  colour arithmetic in particular differs between the two by a step or two everywhere, and nothing here says which
  is the chip's.
- **The board.** The player build is ready but untried: whether the real DDR3 keeps up, and how 480i and 240p look
  on a CRT and over HDMI.
- **The parts between the renderer and the CPU.** The registers the game writes, the stream's path from the CPU, a
  list memory that holds two pictures (one being built, one being drawn), the background plane's colour read from
  video memory. 1,000 ALMs is an estimate.
- **More of each game.** Twelve frames a game from the first minute of play. Later stages may send a format the
  list builder does not read, or more than 127 primitives over one tile.
- **Exactness.** Colour rounding follows this design's model, not the chip. The flicker filter (the games' Y_COEFF
  0x8040) is done in the frame player's scan-out from the frame buffer's rows. In a running game, the
  rows above and below would come from the field before, a frame older than the board's.
- **Timing in a full device.** The clocks above were reached with the device 5% full.

## The 3D parts of the games around the CPU (2026-11-28)

The renderer is in the whole machine now (`holly_pvr.sv`), and some of the games it serves draw part of their
picture in 3D: The Rumble Fish's fights, Dolphin Blue's intro and stages, Demolish Fist throughout. Frames of them
from Flycast (`../work/awprof/shape-run/dump_run2.sh`, every 200 vblanks to 4,200; The Rumble Fish's fight from an
earlier capture) were drawn through the tile core's bench as the machine draws them (`-ta`: the lists from the game's
polygon stream through the list builder's model) and through `tools/r3d` (the study renderer: per-pixel depth,
perspective, the chip's translucency order), side by side (`../work/r3d/cmp3d.sh`, `why.sh`, `whyall.sh`). The bench now
says which textures and polygons it leaves out and why. What was wrong, in the order of what shows most:

1. **Mipmapped VQ textures**: The Rumble Fish's backgrounds (2,208 of 2,400 triangles), Demolish Fist's title tunnel
   and stages (up to 2,452). The largest level's codes follow the smaller levels' (6, 0x16, 0x56 ... bytes after the
   codebook), which the texture unit did not know, so it drew the smallest levels' codes as the picture: garbage.
   **Fixed**: the record carries a bit for it (bit 56 of its first word) and the texture unit adds the level's offset to
   a code's address; mipmapped textures are also taken as square (their height from the width's field), as MAME does.
2. **Intensity polygons with an offset colour**: Dolphin Blue's dolphin (about 100 polygons, 4,500 vertices a frame) was
   not drawn. **Fixed**: the list builder reads the face offset colour from the header's second half and gives the
   primitive the first vertex's offset intensity times it (the core has one offset colour a primitive: the dolphin's
   highlights are flat per triangle).
3. A triangle with a coordinate out of the core's range (more than 1,024 pixels from the screen's corner) or too large
   is left out: up to 2,042 a frame in Demolish Fist, 969 in Dolphin Blue (holes in grounds, water and models).
   Measured since (`far.sh`, and the list builder's model with `-far 1`, an experiment: a far triangle's longest edge
   halved until the pieces are within range, pieces off the screen left out): most of those vertices belong to
   triangles that miss the screen anyway. What would be drawn is 29 to 45 pieces a frame in Dolphin Blue (the faces
   of some buildings) and 5 in Demolish Fist, at most four halvings deep; on the board those are the black wedges
   in Demolish Fist's floors near the camera. By the farthest corner of the triangles that reach the screen: most
   within 2,048 pixels, many within 4,096, a few up to 32,768 and very rarely more. **Fixed up to 4,096 pixels** (the
   list builder's coordinates reach that far already, and its sums are wide enough): the limit was the tile core's
   32-bit edge values. An edge whose steps reach 2^19 is now scaled down by one or two bits until they do not, and
   every edge's value at the first pixel is clamped to +-2^30; with steps below 2^19 its sign over the screen stays
   right, so the clamp changes no pixel, and the scaling moves an edge a few thousandths of a pixel. The halving
   experiment is gone again. Corners beyond 4,096 pixels are still left out (a few a frame at most). **Since then up
   to 32,768** (2026-11-29): the list builder's coordinates have 24 bits, its products and sums 53, its divisions take
   numerators of 52 bits by denominators of 50, and an edge is scaled by up to 6 bits; the model (`lbmodel.h`) does
   the same in 128-bit arithmetic where it must. In-range triangles get the same numbers as before (every captured
   stream word for word). What it gains is small: most such corners belong to triangles off the screen anyway
   (Dolphin Blue's frame at 2,600 vblanks draws 23 more, Demolish Fist's at 2,400 four; Knights of Valour's at 2,100
   none). Its new long paths (the edges' scales, the bounding box, the depth plane's exponent) take a clock more
   each: alone it closes 81 MHz with 1.76 ns to spare, 3,690 ALMs.
4. A tile holds at most 127 entries; busy 3D tiles drop what comes last (up to 3,065 entries a frame), often the text
   and the meters drawn over the 3D, or the background drawn after the models (on the board: black squares around
   Dolphin Blue's ships in its intro, scenery showing through its black bars). **Fixed**: 511 entries a tile, in
   blocks of 512 (`tiles.sh` in `../work/r3d`: the busiest tiles of the 3D frames want up to 771 in Demolish Fist, 528
   in Dolphin Blue, 513 in Extreme Hunting 2). The tile core's entry memory was two M10K blocks already (128 x 61
   bits); it reads a tile's entries in bursts of up to 128. With 511 two tiles of Demolish Fist's intro still dropped
   the sky behind the helicopter's rotor (734 entries: a black box beside it), so it is **1023 entries a tile**, in
   blocks of 1024, and the entry memory seven M10K blocks. A list buffer stays 4 MB: the entries take 2.4 MB of it,
   the records the rest (about 9,000 primitives of 24 beats; Demolish Fist's busiest frame has 3,200), and a primitive
   whose record could pass the buffer's end is left out (before, it would have run into the next buffer).
5. One depth a triangle (its first vertex's) and texture coordinates without perspective: floors and large ground
   polygons warp, some overlaps are wrong (Demolish Fist: the trees' trunks cut off where they meet the ground, the
   water drawn over the grass in strips). **Depth fixed**: a polygon triangle whose corners' depths differ gets a
   depth plane, which the tile core interpolates like a colour and tests per pixel. Block floating point, as the 3D
   study chose (`other_games.md`): the list builder puts the three depths (1 / w, floats) on the scale of the largest
   exponent, as integers whose largest is that depth's 24-bit mantissa, and makes a plane through them with its
   attribute arithmetic (four more fraction bits); the record carries the exponent. Per pixel the core turns the
   plane's value back into float bits (its highest one bit, a shift; two stages beside the texel pipeline, which now
   carries the value) for the test and the tile buffer. Rectangles and sprites keep one depth (a sprite's fourth
   corner has none), and translucent entries are still sorted by their first vertex's depth. Demolish Fist's stage
   frames now match the study renderer's (`r3d`) where they did not. **Perspective fixed too**: a textured
   triangle with a depth plane gets planes of u / w and v / w instead of u and v: the list builder multiplies each
   corner's u and v by its depth on the depth plane's scale (three products each through its one multiplier) and
   shifts them down so that the largest stays below 2^24 (by the bit lengths of the two factors, so the products
   need not be kept), shifts that the record carries. The tile core divides per pixel, in six stages between the
   walker and the texture unit that move together with it: the depth normalised, its reciprocal from a table of
   1024 (each step's middle) and one Newton step (2^-16, what the 3D study found enough: `other_games.md`), times u /
   w and v / w, shifted to texels; half a texel back where filtered. Three DSP blocks and an M10K for the table;
   primitives without it go to the texture unit as before, so the 2D games draw exactly as they did. Demolish Fist's
   floors and Dolphin Blue's water lose their bends (r3d's pictures, side by side).
6. Speed: these frames take 1.2 to 2.9 million clocks to draw against a field's 1.35 million (The Rumble Fish's fight
   1.5 million: its demo at half speed). Three quarters of it is walking the triangles' bounding boxes a pixel a
   clock, about half of those pixels outside the triangle. **Faster**: where one edge is below zero at both ends of
   the next 8 (or 4) pixels of a line, all of them are outside, and the walker passes them in one step (the edges'
   values 3 and 7 pixels on come from steps of their own, set when the edge is loaded; every attribute steps 8 or 4
   times as far). Same pictures; Dolphin Blue's heaviest frame 2.16 -> 1.48 million clocks a field, Demolish Fist's
   2.19 -> 1.66 and 1.84 -> 1.42, and the 2D games that draw triangles gain too (Samurai Shodown VI's heaviest frame
   1.19 -> 1.06 million, Sushi Bar's 0.91 -> 0.62).
   Demolish Fist then spent 7 to 35% of a heavy frame sorting its translucent entries (tiles of up to 771, an
   insertion sort: quadratic; Dolphin Blue under 1%). **Faster**: a stable merge sort, runs of 1, 2, 4 ... merged
   from the entry memory into a second one and back (two clocks an entry a pass; seven more M10K blocks), and none at
   all when the translucent entries arrive in order already (checked as they are loaded: they come last first, so
   each must be no farther than the one before), as sprites of one depth do. Same pictures; Demolish Fist's frame at
   2,400 vblanks 1.54 -> 1.15 million clocks a field.
   Between two primitives the core waited for the last one's pixels to leave the texture unit and the stages after
   it (about 16 clocks), then unpacked the next record (a beat a clock, up to 24). **Overlapped**: the next record is
   unpacked as soon as the last pixel is walked; what the stages after the walker read (the control word, texture
   address, depth, offset colour, depth exponent and perspective shifts) waits in shadow registers until they are
   empty (`S_SWAP`), and the walker's own registers take their values at once. Same pictures; Dolphin Blue 1.58 ->
   1.44 million clocks a field, Demolish Fist 1.64 -> 1.48, Samurai Shodown VI 0.65 -> 0.62, KOF XI 2% less.
   The list builder was then the slower half of a 3D picture (`../work/r3d/lbspeed.sh`; `tb_lb -prof` gives its
   clocks by state): Demolish Fist's heaviest frame took it 3.09 million clocks against the tile core's 1.68, Dolphin
   Blue's 2.07 (1.47), The Rumble Fish's fight 0.84 (1.04). The game waits for it: the CPU's stores to the tile
   accelerator stop while it is behind. 57% of its time went to the divider, a quotient bit a clock, an attribute's
   two steps in turn. **Faster**: two dividers, two quotient bits a clock each (of the remainder and the next two
   bits, the largest of 0, d, 2d and 3d not above it; 3d made once a primitive), the two steps side by side; the
   attributes overlapped (while one is divided, the next one's products are made and wait if need be, and the one
   before has its first value made and written); a word for the list memory goes out in one clock, the next waiting
   only until it is taken, an attribute's or an edge's second word sent early where nothing else is written. Same
   lists, word for word (`tb_lb` on random streams with the memory busy and the stream gapped, and on every captured
   frame); Demolish Fist 3.09 -> 1.17 million clocks, Dolphin Blue 2.07 -> 0.85, The Rumble Fish 0.84 -> 0.39,
   Knights of Valour 0.29 -> 0.15. Two long paths there were cut with a register each on the way (an edge's scaled
   steps, a perspective triangle's scales): the list builder alone closes 81 MHz again (3,382 ALMs, 7 DSP blocks, 0.91 ns
   to spare at the cold corner).
   On the board it was slower still (build `ag`'s debug build at 101 MHz, `../work/board6/slow.sh`): The Rumble Fish's
   fights made a picture every third field, two of the three spent in Sammy's library's loop that sends the vertices
   to the tile accelerator (32 bytes a store queue, `PREF` to send it: 8C1EA5A2-8C1EA664), the CPU at 3.2 and 9.5
   clocks an instruction there, waiting; Demolish Fist a picture every ninth field, in the same loop (8C1061FE-
   8C1062C0) at up to 16 clocks an instruction. That is about 1,100 system clocks a primitive, four times what the list
   builder needs. The rest is its writes: every word of the list memory was a DDR3 write of its own, and the arbiter
   lets a write go only when no read is in flight (or after 32 clocks), while the tile core drawing the picture
   before reads textures all but continuously and the CPU, the scan-out and the sound chip use the same port.
   `tb_pvr -ahead` (each stream sent while the picture before is drawn) shows it: The Rumble Fish's stream 0.40
   million clocks alone, 0.64 while drawing, 0.98 with the DDR3 model slower (`-busy 30 -lat 60`). **Gathered into
   bursts** (`aw2d_wcomb.sv`): the words of one aligned block of eight (a record's, in any order; the headers) are
   collected and written as one burst, the words not written masked; a word for another block hands the block on;
   the lists count as built when the last has gone. 0.51 and 0.77 million clocks; the entries (one word each, each in
   its tile's block) are what still go one at a time. Same pictures (`pvr_all.sh`: 58 frames, and The Rumble Fish's,
   Demolish Fist's and Dolphin Blue's 3D frames: 0 pixels differ). With the entries not written at all (an experiment)
   the stream takes 0.40 and 0.41 million clocks while drawing: they were nearly all of what was left. A tile's
   entries are consecutive words, and a primitive's go mostly to the tiles the one before used, so **an entry cache**:
   the list builder marks its entries (`lw_ent`), and they go to 16 blocks of eight words, matched by their block's
   address, a new block taking the next in turn (the one there written first, and the one after it a step ahead).
   `../work/r3d` (`entcache.cpp`, the model's entries in order) counted 2.5 to 3 entries a block write with 16 blocks
   (3 to 3.6 with 32), against one. Records and headers keep the collecting block, now not broken up by entries.
   All the blocks' words are in one RAM (144 words), one flush stage reads a block out as a burst. 0.46 and 0.53
   million clocks; same pictures (58 frames, the three 3D frames, three 240p frames with the slower DDR3 model). **Taken
   out again** (2026-11-29, 873644b reverted): the builds with it (`aj`, `ak`, `al`) were never right on the board. In
   `ak` Fist of the North Star's pictures turned into large flat-coloured blocks over their upper part from its third
   capture on, where `ai` without it plays the game right; `aj` stopped in the same game. Why is not known yet: the
   simulation's pictures were right, so it is to be looked for under DDR3's timing on the board.

9. Knights of Valour's beast summon (its gameplay demo, and in play): grey and black wedges and boxes across the glow
   and fire (the owner, 2026-12-04; Flycast's frames every 10 vblanks from 4,900, `~/awprof/dumps_kovdragon`, through
   the bench reproduce it). The effect triangles pass the camera: two corners 2^19 to 2^23 pixels away with 1 / w = 1.0
   (the nearest depth there is), the third on the screen at 1 / w near 0.0002. The planes are right (at a probed pixel
   the model's depth and texel match `r3d`'s to a texel); what goes wrong is the order and the depth translucent pixels
   write. **Fixed** (the same kind as 8.): a translucent triangle adding black (one / one with texel 0) wrote its depth
   and hid the white glow behind it (a black wedge at 5,260 vblanks); now a pixel whose source term is zero and whose
   destination factor is whole (255) in every channel, the colour left as it was, leaves the depth as it was
   (`aw2d_core.sv` p9_unseen, `tb_core.cpp`); 8.'s case is one of these; opaque and punch-through pixels (one / zero)
   never are. RTL = model on random scenes (busy, 240p). **Open:** the glow at 5,400-5,440 vblanks still loses to a
   full-screen veil: sorted by its first corner's depth (a far corner's 1.0), it ties with the veil, is drawn after it
   and fails its depth test. Sorting such a triangle by its corner in range draws that glow, but hid the beast at 5,320
   and holed the swirl at 5,210 (drawn earlier, its depth then hides what the chip, sorting per pixel, blends): tried
   and taken out. What would fix both is per-pixel order for translucent layers, or not letting translucent depth
   hide translucent layers where the order cannot matter.

The next three came from the Atomiswave core (found there 2026-12-11, ported 2026-12-25); no NAOMI game is known to
need them yet, but the chip does what they do:

10. **Translucent polygons drawn as sent when the game asks** (the Atomiswave's 5fc737e). A game can tell the chip
    not to sort its translucent polygons: bit 29 (pre-sort) of the region array's entries with the long entries
    (FPU_PARAM_CFG bit 21), ISP_FEED_CFG's bit 0 with the short ones. The chip then draws them in the order sent, as
    a plain depth buffer. The Atomiswave's Dirty Pigskin Football does: its guide panel is sent before the panel's
    text, both at "always" depth tests, and sorted far to near the panel covered the text. None of the 54 frames of
    `~/awprof/dumps` has the bit set; all 71 of `~/awprof/dumps_dirtypig` have it. `holly_pvr.sv` keeps REGION_BASE
    and the two bits, and at STARTRENDER, after the background, reads the region array's first entry over the 32-bit
    path (and the second entry's first word if the first has no list: games put a dummy there; Flycast's
    `getRegionTileAddrAndSize`). The bit goes with the picture's buffer to `aw2d_core` (`presort`), which then skips
    its sort and takes the translucent pixels as plain ones (its rules for translucent depth are for the sorted case).
    The tile bench reads the bit from the dump (`AW_PRESORT=0/1` overrides it); `tb_pvr` writes the three registers.
11. **A STARTRENDER for lists already drawn draws nothing** (the Atomiswave's 4e209e8). Dirty Pigskin Football asks
    for a render every frame for 1.3 s while it loads its demo over the title's textures, without new lists and
    without flipping the frame buffers. The chip would draw the old lists again into the buffer not shown; Flycast
    draws nothing (its STARTRENDER takes the TA context away). This core, which shows what was rendered last, drew
    the title with 47 rows of its new texels and showed it. Now a buffer whose lists one STARTRENDER has drawn
    (`taken`, cleared when new lists are begun in it) is not drawn again; render done is raised as before.
12. **A render to texture waits for the last one's both parities** (the Atomiswave's e8854d5). It waited only while a
    render to texture was being drawn: one taken before the last one's first parity, or between its two, took that
    one's buffer and target, and the last one's rows were never all written. It now waits while the last one is held
    (`rtt_held`). Not shown to be the cause of a fault in either core.

With them, the Atomiswave's c9c76b0 (room: the texture coordinates' q7 stage 25 bits wide with a fits test instead of
59, psat on 26 bits, q5's product from a 17-bit unsigned reciprocal; about 140 ALMs and 4 DSP blocks in the tile core
alone): the same results, every frame's clocks and pictures.

The fixes keep the ten 2D games' frames exactly as they were (`regress.sh`: the list builder against its model and
the core against its model on every captured frame, word for word and pixel for pixel; the pictures against the
floating-point path's the same as before), and the random scenes now include mipmapped VQ textures.

Dolphin Blue's demo on the board then showed its two fields' rows from pictures seconds apart (the lines of one
picture interleaved with those of an older one). Each parity's draw took about 1.5 fields with a new picture waiting at
every blank, so each draw began two fields after the last, at the same field parity, the coming field's, and the other
parity's rows kept an old picture. **Fixed**: at a blank with both parities to draw, the one holding the older picture
goes first (the coming field's when they hold the same, as before, so the 2D games are drawn as they were). `tb_pvr
-loop` now reports how far apart the two parities' pictures get: a Dolphin Blue frame with the DDR3 model slowed (`-busy
30 -lat 60`) was 29 pictures apart with one parity never drawn, and is 1 apart now; the 2D games' loops and all 58
captured frames (`pvr_all.sh`) are as before.

## Renders to a texture (2026-12-05)

A render whose STARTRENDER comes with FB_W_SOF1 bit 24 set goes into texture memory, for the game to draw with
afterwards. The core does not draw such a picture into video memory, and it used to show it like any other: the latest
STARTRENDER's picture is the one shown. Demolish Fist's character select renders, every other frame, its picture and
then a texture of its own (4444, 512 x 480 at 0x6DE020: a dark overlay drawn over the picture), so the board showed
that texture's render, a black screen, while the music played (the owner, 2026-12-05, on every build). A render to a
texture is now not shown (`holly_pvr.sv`: its buffer is not handed over; render done as before), and the select screen
is drawn. The texture keeps what the game uploaded there (`../work/board6/mem_dfsel_aero2`, a board grab on the black
screen: the select picture drawn with that video memory comes out as Flycast's but for a faint overlay). `tb_pvr -rtt`:
a picture, then a render to a texture: render done comes and the picture stays shown (the old RTL showed the second).

Maximum Speed's intro (frames 369 to 694 of its start) builds a blurred title in a texture it renders into every other
frame and draws on the screen, and the texture's render reads its own last picture: without the texture drawn it is
garbage either way.

**Drawn into video memory** (2026-12-05, the same day): a render to a texture is now drawn where the game asks, after
the fields of the picture shown (`aw2d_rttw.sv`). At its STARTRENDER the core takes FB_W_SOF1 (bit 24 set, the offset
into the 64-bit path), FB_W_LINESTRIDE, FB_X_CLIP's and FB_Y_CLIP's maxima and FB_W_CTRL's pack mode (0555 with the K
bit, 565, 4444, 1555 with the alpha threshold); its buffer is held, not handed over, until the tile core has drawn it:
two passes of the field walker (both parities), in clocks free of the fields' own drawing. The tile core's pixels (now
with their alpha, `fb_a`) are packed four to a 64-bit beat, a tile row one burst, the columns and rows outside the clip
masked off; the next texture copy (`snap_req`) carries the written words to the texture reads. A second render to a
texture before the first is drawn waits in the STARTRENDER queue. `tb_pvr -rtt` now also draws a captured frame as a
565 texture (640 x 480, 2048 bytes a row) and as a clipped 4444 one (512 x 401), and checks every pixel against the
reference picture converted, the bytes outside the clip and the frame buffer untouched: 0 of 307,200 and 0 of 205,312
wrong. The frame benches are unchanged (`pvr_all`: 58 frames, 0 pixels differ; the tile core's random scenes too).
Maximum Speed's intro renders into 0x68C400 as 565 (1,024 pixels a row, 640 x 480): played as a chain (each texture
the bench draws written into the next frame's dump), it builds up the white screen with the title's blurred trails
instead of garbage. On the board: not yet.

**In the NAOMI** (2026-12-05: the Atomiswave's 783b7cb and a083fd7, with bc80f15's background alpha, merged into the
NAOMI's `holly_pvr.sv` three-way from the Atomiswave's d1ed3c8): the render to texture's target is the NAOMI's 16 MB
of video memory, so its offset in beats is 21 bits (`aw2d_rttw.sv`'s `BW`, `holly_pvr.sv`'s `CW` = VB + 38 for the
saved target), and the background's TSP step adds `VB` bits. The owner saw two NAOMI intros flash (2026-12-05): Virtua
NBA renders a 256 x 128 565 picture (0xACC800) for a screen in its arena every other vblank (2,329 to 2,527) and draws
it as four quads at the top; Virtua Tennis renders its whole 640 x 480 picture into 0x9E1A00 first in every vblank
from 1,156 (149 such renders to 1,725) and draws that texture back over the screen in the main pass, as a stride
texture (below). Both targets lie above 8 MB. `tb_pvr.cpp` now builds the NAOMI's layout by default (`run_pvr.sh`,
`AW=1` for the Atomiswave's): with the 8 MB one these frames' textures wrapped, and Virtua Tennis's frame 1,260 came out
one grey (that bench, not the core).

## Stride textures (2026-12-05, the NAOMI)

A scan-order texture (not twiddled, not VQ) with TCW bit 25 set has rows of TEXT_CONTROL's stride x 32 texels instead
of its width: Virtua Tennis's 640 x 480 picture above (TEXT_CONTROL 0x14, 640 texels; a 1024-wide texture in its TCW)
in its intro (565) and in play (4444). The core read 1,024 texels a row, so below row ~300 the picture was garbage (the
owner: a band at the bottom of the screen in the intro and in play). Now `holly_pvr.sv` keeps TEXT_CONTROL[4:0], takes
it at STARTRENDER and hands it over with the palette; `aw2d_tex.sv` computes the row's start as v x stride x 32 (two
small products at F0, as the twiddle's inputs) where the stride bit is set; `tb_core.cpp` and `lbmodel.h` the same (the
dump header's word 5; random scenes draw a random stride). VQ with stride is still flagged as not supported (no game
seen). The Virtua Tennis frames drawn by the bench: 0 pixels differ from the model, the band gone; `regress.sh` as
before on the 54 game frames.

**Timing (2026-12-05, build `s21`).** The system clock missed by 1.04 ns, and the stride products took part. `sv1`
(v1 x stride, in a DSP block) ended a path that began at the read of the two-pixel buffer ahead of the texture unit
(`fbf` in `aw2d_core.sv`), then v + 1, the wrap and the DSP: -1.02 ns. That buffer was an MLAB, whose read comes ~2.6 ns
after the clock (its write enable's register), and even `tv1` without the product had only 0 ns to spare. F1 (the
texel addresses into the tag memories) had 0 to 0.4 ns, so the product could not move a stage later either. Now the
buffer's u and v are registers (48 bits x 2, a 2:1 choice on the read), and its side band stays in the memory. Two
other paths of `s21`'s list: the depth's leading-one search, the shift count and the 31-bit shift into `q1_zn` in one
clock (-0.93): Q1 keeps the depth and the count (`q1_zc`, `q1_p`), and the shift is done in Q2 before `rtab`'s address
and `q2_zm`. And `aw_sys.sv`'s write follower (the arbiter's choice -> `m_busy` -> the take, 58 loads; -1.04): it works a
clock later, from the take, address and burst registered. Later (the Atomiswave core's 4642540, where a texture read
request through the arbiter's choice into `vw_left` missed by 0.72 ns) the follower no longer looks at the masters'
busy at all: `aw2d_ddrarb.sv` says which write beat it takes (`w_take`) and whose (`w_own`, one-hot from its own
registers), and the extra clock is gone. A flushed master's closing beats count too (they write nothing; an unfinished
burst would leave `vw_left` counting into the next one). Simulation checks the beats against `m_we & ~m_busy` every
clock.

## YUV422 textures (2026-12-06, the NAOMI)

The NAOMI's MPEG movies (CRI's Sofdec: WWF Royal Rumble's attract, Toukon Retsuden 4's intro and Sofdec logo) are
decoded by the game into macroblocks that the YUV converter (`holly_ch2.sv`, 2026-12-05) turns into YUV 4:2:2 in video
memory, a 320 x 240 picture in scan order 320 texels a row; the game draws it as a texture of format 3 (TCW bits 29-27),
in scan order with the stride bit set (TEXT_CONTROL 10: 320 texels). In WWF's Flycast dumps it is one rectangle a
frame, TSP size 512 x 256, at TA_YUV_TEX_BASE (0092D800 and 0096D800 in turn), stretched over the 640 x 480 screen or a
window of it. The texture unit had no such format, so the movies were garbage. Now `aw2d_tex.sv` decodes YUV422 as Flycast does (`texconv.cpp`: `ConvertPlanarYUV`, `ConvertTwiddleYUV`,
`YUV422()`), twiddled and in scan order, with and without a stride; YUV with VQ (which Flycast also reads) is still
flagged as not supported and drawn as ARGB4444 as before (no game seen).

- **The texels:** u and u ^ 1 (u even) share their colour: each texel's 16 bits are its own Y (high byte) and one
  chroma byte, U in the even texel, V in the odd one. A texel needs its pair's other half, which always lies in the
  same 64-bit word: in scan order the lane beside it (lane ^ 1), twiddled the lane two over (lane ^ 2, u's lowest bit
  being the twiddled index's bit 1). So the four cache lanes are read in pairs for such a texture: a lane is read at the
  word of the first texel whose pair holds it, and the two lanes of a pair always go to one word, so "the texel's own
  lane read at its word" still says it is there. No new line requests, and no clock more than other formats: in scan
  order a bilinear row's two texels always fit the four lanes (u0 even: one pair; u0 odd: two pairs, two lane pairs), the
  second row costing a clock as for every scan-order texture; twiddled, u0 odd costs a clock (the next pair's lanes at
  another word). B2 takes {Y, U} (the low byte's lane chosen by the format: no extra choice on the data) and V.
- **The conversion,** per texel as Flycast's `YUV422()`: R = Y + 11v / 8, G = Y - (11u + 22v) / 32, B = Y + 110u / 64
  (u = U - 128, v = V - 128, C's division towards zero), each clamped to 0..255, alpha 255; then the filter as for any
  texel. B3 (otherwise a register stage for these textures) multiplies: -11u, -11v and 110u, three 9 x 9 products a
  texel, in DSP blocks (`multstyle "dsp"`). B4 adds, with the division's rounding as bits in the places shifted out
  (8Y + 7[v < 0] + 11v, 32Y + 31[11u + 22v >= 0] - 11u - 22v, 64Y + 63[u < 0] + 110u, then >> 3, 5, 6; the sign of
  11u + 22v from u + 2v, a 10-bit sum in B3), clamps, and writes {R, G} into `d5` and B into `f5`; B5 takes the colour
  as it is. Nothing is added in front of the lanes' addresses but the pairing in the lane match (a 4-input function of
  registers), and each new stage is register to register.
- **The models:** `tb_core.cpp`'s texel read decodes it with Flycast's `YUV422()` as written (C division), an
  independent check of the RTL's rounding algebra; `lbmodel.h` and the bench count only YUV with VQ as lacking. The
  random scenes now have two YUV textures among their fourteen (twiddled, scan order; the scan-order one drawn with a
  random stride when its TCW bit 25 is set), and `-yuv` makes every texture YUV (half twiddled). `-probe` also says
  whether the texture is twiddled, in scan order or strided.
- **Checks.**
  - Random scenes, RTL against the model, 0 pixels differ in every run: the default scenes, `-yuv`, `-yuv -alias`,
    `-books -yuv`, `-busy` up to 50, `-txlat` 4 to 30, `-lmlat 2`, and the TB 23 build.
  - Five deliberate faults were each caught by the `-yuv` scenes (60,000 to 420,000 of 614,400 pixels differ):
    R's rounding left out, G's rounding inverted, V read from U's lane, the pair's lanes matched as separate lanes,
    and V not kept while a texel waits.
  - WWF Royal Rumble's attract movie in the awprof Flycast, dumped every 60 vblanks from 3960 to 4920 (17 frames),
    drawn by the bench (`-ta`): 0 pixels differ between RTL and model in every frame, and the picture is the movie's,
    as MAME's renderer (mameref) draws it.
  - Toukon Retsuden 4's intro movie: dumped every 30 vblanks from 6540 to 7380 (29 frames), the same result. Its
    rectangle covers the whole 640 x 480 screen (the texture at 009BC000, TEXT_CONTROL 10).
    - The pictures match, but the colours are a few levels apart from mameref's, which is not a reference to the bit.
    - MAME decodes YUV by its own formula: B = Y + 33u / 16 against Flycast's 110u / 64, and G with v / 16 rounded
      apart. It also samples by point, where the core filters bilinearly.
    - It also added no offset colour (this polygon has 060606). The first frame, almost black, shows that best: 2 in
      MAME against the core's 8, from the texel (3, 3, 3) plus the offset of 6.
  - `regress.sh` against the base commit 660d3a3: the 54 game frames give the same results in every step.
    - The result files are byte for byte the same, but for the renamed "lacks: VQ YUV" count (0 in every frame).
    - The 270 pictures are byte for byte the same, and so are the speed tables.
    - The random scenes now differ (they have the YUV textures) and are all 0 differ.
  - `pvr_all` (58 frames): the same 58 lines as the base commit's, clocks included, all 0 differ.
- **Cost (estimated: no Quartus run).** `aw2d_tex.sv` alone (TB 24) through yosys's Cyclone V mapping
  (`synth_intel_alm`, `../work/yuv/cost.sh`), the base commit against this one: LUTs 2,896 -> 3,226 (+330), adder bits
  686 -> 848 (+162), registers 1,828 -> 2,084 (+256, of which 156 are the products', which a DSP block keeps in its
  output registers), 9 x 9 multipliers 8 -> 20 (+12: four DSP blocks at three to a block). Quartus placed the unit in
  `s27b` as 2,388 ALMs from 3,816 ALUTs, within 7% of yosys's 3,582 cells for the same code; scaled alike the YUV path
  is about **+330 ALMs** (0.8% of the device) and **+4 DSP blocks** (87 -> 91 of 112). Where it goes, roughly: the four
  converters' sums (13, 15 and 16 bits) and the 10-bit sign sum, a third; the clamps with `d5`'s choice and the YUV
  choice in B5, another third; V's lane choice, its kept copy and the pairing of lanes, the rest. Cheaper and not
  Flycast's to the bit: filter Y, U and V as they are and convert once after the filter (one converter, about 150 to
  200 ALMs and three DSP blocks less, a stage more after B8; clamping after the filter instead of per texel). Not done.
- **On the main branch (2026-12-19),** merged by hand with the texture unit's work since (the registered format, the
  side band's delay line in block RAM). New there: the three format choices (`yuv`, `yuvs`, `yuvt`) are registers, as
  `fmt5` is, so the format is not part of the lanes' address, the system clock's old worst path. yosys again, old
  against new: LUTs 2,967 -> 3,329, adder bits 692 -> 853, registers 1,746 -> 2,005, 9 x 9 multipliers 8 -> 20.
  `regress.sh` against 7802505: 0 differ everywhere, the 270 pictures byte for byte the same and the speed tables too;
  five sets of `-yuv` scenes (`-alias`, `-books`, `-p240`, slow and busy memory): 0 differ; `pvr_all`: 58 frames, 0
  differ. The movies' own frame dumps are gone, so those were not drawn again with the merged code.
  On the MMS2 the same day (build `mv14`, 115.7 MHz) both movies come out right (`naomi.md`).
- **A render to texture in 240p (2026-12-19, the Atomiswave's a8a1d4e).** In 240p a render to texture was never drawn,
  and the game showed what the texture's memory held (Dolphin Blue's continue screen: red noise behind the text, on
  the owner's MiSTercade with the Atomiswave core). The lists hold the even rows only in 240p, so they are drawn twice,
  into the texture's even rows and then its odd ones (`holly_pvr.sv`, `rtt_par`). `run_pvr.sh -rtt` on three frames,
  480i and `-p240`: both packings, 0 pixels wrong, nothing outside the clip changed, the frame buffer untouched.

## Mipmapped 4-bit palette textures (2026-12-23, the NAOMI)

Trizeal's warning screen, the bottom of its title screen and its other text came out as noise on the board (the
owner, 2026-12-23: "garbled fonts"): the colours right, the pixels inside each letter scrambled. Its font is one
256 x 256 4-bit palette texture (at 0xCB3B40 in video memory, palette 16, translucent), and it is mipmapped. The list
builder added the smaller levels' offset to the address of every mipmapped palette texture but the 4-bit ones, so
these were read from their smallest levels.

- **Where the largest level is.** Flycast puts a mipmapped palette texture's largest level at the TCW address plus
  `MipPoint[size] x bpp / 8`: the 8-bit offsets (0x3, 0xB, 0x2B, ... 0xAAAB in 8-byte units, the 1x1 level with three
  bytes of padding) and half of them for 4 bits. The 8-bit offsets are all odd, so the 4-bit one is a whole number of
  8-byte units and 4 bytes more: for 256 x 256, 0x2AAC bytes. The board's own video memory decoded from 0xCB3B40 +
  0x2AAC holds a clean font (from +0x2AA8 or +0x2AB0, noise).
- **The fix.** The list builder adds half the 8-bit offset (`mip_ofs >> 1`) and sets record bit 62 (`t_half`); the tile
  core hands it to the texture unit (`c_half`), which puts it in bit 2 of the texture's byte address
  (`aw2d_tex.sv`, `base`). Both models (`lbmodel.h`, `tb_core.cpp`) do the same, and the random scenes draw one 4-bit
  texture in fourteen 4 bytes past its address.
- **Checked on the PC.** Random scenes (`run.sh`, several sets: busy memory, `-alias -txlat 12`, `-books`) 0 pixels
  differ; the list builder's random streams 0 words; Trizeal's four Flycast frames through the list builder 0 words
  differ, and its title frame drawn by the RTL shows "1ST EXTEND 900000 PTS. / 2ND EXTEND 2700000 PTS. / (c)2004
  TRIANGLE SERVICE / FREE PLAY" as MAME's renderer draws it (the base commit: the same noise as the board).
  `regress.sh` against the base commit: the 54 frames' results, pictures and speed tables byte for byte the same; only
  the random scenes' clocks moved (their 4-bit textures now read other words), all 0 differ.
- **Open in the bench, not the core.** The model draws most of Trizeal's frame background black (000000) where the RTL
  and MAME draw its dark blue (0B0405 at the corner): 242,455 of the frame's pixels differ RTL against model, before
  the fix as after it.
