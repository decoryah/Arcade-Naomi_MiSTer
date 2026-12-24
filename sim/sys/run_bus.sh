#!/bin/bash
# run_bus.sh: build and run the CPU bus bench (tb_bus.cpp: rtl/cpu_bridge.sv, rtl/aw_bus.sv, rtl/fsca_unit.sv, the DDR3
# arbiter) in ~/build_naomi/bus. Arguments: [transactions] [CPU clock period, ps] [system clock period, ps] [l2mode]
# VDEFS=+define+NAOMI: the NAOMI build, main RAM's 32 MB alone (tb_bus.cpp); +define+AW_MAIN_SDRAM: main RAM in SDRAM.
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
B=${BDIR:-~/build_naomi/bus}
mkdir -p $B
cp $R/fsca_quarter.hex $B/
verilator --cc --exe --build -j 0 -O2 --sv ${VDEFS:-} -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL --top-module tb_bus_top -Mdir $B/obj -CFLAGS -I$S/../common $(case "$VDEFS" in *AW_MAIN_SDRAM*) echo -CFLAGS -DAW_MAIN_SDRAM;; esac) $(case "$VDEFS" in *NAOMI*) echo -CFLAGS -DNAOMI;; esac) $R/aw_pkg.sv $R/sh4/cpu_bus_if.sv $R/afifo.sv $R/bram_be.sv $R/sh4_l2.sv $R/cpu_bridge.sv $R/aw_bus.sv $R/fsca_unit.sv $R/aw2d_ddrarb.sv $R/sdram_main.sv $S/tb_bus_top.sv $S/tb_bus.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
grep -E "%Warning" $B/build.log | grep -v -E "PINCONNECTEMPTY|BLKSEQ" | head -20
cd $B && ./obj/Vtb_bus_top "$@"
