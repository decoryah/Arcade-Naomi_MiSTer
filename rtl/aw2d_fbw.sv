// Frame-buffer writer: the tile core's finished pixels (a tile's rows of 32, left to right) into the DDR3 frame buffer,
// xRGB8888, two pixels a 64-bit beat (the even one low), a row every 512 beats. A tile row is gathered whole (16 beats)
// and written as one burst. `ready` holds the tile core's sender while the buffer is nearly full.
`default_nettype none
module aw2d_fbw (
	input  logic        clk,
	input  logic        rst,
	input  logic [24:0] fb_base,
	input  logic        in_valid,
	input  logic [9:0]  in_x,           // a tile row's pixels come in order, starting at a multiple of 32
	input  logic [9:0]  in_row,         // the frame buffer row (0..479)
	input  logic [23:0] in_rgb,
	output logic        ready,
	output logic        idle,           // nothing gathered or waiting

	output logic        mem_we,
	output logic [24:0] mem_addr,
	output logic [7:0]  mem_burst,
	output logic [63:0] mem_wdata,
	input  logic        mem_busy
);
	// beats: 64 deep; a beat's RAM is read a clock ahead, so q always holds the beat at rp (the head is written long before
	// a burst starts: one starts only with a whole row there)
	(* ramstyle = "M10K" *) logic [63:0] bm [0:63];
	logic [6:0]  wp, rp;
	logic [63:0] q;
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

	assign ready = n < 7'd40;
	assign idle = (awp == arp) && (n == 7'd0) && !in_valid;
	assign mem_we = active || go;
	assign mem_addr = am[arp[2:0]];
	assign mem_burst = 8'd16;
	assign mem_wdata = q;

	always_ff @(posedge clk)
	begin
		q <= bm[rp_n[5:0]];
		go <= (awp != arp) && (n >= 7'd16) && !take;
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
		if (rst)
		begin
			wp <= 7'd0; rp <= 7'd0; awp <= 4'd0; arp <= 4'd0; bcnt <= 4'd0; active <= 1'b0; go <= 1'b0;
		end
	end
endmodule
`default_nettype wire
