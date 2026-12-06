// tb_ch2.cpp: the CH2 DMA engine (rtl/holly_ch2.sv) against what Flycast's DMAC_Ch2St does: random transfers into the
// tile accelerator's FIFO (every word checked in order against main RAM, the FIFO taking words at random), into video
// memory over the 64-bit and the 32-bit texture paths (every byte of video memory checked against a model that writes
// through pvr_map32), the YUV path (read and dropped), a source that wraps at the end of main RAM, a source outside area 3
// and a DMAOR that forbids the transfer. Build and run: run_ch2.sh [transfers].
// NAOMI=1 (the NAOMI's 32 MB main RAM and its YUV converter): the YUV path against Flycast's YUV_data and
// YUV_ConvertMacroBlock (pvr_mem.cpp) copied below: every byte of video memory, TA_YUV_TEX_CNT when the transfer is done
// and the converter's ISTNRM bit 6 pulses; whole pictures in pieces that split macroblocks, a picture's data going on
// past its last macroblock (the converter starts over), and random pictures and transfers.
#include "Vtb_ch2_top.h"
#include "verilated.h"
#include "ddr3port.h"
#include <cstdio>
#include <cstring>
#include <vector>

typedef uint32_t u32;
static Vtb_ch2_top *t;
static Ddr3Port ddr;
static int checks, fails;
static uint64_t clocks;

#ifdef NAOMI
static const uint64_t MAIN = 0x38000000, VRAM = 0x3A000000;     // byte addresses of the window's areas
static const u32 MAINMASK = 0x1ffffff;                          // 32 MB
#else
static const uint64_t MAIN = 0x38000000, VRAM = 0x39000000;
static const u32 MAINMASK = 0xffffff;                           // 16 MB
#endif
#ifdef NAOMI
static const u32 VSIZE = 0x1000000;                             // video memory: 16 MB
#else
static const u32 VSIZE = 0x800000;                              // 8 MB
#endif
static std::vector<uint8_t> vref(VSIZE);                        // video memory as it should be

static uint32_t rng = 777;
static uint32_t rnd() { rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5; return rng; }

static int readyPct = 70;
static std::vector<u32> taGot;
static int yuvDone;                                             // the converter's done pulses seen
static int yuvTotal;                                            // macroblocks the model converted

// the YUV converter as Flycast's (pvr_mem.cpp), on vref; it starts over at a macroblock's start when the last
// picture's macroblocks are all done (Flycast checks that at each YUV_data call: the same for whole transfers)
struct YuvModel
{
	u32 base = 0, size = 0;                     // TA_YUV_TEX_BASE, the sizes (u 5:0, v 11:6)
	u32 dest = 0, cnt = 0, blocks = 0, xsize = 0, xcur = 0, idx = 0;
	int irq = 0;
	uint8_t buf[384];
	void init()
	{
		dest = base & 0xFFFFF8; cnt = 0;
		const u32 u = size & 63, v = (size >> 6) & 63;
		blocks = (u + 1) * (v + 1); xsize = (u + 1) * 16; xcur = 0; idx = 0;
	}
	void block8x8(const uint8_t *inuv, const uint8_t *iny, u32 o)
	{
		u32 l0 = o, l1 = o + xsize * 2;
		for (int y = 0; y < 8; y += 2)
		{
			for (int x = 0; x < 8; x += 2)
			{
				const uint8_t uu = inuv[0], vv = inuv[64];
				vref[(l0 + 0) & (VSIZE - 1)] = uu; vref[(l0 + 1) & (VSIZE - 1)] = iny[0];
				vref[(l0 + 2) & (VSIZE - 1)] = vv; vref[(l0 + 3) & (VSIZE - 1)] = iny[1];
				vref[(l1 + 0) & (VSIZE - 1)] = uu; vref[(l1 + 1) & (VSIZE - 1)] = iny[8];
				vref[(l1 + 2) & (VSIZE - 1)] = vv; vref[(l1 + 3) & (VSIZE - 1)] = iny[9];
				inuv += 1; iny += 2; l0 += 4; l1 += 4;
			}
			iny += 8; inuv += 4;
			l0 += xsize * 4 - 8 * 2; l1 += xsize * 4 - 8 * 2;
		}
	}
	void convert()
	{
		cnt++;
		const uint8_t *inuv = buf, *iny = buf + 128;
		block8x8(inuv + 0, iny + 0, dest);
		block8x8(inuv + 4, iny + 64, dest + 8 * 2);
		block8x8(inuv + 32, iny + 128, dest + xsize * 8 * 2);
		block8x8(inuv + 36, iny + 192, dest + xsize * 8 * 2 + 8 * 2);
		dest += 32; xcur += 16;
		if (xcur == xsize) { dest += 15 * xsize * 2; xcur = 0; }
		if (cnt == blocks) irq++;
	}
	void byte(uint8_t b)
	{
		if (idx == 0 && cnt == blocks) init();
		buf[idx++] = b;
		if (idx == 384) { convert(); idx = 0; yuvTotal++; }
	}
} ym;

