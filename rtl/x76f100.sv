// x76f100.sv: the Xicor X76F100 secure serial flash as Flycast models it (core/hw/flashrom/x76f100.*), for the NAOMI:
// one on the main board (the SH-4's port A) and one on the ROM board (its BOARDID registers), docs/naomi.md.
//
// The chip is spoken to bit by bit: each `ev` brings its four lines' new levels (as one register write sets them) and
// they are applied in Flycast's order, CS, RST, SCL, SDA, all in that clock. Passwords are taken but not checked
// (Flycast accepts every one), so only the reset answer (4 bytes) and the 112 data bytes are kept. A write command's
// data bytes go to the array as they come (Flycast writes the eight at once after the eighth: the same contents).
// The first contents are the 132-byte image MAME and Flycast use (answer to reset, write password, read password,
// data), loaded byte by byte through ld_* while the machine is held. The data bytes are a block RAM: the byte a read
// takes is the one the command and byte count name before the event, so it is read every clock ahead of it.
`default_nettype none
module x76f100 (
	input  logic       clk,
	input  logic       rst,
	input  logic       ev,          // the lines below were written
	input  logic       cs_i,
	input  logic       rst_i,
	input  logic       scl_i,
	input  logic       sda_i,
	output logic       sda_o,       // the chip's data line (1 while CS is high)
	input  logic       ld_we,       // the 132-byte image, byte ld_a
	input  logic [7:0] ld_a,
	input  logic [7:0] ld_d
);
	typedef enum logic [2:0] { STOP, RTR, LOAD_CMD, LOAD_PW, VERIFY_PW, READ_DATA, WRITE_DATA } st_t;
	st_t        state;
	logic [7:0] rtr [0:3];
	(* ramstyle = "M10K, no_rw_check" *) logic [7:0] mem [0:127];   // (a block RAM: its read is registered)
	logic       m_we;                   // the RAM's one write port: the loader's bytes, or a written data byte
	logic [6:0] m_wa;
	logic [7:0] m_wd;
	logic [7:0] m_q;                    // the byte at the current command's block and byte count
	logic       l_scl, l_sda, sda, l_rst, l_cs, scl_ch;
	logic [7:0] command, shift, bofs;
	logic [3:0] bitn;

	assign sda_o = l_cs ? 1'b1 : sda;

	// the data byte at the command's block and byte: {valid, offset}
	function automatic logic [7:0] doff(input logic [7:0] cmd, input logic [7:0] bo);
		logic [8:0] o;
		o = {2'd0, cmd[4:1], 3'd0} + {1'b0, bo};
		return (o < 9'd112) ? o[7:0] : 8'hFF;
	endfunction

	always_ff @(posedge clk)
	begin
		logic [7:0] ra;
		if (m_we) mem[m_wa] <= m_wd;
		ra = doff(command, bofs);
		m_q <= mem[ra[6:0]];
	end

	always_ff @(posedge clk)
	begin
		m_we <= 1'b0;
		if (ld_we)
		begin
			if (ld_a < 8'd4) rtr[ld_a[1:0]] <= ld_d;
			else if (ld_a >= 8'd20 && ld_a < 8'd132) begin m_we <= 1'b1; m_wa <= 7'(ld_a - 8'd20); m_wd <= ld_d; end
		end
		if (ev)
		begin
			st_t        st;
			logic       lscl, lsda, s, lrst, lcs, sch;
			logic [7:0] cmd, sh, bo, o;
			logic [3:0] bn;
			st = state; lscl = l_scl; lsda = l_sda; s = sda; lrst = l_rst; lcs = l_cs; sch = scl_ch;
			cmd = command; sh = shift; bo = bofs; bn = bitn;
			// CS
			if (lcs && !cs_i) st = STOP;
			else if (!lcs && cs_i) begin st = STOP; s = 1'b0; end
			lcs = cs_i;
			// RST
			if (rst_i && !lrst && !lcs) begin st = RTR; bn = 4'd0; bo = 8'd0; end
			lrst = rst_i;
			// SCL
			if (!lcs)
				case (st)
					RTR:
						if (lscl && !scl_i)
						begin
							if (bn == 4'd0) sh = rtr[bo[1:0]];
							s = sh[0];
							sh = {1'b0, sh[7:1]};
							bn = bn + 4'd1;
							if (bn == 4'd8) begin bn = 4'd0; bo = (bo == 8'd3) ? 8'd0 : bo + 8'd1; end
						end
					LOAD_CMD, LOAD_PW, VERIFY_PW, WRITE_DATA:
						if (!lscl && scl_i)
						begin
							if (bn < 4'd8)
							begin
								sh = {sh[6:0], lsda};
								bn = bn + 4'd1;
							end
							else
							begin
								s = 1'b0;
								case (st)
									LOAD_CMD: begin cmd = sh; st = LOAD_PW; end
									LOAD_PW:
									begin
										bo = bo + 8'd1;
										if (bo == 8'd8) st = VERIFY_PW;
									end
									VERIFY_PW:
										if (sh == 8'h55)
										begin
											if (cmd[7] && cmd[0]) st = READ_DATA;
											else if (cmd[7] && !cmd[0]) st = WRITE_DATA;
										end
									WRITE_DATA:
									begin
										o = doff(cmd, bo);
										if (cmd != 8'hFC && cmd != 8'hFE && o != 8'hFF) begin m_we <= 1'b1; m_wa <= 7'(o); m_wd <= sh; end
										bo = bo + 8'd1;
										if (bo == 8'd8) bo = 8'd0;
									end
									default: ;
								endcase
								bn = 4'd0;
								sh = 8'd0;
							end
						end
					READ_DATA:
						if (!lscl && scl_i)
						begin
							if (bn < 4'd8)
							begin
								if (bn == 4'd0)
								begin
									o = doff(cmd, bo);
									sh = (o != 8'hFF) ? m_q : 8'd0;     // (cmd and bo are the state's: m_q is that byte)
								end
								s = sh[7];
								sh = {sh[6:0], 1'b0};
								bn = bn + 4'd1;
							end
							else
							begin
								bn = 4'd0;
								s = 1'b0;
								if (!lsda) bo = bo + 8'd1;
							end
						end
					default: ;
				endcase
			sch = (lscl != scl_i);
			lscl = scl_i;
			// SDA
			if (lscl && !sch && !lcs)
			begin
				if (!lsda && sda_i) begin st = STOP; s = 1'b0; end
				if (lsda && !sda_i)
				begin
					if (st == STOP) st = LOAD_CMD;
					bn = 4'd0; bo = 8'd0; sh = 8'd0; s = 1'b0;
				end
			end
			lsda = sda_i;
			state <= st; l_scl <= lscl; l_sda <= lsda; sda <= s; l_rst <= lrst; l_cs <= lcs; scl_ch <= sch;
			command <= cmd; shift <= sh; bofs <= bo; bitn <= bn;
		end
		if (rst)
		begin
			state <= STOP; l_scl <= 1'b0; l_sda <= 1'b0; sda <= 1'b0; l_rst <= 1'b0; l_cs <= 1'b0; scl_ch <= 1'b0;
			command <= 8'd0; shift <= 8'd0; bofs <= 8'd0; bitn <= 4'd0;
		end
	end
endmodule
`default_nettype wire
