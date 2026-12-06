// naomi_mie.sv: the NAOMI's MIE (315-6146, the Maple-to-JVS bridge) and one JVS I/O board (837-13551) behind it, in
// logic: each Maple frame for bus A is answered exactly as tools/naomi_mie/mie.c answers it (Flycast's BaseMIE,
// MIEImpl and jvs_837_13551). An ARM core ran mie.c here before (about 1,200 ALMs with its program RAM), then a
// sequencer of 84 states (863 ALMs); this is a small engine running a program of byte operations, one instruction a
// clock, from a block RAM (tools/naomi_mie/mkrom.py assembles it: its listing is below). sim/holly/tb_mie.cpp runs
// mie.c beside it and compares every answer.
//
// naomi_maple.sv holds the frame (fin, 32-bit words, the header first), the answer (fout, written a byte at a time)
// and the EEPROM, and starts this with the frame's words; `done` gives the answer's words (0: no answer).
//
// As in mie.c: node 1's stored repeat request (63 bytes; node 2's is never sent anywhere that answers), the answers
// collected for a channel (192 bytes; channels share them by their low two bits, each of the 32 keeps its length), the
// coin counts (16 bits kept, 14 sent), the answer's 512-byte limit. A JVS packet's bytes are read where they are (the
// frame, the stored request) rather than copied first; a JVS answer is written straight into its channel's buffer and
// kept only if it fits. Only packets that read past their own end (no game sends them) can be answered differently.
//
// The engine: A (16 bits), 32 registers of 16 bits (an MLAB; the program's names: mkrom.py's REGS), the flag C (the
// last ADD / SUB / CMP's carry: A >= B for the last two), a loop count LC. MA addresses every byte read, one clock
// after it is set: 000-3FF the frame (byte 4 its first data byte), 400-7FF the RAM (dm: the channels' answers at 100
// apart, node 1's request at 4C1, the channels' lengths at 6C0, the long strings), 800-87F the EEPROM, C00-C09 the
// inputs (players' switches, coin presses, test, the frame's words, OP, JS). Bytes go out through OP, by T: the answer
// (fout, up to 512 bytes), the channel CHR's answers (written below 192; JS sums them), the RAM raw (row CHR), the
// EEPROM. Instructions (20 bits):
//   00 iiiiiiii tttttttttt   BEQ: to t if A[7:0] == i
//   01 fff iiiiiiiiiiiiiii   with B = i: LD A=B, ADD, SUB, AND, CMP (C), OUT (a byte out), MAR (MA=B)
//   10 fff rrrrr bb n p      with B = register r, the byte at MA, or A (b); as above, ST (r=A); n: MA+1 after;
//                            p: repeated LC times
//   11 000 icccc tttttttttt  J: to t if cond (always, A == 0, C, crazy, addressed, reset pending, CHR repeats) ^ i
//   11 001 rrrrr tttttttttt  CALL (r = the next address), 010 RET (to r), 011 LOOP (to t while LC-- != 1),
//   11 100 ...   v www oooo  SETOP (OP = A, JS = 0, T), SETCH, SETLC (from A), SWAP (A's bytes), WAIT (a frame),
//                            DONE, FLAG (www = v: crazy, addressed, reset pending, CHR's repeat, every repeat)
`default_nettype none
module naomi_mie (
	input  logic        clk,
	input  logic        rst,
	input  logic        start,          // a frame is in fin (a pulse)
	input  logic [7:0]  words,          // its words, the header included
	output logic        done,           // the answer is in fout (a pulse)
	output logic [8:0]  ans,            // its words

	output logic [7:0]  fin_ra,         // fin: the word read, its data a clock later
	input  logic [31:0] fin_q,
	output logic        fo_we,          // fout: a byte written (word fo_a[8:2], lane fo_a[1:0])
	output logic [8:0]  fo_a,
	output logic [7:0]  fo_d,
	output logic [6:0]  ee_a,           // the EEPROM: the byte read (its data a clock later), or written (ee_we)
	input  logic [7:0]  ee_q,
	output logic        ee_we,
	output logic [7:0]  ee_d,

	input  logic [15:0] p1,             // the players' NAOMI key bits (1 = pressed: 15 start, 14 service, 13 up,
	input  logic [15:0] p2,             // 12 down, 11 left, 10 right, 9 button 1 ... 4 button 6)
	input  logic [7:0]  coin1,          // the coin slots' presses (counting, wrapping)
	input  logic [7:0]  coin2,
	input  logic        test
);
	// ---------------------------------------------------------------- the program, the RAM's first contents (made by
	// tools/naomi_mie/mkrom.py: its output in place of the lines below, to the second initial block's end)
	// 927 instructions of 1,024
	localparam logic [4:0] R_C0 = 5'd0;
	localparam logic [4:0] R_C1 = 5'd1;
	localparam logic [4:0] R_H = 5'd2;
	localparam logic [4:0] R_RL0 = 5'd3;
	localparam logic [4:0] R_FWL = 5'd4;
	localparam logic [4:0] R_FWH = 5'd5;
	localparam logic [4:0] R_NEND = 5'd6;
	localparam logic [4:0] R_SUB = 5'd7;
	localparam logic [4:0] R_NODE = 5'd8;
	localparam logic [4:0] R_LEN = 5'd9;
	localparam logic [4:0] R_CH = 5'd10;
	localparam logic [4:0] R_CMDOFF = 5'd11;
	localparam logic [4:0] R_CNT = 5'd12;
	localparam logic [4:0] R_IDX = 5'd13;
	localparam logic [4:0] R_PK = 5'd14;
	localparam logic [4:0] R_PK2 = 5'd15;
	localparam logic [4:0] R_MLEN = 5'd16;
	localparam logic [4:0] R_LEFT = 5'd17;
	localparam logic [4:0] R_OLEN = 5'd18;
	localparam logic [4:0] R_JI = 5'd19;
	localparam logic [4:0] R_J1 = 5'd20;
	localparam logic [4:0] R_J2 = 5'd21;
	localparam logic [4:0] R_B0 = 5'd22;
	localparam logic [4:0] R_B1 = 5'd23;
	localparam logic [4:0] R_TST = 5'd24;
	localparam logic [4:0] R_LT = 5'd25;
	localparam logic [4:0] R_LS1 = 5'd26;
	localparam logic [4:0] R_LL = 5'd27;
	localparam logic [4:0] R_TA = 5'd28;
	localparam logic [4:0] R_TB = 5'd29;
	(* ramstyle = "M10K" *) logic [19:0] uc [0:1023];
	initial begin
		for (int r = 0; r < 1024; r++) uc[r] = 20'h00000;
		uc[0] = 20'h40000;    // reset: ldi 0    (the coin counts, the slots' presses seen; no stored request)
		uc[1] = 20'hb8000;    // st C0
		uc[2] = 20'hb8400;    // st C1
		uc[3] = 20'hb8800;    // st H
		uc[4] = 20'hb8c00;    // st RL0
		uc[5] = 20'h409bf;    // ldi 0x09BF    (the upload's sum, kept as sum - 06F641 (0: Power Stone's))
		uc[6] = 20'hb9000;    // st FWL
		uc[7] = 20'h400f9;    // ldi 0xF9
		uc[8] = 20'hb9400;    // st FWH
		uc[9] = 20'h40002;    // ldi 2    (no channel's answers)
		uc[10] = 20'he0002;    // setch
		uc[11] = 20'h400c0;    // ldi 0xC0
		uc[12] = 20'he0021;    // setop 2
		uc[13] = 20'h40020;    // ldi 32
		uc[14] = 20'he0003;    // setlc
		uc[15] = 20'h40000;    // ldi 0
		uc[16] = 20'ha8240;    // outa rep
		uc[17] = 20'hc001a;    // j idle
		uc[18] = 20'h70c08;    // pad: mari IO_OP    (the answer padded to words; done)
		uc[19] = 20'h80100;    // pad1: ldm
		uc[20] = 20'h58003;    // andi 3
		uc[21] = 20'hc0819;    // jz fin
		uc[22] = 20'h40000;    // ldi 0
		uc[23] = 20'ha8200;    // outa
		uc[24] = 20'hc0013;    // j pad1
		uc[25] = 20'he0006;    // fin: done
		uc[26] = 20'he0005;    // idle: wait
		uc[27] = 20'h40000;    // ldi 0    (the answer from its first byte)
		uc[28] = 20'he0001;    // setop 0
		uc[29] = 20'h70c07;    // mari IO_WORDS    (the frame's end (words 0: 256))
		uc[30] = 20'h80100;    // ldm
		uc[31] = 20'h50001;    // subi 1
		uc[32] = 20'h580ff;    // andi 0xFF
		uc[33] = 20'h48001;    // addi 1
		uc[34] = 20'h88200;    // adda
		uc[35] = 20'h88200;    // adda
		uc[36] = 20'hb9800;    // st NEND
		uc[37] = 20'h70000;    // mari 0    (the command, the header's byte 0)
		uc[38] = 20'h80100;    // ldm
		uc[39] = 20'h21882;    // beq 0x86, m86
		uc[40] = 20'h20047;    // beq 0x80, m80
		uc[41] = 20'h20872;    // beq 0x82, m82
		uc[42] = 20'h2103c;    // beq 0x84, m84
		uc[43] = 20'h00833;    // beq 0x02, m02
		uc[44] = 20'h00c35;    // beq 0x03, m03
		uc[45] = 20'h01035;    // beq 0x04, m03
		uc[46] = 20'h680fd;    // fd: outi 0xFD    (01 and others: "unknown command", as the real MIE)
		uc[47] = 20'h68000;    // outi 0
		uc[48] = 20'h68020;    // outi 0x20
		uc[49] = 20'h68000;    // outi 0
		uc[50] = 20'hc0019;    // j fin
		uc[51] = 20'h68006;    // m02: outi 0x06    (02 to 04: the frame's recipient and sender swapped)
		uc[52] = 20'hc0036;    // j m03a
		uc[53] = 20'h68007;    // m03: outi 0x07
		uc[54] = 20'h70002;    // m03a: mari 2
		uc[55] = 20'ha8100;    // outm
		uc[56] = 20'h70001;    // mari 1
		uc[57] = 20'ha8100;    // outm
		uc[58] = 20'h68000;    // outi 0
		uc[59] = 20'hc0019;    // j fin
		uc[60] = 20'h68085;    // m84: outi 0x85    (84, self test: and a zero word)
		uc[61] = 20'h70002;    // mari 2
		uc[62] = 20'ha8100;    // outm
		uc[63] = 20'h70001;    // mari 1
		uc[64] = 20'ha8100;    // outm
		uc[65] = 20'h68001;    // outi 1
		uc[66] = 20'h40004;    // ldi 4
		uc[67] = 20'he0003;    // setlc
		uc[68] = 20'h40000;    // ldi 0
		uc[69] = 20'ha8240;    // outa rep
		uc[70] = 20'hc0019;    // j fin
		uc[71] = 20'h70005;    // m80: mari 5
		uc[72] = 20'h80100;    // ldm
		uc[73] = 20'h3fc63;    // beq 0xFF, m80e
		uc[74] = 20'h4001c;    // ldi 28
		uc[75] = 20'he0003;    // setlc
		uc[76] = 20'h70004;    // mari 4
		uc[77] = 20'h40000;    // ldi 0
		uc[78] = 20'h881c0;    // addm+ rep
		uc[79] = 20'hbd000;    // st J1
		uc[80] = 20'h89000;    // add FWL
		uc[81] = 20'hb9000;    // st FWL
		uc[82] = 20'hc5056;    // jnc m80a
		uc[83] = 20'h81400;    // ld FWH
		uc[84] = 20'h48001;    // addi 1
		uc[85] = 20'hb9400;    // st FWH
		uc[86] = 20'h68080;    // m80a: outi 0x80
		uc[87] = 20'h68000;    // outi 0
		uc[88] = 20'h68020;    // outi 0x20
		uc[89] = 20'h68001;    // outi 1
		uc[90] = 20'had000;    // out J1
		uc[91] = 20'h68000;    // outi 0
		uc[92] = 20'h68000;    // outi 0
		uc[93] = 20'h68000;    // outi 0
		uc[94] = 20'h68007;    // m80b: outi 0x07
		uc[95] = 20'h68000;    // outi 0
		uc[96] = 20'h68020;    // outi 0x20
		uc[97] = 20'h68000;    // outi 0
		uc[98] = 20'hc0019;    // j fin
		uc[99] = 20'he0007;    // m80e: fclr crazy    (which program it was)
		uc[100] = 20'h81400;    // ld FWH
		uc[101] = 20'h580ff;    // andi 0xFF
		uc[102] = 20'hc486a;    // jnz m80f
		uc[103] = 20'h81000;    // ld FWL
		uc[104] = 20'hc486a;    // jnz m80f
		uc[105] = 20'he0087;    // fset crazy
		uc[106] = 20'h409bf;    // m80f: ldi 0x09BF
		uc[107] = 20'hb9000;    // st FWL
		uc[108] = 20'h400f9;    // ldi 0xF9
		uc[109] = 20'hb9400;    // st FWH
		uc[110] = 20'h40000;    // ldi 0    (the stored requests forgotten)
		uc[111] = 20'hb8c00;    // st RL0
		uc[112] = 20'he0047;    // fclr repall
		uc[113] = 20'hc005e;    // j m80b
		uc[114] = 20'h68083;    // m82: outi 0x83    (82, the ID: two answers)
		uc[115] = 20'h68000;    // outi 0
		uc[116] = 20'h68020;    // outi 0x20
		uc[117] = 20'h68007;    // outi 7
		uc[118] = 20'h705c0;    // mari RAM_ID
		uc[119] = 20'h4001c;    // ldi 28
		uc[120] = 20'he0003;    // setlc
		uc[121] = 20'ha81c0;    // outm+ rep
		uc[122] = 20'h68083;    // outi 0x83
		uc[123] = 20'h68000;    // outi 0
		uc[124] = 20'h68020;    // outi 0x20
		uc[125] = 20'h68005;    // outi 5
		uc[126] = 20'h40014;    // ldi 20
		uc[127] = 20'he0003;    // setlc
		uc[128] = 20'ha81c0;    // outm+ rep
		uc[129] = 20'hc0019;    // j fin
		uc[130] = 20'h81800;    // m86: ld NEND    (no data: the MIE's 64 words)
		uc[131] = 20'h50004;    // subi 4
		uc[132] = 20'hc08c1;    // jz dump
		uc[133] = 20'h70004;    // mari 4    (the subcommand (the other program: 13 and 17 swapped))
		uc[134] = 20'h80100;    // ldm
		uc[135] = 20'hc588e;    // jncrazy m86b
		uc[136] = 20'h04c8b;    // beq 0x13, m86a
		uc[137] = 20'h05c8d;    // beq 0x17, m86c
		uc[138] = 20'hc008e;    // j m86b
		uc[139] = 20'h40017;    // m86a: ldi 0x17
		uc[140] = 20'hc008e;    // j m86b
		uc[141] = 20'h40013;    // m86c: ldi 0x13
		uc[142] = 20'hb9c00;    // m86b: st SUB
		uc[143] = 20'h40000;    // ldi 0
		uc[144] = 20'hba000;    // st NODE
		uc[145] = 20'hba400;    // st LEN
		uc[146] = 20'hba800;    // st CH
		uc[147] = 20'h40007;    // ldi 7
		uc[148] = 20'hbac00;    // st CMDOFF
		uc[149] = 20'h81800;    // ld NEND    (3 bytes or more: node, length, the packet's place)
		uc[150] = 20'h60007;    // cmpi 7
		uc[151] = 20'hc50ad;    // jnc m86e
		uc[152] = 20'h81c00;    // ld SUB    ((8 or more, not 13: the long form, a channel))
		uc[153] = 20'h04ca8;    // beq 0x13, m86d
		uc[154] = 20'h81800;    // ld NEND
		uc[155] = 20'h6000c;    // cmpi 12
		uc[156] = 20'hc50a8;    // jnc m86d
		uc[157] = 20'h70009;    // mari 9
		uc[158] = 20'h80180;    // ldm+
		uc[159] = 20'h5801f;    // andi 0x1F
		uc[160] = 20'hba800;    // st CH
		uc[161] = 20'h80180;    // ldm+
		uc[162] = 20'hba000;    // st NODE
		uc[163] = 20'h80100;    // ldm
		uc[164] = 20'hba400;    // st LEN
		uc[165] = 20'h4000c;    // ldi 12
		uc[166] = 20'hbac00;    // st CMDOFF
		uc[167] = 20'hc00ad;    // j m86e
		uc[168] = 20'h70005;    // m86d: mari 5
		uc[169] = 20'h80180;    // ldm+
		uc[170] = 20'hba000;    // st NODE
		uc[171] = 20'h80100;    // ldm
		uc[172] = 20'hba400;    // st LEN
		uc[173] = 20'h81c00;    // m86e: ld SUB
		uc[174] = 20'h05d0b;    // beq 0x17, s17
		uc[175] = 20'h05505;    // beq 0x15, s15
		uc[176] = 20'h0650b;    // beq 0x19, s17
		uc[177] = 20'h0850b;    // beq 0x21, s17
		uc[178] = 20'h04ce3;    // beq 0x13, s13
		uc[179] = 20'h09d23;    // beq 0x27, s27
		uc[180] = 20'h0d552;    // beq 0x35, s35
		uc[181] = 20'h0cd57;    // beq 0x33, s33
		uc[182] = 20'h02d62;    // beq 0x0B, s0b
		uc[183] = 20'h00d7d;    // beq 0x03, s03
		uc[184] = 20'h0c58b;    // beq 0x31, s31
		uc[185] = 20'h0059a;    // beq 0x01, s01
		uc[186] = 20'h135a5;    // beq 0x4D, s4d
		uc[187] = 20'h10419;    // beq 0x41, fin    (the RS422 port: nothing there)
		uc[188] = 20'h11c19;    // beq 0x47, fin
		uc[189] = 20'h12419;    // beq 0x49, fin
		uc[190] = 20'h12c19;    // beq 0x4B, fin
		uc[191] = 20'h13c19;    // beq 0x4F, fin
		uc[192] = 20'hc002e;    // j fd
		uc[193] = 20'h40040;    // dump: ldi 0x40
		uc[194] = 20'hcef76;    // call LL, r87
		uc[195] = 20'h68086;    // outi 0x86
		uc[196] = 20'h680c3;    // outi 0xC3
		uc[197] = 20'h68000;    // outi 0x00
		uc[198] = 20'h68001;    // outi 0x01
		uc[199] = 20'h40035;    // ldi 53
		uc[200] = 20'he0003;    // setlc
		uc[201] = 20'h400ff;    // ldi 0xFF
		uc[202] = 20'ha8240;    // outa rep
		uc[203] = 20'h680f3;    // outi 0xF3
		uc[204] = 20'h680ed;    // outi 0xED
		uc[205] = 20'h6804d;    // outi 0x4D
		uc[206] = 20'h4002b;    // ldi 43
		uc[207] = 20'he0003;    // setlc
		uc[208] = 20'h400ff;    // ldi 0xFF
		uc[209] = 20'ha8240;    // outa rep
		uc[210] = 20'h680c3;    // outi 0xC3
		uc[211] = 20'h68000;    // outi 0x00
		uc[212] = 20'h68080;    // outi 0x80
		uc[213] = 20'h680f3;    // outi 0xF3
		uc[214] = 20'h680ed;    // outi 0xED
		uc[215] = 20'h6804d;    // outi 0x4D
		uc[216] = 20'h40086;    // ldi 134
		uc[217] = 20'he0003;    // setlc
		uc[218] = 20'h400ff;    // ldi 0xFF
		uc[219] = 20'ha8240;    // outa rep
		uc[220] = 20'h40006;    // ldi 6
		uc[221] = 20'he0003;    // setlc
		uc[222] = 20'h68069;    // _b220: outi 0x69
		uc[223] = 20'h68000;    // outi 0x00
		uc[224] = 20'hd80de;    // loop _b220
		uc[225] = 20'h68000;    // outi 0x00
		uc[226] = 20'hc0019;    // j fin
		uc[227] = 20'h82400;    // s13: ld LEN
		uc[228] = 20'hc08f5;    // jz s13a
		uc[229] = 20'h60040;    // cmpi 64
		uc[230] = 20'hc10f5;    // jc s13a
		uc[231] = 20'h82000;    // ld NODE
		uc[232] = 20'h004ea;    // beq 1, s13k
		uc[233] = 20'hc00f5;    // j s13a
		uc[234] = 20'h82400;    // s13k: ld LEN
		uc[235] = 20'hb8c00;    // st RL0
		uc[236] = 20'he0003;    // setlc
		uc[237] = 20'h40000;    // ldi 0
		uc[238] = 20'he0002;    // setch
		uc[239] = 20'h400c1;    // ldi 0xC1
		uc[240] = 20'he0021;    // setop 2
		uc[241] = 20'hb2c00;    // mar CMDOFF
		uc[242] = 20'ha81c0;    // outm+ rep
		uc[243] = 20'h40000;    // ldi 0
		uc[244] = 20'he0001;    // setop 0
		uc[245] = 20'h40001;    // s13a: ldi 1    (the frame's own subcommand + 1)
		uc[246] = 20'hcef76;    // call LL, r87
		uc[247] = 20'h70004;    // mari 4
		uc[248] = 20'h80100;    // ldm
		uc[249] = 20'h48001;    // addi 1
		uc[250] = 20'ha8200;    // outa
		uc[251] = 20'h40000;    // ldi 0
		uc[252] = 20'hc18ff;    // jcrazy s13b
		uc[253] = 20'h82000;    // ld NODE
		uc[254] = 20'hcef8d;    // call LL, sense
		uc[255] = 20'ha8200;    // s13b: outa
		uc[256] = 20'h82400;    // ld LEN
		uc[257] = 20'h48001;    // addi 1
		uc[258] = 20'ha8200;    // outa
		uc[259] = 20'h68000;    // outi 0
		uc[260] = 20'hc0019;    // j fin
		uc[261] = 20'h70005;    // s15: mari 5    (15: receive)
		uc[262] = 20'h80100;    // ldm
		uc[263] = 20'h5801f;    // andi 0x1F
		uc[264] = 20'hba800;    // st CH
		uc[265] = 20'hce5ac;    // call LT, recv
		uc[266] = 20'hc0012;    // j pad
		uc[267] = 20'h40000;    // s17: ldi 0    (the channel's answers forgotten)
		uc[268] = 20'hcef80;    // call LL, wrlen
		uc[269] = 20'h82800;    // ld CH
		uc[270] = 20'he0002;    // setch
		uc[271] = 20'he0037;    // fclr rep
		uc[272] = 20'h81c00;    // ld SUB
		uc[273] = 20'h05d16;    // beq 0x17, s17a
		uc[274] = 20'h82000;    // ld NODE
		uc[275] = 20'h00515;    // beq 1, s17r
		uc[276] = 20'hc0116;    // j s17a
		uc[277] = 20'he00b7;    // s17r: fset rep    (node 1's request repeating after it)
		uc[278] = 20'hce613;    // s17a: call LT, prepkt
		uc[279] = 20'hbb000;    // st CNT
		uc[280] = 20'hce61e;    // call LT, sendm
		uc[281] = 20'h40001;    // ldi 1
		uc[282] = 20'hcef76;    // call LL, r87
		uc[283] = 20'h68018;    // outi 0x18
		uc[284] = 20'haa800;    // out CH
		uc[285] = 20'h83000;    // ld CNT
		uc[286] = 20'hc5920;    // jncrazy s17b
		uc[287] = 20'h4008e;    // ldi 0x8E
		uc[288] = 20'ha8200;    // s17b: outa
		uc[289] = 20'h68000;    // outi 0
		uc[290] = 20'hc0019;    // j fin
		uc[291] = 20'h40000;    // s27: ldi 0
		uc[292] = 20'hcef80;    // call LL, wrlen
		uc[293] = 20'h7000a;    // mari 10
		uc[294] = 20'h80100;    // ldm
		uc[295] = 20'hbb000;    // st CNT
		uc[296] = 20'h4000b;    // ldi 11
		uc[297] = 20'hbb400;    // st IDX
		uc[298] = 20'h83000;    // s27a: ld CNT
		uc[299] = 20'hc0947;    // jz s27c
		uc[300] = 20'h83400;    // ld IDX
		uc[301] = 20'h48001;    // addi 1
		uc[302] = 20'ha1800;    // cmp NEND
		uc[303] = 20'hc1147;    // jc s27c
		uc[304] = 20'hb3400;    // mar IDX
		uc[305] = 20'h80180;    // ldm+
		uc[306] = 20'hba000;    // st NODE
		uc[307] = 20'h80100;    // ldm
		uc[308] = 20'hba400;    // st LEN
		uc[309] = 20'h83400;    // ld IDX
		uc[310] = 20'h48002;    // addi 2
		uc[311] = 20'hbac00;    // st CMDOFF
		uc[312] = 20'h8a400;    // add LEN
		uc[313] = 20'hbb400;    // st IDX
		uc[314] = 20'hce613;    // call LT, prepkt
		uc[315] = 20'hce61e;    // call LT, sendm
		uc[316] = 20'h82800;    // ld CH
		uc[317] = 20'he0002;    // setch
		uc[318] = 20'he0037;    // fclr rep
		uc[319] = 20'h82000;    // ld NODE
		uc[320] = 20'h00542;    // beq 1, s27b
		uc[321] = 20'hc0143;    // j s27d
		uc[322] = 20'he00b7;    // s27b: fset rep
		uc[323] = 20'h83000;    // s27d: ld CNT
		uc[324] = 20'h50001;    // subi 1
		uc[325] = 20'hbb000;    // st CNT
		uc[326] = 20'hc012a;    // j s27a
		uc[327] = 20'h81c00;    // s27c: ld SUB
		uc[328] = 20'h0d412;    // beq 0x35, pad
		uc[329] = 20'h40001;    // ldi 1
		uc[330] = 20'hcef76;    // call LL, r87
		uc[331] = 20'h68026;    // outi 0x26
		uc[332] = 20'haa800;    // out CH
		uc[333] = 20'h82000;    // ld NODE
		uc[334] = 20'hcef8d;    // call LL, sense
		uc[335] = 20'ha8200;    // outa
		uc[336] = 20'h68000;    // outi 0
		uc[337] = 20'hc0019;    // j fin
		uc[338] = 20'h7000b;    // s35: mari 11    (35: receive (none yet: 16 and din[7]), then as 27)
		uc[339] = 20'h80100;    // ldm
		uc[340] = 20'hba400;    // st LEN
		uc[341] = 20'hce5ac;    // call LT, recv
		uc[342] = 20'hc0123;    // j s27
		uc[343] = 20'hce5ac;    // s33: call LT, recv    (33: receive (none yet: 16 and the node), then as 21)
		uc[344] = 20'h82800;    // ld CH
		uc[345] = 20'he0002;    // setch
		uc[346] = 20'he0037;    // fclr rep
		uc[347] = 20'h82000;    // ld NODE
		uc[348] = 20'h0055e;    // beq 1, s33a
		uc[349] = 20'hc015f;    // j s33b
		uc[350] = 20'he00b7;    // s33a: fset rep
		uc[351] = 20'hce613;    // s33b: call LT, prepkt
		uc[352] = 20'hce61e;    // call LT, sendm
		uc[353] = 20'hc0012;    // j pad
		uc[354] = 20'h70005;    // s0b: mari 5    (0B: EEPROM write: address, size (not past its end),)
		uc[355] = 20'h80180;    // ldm+
		uc[356] = 20'h5807f;    // andi 0x7F
		uc[357] = 20'hbd000;    // st J1
		uc[358] = 20'h80100;    // ldm
		uc[359] = 20'hbd400;    // st J2
		uc[360] = 20'h40080;    // ldi 128    (the bytes from 4; its first 4 bytes back)
		uc[361] = 20'h95000;    // sub J1
		uc[362] = 20'ha5400;    // cmp J2
		uc[363] = 20'hc116d;    // jc s0ba
		uc[364] = 20'hbd400;    // st J2
		uc[365] = 20'h85400;    // s0ba: ld J2
		uc[366] = 20'hc0976;    // jz s0bb
		uc[367] = 20'he0003;    // setlc
		uc[368] = 20'h85000;    // ld J1
		uc[369] = 20'he0031;    // setop 3
		uc[370] = 20'h70008;    // mari 8
		uc[371] = 20'ha81c0;    // outm+ rep
		uc[372] = 20'h40000;    // ldi 0
		uc[373] = 20'he0001;    // setop 0
		uc[374] = 20'h40001;    // s0bb: ldi 1
		uc[375] = 20'hcef76;    // call LL, r87
		uc[376] = 20'h40004;    // ldi 4
		uc[377] = 20'he0003;    // setlc
		uc[378] = 20'h70800;    // mari 0x800
		uc[379] = 20'ha81c0;    // outm+ rep
		uc[380] = 20'hc0019;    // j fin
		uc[381] = 20'h40020;    // s03: ldi 0x20    (03: EEPROM read to its end)
		uc[382] = 20'hcef76;    // call LL, r87
		uc[383] = 20'h70005;    // mari 5
		uc[384] = 20'h80100;    // ldm
		uc[385] = 20'h5807f;    // andi 0x7F
		uc[386] = 20'hbd000;    // st J1
		uc[387] = 20'h40080;    // ldi 128
		uc[388] = 20'h95000;    // sub J1
		uc[389] = 20'he0003;    // setlc
		uc[390] = 20'h85000;    // ld J1
		uc[391] = 20'h48800;    // addi 0x800
		uc[392] = 20'hb0200;    // mara
		uc[393] = 20'ha81c0;    // outm+ rep
		uc[394] = 20'hc0012;    // j pad
		uc[395] = 20'h40005;    // s31: ldi 5    (31: the DIP switches)
		uc[396] = 20'hcef76;    // call LL, r87
		uc[397] = 20'h68032;    // outi 0x32
		uc[398] = 20'h680ff;    // outi 0xFF
		uc[399] = 20'h680ff;    // outi 0xFF
		uc[400] = 20'h680ff;    // outi 0xFF
		uc[401] = 20'h68000;    // outi 0x00
		uc[402] = 20'h680ff;    // outi 0xFF
		uc[403] = 20'h680f9;    // outi 0xF9
		uc[404] = 20'h680ff;    // outi 0xFF
		uc[405] = 20'h4000c;    // ldi 12
		uc[406] = 20'he0003;    // setlc
		uc[407] = 20'h40000;    // ldi 0x00
		uc[408] = 20'ha8240;    // outa rep
		uc[409] = 20'hc0019;    // j fin
		uc[410] = 20'h40002;    // s01: ldi 2    (01: status)
		uc[411] = 20'hcef76;    // call LL, r87
		uc[412] = 20'h68002;    // outi 0x02
		uc[413] = 20'h68000;    // outi 0x00
		uc[414] = 20'h68000;    // outi 0x00
		uc[415] = 20'h68000;    // outi 0x00
		uc[416] = 20'h68036;    // outi 0x36
		uc[417] = 20'h68031;    // outi 0x31
		uc[418] = 20'h68034;    // outi 0x34
		uc[419] = 20'h68039;    // outi 0x39
		uc[420] = 20'hc0019;    // j fin
		uc[421] = 20'h40001;    // s4d: ldi 1
		uc[422] = 20'hcef76;    // call LL, r87
		uc[423] = 20'h68000;    // outi 0
		uc[424] = 20'h68000;    // outi 0
		uc[425] = 20'h68000;    // outi 0
		uc[426] = 20'h680ff;    // outi 0xFF
		uc[427] = 20'hc0019;    // j fin
		uc[428] = 20'hcef7b;    // recv: call LL, rdlen
		uc[429] = 20'hc49c1;    // jnz rv1
		uc[430] = 20'h82800;    // ld CH
		uc[431] = 20'he0002;    // setch
		uc[432] = 20'h40000;    // ldi 0
		uc[433] = 20'hc71c1;    // jnrep rv1
		uc[434] = 20'h80c00;    // ld RL0
		uc[435] = 20'hc09c1;    // jz rv1
		uc[436] = 20'h82000;    // ld NODE
		uc[437] = 20'hbb000;    // st CNT
		uc[438] = 20'h40001;    // ldi 1
		uc[439] = 20'hba000;    // st NODE
		uc[440] = 20'h404c1;    // ldi 0x4C1
		uc[441] = 20'hbb800;    // st PK
		uc[442] = 20'h80c00;    // ld RL0
		uc[443] = 20'hbc000;    // st MLEN
		uc[444] = 20'hbc400;    // st LEFT
		uc[445] = 20'hcea41;    // call LS1, send1
		uc[446] = 20'h83000;    // ld CNT
		uc[447] = 20'hba000;    // st NODE
		uc[448] = 20'hcef7b;    // call LL, rdlen
		uc[449] = 20'hbd000;    // rv1: st J1
		uc[450] = 20'hc49e1;    // jnz rv3
		uc[451] = 20'h81c00;    // ld SUB
		uc[452] = 20'h055d8;    // beq 0x15, rv2
		uc[453] = 20'h40005;    // ldi 5
		uc[454] = 20'hcef76;    // call LL, r87
		uc[455] = 20'h68016;    // outi 0x16
		uc[456] = 20'hcee07;    // call LL, rvhd
		uc[457] = 20'h68000;    // outi 0
		uc[458] = 20'haa800;    // out CH
		uc[459] = 20'h81c00;    // ld SUB
		uc[460] = 20'h0d5cf;    // beq 0x35, rva
		uc[461] = 20'h82000;    // ld NODE
		uc[462] = 20'hc01d0;    // j rvb
		uc[463] = 20'h82400;    // rva: ld LEN
		uc[464] = 20'hbd400;    // rvb: st J2
		uc[465] = 20'h4008e;    // ldi 0x8E
		uc[466] = 20'hc19d5;    // jcrazy rvc
		uc[467] = 20'h85400;    // ld J2
		uc[468] = 20'hcef8d;    // call LL, sense
		uc[469] = 20'ha8200;    // rvc: outa
		uc[470] = 20'had400;    // out J2
		uc[471] = 20'hd6400;    // ret LT
		uc[472] = 20'h40005;    // rv2: ldi 5
		uc[473] = 20'hcef76;    // call LL, r87
		uc[474] = 20'h68032;    // outi 0x32
		uc[475] = 20'hcee07;    // call LL, rvhd
		uc[476] = 20'h40004;    // ldi 4
		uc[477] = 20'he0003;    // setlc
		uc[478] = 20'h40000;    // ldi 0
		uc[479] = 20'ha8240;    // outa rep
		uc[480] = 20'hd6400;    // ret LT
		uc[481] = 20'h48017;    // rv3: addi 23    ((bytes + 19) / 4 + 1 words)
		uc[482] = 20'h88200;    // adda
		uc[483] = 20'h88200;    // adda
		uc[484] = 20'h88200;    // adda
		uc[485] = 20'h88200;    // adda
		uc[486] = 20'h88200;    // adda
		uc[487] = 20'h88200;    // adda
		uc[488] = 20'he0004;    // swap
		uc[489] = 20'hcef76;    // call LL, r87
		uc[490] = 20'h68016;    // outi 0x16
		uc[491] = 20'hcee07;    // call LL, rvhd
		uc[492] = 20'h68000;    // outi 0
		uc[493] = 20'haa800;    // out CH
		uc[494] = 20'h82800;    // ld CH
		uc[495] = 20'h58003;    // andi 3
		uc[496] = 20'he0004;    // swap
		uc[497] = 20'h48400;    // addi 0x400
		uc[498] = 20'hbd400;    // st J2
		uc[499] = 20'hb5400;    // mar J2
		uc[500] = 20'h4008e;    // ldi 0x8E    (the sense of the first answer's node)
		uc[501] = 20'hc19f8;    // jcrazy rvd
		uc[502] = 20'h80100;    // ldm
		uc[503] = 20'hcef8d;    // call LL, sense
		uc[504] = 20'ha8200;    // rvd: outa    (the answers)
		uc[505] = 20'h85000;    // ld J1
		uc[506] = 20'he0003;    // setlc
		uc[507] = 20'ha81c0;    // outm+ rep
		uc[508] = 20'h85000;    // ld J1    (zeros to the words' end)
		uc[509] = 20'h48017;    // addi 23
		uc[510] = 20'h5fffc;    // andi 0x7FFC
		uc[511] = 20'h50013;    // subi 19
		uc[512] = 20'h95000;    // sub J1
		uc[513] = 20'he0003;    // setlc
		uc[514] = 20'h40000;    // ldi 0
		uc[515] = 20'ha8240;    // outa rep
		uc[516] = 20'h40000;    // ldi 0
		uc[517] = 20'hcef80;    // call LL, wrlen
		uc[518] = 20'hd6400;    // ret LT
		uc[519] = 20'h680ff;    // rvhd: outi 0xFF    (the receive's second word on)
		uc[520] = 20'h680ff;    // outi 0xFF
		uc[521] = 20'h680ff;    // outi 0xFF
		uc[522] = 20'h68000;    // outi 0
		uc[523] = 20'h680ff;    // outi 0xFF
		uc[524] = 20'h680f9;    // outi 0xF9
		uc[525] = 20'h680ff;    // outi 0xFF
		uc[526] = 20'h40008;    // ldi 8
		uc[527] = 20'he0003;    // setlc
		uc[528] = 20'h40000;    // ldi 0
		uc[529] = 20'ha8240;    // outa rep
		uc[530] = 20'hd6c00;    // ret LL
		uc[531] = 20'h82400;    // prepkt: ld LEN
		uc[532] = 20'hc0a1b;    // jz pp1
		uc[533] = 20'hb2c00;    // mar CMDOFF
		uc[534] = 20'hc6a1b;    // jnupend pp1
		uc[535] = 20'h80100;    // ldm
		uc[536] = 20'h3c21b;    // beq 0xF0, pp1
		uc[537] = 20'he0017;    // fclr addr
		uc[538] = 20'he0027;    // fclr upend
		uc[539] = 20'h82000;    // pp1: ld NODE
		uc[540] = 20'hcef8d;    // call LL, sense
		uc[541] = 20'hd6400;    // ret LT
		uc[542] = 20'h82000;    // sendm: ld NODE
		uc[543] = 20'h00622;    // beq 1, sm1
		uc[544] = 20'h3fe39;    // beq 0xFF, sm0
		uc[545] = 20'hd6400;    // ret LT
		uc[546] = 20'h81c00;    // sm1: ld SUB
		uc[547] = 20'h05e39;    // beq 0x17, sm0
		uc[548] = 20'h80c00;    // ld RL0
		uc[549] = 20'hc0a39;    // jz sm0
		uc[550] = 20'h82400;    // ld LEN
		uc[551] = 20'h88c00;    // add RL0
		uc[552] = 20'hbc000;    // st MLEN
		uc[553] = 20'h81c00;    // ld SUB
		uc[554] = 20'h06632;    // beq 0x19, sm2
		uc[555] = 20'h82c00;    // ld CMDOFF
		uc[556] = 20'hbb800;    // st PK
		uc[557] = 20'h82400;    // ld LEN
		uc[558] = 20'hbc400;    // st LEFT
		uc[559] = 20'h404c1;    // ldi 0x4C1
		uc[560] = 20'hbbc00;    // st PK2
		uc[561] = 20'hc023f;    // j sm3
		uc[562] = 20'h404c1;    // sm2: ldi 0x4C1
		uc[563] = 20'hbb800;    // st PK
		uc[564] = 20'h80c00;    // ld RL0
		uc[565] = 20'hbc400;    // st LEFT
		uc[566] = 20'h82c00;    // ld CMDOFF
		uc[567] = 20'hbbc00;    // st PK2
		uc[568] = 20'hc023f;    // j sm3
		uc[569] = 20'h82400;    // sm0: ld LEN
		uc[570] = 20'hc0a40;    // jz sm4
		uc[571] = 20'hbc000;    // st MLEN
		uc[572] = 20'hbc400;    // st LEFT
		uc[573] = 20'h82c00;    // ld CMDOFF
		uc[574] = 20'hbb800;    // st PK
		uc[575] = 20'hcea41;    // sm3: call LS1, send1
		uc[576] = 20'hd6400;    // sm4: ret LT
		uc[577] = 20'h70c00;    // send1: mari IO_P1H    (the inputs as this packet sees them)
		uc[578] = 20'h80180;    // ldm+
		uc[579] = 20'he0004;    // swap
		uc[580] = 20'h88180;    // addm+
		uc[581] = 20'hbd800;    // st B0
		uc[582] = 20'h80180;    // ldm+
		uc[583] = 20'he0004;    // swap
		uc[584] = 20'h88180;    // addm+
		uc[585] = 20'hbdc00;    // st B1
		uc[586] = 20'h80180;    // ldm+
		uc[587] = 20'hbd000;    // st J1
		uc[588] = 20'h80180;    // ldm+
		uc[589] = 20'hbd400;    // st J2
		uc[590] = 20'h80100;    // ldm
		uc[591] = 20'hbe000;    // st TST
		uc[592] = 20'h70c08;    // mari IO_OP
		uc[593] = 20'h80100;    // ldm
		uc[594] = 20'hbc800;    // st OLEN
		uc[595] = 20'h82800;    // ld CH
		uc[596] = 20'he0002;    // setch
		uc[597] = 20'hcef7b;    // call LL, rdlen
		uc[598] = 20'h48006;    // addi 6
		uc[599] = 20'hc5a59;    // jncrazy sd1
		uc[600] = 20'h50001;    // subi 1
		uc[601] = 20'he0011;    // sd1: setop 1    (its body after the header (written at its end))
		uc[602] = 20'hb3800;    // mar PK    (the command)
		uc[603] = 20'hcef95;    // call LL, nxt
		uc[604] = 20'hbcc00;    // st JI
		uc[605] = 20'h3c26d;    // beq 0xF0, jf0
		uc[606] = 20'h3c671;    // beq 0xF1, jf1
		uc[607] = 20'h0427b;    // beq 0x10, j10
		uc[608] = 20'h0528e;    // beq 0x14, j14
		uc[609] = 20'h04682;    // beq 0x11, j11
		uc[610] = 20'h04a86;    // beq 0x12, j12
		uc[611] = 20'h04e8a;    // beq 0x13, j13
		uc[612] = 20'h05678;    // beq 0x15, j15
		uc[613] = 20'h1c2a2;    // beq 0x70, j70
		uc[614] = 20'h1d2b4;    // beq 0x74, jsw
		uc[615] = 20'h60020;    // cmpi 0x20
		uc[616] = 20'hc526b;    // jnc jbad
		uc[617] = 20'h60039;    // cmpi 0x39
		uc[618] = 20'hc52b4;    // jnc jsw
		uc[619] = 20'h68002;    // jbad: outi 2
		uc[620] = 20'hc0355;    // j jend
		uc[621] = 20'he00a7;    // jf0: fset upend    (F0, reset: no answer)
		uc[622] = 20'h84800;    // jnone: ld OLEN
		uc[623] = 20'he0001;    // setop 0
		uc[624] = 20'hd6800;    // ret LS1
		uc[625] = 20'h84000;    // jf1: ld MLEN    (F1, set address: ours or no answer)
		uc[626] = 20'h60002;    // cmpi 2
		uc[627] = 20'hc526e;    // jnc jnone
		uc[628] = 20'hcef95;    // call LL, nxt
		uc[629] = 20'h00677;    // beq 1, jf1a
		uc[630] = 20'hc026e;    // j jnone
		uc[631] = 20'he0097;    // jf1a: fset addr
		uc[632] = 20'h68001;    // j15: outi 1
		uc[633] = 20'h68001;    // outi 1
		uc[634] = 20'hc0355;    // j jend
		uc[635] = 20'h68001;    // j10: outi 1
		uc[636] = 20'h68001;    // outi 1
		uc[637] = 20'h707c0;    // mari RAM_BOARD
		uc[638] = 20'h4002b;    // ldi 43
		uc[639] = 20'he0003;    // setlc
		uc[640] = 20'ha81c0;    // outm+ rep
		uc[641] = 20'hc0355;    // j jend
		uc[642] = 20'h68001;    // j11: outi 1
		uc[643] = 20'h68001;    // outi 1
		uc[644] = 20'h68011;    // outi 0x11
		uc[645] = 20'hc0355;    // j jend
		uc[646] = 20'h68001;    // j12: outi 1
		uc[647] = 20'h68001;    // outi 1
		uc[648] = 20'h68020;    // outi 0x20
		uc[649] = 20'hc0355;    // j jend
		uc[650] = 20'h68001;    // j13: outi 1
		uc[651] = 20'h68001;    // outi 1
		uc[652] = 20'h68010;    // outi 0x10
		uc[653] = 20'hc0355;    // j jend
		uc[654] = 20'h68001;    // j14: outi 0x01
		uc[655] = 20'h68001;    // outi 0x01
		uc[656] = 20'h68001;    // outi 0x01
		uc[657] = 20'h68002;    // outi 0x02
		uc[658] = 20'h6800d;    // outi 0x0D
		uc[659] = 20'h68000;    // outi 0x00
		uc[660] = 20'h68002;    // outi 0x02
		uc[661] = 20'h68002;    // outi 0x02
		uc[662] = 20'h68000;    // outi 0x00
		uc[663] = 20'h68000;    // outi 0x00
		uc[664] = 20'h68003;    // outi 0x03
		uc[665] = 20'h68008;    // outi 0x08
		uc[666] = 20'h68010;    // outi 0x10
		uc[667] = 20'h68000;    // outi 0x00
		uc[668] = 20'h68012;    // outi 0x12
		uc[669] = 20'h68006;    // outi 0x06
		uc[670] = 20'h68000;    // outi 0x00
		uc[671] = 20'h68000;    // outi 0x00
		uc[672] = 20'h68000;    // outi 0x00
		uc[673] = 20'hc0355;    // j jend
		uc[674] = 20'h68001;    // j70: outi 1
		uc[675] = 20'h68001;    // outi 1
		uc[676] = 20'h84000;    // ld MLEN
		uc[677] = 20'h60003;    // cmpi 3
		uc[678] = 20'hc52aa;    // jnc j70b
		uc[679] = 20'hcef95;    // call LL, nxt
		uc[680] = 20'hcef95;    // call LL, nxt
		uc[681] = 20'h00eae;    // beq 3, j70a
		uc[682] = 20'h68002;    // j70b: outi 2
		uc[683] = 20'h68003;    // outi 3
		uc[684] = 20'h68001;    // outi 1
		uc[685] = 20'hc0355;    // j jend
		uc[686] = 20'h68010;    // j70a: outi 0x10
		uc[687] = 20'h40010;    // ldi 16
		uc[688] = 20'he0003;    // setlc
		uc[689] = 20'h4007f;    // ldi 0x7F
		uc[690] = 20'ha8240;    // outa rep
		uc[691] = 20'hc0355;    // j jend
		uc[692] = 20'h85000;    // jsw: ld J1
		uc[693] = 20'h90800;    // sub H
		uc[694] = 20'h580ff;    // andi 0xFF
		uc[695] = 20'h88000;    // add C0
		uc[696] = 20'hb8000;    // st C0
		uc[697] = 20'h80800;    // ld H
		uc[698] = 20'he0004;    // swap
		uc[699] = 20'hbf000;    // st TA
		uc[700] = 20'h85400;    // ld J2
		uc[701] = 20'h97000;    // sub TA
		uc[702] = 20'h580ff;    // andi 0xFF
		uc[703] = 20'h88400;    // add C1
		uc[704] = 20'hb8400;    // st C1
		uc[705] = 20'h85400;    // ld J2
		uc[706] = 20'he0004;    // swap
		uc[707] = 20'h8d000;    // add J1
		uc[708] = 20'hb8800;    // st H
		uc[709] = 20'h68001;    // outi 1    (the first command is the one read)
		uc[710] = 20'h84c00;    // ld JI
		uc[711] = 20'hbd000;    // st J1
		uc[712] = 20'h40000;    // ldi 0
		uc[713] = 20'hbcc00;    // st JI
		uc[714] = 20'h85000;    // ld J1
		uc[715] = 20'hc02d0;    // j jl1
		uc[716] = 20'h84c00;    // jl: ld JI    (the packet's end)
		uc[717] = 20'ha4000;    // cmp MLEN
		uc[718] = 20'hc1355;    // jc jend
		uc[719] = 20'hcef95;    // call LL, nxt
		uc[720] = 20'h082d8;    // jl1: beq 0x20, c20
		uc[721] = 20'h08703;    // beq 0x21, c21
		uc[722] = 20'h08b21;    // beq 0x22, c22
		uc[723] = 20'h0c33d;    // beq 0x30, c30
		uc[724] = 20'h0cb2e;    // beq 0x32, c32
		uc[725] = 20'h0cf2e;    // beq 0x33, c32
		uc[726] = 20'h68002;    // outi 2    (a command error: the rest ignored)
		uc[727] = 20'hc0355;    // j jend
		uc[728] = 20'hcef95;    // c20: call LL, nxt    (20: switches: the system byte (test),)
		uc[729] = 20'hbd000;    // st J1
		uc[730] = 20'hcef95;    // call LL, nxt
		uc[731] = 20'hbd400;    // st J2
		uc[732] = 20'h84c00;    // ld JI
		uc[733] = 20'h48003;    // addi 3
		uc[734] = 20'hbcc00;    // st JI
		uc[735] = 20'h68001;    // outi 1    (then each player's one or two bytes)
		uc[736] = 20'hae000;    // out TST
		uc[737] = 20'h85000;    // ld J1
		uc[738] = 20'hc0acc;    // jz jl
		uc[739] = 20'h85800;    // ld B0
		uc[740] = 20'he0004;    // swap
		uc[741] = 20'ha8200;    // outa
		uc[742] = 20'h85400;    // ld J2
		uc[743] = 20'h00ae9;    // beq 2, c20a
		uc[744] = 20'hc02ea;    // j c20b
		uc[745] = 20'had800;    // c20a: out B0
		uc[746] = 20'h85000;    // c20b: ld J1
		uc[747] = 20'h50001;    // subi 1
		uc[748] = 20'hc0acc;    // jz jl
		uc[749] = 20'hbd000;    // st J1
		uc[750] = 20'h85c00;    // ld B1
		uc[751] = 20'he0004;    // swap
		uc[752] = 20'ha8200;    // outa
		uc[753] = 20'h85400;    // ld J2
		uc[754] = 20'h00af4;    // beq 2, c20c
		uc[755] = 20'hc02f5;    // j c20d
		uc[756] = 20'hadc00;    // c20c: out B1
		uc[757] = 20'h85000;    // c20d: ld J1
		uc[758] = 20'h50001;    // subi 1
		uc[759] = 20'hc0acc;    // jz jl
		uc[760] = 20'hbf000;    // st TA
		uc[761] = 20'h85400;    // ld J2
		uc[762] = 20'h00afd;    // beq 2, c20e
		uc[763] = 20'h87000;    // ld TA
		uc[764] = 20'hc02ff;    // j c20f
		uc[765] = 20'h87000;    // c20e: ld TA
		uc[766] = 20'h88200;    // adda
		uc[767] = 20'he0003;    // c20f: setlc
		uc[768] = 20'h40000;    // ldi 0
		uc[769] = 20'ha8240;    // outa rep
		uc[770] = 20'hc02cc;    // j jl
		uc[771] = 20'hcef95;    // c21: call LL, nxt    (21: the coin counts (14 bits))
		uc[772] = 20'hbd000;    // st J1
		uc[773] = 20'h84c00;    // ld JI
		uc[774] = 20'h48002;    // addi 2
		uc[775] = 20'hbcc00;    // st JI
		uc[776] = 20'h68001;    // outi 1
		uc[777] = 20'h85000;    // ld J1
		uc[778] = 20'hc0acc;    // jz jl
		uc[779] = 20'h80000;    // ld C0
		uc[780] = 20'he0004;    // swap
		uc[781] = 20'h5803f;    // andi 0x3F
		uc[782] = 20'ha8200;    // outa
		uc[783] = 20'ha8000;    // out C0
		uc[784] = 20'h85000;    // ld J1
		uc[785] = 20'h50001;    // subi 1
		uc[786] = 20'hc0acc;    // jz jl
		uc[787] = 20'hbd000;    // st J1
		uc[788] = 20'h80400;    // ld C1
		uc[789] = 20'he0004;    // swap
		uc[790] = 20'h5803f;    // andi 0x3F
		uc[791] = 20'ha8200;    // outa
		uc[792] = 20'ha8400;    // out C1
		uc[793] = 20'h85000;    // ld J1
		uc[794] = 20'h50001;    // subi 1
		uc[795] = 20'hc0acc;    // jz jl
		uc[796] = 20'h88200;    // adda
		uc[797] = 20'he0003;    // setlc
		uc[798] = 20'h40000;    // ldi 0
		uc[799] = 20'ha8240;    // outa rep
		uc[800] = 20'hc02cc;    // j jl
		uc[801] = 20'hcef95;    // c22: call LL, nxt    (22: analogue, centred)
		uc[802] = 20'hbd000;    // st J1
		uc[803] = 20'h84c00;    // ld JI
		uc[804] = 20'h48002;    // addi 2
		uc[805] = 20'hbcc00;    // st JI
		uc[806] = 20'h68001;    // outi 1
		uc[807] = 20'h85000;    // ld J1
		uc[808] = 20'hc0acc;    // jz jl
		uc[809] = 20'he0003;    // setlc
		uc[810] = 20'h68080;    // c22a: outi 0x80
		uc[811] = 20'h68000;    // outi 0
		uc[812] = 20'hd832a;    // loop c22a
		uc[813] = 20'hc02cc;    // j jl
		uc[814] = 20'hcef95;    // c32: call LL, nxt    (32, 33: outputs, passed over)
		uc[815] = 20'hbd000;    // st J1
		uc[816] = 20'h84c00;    // ld JI
		uc[817] = 20'h48002;    // addi 2
		uc[818] = 20'h8d000;    // add J1
		uc[819] = 20'hbcc00;    // st JI
		uc[820] = 20'h68001;    // outi 1
		uc[821] = 20'h85000;    // ld J1
		uc[822] = 20'hc0acc;    // jz jl
		uc[823] = 20'hbd400;    // c32a: st J2
		uc[824] = 20'hcef95;    // call LL, nxt
		uc[825] = 20'h85400;    // ld J2
		uc[826] = 20'h50001;    // subi 1
		uc[827] = 20'hc4b37;    // jnz c32a
		uc[828] = 20'hc02cc;    // j jl
		uc[829] = 20'hcef95;    // c30: call LL, nxt    (30: coins taken from a slot)
		uc[830] = 20'hbd000;    // st J1
		uc[831] = 20'hcef95;    // call LL, nxt
		uc[832] = 20'he0004;    // swap
		uc[833] = 20'hbd400;    // st J2
		uc[834] = 20'hcef95;    // call LL, nxt
		uc[835] = 20'h8d400;    // add J2
		uc[836] = 20'hbd400;    // st J2
		uc[837] = 20'h84c00;    // ld JI
		uc[838] = 20'h48004;    // addi 4
		uc[839] = 20'hbcc00;    // st JI
		uc[840] = 20'h68001;    // outi 1
		uc[841] = 20'h85000;    // ld J1
		uc[842] = 20'h0074d;    // beq 1, c30a
		uc[843] = 20'h00b51;    // beq 2, c30b
		uc[844] = 20'hc02cc;    // j jl
		uc[845] = 20'h80000;    // c30a: ld C0
		uc[846] = 20'h95400;    // sub J2
		uc[847] = 20'hb8000;    // st C0
		uc[848] = 20'hc02cc;    // j jl
		uc[849] = 20'h80400;    // c30b: ld C1
		uc[850] = 20'h95400;    // sub J2
		uc[851] = 20'hb8400;    // st C1
		uc[852] = 20'hc02cc;    // j jl
		uc[853] = 20'hcef7b;    // jend: call LL, rdlen
		uc[854] = 20'h48006;    // addi 6
		uc[855] = 20'hc5b59;    // jncrazy je1
		uc[856] = 20'h50001;    // subi 1
		uc[857] = 20'hbd000;    // je1: st J1    (n - 2: the body's bytes + 1)
		uc[858] = 20'h70c08;    // mari IO_OP
		uc[859] = 20'h80100;    // ldm
		uc[860] = 20'h95000;    // sub J1
		uc[861] = 20'h48001;    // addi 1
		uc[862] = 20'hbd400;    // st J2
		uc[863] = 20'h70c09;    // mari IO_JS    (the checksum)
		uc[864] = 20'h80100;    // ldm
		uc[865] = 20'h8d400;    // add J2
		uc[866] = 20'ha8200;    // outa
		uc[867] = 20'h70c08;    // mari IO_OP
		uc[868] = 20'h80100;    // ldm
		uc[869] = 20'hbcc00;    // st JI
		uc[870] = 20'h600c1;    // cmpi 193
		uc[871] = 20'hc126e;    // jc jnone
		uc[872] = 20'hcef7b;    // call LL, rdlen
		uc[873] = 20'he0011;    // setop 1
		uc[874] = 20'hc1b6c;    // jcrazy je2
		uc[875] = 20'haa000;    // out NODE
		uc[876] = 20'h68000;    // je2: outi 0
		uc[877] = 20'h85400;    // ld J2
		uc[878] = 20'h48003;    // addi 3
		uc[879] = 20'ha8200;    // outa
		uc[880] = 20'h680e0;    // outi 0xE0
		uc[881] = 20'h68000;    // outi 0
		uc[882] = 20'had400;    // out J2
		uc[883] = 20'h84c00;    // ld JI
		uc[884] = 20'hcef80;    // call LL, wrlen
		uc[885] = 20'hc026e;    // j jnone
		uc[886] = 20'h68087;    // r87: outi 0x87    (an 87 answer's header, A words)
		uc[887] = 20'h68000;    // outi 0
		uc[888] = 20'h68020;    // outi 0x20
		uc[889] = 20'ha8200;    // outa
		uc[890] = 20'hd6c00;    // ret LL
		uc[891] = 20'h82800;    // rdlen: ld CH    (A: the channel's collected bytes)
		uc[892] = 20'h486c0;    // addi 0x6C0
		uc[893] = 20'hb0200;    // mara
		uc[894] = 20'h80100;    // ldm
		uc[895] = 20'hd6c00;    // ret LL
		uc[896] = 20'hbf000;    // wrlen: st TA    (the channel's collected bytes = A (the answer kept))
		uc[897] = 20'h70c08;    // mari IO_OP
		uc[898] = 20'h80100;    // ldm
		uc[899] = 20'hbf400;    // st TB
		uc[900] = 20'h40002;    // ldi 2
		uc[901] = 20'he0002;    // setch
		uc[902] = 20'h82800;    // ld CH
		uc[903] = 20'h480c0;    // addi 0xC0
		uc[904] = 20'he0021;    // setop 2
		uc[905] = 20'haf000;    // out TA
		uc[906] = 20'h87400;    // ld TB
		uc[907] = 20'he0001;    // setop 0
		uc[908] = 20'hd6c00;    // ret LL
		uc[909] = 20'h00791;    // sense: beq 1, sn1    (A: node A's sense line: 8E while the board (node 1 or)
		uc[910] = 20'h3ff91;    // beq 0xFF, sn1
		uc[911] = 20'h4008f;    // ldi 0x8F
		uc[912] = 20'hd6c00;    // ret LL
		uc[913] = 20'h4008c;    // sn1: ldi 0x8C    (FF, all) has its address, 8C while not; others 8F)
		uc[914] = 20'hc6394;    // jnaddr sn2
		uc[915] = 20'h4008e;    // ldi 0x8E
		uc[916] = 20'hd6c00;    // sn2: ret LL
		uc[917] = 20'h84400;    // nxt: ld LEFT    (A: the packet's next byte)
		uc[918] = 20'hc0b9b;    // jz nx2
		uc[919] = 20'h50001;    // subi 1
		uc[920] = 20'hbc400;    // st LEFT
		uc[921] = 20'h80180;    // nx1: ldm+
		uc[922] = 20'hd6c00;    // ret LL
		uc[923] = 20'hb3c00;    // nx2: mar PK2
		uc[924] = 20'h47fff;    // ldi 0x7FFF
		uc[925] = 20'hbc400;    // st LEFT
		uc[926] = 20'hc0399;    // j nx1
	end
	(* ramstyle = "M10K, no_rw_check" *) logic [7:0] dm [0:1023];
	initial begin
		for (int r = 0; r < 1024; r++) dm[r] = 8'h00;
		dm[448] = 8'h33; dm[449] = 8'h31; dm[450] = 8'h35; dm[451] = 8'h2d; dm[452] = 8'h36; dm[453] = 8'h31; dm[454] = 8'h34; dm[455] = 8'h39;
		dm[456] = 8'h20; dm[457] = 8'h20; dm[458] = 8'h20; dm[459] = 8'h20; dm[460] = 8'h43; dm[461] = 8'h4f; dm[462] = 8'h50; dm[463] = 8'h59;
		dm[464] = 8'h52; dm[465] = 8'h49; dm[466] = 8'h47; dm[467] = 8'h48; dm[468] = 8'h54; dm[469] = 8'h20; dm[470] = 8'h53; dm[471] = 8'h45;
		dm[472] = 8'h47; dm[473] = 8'h41; dm[474] = 8'h20; dm[475] = 8'h45; dm[476] = 8'h4e; dm[477] = 8'h54; dm[478] = 8'h45; dm[479] = 8'h52;
		dm[480] = 8'h50; dm[481] = 8'h52; dm[482] = 8'h49; dm[483] = 8'h53; dm[484] = 8'h45; dm[485] = 8'h53; dm[486] = 8'h20; dm[487] = 8'h43;
		dm[488] = 8'h4f; dm[489] = 8'h2c; dm[490] = 8'h4c; dm[491] = 8'h54; dm[492] = 8'h44; dm[493] = 8'h2e; dm[494] = 8'h20; dm[495] = 8'h20;
		dm[960] = 8'h53; dm[961] = 8'h45; dm[962] = 8'h47; dm[963] = 8'h41; dm[964] = 8'h20; dm[965] = 8'h45; dm[966] = 8'h4e; dm[967] = 8'h54;
		dm[968] = 8'h45; dm[969] = 8'h52; dm[970] = 8'h50; dm[971] = 8'h52; dm[972] = 8'h49; dm[973] = 8'h53; dm[974] = 8'h45; dm[975] = 8'h53;
		dm[976] = 8'h2c; dm[977] = 8'h4c; dm[978] = 8'h54; dm[979] = 8'h44; dm[980] = 8'h2e; dm[981] = 8'h3b; dm[982] = 8'h49; dm[983] = 8'h2f;
		dm[984] = 8'h4f; dm[985] = 8'h20; dm[986] = 8'h42; dm[987] = 8'h44; dm[988] = 8'h20; dm[989] = 8'h4a; dm[990] = 8'h56; dm[991] = 8'h53;
		dm[992] = 8'h3b; dm[993] = 8'h38; dm[994] = 8'h33; dm[995] = 8'h37; dm[996] = 8'h2d; dm[997] = 8'h31; dm[998] = 8'h33; dm[999] = 8'h35;
		dm[1000] = 8'h35; dm[1001] = 8'h31; dm[1002] = 8'h00;
	end

	// ---------------------------------------------------------------- the engine
	logic [19:0] ir;                    // the instruction at pc (read at pc_n)
	logic [9:0]  pc, pc_n;
	logic [15:0] A;
	logic        cf;                    // C (SUB, CMP: A >= B)
	logic [8:0]  lc;
	logic [11:0] ma, ma_n;              // (the memories read at ma_n: their byte at ma a clock later)
	logic [9:0]  op;                    // where the next byte goes
	logic [1:0]  tm;                    // T: 0 the answer, 1 channel CHR's answers, 2 the RAM's row CHR, 3 the EEPROM
	logic [1:0]  chr;
	logic [7:0]  js;
	logic        pend;                  // a frame started before the engine waited for it
	// the sense line as the real MIE reports it (8E while the board has its address, 8C while not; a reset takes
	// effect at the next packet that is not itself one: mie.c's addressed, unaddr_pend); the program uploaded is Power
	// Stone's (Flycast's crazy_mode); the channels repeating node 1's stored request
	logic        addressed, unaddr_pend, crazy;
	logic [3:0]  rep_on;

	// (ra kept: Quartus would take ir's bits as the MLAB's read address register, and the program would leave its
	// block RAM for logic)
	(* ramstyle = "MLAB, no_rw_check" *) logic [15:0] rf [0:31];
	(* keep *) wire [4:0] ra = ir[14:10];
	wire  [15:0] rq = rf[ra];

	wire  [2:0]  fn = ir[17:15];
	wire         i_beq = ir[19:18] == 2'd0;
	wire         i_alu = ir[19] ^ ir[18];
	wire         i_src = ir[19:18] == 2'd2;
	wire         i_ctl = ir[19:18] == 2'd3;
	wire         c_misc = i_ctl && fn == 3'd4;
	wire  [3:0]  mop = ir[3:0];

	// the byte at MA: the frame's, the RAM's, the EEPROM's, an input (a player's high byte as mie.c sees it: up and down,
	// left and right together, neither)
	function automatic [7:0] swh(input [7:0] h);
		swh = h;
		if (&h[5:4]) swh[5:4] = 2'b00;
		if (&h[3:2]) swh[3:2] = 2'b00;
	endfunction
	logic [7:0]  dq;
	logic [9:0]  mq;
	always_comb
		case (ma[11:10])
			2'd0: mq = {2'd0, fin_q[8 * ma[1:0] +: 8]};
			2'd1: mq = {2'd0, dq};
			2'd2: mq = {2'd0, ee_q};
			default:
				case (ma[3:0])
					4'd0: mq = {2'd0, swh(p1[15:8])};
					4'd1: mq = {2'd0, p1[7:0]};
					4'd2: mq = {2'd0, swh(p2[15:8])};
					4'd3: mq = {2'd0, p2[7:0]};
					4'd4: mq = {2'd0, coin1};
					4'd5: mq = {2'd0, coin2};
					4'd6: mq = {2'd0, test, 7'd0};
					4'd7: mq = {2'd0, words};
					4'd8: mq = op;
					4'd9: mq = {2'd0, js};
					default: mq = 10'd0;
				endcase
		endcase

	logic [15:0] B;
	always_comb
		if (!i_src) B = {1'b0, ir[14:0]};
		else case (ir[9:8])
			2'd0: B = rq;
			2'd1: B = {6'd0, mq};
			default: B = A;
		endcase
	wire         sb = fn == 3'd2 || fn == 3'd4;            // SUB, CMP
	wire  [16:0] sum = {1'b0, A} + {1'b0, sb ? ~B : B} + {16'd0, sb};

	// the next instruction
	logic        cond;
	always_comb
		case (ir[13:11])
			3'd0: cond = 1'b1;
			3'd1: cond = A == 16'd0;
			3'd2: cond = cf;
			3'd3: cond = crazy;
			3'd4: cond = addressed;
			3'd5: cond = unaddr_pend;
			default: cond = rep_on[chr];
		endcase
	wire         lc1 = lc == 9'd1;
	wire         take = i_beq ? A[7:0] == ir[17:10] : i_ctl && (fn == 3'd0 ? cond ^ ir[14] : fn == 3'd1 || (fn == 3'd3 && !lc1));
	wire         go = start || pend;
	wire         hold = (i_src && ir[6] && !lc1) || (c_misc && mop == 4'd5 && !go);
	always_comb
		if (rst) pc_n = 10'd0;
		else if (hold) pc_n = pc;
		else if (take) pc_n = ir[9:0];
		else if (i_ctl && fn == 3'd2) pc_n = rq[9:0];
		else pc_n = pc + 10'd1;
	always_ff @(posedge clk) ir <= uc[pc_n];

	always_comb
		if (i_alu && fn == 3'd6) ma_n = B[11:0];
		else if (i_src && ir[7]) ma_n = ma + 12'd1;
		else ma_n = ma;
	assign fin_ra = ma_n[9:2];

	// a byte out
	wire         emit = i_alu && fn == 3'd5 && !rst;
	wire  [7:0]  ev = B[7:0];
	wire         dm_we = emit && (tm == 2'd2 || (tm == 2'd1 && op < 10'd192));
	assign fo_we = emit && tm == 2'd0 && !op[9];
	assign fo_a  = op[8:0];
	assign fo_d  = ev;
	assign ee_we = emit && tm == 2'd3;
	assign ee_a  = ee_we ? op[6:0] : ma_n[6:0];
	assign ee_d  = ev;
	always_ff @(posedge clk)
	begin
		if (dm_we) dm[{chr, op[7:0]}] <= ev;
		dq <= dm[ma_n[9:0]];
		if (!rst && ((i_src && fn == 3'd7) || (i_ctl && fn == 3'd1))) rf[ra] <= i_ctl ? {6'd0, pc + 10'd1} : A;
	end

	always_ff @(posedge clk)
	begin
		done <= 1'b0;
		pc <= pc_n;
		ma <= ma_n;
		if (rst)
		begin
			pend <= 1'b0; tm <= 2'd0;
			addressed <= 1'b0; unaddr_pend <= 1'b0; crazy <= 1'b0; rep_on <= 4'd0;
		end
		else
		begin
			if (start) pend <= 1'b1;
			if (i_alu && !fn[2]) A <= (fn[1:0] == 2'd0) ? B : (fn[1:0] == 2'd3) ? A & B : sum[15:0];
			if (i_alu && (fn == 3'd1 || sb)) cf <= sum[16];
			if (emit) begin if (!op[9]) op <= op + 10'd1; js <= js + ev; end
			if ((i_src && ir[6]) || (i_ctl && fn == 3'd3)) lc <= lc - 9'd1;
			if (c_misc)
				case (mop)
					4'd1: begin op <= A[9:0]; js <= 8'd0; tm <= ir[5:4]; end
					4'd2: chr <= A[1:0];
					4'd3: lc <= A[8:0];
					4'd4: A <= {A[7:0], A[15:8]};
					4'd5: if (go) pend <= 1'b0;
					4'd6: begin done <= 1'b1; ans <= {1'b0, op[9:2]}; end
					4'd7:
						case (ir[6:4])
							3'd0: crazy <= ir[7];
							3'd1: addressed <= ir[7];
							3'd2: unaddr_pend <= ir[7];
							3'd3: rep_on[chr] <= ir[7];
							default: rep_on <= {4{ir[7]}};
						endcase
					default: ;
				endcase
		end
	end

`ifdef VERILATOR
	// tb_mie.cpp's view: it compares each channel's collected bytes, rep_on, addressed, unaddr_pend and crazy with
	// mie.c's after every frame; its MIE_TRACE line names the rest
	logic [7:0]  rlen_m [0:31];
	always_comb for (int c = 0; c < 32; c++) rlen_m[c] = dm[10'h2C0 + c];
	wire  [9:0]  st = pc;
	wire         rv_rep = 1'b0;
	wire  [7:0]  rep_len0 = rf[R_RL0][7:0];
	wire  [4:0]  ch = rf[R_CH][4:0];
	wire  [4:0]  rv_ch = rf[R_CH][4:0];
	wire  [7:0]  rv_len = rf[R_J1][7:0];
	wire  [7:0]  s_node = rf[R_NODE][7:0];
`endif
endmodule
`default_nettype wire
