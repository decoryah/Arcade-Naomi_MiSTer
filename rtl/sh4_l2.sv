// sh4_l2.sv: the second-level cache, on the CPU's clock between the SH-4 (sh4_cache.sv's bus) and cpu_bridge.sv. Main
// RAM's lines (32 bytes) in block RAM: 128 KB, two ways of 2048 sets (the set is the address's bits 15:5, the tag its
// bits 23:16, 24:16 on the NAOMI; the way least recently used is replaced). It was in aw_bus.sv, behind the bridge and direct-mapped: a
// line found cost the CPU nine clocks to its first longword, most of them the two crossings, and the games' code and
// data pushed each other out (KOF XI in a fight: 10,000 DDR3 reads a frame, 7,300 with two ways). Here the first
// longword is there the clock after the request (straight from the block RAM's output: the lookup's clock) and the
// rest follow one a clock.
//
// It holds what DDR3 holds once the CPU's posted writes have landed:
//   - a line read of main RAM that is found is answered from here (8 longwords from the one asked for, wrapping), a
//     single read too; one that is not goes to the bridge as a line read and its answers are put in as they pass (a
//     single read's too: the BIOS and the games' loaders run with the SH-4's caches off);
//   - reading ahead: a line read that misses asks for eight lines (size 3: aw_bus.sv makes one DDR3 burst of it);
//     the CPU has its line as ever, the seven after it follow into the cache. Most of a DDR3 read is its latency,
//     and what a game reads next is mostly what lies after: with every miss bringing four lines (not only one that
//     follows the last, as this first did) KOF XI's fight frame went to DDR3 4,300 times, not 7,300, and with eight
//     3,000 times;
//   - reading down: a line read that misses just below the first line of one of the last two fills read ahead is a
//     stream walking down (a backward copy: Isuka's memmove, 8,400 DDR3 reads a field in its demo fight, each waiting
//     for the last's seven lines above it): the eight lines that end at it are read (the first line's set's tags read
//     first, S_DTAG), all behind the CPU's back, and the CPU's line, the last, is answered from here when they are in;
//   - the seven lines arrive behind the CPU's back (bk_act): once the CPU has its line, its next reads of main RAM
//     are looked up and answered while the rest come in (56 answers, most of a DDR3 read's time again). Such a read
//     changes nothing here (not even which way is replaced next); one that is not found, or is in the set the
//     arriving line is being put in, waits for the last answer and is looked up again, and writes and everything
//     outside main RAM wait at the door. While a line found in a set is given out, the arriving lines do not enter
//     that set;
//   - a line write puts its line in (if all its bytes are written), a single write changes the line if it is here;
//     both go on to the bridge as before;
//   - everything else passes through, a clock later each way.
// Another's write to main RAM (the cartridge's, Maple's or the G2 DMA) comes as a token in the bridge's answers, in
// order with them: it empties its set (both ways: the token has the line's index, not its tag), and a fill or a line
// write under way there is not marked valid. In order means that whatever told the CPU the DMA was done (an answer,
// or an interrupt, which takes longer) comes after the token. A token for the whole cache (too many waiting on the
// system's side), the system's reset and switching the cache on empty it: a sweep of the tags during which nothing is
// found or put in.
//
// A set's tags are one word: {the way to replace next, way 1's valid and tag, way 0's valid and tag}. A fill or a line
// write keeps the word as it will write it back (tw); a token for that set clears it too.
`default_nettype none
module sh4_l2 #(
	parameter int AL = 8                // lines a miss reads ahead (with its own; 2 to 8), and reads down
) (
	input  logic        clk,
	input  logic        rst,            // the system's reset on this clock (cpu_bridge's rst_c)
	input  logic        cpu_rst_n,      // the CPU's own reset: its transaction is dropped
	input  logic        dis,            // off (any clock: taken through two flip-flops)
	input  logic        lo16,           // (NAOMI) main RAM's first 16 MB only. Set while the CPU is held: the lines of the
	                                    // upper 16 MB that a fill across the middle leaves are never looked up with it on
	IBus_1.slave        C,              // the CPU
	IBus_1.master       B,              // cpu_bridge
	input  logic        b_pair,         // its answer is two longwords (a line read ahead: taken together)
	input  logic [31:0] b_data2,
	input  logic        tok_valid,
	input  logic        tok_all,
	input  logic [11:0] tok_idx,        // the line's address bits 16:5
	output logic        tok_take,
	output logic [4:0]  dbg_ev,         // pulses for a debug build's counters: a token, a line found, not found, a single read found, not
	output logic        dbg_bk          // (a debug build's counter) a miss's lines read ahead are arriving behind the CPU's back
);
	// a line of main RAM by its number (the address's bits LB+4:5) and its tag (bits LB+4:16)
`ifdef NAOMI
	localparam int LB = 20;             // all of the NAOMI's 32 MB of main RAM (2026-12-20; its first 16 MB until then, and
	                                    // still with lo16, a game's header flag: docs/naomi.md)
