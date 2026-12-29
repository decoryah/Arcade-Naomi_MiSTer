// aw2d_tex.sv: texture unit of the 2D tile renderer. One pixel a clock, point sampled or bilinear filtered, with
// the texture memory's delay hidden behind a queue of pixels.
//
// Texels come out of an 8 MB texture memory through a direct-mapped cache of 1024 lines of 32 bytes. The unit has
// two halves with a queue between them:
//   front  takes a pixel from the walker and wraps its coordinates (F0), works out the addresses of its four
//          texels, puts the pixel in the queue, and asks for each cache line the cache neither holds nor is waiting
//          for, one a clock (the walker waits when a pixel needs more than one);
//   back   takes pixels out of the queue in order, reads the cache, and hands the colour on. It keeps each of the
//          pixel's texels as soon as its line is there and waits for the others, asking for a line itself if nobody
//          has (a line that was pushed out again). Two texels whose lines share a cache place push each other out:
//          each is kept while its line is there, so the pixel does not wait for both at once.
// So the walker keeps going while lines are on their way, several at a time: the memory answers requests in the
// order they were made.
//
// Bilinear filtering takes the four texels around the sample point, (u0, v0), (u1, v0), (u0, v1), (u1, v1), and
// weighs them by the fractions of u and v (8 bits each). The walker's coordinates are already half a texel back
// (the list builder does that), so u0 is the integer part and the fraction is the weight of u1. A pixel that is
// point sampled, or whose fraction is zero, uses texel 0 alone (u1 = u0), so the other three cost nothing.
// The cache is four lanes, each holding 16 bits of every 64-bit word. In a twiddled texture the four texels of a
// footprint always lie in different lanes, or share a lane's word, so they are read in one clock. In a texture in
// scan order, texels one line apart need one lane at two words: such a pixel takes a clock more.
//
// A VQ texture's codebook (256 entries of four texels, 2 KB) is not cached by lines: the last sixteen codebooks used
// are kept whole in their own memory, again in four lanes, one for each texel of an entry. The core says which
// codebook the primitive about to be drawn needs (cb_need) and waits for cb_ready; it can also name the next
// primitive's (cb_hint), which is then loaded meanwhile.
//
// Formats: ARGB1555, RGB565, ARGB4444, 4- and 8-bit palette indices, each plain or VQ compressed; twiddled or in
// scan order, and stride textures (scan order, TCW bit 25: a line is TEXT_CONTROL's stride x 32 texels long, not the
// width; 2026-12-05, Virtua Tennis's full-screen 640 x 480 textures, read 1024 texels a line: a band of garbage over
// the screen's lower part); YUV422 (2026-12-06, the NAOMI's MPEG Sofdec movies: the YUV converter's pictures, drawn
// as stride textures), twiddled or in scan order, as Flycast decodes it (below). Not here: mip levels (the base level
// only), YUV422 with VQ (drawn as ARGB4444, as before) and bump maps.
//
// YUV422: two texels side by side, u and u ^ 1 (u even), share their colour. Each texel's 16 bits hold its own Y (high
// byte) and one of the pair's U (the even texel's low byte) and V (the odd one's). The pair always lies in one 64-bit
// word: in scan order in lanes {L[1], 0} and {L[1], 1} (L: a texel's lane), twiddled in {0, L[0]} and {1, L[0]}. So for
// such a texture a lane is read for the first texel whose pair holds that lane, and the two lanes of a pair are always
// read at one word: a texel is there when its own lane is. B2 takes the texel's Y and U (its low byte from the pair's U
// lane) and V; then per texel, as Flycast's YUV422(), with C's division (to zero) and each channel clamped to 0..255:
//   R = Y + 11 v / 8,   G = Y - (11 u + 22 v) / 32,   B = Y + 110 u / 64,   alpha 255   (u = U - 128, v = V - 128)
// B3 multiplies (DSP blocks: -11 u, -11 v, 110 u, three 9 x 9 a texel), B4 adds and clamps, B5 takes the colour as it is.
//
// The primitive's texture settings (c_*) must not change while one of its pixels is inside (busy).
//
// Back stages (a register at the end of each):
//   B1 the pixel out of the queue      B2 cache read, hit test; the texels, or for VQ the codes
//   B3 codebook read; YUV products     B4 the texels; palette addresses; YUV sums
//   B5 palette read                    B6 expand to ARGB8888
//   B7 filter across u                 B8 filter across v
module aw2d_tex #(
    parameter SBW = 42,             // bits carried beside every pixel
    parameter QB  = 6,              // the queue holds 2 ** QB pixels
    parameter TB  = 23              // texture memory's byte address bits: 23 (8 MB), 24 for the NAOMI's 16 MB
) (
    input             clk,
    input             rst,
    input             flush,        // one clock, while idle: forget every cached line and codebook
    // front
    output            i_ready,      // the walker advances
    input             i_valid,      // a pixel enters (taken when i_ready)
    input             i_tex,        // it is textured
    input      [23:0] i_u,          // texel coordinates, signed, 8 fraction bits
    input      [23:0] i_v,
    input   [SBW-1:0] i_sb,
    // the primitive's texture
    input      [20:0] c_addr,       // texture address in units of 8 bytes
    input             c_half,       // and 4 bytes more (a mipmapped 4-bit palette texture's largest level: aw2d_lb.sv)
    input       [2:0] c_fmt,        // 0 ARGB1555, 1 RGB565, 2 ARGB4444, 3 YUV422, 5 palette 4 bits, 6 palette 8 bits
    input             c_vq,
    input             c_vqmip,      // VQ and mipmapped: the largest level's codes follow the smaller levels'
    input             c_twid,
    input             c_stride,     // a stride texture (in scan order, not VQ): a line is c_tstride x 32 texels
    input       [4:0] c_tstride,    // TEXT_CONTROL's stride
    input       [2:0] c_su,         // width  = 8 << c_su
    input       [2:0] c_sv,         // height = 8 << c_sv
    input             c_clampu,
    input             c_clampv,
    input             c_flipu,
    input             c_flipv,
    input       [5:0] c_palsel,
    input             c_bilu,       // filtering across u
    input             c_bilv,       // filtering across v
    input             c_fill,       // a texel with alpha 0 takes the colour of its partner across v
    // codebooks
    input             cb_need,      // the primitive at c_addr is VQ and about to be drawn (held until cb_ready)
    output            cb_ready,     // its codebook is loaded
    input             cb_hint,      // the next primitive is VQ: load its codebook meanwhile
    input      [20:0] cb_hint_addr,
    // back
    input             hold,         // the back holds its pixel (the core's tile buffer: a write to its place is owed)
    output            o_en,         // the stages that follow advance (the last pixel out of the unit moves on)
    output            o_en_lo,      // the stages after the core's tile buffer read advance (with hold: a bubble in)
    output            o_valid,
    output reg [31:0] o_argb,       // white for a pixel without texture
    output  [SBW-1:0] o_sb,
    output            busy,         // a pixel is inside
    output            fetching,     // a line or a codebook is on its way
    input       [1:0] pal_ctrl,     // palette entry format: 0 ARGB1555, 1 RGB565, 2 ARGB4444, 3 ARGB8888
    input             pal_we,
    input       [9:0] pal_waddr,
    input      [31:0] pal_wdata,
    output            tx_req,       // read tx_beats words of 64 bits from word tx_addr: held until tx_ack. Requests
    output   [TB-4:0] tx_addr,      // may overlap.
    output      [8:0] tx_beats,     // 4 (a cache line) or 256 (a codebook)
    input             tx_ack,
    input             tx_valid,     // the words, in the order of the requests
    input      [63:0] tx_data
);
    genvar gj;


    // ---------------------------------------------------------------- address
    // (c >= the size, a power of two 8 << s: a bit set at s + 3 or above, an OR from the top and an 8-way choice, not
    // a 15-bit compare; 2026-12-25, room, the Atomiswave's 948a47d)
    function automatic [9:0] wrap(input [15:0] c, input [2:0] s, input clamp, input flip);
        reg [10:0] size;
        reg [9:0]  mask, t;
        reg [14:0] sor;
        begin
            size = 11'd8 << s;
            mask = size[9:0] - 10'd1;
            sor[14] = c[14];
            for (int k = 13; k >= 0; k--) sor[k] = sor[k + 1] | c[k];
            if (clamp) begin
                if (c[15])                        t = 10'd0;
                else if (sor[{1'b0, s} + 4'd3])   t = mask;
                else                              t = c[9:0];
            end else begin
                t = c[9:0] & mask;
                if (flip && c[s + 3]) t = ~c[9:0] & mask;
            end
            wrap = t;
        end
    endfunction

    // Twiddled index: the bits of u and v interleaved (v in the even places) up to the smaller size; the larger
    // coordinate's remaining bits follow above. A VQ code's index is the twiddled index of its texels / 4.
    // It is made as the OR of u's bits in their places and v's in theirs (no place takes both: above the smaller size
    // only the larger coordinate's bits go), so the four texels share two of each, u0 and u1, v0 and v1 (2026-12-25,
    // room, the Atomiswave's df2004c: were four whole interleavings of u and v)
    function automatic [19:0] twu(input [9:0] u, input [3:0] nu, input [3:0] nv);
        reg [19:0] r;
        reg [3:0]  m;
        integer k;
        begin
            r = 20'd0;
            m = (nu < nv) ? nu : nv;
            for (k = 0; k < 10; k = k + 1) begin
                if (k < m)       r[2 * k + 1] = u[k];
                else if (k < nu) r[m + k] = u[k];
            end
            twu = r;
        end
    endfunction
    function automatic [19:0] twv(input [9:0] v, input [3:0] nu, input [3:0] nv);
        reg [19:0] r;
        reg [3:0]  m;
        integer k;
        begin
            r = 20'd0;
            m = (nu < nv) ? nu : nv;
            for (k = 0; k < 10; k = k + 1) begin
                if (k < m)       r[2 * k] = v[k];
                else if (k < nv) r[m + k] = v[k];
            end
            twv = r;
        end
    endfunction

    // F0: the walker's pixel, its four texels' coordinates wrapped
    wire  [7:0] fu_w = c_bilu ? i_u[7:0] : 8'd0;
    wire  [7:0] fv_w = c_bilv ? i_v[7:0] : 8'd0;
    wire [15:0] iu0  = i_u[23:8];
    wire [15:0] iv0  = i_v[23:8];
    wire [15:0] iu1  = (fu_w != 8'd0) ? iu0 + 16'd1 : iu0;
    wire [15:0] iv1  = (fv_w != 8'd0) ? iv0 + 16'd1 : iv0;
    wire  [9:0] tv0_w = wrap(iv0, c_sv, c_clampv, c_flipv);
    wire  [9:0] tv1_w = wrap(iv1, c_sv, c_clampv, c_flipv);
    reg         f0_v, f0_tex;
    reg   [7:0] fu, fv;
    reg   [9:0] tu0, tu1, tv0, tv1;
    reg  [14:0] sv0, sv1;           // a stride texture's rows v0 and v1 x the stride (in 32 texels)
    reg [SBW-1:0] f0_sb;
    always_ff @(posedge clk) begin
        if (i_ready) begin
            f0_tex <= i_tex; f0_sb <= i_sb; fu <= fu_w; fv <= fv_w;
            tu0 <= wrap(iu0, c_su, c_clampu, c_flipu);
            tu1 <= wrap(iu1, c_su, c_clampu, c_flipu);
            tv0 <= tv0_w;
            tv1 <= tv1_w;
            sv0 <= tv0_w * c_tstride;
            sv1 <= tv1_w * c_tstride;
        end
        if (rst) f0_v <= 1'b0;
        else if (i_ready) f0_v <= i_valid;
    end
    // F1: the addresses
    wire  [3:0] nu   = {1'b0, c_su} + 4'd3;
    wire  [3:0] nv   = {1'b0, c_sv} + 4'd3;
    wire        pal4 = c_fmt == 3'd5;
    wire        pal8 = c_fmt == 3'd6;
    // registered (used from B1 on only: the settings are in place well before a primitive's first pixel gets there, as
    // for fmt5 below), so the format is not part of the lanes' address
    reg         yuv;                                // YUV422 (with VQ: not here)
    reg         yuvs;                               // in scan order: a texel's pair is the next lane (lane ^ 1)
    reg         yuvt;                               // twiddled: the lane two over (lane ^ 2)
    always_ff @(posedge clk) begin
        yuv  <= c_fmt == 3'd3 && !c_vq;
        yuvs <= c_fmt == 3'd3 && !c_vq && !c_twid;
        yuvt <= c_fmt == 3'd3 && !c_vq && c_twid;
    end
    wire [TB-1:0] base = {c_addr[TB-4:0], c_half, 2'd0};
    // a VQ texture's codes: after its codebook (2 KB), and in a mipmapped one after the smaller levels' (1x1, 2x2, 4x4
    // ... texels; MAME's offsets in bytes); a constant for the primitive
    reg  [16:0] vq_lv;
    always @(*) begin
        case (c_su)
            3'd0: vq_lv = 17'h00006; 3'd1: vq_lv = 17'h00016; 3'd2: vq_lv = 17'h00056; 3'd3: vq_lv = 17'h00156;
            3'd4: vq_lv = 17'h00556; 3'd5: vq_lv = 17'h01556; 3'd6: vq_lv = 17'h05556; default: vq_lv = 17'h15556;
        endcase
        if (!c_vqmip) vq_lv = 17'd0;
    end
    wire [TB-1:0] vq_ofs = TB'(2048) + TB'(vq_lv);
    // texel j = (u0 or u1 by bit 0, v0 or v1 by bit 1): byte address of the texel or of its VQ code, nibble, place
    // in the VQ entry
    wire [TB-1:0] a0 [0:3];
    wire  [3:0] nib0;
    wire  [7:0] quad0;
    wire [19:0] twu0 = twu(tu0, nu, nv), twu1 = twu(tu1, nu, nv);
    wire [19:0] twv0 = twv(tv0, nu, nv), twv1 = twv(tv1, nu, nv);
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_addr
        wire  [9:0] u   = (gj & 1) ? tu1 : tu0;
        wire  [9:0] v   = (gj & 2) ? tv1 : tv0;
        wire [19:0] itw = ((gj & 1) ? twu1 : twu0) | ((gj & 2) ? twv1 : twv0);
        wire [19:0] ilin = c_stride ? {((gj & 2) ? sv1 : sv0), 5'd0} + {10'd0, u} : ({10'd0, v} << nu) | {10'd0, u};
        wire [19:0] ix  = c_twid ? itw : ilin;
        wire [TB-1:0] off = c_vq ? vq_ofs + TB'(itw[19:2]) :
                          pal4 ? {4'd0, ix[19:1]} :
                          pal8 ? {3'd0, ix} : {2'd0, ix, 1'b0};
        assign a0[gj] = base + off;
        assign nib0[gj] = ix[0];
        assign quad0[2 * gj +: 2] = {u[0], v[0]};
    end endgenerate

    // ---------------------------------------------------------------- the cache's tags and the fetches
    // A tag entry is {valid, pending, tag[7:0]}: pending from the moment the line is asked for until its last beat.
    // Eight copies, four for the front and four for the back (one per texel), written together.
    reg         clr;                // sweeping the tags
    reg   [9:0] clr_i;
    reg         clr_end;            // its last clock (one past index 1023: the writes land a clock late, below)

    // what was asked for, oldest first, {codebook, word address}: [rq_rp, rq_tp) is requested from the memory,
    // [rq_tp, rq_wp) not yet
    reg  [TB-3:0] rq [0:7];
    reg   [3:0] rq_wp, rq_tp, rq_rp;
    reg   [7:0] beat;
    wire        rq_full    = rq_wp - rq_rp == 4'd8;
    wire [TB-3:0] fl       = rq[rq_rp[2:0]];    // what is arriving now
    wire        fl_cb      = fl[TB-3];
    wire [TB-6:0] fl_line  = fl[TB-4:2];
    wire        fill_first = tx_valid && !fl_cb && beat[1:0] == 2'd0;
    wire        fill_done  = tx_valid && !fl_cb && beat[1:0] == 2'd3;
    wire        cb_last    = tx_valid && fl_cb && beat == 8'd255;
    wire        can_alloc  = !rq_full && !fill_first && !fill_done && !clr;
    // rq_tp != rq_wp, kept in a register at the same clock (2026-12-19): the compare stood before the memory arbiter on
    // the way to every master's busy (rq_wp -> nv_dirty, the worst path of build fw11, -0.53 ns)
    reg         tx_ne;
    assign      tx_req     = tx_ne;
    assign      tx_addr    = rq[rq_tp[2:0]][TB-4:0];
    assign      tx_beats   = rq[rq_tp[2:0]][TB-3] ? 9'd256 : 9'd4;
    assign      fetching   = rq_wp != rq_rp;

    wire        d_req;              // the back asks for a line
    wire [TB-6:0] d_line;
    wire        f_miss;             // the front asks for a line
    wire [TB-6:0] f_line;
    wire        cb_start;           // a codebook is to be loaded
    wire [20:0] w_addr;
    // One request a clock: the back's line first, then the front's, then a codebook. The codebook comes last so that
    // its lookup (sixteen tag compares) is not on the path of the line requests or of the walker's i_ready.
    wire        d_grant  = d_req && can_alloc;
    wire        f_grant  = f_miss && can_alloc && !d_req;
    wire        alloc    = d_grant || f_grant;
    wire        cb_grant = cb_start && !rq_full && !alloc;
    wire [TB-6:0] al     = d_req ? d_line : f_line;
    // tx_ne's two next values, with the memory's answer (tx_ack, late: every master's request and the arbiter's choice)
    // only picking one of them (2026-12-20): shared with rq_tp's step it stood two steps further from the register, the
    // only miss of build pt11 (-0.084 ns; from the cartridge's DMA state -0.044 ns)
    (* keep *) wire tx_stay = alloc || cb_grant || tx_ne;                      // no request taken
    (* keep *) wire tx_more = alloc || cb_grant || rq_tp + 4'd1 != rq_wp;      // one taken

    // A line's first beat marks its place in the cache as pending for it again, and its last beat as valid. A line
    // asked for and then pushed out by a later request for the same place still arrives: between its last beat and
    // the later line's first beat the place holds it whole, and whoever waits for it reads it in that time.
    wire        tw      = clr || fill_first || fill_done || alloc;
    wire  [9:0] tw_addr = clr ? clr_i : (fill_first || fill_done) ? fl_line[9:0] : al[9:0];
    wire [TB-14:0] tw_data = clr ? '0 : fill_done ? {2'b10, fl_line[TB-6:10]} : fill_first ? {2'b01, fl_line[TB-6:10]}
                                                                             : {2'b01, al[TB-6:10]};
    // The tags' writes and the lanes' writes a clock late, together (2026-12-17): the line the front asks for came out
    // of the lane compares and the four-way choice straight into eight tag memories' data inputs, the system clock's
    // worst path in la3 (-0.295 ns; ky14, kw3 too). Late together, a place's tag and its words change in the same
    // clock as before against each other (a line's first beat over the words of the line it held whole); the waits
    // that cover a tag not yet readable are a clock longer: the back's after its request (d_hold), the front's bypass
    // (last_line, a second one), and the sweep's end (clr_end).
    reg         tw_q;
    reg   [9:0] tw_aq;
    reg [TB-14:0] tw_dq;
    reg         lw_q;
    reg  [11:0] lw_aq;
    reg  [63:0] lw_dq;
    always_ff @(posedge clk) begin
        tw_q <= tw; tw_aq <= tw_addr; tw_dq <= tw_data;
        lw_q <= tx_valid && !fl_cb; lw_aq <= {fl_line[9:0], beat[1:0]}; lw_dq <= tx_data;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            clr <= 1'b1; clr_i <= 10'd0; clr_end <= 1'b0; rq_wp <= 4'd0; rq_tp <= 4'd0; rq_rp <= 4'd0; beat <= 8'd0;
            tx_ne <= 1'b0;
        end else begin
            if (flush) begin clr <= 1'b1; clr_i <= 10'd0; clr_end <= 1'b0; end
            else if (clr) begin
                clr_i <= clr_i + 10'd1;
                if (clr_i == 10'd1023) clr_end <= 1'b1;
                if (clr_end) begin clr <= 1'b0; clr_end <= 1'b0; end
            end
            if (alloc)         begin rq[rq_wp[2:0]] <= {1'b0, al, 2'b00};    rq_wp <= rq_wp + 4'd1; end
            else if (cb_grant) begin rq[rq_wp[2:0]] <= {1'b1, w_addr[TB-4:0]}; rq_wp <= rq_wp + 4'd1; end
            if (tx_req && tx_ack) rq_tp <= rq_tp + 4'd1;
            tx_ne <= tx_ack ? tx_more : tx_stay;    // (tx_ack only with tx_req)
            if (tx_valid) begin
                beat <= beat + 8'd1;
                if (fill_done || cb_last) begin beat <= 8'd0; rq_rp <= rq_rp + 4'd1; end
            end
        end
    end

    // ---------------------------------------------------------------- codebooks
    // Sixteen whole codebooks, the one loaded longest ago replaced first (never the one of the primitive being drawn).
    reg  [20:0] cb_tag [0:15];
    reg  [15:0] cb_ok;
    reg         cb_loading;
    reg   [3:0] cb_next, cb_cur, cb_ld;
    assign      w_addr = cb_need ? c_addr : cb_hint_addr;
    reg         w_hit;
    reg   [3:0] w_slot;
    always_comb begin
        w_hit  = 1'b0;
        w_slot = 4'd0;
        for (int i = 0; i < 16; i = i + 1)
            if (cb_ok[i] && cb_tag[i] == w_addr) begin w_hit = 1'b1; w_slot = i[3:0]; end
    end
    // cb_ready registered (2026-12-17, off the walker's settle: cb_need_q, the address choice, sixteen tag compares
    // and then the walker's step enables were build lc3's miss of the system clock, -0.027 ns): cb_need rises in the
    // settle's second clock and is read in its third, so a loaded codebook costs no clock; one that had to be loaded
    // costs one. The slot it names stays loaded meanwhile: a load starts only on a miss of the address compared,
    // which is the primitive's while cb_need is up.
    wire        w_rdy    = cb_need && w_hit;
    reg         cb_rdy_q;
    assign      cb_ready = cb_rdy_q;
    assign      cb_start = (cb_need || cb_hint) && !w_hit && !cb_loading && !clr;
    wire  [3:0] victim   = cb_next == cb_cur ? cb_next + 4'd1 : cb_next;
    always_ff @(posedge clk) begin
        cb_rdy_q <= w_rdy;
        if (rst || flush) begin
            cb_ok <= 16'd0; cb_loading <= 1'b0; cb_next <= 4'd0; cb_cur <= 4'd0; cb_rdy_q <= 1'b0;
        end else begin
            if (cb_grant) begin
                cb_tag[victim] <= w_addr; cb_ok[victim] <= 1'b0; cb_ld <= victim; cb_loading <= 1'b1;
                cb_next <= victim + 4'd1;
            end
            if (cb_last) begin cb_ok[cb_ld] <= 1'b1; cb_loading <= 1'b0; end
            if (w_rdy) cb_cur <= w_slot;
        end
    end

    // ---------------------------------------------------------------- front and the queue
    // a queue entry: {textured, fu, fv, quad[3:0], nib[3:0], address[3:0], side band}
    localparam QW = SBW + 4 * TB + 29;
    reg  [QW-1:0] q [0:(1 << QB) - 1];
    reg    [QB:0] q_wp, q_rp;
    wire   [QB:0] q_n     = q_wp - q_rp;
    wire          q_full  = q_n >= (1 << QB) - 2;
    wire          q_empty = q_n == 0;
    reg           f_v;              // f_a holds a textured pixel's addresses
    reg  [TB-1:0] f_a [0:3];
    reg     [3:0] f_done;           // its lines asked for already
    reg           last_v;           // the line the front asked for last: its tag may not be written yet
    reg  [TB-6:0] last_line;
    reg           last2_v;          // and the one before it (the tags' writes are a clock late)
    reg  [TB-6:0] last2_line;
    wire [TB-14:0] ftq [0:3];
    wire    [3:0] f_have, f_dup;
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_ftag
        reg [TB-14:0] mem [0:1023];
        reg [TB-14:0] q;
        always_ff @(posedge clk) begin
            if (tw_q) mem[tw_aq] <= tw_dq;
            if (i_ready) q <= mem[a0[gj][14:5]];
        end
        assign ftq[gj] = q;
        assign f_have[gj] = (ftq[gj][TB-16:0] == f_a[gj][TB-1:15] && (ftq[gj][TB-14] || ftq[gj][TB-15])) ||
                            (last_v && last_line == f_a[gj][TB-1:5]) || (last2_v && last2_line == f_a[gj][TB-1:5]);
    end endgenerate
    assign f_dup[0] = 1'b0;
    assign f_dup[1] = f_a[1][TB-1:5] == f_a[0][TB-1:5];
    assign f_dup[2] = f_a[2][TB-1:5] == f_a[0][TB-1:5] || f_a[2][TB-1:5] == f_a[1][TB-1:5];
    assign f_dup[3] = f_a[3][TB-1:5] == f_a[0][TB-1:5] || f_a[3][TB-1:5] == f_a[1][TB-1:5] || f_a[3][TB-1:5] == f_a[2][TB-1:5];
    wire    [3:0] f_m     = {4{f_v}} & ~f_have & ~f_dup & ~f_done;      // lines still to ask for
    wire    [3:0] f_first = f_m & (~f_m + 4'd1);
    assign        f_line  = f_first[0] ? f_a[0][TB-1:5] : f_first[1] ? f_a[1][TB-1:5] :
                            f_first[2] ? f_a[2][TB-1:5] : f_a[3][TB-1:5];
    assign        f_miss  = f_m != 4'd0;
    assign        i_ready = !q_full && !clr && (!f_miss || (f_grant && (f_m & ~f_first) == 4'd0));

    always_ff @(posedge clk) begin
        if (i_ready) begin
            f_v <= f0_v && f0_tex;
            for (int i = 0; i < 4; i = i + 1) f_a[i] <= a0[i];
            if (f0_v) q[q_wp[QB-1:0]] <= {f0_tex, fu, fv, quad0, nib0, a0[3], a0[2], a0[1], a0[0], f0_sb};
        end
        if (rst) begin q_wp <= '0; f_v <= 1'b0; last_v <= 1'b0; last2_v <= 1'b0; f_done <= 4'd0; end
        else begin
            if (i_ready && f0_v) q_wp <= q_wp + 1'b1;
            if (i_ready) f_done <= 4'd0;
            else if (f_grant) f_done <= f_done | f_first;
            if (f_grant) begin last_v <= 1'b1; last_line <= f_line; last2_v <= last_v; last2_line <= last_line; end
            if (d_grant || flush) begin last_v <= 1'b0; last2_v <= 1'b0; end
        end
    end

    // ---------------------------------------------------------------- back
    reg  [QW-1:0] q1;
    reg         v1, v2, v3, v4, v5, v6, v7, v8;
    reg         t2, t3, t4, t5;                     // textured
    reg   [3:0] got;                                // B2: texels kept
    reg  [15:0] gv [0:3];                           // and their lane words
    reg   [7:0] gp [0:3];                           // and V (YUV422)
    reg   [3:0] lam;                                // at the last edge its lane was read at the texel's word
    reg   [3:0] eq2 [0:3];                          // B2's texels with the same word address, pair by pair
    reg  [TB-1:0] a2 [0:3];
    reg   [3:0] nib2, nib3, nib4;
    reg   [7:0] quad2, quad3, quad4;
    reg   [7:0] fu2, fu3, fu4, fu5, fu6, fv2, fv3, fv4, fv5, fv6, fv7;
    reg   [8:0] fvc7;                               // 256 - fv7
    reg  [15:0] d3 [0:3], d4 [0:3], d5 [0:3];      // texels or palette indices (YUV422: {Y, U - 128}, then {R, G})
    reg   [7:0] e3 [0:3];                           // YUV422: V - 128
    reg   [7:0] f5 [0:3];                           // YUV422: B
    reg         yg4 [0:3], yv4 [0:3];               // YUV422: 11 u + 22 v >= 0 (G's rounding); v < 0 (R's)
    reg  signed [11:0] yna4 [0:3], ynb4 [0:3];      // YUV422: -11 u, -11 v
    reg  signed [14:0] ync4 [0:3];                  //         110 u
    reg  [11:0] cba [0:3];                          // the codebook lanes' addresses
    reg  [31:0] c6 [0:3];
    reg  [15:0] h0 [0:3], h1 [0:3];                 // per channel, filtered across u: row 0, row 1
    // the side band from B2 to B7 in block RAM, not in registers (2026-12-17, room, the Atomiswave's 2932801: about 490
    // registers): a ring of eight written with q1's side band at every step (as sb2 was) and read five steps behind
    // it, so that sb8 takes what sb7 would have held
    (* ramstyle = "M10K, no_rw_check" *) reg [SBW-1:0] sbm [0:7];
    reg  [SBW-1:0] sbq, sb8;
    reg      [2:0] sb_wp = 3'd0;
    always_ff @(posedge clk) if (!rst && ben) begin
        sbm[sb_wp] <= q1[SBW-1:0];
        sbq <= sbm[sb_wp + 3'd3];
        sb_wp <= sb_wp + 3'd1;
    end
    wire [TB-1:0] a1 [0:3];
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_a1
        assign a1[gj] = q1[SBW + TB * gj +: TB];
    end endgenerate

    // the tags of the four texels' lines, and the hit test: a texel is there when its line is and its lane was read
    // at its word (YUV422: its pair's other lane always with it)
    wire  [9:0] ta [0:3];
    wire  [3:0] a_hit, a_pnd, avail;
    wire  [3:0] have   = got | avail;
    wire        a_miss = v2 && t2 && have != 4'hf;
    wire        ben_lo = !a_miss && !clr;
    wire        ben    = ben_lo && !hold;
    reg   [1:0] d_hold;             // a request just granted: its tag is not readable yet
    wire  [3:0] dm     = {4{v2 && t2}} & ~got & ~a_hit & ~a_pnd;
    assign      d_req  = d_hold == 2'd0 && !clr && dm != 4'd0;
    assign      d_line = dm[0] ? a2[0][TB-1:5] : dm[1] ? a2[1][TB-1:5] : dm[2] ? a2[2][TB-1:5] : a2[3][TB-1:5];
    assign      o_en   = ben;
    assign      o_en_lo = ben_lo;
    assign      o_valid = v8;
    assign      o_sb   = sb8;
    assign      busy   = f0_v || !q_empty || v1 || v2 || v3 || v4 || v5 || v6 || v7 || v8;

    // What is read: the pixel coming into B2, or while B2 waits, the one in B2. A lane is read at the word of the
    // first texel that still needs it (YUV422: the first whose pair holds it, so a pair's two lanes go together).
    // Both pixels' lane addresses are made side by side (the one coming in, every texel; the one in B2, the texels it
    // still needs) and the stall (src2) picks between them at the lanes' address: it no longer comes before the
    // texel-to-lane choice (the system clock's tightest path ran ben -> src2 -> that choice -> the lanes' address)
    wire        src2 = !ben;
    reg  [11:0] la [0:3];           // lane addresses
    reg  [11:0] la1 [0:3], la2 [0:3];
    reg  [TB-1:0] as_ [0:3];
    // lane i is one a texel in lane l needs: its own, or for YUV422 its pair's
    function automatic lane_in(input [1:0] l, input [1:0] i, input ys, input yt);
        lane_in = (ys || l[0] == i[0]) && (yt || l[1] == i[1]);
    endfunction
    always_comb begin
        for (int i = 0; i < 4; i = i + 1) as_[i] = src2 ? a2[i] : a1[i];
        for (int i = 0; i < 4; i = i + 1) begin
            la1[i] = a1[0][14:3];
            la2[i] = a2[0][14:3];
            for (int j = 3; j >= 0; j = j - 1) begin
                if (lane_in(a1[j][2:1], i[1:0], yuvs, yuvt)) la1[i] = a1[j][14:3];
                if (!have[j] && lane_in(a2[j][2:1], i[1:0], yuvs, yuvt)) la2[i] = a2[j][14:3];
            end
            la[i] = src2 ? la2[i] : la1[i];
        end
    end
    // Whether a lane is read at a texel's word, known at the read (2026-12-19): the read address was registered and
    // compared a clock later (four lanes' choice and twelve bits) on the way to the stall and every register it holds
    // (laq -> avail -> ben, build fw11, -0.19 ns). The lane takes the word of the first texel that asks for it, so a
    // texel's is the one read when the two have the same word address: the pairs are compared in B1 and go to B2 with
    // the pixel, and the first texel's choice picks one.
    wire  [3:0] eq1 [0:3];
    reg   [3:0] m1, m2;
    genvar gk;
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_eq1
        assign eq1[gj][gj] = 1'b1;
        for (gk = gj + 1; gk < 4; gk = gk + 1) begin : g_k
            assign eq1[gj][gk] = a1[gj][14:3] == a1[gk][14:3];
            assign eq1[gk][gj] = eq1[gj][gk];
        end
    end endgenerate
    always_comb
        for (int i = 0; i < 4; i = i + 1) begin
            m1[i] = eq1[0][i];
            m2[i] = eq2[0][i];
            for (int j = 3; j >= 0; j = j - 1) begin
                if (lane_in(a1[j][2:1], a1[i][2:1], yuvs, yuvt)) m1[i] = eq1[j][i];
                if (!have[j] && lane_in(a2[j][2:1], a2[i][2:1], yuvs, yuvt)) m2[i] = eq2[j][i];
            end
        end
    always_ff @(posedge clk) lam <= src2 ? m2 : m1;

    wire [63:0] lq;                 // the four lanes, read
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_lane
        reg [15:0] mem [0:4095];
        reg [15:0] q;
        always_ff @(posedge clk) begin
            if (lw_q) mem[lw_aq] <= lw_dq[16 * gj +: 16];
            q <= mem[la[gj]];
        end
        assign lq[16 * gj +: 16] = q;
    end endgenerate
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_btag
        reg [TB-14:0] mem [0:1023];
        reg [TB-14:0] q;
        always_ff @(posedge clk) begin
            if (tw_q) mem[tw_aq] <= tw_dq;
            q <= mem[as_[gj][14:5]];
        end
        assign ta[gj]    = q[9:0];
        assign a_hit[gj] = q[TB-14] && q[TB-16:0] == a2[gj][TB-1:15];
        assign a_pnd[gj] = q[TB-15] && q[TB-16:0] == a2[gj][TB-1:15];
        assign avail[gj] = a_hit[gj] && lam[gj];
    end endgenerate

    // the texels (or VQ codes): kept, or out of their lanes now. YUV422: the low byte from the pair's U lane (so a
    // texel reads {Y, U}), and V from its V lane beside it
    wire [15:0] wl [0:3];
    wire [15:0] wa [0:3];
    wire  [7:0] ba [0:3];
    wire  [7:0] wv [0:3], wva [0:3];
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_tx
        wire  [1:0] l  = a2[gj][2:1];
        wire  [1:0] lu = yuvs ? {l[1], 1'b0} : yuvt ? {1'b0, l[0]} : l;
        wire  [1:0] lv = yuvs ? {l[1], 1'b1} : {1'b1, l[0]};
        assign wl[gj]  = {lq[{l, 4'd8} +: 8], lq[{lu, 4'd0} +: 8]};
        assign wv[gj]  = lq[{lv, 4'd0} +: 8];
        assign wa[gj]  = got[gj] ? gv[gj] : wl[gj];
        assign wva[gj] = got[gj] ? gp[gj] : wv[gj];
        assign ba[gj]  = a2[gj][0] ? wa[gj][15:8] : wa[gj][7:0];
    end endgenerate
    // for the bench: pixels that took more than a clock in B2 with all their lines there (lanes shared at two words)
    wire        clash = v2 && t2 && a_hit == 4'hf && avail != 4'hf && got == 4'd0;

    // codebooks in four lanes: lane m holds texel m of every entry; it is read for the first texel in that place
    reg   [7:0] cbc [0:3];
    always_comb begin
        for (int i = 0; i < 4; i = i + 1) begin
            cbc[i] = ba[0];
            for (int j = 3; j >= 0; j = j - 1)
                if (quad2[2 * j +: 2] == i[1:0]) cbc[i] = ba[j];
        end
    end
    wire [63:0] cq;
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_cb
        reg [15:0] mem [0:4095];
        reg [15:0] q;
        always_ff @(posedge clk) begin
            if (tx_valid && fl_cb) mem[{cb_ld, beat}] <= tx_data[16 * gj +: 16];
            if (ben) q <= mem[cba[gj]];
        end
        assign cq[16 * gj +: 16] = q;
    end endgenerate

    function automatic [31:0] expand(input [15:0] t, input [1:0] f);
        begin
            case (f)
                2'd0:    expand = {{8{t[15]}}, t[14:10], t[14:12], t[9:5], t[9:7], t[4:0], t[4:2]};
                2'd1:    expand = {8'hff, t[15:11], t[15:13], t[10:5], t[10:9], t[4:0], t[4:2]};
                default: expand = {t[15:12], t[15:12], t[11:8], t[11:8], t[7:4], t[7:4], t[3:0], t[3:0]};
            endcase
        end
    endfunction

    // the palette, four copies; the address is made in B4 so that the entry is there in B6
    wire        ispal = pal4 || pal8;
    wire [15:0] t4d [0:3];
    wire [31:0] pq_x [0:3];
    // the format registered here (2026-12-19; pal_ctrl_r -> c6, build fw11, -0.52 ns): it changes only as the palette's
    // copy ends, and drawing starts after that
    reg   [1:0] pctl5;
    always_ff @(posedge clk) pctl5 <= pal_ctrl;
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_pal
        assign t4d[gj] = c_vq ? cq[{quad4[2 * gj +: 2], 4'd0} +: 16] : d4[gj];
        wire  [3:0] t4n = nib4[gj] ? t4d[gj][7:4] : t4d[gj][3:0];
        wire  [9:0] ra  = pal4 ? {c_palsel, t4n} : {c_palsel[5:4], t4d[gj][7:0]};
        reg  [31:0] mem [0:1023];
        reg  [31:0] q;
        always_ff @(posedge clk) begin
            if (pal_we) mem[pal_waddr] <= pal_wdata;
            if (ben) q <= mem[ra];
        end
        assign pq_x[gj] = pctl5 == 2'd3 ? q : expand(q[15:0], pctl5);
    end endgenerate

    // YUV422 to RGB, a texel at a time (Flycast's YUV422()): B3 the products, B4 the sums. A quotient to zero is the
    // floor of the sum with the rounding bits in the places shifted out:
    //   R = Y + trunc(11 v / 8)          = (8 Y + 7 [v < 0] + 11 v) >> 3
    //   G = Y - trunc((11 u + 22 v) / 32) = (32 Y + 31 [11 u + 22 v >= 0] - 11 u - 22 v) >> 5
    //   B = Y + trunc(110 u / 64)        = (64 Y + 63 [u < 0] + 110 u) >> 6
    // each 10 bits with its sign, clamped to 0..255
    function automatic [7:0] sat8(input [9:0] s);
        sat8 = s[9] ? 8'd0 : s[8] ? 8'hff : s[7:0];
    endfunction
    wire [15:0] y4rg [0:3];
    wire  [7:0] y4b  [0:3];
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_yuv
        wire signed [7:0]  su = d3[gj][7:0];
        wire signed [7:0]  sv = e3[gj];
        (* multstyle = "dsp" *) wire signed [11:0] na = su * -12'sd11;
        (* multstyle = "dsp" *) wire signed [11:0] nb = sv * -12'sd11;
        (* multstyle = "dsp" *) wire signed [14:0] pc = su * 15'sd110;
        wire signed [9:0]  w  = su + (sv <<< 1);                        // u + 2 v: the sign of 11 u + 22 v
        always_ff @(posedge clk) if (ben) begin
            yna4[gj] <= na; ynb4[gj] <= nb; ync4[gj] <= pc; yg4[gj] <= !w[9]; yv4[gj] <= sv[7];
        end
        wire        [7:0]  y  = d4[gj][15:8];
        wire signed [12:0] rs = $signed({2'b00, y, {3{yv4[gj]}}}) - ynb4[gj];
        wire signed [14:0] gs = $signed({2'b00, y, {5{yg4[gj]}}}) + yna4[gj] + (ynb4[gj] <<< 1);
        wire signed [15:0] bs = $signed({2'b00, y, {6{d4[gj][7]}}}) + ync4[gj];
        assign y4rg[gj] = {sat8(rs[12:3]), sat8(gs[14:5])};
        assign y4b[gj]  = sat8(bs[15:6]);
    end endgenerate

    // the texels expanded (B5); with c_fill a texel with alpha 0 takes the colour of its partner across v (0 and 2,
    // 1 and 3) unless that one is transparent too
    // The format and c_fill registered here (2026-12-12): from ctl straight they were the system clock's worst path
    // (ctl[33] -> c6, 11.9 ns, build t3). A clock late is safe: ctl's bits 32-60 change only in S_SWAP once the last
    // primitive's pixels are through, and S_SETTLE's three clocks and the walker come before a pixel reaches B5.
    reg  [1:0] fmt5;
    reg        pal5, fill5;
    always_ff @(posedge clk) begin fmt5 <= c_fmt[1:0]; pal5 <= ispal; fill5 <= c_fill; end
    wire [31:0] c5e [0:3];
    wire [31:0] c5f [0:3];
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_exp
        assign c5e[gj] = !t5 ? 32'hffffffff : pal5 ? pq_x[gj] : yuv ? {8'hff, d5[gj], f5[gj]} : expand(d5[gj], fmt5);
    end endgenerate
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_fill
        wire [31:0] mate = c5e[gj ^ 2];
        // (the alpha stays: the fill takes place only where it is 0, and puts 0 there; 2026-12-25, room, the
        // Atomiswave's 948a47d)
        assign c5f[gj] = {c5e[gj][31:24],
                          (fill5 && c5e[gj][31:24] == 8'd0 && mate[31:24] != 8'd0) ? mate[23:0] : c5e[gj][23:0]};
    end endgenerate

    // the filter: per channel, row 0 and row 1 across u, then across v, rounded once
    //   h = c(u0) * (256 - fu) + c(u1) * fu,   out = (h0 * (256 - fv) + h1 * fv + 32768) >> 16
    // (across v as the two products summed, no subtraction in front of the multiplier: one DSP block's sum of two, the
    // registers h0, h1, fv7 and fvc7 straight into it; the same value as h0 * 256 + (h1 - h0) * fv to the bit)
    wire [15:0] h0n [0:3], h1n [0:3];
    wire  [7:0] outn [0:3];
    generate for (gj = 0; gj < 4; gj = gj + 1) begin : g_filt
        wire  [7:0] ca = c6[0][8 * gj +: 8], cb = c6[1][8 * gj +: 8], cc = c6[2][8 * gj +: 8], cd = c6[3][8 * gj +: 8];
        wire signed [8:0]  dab = $signed({1'b0, cb}) - $signed({1'b0, ca});
        wire signed [8:0]  dcd = $signed({1'b0, cd}) - $signed({1'b0, cc});
        wire signed [18:0] p0  = $signed({3'b0, ca, 8'd0}) + dab * $signed({1'b0, fu6});
        wire signed [18:0] p1  = $signed({3'b0, cc, 8'd0}) + dcd * $signed({1'b0, fu6});
        assign h0n[gj] = p0[15:0];
        assign h1n[gj] = p1[15:0];
        wire [24:0] s = 25'(h0[gj]) * 25'(fvc7) + 25'(h1[gj]) * 25'(fv7) + 25'd32768;
        assign outn[gj] = s[23:16];
    end endgenerate

    always_ff @(posedge clk) begin
        if (rst) begin
            q_rp <= '0; v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; v4 <= 1'b0; v5 <= 1'b0; v6 <= 1'b0; v7 <= 1'b0; v8 <= 1'b0;
            d_hold <= 2'd0; got <= 4'd0;
        end else begin
            if (d_grant) d_hold <= 2'd3;
            else if (d_hold != 2'd0) d_hold <= d_hold - 2'd1;
            // B2 keeps what it can of a pixel that waits
            if (!ben && v2 && t2)
                for (int i = 0; i < 4; i = i + 1)
                    if (avail[i] && !got[i]) begin got[i] <= 1'b1; gv[i] <= wl[i]; gp[i] <= wv[i]; end
            if (ben) begin
                // the queue -> B1
                v1 <= !q_empty;
                if (!q_empty) q_rp <= q_rp + 1'b1;
                // B1 -> B2
                v2 <= v1; t2 <= v1 && q1[SBW + 4 * TB + 28]; got <= 4'd0;
                for (int i = 0; i < 4; i = i + 1) begin a2[i] <= a1[i]; eq2[i] <= eq1[i]; end
                nib2 <= q1[SBW + 4 * TB +: 4]; quad2 <= q1[SBW + 4 * TB + 4 +: 8];
                fv2 <= q1[SBW + 4 * TB + 12 +: 8]; fu2 <= q1[SBW + 4 * TB + 20 +: 8];
                // B2 -> B3
                v3 <= v2; t3 <= t2; nib3 <= nib2; quad3 <= quad2; fu3 <= fu2; fv3 <= fv2;
                for (int i = 0; i < 4; i = i + 1) begin
                    d3[i]  <= ispal ? {8'd0, ba[i]} : yuv ? {wa[i][15:8], ~wa[i][7], wa[i][6:0]} : wa[i];
                    e3[i]  <= {~wva[i][7], wva[i][6:0]};
                    cba[i] <= {cb_cur, cbc[i]};
                end
                // B3 -> B4
                v4 <= v3; t4 <= t3; nib4 <= nib3; quad4 <= quad3; fu4 <= fu3; fv4 <= fv3;
                for (int i = 0; i < 4; i = i + 1) d4[i] <= d3[i];
                // B4 -> B5
                v5 <= v4; t5 <= t4; fu5 <= fu4; fv5 <= fv4;
                for (int i = 0; i < 4; i = i + 1) begin d5[i] <= yuv ? y4rg[i] : t4d[i]; f5[i] <= y4b[i]; end
                // B5 -> B6
                v6 <= v5; fu6 <= fu5; fv6 <= fv5;
                for (int i = 0; i < 4; i = i + 1) c6[i] <= c5f[i];
                // B6 -> B7
                v7 <= v6; fv7 <= fv6; fvc7 <= 9'd256 - {1'b0, fv6};
                for (int i = 0; i < 4; i = i + 1) begin h0[i] <= h0n[i]; h1[i] <= h1n[i]; end
                // B7 -> B8
                v8 <= v7; sb8 <= sbq;
                o_argb <= {outn[3], outn[2], outn[1], outn[0]};
            end
        end
    end
    always_ff @(posedge clk) if (ben) q1 <= q[q_rp[QB-1:0]];
endmodule
