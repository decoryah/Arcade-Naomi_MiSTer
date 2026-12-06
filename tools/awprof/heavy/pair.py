import sys, struct, collections
# pair.py trace [skip_hot]: how many instructions could issue as the second of a pair.
# info(op) -> (reads set, writes set, kind); registers 0-15, 'T', 'X' = anything else (MAC, PR, GBR, FPU, SR ...)
def info(op):
    n = (op >> 8) & 15; m = (op >> 4) & 15; hi = op >> 12; lo = op & 15; lo8 = op & 0xFF
    R = set(); W = set(); k = 'other'
    if op == 0x0009: return R, W, 'simple'
    if hi == 0xE: return R, {n}, 'simple'                       # MOV #imm
    if hi == 0x7: return {n}, {n}, 'simple'                      # ADD #imm
    if hi == 0x6:
        if lo == 3: return {m}, {n}, 'simple'                    # MOV
        if lo in (0, 1, 2): return {m}, {n}, 'load'
        if lo in (4, 5, 6): return {m}, {n, m}, 'load'
        if lo in (7, 8, 9, 0xB, 0xC, 0xD, 0xE, 0xF): return {m}, {n}, 'simple'   # NOT SWAP NEG EXT
        if lo == 0xA: return {m, 'T'}, {n, 'T'}, 'simple'        # NEGC
    if hi == 0x3:
        if lo in (0, 2, 3, 6, 7): return {n, m}, {'T'}, 'simple' # CMP
        if lo in (8, 0xC): return {n, m}, {n}, 'simple'          # SUB ADD
        if lo in (0xA, 0xB, 0xE, 0xF): return {n, m, 'T'}, {n, 'T'}, 'simple'
        return {n, m, 'X'}, {'X', n, 'T'}, 'other'               # DIV1 DMUL
    if hi == 0x2:
        if lo in (0, 1, 2): return {n, m}, set(), 'store'
        if lo in (4, 5, 6): return {n, m}, {n}, 'store'
        if lo == 8: return {n, m}, {'T'}, 'simple'               # TST
        if lo in (9, 0xA, 0xB, 0xD): return {n, m}, {n}, 'simple'  # AND XOR OR XTRCT
        if lo == 0xC: return {n, m}, {'T'}, 'simple'
        return {n, m, 'X'}, {'X', 'T'}, 'other'
    if hi == 0x1: return {n, m}, set(), 'store'
    if hi == 0x5: return {m}, {n}, 'load'
    if hi == 0x9 or hi == 0xD: return set(), {n}, 'load'         # PC-relative
    if hi == 0x8:
        c = (op >> 8) & 15
        if c == 8: return {0}, {'T'}, 'simple'                   # CMP/EQ #imm
        if c in (0, 1): return {0, m}, set(), 'store'
        if c in (4, 5): return {m}, {0}, 'load'
        if c in (9, 0xB): return {'T'}, set(), 'bcond'           # BT BF
        if c in (0xD, 0xF): return {'T'}, set(), 'bcond_d'       # BT/S BF/S
    if hi == 0xA: return set(), set(), 'br_d'
    if hi == 0xB: return set(), {'X'}, 'br_d'
    if hi == 0xC:
        c = (op >> 8) & 15
        if c in (8,): return {0}, {'T'}, 'simple'                # TST #imm
        if c in (9, 0xA, 0xB): return {0}, {0}, 'simple'         # AND XOR OR #imm
        if c == 7: return set(), {0}, 'simple'                   # MOVA
        if c in (0, 1, 2): return {0, 'X'}, set(), 'store'
        if c in (4, 5, 6): return {'X'}, {0}, 'load'
    if hi == 0x4:
        if lo8 in (0x00, 0x01, 0x20, 0x21): return {n}, {n, 'T'}, 'simple'       # SHLL SHLR SHAL SHAR
        if lo8 in (0x04, 0x05): return {n}, {n, 'T'}, 'simple'                   # ROTL ROTR
        if lo8 in (0x24, 0x25): return {n, 'T'}, {n, 'T'}, 'simple'              # ROTCL ROTCR
        if lo8 in (0x08, 0x09, 0x18, 0x19, 0x28, 0x29): return {n}, {n}, 'simple'  # SHLLn SHLRn
        if lo8 == 0x10: return {n}, {n, 'T'}, 'simple'                           # DT
        if lo8 in (0x11, 0x15): return {n}, {'T'}, 'simple'                      # CMP/PZ CMP/PL
        if lo in (0xC, 0xD): return {n, m}, {n}, 'simple'                        # SHAD SHLD
        if lo8 in (0x0B, 0x2B): return {n}, {'X'}, 'br_d'                        # JSR JMP
    if hi == 0x0:
        if lo8 == 0x29: return {'T'}, {n}, 'simple'                              # MOVT
        if lo8 == 0x08 or lo8 == 0x18: return set(), {'T'}, 'simple'             # CLRT SETT
        if lo in (4, 5, 6): return {0, n, m}, set(), 'store'
        if lo in (0xC, 0xD, 0xE): return {0, m}, {n}, 'load'
        if op == 0x000B: return {'X'}, set(), 'br_d'                             # RTS
        if lo8 in (0x03, 0x23): return {n}, {'X'}, 'br_d'                        # BSRF BRAF
    return {'X'} | set(range(16)) | {'T'}, {'X'} | set(range(16)) | {'T'}, 'other'

