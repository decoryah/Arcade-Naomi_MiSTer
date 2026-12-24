/* mie.c: the NAOMI's MIE (315-6146, the Maple-to-JVS bridge) and one JVS I/O board (837-13551) behind it, as
 * Flycast answers them (core/hw/maple/maple_jvs.cpp: BaseMIE, MIEImpl, jvs_io_board, jvs_837_13551), for the core's
 * small ARM in rtl/naomi_maple.sv (its memory map is described there). docs/naomi.md, "Inputs".
 *
 * Built by build.sh for ARMv4 without halfword or BX instructions (aica_arm.sv is an ARMv3 core). Every Maple frame
 * for bus A comes in at FIN (header word, then data); the answer goes out at FOUT as words, its length to IO_ST.
 * Kept smaller than Flycast's: the stored repeat requests for nodes 1 and 2 (64 bytes each), the JVS answers of
 * channels 0 to 3 (192 bytes each; other channels share them by their low two bits).
 */
typedef unsigned char u8;
typedef unsigned int u32;

#ifndef MIE_HOST                /* (host_test.c defines these as arrays) */
#define FIN    ((volatile const u8 *)0x4000)
#define FOUT   ((volatile u32 *)0x5000)
#define EE     ((volatile u8 *)0x6000)
#define IO_ST  (*(volatile u32 *)0x7000)
#define IO_P   (*(volatile u32 *)0x7004)
#define IO_C   (*(volatile u32 *)0x7008)
#define IO_CH  (*(volatile u32 *)0x700C)
#endif

/* the answer, built as bytes */
static u32 outw[128];
#define OUT ((u8 *)outw)
static u32 olen;

static const u8 *din;           /* the frame's data (after its header) */
static u32 nin;                 /* its bytes */

static void w8(u32 v) { if (olen < sizeof(outw)) OUT[olen++] = (u8)v; }
static void w32(u32 v) { w8(v); w8(v >> 8); w8(v >> 16); w8(v >> 24); }
static void reply(u32 code, u32 words) { w8(code); w8(0x00); w8(0x20); w8(words); }

static void dbgs(const char *s) { while (*s) IO_CH = (u8)*s++; }
static void dbgx(u32 v, int n) { while (n--) IO_CH = (u8)"0123456789ABCDEF"[(v >> (4 * n)) & 15]; }
static u32 ntrace;              /* the first frames are logged (the simulation prints them) */

/* ------------------------------------------------------------------ the JVS I/O board, node 1 */
#define NODE 1
static u32 coin_count[2];
static u32 coin_hw[2];          /* the hardware's press counters as last seen */

static void coins_update(void)
{
	u32 c = IO_C;
	u32 n1 = c & 0xff, n2 = (c >> 8) & 0xff;
	coin_count[0] += (n1 - coin_hw[0]) & 0xff;
	coin_count[1] += (n2 - coin_hw[1]) & 0xff;
	coin_hw[0] = n1;
	coin_hw[1] = n2;
}

/* the I/O board's answers as its real firmware gives them (MAME's 837-13551, work/mame/maple: the ID without Flycast's
 * " ;Ver1.00;98/10", the set-address answer without Flycast's extra 05) */
static const char board_id[] = "SEGA ENTERPRISES,LTD.;I/O BD JVS;837-13551";
#ifndef MIE_ANALOG
#define MIE_ANALOG(k) 0x8000u   /* an analog channel's value: centred (MAME's unconnected inputs read k * 256 + 0xFF) */
#endif

/* the sense line: 8E while the board has its address, 8C while not (as the real MIE reports it); a reset takes effect
 * at the next packet that is not itself a reset (two resets in a row both answer 8E) */
static u32 addressed, unaddr_pend;