`else
	localparam int LB = 19;
`endif
	localparam int TB = LB - 11;        // a tag's bits
	localparam int TW = 2 * TB + 3;     // a set's tags' word
	typedef enum logic [3:0] { S_IDLE, S_LOOK, S_HIT, S_RSP, S_WAITB, S_RELOOK, S_DTAG, S_DGO, S_ORD } st_t;
	st_t st;
	// the request held: on its way to the bridge (f_valid), or being looked up
	logic        r_write, r_burst, f_valid, f_burst;
	logic [1:0]  r_size;
	logic [28:0] r_addr;
	logic [31:0] r_wdata;
	logic [3:0]  r_wstrb;
	// the answer to the CPU
	logic        o_valid;
	logic [31:0] o_data;

	logic [6:0]  n;                     // answers to come
	logic [3:0]  hn;                    // S_HIT: longwords given
	logic        hw;                    // S_HIT: the line's way
	logic        filling;               // S_RSP: a line's answers go into the cache
	logic        sfill;                 // the fill is a single read's: the CPU has the first answer only
	logic [5:0]  fk;                    // the answers taken
	logic        ahead;                 // eight lines' answers come: the first line's for the CPU, the rest for here
	logic        bk_act;                // ... and the CPU has its line: the rest arrive behind its back
	logic [LB-1:0] b_base;              // the fill's first line
	logic [2:0]  b_word;                // ... and the longword it began with
	logic [TW-1:0] nt;                  // the next line's set's tags, read when the tags' read port was free
	logic        nt_ok, rd_n;
	logic [2:0]  rd_fk;
	logic        tconf;                 // the request's set's tags were written as they were read
	logic        taint;                 // a line of the fill (the line write) was written by another meanwhile
	logic [2:0]  wb;                    // line write: beats taken
	logic        u_pend;                // a write to main RAM taken last clock: the cache's part of it now
	logic [2:0]  u_beat;                // its beat (a line write)
	logic        lw_full;               // the line write's bytes so far were all written
	logic        kill;                  // a token emptied this set as the request was taken
	logic        way;                   // the way of the line in hand (a fill's, a line write's)
	logic [TW-1:0] tw;                  // its set's tags, as they will be written back
	logic        nkill;                 // a token emptied the next line's set while its tags were read ahead
	logic [28:0] f_addr;                // the bridge's request address (a fill reading down starts below the CPU's line)
	logic [LB-1:0] lb0, lb1;            // the first lines of the last two fills read ahead (0: none)
	logic        dkill;                 // reading down: a token emptied the first line's set while its tags were read

	logic        sw_on;
	logic [10:0] sw_i;
	logic [1:0]  dis_s;
	logic        dis_q;
	wire         off = sw_on || dis_s[1] || dis_q;

`ifdef NAOMI
	// with lo16 the upper 16 MB goes past the cache, as video memory does
	logic [1:0]  lo_s;
	always_ff @(posedge clk) lo_s <= {lo_s[0], lo16};
	wire         c_main = C.req_addr[28:26] == 3'd3 && !(C.req_addr[24] && lo_s[1]);
`else
	wire         c_main = C.req_addr[28:26] == 3'd3;
