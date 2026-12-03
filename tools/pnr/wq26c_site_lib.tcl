# =============================================================================
# wq26c_site_lib.tcl -- ONE FILE, TWO HOMES (identical md5 in
#   innovus/common/MCU_castalia_penta_pt/tcl/  and
#   innovus/common/MCU_castalia_penta_pt_core/tcl/ ),
# gated by gen_chip_geometry.py's SHARED list exactly as cpr6_gate_lib.tcl has
# been since D19.
#
# Y10 (2026-09-22) -- EXTRACTED VERBATIM from both drivers, where the same code
# had two copies kept identical by hand.  Y8-6 is the first change to it, and a
# change to a block with two copies is how the Y5-C drift started.
#
# Unit test, no Innovus and no licence:   tclsh tcl/wq26c_site_test.tcl
# =============================================================================
################################################################################
# X3 (2026-09-15) -- WQ26c SITE FINDER.
#
# W14's macro guard refuses an insertion point that lands inside a macro.  On
# core cut c3 that refused 44 of the 45 violating endpoints in one pass: the
# endpoints are TILE BOUNDARY PINS, so the pin's own coordinate is inside the
# tile abstract by construction, and the guard turned "do not place it there"
# into "do not fix it at all" -- hold parked at -0.013 ns with 13 violating and
# WQ26b FATALed.  The fix is the one the c2 out-of-flow repair driver used by
# hand: keep the repeater, MOVE THE POINT to the nearest free row site outside
# every macro.  Refusal survives only as the fallback when no site is free
# within reach.
#
# FILLER instances do not block a site: the caller deletes the filler in a 40 um
# window around the point immediately afterwards (`deleteFiller -prefix FILLER`).
# FILLTIE and every real cell DO block, because nothing removes them.
################################################################################
proc wq26c_box4 {o} {
    set b [dbGet $o.box -e]
    if {[llength $b] == 1} { set b [lindex $b 0] }
    if {[llength $b] != 4} { return {} }
    return $b
}
proc wq26c_isect {a b} {
    lassign $a ax0 ay0 ax1 ay1
    lassign $b bx0 by0 bx1 by1
    return [expr {!($ax1 <= $bx0 || $bx1 <= $ax0 || $ay1 <= $by0 || $by1 <= $ay0)}]
}
proc wq26c_macros {} {
    set out {}
    foreach mp [dbGet -p2 top.insts.cell.subClass block -e] {
        if {$mp eq "" || $mp eq "0x0"} { continue }
        set b [wq26c_box4 $mp]
        if {[llength $b] != 4} { continue }
        lappend out [list [dbGet $mp.name] $b]
    }
    return $out
}
proc wq26c_in_macro {px py macros} {
    foreach m $macros {
        lassign [lindex $m 1] x0 y0 x1 y1
        if {$px >= $x0 && $px <= $x1 && $py >= $y0 && $py <= $y1} { return [lindex $m 0] }
    }
    return ""
}
proc wq26c_rows {} {
    set out {}
    foreach r [dbGet top.fPlan.rows -e] {
        set b [dbGet $r.box -e]
        if {[llength $b] == 1} { set b [lindex $b 0] }
        if {[llength $b] != 4} { continue }
        lappend out $b
    }
    return $out
}
proc wq26c_cell_w {cell} {
    foreach ip [dbGet -p2 top.insts.cell.name $cell -e] {
        set b [wq26c_box4 $ip]
        if {[llength $b] == 4} { return [expr {[lindex $b 2] - [lindex $b 0]}] }
    }
    return 3.0
}
proc wq26c_site_free {bx macros} {
    foreach m $macros { if {[wq26c_isect $bx [lindex $m 1]]} { return 0 } }
    lassign $bx qx0 qy0 qx1 qy1
    set q [list [expr {$qx0 - 0.001}] [expr {$qy0 - 0.001}] [expr {$qx1 + 0.001}] [expr {$qy1 + 0.001}]]
    foreach ip [dbQuery -area $q -objType inst] {
        if {[string match "FILLER*" [dbGet $ip.name -e]]} { continue }
        set ib [wq26c_box4 $ip]
        if {[llength $ib] != 4} { continue }
        if {[wq26c_isect $bx $ib]} { return 0 }
    }
    return 1
}
proc wq26c_legal_pt {px py w macros rows reach} {
    set cand {}
    foreach rb $rows {
        lassign $rb rx0 ry0 rx1 ry1
        if {($rx1 - $rx0) < $w} { continue }
        lappend cand [list [expr {abs(($ry0 + $ry1) / 2.0 - $py)}] $rb]
    }
    set cand [lsort -real -index 0 $cand]
    foreach c $cand {
        if {[lindex $c 0] > $reach} { break }
        lassign [lindex $c 1] rx0 ry0 rx1 ry1
        for {set dx 0.0} {$dx <= $reach} {set dx [expr {$dx + 0.4}]} {
            foreach sgn {1 -1} {
                set tx [expr {$px - $w / 2.0 + $sgn * $dx}]
                if {$tx < $rx0 || $tx + $w > $rx1} { continue }
                set tbx [list $tx $ry0 [expr {$tx + $w}] $ry1]
                if {![wq26c_site_free $tbx $macros]} { continue }
                return [list [expr {$tx + $w / 2.0}] [expr {($ry0 + $ry1) / 2.0}]]
            }
        }
    }
    return {}
}
# ---------------------------------------------------------------------------
# Y5 (2026-09-17) -- THE LAUNCH-SIDE FALLBACK.
#
# THE DEFECT, measured on core cut c5.  X3's site finder relocates an insertion
# point that lands inside a macro to the nearest free row site within reach.  On
# the O10 FLAT floorplan four of the five violating hold endpoints are tile
# INPUT pins on the bottom row's band-facing edge at y 450.74, and the 788 um
# band directly above them is occupied edge to edge by the five shared-RAM
# macros and their 4 um halos from y 448 to y 839.  There is no free row site
# within any reach worth calling local: the nearest is ~390 um away, and the
# finder correctly refused all four.  Hold parked at -0.017 ns and WQ26b FATALed
# with "ECO pass 2 inserted 0 hold-fixing cells".
#
# THE FIX IS THAT THE REPEATER DOES NOT HAVE TO SIT AT THE SINK.  A hold fix is
# delay added anywhere on the launch-to-capture path, and `ecoAddRepeater -term`
# is TERMINAL scoped: the buffer it inserts drives only that pin, whatever its
# -loc.  The driver of a tile input pin is a standard cell in the band by
# construction, so the launch end of every one of these paths sits in free rows.
# So: try the pin, then the nearest free site to the pin, then the nearest free
# site to the DRIVER.  The macro guard is unchanged -- every candidate still
# comes out of wq26c_legal_pt, which never returns a point inside a macro.
#
# The extra wire the launch-side placement carries ADDS hold margin (it is on
# the same path) and costs setup.  The distance is logged per insertion and the
# WQ26 signoff setup gate is what refuses it if it ever costs too much.
proc wq26c_driver_pt {np} {
	# the net's output instTerm, i.e. the launch end of the path.
	foreach it [dbGet -e $np.instTerms] {
		if {[dbGet -e $it.isOutput] != 1} { continue }
		set pt [dbGet -e $it.pt]
		if {$pt ne "" && $pt ne "0x0"} {
			foreach {dx dy} [lindex $pt 0] {}
			if {$dx eq ""} { foreach {dx dy} $pt {} }
			if {$dx ne ""} { return [list $dx $dy] }
		}
		set ib [dbGet -e [dbGet $it.inst].box]
		if {[llength $ib] == 1} { set ib [lindex $ib 0] }
		if {[llength $ib] == 4} { return [centerBox $ib] }
	}
	return {}
}
# ---------------------------------------------------------------------------
# Y10 (2026-09-22) -- THE LAUNCH-END RELOCATION IS BOUNDED, AND THE BOUND IS
# CHECKED RATHER THAN ASSUMED.  (Y8-6.)
#
# WHAT Y8 MEASURED, and what it means.  Chip cut chip_2mm_b relocated 14 of 19
# insertion points to the launch end, the farthest 732.8 um from the endpoint's
# own pin, and Y8-6 recorded that as "the launch-end fallback has no distance
# cap".  Re-measured here: the fallback IS bounded, but by the reach from the
# DRIVER, not from the pin.  `wq26c_legal_pt` keeps candidate rows within
# $reach in y and scans at most $reach in x, so every launch point it returns
# is inside a 2*reach square centred on the driver -- at most hypot(60,60) =
# 84.9 um from it at the default reach.  The 391-733 um Y8 logged is the
# pin-to-repeater distance, which is the LENGTH OF THE PATH, not a search
# radius: the driver of a tile boundary pin sits in the control band several
# hundred um away by construction, and putting the repeater beside its driver
# is the whole of Y5's fix.
#
# CAPPING THE PIN DISTANCE WOULD BE THE WRONG LEVER and is deliberately not
# done: it refuses every one of these endpoints, hold parks, and WQ26b FATALs
# with "ECO pass 2 inserted 0 hold-fixing cells" -- exactly the c5 failure Y5
# was written to remove.
#
# SO THE BOUND IS MADE EXPLICIT INSTEAD OF EMERGENT.  `PENTA_HOLDREP_LAUNCH_REACH`
# (default: the search reach) is the radius allowed around the DRIVER, and the
# point the site finder returns is measured against it before it is accepted.
# A point beyond it is REFUSED -- the caller reports the endpoint and leaves it
# to optDesign / the next ECO pass, which is the same disposition as the maxn
# cap -- rather than relocated across the die.  Today the check never fires at
# the default, and that is the point: it is the property the policy always
# meant to have, now stated once and tested, so that a later widening of the
# row scan or a different driver-point source cannot quietly lose it.
# ---------------------------------------------------------------------------
proc wq26c_launch_reach {reach} {
	if {[info exists ::env(PENTA_HOLDREP_LAUNCH_REACH)]
	    && [string is double -strict $::env(PENTA_HOLDREP_LAUNCH_REACH)]
	    && $::env(PENTA_HOLDREP_LAUNCH_REACH) > 0} {
		return [expr {double($::env(PENTA_HOLDREP_LAUNCH_REACH))}]
	}
	return [expr {double($reach)}]
}
# Returns {x y how}: how is `pin` (the pin's own point is legal), `near` (X3's
# relocation), `launch` (this fallback) or {} when nothing is reachable.  A
# refusal carries no point on purpose: the caller logs the endpoint and skips.
proc wq26c_choose_pt {px py np w macros rows reach} {
	set ::WQ26C_REFUSAL ""
	set in [wq26c_in_macro $px $py $macros]
	if {$in eq ""} { return [list $px $py pin] }
	set p [wq26c_legal_pt $px $py $w $macros $rows $reach]
	if {[llength $p] == 2} { return [list [lindex $p 0] [lindex $p 1] near] }
	if {[info exists ::env(PENTA_HOLDREP_LAUNCH)] && $::env(PENTA_HOLDREP_LAUNCH) == 0} {
		set ::WQ26C_REFUSAL "no free row site within $reach um of the pin, and PENTA_HOLDREP_LAUNCH=0 disables the launch end"
		return {}
	}
	set d [wq26c_driver_pt $np]
	if {[llength $d] != 2} {
		set ::WQ26C_REFUSAL "no free row site within $reach um of the pin, and the net has no output instTerm to take as the launch end"
		return {}
	}
	lassign $d dx dy
	# ALWAYS through the site finder, never the driver's raw point: that point is
	# a pin of a cell that is already there, and `ecoAddRepeater -loc` places
	# where it is told.  A repeater dropped on top of a placed cell is the c2
	# defect (96 SHORT, 9 OVERLAP) with a different address, and the legalisation
	# gate downstream FATALs on any instance movement rather than repairing it.
	# wq26c_site_free treats FILLER* as free because the caller deletes the
	# filler in a 40 um window around the chosen point immediately afterwards.
	# Y10: the launch search is bounded by PENTA_HOLDREP_LAUNCH_REACH (default
	# $reach) AROUND THE DRIVER, and the bound is asserted on the returned point
	# rather than inferred from the scan.
	set lreach [wq26c_launch_reach $reach]
	set p [wq26c_legal_pt $dx $dy $w $macros $rows $lreach]
	if {[llength $p] != 2} {
		set ::WQ26C_REFUSAL "no free row site within $reach um of the pin AND none within $lreach um of the driver at ($dx,$dy)"
		return {}
	}
	set ld [expr {hypot([lindex $p 0] - $dx, [lindex $p 1] - $dy)}]
	if {$ld > $lreach} {
		# Unreachable at the default (the scan cannot leave the square), and that
		# is exactly why it is asserted: it is the post-condition the policy is
		# entitled to, not a prediction about the scan.
		set ::WQ26C_REFUSAL "the launch site at ([lindex $p 0],[lindex $p 1]) is [format %.1f $ld] um from the driver at ($dx,$dy), beyond the launch reach $lreach um"
		return {}
	}
	return [list [lindex $p 0] [lindex $p 1] launch]
}
