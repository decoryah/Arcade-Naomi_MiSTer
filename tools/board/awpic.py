#!/usr/bin/env python3
# awpic.py [-f file] [-raw] [-from s] [-to s]: the picture timing build's log (NAOMI_DBGPIC, rtl/pic_log.sv), a line a
# picture (from one STARTRENDER to the next), then the sums over them. Reads the ring from /dev/mem on the board, or a
# copy of it (-f: 8 * (2^17 + 1) bytes from byte 0x39C00000, as sim/sys/tb_aw.cpp's AW_DBGRING writes it). -raw: the
# records as they are; -from / -to: only the pictures from / to that many seconds after the first record.
# Columns (ms unless said; "-" where the event was not seen in the picture):
#   t       its STARTRENDER, seconds after the first record      ms    to the next STARTRENDER
#   vbl     vblank-in lines the scan-out reached meanwhile       ela   of that time vblank-in waited (elastic)
#   send    the next scene: its TA_LIST_INIT to its last end of list at the input (the CPU sending it)
#   lag     that end of list to the lists built (the list builder behind the CPU)
#   swap    STARTRENDER to the picture shown (the blank it swaps in at)
#   draw    its first field's drawing, start to done             rdone STARTRENDER to render done raised
#   MHz     the CPU's clock as counted                           CPI   its clocks an instruction
#   main ta rest    % of its clocks its bus waited for main RAM, the TA's area, the rest
#   full hand lbq   ms the TA's input waited on a full FIFO, on a picture's hand-off; words waited at the list builder
#   ddra ddrb       ms the CPU bus's DDR3 reads waited for the arbiter, for their first beat
#   (a log with the three later counters, FFFF6A-6C:)
#   wr bk           % of the CPU's clocks its bus waited for main RAM on a write; while a miss's lines read ahead arrived
#   miss            the second-level cache's misses (thousands)         c/m   main RAM's wait clocks a miss
import bisect, mmap, os, signal, struct, sys
if hasattr(signal, "SIGPIPE"): signal.signal(signal.SIGPIPE, signal.SIG_DFL)    # (Windows has none)

SYS_HZ = 81.0e6
BASE = 0x39C00000; RING = 1 << 17
args = sys.argv[1:]
def opt(name, default=None):
    if name in args:
        i = args.index(name); v = args[i + 1]; del args[i:i + 2]; return v
    return default
fname = opt('-f'); t_from = float(opt('-from', '-1e9')); t_to = float(opt('-to', '1e9'))
raw = '-raw' in args
if fname:
    buf = open(fname, 'rb').read()
    c0 = c1 = struct.unpack_from('<Q', buf, 0)[0]
    buf = buf[8:]
else:
    fd = os.open('/dev/mem', os.O_RDONLY | os.O_SYNC)
    m = mmap.mmap(fd, 8 * (RING + 1), mmap.MAP_SHARED, mmap.PROT_READ, offset=BASE)
    c0 = struct.unpack_from('<Q', m, 0)[0]
    buf = bytes(m[8:8 * (RING + 1)])
    c1 = struct.unpack_from('<Q', m, 0)[0]
cnt = c0 & 0xFFFFFFFF
n = min(RING - ((c1 - c0) & 0xFFFFFFFF) - 64, cnt)
sys.stderr.write('count %d, lost %d, moved %d while reading; %d records read\n' % (cnt, c0 >> 63, (c1 - c0) & 0xFFFFFFFF, n))

NAMES = {0x40: 'STARTRENDER', 0x41: 'TA_LIST_INIT', 0x42: 'lists built', 0x43: 'draw start', 0x44: 'draw start (texture)',
         0x45: 'draw done', 0x46: 'draw done (texture)', 0x47: 'vblank-in line', 0x48: 'vblank-in raised',
         0x49: 'render done', 0x4A: 'shown'}
LISTS = ['opaque', 'opaque modifiers', 'translucent', 'translucent modifiers', 'punch-through']
for l in range(5):
    NAMES[0x50 + l] = 'end of list in: ' + LISTS[l]
    NAMES[0x58 + l] = 'end of list built: ' + LISTS[l]
