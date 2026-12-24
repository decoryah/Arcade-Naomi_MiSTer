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
	// 933 instructions of 1,024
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
		uc[39] = 20'h21888;    // beq 0x86, m86
		uc[40] = 20'h20047;    // beq 0x80, m80
		uc[41] = 20'h20878;    // beq 0x82, m82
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
		uc[99] = 20'he0007;    // m80e: fclr crazy    (which program it was:)
		uc[100] = 20'h81400;    // ld FWH
		uc[101] = 20'h580ff;    // andi 0xFF
		uc[102] = 20'hc0869;    // jz m80g
		uc[103] = 20'h3fc6c;    // beq 0xFF, m80h
		uc[104] = 20'hc0070;    // j m80f
		uc[105] = 20'h81000;    // m80g: ld FWL    (Power Stone's (sum - 06F641 = 0))
		uc[106] = 20'hc086f;    // jz m80c
		uc[107] = 20'hc0070;    // j m80f
		uc[108] = 20'h81000;    // m80h: ld FWL    (House of the Dead 2's (06F5BB: sum - 06F641 = FFFF7A))
		uc[109] = 20'h48086;    // addi 0x86
		uc[110] = 20'hc4870;    // jnz m80f
		uc[111] = 20'he0087;    // m80c: fset crazy
		uc[112] = 20'h409bf;    // m80f: ldi 0x09BF
		uc[113] = 20'hb9000;    // st FWL
		uc[114] = 20'h400f9;    // ldi 0xF9
		uc[115] = 20'hb9400;    // st FWH
		uc[116] = 20'h40000;    // ldi 0    (the stored requests forgotten)
		uc[117] = 20'hb8c00;    // st RL0
		uc[118] = 20'he0047;    // fclr repall
		uc[119] = 20'hc005e;    // j m80b
		uc[120] = 20'h68083;    // m82: outi 0x83    (82, the ID: two answers)
		uc[121] = 20'h68000;    // outi 0
		uc[122] = 20'h68020;    // outi 0x20
		uc[123] = 20'h68007;    // outi 7
		uc[124] = 20'h705c0;    // mari RAM_ID
		uc[125] = 20'h4001c;    // ldi 28
		uc[126] = 20'he0003;    // setlc
		uc[127] = 20'ha81c0;    // outm+ rep
		uc[128] = 20'h68083;    // outi 0x83
		uc[129] = 20'h68000;    // outi 0
		uc[130] = 20'h68020;    // outi 0x20
		uc[131] = 20'h68005;    // outi 5
		uc[132] = 20'h40014;    // ldi 20
		uc[133] = 20'he0003;    // setlc
		uc[134] = 20'ha81c0;    // outm+ rep
		uc[135] = 20'hc0019;    // j fin
		uc[136] = 20'h81800;    // m86: ld NEND    (no data: the MIE's 64 words)
		uc[137] = 20'h50004;    // subi 4
		uc[138] = 20'hc08c7;    // jz dump
		uc[139] = 20'h70004;    // mari 4    (the subcommand (the other program: 13 and 17 swapped))
		uc[140] = 20'h80100;    // ldm
		uc[141] = 20'hc5894;    // jncrazy m86b
		uc[142] = 20'h04c91;    // beq 0x13, m86a
		uc[143] = 20'h05c93;    // beq 0x17, m86c
		uc[144] = 20'hc0094;    // j m86b
		uc[145] = 20'h40017;    // m86a: ldi 0x17
		uc[146] = 20'hc0094;    // j m86b
		uc[147] = 20'h40013;    // m86c: ldi 0x13
		uc[148] = 20'hb9c00;    // m86b: st SUB
		uc[149] = 20'h40000;    // ldi 0
		uc[150] = 20'hba000;    // st NODE
		uc[151] = 20'hba400;    // st LEN
		uc[152] = 20'hba800;    // st CH
		uc[153] = 20'h40007;    // ldi 7
		uc[154] = 20'hbac00;    // st CMDOFF
		uc[155] = 20'h81800;    // ld NEND    (3 bytes or more: node, length, the packet's place)
		uc[156] = 20'h60007;    // cmpi 7
		uc[157] = 20'hc50b3;    // jnc m86e
		uc[158] = 20'h81c00;    // ld SUB    ((8 or more, not 13: the long form, a channel))
		uc[159] = 20'h04cae;    // beq 0x13, m86d
		uc[160] = 20'h81800;    // ld NEND
		uc[161] = 20'h6000c;    // cmpi 12
		uc[162] = 20'hc50ae;    // jnc m86d
		uc[163] = 20'h70009;    // mari 9
		uc[164] = 20'h80180;    // ldm+
		uc[165] = 20'h5801f;    // andi 0x1F
		uc[166] = 20'hba800;    // st CH
		uc[167] = 20'h80180;    // ldm+
		uc[168] = 20'hba000;    // st NODE
		uc[169] = 20'h80100;    // ldm
		uc[170] = 20'hba400;    // st LEN
		uc[171] = 20'h4000c;    // ldi 12
		uc[172] = 20'hbac00;    // st CMDOFF
		uc[173] = 20'hc00b3;    // j m86e
		uc[174] = 20'h70005;    // m86d: mari 5
		uc[175] = 20'h80180;    // ldm+
		uc[176] = 20'hba000;    // st NODE
		uc[177] = 20'h80100;    // ldm
		uc[178] = 20'hba400;    // st LEN
		uc[179] = 20'h81c00;    // m86e: ld SUB
		uc[180] = 20'h05d11;    // beq 0x17, s17
		uc[181] = 20'h0550b;    // beq 0x15, s15
		uc[182] = 20'h06511;    // beq 0x19, s17
		uc[183] = 20'h08511;    // beq 0x21, s17
		uc[184] = 20'h04ce9;    // beq 0x13, s13
		uc[185] = 20'h09d29;    // beq 0x27, s27
		uc[186] = 20'h0d558;    // beq 0x35, s35
		uc[187] = 20'h0cd5d;    // beq 0x33, s33
		uc[188] = 20'h02d68;    // beq 0x0B, s0b
		uc[189] = 20'h00d83;    // beq 0x03, s03
		uc[190] = 20'h0c591;    // beq 0x31, s31
		uc[191] = 20'h005a0;    // beq 0x01, s01
		uc[192] = 20'h135ab;    // beq 0x4D, s4d
		uc[193] = 20'h10419;    // beq 0x41, fin    (the RS422 port: nothing there)
		uc[194] = 20'h11c19;    // beq 0x47, fin
		uc[195] = 20'h12419;    // beq 0x49, fin
		uc[196] = 20'h12c19;    // beq 0x4B, fin
		uc[197] = 20'h13c19;    // beq 0x4F, fin
		uc[198] = 20'hc002e;    // j fd
		uc[199] = 20'h40040;    // dump: ldi 0x40
		uc[200] = 20'hcef7c;    // call LL, r87
		uc[201] = 20'h68086;    // outi 0x86
		uc[202] = 20'h680c3;    // outi 0xC3
		uc[203] = 20'h68000;    // outi 0x00
		uc[204] = 20'h68001;    // outi 0x01
		uc[205] = 20'h40035;    // ldi 53
		uc[206] = 20'he0003;    // setlc
		uc[207] = 20'h400ff;    // ldi 0xFF
		uc[208] = 20'ha8240;    // outa rep
		uc[209] = 20'h680f3;    // outi 0xF3
		uc[210] = 20'h680ed;    // outi 0xED
		uc[211] = 20'h6804d;    // outi 0x4D
		uc[212] = 20'h4002b;    // ldi 43
		uc[213] = 20'he0003;    // setlc
		uc[214] = 20'h400ff;    // ldi 0xFF
		uc[215] = 20'ha8240;    // outa rep
		uc[216] = 20'h680c3;    // outi 0xC3
		uc[217] = 20'h68000;    // outi 0x00
		uc[218] = 20'h68080;    // outi 0x80
		uc[219] = 20'h680f3;    // outi 0xF3
		uc[220] = 20'h680ed;    // outi 0xED
		uc[221] = 20'h6804d;    // outi 0x4D
		uc[222] = 20'h40086;    // ldi 134
		uc[223] = 20'he0003;    // setlc
		uc[224] = 20'h400ff;    // ldi 0xFF
		uc[225] = 20'ha8240;    // outa rep
		uc[226] = 20'h40006;    // ldi 6
		uc[227] = 20'he0003;    // setlc
		uc[228] = 20'h68069;    // _b226: outi 0x69
		uc[229] = 20'h68000;    // outi 0x00
		uc[230] = 20'hd80e4;    // loop _b226
		uc[231] = 20'h68000;    // outi 0x00
		uc[232] = 20'hc0019;    // j fin
		uc[233] = 20'h82400;    // s13: ld LEN
		uc[234] = 20'hc08fb;    // jz s13a
		uc[235] = 20'h60040;    // cmpi 64
		uc[236] = 20'hc10fb;    // jc s13a
		uc[237] = 20'h82000;    // ld NODE
		uc[238] = 20'h004f0;    // beq 1, s13k
		uc[239] = 20'hc00fb;    // j s13a
		uc[240] = 20'h82400;    // s13k: ld LEN
		uc[241] = 20'hb8c00;    // st RL0
		uc[242] = 20'he0003;    // setlc
		uc[243] = 20'h40000;    // ldi 0
		uc[244] = 20'he0002;    // setch
		uc[245] = 20'h400c1;    // ldi 0xC1
		uc[246] = 20'he0021;    // setop 2
		uc[247] = 20'hb2c00;    // mar CMDOFF
		uc[248] = 20'ha81c0;    // outm+ rep
		uc[249] = 20'h40000;    // ldi 0
		uc[250] = 20'he0001;    // setop 0
		uc[251] = 20'h40001;    // s13a: ldi 1    (the frame's own subcommand + 1)
		uc[252] = 20'hcef7c;    // call LL, r87
		uc[253] = 20'h70004;    // mari 4
		uc[254] = 20'h80100;    // ldm
		uc[255] = 20'h48001;    // addi 1
		uc[256] = 20'ha8200;    // outa
		uc[257] = 20'h40000;    // ldi 0
		uc[258] = 20'hc1905;    // jcrazy s13b
		uc[259] = 20'h82000;    // ld NODE
		uc[260] = 20'hcef93;    // call LL, sense
		uc[261] = 20'ha8200;    // s13b: outa
		uc[262] = 20'h82400;    // ld LEN
		uc[263] = 20'h48001;    // addi 1
		uc[264] = 20'ha8200;    // outa
		uc[265] = 20'h68000;    // outi 0
		uc[266] = 20'hc0019;    // j fin
		uc[267] = 20'h70005;    // s15: mari 5    (15: receive)
		uc[268] = 20'h80100;    // ldm
		uc[269] = 20'h5801f;    // andi 0x1F
		uc[270] = 20'hba800;    // st CH
		uc[271] = 20'hce5b2;    // call LT, recv
		uc[272] = 20'hc0012;    // j pad
		uc[273] = 20'h40000;    // s17: ldi 0    (the channel's answers forgotten)
		uc[274] = 20'hcef86;    // call LL, wrlen
		uc[275] = 20'h82800;    // ld CH
		uc[276] = 20'he0002;    // setch
		uc[277] = 20'he0037;    // fclr rep
		uc[278] = 20'h81c00;    // ld SUB
		uc[279] = 20'h05d1c;    // beq 0x17, s17a
		uc[280] = 20'h82000;    // ld NODE
		uc[281] = 20'h0051b;    // beq 1, s17r
		uc[282] = 20'hc011c;    // j s17a
		uc[283] = 20'he00b7;    // s17r: fset rep    (node 1's request repeating after it)
		uc[284] = 20'hce619;    // s17a: call LT, prepkt
		uc[285] = 20'hbb000;    // st CNT
		uc[286] = 20'hce624;    // call LT, sendm
		uc[287] = 20'h40001;    // ldi 1
		uc[288] = 20'hcef7c;    // call LL, r87
		uc[289] = 20'h68018;    // outi 0x18
		uc[290] = 20'haa800;    // out CH
		uc[291] = 20'h83000;    // ld CNT
		uc[292] = 20'hc5926;    // jncrazy s17b
		uc[293] = 20'h4008e;    // ldi 0x8E
		uc[294] = 20'ha8200;    // s17b: outa
		uc[295] = 20'h68000;    // outi 0
		uc[296] = 20'hc0019;    // j fin
		uc[297] = 20'h40000;    // s27: ldi 0
		uc[298] = 20'hcef86;    // call LL, wrlen
		uc[299] = 20'h7000a;    // mari 10
		uc[300] = 20'h80100;    // ldm
		uc[301] = 20'hbb000;    // st CNT
		uc[302] = 20'h4000b;    // ldi 11
		uc[303] = 20'hbb400;    // st IDX
		uc[304] = 20'h83000;    // s27a: ld CNT
		uc[305] = 20'hc094d;    // jz s27c
		uc[306] = 20'h83400;    // ld IDX
		uc[307] = 20'h48001;    // addi 1
		uc[308] = 20'ha1800;    // cmp NEND
		uc[309] = 20'hc114d;    // jc s27c
		uc[310] = 20'hb3400;    // mar IDX
		uc[311] = 20'h80180;    // ldm+
		uc[312] = 20'hba000;    // st NODE
		uc[313] = 20'h80100;    // ldm
		uc[314] = 20'hba400;    // st LEN
		uc[315] = 20'h83400;    // ld IDX
		uc[316] = 20'h48002;    // addi 2
		uc[317] = 20'hbac00;    // st CMDOFF
		uc[318] = 20'h8a400;    // add LEN
		uc[319] = 20'hbb400;    // st IDX
		uc[320] = 20'hce619;    // call LT, prepkt
		uc[321] = 20'hce624;    // call LT, sendm
		uc[322] = 20'h82800;    // ld CH
		uc[323] = 20'he0002;    // setch
		uc[324] = 20'he0037;    // fclr rep
		uc[325] = 20'h82000;    // ld NODE
		uc[326] = 20'h00548;    // beq 1, s27b
		uc[327] = 20'hc0149;    // j s27d
		uc[328] = 20'he00b7;    // s27b: fset rep
		uc[329] = 20'h83000;    // s27d: ld CNT
		uc[330] = 20'h50001;    // subi 1
		uc[331] = 20'hbb000;    // st CNT
		uc[332] = 20'hc0130;    // j s27a
		uc[333] = 20'h81c00;    // s27c: ld SUB
		uc[334] = 20'h0d412;    // beq 0x35, pad
		uc[335] = 20'h40001;    // ldi 1
		uc[336] = 20'hcef7c;    // call LL, r87
		uc[337] = 20'h68026;    // outi 0x26
		uc[338] = 20'haa800;    // out CH
		uc[339] = 20'h82000;    // ld NODE
		uc[340] = 20'hcef93;    // call LL, sense
		uc[341] = 20'ha8200;    // outa
		uc[342] = 20'h68000;    // outi 0
		uc[343] = 20'hc0019;    // j fin
		uc[344] = 20'h7000b;    // s35: mari 11    (35: receive (none yet: 16 and din[7]), then as 27)
		uc[345] = 20'h80100;    // ldm
		uc[346] = 20'hba400;    // st LEN
		uc[347] = 20'hce5b2;    // call LT, recv
		uc[348] = 20'hc0129;    // j s27
		uc[349] = 20'hce5b2;    // s33: call LT, recv    (33: receive (none yet: 16 and the node), then as 21)
		uc[350] = 20'h82800;    // ld CH
		uc[351] = 20'he0002;    // setch
		uc[352] = 20'he0037;    // fclr rep
		uc[353] = 20'h82000;    // ld NODE
		uc[354] = 20'h00564;    // beq 1, s33a
		uc[355] = 20'hc0165;    // j s33b
		uc[356] = 20'he00b7;    // s33a: fset rep
		uc[357] = 20'hce619;    // s33b: call LT, prepkt
		uc[358] = 20'hce624;    // call LT, sendm
		uc[359] = 20'hc0012;    // j pad
		uc[360] = 20'h70005;    // s0b: mari 5    (0B: EEPROM write: address, size (not past its end),)
		uc[361] = 20'h80180;    // ldm+
		uc[362] = 20'h5807f;    // andi 0x7F
		uc[363] = 20'hbd000;    // st J1
		uc[364] = 20'h80100;    // ldm
		uc[365] = 20'hbd400;    // st J2
		uc[366] = 20'h40080;    // ldi 128    (the bytes from 4; its first 4 bytes back)
		uc[367] = 20'h95000;    // sub J1
		uc[368] = 20'ha5400;    // cmp J2
		uc[369] = 20'hc1173;    // jc s0ba
		uc[370] = 20'hbd400;    // st J2
		uc[371] = 20'h85400;    // s0ba: ld J2
		uc[372] = 20'hc097c;    // jz s0bb
		uc[373] = 20'he0003;    // setlc
		uc[374] = 20'h85000;    // ld J1
		uc[375] = 20'he0031;    // setop 3
		uc[376] = 20'h70008;    // mari 8
		uc[377] = 20'ha81c0;    // outm+ rep
		uc[378] = 20'h40000;    // ldi 0
		uc[379] = 20'he0001;    // setop 0
		uc[380] = 20'h40001;    // s0bb: ldi 1
		uc[381] = 20'hcef7c;    // call LL, r87
		uc[382] = 20'h40004;    // ldi 4
		uc[383] = 20'he0003;    // setlc
		uc[384] = 20'h70800;    // mari 0x800
		uc[385] = 20'ha81c0;    // outm+ rep
		uc[386] = 20'hc0019;    // j fin
		uc[387] = 20'h40020;    // s03: ldi 0x20    (03: EEPROM read to its end)
		uc[388] = 20'hcef7c;    // call LL, r87
		uc[389] = 20'h70005;    // mari 5
		uc[390] = 20'h80100;    // ldm
		uc[391] = 20'h5807f;    // andi 0x7F
		uc[392] = 20'hbd000;    // st J1
		uc[393] = 20'h40080;    // ldi 128
		uc[394] = 20'h95000;    // sub J1
		uc[395] = 20'he0003;    // setlc
		uc[396] = 20'h85000;    // ld J1
		uc[397] = 20'h48800;    // addi 0x800
		uc[398] = 20'hb0200;    // mara
		uc[399] = 20'ha81c0;    // outm+ rep
		uc[400] = 20'hc0012;    // j pad
		uc[401] = 20'h40005;    // s31: ldi 5    (31: the DIP switches)
		uc[402] = 20'hcef7c;    // call LL, r87
		uc[403] = 20'h68032;    // outi 0x32
		uc[404] = 20'h680ff;    // outi 0xFF
		uc[405] = 20'h680ff;    // outi 0xFF
		uc[406] = 20'h680ff;    // outi 0xFF
		uc[407] = 20'h68000;    // outi 0x00
		uc[408] = 20'h680ff;    // outi 0xFF
		uc[409] = 20'h680f9;    // outi 0xF9
		uc[410] = 20'h680ff;    // outi 0xFF
		uc[411] = 20'h4000c;    // ldi 12
		uc[412] = 20'he0003;    // setlc
		uc[413] = 20'h40000;    // ldi 0x00
		uc[414] = 20'ha8240;    // outa rep
		uc[415] = 20'hc0019;    // j fin
		uc[416] = 20'h40002;    // s01: ldi 2    (01: status)
		uc[417] = 20'hcef7c;    // call LL, r87
		uc[418] = 20'h68002;    // outi 0x02
		uc[419] = 20'h68000;    // outi 0x00
		uc[420] = 20'h68000;    // outi 0x00
		uc[421] = 20'h68000;    // outi 0x00
		uc[422] = 20'h68036;    // outi 0x36
		uc[423] = 20'h68031;    // outi 0x31
		uc[424] = 20'h68034;    // outi 0x34
		uc[425] = 20'h68039;    // outi 0x39
		uc[426] = 20'hc0019;    // j fin
		uc[427] = 20'h40001;    // s4d: ldi 1
		uc[428] = 20'hcef7c;    // call LL, r87
		uc[429] = 20'h68000;    // outi 0
		uc[430] = 20'h68000;    // outi 0
		uc[431] = 20'h68000;    // outi 0
		uc[432] = 20'h680ff;    // outi 0xFF
		uc[433] = 20'hc0019;    // j fin
		uc[434] = 20'hcef81;    // recv: call LL, rdlen
		uc[435] = 20'hc49c7;    // jnz rv1
		uc[436] = 20'h82800;    // ld CH
		uc[437] = 20'he0002;    // setch
		uc[438] = 20'h40000;    // ldi 0
		uc[439] = 20'hc71c7;    // jnrep rv1
		uc[440] = 20'h80c00;    // ld RL0
		uc[441] = 20'hc09c7;    // jz rv1
		uc[442] = 20'h82000;    // ld NODE
		uc[443] = 20'hbb000;    // st CNT
		uc[444] = 20'h40001;    // ldi 1
		uc[445] = 20'hba000;    // st NODE
		uc[446] = 20'h404c1;    // ldi 0x4C1
		uc[447] = 20'hbb800;    // st PK
		uc[448] = 20'h80c00;    // ld RL0
		uc[449] = 20'hbc000;    // st MLEN
		uc[450] = 20'hbc400;    // st LEFT
		uc[451] = 20'hcea47;    // call LS1, send1
		uc[452] = 20'h83000;    // ld CNT
		uc[453] = 20'hba000;    // st NODE
		uc[454] = 20'hcef81;    // call LL, rdlen
		uc[455] = 20'hbd000;    // rv1: st J1
		uc[456] = 20'hc49e7;    // jnz rv3
		uc[457] = 20'h81c00;    // ld SUB
		uc[458] = 20'h055de;    // beq 0x15, rv2
		uc[459] = 20'h40005;    // ldi 5
		uc[460] = 20'hcef7c;    // call LL, r87
		uc[461] = 20'h68016;    // outi 0x16
		uc[462] = 20'hcee0d;    // call LL, rvhd
		uc[463] = 20'h68000;    // outi 0
		uc[464] = 20'haa800;    // out CH
		uc[465] = 20'h81c00;    // ld SUB
		uc[466] = 20'h0d5d5;    // beq 0x35, rva
		uc[467] = 20'h82000;    // ld NODE
		uc[468] = 20'hc01d6;    // j rvb
		uc[469] = 20'h82400;    // rva: ld LEN
		uc[470] = 20'hbd400;    // rvb: st J2
		uc[471] = 20'h4008e;    // ldi 0x8E
		uc[472] = 20'hc19db;    // jcrazy rvc
		uc[473] = 20'h85400;    // ld J2
		uc[474] = 20'hcef93;    // call LL, sense
		uc[475] = 20'ha8200;    // rvc: outa
		uc[476] = 20'had400;    // out J2
		uc[477] = 20'hd6400;    // ret LT
		uc[478] = 20'h40005;    // rv2: ldi 5
		uc[479] = 20'hcef7c;    // call LL, r87
		uc[480] = 20'h68032;    // outi 0x32
		uc[481] = 20'hcee0d;    // call LL, rvhd
		uc[482] = 20'h40004;    // ldi 4
		uc[483] = 20'he0003;    // setlc
		uc[484] = 20'h40000;    // ldi 0
		uc[485] = 20'ha8240;    // outa rep
		uc[486] = 20'hd6400;    // ret LT
		uc[487] = 20'h48017;    // rv3: addi 23    ((bytes + 19) / 4 + 1 words)
		uc[488] = 20'h88200;    // adda
		uc[489] = 20'h88200;    // adda
		uc[490] = 20'h88200;    // adda
		uc[491] = 20'h88200;    // adda
		uc[492] = 20'h88200;    // adda
		uc[493] = 20'h88200;    // adda
		uc[494] = 20'he0004;    // swap
		uc[495] = 20'hcef7c;    // call LL, r87
		uc[496] = 20'h68016;    // outi 0x16
		uc[497] = 20'hcee0d;    // call LL, rvhd
		uc[498] = 20'h68000;    // outi 0
		uc[499] = 20'haa800;    // out CH
		uc[500] = 20'h82800;    // ld CH
		uc[501] = 20'h58003;    // andi 3
		uc[502] = 20'he0004;    // swap
		uc[503] = 20'h48400;    // addi 0x400
		uc[504] = 20'hbd400;    // st J2
		uc[505] = 20'hb5400;    // mar J2
		uc[506] = 20'h4008e;    // ldi 0x8E    (the sense of the first answer's node)
		uc[507] = 20'hc19fe;    // jcrazy rvd
		uc[508] = 20'h80100;    // ldm
		uc[509] = 20'hcef93;    // call LL, sense
		uc[510] = 20'ha8200;    // rvd: outa    (the answers)
		uc[511] = 20'h85000;    // ld J1
		uc[512] = 20'he0003;    // setlc
		uc[513] = 20'ha81c0;    // outm+ rep
		uc[514] = 20'h85000;    // ld J1    (zeros to the words' end)
		uc[515] = 20'h48017;    // addi 23
		uc[516] = 20'h5fffc;    // andi 0x7FFC
		uc[517] = 20'h50013;    // subi 19
		uc[518] = 20'h95000;    // sub J1
		uc[519] = 20'he0003;    // setlc
		uc[520] = 20'h40000;    // ldi 0
		uc[521] = 20'ha8240;    // outa rep
		uc[522] = 20'h40000;    // ldi 0
		uc[523] = 20'hcef86;    // call LL, wrlen
		uc[524] = 20'hd6400;    // ret LT
		uc[525] = 20'h680ff;    // rvhd: outi 0xFF    (the receive's second word on)
		uc[526] = 20'h680ff;    // outi 0xFF
		uc[527] = 20'h680ff;    // outi 0xFF
		uc[528] = 20'h68000;    // outi 0
		uc[529] = 20'h680ff;    // outi 0xFF
		uc[530] = 20'h680ff;    // outi 0xFF
		uc[531] = 20'h680ff;    // outi 0xFF
		uc[532] = 20'h40008;    // ldi 8
		uc[533] = 20'he0003;    // setlc
		uc[534] = 20'h40000;    // ldi 0
		uc[535] = 20'ha8240;    // outa rep
		uc[536] = 20'hd6c00;    // ret LL
		uc[537] = 20'h82400;    // prepkt: ld LEN
		uc[538] = 20'hc0a21;    // jz pp1
		uc[539] = 20'hb2c00;    // mar CMDOFF
		uc[540] = 20'hc6a21;    // jnupend pp1
		uc[541] = 20'h80100;    // ldm
		uc[542] = 20'h3c221;    // beq 0xF0, pp1
		uc[543] = 20'he0017;    // fclr addr
		uc[544] = 20'he0027;    // fclr upend
		uc[545] = 20'h82000;    // pp1: ld NODE
		uc[546] = 20'hcef93;    // call LL, sense
		uc[547] = 20'hd6400;    // ret LT
		uc[548] = 20'h82000;    // sendm: ld NODE
		uc[549] = 20'h00628;    // beq 1, sm1
		uc[550] = 20'h3fe3f;    // beq 0xFF, sm0
		uc[551] = 20'hd6400;    // ret LT
		uc[552] = 20'h81c00;    // sm1: ld SUB
		uc[553] = 20'h05e3f;    // beq 0x17, sm0
		uc[554] = 20'h80c00;    // ld RL0
		uc[555] = 20'hc0a3f;    // jz sm0
		uc[556] = 20'h82400;    // ld LEN
		uc[557] = 20'h88c00;    // add RL0
		uc[558] = 20'hbc000;    // st MLEN
		uc[559] = 20'h81c00;    // ld SUB
		uc[560] = 20'h06638;    // beq 0x19, sm2
		uc[561] = 20'h82c00;    // ld CMDOFF
		uc[562] = 20'hbb800;    // st PK
		uc[563] = 20'h82400;    // ld LEN
		uc[564] = 20'hbc400;    // st LEFT
		uc[565] = 20'h404c1;    // ldi 0x4C1
		uc[566] = 20'hbbc00;    // st PK2
		uc[567] = 20'hc0245;    // j sm3
		uc[568] = 20'h404c1;    // sm2: ldi 0x4C1
		uc[569] = 20'hbb800;    // st PK
		uc[570] = 20'h80c00;    // ld RL0
		uc[571] = 20'hbc400;    // st LEFT
		uc[572] = 20'h82c00;    // ld CMDOFF
		uc[573] = 20'hbbc00;    // st PK2
		uc[574] = 20'hc0245;    // j sm3
		uc[575] = 20'h82400;    // sm0: ld LEN
		uc[576] = 20'hc0a46;    // jz sm4
		uc[577] = 20'hbc000;    // st MLEN
		uc[578] = 20'hbc400;    // st LEFT
		uc[579] = 20'h82c00;    // ld CMDOFF
		uc[580] = 20'hbb800;    // st PK
		uc[581] = 20'hcea47;    // sm3: call LS1, send1
		uc[582] = 20'hd6400;    // sm4: ret LT
		uc[583] = 20'h70c00;    // send1: mari IO_P1H    (the inputs as this packet sees them)
		uc[584] = 20'h80180;    // ldm+
		uc[585] = 20'he0004;    // swap
		uc[586] = 20'h88180;    // addm+
		uc[587] = 20'hbd800;    // st B0
		uc[588] = 20'h80180;    // ldm+
		uc[589] = 20'he0004;    // swap
		uc[590] = 20'h88180;    // addm+
		uc[591] = 20'hbdc00;    // st B1
		uc[592] = 20'h80180;    // ldm+
		uc[593] = 20'hbd000;    // st J1
		uc[594] = 20'h80180;    // ldm+
		uc[595] = 20'hbd400;    // st J2
		uc[596] = 20'h80100;    // ldm
		uc[597] = 20'hbe000;    // st TST
		uc[598] = 20'h70c08;    // mari IO_OP
		uc[599] = 20'h80100;    // ldm
		uc[600] = 20'hbc800;    // st OLEN
		uc[601] = 20'h82800;    // ld CH
		uc[602] = 20'he0002;    // setch
		uc[603] = 20'hcef81;    // call LL, rdlen
		uc[604] = 20'h48006;    // addi 6
		uc[605] = 20'hc5a5f;    // jncrazy sd1
		uc[606] = 20'h50001;    // subi 1
		uc[607] = 20'he0011;    // sd1: setop 1    (its body after the header (written at its end))
		uc[608] = 20'hb3800;    // mar PK    (the command)
		uc[609] = 20'hcef9b;    // call LL, nxt
		uc[610] = 20'hbcc00;    // st JI
		uc[611] = 20'h3c273;    // beq 0xF0, jf0
		uc[612] = 20'h3c677;    // beq 0xF1, jf1
		uc[613] = 20'h04281;    // beq 0x10, j10
		uc[614] = 20'h05294;    // beq 0x14, j14
		uc[615] = 20'h04688;    // beq 0x11, j11
		uc[616] = 20'h04a8c;    // beq 0x12, j12
		uc[617] = 20'h04e90;    // beq 0x13, j13
		uc[618] = 20'h0567e;    // beq 0x15, j15
		uc[619] = 20'h1c2a8;    // beq 0x70, j70
		uc[620] = 20'h1d2ba;    // beq 0x74, jsw
		uc[621] = 20'h60020;    // cmpi 0x20
		uc[622] = 20'hc5271;    // jnc jbad
		uc[623] = 20'h60039;    // cmpi 0x39
		uc[624] = 20'hc52ba;    // jnc jsw
		uc[625] = 20'h68002;    // jbad: outi 2
		uc[626] = 20'hc035b;    // j jend
		uc[627] = 20'he00a7;    // jf0: fset upend    (F0, reset: no answer)
		uc[628] = 20'h84800;    // jnone: ld OLEN
		uc[629] = 20'he0001;    // setop 0
		uc[630] = 20'hd6800;    // ret LS1
		uc[631] = 20'h84000;    // jf1: ld MLEN    (F1, set address: ours or no answer)
		uc[632] = 20'h60002;    // cmpi 2
		uc[633] = 20'hc5274;    // jnc jnone
		uc[634] = 20'hcef9b;    // call LL, nxt
		uc[635] = 20'h0067d;    // beq 1, jf1a
		uc[636] = 20'hc0274;    // j jnone
		uc[637] = 20'he0097;    // jf1a: fset addr
		uc[638] = 20'h68001;    // j15: outi 1
		uc[639] = 20'h68001;    // outi 1
		uc[640] = 20'hc035b;    // j jend
		uc[641] = 20'h68001;    // j10: outi 1
		uc[642] = 20'h68001;    // outi 1
		uc[643] = 20'h707c0;    // mari RAM_BOARD
		uc[644] = 20'h4002b;    // ldi 43
		uc[645] = 20'he0003;    // setlc
		uc[646] = 20'ha81c0;    // outm+ rep
		uc[647] = 20'hc035b;    // j jend
		uc[648] = 20'h68001;    // j11: outi 1
		uc[649] = 20'h68001;    // outi 1
		uc[650] = 20'h68011;    // outi 0x11
		uc[651] = 20'hc035b;    // j jend
		uc[652] = 20'h68001;    // j12: outi 1
		uc[653] = 20'h68001;    // outi 1
		uc[654] = 20'h68020;    // outi 0x20
		uc[655] = 20'hc035b;    // j jend
		uc[656] = 20'h68001;    // j13: outi 1
		uc[657] = 20'h68001;    // outi 1
		uc[658] = 20'h68010;    // outi 0x10
		uc[659] = 20'hc035b;    // j jend
		uc[660] = 20'h68001;    // j14: outi 0x01
		uc[661] = 20'h68001;    // outi 0x01
		uc[662] = 20'h68001;    // outi 0x01
		uc[663] = 20'h68002;    // outi 0x02
		uc[664] = 20'h6800d;    // outi 0x0D
		uc[665] = 20'h68000;    // outi 0x00
		uc[666] = 20'h68002;    // outi 0x02
		uc[667] = 20'h68002;    // outi 0x02
		uc[668] = 20'h68000;    // outi 0x00
		uc[669] = 20'h68000;    // outi 0x00
		uc[670] = 20'h68003;    // outi 0x03
		uc[671] = 20'h68008;    // outi 0x08
		uc[672] = 20'h68010;    // outi 0x10
		uc[673] = 20'h68000;    // outi 0x00
		uc[674] = 20'h68012;    // outi 0x12
		uc[675] = 20'h68006;    // outi 0x06
		uc[676] = 20'h68000;    // outi 0x00
		uc[677] = 20'h68000;    // outi 0x00
		uc[678] = 20'h68000;    // outi 0x00
		uc[679] = 20'hc035b;    // j jend
		uc[680] = 20'h68001;    // j70: outi 1
		uc[681] = 20'h68001;    // outi 1
		uc[682] = 20'h84000;    // ld MLEN
		uc[683] = 20'h60003;    // cmpi 3
		uc[684] = 20'hc52b0;    // jnc j70b
		uc[685] = 20'hcef9b;    // call LL, nxt
		uc[686] = 20'hcef9b;    // call LL, nxt
		uc[687] = 20'h00eb4;    // beq 3, j70a
		uc[688] = 20'h68002;    // j70b: outi 2
		uc[689] = 20'h68003;    // outi 3
		uc[690] = 20'h68001;    // outi 1
		uc[691] = 20'hc035b;    // j jend
		uc[692] = 20'h68010;    // j70a: outi 0x10
		uc[693] = 20'h40010;    // ldi 16
		uc[694] = 20'he0003;    // setlc
		uc[695] = 20'h4007f;    // ldi 0x7F
		uc[696] = 20'ha8240;    // outa rep
		uc[697] = 20'hc035b;    // j jend
		uc[698] = 20'h85000;    // jsw: ld J1
		uc[699] = 20'h90800;    // sub H
		uc[700] = 20'h580ff;    // andi 0xFF
		uc[701] = 20'h88000;    // add C0
		uc[702] = 20'hb8000;    // st C0
		uc[703] = 20'h80800;    // ld H
		uc[704] = 20'he0004;    // swap
		uc[705] = 20'hbf000;    // st TA
		uc[706] = 20'h85400;    // ld J2
		uc[707] = 20'h97000;    // sub TA
		uc[708] = 20'h580ff;    // andi 0xFF
		uc[709] = 20'h88400;    // add C1
		uc[710] = 20'hb8400;    // st C1
		uc[711] = 20'h85400;    // ld J2
		uc[712] = 20'he0004;    // swap
		uc[713] = 20'h8d000;    // add J1
		uc[714] = 20'hb8800;    // st H
		uc[715] = 20'h68001;    // outi 1    (the first command is the one read)
		uc[716] = 20'h84c00;    // ld JI
		uc[717] = 20'hbd000;    // st J1
		uc[718] = 20'h40000;    // ldi 0
		uc[719] = 20'hbcc00;    // st JI
		uc[720] = 20'h85000;    // ld J1
		uc[721] = 20'hc02d6;    // j jl1
		uc[722] = 20'h84c00;    // jl: ld JI    (the packet's end)
		uc[723] = 20'ha4000;    // cmp MLEN
		uc[724] = 20'hc135b;    // jc jend
		uc[725] = 20'hcef9b;    // call LL, nxt
		uc[726] = 20'h082de;    // jl1: beq 0x20, c20
		uc[727] = 20'h08709;    // beq 0x21, c21
		uc[728] = 20'h08b27;    // beq 0x22, c22
		uc[729] = 20'h0c343;    // beq 0x30, c30
		uc[730] = 20'h0cb34;    // beq 0x32, c32
		uc[731] = 20'h0cf34;    // beq 0x33, c32
		uc[732] = 20'h68002;    // outi 2    (a command error: the rest ignored)
		uc[733] = 20'hc035b;    // j jend
		uc[734] = 20'hcef9b;    // c20: call LL, nxt    (20: switches: the system byte (test),)
		uc[735] = 20'hbd000;    // st J1
		uc[736] = 20'hcef9b;    // call LL, nxt
		uc[737] = 20'hbd400;    // st J2
		uc[738] = 20'h84c00;    // ld JI
		uc[739] = 20'h48003;    // addi 3
		uc[740] = 20'hbcc00;    // st JI
		uc[741] = 20'h68001;    // outi 1    (then each player's one or two bytes)
		uc[742] = 20'hae000;    // out TST
		uc[743] = 20'h85000;    // ld J1
		uc[744] = 20'hc0ad2;    // jz jl
		uc[745] = 20'h85800;    // ld B0
		uc[746] = 20'he0004;    // swap
		uc[747] = 20'ha8200;    // outa
		uc[748] = 20'h85400;    // ld J2
		uc[749] = 20'h00aef;    // beq 2, c20a
		uc[750] = 20'hc02f0;    // j c20b
		uc[751] = 20'had800;    // c20a: out B0
		uc[752] = 20'h85000;    // c20b: ld J1
		uc[753] = 20'h50001;    // subi 1
		uc[754] = 20'hc0ad2;    // jz jl
		uc[755] = 20'hbd000;    // st J1
		uc[756] = 20'h85c00;    // ld B1
		uc[757] = 20'he0004;    // swap
		uc[758] = 20'ha8200;    // outa
		uc[759] = 20'h85400;    // ld J2
		uc[760] = 20'h00afa;    // beq 2, c20c
		uc[761] = 20'hc02fb;    // j c20d
		uc[762] = 20'hadc00;    // c20c: out B1
		uc[763] = 20'h85000;    // c20d: ld J1
		uc[764] = 20'h50001;    // subi 1
		uc[765] = 20'hc0ad2;    // jz jl
		uc[766] = 20'hbf000;    // st TA
		uc[767] = 20'h85400;    // ld J2
		uc[768] = 20'h00b03;    // beq 2, c20e
		uc[769] = 20'h87000;    // ld TA
		uc[770] = 20'hc0305;    // j c20f
		uc[771] = 20'h87000;    // c20e: ld TA
		uc[772] = 20'h88200;    // adda
		uc[773] = 20'he0003;    // c20f: setlc
		uc[774] = 20'h40000;    // ldi 0
		uc[775] = 20'ha8240;    // outa rep
		uc[776] = 20'hc02d2;    // j jl
		uc[777] = 20'hcef9b;    // c21: call LL, nxt    (21: the coin counts (14 bits))
		uc[778] = 20'hbd000;    // st J1
		uc[779] = 20'h84c00;    // ld JI
		uc[780] = 20'h48002;    // addi 2
		uc[781] = 20'hbcc00;    // st JI
		uc[782] = 20'h68001;    // outi 1
		uc[783] = 20'h85000;    // ld J1
		uc[784] = 20'hc0ad2;    // jz jl
		uc[785] = 20'h80000;    // ld C0
		uc[786] = 20'he0004;    // swap
		uc[787] = 20'h5803f;    // andi 0x3F
		uc[788] = 20'ha8200;    // outa
		uc[789] = 20'ha8000;    // out C0
		uc[790] = 20'h85000;    // ld J1
		uc[791] = 20'h50001;    // subi 1
		uc[792] = 20'hc0ad2;    // jz jl
		uc[793] = 20'hbd000;    // st J1
		uc[794] = 20'h80400;    // ld C1
		uc[795] = 20'he0004;    // swap
		uc[796] = 20'h5803f;    // andi 0x3F
		uc[797] = 20'ha8200;    // outa
		uc[798] = 20'ha8400;    // out C1
		uc[799] = 20'h85000;    // ld J1
		uc[800] = 20'h50001;    // subi 1
		uc[801] = 20'hc0ad2;    // jz jl
		uc[802] = 20'h88200;    // adda
		uc[803] = 20'he0003;    // setlc
		uc[804] = 20'h40000;    // ldi 0
		uc[805] = 20'ha8240;    // outa rep
		uc[806] = 20'hc02d2;    // j jl
		uc[807] = 20'hcef9b;    // c22: call LL, nxt    (22: analogue, centred)
		uc[808] = 20'hbd000;    // st J1
		uc[809] = 20'h84c00;    // ld JI
		uc[810] = 20'h48002;    // addi 2
		uc[811] = 20'hbcc00;    // st JI
		uc[812] = 20'h68001;    // outi 1
		uc[813] = 20'h85000;    // ld J1
		uc[814] = 20'hc0ad2;    // jz jl
		uc[815] = 20'he0003;    // setlc
		uc[816] = 20'h68080;    // c22a: outi 0x80
		uc[817] = 20'h68000;    // outi 0
		uc[818] = 20'hd8330;    // loop c22a
		uc[819] = 20'hc02d2;    // j jl
		uc[820] = 20'hcef9b;    // c32: call LL, nxt    (32, 33: outputs, passed over)
		uc[821] = 20'hbd000;    // st J1
		uc[822] = 20'h84c00;    // ld JI
		uc[823] = 20'h48002;    // addi 2
		uc[824] = 20'h8d000;    // add J1
		uc[825] = 20'hbcc00;    // st JI
		uc[826] = 20'h68001;    // outi 1
		uc[827] = 20'h85000;    // ld J1
		uc[828] = 20'hc0ad2;    // jz jl
		uc[829] = 20'hbd400;    // c32a: st J2
		uc[830] = 20'hcef9b;    // call LL, nxt
		uc[831] = 20'h85400;    // ld J2
		uc[832] = 20'h50001;    // subi 1
		uc[833] = 20'hc4b3d;    // jnz c32a
		uc[834] = 20'hc02d2;    // j jl
		uc[835] = 20'hcef9b;    // c30: call LL, nxt    (30: coins taken from a slot)
		uc[836] = 20'hbd000;    // st J1
		uc[837] = 20'hcef9b;    // call LL, nxt
		uc[838] = 20'he0004;    // swap
		uc[839] = 20'hbd400;    // st J2
		uc[840] = 20'hcef9b;    // call LL, nxt
		uc[841] = 20'h8d400;    // add J2
		uc[842] = 20'hbd400;    // st J2
		uc[843] = 20'h84c00;    // ld JI
		uc[844] = 20'h48004;    // addi 4
		uc[845] = 20'hbcc00;    // st JI
		uc[846] = 20'h68001;    // outi 1
		uc[847] = 20'h85000;    // ld J1
		uc[848] = 20'h00753;    // beq 1, c30a
		uc[849] = 20'h00b57;    // beq 2, c30b
		uc[850] = 20'hc02d2;    // j jl
		uc[851] = 20'h80000;    // c30a: ld C0
		uc[852] = 20'h95400;    // sub J2
		uc[853] = 20'hb8000;    // st C0
		uc[854] = 20'hc02d2;    // j jl
		uc[855] = 20'h80400;    // c30b: ld C1
		uc[856] = 20'h95400;    // sub J2
		uc[857] = 20'hb8400;    // st C1
		uc[858] = 20'hc02d2;    // j jl
		uc[859] = 20'hcef81;    // jend: call LL, rdlen
		uc[860] = 20'h48006;    // addi 6
		uc[861] = 20'hc5b5f;    // jncrazy je1
		uc[862] = 20'h50001;    // subi 1
		uc[863] = 20'hbd000;    // je1: st J1    (n - 2: the body's bytes + 1)
		uc[864] = 20'h70c08;    // mari IO_OP
		uc[865] = 20'h80100;    // ldm
		uc[866] = 20'h95000;    // sub J1
		uc[867] = 20'h48001;    // addi 1
		uc[868] = 20'hbd400;    // st J2
		uc[869] = 20'h70c09;    // mari IO_JS    (the checksum)
		uc[870] = 20'h80100;    // ldm
		uc[871] = 20'h8d400;    // add J2
		uc[872] = 20'ha8200;    // outa
		uc[873] = 20'h70c08;    // mari IO_OP
		uc[874] = 20'h80100;    // ldm
		uc[875] = 20'hbcc00;    // st JI
		uc[876] = 20'h600c1;    // cmpi 193
		uc[877] = 20'hc1274;    // jc jnone
		uc[878] = 20'hcef81;    // call LL, rdlen
		uc[879] = 20'he0011;    // setop 1
		uc[880] = 20'hc1b72;    // jcrazy je2
		uc[881] = 20'haa000;    // out NODE
		uc[882] = 20'h68000;    // je2: outi 0
		uc[883] = 20'h85400;    // ld J2
		uc[884] = 20'h48003;    // addi 3
		uc[885] = 20'ha8200;    // outa
		uc[886] = 20'h680e0;    // outi 0xE0
		uc[887] = 20'h68000;    // outi 0
		uc[888] = 20'had400;    // out J2
		uc[889] = 20'h84c00;    // ld JI
		uc[890] = 20'hcef86;    // call LL, wrlen
		uc[891] = 20'hc0274;    // j jnone
		uc[892] = 20'h68087;    // r87: outi 0x87    (an 87 answer's header, A words)
		uc[893] = 20'h68000;    // outi 0
		uc[894] = 20'h68020;    // outi 0x20
		uc[895] = 20'ha8200;    // outa
		uc[896] = 20'hd6c00;    // ret LL
		uc[897] = 20'h82800;    // rdlen: ld CH    (A: the channel's collected bytes)
		uc[898] = 20'h486c0;    // addi 0x6C0
		uc[899] = 20'hb0200;    // mara
		uc[900] = 20'h80100;    // ldm
		uc[901] = 20'hd6c00;    // ret LL
		uc[902] = 20'hbf000;    // wrlen: st TA    (the channel's collected bytes = A (the answer kept))
		uc[903] = 20'h70c08;    // mari IO_OP
		uc[904] = 20'h80100;    // ldm
		uc[905] = 20'hbf400;    // st TB
		uc[906] = 20'h40002;    // ldi 2
		uc[907] = 20'he0002;    // setch
		uc[908] = 20'h82800;    // ld CH
		uc[909] = 20'h480c0;    // addi 0xC0
		uc[910] = 20'he0021;    // setop 2
		uc[911] = 20'haf000;    // out TA
		uc[912] = 20'h87400;    // ld TB
		uc[913] = 20'he0001;    // setop 0
		uc[914] = 20'hd6c00;    // ret LL
		uc[915] = 20'h00797;    // sense: beq 1, sn1    (A: node A's sense line: 8E while the board (node 1 or)
		uc[916] = 20'h3ff97;    // beq 0xFF, sn1
		uc[917] = 20'h4008f;    // ldi 0x8F
		uc[918] = 20'hd6c00;    // ret LL
		uc[919] = 20'h4008c;    // sn1: ldi 0x8C    (FF, all) has its address, 8C while not; others 8F)
		uc[920] = 20'hc639a;    // jnaddr sn2
		uc[921] = 20'h4008e;    // ldi 0x8E
		uc[922] = 20'hd6c00;    // sn2: ret LL
		uc[923] = 20'h84400;    // nxt: ld LEFT    (A: the packet's next byte)
		uc[924] = 20'hc0ba1;    // jz nx2
		uc[925] = 20'h50001;    // subi 1
		uc[926] = 20'hbc400;    // st LEFT
		uc[927] = 20'h80180;    // nx1: ldm+
		uc[928] = 20'hd6c00;    // ret LL
		uc[929] = 20'hb3c00;    // nx2: mar PK2
		uc[930] = 20'h47fff;    // ldi 0x7FFF
		uc[931] = 20'hbc400;    // st LEFT
		uc[932] = 20'hc039f;    // j nx1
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
