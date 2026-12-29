//============================================================================
//
//  Sega NAOMI for MiSTer -- work in progress, derived from the Atomiswave core (docs/naomi.md).
//
//  The whole machine is the Atomiswave core's (rtl/aw_sys.sv) built with the NAOMI macro (Naomi.qsf): the SH-4, Holly,
//  the PowerVR2 as the lean renderer, the AICA, with the NAOMI's memories (32 MB main RAM, 16 MB video memory, 8 MB sound
//  RAM, the 2 MB BIOS ROM, 32 KB SRAM), its M2 ROM board (rtl/naomi_cart.sv) and the MIE with a JVS I/O board on Maple
//  (rtl/naomi_maple.sv). Games load from your MAME 0.289 zips through .mra files (tools/naomi_rom/mknaomi.py), or as one
//  image from the OSD, straight into DDR3 at 0x24000000. Video at 480i or 240p for a 15 kHz CRT.
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 3 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//============================================================================

// (the SDRAM module's pins are driven with main RAM there, AW_MAIN_SDRAM, or sound RAM, AW_SND_SDRAM: one of the two)
`ifdef AW_MAIN_SDRAM
`define AW_SDRAM_PINS
`endif
`ifdef AW_SND_SDRAM
`define AW_SDRAM_PINS
`endif
module emu
(
	`include "sys/emu_ports.vh"
);

///////// Default values for ports not used in this core /////////
assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
`ifdef AW_SDRAM_PINS
// main RAM (rtl/sdram_main.sv) or sound RAM (rtl/aica_sdram.sv) in the SDRAM module, on the machine's clock: the chip's clock is that clock inverted, its
// byte masks follow A12:A11 (the MiSTer boards' convention)
wire [12:0] sd_a;
wire [1:0]  sd_ba;
wire [3:0]  sd_cmd;
wire [15:0] sd_dq_o;
wire        sd_dq_oe;
assign SDRAM_DQ = sd_dq_oe ? sd_dq_o : 16'hZZZZ;
assign SDRAM_A = sd_a;
assign SDRAM_BA = sd_ba;
assign {SDRAM_nCS, SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} = sd_cmd;
assign SDRAM_CKE = 1'b1;
assign {SDRAM_DQMH, SDRAM_DQML} = sd_a[12:11];
altddio_out #(.extend_oe_disable("OFF"), .intended_device_family("Cyclone V"), .invert_output("OFF"), .lpm_hint("UNUSED"),
	.lpm_type("altddio_out"), .oe_reg("UNREGISTERED"), .power_up_high("OFF"), .width(1)) u_sdclk (
	.datain_h(1'b0), .datain_l(1'b1), .outclock(clk_sys), .dataout(SDRAM_CLK),
	.aclr(1'b0), .aset(1'b0), .oe(1'b1), .outclocken(1'b1), .sclr(1'b0), .sset(1'b0));
`else
assign {SDRAM_DQ, SDRAM_A, SDRAM_BA, SDRAM_CLK, SDRAM_CKE, SDRAM_DQML, SDRAM_DQMH, SDRAM_nWE, SDRAM_nCAS, SDRAM_nRAS, SDRAM_nCS} = 'Z;
`endif
assign VGA_SCALER  = 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign AUDIO_S   = 1;
assign AUDIO_MIX = 0;
assign LED_DISK  = 0;
assign LED_POWER = 0;
assign BUTTONS   = 0;

//////////////////////////////////////////////////////////////////

wire [127:0] status;
wire   [1:0] buttons;
wire         forced_scandoubler;
wire         direct_video;
wire  [21:0] gamma_bus;
wire  [1:0] ar = status[122:121];
wire        p480;                           // Scan rate 31 kHz, switched to and kept: 480p (aw_scanrate.sv)
wire        sr_pend;                        // 31 kHz chosen, not switched to: the menu's warning and Switch lines
wire [127:0] sr_status;
wire        sr_set, sr_info_req;
wire  [7:0] sr_info;
reg   [2:0] scale_sel;
always @* case (status[34:32])
	3'd1:    scale_sel = 3'd1;
	3'd2:    scale_sel = 3'd4;
	3'd3:    scale_sel = 3'd2;
	3'd4:    scale_sel = 3'd3;
	default: scale_sel = 3'd0;
