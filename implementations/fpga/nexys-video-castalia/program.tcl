# VestaRV: load the nexys_video_castalia bitstream into the Nexys Video over its PROG
# USB port. Run from the REPO ROOT, after build.tcl:
#
#   vivado -mode batch -nojournal -nolog \
#       -source implementations/fpga/nexys-video-castalia/program.tcl
#
# Knobs, overridable with -tclargs name=value:
#   bit     the bitstream. Default: where build.tcl writes it.
#   device  the JTAG device pattern, for a board with another part.
#
# The configuration is volatile: the FPGA loses it at power-off. The chip's SPI
# flash on Pmod JB is not touched.

set bit    "build/nexys-video-castalia/nexys_video_castalia.bit"
set device "xc7a200t*"

foreach arg $argv {
	if {[regexp {^([a-z]+)=(.*)$} $arg -> key value]} {
		if {[info exists $key]} {
			set $key $value
		} else {
			puts "program.tcl: unknown knob '$key'"
			exit 1
		}
	}
}

if {![file exists $bit]} {
	puts "program.tcl: no bitstream at $bit. Run build.tcl first."
	exit 1
}

open_hw_manager
connect_hw_server
open_hw_target
set dev [lindex [get_hw_devices $device] 0]
if {$dev eq ""} {
	puts "program.tcl: no device matching $device on the cable."
	exit 1
}
current_hw_device $dev
set_property PROGRAM.FILE $bit $dev
program_hw_devices $dev
puts "program.tcl: $bit loaded into $dev"
close_hw_manager
