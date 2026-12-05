################################################################################
# pg4via_lib.tcl -- [VIA2FIX 2026-12-05] multi-cut PG4 strap->grid link stacks for the CPU tile (hart_tile_pt), and
# the detector that fails the tile signoff on any single-cut via between a PG4 M2 strap and the M3 landing of its
# grid stack.  Tracked in the VestaRV repo as tools/pnr/pg4via_lib.tcl; the tile flow runs a byte copy
# (innovus/common/hart_tile_pt/tcl/pg4via_lib.tcl) and the chip block keeps one beside the signoff gate
# (gen/pg4via_lib.tcl); both are md5-gated by gen/check_flow_mirrors.sh.  Pure procs are covered offline by
# pg4via_test.tcl (tclsh, no licence).
#
# THE DEFECT (fp23d tile, tile_emir_gate, 2026-12-04).  The PG4 v22 strap-grid link repair laid ONE 0.2 x 0.08 um M3
# rect at every isolated VDD via3 point on a PG4 M2 strap and let `editPowerVia M2->M3` via each one.  The engine vias
# the overlap of the strap and that rect, so every link was a single 0.1 um VIA2 cut (via2Array_45: 617 of them).  The
# stack ABOVE the rect is multi-cut: at an M8-row crossing via3..via6 are 11-cut columns on a 0.3 x 2.6 M3..M7 landing
# and via7 has 3 cuts -- the one VIA2 cut carried the whole column: 0.177 mA against 0.2266 mA per cut at Tj 105 C
# (J/Jmax 0.78 vectorless, 0.94 GLS FIR peak, 2.1x at the HDR stress point).
#
# THE FIX (default; TILE_PT_PG4_MULTICUT=0 in the tile flow restores the old pad for A/B only).
#   A crossing = a via3 point of the net on a PG4 strap (M2 special wire, 0.3 um across, >= 1 um long); its LANDING =
#   the via3's bottom (M3) enclosure; O = landing AND strap.
#   TALL landing (O fits >= 2 VIA2 cuts; the M8-row stacks, 0.3 x 2.0..8.0 um): the pad IS O.  It coincides with M3
#     the via3 already draws, so it adds no new M3 area and cannot create a spacing error; editPowerVia then builds an
#     8..35-cut via2Array over it (probe: 11 cuts at (109.25, 53.5), was 1).
#   THIN landing (O = 0.3 x 0.10, the 2-cut via3 stacks under the M7 VDD stripes): the pad is 0.3 wide over the strap
#     and NMAX..2 cuts long along it (0.42 um for 2 cuts), centred on the landing or flush with either end; the first
#     candidate the PGCLEAR deck probe (pgc_probe, M3 spacing incl. wide tiers) passes is laid.  So that the routed
#     signals leave room for it, pg4via::reserve puts an M3 route blockage (pad + halo) on every thin crossing BEFORE
#     placement; deleteAllRouteBlks drops them after routing, before the link pass runs.
#   A crossing with no clear candidate is DECLINED (no via), never single-cut: a strap needs one live link, and the
#   pass refuses a strap that loses all of them (pg4via::lost_straps).
#   A crossing that already carries a SINGLE-cut VIA2 from an earlier engine pass is upgraded the same way (the single
#   via is deleted with editPowerVia -delete_vias over its own extent, then re-generated on the multi-cut pad).
#
# THE DETECTOR (pg4via::census).  Every crossing of the net: the VIA2s whose cut lies on the strap and whose M3
#   enclosure touches the landing (or an M3 special wire of the net touching it), and the landing via3 itself.
#   single = crossings with a 1-cut VIA2 link or a linked crossing whose via3 has 1 cut.  FAIL on single > 0.
#   Negative control: the fp23d tile (the 617 via2Array_45 pads + 16 single-cut addStripe VIA2s) -- see
#   tools/pnr/README.md.
################################################################################
namespace eval pg4via {
	variable CUT   0.10    ;# VIA2 cut (tech LEF via2Array GENERATE: RECT -0.05..0.05)
	variable PITCH 0.23    ;# via2Array SPACING 0.23 BY 0.23 (cut centre pitch)
	variable ENC   0.04    ;# via2Array ENCLOSURE 0.04 0.0 (M2 and M3)
	variable GRID  0.005
	variable STRAP 0.30    ;# PG4 strap width
	variable NMAX  4       ;# longest thin-landing pad tried (cuts)
	variable HALO  0.15    ;# route-blockage halo: M3_S_1 0.10 + half a minimum via pad (the PG4 M2 strap blockage rule)
	variable TOL   0.002
}

