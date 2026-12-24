# mkrom.py: rtl/naomi_mie.sv's program: the engine there runs it one instruction a clock and answers each Maple frame
# as tools/naomi_mie/mie.c does (the real MIE's and I/O board's answers, as MAME runs their firmware). This assembles
# it (the instruction set: naomi_mie.sv's header) and prints the SV lines that go in place of naomi_mie.sv's
# (register numbers, then the program with its listing). Reads mie.c's mie_dump table.
import os
import re

mie_id = b'315-6149    COPYRIGHT SEGA ENTERPRISES CO,LTD.  1998'
board = b'SEGA ENTERPRISES,LTD.;I/O BD JVS;837-13551'
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'mie.c')).read()
dump = [int(x, 16) for x in re.findall(r'0x([0-9a-f]{2})', src.split('mie_dump[256] = {')[1].split('};')[0])]
assert len(dump) == 256
# the long strings in the RAM's spare corners (its first contents; nothing writes there): Maple 82's two answers'
# 28 + 20 bytes at 1C0, JVS 10's board name at 3C0
RAMINIT = {0x1C0: list((mie_id + bytes(64))[:48]), 0x3C0: list(board + b'\0')}
DATA = {
    'FEAT': [1, 1, 1, 2, 13, 0, 2, 2, 0, 0, 3, 8, 0x10, 0, 0x12, 6, 0, 0, 0],  # JVS 14 (2 players, 2 coins, 8 analogue)
    'DIP': [0x32, 0xff, 0xff, 0xff, 0, 0xff, 0xf9, 0xff] + [0] * 12,         # 86 31: in(5) F9, a 31 kHz monitor
    'STAT': [2, 0, 0, 0] + list(b'6149'),                                   # 86 01: the MIE, 315-6149
    'DUMP': dump,                                                           # 86 without data: 64 words of its memory
}
# the 32 registers (16 bits; links hold return addresses): kept from frame to frame, the frame's, the packet's
REGS = ['C0', 'C1', 'H', 'RL0', 'FWL', 'FWH', 'NEND', 'SUB', 'NODE', 'LEN', 'CH', 'CMDOFF', 'CNT', 'IDX', 'PK', 'PK2',
        'MLEN', 'LEFT', 'OLEN', 'JI', 'J1', 'J2', 'B0', 'B1', 'TST', 'LT', 'LS1', 'LL', 'TA', 'TB']
# the address space (MA): the frame's bytes, the RAM (each channel's answers at 400 + 100 * (channel & 3), node 1's
# stored request at 4C1, each channel's count at 6C0 + channel), the EEPROM, the inputs
CONST = {'RAM_ID': 0x5C0, 'RAM_BOARD': 0x7C0, 'IO_P1H': 0xC00, 'IO_P1L': 0xC01, 'IO_P2H': 0xC02, 'IO_P2L': 0xC03, 'IO_C1': 0xC04, 'IO_C2': 0xC05,
         'IO_TEST': 0xC06, 'IO_WORDS': 0xC07, 'IO_OP': 0xC08, 'IO_JS': 0xC09}

