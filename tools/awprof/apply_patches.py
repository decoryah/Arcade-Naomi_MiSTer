#!/usr/bin/env python3
"""Insert the awprof hooks into a Flycast checkout (idempotent).

usage: python3 apply_patches.py <flycast_dir> <awprof_src_dir>
"""
import os
import shutil
import sys

root = sys.argv[1]
src = sys.argv[2]
INC = '#include "awprof/awprof.h"\n'
MARK = '// awprof-patched\n'


def patch(path, edits, include_after=None):
    # each edit is applied unless its new text is already there, so hooks added later reach a patched checkout;
    # an edit with a third element ('opt') is skipped when its old text is absent (it updates an older hook)
    p = os.path.join(root, path)
    with open(p, encoding='utf-8') as f:
        text = f.read()
    orig = text
    for edit in edits:
        old, new = edit[0], edit[1]
        if new in text:
            continue
        n = text.count(old)
        if n == 0 and len(edit) > 2:
            continue
        if n != 1:
            sys.exit('%s: expected 1 match, found %d for:\n%s' % (path, n, old))
        text = text.replace(old, new)
    if include_after is not None and INC not in text:
        n = text.count(include_after)
        if n < 1:
            sys.exit('%s: include anchor not found: %s' % (path, include_after))
        text = text.replace(include_after, include_after + INC, 1)
    if MARK not in text:
        text = MARK + text
    if text == orig:
        print('already patched:', path)
        return
    with open(p, 'w', encoding='utf-8') as f:
        f.write(text)
    print('patched:', path)


def ifdef(code, sym='AWPROF'):
    return '#ifdef %s\n%s#endif\n' % (sym, code)


# 1. Interpreter: real SH-4 speed (no 1/8 underclock) and per-instruction hooks
patch('core/hw/sh4/sh4_interpreter.h', [
    ('\tstatic constexpr int CPU_RATIO = 8;\n',
     '#ifdef AWPROF\n\tstatic constexpr int CPU_RATIO = 1;\n#else\n\tstatic constexpr int CPU_RATIO = 8;\n#endif\n'),
])
patch('core/hw/sh4/interpr/sh4_interpreter.cpp', [
    ('\t\tthrow SH4ThrownException(ctx->pc - 2, Sh4Ex_FpuDisabled);\n\tOpPtr[op](ctx, op);\n',
     '\t\tthrow SH4ThrownException(ctx->pc - 2, Sh4Ex_FpuDisabled);\n'
     + ifdef('\tif (awprof::enabled)\n\t\tawprof::onOp(ctx, op);\n') + '\tOpPtr[op](ctx, op);\n'),
    ('\t\t\t\t\tu32 op = ReadNexOp();\n\n\t\t\t\t\tExecuteOpcode(op);\n\t\t\t\t} while (ctx->cycle_counter > 0);\n',
     ifdef('\t\t\t\t\tconst u32 pc0 = ctx->pc;\n')
     + '\t\t\t\t\tu32 op = ReadNexOp();\n\n\t\t\t\t\tExecuteOpcode(op);\n'
     + ifdef('\t\t\t\t\tif (ctx->pc <= pc0 && awprof::enabled)\n\t\t\t\t\t\tawprof::onBackBranch(ctx, pc0, ctx->pc);\n')
     + '\t\t\t\t} while (ctx->cycle_counter > 0);\n'),
], include_after='#include "../sh4_cycles.h"\n')

