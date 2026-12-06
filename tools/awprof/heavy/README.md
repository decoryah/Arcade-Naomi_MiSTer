# Heavy frames through the SH-4 trace bench

What a game's heaviest frames cost the core's CPU, with its caches as the frame before left them.

- `pick.py <game>...` reads Flycast's per-frame statistics (`~/awprof/results_op/<game>.frames.csv`) and prints, for
  about the 97th and the 80th percentile of busy cycles, the frame and the instruction count at its start.
- `capture.sh` (in WSL, from `~/awprof`; `LIST="game frame ..."`) records two frames with `AWPROF_SH4_TRACE`: the
  frame before the heavy one, then it (`~/awprof/sh4h/<game>_w<frame>.sh4trace.bin`, and `.first`: the first frame's
  length). Run one at a time: several Flycasts at once have died with "SH4 exception when blocked".
- `hw.sh <tag> [bench options]` runs them through `sim/sh4/tb_trace` with the machine's memory model (`-sys`), the
  statistics starting at the second frame (`-statfrom`), and prints the second frame's work: instructions, clocks,
  second-level hits and misses. `-syshit 2 -l2 2048 2` is the second-level cache as `rtl/sh4_l2.sv` has it;
  the defaults are the cache of builds g to i (behind the bridge, direct-mapped).
- `reg.py <per-address file> [ic=<n>]` sorts the bench's per-address statistics (`tb_trace -pcout`) into work and
  idle: the addresses that ran about as often as the commonest count among the long runs are the game's wait (its
  scheduler's loop and context switch); `ic=<n>` adds the loop that polls the timer `n` times (`io2.py` finds it).
- `pair.py <trace>` counts the instructions that could issue as the second of a pair under simple rules.

A field is 1,227,000 CPU clocks (73.6 MHz / 60).

`dist.py <game> <frame> <clocks>...` then says how many of the game's frames fit a field at those clocks for the
measured frame (Flycast's busy cycles per frame, scaled).

The model's options for the second-level cache as built: `-syshit 2 -l2 2048 2 -ahead 2` and, for build `j`,
`-sysahead 24` (the three lines read ahead block the next request for 24 clocks); from build `k` on
`-aheadn 8 0 -l2back -sysahead 4` (eight lines a miss, arriving behind the CPU's back, 4 clocks a line).

From the build after `m` an operand fill takes a line the second-level cache has two longwords a beat: `-pairs`.
