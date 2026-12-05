################################################################################
# tile_pgvia_gate.tcl -- [VIA2FIX 2026-12-05] tile signoff gate: no single-cut via between a PG4 M2 strap and the M3
# landing of its grid stack (VIA2 link and the landing via3).  Tracked in the VestaRV repo as
# tools/pnr/tile_pgvia_gate.tcl; the flow runs a byte copy (gen/tile_pgvia_gate.tcl, md5-gated by
# gen/check_flow_mirrors.sh).  Driven by tile_pgvia_gate.sh on a COPY of the tile's final database; the detector is
# pg4via::census (pg4via_lib.tcl, beside this file).
#   env: PGVIA_DB PGVIA_OUT PGVIA_DESIGN PGVIA_TAG ; optional PGVIA_NETS ("VDD VSS"), PGVIA_LIST (50: bad sites listed)
# Result: $PGVIA_OUT/$PGVIA_TAG.pgvia.txt, last line VERDICT PASS | FAIL | ERROR <why>.
################################################################################
set DB   $::env(PGVIA_DB)
set OUT  $::env(PGVIA_OUT)
set D    $::env(PGVIA_DESIGN)
set TAG  $::env(PGVIA_TAG)
proc envd {k d} { expr {[info exists ::env($k)] && $::env($k) ne "" ? $::env($k) : $d} }
set NETS [envd PGVIA_NETS "VDD VSS"]
set NLIST [envd PGVIA_LIST 50]
file mkdir $OUT
set RES $OUT/$TAG.pgvia.txt
proc pv {s} { puts "### TILE PGVIA ### $s" ; flush stdout }
proc pv_err {why} { set fh [open $::RES w] ; puts $fh "VERDICT ERROR $why" ; close $fh ; pv "VERDICT ERROR $why" ; exit 2 }
source [file join [file dirname [file normalize [info script]]] pg4via_lib.tcl]
setMultiCpuUsage -localCpu 4
if {[catch {restoreDesign $DB $D} e]} { pv_err "restoreDesign failed: $e" }
set lines {}
set bad 0
set total 0
foreach net $NETS {
	if {[catch {set r [pg4via::census [list $net]]} e]} { pv_err "census $net: $e" }
	lappend lines "PGVIA $net [pg4via::summary $r]"
	incr bad [dict get $r single]
	incr total [dict get $r linked]
	set i 0
	foreach b [dict get $r bad] {
		if {[incr i] > $NLIST} { lappend lines "  ... [expr {[dict get $r single] - $NLIST}] more" ; break }
		lassign $b x y why
		lappend lines [format "  SINGLE %s (%.3f, %.3f) %s" $net $x $y $why]
	}
}
# a database with no linked crossing at all is not a pass: the detector found nothing to measure
if {$total == 0} { pv_err "no linked PG4 strap crossing found in $NETS (wrong database or the strap recognition broke)" }
set fh [open $RES w]
puts $fh "# tile_pgvia_gate on $DB ($D) -- PG4 strap->grid links: every VIA2 between a PG4 M2 strap and its stack's M3 landing, and the landing via3, must have >= 2 cuts"
foreach l $lines { puts $fh $l ; pv $l }
puts $fh [expr {$bad ? "VERDICT FAIL" : "VERDICT PASS"}]
close $fh
pv [expr {$bad ? "VERDICT FAIL ($bad single-cut crossing(s))" : "VERDICT PASS"}]
exit 0