// a TA_YUV_TEX_BASE / TA_YUV_TEX_CTRL write: the converter starts over
static void yuvInit(u32 base, u32 size);
static int yuvBlocks() { return yuvTotal; }

static void tick()
{
	ddr.before();
	t->ddr_busy = ddr.busy;
	t->ddr_dout_ready = ddr.doutReady;
	t->ddr_dout = ddr.dout;
	t->ta_ready = (int)(rnd() % 100) < readyPct;
	t->clk = 0; t->eval();
	if (t->ta_valid && t->ta_ready) taGot.push_back(t->ta_data);
	ddr.after(t->ddr_rd, t->ddr_we, t->ddr_addr, t->ddr_burst, t->ddr_din, t->ddr_be);
	t->clk = 1; t->eval();
#ifdef NAOMI
	if (t->yuv_done) yuvDone++;
	t->yuv_init = 0;
#endif
	t->start = 0;
	clocks++;
}

static void yuvInit(u32 base, u32 size)
{
#ifdef NAOMI
	t->yuv_base = base & 0xFFFFF8; t->yuv_size = size; t->yuv_init = 1;
	tick();
#endif
	ym.base = base; ym.size = size; ym.init();
}

static void expect(bool ok, const char *what, u32 got, u32 want)
{
	checks++;
	if (!ok) { fails++; printf("  FAIL %s: %08X (want %08X)\n", what, got, want); }
}

static u32 map32(u32 o)
{
	o &= 0x7fffff;
	return (o & 3) | ((o & 0x3ffffc) << 1) | (((o >> 22) & 1) << 2);
}

