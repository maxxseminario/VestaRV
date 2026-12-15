# VestaRV: post-synthesis census of clocks that are not on a clock network, and of every latch.
# Source after synth_design -gated_clock_conversion on, with the synthesized design open; writes $outdir/lut_clocks.rpt.
#
# LUT-driven clock pins. hdl/fpga/ClkGate.vhd is a latch and an AND with ClkIn marked GATED_CLOCK, and gated-clock
# conversion turns it into CE pins on the flops it clocks. A gate it could not convert, or any other logic used as a
# clock (a ripple divider, the emulation of an asynchronous load), leaves a LUT driving a clock pin: a fabric-routed
# clock. A gate that also drives a load that is not a flop keeps its LUT on that branch; Vivado's TIMING-14 names it, but
# that is not a clock pin and is not counted. Expected survivors: SYSTEM's oscillator source gates feed
# ClockMuxGlitchFree's AND-OR in front of its buffer, so those LUTs drive the buffer's I pin, not a clock pin.
#
# Latch census. Vivado's LATCH-1 only counts latches (the violation names no cells, so it cannot be waived per latch).
# This names and classifies every one:
#   ClkGate ICG latch  */ClkSync_reg: expected, one per gate that still has a non-flop load (Vivado may fold the
#                      transparent-low inversion into the LUT that drives G, so polarity is not checked here; the gate's
#                      behaviour is the simulation model's by construction, hdl/fpga/ClkGate.vhd)
#   async load         *_LDC: Vivado's emulation of a flop with an asynchronous load of a data value (async set and
#                      reset both live): latch + flops + mux, and the async control comes from logic
#   inferred latch     anything else: an incomplete if/case, a real latch in the RTL
# The last two are listed as unexpected; with fail_on_lut_clock set, they and any LUT-driven clock pin are an error.
#
# Cost: one query per clock net, not per pin (per-pin queries go quadratic on a big out-of-context netlist).

if {![info exists outdir]} { set outdir "." }
if {![info exists fail_on_lut_clock]} { set fail_on_lut_clock 0 }

set clk_pins [get_pins -quiet -hierarchical -filter {IS_LEAF && IS_CLOCK && DIRECTION == IN}]
set lut_clk_nets {}
set n_lut_pins 0
set seen [dict create]
foreach net [get_nets -quiet -of_objects $clk_pins] {
	set drv [get_pins -quiet -leaf -of_objects $net -filter {DIRECTION == OUT}]
	if {$drv eq "" || [dict exists $seen $drv]} { continue }		;# one physical net shows up once per hierarchy segment
	dict set seen $drv 1
	set cell [get_cells -quiet -of_objects $drv]
	if {[string match "LUT*" [get_property REF_NAME $cell]]} {
		set loads [get_pins -quiet -leaf -of_objects $net -filter {IS_CLOCK && DIRECTION == IN}]
		incr n_lut_pins [llength $loads]
		lappend lut_clk_nets [list $cell [llength $loads] [lindex $loads 0]]
	}
}

set icg {}
set async_load {}
set inferred {}
foreach l [get_cells -quiet -hierarchical -filter {REF_NAME =~ LD*}] {
	set gnet [get_nets -quiet -of_objects [get_pins -quiet $l/G]]
	set gdrv [get_cells -quiet -of_objects [get_pins -quiet -leaf -of_objects $gnet -filter {DIRECTION == OUT}]]
	set gsrc [expr {$gdrv eq "" ? "a port" : "$gdrv ([get_property REF_NAME $gdrv])"}]
	if {[string match "*ClkSync_reg" $l]} {
		lappend icg "$l (G from $gsrc)"
	} elseif {[string match "*_LDC" $l]} {
		lappend async_load "$l (async control from $gsrc)"
	} else {
		lappend inferred "$l: [get_property REF_NAME $l], G from $gsrc"
	}
}

set fh [open $outdir/lut_clocks.rpt w]
puts $fh "Clock pins driven by a LUT: $n_lut_pins, on [llength $lut_clk_nets] net(s)   (driver, clock pins, first pin)"
foreach n [lsort -index 1 -integer -decreasing $lut_clk_nets] { puts $fh "  $n" }
puts $fh "ClkGate ICG latches (expected): [llength $icg]"
foreach l $icg { puts $fh "  $l" }
puts $fh "Async-load emulations (*_LDC, unexpected): [llength $async_load]"
foreach l $async_load { puts $fh "  $l" }
puts $fh "Inferred latches (unexpected): [llength $inferred]"
foreach l $inferred { puts $fh "  $l" }
close $fh

set ngate [llength [get_cells -quiet -hierarchical -filter {REF_NAME =~ BUFGCE* || REF_NAME =~ BUFHCE* || REF_NAME =~ BUFR*}]]
set nodd [expr {[llength $async_load] + [llength $inferred]}]
puts "check_gated_clocks: LUT-driven clock pins = $n_lut_pins on [llength $lut_clk_nets] net(s), ClkGate latches = [llength $icg], async-load emulations = [llength $async_load], inferred latches = [llength $inferred], BUFGCE/BUFHCE/BUFR = $ngate (see $outdir/lut_clocks.rpt)"
foreach l [concat $async_load $inferred] { puts "check_gated_clocks: UNEXPECTED LATCH $l" }
if {$fail_on_lut_clock && ($n_lut_pins > 0 || $nodd > 0)} {
	error "check_gated_clocks: $n_lut_pins LUT-driven clock pin(s), $nodd unexpected latch(es)"
}
