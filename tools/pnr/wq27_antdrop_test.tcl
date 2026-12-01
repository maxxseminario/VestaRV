# wq27_antdrop_test.tcl -- offline suite for wq27_antdrop.tcl.  No licence, no tool:
#   tclsh tools/pnr/wq27_antdrop_test.tcl     -> "wq27_antdrop_test: N passed, 0 failed", exit 0
# The chip flow keeps a byte-identical copy as gen/wq27_antdrop_test.tcl; the classifier is looked up beside this
# file (tracked layout), else in ../tcl/ (flow layout), or taken from argv[0].
set S [file dirname [file normalize [info script]]]
if {$argc} { set LIB [lindex $argv 0] } elseif {[file exists $S/wq27_antdrop.tcl]} { set LIB $S/wq27_antdrop.tcl } else { set LIB $S/../tcl/wq27_antdrop.tcl }
source $LIB
puts "classifier: [file normalize $LIB]"
set P 0 ; set F 0
proc ck {what got want} {
    if {$got eq $want} { puts [format "  ok    %-70s %s" $what $got] ; incr ::P } \
    else { puts [format "  FAIL  %-70s %s\n        want %s" $what $got $want] ; incr ::F }
}
proc pg {n} { expr {$n in {VDD VSS}} }
proc pa_clean {n} { expr {$n ne "mcu0/bad_net"} }
proc pa_broken {n} { error "no report" }
set tmp [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] wq27ad_[pid].rpt]
proc rpt {body} { set fh [open $::tmp w] ; puts $fh $body ; close $fh ; return [wq27ad::parse $::tmp] }

puts "1. the fp23a report shape: 60 PG markers + one degenerate signal marker"
set body ""
for {set i 0} {$i < 60} {incr i} { append body "ANTENNA: Special Wire of Net VSS  ( M5 )\nBounds : ( $i.0, 10.0 ) ( $i.0, 10.0 )\n\n" }
append body "ANTENNA: Non-Default Wire of Net mcu0/afe1/CTS_7  ( M1 )\nBounds : ( 1344.099, 1359.900 ) ( 1344.100, 1359.901 )\n\n\nSPACING: Special Wire of Net AVSS_1 & Blockage of Cell PAD_ADBG_1_0  ( M3 )\nBounds : ( 1769.800, 1365.000 ) ( 1770.000, 1390.000 )\n"
set m [rpt $body]
ck "61 antenna markers parsed (the SPACING record is not one)" [llength $m] 61
ck "  the signal marker's box" [lindex $m end 2] {1344.099 1359.900 1344.100 1359.901}
set r [wq27ad::classify $m pg pa_clean]
ck "total / waived" [lrange $r 0 1] {61 60}
ck "  nothing stops the cut" [llength [lindex $r 2]] 0
ck "  the signal marker is dropped, with net, layer and box" [lindex $r 3] {{mcu0/afe1/CTS_7 M1 {1344.099 1359.900 1344.100 1359.901}}}

puts "2. negative controls: these must still stop the cut"
set r [wq27ad::classify [rpt "ANTENNA: Regular Wire of Net mcu0/x  ( M2 )\nBounds : ( 10.0, 10.0 ) ( 10.5, 10.2 )\n"] pg pa_clean]
ck "a real (0.5 x 0.2 um) signal marker stops the cut" [llength [lindex $r 2]] 1
ck "  and is not dropped" [llength [lindex $r 3]] 0
ck "  its reason names the box" [string match "*box {10.0 10.0 10.5 10.2} is not degenerate*" [lindex $r 2 0 2]] 1
set r [wq27ad::classify [rpt "ANTENNA: Regular Wire of Net mcu0/x  ( M2 )\nBounds : ( 10.0, 10.0 ) ( 10.002, 10.5 )\n"] pg pa_clean]
ck "0.002 um wide (above the 0.001 tolerance) stops the cut" [llength [lindex $r 2]] 1
set r [wq27ad::classify [rpt "ANTENNA: Regular Wire of Net mcu0/bad_net  ( M1 )\nBounds : ( 1.0, 1.0 ) ( 1.0, 1.0 )\n"] pg pa_clean]
ck "degenerate, but the process-antenna check reports the net: stops" [llength [lindex $r 2]] 1
set r [wq27ad::classify [rpt "ANTENNA: Regular Wire of Net mcu0/x  ( M1 )\nBounds : ( 1.0, 1.0 ) ( 1.0, 1.0 )\n"] pg pa_broken]
ck "degenerate, but the process-antenna check errors: stops" [llength [lindex $r 2]] 1
set r [wq27ad::classify [rpt "ANTENNA: Regular Wire of Net mcu0/x  ( M1 )\n\nSPACING: foo  ( M1 )\nBounds : ( 1.0, 1.0 ) ( 1.0, 1.0 )\n"] pg pa_clean]
ck "no Bounds line of its own (the next record's is not borrowed): stops" [llength [lindex $r 2]] 1
set r [wq27ad::classify [rpt "ANTENNA: Special Wire of Net mcu0/sig  ( M5 )\nBounds : ( 1.0, 1.0 ) ( 1.0, 1.0 )\n"] pg pa_clean]
ck "special wire of a net that is not power/ground: stops (degenerate or not)" [llength [lindex $r 2]] 1
set r [wq27ad::classify [rpt "ANTENNA: something unparsed\nBounds : ( 1.0, 1.0 ) ( 1.0, 1.0 )\n"] pg pa_clean]
ck "a marker naming no net: stops" [llength [lindex $r 2]] 1

puts "3. the callback is lazy"
set ::calls 0
proc pa_count {n} { incr ::calls ; return 1 }
wq27ad::classify [rpt "ANTENNA: Special Wire of Net VSS  ( M5 )\nBounds : ( 1.0, 1.0 ) ( 1.0, 1.0 )\nANTENNA: Regular Wire of Net mcu0/x  ( M2 )\nBounds : ( 10.0, 10.0 ) ( 10.5, 10.2 )\n"] pg pa_count
ck "no process-antenna lookup for PG or non-degenerate markers" $::calls 0

puts "4. helpers"
ck "degenerate: zero area" [wq27ad::degenerate {1 1 1 1}] 1
ck "degenerate: a 0.001 x 5 sliver" [wq27ad::degenerate {1 1 1.001 6}] 1
ck "not degenerate: 0.1 x 0.1" [wq27ad::degenerate {1 1 1.1 1.1}] 0
ck "no box is not degenerate" [wq27ad::degenerate {}] 0
ck "a missing report parses to nothing" [wq27ad::parse /nonexistent/x.rpt] {}
file delete -force $tmp
puts [format "wq27_antdrop_test: %d passed, %d failed" $P $F]
exit [expr {$F ? 1 : 0}]
