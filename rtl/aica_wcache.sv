// aica_wcache.sv: the voices' wave reads, through a cache of 2,048 DDR3 words (16 KB): 64 sets of four ways, each way
// a line of eight words filled by one 8-beat burst, the ways replaced in turn (LW and SB set the line and the sets:
// 2^LW words a line, 2^SB sets). Up to four line reads in flight; the voices wait only for a line not in the cache.
//
// Why: with one-word reads in a 256-word direct-mapped cache, each miss a DDR3 round trip queued behind the sound
// CPU's own accesses (they shared one engine), a pass of the voices outlasted a sample in The Rumble Fish 2's demo
// fight, where the renderer keeps DDR3 busy: up to a third of the samples were left out (the music distorted; the
// audio build's log, 2026-12-02). Fifty voices reading forward collide in a direct-mapped cache; four ways nearly end
// that (`sim/aica/wcpol.cpp` on The Rumble Fish's fetches: 2.07 misses a sample before, 0.14 now; ticks lost with a
// 480-clock miss 16% before, 0.02% now, and 0.02% at 960 clocks too, where lines of four lose 0.14%). On the board the
// four-word lines (1,024 words) left 0.24% of The Rumble Fish 2's ticks lost in its demo fight, the old cache 8.4%.
//
// Sound RAM written by anyone (snd_wr, taken off the DDR3 port a clock after the write) empties the line it hits: the
// set's four tags are read again (a copy of them) and compared a clock later. A write to a line whose read is in
// flight (or waits to be issued) leaves that line empty when the read is in. A line becomes valid a clock after its
// last beat is written, so a lookup never reads a word in the clock it is written.
//
// The voices' side is aica_vstep's: rd_req held until rd_ack, a byte (rd_byte) or the aligned 16-bit word at rd_addr;
// a hit answers two clocks after the request. The DDR3 side is a read-only master (bursts of 4), m_rvalid's beats in
// the order the reads were taken.
`default_nettype none
module aica_wcache #(
	parameter logic [25:0] SND_BASE = 26'h332_0000,
	parameter int LW = 3,                   // 2^LW words a line
	parameter int SB = 6,                   // 2^SB sets
	parameter int SA = 21                   // sound RAM's byte address bits: 21 (2 MB), NAOMI 23 (8 MB)
) (
	input  logic        clk,
	input  logic        rst,
	input  logic        w_req,
	input  logic [SA-1:0] w_addr,
	input  logic        w_byte,
	output logic        w_ack,
	output logic [15:0] w_data,
	input  logic        snd_wr,
	input  logic [SA-4:0] snd_wr_word,
	output logic        m_rd,
	output logic [25:0] m_addr,
	output logic [7:0]  m_burst,            // 2^LW beats
	input  logic        m_busy,             // the read not taken this clock
	input  logic        m_rvalid,
	input  logic [63:0] m_rdata,
	output logic [1:0]  dbg                 // a debug build's counters: a line read taken, a lookup clock
);
	// a line address is sound RAM's byte address bits SA-1:3+LW: its set (its low SB bits) and its tag (the rest)
	localparam int LA = SA - 3 - LW;            // line address bits
	localparam int TB = LA - SB;            // tag bits
	localparam int DB = SB + LW;            // a way's word index bits
	(* ramstyle = "M10K, no_rw_check" *) logic [63:0] cd0 [0:2**DB-1];   // way k's words: {set, word}
	(* ramstyle = "M10K, no_rw_check" *) logic [63:0] cd1 [0:2**DB-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [63:0] cd2 [0:2**DB-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [63:0] cd3 [0:2**DB-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [TB-1:0] ct0 [0:2**SB-1];  // way k's tag, for the lookups
	(* ramstyle = "M10K, no_rw_check" *) logic [TB-1:0] ct1 [0:2**SB-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [TB-1:0] ct2 [0:2**SB-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [TB-1:0] ct3 [0:2**SB-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [TB-1:0] cx0 [0:2**SB-1];  // the same, for the writes' checks
	(* ramstyle = "M10K, no_rw_check" *) logic [TB-1:0] cx1 [0:2**SB-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [TB-1:0] cx2 [0:2**SB-1];
	(* ramstyle = "M10K, no_rw_check" *) logic [TB-1:0] cx3 [0:2**SB-1];
	logic [3:0]   cv [0:2**SB-1];           // a way holds its line
	logic [1:0]   rr [0:2**SB-1];           // the way a set replaces next
	logic [63:0]  dq [0:3];
	logic [TB-1:0] tq [0:3], xq [0:3];

	// the reads in flight, oldest first, and the one waiting to be issued
	logic [LA-1:0] fl_a [0:3];              // line address
	logic [1:0]  fl_w [0:3];                // the way it fills
	logic [3:0]  fl_t;                      // written while in flight
	logic [2:0]  fl_n;                      // entries
	logic [LW-1:0] fl_b;                    // the oldest one's beats in
	logic        is_v, is_t;                // a read to issue (m_rd), written meanwhile
	logic [LA-1:0] is_a;
	logic [1:0]  is_w;
	logic        dn_v, dn_ok;               // a line's last beat was written last clock: valid now unless written
	logic [LA-1:0] dn_a;
	logic [1:0]  dn_w;
	logic        xc_v;                      // a write's line to look for in its set (xq holds the set's tags now)
	logic [LA-1:0] xc_a;

	wire  [LA-1:0] w_line = w_addr[SA-1:3 + LW];
	wire  [SB-1:0] w_set = w_line[SB-1:0];
	wire  [TB-1:0] w_tag = w_line[LA-1:SB];
	wire  [LW-1:0] w_word = w_addr[2 + LW:3];
	wire  [LA-1:0] wr_line = snd_wr_word[SA-4:LW];
	wire  [SB-1:0] wr_set = wr_line[SB-1:0];
	wire         done = m_rvalid && fl_b == {LW{1'b1}};
	wire         taken = is_v && !m_busy;
	wire  [SB-1:0] f_set = fl_a[0][SB-1:0];
	wire  [1:0]  f_way = fl_w[0];

	always_ff @(posedge clk)
	begin
		dq[0] <= cd0[{w_set, w_word}]; dq[1] <= cd1[{w_set, w_word}];
		dq[2] <= cd2[{w_set, w_word}]; dq[3] <= cd3[{w_set, w_word}];
		tq[0] <= ct0[w_set]; tq[1] <= ct1[w_set]; tq[2] <= ct2[w_set]; tq[3] <= ct3[w_set];
		xq[0] <= cx0[wr_set]; xq[1] <= cx1[wr_set]; xq[2] <= cx2[wr_set]; xq[3] <= cx3[wr_set];
		if (m_rvalid)
			case (f_way)
				2'd0: cd0[{f_set, fl_b}] <= m_rdata;
				2'd1: cd1[{f_set, fl_b}] <= m_rdata;
				2'd2: cd2[{f_set, fl_b}] <= m_rdata;
				default: cd3[{f_set, fl_b}] <= m_rdata;
			endcase
		if (done)
			case (f_way)
				2'd0: begin ct0[f_set] <= fl_a[0][LA-1:SB]; cx0[f_set] <= fl_a[0][LA-1:SB]; end
				2'd1: begin ct1[f_set] <= fl_a[0][LA-1:SB]; cx1[f_set] <= fl_a[0][LA-1:SB]; end
				2'd2: begin ct2[f_set] <= fl_a[0][LA-1:SB]; cx2[f_set] <= fl_a[0][LA-1:SB]; end
				default: begin ct3[f_set] <= fl_a[0][LA-1:SB]; cx3[f_set] <= fl_a[0][LA-1:SB]; end
			endcase
	end

	// a read in flight, or waiting to be issued, of a line
	function automatic logic line_busy(input logic [LA-1:0] a);
		logic h;
		h = is_v && is_a == a;
		for (int k = 0; k < 4; k++) if (3'(k) < fl_n && fl_a[k] == a) h = 1'b1;
		return h;
	endfunction

	typedef enum logic [1:0] { D_IDLE, D_CHK, D_WAIT } dst_t;
	dst_t ds;
	wire  can_issue = !is_v && fl_n < 3'd4;

	assign m_rd = is_v;
	assign m_addr = SND_BASE + 26'({is_a, {LW{1'b0}}});
	assign m_burst = 8'(1 << LW);
	assign dbg = {ds != D_IDLE, taken};

	always_ff @(posedge clk)
	begin
		logic        issue;
		logic [LA-1:0] la [0:3];
		logic [1:0]  lw [0:3];
		logic [3:0]  lt;
		logic [2:0]  ln;
		w_ack <= 1'b0;
		issue = 1'b0;
		// the voices' lookups
		case (ds)
			D_IDLE: if (w_req && !w_ack) ds <= D_CHK;
			D_CHK:                              // dq and tq hold the set's ways now
			begin
				logic        hit;
				logic [63:0] d;
				hit = 1'b0; d = dq[0];
				for (int k = 0; k < 4; k++)
					if (cv[w_set][k] && tq[k] == w_tag) begin hit = 1'b1; d = dq[k]; end
				if (hit)
				begin
					logic [15:0] h;
					h = d[16 * w_addr[2:1] +: 16];
					w_data <= w_byte ? {8'd0, w_addr[0] ? h[15:8] : h[7:0]} : h;
					w_ack <= 1'b1;
					ds <= D_IDLE;
				end
				else
				begin
					if (!line_busy(w_line) && can_issue) issue = 1'b1;
					ds <= D_WAIT;
				end
			end
			default: ds <= D_IDLE;              // D_WAIT: then looked up again
		endcase
		// the reads in flight: the oldest done, the issued one taken, writes marked
		for (int k = 0; k < 4; k++)
		begin
			la[k] = fl_a[k]; lw[k] = fl_w[k];
			lt[k] = fl_t[k] || (snd_wr && 3'(k) < fl_n && fl_a[k] == wr_line);
		end
		ln = fl_n;
		dn_v <= done;
		if (done)
		begin
			dn_a <= la[0]; dn_w <= lw[0]; dn_ok <= !lt[0];
			for (int k = 0; k < 3; k++) begin la[k] = la[k + 1]; lw[k] = lw[k + 1]; lt[k] = lt[k + 1]; end
			ln = ln - 3'd1;
		end
		if (taken)
		begin
			la[ln[1:0]] = is_a; lw[ln[1:0]] = is_w; lt[ln[1:0]] = is_t || (snd_wr && wr_line == is_a);
			ln = ln + 3'd1;
			is_v <= 1'b0;
		end
		for (int k = 0; k < 4; k++) begin fl_a[k] <= la[k]; fl_w[k] <= lw[k]; fl_t[k] <= lt[k]; end
		fl_n <= ln;
		if (m_rvalid) fl_b <= fl_b + 1'b1;
		if (is_v && !taken && snd_wr && wr_line == is_a) is_t <= 1'b1;
		// the ways: valid a clock after their last beat (unless written meanwhile); emptied by a read issued into them
		// and by a write to their line (found a clock after the write, in the copy of the tags)
		if (dn_v) cv[dn_a[SB-1:0]][dn_w] <= dn_ok && !(snd_wr && wr_line == dn_a);
		if (issue)
		begin
			is_v <= 1'b1; is_a <= w_line; is_w <= rr[w_set]; is_t <= 1'b0;
			cv[w_set][rr[w_set]] <= 1'b0;
			rr[w_set] <= rr[w_set] + 2'd1;
		end
		xc_v <= snd_wr; xc_a <= wr_line;
		if (xc_v)
			for (int k = 0; k < 4; k++) if (xq[k] == xc_a[LA-1:SB]) cv[xc_a[SB-1:0]][k] <= 1'b0;
		if (rst)
		begin
			ds <= D_IDLE; fl_n <= '0; fl_b <= '0; is_v <= 1'b0; dn_v <= 1'b0; xc_v <= 1'b0;
			for (int s = 0; s < 2**SB; s++) begin cv[s] <= '0; rr[s] <= '0; end
		end
	end
endmodule
`default_nettype wire
