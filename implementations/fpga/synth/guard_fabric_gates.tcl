# VestaRV: makes every ClkGate that stayed in fabric glitch-free. Source after synth_design, before opt_design (in a
# GUI project it is opt_design's tcl.pre hook). A netlist edit only: no HDL changes, no clock buffers, nothing for gates
# whose loads all became clock enables (those have no latch left).
#
# Why. hdl/fpga/ClkGate.vhd is the simulation model of the clock-gating cell: a latch (transparent while ClkIn is low) and an AND. Gated-clock conversion
# turns the flops it clocks into clock enables; a gate that also has non-flop loads (a clock used as data: SCK, a clock
# mux input, the `not clk` of another gate) keeps its latch and AND in LUTs. In an ASIC cell or a simulator the latch and
# the AND see the same clock. In fabric they do not: the latch gate is a clock pin on the global network, the AND reads
# the clock as data, later, and for a gate behind another gate Vivado moves the latch onto the ROOT clock
# (G = root, GE = the upstream enable) while the AND stays on the gated copy, a LUT and a route later. In that gap the
# latch is already transparent while the AND is still on, so an enable that has just turned on leaks a runt pulse into a
# clock phase that was gated off. Seen on a Nexys Video with the five-hart Castalia: SPI0's baud gates behind SYSTEM's cg_smclk let
# the boot ROM's flash transfers "complete" in 3 cycles and read zeros.
#
# The guard. Per surviving gate, one flop F samples the same enable on the edge that STARTS the gate's active phase (the
# edge at which the latch closes), with the latch's own clock and gate-enable, and the gate's enable becomes
# latch AND F:
#   phase that should pass:    latch = 1 (frozen), F = 1 shortly after the edge   -> the pulse passes (its start a
#                                                                                     clock-to-Q later, its end cut by at
#                                                                                     most the gap)
#   phase that is gated off:   F = 0 for the whole phase and until the next start -> an early-opening latch cannot leak
# Which phases pass is unchanged: F holds exactly the value the latch froze. It holds for either sign of the gap.
#
# Checked here: every latch named */ClkSync_reg is an LDCE with a constant CLR; anything else is an error.
set gfg_n 0
foreach l [get_cells -quiet -hierarchical -filter {NAME =~ */ClkSync_reg && IS_PRIMITIVE}] {
	if {[get_property REF_NAME $l] ne "LDCE"} { error "guard_fabric_gates: $l is a [get_property REF_NAME $l], expected LDCE" }
	set q [get_nets -quiet -of_objects [get_pins $l/Q]]
	if {$q eq ""} { continue }
	set loads [get_pins -quiet -leaf -of_objects $q -filter {DIRECTION == IN}]
	if {[llength $loads] == 0} { continue }
	set par [get_property PARENT $l]
	set pre [expr {$par eq "" ? "" : "$par/"}]
	set clr [get_pins -quiet -leaf -of_objects [get_nets -of_objects [get_pins $l/CLR]] -filter {DIRECTION == OUT}]
	if {$clr eq "" || [get_property REF_NAME [get_cells -of_objects $clr]] ne "GND"} {
		error "guard_fabric_gates: $l has a live CLR; the guard assumes a plain enable latch"
	}
	# F: the latch is transparent while G is high (IS_G_INVERTED = 0) or low (1); it closes on the opposite edge, which is
	# the edge F samples on.
	set f ${pre}ClkGuard_reg
	create_cell -reference FDCE $f
	set_property INIT 1'b0 [get_cells $f]
	set ginv [expr {[get_property IS_G_INVERTED $l] in {1 1'b1 true TRUE}}]		;# unset reads as "": not inverted
	set_property IS_C_INVERTED [expr {$ginv ? "1'b0" : "1'b1"}] [get_cells $f]
	connect_net -hier -net [get_nets -of_objects [get_pins $l/G]]   -objects [get_pins $f/C]
	connect_net -hier -net [get_nets -of_objects [get_pins $l/GE]]  -objects [get_pins $f/CE]
	connect_net -hier -net [get_nets -of_objects [get_pins $l/D]]   -objects [get_pins $f/D]
	connect_net -hier -net [get_nets -of_objects [get_pins $l/CLR]] -objects [get_pins $f/CLR]
	# the guarded enable = latch AND F. The AND takes over the latch's own output net, so every load (wherever synthesis
	# put it in the hierarchy) keeps its net; the latch and F feed the AND on two new local nets.
	set a ${pre}ClkGuard_and
	create_cell -reference LUT2 $a
	set_property INIT 4'h8 [get_cells $a]
	create_net ${pre}ClkGuard
	create_net ${pre}ClkLatched
	set_property -quiet DONT_TOUCH false [get_nets -quiet -segments $q]
	disconnect_net -net $q -objects [get_pins $l/Q]
	connect_net -net ${pre}ClkLatched -objects [list [get_pins $l/Q] [get_pins $a/I0]]
	connect_net -net ${pre}ClkGuard   -objects [list [get_pins $f/Q] [get_pins $a/I1]]
	connect_net -net $q               -objects [get_pins $a/O]
	incr gfg_n
}
puts "guard_fabric_gates: $gfg_n fabric clock gate(s) guarded"
