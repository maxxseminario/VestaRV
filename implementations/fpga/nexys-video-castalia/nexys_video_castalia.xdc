# VestaRV: constraints for nexys_video_castalia, Castalia with its five harts on
# the Digilent Nexys Video (xc7a200tsbg484-1).
#
# The pins are the board's, from Digilent's master XDC. The clock structure is
# the chip's own, under the chip/mcu0/ prefix, timed in the one configuration
# the chip resets to; section 3 says why. The HFXT pad clock is the output of
# the board's MMCM cascade and LFXT is the board top's lfxt_gen flop.

# ---------------------------------------------------------------------------
# 1. Pins
# ---------------------------------------------------------------------------
set_property -dict { PACKAGE_PIN R4    IOSTANDARD LVCMOS33 } [get_ports { clk }]
set_property -dict { PACKAGE_PIN G4    IOSTANDARD LVCMOS15 } [get_ports { cpu_resetn }]
set_property -dict { PACKAGE_PIN E22   IOSTANDARD LVCMOS12 } [get_ports { sw0 }]
set_property -dict { PACKAGE_PIN T14   IOSTANDARD LVCMOS25 } [get_ports { led0 }]
set_property -dict { PACKAGE_PIN T15   IOSTANDARD LVCMOS25 } [get_ports { led1 }]
set_property -dict { PACKAGE_PIN T16   IOSTANDARD LVCMOS25 } [get_ports { led2 }]
set_property -dict { PACKAGE_PIN U16   IOSTANDARD LVCMOS25 } [get_ports { led3 }]
set_property -dict { PACKAGE_PIN V15   IOSTANDARD LVCMOS25 } [get_ports { led4 }]
set_property -dict { PACKAGE_PIN W16   IOSTANDARD LVCMOS25 } [get_ports { led5 }]
set_property -dict { PACKAGE_PIN W15   IOSTANDARD LVCMOS25 } [get_ports { led6 }]
set_property -dict { PACKAGE_PIN Y13   IOSTANDARD LVCMOS25 } [get_ports { led7 }]
set_property -dict { PACKAGE_PIN V18   IOSTANDARD LVCMOS33 } [get_ports { uart_tx_in }]
set_property -dict { PACKAGE_PIN AA19  IOSTANDARD LVCMOS33 } [get_ports { uart_rx_out }]

