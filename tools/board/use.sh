#!/bin/bash
# use.sh <rbf file name in /media/fat/aw_hold or already in cores>: make it the only Atomiswave core in _Arcade/cores
ssh -o BatchMode=yes mister "cd /media/fat/_Arcade/cores; for f in Atomiswave_*.rbf; do [ -f \"\$f\" ] && mv \"\$f\" /media/fat/aw_hold/; done; mv /media/fat/aw_hold/$1 .; ls | grep -i atomis"
