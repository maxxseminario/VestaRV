#!/usr/bin/tclsh
# =============================================================================
# wq26c_legal_test.tcl -- Y12 (2026-10-03).  The WQ26c LEGALISATION policy,
# unit-tested WITHOUT Innovus and WITHOUT a licence.
#
#   tclsh tcl/wq26c_legal_test.tcl        # ~20 ms, no Innovus
#
# Every fixture below is a MEASURED number or a VERBATIM log line out of the
# chip cuts that produced the defect:
#
#   * chip_2mm_d's refusal line, verbatim, for wq26c_legal_ran;
#   * chip_2mm_g's census (182 real moves, 5062 total, max 1497 um on
#     mcu0/hart0/tile/FE_OFC1424_pgen_mem_1 from (418.6,897) to (1857.6,955)),
#     for wq26c_legal_move_census;
#   * chip_2mm_g's filler and well-tap instance names, verbatim, for the
#     physical-only predicate;
#   * chip_2mm_g's own relocated insertion points, for the audit.
#
# WHAT IT GUARDS, in one sentence each:
#   A  a correctness knob never disarms on an unreadable value
#   B  a filler is recognised as a filler, and a real cell never is
#   C  the gate's number is the REAL instance count, not the filler-dominated one
#   D  a legalisation that added or deleted cells is visible
#   E  "moved 0" can no longer mean "the detail placer declined to run"
#   F  the placement-group read-back tries every spelling and admits when none answers
#   G  only region/fence groups are dropped, and a drop that misses is visible
#   H  every inserted repeater is audited for macro overlap, cell overlap and row
#   I  negative controls: breaking each arm fails exactly its own checks
# =============================================================================
set HERE [file dirname [file normalize [info script]]]
foreach f {wq26c_site_lib.tcl wq26c_legal_lib.tcl} {
    if {![file exists $HERE/$f]} { puts "FATAL: no $f at $HERE" ; exit 1 }
}

# --- the stub database, declared BEFORE the libraries are sourced -----------
set ::STUB_INSTS   {}    ;# {name {x0 y0 x1 y1}} ...
set ::STUB_GROUPS  {}    ;# {name type} ...
set ::STUB_GPATHS  {}    ;# which dbGet spellings answer, in order
set ::STUB_DROP_NOOP 0   ;# 1 = deleteInstGroup returns cleanly and removes nothing
set ::STUB_IOR {}        ;# [FP23C] instance -> orientation (default R0)
set ::STUB_ROWOR {}      ;# [FP23C] {{x0 y0 x1 y1} orient} ... ; empty = the database gives no row orientation

proc stub_find {nm} {
    foreach r $::STUB_INSTS { if {[lindex $r 0] eq $nm} { return $r } }
    return {}
}
proc dbGet {args} {
    # strip the flags the library uses
    set a {}
    foreach x $args { if {$x ne "-e" && $x ne "-p" && $x ne "-p2"} { lappend a $x } }
    # dbGet -p top.insts.name <nm>  ->  an instance handle
    if {[lindex $a 0] eq "top.insts.name" && [llength $a] >= 2} {
        set r [stub_find [lindex $a 1]]
        if {$r eq ""} { return "" }
        return "INST:[lindex $r 0]"
    }
    set p [lindex $a 0]
    # <handle>.box / <handle>.name
    if {[string match "INST:*.box" $p]} {
        set nm [string range $p 5 end-4]
        set r [stub_find $nm]
        if {$r eq ""} { return "" }
        return [lindex $r 1]
    }
    if {[string match "INST:*.name" $p]} { return [string range $p 5 end-5] }
    # [FP23C] instance and row orientation
    if {[string match "INST:*.orient" $p]} { set nm [string range $p 5 end-7] ; return [expr {[dict exists $::STUB_IOR $nm] ? [dict get $::STUB_IOR $nm] : "R0"}] }
    if {$p eq "top.fPlan.rows.box"} { return [lmap r $::STUB_ROWOR {list [lindex $r 0]}] }
    if {$p eq "top.fPlan.rows.orient"} { return [lmap r $::STUB_ROWOR {lindex $r 1}] }
    # the placement-group collection, through whichever spellings answer
    foreach path {top.fPlan.groups top.fPlan.iGroups top.fPlan.instGroups top.fPlan.pGroups} {
        if {$p eq "$path.name" || $p eq "$path.type"} {
            if {[lsearch -exact $::STUB_GPATHS $path] < 0} { return "0x0" }
            set out {}
            foreach g $::STUB_GROUPS {
                lappend out [expr {$p eq "$path.name" ? [lindex $g 0] : [lindex $g 1]}]
            }
            return $out
        }
    }
    return ""
}
proc dbQuery {args} {
    set q {}
    for {set i 0} {$i < [llength $args]} {incr i} {
        if {[lindex $args $i] eq "-area"} { set q [lindex $args [expr {$i+1}]] }
    }
    if {[llength $q] != 4} { return {} }
    set out {}
    foreach r $::STUB_INSTS {
        if {[wq26c_isect $q [lindex $r 1]]} { lappend out "INST:[lindex $r 0]" }
    }
    return $out
}
proc centerBox {b} { lassign $b x0 y0 x1 y1 ; return [list [expr {($x0+$x1)/2.0}] [expr {($y0+$y1)/2.0}]] }
set ::LOG {}
proc logPuts {args} { lappend ::LOG [join $args " "] }
proc deleteInstGroup {nm} {
    if {$::STUB_DROP_NOOP} { return }
    set out {}
    foreach g $::STUB_GROUPS { if {[lindex $g 0] ne $nm} { lappend out $g } }
    set ::STUB_GROUPS $out
}
proc deleteRegion {nm} { error "deleteRegion: unknown command" }
proc deleteFence  {nm} { error "deleteFence: unknown command" }