# 2. Memory handler wrapping
patch('core/hw/sh4/sh4_mem.cpp', [
    ('\t\tWriteMem64 = &addrspace::write64;\n\t}\n}\n',
     '\t\tWriteMem64 = &addrspace::write64;\n\t}\n' + ifdef('\tawprof::wrapMemHandlers();\n') + '}\n'),
    # DMA into sound RAM (G2), for the AICA trace: the block as it landed
    ('\t\tfor (u32 i = 0; i < size; i += 4)\n\t\t\tWriteMem32_nommu(dst + i, ReadMem32_nommu(src + i));\n\t}\n}\n',
     '\t\tfor (u32 i = 0; i < size; i += 4)\n\t\t\tWriteMem32_nommu(dst + i, ReadMem32_nommu(src + i));\n\t}\n'
     + ifdef('\tif (awprof::aicaTracing)\n\t\tawprof::onAicaBlock(dst, size);\n') + '}\n'),
    # DMA blocks into RAM, for the SH-4 trace (AWPROF_SH4_TRACE): reported when each copy returns
    ('void WriteMemBlock_nommu_dma(u32 dst, u32 src, u32 size)\n{\n',
     'void WriteMemBlock_nommu_dma(u32 dst, u32 src, u32 size)\n{\n'
     + ifdef('\tawprof::RamBlockHook awprofBlock(dst, size);\n')),
    ('void WriteMemBlock_nommu_ptr(u32 dst, const u32 *src, u32 size)\n{\n',
     'void WriteMemBlock_nommu_ptr(u32 dst, const u32 *src, u32 size)\n{\n'
     + ifdef('\tawprof::RamBlockHook awprofBlock(dst, size);\n')),
    ('void WriteMemBlock_nommu_sq(u32 dst, const SQBuffer *src)\n{\n',
     'void WriteMemBlock_nommu_sq(u32 dst, const SQBuffer *src)\n{\n'
     + ifdef('\tawprof::RamBlockHook awprofBlock(dst, sizeof(SQBuffer));\n')),
], include_after='#include "cfg/option.h"\n')
# Maple DMA's replies, written straight into RAM
patch('core/hw/maple/maple_if.cpp', [
    ('\t\t\tmemcpy(p, pair.second.data(), size);\n',
     '\t\t\tmemcpy(p, pair.second.data(), size);\n' + ifdef('\t\t\tawprof::onRamBlock(pair.first, (u32)size);\n')),
], include_after='#include "hw/sh4/sh4_sched.h"\n')

# 3. Vblank and render hooks
patch('core/hw/pvr/Renderer_if.cpp', [
    ('void rend_vblank()\n{\n',
     'void rend_vblank()\n{\n' + ifdef('\tawprof::onVblank();\n')),
], include_after='#include "network/ggpo.h"\n')
patch('core/hw/pvr/ta_vtx.cpp', [
    ('static void parseRenderPass(RenderPass& pass, const RenderPass& previousPass, rend_context& ctx, bool primRestart)\n{\n',
     'static void parseRenderPass(RenderPass& pass, const RenderPass& previousPass, rend_context& ctx, bool primRestart)\n{\n'
     + ifdef('\tawprof::onRenderPass(pass, previousPass, ctx);\n')),
], include_after='#include "cfg/option.h"\n')
patch('core/rend/norend/norend.cpp', [
    ('\t\tta_parse(ctx, true);\n',
     '\t\tta_parse(ctx, true);\n' + ifdef('\t\tawprof::onRender(ctx);\n')),
], include_after='#include "hw/pvr/Renderer_if.h"\n')

# 3b. Cartridge data in a file mapping instead of the heap (AWPROF_ROM_FILE=<path>). The largest
# cartridges are 320 MB, which the DE10-Nano's Linux (about 500 MB) cannot hold next to the emulator;
# pages of a file mapping can be written out and dropped.
patch('core/hw/naomi/naomi_cart.cpp', [
    ('Cartridge::Cartridge(u32 size)\n{\n\tRomPtr = (u8 *)malloc(size);\n',
     ifdef('#include <fcntl.h>\n#include <sys/mman.h>\n#include <unistd.h>\n'
           'static u8 *awprofRomMap;\nstatic size_t awprofRomMapSize;\n\n'
           'static u8 *awprofMapRom(u32 size)\n{\n'
           '\tconst char *path = getenv("AWPROF_ROM_FILE");\n'
           '\tif (path == nullptr || size < 16 * 1024 * 1024 || awprofRomMap != nullptr)\n\t\treturn nullptr;\n'
           '\tint fd = open(path, O_RDWR | O_CREAT | O_TRUNC, 0644);\n'
           '\tif (fd < 0)\n\t\treturn nullptr;\n'
           '\tvoid *p = ftruncate(fd, size) == 0 ? mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0) : MAP_FAILED;\n'
           '\tclose(fd);\n'
           '\tif (p == MAP_FAILED)\n\t{\n\t\tfprintf(stderr, "awprof: cannot map %s, cartridge stays in memory\\n", path);\n\t\treturn nullptr;\n\t}\n'
           '\tawprofRomMap = (u8 *)p;\n\tawprofRomMapSize = size;\n\treturn awprofRomMap;\n}\n\n')
     + 'Cartridge::Cartridge(u32 size)\n{\n'
     + '#ifdef AWPROF\n\tRomPtr = awprofMapRom(size);\n\tif (RomPtr == nullptr)\n#endif\n'
     + '\tRomPtr = (u8 *)malloc(size);\n'),
    ('Cartridge::~Cartridge()\n{\n\tif (RomPtr != NULL)\n\t\tfree(RomPtr);\n',
     'Cartridge::~Cartridge()\n{\n'
     + '#ifdef AWPROF\n\tif (RomPtr != NULL && RomPtr == awprofRomMap)\n\t{\n'
       '\t\tmunmap(awprofRomMap, awprofRomMapSize);\n\t\tawprofRomMap = nullptr;\n\t\tRomPtr = NULL;\n\t}\n#endif\n'
     + '\tif (RomPtr != NULL)\n\t\tfree(RomPtr);\n'),
])

