################################################################################
# via1r4_lib.tcl -- PENTA_C_VIA1R4 = 0 (default, not run) | report | fix: the VIAk.R.4 single-cut-near-plate guard,
# k = PENTA_C_VIAR4_LAYERS (default "1 2 3").
#   [A24 2026-11-28] VIA1 only, fix = via edits (editChangeVia / editAddVia re-lay: fp22b EDIT 1).
#   [APSN2 2026-11-29, owner decision] generalised to VIA1..VIA3; fix = REROUTE the offending net (router geometry
#   only, no via edits).
#   [FP23C 2026-12-03] the plate set now includes VIA ENCLOSURES and pairwise-MERGED metal; detection is split into
#   a database collector (via1r4::collect) and a pure-Tcl core (via1r4::detect_core) that the offline suite
#   (via1r4_test.tcl) drives with the fp23b site's geometry.  Tracked in the VestaRV repo as tools/pnr/via1r4_lib.tcl;
#   the chip flow runs a byte copy (tcl/via1r4_lib.tcl, md5-gated by gen/check_flow_mirrors.sh).
#
# THE RULE (deck VIAk.R.4:Mx): at least two VIAk cuts for a connection <= D = 0.8 um from a same-net metal "plate"
# (Mk or Mk+1) with width > 0.3 AND length > 0.3; one cut is legal beyond D.  verify_drc has no such rule.  The deck
# measures MERGED metal: a plate is any same-net region of Mk / Mk+1 that holds a 0.3 x 0.3 square, whatever drew it.
#   fp22 : VIA1.R.4:M2, mcu0/uart1/CTS_5 -- default-width pin taper beside its own 0.4 um NDR clock trunk (wire plate).
#   fp23a: VIA3.R.4:M3, mcu0/FE_OFN394_sh_wdata_22 -- a VIA3_X 0.35 um below SRAM pin mcu0/shbank0/D[22] (pin plate).
#   fp23b: VIA1.R.4:M2, mcu0/afe1/rc_gclk_7484 -- the pin-taper VIA1_V at (1386.82,1414.15) on regs_reg[7][4]/CK, its
#          cut 0.800 um above the M2 ENCLOSURE (0.40 x 0.40) of the net's own NDR via array
#          CTS_2W1S_via2Array_2x1_VV_C at (1386.7,1413.1).  No wire of the net is wider than 0.1 there, so the
#          APSN2 detector -- plates = wires with width > 0.3 and block pins only -- reported 0 sites (the miss).
#
# DETECT.  Same-net plates on Mk or Mk+1, kinds:
#   w  a regular wire (or patch wire) whose box is > 0.3 in both directions;
#   v  a via ENCLOSURE rectangle (botRects on the bottom layer, topRects on the top layer of any via of the net,
#      single- or multi-cut, any cut layer) > 0.3 in both directions -- the fp23b class;
#   m  the rectangle two same-layer same-net rectangles hold TOGETHER (overlapping or abutting side by side) when it
#      is > 0.3 in both directions and neither rectangle is one on its own -- evaluated only in the D window of each
#      candidate cut (the merged-metal reading of the deck, one level deep);
#   p  PENTA_C_VIAR4_PINPLATE = wide (default) | any | 0: the pin shapes of its terminals on BLOCK cells (macros,
#      hard tiles) -- `wide` takes pin shapes over 0.3 x 0.3 on either layer (the abstract under-reports the macro
#      metal, so a wide pin on the adjacent layer stands in for it), `any` takes every block pin shape.
#   A candidate = a single-cut VIAk of the net whose cut is outside every plate of the net and within D + GRID
#   (0.805, EUCLIDEAN corner-to-corner -- Chebyshev until fp23c) of one, with no other VIAk cut of the net within 1.0 um; for a w/v/m plate the cut must also
#   sit on the net's plate-layer metal (wires, patches, via enclosures) that reaches the plate inside its D halo (the
#   deck's Branch1HasVia flood).
# FIX (mode fix), per site: a TEMPORARY route blockage over the plate's D halo, the net's regular wires/vias in the
#   rip region deleted, ecoRoute of that net alone, blockage deleted.  The router must then reach the pin/plate on
#   another layer or with multi-cut vias, or put the cut beyond D.  Escalation: blockage {VIAk}, {VIAk Mk},
#   {VIAk Mk Mk+1}, each with the rip region = halo, then halo + 5 um.
#   Kept if: the net's regular connectivity is clean, the +-5 um verify_drc window (blockage removed) does not
#   grow, and the re-detect finds NO site of the net within the halo against ANY plate (a reroute that trades the old
#   plate for a new via-array plate is not a fix).  If neither is clean the site is left for chipdrc -- but the net
#   MUST be connected (a reroute that leaves an open is an ERROR: FATAL in the flow).
################################################################################
namespace eval via1r4 {}
proc via1r4::log {s} { if {[llength [info procs ::logPuts]]} { ::logPuts $s } else { puts $s } }
proc via1r4::box {b {n 4}} { for {set i 0} {$i < 4 && [llength $b] == 1 && [llength [lindex $b 0]] == $n} {incr i} { set b [lindex $b 0] } ; return $b }
proc via1r4::cheb {a b} {
	lassign $a a0 a1 a2 a3 ; lassign $b b0 b1 b2 b3
	set dx [expr {max(0.0, max($b0 - $a2, $a0 - $b2))}]
	set dy [expr {max(0.0, max($b1 - $a3, $a1 - $b3))}]
	return [expr {max($dx, $dy)}]
}
# the deck's reach is EUCLIDEAN (corner to corner): fp23b's mcu0/irtr0/CTS_3 VIA1_X at (1003.5,927.9) sits 0.350 x
# 0.745 um off a 0.4 x 0.4 via-array enclosure -- Chebyshev 0.745, Euclidean 0.823 -- and chipdrc does not flag it.
proc via1r4::eucl {a b} {
	lassign $a a0 a1 a2 a3 ; lassign $b b0 b1 b2 b3
	set dx [expr {max(0.0, max($b0 - $a2, $a0 - $b2))}]
	set dy [expr {max(0.0, max($b1 - $a3, $a1 - $b3))}]
	return [expr {hypot($dx, $dy)}]
}
# GEODESIC reach (the deck's grow-inside-metal reading): the Chebyshev distance from the plate to the cut measured
# THROUGH the net's own same-layer metal, on the 0.005 um manufacturing grid (8-neighbour flood).  -> gap in um, or
# 1e9 when the cut is not reached within D.  Measured, fp22/fp23a/fp23b chipdrc vs this database:
#   flagged   fp23b afe1/rc_gclk_7484  straight 0.800, geodesic 0.800 (the taper runs straight up from the plate)
#   clean     fp22 timer1/CTS_1        straight 0.800, geodesic 0.900 (down the plate's stub, then 0.1 east to the cut)
#   clean     fp23a i3c0/rc_gclk_21780 straight 0.800, geodesic > 0.8 (a U-turn west and back east to the cut)
#   clean     fp23b irtr0/CTS_3        straight 0.745 (Chebyshev) / 0.823 (Euclid), geodesic > 0.9
proc via1r4::geodesic {plate metal cut D {g 0.005}} {
	# only metal within Chebyshev D of the CUT can lie on a path of length <= D: work in that window.  The plate is
	# the SOURCE, not rasterised: cells of the other metal that lie inside or touch it start at 0; any other plate-size
	# rectangle in the window is dropped (a path through another plate is measured from that plate on its own turn).
	set R [expr {int(ceil(($D + $g) / $g)) + 2}]
	lassign $cut c0 c1 c2 c3
	set X0 [expr {int(round($c0/$g)) - $R}] ; set Y0 [expr {int(round($c1/$g)) - $R}]
	set X1 [expr {int(round($c2/$g)) + $R}] ; set Y1 [expr {int(round($c3/$g)) + $R}]
	lassign $plate p0 p1 p2 p3
	set pi0 [expr {int(round($p0/$g))}] ; set pi1 [expr {int(round($p2/$g))}] ; set pj0 [expr {int(round($p1/$g))}] ; set pj1 [expr {int(round($p3/$g))}]
	set ci0 [expr {int(round($c0/$g))}] ; set ci1 [expr {int(round($c2/$g))}] ; set cj0 [expr {int(round($c1/$g))}] ; set cj1 [expr {int(round($c3/$g))}]
	# a cut overlapping the plate (cell-wise) is on it
	if {$ci0 < $pi1 && $ci1 > $pi0 && $cj0 < $pj1 && $cj1 > $pj0} { return 0.0 }
	array set cov {}
	array set dist {}
	set front {}
	foreach r $metal {
		lassign $r a b c d
		if {min($c - $a, $d - $b) > 0.3 + 1e-6} { continue }
		set i0 [expr {max($X0, int(round($a/$g)))}] ; set i1 [expr {min($X1, int(round($c/$g)))}]
		set j0 [expr {max($Y0, int(round($b/$g)))}] ; set j1 [expr {min($Y1, int(round($d/$g)))}]
		for {set i $i0} {$i < $i1} {incr i} {
			for {set j $j0} {$j < $j1} {incr j} {
				if {[info exists cov($i,$j)]} { continue }
				set cov($i,$j) 1
				# step 1 = a cell inside the plate or adjacent to it (8-neighbour)
				if {$i >= $pi0 - 1 && $i <= $pi1 && $j >= $pj0 - 1 && $j <= $pj1} { set dist($i,$j) 1 ; lappend front $i $j }
			}
		}
	}
	set lim [expr {int(round($D/$g)) + 1}]
	for {set s 1} {$s <= $lim && [llength $front]} {incr s} {
		foreach {i j} $front { if {$i >= $ci0 && $i < $ci1 && $j >= $cj0 && $j < $cj1} { return [expr {($s - 1) * $g}] } }
		set nf {}
		foreach {i j} $front {
			foreach {di dj} {1 0 -1 0 0 1 0 -1 1 1 1 -1 -1 1 -1 -1} {
				set a [expr {$i+$di}] ; set b [expr {$j+$dj}]
				if {[info exists dist($a,$b)] || ![info exists cov($a,$b)]} { continue }
				set dist($a,$b) [expr {$s+1}] ; lappend nf $a $b
			}
		}
		set front $nf
	}
	return 1e9
}
proc via1r4::clip {r h} {
	lassign $r a b c d ; lassign $h e f g k
	set x0 [expr {max($a,$e)}] ; set y0 [expr {max($b,$f)}] ; set x1 [expr {min($c,$g)}] ; set y1 [expr {min($d,$k)}]
	if {$x1 < $x0 || $y1 < $y0} { return {} }
	return [list $x0 $y0 $x1 $y1]
}
proc via1r4::grow {b g} { lassign $b a c e f ; return [list [expr {$a-$g}] [expr {$c-$g}] [expr {$e+$g}] [expr {$f+$g}]] }
proc via1r4::wide {b W} { lassign $b a c e f ; return [expr {min($e - $a, $f - $c) > $W + 1e-6}] }
# the rectangle(s) two rectangles hold together when they overlap or abut: {xunion x yisect} and {xisect x yunion}
proc via1r4::merge2 {a b} {
	lassign $a a0 a1 a2 a3 ; lassign $b b0 b1 b2 b3
	set out {}
	set yi0 [expr {max($a1,$b1)}] ; set yi1 [expr {min($a3,$b3)}]
	set xi0 [expr {max($a0,$b0)}] ; set xi1 [expr {min($a2,$b2)}]
	if {$yi1 > $yi0 + 1e-6 && $xi1 >= $xi0 - 1e-6} { lappend out [list [expr {min($a0,$b0)}] $yi0 [expr {max($a2,$b2)}] $yi1] }
	if {$xi1 > $xi0 + 1e-6 && $yi1 >= $yi0 - 1e-6} { lappend out [list $xi0 [expr {min($a1,$b1)}] $xi1 [expr {max($a3,$b3)}]] }
	return $out
}

