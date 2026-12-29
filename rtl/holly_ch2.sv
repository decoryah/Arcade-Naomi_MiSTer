// holly_ch2.sv: the channel-2 DMA, as Flycast's DMAC_Ch2St (dmac.cpp) does it: started by Holly's SB_C2DST, it moves
// SB_C2DLEN bytes from main RAM at the SH-4's SAR2 to SB_C2DSTAT:
//   - 0x10000000-0x10FFFFE0 (and the mirror at 0x12...): the tile accelerator's FIFO, as a stream of 32-bit words
//     (below 0x10800000 the polygon path; above it the YUV converter: on the NAOMI, Flycast's YUV_data (pvr_mem.cpp),
//     below; on the Atomiswave its words are read and dropped, no game of the ten sends any);
//   - 0x11000000-0x11FFFFE0 (and 0x13...): video memory over the texture path, 64 bits wide when SB_LMMODE0 (SB_LMMODE1
//     for 0x13...) is 0, else 32 bits wide (each longword at 32-bit offset o lands in bank o[22], at 64-bit word
//     o[21:2], Flycast's pvr_map32).
// As Flycast: the source must be area 3 (else done at once and nothing moved); DMAOR must read 0x8201 under 0xFFFF8201
// (else nothing happens at all, and SB_C2DST stays 1); the texture path leaves SB_C2DSTAT at the end of what it wrote,
// as a 0xA4/0xA5 address, the FIFO path leaves it as it was. The engine's done is Holly's (ISTNRM bit 19, SB_C2DST and
// SB_C2DLEN 0) and the DMAC's (TE, DMATCR2 0, SAR2 advanced by `moved`).
//
// Memory: main RAM and video memory in DDR3 (64-bit words; MAIN_BASE, VRAM_BASE, the video memory in the 64-bit path's
// layout). Reads go in bursts of up to 16 beats that do not cross a 128-byte line of the source (nor, for the texture
// path, of the destination) into a 32-beat FIFO. The FIFO path reads ahead while the stream drains; the texture path
// reads a chunk, then writes it as one burst (twice its beats on the 32-bit path, each beat one longword in its bank's
// half), then goes on.
//
// The PVR DMA (Holly's SB_PDST, as Flycast's do_pvr_dma, pvr_sb_regs.cpp) runs on the same texture path: SB_PDLEN bytes
// between main RAM at SB_PDSTAR and video memory at SB_PDSTAP (0x04/0x06...: the 64-bit path, 0x05/0x07...: the 32-bit
// path), into video memory when SB_PDDIR is 0 and back into main RAM when it is 1: then a chunk is read from video
// memory (on the 32-bit path one longword a beat, from its bank's half, two of them packed into each beat of main RAM)
// and written to main RAM as one burst. As Flycast: DMAOR must read 0x8201 (else nothing at all, SB_PDST stays 1),
// SB_PDEN is not looked at, and the done is SB_PDST 0 and ISTNRM bit 11 (pd_done); the DMAC's channel 0 is not
// touched here (Flycast sets its SAR0, TE and DMATCR0; Trigger Heart Exelica, the one game known to use it, never
// reads them). A start that comes while the other kind runs waits for it. Trigger Heart Exelica copies its last
// picture back into main RAM this way at the end of its demo (2026-12-22: it waited there for the done forever).
`default_nettype none
module holly_ch2
	import aw_pkg::*;
#(
	parameter logic [25:0] MAIN_BASE = 26'h300_0000,
	parameter logic [25:0] VRAM_BASE = 26'h320_0000
) (
	input  logic        clk,
	input  logic        rst,

	input  logic        start,          // holly_sb c2d_start
	input  logic [31:0] sar2,           // the SH-4's DMAC channel 2 and DMAOR
	input  logic [31:0] dmaor,
	input  logic [31:0] c2dstat,        // holly_sb's SB_C2DSTAT, SB_C2DLEN, SB_LMMODE0/1
	input  logic [31:0] c2dlen,
	input  logic        lmmode0,
	input  logic        lmmode1,
	output logic        done,           // one clock
	output logic [31:0] stat_end,       // SB_C2DSTAT after the transfer (with done)
	output logic [31:0] moved,          // bytes (with done)
	output logic        busy,

	// the PVR DMA: holly_sb's SB_PDST start and SB_PDSTAP, SB_PDSTAR, SB_PDLEN, SB_PDDIR; its done (one clock)
	input  logic        pd_start,
	input  logic [24:5] pdstap,
	input  logic [24:5] pdstar,
	input  logic [23:5] pdlen,
	input  logic        pddir,
	output logic        pd_done,

	// the YUV converter's registers (holly_pvr: TA_YUV_TEX_BASE, TA_YUV_TEX_CTRL's sizes, a start over) and its count
	// and done (TA_YUV_TEX_CNT; ISTNRM bit 6, one clock): the NAOMI only
	input  logic [23:0] yuv_base,
	input  logic [11:0] yuv_size,
	input  logic        yuv_init,
	output logic [15:0] yuv_cnt,
	output logic        yuv_done,

	output logic        ta_valid,       // the tile accelerator's FIFO input
	input  logic        ta_ready,
	output logic [31:0] ta_data,

	output logic        m_rd,           // DDR3 (aw_ddrarb)
	output logic        m_we,
	output logic [25:0] m_addr,
	output logic [7:0]  m_burst,
	output logic [63:0] m_wdata,
	output logic [7:0]  m_be,
	input  logic        m_busy,
	input  logic        m_rvalid,
	input  logic [63:0] m_rdata
);
	typedef enum logic [2:0] { S_IDLE, S_FIFO, S_TRD, S_TWAIT, S_TWR, S_END, S_YOUT } st_t;
	st_t st;
	typedef enum logic [1:0] { P_POLY, P_YUV, P_T64, P_T32 } path_t;
	path_t path;

`ifdef NAOMI
	localparam int SRCW = 22;           // main RAM 32 MB, video memory 16 MB (docs/naomi.md)
	localparam int DSTW = 22;
