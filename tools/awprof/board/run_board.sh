#!/bin/bash
# Time Flycast's SH-4 recompiler on the DE10-Nano's own ARM, with rendering off.
# Run on the board from the package folder (see README.md in tools/awprof, "Timing on the board"):
#   ./run_board.sh [frames] [attract_frames] [game ...]
#   CLOCKS="200 100" ./run_board.sh ...     emulated SH-4 clocks in MHz, one run per clock (this is the default)
# Needs roms/<game>.zip and roms/awbios.zip (MAME sets). Writes results/<game>_<clock>.times.csv,
# results/<game>_<clock>.log and one line per run to results/summary.txt.
#
# Why two clocks: most of what the emulator executes at 200 MHz is the game's idle wait loop. At
# half the clock the game does the same work per frame and half the waiting, so the two times
# together give the cost of the real work alone (boardtimes.py on the PC does the arithmetic).
cd "$(dirname "$0")" || exit 1
FRAMES=${1:-4200}
ATTRACT=${2:-1200}
shift 2 2>/dev/null
GAMES="$*"
CLOCKS=${CLOCKS:-200 100}
if [ -z "$GAMES" ]; then
	for z in roms/*.zip; do
		g=$(basename "$z" .zip)
		[ "$g" = awbios ] || GAMES="$GAMES $g"
	done
fi
if [ ! -f roms/awbios.zip ]; then
	echo "roms/awbios.zip is missing"
	exit 1
fi
mkdir -p results sys/dc
cp -f roms/awbios.zip sys/dc/awbios.zip
chmod +x awrun lib/ld-linux-armhf.so.3 2>/dev/null

# The binaries are run with the C library they were built against (in lib/), not the board's.
RUN="./lib/ld-linux-armhf.so.3 --library-path ./lib ./awrun"
export AWPROF_DYNAREC=1
# glibc writes its own fatal messages to the terminal unless told otherwise
export LIBC_FATAL_STDERR_=1
unset AWPROF_OUT

for g in $GAMES; do
	if [ ! -f "roms/$g.zip" ]; then
		echo "$g: roms/$g.zip not found"
		continue
	fi
	for c in $CLOCKS; do
		r="results/${g}_$c"
		echo "== $g at $c MHz"
		rm -f "$r.times.csv.summary"
		# every run starts from the same empty NVRAM, so runs of one game follow the same path
		rm -rf save
		mkdir -p save
		free -m 2>/dev/null | sed -n 2p | sed 's/^/before: /' > "$r.log"
		# The cartridge (up to 320 MB) goes to a file on the SD card, not into RAM; removed afterwards.
		AWPROF_SH4_CLOCK=$c AWPROF_ROM_FILE="$PWD/romcache.bin" AWRUN_TIMES="$r.times.csv" \
			$RUN ./flycast_libretro.so "roms/$g.zip" "$FRAMES" "$ATTRACT" sys save >> "$r.log" 2>&1
		rc=$?
		rm -f romcache.bin
		if [ $rc -eq 137 ]; then
			# killed: most likely by the kernel for lack of memory; keep its message
			dmesg 2>/dev/null | grep -i -E "out of memory|killed process|oom" | tail -n 3 >> "$r.log"
			echo "killed (out of memory?)" >> "$r.log"
		fi
		if [ -f "$r.times.csv.summary" ]; then
			line="$g clock=$c $(cat "$r.times.csv.summary")"
		else
			line="$g clock=$c FAILED exit=$rc ($(tail -n 2 "$r.log" | tr '\n' ' '))"
		fi
		echo "$line"
		grep -v "^$g clock=$c " results/summary.txt 2>/dev/null > results/summary.tmp
		echo "$line" >> results/summary.tmp
		mv results/summary.tmp results/summary.txt
	done
done
echo
echo "Done. Results are in $(pwd)/results/ (summary.txt and the *.times.csv files)"
