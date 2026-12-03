# via1r4_test.tcl -- offline suite for via1r4::detect_core (via1r4_lib.tcl).  No licence, no tool:
#   tclsh tools/pnr/via1r4_test.tcl        -> "via1r4_test: N passed, 0 failed", exit 0
# The chip flow keeps a byte-identical copy as gen/via1r4_test.tcl; the library is looked up beside this file
# (tracked layout), else in ../tcl/ (flow layout), or taken from argv[0].
# Section 1 is the fp23b chipdrc site (VIA1.R.4:M2 at (1386.77-1386.87, 1414.10-1414.20), the one UNCLASSIFIED
# result of the sym_top_fp23b signoff) with the net's geometry exactly as the database holds it; its negative
# control runs the APSN2 rule (no via-enclosure / merged plates) on the same geometry and must MISS it, as the
# flow did.  Sections 2-4 keep the fp22 (wire plate) and fp23a (pin plate) classes and the rule's edges.
set S [file dirname [file normalize [info script]]]
if {$argc} { set LIB [lindex $argv 0] } elseif {[file exists $S/via1r4_lib.tcl]} { set LIB $S/via1r4_lib.tcl } else { set LIB $S/../tcl/via1r4_lib.tcl }
source $LIB
puts "library: [file normalize $LIB]"
set P 0 ; set F 0
proc ck {what got want} {
    if {$got eq $want} { puts [format "  ok    %-72s %s" $what $got] ; incr ::P } \
    else { puts [format "  FAIL  %-72s %s\n        want %s" $what $got $want] ; incr ::F }
}
proc rec {rects vias} { return [dict create rects $rects vias $vias] }
proc run1 {net rects vias {ks {1 2 3}} {opt {}}} { return [via1r4::detect_core [dict create $net [rec $rects $vias]] $ks 0.3 0.805 1.0 $opt] }
proc brief {sites} { set o {} ; foreach s $sites { lassign $s n v pb cb d k pk ; lappend o [list $v $k $pk $pb [format %.3f $d]] } ; return $o }
proc mv {vias id dy} {
    set o {}
    foreach v $vias {
        lassign $v i k cs
        if {$i eq $id} { set cs [lmap c $cs {lassign $c a b e f ; list $a [expr {$b+$dy}] $e [expr {$f+$dy}]}] }
        lappend o [list $i $k $cs]
    }
    return $o
}
# mcu0/afe1/rc_gclk_7484 as the fp23b final database holds it (sym_top_fp23b.final, dbGet dump 2026-12-03):
# every wire / patch wire box and every via enclosure (bot/top) and cut rectangle, absolute um.
set FP23B_RECTS {
    {M1 {1380.25 1411.81 1380.35 1411.99} v}
    {M2 {1380.25 1411.81 1380.35 1411.99} v}
    {M2 {1380.25 1411.81 1380.35 1412.19} v}
    {M3 {1380.25 1411.81 1380.35 1412.19} v}
    {M1 {1380.25 1415.81 1380.35 1415.99} v}
    {M2 {1380.25 1415.81 1380.35 1415.99} v}
    {M2 {1380.5 1411.495 1380.9 1411.905} v}
    {M3 {1380.5 1411.5 1380.9 1411.9} v}
    {M1 {1383.05 1410.01 1383.15 1410.19} v}
    {M2 {1383.05 1410.01 1383.15 1410.19} v}
    {M2 {1383.05 1410.01 1383.15 1410.39} v}
    {M3 {1383.05 1410.01 1383.15 1410.39} v}
    {M1 {1384.05 1410.01 1384.15 1410.19} v}
    {M2 {1384.05 1410.01 1384.15 1410.19} v}
    {M2 {1384.05 1410.21 1384.15 1410.59} v}
    {M3 {1384.05 1410.21 1384.15 1410.59} v}
    {M2 {1385.1 1410.095 1385.5 1410.505} v}
    {M3 {1385.1 1410.1 1385.5 1410.5} v}
    {M2 {1385.1 1411.495 1385.5 1411.905} v}
    {M3 {1385.1 1411.5 1385.5 1411.9} v}
    {M2 {1385.1 1412.895 1385.5 1413.305} v}
    {M3 {1385.1 1412.9 1385.5 1413.3} v}
    {M2 {1386.3 1407.495 1386.7 1407.905} v}
    {M3 {1386.3 1407.5 1386.7 1407.9} v}
    {M1 {1386.45 1407.81 1386.55 1408.19} v}
    {M2 {1386.45 1407.81 1386.55 1408.19} v}
    {M2 {1386.5 1410.095 1386.9 1410.505} v}
    {M3 {1386.5 1410.1 1386.9 1410.5} v}
    {M2 {1386.5 1412.9 1386.9 1413.3} v}
    {M3 {1386.495 1412.9 1386.905 1413.3} v}
    {M1 {1386.73 1414.1 1386.91 1414.2} v}
    {M2 {1386.77 1414.06 1386.87 1414.24} v}
    {M2 {1386.775 1411.61 1386.875 1411.99} v}
    {M3 {1386.775 1411.61 1386.875 1411.99} v}
    {M1 {1386.735 1411.85 1386.915 1411.95} v}
    {M2 {1386.775 1411.81 1386.875 1411.99} v}
    {M1 {1387.45 1403.66 1387.55 1404.04} v}
    {M2 {1387.45 1403.66 1387.55 1404.04} v}
    {M1 {1387.45 1405.975 1387.55 1406.355} v}
    {M2 {1387.45 1405.975 1387.55 1406.355} v}
    {M2 {1387.3 1406.895 1387.7 1407.305} v}
    {M3 {1387.3 1406.9 1387.7 1407.3} v}
    {M3 {1386.3 1406.9 1387.7 1407.3} w}
    {M2 {1386.775 1411.65 1386.875 1411.95} w}
    {M3 {1385.1 1411.5 1387.025 1411.9} w}
    {M2 {1386.65 1413.05 1386.75 1413.55} w}
    {M3 {1385.1 1412.9 1386.9 1413.3} w}
    {M2 {1386.3 1407.7 1386.7 1409.1} w}
    {M2 {1385.1 1410.1 1385.5 1411.9} w}
    {M2 {1380.5 1411.5 1380.9 1414.1} w}
    {M2 {1380.25 1413.85 1380.35 1415.95} w}
    {M3 {1380.1 1411.5 1380.5 1412.1} w}
    {M3 {1380.1 1411.5 1380.9 1411.9} w}
    {M2 {1380.1 1413.7 1380.9 1414.1} w}
    {M3 {1380.5 1411.5 1385.5 1411.9} w}
    {M3 {1382.9 1409.9 1383.3 1410.5} w}
    {M3 {1382.9 1410.1 1384.3 1410.5} w}
    {M2 {1384.05 1410.05 1384.15 1410.35} w}
    {M3 {1383.9 1410.1 1385.5 1410.5} w}
    {M3 {1385.1 1410.1 1386.9 1410.5} w}
    {M2 {1385.1 1411.5 1385.5 1413.3} w}
    {M3 {1386.3 1406.9 1386.7 1407.9} w}
    {M2 {1386.3 1407.5 1386.7 1408.1} w}
    {M2 {1386.3 1408.7 1386.9 1409.1} w}
    {M2 {1386.5 1408.7 1386.9 1410.5} w}
    {M2 {1386.65 1413.45 1386.815 1413.55} w}
    {M2 {1386.715 1413.45 1386.815 1413.75} w}
    {M2 {1386.715 1413.65 1386.87 1413.75} w}
    {M2 {1386.77 1413.65 1386.87 1414.2} w}
    {M2 {1387.3 1403.75 1387.7 1406.465} w}
    {M2 {1387.3 1406.065 1387.7 1407.3} w}
    {M2 {1380.25 1411.74 1380.35 1412.26} w}
    {M2 {1383.05 1409.94 1383.15 1410.46} w}
    {M2 {1386.775 1411.54 1386.875 1412.06} w}
}
set FP23B_VIAS {
    {VIA1_X@1380.3,1411.9 1 {{1380.25 1411.85 1380.35 1411.95}}}
    {VIA2_2CUT_N@1380.3,1411.9 2 {{1380.25 1411.85 1380.35 1411.95} {1380.25 1412.05 1380.35 1412.15}}}
    {VIA1_X@1380.3,1415.9 1 {{1380.25 1415.85 1380.35 1415.95}}}
    {CTS_2W1S_via2Array_1x2_HH_C@1380.7,1411.7 2 {{1380.65 1411.535 1380.75 1411.635} {1380.65 1411.765 1380.75 1411.865}}}
    {VIA1_X@1383.1,1410.1 1 {{1383.05 1410.05 1383.15 1410.15}}}
    {VIA2_2CUT_N@1383.1,1410.1 2 {{1383.05 1410.05 1383.15 1410.15} {1383.05 1410.25 1383.15 1410.35}}}
    {VIA1_X@1384.1,1410.1 1 {{1384.05 1410.05 1384.15 1410.15}}}
    {VIA2_2CUT_N@1384.1,1410.3 2 {{1384.05 1410.25 1384.15 1410.35} {1384.05 1410.45 1384.15 1410.55}}}
    {CTS_2W1S_via2Array_1x2_HH_C@1385.3,1410.3 2 {{1385.25 1410.135 1385.35 1410.235} {1385.25 1410.365 1385.35 1410.465}}}
    {CTS_2W1S_via2Array_1x2_HH_C@1385.3,1411.7 2 {{1385.25 1411.535 1385.35 1411.635} {1385.25 1411.765 1385.35 1411.865}}}
    {CTS_2W1S_via2Array_1x2_HH_C@1385.3,1413.1 2 {{1385.25 1412.935 1385.35 1413.035} {1385.25 1413.165 1385.35 1413.265}}}
    {CTS_2W1S_via2Array_1x2_HH_C@1386.5,1407.7 2 {{1386.45 1407.535 1386.55 1407.635} {1386.45 1407.765 1386.55 1407.865}}}
    {VIA1_2CUT_N@1386.5,1407.9 1 {{1386.45 1407.85 1386.55 1407.95} {1386.45 1408.05 1386.55 1408.15}}}
    {CTS_2W1S_via2Array_1x2_HH_C@1386.7,1410.3 2 {{1386.65 1410.135 1386.75 1410.235} {1386.65 1410.365 1386.75 1410.465}}}
    {CTS_2W1S_via2Array_2x1_VV_C@1386.7,1413.1 2 {{1386.535 1413.05 1386.635 1413.15} {1386.765 1413.05 1386.865 1413.15}}}
    {VIA1_V@1386.82,1414.15 1 {{1386.77 1414.1 1386.87 1414.2}}}
    {VIA2_2CUT_N@1386.825,1411.7 2 {{1386.775 1411.65 1386.875 1411.75} {1386.775 1411.85 1386.875 1411.95}}}
    {VIA1_V@1386.825,1411.9 1 {{1386.775 1411.85 1386.875 1411.95}}}
    {VIA1_2CUT_S@1387.5,1403.95 1 {{1387.45 1403.7 1387.55 1403.8} {1387.45 1403.9 1387.55 1404}}}
    {VIA1_2CUT_S@1387.5,1406.265 1 {{1387.45 1406.015 1387.55 1406.115} {1387.45 1406.215 1387.55 1406.315}}}
    {CTS_2W1S_via2Array_1x2_HH_C@1387.5,1407.1 2 {{1387.45 1406.935 1387.55 1407.035} {1387.45 1407.165 1387.55 1407.265}}}
}
set N mcu0/afe1/rc_gclk_7484
set SITE {VIA1_V@1386.82,1414.15 1 v:M2 {1386.5 1412.9 1386.9 1413.3} 0.800}

