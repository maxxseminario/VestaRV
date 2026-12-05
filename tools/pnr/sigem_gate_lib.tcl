################################################################################
# sigem_gate_lib.tcl -- [SIGEM 2026-12-04] the pure (database-free) pieces of the signal/clock-net AC EM gate
# (sigem_gate.tcl), so the offline suite sigem_gate_test.tcl can exercise them under plain tclsh.  Only
# sigemg::ideal_explained touches the Innovus database.  Tracked as tools/pnr/sigem_gate_lib.tcl; the flow runs a byte
# copy (gen/sigem_gate_lib.tcl, md5-gated by gen/check_flow_mirrors.sh).
#
# The verifyACLimit report (Innovus 20.12, -method {avg rms peak}, -detailed true or an -em_threshold) is one block per
# net:
#   NET <name> (<n>)   Eff Freq: <GHz> [(<GHz>)]   Clock Freq: <GHz>   Type: Data|Clk|Clk*   Mode[*]: regular
#      PIN ... ; Trise ... ; header row " Irms/Limit Irms Limit Ipeak/Limit ..."
#   then one row per resistor: rmsR Irms[m] Limit pkR Ipeak[m] Limit AppR avgR Iavg[m] Limit Width Fix Cap Layer (x1 y1 x2 y2) ...
# "Mode*" = the tool found no timing arc to the driver and drove the net with an ideal 5 ps ramp (analog macro pins,
# undriven bidi ports): its current is fiction, so such nets are reported in their own class and never gate -- but
# every one must be explained by the database (sigemg::ideal_explained) or the gate is an ERROR.
################################################################################
namespace eval sigemg {
	variable METHODS {rms peak avg}
}

# A report data row -> {layer rmsR rmsLim pkR pkLim avgR avgLim} or "" (not a data row).
proc sigemg::parse_row {line} {
	set f [regexp -all -inline {\S+} $line]
	if {[llength $f] < 14} { return "" }
	if {![string is double -strict [lindex $f 0]]} { return "" }
	set lay ""
	foreach x [lrange $f 12 end] { if {[regexp {^(M[0-9]+|VIA[0-9]+|AP|RV)$} $x]} { set lay $x ; break } }
	if {$lay eq ""} { return "" }
	foreach i {0 3 7} { if {![string is double -strict [lindex $f $i]]} { return "" } }
	return [list $lay [lindex $f 0] [lindex $f 2] [lindex $f 3] [lindex $f 5] [lindex $f 7] [lindex $f 9]]
}

# A NET header line -> {name effGHz type ideal} or "".
proc sigemg::parse_net {line} {
	if {![regexp {^NET\s+(\S+)\s.*Eff Freq:\s+([0-9.eE+-]+).*Type:\s+(\S+)\s+Mode(\*?):} $line -> n f t star]} { return "" }
	return [list $n $f $t [expr {$star eq "*"}]]
}

