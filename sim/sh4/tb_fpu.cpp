// tb_fpu.cpp: bench for sh4_fpu (rtl/sh4_fpu.sv). Each operation against the PC's own SSE arithmetic in the mode the
// games use (FPSCR 0x00040000): round to nearest even, denormal operands as zero (MXCSR DAZ), tiny results to zero
// (MXCSR FTZ). FMAC against a fused multiply-add done in 128-bit floats and then rounded the same way. FSRRA against
// Flycast's own code for it (sh4_fpu.cpp: 1.f / sqrtf(x)), run here in the same mode. FIPR and FTRV against the chip
// itself: skmp's model of it, measured on a Dreamcast (../ref/skmp_fpu/sh4_fpu_approx.h, MIT; sh4_fvec.sv), bit for bit,
// NaNs included. Any other NaN result counts as equal to any other (the SH-4 gives 0x7fbfffff).
//
// -rz (2026-12-05): all of it in round toward zero (FPSCR.RM = 1, Toukon Retsuden 4's mode; MXCSR RC = 3, as Flycast
// sets the PC's for it): truncated results, an overflow the largest finite number.
//
// usage: Vsh4_fpu [-n tests per operation] [-seed n] [-op name] [-rz]
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <xmmintrin.h>
#include "Vsh4_fpu.h"
#include "sh4_fpu_approx.h"
#include "verilated.h"

static Vsh4_fpu *top;
static uint64_t rs = 88172645463325252ull;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)rs; }
static uint32_t fb(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }
static float bf(uint32_t u) { float f; memcpy(&f, &u, 4); return f; }
static bool rzm = false;            // round toward zero

// an operand: mostly ordinary numbers near each other, now and then something special
static uint32_t operand(uint32_t near)
{
    switch (rnd() % 16) {
    case 0: { static const uint32_t sp[] = { 0, 0x80000000, 0x7f800000, 0xff800000, 0x7fc00000, 0x7fbfffff, 0x00000001,
                                             0x807fffff, 0x00800000, 0x80800000, 0x7f7fffff, 0xff7fffff, 0x3f800000 };
              return sp[rnd() % 13]; }
    case 1: return rnd();                                           // anything
    case 2: return (near & 0xff800000) | (rnd() & 0x7fffff);        // the same exponent: cancellation
    case 3: return near ^ (rnd() & 7);                              // a few ulps away
    case 4: return (rnd() & 0x80000000) | ((uint32_t)(1 + rnd() % 30) << 23) | (rnd() & 0x7fffff);   // tiny
    case 5: return (rnd() & 0x80000000) | ((uint32_t)(225 + rnd() % 30) << 23) | (rnd() & 0x7fffff); // huge
    default: return (rnd() & 0x80000000) | ((uint32_t)(100 + rnd() % 56) << 23) | (rnd() & 0x7fffff);
    }
}

static bool isnan32(uint32_t x) { return (x & 0x7f800000) == 0x7f800000 && (x & 0x7fffff); }
static uint32_t daz(uint32_t x) { return (x & 0x7f800000) == 0 ? (x & 0x80000000) : x; }

// round a value given exactly as a 128-bit float to single precision: nearest even (rzm: toward zero), tininess after
// rounding with an unbounded exponent, tiny results to zero
static uint32_t round128(__float128 v)
{
    if (v == 0) return 0;
    uint32_t s = v < 0 ? 0x80000000 : 0;
    if (v < 0) v = -v;
    int e = 0;
    while (v >= 2) { v /= 2; e++; }
    while (v < 1) { v *= 2; e--; }
    // v in [1, 2): 24 bits
    __float128 sc = v * 8388608.0;          // 2^23
    __uint128_t m = (__uint128_t)sc;
    __float128 rem = sc - (__float128)m;
    if (!rzm && (rem > 0.5 || (rem == 0.5 && (m & 1)))) m++;
    if (m == ((__uint128_t)1 << 24)) { m >>= 1; e++; }
    int be = e + 127;
    if (be >= 255) return s | (rzm ? 0x7f7fffff : 0x7f800000);
    if (be <= 0) return s;
    return s | ((uint32_t)be << 23) | ((uint32_t)m & 0x7fffff);
}

// the operands presented in an idle clock first, for a go (the unit latches them; int_pipe.sv's read in EX)
static void present()
{
    top->start = 0; top->go = 0; top->cancel = 0;
    top->clk = 0; top->eval(); top->clk = 1; top->eval();
}

