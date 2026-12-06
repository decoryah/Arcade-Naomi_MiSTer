#!/bin/bash
# run_vdp.sh [args...]: builds the voice arithmetic bench in WSL (~/build_naomi/aica_vdp) and runs it. See tb_vdp.cpp.
set -e
R=${R:-/mnt/c/repos/naomi-mister/mister}
B=~/build_naomi/aica_vdp
mkdir -p $B
export PATH=~/tools/oss-cad-suite/bin:$PATH
if [ -z "$NOBUILD" ]; then
verilator --cc --exe --build -j 8 -O3 -Wno-fatal -Wno-WIDTH --top-module aica_vdp -Mdir $B -I$R/rtl \
  -CFLAGS "-O2 -std=gnu++17 -I$R/sim/aica" \
  $R/rtl/aica_vdp.sv $R/sim/aica/tb_vdp.cpp \
  > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -60; exit 1; }
fi
$B/Vaica_vdp "$@"
