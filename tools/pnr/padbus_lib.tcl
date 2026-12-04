################################################################################
# padbus_lib.tcl -- [FP23D 2026-12-03] PADBUS: the EM-sized core-side hookup of every RING-ADJACENT core supply pad.
# Tracked in the VestaRV repo as tools/pnr/padbus_lib.tcl; the chip_c flow runs a byte copy (tcl/padbus_lib.tcl,
# md5-gated by gen/check_flow_mirrors.sh).  Knob PENTA_C_PADBUS=1 (default 0 = nothing drawn, the flow of record).
#
# Why (fp23c, Innovus ERA static, case A): the padPin sroute lands a core supply pad's fingers on whatever is behind
# them.  The south pair PAD_VDD_0/PAD_VSS_0 sits at the west end of the core ring's bottom side: the VDD ring side
# starts at x 387.9, east of every VDD finger (x 364.5-385.5), so the pad reached the ring through ONE 1.63 um M3
# jumper off two fingers (7.77 mA vs 3.01 mA, 2.58x) and through the 0.3 um follow-pin rails (1.18x); the VSS pad
# reached its ring through the four fingers under it (M1 1.65x).  Every finger is now joined to its own ring side
# by a multi-layer bus as wide as that ring side:
#
#   per pad P on net N, side S of the core (fingers = N's M1/M2 special wires crossing P's die-side edge inside P):
#     ring   = N's M8 RING side parallel to S, nearest the edge, within PENTA_C_PADBUS_REACH (40 um);
#     band   = the ring side's transverse extent (M8); on the lower layers from the pad edge + PENTA_C_PADBUS_TIE_CLR
#              (1.5, the pads' full-cell OBS) to the ring side's far edge - PENTA_C_PADBUS_INSET (0.5): the bus TIES
#              every finger to every other at the pad, so the fingers share the pad's current equally;
#     span   = the fingers' extent along S, stretched toward the ring until it overlaps the ring side by
#              PENTA_C_PADBUS_LAND (4.0) -- no stretch when the fingers already overlap it that much;
#     M8     = span x band: the ring side extended over the fingers (merges the ring);
#     lower  = span x inset band on each of PENTA_C_PADBUS_LAYERS ("M3 M4 M5 M6 M7"), MINUS every other-net wire or
#              special wire on that layer and every block instance, grown by PENTA_C_PADBUS_CLR (1.5); pieces shorter
#              than PENTA_C_PADBUS_MINPIECE (2.0) along S are dropped;
#     M2     = each finger's own M2 extended across the inset band (only where clear of other-net M2);
#     vias   = one editPowerVia per adjacent layer pair over the bus (M2..M8), the engine's own arrays.
#   Pads named in the skip list (the A-PRIME strap-fed pads) are left to their own hookup.
#
# pb::gate (PADBUS): every drawn shape present; no other-net special wire overlapping a bus shape on its layer;
# per pad, every finger's M2 in one connected component (same-layer touch + special vias, flood over N's shapes in a
# window) with N's M8 ring side.  pb::drc: verify_drc one box at a time over the bus.  Failures return -code error.
################################################################################
namespace eval pb {
	variable PLAN {}
	variable SHAPES {}
	variable APTOP {}
}
proc pb::log {s} { if {[llength [info commands logPuts]]} { logPuts $s } else { puts $s } }
proc pb::knob {name dflt} { if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) } ; return $dflt }
proc pb::r3 {v} { return [expr {round($v * 200.0) / 200.0}] }   ;# the 0.005 um manufacturing grid
proc pb::box {b} { if {[llength $b] == 1} { set b [lindex $b 0] } ; return $b }
proc pb::lnum {L} { return [string range $L 1 end] }

# ---- pure geometry (offline-tested in padbus_test.tcl) --------------------------------------------------------------
# merge 1-D intervals {{lo hi} ...} that overlap or touch
proc pb::merge {ivs} {
	set out {}
	foreach iv [lsort -real -index 0 $ivs] {
		lassign $iv a b
		if {[llength $out] && $a <= [lindex $out end 1] + 1e-6} {
			lset out end 1 [expr {max([lindex $out end 1], $b)}]
		} else { lappend out [list $a $b] }
	}
	return $out
}
# [lo hi] minus a list of keep-out intervals -> pieces at least <minlen> long
proc pb::subtract {lo hi kos minlen} {
	set cur [list [list $lo $hi]]
	foreach k [pb::merge $kos] {
		lassign $k ka kb
		set nxt {}
		foreach c $cur {
			lassign $c a b
			if {$kb <= $a || $ka >= $b} { lappend nxt $c ; continue }
			if {$ka > $a} { lappend nxt [list $a $ka] }
			if {$kb < $b} { lappend nxt [list $kb $b] }
		}
		set cur $nxt
	}
	set out {}
	foreach c $cur { if {[lindex $c 1] - [lindex $c 0] >= $minlen - 1e-9} { lappend out [list [pb::r3 [lindex $c 0]] [pb::r3 [lindex $c 1]]] } }
	return $out
}
# the span along the edge: fingers [flo fhi], ring side [rlo rhi]; stretch toward the ring to an overlap of <land>
proc pb::span {flo fhi rlo rhi land} {
	set ov [expr {min($fhi, $rhi) - max($flo, $rlo)}]
	if {$ov >= $land - 1e-9} { return [list $flo $fhi] }
	if {$rlo >= $fhi - 1e-9 || ($rlo > $flo && $rhi > $fhi)} {
		if {$rhi - $rlo < $land} { return -code error "ring side \[$rlo,$rhi\] shorter than the landing $land" }
		return [list $flo [pb::r3 [expr {max($fhi, $rlo + $land)}]]]
	}
	if {$rhi <= $flo + 1e-9 || ($rhi < $fhi && $rlo < $flo)} {
		if {$rhi - $rlo < $land} { return -code error "ring side \[$rlo,$rhi\] shorter than the landing $land" }
		return [list [pb::r3 [expr {min($flo, $rhi - $land)}]] $fhi]
	}
	return -code error "fingers \[$flo,$fhi\] inside a ring side \[$rlo,$rhi\] shorter than the landing $land"
}
# [t0 t1] cut into the fewest equal slabs no wider than <maxw>, <gap> apart
proc pb::slabs {t0 t1 maxw gap} {
	set h [expr {$t1 - $t0}]
	set n [expr {int(ceil(($h + $gap) / ($maxw + $gap) - 1e-9))}]
	if {$n < 1} { set n 1 }
	set w [expr {($h - ($n - 1) * $gap) / $n}]
	set out {}
	for {set k 0} {$k < $n} {incr k} {
		set a [expr {$t0 + $k * ($w + $gap)}]
		lappend out [list [pb::r3 $a] [pb::r3 [expr {$k == $n - 1 ? $t1 : $a + $w}]]]
	}
	return $out
}
# rect in (along, across) coordinates for side S/N (x along) or W/E (y along) -> {x0 y0 x1 y1}
proc pb::rect {side a0 a1 t0 t1} {
	if {$side in {S N}} { return [list $a0 $t0 $a1 $t1] }
	return [list $t0 $a0 $t1 $a1]
}

