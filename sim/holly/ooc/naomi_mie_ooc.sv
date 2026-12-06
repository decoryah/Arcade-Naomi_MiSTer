// naomi_mie_ooc.sv: naomi_mie alone, inputs from a shift register, outputs into one; with the frame, answer and EEPROM
// block RAMs as naomi_maple.sv has them (its address paths end in them, its frame and EEPROM bytes start there)
module naomi_mie_ooc (input clk, input rst_n, input si, output so);
    localparam NI = 110, NO = 48;
    reg rst; reg [NI-1:0] i; reg [NO-1:0] o; wire [NO-1:0] q;
    always_ff @(posedge clk) begin rst <= !rst_n; i <= {i[NI-2:0], si}; o <= q ^ {o[NO-2:0], o[NO-1]}; end
    assign so = o[NO-1];

    (* ramstyle = "M10K, no_rw_check" *) logic [31:0] fin [0:255];
    (* ramstyle = "M10K, no_rw_check" *) logic [3:0][7:0] fout [0:127];
    (* ramstyle = "M10K, no_rw_check" *) logic [7:0] ee [0:127];
    logic [7:0] fin_ra, fo_d, ee_q, ee_d; logic [31:0] fin_q, fout_q; logic [8:0] fo_a; logic [6:0] ee_a; logic fo_we, ee_we;
    always_ff @(posedge clk)
    begin
        if (i[0]) fin[i[8:1]] <= i[40:9];
        fin_q <= fin[fin_ra];
        if (fo_we) fout[fo_a[8:2]][fo_a[1:0]] <= fo_d;
        fout_q <= fout[i[47:41]];
        if (ee_we) ee[ee_a] <= ee_d;
        ee_q <= ee[ee_a];
    end

    naomi_mie u (.clk(clk), .rst(rst), .start(i[48]), .words(i[56:49]), .done(q[0]), .ans(q[9:1]), .fin_ra(fin_ra),
        .fin_q(fin_q), .fo_we(fo_we), .fo_a(fo_a), .fo_d(fo_d), .ee_a(ee_a), .ee_q(ee_q), .ee_we(ee_we), .ee_d(ee_d),
        .p1(i[72:57]), .p2(i[88:73]), .coin1(i[96:89]), .coin2(i[104:97]), .test(i[105]));
    assign q[41:10] = fout_q;
    assign q[47:42] = i[109:104];
endmodule
