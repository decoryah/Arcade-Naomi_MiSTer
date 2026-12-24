// tb_mie.cpp: rtl/naomi_mie.sv against tools/naomi_mie/mie.c (the firmware the core's MIE ran before, Flycast's MIE
// and I/O board): random Maple frames like the BIOS's and the games' (JVS sends with well-formed packets, stored
// repeat requests, receives, several packets at once, the EEPROM, the ID, the firmware upload, others), random
// switches, coins and test, the same frame memory and EEPROM under both. Every answer is compared byte for byte, and
// the EEPROM after each frame. Usage: run_mie.sh [frames] [seed]
#include "Vnaomi_mie.h"
#include "Vnaomi_mie___024root.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

// ---------------------------------------------------------------- mie.c, its registers as arrays
#define MIE_HOST
static unsigned char fin_mem[1024], ee_mem[128];
static unsigned int fout_mem[256], io_st, io_p, io_c, io_ch;
#define FIN   ((const unsigned char *)fin_mem)
#define FOUT  (fout_mem)
#define EE    (ee_mem)
#define IO_ST io_st
#define IO_P  io_p
#define IO_C  io_c
#define IO_CH io_ch
#include "mie.c"

// ---------------------------------------------------------------- the RTL and its memories
static Vnaomi_mie *t;
static unsigned int fin_w[256];         // the RTL's frame memory (the same words as fin_mem)
static unsigned char rfout[512], ree[128];
static unsigned long long cyc;

static void tick()
{
	const unsigned fa = t->fin_ra, ea = t->ee_a;
	const bool fw = t->fo_we, ew = t->ee_we;
	const unsigned fwa = t->fo_a, fwd = t->fo_d, ewd = t->ee_d;
	t->clk = 1; t->eval();
	if (fw) rfout[fwa] = (unsigned char)fwd;
	if (ew) ree[ea] = (unsigned char)ewd;
	t->fin_q = fin_w[fa & 255];
	t->ee_q = ree[ea & 127];
	t->clk = 0; t->eval();
	cyc++;
}

static unsigned rs = 1;
static unsigned rnd() { rs ^= rs << 13; rs ^= rs >> 17; rs ^= rs << 5; return rs; }
static unsigned pick(std::initializer_list<unsigned> l) { return l.begin()[rnd() % l.size()]; }

// one JVS packet's commands, well formed (every command's bytes there)
static void packet(std::vector<unsigned char> &p, bool multi_only)
{
	if (!multi_only && rnd() % 3 == 0)
	{
		switch (rnd() % 9)
		{
		case 0: p.push_back(0xF0); p.push_back(0xD9); return;
		case 1: p.push_back(0xF1); p.push_back(pick({1, 1, 2})); return;
		case 2: p.push_back(0x10); return;
		case 3: p.push_back(pick({0x11, 0x12, 0x13})); return;
		case 4: p.push_back(0x14); return;
		case 5: p.push_back(0x15); p.push_back(rnd()); return;
		case 6: p.push_back(0x70); if (rnd() & 1) { p.push_back(rnd()); p.push_back(pick({3, 1, 2})); } return;
		case 7: p.push_back(pick({0x00, 0x40, 0x45, 0x80, 0xE0})); return;     // nothing the board knows
		default: p.push_back(0xF1); return;                                       // set address with no address
		}
	}
	for (int c = 0, n = 1 + rnd() % 4; c < n; c++)
		switch (rnd() % 8)
		{
		case 0: case 1: p.push_back(0x20); p.push_back(pick({2, 2, 1, 0, 3})); p.push_back(pick({2, 2, 1})); break;
		case 2: p.push_back(0x21); p.push_back(pick({2, 1, 0, 3})); break;
		case 3: p.push_back(0x22); p.push_back(pick({2, 8, 0})); break;
		case 4: { unsigned n2 = rnd() % 4; p.push_back(pick({0x32, 0x33})); p.push_back(n2); for (unsigned i = 0; i < n2; i++) p.push_back(rnd()); break; }
		case 5: p.push_back(0x30); p.push_back(pick({1, 2, 0, 3})); p.push_back(rnd() % 2); p.push_back(rnd() % 4); break;
		case 6: if (rnd() % 4 == 0) { p.push_back(pick({0x25, 0x38, 0x74, 0x2f})); return; } p.push_back(0x20); p.push_back(2); p.push_back(2); break;
		default: p.push_back(0x21); p.push_back(2); break;
		}
}

