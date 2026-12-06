// tb_periph_top.sv: two sh4_periph side by side on the same inputs (tb_periph.cpp): the module as it is, and a
// reference (an earlier version renamed sh4_periph_ref by run_periph.sh). Plain ports for the C++ bench.
module tb_periph_top (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        req_valid,
	input  logic        req_write,
	input  logic [31:0] req_addr,
	input  logic [31:0] req_wdata,
	input  logic [3:0]  req_wstrb,
	input  logic        rsp_ready,
	input  logic        pclk_tick,
	input  logic [3:0]  irl,
	input  logic        ch2_done,
	input  logic [31:0] ch2_len,
	input  logic [15:0] pdtra_in,
	output logic [1:0]  req_ready,      // {reference, new}
	output logic [1:0]  rsp_valid,
	output logic [31:0] rsp_rdata [0:1],
	output logic [1:0]  int_valid,
	output logic [3:0]  int_level [0:1],
	output logic [11:0] int_code [0:1],
	output logic [31:0] sar2 [0:1],
	output logic [31:0] tcr2 [0:1],
	output logic [31:0] chcr2 [0:1],
	output logic [31:0] dmaor [0:1],
	output logic [15:0] pdtra [0:1],
	output logic [31:0] pctra [0:1],
	output logic [1:0]  tx_valid,
	output logic [7:0]  tx_data [0:1]
);
	IBus_1 b0 ();
	IBus_1 b1 ();
	always_comb begin
		b0.req_valid = req_valid; b0.req_write = req_write; b0.req_addr = req_addr; b0.req_wdata = req_wdata;
		b0.req_wstrb = req_wstrb; b0.rsp_ready = rsp_ready; b0.req_size = 2'd2; b0.req_burst = 1'b0; b0.req_lock = 1'b0;
		b0.req_dack = 1'b0; b0.req_dack_ch = 1'b0; b0.req_saddr = 1'b0; b0.req_pairs = 1'b0;
		b1.req_valid = req_valid; b1.req_write = req_write; b1.req_addr = req_addr; b1.req_wdata = req_wdata;
		b1.req_wstrb = req_wstrb; b1.rsp_ready = rsp_ready; b1.req_size = 2'd2; b1.req_burst = 1'b0; b1.req_lock = 1'b0;
		b1.req_dack = 1'b0; b1.req_dack_ch = 1'b0; b1.req_saddr = 1'b0; b1.req_pairs = 1'b0;
	end
	sh4_periph_ref u_ref (.i_RST_n(rst_n), .i_CLK(clk), .i_CEN(1'b1), .BUS(b0), .i_PCLK_TICK(pclk_tick), .i_IRL(irl),
		.o_INT_VALID(int_valid[1]), .o_INT_LEVEL(int_level[1]), .o_INT_CODE(int_code[1]), .o_DMAC_SAR2(sar2[1]),
		.o_DMAC_DMATCR2(tcr2[1]), .o_DMAC_CHCR2(chcr2[1]), .o_DMAC_DMAOR(dmaor[1]), .i_CH2_DONE(ch2_done),
		.i_CH2_LEN(ch2_len), .i_PDTRA_IN(pdtra_in), .o_PDTRA(pdtra[1]), .o_PCTRA(pctra[1]),
		.o_SCIF_TX_VALID(tx_valid[1]), .o_SCIF_TX_DATA(tx_data[1]));
	sh4_periph u_new (.i_RST_n(rst_n), .i_CLK(clk), .i_CEN(1'b1), .BUS(b1), .i_PCLK_TICK(pclk_tick), .i_IRL(irl),
		.o_INT_VALID(int_valid[0]), .o_INT_LEVEL(int_level[0]), .o_INT_CODE(int_code[0]), .o_DMAC_SAR2(sar2[0]),
		.o_DMAC_DMATCR2(tcr2[0]), .o_DMAC_CHCR2(chcr2[0]), .o_DMAC_DMAOR(dmaor[0]), .i_CH2_DONE(ch2_done),
		.i_CH2_LEN(ch2_len), .i_PDTRA_IN(pdtra_in), .o_PDTRA(pdtra[0]), .o_PCTRA(pctra[0]),
		.o_SCIF_TX_VALID(tx_valid[0]), .o_SCIF_TX_DATA(tx_data[0]));
	assign req_ready = {b0.req_ready, b1.req_ready};
	assign rsp_valid = {b0.rsp_valid, b1.rsp_valid};
	assign rsp_rdata[1] = b0.rsp_rdata;
	assign rsp_rdata[0] = b1.rsp_rdata;
endmodule
