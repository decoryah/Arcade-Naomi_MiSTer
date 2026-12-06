#!/bin/bash
# build.sh [mame-pvr2 dir]: builds mameref in ~/build_naomi/mameref (WSL). It needs MAME's powervr2.cpp and powervr2.h
# (src/mame/sega/ in MAME's tree), by default in ref/mame-pvr2 beside this repository. The renderer's functions
# are cut out of powervr2.cpp by name: the tables, blends and texture readers; the stream parser; the rasteriser;
# the parameter table. The rest of the file (registers, timers, DMA, frame buffer, device set-up) is left out.
set -e
T=/mnt/c/repos/naomi-mister/mister/tools/mameref
M=${1:-/mnt/c/repos/atomiswave-mister/ref/mame-pvr2}
B=~/build_naomi/mameref
mkdir -p $B
cut_range() {   # from the line that starts with $1 up to the line before the one that starts with $2
	awk -v a="$1" -v b="$2" 'index($0, a) == 1 { on = 1 } index($0, b) == 1 { on = 0 } on' $M/powervr2.cpp
}
{
	cut_range 'const int powervr2_device::pvr_parconfseq' 'uint32_t powervr2_device::id_r()'
	cut_range 'void powervr2_device::process_ta_fifo()' 'void powervr2_device::ta_fifo_poly_w'
	cut_range 'uint32_t powervr2_device::dilate0' 'inline void powervr2_device::fb_write_byte'
	cut_range 'void powervr2_device::pvr_build_parameterconfig()' 'TIMER_CALLBACK_MEMBER(powervr2_device::vbin)'
} > $B/pvr2_cut.inc
wc -l < $B/pvr2_cut.inc
g++ -O2 -std=c++17 -w -I$T -I$M -I$B -o $B/mameref $T/mameref.cpp
ls -la $B/mameref
