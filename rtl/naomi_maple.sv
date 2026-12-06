// naomi_maple.sv: Holly's Maple DMA with the NAOMI's MIE and one JVS I/O board (837-13551) behind it on bus A, as
// Flycast's maple_DoDma (maple_if.cpp), MIEImpl and jvs_837_13551 (maple_jvs.cpp) do them (docs/naomi.md, "Inputs").
//
// The DMA engine is holly_maple's: started by SB_MDST, it reads the command list in main RAM a transfer at a time
// (word 0: bit 31 last, 17:16 the bus, 10:8 the pattern, 7:0 the frame's words - 1; word 1: where the answer goes; then
// the frame). Frames for buses B to D get 0xFFFFFFFF (no device). A frame for bus A, whatever its recipient (the MIE
// has no expansion ports), is copied into the MIE's input buffer (fin) and answered by naomi_mie.sv, which writes the
// answer into the output buffer (fout) and gives its length; the engine writes it to main RAM. With SB_MMSEL 0 every
// word is byte-swapped both ways (the frame header as well). naomi_mie answers as tools/naomi_mie/mie.c (Flycast's
// MIE and I/O board), which an ARM core here ran until 2026-12-02 (this: 63 ALMs and 9 block RAMs less, no firmware).
//
// The MIE's EEPROM (128 bytes) is here: the loader writes its first contents while the machine is held, the MIE reads
// and writes it after. The coin slots' presses are counted here, the MIE turns them into coin counts.
`default_nettype none
module naomi_maple
	import aw_pkg::*;
(
	input  logic        clk,
	input  logic        rst,
	input  logic        start,          // holly_sb md_start
	input  logic [31:0] mdstar,
	input  logic        mmsel,
	output logic        done,

	input  logic [15:0] p1,             // NAOMI key bits, 1 = pressed
	input  logic [15:0] p2,
	input  logic [1:0]  coin,           // a coin slot's switch (levels)
	input  logic        test,

	input  logic        ee_ld_we,       // the EEPROM's first contents, byte ee_ld_a (while the machine is held)
	input  logic [6:0]  ee_ld_a,
	input  logic [7:0]  ee_ld_d,

	output logic        dbg_ch_valid,   // simulation: a character from the firmware
	output logic [7:0]  dbg_ch,

	output logic        m_rd,
	output logic        m_we,
	output logic [25:0] m_addr,
	output logic [7:0]  m_burst,
	output logic [63:0] m_wdata,
	output logic [7:0]  m_be,
	input  logic        m_busy,
	input  logic        m_rvalid,
	input  logic [63:0] m_rdata
);
	function automatic logic [31:0] swap32(input logic [31:0] w);
		return {w[7:0], w[15:8], w[23:16], w[31:24]};
	endfunction

	// ---------------------------------------------------------------- the MIE (naomi_mie.sv) and its memories
	// the frame in (the engine writes it, the MIE reads it) and the answer (the MIE writes bytes, the engine reads words;
	// 128 words at most, mie.c's 512 bytes)
	(* ramstyle = "M10K, no_rw_check" *) logic [31:0] fin [0:255];
	(* ramstyle = "M10K, no_rw_check" *) logic [3:0][7:0] fout [0:127];
	logic        fin_we;
	logic [7:0]  fin_wa, fin_ra;
	wire  [7:0]  fout_ra;
	logic [31:0] fin_wd, fin_q, fout_q;
	logic        fo_we;
	logic [8:0]  fo_a;
	logic [7:0]  fo_d;
	always_ff @(posedge clk)
	begin
		if (fin_we) fin[fin_wa] <= fin_wd;
		fin_q <= fin[fin_ra];
		if (fo_we) fout[fo_a[8:2]][fo_a[1:0]] <= fo_d;
		fout_q <= fout[fout_ra[6:0]];
	end

	// the EEPROM, 128 bytes: the loader's bytes while the machine is held, the MIE's after
	(* ramstyle = "M10K, no_rw_check" *) logic [7:0] ee [0:127];
	logic [6:0]  ee_a;
	logic [7:0]  ee_q, ee_d;
	logic        ee_we;
	always_ff @(posedge clk)
	begin
		if (ee_ld_we) ee[ee_ld_a] <= ee_ld_d;
		else if (ee_we) ee[ee_a] <= ee_d;
		ee_q <= ee[ee_a];
	end

	// the handshake with the MIE; the coin slots' presses
	logic        f_wait;                // a frame is waiting for its answer
	logic        f_start;               // (its first clock)
	logic [7:0]  f_words;
	logic        f_done;                // the MIE has answered
	logic [8:0]  f_ans;
	logic [7:0]  coin1, coin2;
	logic [1:0]  coin_q;
	always_ff @(posedge clk)
	begin
		coin_q <= coin;
		if (coin[0] && !coin_q[0]) coin1 <= coin1 + 8'd1;
		if (coin[1] && !coin_q[1]) coin2 <= coin2 + 8'd1;
		if (rst) begin coin1 <= 8'd0; coin2 <= 8'd0; end
	end
	naomi_mie u_mie (.clk, .rst, .start(f_start), .words(f_words), .done(f_done), .ans(f_ans), .fin_ra, .fin_q,
		.fo_we, .fo_a, .fo_d, .ee_a, .ee_q, .ee_we, .ee_d, .p1, .p2, .coin1, .coin2, .test);
	assign dbg_ch_valid = 1'b0;
	assign dbg_ch = 8'd0;

	// ---------------------------------------------------------------- the DMA engine
	// As Flycast's maple_DoDma and maple_schd (2026-12-05): the list is read and every frame answered at once, but the
	// answers reach main RAM, SB_MDST clears and the end interrupt comes only after the bus's time: a frame's words x 4
	// + 3 bytes at 2 Mbit/s (324 clocks a byte at 81 MHz) and its answer's bytes + 3 at 740 kbit/s (876), summed over the
	// list's frames to bus A (a reset or other pattern 1 byte; frames to buses B to D, answered FFFFFFFF, none), at most
	// a second. Toukon Retsuden 4's JVS setup reads a reply buffer before that time: answered at once (the answers in
	// place and the DMA over within microseconds) it found the wrong bytes there and showed I/O BOARD ERROR; Flycast with
	// its DMA ending at once shows the same, with the bus's time it runs. The answers wait in rb (512 words: each a
	// header word {its words, its place / 32} and its words); one that does not fit is written at once instead.
	typedef enum logic [4:0] { S_IDLE, S_H1, S_H1W, S_H2, S_H2W, S_FR, S_FRW, S_MIE, S_ANS, S_ANSQ, S_WR, S_NEXT,
	                           S_WAIT, S_OUT, S_OUTH, S_OUTR, S_OUTQ, S_OUTW } st_t;
	st_t st;
	logic [28:0] addr, ra;              // the list; the word being read
	logic [31:0] h1, h2;
	logic [7:0]  fi;                    // frame words read
	logic [8:0]  n, i;                  // the answer's words; the one being written
	logic        nodev;
	logic [31:0] w;
	logic [28:0] wa;
	assign fout_ra = i[7:0];

	(* ramstyle = "M10K, no_rw_check" *) logic [31:0] rb [0:511];
	logic [9:0]  rb_wp;                 // words kept (to 512)
	logic [9:0]  rb_rp;                 // the one being written out
	logic [31:0] rb_q, rb_wd;
	logic        rb_we;
	logic [8:0]  rb_wa;                 // (the place a write set up in the clock before goes to)
	always_ff @(posedge clk)
	begin
		if (rb_we) rb[rb_wa] <= rb_wd;
		rb_q <= rb[rb_rp[8:0]];
	end
	logic        bok;                   // this frame's answer waits in rb
	logic [26:0] cyc;                   // the bus's time, clocks
	logic [7:0]  on;                    // writing out: the answer's words, the one being written
	logic [7:0]  oj;
	logic [28:0] obase;
	localparam logic [26:0] CYC_MAX = 27'd81_000_000;
	function automatic logic [26:0] cyc_add(input logic [26:0] c, input logic [26:0] d);
		logic [27:0] t;
		t = {1'b0, c} + {1'b0, d};
		return (t > {1'b0, CYC_MAX}) ? CYC_MAX : t[26:0];
	endfunction

	wire rd_take = m_rd && !m_busy;
	wire wr_take = m_we && !m_busy;
	wire [8:0]  plen = {1'b0, h1[7:0]} + 9'd1;
	// the word to read in S_H1 / S_H2 / S_FR
	wire [28:0] raddr = addr + ((st == S_H2) ? 29'd4 : (st == S_FR) ? 29'd8 + {19'd0, fi, 2'd0} : 29'd0);
	always_comb
	begin
		m_rd = (st == S_H1 || st == S_H2 || st == S_FR);
		m_we = (st == S_WR || st == S_OUTW);
		m_addr = MAIN_BASE + 26'(m_we ? wa[MAIN_W+2:3] : raddr[MAIN_W+2:3]);
		m_burst = 8'd1;
		m_wdata = {w, w};
		m_be = wa[2] ? 8'hF0 : 8'h0F;
	end
	wire [31:0] rword = ra[2] ? m_rdata[63:32] : m_rdata[31:0];

`ifdef VERILATOR
	// simulation: each transfer and the engine's end
	always_ff @(posedge clk)
	begin
		if (st == S_H1W && m_rvalid) $display("maple: transfer %08X at %08X", rword, ra);
		if (st == S_H2W && m_rvalid) $display("maple:   answer to %08X", rword);
		if (st == S_MIE && f_done) $display("maple:   MIE answered %0d words: %08X (frame %08X %08X %08X %08X)", f_ans,
			fout[0], fin[0], fin[1], fin[2], fin[3]);
		if (st == S_NEXT && h1[31]) $display("maple: list read, answers out after %0d clocks", cyc);
		if (st == S_OUT && rb_rp == rb_wp) $display("maple: done");
	end
