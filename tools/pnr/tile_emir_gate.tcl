################################################################################
# tile_emir_gate.tcl -- [TILEPG 2026-12-04] the static power-grid gate of the hardened CPU tile (hart_tile_pt).
# Tracked in the VestaRV repo as tools/pnr/tile_emir_gate.tcl; the flow runs a byte copy (gen/tile_emir_gate.tcl,
# md5-gated by gen/check_flow_mirrors.sh).  Driven by tile_emir_gate.sh, which the tile signoff runs (PHASE=emir) on
# a COPY of the tile's final database; the result file is staged next to the tile's LEF/power report and the chip
# EMIR gate (emir_gate.tcl) composes it with the chip's own drop.
#
# Why: the chip gate sees each tile as a lumped load at its pins (the tile master's PG view comes from its LEF); the
# tile's own grid -- M7/M8 straps, the PG4 M2 strap fabric, the 0.3 um M1 follow-pins and the power-gating headers --
# was not analysed on any cut after PG2/PG4.  This gate is that analysis.
#
# THE MODEL (Innovus ERA static, the same instrument as the chip gate: shared/era_lib.tcl, all of its refusals).
#   The gated rail is solved as its own net and the always-on grid sees the headers as loads:
#   1. VDD_SW: every gated-domain instance's current on its VDD pin; one ideal source per header on the header's own
#      VDD_SW follow-pin (its switched VDD pin).  The solver's per-source currents ARE the header currents.  Ideal
#      sources let the nearest header take the most -- the most unequal split the rail allows, i.e. the worst-case
#      current per header.
#   2. each header: drop = I x Ron (HEADBUF16MA10TH SS on-resistance 173.2 ohm, PG2 Spectre characterisation off the
#      vendor CDL) and I / Idsat (SS Idsat 1.92 mA) -- a header above its saturation current cannot hold the rail.
#   3. VDD: always-on instances + macros + each header's own power AND its VDD_SW current (step 1) on its VDDG pin;
#      VSS: every instance.  Sources: the tile's M7 supply ports on its chip-facing edge (y = 0), the columns the chip
#      lands on (end columns dropped; the chip gate re-checks every kept column is contacted on every instance).
#   Path to a gated cell = worst VDD drop + worst header drop + worst VDD_SW drop (sum of maxima: an upper bound).
#   Path to an always-on cell = worst VDD drop.  TILE_IR VDD = the larger; TILE_IR VSS = worst VSS drop.
# LOAD CASES (the tile's own report_power, vectorless):
#   ON   the switched rail on at the default activity (0.2: the load the chip gate gives each tile);
#   HDR  worst-case header current: sequential + input activity 1.0 (every flop toggles every cycle, the vectorless
#        ceiling; = PG2's 5x stress point), so every header carries the most it can in steady state.  HDR gates IR, the
#        path drop and I/Idsat; its DC EM is RECORDED (EM is a lifetime-average check, gated at the signoff activity of
#        case ON) unless TEMIR_HDR_EM_GATE=1.
#   VEC  [GLSACT 2026-12-05] the switching activity of a gate-level simulation of a real workload (TEMIR_ACTIVITY_FILE,
#        SAIF/TCF/VCD of ONE tile instance; TEMIR_ACTIVITY_SCOPE = that instance's path inside the file, stripped so the
#        names match the tile DB; TEMIR_ACTIVITY_SCALE = read_activity_file -scale_duration, e.g. 0.96 to bring a 24 MHz
#        simulation to the SDC's 25 MHz).  Given an activity file the gate adds case VEC (run last, defaults reset first)
#        and DC EM GATES ON VEC (both corners) instead of ON, which then records its EM: DC EM is a lifetime-average
#        check and a workload's measured activity is that average.  The file must annotate >= TEMIR_ACTIVITY_MIN_COV
#        (0.99) of the flop outputs AND of all nets, else VERDICT ERROR.  IR / path / I/Idsat still gate in every case.
# RC CORNERS: nominal (typical extraction) and rcworst (the foundry rc_worst sheet resistance applied per layer with
#   scale_what_if_resistance; deck shared/rc_scale_rc_worst.txt from shared/gen_rc_scale.py -- PDK-derived, not in
#   git).  EM DC at Tj = TEMIR_TJ (105 C) gates in every case/corner; TEMIR_TJ_EXTRA (85 110 125) recorded (ON, nominal).
# VERDICT FAIL on any EM DC violation at Tj in case ON (VEC when an activity file is given; either corner), any header above Idsat, or a tile path drop above the budget
# (PG_BUDGET_SUPPLY_NOISE_V / PG_BUDGET_GROUND_NOISE_V); the CHIP gate then gates tile + chip against the same budget.
#   env: TEMIR_DB TEMIR_OUT TEMIR_DESIGN TEMIR_TAG TEMIR_SHARED TEMIR_QRCTECH TEMIR_LEF (the tile's own LEF)
#        TEMIR_PWR_RPT (the tile's post-route report_power: the in-session per-instance table is scaled to its total)
#        optional TEMIR_VDD_V (0.9) TEMIR_AVDD_V (2.5) TEMIR_CPU (8) TEMIR_TJ (105) TEMIR_TJ_EXTRA ("")
#        TEMIR_RON (173.2) TEMIR_IDSAT (1.92e-3 A) TEMIR_HDR_ACT (1.0) TEMIR_HDR_EM_GATE (0) TEMIR_CASES ("ON HDR") TEMIR_CORNERS
#        ("nominal rcworst") TEMIR_SWNET (VDD_SW) TEMIR_HDR_CELL (HEADBUF16*)
#        negative controls only: TEMIR_NEG_RSCALE (<f>: every layer of every net x f) TEMIR_NEG_ISCALE (<f>: load x f)
#        TEMIR_EM_REPORT_THRESHOLD (0.3: EM report lists resistors above this J/Jmax; the worst segment is printed per rail)
#        vector activity: TEMIR_ACTIVITY_FILE TEMIR_ACTIVITY_SCOPE ("") TEMIR_ACTIVITY_SCALE (1.0) TEMIR_ACTIVITY_MIN_COV (0.99)
################################################################################
set DB     $::env(TEMIR_DB)
set OUT    $::env(TEMIR_OUT)
set D      $::env(TEMIR_DESIGN)
set TAG    $::env(TEMIR_TAG)
set SHARED $::env(TEMIR_SHARED)
set QRCT   $::env(TEMIR_QRCTECH)
set TLEF   $::env(TEMIR_LEF)
set TRPT   $::env(TEMIR_PWR_RPT)
proc envd {k d} { expr {[info exists ::env($k)] && $::env($k) ne "" ? $::env($k) : $d} }
set VDD_V  [envd TEMIR_VDD_V 0.9]
set AVDD_V [envd TEMIR_AVDD_V 2.5]
set NCPU   [envd TEMIR_CPU 8]
set TJ     [envd TEMIR_TJ 105]
set TJX    [envd TEMIR_TJ_EXTRA ""]
set RON    [envd TEMIR_RON 173.2]
set IDSAT  [envd TEMIR_IDSAT 1.92e-3]
set HACT   [envd TEMIR_HDR_ACT 1.0]
set HEMG   [envd TEMIR_HDR_EM_GATE 0]
set CASES  [envd TEMIR_CASES "ON HDR"]
set CORNERS [envd TEMIR_CORNERS "nominal rcworst"]
set SW     [envd TEMIR_SWNET VDD_SW]
if {[lindex $CASES 0] ne "ON"} { puts "TEMIR_CASES must start with ON (its load sets the scale to the signoff report)" ; exit 2 }
set HCELL  [envd TEMIR_HDR_CELL HEADBUF16*]
set NEG_R  [envd TEMIR_NEG_RSCALE ""]
set NEG_I  [envd TEMIR_NEG_ISCALE ""]
set EMRPT  [envd TEMIR_EM_REPORT_THRESHOLD 0.3]
file mkdir $OUT
set RES $OUT/$TAG.tile_emir.txt
proc eg {s} { puts "### TILE EMIR ### $s" ; flush stdout }
# names are compared bare: dbGet returns a bus-bracket name as a one-element list ({tile/x_reg[1]}), the power table does not
proc nn {s} { if {[string index $s 0] eq "\{" && [string index $s end] eq "\}"} { set s [string range $s 1 end-1] } ; string map {\\ ""} $s }
proc eg_err {why} { set fh [open $::RES w] ; puts $fh "VERDICT ERROR $why" ; close $fh ; eg "VERDICT ERROR $why" ; exit 2 }
source [file join [file dirname [file normalize [info script]]] emir_gate_lib.tcl]
foreach f [list $SHARED/constants.tcl $SHARED/era_lib.tcl $QRCT $TLEF $TRPT] { if {![file readable $f]} { eg_err "$f not readable" } }
source $SHARED/constants.tcl
source $SHARED/era_lib.tcl
set AFILE  [envd TEMIR_ACTIVITY_FILE ""]
set ASCOPE [envd TEMIR_ACTIVITY_SCOPE ""]
set ASCALE [envd TEMIR_ACTIVITY_SCALE 1.0]
set AMINC  [envd TEMIR_ACTIVITY_MIN_COV 0.99]
set ACOV   ""
if {$AFILE ne ""} {
	if {![file readable $AFILE]} { eg_err "activity file $AFILE not readable" }
	set AFILE [file normalize $AFILE]
	if {[catch {set AFMT [emirg::activity_format $AFILE]} e]} { eg_err $e }
	if {![string is double -strict $ASCALE] || $ASCALE <= 0.0} { eg_err "TEMIR_ACTIVITY_SCALE '$ASCALE' is not a positive number" }
	if {![string is double -strict $AMINC] || $AMINC <= 0.0 || $AMINC > 1.0} { eg_err "TEMIR_ACTIVITY_MIN_COV '$AMINC' is not in (0, 1]" }
	if {"VEC" ni $CASES} { lappend CASES VEC }
	eg "activity file $AFILE ($AFMT, scope '$ASCOPE', scale_duration $ASCALE): case VEC added, DC EM gates on VEC"
} elseif {"VEC" in $CASES} { eg_err "case VEC needs TEMIR_ACTIVITY_FILE" }
proc eg_deck {tj} {
	set d [file join $::SHARED em_models_tsmc65_dc_T$tj.txt]
	if {![file readable $d]} { eg_err "EM deck for Tj $tj C missing: $d (python3 shared/gen_em_models.py $d $tj)" }
	set fh [open $d] ; set t [read $fh] ; close $fh
	if {![regexp "JUNCTION TEMPERATURE Tj = $tj C" $t]} { eg_err "$d is not labelled Tj = $tj C" }
	return $d
}
set DECK [eg_deck $TJ]
foreach t $TJX { eg_deck $t }
set RSC {}
if {"rcworst" in $CORNERS} {
	set rf [file join $SHARED rc_scale_rc_worst.txt]
	if {![file readable $rf]} { eg_err "worst-RC deck missing: $rf (python3 shared/gen_rc_scale.py $rf rc_worst)" }
	set fh [open $rf] ; set t [read $fh] ; close $fh
	if {[catch {lassign [emirg::read_rscale $t {M1 M2 M3 M4 M5 M6 M7 M8 VIA1 VIA2 VIA3 VIA4 VIA5 VIA6 VIA7}] rcn RSC} e]} { eg_err "$rf: $e" }
	if {$rcn ne "rc_worst"} { eg_err "$rf is corner $rcn, not rc_worst" }
	eg "worst-RC deck $rf: $RSC"
}
set fh [open $TRPT] ; set t [read $fh] ; close $fh
if {[catch {set RPT_MW [emirg::report_total_mw $t]} e]} { eg_err "tile power report $TRPT: $e" }
eg "tile signoff power (all rails) $RPT_MW mW from $TRPT"
# ---- the chip-facing supply ports (sources), from the tile's own LEF -------------------------------------------
set fh [open $TLEF] ; set ltxt [read $fh] ; close $fh
set PORTS [dict create]
foreach n {VDD VSS} {
	if {[catch {dict set PORTS $n [emirg::lef_edge_ports $ltxt $n M7 0.0 1]} e]} { eg_err "tile LEF $TLEF: $e" }
	eg "sources $n: [llength [dict get $PORTS $n]] M7 edge ports at x [join [lmap p [dict get $PORTS $n] {format %.1f [lindex $p 1]}] { }]"
}

