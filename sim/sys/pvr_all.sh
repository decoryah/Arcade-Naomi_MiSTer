#!/bin/bash
# pvr_all.sh: every frame dump (~/awprof/dumps, dumps_ab; $DUMPS: other folders) through the PowerVR2 glue bench
# (tb_pvr.cpp) against the tile core bench's picture (~/build_naomi/aw2d_new/Vaw2d_core -dump -ta); every other frame
# through the CPU's path, the rest through CH2, the DDR3 port busy 15% with a 30-clock read delay. One line per frame in
# $OUT (default /tmp/pvr_all.txt); the pictures pass through $T (default /tmp/pvr_all).
C=${C:-~/build_naomi/aw2d_new/Vaw2d_core}
P=${P:-~/build_naomi/pvr/obj/Vtb_pvr_top}
OUT=${OUT:-/tmp/pvr_all.txt}
T=${T:-/tmp/pvr_all}
DUMPS=${DUMPS:-$HOME/awprof/dumps $HOME/awprof/dumps_ab}
mkdir -p $T
: > $OUT
one() {
	d=$1; f=$(basename $d .bin)
	n=$(echo -n "$f" | cksum | cut -d' ' -f1)
	a=""; [ $((n % 2)) = 1 ] && a="-cpu"
	$C -dump "$d" -ta -ppm $T/$f.ref.ppm -quiet > /dev/null 2>&1
	r=$($P "$d" $T/$f.ppm -ref $T/$f.ref.ppm $a -busy 15 -lat 30 2>&1 | tail -1)
	echo "$f $r" > $T/$f.line     # one file a dump: appends from parallel jobs to one file on /mnt/e lost a line (2026-12-26)
	rm -f $T/$f.ref.ppm $T/$f.ppm
}
export -f one
export C P OUT T
for D in $DUMPS; do ls $D/*.dump*.bin 2>/dev/null; done | xargs -P ${JOBS:-6} -I{} bash -c 'one {}'
cat $T/*.line > $OUT 2>/dev/null; rm -f $T/*.line
echo "frames: $(wc -l < $OUT), with 0 pixels differ: $(grep -c 'against the reference: 0 pixels differ' $OUT)"
