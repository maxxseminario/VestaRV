################################################################################
# emir_gate_lib.tcl -- [FP23D 2026-12-03] the pure (database-free) pieces of the EMIR gate (emir_gate.tcl), so the
# offline suite emir_gate_test.tcl can exercise them under plain tclsh.  Only emirg::pad_has_finger touches the
# Innovus database.  Tracked as tools/pnr/emir_gate_lib.tcl; the flow runs a byte copy (gen/emir_gate_lib.tcl).
################################################################################
namespace eval emirg {}

# The tile's core-domain load in mW: the Total column of every rail row of a report_power summary whose voltage is
# <vdd_v> (VDD + VDD_SW on the gated tile; the analog AVDD rail is not on the core grid).
#   rail rows:  <name> <voltage> <internal> <switching> <leakage> <total> <percent>
proc emirg::tile_core_mw {rtxt vdd_v} {
	set tot 0.0 ; set n 0 ; set seen {}
	foreach l [split $rtxt \n] {
		set f [regexp -all -inline {\S+} $l]
		if {[llength $f] != 7} { continue }
		lassign $f name v pi ps pl pt pc
		set ok 1
		foreach x [list $v $pi $ps $pl $pt $pc] { if {![string is double -strict $x]} { set ok 0 } }
		if {!$ok || ![regexp {^[A-Za-z_][A-Za-z0-9_]*$} $name]} { continue }
		if {abs($v - $vdd_v) > 1e-6} { continue }
		if {$name in $seen} { return -code error "rail $name appears twice" }
		lappend seen $name
		set tot [expr {$tot + $pt}] ; incr n
	}
	if {$n == 0} { return -code error "no rail row at $vdd_v V" }
	if {$tot <= 0.0} { return -code error "rails $seen at $vdd_v V sum to $tot mW" }
	return $tot
}

# {pin net} pairs of every block instance's PG terms -> {PWR GND} for set_pg_library_mode: PWR = {pin volt ...},
# GND = {pin ...}.  Net VDD -> power at vdd_v, VSS -> ground; any other net (or none) by name: *VSS* / *GND*
# (case-insensitive) ground, else power -- at vdd_v when unconnected or on VDD, at avdd_v on another supply.
proc emirg::pin_classes {pins vdd_v avdd_v} {
	set pw [dict create] ; set gn {}
	foreach pn $pins {
		lassign $pn pin net
		if {$net eq "VSS"} { set g 1 } elseif {$net eq "VDD"} { set g 0 } else {
			set key [expr {$net ne "" ? $net : $pin}]
			set g [regexp -nocase {vss|gnd} $key]
		}
		if {$g} {
			if {[dict exists $pw $pin]} { return -code error "pin $pin is power on one master and ground on another" }
			if {$pin ni $gn} { lappend gn $pin }
			continue
		}
		if {$pin in $gn} { return -code error "pin $pin is ground on one master and power on another" }
		set v [expr {($net eq "" || $net eq "VDD") ? $vdd_v : $avdd_v}]
		if {[dict exists $pw $pin] && abs([dict get $pw $pin] - $v) > 1e-9} {
			return -code error "pin $pin is at [dict get $pw $pin] V on one master and $v V on another"
		}
		dict set pw $pin $v
	}
	set PWR {}
	foreach k [lsort [dict keys $pw]] { lappend PWR $k [dict get $pw $k] }
	return [list $PWR [lsort $gn]]
}

