// tb_periph.cpp: rtl/sh4/sh4_periph.sv against a reference copy of it (run_periph.sh REF=<file>), clock for clock:
// random reads and writes of every register the module knows (with random byte strobes) and of others, channel-2
// completions, timer ticks, interrupt levels, port A's input, and resets now and then. After a reset both get 70
// idle clocks (the module may hold the bus off while it sets its registers up), then every output is compared at
// every clock: the bus's handshake and read data, the interrupt, DMAC channel 2 and DMAOR, port A, SCIF's output.
// Usage: run_periph.sh [clocks] [seed]
#include "Vtb_periph_top.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>

static unsigned rs = 1;
static unsigned rnd() { rs ^= rs << 13; rs ^= rs >> 17; rs ^= rs << 5; return rs; }

static const unsigned REGS[] = {
	0xFF800000, 0xFF800004, 0xFF800008, 0xFF80000C, 0xFF800010, 0xFF800014, 0xFF800018, 0xFF80001C, 0xFF800020,
	0xFF800024, 0xFF800028, 0xFF80002C, 0xFF800030, 0xFF800040, 0xFF800044, 0xFF800048, 0xFF000030,
	0xFFA00000, 0xFFA00004, 0xFFA00008, 0xFFA0000C, 0xFFA00010, 0xFFA00014, 0xFFA00018, 0xFFA0001C,
	0xFFA00020, 0xFFA00024, 0xFFA00028, 0xFFA0002C, 0xFFA00030, 0xFFA00034, 0xFFA00038, 0xFFA0003C, 0xFFA00040,
	0xFFD00000, 0xFFD00004, 0xFFD00008, 0xFFD0000C, 0xFFD80000, 0xFFD80004, 0xFFD80008, 0xFFD8000C, 0xFFD80010,
	0xFFD80014, 0xFFD80018, 0xFFD8001C, 0xFFD80020, 0xFFD80024, 0xFFD80028,
	0xFFE80000, 0xFFE80004, 0xFFE80008, 0xFFE8000C, 0xFFE80010, 0xFFE80018, 0xFFE80020, 0xFFE80024,
	0xFFE00000, 0xFFE00004, 0xFFE00008, 0xFFE0000C, 0xFFE00010, 0xFFE00018, 0xFFE0001C,
	0xFF800050, 0xFFA00044, 0xFFD00010, 0xFFE80028, 0xFFE00020, 0xFFC00000, 0x1F000000,
};

int main(int argc, char **argv)
{
	const long clocks = (argc > 1) ? atol(argv[1]) : 2000000;
	rs = (argc > 2) ? (unsigned)atol(argv[2]) : 7;
	if (!rs) rs = 1;
	Verilated::commandArgs(argc, argv);
	Vtb_periph_top *t = new Vtb_periph_top;
	long fails = 0, reads = 0, writes = 0, resets = 0;
	int quiet = 0;                       // idle clocks left after a reset (no request, no comparison)
	bool waiting = false;                // a request is out, its answer not yet taken
	t->clk = 0; t->rst_n = 0; t->eval();
	for (long c = 0; c < clocks && fails < 10; c++)
	{
		// the inputs for this clock
		if (rnd() % 200000 == 0 || c == 0) { t->rst_n = 0; quiet = 72; waiting = false; resets++; }
		else if (quiet == 70) t->rst_n = 1;
		t->pclk_tick = rnd() % 3 == 0;
		if (rnd() % 50 == 0) t->irl = rnd() & 15;
		t->ch2_done = rnd() % 300 == 0;
		t->ch2_len = (rnd() % 64) * 32;
		if (rnd() % 20 == 0) t->pdtra_in = rnd();
		t->rsp_ready = rnd() % 4 != 0;
		if (quiet) { t->req_valid = 0; quiet--; }
		else if (!waiting && !t->req_valid && rnd() % 3 == 0)
		{
			t->req_valid = 1;
			t->req_write = rnd() % 5 < 2;
			t->req_addr = REGS[rnd() % (sizeof REGS / sizeof REGS[0])] | (rnd() % 8 == 0 ? (rnd() & 3) : 0);
			t->req_wdata = (rnd() % 4 == 0) ? 0 : rnd();
			t->req_wstrb = (rnd() % 3 == 0) ? (rnd() & 15) : 15;
			if (t->req_write) writes++; else reads++;
		}
		t->clk = 0; t->eval();
		const bool cmp = t->rst_n && quiet == 0;
		if (cmp)
		{
			bool bad = t->req_ready != 0 && t->req_ready != 3;
			bad |= t->rsp_valid != 0 && t->rsp_valid != 3;
			if (t->rsp_valid == 3 && t->rsp_rdata[0] != t->rsp_rdata[1]) bad = true;
			bad |= (t->int_valid != 0 && t->int_valid != 3);
			if (t->int_valid == 3 && (t->int_level[0] != t->int_level[1] || t->int_code[0] != t->int_code[1])) bad = true;
			bad |= t->sar2[0] != t->sar2[1] || t->tcr2[0] != t->tcr2[1] || t->chcr2[0] != t->chcr2[1] ||
				t->dmaor[0] != t->dmaor[1] || t->pdtra[0] != t->pdtra[1] || t->pctra[0] != t->pctra[1];
			bad |= (t->tx_valid != 0 && t->tx_valid != 3) || (t->tx_valid == 3 && t->tx_data[0] != t->tx_data[1]);
			if (bad)
			{
				fails++;
				printf("clock %ld: addr %08X %s data %08X strobes %X: ready %u valid %u rdata %08X / ref %08X, "
					"int %u/%u, SAR2 %08X/%08X CHCR2 %08X/%08X\n", c, t->req_addr, t->req_write ? "write" : "read",
					t->req_wdata, t->req_wstrb, t->req_ready, t->rsp_valid, t->rsp_rdata[0], t->rsp_rdata[1],
					t->int_valid & 1, t->int_valid >> 1, t->sar2[0], t->sar2[1], t->chcr2[0], t->chcr2[1]);
			}
		}
		// the handshake as the master sees it (both answer alike, or the comparison above said so)
		const bool take = t->req_valid && (t->req_ready & 1);
		const bool done = (t->rsp_valid & 1) && t->rsp_ready;
		t->clk = 1; t->eval();
		if (take) { t->req_valid = 0; waiting = true; }
		if (done) waiting = false;
	}
	printf("%s: %ld clocks, %ld reads, %ld writes, %ld resets; %ld clocks differ\n", fails ? "FAIL" : "PASS", clocks,
		reads, writes, resets, fails);
	delete t;
	return fails ? 1 : 0;
}