# Parse a whole report (file path) -> dict:
#   nets <n>  fast <non-ideal nets at >= 1 MHz effective>  ideal {names}  classes {clock {...} signal {...}}  bind {<method> {<metal layer> {bound unbound}}}
# classes clock, signal (gating) and ideal (Mode*: the tool's ideal 5 ps ramp; recorded, never gating, no binding evidence)
# per class: nets, viol_nets {rms n peak n avg n}, viol_segs {...}, worst {rms r peak r avg r}, where {rms "net@layer" ...}
# A resistor violates a method when its ratio >= thr (1.0; the ratio already includes any -em_limit_scale_factor).
# clocks = names the database marks as clock nets (Type Clk* in the report counts as clock too).
proc sigemg::parse_report {path {clocks {}} {thr 1.0}} {
	variable METHODS
	set ck [dict create] ; foreach c $clocks { dict set ck $c 1 }
	set cls [dict create]
	foreach c {clock signal ideal} {
		dict set cls $c [dict create nets 0 viol_nets [dict create rms 0 peak 0 avg 0] viol_segs [dict create rms 0 peak 0 avg 0] \
			worst [dict create rms 0.0 peak 0.0 avg 0.0] where [dict create rms - peak - avg -]]
	}
	set bind [dict create rms {} peak {} avg {}]
	set ideal {} ; set nnet 0 ; set cur "" ; set curf 0.0 ; set nfast 0 ; set skip 0 ; set hit [dict create]
	set fh [open $path r]
	while {[gets $fh l] >= 0} {
		if {[string match "NET *" $l]} {
			set h [sigemg::parse_net $l]
			if {$h eq ""} { close $fh ; return -code error "unparsable NET line: $l" }
			sigemg::_close_net cls $cur $hit
			lassign $h n f t id
			incr nnet
			set hit [dict create rms 0 peak 0 avg 0]
			set skip 0 ; set curf $f
			if {$id} {
				lappend ideal $n ; set cur ideal
			} else {
				if {$f >= 0.001} { incr nfast }
				set cur [expr {([dict exists $ck $n] || [string match "Clk*" $t]) ? "clock" : "signal"}]
			}
			dict with cls $cur { incr nets }
			continue
		}
		if {$cur eq "" || $skip} { continue }
		set r [sigemg::parse_row $l]
		if {$r eq ""} { continue }
		lassign $r lay rr rl pr pl ar al
		set metal [regexp {^M[0-9]+$} $lay]
		foreach m $METHODS v [list $rr $pr $ar] lim [list $rl $pl $al] {
			# Ipeak is checked only at >= 1 MHz effective (DRM 11.3.4.4; the tool's -minPeakFreq): no binding evidence below
			if {$metal && $cur ne "ideal" && !($m eq "peak" && $curf < 0.001)} {
				set b [expr {[dict exists $bind $m $lay] ? [dict get $bind $m $lay] : {0 0}}]
				if {[string is double -strict $lim]} { lset b 0 [expr {[lindex $b 0]+1}] } else { lset b 1 [expr {[lindex $b 1]+1}] }
				dict set bind $m $lay $b
			}
			if {![string is double -strict $lim]} { continue }
			set w [dict get $cls $cur worst $m]
			if {$v > $w} { dict set cls $cur worst $m $v ; dict set cls $cur where $m "$n@$lay" }
			if {$v >= $thr} {
				dict set cls $cur viol_segs $m [expr {[dict get $cls $cur viol_segs $m]+1}]
				dict set hit $m 1
			}
		}
	}
	close $fh
	sigemg::_close_net cls $cur $hit
	return [dict create nets $nnet fast $nfast ideal $ideal classes $cls bind $bind]
}
proc sigemg::_close_net {clsvar cur hit} {
	upvar 1 $clsvar cls
	if {$cur eq ""} { return }
	foreach m {rms peak avg} {
		if {[dict get $hit $m]} { dict set cls $cur viol_nets $m [expr {[dict get $cls $cur viol_nets $m]+1}] }
	}
}

# Binding: EVERY metal layer the report shows must carry at least one numeric limit for each method -- else the deck
# did not bind for that method/layer (the tool prints N/A and ratio 0.00: a vacuous pass).  Returns {} or a list of problems.
# -> methods to require: rms and avg always; peak only when some clock/signal net runs at >= 1 MHz (the tool's
# -minPeakFreq), which the caller passes as need_peak.
proc sigemg::bind_problems {bind {need_peak 1}} {
	set bad {}
	set ms [expr {$need_peak ? {rms peak avg} : {rms avg}}]
	foreach m $ms {
		set layers [dict get $bind $m]
		if {![llength $layers]} { lappend bad "$m: no metal resistor in the report" ; continue }
		foreach {lay b} $layers {
			lassign $b ok na
			if {$ok == 0} { lappend bad "$m: layer $lay has no numeric limit on $na resistor(s) (deck did not bind)" }
		}
	}
	return $bad
}

# Verdict of one parsed report: 1 when any clock or signal resistor violates any method.
proc sigemg::fails {p} {
	foreach c {clock signal} {
		foreach m {rms peak avg} { if {[dict get $p classes $c viol_segs $m] > 0} { return 1 } }
	}
	return 0
}

