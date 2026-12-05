source ../../disable_x_warnings.tcl
run
puts "SIMTIME [where]"
for {set i 416} {$i < 436} {incr i} { puts "W $i [value %h :uut:dut:shbank0:RAM:mem($i)]" }
puts "W 476 [value %h :uut:dut:shbank0:RAM:mem(476)]"
puts "W 510 [value %h :uut:dut:shbank0:RAM:mem(510)]"
puts "W 511 [value %h :uut:dut:shbank0:RAM:mem(511)]"
exit