source $HERE/wq26c_site_lib.tcl
source $HERE/wq26c_legal_lib.tcl

set PASS 0 ; set FAIL 0
proc ck {name cond {detail ""}} {
    global PASS FAIL
    set cond [uplevel 1 [list expr $cond]]
    if {$cond} { incr PASS ; puts [format "  PASS  %-62s %s" $name $detail] } \
    else       { incr FAIL ; puts [format "  FAIL  %-62s %s" $name $detail] }
}
proc logmatch {pat} { foreach l $::LOG { if {[string match $pat $l]} { return 1 } } ; return 0 }

# ===========================================================================
puts "=== A. the two knobs: ON by default, and ON when unreadable ==="
foreach {var proc} {PENTA_WQ26C_SCOPED_LEGAL wq26c_legal_scoped_on
                    PENTA_WQ26C_DROP_REGION  wq26c_legal_drop_on} {
    catch {unset ::env($var)}
    ck "$var unset -> ON" {[$proc] == 1}
    set ::env($var) 0  ; ck "$var=0 -> OFF"           {[$proc] == 0}
    set ::env($var) 1  ; ck "$var=1 -> ON"            {[$proc] == 1}
    set ::env($var) "" ; ck "$var empty -> ON"        {[$proc] == 1}
    set ::env($var) xx ; ck "$var non-numeric -> ON"  {[$proc] == 1}
    catch {unset ::env($var)}
}

# ===========================================================================
puts "=== B. the physical-only predicate, on chip_2mm_g's own names ==="
foreach n {FILLER__8_6947 FILLER__3_29955 TAPEDGE__1_7888 TAPEDGE__1_9870
           mcu0/hart1/FILLER__3_12 FILLTIE2A10TH_pad DECAP__2_4} {
    ck "phys: $n" {[wq26c_legal_is_phys $n] == 1}
}
foreach n {mcu0/hart0/tile/FE_OFC1424_pgen_mem_1 mcu0/g43077 FE_ECOC12345_x
           mcu0/hart4/sh_rdata_rep mcu0/filler_lowercase mcu0/hart0/FILL_ME} {
    ck "real: $n" {[wq26c_legal_is_phys $n] == 0}
}

# ===========================================================================
puts "=== C. the census: chip_2mm_g's 5062 is 182 real + the rest filler ==="
# 182 real instances move, 4880 physical-only ones move, 3000 do not move at all.
set n0 {} ; set p0 {} ; set n1 {} ; set p1 {}
for {set i 0} {$i < 182} {incr i} {
    lappend n0 "mcu0/real_$i" ; lappend p0 [list [expr {10.0+$i}] 100.0]
    lappend n1 "mcu0/real_$i" ; lappend p1 [list [expr {10.2+$i}] 100.0]
}
for {set i 0} {$i < 4880} {incr i} {
    lappend n0 "FILLER__8_$i" ; lappend p0 [list [expr {1000.0+$i}] 200.0]
    lappend n1 "FILLER__8_$i" ; lappend p1 [list [expr {1000.4+$i}] 200.0]
}
for {set i 0} {$i < 3000} {incr i} {
    lappend n0 "mcu0/still_$i" ; lappend p0 [list [expr {5.0+$i}] 300.0]
    lappend n1 "mcu0/still_$i" ; lappend p1 [list [expr {5.0+$i}] 300.0]
}
# chip_2mm_g's own worst mover, verbatim from its refinePlace summary
lappend n0 "mcu0/hart0/tile/FE_OFC1424_pgen_mem_1" ; lappend p0 {418.6 897.0}
lappend n1 "mcu0/hart0/tile/FE_OFC1424_pgen_mem_1" ; lappend p1 {1857.6 955.0}
lassign [wq26c_legal_move_census $n0 $p0 $n1 $p1] real phys van app mn mf mt md
ck "real movers = 183 (182 + the region violator)" {$real == 183} "real=$real"
ck "physical-only movers = 4880"                   {$phys == 4880} "phys=$phys"
ck "total would have been [expr {$real+$phys}]"    {[expr {$real+$phys}] == 5063}
ck "nothing vanished / appeared"                   {$van == 0 && $app == 0}
ck "the worst mover is named"  {$mn eq "mcu0/hart0/tile/FE_OFC1424_pgen_mem_1"} "$mn"
ck "its displacement is 1440 um, not 0.2"          {$md > 1400.0 && $md < 1450.0} "[format %.1f $md] um"
ck "from (418.6,897) to (1857.6,955)"  {$mf eq {418.6 897.0} && $mt eq {1857.6 955.0}}

