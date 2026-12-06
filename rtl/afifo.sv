// afifo.sv: a dual-clock FIFO (2**AW entries of W bits): binary and Gray pointers, each side seeing the other's Gray
// pointer through two flip-flops. Show-ahead: rd is the head while !rempty (read asynchronously from the memory, which
// fits an MLAB). Both resets are to be raised together.
`default_nettype none
module afifo #(
	parameter int W = 32,
	parameter int AW = 4
) (
	input  logic         wclk,
	input  logic         wrst,
	input  logic         we,
	input  logic [W-1:0] wd,
	output logic         wfull,
	output logic [AW:0]  wlevel,        // entries held, as the write side sees it (never less than there are)

	input  logic         rclk,
	input  logic         rrst,
	input  logic         re,
	output logic [W-1:0] rd,
	output logic         rempty
);
	(* ramstyle = "MLAB, no_rw_check" *) logic [W-1:0] m [0:(1 << AW) - 1];
	logic [AW:0] wb, wg, rb, rg;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) logic [AW:0] rg_w1, rg_w2;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) logic [AW:0] wg_r1, wg_r2;

	wire [AW:0] wb_n = wb + (AW+1)'(we && !wfull);
	wire [AW:0] rb_n = rb + (AW+1)'(re && !rempty);

	always_ff @(posedge wclk)
	begin
		if (we && !wfull) m[wb[AW-1:0]] <= wd;
		wb <= wb_n;
		wg <= wb_n ^ (wb_n >> 1);
		rg_w1 <= rg; rg_w2 <= rg_w1;
		if (wrst) begin wb <= '0; wg <= '0; rg_w1 <= '0; rg_w2 <= '0; end
	end
	assign wfull = (wg == {~rg_w2[AW:AW-1], rg_w2[AW-2:0]});
	logic [AW:0] rb_w;                  // the read pointer here, from its Gray code
	always_comb
	begin
		rb_w[AW] = rg_w2[AW];
		for (int i = AW - 1; i >= 0; i--) rb_w[i] = rb_w[i + 1] ^ rg_w2[i];
	end
	assign wlevel = wb - rb_w;

	always_ff @(posedge rclk)
	begin
		rb <= rb_n;
		rg <= rb_n ^ (rb_n >> 1);
		wg_r1 <= wg; wg_r2 <= wg_r1;
		if (rrst) begin rb <= '0; rg <= '0; wg_r1 <= '0; wg_r2 <= '0; end
	end
	assign rempty = (rg == wg_r2);
	assign rd = m[rb[AW-1:0]];
endmodule
`default_nettype wire
