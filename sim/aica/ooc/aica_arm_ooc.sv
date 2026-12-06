// aica_arm_ooc.sv: aica_arm alone in the FPGA, for its size and clock. Every input comes from a shift register and
// every output goes into one, so it keeps all its logic and its timing is register to register.
module aica_arm_ooc (
    input  clk,
    input  rst_n,
    input  si,
    output so
);
    localparam NI = 36, NO = 61;
    reg           rst;
    reg  [NI-1:0] i;
    reg  [NO-1:0] o;
    wire [NO-1:0] q;
    always_ff @(posedge clk) begin
        rst <= !rst_n;
        i   <= {i[NI-2:0], si};
        o   <= q ^ {o[NO-2:0], o[NO-1]};
    end
    assign so = o[NO-1];
    aica_arm u_arm (
        .clk(clk), .rst(rst), .ce(i[0]), .fiq(i[1]), .mem_ack(i[2]), .mem_rdata(i[34:3]),
        .mem_req(q[0]), .mem_we(q[1]), .mem_byte(q[2]), .mem_fetch(q[3]), .mem_addr(q[27:4]), .mem_wdata(q[59:28])
    );
    assign q[60] = i[35];
endmodule
