import sys, struct, collections, importlib.util
# pair3.py trace [n]: like pair2.py, for pairing rules of our own: a second lane that runs only MT and EX instructions
# (simple, one-clock integer operations) beside a first that is anything but CO. With and without EX+EX (two ALUs).
spec = importlib.util.spec_from_file_location('p2', 'pair2.py')
src = open('pair2.py').read()
cut = src.index("f = open(sys.argv[1], 'rb')")
ns = {}
exec(src[:cut].replace("from pair import info as rw", "from pairinfo import info as rw"), ns)
group, regs = ns['group'], ns['regs']
f = open(sys.argv[1], 'rb')
u = lambda: struct.unpack('<I', f.read(4))[0]
assert u() == 0x31535741
n = u(); f.seek(n, 1); n = u(); f.seek(n, 1); n = u(); f.seek(4 * n, 1)
lim = int(sys.argv[2]) if len(sys.argv) > 2 else 1 << 40
ins = []
while len(ins) < lim:
    t = f.read(1)
    if not t: break
    if t == b'S':
        d = struct.unpack('<25I', f.read(100)); ins.append((d[0], d[1] & 0xFFFF))
    elif t == b'X': f.seek(8, 1)
    elif t in b'RW': f.seek(16, 1)
    elif t in b'DE':
        a, s = struct.unpack('<2I', f.read(8)); f.seek(s, 1)
    elif t == b'I': f.seek(4, 1)
    elif t == b'U': f.seek(768, 1)
    elif t == b'Q': f.seek(8, 1)
cnt = collections.Counter(pc for pc, _ in ins); mx = max(cnt.values())
hot = {pc for pc, c in cnt.items() if c * 2 >= mx}
def run(ok):
    pairs = total = i = 0; N = len(ins)
    while i < N:
        pc, op = ins[i]
        if pc in hot: i += 1; continue
        total += 1
        if i + 1 < N and ins[i + 1][0] not in hot:
            pc2, op2 = ins[i + 1]; g1, g2 = group(op), group(op2)
            seq = pc2 == pc + 2 or g1 == 'BR'
            if seq and ok(g1, g2):
                R1, W1 = regs(op); R2, W2 = regs(op2)
                if not (W1 & R2) and not (W1 & W2 - {'T'}):
                    pairs += 1; total += 1; i += 2; continue
        i += 1
    return pairs, total
for name, ok in (('the SH-4\'s own rules', lambda a, b: (a, b) in ns['ALLOW']),
                 ('second MT/EX, first not CO', lambda a, b: b in ('MT', 'EX') and a != 'CO' and not (a == 'EX' and b == 'EX')),
                 ('second MT/EX, first not CO, EX+EX too', lambda a, b: b in ('MT', 'EX') and a != 'CO'),
                 ('  + second may be a branch after MT/EX', lambda a, b: (b in ('MT', 'EX') and a != 'CO') or (b == 'BR' and a in ('MT', 'EX'))),
                 ('  + second may be LS after MT/EX/BR (one memory port)', lambda a, b: (b in ('MT', 'EX') and a != 'CO') or (b == 'BR' and a in ('MT', 'EX')) or (b == 'LS' and a in ('MT', 'EX', 'BR')))):
    p, t = run(ok)
    print('%-55s issue clocks x%.3f' % (name, (t - p) / t))