# One result line per class.
proc sigemg::class_line {tj c p {thr ""}} {
	set d [dict get $p classes $c]
	set s [format "Tj %3s C %-6s nets %6d" $tj $c [dict get $d nets]]
	foreach m {rms peak avg} {
		set w [dict get $d worst $m]
		if {$thr ne "" && $w < $thr} { set ws "<$thr" } else { set ws [format %.3f $w] }
		append s [format " | %-4s viol_nets %d segs %d worst %s" $m [dict get $d viol_nets $m] [dict get $d viol_segs $m] $ws]
	}
	return $s
}

# The <report>.skipped_nets summary -> dict of its category counts (keys: total selected analyzed skipped, then the
# category label lower-cased with spaces -> _ , e.g. nets_failed_in_analysis).  Only the summary block is read.
proc sigemg::skip_summary {txt} {
	set d [dict create]
	foreach l [split $txt \n] {
		if {[regexp {^Total Nets in Design:\s+([0-9]+)} $l -> v]} { dict set d total $v ; continue }
		if {[regexp {^Total Analyzed Nets:\s+([0-9]+)} $l -> v]} { dict set d analyzed $v ; continue }
		if {[regexp {^Total Skipped Nets:\s+([0-9]+)} $l -> v]} { dict set d skipped $v ; continue }
		if {[regexp {^\s+([A-Za-z/][A-Za-z /-]*[A-Za-z]):\s+([0-9]+)\s*$} $l -> k v]} {
			dict set d [string map {" " _ / _ - _} [string tolower $k]] $v
		}
		if {[string match "EM Violation Summary*" $l]} { break }
	}
	return $d
}
# The net names listed under one "#<category>: <n>" section of the .skipped_nets file (one tab-indented name per line;
# the "equivalent" section has two columns, the first is taken).
proc sigemg::skip_section {txt cat} {
	set out {} ; set in 0
	foreach l [split $txt \n] {
		if {[string match "#*" $l]} { set in [string match "#${cat}:*" $l] ; continue }
		if {!$in} { continue }
		set f [regexp -all -inline {\S+} $l]
		if {[llength $f]} { lappend out [lindex $f 0] }
	}
	return $out
}

# Skip categories that mean the measurement itself broke (never a design property): any one non-zero is an ERROR.
proc sigemg::skip_problems {d} {
	set bad {}
	if {![dict exists $d analyzed]} { return {"no 'Total Analyzed Nets' line"} }
	foreach k {nets_failed_in_analysis nets_without_loading_capacitance_annotation nets_with_spef_back_annotation_failures_during_simulation} {
		if {![dict exists $d $k]} { lappend bad "category $k missing" } elseif {[dict get $d $k] > 0} { lappend bad "$k [dict get $d $k]" }
	}
	return $bad
}

# Copy the violating rows (a '*' marker) of the clock/signal nets of a report (ideal-ramp nets left out), each preceded by its NET header, to <out>.  Returns the row count.
proc sigemg::write_violations {rpt out} {
	set in [open $rpt r] ; set o [open $out w] ; set h "" ; set n 0 ; set id 0
	while {[gets $in l] >= 0} {
		if {[string match "NET *" $l]} { set h $l ; set id [lindex [sigemg::parse_net $l] 3] ; continue }
		if {$id || [string first "*" $l] < 0 || [sigemg::parse_row $l] eq ""} { continue }
		if {$h ne ""} { puts $o $h ; set h "" }
		puts $o $l ; incr n
	}
	close $in ; close $o
	return $n
}

# Database: an ideal-ramp net is explained when it touches a block (macro) pin or a top-level port -- the only places
# the tool legitimately lacks a timing arc to the driver.  Anything else (a std-cell-driven net the timer lost) is not.
proc sigemg::ideal_explained {net} {
	set np [dbGet -p top.nets.name $net -e]
	if {$np in {"" 0x0}} { return 0 }
	if {[llength [dbGet -e $np.terms]] > 0} { return 1 }
	foreach bc [dbGet -e $np.instTerms.inst.cell.baseClass] { if {$bc eq "block"} { return 1 } }
	return 0
}
