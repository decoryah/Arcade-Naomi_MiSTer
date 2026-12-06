#!/bin/bash
# run_wcomb.sh [options]: build (once; NOBUILD=1 skips) and run tb_wcomb.cpp, the list builder's write combiner
# (rtl/aw2d_wcomb.sv) against a memory, in ~/build_naomi/wcomb; with no options, eight seeds and three busy levels.
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
B=${BDIR:-~/build_naomi/wcomb}
mkdir -p $B
if [ -z "$NOBUILD" ]; then
verilator --cc --exe --build -j 0 -O3 --sv -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL --top-module aw2d_wcomb -GAW=24 -Mdir $B/obj -CFLAGS -O2 $R/aw2d_wcomb.sv $S/tb_wcomb.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
fi
if [ $# -gt 0 ]; then $B/obj/Vaw2d_wcomb "$@"; exit; fi
fail=0
for busy in 10 50 85; do for s in 1 2 3 4 5 6 7 8; do
  $B/obj/Vaw2d_wcomb -seed $s -busy $busy | tail -1 | sed "s/^/busy $busy seed $s: /"
  [ ${PIPESTATUS[0]} -eq 0 ] || fail=1
done; done
exit $fail
