// tb_sdram_top: rtl/sdram_main.sv with three ports as plain signals, for tb_sdram.cpp (the chip: sim/common/sdram_model.h).
`default_nettype none
module tb_sdram_top (
	input  logic        clk,
	input  logic        rst,
	input  logic [2:0]  p_rd,
	input  logic [2:0]  p_we,
	input  logic [2:0]  p_wrap,
	input  logic [20:0] p_addr0, p_addr1, p_addr2,
	input  logic [7:0]  p_burst0, p_burst1, p_burst2,
	input  logic [63:0] p_wdata0, p_wdata1, p_wdata2,
	input  logic [7:0]  p_be0, p_be1, p_be2,
	output logic [2:0]  p_busy,
	output logic [2:0]  p_rvalid,
	output logic [63:0] p_rdata,
	output logic        w_ev,
	output logic [20:0] w_word,
	output logic        ready,
	output logic [12:0] sd_a,
	output logic [1:0]  sd_ba,
	output logic [3:0]  sd_cmd,
	output logic [15:0] sd_dq_o,
	output logic        sd_dq_oe,
	input  logic [15:0] sd_dq_i
);
	logic [2:0] w_port;
	sdram_main #(.NP(3), .INIT_WAIT(200)) u_sd (
		.clk, .rst, .p_rd, .p_we, .p_wrap,
		.p_addr({p_addr2, p_addr1, p_addr0}), .p_burst({p_burst2, p_burst1, p_burst0}),
		.p_wdata({p_wdata2, p_wdata1, p_wdata0}), .p_be({p_be2, p_be1, p_be0}),
		.p_busy, .p_rvalid, .p_rdata, .p_flush(3'b000), .p_quiet(), .w_ev, .w_word, .w_port, .ready,
		.sd_a, .sd_ba, .sd_cmd, .sd_dq_o, .sd_dq_oe, .sd_dq_i
	);
endmodule
`default_nettype wire
