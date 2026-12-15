# VestaRV: clock constraints for the fpga_default bring-up cut, out of context.
#
# TEMPLATE. No board is tracked in this repository, so every device pin below is
# a placeholder and the PACKAGE_PIN / IOSTANDARD lines are commented out. What is
# NOT a placeholder is the clock structure: the primary clocks, the generated
# clocks the design builds out of them, and which of those are multiplexed and
# therefore mutually exclusive.
#
# Read with implementations/fpga/synth/README.md and hdl/fpga/README.md. The
# design takes 6 of the 32 BUFGCTRL sites on an Artix-7: one behind each of the
# five ClockMuxGlitchFree instances and one in i2c0's ClkDivPower2.
#
# WHERE THE CLOCK ENTERS. There is no dedicated clock port on MCU. HFXT and LFXT
# are GPIO0 pins: P1.5 and P1.4, i.e. prt1_in[5] and prt1_in[4] (MemoryMap.vhd,
# pnum_gpio0_hfxt / pnum_gpio0_lfxt). On a board both must land on a
# clock-capable (MRCC or SRCC) pin.

# ---------------------------------------------------------------------------
# 1. Primary clocks
# ---------------------------------------------------------------------------
# 24 MHz on the HFXT pad. SYS_CLK_CR resets to zero, which selects clk_hfxt for
# both MCLK and SMCLK, so this is the clock the design runs on out of reset and
# it is the one every bench in the tree models. On a board it comes out of an
# MMCM (implementations/fpga/synth/mmcm_24mhz.vhd) rather than off the oscillator
# directly, because a board crystal is rarely 24 MHz and the firmware's UART
# divisors are written against that number.
create_clock -name clk_hfxt_pad -period 41.667 [get_ports {prt1_in[5]}]

# 32.768 kHz on the LFXT pad. Tie it low on a board that has no watch crystal and
# the whole lfxt branch folds away, taking one mux input with it.
create_clock -name clk_lfxt_pad -period 30517.578 [get_ports {prt1_in[4]}]

# The two DCOs need no primary clock. hdl/fpga/analog_stubs.vhd ties
# OscillatorCurrentStarved's output to '0', so clk_dco0 and clk_dco1 are
# constants and both source-mux slices fold. It is also why firmware that
# selects a DCO stops the clock it is running on.

# I2C0 is a bus slave: its receive path is clocked by the wires, not by MCLK.
# SPI0's slave path is clocked by SCK. Frequencies are the bus maxima, not
# anything the design chooses.
# create_clock -name i2c0_scl -period 2500.0 [get_ports {prt2_in[0]}]
# create_clock -name spi0_sck -period 100.0  [get_ports {prt1_in[3]}]

# ---------------------------------------------------------------------------
# 2. The enable-gated clocks: none, they are clock enables now
# ---------------------------------------------------------------------------
# Each ClkGate in hdl/fpga/ is a latch and an AND with its clock input marked
# GATED_CLOCK, and synth_design -gated_clock_conversion on moves its enable onto
# the CE pins of the flops it clocks. The gated domain is then its source
# clock's own net, so there is nothing to declare and nothing comes out of the
# BUFGCTRL budget. i2c0's CGMaster is ClkDivPower2's output gate and is still a
# BUFGCE.
#
# A gate keeps its latch and AND in fabric on any branch whose load is not a
# flop clock pin. Eight do in this configuration:
#
#   system0: cg_clk_hfxt cg_clk_lfxt cg_smclk
#   hart0:   core/cg_clk_cpu adddec0/gen_flash_clk.cg_flash
#   timer0:  clock_gate_timer
#   spi0:    cg_clk_baud_src cg_clk_baud
#
# cg_clk_hfxt and cg_clk_lfxt feed ClockMuxGlitchFree, so they fold into the
# mux's AND-OR in front of its BUFG, and the generated clocks below take the pad
# ports as their source. check_gated_clocks.tcl lists these latches and every
# flop clock pin that is still LUT-driven after synthesis; a board build sources
# guard_fabric_gates.tcl to make the eight glitch-free.
#
# adddec's other two memory gates and all sixteen peripheral gates are
# unconnected inside hart_tile (hdl/common/hart_tile.vhd:299 declares clk_periph
# and nothing reads it), so synthesis removes them and they cost nothing.

# ---------------------------------------------------------------------------
# 3. Generated clocks: the five multiplexed ones
# ---------------------------------------------------------------------------
# hdl/fpga/ClockMuxGlitchFree.vhd is a one-hot fabric mux into ONE ClkBuf, so
# each instance has several masters and one output pin. The SDC form for that is
# one generated clock per master with -add, plus a clock group saying only one is
# ever live.
#
# -divide_by 1 on the two divider muxes is deliberate and conservative: the
# divisor is a runtime register field (SYS_CLK_DIV_CR, 1 to 128), so the fastest
# selectable clock is the one timing has to close at.

# smclk_undiv: HFXT or LFXT.
create_generated_clock -name smclk_undiv_hfxt -source [get_ports {prt1_in[5]}] \
	-divide_by 1 [get_pins system0/smclk_mux/ob/buf/O]
