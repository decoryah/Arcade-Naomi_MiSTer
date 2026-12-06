#!/bin/bash
# build.sh: the MIE firmware (mie.c, crt0.S) for an ARMv3 core (aica_arm.sv LITE), into $B/mie_fw0..3.hex (one byte
# lane each, 2048 bytes). Runs in WSL with the Arm GNU toolchain (ARMGCC, default ~/tools/armgcc/...). Fails if the
# code holds an instruction aica_arm.sv does not have (halfword and signed-byte transfers, BX, SWP, coprocessor ones)
# or if it does not fit with its stack (1 KB kept free).
set -e
S=$(cd "$(dirname "$0")" && pwd)
G=${ARMGCC:-~/tools/armgcc/gcc-arm-10.3-2021.07-x86_64-arm-none-linux-gnueabihf/bin/arm-none-linux-gnueabihf}
B=${BDIR:-/tmp/naomi_mie}
mkdir -p $B
CF="-march=armv4 -marm -mfloat-abi=soft -Os -ffreestanding -fno-builtin -fno-pic -nostdlib -fno-common -Wall"
$G-gcc $CF -c $S/crt0.S -o $B/crt0.o
$G-gcc $CF -c $S/mie.c -o $B/mie.o
$G-ld -T $S/mie.ld -nostdlib $B/crt0.o $B/mie.o -o $B/mie.elf
$G-objdump -d $B/mie.elf > $B/mie.lst
C="(eq|ne|cs|cc|hs|lo|mi|pl|vs|vc|hi|ls|ge|lt|gt|le|al)?"
if grep -E "^\s+[0-9a-f]+:\s+[0-9a-f]{8}\s+(ldrh|strh|ldrsb|ldrsh|ldrd|strd|bx|blx|swp|swpb|mrc|mcr|cdp|ldc|stc|clz|umull|smull|umlal|smlal)$C\s" $B/mie.lst; then
	echo "build.sh: an instruction the core does not have" >&2; exit 1
fi
# the MIE's core is aica_arm.sv with LITE: no multiply, no MRS/MSR, no SWI, no shift by a register either
if grep -E "^\s+[0-9a-f]+:\s+[0-9a-f]{8}\s+(mul|mla|mrs|msr|svc|swi)$C\s" $B/mie.lst ||
   grep -E "^\s+[0-9a-f]+:\s+[0-9a-f]{8}\s+[a-z]+.*(lsl|lsr|asr|ror) r[0-9]+$|^\s+[0-9a-f]+:\s+[0-9a-f]{8}\s+(lsl|lsr|asr|ror)$C\s+r[0-9]+, r[0-9]+, r[0-9]+" $B/mie.lst; then
	echo "build.sh: an instruction the LITE core does not have" >&2; exit 1
fi
$G-objcopy -O binary $B/mie.elf $B/mie.bin
END=$($G-nm $B/mie.elf | awk '$3=="__bss_end"{print $1}')
echo "mie firmware: $(stat -c %s $B/mie.bin) bytes of image, used to 0x$END of 0x2000"
if [ $((16#$END)) -gt $((0x1C00)) ]; then echo "build.sh: too large" >&2; exit 1; fi
python3 - "$B/mie.bin" "$B" <<'PY'
import sys
d = open(sys.argv[1], 'rb').read()
d = d + bytes(8192 - len(d))
for lane in range(4):
    with open('%s/mie_fw%d.hex' % (sys.argv[2], lane), 'w', newline='\n') as f:
        for w in range(2048):
            f.write('%02x\n' % d[4 * w + lane])
PY
