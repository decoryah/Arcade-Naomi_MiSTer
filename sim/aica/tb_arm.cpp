// tb_arm.cpp: rtl/aica_arm.sv against Flycast's ARM7 interpreter, instruction by instruction, on a trace of a game's
// sound driver (../work/awprof/tool, AWPROF_ARM_TRACE; the trace holds the game's sound RAM: never commit one).
//
// The core starts from the trace's first state (registers of every mode, CPSR, SPSRs, the sound RAM). At every
// instruction fetch its registers r0..r14 of the current mode, pc and CPSR must equal the trace's state before that
// instruction. Every load is answered from the trace (the SH-4 changes sound RAM while the ARM runs, and the AICA's
// registers are not modelled here), checked for address and size; every store is checked for address, size and value.
// An FIQ is raised where the trace shows the interpreter entering FIQ mode at 0x1c.
//
// usage: Vaica_arm <trace.bin> [-n steps] [-v]
#include "Vaica_arm.h"
#include "Vaica_arm___024root.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

static Vaica_arm *top;
struct Rec { char t; uint32_t v[18]; };     // 'S': pc, op, cpsr, r0..r14; 'R'/'W': addr, size, value
static std::vector<uint8_t> ram;
static std::vector<Rec> recs;

static int phys(int n, int m)
{
    if (n < 8) return n;
    if (m == 0x11 && n != 15) return 16 + n - 8;
    if (n < 13) return n;
    switch (m) {
    case 0x12: return 23 + (n - 13);
    case 0x13: return 25 + (n - 13);
    case 0x17: return 27 + (n - 13);
    case 0x1b: return 29 + (n - 13);
    default: return n;
    }
}
static uint32_t rd32(uint32_t a) { a &= (uint32_t)ram.size() - 4; uint32_t v; memcpy(&v, &ram[a], 4); return v; }
static uint32_t rotl(uint32_t v, int s) { return s ? (v << s) | (v >> (32 - s)) : v; }

