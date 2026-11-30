# samenet_cc.tcl -- connected-component solver for the Castalia chip flow's APSAMENET peel.
#
# Pure Tcl 8.6, with no place-and-route tool API and no technology data, so it runs under a plain
# tclsh (see samenet_cc_test.tcl next to it).  The chip flow keeps a byte-identical copy beside its
# samenet library and sources it from there.  That copy lives in the gitignored innovus/ tree; this
# file is the tracked record of it.
#
# The problem it solves: the flow deletes a redundant clock-shield piece of a ground net, and the
# rest of that shield tree can be left disconnected.  The tool reports each disconnected piece as an
# "open" box.  That box marks WHERE the open is.  It is not the piece's bounding box: the floating
# wires cross its edges.  So a rule that deletes only the shield objects lying fully inside the box
# can find nothing, and that stopped the fp22 and fp23a chip cuts.  This solver works on
# connectivity instead of containment.  Given every shape of one net inside a window, it returns the
# objects of the components that are both floating and made only of shield metal.
#
# INPUT   nodes: a list of {id layer x0 y0 x1 y1 shield}.
#           id      any string; two nodes with the same id are one object (a via's bottom and top
#                   pads) and are always joined.
#           layer   the routing layer name; contact is same-layer only.
#           x0..y1  the rectangle, x0<=x1 and y0<=y1.
#           shield  1 if the object has shield status, else 0.
#         win: {w0 w1 w2 w3}, the window the nodes were collected from.
#         tol: the contact tolerance in microns.  Default 0.0005, so rectangles whose edges only
#              touch are connected.
# OUTPUT  {ids ncomp nnodes}:
#           ids     the distinct ids to delete, in first-seen order;
#           ncomp   how many floating shield-only components they make up;
#           nnodes  the input node count.
#
# ANCHORING is conservative.  A component is kept if it holds any non-shield node, or any node that
# reaches the window edge or beyond it, because what the window cannot see is assumed connected.
# A component made only of shield metal and lying strictly inside the window is floating.  Over-
# connecting is the safe direction: it keeps metal, and the caller's re-check then fails loudly.
# Under-connecting would delete metal, so the caller must hand over EVERY shape of the net in the
# window, including regular wires and vias.
namespace eval samenet {}
proc samenet::_cc_solve {nodes win {tol 0.0005}} {
    set n [llength $nodes]
    if {!$n} { return [list {} 0 0] }
    if {[llength $win] != 4} { return -code error "samenet::_cc_solve: window '$win' is not {x0 y0 x1 y1}" }
    lassign $win w0 w1 w2 w3
    # union-find with path halving
    set par {} ; for {set i 0} {$i < $n} {incr i} { lappend par $i }
    set find {{parName i} {
        upvar 1 $parName p
        while {[lindex $p $i] != $i} { set g [lindex $p [lindex $p $i]] ; lset p $i $g ; set i $g }
        return $i
    }}
    set ids {} ; set boxes {} ; set layers {} ; set shs {}
    set first [dict create]
    for {set i 0} {$i < $n} {incr i} {
        set nd [lindex $nodes $i]
        if {[llength $nd] != 7} { return -code error "samenet::_cc_solve: node $i '$nd' is not {id layer x0 y0 x1 y1 shield}" }
        lassign $nd id L a b e f sh
        foreach v [list $a $b $e $f] { if {![string is double -strict $v]} { return -code error "samenet::_cc_solve: node $i '$nd' has a non-numeric coordinate" } }
        if {$a > $e || $b > $f} { return -code error "samenet::_cc_solve: node $i '$nd' is not normalised (x0<=x1, y0<=y1)" }
        lappend ids $id ; lappend layers $L ; lappend boxes [list $a $b $e $f] ; lappend shs [expr {$sh ? 1 : 0}]
        # same object -> one component
        if {[dict exists $first $id]} {
            set r1 [apply $find par $i] ; set r2 [apply $find par [dict get $first $id]]
            if {$r1 != $r2} { lset par $r1 $r2 }
        } else { dict set first $id $i }
    }
    # same-layer contact: x-sorted sweep
    set ord {} ; for {set i 0} {$i < $n} {incr i} { lappend ord [list $i [lindex $boxes $i 0]] }
    set ord [lsort -real -index 1 $ord]
    for {set p 0} {$p < $n} {incr p} {
        set i [lindex $ord $p 0] ; set Li [lindex $layers $i]
        lassign [lindex $boxes $i] a0 a1 a2 a3
        for {set q [expr {$p + 1}]} {$q < $n} {incr q} {
            set j [lindex $ord $q 0]
            lassign [lindex $boxes $j] b0 b1 b2 b3
            if {$b0 > $a2 + $tol} { break }
            if {[lindex $layers $j] ne $Li} { continue }
            if {$b1 > $a3 + $tol || $b3 < $a1 - $tol} { continue }
            set r1 [apply $find par $i] ; set r2 [apply $find par $j]
            if {$r1 != $r2} { lset par $r1 $r2 }
        }
    }
    # anchors: a non-shield node, or a node touching or crossing the window edge
    set anch [dict create]
    for {set i 0} {$i < $n} {incr i} {
        lassign [lindex $boxes $i] a0 a1 a2 a3
        if {![lindex $shs $i] || $a0 <= $w0 || $a1 <= $w1 || $a2 >= $w2 || $a3 >= $w3} { dict set anch [apply $find par $i] 1 }
    }
    set del [dict create] ; set comps [dict create]
    for {set i 0} {$i < $n} {incr i} {
        set r [apply $find par $i]
        if {[dict exists $anch $r]} { continue }
        dict set del [lindex $ids $i] 1 ; dict set comps $r 1
    }
    return [list [dict keys $del] [dict size $comps] $n]
}
