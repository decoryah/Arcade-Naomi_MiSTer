// tb_sdram.cpp: rtl/sdram_main.sv against a reference copy of main RAM, with the chip model (sim/common/sdram_model.h)
// checking every command's timing. Three ports as the system's masters use them: 0 the CPU's bus (line reads that wrap,
// two lines read ahead, single reads and writes, line writes), 1 a DMA reading (bursts of 1-16 beats), 2 a DMA writing
// (1-16 beats, byte masks). Each read's beats are what the reference held when the read was taken (a transaction runs
// whole before the next is taken). First the latency of a lone read (its row closed, then open).
// Arguments: [clocks] [seed]
#include "Vtb_sdram_top.h"
#include "verilated.h"
#include "sdram_model.h"
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <vector>
#include <random>

static Vtb_sdram_top *top;
static SdramModel sd;
static std::vector<uint8_t> refm;
static std::mt19937 rng;
static uint64_t clk_n = 0, bad = 0;
static uint16_t dq_next = 0;

struct Port
{
	int id;
	bool act = false, rd = false, wrap = false;
	uint32_t addr = 0;
	int n = 0, k = 0, gap = 0;
	std::vector<uint64_t> wd;
	std::vector<uint8_t> be;
	std::deque<uint64_t> expect;
	std::deque<uint64_t> takenAt;
	uint64_t nRd = 0, nWr = 0, bRd = 0, bWr = 0, latSum = 0, latMax = 0, latN = 0;
	bool idle = false;                  // no new transactions (the latency phase)
};
static Port P[3];

static uint32_t rnd(uint32_t n) { return n ? rng() % n : 0; }
static uint64_t rd64(uint32_t w) { uint64_t v = 0; for (int i = 7; i >= 0; i--) v = v << 8 | refm[(size_t)w * 8 + i]; return v; }
static void wr64(uint32_t w, uint64_t v, uint8_t be)
{
	for (int i = 0; i < 8; i++) if (be >> i & 1) refm[(size_t)w * 8 + i] = (uint8_t)(v >> (8 * i));
}
static uint32_t beatWord(const Port &p, int i)
{
	if (!p.wrap) return (p.addr + i) & 0x1FFFFF;
	if (i < 4) return (p.addr & ~3u) | ((p.addr + i) & 3);
	return ((p.addr & ~3u) + i) & 0x1FFFFF;
}
static uint32_t pickAddr()
{
	if (rnd(2)) return 0x40000 + rnd(8192);         // a hot 64 KB
	return rnd(0x200000);
}
static void newTx(Port &p)
{
	p.k = 0; p.wrap = false;
	const uint32_t r = rnd(100);
	if (p.id == 0)
	{
		if (r < 40) { p.rd = true; p.wrap = true; p.n = 4; }
		else if (r < 50) { p.rd = true; p.wrap = true; p.n = 8; }
		else if (r < 70) { p.rd = true; p.n = 1; }
		else if (r < 85) { p.rd = false; p.n = 1; }
		else { p.rd = false; p.n = 4; }
		p.addr = pickAddr();
		if (p.n == 4 && !p.rd) p.addr &= ~3u;
	}
	else if (p.id == 1) { p.rd = true; p.n = 1 + rnd(16); p.addr = pickAddr(); }
	else { p.rd = false; p.n = 1 + rnd(16); p.addr = pickAddr(); }
	if (!p.rd)
	{
		p.wd.resize(p.n); p.be.resize(p.n);
		for (int i = 0; i < p.n; i++)
		{
			p.wd[i] = (uint64_t)rng() << 32 | rng();
			p.be[i] = (p.id == 0 && p.n == 1) ? (rnd(2) ? 0x0F : 0xF0) & (uint8_t)rng() : rnd(4) ? 0xFF : (uint8_t)rng();
		}
	}
	p.act = true;
}

