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
# [SARDCO] a block VDD pin on the header-switched VDD_SW (the per-tile DCO) is core voltage, not the analog supply,
# and agrees with the other masters' VDD at 0.9 (fp23f trial 4 died "pin VDD is at 0.9 V on one master and 2.5 V").
lassign [emirg::pin_classes {{VDD VDD} {VDD VDD_SW} {VSS VSS}} 0.9 2.5] p g
ok "VDD_SW is core voltage" {$p eq {VDD 0.9} && $g eq {VSS}}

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


# --- [TILEPG] worst-RC deck
set rsc "# CORNER rc_worst\nM1 1.2689\nM2 1.2920 # comment\nVIA1 1.2920\n"
lassign [emirg::read_rscale $rsc {M1 M2 VIA1}] c d
ok "rscale corner + factors" {$c eq "rc_worst" && [dict get $d M2] == 1.292 && [dict size $d] == 3}
err "rscale missing layer" { emirg::read_rscale $rsc {M1 M2 M3} }
err "rscale factor below 1 (a best corner)" { emirg::read_rscale "# CORNER c_worst\nM1 0.82\n" {M1} }
err "rscale no corner line" { emirg::read_rscale "M1 1.2\n" {M1} }
err "rscale duplicate layer" { emirg::read_rscale "# CORNER rc_worst\nM1 1.2\nM1 1.3\n" {M1} }
err "rscale non-number" { emirg::read_rscale "# CORNER rc_worst\nM1 x\n" {M1} }

# --- tile edge ports: the fp23d LEF form (5x5 edge port + a touching pin sliver = one column; other edge ignored)
set lef {
  PIN VDD
    USE POWER ;
    PORT
      LAYER M7 ;
        RECT 51.000000 0.000000 56.000000 5.000000 ;
        RECT 51.000000 355.000000 56.000000 360.000000 ;
        RECT 101.000000 0.000000 106.000000 360.000000 ;
        RECT 151.000000 0.000000 156.000000 5.000000 ;
        RECT 155.800000 0.000000 157.150000 140.000000 ;
        RECT 201.000000 0.000000 206.000000 5.000000 ;
      LAYER M8 ;
        RECT 4.000000 0.000000 831.000000 14.000000 ;
    END
  END VDD
  PIN VSS
    PORT
      LAYER M7 ;
        RECT 60.000000 0.000000 65.000000 5.000000 ;
    END
  END VSS
}
set pv [emirg::lef_edge_ports $lef VDD M7 0.0 0]
ok "edge ports: 4 columns, sliver merged" {[llength $pv] == 4 && [lrange [lindex $pv 2] 4 7] eq {151.0 0.0 157.15 5.0}}
ok "edge port source point" {[lindex $pv 0 0] eq "VDD_T00" && abs([lindex $pv 0 1]-53.5) < 1e-9 && abs([lindex $pv 0 2]-2.5) < 1e-9 && [lindex $pv 0 3] eq "M7"}
set pd [emirg::lef_edge_ports $lef VDD M7 0.0 1]
ok "drop_ends keeps the interior columns" {[llength $pd] == 2 && abs([lindex $pd 0 1]-103.5) < 1e-9}
err "too few ports to drop ends" { emirg::lef_edge_ports $lef VSS M7 0.0 1 }
err "no port on the edge" { emirg::lef_edge_ports $lef VSS M7 7.0 0 }