# 4. DMA and cartridge traffic
patch('core/hw/naomi/naomi.cpp', [
    ('\t\tWriteMemBlock_nommu_ptr(start, (u32*)ptr, block_len);\n',
     '\t\tWriteMemBlock_nommu_ptr(start, (u32*)ptr, block_len);\n' + ifdef('\t\tawprof::onCartDma(block_len);\n')),
], include_after='#include "atomiswave.h"\n')
patch('core/hw/naomi/awcartridge.cpp', [
    ('\tcase AW_PIO_DATA_addr:\n\t\t{\n',
     '\tcase AW_PIO_DATA_addr:\n\t\t{\n' + ifdef('\t\t\tawprof::onCartPio(2);\n')),
], include_after='#include "awcartridge.h"\n')
patch('core/hw/sh4/modules/dmac.cpp', [
    ('\tawprof::onCh2Dma(SB_C2DSTAT, len);\n', '\tawprof::onCh2Dma(src, SB_C2DSTAT, len);\n', 'opt'),
    ('\tDEBUG_LOG(SH4, ">> DMAC: Ch2 DMA SRC=%X DST=%X LEN=%X", src, SB_C2DSTAT, SB_C2DLEN);\n',
     '\tDEBUG_LOG(SH4, ">> DMAC: Ch2 DMA SRC=%X DST=%X LEN=%X", src, SB_C2DSTAT, SB_C2DLEN);\n'
     + ifdef('\tawprof::onCh2Dma(src, SB_C2DSTAT, len);\n')),
], include_after='#include "hw/holly/holly_intc.h"\n')
patch('core/hw/aica/aica_if.cpp', [
    ('\tu32 len = lenReg & 0x7FFFFFFF;\n',
     '\tu32 len = lenReg & 0x7FFFFFFF;\n' + ifdef('\tawprof::onG2Dma(len);\n')),
], include_after='#include "hw/sh4/sh4_mem.h"\n')

# 4c. Interrupts and exceptions taken by the SH-4, and Holly's interrupts as raised
patch('core/hw/sh4/sh4_interrupts.cpp', [
    ('static void Do_Interrupt(Sh4ExceptionCode intEvn)\n{\n\tCCN_INTEVT = intEvn;\n',
     'static void Do_Interrupt(Sh4ExceptionCode intEvn)\n{\n\tCCN_INTEVT = intEvn;\n'
     + ifdef('\tawprof::onEvent(intEvn);\n')),
    ('\tCCN_EXPEVT = expEvn;\n',
     '\tCCN_EXPEVT = expEvn;\n' + ifdef('\tawprof::onEvent(0x10000 | expEvn);\n')),
], include_after='#include "sh4_mmr.h"\n')
patch('core/hw/holly/holly_intc.cpp', [
    ('void asic_RaiseInterrupt(HollyInterruptID inter)\n{\n',
     'void asic_RaiseInterrupt(HollyInterruptID inter)\n{\n' + ifdef('\tawprof::onEvent(0x20000 | inter);\n')),
    ('void asic_RaiseInterruptBothCLX(HollyInterruptID inter)\n{\n',
     'void asic_RaiseInterruptBothCLX(HollyInterruptID inter)\n{\n' + ifdef('\tawprof::onEvent(0x20000 | inter);\n')),
], include_after='#include "hw/sh4/sh4_interrupts.h"\n')

