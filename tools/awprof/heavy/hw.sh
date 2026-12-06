#!/bin/bash
# hw.sh tag [bench options]: the two-frame traces (~/awprof/sh4h/*_w*.sh4trace.bin) through the bench with the
# machine's memory model, statistics from the second frame on (warm caches); one line per game: the second frame's work
export BDIR=${BDIR:-~/build_naomi/sh4_cpu}
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../../sim/sh4/run_trace.sh
T=$1; O=~/awsim/hw_$1; mkdir -p $O; shift
G=${GAMES:-"kofxi_w6143 samsptk_w5023 kofnw_w2622"}
for g in $G; do
  NOBUILD=1 bash $R ~/awprof/sh4h/$g.sh4trace.bin -quiet -sys -statfrom $(cat ~/awprof/sh4h/$g.first) "$@" -pcout $O/$g.pc.txt > $O/$g.txt 2>&1 &
done
wait
for g in $G; do
  [ -f ~/awprof/sh4h/$g.io.txt ] || python3 -I $S/io2.py ~/awprof/sh4h/$g.sh4trace.bin > ~/awprof/sh4h/$g.io.txt
  ic=$(grep -o "R@[0-9A-F]* x[0-9]*" ~/awprof/sh4h/$g.io.txt | head -1 | sed 's/.* x//')
  python3 -I $S/reg.py $O/$g.pc.txt ic=$ic $REGARGS > $O/$g.reg.txt
  m=$(grep -h "machine" $O/$g.txt | sed 's/.*: hits/L2 hits/; s/, clocks reads.*//')
  i=$(grep -h "instruction fills" $O/$g.txt | sed 's/.*second-level/I-fills:/')
  echo "$T $g: $(grep -h 'PASS\|STOP\|FAIL' $O/$g.txt | cut -c1-5) $(grep '^work' $O/$g.reg.txt) | $m | $i"
done
