#!/bin/bash
# run_fpu.sh [args...]: builds the FPU bench in WSL (~/build_naomi/sh4_fpu) and runs it. See tb_fpu.cpp; the top is
# fpu_pair.sv (the main unit and the divider).
set -e
R=${R:-/mnt/c/repos/naomi-mister/mister}
B=~/build_naomi/sh4_fpu
mkdir -p $B
export PATH=~/tools/oss-cad-suite/bin:$PATH
if [ -z "$NOBUILD" ]; then
verilator --cc --exe --build -j 8 -O3 -Wno-fatal -Wno-WIDTH --top-module fpu_pair --prefix Vsh4_fpu -Mdir $B \
  -CFLAGS "-O2 -std=gnu++17 -msse2 -I${REF:-/mnt/c/repos/atomiswave-mister/ref}/skmp_fpu" -LDFLAGS "-lquadmath" \
  $R/sim/sh4/fpu_pair.sv $R/rtl/sh4_fpu.sv $R/rtl/sh4_fvec.sv $R/sim/sh4/tb_fpu.cpp \
  > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -60; exit 1; }
fi
$B/Vsh4_fpu "$@"
