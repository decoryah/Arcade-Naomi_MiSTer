#!/bin/bash
# run_intc.sh [args...]: builds the timer/interrupt bench in WSL (~/build_naomi/aica_intc) and runs it. See tb_intc.cpp.
set -e
R=${R:-/mnt/c/repos/naomi-mister/mister}
B=~/build_naomi/aica_intc
mkdir -p $B
export PATH=~/tools/oss-cad-suite/bin:$PATH
if [ -z "$NOBUILD" ]; then
verilator --cc --exe --build -j 8 -O3 -Wno-fatal -Wno-WIDTH --top-module aica_intc -Mdir $B \
  -CFLAGS "-O2 -std=gnu++17" \
  $R/rtl/aica_intc.sv $R/sim/aica/tb_intc.cpp \
  > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -60; exit 1; }
fi
$B/Vaica_intc "$@"
