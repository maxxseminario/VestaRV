# pg4via_test.tcl -- offline suite for the pure procs of pg4via_lib.tcl.  No licence, no tool:
#   tclsh tools/pnr/pg4via_test.tcl        -> "pg4via_test: N passed, 0 failed", exit 0
# The chip flow keeps a byte-identical copy as gen/pg4via_test.tcl; the library is looked up beside this file
# (tracked layout and gen/), or taken from argv[0].
# Geometry is the fp23d tile's, read off its final database (probe 2026-12-05): the M8-row crossing at (109.25, 53.5)
# (strap 109.1-109.4, via3 landing 0.3 x 2.6) and the M7-stripe crossing at (205.25, 84.3) (landing 0.52 x 0.10).
set S [file dirname [file normalize [info script]]]
if {$argc} { set LIB [lindex $argv 0] } else { set LIB $S/pg4via_lib.tcl }
source $LIB
puts "library: [file normalize $LIB]"
set P 0 ; set F 0
proc ck {what got want} {
    if {$got eq $want} { puts [format "  ok    %-72s %s" $what $got] ; incr ::P } \
    else { puts [format "  FAIL  %-72s %s\n        want %s" $what $got $want] ; incr ::F }
}
proc r3 {r} { return [pg4via::fmt $r] }

puts "1. cut arithmetic (via2Array: cut 0.10, pitch 0.23, enclosure 0.04 / 0.0)"
ck "thin landing on the strap, 0.30 x 0.10 -> 1 cut (the fp23d single cut)" [pg4via::ncuts 0.30 0.10] 1
ck "tall landing on the strap, 0.30 x 2.60 -> 11 cuts (probe: via2Array_6, 11)" [pg4via::ncuts 0.30 2.60] 11
ck "0.30 x 0.41 -> 2 cuts (exact)" [pg4via::ncuts 0.30 0.41] 2
ck "0.30 x 0.40 -> 2 cuts (0.1 enclosure across, 0 at the ends: legal)" [pg4via::ncuts 0.30 0.40] 2
ck "0.30 x 0.32 -> 1 cut" [pg4via::ncuts 0.30 0.32] 1
ck "0.30 x 0.42 -> 2 cuts (the 2-cut pad)" [pg4via::ncuts 0.30 0.42] 2
ck "0.30 x 8.00 -> 35 cuts" [pg4via::ncuts 0.30 8.00] 35
ck "a 0.33-wide overlap still cannot take 2 cuts across a 0.3 strap's direction" [pg4via::fit 0.30 0.0] 1
ck "pad_len 2 = 0.42" [format %.3f [pg4via::pad_len 2]] 0.420
ck "pad_len 3 = 0.65" [format %.3f [pg4via::pad_len 3]] 0.650
ck "pad_len 4 = 0.88" [format %.3f [pg4via::pad_len 4]] 0.880
foreach n {2 3 4} { ck "pad_len $n holds $n cuts on the strap" [pg4via::ncuts 0.30 [pg4via::pad_len $n]] $n }

puts "2. rectangles"
ck "isect" [r3 [pg4via::isect {109.1 0 109.4 140} {109.1 52.2 109.4 54.8}]] "109.100 52.200 109.400 54.800"
ck "isect of edge-touching rects is empty" [pg4via::isect {0 0 1 1} {1 0 2 1}] {}
ck "touch counts a shared edge" [pg4via::touch {0 0 1 1} {1 0 2 1}] 1
ck "touch: 0.01 apart is not touching" [pg4via::touch {0 0 1 1} {1.01 0 2 1}] 0
ck "inside" [pg4via::inside {109.2 53.45 109.3 53.55} {109.1 0 109.4 140}] 1
ck "legacy pad = the old 0.2 x 0.08" [r3 [pg4via::legacy_pad 109.25 53.5]] "109.150 53.460 109.350 53.540"

puts "3. candidates"
set strapA {109.1 0.0 109.4 140.0} ; set landA {109.1 52.2 109.4 54.8}
set c [pg4via::candidates $strapA $landA]
ck "TALL crossing: exactly one candidate" [llength $c] 1
ck "TALL crossing: the candidate IS the overlap (no new M3 area), 11 cuts" [list [r3 [lindex $c 0 0]] [lindex $c 0 1] [lindex $c 0 2]] [list "109.100 52.200 109.400 54.800" 11 overlap]
set strapB {205.1 0.0 205.4 140.0} ; set landB {204.99 84.25 205.51 84.35}
set c [pg4via::candidates $strapB $landB]
ck "THIN crossing: 9 candidates (4,3,2 cuts x centre/low/high)" [llength $c] 9
ck "THIN: best = 4 cuts centred, 0.3 wide on the strap" [list [r3 [lindex $c 0 0]] [lindex $c 0 1] [lindex $c 0 2]] [list "205.100 83.860 205.400 84.740" 4 centre]
ck "THIN: last = 2 cuts flush high" [list [r3 [lindex $c end 0]] [lindex $c end 1] [lindex $c end 2]] [list "205.100 83.930 205.400 84.350" 2 high]
set ok 1
foreach e $c {
    lassign $e r n k
    if {![pg4via::inside $r $strapB]} { set ok 0 }
    lassign $r x0 y0 x1 y1
    if {$y0 > 84.25 + 1e-9 || $y1 < 84.35 - 1e-9} { set ok 0 }
    if {[pg4via::ncuts_box $r] < 2} { set ok 0 }
}
ck "THIN: every candidate is on the strap, covers the landing and holds >= 2 cuts" $ok 1
set c [pg4via::candidates {205.1 84.0 205.4 140.0} $landB]
set lows 0 ; foreach e $c { if {[lindex $e 0 1] < 84.0 - 1e-9} { incr lows } }
ck "THIN at a strap end: no candidate leaves the strap" $lows 0
ck "THIN at a strap end: the 2-cut low pad survives" [expr {[lsearch -index 2 $c low] >= 0}] 1
ck "a via3 landing off the strap: no candidate" [pg4via::candidates $strapB {206.0 84.25 206.5 84.35}] {}
set c [pg4via::candidates {100.0 53.35 113.625 53.65} {109.1 53.45 109.4 53.55}]
ck "horizontal M2 (ladder link): candidates run along x, 0.3 high" [list [r3 [lindex $c 0 0]] [lindex $c 0 1]] [list "108.810 53.350 109.690 53.650" 4]

