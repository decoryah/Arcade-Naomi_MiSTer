#!/bin/bash
# run_fbw.sh: build and run tb_fbw.cpp in ~/build_naomi/fbw: the frame buffer writer's 480p marks, and with cmp = 0
# against the writer before them (rtl/aw2d_fbw.sv at 9fe4afa, the NAOMI commit with the Atomiswave's eec4491 writer, its module renamed aw2d_fbw_ref).
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
B=${BDIR:-~/build_naomi/fbw}
mkdir -p $B
git -C $S show 9fe4afa:rtl/aw2d_fbw.sv | sed 's/^module aw2d_fbw /module aw2d_fbw_ref /' > $B/aw2d_fbw_ref.sv
verilator --cc --exe --build -j 0 -O3 --sv -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-PINCONNECTEMPTY \
	--top-module tb_fbw_top -Mdir $B/obj -CFLAGS -O2 -CFLAGS -std=c++17 $R/aw2d_fbw.sv $B/aw2d_fbw_ref.sv \
	$S/tb_fbw_top.sv $S/tb_fbw.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
grep -E "%Warning" $B/build.log | grep -v aw2d_fbw_ref | head -20
$B/obj/Vtb_fbw_top
