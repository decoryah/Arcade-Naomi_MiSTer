#!/bin/bash
# run_arm.sh <trace.bin> [args...]: builds the ARM bench in WSL (~/build_naomi/aica_arm) and runs it. See tb_arm.cpp.
set -e
R=${R:-/mnt/c/repos/naomi-mister/mister}
B=~/build_naomi/aica_arm
mkdir -p $B
export PATH=~/tools/oss-cad-suite/bin:$PATH
if [ -z "$NOBUILD" ]; then
verilator --cc --exe --build -j 8 -O3 -Wno-fatal -Wno-WIDTH --top-module aica_arm -Mdir $B \
  -CFLAGS "-O2 -std=gnu++17" \
  $R/rtl/aica_arm.sv $R/sim/aica/tb_arm.cpp \
  > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -60; exit 1; }
fi
$B/Vaica_arm "$@"
