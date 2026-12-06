// bg_bias.sv: the background plane's depth as Flycast's FillBGP makes it: max(ISP_BACKGND_D - 1e-6, 1e-11) in single
// precision, rounded to nearest even. Four clocks from `go` to `done`; for a positive normal D larger than 1e-6 an exact
// subtraction, +infinity stays, anything else (zero, negative, smaller, denormal, NaN) gives 1e-11. (A sky drawn at exactly the
// background's depth is hidden without the bias: Samurai Shodown VI.)
`default_nettype none
module bg_bias (
	input  logic        clk,
	input  logic        go,
	input  logic [31:0] d,
	output logic        done,
	output logic [31:0] q
);
	localparam logic [31:0] B = 32'h3586_37BD;      // 1e-6
	localparam logic [31:0] MIN = 32'h2D2F_EBFF;    // 1e-11
	logic [3:0]  ph;
	logic        big;                               // D > 1e-6, positive and normal
	logic        inf;
	logic [7:0]  ea;
	logic [26:0] ma, mb;                            // 1.m with guard, round, sticky
	logic [26:0] df;
	logic [4:0]  lz;
	always_ff @(posedge clk)
	begin
		ph <= {ph[2:0], go};
		done <= ph[3];
		// 1: align
		if (go)
		begin
			logic [7:0] sh;
			logic [49:0] w;
			big <= !d[31] && d[30:23] != 8'd0 && d[30:23] != 8'hFF && d[30:0] > B[30:0];
			ea <= d[30:23];
			inf <= d == 32'h7F80_0000;
			ma <= {1'b1, d[22:0], 3'b000};
			sh = d[30:23] - B[30:23];
			w = {1'b1, B[22:0], 26'd0} >> ((sh > 8'd30) ? 8'd30 : sh);
			mb <= {w[49:24], |w[23:0]};
		end
		// 2: subtract
		if (ph[0]) df <= ma - mb;
		// 3: normalize
		if (ph[1])
		begin
			logic [4:0] z;
			z = 5'd26;
			for (int i = 0; i < 27; i++) if (df[i]) z = 5'(26 - i);
			lz <= z;
		end
		// 4: round to nearest even, and the floor at 1e-11
		if (ph[2])
		begin
			logic [26:0] n;
			logic [23:0] m;
			logic [8:0]  e;
			logic        rnd;
			n = df << lz;
			rnd = n[2] && (n[1] || n[0] || n[3]);
			m = {1'b0, n[25:3]} + {23'd0, rnd};
			e = {1'b0, ea} - {4'd0, lz} + {8'd0, m[23]};
			if (inf) q <= 32'h7F80_0000;
			else if (!big || df == 27'd0 || e[8] || e == 9'd0) q <= MIN;
			else
			begin
				logic [31:0] r;
				r = {1'b0, e[7:0], m[22:0]};
				q <= (r < MIN) ? MIN : r;
			end
		end
	end
endmodule
`default_nettype wire
