// cpu_bridge.sv: the SH-4 (rtl/sh4/sh4_cpu.sv) on its own clock, joined to the system's clock. The CPU's bus (IBus_1, one
// transaction at a time: a single access answered once, a line read answered by 8 beats, a line write of 8 beats
// answered once) crosses in two dual-clock FIFOs: requests (write, size, line, address, data, strobes) one way, answers
// (32-bit read data) the other. The system side (aw_bus.sv) takes the requests in order and pushes one answer per single
// access and line write, eight per line read; the CPU is answered for its writes on its own side (posted, below).
// Between the CPU and this sits the second-level cache (sh4_l2.sv). Another master's write to main RAM (inv, at DDR3
// word inv_word) goes to it as a token in the answer FIFO, in order with the answers: the line's index, or "the whole
// cache" when more than four lines wait. The write's word is registered first (it comes from the DDR3 arbiter's
// choice, at the end of the system clock's longest paths); a token goes in the clock after that, ahead of any answer:
// the answers (aw_bus pushes them without looking, at most 16 outstanding) wait in a queue of their own on the system's
// side while a token is on its way or goes or the FIFO is full, so an answer made after a write never passes that
// write's token.
//
// The side signals:
//   - Holly's interrupt level (4 bits): two flip-flops, then taken only when two samples agree, so the CPU never sees a
//     level between two (IRL 15 -> 9 passing 11 would be another interrupt);
//   - DMAC channel 2's registers (SAR2, DMATCR2, CHCR2, DMAOR) to the system: two flip-flops; they are written before
//     SB_C2DST, which comes through the request FIFO after them;
//   - the CH2 engine's done back: a toggle, the length held by the system until the next;
//   - port A (the ID chip): two flip-flops each way;
//   - the timer's Pphi tick (50 MHz) made on the CPU's clock from a phase accumulator (PCLK_NUM, or pclk_num, / PCLK_DEN of its
//     clocks are ticks);
//   - the CPU's reset: the system's, or SB_SFRES, held a few clocks on the CPU's side.
`default_nettype none
module cpu_bridge #(
	parameter int PCLK_NUM = 50,        // Pphi / the CPU's clock, as a fraction
	parameter int PCLK_DEN = 72,
	parameter bit PCLK_RT = 1'b0,       // the numerator from pclk_num (the CPU's clock set at run time: cpu_clk.sv)
	parameter logic [25:0] MAIN_BASE = 26'h300_0000,    // main RAM's first DDR3 word (aw_bus.sv)
	parameter int TQ_MAX = 4            // tokens that may wait (4 at most; the bench tries fewer)
) (
	// the CPU's side
	input  logic        clk_cpu,
	input  logic [8:0]  pclk_num,       // (PCLK_RT; another clock's, steady while the CPU is held in reset)
	output logic        rst_cpu_n,      // to sh4_cpu
	output logic        rst_sys_c,      // the system's reset on this clock
	IBus_1.slave        B,
	output logic        rsp_pair,       // the answer at B is two longwords (sh4_l2.sv takes both)
	output logic [31:0] rsp_data2,
	output logic        tok_valid,      // a token at the answers' head (sh4_l2.sv)
	output logic        tok_all,
	output logic [11:0] tok_idx,
	input  logic        tok_take,
	output logic        pclk_tick,
	output logic [3:0]  irl_cpu,
	input  logic [31:0] sar2_cpu, dmatcr2_cpu, chcr2_cpu, dmaor_cpu,
	output logic        ch2_done_cpu,
	output logic [31:0] ch2_len_cpu,
	input  logic [15:0] pdtra_cpu,
	output logic [15:0] pdtra_in_cpu,

	// the system's side
	input  logic        clk,
	input  logic        rst,            // the system's reset (both FIFOs and the CPU)
	input  logic        cpu_rst,        // the CPU alone (SB_SFRES, the core's own reset)
	output logic        q_valid,        // the request at the head
	input  logic        q_take,
	output logic        q_write,
	output logic        q_burst,
	output logic [1:0]  q_size,
	output logic [28:0] q_addr,
	output logic [31:0] q_wdata,
	output logic [3:0]  q_wstrb,
	input  logic        a_push,         // an answer
	input  logic [31:0] a_data,
	input  logic        a_pair,         // ... of two longwords (a line read ahead: a DDR3 beat as it is)
	input  logic [31:0] a_data2,        // the second
	output logic        a_full,
	output logic        a_slow,         // the answers' queue is half full: no more of a read-ahead's answers for now
	input  logic        inv,            // another master wrote DDR3 word inv_word this clock
	input  logic [25:0] inv_word,
	input  logic [3:0]  irl,
	output logic [31:0] sar2, dmatcr2, chcr2, dmaor,
	input  logic        ch2_done,
	input  logic [31:0] ch2_len,
	output logic [15:0] pdtra,
	input  logic [15:0] pdtra_in
);
	// ---------------------------------------------------------------- resets
	logic [2:0] rs_c;
	logic       rst_c;                  // the FIFOs' CPU-side reset (the system's)
	logic [3:0] rcpu;
	always_ff @(posedge clk_cpu)
	begin
		rs_c <= {rs_c[1:0], rst};
		rst_c <= rs_c[2];
	end
	logic hold_c;                       // the CPU's reset, stretched on the system's side
	logic [3:0] hold_n;
	always_ff @(posedge clk)
		if (rst || cpu_rst) hold_n <= 4'd15;
		else if (hold_n != 4'd0) hold_n <= hold_n - 4'd1;
	assign hold_c = rst || cpu_rst || hold_n != 4'd0;
	logic [2:0] hs_c;
	always_ff @(posedge clk_cpu)
	begin
		hs_c <= {hs_c[1:0], hold_c};
		rcpu <= {rcpu[2:0], !hs_c[2]};
	end
	assign rst_cpu_n = rcpu[3] && rcpu[0];
	assign rst_sys_c = rst_c;

	// ---------------------------------------------------------------- the bus
	localparam int QW = 1 + 1 + 2 + 29 + 32 + 4;
	logic q_empty, q_full;
	logic [5:0] drop;                   // the system's answers still to come for posted writes (below)
	wire  posted_max = drop >= 6'd8;    // as many as allowed
	wire  req_take = B.req_valid && B.req_ready;
	logic [QW-1:0] q_head;
	afifo #(.W(QW), .AW(4)) u_req (
		.wclk(clk_cpu), .wrst(rst_c), .we(req_take), .wd({B.req_write, B.req_burst, B.req_size, B.req_addr[28:0],
		B.req_wdata, B.req_wstrb}), .wfull(q_full),
		.rclk(clk), .rrst(rst), .re(q_take), .rd(q_head), .rempty(q_empty));
	// at most 8 posted writes' answers outstanding (below): with a read's 8 the answer FIFO never holds more than 16
	// of its 32, which aw_bus relies on (it pushes answers without looking at a_full)
	assign B.req_ready = !q_full && !posted_max;
	assign q_valid = !q_empty;
	assign {q_write, q_burst, q_size, q_addr, q_wdata, q_wstrb} = q_head;

	// Writes are posted: a single write, or a line write's eighth beat, is answered here on the CPU's side as soon as it
	// is in the request FIFO, and the system's answer to it, which comes later and in order, is dropped. Reads still
	// wait for theirs; everything reaches the system in the order the CPU issued it, so a read sees every write before
	// it. The CPU (sh4_cache.sv's bus FSM) has one transaction out at a time and raises rsp_ready only while waiting,
	// so a read's answer can only be at the FIFO's head once the posted writes' answers before it are gone.
	logic       a_empty;
	logic [65:0] a_head;                // {token, two longwords, the second, the first}
	wire        a_tok = !a_empty && a_head[65];
	// the tokens' queue on the system's side: four lines, one already waiting is not put in again
	logic [11:0] tq [0:3];
	logic [2:0]  tqn;
	logic        tq_all;
	// the answers' queue (single clock): aw_bus's pushes, straight on when it is empty and nothing is in the way
	(* ramstyle = "MLAB, no_rw_check" *) logic [64:0] af [0:31];
	logic [5:0]  af_w, af_r;
	wire         af_empty = af_w == af_r;
	logic        inv_q;
	logic [25:0] inv_word_q;
	always_ff @(posedge clk) begin inv_q <= inv && !rst; inv_word_q <= inv_word; end
	wire  [25:0] inv_d = inv_word_q - MAIN_BASE;
`ifdef NAOMI
	wire         inv_m = inv_q && (inv_d[25:22] == 4'd0);   // main RAM's 32 MB
`else
	wire         inv_m = inv_q && (inv_d[25:21] == 5'd0);
`endif
	wire  [11:0] inv_i = inv_d[13:2];
	wire         t_push = !a_full && (tq_all || tqn != 3'd0);
	wire         a_direct = a_push && af_empty && !t_push && !a_full && !inv_m;
	wire         af_pop = !af_empty && !t_push && !a_full && !inv_m;
	assign a_slow = (af_w - af_r) >= 6'd16;
	always_ff @(posedge clk)
	begin
		if (a_push && !a_direct) begin af[af_w[4:0]] <= {a_pair, a_data2, a_data}; af_w <= af_w + 6'd1; end
		if (af_pop) af_r <= af_r + 6'd1;
		if (rst) begin af_w <= 6'd0; af_r <= 6'd0; end
	end
	always_ff @(posedge clk)
	begin
		logic [2:0] nn;
		logic dup;
		nn = tqn;
		if (t_push)
		begin
			if (tq_all) tq_all <= 1'b0;
			else
			begin
				tq[0] <= tq[1]; tq[1] <= tq[2]; tq[2] <= tq[3];
				nn = nn - 3'd1;
			end
		end
		if (inv_m)
		begin
			dup = 1'b0;
			for (int i = 0; i < 4; i++) if (3'(i) < tqn && tq[i] == inv_i && !(t_push && !tq_all && i == 0)) dup = 1'b1;
			if (tq_all && !t_push) ;                            // the whole cache goes anyway
			else if (!dup)
			begin
				if (nn == 3'(TQ_MAX)) begin tq_all <= 1'b1; nn = 3'd0; end
				else begin tq[nn[1:0]] <= inv_i; nn = nn + 3'd1; end
			end
		end
		tqn <= nn;
		if (rst) begin tqn <= 3'd0; tq_all <= 1'b0; end
	end
	logic [2:0] wbeat;                  // beats of a line write taken
	logic       lcl;                    // a write's answer owed to the CPU from here
	wire        wr_end = req_take && B.req_write && (!B.req_burst || wbeat == 3'd7);
	wire        a_drop = !a_empty && !a_tok && drop != 6'd0;
	wire        a_re = a_drop || (a_tok && tok_take) || (!a_empty && !a_tok && !lcl && B.rsp_ready);
	assign tok_valid = a_tok;
	assign tok_all = a_head[12];
	assign tok_idx = a_head[11:0];
	afifo #(.W(66), .AW(5)) u_ans (
		.wclk(clk), .wrst(rst), .we(t_push || a_direct || af_pop),
		.wd(t_push ? {1'b1, 33'd0, 19'd0, tq_all, tq[0]} : {1'b0, a_direct ? {a_pair, a_data2, a_data} : af[af_r[4:0]]}),
		.wfull(a_full), .wlevel(),
		.rclk(clk_cpu), .rrst(rst_c), .re(a_re), .rd(a_head), .rempty(a_empty));
	always_ff @(posedge clk_cpu)
	begin
		if (req_take && B.req_write && B.req_burst) wbeat <= wbeat + 3'd1;
		lcl <= wr_end || (lcl && !B.rsp_ready);
		drop <= drop + {5'd0, wr_end} - {5'd0, a_drop};
		if (!rst_cpu_n) begin wbeat <= 3'd0; lcl <= 1'b0; end   // the CPU alone: its answers still come and are dropped
		if (rst_c) begin wbeat <= 3'd0; lcl <= 1'b0; drop <= 6'd0; end
	end
	assign B.rsp_valid = lcl || (drop == 6'd0 && !a_empty && !a_tok);
	assign B.rsp_rdata = lcl ? 32'd0 : a_head[31:0];
	assign rsp_pair = !lcl && a_head[64];
	assign rsp_data2 = a_head[63:32];
	assign B.rsp_fault = 1'b0;

	// ---------------------------------------------------------------- side signals
	// the interrupt level: taken when two synchronized samples agree
	logic [3:0] irl_s1, irl_s2, irl_s3;
	always_ff @(posedge clk_cpu)
	begin
		irl_s1 <= irl; irl_s2 <= irl_s1; irl_s3 <= irl_s2;
		if (irl_s2 == irl_s3) irl_cpu <= irl_s3;
		if (rst_c) irl_cpu <= 4'd15;
	end

	// DMAC channel 2 to the system
	logic [127:0] d_s1, d_s2;
	always_ff @(posedge clk)
	begin
		d_s1 <= {sar2_cpu, dmatcr2_cpu, chcr2_cpu, dmaor_cpu};
		d_s2 <= d_s1;
	end
	assign {sar2, dmatcr2, chcr2, dmaor} = d_s2;

	// the CH2 engine's done back: a toggle; the length is held by the system from its done on
	logic d_tog;
	logic [31:0] len_h;
	always_ff @(posedge clk)
	begin
		if (ch2_done) begin d_tog <= !d_tog; len_h <= ch2_len; end
		if (rst) d_tog <= 1'b0;
	end
	logic [3:0] dt_c;
	always_ff @(posedge clk_cpu)
	begin
		dt_c <= {dt_c[2:0], d_tog};
		ch2_done_cpu <= dt_c[2] != dt_c[3];
		if (dt_c[2] != dt_c[3]) ch2_len_cpu <= len_h;
		if (rst_c) begin dt_c <= '0; ch2_done_cpu <= 1'b0; end
	end

	// port A
	logic [15:0] pa_s1, pb_s1;
	always_ff @(posedge clk) begin pa_s1 <= pdtra_cpu; pdtra <= pa_s1; end
	always_ff @(posedge clk_cpu) begin pb_s1 <= pdtra_in; pdtra_in_cpu <= pb_s1; end

	// Pphi
	logic [9:0] ph;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) logic [8:0] pclk_s1;
	logic [8:0] pclk_s2;
	always_ff @(posedge clk_cpu) begin pclk_s1 <= pclk_num; pclk_s2 <= pclk_s1; end
	wire  [9:0] pn = PCLK_RT ? {1'b0, pclk_s2} : 10'(PCLK_NUM);
	always_ff @(posedge clk_cpu)
	begin
		if (ph + pn >= 10'(PCLK_DEN)) begin ph <= ph + pn - 10'(PCLK_DEN); pclk_tick <= 1'b1; end
		else begin ph <= ph + pn; pclk_tick <= 1'b0; end
		if (rst_c) begin ph <= '0; pclk_tick <= 1'b0; end
	end
endmodule
`default_nettype wire
