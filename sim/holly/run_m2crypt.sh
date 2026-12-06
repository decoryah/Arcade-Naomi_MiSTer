#!/bin/bash
# run_m2crypt.sh [tests] [words]: build and run tb_m2crypt.cpp (rtl/m2crypt.sv against Flycast's decrypt.cpp from the
# local checkout, FLYCAST, default ~/awprof/flycast) in ~/build_naomi/m2crypt.
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
F=${FLYCAST:-~/awprof/flycast}
B=${BDIR:-~/build_naomi/m2crypt}
mkdir -p $B
cp $F/core/hw/naomi/decrypt.cpp $B/fc_decrypt.cpp      # (a copy: its own directory's naomi_cart.h would win over the stub)
verilator --cc --exe --build -j 0 -O2 --sv -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -I$R --top-module m2crypt --public-flat-rw -Mdir $B/obj \
	-CFLAGS -I$S/m2stub -CFLAGS -O2 $R/m2crypt.sv $S/tb_m2crypt.cpp $B/fc_decrypt.cpp > $B/build.log 2>&1 || { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
$B/obj/Vm2crypt "$@"