# ---- the pure core ------------------------------------------------------------------------------------------------
# recs : dict net -> dict {rects {{L box kind} ...} vias {{id k {cutbox ...}} ...}}
#        kind w = wire / patch wire, v = via enclosure, p = block pin plate (already filtered by the pin mode)
# opt  : dict, keys vplates (1: v and m kinds are plates -- 0 = the APSN2 plate set, for the negative control)
#        and geodesic (1: reach through the net's metal -- 0 = straight Euclidean + the Branch1HasVia flood)
# -> list of {net viaId plateBox cutBox dist k plateKind:layer}
proc via1r4::detect_core {recs ks {W 0.3} {D 0.805} {near 1.0} {opt {}}} {
	set vpl [expr {[dict exists $opt vplates] ? [dict get $opt vplates] : 1}]
	set geo [expr {[dict exists $opt geodesic] ? [dict get $opt geodesic] : 1}]
	set out {}
	foreach net [lsort [dict keys $recs]] {
		set r [dict get $recs $net]
		set rects [expr {[dict exists $r rects] ? [dict get $r rects] : {}}]
		set vias  [expr {[dict exists $r vias]  ? [dict get $r vias]  : {}}]
		foreach k $ks {
			set L0 M$k ; set L1 M[expr {$k+1}]
			set vk {} ; foreach e $vias { if {[lindex $e 1] == $k} { lappend vk $e } }
			if {![llength $vk]} { continue }
			# metal of the two layers (all kinds but p) and the single-rectangle plates
			set metal [dict create $L0 {} $L1 {}] ; set pl {}
			foreach q $rects {
				lassign $q L b kind
				if {$L ne $L0 && $L ne $L1} { continue }
				if {$kind ne "p"} { dict lappend metal $L $b }
				if {![via1r4::wide $b $W]} { continue }
				if {$kind eq "p" || $kind eq "w" || ($kind eq "v" && $vpl)} { lappend pl [list $L $b $kind] }
			}
			foreach e $vk {
				lassign $e vid kk cs
				if {[llength $cs] != 1} { continue }
				set c [lindex $cs 0]
				set win [via1r4::grow $c [expr {$D + 1e-6}]]
				# the plates within reach of this cut: single rectangles, then (new rule) the merged pairs in the window
				set cand {}
				foreach p $pl { if {[via1r4::cheb $c [lindex $p 1]] <= $D + 1e-6} { lappend cand $p } }
				if {$vpl} {
					foreach L [list $L0 $L1] {
						set loc {} ; foreach b [dict get $metal $L] { if {[via1r4::cheb $b $win] <= 0.0} { lappend loc $b } }
						set n [llength $loc]
						for {set i 0} {$i < $n} {incr i} { for {set j [expr {$i+1}]} {$j < $n} {incr j} {
							set a [lindex $loc $i] ; set b [lindex $loc $j]
							if {[via1r4::wide $a $W] || [via1r4::wide $b $W]} { continue }
							foreach m [via1r4::merge2 $a $b] { if {[via1r4::wide $m $W] && [via1r4::cheb $c $m] <= $D + 1e-6} { lappend cand [list $L $m m] } }
						} }
					}
				}
				if {![llength $cand]} { continue }
				set on 0 ; set best 1e9 ; set bp {}
				foreach p $cand {
					lassign $p L pb kind
					if {[via1r4::cheb $c $pb] <= 0.0} { set on 1 ; break }
					if {$kind eq "p"} {
						# a block pin stands in for macro metal the abstract does not show: straight Chebyshev reach
						set d [via1r4::cheb $c $pb]
					} elseif {$geo} {
						set d [via1r4::geodesic $pb [dict get $metal $L] $c $D]
					} else {
						set d [via1r4::eucl $c $pb]
						# Branch1HasVia (the APSN2 reading): the cut must sit on plate-layer metal joined to the plate in its halo
						set h [via1r4::grow $pb $D]
						set cl {} ; foreach q [dict get $metal $L] { set z [via1r4::clip $q $h] ; if {[llength $z]} { lappend cl $z } }
						set front [list $pb] ; set seen [dict create] ; set br 0
						while {!$br && [llength $front]} {
							set f [lindex $front 0] ; set front [lrange $front 1 end]
							for {set i 0} {$i < [llength $cl]} {incr i} {
								if {[dict exists $seen $i]} { continue }
								set q [lindex $cl $i]
								if {[via1r4::cheb $f $q] <= 0.0005} { dict set seen $i 1 ; lappend front $q ; if {[via1r4::cheb $c $q] <= 0.0005} { set br 1 ; break } }
							}
						}
						if {!$br} { continue }
					}
					if {$d > $D + 1e-6 || $d >= $best} { continue }
					set best $d ; set bp $p
				}
				if {$on || ![llength $bp]} { continue }
				set other 0
				foreach e2 $vk { if {[lindex $e2 0] eq $vid} { continue } ; foreach c2 [lindex $e2 2] { if {[via1r4::cheb $c $c2] <= $near} { set other 1 } } }
				if {$other} { continue }
				lappend out [list $net $vid [lindex $bp 1] $c $best $k "[lindex $bp 2]:[lindex $bp 0]"]
			}
		}
	}
	return $out
}

