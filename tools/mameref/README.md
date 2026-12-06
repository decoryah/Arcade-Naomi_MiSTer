# mameref: MAME's PowerVR2 renderer as a second opinion

Draws the profiler's frame dumps (`tools/awprof`, `AWPROF_DUMP_AT`, format AWD2) with MAME's PowerVR2 renderer,
so the 2D renderer's pictures (`rtl/aw2d_*.sv`, `sim/aw2d/`) can be compared with an independent implementation.
Results are in `docs/renderer2d.md`, "Against MAME".

No MAME code is in this repository. `build.sh` takes MAME's `src/mame/sega/powervr2.cpp` and `powervr2.h`
(BSD-3-Clause, copyright Olivier Galibert) from a directory given as its argument, by default `ref/mame-pvr2` beside
this repository, cuts the renderer's functions out of the `.cpp` by name, and compiles them with `mameref.cpp`
against `stubs.h`, which stands in for the parts of MAME's framework the header names. What runs is MAME's stream
parser (`process_ta_fifo`), texture readers and rasteriser (`render_to_accumulation_buffer`) as MAME wrote them.
The one piece of behaviour in the stubs is the bilinear blend of `rgbaint_t`, written here, not MAME's.

| File | What |
|---|---|
| `build.sh [mame dir]` | builds `~/build_naomi/mameref/mameref` (WSL, g++) |
| `mameref.cpp` | `mameref <frame.bin> <out.ppm> [-point] [-sort]`: one picture. `-point` samples one texel everywhere (MAME's default; its bilinear filtering is a debug switch, on here unless `-point`). `-sort` hands the rasteriser the translucent strips far to near, as the chip does when a game asks for sorting |
| `compare.sh <our pictures> <out dir>` | all dumps in `~/awprof/dumps`, four variants, compared with a directory of our pictures |
| `nearmatch.py` | pixels with no match within one pixel and a colour tolerance |

MAME's renderer is not the chip. Known differences from this design that are MAME's: translucent polygons in the
order sent, colour gradients lost on triangles with a level top edge, colour products divided by 256.