# --- placement transform (fp23d tiles: 835 x 360 master; the y = 0 edge faces the core on every instance)
ok "R90 (hart1)"  {[emirg::xform_pt R90 835 360 2.5 845 53.5 2.5] eq {360.0 898.5}}
ok "MX90 (hart2)" {[emirg::xform_pt MX90 835 360 1407.5 845 53.5 2.5] eq {1410.0 898.5}}
ok "MY90 (hart3)" {[emirg::xform_pt MY90 835 360 2.5 10 53.5 2.5] eq {360.0 791.5}}
ok "R270 (hart4)" {[emirg::xform_pt R270 835 360 1407.5 10 53.5 2.5] eq {1410.0 791.5}}
ok "R0 identity + offset" {[emirg::xform_pt R0 10 20 5 6 1 2] eq {6 8}}
ok "box maps onto the placed box" {[lmap v [emirg::xform_rect R90 835 360 2.5 845 {0 0 835 360}] {expr {double($v)}}] eq {2.5 845.0 362.5 1680.0}}
err "unknown orientation" { emirg::xform_pt FN 1 1 0 0 0 0 }
set port {{VDD_T00 53.5 2.5 M7 51.0 0.0 56.0 5.0} {VDD_T01 103.5 2.5 M7 101.0 0.0 106.0 5.0}}
# hart1: port VDD_T00 at chip x 357.5..362.5, y 895..900 ; a chip M7 wire reaching it from the core side
set wires {{M7 360.0 894.0 400.0 901.0} {M8 300.0 940.0 400.0 950.0}}
ok "landed port found, missing port named" {[emirg::uncontacted $port R90 835 360 2.5 845 $wires] eq {VDD_T01}}
ok "wrong layer does not land" {[emirg::uncontacted [lrange $port 0 0] R90 835 360 2.5 845 {{M8 360.0 894.0 400.0 901.0}}] eq {VDD_T00}}
ok "abutting (zero-area) does not land" {[emirg::uncontacted [lrange $port 0 0] R90 835 360 2.5 845 {{M7 362.5 894.0 400.0 901.0}}] eq {VDD_T00}}

# --- header figures
set hs [emirg::header_stats {{h1 1.0e-5 0 0 metal1} {h2 4.0e-5 0 0 metal1} {h3 0.0 0 0 metal1}} 173.2 1.92e-3]
ok "header stats" {[dict get $hs n] == 3 && [dict get $hs nloaded] == 2 && abs([dict get $hs drop] - 6.928e-3) < 1e-9 && abs([dict get $hs ratio] - 4e-5/1.92e-3) < 1e-12}
err "no header source" { emirg::header_stats {} 173.2 1.92e-3 }

# --- tile result + chip/tile composition
set tres "TILE_IR nominal VDD 1.500 VSS 0.800\nTILE_IR rcworst VDD 2.000 VSS 1.000\nTILE_SRC VDD_T00 103.5 2.5 M7 101.0 0.0 106.0 5.0\nTILE_SRC VSS_T00 112.5 2.5 M7 110.0 0.0 115.0 5.0\nVERDICT PASS\n"
set tr [emirg::read_tile_result $tres]
ok "tile result parse" {[dict get $tr verdict] eq "PASS" && [dict get $tr ir rcworst VDD] == 2.0 && [llength [dict get $tr srcs VSS]] == 1}
err "tile result without verdict" { emirg::read_tile_result [string map {"VERDICT PASS" ""} $tres] }
err "tile result without nominal" { emirg::read_tile_result [string map {"TILE_IR nominal VDD 1.500 VSS 0.800" ""} $tres] }
err "tile result without VSS sources" { emirg::read_tile_result [string map {"TILE_SRC VSS_T00 112.5 2.5 M7 110.0 0.0 115.0 5.0" ""} $tres] }
err "tile result bad IR line" { emirg::read_tile_result "TILE_IR nominal VDD x VSS 1\n$tres" }
set chip [dict create nominal {VDD 0.01025 VSS 0.01161} rcworst {VDD 0.0158 VSS 0.0179}]
lassign [emirg::compose $chip $tr 0.090] cl cf
ok "compose passes, corner by corner" {!$cf && [llength $cl] == 4 && [string match "*rcworst  VDD chip  15.800 mV + tile   2.000 mV =  17.800 mV*" [lindex $cl 1]]}
lassign [emirg::compose [dict create nominal {VDD 0.089 VSS 0.01}] $tr 0.090] cl cf
ok "compose fails over budget (89 + 1.5 > 90)" {$cf && [string match "*OVER" [lindex $cl 0]]}
lassign [emirg::compose [dict create nominal {VDD 0.01 VSS 0.01} rcworst {VDD 0.02 VSS 0.02}] [emirg::read_tile_result [string map {"TILE_IR rcworst VDD 2.000 VSS 1.000\n" ""} $tres]] 0.090] cl cf
ok "missing tile corner uses the tile's worst" {[string match "*tile   1.500 mV*" [lindex $cl 1]]}