# Pmod JA: JTAG on JA1 to JA4 and JA7, UART1 on JA8 and JA9, T0CMP1 on JA10.
# TCK and TRSTn are pulled down, so with no probe attached the debug transport
# stays in reset. TMS and TDI are pulled up, their IEEE 1149.1 idle levels, and
# RX1 is pulled up as an idle UART line is.
set_property -dict { PACKAGE_PIN AB22  IOSTANDARD LVCMOS33 PULLDOWN true } [get_ports { ja[0] }]
set_property -dict { PACKAGE_PIN AB21  IOSTANDARD LVCMOS33 PULLUP true   } [get_ports { ja[1] }]
set_property -dict { PACKAGE_PIN AB20  IOSTANDARD LVCMOS33 PULLUP true   } [get_ports { ja[2] }]
set_property -dict { PACKAGE_PIN AB18  IOSTANDARD LVCMOS33 } [get_ports { ja[3] }]
set_property -dict { PACKAGE_PIN Y21   IOSTANDARD LVCMOS33 PULLDOWN true } [get_ports { ja[4] }]
set_property -dict { PACKAGE_PIN AA21  IOSTANDARD LVCMOS33 } [get_ports { ja[5] }]
set_property -dict { PACKAGE_PIN AA20  IOSTANDARD LVCMOS33 PULLUP true   } [get_ports { ja[6] }]
set_property -dict { PACKAGE_PIN AA18  IOSTANDARD LVCMOS33 } [get_ports { ja[7] }]
# Pmod JB: the SPI flash on the top row, SPI1 on the bottom row. The pull-ups
# keep each CS and MISO defined with nothing fitted, so the boot ROM reads ones
# and not noise.
set_property -dict { PACKAGE_PIN V9    IOSTANDARD LVCMOS33 PULLUP true } [get_ports { jb[0] }]
set_property -dict { PACKAGE_PIN V8    IOSTANDARD LVCMOS33 } [get_ports { jb[1] }]
set_property -dict { PACKAGE_PIN V7    IOSTANDARD LVCMOS33 PULLUP true } [get_ports { jb[2] }]
set_property -dict { PACKAGE_PIN W7    IOSTANDARD LVCMOS33 } [get_ports { jb[3] }]
set_property -dict { PACKAGE_PIN W9    IOSTANDARD LVCMOS33 PULLUP true } [get_ports { jb[4] }]
set_property -dict { PACKAGE_PIN Y9    IOSTANDARD LVCMOS33 } [get_ports { jb[5] }]
set_property -dict { PACKAGE_PIN Y8    IOSTANDARD LVCMOS33 PULLUP true } [get_ports { jb[6] }]
set_property -dict { PACKAGE_PIN Y7    IOSTANDARD LVCMOS33 } [get_ports { jb[7] }]
# Pmod JC: I2C0 and I2C1 on the top row, pulled up as the bus needs, and DTP0 to
# DTP3 on the bottom row.
set_property -dict { PACKAGE_PIN Y6    IOSTANDARD LVCMOS33 PULLUP true } [get_ports { jc[0] }]
set_property -dict { PACKAGE_PIN AA6   IOSTANDARD LVCMOS33 PULLUP true } [get_ports { jc[1] }]
set_property -dict { PACKAGE_PIN AA8   IOSTANDARD LVCMOS33 PULLUP true } [get_ports { jc[2] }]
set_property -dict { PACKAGE_PIN AB8   IOSTANDARD LVCMOS33 PULLUP true } [get_ports { jc[3] }]
set_property -dict { PACKAGE_PIN R6    IOSTANDARD LVCMOS33 } [get_ports { jc[4] }]
set_property -dict { PACKAGE_PIN T6    IOSTANDARD LVCMOS33 } [get_ports { jc[5] }]
set_property -dict { PACKAGE_PIN AB7   IOSTANDARD LVCMOS33 } [get_ports { jc[6] }]
set_property -dict { PACKAGE_PIN AB6   IOSTANDARD LVCMOS33 } [get_ports { jc[7] }]
# Pmod JXADC as digital I/O: P4.0 to P4.3 on pins 1 to 4, P4.4 to P4.7 on pins 7
# to 10. JXADC is on bank 15, whose VCCO is the board's VADJ rail, 1.2 V at
# power-up. So these pads swing 1.2 V and are LVCMOS12; Digilent's master XDC
# labels them LVCMOS33.
set_property -dict { PACKAGE_PIN J14   IOSTANDARD LVCMOS12 } [get_ports { jxadc[0] }]
set_property -dict { PACKAGE_PIN H13   IOSTANDARD LVCMOS12 } [get_ports { jxadc[1] }]
set_property -dict { PACKAGE_PIN G15   IOSTANDARD LVCMOS12 } [get_ports { jxadc[2] }]
set_property -dict { PACKAGE_PIN J15   IOSTANDARD LVCMOS12 } [get_ports { jxadc[3] }]
set_property -dict { PACKAGE_PIN H14   IOSTANDARD LVCMOS12 } [get_ports { jxadc[4] }]
set_property -dict { PACKAGE_PIN G13   IOSTANDARD LVCMOS12 } [get_ports { jxadc[5] }]
set_property -dict { PACKAGE_PIN G16   IOSTANDARD LVCMOS12 } [get_ports { jxadc[6] }]
set_property -dict { PACKAGE_PIN H15   IOSTANDARD LVCMOS12 } [get_ports { jxadc[7] }]

set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property CFGBVS VCCO [current_design]

# ---------------------------------------------------------------------------
# 2. Primary clocks
# ---------------------------------------------------------------------------
# The board oscillator. Vivado derives the MMCM's output clock from it, at
# whatever HfxtDiv the build sets, so nothing below names the HFXT period.
create_clock -name sys_clk_pin -period 10.000 [get_ports { clk }]
set hfxt [get_clocks -of_objects [get_pins clk_src/out_buf/O]]

# JTAG: TCK from the probe on JA1, 10 MHz at most. The debug transport carries
# every crossing into MCLK through its own synchronizers.
create_clock -name tck -period 100.000 [get_ports { ja[0] }]
# JA1 is not a clock-capable pin and TCK reaches its flops through a BUFG, so the
# hop from the input buffer to the BUFG is routed in fabric; without this the
# placer stops on PLCK-12. At 10 MHz the added delay does not matter. The net
# exists only after synthesis, hence -quiet.
set_property -quiet CLOCK_DEDICATED_ROUTE FALSE [get_nets -quiet {ja_IBUF[0]}]

