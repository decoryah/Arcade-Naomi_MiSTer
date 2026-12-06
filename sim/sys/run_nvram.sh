#!/bin/bash
# run_nvram.sh [args...]: builds the NVRAM engine's bench (rtl/aw_nvram.sv, tb_nvram.cpp) in ~/build_naomi/nvram and runs it
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
B=${BDIR:-~/build_naomi/nvram}
mkdir -p $B
if [ -z "$NOBUILD" ]; then
verilator --cc --exe --build -j 0 -O3 --sv -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL --top-module aw_nvram -Mdir $B \
	-CFLAGS -O2 $R/aw_nvram.sv $S/tb_nvram.cpp > $B/build.log 2>&1 || { grep -E "%Error|error" -A3 $B/build.log | head; exit 1; }
fi
$B/Vaw_nvram "$@"
