// tb_nvram.cpp: bench for rtl/aw_nvram.sv (the backup SRAM to and from the SD card). A DDR3 port model (busy at random,
// reads answered after a random delay) holds the 128 KB at SRAM_BASE; the "machine" writes words of it now and then. Each
// round: the SRAM is filled with junk, a game load clears it (clr) and the .nvm comes in as Main_MiSTer sends it (a byte
// at a time, waiting while stall is up; some rounds send no file); the memory must then hold the file (or zeros). Then
// uploads as Main makes them: ioctl_rd strobes far apart, the address moving on after each, every byte checked against
// the memory as it stands. The port is the module's only part of the time (own), as in aw_sys.
//
// -stuck: then a load with the port busy for good (a wedged DDR3 port): the file's download and an upload must still
// finish (the watchdog lets go of stall after 2^20 clocks), never holding Main_MiSTer for longer.
//
// usage: Vaw_nvram [-rounds n] [-seed n] [-busy pct] [-own pct] [-stuck]
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <vector>
#include <deque>
#include "Vaw_nvram.h"
#include "verilated.h"

static Vaw_nvram *t;
static uint64_t rs = 0x9e3779b97f4a7c15ull;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)rs; }
static const uint32_t BASE = 0x3344000;
static std::vector<uint64_t> mem(1 << 14);
struct Rd { uint32_t w; int wait; };
static std::deque<Rd> rq;
static int busyPct = 30, ownPct = 80;
static bool stuck;                      // the port busy for good
static uint64_t clocks;

static void tick()
{
	// the port: busy at random; reads come back in order after a delay
	t->m_busy = stuck || (int)(rnd() % 100) < busyPct;
	t->own = (int)(rnd() % 100) < ownPct;
	t->m_rvalid = 0;
	if (!rq.empty() && --rq.front().wait <= 0) {
		t->m_rvalid = 1; t->m_rdata = mem[rq.front().w]; rq.pop_front();
	}
	t->clk = 0; t->eval();
	if (!t->m_busy && (t->m_we || t->m_rd)) {
		const uint32_t a = t->m_addr - BASE;
		if (a >= (1u << 14)) { printf("address out of the SRAM: %07x\n", t->m_addr); exit(1); }
		if (t->m_we) {
			for (int b = 0; b < 8; b++)
				if (t->m_be >> b & 1) mem[a] = (mem[a] & ~(0xffull << 8 * b)) | (t->m_wdata & (0xffull << 8 * b));
		} else rq.push_back({a, 20 + (int)(rnd() % 200)});
	}
	t->clk = 1; t->eval();
	clocks++;
}
static void wait(int n) { for (int i = 0; i < n; i++) tick(); }
static uint8_t byte(uint32_t a) { return (uint8_t)(mem[a >> 3] >> 8 * (a & 7)); }

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	int rounds = 6;
	bool stuckTest = false;
	for (int i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "-rounds")) rounds = atoi(argv[++i]);
		else if (!strcmp(argv[i], "-seed")) rs ^= (uint64_t)atoi(argv[++i]) * 0x2545F4914F6CDD1Dull;
		else if (!strcmp(argv[i], "-busy")) busyPct = atoi(argv[++i]);
		else if (!strcmp(argv[i], "-own")) ownPct = atoi(argv[++i]);
		else if (!strcmp(argv[i], "-stuck")) stuckTest = true;
	}
	t = new Vaw_nvram;
	t->rst = 1; t->clr = 0; t->dl = 0; t->wr = 0; t->ul = 0; t->addr = 0; t->wdata = 0;
	wait(5);
	t->rst = 0;
	int bad = 0;
	std::vector<uint8_t> file(131072);
	for (int r = 0; r < rounds; r++) {
		for (auto& w : mem) w = ((uint64_t)rnd() << 32) | rnd();     // the last game's junk
		// a load: clear, then the file (or none)
		t->clr = 1; tick(); t->clr = 0;
		while (t->busy) tick();
		const bool hasFile = r % 3 != 2;
		if (hasFile) {
			for (auto& b : file) b = (uint8_t)rnd();
			t->dl = 1;
			for (uint32_t a = 0; a < 131072; a++) {
				while (t->stall) tick();
				t->addr = a; t->wdata = file[a]; t->wr = 1; tick(); t->wr = 0;
				wait(rnd() % 3);
			}
			while (t->stall) tick();
			t->dl = 0; tick();
		}
		int d = 0;
		for (uint32_t a = 0; a < 131072; a++) if (byte(a) != (hasFile ? file[a] : 0)) d++;
		printf("round %d: %s, %d bytes wrong after the load\n", r, hasFile ? "file loaded" : "no file (cleared)", d);
		bad += d;
		// the machine runs a while (writes words), then uploads; the machine writes on during them
		for (int u = 0; u < 2; u++) {
			for (int k = 0; k < 50; k++) mem[rnd() % 16384] = ((uint64_t)rnd() << 32) | rnd();
			t->ul = 1; t->addr = 0;
			int ub = 0;
			for (uint32_t a = 0; a < 131072; a++) {
				t->addr = a;
				wait(30 + rnd() % 60);                       // an SPI transfer's time
				while (t->stall) tick();
				if (t->rdata != byte(a)) { if (ub < 3) printf("  upload byte %05x: %02x, memory %02x\n", a, t->rdata, byte(a)); ub++; }
				// the machine writes a word that has passed (as a game might)
				if (rnd() % 4096 == 0) mem[(a >> 3) > 0 ? (a >> 3) - 1 : 0] ^= 0x5a;
			}
			t->ul = 0; wait(5);
			printf("  upload %d: %d bytes differ\n", u, ub);
			bad += ub;
		}
	}
	if (stuckTest) {
		// a load with the port wedged: the clear never ends; the file's download and an upload as Main makes them
		stuck = true;
		t->clr = 1; tick(); t->clr = 0;
		const uint64_t c0 = clocks;
		uint64_t held = 0;
		auto waitStall = [&]() {
			const uint64_t w0 = clocks;
			while (t->stall) { tick(); if (clocks - w0 > 3000000) { printf("FAIL: stall held for good\n"); exit(1); } }
			if (clocks - w0 > held) held = clocks - w0;
		};
		t->dl = 1;
		for (uint32_t a = 0; a < 131072; a++) { waitStall(); t->addr = a; t->wdata = 0x5a; t->wr = 1; tick(); t->wr = 0; }
		waitStall(); t->dl = 0; tick();
		t->ul = 1;
		for (uint32_t a = 0; a < 131072; a++) { t->addr = a; wait(2); waitStall(); }
		t->ul = 0; wait(5);
		printf("stuck port: the download and an upload went on, %llu clocks, stall held at most %llu clocks\n",
			   (unsigned long long)(clocks - c0), (unsigned long long)held);
		stuck = false;
	}
	printf("%s: %d rounds, %llu clocks, %d wrong\n", bad ? "FAIL" : "PASS", rounds, (unsigned long long)clocks, bad);
	delete t;
	return bad ? 1 : 0;
}