# ---------------------------------------------------------------------------------------------- pure geometry
# cuts that fit along a length L with end enclosure e (via2Array rule)
proc pg4via::fit {L e} {
	variable CUT ; variable PITCH
	set need [expr {$CUT + 2.0 * $e}]
	if {$L < $need - 1e-9} { return 0 }
	return [expr {int(floor(($L - $need) / $PITCH + 1e-6)) + 1}]
}
# cuts the engine can put in a w x h overlap (enclosure 0.04 along one axis, 0 along the other: the better of the two)
proc pg4via::ncuts {w h} {
	variable ENC
	set a [expr {[fit $w $ENC] * [fit $h 0.0]}]
	set b [expr {[fit $w 0.0] * [fit $h $ENC]}]
	return [expr {$a > $b ? $a : $b}]
}
proc pg4via::ncuts_box {r} {
	lassign $r x0 y0 x1 y1
	return [ncuts [expr {$x1 - $x0}] [expr {$y1 - $y0}]]
}
# overlap with positive area, or {}
proc pg4via::isect {a b} {
	lassign $a ax0 ay0 ax1 ay1 ; lassign $b bx0 by0 bx1 by1
	set x0 [expr {max($ax0, $bx0)}] ; set x1 [expr {min($ax1, $bx1)}]
	set y0 [expr {max($ay0, $by0)}] ; set y1 [expr {min($ay1, $by1)}]
	if {$x1 - $x0 <= 1e-9 || $y1 - $y0 <= 1e-9} { return {} }
	return [list $x0 $y0 $x1 $y1]
}
# touching (shared edge or overlap) counts
proc pg4via::touch {a b} {
	lassign $a ax0 ay0 ax1 ay1 ; lassign $b bx0 by0 bx1 by1
	return [expr {$ax0 <= $bx1 + 1e-9 && $bx0 <= $ax1 + 1e-9 && $ay0 <= $by1 + 1e-9 && $by0 <= $ay1 + 1e-9}]
}
proc pg4via::inside {a b} {   ;# a inside b
	lassign $a ax0 ay0 ax1 ay1 ; lassign $b bx0 by0 bx1 by1
	return [expr {$ax0 >= $bx0 - 1e-9 && $ay0 >= $by0 - 1e-9 && $ax1 <= $bx1 + 1e-9 && $ay1 <= $by1 + 1e-9}]
}
proc pg4via::grow {r d} {
	lassign $r x0 y0 x1 y1
	return [list [expr {$x0 - $d}] [expr {$y0 - $d}] [expr {$x1 + $d}] [expr {$y1 + $d}]]
}
proc pg4via::snapdn {v} { variable GRID ; return [expr {floor($v / $GRID + 1e-6) * $GRID}] }
proc pg4via::snapup {v} { variable GRID ; return [expr {ceil($v / $GRID - 1e-6) * $GRID}] }
proc pg4via::fmt {r} { return [join [lmap v $r {format %.3f $v}] " "] }
# pad length along the strap for n cuts (+0.01 so the engine's own arithmetic cannot round it down to n-1)
proc pg4via::pad_len {n} {
	variable CUT ; variable ENC ; variable PITCH
	return [snapup [expr {$CUT + 2.0 * $ENC + $PITCH * ($n - 1) + 0.01}]]
}
# is the strap vertical (long in y)?
proc pg4via::vertical {strap} {
	lassign $strap x0 y0 x1 y1
	return [expr {($y1 - $y0) >= ($x1 - $x0)}]
}
# Candidate M3 pads for one crossing, best first: {rect ncuts kind}.  kind = overlap | centre | low | high.
#   TALL (the overlap itself fits >= 2 cuts) -> the overlap only.
#   THIN -> NMAX..2 cuts: across = the strap's width, along = pad_len(n), centred on the landing, then flush with its
#   low / high end; every candidate contains the landing's along-strap extent and stays on the strap.
proc pg4via::candidates {strap landing {nmax ""}} {
	variable NMAX
	if {$nmax eq ""} { set nmax $NMAX }
	set O [isect $strap $landing]
	if {$O eq ""} { return {} }
	set n0 [ncuts_box $O]
	if {$n0 >= 2} { return [list [list $O $n0 overlap]] }
	lassign $strap sx0 sy0 sx1 sy1
	lassign $O ox0 oy0 ox1 oy1
	set v [vertical $strap]
	set out {}
	set seen {}
	for {set n $nmax} {$n >= 2} {incr n -1} {
		set L [pad_len $n]
		if {$v} { set a0 $oy0 ; set a1 $oy1 ; set lo $sy0 ; set hi $sy1 } else { set a0 $ox0 ; set a1 $ox1 ; set lo $sx0 ; set hi $sx1 }
		if {$L < $a1 - $a0} { continue }
		set c [expr {($a0 + $a1) / 2.0}]
		foreach {kind p0} [list centre [snapdn [expr {$c - $L / 2.0}]] low [snapdn $a0] high [snapdn [expr {$a1 - $L}]]] {
			set p1 [expr {$p0 + $L}]
			if {$p0 < $lo - 1e-9 || $p1 > $hi + 1e-9} { continue }
			if {$p0 > $a0 + 1e-9 || $p1 < $a1 - 1e-9} { continue }
			if {$v} { set r [list $sx0 $p0 $sx1 $p1] } else { set r [list $p0 $sy0 $p1 $sy1] }
			set k [fmt $r]
			if {[lsearch -exact $seen $k] >= 0} { continue }
			lappend seen $k
			if {[ncuts_box $r] < $n} { continue }
			lappend out [list $r [ncuts_box $r] $kind]
		}
	}
	return $out
}
# The old (PG4 v22) pad: 0.2 x 0.08 at the via3 point -- A/B only (TILE_PT_PG4_MULTICUT=0).
proc pg4via::legacy_pad {x y} {
	return [list [expr {$x - 0.10}] [expr {$y - 0.04}] [expr {$x + 0.10}] [expr {$y + 0.04}]]
}
# Detector core (pure): sites = list of dicts {x y via3n links} with links = list of {master ncut ?id?} (id: the via
# object, so a via shared by two crossings is tallied once per master).
# Returns a dict: sites linked unlinked multi single via3single bad (list of {x y why}) bymaster (dict master -> n).
proc pg4via::classify {sites} {
	array set seen {}
	set r [dict create sites 0 linked 0 unlinked 0 multi 0 single 0 via3single 0 bad {} bymaster {}]
	foreach s $sites {
		dict incr r sites
		set links [dict get $s links]
		if {[llength $links] == 0} { dict incr r unlinked ; continue }
		dict incr r linked
		set worst 1000000
		foreach l $links {
			lassign $l m n id
			if {$n < $worst} { set worst $n }
			if {$n < 2} {
				if {$id ne ""} {
					if {[info exists seen($id)]} { continue }
					set seen($id) 1
				}
				set bm [dict get $r bymaster]
				dict incr bm $m
				dict set r bymaster $bm
			}
		}
		set why {}
		if {$worst < 2} { lappend why "VIA2 $worst cut" }
		if {[dict get $s via3n] < 2} { lappend why "via3 [dict get $s via3n] cut" ; dict incr r via3single }
		if {[llength $why]} {
			dict incr r single
			dict lappend r bad [list [dict get $s x] [dict get $s y] [join $why ", "]]
		} else {
			dict incr r multi
		}
	}
	return $r
}