# ---------------------------------------------------------------------------
# 3. The chip's clock tree, in the configuration it resets to
# ---------------------------------------------------------------------------
# SYS_CLK_CR resets to zero and the boot ROM writes zero to it: MCLK is HFXT / 1,
# SMCLK is HFXT / 1, and both timers count on SMCLK. The case analysis below
# holds each hdl/fpga/ClockMuxGlitchFree.vhd on its reset leg through the mux's
# own one-hot select register, SelQQ, so the timer follows each clock down the
# one leg it takes.
#
# One configuration and not a generated clock per mux leg, as
# implementations/fpga/synth/fpga_default_ooc.xdc and the one-hart board have
# it, because this board drives LFXT, so every leg is live, and the per-leg form
# then misleads the timer. For each clock it takes the LONGEST route through
# the tree as the late arrival, chaining legs that are never selected together:
# HFXT, the LFXT generator, the LFXT gate's latch, the SMCLK mux, the SMCLK
# divider's flop, the MCLK mux, the MCLK divider's flop. On this part that is
# 26.5 ns for MCLK against 5.8 ns for SMCLK, a 20 ns skew between two clocks
# that are each two buffers from HFXT, and the router adds 12 to 19 ns of wire
# to thousands of pins to repair hold violations that do not exist.
#
# The other legs are not timed. hdl/fpga/README.md already limits a board to
# switching the MCLK and SMCLK sources at reset. A divider setting other than
# / 1 delays its clock by one flop and two LUTs, about 2 ns, which the hold
# margin below covers. MCLK sourced from SMCLK is two more buffers and is not
# covered.
set_case_analysis 1 [get_pins {chip/mcu0/system0/smclk_mux/SelQQ_reg[0]/Q}]
set_case_analysis 0 [get_pins {chip/mcu0/system0/smclk_mux/SelQQ_reg[1]/Q}]
set_case_analysis 1 [get_pins {chip/mcu0/system0/smclk_divider_mux/SelQQ_reg[0]/Q}]
set_case_analysis 0 [get_pins {chip/mcu0/system0/smclk_divider_mux/SelQQ_reg[1]/Q chip/mcu0/system0/smclk_divider_mux/SelQQ_reg[2]/Q chip/mcu0/system0/smclk_divider_mux/SelQQ_reg[3]/Q chip/mcu0/system0/smclk_divider_mux/SelQQ_reg[4]/Q chip/mcu0/system0/smclk_divider_mux/SelQQ_reg[5]/Q chip/mcu0/system0/smclk_divider_mux/SelQQ_reg[6]/Q chip/mcu0/system0/smclk_divider_mux/SelQQ_reg[7]/Q}]
set_case_analysis 1 [get_pins {chip/mcu0/system0/mclk_mux/SelQQ_reg[0]/Q}]
set_case_analysis 0 [get_pins {chip/mcu0/system0/mclk_mux/SelQQ_reg[1]/Q}]
set_case_analysis 1 [get_pins {chip/mcu0/system0/mclk_div_mux/SelQQ_reg[0]/Q}]
set_case_analysis 0 [get_pins {chip/mcu0/system0/mclk_div_mux/SelQQ_reg[1]/Q chip/mcu0/system0/mclk_div_mux/SelQQ_reg[2]/Q chip/mcu0/system0/mclk_div_mux/SelQQ_reg[3]/Q chip/mcu0/system0/mclk_div_mux/SelQQ_reg[4]/Q chip/mcu0/system0/mclk_div_mux/SelQQ_reg[5]/Q chip/mcu0/system0/mclk_div_mux/SelQQ_reg[6]/Q chip/mcu0/system0/mclk_div_mux/SelQQ_reg[7]/Q}]
set_case_analysis 1 [get_pins {chip/mcu0/timer0/clk_mux/SelQQ_reg[0]/Q}]
set_case_analysis 0 [get_pins {chip/mcu0/timer0/clk_mux/SelQQ_reg[1]/Q chip/mcu0/timer0/clk_mux/SelQQ_reg[2]/Q chip/mcu0/timer0/clk_mux/SelQQ_reg[3]/Q}]
set_case_analysis 1 [get_pins {chip/mcu0/timer1/clk_mux/SelQQ_reg[0]/Q}]
set_case_analysis 0 [get_pins {chip/mcu0/timer1/clk_mux/SelQQ_reg[1]/Q chip/mcu0/timer1/clk_mux/SelQQ_reg[2]/Q chip/mcu0/timer1/clk_mux/SelQQ_reg[3]/Q}]

# The two clocks every chip flop but the timers' runs on, named at their final
# buffers. Each has one path from the clock source now.
create_generated_clock -name smclk -source [get_pins clk_src/out_buf/O] -divide_by 1 \
	[get_pins chip/mcu0/system0/smclk_divider_mux/ob/buf/O]
create_generated_clock -name mclk -source [get_pins clk_src/out_buf/O] -divide_by 1 \
	[get_pins chip/mcu0/system0/mclk_div_mux/ob/buf/O]
set_clock_uncertainty -hold 2.500 -from [get_clocks mclk]  -to [get_clocks smclk]
set_clock_uncertainty -hold 2.500 -from [get_clocks smclk] -to [get_clocks mclk]

