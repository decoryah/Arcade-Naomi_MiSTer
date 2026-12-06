# 100 MHz: about what a soft SH-4 can reach (HS3: 75 MHz in static timing, 103 MHz on boards)
create_clock -name clk -period 10.0 [get_ports clk]
derive_clock_uncertainty
set_false_path -from [get_ports {rst_n si}]
set_false_path -to [get_ports so]