# ---- database collector -------------------------------------------------------------------------------------------
# every 4-number rectangle in a dbGet rect list, however deeply dbGet nested it (1 rect: {{a b c d}} or {{{a b c d}}};
# n rects: {{r1} {r2} ...} or {{{r1} {r2} ...}} -- a 4-cut via's cutRects is the second form)
proc via1r4::rects4 {rs {depth 0}} {
	if {$depth > 6} { return {} }
	if {[llength $rs] == 4 && [string is double -strict [lindex $rs 0]] && [string is double -strict [lindex $rs 3]]} { return [list $rs] }
	set out {}
	foreach r $rs { foreach q [via1r4::rects4 $r [expr {$depth+1}]] { lappend out $q } }
	return $out
}
proc via1r4::abs_rects {pt rs} {
	lassign [via1r4::box $pt 2] x y
	set out {}
	foreach r [via1r4::rects4 $rs] {
		lassign $r a b c d
		lappend out [list [expr {$x+$a}] [expr {$y+$b}] [expr {$x+$c}] [expr {$y+$d}]]
	}
	return $out
}
proc via1r4::cuts {v} { return [via1r4::abs_rects [dbGet $v.pt] [dbGet -e $v.via.cutRects]] }
# block-cell pin shapes of every net, by layer: dict net -> list of {layer box pinName}
proc via1r4::pin_plates {layers mode W} {
	set out [dict create]
	if {$mode eq "0"} { return $out }
	foreach inst [dbGet -e top.insts] {
		set bc [string tolower [dbGet -e $inst.cell.baseClass]]
		if {$bc ne "block"} { continue }
		set orient [dbGet $inst.orient]
		foreach it [dbGet -e $inst.instTerms] {
			set net [dbGet -e $it.net.name] ; if {$net eq "" || $net eq "0x0"} { continue }
			if {[dbGet -e $it.net.isPwrOrGnd] == 1} { continue }
			foreach s [dbGet -e $it.cellTerm.pins.allShapes] {
				set L [dbGet -e $s.layer.name] ; if {$L ni $layers} { continue }
				foreach r [dbGet -e $s.shapes.rect] {
					set r [via1r4::box $r] ; if {[llength $r] != 4} { continue }
					lassign $r ra rc re rf
					if {[catch {set q0 [via1r4::box [dbTransform -inst $inst -localPt [list $ra $rc]] 2] ; set q1 [via1r4::box [dbTransform -inst $inst -localPt [list $re $rf]] 2]} te] || [llength $q0] != 2 || [llength $q1] != 2} {
						return -code error "via1r4: cannot transform pin [dbGet $it.name] of $orient instance [dbGet $inst.name] ($te)"
					}
					lassign $q0 a c ; lassign $q1 e f
					set g [list [expr {min($a,$e)}] [expr {min($c,$f)}] [expr {max($a,$e)}] [expr {max($c,$f)}]]
					if {$mode eq "wide" && ![via1r4::wide $g $W]} { continue }
					dict lappend out $net [list $L $g [dbGet $it.name]]
				}
			}
		}
	}
	return $out
}
# -> {recs ks}: the core's input for every net that carries a plate candidate (or only $onlynet)
proc via1r4::collect {{W 0.3} {onlynet ""}} {
	set ks [expr {[info exists ::env(PENTA_C_VIAR4_LAYERS)] && $::env(PENTA_C_VIAR4_LAYERS) ne "" ? $::env(PENTA_C_VIAR4_LAYERS) : "1 2 3"}]
	set pm [expr {[info exists ::env(PENTA_C_VIAR4_PINPLATE)] && $::env(PENTA_C_VIAR4_PINPLATE) ne "" ? $::env(PENTA_C_VIAR4_PINPLATE) : "wide"}]
	if {$pm ni {wide any 0}} { return -code error "via1r4: PENTA_C_VIAR4_PINPLATE=$pm ; want wide, any or 0" }
	set lays {} ; foreach k $ks { if {$k ni {1 2 3}} { return -code error "via1r4: PENTA_C_VIAR4_LAYERS holds '$k' ; VIA1..VIA3 only" } ; lappend lays M$k M[expr {$k+1}] }
	set lays [lsort -unique $lays]
	set nets [dict create]
	if {$onlynet ne ""} {
		dict set nets $onlynet 1
	} else {
		# (w) nets with a wide regular wire on a plate layer
		foreach w0 [lsort -unique -real [dbGet -e -u top.nets.wires.width]] {
			if {$w0 <= $W + 1e-6} { continue }
			foreach w [dbGet -e -p top.nets.wires.width $w0] {
				if {[dbGet $w.layer.name] ni $lays} { continue }
				if {![via1r4::wide [via1r4::box [dbGet $w.box]] $W]} { continue }
				dict set nets [dbGet $w.net.name] 1
			}
		}
		# (v) nets with a via whose enclosure on a plate layer is > W x W (decided per via MASTER, then its instances)
		foreach d [dbGet -e -u top.nets.vias.via] {
			set big 0
			foreach {side lay} [list botRects [dbGet -e $d.botLayer.name] topRects [dbGet -e $d.topLayer.name]] {
				if {$lay ni $lays} { continue }
				foreach r [via1r4::abs_rects {0 0} [dbGet -e $d.$side]] { if {[via1r4::wide $r $W]} { set big 1 } }
			}
			if {!$big} { continue }
			foreach vi [dbGet -e -p2 top.nets.vias.via.name [dbGet $d.name]] { set n [dbGet -e $vi.net.name] ; if {$n ne "" && $n ne "0x0"} { dict set nets $n 1 } }
		}
	}
	set ppl [via1r4::pin_plates $lays $pm $W]
	foreach n [dict keys $ppl] { dict set nets $n 1 }
	if {$onlynet ne ""} { foreach n [dict keys $nets] { if {$n ne $onlynet} { dict unset nets $n } } }
	set recs [dict create]
	foreach net [dict keys $nets] {
		set np [dbGet -e -p top.nets.name $net] ; if {$np eq "" || $np eq "0x0"} { continue }
		if {[dbGet -e $np.isPwrOrGnd] == 1} { continue }
		set rects {} ; set vias {}
		foreach w [dbGet -e $np.wires] { set L [dbGet $w.layer.name] ; if {$L in $lays} { lappend rects [list $L [via1r4::box [dbGet $w.box]] w] } }
		foreach w [dbGet -e $np.pWires] { set L [dbGet $w.layer.name] ; if {$L in $lays} { lappend rects [list $L [via1r4::box [dbGet $w.box]] w] } }
		foreach v [dbGet -e $np.vias] {
			set pt [dbGet $v.pt]
			foreach {side lay} [list botRects [dbGet -e $v.via.botLayer.name] topRects [dbGet -e $v.via.topLayer.name]] {
				if {$lay ni $lays} { continue }
				foreach r [via1r4::abs_rects $pt [dbGet -e $v.via.$side]] { lappend rects [list $lay $r v] }
			}
			set cl [dbGet -e $v.via.cutLayer.name]
			if {[regexp {^VIA([123])$} $cl -> k] && $k in $ks} { lappend vias [list $v $k [via1r4::cuts $v]] }
		}
		if {[dict exists $ppl $net]} { foreach p [dict get $ppl $net] { lappend rects [list [lindex $p 0] [lindex $p 1] p] } }
		dict set recs $net [dict create rects $rects vias $vias]
	}
	return [list $recs $ks]
}
# -> list of {net viaPtr plateBox cutBox dist k plateKind:layer}
proc via1r4::detect {{W 0.3} {D 0.805} {near 1.0} {onlynet ""}} {
	lassign [via1r4::collect $W $onlynet] recs ks
	return [via1r4::detect_core $recs $ks $W $D $near]
}

