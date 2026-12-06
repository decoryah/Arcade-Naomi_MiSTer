#!/usr/bin/env python3
"""Summarize awprof results into a per-game report.

usage: summarize.py <results_dir> [--skip N] [--attract N] [--out PREFIX]

Reads <game>.frames.csv and <game>.summary.json, writes PREFIX.md and PREFIX.json.
Percentiles are over frames (vblanks) from --skip on, restricted to frames in which the
game started at least one render (loading / blank frames are reported separately).
"""
import argparse
import csv
import glob
import json
import math
import os

FPS = 60.0
SCREEN = 640 * 480
MISS_PENALTY = 20      # SH-4 cycles charged per I/O-cache line miss in the "with misses" estimate
LOAD_GAP = 4           # more vblanks than this between renders = loading / blank screen, not a game frame
ISP_SETUP = 4          # clocks charged per polygon-tile instance in the ISP estimate (parameter fetch + setup)
PVR_CLOCK = 100e6      # CLX2 core clock
TEX_LINE = 32          # bytes per texture-cache line

TEXFMT = ['1555', '565', '4444', 'YUV', 'BUMP', 'PAL4', 'PAL8', 'RSV']
FILTER = {0: 'point', 1: 'bilinear', 2: 'trilinearA', 3: 'trilinearB'}

TITLES = {
    'anmlbskt': 'Animal Basket', 'basschal': 'Sega Bass Fishing Challenge', 'blokpong': 'Block Pong-Pong',
    'claychal': 'Sega Clay Challenge', 'demofist': 'Demolish Fist', 'dirtypig': 'Dirty Pigskin Football',
    'dolphin': 'Dolphin Blue', 'fotns': 'Fist of the North Star', 'ftspeed': 'Faster Than Speed',
    'ggisuka': 'Guilty Gear Isuka', 'ggx15': 'Guilty Gear X ver.1.5', 'kofnw': 'KOF NeoWave',
    'kofxi': 'KOF XI', 'kov7sprt': 'Knights of Valour 7 Spirits', 'maxspeed': 'Maximum Speed',
    'mslug6': 'Metal Slug 6', 'ngbc': 'NeoGeo Battle Coliseum', 'rangrmsn': 'Ranger Mission',
    'rumblef': 'The Rumble Fish', 'rumblef2': 'The Rumble Fish 2', 'salmankt': 'Salaryman Kintaro',
    'samsptk': 'Samurai Shodown VI', 'sprtshot': 'Sports Shooting USA', 'sushibar': 'Sushi Bar',
    'vfurlong': 'Victory Furlong', 'waidrive': 'WaiWai Drive', 'xtrmhnt2': 'Extreme Hunting 2',
    'xtrmhunt': 'Extreme Hunting',
}


def pct(vals, p):
    if not vals:
        return 0.0
    s = sorted(vals)
    k = min(len(s) - 1, max(0, int(math.ceil(p / 100.0 * len(s))) - 1))
    return float(s[k])


def stats(vals):
    return {'p50': pct(vals, 50), 'p95': pct(vals, 95), 'p99': pct(vals, 99), 'max': max(vals) if vals else 0.0,
            'mean': (sum(vals) / len(vals)) if vals else 0.0}


def load(results, game):
    rows = []
    with open(os.path.join(results, game + '.frames.csv')) as f:
        for r in csv.DictReader(f):
            rows.append({k: int(v) for k, v in r.items()})
    with open(os.path.join(results, game + '.summary.json')) as f:
        summ = json.load(f)
    return rows, summ


def hist_share(h, keyfn=lambda k: k):
    tot = sum(h.values())
    out = {}
    for k, v in h.items():
        kk = keyfn(int(k))
        out[kk] = out.get(kk, 0) + v
    return {k: (v / tot if tot else 0.0) for k, v in sorted(out.items(), key=lambda kv: -kv[1])}, tot