// an operation thrown away: started, then cancelled after `after` clocks (0: in the same clock as the start). No done
// may come, then or in the two clocks after. Returns false if one does. early: started by go, the operands presented
// the clock before; cancelled in the go clock, it has go without start, as the pipeline's kill gives it.
static uint64_t cancels;
static bool cancelled(int op, uint32_t a, uint32_t b, uint32_t c, uint32_t i, int after, bool early)
{
    top->op = op; top->a = a; top->b = b; top->c = c; top->i = i;
    for (int k = 0; k < 4; k++) { top->fvn[k] = operand(a); top->fvm[k] = operand(b); }
    for (int k = 0; k < 16; k++) top->xmtrx[k] = operand(c);
    if (early) present();
    top->start = !early || after != 0; top->go = early;
    bool ok = true;
    for (int clk = 0; clk <= after + 2; clk++) {
        top->cancel = clk == after;
        top->clk = 0; top->eval(); top->clk = 1; top->eval();
        top->start = 0; top->go = 0;
        if (top->done && clk >= after) ok = false;     // a done before the cancel is the operation finishing first
        if (top->done && clk < after) { top->cancel = 0; cancels++; return ok; }
    }
    top->cancel = 0;
    if (top->busy) ok = false;
    cancels++;
    return ok;
}

