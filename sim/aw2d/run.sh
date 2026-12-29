#!/bin/bash
# run.sh [args...]: builds the 2D tile core's bench in WSL (~/build_naomi/aw2d) and runs it. See tb_core.cpp for the arguments.
set -e
R=${R:-/mnt/c/repos/naomi-mister/mister}
B=${BDIR:-~/build_naomi/aw2d}
TB=${TB:-24}                        # texture memory's byte address bits: 24, the NAOMI's 16 MB (23: the Atomiswave's 8 MB)
mkdir -p $B
export PATH=~/tools/oss-cad-suite/bin:$PATH
if [ -z "$NOBUILD" ]; then
verilator --cc --exe --build -j ${VJ:-8} -O3 -Wno-fatal -Wno-WIDTH --public-flat-rw --top-module aw2d_core -GTB=$TB -Mdir $B \
  -CFLAGS "-O2 -std=c++17 -DTB_BITS=$TB" \
  $R/rtl/bram_be.sv $R/rtl/aw2d_tex.sv $R/rtl/aw2d_core.sv $R/sim/aw2d/tb_core.cpp \
  > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -60; exit 1; }
fi
$B/Vaw2d_core "$@"
