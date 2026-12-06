#!/bin/bash
# run_mie.sh [frames] [seed]: build and run tb_mie.cpp (rtl/naomi_mie.sv against tools/naomi_mie/mie.c) in ~/build_naomi/mie.
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
B=${BDIR:-~/build_naomi/mie}
mkdir -p $B
if [ -z "$NOBUILD" ]; then
verilator --cc --exe --build -j 0 -O2 --sv -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH --top-module naomi_mie --public-flat-rw -Mdir $B/obj \
	-CFLAGS -O2 -CFLAGS -I$S/../../tools/naomi_mie -CFLAGS -fpermissive -CFLAGS -w $R/naomi_mie.sv $S/tb_mie.cpp > $B/build.log 2>&1 \
	|| { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
fi
$B/obj/Vnaomi_mie "$@"