`endif
	wire         o_free = !o_valid || C.rsp_ready;
	assign C.req_ready = (st == S_IDLE) && !o_valid && (!f_valid || B.req_ready) && !(u_pend && !r_burst) &&
	                     !(bk_act && (C.req_write || !c_main));
	wire         c_take = C.req_valid && C.req_ready;
`ifdef NAOMI
	// NAOMI: the operand cache's RAM half (CCR.ORA, which the BIOS sets: its stack lives there). cache_pkg.sv leaves
	// 0x7C000000-0x7FFFFFFF uncached, so its accesses come here as single ones (physical area 7); they are answered
	// from 8 KB of block RAM (OIX 0: address bit 13 the area, 11:0 the byte, repeating), a write at once, a read the
	// clock after, instead of crossing to DDR3 (aw_bus.sv keeps that path, unused). Taken only when nothing of the
	// bridge's is under way, as any access outside main RAM.
	wire         c_oram = C.req_addr[28:26] == 3'd7 && !C.req_burst;
	wire  [10:0] ora_a = {C.req_addr[13], C.req_addr[11:2]};
	(* ramstyle = "M10K" *) logic [7:0] ora0 [0:2047];
	(* ramstyle = "M10K" *) logic [7:0] ora1 [0:2047];
	(* ramstyle = "M10K" *) logic [7:0] ora2 [0:2047];
	(* ramstyle = "M10K" *) logic [7:0] ora3 [0:2047];
	logic [31:0] ora_q;
	wire         ora_we = c_take && c_oram && C.req_write;
	always_ff @(posedge clk)
	begin
		if (ora_we && C.req_wstrb[0]) ora0[ora_a] <= C.req_wdata[7:0];
		if (ora_we && C.req_wstrb[1]) ora1[ora_a] <= C.req_wdata[15:8];
		if (ora_we && C.req_wstrb[2]) ora2[ora_a] <= C.req_wdata[23:16];
		if (ora_we && C.req_wstrb[3]) ora3[ora_a] <= C.req_wdata[31:24];
		ora_q <= {ora3[ora_a], ora2[ora_a], ora1[ora_a], ora0[ora_a]};
	end
