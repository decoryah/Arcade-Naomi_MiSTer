// tb_fbw_top.sv: the frame buffer writer (rtl/aw2d_fbw.sv) and the one before the 480p marks (aw2d_fbw_ref: eec4491's,
// run_fbw.sh makes it from git) on the same inputs, so tb_fbw.cpp can compare them clock by clock with cmp = 0.
`default_nettype none
module tb_fbw_top (
	input  logic        clk,
	input  logic        rst,
	input  logic        cmp,
	input  logic        in_valid,
	input  logic [9:0]  in_x,
	input  logic [9:0]  in_row,
	input  logic [23:0] in_rgb,
	input  logic        mem_busy, mem_rvalid,
	input  logic [63:0] mem_rdata,
	output logic        ready, idle, mem_we, mem_rd,
	output logic [24:0] mem_addr,
	output logic [7:0]  mem_burst,
	output logic [63:0] mem_wdata,
	input  logic        r_mem_busy,
	output logic        r_ready, r_idle, r_mem_we,
	output logic [24:0] r_mem_addr,
	output logic [7:0]  r_mem_burst,
	output logic [63:0] r_mem_wdata
);
	aw2d_fbw u_new (
		.clk, .rst, .fb_base(25'h100000), .cmp, .in_valid, .in_x, .in_row, .in_rgb, .ready, .idle, .mem_we, .mem_rd,
		.mem_addr, .mem_burst, .mem_wdata, .mem_busy, .mem_rvalid, .mem_rdata
	);
	aw2d_fbw_ref u_ref (
		.clk, .rst, .fb_base(25'h100000), .in_valid, .in_x, .in_row, .in_rgb, .ready(r_ready), .idle(r_idle),
		.mem_we(r_mem_we), .mem_addr(r_mem_addr), .mem_burst(r_mem_burst), .mem_wdata(r_mem_wdata), .mem_busy(r_mem_busy)
	);
endmodule
`default_nettype wire