PROG = r'''
# ---------------------------------------------------------------- after a reset
reset:  ldi 0; st C0; st C1; st H; st RL0               # the coin counts, the slots' presses seen; no stored request
        ldi 0x09BF; st FWL; ldi 0xF9; st FWH            # the upload's sum, kept as sum - 06F641 (0: Power Stone's)
        ldi 2; setch; ldi 0xC0; setop 2; ldi 32; setlc; ldi 0; outa rep; j idle     # no channel's answers
# ---------------------------------------------------------------- a frame: its command
pad:    mari IO_OP                                      # the answer padded to words; done
pad1:   ldm; andi 3; jz fin
        ldi 0; outa; j pad1
fin:    done
idle:   wait
        ldi 0; setop 0                                  # the answer from its first byte
        mari IO_WORDS; ldm; subi 1; andi 0xFF; addi 1; adda; adda; st NEND   # the frame's end (words 0: 256)
        mari 0; ldm                                     # the command, the header's byte 0
        beq 0x86, m86; beq 0x80, m80; beq 0x82, m82; beq 0x84, m84; beq 0x02, m02; beq 0x03, m03; beq 0x04, m03
fd:     outi 0xFD; outi 0; outi 0x20; outi 0; j fin     # 01 and others: "unknown command", as the real MIE
m02:    outi 0x06; j m03a                               # 02 to 04: the frame's recipient and sender swapped
m03:    outi 0x07
m03a:   mari 2; outm; mari 1; outm; outi 0; j fin
m84:    outi 0x85; mari 2; outm; mari 1; outm; outi 1   # 84, self test: and a zero word
        ldi 4; setlc; ldi 0; outa rep; j fin
# 80, the firmware upload: the sum of its first 28 bytes back (its last frame, FF in byte 1: only 07)
m80:    mari 5; ldm; beq 0xFF, m80e
        ldi 28; setlc; mari 4; ldi 0; addm+ rep; st J1
        add FWL; st FWL; jnc m80a; ld FWH; addi 1; st FWH
m80a:   outi 0x80; outi 0; outi 0x20; outi 1; out J1; outi 0; outi 0; outi 0
m80b:   outi 0x07; outi 0; outi 0x20; outi 0; j fin
m80e:   fclr crazy; ld FWH; andi 0xFF; jz m80g; beq 0xFF, m80h; j m80f        # which program it was:
m80g:   ld FWL; jz m80c; j m80f                         # Power Stone's (sum - 06F641 = 0)
m80h:   ld FWL; addi 0x86; jnz m80f                     # House of the Dead 2's (06F5BB: sum - 06F641 = FFFF7A)
m80c:   fset crazy
m80f:   ldi 0x09BF; st FWL; ldi 0xF9; st FWH
        ldi 0; st RL0; fclr repall; j m80b              # the stored requests forgotten
m82:    outi 0x83; outi 0; outi 0x20; outi 7; mari RAM_ID; ldi 28; setlc; outm+ rep    # 82, the ID: two answers
        outi 0x83; outi 0; outi 0x20; outi 5; ldi 20; setlc; outm+ rep; j fin
# ---------------------------------------------------------------- 86, a JVS command
m86:    ld NEND; subi 4; jz dump                        # no data: the MIE's 64 words
        mari 4; ldm                                     # the subcommand (the other program: 13 and 17 swapped)
        jncrazy m86b; beq 0x13, m86a; beq 0x17, m86c; j m86b
m86a:   ldi 0x17; j m86b
m86c:   ldi 0x13
m86b:   st SUB; ldi 0; st NODE; st LEN; st CH; ldi 7; st CMDOFF
        ld NEND; cmpi 7; jnc m86e                       # 3 bytes or more: node, length, the packet's place
        ld SUB; beq 0x13, m86d; ld NEND; cmpi 12; jnc m86d   # (8 or more, not 13: the long form, a channel)
        mari 9; ldm+; andi 0x1F; st CH; ldm+; st NODE; ldm; st LEN; ldi 12; st CMDOFF; j m86e
m86d:   mari 5; ldm+; st NODE; ldm; st LEN
m86e:   ld SUB
        beq 0x17, s17; beq 0x15, s15; beq 0x19, s17; beq 0x21, s17; beq 0x13, s13; beq 0x27, s27; beq 0x35, s35
        beq 0x33, s33; beq 0x0B, s0b; beq 0x03, s03; beq 0x31, s31; beq 0x01, s01; beq 0x4D, s4d
        beq 0x41, fin; beq 0x47, fin; beq 0x49, fin; beq 0x4B, fin; beq 0x4F, fin    # the RS422 port: nothing there
        j fd
dump:   ldi 0x40; call LL, r87; bytes DUMP; j fin
# 13: store a request to repeat (node 1's: no packet for node 2 is ever answered); 14, the sense, its length + 1
s13:    ld LEN; jz s13a; cmpi 64; jc s13a; ld NODE; beq 1, s13k; j s13a
s13k:   ld LEN; st RL0; setlc; ldi 0; setch; ldi 0xC1; setop 2; mar CMDOFF; outm+ rep; ldi 0; setop 0
s13a:   ldi 1; call LL, r87; mari 4; ldm; addi 1; outa  # the frame's own subcommand + 1
        ldi 0; jcrazy s13b; ld NODE; call LL, sense
s13b:   outa; ld LEN; addi 1; outa; outi 0; j fin
s15:    mari 5; ldm; andi 0x1F; st CH; call LT, recv; j pad      # 15: receive
# 17, 19, 21: send (17 without the stored request, 19 it first, 21 it after); 18, the channel, the sense before
s17:    ldi 0; call LL, wrlen                           # the channel's answers forgotten
        ld CH; setch; fclr rep; ld SUB; beq 0x17, s17a; ld NODE; beq 1, s17r; j s17a
s17r:   fset rep                                        # node 1's request repeating after it
s17a:   call LT, prepkt; st CNT; call LT, sendm
        ldi 1; call LL, r87; outi 0x18; out CH; ld CNT; jncrazy s17b; ldi 0x8E
s17b:   outa; outi 0; j fin
# 27 (35 after its receive): packets, each node, length, its bytes; 26, the channel, the last node's sense
s27:    ldi 0; call LL, wrlen
        mari 10; ldm; st CNT; ldi 11; st IDX
s27a:   ld CNT; jz s27c; ld IDX; addi 1; cmp NEND; jc s27c
        mar IDX; ldm+; st NODE; ldm; st LEN; ld IDX; addi 2; st CMDOFF; add LEN; st IDX
        call LT, prepkt; call LT, sendm
        ld CH; setch; fclr rep; ld NODE; beq 1, s27b; j s27d
s27b:   fset rep
s27d:   ld CNT; subi 1; st CNT; j s27a
s27c:   ld SUB; beq 0x35, pad
        ldi 1; call LL, r87; outi 0x26; out CH; ld NODE; call LL, sense; outa; outi 0; j fin
s35:    mari 11; ldm; st LEN; call LT, recv; j s27      # 35: receive (none yet: 16 and din[7]), then as 27
s33:    call LT, recv                                   # 33: receive (none yet: 16 and the node), then as 21
        ld CH; setch; fclr rep; ld NODE; beq 1, s33a; j s33b
s33a:   fset rep
s33b:   call LT, prepkt; call LT, sendm; j pad
s0b:    mari 5; ldm+; andi 0x7F; st J1; ldm; st J2      # 0B: EEPROM write: address, size (not past its end),
        ldi 128; sub J1; cmp J2; jc s0ba; st J2         # the bytes from 4; its first 4 bytes back
s0ba:   ld J2; jz s0bb; setlc; ld J1; setop 3; mari 8; outm+ rep; ldi 0; setop 0
s0bb:   ldi 1; call LL, r87; ldi 4; setlc; mari 0x800; outm+ rep; j fin
s03:    ldi 0x20; call LL, r87; mari 5; ldm; andi 0x7F; st J1      # 03: EEPROM read to its end
        ldi 128; sub J1; setlc; ld J1; addi 0x800; mara; outm+ rep; j pad
s31:    ldi 5; call LL, r87; bytes DIP; j fin           # 31: the DIP switches
s01:    ldi 2; call LL, r87; bytes STAT; j fin          # 01: status
s4d:    ldi 1; call LL, r87; outi 0; outi 0; outi 0; outi 0xFF; j fin
# ---------------------------------------------------------------- receive and send
# receive: channel CH's collected answers as an 87 answer, then gone; with none, after 33 and 35: 16 and a node (33:
# NODE, 35: LEN); with none while node 1's stored request repeats: it is sent again first (mie.c's repeat_now)
recv:   call LL, rdlen; jnz rv1; ld CH; setch; ldi 0; jnrep rv1; ld RL0; jz rv1
        ld NODE; st CNT; ldi 1; st NODE; ldi 0x4C1; st PK; ld RL0; st MLEN; st LEFT
        call LS1, send1; ld CNT; st NODE; call LL, rdlen
rv1:    st J1; jnz rv3
        ld SUB; beq 0x15, rv2
        ldi 5; call LL, r87; outi 0x16; call LL, rvhd; outi 0; out CH
        ld SUB; beq 0x35, rva; ld NODE; j rvb
rva:    ld LEN
rvb:    st J2; ldi 0x8E; jcrazy rvc; ld J2; call LL, sense
rvc:    outa; out J2; ret LT
rv2:    ldi 5; call LL, r87; outi 0x32; call LL, rvhd; ldi 4; setlc; ldi 0; outa rep; ret LT
rv3:    addi 23; adda; adda; adda; adda; adda; adda; swap; call LL, r87     # (bytes + 19) / 4 + 1 words
        outi 0x16; call LL, rvhd; outi 0; out CH
        ld CH; andi 3; swap; addi 0x400; st J2; mar J2
        ldi 0x8E; jcrazy rvd; ldm; call LL, sense       # the sense of the first answer's node
rvd:    outa; ld J1; setlc; outm+ rep                   # the answers
        ld J1; addi 23; andi 0x7FFC; subi 19; sub J1; setlc; ldi 0; outa rep    # zeros to the words' end
        ldi 0; call LL, wrlen; ret LT
rvhd:   outi 0xFF; outi 0xFF; outi 0xFF; outi 0; outi 0xFF; outi 0xFF; outi 0xFF   # the receive's second word on
        ldi 8; setlc; ldi 0; outa rep; ret LL
# before a packet (LEN bytes at CMDOFF) is sent: a reset sent before takes effect unless it is one too; A: the sense
prepkt: ld LEN; jz pp1; mar CMDOFF; jnupend pp1; ldm; beq 0xF0, pp1; fclr addr; fclr upend
pp1:    ld NODE; call LL, sense; ret LT
# send_msgs: to NODE, LEN bytes at CMDOFF, with node 1's stored request unless 17 (first with 19): only node 1, or FF
# (every node; without the request), has a board to answer
sendm:  ld NODE; beq 1, sm1; beq 0xFF, sm0; ret LT
sm1:    ld SUB; beq 0x17, sm0; ld RL0; jz sm0
        ld LEN; add RL0; st MLEN; ld SUB; beq 0x19, sm2
        ld CMDOFF; st PK; ld LEN; st LEFT; ldi 0x4C1; st PK2; j sm3
sm2:    ldi 0x4C1; st PK; ld RL0; st LEFT; ld CMDOFF; st PK2; j sm3
sm0:    ld LEN; jz sm4; st MLEN; st LEFT; ld CMDOFF; st PK
sm3:    call LS1, send1
sm4:    ret LT
# a JVS packet (MLEN bytes: LEFT at PK, then at PK2) answered by the board into channel CH's answers if they fit
# (node, 00, its length before it; the other program: 00, its length); the answer's length so far kept in OLEN
send1:  mari IO_P1H; ldm+; swap; addm+; st B0; ldm+; swap; addm+; st B1     # the inputs as this packet sees them
        ldm+; st J1; ldm+; st J2; ldm; st TST
        mari IO_OP; ldm; st OLEN
        ld CH; setch; call LL, rdlen; addi 6; jncrazy sd1; subi 1
sd1:    setop 1                                         # its body after the header (written at its end)
        mar PK; call LL, nxt; st JI                     # the command
        beq 0xF0, jf0; beq 0xF1, jf1; beq 0x10, j10; beq 0x14, j14; beq 0x11, j11; beq 0x12, j12; beq 0x13, j13
        beq 0x15, j15; beq 0x70, j70; beq 0x74, jsw; cmpi 0x20; jnc jbad; cmpi 0x39; jnc jsw
jbad:   outi 2; j jend
jf0:    fset upend                                      # F0, reset: no answer
jnone:  ld OLEN; setop 0; ret LS1
jf1:    ld MLEN; cmpi 2; jnc jnone; call LL, nxt; beq 1, jf1a; j jnone     # F1, set address: ours or no answer
jf1a:   fset addr
j15:    outi 1; outi 1; j jend
j10:    outi 1; outi 1; mari RAM_BOARD; ldi 43; setlc; outm+ rep; j jend
j11:    outi 1; outi 1; outi 0x11; j jend
j12:    outi 1; outi 1; outi 0x20; j jend
j13:    outi 1; outi 1; outi 0x10; j jend
j14:    bytes FEAT; j jend
j70:    outi 1; outi 1; ld MLEN; cmpi 3; jnc j70b; call LL, nxt; call LL, nxt; beq 3, j70a
j70b:   outi 2; outi 3; outi 1; j jend
j70a:   outi 0x10; ldi 16; setlc; ldi 0x7F; outa rep; j jend
# 20-38, 74: 01, then each command's report (the coin counts brought up to date first: mie.c's coins_update)
jsw:    ld J1; sub H; andi 0xFF; add C0; st C0
        ld H; swap; st TA; ld J2; sub TA; andi 0xFF; add C1; st C1
        ld J2; swap; add J1; st H
        outi 1; ld JI; st J1; ldi 0; st JI; ld J1; j jl1        # the first command is the one read
jl:     ld JI; cmp MLEN; jc jend                        # the packet's end
        call LL, nxt
jl1:    beq 0x20, c20; beq 0x21, c21; beq 0x22, c22; beq 0x30, c30; beq 0x32, c32; beq 0x33, c32
        outi 2; j jend                                  # a command error: the rest ignored
c20:    call LL, nxt; st J1; call LL, nxt; st J2; ld JI; addi 3; st JI      # 20: switches: the system byte (test),
        outi 1; out TST; ld J1; jz jl                   # then each player's one or two bytes
        ld B0; swap; outa; ld J2; beq 2, c20a; j c20b
c20a:   out B0
c20b:   ld J1; subi 1; jz jl; st J1; ld B1; swap; outa; ld J2; beq 2, c20c; j c20d
c20c:   out B1
c20d:   ld J1; subi 1; jz jl; st TA; ld J2; beq 2, c20e; ld TA; j c20f
c20e:   ld TA; adda
c20f:   setlc; ldi 0; outa rep; j jl
c21:    call LL, nxt; st J1; ld JI; addi 2; st JI; outi 1; ld J1; jz jl     # 21: the coin counts (14 bits)
        ld C0; swap; andi 0x3F; outa; out C0; ld J1; subi 1; jz jl; st J1
        ld C1; swap; andi 0x3F; outa; out C1; ld J1; subi 1; jz jl; adda; setlc; ldi 0; outa rep; j jl
c22:    call LL, nxt; st J1; ld JI; addi 2; st JI; outi 1; ld J1; jz jl; setlc    # 22: analogue, centred
c22a:   outi 0x80; outi 0; loop c22a; j jl
c32:    call LL, nxt; st J1; ld JI; addi 2; add J1; st JI; outi 1; ld J1; jz jl   # 32, 33: outputs, passed over
c32a:   st J2; call LL, nxt; ld J2; subi 1; jnz c32a; j jl
c30:    call LL, nxt; st J1; call LL, nxt; swap; st J2; call LL, nxt; add J2; st J2   # 30: coins taken from a slot
        ld JI; addi 4; st JI; outi 1; ld J1; beq 1, c30a; beq 2, c30b; j jl
c30a:   ld C0; sub J2; st C0; j jl
c30b:   ld C1; sub J2; st C1; j jl
# the answer's end: its checksum; kept (its header before it: node, 00, n, E0, 00, n - 2) if it fits in 192 bytes
jend:   call LL, rdlen; addi 6; jncrazy je1; subi 1
je1:    st J1; mari IO_OP; ldm; sub J1; addi 1; st J2  # n - 2: the body's bytes + 1
        mari IO_JS; ldm; add J2; outa                   # the checksum
        mari IO_OP; ldm; st JI; cmpi 193; jc jnone
        call LL, rdlen; setop 1; jcrazy je2; out NODE
je2:    outi 0; ld J2; addi 3; outa; outi 0xE0; outi 0; out J2
        ld JI; call LL, wrlen; j jnone
# ---------------------------------------------------------------- small ones (their link LL)
r87:    outi 0x87; outi 0; outi 0x20; outa; ret LL      # an 87 answer's header, A words
rdlen:  ld CH; addi 0x6C0; mara; ldm; ret LL            # A: the channel's collected bytes
wrlen:  st TA; mari IO_OP; ldm; st TB                   # the channel's collected bytes = A (the answer kept)
        ldi 2; setch; ld CH; addi 0xC0; setop 2; out TA; ld TB; setop 0; ret LL
sense:  beq 1, sn1; beq 0xFF, sn1; ldi 0x8F; ret LL     # A: node A's sense line: 8E while the board (node 1 or
sn1:    ldi 0x8C; jnaddr sn2; ldi 0x8E                  # FF, all) has its address, 8C while not; others 8F
sn2:    ret LL
nxt:    ld LEFT; jz nx2; subi 1; st LEFT                # A: the packet's next byte
nx1:    ldm+; ret LL
nx2:    mar PK2; ldi 0x7FFF; st LEFT; j nx1
'''

