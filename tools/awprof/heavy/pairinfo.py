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