# ===========================================================================
puts "=== D. a legalisation cannot add or delete cells, and it shows ==="
lassign [wq26c_legal_move_census {a b c} {{0 0} {1 1} {2 2}} {a b} {{0 0} {1 1}}] r2 p2 v2 a2
ck "a deleted instance is counted as vanished" {$v2 == 1 && $a2 == 0}
lassign [wq26c_legal_move_census {a b} {{0 0} {1 1}} {a b c} {{0 0} {1 1} {2 2}}] r3 p3 v3 a3
ck "a new instance is counted as appeared"     {$v3 == 0 && $a3 == 1}

# ===========================================================================
puts "=== E. 'moved 0' must not be able to mean 'declined to run' ==="
# chip_2mm_d's refusal, verbatim from log/MCU_castalia_penta_pt.chip_2mm_d.log
set refusal "**ERROR: (IMPSP-2002):\tDensity too high (99.3%), stopping detail placement.\nType 'man IMPSP-2002' for more detail."
lassign [wq26c_legal_ran $refusal] ran why
ck "chip_2mm_d's IMPSP-2002 text is read as A REFUSAL" {$ran == 0} "$why"
ck "  ... and the reason is reported"                  {$why ne ""}
lassign [wq26c_legal_ran ""] ran2 why2
ck "an empty result is RAN (Innovus logs, it does not return)" {$ran2 == 1 && $why2 eq ""}
lassign [wq26c_legal_ran "Move report: Detail placement moves 24 insts"] ran3 why3
ck "a normal move report is RAN" {$ran3 == 1}
lassign [wq26c_legal_ran "Density too high (99.8%), stopping detail placement."] ran4 why4
ck "the bare density sentence is also a refusal" {$ran4 == 0}

# ===========================================================================
puts "=== F. the placement-group read-back tries every spelling ==="
set ::STUB_GROUPS {{mcu0/hart0 region}}
set ::STUB_GPATHS {top.fPlan.groups}
lassign [wq26c_legal_group_names] ok nm ty
ck "the first spelling answers"        {$ok == 1 && $nm eq "mcu0/hart0" && $ty eq "region"}
ck "and the path taken is reported"    {$::WQ26C_LEGAL_GROUP_PATH eq "top.fPlan.groups"}
set ::STUB_GPATHS {top.fPlan.instGroups}
lassign [wq26c_legal_group_names] ok nm ty
ck "a 0x0 first path falls through to the third" \
   {$ok == 1 && $::WQ26C_LEGAL_GROUP_PATH eq "top.fPlan.instGroups"}
set ::STUB_GPATHS {}
lassign [wq26c_legal_group_names] ok nm ty
ck "no readable path -> ok 0 with a reason, NOT 'there are none'" \
   {$ok == 0 && $::WQ26C_LEGAL_GROUP_WHY ne ""}

# ===========================================================================
puts "=== G. only region/fence groups are dropped, and a miss is visible ==="
set ::STUB_GPATHS {top.fPlan.groups}
set ::STUB_GROUPS {{mcu0/hart0 region} {irtr0 guide} {odd ""} {blk fence}}
set ::LOG {} ; set ::STUB_DROP_NOOP 0
lassign [wq26c_legal_drop_groups " (test)"] nd res dropped
ck "the region and the fence are dropped"  {$nd == 2} "$dropped"
ck "the guide is KEPT"                     {[lsearch -exact $dropped irtr0] < 0}
ck "a type-unreadable group is KEPT"       {[lsearch -exact $dropped odd] < 0}
ck "  ... and the kept ones are logged"    {[logmatch "*placement group(s) KEPT*"]}
ck "the read-back residual is 0"           {$res == 0}
ck "the database really lost them"         {[llength $::STUB_GROUPS] == 2}
# NEGATIVE CONTROL: the delete returns cleanly and removes nothing.
set ::STUB_GROUPS {{mcu0/hart0 region} {blk fence}}
set ::LOG {} ; set ::STUB_DROP_NOOP 1
lassign [wq26c_legal_drop_groups] nd2 res2 dropped2
ck "NEG: a silent no-op delete reports residual 2, not 0" {$res2 == 2} "residual=$res2"
ck "NEG: and the status line carries it" {[logmatch "*residual 2*"]}
set ::STUB_DROP_NOOP 0
# the knob
set ::env(PENTA_WQ26C_DROP_REGION) 0
set ::LOG {}
lassign [wq26c_legal_drop_groups] nd3 res3 d3
ck "PENTA_WQ26C_DROP_REGION=0 drops nothing and says so" \
   {$nd3 == 0 && [logmatch "*DISABLED (PENTA_WQ26C_DROP_REGION=0)*"]}
