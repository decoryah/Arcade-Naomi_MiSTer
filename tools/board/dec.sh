#!/bin/bash
# dec.sh <dir>: the Diagnostics rows of each screenshot in work/board6/<dir>, one line a shot
D=${AWB:-/c/repos/atomiswave-mister/work/board6}; i=0; L=""
for f in $D/$1/*.png; do n=$(printf "%03d" $i); ffmpeg -v error -y -i "$f" -f rawvideo -pix_fmt rgb24 $D/rgbtmp/$n.rgb; L="$L rgbtmp/$n.rgb"; i=$((i+1)); done
MSYS_NO_PATHCONV=1 wsl bash -c "cd /mnt${AWB:-/c/repos/atomiswave-mister/work/board6} && python3 -I diag.py $L"
