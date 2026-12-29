// aw_pkg.sv: where the system keeps its memories in DDR3 (64-bit word addresses in the window at byte 0x20000000; see
// aw_bus.sv for the CPU's address map), and the mapping the DMA engines use for a physical address.
// The game image (tools/aw_rom/mkgame.py) is loaded at byte 0x24000000 in one piece: its header, the BIOS, then the
// cartridge region (up to 320 MB). The machine's memories lie above it.
//
// With the NAOMI macro (the NAOMI core, docs/naomi.md) the memories are the NAOMI's: 32 MB main RAM, 16 MB video
// memory, 8 MB sound RAM, a 2 MB BIOS ROM and 32 KB backup SRAM; the image (tools/naomi_rom/mknaomi.py) is a header page
// (with the EEPROMs' first contents), the BIOS at byte 0x24100000 and the cartridge region from 0x24400000 (up to 284 MB).
package aw_pkg;
`ifdef NAOMI
	localparam bit NAOMI = 1'b1;
	localparam logic [25:0] HDR_BASE  = 26'h080_0000;   // byte 0x24000000: the header page ("NAO1", size; EEPROMs at +0x100)
	localparam logic [25:0] BIOS_BASE = 26'h082_0000;   // byte 0x24100000: the BIOS, 2 MB
	localparam logic [25:0] CART_BASE = 26'h088_0000;   // byte 0x24400000: the cartridge region (up to 284 MB)
	localparam logic [25:0] MAIN_BASE = 26'h2C0_0000;   // byte 0x36000000: main RAM, 32 MB
	localparam logic [25:0] VRAM_BASE = 26'h300_0000;   // byte 0x38000000: video memory, 16 MB (the 64-bit path's layout)
	localparam logic [25:0] SND_BASE  = 26'h320_0000;   // byte 0x39000000: sound RAM, 8 MB
	localparam logic [25:0] SRAM_BASE = 26'h330_0000;   // byte 0x39800000: backup SRAM, 32 KB
	localparam logic [25:0] ORAM_BASE = 26'h330_2000;   // byte 0x39810000: the operand cache's RAM half (CCR.ORA), 8 KB
	localparam logic [25:0] CRAM_BASE = 26'h330_4000;   // byte 0x39820000: the M2 ROM board's RAM (315-5881 source), 64 KB
	localparam logic [25:0] FB_BASE   = 26'h340_0000;   // byte 0x3A000000: the frame buffer
	localparam logic [25:0] TAF_BASE  = 26'h344_0000;   // byte 0x3A200000: the tile accelerator FIFO's ring, 1 MB (ta_fifo.sv)
	localparam logic [25:0] LIST_BASE = 26'h348_0000;   // byte 0x3A400000: the tile lists, four pictures (8 MB each)
	localparam logic [25:0] SNAP_BASE = 26'h388_0000;   // byte 0x3C400000: the renderer's copy of video memory, 16 MB (to 0x3D400000)
	localparam logic [25:0] FB2_BASE  = 26'h3A8_0000;   // byte 0x3D400000: the second frame buffer, 2 MB (480p: holly_pvr.sv)
	localparam int MAIN_W = 22;                       // 64-bit words of main RAM: address bits
	localparam int VRAM_W = 21;                         // of video memory
	localparam int SND_W  = 20;                         // of sound RAM
`else
	localparam bit NAOMI = 1'b0;
	localparam logic [25:0] HDR_BASE  = 26'h080_0000;   // byte 0x24000000: the image's header ("AWG1", key, size)
	localparam logic [25:0] BIOS_BASE = 26'h080_4000;   // byte 0x24020000: the BIOS, 128 KB
	localparam logic [25:0] CART_BASE = 26'h080_8000;   // byte 0x24040000: the cartridge region (up to 320 MB)
	localparam logic [25:0] MAIN_BASE = 26'h302_0000;   // byte 0x38100000: main RAM, 16 MB
	localparam logic [25:0] VRAM_BASE = 26'h322_0000;   // byte 0x39100000: video memory, 8 MB (the 64-bit path's layout)
	localparam logic [25:0] SND_BASE  = 26'h332_0000;   // byte 0x39900000: sound RAM, 2 MB
	localparam logic [25:0] SRAM_BASE = 26'h336_0000;   // byte 0x39B00000: backup SRAM, 128 KB
	localparam logic [25:0] FB_BASE   = 26'h340_0000;   // byte 0x3A000000: the frame buffer
	localparam logic [25:0] TAF_BASE  = 26'h344_0000;   // byte 0x3A200000: the tile accelerator FIFO's ring, 1 MB (ta_fifo.sv)
	localparam logic [25:0] LIST_BASE = 26'h348_0000;   // byte 0x3A400000: the tile lists, four pictures (8 MB each)
	localparam logic [25:0] SNAP_BASE = 26'h388_0000;   // byte 0x3C400000: the renderer's copy of video memory, 8 MB (vram_snap.sv)
	localparam logic [25:0] FB2_BASE  = 26'h398_0000;   // byte 0x3CC00000: the second frame buffer, 2 MB (480p: holly_pvr.sv)
	localparam int MAIN_W = 21;
	localparam int VRAM_W = 20;
	localparam int SND_W  = 18;
`endif

	// a DMA's address (physical, 32-byte aligned or not): main RAM, video memory over the 64-bit path, sound RAM;
	// {hit, DDR3 word}
	function automatic logic [26:0] ddr_map(input logic [28:0] a);
		case (a[28:26])
			3'd3: return {1'b1, MAIN_BASE + 26'(a[MAIN_W+2:3])};
			3'd1: return {!a[24], VRAM_BASE + 26'(a[VRAM_W+2:3])};
			3'd0: return {a[24:23] == 2'b01, SND_BASE + 26'(a[SND_W+2:3])};
			default: return '0;
		endcase
	endfunction
endpackage
