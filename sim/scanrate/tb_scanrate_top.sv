// tb_scanrate_top.sv: aw_scanrate.sv with a short second (1000 clocks) and short waits, for tb_scanrate.cpp; the NAOMI's
// bits (Naomi.sv: Switch 29, kept 30)
module tb_scanrate_top
(
	input              clk,
	input      [127:0] status,
	input              osd,
	output             out31,
	output             pend,
	output     [127:0] status_in,
	output             status_set,
	output             info_req,
	output       [7:0] info
);
	aw_scanrate #(.SW(29), .OK(30), .TRIG((128'd1 << 0) | (128'd1 << 11) | (128'd1 << 12)), .SEC(27'd1000), .WAITB(4), .HOLDB(6)) u
	(
		.clk, .status, .osd, .out31, .pend, .status_in, .status_set, .info_req, .info
	);
endmodule
