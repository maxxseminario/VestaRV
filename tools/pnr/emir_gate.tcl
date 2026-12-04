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
proc eg_mode {deck tj} {
	set_rail_analysis_mode -method era_static -accuracy hd -em_models $deck -em_temperature $tj \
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
		set i [expr {$p * 1e-3 / $voltage}]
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
set res {}
foreach {net cur src np volt budget} [list VDD $curV $srcV $npV $VDD_V $PG_BUDGET_SUPPLY_NOISE_V VSS $curS $srcS $npS 0.0 $PG_BUDGET_GROUND_NOISE_V] {
	era_solve $T $net $cur $src $OUT/A_$net $volt
	set r [era_validate $T $net $OUT/A_$net $volt $totA $np $budget 1]
	lappend res $net $r $budget
}
set fh [open $RES w]
puts $fh "# emir_gate case A (average activity, DC EM at Tj $TJ C = DRM 110 C limits x rating) on $DB"
puts $fh [format "load %.4f mA ; tile %s %.5f mW ; sources VDD %d VSS %d" [expr {$totA*1e3}] $ETMC $ETM_MW $npV $npS]
set fail 0
foreach {net r budget} $res {
	set line [emirg::rail_line $net $r $budget]
	puts $fh $line ; eg $line
	if {[emirg::rail_fails $r $budget]} { set fail 1 }
	foreach pl [emirg::pad_shares [dict get $r srcs]] { puts $fh "  $net $pl" ; eg "  $net $pl" }
}
# the record at other junction temperatures (same load, same sources; never gating)
foreach t $TJX {
	set ::PG_EM_MODELS [eg_deck $t]
	eg_mode $::PG_EM_MODELS $t
	foreach {net cur src np volt budget} [list VDD $curV $srcV $npV $VDD_V $PG_BUDGET_SUPPLY_NOISE_V VSS $curS $srcS $npS 0.0 $PG_BUDGET_GROUND_NOISE_V] {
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
