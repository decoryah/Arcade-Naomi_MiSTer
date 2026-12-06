// tb_aicamem.cpp: rtl/aica_top.sv's sound RAM engine with the ARM's data cache, against stale data. The ARM runs a copy
// loop (hand-assembled, below) from sound RAM 0x10000 to 0x20100, 256 bytes round and round (the source in the data
// cache's entries 0-31, the copy in 32-63, so the source's words stay cached between rounds), while the bench writes random words with random byte enables into the source as other
// masters do (the SH-4, the G2 DMA), each signalled a clock later on snd_wr as aw_sys takes it off the DDR3 port. DDR3
// is busy at random and answers reads after a random delay, with the memory as it was when the read was taken. After
// the writes stop and the loop has gone round at least twice more, the copy must equal the source: a word read from a
// stale entry would stay wrong. The voices are idle (no key-on): the ARM has the engine.
//
// usage: Vaica_top [-cycles n] [-seed n] [-busy pct] [-inject per-mille] [-lat min max]
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <vector>
#include <deque>
#include "Vaica_top.h"
#include "verilated.h"

static Vaica_top *t;
static uint64_t rs = 0x9e3779b97f4a7c15ull;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)rs; }
#ifdef NAOMI                                            // (run_aicamem.sh with NAOMI=1: the NAOMI build's 8 MB)
static const uint32_t SND_BASE = 0x3200000;            // aw_pkg: sound RAM's first 64-bit word in DDR3
static const uint32_t SND_WORDS = 1u << 20;             // 8 MB
#else
static const uint32_t SND_BASE = 0x3320000;            // aw_pkg: sound RAM's first 64-bit word in DDR3
static const uint32_t SND_WORDS = 1u << 18;             // 2 MB
#endif
static std::vector<uint64_t> mem(SND_WORDS);
struct Rd { uint64_t data; int wait; };
static std::deque<Rd> rq;
static int busyPct = 30, injectPm = 20, latMin = 10, latMax = 60;
static bool inject = true;
static int sndPending = -1;                             // a write taken this clock, signalled the next
static uint64_t injected, armReads, armWrites;

static uint32_t rd32(uint32_t byte) { return (uint32_t)(mem[byte >> 3] >> (32 * ((byte >> 2) & 1))); }

static void tick()
{
	// snd_wr: last clock's write, as aw_sys's registered copy of the port
	t->snd_wr = sndPending >= 0; t->snd_wr_word = sndPending >= 0 ? (uint32_t)sndPending : 0;
	sndPending = -1;
	t->m_busy = (int)(rnd() % 100) < busyPct;
	t->m_rvalid = 0;
	if (!rq.empty() && --rq.front().wait <= 0) { t->m_rvalid = 1; t->m_rdata = rq.front().data; rq.pop_front(); }
	t->clk = 0; t->eval();
	bool took = false;
	if (!t->m_busy && (t->m_rd || t->m_we)) {
		const uint32_t w = t->m_addr - SND_BASE;
		if (w >= SND_WORDS) { printf("address outside sound RAM: %07x\n", t->m_addr); exit(1); }
		if (t->m_we) {
			for (int b = 0; b < 8; b++)
				if (t->m_be >> b & 1) mem[w] = (mem[w] & ~(0xffull << 8 * b)) | (t->m_wdata & (0xffull << 8 * b));
			sndPending = (int)w; took = true; armWrites++;
		} else {
			const int lat = latMin + (int)(rnd() % (uint32_t)(latMax - latMin + 1));
			for (uint32_t k = 0; k < t->m_burst; k++) rq.push_back({mem[(w + k) & (SND_WORDS - 1)], k ? 1 : lat});
			armReads++;
		}
	}
	// another master's write, in a clock the port did not take the AICA's (the port takes one write a clock)
	if (inject && !took && (int)(rnd() % 1000) < injectPm) {
		const uint32_t w = (0x10000 >> 3) + (rnd() % 32);
		const uint64_t v = ((uint64_t)rnd() << 32) | rnd();
		const uint32_t be = rnd() & 0xff;
		for (int b = 0; b < 8; b++) if (be >> b & 1) mem[w] = (mem[w] & ~(0xffull << 8 * b)) | (v & (0xffull << 8 * b));
		sndPending = (int)w; injected++;
	}
	t->clk = 1; t->eval();
}

