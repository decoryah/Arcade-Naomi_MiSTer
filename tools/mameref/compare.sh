#!/bin/bash
# compare.sh <our pictures> <out dir>: the 2D renderer's pictures against MAME's renderer on the same frame dumps
# (~/awprof/dumps). Builds mameref (build.sh), draws every dump four ways and compares:
#   mame              bilinear filtering where the game asks, translucent strips in the order sent
#   mame_point        one texel everywhere, order as sent: what MAME does by default (its bilinear is a debug option)
#   mame_sort         bilinear, translucent strips far to near
#   mame_point_sort   one texel, sorted: the variant that does what the 2D renderer does
# <our pictures> is a directory of .ppm files named after the dumps (regress.sh writes one: <out>/frames_ta).
# Per variant: pixels that differ, and by more than 16 (ppmdiff.py). For mame_point_sort also the pixels that have
# no match within a pixel (nearmatch.py), and what bilinear filtering changes in MAME's own pictures.
set -u
OURS=$1; OUT=$2
T=/mnt/c/repos/naomi-mister/mister/tools/mameref
S=/mnt/c/repos/naomi-mister/mister/sim/aw2d
B=~/build_naomi/mameref/mameref
bash $T/build.sh > /dev/null || { echo "mameref: build failed"; exit 1; }
for v in mame mame_point mame_sort mame_point_sort; do
	mkdir -p $OUT/$v
	a=""
	case $v in *point*) a="$a -point";; esac
	case $v in *sort*) a="$a -sort";; esac
	for d in ${DUMPS:-~/awprof/dumps}/*.dump*.bin; do
		n=$(basename "$d" .bin)
		$B "$d" $OUT/$v/$n.ppm $a > $OUT/$v/$n.txt || echo "failed: $n"
	done
	echo "== ours against $v"
	python3 $S/ppmdiff.py $OURS $OUT/$v > $OUT/$v.txt
	sed -n '/^$/,$p' $OUT/$v.txt | grep .
done
echo "== ours against mame_point_sort: no match within a pixel"
python3 $T/nearmatch.py $OURS $OUT/mame_point_sort 40 $OUT/unmatched | tee $OUT/unmatched.txt
echo "== MAME's own pictures: bilinear where asked against one texel (both sorted)"
python3 $S/ppmdiff.py $OUT/mame_point_sort $OUT/mame_sort > $OUT/bilinear.txt
sed -n '/^$/,$p' $OUT/bilinear.txt | grep .
