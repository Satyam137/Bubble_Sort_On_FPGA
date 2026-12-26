set_property PACKAGE_PIN W5 [get_ports clk_100mhz]
set_property IOSTANDARD LVCMOS33 [get_ports clk_100mhz]

set_property PACKAGE_PIN V17 [get_ports rst_n]
set_property IOSTANDARD LVCMOS33 [get_ports rst_n]

# USB-UART: B18 = data from the PC, A18 = data to the PC
set_property PACKAGE_PIN B18 [get_ports uart_rx_serial]
set_property IOSTANDARD LVCMOS33 [get_ports uart_rx_serial]

set_property PACKAGE_PIN A18 [get_ports uart_tx_serial]
set_property IOSTANDARD LVCMOS33 [get_ports uart_tx_serial]

create_clock -period 10.000 -name clk_100mhz -waveform {0.000 5.000} -add clk_100mhz

# Asynchronous pins: the inputs go through 2-flip-flop synchronizers and the
# UART output is far slower than the clock, so there is nothing to time.
set_false_path -from [get_ports {rst_n uart_rx_serial}]
set_false_path -to   [get_ports uart_tx_serial]

# ---------------------------------------------------------------------------
# Parallel engine only (PARALLEL_SORT = 1).
# Its bubble sort is one combinational pass (sorter_in -> out). The engine
# holds sorter_in stable for SORT_CYCLES clocks before pulsing `load`, so this
# path is given SORT_CYCLES clock periods (30 ns at SORT_CYCLES = 3).
# Measured on xc7a35t-1: the 5 x 16-bit network needs ~22.4 ns, so 2 cycles
# (20 ns) is NOT enough.
# Keep -setup equal to SORT_CYCLES and -hold equal to SORT_CYCLES - 1.
# -quiet: with the serial engine these cells do not exist and the lines do
# nothing.
# ---------------------------------------------------------------------------
set_multicycle_path -quiet -setup 3 \
    -from [get_cells -quiet -hierarchical -filter {NAME =~ *engine/sorter_in_reg*}] \
    -to   [get_cells -quiet -hierarchical -filter {NAME =~ *sorter_inst/out_reg*}]
set_multicycle_path -quiet -hold 2 \
    -from [get_cells -quiet -hierarchical -filter {NAME =~ *engine/sorter_in_reg*}] \
    -to   [get_cells -quiet -hierarchical -filter {NAME =~ *sorter_inst/out_reg*}]
