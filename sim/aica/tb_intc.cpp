// tb_intc.cpp: rtl/aica_intc.sv against a port of Flycast's AICA timers and interrupt code (core/hw/aica/aica.cpp,
// aica.h AicaTimer, core/hw/arm7/arm_mem.cpp L/M), on random sequences: sample ticks, register writes, DMA ends, FIQ
// accepts. Each clock does one thing; after it the FIQ, the SH-4's interrupt and a random register's value must agree.
//
// usage: Vaica_intc [-n clocks] [-seed s]
#include "Vaica_intc.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>

static uint64_t rs = 88172645463325252ull;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)rs; }

struct Model {
    uint8_t cnt[3] = {}, md[3] = {};
    int c_step[3] = { 1, 1, 1 }, m_step[3] = { 1, 1, 1 };
    uint16_t scieb = 0, scipd = 0, mcieb = 0, mcipd = 0;
    uint8_t sclv[3] = {};
    bool interr = false, out = false;
    int aica_l = 0, reg_l = 0;
    int level(uint16_t p) {
        for (int i = 0; i < 11; i++)
            if (p & (1 << i)) {
                int b = i > 7 ? 7 : i;
                return ((sclv[0] >> b) & 1) | (((sclv[1] >> b) & 1) << 1) | (((sclv[2] >> b) & 1) << 2);
            }
        return 0;
    }
    void e68k() { if (!out && interr) { out = true; reg_l = aica_l; } }
    void update() { uint16_t p = scieb & scipd; interr = p != 0; if (interr) aica_l = level(p); e68k(); }
    void sample() {
        for (int t = 0; t < 3; t++)
            if (--c_step[t] == 0) {
                c_step[t] = m_step[t];
                if (++cnt[t] == 0) { scipd |= 1 << (6 + t); mcipd |= 1 << (6 + t); }
            }
        scipd |= 1 << 10; mcipd |= 1 << 10;
        update();
    }
    void dmaEnd() { mcipd |= 16; scipd |= 16; update(); }
    void write(uint16_t a, uint16_t d) {
        switch (a) {
        case 0x2890: case 0x2894: case 0x2898: {
            int t = (a - 0x2890) / 4;
            cnt[t] = d & 0xff; md[t] = (d >> 8) & 7;
            int n = 1 << md[t];
            if (n != m_step[t]) { m_step[t] = n; c_step[t] = n; }
            break;
        }
        case 0x289c: scieb = d & 0x7ff; update(); break;
        case 0x28a0: if (d & 0x20) { scipd |= 0x20; update(); } break;
        case 0x28a4: scipd &= ~d; update(); break;
        case 0x28a8: sclv[0] = d & 0xff; break;
        case 0x28ac: sclv[1] = d & 0xff; break;
        case 0x28b0: sclv[2] = d & 0xff; break;
        case 0x28b4: mcieb = d & 0x7ff; break;
        case 0x28b8: if (d & 0x20) mcipd |= 0x20; break;
        case 0x28bc: mcipd &= ~d; break;
        case 0x2d04: if (d & 1) { out = false; e68k(); } break;
        }
    }
    uint16_t read(uint16_t a) {
        switch (a) {
        case 0x2890: case 0x2894: case 0x2898: { int t = (a - 0x2890) / 4; return (uint16_t)(md[t] << 8 | cnt[t]); }
        case 0x289c: return scieb;
        case 0x28a0: return scipd;
        case 0x28a8: return sclv[0];
        case 0x28ac: return sclv[1];
        case 0x28b0: return sclv[2];
        case 0x28b4: return mcieb;
        case 0x28b8: return mcipd;
        case 0x2d00: return (uint16_t)reg_l;
        default: return 0;
        }
    }
};

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    long n = 2000000;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-n")) n = atol(argv[++i]);
        else if (!strcmp(argv[i], "-seed")) rs ^= (uint64_t)atoi(argv[++i]) * 0x9e3779b97f4a7c15ull;
    }
    static const uint16_t regs[] = { 0x2890, 0x2894, 0x2898, 0x289c, 0x28a0, 0x28a4, 0x28a8, 0x28ac, 0x28b0, 0x28b4,
                                     0x28b8, 0x28bc, 0x2d00, 0x2d04 };
    Vaica_intc *top = new Vaica_intc;
    Model m;
    top->rst = 1; top->sample = 0; top->dma_end = 0; top->we = 0; top->wbe = 3; top->addr = 0; top->wdata = 0;
    for (int i = 0; i < 2; i++) { top->clk = 0; top->eval(); top->clk = 1; top->eval(); }
    top->rst = 0;
    long bad = 0, fiqs = 0, samples = 0, writes = 0;
    for (long c = 0; c < n && bad < 10; c++) {
        top->sample = 0; top->dma_end = 0; top->we = 0;
        const uint32_t r = rnd() % 100;
        uint16_t a = regs[rnd() % 14];
        if (r < 45) { top->sample = 1; m.sample(); samples++; }
        else if (r < 47) { top->dma_end = 1; m.dmaEnd(); }
        else if (r < 70) {
            uint16_t d;
            switch (a) {
            case 0x2890: case 0x2894: case 0x2898: d = (uint16_t)((rnd() % 4 == 0 ? rnd() % 8 : rnd() % 3) << 8 | (0xf0 + rnd() % 16)); break;
            case 0x289c: case 0x28b4: d = (uint16_t)(rnd() & 0x7ff & (rnd() % 2 ? 0x7ff : 0x440)); break;
            case 0x28a0: case 0x28b8: d = (uint16_t)(rnd() & 0x7ff); break;
            case 0x28a4: case 0x28bc: d = (uint16_t)(rnd() % 2 ? 0x040 : rnd() & 0x7ff); break;
            case 0x2d04: d = 1; break;
            default: d = (uint16_t)(rnd() & 0xff); break;
            }
            if (a == 0x2d00) a = 0x2d04;
            top->we = 1; top->addr = a; top->wdata = d; m.write(a, d); writes++;
        }
        top->clk = 0; top->eval(); top->clk = 1; top->eval();
        // after the clock: the outputs, and a register read
        top->we = 0; top->sample = 0; top->dma_end = 0;
        a = regs[rnd() % 14];
        top->addr = a; top->clk = 0; top->eval();
        const uint16_t want = m.read(a);
        const bool sh4 = (m.mcieb & m.mcipd) != 0;
        if (top->fiq != m.out || top->sh4_irq != sh4 || top->rdata != want) {
            if (bad < 5)
                printf("clock %ld: fiq %d/%d sh4 %d/%d read %04x: %04x/%04x\n", c, top->fiq, m.out, top->sh4_irq, sh4, a,
                       top->rdata, want);
            bad++;
        }
        fiqs += m.out;
    }
    printf("%ld clocks (%ld samples, %ld writes), FIQ raised in %ld of them; %ld differ\n", n, samples, writes, fiqs, bad);
    delete top;
    return bad ? 1 : 0;
}
