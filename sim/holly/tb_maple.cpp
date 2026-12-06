// tb_maple.cpp: naomi_maple alone (2026-12-05, the bus's time): a Maple list in a main RAM model, the engine started,
// every write to RAM and the end recorded. Run on the old and the new engine: the answers in RAM must be the same; the
// new one writes them, and ends, only after the bus's time.
#include "Vnaomi_maple.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <vector>
#include <string>
static const uint32_t MAIN_BASE = 0x2C00000;            // 64-bit words (aw_pkg, NAOMI): byte 0x36000000
static std::vector<uint64_t> ram(1 << 22);              // 32 MB
static void wr32(uint32_t a, uint32_t v) { uint64_t& q = ram[(a >> 3) & 0x3fffff]; int s = (a & 4) ? 32 : 0; q = (q & ~(0xffffffffull << s)) | ((uint64_t)v << s); }
static uint32_t rd32(uint32_t a) { return (uint32_t)(ram[(a >> 3) & 0x3fffff] >> ((a & 4) ? 32 : 0)); }
int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    Vnaomi_maple* t = new Vnaomi_maple;
    // the frames (Toukon Retsuden 4's, MAME's log): two to bus A (the MIE answers), one to bus B (no device)
    const std::vector<std::vector<uint32_t>> fr = {
        { 0x07002080, 0x90810000, 0x0021F5E5, 0xCB96CB70, 0x700121C6, 0xFE3C003E, 0x81ACCAFF, 0x9ECA46CB },
        { 0x07002080, 0xA0830000, 0x8347CD00, 0x0680A6C3, 0x16200E07, 0xCD003E00, 0x00C38347, 0x20000700 },
        { 0x07002080, 0xB0850000, 0xF18347CD, 0xC38748CD, 0x312180A6, 0x70041186, 0xED000401, 0x700321B0 } };
    const int bus[3] = { 0, 0, 1 };
    uint32_t list = 0x0C100000 & 0x1ffffff, a = list;
    for (size_t k = 0; k < fr.size(); k++) {
        const uint32_t h1 = (k + 1 == fr.size() ? 0x80000000u : 0) | (bus[k] << 16) | (uint32_t)(fr[k].size() - 1);
        wr32(a, h1); wr32(a + 4, 0x0C200000 + 0x400 * (uint32_t)k); a += 8;
        for (uint32_t w : fr[k]) { wr32(a, w); a += 4; }
    }
    for (uint32_t k = 0; k < 3; k++) for (uint32_t i = 0; i < 64; i++) wr32((0x0C200000 & 0x1ffffff) + 0x400 * k + 4 * i, 0xDEADBEEF);
    t->rst = 1; t->mmsel = 1; t->p1 = 0; t->p2 = 0; t->coin = 0; t->test = 0; t->m_busy = 0; t->ee_ld_we = 0;
    for (int i = 0; i < 10; i++) { t->clk = 0; t->eval(); t->clk = 1; t->eval(); }
    t->rst = 0;
    uint64_t clk = 0, firstWr = 0, doneAt = 0; int nWr = 0;
    bool rv = false; uint64_t rq = 0;
    t->mdstar = 0x0C100000; t->start = 1;
    for (clk = 0; clk < 200000000ull && !doneAt; clk++) {
        t->clk = 0; t->eval();
        // memory: a read returns next clock; writes land at once
        const bool rd = t->m_rd, we = t->m_we; const uint32_t ma = t->m_addr; const uint64_t wd = t->m_wdata; const int be = t->m_be;
        t->clk = 1; t->eval();
        t->start = 0;
        t->m_rvalid = rv; t->m_rdata = rq; rv = false;
        if (rd) { rv = true; rq = ram[(ma - MAIN_BASE) & 0x3fffff]; }
        if (we) {
            uint64_t& q = ram[(ma - MAIN_BASE) & 0x3fffff];
            for (int b = 0; b < 8; b++) if (be >> b & 1) q = (q & ~(0xffull << (8 * b))) | (wd & (0xffull << (8 * b)));
            if (!nWr) firstWr = clk; nWr++;
        }
        if (t->done) doneAt = clk;
    }
    printf("writes %d, first at clock %llu, done at clock %llu\n", nWr, (unsigned long long)firstWr, (unsigned long long)doneAt);
    for (uint32_t k = 0; k < 3; k++) {
        printf("answer %u:", k);
        for (uint32_t i = 0; i < 8; i++) printf(" %08X", rd32((0x0C200000 & 0x1ffffff) + 0x400 * k + 4 * i));
        printf("\n");
    }
    delete t;
    return 0;
}