endcase
wire        fs_int = (ar == 2'd1) && (scale_sel != 3'd0) && (HDMI_WIDTH != 12'd0) && (HDMI_HEIGHT != 12'd0);

`include "build_id.v"
// No file line: the games come from .mra files only. Service menu (T12) holds the cabinet's Test switch (the BIOS's
// test menu). The DV1 / CRT build (MISTER_DEBUG_NOHDMI: no HDMI scaler) leaves out what only the scaler uses, as the
// Atomiswave core's: the HDMI deinterlace, Aspect ratio and Scale lines, video_freak. The HDMI build (AW_HDMI_ONLY,
// sys_top.v: HDMI only) keeps them. Neither build has the scandoubler.
// Clock is status[9:8], as in the release 20261214. The test cores of 2026-12-16 to 12-18 had it in 21:19 (125 MHz, its
// fifth choice, out again 2026-12-19): those bits and 13 (the s3/s4 builds' Test clock) are left unused, as those cores'
// CFGs and the board scripts still set them.
// Scan rate (bit 1, never used before; 2026-12-25, the Atomiswave core's 9ef8fb3, the owner's design there): 15 kHz,
// the Video line's 480i or 240p (bit 2 as before), or 31 kHz: 480p, the board's own VGA timing (aw2d_scanout.sv), shown
// on a second Video line, greyed. 31 kHz is used only after the warning lines and Switch (bit 29), and kept only if the
// OSD is opened within 15 s (the I line's countdown); a kept switch is bit 30 (aw_scanrate.sv). Bit 31 is the greyed
// line's (always 0). The Atomiswave's bits 21-23 are taken here (the old clock field, the switch build's two bits).
// The HDMI build is always 480p into the scaler (the owner, 2026-12-27, the Atomiswave's plan; its layout confirmed by
// the owner): no Scan rate, Video, 480i, HDMI deinterlace or I lines, Aspect ratio and Scale first. Every line keeps the
// DV1 build's bit, and its _HDMI MRAs the same set names, so both builds share each game's settings file (and button
// maps); the DV1 build's scan-rate bits (1-4, 6, 29-31) are not used by the HDMI build. Each build has its own name:
// NaomiHDMI and NaomiDV1 (the owner, 2026-12-27, as AtomiswaveHDMI and AtomiswaveDV1; "Naomi" is left to the build with
// both outputs), so a MiSTer.ini section [NaomiHDMI] can set what only the HDMI build wants (direct_video=0 where
// [MiSTer] has 1), and [Naomi*] still covers both; MRA loads still name the settings file, the button maps and the gun
// calibration by the set name and the NVRAM by the MRA file name, so those stay shared.
// the switch build (NAOMI_WOVRSW, below) shows its two bits as a menu line, so that the menu passes them on for certain
`ifdef NAOMI_WOVRSW
localparam CONF_NV = "O[10],Autosave NVRAM,On,Off;O[23:22],DDR3 wovr (test),Off,Lists+FIFO,CPU,Both;";
`else
localparam CONF_NV = "O[10],Autosave NVRAM,On,Off;";
`endif
localparam CONF_STR = {
`ifdef AW_HDMI_ONLY
	"NaomiHDMI;;",
`elsif MISTER_DEBUG_NOHDMI
	"NaomiDV1;;",
`else
	"Naomi;;",
`endif
`ifdef AW_HDMI_ONLY
	"O[122:121],Aspect ratio,Original,Full Screen,[ARC1],[ARC2];",
	"O[34:32],Scale,Normal,V-Integer,HV-Integer,Narrower HV-Integer,HV-Integer+;",
`else
	"O[1],Scan rate,15 kHz,31 kHz;",
	"h6-,31 kHz is for VGA monitors;",
	"h6-,scalers (RT4K or OSSC) and;",
	"h6-,31 kHz arcade monitors. A;",
	"h6-,15 kHz-only CRT shows no;",
	"h6-,picture: some older ones;",
	"h6-,can even be damaged.;",
	"h6-,After the switch press the;",
	"h6-,OSD button within 15 s to;",
	"h6-,keep 31 kHz. Otherwise it;",
	"h6-,returns to 15 kHz by itself.;",
	"h6R[29],Switch to 31 kHz;",
	"H5O[2],Video,480i,240p;",
	"h5D5O[31],Video,480p;",
	"D1O[3],480i fields,Normal,Swapped;",
	"D1O[6],480i flicker filter,On,Off;",
`endif
	"O[16],Flip screen,Off,On;",
	"O[25:24],Elastic vblank,Auto,On,Off;",
`ifndef MISTER_DEBUG_NOHDMI
`ifndef AW_HDMI_ONLY
	"O[4],HDMI deinterlace,Weave,Bob;",
`endif
`endif
	"P1,CPU clock (overclock);",
	"P1O[9:8],Clock,73.6 MHz: No OC (Safe),90 MHz: Min OC,101 MHz: Avg OC,115.7 MHz: Max OC;",
	"P1R0,Reset to apply;",
	"P1-;",
	"P1-,Above 73.6 MHz the CPU runs;",
	"P1-,faster than the FPGA design;",
	"P1-,is verified for. Games may;",
	"P1-,then hang or restart or show;",
	"P1-,glitches: if one does lower;",
	"P1-,the clock for that game.;",
	"P1-,Overclocking is generally;",
	"P1-,safe to try: only the clock;",
	"P1-,is raised (no voltage) so it;",
	"P1-,should not harm the MiSTer.;",
	"P1-,Use it at your own risk.;",
	"-;",
	"O[28:26],Audio level,Auto,0 dB,-6 dB,-12 dB,-18 dB,+6 dB,+12 dB;",
	CONF_NV,
	"T[11],Save NVRAM;",
	"T[12],Service menu;",
	"-;",
`ifndef MISTER_DEBUG_NOHDMI
`ifndef AW_HDMI_ONLY
	"O[122:121],Aspect ratio,Original,Full Screen,[ARC1],[ARC2];",
	"O[34:32],Scale,Normal,V-Integer,HV-Integer,Narrower HV-Integer,HV-Integer+;",
	"-;",
`endif
`endif
	"R0,Reset;",
	"J1,Button 1,Button 2,Button 3,Button 4,Button 5,Button 6,Start,Coin,Test,Service;",
	"jn,Y,X,L,B,A,R,Start,Select,L2,R2;",
`ifndef AW_HDMI_ONLY
	"I,Keep 31 kHz? Press OSD: 1,Keep 31 kHz? Press OSD: 2,Keep 31 kHz? Press OSD: 3,Keep 31 kHz? Press OSD: 4,",
	"Keep 31 kHz? Press OSD: 5,Keep 31 kHz? Press OSD: 6,Keep 31 kHz? Press OSD: 7,Keep 31 kHz? Press OSD: 8,",
	"Keep 31 kHz? Press OSD: 9,Keep 31 kHz? Press OSD: 10,Keep 31 kHz? Press OSD: 11,Keep 31 kHz? Press OSD: 12,",
	"Keep 31 kHz? Press OSD: 13,Keep 31 kHz? Press OSD: 14,Keep 31 kHz? Press OSD: 15,Back to 15 kHz;",
`endif
	"V,v",`BUILD_DATE
};