# ---------------------------------------------------------------------------------------------- database
proc pg4via::rects {v {depth 0}} {
	if {$depth > 4} { return {} }
	if {[llength $v] == 4 && [string is double -strict [lindex $v 0]] && [string is double -strict [lindex $v 3]]} { return [list $v] }
	set out {}
	foreach e $v {
		if {$e eq $v} { continue }
		foreach r [rects $e [expr {$depth + 1}]] { lappend out $r }
	}
	return $out
}
proc pg4via::ncut_obj {o} { return [llength [rects [dbGet -e $o.cutRects]]] }
proc pg4via::is_strap {b} {
	variable STRAP ; variable TOL
	lassign $b x0 y0 x1 y1
	set w [expr {min($x1 - $x0, $y1 - $y0)}] ; set l [expr {max($x1 - $x0, $y1 - $y0)}]
	return [expr {abs($w - $STRAP) < $TOL && $l >= 1.0}]
}
# the PG4 strap (M2 special wire of $net, 0.3 across, >= 1 um long) under (x, y), or {}
proc pg4via::strap_at {net x y} {
	foreach w [dbQuery -area [list [expr {$x - 0.01}] [expr {$y - 0.01}] [expr {$x + 0.01}] [expr {$y + 0.01}]] -objType sWire] {
		if {[dbGet -e $w.layer.name] ne "M2" || [dbGet -e $w.net.name] ne $net} { continue }
		set b [lindex [dbGet $w.box] 0]
		if {[is_strap $b]} { return $b }
	}
	return {}
}
# every M2 special wire of $net under (x, y) (the old pass's "on strap" test: straps AND ladder links)
proc pg4via::m2_at {net x y} {
	set out {}
	foreach w [dbQuery -area [list [expr {$x - 0.05}] [expr {$y - 0.05}] [expr {$x + 0.05}] [expr {$y + 0.05}]] -objType sWire] {
		if {[dbGet -e $w.layer.name] eq "M2" && [dbGet -e $w.net.name] eq $net} { lappend out [lindex [dbGet $w.box] 0] }
	}
	return $out
}
# crossings of $net: dicts {x y strap landing via3n key}
proc pg4via::crossings {net} {
	set np [dbGet -p top.nets.name $net -e]
	if {$np eq "" || $np eq "0x0"} { return {} }
	set out {}
	array set seen {}
	foreach o [dbGet -e $np.sVias] {
		if {[dbGet -e $o.via.cutLayer.name] ne "VIA3"} { continue }
		set x [dbGet $o.pt_x] ; set y [dbGet $o.pt_y]
		set k [format %.3f_%.3f $x $y]
		if {[info exists seen($k)]} { continue }
		set seen($k) 1
		set land [lindex [rects [dbGet -e $o.botRects]] 0]
		if {$land eq ""} { continue }
		set s [strap_at $net $x $y]
		if {$s eq "" || [isect $s $land] eq ""} { continue }
		lappend out [dict create x $x y $y strap $s landing $land via3n [ncut_obj $o] key $k]
	}
	return $out
}
# the VIA2 links of one crossing: {obj master ncut extent}
proc pg4via::links {net c} {
	set s [dict get $c strap] ; set land [dict get $c landing]
	lassign $land lx0 ly0 lx1 ly1
	set q [list [expr {$lx0 - 1.0}] [expr {$ly0 - 1.0}] [expr {$lx1 + 1.0}] [expr {$ly1 + 1.0}]]
	# M3 of the crossing: the landing + every M3 special wire of the net touching it
	set m3 [list $land]
	foreach w [dbQuery -area $q -objType sWire] {
		if {[dbGet -e $w.layer.name] ne "M3" || [dbGet -e $w.net.name] ne $net} { continue }
		set b [lindex [dbGet $w.box] 0]
		if {[touch $b $land]} { lappend m3 $b }
	}
	set out {}
	foreach o [dbQuery -area $q -objType sVia] {
		if {[dbGet -e $o.net.name] ne $net} { continue }
		if {[dbGet -e $o.via.cutLayer.name] ne "VIA2"} { continue }
		set cuts [rects [dbGet -e $o.cutRects]]
		set on 1
		foreach cr $cuts { if {![inside $cr $s]} { set on 0 ; break } }
		if {!$on || [llength $cuts] == 0} { continue }
		set hit 0
		foreach t [rects [dbGet -e $o.topRects]] {
			foreach b $m3 { if {[touch $t $b]} { set hit 1 ; break } }
			if {$hit} { break }
		}
		if {!$hit} { continue }
		set ext [lindex [rects [dbGet -e $o.botRects]] 0]
		lappend out [list $o [dbGet -e $o.via.name] [llength $cuts] $ext]
	}
	return $out
}
# THE DETECTOR.  Returns the classify dict (+ crossings list under key "xings" when $keep).
# A VIA2 that two crossings both reach (a thin pad abutting a tall landing on the same strap: one array serves both)
# links BOTH; the per-master single-cut tally counts each via object once (3rd element of a link = its identity).
proc pg4via::census {nets {keep 0}} {
	set sites {}
	set xs {}
	foreach net $nets {
		foreach c [crossings $net] {
			set l {}
			foreach e [links $net $c] { lappend l [list [lindex $e 1] [lindex $e 2] [lindex $e 0]] }
			lappend sites [dict create x [dict get $c x] y [dict get $c y] via3n [dict get $c via3n] links $l]
			if {$keep} { lappend xs [dict merge $c [dict create net $net]] }
		}
	}
	set r [classify $sites]
	if {$keep} { dict set r xings $xs }
	return $r
}
proc pg4via::summary {r} {
	set bm {}
	dict for {m n} [dict get $r bymaster] { lappend bm "$m=$n" }
	return [format "crossings %d linked %d multi-cut %d SINGLE-CUT %d (via3 single %d) unlinked %d%s" \
		[dict get $r sites] [dict get $r linked] [dict get $r multi] [dict get $r single] [dict get $r via3single] \
		[dict get $r unlinked] [expr {[llength $bm] ? " ; single-cut VIA2 masters: [join $bm { }]" : ""}]]
}

