// mameref.cpp: draws a frame dump of the profiler (tools/awprof, AWD2) with MAME's PowerVR2 renderer, as a second
// opinion on the 2D renderer's pictures.
//
// usage: mameref <frame.bin> <out.ppm> [-point] [-sort]
//   -point: sample one texel everywhere, also where the polygon asks for bilinear filtering
//   -sort:  hand MAME's rasteriser the translucent strips far to near (by their first vertex, order kept among
//           equals). MAME draws translucent polygons in the order they were sent, which is not what the chip does
//           when the game asks for sorting, as all these games do; this option changes the order MAME's code is
//           given, not the code.
//
// MAME's code is not in this repository. build.sh cuts the renderer's functions out of MAME's
// src/mame/sega/powervr2.cpp (BSD-3-Clause, fetched into ref/mame-pvr2) into pvr2_cut.inc, and this file compiles
// them against stubs.h. What runs is MAME's stream parser (process_ta_fifo), its texture readers and its
// rasteriser (render_to_accumulation_buffer); this file only loads the dump, feeds the stream a word at a time the
// way MAME's FIFO handler does, and writes MAME's accumulation buffer out.
#include "stubs.h"
#define private public
#define protected public
#include "powervr2.h"
#undef private
#undef protected
#include "pvr2_cut.inc"

powervr2_device::powervr2_device(const machine_config &, const char *, device_t *, uint32_t) { }
void powervr2_device::device_start() { }
void powervr2_device::device_reset() { }
void powervr2_device::device_stop() { }
void powervr2_device::device_pre_save() { }
void powervr2_device::device_post_load() { }
ioport_constructor powervr2_device::device_input_ports() const { return nullptr; }
void powervr2_device::wait_for_render(bool) { }

// a 32-bit-area address of the video memory as an offset into the dump's memory, which is laid out as the texture
// (64-bit) area is; bit 23 picks the NAOMI's second 8 MB
static uint32_t map32(uint32_t a)
{
    return (a & 0x800000) | ((a & 0x3ffffc) << 1) | ((a & 0x400000) ? 4 : 0) | (a & 3);
}

