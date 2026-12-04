################################################################################
# setupsize_lib.tcl -- [FP23D 2026-12-04] WQ26s: the SIGNOFF-DRIVEN setup sizing ECO of the Castalia chip_c flow.
# Tracked in the VestaRV repo as tools/pnr/setupsize_lib.tcl; the flow runs a byte copy (tcl/setupsize_lib.tcl,
# md5-gated by gen/check_flow_mirrors.sh).  Offline suite: setupsize_test.tcl.
#
# Why: sym_top_fp23d closed route at signoff setup -0.060 ns (66 endpoints, the half-cycle reg2cgate/reg2reg paths
# mcu0/system0/resetn_sys_reg -> mcu0/hart0/... clock-gate enables); the WQ26e setup ECO (optDesign -postRoute -setup
# at target +0.2) raised optDesign's OWN view from +0.100 to +0.201 ns and moved signoff only to -0.031 ns, twice;
# the WQ26 slack gate then FATALed.  optDesign's timer and timeDesign -signoff disagree by >200 ps on exactly these
# paths, so an optimiser that only sees its own view cannot close them.  WQ26s works from the SIGNOFF report itself:
# every VIOLATED setup path of <rpt>/<design>_signoff_all.tarpt.gz is parsed, its data-path stages (launch flop
# excluded) ranked by cell delay, and the slowest PENTA_C_WQ26S_STAGES (3) of each path are upsized one drive step
# (same function and VT/track suffix, smallest drive >= PENTA_C_WQ26S_RATIO (1.5) x the current, never a dont_use
# master), fillers out first so ecoChangeCell legalises each cell locally.  The flow's own pass then re-routes,
# refills and re-times the geometry at signoff.
################################################################################
namespace eval ss {}
proc ss::log {s} { if {[llength [info commands logPuts]]} { logPuts $s } else { puts $s } }
proc ss::knob {name dflt} { if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) } ; return $dflt }

# A report_timing (tarpt) text -> list of violating setup paths {slack endpoint beginpoint {{pin cell delay} ...}}
# with the data path only (from the Beginpoint pin row to the Endpoint pin row; wrapped pin names joined).
proc ss::parse_tarpt {txt} {
	set paths {}
	set blocks [regexp -all -inline -indices -line {^Path [0-9]+: } $txt]
	set starts {}
	foreach b $blocks { lappend starts [lindex $b 0] }
	lappend starts [string length $txt]
	for {set k 0} {$k < [llength $starts] - 1} {incr k} {
		set blk [string range $txt [lindex $starts $k] [expr {[lindex $starts $k+1] - 1}]]
		if {![regexp {^Path [0-9]+: VIOLATED (Clock Gating )?Setup Check} $blk]} { continue }
		if {![regexp -line {^Endpoint:\s+(\S+)} $blk -> ep]} { continue }
		if {![regexp -line {^Beginpoint:\s+(\S+)} $blk -> bp]} { continue }
		if {![regexp -line {^= Slack Time\s+(-?[0-9.]+)} $blk -> slack]} { continue }
		set rows {}
		foreach l [split $blk \n] {
			if {![regexp {^\s+\|(.*)\|\s*$} $l -> body]} { continue }
			set f [lmap x [split $body |] {string trim $x}]
			if {[llength $f] < 7} { continue }
			lassign $f pin edge net cell delay arr req
			if {$pin eq "Pin" || [string match -* $pin]} { continue }
			if {$edge eq "" && $cell eq "" && $delay eq "" && [llength $rows]} {
				lset rows end 0 "[lindex $rows end 0]$pin"
				continue
			}
			if {$edge eq "" && $delay eq "" && $arr eq ""} { continue }
			lappend rows [list $pin $cell $delay]
		}
		set data {} ; set on 0
		foreach r $rows {
			lassign $r pin cell delay
			if {!$on && $pin eq $bp} { set on 1 }
			if {$on} { lappend data $r }
			if {$on && $pin eq $ep} { break }
		}
		if {![llength $data] || [lindex $data end 0] ne $ep} { continue }
		lappend paths [list $slack $ep $bp $data]
	}
	return $paths
}

# the data-path STAGES of a parsed path: {inst cell delay} for each cell output row (a row whose instance equals the
# previous row's instance), the launch instance excluded
proc ss::stages {path} {
	lassign $path slack ep bp data
	set launch [file dirname $bp]
	set out {} ; set prev ""
	foreach r $data {
		lassign $r pin cell delay
		set inst [file dirname $pin]
		if {$inst eq $prev && $inst ne $launch && [string is double -strict $delay]} { lappend out [list $inst $cell $delay] }
		set prev $inst
	}
	return $out
}

