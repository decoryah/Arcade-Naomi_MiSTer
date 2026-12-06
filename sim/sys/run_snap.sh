#!/bin/bash
# run_snap.sh [options]: build (NOBUILD=1 skips) and run the video memory copy's bench (tb_snap.cpp) in ~/build_naomi/snap<VW>.
# VW=21 (the default): the NAOMI's 16 MB of video memory; VW=20: the Atomiswave's 8 MB (more of its passes left idle,
# so more STARTRENDERs land with no pass owed: the two-set path gets more exercise).
# RTL=<file> runs it against another version of vram_snap.sv (e.g. the one-set design, with -old).
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
VW=${VW:-21}
B=${BDIR:-~/build_naomi/snap$VW}
mkdir -p $B
if [ -z "$NOBUILD" ]; then
verilator --cc --exe --build -j 0 -O3 --sv -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL --top-module vram_snap -GVW=$VW -CFLAGS -DSNAP_VW=$VW -Mdir $B/obj -CFLAGS -O2 ${RTL:-$R/vram_snap.sv} $S/tb_snap.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
fi
$B/obj/Vvram_snap "$@"
