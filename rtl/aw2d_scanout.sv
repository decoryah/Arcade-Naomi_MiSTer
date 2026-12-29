// Scan-out for the 2D renderer: 640 pixels a line from a frame buffer in DDR3: 480 rows of 640 pixels, xRGB8888, two
// pixels a 64-bit beat, a row every 512 beats. Three modes, each 59.94 frames (fields) a second, so the machine's own
// timing (holly_pvr.sv's sync generator, on ce_spg: 13.5 MHz in every mode) is the same in all of them:
//   480i  (p240 = 0, p480 = 0): 13.5 MHz (81 MHz / 6), NTSC line timing (858 samples, 15.73 kHz); 525 lines a frame in
//         two fields, 263 and 262 lines; field 1's vertical sync starts half a line late. Field f shows rows
//         2 * n + (f ^ swap). VGA_F1 (field) tells the scaler which field it gets.
//   240p  (p240 = 1): 13.5 MHz, 262 lines a frame, progressive; it shows rows 2 * n + dpar, dpar taken at the frame's
//         start (the renderer draws into the other parity meanwhile).
//   480p  (p480 = 1, 2026-12-24): 27 MHz (81 MHz / 3), 858 samples a line (31.47 kHz) and 525 lines a frame, the
//         Atomiswave's own 31 kHz (VGA) output as its BIOS sets the sync generator up (whole-machine simulation:
//         SPG_LOAD 0x020C0359, SPG_WIDTH 0x03F1933F, VO_STARTX 0xA8, VO_STARTY 0x28): the horizontal sync 64 samples,
//         the picture from the 168th sample after its start; the vertical sync 3 lines, the picture from the 40th line
//         after its start (CEA-861's 480p has the same line and frame lengths); line n shows row n.
//         The frame buffer is one of the renderer's two (fb_base) and holds the rows of one or both parities of its
//         picture (pmask, bit p: rows 2 * n + p): a row of a parity it does not hold is shown as the mean of the rows
//         above and below it (row 0 as row 1, row 479 as row 478), so a picture the renderer had time to draw one
//         parity of shows as a whole picture, not as half its rows. fb_base and pmask are taken at the vertical
//         blank's first clock (vbl_start), the clock holly_pvr.sv decides its next drawing at.
//         Since 2026-12-26 a missing row is also fetched from the other buffer (ob_base, taken with fb_base: the
//         picture before, whose drawing gave it that parity), and shown from there where nothing moved: a pixel's top
//         byte is 1 when the renderer wrote the colour it overwrote (aw2d_fbw.sv, 480p only). The other buffer's pixel
//         is shown if it did not change and the row above or the row below did not either; else, if exactly one of
//         those two changed, that one (the missing pixel changed, so it goes with the side that moves); else the
//         mean. A still picture (a title, a portrait, a bar over a moving scene) so shows all its rows as drawn and
//         stands still, where the mean moved its edges half a row each frame as the drawn parity alternated (the
//         owner's report: FotNS's title and fights, Dolphin Blue's pre-stage picture and its bars).
//   480i with the flicker filter (filt = 1): each line shown is a quarter of the row above, half its own row and a
//         quarter of the row below (Holly's vertical filter with the games' Y_COEFF 0x8040; the top and bottom rows
//         stand in for the missing ones), so a one-row detail shows in both fields and does not flicker at 30 Hz.
// Active: 240 lines (480p: 480) from the field's first line, 640 samples from the line's first (15 kHz: centred where
// a 720-sample picture would be; 480p: where the board has it). Lines are fetched (five bursts of 64 beats; with the filter the rows below and above too,
// fifteen; in 480p a missing row's own from the other buffer and its two neighbours, fifteen) up to three ahead of the one shown, into a four-line buffer, as
// in gaelco3d-mister's g3d_scanout.sv (the same owner): a stall of the DDR3 port (shared with the ARM and MiSTer's
// scaler) up to about three lines long is absorbed. `late` pulses when a line starts to be shown before its fetch is
// complete. The line buffer is read a beat (two pixels) at a time: its three rows (the line's, below, above) in the
// last three clocks of each pair's previous pixel, so three clocks a pixel are enough (480p).
// Flip (flip = 1, taken at a frame's start; for the vertical games, whose cabinets may hang the monitor either way up):
// the picture turned 180 degrees. Line n of a field fetches row 479 - (its row) in 480i (so field f shows the rows of
// parity !(f ^ swap): holly_pvr.sv's cpar is told), row 2 * (239 - n) + dpar in 240p (the parity the renderer is not
// drawing into) and row 479 - n in 480p; each line is read from its last pixel back. The filter's rows below and above
// swap places, which its blend does not mind (nor the 480p mean).
`default_nettype none
module aw2d_scanout (
	input  logic        clk,
	input  logic        rst,
	input  logic [24:0] fb_base,        // the frame buffer (DDR3 word address)
	input  logic [24:0] ob_base,        // 480p: the other frame buffer (above); taken with fb_base
	input  logic        p240,           // taken at a frame's start
	input  logic        p480,           // taken at a frame's start (above)
	input  logic [1:0]  pmask,          // 480p: the row parities the frame buffer holds; taken with fb_base
	input  logic        swap,           // 480i: show the fields' rows the other way round
	input  logic        filt,           // 480i: the flicker filter; taken at a frame's start
	input  logic        dpar,           // 240p: the row parity to show; taken at a frame's start
	input  logic        flip,           // the picture turned 180 degrees; taken at a frame's start
	output logic        vbl_start,      // one clock, at a field's first vblank line
	output logic        fld,            // the field shown now (480i), 0 in 240p and 480p
	output logic        flt,            // the field shown now is filtered
	output logic        late,
	output logic        ce_spg,         // 13.5 MHz in every mode (the sync generator's pixel clock)

	output logic        ce_pix,
	output logic        hblank,
	output logic        vblank,
	output logic        hsync,
	output logic        vsync,
	output logic        field,          // VGA_F1
	output logic [23:0] rgb,

	output logic        mem_rd,
	output logic [24:0] mem_addr,
	output logic [7:0]  mem_burst,
	input  logic        mem_busy,
	input  logic        mem_rvalid,
	input  logic [63:0] mem_rdata
);
	localparam int HTOT = 858, HACT = 640, HS0 = 696, HS1 = 760, HHALF = 429;
	localparam int VACT = 240, VS0 = 244, VS1 = 247;
	// 480p: the board's (above): 50 samples after the picture to the sync, 64 of it, 104 to the picture; 5 lines after
	// the picture to the sync, 3 of it, 37 to the picture
	localparam int HS0P = 690, HS1P = 754, VACTP = 480, VS0P = 485, VS1P = 488, VTOTP = 525;

	logic [2:0]  cdiv;                  // 0..5: six clocks a 13.5 MHz sample
	logic [9:0]  hc, vc;
	logic        tick;
	logic        il;                    // this frame is interlaced
	logic        pp, n_pp, rp480;       // this frame is 480p; the next one's; the lines being fetched are
	logic [1:0]  pm, n_pm, rpm;         // 480p: the parities the buffer holds (shown, next, fetched)
	logic        par;                   // 240p: the parity shown this frame
	logic        n_il, n_fld, n_par;    // the next field's, settled on the last but one line (its first lines are
	logic        n_flt;
	logic        fl, n_fl, rfl;         // flipped: the field shown, the next one, the lines being fetched
	logic        rpar, rflt;            // fetched on the last one); the row parity of the lines being fetched, and
	                                    // whether their rows below and above are fetched too
	logic        lmiss;                 // 480p: the line being fetched is a missing row's (its neighbours are fetched)
	logic [24:0] base, obase;
	assign tick = (cdiv == 3'd5) || (pp && cdiv == 3'd2);
	wire  [9:0]  vact = pp ? 10'(VACTP) : 10'(VACT);
	wire  [9:0]  vtot = pp ? 10'(VTOTP) : !il ? 10'd262 : fld ? 10'd262 : 10'd263;
	// the next frame's settings and the buffer are taken on the last but one vblank line (480p: at vbl_start), before
	// its line 0 is fetched; the fetches start over
	wire         take = pp ? vbl_start : (tick && hc == 10'(HTOT - 1) && vc == vtot - 10'd2);

	// line buffer: line n at (n & 3) * 1024: its row at +0, the row below at +320, the row above at +640 (320 beats each)
	logic        lb_we_q;
	logic [11:0] lb_wa_q;
	logic [63:0] lb_wd_q, rq;
	logic [11:0] raddr;
	(* ramstyle = "M10K" *) logic [63:0] lbuf [0:4095];
	always_ff @(posedge clk) begin
		if (lb_we_q) lbuf[lb_wa_q] <= lb_wd_q;
		rq <= lbuf[raddr];
	end
	logic [8:0]  widx;                  // beat of the row
	logic [1:0]  fpart;                 // the row being fetched: 0 the line's, 1 below, 2 above
	logic [9:0]  fetch_line, nf, ndone;
	typedef enum logic [1:0] { F_IDLE, F_REQ, F_DATA } fst_t;
	fst_t fst;
	wire  [9:0]  rcur = rp480 ? (rfl ? 10'd479 - fetch_line : fetch_line)
	                          : (rfl ? {9'd239 - fetch_line[8:0], rpar} : {fetch_line[8:0], rpar});
	// below / above: the filter's stand in for themselves at the picture's edges, a missing row's for each other
	wire  [9:0]  row = (fpart == 2'd1) ? ((rcur == 10'd479) ? (lmiss ? 10'd478 : rcur) : rcur + 10'd1) :
	                   (fpart == 2'd2) ? ((rcur == 10'd0) ? (lmiss ? 10'd1 : rcur) : rcur - 10'd1) : rcur;
	wire  [9:0]  poff = (fpart == 2'd1) ? 10'd320 : (fpart == 2'd2) ? 10'd640 : 10'd0;
	wire         nmiss = rp480 && !rpm[nf[0] ^ rfl];   // the line about to be fetched: a missing row's

	always_ff @(posedge clk)
	begin
		vbl_start <= 1'b0;
		late <= 1'b0;
		lb_we_q <= (fst == F_DATA) && mem_rvalid;
		lb_wa_q <= {fetch_line[1:0], poff + {1'b0, widx}};
		lb_wd_q <= mem_rdata;
		cdiv <= (cdiv == 3'd5) ? 3'd0 : cdiv + 3'd1;
		if (tick)
		begin
			if (hc == 10'(HTOT - 1))
			begin
				hc <= 10'd0;
				if (vc == vtot - 10'd1)
				begin
					vc <= 10'd0;
					il <= n_il;
					fld <= n_fld;
					par <= n_par;
					flt <= n_flt;
					fl <= n_fl;
					pp <= n_pp;
					pm <= n_pm;
				end
				else
					vc <= vc + 10'd1;
				if (vc == vact - 10'd1)
					vbl_start <= 1'b1;
				// the line about to be shown: all there?
				if ((vc == vtot - 10'd1 || vc < vact - 10'd1) && ndone <= ((vc == vtot - 10'd1) ? 10'd0 : vc + 10'd1))
					late <= 1'b1;
			end
			else
				hc <= hc + 10'd1;
		end
		if (take)
		begin
			base <= fb_base;
			obase <= ob_base;
			nf <= 10'd0;
			ndone <= 10'd0;
			// the next field: 480i alternates; the mode and the 240p parity are taken for a new frame
			if (!il || fld)
			begin
				n_pp <= p480; rp480 <= p480; n_pm <= pmask; rpm <= pmask;
				n_il <= !p240 && !p480; n_fld <= 1'b0; n_par <= dpar;
				rpar <= p240 ? dpar : swap ^ flip;
				n_flt <= !p240 && !p480 && filt; rflt <= !p240 && !p480 && filt;
				n_fl <= flip; rfl <= flip;
			end
			else
			begin
				n_pp <= 1'b0; rp480 <= 1'b0; n_pm <= pm; rpm <= pm;
				n_il <= il; n_fld <= 1'b1; n_par <= par;
				rpar <= !swap ^ fl;
				n_flt <= flt; rflt <= flt;
				n_fl <= fl; rfl <= fl;
			end
		end

		case (fst)
			F_IDLE:
				// up to three lines ahead; in the vertical blank the next frame's first three once it is taken (15 kHz:
				// on the last line)
				if (nf < (rp480 ? 10'(VACTP) : 10'(VACT)) && ((vc >= vact) ? ((pp || vc == vtot - 10'd1) && nf < 10'd3)
				                                                           : (nf <= vc + 10'd3)))
				begin
					fetch_line <= nf;
					nf <= nf + 10'd1;
					widx <= 9'd0;
					lmiss <= nmiss;
					fpart <= 2'd0;
					fst <= F_REQ;
				end
			F_REQ:
				if (!mem_busy)
					fst <= F_DATA;
			F_DATA:
				if (mem_rvalid)
				begin
					widx <= widx + 9'd1;
					if (widx == 9'd319)
					begin
						if ((rflt || lmiss) && fpart != 2'd2)
						begin
							fpart <= fpart + 2'd1;  // the filter's (the missing row's) next row
							widx <= 9'd0;
							fst <= F_REQ;
						end
						else
						begin
							ndone <= ndone + 10'd1;
							fst <= F_IDLE;
						end
					end
					else if (widx[5:0] == 6'd63)
						fst <= F_REQ;           // the row's next burst
				end
			default: fst <= F_IDLE;
		endcase

		if (rst)
		begin
			hc <= 10'd0;
			vc <= 10'd0;
			fld <= 1'b0;
			il <= 1'b1;
			par <= 1'b0;
			n_il <= 1'b1; n_fld <= 1'b0; n_par <= 1'b0; rpar <= 1'b0;
			flt <= 1'b0; n_flt <= 1'b0; rflt <= 1'b0;
			fl <= 1'b0; n_fl <= 1'b0; rfl <= 1'b0;
			pp <= 1'b0; n_pp <= 1'b0; rp480 <= 1'b0;
			pm <= 2'b11; n_pm <= 2'b11; rpm <= 2'b11; lmiss <= 1'b0;
			fst <= F_IDLE;
			nf <= 10'(VACT);
			ndone <= 10'(VACT);
		end
	end

	always_comb
	begin
		mem_rd = (fst == F_REQ);
		mem_addr = ((lmiss && fpart == 2'd0) ? obase : base) + {6'd0, row, 9'd0} + {16'd0, widx};
		mem_burst = 8'd64;
	end

	// a quarter, a half and a quarter, channel by channel
	function automatic logic [23:0] blend(input logic [23:0] a, input logic [23:0] c, input logic [23:0] b);
		for (int k = 0; k < 3; k++)
		begin
			logic [9:0] s;
			s = {2'd0, a[8 * k +: 8]} + {1'b0, c[8 * k +: 8], 1'b0} + {2'd0, b[8 * k +: 8]};
			blend[8 * k +: 8] = s[9:2];
		end
	endfunction
	// the mean of two, channel by channel (rounded)
	function automatic logic [23:0] mean(input logic [23:0] a, input logic [23:0] b);
		for (int k = 0; k < 3; k++)
		begin
			logic [8:0] s;
			s = {1'b0, a[8 * k +: 8]} + {1'b0, b[8 * k +: 8]} + 9'd1;
			mean[8 * k +: 8] = s[8:1];
		end
	endfunction

	// pixel out, registered on the same edge that advances the counters (the outputs describe the pixel just counted).
	// A pixel pair (pixels 2k and 2k + 1 of the line, one beat) is read in the last three clocks of the pixel before it
	// (cdiv 3, 4, 5 with hc odd; at the line's last pixel the next line's first pair): its row, the row below and the
	// row above, taken a clock after each read: the row at cdiv 5 (the earlier pair's last pixel, which still shows the
	// earlier value), the others at cdiv 0 and 1 of the pair's first pixel. Flipped, pixel hc is the row's pixel
	// 639 - hc: beat 319 - hc / 2, its other half.
	logic [63:0] c_cur, c_bel, c_abv;
	wire  [9:0]  hx = fl ? 10'd639 - hc : hc;
	wire         hlast = (hc == 10'(HTOT - 1));
	wire         vlast = (vc == vtot - 10'd1);
	wire  [9:0]  hn = hlast ? 10'd0 : hc + 10'd1;             // the pair's first pixel
	wire         fln = (hlast && vlast) ? n_fl : fl;
	wire  [8:0]  bx = fln ? 9'd319 - hn[9:1] : hn[9:1];
	wire  [1:0]  ln = hlast ? (vlast ? 2'd0 : vc[1:0] + 2'd1) : vc[1:0];
	wire         dmiss = pp && !pm[vc[0] ^ fl];                // 480p: this line's row is of a parity not held
	always_ff @(posedge clk)
	begin
		if (hc[0])
			case (cdiv)
				3'd3:    raddr <= {ln, 1'b0, bx};
				3'd4:    raddr <= {ln, 10'd320 + {1'b0, bx}};
				3'd5:    raddr <= {ln, 10'd640 + {1'b0, bx}};
				default: ;
			endcase
		if (hc[0] && cdiv == 3'd5) c_cur <= rq;
		if (!hc[0] && cdiv == 3'd0) c_bel <= rq;
		if (!hc[0] && cdiv == 3'd1) c_abv <= rq;
		ce_pix <= tick;
		ce_spg <= (cdiv == 3'd5);
		if (tick)
		begin
			logic [23:0] cur, bel, abv, p;
			logic        sc, sb, sa;      // 480p: the pixel did not change (its top byte)
			logic        vs;
			cur = hx[0] ? c_cur[55:32] : c_cur[23:0];
			bel = hx[0] ? c_bel[55:32] : c_bel[23:0];
			abv = hx[0] ? c_abv[55:32] : c_abv[23:0];
			sc = hx[0] ? c_cur[56] : c_cur[24];
			sb = hx[0] ? c_bel[56] : c_bel[24];
			sa = hx[0] ? c_abv[56] : c_abv[24];
			if (pp)
				p = !dmiss ? cur : (sc && (sa || sb)) ? cur : (sa && !sb) ? bel : (sb && !sa) ? abv : mean(abv, bel);
			else if (flt)
				p = blend(abv, cur, bel);
			else
				p = cur;
			hblank <= hc >= 10'(HACT);
			vblank <= vc >= vact;
			hsync <= pp ? (hc >= 10'(HS0P)) && (hc < 10'(HS1P)) : (hc >= 10'(HS0)) && (hc < 10'(HS1));
			// field 1 of an interlaced frame: the vertical sync half a line early (spacing 262.5 lines both ways)
			if (pp)
				vs = (vc >= 10'(VS0P)) && (vc < 10'(VS1P));
			else if (il && fld)
				vs = (vc > 10'(VS0 - 1) || (vc == 10'(VS0 - 1) && hc >= 10'(HHALF))) &&
				     (vc < 10'(VS1 - 1) || (vc == 10'(VS1 - 1) && hc < 10'(HHALF)));
			else
				vs = (vc >= 10'(VS0)) && (vc < 10'(VS1));
			vsync <= vs;
			field <= il && fld;
			if (hc < 10'(HACT) && vc < vact)
				rgb <= p;
			else
				rgb <= 24'd0;
		end
	end
endmodule
`default_nettype wire