# ---- database ------------------------------------------------------------------------------------------------------
proc pb::swl {net} {
	set np [dbGet -p top.nets.name $net]
	set out {}
	foreach l [dbGet -e $np.sWires.layer.name] b [dbGet -e $np.sWires.box] s [dbGet -e $np.sWires.shape] { lappend out $l [pb::box $b] $s }
	return $out
}
proc pb::svl {net} {
	set np [dbGet -p top.nets.name $net]
	set P [dbGet -e $np.sVias.pt] ; set Bl [dbGet -e $np.sVias.via.botLayer.name] ; set Tl [dbGet -e $np.sVias.via.topLayer.name]
	if {[llength $P] == 2 && [llength [lindex $P 0]] == 1} { set P [list $P] }
	set out {}
	foreach p $P b $Bl t $Tl { lappend out $p $b $t }
	return $out
}
# other-net metal on <layer> inside <box>: special wires of every net but <net> + regular wires + block boxes
proc pb::foreign {net layer box} {
	set out {}
	foreach o [dbQuery -area $box -objType sWire] {
		if {[dbGet $o.net.name] eq $net || [dbGet $o.layer.name] ne $layer} { continue }
		lappend out [pb::box [dbGet $o.box]]
	}
	# special vias of other nets: their landing pads sit on the via's bottom and top layers (fp23c probe: a VDD M3->M7
	# stack's M4..M6 pads under the M7 stripe end were invisible to a wire-only keep-out and shorted the VSS bus)
	foreach o [dbQuery -area $box -objType sVia] {
		if {[dbGet $o.net.name] eq $net} { continue }
		if {$layer ne [dbGet $o.via.botLayer.name] && $layer ne [dbGet $o.via.topLayer.name]} { continue }
		# the object's box is not its landing pads' extent (probe: a pad reached 1.5 um past it), so it is grown by
		# PENTA_C_PADBUS_VIAPAD (1.5)
		set vg [pb::knob PENTA_C_PADBUS_VIAPAD 1.5]
		set vb [pb::box [dbGet -e $o.box]]
		if {[llength $vb] != 4} { lassign [pb::box [dbGet $o.pt]] px py ; set vb [list $px $py $px $py] }
		lassign $vb a b c d
		lappend out [list [expr {$a-$vg}] [expr {$b-$vg}] [expr {$c+$vg}] [expr {$d+$vg}]]
	}
	# PENTA_C_PADBUS_NOWIRES=1 (PROBE ONLY: replaying the hookup on a ROUTED database for rail analysis) skips regular wires
	if {[pb::knob PENTA_C_PADBUS_NOWIRES 0]} { return $out }
	foreach o [dbQuery -area $box -objType wire] {
		if {[dbGet $o.net.name] eq $net || [dbGet $o.layer.name] ne $layer} { continue }
		lappend out [pb::box [dbGet $o.box]]
	}
	return $out
}
# pb::foreign plus the shapes already PLANNED in this pass for other nets (not yet in the database)
proc pb::pforeign {planned net layer box} {
	set out [pb::foreign $net $layer $box]
	lassign $box bx0 by0 bx1 by1
	foreach p $planned {
		lassign $p n L x0 y0 x1 y1
		if {$n eq $net || $L ne $layer} { continue }
		if {$x1 < $bx0 || $x0 > $bx1 || $y1 < $by0 || $y0 > $by1} { continue }
		lappend out [list $x0 $y0 $x1 $y1]
	}
	return $out
}
proc pb::blocks {} {
	set out {}
	foreach ip [dbGet -e -p2 top.insts.cell.baseClass block] { lappend out [pb::box [dbGet $ip.box]] }
	return $out
}
# the pad's fingers of <net>: merged along-edge intervals of M1/M2 special wires crossing the die-side edge
proc pb::fingers {ip net} {
	lassign [pb::box [dbGet $ip.box]] px0 py0 px1 py1
	lassign [pb::box [dbGet top.fPlan.coreBox]] cx0 cy0 cx1 cy1
	set mx [expr {($px0+$px1)/2.0}] ; set my [expr {($py0+$py1)/2.0}]
	if {$mx < $cx0} { set side W ; set e $px1 } elseif {$mx > $cx1} { set side E ; set e $px0 } \
	elseif {$my < $cy0} { set side S ; set e $py1 } elseif {$my > $cy1} { set side N ; set e $py0 } else { return {} }
	set iv {}
	foreach {l b s} [pb::swl $net] {
		if {$l ni {M1 M2}} { continue }
		lassign $b x0 y0 x1 y1
		if {$side in {S N}} {
			if {$y0 <= $e && $y1 >= $e && $x0 >= $px0 - 0.5 && $x1 <= $px1 + 0.5} { lappend iv [list $x0 $x1] }
		} else {
			if {$x0 <= $e && $x1 >= $e && $y0 >= $py0 - 0.5 && $y1 <= $py1 + 0.5} { lappend iv [list $y0 $y1] }
		}
	}
	return [list $side $e [pb::merge $iv]]
}
# <net>'s M8 RING side parallel to <side>, nearest the edge <e> on the core side within <reach>
proc pb::ringside {net side e reach} {
	set best {} ; set bd 1e9
	foreach {l b s} [pb::swl $net] {
		if {$l ne "M8" || ![string equal -nocase $s RING]} { continue }
		lassign $b x0 y0 x1 y1
		switch -- $side {
			S { if {$x1 - $x0 < $y1 - $y0} continue ; set d [expr {$y0 - $e}] }
			N { if {$x1 - $x0 < $y1 - $y0} continue ; set d [expr {$e - $y1}] }
			W { if {$y1 - $y0 < $x1 - $x0} continue ; set d [expr {$x0 - $e}] }
			E { if {$y1 - $y0 < $x1 - $x0} continue ; set d [expr {$e - $x1}] }
		}
		if {$d < -1e-6 || $d > $reach} { continue }
		if {$d < $bd} { set bd $d ; set best $b }
	}
	return $best
}