# --- report total
ok "report total" {[emirg::report_total_mw $rpt] == 2.38935723}
err "report without total" { emirg::report_total_mw "nothing" }

# --- [GLSACT] vector activity: format from the name, the annotation-coverage parse, which case gates EM
ok "saif format" {[emirg::activity_format /a/b/cm_w03.saif] eq "SAIF"}
ok "saif.gz format" {[emirg::activity_format x.SAIF.gz] eq "SAIF"}
ok "tcf / vcd format" {[emirg::activity_format t.tcf] eq "TCF" && [emirg::activity_format v.vcd.gz] eq "VCD"}
err "unknown activity format" { emirg::activity_format act.fsdb }
set alog "junk\nActivity annotation summary:\n        Primary Inputs : 192/192 = 100%\n          Flop outputs : 2285/2285 = 100%\n  Memory/Macro outputs : 43/43 = 100%\n            Total Nets : 14520/14520 = 100%\n"
set cv [emirg::activity_coverage $alog]
ok "coverage parse" {[dict get $cv flop_n] == 2285 && [dict get $cv flop_tot] == 2285 && [dict get $cv net_tot] == 14520}
set cv [emirg::activity_coverage "Activity annotation summary:\n Flop outputs : 1/2 = 50%\n Total Nets : 3/4 = 75%\n$alog[string map {2285/2285 100/2285} $alog]"]
ok "coverage parse reads the LAST summary" {[dict get $cv flop_n] == 100}
err "coverage without a summary" { emirg::activity_coverage "no power run here" }
err "coverage without flop line" { emirg::activity_coverage "Activity annotation summary:\n Total Nets : 3/4 = 75%\n" }
ok "EM gates on ON without vectors" {[emirg::em_gates ON {ON HDR} 0] && ![emirg::em_gates HDR {ON HDR} 0]}
ok "EM gates on VEC with vectors, ON recorded" {[emirg::em_gates VEC {ON HDR VEC} 0] && ![emirg::em_gates ON {ON HDR VEC} 0]}
ok "HDR gates only on request" {[emirg::em_gates HDR {ON HDR VEC} 1] && ![emirg::em_gates HDR {ON HDR VEC} 0]}

set rj "# Total Violations: 0\n#\n0.780621  1.768668e-01  2.265720e-01  VIA2      {109.2500  53.5000  109.2500  53.5000}  N/A    N/A    10000  1   N/A    N/A    1.00  1.768668e-04  2.265720e-04   33862  \n0.317127  2.233298e-01  7.042273e-01  metal2    {113.3150  53.5000  109.4100  53.5000}  N/A    0.3  N/A    N/A  N/A    N/A    1.00  3.383784e+05  1.067011e+06   37402  \n"
set ws [emirg::em_worst_segment $rj]
ok "EM worst segment" {[lindex $ws 0] == 0.780621 && [lindex $ws 3] eq "VIA2" && [lindex $ws 4] == 109.25 && [lindex $ws 8] == 1}
ok "EM worst segment text" {[emirg::seg_text $ws] eq "worst segment VIA2 (109.25, 53.50) cuts 1 J/Jmax 0.781 I 0.1769 mA limit 0.2266 mA"}
ok "EM worst wire text" {[string match "*metal2 (113.3?, 53.50)-(109.41, 53.50) J/Jmax 0.317*" [emirg::seg_text [emirg::em_worst_segment [lindex [split $rj \n] 3]]]]}
ok "EM report without rows" {[emirg::em_worst_segment "# header only\n"] eq {} && [string match "*none above*" [emirg::seg_text {}]]}
err "EM report garbage row" { emirg::em_worst_segment "0.5 x\n" }

puts "emir_gate_test: $np passed, $nf failed"
