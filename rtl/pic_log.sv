// pic_log.sv (the NAOMI's picture timing build only, NAOMI_DBGPIC, 2026-12-16; not for release): where a heavy
// picture's time goes. dbg_log.sv's ring (byte 0x39C00000 + 8 * word, tools/board/awpic.py reads it) without the
// register accesses: a record per event, {field[6:0], 1, FFFFxx, data}, its data the system clock's count when it is
// logged (32 bits at 81 MHz; a clock or a few after the event when several come at once):
//   FFFF40 STARTRENDER, FFFF41 TA_LIST_INIT, FFFF42 the lists built (the list builder's last word written),
//   FFFF43 a field's drawing starts, FFFF44 a render to texture's, FFFF45 and FFFF46 that drawing done,
//   FFFF47 the scan-out at the vblank-in line, FFFF48 vblank-in raised (after the elastic wait), FFFF49 render done
//   raised (Flycast's delay, stretched), FFFF4A the waiting picture shown from this blank on,
//   FFFF50 + l an end of list l at the TA's input (0 opaque, 1 its modifiers, 2 translucent, 3 its modifiers,
//   4 punch-through), FFFF58 + l the list builder reaching it;
// and after each STARTRENDER 13 counters running from reset (32 bits, wrapping), the CPU's as they were at it:
//   FFFF60 the CPU's clocks, FFFF61 its instructions retired, FFFF62 .. FFFF64 the clocks its bus waited (a request
//   not taken, or a read's first beat not back) for main RAM, the TA's area (10000000-13FFFFFF), the rest; in system
//   clocks FFFF65 the TA's input waiting on a full FIFO, FFFF66 on a picture's hand-off, FFFF67 words waiting at the
//   list builder's input, FFFF68 the CPU bus's DDR3 reads waiting for the arbiter, FFFF69 for their first beat;
//   then the CPU's again: FFFF6A the clocks of FFFF62 on a write (its request not taken), FFFF6B those while a
//   second-level miss's lines read ahead arrive behind the CPU's back (sh4_l2.sv's bk_act), FFFF6C the second-level
//   cache's misses (line and single reads not found).
// The CPU's counters cross to the system clock as held copies, taken at a toggle and announced by one back.
`default_nettype none
module pic_log (
	input  logic        clk,
	input  logic        rst,                // the machine's reset (system clock)
	input  logic        clk_cpu,
	input  logic        rst_cpu_n,
	// the CPU's bus (clk_cpu)
	input  logic        c_req_valid,
	input  logic        c_req_ready,
	input  logic        c_req_write,
	input  logic [28:26] c_req_area,
	input  logic        c_rsp_valid,
	input  logic        c_retire,           // an instruction retired
	input  logic        c_l2miss,           // the second-level cache: a read not found
	input  logic        c_bk,               // ... a miss's lines read ahead arriving (sh4_l2.sv bk_act)
	// the system side
	input  logic [16:0] pic,                // holly_pvr.sv dbg_pic
	input  logic        ev_vbi,             // ISTNRM 3: vblank-in raised
	input  logic        ev_rd,              // ISTNRM 2: render done raised
	input  logic [1:0]  tw,                 // holly_pvr.sv dbg_tw: the TA's input waits on a full FIFO, on a hand-off
	input  logic        b_rd,               // the CPU bus's DDR3 master: a read asked, not taken, its first beat
	input  logic        b_busy,
	input  logic        b_rvalid,
	input  logic        vblank,
	// the log's DDR3 master
	output logic        m_rd,
	output logic        m_we,
	output logic [25:0] m_addr,
	output logic [7:0]  m_burst,
	output logic [63:0] m_wdata,
	output logic [7:0]  m_be,
	input  logic        m_busy
);
	logic [31:0] xp_t;                  // the system clock's count
	logic [31:0] xc [0:7];              // the CPU's counters
	logic [31:0] xh [0:7];              // ... as they were at the last STARTRENDER
	logic [31:0] xs [0:4];              // the system side's
	logic        xw_rd;                 // a read taken on the CPU's bus, its first beat not yet back
	logic [1:0]  xw_rg, xw_rq;          // its area; the waiting request's (0 main RAM, 1 the TA's, 2 the rest)
	logic [2:0]  xw_w;                  // this clock waits, by area (one-hot)
	logic        xr_t, xr_c1, xr_c2, xr_c3, xa_t, xa_s1, xa_s2, xa_s3, xm_wait;
	logic [3:0]  xq;                    // the counter record to log next (1 .. 13); 0: none
	logic [12:0] xe, xe_n;              // events waiting to be logged; this clock's (bit k: event k, below)
	logic [2:0]  xe_il, xe_ll;          // the list of the input's end of list waiting, of the list builder's
	logic [3:0]  xk;                    // the lowest event waiting (15: none)
	assign xw_rq = (c_req_area == 3'd3) ? 2'd0 : (c_req_area == 3'd4) ? 2'd1 : 2'd2;
	always_comb
	begin
		xw_w = '0;
		if (c_req_valid && !c_req_ready) xw_w[xw_rq] = 1'b1;
		else if (xw_rd && !c_rsp_valid) xw_w[xw_rg] = 1'b1;
	end
	always_ff @(posedge clk_cpu)
	begin
		xc[0] <= xc[0] + 32'd1;
		if (c_retire) xc[1] <= xc[1] + 32'd1;
		for (int i = 0; i < 3; i++) if (xw_w[i]) xc[2 + i] <= xc[2 + i] + 32'd1;
		if (c_req_valid && !c_req_ready && c_req_write && xw_rq == 2'd0) xc[5] <= xc[5] + 32'd1;
		if (xw_w[0] && c_bk) xc[6] <= xc[6] + 32'd1;
		if (c_l2miss) xc[7] <= xc[7] + 32'd1;
		if (c_req_valid && c_req_ready && !c_req_write) begin xw_rd <= 1'b1; xw_rg <= xw_rq; end
		else if (c_rsp_valid) xw_rd <= 1'b0;
		xr_c1 <= xr_t; xr_c2 <= xr_c1; xr_c3 <= xr_c2;
		if (xr_c2 != xr_c3) begin for (int i = 0; i < 8; i++) xh[i] <= xc[i]; xa_t <= !xa_t; end
		if (!rst_cpu_n) begin for (int i = 0; i < 8; i++) xc[i] <= '0; xw_rd <= 1'b0; end
	end
	// the events, bit k for address FFFF40 + k (11: FFFF50 + l, 12: FFFF58 + l)
	assign xe_n = {pic[9], pic[8], pic[7], ev_rd, ev_vbi, pic[6], pic[5] && pic[4], pic[5] && !pic[4],
		pic[3] && pic[4], pic[3] && !pic[4], pic[2:0]};
	always_comb
	begin
		xk = 4'd15;
		for (int i = 12; i >= 0; i--) if (xe[i]) xk = 4'(i);
	end
	wire         xl_e = xk != 4'd15;            // an event to log
	wire         xl_q = !xl_e && xq != 4'd0;    // else a counter record
	wire  [7:0]  xa = (xk == 4'd11) ? {5'h0A, xe_il} : (xk == 4'd12) ? {5'h0B, xe_ll} : 8'h40 + {4'd0, xk};
	wire  [31:0] xq_d = (xq <= 4'd5) ? xh[3'(xq - 4'd1)] : (xq <= 4'd10) ? xs[3'(xq - 4'd6)] : xh[3'(xq - 4'd6)];
	always_ff @(posedge clk)
	begin
		xp_t <= xp_t + 32'd1;
		xe <= (xe & ~(xl_e ? 13'd1 << xk : 13'd0)) | xe_n;
		if (pic[8]) xe_il <= pic[12:10];
		if (pic[9]) xe_ll <= pic[15:13];
		if (tw[0]) xs[0] <= xs[0] + 32'd1;
		if (tw[1]) xs[1] <= xs[1] + 32'd1;
		if (pic[16]) xs[2] <= xs[2] + 32'd1;
		if (b_rd && b_busy) xs[3] <= xs[3] + 32'd1;
		if (b_rd && !b_busy) xm_wait <= 1'b1;
		else if (b_rvalid) xm_wait <= 1'b0;
		if (xm_wait && !b_rvalid) xs[4] <= xs[4] + 32'd1;
		if (pic[0]) xr_t <= !xr_t;
		xa_s1 <= xa_t; xa_s2 <= xa_s1; xa_s3 <= xa_s2;
		if (xa_s2 != xa_s3) xq <= 4'd1;
		else if (xl_q) xq <= (xq == 4'd13) ? 4'd0 : xq + 4'd1;
		if (rst) begin xe <= '0; xq <= '0; xm_wait <= 1'b0; for (int i = 0; i < 5; i++) xs[i] <= '0; end
	end
	dbg_log u_dbglog (.clk, .rst, .ev(xl_e || xl_q), .ev_we(1'b1),
		.ev_addr({16'hFFFF, xl_e ? xa : 8'h5F + {4'd0, xq}}), .ev_data(xl_e ? xp_t : xq_d),
		.vblank, .m_rd, .m_we, .m_addr, .m_burst, .m_wdata, .m_be, .m_busy);
endmodule
`default_nettype wire