// one transfer; returns false if it never finished
static bool run(u32 sar2, u32 stat, u32 len, bool lm0, bool lm1, u32 dmaor, int &n_ta, bool quiet)
{
	taGot.clear();
	const u32 len_eff = len & 0x00ffffe0;
	t->sar2 = sar2; t->c2dstat = stat & 0x03ffffe0; t->c2dlen = len_eff; t->dmaor = dmaor;
	t->lmmode0 = lm0; t->lmmode1 = lm1;
	t->start = 1;
	tick();
	uint64_t lim = clocks + 200000 + 64ull * len_eff;
	bool done = false;
	u32 stat_end = 0, moved = 0, ycntDone = 0;
	const int yd0 = yuvDone, yirq0 = ym.irq;
	while (clocks < lim && !done)
	{
		tick();
		if (t->done) { done = true; stat_end = t->stat_end; moved = t->moved; ycntDone = t->yuv_cnt; }
	}
	for (int i = 0; i < 200; i++) tick();          // anything after done would show
	if (dmaor != 0x8201 && (dmaor & 0xffff8201) != 0x8201)
	{
		expect(!done, "a DMAOR that forbids it: no done", done, 0);
		return true;
	}
	expect(done, "done", done, 1);
	if (!done) return false;
	const u32 src = sar2 & 0x1fffffe0;
	if ((src >> 26) != 3)
	{
		expect(moved == 0, "a source outside area 3: nothing moved", moved, 0);
		expect(taGot.empty(), "  and nothing into the FIFO", (u32)taGot.size(), 0);
		return true;
	}
	expect(moved == len_eff, "bytes moved", moved, len_eff);
	const u32 dst = stat & 0x01ffffe0;
	if (!(dst & 0x01000000))
	{
		if (dst & 0x00800000)
		{
			expect(taGot.empty(), "YUV path: nothing into the polygon FIFO", (u32)taGot.size(), 0);
#ifdef NAOMI
			for (u32 i = 0; i < len_eff; i++) ym.byte(ddr.rd8(MAIN + ((src + i) & MAINMASK)));
			int bad = 0;
			for (u32 a = 0; a < VSIZE; a += 8)
			{
				uint64_t w = ddr.word((u32)((VRAM + a) >> 3)), r;
				memcpy(&r, &vref[a], 8);
				if (w != r && bad++ < 4) printf("  FAIL video memory %06X: %016llX (want %016llX)\n", a,
					(unsigned long long)w, (unsigned long long)r);
			}
			checks++; if (bad) fails++;
			expect(ycntDone == ym.cnt, "TA_YUV_TEX_CNT at done", ycntDone, ym.cnt);
			expect(yuvDone - yd0 == ym.irq - yirq0, "YUV done pulses", yuvDone - yd0, ym.irq - yirq0);
#endif
		}
		else
		{
			expect(taGot.size() == len_eff / 4, "FIFO words", (u32)taGot.size(), len_eff / 4);
			int bad = 0;
			for (size_t i = 0; i < taGot.size() && i < len_eff / 4; i++)
			{
				const u32 want = ddr.rd32(MAIN + ((src + 4 * i) & MAINMASK));
				if (taGot[i] != want && bad++ < 4) printf("  FAIL FIFO word %zu: %08X (want %08X)\n", i, taGot[i], want);
			}
			checks++; if (bad) fails++;
			n_ta += (int)taGot.size();
		}
		expect(stat_end == (stat & 0x03ffffe0), "SB_C2DSTAT unchanged by the FIFO path", stat_end, stat & 0x03ffffe0);
	}
	else
	{
		const bool p64 = (stat & 0x02000000) ? !lm1 : !lm0;
		for (u32 i = 0; i < len_eff; i++)
		{
			const uint8_t v = ddr.rd8(MAIN + ((src + i) & MAINMASK));
			const u32 o = (dst & 0xffffff) + i;
			if (p64) vref[o & 0x7fffff] = v;
			else vref[map32(o)] = v;
		}
		int bad = 0;
		for (u32 a = 0; a < VSIZE; a += 8)
		{
			uint64_t w = ddr.word((u32)((VRAM + a) >> 3)), r;
			memcpy(&r, &vref[a], 8);
			if (w != r && bad++ < 4) printf("  FAIL video memory %06X: %016llX (want %016llX)\n", a,
				(unsigned long long)w, (unsigned long long)r);
		}
		checks++; if (bad) fails++;
		const u32 want = (p64 ? 0xa4000000 : 0xa5000000) + (dst & 0xffffff) + len_eff;
		expect(stat_end == want, "SB_C2DSTAT after the texture path", stat_end, want);
	}
	if (!quiet) printf("  %08X -> %08X, %u bytes%s: done at clock %llu\n", sar2, stat, len_eff,
		(dst & 0x01000000) ? ((stat & 0x02000000 ? !lm1 : !lm0) ? " (64-bit path)" : " (32-bit path)") : "",
		(unsigned long long)clocks);
	return true;
}

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	const int nrand = argc > 1 ? atoi(argv[1]) : 60;
	t = new Vtb_ch2_top;
	// main RAM with a pattern
	for (u32 a = 0; a <= MAINMASK; a += 4) ddr.wr32(MAIN + a, a * 0x9E3779B1u ^ 0x5A5A0000u);
	t->rst = 1; tick(); tick(); t->rst = 0; tick();
	int n_ta = 0;

	printf("directed\n");
	run(0x0C001000, 0x10000000, 0x400, false, false, 0x8201, n_ta, false);
#ifdef NAOMI
	run(0x8DFFFF00, 0x10000000, 0x200, false, false, 0x8201, n_ta, false);       // wraps at the end of main RAM
#else
	run(0x8CFFFF00, 0x10000000, 0x200, false, false, 0x8201, n_ta, false);       // wraps at the end of main RAM