# era_validate result dict -> one gate line, and the fail predicate.
proc emirg::rail_line {net r budget} {
	set w [expr {[dict exists $r em_bind] ? [emirg::worst_ratio [dict get $r em_bind]] : "-"}]
	return [format "%-3s worst %7.3f mV (budget %.1f mV) avg %7.3f mV loaded %.4f mA EM_DC_violations %s worst J/Jmax %s" \
		$net [expr {[dict get $r worst]*1e3}] [expr {$budget*1e3}] [expr {[dict get $r avg]*1e3}] \
		[expr {[dict get $r loaded]*1e3}] [dict get $r em_violations] $w]
}
# era_lib's EM bind note ("... J/Jmax <min>, <avg>, <max>") -> the worst J/Jmax as printed ("-" if absent)
proc emirg::worst_ratio {note} {
	if {[regexp {J/Jmax\s+\S+,\s*\S+,\s*(\S+)} $note -> w]} { return $w }
	return "-"
}
proc emirg::rail_fails {r budget} {
	set em [dict get $r em_violations]
	if {![string is integer -strict $em]} { return -code error "EM violation count '$em' is not a number" }
	if {![dict get $r em_ok]} { return -code error "EM verdict not bound" }
	return [expr {$em > 0 || [dict get $r worst] > $budget}]
}

# srcs {{name I x y layer} ...} with names <PAD>_S<nn> -> per pad "PAD I_mA share% fingers max_finger_mA", by current.
proc emirg::pad_shares {srcs} {
	set tot 0.0 ; set pad [dict create] ; set mx [dict create] ; set nf [dict create]
	foreach s $srcs {
		lassign $s nm i
		set p [regsub {_S[0-9]+$} $nm ""]
		dict set pad $p [expr {([dict exists $pad $p] ? [dict get $pad $p] : 0.0) + $i}]
		dict set mx  $p [expr {max([dict exists $mx $p] ? [dict get $mx $p] : 0.0, $i)}]
		dict incr nf $p
		set tot [expr {$tot + $i}]
	}
	set out {}
	foreach p [dict keys $pad] { lappend out [list $p [dict get $pad $p]] }
	set lines {}
	foreach pr [lsort -real -decreasing -index 1 $out] {
		lassign $pr p i
		lappend lines [format "pad %-12s %8.4f mA %5.1f %% fingers %2d max_finger %.4f mA" $p [expr {$i*1e3}] \
			[expr {$tot > 0 ? 100.0*$i/$tot : 0.0}] [dict get $nf $p] [expr {[dict get $mx $p]*1e3}]]
	}
	return $lines
}

# Database: does pad <inst> carry M1/M2 special metal of <net> across its die-side edge, inside its footprint?
# (= era_lib's source rule; a pad without one reaches the net only through the pad-ring bus.)
proc emirg::pad_has_finger {inst net} {
	set ip [dbGet -p top.insts.name $inst -e]
	if {$ip in {"" 0x0}} { return 0 }
	set pb [dbGet $ip.box] ; if {[llength $pb] == 1} { set pb [lindex $pb 0] }
	lassign $pb px0 py0 px1 py1
	set cb [dbGet top.fPlan.coreBox] ; if {[llength $cb] == 1} { set cb [lindex $cb 0] }
	lassign $cb clx cly cux cuy
	set cx [expr {($px0+$px1)/2.0}] ; set cy [expr {($py0+$py1)/2.0}]
	if {$cx < $clx} { set side W ; set e $px1 } elseif {$cx > $cux} { set side E ; set e $px0 } \
	elseif {$cy < $cly} { set side S ; set e $py1 } elseif {$cy > $cuy} { set side N ; set e $py0 } else { return 0 }
	set np [dbGet -p top.nets.name $net]
	foreach w [dbGet -e $np.sWires] {
		if {[dbGet $w.layer.name] ni {M1 M2}} { continue }
		set b [dbGet $w.box] ; if {[llength $b] == 1} { set b [lindex $b 0] }
		lassign $b x0 y0 x1 y1
		if {$side in {W E}} {
			if {$x0 <= $e && $x1 >= $e && $y0 >= $py0 - 0.5 && $y1 <= $py1 + 0.5} { return 1 }
		} else {
			if {$y0 <= $e && $y1 >= $e && $x0 >= $px0 - 0.5 && $x1 <= $px1 + 0.5} { return 1 }
		}
	}
	return 0
}
