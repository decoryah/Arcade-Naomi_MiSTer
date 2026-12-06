#!/usr/bin/env python3
"""sh4dis.py <file> <file offset of base> <base address> <from> <to>: a small SH-4 disassembler for reading the BIOS
(FPU instructions shown only as their code), with PC-relative literals resolved. Numbers in hex. The NAOMI BIOS runs
from main RAM at 0C000000 + its ROM offset; in a .nao image (mknaomi.py) the BIOS starts at 0x100000, so
    sh4dis.py capsnk.nao 100000 0C000000 0C021078 0C021240
disassembles its serial ID check (docs/naomi.md)."""
import struct
import sys


def s8(x): return x - 256 if x & 0x80 else x
def s12(x): return x - 4096 if x & 0x800 else x


def dis(op, pc, rd):
    n, m, d4, i8 = (op >> 8) & 15, (op >> 4) & 15, op & 15, op & 255
    t = op >> 12
    R = lambda k: 'r%d' % k
    if t == 0:
        lo = op & 15
        sub = (op >> 4) & 15
        if lo == 2:
            names = {0: 'sr', 1: 'gbr', 2: 'vbr', 3: 'ssr', 4: 'spc'}
            if sub & 8: return 'stc r%d_bank,%s' % (sub & 7, R(n))
            return 'stc %s,%s' % (names.get(sub, '?'), R(n))
        if lo == 3:
            return {0: 'bsrf %s', 2: 'braf %s', 8: 'pref @%s', 9: 'ocbi @%s', 10: 'ocbp @%s', 11: 'ocbwb @%s',
                    12: 'movca.l r0,@%s'}.get(sub, '? %s') % R(n)
        if lo in (4, 5, 6): return 'mov.%s %s,@(r0,%s)' % ('bwl'[lo - 4], R(m), R(n))
        if lo == 7: return 'mul.l %s,%s' % (R(m), R(n))
        if lo == 8: return {0x0008: 'clrt', 0x0018: 'sett', 0x0028: 'clrmac', 0x0048: 'clrs', 0x0058: 'sets'}.get(op, '?')
        if lo == 9:
            if op == 9: return 'nop'
            if op == 0x19: return 'div0u'
            if sub == 2: return 'movt %s' % R(n)
            return '?'
        if lo == 10: return 'sts %s,%s' % ({0: 'mach', 1: 'macl', 2: 'pr', 3: 'sgr', 5: 'fpul', 6: 'fpscr', 15: 'dbr'}.get(sub, '?'), R(n))
        if lo == 11: return {0x000B: 'rts', 0x001B: 'sleep', 0x002B: 'rte'}.get(op, '?')
        if lo in (12, 13, 14): return 'mov.%s @(r0,%s),%s' % ('bwl'[lo - 12], R(m), R(n))
        if lo == 15: return 'mac.l @%s+,@%s+' % (R(m), R(n))
        return '?'
    if t == 1: return 'mov.l %s,@(%d,%s)' % (R(m), d4 * 4, R(n))
    if t == 2:
        f = ['mov.b %s,@%s', 'mov.w %s,@%s', 'mov.l %s,@%s', '?', 'mov.b %s,@-%s', 'mov.w %s,@-%s', 'mov.l %s,@-%s',
             'div0s %s,%s', 'tst %s,%s', 'and %s,%s', 'xor %s,%s', 'or %s,%s', 'cmp/str %s,%s', 'xtrct %s,%s',
             'mulu.w %s,%s', 'muls.w %s,%s'][d4]
        return f % (R(m), R(n)) if '%' in f else f
    if t == 3:
        f = ['cmp/eq', '?', 'cmp/hs', 'cmp/ge', 'div1', 'dmulu.l', 'cmp/hi', 'cmp/gt', 'sub', '?', 'subc', 'subv', 'add',
             'dmuls.l', 'addc', 'addv'][d4]
        return '%s %s,%s' % (f, R(m), R(n))
    if t == 4:
        lo = op & 0xff
        if d4 == 12: return 'shad %s,%s' % (R(m), R(n))
        if d4 == 13: return 'shld %s,%s' % (R(m), R(n))
        if d4 == 15: return 'mac.w @%s+,@%s+' % (R(m), R(n))
        tab = {0x00: 'shll %s', 0x01: 'shlr %s', 0x02: 'sts.l mach,@-%s', 0x03: 'stc.l sr,@-%s', 0x04: 'rotl %s',
               0x05: 'rotr %s', 0x06: 'lds.l @%s+,mach', 0x07: 'ldc.l @%s+,sr', 0x08: 'shll2 %s', 0x09: 'shlr2 %s',
               0x0A: 'lds %s,mach', 0x0B: 'jsr @%s', 0x0E: 'ldc %s,sr', 0x10: 'dt %s', 0x11: 'cmp/pz %s',
               0x12: 'sts.l macl,@-%s', 0x13: 'stc.l gbr,@-%s', 0x15: 'cmp/pl %s', 0x16: 'lds.l @%s+,macl',
               0x17: 'ldc.l @%s+,gbr', 0x18: 'shll8 %s', 0x19: 'shlr8 %s', 0x1A: 'lds %s,macl', 0x1B: 'tas.b @%s',
               0x1E: 'ldc %s,gbr', 0x20: 'shal %s', 0x21: 'shar %s', 0x22: 'sts.l pr,@-%s', 0x23: 'stc.l vbr,@-%s',
               0x24: 'rotcl %s', 0x25: 'rotcr %s', 0x26: 'lds.l @%s+,pr', 0x27: 'ldc.l @%s+,vbr', 0x28: 'shll16 %s',
               0x29: 'shlr16 %s', 0x2A: 'lds %s,pr', 0x2B: 'jmp @%s', 0x2E: 'ldc %s,vbr', 0x52: 'sts.l fpul,@-%s',
               0x62: 'sts.l fpscr,@-%s', 0x56: 'lds.l @%s+,fpul', 0x66: 'lds.l @%s+,fpscr', 0x5A: 'lds %s,fpul',
               0x6A: 'lds %s,fpscr', 0x37: 'ldc.l @%s+,ssr', 0x47: 'ldc.l @%s+,spc', 0x3E: 'ldc %s,ssr',
               0x4E: 'ldc %s,spc', 0x33: 'stc.l ssr,@-%s', 0x43: 'stc.l spc,@-%s'}
        if lo in tab: return tab[lo] % R(n)
        if (lo & 0x8F) == 0x8E: return 'ldc %s,r%d_bank' % (R(n), (lo >> 4) & 7)
        if (lo & 0x8F) == 0x87: return 'ldc.l @%s+,r%d_bank' % (R(n), (lo >> 4) & 7)
        if (lo & 0x8F) == 0x83: return 'stc.l r%d_bank,@-%s' % ((lo >> 4) & 7, R(n))
        return '?'
    if t == 5: return 'mov.l @(%d,%s),%s' % (d4 * 4, R(m), R(n))
    if t == 6:
        f = ['mov.b @%s,%s', 'mov.w @%s,%s', 'mov.l @%s,%s', 'mov %s,%s', 'mov.b @%s+,%s', 'mov.w @%s+,%s',
             'mov.l @%s+,%s', 'not %s,%s', 'swap.b %s,%s', 'swap.w %s,%s', 'negc %s,%s', 'neg %s,%s', 'extu.b %s,%s',
             'extu.w %s,%s', 'exts.b %s,%s', 'exts.w %s,%s'][d4]
        return f % (R(m), R(n))
    if t == 7: return 'add #%d,%s' % (s8(i8), R(n))
    if t == 8:
        if n == 0: return 'mov.b r0,@(%d,%s)' % (d4, R(m))
        if n == 1: return 'mov.w r0,@(%d,%s)' % (d4 * 2, R(m))
        if n == 4: return 'mov.b @(%d,%s),r0' % (d4, R(m))
        if n == 5: return 'mov.w @(%d,%s),r0' % (d4 * 2, R(m))
        if n == 8: return 'cmp/eq #%d,r0' % s8(i8)
        tgt = pc + 4 + s8(i8) * 2
        return {9: 'bt', 11: 'bf', 13: 'bt/s', 15: 'bf/s'}.get(n, '?') + ' %08X' % tgt
    if t == 9:
        a = pc + 4 + i8 * 2
        return 'mov.w @(%08X),%s  ; %04X' % (a, R(n), rd(a, 2))
    if t in (10, 11): return ('bra' if t == 10 else 'bsr') + ' %08X' % (pc + 4 + s12(op & 0xfff) * 2)
    if t == 12:
        k = n
        if k in (0, 1, 2): return 'mov.%s r0,@(%d,gbr)' % ('bwl'[k], i8 << k)
        if k == 3: return 'trapa #%d' % i8
        if k in (4, 5, 6): return 'mov.%s @(%d,gbr),r0' % ('bwl'[k - 4], i8 << (k - 4))
        if k == 7: return 'mova @(%08X),r0' % ((pc & ~3) + 4 + i8 * 4)
        return ['tst', 'and', 'xor', 'or', 'tst.b', 'and.b', 'xor.b', 'or.b'][k - 8] + ' #%d,%s' % (i8, 'r0' if k < 12 else '@(r0,gbr)')
    if t == 13:
        a = (pc & ~3) + 4 + i8 * 4
        return 'mov.l @(%08X),%s  ; %08X' % (a, R(n), rd(a, 4))
    if t == 14: return 'mov #%d,%s' % (s8(i8), R(n))
    return 'fpu %04X' % op


def main():
    data = open(sys.argv[1], 'rb').read()
    off, base, a0, a1 = (int(x, 16) for x in sys.argv[2:6])

    def rd(a, sz):
        o = off + (a - base)
        if o < 0 or o + sz > len(data): return 0
        return struct.unpack_from('<H' if sz == 2 else '<I', data, o)[0]
    for a in range(a0, a1, 2):
        op = rd(a, 2)
        print('%08X: %04X  %s' % (a, op, dis(op, a, rd)))


if __name__ == '__main__':
    main()
