// aw2d_rttw.sv: render to texture. The tile core's finished pixels (a tile's rows of 32, left to right) into video memory
// as the game's FB_W_* registers ask, as the chip writes them (Flycast's RenderToTexture puts the same into its VRAM):
// 16 bits a pixel in FB_W_CTRL's pack mode (0 0555 with FB_W_CTRL's K bit, 1 565, 2 4444, 3 1555 with alpha 1 at or
// above FB_W_CTRL's threshold), row y at FB_W_SOF1 + y * FB_W_LINESTRIDE beats, the pixels right of FB_X_CLIP's maximum or below
// FB_Y_CLIP's left as they were. Four pixels a 64-bit beat (the leftmost low), a tile row (8 beats) one burst; pixels
// outside the clip are masked out by the byte enables, a tile row wholly outside is not written.
`default_nettype none
module aw2d_rttw #(
	parameter logic [25:0] VRAM_BASE = 26'h322_0000,  // DDR3 word address of video memory (64-bit path)
	parameter int          BW = 20                    // video memory's beats: address bits (20: 8 MB; the NAOMI's 16 MB: 21)
) (
	input  logic        clk,
	input  logic        rst,
	input  logic [BW-1:0] base,         // FB_W_SOF1, beats into video memory
	input  logic [8:0]  pitch,          // FB_W_LINESTRIDE: beats a row
	input  logic [9:0]  xmax,           // the last column written
	input  logic [9:0]  ymax,           // the last row written
	input  logic [1:0]  fmt,            // FB_W_CTRL's pack mode, 0..3
	input  logic        kbit,           // FB_W_CTRL fb_kval bit 7: 0555's top bit
	input  logic [7:0]  athr,           // FB_W_CTRL fb_alpha_threshold: 1555's alpha bit
	input  logic        in_valid,
	input  logic [9:0]  in_x,           // a tile row's pixels come in order, starting at a multiple of 32
	input  logic [9:0]  in_row,
	input  logic [23:0] in_rgb,
	input  logic [7:0]  in_a,
	output logic        ready,
	output logic        idle,           // nothing gathered or waiting

	output logic        mem_we,
	output logic [25:0] mem_addr,
	output logic [7:0]  mem_burst,
	output logic [63:0] mem_wdata,
	output logic [7:0]  mem_be,
	input  logic        mem_busy
);
	// beats with their byte enables: 64 deep; a beat's RAM is read a clock ahead, so q always holds the beat at rp
	(* ramstyle = "M10K" *) logic [71:0] bm [0:63];
	logic [6:0]  wp, rp;
	logic [71:0] q;
	logic [47:0] acc;                   // the beat's first three pixels
	logic [5:0]  accbe;
	// tile rows' addresses, 8 deep; written a clock after the row's first pixel (the product from registers)
	logic [25:0] am [0:7];
	logic [3:0]  awp, arp;
	logic [2:0]  bcnt;                  // beats of the current burst written
	logic        live;                  // the tile row coming in is written
	logic        an;                    // an address to compute from ar_row, ar_x
	logic [8:0]  ar_row;
	logic [4:0]  ar_x;
	wire  [6:0]  n = wp - rp;
	logic        go, active;
	wire         take = mem_we && !mem_busy;
	wire  [6:0]  rp_n = rp + 7'(take);
	wire  [15:0] px = fmt == 2'd1 ? {in_rgb[23:19], in_rgb[15:10], in_rgb[7:3]} :
	                  fmt == 2'd2 ? {in_a[7:4], in_rgb[23:20], in_rgb[15:12], in_rgb[7:4]} :
	                  {fmt == 2'd3 ? in_a >= athr : kbit, in_rgb[23:19], in_rgb[15:11], in_rgb[7:3]};
	wire         pin = in_x <= xmax;
	wire         first = in_x[4:0] == 5'd0;
	wire         lv = first ? (in_row <= ymax && in_x <= xmax) : live;

	assign ready = n < 7'd40;
	assign idle = (awp == arp) && (n == 7'd0) && !in_valid && !an;
	assign mem_we = active || go;
	assign mem_addr = am[arp[2:0]];
	assign mem_burst = 8'd8;
	assign mem_wdata = q[63:0];
	assign mem_be = q[71:64];

	always_ff @(posedge clk)
	begin
		q <= bm[rp_n[5:0]];
		go <= (awp != arp) && (n >= 7'd8) && !take;
		an <= 1'b0;
		if (an)
		begin
			am[awp[2:0]] <= VRAM_BASE + 26'(base) + {8'd0, 18'(ar_row * pitch)} + {18'd0, ar_x, 3'd0};
			awp <= awp + 4'd1;
		end
		if (in_valid)
		begin
			if (first) live <= lv;
			if (lv)
			begin
				case (in_x[1:0])
					2'd0: begin acc[15:0] <= px; accbe[1:0] <= {2{pin}}; end
					2'd1: begin acc[31:16] <= px; accbe[3:2] <= {2{pin}}; end
					2'd2: begin acc[47:32] <= px; accbe[5:4] <= {2{pin}}; end
					default: begin bm[wp[5:0]] <= {{2{pin}}, accbe, px, acc}; wp <= wp + 7'd1; end
				endcase
				if (first) begin an <= 1'b1; ar_row <= in_row[8:0]; ar_x <= in_x[9:5]; end
			end
		end
		if (take)
		begin
			rp <= rp + 7'd1;
			bcnt <= bcnt + 3'd1;
			active <= bcnt != 3'd7;
			if (bcnt == 3'd7) arp <= arp + 4'd1;
		end
		if (rst)
		begin
			wp <= 7'd0; rp <= 7'd0; awp <= 4'd0; arp <= 4'd0; bcnt <= 3'd0; active <= 1'b0; go <= 1'b0; an <= 1'b0;
			live <= 1'b0;
		end
	end
endmodule
`default_nettype wire