////////////////////   CLOCKS   ///////////////////

wire clk_sys;           // 81 MHz: the machine (pixels 81 / 6 = 13.5 MHz)
wire clk_cpu;           // the SH-4: 73.6, 90, 101.25 or 115.7 MHz by the OSD (cpu_clk.sv), set while the machine is held
wire pll_locked;

pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk_sys),
	.locked(pll_locked)
);

wire       cpu_clk_busy;
wire [8:0] cpu_pclk;    // the timers' tick: cpu_pclk / 405 of the CPU's clocks
reg        hold = 1'b1;
cpu_clk u_cpuclk (.clk_50(CLK_50M), .sel(status[9:8]), .hold(hold), .clk_cpu(clk_cpu), .busy(cpu_clk_busy),
	.pclk_num(cpu_pclk));

///////////////////////////////////////////////////

wire         ioctl_download;
wire         ioctl_wr;
wire  [15:0] ioctl_index;
wire  [26:0] ioctl_addr;
wire   [7:0] ioctl_dout;
wire  [31:0] joystick_0, joystick_1, joystick_2, joystick_3;

wire         ioctl_upload;
wire   [7:0] nv_rdata;
wire         nv_stall;
reg          nv_req = 1'b0;
localparam [7:0] NV_INDEX = 8'd4;     // the backup SRAM: the MRA's <nvram index="4" size="32768"/>

