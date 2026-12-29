// tb_scan2_top.sv: the scan-out (rtl/aw2d_scanout.sv) and, for the 15 kHz modes, the one before the 480p mode
// (aw2d_scanout_ref: that file with the module renamed; run_scan2.sh makes it from git) on the same inputs, so
// tb_scan2.cpp can compare them clock by clock.
`default_nettype none
module tb_scan2_top (
	input  logic        clk,
	input  logic        rst,
	input  logic [24:0] fb_base,
	input  logic [24:0] ob_base,
	input  logic        p240, p480,
	input  logic [1:0]  pmask,
	input  logic        swap, filt, dpar, flip,
	input  logic        mem_busy, mem_rvalid,
	input  logic [63:0] mem_rdata,
	output logic        vbl_start, fld, flt, late, ce_spg, ce_pix, hblank, vblank, hsync, vsync, field,
	output logic [23:0] rgb,
	output logic        mem_rd,
	output logic [24:0] mem_addr,
	output logic        r_vbl_start, r_fld, r_flt, r_late, r_ce_pix, r_hblank, r_vblank, r_hsync, r_vsync, r_field,
	output logic [23:0] r_rgb,
	output logic        r_mem_rd,
	output logic [24:0] r_mem_addr
);
	aw2d_scanout u_new (
		.clk, .rst, .fb_base, .ob_base, .p240, .p480, .pmask, .swap, .filt, .dpar, .flip, .vbl_start, .fld, .flt, .late, .ce_spg,
		.ce_pix, .hblank, .vblank, .hsync, .vsync, .field, .rgb, .mem_rd, .mem_addr, .mem_burst(), .mem_busy, .mem_rvalid,
		.mem_rdata
	);
	aw2d_scanout_ref u_ref (
		.clk, .rst, .fb_base, .p240, .swap, .filt, .dpar, .flip, .vbl_start(r_vbl_start), .fld(r_fld), .flt(r_flt),
		.late(r_late), .ce_pix(r_ce_pix), .hblank(r_hblank), .vblank(r_vblank), .hsync(r_hsync), .vsync(r_vsync),
		.field(r_field), .rgb(r_rgb), .mem_rd(r_mem_rd), .mem_addr(r_mem_addr), .mem_burst(), .mem_busy, .mem_rvalid,
		.mem_rdata
	);
endmodule
`default_nettype wire
