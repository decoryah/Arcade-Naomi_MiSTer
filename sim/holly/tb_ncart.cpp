// tb_ncart.cpp: the NAOMI ROM board (rtl/naomi_cart.sv with rtl/m2crypt.sv) against Flycast's NaomiCartridge and
// M2Cartridge (naomi_cart.cpp: the registers, PIO with auto-increment and the 4 MB mode, GetDmaPtr, the protection
// channel's writes and reads) and naomiDmaSched (naomi.cpp), with Flycast's own decrypt.cpp for the 315-5881. A random
// image in DDR3 (its size random too), random keys; then random PIO reads, DMAs (all of the main RAM they wrote
// compared) and runs of decrypted reads with the channel's address and subkey set, with writes to the board's RAM.
// Every third image is a netboot one (`dimm`: the DIMM board, no 4 MB mode, so offsets read as they are, bit 29 or not).
// Build and run: run_ncart.sh [operations per image] [images]
#include "Vtb_ncart_top.h"
#include "Vtb_ncart_top___024root.h"
#include "verilated.h"
// the 315-5881's state (a compressed block with an odd line length makes Flycast read past its line buffer: not compared)
#define CR(x) (t->rootp->tb_ncart_top__DOT__u_cart__DOT__u_crypt__DOT__##x)
static int oddLines;
#include "ddr3port.h"
#include "naomi_cart.h"
#include <cstdio>
#include <cstring>
#include <cstdlib>

typedef uint64_t u64;
void cryptoReset(); void cyptoSetKey(u32); void cyptoSetLowAddr(u16); void cyptoSetHighAddr(u16);
void cyptoSetSubkey(u16); u16 cryptoDecrypt();
void *CurrentCartridge;

static Vtb_ncart_top *t;
static Ddr3Port ddr;
static int checks, fails;
static const u64 CART = 0x24400000, MAIN = 0x36000000, VRAM = 0x38000000, SND = 0x39000000, CRAM = 0x39820000;  // rtl/aw_pkg.sv (NAOMI)
static uint32_t rng = 7;
static uint32_t rnd() { rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5; return rng; }

// ---------------------------------------------------------------- the model (Flycast)
static u32 romSize, pio;
static bool autoinc, dimm;
static u8 cartRam[0x10000];
static u8 romByte(u32 o) { return ddr.rd8(CART + o); }
u16 M2Cartridge::ReadCipheredData(u32 offset)
{
	if ((offset & 0xffff0000) == 0x01000000) { int b = 2 * (offset & 0x7fff); return cartRam[b + 1] | (cartRam[b] << 8); }
	if (2 * offset + 1 >= romSize) return 0xffff;
	return romByte(2 * offset + 1) | (romByte(2 * offset) << 8);
}
static u32 map4(u32 o, bool big) { if (!big) o = (o & 0x103fffff) | ((o & 0x07c00000) << 1); return o & 0x1fffffff; }
static u16 modelRead(u32 key)
{
	u16 v;
	if (pio & 0x40000000) { if (pio == 0x4001fffe) { cyptoSetKey(key); v = cryptoDecrypt(); } else v = 0; }
	else
	{
		const u32 o = map4(pio, (pio & 0x20000000) || dimm);
		v = (o >= romSize || o + 2 > romSize) ? 0xffff : (u16)(romByte(o) | (romByte(o + 1) << 8));
	}
	if (autoinc) pio += 2;
	return v;
}
static void modelWriteData(u16 d)
{
	if (pio & 0x40000000)
	{
		if (pio & 0x20000) { cartRam[pio & 0xffff] = (u8)d; cartRam[((pio & 0xffff) + 1) & 0xffff] = d >> 8; }
		else switch (pio & 0x1ffff)
		{
			case 0x1fff8: cyptoSetLowAddr(d); break;
			case 0x1fffa: cyptoSetHighAddr(d); break;
			case 0x1fffc: cyptoSetSubkey(d); break;
		}
	}
	if (autoinc) pio += 2;
}

