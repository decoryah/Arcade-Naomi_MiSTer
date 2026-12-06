// aica_intc_ooc.sv: aica_intc alone, inputs from a shift register, outputs into one
module aica_intc_ooc (input clk, input rst_n, input si, output so);
    localparam NI = 37, NO = 18;
    reg rst; reg [NI-1:0] i; reg [NO-1:0] o; wire [NO-1:0] q;
    always_ff @(posedge clk) begin rst <= !rst_n; i <= {i[NI-2:0], si}; o <= q ^ {o[NO-2:0], o[NO-1]}; end
    assign so = o[NO-1];
    aica_intc u (.clk(clk), .rst(rst), .sample(i[0]), .dma_end(i[1]), .we(i[2]), .wbe(i[4:3]), .addr(i[20:5]),
                 .wdata(i[36:21]), .rdata(q[15:0]), .fiq(q[16]), .sh4_irq(q[17]));
endmodule
