`default_nettype none

/*
    SH-4 port: the SH7091's on-chip peripherals the ten games use, behind the cache's I bus (atomiswave-mister).
    sh4_cpu.sv routes every P4 access the cache passes on (address bits 31:29 = 111) here; what the cache keeps
    (CCR, QACR, MMUCR, the store queues, the arrays) and exc_handler keeps (TRA, EXPEVT, INTEVT, TEA) never arrives.

    What the games do with each block was measured (docs/system.md, work/sh4/regs.md), and that is what is here:
      BSC   written at boot; storage with Flycast's masks (bsc.cpp). RFCR reads 17, as Flycast holds it "to help
            naomi/aw boot". PDTRA reads i_PDTRA_IN: on the Naomi and Atomiswave the board's serial ID chip answers
            there (Flycast NaomiBoardIDRead); what software writes goes out on o_PDTRA. SDMR2/3 writes are dropped.
      DMAC  channel 2 only, started from Holly's CH2 registers: SAR2, DMATCR2, CHCR2 and DMAOR go out to the system's
            DMA engine, which pulses i_CH2_DONE with the length moved: SAR2 advances by it (as on the chip; Flycast
            leaves it, and the games rewrite it before every transfer and never read it), DMATCR2 = 0, CHCR2.TE = 1.
            The other channels are storage. No DMAC interrupt.
      INTC  ICR and IPRA-C are storage. The interrupt out is the highest of Holly's IRL level (i_IRL, 15 = none;
            level 15 - IRL, INTEVT 0x200 + 0x20 * IRL) and the timer underflows (TUNI0-2, levels from IPRA,
            INTEVT 0x400 + 0x20 * n), IRL first on a tie. Only IRL levels 6 and 4 occur in the games.
      TMU   all three channels: TCNTn counts down at Pphi/4, /16, /64, /256 or /1024 (TCRn.TPSC) while TSTR.STRn is
            set, Pphi being one i_PCLK_TICK (50 MHz on the board; the system makes the tick from its own clock);
            below 0 it reloads TCORn and sets TCRn.UNF, which software clears by writing 0. The games read TCNT0 in
            busy-wait loops (11,500 times a vblank) and use no timer interrupt. Input capture is not modelled.
      SCI, SCIF  four games print debug text through SCIF: status always reads "transmit empty" (SCFSR2 TDFE and
            TEND, SCSSR1 TDRE and TEND), every SCFTDR2 write goes out on o_SCIF_TX_*; the FIFO counts read 0.
      CPU version (0xFF000030, undocumented): the NAOMI build reads 0x040205C1, a real SH7091's (Flycast). The NAOMI
            BIOS reads it (with IPRD, which an SH7091 lacks: 0) to choose how it reads the main board's serial ID chip:
            with 0 it took another way and found no serial ID (ERROR 03, docs/naomi.md).
    Anything else reads 0 and ignores writes. One access at a time: a request is answered the next clock.
*/

module sh4_periph (
    input   wire            i_RST_n,
    input   wire            i_CLK,
    input   wire            i_CEN,

    IBus_1.slave            BUS,

    input   wire            i_PCLK_TICK,        //one Pphi clock (50 MHz on the board)

    input   wire    [3:0]   i_IRL,              //Holly's interrupt level, encoded (15 = none)
    output  logic           o_INT_VALID,
    output  logic   [3:0]   o_INT_LEVEL,
    output  logic   [11:0]  o_INT_CODE,

    output  wire    [31:0]  o_DMAC_SAR2,        //DMAC channel 2, for the system's DMA engine
    output  wire    [31:0]  o_DMAC_DMATCR2,
    output  wire    [31:0]  o_DMAC_CHCR2,
    output  wire    [31:0]  o_DMAC_DMAOR,
    input   wire            i_CH2_DONE,         //the engine finished a channel-2 transfer
    input   wire    [31:0]  i_CH2_LEN,          //  of this many bytes

    input   wire    [15:0]  i_PDTRA_IN,         //port A as read (the board's serial ID chip)
    output  wire    [15:0]  o_PDTRA,            //port A as written
    output  wire    [31:0]  o_PCTRA,            //port A's control (directions, pull-ups)

    output  logic           o_SCIF_TX_VALID,    //a character written to SCFTDR2
    output  logic   [7:0]   o_SCIF_TX_DATA
);

wire            cen = i_CEN;

///////////////////////////////////////////////////////////
//////  Registers
////

//the registers something here uses: port A (out), DMAC channel 2 and DMAOR (the system's engine), INTC's IPRA (the
//timers' interrupt priorities), the TMU
logic   [31:0]  pctra, dmaor, dsar2, dtcr2, dchcr2;
logic   [15:0]  pdtra, ipra;
logic   [7:0]   tstr;
logic   [31:0]  tcor [0:2];
logic   [31:0]  tcnt [0:2];
logic   [15:0]  tcr  [0:2];

//The registers that are only kept and read back (BSC, the other DMAC channels and channel 2's DAR, INTC's ICR, IPRB,
//IPRC, TMU's TOCR, SCIF and SCI) are one LUT RAM of 64 words rather than 944 flip-flops and their read mux (room on the
//NAOMI). A write reads the word in its own clock (the RAM's read is not registered) and writes it back masked in the
//next, from registers: the address decode, the read and the merge in one clock before the RAM's write port were the
//CPU clock's worst paths (build o1). The bus answers in that next clock, so no access comes between. Its reset values
//are written in the 64 clocks after reset, the bus held off meanwhile. SCFSR2 and SCSSR1 keep their rule: a status bit
//is cleared by writing 0 to it, and TDFE, TEND (TDRE) read 1.
(* ramstyle = "MLAB, no_rw_check" *) logic [31:0] sto [0:63];
logic   [6:0]   ini;            //the reset values being written: ini[6] when done
function automatic logic [6:0] sidx(input logic [31:0] ad);     //{one of them, its word}
    case(ad)
        32'hFF80_0000: sidx = {1'b1, 6'd0};
        32'hFF80_0004: sidx = {1'b1, 6'd1};
        32'hFF80_0008: sidx = {1'b1, 6'd2};
        32'hFF80_000C: sidx = {1'b1, 6'd3};
        32'hFF80_0010: sidx = {1'b1, 6'd4};
        32'hFF80_0014: sidx = {1'b1, 6'd5};
        32'hFF80_0018: sidx = {1'b1, 6'd6};
        32'hFF80_001C: sidx = {1'b1, 6'd7};
        32'hFF80_0020: sidx = {1'b1, 6'd8};
        32'hFF80_0024: sidx = {1'b1, 6'd9};
        32'hFF80_0040: sidx = {1'b1, 6'd10};
        32'hFF80_0044: sidx = {1'b1, 6'd11};
        32'hFF80_0048: sidx = {1'b1, 6'd12};
        32'hFFD0_0000: sidx = {1'b1, 6'd13};
        32'hFFD0_0008: sidx = {1'b1, 6'd14};
        32'hFFD0_000C: sidx = {1'b1, 6'd15};
        32'hFFD8_0000: sidx = {1'b1, 6'd16};
        32'hFFE8_0000: sidx = {1'b1, 6'd17};
        32'hFFE8_0004: sidx = {1'b1, 6'd18};
        32'hFFE8_0008: sidx = {1'b1, 6'd19};
        32'hFFE8_0010: sidx = {1'b1, 6'd20};
        32'hFFE8_0018: sidx = {1'b1, 6'd21};
        32'hFFE8_0020: sidx = {1'b1, 6'd22};
        32'hFFE8_0024: sidx = {1'b1, 6'd23};
        32'hFFE0_0000: sidx = {1'b1, 6'd24};
        32'hFFE0_0004: sidx = {1'b1, 6'd25};
        32'hFFE0_0008: sidx = {1'b1, 6'd26};
        32'hFFE0_0010: sidx = {1'b1, 6'd27};
        32'hFFE0_0018: sidx = {1'b1, 6'd28};
        32'hFFE0_001C: sidx = {1'b1, 6'd29};
        32'hFFA0_0000: sidx = {1'b1, 6'd32};
        32'hFFA0_0004: sidx = {1'b1, 6'd33};
        32'hFFA0_0008: sidx = {1'b1, 6'd34};
        32'hFFA0_000C: sidx = {1'b1, 6'd35};
        32'hFFA0_0010: sidx = {1'b1, 6'd36};
        32'hFFA0_0014: sidx = {1'b1, 6'd37};
        32'hFFA0_0018: sidx = {1'b1, 6'd38};
        32'hFFA0_001C: sidx = {1'b1, 6'd39};
        32'hFFA0_0024: sidx = {1'b1, 6'd41};
        32'hFFA0_0030: sidx = {1'b1, 6'd44};
        32'hFFA0_0034: sidx = {1'b1, 6'd45};
        32'hFFA0_0038: sidx = {1'b1, 6'd46};
        32'hFFA0_003C: sidx = {1'b1, 6'd47};
        default: sidx = 7'd0;
    endcase
endfunction
function automatic logic [31:0] smask(input logic [5:0] i);     //the bits a write may change
    case(i)
        6'd0: smask = 32'h033E_FFFD;
        6'd1: smask = 32'h0000_3FFD;
        6'd2: smask = 32'h7777_7777;
        6'd3: smask = 32'hFFFE_EFFF;
        6'd4: smask = 32'h0777_7777;
        6'd5: smask = 32'hF8BB_FFFF;
        6'd6: smask = 32'h0000_FFFF;
        6'd7: smask = 32'h0000_00FF;
        6'd8: smask = 32'h0000_00FF;
        6'd9: smask = 32'h0000_00FF;
        6'd10: smask = 32'h0000_00FF;
        6'd11: smask = 32'h0000_000F;
        6'd12: smask = 32'h0000_FFFF;
        6'd13: smask = 32'h0000_4380;
        6'd14: smask = 32'h0000_FFFF;
        6'd15: smask = 32'h0000_FFFF;
        6'd16: smask = 32'h0000_0001;
        6'd17: smask = 32'h0000_007B;
        6'd18: smask = 32'h0000_00FF;
        6'd19: smask = 32'h0000_00FA;
        6'd21: smask = 32'h0000_07FF;
        6'd22: smask = 32'h0000_00F3;
        6'd23: smask = 32'h0000_0001;
        6'd24: smask = 32'h0000_00FF;
        6'd25: smask = 32'h0000_00FF;
        6'd26: smask = 32'h0000_00FF;
        6'd28: smask = 32'h0000_000F;
        6'd29: smask = 32'h0000_008F;
        6'd32: smask = 32'hFFFF_FFFF;
        6'd33: smask = 32'hFFFF_FFFF;
        6'd34: smask = 32'h00FF_FFFF;
        6'd35: smask = 32'hFF0F_FFF7;
        6'd36: smask = 32'hFFFF_FFFF;
        6'd37: smask = 32'hFFFF_FFFF;
        6'd38: smask = 32'h00FF_FFFF;
        6'd39: smask = 32'hFF0F_FFF7;
        6'd41: smask = 32'hFFFF_FFFF;
        6'd44: smask = 32'hFFFF_FFFF;
        6'd45: smask = 32'hFFFF_FFFF;
        6'd46: smask = 32'h00FF_FFFF;
        6'd47: smask = 32'hFF0A_FFF7;
        default: smask = 32'd0;
    endcase
endfunction
function automatic logic [31:0] sreset(input logic [5:0] i);
    case(i)
        6'd1: sreset = 32'h0000_3FFC;
        6'd2: sreset = 32'h7777_7777;
        6'd3: sreset = 32'hFFFE_EFFF;
        6'd4: sreset = 32'h0777_7777;
        6'd18: sreset = 32'h0000_00FF;
        6'd20: sreset = 32'h0000_0060;
        6'd25: sreset = 32'h0000_00FF;
        6'd27: sreset = 32'h0000_0084;
        default: sreset = 32'd0;
    endcase
endfunction

assign  o_DMAC_SAR2    = dsar2;
assign  o_DMAC_DMATCR2 = dtcr2;
assign  o_DMAC_CHCR2   = dchcr2;
assign  o_DMAC_DMAOR   = dmaor;
assign  o_PDTRA        = pdtra;
assign  o_PCTRA        = pctra;

///////////////////////////////////////////////////////////
//////  The bus: accept when idle, answer the next clock
////

logic           busy;           //a response is up
logic   [31:0]  rsp_q;
assign  BUS.req_ready  = !busy && ini[6];
assign  BUS.rsp_valid  = busy;
assign  BUS.rsp_rdata  = rsp_q;
assign  BUS.rsp_fault  = 1'b0;

wire            acc  = BUS.req_valid && !busy && ini[6];
wire            wr   = acc && BUS.req_write;
wire    [31:0]  a    = {BUS.req_addr[31:2], 2'b00};
wire    [31:0]  bm   = {{8{BUS.req_wstrb[3]}}, {8{BUS.req_wstrb[2]}}, {8{BUS.req_wstrb[1]}}, {8{BUS.req_wstrb[0]}}};
//a masked, strobed write of a register: the bits outside mask (or outside the strobes) keep their value
function automatic logic [31:0] upd(input logic [31:0] old, input logic [31:0] mask);
    upd = (old & ~(mask & bm)) | (BUS.req_wdata & mask & bm);
endfunction

//register reads (as the chip shows them)
wire    [6:0]   s_x  = sidx(a);
wire            s_hit = s_x[6];
wire    [5:0]   s_i  = s_x[5:0];
wire    [31:0]  sto_q = sto[s_i];
//a kept register's write, for its write-back in the next clock (below)
logic           sw_go;
logic   [5:0]   sw_i;
logic   [31:0]  sw_old, sw_d;
logic   [3:0]   sw_b;
always_ff @(posedge i_CLK) begin
    if(cen) begin
        sw_i <= s_i; sw_old <= sto_q; sw_d <= BUS.req_wdata; sw_b <= BUS.req_wstrb;
    end
end
wire    [31:0]  sw_m = smask(sw_i) & {{8{sw_b[3]}}, {8{sw_b[2]}}, {8{sw_b[1]}}, {8{sw_b[0]}}};
logic   [31:0]  rd;
always_comb begin
    rd = 32'd0;
    case(a)
`ifdef NAOMI
        32'hFF00_0030: rd = 32'h0402_05C1;              //the CPU's version (undocumented), a real SH7091's (Flycast)