# ---- pb::plan + pb::draw ----------------------------------------------------------------------------------------------
proc pb::plan {skip} {
	variable PLAN
	set reach [pb::knob PENTA_C_PADBUS_REACH 40.0] ; set inset [pb::knob PENTA_C_PADBUS_INSET 0.5]
	set land  [pb::knob PENTA_C_PADBUS_LAND 4.0]   ; set clr   [pb::knob PENTA_C_PADBUS_CLR 1.5]
	set minp  [pb::knob PENTA_C_PADBUS_MINPIECE 2.0] ; set lays [pb::knob PENTA_C_PADBUS_LAYERS "M3 M4 M5 M6 M7"]
	set PLAN {}
	set blk [pb::blocks]
	# the pads, fewest fingers first: the pad with the fewest fingers is the EM-critical one (each finger's M1 at the
	# die edge carries 1/n of the pad), so its bus is planned first and a neighbour of the other net yields to it
	set cand {}
	foreach net {VDD VSS} {
		foreach ip [dbGet -e -p2 top.insts.cell.baseClass pad] {
			set inst [dbGet $ip.name]
			if {$inst in $skip} { continue }
			if {$net ni [dbGet -e $ip.cell.pgTerms.name]} { continue }
			lassign [pb::fingers $ip $net] side e fv
			if {![llength $fv]} { continue }
			lappend cand [list $inst $net $ip [llength $fv]]
		}
	}
	set planned {}
	foreach c [lsort -integer -index 3 [lsort -index 0 $cand]] {
		lassign $c inst net ip
		lassign [pb::fingers $ip $net] side e fv
		if {[llength $fv]} {
			set flo [lindex $fv 0 0] ; set fhi [lindex $fv end 1]
			set rb [pb::ringside $net $side $e $reach]
			if {![llength $rb]} { return -code error "pb::plan: $inst ($net, side $side) has fingers but no $net M8 ring side within $reach um of its edge" }
			lassign $rb rx0 ry0 rx1 ry1
			if {$side in {S N}} { set rlo $rx0 ; set rhi $rx1 ; set t0 $ry0 ; set t1 $ry1 } else { set rlo $ry0 ; set rhi $ry1 ; set t0 $rx0 ; set t1 $rx1 }
			lassign [pb::span $flo $fhi $rlo $rhi $land] a0 a1
			# lower layers run from the pad edge (+ TIE_CLR, the pads' full-cell OBS) to the far side of the ring: every
			# finger is tied to every other right at the pad, so the fingers share the pad's current equally (each
			# finger's M1 at the die edge is the narrowest conductor of the hookup), and the tie IS the bus.
			set tclr [pb::knob PENTA_C_PADBUS_TIE_CLR 1.5]
			if {$side in {S W}} { set i0 [pb::r3 [expr {$e + $tclr}]] ; set i1 [pb::r3 [expr {$t1 - $inset}]] } \
			else { set i0 [pb::r3 [expr {$t0 + $inset}]] ; set i1 [pb::r3 [expr {$e - $tclr}]] }
			set sh {}
			# M8: the ring side extended over the span (refuse if other-net M8 is within clr)
			set m8 [pb::rect $side $a0 $a1 $t0 $t1]
			lassign $m8 x0 y0 x1 y1
			foreach f [pb::pforeign $planned $net M8 [list [expr {$x0-$clr}] [expr {$y0-$clr}] [expr {$x1+$clr}] [expr {$y1+$clr}]]] {
				return -code error "pb::plan: $inst ($net) M8 extension \[$m8\] within $clr um of other-net M8 \[$f\]"
			}
			lappend sh [list $net M8 {*}$m8 ring]
			# lower layers: span x inset band minus keep-outs
			foreach L $lays {
				set full [pb::rect $side $a0 $a1 $i0 $i1]
				lassign $full x0 y0 x1 y1
				set kos {}
				set obst [pb::pforeign $planned $net $L [list [expr {$x0-$clr}] [expr {$y0-$clr}] [expr {$x1+$clr}] [expr {$y1+$clr}]]]
				foreach b $blk { lappend obst $b }
				foreach o $obst {
					lassign $o ox0 oy0 ox1 oy1
					if {$ox1 < $x0 - $clr || $ox0 > $x1 + $clr || $oy1 < $y0 - $clr || $oy0 > $y1 + $clr} { continue }
					if {$side in {S N}} { lappend kos [list [expr {$ox0 - $clr}] [expr {$ox1 + $clr}]] } else { lappend kos [list [expr {$oy0 - $clr}] [expr {$oy1 + $clr}]] }
				}
				# MAXWIDTH (M1..M8 12 um): the transverse extent is cut into slabs of at most PENTA_C_PADBUS_MAXW (10) with
				# PENTA_C_PADBUS_SLABGAP (1.5) between them; every finger's M2 crosses every slab, so each slab is a tie.
				foreach pc [pb::subtract $a0 $a1 $kos $minp] {
					set mw [pb::knob PENTA_C_PADBUS_MAXW 10.0]
					set sls [pb::slabs $i0 $i1 $mw [pb::knob PENTA_C_PADBUS_SLABGAP 1.5]]
					# PENTA_C_PADBUS_ONESLAB ("M7"): layers whose same-net gaps a later flow step fills (the WQ21 M7
					# spacing pass welded fp23d probe slabs into one 14 x 17 um M7 plate = Maximal_Width) get ONE slab,
					# the MAXW nearest the ring side
					if {$L in [pb::knob PENTA_C_PADBUS_ONESLAB "M7"] && [llength $sls] > 1} {
						set sls [expr {$side in {S W} ? [list [list [pb::r3 [expr {$i1 - $mw}]] $i1]] : [list [list $i0 [pb::r3 [expr {$i0 + $mw}]]]]}]
					}
					foreach sl $sls {
						lappend sh [list $net $L {*}[pb::rect $side {*}$pc {*}$sl] bus]
					}
				}
			}
			# M2: each finger across the inset band (from the edge), where clear of other-net M2
			foreach f $fv {
				lassign $f fl fh
				set r [expr {$side in {S W} ? [pb::rect $side $fl $fh $e $i1] : [pb::rect $side $fl $fh $i0 $e]}]
				lassign $r x0 y0 x1 y1
				if {[llength [pb::pforeign $planned $net M2 [list [expr {$x0-0.5}] [expr {$y0-0.5}] [expr {$x1+0.5}] [expr {$y1+0.5}]]]]} {
					pb::log "### UNL STATUS ### : PADBUS $inst finger \[$fl,$fh\]: other-net M2 within 0.5 um, no M2 extension"
					continue
				}
				lappend sh [list $net M2 {*}$r finger]
			}
			foreach x $sh { lappend planned [lrange $x 0 5] }
			set vbox [pb::rect $side $a0 $a1 $i0 $i1]
			# VIA1 windows: each finger's M1 -> M2 within PENTA_C_PADBUS_V1H (3.0) of the die edge.  The voltage source
			# is the finger's M1 at the edge; a finger whose only VIA1 sits 25 um up (fp23c VSS S04..S06, M1 run to the
			# ring stack) carries less than one with an array at the edge, so the probe still read 1.14 .. 3.07 mA over
			# seven fingers.  Same window on every finger = same edge-to-M2 resistance = equal sharing.
			set v1h [pb::knob PENTA_C_PADBUS_V1H 3.0]
			set v1 {}
			foreach f $fv {
				lassign $f fl fh
				lappend v1 [expr {$side in {S W} ? [pb::rect $side $fl $fh $e [expr {$e + $v1h}]] : [pb::rect $side $fl $fh [expr {$e - $v1h}] $e]}]
			}
			dict set PLAN $inst$net [dict create inst $inst net $net side $side edge $e fingers $fv ring $rb span [list $a0 $a1] band [list $t0 $t1] shapes $sh vbox $vbox v1 $v1]
			pb::log [format "### UNL STATUS ### : PADBUS plan -- %s %s side %s: %d finger(s) along \[%.3f,%.3f\], ring side \[%s\], span \[%.3f,%.3f\], %d shape(s): %s" \
				$inst $net $side [llength $fv] $flo $fhi [join $rb " "] $a0 $a1 [llength $sh] [join [lmap s $sh {format "%s:%s" [lindex $s 1] [lindex $s 6]}] " "]]
		}
	}
	return [dict size $PLAN]
}
proc pb::draw {} {
	variable PLAN
	variable SHAPES
	set SHAPES {}
	set nv 0
	dict for {k d} $PLAN {
		foreach s [dict get $d shapes] {
			lassign $s n L x0 y0 x1 y1 role
			add_shape -net $n -layer $L -rect [list $x0 $y0 $x1 $y1] -shape IOWIRE -status ROUTED
			lappend SHAPES [list [dict get $d inst] {*}$s]
		}
		set n [dict get $d net]
		set fail {}
		# ViaGen runs once per adjacent pair over each of THIS pad's shapes on the upper layer (never the whole bus box:
		# fp23c's pre-existing VDD M3 jumper crosses a VSS finger's M2 inside the VSS bus box, and a box-wide VIA2 pass
		# for VSS shorted the two nets -- ERA VOLTUS_EXTR-1223 on the probe).
		set b0 [llength [dbGet -e [dbGet -p top.nets.name $n].sVias]]
		foreach vb [dict get $d v1] {
			if {[catch {editPowerVia -add_vias 1 -nets $n -area $vb -bottom_layer M1 -top_layer M2 -orthogonal_only 0} e]} {
				return -code error "pb::draw: editPowerVia $n M1 \[$vb\]: $e"
			}
		}
		set b1 [llength [dbGet -e [dbGet -p top.nets.name $n].sVias]]
		incr nv [expr {max(0, $b1 - $b0)}]
		pb::log "### UNL STATUS ### : PADBUS [dict get $d inst] $n: VIA1 windows at the die edge on [llength [dict get $d v1]] finger(s), +[expr {$b1 - $b0}] via object(s)"
		for {set L 2} {$L < 8} {incr L} {
			set b0 [llength [dbGet -e [dbGet -p top.nets.name $n].sVias]]
			foreach sh [dict get $d shapes] {
				lassign $sh sn sL x0 y0 x1 y1
				if {$sL ne "M[expr {$L + 1}]"} { continue }
				if {[catch {editPowerVia -add_vias 1 -nets $n -area [list $x0 $y0 $x1 $y1] -bottom_layer M$L -top_layer M[expr {$L + 1}] -orthogonal_only 0} e]} {
					return -code error "pb::draw: editPowerVia $n M$L \[$x0 $y0 $x1 $y1\]: $e"
				}
			}
			set b1 [llength [dbGet -e [dbGet -p top.nets.name $n].sVias]]
			if {$b1 <= $b0} { lappend fail "VIA$L" }
			incr nv [expr {max(0, $b1 - $b0)}]
		}
		if {[llength $fail]} { pb::log "### UNL STATUS ### : PADBUS [dict get $d inst] $n: no NEW via object at $fail (an existing via may already join the pair; the gate's flood decides)" }
	}
	pb::log "### UNL STATUS ### : PADBUS drawn -- [llength $SHAPES] shape(s) for [dict size $PLAN] pad(s), +$nv special via object(s)"
	return [llength $SHAPES]
}

