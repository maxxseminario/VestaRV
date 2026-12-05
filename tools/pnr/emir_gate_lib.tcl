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
# (case-insensitive) ground, else power -- at vdd_v when unconnected or on VDD or VDD_SW (the tile's header-switched
# core supply: [SARDCO 2026-12-05] the per-tile DCO macro's VDD pin sits on it), at avdd_v on another supply.
proc emirg::pin_classes {pins vdd_v avdd_v} {
	set pw [dict create] ; set gn {}
	foreach pn $pins {
		lassign $pn pin net
		if {$net eq "VSS"} { set g 1 } elseif {$net eq "VDD" || $net eq "VDD_SW"} { set g 0 } else {
			set key [expr {$net ne "" ? $net : $pin}]
			set g [regexp -nocase {vss|gnd} $key]
		}
		if {$g} {
			if {[dict exists $pw $pin]} { return -code error "pin $pin is power on one master and ground on another" }
			if {$pin ni $gn} { lappend gn $pin }
			continue
		}
		if {$pin in $gn} { return -code error "pin $pin is ground on one master and power on another" }
		set v [expr {($net eq "" || $net eq "VDD" || $net eq "VDD_SW") ? $vdd_v : $avdd_v}]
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

################################################################################
# [TILEPG 2026-12-04] worst-RC pass + tile power-grid gate + chip/tile budget composition (pure pieces).
################################################################################

# The worst-RC resistance deck: "<LEF layer> <factor>" lines (comments '#').  The factors are the foundry RC-corner
# sheet-resistance ratios (corner / typical), so the file is PDK-derived and lives beside the EM decks in the
# gitignored shared dir (shared/gen_rc_scale.py writes it); the gate only parses it.  Every metal and cut layer the
# grid uses must be named, each factor must be a number > 0, and a deck that would LOWER resistance (a best corner
# passed by mistake) is refused: the pass exists to be the high-resistance bound.
proc emirg::read_rscale {txt need} {
	set d [dict create] ; set corner ""
	foreach l [split $txt \n] {
		if {[regexp {^\s*#\s*CORNER\s+(\S+)} $l -> c]} { set corner $c ; continue }
		set l [string trim [regsub {#.*$} $l ""]]
		if {$l eq ""} { continue }
		set f [regexp -all -inline {\S+} $l]
		if {[llength $f] != 2} { return -code error "bad line '$l'" }
		lassign $f lay x
		if {![string is double -strict $x] || $x <= 0.0} { return -code error "layer $lay factor '$x' is not a positive number" }
		if {$x < 1.0} { return -code error "layer $lay factor $x < 1: not a worst-resistance corner" }
		if {[dict exists $d $lay]} { return -code error "layer $lay named twice" }
		dict set d $lay $x
	}
	if {$corner eq ""} { return -code error "no '# CORNER <name>' line" }
	foreach lay $need { if {![dict exists $d $lay]} { return -code error "layer $lay has no factor" } }
	return [list $corner $d]
}

# Tile LEF text -> the supply ports the chip lands on, as source rows {name x y layer x0 y0 x1 y1} (tile frame).
# Ports = rects of PIN <net> on <layer> that sit ON the tile edge y = <edge_y> (y0 == edge_y), one per distinct
# x column; with drop_ends 1 the outermost column at each end is dropped (corner columns, where the chip ring and notch
# geometry differ from instance to instance -- on fp23d hart2 does not land VDD x 51, hart4 not x 801).  The chip gate
# re-checks, on every tile instance, that each column kept here IS contacted (emirg::uncontacted).
proc emirg::lef_edge_ports {leftxt net layer edge_y drop_ends} {
	set pin "" ; set lay "" ; set cols [dict create] ; set raw {}
	foreach l [split $leftxt \n] {
		if {[regexp {^\s*PIN\s+(\S+)} $l -> p]} { set pin $p ; continue }
		if {[regexp {^\s*END\s+(\S+)} $l -> p] && $p eq $pin} { set pin "" ; continue }
		if {[regexp {^\s*LAYER\s+(\S+)} $l -> L]} { set lay $L ; continue }
		if {$pin ne $net || $lay ne $layer} { continue }
		if {![regexp {^\s*RECT\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)} $l -> x0 y0 x1 y1]} { continue }
		if {abs($y0 - $edge_y) > 1e-6} { continue }
		lappend raw [list [expr {double($x0)}] [expr {double($x1)}]]
	}
	# one column per run of x-overlapping rects (a strap's edge port and the pin slivers that touch it are one column)
	if {1} {
		foreach r [lsort -real -index 0 $raw] {
			lassign $r x0 x1
			if {[dict size $cols] && $x0 <= [lindex [dict get $cols [lindex [dict keys $cols] end]] 1] + 1e-6} {
				set k [lindex [dict keys $cols] end] ; lassign [dict get $cols $k] a b
				dict set cols $k [list $a [expr {max($b, $x1)}]]
			} else { dict set cols [format %.3f $x0] [list $x0 $x1] }
		}
	}
	set ks [lsort -real [dict keys $cols]]
	if {$drop_ends} {
		if {[llength $ks] < 3} { return -code error "net $net has [llength $ks] edge port(s) on $layer: none left after dropping the ends" }
		set ks [lrange $ks 1 end-1]
	}
	if {![llength $ks]} { return -code error "net $net has no $layer port on the edge y = $edge_y" }
	set out {} ; set i 0
	foreach k $ks {
		lassign [dict get $cols $k] x0 x1
		set y0 $edge_y ; set yt [expr {$edge_y + 5.0}]
		lappend out [list [format "%s_T%02d" $net $i] [expr {($x0+$x1)/2.0}] [expr {($y0+$yt)/2.0}] $layer $x0 $y0 $x1 $yt]
		incr i
	}
	return $out
}

# Placement transform of a W x H master placed with <orient> and its bounding box lower-left at (llx, lly) -- the
# LEF/DEF convention (R90 = (x,y)->(-y,x), MX90 = (y,x), MY90 = (-y,-x), ...), then shifted so the box starts at llx/lly.
proc emirg::xform_pt {orient W H llx lly x y} {
	set m [dict create R0 {1 0 0 1} R90 {0 -1 1 0} R180 {-1 0 0 -1} R270 {0 1 -1 0} \
	                   MX {1 0 0 -1} MY {-1 0 0 1} MX90 {0 1 1 0} MY90 {0 -1 -1 0}]
	if {![dict exists $m $orient]} { return -code error "orientation $orient" }
	lassign [dict get $m $orient] a b c d
	set xs {} ; set ys {}
	foreach {px py} [list 0 0 $W 0 0 $H $W $H] { lappend xs [expr {$a*$px + $b*$py}] ; lappend ys [expr {$c*$px + $d*$py}] }
	set mx [tcl::mathfunc::min {*}$xs] ; set my [tcl::mathfunc::min {*}$ys]
	return [list [expr {$a*$x + $b*$y - $mx + $llx}] [expr {$c*$x + $d*$y - $my + $lly}]]
}
proc emirg::xform_rect {orient W H llx lly r} {
	lassign $r x0 y0 x1 y1
	lassign [emirg::xform_pt $orient $W $H $llx $lly $x0 $y0] a b
	lassign [emirg::xform_pt $orient $W $H $llx $lly $x1 $y1] c d
	return [list [expr {min($a,$c)}] [expr {min($b,$d)}] [expr {max($a,$c)}] [expr {max($b,$d)}]]
}
proc emirg::rect_overlaps {a b} {
	lassign $a ax0 ay0 ax1 ay1 ; lassign $b bx0 by0 bx1 by1
	return [expr {min($ax1,$bx1) - max($ax0,$bx0) > 1e-6 && min($ay1,$by1) - max($ay0,$by0) > 1e-6}]
}
# Tile source ports {name x y layer x0 y0 x1 y1} placed at (orient W H llx lly) against the chip's same-net special
# wires {layer x0 y0 x1 y1 ...} -> the port names NO chip wire of the port's layer overlaps (empty = every port lands).
proc emirg::uncontacted {ports orient W H llx lly wires} {
	set miss {}
	foreach p $ports {
		lassign $p nm x y lay x0 y0 x1 y1
		set cr [emirg::xform_rect $orient $W $H $llx $lly [list $x0 $y0 $x1 $y1]]
		set hit 0
		foreach w $wires {
			if {[lindex $w 0] ne $lay} { continue }
			if {[emirg::rect_overlaps $cr [lrange $w 1 4]]} { set hit 1 ; break }
		}
		if {!$hit} { lappend miss $nm }
	}
	return $miss
}

# VDD_SW solve sources {name I x y layer} (one per header, the solver's own per-source currents) -> header figures:
# {n nloaded imax_A drop_max_V ratio_max} with drop = I x Ron (the SS on-resistance) and ratio = I / Idsat.
proc emirg::header_stats {srcs ron idsat} {
	set n 0 ; set nl 0 ; set im 0.0
	foreach s $srcs { incr n ; set i [lindex $s 1] ; if {$i > 0.0} { incr nl } ; if {$i > $im} { set im $i } }
	if {$n == 0} { return -code error "no header sources" }
	return [list n $n nloaded $nl imax $im drop [expr {$im * $ron}] ratio [expr {$im / $idsat}]]
}

# The tile gate's result file -> dict: corner -> {VDD mV VSS mV} (the tile's worst path drop per rail, max over its
# load cases), srcs (the port rows the tile was fed at), verdict.
#   "TILE_IR <corner> VDD <mV> VSS <mV>"   "TILE_SRC <name> <x> <y> <layer> <x0> <y0> <x1> <y1>"   "VERDICT <v>"
proc emirg::read_tile_result {txt} {
	set ir [dict create] ; set srcs [dict create VDD {} VSS {}] ; set v ""
	foreach l [split $txt \n] {
		set f [regexp -all -inline {\S+} $l]
		switch -- [lindex $f 0] {
			TILE_IR {
				if {[llength $f] != 6 || [lindex $f 2] ne "VDD" || [lindex $f 4] ne "VSS"} { return -code error "bad TILE_IR line '$l'" }
				foreach x [list [lindex $f 3] [lindex $f 5]] { if {![string is double -strict $x]} { return -code error "bad TILE_IR value in '$l'" } }
				dict set ir [lindex $f 1] [list VDD [lindex $f 3] VSS [lindex $f 5]]
			}
			TILE_SRC {
				if {[llength $f] != 9} { return -code error "bad TILE_SRC line '$l'" }
				set net [regsub {_T[0-9]+$} [lindex $f 1] ""]
				dict lappend srcs $net [lrange $f 1 end]
			}
			VERDICT { set v [lindex $f 1] }
		}
	}
	if {$v eq ""} { return -code error "no VERDICT line (the tile measurement did not complete)" }
	if {![dict exists $ir nominal]} { return -code error "no nominal TILE_IR line" }
	foreach n {VDD VSS} { if {![llength [dict get $srcs $n]]} { return -code error "no TILE_SRC rows for $n" } }
	return [list ir $ir srcs $srcs verdict $v]
}

# Chip + tile composition.  chip: corner -> {VDD V VSS V} (the chip gate's own worst drops, volts); tile: the
# read_tile_result dict (mV).  Each RC corner is composed with the same corner (the die has one corner; when the tile
# file lacks a corner the chip has, the tile's worst over its corners stands in).  The chip's WORST drop anywhere
# is used, not the drop at the tile pins -- an upper bound.  -> {lines fail}
proc emirg::compose {chip tile budget} {
	set lines {} ; set fail 0
	set tir [dict get $tile ir]
	foreach net {VDD VSS} {
		set tw 0.0
		foreach c [dict keys $tir] { set tw [expr {max($tw, [dict get $tir $c $net])}] }
		foreach c [dict keys $chip] {
			set cv [expr {[dict get $chip $c $net] * 1e3}]
			set tv [expr {[dict exists $tir $c] ? [dict get $tir $c $net] : $tw}]
			set sum [expr {$cv + $tv}]
			set bad [expr {$sum > $budget * 1e3 + 1e-9}]
			if {$bad} { set fail 1 }
			lappend lines [format "COMBINED %-8s %-3s chip %7.3f mV + tile %7.3f mV = %7.3f mV (budget %.1f mV)%s" \
				$c $net $cv $tv $sum [expr {$budget*1e3}] [expr {$bad ? " OVER" : ""}]]
		}
	}
	return [list $lines $fail]
}

# report_power text -> its "Total Power:" figure in mW (the tile's own signoff number the tile gate scales its
# in-session per-instance table to, as the chip gate does for the tile's lumped load).
proc emirg::report_total_mw {rtxt} {
	set v ""
	foreach l [split $rtxt \n] { if {[regexp {^\s*Total Power:\s+(\S+)} $l -> x]} { if {$v ne ""} { return -code error "two Total Power lines" } ; set v $x } }
	if {$v eq "" || ![string is double -strict $v] || $v <= 0.0} { return -code error "no positive 'Total Power:' line" }
	return $v
}

# ---- [GLSACT 2026-12-05] vector-based activity for the tile gate (TEMIR_ACTIVITY_FILE) -------------------------------
# Activity file name -> read_activity_file -format (SAIF / TCF / VCD, a trailing .gz allowed); anything else refuses.
proc emirg::activity_format {path} {
	set f [string tolower [file tail $path]]
	regsub {\.gz$} $f "" f
	switch -- [file extension $f] {
		.saif { return SAIF }
		.tcf  { return TCF }
		.vcd  { return VCD }
	}
	return -code error "activity file '$path': cannot tell its format from the name (.saif/.tcf/.vcd, optionally .gz)"
}
# The Voltus "Activity annotation summary" block of the LAST power run in <logtxt> -> dict flop_n flop_tot net_n net_tot
# (the counts the tool printed; the gate refuses an activity file that does not cover the flops).
#   "Flop outputs : 2285/2285 = 100%"   "Total Nets : 14520/14520 = 100%"
proc emirg::activity_coverage {logtxt} {
	set i [string last "Activity annotation summary:" $logtxt]
	if {$i < 0} { return -code error "no 'Activity annotation summary' in the log (the activity file was never applied)" }
	set t [string range $logtxt $i end]
	if {![regexp {Flop outputs\s*:\s*(\d+)/(\d+)} $t -> fn ft]} { return -code error "annotation summary has no 'Flop outputs' line" }
	if {![regexp {Total Nets\s*:\s*(\d+)/(\d+)} $t -> nn nt]} { return -code error "annotation summary has no 'Total Nets' line" }
	if {$ft == 0 || $nt == 0} { return -code error "annotation summary counts zero flops or nets" }
	return [list flop_n $fn flop_tot $ft net_n $nn net_tot $nt]
}
# The load case whose DC EM gates: the vector case VEC when the gate was given an activity file, else ON (the
# vectorless signoff activity).  The other cases record their EM.  HDR gates only under TEMIR_HDR_EM_GATE=1.
proc emirg::em_gates {case cases hdr_gate} {
	if {$case eq "HDR"} { return [expr {$hdr_gate ? 1 : 0}] }
	if {"VEC" in $cases} { return [expr {$case eq "VEC"}] }
	return [expr {$case eq "ON"}]
}
# Voltus rj.avg.rpt (DC EM per resistor, sorted by I/Ilimit, threshold set by -em_threshold) -> the worst row as
# {ratio I_mA Ilimit_mA layer x1 y1 x2 y2 cuts} (cuts "-" on a wire), or {} when the report lists no resistor.
#   0.780621  1.768668e-01  2.265720e-01  VIA2  {109.2500  53.5000  109.2500  53.5000}  N/A  N/A  10000  1  N/A ...
proc emirg::em_worst_segment {rtxt} {
	set best {}
	foreach l [split $rtxt \n] {
		if {[string index [string trimleft $l] 0] in {"#" ""}} { continue }
		if {![regexp {^\s*(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+\{\s*(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s*\}\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)} $l -> r i il lay x1 y1 x2 y2 sl w va cu]} {
			return -code error "unparsed EM report row '$l'"
		}
		foreach v [list $r $i $il $x1 $y1 $x2 $y2] { if {![string is double -strict $v]} { return -code error "non-numeric field in EM report row '$l'" } }
		if {$best eq {} || $r > [lindex $best 0]} {
			set best [list $r [expr {$i * 1.0}] [expr {$il * 1.0}] $lay $x1 $y1 $x2 $y2 [expr {[string is integer -strict $cu] ? $cu : "-"}]]
		}
	}
	return $best
}
proc emirg::seg_text {s} {
	if {$s eq {}} { return "worst segment: none above the report threshold" }
	lassign $s r i il lay x1 y1 x2 y2 cu
	set at [expr {$x1 == $x2 && $y1 == $y2 ? [format "(%.2f, %.2f)" $x1 $y1] : [format "(%.2f, %.2f)-(%.2f, %.2f)" $x1 $y1 $x2 $y2]}]
	return [format "worst segment %s %s%s J/Jmax %.3f I %.4f mA limit %.4f mA" $lay $at [expr {$cu eq "-" ? "" : " cuts $cu"}] $r $i $il]
}
