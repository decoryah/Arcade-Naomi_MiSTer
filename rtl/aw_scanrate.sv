// aw_scanrate.sv: the OSD's Scan rate (2026-12-25): 15 kHz (Video 480i or 240p) or 31 kHz (480p).
//
// 31 kHz is for VGA monitors, scalers and 31 kHz arcade monitors; a 15 kHz-only CRT shows nothing and some can be
// damaged. So choosing it in the menu (bit SEL) only shows a warning and a "Switch to 31 kHz" item (bit SW, an R item:
// it closes the menu), and a switch is kept only if the OSD is opened within 15 s, as a PC asks "keep these display
// settings?": a switch nobody sees comes back by itself. The countdown is in the MiSTer's info box (the menu closed;
// the conf string's I line: message n = n seconds left, 16 = back at 15 kHz).
//
// A kept switch is bit OK, which only this module sets (status_set: the MiSTer takes the whole status back from the
// core) and which is saved with the settings, so a game saved at 31 kHz starts at 31 kHz. 31 kHz chosen but not
// switched to goes back to 15 kHz when the menu closes, and 15 kHz clears OK, so each switch asks again.
//
// The MiSTer writes the status 16 bits at a time and its triggers are pulses, so a status written back is taken WAIT
// clocks after the change that asked for it (the MiSTer's write long over), only if it is still wanted then, with the
// trigger bits off; and none again for HOLD clocks (the MiSTer reads it, then sends it back as the status).
module aw_scanrate #(
	parameter int          SEL = 1,          // the menu's Scan rate: 31 kHz
	parameter int          SW  = 21,         // Switch to 31 kHz (pulse)
	parameter int          OK  = 22,         // a switch kept
	parameter logic [127:0] TRIG = '0,       // the conf string's other trigger bits (reset, T items): never written back set
	parameter logic [26:0] SEC = 27'd81_000_000,   // clocks a second
	parameter int          WAITB = 17,       // 2^17 clocks at 81 MHz: 1.6 ms
	parameter int          HOLDB = 23        // 2^23: 104 ms
)
(
	input              clk,
	input      [127:0] status,
	input              osd,                  // OSD_STATUS: the menu open (not for the info box: sys/osd.v)
	output reg         out31,                // the output: 31 kHz (480p)
	output             pend,                 // 31 kHz chosen, not switched to: the warning and the Switch item shown
	output     [127:0] status_in,
	output reg         status_set,
	output reg         info_req,
	output reg   [7:0] info
);
	wire sel = status[SEL], ok = status[OK], sw = status[SW];
	assign pend = sel && !out31;

	logic [1:0]       st = 2'd0;             // 0: as the settings say; 1: counting down after a switch; 2: back at 15 kHz, the settings to follow
	logic [3:0]       left = 4'd0;           // seconds left
	logic [26:0]      tick = 27'd0;
	logic             sw_d = 1'b0, osd_d = 1'b0;
	logic             rq = 1'b0;             // a write back waiting ...
	logic [1:0]       kind = 2'd0;           // ... 0: OK on (switched), 1: SEL off (not switched), 2: OK off (15 kHz), 3: both off (not kept)
	logic [WAITB-1:0] wt = '0;
	logic [HOLDB-1:0] hold = '0;

	localparam logic [127:0] M_SEL = 128'd1 << SEL, M_OK = 128'd1 << OK, M_SW = 128'd1 << SW;
	assign status_in = (status & ~(TRIG | M_SW) & ~(kind[0] ? M_SEL : '0) & ~(kind[1] ? M_OK : '0)) | ((kind == 2'd0) ? M_OK : '0);

	wire osd_open = osd && !osd_d, osd_shut = !osd && osd_d;

	always_ff @(posedge clk)
	begin
		sw_d <= sw;
		osd_d <= osd;
		status_set <= 1'b0;
		info_req <= 1'b0;
		if (hold != '0) hold <= hold - 1'd1;
		if (rq)
		begin
			if (!(&wt)) wt <= wt + 1'd1;
			else
			begin
				rq <= 1'b0;
				hold <= '1;
				if (kind == 2'd3 || (kind == 2'd0 && sel && !ok) || (kind == 2'd1 && sel && !ok && !osd) || (kind == 2'd2 && ok && !sel))
					status_set <= 1'b1;
			end
		end
		case (st)
		2'd0:
		begin
			out31 <= sel && ok;
			if (sw && !sw_d && sel && !ok)                              // Switch to 31 kHz
			begin
				out31 <= 1'b1; st <= 2'd1; left <= 4'd15; tick <= '0;
				rq <= 1'b1; kind <= 2'd0; wt <= '0;
			end
			else if (!rq && hold == '0 && sel && !ok && osd_shut)       // the menu closed without the switch
			begin
				rq <= 1'b1; kind <= 2'd1; wt <= '0;
			end
			else if (!rq && hold == '0 && ok && !sel)                    // 15 kHz chosen: the next 31 kHz asks again
			begin
				rq <= 1'b1; kind <= 2'd2; wt <= '0;
			end
		end
		2'd1:
		begin
			out31 <= 1'b1;
			if (osd_open && ok) st <= 2'd0;                               // the OSD opened: kept
			else if (tick != SEC - 1'd1)
			begin
				tick <= tick + 1'd1;
				if (osd_shut) begin info <= {4'd0, left}; info_req <= 1'b1; end   // the menu closed: the first message
			end
			else
			begin
				tick <= '0;
				if (left == 4'd1)                                         // not kept
				begin
					out31 <= 1'b0; st <= 2'd2; info <= 8'd16; info_req <= 1'b1;
					rq <= 1'b1; kind <= 2'd3; wt <= '0;
				end
				else
				begin
					left <= left - 1'd1; info <= {4'd0, left - 1'd1}; info_req <= 1'b1;
				end
			end
		end
		default:
		begin
			out31 <= 1'b0;
			if (!sel && !ok) st <= 2'd0;
			else if (!rq && hold == '0) begin rq <= 1'b1; kind <= 2'd3; wt <= '0; end   // not taken: again
		end
		endcase
	end
endmodule
