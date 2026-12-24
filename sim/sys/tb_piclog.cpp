// tb_piclog.cpp: bench for pic_log.sv (the NAOMI_DBGPIC build's picture log) with dbg_log.sv behind it, on its two
// clocks (system 81 MHz, CPU 115.7 MHz). Random events, waits and bus traffic go in; every record written to the
// log's DDR3 port is checked: each event logged once, in its code, at most a few clocks after it happened; after
// each STARTRENDER the 13 counters, the CPU's eight all as the CPU side counted them at one of its clocks between
// the STARTRENDER and the record, the system side's as counted up to the record.
// usage: Vpic_log [-clocks n] [-seed n] [-busy percent] [-ring file]
// -ring: the log's memory as the board's /dev/mem would hold it, for tools/board/awpic.py -f
#include "Vpic_log.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <vector>
#include <deque>
#include <array>

typedef uint32_t u32; typedef uint64_t u64;
static uint32_t rs = 1;
static uint32_t rnd() { rs ^= rs << 13; rs ^= rs >> 17; rs ^= rs << 5; return rs; }
static bool chance(u32 per100k) { return rnd() % 100000 < per100k; }

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	u64 clocks = 300000; int busyPct = 30;
	const char *ringFile = 0;
	std::vector<u64> ring((1 << 17) + 1, 0);
	for (int i = 1; i < argc; i++)
	{
		if (!strcmp(argv[i], "-clocks")) clocks = strtoull(argv[++i], 0, 0);
		else if (!strcmp(argv[i], "-seed")) rs = (u32)atoi(argv[++i]) * 2654435761u + 1;
		else if (!strcmp(argv[i], "-busy")) busyPct = atoi(argv[++i]);
		else if (!strcmp(argv[i], "-ring")) ringFile = argv[++i];
	}
	Vpic_log *t = new Vpic_log;
	const u64 PS_SYS = 12346, PS_CPU = 8643;
	u64 nSys = PS_SYS, nCpu = PS_CPU;          // the next rising edge of each
	t->clk = 0; t->clk_cpu = 0; t->rst = 1; t->rst_cpu_n = 0; t->m_busy = 0;
	t->eval();
	// the model
	std::array<u32, 8> xc{};                    // the CPU side's counts
	std::vector<std::array<u32, 8>> hist;       // xc before each CPU edge since reset
	bool xw_rd = false; int xw_rg = 0;
	std::array<u32, 5> xs{};                    // the system side's
	std::vector<std::array<u32, 5>> shist;      // xs before each system edge since reset
	bool xm_wait = false;
	struct Ev { int code; u64 clk; };
	std::deque<Ev> evs;                         // events not yet seen logged
	std::vector<std::pair<u64, size_t>> srs;    // each STARTRENDER: its system clock, the CPU edges counted by then
	u64 sysClk = 0, lastSr = 0;
	int pulse[17] = {};                         // events this system clock
	u64 lastP[12] = {};                         // each event's last clock: the same one comes again only 64 clocks on
	int errors = 0, nEv = 0, nCnt = 0, grp = -1, grpSr = -1;
	std::array<u32, 13> gv{};
	u64 maxLate = 0;
	bool inRst = true;
	auto fail = [&](const char *what, u64 a, u64 b) { if (errors++ < 20) printf("error: %s (%llu, %llu)\n", what, (unsigned long long)a, (unsigned long long)b); };
	while (sysClk < clocks)
	{
		if (nCpu < nSys)
		{
			// a CPU edge: its inputs, then the model as the RTL counts at it
			t->c_req_valid = chance(40000); t->c_req_ready = chance(50000); t->c_req_write = chance(30000);
			t->c_req_area = (rnd() % 4 == 0) ? 4 : (rnd() % 3 == 0) ? 3 + 2 * (rnd() % 2) : 3;
			t->c_rsp_valid = chance(20000); t->c_retire = chance(60000);
			t->c_l2miss = chance(3000); t->c_bk = (rnd() % 1000) < 300 ? !t->c_bk : t->c_bk;
			t->rst_cpu_n = !inRst;
			if (!inRst)
			{
				hist.push_back(xc);
				const int rq = t->c_req_area == 3 ? 0 : t->c_req_area == 4 ? 1 : 2;
				int w = -1;
				if (t->c_req_valid && !t->c_req_ready) w = rq; else if (xw_rd && !t->c_rsp_valid) w = xw_rg;
				xc[0]++; if (t->c_retire) xc[1]++; if (w >= 0) xc[2 + w]++;
				if (t->c_req_valid && !t->c_req_ready && t->c_req_write && rq == 0) xc[5]++;
				if (w == 0 && t->c_bk) xc[6]++;
				if (t->c_l2miss) xc[7]++;
				if (t->c_req_valid && t->c_req_ready && !t->c_req_write) { xw_rd = true; xw_rg = rq; } else if (t->c_rsp_valid) xw_rd = false;
			}
			t->clk_cpu = 1; t->eval(); t->clk_cpu = 0; t->eval();
			nCpu += PS_CPU;
			continue;
		}
		// a system edge: its inputs
		if (sysClk == 20) inRst = false;
		t->rst = inRst;
		u32 pic = 0;
		memset(pulse, 0, sizeof pulse);
		if (!inRst)
		{
			for (int b = 0; b < 10; b++)
			{
				if (b == 4) continue;
				if (chance(b == 0 ? 60 : 150) && sysClk > lastP[b] + 64) { pulse[b] = 1; lastP[b] = sysClk; }
			}
			if (pulse[0] && sysClk - lastSr < 400) pulse[0] = 0;   // STARTRENDERs some clocks apart
			if ((pulse[3] || pulse[5]) && chance(30000)) pulse[4] = 1;
			pic = 0;
			for (int b = 0; b < 10; b++) if (pulse[b]) pic |= 1u << b;
			const u32 il = rnd() % 5, ll = rnd() % 5;
			pic |= il << 10 | ll << 13;
			if (chance(30000)) pic |= 1u << 16;
			t->pic = pic;
			t->ev_vbi = chance(150) && sysClk > lastP[10] + 64; t->ev_rd = chance(150) && sysClk > lastP[11] + 64;
			if (t->ev_vbi) lastP[10] = sysClk;
			if (t->ev_rd) lastP[11] = sysClk;
			t->tw = (chance(20000) ? 1 : 0) | (chance(5000) ? 2 : 0);
			t->b_rd = chance(30000); t->b_busy = chance(40000); t->b_rvalid = chance(20000);
			// the events expected (code as the address's low byte)
			auto ev = [&](int code) { evs.push_back({code, sysClk}); nEv++; };
			if (pulse[0]) { ev(0x40); srs.push_back({sysClk, hist.size()}); lastSr = sysClk; }
			if (pulse[1]) ev(0x41);
			if (pulse[2]) ev(0x42);
			if (pulse[3]) ev(pulse[4] ? 0x44 : 0x43);
			if (pulse[5]) ev(pulse[4] ? 0x46 : 0x45);
			if (pulse[6]) ev(0x47);
			if (t->ev_vbi) ev(0x48);
			if (t->ev_rd) ev(0x49);
			if (pulse[7]) ev(0x4A);
			if (pulse[8]) ev(0x50 + (int)il);
			if (pulse[9]) ev(0x58 + (int)ll);
			shist.push_back(xs);
			if (t->tw & 1) xs[0]++;
			if (t->tw & 2) xs[1]++;
			if (pic >> 16 & 1) xs[2]++;
			if (t->b_rd && t->b_busy) xs[3]++;
			if (xm_wait && !t->b_rvalid) xs[4]++;
			if (t->b_rd && !t->b_busy) xm_wait = true; else if (t->b_rvalid) xm_wait = false;
		}
		else { t->pic = 0; t->ev_vbi = 0; t->ev_rd = 0; t->tw = 0; t->b_rd = 0; t->b_busy = 0; t->b_rvalid = 0; }
		t->m_busy = (rnd() % 100) < (u32)busyPct;
		t->vblank = (sysClk / 5000) % 2;
		t->eval();
		// a write the port takes this clock
		if (t->m_we && !t->m_busy && !inRst)
		{
			const u32 word = t->m_addr - 0x3380000;
			const u64 r = t->m_wdata;
			if (word < ring.size()) ring[word] = r;
			if (word != 0)
			{
				const int code = (int)(r >> 32 & 0xFF);
				const u32 hi = (u32)(r >> 40 & 0xFFFF), d = (u32)r;
				if (hi != 0xFFFF || !(r >> 56 & 1)) fail("record's address or write bit", r >> 32, 0);
				if (code >= 0x60 && code <= 0x6C)
				{
					const int k = code - 0x60;
					if (k == 0) { grp = 0; grpSr++; }
					if (grp != k) fail("counter record out of order", code, grp);
					gv[k] = d; grp = k + 1; nCnt++;
					if (k == 12)
					{
						// the CPU's eight as at one CPU clock from the STARTRENDER on (records 0-4 and 10-12)
						if (grpSr >= (int)srs.size()) fail("counters without a STARTRENDER", grpSr, 0);
						else
						{
							bool ok = false;
							for (size_t i = srs[grpSr].second; i < hist.size() && !ok; i++)
							{
								ok = true;
								for (int j = 0; j < 8; j++) if (hist[i][j] != gv[j < 5 ? j : j + 5]) ok = false;
							}
							if (!ok) fail("the CPU's counters match no CPU clock after the STARTRENDER", grpSr, gv[0]);
						}
						grp = -1;
					}
					if (k >= 5 && k <= 9)
					{
						// the system side's as counted up to this clock (the record was taken a clock or more before the
						// write: within the last 256 clocks)
						bool ok = false;
						for (size_t i = shist.size(); i-- > 0 && i + 256 >= shist.size() && !ok;) ok = shist[i][k - 5] == d;
						if (!ok) fail("a system counter not as counted", k, d);
					}
				}
				else
				{
					// an event: the oldest one waiting with this code
					size_t i = 0;
					while (i < evs.size() && evs[i].code != code) i++;
					if (i == evs.size()) fail("an event logged that did not happen", code, d);
					else
					{
						const u64 late = (u64)(u32)(d - (u32)evs[i].clk);
						if (late > 40) fail("an event logged late", code, late);
						if (late > maxLate) maxLate = late;
						evs.erase(evs.begin() + i);
					}
				}
			}
		}
		t->clk = 1; t->eval(); t->clk = 0; t->eval();
		nSys += PS_SYS;
		sysClk++;
	}
	// the last few may still be on their way
	size_t old = 0;
	for (auto &e : evs) if (e.clk + 2000 < sysClk) old++;
	if (old) fail("events never logged", old, evs.size());
	printf("%llu system clocks, %d events (%zu still on their way), %d counter records, %zu STARTRENDERs; latest event "
	       "logged %llu clocks after it; %d errors\n", (unsigned long long)sysClk, nEv, evs.size(), nCnt, srs.size(),
	       (unsigned long long)maxLate, errors);
	if (ringFile)
	{
		FILE *f = fopen(ringFile, "wb");
		if (f) { fwrite(ring.data(), 8, ring.size(), f); fclose(f); }
	}
	delete t;
	return errors ? 1 : 0;
}
