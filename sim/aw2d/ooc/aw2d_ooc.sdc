# 81 MHz: six times the 13.5 MHz pixel clock of the 15 kHz picture
create_clock -name clk -period 12.345 [get_ports clk]
derive_clock_uncertainty
set_false_path -from [get_ports {rst_n si}]
set_false_path -to [get_ports so]
