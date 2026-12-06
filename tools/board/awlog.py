#!/usr/bin/env python3
# awlog.py [n]: the last n records (default the whole ring) of the core's register log (rtl/dbg_log.sv), oldest first:
# field (7 bits), R/W, address, data
import mmap, os, struct, sys
BASE = 0x39C00000; RING = 1 << 17
fd = os.open('/dev/mem', os.O_RDONLY | os.O_SYNC)
m = mmap.mmap(fd, 8 * (RING + 1), mmap.MAP_SHARED, mmap.PROT_READ, offset=BASE)
c0 = struct.unpack_from('<Q', m, 0)[0]
buf = bytes(m[8:8 * (RING + 1)])
c1 = struct.unpack_from('<Q', m, 0)[0]
cnt = c0 & 0xFFFFFFFF
n = min(int(sys.argv[1]) if len(sys.argv) > 1 else RING, RING - ((c1 - c0) & 0xFFFFFFFF) - 64, cnt)
sys.stderr.write('count %d, lost %d, moved %d while reading\n' % (cnt, c0 >> 63, (c1 - c0) & 0xFFFFFFFF))
for k in range(cnt - n, cnt):
    r = struct.unpack_from('<Q', buf, 8 * (k % RING))[0]
    print('%3d %s %06X %08X' % (r >> 57, 'W' if (r >> 56) & 1 else 'R', (r >> 32) & 0xFFFFFF, r & 0xFFFFFFFF))
