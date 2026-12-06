#!/bin/bash
# run_periph.sh [clocks] [seed]: build and run tb_periph.cpp: rtl/sh4/sh4_periph.sv against a reference copy of it
# (REF, default: the repository's last committed version), clock for clock, in ~/build_naomi/periph.
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
B=${BDIR:-~/build_naomi/periph}
mkdir -p $B
if [ -z "$NOBUILD" ]; then
	if [ -n "$REF" ]; then cp "$REF" $B/ref.sv; else git -C $S show HEAD:rtl/sh4/sh4_periph.sv > $B/ref.sv; fi
	sed -i 's/^module sh4_periph (/module sh4_periph_ref (/' $B/ref.sv
	verilator --cc --exe --build -j 0 -O2 --sv +define+NAOMI -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH \
		--top-module tb_periph_top -Mdir $B/obj $R/sh4/cpu_bus_if.sv $B/ref.sv $R/sh4/sh4_periph.sv $S/tb_periph_top.sv \
		$S/tb_periph.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
fi
$B/obj/Vtb_periph_top "$@"