int main(int argc, char **argv)
{
    if (argc < 3) { fprintf(stderr, "usage: mameref <frame.bin> <out.ppm> [-point] [-sort]\n"); return 2; }
    bool point = false, sorted = false;
    for (int i = 3; i < argc; i++) {
        if (!strcmp(argv[i], "-point")) point = true;
        else if (!strcmp(argv[i], "-sort")) sorted = true;
    }
    FILE *f = fopen(argv[1], "rb");
    uint32_t head[11];
    if (!f || fread(head, 4, 11, f) != 11 || head[0] != 0x32445741) { fprintf(stderr, "%s: no polygon stream in it\n", argv[1]); return 2; }
    std::vector<uint32_t> pal(1024);
    if (fread(pal.data(), 4, 1024, f) != 1024) return 2;
    fseek(f, 28L * (head[6] + head[7] + head[8]) + 28L * head[9], SEEK_CUR);
    std::vector<uint64_t> vram(std::max<size_t>(8u << 20, head[10]) / 8 + 16);   // 8 MB, the NAOMI's 16
    if (fread(vram.data(), 1, head[10], f) != head[10]) return 2;
    uint32_t n;
    if (fread(&n, 4, 1, f) != 1) return 2;
    std::vector<uint32_t> regs(n / 4);
    if (fread(regs.data(), 4, regs.size(), f) != regs.size() || fread(&n, 4, 1, f) != 1) return 2;
    std::vector<uint32_t> stream(n / 4);
    if (fread(stream.data(), 4, stream.size(), f) != stream.size()) return 2;
    fclose(f);

    machine_config mc;
    powervr2_device *pvr = new powervr2_device(mc, "", nullptr, 0);
    // what device_start and a list initialisation do
    pvr->grab = std::make_unique<powervr2_device::receiveddata[]>(1);
    pvr->pvr_build_parameterconfig();
    pvr->computedilated();
    pvr->fake_accumulationbuffer_bitmap = std::make_unique<bitmap_rgb32>(1024, 1024);
    pvr->m_render_request = nullptr;
    pvr->tafifo_pos = 0; pvr->tafifo_mask = 7; pvr->tafifo_vertexwords = 8;
    pvr->tafifo_listtype = powervr2_device::DISPLAY_LIST_NONE;
    pvr->listtype_used = 1 + 4;
    pvr->grabsel = pvr->renderselect = 0;
    pvr->global_paratype = 0; pvr->objcontrol = 0;
    pvr->user_tile_mode = 0;
    memset(pvr->poly_base_color, 0, sizeof(pvr->poly_base_color));
    memset(pvr->poly_offs_color, 0, sizeof(pvr->poly_offs_color));
    memset(pvr->poly_last_mode_2_base_color, 0, sizeof(pvr->poly_last_mode_2_base_color));
    // the registers the renderer reads (the dump holds them from 0x005F8000 on), the palette, the video memory
    pvr->pal_ram_ctrl = regs[0x108 / 4];
    pvr->text_control = regs[0x0e4 / 4];
    pvr->param_base = regs[0x020 / 4];
    pvr->isp_backgnd_t = regs[0x08c / 4];
    memcpy(pvr->palette, pal.data(), sizeof(pvr->palette));
    memcpy(pvr->m_render.palette, pal.data(), sizeof(pvr->m_render.palette));
    pvr->dc_texture_ram.p = vram.data();
    pvr->debug_dip_status = pvr->m_render.debug_dip_status = point ? 0 : 1;    // bit 0: bilinear filtering where asked
    // the background plane's colour: its first vertex's, as MAME's STARTRENDER handler reads it
    const uint32_t bg = (pvr->param_base & 0xf00000) + ((pvr->isp_backgnd_t & 0xfffff8) >> 1) + (3 + 3) * 4;
    memcpy(&pvr->m_render.background, (const uint8_t *)vram.data() + map32(bg & (head[10] > (8u << 20) ? 0xffffff : 0x7fffff)), 4);

    // the stream, as MAME's FIFO handler takes it: two words at a time
    for (size_t i = 0; i + 1 < stream.size(); i += 2) {
        pvr->tafifo_buff[pvr->tafifo_pos] = stream[i];
        pvr->tafifo_buff[pvr->tafifo_pos + 1] = stream[i + 1];
        pvr->tafifo_pos += 2;
        pvr->tafifo_pos &= pvr->tafifo_mask;
        if (pvr->tafifo_pos == 0) pvr->process_ta_fifo();
    }
    if (sorted) {
        powervr2_device::receiveddata &g = pvr->grab[0];
        powervr2_device::poly_group &tr = g.groups[powervr2_device::DISPLAY_LIST_TRANS];
        std::stable_sort(tr.strips, tr.strips + tr.strips_size, [&g](const powervr2_device::strip &a, const powervr2_device::strip &b) {
            return g.verts[a.svert].w < g.verts[b.svert].w;
        });
    }
    const rectangle clip(0, 1023, 0, 1023);
    pvr->render_to_accumulation_buffer(*pvr->fake_accumulationbuffer_bitmap, clip);

    f = fopen(argv[2], "wb");
    if (!f) { fprintf(stderr, "cannot write %s\n", argv[2]); return 2; }
    fprintf(f, "P6\n640 480\n255\n");
    for (int y = 0; y < 480; y++)
        for (int x = 0; x < 640; x++) {
            const uint32_t c = pvr->fake_accumulationbuffer_bitmap->pix(y, x);
            const uint8_t rgb[3] = { (uint8_t)(c >> 16), (uint8_t)(c >> 8), (uint8_t)c };
            fwrite(rgb, 1, 3, f);
        }
    fclose(f);
    const powervr2_device::receiveddata &rd = pvr->grab[0];
    printf("%d vertices; strips: %d opaque, %d translucent, %d punch-through; background %08x\n", rd.verts_size,
           rd.groups[powervr2_device::DISPLAY_LIST_OPAQUE].strips_size, rd.groups[powervr2_device::DISPLAY_LIST_TRANS].strips_size,
           rd.groups[powervr2_device::DISPLAY_LIST_PUNCH_THROUGH].strips_size, pvr->m_render.background);
    return 0;
}
