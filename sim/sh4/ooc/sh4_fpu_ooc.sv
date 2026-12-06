// sh4_fpu_ooc.sv: sh4_fpu alone in the FPGA, for its size and clock. Every input comes from a shift register and every
// output goes into one, so it keeps all its logic and its timing is register to register.
module sh4_fpu_ooc (
    input  clk,
    input  rst_n,
    input  si,
    output so
);
    localparam NI = 134, NO = 35;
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
    sh4_fpu u_fpu (
        .clk(clk), .rst(rst), .start(i[0]), .cancel(i[133]), .op(i[4:1]), .a(i[36:5]), .b(i[68:37]), .c(i[100:69]), .i(i[132:101]),
        .busy(q[0]), .done(q[1]), .res(q[33:2]), .t(q[34])
    );
endmodule
