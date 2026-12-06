#!/bin/bash
# run_maple.sh [rtl dir]: tb_maple.cpp on naomi_maple.sv (the NAOMI build) in ~/build_naomi/maple: a Maple list of
# three frames (two answered by the MIE, one to an empty bus) through the engine and a main RAM model; prints the
# writes, when they began and when the DMA ended, and the answers in RAM.
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=${1:-$S/../../rtl}
B=${BDIR:-~/build_naomi/maple}
mkdir -p $B
verilator --cc --exe --build -j 0 -O2 --sv +define+NAOMI -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH --top-module naomi_maple -Mdir $B \
  $R/aw_pkg.sv $R/naomi_mie.sv $R/naomi_maple.sv $S/tb_maple.cpp > $B/build.log 2>&1 || { grep -E '%Error' -A3 $B/build.log | head -20; exit 1; }
$B/Vnaomi_maple | grep -v "^maple:"