# ---- pb::gate -----------------------------------------------------------------------------------------------------
proc pb::find {i} { upvar 1 par par ; while {$par($i) != $i} { set par($i) $par($par($i)) ; set i $par($i) } ; return $i }
proc pb::flood {net win} {
	lassign $win wx0 wy0 wx1 wy1
	set S {}
	foreach {l b s} [pb::swl $net] {
		lassign $b x0 y0 x1 y1
		if {$x1 < $wx0 || $x0 > $wx1 || $y1 < $wy0 || $y0 > $wy1} { continue }
		lappend S [list [pb::lnum $l] $x0 $y0 $x1 $y1 $s]
	}
	set n [llength $S]
	array set par {}
	for {set i 0} {$i < $n} {incr i} { set par($i) $i }
	for {set i 0} {$i < $n} {incr i} {
		lassign [lindex $S $i] Li a0 b0 a1 b1
		for {set j [expr {$i + 1}]} {$j < $n} {incr j} {
			lassign [lindex $S $j] Lj c0 d0 c1 d1
			if {$Li != $Lj || $c0 > $a1 + 1e-6 || $c1 < $a0 - 1e-6 || $d0 > $b1 + 1e-6 || $d1 < $b0 - 1e-6} { continue }
			set ri [pb::find $i] ; set rj [pb::find $j] ; if {$ri != $rj} { set par($ri) $rj }
		}
	}
	foreach {pt blN tlN} [pb::svl $net] {
		lassign $pt px py
		if {$px < $wx0 || $px > $wx1 || $py < $wy0 || $py > $wy1} { continue }
		set bl [pb::lnum $blN] ; set tl [pb::lnum $tlN]
		set hb {} ; set ht {}
		for {set i 0} {$i < $n} {incr i} {
			lassign [lindex $S $i] Li a0 b0 a1 b1
			if {$px < $a0 - 1e-6 || $px > $a1 + 1e-6 || $py < $b0 - 1e-6 || $py > $b1 + 1e-6} { continue }
			if {$Li == $bl} { lappend hb $i } elseif {$Li == $tl} { lappend ht $i }
		}
		if {![llength $hb] || ![llength $ht]} { continue }
		set all [concat $hb $ht] ; set r0 [pb::find [lindex $all 0]]
		foreach k [lrange $all 1 end] { set rk [pb::find $k] ; if {$rk != $r0} { set par($rk) $r0 } }
	}
	set comp {}
	for {set i 0} {$i < $n} {incr i} { lappend comp [pb::find $i] }
	return [list $S $comp]
}
proc pb::gate {tag} {
	variable PLAN
	variable SHAPES
	if {![dict size $PLAN]} { return -code error "PADBUS \[$tag\]: nothing planned" }
	set bad {}
	foreach s $SHAPES {
		lassign $s inst n L x0 y0 x1 y1 role
		set ok 0
		foreach {l b sh} [pb::swl $n] {
			if {$l ne $L} { continue }
			lassign $b a c d f
			if {$a <= $x0 + 1e-3 && $c <= $y0 + 1e-3 && $d >= $x1 - 1e-3 && $f >= $y1 - 1e-3} { set ok 1 ; break }
		}
		if {!$ok} { lappend bad "missing $inst $n $L $role \[$x0 $y0 $x1 $y1\]" }
		set o [expr {$n eq "VDD" ? "VSS" : "VDD"}]
		foreach {l b sh} [pb::swl $o] {
			if {$l ne $L} { continue }
			lassign $b a c d f
			if {$a < $x1 && $d > $x0 && $c < $y1 && $f > $y0} { lappend bad "short $inst $n $L $role vs $o \[$b\]" }
		}
	}
	# no special via of a pad's net inside its bus box may sit on other-net metal of either of its layers
	dict for {k d} $PLAN {
		set n [dict get $d net] ; set o [expr {$n eq "VDD" ? "VSS" : "VDD"}]
		lassign [dict get $d vbox] vx0 vy0 vx1 vy1
		set osw {}
		foreach {l b sh} [pb::swl $o] { lassign $b a c e f ; if {$e < $vx0 || $a > $vx1 || $f < $vy0 || $c > $vy1} continue ; lappend osw $l $b }
		foreach {pt bl tl} [pb::svl $n] {
			lassign $pt px py
			if {$px < $vx0 || $px > $vx1 || $py < $vy0 || $py > $vy1} { continue }
			foreach {l b} $osw {
				if {$l ne $bl && $l ne $tl} { continue }
				lassign $b a c e f
				if {$px > $a + 1e-6 && $px < $e - 1e-6 && $py > $c + 1e-6 && $py < $f - 1e-6} { lappend bad "via $n $bl-$tl at ($px,$py) on $o $l \[$b\]" }
			}
		}
	}
	set detail ""
	dict for {k d} $PLAN {
		set inst [dict get $d inst] ; set n [dict get $d net] ; set side [dict get $d side] ; set e [dict get $d edge]
		lassign [dict get $d ring] rx0 ry0 rx1 ry1
		lassign [dict get $d vbox] vx0 vy0 vx1 vy1
		# window: the bus, the edge and up to 60 um of the ring side beyond the bus
		if {$side in {S N}} { set win [list [expr {min($vx0,$rx0) - 3}] [expr {min($vy0,$ry0,$e) - 3}] [expr {max($vx1, min($rx1, $vx1 + 60)) + 3}] [expr {max($vy1,$ry1,$e) + 3}]] } \
		else { set win [list [expr {min($vx0,$rx0,$e) - 3}] [expr {min($vy0,$ry0) - 3}] [expr {max($vx1,$rx1,$e) + 3}] [expr {max($vy1, min($ry1, $vy1 + 60)) + 3}]] }
		lassign [pb::flood $n $win] S comp
		set ringc {}
		for {set i 0} {$i < [llength $S]} {incr i} {
			lassign [lindex $S $i] Li a0 b0 a1 b1 shp
			if {$Li == 8 && [string equal -nocase $shp RING]} { lappend ringc [lindex $comp $i] }
		}
		set reached 0
		foreach f [dict get $d fingers] {
			lassign $f fl fh
			set hit 0
			for {set i 0} {$i < [llength $S]} {incr i} {
				lassign [lindex $S $i] Li a0 b0 a1 b1
				if {$Li != 2} { continue }
				set cov [expr {$side in {S N} ? ($a0 <= $fl + 1e-3 && $a1 >= $fh - 1e-3 && $b0 <= $e + 1e-3 && $b1 >= $e - 1e-3) : ($b0 <= $fl + 1e-3 && $b1 >= $fh - 1e-3 && $a0 <= $e + 1e-3 && $a1 >= $e - 1e-3)}]
				if {$cov && [lindex $comp $i] in $ringc} { set hit 1 ; break }
			}
			incr reached $hit
		}
		set nf [llength [dict get $d fingers]]
		append detail "$inst/$n=$reached/$nf "
		if {$reached != $nf} { lappend bad "$inst ($n): $reached of $nf finger(s) on a conductor that reaches the $n M8 ring" }
	}
	pb::log "### UNL STATUS ### : PADBUS \[$tag\] -- [llength $SHAPES] shape(s), fingers reaching the ring: $detail"
	if {[llength $bad]} {
		foreach b [lrange $bad 0 19] { pb::log "  PADBUS \[$tag\] FAIL: $b" }
		return -code error "PADBUS \[$tag\]: [llength $bad] failure(s)"
	}
	pb::log "### UNL RESULT ### : PADBUS \[$tag\] PASS -- [dict size $PLAN] ring-adjacent pad hookup(s), every finger on a same-net conductor that reaches the core ring"
	return [dict size $PLAN]
}
# =====================================================================================================================
# APTOP -- the top-metal parallel of the A-PRIME core feed strap (knob PENTA_C_PADBUS_APTOP=1, needs A-PRIME).
#
# fp23c: the two north pairs reach the core ring through ~170 um of 3 um M3 + M5 strap (~4 ohm per net), the south
# pair through a few um, so the south pair carried 71 % of the core current.  Once PADBUS makes the south hookup
# robust that share only grows, and 7 VSS fingers cannot carry 16.5 mA at the M1 DC limit (2.23 mA per 1.5 um finger
# = 15.6 mA at perfect sharing).  APTOP lowers the north straps' resistance with the layers the strip leaves free of
# signal routing (M4/M6 carry the north-row pad nets; the die-frame M7/M8 blockage keeps signals off M7/M8):
#   per strap-fed pad P on net N (the A-PRIME strap's band = N's M3 IOWIRE over P's fingers):
#     ring side containing the band ("stack", VDD here):  M8 strap band x [finger outer end, ring near end + LAND]
#       -- merges the M8 ring directly; M6 + M7 plates over the finger span; vias M5..M8 there.
#     ring side below the band ("jog", VSS here): the band cannot reach its ring on M8 without crossing the other
#       net's band, so: M7 strap band x [finger outer end, column], an M7 jog COLUMN (LAND wide) from the ring side up
#       to the band, an M8 extension of the ring side to the column; M6 plate over the finger span; vias M5..M7 there
#       and M7-M8 at column x ring.  The column is the first position from the fingers toward the core axis where
#       strap, column and extension all clear other-net metal and every block by CLR.
#   Shape class STRIPE (the A-PRIME mirror audit is about the IOWIRE strap; the ring is not mirror-symmetric).
# =====================================================================================================================
# <box> on layer L clear of every other-net shape and every block: end-to-end / corner by <clr>; side by side (the two
# shapes overlap along one axis) by PENTA_C_PADBUS_SGAP (0.5 = the M1..M8 SPACINGTABLE at width < 4.5, PRL >= 1.5),
# or by <clr> when either shape is 4.5 um or wider across (the 4.5 row of the same tables).
proc pb::clear {net L box clr} {
	set sg [pb::knob PENTA_C_PADBUS_SGAP 0.5]
	lassign $box x0 y0 x1 y1
	set g [list [expr {$x0-$clr}] [expr {$y0-$clr}] [expr {$x1+$clr}] [expr {$y1+$clr}]]
	foreach f [pb::foreign $net $L $g] {
		lassign $f a b c d
		set xo [expr {min($x1,$c) - max($x0,$a)}] ; set yo [expr {min($y1,$d) - max($y0,$b)}]
		if {$xo > 1e-6 && $yo > 1e-6} { return 0 }
		if {$xo > 1e-6} {
			set need [expr {(($y1-$y0) >= 4.5 || ($d-$b) >= 4.5) ? $clr : $sg}]
			if {-$yo < $need - 1e-6} { return 0 }
		} elseif {$yo > 1e-6} {
			set need [expr {(($x1-$x0) >= 4.5 || ($c-$a) >= 4.5) ? $clr : $sg}]
			if {-$xo < $need - 1e-6} { return 0 }
		} elseif {hypot(min(0,$xo), min(0,$yo)) < $clr - 1e-6} { return 0 }
	}
	foreach f [pb::blocks] {
		lassign $f a b c d
		if {$a < $x1 + $clr - 1e-6 && $c > $x0 - $clr + 1e-6 && $b < $y1 + $clr - 1e-6 && $d > $y0 - $clr + 1e-6} { return 0 }
	}
	return 1
}
proc pb::aptop_row {inst net W} {
	set ip [dbGet -p top.insts.name $inst -e]
	if {$ip in {"" 0x0}} { return -code error "pb::aptop: no instance $inst" }
	lassign [pb::fingers $ip $net] side e fv
	if {$side ne "N" || ![llength $fv]} { return -code error "pb::aptop: $inst ($net) is not a north pad with $net fingers (side '$side')" }
	set flo [lindex $fv 0 0] ; set fhi [lindex $fv end 1]
	set band {}
	foreach {l b s} [pb::swl $net] {
		lassign $b x0 y0 x1 y1
		if {$l eq "M3" && [string equal -nocase $s IOWIRE] && $x0 <= $flo + 1e-3 && $x1 >= $fhi - 1e-3 && $y1 <= $e + 1e-6 && $y0 >= $e - 15.0} { lappend band [list $y0 $y1] }
	}
	if {[llength $band] != 1} { return -code error "pb::aptop: $inst ($net): [llength $band] A-PRIME M3 strap(s) over the fingers, want 1" }
	lassign [lindex $band 0] b0 b1
	set rb [pb::ringside $net N $e 40.0]
	if {![llength $rb]} { return -code error "pb::aptop: $inst ($net): no M8 ring side within 40 um" }
	lassign $rb rx0 ry0 rx1 ry1
	set dir [expr {($flo + $fhi) / 2.0 < $W / 2.0 ? 1 : -1}]
	set kind [expr {($b0 >= $ry0 - 1e-6 && $b1 <= $ry1 + 1e-6) ? "stack" : ($ry1 < $b0 ? "jog" : "")}]
	if {$kind eq ""} { return -code error "pb::aptop: $inst ($net) band y\[$b0,$b1\] neither inside nor above its ring side y\[$ry0,$ry1\]" }
	return [dict create inst $inst net $net fv $fv flo $flo fhi $fhi b0 $b0 b1 $b1 ring $rb dir $dir kind $kind]
}
# plan + draw one strap-fed pad's top metal (jog nets are run first so a stack net's M8 sees their column)
proc pb::aptop_one {r} {
	variable APTOP
	set land [pb::knob PENTA_C_PADBUS_LAND 4.0] ; set clr [pb::knob PENTA_C_PADBUS_CLR 1.5] ; set minp [pb::knob PENTA_C_PADBUS_MINPIECE 2.0]
	dict with r {}
	lassign $ring rx0 ry0 rx1 ry1
	set fs [list $flo $b0 $fhi $b1]
	set sh {} ; set va {}
	if {$kind eq "stack"} {
		# M7: continuous to the ring's near end + LAND (the ring-side M7 stripe of the same net merges it); M8 the same
		# span minus other-net M8 (the other net's jog column) grown CLR, each piece stitched to the M7 by vias
		set span [expr {$dir > 0 ? [list $flo [pb::r3 [expr {max($fhi, $rx0 + $land)}]]] : [list [pb::r3 [expr {min($flo, $rx1 - $land)}]] $fhi]}]
		lassign $span a0 a1
		if {![pb::clear $net M6 $fs $clr]} { return -code error "pb::aptop: $inst ($net) M6 plate \[$fs\] not clear" }
		lappend sh [list $net M6 {*}$fs plate]
		set m7 [list $a0 $b0 $a1 $b1]
		if {![pb::clear $net M7 $m7 $clr]} { return -code error "pb::aptop: $inst ($net) M7 strap \[$m7\] not clear of other-net M7 / blocks by $clr" }
		lappend sh [list $net M7 {*}$m7 strap]
		lappend va [list $net 5 7 $fs]
		set kos {}
		foreach f [pb::foreign $net M8 [list [expr {$a0-$clr}] [expr {$b0-$clr}] [expr {$a1+$clr}] [expr {$b1+$clr}]]] {
			lassign $f fx0 fy0 fx1 fy1
			set sg [pb::knob PENTA_C_PADBUS_SGAP 0.5]
			if {$fy1 <= $b0 - $sg + 1e-6 || $fy0 >= $b1 + $sg - 1e-6} { continue }
			lappend kos [list [expr {$fx0 - $clr}] [expr {$fx1 + $clr}]]
		}
		set np 0
		foreach pc [pb::subtract $a0 $a1 $kos $minp] {
			lassign $pc p0 p1
			lappend sh [list $net M8 $p0 $b0 $p1 $b1 strap8]
			lappend va [list $net 7 8 [list $p0 $b0 $p1 $b1]]
			incr np
		}
		if {!$np} { return -code error "pb::aptop: $inst ($net): no M8 strap piece survives" }
	} else {
		# jog: M7 + M8 straps to a COLUMN, the column on M8 down to the ring side, the ring side extended on M8 to it
		foreach L {M6 M7} { if {![pb::clear $net $L $fs $clr]} { return -code error "pb::aptop: $inst ($net) $L plate \[$fs\] not clear" } }
		lappend sh [list $net M6 {*}$fs plate]
		set found {}
		for {set k 0} {$k < 3000} {incr k} {
			if {$dir > 0} { set cx0 [pb::r3 [expr {$fhi + 0.1 * $k}]] ; set cx1 [pb::r3 [expr {$cx0 + $land}]] } \
			else { set cx1 [pb::r3 [expr {$flo - 0.1 * $k}]] ; set cx0 [pb::r3 [expr {$cx1 - $land}]] }
			set st [expr {$dir > 0 ? [list $flo $b0 $cx1 $b1] : [list $cx0 $b0 $fhi $b1]}]
			set col [list $cx0 $ry0 $cx1 $b1]
			set ext [expr {$dir > 0 ? [list $cx0 $ry0 [pb::r3 [expr {max($cx1, $rx0 + $land)}]] $ry1] : [list [pb::r3 [expr {min($cx0, $rx1 - $land)}]] $ry0 $cx1 $ry1]}]
			if {[pb::clear $net M7 $st $clr] && [pb::clear $net M8 $st $clr] && [pb::clear $net M8 $col $clr] && [pb::clear $net M8 $ext $clr]} { set found [list $st $col $ext] ; break }
		}
		if {![llength $found]} { return -code error "pb::aptop: $inst ($net): no clear jog column within 300 um" }
		lassign $found st col ext
		lappend sh [list $net M7 {*}$st strap] [list $net M8 {*}$st strap8] [list $net M8 {*}$col column] [list $net M8 {*}$ext ringext]
		lappend va [list $net 5 8 $fs]
	}
	foreach s $sh {
		lassign $s n L x0 y0 x1 y1 role
		add_shape -net $n -layer $L -rect [list $x0 $y0 $x1 $y1] -shape STRIPE -status ROUTED
		lappend ::pb::SHAPES [list $inst {*}$s]
	}
	set nv 0
	foreach v $va {
		lassign $v n b t box
		for {set L $b} {$L < $t} {incr L} {
			set c0 [llength [dbGet -e [dbGet -p top.nets.name $n].sVias]]
			if {[catch {editPowerVia -add_vias 1 -nets $n -area $box -bottom_layer M$L -top_layer M[expr {$L + 1}] -orthogonal_only 0} e]} {
				return -code error "pb::aptop: editPowerVia $n M$L \[$box\]: $e"
			}
			set c1 [llength [dbGet -e [dbGet -p top.nets.name $n].sVias]]
			if {$c1 <= $c0} { return -code error "pb::aptop: $inst $n: ViaGen built no VIA$L in \[$box\]" }
			incr nv [expr {$c1 - $c0}]
		}
	}
	dict set APTOP $inst [dict create inst $inst net $net kind $kind ring $ring shapes $sh]
	pb::log [format "### UNL STATUS ### : APTOP %s %s (%s): %s ; +%d via object(s)" $inst $net $kind \
		[join [lmap s $sh {format "%s %s \[%s\]" [lindex $s 1] [lindex $s 6] [join [lrange $s 2 5] " "]}] " ; "] $nv]
	return [llength $sh]
}
# APTOP for the A-PRIME pad list {{inst net ...} ...} on a core of width W: plan + draw, jog nets first
proc pb::aptop {pglist W} {
	variable APTOP
	set APTOP {}
	set rows {}
	foreach r $pglist { lassign $r inst net ; lappend rows [pb::aptop_row $inst $net $W] }
	set ns 0
	foreach k {jog stack} { foreach r $rows { if {[dict get $r kind] eq $k} { incr ns [pb::aptop_one $r] } } }
	pb::log "### UNL STATUS ### : APTOP drawn -- $ns shape(s) for [dict size $APTOP] strap-fed pad(s)"
	return [dict size $APTOP]
}

