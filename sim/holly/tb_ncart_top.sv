// tb_ncart_top: naomi_cart (the NAOMI's M2 ROM board) behind the DDR3 arbiter, for tb_ncart.cpp.
`default_nettype none
module tb_ncart_top (
	input  logic        clk,
	input  logic        rst,
	input  logic [31:0] key,
	input  logic [31:0] rom_size,
	input  logic        dimm,
	input  logic        r_req,
	input  logic        r_we,
	input  logic [7:0]  r_addr,
	input  logic [15:0] r_wdata,
	output logic        r_ack,
	output logic [31:0] r_rdata,
	input  logic        gd_start,
	input  logic [31:0] gdstar,
	input  logic [31:0] gdlen,
	output logic        gd_done,
	input  logic        ddr_busy,
	output logic [7:0]  ddr_burst,
	output logic [28:0] ddr_addr,
	input  logic [63:0] ddr_dout,
	input  logic        ddr_dout_ready,
	output logic        ddr_rd,
	output logic [63:0] ddr_din,
	output logic [7:0]  ddr_be,
	output logic        ddr_we
);
	logic m_rd, m_we, m_busy, m_rvalid;
	logic [25:0] m_addr;
	logic [7:0] m_burst, m_be;
	logic [63:0] m_wdata, m_rdata;
	naomi_cart u_cart (.clk, .rst, .rom_size, .key, .dimm, .r_req, .r_we, .r_addr, .r_wdata, .r_ack, .r_rdata,
		.id_ld_we(1'b0), .id_ld_a(8'd0), .id_ld_d(8'd0), .gd_start, .gdstar, .gdlen, .gd_done,
		.m_rd, .m_we, .m_addr, .m_burst, .m_wdata, .m_be, .m_snd, .m_soff, .m_busy, .m_rvalid, .m_rdata, .dbg_prot());
	// m_snd / m_soff (aw_sys.sv's sound RAM port for the cartridge) against the address test of the other ports
	logic m_snd;
	logic [aw_pkg::SND_W-1:0] m_soff;
	logic [25:0] so;
	assign so = m_addr - aw_pkg::SND_BASE;
	wire  sa = so[25:aw_pkg::SND_W] == '0;
	int   n_snd, n_oth, n_bad;
	always_ff @(posedge clk)
		if (!rst && (m_rd || m_we)) begin
			if (m_snd != sa || (sa && m_soff != so[aw_pkg::SND_W-1:0])) begin
				n_bad <= n_bad + 1;
				if (n_bad < 5) $display("SNDCHK bad: m_addr %h m_snd %b m_soff %h", m_addr, m_snd, m_soff);
			end
			if (sa) n_snd <= n_snd + 1; else n_oth <= n_oth + 1;
		end
	final $display("SNDCHK: %0d sound RAM cycles, %0d others, %0d disagree", n_snd, n_oth, n_bad);
	aw2d_ddrarb #(.N(1), .AW(26), .BASE(29'h400_0000)) u_arb (.clk, .rst, .flush(1'b0), .quiet(),
		.m_rd, .m_we, .m_addr, .m_burst, .m_wdata, .m_be, .m_busy, .m_rvalid, .m_rdata,
		.ddr_busy, .ddr_burst, .ddr_addr, .ddr_dout, .ddr_dout_ready, .ddr_rd, .ddr_din, .ddr_be, .ddr_we, .dbg());
endmodule
`default_nettype wire
