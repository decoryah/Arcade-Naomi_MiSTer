#!/bin/bash
# run_scanrate.sh: build and run tb_scanrate.cpp in ~/build_naomi/scanrate: the OSD's Scan rate (rtl/aw_scanrate.sv)
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
B=${BDIR:-~/build_naomi/scanrate}
mkdir -p $B
verilator --cc --exe --build -j 0 -O2 --sv -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL \
	--top-module tb_scanrate_top -Mdir $B/obj -CFLAGS -std=c++17 $R/aw_scanrate.sv $S/tb_scanrate_top.sv $S/tb_scanrate.cpp \
	> $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
grep -E "%Warning" $B/build.log | head -20
$B/obj/Vtb_scanrate_top
