// tb_scan2.cpp: the scan-out's 480p mode (rtl/aw2d_scanout.sv, 2026-12-24), and its 15 kHz modes against the scan-out
// before it (tb_scan2_top.sv).
//  1. 15 kHz: both scan-outs on the same inputs, every output compared at every clock over 14 fields a run, the
//     modes, the fields' order, the filter, the parity and flip changed at random clocks (and the 13.5 MHz ce_spg
//     equal to the old ce_pix). The memory answers the new one's requests, the old one's must be the same.
//  2. 480p: a frame buffer whose every pixel is its own buffer, row and column; with both parities held line n shows
//     row n (flipped: row 479 - n from its last pixel), with one held a missing row the mean of its neighbours (rows
//     1 and 478 for rows 0 and 479); two buffers (fb_base), the one taken at vbl_start shown the whole frame; lines,
//     syncs and the frame's length (858 x 525 samples at 27 MHz, 1,351,350 clocks, the same as a 480i field's mean)
//     checked; a memory busy a third of the time, then half of it with longer waits, `late` counted.
//  3. 480i -> 480p -> 240p -> 480p -> 480i switches: each mode's picture right once it has settled.
//  4. (2026-12-26) 480p with the renderer's marks: every pixel's top byte 1 or 0 (unchanged or not, aw2d_fbw.sv) by a
//     hash of its buffer, row and column; a missing row's pixel is the other buffer's (ob_base) if it and the row
//     above or below are marked, else the row below if only the row above is marked, the row above if only the row
//     below is, else the mean. Without marks (1 and 2) a missing row is the mean as before.
#include "Vtb_scan2_top.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <vector>
#include <random>

static Vtb_scan2_top *t;
static std::mt19937 rng(7);
static uint64_t cyc;
static int busyPct = 33, memWait = 8;
static long reqAddr = -1; static int beats, waitc;
static long lates, mismatches;
static bool markOn;

static uint32_t pix(int b, int row, int col) { return ((uint32_t)b << 20) | ((uint32_t)row << 10) | (uint32_t)col; }
static int mark(int b, int row, int col) { return markOn && ((((uint32_t)row * 2654435761u) ^ ((uint32_t)col * 40503u) ^ ((uint32_t)b * 977u)) >> 9 & 1); }
static uint32_t mpix(int b, int row, int col) { return pix(b, row, col) | ((uint32_t)mark(b, row, col) << 24); }
static uint32_t mean(uint32_t a, uint32_t b) {
	uint32_t r = 0;
	for (int k = 0; k < 3; k++) { uint32_t x = (a >> (8 * k)) & 255, y = (b >> (8 * k)) & 255; r |= ((x + y + 1) >> 1) << (8 * k); }
	return r;
}

// one clock: the memory (64 beats after memWait clocks of a request taken while not busy), then the edge
static void step(bool compare) {
	bool take = t->mem_rd && !t->mem_busy && reqAddr < 0;
	t->mem_rvalid = 0;
	if (reqAddr >= 0) {
		if (waitc > 0) waitc--;
		else {
			long a = reqAddr + beats;
			int b = (int)(a >> 20) - 1; long off = a & 0xFFFFF;
			int row = (int)(off >> 9), beat = (int)(off & 511);
			t->mem_rvalid = 1;
			t->mem_rdata = ((uint64_t)mpix(b, row, 2 * beat + 1) << 32) | mpix(b, row, 2 * beat);
			if (++beats == 64) reqAddr = -1;
		}
	}
	t->clk = 0; t->eval();
	t->clk = 1; t->eval();
	cyc++;
	if (take) { reqAddr = t->mem_addr; beats = 0; waitc = memWait; }
	t->mem_busy = (int)(rng() % 100) < busyPct;
	if (t->late) lates++;
	if (compare && !t->rst) {
		bool bad = t->vbl_start != t->r_vbl_start || t->fld != t->r_fld || t->flt != t->r_flt || t->late != t->r_late ||
			t->ce_pix != t->r_ce_pix || t->ce_spg != t->r_ce_pix || t->hblank != t->r_hblank || t->vblank != t->r_vblank ||
			t->hsync != t->r_hsync || t->vsync != t->r_vsync || t->field != t->r_field || t->rgb != t->r_rgb ||
			t->mem_rd != t->r_mem_rd || (t->mem_rd && t->mem_addr != t->r_mem_addr);
		if (bad && mismatches++ < 8)
			printf("  clock %llu: new vbl %d fld %d flt %d late %d ce %d/%d hb %d vb %d hs %d vs %d f %d rgb %06x rd %d %07x;"
			       " old vbl %d fld %d flt %d late %d ce %d hb %d vb %d hs %d vs %d f %d rgb %06x rd %d %07x\n",
			       (unsigned long long)cyc, t->vbl_start, t->fld, t->flt, t->late, t->ce_pix, t->ce_spg, t->hblank, t->vblank,
			       t->hsync, t->vsync, t->field, t->rgb, t->mem_rd, t->mem_addr, t->r_vbl_start, t->r_fld, t->r_flt,
			       t->r_late, t->r_ce_pix, t->r_hblank, t->r_vblank, t->r_hsync, t->r_vsync, t->r_field, t->r_rgb, t->r_mem_rd,
			       t->r_mem_addr);
	}
}