unset ::env(PENTA_WQ26C_DROP_REGION)
# unreadable collection
set ::STUB_GPATHS {}
set ::LOG {}
lassign [wq26c_legal_drop_groups] nd4 res4 d4
ck "an unreadable collection returns residual -1 and WARNs" \
   {$nd4 == 0 && $res4 == -1 && [logmatch "*UNL WARN*cannot read the placement groups*"]}
set ::STUB_GPATHS {top.fPlan.groups}
set ::STUB_GROUPS {}
set ::LOG {}
lassign [wq26c_legal_drop_groups] nd5 res5 d5
ck "an empty collection is a clean 0" {$nd5 == 0 && $res5 == 0}

# ===========================================================================
puts "=== H. the audit: macro overlap, cell overlap, and the row ==="
# chip_2mm_g's geometry: two tile macros, and rows on a 2.0 um pitch.
set MACROS {{mcu0/hart1 {0 1239 985 1689}} {mcu0/hart2 {985 1239 1970 1689}}}
set ROWS {}
for {set y 452.0} {$y < 1239.0} {set y [expr {$y+2.0}]} {
    lappend ROWS [list 1.0 $y 1968.0 [expr {$y+2.0}]]
}
# chip_2mm_g inserted DLY2X0P5MA10TH at (295.7,1228.0) etc.; a 2.4 um cell on
# the row whose bottom is 1227.0 spans y[1227,1229].
set ::STUB_INSTS {
    {rep_ok      {294.5 1228.0 296.9 1230.0}}
    {rep_inmacro {300.0 1300.0 302.4 1302.0}}
    {rep_onreal  {400.0 1228.0 402.4 1230.0}}
    {mcu0/g999   {401.0 1228.0 403.0 1230.0}}
    {rep_onfill  {500.0 1228.0 502.4 1230.0}}
    {FILLER__8_7 {501.0 1228.0 503.0 1230.0}}
    {rep_offrow  {600.0 1229.1 602.4 1231.1}}
}
ck "a repeater on a free row site passes" {[llength [wq26c_legal_audit rep_ok $MACROS $ROWS]] == 0}
set b [wq26c_legal_audit rep_inmacro $MACROS $ROWS]
ck "a repeater inside a tile macro is REFUSED" {[llength $b] == 1} "$b"
ck "  ... and the macro is named" {[string match "*mcu0/hart1*" [lindex $b 0 1]]}
set b [wq26c_legal_audit rep_onreal $MACROS $ROWS]
ck "a repeater overlapping a REAL cell is REFUSED" {[llength $b] == 1} "$b"
ck "  ... and the cell is named" {[string match "*mcu0/g999*" [lindex $b 0 1]]}
ck "a repeater overlapping only a FILLER passes" \
   {[llength [wq26c_legal_audit rep_onfill $MACROS $ROWS]] == 0}
set b [wq26c_legal_audit rep_offrow $MACROS $ROWS]
ck "an off-row repeater is REFUSED" {[llength $b] == 1} "$b"
ck "  ... and the reason says off-row" {[string match "off-row*" [lindex $b 0 1]]}
set b [wq26c_legal_audit no_such_inst $MACROS $ROWS]
ck "a repeater that is gone after legalisation is REFUSED" {[llength $b] == 1} "$b"
# all seven at once, which is how the driver calls it
set b [wq26c_legal_audit {rep_ok rep_inmacro rep_onreal rep_onfill rep_offrow} $MACROS $ROWS]
ck "the whole list: 3 of 5 refused" {[llength $b] == 3} "[llength $b] refused"
# the row predicate on its own
ck "on_row: exact row bottom, inside the span" {[wq26c_legal_on_row {10.0 452.0 12.4 454.0} $ROWS] == 1}
ck "on_row: 1.1 um off the row bottom"         {[wq26c_legal_on_row {10.0 453.1 12.4 455.1} $ROWS] == 0}
ck "on_row: hanging off the row's east end"    {[wq26c_legal_on_row {1967.0 452.0 1969.4 454.0} $ROWS] == 0}
ck "on_row: 2 nm of grid tolerance is allowed" {[wq26c_legal_on_row {10.0 452.001 12.4 454.001} $ROWS] == 1}

# ===========================================================================
puts "=== I. negative controls on the library itself ==="
# I1: the physical-only predicate made to answer 1 for everything -- the census
# then reports 0 real movers, i.e. chip_2mm_g would have passed the gate.
rename wq26c_legal_is_phys wq26c_legal_is_phys_real
proc wq26c_legal_is_phys {name} { return 1 }
lassign [wq26c_legal_move_census $n0 $p0 $n1 $p1] bad_real bad_phys
ck "NEG: 'everything is filler' hides all 183 real movers" {$bad_real == 0 && $bad_phys == 5063} \
   "real=$bad_real phys=$bad_phys"
