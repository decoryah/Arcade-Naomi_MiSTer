#!/usr/bin/env python3
# shdis.py: a small SH-4 disassembler for reading a game's code on the board (awdump.py's output) or in a file.
#   shdis.py <start address hex> <hex words...>      the words as awdump.py prints them (16-bit, little endian order)
#   python3 awdump.py 0C1F6F80 512 | shdis.py -     a dump on stdin
# PC-relative loads print their target address; branches their destination. Unknown words print as .word.
import sys

R = lambda n: 'r%d' % n
F = lambda n: 'fr%d' % n


def dis(pc, op):
    n = (op >> 8) & 15; m = (op >> 4) & 15; hi = op >> 12; lo = op & 15; lo8 = op & 0xFF
    d8 = op & 0xFF; s8 = d8 - 256 if d8 & 0x80 else d8
    s12 = op & 0xFFF; s12 = s12 - 4096 if s12 & 0x800 else s12
    if op == 0x0009: return 'nop'
    if op == 0x000B: return 'rts'
    if op == 0x002B: return 'rte'
    if op == 0x001B: return 'sleep'
    if op == 0x0008: return 'clrt'
    if op == 0x0018: return 'sett'
    if op == 0x0019: return 'div0u'
    if op == 0x0028: return 'clrmac'
    if op == 0x0048: return 'clrs'
    if op == 0x0058: return 'sets'
    if op == 0x0038: return 'ldtlb'
    if hi == 0x0:
        if lo8 == 0x02: return 'stc sr,%s' % R(n)
        if lo8 == 0x12: return 'stc gbr,%s' % R(n)
        if lo8 == 0x22: return 'stc vbr,%s' % R(n)
        if lo8 == 0x32: return 'stc ssr,%s' % R(n)
        if lo8 == 0x42: return 'stc spc,%s' % R(n)
        if lo == 0x2 and m & 8: return 'stc r%d_bank,%s' % (m & 7, R(n))
        if lo8 == 0x03: return 'bsrf %s' % R(n)
        if lo8 == 0x23: return 'braf %s' % R(n)
        if lo8 == 0x83: return 'pref @%s' % R(n)
        if lo8 == 0x93: return 'ocbi @%s' % R(n)
        if lo8 == 0xA3: return 'ocbp @%s' % R(n)
        if lo8 == 0xB3: return 'ocbwb @%s' % R(n)
        if lo8 == 0xC3: return 'movca.l r0,@%s' % R(n)
        if lo in (4, 5, 6): return 'mov.%s %s,@(r0,%s)' % ('bwl'[lo - 4], R(m), R(n))
        if lo == 7: return 'mul.l %s,%s' % (R(m), R(n))
        if lo8 == 0x0A: return 'sts mach,%s' % R(n)
        if lo8 == 0x1A: return 'sts macl,%s' % R(n)
        if lo8 == 0x2A: return 'sts pr,%s' % R(n)
        if lo8 == 0x5A: return 'sts fpul,%s' % R(n)
        if lo8 == 0x6A: return 'sts fpscr,%s' % R(n)
        if lo8 == 0x29: return 'movt %s' % R(n)
        if lo in (0xC, 0xD, 0xE): return 'mov.%s @(r0,%s),%s' % ('bwl'[lo - 0xC], R(m), R(n))
        if lo == 0xF: return 'mac.l @%s+,@%s+' % (R(m), R(n))
    if hi == 0x1: return 'mov.l %s,@(%d,%s)' % (R(m), lo * 4, R(n))
    if hi == 0x2:
        t = {0: 'mov.b %s,@%s', 1: 'mov.w %s,@%s', 2: 'mov.l %s,@%s', 4: 'mov.b %s,@-%s', 5: 'mov.w %s,@-%s',
             6: 'mov.l %s,@-%s', 7: 'div0s %s,%s', 8: 'tst %s,%s', 9: 'and %s,%s', 0xA: 'xor %s,%s', 0xB: 'or %s,%s',
             0xC: 'cmp/str %s,%s', 0xD: 'xtrct %s,%s', 0xE: 'mulu.w %s,%s', 0xF: 'muls.w %s,%s'}
        if lo in t: return t[lo] % (R(m), R(n))
    if hi == 0x3:
        t = {0: 'cmp/eq', 2: 'cmp/hs', 3: 'cmp/ge', 4: 'div1', 5: 'dmulu.l', 6: 'cmp/hi', 7: 'cmp/gt', 8: 'sub',
             0xA: 'subc', 0xB: 'subv', 0xC: 'add', 0xD: 'dmuls.l', 0xE: 'addc', 0xF: 'addv'}
        if lo in t: return '%s %s,%s' % (t[lo], R(m), R(n))
    if hi == 0x4:
        t = {0x00: 'shll', 0x01: 'shlr', 0x04: 'rotl', 0x05: 'rotr', 0x08: 'shll2', 0x09: 'shlr2', 0x10: 'dt',
             0x11: 'cmp/pz', 0x15: 'cmp/pl', 0x18: 'shll8', 0x19: 'shlr8', 0x20: 'shal', 0x21: 'shar', 0x24: 'rotcl',
             0x25: 'rotcr', 0x28: 'shll16', 0x29: 'shlr16'}
        if lo8 in t: return '%s %s' % (t[lo8], R(n))
        if lo8 == 0x0B: return 'jsr @%s' % R(n)
        if lo8 == 0x2B: return 'jmp @%s' % R(n)
        if lo8 == 0x1B: return 'tas.b @%s' % R(n)
        if lo8 == 0x0E: return 'ldc %s,sr' % R(n)
        if lo8 == 0x1E: return 'ldc %s,gbr' % R(n)
        if lo8 == 0x2E: return 'ldc %s,vbr' % R(n)
        if lo8 == 0x0A: return 'lds %s,mach' % R(n)
        if lo8 == 0x1A: return 'lds %s,macl' % R(n)
        if lo8 == 0x2A: return 'lds %s,pr' % R(n)
        if lo8 == 0x5A: return 'lds %s,fpul' % R(n)
        if lo8 == 0x6A: return 'lds %s,fpscr' % R(n)
        if lo8 == 0x22: return 'sts.l pr,@-%s' % R(n)
        if lo8 == 0x26: return 'lds.l @%s+,pr' % R(n)
        if lo8 == 0x13: return 'stc.l gbr,@-%s' % R(n)
        if lo8 == 0x17: return 'ldc.l @%s+,gbr' % R(n)
        if lo8 == 0x03: return 'stc.l sr,@-%s' % R(n)
        if lo8 == 0x07: return 'ldc.l @%s+,sr' % R(n)
        if lo8 == 0x52: return 'sts.l fpul,@-%s' % R(n)
        if lo8 == 0x56: return 'lds.l @%s+,fpul' % R(n)
        if lo8 == 0x62: return 'sts.l fpscr,@-%s' % R(n)
        if lo8 == 0x66: return 'lds.l @%s+,fpscr' % R(n)
        if lo8 == 0x02: return 'sts.l mach,@-%s' % R(n)
        if lo8 == 0x12: return 'sts.l macl,@-%s' % R(n)
        if lo8 == 0x06: return 'lds.l @%s+,mach' % R(n)
        if lo8 == 0x16: return 'lds.l @%s+,macl' % R(n)
        if lo == 0xC: return 'shad %s,%s' % (R(m), R(n))
        if lo == 0xD: return 'shld %s,%s' % (R(m), R(n))
        if lo == 0xF: return 'mac.w @%s+,@%s+' % (R(m), R(n))
    if hi == 0x5: return 'mov.l @(%d,%s),%s' % (lo * 4, R(m), R(n))
    if hi == 0x6:
        t = {0: 'mov.b @%s,%s', 1: 'mov.w @%s,%s', 2: 'mov.l @%s,%s', 3: 'mov %s,%s', 4: 'mov.b @%s+,%s',
             5: 'mov.w @%s+,%s', 6: 'mov.l @%s+,%s', 7: 'not %s,%s', 8: 'swap.b %s,%s', 9: 'swap.w %s,%s',
             0xA: 'negc %s,%s', 0xB: 'neg %s,%s', 0xC: 'extu.b %s,%s', 0xD: 'extu.w %s,%s', 0xE: 'exts.b %s,%s',
             0xF: 'exts.w %s,%s'}
        return t[lo] % (R(m), R(n))
    if hi == 0x7: return 'add #%d,%s' % (s8, R(n))
    if hi == 0x8:
        if n == 0: return 'mov.b r0,@(%d,%s)' % (lo, R(m))
        if n == 1: return 'mov.w r0,@(%d,%s)' % (lo * 2, R(m))
        if n == 4: return 'mov.b @(%d,%s),r0' % (lo, R(m))
        if n == 5: return 'mov.w @(%d,%s),r0' % (lo * 2, R(m))
        if n == 8: return 'cmp/eq #%d,r0' % s8
        t = {9: 'bt', 0xB: 'bf', 0xD: 'bt/s', 0xF: 'bf/s'}
        if n in t: return '%s %08X' % (t[n], pc + 4 + s8 * 2)
    if hi == 0x9: return 'mov.w @(%08X),%s' % (pc + 4 + d8 * 2, R(n))
    if hi == 0xA: return 'bra %08X' % (pc + 4 + s12 * 2)
    if hi == 0xB: return 'bsr %08X' % (pc + 4 + s12 * 2)
    if hi == 0xC:
        t = {0: 'mov.b r0,@(%d,gbr)' % d8, 1: 'mov.w r0,@(%d,gbr)' % (d8 * 2), 2: 'mov.l r0,@(%d,gbr)' % (d8 * 4),
             3: 'trapa #%d' % d8, 4: 'mov.b @(%d,gbr),r0' % d8, 5: 'mov.w @(%d,gbr),r0' % (d8 * 2),
             6: 'mov.l @(%d,gbr),r0' % (d8 * 4), 7: 'mova @(%08X),r0' % (((pc + 4) & ~3) + d8 * 4),
             8: 'tst #%d,r0' % d8, 9: 'and #%d,r0' % d8, 0xA: 'xor #%d,r0' % d8, 0xB: 'or #%d,r0' % d8,
             0xC: 'tst.b #%d,@(r0,gbr)' % d8, 0xD: 'and.b #%d,@(r0,gbr)' % d8, 0xE: 'xor.b #%d,@(r0,gbr)' % d8,
             0xF: 'or.b #%d,@(r0,gbr)' % d8}
        return t[n]
    if hi == 0xD: return 'mov.l @(%08X),%s' % (((pc + 4) & ~3) + d8 * 4, R(n))
    if hi == 0xE: return 'mov #%d,%s' % (s8, R(n))
    if hi == 0xF:
        t = {0: 'fadd', 1: 'fsub', 2: 'fmul', 3: 'fdiv', 4: 'fcmp/eq', 5: 'fcmp/gt', 0xC: 'fmov', 0xE: 'fmac fr0,'}
        if lo in t: return '%s %s,%s' % (t[lo], F(m), F(n))
        if lo == 6: return 'fmov.s @(r0,%s),%s' % (R(m), F(n))
        if lo == 7: return 'fmov.s %s,@(r0,%s)' % (F(m), R(n))
        if lo == 8: return 'fmov.s @%s,%s' % (R(m), F(n))
        if lo == 9: return 'fmov.s @%s+,%s' % (R(m), F(n))
        if lo == 0xA: return 'fmov.s %s,@%s' % (F(m), R(n))
        if lo == 0xB: return 'fmov.s %s,@-%s' % (F(m), R(n))
        if lo == 0xD:
            t = {0: 'fsts fpul,%s', 1: 'flds %s,fpul', 2: 'float fpul,%s', 3: 'ftrc %s,fpul', 4: 'fneg %s',
                 5: 'fabs %s', 6: 'fsqrt %s', 7: 'fsrra %s', 8: 'fldi0 %s', 9: 'fldi1 %s', 0xA: 'fcnvsd fpul,%s',
                 0xB: 'fcnvds %s,fpul', 0xE: 'fipr fv%d,fv%d'}
            if m in t:
                return t[m] % ((n & 0xC, (n & 3) << 2) if m == 0xE else F(n))
            if m == 0xF:
                if op == 0xFBFD: return 'frchg'
                if op == 0xF3FD: return 'fschg'
                if n & 1 == 0: return 'fsca fpul,dr%d' % n
                if n & 3 == 1: return 'ftrv xmtrx,fv%d' % (n & 0xC)
    return '.word %04X' % op


def main():
    a = sys.argv[1:]
    words = []
    if a and a[0] == '-':
        for line in sys.stdin:
            f = line.split()
            if not f or not f[0].endswith(':'): continue
            base = int(f[0][:-1], 16)
            for i, w in enumerate(f[1:]): words.append((base + 2 * i, int(w, 16)))
    else:
        base = int(a[0], 16)
        words = [(base + 2 * i, int(w, 16)) for i, w in enumerate(a[1:])]
    for pc, op in words:
        print('%08X: %04X  %s' % (pc, op, dis(pc, op)))


if __name__ == '__main__':
    main()