hps_io #(.CONF_STR(CONF_STR), .CONF_STR_BRAM(1)) hps_io   // (the menu text in a block RAM: room)
(
	.clk_sys(clk_sys),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(),

	.buttons(buttons),
	.status(status),
	.status_menumask({9'd0, sr_pend, p480, 3'd0, status[2] | p480, direct_video}),
	// 1: 240p or 480p, the 480i lines greyed out; 5: 480p, the Video line's 480i/240p hidden and its greyed 480p shown;
	// 6: 31 kHz chosen, not switched to, the warning and Switch lines shown (bits 2-4 unused: the Atomiswave's gun lines)
	.status_in(sr_status),
	.status_set(sr_set),
	.info_req(sr_info_req),
	.info(sr_info),
	.forced_scandoubler(forced_scandoubler),
	.direct_video(direct_video),
	.gamma_bus(gamma_bus),

	.joystick_0(joystick_0),
	.joystick_1(joystick_1),
	.joystick_2(joystick_2),
	.joystick_3(joystick_3),

	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_upload(ioctl_upload),
	.ioctl_upload_req(nv_req),
	.ioctl_upload_index(NV_INDEX),
	.ioctl_din(nv_rdata),
	.ioctl_rd(),
	.ioctl_wait(nv_stall)
);