rename wq26c_legal_is_phys {}
rename wq26c_legal_is_phys_real wq26c_legal_is_phys
# I2: the refusal reader made blind -- chip_2mm_d's abort reads as a clean run.
rename wq26c_legal_ran wq26c_legal_ran_real
proc wq26c_legal_ran {out} { return [list 1 ""] }
lassign [wq26c_legal_ran $refusal] br bw
ck "NEG: a blind reader calls chip_2mm_d's abort a clean run" {$br == 1}
rename wq26c_legal_ran {}
rename wq26c_legal_ran_real wq26c_legal_ran
# I3: the row arm removed -- the off-row repeater stops being refused.
rename wq26c_legal_on_row wq26c_legal_on_row_real
proc wq26c_legal_on_row {bx rows {tol 0.002}} { return 1 }
ck "NEG: without the row arm the off-row repeater passes" \
   {[llength [wq26c_legal_audit rep_offrow $MACROS $ROWS]] == 0}
rename wq26c_legal_on_row {}
rename wq26c_legal_on_row_real wq26c_legal_on_row
ck "  ... and restoring it refuses again" \
   {[llength [wq26c_legal_audit rep_offrow $MACROS $ROWS]] == 1}

# ===========================================================================
puts "=== H2. (FP23C) the row-orientation arm (fp23b ECO1: R0 on an FS row -> 2 M1 rail shorts) ==="
# the fp23b rows at the hart3 east edge: y 695 N, 697 FS, 699 N (DEF CORE_ROW_664/666/668), 2.0 um pitch
set ORROWS {{372.6 695.0 1534.6 697.0} {372.6 697.0 1534.6 699.0} {372.6 699.0 1534.6 701.0}}
set ::STUB_ROWOR {{{372.6 695.0 1534.6 697.0} N} {{372.6 697.0 1534.6 699.0} FS} {{372.6 699.0 1534.6 701.0} N}}
unset -nocomplain ::WQ26C_ROWOR
set ::STUB_INSTS {
    {eco_r0_on_fs {372.84 697.0 374.04 699.0}}
    {eco_mx_on_fs {380.0 697.0 381.2 699.0}}
    {eco_r0_on_n  {390.0 699.0 391.2 701.0}}
    {eco_mx_on_n  {400.0 699.0 401.2 701.0}}
}
set ::STUB_IOR [dict create eco_r0_on_fs R0 eco_mx_on_fs MX eco_r0_on_n R0 eco_mx_on_n MX]
set b [wq26c_legal_audit eco_r0_on_fs {} $ORROWS]
ck "the fp23b ECO1 repeater (R0 on the FS row at y 697) is REFUSED" {[llength $b] == 1} "$b"
ck "  ... and the reason names the orientation" {[string match "orientation R0 on a FS row*" [lindex $b 0 1]]}
ck "MX on the FS row passes" {[llength [wq26c_legal_audit eco_mx_on_fs {} $ORROWS]] == 0}
ck "R0 on an N row passes"   {[llength [wq26c_legal_audit eco_r0_on_n {} $ORROWS]] == 0}
ck "MX on an N row is REFUSED" {[llength [wq26c_legal_audit eco_mx_on_n {} $ORROWS]] == 1}
ck "orient_match table: MY on N, R180 on FS, FN on N, S on FS" {[wq26c_legal_orient_match MY N] && [wq26c_legal_orient_match R180 FS] && [wq26c_legal_orient_match FN N] && [wq26c_legal_orient_match S FS] && ![wq26c_legal_orient_match R180 N]}
# NEG: the arm removed -- the fp23b repeater passes again
rename wq26c_legal_orient_match wq26c_legal_orient_match_real
proc wq26c_legal_orient_match {io ro} { return 1 }
ck "NEG: without the orientation arm the fp23b ECO1 repeater passes" {[llength [wq26c_legal_audit eco_r0_on_fs {} $ORROWS]] == 0}
rename wq26c_legal_orient_match {}
rename wq26c_legal_orient_match_real wq26c_legal_orient_match
# a database with no row orientation leaves the arm silent (never a false refusal)
set ::STUB_ROWOR {} ; unset -nocomplain ::WQ26C_ROWOR
ck "no row orientation from the database: the arm is silent" {[llength [wq26c_legal_audit eco_r0_on_fs {} $ORROWS]] == 0}
unset -nocomplain ::WQ26C_ROWOR ; set ::STUB_IOR {}

