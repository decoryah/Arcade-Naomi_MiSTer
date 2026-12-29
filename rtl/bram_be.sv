// bram_be.sv: a simple dual-port block RAM with byte enables (one write port, one registered read port), built as
// 16-bit lanes, each its own RAM with two explicit byte enables: the form Quartus 17 infers as M10K at any width (a
// packed array with a loop over many byte enables came out as registers). With RE the read port reads only where re is
// set and holds its data (the M10K's read enable); with OREG its output register follows (2026-12-25, room: the AICA's
// sequencer copy then needs no register file of its own beside it).
`default_nettype none
module bram_be #(
	parameter int W = 32,               // a multiple of 16 (of 32 with LANE 32)
	parameter int D = 64,
	parameter int LANE = 16,            // 32: lanes of four bytes (a shallow, wide memory then takes a block a 32 bits,
	                                    // not one a 16: the AICA's 64 x 288 voice registers were 36 blocks a copy)
	parameter int AW = $clog2(D),
	parameter bit RE = 0,               // 1: a read only where re is set; the read data held until the next one
	parameter bit OREG = 0              // 1: the read port's output register as well (rq a clock later; LANE 32 only)
) (
	input  logic              clk,
	input  logic              we,
	input  logic [AW-1:0]     wa,
	input  logic [W/8-1:0]    be,
	input  logic [W-1:0]      wd,
	input  logic [AW-1:0]     ra,
	input  logic              re,       // (with RE; else not used and may be left open)
	output logic [W-1:0]      rq
);
	wire rd = !RE || re;
	genvar l;
	generate if (LANE == 32) begin : g_w32
		for (l = 0; l < W / 32; l = l + 1) begin : g_lane
`ifdef VERILATOR
			logic [3:0][7:0] m [0:D-1];
			always_ff @(posedge clk)
			begin
				if (we && be[4 * l]) m[wa][0] <= wd[32 * l +: 8];
				if (we && be[4 * l + 1]) m[wa][1] <= wd[32 * l + 8 +: 8];
				if (we && be[4 * l + 2]) m[wa][2] <= wd[32 * l + 16 +: 8];
				if (we && be[4 * l + 3]) m[wa][3] <= wd[32 * l + 24 +: 8];
			end
			if (OREG) begin : g_oreg
				logic [31:0] lq;
				always_ff @(posedge clk) begin
					if (rd) lq <= m[ra];
					rq[32 * l +: 32] <= lq;
				end
			end else begin : g_q
				always_ff @(posedge clk) if (rd) rq[32 * l +: 32] <= m[ra];
			end
`else
			// named outright: inferred, Quartus 17 makes a RAM of every byte, and each takes a block of its own
			altsyncram #(
				.operation_mode("DUAL_PORT"), .width_a(32), .widthad_a(AW), .numwords_a(D),
				.width_byteena_a(4), .byte_size(8), .width_b(32), .widthad_b(AW), .numwords_b(D),
				.address_reg_b("CLOCK0"), .outdata_reg_b(OREG ? "CLOCK0" : "UNREGISTERED"),
				.rdcontrol_reg_b(RE ? "CLOCK0" : "CLOCK1"),     // (CLOCK1, the default: no read enable)
				.read_during_write_mode_mixed_ports("OLD_DATA"), .ram_block_type("M10K"),
				.intended_device_family("Cyclone V"), .lpm_type("altsyncram")
			) u_ram (
				.clock0(clk), .wren_a(we), .address_a(wa), .data_a(wd[32 * l +: 32]), .byteena_a(be[4 * l +: 4]),
				.address_b(ra), .rden_b(rd), .q_b(rq[32 * l +: 32])
			);
`endif
		end
	end else begin : g_w16
		for (l = 0; l < W / 16; l = l + 1) begin : g_lane
			(* ramstyle = "M10K, no_rw_check" *) logic [1:0][7:0] m [0:D-1];
			always_ff @(posedge clk)
			begin
				if (we && be[2 * l]) m[wa][0] <= wd[16 * l +: 8];
				if (we && be[2 * l + 1]) m[wa][1] <= wd[16 * l + 8 +: 8];
				if (rd) rq[16 * l +: 16] <= m[ra];
			end
		end
	end endgenerate
endmodule
`default_nettype wire