/* The MIE runs the Z80 program the software uploads (Maple 80). The BIOS's is the one modelled here; Power Stone
 * uploads its own, the one Crazy Taxi uploads too (Flycast's MIEImpl::firmwareLoaded: XXH32 of the 64 KB image
 * a7c50459, "crazy_mode"), and that program differs: subcommands 13 and 17 swapped (13 sends without repeat, 17
 * stores a request), a collected answer without its node (status 00, the length, the answer), the sense 8E in its
 * receive and send answers. Recognised here by the sum of every upload frame's 28 bytes (as answered, din[0..27], in
 * 32 bits) at the upload's end frame: Power Stone's (epr-21597, 0C169160-0C16A14F to Z80 8010, 170 frames of 24)
 * sums to 06F641; any other upload (the BIOS's) puts the model back. work/pstone1/fwhash.py computes both.
 * House of the Dead 2's program is one more of that kind (2026-12-22: Flycast's XXH32 ae841e36, "HOTD2" in its list;
 * the netboot image's 0C144898-0C145887, 170 frames, sums to 06F5BB): with the BIOS's model the game never got the
 * JVS answers it parses, reset the bus again and again and restarted. Sega Strike Fighter's upload (0AA7C3, Flycast's
 * 96a9b83b) is not one: Flycast runs it in its normal mode. */
#define FW_CRAZY_SUM  0x06F641u         /* (24 bits, as naomi_mie.sv keeps it) */
#define FW_CRAZY_SUM2 0x06F5BBu         /* House of the Dead 2's */
static u32 fw_sum, crazy;

/* answers a JVS packet's commands (data[0..len)) into o; returns its bytes (0: none) */
static u32 jvs_message(const u8 *in, u32 len, u8 *o)
{
	u32 n = 0, cmd = in[0], i, k;
	if (cmd == 0xF0)                                    /* reset */
	{
		unaddr_pend = 1;
		return 0;
	}
	if (cmd == 0xF1 && (len < 2 || in[1] != NODE))      /* set address: not ours */
		return 0;
#define OUTB(b) (o[n++] = (u8)(b))
	OUTB(0xE0);
	OUTB(0x00);
	OUTB(0);                                            /* the length, below */
	switch (cmd)
	{
	case 0xF1: OUTB(1); OUTB(1); addressed = 1; break;
	case 0x10:
		OUTB(1); OUTB(1);
		for (i = 0; board_id[i]; i++) OUTB(board_id[i]);
		OUTB(0);
		break;
	case 0x11: OUTB(1); OUTB(1); OUTB(0x11); break;
	case 0x12: OUTB(1); OUTB(1); OUTB(0x20); break;
	case 0x13: OUTB(1); OUTB(1); OUTB(0x10); break;
	case 0x14:                                          /* features: 2 players 13 switches, 2 coins, 8 analog, 6 outputs */
		OUTB(1); OUTB(1);
		OUTB(1); OUTB(2); OUTB(13); OUTB(0);
		OUTB(2); OUTB(2); OUTB(0); OUTB(0);
		OUTB(3); OUTB(8); OUTB(0x10); OUTB(0);
		OUTB(0x12); OUTB(6); OUTB(0); OUTB(0);
		OUTB(0);
		break;
	case 0x15: OUTB(1); OUTB(1); break;
	case 0x70:
		OUTB(1); OUTB(1);
		if (len > 2 && in[2] == 3) { OUTB(0x10); for (i = 0; i < 16; i++) OUTB(0x7f); }
		else { OUTB(2); OUTB(3); OUTB(1); }
		break;
	default:
		if ((cmd >= 0x20 && cmd <= 0x38) || cmd == 0x74)
		{
			u32 p = IO_P, b[2];
			b[0] = p & 0xffff;
			b[1] = p >> 16;
			for (k = 0; k < 2; k++)
			{
				if ((b[k] & 0x3000) == 0x3000) b[k] &= ~0x3000u;     /* up and down together: neither */
				if ((b[k] & 0x0c00) == 0x0c00) b[k] &= ~0x0c00u;
			}
			coins_update();
			OUTB(1);
			for (i = 0; i < len; )
			{
				switch (in[i])
				{
				case 0x20:                              /* switches: system byte, then players' bytes */
					OUTB(1);
					OUTB((IO_C & 0x10000) ? 0x80 : 0x00);
					for (k = 0; k < in[i + 1]; k++)
					{
						u32 v = (k < 2) ? b[k] : 0;
						OUTB(v >> 8);
						if (in[i + 2] == 2) OUTB(v);
					}
					i += 3;
					break;
				case 0x21:                              /* coins */
					OUTB(1);
					for (k = 0; k < in[i + 1]; k++)
					{
						u32 c = (k < 2) ? coin_count[k] : 0;
						OUTB((c >> 8) & 0x3f);
						OUTB(c);
					}
					i += 2;
					break;
				case 0x22:                              /* analog: centred */
					OUTB(1);
					for (k = 0; k < in[i + 1]; k++) { OUTB(MIE_ANALOG(k) >> 8); OUTB(MIE_ANALOG(k)); }
					i += 2;
					break;
				case 0x32:                              /* switched outputs */
					OUTB(1);
					i += in[i + 1] + 2;
					break;
				case 0x33:                              /* analog outputs */
					OUTB(1);
					i += in[i + 1] + 2;
					break;
				case 0x30:                              /* take coins */
					if (in[i + 1] > 0 && in[i + 1] <= 2)
						coin_count[in[i + 1] - 1] -= (in[i + 2] << 8) + in[i + 3];
					OUTB(1);
					i += 4;
					break;
				default:
					OUTB(2);                            /* command error: the rest ignored */
					i = len;
					break;
				}
			}
		}
		else
			OUTB(2);
		break;
	}
	o[2] = (u8)(n - 2);
	{
		u32 s = 0;
		for (i = 1; i < n; i++) s += o[i];
		OUTB(s);
	}
#undef OUTB
	return n;
}