static int run(int op, uint32_t a, uint32_t b, uint32_t c, uint32_t i, uint32_t& res, bool& t, bool early)
{
    top->op = op; top->a = a; top->b = b; top->c = c; top->i = i;
    if (early) present();
    top->start = 1; top->go = early;
    int clk = 0;
    for (;;) {
        top->clk = 0; top->eval(); top->clk = 1; top->eval();
        top->start = 0; top->go = 0;
        clk++;
        if (top->done) break;
        if (clk > 400) { fprintf(stderr, "no result\n"); exit(2); }
    }
    res = top->res; t = top->t;
    return clk;
}

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    int n = 200000, only = -1;
    uint32_t va = 0, vb = 0, vc = 0;
    bool one = false;
    static const char *names[] = { "fadd", "fsub", "fmul", "fdiv", "fsqrt", "fmac", "float", "ftrc", "fcmp/eq", "fcmp/gt",
                                   "fsrra", "fipr", "ftrv" };
    const int NOPS = 13;
    for (int k = 1; k < argc; k++) {
        if (!strcmp(argv[k], "-n")) n = atoi(argv[++k]);
        else if (!strcmp(argv[k], "-seed")) rs = 88172645463325252ull ^ (uint64_t)atoi(argv[++k]) * 0x9e3779b97f4a7c15ull;
        else if (!strcmp(argv[k], "-one")) { one = true; va = strtoul(argv[++k], 0, 16); vb = strtoul(argv[++k], 0, 16); vc = strtoul(argv[++k], 0, 16); }
        else if (!strcmp(argv[k], "-rz")) rzm = true;
        else if (!strcmp(argv[k], "-op")) { const char *o = argv[++k]; for (int j = 0; j < NOPS; j++) if (!strcmp(o, names[j])) only = j; }
    }
    _mm_setcsr(0x1f80 | 0x8000 | 0x0040 | (rzm ? 0x6000 : 0));   // exceptions masked, FTZ, DAZ, round to nearest / zero
    top = new Vsh4_fpu;
    top->rz = rzm;
    top->rst = 1; top->start = 0; top->go = 0; top->cancel = 0;
    for (int k = 0; k < 4; k++) { top->clk = 0; top->eval(); top->clk = 1; top->eval(); }
    top->rst = 0;
    int bad = 0, badCancel = 0;
    for (int op = 0; op < NOPS; op++) {
        if (only >= 0 && op != only) continue;
        int diff = 0, maxclk = 0, maxgo = 0;
        for (int k = 0; k < n; k++) {
            uint32_t a = operand(rnd()), b = operand(a), c = operand(a), i = rnd();
            if (one) { a = va; b = vb; c = vc; }
            if (rnd() % 4 == 0) i = (uint32_t)(int32_t)(rnd() % 2000 - 1000);
            volatile float fa = bf(a), fb_ = bf(b), fc = bf(c);
            uint32_t want = 0, got;
            uint32_t vn[4], vm[4], xm[16], want4[4];
            for (int k = 0; k < 4; k++) { vn[k] = operand(a); vm[k] = operand(vn[k]); }
            for (int k = 0; k < 16; k++) xm[k] = operand(vn[k & 3]);
            for (int k = 0; k < 4; k++) { top->fvn[k] = vn[k]; top->fvm[k] = vm[k]; }
            for (int k = 0; k < 16; k++) top->xmtrx[k] = xm[k];
            bool wt = false, gt;
            switch (op) {
            case 0: want = fb(fb_ + fa); break;
            case 1: want = fb(fb_ - fa); break;
            case 2: want = fb(fb_ * fa); break;
            case 3: want = fb(fb_ / fa); break;
            case 4: want = fb(sqrtf(fb_)); break;
            case 5: {
                uint32_t A = daz(a), B = daz(b), C = daz(c);
                float xa = bf(A), xb = bf(B), xc = bf(C);
                if (std::isinf(xb) && !std::isnan(xa) && !std::isnan(xc) && !std::isinf(xa) && !std::isinf(xc))
                    want = B;                       // a finite product, however large, plus an infinity
                else if (std::isnan(xa) || std::isnan(xb) || std::isnan(xc) || std::isinf(xa) || std::isinf(xb) || std::isinf(xc))
                    want = fb(xc * xa + xb);        // the special cases: no rounding involved
                else if ((__float128)xc * xa + xb == 0)  // a zero product and a zero FRn: the sum of zeros, but FRn a
                    // denormal keeps its sign (sh4_fpu.sv, 2026-12-15: as Flycast gives it)
                    want = (xc * xa == 0 && xb == 0) ? (((b & 0x7f800000) == 0 && (b & 0x7fffff)) ? (b & 0x80000000)
                                                                                           : fb(xc * xa + xb)) : 0;
                else want = round128((__float128)xc * (__float128)xa + (__float128)xb);
                break;
            }
            case 6: want = fb((float)(int32_t)i); break;
            case 7: {
                float x = bf(daz(a));
                if (std::isnan(x)) want = 0x80000000;
                else if (x >= 2147483648.0f) want = 0x7fffffff;
                else if (x < -2147483648.0f) want = 0x80000000;
                else want = (uint32_t)(int32_t)x;
                break;
            }
            case 8: wt = fb_ == fa; break;
            case 9: wt = fb_ > fa; break;
            case 10: { volatile float r = sqrtf(fb_); want = fb(1.f / r); break; }
            case 11:        // the chip: FIPR FVm,FVn
                want = sh4_fipr(vm, vn, rzm);
                break;
            case 12: {      // the chip: FTRV XMTRX,FVn
                uint32_t fv[4] = { vn[0], vn[1], vn[2], vn[3] };
                sh4_ftrv(xm, fv, rzm);
                for (int r = 0; r < 4; r++) want4[r] = fv[r];
                want = want4[3];
                break;
            }
            }
            if (!one && rnd() % 8 == 0) {       // first an operation that is thrown away, at any point
                uint32_t x = rnd();
                int cop = (int)(rnd() % NOPS);
                if (!cancelled(cop, operand(x), operand(x), operand(x), rnd(), (int)(rnd() % 36), rnd() & 1)) {
                    if (badCancel < 5) printf("  cancel: %s gave a done after the cancel, or stayed busy\n", names[cop]);
                    badCancel++;
                }
            }
            for (int k = 0; k < 4; k++) { top->fvn[k] = vn[k]; top->fvm[k] = vm[k]; }   // again: a cancel above changed them
            for (int k = 0; k < 16; k++) top->xmtrx[k] = xm[k];
            const bool early = rnd() & 1;      // half of them by go
            int clk = run(op, a, b, c, i, got, gt, early);
            if (early && clk > maxgo) maxgo = clk;
            if (!early && clk > maxclk) maxclk = clk;
            bool ok;
            if (op == 8 || op == 9) ok = gt == wt;          // the compares: T only
            else if (op == 7) ok = got == want;
            else if (op == 11 || op == 12) ok = got == want;
            else ok = (isnan32(got) && isnan32(want)) || got == want;
            if (op == 12)
                for (int r = 0; r < 4; r++) {
                    const uint32_t g = top->res4[r];
                    if (g != want4[r]) {
                        if (diff < 5) printf("  ftrv row %d: rtl %08x want %08x\n", r, g, want4[r]);
                        ok = false;
                    }
                }
            if (!ok) {
                if (diff < 5)
                    printf("  %s a=%08x b=%08x c=%08x i=%08x: rtl %08x%s want %08x%s\n", names[op], a, b, c, i, got,
                           (op == 8 || op == 9) ? (gt ? " T" : " F") : "", want, (op == 8 || op == 9) ? (wt ? " T" : " F") : "");
                diff++;
            }
        }
        printf("%-8s %d tests, %d differ, at most %d clocks (%d by go)\n", names[op], n, diff, maxclk, maxgo);
        bad += diff;
    }
    printf("cancelled operations: %llu, wrong %d\n", (unsigned long long)cancels, badCancel);
    delete top;
    return bad || badCancel ? 1 : 0;
}