`else
	localparam int SRCW = 21;
	localparam int DSTW = 21;
`endif
	logic [SRCW-1:0] src_w;             // the next source beat to read (64-bit word of main RAM)
	logic [21:0] rd_left;               // beats still to read
	logic [DSTW-1:0] dst_w;             // texture path: the next beat's 64-bit word (T64) or longword index (T32)
	logic [31:0] len, stat0;

	// the FIFO: 32 beats. no_rw_check: without it Quartus left it uninferred ("unsupported read-during-write
	// behavior": 2,048 flip-flops and their read multiplexers, about 1,000 ALMs). A beat is never written where the head
	// is read while the head is used: the FIFO path reads the head only with fn != 0 and asks for no more than fills it
	// (so nothing comes while it is full), the texture path writes a chunk out only after all its beats came.
	(* ramstyle = "MLAB, no_rw_check" *) logic [63:0] fm [0:31];
	logic [5:0]  fwp, frp;
	logic [5:0]  pend;                  // beats asked for and not yet come
	wire  [5:0]  fn = fwp - frp;        // beats in the FIFO
	logic        half;                 // FIFO path: the high longword of the head beat is next; T32: the same, written
	logic [5:0]  wleft;                 // texture path: beats of the write burst still to give
	logic [5:0]  cbeats;                // texture path: source beats of the chunk (back into main RAM: its beats)
	logic        c2_go, pd_go;          // a start not yet taken
	logic        pv;                    // this transfer is the PVR DMA
	logic        rev;                   //   from video memory back into main RAM (SB_PDDIR 1)
	logic        rhalf;                 // rev on the 32-bit path: a beat's longword is waiting for its pair in rlo
	logic [31:0] rlo;

	// the burst that may be asked for next: up to 16 beats, within the source's 128-byte line (and the destination's)
	logic [4:0] n_src, n_dst, n_go;
	// registered (81 MHz): its inputs change only when a burst is asked for or the destination moves, and no burst is
	// asked for in the clock after (settle)
	logic [4:0] n_q;
	logic       settle;
	logic       rq;
	always_comb
	begin
		n_src = 5'd16 - {1'b0, src_w[3:0]};
		// T32: the chunk's 2n longwords stay within 32 (so within a bank); one subtract (2026-12-26, room)
		n_dst = 5'd16 - ((path == P_T64) ? {1'b0, dst_w[3:0]} : (path == P_T32) ? {1'b0, dst_w[4:1]} : 5'd0);
		n_go = (n_src < n_dst) ? n_src : n_dst;
		if ({17'd0, n_go} > rd_left) n_go = rd_left[4:0];
	end

	wire rd_take = m_rd && !m_busy;
	wire wr_take = m_we && !m_busy;
	// the beats pending next: less the one coming, and plus a burst if it is taken. Both sums are made and the take
	// (the arbiter's busy, from every master's request) only chooses between them: with the take before the sum's carry
	// chain this was the system clock's slowest path in fits such as ky14 (cart DMA's state -> pend, -0.294 ns)
	wire [5:0] pend_rv = pend - {5'd0, m_rvalid};
	wire [5:0] pend_tk = pend_rv + {1'b0, n_q};
	// (S_FIFO, S_TWAIT, S_YOUT: one next value; no burst is asked for in the last two, 2026-12-26, room)
	wire [5:0] pend_n = rd_take ? pend_tk : pend_rv;
	wire pop_ta = (st == S_FIFO) && ta_valid && ta_ready;
	wire [63:0] head = fm[frp[4:0]];

	assign ta_valid = (st == S_FIFO) && (fn != 6'd0) && (path == P_POLY);
	assign ta_data = half ? head[63:32] : head[31:0];
`ifdef NAOMI
	// The YUV converter, as Flycast's YUV_data and YUV_ConvertMacroBlock (pvr_mem.cpp): the stream comes in macroblocks
	// of 384 bytes (48 beats: U 8 x 8, V 8 x 8, then the luma's four 8 x 8 blocks, left top, right top, left bottom,
	// right bottom), each written to video memory (the 64-bit path) as 16 lines of 16 YUV 4:2:2 pixels (U Y0 V Y1 a
	// pair) in a picture (TA_YUV_TEX_CTRL's macroblocks across) x 16 pixels wide, from TA_YUV_TEX_BASE on, a
	// macroblock row after the other; TA_YUV_TEX_CNT counts them and the last of (across) x (down) raises ISTNRM bit 6.
	// A macroblock may straddle two transfers. The converter starts over when TA_YUV_TEX_BASE, TA_YUV_TEX_CTRL or
	// STARTRENDER is written, or when data comes after the last macroblock. Flycast's other forms (512-byte YUV 4:2:2
	// macroblocks, TA_YUV_TEX_CTRL bit 24; one texture a macroblock, bit 16) are not supported there either: as 384 and
	// one picture here. Toukon Retsuden 4 and WWF Royal Rumble play MPEG Sofdec movies this way (2026-12-05: Toukon's
	// intro waited for its bit 6, which this core did not raise). Each macroblock: the beats into `yb` as they come,
	// then the reads asked for are let in (pend 0), then for each line its U and V lines and two luma lines are read
	// (5 clocks) and its four beats written as one burst.
	(* ramstyle = "M10K, no_rw_check" *) logic [63:0] yb [0:47];
	logic [63:0] yb_q, y_u, y_v, y_l, y_r;
	logic [5:0]  yi, yra;
	logic [1:0]  yph;                   // S_YOUT: 0 wait for the reads asked for, 1 read a line's beats, 2 write it
	logic [2:0]  yk;
	logic [3:0]  yr;                    // the macroblock's line
	logic [1:0]  ywb;                   // the line's beat being written
	logic [20:0] ymb, yrow0, yla;       // 64-bit words: the macroblock, its macroblock row's start, the line
	logic [5:0]  yux, yu;               // the macroblock across, macroblocks across - 1
	logic [8:0]  ypitch;                // a picture line in 64-bit words: 4 a macroblock across
	logic [12:0] ycnt, yblocks;
	wire  ypop = (st == S_FIFO) && (fn != 6'd0) && (path == P_YUV);
	wire  [5:0] yll = 6'd16 + {1'b0, yr[3], 1'b0, yr[2:0]};       // the line's left luma beat
	always_comb
		case (yk)
			3'd0: yra = {3'd0, yr[3:1]};                            // its U line
			3'd1: yra = 6'd8 + {3'd0, yr[3:1]};                     // its V line
			3'd2: yra = yll;
			default: yra = yll + 6'd8;
		endcase
	// the beat ywb of the line: pixels 4 ywb to 4 ywb + 3, bytes U Y V Y U Y V Y
	wire [15:0] ybu = y_u[16*ywb +: 16];
	wire [15:0] ybv = y_v[16*ywb +: 16];
	wire [31:0] yby = ywb[1] ? (ywb[0] ? y_r[63:32] : y_r[31:0]) : (ywb[0] ? y_l[63:32] : y_l[31:0]);
	wire [63:0] y_beat = {yby[31:24], ybv[15:8], yby[23:16], ybu[15:8], yby[15:8], ybv[7:0], yby[7:0], ybu[7:0]};
	assign yuv_cnt = {3'd0, ycnt};
	wire step = pop_ta;
`else
	// a YUV-path word is taken here and dropped
	wire pop_yuv = (st == S_FIFO) && (fn != 6'd0) && (path == P_YUV);
	wire step = (path == P_YUV) ? pop_yuv : pop_ta;
	assign yuv_cnt = '0;
	assign yuv_done = 1'b0;
`endif

	assign busy = (st != S_IDLE);
	// the bytes moved: len itself (2026-12-26, room: a register took it at S_END). Its one reader, cpu_bridge.sv, takes
	// it with done, and len changes only when the next transfer is taken, in S_IDLE, from the clock after done on.
	assign moved = len;
	// synthesis translate_off
	logic [31:0] moved_q;               // (the register it was, to check that)
	always_ff @(posedge clk)
	begin
		if (st == S_END) moved_q <= len;
		if (done && moved != moved_q) $fatal(1, "holly_ch2: the bytes moved differ at done");
		if (st == S_FIFO && rev) $fatal(1, "holly_ch2: the FIFO path with rev");
	end
	// synthesis translate_on

	// the texture path's place in video memory: the 64-bit path's word, or the 32-bit path's longword's word (its
	// bank's half: dst_w[20])
	logic [25:0] v_addr;
	always_comb
		if (path == P_T64)
			v_addr = VRAM_BASE + 26'(dst_w[VRAM_W-1:0]);
		else
`ifdef NAOMI
			v_addr = VRAM_BASE + {5'd0, dst_w[21], dst_w[19:0]};    // o[23] the upper 8 MB, o[22] the bank
`else
			v_addr = VRAM_BASE + {6'd0, dst_w[19:0]};
`endif
	wire [31:0] r_lw = dst_w[20] ? m_rdata[63:32] : m_rdata[31:0];   // rev, 32-bit path: the longword a beat brings
	wire        r32 = rev && (path == P_T32);

	always_comb
	begin
		m_rd = 1'b0; m_we = 1'b0;
		m_addr = MAIN_BASE + 26'(src_w);
		m_burst = 8'd0;
		m_wdata = head;
		m_be = 8'hFF;
		case (st)
			S_FIFO: m_rd = rq;
			S_TRD:
			begin
				m_rd = rq;
				if (rev) m_addr = v_addr;
			end
			S_TWR:
			begin
				m_we = 1'b1;
				m_burst = (path == P_T32 && !rev) ? {2'd0, cbeats} << 1 : {2'd0, cbeats};
				if (rev)
					;                                                   // main RAM, the head beat whole
				else if (path == P_T64)
					m_addr = v_addr;
				else
				begin
					m_addr = v_addr;
					m_wdata = half ? {head[63:32], head[63:32]} : {head[31:0], head[31:0]};
					m_be = dst_w[20] ? 8'hF0 : 8'h0F;
				end
			end
`ifdef NAOMI
			S_YOUT:
				if (yph == 2'd2)
				begin
					m_we = 1'b1;
					m_addr = VRAM_BASE + 26'(yla);
					m_burst = 8'd4;
					m_wdata = y_beat;
				end
`endif
			default: ;
		endcase
		if (st == S_FIFO || st == S_TRD) m_burst = r32 ? {2'd0, n_q, 1'b0} : {3'd0, n_q};
	end

	always_ff @(posedge clk)
	begin
		done <= 1'b0;
		pd_done <= 1'b0;
		if (start) c2_go <= 1'b1;
		if (pd_start) pd_go <= 1'b1;
		n_q <= n_go;
		settle <= rd_take || (st == S_IDLE) || (st == S_TWR);
		// the request, a register (it went into the arbiter's choice of master, which decides every master's busy)
		if (rd_take || (st != S_FIFO && st != S_TRD)) rq <= 1'b0;
		else if (!settle && !rq)
			rq <= (rd_left != 22'd0) && ((st == S_FIFO) ? ({1'b0, fn} + {1'b0, pend} + {2'd0, n_q} <= 7'd32) : (pend == 6'd0));
		if (m_rvalid)
		begin
			if (!r32)
			begin
				fm[fwp[4:0]] <= m_rdata;
				fwp <= fwp + 6'd1;
			end
			else
			begin
				rhalf <= !rhalf;
				if (!rhalf) rlo <= r_lw;
				else
				begin
					fm[fwp[4:0]] <= {r_lw, rlo};
					fwp <= fwp + 6'd1;
				end
			end
		end
`ifdef NAOMI
		yuv_done <= 1'b0;
		yb_q <= yb[yra];
		if (ypop)
		begin
			yb[yi] <= head;
			yi <= yi + 6'd1;
			if (yi == 6'd0 && ycnt == yblocks)                     // data after the last macroblock: start over
			begin
				ycnt <= '0; ymb <= yuv_base[23:3]; yrow0 <= yuv_base[23:3]; yux <= '0; yu <= yuv_size[5:0];
				ypitch <= {1'b0, yuv_size[5:0], 2'd0} + 9'd4;
				yblocks <= 13'(({1'b0, yuv_size[5:0]} + 7'd1) * ({1'b0, yuv_size[11:6]} + 7'd1));
			end
		end
		if (yuv_init)
		begin
			ycnt <= '0; ymb <= yuv_base[23:3]; yrow0 <= yuv_base[23:3]; yux <= '0; yu <= yuv_size[5:0]; yi <= '0;
			ypitch <= {1'b0, yuv_size[5:0], 2'd0} + 9'd4;
			yblocks <= 13'(({1'b0, yuv_size[5:0]} + 7'd1) * ({1'b0, yuv_size[11:6]} + 7'd1));
		end
`endif
		// a burst asked for (S_FIFO, S_TRD: m_rd only there): one adder each for the source's progress (2026-12-26, room:
		// both states had their own). rev (video memory back into main RAM) is never set in S_FIFO (checked above).
		if (rd_take)
		begin
			if (!rev) src_w <= src_w + SRCW'(n_q);
			rd_left <= rd_left - {17'd0, n_q};
		end
		case (st)
			S_IDLE:
				if (c2_go || start)
				begin
					c2_go <= 1'b0;
					pv <= 1'b0; rev <= 1'b0;
					len <= {8'd0, c2dlen[23:5], 5'd0};
					stat0 <= c2dstat;
					src_w <= {sar2[SRCW+2:5], 2'b00};
					rd_left <= {1'b0, c2dlen[23:5], 2'd0};
					half <= 1'b0;
					fwp <= 6'd0; frp <= 6'd0; pend <= 6'd0;
					if ((dmaor & 32'hFFFF8201) != 32'h0000_8201)
						;                                       // as Flycast: nothing at all
					else if (sar2[28:26] != 3'd3)
					begin
						rd_left <= '0;
						len <= '0;
						path <= P_POLY;
						st <= S_END;
					end
					else if (!c2dstat[24])
					begin
						path <= c2dstat[23] ? P_YUV : P_POLY;
						st <= (c2dlen[23:5] == 19'd0) ? S_END : S_FIFO;
					end
					else
					begin
						if (c2dstat[25] ? !lmmode1 : !lmmode0)
						begin
							path <= P_T64;
							dst_w <= {1'b0, c2dstat[DSTW+1:5], 2'd0};
						end
						else
						begin
							path <= P_T32;
							dst_w <= {c2dstat[DSTW+1:5], 3'd0};
						end
						st <= (c2dlen[23:5] == 19'd0) ? S_END : S_TRD;
					end
				end
				else if (pd_go)
				begin
					pd_go <= 1'b0;
					pv <= 1'b1; rev <= pddir;
					len <= {8'd0, pdlen, 5'd0};
					src_w <= {pdstar[SRCW+2:5], 2'b00};
					rd_left <= {1'b0, pdlen, 2'd0};
					half <= 1'b0; rhalf <= 1'b0;
					fwp <= 6'd0; frp <= 6'd0; pend <= 6'd0;
					if (!pdstap[24])
					begin
						path <= P_T64;
						dst_w <= {1'b0, pdstap[DSTW+1:5], 2'd0};
					end
					else
					begin
						path <= P_T32;
						dst_w <= {pdstap[DSTW+1:5], 3'd0};
					end
					if ((dmaor & 32'hFFFF8201) != 32'h0000_8201)
						;                                           // as Flycast: nothing at all
					else
						st <= (pdlen == 19'd0) ? S_END : S_TRD;
				end
			S_FIFO:
			begin
				pend <= pend_n;
				if (step)
				begin
					half <= !half;
					if (half) frp <= frp + 6'd1;
				end
`ifdef NAOMI
				if (ypop)
				begin
					frp <= frp + 6'd1;
					if (yi == 6'd47) begin st <= S_YOUT; yph <= 2'd0; end
				end
`endif
				if (rd_left == 22'd0 && pend == 6'd0 && fn == 6'd0 && !m_rvalid)
					st <= S_END;
			end
`ifdef NAOMI
			S_YOUT:
			begin
				pend <= pend_n;                         // (pend_rv: no burst is asked for here)
				case (yph)
					2'd0:
						if (pend == 6'd0 && !m_rvalid)
						begin
							yph <= 2'd1; yk <= 3'd0; yr <= 4'd0; yla <= ymb;
						end
					2'd1:
					begin
						yk <= yk + 3'd1;
						case (yk)
							3'd1: y_u <= yb_q;
							3'd2: y_v <= yb_q;
							3'd3: y_l <= yb_q;
							3'd4: begin y_r <= yb_q; yph <= 2'd2; ywb <= 2'd0; end
							default: ;
						endcase
					end
					default:
						if (wr_take)
						begin
							ywb <= ywb + 2'd1;
							if (ywb == 2'd3)
							begin
								yla <= yla + 21'(ypitch);
								yr <= yr + 4'd1;
								yph <= 2'd1; yk <= 3'd0;
								if (yr == 4'd15)
								begin                               // the macroblock is written
									yi <= '0;
									yph <= 2'd0;
									ycnt <= ycnt + 13'd1;
									if (ycnt + 13'd1 == yblocks) yuv_done <= 1'b1;
									if (yux == yu)
									begin
										yux <= '0;
										yrow0 <= yrow0 + {8'd0, ypitch, 4'd0};
										ymb <= yrow0 + {8'd0, ypitch, 4'd0};
									end
									else
									begin
										yux <= yux + 6'd1;
										ymb <= ymb + 21'd4;
									end
									st <= S_FIFO;
								end
							end
						end
				endcase
			end
`endif
			S_TRD:
				if (rd_take)
				begin
					pend <= r32 ? {n_q, 1'b0} : {1'b0, n_q};
					cbeats <= {1'b0, n_q};
					st <= S_TWAIT;
				end
			S_TWAIT:
			begin
				pend <= pend_n;                         // (pend_rv: no burst is asked for here)
				if (pend == 6'd1 && m_rvalid)
				begin
					wleft <= (path == P_T32 && !rev) ? cbeats << 1 : cbeats;
					half <= 1'b0;
					st <= S_TWR;
				end
			end
			S_TWR:
				if (wr_take)
				begin
					if (path == P_T64 || rev)
						frp <= frp + 6'd1;
					else
					begin
						half <= !half;
						if (half) frp <= frp + 6'd1;
					end
					wleft <= wleft - 6'd1;
					if (wleft == 6'd1)
					begin
						dst_w <= dst_w + ((path == P_T32) ? DSTW'(cbeats) << 1 : DSTW'(cbeats));
						if (rev) src_w <= src_w + SRCW'(cbeats);
						st <= (rd_left == 22'd0) ? S_END : S_TRD;
					end
				end
			S_END:
			begin
				done <= !pv;
				pd_done <= pv;
				// the texture paths' end above 0xA4000000 (T64) or 0xA5000000 (T32): one adder (2026-12-26, room: one each)
				stat_end <= path[1] ? {7'h52, path[0], 24'd0} + {8'd0, stat0[23:5], 5'd0} + len : stat0;
				st <= S_IDLE;
			end
			default: st <= S_IDLE;
		endcase
		if (rst)
		begin
			st <= S_IDLE;
			c2_go <= 1'b0; pd_go <= 1'b0; pv <= 1'b0; rev <= 1'b0; rhalf <= 1'b0;
			fwp <= 6'd0; frp <= 6'd0; pend <= 6'd0;
`ifdef NAOMI
			yi <= '0; ycnt <= '0; yblocks <= '0; yph <= 2'd0;
`endif
		end
	end
endmodule
`default_nettype wire
