import sys, collections
# reg.py pcout [idle ranges lo-hi ...]: clocks by code region; idle = given ranges (hex), or auto: runs retired
# about as often as the commonest count among long runs
rows = []
hdr = None
for l in open(sys.argv[1]):
    if l[0] == '#': hdr = l[1:].split(); continue
    p = l.split(); rows.append((int(p[0], 16), int(p[1], 16), int(p[2]), int(p[3]), [int(x) for x in p[4:]]))
names = hdr[4:]
rows.sort()
idle = [tuple(int(x, 16) for x in a.split('-')) for a in sys.argv[2:] if '-' in a and a[0] != '-']
auto = not idle
extra = [int(a[3:]) for a in sys.argv[2:] if a.startswith('ic=')]
runs = []
for pc, op, n, c, s in rows:
    if n == 0: continue
    if runs and pc - runs[-1][1] <= 8 and abs(n - runs[-1][3]) <= max(3, n // 50): runs[-1][1] = pc; runs[-1][2] += n; runs[-1][4] += 1
    else: runs.append([pc, pc, n, n, 1])
if auto:
    # the idle cycle's iteration count: the count carrying the most instructions among counts of at least 300
    by = collections.Counter()
    for r in runs:
        if r[3] >= 300: by[r[3] // 8] += r[2]
    if by:
        k = by.most_common(1)[0][0]; it = k * 8
        mx = max(r[3] for r in runs)
        for r in runs:
            if abs(r[3] - it) <= max(16, it // 20) or (r[3] > it * 4 and r[3] * 2 >= mx) or (r[3] >= it * 14 and r[3] <= it * 18):
                idle.append((r[0], r[1]))
        print('auto idle: iteration count about', it, 'regions', len(idle))
for it in extra:
    for r in runs:
        if abs(r[3] - it) <= max(16, it // 20) and (r[0], r[1]) not in idle: idle.append((r[0], r[1]))
def isidle(pc): return any(lo <= pc <= hi for lo, hi in idle)
T = [[0, 0, [0] * len(names)], [0, 0, [0] * len(names)]]
for pc, op, n, c, s in rows:
    t = T[1 if isidle(pc) else 0]
    t[0] += n; t[1] += c
    for i, x in enumerate(s): t[2][i] += x
for nm, t in (('work', T[0]), ('idle', T[1])):
    tot = sum(t[2])
    print('%s: %d instructions, %d clocks (%.2f each)' % (nm, t[0], tot, tot / max(1, t[0])))
    for i, x in enumerate(t[2]):
        if x * 200 >= tot: print('    %-38s %9d %5.1f%%' % (names[i], x, 100.0 * x / max(1, tot)))
if '-top' in sys.argv:
    w = [r for r in runs if not isidle(r[0])]
    print('work regions by instructions:')
    for r in sorted(w, key=lambda r: -r[2])[:25]: print('  %08X-%08X %4d addrs x ~%-6d = %7d' % (r[0], r[1], r[4], r[3], r[2]))
if '-lu' in sys.argv:
    # the load-use waits by the kind of load before the waiting instruction (the instruction at pc - 2)
    def kind(op):
        h, l = op >> 12, op & 15
        if h == 0xD or h == 0x9: return '@(disp,PC)'
        if h == 6 and l in (0, 1, 2): return '@Rm'
        if h == 6 and l in (4, 5, 6): return '@Rm+'
        if h == 5 or (op >> 8) in (0x84, 0x85): return '@(disp,Rm)'
        if h == 0 and l in (0xC, 0xD, 0xE): return '@(R0,Rm)'
        if (op >> 8) in (0xC4, 0xC5, 0xC6): return '@(disp,GBR)'
        if h == 0xF and l in (6, 8, 9): return 'FMOV load'
        if h == 4 and l in (6, 7): return 'LDS/LDC @Rm+'
        return 'other'
    ops = {pc: op for pc, op, n, c, s in rows}
    k = names.index('load-use_(EX)')
    by = collections.Counter()
    for pc, op, n, c, s in rows:
        if s[k] and not isidle(pc): by[kind(ops.get(pc - 2, 0))] += s[k]
    print('load-use waits in the work, by the load before:')
    for a, b in by.most_common(): print('    %-14s %8d' % (a, b))
if '-br' in sys.argv:
    # the empty clocks after branches (IF/ID empty, not the caches') by the instruction they are charged to and the one before
    def bk(op):
        h, l = op >> 12, op & 0xFF
        if op == 0x000B: return 'RTS'
        if h == 4 and l == 0x0B: return 'JSR'
        if h == 4 and l == 0x2B: return 'JMP'
        if h == 0xB: return 'BSR'
        if h == 0xA: return 'BRA'
        if h == 0 and l in (0x03, 0x23): return 'BSRF/BRAF'
        if (op >> 8) in (0x89, 0x8B): return 'BT/BF'
        if (op >> 8) in (0x8D, 0x8F): return 'BT/S BF/S'
        if op == 0x002B: return 'RTE'
        return 'other'
    ops = {pc: op for pc, op, n, c, s in rows}
    k = names.index('IF/ID_empty')
    by = collections.Counter(); by1 = collections.Counter(); cnt = collections.Counter()
    for pc, op, n, c, s in rows:
        if isidle(pc): continue
        cnt[bk(op)] += n
        if s[k]:
            by[bk(op)] += s[k]; by1[bk(ops.get(pc - 2, 0))] += s[k]
    print('branches retired in the work:', ' '.join('%s %d' % x for x in cnt.most_common() if x[0] != 'other'))
    print('IF/ID empty clocks by the instruction charged:', ' '.join('%s %d' % x for x in by.most_common()))
    print('... by the instruction before it:', ' '.join('%s %d' % x for x in by1.most_common()))