# APTOP connectivity: every APTOP shape in one component with its net's M8 ring (flood pad -> ring)
proc pb::aptop_gate {tag} {
	variable APTOP
	set bad {} ; set det ""
	dict for {k d} $APTOP {
		set n [dict get $d net]
		set xs {} ; set ys {}
		foreach s [dict get $d shapes] { lassign $s nn L x0 y0 x1 y1 ; lappend xs $x0 $x1 ; lappend ys $y0 $y1 }
		lassign [dict get $d ring] rx0 ry0 rx1 ry1
		set win [list [expr {[tcl::mathfunc::min {*}$xs] - 3}] [expr {min([tcl::mathfunc::min {*}$ys], $ry0) - 3}] [expr {[tcl::mathfunc::max {*}$xs] + 3}] [expr {[tcl::mathfunc::max {*}$ys] + 3}]]
		lassign [pb::flood $n $win] S comp
		set ringc {}
		for {set i 0} {$i < [llength $S]} {incr i} { if {[lindex $S $i 0] == 8 && [string equal -nocase [lindex $S $i 5] RING]} { lappend ringc [lindex $comp $i] } }
		set ok 0 ; set tot 0
		foreach s [dict get $d shapes] {
			lassign $s nn L x0 y0 x1 y1
			incr tot
			for {set i 0} {$i < [llength $S]} {incr i} {
				lassign [lindex $S $i] Li a0 b0 a1 b1
				if {$Li == [pb::lnum $L] && abs($a0-$x0) < 1e-3 && abs($b0-$y0) < 1e-3 && abs($a1-$x1) < 1e-3 && abs($b1-$y1) < 1e-3 && [lindex $comp $i] in $ringc} { incr ok ; break }
			}
		}
		append det "[dict get $d inst]/$n=$ok/$tot "
		if {$ok != $tot} { lappend bad "[dict get $d inst] ($n): $ok of $tot APTOP shape(s) connected to the $n M8 ring" }
	}
	pb::log "### UNL STATUS ### : APTOP \[$tag\] -- shapes on the ring: $det"
	if {[llength $bad]} { foreach b $bad { pb::log "  APTOP \[$tag\] FAIL: $b" } ; return -code error "APTOP \[$tag\]: [llength $bad] failure(s)" }
	pb::log "### UNL RESULT ### : APTOP \[$tag\] PASS -- [dict size $APTOP] strap-fed pad(s), every top-metal strap shape on its net's M8 ring"
	return [dict size $APTOP]
}

# verify_drc one box at a time (a multi-box -area silently reports 0) -> {nbox nmark lines}
proc pb::drc {rpt {g 1.0}} {
	variable SHAPES
	set boxes {}
	foreach s $SHAPES { lassign $s inst n L x0 y0 x1 y1 ; lappend boxes [list [expr {$x0-$g}] [expr {$y0-$g}] [expr {$x1+$g}] [expr {$y1+$g}]] }
	set nm 0 ; set lines {} ; set k 0
	foreach b [lsort -unique $boxes] {
		incr k
		clearDrc
		catch {verify_drc -area $b -report $rpt.$k.rpt -limit 10000}
		foreach m [dbGet -e top.markers] {
			incr nm
			lappend lines [format "box %d \[%s\] %s %s %s %s" $k [join $b " "] [dbGet $m.subType] [dbGet $m.layer.name] [pb::box [dbGet $m.box]] [dbGet $m.message]]
		}
		clearDrc
	}
	return [list $k $nm $lines]
}