ALU = ['ld', 'add', 'sub', 'and', 'cmp', 'out', 'mar', 'st']
COND = {'': (0, 0), 'z': (1, 0), 'nz': (1, 1), 'c': (2, 0), 'nc': (2, 1), 'crazy': (3, 0), 'ncrazy': (3, 1),
        'addr': (4, 0), 'naddr': (4, 1), 'upend': (5, 0), 'nupend': (5, 1), 'rep': (6, 0), 'nrep': (6, 1)}
MISC = {'setop': 1, 'setch': 2, 'setlc': 3, 'swap': 4, 'wait': 5, 'done': 6}
FLAG = {'crazy': 0, 'addr': 1, 'upend': 2, 'rep': 3, 'repall': 4}


def num(s):
    s = s.strip()
    return CONST[s] if s in CONST else int(s, 0)


# pass 1: statements (bytes: a run of 5 or more a repeated instruction, a pair 3 or more times a loop; A and LC used)
stmts = []          # (label or None, mnemonic, args, comment)


def put(lab, mn, args, c):
    stmts.append((lab, mn, args, c))



for line in PROG.strip('\n').split('\n'):
    code, _, com = line.partition('#')
    if not code.strip():
        continue
    lab = None
    m = re.match(r'\s*(\w+):(.*)', code)
    if m:
        lab, code = m.group(1), m.group(2)
    first = True
    for st in [s.strip() for s in code.split(';') if s.strip()]:
        mn, _, a = st.partition(' ')
        args = [x.strip() for x in a.split(',')] if a.strip() else []
        c = com.strip() if first else ''
        if mn == 'bytes':
            b, i = DATA[args[0]], 0
            while i < len(b):
                n, p = 1, 1
                while i + n < len(b) and b[i + n] == b[i]:
                    n += 1
                while i + 2 * p + 1 < len(b) and b[i + 2 * p:i + 2 * p + 2] == b[i:i + 2]:
                    p += 1
                if n >= 5:
                    put(lab, 'ldi', [str(n)], c); put(None, 'setlc', [], '')
                    put(None, 'ldi', ['0x%02X' % b[i]], ''); put(None, 'outa', ['rep'], '')
                    i += n
                elif p >= 3 and b[i] != b[i + 1]:
                    loop = '_b%d' % len(stmts)
                    put(lab, 'ldi', [str(p)], c); put(None, 'setlc', [], '')
                    put(loop, 'outi', ['0x%02X' % b[i]], ''); put(None, 'outi', ['0x%02X' % b[i + 1]], '')
                    put(None, 'loop', [loop], '')
                    i += 2 * p
                else:
                    put(lab, 'outi', ['0x%02X' % b[i]], c)
                    i += 1
                lab, c = None, ''
        else:
            stmts.append((lab, mn, args, c))
        lab = None
        first = False
