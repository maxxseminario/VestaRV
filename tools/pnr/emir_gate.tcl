################################################################################
# emir_gate.tcl -- [FP23D 2026-12-03] the static EMIR gate of the Castalia chip_c flow.
# Tracked in the VestaRV repo as tools/pnr/emir_gate.tcl; the flow runs a byte copy (gen/emir_gate.tcl, md5-gated by
# gen/check_flow_mirrors.sh).  Driven by emir_gate.sh, which run_chip_c.sh calls after the standalone STA gate.
#
# Why: fp23c passed every gate the flow had (DRC, LVS, STA) and still failed DC EM at average activity in the core-side
# hookup of the south supply pad pair (Innovus ERA static, 26 VDD / 7 VSS segments over the LEF DC limit, worst 2.58x).
# Nothing in the flow measured it.  This gate is that measurement, run by the flow on a COPY of the final database:
#   * early rail analysis (set_rail_analysis_mode -method era_static -accuracy hd) with the -em_models DC deck written
#     AT the junction temperature of record, Tj = 105 C (owner 2026-12-04): shared/em_models_tsmc65_dc_T<Tj>.txt =
#     the foundry DRM DC limits (defined at 110 C, = the LEF tables) x the DRM rating factor at Tj (1.434 at 105 C),
#     run with -em_temperature Tj; the same instrument as innovus/common/shared/era_lib.tcl;
#   * macro power-grid views generated in the same session (techonly + every block master), so tile/SRAM/ROM/analog
#     current is injected at their PG pins;
#   * CASE A only: per-instance average power from report_power (the tool's default statistical activity), the
#     hard tile ETM rows raised to the tile's own post-route VDD-domain power (every 0.9 V rail of the tile report),
#     pad-ring I/O rows excluded;
#   * voltage sources: one per core-side M1/M2 finger of every pad that carries the net AND has such a finger
#     (a pad with no core-side finger reaches the net only through the pad-ring bus and is not a core source);
#   * per-master pin binding: the macro pin that the database connects to VDD/VSS (VDDPE, Vdd10, ...) is the pin the
#     current file names -- derived from the pgInstTerms, never from a name table.
# VERDICT FAIL when either rail has any DC EM violation or a worst static drop above its written budget
# (PG_BUDGET_SUPPLY_NOISE_V / PG_BUDGET_GROUND_NOISE_V of shared/constants.tcl).  VERDICT ERROR (exit 2 from the .sh)
# when the measurement did not complete: era_lib refuses every vacuous result (zero current, unbound EM deck, no
# report) by exiting before the verdict is written.
#   env: EMIR_GATE_DB  EMIR_GATE_OUT  EMIR_GATE_DESIGN  EMIR_GATE_TAG  EMIR_GATE_SHARED (dir holding constants.tcl,
#        era_lib.tcl and the EM deck)  EMIR_GATE_QRCTECH (extraction tech file for the PG views)
#        EMIR_GATE_TILE_RPT (tile post-route report_power)  EMIR_GATE_ETM_CELL (the hard tile master)
#        optional EMIR_GATE_VDD_V (0.9)  EMIR_GATE_AVDD_V (2.5, any other power pin)  EMIR_GATE_CPU (8)
#        EMIR_GATE_TJ (105, the gating junction temperature)  EMIR_GATE_TJ_EXTRA ("" ; e.g. "85 110 125": re-solve the
#        same load at those Tj for the record -- reported, never gating)
#        EMIR_GATE_CORNERS ("nominal rcworst")  EMIR_GATE_TILE_RESULT ("" = not composed; else the tile gate's result)
#        negative controls only: EMIR_GATE_NEG_RSCALE (<f>: every layer x f)  EMIR_GATE_NEG_ISCALE (<f>: load x f)
#
# [TILEPG 2026-12-04] TWO MORE MEASUREMENTS.
#   * WORST-RC: the kit ships only the typical extraction tech file, so the rc_worst corner is applied to it per layer
#     (scale_what_if_resistance; factors = foundry rc_worst / typical sheet resistance, shared/rc_scale_rc_worst.txt
#     from shared/gen_rc_scale.py, PDK-derived and not in git).  rc_worst raises PG resistance 1.20..1.29x; c_worst
#     LOWERS it (0.80..0.89x) and is the wrong bound.  The rcworst solve gates exactly like the nominal one (EM at Tj,
#     IR against the budget): the verdict is the worse of the two.
#   * THE TILE GRID: the tile master is a lumped load here (its PG view comes from its LEF).  tile_emir_gate.sh
#     analyses its internal grid (straps, M2 fabric, follow-pins, power-gating headers) in the tile flow and writes
#     TILE_IR <corner> VDD/VSS (its worst path drop, mV) + the M7 ports it was fed at.  This gate (a) refuses a tile
#     result whose verdict is not PASS, (b) checks that every one of those ports is landed on by chip metal of its net
#     on EVERY tile instance (the tile measurement assumed it), and (c) gates chip worst drop + tile worst drop, corner
#     by corner, against the same budget (the macro datasheets' supply noise limit, 90 mV per rail).
################################################################################
set DB     $::env(EMIR_GATE_DB)
set OUT    $::env(EMIR_GATE_OUT)
set D      $::env(EMIR_GATE_DESIGN)
set TAG    $::env(EMIR_GATE_TAG)
set SHARED $::env(EMIR_GATE_SHARED)
set QRCT   $::env(EMIR_GATE_QRCTECH)
set TRPT   $::env(EMIR_GATE_TILE_RPT)
set ETMC   $::env(EMIR_GATE_ETM_CELL)
set VDD_V  [expr {[info exists ::env(EMIR_GATE_VDD_V)]  ? $::env(EMIR_GATE_VDD_V)  : 0.9}]
set AVDD_V [expr {[info exists ::env(EMIR_GATE_AVDD_V)] ? $::env(EMIR_GATE_AVDD_V) : 2.5}]
set NCPU   [expr {[info exists ::env(EMIR_GATE_CPU)]    ? $::env(EMIR_GATE_CPU)    : 8}]
set TJ     [expr {[info exists ::env(EMIR_GATE_TJ)]     ? $::env(EMIR_GATE_TJ)     : 105}]
set TJX    [expr {[info exists ::env(EMIR_GATE_TJ_EXTRA)] ? $::env(EMIR_GATE_TJ_EXTRA) : ""}]
set CORNERS [expr {[info exists ::env(EMIR_GATE_CORNERS)] && $::env(EMIR_GATE_CORNERS) ne "" ? $::env(EMIR_GATE_CORNERS) : "nominal rcworst"}]
set TRES   [expr {[info exists ::env(EMIR_GATE_TILE_RESULT)] ? $::env(EMIR_GATE_TILE_RESULT) : ""}]
set NEG_R  [expr {[info exists ::env(EMIR_GATE_NEG_RSCALE)] ? $::env(EMIR_GATE_NEG_RSCALE) : ""}]
set NEG_I  [expr {[info exists ::env(EMIR_GATE_NEG_ISCALE)] ? $::env(EMIR_GATE_NEG_ISCALE) : ""}]
file mkdir $OUT
set RES $OUT/$TAG.emir_gate.txt
proc eg {s} { puts "### EMIR GATE ### $s" ; flush stdout }
proc eg_err {why} { set fh [open $::RES w] ; puts $fh "VERDICT ERROR $why" ; close $fh ; eg "VERDICT ERROR $why" ; exit 2 }
source [file join [file dirname [file normalize [info script]]] emir_gate_lib.tcl]
foreach f [list $SHARED/constants.tcl $SHARED/era_lib.tcl $TRPT $QRCT] { if {![file readable $f]} { eg_err "$f not readable" } }
source $SHARED/constants.tcl
source $SHARED/era_lib.tcl
proc eg_deck {tj} {
	set d [file join $::SHARED em_models_tsmc65_dc_T$tj.txt]
	if {![file readable $d]} { eg_err "EM deck for Tj $tj C missing: $d (python3 shared/gen_em_models.py $d $tj)" }
	set fh [open $d] ; set t [read $fh] ; close $fh
	if {![regexp "JUNCTION TEMPERATURE Tj = $tj C" $t]} { eg_err "$d is not labelled Tj = $tj C" }
	return $d
}
set PG_EM_MODELS [eg_deck $TJ]
foreach t $TJX { eg_deck $t }
foreach c $CORNERS { if {$c ni {nominal rcworst}} { eg_err "unknown RC corner $c (nominal rcworst)" } }
if {"nominal" ni $CORNERS} { eg_err "the nominal corner cannot be dropped" }
set RSC {}
if {"rcworst" in $CORNERS} {
	set rf [file join $SHARED rc_scale_rc_worst.txt]
	if {![file readable $rf]} { eg_err "worst-RC deck missing: $rf (python3 shared/gen_rc_scale.py $rf rc_worst)" }
	set fh [open $rf] ; set t [read $fh] ; close $fh
	if {[catch {lassign [emirg::read_rscale $t {M1 M2 M3 M4 M5 M6 M7 M8 VIA1 VIA2 VIA3 VIA4 VIA5 VIA6 VIA7}] rcn RSC} e]} { eg_err "$rf: $e" }
	if {$rcn ne "rc_worst"} { eg_err "$rf is corner $rcn, not rc_worst" }
	eg "worst-RC deck $rf: $RSC"
}
set TILE {}
if {$TRES ne ""} {
	if {![file readable $TRES]} { eg_err "tile EMIR result $TRES not readable (run the tile gate, stage its result)" }
	set fh [open $TRES] ; set t [read $fh] ; close $fh
	if {[catch {set TILE [emirg::read_tile_result $t]} e]} { eg_err "tile EMIR result $TRES: $e" }
	eg "tile EMIR result $TRES: verdict [dict get $TILE verdict], TILE_IR [dict get $TILE ir]"
}

