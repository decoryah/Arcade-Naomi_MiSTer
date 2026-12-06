// tb_vstep.cpp: rtl/aica_vstep.sv against voice.h's Voice::streamStep (the model that matches Flycast) on random
// voices of every format, with loops, ends, loop starts and LPSLNK hit often, and a wave memory that answers after a
// random delay. Every piece of new state must agree.
//
// usage: Vaica_vstep [-n voices] [-seed s]
#include "Vaica_vstep.h"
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
    static aicav::Chip chip;
    chip.ram.resize(1 << 21);
    chip.hwRules = true;    // the RTL's ADPCM step terms (voice.h, as the chip has them)
    for (auto& b : chip.ram) b = (uint8_t)rnd();
    Vaica_vstep *top = new Vaica_vstep;
    top->rst = 1; top->start = 0; top->kon = 0; top->rd_ack = 0;
    for (int i = 0; i < 2; i++) { top->clk = 0; top->eval(); top->clk = 1; top->eval(); }
    top->rst = 0;
    long bad = 0, fmts[5] = {}, ends = 0, wraps = 0, d1s = 0, steps = 0;
    for (long k = 0; k < n && bad < 10; k++) {
        aicav::Voice& v = chip.v[0];
        const bool lpctl = rnd() % 2, lpslnk = rnd() % 4 == 0;
        v.setR(0x00, (uint16_t)(lpctl ? 0x200 : 0));
        v.setR(0x14, (uint16_t)(lpslnk ? 0x4000 : 0));
        v.fmt = rnd() % 5;
        v.SA = rnd() & 0x7fffff;
        if (v.fmt == aicav::PCM16) v.SA &= ~1u;
        v.LEA = rnd() % 3 == 0 ? rnd() % 64 : rnd() & 0xffff;
        v.LSA = rnd() % 5 == 0 ? (v.LEA + 1 + rnd() % 16) & 0xffff : (v.LEA ? rnd() % (v.LEA + 1) : 0);
        v.alignedLEA = (v.LEA + 3) & ~3u;
        v.CA = rnd() % 2 ? (v.LEA > 4 ? v.LEA - 1 - rnd() % 4 : 0) : rnd() % (std::max(v.LEA, v.LSA) + 1);
        const int oct = rnd() % 4 ? (int)(rnd() % 5) - 2 : (int)(rnd() % 16) - 8;
        v.update_rate = 1024 | (rnd() & 0x3ff);
        if (oct < 0) v.update_rate >>= -oct; else v.update_rate <<= oct;
        v.plfoStep = rnd() % 3 ? 1024 : tb.plfo[rnd() % 8][rnd() % 256];
        v.stepFull = rnd() & 1023;
        v.s0 = (int16_t)rnd(); v.s1 = (int16_t)rnd();
        v.lastQuant = 127 + rnd() % (24576 - 127 + 1);
        v.loopstartQuant = 127 + rnd() % (24576 - 127 + 1);
        v.loopstartPrev = (int16_t)rnd();
        v.inLoop = rnd() % 2; v.looped = rnd() % 2;
        v.noise = rnd();
        v.aegState = rnd() % 4;
        v.enabled = true;

        top->fmt = v.fmt; top->sa = v.SA; top->lsa = v.LSA; top->lea = v.LEA; top->lpctl = lpctl; top->lpslnk = lpslnk;
        top->rate = v.update_rate; top->plfo = v.plfoStep; top->aeg_state = v.aegState;
        top->ca = v.CA; top->frac = v.stepFull; top->s0 = (uint16_t)v.s0; top->s1 = (uint16_t)v.s1;
        top->quant = v.lastQuant; top->ls_quant = v.loopstartQuant; top->ls_prev = (uint16_t)v.loopstartPrev;
        top->in_loop = v.inLoop; top->looped = v.looped; top->noise = v.noise;
        const int aeg0 = v.aegState;
        const uint32_t ca0 = v.CA;

        v.streamStep();
        const bool dis = !v.enabled;
        fmts[v.fmt]++; ends += dis; d1s += aeg0 == aicav::ATTACK && v.aegState == aicav::DECAY1;
        wraps += v.looped && !top->looped;
        steps += (v.update_rate * (uint32_t)v.plfoStep) >> 20;

        top->start = 1;
        top->clk = 0; top->eval(); top->clk = 1; top->eval();
        top->start = 0;
        int c = 0, wait = -1;
        while (!top->done && c < 20000) {
            top->clk = 0; top->eval();
            top->rd_ack = 0;
            if (top->rd_req) {
                if (wait < 0) wait = rnd() % 4;
                if (wait-- == 0) {
                    const uint32_t a = top->rd_addr & ((1u << 21) - 1);
                    top->rd_data = top->rd_byte ? (uint16_t)(chip.ram[a] | (rnd() & 0xff00))
                                                : (uint16_t)(chip.ram[a & ~1u] | chip.ram[a | 1u] << 8);
                    top->rd_ack = 1;
                    wait = -1;
                }
            }
            top->clk = 1; top->eval();
            c++;
        }
        const int aeg1 = top->n_disable ? aicav::RELEASE : top->n_decay1 ? aicav::DECAY1 : aeg0;
        const bool ok = top->n_ca == v.CA && top->n_frac == (v.stepFull & 1023) && (int16_t)top->n_s0 == v.s0
            && (int16_t)top->n_s1 == v.s1 && top->n_quant == (uint32_t)v.lastQuant && top->n_ls_quant == (uint32_t)v.loopstartQuant
            && (int16_t)top->n_ls_prev == v.loopstartPrev && top->n_in_loop == v.inLoop && top->n_looped == v.looped
            && top->n_noise == v.noise && top->n_disable == dis && aeg1 == v.aegState;
        if (!ok) {
            if (bad < 5)
                printf("voice %ld fmt %d ca %u lsa %u lea %u lpctl %d lpslnk %d rate %u plfo %d: ca %u/%u s0 %d/%d s1 %d/%d q %u/%u "
                       "lsq %u/%u lsp %d/%d loop %d%d/%d%d noise %08x/%08x dis %d/%d aeg %d/%d\n", k, v.fmt, ca0, v.LSA, v.LEA,
                       lpctl, lpslnk, v.update_rate, v.plfoStep, top->n_ca, v.CA, (int16_t)top->n_s0, v.s0, (int16_t)top->n_s1,
                       v.s1, top->n_quant, v.lastQuant, top->n_ls_quant, v.loopstartQuant, (int16_t)top->n_ls_prev,
                       v.loopstartPrev, top->n_in_loop, top->n_looped, v.inLoop, v.looped, top->n_noise, v.noise,
                       top->n_disable, dis, aeg1, v.aegState);
            bad++;
        }
    }
    printf("%ld voices (PCM16 %ld, PCM8 %ld, ADPCM %ld, long %ld, noise %ld; %ld samples stepped; %ld loop or end, %ld ended, "
           "%ld LPSLNK), %ld differ\n", n, fmts[0], fmts[1], fmts[2], fmts[3], fmts[4], steps, wraps, ends, d1s, bad);
    delete top;
    return bad ? 1 : 0;
}