static void reset() {
	t->rst = 1; for (int i = 0; i < 20; i++) step(false);
	t->rst = 0;
}

// a frame of 480p as shown: [line][x], and its checks
struct Frame { std::vector<uint32_t> px; int lines = 0, hsyncs = 0, vsLines = 0; uint64_t start = 0, len = 0; };

// run until `frames` vertical blanks have passed, keeping the last whole frame; the buffer and the parities held are
// chosen at each vbl_start by pick()
template <class F> static Frame runFrames(int frames, F pick) {
	Frame cur, last; cur.px.assign(480 * 640, 0xFFFFFFFF);
	int line = 0, x = 0, vb = 0; bool inV = true, hsPrev = false, vsPrev = false, vsLine = false;
	uint64_t vbAt = 0;
	while (vb < frames) {
		step(false);
		if (t->vbl_start) {
			if (vbAt) { cur.len = cyc - vbAt; }
			vbAt = cyc; vb++;
			pick();
		}
		if (!t->ce_pix) continue;
		if (t->hsync && !hsPrev) { cur.hsyncs++; if (t->vsync) cur.vsLines++; }
		hsPrev = t->hsync;
		if (t->vsync && !vsPrev) { last = cur; cur = Frame(); cur.px.assign(480 * 640, 0xFFFFFFFF); }
		vsPrev = t->vsync;
		(void)vsLine;
		if (t->vblank) { if (!inV) cur.lines = line; inV = true; line = 0; x = 0; continue; }
		inV = false;
		if (t->hblank) { if (x > 0) { line++; x = 0; } continue; }
		if (line < 480 && x < 640) cur.px[line * 640 + x] = t->rgb;
		x++;
	}
	return last;
}

