# samenet_cc_test.tcl -- offline suite for samenet::_cc_solve (samenet_cc.tcl).  No licence, no tool:
#   tclsh tools/pnr/samenet_cc_test.tcl        -> "samenet_cc_test: N passed, 0 failed", exit 0
# The chip flow keeps a byte-identical copy as gen/samenet_peel_test.tcl.  The solver is looked up beside this
# file (the tracked layout), else in ../tcl/ (the flow layout), or taken from argv[0].
# The geometry is synthetic but laid out the way the failing chip sites were: a ground rail, a clock
# shield tree hanging off it through one piece that the flow trims, and the tool's "open" box at the
# location of the cut-off part, with shield wires crossing that box's edges.
set S [file dirname [file normalize [info script]]]
if {$argc} { set SOLVER [lindex $argv 0] } elseif {[file exists $S/samenet_cc.tcl]} { set SOLVER $S/samenet_cc.tcl } else { set SOLVER $S/../tcl/samenet_cc.tcl }
source $SOLVER
puts "solver: [file normalize $SOLVER]"
set P 0 ; set F 0
proc ck {what got want} {
    if {$got eq $want} { puts [format "  ok    %-70s %s" $what $got] ; incr ::P } \
    else { puts [format "  FAIL  %-70s %s\n        want %s" $what $got $want] ; incr ::F }
}
proc ids {r} { lsort [lindex $r 0] }
# the rule the flow used before the fix: delete shield nodes lying fully inside the open box (+-0.01)
proc boxrule {nodes box} {
    lassign $box a b e f
    set a [expr {$a - 0.01}] ; set b [expr {$b - 0.01}] ; set e [expr {$e + 0.01}] ; set f [expr {$f + 0.01}]
    set hit {}
    foreach nd $nodes {
        lassign $nd id L x0 y0 x1 y1 sh
        if {$sh && $x0 >= $a && $y0 >= $b && $x1 <= $e && $y1 <= $f} { lappend hit $id }
    }
    return [lsort -unique $hit]
}
set W {760 780 800 820}

puts "1. the fp23a class: the trim cut the tree's only link to the rail"
# VSS M1 rail (regular, anchors) y 790; shield M3 trunk x 770..790 y 800; M3 branch up to y 805;
# the M3 link that reached the rail was TRIMMED (absent); an M2 shield spur hangs off the trunk via V23.
set N1 {
    {rail   M1 762 789.9 798 790.1 0}
    {trunk  M3 770 799.95 790 800.05 1}
    {branch M3 779.95 800 780.05 805 1}
    {v23    M2 784.95 799.95 785.05 800.05 1}
    {v23    M3 784.95 799.95 785.05 800.05 1}
    {spur   M2 784.95 796 785.05 800 1}
}
set r [samenet::_cc_solve $N1 $W]
ck "all four floating shield objects peeled" [ids $r] {branch spur trunk v23}
ck "  as one component, six nodes" [lrange $r 1 2] {1 6}
# the open box reported at the cut, around the branch foot: every shield wire crosses its edges
ck "  the pre-fix box rule finds nothing in the open box (the FATAL)" [boxrule $N1 {779.41 799.61 781.55 802.15}] {}

puts "2. the same tree still linked to the rail: nothing moves"
set N2 [concat $N1 [list {link M3 775 790 775.1 800 1} {vr M1 775 789.95 775.1 790.05 0} {vr M3 775 789.95 775.1 790.05 0}]]
ck "a via to the rail anchors the tree" [ids [samenet::_cc_solve $N2 $W]] {}

puts "3. contact rules"
ck "edge-to-edge abutment on one layer connects" \
   [ids [samenet::_cc_solve {{r M3 762 790 770 790.1 0} {s M3 770 790 775 790.1 1}} $W]] {}
ck "corner-only contact connects (tolerance 0.0005)" \
   [ids [samenet::_cc_solve {{r M3 762 790 770 790.1 0} {s M3 770 790.1 775 790.2 1}} $W]] {}
ck "a 0.001 um gap does not connect" \
   [ids [samenet::_cc_solve {{r M3 762 790 770 790.1 0} {s M3 770.001 790 775 790.1 1}} $W]] {s}
ck "overlap on DIFFERENT layers without a via does not connect" \
   [ids [samenet::_cc_solve {{r M2 762 790 770 790.1 0} {s M3 765 790 775 790.1 1}} $W]] {s}
ck "a via's two pads join its two layers" \
   [ids [samenet::_cc_solve {{r M2 762 790 770 790.1 0} {v M2 769 790 769.1 790.1 1} {v M3 769 790 769.1 790.1 1} {s M3 769 790 775 790.1 1}} $W]] {}

puts "4. anchoring is conservative"
ck "a floating shield piece touching the window edge is kept" \
   [ids [samenet::_cc_solve {{s M3 760 800 765 800.1 1}} $W]] {}
ck "a floating shield piece crossing the window edge is kept" \
   [ids [samenet::_cc_solve {{s M3 795 800 805 800.1 1}} $W]] {}
ck "a floating component holding one non-shield wire is kept whole" \
   [ids [samenet::_cc_solve {{s M3 770 800 775 800.1 1} {w M3 775 800 776 800.1 0}} $W]] {}
set r [samenet::_cc_solve {{a M3 770 800 771 800.1 1} {b M3 790 810 791 810.1 1} {c M3 771 800 772 800.1 1}} $W]
ck "two separate floating components, both peeled" [ids $r] {a b c}
ck "  counted as two" [lindex $r 1] 2

puts "5. input checking"
ck "empty input" [samenet::_cc_solve {} $W] {{} 0 0}
ck "a malformed node is an error" [catch {samenet::_cc_solve {{a M3 1 2 3}} $W}] 1
ck "a non-normalised box is an error" [catch {samenet::_cc_solve {{a M3 3 2 1 4 1}} $W}] 1
ck "a malformed window is an error" [catch {samenet::_cc_solve {{a M3 1 2 3 4 1}} {1 2 3}}] 1
ck "a non-numeric coordinate is an error" [catch {samenet::_cc_solve {{a M3 1 2 x 4 1}} $W}] 1

puts "6. order independence"
set rev [lreverse $N1]
ck "reversed input, same answer" [ids [samenet::_cc_solve $rev $W]] {branch spur trunk v23}

puts [format "samenet_cc_test: %d passed, %d failed" $P $F]
exit [expr {$F ? 1 : 0}]
