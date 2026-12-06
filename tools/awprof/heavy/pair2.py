import sys, struct, collections
# pair2.py trace [n]: how many instructions the SH-4 itself would issue as the second of a pair, under the SH7750
# hardware manual's rules (section 8.2, tables 8.1 and 8.2): six groups MT EX BR LS FE CO; a pair is two consecutive
# instructions (the second at pc + 2, or a branch's delay slot) whose groups table 8.2 allows (MT with anything but CO;
# EX, BR, LS, FE each not with their own group; CO with nothing), the second not reading what the first writes.
# Registers: r0-r15, T, and 'F' (the FPU's registers and FPUL, as one: conservative), 'X' anything else.
sys.path.insert(0, '.')
from pair import info as rw          # the reads and writes of pair.py (integer side)

def group(op):
    n = (op >> 8) & 15; m = (op >> 4) & 15; hi = op >> 12; lo = op & 15; lo8 = op & 0xFF
    if op in (0x0009, 0x0008, 0x0018): return 'MT'                     # NOP CLRT SETT
    if hi == 0x6 and lo == 3: return 'MT'                              # MOV Rm,Rn
    if hi == 0x3 and lo in (0, 2, 3, 6, 7): return 'MT'                # CMP/EQ HS GE HI GT
    if hi == 0x2 and lo in (8, 0xC): return 'MT'                       # TST CMP/STR
    if hi == 0x4 and lo8 in (0x11, 0x15): return 'MT'                  # CMP/PZ CMP/PL
    if hi == 0x8 and n == 8: return 'MT'                               # CMP/EQ #imm,R0
    if hi == 0xC and n == 8: return 'MT'                               # TST #imm,R0
    if hi == 0x8 and n in (9, 0xB, 0xD, 0xF): return 'BR'
    if hi in (0xA, 0xB): return 'BR'
    if hi in (0x7, 0xE): return 'EX'                                   # ADD #imm, MOV #imm
    if hi == 0xC and n == 7: return 'EX'                               # MOVA
    if hi == 0xC and n in (9, 0xA, 0xB): return 'EX'                   # AND OR XOR #imm,R0
    if hi == 0x3 and lo in (4, 8, 0xA, 0xB, 0xC, 0xE, 0xF): return 'EX'
    if hi == 0x3: return 'CO'                                          # DMULS DMULU
    if hi == 0x2 and lo in (7, 9, 0xA, 0xB, 0xD): return 'EX'
    if hi == 0x2 and lo in (0xE, 0xF): return 'CO'                     # MULU.W MULS.W
    if hi == 0x6 and lo >= 7: return 'EX'
    if hi == 0x4 and lo in (0xC, 0xD): return 'EX'                     # SHAD SHLD
    if hi == 0x4 and lo8 in (0x00, 0x01, 0x04, 0x05, 0x08, 0x09, 0x10, 0x18, 0x19, 0x20, 0x21, 0x24, 0x25, 0x28, 0x29):
        return 'EX'
    if hi == 0x0 and lo8 in (0x19, 0x29): return 'EX'                  # DIV0U MOVT
    if hi == 0x0 and lo == 7: return 'CO'                              # MUL.L
    if hi == 0x0 and lo8 in (0x83, 0x93, 0xA3, 0xB3, 0xC3): return 'LS'   # PREF OCBx MOVCA
    if hi == 0x0 and lo in (4, 5, 6, 0xC, 0xD, 0xE): return 'LS'
    if hi == 0x0 and lo8 == 0x5A: return 'LS'                          # STS FPUL,Rn
    if hi in (0x1, 0x5, 0x9, 0xD): return 'LS'
    if hi == 0x2 and lo in (0, 1, 2, 4, 5, 6): return 'LS'
    if hi == 0x6 and lo <= 6: return 'LS'
    if hi == 0x8 and n in (0, 1, 4, 5): return 'LS'
    if hi == 0xC and n in (0, 1, 2, 4, 5, 6): return 'LS'
    if hi == 0x4 and lo8 == 0x5A: return 'LS'                          # LDS Rm,FPUL
    if hi == 0xF:
        if lo in (6, 7, 8, 9, 0xA, 0xB, 0xC): return 'LS'               # FMOV forms
        if lo == 0xD and m in (0, 1, 4, 5, 8, 9): return 'LS'          # FSTS FLDS FNEG FABS FLDI0 FLDI1
        return 'FE'
    return 'CO'

ALLOW = {('MT', 'MT'), ('MT', 'EX'), ('MT', 'BR'), ('MT', 'LS'), ('MT', 'FE'),
         ('EX', 'MT'), ('EX', 'BR'), ('EX', 'LS'), ('EX', 'FE'),
         ('BR', 'MT'), ('BR', 'EX'), ('BR', 'LS'), ('BR', 'FE'),
         ('LS', 'MT'), ('LS', 'EX'), ('LS', 'BR'), ('LS', 'FE'),
         ('FE', 'MT'), ('FE', 'EX'), ('FE', 'BR'), ('FE', 'LS')}

def regs(op):
    R, W, k = rw(op)
    if op >> 12 == 0xF or (op >> 12 == 0x4 and op & 0xFF == 0x5A) or (op >> 12 == 0x0 and op & 0xFF == 0x5A):
        R = set(R) | {'F'}; W = set(W) | {'F'}
        if (op & 0xF) == 0xD and ((op >> 4) & 15) in (0, 3, 0xA, 0xB): pass
    return set(R), set(W)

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
    else: raise Exception('bad record')
cnt = collections.Counter(pc for pc, _ in ins)
mx = max(cnt.values())
hot = {pc for pc, c in cnt.items() if c * 2 >= mx}          # the idle loop
g = collections.Counter(); pairs = 0; total = 0; i = 0; N = len(ins); why = collections.Counter()
while i < N:
    pc, op = ins[i]
    if pc in hot: i += 1; continue
    total += 1; g[group(op)] += 1
    if i + 1 < N and ins[i + 1][0] not in hot:
        pc2, op2 = ins[i + 1]
        g1, g2 = group(op), group(op2)
        seq = pc2 == pc + 2 or (g1 == 'BR' and (op >> 12) in (0xA, 0xB) or (op >> 12 == 8 and ((op >> 8) & 15) in (0xD, 0xF)))
        if not seq: why['not consecutive'] += 1
        elif (g1, g2) not in ALLOW: why['groups %s+%s' % (g1, g2)] += 1
        else:
            R1, W1 = regs(op); R2, W2 = regs(op2)
            if W1 & R2: why['dependency'] += 1
            else:
                pairs += 1; total += 1; g[group(op2)] += 1; i += 2; continue
    i += 1
print('instructions %d (the idle loop left out); groups: %s' % (total, ' '.join('%s %.1f%%' % (k, 100.0 * v / total) for k, v in g.most_common())))
print('pairs %d: issue clocks x%.3f' % (pairs, (total - pairs) / total))
print('not paired, the next instruction:', ', '.join('%s %d' % kv for kv in why.most_common(8)))