/* ------------------------------------------------------------------ the MIE */
static u8 rep[2][64];           /* stored requests for nodes 1, 2: [0] its length */
#define RBUF 192                /* the answers collected for a channel: 192 bytes kept, rows 256 apart (a shift, not */
static u8 rbuf[4][256];         /* a multiply: the core's LITE ARM has none) */
static u32 rlen[32];
static u8 rep_node[4];          /* a channel's repeating node (0: none): the real MIE keeps sending the stored request
                                 * after a send with repeat, so a receive with nothing collected gets its fresh answer */

#ifndef MIE_DIP5
#define MIE_DIP5 0xF9u          /* in(5): bit 0 set, a 31 kHz monitor (MAME's 15 kHz setting reads FE) */
#endif

/* the sense byte of a node's answers: the board's (8E addressed, 8C not) for it or a broadcast, 8F for others */
static u32 sense_line(u32 node) { return (node == NODE || node == 0xff) ? (addressed ? 0x8E : 0x8C) : 0x8F; }

/* before a packet is sent: a reset sent earlier takes effect now, unless this one is a reset too */
static void pre_packet(const u8 *data, u32 len)
{
	if (len > 0 && data[0] != 0xF0 && unaddr_pend) { addressed = 0; unaddr_pend = 0; }
}

/* a packet for node (ours or FF, every node) answered into the channel's collected answers, under the node it went to */
static void send_one(u32 node, u32 ch, u32 len, const u8 *data)
{
	static u8 tmp[256];
	u32 n, i;
	u8 *p;
	if (node != NODE && node != 0xff)
		return;
	n = jvs_message(data, len, tmp);
	if (n == 0)
		return;
	if (crazy)                                          /* the other program: status 00, the length, the answer */
	{
		if (rlen[ch] + n + 2 > RBUF)
			return;
		p = &rbuf[ch & 3][rlen[ch]];
		p[0] = 0x00;
		p[1] = (u8)n;
		for (i = 0; i < n; i++) p[2 + i] = tmp[i];
		rlen[ch] += n + 2;
		return;
	}
	if (rlen[ch] + n + 3 > RBUF)
		return;
	p = &rbuf[ch & 3][rlen[ch]];
	p[0] = (u8)node;
	p[1] = 0x00;
	p[2] = (u8)n;
	for (i = 0; i < n; i++) p[3 + i] = tmp[i];
	rlen[ch] += n + 3;
}

