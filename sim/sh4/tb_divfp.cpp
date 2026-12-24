// tb_divfp: the SH-4 core (trace_top) runs gcc's FPU division helpers, __udivsi3_i4 (default) or __sdivsi3_i4 (-s), as
// Rhythm Tengoku's netboot image has them (0C126060..0C1260B7: they set FPSCR.PR, FLOAT both operands, FDIV DR2,DR0,
// FTRC DR0,FPUL, RTS with LDS.L @R15+,FPSCR in its slot), called the way the game calls them (the divisor loaded in
// JSR's delay slot, STS FPUL,R2 right after the return), on pseudo-random operands; each quotient is checked as it
// retires (STS FPUL,R2). The game links a list as long as one of these quotients (0C110760): a wrong one ran that loop
// for some 10 s over its own code (an illegal instruction at 0C110760, 2026-12-22, board dbg6 capture).
//
// usage: tb_divfp [-n iterations] [-seed n] [-lat n] [-cache: the caches on] [-s: the signed helper] [-v: every result]
#include "Vtrace_top.h"
#include "verilated.h"
#include "busmodel.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>
typedef uint32_t u32;

static std::vector<uint8_t> prog(0x1000), ram(0x200000);		// phys 0x00E00000 (reset) and 0x0C000000 (RAM, 2 MB)
static void put16(u32 a, u32 op)
{
	const u32 p = a & 0x1FFFFFFF;
	std::vector<uint8_t>& m = (p >> 24) == 0x0C ? ram : prog;
	const u32 o = (p >> 24) == 0x0C ? p - 0x0C000000 : p - 0x00E00000;
	m[o] = (uint8_t)op; m[o + 1] = (uint8_t)(op >> 8);
}
static void put32(u32 a, u32 v) { put16(a, v & 0xFFFF); put16(a + 2, v >> 16); }
static u32 rd32(u32 a)
{
	const u32 p = a & 0x1FFFFFFC;
	if (p >= 0x0C000000 && p < 0x0C000000 + ram.size()) { const uint8_t *q = &ram[p - 0x0C000000]; return q[0] | q[1] << 8 | q[2] << 16 | (u32)q[3] << 24; }
	if (p >= 0x00E00000 && p < 0x00E00000 + prog.size()) { const uint8_t *q = &prog[p - 0x00E00000]; return q[0] | q[1] << 8 | q[2] << 16 | (u32)q[3] << 24; }
	return 0x00090009;	// NOPs
}
static void wr32(u32 a, u32 d, u32 strb)
{
	const u32 p = a & 0x1FFFFFFC;
	if (p >= 0x0C000000 && p < 0x0C000000 + ram.size())
		for (int i = 0; i < 4; i++) if (strb >> i & 1) ram[p - 0x0C000000 + i] = (uint8_t)(d >> 8 * i);
}
// MOV.L @(disp,PC),Rn at pc loading the literal at lit
static u32 movl(u32 pc, int n, u32 lit) { return 0xD000 | n << 8 | ((lit - ((pc & ~3u) + 4)) / 4); }

