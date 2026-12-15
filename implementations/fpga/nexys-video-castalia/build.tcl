# VestaRV: Vivado build of nexys_video_castalia, Castalia with its five harts on
# the Digilent Nexys Video, from the Bazel file list to a bitstream.
#
# Non-project flow: nothing is left behind but the output directory. Run from the
# REPO ROOT, after the file list and the boot ROM image are built:
#
#   tools/bin/bazel build //implementations/fpga/nexys-video-castalia:vivado_files //software/bootrom_mp:rom_rcf
#   vivado -mode batch -nojournal -nolog \
#       -source implementations/fpga/nexys-video-castalia/build.tcl
#
# Every path in the manifest is exec-root relative, which is workspace-root
# relative once bazel-out resolves, so the working directory has to be the repo
# root and nowhere else.
#
# Knobs, all overridable with -tclargs name=value:
#   part     the device. The pins in the constraints are this board's.
#   files    the manifest produced by //implementations/fpga/nexys-video-castalia:vivado_files.
#   xdc      the constraints.
#   outdir   where the reports, the checkpoints and the bitstream land.
#   romimage the boot ROM image. MCU binds the ROM macro with no generic map, so
#            the image cannot be passed down from here: this script copies it to
#            rom.rcf in the working directory, which is the macro's default.
#   hfxtdiv  the board top's HfxtDiv generic: HFXT is 125 MHz / hfxtdiv. 125 is
#            1 MHz. See nexys_video_castalia.vhd for why 1.
#   threads  Vivado's general.maxThreads.

set part     "xc7a200tsbg484-1"
set files    "bazel-bin/implementations/fpga/nexys-video-castalia/vivado_files.f"
set xdc      "implementations/fpga/nexys-video-castalia/nexys_video_castalia.xdc"
set outdir   "build/nexys-video-castalia"
set romimage "bazel-bin/software/bootrom_mp/rom.rcf"
set hfxtdiv  125
set threads  8

foreach arg $argv {
	if {[regexp {^([a-z]+)=(.*)$} $arg -> key value]} {
		if {[info exists $key]} {
			set $key $value
		} else {
			puts "build.tcl: unknown knob '$key'"
			exit 1
		}
	}
}

set top    "nexys_video_castalia"
set synth  "implementations/fpga/synth"

if {![file exists $files]} {
	puts "build.tcl: no file list at $files."
	puts "  tools/bin/bazel build //implementations/fpga/nexys-video-castalia:vivado_files"
	exit 1
}
if {![file exists $romimage]} {
	puts "build.tcl: no boot ROM image at $romimage. Without it the ROM is all zeros and the chip does not boot."
	puts "  tools/bin/bazel build //software/bootrom_mp:rom_rcf"
	exit 1
}

file mkdir $outdir
set_param general.maxThreads $threads

# The manifest is the analysis order and it is load bearing: `entity work.x`
# binds at analysis, hdl/common/sim/ and hdl/fpga/ declare the same entities,
# and a tool handed both binds whichever architecture it read last. Do not sort
# this list, do not glob for it, and do not add hdl/common/sim/ to it.
set fh [open $files r]
set srcs [split [string trim [read $fh]] "\n"]
close $fh

set missing {}
foreach f $srcs {
	if {![file exists $f]} {
		lappend missing $f
	}
}
if {[llength $missing] > 0} {
	puts "build.tcl: [llength $missing] file(s) in the manifest do not exist relative to [pwd]:"
	foreach f $missing { puts "  $f" }
	puts "  Run from the repo root, with bazel-out resolved."
	exit 1
}

puts "build.tcl: [llength $srcs] VHDL files, part $part, top $top, HFXT = 125 MHz / $hfxtdiv"

read_vhdl -vhdl2008 -library work $srcs
read_xdc $xdc

# The boot ROM image, under the name hdl/fpga/ARM_IP_ROM.vhd's InitFile generic
# defaults to.
file copy -force $romimage "rom.rcf"

# -gated_clock_conversion on: hdl/fpga/ClkGate.vhd is a latch and an AND with its
# clock input marked GATED_CLOCK, and this option folds each gate into the CE pins
# of the flops it clocks. Without it every gated domain is a fabric-routed clock.
synth_design -top $top -part $part -gated_clock_conversion on -generic HfxtDiv=$hfxtdiv

# What conversion left: flop clock pins a LUT still drives, and every latch.
source [file join $synth check_gated_clocks.tcl]
# A gate with a load that is not a flop clock pin keeps its latch and AND in
# fabric, and behind another gate that pair can pass a runt pulse. One flop per
# such gate closes the gap; the script's header has the argument.
source [file join $synth guard_fabric_gates.tcl]
write_checkpoint -force $outdir/post_synth.dcp

opt_design
place_design

# Hold is repaired BEFORE routing, with LUT buffers. Several peripherals clock
# flops from a LUT output on ordinary routing: a baud or bit clock that cannot
# become a clock enable, in SPI, UART, I2C, I3C, and NFC. That clock arrives 5
# to 8 ns after MCLK, so the MCLK flops that feed those flops are short on hold
# by up to 12 ns, on about 3000 endpoints. Left to the router, each is padded
# with wire, which congests the device and takes ten times as long; padded here,
# the router has nothing left to detour.
phys_opt_design -hold_fix -aggressive_hold_fix
route_design

# The router can leave a few hold endpoints a few hundredths of a nanosecond
# short. Pad those paths and route again.
if {[get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]] < 0} {
	if {[catch {phys_opt_design -hold_fix} msg]} { puts "build.tcl: phys_opt_design -hold_fix: $msg" }
	route_design
}

write_checkpoint -force $outdir/post_route.dcp
report_utilization       -file $outdir/utilization.rpt
report_clock_utilization -file $outdir/clock_utilization.rpt
report_timing_summary    -file $outdir/timing_summary.rpt
report_drc               -file $outdir/drc.rpt

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
puts "build.tcl: worst setup slack = $wns ns, worst hold slack = $whs ns"
if {$wns < 0 || $whs < 0} {
	puts "build.tcl: TIMING NOT MET. The bitstream is written, but see $outdir/timing_summary.rpt before using it."
}

write_bitstream -force $outdir/$top.bit
puts "build.tcl: $outdir/$top.bit"
