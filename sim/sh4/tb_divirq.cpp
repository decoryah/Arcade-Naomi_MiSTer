// tb_divirq: the SH-4 core (trace_top) runs libgcc's signed divide (__sdivsi3: DIV0S, then 32 x ROTCL/DIV1, its state
// in SR's Q, M and T between the steps) on 0..511 / 8 over and over, each quotient checked, while interrupts arrive at
// random clocks and the handler changes Q, M and T (DIV0U, SETT) before its RTE. A quotient that comes out wrong means
// an interrupt in the divide did not get back the SR it left (Knights of Valour's hyinfo.c assertion "xc<64 && zc<64"
// on the board, 2026-11-29, is a quotient of this divide out of range).
//
// usage: tb_divirq [-n iterations] [-seed n] [-gap min max] [-lat n] [-cache: the caches on, the divide run from them]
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

static uint64_t rs = 0x9e3779b97f4a7c15ull;
static u32 rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (u32)rs; }

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	u32 iters = 20000, gapMin = 5, gapMax = 120;
	int lat = 1;
	bool cache = false;
	for (int i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "-n")) iters = strtoul(argv[++i], nullptr, 0);
		else if (!strcmp(argv[i], "-seed")) rs ^= (uint64_t)strtoul(argv[++i], nullptr, 0) * 0x2545F4914F6CDD1Dull;
		else if (!strcmp(argv[i], "-gap")) { gapMin = strtoul(argv[++i], nullptr, 0); gapMax = strtoul(argv[++i], nullptr, 0); }
		else if (!strcmp(argv[i], "-lat")) lat = atoi(argv[++i]);
		else if (!strcmp(argv[i], "-cache")) cache = true;
	}
	// the test at the reset address (P2 0xA0E00000)
	const u32 P = 0xA0E00000;
	const u32 main_[] = {
		0xD10F,		// 00 MOV.L @(40),R1      CCR's address
		0xD210,		// 02 MOV.L @(44),R2      CCR: caches on with -cache, else off
		0x2122,		// 04 MOV.L R2,@R1
		0x0009,		// 06 NOP
		0xD00F,		// 08 MOV.L @(48),R0      VBR
		0x402E,		// 0A LDC R0,VBR
		0xDF0F,		// 0C MOV.L @(4C),R15     stack
		0xD010,		// 0E MOV.L @(50),R0      SR: MD, bank 0, BL clear, IMASK 0
		0x400E,		// 10 LDC R0,SR
		0xD510,		// 12 MOV.L @(54),R5      the divide
		0xD310,		// 14 MOV.L @(58),R3      0x1FF
		0xEA00,		// 16 MOV #0,R10          i
		0xEB00,		// 18 MOV #0,R11          wrong quotients
		0x61A3,		// 1A MOV R10,R1          loop: dividend i & 511
		0x2139,		// 1C AND R3,R1
		0x6613,		// 1E MOV R1,R6
		0xE008,		// 20 MOV #8,R0           divisor
		0x450B,		// 22 JSR @R5
		0x0009,		// 24 NOP
		0x4609,		// 26 SHLR2 R6
		0x4601,		// 28 SHLR R6             the quotient expected
		0x3600,		// 2A CMP/EQ R0,R6
		0x8900,		// 2C BT 30
		0x7B01,		// 2E ADD #1,R11          wrong
		0x7A01,		// 30 ADD #1,R10
		0xAFF2,		// 32 BRA 1A
		0x0009,		// 34 NOP
	};
	for (u32 i = 0; i < sizeof main_ / sizeof main_[0]; i++) put16(P + 2 * i, main_[i]);
	const u32 LOOP = P + 0x1A, WRONG = P + 0x2E, DONE = P + 0x30;
	const u32 VBR = 0x8C001000, DIV = 0x8C002000;
	put32(P + 0x40, 0xFF00001C); put32(P + 0x44, cache ? 0x0000090D : 0); put32(P + 0x48, VBR); put32(P + 0x4C, 0x8C100000);
	put32(P + 0x50, 0x40000000); put32(P + 0x54, DIV); put32(P + 0x58, 0x1FF);
	// libgcc's __sdivsi3 (SH): R1 / R0 -> R0, R2 and R3 kept
	std::vector<u32> d = {0x2008, 0x2F26, 0x8900 /* BT: patched below */, 0x2F36, 0xE200, 0x2127, 0x333A, 0x312A, 0x2307};
	for (int i = 0; i < 32; i++) { d.push_back(0x4124); d.push_back(0x3304); }
	d.insert(d.end(), {0x4124, 0x312E, 0x6013, 0x63F6, 0x000B, 0x62F6});
	const u32 zero = (u32)d.size();
	d.insert(d.end(), {0xAFFE, 0x0009});						// divide by zero: stop here
	d[2] = 0x8900 | ((zero - 2 - 2) & 0xFF);					// BT from word 2 to word zero (target = PC + 4 + 2 disp)
	for (u32 i = 0; i < d.size(); i++) put16(DIV + 2 * i, d[i]);
	// the interrupt handler (VBR + 0x600, register bank 1): Q, M and T changed, then back
	const u32 h[] = {0x0019 /* DIV0U */, 0x0018 /* SETT */, 0xE7FF /* MOV #-1,R7 */, 0x002B /* RTE */, 0x0009};
	for (u32 i = 0; i < 5; i++) put16(VBR + 0x600 + 2 * i, h[i]);

	Vtrace_top *top = new Vtrace_top;
	BusModel bus;
	bus.lat = lat;
	bus.read = [](u32 a, u32) { return rd32(a); };
	bus.write = [](u32 a, u32 dd, u32 s, u32) { wr32(a, dd, s); };
	top->clk = 0; top->rst_n = 0; top->req_ready = 0; top->rsp_valid = 0; top->hold_d = 0; top->int_valid = 0;
	top->rsp_fault = 0; top->rsp_two = 0; top->int_level = 0; top->int_code = 0;
	for (int i = 0; i < 4; i++) { top->clk = !top->clk; top->eval(); }
	top->rst_n = 1; top->req_ready = 1;
	u32 done = 0, wrong = 0, irqs = 0, gap = gapMin + rnd() % (gapMax - gapMin + 1);
	uint64_t clk = 0;
	bool started = false;
	while (done < iters && clk < 2000ull * iters + 100000) {
		const bool bValid = top->req_valid, bWrite = top->req_write, bBurst = top->req_burst, bReady = top->rsp_ready;
		const u32 bAddr = top->req_addr, bData = top->req_wdata, bStrb = top->req_wstrb, bSize = top->req_size;
		const bool ack = top->int_valid && top->int_ack;
		top->clk = 1; top->eval();
		clk++;
		if (top->ret_valid && !top->ret_part) {
			if (top->ret_pc == LOOP) started = true;
			if (top->ret_pc == WRONG) { wrong++; if (wrong <= 5) printf("  wrong quotient at iteration %u (clock %llu)\n", done, (unsigned long long)clk); }
			if (top->ret_pc == DONE) done++;
		}
		bus.edge(bValid, bWrite, bBurst, bAddr, bData, bStrb, bSize, bReady);
		top->rsp_valid = bus.rspValid; top->rsp_rdata = bus.rdata;
		if (ack) { top->int_valid = 0; irqs++; gap = gapMin + rnd() % (gapMax - gapMin + 1); }
		else if (started && !top->int_valid && gap > 0 && --gap == 0) { top->int_valid = 1; top->int_level = 8; top->int_code = 0x320; }
		top->clk = 0; top->eval();
		top->req_ready = bus.reqReady; top->eval();
	}
	printf("%s: %u divides, %u wrong, %u interrupts taken, %llu clocks\n", wrong || done < iters ? "FAIL" : "PASS", done, wrong,
		   irqs, (unsigned long long)clk);
	top->final(); delete top;
	return wrong || done < iters ? 1 : 0;
}