static uint64_t rs = 0x9e3779b97f4a7c15ull;
static u32 rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (u32)rs; }

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	u32 iters = 20000;
	int lat = 1;
	bool cache = false, sgn = false, verbose = false;
	for (int i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "-n")) iters = strtoul(argv[++i], nullptr, 0);
		else if (!strcmp(argv[i], "-seed")) rs ^= (uint64_t)strtoul(argv[++i], nullptr, 0) * 0x2545F4914F6CDD1Dull;
		else if (!strcmp(argv[i], "-lat")) lat = atoi(argv[++i]);
		else if (!strcmp(argv[i], "-cache")) cache = true;
		else if (!strcmp(argv[i], "-s")) sgn = true;
		else if (!strcmp(argv[i], "-v")) verbose = true;
	}
	if (iters > 60000) iters = 60000;
	// the test at the reset address (P2 0xA0E00000), its literals from 0x40
	const u32 P = 0xA0E00000, L = P + 0x40;
	const u32 TABLE = 0x8C010000, HELPERS = 0x8C002060, FN = sgn ? 0x8C002060 : 0x8C002078;
	const u32 main_[] = {
		movl(P + 0x00, 1, L + 0x00),	// 00 R1 = CCR's address
		movl(P + 0x02, 2, L + 0x04),	// 02 R2 = CCR: caches on with -cache, else off
		0x2122,							// 04 MOV.L R2,@R1
		0x0009,							// 06 NOP
		movl(P + 0x08, 15, L + 0x08),	// 08 R15 = stack
		movl(P + 0x0A, 0, L + 0x0C),	// 0A R0 = SR: MD, bank 0, BL and FD clear, IMASK 0
		0x400E,							// 0C LDC R0,SR
		movl(P + 0x0E, 12, L + 0x10),	// 0E R12 = the helper
		movl(P + 0x10, 8, L + 0x14),	// 10 R8 = the operands (dividend, divisor)
		0x0009,							// 12 NOP
		0x6486,							// 14 loop: MOV.L @R8+,R4   the dividend
		0x4C0B,							// 16 JSR @R12
		0x6586,							// 18 MOV.L @R8+,R5         the divisor (in the slot, as the game does)
		0x025A,							// 1A STS FPUL,R2           the quotient (checked as it retires)
		0x7A01,							// 1C ADD #1,R10
		0xAFF9,							// 1E BRA 14
		0x0009,							// 20 NOP
	};
	for (u32 i = 0; i < sizeof main_ / sizeof main_[0]; i++) put16(P + 2 * i, main_[i]);
	const u32 STS = P + 0x1A;
	put32(L + 0x00, 0xFF00001C); put32(L + 0x04, cache ? 0x0000090D : 0); put32(L + 0x08, 0x8C100000);
	put32(L + 0x0C, 0x40000000); put32(L + 0x10, FN); put32(L + 0x14, TABLE);
	// the helpers as the game has them at 0C126060 (__sdivsi3_i4) and 0C126078 (__udivsi3_i4), with their constants
	const u32 h[] = {
		0x4F62, 0xE208, 0x6229, 0x426A, 0x445A, 0xF02D, 0x455A, 0xF22D, 0xF023, 0xF03D, 0x000B, 0x4F66,	// 060 signed
		0xE101, 0x3516, 0x8B11, 0x4F62, 0xC709, 0x4066, 0x4105, 0x241A, 0x445A, 0xF509, 0xF408, 0xF02D,	// 078 unsigned
		0x251A, 0x455A, 0xF22D, 0xF040, 0xF240, 0xF023, 0xF03D, 0x000B, 0x4F66, 0x000B, 0x445A, 0x0009,
		0x0000, 0x0008, 0x0000, 0x0000, 0x0000, 0x41E0, 0x0000, 0x0000,							// 0A8: FPSCR, 2^31
	};
	for (u32 i = 0; i < sizeof h / sizeof h[0]; i++) put16(HELPERS + 2 * i, h[i]);
	// the operands: divisors of every size, dividends random, small, or exact multiples
	std::vector<u32> A(iters), B(iters), Q(iters);
	for (u32 i = 0; i < iters; i++) {
		u32 b, a;
		switch (rnd() % 6) {
		case 0: b = 2 + rnd() % 15; break;
		case 1: b = rnd() & 0xFFFF; break;
		case 2: b = rnd(); break;
		case 3: b = rnd() % 3; break;						// 0, 1 (the helper's own path), 2
		case 4: b = 1u << (rnd() % 32); break;
		default: b = (rnd() & 0xFFF) * 8; break;
		}
		switch (rnd() % 4) {
		case 0: a = rnd() & 0xFFFF; break;
		case 1: a = b * (rnd() % 4096); break;
		case 2: a = b * (rnd() % 4096) - 1; break;
		default: a = rnd(); break;
		}
		if (sgn) {
			if (b == 0 || ((int32_t)a == INT32_MIN && (int32_t)b == -1)) b = 7;
			Q[i] = (u32)((int32_t)a / (int32_t)b);
		}
		else Q[i] = b <= 1 ? a : a / b;
		A[i] = a; B[i] = b;
		put32(TABLE + 8 * i, a); put32(TABLE + 8 * i + 4, b);
	}

	Vtrace_top *top = new Vtrace_top;
	BusModel bus;
	bus.lat = lat;
	bus.read = [](u32 a, u32) { return rd32(a); };
	bus.write = [](u32 a, u32 dd, u32 s, u32) { wr32(a, dd, s); };
	top->clk = 0; top->rst_n = 0; top->req_ready = 0; top->rsp_valid = 0; top->hold_d = 0; top->int_valid = 0;
	top->rsp_fault = 0; top->rsp_two = 0; top->int_level = 0; top->int_code = 0;
	for (int i = 0; i < 4; i++) { top->clk = !top->clk; top->eval(); }
	top->rst_n = 1; top->req_ready = 1;
	u32 done = 0, wrong = 0;
	uint64_t clk = 0;
	while (done < iters && clk < 1000ull * iters + 100000) {
		const bool bValid = top->req_valid, bWrite = top->req_write, bBurst = top->req_burst, bReady = top->rsp_ready;
		const u32 bAddr = top->req_addr, bData = top->req_wdata, bStrb = top->req_wstrb, bSize = top->req_size;
		top->clk = 1; top->eval();
		clk++;
		if (top->ret_valid && !top->ret_part && top->ret_pc == STS) {
			const u32 r = top->ret_we0 && top->ret_r0 == 2 ? top->ret_d0 : top->ret_we1 && top->ret_r1 == 2 ? top->ret_d1 : 0xDEADBEEF;
			if (r != Q[done]) {
				wrong++;
				if (wrong <= 10) printf("  %08X / %08X: %08X, wanted %08X (call %u, clock %llu)\n", A[done], B[done], r, Q[done], done,
										(unsigned long long)clk);
			}
			else if (verbose) printf("  %08X / %08X = %08X\n", A[done], B[done], r);
			done++;
		}
		bus.edge(bValid, bWrite, bBurst, bAddr, bData, bStrb, bSize, bReady);
		top->rsp_valid = bus.rspValid; top->rsp_rdata = bus.rdata;
		top->clk = 0; top->eval();
		top->req_ready = bus.reqReady; top->eval();
	}
	printf("%s: %u divides (%s), %u wrong, %llu clocks\n", wrong || done < iters ? "FAIL" : "PASS", done,
		   sgn ? "__sdivsi3_i4" : "__udivsi3_i4", wrong, (unsigned long long)clk);
	top->final(); delete top;
	return wrong || done < iters ? 1 : 0;
}
