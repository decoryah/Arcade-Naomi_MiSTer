#!/bin/bash
# run_ch2.sh: build and run the CH2 DMA bench (tb_ch2.cpp on rtl/holly_ch2.sv behind rtl/aw2d_ddrarb.sv) in ~/build_naomi/ch2
# (NAOMI=1: the NAOMI's memories and its YUV converter, in ~/build_naomi/ch2n)
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
D=; [ -n "$NAOMI" ] && D="+define+NAOMI -CFLAGS -DNAOMI"
B=${BDIR:-~/build_naomi/ch2${NAOMI:+n}}
mkdir -p $B
verilator --cc --exe --build -j 0 -O2 --sv -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL --top-module tb_ch2_top -Mdir $B/obj -CFLAGS -I$S/../common $D $R/aw_pkg.sv $R/holly_ch2.sv $R/aw2d_ddrarb.sv $S/tb_ch2_top.sv $S/tb_ch2.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
grep -E "%Warning" $B/build.log | head -20
$B/obj/Vtb_ch2_top "$@"
