#!/bin/bash
# run_sdram.sh: build and run the SDRAM controller bench (tb_sdram.cpp: rtl/sdram_main.sv, the chip in
# sim/common/sdram_model.h) in ~/build_naomi/sdram. Arguments: [clocks] [seed]
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
B=${BDIR:-~/build_naomi/sdram}
mkdir -p $B
verilator --cc --exe --build -j 0 -O2 --sv ${VDEFS:-} -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL --top-module tb_sdram_top -Mdir $B/obj -CFLAGS "-I$S/../common -O2" $R/sdram_main.sv $S/tb_sdram_top.sv $S/tb_sdram.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
grep -E "%Warning" $B/build.log | grep -v -E "PINCONNECTEMPTY|BLKSEQ" | head -20
cd $B && ./obj/Vtb_sdram_top "$@"
