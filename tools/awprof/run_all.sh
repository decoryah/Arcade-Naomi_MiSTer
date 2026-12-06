#!/bin/bash
# Profile Atomiswave games with the awprof Flycast core.
# usage: run_all.sh <frames> <attract_frames> <parallel_jobs> [game ...]
# env: OUT=<results dir, default results>, TILE_EVERY=<n> (PowerVR2 tile model on every n-th render, 0 = off)
# Expects ~/awprof/{awrun,build/flycast_libretro.so,roms/,sys/dc/awbios.zip}
set -u
FRAMES=${1:-7200}
ATTRACT=${2:-3600}
JOBS=${3:-6}
shift 3 || true
GAMES="$*"
if [ -z "$GAMES" ]; then
	GAMES="anmlbskt basschal blokpong claychal demofist dirtypig dolphin fotns ftspeed ggisuka ggx15 \
kofnw kofxi kov7sprt maxspeed mslug6 ngbc rangrmsn rumblef rumblef2 salmankt samsptk sprtshot \
sushibar vfurlong waidrive xtrmhnt2 xtrmhunt"
fi
OUT=${OUT:-results}
TILE_EVERY=${TILE_EVERY:-0}
cd ~/awprof || exit 1
mkdir -p "$OUT"
export FRAMES ATTRACT OUT TILE_EVERY
run_one() {
	g=$1
	start=$(date +%s)
	AWPROF_OUT=$OUT/$g AWPROF_SNAP_EVERY=600 AWPROF_TILE_EVERY=$TILE_EVERY timeout 4h ./awrun build/flycast_libretro.so roms/$g.zip "$FRAMES" "$ATTRACT" sys save \
		> $OUT/$g.log 2>&1
	rc=$?
	echo "$g exit=$rc time=$(( $(date +%s) - start ))s"
}
export -f run_one
printf '%s\n' $GAMES | xargs -P "$JOBS" -I{} bash -c 'run_one {}'
echo ALL DONE
