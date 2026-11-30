# wq27_antdrop.tcl -- classifier for the Castalia chip flow's WQ27 antenna census (verifyGeometry -antenna).
#
# Pure Tcl 8.6.  It has no place-and-route tool API and no technology data; the tool-side checks come in as
# callbacks.  The chip flow keeps a byte-identical copy beside its wq27_ant_lib.tcl and sources it from there.
# Offline suite: wq27_antdrop_test.tcl next to this file.
#
# Every antenna marker falls into exactly one of three classes:
#   waived   a marker on a special (power/ground) wire of a net the database calls power or ground.  This is the
#            standing class: a supply net charges no transistor gate.
#   dropped  [owner decision 2026-11-29] a marker on a SIGNAL wire whose box is degenerate (width or height
#            <= 0.001 um: zero area at report precision) AND whose net the process-antenna check reports clean.
#            Every dropped marker is logged, and the caller writes it to a sidecar file.  The signoff step then
#            requires the foundry antenna deck to be at its baseline before the cut counts as signed off.
#   other    everything else.  This class stops the cut.
#
# wq27ad::parse path       -> list of {operand layer box}; box is {} when the report gives no Bounds line
# wq27ad::classify markers pgpred paclean ?tol?
#                          -> {total nwaived other dropped}
#                             other   = list of {operand layer reason}
#                             dropped = list of {net layer box}
#   pgpred  callback: net -> 1 if the database calls the net power or ground
#   paclean callback: net -> 1 if the process-antenna check reports no violation on the net.  It is called only
#           for degenerate signal markers, so the caller can run the check lazily.
namespace eval wq27ad {}
proc wq27ad::parse {path} {
    if {[catch {open $path r} fp]} { return {} }
    set lines [split [read $fp] "\n"]
    close $fp
    set out {}
    set n [llength $lines]
    for {set i 0} {$i < $n} {incr i} {
        set line [lindex $lines $i]
        if {![string match "ANTENNA:*" $line]} { continue }
        if {[regexp {^ANTENNA: *(.*?) *\( *(\S+) *\)} $line -> op ly]} { } else { set op [string range $line 9 end] ; set ly "?" }
        set box {}
        for {set j [expr {$i + 1}]} {$j < $n && $j <= $i + 3} {incr j} {
            set l2 [lindex $lines $j]
            if {[string match "ANTENNA:*" $l2] || [regexp {^[A-Z]+: } $l2]} { break }
            if {[regexp {^Bounds *: *\( *([-0-9.]+), *([-0-9.]+) *\) *\( *([-0-9.]+), *([-0-9.]+) *\)} $l2 -> a b c d]} {
                set box [list $a $b $c $d] ; break
            }
        }
        lappend out [list $op $ly $box]
    }
    return $out
}
proc wq27ad::net {op} {
    if {[regexp {of Net +(.+)$} $op -> n]} { return [string trim $n] }
    return ""
}
proc wq27ad::degenerate {box {tol 0.001}} {
    if {[llength $box] != 4} { return 0 }
    foreach v $box { if {![string is double -strict $v]} { return 0 } }
    lassign $box a b c d
    set w [expr {abs($c - $a)}] ; set h [expr {abs($d - $b)}]
    return [expr {$w <= $tol + 1e-9 || $h <= $tol + 1e-9}]
}
proc wq27ad::classify {markers pgpred paclean {tol 0.001}} {
    set w 0 ; set other {} ; set dropped {}
    foreach e $markers {
        lassign $e op ly box
        set n [wq27ad::net $op]
        if {[string match "Special Wire of Net *" $op]} {
            if {$n eq ""} { lappend other [list $op $ly "the operand names no net"] ; continue }
            set pg 0
            if {[catch {set pg [{*}$pgpred $n]} e2]} { lappend other [list $op $ly "the net's power/ground status is unreadable ($e2)"] ; continue }
            if {!$pg} { lappend other [list $op $ly "net $n is not power or ground in the database"] ; continue }
            incr w
            continue
        }
        set why "not a Special Wire -- a signal-net antenna is what a diode fixes"
        if {$n eq ""} { lappend other [list $op $ly "$why; the operand names no net"] ; continue }
        if {![wq27ad::degenerate $box $tol]} {
            set bs [expr {[llength $box] == 4 ? "box {$box} is not degenerate" : "the report gives no Bounds"}]
            lappend other [list $op $ly "$why; $bs"] ; continue
        }
        set ok 0
        if {[catch {set ok [{*}$paclean $n]} e3]} { lappend other [list $op $ly "$why; degenerate, but the process-antenna check is unreadable ($e3)"] ; continue }
        if {!$ok} { lappend other [list $op $ly "$why; degenerate, but the process-antenna check reports net $n"] ; continue }
        lappend dropped [list $n $ly $box]
    }
    return [list [llength $markers] $w $other $dropped]
}