puts "1. fp23b: the pin-taper VIA1_V 0.800 um above the M2 enclosure of the net's own NDR via array"
ck "the fixed rule finds exactly the chipdrc site" [brief [run1 $N $FP23B_RECTS $FP23B_VIAS]] [list $SITE]
ck "  NEGATIVE CONTROL: the APSN2 plate set (wires + pins only) misses it" [brief [run1 $N $FP23B_RECTS $FP23B_VIAS {1 2 3} {vplates 0}]] {}
ck "  the cut 0.010 um further north (0.810 > D + grid): clean" [brief [run1 $N $FP23B_RECTS [mv $FP23B_VIAS VIA1_V@1386.82,1414.15 0.010]]] {}
ck "  the cut 0.005 um further north (0.805 = D + grid): still flagged" [llength [run1 $N $FP23B_RECTS [mv $FP23B_VIAS VIA1_V@1386.82,1414.15 0.005]]] 1
set two $FP23B_VIAS ; lappend two {VIA1_X@1386.82,1414.45 1 {{1386.77 1414.4 1386.87 1414.5}}}
ck "  a second VIA1 cut of the net 0.3 um away: clean (two cuts)" [brief [run1 $N $FP23B_RECTS $two]] {}
# without the via array (a VIA2_2CUT_N in its place: 0.10 x 0.38 enclosures) no plate is within reach
set noarr {} ; foreach r $FP23B_RECTS { if {!([lindex $r 2] eq "v" && [lindex $r 1] in {{1386.5 1412.9 1386.9 1413.3} {1386.495 1412.9 1386.905 1413.3}})} { lappend noarr $r } }
lappend noarr {M2 {1386.65 1413.01 1386.75 1413.39} v} {M3 {1386.65 1413.01 1386.75 1413.39} v}
ck "  the same net with a two-cut VIA2 in place of the 0.4 x 0.4 array: clean" [brief [run1 $N $noarr $FP23B_VIAS]] {}
ck "  VIA1 checked only: same single site" [brief [run1 $N $FP23B_RECTS $FP23B_VIAS {1}]] [list $SITE]
ck "  VIA2/VIA3 only: nothing (the net's VIA2s are all multi-cut)" [brief [run1 $N $FP23B_RECTS $FP23B_VIAS {2 3}]] {}