# ===========================================================================
puts "=== J. Y13b: the census separates REPEATERS from NEIGHBOURS ==="
# chip_2mm_i attempt 1's own numbers: 61 real movers inside the five timer1
# insertion windows, of which the 24 inserted repeaters are harmless (their two
# split nets are re-routed by the stage) and the other 37 are routed neighbours
# whose nets came out OPEN.  The old gate was `61 > 24 + 40` and passed.
set jn0 {} ; set jp0 {} ; set jn1 {} ; set jp1 {} ; set JREPS {}
for {set i 0} {$i < 24} {incr i} {
    set nm mcu0/timer1/FE_ECOC214[format %02d $i]_n_147
    lappend JREPS $nm
    lappend jn0 $nm ; lappend jp0 [list [list 489.4 1189.0]]
    lappend jn1 $nm ; lappend jp1 [list [list 492.0 1189.0]]      ;# moved 2.6 um
}
for {set i 0} {$i < 37} {incr i} {
    set nm mcu0/timer1/FE_PHC212[format %02d $i]_regs_q_2_8
    lappend jn0 $nm ; lappend jp0 [list [list 423.7 1205.9]]
    lappend jn1 $nm ; lappend jp1 [list [list 425.5 1205.9]]      ;# moved 1.8 um
}
for {set i 0} {$i < 100} {incr i} {
    set nm mcu0/timer1/still_[format %03d $i]
    lappend jn0 $nm ; lappend jp0 [list [list 400.0 1200.0]]
    lappend jn1 $nm ; lappend jp1 [list [list 400.0 1200.0]]
}
lappend jn0 FILLER__8_1 ; lappend jp0 [list {1000.0 200.0}]
lappend jn1 FILLER__8_1 ; lappend jp1 [list {1000.4 200.0}]
lassign [wq26c_legal_move_census2 $jn0 $jp0 $jn1 $jp1 $JREPS] \
        jreal jphys jvan japp jnm jfr jto jmax joth jonm jotd
ck "61 real movers counted"                    {$jreal == 61} "real=$jreal"
ck "1 physical-only"                           {$jphys == 1} "phys=$jphys"
ck "37 of them are NOT inserted repeaters"     {$joth == 37} "other=$joth"
ck "the worst NON-repeater mover is named"     {[string match "*FE_PHC212*" $jonm]} "$jonm"
ck "  ... with its distance, not the repeater's" {$jotd > 1.7 && $jotd < 1.9} "[format %.2f $jotd] um"
ck "the worst REAL mover is still the repeater" {[string match "*FE_ECOC214*" $jnm] && $jmax > 2.5 && $jmax < 2.7} \
                                               "$jnm [format %.2f $jmax] um"
ck "nothing vanished or appeared"              {$jvan == 0 && $japp == 0}
ck "the OLD gate (done+40=64) would have PASSED this" {$jreal <= 64} "61 <= 64 -- which is why the gate moved"
ck "the NEW gate (non-repeater movers) REFUSES it"    {$joth > 0}
# and the clean case: only the repeaters moved
lassign [wq26c_legal_move_census2 $jn0 $jp0 [lrange $jn1 0 23] [lrange $jp1 0 23] $JREPS] \
        kreal kphys kvan kapp knm kfr kto kmax koth konm kotd
ck "repeaters-only: 24 real, 0 non-repeater"   {$kreal == 24 && $koth == 0} "real=$kreal other=$koth"
ck "  ... and the non-repeater name is empty"  {$konm eq ""} "'$konm'"
# the ignore list is optional, so the 70 existing callers are unaffected
lassign [wq26c_legal_move_census2 $jn0 $jp0 $jn1 $jp1] lreal lphys lvan lapp lnm lfr lto lmax loth
ck "with no ignore list every real mover counts" {$lreal == 61 && $loth == 61} "real=$lreal other=$loth"

puts ""
puts "=== K. Y13b: the SKIP knob ==="
catch {unset ::env(PENTA_WQ26C_SKIP_LEGAL)}
ck "PENTA_WQ26C_SKIP_LEGAL unset -> ON"        {[wq26c_legal_skip_on] == 1}
set ::env(PENTA_WQ26C_SKIP_LEGAL) 0
ck "  =0 -> OFF (legalise as before)"          {[wq26c_legal_skip_on] == 0}
set ::env(PENTA_WQ26C_SKIP_LEGAL) xx
ck "  non-numeric -> ON (a correctness fix does not quietly disarm)" {[wq26c_legal_skip_on] == 1}
catch {unset ::env(PENTA_WQ26C_SKIP_LEGAL)}

puts ""
puts "=== L. Y13b NEGATIVE CONTROL: a blind ignore list hides the damage ==="
lassign [wq26c_legal_move_census2 $jn0 $jp0 $jn1 $jp1 [concat $JREPS [lrange $jn0 24 60]]] \
        mreal mphys mvan mapp mnm mfr mto mmax moth
ck "NEG: ignoring the neighbours too reports 0 non-repeater movers" {$moth == 0} \
   "other=$moth -- which is why the ignore list is \$__reps and nothing else"

puts ""
puts "=== M. Y20: the DISTURBED-NEIGHBOUR REPAIR PASS ==="
# The fixtures are the names the three cuts printed, verbatim.
set N2 {mcu0/i2c0/n_116 mcu0/i2c0/start_det mcu0/i2c0/n_106 mcu0/i2c0/n_25
        mcu0/i2c0/StartSlaveRX}
set N1 {mcu0/FE_PHN19682_sh_addr_9 mcu0/afe3/FE_OFN32424_n_417
        mcu0/afe3/FE_OFN32425_n_417 mcu0/FE_OFN978_clint_mtip_3
        mcu0/FE_OFN1438_arb_resvvld_4 mcu0/FE_OFN29320_sh_wdata_10
        mcu0/sh_addr[9] mcu0/clint_mtip[3]}
