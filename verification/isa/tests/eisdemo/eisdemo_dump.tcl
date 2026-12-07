source ../../disable_x_warnings.tcl
run
puts "SIMTIME [where]"
for {set i 416} {$i < 512} {incr i} { puts "W $i [value %h :uut:dut:shbank0:RAM:mem($i)]" }
exit
