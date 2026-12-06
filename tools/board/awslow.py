#!/usr/bin/env python3
# awslow.py [idle_lo-idle_hi ...] < log: what limits a stretch of a game, field by field, from the debug build's register
# log (awlog.py's output): the CPU's work (instructions, clocks an instruction, and of the 32 PC samples a field how many
# were outside the game's idle loop: give its address range(s), hex, else the most sampled 64-byte block is taken), the
# STARTRENDERs the game made, and the renderer (drawings started that field, the last drawing's clocks against a field's
# 1,351,350 at 81 MHz). A field whose samples are all busy is the CPU's limit; a drawing longer than a field is the
# renderer's. Then a summary over the stretch. Builds that log them (FFFF16, FFFF17): the ARM's memory accesses a
# field and the clocks it waited for them, as accesses and the average wait (the sound driver starved of memory).
import sys, collections
FIELD = 1351350
ranges = []
for a in sys.argv[1:]:
    lo, hi = a.split('-'); ranges.append((int(lo, 16), int(hi, 16)))
recs = []                       # per field: dict
cur = {'pcs': [], 'sr': 0}
cnt = {}; pvr = {}
for l in sys.stdin:
    f = l.split()
    if len(f) < 4: continue
    a = int(f[2], 16); d = int(f[3], 16)
    if a == 0x5F8014 and f[1] == 'W': cur['sr'] += 1
    elif a == 0xFFFF20: cur['pcs'].append(d)
    elif 0xFFFF01 <= a <= 0xFFFF10 or a in (0xFFFF16, 0xFFFF17): cnt[a] = d
    elif 0xFFFF11 <= a <= 0xFFFF15:
        pvr[a] = d
        if a == 0xFFFF15:
            cur['cnt'] = dict(cnt); cur['pvr'] = dict(pvr); cur['fid'] = f[0]
            recs.append(cur); cur = {'pcs': [], 'sr': 0}
if not ranges:
    blk = collections.Counter(p >> 6 for r in recs for p in r['pcs'])
    if blk:
        b = blk.most_common(1)[0][0]; ranges = [(b << 6, (b << 6) + 63)]
idle = lambda p: any(lo <= p <= hi for lo, hi in ranges)
print('idle loop: ' + ', '.join('%08X-%08X' % r for r in ranges))
arm = any(0xFFFF16 in r['cnt'] for r in recs if 'cnt' in r)
print(' fld   instr  CPI busy/smp  SR drawn  draw_clk  (field %d)%s' % (FIELD, '   ARM acc wait' if arm else ''))
prev = None; tot = collections.Counter()
for r in recs:
    c, p = r['cnt'], r['pvr']
    if prev is None or 0xFFFF01 not in c or 0xFFFF01 not in prev['cnt']: prev = r; continue
    clk = (c[0xFFFF01] - prev['cnt'][0xFFFF01]) & 0xFFFFFFFF
    ins = (c[0xFFFF02] - prev['cnt'][0xFFFF02]) & 0xFFFFFFFF
    drawn = ((p[0xFFFF11] >> 24) - (prev['pvr'][0xFFFF11] >> 24)) & 0xFF
    rclk = ((p[0xFFFF11] & 0xFFFF) << 8) | (p[0xFFFF12] >> 24)
    busy = sum(1 for x in r['pcs'] if not idle(x)); n = len(r['pcs'])
    a_s = ''
    if arm and 0xFFFF16 in c and 0xFFFF16 in prev['cnt']:
        acc = (c[0xFFFF16] - prev['cnt'][0xFFFF16]) & 0xFFFFFFFF
        wt = (c[0xFFFF17] - prev['cnt'][0xFFFF17]) & 0xFFFFFFFF
        a_s = '  %7d %4.1f' % (acc, wt / max(1, acc))
        tot['aacc'] += acc; tot['await'] += wt
    print('%4s %7d %4.2f  %2d/%2d   %2d  %3d  %8d%s%s' % (r['fid'], ins, clk / max(1, ins), busy, n, r['sr'], drawn, rclk,
          '  LONG' if rclk > FIELD else '', a_s))
    tot['fields'] += 1; tot['sr'] += r['sr']; tot['drawn'] += drawn
    if n and busy == n: tot['cpu_full'] += 1
    if rclk > FIELD: tot['long'] += 1
    tot['busy'] += busy; tot['smp'] += n
    prev = r
k = max(1, tot['fields'])
print('fields %d: STARTRENDERs %d (%.0f%%), drawings %d, fields with the CPU busy throughout %d (%.0f%%), CPU busy %.0f%% of '
      'samples, last drawing longer than a field %d times' % (tot['fields'], tot['sr'], 100.0 * tot['sr'] / k, tot['drawn'],
      tot['cpu_full'], 100.0 * tot['cpu_full'] / k, 100.0 * tot['busy'] / max(1, tot['smp']), tot['long']) +
      (', ARM %d accesses a field waiting %.1f clocks each' % (tot['aacc'] / k, tot['await'] / max(1, tot['aacc']))
       if arm else ''))