# "<FUNC>X<drive><SUFFIX>" -> {func drive suffix}; drive "0P7" -> 0.7
proc ss::split_cell {c} {
	if {![regexp {^(.+?)X([0-9]+(?:P[0-9]+)?)([A-Z]+[0-9]+TH)$} $c -> f d s]} { return {} }
	return [list $f [string map {P .} $d] $s]
}
# the upsize of <cell> among <libcells> (excluding <dontuse>): same function + suffix, the smallest drive >= ratio x
# the current one, else the next larger; "" when there is none
proc ss::upsize {cell libcells dontuse ratio} {
	set p [ss::split_cell $cell]
	if {![llength $p]} { return "" }
	lassign $p f d s
	set cand {}
	foreach c $libcells {
		if {$c in $dontuse} { continue }
		set q [ss::split_cell $c]
		if {![llength $q]} { continue }
		lassign $q f2 d2 s2
		if {$f2 ne $f || $s2 ne $s || $d2 <= $d} { continue }
		lappend cand [list $c $d2]
	}
	if {![llength $cand]} { return "" }
	set cand [lsort -real -index 1 $cand]
	foreach c $cand { if {[lindex $c 1] >= $ratio * $d - 1e-9} { return [lindex $c 0] } }
	return [lindex $cand end 0]
}
# the plan: {inst from to delay} for the slowest <n> sizeable stages of every violating path (an instance once),
# skipping sequential / clock-gate / clock-tree cells (<skippat> glob list on the master, CTS_* instances)
proc ss::plan {paths libcells dontuse n ratio mindelay skippat} {
	set seen {} ; set out {}
	foreach p $paths {
		set st [lsort -real -decreasing -index 2 [ss::stages $p]]
		set k 0
		foreach s $st {
			if {$k >= $n} { break }
			lassign $s inst cell delay
			if {$delay < $mindelay} { break }
			if {$inst in $seen} { continue }
			set skip [string match "*/CTS_*" $inst]
			foreach g $skippat { if {[string match $g $cell]} { set skip 1 } }
			if {$skip} { continue }
			set to [ss::upsize $cell $libcells $dontuse $ratio]
			if {$to eq ""} { continue }
			lappend seen $inst
			lappend out [list $inst $cell $to $delay]
			incr k
		}
	}
	return $out
}

# ---- database: read the signoff report, size, re-legalise (fillers out; the caller's pass refills and re-routes) ----
proc ss::run {rptdir design} {
	set f [file join $rptdir ${design}_signoff_all.tarpt.gz]
	if {![file readable $f]} { set f [file join $rptdir ${design}_signoff_all.tarpt] }
	if {![file readable $f]} { return -code error "WQ26s: no signoff all-group report under $rptdir" }
	if {[string match *.gz $f]} { set txt [exec gzip -dc $f] } else { set fh [open $f] ; set txt [read $fh] ; close $fh }
	set paths [ss::parse_tarpt $txt]
	set lib [dbGet -e head.libCells.name]
	set du {}
	foreach lc [dbGet -e head.libCells] { if {[dbGet -e $lc.dontUse] == 1} { lappend du [dbGet $lc.name] } }
	set pl [ss::plan $paths $lib $du [ss::knob PENTA_C_WQ26S_STAGES 3] [ss::knob PENTA_C_WQ26S_RATIO 1.5] \
		[ss::knob PENTA_C_WQ26S_MINDELAY 0.04] {DFF* SDFF* LAT* *ICG* PREICG* CKN* CK* DLY*}]
	ss::log "### UNL STATUS ### : WQ26s -- [llength $paths] violating setup path(s) in [file tail $f], [llength $pl] stage(s) to upsize"
	if {![llength $pl]} { return 0 }
	# fillers out FIRST, so each ecoChangeCell's own local legalisation finds the freed sites next to the cell (with the
	# rows 100 % full it gives up -- IMPSP-2002 -- and a later design-wide refinePlace displaced unrelated cells by up
	# to 836 um on the fp23d probe).  The caller's pass refills.
	catch {deleteFiller}
	set n 0
	foreach s $pl {
		lassign $s inst from to delay
		if {[catch {ecoChangeCell -inst $inst -cell $to} e]} { ss::log "### UNL STATUS ### : WQ26s -- $inst $from -> $to refused: $e" ; continue }
		if {[dbGet [dbGet -p top.insts.name $inst].cell.name] ne $to} { ss::log "### UNL STATUS ### : WQ26s -- $inst still $from after ecoChangeCell" ; continue }
		ss::log [format "### UNL STATUS ### : WQ26s -- %s %s -> %s (stage %.3f ns)" $inst $from $to $delay]
		incr n
	}
	return $n
}
