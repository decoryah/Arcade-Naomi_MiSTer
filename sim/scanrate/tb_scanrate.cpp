// tb_scanrate.cpp: the OSD's Scan rate (rtl/aw_scanrate.sv) against a model of the MiSTer's side: its copy of the
// status, written to the core 16 bits a clock (hps_io's 'h1e), the R item's pulse (set, then clear, back to back), a
// status from the core (status_set) read 50 clocks later and sent back whole, the OSD open or shut. A second is 1000
// clocks here (tb_scanrate_top.sv). Prints each check, and "all ok" or the failures. The NAOMI's bits (Naomi.sv): Scan
// rate 1, Switch 29, kept 30 (the Atomiswave's 21 and 22 are taken there).
#include "Vtb_scanrate_top.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <deque>
#include <vector>
#include <utility>

static Vtb_scanrate_top *t;
static uint64_t now = 0;
static uint32_t hps[4];                                   // the MiSTer's copy (cur_status)
static std::deque<std::pair<int, uint16_t>> wq;           // its words on the way to the core
static int rd_wait = -1;
static uint32_t req[4];
static int writes = 0;                                    // status_set pulses
static std::vector<std::pair<uint64_t, int>> infos;
static int fails = 0;
static bool trig_written = false;                         // a trigger bit in a status from the core
static const int SWB = 29, OKB = 30;                      // Switch to 31 kHz, a switch kept (tb_scanrate_top.sv's SW, OK)

static bool bit(const uint32_t *s, int b) { return (s[b >> 5] >> (b & 31)) & 1; }
static void setb(uint32_t *s, int b, bool v) { if (v) s[b >> 5] |= 1u << (b & 31); else s[b >> 5] &= ~(1u << (b & 31)); }
static void send() { for (int i = 0; i < 8; i++) wq.push_back({i, (uint16_t)(hps[i >> 1] >> ((i & 1) * 16))}); }

static void step()
{
	if (!wq.empty())
	{
		auto w = wq.front(); wq.pop_front();
		uint32_t &d = t->status[w.first >> 1];
		int sh = (w.first & 1) * 16;
		d = (d & ~(0xFFFFu << sh)) | ((uint32_t)w.second << sh);
	}
	t->clk = 0; t->eval(); t->clk = 1; t->eval(); now++;
	if (t->status_set)
	{
		for (int i = 0; i < 4; i++) req[i] = t->status_in[i];
		if (bit(req, 0) || bit(req, 11) || bit(req, 12) || bit(req, SWB)) trig_written = true;
		rd_wait = 50; writes++;
	}
	if (t->info_req) infos.push_back({now, (int)t->info});
	if (rd_wait > 0 && --rd_wait == 0) { for (int i = 0; i < 4; i++) hps[i] = req[i]; send(); }
}
static void run(int n) { while (n--) step(); }
static void menu(int b, bool v) { setb(hps, b, v); send(); }
static void trigger(int b) { setb(hps, b, 1); send(); setb(hps, b, 0); send(); }
static void check(bool ok, const char *what)
{
	printf("%s %s\n", ok ? "ok  " : "FAIL", what);
	if (!ok) fails++;
}
static bool others() { return bit(hps, 14) && bit(hps, 47) && !bit(hps, 3); }

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	t = new Vtb_scanrate_top;
	t->osd = 0;
	setb(hps, 14, 1); setb(hps, 47, 1); send();           // other settings: must stay as they are
	run(300);
	check(!t->out31 && !t->pend, "start: 15 kHz");

	// A: 31 kHz chosen, the menu shut without the switch
	t->osd = 1; run(100);
	menu(1, 1); run(200);
	check(!t->out31 && t->pend, "A: 31 kHz chosen: still 15 kHz, warning shown");
	int w0 = writes;
	t->osd = 0; run(500);
	check(!bit(hps, 1) && !t->out31 && !t->pend && writes == w0 + 1 && others(), "A: shut: back to 15 kHz in the settings, others kept");

	// B: switched, not kept
	t->osd = 1; run(100);
	menu(1, 1); run(200);
	size_t i0 = infos.size();
	trigger(SWB); run(30);
	check(t->out31, "B: Switch: 31 kHz at once");
	t->osd = 0;                                            // the R item shuts the menu
	run(500);
	check(bit(hps, OKB) && bit(hps, 1) && !bit(hps, SWB) && others(), "B: the switch in the settings (the kept bit), Switch off");
	run(15000);
	bool seq = infos.size() == i0 + 16;
	if (seq) for (int k = 0; k < 15; k++) seq = seq && infos[i0 + k].second == 15 - k;
	if (seq) seq = infos[i0 + 15].second == 16;
	if (seq) for (int k = 1; k < 15; k++) { long d = (long)(infos[i0 + k + 1].first - infos[i0 + k].first); seq = seq && d == 1000; }
	printf("     messages:");
	for (size_t k = i0; k < infos.size(); k++) printf(" %d", infos[k].second);
	printf("\n");
	check(seq, "B: countdown 15..1 a second apart, then back (16)");
	check(!t->out31 && !bit(hps, 1) && !bit(hps, OKB) && others(), "B: not kept: 15 kHz, settings back");
	check(!t->pend, "B: no warning left");

	// C: switched, kept at 5 s
	t->osd = 1; run(100);
	menu(1, 1); run(200);
	trigger(SWB); run(30);
	t->osd = 0; run(5000);
	size_t i1 = infos.size();
	t->osd = 1; run(20000);
	check(t->out31 && bit(hps, 1) && bit(hps, OKB) && infos.size() == i1 && others(), "C: OSD opened at 5 s: kept, countdown over");
	t->osd = 0; run(20000);
	check(t->out31 && infos.size() == i1, "C: menu shut: still 31 kHz");

	// D: 15 kHz chosen
	t->osd = 1; run(100);
	menu(1, 0); run(12);
	check(!t->out31, "D: 15 kHz chosen: at once");
	run(500);
	check(!bit(hps, OKB) && !t->pend && others(), "D: the switch cleared, so the next 31 kHz asks again");
	t->osd = 0; run(500);

	// E: a game saved at 31 kHz
	int w1 = writes; size_t i2 = infos.size();
	setb(hps, 1, 1); setb(hps, OKB, 1); send(); run(12);
	check(t->out31, "E: saved 31 kHz: starts at 31 kHz");
	run(20000);
	check(t->out31 && writes == w1 && infos.size() == i2, "E: no countdown, no writes");

	// F: the settings reset at 31 kHz (all bits at once, 16 a clock)
	for (int k = 0; k < 4; k++) hps[k] = 0;
	send(); run(12);
	check(!t->out31, "F: reset settings: 15 kHz");
	run(2000);
	check(writes == w1 && hps[0] == 0 && hps[1] == 0 && hps[2] == 0 && hps[3] == 0, "F: nothing written back over it");

	// G: saved with 31 kHz chosen, not switched to
	setb(hps, 14, 1); setb(hps, 47, 1); setb(hps, 1, 1); send(); run(500);
	check(!t->out31 && t->pend, "G: saved 31 kHz not switched to: 15 kHz, warning");
	t->osd = 1; run(200); t->osd = 0; run(500);
	check(!bit(hps, 1) && !t->out31 && others(), "G: menu shut: back to 15 kHz");

	check(!trig_written, "no trigger bit ever written back");
	printf("%s (%d status writes)\n", fails ? "FAILED" : "all ok", writes);
	delete t;
	return fails ? 1 : 0;
}
