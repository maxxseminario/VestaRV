# tools/pnr/sardco_test.tcl -- offline suite for the pure procs of sardco_lib.tcl (tclsh, no licence).
#   tclsh tools/pnr/sardco_test.tcl      -> last line "sardco_test: N passed, 0 failed"
set here [file dirname [file normalize [info script]]]
source [file join $here sardco_lib.tcl]
set pass 0 ; set fail 0
proc check {name got want} {
    global pass fail
    if {$got eq $want} { incr pass } else { incr fail ; puts "FAIL $name: got {$got} want {$want}" }
}
# place_xy: the fp23d tile (notch x0 388, BASE_H 60, anatop_ch at y 110 with halo 10) and the 58.17 x 37.145 DCO.
check place_fp23d [sardco::place_xy 388.0 60.0 110.0 10.0 58.17 37.145 6.0 1.5 1.0] {394.000 61.500}
# a 40 um band is the floor: one micron less and it must refuse.
check place_tight [sardco::place_xy 388.0 60.0 109.0 10.0 58.17 37.145 6.0 1.5 1.0] {}
check place_exact [sardco::place_xy 0 0 49.645 10.0 58.17 37.145 0 1.5 1.0] {0.000 1.500}
# box_dist
check dist_overlap [sardco::box_dist {0 0 10 10} {5 5 20 20}] 0.0
check dist_x [sardco::box_dist {0 0 10 10} {13 0 20 10}] 3.0
check dist_diag [sardco::box_dist {0 0 3 4} {6 8 9 9}] 5.0
# pick_x: candidates first, then the scan; clearance honoured on both sides.
check pick_cand [sardco::pick_x 397.3 448.9 2.0 1.0 {{401 406}} {411.5}] 411.500
check pick_cand_rejected [sardco::pick_x 399.0 448.9 2.0 1.0 {{401 406} {410 415}} {411.5}] 407.000
check pick_scan_first [sardco::pick_x 399.0 448.9 2.0 1.0 {{401 406}} {}] 407.000
check pick_none [sardco::pick_x 400 405 2.0 1.0 {{401 404}} {}] {}
check pick_cand_outside [sardco::pick_x 400 410 2.0 0.5 {} {409.5}] 400.000
# snap
check snap [sardco::snap 411.5013] 411.500
check snap2 [sardco::snap 64.9725] 64.975
# lef_pin on a synthetic abstract with an ORIGIN shift
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] sardco_test_[pid].lef]
set fh [open $tmp w]
puts $fh "MACRO Foo\n  ORIGIN -0.12 -0.12 ;\n  PIN VDD\n    USE POWER ;\n    PORT\n      LAYER M5 ;\n        RECT 0.12 3.09 58.29 3.59 ;\n    END\n  END VDD\n  PIN Freq\[1\]\n    PORT\n      LAYER M4 ;\n        RECT 1 0.12 1.2 0.2 ;\n    END\n  END Freq\[1\]\nEND Foo"
close $fh
set r [lindex [sardco::lef_pin $tmp Foo VDD] 0]
check lefpin_layer [lindex $r 0] M5
check lefpin_rect [format "%.3f %.3f %.3f %.3f" {*}[lrange $r 1 4]] "0.000 2.970 58.170 3.470"
set r [lindex [sardco::lef_pin $tmp Foo {Freq[1]}] 0]
check lefpin_bus [format "%.2f %.2f" [lindex $r 1] [lindex $r 2]] "0.88 0.00"
check lefpin_missing [sardco::lef_pin $tmp Bar VDD] {}
file delete $tmp
# the real abstract, when this host has it (VDD/VSS are M5 rails at the south edge)
set real /home/mseminario2/chips/myshkin/ic/abstracts/myshkin_abs/OscillatorCurrentStarved/OscillatorCurrentStarved.lef
if {[file exists $real]} {
    set v [lindex [sardco::lef_pin $real OscillatorCurrentStarved VDD] 0]
    set s [lindex [sardco::lef_pin $real OscillatorCurrentStarved VSS] 0]
    check real_vdd [format "%s %.3f %.3f %.3f %.3f" {*}$v] "M5 0.000 2.970 58.170 3.470"
    check real_vss [format "%s %.3f %.3f %.3f %.3f" {*}$s] "M5 3.310 1.745 54.850 2.245"
}
# nosite_lef drops exactly the SITE line and nothing else
set src [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] sardco_ns_[pid].lef]
set dst $src.out
set fh [open $src w] ; puts -nonewline $fh "MACRO Foo\n  CLASS BLOCK ;\n  SITE CoreSite ;\n  SIZE 1 BY 2 ;\nEND Foo\n" ; close $fh
check nosite_n [sardco::nosite_lef $src $dst] 1
set fh [open $dst r] ; set t [read $fh] ; close $fh
check nosite_txt $t "MACRO Foo\n  CLASS BLOCK ;\n  SIZE 1 BY 2 ;\nEND Foo\n"
file delete $src $dst
# fragment_max_delays: a fragment with variables, a loop, a helper proc and the tool test the RTL's file uses
set fr [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] sardco_fr_[pid].sdc]
set fh [open $fr w]
puts $fh {if {![info exists CDC]} { set CDC 8.0 }
if {[catch {get_db program_short_name} T]} { set T sta }
proc cdc {args} { global T CDC ; if {$T eq "genus"} { eval set_false_path $args } else { eval set_max_delay $CDC -datapath_only $args } }
create_clock -name sar_dco -period 8.333 [get_pins sdco_dco/ClkOut]
foreach s {go park} { cdc -to [get_pins sdco/u_sync_$s/stage_reg?0?*/D] }
cdc -from [get_cells sdco/fifo_mem_reg*] -to [get_pins sdco/head_q_reg*/D]
set_false_path -to [get_pins sdco_dco/Reset]}
close $fh
set md [sardco::fragment_max_delays $fr]
check frag_n [llength $md] 3
check frag_split0 [sardco::md_split [lindex $md 0]] {8.0 {-to {__OBJ get_pins sdco/u_sync_go/stage_reg?0?*/D}} 1}
check frag_split2 [lindex [sardco::md_split [lindex $md 2]] 1] {-from {__OBJ get_cells sdco/fifo_mem_reg*} -to {__OBJ get_pins sdco/head_q_reg*/D}}
check frag_var [lindex [sardco::md_split [lindex [sardco::fragment_max_delays $fr {CDC 5.5}] 1]] 0] 5.5
# a runaway fragment (self-recursive helper) is an error, not a hang
set fh [open $fr w] ; puts $fh {proc c {args} { eval c $args } ; c -to x} ; close $fh
check frag_recursion [catch {sardco::fragment_max_delays $fr}] 1
file delete $fr
check cdcfirst_yes [sardco::all_cdc_first {{sdco/u_sync_go/stage_reg[0][0]/D} {sdco/cmux/MuxGen[1].OtherSlice.SYNCDFF0/D}}] 1
check cdcfirst_no [sardco::all_cdc_first {{sdco/u_sync_go/stage_reg[1][0]/D}}] 0
check cdcfirst_empty [sardco::all_cdc_first {}] 0
check cdcfirst_qual [sardco::all_cdc_first {{sdco/step_q_reg[1]/D} {sdco/accn_q_reg[19]/D}}] 1
check cdcfirst_other [sardco::all_cdc_first {{sdco/step_q_reg[1]/D} {sdco/t_reg[0]/D}}] 0
puts "sardco_test: $pass passed, $fail failed"
