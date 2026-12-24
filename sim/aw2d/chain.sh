#!/bin/bash
# chain.sh <out dir> [ref dir]: the two RTL blocks one after the other. For every frame dump in $DUMPS (default ~/awprof/dumps) the
# list builder's RTL turns the frame's polygon stream into a list memory (tb_lb -lmout), and the tile core's RTL
# draws the picture from that memory (tb_core -lists). With a reference directory (pictures drawn with -ta, the
# model's lists) the pictures are compared byte for byte. Both benches must be built (run.sh, run_lb.sh).
set -u
OUT=$1; REF=${2:-}
B=${CORE:-~/build_naomi/aw2d/Vaw2d_core}
L=${LBB:-~/build_naomi/aw2d_lb/Vaw2d_lb}
mkdir -p "$OUT"
n=0; ok=0; same=0
for d in ${DUMPS:-~/awprof/dumps}/*.dump*.bin; do
	f=$(basename "$d" .bin)
	n=$((n + 1))
	a=$($L -dump "$d" -quiet -lmout "$OUT/lists.bin" | grep 'words differ' | tail -n 1)
	b=$($B -dump "$d" -lists "$OUT/lists.bin" -ppm "$OUT/$f.ppm" -quiet 2>&1 | tail -n 1)
	if echo "$a" | grep -q '; 0 words differ' && echo "$b" | grep -q ' 0 pixels differ'; then ok=$((ok + 1)); else echo "$f: $a | $b" | cut -c1-300; fi
	if [ -n "$REF" ] && cmp -s "$OUT/$f.ppm" "$REF/$f.ppm"; then same=$((same + 1)); fi
done
rm -f "$OUT/lists.bin"
echo "frames: $n; list builder RTL equal to its model and core RTL equal to its model: $ok; pictures equal to the reference: $same"