`endif
        32'hFF80_0028: rd = 32'd17;                     //RFCR, as Flycast holds it
        32'hFF80_002C: rd = pctra;
        32'hFF80_0030: rd = {16'd0, i_PDTRA_IN};
        32'hFFA0_0040: rd = dmaor;
        32'hFFD0_0004: rd = {16'd0, ipra};
        32'hFFD8_0004: rd = {24'd0, tstr};
        32'hFFA0_0020: rd = dsar2;
        32'hFFA0_0028: rd = dtcr2;
        32'hFFA0_002C: rd = dchcr2;
        default: begin
            if(s_hit)                                           //a kept register (TEND, TDFE; TDRE, TEND read 1)
                rd = sto_q | ((s_i == 6'd20) ? 32'h0060 : (s_i == 6'd27) ? 32'h0084 : 32'd0);
            else                                                //TMU channels: 12 bytes apart (no range check: the
                for(int n = 0; n < 3; n++) begin                //nine addresses are all in FFD8_0008-0028, 2026-12-25,
                    if(a == 32'hFFD8_0008 + 12 * n) rd = tcor[n];   //room)
                    if(a == 32'hFFD8_000C + 12 * n) rd = tcnt[n];
                    if(a == 32'hFFD8_0010 + 12 * n) rd = {16'd0, tcr[n]};
                end
        end
    endcase
end

///////////////////////////////////////////////////////////
//////  The timer's clock: one prescaler for the three channels
////

logic   [9:0]   presc;          //counts Pphi clocks
function automatic logic tmu_edge(input logic [2:0] tpsc, input logic [9:0] p);
    case(tpsc)
        3'd0:    tmu_edge = p[1:0] == 2'b11;            //Pphi/4
        3'd1:    tmu_edge = p[3:0] == 4'hF;             //Pphi/16
        3'd2:    tmu_edge = p[5:0] == 6'h3F;            //Pphi/64
        3'd3:    tmu_edge = p[7:0] == 8'hFF;            //Pphi/256
        3'd4:    tmu_edge = p[9:0] == 10'h3FF;          //Pphi/1024
        default: tmu_edge = 1'b0;                       //RTC clock or external: not here
    endcase
endfunction

///////////////////////////////////////////////////////////
//////  Writes, counting, completion
////

always_ff @(posedge i_CLK or negedge i_RST_n) begin
    if(!i_RST_n) begin
        busy <= 1'b0; rsp_q <= 32'd0;
        ini <= 7'd0; sw_go <= 1'b0;
        pctra <= 32'd0; pdtra <= 16'd0;
        dsar2 <= 32'd0; dtcr2 <= 32'd0; dchcr2 <= 32'd0;
        dmaor <= 32'd0;
        ipra <= 16'd0;
        tstr <= 8'd0;
        for(int n = 0; n < 3; n++) begin tcor[n] <= 32'hFFFF_FFFF; tcnt[n] <= 32'hFFFF_FFFF; tcr[n] <= 16'd0; end
        presc <= 10'd0;
        o_SCIF_TX_VALID <= 1'b0; o_SCIF_TX_DATA <= 8'd0;
    end
    else if(cen) begin
        if(!ini[6]) ini <= ini + 7'd1;                          //the kept registers' reset values (below)
        sw_go <= wr && s_hit;                                   //a kept register's write-back next clock (below)
        //the bus
        if(busy && BUS.rsp_ready) busy <= 1'b0;
        if(acc) begin
            busy  <= 1'b1;
            rsp_q <= BUS.req_write ? 32'd0 : rd;
        end
        o_SCIF_TX_VALID <= 1'b0;

        //the timer: the prescaler, then each running channel on its edge
        if(i_PCLK_TICK) presc <= presc + 10'd1;
        for(int n = 0; n < 3; n++)
            if(i_PCLK_TICK && tstr[n] && tmu_edge(tcr[n][2:0], presc)) begin
                //(at 0 the count's decrement borrows: the borrow is the zero test, 2026-12-25, room: a 32-bit
                //compare a channel)
                logic [32:0] dec;
                dec = {1'b0, tcnt[n]} - 33'd1;
                if(dec[32]) begin
                    tcnt[n]   <= tcor[n];
                    tcr[n][8] <= 1'b1;                          //UNF
                end
                else tcnt[n] <= dec[31:0];
            end

        //the system's channel-2 engine finished
        if(i_CH2_DONE) begin
            dsar2       <= dsar2 + i_CH2_LEN;
            dtcr2       <= 32'd0;
            dchcr2[1]   <= 1'b1;                                //TE
        end

        //software writes (after the above: a write wins its clock)
        if(wr) begin
            case(a)
                32'hFF80_002C: pctra <= upd(pctra, 32'hFFFF_FFFF);
                32'hFF80_0030: pdtra <= upd({16'd0, pdtra}, 32'h0000_FFFF);
                32'hFFA0_0040: dmaor <= upd(dmaor, 32'h0000_8307);
                32'hFFD0_0004: ipra  <= upd({16'd0, ipra}, 32'h0000_FFFF);
                32'hFFD8_0004: tstr  <= upd({24'd0, tstr}, 32'h0000_0007);
                32'hFFE8_000C: if(BUS.req_wstrb[0]) begin
                    o_SCIF_TX_VALID <= 1'b1;
                    o_SCIF_TX_DATA  <= BUS.req_wdata[7:0];
                end
                32'hFFA0_0020: dsar2  <= upd(dsar2, 32'hFFFF_FFFF);
                32'hFFA0_0028: dtcr2  <= upd(dtcr2, 32'h00FF_FFFF);
                32'hFFA0_002C: dchcr2 <= upd(dchcr2, 32'hFF0A_FFF7);
                default: begin
                        for(int n = 0; n < 3; n++) begin
                            if(a == 32'hFFD8_0008 + 12 * n) tcor[n] <= upd(tcor[n], 32'hFFFF_FFFF);
                            if(a == 32'hFFD8_000C + 12 * n) tcnt[n] <= upd(tcnt[n], 32'hFFFF_FFFF);
                            //TCR: UNF (bit 8) and ICPF (bit 9) only clear by writing 0
                            if(a == 32'hFFD8_0010 + 12 * n)
                                tcr[n] <= (upd({16'd0, tcr[n]}, 32'h0000_00FF) & ~32'h300) |
                                          ({16'd0, tcr[n]} & 32'h300 & (BUS.req_wstrb[1] ? BUS.req_wdata : 32'hFFFF_FFFF));
                        end
                end
            endcase
        end
    end
end

//the kept registers: their reset values after reset, then software's writes the clock after their access, from the
//word as read then (SCFSR2 and SCSSR1: a 0 clears a bit)
always_ff @(posedge i_CLK) begin
    if(cen) begin
        if(!ini[6]) sto[ini[5:0]] <= sreset(ini[5:0]);
        else if(sw_go) begin
            if(sw_i == 6'd20)      begin if(sw_b[0]) sto[6'd20] <= sw_old & {24'hFF_FFFF, sw_d[7:0]}; end
            else if(sw_i == 6'd27) begin if(sw_b[0]) sto[6'd27] <= sw_old & {24'h00_0000, sw_d[7:0]}; end
            else sto[sw_i] <= (sw_old & ~sw_m) | (sw_d & sw_m);
        end
    end
end

///////////////////////////////////////////////////////////
//////  Interrupt arbitration
////

always_comb begin
    logic [3:0]  lvl;
    logic [11:0] code;
    lvl  = (i_IRL == 4'hF) ? 4'd0 : ~i_IRL;                 //IRL: level 15 - IRL
    code = 12'h200 | {3'd0, i_IRL, 5'd0};
    for(int n = 0; n < 3; n++) begin
        logic [3:0] p;
        p = ipra[15 - 4 * n -: 4];
        if(tcr[n][8] && tcr[n][5] && p > lvl) begin         //UNF with UNIE: TUNIn
            lvl  = p;
            code = 12'h400 | (12'(n) << 5);
        end
    end
    o_INT_VALID = lvl != 4'd0;
    o_INT_LEVEL = lvl;
    o_INT_CODE  = code;
end

endmodule

`default_nettype none