f = open(sys.argv[1], 'rb')
u = lambda: struct.unpack('<I', f.read(4))[0]
assert u() == 0x31535741
n = u(); f.seek(n, 1)
n = u(); f.seek(n, 1)
n = u(); f.seek(4 * n, 1)
ins = []
while True:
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
# leave out the hot loop (addresses retired at least half as often as the most)
cnt = collections.Counter(pc for pc, _ in ins)
mx = max(cnt.values())
hot = {pc for pc, c in cnt.items() if c * 2 >= mx} if len(sys.argv) > 2 else set()
kinds = collections.Counter()
def run(second_ok, first_ok, dep_free_moves, seq_only=True):
    pairs = 0; total = 0; i = 0; N = len(ins)
    while i < N:
        pc, op = ins[i]
        if pc in hot: i += 1; continue
        total += 1
        if i + 1 < N and ins[i + 1][0] not in hot:
            pc2, op2 = ins[i + 1]
            Ra, Wa, ka = info(op); Rb, Wb, kb = info(op2)
            ok = kb in second_ok and ka in first_ok and (not seq_only or pc2 == pc + 2)
            if ok and (Wa & Rb): ok = False
            if ok and (Wa & Wb) and 'T' not in (Wa & Wb) and False: ok = False
            if ok:
                pairs += 1; total += 1; i += 2; continue
        i += 1
    return pairs, total
for pc, op in ins:
    if pc not in hot: kinds[info(op)[2]] += 1
tot = sum(kinds.values())
print('instructions', tot, ' '.join('%s %.1f%%' % (k, 100.0 * v / tot) for k, v in kinds.most_common()))
S = {'simple'}
for name, so, fo in (
    ('second simple; first simple/load/store', S, {'simple', 'load', 'store'}),
    ('  + first may be a branch (pair = branch and slot)', S, {'simple', 'load', 'store', 'bcond_d', 'br_d'}),
    ('  + second may be BT/BF', S | {'bcond', 'bcond_d'}, {'simple', 'load', 'store', 'bcond_d', 'br_d'}),
    ('  + second may be a load or store (first simple)', None, None)):
    if so is None:
        # two memory ports are not there: second load/store only if the first is simple
        pairs = 0; total = 0; i = 0; N = len(ins)
        while i < N:
            pc, op = ins[i]
            if pc in hot: i += 1; continue
            total += 1
            if i + 1 < N and ins[i + 1][0] not in hot and ins[i + 1][0] == pc + 2:
                Ra, Wa, ka = info(op); Rb, Wb, kb = info(ins[i + 1][1])
                ok = (kb in ('simple', 'bcond', 'bcond_d') and ka in ('simple', 'load', 'store', 'bcond_d', 'br_d')) or (kb in ('load', 'store') and ka == 'simple')
                if ok and not (Wa & Rb):
                    pairs += 1; total += 1; i += 2; continue
            i += 1
    else:
        pairs, total = run(so, fo, False)
    print('%-52s pairs %d of %d instructions: issue clocks x%.3f' % (name, pairs, total, (total - pairs) / total))
