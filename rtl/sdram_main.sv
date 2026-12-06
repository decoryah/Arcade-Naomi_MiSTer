// sdram_main.sv: main RAM (16 MB) in the MiSTer's SDRAM module (16 bits wide, 4 banks, 13-bit rows, 9-bit columns or
// more: the first 16 MB of any of the modules), on the system's clock (81 MHz), for its masters (the CPU's bus and the
// DMA engines that read or write main RAM). Ports as aw2d_ddrarb.sv's masters: 64-bit beats at a 64-bit word address
// (main RAM's word, 0 to 2M-1), a burst of p_burst beats; a read is taken (p_rd while p_busy is low) and its beats come
// back in order on p_rvalid/p_rdata; a write's beats are taken one at a time (p_we while p_busy is low), the address with
// the first. With p_wrap a read's first four beats wrap within their 32-byte line (the beat asked for first, for the
// CPU's line reads) and any after them are the following lines' in order.
//
// The chip: CAS latency 2, bursts of 4 halfwords (a beat each READ or WRITE, the next issued four clocks later, so the
// data bus stays busy within a row), sequential. Rows are left open (one per bank) until another row of the bank is
// wanted or the refresh closes them all: a beat is at most PRECHARGE, ACTIVE, READ/WRITE. A beat's word w maps to bank
// w[8:7], row w[20:9], column {w[6:0], 00}: a row is 1 KB, and the banks take turns every 1 KB.
// Byte masks: the MiSTer boards' convention, DQML/DQMH driven from A11/A12 (the top level), so A12:A11 carry the
// halfword's mask through a write's four data clocks and are 0 otherwise, except with an ACTIVE's row: that is never
// issued while a write's data are on the bus or a read's are on their way (DQM masks a read's data two clocks on).
// The chip's clock is this clock inverted (the top level's altddio_out): commands and write data have half a clock to
// set up. A read's halfwords are taken RDCAP clock edges after its READ command was (3 at 81 MHz: CAS latency 2, half a
// clock, and the board's and pins' delays).
`default_nettype none
module sdram_main #(
	parameter int NP        = 5,        // ports, 0 the first served
	parameter int RDCAP     = 3,
	parameter int T_RCD     = 2,        // clocks (12.3 ns at 81 MHz)
	parameter int T_RP      = 2,
	parameter int T_RC      = 6,
	parameter int T_RAS     = 4,
	parameter int T_WR      = 2,
	parameter int T_RFC     = 7,
	parameter int T_MRD     = 2,
	parameter int RD2WR     = 7,        // a READ command to the next WRITE command: the read's data off the bus
	parameter int REF_INT   = 600,      // clocks from one refresh to the next (8192 in 64 ms: 632 at 81 MHz)
	parameter int INIT_WAIT = 20000     // clocks after reset before the first command (over 100 us)
) (
	input  logic                 clk,
	input  logic                 rst,

	input  logic [NP-1:0]        p_rd,
	input  logic [NP-1:0]        p_we,
	input  logic [NP-1:0]        p_wrap,
	input  logic [NP-1:0][20:0]  p_addr,
	input  logic [NP-1:0][7:0]   p_burst,
	input  logic [NP-1:0][63:0]  p_wdata,
	input  logic [NP-1:0][7:0]   p_be,
	output logic [NP-1:0]        p_busy,
	output logic [NP-1:0]        p_rvalid,
	output logic [63:0]          p_rdata,
	input  logic [NP-1:0]        p_flush,       // the master is held in reset: a write burst of its is ended with beats
	                                            // that write nothing (as aw2d_ddrarb.sv does)
	output logic [NP-1:0]        p_quiet,       // nothing of the master's in flight (no transaction, no read data to come)
	output logic                 w_ev,          // a write beat taken (it is written before any later transaction): its
	                                            // word and port, for the CPU's second-level cache
	output logic [20:0]          w_word,
	output logic [NP-1:0]        w_port,
	output logic                 ready,         // initialised

	output logic [12:0]          sd_a,
	output logic [1:0]           sd_ba,
	output logic [3:0]           sd_cmd,        // {nCS, nRAS, nCAS, nWE}
	output logic [15:0]          sd_dq_o,
	output logic                 sd_dq_oe,
	input  logic [15:0]          sd_dq_i
);
	localparam logic [3:0] C_NOP = 4'b0111, C_ACT = 4'b0011, C_RD = 4'b0101, C_WR = 4'b0100, C_PRE = 4'b0010,
	                       C_REF = 4'b0001, C_MRS = 4'b0000;
	// write burst = programmed, CAS latency 2, sequential, burst of 4
	localparam logic [12:0] MODE = 13'b000_0_00_010_0_010;
	localparam int PW = (NP > 1) ? $clog2(NP) : 1;

	typedef enum logic [3:0] { S_RST, S_IPRE, S_IREF, S_IMRS, S_IDLE, S_REFP, S_REF, S_RFW, S_XFER } st_t;
	st_t st;
	logic [14:0] wc;                    // a wait's clocks left
	logic [3:0]  irefs;                 // initialisation's refreshes left
	logic [9:0]  ref_c;
	logic        ref_due;

	// the banks
	logic [3:0]       open;
	logic [3:0][12:0] orow;
	logic [3:0][3:0]  act_c, pre_c, wr_c;   // clocks since its ACTIVE, PRECHARGE, WRITE (saturating at 15): in a clock
	                                    // they read one less than the distance to a command decided in it
	logic [2:0]  cad;                   // clocks since the last READ or WRITE (the data bus's cadence; saturating)
	logic [3:0]  rds;                   // clocks since the last READ (saturating)

	// the transaction
	logic [PW-1:0] x_port;
	logic          x_write, x_wrap;
	logic [20:0]   x_base;
	logic [7:0]    x_n, x_i, x_tk;      // beats, issued, taken (a write's)
	logic          wb_v;                // a write beat taken, not yet issued
	logic [63:0]   wb_d;
	logic [7:0]    wb_be;

	// a write's data clocks
	logic [1:0]    wph;                 // halfwords still to drive
	logic [47:0]   wsh;                 // their data
	logic [5:0]    wsm;                 // their masks

	// a read's halfwords on their way: a token per READ, its port
	localparam int TL = RDCAP + 4;
	logic [TL-1:0]         tk_v;
	logic [TL-1:0][PW-1:0] tk_p;
	logic [15:0]           dq_r;        // the pins' input register
	logic [2:0][15:0]      hw;

	// this beat's word: a register, stepped as a beat is issued (an adder in front of the pins' registers missed 81 MHz)
	logic [20:0] bw;
	wire  [7:0]  ni = x_i + 8'd1;
	wire  [20:0] bw_next = !x_wrap ? bw + 21'd1 :
	                       (ni < 8'd4) ? {bw[20:2], bw[1:0] + 2'd1} :
	                       (ni == 8'd4) ? {x_base[20:2] + 19'd1, 2'b00} : bw + 21'd1;
	wire  [1:0]  bk  = bw[8:7];
	wire  [12:0] row = {1'b0, bw[20:9]};
	wire  [8:0]  col = {bw[6:0], 2'b00};
	wire         hit = open[bk] && orow[bk] == row;

	// the banks a PRECHARGE ALL may close now (every open one past its tRAS and its write recovery)
	logic all_pre_ok;
	always_comb
	begin
		all_pre_ok = (cad >= 3'd3) && (wph == 2'd0);
		for (int b = 0; b < 4; b++)
			if (open[b] && (act_c[b] < 4'(T_RAS - 1) || wr_c[b] < 4'(2 + T_WR))) all_pre_ok = 1'b0;
	end

	// the port served next when idle: the first asking
	logic [PW-1:0] g_port;
	logic          g_any;
	always_comb
	begin
		g_port = '0; g_any = 1'b0;
		for (int i = NP - 1; i >= 0; i--)
			if (p_rd[i] || p_we[i]) begin g_port = PW'(i); g_any = 1'b1; end
	end
	wire start = (st == S_IDLE) && !ref_due && g_any;
	// a write beat taken this clock (the transaction's first, or the next while the buffer is free or being issued)
	logic issue_wr, take_wb;
	assign take_wb = (st == S_XFER) && x_write && (x_tk != x_n) && (!wb_v || issue_wr) && (p_we[x_port] || p_flush[x_port]);
	always_comb
		for (int i = 0; i < NP; i++)
		begin
			p_quiet[i] = !((st == S_XFER) && x_port == PW'(i));
			for (int t = 0; t < TL; t++) if (tk_v[t] && tk_p[t] == PW'(i)) p_quiet[i] = 1'b0;
		end
	always_comb
	begin
		p_busy = '1;
		if (start) p_busy[g_port] = 1'b0;
		else if ((st == S_XFER) && x_write && (x_tk != x_n) && (!wb_v || issue_wr)) p_busy[x_port] = 1'b0;
	end

	// what this clock's command can be
	wire can_rw  = (st == S_XFER) && (x_i != x_n) && hit && (act_c[bk] >= 4'(T_RCD - 1)) && (cad >= 3'd3) &&
	               (!x_write || (wb_v && rds >= 4'(RD2WR - 1)));
	assign issue_wr = can_rw && x_write;
	wire can_pre = (st == S_XFER) && (x_i != x_n) && open[bk] && !hit && (act_c[bk] >= 4'(T_RAS - 1)) &&
	               (wr_c[bk] >= 4'(2 + T_WR)) && (cad >= 3'd3);
	wire can_act = (st == S_XFER) && (x_i != x_n) && !open[bk] && (pre_c[bk] >= 4'(T_RP - 1)) &&
	               (act_c[bk] >= 4'(T_RC - 1)) && (wph == 2'd0) && (row[12:11] == 2'd0 || tk_v == '0);

	always_ff @(posedge clk)
	begin
		// defaults: a NOP; the write data's next halfword and its mask on A12:A11
		sd_cmd <= C_NOP;
		sd_a <= '0;
		sd_ba <= '0;
		w_ev <= 1'b0;
		p_rvalid <= '0;
		if (wph != 2'd0)
		begin
			sd_dq_o <= wsh[15:0];
			sd_a[12:11] <= wsm[1:0];
			wsh <= {16'd0, wsh[47:16]};
			wsm <= {2'd0, wsm[5:2]};
			wph <= wph - 2'd1;
		end
		else sd_dq_oe <= 1'b0;

		// counters
		for (int b = 0; b < 4; b++)
		begin
			if (act_c[b] != 4'hF) act_c[b] <= act_c[b] + 4'd1;
			if (pre_c[b] != 4'hF) pre_c[b] <= pre_c[b] + 4'd1;
			if (wr_c[b] != 4'hF)  wr_c[b]  <= wr_c[b] + 4'd1;
		end
		if (cad != 3'd7) cad <= cad + 3'd1;
		if (rds != 4'hF) rds <= rds + 4'd1;
		if (wc != 15'd0) wc <= wc - 15'd1;
		if (ref_c == 10'd0) begin ref_c <= 10'(REF_INT - 1); ref_due <= 1'b1; end
		else ref_c <= ref_c - 10'd1;

		// a read's halfwords
		dq_r <= sd_dq_i;
		tk_v <= {tk_v[TL-2:0], 1'b0};
		tk_p <= {tk_p[TL-2:0], PW'(0)};
		for (int j = 0; j < 3; j++) if (tk_v[RDCAP + j]) hw[j] <= dq_r;
		if (tk_v[RDCAP + 3])
		begin
			p_rdata <= {dq_r, hw[2], hw[1], hw[0]};
			p_rvalid[tk_p[RDCAP + 3]] <= 1'b1;
		end

		// a write beat taken
		if (take_wb)
		begin
			wb_v <= 1'b1;
			wb_d <= p_wdata[x_port];
			wb_be <= p_flush[x_port] ? 8'h00 : p_be[x_port];
			x_tk <= x_tk + 8'd1;
			w_ev <= !p_flush[x_port];
			w_word <= x_base + {13'd0, x_tk};
			w_port <= '0;
			w_port[x_port] <= 1'b1;
		end
		else if (issue_wr) wb_v <= 1'b0;

		case (st)
			S_RST:      // the chip's power-up wait, NOPs
				if (wc == 15'd0) begin sd_cmd <= C_PRE; sd_a[10] <= 1'b1; wc <= 15'(T_RP - 1); st <= S_IPRE; end
			S_IPRE:
				if (wc == 15'd0) begin sd_cmd <= C_REF; wc <= 15'(T_RFC - 1); irefs <= 4'd7; st <= S_IREF; end
			S_IREF:
				if (wc == 15'd0)
				begin
					if (irefs != 4'd0) begin sd_cmd <= C_REF; wc <= 15'(T_RFC - 1); irefs <= irefs - 4'd1; end
					else begin sd_cmd <= C_MRS; sd_a <= MODE; wc <= 15'(T_MRD - 1); st <= S_IMRS; end
				end
			S_IMRS:
				if (wc == 15'd0) begin ready <= 1'b1; ref_due <= 1'b0; ref_c <= 10'(REF_INT - 1); st <= S_IDLE; end
			S_IDLE:
				if (ref_due) st <= S_REFP;
				else if (start)
				begin
					x_port <= g_port;
					x_write <= p_we[g_port];
					x_wrap <= p_wrap[g_port] && !p_we[g_port];
					x_base <= p_addr[g_port];
					bw <= p_addr[g_port];
					x_n <= p_burst[g_port];
					x_i <= 8'd0;
					x_tk <= 8'd0;
					if (p_we[g_port])
					begin
						wb_v <= 1'b1;
						wb_d <= p_wdata[g_port];
						wb_be <= p_be[g_port];
						x_tk <= 8'd1;
						w_ev <= 1'b1;
						w_word <= p_addr[g_port];
						w_port <= '0;
						w_port[g_port] <= 1'b1;
					end
					st <= S_XFER;
				end
			S_REFP:     // every bank closed (PRECHARGE ALL), then a refresh
				if (all_pre_ok)
				begin
					sd_cmd <= C_PRE; sd_a[10] <= 1'b1;
					open <= '0;
					for (int b = 0; b < 4; b++) pre_c[b] <= 4'd0;
					wc <= 15'(T_RP - 1); ref_due <= 1'b0;
					st <= S_REF;
				end
			S_REF:
				if (wc == 15'd0) begin sd_cmd <= C_REF; wc <= 15'(T_RFC - 1); st <= S_RFW; end
			S_RFW:
				if (wc == 15'd0) st <= S_IDLE;
			S_XFER:
				if (x_i == x_n) st <= S_IDLE;
				else if (can_rw)
				begin
					sd_cmd <= x_write ? C_WR : C_RD;
					sd_ba <= bk;
					sd_a[8:0] <= col;
					cad <= 3'd0;
					x_i <= ni;
					bw <= bw_next;
					if (x_write)
					begin
						// the first halfword now, the other three in the next clocks
						sd_dq_o <= wb_d[15:0];
						sd_dq_oe <= 1'b1;
						sd_a[12:11] <= ~wb_be[1:0];
						wsh <= wb_d[63:16];
						wsm <= ~wb_be[7:2];
						wph <= 2'd3;
						wr_c[bk] <= 4'd0;
					end
					else
					begin
						rds <= 4'd0;
						tk_v[0] <= 1'b1;
						tk_p[0] <= x_port;
					end
				end
				else if (can_pre)
				begin
					sd_cmd <= C_PRE; sd_ba <= bk;
					open[bk] <= 1'b0; pre_c[bk] <= 4'd0;
				end
				else if (can_act)
				begin
					sd_cmd <= C_ACT; sd_ba <= bk; sd_a <= row;
					open[bk] <= 1'b1; orow[bk] <= row; act_c[bk] <= 4'd0;
				end
			default: st <= S_RST;
		endcase

		if (rst)
		begin
			st <= S_RST; wc <= 15'(INIT_WAIT); ready <= 1'b0; ref_due <= 1'b0; ref_c <= 10'(REF_INT - 1);
			open <= '0; wph <= 2'd0; sd_dq_oe <= 1'b0; wb_v <= 1'b0; tk_v <= '0; p_rvalid <= '0;
			cad <= 3'd7; rds <= 4'hF; sd_cmd <= C_NOP; sd_a <= '0;
			for (int b = 0; b < 4; b++) begin act_c[b] <= 4'hF; pre_c[b] <= 4'hF; wr_c[b] <= 4'hF; end
		end
	end
endmodule
`default_nettype wire
