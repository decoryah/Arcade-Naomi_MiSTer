#!/bin/bash
# seq.sh <n> <gap> <tag> [cols]: n screenshots of the running core, fetched and tiled to <tag>.png
N=$1; G=$2; T=$3; COLS=${4:-6}
D=${AWB:-/c/repos/atomiswave-mister/work/board6}
ssh -o BatchMode=yes mister "C=\$(cat /tmp/CORENAME); rm -f /media/fat/screenshots/\$C/*.png; for i in \$(seq $N); do echo screenshot > /dev/MiSTer_cmd; sleep $G; done; echo \$C" > $D/core.txt
C=$(tail -1 $D/core.txt); rm -rf $D/$T; mkdir -p $D/$T
scp -q -o BatchMode=yes "mister:/media/fat/screenshots/$C/*.png" $D/$T/
ssh -o BatchMode=yes mister "rm -f /media/fat/screenshots/$C/*.png"
cd $D/$T; i=0; for f in *.png; do mv "$f" $(printf "s%03d.png" $i); i=$((i+1)); done
R=$(( (i + COLS - 1) / COLS )); ffmpeg -v error -y -i s%03d.png -vf "tile=${COLS}x${R}" ../$T.png; echo $i
