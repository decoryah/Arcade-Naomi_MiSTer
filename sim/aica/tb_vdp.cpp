// tb_vdp.cpp: rtl/aica_vdp.sv against voice.h (the model that matches Flycast) on random voices: samples and the
// fraction between them, filter state and settings, envelope states, levels and rates drawn from the real tables.
// Every output and every piece of new state must agree.
//
// usage: Vaica_vdp [-n voices] [-seed s]
#include "Vaica_vdp.h"
#include "verilated.h"
#include "voice.h"
#include <cstdio>
#include <cstdlib>

static uint64_t rs = 88172645463325252ull;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)rs; }

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    long n = 200000;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-n")) n = atol(argv[++i]);
        else if (!strcmp(argv[i], "-seed")) rs ^= (uint64_t)atoi(argv[++i]) * 0x9e3779b97f4a7c15ull;
    }
    const aicav::Tables& tb = aicav::tables();
    Vaica_vdp *top = new Vaica_vdp;
    top->rst = 1; top->start = 0;
    for (int i = 0; i < 2; i++) { top->clk = 0; top->eval(); top->clk = 1; top->eval(); }
    top->rst = 0;
    static aicav::Chip chip;
    chip.ram.assign(1 << 21, 0);
    chip.hwRules = true;    // (the rates the RTL is given: as the chip has them)
    long bad = 0, filtered = 0, attacks = 0, ends = 0;
    for (long k = 0; k < n && bad < 10; k++) {
        aicav::Voice& v = chip.v[0];
        // the registers the model reads: VOFF (+28 b6), LPSLNK (+14 b14), FLV1..4 (+30..+3C)
        const bool voff = rnd() % 10 == 0, lpslnk = rnd() % 4 == 0;
        v.setR(0x28, (uint16_t)(voff ? 0x40 : 0));
        v.setR(0x14, (uint16_t)(lpslnk ? 0x4000 : 0));
        for (int j = 1; j < 5; j++) v.setR(0x2c + 4 * j, (uint16_t)(rnd() % 3 == 0 ? 0x1fff : rnd() & 0x1fff));
        v.enabled = true;
        v.s0 = (int16_t)rnd(); v.s1 = (int16_t)rnd();
        v.stepFull = rnd() & 1023;
        v.fegActive = rnd() % 2;
        v.fegValue = ((rnd() & 0x1fff) << 16) | (rnd() & 0xffff);
        v.q = aicav::qtable[rnd() % 32];
        v.prev1 = ((int32_t)(rnd() << 12)) >> 12; v.prev2 = ((int32_t)(rnd() << 12)) >> 12;
        v.fractSave = rnd() % 4 ? -(int32_t)(rnd() & 0x3fffffff) : 0;
        v.alfo = rnd() % 3 ? 0 : rnd() & 255;
        v.aegState = rnd() % 4;
        v.aegVal = v.aegState == aicav::ATTACK ? (int32_t)(rnd() % ((0x280u << 16) + 1)) : (int32_t)(rnd() % ((0x3ffu << 16) + 1));
        if (rnd() % 8 == 0) v.aegVal = v.aegState == aicav::ATTACK ? (int32_t)(rnd() % 0x20000) : (0x3ff << 16) - (int32_t)(rnd() % 0x40000);
        v.DLAtt = rnd() % 766; v.DRAtt = rnd() % 766; v.DSPAtt = rnd() % 766;
        if (rnd() % 4 == 0) { v.DLAtt = rnd() % 64; v.DSPAtt = rnd() % 64; }
        v.attackRate = tb.att[rnd() % 64];
        v.d1Rate = tb.dsr[rnd() % 64]; v.d2Rate = tb.dsr[rnd() % 64]; v.relRate = tb.dsr[rnd() % 64];
        v.decay2Value = (rnd() % 32) << 5;
        v.fegState = rnd() % 4;
        for (int j = 0; j < 4; j++) v.fegRate[j] = tb.dsr[rnd() % 64];
        const uint32_t rate = v.aegState == 0 ? v.attackRate : v.aegState == 1 ? v.d1Rate : v.aegState == 2 ? v.d2Rate : v.relRate;

        // the RTL's inputs, before the model changes anything
        top->s0 = (uint16_t)v.s0; top->s1 = (uint16_t)v.s1; top->fp = v.stepFull & 1023;
        top->feg_on = v.fegActive; top->feg_val = v.fegValue; top->q = (uint32_t)v.q & 0x1fff;
        top->prev1 = (uint32_t)v.prev1 & 0xfffff; top->prev2 = (uint32_t)v.prev2 & 0xfffff; top->fsave = (uint32_t)v.fractSave;
        top->voff = voff; top->alfo = v.alfo; top->aeg_val = (uint32_t)v.aegVal;
        top->att_l = v.DLAtt; top->att_r = v.DRAtt; top->att_d = v.DSPAtt;
        top->aeg_state = v.aegState; top->aeg_rate = rate; top->decay2 = v.decay2Value; top->lpslnk = lpslnk;
        top->feg_state = v.fegState; top->feg_rate = v.fegRate[v.fegState]; top->feg_tgt = v.FLV(v.fegState + 1);
        const int aegState0 = v.aegState;

        // the model: Voice::step's arithmetic, without the address step and the LFO
        const uint32_t fp = v.stepFull & 1023;
        int32_t x = ((v.s0 * (int32_t)(1024 - fp)) >> 10) + ((v.s1 * (int32_t)fp) >> 10);
        x <<= 4;
        const int32_t y = v.lpf(x);
        const int ofs = voff ? 0 : std::min(v.alfo + ((v.aegVal >> 16) >> 2), 255);
        const int iL = ofs + std::min(v.DLAtt, 255 - ofs), iR = ofs + std::min(v.DRAtt, 255 - ofs), iD = ofs + std::min(v.DSPAtt, 255 - ofs);
        const int32_t oL = (int32_t)(((int64_t)y * tb.tl_lut[iL]) >> 19), oR = (int32_t)(((int64_t)y * tb.tl_lut[iR]) >> 19);
        const int32_t oD = (int32_t)(((int64_t)y * tb.tl_lut[iD]) >> 15);
        v.aegStep();
        const bool dis = !v.enabled;
        if (!dis) v.fegStep();
        filtered += v.fegActive; attacks += aegState0 == 0; ends += dis;

        // the RTL
        top->start = 1;
        top->clk = 0; top->eval(); top->clk = 1; top->eval();
        top->start = 0;
        int c = 0;
        while (!top->done && c < 100) { top->clk = 0; top->eval(); top->clk = 1; top->eval(); c++; }
        auto s20 = [](uint32_t u) { return ((int32_t)(u << 12)) >> 12; };
        const bool rel = aegState0 == aicav::DECAY2 && v.aegState == aicav::RELEASE;
        const bool ok = (int32_t)top->o_l == oL && (int32_t)top->o_r == oR && (int32_t)top->o_d == oD
            && s20(top->n_prev1) == v.prev1 && s20(top->n_prev2) == v.prev2 && (int32_t)top->n_fsave == v.fractSave
            && (int32_t)top->n_aeg_val == v.aegVal && top->n_aeg_state == v.aegState && top->n_disable == dis
            && top->n_release == rel && top->n_feg_val == v.fegValue && top->n_feg_state == v.fegState;
        if (!ok) {
            if (bad < 5)
                printf("voice %ld (aeg %d, feg %s): out %d %d %d / %d %d %d; prev %d %d / %d %d; fsave %d / %d; aeg %d %d / %d %d; "
                       "dis %d/%d rel %d/%d; feg %u %d / %u %d\n", k, aegState0, top->feg_on ? "on" : "off",
                       (int32_t)top->o_l, (int32_t)top->o_r, (int32_t)top->o_d, oL, oR, oD, s20(top->n_prev1), s20(top->n_prev2),
                       v.prev1, v.prev2, (int32_t)top->n_fsave, v.fractSave, (int32_t)top->n_aeg_val, top->n_aeg_state, v.aegVal,
                       v.aegState, top->n_disable, dis, top->n_release, rel, top->n_feg_val, top->n_feg_state, v.fegValue,
                       v.fegState);
            bad++;
        }
    }
    printf("%ld voices (%ld through the filter, %ld in attack, %ld ending), %ld differ\n", n, filtered, attacks, ends, bad);
    delete top;
    return bad ? 1 : 0;
}
