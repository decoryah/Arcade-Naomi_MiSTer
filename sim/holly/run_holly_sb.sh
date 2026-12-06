#!/bin/bash
# run_holly_sb.sh: build and run the SB block bench (tb_holly_sb.cpp on rtl/holly_sb.sv) in ~/build_naomi/holly_sb
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
B=${BDIR:-~/build_naomi/holly_sb}
mkdir -p $B
verilator --cc --exe --build -j 0 -O2 --sv -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL --top-module holly_sb -Mdir $B/obj $S/../../rtl/holly_sb.sv $S/tb_holly_sb.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
grep -E "%Warning" $B/build.log | head -20
$B/obj/Vholly_sb