`ifdef AW_HDMI_ONLY
// the HDMI build: always 480p (no scan rate switch; the DV1 build's scan-rate bits in the shared settings file unused)
assign p480        = 1'b1;
assign sr_pend     = 1'b0;
assign sr_status   = 128'd0;
assign sr_set      = 1'b0;
assign sr_info_req = 1'b0;
assign sr_info     = 8'd0;
wire   v_p240      = 1'b0;
wire   v_swap      = 1'b0;
wire   v_filt      = 1'b0;
`else
// TRIG: the conf string's other triggers (R0 Reset, T11 Save NVRAM, T12 Service menu), never written back set
aw_scanrate #(.SEL(1), .SW(29), .OK(30), .TRIG((128'd1 << 0) | (128'd1 << 11) | (128'd1 << 12)), .SEC(27'd81_000_000)) u_scanrate
(
	.clk(clk_sys), .status(status), .osd(OSD_STATUS), .out31(p480), .pend(sr_pend),
	.status_in(sr_status), .status_set(sr_set), .info_req(sr_info_req), .info(sr_info)
);
wire   v_p240      = status[2] & ~p480;
wire   v_swap      = status[3];
wire   v_filt      = ~status[6];
`endif

///////////////////////   LOAD   ///////////////////////

// The game goes straight into DDR3 at 0x24000000 from the MAME zips by an .mra (tools/naomi_rom/mknaomi.py): the BIOS
// and the cartridge's pieces as index 2, each written by Main_MiSTer at its own address, then the header as index 1,
// last. The machine is held from the first download on and starts when an index-1 download ends, then reads the header
// itself. (A single image file through the OSD was the other way in, taken out 2026-11-29 as on the Atomiswave core;
// mknaomi.py's images are for the simulation.)
wire        game_dl = ioctl_download && (ioctl_index[5:0] == 6'd1);
wire        part_dl = ioctl_download && (ioctl_index[5:0] == 6'd2);
reg         game_dl_d = 1'b0;
reg         loaded = 1'b0;
always @(posedge clk_sys)
begin
	game_dl_d <= game_dl;
	if (part_dl || (game_dl && !game_dl_d)) loaded <= 1'b0;
	if (game_dl_d && !game_dl) loaded <= 1'b1;
end

// The backup SRAM to and from the SD card, as the Atomiswave core does it: a game's load clears it first (the last
// game's must not stay), Main_MiSTer then sends the saved file if there is one (index 4); the core asks it to read the
// SRAM back (ioctl_upload_req) when the OSD opens after the game wrote it (Autosave NVRAM On, the default) and on Save
// NVRAM. (The MIE's EEPROM, the BIOS's and the games' settings, is not saved yet: it starts from the header's every load.)
wire        nv_dl = ioctl_download && (ioctl_index[7:0] == NV_INDEX);
wire        nv_ul = ioctl_upload && (ioctl_index[7:0] == NV_INDEX);
wire        sram_wr;
reg         part_dl_d = 1'b0, nv_cleared = 1'b0, nv_clr = 1'b0;
reg         nv_dirty = 1'b0, nv_ul_d = 1'b0, osd_d = 1'b0, save_d = 1'b0;
always @(posedge clk_sys)
begin
	part_dl_d <= part_dl;
	nv_clr <= part_dl && !part_dl_d && !nv_cleared;
	if (nv_clr) nv_cleared <= 1'b1;
	if (game_dl_d && !game_dl) nv_cleared <= 1'b0;
	nv_ul_d <= nv_ul;
	osd_d   <= OSD_STATUS;
	save_d  <= status[11];
	nv_req  <= (nv_dirty & !status[10] & OSD_STATUS & !osd_d) | (status[11] & !save_d);
	if (sram_wr) nv_dirty <= 1'b1;
	else if (game_dl || part_dl || nv_dl || (nv_ul && !nv_ul_d)) nv_dirty <= 1'b0;
end

wire        reset_sw = RESET | status[0] | buttons[1];
// the machine is held at least 4,096 clocks after its last reason (time for cpu_clk.sv to see it) and while the CPU's
// clock is being set; a new clock is set only then, so it never changes under a running CPU
(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [1:0] ccb_s;
reg  [11:0] hold_n;
wire        hold_why = reset_sw | game_dl | part_dl | nv_dl | ~loaded | ~pll_locked;
always @(posedge clk_sys)
begin
	ccb_s <= {ccb_s[0], cpu_clk_busy};
	hold_n <= hold_why ? 12'hFFF : (hold_n != 12'd0) ? hold_n - 12'd1 : 12'd0;
	hold <= hold_why | (hold_n != 12'd0) | ccb_s[1];
end

///////////////////////   INPUT   ///////////////////////

// MiSTer joystick bits: 0 right, 1 left, 2 down, 3 up, then J1's buttons: 4 to 9 buttons 1 to 6, 10 Start, 11 Coin,
// 12 Test, 13 Service. The JVS I/O board's key bits (naomi_maple.sv): 15 start, 14 service, 13 up, 12 down, 11 left,
// 10 right, 9 button 1 ... 4 button 6. The test switch is the cabinet's: either player's Test; coin slots 1 and 2.
function automatic [15:0] napad(input [31:0] j);
	napad = {j[10], j[13], j[3], j[2], j[1], j[0], j[4], j[5], j[6], j[7], j[8], j[9], 4'b0000};
endfunction
// the joysticks registered here first: hps_io's registers sit far from the MIE, and joystick -> the MIE's answer
// switches (b0/b1) was the system clock's worst path in build s2 (0.511 ns short); one clock of 81 MHz later
reg  [31:0] joy0_q = 32'd0, joy1_q = 32'd0;
always @(posedge clk_sys) begin joy0_q <= joystick_0; joy1_q <= joystick_1; end
wire [15:0] pad [0:3];
assign pad[0] = napad(joy0_q);
assign pad[1] = napad(joy1_q);
// the OSD's Service menu: the cabinet's Test switch held a quarter of a second, as if pressed (the BIOS's test menu)
reg  [24:0] svc_n = 25'd0;
reg         svc_d = 1'b0;
always @(posedge clk_sys)
begin
	svc_d <= status[12];
	if (status[12] && !svc_d) svc_n <= 25'd20_000_000;
	else if (svc_n != 25'd0) svc_n <= svc_n - 25'd1;
end
assign pad[2] = {15'd0, joy0_q[12] | joy1_q[12] | (svc_n != 25'd0)};
assign pad[3] = 16'd0;
wire  [3:0] coin = {2'b00, joy1_q[11], joy0_q[11]};

///////////////////////   THE MACHINE   ///////////////////////

wire        ce_pix, hblank, vblank, hsync, vsync, field;
wire [23:0] rgb;
wire [255:0] dbg;
wire [191:0] dbg2;
wire [31:0] dbg3;
wire        hdr_ok;
wire        hdr_noel;          // the game's header page: flags bit 1, a game that runs slower with the elastic vblank
// The OSD's Elastic vblank (status 25:24, never used before, so an earlier core's CFG starts at Auto; 2026-12-17, as
// the Atomiswave core's d062daf): Auto as the game's header says (off where tools/naomi_rom marks the game: the
// Atomiswave conversions Metal Slug 6 and Dirty Pigskin Football, which draw a picture every two vblanks, so that
// holding the interrupt for the scene stretches them: on the Atomiswave 40.5 / 21-27 and 34.4 / 28.0 game frames a
// second without / with it; and NeoGeo Battle Coliseum, whose intro stutters with it there),
// On, Off (to try a game the other way).
wire        elastic = (status[25:24] == 2'd0) ? ~hdr_noel : (status[25:24] == 2'd1);
// The OSD's Audio level (status 28:26, never used before; 2026-12-19, the owner: the Atomiswave games at that core's level
// without a tweak): Auto is the game's own level from its header page (flags bits 4:2, the same numbers as the menu's:
// -18 dB in the Atomiswave conversions, which is the Atomiswave core's output), else AUD_DEF. The release 20261214 had
// it in 15:14 without Auto (0 dB first): those bits are left unused. +6 and +12 dB (5 and 6, 2026-12-22, the owner: some
// games are quiet) after the rest, so that the numbers saved and in the header pages keep their meaning.
localparam [2:0] AUD_DEF = 3'd2;   // the NAOMI games': 1 0 dB, 2 -6 dB, 3 -12 dB, 4 -18 dB (the owner, 2026-12-19: -6 dB a
                                   // good default for every one; at 0 dB Heavy Metal, Giga Wing 2 and CvS2 clip)
wire  [2:0] hdr_aud;
reg   [2:0] audio_att;             // aica_top's out_att: the menu's number less one, +6 dB -1, +12 dB -2
always @(posedge clk_sys) begin
	logic [2:0] lvl;
	lvl = (status[28:26] != 3'd0) ? status[28:26] : (hdr_aud != 3'd0) ? hdr_aud : AUD_DEF;
	audio_att <= (lvl == 3'd5) ? 3'b111 : (lvl == 3'd6) ? 3'b110 : (lvl == 3'd7) ? 3'd0 : lvl - 3'd1;
end
wire signed [15:0] audio_l, audio_r;
// the timers' 50 MHz against the CPU's clock: 25 x divider / 405 of it (cpu_clk.sv)
// the end-of-list interrupts from the list builder as before 2026-12-10 (ta_late): off, as in the Atomiswave's releases.
// The DDR3 arbiter's writes over reads (ddr_wovr, aw2d_ddrarb.sv): on again (3'b011, 2026-12-17: the list builder's
// and the TA FIFO's writes, bit 0, and the CPU bus's write-backs, bit 1, as in the Atomiswave's releases since 20261210m),
// for a candidate that must qualify at 115.7 MHz on its own placement before it ships (else back to 3'b000, as the
// release). kx14 and kz3 (on) stood still in games he14 (off) runs; the switch build wsw3 ran those games either way in
// one placement, and it has the DDR3 port terminator's fix that kx14 and kz3 lacked (docs/naomi.md).
// The switch build (the macro NAOMI_WOVRSW, a diagnostic, never a release; 2026-12-17): bits 0 and 1 from status 22 and
// 23, which no menu line shows (the CFG's byte 2, bits 6 and 7), so that one placement tries both ways (on the
// Atomiswave only such a build told a placement's freeze from the switch's, 20261210e_sw).
`ifdef NAOMI_WOVRSW
wire  [2:0] ddr_wovr = {1'b0, status[23:22]};
`else
wire  [2:0] ddr_wovr = 3'b011;
`endif
// The DDR3 side (the arbiter, the scan-out, aw_nvram.sv) is held in reset with the MiSTer's own reset, RESET, and 1,024
// clocks after it, as in the Dreamcast core. Main_MiSTer keeps the FPGA's DDR3 ports in reset while it configures the
// FPGA, opens them just after (do_bridge), and lets RESET go once its next program has started. Until 2026-12-20 this
// reset was ~pll_locked alone: with the PLL locked before the registers started there was none, the scan-out read at
// once, the read was lost at the closed port, and the arbiter waited for its data forever with every write held behind
// it: no header, no game, a black picture (build dd14, Puyo Puyo Da! loaded again and again: 8 of 24 loads, in which
// nothing was written to DDR3 from the load's beginning, not even aw_nvram.sv's clear; tb_aw.cpp -nomemrst -portlate
// does the same). hold outlasts it by 3,000 clocks, and Main_MiSTer's downloads come only after RESET.
(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [1:0] rst_sys_s = 2'b11;
reg  [9:0] rst_mem_n = 10'h3FF;
reg        rst_mem = 1'b1;
always @(posedge clk_sys)
begin
	rst_sys_s <= {rst_sys_s[0], RESET};
	rst_mem_n <= (rst_sys_s[1] | ~pll_locked) ? 10'h3FF : (rst_mem_n != 10'd0) ? rst_mem_n - 10'd1 : 10'd0;
	rst_mem <= rst_sys_s[1] | ~pll_locked | (rst_mem_n != 10'd0);
end
aw_sys #(.PCLK_NUM(275), .PCLK_DEN(405), .PCLK_RT(1), .CLK_HZ(81_000_000)) u_sys
(
	.clk_cpu(clk_cpu), .clk(clk_sys), .rst_mem(rst_mem), .rst(hold), .hdr_ok(hdr_ok), .hdr_noel(hdr_noel), .hdr_aud(hdr_aud), .pclk_num(cpu_pclk),
	.pad(pad), .pad_present(4'b0011), .coin(coin),
	.p240(v_p240), .p480(p480), .swap(v_swap), .filt(v_filt), .flip(status[16]), .elastic(elastic), .ta_late(1'b0), .ddr_wovr(ddr_wovr), .spg_fast(1'b0), .l2_dis(1'b0),
	.ce_pix, .hblank, .vblank, .hsync, .vsync, .field, .rgb,
	.audio_l, .audio_r, .audio_att(audio_att),
	.ld_we(1'b0), .ld_addr(26'd0), .ld_data(64'd0), .ld_be(8'd0), .ld_busy(),
	.nv_clr, .nv_dl, .nv_wr(ioctl_wr), .nv_ul, .nv_addr(ioctl_addr[16:0]), .nv_wdata(ioctl_dout), .nv_rdata, .nv_stall,
	.sram_wr,
	.ddr_busy(DDRAM_BUSY), .ddr_burst(DDRAM_BURSTCNT), .ddr_addr(DDRAM_ADDR), .ddr_dout(DDRAM_DOUT),
	.ddr_dout_ready(DDRAM_DOUT_READY), .ddr_rd(DDRAM_RD), .ddr_din(DDRAM_DIN), .ddr_be(DDRAM_BE), .ddr_we(DDRAM_WE),
`ifdef AW_SDRAM_PINS
	.sd_a, .sd_ba, .sd_cmd, .sd_dq_o, .sd_dq_oe, .sd_dq_i(SDRAM_DQ),
`endif
	.dbg, .dbg2, .dbg3, .dbg_reg(), .dbg_reg_we(), .dbg_reg_addr(), .dbg_reg_wdata(), .dbg_ta()
);
assign DDRAM_CLK = clk_sys;

assign AUDIO_L = audio_l;
assign AUDIO_R = audio_r;

///////////////////////   VIDEO   ///////////////////////

// (status bits 5 and 7 were the diagnostic overlay and the second-level cache's switch, taken out 2026-11-29 for the
// room they took, as on the Atomiswave core: the debug builds' register log, AW_DBGLOG, shows what the overlay did)
wire [23:0] ovl_rgb = hold ? 24'd0 : rgb;

wire        vga_de_mix;
assign CLK_VIDEO = clk_sys;
assign VGA_F1 = field;
assign VGA_SL = 2'd0;
`ifdef AW_HDMI_ONLY
assign HDMI_BOB_DEINT = 1'b0;           // 480p only: nothing to deinterlace (the scaler's INTER is off, sys_top.v)
`else
assign HDMI_BOB_DEINT = status[4];
`endif
video_mixer #(.LINE_LENGTH(640), .HALF_DEPTH(0), .GAMMA(1)) video_mixer
(
	.CLK_VIDEO(clk_sys),
	.CE_PIXEL(CE_PIXEL),
	.ce_pix(ce_pix),
	.scandoubler(1'b0),         // none in either build: the DV1 build has 480p, the HDMI build has no analogue output
	.hq2x(1'b0),
	.gamma_bus(gamma_bus),
	.R(ovl_rgb[23:16]),
	.G(ovl_rgb[15:8]),
	.B(ovl_rgb[7:0]),
	.HSync(hsync),
	.VSync(vsync),
	.HBlank(hblank),
	.VBlank(vblank),
	.HDMI_FREEZE(1'b0),
	.freeze_sync(),
	.VGA_R(VGA_R),
	.VGA_G(VGA_G),
	.VGA_B(VGA_B),
	.VGA_VS(VGA_VS),
	.VGA_HS(VGA_HS),
	.VGA_DE(vga_de_mix)
);

`ifdef MISTER_DEBUG_NOHDMI
assign VGA_DE    = vga_de_mix;
assign VIDEO_ARX = 13'd4;
assign VIDEO_ARY = 13'd3;
`else
video_freak video_freak
(
	.CLK_VIDEO(CLK_VIDEO),
	.CE_PIXEL(CE_PIXEL),
	.VGA_VS(VGA_VS),
	.HDMI_WIDTH(HDMI_WIDTH),
	.HDMI_HEIGHT(HDMI_HEIGHT),
	.VGA_DE(VGA_DE),
	.VIDEO_ARX(VIDEO_ARX),
	.VIDEO_ARY(VIDEO_ARY),
	.VGA_DE_IN(vga_de_mix),
	.ARX(fs_int ? HDMI_WIDTH  : (ar == 2'd0) ? 12'd4 : {10'd0, ar - 2'd1}),
	.ARY(fs_int ? HDMI_HEIGHT : (ar == 2'd0) ? 12'd3 : 12'd0),
	.CROP_SIZE(12'd0),
	.CROP_OFF(5'd0),
	.SCALE(scale_sel)
);
`endif

///////////////////////   LED   ///////////////////////

// on while loading or held, then blinking with the fields the renderer draws
assign LED_USER = hold ? 1'b1 : dbg[124];

endmodule
