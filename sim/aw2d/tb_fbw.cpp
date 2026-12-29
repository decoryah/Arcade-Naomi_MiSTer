// tb_fbw.cpp: the frame buffer writer (rtl/aw2d_fbw.sv), 2026-12-26: the 480p marks.
//  1. cmp = 0 (480i, 240p): the writer against the one before (tb_fbw_top.sv), every output compared at every clock,
//     over two parities' tiles of a whole picture, the memory busy at random; no read asked for.
//  2. cmp = 1 (480p): a memory model as the arbiter and the port (a read's 16 beats as they were when it was taken,
//     after a latency; a write burst only with no read outstanding; busy at random); three passes over the picture's
//     tiles, the later ones with half their pixels as the pass before had them. Every beat written must hold the
//     colours sent, with each pixel's top byte 1 if its colour is the one it overwrote and 0 if not; every row read
//     before it is written. Then cmp = 0 again: top bytes 0.
//  3. The clocks a parity takes with cmp 0 and 1 (the sender as fast as the tile core's: a pixel a clock), memory
//     latencies 20 and 40 clocks, the write waiting for reads in flight or not (wovr: the builds' setting). 2 runs
//     with wovr too.
#include "Vtb_fbw_top.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <vector>
#include <deque>
#include <random>

static Vtb_fbw_top *t;
static std::mt19937 rng(11);
static uint64_t cyc;
static int busyPct = 25, lat = 30, gapPct = 10;
static const uint32_t FB = 0x100000;
static std::vector<uint64_t> mem(480 * 512);       // the frame buffer's words
static std::vector<uint8_t> rdSeen(480 * 512);    // 480p: the word's row was read since it was last written
static long mismatches, bad, reads, writes;
static bool lockstep;
static bool wovr;                                 // the arbiter's wovr for this master (on in the builds: AW_DDR_WOVR bit 0, global master 3)

struct Rd { uint64_t at; uint32_t addr; uint64_t d[16]; int beat; };
static std::deque<Rd> rq;
static bool wActive; static uint32_t wAddr; static int wBeat;
static std::vector<uint64_t> expect(480 * 512);    // the colours last sent for each word (top bytes 0)
static std::vector<uint8_t> sent(480 * 512);

struct Px { int x, row; uint32_t rgb; };
static std::deque<Px> q;                          // pixels to send
static Px dl[2]; static bool dv[2];               // the sender's two clocks (fb_ready -> fl_q -> fb_valid)

static void step() {
	// inputs for this clock
	t->in_valid = dv[1]; t->in_x = dl[1].x; t->in_row = dl[1].row; t->in_rgb = dl[1].rgb;
	bool busy = (int)(rng() % 100) < busyPct;
	t->mem_rvalid = 0;
	if (!rq.empty() && cyc >= rq.front().at && (int)(rng() % 100) >= 10) {
		Rd &r = rq.front();
		t->mem_rvalid = 1; t->mem_rdata = r.d[r.beat];
		if (++r.beat == 16) rq.pop_front();
	}
	// a write burst's first beat waits while reads are outstanding (the arbiter)
	bool wStartBlocked = !wActive && !rq.empty() && !wovr;
	t->mem_busy = busy || (t->mem_we && wStartBlocked);
	t->r_mem_busy = t->mem_busy;
	t->clk = 0; t->eval();
	// the outputs before the edge: what the memory takes
	if (lockstep && !t->rst) {
		bool b = t->ready != t->r_ready || t->idle != t->r_idle || t->mem_we != t->r_mem_we || t->mem_rd ||
			(t->mem_we && (t->mem_addr != t->r_mem_addr || t->mem_wdata != t->r_mem_wdata || t->mem_burst != t->r_mem_burst));
		if (b && mismatches++ < 6)
			printf("  clock %llu: new ready %d idle %d we %d rd %d %07x %016llx; old ready %d idle %d we %d %07x %016llx\n",
			       (unsigned long long)cyc, t->ready, t->idle, t->mem_we, t->mem_rd, t->mem_addr, (unsigned long long)t->mem_wdata,
			       t->r_ready, t->r_idle, t->r_mem_we, t->r_mem_addr, (unsigned long long)t->r_mem_wdata);
	}
	if (t->mem_rd && t->mem_we) { if (bad++ < 5) printf("  clock %llu: read and write asked together\n", (unsigned long long)cyc); }
	if (t->mem_rd && !t->mem_busy) {
		Rd r; r.at = cyc + lat; r.addr = t->mem_addr; r.beat = 0;
		if (t->mem_burst != 16 && bad++ < 5) printf("  read burst %d\n", t->mem_burst);
		for (int k = 0; k < 16; k++) { uint32_t a = t->mem_addr - FB + k; r.d[k] = mem[a]; rdSeen[a] = 1; }
		rq.push_back(r); reads++;
	}
	if (t->mem_we && !t->mem_busy) {
		if (!wActive) { wActive = true; wAddr = t->mem_addr; wBeat = 0; if (t->mem_burst != 16 && bad++ < 5) printf("  write burst %d\n", t->mem_burst); }
		uint32_t a = wAddr - FB + wBeat;
		uint64_t w = t->mem_wdata, old = mem[a];
		if (t->cmp) {
			uint64_t want = expect[a] | ((uint64_t)((w & 0xFFFFFF) == (old & 0xFFFFFF)) << 24)
			                          | ((uint64_t)(((w >> 32) & 0xFFFFFF) == ((old >> 32) & 0xFFFFFF)) << 56);
			if (!rdSeen[a] && bad++ < 5) printf("  word %05x written before its row was read\n", a);
			if (w != want && bad++ < 5) printf("  word %05x: %016llx written, %016llx wanted (old %016llx)\n", a,
			                                  (unsigned long long)w, (unsigned long long)want, (unsigned long long)old);
		} else if (w != expect[a] && bad++ < 5)
			printf("  word %05x: %016llx written, %016llx wanted\n", a, (unsigned long long)w, (unsigned long long)expect[a]);
		mem[a] = w; rdSeen[a] = 0; writes++;
		if (++wBeat == 16) wActive = false;
	}
	// the sender: a pixel two clocks after ready was seen, at most one a clock
	dl[1] = dl[0]; dv[1] = dv[0];
	dv[0] = false;
	if (!q.empty() && t->ready && (int)(rng() % 100) >= gapPct) { dl[0] = q.front(); q.pop_front(); dv[0] = true; }
	t->clk = 1; t->eval();
	cyc++;
}

