#!/bin/bash
# shot.sh "<mra name without .mra>" <wait s> <n shots> <gap s> <tag>: launch a game on the board, take screenshots, fetch them
M="$1"; W=${2:-45}; N=${3:-1}; G=${4:-2}; T=${5:-s}
D=${AWB:-/c/repos/atomiswave-mister/work/board6}
ssh -o BatchMode=yes mister "echo 'load_core /media/fat/_Arcade/_Manual/_Decoryah/_Atomiswave/$M.mra' > /dev/MiSTer_cmd; sleep $W; C=\$(cat /tmp/CORENAME); rm -f /media/fat/screenshots/\$C/*-screen*.png; for i in \$(seq $N); do echo screenshot > /dev/MiSTer_cmd; sleep $G; done; echo \$C" > $D/core.txt
C=$(tail -1 $D/core.txt)
mkdir -p $D/$T; scp -q -o BatchMode=yes "mister:/media/fat/screenshots/$C/*.png" $D/$T/ ; ls $D/$T | wc -l
