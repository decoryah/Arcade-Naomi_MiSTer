// aica_vdp_ooc.sv: aica_vdp alone, inputs from a shift register, outputs into one
module aica_vdp_ooc (input clk, input rst_n, input si, output so);
    localparam NI = 400, NO = 260;
    reg rst; reg [NI-1:0] i; reg [NO-1:0] o; wire [NO-1:0] q;
    always_ff @(posedge clk) begin rst <= !rst_n; i <= {i[NI-2:0], si}; o <= q ^ {o[NO-2:0], o[NO-1]}; end
    assign so = o[NO-1];
    aica_vdp u (.clk(clk), .rst(rst), .start(i[0]), .s0(i[16:1]), .s1(i[32:17]), .fp(i[42:33]), .feg_on(i[43]),
        .feg_val(i[72:44]), .q(i[85:73]), .prev1(i[105:86]), .prev2(i[125:106]), .fsave(i[157:126]), .voff(i[158]),
        .alfo(i[166:159]), .aeg_val(i[198:167]), .att_l(i[208:199]), .att_r(i[218:209]), .att_d(i[228:219]),
        .aeg_state(i[230:229]), .aeg_rate(i[262:231]), .decay2(i[272:263]), .lpslnk(i[273]), .feg_state(i[275:274]),
        .feg_rate(i[307:276]), .feg_tgt(i[320:308]),
        .done(q[0]), .o_l(q[32:1]), .o_r(q[64:33]), .o_d(q[96:65]), .n_prev1(q[116:97]), .n_prev2(q[136:117]),
        .n_fsave(q[168:137]), .n_aeg_val(q[200:169]), .n_aeg_state(q[202:201]), .n_release(q[203]), .n_disable(q[204]),
        .n_feg_val(q[233:205]), .n_feg_state(q[235:234]));
    assign q[259:236] = i[399:376];
endmodule
