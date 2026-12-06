// m2crypt.sv: the Sega 315-5881 on the NAOMI's M2 ROM board, the protection channel's read side, as Flycast's
// decrypt.cpp (after MAME's 315-5881_crypt.cpp) does it (docs/naomi.md, "ROM boards").
//
// The game sets a 32-bit address (two halves) and a 16-bit subkey through the ROM board, then reads 16-bit words. Each
// ciphered word comes from the board (f_*: a word address; ROM or the board's RAM, byte-swapped as Flycast's
// ReadCipheredData gives it) and goes through two 4-round Feistel networks keyed by the game's key, the subkey and the
// word's address (one round a clock); the word given out is the decrypted one's low two bits with the previous one's
// upper fourteen. A block starts with a 2-word header: lines and line length; flag bit 17 says compressed. Plain blocks
// are read a word at a time; compressed ones a line at a time (up to 512 bytes) through a bit stream: per run a code
// walked through one of nine trees (by the place in the line), then either a byte from the stream repeated or bytes
// copied from the line before (offset 0, +1 or -1), 1 to 8 of them. Flycast's order of operations is kept, quirks
// included (a block's header after a compressed one may take its top bits from the bits left in the stream).
`default_nettype none
module m2crypt (
	input  logic        clk,
	input  logic        rst,
	input  logic [31:0] key,            // the game's (MAME's ROM_PARAMETER ":rom_board:key")
	input  logic        set_lo,         // the address's low half, its high half, the subkey: wdata
	input  logic        set_hi,
	input  logic        set_sub,
	input  logic [15:0] wdata,
	input  logic        rd,             // a read of the channel (a pulse)
	output logic        rd_done,
	output logic [15:0] rd_data,
	output logic        f_req,          // a ciphered word: held until f_ack
	output logic [31:0] f_addr,
	input  logic        f_ack,
	input  logic [15:0] f_data
);
`include "m2crypt_tables.svh"

	// ---------------------------------------------------------------- state as Flycast keeps it
	logic [31:0] addr;
	logic [15:0] sub;
	logic        ready;
	logic [2:0]  bbit;                  // bufferBit (7..0; 7 after -1)
	logic [3:0]  bbit2;                 // bufferBit2 (0..15)
	logic [15:0] hist;                  // dec_hist
	logic [31:0] hdr;                   // dec_header
	logic [31:0] bpos;                  // buffer_pos
	logic [9:0]  lbpos, lbsize;         // line_buffer_pos, line_buffer_size
	logic        cdone;                 // done_compression
	logic [31:0] blkpos, blksize;       // block_pos, block_size
	logic [8:0]  numlines;              // block_numlines
	logic [15:0] b2a;                   // buffer2a
	logic [15:0] buf_w;                 // buffer[1:0]
	wire         compressed = hdr[17];

	// the subkeys: the game key's and the subkey's part (registered: they change only with the subkey)
	logic [191:0] sk;
	always_ff @(posedge clk) sk <= m2c_sched(key, sub);

	// the line buffers, as Flycast's: the line being made (C) and the one before (P), each of even and odd bytes (256
	// words). At a line's start the whole of C is copied to P (Flycast's memcpy of 512 bytes: bytes past a shorter line
	// keep older lines' values, and a copy may read them)
	logic [7:0]  c_e [0:255], c_o [0:255], p_e [0:255], p_o [0:255];
	logic        lw;                    // a byte written to C
	logic [8:0]  lw_a;                  // its byte index (already ^1)
	logic [7:0]  lw_d;
	logic [7:0]  c_ra, p_ra;            // word indexes read (C: the output or the copy; P: a run copied from it)
	logic [7:0]  cq_e, cq_o, pq_e, pq_o;
	logic        cp_v1, cp_v2;          // the copy C -> P: a word read, a clock on written
	logic        clr_v;                 // the clearing after reset: word clr_a of every buffer
	logic        rd_p;                  // a read asked for while busy (the clearing)
	logic [7:0]  clr_a;
	logic [7:0]  cp_a1, cp_a2;
	always_ff @(posedge clk)
	begin
		// (after a reset both lines are cleared, as Flycast's cryptoReset clears them: clr_v)
		if ((lw && !lw_a[0]) || clr_v) c_e[clr_v ? clr_a : lw_a[8:1]] <= clr_v ? 8'd0 : lw_d;
		if ((lw && lw_a[0]) || clr_v) c_o[clr_v ? clr_a : lw_a[8:1]] <= clr_v ? 8'd0 : lw_d;
		cq_e <= c_e[c_ra]; cq_o <= c_o[c_ra];
		if (cp_v2 || clr_v) begin p_e[clr_v ? clr_a : cp_a2] <= clr_v ? 8'd0 : cq_e; p_o[clr_v ? clr_a : cp_a2] <= clr_v ? 8'd0 : cq_o; end
		pq_e <= p_e[p_ra]; pq_o <= p_o[p_ra];
		cp_a2 <= cp_a1; cp_v2 <= cp_v1;
	end
	logic        p_bsel;
	always_ff @(posedge clk) p_bsel <= p_rb;
	logic        p_rb;                  // the byte read from P: odd
	wire  [7:0]  pq = p_bsel ? pq_o : pq_e;

	// ---------------------------------------------------------------- the sequencer
	typedef enum logic [5:0] {
		S_IDLE, S_CLR, S_DECIDE, S_OUTU, S_OUTC, S_OUTCW, S_OUTCX,
		S_DEC, S_DECW, S_R1, S_R2, S_R3, S_R4, S_R5, S_R6, S_R7, S_R8, S_DECX,
		S_ST0, S_ST1, S_ST2, S_ST3,
		S_EF0, S_EF1, S_EF2,
		S_LF0, S_CPY, S_CPYW, S_LSLOT, S_LBIT, S_LLEAF, S_LBYTE, S_LRUN, S_LCOPY, S_LCOPYW, S_LCOPYX, S_LEND,
		S_GB, S_GBN, S_GB2
	} st_t;
	st_t st, dec_ret, gb_ret, st_ret;
	logic [15:0] enc, dres;             // the ciphered word; get_decrypted_16's result
	logic [7:0]  fa, fb;                // the Feistel halves
	logic [15:0] mid;
	logic [95:0] k2;                    // the second network's subkeys (with the middle result's part)
	logic        gbit;                  // get_compressed_bit's result
	logic [9:0]  li;                    // the line's next byte (i)
	logic [3:0]  slot;
	logic [7:0]  tmp;
	logic [3:0]  cnt, rn;               // a run's bytes; done
	logic [7:0]  rbyte;
	logic [2:0]  rbits;
	logic signed [1:0] roff;

	assign f_addr = addr;
	assign f_req = (st == S_DEC);

	function automatic logic [9:0] wrapadd(input logic [9:0] i, input logic signed [1:0] o, input logic [9:0] n);
		logic [10:0] v;
		v = {1'b0, i} + {{9{o[1]}}, o};
		if (v[10]) v = v + {1'b0, n};                   // -1 from 0
		else if (v >= {1'b0, n}) v = v - {1'b0, n};
		return v[9:0];
	endfunction

	always_ff @(posedge clk)
	begin
		rd_done <= 1'b0;
		lw <= 1'b0;
		if (rd && st != S_IDLE) rd_p <= 1'b1;
		if (set_lo) begin addr[15:0] <= wdata; ready <= 1'b0; end
		if (set_hi) begin addr[31:16] <= wdata; ready <= 1'b0; bbit <= 3'd7; bbit2 <= 4'd15; end
		if (set_sub) begin sub <= wdata; ready <= 1'b0; end
		case (st)
			S_CLR:
			begin
				clr_a <= clr_a + 8'd1;
				if (clr_a == 8'd255) begin clr_v <= 1'b0; st <= S_IDLE; end
			end
			S_IDLE:
				if (rd || rd_p)
				begin
					rd_p <= 1'b0;
					if (!ready) begin st_ret <= S_DECIDE; st <= S_ST0; end
					else st <= S_DECIDE;
				end
			S_DECIDE:
				if (compressed)
				begin
					if (lbpos == lbsize)
					begin
						if (cdone) begin st_ret <= S_LF0; st <= S_ST0; end
						else st <= S_LF0;
					end
					else st <= S_OUTC;
				end
				else st <= (bpos == 32'd2) ? S_EF0 : S_OUTU;
			S_OUTU:                                     // (buffer_pos is 0 here: the word enc_fill read)
			begin
				rd_data <= buf_w;
				bpos <= bpos + 32'd2;
				rd_done <= 1'b1;
				st <= S_IDLE;
			end
			S_OUTC: begin c_ra <= lbpos[8:1]; st <= S_OUTCW; end
			S_OUTCW: st <= S_OUTCX;                     // (the line buffer's read)
			S_OUTCX:
			begin
				rd_data <= {cq_o, cq_e};
				lbpos <= lbpos + 10'd2;
				rd_done <= 1'b1;
				st <= S_IDLE;
			end

			// get_decrypted_16 -> dres, then dec_ret
			S_DEC: if (f_ack) begin enc <= f_data; st <= S_DECW; end
			S_DECW:
			begin
				logic [15:0] a;
				a = m2c_vec1(addr[15:0]);
				fb <= a[15:8];
				fa <= a[7:0] ^ m2c_f1_r0(a[15:8], sk[23:0]);
				st <= S_R1;
			end
			S_R1: begin fb <= fb ^ m2c_f1_r1(fa, sk[47:24]); st <= S_R2; end
			S_R2: begin fa <= fa ^ m2c_f1_r2(fb, sk[71:48]); st <= S_R3; end
			S_R3: begin fb <= fb ^ m2c_f1_r3(fa, sk[95:72]); st <= S_R4; end
			S_R4:
			begin
				logic [15:0] a;
				mid <= {fb, fa};
				k2 <= sk[191:96] ^ m2c_mid({fb, fa});
				a = m2c_vec2(enc);
				fb <= a[15:8];
				fa <= a[7:0];
				st <= S_R5;
			end
			S_R5: begin fa <= fa ^ m2c_f2_r0(fb, k2[23:0]); st <= S_R6; end
			S_R6: begin fb <= fb ^ m2c_f2_r1(fa, k2[47:24]); st <= S_R7; end
			S_R7: begin fa <= fa ^ m2c_f2_r2(fb, k2[71:48]); st <= S_R8; end
			S_R8: begin fb <= fb ^ m2c_f2_r3(fa, k2[95:72]); st <= S_DECX; end
			S_DECX:
			begin
				logic [15:0] d;
				d = m2c_vec3({fb, fa});
				dres <= {hist[15:2], d[1:0]};
				hist <= d;
				addr <= addr + 32'd1;
				st <= dec_ret;
			end

			// cryptoStart, then st_ret
			S_ST0:
			begin
				blkpos <= 32'd0; cdone <= 1'b0; bpos <= 32'd2;
				if (bbit2 < 4'd14) begin hdr <= {14'd0, b2a[1:0], 16'd0}; dec_ret <= S_ST2; st <= S_DEC; end
				else begin hist <= 16'd0; dec_ret <= S_ST1; st <= S_DEC; end
			end
			S_ST1: begin hdr <= {dres, 16'd0}; dec_ret <= S_ST2; st <= S_DEC; end
			S_ST2:
			begin
				logic [31:0] h;
				h = {hdr[31:16], dres};
				hdr <= h;
				numlines <= {1'b0, h[7:0]} + 9'd1;
				blksize <= ({23'd0, h[7:0]} + 32'd1) * ({23'd0, h[16:8]} + 32'd1);
				if (h[17])
				begin
					lbsize <= {1'b0, h[16:8]} + 10'd1;
					lbpos <= {1'b0, h[16:8]} + 10'd1;
					bbit <= 3'd7; bbit2 <= 4'd15;
				end
				ready <= 1'b1;
				st <= S_ST3;
			end
			S_ST3: st <= st_ret;

			// enc_fill (BUFFER_SIZE 2: one word), then the plain output
			S_EF0: begin dec_ret <= S_EF1; st <= S_DEC; end
			S_EF1:
			begin
				buf_w <= dres;
				blkpos <= blkpos + 32'd2;
				if (!compressed && blkpos + 32'd2 == blksize) begin st_ret <= S_EF2; st <= S_ST0; end
				else st <= S_EF2;
			end
			S_EF2: begin bpos <= 32'd0; st <= S_OUTU; end

			// line_fill
			S_LF0: begin c_ra <= 8'd0; cp_v1 <= 1'b1; cp_a1 <= 8'd0; st <= S_CPY; end
			S_CPY:                                      // C -> P, a word a clock
			begin
				c_ra <= c_ra + 8'd1; cp_a1 <= c_ra + 8'd1;
				if (c_ra == 8'd255) begin cp_v1 <= 1'b0; st <= S_CPYW; end
			end
			S_CPYW: if (!cp_v2) begin lbpos <= 10'd0; li <= 10'd0; st <= S_LSLOT; end
			S_LSLOT:
				if (li >= lbsize) st <= S_LEND;
				else
				begin
					if (li == 10'd0) slot <= 4'd0;
					else if (lbsize < 10'd7 || li < lbsize - 10'd7) slot <= 4'd1;
					else slot <= {1'b0, li[2:0]} + 4'd1;
					tmp <= 8'd0;
					gb_ret <= S_LBIT; st <= S_GB;
				end
			S_LBIT:
			begin
				logic [7:0] t;
				t = m2c_tree(slot, gbit, tmp[4:0]);
				tmp <= t;
				if (t[7]) st <= S_LLEAF;
				else begin gb_ret <= S_LBIT; st <= S_GB; end
			end
			S_LLEAF:
				if (tmp == 8'hFF) st <= S_LSLOT;                // (Flycast loops here for ever)
				else
				begin
					cnt <= {1'b0, tmp[2:0]} + 4'd1;
					rn <= 4'd0;
					case (tmp[4:3])
						2'd1: roff <= 2'sd1;
						2'd3: roff <= -2'sd1;
						default: roff <= 2'sd0;
					endcase
					if (tmp[6]) st <= S_LCOPY;
					else begin rbits <= 3'd0; rbyte <= 8'd0; gb_ret <= S_LBYTE; st <= S_GB; end
				end
			S_LBYTE:
			begin
				rbyte <= {rbyte[6:0], gbit};
				rbits <= rbits + 3'd1;
				if (rbits == 3'd7) st <= S_LRUN;
				else begin gb_ret <= S_LBYTE; st <= S_GB; end
			end
			S_LRUN:                                     // a byte count times
			begin
				lw <= 1'b1; lw_a <= li[8:0] ^ 9'd1; lw_d <= rbyte;
				li <= li + 10'd1;
				rn <= rn + 4'd1;
				if (rn + 4'd1 == cnt) st <= S_LSLOT;
			end
			S_LCOPY:                                    // from the line before
			begin
				logic [9:0] w;
				logic [8:0] b;
				w = wrapadd(li, roff, lbsize);
				b = w[8:0] ^ 9'd1;
				p_ra <= b[8:1]; p_rb <= b[0];
				st <= S_LCOPYW;
			end
			S_LCOPYW: st <= S_LCOPYX;                   // (the line buffer's read)
			S_LCOPYX:
			begin
				lw <= 1'b1; lw_a <= li[8:0] ^ 9'd1; lw_d <= pq;
				li <= li + 10'd1;
				rn <= rn + 4'd1;
				st <= (rn + 4'd1 == cnt) ? S_LSLOT : S_LCOPY;
			end
			S_LEND:
			begin
				blkpos <= blkpos + 32'd1;
				if ({23'd0, numlines} == blkpos + 32'd1) cdone <= 1'b1;
				st <= S_OUTC;
			end

			// get_compressed_bit -> gbit, then gb_ret
			S_GB:
				if (bbit2 == 4'd15) begin bbit2 <= 4'd0; dec_ret <= S_GBN; st <= S_DEC; end
				else begin bbit2 <= bbit2 + 4'd1; st <= S_GB2; end
			S_GBN: begin b2a <= dres; bpos <= 32'd0; st <= S_GB2; end
			S_GB2:                                      // buffer2[(buffer_pos & 1) ^ 1]: the high byte at even positions
			begin
				logic [7:0] b;
				b = bpos[0] ? b2a[7:0] : b2a[15:8];
				gbit <= b[bbit];
				if (bbit == 3'd0) bpos <= bpos + 32'd1;
				bbit <= bbit - 3'd1;
				st <= gb_ret;
			end
			default: st <= S_IDLE;
		endcase
		if (rst)
		begin
			st <= S_CLR; clr_v <= 1'b1; clr_a <= 8'd0; rd_p <= 1'b0;
			ready <= 1'b0; addr <= 32'd0; sub <= 16'd0; bbit <= 3'd0; bbit2 <= 4'd0; hist <= 16'd0;
			hdr <= 32'd0; bpos <= 32'd0; lbpos <= 10'd0; lbsize <= 10'd0; cdone <= 1'b0; blkpos <= 32'd0;
			blksize <= 32'd0; b2a <= 16'd0; rbits <= 3'd0; dec_ret <= S_IDLE; cp_v1 <= 1'b0;
		end
	end
endmodule
`default_nettype wire