`endif
	// a line found is given straight from the data RAM's output: its first longword in the lookup's clock, the next
	// each clock the CPU takes one (the read address moves on only then)
	logic        lk_hit;
	logic [31:0] h_data;
	// ... or two longwords a clock where the CPU's cache asked for pairs (an operand fill: four beats)
	logic        r_pairs;
	logic [31:0] h_de, h_do;
	wire         h_give = lk_hit || (st == S_HIT);
	wire         h_took = h_give && !o_valid && C.rsp_ready;
	assign C.rsp_valid = o_valid || h_give;
	assign C.rsp_rdata = o_valid ? o_data : r_pairs ? h_de : h_data;
	assign C.rsp_rdata2 = h_do;
	assign C.rsp_two = !o_valid && h_give && r_pairs;
	assign C.rsp_fault = 1'b0;

	assign B.req_valid = f_valid;
	assign B.req_write = r_write;
	assign B.req_burst = f_burst;
	assign B.req_size = r_size;
	assign B.req_addr = {3'd0, f_addr};
	assign B.req_wdata = r_wdata;
	assign B.req_wstrb = r_wstrb;
	assign B.req_lock = 1'b0;
	assign B.req_dack = 1'b0;
	assign B.req_dack_ch = 1'b0;
	assign B.req_saddr = 1'b0;
	assign B.req_pairs = 1'b0;
	// an answer goes to the CPU if it is the first line's (a single read's fill: the first alone)
	wire         rx = (st == S_RSP) || bk_act;                  // answers are being taken
	wire         rxf = rx && filling;
	wire         to_cpu = (st == S_RSP) && (sfill ? (fk == 6'd0) : (fk[5:3] == 3'd0));
	wire  [LB-1:0] f_line = b_base + LB'(fk[5:3]);              // the line an answer of a fill belongs to
	wire  [LB-1:0] n_line = f_line + LB'(1);                    // the line after it (its tags are read ahead)
	wire  [1:0]  bstep = b_pair ? 2'd2 : 2'd1;                  // the longwords of the answer at hand
	wire         line_last = fk[2:0] == (b_pair ? 3'd6 : 3'd7); // ... are its line's last
	wire         fill_last = n == 7'(bstep);                    // ... and the fill's
	// a line's last answer waits for the next line's tags; the arriving lines keep out of a set being given out
	wire         last_wait = rxf && ahead && line_last && !fill_last && !nt_ok;
	wire         bk_hold = (st == S_LOOK || st == S_HIT) && (r_addr[15:5] == f_line[10:0]);
	assign B.rsp_ready = (st == S_RSP) ? ((o_free || !to_cpu) && !last_wait) : (bk_act && !bk_hold && !last_wait);
	wire         b_rsp = B.rsp_valid && B.rsp_ready;

	// ---------------------------------------------------------------- the tags' words
	// {the way to replace next, way 1's valid and tag, way 0's valid and tag}: TW = 2 * TB + 3 bits
	function automatic logic [TW-1:0] t_put(input logic [TW-1:0] w, input logic wy, input logic v, input logic [TB-1:0] tg);
		return wy ? {1'b0, v, tg, w[TB:0]} : {1'b1, w[2*TB+1:TB+1], v, tg};
	endfunction
	function automatic logic [TW-1:0] t_drop(input logic [TW-1:0] w, input logic wy);
		return wy ? {w[TW-1], 1'b0, w[2*TB:0]} : {w[TW-1:TB+1], 1'b0, w[TB-1:0]};
	endfunction
	function automatic logic [1:0] t_hit(input logic [TW-1:0] w, input logic [TB-1:0] tg);     // {found, its way}
		logic h0, h1;
		h0 = w[TB] && (w[TB-1:0] == tg);
		h1 = w[2*TB+1] && (w[2*TB:TB+1] == tg);
		return {h0 || h1, h1 && !h0};
	endfunction
	function automatic logic t_vic(input logic [TW-1:0] w);      // the way a new line takes
		return !w[TB] ? 1'b0 : !w[2*TB+1] ? 1'b1 : w[TW-1];
	endfunction

	// ---------------------------------------------------------------- the memories
	wire  [10:0] r_set = r_addr[15:5];
	wire  [TB-1:0] r_tag = r_addr[LB+4:16];
	wire  [2:0]  f_word = (fk[5:3] == 3'd0) ? b_word + fk[2:0] : fk[2:0];
	wire  [LB-1:0] r_line = r_addr[LB+4:5];
	wire         go_ahead = r_burst && !off && (r_line <= LB'((32'd1 << LB) - 32'(AL)));   // (not past main RAM's end)
	// (reading down: the CPU's line is just below a recent read-ahead's first line, lb0 or lb1, 0 for none. Its line
	// plus one, a bit wider so that it is never 0, is compared with both: one adder, 2026-12-25, room: were a
	// decrement and a zero test each)
	wire  [LB:0] r_next = {1'b0, r_line} + 1'b1;         // (LB+1 bits: the sum's width)
	wire         go_down = r_burst && !off && (r_line >= LB'(AL - 1)) &&
	                       (r_next == {1'b0, lb0} || r_next == {1'b0, lb1});
	wire  [10:0] tok_set = tok_idx[10:0];
	logic [TW-1:0] t_q;
	logic [31:0] d0e_q, d0o_q, d1e_q, d1o_q;
	logic        d_pair, d_sel;
	logic [31:0] d_wd2;
	logic        t_we;
	logic [1:0]  d_we;
	logic [10:0] t_wa, t_ra;
	logic [TW-1:0] t_wd;
	logic [13:0] d_wa, d_ra;
	logic [3:0]  d_be;
	logic [31:0] d_wd;
	logic        fsm_tw;                // the transaction writes a tag this clock
	wire  [TW-1:0] tqe = kill ? '0 : t_q;
	wire  [1:0]  th = t_hit(tqe, r_tag);
	wire         hit = th[1] && !off;
	wire         hway = th[0];
	wire         vway = t_vic(tqe);
	wire         lway = th[1] ? hway : vway;                    // a line write's way (its first beat)
	wire         fill_go = !hit && !off && !r_write;            // S_LOOK: the line is fetched and put in
	wire         f_end = b_rsp && filling && line_last;         // a line's last answer
	// a request looked up while lines arrive: answered if found outside the arriving line's set, else it waits
	wire         look_wait = tconf || (bk_act && (!hit || r_set == f_line[10:0]));
	wire         rd_front = (st == S_IDLE) && (c_take || !(rx && ahead));
	assign lk_hit = (st == S_LOOK) && hit && !look_wait && !u_pend;
	always_comb
	begin
		// tags: the sweep, the transaction, a token
		fsm_tw = 1'b0; t_wa = r_set; t_wd = '0;
		d_we = 2'b00; d_wa = {r_set, r_addr[4:2]}; d_be = 4'hF; d_wd = r_wdata; d_pair = 1'b0; d_wd2 = b_data2;
		if (u_pend)
		begin
			if (r_burst)
			begin
				// a line write's beat: the line out at the first (its way chosen), in at the last
				d_be = r_wstrb;
				if (u_beat == 3'd0) begin d_we[lway] = 1'b1; fsm_tw = 1'b1; t_wd = t_drop(tqe, lway); end
				else d_we[way] = 1'b1;
				if (u_beat == 3'd7) begin fsm_tw = 1'b1; t_wd = t_put(tw, way, lw_full && (&r_wstrb) && !taint && !off, r_tag); end
			end
			else if (hit) begin d_we[hway] = 1'b1; d_be = r_wstrb; end
		end
		else
		begin
			if (st == S_LOOK && !look_wait)
			begin
				// found: the other way is the one to replace next; a fill starts: the line it replaces is out
				if (hit) begin if (!bk_act && tqe[TW-1] != !hway) begin fsm_tw = 1'b1; t_wd = {!hway, tqe[TW-2:0]}; end end
				else if (fill_go && !go_down) begin fsm_tw = 1'b1; t_wd = t_drop(tqe, vway); end
			end
			if (rxf)
			begin
				d_wa = {f_line[10:0], f_word}; d_wd = B.rsp_rdata; d_pair = b_pair;
				if (b_rsp) d_we[way] = 1'b1;
				if (f_end) begin fsm_tw = 1'b1; t_wa = f_line[10:0]; t_wd = t_put(tw, way, !taint && !off, f_line[LB-1:11]); end
			end
		end
		t_we = fsm_tw;
		tok_take = 1'b0;
		if (sw_on) begin t_we = 1'b1; t_wa = sw_i; t_wd = '0; tok_take = tok_valid; end
		else if (!fsm_tw && tok_valid) begin tok_take = 1'b1; t_we = !tok_all; t_wa = tok_set; t_wd = '0; end
		// the tags read: the request's set as it is taken (or looked up again); else, during a fill of eight lines,
		// the next line's set
		if (rd_front) t_ra = C.req_addr[15:5];
		else if (st == S_RELOOK) t_ra = r_set;
		else if (st == S_DTAG) t_ra = b_base[10:0];
		else if (rx && ahead) t_ra = n_line[10:0];
		else t_ra = r_set;
		// the data read: the longword asked for as the request is taken, then the next to give
		if (st == S_IDLE) d_ra = {C.req_addr[15:5], C.req_addr[4:2]};
		else if (st == S_RELOOK) d_ra = {r_set, r_addr[4:2]};
		else if (st == S_LOOK) d_ra = {r_set, r_addr[4:2] + (r_pairs ? {1'b0, h_took, 1'b0} : 3'(h_took))};
		else d_ra = {r_set, r_addr[4:2] + (r_pairs ? {hn[1:0] + 2'(h_took), 1'b0} : hn[2:0] + 3'(h_took))};
	end
	(* ramstyle = "M10K, no_rw_check" *) logic [TW-1:0] tags [0:2047];
	always_ff @(posedge clk)
	begin
		if (t_we) tags[t_wa] <= t_wd;
		t_q <= tags[t_ra];
	end
	// a way's data: its lines' even longwords and their odd ones apart, so that a pair is written in one clock
	wire         we_e = d_pair || !d_wa[0];
	wire         we_o = d_pair || d_wa[0];
	wire  [31:0] d_wdo = d_pair ? d_wd2 : d_wd;
	bram_be #(.W(32), .D(8192), .LANE(32)) u_d0e (.clk, .we(d_we[0] && we_e), .wa(d_wa[13:1]), .be(d_be), .wd(d_wd), .ra(d_ra[13:1]), .rq(d0e_q));
	bram_be #(.W(32), .D(8192), .LANE(32)) u_d0o (.clk, .we(d_we[0] && we_o), .wa(d_wa[13:1]), .be(d_be), .wd(d_wdo), .ra(d_ra[13:1]), .rq(d0o_q));
	bram_be #(.W(32), .D(8192), .LANE(32)) u_d1e (.clk, .we(d_we[1] && we_e), .wa(d_wa[13:1]), .be(d_be), .wd(d_wd), .ra(d_ra[13:1]), .rq(d1e_q));
	bram_be #(.W(32), .D(8192), .LANE(32)) u_d1o (.clk, .we(d_we[1] && we_o), .wa(d_wa[13:1]), .be(d_be), .wd(d_wdo), .ra(d_ra[13:1]), .rq(d1o_q));
	always_ff @(posedge clk) d_sel <= d_ra[0];
	wire  [31:0] d0_q = d_sel ? d0o_q : d0e_q;
	wire  [31:0] d1_q = d_sel ? d1o_q : d1e_q;
	assign h_data = ((st == S_LOOK) ? hway : hw) ? d1_q : d0_q;
	assign h_de = ((st == S_LOOK) ? hway : hw) ? d1e_q : d0e_q;
	assign h_do = ((st == S_LOOK) ? hway : hw) ? d1o_q : d0o_q;

	// ---------------------------------------------------------------- the transaction
	// the set of the line in hand: a fill's current line, else the request's
	wire  [10:0] cur_set = rxf ? f_line[10:0] : r_set;
	wire         tok_one = tok_take && !tok_all;
	wire         tok_next = tok_one && (tok_set == n_line[10:0]);
	always_ff @(posedge clk)
	begin
		dis_s <= {dis_s[0], dis};
		dis_q <= dis_s[1];
		if (sw_on) begin sw_i <= sw_i + 11'd1; if (sw_i == 11'h7FF) sw_on <= 1'b0; end
		// emptied: switched on again, or a token for the whole cache
		if ((dis_q && !dis_s[1]) || (tok_take && tok_all))
		begin
			sw_on <= 1'b1; sw_i <= 11'd0;
			taint <= 1'b1; tw <= '0; nkill <= 1'b1;
		end
		// a token for the line (one of the eight lines) a fill or a line write has under way
		if (tok_one && (tok_set == r_set || (ahead && (tok_set - b_base[10:0]) < 11'(AL)))) taint <= 1'b1;
		if (tok_one && tok_set == cur_set) tw <= '0;
		if (tok_next) nkill <= 1'b1;

		if (o_valid && C.rsp_ready) o_valid <= 1'b0;
		if (f_valid && B.req_ready) f_valid <= 1'b0;
		u_pend <= 1'b0;
		kill <= 1'b0;
		tconf <= 1'b0;
		// the next line's tags, when the read port was this fill's
		rd_n <= !rd_front && (st != S_RELOOK) && rx && ahead;
		rd_fk <= fk[5:3];
		if (rd_n && rd_fk == fk[5:3] && !nt_ok) begin nt <= t_q; nt_ok <= 1'b1; end
		if (u_pend && r_burst)
		begin
			lw_full <= (u_beat == 3'd0) ? (&r_wstrb) : (lw_full && (&r_wstrb));
			if (u_beat == 3'd0) begin way <= lway; tw <= t_drop(tqe, lway); end
		end

		case (st)
			S_IDLE:
				if (c_take)
				begin
					r_write <= C.req_write; r_burst <= C.req_burst; r_size <= C.req_size; r_addr <= C.req_addr[28:0];
					f_addr <= C.req_addr[28:0];
					r_pairs <= C.req_pairs && C.req_burst && !C.req_write && c_main;
					r_wdata <= C.req_wdata; r_wstrb <= C.req_wstrb;
					f_burst <= C.req_burst;
					kill <= tok_one && (tok_set == C.req_addr[15:5]);
					tconf <= fsm_tw && (t_wa == C.req_addr[15:5]);
`ifdef NAOMI
					if (c_oram)
					begin
						if (C.req_write) begin o_valid <= 1'b1; o_data <= 32'd0; end
						else st <= S_ORD;
					end
					else