CNT = ['cpu clocks', 'instructions', 'wait main', 'wait ta', 'wait rest', 'ta full', 'hand-off', 'lb queue', 'ddr arbiter', 'ddr beat',
       'wait main write', 'wait main ahead', 'l2 misses']

# the records: (time in system clocks, unwrapped; code) for events, counters by STARTRENDER
evs = []; groups = []; cur = None
t32 = None; t64 = 0
for k in range(cnt - n, cnt):
    r = struct.unpack_from('<Q', buf, 8 * (k % RING))[0]
    a = (r >> 32) & 0xFFFFFF; d = r & 0xFFFFFFFF
    if a >> 8 != 0xFFFF:
        continue
    c = a & 0xFF
    if 0x60 <= c <= 0x6C:
        if raw: print('%3d   counter %-12s %10d' % (r >> 57, CNT[c - 0x60], d))
        if c == 0x60:
            cur = [None] * 13; groups.append((t64, cur))
        if cur is not None: cur[c - 0x60] = d
        continue
    if t32 is not None: t64 += (d - t32) & 0xFFFFFFFF
    t32 = d
    evs.append((t64, c))
    if raw: print('%3d %12.3f ms  %s' % (r >> 57, t64 / SYS_HZ * 1e3, NAMES.get(c, '%02X' % c)))
if raw or not evs:
    sys.exit(0)

def ms(dt): return dt / SYS_HZ * 1e3
times = [t for t, c in evs]
by = {}
for t, c in evs: by.setdefault(c, []).append(t)
def first(codes, t, before=None):
    # the first time at or after t of an event with one of these codes (before `before`), else None
    best = None
    for c in codes:
        l = by.get(c, [])
        j = bisect.bisect_left(l, t)
        if j < len(l) and (best is None or l[j] < best): best = l[j]
    return best if best is not None and (before is None or best < before) else None
srs = by.get(0x40, [])
# a counter group belongs to the STARTRENDER logged just before it
gfor = {}
for tg, g in groups:
    j = bisect.bisect_right(srs, tg) - 1
    if j >= 0 and None not in g[:10]: gfor[srs[j]] = g
t0 = evs[0][0]
ext = any(g[10] is not None for _, g in groups)       # a log with FFFF6A-6C
print(('%9s %6s %3s %5s %6s %6s %5s %6s %6s %6s %5s %5s %5s %5s %6s %6s %6s %6s %6s' % ('t', 'ms', 'vbl', 'ela', 'send', 'lag',
      'swap', 'draw', 'rdone', 'MHz', 'CPI', 'main', 'ta', 'rest', 'full', 'hand', 'lbq', 'ddra', 'ddrb')) +
      (' %5s %5s %6s %5s' % ('wr', 'bk', 'miss', 'c/m') if ext else ''))
tot = {'ms': 0.0, 'n': 0, 'cc': 0, 'ins': 0, 'w': [0, 0, 0], 's': [0] * 5, 'x': [0, 0, 0], 'xn': 0, 'ela': 0.0, 'draw': [], 'send': [],
       'lag': []}