# 4d. The AICA's ARM7: every instruction its interpreter fetches. The interpreter runs only in a build with
# TARGET_NO_AREC defined (cmake ... -DCMAKE_CXX_FLAGS=-DTARGET_NO_AREC); with the ARM recompiler the hook is not reached.
patch('core/hw/arm7/arm-new.h', [
    ('\t  u32 opcode = CPUReadMemoryQuick(armNextPC);\n\t  armNextPC += 4;\n',
     '\t  u32 opcode = CPUReadMemoryQuick(armNextPC);\n\t  armNextPC += 4;\n'
     + '\t#ifdef AWPROF\n\t  if (awprof::enabled)\n\t\tawprof::onArmOp(armNextPC - 4, opcode, armMode);\n\t#endif\n'),
])
patch('core/hw/arm7/arm7.cpp', [], include_after='#include "arm7_rec.h"\n')
# and its loads and stores, for the ARM trace (AWPROF_ARM_TRACE)
patch('core/hw/arm7/arm_mem.h', [
    ('template<typename T>\nstatic inline T DYNACALL readMem(u32 addr)\n{\n',
     'template<typename T>\nstatic inline T DYNACALL readMemRaw(u32 addr)\n{\n'),
    ('template<typename T>\nstatic inline void DYNACALL writeMem(u32 addr, T data)\n{\n',
     'template<typename T>\nstatic inline T DYNACALL readMem(u32 addr)\n{\n\tT v = readMemRaw<T>(addr);\n'
     + ifdef('\tif (awprof::armTracing)\n\t\tawprof::onArmMem(addr & 0x00FFFFFF, sizeof(T), v, false);\n')
     + '\treturn v;\n}\n\n'
     + 'template<typename T>\nstatic inline void DYNACALL writeMem(u32 addr, T data)\n{\n'
     + ifdef('\tif (awprof::armTracing)\n\t\tawprof::onArmMem(addr & 0x00FFFFFF, sizeof(T), data, true);\n'
             '\tif (awprof::aicaTracing && (addr & 0x00FFFFFF) < 0x800000)\n'
             '\t\tawprof::onAicaRam(addr & 0x00FFFFFF, sizeof(T), data);\n')),
], include_after='#include "hw/aica/aica_if.h"\n')

# 4e. AICA register writes, from either CPU or the AICA's DMA, for the AICA trace (AWPROF_AICA_TRACE)
patch('core/hw/aica/aica_mem.cpp', [
    ('void writeRegInternal(u32 addr, T data)\n{\n\tconstexpr size_t sz = sizeof(T);\n',
     'void writeRegInternal(u32 addr, T data)\n{\n\tconstexpr size_t sz = sizeof(T);\n'
     + ifdef('\tif (awprof::aicaTracing)\n\t\tawprof::onAicaRegWrite(addr & 0x7FFF, (u32)sz, (u32)data);\n')),
], include_after='#include "aica_mem.h"\n')

# 4a. ARM32 recompiler: FMAC without VFPv4. The DE10-Nano's Cortex-A9 has VFPv3 only, so the fused
# multiply-add (vfma) is an illegal instruction there; vmla is the unfused form (rounds twice).
patch('core/rec-ARM/rec_arm.cpp', [
    ('\t\t\t\tVfma(rd, rs2, rs3);\n',
     '#ifdef AWPROF\n\t\t\t\tVmla(rd, rs2, rs3);\n#else\n\t\t\t\tVfma(rd, rs2, rs3);\n#endif\n'),
])

