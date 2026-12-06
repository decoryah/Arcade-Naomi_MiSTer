#!/bin/bash
# tour.sh <tag> <wait> "<mra>"...: each game launched, 4 shots 6 s apart after the wait, tiled into <tag>_<n>.png
T=$1; W=$2; shift 2; n=0
for M in "$@"; do
  ssh -o BatchMode=yes mister "echo 'load_core /media/fat/_Arcade/_Manual/_Decoryah/_Atomiswave/$M.mra' > /dev/MiSTer_cmd"; sleep $W
  bash ${AWB:-/c/repos/atomiswave-mister/work/board6}/seq.sh 4 6 ${T}_$n 4 > /dev/null; echo "$n $M"; n=$((n+1))
done