static uint32_t cpsrOf()
{
    auto *r = top->rootp;
    return (uint32_t)r->aica_arm__DOT__fn << 31 | (uint32_t)r->aica_arm__DOT__fz << 30 | (uint32_t)r->aica_arm__DOT__fc << 29
         | (uint32_t)r->aica_arm__DOT__fv << 28 | (uint32_t)r->aica_arm__DOT__fi << 7 | (uint32_t)r->aica_arm__DOT__ff << 6
         | r->aica_arm__DOT__mode;
}

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    if (argc < 2) { fprintf(stderr, "usage: Vaica_arm <trace.bin> [-n steps] [-v]\n"); return 2; }
    long maxSteps = -1;
    bool verbose = false;
    for (int i = 2; i < argc; i++) {
        if (!strcmp(argv[i], "-n")) maxSteps = atol(argv[++i]);
        else if (!strcmp(argv[i], "-v")) verbose = true;
    }
    FILE *f = fopen(argv[1], "rb");
    uint32_t head[2], nreg;
    if (!f || fread(head, 4, 2, f) != 2 || head[0] != 0x31415741) { fprintf(stderr, "not an ARM trace\n"); return 2; }
    ram.resize(head[1]);
    if (fread(ram.data(), 1, ram.size(), f) != ram.size() || fread(&nreg, 4, 1, f) != 1 || nreg < 50) return 2;
    std::vector<uint32_t> fr(nreg);
    if (fread(fr.data(), 4, nreg, f) != nreg) return 2;
    for (;;) {
        int c = fgetc(f);
        if (c == EOF) break;
        Rec r{};
        r.t = (char)c;
        size_t n = c == 'S' ? 18 : 3;
        if (fread(r.v, 4, n, f) != n) break;
        recs.push_back(r);
    }
    fclose(f);
    if (recs.empty() || recs[0].t != 'S') { fprintf(stderr, "no steps in the trace\n"); return 2; }

    top = new Vaica_arm;
    top->rst = 1; top->ce = 1; top->fiq = 0; top->mem_ack = 0;
    for (int i = 0; i < 2; i++) { top->clk = 0; top->eval(); top->clk = 1; top->eval(); }
    top->rst = 0;

    // the first state: Flycast's arm_Reg[] (current mode's r0..r14 in 0..14, other banks in their slots)
    auto *R = top->rootp;
    const Rec& s0 = recs[0];
    const int m0 = s0.v[2] & 0x1f;
    auto &rf = R->aica_arm__DOT__rf;
    for (int i = 0; i < 31; i++) rf[i] = 0;
    for (int i = 0; i < 15; i++) rf[phys(i, m0)] = s0.v[3 + i];
    if (m0 == 0x11) for (int i = 0; i < 5; i++) rf[8 + i] = fr[37 + i];        // user r8..r12 sit in the FIQ slots
    else for (int i = 0; i < 7; i++) rf[16 + i] = fr[37 + i];
    if (m0 != 0x10 && m0 != 0x1f) { rf[13] = fr[26]; rf[14] = fr[27]; }
    const int slot13[5][3] = { { 0x12, 18, 23 }, { 0x13, 28, 25 }, { 0x17, 31, 27 }, { 0x1b, 34, 29 }, { 0, 0, 0 } };
    for (int k = 0; k < 4; k++)
        if (m0 != slot13[k][0]) { rf[slot13[k][2]] = fr[slot13[k][1]]; rf[slot13[k][2] + 1] = fr[slot13[k][1] + 1]; }
    auto &sp = R->aica_arm__DOT__spsr;
    sp[0] = fr[44]; sp[1] = fr[20]; sp[2] = fr[30]; sp[3] = fr[33]; sp[4] = fr[36];
    const int cur = m0 == 0x11 ? 0 : m0 == 0x12 ? 1 : m0 == 0x13 ? 2 : m0 == 0x17 ? 3 : m0 == 0x1b ? 4 : -1;
    if (cur >= 0) sp[cur] = fr[17];
    R->aica_arm__DOT__pc = s0.v[0];
    R->aica_arm__DOT__fn = s0.v[2] >> 31 & 1; R->aica_arm__DOT__fz = s0.v[2] >> 30 & 1;
    R->aica_arm__DOT__fc = s0.v[2] >> 29 & 1; R->aica_arm__DOT__fv = s0.v[2] >> 28 & 1;
    R->aica_arm__DOT__fi = s0.v[2] >> 7 & 1;  R->aica_arm__DOT__ff = s0.v[2] >> 6 & 1;
    R->aica_arm__DOT__mode = m0;

    size_t p = 0;                   // the next record to meet
    long steps = 0, bad = 0, fiqs = 0, codeChanged = 0;
    static long cover[17];
    static const char *coverName[17] = { "mul", "mla", "mrs", "msr", "dp to pc with S", "shift by register", "data processing",
        "ldr", "ldrb", "str", "strb", "ldm", "stm", "ldm/stm with S", "b", "bl", "other" };
    uint64_t clocks = 0;
    uint32_t lastPc = 0, lastOp = 0;
    bool done = false;
    while (!done && bad < 5) {
        top->clk = 0; top->eval();
        top->mem_ack = 0;
        if (top->mem_req) {
            const uint32_t a = top->mem_addr;
            if (top->mem_fetch) {
                if (p >= recs.size() || (maxSteps >= 0 && steps >= maxSteps)) { done = true; break; }
                const Rec& s = recs[p];
                if (s.t != 'S') {
                    printf("step %ld: Flycast made a %s at %06x (size %u, value %08x) that the core did not, after %06x %08x\n",
                           steps, s.t == 'R' ? "load" : "store", s.v[0], s.v[1], s.v[2], lastPc, lastOp);
                    bad++;
                    while (p < recs.size() && recs[p].t != 'S') p++;
                    continue;
                }
                // compare the state before this instruction
                const int m = R->aica_arm__DOT__mode;
                bool ok = R->aica_arm__DOT__pc == s.v[0] && cpsrOf() == s.v[2];
                for (int i = 0; i < 15; i++) ok = ok && rf[phys(i, m)] == s.v[3 + i];
                if (!ok) {
                    printf("step %ld, after %06x %08x: core pc %06x cpsr %08x, Flycast pc %06x cpsr %08x\n", steps, lastPc,
                           lastOp, (unsigned)R->aica_arm__DOT__pc, cpsrOf(), s.v[0], s.v[2]);
                    for (int i = 0; i < 15; i++)
                        if (rf[phys(i, m)] != s.v[3 + i]) printf("   r%d: core %08x, Flycast %08x\n", i, (unsigned)rf[phys(i, m)], s.v[3 + i]);
                    bad++;
                    // carry on from Flycast's state
                    R->aica_arm__DOT__pc = s.v[0];
                    for (int i = 0; i < 15; i++) rf[phys(i, m)] = s.v[3 + i];
                }
                if (rd32(a) != s.v[1]) codeChanged++;   // code the SH-4 loaded after the snapshot: fetched from the trace
                if (verbose) printf("%7ld %06x %08x\n", steps, s.v[0], s.v[1]);
                lastPc = s.v[0]; lastOp = s.v[1];
                {   // coverage: what kinds of instruction the comparison went through (condition passed or not)
                    const uint32_t o = s.v[1];
                    int k;
                    if ((o & 0x0fc000f0) == 0x00000090) k = (o >> 21 & 1) ? 1 : 0;                 // mla, mul
                    else if ((o & 0x0fbf0fff) == 0x010f0000) k = 2;                                // mrs
                    else if ((o & 0x0db0f000) == 0x0120f000) k = 3;                                // msr
                    else if ((o & 0x0c000000) == 0x00000000) k = ((o & 0x0000f000) == 0x0000f000 && (o >> 20 & 1)) ? 4  // dp to pc with S
                                                               : (!(o >> 25 & 1) && (o >> 4 & 1)) ? 5 : 6;  // shift by register, other dp
                    else if ((o & 0x0c000000) == 0x04000000) k = (o >> 20 & 1) ? ((o >> 22 & 1) ? 8 : 7) : ((o >> 22 & 1) ? 10 : 9);
                    else if ((o & 0x0e000000) == 0x08000000) k = (o >> 22 & 1) ? 13 : (o >> 20 & 1) ? 11 : 12;    // ldm, stm, with S
                    else if ((o & 0x0e000000) == 0x0a000000) k = (o >> 24 & 1) ? 15 : 14;           // b, bl
                    else k = 16;
                    cover[k]++;
                }
                top->mem_rdata = s.v[1];
                top->mem_ack = 1;
                p++; steps++;
                // an FIQ where Flycast took one before its next instruction
                size_t q = p;
                while (q < recs.size() && recs[q].t != 'S') q++;
                top->fiq = q < recs.size() && recs[q].v[0] == 0x1c && (recs[q].v[2] & 0x1f) == 0x11 && (s.v[2] & 0x1f) != 0x11;
                fiqs += top->fiq;
            } else {
                const bool we = top->mem_we, byte = top->mem_byte;
                if (p >= recs.size() || (maxSteps >= 0 && steps >= maxSteps)) { done = true; break; }  // past the trace's end
                if (recs[p].t != (we ? 'W' : 'R')) {
                    printf("step %ld: the core made a %s at %06x that Flycast did not (after %06x %08x)\n", steps,
                           we ? "store" : "load", a, lastPc, lastOp);
                    bad++;
                    top->mem_rdata = we ? 0 : rd32(a & ~3u);
                    top->mem_ack = 1;
                } else {
                    const Rec& r = recs[p++];
                    const uint32_t sz = byte ? 1 : 4;
                    bool ok = r.v[0] == a && r.v[1] == sz;
                    if (we) {
                        const uint32_t want = byte ? (r.v[2] & 0xff) : r.v[2];
                        const uint32_t got = byte ? (top->mem_wdata & 0xff) : top->mem_wdata;
                        ok = ok && want == got;
                        if (byte) ram[a & (ram.size() - 1)] = (uint8_t)got;
                        else { uint32_t w = got; memcpy(&ram[(a & ~3u) & (ram.size() - 1)], &w, 4); }
                        if (!ok) printf("step %ld (%06x %08x): store core %06x/%u %08x, Flycast %06x/%u %08x\n", steps, lastPc,
                                        lastOp, a, sz, got, r.v[0], r.v[1], want);
                    } else {
                        top->mem_rdata = byte ? (r.v[2] & 0xff) << (8 * (a & 3)) : rotl(r.v[2], 8 * (a & 3));
                        if (!ok) printf("step %ld (%06x %08x): load core %06x/%u, Flycast %06x/%u\n", steps, lastPc, lastOp,
                                        a, sz, r.v[0], r.v[1]);
                    }
                    if (!ok) bad++;
                    top->mem_ack = 1;
                }
            }
        }
        top->clk = 1; top->eval();
        clocks++;
    }
    printf("%ld instructions compared, %ld FIQs, %ld differ; %.2f clocks an instruction; %ld fetched where the SH-4 "
           "had rewritten the code since the snapshot\n", steps, fiqs, bad, steps ? (double)clocks / steps : 0.0, codeChanged);
    printf("covered:");
    for (int k = 0; k < 17; k++) printf(" %s %ld%s", coverName[k], cover[k], k < 16 ? "," : "\n");
    delete top;
    return bad ? 1 : 0;
}
