#!/bin/bash
# run_piclog.sh [args...]: builds the bench of pic_log.sv (the NAOMI_DBGPIC build's picture log, with dbg_log.sv) in WSL
# (~/build_naomi/piclog) and runs it. See tb_piclog.cpp for the arguments.
set -e
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
B=${BDIR:-~/build_naomi/piclog}
mkdir -p $B
if [ -z "$NOBUILD" ]; then
verilator --cc --exe --build -j 0 -O2 --sv -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL --top-module pic_log -Mdir $B \
	$R/dbg_log.sv $R/pic_log.sv $S/tb_piclog.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
grep -E "%Warning" $B/build.log | head -20 || true
fi
$B/Vpic_log "$@"
