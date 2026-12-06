import sys, struct, collections
# pair4.py trace [n]: the pairs the planned second lane could take (docs: dual issue design): lane B runs simple
# integer ops (MT/EX without DIV0S/DIV0U/DIV1, SHAD/SHLD, MOVA); the first is not CO or BR; no read of what the first
# writes, no two writes of one register or of T; when the first updates an address register (@Rm+, @-Rn), the second
# writes no GPR (one spare write lane). Variants: aligned pairs only (the first at pc % 4 == 0, the second at pc + 2)
# or any; swapped (an LS second without address update beside a lane-B first).
src = open('pair2.py').read()
ns = {}
exec(src[:src.index("f = open(sys.argv[1], 'rb')")].replace("from pair import info as rw", "from pairinfo import info as rw"), ns)
group, regs = ns['group'], ns['regs']
def laneB(op):
    if group(op) not in ('MT', 'EX'): return False
    hi = op >> 12; lo = op & 15; lo8 = op & 0xFF
    if hi == 0x3 and lo == 4: return False                        # DIV1
    if hi == 0x2 and lo == 7: return False                        # DIV0S
    if op == 0x0019: return False                                 # DIV0U
    if hi == 0x4 and lo in (0xC, 0xD): return False               # SHAD SHLD
    if hi == 0xC and ((op >> 8) & 15) == 7: return False          # MOVA
    return True
def addrupd(op):
    hi = op >> 12; lo = op & 15
    if hi == 0x6 and lo in (4, 5, 6): return True                 # @Rm+
    if hi == 0x2 and lo in (4, 5, 6): return True                 # @-Rn
    if hi == 0xF and lo in (9, 0xB): return True                  # FMOV @Rm+ / @-Rn
    if hi == 0x4 and (op & 0xF) in (6, 7, 2, 3): return True      # LDS.L/STC.L/STS.L/LDC.L forms (CO anyway)
    return False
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
def ok_pair(op, op2, swap):
    g1, g2 = group(op), group(op2)
    R1, W1 = regs(op); R2, W2 = regs(op2)
    if W1 & R2 or (W1 & W2): return False
    if not swap:
        if g1 in ('CO', 'BR') or not laneB(op2): return False
        if addrupd(op) and (W2 - {'T'}): return False
        return True
    # swapped: the first runs in lane B, the second (a load or store without address update) in lane A
    return laneB(op) and g2 == 'LS' and not addrupd(op2)
def run(aligned, swap):
    pairs = total = i = 0; N = len(ins)
    while i < N:
        pc, op = ins[i]
        if pc in hot: i += 1; continue
        total += 1
        if i + 1 < N and ins[i + 1][0] == pc + 2 and (not aligned or pc % 4 == 0):
            op2 = ins[i + 1][1]
            if ok_pair(op, op2, False) or (swap and ok_pair(op, op2, True)):
                pairs += 1; total += 1; i += 2; continue
        i += 1
    return (total - pairs) / total
for name, al, sw in (('aligned, lane B second', True, False), ('aligned, + swapped', True, True),
                     ('any alignment, lane B second', False, False), ('any alignment, + swapped', False, True)):
    print('%-32s issue clocks x%.3f' % (name, run(al, sw)))