`endif
					if (C.req_write)
					begin
						f_valid <= 1'b1;
						u_pend <= c_main;
						u_beat <= wb;
						if (C.req_burst)
						begin
							wb <= wb + 3'd1;
							if (wb == 3'd0 && c_main) taint <= 1'b0;
							if (wb == 3'd7) begin st <= S_RSP; n <= 7'd1; end
						end
						else begin st <= S_RSP; n <= 7'd1; end
					end
					else if (c_main) st <= S_LOOK;
					else
					begin
						f_valid <= 1'b1;
						st <= S_RSP; n <= C.req_burst ? 7'd8 : 7'd1;
					end
					if (!bk_act) begin ahead <= 1'b0; fk <= 6'd0; filling <= 1'b0; sfill <= 1'b0; end
				end
			S_LOOK:
				if (look_wait) st <= S_WAITB;
				else if (hit)
				begin
					hw <= hway;
					hn <= 4'(h_took);
					st <= (r_burst || !h_took) ? S_HIT : S_IDLE;
				end
				else if (go_down)
				begin
					// reading down: the first line's set's tags first
					st <= S_DTAG;
					b_base <= r_line - LB'(AL - 1); b_word <= 3'd0;
					dkill <= 1'b0;
				end
				else
				begin
					// to the bridge: a line (a single read's line too, unless the cache is off), eight with reading ahead
					if (go_ahead) begin lb0 <= r_line; lb1 <= lb0; end
					f_valid <= 1'b1; f_addr <= r_addr;     // (a look again after reading down: its own line)
					f_burst <= r_burst || !off;
					st <= S_RSP; n <= go_ahead ? 7'(8 * AL) : (r_burst || !off) ? 7'd8 : 7'd1;
					filling <= !off; sfill <= !r_burst; fk <= 6'd0; taint <= 1'b0; nkill <= 1'b0;
					ahead <= go_ahead;
					b_base <= r_line; b_word <= r_addr[4:2]; nt_ok <= 1'b0;
					way <= vway; tw <= t_drop(tqe, vway);
					if (!r_burst) r_size <= 2'd2;
					if (go_ahead) r_size <= 2'd3;
				end
			S_HIT:
			begin
				hn <= hn + 4'(h_took);
				if (h_took && hn == (r_pairs ? 4'd3 : r_burst ? 4'd7 : 4'd0)) st <= S_IDLE;
			end
			S_RSP: ;                            // (the answers: below)
			S_WAITB: if (!bk_act) st <= S_RELOOK;
			S_DTAG:
			begin
				if (tok_one && tok_set == b_base[10:0]) dkill <= 1'b1;
				st <= S_DGO;
			end
			S_DGO:
			begin
				// the eight lines ending at the CPU's, all behind its back; it waits (S_WAITB) and looks its line up again
				logic [TW-1:0] dx;
				logic [1:0]  dh;
				dx = (dkill || (tok_one && tok_set == b_base[10:0])) ? '0 : t_q;
				dh = t_hit(dx, b_base[LB-1:11]);
				way <= dh[1] ? dh[0] : t_vic(dx);
				tw <= dh[1] ? dx : t_drop(dx, t_vic(dx));
				f_valid <= 1'b1; f_burst <= 1'b1; f_addr <= {r_addr[28:LB+5], b_base, 5'd0}; r_size <= 2'd3;
				n <= 7'(8 * AL); filling <= 1'b1; sfill <= 1'b0; fk <= 6'd0; taint <= 1'b0; nkill <= 1'b0; nt_ok <= 1'b0;
				ahead <= 1'b1; bk_act <= 1'b1;
				lb0 <= b_base; lb1 <= lb0;
				st <= S_WAITB;
			end
			S_RELOOK:
			begin
				kill <= tok_one && (tok_set == r_set);
				st <= S_LOOK;
			end
`ifdef NAOMI
			S_ORD: begin o_valid <= 1'b1; o_data <= ora_q; st <= S_IDLE; end
