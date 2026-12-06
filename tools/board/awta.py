#!/usr/bin/env python3
# awta.py: how a game hands its pictures to the PowerVR2, from the register log (awlog.py's output on stdin). For each
# STARTRENDER: is the region it renders (PARAM_BASE[23:20]) the one the last TA_LIST_INIT built (TA_ISP_BASE[23:20])
# ("last"), one built before that ("older": the game builds ahead, as Metal Slug 6), or none seen ("unknown")? Also
# TA_LIST_INITs a field, STARTRENDERs a field, the regions used, and LIST_INITs that came while a list was still open
# (a LIST_INIT after a LIST_INIT with no STARTRENDER of that region between).
import sys, collections
param = isp = 0
last_init = None            # region of the last LIST_INIT
built = []                  # regions LIST_INIT'ed, newest last, since their last render
res = collections.Counter(); regions = collections.Counter()
nf = 0; lastf = None; inits = renders = 0; pend_inits = 0
for l in sys.stdin:
    f = l.split()
    if len(f) < 4: continue
    if f[0] != lastf: nf += 1; lastf = f[0]
    if f[1] != "W": continue
    a = f[2]; d = int(f[3], 16)
    if a == '5F8020': param = d
    elif a == '5F8128': isp = d
    elif a == '5F8144' and d & 0x80000000:
        r = (isp >> 20) & 0xF; inits += 1; regions['init %X' % r] += 1
        if last_init is not None and last_init != r and last_init in built: pend_inits += 1
        last_init = r
        if r in built: built.remove(r)
        built.append(r)
    elif a == '5F8014':
        r = (param >> 20) & 0xF; renders += 1; regions['render %X' % r] += 1
        if last_init is None: res['unknown'] += 1
        elif r == last_init: res['last'] += 1
        elif r in built: res['older'] += 1
        else: res['unknown'] += 1
        if r in built: built.remove(r)
n = max(1, nf)
print('fields %d, LIST_INITs %d (%.2f a field), STARTRENDERs %d (%.2f a field)' % (nf, inits, inits / n, renders, renders / n))
print('STARTRENDER of the last LIST_INIT\'s region: %d, of an older one (built ahead): %d, unknown: %d' % (res['last'], res['older'], res['unknown']))
print('LIST_INITs of another region while a built list waited for its render: %d' % pend_inits)
print('regions:', ', '.join('%s x%d' % kv for kv in sorted(regions.items())))
