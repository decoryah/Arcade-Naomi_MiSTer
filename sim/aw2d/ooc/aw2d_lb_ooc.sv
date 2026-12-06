// aw2d_lb_ooc.sv: aw2d_lb alone in the FPGA, for its size and clock. Every input of the list builder comes from a
// shift register and every output goes into one, so it keeps all its logic and its timing is register to register.
module aw2d_lb_ooc (
    input  clk,
    input  rst_n,
    input  si,
    output so
);
    localparam NI = 109, NO = 107;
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

    aw2d_lb u_lb (
        .clk(clk), .rst(rst),
        .start(i[0]), .p240(i[108]), .hdr_base(i[24:1]), .ent_base(i[48:25]), .rec_base(i[72:49]), .rec_end({i[72:49] ^ i[48:25]}),
        .ta_valid(i[73]), .ta_data(i[105:74]), .finish(i[106]), .lw_ready(i[107]), .lw_ent(),
        .ta_ready(q[0]), .done(q[1]), .lw_valid(q[2]), .lw_addr(q[26:3]), .lw_data(q[90:27]), .dropped(q[106:91])
    );
endmodule
