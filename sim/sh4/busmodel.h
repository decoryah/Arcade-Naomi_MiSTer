// busmodel.h: the memory side of the SH-4 port's external bus (IBus_1 as sh4_cache.sv drives it) for the benches
// (tb_trace.cpp, tb_cache.cpp). One transaction at a time:
//   - a single access (req_burst 0) answers LAT clocks after it is accepted (a write writes at its accept);
//   - a line read (req_burst, a read) answers with 8 beats: the requested longword after LAT clocks, then the rest of
//     its 32-byte line in wrapping order, one every GAP clocks;
//   - a line write (req_burst, a write) is 8 accepted beats, one every GAP clocks, each with its own address, answered
//     once LAT clocks after the eighth.
// A beat or an answer is held until the core takes it. LAT 1 and GAP 1 is HS3's own bench: the answer the clock after
// the request. Call edge() at each rising edge with what the core drove before it, then present reqReady, rspValid
// and rdata.
//
// sys (tb_trace -sys): the core's memory as the machine has it (cpu_bridge.sv, aw_bus.sv), in the CPU's clocks. Writes
// are posted: answered the clock after they are in, the system side busy with them for sysWr clocks (a line) or sysSw
// (a single one), which a read that follows waits out. A read of main RAM asks the second-level cache (128 KB
// direct-mapped, lines of 32 bytes; a miss fills the line, a line write puts it in, a miss of the line after the last
// miss brings four): the first longword after sysHit clocks if the line is there, sysMiss if DDR3 is asked; other
// memory sysMiss, registers sysReg.
#pragma once
#include <cstdlib>
#include <cstdio>
#include <cstdint>
#include <functional>
#include <vector>

struct BusModel
{
	int lat = 1, gap = 1;
	std::function<uint32_t(uint32_t, uint32_t)> read;					// (address, size)
	std::function<void(uint32_t, uint32_t, uint32_t, uint32_t)> write;	// (address, data, strobes, size)

	bool reqReady = true, rspValid = false;
	uint32_t rdata = 0, rdata2 = 0;
	bool rspTwo = false, reqPairs = false, pairsOn = false, pairLine = false, lastHit = false;	// -pairs: a line found is given two longwords a beat
	uint64_t lineReads = 0, lineWrites = 0, singles = 0;
	bool sys = false;
	int sysHit = 9, sysMiss = 42, sysReg = 10, sysWr = 8, sysSw = 5, sysAhead = 8;
	uint64_t l2Hits = 0, l2Misses = 0, l2Ahead = 0, waitWr = 0;
	// the second-level cache's shape, to try others: sets and ways (least recently used out), instruction fills in
	// a cache of their own (l2Split: l2ISets sets of l2IWays), four lines brought at a sequential miss (l2AheadOn)
	int l2Sets = 4096, l2Ways = 1, l2Split = 0, l2ISets = 2048, l2IWays = 1, l2AheadOn = 1;
	bool isI = false;				// the request is an instruction fill (set by the bench before edge())
	uint64_t l2IHits = 0, l2IMisses = 0;
	std::vector<uint32_t> l2[2];	// per cache: sets x ways of (line + 1), most recently used first
	uint32_t seqLast = 0xFFFFFFFF;
	int sysBusy = 0;
	// l2Back (sh4_l2.sv since build k): the lines read ahead arrive behind the CPU's back, a line every 8 clocks;
	// meanwhile a read found in the cache is answered (unless it is one of those lines and not all here yet), and
	// everything else waits for the last of them
	int l2Back = 0, backLeft = 0, backN = 0;
	uint32_t backL0 = 0;
	uint64_t waitBack = 0;
	int backWait() { const int b = backLeft; backLeft = 0; waitBack += b; return b; }

