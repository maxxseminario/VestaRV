# VestaRV core: clock, pin timing and reset. LibreLane sets the variables from config.yaml.
create_clock [get_ports $::env(CLOCK_PORT)] -name clk -period $::env(CLOCK_PERIOD)
set_clock_uncertainty $::env(CLOCK_UNCERTAINTY_CONSTRAINT) [get_clocks clk]

set io_delay [expr {$::env(CLOCK_PERIOD) * $::env(IO_DELAY_CONSTRAINT) / 100.0}]
set_input_delay $io_delay -clock clk [all_inputs -no_clocks]
set_output_delay $io_delay -clock clk [all_outputs]

# OUTPUT_CAP_LOAD is in fF.
set_load [expr {$::env(OUTPUT_CAP_LOAD) / 1000.0}] [all_outputs]

# resetn is asynchronous.
set_false_path -from [get_ports resetn]