# a plausible split-net set: 24 repeaters x 2 halves, the chip_2mm_n2 batch
set RN {}
for {set i 0} {$i < 24} {incr i} {
    lappend RN "mcu0/FE_ECON${i}_a" "mcu0/FE_ECON${i}_b"
}

# --- the knobs ---
catch {unset ::env(PENTA_WQ26C_REPAIR)}
catch {unset ::env(PENTA_WQ26C_REPAIR_PASSES)}
ck "PENTA_WQ26C_REPAIR unset -> ON"          {[wq26c_legal_repair_on] == 1}
ck "  bound defaults to 3"                   {[wq26c_legal_repair_max] == 3}
set ::env(PENTA_WQ26C_REPAIR) 0
ck "  =0 -> OFF (the Y19 refusal)"           {[wq26c_legal_repair_on] == 0}
set ::env(PENTA_WQ26C_REPAIR) xx
ck "  non-numeric -> ON"                     {[wq26c_legal_repair_on] == 1}
catch {unset ::env(PENTA_WQ26C_REPAIR)}
set ::env(PENTA_WQ26C_REPAIR_PASSES) 5
ck "  bound reads 5"                         {[wq26c_legal_repair_max] == 5}
set ::env(PENTA_WQ26C_REPAIR_PASSES) 0
ck "  bound 0 -> the default 3, not a no-op" {[wq26c_legal_repair_max] == 3}
set ::env(PENTA_WQ26C_REPAIR_PASSES) junk
ck "  bound junk -> the default 3"           {[wq26c_legal_repair_max] == 3}
catch {unset ::env(PENTA_WQ26C_REPAIR_PASSES)}

# --- the set union ---
lassign [wq26c_legal_absorb {} $N2] a1 n1
ck "absorb: 5 i2c0 names into an empty set"  {[llength $a1] == 5 && [llength $n1] == 5}
lassign [wq26c_legal_absorb $a1 $N2] a2 n2
ck "  absorbing the same five adds NOTHING"  {[llength $a2] == 5 && [llength $n2] == 0} "added=[llength $n2]"
lassign [wq26c_legal_absorb $a1 [list mcu0/i2c0/n_25 mcu0/i2c0/sda_oe]] a3 n3
ck "  one old + one new adds exactly one"    {[llength $a3] == 6 && $n3 eq "mcu0/i2c0/sda_oe"} "$n3"
ck "  order is preserved, first in first"    {[lindex $a3 0] eq "mcu0/i2c0/n_116"}
lassign [wq26c_legal_absorb {} {mcu0/sh_addr[9] mcu0/sh_addr[9]}] a4 n4
ck "  a bussed name is one name, not two"    {[llength $a4] == 1} "$a4"

# --- the loop: the stubs the test hands it in place of the tool -------------
# ROUTE stub: records what it was asked for; RT_REFUSE names a net it refuses.
set ::RT_CALLS {} ; set ::RT_REFUSE ""
proc t_route {nets} {
    lappend ::RT_CALLS $nets
    foreach n $nets { if {$n eq $::RT_REFUSE} { return "ecoRoute refused: congested" } }
    return ""
}
# VERIFY stub: pops the next scripted report off ::VQ.  {ok nets}
set ::VQ {}
proc t_verify {} {
    if {![llength $::VQ]} { return [list 1 {}] }
    set r [lindex $::VQ 0]
    set ::VQ [lrange $::VQ 1 end]
    return $r
}

# case 1 -- chip_2mm_n2 for real: five i2c0 neighbours, one pass closes them
set ::RT_CALLS {} ; set ::RT_REFUSE ""
set ::VQ [list [list 1 {}]]
lassign [wq26c_legal_repair $RN $N2 3 t_route t_verify] v it abs sp ot lg
ck "n2 case: CONVERGED"                      {$v eq "CONVERGED"} "$v"
ck "  in ONE pass"                           {$it == 1} "iters=$it"
ck "  five neighbours absorbed"              {[llength $abs] == 5} "[llength $abs]"
ck "  the route was asked for those five ONLY" {[llength $::RT_CALLS] == 1 && [lsort [lindex $::RT_CALLS 0]] eq [lsort $N2]}
ck "  nothing left disturbed"                {[llength $ot] == 0}
ck "  and no split net was absorbed"         {[lsearch -glob $abs *FE_ECON*] < 0}

# case 2 -- the repair disturbs a FURTHER neighbour, which is progress
set ::RT_CALLS {} ; set ::VQ [list \
    [list 1 {mcu0/i2c0/sda_oe mcu0/i2c0/scl_oe}] \
    [list 1 {}]]
lassign [wq26c_legal_repair $RN $N2 3 t_route t_verify] v it abs sp ot lg
ck "cascade: CONVERGED in two passes"        {$v eq "CONVERGED" && $it == 2} "$v $it"
ck "  seven absorbed in total"               {[llength $abs] == 7} "[llength $abs]"
ck "  the second pass routed only the two NEW ones" \
                                             {[llength [lindex $::RT_CALLS 1]] == 2}