create_generated_clock -name smclk_undiv_lfxt -source [get_ports {prt1_in[4]}] \
	-divide_by 1 -add -master_clock clk_lfxt_pad [get_pins system0/smclk_mux/ob/buf/O]

# smclk: smclk_undiv divided by 1 to 128.
create_generated_clock -name smclk -source [get_pins system0/smclk_mux/ob/buf/O] \
	-divide_by 1 [get_pins system0/smclk_divider_mux/ob/buf/O]

# mclk_undiv: HFXT or SMCLK. ClkIn(1) of this mux is smclk, so MCLK can be a
# divided SMCLK and the two trees are not independent.
create_generated_clock -name mclk_undiv_hfxt -source [get_ports {prt1_in[5]}] \
	-divide_by 1 [get_pins system0/mclk_mux/ob/buf/O]
create_generated_clock -name mclk_undiv_smclk -source [get_pins system0/smclk_divider_mux/ob/buf/O] \
	-divide_by 1 -add -master_clock smclk [get_pins system0/mclk_mux/ob/buf/O]

# mclk: mclk_undiv divided by 1 to 128. This is the CPU and bus clock.
create_generated_clock -name mclk -source [get_pins system0/mclk_mux/ob/buf/O] \
	-divide_by 1 [get_pins system0/mclk_div_mux/ob/buf/O]

# TIMER0's source mux: SMCLK, MCLK, LFXT or HFXT.
create_generated_clock -name t0_src_smclk -source [get_pins system0/smclk_divider_mux/ob/buf/O] \
	-divide_by 1 [get_pins timer0/clk_mux/ob/buf/O]
create_generated_clock -name t0_src_mclk -source [get_pins system0/mclk_div_mux/ob/buf/O] \
	-divide_by 1 -add -master_clock mclk [get_pins timer0/clk_mux/ob/buf/O]
create_generated_clock -name t0_src_lfxt -source [get_ports {prt1_in[4]}] \
	-divide_by 1 -add -master_clock clk_lfxt_pad [get_pins timer0/clk_mux/ob/buf/O]
create_generated_clock -name t0_src_hfxt -source [get_ports {prt1_in[5]}] \
	-divide_by 1 -add -master_clock clk_hfxt_pad [get_pins timer0/clk_mux/ob/buf/O]

# Only one slice of any mux is ever selected, so the alternatives must not be
# timed against each other.
set_clock_groups -logically_exclusive \
	-group [get_clocks smclk_undiv_hfxt] -group [get_clocks smclk_undiv_lfxt]
set_clock_groups -logically_exclusive \
	-group [get_clocks mclk_undiv_hfxt] -group [get_clocks mclk_undiv_smclk]
set_clock_groups -logically_exclusive \
	-group [get_clocks t0_src_smclk] -group [get_clocks t0_src_mclk] \
	-group [get_clocks t0_src_lfxt] -group [get_clocks t0_src_hfxt]

# HFXT and LFXT are separate oscillators with no phase relationship.
set_clock_groups -asynchronous -group [get_clocks clk_hfxt_pad] -group [get_clocks clk_lfxt_pad]

# ---------------------------------------------------------------------------
# 4. Generated clocks: the two fabric muxes with no buffer of their own
# ---------------------------------------------------------------------------
# These two are in hdl/common/ RTL, not in a cell hdl/fpga/ can substitute, and
# neither has a clock buffer in front of it. Vivado promotes them itself and
# warns; the properties below say to expect it.
#
#   hart0/ram_clk      hart_tile.vhd:759, tx_ext_clk or clk_mem(1). The RTL's own
#                      comment argues both inputs are low at every switch instant,
#                      so it is genuinely glitch-free and needs no interlock.
#   timer0/timer_clock TIMER.vhd, clock_source or one of twelve prescaler taps.
set_property -quiet CLOCK_DEDICATED_ROUTE FALSE [get_nets -hierarchical -quiet -filter {NAME =~ */ram_clk}]
set_property -quiet CLOCK_DEDICATED_ROUTE FALSE [get_nets -hierarchical -quiet -filter {NAME =~ */timer_clock}]

create_generated_clock -name t0_clk -source [get_pins timer0/clk_mux/ob/buf/O] \
	-divide_by 1 [get_nets timer0/timer_clock]

# ---------------------------------------------------------------------------
# 5. Fabric-driven clock buffer inputs
# ---------------------------------------------------------------------------
# Every ClkBuf in hdl/fpga/ClockMuxGlitchFree.vhd is fed by a LUT, which Vivado
# refuses to place on the dedicated clock route without being told.
set_property -quiet CLOCK_DEDICATED_ROUTE FALSE \
	[get_nets -hierarchical -quiet -filter {NAME =~ */ob/Muxed}]

# ---------------------------------------------------------------------------
# 6. Asynchronous inputs
# ---------------------------------------------------------------------------
# resetn_in is a pad, asynchronous by construction, and SYSTEM.vhd releases it
# through its own two-stage synchronizer (SYSTEM.vhd:222).
set_false_path -from [get_ports resetn_in]
