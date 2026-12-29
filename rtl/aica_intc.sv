// aica_intc.sv: the AICA's timers and interrupt controllers, for the 2D core. The sound driver takes its FIQ from
// timer A and nothing else (docs/aica.md), but the whole controller is small, so all of it is here:
//   timers A, B, C (0x2890, 0x2894, 0x2898): an 8-bit count that steps every 2^TxCTL samples; wrapping to 0 sets
//     the timer's pending bit for both CPUs
//   the ARM's side: SCIEB (enable, 0x289C), SCIPD (pending, 0x28A0: reads; writing bit 5 sets it), SCIRE (clear,
//     0x28A4), SCILV0..2 (0x28A8..0x28B0: a 3-bit level per source, sources above 7 sharing bit 7)
//   the FIQ: the lowest enabled pending source raises it and latches its level, read at L (0x2D00); writing 1 to M
//     (0x2D04) accepts it, and it rises again at once if a source is still pending
//   the SH-4's side: MCIEB, MCIPD, MCIRE (0x28B4..0x28BC); sh4_irq while one is enabled and pending
// Pending bits: 0 INTON, 3 MIDI in, 4 DMA end, 5 SCPU (set by writing), 6..8 timers A..C, 9 MIDI out, 10 sample done
// (set every sample). As Flycast's aica.cpp and arm_mem.cpp; the registers are 16 bits at 32-bit steps.
`default_nettype none
module aica_intc (
    input  logic        clk,
    input  logic        rst,
    input  logic        sample,         // one clock in each output sample (44.1 kHz)
    input  logic        dma_end,        // the AICA's own DMA finished (one clock)
    input  logic        we,
    input  logic [1:0]  wbe,            // the register's low and high byte
    input  logic [15:0] addr,           // byte address in the AICA's register space (0x2890 ...)
    input  logic [15:0] wdata,
    output logic [15:0] rdata,          // the register at addr
    output logic        fiq,            // to the ARM (taken when its F bit is clear)
    output logic        sh4_irq
);
    logic [7:0]  cnt [0:2];
    logic [2:0]  md  [0:2];
    // samples left before the next step, less 1: 0 .. 127 (2026-12-25, room: 7 bits, it was 1 .. 128 in 8)
    logic [6:0]  pre [0:2];
    function automatic [6:0] pre_n(input logic [2:0] m);   // 2^m - 1: the m low bits set
        pre_n = ~(7'h7f << m);
    endfunction
    logic [10:0] scieb, scipd, mcieb, mcipd;
    logic [7:0]  sclv [0:2];
    logic        e68k_out;              // the FIQ, latched until M accepts it
    logic [2:0]  reg_l, aica_l;         // the level latched with it; the level of the last pending source
    logic        interr;                // a source was pending at the last evaluation

    // the level of the lowest pending enabled source
    function automatic [2:0] level(input logic [10:0] pend);
        level = 3'd0;
        for (int i = 10; i >= 0; i--)
            if (pend[i]) begin
                int b;
                b = (i > 7) ? 7 : i;
                level = {sclv[2][b], sclv[1][b], sclv[0][b]};
            end
    endfunction

    wire         wr_lo = wbe[0], wr_hi = wbe[1];
    wire  [15:0] a = {addr[15:2], 2'b00};

    always_ff @(posedge clk) begin
        if (rst) begin
            for (int t = 0; t < 3; t++) begin cnt[t] <= 8'd0; md[t] <= 3'd0; pre[t] <= 7'd0; end
            scieb <= 11'd0; scipd <= 11'd0; mcieb <= 11'd0; mcipd <= 11'd0;
            sclv[0] <= 8'd0; sclv[1] <= 8'd0; sclv[2] <= 8'd0;
            e68k_out <= 1'b0; reg_l <= 3'd0; aica_l <= 3'd0; interr <= 1'b0;
        end else begin
            logic [10:0] sp, mp, se;
            logic        out, upd, acc, ir;
            logic [2:0]  al;
            sp = scipd; mp = mcipd; se = scieb; out = e68k_out; acc = 1'b0; ir = interr; al = aica_l;
            // the FIQ is judged again on a sample, a DMA end and writes to SCIEB, SCIPD, SCIRE (as Flycast does)
            upd = sample || dma_end || (we && (a == 16'h289c || a == 16'h28a4 || (a == 16'h28a0 && wr_lo && wdata[5])));
            // a sample: the timers step, "sample done" is pending
            if (sample) begin
                for (int t = 0; t < 3; t++) begin
                    if (pre[t] == 7'd0) begin
                        pre[t] <= pre_n(md[t]);
                        cnt[t] <= cnt[t] + 8'd1;
                        if (cnt[t] == 8'hff) begin sp[6 + t] = 1'b1; mp[6 + t] = 1'b1; end
                    end else pre[t] <= pre[t] - 7'd1;
                end
                sp[10] = 1'b1; mp[10] = 1'b1;
            end
            if (dma_end) begin sp[4] = 1'b1; mp[4] = 1'b1; end
            // register writes
            if (we) case (a)
                16'h2890, 16'h2894, 16'h2898: begin
                    int t;
                    t = (a == 16'h2890) ? 0 : (a == 16'h2894) ? 1 : 2;
                    if (wr_lo) cnt[t] <= wdata[7:0];
                    if (wr_hi && wdata[10:8] != md[t]) begin md[t] <= wdata[10:8]; pre[t] <= pre_n(wdata[10:8]); end
                end
                16'h289c: begin
                    if (wr_lo) se[7:0] = wdata[7:0];
                    if (wr_hi) se[10:8] = wdata[10:8];
                end
                16'h28a0: if (wr_lo && wdata[5]) sp[5] = 1'b1;
                16'h28a4: begin
                    if (wr_lo) sp[7:0] = sp[7:0] & ~wdata[7:0];
                    if (wr_hi) sp[10:8] = sp[10:8] & ~wdata[10:8];
                end
                16'h28a8: if (wr_lo) sclv[0] <= wdata[7:0];
                16'h28ac: if (wr_lo) sclv[1] <= wdata[7:0];
                16'h28b0: if (wr_lo) sclv[2] <= wdata[7:0];
                16'h28b4: begin
                    if (wr_lo) mcieb[7:0] <= wdata[7:0];
                    if (wr_hi) mcieb[10:8] <= wdata[10:8];
                end
                16'h28b8: if (wr_lo && wdata[5]) mp[5] = 1'b1;
                16'h28bc: begin
                    if (wr_lo) mp[7:0] = mp[7:0] & ~wdata[7:0];
                    if (wr_hi) mp[10:8] = mp[10:8] & ~wdata[10:8];
                end
                16'h2d04: if (wr_lo && wdata[0]) acc = 1'b1;     // M: the FIQ accepted
                default: ;
            endcase
            if (upd) begin
                ir = (se & sp) != 11'd0;
                if (ir) al = level(se & sp);
            end
            if (acc) out = 1'b0;
            if ((upd || acc) && !out && ir) begin out = 1'b1; reg_l <= al; end
            scieb <= se;
            scipd <= sp;
            mcipd <= mp;
            interr <= ir;
            aica_l <= al;
            e68k_out <= out;
        end
    end
    assign fiq     = e68k_out;
    assign sh4_irq = (mcieb & mcipd) != 11'd0;

    always_comb begin
        case (a)
            16'h2890: rdata = {5'd0, md[0], cnt[0]};
            16'h2894: rdata = {5'd0, md[1], cnt[1]};
            16'h2898: rdata = {5'd0, md[2], cnt[2]};
            16'h289c: rdata = {5'd0, scieb};
            16'h28a0: rdata = {5'd0, scipd};
            16'h28a8: rdata = {8'd0, sclv[0]};
            16'h28ac: rdata = {8'd0, sclv[1]};
            16'h28b0: rdata = {8'd0, sclv[2]};
            16'h28b4: rdata = {5'd0, mcieb};
            16'h28b8: rdata = {5'd0, mcipd};
            16'h2d00: rdata = {13'd0, reg_l};
            default:  rdata = 16'd0;
        endcase
    end
endmodule
`default_nettype wire