# ---------------------------------------------------------------------------------------------- flow passes
# Remove y-intervals (list of {y0 y1}) from rect r; the pieces left, each >= minh tall (pure, along-y split: every
# reservation is on a vertical strap; a horizontal one is split along x the same way by the caller's swap).
proc pg4via::split_y {r excl {minh 0.05}} {
	lassign $r x0 y0 x1 y1
	set iv [lsort -real -index 0 $excl]
	set out {}
	set cur $y0
	foreach e $iv {
		lassign $e e0 e1
		if {$e1 <= $cur || $e0 >= $y1} { continue }
		if {$e0 - $cur >= $minh - 1e-9} { lappend out [list $x0 $cur $x1 $e0] }
		if {$e1 > $cur} { set cur $e1 }
	}
	if {$y1 - $cur >= $minh - 1e-9} { lappend out [list $x0 $cur $x1 $y1] }
	return $out
}
# PRE-ROUTE: M3 route blockages that keep the routed signals off the EXTENSION of every THIN crossing's multi-cut pad,
# so the post-route pass finds the pad clear.  The blockage is the longest clear candidate pad grown by HALO, MINUS
# every special M3 shape already there (via enclosures and special wires of ANY net, each grown by GAP in y): a blockage
# over existing PG metal made a later engine pass re-make those stacks around it (trial v2fxtrial, 2026-12-05: 211
# thin via3s never came back, a tall via3 landing came back trimmed).  The excluded GAP is too narrow for any M3 wire
# or via pad, so it stays free without a blockage.  deleteAllRouteBlks removes them after routing.
# Returns {thin reserved blocked pieces}.
proc pg4via::need_pgc {} {
	# the clearance probe is NOT optional: an earlier draft tested `info procs pgc_probe` from inside this namespace,
	# which never sees the global proc, and laid 134 pads straight across routed signals (trial v2fxB, 2026-12-05)
	if {[info procs ::pgc_probe] eq "" || [info procs ::pgc_say] eq "" || [info procs ::pgc_note] eq ""} {
		error "pg4via: the PGCLEAR library (tcl/pg_clearance.tcl: pgc_probe/pgc_say/pgc_note) is not loaded"
	}
}
proc pg4via::reserve {net {gap 0.10}} {
	variable HALO
	need_pgc
	set nthin 0 ; set nres 0 ; set nblk 0 ; set npc 0 ; set i 0
	foreach c [crossings $net] {
		if {![vertical [dict get $c strap]]} { continue }
		set cs [candidates [dict get $c strap] [dict get $c landing]]
		if {[llength $cs] == 0 || [lindex $cs 0 2] eq "overlap"} { continue }
		incr nthin
		set pick ""
		foreach cand $cs {   ;# the LONGEST clear pad (4 cuts where space allows; owner target 2026-12-05: >= 2 everywhere,
		                     ;# 4 where it fits -- 4 cuts hold Tj 125 C at the GLS FIR-peak link current)
			lassign $cand r n kind
			set v [lindex [::pgc_probe $r M3 $net] 0]
			if {$v ne "CLEAR" && $v ne "MERGED"} { continue }
			set pick $r ; break
		}
		if {$pick eq ""} { incr nblk ; continue }
		set g [grow $pick $HALO]
		set excl {}
		foreach o [dbQuery -area $g -objType sVia] {
			foreach side {botRects topRects} lay [list [dbGet -e $o.via.botLayer.name] [dbGet -e $o.via.topLayer.name]] {
				if {$lay ne "M3"} { continue }
				foreach b [rects [dbGet -e $o.$side]] {
					if {[isect $b $g] eq "" && ![touch $b $g]} { continue }
					lappend excl [list [expr {[lindex $b 1] - $gap}] [expr {[lindex $b 3] + $gap}]]
				}
			}
		}
		foreach w [dbQuery -area $g -objType sWire] {
			if {[dbGet -e $w.layer.name] ne "M3"} { continue }
			set b [lindex [dbGet $w.box] 0]
			lappend excl [list [expr {[lindex $b 1] - $gap}] [expr {[lindex $b 3] + $gap}]]
		}
		set pcs [split_y $g $excl]
		if {[llength $pcs] == 0} { incr nblk ; continue }
		foreach pc $pcs { createRouteBlk -name pg4mc_[incr i] -layer 3 -box $pc ; incr npc }
		incr nres
	}
	return [list $nthin $nres $nblk $npc]
}
# POST-ROUTE: the strap->grid link pads of $net.  mode multicut (default) | legacy.
# Isolated crossings (a via3 point of the net with no via1/via2 at the same point, on an M2 wire of the net) get a pad;
# in multicut mode a crossing whose existing VIA2 link is single-cut is upgraded (single via deleted first).
# The caller runs editPowerVia (pgc_epv) afterwards and then the census gate.
# Returns a dict: laid blocked skipped upgraded thin tall declined (list of {x y}) pads (list of {x y rect n kind})
proc pg4via::link {net mode} {
	need_pgc
	set r [dict create laid 0 blocked 0 skipped 0 upgraded 0 thin 0 tall 0 declined {} pads {}]
	set np [dbGet -p top.nets.name $net -e]
	array set v12 {} ; array set v3 {}
	foreach o [dbGet -e $np.sVias] {
		set cl [dbGet -e $o.via.cutLayer.name]
		set k [format %.2f_%.2f [dbGet $o.pt_x] [dbGet $o.pt_y]]
		if {$cl eq "VIA1" || $cl eq "VIA2"} { set v12($k) 1 }
		if {$cl eq "VIA3"} { set v3($k) $o }
	}
	# multicut: single-cut existing links -> delete, then treat the crossing as isolated
	set upg {}
	if {$mode eq "multicut"} {
		foreach c [crossings $net] {
			set l [links $net $c]
			if {[llength $l] == 0} { continue }
			set single 0 ; set multi 0
			foreach e $l { if {[lindex $e 2] < 2} { incr single } else { incr multi } }
			if {$single == 0} { continue }
			foreach e $l {
				if {[lindex $e 2] >= 2} { continue }
				editPowerVia -delete_vias 1 -nets $net -bottom_layer M2 -top_layer M3 -area [grow [lindex $e 3] 0.02]
			}
			if {$multi == 0} { lappend upg [dict get $c key] }
			dict incr r upgraded
		}
	}
	foreach k [array names v3] {
		set o $v3($k)
		set x [dbGet $o.pt_x] ; set y [dbGet $o.pt_y]
		set isup [expr {[lsearch -exact $upg [format %.3f_%.3f $x $y]] >= 0}]
		if {[info exists v12($k)] && !$isup} { continue }
		set m2 [m2_at $net $x $y]
		if {[llength $m2] == 0} { dict incr r skipped ; continue }
		if {$mode eq "legacy"} {
			set cs [list [list [legacy_pad $x $y] 1 legacy]]
		} else {
			set land [lindex [rects [dbGet -e $o.botRects]] 0]
			set s [strap_at $net $x $y]
			if {$s eq ""} {
				# on an M2 ladder link / non-strap M2: the widest M2 wire under the point plays the strap
				set best "" ; set ba -1
				foreach b $m2 { lassign $b a0 b0 a1 b1 ; set ar [expr {($a1-$a0)*($b1-$b0)}] ; if {$ar > $ba} { set ba $ar ; set best $b } }
				set s $best
			}
			set cs [candidates $s $land]
			if {[llength $cs] && [lindex $cs 0 2] eq "overlap"} { dict incr r tall } else { dict incr r thin }
		}
		set done 0
		foreach cand $cs {
			lassign $cand rr n kind
			set p [::pgc_probe $rr M3 $net]
			set pv [lindex $p 0]
			if {$pv ne "CLEAR" && $pv ne "MERGED"} {
				if {[dict get $r blocked] < 20} { ::pgc_note [::pgc_say "PG4/F1 pad ($kind, $n cut)" $rr M3 $net $p] }
				continue
			}
			add_shape -net $net -layer M3 -rect $rr -shape STRIPE -status ROUTED
			dict incr r laid
			dict lappend r pads [list $x $y $rr $n $kind]
			set done 1
			break
		}
		if {!$done} {
			dict incr r blocked
			dict lappend r declined [list $x $y]
		}
	}
	return $r
}
# straps of $net holding a DECLINED crossing ({x y} list from pg4via::link) that end with no multi-cut link at any of
# their crossings (run after editPowerVia): the declines cost that strap its grid connection.  Returns {strap ...}
proc pg4via::lost_straps {net declined} {
	array set dec {}
	foreach d $declined {
		lassign $d x y
		set s [strap_at $net $x $y]
		if {$s ne ""} { set dec([fmt $s]) 1 }
	}
	if {[array size dec] == 0} { return {} }
	array set has {}
	foreach c [crossings $net] {
		set k [fmt [dict get $c strap]]
		if {![info exists dec($k)]} { continue }
		foreach e [links $net $c] { if {[lindex $e 2] >= 2} { set has($k) 1 } }
	}
	set out {}
	foreach k [array names dec] { if {![info exists has($k)]} { lappend out $k } }
	return $out
}
# how many of the pads pg4via::link laid ({x y rect n kind} list) ended on a crossing with a >= 2-cut VIA2 link (after
# editPowerVia).  The population gate of the link pass counts THIS, not new VIA2 objects: a thin pad that touches a tall
# pad on the same strap is via'd by ONE array across both (trial v2fxA: 636 pads -> 556 VIA2 objects, every crossing
# linked).
proc pg4via::pads_linked {net pads} {
	array set want {}
	foreach p $pads { set want([format %.3f_%.3f [lindex $p 0] [lindex $p 1]]) 1 }
	set n 0
	foreach c [crossings $net] {
		if {![info exists want([dict get $c key])]} { continue }
		foreach e [links $net $c] { if {[lindex $e 2] >= 2} { incr n ; break } }
	}
	return $n
}