puts "2. the fp22 class (wire plate): mcu0/uart1/CTS_5 taper VIA1_X 0.800 um above its own 0.4 um NDR M2 plate"
# fp22 chipdrc VIA1.R.4:M2: cut y[675.90,676.00], plate top edge y 675.10 (fp22b EDIT 1 moved the via 0.05 north)
set R2 {{M2 {534.7 674.7 535.6 675.1} w} {M2 {534.85 675.05 534.95 676.05} w}
        {M2 {534.85 675.86 534.95 676.04} v} {M1 {534.85 675.86 534.95 676.04} v}}
set V2 {{VIA1_X@534.9,675.95 1 {{534.85 675.9 534.95 676.0}}}}
ck "found by the fixed rule (kind w)" [brief [run1 n2 $R2 $V2]] {{VIA1_X@534.9,675.95 1 w:M2 {534.7 674.7 535.6 675.1} 0.800}}
ck "  and with the APSN2 plate set (unchanged class)" [llength [run1 n2 $R2 $V2 {1 2 3} {vplates 0}]] 1
ck "  fp22b's fix (the via 0.05 um north, 0.850): clean" [brief [run1 n2 $R2 [mv $V2 VIA1_X@534.9,675.95 0.05]]] {}
set R2b [lrange $R2 0 0] ; lappend R2b {M2 {534.85 675.86 534.95 676.04} v} {M1 {534.85 675.86 534.95 676.04} v}
ck "  Branch1HasVia: the cut's metal does not reach the plate inside its halo -> clean" [brief [run1 n2 $R2b $V2]] {}
# fp23a mcu0/CTS_84 (A24's known over-flag): 0.75 x 0.75 um DIAGONAL off its M2 plate; chipdrc never flagged it
set R2c {{M2 {759.9 918.1 760.3 919.1} w} {M2 {760.25 918.95 760.35 919.95} w} {M2 {760.25 919.85 761.15 919.95} w}
         {M2 {761.05 919.81 761.15 919.99} v} {M1 {761.05 919.81 761.15 919.99} v}}