static void regWrite(uint32_t addr, uint32_t data)
{
	t->r_req = 1; t->r_we = 1; t->r_addr = addr; t->r_wdata = data; t->r_be = 0xF;
	for (int i = 0; i < 1000 && !t->r_ack; i++) tick();
	tick();
	t->r_req = 0; t->r_we = 0;
	tick();
}

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	uint64_t cycles = 2000000;
	for (int i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "-cycles")) cycles = strtoull(argv[++i], nullptr, 0);
		else if (!strcmp(argv[i], "-seed")) rs ^= strtoull(argv[++i], nullptr, 0) * 0x2545F4914F6CDD1Dull;
		else if (!strcmp(argv[i], "-busy")) busyPct = atoi(argv[++i]);
		else if (!strcmp(argv[i], "-inject")) injectPm = atoi(argv[++i]);
		else if (!strcmp(argv[i], "-lat")) { latMin = atoi(argv[++i]); latMax = atoi(argv[++i]); }
	}
	// the ARM's program at sound RAM 0 (little-endian, two instructions a 64-bit word)
	const uint32_t prog[] = {
		0xE3A00801,   // 00 MOV r0, #0x10000      the source: the data cache's entries 0-31
		0xE3A04802,   // 04 MOV r4, #0x20000
		0xE3844C01,   // 08 ORR r4, r4, #0x100    the copy at 0x20100: entries 32-63 (the source's stay cached)
		0xE3A05000,   // 0C MOV r5, #0
		0xE7901005,   // 10 LDR r1, [r0, r5]      loop
		0xE7841005,   // 14 STR r1, [r4, r5]
		0xE2855004,   // 18 ADD r5, r5, #4
		0xE20550FC,   // 1C AND r5, r5, #0xFC    (256 bytes round)
		0xEAFFFFFA,   // 20 B 10
	};
	for (uint32_t i = 0; i < sizeof prog / 4; i++) mem[i >> 1] |= (uint64_t)prog[i] << (32 * (i & 1));
	for (uint32_t w = 0x10000 >> 3; w < (0x10000 >> 3) + 32; w++) mem[w] = ((uint64_t)rnd() << 32) | rnd();
	t = new Vaica_top;
	t->rst = 1; t->r_req = 0; t->t_req = 0; t->snd_wr = 0;
	for (int i = 0; i < 20; i++) tick();
	t->rst = 0;
	for (int i = 0; i < 20; i++) tick();
	regWrite(0x2C00, 0);                                 // ARMRST off: the ARM starts at 0
	for (uint64_t c = 0; c < cycles; c++) tick();
	inject = false;
	const uint64_t r0 = armWrites;
	for (uint64_t c = 0; c < 400000 && armWrites - r0 < 3 * 64; c++) tick();   // two rounds and more, settled
	for (int i = 0; i < 2000; i++) tick();
	int bad = 0;
	for (uint32_t i = 0; i < 64; i++) {
		const uint32_t a = rd32(0x10000 + 4 * i), b = rd32(0x20100 + 4 * i);
		if (a != b) { if (bad < 5) printf("  word %3u: source %08x, copy %08x\n", i, a, b); bad++; }
	}
	printf("%s: %llu clocks, %llu foreign writes into the source, %llu loop rounds of a word (the ARM's writes), %llu "
		   "reads from DDR3 (the other loads came from the cache); %d of 64 words differ\n", bad ? "FAIL" : "PASS",
		   (unsigned long long)cycles, (unsigned long long)injected, (unsigned long long)armWrites,
		   (unsigned long long)armReads, bad);
	delete t;
	return bad ? 1 : 0;
}