static void send_msgs(u32 node, u32 ch, int use_repeat, u32 len, const u8 *data, int repeat_first)
{
	static u8 tmp[320];
	u32 i;
	if (len > 255) len = 255;
	for (i = 0; i < len; i++) tmp[i] = data ? data[i] : 0;
	if (node == 0xff)
		send_one(0xff, ch, len, tmp);
	else if (node >= 1 && node <= 32)
	{
		u32 rl = (node <= 2) ? rep[node - 1][0] : 0;
		if (use_repeat && rl > 0)
		{
			if (repeat_first)
			{
				for (i = len; i > 0; i--) tmp[i - 1 + rl] = tmp[i - 1];
				for (i = 0; i < rl; i++) tmp[i] = rep[node - 1][1 + i];
			}
			else
				for (i = 0; i < rl; i++) tmp[len + i] = rep[node - 1][1 + i];
			len += rl;
		}
		send_one(node, ch, len, tmp);
	}
}

/* the receive answer as the real MIE gives it: 16 (or 32: nothing), FF FF FF, 00 FF in(5) FF, eight 00, then 00, the
 * channel, the sense and the collected answers; (19 + bytes) / 4 + 1 words, the rest zero */
/* the receive's second word 00 FF FF FF, as Flycast's (MAME's MIE has the DIP byte there, F9): Sega Strike Fighter
 * reads its cabinet number from that byte (0C0D14DE, 0C0D33BA: (~b & 15) >> 1), F9 made it 3 and the game never
 * drew its attract (2026-12-22); FF is 0, as in Flycast, where it runs. 86 31's answer keeps F9 (Flycast's too). */
static void recv_head(u32 code, u32 words)
{
	reply(0x87, words);
	w8(code); w8(0xff); w8(0xff); w8(0xff);
	w8(0x00); w8(0xff); w8(0xff); w8(0xff);
	w32(0); w32(0);
}

/* nothing collected while a node repeats: its stored request sent again (its answer collected) */
static void repeat_now(u32 ch)
{
	u32 nd = rep_node[ch & 3];
	if (rlen[ch] == 0 && nd >= 1 && nd <= 2 && rep[nd - 1][0] > 0)
		send_one(nd, ch, rep[nd - 1][0], &rep[nd - 1][1]);
}

static int recv_msgs(u32 ch)
{
	u32 len, dw, i, pad;
	repeat_now(ch);
	len = rlen[ch];
	dw = (len + 19) / 4 + 1;
	if (len == 0)
	{
		recv_head(0x32, 5);
		w32(0);
		return 0;
	}
	recv_head(0x16, dw);
	w8(0);
	w8(ch);
	w8(crazy ? 0x8E : sense_line(rbuf[ch & 3][0]));
	for (i = 0; i < len; i++) w8(rbuf[ch & 3][i]);
	pad = dw * 4 - 19 - len;
	for (i = 0; i < pad; i++) w8(0);
	rlen[ch] = 0;
	return 1;
}

/* 33 and 35's receive: with nothing collected the real MIE answers 16 and the node of the packet that follows */
static void recv_then(u32 ch, u32 node)
{
	repeat_now(ch);
	if (rlen[ch] != 0)
	{
		recv_msgs(ch);
		return;
	}
	recv_head(0x16, 5);
	w8(0); w8(ch); w8(crazy ? 0x8E : sense_line(node)); w8(node);
}

static const u8 mie_dump[256] = {     /* 86 without data: the real MIE answers 64 words of its memory (MAME, every game) */
	0x86, 0xc3, 0x00, 0x01, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xf3, 0xed, 0x4d, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xc3, 0x00, 0x80, 0xf3, 0xed, 0x4d, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0x69, 0x00, 0x69, 0x00, 0x69, 0x00, 0x69, 0x00, 0x69, 0x00, 0x69, 0x00, 0x00,
};

