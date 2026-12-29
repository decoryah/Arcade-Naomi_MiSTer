// Frame-buffer writer: the tile core's finished pixels (a tile's rows of 32, left to right) into the DDR3 frame buffer,
// xRGB8888, two pixels a 64-bit beat (the even one low), a row every 512 beats. A tile row is gathered whole (16 beats)
// and written as one burst. `ready` holds the tile core's sender while the buffer is nearly full.
// 480p (cmp = 1, 2026-12-26): each row's old pixels are read first (the read goes out at the row's first pixel, so its
// latency mostly passes while the row gathers) and every pixel's top byte is written as 1 if its colour is the one it
// overwrote, else 0 (the scan-out, aw2d_scanout.sv, takes a row the renderer had no time to draw from the other
// buffer where these say nothing moved). The old and new beats are compared in a pass of their own into a third
// buffer (sm) the row is written from, so no compare stands between a RAM and the port. In 480i and 240p (cmp = 0) the
// top byte is 0, as before, and nothing is read.
`default_nettype none
module aw2d_fbw (
	input  logic        clk,
	input  logic        rst,
	input  logic [24:0] fb_base,
	input  logic        cmp,            // 480p: mark the unchanged pixels (above); changes only while idle
	input  logic        in_valid,
	input  logic [9:0]  in_x,           // a tile row's pixels come in order, starting at a multiple of 32
	input  logic [9:0]  in_row,         // the frame buffer row (0..479)
	input  logic [23:0] in_rgb,
	output logic        ready,
	output logic        idle,           // nothing gathered or waiting

	output logic        mem_we,
	output logic        mem_rd,
	output logic [24:0] mem_addr,
	output logic [7:0]  mem_burst,
	output logic [63:0] mem_wdata,
	input  logic        mem_busy,
	input  logic        mem_rvalid,
	input  logic [63:0] mem_rdata
);
	// beats: 64 deep (four rows; row r in slots 16 * (r mod 4) on); a beat's RAM is read a clock ahead, so q always
	// holds the beat at rp (the head is written long before a burst starts: one starts only with a whole row there)
	(* ramstyle = "M10K" *) logic [63:0] bm [0:63];   // the new beats
`ifdef AW_HDMI_ONLY
	// the NAOMI's HDMI build (2026-12-26, room): om and sm in LUT RAM (64 bits wide: two RAM blocks each as M10K)
	(* ramstyle = "MLAB" *) logic [63:0] om [0:63];
	(* ramstyle = "MLAB" *) logic [63:0] sm [0:63];
`else
	(* ramstyle = "M10K" *) logic [63:0] om [0:63];   // 480p: the old beats, read back
	(* ramstyle = "M10K" *) logic [63:0] sm [0:63];   // 480p: the new beats with their marks, written from here
`endif
	logic [6:0]  wp, rp;
	logic [63:0] qb, qo, qs;
	logic [31:0] lo;                    // the even pixel of the beat being gathered
	// row bursts: their addresses, 8 deep
	logic [24:0] am [0:7];
	logic [3:0]  awp, arp;
	logic [3:0]  bcnt;                  // beats of the current burst written
	wire  [6:0]  n = wp - rp;
	logic        go;                    // a whole row is waiting (a register: the count went through the arbiter's choice of
	                                    // master into its data mux, -0.29 ns at 81 MHz, 20261125). Cleared by a beat taken, so
	                                    // it never speaks for a row that has just gone
	wire         take = mem_we && !mem_busy;
	wire  [6:0]  rp_n = rp + 7'(take);
	logic        active;
	// 480p: rows (mod 8, as awp[2:0] and wp[6:4]) whose old beats were asked for, are all back, were compared, are
	// in sm; the compare pass's beat and its two clocks
	logic [2:0]  orp, orv, cpr, spr;
	logic [3:0]  ocnt, cpb;
	logic        cp_run, cv;
	logic [5:0]  ca;
	logic        cl;
	// a read only between bursts and never in place of a write asked for (the arbiter keeps a write's master chosen
	// from the clock before); a read not yet taken may give way to one
	assign mem_rd = cmp && (orp != awp[2:0]) && !active && !go;

	assign ready = n < 7'd40;
	assign idle = (awp == arp) && (n == 7'd0) && !in_valid;
	assign mem_we = active || go;
	assign mem_addr = am[mem_rd ? orp : arp[2:0]];
	assign mem_burst = 8'd16;
	assign mem_wdata = cmp ? qs : qb;

	always_ff @(posedge clk)
	begin
		qb <= bm[cmp ? {cpr[1:0], cpb} : rp_n[5:0]];
		qo <= om[{cpr[1:0], cpb}];
		qs <= sm[rp_n[5:0]];
		go <= (cmp ? (spr != arp[2:0]) : ((awp != arp) && (n >= 7'd16))) && !take;
		if (in_valid)
		begin
			if (!in_x[0])
				lo <= {8'd0, in_rgb};
			else
			begin
				bm[wp[5:0]] <= {8'd0, in_rgb, lo};
				wp <= wp + 7'd1;
			end
			if (in_x[4:0] == 5'd0)
			begin
				am[awp[2:0]] <= fb_base + {6'd0, in_row, 9'd0} + {20'd0, in_x[9:5], 4'd0};
				awp <= awp + 4'd1;
			end
		end
		if (take)
		begin
			rp <= rp + 7'd1;
			bcnt <= bcnt + 4'd1;
			active <= bcnt != 4'd15;
			if (bcnt == 4'd15) arp <= arp + 4'd1;
		end
		else if (go && !active)
			active <= 1'b0;
		// 480p: the old beats; the compare pass (a row whose new and old beats are all in: read a beat a clock, the
		// marked beat into sm the clock after)
		if (mem_rd && !mem_busy) orp <= orp + 3'd1;
		if (mem_rvalid)
		begin
			om[{orv[1:0], ocnt}] <= mem_rdata;
			ocnt <= ocnt + 4'd1;
			if (ocnt == 4'd15) orv <= orv + 3'd1;
		end
		cv <= cp_run; ca <= {cpr[1:0], cpb}; cl <= cp_run && cpb == 4'd15;
		if (cp_run)
		begin
			cpb <= cpb + 4'd1;
			if (cpb == 4'd15) begin cp_run <= 1'b0; cpr <= cpr + 3'd1; end
		end
		else if (cmp && cpr != orv && cpr != wp[6:4])
			cp_run <= 1'b1;
		if (cv) sm[ca] <= {7'd0, qb[55:32] == qo[55:32], qb[55:32], 7'd0, qb[23:0] == qo[23:0], qb[23:0]};
		if (cl) spr <= spr + 3'd1;
		if (!cmp)
		begin
			orp <= awp[2:0]; orv <= awp[2:0]; cpr <= awp[2:0]; spr <= awp[2:0]; ocnt <= 4'd0; cpb <= 4'd0;
			cp_run <= 1'b0;
		end
		if (rst)
		begin
			wp <= 7'd0; rp <= 7'd0; awp <= 4'd0; arp <= 4'd0; bcnt <= 4'd0; active <= 1'b0; go <= 1'b0;
			orp <= 3'd0; orv <= 3'd0; cpr <= 3'd0; spr <= 3'd0; ocnt <= 4'd0; cpb <= 4'd0; cp_run <= 1'b0;
			cv <= 1'b0; cl <= 1'b0;
		end
	end
endmodule
`default_nettype wire
