#!/bin/bash
# run_bias.sh: build and run tb_bias.cpp on rtl/bg_bias.sv in ~/build_naomi/bias
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
B=${BDIR:-~/build_naomi/bias}
mkdir -p $B
verilator --cc --exe --build -j 0 -O2 --sv -Wall -Wno-fatal -Wno-DECLFILENAME --top-module bg_bias -Mdir $B/obj $S/../../rtl/bg_bias.sv $S/tb_bias.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -30; exit 1; }
grep -E "%Warning" $B/build.log | head -10
$B/obj/Vbg_bias