// a Maple frame (bytes, the header first); returns its words
static unsigned frame_bytes(std::vector<unsigned char> &f)
{
	f.clear();
	unsigned cmd = pick({0x86, 0x86, 0x86, 0x86, 0x86, 0x86, 0x86, 0x86, 0x01, 0x02, 0x03, 0x04, 0x84, 0x80, 0x82, 0x0E});
	if (cmd == 0x80 && getenv("PSTONE_FW")) cmd = 0x82;            // (keep the uploaded program: no random uploads)
	std::vector<unsigned char> d;
	if (cmd == 0x80)
	{
		d.push_back(rnd()); d.push_back((rnd() % 4 == 0) ? 0xFF : rnd());
		for (int i = 0; i < 30; i++) d.push_back(rnd());
	}
	else if (cmd == 0x86)
	{
		const unsigned sub = pick({0x17, 0x17, 0x15, 0x15, 0x19, 0x21, 0x13, 0x27, 0x35, 0x33, 0x0B, 0x03, 0x31, 0x01,
			0x41, 0x4D, 0x99});
		const unsigned ch = pick({0, 0, 1, 2, 5, 31});
		switch (sub)
		{
		case 0x13: {                                // store a request: node, length, its commands
			std::vector<unsigned char> p;
			if (rnd() % 5) packet(p, true);
			d.push_back(sub); d.push_back(pick({1, 1, 2, 0, 3})); d.push_back(p.size());
			d.insert(d.end(), p.begin(), p.end());
			break; }
		case 0x15: d.push_back(sub); d.push_back(pick({0, 0, 1, 2, 5})); break;
		case 0x27: case 0x35: {                     // several packets
			const unsigned cnt = rnd() % 4;
			d.push_back(sub); for (int i = 0; i < 4; i++) d.push_back(rnd()); d.push_back(ch); d.push_back(cnt);
			for (unsigned i = 0; i < cnt; i++)
			{
				std::vector<unsigned char> p;
				packet(p, false);
				d.push_back(pick({1, 1, 0xFF, 2})); d.push_back(p.size()); d.insert(d.end(), p.begin(), p.end());
			}
			break; }
		case 0x0B: {
			const unsigned a = rnd() % 140, sz = rnd() % 20;
			d.push_back(sub); d.push_back(a); d.push_back(sz); d.push_back(rnd());
			for (unsigned i = 0; i < sz; i++) d.push_back(rnd());
			break; }
		case 0x03: d.push_back(sub); d.push_back(rnd() % 160); break;
		default: {                                  // 17, 19, 21, 33 and the rest: the long form, or now and then the short
			std::vector<unsigned char> p;
			packet(p, false);
			const unsigned node = pick({1, 1, 1, 0xFF, 2, 0});
			// the short form now and then (four bytes, so that nin < 8 and mie.c reads it so too)
			if (rnd() % 6 == 0 && p.size() <= 1) { d.push_back(sub); d.push_back(node); d.push_back(p.size()); d.insert(d.end(), p.begin(), p.end()); }
			else
			{
				d.push_back(sub); for (int i = 0; i < 4; i++) d.push_back(rnd());
				d.push_back(ch); d.push_back(node); d.push_back(p.size()); d.insert(d.end(), p.begin(), p.end());
			}
			break; }
		}
	}
	else if (rnd() % 2) for (unsigned i = 0, n = rnd() % 8; i < n; i++) d.push_back(rnd());
	while (d.size() % 4) d.push_back(rnd());
	const unsigned words = 1 + d.size() / 4;
	f.push_back(cmd); f.push_back(rnd()); f.push_back(rnd()); f.push_back(words - 1);
	f.insert(f.end(), d.begin(), d.end());
	return words;
}

