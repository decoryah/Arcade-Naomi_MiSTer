// aica_vstep_ooc.sv: aica_vstep alone, inputs from a shift register, outputs into one
module aica_vstep_ooc (input clk, input rst_n, input si, output so);
    localparam NI = 260, NO = 200;
    reg rst; reg [NI-1:0] i; reg [NO-1:0] o; wire [NO-1:0] q;
    always_ff @(posedge clk) begin rst <= !rst_n; i <= {i[NI-2:0], si}; o <= q ^ {o[NO-2:0], o[NO-1]}; end
    assign so = o[NO-1];
    aica_vstep u (.clk(clk), .rst(rst), .start(i[0]), .fmt(i[3:1]), .sa(i[26:4]), .lsa(i[42:27]), .lea(i[58:43]),
        .lpctl(i[59]), .lpslnk(i[60]), .rate(i[78:61]), .plfo(i[89:79]), .aeg_state(i[91:90]), .ca(i[108:92]),
        .frac(i[118:109]), .s0(i[134:119]), .s1(i[150:135]), .quant(i[165:151]), .ls_quant(i[180:166]),
        .ls_prev(i[196:181]), .in_loop(i[197]), .looped(i[198]), .noise(i[230:199]), .rd_ack(i[231]), .rd_data(i[247:232]),
        .rd_req(q[0]), .rd_addr(q[21:1]), .rd_byte(q[22]), .done(q[23]), .n_ca(q[40:24]), .n_frac(q[50:41]),
        .n_s0(q[66:51]), .n_s1(q[82:67]), .n_quant(q[97:83]), .n_ls_quant(q[112:98]), .n_ls_prev(q[128:113]),
        .n_in_loop(q[129]), .n_looped(q[130]), .n_noise(q[162:131]), .n_decay1(q[163]), .n_disable(q[164]));
    assign q[199:165] = i[259:225];
endmodule
