// tb_holly_sb.cpp: directed checks of Holly's system block (rtl/holly_sb.sv) against what Flycast's sb.cpp and
// holly_intc.cpp do: masked register writes and their read-back, the fixed read-only values, the interrupt
// controller (status set by sources, cleared by writing 1s, masked onto three levels, IRL 9 / 11 / 13 / 15, ISTNRM's
// two summary bits), and the DMA starts and their done handshakes (CH2, G1, the PVR DMA). Build and run: run_holly_sb.sh.
#include "Vholly_sb.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>

typedef uint32_t u32;
static Vholly_sb *t;
static int checks, fails;

static void tick()
{
	t->clk = 0; t->eval();
	t->clk = 1; t->eval();
	t->nrm_ev = 0; t->err_ev = 0; t->c2d_done = 0; t->md_done = 0; t->gd_done = 0; t->ad_done = 0; t->pd_done = 0;
}
static void expect(bool ok, const char *what, u32 got, u32 want)
{
	checks++;
	if (!ok) fails++;
	printf("  %s %s: %08X (want %08X)\n", ok ? "ok  " : "FAIL", what, got, want);
}
static u32 idx(u32 addr) { return (addr - 0x005F6800) >> 2; }
static void wr(u32 addr, u32 v) { t->req = 1; t->we = 1; t->widx = idx(addr); t->wdata = v; tick(); t->req = 0; t->we = 0; }
static u32 rd(u32 addr)
{
	t->req = 1; t->we = 0; t->widx = idx(addr); tick(); t->req = 0;
	const u32 v = t->rdata;
	tick();
	return v;
}
static void chk(u32 addr, u32 want, const char *what) { const u32 v = rd(addr); expect(v == want, what, v, want); }

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	t = new Vholly_sb;
	t->rst = 1; tick(); tick(); t->rst = 0; tick();

	printf("registers\n");
	chk(0x005F6800, 0x10000000, "SB_C2DSTAT after reset");
	wr(0x005F6800, 0xFFFFFFFF); chk(0x005F6800, 0x13FFFFE0, "SB_C2DSTAT written FFFFFFFF (mask 03ffffe0, or 10000000)");
	wr(0x005F6804, 0x12345678); chk(0x005F6804, 0x00345660, "SB_C2DLEN written 12345678 (mask 00ffffe0)");
	wr(0x005F7808, 0xFFFFFFFF); chk(0x005F7808, 0x81FFFFE0, "SB_ADLEN (mask 81ffffe0)");
	wr(0x005F6C80, 0xFFFFFFFF); chk(0x005F6C80, 0xFFFF130F, "SB_MSYS (mask ffff130f)");
	wr(0x005F781C, 0x00000003); chk(0x005F781C, 0x00000001, "SB_ADSUSP keeps bit 0");
	chk(0x005F689C, 0x0000000B, "SB_SBREV");
	chk(0x005F7880, 0x00000012, "SB_G2ID");
	chk(0x005F688C, 0x00000000, "SB_FFST (never busy)");
	wr(0x005F6860, 0x55555555); chk(0x005F6860, 0, "SB_SDDIV is read-only");
	wr(0x005F6F00, 0xFFFFFFFF); chk(0x005F6F00, 0, "an address with no register");

	printf("interrupts\n");
	chk(0x005F6900, 0, "SB_ISTNRM after reset");
	expect(t->irl == 15, "IRL with nothing pending", t->irl, 15);
	t->nrm_ev = 1 << 3; tick(); tick();                    // vblank in, no mask yet
	chk(0x005F6900, 1 << 3, "SB_ISTNRM after a vblank-in");
	expect(t->irl == 15, "IRL, unmasked", t->irl, 15);
	wr(0x005F6930, 1 << 3); tick();                        // IML6NRM: vblank in
	expect(t->irl == 9, "IRL with vblank-in on level 6", t->irl, 9);
	wr(0x005F6920, 1 << 19); t->nrm_ev = 1 << 19; tick(); tick();   // IML4NRM: CH2 DMA, raised
	expect(t->irl == 9, "IRL with level 6 and 4 pending: 6 first", t->irl, 9);
	wr(0x005F6900, 1 << 3); tick();                        // clear vblank-in
	expect(t->irl == 11, "IRL after vblank-in is cleared: level 4", t->irl, 11);
	chk(0x005F6900, 1 << 19, "SB_ISTNRM: the CH2 bit stays");
	t->ext_lvl = 2; tick(); tick();                        // the AICA's line
	chk(0x005F6900, (1u << 30) | (1 << 19), "SB_ISTNRM bit 30 with an ISTEXT bit up");
	chk(0x005F6904, 2, "SB_ISTEXT follows its source");
	wr(0x005F6904, 2); chk(0x005F6904, 2, "SB_ISTEXT: writes do nothing");
	wr(0x005F6914, 2); tick();                             // IML2EXT
	wr(0x005F6900, 1 << 19); tick();
	expect(t->irl == 13, "IRL with only the AICA on level 2", t->irl, 13);
	t->ext_lvl = 0; tick(); tick();
	expect(t->irl == 15, "IRL once the AICA drops its line", t->irl, 15);
	t->err_ev = 1 << 12; tick(); tick();
	chk(0x005F6900, 1u << 31, "SB_ISTNRM bit 31 with an ISTERR bit up");
	chk(0x005F6908, 1 << 12, "SB_ISTERR");
	wr(0x005F6908, 1 << 12); chk(0x005F6908, 0, "SB_ISTERR cleared by writing 1");
	wr(0x005F6900, 0); t->nrm_ev = 1 << 5; t->req = 1; t->we = 1; t->widx = idx(0x005F6900); t->wdata = 1 << 5; tick();
	t->req = 0; t->we = 0;
	chk(0x005F6900, 1 << 5, "a source and a clear of the same bit in one clock: the source wins");

	printf("DMA starts\n");
	wr(0x005F6800, 0x10000000); wr(0x005F6804, 0x400);
	t->req = 1; t->we = 1; t->widx = idx(0x005F6808); t->wdata = 1;
	t->clk = 0; t->eval();
	const bool c2s = t->c2d_start;
	tick(); t->req = 0; t->we = 0;
	expect(c2s, "SB_C2DST written 1 starts CH2", c2s, 1);
	chk(0x005F6808, 1, "SB_C2DST reads 1 while running");
	t->c2d_done = 1; t->c2dstat_end = 0x10000000; tick();
	chk(0x005F6808, 0, "SB_C2DST 0 after done");
	chk(0x005F6804, 0, "SB_C2DLEN 0 after done");
	chk(0x005F6900, (1 << 19) | (1 << 5), "ISTNRM bit 19 (CH2 DMA end) raised by done");
	t->req = 1; t->we = 1; t->widx = idx(0x005F7418); t->wdata = 1;      // SB_GDST without GDEN
	t->clk = 0; t->eval();
	const bool gs0 = t->gd_start;
	tick(); t->req = 0; t->we = 0;
	expect(!gs0, "SB_GDST with SB_GDEN 0 starts nothing", gs0, 0);
	wr(0x005F7414, 1);                                                  // GDEN
	t->req = 1; t->we = 1; t->widx = idx(0x005F7418); t->wdata = 1;
	t->clk = 0; t->eval();
	const bool gs1 = t->gd_start;
	tick(); t->req = 0; t->we = 0;
	expect(gs1, "SB_GDST with SB_GDEN 1 starts G1", gs1, 1);
	chk(0x005F7418, 1, "SB_GDST reads 1 while running");
	t->gd_done = 1; tick();
	chk(0x005F7418, 0, "SB_GDST 0 after done");
	// the PVR DMA (Flycast do_pvr_dma): the registers out to the engine, started by SB_PDST without looking at SB_PDEN,
	// done: SB_PDST 0 and ISTNRM bit 11 (Trigger Heart Exelica's values)
	wr(0x005F6900, 0xFFFFFFFF);
	wr(0x005F7C00, 0x0576A000); wr(0x005F7C04, 0x8DA6E060); wr(0x005F7C08, 0x00096000); wr(0x005F7C0C, 1);
	wr(0x005F7C10, 0); wr(0x005F7C14, 0);
	expect(t->pdstap == (0x0576A000u >> 5 & 0xFFFFF), "SB_PDSTAP out", t->pdstap, 0x0576A000u >> 5 & 0xFFFFF);
	expect(t->pdstar == (0x0DA6E060u >> 5 & 0xFFFFF), "SB_PDSTAR out (its mask 1fffffe0)", t->pdstar, 0x0DA6E060u >> 5 & 0xFFFFF);
	expect(t->pdlen == 0x96000u >> 5, "SB_PDLEN out", t->pdlen, 0x96000u >> 5);
	expect(t->pddir == 1, "SB_PDDIR out", t->pddir, 1);
	t->req = 1; t->we = 1; t->widx = idx(0x005F7C18); t->wdata = 1;
	t->clk = 0; t->eval();
	const bool ps = t->pd_start;
	tick(); t->req = 0; t->we = 0;
	expect(ps, "SB_PDST written 1 starts the PVR DMA (SB_PDEN 0)", ps, 1);
	chk(0x005F7C18, 1, "SB_PDST reads 1 while running");
	t->req = 1; t->we = 1; t->widx = idx(0x005F7C18); t->wdata = 1;
	t->clk = 0; t->eval();
	const bool ps2 = t->pd_start;
	tick(); t->req = 0; t->we = 0;
	expect(!ps2, "  written 1 again while running: no second start", ps2, 0);
	t->pd_done = 1; tick();
	chk(0x005F7C18, 0, "SB_PDST 0 after done");
	chk(0x005F6900, 1 << 11, "ISTNRM bit 11 (PVR DMA end) raised by done");

	printf("%s: %d of %d checks\n", fails ? "FAIL" : "PASS", checks - fails, checks);
	delete t;
	return fails ? 1 : 0;
}
