################################################################################
# sigem_gate.tcl -- [SIGEM 2026-12-04] the signal/clock-net AC electromigration gate of the Castalia flows.
# Tracked in the VestaRV repo as tools/pnr/sigem_gate.tcl; the chip_c flow runs a byte copy (gen/sigem_gate.tcl,
# md5-gated by gen/check_flow_mirrors.sh).  Driven by sigem_gate.sh, which run_chip_c.sh calls after the EMIR gate.
#
# Why: the EMIR gate measures the power grid only.  No gate measured the current in signal and clock wires (wire
# self-heating Irms, melting Ipeak, electromigration Iavg).  This gate is that measurement, run on a COPY of a final
# database (the chip or the hart tile):
#   * signoff Quantus extraction (coupled), verified the same way as the STA gate;
#   * verifyACLimit -method {avg rms peak} -useQrcTech with the ICT-EM deck shared/em_sigem_n65_drm.ictem (written by
#     shared/gen_sigem_ict.py from the foundry DRM, gitignored: Iavg = the DC Imax rule x the DRM rating factor at Tj,
#     Irms = the self-heating rule at dT 5 C, Ipeak = Ipeak_DC/sqrt(r); reference Tj 110 C);
#   * the FAST corner (the first hold view: ff 1.1 V -40 C -- the largest currents, as the tool documents), made an
#     active setup view so verifyACLimit accepts it;
#   * clocks switch 2x per period of their SDC clock (the tool's fixed clock switching factor), data nets at
#     SIGEM_GATE_TOGGLE x their clock (default 1.0: every flop toggles every cycle -- the pessimistic ceiling);
#     nets with no SDC frequency get the tool's 1 MHz default;
#   * -avgRecovery SIGEM_GATE_RECOVERY (default 0: no credit for the reverse half of a bidirectional current).
# Classes: clock (database isClock or report Type Clk*), signal, and "ideal" (Mode*: no timing arc to the driver, the
# tool drives an ideal 5 ps ramp -- analog macro pins / undriven bidi ports; reported, never gating, and every one must
# touch a block pin or a top port or the run is an ERROR).
# VERDICT FAIL when any clock or signal resistor has Irms, Ipeak or Iavg >= its limit at the gating Tj (SIGEM_GATE_TJ,
# default 105).  VERDICT ERROR when the measurement is not trustworthy: extraction unverified, no report, a metal layer
# with no numeric limit for a method (the deck did not bind -- MEASURED: an Irms equation using the name deltaT binds to
# nothing and every ratio prints 0.00), or an unexplained ideal-ramp net.
#   env: SIGEM_GATE_DB SIGEM_GATE_OUT SIGEM_GATE_DESIGN SIGEM_GATE_TAG SIGEM_GATE_ICT (ICT-EM deck)
#        SIGEM_GATE_QMAP (Quantus layer map)
#        optional SIGEM_GATE_TJ (105) SIGEM_GATE_TJ_EXTRA ("" ; e.g. "85 110 125", recorded, never gating)
#        SIGEM_GATE_TOGGLE (1.0) SIGEM_GATE_RECOVERY (0) SIGEM_GATE_VIEW (first hold view) SIGEM_GATE_CPU (8)
#        SIGEM_GATE_LIMIT_SCALE (1.0; < 1 tightens every limit -- the negative control) SIGEM_GATE_KEEP_RPT (0)
################################################################################
set DB   $::env(SIGEM_GATE_DB)
set OUT  $::env(SIGEM_GATE_OUT)
set D    $::env(SIGEM_GATE_DESIGN)
set TAG  $::env(SIGEM_GATE_TAG)
set ICT  $::env(SIGEM_GATE_ICT)
set QMAP $::env(SIGEM_GATE_QMAP)
proc envd {n d} { expr {[info exists ::env($n)] && $::env($n) ne "" ? $::env($n) : $d} }
set TJ     [envd SIGEM_GATE_TJ 105]
set TJX    [envd SIGEM_GATE_TJ_EXTRA ""]
set TOG    [envd SIGEM_GATE_TOGGLE 1.0]
set REC    [envd SIGEM_GATE_RECOVERY 0]
set NCPU   [envd SIGEM_GATE_CPU 8]
set SCALE  [envd SIGEM_GATE_LIMIT_SCALE 1.0]
set KEEP   [envd SIGEM_GATE_KEEP_RPT 0]
file mkdir $OUT
set RES $OUT/$TAG.sigem_gate.txt
proc sg {s} { puts "### SIGEM GATE ### $s" ; flush stdout }
# the result file stays open from the header on; an ERROR is appended to it (re-opening it 'w' while the header channel
# was still buffered let the header overwrite the VERDICT line -- seen on the unbound-deck negative control)
set ::RESFH ""
proc sg_err {why} {
	if {$::RESFH ne ""} { set fh $::RESFH } else { set fh [open $::RES w] }
	puts $fh "VERDICT ERROR $why" ; close $fh ; sg "VERDICT ERROR $why" ; exit 2
}
source [file join [file dirname [file normalize [info script]]] sigem_gate_lib.tcl]
foreach f [list $ICT $QMAP] { if {![file readable $f]} { sg_err "$f not readable" } }
if {![string is double -strict $SCALE] || $SCALE <= 0 || $SCALE > 10} { sg_err "SIGEM_GATE_LIMIT_SCALE $SCALE not in (0,10]" }
if {![string is double -strict $TOG] || $TOG <= 0 || $TOG > 1} { sg_err "SIGEM_GATE_TOGGLE $TOG not in (0,1]" }
set fh [open $ICT] ; set ictt [read $fh] ; close $fh
foreach k {em_jmax_ac_rms em_jmax_ac_peak em_jmax_ac_avg jmax_factor} { if {[string first $k $ictt] < 0} { sg_err "ICT-EM deck $ICT has no $k" } }
if {[regexp {deltaT} [regsub -all -line {^#.*$} $ictt ""]]} { sg_err "ICT-EM deck $ICT uses the name deltaT, which does not bind in verifyACLimit (write the number)" }

setMultiCpuUsage -localCpu $NCPU
setCheckMode -tapeOut false
if {[catch {restoreDesign $DB $D} e]} { sg_err "restoreDesign failed: $e" }
setCheckMode -tapeOut false
set holds [all_hold_analysis_views] ; set setups [all_setup_analysis_views] ; set allv [all_analysis_views]
set VIEW [envd SIGEM_GATE_VIEW [lindex $holds 0]]
if {$VIEW ni $allv} { sg_err "view '$VIEW' not among the analysis views ($allv)" }
# verifyACLimit computes in setup mode and refuses a view that is not an active setup view
set su [concat [list $VIEW] [lsearch -all -inline -not -exact $allv $VIEW]]
set_analysis_view -setup $su -hold $holds
set clocks [dbGet -e [dbGet -p -e top.nets.isClock 1].name]
set nx 0
foreach n [dbGet -e top.nets] { if {[dbGet -e $n.isPwrOrGnd] == 1} { continue } ; if {[llength [dbGet -e $n.allTerms]] == 0} { continue } ; incr nx }
sg "restored $DB : extractable nets $nx , clock nets [llength $clocks] , view $VIEW (setup views now $su)"
if {![llength $clocks]} { sg_err "the database marks no clock net (isClock): the clock class would be empty" }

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

# one verifyACLimit at Tj -> parsed dict.  -detailed true -em_threshold 0: every resistor of every net is listed, so
# the worst ratio per class is exact and the binding of every method on every metal layer is visible.
proc run_tj {tj} {
	set rpt $::OUT/$::TAG.T$tj.rpt
	foreach f [glob -nocomplain $rpt*] { file delete -force $f }
	set_signal_em_analysis_mode -method {avg rms peak} -useQrcTech true -ict_em_models $::ICT -em_temperature $tj \
		-avgRecovery $::REC -toggle $::TOG -view $::VIEW -report $rpt -detailed true -em_threshold 0 -error 1000000000 \
		-em_limit_scale_factor [list [list avg $::SCALE] [list rms $::SCALE] [list peak $::SCALE]]
	set t0 [clock seconds]
	if {[catch {verifyACLimit} e]} { sg_err "verifyACLimit failed at Tj $tj: $e" }
	if {![file exists $rpt] || [file size $rpt] == 0} { sg_err "verifyACLimit wrote no report at Tj $tj ($rpt)" }
	if {[catch {set p [sigemg::parse_report $rpt $::clocks]} e]} { sg_err "report $rpt: $e" }
	sg "Tj $tj: verifyACLimit + parse [expr {[clock seconds]-$t0}] s, [dict get $p nets] nets, report [file size $rpt] bytes"
	if {[dict get $p nets] < int(0.5*$::nx)} { sg_err "report $rpt lists [dict get $p nets] nets of $::nx extractable" }
	set skf $rpt.skipped_nets
	if {![file readable $skf]} { sg_err "no skipped-net summary $skf at Tj $tj" }
	set fh [open $skf] ; set skt [read $fh] ; close $fh
	set sk [sigemg::skip_summary $skt]
	# "physically broken" nets escape the check: legitimate only for top-level port nets (port-to-pad abutment, no wire)
	set brk {}
	foreach n [sigemg::skip_section $skt "Physically broken nets"] {
		set np [dbGet -p top.nets.name $n -e]
		if {$np in {"" 0x0} || [llength [dbGet -e $np.terms]] == 0} { lappend brk $n }
	}
	if {[llength $brk]} { sg_err "[llength $brk] physically broken non-port net(s) skipped by verifyACLimit at Tj $tj: [lrange $brk 0 19]" }
	set spb [sigemg::skip_problems $sk]
	if {[llength $spb]} { sg_err "verifyACLimit analysis incomplete at Tj $tj: [join $spb {; }]" }
	dict set p skip $sk
	set bp [sigemg::bind_problems [dict get $p bind] [expr {[dict get $p fast] > 0}]]
	if {[llength $bp]} { sg_err "EM rules did not bind at Tj $tj: [join $bp {; }]" }
	if {!$::KEEP} {
		# keep only the violating rows (marker '*') and the NET headers they belong to; the full report is ~1 GB on the chip
		set nv [sigemg::write_violations $rpt $rpt.viol]
		sg "Tj $tj: $nv violating clock/signal row(s) kept in $rpt.viol; full reports deleted (SIGEM_GATE_KEEP_RPT=1 keeps them)"
		foreach f [glob -nocomplain $rpt $::OUT/$::TAG.T$tj.detailed.rpt $::OUT/$::TAG.T$tj.*.gif] { file delete -force $f }
	}
	return $p
}

set fh [open $RES w] ; set ::RESFH $fh
puts $fh "# sigem_gate: signal/clock AC EM (verifyACLimit avg/rms/peak, ICT-EM $ICT) on $DB"
puts $fh "# view $VIEW ; toggle $TOG (clocks 2/cycle) ; avgRecovery $REC ; limit scale $SCALE ; gating Tj $TJ C"
set p [run_tj $TJ]
set unexpl {}
foreach n [dict get $p ideal] { if {![sigemg::ideal_explained $n]} { lappend unexpl $n } }
if {[llength $unexpl]} { sg_err "[llength $unexpl] ideal-ramp net(s) touch no block pin or port (timer lost the driver?): [lrange $unexpl 0 19]" }
set fail [sigemg::fails $p]
set sk [dict get $p skip]
set l "nets analyzed [dict get $sk analyzed] of [dict get $sk total]; skipped: constant [dict get $sk constant_nets], no driver [dict get $sk nets_without_driver], no receiver [dict get $sk nets_without_receiver], physically broken [dict get $sk physically_broken_nets], assign-equivalent [dict get $sk equivalent_nets_by_verilog_assign]"
puts $fh $l ; sg $l
foreach c {clock signal} {
	set l [sigemg::class_line $TJ $c $p] ; puts $fh $l ; sg $l
	set l "  worst at: [dict get $p classes $c where]" ; puts $fh $l ; sg $l
}
set l "[sigemg::class_line $TJ ideal $p] (ideal 5 ps ramp at block pins / ports: recorded, NOT gating)"
puts $fh $l ; sg $l
set l "  ideal-ramp nets: [lrange [dict get $p ideal] 0 39][expr {[llength [dict get $p ideal]] > 40 ? { ...} : {}}]"
puts $fh $l ; sg $l
foreach t $TJX {
	if {$t == $TJ} { continue }
	set q [run_tj $t]
	foreach c {clock signal} { set l "record [sigemg::class_line $t $c $q]" ; puts $fh $l ; sg $l }
}
puts $fh "VERDICT [expr {$fail ? {FAIL} : {PASS}}]"
close $fh
sg "VERDICT [expr {$fail ? {FAIL} : {PASS}}]"
exit 0