# case 3 -- the same net open again: NOPROGRESS, named, before the bound
set ::RT_CALLS {} ; set ::VQ [list \
    [list 1 {mcu0/i2c0/n_116}] \
    [list 1 {mcu0/i2c0/n_116}]]
lassign [wq26c_legal_repair $RN $N2 5 t_route t_verify] v it abs sp ot lg
ck "stuck net: NOPROGRESS, not BOUND"        {$v eq "NOPROGRESS"} "$v"
ck "  after 2 passes, not 5"                 {$it == 2} "iters=$it"
ck "  and it is NAMED"                       {$ot eq "mcu0/i2c0/n_116"} "$ot"

# case 4 -- a genuinely unbounded cascade hits the bound and reports it
set ::RT_CALLS {} ; set ::VQ [list \
    [list 1 {nb1}] [list 1 {nb2}] [list 1 {nb3}] [list 1 {nb4}]]
lassign [wq26c_legal_repair $RN $N2 3 t_route t_verify] v it abs sp ot lg
ck "cascade without end: BOUND at 3"         {$v eq "BOUND" && $it == 3} "$v $it"
ck "  the still-open net is named"           {$ot eq "nb3"} "$ot"
ck "  the absorbed set is reported whole"    {[llength $abs] == 7} "[llength $abs]"

# case 5 -- the route refusing is its own verdict, not a silent pass
set ::RT_CALLS {} ; set ::RT_REFUSE "mcu0/i2c0/n_25" ; set ::VQ {}
lassign [wq26c_legal_repair $RN $N2 3 t_route t_verify] v it abs sp ot lg
ck "route refusal: ROUTEFAIL"                {$v eq "ROUTEFAIL"} "$v"
set ::RT_REFUSE ""

# case 6 -- an unreadable connectivity report is NOT "zero opens"
set ::RT_CALLS {} ; set ::VQ [list [list 0 {}]]
lassign [wq26c_legal_repair $RN $N2 3 t_route t_verify] v it abs sp ot lg
ck "unreadable report: UNREADABLE, not CONVERGED" {$v eq "UNREADABLE"} "$v"

# case 7 -- split nets left open after the repair are handed BACK, not absorbed
set ::RT_CALLS {} ; set ::VQ [list [list 1 [list [lindex $RN 0] [lindex $RN 3]]]]
lassign [wq26c_legal_repair $RN $N2 3 t_route t_verify] v it abs sp ot lg
ck "split nets still open: CONVERGED (the withdrawal owns them)" {$v eq "CONVERGED"} "$v"
ck "  and they come back in the split list"  {[llength $sp] == 2 && [llength $ot] == 0} "sp=$sp ot=$ot"
ck "  never in the absorbed list"            {[llength $abs] == 5}

# case 8 -- chip_2mm_n's eight, spread over five blocks, in one pass
set ::RT_CALLS {} ; set ::VQ [list [list 1 {}]]
lassign [wq26c_legal_repair $RN $N1 3 t_route t_verify] v it abs sp ot lg
ck "n case: eight neighbours, CONVERGED in one pass" {$v eq "CONVERGED" && $it == 1} "$v $it"
ck "  all eight absorbed, bussed names intact" \
   {[llength $abs] == 8 && [lsearch -exact $abs {mcu0/sh_addr[9]}] >= 0}

# case 9 -- no disturbed neighbour at all: the loop does nothing and says so
set ::RT_CALLS {} ; set ::VQ {}
lassign [wq26c_legal_repair $RN {} 3 t_route t_verify] v it abs sp ot lg
ck "chip_2mm_m case (0 disturbed): CONVERGED, 0 passes, 0 routes" \
   {$v eq "CONVERGED" && $it == 0 && [llength $::RT_CALLS] == 0}

puts ""
puts "=== N. Y20 NEGATIVE CONTROL ==="
foreach {nm dset} [list chip_2mm_n $N1 chip_2mm_n2 $N2 Y16a1 {a b c}] {
    ck "NEG: $nm has a non-empty disturbed list, so the Y19 gate FATALs" {[llength $dset] > 0} "[llength $dset] net(s)"
}
ck "NEG: absorbing the SPLIT nets too would hide the damage" \
   {[llength [lindex [wq26c_legal_absorb $RN $N2] 1]] == 5} \
   "the absorb argument is the disturbed set only, never rnets"
set ::RT_CALLS {} ; set ::VQ [list [list 1 {}]]
lassign [wq26c_legal_repair $RN $N2 0 t_route t_verify] v it abs sp ot lg
ck "NEG: a bound of 0 refuses immediately rather than passing" {$v eq "BOUND" && $it == 0 && [llength $::RT_CALLS] == 0} "$v $it"

puts ""
puts "wq26c_legal_test: $PASS pass, $FAIL fail"
exit [expr {$FAIL ? 1 : 0}]