labels = {}
for n, (lab, mn, args, c) in enumerate(stmts):
    if lab:
        assert lab not in labels, lab
        labels[lab] = n
assert len(stmts) <= 1024


def reg(s):
    return REGS.index(s)


def enc(mn, args):
    if mn == 'beq':
        v = num(args[0]); assert 0 <= v < 256
        return (0 << 18) | (v << 10) | labels[args[1]]
    if mn.endswith('i') and mn[:-1] in ALU[:7]:
        v = num(args[0]); assert 0 <= v < 0x8000, (mn, args)
        return (1 << 18) | (ALU.index(mn[:-1]) << 15) | v
    m = re.match(r'^(ld|add|sub|and|cmp|out|mar|st)(m|a)?(\+)?$', mn)
    if m:
        rep = 'rep' in args
        args = [x for x in args if x != 'rep']
        b = {'m': 1, 'a': 2}.get(m.group(2), 0)
        r = reg(args[0]) if b == 0 else 0
        return (2 << 18) | (ALU.index(m.group(1)) << 15) | (r << 10) | (b << 8) | (bool(m.group(3)) << 7) | (rep << 6)
    if mn[0] == 'j' and mn[1:] in COND:
        c, inv = COND[mn[1:]]
        return (3 << 18) | (0 << 15) | (inv << 14) | (c << 11) | labels[args[0]]
    if mn == 'call':
        return (3 << 18) | (1 << 15) | (reg(args[0]) << 10) | labels[args[1]]
    if mn == 'ret':
        return (3 << 18) | (2 << 15) | (reg(args[0]) << 10)
    if mn == 'loop':
        return (3 << 18) | (3 << 15) | labels[args[0]]
    if mn in MISC:
        t = int(args[0]) if mn == 'setop' else 0
        return (3 << 18) | (4 << 15) | (t << 4) | MISC[mn]
    if mn in ('fset', 'fclr'):
        return (3 << 18) | (4 << 15) | ((mn == 'fset') << 7) | (FLAG[args[0]] << 4) | 7
    raise ValueError(mn)


print('\t// %d instructions of 1,024' % len(stmts))
for i, r in enumerate(REGS):
    print('\tlocalparam logic [4:0] R_%s = 5\'d%d;' % (r, i))
print('\t(* ramstyle = "M10K" *) logic [19:0] uc [0:1023];')
print('\tinitial begin')
print("\t\tfor (int r = 0; r < 1024; r++) uc[r] = 20'h00000;")
for n, (lab, mn, args, c) in enumerate(stmts):
    txt = ('%s: ' % lab if lab else '') + mn + (' ' + ', '.join(args) if args else '')
    print("\t\tuc[%d] = 20'h%05x;    // %s%s" % (n, enc(mn, args), txt, ('    (' + c + ')') if c else ''))
print('\tend')
print('\t(* ramstyle = "M10K, no_rw_check" *) logic [7:0] dm [0:1023];')
print('\tinitial begin')
print("\t\tfor (int r = 0; r < 1024; r++) dm[r] = 8'h00;")
for a, b in RAMINIT.items():
    for i in range(0, len(b), 8):
        print('\t\t' + ' '.join("dm[%d] = 8'h%02x;" % (a + j, b[j]) for j in range(i, min(i + 8, len(b)))))
print('\tend')
