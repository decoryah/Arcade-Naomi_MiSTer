// Atomiswave workload profiler for Flycast (headless libretro build).
// Measures per-vblank SH-4 load (with idle/spin-loop detection), an SH-4 I/O-cache
// model, bus traffic by region, DMA traffic and PowerVR2 (CLX2) workload/features.
// Enabled only when the AWPROF_OUT environment variable is set (output file prefix).
#pragma once
#include "types.h"

struct Sh4Context;
struct TA_context;
struct rend_context;
struct RenderPass;

namespace awprof
{
extern bool enabled;

void init();
void finish();
void wrapMemHandlers();

// CPU (interpreter) hooks
void onOp(Sh4Context *ctx, u16 op);
void onBackBranch(Sh4Context *ctx, u32 from, u32 to);

// System events
void onVblank();
void onRenderPass(const RenderPass& pass, const RenderPass& prev, const rend_context& rc);
void onRender(TA_context *ctx);
void onCartDma(u32 bytes);
void onCartPio(u32 bytes);
void onCh2Dma(u32 src, u32 dst, u32 len);
void onG2Dma(u32 len);
// An interrupt or exception taken (INTEVT, or 0x10000 | EXPEVT) or a Holly interrupt raised (0x20000 | id)
void onEvent(u32 code);
// The AICA's ARM7, each instruction the interpreter fetches (built with TARGET_NO_AREC so the interpreter runs)
void onArmOp(u32 pc, u32 op, int mode);
// AWPROF_ARM_TRACE=<instruction>,<count>: from that instruction on, every ARM load and store (for an RTL bench)
extern bool armTracing;
void onArmMem(u32 addr, u32 size, u32 value, bool write);
// AWPROF_AICA_TRACE=<sample>,<count>: from that output sample on, every AICA register write and what the voices
// read and produce (for an RTL bench of the voice engine)
extern bool aicaTracing;
void onAicaRegWrite(u32 addr, u32 size, u32 value);
void onAicaRecord(char type, const u32 *v, u32 n);
void onAicaRam(u32 offset, u32 size, u32 value);   // a write into sound RAM (offset in it)
void onAicaBlock(u32 dst, u32 size);                // a DMA block landed at SH-4 address dst
// AWPROF_SH4_TRACE=<instruction>,<count>: from that instruction on, the SH-4's state, loads, stores, interrupts and
// DMA blocks into RAM (for an RTL bench of the CPU); this hook takes the blocks (a no-op outside RAM)
void onRamBlock(u32 dst, u32 size);
// placed at the start of a block copy: reports the block when the copy is done
struct RamBlockHook
{
	u32 dst, size;
	RamBlockHook(u32 d, u32 s) : dst(d), size(s) {}
	~RamBlockHook() { onRamBlock(dst, size); }
};

// AICA: state of the 64 channels and the DSP program at one 44.1 kHz sample
struct AicaSample
{
	u32 active;			// channels playing
	u32 fmt[4];			// by PCMS: 16-bit PCM, 8-bit PCM, ADPCM, ADPCM stream
	u32 lpf;			// low-pass filter on (LPOFF = 0)
	u32 plfo, alfo;		// pitch / amplitude LFO depth non-zero
	u32 dspSend;		// DSP input send level non-zero (IMXL)
	u32 rateMax;		// largest pitch step, 22.10 fixed point (1024 = one sample per output sample)
	u32 adpcmRate;		// sum of pitch steps of the ADPCM channels: decode steps per output sample x 1024
	u32 waveRate;		// sum of pitch steps of all playing channels: wave-memory samples per output sample x 1024
	u32 dspSteps;		// non-zero DSP program steps (of 128)
	u32 dspLast;		// index of the last non-zero step + 1
	u32 dspMrd, dspMwt;	// steps reading / writing the delay-line memory
	bool armOn;
};
void onAicaSample(const AicaSample& s);
}