`endif
			default: st <= S_IDLE;
		endcase

		// the answers: the transaction's (S_RSP), or a fill's lines after the CPU's own
		if (b_rsp)
		begin
			if (to_cpu) begin o_valid <= 1'b1; o_data <= B.rsp_rdata; end
			fk <= fk + 6'(bstep);
			n <= n - 7'(bstep);
			if (fill_last)
			begin
				filling <= 1'b0; ahead <= 1'b0; bk_act <= 1'b0;
				if (st == S_RSP) st <= S_IDLE;
			end
			// the CPU has its line: the rest behind its back
			else if (st == S_RSP && filling && ahead && fk == 6'd7) begin st <= S_IDLE; bk_act <= 1'b1; end
			// the next of eight lines: its set's tags (read ahead; emptied by a token meanwhile), its way
			if (f_end && ahead && !fill_last)
			begin
				logic [TW-1:0] nx;
				logic [1:0] nh;
				nx = (nkill || tok_next) ? '0 : nt;
				nh = t_hit(nx, n_line[LB-1:11]);
				way <= nh[1] ? nh[0] : t_vic(nx);
				tw <= nh[1] ? nx : t_drop(nx, t_vic(nx));
				nkill <= 1'b0;
				nt_ok <= 1'b0;
			end
		end

		if (!cpu_rst_n)
		begin
			if (rxf) begin sw_on <= 1'b1; sw_i <= 11'd0; end                        // lines half written: all out
			st <= S_IDLE; f_valid <= 1'b0; o_valid <= 1'b0; wb <= 3'd0; u_pend <= 1'b0; filling <= 1'b0; ahead <= 1'b0;
			bk_act <= 1'b0;
		end
		if (rst)
		begin
			st <= S_IDLE; f_valid <= 1'b0; o_valid <= 1'b0; wb <= 3'd0; u_pend <= 1'b0; filling <= 1'b0; ahead <= 1'b0;
			sw_on <= 1'b1; sw_i <= 11'd0; taint <= 1'b0; kill <= 1'b0; dis_q <= 1'b0; sfill <= 1'b0;
			bk_act <= 1'b0; nt_ok <= 1'b0; tconf <= 1'b0; lb0 <= '0; lb1 <= '0;
		end
	end

	assign dbg_bk = bk_act;
	always_ff @(posedge clk)
		dbg_ev <= {(st == S_LOOK && !look_wait && !r_burst && !hit), (st == S_LOOK && !look_wait && !r_burst && hit),
			(st == S_LOOK && !look_wait && r_burst && !hit), (st == S_LOOK && !look_wait && r_burst && hit), tok_take && !sw_on};
`ifdef L2_STATS
`ifndef L2_STATS_LOG
`define L2_STATS_LOG 26
`endif
	longint unsigned c_clk, c_lh, c_lm, c_sh, c_sm, c_wl, c_ws, c_tok, c_swp, c_ah, c_dn;
	always_ff @(posedge clk)
	begin
		c_clk <= c_clk + 1;
		if (st == S_LOOK && !look_wait) begin
			if (r_burst) begin if (hit) c_lh <= c_lh + 1; else c_lm <= c_lm + 1; end
			else begin if (hit) c_sh <= c_sh + 1; else c_sm <= c_sm + 1; end
			if (!hit && go_ahead) c_ah <= c_ah + 1;
		end
		if (u_pend && r_burst && u_beat == 3'd7) c_wl <= c_wl + 1;
		if (u_pend && !r_burst) c_ws <= c_ws + 1;
		if (tok_take && !sw_on) c_tok <= c_tok + 1;
		if (tok_take && tok_all) c_swp <= c_swp + 1;
		if (st == S_DGO) c_dn <= c_dn + 1;
		if (c_clk[`L2_STATS_LOG-1:0] == '1)
			$display("L2: line hit %0d miss %0d, single hit %0d miss %0d, line writes %0d, single writes %0d, tokens %0d, sweeps %0d of %0d, read ahead %0d, down %0d",
				c_lh, c_lm, c_sh, c_sm, c_wl, c_ws, c_tok, c_swp, c_clk, c_ah, c_dn);
	end
`endif
endmodule
`default_nettype wire
