#!/usr/bin/env tclsh
# emir_gate_test.tcl -- [FP23D 2026-12-03] offline suite for the database-free pieces of the EMIR gate
# (emir_gate_lib.tcl).  Plain tclsh, no licence.  Last line: "emir_gate_test: N passed, M failed".
# The database half of the gate is proven on real cuts: fp23c's final DB must FAIL (26 VDD / 7 VSS DC EM segments
# over the deck limit at the south pad pair), fp23d's must PASS.
source [file join [file dirname [file normalize [info script]]] emir_gate_lib.tcl]
set np 0 ; set nf 0
proc ok {name cond} { global np nf ; if {[uplevel 1 [list expr $cond]]} { incr np } else { incr nf ; puts "FAIL: $name" } }
proc err {name script} { global np nf ; if {[catch {uplevel 1 $script}]} { incr np } else { incr nf ; puts "FAIL (no error): $name" } }

# --- tile_core_mw: the fp23b tile post-route report's rail table (VDD 0.462 + VDD_SW 1.896, AVDD excluded)
set rpt {
Total Power
-----------------------------------------------------------------------------------------
Total Internal Power:        0.91040211 	   38.1024%
Total Power:                 2.38935723
Rail                  Voltage   Internal   Switching    Leakage      Total  Percentage
                                Power      Power        Power        Power  (%)
AVDD                      2.5          0     0.03131           0     0.03131        1.31
VDD                       0.9    0.06164     0.01268      0.3877       0.462       19.34
VDD_SW                    0.9     0.8488      0.8709      0.1764       1.896       79.35
}
ok "tile VDD+VDD_SW = 2.358 mW" {abs([emirg::tile_core_mw $rpt 0.9] - 2.358) < 1e-9}
ok "AVDD rail alone at 2.5 V" {abs([emirg::tile_core_mw $rpt 2.5] - 0.03131) < 1e-9}
err "no rail at 1.2 V" { emirg::tile_core_mw $rpt 1.2 }
err "empty report" { emirg::tile_core_mw "" 0.9 }
err "duplicate rail row" { emirg::tile_core_mw "$rpt\nVDD 0.9 0 0 0 1.0 10.0\n" 0.9 }
ok "percent-only line ignored" {abs([emirg::tile_core_mw "Total Internal Power: 0.9 38%\nVDD 0.9 1 1 1 3.5 100\n" 0.9] - 3.5) < 1e-9}

# --- pin_classes: the fp23c block masters' PG terms (the probe's hand-written lists, derived)
set pins {{VDD VDD} {VSS VSS} {AVDD AVDD_0} {AVSS AVSS_0} {VDDPE VDD} {VSSE VSS} {VDDCE {}} {Vdd10 VDD} {Gnd10 VSS} {Vdd25 AVDD_B} {Gnd25 AVSS_B} {VDD VDD}}
lassign [emirg::pin_classes $pins 0.9 2.5] PWR GND
ok "power pins + voltages" {$PWR eq {AVDD 2.5 VDD 0.9 VDDCE 0.9 VDDPE 0.9 Vdd10 0.9 Vdd25 2.5}}
ok "ground pins" {$GND eq {AVSS Gnd10 Gnd25 VSS VSSE}}
err "pin both power and ground" { emirg::pin_classes {{X VDD} {X VSS}} 0.9 2.5 }
err "pin at two voltages" { emirg::pin_classes {{X VDD} {X AVDD_0}} 0.9 2.5 }
lassign [emirg::pin_classes {{GNDX {}}} 0.9 2.5] p g
ok "unconnected ground by name" {$p eq {} && $g eq {GNDX}}

# --- rail verdicts (negative control = fp23c case A numbers, positive = a clean rail)
set fp23c_vdd [dict create worst 0.0159 avg 0.011607 loaded 0.0230242 em_violations 26 em_ok 1 srcs {}]
set fp23c_vss [dict create worst 0.01666 avg 0.010865 loaded 0.023024 em_violations 7 em_ok 1 srcs {}]
set clean     [dict create worst 0.012 avg 0.008 loaded 0.023 em_violations 0 em_ok 1 srcs {}]
ok "fp23c VDD fails (EM 26)" {[emirg::rail_fails $fp23c_vdd 0.09]}
ok "fp23c VSS fails (EM 7)" {[emirg::rail_fails $fp23c_vss 0.09]}
ok "clean rail passes" {![emirg::rail_fails $clean 0.09]}
ok "IR over budget fails" {[emirg::rail_fails [dict replace $clean worst 0.0901] 0.09]}
ok "IR at budget passes" {![emirg::rail_fails [dict replace $clean worst 0.09] 0.09]}
err "unbound EM deck is an error, not a pass" { emirg::rail_fails [dict replace $clean em_ok 0] 0.09 }
err "missing EM count is an error" { emirg::rail_fails [dict replace $clean em_violations ""] 0.09 }
ok "rail line" {[string match "VDD worst  15.900 mV (budget 90.0 mV)*EM_DC_violations 26 worst J/Jmax 2.578" [emirg::rail_line VDD [dict replace $fp23c_vdd em_bind "50492 skipped of 836717 resistors, J/Jmax 0.000, 5.499m, 2.578"] 0.09]]}
ok "worst ratio parse" {[emirg::worst_ratio "41201 skipped of 878035 resistors, J/Jmax 0.000, 3.996m, 1.554"] eq "1.554"}
ok "worst ratio absent" {[emirg::worst_ratio ""] eq "-"}

# --- pad shares
set srcs {{PAD_VDD_0_S00 0.004 0 0 M1} {PAD_VDD_0_S01 0.002 0 0 M1} {PAD_VDD_1_S00 0.001 0 0 M1} {PAD_VDD_2_S00 0.001 0 0 M1}}
set sh [emirg::pad_shares $srcs]
ok "pad share order + numbers" {[llength $sh] == 3 && [string match "pad PAD_VDD_0 *6.0000 mA  75.0 % fingers  2 max_finger 4.0000 mA" [lindex $sh 0]]}
ok "pad share empty" {[emirg::pad_shares {}] eq {}}

puts "emir_gate_test: $np passed, $nf failed"