# A ClkGate left in fabric is a latch and an AND. The clock reaches the AND
# directly and, as far as the timer can tell, also through the latch, G to Q.
# The second route is the enable, not the clock.
set_clock_sense -quiet -stop_propagation [get_pins -quiet -hierarchical -filter {NAME =~ */ClkSync_reg/Q}]

# LFXT: lfxt_gen's flop toggles every 366.2 HFXT edges, so one LFXT period is
# 732 HFXT periods. The chip treats it as asynchronous to HFXT.
create_generated_clock -name clk_lfxt -source [get_pins lfxt_src/q_reg/C] -divide_by 732 [get_pins lfxt_src/q_reg/Q]

# The timers. Each has its own source mux and buffer, on SMCLK here and on LFXT
# or MCLK by software, and counts on timer_clock, its source or one of the
# prescaler taps, chosen by a fabric mux with no buffer of its own.
create_generated_clock -name timer0_src -source [get_pins chip/mcu0/system0/smclk_divider_mux/ob/buf/O] -divide_by 1 \
	[get_pins chip/mcu0/timer0/clk_mux/ob/buf/O]
create_generated_clock -name timer1_src -source [get_pins chip/mcu0/system0/smclk_divider_mux/ob/buf/O] -divide_by 1 \
	[get_pins chip/mcu0/timer1/clk_mux/ob/buf/O]
create_generated_clock -name timer0_clk -source [get_pins chip/mcu0/timer0/clk_mux/ob/buf/O] -divide_by 1 \
	[get_nets chip/mcu0/timer0/timer_clock]
create_generated_clock -name timer1_clk -source [get_pins chip/mcu0/timer1/clk_mux/ob/buf/O] -divide_by 1 \
	[get_nets chip/mcu0/timer1/timer_clock]
set_property -quiet CLOCK_DEDICATED_ROUTE FALSE [get_nets -hierarchical -quiet -filter {NAME =~ */timer_clock}]

# Every ClkBuf in hdl/fpga/ClockMuxGlitchFree.vhd is fed by a LUT, which Vivado
# refuses to place on the dedicated clock route without being told.
set_property -quiet CLOCK_DEDICATED_ROUTE FALSE [get_nets -hierarchical -quiet -filter {NAME =~ */ob/Muxed}]

# ---------------------------------------------------------------------------
# 4. Clock families
# ---------------------------------------------------------------------------
# Five families, asynchronous to each other: the bus and peripheral clocks, each
# timer's two clocks, LFXT, and TCK. A timer meets the bus only through its
# synchronizers and its gate's latch, as it must when it counts on LFXT;
# hdl/common/cdc/cdc_manifest.json has it as a domain of its own, and the CDC
# census is what checks the crossings. Paths inside each family stay fully
# timed.
#
# MCLK and SMCLK stay in ONE family with HFXT. Both come from HFXT through the
# clock muxes, so they are synchronous, and the paths between them are real.
set_clock_groups -asynchronous \
	-group [get_clocks [list $hfxt smclk mclk]] \
	-group [get_clocks {timer0_src timer0_clk}] \
	-group [get_clocks {timer1_src timer1_clk}] \
	-group [get_clocks clk_lfxt] \
	-group [get_clocks tck]

# ---------------------------------------------------------------------------
# 5. Asynchronous inputs and outputs
# ---------------------------------------------------------------------------
# The chip's reset is asynchronous by construction and SYSTEM.vhd releases it
# through its own synchronizer. Here it leaves the board top's reset flops.
set_false_path -from [get_cells {rst_sync_reg[2] chip_resetn_reg}]

# The HFXT pad is GPIO0 pin P0.5, so the clock also reaches the two input
# synchronizers of that pin, GPIO0's and the event fabric's, and is sampled
# there as data. Timed, each is a hold violation of the clock tree's own depth,
# about 8 ns, which the router can repair only if placement leaves it a net to
# lengthen.
set_false_path -to [get_pins -quiet {chip/mcu0/gpio0/u_sync_prt_in/stage_reg[0][5]/D chip/mcu0/evfab0/u_sync_gpio0_evin/stage_reg[0][5]/D}]

# Board I/O has no timing relationship to the chip clocks.
set_false_path -from [get_ports { cpu_resetn sw0 uart_tx_in ja[1] ja[2] ja[4] ja[5] ja[6] ja[7] jb[*] jc[*] jxadc[*] }]
set_false_path -to   [get_ports { led0 led1 led2 led3 led4 led5 led6 led7 uart_rx_out ja[3] ja[5] ja[6] ja[7] jb[*] jc[*] jxadc[*] }]
