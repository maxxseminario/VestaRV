################################################################################
# sta_gate.tcl -- [FP23C 2026-12-03] the STANDALONE signoff STA gate of the Castalia chip_c flow.
# Tracked in the VestaRV repo as tools/pnr/sta_gate.tcl; the flow runs a byte copy (gen/sta_gate.tcl, md5-gated by
# gen/check_flow_mirrors.sh).  Driven by sta_gate.sh, which run_chip_c.sh calls after 'P&R complete'.
#
# Why a second, standalone timer: the flow's own WQ26 gate is one Innovus session's view; fp22 and fp23b each closed
# in-flow at +0.000/+0.001 ns hold and read -0.001 ns in the standalone harness on the SAVED database.  This gate is
# that harness, run by the flow on a scratch COPY of the final database in a FRESH session: restore, OCV + CPPR both,
# SI-aware delay calculation, signoff Quantus extraction (coupled), then setup and hold per analysis view.  Writes
# NOTHING into the flow tree (the copy and every report live under STA_GATE_OUT).
#   env: STA_GATE_DB   (<copy>.innovus.dat)   STA_GATE_OUT (report dir)   STA_GATE_QMAP (Quantus layer map)
#        STA_GATE_DESIGN (top cell)            STA_GATE_TAG (report prefix)
# Result: $STA_GATE_OUT/<tag>.sta_gate.txt, one line per method x view x check ("<method> <view> <check> WNS <ns>
# violating <n>"; method harness = extractRC + report_timing, flow = timeDesign -signoff),
# then "VERDICT PASS|FAIL" -- FAIL when any view has a violating setup or hold endpoint; "VERDICT ERROR <why>" when
# the measurement itself did not complete (an unmeasured cut must never read as clean).
################################################################################
set DB   $::env(STA_GATE_DB)
set OUT  $::env(STA_GATE_OUT)
set QMAP $::env(STA_GATE_QMAP)
set D    $::env(STA_GATE_DESIGN)
set TAG  $::env(STA_GATE_TAG)
file mkdir $OUT
set RES $OUT/$TAG.sta_gate.txt
proc sg {s} { puts "### STA GATE ### $s" ; flush stdout }
proc sg_err {why} { set fh [open $::RES w] ; puts $fh "VERDICT ERROR $why" ; close $fh ; sg "VERDICT ERROR $why" ; exit 2 }
if {![file readable $QMAP]} { sg_err "Quantus layer map $QMAP not readable" }
setMultiCpuUsage -localCpu 16
setCheckMode -tapeOut false
if {[catch {restoreDesign $DB $D} e]} { sg_err "restoreDesign failed: $e" }
setCheckMode -tapeOut false
set nx 0
foreach n [dbGet -e top.nets] { if {[dbGet -e $n.isPwrOrGnd] == 1} { continue } ; if {[llength [dbGet -e $n.allTerms]] == 0} { continue } ; incr nx }
sg "restored $DB : extractable nets $nx , views [all_analysis_views]"
setAnalysisMode -analysisType onChipVariation -cppr both
setDelayCalMode -SIAware true
catch {setSIMode -analysisType default -enable_glitch_report true}
setExtractRCMode -engine postRoute -effortLevel signoff -coupled true -qrcCmdType auto -qrcOutputMode rcdb -lefTechFileMap $QMAP
set t0 [clock seconds]
if {[catch {extractRC} e]} { sg_err "extractRC failed: $e" }
set lf [lindex [lsort [glob -nocomplain qrc_[pid]_*.log]] end]
set ok 0 ; set ec -1 ; set qn -1
if {$lf ne ""} {
	set fh [open $lf] ; set txt [read $fh] ; close $fh
	foreach l [split $txt \n] {
		if {[regexp {^Cadence Quantus Extraction completed successfully} $l]} { set ok 1 }
		if {[regexp {^Exit code ([0-9]+)} $l -> v]} { set ec $v }
		if {[regexp {^ *Nets: *([0-9]+)} $l -> v]} { set qn $v }
	}
}
sg "extraction [expr {[clock seconds]-$t0}] s: log $lf ok $ok exit $ec quantus_nets $qn"
if {!$ok || $ec != 0 || $qn < int(0.9*$nx)} { sg_err "signoff Quantus extraction not verified (ok $ok exit $ec nets $qn of $nx)" }
# MEASURED TWICE (fp23b, diagnostic d1): `extractRC` (this harness's method) runs Quantus at the default
# max_fracture_length 100, `timeDesign -signoff` (the flow's method) at 50, and on long, weakly driven tile-boundary
# nets the two RC networks give SI hold deltas up to 28 ps apart.  The gate reports both and FAILS on either.
proc measure {meth fh} {
	set fail 0 ; set measured 0
	foreach v [all_analysis_views] {
		foreach {chk flag} {setup -late hold -early} {
			set wns NA ; set nv 0
			if {![catch {set pc [report_timing -collection -view $v $flag -max_paths 1 -nworst 1]}]} { foreach_in_collection p $pc { set wns [get_property $p slack] } }
			if {![catch {set pc [report_timing -collection -view $v $flag -max_slack 0 -max_paths 200000 -nworst 1]}]} {
				foreach_in_collection p $pc { set s [get_property $p slack] ; if {$s ne "" && $s ne "INFINITY" && $s < 0} { incr nv } }
			}
			catch {report_timing -view $v $flag -max_paths 20 -nworst 1 -path_type full_clock -net > $::OUT/$::TAG.$meth.$v.$chk.top20.rpt}
			if {[string is double -strict $wns]} { incr measured }
			if {$nv > 0} { set fail 1 }
			set line [format "%-8s %-22s %-5s WNS %8s violating %d" $meth $v $chk $wns $nv]
			puts $fh $line ; sg $line
		}
	}
	return [list $fail $measured]
}
set fh [open $RES w]
lassign [measure harness $fh] f1 m1
if {[catch {timeDesign -signoff -outdir $OUT/$TAG.td.setup} e] || [catch {timeDesign -signoff -hold -outdir $OUT/$TAG.td.hold} e]} { close $fh ; sg_err "timeDesign -signoff failed: $e" }
lassign [measure flow $fh] f2 m2
if {$m1 == 0 || $m2 == 0} { close $fh ; sg_err "a method produced no slack (harness $m1, flow $m2)" }
set fail [expr {$f1 || $f2}]
puts $fh "VERDICT [expr {$fail ? {FAIL} : {PASS}}]"
close $fh
sg "VERDICT [expr {$fail ? {FAIL} : {PASS}}]"
exit 0
