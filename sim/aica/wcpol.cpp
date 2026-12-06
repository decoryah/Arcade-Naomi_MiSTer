// wcpol.cpp: the voices' wave-cache policies on a recorded fetch stream (tb_voices -dump: each fetch's byte address,
// and after each sample 0x80000000 | the clocks its pass took with a memory that answers at once). A timeline model:
// a sample's fetches spread evenly over its pass; a hit costs nothing more, a miss stalls the pass until its line is in
// (a read takes `lat` clocks; up to four in flight, one issued every 4 clocks); a read-ahead does not stall. A pass
// starts at its tick or when the one before ends, ticks coming while three are owed are lost (aica_voices.sv). Prints
// the misses a sample, the samples whose pass outlasts 1,836 clocks and the ticks lost.
//
// usage: wcpol <dump> <words> <line words> <ways 1|2> <lat> <policy: none|every|tagged|last> [-from sample]
//   none: a line read on a miss only; every: on each access the next line read ahead if absent (aica_wcache.sv's
//   first version); tagged: the next line read ahead on a miss and on the first hit of a line that was read ahead;
//   last: the next line read ahead when the line's last word is read
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <vector>
#include <deque>
#include <algorithm>

int main(int argc, char **argv)
{
	if (argc < 7) { fprintf(stderr, "usage: wcpol <dump> <words> <line> <ways> <lat> <none|every|tagged|last> [-from n]\n"); return 2; }
	FILE *f = fopen(argv[1], "rb");
	const int words = atoi(argv[2]), line = atoi(argv[3]), ways = atoi(argv[4]), lat = atoi(argv[5]);
	const char *pol = argv[6];
	long from = 0;
	for (int i = 7; i < argc; i++) if (!strcmp(argv[i], "-from")) from = atol(argv[++i]);
	const int sets = words / line / ways;
	struct Way { uint32_t tag = ~0u; uint64_t ready = 0; bool pf = false; uint64_t used = 0; };
	std::vector<Way> c((size_t)sets * ways);
	std::vector<uint64_t> inflight;                     // completion times of reads in flight
	uint64_t issueFree = 0, t = 0, sampleStart = 0;
	long samples = 0, misses = 0, over = 0, lost = 0, waitsPf = 0, pfs = 0, counted = 0;
	int owed = 0;
	std::vector<uint32_t> buf;
	uint32_t w;
	auto find = [&](uint32_t ln) -> Way * {
		Way *s = &c[(size_t)(ln % sets) * ways];
		for (int k = 0; k < ways; k++) if (s[k].tag == ln) return &s[k];
		return nullptr;
	};
	const bool fifo = getenv("REPL") && !strcmp(getenv("REPL"), "fifo");     // REPL=fifo: round robin, else LRU
	std::vector<int> rr(sets);
	auto victim = [&](uint32_t ln) -> Way * {
		Way *s = &c[(size_t)(ln % sets) * ways];
		if (fifo) { int &p = rr[ln % sets]; Way *v = &s[p]; p = (p + 1) % ways; return v; }
		Way *v = &s[0];
		for (int k = 1; k < ways; k++) if (s[k].used < v->used) v = &s[k];
		return v;
	};
	auto issue = [&](uint64_t now) -> uint64_t {        // a read issued at or after now: its completion time
		inflight.erase(std::remove_if(inflight.begin(), inflight.end(), [&](uint64_t x) { return x <= now; }), inflight.end());
		uint64_t at = std::max(now, issueFree);
		if (inflight.size() >= 4) { std::sort(inflight.begin(), inflight.end()); at = std::max(at, inflight[inflight.size() - 4]); }
		issueFree = at + 4;
		inflight.push_back(at + lat);
		return at + lat;
	};
	auto prefetch = [&](uint32_t ln, uint64_t now) {
		if (find(ln)) return;
		inflight.erase(std::remove_if(inflight.begin(), inflight.end(), [&](uint64_t x) { return x <= now; }), inflight.end());
		if (inflight.size() >= 4) return;               // no room: dropped
		Way *v = victim(ln);
		v->tag = ln; v->ready = issue(now); v->pf = true; v->used = now;
		pfs++;
	};
	uint64_t nominal = 0;
	while (fread(&w, 4, 1, f) == 1) {
		if (!(w & 0x80000000u)) { buf.push_back(w); continue; }
		const uint32_t base = w & 0x7fffffff;
		// the pass: starts at its tick, or when the last one ended
		const uint64_t tick = nominal; nominal += 1836;
		if (sampleStart > tick + 3 * 1836) { lost++; buf.clear(); continue; }    // (approximately: owed full)
		t = std::max<uint64_t>(tick, sampleStart);
		const uint64_t start = t;
		uint64_t stall = 0;
		const size_t n = buf.size();
		for (size_t k = 0; k < n; k++) {
			const uint64_t now = start + stall + (n ? base * k / n : 0);
			const uint32_t a = buf[k] & 0x1fffff, wd = a >> 3, ln = wd / line;
			Way *h = find(ln);
			bool miss = false;
			if (h) {
				if (h->ready > now) { stall += h->ready - now; waitsPf++; }
				h->used = now;
				if (!strcmp(pol, "tagged") && h->pf) { h->pf = false; prefetch(ln + 1, now); }
			} else {
				miss = true;
				Way *v = victim(ln);
				v->tag = ln; v->pf = false;
				v->ready = issue(now);
				stall += v->ready - now;
				v->used = v->ready;
				if (samples >= from) misses++;
				if (!strcmp(pol, "tagged")) prefetch(ln + 1, now);
			}
			if (!strcmp(pol, "every")) prefetch(ln + 1, now);
			if (!strcmp(pol, "last") && (wd % line) == (uint32_t)(line - 1)) prefetch(ln + 1, now);
			(void)miss;
		}
		const uint64_t dur = base + stall;
		sampleStart = start + dur;
		if (samples >= from) { counted++; if (dur > 1836) over++; }
		samples++;
		buf.clear();
	}
	printf("%d words, lines of %d, %d-way, %s, miss %d clocks: %.2f misses a sample, %.2f%% of the passes over 1,836 "
		   "clocks, %ld ticks lost (%.2f%%), %ld read-aheads, %ld hits waited for one (%ld samples, from %ld)\n", words,
		   line, ways, pol, lat, (double)misses / (counted ? counted : 1), 100.0 * over / (counted ? counted : 1), lost,
		   100.0 * lost / (samples ? samples : 1), pfs, waitsPf, samples, from);
	return 0;
}
