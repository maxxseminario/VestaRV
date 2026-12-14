# VestaRV: constraints for nexys_video_1hart, the fpga_default chip on the Digilent
# Nexys Video (xc7a200tsbg484-1).
#
# The pins are the board's, from Digilent's master XDC. The clock structure is
# implementations/fpga/synth/fpga_default_ooc.xdc with three changes a board
# makes: every path gains the chip/mcu0/ prefix, the HFXT pad clock is the
# output of the board's MMCM cascade, and the LFXT clocks are gone because this board
# ties LFXT low.

# ---------------------------------------------------------------------------
# 1. Pins
# ---------------------------------------------------------------------------
set_property -dict { PACKAGE_PIN R4    IOSTANDARD LVCMOS33 } [get_ports { clk }]
set_property -dict { PACKAGE_PIN G4    IOSTANDARD LVCMOS15 } [get_ports { cpu_resetn }]
set_property -dict { PACKAGE_PIN E22   IOSTANDARD LVCMOS12 } [get_ports { sw0 }]
set_property -dict { PACKAGE_PIN T14   IOSTANDARD LVCMOS25 } [get_ports { led0 }]
set_property -dict { PACKAGE_PIN T15   IOSTANDARD LVCMOS25 } [get_ports { led1 }]
set_property -dict { PACKAGE_PIN Y13   IOSTANDARD LVCMOS25 } [get_ports { led7 }]
set_property -dict { PACKAGE_PIN V18   IOSTANDARD LVCMOS33 } [get_ports { uart_tx_in }]
set_property -dict { PACKAGE_PIN AA19  IOSTANDARD LVCMOS33 } [get_ports { uart_rx_out }]
# Pmod JB, top row: the SPI flash. The pull-ups keep CS and MISO defined with no
# flash fitted, so the boot ROM reads ones and not noise.
set_property -dict { PACKAGE_PIN V9    IOSTANDARD LVCMOS33 PULLUP true } [get_ports { jb_cs_n }]
set_property -dict { PACKAGE_PIN V8    IOSTANDARD LVCMOS33 } [get_ports { jb_mosi }]
set_property -dict { PACKAGE_PIN V7    IOSTANDARD LVCMOS33 PULLUP true } [get_ports { jb_miso }]
set_property -dict { PACKAGE_PIN W7    IOSTANDARD LVCMOS33 } [get_ports { jb_sck }]

set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property CFGBVS VCCO [current_design]

# ---------------------------------------------------------------------------
# 2. Primary clock
# ---------------------------------------------------------------------------
# The board oscillator. Vivado derives the MMCM cascade's output clock from it,
# 1 MHz at the default HfxtDiv, so nothing below names the HFXT period.
create_clock -name sys_clk_pin -period 10.000 [get_ports { clk }]
set hfxt [get_clocks -of_objects [get_pins clk_src/out_buf/O]]

# ---------------------------------------------------------------------------
# 3. Generated clocks: one per selectable source at each clock mux
# ---------------------------------------------------------------------------
# hdl/fpga/ClockMuxGlitchFree.vhd is a one-hot fabric mux into ONE ClkBuf, so
# each instance has several masters and one output pin: one generated clock per
# master with -add, and a clock group saying only one is ever live. With LFXT
# tied low the SMCLK source mux has one live master, HFXT.
create_generated_clock -name smclk_undiv -source [get_pins clk_src/out_buf/O] -divide_by 1 \
	[get_pins chip/mcu0/system0/smclk_mux/ob/buf/O]
create_generated_clock -name smclk -source [get_pins chip/mcu0/system0/smclk_mux/ob/buf/O] -divide_by 1 \
	[get_pins chip/mcu0/system0/smclk_divider_mux/ob/buf/O]
create_generated_clock -name mclk_undiv_hfxt -source [get_pins clk_src/out_buf/O] -divide_by 1 \
	[get_pins chip/mcu0/system0/mclk_mux/ob/buf/O]
create_generated_clock -name mclk_undiv_smclk -source [get_pins chip/mcu0/system0/smclk_divider_mux/ob/buf/O] -divide_by 1 \
	-add -master_clock smclk [get_pins chip/mcu0/system0/mclk_mux/ob/buf/O]