`endif
	always_ff @(posedge clk)
	begin
		done <= 1'b0;
		fin_we <= 1'b0;
		f_start <= 1'b0;
		rb_we <= 1'b0;
		if (f_done) f_wait <= 1'b0;
		case (st)
			S_IDLE:
				if (start) begin addr <= {mdstar[28:5], 5'd0}; rb_wp <= 10'd0; rb_rp <= 10'd0; cyc <= 27'd0; st <= S_H1; end
			S_H1: if (rd_take) begin ra <= raddr; st <= S_H1W; end
			S_H1W:
				if (m_rvalid)
				begin
					h1 <= rword;
					if (rword[10:8] != 3'd0 && rword[10:8] != 3'd7) cyc <= cyc_add(cyc, 27'd324);
					st <= (rword[10:8] == 3'd0) ? S_H2 : S_NEXT;
				end
			S_H2: if (rd_take) begin ra <= raddr; st <= S_H2W; end
			S_H2W:
				if (m_rvalid)
				begin
					h2 <= {3'd0, rword[28:5], 5'd0};
					fi <= 8'd0;
					nodev <= h1[17:16] != 2'd0;
					n <= 9'd1; i <= 9'd0;
					if (h1[17:16] != 2'd0)
					begin
						// FFFFFFFF, kept as well (a header and the word) when it fits
						bok <= rb_wp <= 10'd510;
						if (rb_wp <= 10'd510) begin rb_we <= 1'b1; rb_wa <= rb_wp[8:0]; rb_wd <= {8'd1, rword[28:5]}; rb_wp <= rb_wp + 10'd1; end
						st <= S_ANS;
					end
					else st <= S_FR;
				end
			S_FR: if (rd_take) begin ra <= raddr; st <= S_FRW; end
			S_FRW:
				if (m_rvalid)
				begin
					fin_we <= 1'b1; fin_wa <= fi; fin_wd <= mmsel ? rword : swap32(rword);
					fi <= fi + 8'd1;
					if ({1'b0, fi} + 9'd1 == plen)
					begin
						f_words <= plen[7:0];
						f_wait <= 1'b1;
						f_start <= 1'b1;
						st <= S_MIE;
					end
					else st <= S_FR;
				end
			S_MIE:                              // (no answer at all, as Flycast's RS422 commands: nothing written)
				if (f_done)
				begin
					n <= f_ans;
					i <= 9'd0;
					cyc <= cyc_add(cyc, 27'({plen, 2'b00} + 11'd3) * 27'd324 + 27'({f_ans, 2'b00} + 11'd3) * 27'd876);
					bok <= {1'b0, rb_wp} + 11'd1 + {2'd0, f_ans} <= 11'd512;
					if (f_ans != 9'd0 && {1'b0, rb_wp} + 11'd1 + {2'd0, f_ans} <= 11'd512)
					begin
						rb_we <= 1'b1; rb_wa <= rb_wp[8:0]; rb_wd <= {f_ans[7:0], h2[28:5]}; rb_wp <= rb_wp + 10'd1;
					end
					st <= (f_ans == 9'd0) ? S_NEXT : S_ANS;
				end
			S_ANS: st <= S_ANSQ;                 // (the answer's word i is being read: fout_ra follows i)
			S_ANSQ:
			begin
				w <= nodev ? 32'hFFFF_FFFF : (mmsel ? fout_q : swap32(fout_q));
				wa <= h2[28:0] + {18'd0, i, 2'd0};
				if (bok)
				begin
					rb_we <= 1'b1; rb_wa <= rb_wp[8:0]; rb_wd <= nodev ? 32'hFFFF_FFFF : (mmsel ? fout_q : swap32(fout_q));
					rb_wp <= rb_wp + 10'd1;
					i <= i + 9'd1;
					st <= (i + 9'd1 == n) ? S_NEXT : S_ANS;
				end
				else st <= S_WR;
			end
			S_WR:
				if (wr_take)
				begin
					i <= i + 9'd1;
					st <= (i + 9'd1 == n) ? S_NEXT : S_ANS;
				end
			S_NEXT:
			begin
				addr <= addr + ((h1[10:8] == 3'd0) ? {19'd0, plen + 9'd2, 2'd0} : 29'd4);
				st <= h1[31] ? S_WAIT : S_H1;
			end
			S_WAIT:                             // the bus's time
				if (cyc == 27'd0) st <= S_OUT;
				else cyc <= cyc - 27'd1;
			S_OUT:                              // the kept answers into main RAM, then the end
				if (rb_rp == rb_wp) begin done <= 1'b1; st <= S_IDLE; end
				else st <= S_OUTH;              // (rb_q: the header at rb_rp)
			S_OUTH:
			begin
				on <= rb_q[31:24]; obase <= {rb_q[23:0], 5'd0}; oj <= 8'd0;
				rb_rp <= rb_rp + 10'd1;
				st <= S_OUTR;
			end
			S_OUTR: st <= S_OUTQ;               // (rb_q: the word at rb_rp)
			S_OUTQ:
			begin
				w <= rb_q; wa <= obase + {19'd0, oj, 2'd0};
				st <= S_OUTW;
			end
			S_OUTW:
				if (wr_take)
				begin
					oj <= oj + 8'd1;
					rb_rp <= rb_rp + 10'd1;
					st <= (oj + 8'd1 == on) ? S_OUT : S_OUTR;
				end
			default: st <= S_IDLE;
		endcase
		if (rst) begin st <= S_IDLE; f_wait <= 1'b0; rb_wp <= 10'd0; rb_rp <= 10'd0; cyc <= 27'd0; end
	end
endmodule
`default_nettype wire