	static bool isMain(uint32_t a) { return ((a >> 26) & 7) == 3; }
	void l2Init()
	{
		l2[0].assign((size_t)l2Sets * l2Ways, 0);
		l2[1].assign((size_t)l2ISets * l2IWays, 0);
	}
	// look a line up in cache c (found: moved to the front); put: bring it in at the front
	// l2Protect: a line an instruction fill brought (bit 31) is replaced only if every way holds one
	int l2Protect = 0, l2AheadN = 4, l2AheadAl = 0, l2Stream = 0;
	uint64_t l2Streams = 0;
	bool l2Peek(int c, uint32_t l)
	{
		const int sets = c ? l2ISets : l2Sets, ways = c ? l2IWays : l2Ways;
		if (l2[c].empty()) l2Init();
		const uint32_t *s = &l2[c][(size_t)(l % sets) * ways];
		for (int k = 0; k < ways; k++) if ((s[k] & 0x7FFFFFFF) == l + 1) return true;
		return false;
	}
	bool l2Find(int c, uint32_t l, bool put)
	{
		const int sets = c ? l2ISets : l2Sets, ways = c ? l2IWays : l2Ways;
		if (l2[c].empty()) l2Init();
		uint32_t *s = &l2[c][(size_t)(l % sets) * ways];
		int k = 0;
		while (k < ways && (s[k] & 0x7FFFFFFF) != l + 1) k++;
		const bool found = k < ways;
		if (!found && !put) return false;
		uint32_t e = (l + 1) | ((l2Protect && isI) ? 0x80000000u : 0);
		if (found) e |= s[k] & 0x80000000u;
		else
		{
			k = ways - 1;
			if (l2Protect && !isI)
			{
				// the least recently used way that is not code, if there is one
				int j = ways - 1;
				while (j >= 0 && (s[j] & 0x80000000u)) j--;
				if (j >= 0) k = j;
			}
		}
		for (; k > 0; k--) s[k] = s[k - 1];
		s[0] = e;
		return found;
	}
	void l2Drop(int c, uint32_t l)
	{
		const int sets = c ? l2ISets : l2Sets, ways = c ? l2IWays : l2Ways;
		if (l2[c].empty()) l2Init();
		uint32_t *s = &l2[c][(size_t)(l % sets) * ways];
		for (int k = 0; k < ways; k++) if ((s[k] & 0x7FFFFFFF) == l + 1) s[k] = 0;
	}
	// the clocks to a read's first answer; fills the second-level cache as the machine does
	int sysRead(uint32_t a, bool line)
	{
		int w = sysBusy; waitWr += sysBusy; sysBusy = 0;
		a &= 0x1FFFFFFF;
		if ((a >> 26) == 7) return 2;		// the SH-4's own registers: sh4_periph.sv, beside the core
		if (!isMain(a)) return w + backWait() + ((a >> 26) == 0 && (a & 0x01FFFFFF) >= 0x005F6800 && (a & 0x01FFFFFF) < 0x00800000 ? sysReg : sysMiss);
		const uint32_t l = (a & 0xFFFFFF) >> 5;
		const int c = (l2Split && isI) ? 1 : 0;
		if (l2Find(c, l, false))
		{
			l2Hits++; if (isI) l2IHits++;
			lastHit = true;
			if (backLeft > 0 && l >= backL0 && l - backL0 < (uint32_t)backN && backLeft > sysAhead * (backN - 1 - (int)(l - backL0)))
				w += backWait();
			// l2Stream: a line found whose next is not here: the next l2AheadN lines are fetched behind the CPU's back
			// (the system side is busy with it for a DDR3 read's time)
			if (l2Stream && line && sysBusy == 0 && l + 1 <= 0x7FFFC && !l2Peek(c, l + 1))
			{
				for (uint32_t i = 1; i <= (uint32_t)l2AheadN; i++) l2Find(c, l + i, true);
				l2Streams++; sysBusy = sysMiss + sysAhead * l2AheadN / 3;
			}
			return w + sysHit;
		}
		l2Misses++; if (isI) l2IMisses++;
		w += backWait();
		if (!line) return w + sysMiss;
		l2Find(c, l, true);
		if (l2AheadOn && (l == seqLast + 1 || l2AheadOn == 2 || (l2AheadOn == 3 && isI)) && l <= 0x7FFFC)
		{
			// l2AheadN lines in all; l2AheadAl: the group the line is in (aligned), else from the line on
			const uint32_t l0 = l2AheadAl ? (l / l2AheadN) * l2AheadN : l;
			for (uint32_t i = 0; i < (uint32_t)l2AheadN; i++) if (l0 + i != l) l2Find(c, l0 + i, true);
			seqLast = l0 + l2AheadN - 1; l2Ahead++;
			if (l2Back) { backLeft = w + sysMiss + 8 + sysAhead * (l2AheadN - 1); backL0 = l0; backN = l2AheadN; }    // (from this request on; sysAhead: clocks a line)
			else sysBusy = sysAhead * (l2AheadN - 1) / 3;
			if (l2AheadAl) w += (l - l0) * 4;		// its beats come after the lines before it
		}
		else seqLast = l;
		(void)line;
		return w + sysMiss;
	}