# ---- the tile load, read from the tile's own report (every rail at the core voltage) --------------------------------
set fh [open $TRPT] ; set rtxt [read $fh] ; close $fh
if {[catch {set ETM_MW [emirg::tile_core_mw $rtxt $VDD_V]} e]} { eg_err "tile power report $TRPT: $e" }
eg "tile load: $ETMC = $ETM_MW mW (every $VDD_V V rail of $TRPT)"

setMultiCpuUsage -localCpu $NCPU
setCheckMode -tapeOut false
if {[catch {restoreDesign $DB $D} e]} { eg_err "restoreDesign failed: $e" }
setCheckMode -tapeOut false
foreach n {VDD VSS} { if {[dbGet -p top.nets.name $n -e] in {"" 0x0}} { eg_err "no net $n" } }

# ---- macro power-grid views, built here from this database's own masters -------------------------------------------
set PGV $OUT/pgv
file mkdir $PGV/tech $PGV/macros
set masters [lsort -unique [dbGet -e [dbGet -p2 top.insts.cell.baseClass block].cell.name]]
if {![llength $masters]} { eg_err "no block masters in $D" }
set pins {}
foreach ip [dbGet -p2 top.insts.cell.baseClass block] {
	foreach t [dbGet -e $ip.pgInstTerms] { lappend pins [list [dbGet $t.name] [dbGet -e $t.net.name]] }
}
lassign [emirg::pin_classes $pins $VDD_V $AVDD_V] PWR GND
eg "PG views for [llength $masters] block master(s): [join $masters { }] ; power pins $PWR ; ground pins $GND"
set cl [open $OUT/cell_list_macros.txt w] ; foreach m $masters { puts $cl $m } ; close $cl
if {[catch {
	set_pg_library_mode -celltype techonly -extraction_tech_file $QRCT -power_pins [list VDD $VDD_V] -ground_pins VSS -temperature 25
	generate_pg_library -output $PGV/tech -library_prefix emirtech
	set_pg_library_mode -celltype macros -extraction_tech_file $QRCT -cell_list_file $OUT/cell_list_macros.txt \
		-power_pins $PWR -ground_pins $GND -temperature 25 -current_distribution propagation
	generate_pg_library -output $PGV/macros -library_prefix emirmacro
} e]} { eg_err "generate_pg_library failed: $e" }
set cls [lsort [glob -nocomplain $PGV/tech/*.cl]]
set ncl [llength $cls]
foreach c [lsort [glob -nocomplain $PGV/macros/*.cl]] { lappend cls $c }
if {$ncl != 1 || [llength $cls] != $ncl + [llength $masters]} { eg_err "PG views: [expr {[llength $cls]-$ncl}] macro view(s) for [llength $masters] master(s), $ncl tech view(s)" }

set WORK $OUT/work ; file mkdir $WORK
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
proc eg_mode {deck tj args} {
	set_rail_analysis_mode {*}$args -method era_static -accuracy hd -em_models $deck -em_temperature $tj \
		-temp_directory_name $::WORK/tmp -work_directory_name $::WORK/wk -power_grid_library $::cls
}
eg_mode $PG_EM_MODELS $TJ
set_pg_nets -net VDD -voltage $VDD_V -threshold [expr {$VDD_V - $PG_BUDGET_SUPPLY_NOISE_V}]
set_pg_nets -net VSS -voltage 0.0 -threshold $PG_BUDGET_GROUND_NOISE_V

# ---- per-master pin binding (the macro pin the database ties to VDD / VSS) -------------------------------------------
array set ::ERA_PINMAP {}
set ::ERA_PINALIAS(VDD) {VDD} ; set ::ERA_PINALIAS(VSS) {VSS}
# A master that ties several pins to one net (the 8 KiB SRAM: VDDPE + VDDCE on VDD) is bound at its FIRST such pin in
# the master's own pgTerm order; its PG view spreads the current over every tap of the net either way.
foreach ip [dbGet -p2 top.insts.cell.baseClass block] {
	set c [dbGet $ip.cell.name]
	set tied [dict create]
	foreach t [dbGet -e $ip.pgInstTerms] { dict set tied [dbGet $t.name] [dbGet -e $t.net.name] }
	foreach p [dbGet -e $ip.cell.pgTerms.name] {
		if {![dict exists $tied $p]} { continue }
		set n [dict get $tied $p]
		if {$n ni {VDD VSS}} { continue }
		if {[info exists ::EG_BOUND($n,$c)]} { continue }
		set ::EG_BOUND($n,$c) $p
		if {$p eq $n} { continue }
		set ::ERA_PINMAP($n,$c) $p
		if {$p ni $::ERA_PINALIAS($n)} { lappend ::ERA_PINALIAS($n) $p }
	}
}
eg "pin binding: [array get ::ERA_PINMAP]"
rename era_write_current era_write_current_stock
proc era_write_current {tag rows net voltage outfile {scale_cells {}} {scale_to 0.0}} {
	file mkdir [file dirname $outfile]
	set fh [open $outfile w]
	puts $fh "* per-instance static current for net $net (pin column bound per master)"
	set tot 0.0 ; set n 0 ; set npad 0 ; set padmw 0.0
	foreach r $rows {
		lassign $r nm p cell
		if {![info exists ::EG_BC($cell)]} { set ::EG_BC($cell) [dbGet [dbGet -p head.allCells.name $cell].baseClass -e] }
		if {$::EG_BC($cell) in {pad corner}} { incr npad ; set padmw [expr {$padmw + $p}] ; continue }
		set i [expr {$p * 1e-3 / $voltage * ($::NEG_I ne "" ? $::NEG_I : 1.0)}]
		set pin [expr {[info exists ::ERA_PINMAP($net,$cell)] ? $::ERA_PINMAP($net,$cell) : $net}]
		puts $fh [format "%s %.6e %s" $nm $i $pin]
		set tot [expr {$tot + $i}] ; incr n
	}
	close $fh
	era_note $tag "[file tail $outfile]: $n rows, total [format %.4f [expr {$tot*1e3}]] mA on $net; excluded $npad pad-ring rows ([format %.4f $padmw] mW)"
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
# ---- sources: pads carrying the net that have a core-side finger --------------------------------------------------
rename era_pad_instances era_pad_instances_stock
proc era_pad_instances {tag net} {
	set keep {} ; set drop {}
	foreach i [era_pad_instances_stock $tag $net] {
		if {[emirg::pad_has_finger $i $net]} { lappend keep $i } else { lappend drop $i }
	}
	era_note $tag "core supply sources on $net: [llength $keep] pad(s) with a core-side finger ($keep); [llength $drop] without (pad-ring bus only, not sources): $drop"
	return $keep
}

# ---- case A ---------------------------------------------------------------------------------------------------------
set T EMIR
set vs [era_power_table $T $OUT]
array set P [era_parse_power $T $vs $ETMC $ETM_MW]
set rows $P(rows)
set curV $OUT/cur_A_VDD.txt ; set curS $OUT/cur_A_VSS.txt
lassign [era_write_current $T $rows VDD $VDD_V $curV] nA totA
era_write_current $T $rows VSS $VDD_V $curS
set srcV $OUT/vsrc_VDD.txt ; set srcS $OUT/vsrc_VSS.txt
set npV [era_pad_xy_file $T VDD $srcV]
set npS [era_pad_xy_file $T VSS $srcS]
if {$NEG_I ne ""} { eg "NEGATIVE CONTROL: every load current x $NEG_I" }
set res {} ; set CHIPIR [dict create]
foreach {net cur src np volt budget} [list VDD $curV $srcV $npV $VDD_V $PG_BUDGET_SUPPLY_NOISE_V VSS $curS $srcS $npS 0.0 $PG_BUDGET_GROUND_NOISE_V] {
	eg_scale $net nominal
	era_solve $T $net $cur $src $OUT/A_$net $volt
	set r [era_validate $T $net $OUT/A_$net $volt $totA $np $budget 1]
	lappend res $net $r $budget
	dict set CHIPIR nominal $net [dict get $r worst]
}
# the worst-RC corner: same load, same sources, rc_worst resistance; gates like the nominal solve
set resW {}
if {"rcworst" in $CORNERS} {
	# rc_worst geometry AND the metal at the junction temperature (-temperature Tj: the tech file's TC1/TC2; the
	# nominal solve keeps the 25 C resistance it has always used -- measured on fp23d: VDD 10.25 mV at 25 C,
	# 12.68 mV at 105 C typical)
	eg_mode $PG_EM_MODELS $TJ -temperature $TJ
	foreach {net cur src np volt budget} [list VDD $curV $srcV $npV $VDD_V $PG_BUDGET_SUPPLY_NOISE_V VSS $curS $srcS $npS 0.0 $PG_BUDGET_GROUND_NOISE_V] {
		eg_scale $net rcworst
		era_solve $T $net $cur $src $OUT/W_$net $volt
		set r [era_validate $T $net $OUT/W_$net $volt $totA $np $budget 1]
		lappend resW $net $r $budget
		dict set CHIPIR rcworst $net [dict get $r worst]
	}
	eg_scale VDD nominal ; eg_scale VSS nominal
	eg_mode $PG_EM_MODELS $TJ
}
set fh [open $RES w]
puts $fh "# emir_gate case A (average activity, DC EM at Tj $TJ C = DRM 110 C limits x rating) on $DB ; RC corners $CORNERS"
if {$NEG_R ne "" || $NEG_I ne ""} { puts $fh "# NEGATIVE CONTROL: rscale '$NEG_R' iscale '$NEG_I'" }
puts $fh [format "load %.4f mA ; tile %s %.5f mW ; sources VDD %d VSS %d" [expr {$totA*1e3}] $ETMC $ETM_MW $npV $npS]
set fail 0
foreach {net r budget} $res {
	set line [emirg::rail_line $net $r $budget]
	puts $fh $line ; eg $line
	if {[emirg::rail_fails $r $budget]} { set fail 1 }
	foreach pl [emirg::pad_shares [dict get $r srcs]] { puts $fh "  $net $pl" ; eg "  $net $pl" }
}
foreach {net r budget} $resW {
	set line "rcworst [emirg::rail_line $net $r $budget]"
	puts $fh $line ; eg $line
	if {[emirg::rail_fails $r $budget]} { set fail 1 }
}
# the tile grid: verdict, landing of every port the tile was fed at, and chip + tile against the budget
if {$TILE ne ""} {
	if {[dict get $TILE verdict] ne "PASS"} { set fail 1 ; puts $fh "TILE verdict [dict get $TILE verdict] ($TRES)" ; eg "TILE verdict [dict get $TILE verdict]" }
	set tw [dbGet [dbGet -p head.allCells.name $ETMC].size_x] ; set th [dbGet [dbGet -p head.allCells.name $ETMC].size_y]
	foreach net {VDD VSS} {
		set wires {}
		foreach w [dbGet -e [dbGet -p top.nets.name $net].sWires] {
			set b [dbGet $w.box] ; if {[llength $b] == 1} { set b [lindex $b 0] }
			lappend wires [concat [dbGet $w.layer.name] $b]
		}
		foreach ip [dbGet -p2 top.insts.cell.name $ETMC] {
			set b [dbGet $ip.box] ; if {[llength $b] == 1} { set b [lindex $b 0] }
			set miss [emirg::uncontacted [dict get $TILE srcs $net] [dbGet $ip.orient] $tw $th [lindex $b 0] [lindex $b 1] $wires]
			set line [format "TILE ports %s %-12s %s %d/%d landed%s" $net [dbGet $ip.name] [dbGet $ip.orient] \
				[expr {[llength [dict get $TILE srcs $net]] - [llength $miss]}] [llength [dict get $TILE srcs $net]] \
				[expr {[llength $miss] ? " -- NOT LANDED: $miss" : ""}]]
			puts $fh $line ; eg $line
			if {[llength $miss]} { set fail 1 }
		}
	}
	lassign [emirg::compose $CHIPIR $TILE $PG_BUDGET_SUPPLY_NOISE_V] lines cfail
	if {$PG_BUDGET_GROUND_NOISE_V != $PG_BUDGET_SUPPLY_NOISE_V} { eg_err "compose assumes one budget for both rails" }
	foreach l $lines { puts $fh $l ; eg $l }
	if {$cfail} { set fail 1 }
} else {
	puts $fh "TILE grid NOT composed (no EMIR_GATE_TILE_RESULT): the tiles are lumped loads only"
	eg "TILE grid NOT composed"
}
# the record at other junction temperatures (same load, same sources; never gating)
foreach t $TJX {
	set ::PG_EM_MODELS [eg_deck $t]
	eg_mode $::PG_EM_MODELS $t
	foreach {net cur src np volt budget} [list VDD $curV $srcV $npV $VDD_V $PG_BUDGET_SUPPLY_NOISE_V VSS $curS $srcS $npS 0.0 $PG_BUDGET_GROUND_NOISE_V] {
		eg_scale $net nominal
		era_solve $T $net $cur $src $OUT/A_${net}_Tj$t $volt
		set r [era_validate $T $net $OUT/A_${net}_Tj$t $volt $totA $np $budget 1]
		set line [format "record Tj %3s C %-3s EM_DC_violations %s worst J/Jmax %s" $t $net [dict get $r em_violations] [emirg::worst_ratio [dict get $r em_bind]]]
		puts $fh $line ; eg $line
	}
}
puts $fh "VERDICT [expr {$fail ? {FAIL} : {PASS}}]"
close $fh
eg "VERDICT [expr {$fail ? {FAIL} : {PASS}}]"
exit 0