# 4b. AICA: per-sample channel and DSP state
patch('core/hw/aica/sgc_if.cpp', [
    ('#include "dsp.h"\n', '#include "dsp.h"\n' + ifdef('#include "hw/arm7/arm7.h"\n')),
    ('void AICA_Sample()\n{\n',
     ifdef('static void awprofAicaSample()\n{\n'
           '\tif (!awprof::enabled)\n\t\treturn;\n'
           '\tstatic awprof::AicaSample s;\n\tstatic u32 dspAge;\n'
           '\ts.active = s.lpf = s.plfo = s.alfo = s.dspSend = s.rateMax = s.adpcmRate = s.waveRate = 0;\n'
           '\ts.fmt[0] = s.fmt[1] = s.fmt[2] = s.fmt[3] = 0;\n'
           '\tfor (const ChannelEx& ch : ChannelEx::Chans)\n\t{\n'
           '\t\tif (!ch.enabled)\n\t\t\tcontinue;\n'
           '\t\tconst ChannelCommonData *c = ch.ccd;\n'
           '\t\ts.active++;\n\t\ts.fmt[c->PCMS]++;\n'
           '\t\ts.lpf += c->LPOFF == 0;\n\t\ts.plfo += c->PLFOS != 0;\n\t\ts.alfo += c->ALFOS != 0;\n'
           '\t\ts.dspSend += c->IMXL != 0;\n'
           '\t\ts.rateMax = std::max(s.rateMax, ch.update_rate);\n'
           '\t\ts.waveRate += ch.update_rate;\n'
           '\t\tif (c->PCMS >= 2)\n\t\t\ts.adpcmRate += ch.update_rate;\n'
           '\t}\n'
           '\tif ((dspAge++ & 511) == 0)\n\t{\n'
           '\t\ts.dspSteps = s.dspLast = s.dspMrd = s.dspMwt = 0;\n'
           '\t\tfor (u32 i = 0; i < 128; i++)\n\t\t{\n'
           '\t\t\tconst u32 *p = DSPData->MPRO + i * 4;\n'
           '\t\t\tif ((p[0] | p[1] | p[2] | p[3]) == 0)\n\t\t\t\tcontinue;\n'
           '\t\t\ts.dspSteps++;\n\t\t\ts.dspLast = i + 1;\n'
           '\t\t\ts.dspMwt += (p[2] & 0x4000) != 0;\n\t\t\ts.dspMrd += (p[2] & 0x2000) != 0;\n'
           '\t\t}\n\t}\n'
           '\ts.armOn = aica::arm::Arm7Enabled;\n'
           '\tawprof::onAicaSample(s);\n}\n\n')
     + 'void AICA_Sample()\n{\n' + ifdef('\tawprofAicaSample();\n')),
    # the voices' output for the AICA trace: the direct mix and the DSP's 16 inputs, before the DSP and CDDA
    ('\tChannelEx::StepAll(mixl,mixr);\n',
     '\tChannelEx::StepAll(mixl,mixr);\n'
     + ifdef('\tif (awprof::aicaTracing)\n\t{\n\t\tu32 v[18] = { (u32)mixl, (u32)mixr };\n'
             '\t\tfor (int i = 0; i < 16; i++)\n\t\t\tv[2 + i] = (u32)dsp::state.MIXS[i];\n'
             '\t\tawprof::onAicaRecord(\'V\', v, 18);\n\t}\n')),
], include_after='#include "serialize.h"\n')

# 5. libretro: headless (no HW context), interpreter, profiler lifetime
patch('shell/libretro/libretro.cpp', [
    ('\tupdate_variables(true);\n\n\tchar *ext = strrchr(g_base_name, \'.\');\n',
     '\tupdate_variables(true);\n'
     + ifdef('\tawprof::init();\n\tconfig::DynarecEnabled.override(getenv("AWPROF_DYNAREC") != nullptr);\n'
             '\tif (const char *clk = getenv("AWPROF_SH4_CLOCK"))\n\t\tconfig::Sh4Clock.override(atoi(clk));\n'
             '\tconfig::ThreadedRendering.override(false);\n')
     + '\n\tchar *ext = strrchr(g_base_name, \'.\');\n'),
    ('\tif (!foundRenderApi)\n\t\treturn false;\n\n\tif (settings.platform.isArcade())\n',
     ifdef('\tfoundRenderApi = true;\n', 'NO_REND')
     + '\tif (!foundRenderApi)\n\t\treturn false;\n\n\tif (settings.platform.isArcade())\n'),
    ('\tif (!loadGame())\n\t\treturn false;\n\n\trotate_game = config::Rotate90;\n',
     '\tif (!loadGame())\n\t\treturn false;\n' + ifdef('\trend_init_renderer();\n', 'NO_REND')
     + '\n\trotate_game = config::Rotate90;\n'),
    ('void retro_unload_game()\n{\n',
     'void retro_unload_game()\n{\n' + ifdef('\tawprof::finish();\n')),
], include_after='#include "LogManager.h"\n')

# 6. CMake option
cm = os.path.join(root, 'CMakeLists.txt')
with open(cm, encoding='utf-8') as f:
    text = f.read()
if 'AWPROF' not in text:
    text += ('\noption(AWPROF "Atomiswave workload profiler (headless libretro)" OFF)\n'
             'if(AWPROF)\n'
             '\ttarget_compile_definitions(${PROJECT_NAME} PRIVATE AWPROF NO_REND)\n'
             '\ttarget_sources(${PROJECT_NAME} PRIVATE core/awprof/awprof.cpp core/awprof/awprof.h)\n'
             'endif()\n')
    with open(cm, 'w', encoding='utf-8') as f:
        f.write(text)
    print('patched: CMakeLists.txt')

# 7. Profiler sources
dst = os.path.join(root, 'core', 'awprof')
os.makedirs(dst, exist_ok=True)
for name in ('awprof.h', 'awprof.cpp'):
    shutil.copy(os.path.join(src, name), os.path.join(dst, name))
print('copied profiler sources')
