// Atomiswave workload profiler for Flycast. See awprof.h.
#include "awprof.h"
#include "hw/sh4/sh4_if.h"
#include "hw/sh4/sh4_mem.h"
#include "hw/sh4/sh4_mmr.h"
#include "hw/sh4/sh4_opcode_list.h"
#include "hw/sh4/modules/mmu.h"
#include "hw/pvr/ta_ctx.h"
#include "hw/pvr/pvr_regs.h"
#include "hw/pvr/pvr_mem.h"
#include "hw/arm7/arm7.h"
#include "hw/aica/aica_if.h"
#include "hw/aica/aica_mem.h"
#include "cfg/option.h"

#include <stb_image_write.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

extern u32 sq_remap[64];	// hw/sh4/modules/mmu.cpp: the store queues' 1 MB pages when only they are translated

namespace awprof
{
bool enabled = false;

// ---------------------------------------------------------------------------
// Per-vblank counters
// ---------------------------------------------------------------------------
#define FRAME_FIELDS \
	X(instr) X(idle_instr) X(issue_cyc) X(idle_issue_cyc) X(idle_miss) \
	X(i_fp_s) X(i_fp_d) X(i_ftrv) X(i_fipr) X(i_fsca_fsrra) X(i_fdiv_s) X(i_fdiv_d) X(i_fpmov) \
	X(i_mem) X(i_branch) X(i_mul) X(i_sleep) \
	X(ic_fetch) X(ic_miss) X(ic_fill_B) X(ifetch_unc_B) \
	X(oc_rd) X(oc_wr) X(oc_rmiss) X(oc_wmiss) X(ram_fill_B) X(ram_wb_B) X(ram_wt_B) \
	X(ram_unc_rd_B) X(ram_unc_wr_B) X(vram_rd_B) X(vram_wr_B) X(ta_wr_B) X(bios_rd_B) \
	X(holly_n) X(pvrreg_n) X(aica_n) X(aicaram_B) X(a0misc_n) X(p4reg_n) X(ocram_n) X(sq_st_B) X(other_n) \
	X(sq_ta_B) X(sq_vram_B) X(sq_ram_B) X(sq_other_B) \
	X(ch2_ta_B) X(ch2_tex_B) X(cart_dma_B) X(cart_pio_B) X(g2_dma_B) \
	X(renders) X(rtt) X(ta_B) X(passes) X(autosort_passes) \
	X(op_strips) X(op_tris) X(pt_strips) X(pt_tris) X(tr_strips) X(tr_tris) X(tr_tris_autosort) \
	X(verts) X(mod_vols) X(mod_tris) \
	X(op_area) X(pt_area) X(tr_area) X(tex_area) X(twovol_strips) X(shadow_strips) \
	X(tex_unique) X(tex_B) X(p0_data_n) X(p0_ifetch_n) X(sq_tlb_n) X(sq_tlb_miss_n) X(mmu_at) X(ccr) \
	X(tm_n) X(tm_pix) X(tm_op_inst) X(tm_op_rows) X(tm_tr_inst) X(tm_tr_rows) X(tm_tr_inst_pass) X(tm_tr_rows_pass) \
	X(tm_pass_sum) X(tm_pass_max) X(tm_shade_op) X(tm_shade_tr) X(tm_texels) X(tm_tex_nc_B) \
	X(tm_miss_64) X(tm_miss_256) X(tm_miss_1024) X(tm_miss_4096) X(tm_miss_4096w4) \
	X(au_n) X(au_arm) X(au_ch) X(au_ch_max) X(au_pcm16) X(au_pcm8) X(au_adpcm) X(au_adpcm_st) X(au_lpf) X(au_plfo) X(au_alfo) \
	X(au_dsp_send) X(au_rate_max) X(au_adpcm_rate) X(au_adpcm_rate_max) X(au_wave_rate) X(au_wave_rate_max) \
	X(au_dsp_steps) X(au_dsp_last) X(au_dsp_mrd) X(au_dsp_mwt)

#define X(n) F_##n,
enum FrameField { FRAME_FIELDS F_COUNT };
#undef X
#define X(n) #n,
static const char *fieldNames[] = { FRAME_FIELDS };
#undef X

static u64 cur[F_COUNT];
static u64 tot[F_COUNT];
static u64 missCount;	// cumulative I/O-cache line misses (for idle attribution)
static u64 frameNo;
static FILE *csv;
static std::string outPrefix;
static bool finished;

// Optional instruction trace (AWPROF_TRACE_FRAME / AWPROF_TRACE_COUNT) for debugging
static FILE *traceF;
static bool tracing;
static u64 traceFrame = ~0ull;
static u64 traceLeft;

// SH-4 trace (AWPROF_SH4_TRACE=<instruction>,<count>) for an RTL bench (sim/sh4/tb_trace.cpp), little endian:
//   "AWS1", u32 RAM bytes, the RAM; u32 area 0 bytes (2 MB), area 0 as the CPU reads it (BIOS); u32 count of state
//   words (89), the state before the first traced instruction: r0..r15, r_bank0..7, SR, GBR, SSR, SPC, SGR, DBR, VBR,
//   MACH, MACL, PR, FPUL, FPSCR, PC, fr0..15, xf0..15, CCR, QACR0, QACR1, MMUCR, the two store queues (16 words);
//   then records: 'S' u32 pc, opcode, r0..r15, SR, GBR, MACH, MACL, PR, FPUL, FPSCR (the state before it);
//                 'X' u32 id, value: a register not in 'S' changed since the last 'S' (0..15 fr, 16..31 xf, 32..39
//                     r_bank, 40 SSR, 41 SPC, 42 VBR, 43 SGR, 44 DBR), written just before that 'S';
//                 'R' / 'W' u32 address, size (1, 2, 4, 8), value low, value high: a load or store the instruction made;
//                 'D' u32 address, size, then the bytes: a DMA's block as it landed in RAM (after the fact);
//                 'I' u32 event: an interrupt (its INTEVT) or exception (0x10000 | EXPEVT) being taken;
//                 'U' (once, before the first 'S') the UTLB: 64 u32 as its address array reads (VPN, D, V, ASID),
//                     64 as its data array reads, then the 64 entries of Flycast's store-queue remap (sq_remap);
//                 'Q' u32 address, target: a store-queue transfer (PREF) and the address Flycast sent it to;
//                 'E' u32 address, size, then the bytes: a channel-2 DMA's read of RAM (to the tile accelerator), as
//                     it read them, after the instruction that started it.
// Interpreter only (the memory handlers are wrapped there). Never commit a trace: it holds the game's RAM.
static FILE *shTraceF;
static u64 shTraceAt = ~0ull, shTraceLeft;
static u32 shRare[45];

// ---------------------------------------------------------------------------
// Opcode classification
// ---------------------------------------------------------------------------
enum OpClass : u8 { OC_OTHER, OC_FP_ARITH, OC_FTRV, OC_FIPR, OC_FSCA, OC_FDIV, OC_FPMOV, OC_BRANCH, OC_MUL, OC_SLEEP };
static u8 opClass[0x10000];
static bool opMem[0x10000];
static u8 opIssue[0x10000];
static u64 opHist[0x10000];
static std::map<u32, u64> fpscrSeen;    // FPSCR at each FPU arithmetic instruction (interpreter only)
// Register accesses by address (reads, writes): the SH-4's on-chip registers (P4, also reached through area 7),
// its cache and TLB arrays (by 16 MB block), Holly, PVR, AICA registers and the rest of area 0 outside memory.
// Interpreter only, as the other data-access counts.
struct RegCount { u64 rd = 0, wr = 0; };
static std::map<u32, RegCount> regSeen;
static u64 regOverflow;
// Interrupts and exceptions taken (INTEVT, or 0x10000 | EXPEVT) and Holly interrupts raised (0x20000 | id)
static std::map<u32, u64> eventSeen;

static inline void regAccess(u32 key, bool write)
{
	auto it = regSeen.find(key);
	if (it == regSeen.end())
	{
		if (regSeen.size() >= 50000)
		{
			regOverflow++;
			return;
		}
		it = regSeen.emplace(key, RegCount()).first;
	}
	if (write)
		it->second.wr++;
	else
		it->second.rd++;
}
static bool tablesBuilt;

static std::string mnemonic(const char *diss)
{
	std::string m;
	for (const char *p = diss; *p && *p != ' '; p++)
		m += (char)tolower(*p);
	return m;
}

static void buildTables()
{
	tablesBuilt = true;
	for (u32 op = 0; op < 0x10000; op++)
	{
		const sh4_opcodelistentry *d = OpDesc[op];
		if (d == nullptr || d->diss == nullptr) {
			opClass[op] = OC_OTHER;
			continue;
		}
		opIssue[op] = d->IssueCycles;
		std::string m = mnemonic(d->diss);
		std::string full = d->diss;
		std::transform(full.begin(), full.end(), full.begin(), ::tolower);
		opMem[op] = full.find('@') != std::string::npos;
		OpClass c = OC_OTHER;
		if (m == "ftrv") c = OC_FTRV;
		else if (m == "fipr") c = OC_FIPR;
		else if (m == "fsca" || m == "fsrra") c = OC_FSCA;
		else if (m == "fdiv" || m == "fsqrt") c = OC_FDIV;
		else if (m == "fadd" || m == "fsub" || m == "fmul" || m == "fmac" || m == "fcmp/eq" || m == "fcmp/gt"
				|| m == "float" || m == "ftrc" || m == "fabs" || m == "fneg" || m == "fcnvsd" || m == "fcnvds")
			c = OC_FP_ARITH;
		else if (m.rfind("fmov", 0) == 0 || m == "flds" || m == "fsts" || m == "fldi0" || m == "fldi1"
				|| m == "fschg" || m == "frchg"
				|| ((m.rfind("lds", 0) == 0 || m.rfind("sts", 0) == 0)
						&& (full.find("fpscr") != std::string::npos || full.find("fpul") != std::string::npos)))
			c = OC_FPMOV;
		else if (m == "bt" || m == "bf" || m == "bt.s" || m == "bf.s" || m == "bra" || m == "bsr" || m == "braf"
				|| m == "bsrf" || m == "jmp" || m == "jsr" || m == "rts" || m == "rte")
			c = OC_BRANCH;
		else if (m == "mul.l" || m == "muls.w" || m == "mulu.w" || m == "dmuls.l" || m == "dmulu.l"
				|| m == "mac.l" || m == "mac.w" || m == "muls" || m == "mulu")
			c = OC_MUL;
		else if (m == "sleep")
			c = OC_SLEEP;
		opClass[op] = c;
	}
}

// ---------------------------------------------------------------------------
// Memory regions
// ---------------------------------------------------------------------------
enum Region { R_RAM, R_VRAM, R_TA, R_BIOS, R_HOLLY, R_PVRREG, R_AICAREG, R_AICARAM, R_A0MISC, R_P4REG, R_OTHER };

static inline Region classify(u32 phys)
{
	switch (phys >> 26)
	{
	case 0:
		if (phys < 0x00200000) return R_BIOS;
		if (phys >= 0x005F0000 && phys < 0x005F8000) return R_HOLLY;
		if (phys >= 0x005F8000 && phys < 0x005FA000) return R_PVRREG;
		if (phys >= 0x00700000 && phys < 0x00800000) return R_AICAREG;
		if (phys >= 0x00800000 && phys < 0x01000000) return R_AICARAM;
		return R_A0MISC;
	case 1: return R_VRAM;
	case 3: return R_RAM;
	case 4: return R_TA;
	case 7: return R_P4REG;
	default: return R_OTHER;
	}
}

// ---------------------------------------------------------------------------
// SH-4 cache model (direct mapped, 32-byte lines: 8 KB I-cache, 16 KB O-cache)
// ---------------------------------------------------------------------------
struct Line { u32 tag = 0; bool valid = false; bool dirty = false; };
static Line icLines[256];
static Line ocLines[512];

static inline u32 icIndex(u32 a)
{
	return CCN_CCR.IIX ? ((a >> 5) & 0x7f) | ((a >> (25 - 7)) & 0x80) : (a >> 5) & 0xff;
}
static inline u32 ocIndex(u32 a)
{
	return CCN_CCR.OIX ? ((a >> (25 - 8)) & 0x100) | ((a >> 5) & (CCN_CCR.ORA ? 0x7f : 0xff))
			: (a >> 5) & (CCN_CCR.ORA ? 0x17f : 0x1ff);
}

static inline void ocAccess(u32 addr, u32 phys, u32 size, bool write, bool writeThrough)
{
	Line& l = ocLines[ocIndex(addr)];
	const u32 tag = phys >> 5;
	const bool hit = l.valid && l.tag == tag;
	if (!write)
	{
		if (!hit)
		{
			cur[F_oc_rmiss]++;
			missCount++;
			if (l.valid && l.dirty)
				cur[F_ram_wb_B] += 32;
			l.tag = tag; l.valid = true; l.dirty = false;
			cur[F_ram_fill_B] += 32;
		}
	}
	else if (writeThrough)
	{
		cur[F_ram_wt_B] += size;	// no write-allocate
	}
	else
	{
		if (!hit)
		{
			cur[F_oc_wmiss]++;
			missCount++;
			if (l.valid && l.dirty)
				cur[F_ram_wb_B] += 32;
			l.tag = tag; l.valid = true;
			cur[F_ram_fill_B] += 32;
		}
		l.dirty = true;
	}
}

static inline bool ocCacheableRam(u32 addr, u32& phys)
{
	const u32 top = addr >> 29;
	if (top == 5 || top == 7 || !CCN_CCR.OCE)
		return false;
	if (top < 4 && (addr & 0xFC000000) == 0x7C000000)
		return false;
	phys = addr & 0x1FFFFFFF;
	return classify(phys) == R_RAM;
}

static inline bool writeThroughFor(u32 addr)
{
	return (addr >> 29) == 4 ? !CCN_CCR.CB : CCN_CCR.WT;
}

// ---------------------------------------------------------------------------
// Spin / idle loop detection
//
// A loop iteration (between two taken backward branches to the same target) is idle when
// it leaves no net trace: the general registers and T are identical to the previous
// iteration's, every RAM location written during the iteration holds its original value
// again, and no "hard" side effect happened (I/O register write, store-queue flush that
// changes memory or feeds TA/VRAM, cache control). From the second consecutive idle
// iteration on, the iteration's instructions are counted as idle.
// ---------------------------------------------------------------------------
static u64 instrCount, cycCount, hardDirty;
static u64 idleMarkInstr, idleMarkCyc, idleMarkMiss;

struct JournalEnt { u32 addr; u32 size; u64 old; };
static constexpr u64 JOURNAL_SIZE = 1 << 16;
static JournalEnt journal[JOURNAL_SIZE];
static u64 jHead;

struct LoopStat { u64 iters = 0, cleanIters = 0, idleInstr = 0, instr = 0; u32 maxLen = 0; };
static std::unordered_map<u32, LoopStat> loopStats;

struct LoopEnt
{
	u32 head = 0;
	bool used = false;
	u64 lastInstr = 0, lastCyc = 0, lastHard = 0, lastJ = 0, lastLen = ~0ull, lastMiss = 0;
	u32 lastHash = 0;
	u32 streak = 0;
	u64 lru = 0;
	LoopStat *stat = nullptr;
};
static LoopEnt loopTab[16];
static u64 lruClock;
static constexpr u64 MAX_SPIN_LEN = 16384;
static constexpr u64 MAX_JOURNAL_PER_ITER = 4096;

static inline u64 ramValue(u32 addr, u32 size)
{
	u64 v = 0;
	memcpy(&v, &mem_b[addr & RAM_MASK], size);
	return v;
}

// true if every RAM location written since journal position 'from' holds its original value
static bool netUnchanged(u64 from)
{
	const u64 n = jHead - from;
	if (n == 0)
		return true;
	if (n > MAX_JOURNAL_PER_ITER)
		return false;
	static u32 seenAddr[2 * MAX_JOURNAL_PER_ITER];
	static u64 seenStamp[2 * MAX_JOURNAL_PER_ITER];
	static u64 stamp;
	stamp++;
	const u32 mask = 2 * MAX_JOURNAL_PER_ITER - 1;
	for (u64 j = from; j < jHead; j++)
	{
		const JournalEnt& e = journal[j & (JOURNAL_SIZE - 1)];
		u32 slot = (e.addr * 2654435761u) & mask;
		bool seen = false;
		while (seenStamp[slot] == stamp)
		{
			if (seenAddr[slot] == e.addr) { seen = true; break; }
			slot = (slot + 1) & mask;
		}
		if (seen)
			continue;
		seenStamp[slot] = stamp;
		seenAddr[slot] = e.addr;
		if (ramValue(e.addr, e.size) != e.old)
			return false;
	}
	return true;
}

static inline u32 hashRegs(const Sh4Context *ctx)
{
	u32 h = 2166136261u;
	for (int i = 0; i < 16; i++)
		h = (h ^ ctx->r[i]) * 16777619u;
	h = (h ^ ctx->sr.T) * 16777619u;
	return h;
}

void onBackBranch(Sh4Context *ctx, u32 from, u32 to)
{
	if (!enabled)
		return;
	const u32 h = hashRegs(ctx);
	LoopEnt *e = nullptr;
	LoopEnt *victim = &loopTab[0];
	for (auto& le : loopTab)
	{
		if (le.used && le.head == to) { e = &le; break; }
		if (!le.used || le.lru < victim->lru)
			victim = &le;
	}
	if (e == nullptr)
	{
		e = victim;
		e->used = true;
		e->head = to;
		e->lastInstr = instrCount;
		e->lastCyc = cycCount;
		e->lastMiss = missCount;
		e->lastHard = hardDirty;
		e->lastJ = jHead;
		e->lastHash = h;
		e->streak = 0;
		e->lru = ++lruClock;
		e->stat = &loopStats[to];
		return;
	}
	const u64 len = instrCount - e->lastInstr;
	LoopStat& ls = *e->stat;
	if (len <= MAX_SPIN_LEN)
	{
		ls.iters++;
		ls.instr += len;
		ls.maxLen = std::max<u32>(ls.maxLen, (u32)len);
	}
	const bool hashEq = h == e->lastHash;
	const bool hardEq = hardDirty == e->lastHard;
	// Same registers, no hard side effect, and either no net RAM change or an exact repeat of
	// the previous iteration's length (idle loops that store timer/poll values each pass).
	const bool clean = len <= MAX_SPIN_LEN && hashEq && hardEq && (len == e->lastLen || netUnchanged(e->lastJ));
	if (tracing)
		fprintf(traceF, "  <- back branch %08X -> %08X len=%llu writes=%llu hard=%llu hashEq=%d clean=%d streak=%u\n", from, to,
				(unsigned long long)len, (unsigned long long)(jHead - e->lastJ), (unsigned long long)(hardDirty - e->lastHard),
				hashEq, clean, e->streak);
	if (clean)
	{
		e->streak++;
		ls.cleanIters++;
		if (e->streak >= 2)
		{
			const u64 startI = std::max(e->lastInstr, idleMarkInstr);
			const u64 addI = instrCount - startI;
			cur[F_idle_instr] += addI;
			ls.idleInstr += addI;
			idleMarkInstr = instrCount;
			const u64 startC = std::max(e->lastCyc, idleMarkCyc);
			cur[F_idle_issue_cyc] += cycCount - startC;
			idleMarkCyc = cycCount;
			const u64 startM = std::max(e->lastMiss, idleMarkMiss);
			cur[F_idle_miss] += missCount - startM;
			idleMarkMiss = missCount;
		}
	}
	else
		e->streak = 0;
	e->lastInstr = instrCount;
	e->lastCyc = cycCount;
	e->lastMiss = missCount;
	e->lastHard = hardDirty;
	e->lastJ = jHead;
	e->lastHash = h;
	e->lastLen = len;
	e->lru = ++lruClock;
}

// ---------------------------------------------------------------------------
// Instruction hook
// ---------------------------------------------------------------------------
// Side-effect free UTLB lookup (Flycast's own lookup updates PTEH/PTEL and charges cycles)
static bool utlbLookup(u32 va, u32& pa)
{
	for (const TLB_Entry& e : UTLB)
	{
		if (!e.Data.V)
			continue;
		const u32 mask = mmu_mask[e.Data.SZ1 * 2 + e.Data.SZ0];
		if (((e.Address.VPN << 10) & mask) == (va & mask))
		{
			pa = ((e.Data.PPN << 10) & mask) | (va & ~mask);
			return true;
		}
	}
	return false;
}

static void sqFlush(Sh4Context *ctx, u32 addr)
{
	const u32 sqi = (addr >> 5) & 1;
	u32 dst = ((sqi ? CCN_QACR1.Area : CCN_QACR0.Area) << 26) | (addr & 0x03FFFFE0);
	if (CCN_MMUCR.AT)
	{
		// with address translation on, store-queue addresses go through the UTLB
		cur[F_sq_tlb_n]++;
		u32 pa;
		if (utlbLookup(addr, pa))
			dst = pa & 0x1FFFFFE0;
		else
			cur[F_sq_tlb_miss_n]++;
	}
	if (tracing)
		fprintf(traceF, "     SQ flush %08X -> %08X region %d\n", addr, dst, (int)classify(dst));
	switch (classify(dst))
	{
	case R_TA:
		if (dst & 0x01000000)
			cur[F_sq_vram_B] += 32;	// direct texture path
		else
			cur[F_sq_ta_B] += 32;	// polygon / YUV path
		hardDirty++;
		break;
	case R_VRAM:
		cur[F_sq_vram_B] += 32;
		hardDirty++;
		break;
	case R_RAM:
		cur[F_sq_ram_B] += 32;
		if (memcmp(&mem_b[dst & RAM_MASK], &ctx->sq_buffer[sqi], 32) != 0)
			hardDirty++;
		break;
	case R_BIOS:
		cur[F_sq_other_B] += 32;	// write to boot ROM: no effect
		break;
	default:
		cur[F_sq_other_B] += 32;
		hardDirty++;
		break;
	}
}

static void shRareRead(Sh4Context *ctx, u32 *v)
{
	for (int i = 0; i < 16; i++)
	{
		memcpy(&v[i], &ctx->fr[i], 4);
		memcpy(&v[16 + i], &ctx->xf[i], 4);
	}
	for (int i = 0; i < 8; i++)
		v[32 + i] = ctx->r_bank[i];
	v[40] = ctx->ssr; v[41] = ctx->spc; v[42] = ctx->vbr; v[43] = ctx->sgr; v[44] = ctx->dbr;
}

static void shTraceStep(Sh4Context *ctx, u16 op)
{
	if (shTraceF == nullptr)
	{
		shTraceF = fopen((outPrefix + ".sh4trace.bin").c_str(), "wb");
		if (shTraceF == nullptr)
		{
			shTraceAt = ~0ull;
			return;
		}
		const u32 head[2] = { 0x31535741, (u32)RAM_SIZE };
		fwrite(head, 4, 2, shTraceF);
		fwrite(&mem_b[0], 1, RAM_SIZE, shTraceF);
		const u32 a0 = 2 * 1024 * 1024;
		fwrite(&a0, 4, 1, shTraceF);
		std::vector<u32> rom(a0 / 4);
		for (u32 i = 0; i < a0; i += 4)
			rom[i / 4] = ReadMem32_nommu(0xA0000000 + i);
		fwrite(rom.data(), 4, rom.size(), shTraceF);
		u32 s[89];
		u32 n = 0;
		for (int i = 0; i < 16; i++) s[n++] = ctx->r[i];
		for (int i = 0; i < 8; i++) s[n++] = ctx->r_bank[i];
		s[n++] = ctx->sr.getFull(); s[n++] = ctx->gbr; s[n++] = ctx->ssr; s[n++] = ctx->spc; s[n++] = ctx->sgr;
		s[n++] = ctx->dbr; s[n++] = ctx->vbr; s[n++] = ctx->mac.h; s[n++] = ctx->mac.l; s[n++] = ctx->pr;
		s[n++] = ctx->fpul; s[n++] = ctx->fpscr.full; s[n++] = ctx->pc - 2;
		for (int i = 0; i < 16; i++) memcpy(&s[n++], &ctx->fr[i], 4);
		for (int i = 0; i < 16; i++) memcpy(&s[n++], &ctx->xf[i], 4);
		s[n++] = CCN_CCR.reg_data; s[n++] = CCN_QACR0.reg_data; s[n++] = CCN_QACR1.reg_data; s[n++] = CCN_MMUCR.reg_data;
		memcpy(&s[n], ctx->sq_buffer, 64);
		n += 16;
		fwrite(&n, 4, 1, shTraceF);
		fwrite(s, 4, n, shTraceF);
		u32 u[3 * 64];
		for (int i = 0; i < 64; i++)
		{
			u[i] = UTLB[i].Address.reg_data | UTLB[i].Data.D << 9 | UTLB[i].Data.V << 8;
			u[64 + i] = UTLB[i].Data.reg_data;
			u[128 + i] = sq_remap[i];
		}
		fputc('U', shTraceF);
		fwrite(u, 4, 3 * 64, shTraceF);
		shRareRead(ctx, shRare);
	}
	u32 v[45];
	shRareRead(ctx, v);
	for (u32 i = 0; i < 45; i++)
		if (v[i] != shRare[i])
		{
			const u32 x[2] = { i, v[i] };
			fputc('X', shTraceF);
			fwrite(x, 4, 2, shTraceF);
			shRare[i] = v[i];
		}
	u32 rec[25];
	rec[0] = ctx->pc - 2;
	rec[1] = op;
	for (int i = 0; i < 16; i++)
		rec[2 + i] = ctx->r[i];
	rec[18] = ctx->sr.getFull(); rec[19] = ctx->gbr; rec[20] = ctx->mac.h; rec[21] = ctx->mac.l; rec[22] = ctx->pr;
	rec[23] = ctx->fpul; rec[24] = ctx->fpscr.full;
	fputc('S', shTraceF);
	fwrite(rec, 4, 25, shTraceF);
	if (--shTraceLeft == 0)
	{
		fclose(shTraceF);
		shTraceF = nullptr;
		shTraceAt = ~0ull;
		fprintf(stderr, "awprof: SH-4 trace written\n");
	}
}

static inline void shTraceMem(char type, u32 addr, u32 size, u64 value)
{
	if (shTraceF == nullptr)
		return;
	const u32 rec[4] = { addr, size, (u32)value, (u32)(value >> 32) };
	fputc(type, shTraceF);
	fwrite(rec, 4, 4, shTraceF);
}

void onRamBlock(u32 dst, u32 size)
{
	if (shTraceF == nullptr || ((dst >> 26) & 7) != 3 || (dst >> 29) == 7)
		return;
	const u32 rec[2] = { dst, size };
	fputc('D', shTraceF);
	fwrite(rec, 4, 2, shTraceF);
	for (u32 i = 0; i < size; i++)
		fputc(mem_b[(dst + i) & RAM_MASK], shTraceF);
}

void onOp(Sh4Context *ctx, u16 op)
{
	if (!tablesBuilt)
		buildTables();
	if (instrCount >= shTraceAt)
		shTraceStep(ctx, op);
	if (tracing)
	{
		char buf[128];
		OpDesc[op]->Disassemble(buf, ctx->pc - 2, op);
		fprintf(traceF, "%08X %04X %-32s r0=%08X r1=%08X r2=%08X r3=%08X r4=%08X T=%u\n", ctx->pc - 2, op, buf,
				ctx->r[0], ctx->r[1], ctx->r[2], ctx->r[3], ctx->r[4], ctx->sr.T);
		if (--traceLeft == 0)
		{
			tracing = false;
			fclose(traceF);
			traceF = nullptr;
		}
	}
	instrCount++;
	cycCount += opIssue[op];
	cur[F_instr]++;
	cur[F_issue_cyc] += opIssue[op];
	opHist[op]++;
	switch (opClass[op])
	{
	case OC_FP_ARITH: cur[ctx->fpscr.PR ? F_i_fp_d : F_i_fp_s]++; fpscrSeen[ctx->fpscr.full]++; break;
	case OC_FDIV: cur[ctx->fpscr.PR ? F_i_fdiv_d : F_i_fdiv_s]++; fpscrSeen[ctx->fpscr.full]++; break;
	case OC_FTRV: cur[F_i_ftrv]++; break;
	case OC_FIPR: cur[F_i_fipr]++; break;
	case OC_FSCA: cur[F_i_fsca_fsrra]++; break;
	case OC_FPMOV: cur[F_i_fpmov]++; break;
	case OC_BRANCH: cur[F_i_branch]++; break;
	case OC_MUL: cur[F_i_mul]++; break;
	case OC_SLEEP: cur[F_i_sleep]++; break;
	default: break;
	}
	if (opMem[op])
		cur[F_i_mem]++;

	// cache control instructions: pref / ocbi / ocbp / ocbwb / movca.l
	if ((op & 0xF00F) == 0x0003)
	{
		const u32 sub = op & 0x00F0;
		if (sub < 0x80 || sub > 0xC0)
			return;
		const u32 addr = ctx->r[(op >> 8) & 0xF];
		if (sub == 0x80 && (addr >> 26) == 0x38)
		{
			if (shTraceF != nullptr)
			{
				// where storeq.cpp sends it: the UTLB remap with translation on, else QACR0 for both queues
				u32 dst;
				if (CCN_MMUCR.AT)
					mmu_TranslateSQW(addr, &dst);
				else
					dst = (CCN_QACR0.Area << 26) | (addr & 0x03FFFFE0);
				const u32 rec[2] = { addr, dst };
				fputc('Q', shTraceF);
				fwrite(rec, 4, 2, shTraceF);
			}
			sqFlush(ctx, addr);
			return;
		}
		u32 phys;
		if (!ocCacheableRam(addr, phys))
			return;
		Line& l = ocLines[ocIndex(addr)];
		const bool hit = l.valid && l.tag == (phys >> 5);
		switch (sub)
		{
		case 0x80:	// pref
			ocAccess(addr, phys, 4, false, false);
			break;
		case 0x90:	// ocbi
			if (hit) l.valid = false;
			break;
		case 0xA0:	// ocbp
			if (hit) {
				if (l.dirty) cur[F_ram_wb_B] += 32;
				l.valid = false;
			}
			break;
		case 0xB0:	// ocbwb
			if (hit && l.dirty) {
				cur[F_ram_wb_B] += 32;
				l.dirty = false;
			}
			break;
		case 0xC0:	// movca.l: allocate without line fill
			if (!hit) {
				if (l.valid && l.dirty)
					cur[F_ram_wb_B] += 32;
				l.tag = phys >> 5;
				l.valid = true;
				l.dirty = false;
			}
			break;
		}
	}
}

// ---------------------------------------------------------------------------
// Memory access wrappers
// ---------------------------------------------------------------------------
static inline void cacheArrayWrite(u32 addr, u32 data)
{
	const bool assoc = addr & 8;
	if ((addr & 0xFF000000) == 0xF0000000)		// I-cache address array
	{
		Line& l = icLines[(addr >> 5) & 0xff];
		if (!assoc || (l.valid && (l.tag >> 5) == ((data >> 10) & 0x7ffff)))
			l.valid = data & 1;
	}
	else if ((addr & 0xFF000000) == 0xF4000000)	// O-cache address array
	{
		const u32 idx = (addr >> 5) & 0x1ff;
		Line& l = ocLines[idx];
		const bool match = !assoc || (l.valid && (l.tag >> 5) == ((data >> 10) & 0x7ffff));
		if (match)
		{
			if (l.valid && l.dirty)
				cur[F_ram_wb_B] += 32;
			l.valid = data & 1;
			l.dirty = (data >> 1) & 1;
			if (!assoc)
				l.tag = (((data >> 10) & 0x7ffff) << 5) | (idx & 0x1f);
		}
	}
}

static inline void dataAccess(u32 addr, u32 size, bool write)
{
	const u32 top = addr >> 29;
	if (top == 7)
	{
		if ((addr & 0xFC000000) == 0xE0000000)
			cur[F_sq_st_B] += size;
		else if (addr >= 0xFC000000)
		{
			cur[F_p4reg_n]++;
			regAccess(addr, write);
		}
		else
		{
			cur[F_other_n]++;
			regAccess(addr & 0xFF000000, write);
		}
		return;
	}
	if (top < 4 && (addr & 0xFC000000) == 0x7C000000)
	{
		cur[F_ocram_n]++;
		return;
	}
	if (top < 4)
		cur[F_p0_data_n]++;	// P0/U0: translated when MMUCR.AT=1
	const u32 phys = addr & 0x1FFFFFFF;
	const Region r = classify(phys);
	switch (r)
	{
	case R_RAM:
		if (top != 5 && CCN_CCR.OCE)
		{
			cur[write ? F_oc_wr : F_oc_rd]++;
			ocAccess(addr, phys, size, write, writeThroughFor(addr));
		}
		else
			cur[write ? F_ram_unc_wr_B : F_ram_unc_rd_B] += size;
		break;
	case R_VRAM: cur[write ? F_vram_wr_B : F_vram_rd_B] += size; break;
	case R_TA: cur[F_ta_wr_B] += size; break;
	case R_BIOS: cur[F_bios_rd_B] += size; break;
	case R_HOLLY: cur[F_holly_n]++; regAccess(phys, write); break;
	case R_PVRREG: cur[F_pvrreg_n]++; regAccess(phys, write); break;
	case R_AICAREG: cur[F_aica_n]++; regAccess(phys, write); break;
	case R_AICARAM: cur[F_aicaram_B] += size; break;
	case R_A0MISC: cur[F_a0misc_n]++; regAccess(phys, write); break;
	case R_P4REG: cur[F_p4reg_n]++; regAccess(phys | 0xE0000000, write); break;
	default: cur[F_other_n]++; break;
	}
}

template<typename T>
static inline void dataWrite(u32 addr, T data)
{
	dataAccess(addr, sizeof(T), true);
	if (aicaTracing && (addr >> 29) != 7)           // the SH-4 writing sound RAM (interpreter only)
	{
		const u32 phys = addr & 0x1FFFFFFF;
		if (phys >= 0x00800000 && phys < 0x01000000)
		{
			if (sizeof(T) == 8)
			{
				onAicaRam(phys - 0x00800000, 4, (u32)data);
				onAicaRam(phys - 0x00800000 + 4, 4, (u32)((u64)data >> 32));
			}
			else
				onAicaRam(phys - 0x00800000, sizeof(T), (u32)data);
		}
	}
	const u32 top = addr >> 29;
	if (top != 7 && ((addr >> 26) & 7) == 3)
	{
		T old;
		memcpy(&old, &mem_b[addr & RAM_MASK], sizeof(T));
		if (old != data)
		{
			JournalEnt& j = journal[jHead++ & (JOURNAL_SIZE - 1)];
			j.addr = addr & RAM_MASK;
			j.size = sizeof(T);
			j.old = (u64)old;
		}
		return;
	}
	if ((addr & 0xFC000000) == 0xE0000000)
		return;		// store queue buffer: only matters when flushed (pref)
	hardDirty++;
	if (sizeof(T) == 4)
	{
		if ((addr & 0x1FFFFFFF) == 0x1F00001C)	// CCN_CCR
		{
			const u32 v = (u32)data;
			if (v & (1 << 11))
				for (auto& l : icLines) l.valid = false;
			if (v & (1 << 3))
				for (auto& l : ocLines) l.valid = false;
		}
		else if (addr >= 0xF0000000 && addr < 0xF8000000)
			cacheArrayWrite(addr, (u32)data);
	}
}

static inline void instrFetch(u32 addr)
{
	cur[F_ic_fetch]++;
	const u32 top = addr >> 29;
	if (top < 4)
		cur[F_p0_ifetch_n]++;
	const u32 phys = addr & 0x1FFFFFFF;
	const Region r = classify(phys);
	if (top == 5 || top == 7 || !CCN_CCR.ICE || (r != R_RAM && r != R_BIOS))
	{
		cur[F_ifetch_unc_B] += 2;
		return;
	}
	Line& l = icLines[icIndex(addr)];
	const u32 tag = phys >> 5;
	if (!l.valid || l.tag != tag)
	{
		cur[F_ic_miss]++;
		missCount++;
		l.tag = tag;
		l.valid = true;
		if (r == R_RAM)
			cur[F_ic_fill_B] += 32;
		else
			cur[F_bios_rd_B] += 32;
	}
}

static ReadMem8Func o_r8;
static ReadMem16Func o_r16, o_ir16;
static ReadMem32Func o_r32;
static ReadMem64Func o_r64;
static WriteMem8Func o_w8;
static WriteMem16Func o_w16;
static WriteMem32Func o_w32;
static WriteMem64Func o_w64;

template<typename T>
static inline T traceRead(u32 a, T v)
{
	shTraceMem('R', a, sizeof(T), (u64)v);
	if (tracing)
		fprintf(traceF, "     R%zu [%08X] -> %llX\n", sizeof(T), a, (unsigned long long)v);
	return v;
}
template<typename T>
static inline void traceWrite(u32 a, T v)
{
	shTraceMem('W', a, sizeof(T), (u64)v);
	if (tracing)
	{
		if ((a >> 29) != 7 && ((a >> 26) & 7) == 3)
		{
			T old;
			memcpy(&old, &mem_b[a & RAM_MASK], sizeof(T));
			fprintf(traceF, "     W%zu [%08X] %llX -> %llX\n", sizeof(T), a, (unsigned long long)old, (unsigned long long)v);
		}
		else
			fprintf(traceF, "     W%zu [%08X] <- %llX\n", sizeof(T), a, (unsigned long long)v);
	}
}
static u8 DYNACALL w_r8(u32 a) { dataAccess(a, 1, false); return traceRead(a, o_r8(a)); }
static u16 DYNACALL w_r16(u32 a) { dataAccess(a, 2, false); return traceRead(a, o_r16(a)); }
static u16 DYNACALL w_ir16(u32 a) { instrFetch(a); return o_ir16(a); }
static u32 DYNACALL w_r32(u32 a) { dataAccess(a, 4, false); return traceRead(a, o_r32(a)); }
static u64 DYNACALL w_r64(u32 a) { dataAccess(a, 8, false); return traceRead(a, o_r64(a)); }
static void DYNACALL w_w8(u32 a, u8 d) { traceWrite(a, d); dataWrite<u8>(a, d); o_w8(a, d); }
static void DYNACALL w_w16(u32 a, u16 d) { traceWrite(a, d); dataWrite<u16>(a, d); o_w16(a, d); }
static void DYNACALL w_w32(u32 a, u32 d) { traceWrite(a, d); dataWrite<u32>(a, d); o_w32(a, d); }
static void DYNACALL w_w64(u32 a, u64 d) { traceWrite(a, d); dataWrite<u64>(a, d); o_w64(a, d); }

void wrapMemHandlers()
{
	if (!enabled || ReadMem8 == &w_r8)
		return;
	o_r8 = ReadMem8; ReadMem8 = &w_r8;
	o_r16 = ReadMem16; ReadMem16 = &w_r16;
	o_ir16 = IReadMem16; IReadMem16 = &w_ir16;
	o_r32 = ReadMem32; ReadMem32 = &w_r32;
	o_r64 = ReadMem64; ReadMem64 = &w_r64;
	o_w8 = WriteMem8; WriteMem8 = &w_w8;
	o_w16 = WriteMem16; WriteMem16 = &w_w16;
	o_w32 = WriteMem32; WriteMem32 = &w_w32;
	o_w64 = WriteMem64; WriteMem64 = &w_w64;
}

// ---------------------------------------------------------------------------
// DMA / cartridge hooks
// ---------------------------------------------------------------------------
void onCartDma(u32 bytes) { if (enabled) cur[F_cart_dma_B] += bytes; }
void onCartPio(u32 bytes) { if (enabled) cur[F_cart_pio_B] += bytes; }
void onG2Dma(u32 len) { if (enabled) cur[F_g2_dma_B] += len; }
void onEvent(u32 code)
{
	if (!enabled)
		return;
	eventSeen[code]++;
	if (shTraceF != nullptr && code < 0x20000)
	{
		fputc('I', shTraceF);
		fwrite(&code, 4, 1, shTraceF);
	}
}

// ---------------------------------------------------------------------------
// The AICA's ARM7: instruction classes, FIQ share, hot addresses and backward jumps (loops)
// ---------------------------------------------------------------------------
static const char *armClassName[] = { "dp_imm", "dp_reg", "dp_regshift", "mul", "mull", "swp", "psr", "bx",
	"ldrh_ldrsb", "ldr_str", "ldm_stm", "b_bl", "coproc", "swi", "undefined", "cond_never" };
enum { AC_DPI, AC_DPR, AC_DPRS, AC_MUL, AC_MULL, AC_SWP, AC_PSR, AC_BX, AC_LDRH, AC_LDST, AC_LDM, AC_B, AC_COP, AC_SWI,
	AC_UND, AC_NV, AC_N };
static u64 armClass[AC_N], armDp[16], armLdst[4];	// armLdst: ldr, str, ldrb, strb
static u64 armOps, armFiqOps;
static std::vector<u32> armPcHits, armPcOp;		// per word of the ARM's 8 MB
static u32 armLastPc = ~0u;
static std::map<u64, u64> armLoops;				// (head << 32 | tail) -> times the tail jumped back to the head

static int armClassOf(u32 op)
{
	if ((op >> 28) == 0xF)
		return AC_NV;
	switch ((op >> 25) & 7)
	{
	case 0:
		if ((op & 0x0ffffff0) == 0x012fff10) return AC_BX;
		if ((op & 0x90) == 0x90)
		{
			if ((op & 0x60) != 0) return AC_LDRH;
			if (((op >> 23) & 3) == 0) return AC_MUL;
			if (((op >> 23) & 3) == 1) return AC_MULL;
			return AC_SWP;
		}
		if (((op >> 23) & 3) == 2 && !((op >> 20) & 1)) return AC_PSR;
		return (op & 0x10) ? AC_DPRS : AC_DPR;
	case 1:
		if (((op >> 23) & 3) == 2 && !((op >> 20) & 1)) return AC_PSR;
		return AC_DPI;
	case 2: return AC_LDST;
	case 3: return (op & 0x10) ? AC_UND : AC_LDST;
	case 4: return AC_LDM;
	case 5: return AC_B;
	case 6: return AC_COP;
	default: return ((op >> 24) & 1) ? AC_SWI : AC_COP;
	}
}

// ARM trace (AWPROF_ARM_TRACE=<instruction>,<count>), little endian:
//   "AWA1", u32 sound RAM bytes, the sound RAM, u32 count of registers (50), Flycast's arm_Reg[] as it stands before
//   the first traced instruction (the banked registers of the modes not current; the current mode's are r0..r14);
//   then records: 'S' u32 pc, opcode, CPSR (flags merged), r0..r14 (the state before that instruction);
//                 'R' / 'W' u32 address, size (1, 2, 4), value (a load the instruction made, a store).
} // namespace awprof
namespace aica::arm { extern bool armIrqEnable, armFiqEnable; }
namespace awprof {
bool armTracing;
static FILE *armTraceFile;
static u64 armTraceAt = ~0ull, armTraceLeft;

static void armTraceStep(u32 pc, u32 op)
{
	using namespace aica::arm;
	if (armTraceFile == nullptr)
	{
		armTraceFile = fopen((outPrefix + ".armtrace.bin").c_str(), "wb");
		if (armTraceFile == nullptr)
		{
			armTraceAt = ~0ull;
			return;
		}
		const u32 head[2] = { 0x31415741, (u32)ARAM_SIZE };
		fwrite(head, 4, 2, armTraceFile);
		fwrite(&aica::aica_ram[0], 1, ARAM_SIZE, armTraceFile);
		const u32 n = RN_ARM_REG_COUNT;
		fwrite(&n, 4, 1, armTraceFile);
		for (u32 i = 0; i < n; i++)
			fwrite(&arm_Reg[i].I, 4, 1, armTraceFile);
		armTracing = true;
	}
	u32 rec[18];
	rec[0] = pc;
	rec[1] = op;
	// Flycast keeps I and F in two flags and the mode in armMode; its CPSR word is refreshed only on mode switches
	rec[2] = (arm_Reg[RN_PSR_FLAGS].I & 0xf0000000) | (armIrqEnable ? 0 : 0x80) | (armFiqEnable ? 0 : 0x40)
			| (armMode & 0x1f);
	for (int i = 0; i < 15; i++)
		rec[3 + i] = arm_Reg[i].I;
	fputc('S', armTraceFile);
	fwrite(rec, 4, 18, armTraceFile);
	if (--armTraceLeft == 0)
	{
		fclose(armTraceFile);
		armTraceFile = nullptr;
		armTracing = false;
		armTraceAt = ~0ull;
		fprintf(stderr, "awprof: ARM trace written\n");
	}
}

void onArmMem(u32 addr, u32 size, u32 value, bool write)
{
	if (armTraceFile == nullptr)
		return;
	const u32 rec[3] = { addr, size, value };
	fputc(write ? 'W' : 'R', armTraceFile);
	fwrite(rec, 4, 3, armTraceFile);
}

void onArmOp(u32 pc, u32 op, int mode)
{
	if (armPcHits.empty())
	{
		armPcHits.assign(1 << 21, 0);
		armPcOp.assign(1 << 21, 0);
		if (const char *t = getenv("AWPROF_ARM_TRACE"))
		{
			unsigned long long at = 0, n = 0;
			if (sscanf(t, "%llu,%llu", &at, &n) == 2 && n != 0)
			{
				armTraceAt = at;
				armTraceLeft = n;
			}
		}
	}
	if (armOps >= armTraceAt)
		armTraceStep(pc, op);
	armOps++;
	if (mode == 0x11)
		armFiqOps++;
	const u32 w = (pc >> 2) & ((1 << 21) - 1);
	armPcHits[w]++;
	armPcOp[w] = op;
	const int c = armClassOf(op);
	armClass[c]++;
	if (c == AC_DPI || c == AC_DPR || c == AC_DPRS)
		armDp[(op >> 21) & 15]++;
	else if (c == AC_LDST)
		armLdst[(((op >> 22) & 1) << 1) | !((op >> 20) & 1)]++;
	if (pc <= armLastPc && armLastPc != ~0u && armLastPc - pc < 0x1000)
		armLoops[(u64)pc << 32 | armLastPc]++;
	armLastPc = pc;
}

static void writeArm(FILE *f)
{
	fprintf(f, "\"arm\":{\"ops\":%llu,\"fiq_ops\":%llu,\"classes\":{", (unsigned long long)armOps,
			(unsigned long long)armFiqOps);
	for (int c = 0; c < AC_N; c++)
		fprintf(f, "%s\"%s\":%llu", c ? "," : "", armClassName[c], (unsigned long long)armClass[c]);
	static const char *dpName[16] = { "and", "eor", "sub", "rsb", "add", "adc", "sbc", "rsc", "tst", "teq", "cmp", "cmn",
		"orr", "mov", "bic", "mvn" };
	fprintf(f, "},\"dp\":{");
	for (int i = 0; i < 16; i++)
		fprintf(f, "%s\"%s\":%llu", i ? "," : "", dpName[i], (unsigned long long)armDp[i]);
	fprintf(f, "},\"ldst\":{\"ldr\":%llu,\"str\":%llu,\"ldrb\":%llu,\"strb\":%llu},", (unsigned long long)armLdst[0],
			(unsigned long long)armLdst[1], (unsigned long long)armLdst[2], (unsigned long long)armLdst[3]);
	// the 30 loops with the most instructions executed in their address range, with their instructions
	struct Loop { u32 head, tail; u64 back, instr; };
	std::vector<Loop> loops;
	for (const auto& kv : armLoops)
	{
		Loop l{ (u32)(kv.first >> 32), (u32)kv.first, kv.second, 0 };
		for (u32 a = l.head; a <= l.tail; a += 4)
			l.instr += armPcHits[(a >> 2) & ((1 << 21) - 1)];
		loops.push_back(l);
	}
	std::sort(loops.begin(), loops.end(), [](const Loop& a, const Loop& b) { return a.instr > b.instr; });
	if (loops.size() > 30)
		loops.resize(30);
	fprintf(f, "\"loops\":[");
	bool first = true;
	for (const Loop& l : loops)
	{
		fprintf(f, "%s\n{\"head\":\"%06X\",\"tail\":\"%06X\",\"back\":%llu,\"instr\":%llu,\"ops\":[", first ? "" : ",",
				l.head, l.tail, (unsigned long long)l.back, (unsigned long long)l.instr);
		if (l.tail - l.head <= 64 * 4)
			for (u32 a = l.head; a <= l.tail; a += 4)
				fprintf(f, "%s\"%08X\"", a == l.head ? "" : ",", armPcOp[(a >> 2) & ((1 << 21) - 1)]);
		fprintf(f, "]}");
		first = false;
	}
	// the 48 most executed addresses, with their instructions
	std::vector<u32> hot;
	for (u32 w = 0; w < armPcHits.size(); w++)
		if (armPcHits[w] != 0)
			hot.push_back(w);
	std::sort(hot.begin(), hot.end(), [](u32 a, u32 b) { return armPcHits[a] > armPcHits[b]; });
	if (hot.size() > 48)
		hot.resize(48);
	std::sort(hot.begin(), hot.end());
	fprintf(f, "],\"hot\":[");
	first = true;
	for (u32 w : hot)
	{
		fprintf(f, "%s[\"%06X\",\"%08X\",%u]", first ? "" : ",", w << 2, armPcOp[w], armPcHits[w]);
		first = false;
	}
	fprintf(f, "]},\n");
}

// Fields ending in _max and the au_dsp_* fields are the largest value seen in the vblank; the rest are sums over its samples.
// AICA trace (AWPROF_AICA_TRACE=<sample>,<count>), little endian: "AWV1", u32 first sample, u32 sound RAM bytes, u32
// flags (bit 0: Flycast's DSP enabled), the sound RAM, u32 register bytes (0x8000), the AICA's registers, as they
// stand before the first traced sample; then
// records of a type byte, a u32 count n and n u32 values:
//   'K' a sample begins: its number
//   'G' a register write (by either CPU or the AICA's DMA): address, size (1, 2, 4), value
//   'W' a write into sound RAM (the SH-4's need the SH-4 interpreter; the ARM's; G2 DMA blocks): offset, size, value
//   'V' the voices' output for the sample: direct mix left, right, then the DSP's 16 inputs (MIXS)
bool aicaTracing;
static FILE *aicaTraceFile;
static u64 aicaSampleNo, aicaTraceAt = ~0ull, aicaTraceLeft;

void onAicaRecord(char type, const u32 *v, u32 n)
{
	if (aicaTraceFile == nullptr)
		return;
	fputc(type, aicaTraceFile);
	fwrite(&n, 4, 1, aicaTraceFile);
	fwrite(v, 4, n, aicaTraceFile);
}

void onAicaRegWrite(u32 addr, u32 size, u32 value)
{
	const u32 v[3] = { addr, size, value };
	onAicaRecord('G', v, 3);
}

//   'W' a write into sound RAM (by the SH-4, the ARM or DMA): offset, size, value
void onAicaRam(u32 offset, u32 size, u32 value)
{
	const u32 v[3] = { offset & (ARAM_SIZE - 1), size, value };
	onAicaRecord('W', v, 3);
}

void onAicaBlock(u32 dst, u32 size)
{
	const u32 phys = dst & 0x1FFFFFFF;
	if (phys < 0x00800000 || phys >= 0x01000000)
		return;
	for (u32 i = 0; i + 4 <= size; i += 4)
	{
		const u32 o = (phys - 0x00800000 + i) & (ARAM_SIZE - 1);
		u32 w;
		memcpy(&w, &aica::aica_ram[o], 4);
		onAicaRam(o, 4, w);
	}
}

static void aicaTraceSample()
{
	if (aicaTraceAt == ~0ull)
	{
		aicaTraceAt = ~1ull;
		if (const char *t = getenv("AWPROF_AICA_TRACE"))
		{
			unsigned long long at = 0, n = 0;
			if (sscanf(t, "%llu,%llu", &at, &n) == 2 && n != 0) { aicaTraceAt = at; aicaTraceLeft = n; }
		}
	}
	if (aicaTraceFile == nullptr && aicaSampleNo == aicaTraceAt)
	{
		aicaTraceFile = fopen((outPrefix + ".aicatrace.bin").c_str(), "wb");
		if (aicaTraceFile != nullptr)
		{
			const u32 head[4] = { 0x31565741, (u32)aicaSampleNo, (u32)ARAM_SIZE, config::DSPEnabled ? 1u : 0u };
			fwrite(head, 4, 4, aicaTraceFile);
			fwrite(&aica::aica_ram[0], 1, ARAM_SIZE, aicaTraceFile);
			const u32 nreg = 0x8000;
			fwrite(&nreg, 4, 1, aicaTraceFile);
			fwrite(aica::aica_reg, 1, nreg, aicaTraceFile);
			aicaTracing = true;
		}
	}
	if (aicaTraceFile != nullptr)
	{
		if (aicaTraceLeft-- == 0)
		{
			fclose(aicaTraceFile);
			aicaTraceFile = nullptr;
			aicaTracing = false;
			fprintf(stderr, "awprof: AICA trace written\n");
		}
		else
		{
			const u32 k = (u32)aicaSampleNo;
			onAicaRecord('K', &k, 1);
		}
	}
	aicaSampleNo++;
}

void onAicaSample(const AicaSample& s)
{
	aicaTraceSample();
	if (!enabled)
		return;
	cur[F_au_n]++;
	cur[F_au_arm] += s.armOn;
	cur[F_au_ch] += s.active;
	cur[F_au_ch_max] = std::max<u64>(cur[F_au_ch_max], s.active);
	cur[F_au_pcm16] += s.fmt[0];
	cur[F_au_pcm8] += s.fmt[1];
	cur[F_au_adpcm] += s.fmt[2];
	cur[F_au_adpcm_st] += s.fmt[3];
	cur[F_au_lpf] += s.lpf;
	cur[F_au_plfo] += s.plfo;
	cur[F_au_alfo] += s.alfo;
	cur[F_au_dsp_send] += s.dspSend;
	cur[F_au_rate_max] = std::max<u64>(cur[F_au_rate_max], s.rateMax);
	cur[F_au_adpcm_rate] += s.adpcmRate;
	cur[F_au_adpcm_rate_max] = std::max<u64>(cur[F_au_adpcm_rate_max], s.adpcmRate);
	cur[F_au_wave_rate] += s.waveRate;
	cur[F_au_wave_rate_max] = std::max<u64>(cur[F_au_wave_rate_max], s.waveRate);
	cur[F_au_dsp_steps] = std::max<u64>(cur[F_au_dsp_steps], s.dspSteps);
	cur[F_au_dsp_last] = std::max<u64>(cur[F_au_dsp_last], s.dspLast);
	cur[F_au_dsp_mrd] = std::max<u64>(cur[F_au_dsp_mrd], s.dspMrd);
	cur[F_au_dsp_mwt] = std::max<u64>(cur[F_au_dsp_mwt], s.dspMwt);
}
void onCh2Dma(u32 src, u32 dst, u32 len)
{
	if (!enabled)
		return;
	if (dst & 0x01000000)
		cur[F_ch2_tex_B] += len;
	else
		cur[F_ch2_ta_B] += len;
	if (shTraceF != nullptr && ((src >> 26) & 7) == 3)
	{
		// the SH-4 trace: what the DMA read out of RAM (a core with caches must have written it back by now)
		const u32 rec[2] = { src, len };
		fputc('E', shTraceF);
		fwrite(rec, 4, 2, shTraceF);
		for (u32 i = 0; i < len; i++)
			fputc(mem_b[(src + i) & RAM_MASK], shTraceF);
	}
}

// ---------------------------------------------------------------------------
// PowerVR2 statistics
// ---------------------------------------------------------------------------
static std::map<std::string, std::map<u64, u64>> hist;
static std::unordered_set<u64> frameTex;
static std::unordered_map<u64, u32> allTex;

// Optional flat-shaded snapshots of the polygon lists (AWPROF_SNAP_EVERY=<frames>), untextured:
// textured polygons get a colour derived from their texture address.
static u64 snapEvery;
static u64 nextSnapFrame;
static bool snapThis;
struct STri { float x[3], y[3]; u8 r, g, b, list; };
static std::vector<STri> snapTris;

static void writeSnapshot(int W, int H)
{
	std::vector<u8> img((size_t)W * H * 3, 0);
	for (int list = 0; list < 3; list++)
		for (const STri& t : snapTris)
		{
			if (t.list != list)
				continue;
			const float minx = std::max(0.f, std::floor(std::min({ t.x[0], t.x[1], t.x[2] })));
			const float maxx = std::min((float)W - 1, std::ceil(std::max({ t.x[0], t.x[1], t.x[2] })));
			const float miny = std::max(0.f, std::floor(std::min({ t.y[0], t.y[1], t.y[2] })));
			const float maxy = std::min((float)H - 1, std::ceil(std::max({ t.y[0], t.y[1], t.y[2] })));
			if (minx > maxx || miny > maxy)
				continue;
			const float area = (t.x[1] - t.x[0]) * (t.y[2] - t.y[0]) - (t.x[2] - t.x[0]) * (t.y[1] - t.y[0]);
			if (area == 0)
				continue;
			for (int y = (int)miny; y <= (int)maxy; y++)
				for (int x = (int)minx; x <= (int)maxx; x++)
				{
					const float px = x + 0.5f, py = y + 0.5f;
					float w0 = (t.x[1] - px) * (t.y[2] - py) - (t.x[2] - px) * (t.y[1] - py);
					float w1 = (t.x[2] - px) * (t.y[0] - py) - (t.x[0] - px) * (t.y[2] - py);
					float w2 = (t.x[0] - px) * (t.y[1] - py) - (t.x[1] - px) * (t.y[0] - py);
					if (area < 0) { w0 = -w0; w1 = -w1; w2 = -w2; }
					if (w0 < 0 || w1 < 0 || w2 < 0)
						continue;
					u8 *p = &img[((size_t)y * W + x) * 3];
					if (list == 2) {
						p[0] = (p[0] + t.r) / 2; p[1] = (p[1] + t.g) / 2; p[2] = (p[2] + t.b) / 2;
					} else {
						p[0] = t.r; p[1] = t.g; p[2] = t.b;
					}
				}
		}
	char name[64];
	snprintf(name, sizeof(name), ".snap%06llu.png", (unsigned long long)frameNo);
	stbi_write_png((outPrefix + name).c_str(), W, H, 3, img.data(), W * 3);
}

static inline void addHist(const char *name, u64 key, u64 weight)
{
	hist[name][key] += weight;
}

static inline bool finiteVtx(const Vertex& v)
{
	return std::isfinite(v.x) && std::isfinite(v.y);
}

// Area of a triangle clipped to [0,W]x[0,H] (Sutherland-Hodgman)
static double clippedArea(const Vertex& a, const Vertex& b, const Vertex& c, float W, float H)
{
	struct P { double x, y; };
	P in[9] = { { a.x, a.y }, { b.x, b.y }, { c.x, c.y } };
	int n = 3;
	bool inside = true;
	for (int i = 0; i < 3; i++)
		if (in[i].x < 0 || in[i].x > W || in[i].y < 0 || in[i].y > H)
			inside = false;
	if (!inside)
	{
		for (int edge = 0; edge < 4 && n > 0; edge++)
		{
			P out[9];
			int m = 0;
			auto dist = [&](const P& p) -> double {
				switch (edge) {
				case 0: return p.x;
				case 1: return W - p.x;
				case 2: return p.y;
				default: return H - p.y;
				}
			};
			for (int i = 0; i < n; i++)
			{
				const P& s = in[i];
				const P& e = in[(i + 1) % n];
				const double ds = dist(s), de = dist(e);
				if (ds >= 0)
					out[m++] = s;
				if ((ds >= 0) != (de >= 0))
				{
					const double t = ds / (ds - de);
					out[m++] = { s.x + (e.x - s.x) * t, s.y + (e.y - s.y) * t };
				}
				if (m >= 8)
					break;
			}
			n = m;
			memcpy(in, out, sizeof(P) * m);
		}
	}
	double area = 0;
	for (int i = 0; i < n; i++)
	{
		const P& p = in[i];
		const P& q = in[(i + 1) % n];
		area += p.x * q.y - q.x * p.y;
	}
	return std::fabs(area) * 0.5;
}

static u32 textureBytes(TCW tcw, TSP tsp, bool& isPal)
{
	const u32 fmt = tcw.PixelFmt;
	isPal = fmt == 5 || fmt == 6;
	const bool stride = !isPal && tcw.ScanOrder && tcw.StrideSel;
	u32 w = 8 << tsp.TexU;
	const u32 h = 8 << tsp.TexV;
	if (stride)
		w = (TEXT_CONTROL & 31) * 32;
	u64 texels = (u64)w * h;
	if (tcw.MipMapped && !stride)
	{
		u64 t = 0;
		for (u32 s = std::max(w, h); s >= 1; s >>= 1)
			t += (u64)s * s;
		texels = t;
	}
	const u32 bpp = fmt == 5 ? 4 : fmt == 6 ? 8 : 16;
	if (tcw.VQ_Comp)
		return 2048 + (u32)(texels / 4);
	return (u32)(texels * bpp / 8);
}

static void polyStats(const char *list, int listId, const PolyParam& pp, const rend_context& rc, u64 trisOut[1], double& areaOut)
{
	const u32 tris = pp.count >= 3 ? pp.count - 2 : 0;
	trisOut[0] += tris;
	const float W = (float)rc.globClip.x, H = (float)rc.globClip.y;
	double area = 0;
	for (u32 i = 0; i + 2 < pp.count; i++)
	{
		const Vertex& a = rc.verts[pp.first + i];
		const Vertex& b = rc.verts[pp.first + i + 1];
		const Vertex& c = rc.verts[pp.first + i + 2];
		if (finiteVtx(a) && finiteVtx(b) && finiteVtx(c))
		{
			area += clippedArea(a, b, c, W, H);
			if (snapThis)
			{
				STri t{ { a.x, b.x, c.x }, { a.y, b.y, c.y }, a.col[0], a.col[1], a.col[2], (u8)listId };
				if (pp.pcw.Texture)
				{
					const u32 hsh = (pp.tcw.TexAddr * 2654435761u) >> 8;
					const u32 lum = (a.col[0] + a.col[1] + a.col[2]) / 3 + 64;
					t.r = (u8)std::min<u32>(255, ((hsh & 0x7f) + 96) * lum / 255);
					t.g = (u8)std::min<u32>(255, (((hsh >> 7) & 0x7f) + 96) * lum / 255);
					t.b = (u8)std::min<u32>(255, (((hsh >> 14) & 0x7f) + 96) * lum / 255);
				}
				snapTris.push_back(t);
			}
		}
	}
	areaOut += area;
	cur[F_verts] += pp.count;
	if (pp.pcw.Volume) cur[F_twovol_strips]++;
	if (pp.pcw.Shadow) cur[F_shadow_strips]++;

	const u64 w = tris;
	std::string l(list);
	addHist((l + ".depth").c_str(), pp.isp.DepthMode, w);
	addHist("cull", pp.isp.CullMode, w);
	addHist((l + ".zwritedis").c_str(), pp.isp.ZWriteDis, w);
	addHist("gouraud", pp.pcw.Gouraud, w);
	addHist("offset", pp.pcw.Offset, w);
	addHist("coltype", pp.pcw.Col_Type, w);
	addHist("twovol", pp.pcw.Volume, w);
	addHist("shadow", pp.pcw.Shadow, w);
	addHist("tileclip", pp.tileclip >> 28, w);
	addHist("fog", pp.tsp.FogCtrl, w);
	addHist("colclamp", pp.tsp.ColorClamp, w);
	addHist((l + ".usealpha").c_str(), pp.tsp.UseAlpha, w);
	addHist((l + ".blend").c_str(), pp.tsp.SrcInstr * 10 + pp.tsp.DstInstr + (pp.tsp.SrcSelect ? 100 : 0) + (pp.tsp.DstSelect ? 200 : 0), w);
	addHist("textured", pp.pcw.Texture, w);

	// Shape of the strip, for a renderer that only fast-paths sprites. Classes:
	//  0 screen-aligned rectangle at one depth, one colour, texture axes along the screen axes
	//  1 the same with colours that differ between its corners
	//  2 screen-aligned rectangle at one depth with a rotated or sheared texture
	//  3 one depth, any other outline (rotated quads, lone triangles, longer strips)
	//  4 depth differs between the vertices
	{
		const Vertex& v0 = rc.verts[pp.first];
		bool finite = true, zConst = true, flat = true;
		for (u32 i = 0; i < pp.count; i++)
		{
			const Vertex& v = rc.verts[pp.first + i];
			if (!finiteVtx(v))
				finite = false;
			if (memcmp(&v.z, &v0.z, sizeof(float)) != 0)
				zConst = false;
			if (memcmp(v.col, v0.col, 4) != 0 || (pp.pcw.Offset && memcmp(v.spc, v0.spc, 4) != 0))
				flat = false;
		}
		bool rect = false, uvAxis = true;
		double texPerPix = 0;
		if (pp.count == 4 && finite)
		{
			const Vertex *q = &rc.verts[pp.first];
			auto same = [](float a, float b, float eps) { return fabsf(a - b) <= eps; };
			float xl = q[0].x, xh = q[0].x, yl = q[0].y, yh = q[0].y;
			for (int i = 1; i < 4; i++)
			{
				xl = std::min(xl, q[i].x); xh = std::max(xh, q[i].x);
				yl = std::min(yl, q[i].y); yh = std::max(yh, q[i].y);
			}
			int corners = 0;
			rect = xh - xl > 0.01f && yh - yl > 0.01f;
			for (int i = 0; i < 4 && rect; i++)
			{
				const bool onX = same(q[i].x, xl, 0.01f) || same(q[i].x, xh, 0.01f);
				const bool onY = same(q[i].y, yl, 0.01f) || same(q[i].y, yh, 0.01f);
				if (!onX || !onY)
					rect = false;
				else
					corners |= 1 << ((same(q[i].x, xh, 0.01f) ? 1 : 0) | (same(q[i].y, yh, 0.01f) ? 2 : 0));
			}
			rect = rect && corners == 15;
			if (rect && pp.pcw.Texture)
			{
				bool straight = true, turned = true;	// u follows x and v follows y, or the other way round
				for (int i = 0; i < 4; i++)
					for (int j = i + 1; j < 4; j++)
					{
						const bool sx = same(q[i].x, q[j].x, 0.01f), sy = same(q[i].y, q[j].y, 0.01f);
						const bool su = same(q[i].u, q[j].u, 1e-5f), sv = same(q[i].v, q[j].v, 1e-5f);
						if ((sx && !su) || (sy && !sv)) straight = false;
						if ((sx && !sv) || (sy && !su)) turned = false;
					}
				uvAxis = straight || turned;
				if (straight)
				{
					float ul = q[0].u, uh = q[0].u;
					for (int i = 1; i < 4; i++) { ul = std::min(ul, q[i].u); uh = std::max(uh, q[i].u); }
					texPerPix = (double)(uh - ul) * (8 << pp.tsp.TexU) / (xh - xl);
				}
			}
		}
		const int cls = !zConst ? 4 : !rect ? 3 : !uvAxis ? 2 : flat ? 0 : 1;
		addHist((l + ".shape").c_str(), cls, w);
		addHist((l + ".shapearea").c_str(), cls, (u64)area);
		addHist((l + ".striplen").c_str(), std::min<u32>(pp.count, 9), 1);
		if (cls <= 1 && pp.pcw.Texture && texPerPix > 0)
			addHist((l + ".texperpix8").c_str(), (u64)std::min(64.0, texPerPix * 8 + 0.5), (u64)area);
	}

	if (pp.pcw.Texture)
	{
		cur[F_tex_area] += (u64)area;
		bool isPal;
		const u32 bytes = textureBytes(pp.tcw, pp.tsp, isPal);
		const u32 fmt = pp.tcw.PixelFmt;
		const bool twiddled = isPal ? true : !pp.tcw.ScanOrder;
		const bool stride = !isPal && pp.tcw.ScanOrder && pp.tcw.StrideSel;
		addHist("texfmt", fmt | (pp.tcw.VQ_Comp << 3) | (pp.tcw.MipMapped << 4) | (twiddled << 5) | (stride << 6), w);
		addHist("filter", pp.tsp.FilterMode | (pp.tsp.SupSample << 2), w);
		addHist("shadinstr", pp.tsp.ShadInstr, w);
		addHist("uv16", pp.pcw.UV_16bit, w);
		addHist("ignoretexa", pp.tsp.IgnoreTexA, w);
		addHist("clampuv", pp.tsp.ClampU | (pp.tsp.ClampV << 1), w);
		addHist("flipuv", pp.tsp.FlipU | (pp.tsp.FlipV << 1), w);
		addHist("texsize", (u64)(8 << pp.tsp.TexU) * 10000 + (8 << pp.tsp.TexV), w);
		if (pp.tcw.MipMapped)
			addHist("mipmapd", pp.tsp.MipMapD, w);
		u32 tcwKey = pp.tcw.full;
		if (isPal)
			tcwKey &= ~(0x3Fu << 21);
		const u64 key = ((u64)tcwKey << 32) | (pp.tsp.full & 0x3F);
		if (frameTex.insert(key).second)
		{
			cur[F_tex_unique]++;
			cur[F_tex_B] += bytes;
		}
		allTex[key] = bytes;
	}
}


// ---------------------------------------------------------------------------
// Tile model (AWPROF_TILE_EVERY=<n>: model every n-th non-RTT render)
//
// Rasterizes the polygon lists the way the CLX2 walks them: 32x32 tiles, per tile an ISP
// pass over the opaque list, then the translucent list. Counts, per render:
//  - ISP work: polygon-tile instances and the tile rows they span (the ISP tests a 32-pixel
//    row per clock), and for auto-sorted translucency the number of peel passes a tile needs
//    (= the deepest stack of visible translucent fragments on one of its pixels);
//  - TSP work: pixels shaded (every screen pixel once for the opaque/background layer, plus
//    every visible translucent fragment);
//  - texture reads: the VRAM address of every texel the TSP would fetch (point: 1, bilinear:
//    4; VQ: index byte + 8-byte codebook entry, read from the real VRAM contents), run
//    through caches of 32-byte lines.
// Not modelled: modifier volumes, tile clipping, culling (27 of 28 games do not cull),
// punch-through's extra passes (no game uses the list), trilinear (counted as bilinear).
// ---------------------------------------------------------------------------
static u64 tileEvery;
static u64 tileRenderNo;
static bool tileThis;

struct TMTri {
	double x[3], y[3];
	double A[3], B[3], C[3];	// edge functions, positive inside
	double zp[3], up[3], vp[3];	// planes: z (=1/w), u*z, v*z as a*x + b*y + c
	const PolyParam *pp;
	int minx, maxx, miny, maxy;
};
static std::vector<TMTri> tmTris[2];			// 0 opaque, 1 translucent (+ punch-through)
static std::vector<std::vector<u32>> tmBins[2];

struct TMCache {
	std::vector<u32> tag;
	u32 sets, ways;
	u64 miss;
	void init(u32 lines, u32 w) { ways = w; sets = lines / w; tag.assign(lines, 0xffffffff); miss = 0; }
	inline void access(u32 line)
	{
		u32 *t = &tag[(line % sets) * ways];
		for (u32 i = 0; i < ways; i++)
			if (t[i] == line)
			{
				for (; i > 0; i--) t[i] = t[i - 1];	// move to front (LRU)
				t[0] = line;
				return;
			}
		miss++;
		for (u32 i = ways - 1; i > 0; i--) t[i] = t[i - 1];
		t[0] = line;
	}
};
static TMCache tmCache[5];
static const int tmCacheField[5] = { F_tm_miss_64, F_tm_miss_256, F_tm_miss_1024, F_tm_miss_4096, F_tm_miss_4096w4 };

static inline void tmRead(u32 addr, u32 bytes)
{
	cur[F_tm_tex_nc_B] += bytes;
	const u32 l0 = addr >> 5, l1 = (addr + bytes - 1) >> 5;
	for (u32 l = l0; l <= l1; l++)
		for (TMCache& c : tmCache)
			c.access(l);
}

static inline u32 tmTwiddle(u32 x, u32 y, u32 wl, u32 hl)
{
	// Morton order on the low min(wl,hl) bits (y in bit 0), the longer side's high bits above
	const u32 m = std::min(wl, hl);
	u32 r = 0;
	for (u32 i = 0; i < m; i++)
		r |= ((y >> i) & 1) << (2 * i) | ((x >> i) & 1) << (2 * i + 1);
	r |= ((wl > hl ? x : y) >> m) << (2 * m);
	return r;
}

static inline int tmWrap(int c, int size, bool clamp, bool flip)
{
	if (clamp)
		return c < 0 ? 0 : c >= size ? size - 1 : c;
	if (flip)
	{
		c &= 2 * size - 1;
		return c >= size ? 2 * size - 1 - c : c;
	}
	return c & (size - 1);
}

static void tmTexel(const PolyParam& pp, int tx, int ty, u32 wl, u32 hl)
{
	const TCW tcw = pp.tcw;
	const TSP tsp = pp.tsp;
	const u32 fmt = tcw.PixelFmt;
	const bool pal = fmt == 5 || fmt == 6;
	const u32 base = tcw.TexAddr << 3;
	const u32 x = tmWrap(tx, 1 << wl, tsp.ClampU, tsp.FlipU);
	const u32 y = tmWrap(ty, 1 << hl, tsp.ClampV, tsp.FlipV);
	cur[F_tm_texels]++;
	if (tcw.VQ_Comp)
	{
		u32 off = 2048;
		if (tcw.MipMapped && wl > 0)
			// index bytes of the smaller levels come first: 1x1 -> 0, 2x2 -> 1, 4x4 -> 2, 8x8 -> 6 ...
			off += 1 + ((1u << (2 * (wl - 1))) - 1) / 3;
		const u32 ia = base + off + tmTwiddle(x >> 1, y >> 1, wl ? wl - 1 : 0, hl ? hl - 1 : 0);
		tmRead(ia, 1);
		const u32 idx = vram[ia & VRAM_MASK];
		tmRead(base + idx * 8, 8);
		return;
	}
	const u32 bpp = fmt == 5 ? 4 : fmt == 6 ? 8 : 16;
	if (!pal && tcw.ScanOrder)
	{
		const u32 stride = tcw.StrideSel ? (TEXT_CONTROL & 31) * 32 : (1u << wl);
		tmRead(base + (y * stride + x) * 2, 2);
		return;
	}
	u32 off = 0;
	if (tcw.MipMapped)
		off = (3 + ((1u << (2 * wl)) - 1) / 3) * bpp / 8;	// texels of the smaller levels
	tmRead(base + off + tmTwiddle(x, y, wl, hl) * bpp / 8, bpp == 16 ? 2 : 1);
}

static inline void tmFetch(const TMTri& t, int px, int py)
{
	const PolyParam& pp = *t.pp;
	if (!pp.pcw.Texture)
		return;
	const double fx = px + 0.5, fy = py + 0.5;
	const double z = t.zp[0] * fx + t.zp[1] * fy + t.zp[2];
	if (!(std::fabs(z) > 1e-30))
		return;
	u32 wl = pp.tsp.TexU + 3, hl = pp.tsp.TexV + 3;
	double u = (t.up[0] * fx + t.up[1] * fy + t.up[2]) / z * (1 << wl);
	double v = (t.vp[0] * fx + t.vp[1] * fy + t.vp[2]) / z * (1 << hl);
	if (!std::isfinite(u) || !std::isfinite(v) || std::fabs(u) > 1e7 || std::fabs(v) > 1e7)
		return;
	const bool pal = pp.tcw.PixelFmt == 5 || pp.tcw.PixelFmt == 6;
	if (pp.tcw.MipMapped && (pal || !pp.tcw.ScanOrder))
	{
		u32 level = 0;
		const double zx = z + t.zp[0], zy = z + t.zp[1];
		if (std::fabs(zx) > 1e-30 && std::fabs(zy) > 1e-30)
		{
			const double ux = (t.up[0] * (fx + 1) + t.up[1] * fy + t.up[2]) / zx * (1 << wl) - u;
			const double vx = (t.vp[0] * (fx + 1) + t.vp[1] * fy + t.vp[2]) / zx * (1 << hl) - v;
			const double uy = (t.up[0] * fx + t.up[1] * (fy + 1) + t.up[2]) / zy * (1 << wl) - u;
			const double vy = (t.vp[0] * fx + t.vp[1] * (fy + 1) + t.vp[2]) / zy * (1 << hl) - v;
			const double rho = std::sqrt(std::max(ux * ux + vx * vx, uy * uy + vy * vy)) * pp.tsp.MipMapD / 4.0;
			if (std::isfinite(rho) && rho > 1)
				level = std::min<u32>(wl, (u32)std::floor(std::log2(rho)));
		}
		addHist("tm.miplevel", level, 1);
		wl -= level;
		hl = hl > level ? hl - level : 0;
		u /= (1 << level);
		v /= (1 << level);
	}
	if (pp.tsp.FilterMode == 0)
		tmTexel(pp, (int)std::floor(u), (int)std::floor(v), wl, hl);
	else
	{
		const int x0 = (int)std::floor(u - 0.5), y0 = (int)std::floor(v - 0.5);
		tmTexel(pp, x0, y0, wl, hl);
		tmTexel(pp, x0 + 1, y0, wl, hl);
		tmTexel(pp, x0, y0 + 1, wl, hl);
		tmTexel(pp, x0 + 1, y0 + 1, wl, hl);
	}
}

static void tmAddPoly(int list, const PolyParam& pp, const rend_context& rc, int W, int H)
{
	for (u32 i = 0; i + 2 < pp.count; i++)
	{
		const Vertex *vt[3] = { &rc.verts[pp.first + i], &rc.verts[pp.first + i + 1], &rc.verts[pp.first + i + 2] };
		TMTri t;
		bool ok = true;
		for (int k = 0; k < 3; k++)
		{
			t.x[k] = vt[k]->x; t.y[k] = vt[k]->y;
			if (!std::isfinite(vt[k]->x) || !std::isfinite(vt[k]->y) || !std::isfinite(vt[k]->z)
					|| std::fabs(vt[k]->x) > 1e6f || std::fabs(vt[k]->y) > 1e6f)
				ok = false;
		}
		if (!ok)
			continue;
		const double area = (t.x[1] - t.x[0]) * (t.y[2] - t.y[0]) - (t.x[2] - t.x[0]) * (t.y[1] - t.y[0]);
		if (area == 0)
			continue;
		const double sgn = area < 0 ? -1 : 1;
		for (int k = 0; k < 3; k++)
		{
			const int a = (k + 1) % 3, b = (k + 2) % 3;
			// w_k(p) = (x_a - px)(y_b - py) - (x_b - px)(y_a - py), linear in px, py
			t.A[k] = sgn * (t.y[a] - t.y[b]);
			t.B[k] = sgn * (t.x[b] - t.x[a]);
			t.C[k] = sgn * (t.x[a] * t.y[b] - t.x[b] * t.y[a]);
		}
		auto plane = [&](double f0, double f1, double f2, double *out) {
			const double a = ((f1 - f0) * (t.y[2] - t.y[0]) - (f2 - f0) * (t.y[1] - t.y[0])) / area;
			const double b = ((f2 - f0) * (t.x[1] - t.x[0]) - (f1 - f0) * (t.x[2] - t.x[0])) / area;
			out[0] = a; out[1] = b; out[2] = f0 - a * t.x[0] - b * t.y[0];
		};
		plane(vt[0]->z, vt[1]->z, vt[2]->z, t.zp);
		plane((double)vt[0]->u * vt[0]->z, (double)vt[1]->u * vt[1]->z, (double)vt[2]->u * vt[2]->z, t.up);
		plane((double)vt[0]->v * vt[0]->z, (double)vt[1]->v * vt[1]->z, (double)vt[2]->v * vt[2]->z, t.vp);
		t.pp = &pp;
		t.minx = (int)std::max(0.0, std::floor(std::min({ t.x[0], t.x[1], t.x[2] })));
		t.maxx = (int)std::min((double)W - 1, std::ceil(std::max({ t.x[0], t.x[1], t.x[2] })));
		t.miny = (int)std::max(0.0, std::floor(std::min({ t.y[0], t.y[1], t.y[2] })));
		t.maxy = (int)std::min((double)H - 1, std::ceil(std::max({ t.y[0], t.y[1], t.y[2] })));
		if (t.minx > t.maxx || t.miny > t.maxy)
			continue;
		const u32 id = (u32)tmTris[list].size();
		tmTris[list].push_back(t);
		const int tw = (W + 31) / 32;
		for (int ty = t.miny / 32; ty <= t.maxy / 32; ty++)
			for (int tx = t.minx / 32; tx <= t.maxx / 32; tx++)
				tmBins[list][ty * tw + tx].push_back(id);
	}
}

static inline bool tmInside(const TMTri& t, double fx, double fy)
{
	for (int k = 0; k < 3; k++)
	{
		const double w = t.A[k] * fx + t.B[k] * fy + t.C[k];
		// a pixel centre exactly on an edge belongs to one of the two triangles sharing it
		if (w < 0 || (w == 0 && !(t.A[k] > 0 || (t.A[k] == 0 && t.B[k] > 0))))
			return false;
	}
	return true;
}

static inline bool tmDepth(u32 mode, float z, float ref)
{
	switch (mode) {
	case 0: return false;
	case 1: return z < ref;
	case 2: return z == ref;
	case 3: return z <= ref;
	case 4: return z > ref;
	case 5: return z != ref;
	case 6: return z >= ref;
	default: return true;
	}
}

static void tmRun(bool autosort, int W, int H)
{
	const int tw = (W + 31) / 32, th = (H + 31) / 32;
	static float depth[1024];
	static u32 winner[1024];
	static u16 layers[1024];
	u64 passMax = 0;
	for (int tyi = 0; tyi < th; tyi++)
		for (int txi = 0; txi < tw; txi++)
		{
			const int x0 = txi * 32, y0 = tyi * 32;
			const int x1 = std::min(W, x0 + 32) - 1, y1 = std::min(H, y0 + 32) - 1;
			for (int i = 0; i < 1024; i++) { depth[i] = 0.f; winner[i] = 0xffffffff; layers[i] = 0; }
			cur[F_tm_pix] += (u64)(x1 - x0 + 1) * (y1 - y0 + 1);
			cur[F_tm_shade_op] += (u64)(x1 - x0 + 1) * (y1 - y0 + 1);

			// opaque ISP pass
			for (u32 id : tmBins[0][tyi * tw + txi])
			{
				const TMTri& t = tmTris[0][id];
				const int ax = std::max(x0, t.minx), bx = std::min(x1, t.maxx);
				const int ay = std::max(y0, t.miny), by = std::min(y1, t.maxy);
				if (ax > bx || ay > by)
					continue;
				cur[F_tm_op_inst]++;
				cur[F_tm_op_rows] += by - ay + 1;
				const u32 mode = t.pp->isp.DepthMode;
				for (int y = ay; y <= by; y++)
					for (int x = ax; x <= bx; x++)
					{
						const double fx = x + 0.5, fy = y + 0.5;
						if (!tmInside(t, fx, fy))
							continue;
						const float z = (float)(t.zp[0] * fx + t.zp[1] * fy + t.zp[2]);
						const int p = (y - y0) * 32 + (x - x0);
						if (!tmDepth(mode, z, depth[p]))
							continue;
						if (!t.pp->isp.ZWriteDis)
							depth[p] = z;
						winner[p] = id;
					}
			}
			// opaque TSP: one textured fetch per pixel that a polygon won
			for (int y = y0; y <= y1; y++)
				for (int x = x0; x <= x1; x++)
				{
					const u32 id = winner[(y - y0) * 32 + (x - x0)];
					if (id != 0xffffffff)
						tmFetch(tmTris[0][id], x, y);
				}

			// translucent list
			u64 inst = 0, rows = 0;
			u32 deepest = 0;
			for (u32 id : tmBins[1][tyi * tw + txi])
			{
				const TMTri& t = tmTris[1][id];
				const int ax = std::max(x0, t.minx), bx = std::min(x1, t.maxx);
				const int ay = std::max(y0, t.miny), by = std::min(y1, t.maxy);
				if (ax > bx || ay > by)
					continue;
				inst++;
				rows += by - ay + 1;
				const u32 mode = autosort ? 6 : t.pp->isp.DepthMode;
				for (int y = ay; y <= by; y++)
					for (int x = ax; x <= bx; x++)
					{
						const double fx = x + 0.5, fy = y + 0.5;
						if (!tmInside(t, fx, fy))
							continue;
						const float z = (float)(t.zp[0] * fx + t.zp[1] * fy + t.zp[2]);
						const int p = (y - y0) * 32 + (x - x0);
						if (!tmDepth(mode, z, depth[p]))
							continue;
						if (layers[p] < 0xffff)
							layers[p]++;
						deepest = std::max<u32>(deepest, layers[p]);
						cur[F_tm_shade_tr]++;
						tmFetch(t, x, y);
					}
			}
			const u32 passes = autosort ? deepest : (deepest ? 1 : 0);
			cur[F_tm_tr_inst] += inst;
			cur[F_tm_tr_rows] += rows;
			cur[F_tm_tr_inst_pass] += inst * passes;
			cur[F_tm_tr_rows_pass] += rows * passes;
			cur[F_tm_pass_sum] += passes;
			passMax = std::max<u64>(passMax, passes);
			addHist("tm.tile_passes", std::min<u32>(passes, 64), 1);
			u32 lh[65] = {};
			for (int y = y0; y <= y1; y++)
				for (int x = x0; x <= x1; x++)
					lh[std::min<u32>(layers[(y - y0) * 32 + (x - x0)], 64)]++;
			for (u32 i = 0; i < 65; i++)
				if (lh[i])
					addHist("tm.pixel_layers", i, lh[i]);
		}
	cur[F_tm_pass_max] = std::max(cur[F_tm_pass_max], passMax);
}

static void tileModelPass(const RenderPass& pass, const RenderPass& prev, const rend_context& rc)
{
	const int W = std::max(32, std::min(1024, rc.globClip.x)), H = std::max(32, std::min(1024, rc.globClip.y));
	const int tiles = ((W + 31) / 32) * ((H + 31) / 32);
	for (int l = 0; l < 2; l++)
	{
		tmTris[l].clear();
		tmBins[l].assign(tiles, std::vector<u32>());
	}
	for (u32 i = std::max<u32>(prev.op_count, 1); i < pass.op_count; i++)
		tmAddPoly(0, rc.global_param_op[i], rc, W, H);
	for (u32 i = prev.pt_count; i < pass.pt_count; i++)
		tmAddPoly(1, rc.global_param_pt[i], rc, W, H);
	for (u32 i = prev.tr_count; i < pass.tr_count; i++)
		tmAddPoly(1, rc.global_param_tr[i], rc, W, H);
	for (int i = 0; i < 5; i++)
		tmCache[i].miss = 0;
	tmRun(pass.autosort, W, H);
	for (int i = 0; i < 5; i++)
		cur[tmCacheField[i]] += tmCache[i].miss;
}

// ---------------------------------------------------------------------------
// Frame dumps (AWPROF_DUMP_AT=<vblank>,<vblank>,...): the first render at or after each listed
// vblank is written to <prefix>.dump<vblank>.bin, for renderer benches. Layout, little endian:
//   "AWD2", u32 vblank, width, height, PAL_RAM_CTRL, TEXT_CONTROL, opaque strips (the first is
//   the background plane), punch-through strips, translucent strips, vertices, VRAM bytes;
//   u32 palette[1024];
//   per strip, the three lists in that order: u32 pcw, isp, tsp, tcw, tileclip, first vertex, vertices;
//   per vertex: float x, y, z (1/w); u8 r, g, b, a; u8 offset r, g, b, a; float u, v;
//   the VRAM;
//   u32 n, n bytes: the chip's registers from 0x005F8000 (0x1000 bytes);
//   u32 n, n bytes: the polygon stream as the game sent it to the tile accelerator, 32 bytes a
//   parameter (64-byte parameters as two), lists and end-of-list parameters included.
// ---------------------------------------------------------------------------
static std::vector<u64> dumpAt;
static FILE *dumpFile;          // a dump whose lists are written and whose stream is still to come

// The lists are written when the first pass starts, before the parser turns each strip's vertex range into an
// index range; the stream when the parse is over (onRender), where the context is at hand.
static void writeDump(const rend_context& rc)
{
	char name[32];
	snprintf(name, sizeof(name), ".dump%06llu.bin", (unsigned long long)frameNo);
	FILE *f = fopen((outPrefix + name).c_str(), "wb");
	if (f == nullptr)
		return;
	const u32 head[11] = { 0x32445741, (u32)frameNo, (u32)rc.globClip.x, (u32)rc.globClip.y, PAL_RAM_CTRL, TEXT_CONTROL,
		(u32)rc.global_param_op.size(), (u32)rc.global_param_pt.size(), (u32)rc.global_param_tr.size(),
		(u32)rc.verts.size(), (u32)VRAM_SIZE };
	fwrite(head, 4, 11, f);
	fwrite(PALETTE_RAM, 4, 1024, f);
	for (const std::vector<PolyParam> *list : { &rc.global_param_op, &rc.global_param_pt, &rc.global_param_tr })
		for (const PolyParam& pp : *list)
		{
			const u32 rec[7] = { pp.pcw.full, pp.isp.full, pp.tsp.full, pp.tcw.full, pp.tileclip, pp.first, pp.count };
			fwrite(rec, 4, 7, f);
		}
	for (const Vertex& v : rc.verts)
	{
		fwrite(&v.x, 4, 3, f);
		fwrite(v.col, 1, 4, f);
		fwrite(v.spc, 1, 4, f);
		fwrite(&v.u, 4, 2, f);
	}
	fwrite(&vram[0], 1, VRAM_SIZE, f);
	dumpFile = f;
}

static void finishDump(TA_context *ctx)
{
	FILE *f = dumpFile;
	dumpFile = nullptr;
	const u32 nreg = 0x1000;
	fwrite(&nreg, 4, 1, f);
	fwrite(pvr_regs, 1, nreg, f);
	const u32 nta = (u32)(ctx->tad.End() - ctx->tad.thd_root);
	fwrite(&nta, 4, 1, f);
	fwrite(ctx->tad.thd_root, 1, nta, f);
	fclose(f);
}

void onRenderPass(const RenderPass& pass, const RenderPass& prev, const rend_context& rc)
{
	if (!enabled)
		return;
	if (prev.op_count == 0 && prev.pt_count == 0 && prev.tr_count == 0)
	{
		if (!dumpAt.empty() && frameNo >= dumpAt.front() && !rc.isRTT)
		{
			if (dumpFile == nullptr)
				writeDump(rc);
			dumpAt.erase(dumpAt.begin());
		}
		// first pass of a render
		snapThis = snapEvery != 0 && !rc.isRTT && frameNo >= nextSnapFrame;
		snapTris.clear();
		tileThis = tileEvery != 0 && !rc.isRTT && (tileRenderNo++ % tileEvery) == 0;
		if (tileThis)
			cur[F_tm_n]++;
	}
	if (tileThis)
		tileModelPass(pass, prev, rc);
	cur[F_passes]++;
	if (pass.autosort)
		cur[F_autosort_passes]++;
	double area;
	u64 tris[1];
	// opaque list (entry 0 is the background plane, skipped)
	area = 0; tris[0] = 0;
	for (u32 i = std::max<u32>(prev.op_count, 1); i < pass.op_count; i++)
	{
		polyStats("op", 0, rc.global_param_op[i], rc, tris, area);
		cur[F_op_strips]++;
	}
	cur[F_op_tris] += tris[0];
	cur[F_op_area] += (u64)area;
	area = 0; tris[0] = 0;
	for (u32 i = prev.pt_count; i < pass.pt_count; i++)
	{
		polyStats("pt", 1, rc.global_param_pt[i], rc, tris, area);
		cur[F_pt_strips]++;
	}
	cur[F_pt_tris] += tris[0];
	cur[F_pt_area] += (u64)area;
	area = 0; tris[0] = 0;
	for (u32 i = prev.tr_count; i < pass.tr_count; i++)
	{
		polyStats("tr", 2, rc.global_param_tr[i], rc, tris, area);
		cur[F_tr_strips]++;
	}
	cur[F_tr_tris] += tris[0];
	cur[F_tr_area] += (u64)area;
	if (pass.autosort)
		cur[F_tr_tris_autosort] += tris[0];
}

static void regHist(const char *name, u32 value)
{
	hist[std::string("reg.") + name][value]++;
}

void onRender(TA_context *ctx)
{
	if (!enabled || ctx == nullptr)
		return;
	const rend_context& rc = ctx->rend;
	if (dumpFile != nullptr)
		finishDump(ctx);
	cur[F_renders]++;
	if (rc.isRTT)
		cur[F_rtt]++;
	cur[F_ta_B] += (u64)(ctx->tad.End() - ctx->tad.thd_root);
	cur[F_mod_vols] += rc.global_param_mvo.size() + rc.global_param_mvo_tr.size();
	cur[F_mod_tris] += rc.modtrig.size();
	addHist("render.dims", (u64)rc.globClip.x * 10000 + rc.globClip.y, 1);
	addHist("render.rtt", rc.isRTT, 1);
	addHist("render.passes", rc.render_passes.size(), 1);
	regHist("TEXT_CONTROL", TEXT_CONTROL);
	regHist("PAL_RAM_CTRL", PAL_RAM_CTRL);
	regHist("ISP_FEED_CFG", ISP_FEED_CFG);
	regHist("FPU_PARAM_CFG", FPU_PARAM_CFG);
	regHist("FB_W_CTRL", PvrReg(FB_W_CTRL_addr, u32));
	regHist("SCALER_CTL", PvrReg(SCALER_CTL_addr, u32));
	regHist("FB_R_CTRL", PvrReg(FB_R_CTRL_addr, u32));
	regHist("FB_R_SIZE", PvrReg(FB_R_SIZE_addr, u32));
	regHist("VO_CONTROL", PvrReg(VO_CONTROL_addr, u32));
	regHist("SPG_CONTROL", PvrReg(SPG_CONTROL_addr, u32));
	if (snapThis)
	{
		writeSnapshot(std::max(32, std::min(1024, rc.globClip.x)), std::max(32, std::min(1024, rc.globClip.y)));
		nextSnapFrame = (frameNo / snapEvery + 1) * snapEvery;
		snapThis = false;
	}
}

// ---------------------------------------------------------------------------
// Frame boundary and output
// ---------------------------------------------------------------------------
void onVblank()
{
	if (!enabled || csv == nullptr)
	{
		// Profiler off (timing runs): keep counting so the frontend's input script stays in step.
		frameNo++;
		return;
	}
	cur[F_mmu_at] = CCN_MMUCR.AT;
	cur[F_ccr] = CCN_CCR.reg_data;
	if (cur[F_idle_instr] > cur[F_instr])
		cur[F_idle_instr] = cur[F_instr];
	if (cur[F_idle_issue_cyc] > cur[F_issue_cyc])
		cur[F_idle_issue_cyc] = cur[F_issue_cyc];
	fprintf(csv, "%llu", (unsigned long long)frameNo);
	for (int i = 0; i < F_COUNT; i++)
	{
		fprintf(csv, ",%llu", (unsigned long long)cur[i]);
		if (i != F_mmu_at && i != F_ccr)
			tot[i] += cur[i];
	}
	fputc('\n', csv);
	frameNo++;
	memset(cur, 0, sizeof(cur));
	frameTex.clear();
	if (frameNo == traceFrame && traceLeft > 0)
	{
		traceF = fopen((outPrefix + ".trace.txt").c_str(), "w");
		tracing = traceF != nullptr;
	}
}

void init()
{
	const char *out = getenv("AWPROF_OUT");
	if (out == nullptr || out[0] == '\0' || enabled)
		return;
	outPrefix = out;
	if (const char *da = getenv("AWPROF_DUMP_AT"))
	{
		for (const char *p = da; *p != '\0'; )
		{
			char *end;
			dumpAt.push_back(strtoull(p, &end, 10));
			p = *end == ',' ? end + 1 : end;
			if (end == p && *end != '\0')
				break;
		}
		std::sort(dumpAt.begin(), dumpAt.end());
	}
	csv = fopen((outPrefix + ".frames.csv").c_str(), "w");
	if (csv == nullptr)
	{
		fprintf(stderr, "awprof: cannot open %s.frames.csv\n", out);
		return;
	}
	fprintf(csv, "frame");
	for (int i = 0; i < F_COUNT; i++)
		fprintf(csv, ",%s", fieldNames[i]);
	fputc('\n', csv);
	enabled = true;
	if (const char *se = getenv("AWPROF_SNAP_EVERY"))
	{
		snapEvery = strtoull(se, nullptr, 10);
		nextSnapFrame = snapEvery;
	}
	if (const char *te = getenv("AWPROF_TILE_EVERY"))
	{
		tileEvery = strtoull(te, nullptr, 10);
		static const u32 lines[5] = { 64, 256, 1024, 4096, 4096 };
		for (int i = 0; i < 5; i++)
			tmCache[i].init(lines[i], i == 4 ? 4 : 1);
	}
	if (const char *tf = getenv("AWPROF_TRACE_FRAME"))
	{
		traceFrame = strtoull(tf, nullptr, 10);
		const char *tc = getenv("AWPROF_TRACE_COUNT");
		traceLeft = tc != nullptr ? strtoull(tc, nullptr, 10) : 20000;
	}
	if (const char *t = getenv("AWPROF_SH4_TRACE"))
	{
		unsigned long long at = 0, n = 0;
		if (sscanf(t, "%llu,%llu", &at, &n) == 2 && n != 0)
		{
			shTraceAt = at;
			shTraceLeft = n;
		}
	}
	atexit(finish);
	fprintf(stderr, "awprof: profiling enabled, output %s.*\n", out);
}

static void jsonHist(FILE *f, const std::map<u64, u64>& m)
{
	fputc('{', f);
	bool first = true;
	for (const auto& kv : m)
	{
		fprintf(f, "%s\"%llu\":%llu", first ? "" : ",", (unsigned long long)kv.first, (unsigned long long)kv.second);
		first = false;
	}
	fputc('}', f);
}

void finish()
{
	if (!enabled || finished)
		return;
	finished = true;
	if (csv != nullptr)
	{
		fclose(csv);
		csv = nullptr;
	}
	FILE *f = fopen((outPrefix + ".summary.json").c_str(), "w");
	if (f == nullptr)
		return;
	fprintf(f, "{\n\"frames\":%llu,\n\"totals\":{", (unsigned long long)frameNo);
	for (int i = 0; i < F_COUNT; i++)
		fprintf(f, "%s\"%s\":%llu", i ? "," : "", fieldNames[i], (unsigned long long)tot[i]);
	fprintf(f, "},\n\"hist\":{");
	bool first = true;
	for (const auto& h : hist)
	{
		fprintf(f, "%s\n\"%s\":", first ? "" : ",", h.first.c_str());
		jsonHist(f, h.second);
		first = false;
	}
	fprintf(f, "},\n");

	// distinct textures over the whole run
	u64 texBytes = 0;
	for (const auto& kv : allTex)
		texBytes += kv.second;
	fprintf(f, "\"textures_distinct\":%zu,\n\"textures_distinct_B\":%llu,\n", allTex.size(), (unsigned long long)texBytes);

	// opcode mnemonic histogram
	std::map<std::string, u64> mn;
	for (u32 op = 0; op < 0x10000; op++)
		if (opHist[op] != 0 && OpDesc[op] != nullptr && OpDesc[op]->diss != nullptr)
			mn[mnemonic(OpDesc[op]->diss)] += opHist[op];
	fprintf(f, "\"fpscr\":{");
	first = true;
	for (const auto& kv : fpscrSeen)
	{
		fprintf(f, "%s\"%08x\":%llu", first ? "" : ",", kv.first, (unsigned long long)kv.second);
		first = false;
	}
	fprintf(f, "},\n");
	fprintf(f, "\"regs\":{");
	first = true;
	for (const auto& kv : regSeen)
	{
		fprintf(f, "%s\"%08x\":[%llu,%llu]", first ? "" : ",", kv.first, (unsigned long long)kv.second.rd,
				(unsigned long long)kv.second.wr);
		first = false;
	}
	fprintf(f, "},\n\"regs_overflow\":%llu,\n", (unsigned long long)regOverflow);
	if (armOps != 0)
		writeArm(f);
	fprintf(f, "\"events\":{");
	first = true;
	for (const auto& kv : eventSeen)
	{
		fprintf(f, "%s\"%05x\":%llu", first ? "" : ",", kv.first, (unsigned long long)kv.second);
		first = false;
	}
	fprintf(f, "},\n");
	// every opcode executed (to check a core's decoder against)
	fprintf(f, "\"opcodes\":{");
	first = true;
	for (u32 op = 0; op < 0x10000; op++)
		if (opHist[op] != 0)
		{
			fprintf(f, "%s\"%04x\":%llu", first ? "" : ",", op, (unsigned long long)opHist[op]);
			first = false;
		}
	fprintf(f, "},\n");
	fprintf(f, "\"mnemonics\":{");
	first = true;
	for (const auto& kv : mn)
	{
		fprintf(f, "%s\"%s\":%llu", first ? "" : ",", kv.first.c_str(), (unsigned long long)kv.second);
		first = false;
	}
	fprintf(f, "},\n");

	// hottest loops
	std::vector<std::pair<u32, LoopStat>> loops(loopStats.begin(), loopStats.end());
	std::sort(loops.begin(), loops.end(), [](const auto& a, const auto& b) { return a.second.instr > b.second.instr; });
	if (loops.size() > 40)
		loops.resize(40);
	fprintf(f, "\"loops\":[");
	first = true;
	for (const auto& l : loops)
	{
		fprintf(f, "%s\n{\"head\":\"%08X\",\"iters\":%llu,\"clean\":%llu,\"instr\":%llu,\"idle\":%llu,\"maxlen\":%u}",
				first ? "" : ",", l.first, (unsigned long long)l.second.iters, (unsigned long long)l.second.cleanIters,
				(unsigned long long)l.second.instr, (unsigned long long)l.second.idleInstr, l.second.maxLen);
		first = false;
	}
	fprintf(f, "]\n}\n");
	fclose(f);
}

} // namespace awprof

// Exported (matches the core's retro_* export filter) so the frontend can follow vblanks.
extern "C" __attribute__((visibility("default"))) unsigned long long retro_awprof_frame(void)
{
	return awprof::frameNo;
}