setMultiCpuUsage -localCpu $NCPU
setCheckMode -tapeOut false
if {[catch {restoreDesign $DB $D} e]} { eg_err "restoreDesign failed: $e" }
setCheckMode -tapeOut false
foreach n [list VDD VSS $SW] { if {[dbGet -p top.nets.name $n -e] in {"" 0x0}} { eg_err "no net $n" } }

# ---- macro power-grid views (the same build as the chip gate) ------------------------------------------------------
set PGV $OUT/pgv
file mkdir $PGV/tech $PGV/macros
set masters [lsort -unique [dbGet -e [dbGet -p2 top.insts.cell.baseClass block].cell.name]]
set pins {}
foreach ip [dbGet -p2 top.insts.cell.baseClass block] {
	foreach t [dbGet -e $ip.pgInstTerms] { lappend pins [list [dbGet $t.name] [dbGet -e $t.net.name]] }
}
lassign [emirg::pin_classes $pins $VDD_V $AVDD_V] PWR GND
eg "PG views for [llength $masters] block master(s): $masters ; power pins $PWR ; ground pins $GND"
set cl [open $OUT/cell_list_macros.txt w] ; foreach m $masters { puts $cl $m } ; close $cl
if {[catch {
	set_pg_library_mode -celltype techonly -extraction_tech_file $QRCT -power_pins [list VDD $VDD_V] -ground_pins VSS -temperature 25
	generate_pg_library -output $PGV/tech -library_prefix temirtech
	if {[llength $masters]} {
		set_pg_library_mode -celltype macros -extraction_tech_file $QRCT -cell_list_file $OUT/cell_list_macros.txt \
			-power_pins $PWR -ground_pins $GND -temperature 25 -current_distribution propagation
		generate_pg_library -output $PGV/macros -library_prefix temirmacro
	}
} e]} { eg_err "generate_pg_library failed: $e" }
set cls [lsort [glob -nocomplain $PGV/tech/*.cl]]
set ncl [llength $cls]
foreach c [lsort [glob -nocomplain $PGV/macros/*.cl]] { lappend cls $c }
if {$ncl != 1 || [llength $cls] != $ncl + [llength $masters]} { eg_err "PG views: [expr {[llength $cls]-$ncl}] macro view(s) for [llength $masters] master(s), $ncl tech view(s)" }
set WORK $OUT/work ; file mkdir $WORK
# -em_threshold: the rj.avg.rpt lists every resistor above this fraction of its limit (tool default 0.9), so the worst
# segment's location is on record even when it passes; reporting only, the violation count is the tool's own (> 1.0)
proc eg_mode {deck tj args} {
	set_rail_analysis_mode {*}$args -method era_static -accuracy hd -em_models $deck -em_temperature $tj \
		-em_threshold $::EMRPT -em_report_line_threshold 400 \
		-temp_directory_name $::WORK/tmp -work_directory_name $::WORK/wk -power_grid_library $::cls
}
# Per-layer resistance factors for one solve: the rc_worst deck (corner rcworst) times the negative-control factor.
# One scale_what_if_resistance per layer with the PRODUCT -- a later "-layer all" call REPLACES the per-layer factors
# instead of multiplying them (measured: rcworst x NEG 4 solved as plain x 4).
proc eg_scale {net corner} {
	catch {scale_what_if_resistance -reset}
	set neg [expr {$::NEG_R ne "" ? $::NEG_R : 1.0}]
	foreach L {M1 M2 M3 M4 M5 M6 M7 M8 VIA1 VIA2 VIA3 VIA4 VIA5 VIA6 VIA7} {
		set f [expr {($corner eq "rcworst" ? [dict get $::RSC $L] : 1.0) * $neg}]
		if {$f != 1.0} { scale_what_if_resistance -net $net -global -layer $L -scale $f -auto_scale_adjacent_via_layers false }
	}
	if {$::NEG_R ne ""} { eg "NEGATIVE CONTROL: $net resistance x $::NEG_R (on top of corner $corner)" }
}

# ---- instance classes: gated (a PG pin on the switched net), header, always-on ------------------------------------
array set ::ERA_PINMAP {}
set ::ERA_PINALIAS(VDD) {VDD} ; set ::ERA_PINALIAS(VSS) {VSS} ; set ::ERA_PINALIAS($SW) {}
foreach ip [dbGet -p2 top.insts.cell.baseClass block] {
	set c [dbGet $ip.cell.name] ; set tied [dict create]
	foreach t [dbGet -e $ip.pgInstTerms] { dict set tied [dbGet $t.name] [dbGet -e $t.net.name] }
	foreach p [dbGet -e $ip.cell.pgTerms.name] {
		if {![dict exists $tied $p]} { continue }
		set n [dict get $tied $p]
		if {$n ni {VDD VSS} || [info exists ::EG_BOUND($n,$c)]} { continue }
		set ::EG_BOUND($n,$c) $p
		if {$p ne $n} { set ::ERA_PINMAP($n,$c) $p ; if {$p ni $::ERA_PINALIAS($n)} { lappend ::ERA_PINALIAS($n) $p } }
	}
}
set GATED [dict create] ; set HDRS {}
foreach ip [dbGet -p2 top.insts.cell.name $HCELL] { lappend HDRS [nn [dbGet $ip.name]] }
set HDRSET [dict create] ; foreach h $HDRS { dict set HDRSET $h 1 }
if {![llength $HDRS]} { eg_err "no $HCELL header instance in $D" }
foreach ip [lsort -unique [dbGet -e -p3 top.insts.pgInstTerms.net.name $SW]] {
	set nm [nn [dbGet $ip.name]]
	if {[dict exists $HDRSET $nm]} { continue }
	foreach t [dbGet $ip.pgInstTerms] { if {[dbGet -e $t.net.name] eq $SW} { dict set GATED $nm [dbGet $t.name] ; break } }
}
foreach p [lsort -unique [dict values $GATED]] { lappend ::ERA_PINALIAS($SW) $p }
lappend ::ERA_PINALIAS(VDD) VDDG
eg "classes: [dict size $GATED] gated instance(s) on $SW (pins $::ERA_PINALIAS($SW)), [llength $HDRS] header(s) $HCELL, pin binding [array get ::ERA_PINMAP]"
if {[dict size $GATED] == 0} { eg_err "no instance has a PG pin on $SW" }

# ---- header sources on the switched rail: x centre, y on the header's VDD (switched) follow-pin --------------------
set srcSW $OUT/vsrc_$SW.txt
set fh [open $srcSW w] ; puts $fh "* one ideal source per header on its switched VDD follow-pin (x centre, rail y)"
set seen [dict create]
foreach h $HDRS {
	set ip [dbGet -p top.insts.name $h]
	set b [dbGet $ip.box] ; if {[llength $b] == 1} { set b [lindex $b 0] }
	lassign $b x0 y0 x1 y1
	set o [dbGet $ip.orient]
	# HEADBUF16MA10TH: VDD (switched) is the top rail in R0/MY, the bottom one in MX/R180
	set y [expr {$o in {R0 MY} ? $y1 : $y0}]
	set k [format %.3f,%.3f [expr {($x0+$x1)/2.0}] $y]
	if {[dict exists $seen $k]} { eg_err "two headers share the source point $k" }
	dict set seen $k $h
	puts $fh [format "%s %.3f %.3f M1" $h [expr {($x0+$x1)/2.0}] $y]
}
close $fh
set srcF [dict create]
foreach n {VDD VSS} {
	set f $OUT/vsrc_$n.txt ; dict set srcF $n $f
	set fh [open $f w] ; puts $fh "* tile chip-facing M7 supply ports (tile_emir_gate)"
	foreach p [dict get $PORTS $n] { lassign $p nm x y lay ; puts $fh [format "%s %.3f %.3f %s" $nm $x $y $lay] }
	close $fh
}

# ---- current files --------------------------------------------------------------------------------------------------
proc wcur {file net rows} {
	set fh [open $file w] ; puts $fh "* per-instance static current on $net (tile_emir_gate)"
	set tot 0.0 ; set n 0
	foreach r $rows { lassign $r nm i pin ; puts $fh [format "%s %.6e %s" $nm $i $pin] ; set tot [expr {$tot + $i}] ; incr n }
	close $fh
	return [list $n $tot]
}
proc era_assert_current_net {tag file net} {
	set fh [open $file r] ; set n 0 ; set bad 0 ; set tot 0.0
	while {[gets $fh ln] >= 0} {
		set t [string trimleft $ln]
		if {$t eq "" || [string index $t 0] eq "*"} { continue }
		set f [regexp -all -inline {\S+} $ln]
		if {[llength $f] != 3} { close $fh ; era_fatal $tag "bad row in $file: $ln" }
		set tot [expr {$tot + [lindex $f 1]}]
		if {[lsearch -exact $::ERA_PINALIAS($net) [lindex $f 2]] < 0} { incr bad }
		incr n
	}
	close $fh
	if {$n == 0} { era_fatal $tag "current file $file has no rows" }
	if {$bad > 0} { era_fatal $tag "NET BINDING VIOLATION: $bad rows of $file not on a $net pin ($::ERA_PINALIAS($net))" }
	return [list $n $tot]
}
set T TEMIR
set out_lines {} ; set fail 0 ; set TIR [dict create]
set_pg_nets -net VDD -voltage $VDD_V -threshold [expr {$VDD_V - $PG_BUDGET_SUPPLY_NOISE_V}]
set_pg_nets -net $SW -voltage $VDD_V -threshold [expr {$VDD_V - $PG_BUDGET_SUPPLY_NOISE_V}]
set_pg_nets -net VSS -voltage 0.0 -threshold $PG_BUDGET_GROUND_NOISE_V
proc solve {case corner net cur src np volt budget tj} {
	set dir $::OUT/${case}_${corner}_${net}[expr {$tj != $::TJ ? "_Tj$tj" : ""}]
	# rcworst = rc_worst geometry AND the metal at the junction temperature (-temperature Tj); nominal = typical, 25 C
	if {$corner eq "rcworst"} { eg_mode [eg_deck $tj] $tj -temperature $tj } else { eg_mode [eg_deck $tj] $tj }
	eg_scale $net $corner
	era_solve $::T $net $cur $src $dir $volt
	lassign [era_assert_current_net $::T $cur $net] nr tot
	set r [era_validate $::T $net $dir $volt $tot $np $budget 1]
	# the worst DC EM resistor and where it is (Voltus rj.avg.rpt, sorted, threshold TEMIR_EM_REPORT_THRESHOLD)
	set rj [lindex [glob -nocomplain $dir/*/Reports/$net/$net.rj.avg.rpt] 0]
	set seg "worst segment: no EM report"
	if {$rj ne ""} {
		set fh [open $rj] ; set t [read $fh] ; close $fh
		if {[catch {set seg [emirg::seg_text [emirg::em_worst_segment $t]]} e]} { set seg "worst segment: $e" }
	}
	dict set r seg $seg
	return $r
}
set ISC [expr {$NEG_I ne "" ? $NEG_I : 1.0}]
if {$NEG_I ne ""} { eg "NEGATIVE CONTROL: every load current x $NEG_I" }
foreach case $CASES {
	if {$case eq "HDR"} {
		set_default_switching_activity -seq_activity $HACT -input_activity $HACT
		eg "case HDR: sequential + input activity $HACT"
	} elseif {$case eq "VEC"} {
		# defaults back to the tool's (HDR raised them), then the file; report_power applies it and prints the
		# annotation summary, which is read back from the log and gated on
		set_default_switching_activity -reset
		set cmd [list read_activity_file -reset -format $AFMT]
		if {$ASCOPE ne ""} { lappend cmd -scope $ASCOPE }
		if {$ASCALE != 1.0} { lappend cmd -scale_duration $ASCALE }
		lappend cmd $AFILE
		if {[catch $cmd e]} { eg_err "read_activity_file failed: $e" }
		eg "case VEC: $cmd"
		era_log_mark
	} elseif {$case ne "ON"} { eg_err "unknown case $case" }
	set vs [era_power_table $T $OUT/$case]
	if {$case eq "VEC"} {
		if {[catch {set cv [emirg::activity_coverage [era_log_since_mark "Total Nets"]]} e]} { eg_err "activity file $AFILE: $e" }
		set fc [expr {double([dict get $cv flop_n]) / [dict get $cv flop_tot]}]
		set nc [expr {double([dict get $cv net_n]) / [dict get $cv net_tot]}]
		set ACOV [format "flops %d/%d (%.2f%%) nets %d/%d (%.2f%%)" [dict get $cv flop_n] [dict get $cv flop_tot] [expr {$fc*100}] \
			[dict get $cv net_n] [dict get $cv net_tot] [expr {$nc*100}]]
		eg "case VEC annotation: $ACOV"
		lappend out_lines "VEC activity $AFILE scope '$ASCOPE' scale_duration $ASCALE annotation $ACOV"
		if {$fc < $AMINC || $nc < $AMINC} { eg_err "activity file $AFILE annotates $ACOV, below TEMIR_ACTIVITY_MIN_COV $AMINC (wrong scope or not this tile's netlist)" }
	}
	array unset P ; array set P [era_parse_power $T $vs "" 0.0]
	# the in-session table is scaled to the tile's own signoff report (the number the chip gate loads each tile with);
	# the HDR case keeps the ON factor, so its rise over ON is the activity's alone
	if {$case eq "ON"} {
		set KSC [expr {$RPT_MW / $P(sum_mW)}]
		if {$KSC < 0.5 || $KSC > 2.0} { eg_err [format "in-session report_power %.4f mW vs the signoff report %.4f mW: not the same tile" $P(sum_mW) $RPT_MW] }
	}
	eg [format "case %s: in-session report_power %.4f mW over %d instances, x %.4f (signoff report %.4f mW / ON in-session) -> %.4f mW" \
		$case $P(sum_mW) $P(nrows) $KSC $RPT_MW [expr {$P(sum_mW)*$KSC}]]
	lappend out_lines [format "%s load %.4f mW (in-session %.4f mW x %.4f)" $case [expr {$P(sum_mW)*$KSC}] $P(sum_mW) $KSC]
	set rSW {} ; set rV {} ; set rS {} ; set hown [dict create]
	foreach r $P(rows) {
		lassign $r nm p cell
		set nm [nn $nm]
		set i [expr {$p * 1e-3 / $VDD_V * $ISC * $KSC}]
		set vpin [expr {[info exists ::ERA_PINMAP(VDD,$cell)] ? $::ERA_PINMAP(VDD,$cell) : "VDD"}]
		set spin [expr {[info exists ::ERA_PINMAP(VSS,$cell)] ? $::ERA_PINMAP(VSS,$cell) : "VSS"}]
		if {[dict exists $HDRSET $nm]} { dict set hown $nm $i } \
		elseif {[dict exists $GATED $nm]} { lappend rSW [list $nm $i [dict get $GATED $nm]] } \
		else { lappend rV [list $nm $i $vpin] }
		lappend rS [list $nm $i $spin]
	}
	foreach corner $CORNERS {
		set k ${case}_$corner
		lassign [wcur $OUT/cur_${k}_$SW.txt $SW $rSW] nsw isw
		set rsw [solve $case $corner $SW $OUT/cur_${k}_$SW.txt $srcSW [llength $HDRS] $VDD_V $PG_BUDGET_SUPPLY_NOISE_V $TJ]
		set hs [emirg::header_stats [dict get $rsw srcs] $RON $IDSAT]
		# the VDD load: always-on rows + every header's own power and its measured VDD_SW current at VDDG
		set hI [dict create] ; foreach s [dict get $rsw srcs] { dict set hI [lindex $s 0] [lindex $s 1] }
		set rows $rV
		foreach h $HDRS {
			set i [expr {([dict exists $hown $h] ? [dict get $hown $h] : 0.0) + ([dict exists $hI $h] ? [dict get $hI $h] : 0.0)}]
			if {$i > 0.0} { lappend rows [list $h $i VDDG] }
		}
		set missing [expr {[llength $HDRS] - [dict size $hI]}]
		if {$missing} { eg_err "$missing header source(s) carry no reported current in the $SW solve" }
		wcur $OUT/cur_${k}_VDD.txt VDD $rows
		wcur $OUT/cur_${k}_VSS.txt VSS $rS
		set rvd [solve $case $corner VDD $OUT/cur_${k}_VDD.txt [dict get $srcF VDD] [llength [dict get $PORTS VDD]] $VDD_V $PG_BUDGET_SUPPLY_NOISE_V $TJ]
		set rvs [solve $case $corner VSS $OUT/cur_${k}_VSS.txt [dict get $srcF VSS] [llength [dict get $PORTS VSS]] 0.0 $PG_BUDGET_GROUND_NOISE_V $TJ]
		set path [expr {[dict get $rvd worst] + [dict get $hs drop] + [dict get $rsw worst]}]
		set vddw [expr {max($path, [dict get $rvd worst])}]
		foreach {net r budget} [list VDD $rvd $PG_BUDGET_SUPPLY_NOISE_V $SW $rsw $PG_BUDGET_SUPPLY_NOISE_V VSS $rvs $PG_BUDGET_GROUND_NOISE_V] {
			set l "$k [emirg::rail_line $net $r $budget]" ; lappend out_lines $l ; eg $l
			set l "$k $net [dict get $r seg]" ; lappend out_lines $l ; eg $l
			# DC EM is a lifetime (average-current) check: it gates at the signoff activity (case ON); the HDR stress
			# case records it (TEMIR_HDR_EM_GATE=1 makes it gate too)
			if {[dict get $r em_violations] > 0} {
				if {[emirg::em_gates $case $CASES $HEMG]} { set fail 1 } else {
					set why [expr {$case eq "HDR" ? "HDR activity $HACT is a stress point, not the signoff activity" : "case $case is not the EM case (VEC, the measured workload activity, gates)"}]
					set l "$k $net EM record only ($why): [dict get $r em_violations] segment(s) over at Tj $TJ"
					lappend out_lines $l ; eg $l
				}
			}
		}
		set l [format "%s headers %d (loaded %d) max I %.4f mA drop %.3f mV (Ron %.1f ohm) I/Idsat %.3f (Idsat %.3f mA)" $k \
			[dict get $hs n] [dict get $hs nloaded] [expr {[dict get $hs imax]*1e3}] [expr {[dict get $hs drop]*1e3}] $RON \
			[dict get $hs ratio] [expr {$IDSAT*1e3}]]
		lappend out_lines $l ; eg $l
		if {[dict get $hs ratio] > 1.0} { set fail 1 }
		set l [format "%s path VDD->header->%s %.3f mV = VDD %.3f + header %.3f + %s %.3f ; VSS %.3f mV" $k $SW [expr {$path*1e3}] \
			[expr {[dict get $rvd worst]*1e3}] [expr {[dict get $hs drop]*1e3}] $SW [expr {[dict get $rsw worst]*1e3}] [expr {[dict get $rvs worst]*1e3}]]
		lappend out_lines $l ; eg $l
		if {$vddw > $PG_BUDGET_SUPPLY_NOISE_V || [dict get $rvs worst] > $PG_BUDGET_GROUND_NOISE_V} { set fail 1 }
		foreach {net v} [list VDD $vddw VSS [dict get $rvs worst]] {
			set o [expr {[dict exists $TIR $corner $net] ? [dict get $TIR $corner $net] : 0.0}]
			dict set TIR $corner $net [expr {max($o, $v*1e3)}]
		}
		# the record at other junction temperatures (ON, nominal only; never gating)
		if {$case in {ON VEC} && $corner eq "nominal"} {
			foreach t $TJX {
				foreach {net cur src np volt budget} [list $SW $OUT/cur_${k}_$SW.txt $srcSW [llength $HDRS] $VDD_V $PG_BUDGET_SUPPLY_NOISE_V \
					VDD $OUT/cur_${k}_VDD.txt [dict get $srcF VDD] [llength [dict get $PORTS VDD]] $VDD_V $PG_BUDGET_SUPPLY_NOISE_V \
					VSS $OUT/cur_${k}_VSS.txt [dict get $srcF VSS] [llength [dict get $PORTS VSS]] 0.0 $PG_BUDGET_GROUND_NOISE_V] {
					set r [solve $case $corner $net $cur $src $np $volt $budget $t]
					set l [format "record %sTj %3s C %-6s EM_DC_violations %s worst J/Jmax %s" [expr {$case eq "ON" ? "" : "$case "}] $t $net [dict get $r em_violations] [emirg::worst_ratio [dict get $r em_bind]]]
					lappend out_lines $l ; eg $l
					if {$net eq "VDD"} { set l "record [expr {$case eq "ON" ? "" : "$case "}]Tj [format %3s $t] C VDD    [dict get $r seg]" ; lappend out_lines $l ; eg $l }
				}
			}
		}
	}
}
set fh [open $RES w]
puts $fh "# tile_emir_gate (static, DC EM at Tj $TJ C) on $DB ; cases $CASES ; corners $CORNERS ; Ron $RON ohm Idsat [expr {$IDSAT*1e3}] mA"
if {$AFILE ne ""} { puts $fh "# activity $AFILE ($AFMT) scope '$ASCOPE' scale_duration $ASCALE ; annotation $ACOV ; DC EM gates on case VEC" }
if {$NEG_R ne "" || $NEG_I ne ""} { puts $fh "# NEGATIVE CONTROL: rscale '$NEG_R' iscale '$NEG_I'" }
foreach l $out_lines { puts $fh $l }
foreach c [dict keys $TIR] { puts $fh [format "TILE_IR %s VDD %.3f VSS %.3f" $c [dict get $TIR $c VDD] [dict get $TIR $c VSS]] }
foreach n {VDD VSS} { foreach p [dict get $PORTS $n] { puts $fh "TILE_SRC [join $p { }]" } }
puts $fh "VERDICT [expr {$fail ? {FAIL} : {PASS}}]"
close $fh
eg "VERDICT [expr {$fail ? {FAIL} : {PASS}}]"
exit 0