static void jvs_command(void)                          /* 0x86 */
{
	u32 sub, node = 0, len = 0, ch = 0, i;
	const u8 *cmd = 0;
	u32 s;
	if (nin == 0)                                       /* no data: the real MIE answers 64 words of its memory */
	{
		reply(0x87, 64);
		for (i = 0; i < 256; i++) w8(mie_dump[i]);
		return;
	}
	sub = din[0];
	if (crazy && (sub == 0x13 || sub == 0x17))          /* the other program: 13 and 17 swapped (Flycast's crazy_mode) */
		sub ^= 0x13 ^ 0x17;
	if (nin >= 3)
	{
		if (sub != 0x13 && nin >= 8) { node = din[6]; len = din[7]; cmd = &din[8]; ch = din[5] & 0x1f; }
		else { node = din[1]; len = din[2]; cmd = &din[3]; }
	}
	switch (sub)
	{
	case 0x13:                                          /* store a request to repeat (the answer: 14, the sense) */
		if (len > 0 && node > 0 && node <= 0x1f)
		{
			if (node <= 2 && len < sizeof(rep[0]))
			{
				rep[node - 1][0] = (u8)len;
				for (i = 0; i < len; i++) rep[node - 1][1 + i] = cmd[i];
			}
		}
		reply(0x87, 1);
		w8(din[0] + 1); w8(crazy ? 0 : sense_line(node)); w8(len + 1); w8(0);   /* (the frame's own subcommand + 1) */
		break;
	case 0x15:                                          /* receive */
		recv_msgs(din[1] & 0x1f);
		break;
	case 0x17:                                          /* send, no repeat; the sense as before it */
	case 0x19:                                          /* send, the stored request first */
	case 0x21:                                          /* send, the stored request after */
		rlen[ch] = 0;
		rep_node[ch & 3] = (sub == 0x17) ? 0 : (u8)node;
		pre_packet(cmd, len);
		s = crazy ? 0x8E : sense_line(node);
		send_msgs(node, ch, sub != 0x17, len, cmd, sub == 0x19);
		reply(0x87, 1);
		w8(0x18); w8(ch); w8(s); w8(0);
		break;
	case 0x35:                                          /* receive, then as 0x27 (no answer of its own) */
		recv_then(ch, din[7]);
		/* fall through */
	case 0x27:                                          /* several packets */
	{
		u32 cnt = din[6], idx = 7;
		rlen[ch] = 0;
		for (i = 0; i < cnt && idx + 1 < nin; i++)
		{
			node = din[idx];
			len = din[idx + 1];
			cmd = &din[idx + 2];
			idx += len + 2;
			pre_packet(cmd, len);
			send_msgs(node, ch, 1, len, cmd, 0);
			rep_node[ch & 3] = (u8)node;
		}
		if (sub == 0x35)
			break;
		reply(0x87, 1);
		w8(0x26); w8(ch); w8(sense_line(node)); w8(0);
		break;
	}
	case 0x33:                                          /* receive, then as 0x21 (no answer of its own) */
		recv_then(ch, node);
		rep_node[ch & 3] = (u8)node;
		pre_packet(cmd, len);
		send_msgs(node, ch, 1, len, cmd, 0);
		break;
	case 0x0B:                                          /* EEPROM write: address, size, data from byte 4 */
	{
		u32 a = din[1] & 0x7f, sz = din[2];
		if (sz > 128 - a) sz = 128 - a;
		for (i = 0; i < sz; i++) EE[a + i] = din[4 + i];
		reply(0x87, 1);
		for (i = 0; i < 4; i++) w8(EE[i]);
		break;
	}
	case 0x03:                                          /* EEPROM read: from the address to the end */
	{
		u32 a = din[1] & 0x7f;
		reply(0x87, 128 / 4);
		for (i = a; i < 128; i++) w8(EE[i]);
		break;
	}
	case 0x31:                                          /* DIP switches: in(5) bit 0 = 1, a 31 kHz monitor */
		reply(0x87, 5);
		w8(0x32); w8(0xff); w8(0xff); w8(0xff);
		w8(0x00); w8(0xff); w8(0xf9); w8(0xff);
		w32(0); w32(0); w32(0);
		break;
	case 0x01:                                          /* status: 02, then "6149" (the MIE, 315-6149) */
		reply(0x87, 2);
		w8(0x2); w8(0); w8(0); w8(0);
		w8('6'); w8('1'); w8('4'); w8('9');
		break;
	case 0x41: case 0x47: case 0x49: case 0x4b: case 0x4f:     /* the RS422 port: nothing there */
		break;
	case 0x4d:
		reply(0x87, 1);
		w8(0); w8(0); w8(0); w8(0xff);
		break;
	default:
		reply(0xFD, 0);
		break;
	}
}