def analyse(game, rows, summ, skip, attract):
    win = [r for r in rows if r['frame'] >= skip]
    rend = [r for r in win if r['renders'] > 0]
    idle_frames = [r for r in win if r['renders'] == 0]
    g = {'game': game, 'title': TITLES.get(game, game), 'frames': len(rows), 'frames_window': len(win),
         'frames_render': len(rend), 'frames_norender': len(idle_frames)}

    def col(rs, fn):
        return [fn(r) for r in rs]

    busy = lambda r: r['instr'] - r['idle_instr']
    busyc = lambda r: r['issue_cyc'] - r['idle_issue_cyc']
    misses = lambda r: max(0, r['ic_miss'] + r['oc_rmiss'] + r['oc_wmiss'] - r.get('idle_miss', 0))
    estc = lambda r: busyc(r) + misses(r) * MISS_PENALTY

    # Game frames: the vblanks from just after one render up to and including the next one.
    # A 60 fps game has 1 vblank per game frame, a 30 fps game 2. Work and clock demand are
    # measured per game frame against that frame's own time budget. Gaps longer than
    # LOAD_GAP vblanks without a render are loading / blank screens and are reported apart.
    ivs, n, c, b, c1 = [], 0, 0, 0, 0
    for r in win:
        n += 1
        c += estc(r)
        c1 += busyc(r)
        b += busy(r)
        if r['renders'] > 0:
            ivs.append({'n': n, 'cyc': c, 'cyc1': c1, 'busy': b, 'frame': r['frame']})
            n, c, b, c1 = 0, 0, 0, 0
    fr = [iv for iv in ivs if iv['n'] <= LOAD_GAP]
    ld = [iv for iv in ivs if iv['n'] > LOAD_GAP]
    secs = lambda iv: iv['n'] / FPS
    g['game_frames'] = len(fr)
    g['rate'] = {'60': sum(1 for iv in fr if iv['n'] == 1) / len(fr) if fr else 0.0,
                 '30': sum(1 for iv in fr if iv['n'] == 2) / len(fr) if fr else 0.0}
    g['busy_mips'] = stats([iv['busy'] / secs(iv) / 1e6 for iv in fr])
    g['mhz_1ipc'] = stats([iv['cyc1'] / secs(iv) / 1e6 for iv in fr])
    ests = [iv['cyc'] / secs(iv) / 1e6 for iv in fr]
    g['mhz_1ipc_miss'] = stats(ests)
    g['overrun'] = {str(m): (sum(1 for e in ests if e > m) / len(ests) if ests else 0.0) for m in (100, 150, 200)}
    # worst sustained second while the game is rendering: consecutive game frames covering >= 60 vblanks
    best = 0.0
    for i in range(len(ivs)):
        sn = sc = 0
        for j in range(i, len(ivs)):
            if ivs[j]['n'] > LOAD_GAP:
                break
            sn += ivs[j]['n']
            sc += ivs[j]['cyc']
            if sn >= 60:
                best = max(best, sc / (sn / FPS) / 1e6)
                break
    g['mhz_worst_1s'] = best
    # loading: emulated seconds vs. seconds the busy work would take on the modelled core
    g['load'] = {'gaps': len(ld), 'secs': sum(secs(iv) for iv in ld),
                 'longest': max((secs(iv) for iv in ld), default=0.0)}
    for m in (100, 200):
        g['load']['secs_%d' % m] = sum(max(secs(iv), iv['cyc'] / (m * 1e6)) for iv in ld)
    g['p0_data'] = sum(r.get('p0_data_n', 0) for r in win)
    g['p0_ifetch'] = sum(r.get('p0_ifetch_n', 0) for r in win)
    g['sq_tlb'] = sum(r.get('sq_tlb_n', 0) for r in win)
    g['sq_tlb_miss'] = sum(r.get('sq_tlb_miss_n', 0) for r in win)
    g['idle_share'] = stats(col(rend, lambda r: (r['idle_instr'] / r['instr']) if r['instr'] else 0.0))
    g['play'] = {}
    for name, sel in (('attract', lambda f: f < attract), ('play', lambda f: f >= attract)):
        rs = [r for r in rend if sel(r['frame'])]
        fs = [iv for iv in fr if sel(iv['frame'])]
        g['play'][name] = {'frames': len(fs), 'busy_mips': stats([iv['busy'] / secs(iv) / 1e6 for iv in fs]),
                           'mhz': stats([iv['cyc'] / secs(iv) / 1e6 for iv in fs]),
                           'tris': stats(col(rs, lambda r: r['op_tris'] + r['pt_tris'] + r['tr_tris']))}

    fp = {}
    for k in ('i_fp_s', 'i_fp_d', 'i_ftrv', 'i_fipr', 'i_fsca_fsrra', 'i_fdiv_s', 'i_fdiv_d', 'i_fpmov', 'i_mul', 'i_mem', 'i_branch'):
        fp[k] = stats(col(rend, lambda r, k=k: r[k]))
    g['ops'] = fp
    tot_busy = sum(col(rend, busy)) or 1
    fpu_ops = sum(r['i_fp_s'] + r['i_fp_d'] + r['i_ftrv'] + r['i_fipr'] + r['i_fsca_fsrra'] + r['i_fdiv_s'] + r['i_fdiv_d'] for r in rend)
    g['fpu_share'] = fpu_ops / tot_busy
    g['fp_double_total'] = sum(r['i_fp_d'] + r['i_fdiv_d'] for r in rend)
    g['ftrv_total'] = sum(r['i_ftrv'] for r in rend)

    cpu_ram = lambda r: (r['ram_fill_B'] + r['ram_wb_B'] + r['ram_wt_B'] + r['ram_unc_rd_B'] + r['ram_unc_wr_B']
                         + r['ic_fill_B'] + r['sq_ram_B'])
    dma_ram = lambda r: r['ch2_ta_B'] + r['ch2_tex_B'] + r['cart_dma_B'] + r['g2_dma_B']
    mbs = lambda f: (lambda r: f(r) * FPS / 1e6)
    g['bw'] = {
        'cpu_ram': stats(col(rend, mbs(cpu_ram))),
        'dma_ram': stats(col(rend, mbs(dma_ram))),
        'ram_total': stats(col(rend, mbs(lambda r: cpu_ram(r) + dma_ram(r)))),
        'ta_in': stats(col(rend, mbs(lambda r: r['sq_ta_B'] + r['ch2_ta_B'] + r['ta_wr_B']))),
        'vram_cpu': stats(col(rend, mbs(lambda r: r['vram_wr_B'] + r['vram_rd_B'] + r['sq_vram_B'] + r['ch2_tex_B']))),
        'cart': stats(col(win, mbs(lambda r: r['cart_dma_B'] + r['cart_pio_B']))),
        'aica_acc': stats(col(rend, lambda r: r['aica_n'] * FPS)),
    }
    g['cache'] = {
        'ic_miss': stats(col(rend, lambda r: r['ic_miss'])),
        'oc_miss': stats(col(rend, lambda r: r['oc_rmiss'] + r['oc_wmiss'])),
    }
    g['mmu_used'] = any(r['mmu_at'] for r in rows)
    ccrs = sorted(set(r['ccr'] for r in win))
    g['ccr_values'] = ['%04X' % c for c in ccrs]
    g['ora_used'] = any(c & 0x20 for c in ccrs)
    g['ocram_acc'] = sum(r['ocram_n'] for r in win)

    tris = lambda r: r['op_tris'] + r['pt_tris'] + r['tr_tris']
    fill = lambda r: r['op_area'] + r['pt_area'] + r['tr_area']
    g['pvr'] = {
        'renders_per_frame': stats(col(win, lambda r: r['renders'])),
        'rtt_frames': sum(1 for r in win if r['rtt'] > 0),
        'tris': stats(col(rend, tris)),
        'op_tris': stats(col(rend, lambda r: r['op_tris'])),
        'pt_tris': stats(col(rend, lambda r: r['pt_tris'])),
        'tr_tris': stats(col(rend, lambda r: r['tr_tris'])),
        'verts': stats(col(rend, lambda r: r['verts'])),
        'overdraw': stats(col(rend, lambda r: fill(r) / SCREEN)),
        'tr_overdraw': stats(col(rend, lambda r: r['tr_area'] / SCREEN)),
        'tex_overdraw': stats(col(rend, lambda r: r['tex_area'] / SCREEN)),
        'tex_KB': stats(col(rend, lambda r: r['tex_B'] / 1024.0)),
        'tex_unique': stats(col(rend, lambda r: r['tex_unique'])),
        'ta_KB': stats(col(rend, lambda r: r['ta_B'] / 1024.0)),
        'mod_tris': stats(col(rend, lambda r: r['mod_tris'])),
        'mod_vols_total': sum(r['mod_vols'] for r in win),
        'twovol_total': sum(r['twovol_strips'] for r in win),
        'shadow_total': sum(r['shadow_strips'] for r in win),
        'autosort_tris_total': sum(r['tr_tris_autosort'] for r in win),
        'tr_tris_total': sum(r['tr_tris'] for r in win),
        'textures_distinct': summ.get('textures_distinct', 0),
        'textures_distinct_MB': summ.get('textures_distinct_B', 0) / 1048576.0,
    }

    h = summ.get('hist', {})
    feat = {}
    if 'textured' in h:
        s, _ = hist_share(h['textured'])
        feat['textured'] = s.get(1, 0.0)
    if 'texfmt' in h:
        feat['texfmt'], _ = hist_share(h['texfmt'], lambda k: TEXFMT[k & 7])
        feat['vq'] = hist_share(h['texfmt'], lambda k: (k >> 3) & 1)[0].get(1, 0.0)
        feat['mipmap'] = hist_share(h['texfmt'], lambda k: (k >> 4) & 1)[0].get(1, 0.0)
        feat['nontwiddled'] = hist_share(h['texfmt'], lambda k: 1 - ((k >> 5) & 1))[0].get(1, 0.0)
        feat['stride'] = hist_share(h['texfmt'], lambda k: (k >> 6) & 1)[0].get(1, 0.0)
    if 'filter' in h:
        feat['filter'], _ = hist_share(h['filter'], lambda k: FILTER[k & 3] + ('+SS' if k & 4 else ''))
    if 'fog' in h:
        feat['fog'] = 1.0 - hist_share(h['fog'])[0].get(2, 0.0)
    if 'offset' in h:
        feat['offset_color'] = hist_share(h['offset'])[0].get(1, 0.0)
    if 'gouraud' in h:
        feat['gouraud'] = hist_share(h['gouraud'])[0].get(1, 0.0)
    if 'twovol' in h:
        feat['two_volume'] = hist_share(h['twovol'])[0].get(1, 0.0)
    if 'shadow' in h:
        feat['shadow'] = hist_share(h['shadow'])[0].get(1, 0.0)
    if 'tr.blend' in h:
        feat['tr_blend'] = dict(list(hist_share(h['tr.blend'])[0].items())[:4])
    if 'texsize' in h:
        feat['texsize'] = dict(list(hist_share(h['texsize'], lambda k: '%dx%d' % (k // 10000, k % 10000))[0].items())[:5])
    if 'render.dims' in h:
        feat['render_dims'] = list(hist_share(h['render.dims'], lambda k: '%dx%d' % (k // 10000, k % 10000))[0].keys())
    regs = {}
    for k, v in h.items():
        if k.startswith('reg.'):
            regs[k[4:]] = ['%08X' % int(x) for x in v.keys()][:6]
    feat['regs'] = regs
    g['features'] = feat
    g['tilemodel'] = tilemodel(win)
    g['aica'] = aica(win)
    g['loops'] = summ.get('loops', [])[:6]
    return g


def aica(win):
    """AICA channel and DSP usage, from the per-sample state the profiler sums per vblank."""
    rs = [r for r in win if r.get('au_n', 0) > 0]
    if not rs:
        return None
    n = sum(r['au_n'] for r in rs)
    ch = sum(r['au_ch'] for r in rs)
    share = lambda k: sum(r[k] for r in rs) / max(1, ch)
    return {
        'arm_share': sum(r['au_arm'] for r in rs) / n,
        'ch_mean': stats([r['au_ch'] / r['au_n'] for r in rs]),
        'ch_max': max(r['au_ch_max'] for r in rs),
        'fmt': {k: share('au_' + k) for k in ('pcm16', 'pcm8', 'adpcm', 'adpcm_st')},
        'lpf_share': share('au_lpf'), 'plfo_share': share('au_plfo'), 'alfo_share': share('au_alfo'),
        'dsp_send_share': share('au_dsp_send'),
        'rate_max': max(r['au_rate_max'] for r in rs) / 1024.0,
        'adpcm_per_sample': {'mean': sum(r['au_adpcm_rate'] for r in rs) / n / 1024.0,
                             'max': max(r['au_adpcm_rate_max'] for r in rs) / 1024.0},
        'wave_per_sample': {'mean': sum(r['au_wave_rate'] for r in rs) / n / 1024.0,
                            'max': max(r['au_wave_rate_max'] for r in rs) / 1024.0},
        'dsp_steps': max(r['au_dsp_steps'] for r in rs), 'dsp_last': max(r['au_dsp_last'] for r in rs),
        'dsp_mrd': max(r['au_dsp_mrd'] for r in rs), 'dsp_mwt': max(r['au_dsp_mwt'] for r in rs),
        'dsp_share': sum(1 for r in rs if r['au_dsp_steps'] > 0) / len(rs),
    }


def tilemodel(win):
    """Per modelled render (rows with tm_n > 0): ISP and TSP clocks, peel passes, texture bytes."""
    rs = [r for r in win if r.get('tm_n', 0) > 0]
    if not rs:
        return None
    budget = PVR_CLOCK / FPS

    def per(fn):
        return stats([fn(r) / r['tm_n'] for r in rs])
    isp_peel = lambda r: ISP_SETUP * (r['tm_op_inst'] + r['tm_tr_inst_pass']) + r['tm_op_rows'] + r['tm_tr_rows_pass']
    isp_once = lambda r: ISP_SETUP * (r['tm_op_inst'] + r['tm_tr_inst']) + r['tm_op_rows'] + r['tm_tr_rows']
    tsp = lambda r: r['tm_shade_op'] + r['tm_shade_tr']
    t = {
        'renders': sum(r['tm_n'] for r in rs),
        'isp_peel_frac': per(lambda r: isp_peel(r) / budget),
        'isp_once_frac': per(lambda r: isp_once(r) / budget),
        'tsp_frac': per(lambda r: tsp(r) / budget),
        'total_frac': per(lambda r: (isp_peel(r) + tsp(r)) / budget),
        'shade_screens': per(lambda r: tsp(r) / max(1, r['tm_pix'])),
        'pass_max': stats([r['tm_pass_max'] for r in rs]),
        'pass_mean_tile': per(lambda r: r['tm_pass_sum'] / max(1.0, r['tm_pix'] / 1024.0)),
        'texels_M': per(lambda r: r['tm_texels'] / 1e6),
        'tex_nc_MB': per(lambda r: r['tm_tex_nc_B'] / 1e6),
    }
    for k in ('64', '256', '1024', '4096', '4096w4'):
        t['tex_MB_' + k] = per(lambda r, k=k: r['tm_miss_' + k] * TEX_LINE / 1e6)
    return t


def fmt(x, d=0):
    if isinstance(x, float):
        return ('%.' + str(d) + 'f') % x
    return str(x)


def pctf(x):
    return '%.0f%%' % (100 * x) if x >= 0.005 else ('<1%' if x > 0 else '0')


def markdown(games, args):
    L = []
    L.append('# Atomiswave workload profile (Flycast, headless, SH-4 interpreter at 200 MHz timing)\n')
    L.append('Measured from vblank %d on. Attract mode runs to vblank %d, then the input script inserts coins, presses start and plays. '
             'A *game frame* is the run of vblanks between two renders (1 vblank at 60 fps, 2 at 30 fps); '
             'gaps of more than %d vblanks without a render count as loading.\n' % (args.skip, args.attract, LOAD_GAP))
    L.append('## SH-4 load per game frame (busy = instructions outside detected idle/wait loops)\n')
    L.append('Clock estimates assume a single-issue core with no dependency stalls, plus %d cycles per busy-time cache-line miss. '
             '"Overrun" is the share of game frames whose busy work would not fit in that frame\'s time at the given clock. '
             '"Worst 1 s" is the heaviest second of continuous rendering. Loading shows emulated seconds and the time the '
             'same busy work would take on the modelled core at 100 MHz.\n' % MISS_PENALTY)
    L.append('| Game | game frames | 60/30 fps | busy MIPS p50 | p99 | est. MHz p50 | p95 | p99 | worst 1 s | overrun @100 | @150 | @200 | loading s | @100 MHz | FPU share | FTRV/vblank p99 | double FP |')
    L.append('|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|')
    for g in games:
        L.append('| %s | %d | %s/%s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |' % (
            g['title'], g['game_frames'], pctf(g['rate']['60']), pctf(g['rate']['30']),
            fmt(g['busy_mips']['p50']), fmt(g['busy_mips']['p99']),
            fmt(g['mhz_1ipc_miss']['p50']), fmt(g['mhz_1ipc_miss']['p95']), fmt(g['mhz_1ipc_miss']['p99']),
            fmt(g['mhz_worst_1s']), pctf(g['overrun']['100']), pctf(g['overrun']['150']), pctf(g['overrun']['200']),
            fmt(g['load']['secs'], 1), fmt(g['load']['secs_100'], 1),
            pctf(g['fpu_share']), fmt(g['ops']['i_ftrv']['p99']), 'yes' if g['fp_double_total'] else 'no'))
    L.append('\n## MMU and caches\n')
    L.append('| Game | MMUCR.AT | P0/U0 data accesses | P0/U0 fetches | SQ flushes via UTLB | UTLB misses | OC-RAM (ORA) | CCR values |')
    L.append('|---|---|---|---|---|---|---|---|')
    for g in games:
        L.append('| %s | %s | %d | %d | %d | %d | %s | %s |' % (
            g['title'], 'on' if g['mmu_used'] else 'off', g['p0_data'], g['p0_ifetch'], g['sq_tlb'], g['sq_tlb_miss'],
            'yes' if g['ora_used'] else 'no', ' '.join(g['ccr_values'])))
    L.append('\n## Bus bandwidth (MB/s, p99 frame)\n')
    L.append('| Game | CPU<->RAM | DMA<->RAM | RAM total | TA input | CPU->VRAM | cart ROM (max) | I-miss/frame p99 | O-miss/frame p99 |')
    L.append('|---|---|---|---|---|---|---|---|---|')
    for g in games:
        b = g['bw']
        L.append('| %s | %s | %s | %s | %s | %s | %s | %s | %s |' % (
            g['title'], fmt(b['cpu_ram']['p99']), fmt(b['dma_ram']['p99']), fmt(b['ram_total']['p99']), fmt(b['ta_in']['p99'], 1),
            fmt(b['vram_cpu']['p99'], 1), fmt(b['cart']['max'], 1), fmt(g['cache']['ic_miss']['p99']), fmt(g['cache']['oc_miss']['p99'])))
    L.append('\n## PowerVR2 load per frame\n')
    L.append('| Game | tris p50 | tris p99 | max | opaque/punch/transl. p99 | overdraw p99 | transl. overdraw p99 | tex KB/frame p99 | TA KB/frame p99 | modvol tris max | autosort tris | RTT frames |')
    L.append('|---|---|---|---|---|---|---|---|---|---|---|---|')
    for g in games:
        p = g['pvr']
        L.append('| %s | %s | %s | %s | %s/%s/%s | %s | %s | %s | %s | %s | %s | %d |' % (
            g['title'], fmt(p['tris']['p50']), fmt(p['tris']['p99']), fmt(p['tris']['max']),
            fmt(p['op_tris']['p99']), fmt(p['pt_tris']['p99']), fmt(p['tr_tris']['p99']),
            fmt(p['overdraw']['p99'], 2), fmt(p['tr_overdraw']['p99'], 2), fmt(p['tex_KB']['p99']), fmt(p['ta_KB']['p99'], 1),
            fmt(p['mod_tris']['max']), pctf(p['autosort_tris_total'] / p['tr_tris_total']) if p['tr_tris_total'] else '-',
            p['rtt_frames']))
    L.append('\n## PowerVR2 features (share of triangles)\n')
    L.append('| Game | textured | formats | VQ | mipmap | non-twiddled | filtering | fog | offset col | two-vol | shadow |')
    L.append('|---|---|---|---|---|---|---|---|---|---|---|')
    for g in games:
        f = g['features']
        fmts = ', '.join('%s %s' % (k, pctf(v)) for k, v in list(f.get('texfmt', {}).items())[:4])
        filt = ', '.join('%s %s' % (k, pctf(v)) for k, v in list(f.get('filter', {}).items())[:3])
        L.append('| %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |' % (
            g['title'], pctf(f.get('textured', 0)), fmts, pctf(f.get('vq', 0)), pctf(f.get('mipmap', 0)),
            pctf(f.get('nontwiddled', 0)), filt, pctf(f.get('fog', 0)), pctf(f.get('offset_color', 0)),
            pctf(f.get('two_volume', 0)), pctf(f.get('shadow', 0))))
    if any(g.get('aica') for g in games):
        L.append('\n## AICA sound\n')
        L.append('Channels = voices playing, sampled at every 44.1 kHz output sample. Format, filter, LFO and DSP-send columns are shares of '
                 'all playing channel-samples. Pitch max = the largest number of wave samples one channel advances per output sample. '
                 'Wave and ADPCM columns = wave-memory samples fetched and ADPCM nibbles decoded per output sample, summed over channels. '
                 'DSP columns = the program in MPRO: non-zero steps of 128, and steps that read or write the delay-line memory.\n')
        L.append('| Game | ARM7 on | ch mean | ch p99 | ch max | PCM16 | PCM8 | ADPCM | ADPCM stream | LPF | pitch LFO | amp LFO | DSP send | pitch max | wave/sample mean | max | ADPCM/sample max | DSP on | DSP steps | mem rd | mem wr |')
        L.append('|' + '---|' * 21)
        for g in games:
            a = g.get('aica')
            if not a:
                continue
            L.append('| %s | %s | %s | %s | %d | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %d | %d | %d |' % (
                g['title'], pctf(a['arm_share']), fmt(a['ch_mean']['mean'], 1), fmt(a['ch_mean']['p99'], 1), a['ch_max'],
                pctf(a['fmt']['pcm16']), pctf(a['fmt']['pcm8']), pctf(a['fmt']['adpcm']), pctf(a['fmt']['adpcm_st']),
                pctf(a['lpf_share']), pctf(a['plfo_share']), pctf(a['alfo_share']), pctf(a['dsp_send_share']),
                fmt(a['rate_max'], 2), fmt(a['wave_per_sample']['mean'], 1), fmt(a['wave_per_sample']['max'], 1),
                fmt(a['adpcm_per_sample']['max'], 1), pctf(a['dsp_share']), a['dsp_steps'], a['dsp_mrd'], a['dsp_mwt']))
    if any(g.get('tilemodel') for g in games):
        L.append('\n## PowerVR2 tile model (per modelled render, p99 unless noted)\n')
        L.append('ISP and TSP columns are the share of one 60 Hz frame at 100 MHz (1.67M clocks): ISP = %d clocks per polygon-tile '
                 'instance plus one clock per 32-pixel tile row, with the translucent list repeated once per peel pass '
                 '("one pass" shows it without the repeats); TSP = one clock per shaded pixel. A 30 fps game has twice the budget. '
                 'Peel passes of a tile = its deepest stack of visible translucent fragments. Texture columns are MB of VRAM read '
                 'per render: without a cache, and with caches of 32-byte lines (2 KB, 8 KB, 32 KB, 128 KB direct-mapped, 128 KB 4-way).\n' % ISP_SETUP)
        L.append('| Game | renders | ISP peel p50 | ISP peel p99 | ISP one pass p99 | TSP p50 | TSP p99 | ISP+TSP p99 | peel passes: tile mean p99 | deepest p99 | texels M | tex MB no cache | 2 KB | 8 KB | 32 KB | 128 KB | 128 KB 4-way |')
        L.append('|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|')
        for g in games:
            t = g.get('tilemodel')
            if not t:
                continue
            pc = lambda x: '%.0f%%' % (100 * x)
            L.append('| %s | %d | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |' % (
                g['title'], t['renders'], pc(t['isp_peel_frac']['p50']), pc(t['isp_peel_frac']['p99']), pc(t['isp_once_frac']['p99']),
                pc(t['tsp_frac']['p50']), pc(t['tsp_frac']['p99']), pc(t['total_frac']['p99']),
                fmt(t['pass_mean_tile']['p99'], 1), fmt(t['pass_max']['p99']), fmt(t['texels_M']['p99'], 1),
                fmt(t['tex_nc_MB']['p99'], 1), fmt(t['tex_MB_64']['p99'], 1), fmt(t['tex_MB_256']['p99'], 1),
                fmt(t['tex_MB_1024']['p99'], 1), fmt(t['tex_MB_4096']['p99'], 1), fmt(t['tex_MB_4096w4']['p99'], 1)))
    L.append('\n## Attract vs. play (p99 per game frame)\n')
    L.append('| Game | attract frames | attract MIPS | attract est. MHz | attract tris | play frames | play MIPS | play est. MHz | play tris |')
    L.append('|---|---|---|---|---|---|---|---|---|')
    for g in games:
        a, p = g['play']['attract'], g['play']['play']
        L.append('| %s | %d | %s | %s | %s | %d | %s | %s | %s |' % (
            g['title'], a['frames'], fmt(a['busy_mips']['p99']), fmt(a['mhz']['p99']), fmt(a['tris']['p99']),
            p['frames'], fmt(p['busy_mips']['p99']), fmt(p['mhz']['p99']), fmt(p['tris']['p99'])))
    return '\n'.join(L) + '\n'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('results')
    ap.add_argument('--skip', type=int, default=600)
    ap.add_argument('--attract', type=int, default=2400)
    ap.add_argument('--out', default=None)
    args = ap.parse_args()
    out = args.out or os.path.join(args.results, 'report')
    games = []
    for path in sorted(glob.glob(os.path.join(args.results, '*.frames.csv'))):
        game = os.path.basename(path)[:-len('.frames.csv')]
        if not os.path.exists(os.path.join(args.results, game + '.summary.json')):
            print('skipping %s (no summary)' % game)
            continue
        rows, summ = load(args.results, game)
        if len(rows) <= args.skip:
            print('skipping %s (only %d frames)' % (game, len(rows)))
            continue
        games.append(analyse(game, rows, summ, args.skip, args.attract))
    games.sort(key=lambda g: -g['mhz_1ipc_miss']['p99'])
    with open(out + '.json', 'w') as f:
        json.dump({'skip': args.skip, 'attract': args.attract, 'games': games}, f, indent=1)
    with open(out + '.md', 'w') as f:
        f.write(markdown(games, args))
    print('wrote %s.md and %s.json (%d games)' % (out, out, len(games)))


if __name__ == '__main__':
    main()