static void drive()
{
	top->p_rd = 0; top->p_we = 0; top->p_wrap = 0;
	uint32_t *addr[3] = { &top->p_addr0, &top->p_addr1, &top->p_addr2 };
	uint8_t *burst[3] = { &top->p_burst0, &top->p_burst1, &top->p_burst2 };
	uint64_t *wdata[3] = { &top->p_wdata0, &top->p_wdata1, &top->p_wdata2 };
	uint8_t *be[3] = { &top->p_be0, &top->p_be1, &top->p_be2 };
	for (int i = 0; i < 3; i++)
	{
		Port &p = P[i];
		*addr[i] = p.addr; *burst[i] = (uint8_t)p.n;
		*wdata[i] = 0; *be[i] = 0;
		if (!p.act) continue;
		if (p.rd) { top->p_rd |= 1 << i; if (p.wrap) top->p_wrap |= 1 << i; }
		else { top->p_we |= 1 << i; *wdata[i] = p.wd[p.k]; *be[i] = p.be[p.k]; }
	}
}

static void cycle()
{
	drive();
	top->sd_dq_i = dq_next;
	top->clk = 0; top->eval();
	// what this edge takes
	const uint8_t busy = top->p_busy;
	bool took[3] = { false, false, false };
	for (int i = 0; i < 3; i++) took[i] = P[i].act && !(busy >> i & 1);
	top->clk = 1; top->eval();
	clk_n++;
	for (int i = 0; i < 3; i++)
	{
		if (!took[i]) continue;
		Port &p = P[i];
		if (p.rd)
		{
			for (int j = 0; j < p.n; j++) p.expect.push_back(rd64(beatWord(p, j)));
			p.nRd++; p.bRd += p.n;
			p.act = false; p.gap = p.id == 0 ? 5 + rnd(40) : p.id == 1 ? rnd(30) : rnd(8);
		}
		else
		{
			wr64(beatWord(p, p.k), p.wd[p.k], p.be[p.k]);
			p.bWr++;
			if (++p.k == p.n) { p.act = false; p.nWr++; p.gap = p.id == 0 ? 5 + rnd(40) : p.id == 1 ? rnd(30) : rnd(8); }
		}
	}
	// read beats back
	for (int i = 0; i < 3; i++)
	{
		if (!(top->p_rvalid >> i & 1)) continue;
		Port &p = P[i];
		if (p.expect.empty()) { if (bad++ < 10) printf("  port %d: a beat nobody asked for at clock %llu\n", i, (unsigned long long)clk_n); continue; }
		if (top->p_rdata != p.expect.front() && bad++ < 10)
			printf("  port %d: read %016llX, want %016llX at clock %llu\n", i, (unsigned long long)top->p_rdata,
				   (unsigned long long)p.expect.front(), (unsigned long long)clk_n);
		p.expect.pop_front();
	}
	dq_next = sd.edge(top->sd_cmd, top->sd_ba, top->sd_a, top->sd_dq_o, top->sd_dq_oe);
	// new transactions
	for (int i = 0; i < 3; i++)
	{
		Port &p = P[i];
		if (p.act || p.idle || !top->ready) continue;
		if (p.gap) { p.gap--; continue; }
		newTx(p);
	}
}

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	const uint64_t clocks = argc > 1 ? strtoull(argv[1], nullptr, 0) : 2000000;
	rng.seed(argc > 2 ? atoi(argv[2]) : 1);
	top = new Vtb_sdram_top;
	sd.initMin = 200;
	sd.refMax = 632;                    // 7.8 us at 81 MHz
	for (int i = 0; i < 3; i++) P[i].id = i;
	refm.resize(16u << 20);
	for (uint32_t b = 0; b < (16u << 20); b++) refm[b] = sd.byte(b);
	top->rst = 1;
	for (int i = 0; i < 4; i++) cycle();
	top->rst = 0;
	uint64_t t0 = clk_n;
	while (!top->ready && clk_n < 100000) cycle();
	printf("ready after %llu clocks\n", (unsigned long long)(clk_n - t0));

	// a lone read's latency: its row closed (after a refresh closed them all), then open
	for (int i = 0; i < 3; i++) P[i].idle = true;
	for (int pass = 0; pass < 2; pass++)
	{
		while (sd.nRef < (uint64_t)(pass + 9)) cycle();     // just after a refresh
		for (int i = 0; i < 20; i++) cycle();
		Port &p = P[0];
		p.rd = true; p.wrap = true; p.n = 4; p.addr = 0x12345; p.act = true; p.k = 0;
		const uint64_t s = clk_n;
		uint64_t t1 = 0, t4 = 0;
		while (t4 == 0)
		{
			const bool was = p.act;
			cycle();
			if (was && !p.act) t1 = clk_n;
			if (top->p_rvalid & 1) { if (p.expect.size() == 3) t4 = clk_n; }
		}
		printf("lone line read: taken %llu clocks after asked, first beat %llu clocks after taken\n",
			   (unsigned long long)(t1 - s), (unsigned long long)(t4 - t1));
		// the same row again
		p.rd = true; p.wrap = true; p.n = 4; p.addr = 0x12349; p.act = true;
		const uint64_t s2 = clk_n;
		uint64_t u1 = 0, u4 = 0;
		while (u4 == 0)
		{
			const bool was = p.act;
			cycle();
			if (was && !p.act) u1 = clk_n;
			if ((top->p_rvalid & 1) && p.expect.size() == 3) u4 = clk_n;
		}
		printf("  the row open: taken %llu clocks after asked, first beat %llu after taken\n",
			   (unsigned long long)(u1 - s2), (unsigned long long)(u4 - u1));
		while (!p.expect.empty()) cycle();
	}
	for (int i = 0; i < 3; i++) { P[i].idle = false; P[i].latSum = P[i].latN = P[i].latMax = 0; P[i].takenAt.clear(); }

	const uint64_t c0 = clk_n;
	while (clk_n - c0 < clocks) cycle();
	for (int i = 0; i < 3; i++) P[i].idle = true;
	for (int i = 0; i < 2000; i++) cycle();
	for (int i = 0; i < 3; i++)
		if (!P[i].expect.empty() && bad++ < 10) printf("  port %d: %zu beats never came\n", i, P[i].expect.size());
	printf("ports: ");
	for (int i = 0; i < 3; i++)
		printf("%d: %llu reads (%llu beats) %llu writes (%llu beats); ", i, (unsigned long long)P[i].nRd,
			   (unsigned long long)P[i].bRd, (unsigned long long)P[i].nWr, (unsigned long long)P[i].bWr);
	printf("\nchip: ACTIVE %llu, READ %llu, WRITE %llu, PRECHARGE %llu, REFRESH %llu; data bus busy %.1f%%\n",
		   (unsigned long long)sd.nAct, (unsigned long long)sd.nRd, (unsigned long long)sd.nWr, (unsigned long long)sd.nPre,
		   (unsigned long long)sd.nRef, 400.0 * (sd.nRd + sd.nWr) / (double)(clk_n - c0));
	// every byte the same
	uint64_t diff = 0;
	for (uint32_t b = 0; b < (16u << 20); b++) if (sd.byte(b) != refm[b] && diff++ < 4) printf("  byte %06X: chip %02X, reference %02X\n", b, sd.byte(b), refm[b]);
	printf("memory: %llu bytes differ\n", (unsigned long long)diff);
	const bool ok = bad == 0 && sd.errors == 0 && diff == 0;
	printf("%s: %llu clocks, %llu read beats wrong, %llu chip timing errors%s%s\n", ok ? "PASS" : "FAIL",
		   (unsigned long long)(clk_n - c0), (unsigned long long)bad, (unsigned long long)sd.errors,
		   sd.errors ? " (first: " : "", sd.errors ? (sd.firstErr + ")").c_str() : "");
	delete top;
	return ok ? 0 : 1;
}