static const char mie_id[] = "315-6149    COPYRIGHT SEGA ENTERPRISES CO,LTD.  1998";

static void frame(u32 words)
{
	u32 hdr, cmd, i;
	hdr = FIN[0] | (FIN[1] << 8) | (FIN[2] << 16) | (FIN[3] << 24);
	cmd = hdr & 0xff;
	nin = words * 4 - 4;
	din = (const u8 *)FIN + 4;                          /* (the buffer does not change while the frame is answered) */
	olen = 0;
	if (ntrace < 300 && !(cmd == 0x80 && nin > 1 && din[1] != 0xff))   /* (the firmware upload: only its end) */
	{
		ntrace++;
		dbgx(cmd, 2);
		if (cmd == 0x86 && nin > 0) { IO_CH = '/'; dbgx(din[0], 2); if (nin >= 9 && din[0] != 0x13) { IO_CH = ' '; dbgx(din[8], 2); } }
		IO_CH = 10;
	}
	switch (cmd)
	{
	case 0x01:                                          /* device request: the real MIE answers "unknown command" */
		reply(0xFD, 0);
		break;
	case 0x84:                                          /* self test */
	case 0x02: case 0x03: case 0x04:
	{
		/* answered with the frame's recipient and sender swapped */
		u32 resp = (cmd == 0x84) ? 0x85 : (cmd == 0x01) ? 0x05 : (cmd == 0x02) ? 0x06 : 0x07;
		u32 words_out = (cmd == 0x84) ? 1 : 0;
		w32(resp | (((hdr >> 16) & 0xff) << 8) | (((hdr >> 8) & 0xff) << 16) | (words_out << 24));
		if (cmd == 0x84) w32(0);
		break;
	}
	case 0x86:
		jvs_command();
		break;
	case 0x80:                                          /* firmware upload: the sum of the first 28 bytes back */
		if (din[1] == 0xff)
		{
			/* the upload's end: which program it was (above); the stored requests forgotten, as Flycast does */
			crazy = (fw_sum & 0xFFFFFFu) == FW_CRAZY_SUM || (fw_sum & 0xFFFFFFu) == FW_CRAZY_SUM2;
			fw_sum = 0;
			rep[0][0] = rep[1][0] = 0;
			rep_node[0] = rep_node[1] = rep_node[2] = rep_node[3] = 0;
			reply(0x07, 0);
		}
		else
		{
			u32 s = 0;
			for (i = 0; i < 0x1c; i++) s += din[i];
			fw_sum += s;
			reply(0x80, 1);
			w32(s & 0xff);
			reply(0x07, 0);
		}
		break;
	case 0x82:                                          /* ID */
		reply(0x83, 7);
		for (i = 0; i < 28; i++) w8(mie_id[i]);
		reply(0x83, 5);
		for (i = 28; i < 48; i++) w8(i < sizeof(mie_id) ? mie_id[i] : 0);
		break;
	default:
		reply(0xFD, 0);
		break;
	}
	/* the answer, padded to words */
	while (olen & 3) OUT[olen++] = 0;
	for (i = 0; i < olen / 4; i++) FOUT[i] = outw[i];
	IO_ST = olen / 4;
}

#ifndef MIE_HOST
void mie_main(void)
{
	u32 st;
	dbgs("MIE\n");
	coin_hw[0] = IO_C & 0xff;
	coin_hw[1] = (IO_C >> 8) & 0xff;
	for (;;)
	{
		st = IO_ST;
		if (st & 0x80000000u)
		{
			frame(st & 0xff);
			while (IO_ST & 0x80000000u)
				;
		}
	}
}
#endif
