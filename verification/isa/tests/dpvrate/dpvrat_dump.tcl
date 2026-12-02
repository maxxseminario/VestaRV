source ../../disable_x_warnings.tcl
run
puts "SIMTIME [where]"
for {set i 416} {$i < 472} {incr i} { puts "W $i [value :uut:dut:shbank0:RAM:mem($i)]" }
puts "W 511 [value :uut:dut:shbank0:RAM:mem(511)]"
exit