set V2c {{VIA1_X@761.1,919.9 1 {{761.05 919.85 761.15 919.95}}}}
ck "  fp23a CTS_84 diagonal 0.75 x 0.75 (Euclidean 1.061): clean (was an over-flag)" [brief [run1 n2 $R2c $V2c]] {}

puts "3. the fp23a class (pin plate): VIA3_X 0.35 um below a wide SRAM pin on M4"
set R3 {{M4 {793.89 234.9 794.23 235.24} p} {M3 {794.25 234.41 794.35 234.59} v} {M4 {794.21 234.45 794.39 234.55} v}}
set V3 {{VIA3_X@794.3,234.5 3 {{794.25 234.45 794.35 234.55}}}}
ck "found (kind p, no flood for pin plates)" [brief [run1 n3 $R3 $V3]] {{VIA3_X@794.3,234.5 3 p:M4 {793.89 234.9 794.23 235.24} 0.350}}

puts "4. merged metal and the on-plate rule"
# two 0.2 um M2 wires overlapping side by side hold a 0.35 x 1.0 region; neither is a plate on its own
set R4 {{M2 {10.0 10.0 10.2 11.0} w} {M2 {10.15 10.0 10.35 11.0} w} {M2 {10.15 11.0 10.25 11.7} w}
        {M2 {10.15 11.61 10.25 11.79} v} {M1 {10.11 11.65 10.29 11.75} v}}
