#!/bin/bash
# run_ncart.sh [operations per image] [images]: build and run tb_ncart.cpp (rtl/naomi_cart.sv with rtl/m2crypt.sv behind
# rtl/aw2d_ddrarb.sv, the NAOMI build's memory map) against Flycast's model and its decrypt.cpp from the local checkout
# (FLYCAST, default ~/awprof/flycast) in ~/build_naomi/ncart.
export PATH=~/tools/oss-cad-suite/bin:$PATH
S=$(cd "$(dirname "$0")" && pwd)
R=$S/../../rtl
F=${FLYCAST:-~/awprof/flycast}
B=${BDIR:-~/build_naomi/ncart}
mkdir -p $B
# (a copy of decrypt.cpp: next to the original, Flycast's own naomi_cart.h would win over the stub)
cp $F/core/hw/naomi/decrypt.cpp $B/fc_decrypt.cpp
verilator --cc --exe --build -j 0 -O2 --sv +define+NAOMI -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -I$R --top-module tb_ncart_top --public-flat-rw \
	-Mdir $B/obj -CFLAGS -I$S/../common -CFLAGS -I$S/m2stub -CFLAGS -O2 $R/aw_pkg.sv $R/x76f100.sv $R/m2crypt.sv \
	$R/naomi_cart.sv $R/aw2d_ddrarb.sv $S/tb_ncart_top.sv $S/tb_ncart.cpp $B/fc_decrypt.cpp > $B/build.log 2>&1 \
	|| { grep -E "%Error|error:" -A3 $B/build.log | head -40; exit 1; }
$B/obj/Vtb_ncart_top "$@"