// ---------------------------------------------------------------- the bench
static void tick()
{
	ddr.before();
	t->ddr_busy = ddr.busy; t->ddr_dout_ready = ddr.doutReady; t->ddr_dout = ddr.dout;
	t->clk = 0; t->eval();
	ddr.after(t->ddr_rd, t->ddr_we, t->ddr_addr, t->ddr_burst, t->ddr_din, t->ddr_be);
	t->clk = 1; t->eval();
}
static u32 reg(bool we, u32 a, u16 d)
{
	t->r_req = 1; t->r_we = we; t->r_addr = a; t->r_wdata = d;
	tick();
	t->r_req = 0;
	for (int n = 0; n < 2000000; n++) { if (t->r_ack) return t->r_rdata; tick(); }
	printf("no answer (register %02X)\n", a); fails++; return 0;
}
static void expect(bool ok, const char *what, u32 got, u32 want)
{
	checks++;
	if (!ok && fails++ < 12) printf("  %s: %X, want %X (PIO offset %08X)\n", what, got, want, pio);
}
static void setPio(u32 v, bool ai)
{
	reg(true, 0x00, (u16)(((v >> 16) & 0x7fff) | (ai ? 0x8000 : 0)));
	reg(true, 0x04, (u16)v);
	pio = v & 0x7fffffff; autoinc = ai;
}
static void chanWrite(u32 at, u16 d) { setPio(at, false); reg(true, 0x08, d); modelWriteData(d); }

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	const int ops = argc > 1 ? atoi(argv[1]) : 400, images = argc > 2 ? atoi(argv[2]) : 6;
	t = new Vtb_ncart_top;
	for (int img = 0; img < images && fails < 12; img++)
	{
		ddr.pages.clear();
		const u64 seed = rnd() * 0x10001ull;
		ddr.fill = [seed](u32 a) { u64 x = (u64)a * 0x9E3779B97F4A7C15ull ^ seed; x ^= x >> 29; x *= 0xBF58476D1CE4E5B9ull; return x ^ (x >> 32); };
		romSize = (img == 0) ? 0x7800000 : ((0x400000 + (rnd() % 0x2000000)) & ~1u);
		const u32 key = rnd();
		ddr.lat = 4 + rnd() % 20; ddr.busyPct = rnd() % 25;
		memset(cartRam, 0, sizeof cartRam);
		for (u32 a = 0; a < 0x10000; a += 8) ddr.word((u32)((CRAM + a) >> 3)) = 0;
		dimm = img % 3 == 2;
		t->key = key; t->rom_size = romSize; t->dimm = dimm;
		t->rst = 1; tick(); tick(); t->rst = 0;
		pio = 0; autoinc = false; cryptoReset();
		int dmas = 0, crypts = 0, pios = 0, far_dmas = 0;
		for (int op = 0; op < ops && fails < 12; op++)
		{
			const int k = rnd() % 10;
			if (k < 3)
			{	// PIO reads from a random place, both modes, some past the end
				const bool big = rnd() & 1;
				u32 o = (rnd() % (romSize + 0x10000)) & ~1u;
				if (!big) o = (o & 0x003ffffe) | ((rnd() % 16) << 22);
				setPio(o | (big ? 0x20000000 : 0), rnd() & 1);
				for (int i = 0, n = 1 + rnd() % 8; i < n; i++)
				{
					const u16 want = modelRead(key);
					const u32 got = reg(false, 0x08, 0);
					expect(got == want, "PIO read", got, want);
				}
				const u32 h = reg(false, 0x00, 0);
				expect(h == (((pio >> 16) & 0x7fff) | (autoinc ? 0x8000u : 0u)), "OFFSETH", h, ((pio >> 16) & 0x7fff) | (autoinc ? 0x8000u : 0u));
				pios++;
			}
			else if (k < 5)
			{	// a DMA inside the image (the mode is the PIO offset's bit 29)
				const bool big = rnd() & 1;
				setPio(big ? 0x20000000 : 0, false);
				const u32 len = 32 + (rnd() % 0x800);
				u32 o = (rnd() % (romSize - len - 64)) & ~1u;
				if (!big) o = (o & 0x003ffffe) | ((rnd() % 8) << 22);
				if (!big && !dimm && map4(o + len + 32, false) >= romSize) continue;
				if (!big && !dimm && ((o & 0x3fffff) + len + 32 > 0x400000)) continue;      // (a chunk across 4 MB: not modelled)
				if (dimm && o + len + 32 >= romSize) continue;
				reg(true, 0x0C, (u16)(o >> 16)); reg(true, 0x10, (u16)o);
				// to main RAM mostly; to sound RAM (the Capcom games' music streams) and video memory now and then
				const int where = rnd() % 4;
				const u32 star = where == 2 ? 0x00800000 + ((rnd() % 0x7F0000) & ~31u) :
				                 where == 3 ? 0x04000000 + ((rnd() % 0xFF0000) & ~31u) :
				                 0x0C000000 + ((rnd() % 0x1F00000) & ~31u);
				const u64 dbase = where == 2 ? SND + (star & 0x7fffff) : where == 3 ? VRAM + (star & 0xffffff) : MAIN + (star & 0x1ffffff);
				if (where >= 2) far_dmas++;
				t->gdstar = star; t->gdlen = len; t->gd_start = 1; tick(); t->gd_start = 0;
				int n = 0;
				while (!t->gd_done && n < 2000000) { tick(); n++; }
				expect(t->gd_done, "DMA done", 0, 1);
				for (int w = 0; w < 64; w++) tick();        // (the arbiter's last beats reach the memory)
				const u32 rl = (len + 31) & ~31u;
				for (u32 i = 0; i < rl; i++)
				{
					const u32 m = map4(o + i, big || dimm);
					const u8 want = m < romSize ? romByte(m) : 0;
					const u8 got = ddr.rd8(dbase + i);
					if (got != want)
					{
						printf("  DMA %s mode, offset %08X, length %X: byte %X of it (image %08X)\n", big || dimm ? "plain" : "4 MB", o, len, i, m);
						expect(false, "DMA byte", got, want);
						break;
					}
				}
				checks++;
				const u32 dh = reg(false, 0x0C, 0), dl = reg(false, 0x10, 0);
				expect(((dh << 16) | dl) == ((o + rl) & 0x7fffffff), "DMA offset after", (dh << 16) | dl, o + rl);
				dmas++;
			}
			else
			{	// the protection channel: subkey, address, a run of reads; now and then writes to the board's RAM first
				chanWrite(0x4001fffc, (u16)rnd());
				if (rnd() % 3 == 0)
					for (int i = 0, n = 1 + rnd() % 16; i < n; i++) chanWrite(0x40020000 | ((rnd() % 0x8000) * 2), (u16)rnd());
				const bool ram = rnd() % 3 == 0;
				const u32 a = ram ? (0x01000000 | (rnd() % 0x7000)) : (rnd() % (romSize / 2 - 0x10000));
				chanWrite(0x4001fff8, (u16)a);
				chanWrite(0x4001fffa, (u16)(a >> 16));
				setPio(0x4001fffe, false);
				for (int i = 0, n = 1 + rnd() % 300; i < n; i++)
				{
					const u16 want = modelRead(key);
					const u32 got = reg(false, 0x08, 0);
					if (((CR(hdr) & 0x20000) && (CR(lbsize) & 1)) || (!(CR(hdr) & 0x20000) && CR(bpos) != 0 && CR(bpos) != 2))
					{	// as tb_m2crypt.cpp, and a plain block after a compressed one that leaves buffer_pos odd (Flycast
						// then reads past its 2-byte buffer); both sides start again (their buffers no longer agree)
						oddLines++;
						t->rst = 1; tick(); tick(); t->rst = 0;
						for (int w = 0; w < 300; w++) tick();
						pio = 0; autoinc = false; cryptoReset();
						break;
					}
					if (got != want)
						printf("  run %d (address %08X), word %d: header %08X, buffer_pos %u, line %u of %u, block %u of %u\n",
							crypts, a, i, CR(hdr), CR(bpos), CR(lbpos), CR(lbsize), CR(blkpos), CR(blksize));
					expect(got == want, ram ? "decrypted read (board RAM)" : "decrypted read", got, want);
				}
				crypts++;
			}
		}
		printf("image %d: %u MB%s, key %08X: %d PIO runs, %d DMAs (%d to sound RAM or video memory), %d decryption runs; %d checks, %d failed so far\n", img,
			romSize >> 20, dimm ? " (netboot: no 4 MB mode)" : "", key, pios, dmas, far_dmas, crypts, checks, fails);
	}
	printf("%s: %d checks, %d failed; %d decryption runs stopped at an odd compressed line\n", fails ? "FAIL" : "PASS",
		checks, fails, oddLines);
	t->final();
	delete t;
	return fails != 0;
}
