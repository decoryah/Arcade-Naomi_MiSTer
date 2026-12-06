#!/bin/bash
# heavy2.sh: two-frame traces (the frame before the heavy one, then it), into ~/awprof/sh4h; prints the first frame's length
cd ~/awprof || exit 1
one() {
	g=$1; f=$2
	at=$(awk -F, -v f=$f 'NR>1 && $1<f-1 {s+=$2} END{printf "%.0f", s}' results_op/$g.frames.csv)
	n1=$(awk -F, -v f=$f 'NR>1 && $1==f-1 {print $2}' results_op/$g.frames.csv)
	n2=$(awk -F, -v f=$f 'NR>1 && $1==f {print $2}' results_op/$g.frames.csv)
	t=${g}_w$f
	mkdir -p sh4h/save_$t
	AWPROF_SH4_TRACE=$at,$((n1 + n2)) AWPROF_OUT=sh4h/$t timeout 90m ./awrun build/flycast_libretro.so roms/$g.zip $((f+12)) 2400 sys sh4h/save_$t > sh4h/$t.log 2>&1
	rm -rf sh4h/save_$t
	echo "$t first $n1 second $n2 $(ls -la sh4h/$t.sh4trace.bin 2>&1 | cut -c24-40)"
	echo $n1 > sh4h/$t.first
}
export -f one
echo "${LIST:-kofxi 6143 samsptk 5023}" | xargs -P 1 -n 2 bash -c 'one $0 $1'
echo HEAVY2 DONE