#endif
	run(0x0C002000, 0x11000000, 0x800, false, false, 0x8201, n_ta, false);       // 64-bit path
	run(0x0C003000, 0x11000100, 0x800, true, false, 0x8201, n_ta, false);        // 32-bit path
	run(0x0C004000, 0x113FFF80, 0x100, true, false, 0x8201, n_ta, false);        // 32-bit path across the banks
	run(0x0C005020, 0x13000040, 0x1E0, false, true, 0x8201, n_ta, false);        // 0x13: LMMODE1 says 32-bit
	run(0x0C005020, 0x13000040, 0x1E0, true, false, 0x8201, n_ta, false);        //   and 64-bit
#ifdef NAOMI
	// YUV: WWF Royal Rumble's picture (20 x 15 macroblocks, TA_YUV_TEX_CTRL 0E13) in three pieces that split
	// macroblocks, then 4 macroblocks more (the converter starts over), then a small picture through 0x12800000
	yuvInit(0x0092D800, (14 << 6) | 19);
	run(0x0C100000, 0x10800000, 32736, false, false, 0x8201, n_ta, false);
	run(0x0C100000 + 32736, 0x10800000, 49152, false, false, 0x8201, n_ta, false);
	run(0x0C100000 + 81888, 0x10800000, 33312, false, false, 0x8201, n_ta, false);
	expect(ym.cnt == 300 && ym.irq == 1, "the whole picture in the model", ym.cnt, 300);
	run(0x0C200000, 0x10800000, 4 * 384, false, false, 0x8201, n_ta, false);
	yuvInit(0x00200008, (1 << 6) | 2);
	run(0x0C300020, 0x12800000, 6 * 384, false, false, 0x8201, n_ta, false);
#else
	run(0x0C006000, 0x10800000, 0x100, false, false, 0x8201, n_ta, false);       // YUV path: dropped
#endif
	run(0x0C007000, 0x10000000, 0x40, false, false, 0x0001, n_ta, false);        // DMAOR forbids
	run(0x04007000, 0x10000000, 0x40, false, false, 0x8201, n_ta, false);        // source in area 1
	run(0x0C008000, 0x10000000, 0, false, false, 0x8201, n_ta, false);           // nothing to move
	// Demolish Fist's character select (2026-12-05): 512 KB in one transfer, its textures, high in video memory
	run(0x8CACE4E0, 0x116DE020, 0x80000, false, false, 0x8201, n_ta, false);     //   64-bit path
	run(0x8CACE4E0, 0x116DE020, 0x80000, true, false, 0x8201, n_ta, false);      //   32-bit path

	printf("random (%d)\n", nrand);
	for (int k = 0; k < nrand; k++)
	{
		readyPct = 20 + rnd() % 81;
		ddr.busyPct = rnd() % 40;
		ddr.lat = 5 + rnd() % 40;
		const u32 sar2 = 0x0C000000 | ((rnd() & 0xffffe0) % 0x1000000);
		const u32 len = 32 * (1 + rnd() % 256);
		u32 stat;
#ifdef NAOMI
		const int kind = rnd() % 4;
#else
		const int kind = rnd() % 3;
#endif
		if (kind == 0) stat = 0x10000000 | (rnd() & 0x7fffe0);
		else if (kind == 3)
		{
			// the YUV path: now and then a new picture (up to 8 x 4 macroblocks, below 3 MB)
			if (rnd() % 3 == 0) yuvInit((rnd() % 0x300000) & ~7u, (rnd() % 4) << 6 | (rnd() % 8));
			stat = (rnd() & 1 ? 0x12800000 : 0x10800000) | (rnd() & 0x7fffe0);
		}
		else stat = (rnd() & 1 ? 0x13000000 : 0x11000000) | (rnd() & 0x7fffe0);
		if (!run(sar2, stat, len, rnd() & 1, rnd() & 1, 0x8201, n_ta, true)) break;
	}
	printf("%s: %d of %d checks; %d FIFO words, %d YUV macroblocks (%d pictures done), %llu clocks, DDR3 %llu beats read, %llu written\n",
		fails ? "FAIL" : "PASS", checks - fails, checks, n_ta, yuvBlocks(), ym.irq, (unsigned long long)clocks,
		(unsigned long long)ddr.rdBeats, (unsigned long long)ddr.wrBeats);
	delete t;
	return fails ? 1 : 0;
}
