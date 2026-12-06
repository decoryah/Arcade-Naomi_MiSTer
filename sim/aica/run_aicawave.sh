#!/bin/bash
# run_aicawave.sh [options]: tb_aicawave.cpp on rtl/aica_top.sv (the wave cache against stale data, the voices against the model). NOBUILD=1 skips the build.
# The NAOMI build's aica_top (8 MB of sound RAM) in ~/build_naomi/aicawave; AW=1: the Atomiswave layout (2 MB), in ~/build_naomi/aicawave_aw.
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
if [ -z "$AW" ]; then D="+define+NAOMI -CFLAGS -DNAOMI"; B=${BDIR:-~/build_naomi/aicawave}; else D=; B=${BDIR:-~/build_naomi/aicawave_aw}; fi
mkdir -p $B
if [ -z "$NOBUILD" ]; then
verilator --cc --exe --build -j 0 -O3 --sv --timescale 1ns/1ps $D -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -I$R \
	--top-module aica_top -Mdir $B/obj $R/aw_pkg.sv $R/bram_be.sv $R/aica_arm.sv $R/aica_intc.sv $R/aica_vstep.sv \
	$R/aica_vregs.sv $R/aica_vdp.sv $R/aica_voices.sv $R/aica_wcache.sv $R/aica_top.sv $S/tb_aicawave.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -30; exit 1; }
fi
$B/obj/Vaica_top "$@"