create_generated_clock -name mclk -source [get_pins chip/mcu0/system0/mclk_mux/ob/buf/O] -divide_by 1 \
	[get_pins chip/mcu0/system0/mclk_div_mux/ob/buf/O]
create_generated_clock -name t0_src_smclk -source [get_pins chip/mcu0/system0/smclk_divider_mux/ob/buf/O] -divide_by 1 \
	[get_pins chip/mcu0/timer0/clk_mux/ob/buf/O]
create_generated_clock -name t0_src_mclk -source [get_pins chip/mcu0/system0/mclk_div_mux/ob/buf/O] -divide_by 1 \
	-add -master_clock mclk [get_pins chip/mcu0/timer0/clk_mux/ob/buf/O]
create_generated_clock -name t0_src_hfxt -source [get_pins clk_src/out_buf/O] -divide_by 1 \
	-add -master_clock $hfxt [get_pins chip/mcu0/timer0/clk_mux/ob/buf/O]
set_clock_groups -logically_exclusive -group [get_clocks mclk_undiv_hfxt] -group [get_clocks mclk_undiv_smclk]
set_clock_groups -logically_exclusive \
	-group [get_clocks t0_src_smclk] -group [get_clocks t0_src_mclk] -group [get_clocks t0_src_hfxt]

# TIMER0 counts on timer_clock, its source or one of twelve prescaler taps,
# chosen by a fabric mux with no buffer of its own.
set_property -quiet CLOCK_DEDICATED_ROUTE FALSE [get_nets -hierarchical -quiet -filter {NAME =~ */timer_clock}]
create_generated_clock -name t0_clk -source [get_pins chip/mcu0/timer0/clk_mux/ob/buf/O] -divide_by 1 \
	[get_nets chip/mcu0/timer0/timer_clock]

# Every ClkBuf in hdl/fpga/ClockMuxGlitchFree.vhd is fed by a LUT, which Vivado
# refuses to place on the dedicated clock route without being told.
set_property -quiet CLOCK_DEDICATED_ROUTE FALSE [get_nets -hierarchical -quiet -filter {NAME =~ */ob/Muxed}]

# ---------------------------------------------------------------------------
# 4. Clock families
# ---------------------------------------------------------------------------
# Two families, asynchronous to each other: the bus and peripheral clocks, and
# the timer's clocks. hdl/common/cdc/cdc_manifest.json has the timer as a domain
# of its own whose crossings go through named synchronizers, and the CDC census
# is what checks them. On this part timer_clock leaves divider flops and a LUT
# about 20 ns behind MCLK; timed as one clock with it, the crossings report hold
# violations of up to -22 ns on synchronizer inputs and quasi-static
# configuration bits, which the router cannot repair. Paths inside each family
# stay fully timed.
#
# MCLK and SMCLK stay in ONE family. Both come from HFXT through the clock
# muxes, so they are synchronous, and the paths between them are real: declared
# asynchronous, hold failures of about -7 ns between them go unreported and
# UART0 drops start bits at random.
set_clock_groups -asynchronous \
	-group [get_clocks [list $hfxt mclk mclk_undiv_hfxt mclk_undiv_smclk smclk smclk_undiv]] \
	-group [get_clocks {t0_clk t0_src_hfxt t0_src_mclk t0_src_smclk}]

# ---------------------------------------------------------------------------
# 5. Asynchronous inputs and outputs
# ---------------------------------------------------------------------------
# The chip's reset is asynchronous by construction and SYSTEM.vhd releases it
# through its own synchronizer. Here it leaves the board top's reset flop.
set_false_path -from [get_cells {rst_sync_reg[2]}]

# The HFXT pad is GPIO0 pin P0.5, so the clock also reaches that pin's input
# synchronizer and is sampled there as data. Nothing reads the bit.
set_false_path -to [get_pins {chip/mcu0/gpio0/u_sync_prt_in/stage_reg[0][5]/D}]

# Board I/O has no timing relationship to the chip clocks.
set_false_path -from [get_ports { cpu_resetn sw0 uart_tx_in jb_miso }]
set_false_path -to   [get_ports { led0 led1 led7 uart_rx_out jb_cs_n jb_mosi jb_sck }]