int main(int argc, char **argv)
{
	const long frames = (argc > 1) ? atol(argv[1]) : 200000;
	rs = (argc > 2) ? (unsigned)atol(argv[2]) : 12345;
	if (!rs) rs = 1;
	Verilated::commandArgs(argc, argv);
	t = new Vnaomi_mie;
	for (int i = 0; i < 128; i++) ee_mem[i] = ree[i] = (rnd() & 1) ? 0xFF : rnd();
	t->rst = 1; t->start = 0; t->clk = 0; t->eval();
	for (int i = 0; i < 5; i++) tick();
	t->rst = 0;
	unsigned coin1 = 0, coin2 = 0, test = 0, p1 = 0, p2 = 0;
	long fails = 0, answers = 0, bytes = 0;
	std::vector<unsigned char> f;
	for (long n = 0; n < frames && fails < 10; n++)
	{
		// the inputs: now and then a coin, the test switch, the players' switches
		if (rnd() % 7 == 0) coin1 = (coin1 + 1) & 255;
		if (rnd() % 11 == 0) coin2 = (coin2 + 1) & 255;
		if (rnd() % 13 == 0) test ^= 1;
		if (rnd() % 3 == 0) { p1 = rnd() & 0xFFF0; p2 = rnd() & 0xFFF0; }
		t->p1 = p1; t->p2 = p2; t->coin1 = coin1; t->coin2 = coin2; t->test = test;
		io_p = p1 | (p2 << 16); io_c = coin1 | (coin2 << 8) | (test << 16);

		unsigned words;
		static std::vector<std::vector<unsigned char>> pre;   // PSTONE_FW=<epr>: Power Stone's program uploaded first
		                                                      // (FW_OFF=<hex>, FW_LEN=<hex>: another program's place)
		static bool pre_made;
		if (!pre_made && getenv("PSTONE_FW"))
		{
			pre_made = true;
			static unsigned char epr[0x200000];
			FILE *fp = fopen(getenv("PSTONE_FW"), "rb");
			if (fp) { fread(epr, 1, sizeof epr, fp); fclose(fp); }
			unsigned a = 0x8010;
			const unsigned off = getenv("FW_OFF") ? strtoul(getenv("FW_OFF"), 0, 16) : 0x149160;
			const unsigned len = getenv("FW_LEN") ? strtoul(getenv("FW_LEN"), 0, 16) : 0xFF0;
			for (unsigned k = 0; k < len; k += 24, a += 24)
			{
				std::vector<unsigned char> u = { 0x80, 0x20, 0x00, 0x07, 0x00, 0x00, (unsigned char)(a >> 8), (unsigned char)a };
				for (int i = 0; i < 24; i++) u.push_back(epr[off + k + i]);
				pre.push_back(u);
			}
			pre.push_back({ 0x80, 0x20, 0x00, 0x01, 0xFF, 0xFF, 0xFF, 0xFF });
		}
		if (n < (long)pre.size()) { f = pre[n]; words = f.size() / 4; }
		else
		{
			words = frame_bytes(f);
			// in the other program's mode the software sends 13 where the BIOS's program has 17 and the other way round
			if (crazy && f.size() > 4 && f[0] == 0x86 && (f[4] == 0x13 || f[4] == 0x17)) f[4] ^= 0x04;
		}
		for (unsigned w = 0; w < words; w++)
		{
			const unsigned v = f[4 * w] | f[4 * w + 1] << 8 | f[4 * w + 2] << 16 | (unsigned)f[4 * w + 3] << 24;
			fin_w[w] = v;
			memcpy(fin_mem + 4 * w, &v, 4);
		}
		// the model
		memset(fout_mem, 0, sizeof fout_mem);
		frame(words);
		// the RTL
		memset(rfout, 0, sizeof rfout);
		t->words = words; t->start = 1; tick(); t->start = 0;
		long c = 0;
		static const long dbg = getenv("MIE_TRACE") ? atol(getenv("MIE_TRACE")) : -1;
		while (!t->done && c < 200000)
		{
			if (n == dbg)
				printf("  clk %ld st %d rv_rep %d rep_on %x rep_len0 %d rlen0 %d ch %d rv_ch %d rv_len %d s_node %02x\n", c,
					(int)t->rootp->naomi_mie__DOT__st, (int)t->rootp->naomi_mie__DOT__rv_rep,
					(int)t->rootp->naomi_mie__DOT__rep_on, (int)t->rootp->naomi_mie__DOT__rep_len0,
					(int)t->rootp->naomi_mie__DOT__rlen_m[0], (int)t->rootp->naomi_mie__DOT__ch,
					(int)t->rootp->naomi_mie__DOT__rv_ch, (int)t->rootp->naomi_mie__DOT__rv_len,
					(int)t->rootp->naomi_mie__DOT__s_node);
			tick(); c++;
		}
		if (!t->done) { printf("frame %ld: no answer after %ld clocks\n", n, c); fails++; break; }
		const unsigned ans = t->ans;
		tick();
		bool bad = ans != io_st;
		for (unsigned i = 0; i < io_st * 4 && !bad; i++) if (rfout[i] != ((unsigned char *)fout_mem)[i]) bad = true;
		if (memcmp(ree, ee_mem, 128)) { printf("frame %ld: the EEPROMs differ\n", n); bad = true; }
		for (int c2 = 0; c2 < 32; c2++)                 // each channel's collected bytes, as mie.c keeps them
			if (t->rootp->naomi_mie__DOT__rlen_m[c2] != rlen[c2])
			{
				printf("frame %ld: channel %d holds %u bytes, mie.c %u\n", n, c2, t->rootp->naomi_mie__DOT__rlen_m[c2], rlen[c2]);
				bad = true;
				break;
			}
		for (int c3 = 0; c3 < 4; c3++)                  // each channel repeating node 1's stored request, or not
			if ((rep_node[c3] == 1) != (bool)((t->rootp->naomi_mie__DOT__rep_on >> c3) & 1))
			{
				printf("frame %ld: channel %d repeats node %u in mie.c, the RTL's flag %u\n", n, c3, rep_node[c3],
					(t->rootp->naomi_mie__DOT__rep_on >> c3) & 1);
				bad = true;
				break;
			}
		if ((addressed != 0) != (bool)t->rootp->naomi_mie__DOT__addressed || (unaddr_pend != 0) != (bool)t->rootp->naomi_mie__DOT__unaddr_pend)
		{
			printf("frame %ld: addressed %u pending %u in mie.c, the RTL %u %u\n", n, addressed, unaddr_pend,
				t->rootp->naomi_mie__DOT__addressed, t->rootp->naomi_mie__DOT__unaddr_pend);
			bad = true;
		}
		if ((crazy != 0) != (bool)t->rootp->naomi_mie__DOT__crazy)
		{
			printf("frame %ld: the program's mode %u in mie.c, the RTL %u\n", n, crazy, t->rootp->naomi_mie__DOT__crazy);
			bad = true;
		}
		if (n + 1 == (long)pre.size()) printf("after the upload: mie.c's mode %u, the RTL's %u\n", crazy, t->rootp->naomi_mie__DOT__crazy);
		if (bad)
		{
			fails++;
			printf("frame %ld (cmd %02x", n, f[0]);
			if (f[0] == 0x86) printf(" sub %02x", f[4]);
			printf("), words %u: model %u words, RTL %u\n  frame:", words, io_st, ans);
			for (unsigned i = 0; i < f.size(); i++) printf(" %02x", f[i]);
			printf("\n  model:");
			for (unsigned i = 0; i < io_st * 4; i++) printf(" %02x", ((unsigned char *)fout_mem)[i]);
			printf("\n  RTL:  ");
			for (unsigned i = 0; i < ans * 4; i++) printf(" %02x", rfout[i]);
			printf("\n");
		}
		if (io_st) answers++;
		bytes += io_st * 4;
	}
	printf("%s: %ld frames compared (%ld answered, %ld bytes), %llu clocks; %ld differ\n", fails ? "FAIL" : "PASS",
		frames, answers, bytes, cyc, fails);
	delete t;
	return fails ? 1 : 0;
}
