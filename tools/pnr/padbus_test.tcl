#!/usr/bin/env tclsh
# padbus_test.tcl -- [FP23D 2026-12-03] offline suite for the pure geometry of padbus_lib.tcl (plain tclsh).
# Fixtures are the fp23c south pair as measured from its final DB.  Last line: "padbus_test: N passed, M failed".
source [file join [file dirname [file normalize [info script]]] padbus_lib.tcl]
set np 0 ; set nf 0
proc ok {name cond} { global np nf ; if {[uplevel 1 [list expr $cond]]} { incr np } else { incr nf ; puts "FAIL: $name" } }
proc err {name script} { global np nf ; if {[catch {uplevel 1 $script}]} { incr np } else { incr nf ; puts "FAIL (no error): $name" } }

# merge
ok "merge touching" {[pb::merge {{3 4} {1 2} {2 3}}] eq {{1 4}}}
ok "merge disjoint" {[pb::merge {{5 6} {1 2}}] eq {{1 2} {5 6}}}
ok "merge empty" {[pb::merge {}] eq {}}

# span: fp23c PAD_VDD_0 fingers [364.465,385.535], VDD ring bottom side [387.9,1392.9] -> stretched to 391.9
ok "VDD south span stretches east to ring+4" {[pb::span 364.465 385.535 387.9 1392.9 4.0] eq {364.465 391.9}}
# PAD_VSS_0 fingers [391.39,408.61], VSS ring [396.9,1401.9]: overlap 11.71 >= 4 -> unchanged
ok "VSS south span unchanged" {[pb::span 391.39 408.61 396.9 1401.9 4.0] eq {391.39 408.61}}
# mirror case: ring west of the fingers
ok "span stretches west" {[pb::span 1384.465 1405.535 370.0 1382.1 4.0] eq {1378.1 1405.535}}
ok "fingers inside a long ring" {[pb::span 500 520 400 1400 4.0] eq {500 520}}
err "ring shorter than landing" { pb::span 364 385 387.9 390.0 4.0 }

# subtract: VSS M7 bus [391.39,408.61] minus the VDD M7 stripe [387.9,392.9] grown 1.5 -> [394.4,408.61]
ok "VSS M7 piece clears the VDD stripe" {[pb::subtract 391.39 408.61 {{386.4 394.4}} 2.0] eq {{394.4 408.61}}}
# VDD M4 bus [364.465,391.9] minus VSS M4 risers [394.01,395.51] grown 1.5 -> untouched
ok "VDD M4 untouched by a riser 2.1 um away" {[pb::subtract 364.465 391.9 {{392.51 397.01}} 2.0] eq {{364.465 391.9}}}
ok "split + short piece dropped" {[pb::subtract 0 10 {{1 2} {3 9.5}} 1.0] eq {{0.0 1.0} {2.0 3.0}}}
ok "nothing left" {[pb::subtract 0 10 {{-1 11}} 1.0] eq {}}

# rect orientation
ok "rect S" {[pb::rect S 1 2 3 4] eq {1 3 2 4}}
ok "rect W" {[pb::rect W 1 2 3 4] eq {3 1 4 2}}

# slabs (MAXWIDTH 12): fp23c south VSS bus y[1.5,27.5] -> 3 slabs of 7.667; VDD y[1.5,13.5] -> 2 of 5.25; 8 um -> 1
ok "slabs VSS" {[pb::slabs 1.5 27.5 10.0 1.5] eq {{1.5 9.165} {10.665 18.335} {19.835 27.5}}}
ok "slabs VDD" {[pb::slabs 1.5 13.5 10.0 1.5] eq {{1.5 6.75} {8.25 13.5}}}
ok "slabs one" {[pb::slabs 0 8 10.0 1.5] eq {{0.0 8.0}}}
ok "slab widths <= 10" {[tcl::mathfunc::max {*}[lmap s [pb::slabs 0 100 10.0 1.5] {expr {[lindex $s 1]-[lindex $s 0]}}]] <= 10.0}
puts "padbus_test: $np passed, $nf failed"
