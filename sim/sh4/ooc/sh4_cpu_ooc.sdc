# 100 MHz: the single-issue soft SH-4 the profile sized the games for (workload.md); HS3: 74-82 MHz in static timing,
# 103 MHz on boards
create_clock -name clk -period 10.0 [get_ports clk]
derive_clock_uncertainty
set_false_path -from [get_ports {rst_n si}]
set_false_path -to [get_ports so]
