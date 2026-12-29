`ifdef AW_MAIN_SDRAM
`define AW_SDRAM_PINS
`endif
`ifdef AW_SND_SDRAM
`define AW_SDRAM_PINS
`endif
// tb_aw_top: aw_sys with plain ports, for tb_aw.cpp (the whole machine from the BIOS).
`default_nettype none
module tb_aw_top #(
	parameter logic [2:0] DDR_WOVR = 3'b000   // aw_sys.sv's ddr_wovr
) (
	input  logic        clk_cpu,
	input  logic        clk,
	input  logic        rst_mem,
	input  logic        rst,
	output logic        hdr_ok,
	input  logic [15:0] pad0, pad1, pad2, pad3,
	input  logic [3:0]  coin,
	input  logic        spg_fast,
	input  logic        p480,
	output logic        ce_pix, hblank,
	output logic [23:0] rgb,
	output logic        vblank,
	output logic        field,
	output logic signed [15:0] audio_l, audio_r,
	output logic [255:0] dbg,
	output logic        dbg_reg, dbg_reg_we,
	output logic [28:0] dbg_reg_addr,
	output logic [31:0] dbg_reg_wdata,
	output logic [39:0] dbg_ta,
	input  logic        ddr_busy,
	output logic [7:0]  ddr_burst,
	output logic [28:0] ddr_addr,
	input  logic [63:0] ddr_dout,
	input  logic        ddr_dout_ready,
	output logic        ddr_rd,
	output logic [63:0] ddr_din,
	output logic [7:0]  ddr_be,
	output logic        ddr_we
`ifdef NAOMI
	,
	output logic        mie_ch_v,       // the MIE firmware's log, the ROM board's protection channel used
	output logic [7:0]  mie_ch,
	output logic        cart_prot,
	output logic        dbg_ack,        // a register device answered (dbg_rdata: what a read got)
	output logic [31:0] dbg_rdata,
	output logic        dbg_gd_start,   // the G1 DMA: started (its registers, the ROM board's DMA offset), done
	output logic        dbg_gd_done,
	output logic [31:0] dbg_gdstar, dbg_gdlen, dbg_dmaoff,
	output logic [3:0]  dbg_irl
`endif
`ifdef AW_SDRAM_PINS
	,
	output logic [12:0] sd_a,
	output logic [1:0]  sd_ba,
	output logic [3:0]  sd_cmd,
	output logic [15:0] sd_dq_o,
	output logic        sd_dq_oe,
	input  logic [15:0] sd_dq_i
`endif
);
	logic [15:0] pads [0:3];
	assign pads[0] = pad0; assign pads[1] = pad1; assign pads[2] = pad2; assign pads[3] = pad3;
	aw_sys u_sys (.clk_cpu, .clk, .rst_mem, .rst, .hdr_ok, .pad(pads), .pad_present(4'b0011), .coin,
		.p240(1'b0), .p480, .swap(1'b0), .filt(1'b0), .flip(1'b0), .elastic(1'b0), .ta_late(1'b0), .ddr_wovr(DDR_WOVR), .spg_fast, .l2_dis(1'b0), .ce_pix, .hblank, .vblank, .hsync(), .vsync(), .field, .rgb,
		.audio_l, .audio_r, .audio_att(3'd0), .ld_we(1'b0), .ld_addr('0), .ld_data('0), .ld_be('0), .ld_busy(),
		.nv_clr(1'b0), .nv_dl(1'b0), .nv_wr(1'b0), .nv_ul(1'b0), .nv_addr('0), .nv_wdata('0), .nv_rdata(), .nv_stall(), .sram_wr(),
		.ddr_busy, .ddr_burst, .ddr_addr, .ddr_dout, .ddr_dout_ready, .ddr_rd, .ddr_din, .ddr_be, .ddr_we, .dbg, .dbg2(), .dbg_reg, .dbg_reg_we, .dbg_reg_addr,
		.dbg_reg_wdata, .dbg_ta
`ifdef AW_SDRAM_PINS
		, .sd_a, .sd_ba, .sd_cmd, .sd_dq_o, .sd_dq_oe, .sd_dq_i
`endif
		);
`ifdef NAOMI
	assign mie_ch_v = u_sys.mie_ch_v;
	assign mie_ch = u_sys.mie_ch;
	assign cart_prot = u_sys.cart_prot;
	assign dbg_ack = u_sys.r_ack;
	assign dbg_rdata = u_sys.r_rdata;
	assign dbg_gd_start = u_sys.gd_start;
	assign dbg_gd_done = u_sys.gd_done;
	assign dbg_gdstar = u_sys.gdstar;
	assign dbg_gdlen = u_sys.gdlen;
	assign dbg_dmaoff = {1'b0, u_sys.u_cart.dma_offset};
	assign dbg_irl = u_sys.irl;
`endif
endmodule
`default_nettype wire
