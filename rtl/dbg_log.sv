// dbg_log.sv (debug builds only, AW_DBGLOG): the CPU's register accesses written into a ring in DDR3, read from the
// board's Linux side (/dev/mem at byte 0x20000000 + 8 * word), as sim/sys/tb_aw.cpp's -logregs gives them in
// simulation. Record k (64 bits) at word LOG_BASE + 1 + (k mod 2^17): {field[6:0], write, address[23:0], data[31:0]}
// (field: vertical blanks counted, its low seven bits; the address within area 0). Word LOG_BASE holds the count of
// records written so far, brought up to date whenever nothing waits. A burst of more than 31 accesses loses the rest
// (bit 63 of the count word is then set for good).
`default_nettype none
module dbg_log #(
	parameter logic [25:0] LOG_BASE = 26'h338_0000      // byte 0x39C00000 (free between the backup SRAM and the frame buffer)
) (
	input  logic        clk,
	input  logic        rst,
	input  logic        ev,
	input  logic        ev_we,
	input  logic [23:0] ev_addr,
	input  logic [31:0] ev_data,
	input  logic        vblank,
	output logic        m_rd,
	output logic        m_we,
	output logic [25:0] m_addr,
	output logic [7:0]  m_burst,
	output logic [63:0] m_wdata,
	output logic [7:0]  m_be,
	input  logic        m_busy
);
	(* ramstyle = "MLAB, no_rw_check" *) logic [63:0] ff [0:31];
	logic [5:0]  wp, rp;
	logic [31:0] cnt;
	logic        lost, vb_q, cnt_due;
	logic [6:0]  fld;
	wire         empty = wp == rp;
	wire         full = (wp - rp) == 6'd32;
	wire  [63:0] ff_q = ff[rp[4:0]];
	assign m_rd = 1'b0;
	assign m_burst = 8'd1;
	assign m_be = 8'hFF;
	assign m_we = !rst && (!empty || cnt_due);
	assign m_addr = !empty ? LOG_BASE + 26'd1 + {9'd0, cnt[16:0]} : LOG_BASE;
	assign m_wdata = !empty ? ff_q : {lost, 31'd0, cnt};
	always_ff @(posedge clk)
	begin
		vb_q <= vblank;
		if (vblank && !vb_q) fld <= fld + 7'd1;
		if (ev)
		begin
			if (full) lost <= 1'b1;
			else begin ff[wp[4:0]] <= {fld, ev_we, ev_addr, ev_data}; wp <= wp + 6'd1; end
		end
		if (m_we && !m_busy)
		begin
			if (!empty) begin rp <= rp + 6'd1; cnt <= cnt + 32'd1; cnt_due <= 1'b1; end
			else cnt_due <= 1'b0;
		end
		if (rst) begin wp <= '0; rp <= '0; cnt <= '0; lost <= 1'b0; cnt_due <= 1'b1; fld <= '0; end
	end
endmodule
`default_nettype wire
