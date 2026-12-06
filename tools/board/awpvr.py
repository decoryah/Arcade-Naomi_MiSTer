#!/usr/bin/env python3
# awpvr.py [n]: per field from the register log's records FFFF11..FFFF15 (rtl/aw_sys.sv's debug build): the renderer's
# state at the vertical blank (holly_pvr dbg: drawings started, drawings that ran past a blank, the last drawing's
# clocks, the TA words of the last picture, words dropped, the buffers shown / waiting / with finished lists, the flags
# have_shown, have_pend, building, rendering, the STARTRENDER state) and the texture copy's (vram_snap: state, owed,
# something marked, the block looked at), plus STARTRENDERs logged in the field. The last n fields (default 40).
import sys
ST = ['IDLE', 'SCAN', 'TEST', 'RD', 'RDW', 'WR', '?6', '?7']
cur = {}; rend = 0; out = []
for l in sys.stdin:
    f = l.split()
    if len(f) < 4: continue
    a = int(f[2], 16); d = int(f[3], 16)
    if a == 0x5F8014 and f[1] == 'W': rend += 1
    if 0xFFFF11 <= a <= 0xFFFF15:
        cur[a] = d
        if a == 0xFFFF15:
            if len(cur) == 5:
                w = (cur[0xFFFF11] << 96) | (cur[0xFFFF12] << 64) | (cur[0xFFFF13] << 32) | cur[0xFFFF14]
                out.append((f[0], w, cur[0xFFFF15], rend))
            cur = {}; rend = 0
n = int(sys.argv[1]) if len(sys.argv) > 1 else 40
print('fld drawn late  rclk_last  words dropped shown pend ready hs hp bld rend tst | snap owed any   idx | SR')
for fl, w, s, r in out[-n:]:
    b = lambda hi, lo: (w >> lo) & ((1 << (hi - lo + 1)) - 1)
    print('%3s %5d %4d %10d %6d %7d %5d %4d  %04d  %d  %d   %d    %d %3d | %-4s   %d   %d %5d | %d' % (
        fl, b(127, 120), b(119, 112), b(111, 88), b(87, 64), b(63, 48), b(45, 44), b(41, 40),
        int(bin(b(39, 36))[2:]), b(35, 35), b(34, 34), b(33, 33), b(32, 32), b(31, 28),
        ST[(s >> 21) & 7], (s >> 20) & 1, (s >> 19) & 1, s & 0xFFFF, r))