set V4 {{VIA1_V@10.2,11.7 1 {{10.15 11.65 10.25 11.75}}}}
ck "a side-by-side pair holding a 0.35 um region is a plate (kind m)" [brief [run1 n4 $R4 $V4]] {{VIA1_V@10.2,11.7 1 m:M2 {10.0 10.0 10.35 11.0} 0.650}}
ck "  the APSN2 plate set misses it" [brief [run1 n4 $R4 $V4 {1 2 3} {vplates 0}]] {}
set R5 {{M2 {20.0 20.0 20.4 20.4} v} {M3 {20.0 20.0 20.4 20.4} v} {M2 {20.15 20.15 20.25 20.25} v}}
set V5 {{VIA1_X@20.2,20.2 1 {{20.15 20.15 20.25 20.25}}}}
ck "a single cut under the array's own enclosure is ON the plate: clean" [brief [run1 n5 $R5 $V5]] {}

puts "5. the reach is GEODESIC: measured through the net's own metal (chipdrc flags section 1's site, NOT these)"
# fp22 mcu0/timer1/CTS_1 (fp22 final database): straight 0.800 below the 2x1 array, but the stub drops at x 661.30
# and the cut sits 0.1 um east of it on a horizontal jog -> geodesic 0.900
set R7 {{M2 {662.25 819.05 662.35 822.1} w} {M2 {661.25 818.0 661.55 818.1} w} {M2 {661.25 818.0 661.35 819.15} w}
        {M2 {661.1 818.9 661.5 819.3} v} {M3 {661.095 818.9 661.505 819.3} v} {M1 {661.45 817.96 661.55 818.14} v}
        {M2 {661.45 817.96 661.55 818.14} v} {M2 {662.1 818.895 662.5 819.305} v} {M3 {662.1 818.9 662.5 819.3} v}}
