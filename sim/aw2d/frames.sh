#!/bin/bash
# frames.sh <out dir> [bench args...]: draws every frame dump in $DUMPS (default ~/awprof/dumps) through the tile
# core's bench and writes a picture per dump. The dumps come from the profiler (../work/awprof/tool, AWPROF_DUMP_AT).
# With -ta the lists are built from the dump's raw polygon stream by the list builder's model.
set -u
OUT=$1; shift
B=${CORE:-~/build_naomi/aw2d/Vaw2d_core}
mkdir -p "$OUT"
for d in ${DUMPS:-~/awprof/dumps}/*.dump*.bin; do
	n=$(basename "$d" .bin)
	printf '%-26s ' "$n"
	$B -dump "$d" -ppm "$OUT/$n.ppm" -quiet "$@" 2>&1 | tr '\n' ' '
	echo
done