static void reset() {
	t->rst = 1; t->in_valid = 0; dv[0] = dv[1] = false;
	for (int i = 0; i < 10; i++) step();
	t->rst = 0;
}

// a parity's tiles (20 x 15, 32 x 16 pixels each); keep: the chance (in %) a pixel keeps the colour sent last
static void queueParity(int fld, int keep) {
	for (int ty = 0; ty < 15; ty++) for (int tx = 0; tx < 20; tx++) for (int a = 0; a < 512; a++) {
		int x = tx * 32 + (a & 31), row = ty * 32 + 2 * (a >> 5) + fld;
		uint32_t w = row * 512 + (x >> 1);
		uint32_t prev = (uint32_t)((x & 1) ? (expect[w] >> 32) : expect[w]) & 0xFFFFFF;
		bool runKeep = ((x >> 3) + row) % 3 == 0;               // runs of kept pixels too
		uint32_t rgb = (sent[w] && ((int)(rng() % 100) < keep || (keep && runKeep))) ? prev : (rng() & 0xFFFFFF);
		if (x & 1) expect[w] = (expect[w] & 0xFFFFFFFFull) | ((uint64_t)rgb << 32);
		else expect[w] = (expect[w] & ~0xFFFFFFFFull) | rgb;
		q.push_back({x, row, rgb});
		if (x & 1) sent[w] = 1;
	}
}

static uint64_t drain() {
	uint64_t c0 = cyc;
	int quiet = 0;
	while (quiet < 50 && cyc - c0 < 20000000) { step(); quiet = (q.empty() && !dv[0] && !dv[1] && t->idle && rq.empty()) ? quiet + 1 : 0; }
	return cyc - c0 - 50;
}

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	t = new Vtb_fbw_top;
	int fail = 0;
	for (auto &w : mem) w = ((uint64_t)(rng() & 0xFFFFFF) << 32) | (rng() & 0xFFFFFF) | ((uint64_t)(rng() & 1) << 24);

	// 1. cmp = 0 against the writer before
	t->cmp = 0; lockstep = true; reset();
	for (int fld = 0; fld < 2; fld++) { queueParity(fld, 0); drain(); }
	printf("cmp 0 against the writer before, two parities (%ld words written): %s\n", writes,
	       (mismatches || bad) ? "FAIL" : "the same at every clock, nothing read");
	fail |= mismatches || bad;
	lockstep = false;

	// 2. cmp = 1
	bad = 0; reads = writes = 0;
	t->cmp = 1;
	for (int pass = 0; pass < 3; pass++) {
		busyPct = pass == 2 ? 50 : 25; lat = pass == 2 ? 60 : 30;
		for (int fld = 0; fld < 2; fld++) { queueParity(fld, pass ? 50 : 0); drain(); }
	}
	long kept = 0, all = 0;
	for (uint32_t a = 0; a < 480 * 512; a++) if (sent[a]) { all += 2; kept += (mem[a] >> 24 & 1) + (mem[a] >> 56 & 1); }
	printf("cmp 1, three passes (%ld rows read, %ld words written; %ld of %ld pixels marked unchanged at the end): %s\n",
	       reads, writes, kept, all, bad ? "FAIL" : "every word as wanted, every row read first");
	fail |= bad != 0;
	bad = 0; t->cmp = 0; busyPct = 25; lat = 30;
	queueParity(0, 50); drain();
	{
		long marked = 0;
		for (int row = 0; row < 480; row += 2) for (int b = 0; b < 320; b++) marked += (mem[row * 512 + b] >> 24 & 1) + (mem[row * 512 + b] >> 56 & 1);
		printf("cmp 0 again: %s\n", (bad || marked) ? "FAIL" : "top bytes 0");
		fail |= bad || marked;
	}

	// 3. the clocks a parity takes
	gapPct = 0;
	for (int wv = 0; wv < 2; wv++) for (int l : {20, 40}) {
		lat = l; busyPct = 20; wovr = wv;
		uint64_t c[2];
		for (int m = 0; m < 2; m++) { t->cmp = m; queueParity(m, 50); c[m] = drain(); }
		printf("a parity, memory latency %d clocks, busy 20%%, wovr %d: cmp 0 %llu clocks, cmp 1 %llu (%+.1f%%)\n", l, wv,
		       (unsigned long long)c[0], (unsigned long long)c[1], 100.0 * ((double)c[1] / (double)c[0] - 1));
	}
	// 2 again with wovr: every word as wanted
	wovr = true; t->cmp = 1; busyPct = 40; lat = 50; gapPct = 10;
	for (int fld = 0; fld < 2; fld++) { queueParity(fld, 50); drain(); }
	printf("cmp 1 with wovr: %s\n", bad ? "FAIL" : "every word as wanted, every row read first");
	fail |= bad != 0;
	delete t;
	printf(fail ? "FAILED\n" : "all passed\n");
	return fail;
}