set V7 {{VIA1_X@661.5,818.05 1 {{661.45 818.0 661.55 818.1}}}}
ck "fp22 timer1/CTS_1: straight 0.800, geodesic 0.900 -> clean (as chipdrc)" [brief [run1 mcu0/timer1/CTS_1 $R7 $V7]] {}
ck "  NEGATIVE CONTROL: the straight-line reach flags it (the over-flag)" [llength [run1 mcu0/timer1/CTS_1 $R7 $V7 {1 2 3} {geodesic 0}]] 1
ck "  geodesic value (explored to 1.0 um)" [via1r4::geodesic {661.1 818.9 661.5 819.3} [lmap r $R7 {expr {[lindex $r 0] eq "M2" ? [lindex $r 1] : [continue]}}] {661.45 818.0 661.55 818.1} 1.0] 0.9
# the same stub straight down onto the cut (the fp23b shape, mirrored): flagged
set R7b {{M2 {661.4 818.0 661.5 819.15} w} {M2 {661.1 818.9 661.5 819.3} v} {M2 {661.45 817.96 661.55 818.14} v} {M1 {661.45 817.96 661.55 818.14} v}}
ck "  the same cut fed by a straight stub: geodesic 0.800 -> flagged" [brief [run1 mcu0/timer1/CTS_1 $R7b $V7]] {{VIA1_X@661.5,818.05 1 v:M2 {661.1 818.9 661.5 819.3} 0.800}}
# fp23a mcu0/i3c0/rc_gclk_21780 (fp23a stopped database): straight 0.800 above the array, reached by a U-turn
set R8 {{M2 {566.85 1030.85 566.95 1031.7} w} {M3 {564.1 1030.7 567.1 1031.1} w} {M2 {566.65 1031.6 566.75 1032.0} w}
        {M2 {566.65 1031.6 566.95 1031.7} w} {M2 {566.65 1031.9 566.95 1032.0} w} {M2 {566.85 1027.9 566.95 1030.95} w}
        {M2 {566.7 1030.7 567.1 1031.1} v} {M3 {566.695 1030.7 567.105 1031.1} v} {M1 {566.85 1031.86 566.95 1032.04} v}
        {M2 {566.85 1031.86 566.95 1032.04} v}}
set V8 {{VIA1_X@566.9,1031.95 1 {{566.85 1031.9 566.95 1032.0}}}}
ck "fp23a i3c0/rc_gclk_21780: straight 0.800, U-turn path -> clean (as chipdrc)" [brief [run1 mcu0/i3c0/rc_gclk_21780 $R8 $V8]] {}
ck "  NEGATIVE CONTROL: the straight-line reach flags it" [llength [run1 mcu0/i3c0/rc_gclk_21780 $R8 $V8 {1 2 3} {geodesic 0}]] 1
# fp23b mcu0/irtr0/CTS_3: 0.350 x 0.745 um diagonal off the array
set R6 {{M2 {1003.45 927.85 1003.55 928.15} w} {M2 {1003.45 928.05 1004.15 928.15} w} {M2 {1004.05 928.05 1004.15 928.95} w}
        {M3 {1003.9 928.7 1004.9 929.1} w} {M1 {1003.45 927.81 1003.55 927.99} v} {M2 {1003.45 927.81 1003.55 927.99} v}
        {M2 {1003.9 928.695 1004.3 929.105} v} {M3 {1003.9 928.7 1004.3 929.1} v}}
set V6 {{VIA1_X@1003.5,927.9 1 {{1003.45 927.85 1003.55 927.95}}} {CTS_2W1S_via2Array_1x2_HH_C@1004.1,928.9 2 {{1004.05 928.735 1004.15 928.835} {1004.05 928.965 1004.15 929.065}}}}
ck "fp23b irtr0/CTS_3 (Chebyshev 0.745): clean (as chipdrc)" [brief [run1 mcu0/irtr0/CTS_3 $R6 $V6]] {}
ck "  geodesic of section 1's site is the straight 0.800" [via1r4::geodesic {1386.5 1412.9 1386.9 1413.3} [lmap r $FP23B_RECTS {expr {[lindex $r 0] eq "M2" ? [lindex $r 1] : [continue]}}] {1386.77 1414.1 1386.87 1414.2} 0.805] 0.8

puts "6. dbGet rect lists, any nesting"
ck "a 4-cut via's {{{r1} {r2} {r3} {r4}}} parses to 4 cuts" [llength [via1r4::abs_rects {{1.5 1476.5}} {{{-0.165 -0.165 -0.065 -0.065} {-0.165 0.065 -0.065 0.165} {0.065 -0.165 0.165 -0.065} {0.065 0.065 0.165 0.165}}}]] 4
ck "a single enclosure {{{r}}} parses to 1, offset by the via point" [via1r4::abs_rects {1 1} {{{-0.05 -0.09 0.05 0.09}}}] {{0.95 0.91 1.05 1.09}}
ck "a bare rect parses" [via1r4::abs_rects {1 1} {-0.05 -0.05 0.05 0.05}] {{0.95 0.95 1.05 1.05}}

puts "via1r4_test: $P passed, $F failed"
exit [expr {$F ? 1 : 0}]
