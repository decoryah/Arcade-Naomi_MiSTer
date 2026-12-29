// fsca_unit.sv: the sine table that FSCA reads (rtl/sh4/int_pipe.sv: two longword loads at physical 0x18000000 + 4 * i,
// i = FPUL[15:0] for the sine and (FPUL + 0x4000) & 0xFFFF for the cosine), computed: sin(i * 2pi / 65536) as a single-
// precision float, from a quarter-wave table of 1024 entries (fsca_quarter.hex, tools/sh4_fsca/mkquarter.py) and a
// linear step between entries, rounded to nearest. Within about 2^-21 of the sine (the chip's own FSCA is within
// about 2^-22; Flycast's measured table is not shipped). sin(0x8000 + j) = -sin(j), so sin(0x8000) is -0, as the chip's
// table has it. A register device of aw_bus.sv: a read strobe, the answer six clocks later.
`default_nettype none
module fsca_unit (
	input  logic        clk,
	input  logic        rst,
	input  logic        req,
	input  logic [28:0] addr,
	output logic        ack,
	output logic [31:0] rdata
);
	(* ramstyle = "M10K" *) logic [30:0] tq [0:1023];
	initial $readmemh("fsca_quarter.hex", tq);

	logic [5:0]  ph;                    // the steps: read T[k], read T[k+1], take T[k+1], interpolate, normalize, round
	// The leading one of a value not 0 lies in bits 30 to 16 (the least, 0x1921F, is sin(2pi / 65536); every one of
	// the 65,536 was checked), so the shift that brings it to bit 30 is 0 to 14 (2026-12-25, room: one of 0 to 30, and the
	// leading one looked for in all 31 bits). The exponent is then 127 - the shift (97 + the position before).
	logic [3:0]  ns;                    // the shift (14 for 0, whose answer does not use it)
	logic [30:0] nm;                    // the value shifted to bit 30
	logic [14:0] x;                     // the angle folded into 0..0x4000
	logic        neg;
	logic [30:0] t0, t1, q;
	logic [30:0] v;

	wire [15:0] i = addr[17:2];
	wire [10:0] kk = x[14:4];

	always_ff @(posedge clk)
	begin
		ack <= 1'b0;
		ph <= {ph[4:0], 1'b0};
		if (req)
		begin
			x <= i[14] ? 15'h4000 - {1'b0, i[13:0]} : {1'b0, i[13:0]};
			neg <= i[15];
			ph <= 6'b000001;
		end
		// T[k] (k = 1024 only at the quarter: 1.0)
		q <= tq[ph[0] ? kk[9:0] : kk[9:0] + 10'd1];
		if (ph[1]) t0 <= (kk == 11'd1024) ? 31'h4000_0000 : q;
		if (ph[2]) t1 <= (kk >= 11'd1023) ? 31'h4000_0000 : q;
		if (ph[3]) v <= t0 + 31'((({1'b0, t1} - {1'b0, t0}) * x[3:0]) >> 4);
		if (ph[4])
		begin
			logic [3:0] s;
			s = 4'd14;
			for (int b = 17; b < 31; b++) if (v[b]) s = 4'(30 - b);
			ns <= s;
			nm <= v << s;
		end
		if (ph[5])
		begin
			logic [23:0] mr;
			logic [7:0]  e;
			mr = {1'b0, nm[29:7]} + {23'd0, nm[6]};
			e = {4'b0111, ~ns} + {7'd0, mr[23]};                // 127 - ns (+ 1 where the rounding carries)
			rdata <= (v == 31'd0) ? {neg, 31'd0} : {neg, e, mr[22:0]};
			ack <= 1'b1;
		end
		if (rst) begin ph <= '0; ack <= 1'b0; end
	end
	// synthesis translate_off
	always_ff @(posedge clk)
		if (ph[4] && v != 31'd0 && v[30:16] == 15'd0) $fatal(1, "fsca_unit: a value below 2^16");
	// synthesis translate_on
endmodule
`default_nettype wire
