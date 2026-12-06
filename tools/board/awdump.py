#!/usr/bin/env python3
# awdump.py <sh4 address> <bytes>: the core's main RAM as 16-bit words (little endian), read through /dev/mem
import mmap, os, sys, struct
a = int(sys.argv[1], 16) & 0x00FFFFFF; n = int(sys.argv[2], 0)
fd = os.open('/dev/mem', os.O_RDONLY | os.O_SYNC)
base = 0x38100000 + (a & ~0xFFF); off = a & 0xFFF
m = mmap.mmap(fd, ((off + n + 0xFFF) // 0x1000) * 0x1000, mmap.MAP_SHARED, mmap.PROT_READ, offset=base)
b = bytes(m[off:off + n])
for i in range(0, n, 16):
    print('%08X:' % (0x8C000000 | (a + i)), ' '.join('%04X' % struct.unpack_from('<H', b, i + j)[0] for j in range(0, min(16, n - i), 2)))