	void edge(bool reqValid, bool reqWrite, bool reqBurst, uint32_t addr, uint32_t wdata, uint32_t wstrb, uint32_t size,
			  bool rspReady)
	{
		const bool accept = reqValid && reqReady;
		if (backLeft > 0) backLeft--;
		if (accept && reqWrite && mode == IDLE && sys && backLeft > 0) sysBusy += backWait();
		if (rspValid && rspReady) rspValid = false;
		switch (mode)
		{
		case IDLE:
			if (!accept) break;
			if (reqBurst && reqWrite) { write(addr, wdata, wstrb, 2); beat = 1; cnt = gap - 1; mode = WR; lineWrites++; waddr = addr; }
			else if (reqBurst)
			{
				base = addr & ~31u; word = (addr >> 2) & 7; beat = 0; mode = RD; lineReads++;
				lastHit = false;
				cnt = (sys ? sysRead(addr, true) : lat) - 1;
				pairLine = pairsOn && reqPairs && sys && lastHit;
			}
			else
			{
				if (reqWrite) write(addr, wdata, wstrb, size);
				saddr = addr; swrite = reqWrite; ssize = size;
				cnt = lat - 1; mode = SINGLE; singles++;
				if (sys && reqWrite) { cnt = 0; sysBusy += sysSw; }
				else if (sys) cnt = sysRead(addr, false) - 1;
			}
			break;
		case SINGLE:
			if (cnt > 0) cnt--;
			else if (!rspValid) { rspValid = true; rdata = swrite ? 0 : read(saddr, ssize); mode = DONE; }
			break;
		case RD:
			if (cnt > 0) cnt--;
			else if (!rspValid)
			{
				rspValid = true;
				rspTwo = pairLine;
				if (pairLine)
				{
					const uint32_t p = ((word >> 1) + beat) & 3;
					rdata = read(base | (p << 3), 2); rdata2 = read(base | (p << 3) | 4, 2);
					if (++beat == 4) mode = DONE;
				}
				else
				{
				rdata = read(base | (((word + beat) & 7) << 2), 2);
				if (++beat == 8) mode = DONE;
				}
				cnt = gap - 1;
			}
			break;
		case WR:
			if (accept)
			{
				write(addr, wdata, wstrb, 2);
				if (++beat == 8)
				{
					mode = WR_RSP; cnt = lat - 1;
					if (sys)
					{
						cnt = 0; sysBusy += sysWr;
						if (isMain(waddr & 0x1FFFFFFF))
						{
							const uint32_t l = (waddr & 0xFFFFFF) >> 5;
							l2Find(0, l, true);
							if (l2Split) l2Drop(1, l);
						}
					}
				}
				else cnt = gap - 1;
			}
			else if (cnt > 0) cnt--;
			break;
		case WR_RSP:
			if (cnt > 0) cnt--;
			else if (!rspValid) { rspValid = true; rdata = 0; mode = DONE; }
			break;
		case DONE:	// the last answer out: idle once it is taken
			if (!rspValid) mode = IDLE;
			break;
		}
		if (mode == DONE && !rspValid) mode = IDLE;
		if (sysBusy > 0 && mode != RD && mode != SINGLE) sysBusy--;
		reqReady = (mode == IDLE && !rspValid) || (mode == WR && cnt == 0);
	}

private:
	enum { IDLE, SINGLE, RD, WR, WR_RSP, DONE } mode = IDLE;
	int cnt = 0, beat = 0;
	uint32_t base = 0, word = 0, saddr = 0, ssize = 0;
	bool swrite = false;
	uint32_t waddr = 0;
};