ei = 0
for i in range(len(srs) - 1):
    s, s2 = srs[i], srs[i + 1]
    if not (t_from <= (s - t0) / SYS_HZ <= t_to): continue
    inp = evs[bisect.bisect_left(times, s):bisect.bisect_left(times, s2)]
    vbl = [t for t, c in inp if c == 0x47]
    # the elastic wait: each vblank-in line to the next vblank-in raised
    ela = 0.0
    for v in vbl:
        nx = first([0x48], v, s2)
        if nx is not None: ela += ms(nx - v)
    li = [t for t, c in inp if c == 0x41]
    eol_in = [t for t, c in inp if 0x50 <= c <= 0x54]
    send = ms(eol_in[-1] - li[0]) if li and eol_in and eol_in[-1] > li[0] else None
    lag = None
    if eol_in:
        b = first([0x42], eol_in[-1])
        if b is not None: lag = ms(b - eol_in[-1])
    sw = first([0x4A], s)
    swap = ms(sw - s) if sw is not None else None
    draw = None
    if sw is not None:
        ds = first([0x43], sw)
        dd = first([0x45], ds) if ds is not None else None
        if dd is not None: draw = ms(dd - ds)
    rd = first([0x49], s, s2)
    rdone = ms(rd - s) if rd is not None else None
    f = lambda v, w=6, p=1: ('%*.*f' % (w, p, v)) if v is not None else '%*s' % (w, '-')
    g, g2 = gfor.get(s), gfor.get(s2)
    if g and g2:
        dv = [(g2[j] - g[j]) & 0xFFFFFFFF for j in range(10)]
        mhz = dv[0] / ((s2 - s) / SYS_HZ) / 1e6
        cpi = dv[0] / dv[1] if dv[1] else None
        wp = [100.0 * dv[2 + j] / dv[0] if dv[0] else 0 for j in range(3)]
        sm = [ms(dv[5 + j]) for j in range(5)]
        tot['cc'] += dv[0]; tot['ins'] += dv[1]
        for j in range(3): tot['w'][j] += dv[2 + j]
        for j in range(5): tot['s'][j] += dv[5 + j]
        cs = '%6.1f %5s %5.1f %5.1f %5.1f %6.2f %6.2f %6.2f %6.2f %6.2f' % ((mhz, f(cpi, 5, 2)) + tuple(wp) + tuple(sm))
        if g[10] is not None and g2[10] is not None:
            dx = [(g2[10 + j] - g[10 + j]) & 0xFFFFFFFF for j in range(3)]
            for j in range(3): tot['x'][j] += dx[j]
            tot['xn'] += dv[0]
            cs += ' %5.1f %5.1f %6.1f %5s' % (100.0 * dx[0] / dv[0] if dv[0] else 0, 100.0 * dx[1] / dv[0] if dv[0] else 0,
                                             dx[2] / 1e3, f(dv[2] / dx[2] if dx[2] else None, 5, 0))
    else:
        cs = '(no counters)'
    tot['ms'] += ms(s2 - s); tot['n'] += 1; tot['ela'] += ela
    for k, v in (('draw', draw), ('send', send), ('lag', lag)):
        if v is not None: tot[k].append(v)
    print('%9.3f %6.1f %3d %5.1f %s %s %5s %s %s %s' % ((s - t0) / SYS_HZ, ms(s2 - s), len(vbl), ela, f(send), f(lag),
          f(swap, 5), f(draw), f(rdone), cs))
if tot['n']:
    avg = lambda l: sum(l) / len(l) if l else 0.0
    print('%d pictures, %.1f ms each (%.2f a second); elastic wait %.1f ms a picture; send %.1f, lag %.1f, draw %.1f ms on average'
          % (tot['n'], tot['ms'] / tot['n'], 1e3 * tot['n'] / tot['ms'], tot['ela'] / tot['n'], avg(tot['send']), avg(tot['lag']),
             avg(tot['draw'])))
    if tot['cc']:
        print('CPU: %.2f clocks an instruction; its bus waited %.1f%% of its clocks for main RAM, %.1f%% for the TA, %.1f%% for the rest'
              % ((tot['cc'] / tot['ins'] if tot['ins'] else 0,) + tuple(100.0 * w / tot['cc'] for w in tot['w'])))
        if tot['xn']:
            print('main RAM: %.1f%% of the CPU\'s clocks waiting on a write, %.1f%% while a miss\'s lines read ahead arrived; '
                  '%.0f second-level misses a picture, %.0f wait clocks a miss'
                  % (100.0 * tot['x'][0] / tot['xn'], 100.0 * tot['x'][1] / tot['xn'], tot['x'][2] / tot['n'],
                     tot['w'][0] / tot['x'][2] if tot['x'][2] else 0))
        print('system: a picture waited %.2f ms on a full TA FIFO, %.2f on a hand-off, %.2f with words at the list builder; '
              'the CPU\'s DDR3 reads %.2f ms for the arbiter, %.2f for their first beat'
              % tuple(ms(v) / tot['n'] for v in tot['s']))