# ---- fix ----------------------------------------------------------------------------------------------------------
# delete the net's regular wires/vias touching box; -> count.  editDelete, not dbDeleteObj: with timing loaded
# dbDeleteObj refuses individual signal wires/vias (IMPSYT-7153) and deletes NOTHING (the fp23a proof's first try).
proc via1r4::rip {net box} {
	set objs {}
	foreach t {wire via} {
		foreach o [dbQuery -area $box -objType $t] { if {[dbGet -e $o.net.name] eq $net} { lappend objs $o } }
	}
	if {![llength $objs]} { return 0 }
	deselectAll
	foreach o $objs { select_obj $o }
	editDelete -selected
	deselectAll
	set left 0
	foreach t {wire via} { foreach o [dbQuery -area $box -objType $t] { if {[dbGet -e $o.net.name] eq $net} { incr left } } }
	if {$left} { return -code error "via1r4: the rip of $net left $left of [llength $objs] object(s) in {$box}" }
	return [llength $objs]
}
proc via1r4::reroute {net k halo rip layers} {
	set bn viar4tmp_[clock clicks]
	set made {}
	foreach L $layers {
		if {[catch {createRouteBlk -name ${bn}_$L -layer $L -box $halo} e]} { foreach m $made { catch {deleteRouteBlk -name $m} } ; return -code error "via1r4: createRouteBlk -layer $L refused ($e)" }
		lappend made ${bn}_$L
	}
	set have [lsort [lmap b [dbGet -e top.fPlan.rBlkgs] {expr {[string match ${bn}_* [dbGet $b.name]] ? [dbGet $b.layer.name] : [continue]}}]]
	if {$have ne [lsort $layers]} { foreach m $made { catch {deleteRouteBlk -name $m} } ; return -code error "via1r4: temporary blockage layers {$have}, wanted {$layers}" }
	set nd [via1r4::rip $net $rip]
	set sel "" ; catch {set sel [getNanoRouteMode -quiet -routeSelectedNetOnly]}
	setNanoRouteMode -routeSelectedNetOnly true
	deselectAll ; selectNet $net
	set rc [catch {ecoRoute} e2]
	deselectAll
	setNanoRouteMode -routeSelectedNetOnly [expr {$sel eq "" ? "false" : $sel}]
	foreach m $made { catch {deleteRouteBlk -name $m} }
	foreach m $made { if {[lsearch -exact [dbGet -e top.fPlan.rBlkgs.name] $m] >= 0} { return -code error "via1r4: temporary blockage $m survived its delete" } }
	set vs {}
	foreach v [dbGet -e [dbGet -p top.nets.name $net].vias] {
		lassign [via1r4::box [dbGet $v.pt] 2] x y
		lassign $halo h0 h1 h2 h3
		if {$x >= $h0 - 1 && $x <= $h2 + 1 && $y >= $h1 - 1 && $y <= $h3 + 1} { lappend vs "[dbGet $v.via.name]@$x,$y" }
	}
	via1r4::log "### UNL STATUS ### : VIA1R4 --     the router laid: [join $vs { }]"
	if {$rc} { return -code error "via1r4: ecoRoute of $net failed: $e2" }
	return $nd
}
# mode report|fix ; -> {nflag nfixed nleft}.  sites (optional) = a precomputed detect list (the ECO / tests).
proc via1r4::run {mode rptdir {D 0.805} {sites ""}} {
	if {$sites eq ""} { set sites [via1r4::detect 0.3 $D] }
	set nfix 0 ; set nleft 0
	foreach s $sites {
		lassign $s net v pb cb d k pk
		set m [dbGet $v.via.name]
		lassign [via1r4::box [dbGet $v.pt] 2] vx vy
		via1r4::log [format "### UNL STATUS ### : VIA1R4 -- VIA%d %s %s at (%.4f,%.4f): single cut {%s} %.3f um from the %s plate {%s}" $k $net $m $vx $vy $cb $d $pk $pb]
		if {$mode ne "fix"} { incr nleft ; continue }
		set win [list [expr {$vx-5}] [expr {$vy-5}] [expr {$vx+5}] [expr {$vy+5}]]
		set m0 [via1r4::nmark $win]
		set halo [via1r4::grow $pb [expr {$D + 0.1}]]
		set done ""
		set k1 [expr {$k + 1}]
		foreach lays [list [list VIA$k] [list VIA$k M$k] [list VIA$k M$k M$k1]] {
			foreach {tag rip} [list halo $halo halo+5 [via1r4::grow $halo 5.0]] {
				set nd [via1r4::reroute $net $k $halo $rip $lays]
				set vc [via1r4::vc_ok $net $rptdir/via1r4.vc.rpt]
				set m1 [via1r4::nmark $win]
				# any site of the net, against any plate, within the rip region: a new via-array plate is not a fix
				set still 0 ; set rr [via1r4::grow $halo 5.0]
				foreach s2 [via1r4::detect 0.3 $D 1.0 $net] { if {[lindex $s2 5] == $k && [via1r4::cheb [lindex $s2 3] $rr] <= 0.0} { set still 1 } }
				via1r4::log [format "### UNL STATUS ### : VIA1R4 --   reroute (blockage {%s}, rip %s): %d object(s) ripped, connectivity %s, +-5 um markers %d -> %d, site %s" $lays $tag $nd [expr {$vc ? "clean" : "OPEN"}] $m0 $m1 [expr {$still ? "STILL single-cut" : "gone"}]]
				if {$vc && $m1 <= $m0 && !$still} { set done "rerouted (temporary blockage {$lays}, rip $tag, $nd object(s) ripped; +-5 um markers $m0 -> $m1)" ; break }
			}
			if {$done ne ""} { break }
		}
		if {![via1r4::vc_ok $net $rptdir/via1r4.vc.rpt]} { return -code error "via1r4: the reroute of $net left its regular connectivity open (see $rptdir/via1r4.vc.rpt)" }
		if {$done ne ""} {
			incr nfix
			via1r4::log "### UNL STATUS ### : VIA1R4 -- $net FIXED: $done"
		} else {
			incr nleft
			via1r4::log "### UNL STATUS ### : VIA1R4 -- $net at ($vx,$vy): the reroute did not clear it; left for chipdrc (net connected)"
		}
	}
	return [list [llength $sites] $nfix $nleft]
}
proc via1r4::nmark {box} { catch {clearDrc} ; verify_drc -area $box -limit 1000 ; set n [llength [dbGet -e top.markers]] ; catch {clearDrc} ; return $n }
proc via1r4::vc_ok {net rpt} {
	catch {verifyConnectivity -nets [list $net] -type regular -noAntenna -error 1000 -warning 1000 -report $rpt}
	if {[catch {open $rpt r} fh]} { return 0 }
	set t [read $fh] ; close $fh
	return [regexp {Found no problems or warnings} $t]
}
