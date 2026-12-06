#!/bin/bash
# run_vstep.sh [args...]: builds the address step / decoder bench in WSL (~/build_naomi/aica_vstep) and runs it.
set -e
R=${R:-/mnt/c/repos/naomi-mister/mister}
B=~/build_naomi/aica_vstep
mkdir -p $B
export PATH=~/tools/oss-cad-suite/bin:$PATH
if [ -z "$NOBUILD" ]; then
verilator --cc --exe --build -j 8 -O3 -Wno-fatal -Wno-WIDTH --top-module aica_vstep -Mdir $B \
  -CFLAGS "-O2 -std=gnu++17 -I$R/sim/aica" \
  $R/rtl/aica_vstep.sv $R/sim/aica/tb_vstep.cpp \
  > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -60; exit 1; }
fi
$B/Vaica_vstep "$@"