puts "4. detector core (classify)"
set sites [list \
    [dict create x 109.25 y 53.5 via3n 11 links {{via2Array_45 1}}] \
    [dict create x 205.25 y 84.3 via3n 2 links {{via2Array_45 1}}] \
    [dict create x 13.25 y 4.3 via3n 2 links {{via2Array_5 1}}] \
    [dict create x 309.25 y 53.5 via3n 11 links {{via2Array_6 11}}] \
    [dict create x 405.25 y 84.3 via3n 2 links {{via2Array_3 2}}] \
    [dict create x 505.25 y 84.3 via3n 2 links {}] \
    [dict create x 605.25 y 84.3 via3n 1 links {{via2Array_3 2}}]]
set r [pg4via::classify $sites]
ck "sites / linked / unlinked" [list [dict get $r sites] [dict get $r linked] [dict get $r unlinked]] {7 6 1}
ck "multi / single / via3single" [list [dict get $r multi] [dict get $r single] [dict get $r via3single]] {2 4 1}
ck "single-cut VIA2 masters" [dict get $r bymaster] {via2Array_45 2 via2Array_5 1}
ck "bad sites name the cause" [lindex [dict get $r bad] end] {605.25 84.3 {via3 1 cut}}
ck "summary line" [pg4via::summary $r] "crossings 7 linked 6 multi-cut 2 SINGLE-CUT 4 (via3 single 1) unlinked 1 ; single-cut VIA2 masters: via2Array_45=2 via2Array_5=1"
set r [pg4via::classify [list [dict create x 1 y 1 via3n 11 links {{via2Array_6 11} {via2Array_45 1}}]]]
ck "a crossing with a multi-cut AND a single-cut link is still flagged" [dict get $r single] 1
set r [pg4via::classify [list [dict create x 1 y 1 via3n 2 links {{via2Array_45 1 0xA}}] [dict create x 1 y 2 via3n 11 links {{via2Array_45 1 0xA}}]]]
ck "a single-cut via shared by two crossings: both flagged, master tallied once" [list [dict get $r single] [dict get $r bymaster]] {2 {via2Array_45 1}}
ck "empty input" [pg4via::summary [pg4via::classify {}]] "crossings 0 linked 0 multi-cut 0 SINGLE-CUT 0 (via3 single 0) unlinked 0"

puts "5. dbGet rect lists, any nesting"
ck "one nested list of 3 cuts parses to 3" [llength [pg4via::rects {{{109.07 52.42 109.43 52.78} {109.07 53.32 109.43 53.68} {109.07 54.22 109.43 54.58}}}]] 3
ck "a single rect {{r}} parses to 1" [pg4via::rects {{109.2 53.45 109.3 53.55}}] {{109.2 53.45 109.3 53.55}}
ck "strap test: 0.3 x 140 vertical" [pg4via::is_strap {109.1 0.0 109.4 140.0}] 1
ck "strap test: 0.3 x 0.5 is too short" [pg4via::is_strap {109.1 0.0 109.4 0.5}] 0
ck "strap test: 0.2 wide is not a strap" [pg4via::is_strap {109.1 0.0 109.3 140.0}] 0

puts "6. reservation split (blockage minus existing special M3)"
ck "thin pad + halo minus the landing +-0.10: two pieces" [lmap r [pg4via::split_y {204.95 83.78 205.55 84.72} {{84.15 84.45}}] {r3 $r}] [list "204.950 83.780 205.550 84.150" "204.950 84.450 205.550 84.720"]
ck "overlapping exclusions merge" [lmap r [pg4via::split_y {0 0 1 2} {{0.5 1.0} {0.8 1.2}}] {r3 $r}] [list "0.000 0.000 1.000 0.500" "0.000 1.200 1.000 2.000"]
ck "an exclusion covering everything leaves nothing" [pg4via::split_y {0 0 1 2} {{-1 3}}] {}
ck "slivers under 0.05 are dropped" [lmap r [pg4via::split_y {0 0 1 1} {{0.03 0.97}}] {r3 $r}] {}
ck "no exclusion: the rect itself" [lmap r [pg4via::split_y {0 0 1 1} {}] {r3 $r}] [list "0.000 0.000 1.000 1.000"]

puts "pg4via_test: $P passed, $F failed"
exit [expr {$F ? 1 : 0}]