static int check480(const Frame &f, int b, int mask, int flip, const char *name, int ob = -1) {
	int bad = 0;
	for (int n = 0; n < 480; n++) for (int x = 0; x < 640; x++) {
		int r = flip ? 479 - n : n, c = flip ? 639 - x : x;
		uint32_t want;
		if (mask >> (r & 1) & 1) want = pix(b, r, c);
		else {
			int ra = r == 0 ? 1 : r - 1, rb = r == 479 ? 478 : r + 1;
			uint32_t a = pix(b, ra, c), be = pix(b, rb, c);
			int sa = mark(b, ra, c), sb = mark(b, rb, c), sc = ob >= 0 && mark(ob, r, c);
			want = (sc && (sa || sb)) ? pix(ob, r, c) : (sa && !sb) ? be : (sb && !sa) ? a : mean(a, be);
		}
		uint32_t got = f.px[n * 640 + x];
		if (got != (want & 0xFFFFFF) && bad++ < 5) printf("  %s: line %d x %d: %06x, %06x wanted\n", name, n, x, got, want);
	}
	if (f.lines != 480 || f.hsyncs != 525 || f.vsLines != 3 || f.len != 1351350) {
		printf("  %s: %d lines, %d hsyncs, vsync %d lines, frame %llu clocks\n", name, f.lines, f.hsyncs, f.vsLines,
		       (unsigned long long)f.len);
		bad++;
	}
	printf("%s: %s\n", name, bad ? "FAIL" : "ok");
	return bad != 0;
}

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	t = new Vtb_scan2_top;
	int fail = 0;

	// 1. 15 kHz: the new scan-out against the old
	for (int run = 0; run < 6; run++) {
		t->fb_base = 0x100000; t->ob_base = 0x200000; t->p480 = 0; t->pmask = 3;
		t->p240 = run & 1; t->swap = (run >> 1) & 1; t->filt = run == 2 || run == 4; t->dpar = 0; t->flip = run >= 3;
		mismatches = 0;
		reset();
		// (compared from the first vertical blank after the reset: until then both show a line buffer the run
		// before filled, which the new one reads a pixel earlier)
		long fields = 0; bool vbPrev = false;
		while (fields < 14) {
			step(fields > 0);
			if (t->vblank && !vbPrev) fields++;
			vbPrev = t->vblank;
			if (rng() % 400000 == 0) {
				switch (rng() % 5) {
					case 0: t->p240 ^= 1; break;
					case 1: t->swap ^= 1; break;
					case 2: t->filt ^= 1; break;
					case 3: t->dpar ^= 1; break;
					default: t->flip ^= 1; break;
				}
			}
		}
		printf("15 kHz run %d (p240 %d swap %d filt %d flip %d at the start): %s\n", run, run & 1, (run >> 1) & 1,
		       run == 2 || run == 4, run >= 3, mismatches ? "FAIL" : "the same at every clock");
		if (mismatches) fail = 1;
	}

	// 2. 480p
	t->p240 = 0; t->swap = 0; t->filt = 1; t->dpar = 0; t->p480 = 1;
	const int masks[] = { 3, 1, 2 };
	for (int pass = 0; pass < 2; pass++) {
		busyPct = pass ? 50 : 33; memWait = pass ? 24 : 8;
		for (int flip = 0; flip < 2; flip++) for (int mi = 0; mi < 3; mi++) {
			int m = masks[mi];
			t->flip = flip; t->fb_base = 0x100000; t->ob_base = 0x200000; t->pmask = m;
			lates = 0;
			reset();
			// buffer 1 (0x200000) from the third frame on; the parities held change only at vbl_start
			int nvb = 0;
			Frame f = runFrames(7, [&]() { if (++nvb == 3) { t->fb_base = 0x200000; t->ob_base = 0x100000; } });
			char name[96];
			snprintf(name, sizeof name, "480p mask %d flip %d (memory busy %d%%, %d-clock waits; %ld late)", m, flip, busyPct, memWait, lates);
			fail |= check480(f, 1, m, flip, name);
			if (lates && !pass) { printf("  late lines with the normal memory\n"); fail = 1; }
		}
	}
	busyPct = 33; memWait = 8;

	// 3. mode switches
	{
		t->flip = 0; t->fb_base = 0x100000; t->ob_base = 0x200000; t->pmask = 3; t->p480 = 0; t->p240 = 0; t->filt = 0; t->swap = 0;
		reset();
		const struct { int p480, p240; } seq[] = { {1, 0}, {0, 1}, {1, 0}, {0, 0} };
		for (auto &s : seq) {
			t->p480 = s.p480; t->p240 = s.p240;
			if (s.p480) {
				Frame f = runFrames(6, []() {});
				char name[64]; snprintf(name, sizeof name, "switch to 480p (from %s)", &s == seq ? "480i" : "240p");
				fail |= check480(f, 0, 3, 0, name);
			} else {
				// 15 kHz: 8 fields, then a field's lines must be rows of one parity (240p: dpar 0; 480i: f ^ swap)
				int fields = 0, line = 0, x = 0, bad = 0; bool inV = true, vbPrev = false; long ceN = 0; uint64_t c0 = 0;
				while (fields < 10) {
					step(false);
					if (t->vblank && !vbPrev) { fields++; if (fields == 8) { c0 = cyc; ceN = 0; } }
					vbPrev = t->vblank;
					if (!t->ce_pix) continue;
					ceN++;
					if (t->vblank) { inV = true; line = 0; x = 0; continue; }
					inV = false;
					if (t->hblank) { if (x > 0) { line++; x = 0; } continue; }
					if (fields >= 8 && line < 240 && x < 640) {
						int row = s.p240 ? 2 * line : 2 * line + t->field;
						if (t->rgb != pix(0, row, x) && bad++ < 3) printf("  %s line %d x %d: %06x\n", s.p240 ? "240p" : "480i", line, x, t->rgb);
					}
					x++;
				}
				double rate = (double)ceN / (double)(cyc - c0);
				if (rate < 0.166 || rate > 0.1673) { printf("  pixel rate %.4f of the clock\n", rate); bad++; }
				printf("switch to %s: %s\n", s.p240 ? "240p" : "480i", bad ? "FAIL" : "ok");
				if (bad) fail = 1;
			}
		}
	}
	// 4. 480p with the marks
	markOn = true;
	t->p240 = 0; t->swap = 0; t->filt = 0; t->dpar = 0; t->p480 = 1;
	for (int pass = 0; pass < 2; pass++) {
		busyPct = pass ? 50 : 33; memWait = pass ? 24 : 8;
		for (int flip = 0; flip < 2; flip++) for (int mi = 0; mi < 3; mi++) {
			int m = masks[mi];
			t->flip = flip; t->fb_base = 0x100000; t->ob_base = 0x200000; t->pmask = m;
			lates = 0;
			reset();
			int nvb = 0;
			Frame f = runFrames(7, [&]() { if (++nvb == 3) { t->fb_base = 0x200000; t->ob_base = 0x100000; } });
			char name[112];
			snprintf(name, sizeof name, "480p marked, mask %d flip %d (memory busy %d%%, %d-clock waits; %ld late)", m, flip, busyPct, memWait, lates);
			fail |= check480(f, 1, m, flip, name, 0);
			if (lates && !pass) { printf("  late lines with the normal memory\n"); fail = 1; }
		}
	}
	markOn = false;
	delete t;
	printf(fail ? "FAILED\n" : "all passed\n");
	return fail;
}
