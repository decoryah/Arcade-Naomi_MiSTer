// aw2d_wcomb.sv: the list builder's writes to DDR3 gathered into bursts. The list builder writes a word at a time: a
// primitive's record (up to 24 consecutive words, an attribute's two in either order), an entry per tile it touches
// (i_ent), at the end of a picture 300 headers in a row. Each word was a write of its own, and while the tile core
// draws (the texture unit reading all but continuously) a write waits for the reads in flight to drain: on the board
// that made the CPU's stream to the tile accelerator three times as slow as the list builder (The Rumble Fish's
// fights, Demolish Fist; tb_pvr -ahead).
//
// Records and headers: the words of one aligned block of eight are collected (in any order); a word for another block
// hands the collected one to be written as one burst. Entries: each tile's go up (opaque) or down (translucent) one
// word at a time, a primitive's to two or three tiles, the next primitive's mostly to the same ones; they go to a
// cache of 16 blocks of eight, a word for a block not there taking the next block in turn (the one there handed on
// first). A block is written from its first word to its last, the words not written with no byte enables. `drain`
// sends everything (the picture's end); idle says nothing is left. All the blocks' words in one RAM (two blocks for
// the records, sixteen for the entries); one flush stage reads a block out of it as a burst, from a queue of four.
`default_nettype none
module aw2d_wcomb #(parameter int AW = 26) (
	input  logic          clk,
	input  logic          rst,
	// the list builder's word
	input  logic          i_valid,
	input  logic [AW-1:0] i_addr,           // in 64-bit words
	input  logic [63:0]   i_data,
	input  logic          i_ent,            // a tile's entry
	output logic          i_ready,
	input  logic          drain,
	output logic          idle,
	// a master of the DDR3 arbiter
	output logic          m_we,
	output logic [AW-1:0] m_addr,
	output logic [7:0]    m_burst,
	output logic [63:0]   m_wdata,
	output logic [7:0]    m_be,
	input  logic          m_busy
);
	localparam int NE = 16;                 // entry blocks
	// the RAM: words 0-127 the entry blocks (block k at 8k), 128-143 the two record blocks
	logic [63:0]   mem [0:143];
	logic [7:0]    wa;
	logic          we;
	logic [7:0]    ra;
	logic [63:0]   rq;
	always_ff @(posedge clk) begin
		if (we) mem[wa] <= i_data;
		rq <= mem[ra];
	end

	// the flush queue: a block's RAM index (0-15 entries, 16-17 records), its address, its words
	typedef struct packed { logic [4:0] blk; logic [AW-4:0] base; logic [7:0] mask; } job_t;
	job_t          q [0:3];
	logic [2:0]    qn;                      // jobs queued (the head being written is q[0])
	logic          push;
	job_t          pj;

	// ---------------------------------------------------------------- records and headers
	logic          rv, rb;                  // collecting, in record block rb (when not: rb is the next one's)
	logic [AW-4:0] rbase;
	logic [7:0]    rmask;
	logic [1:0]    rbusy;                   // a record block queued or being written
	wire           r_same = rv && (i_addr[AW-1:3] == rbase);
	wire           r_tgt = (rv && !r_same) ? !rb : rb;      // the block a record word goes to
	// ---------------------------------------------------------------- entries
	logic [NE-1:0] ev, eq_;                 // holds words; queued or being written
	logic [AW-4:0] etag [0:NE-1];
	logic [7:0]    emask [0:NE-1];
	logic [3:0]    ap;                      // the next block to take
	logic [NE-1:0] e_hit_v;
	always_comb for (int k = 0; k < NE; k++) e_hit_v[k] = ev[k] && !eq_[k] && etag[k] == i_addr[AW-1:3];
	logic          e_hit;
	logic [3:0]    e_k;
	always_comb begin
		e_hit = 1'b0; e_k = 4'd0;
		for (int k = 0; k < NE; k++) if (e_hit_v[k]) begin e_hit = 1'b1; e_k = 4'(k); end
	end
	wire           e_free = !ev[ap];        // the next block is empty (written out)

	// a word is taken when its block is there or can be begun; only one job enters the queue a clock
	wire           q_room = qn != 3'd4;
	wire           r_new_ok = !rbusy[r_tgt] && (!rv || q_room);    // its block is free; the collected one can go
	wire           e_new_ok = e_free;
	assign i_ready = i_ent ? (e_hit || e_new_ok) : (r_same || r_new_ok);
	wire           take = i_valid && i_ready;

	// eviction ahead: the block after the next is handed on early, so a new one is usually ready
	wire  [3:0]    ap1 = ap + 4'd1;

	// ---------------------------------------------------------------- the flush stage
	logic          fv;                      // a burst under way (the queue's head)
	logic [2:0]    fk, fl;                  // its beat, its last
	logic          fd_v;                    // rq holds the beat fk's word
	function automatic [2:0] lo8(input [7:0] m);
		lo8 = 3'd7;
		for (int k = 7; k >= 0; k--) if (m[k]) lo8 = 3'(k);
	endfunction
	function automatic [2:0] hi8(input [7:0] m);
		hi8 = 3'd0;
		for (int k = 0; k < 8; k++) if (m[k]) hi8 = 3'(k);
	endfunction
	wire  [7:0]    blk_base = (q[0].blk[4]) ? (8'd128 + {4'd0, q[0].blk[0], 3'd0}) : {q[0].blk[3:0], 3'b000};
	assign m_we    = fv && fd_v;
	assign m_addr  = {q[0].base, fk};
	assign m_burst = 8'(fl - fk) + 8'd1;
	assign m_wdata = rq;
	assign m_be    = q[0].mask[fk] ? 8'hFF : 8'h00;
	wire           beat = m_we && !m_busy;
	wire           f_done = beat && fk == fl;

	// the RAM's read address: the beat being presented, or the next one once it goes
	always_comb begin
		ra = blk_base + {5'd0, fk};
		if (beat && fk != fl) ra = blk_base + {5'd0, fk} + 8'd1;
		if (!fv && qn != 3'd0) ra = blk_base + {5'd0, lo8(q[0].mask)};
	end

	// the RAM's write
	always_comb begin
		we = take;
		if (i_ent) wa = {(e_hit ? e_k : ap), i_addr[2:0]};
		else       wa = 8'd128 + {4'd0, r_tgt, i_addr[2:0]};
	end

	// which job enters the queue this clock: a record block handed on (by a word for another block, a full block,
	// or drain), else an entry block evicted (the next one in turn, for a word that missed or ahead of need), else on
	// drain an entry block that holds words
	logic          r_move, e_move;
	logic [3:0]    e_mk;
	always_comb begin
		r_move = rv && q_room &&
		         ((take && !i_ent && !r_same) || (!(take && !i_ent) && (rmask == 8'hFF || drain)));
		e_move = 1'b0; e_mk = ap;
		if (!r_move && q_room) begin
			if (ev[ap] && !eq_[ap]) begin e_move = 1'b1; e_mk = ap; end
			else if (ev[ap1] && !eq_[ap1]) begin e_move = 1'b1; e_mk = ap1; end
			else if (drain)
				for (int k = NE - 1; k >= 0; k--) if (ev[k] && !eq_[k]) begin e_move = 1'b1; e_mk = 4'(k); end
		end
		push = r_move || e_move;
		pj.blk  = r_move ? {4'b1000, rb} : {1'b0, e_mk};
		pj.base = r_move ? rbase : etag[e_mk];
		// an entry word taken into the very block queued this clock (a hit: the block is not marked queued until the
		// clock's end) goes with it; without this its bit was left out and the word never written (2026-12-01: the
		// board's wrong pictures with the first version, tb_wcomb: about 150 entries lost in 350,000)
		pj.mask = r_move ? rmask
		        : (emask[e_mk] | ((take && i_ent && e_hit && e_k == e_mk) ? (8'd1 << i_addr[2:0]) : 8'd0));
	end
	assign idle = !rv && ev == '0 && qn == 3'd0 && !i_valid;

	always_ff @(posedge clk) begin
		// the queue: the head leaves when its burst is done; a job joins at the end
		begin
			logic [2:0] n;
			n = qn;
			if (f_done) begin
				for (int k = 0; k < 3; k++) q[k] <= q[k + 1];
				n = n - 3'd1;
			end
			if (push) q[f_done ? n : qn] <= pj;
			if (push) n = n + 3'd1;
			qn <= n;
		end
		// the flush stage
		if (!fv) begin
			if (qn != 3'd0) begin fv <= 1'b1; fk <= lo8(q[0].mask); fl <= hi8(q[0].mask); fd_v <= 1'b0; end
		end else begin
			if (!fd_v) fd_v <= 1'b1;                    // the head's first word arrives from the RAM
			if (beat) fk <= fk + 3'd1;
			if (f_done) begin
				fv <= 1'b0; fd_v <= 1'b0;
				if (q[0].blk[4]) rbusy[q[0].blk[0]] <= 1'b0;
				else begin ev[q[0].blk[3:0]] <= 1'b0; eq_[q[0].blk[3:0]] <= 1'b0; end
			end
		end
		// a job queued: its block is busy
		if (r_move) begin rbusy[rb] <= 1'b1; rv <= 1'b0; rb <= !rb; end
		if (e_move) eq_[e_mk] <= 1'b1;
		// a record word
		if (take && !i_ent) begin
			if (r_same) rmask <= rmask | (8'd1 << i_addr[2:0]);
			else begin rv <= 1'b1; rbase <= i_addr[AW-1:3]; rmask <= 8'd1 << i_addr[2:0]; end
		end
		// an entry word
		if (take && i_ent) begin
			if (e_hit) emask[e_k] <= emask[e_k] | (8'd1 << i_addr[2:0]);
			else begin
				ev[ap] <= 1'b1; etag[ap] <= i_addr[AW-1:3]; emask[ap] <= 8'd1 << i_addr[2:0];
				ap <= ap + 4'd1;
			end
		end
		if (rst) begin
			rv <= 1'b0; rb <= 1'b0; rbusy <= 2'd0; ev <= '0; eq_ <= '0; ap <= 4'd0; qn <= 3'd0; fv <= 1'b0; fd_v <= 1'b0;
		end
	end
endmodule
`default_nettype wire
