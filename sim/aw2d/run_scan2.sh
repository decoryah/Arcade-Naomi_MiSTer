#!/bin/bash
# run_scan2.sh: build and run tb_scan2.cpp in ~/build_naomi/scan2: the scan-out's 480p mode, and its 15 kHz modes against
# the scan-out before it (rtl/aw2d_scanout.sv at e73f835, the NAOMI's last before 480p and the same file as the
# Atomiswave's 151eeac, its module renamed aw2d_scanout_ref; REF=<commit> for another).
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
B=${BDIR:-~/build_naomi/scan2}
mkdir -p $B
git -C $S show ${REF:-e73f835}:rtl/aw2d_scanout.sv | sed 's/^module aw2d_scanout /module aw2d_scanout_ref /' > $B/aw2d_scanout_ref.sv
verilator --cc --exe --build -j 0 -O3 --sv -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-PINCONNECTEMPTY \
	--top-module tb_scan2_top -Mdir $B/obj -CFLAGS -O2 -CFLAGS -std=c++17 $R/aw2d_scanout.sv $B/aw2d_scanout_ref.sv \
	$S/tb_scan2_top.sv $S/tb_scan2.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
grep -E "%Warning" $B/build.log | grep -v aw2d_scanout_ref | head -20
$B/obj/Vtb_scan2_top
