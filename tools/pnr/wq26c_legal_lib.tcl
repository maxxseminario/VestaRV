# =============================================================================
# wq26c_legal_lib.tcl -- Y12 (2026-10-03).  THE WQ26c LEGALISATION, AT SOURCE.
#
# ONE FILE, TWO HOMES (identical md5, gated by gen_chip_geometry.py's SHARED
# list), because both drivers run the same WQ26c stage.
#
# Unit-tested without Innovus and without a licence:
#     tclsh tcl/wq26c_legal_test.tcl
#
# -----------------------------------------------------------------------------
# WHAT WAS WRONG, READ OUT OF FIVE CHIP CUTS' OWN LOGS (Y12 review of Y10-2b).
#
# WQ26c inserts hold repeaters into a FULLY ROUTED database and then calls
# `refinePlace -preserveRouting true` to legalise them.  The displacement gate
# below that call FATALs when the move count is much above the number of
# repeaters inserted.  `chip_2mm_g` died there on 5062.  Y11 read the five-cut
# history as "fillers pin rows, an unpinned 40 um window lets the chip-wide call
# compact along it" and staged a scoped `-area` form (Y10-2b) against it.
#
# THE LOGS SAY SOMETHING ELSE, AND IT CHANGES WHAT HAS TO BE FIXED.  Every row
# of that table was re-read from the cut's own log, at the refinePlace call
# itself rather than at the gate:
#
#   cut        repeaters  refinePlace outcome                  real  gate
#   ---------  ---------  ----------------------------------  -----  ----
#   2mm_a p1      24      ABORTED: IMPSP-2002 density 99.3 %      0     0
#   2mm_a p2       4      ABORTED: IMPSP-2002 density 99.8 %      0     0
#   2mm_b         19      ran                                   108  3785
#   2mm_c p1      24      ABORTED: IMPSP-2002 density 99.2 %      0     0
#   2mm_c p2      15      ABORTED: IMPSP-2002 density 99.7 %      0     0
#   2mm_d p1/p2   24/5    ABORTED: IMPSP-2002 density 99.3 %      0     0
#   2mm_e         24      ran                                   119  3854
#   2mm_f p1/p2   24/5    ABORTED: IMPSP-2002 density 99.1 %      0     0
#   2mm_g         24      ran                                   182  5062
#
# (a) EVERY "moved 0" ROW IS AN ABORT, NOT A CLEAN LEGALISATION.  The detail
#     placer refuses outright above ~99 % density:
#         **ERROR: (IMPSP-2002): Density too high (99.3%), stopping detail
#                  placement.
#     a, c, d and f therefore never legalised their repeaters at all, and their
#     geometry was clean anyway -- because `wq26c_legal_pt` had already placed
#     every repeater on a row site it had verified free.  A gate that passes
#     because the tool declined to run is not a gate, and that is the first
#     thing fixed here: the OUTCOME is audited (`wq26c_legal_audit`) instead of
#     inferred from a move count.  `wq26c_legal_ran` annotates the log with the
#     refusal when Innovus returns it in the command result; it is best effort
#     and is NOT the gate, because an Innovus command usually prints to the log
#     and returns an empty string.  The audit needs no such cooperation.
#
# (b) THE GATE'S NUMBER IS ~96 % FILLER.  `Instances move:` in the same
#     refinePlace summary is 108 / 119 / 182; the gate counts 3785 / 3854 /
#     5062 because `dbGet top.insts.pt` includes FILLER and TAPEDGE.  A filler
#     cell carries no signal and no route, so moving one invalidates nothing.
#     The budget (`done + 40`) was written for real instances; it was being
#     compared against a number dominated by physical-only churn.
#     `wq26c_legal_move_census` splits the two and reports both.
#
# (c) THE REAL MOVES ARE REGION/FENCE VIOLATIONS, NOT ROW COMPACTION.
#     chip_2mm_g's refinePlace summary names the constraint outright:
#         Max displacement: 1497.00 um (mcu0/hart0/tile/FE_OFC1424_pgen_mem_1)
#           (418.6, 897) -> (1857.6, 955)
#           cell type: INVX5BA10TH, constraint:Region
#           Violation at original loc: Region/Fence Violation
#     The floorplan puts a SOFT `createRegion` on the orchestrator (hart0) to
#     keep its standard cells in the right-hand band flank.  The placer honours
#     it loosely -- the flow's own containment census measures 99.38 % in
#     chip_2mm_g -- and the residue is instances of hart0 sitting OUTSIDE the
#     flank.  CTS's `checkPlace` already prints the count:
#         Region/Fence Violation: 70     (chip_2mm_d)
#         Region/Fence Violation: 119    (chip_2mm_g)
#     Nothing between placement and WQ26c removes them, and they are ROUTED
#     where they are.  Any chip-wide detail placement on that database is then
#     entitled to teleport them into their region -- mean displacement 208 um,
#     max 1497 um -- and every one it moves leaves its nets open.  That is the
#     pt1 failure mode the gate exists to catch, arriving through the region
#     rather than through `ecoPlace`.
#
#     So the 182 are not collateral of the insertion at all.  They are a
#     PLACEMENT CONSTRAINT LEFT IN FORCE ON A ROUTED DATABASE.  The region's
#     job ended at placement and the census has already graded it;
#     `wq26c_legal_drop_groups` removes it before the post-route ECO and reads
#     back that it is gone.
#
# WHY ALL FOUR PIECES AND NOT JUST ONE.  (c) removes the demand, (a) makes the
# outcome observable, (b) makes the budget mean what it says, and Y10-2b's
# scoped `-area` form bounds the blast radius of whatever is left.  Each is
# independently true of the logs above and none of them subsumes another.
#
# Knobs:
#   PENTA_WQ26C_SCOPED_LEGAL  (default 1)  Y10-2b: one -area call per window
#   PENTA_WQ26C_DROP_REGION   (default 1)  drop region/fence groups pre-ECO
# An unreadable or non-numeric value leaves a knob ON: both are correctness
# fixes and must not quietly disarm.
# =============================================================================

# Instance-NAME prefixes that mark a physical-only cell: filler, well tap, decap.
# WQ23 arms them all under `setFillerMode -corePrefix FILLER`, and the well taps
# under `addWellTap` carry TAPEDGE; the chip_2mm_g log shows both spellings
# (`FILLER__8_6947 (FILL2A10TH)`, `TAPEDGE__1_7888 (FILLTIE2A10TH)`).  Matching
# on the NAME and not the cell is deliberate: a FILLTIE cell placed by addFiller
# as a tap is still physical-only, and a real cell is never given these names.
set ::WQ26C_LEGAL_PHYS_PREFIX {FILLER TAPEDGE FILLTIE DECAP}

# The placement-group types that must not survive into a post-route legalisation.
# `guide` is a hint the detail placer does not enforce, so it is left alone.
set ::WQ26C_LEGAL_DROP_TYPES {region fence}

set ::WQ26C_LEGAL_GROUP_PATH ""
set ::WQ26C_LEGAL_GROUP_WHY  ""

# ---------------------------------------------------------------------------
# wq26c_legal_knob -- one knob parser.  Default ON; an unreadable value is ON.
# ---------------------------------------------------------------------------
proc wq26c_legal_knob {name} {
    if {![info exists ::env($name)]} { return 1 }
    set v [string trim $::env($name)]
    if {![string is integer -strict $v]} { return 1 }
    return [expr {$v != 0}]
}
proc wq26c_legal_scoped_on {} { return [wq26c_legal_knob PENTA_WQ26C_SCOPED_LEGAL] }
proc wq26c_legal_drop_on   {} { return [wq26c_legal_knob PENTA_WQ26C_DROP_REGION] }

# ---------------------------------------------------------------------------
# wq26c_legal_is_phys -- is this instance name a filler / well tap / decap?
# ---------------------------------------------------------------------------
proc wq26c_legal_is_phys {name} {
    # The leaf name is what carries the prefix; a filler inside a tile is
    # `mcu0/hart1/FILLER__3_12`.
    set leaf [lindex [split $name /] end]
    foreach p $::WQ26C_LEGAL_PHYS_PREFIX {
        if {[string match "$p*" $leaf]} { return 1 }
    }
    return 0
}

# ---------------------------------------------------------------------------
# wq26c_legal_move_census -- the displacement census, REAL instances separated
# from physical-only ones.
#
# n0/p0 and n1/p1 are the parallel `dbGet top.insts.name` / `.pt` lists either
# side of the legalisation.  Returns
#     {real phys vanished appeared maxname maxfrom maxto}
# where `real` is the count the budget is written for.  `vanished`/`appeared`
# are non-zero only if something added or deleted cells, which a legalisation
# cannot do -- the caller treats that as fatal because the comparison is then
# meaningless.
# ---------------------------------------------------------------------------
proc wq26c_legal_move_census {n0 p0 n1 p1} {
    array set was {}
    foreach a $n0 b $p0 { set was($a) $b }
    set real 0 ; set phys 0 ; set appeared 0
    set maxname "" ; set maxfrom "" ; set maxto "" ; set maxd -1.0
    array set seen {}
    foreach a $n1 b $p1 {
        set seen($a) 1
        if {![info exists was($a)]} { incr appeared ; continue }
        if {$b eq $was($a)} { continue }
        if {[wq26c_legal_is_phys $a]} { incr phys ; continue }
        incr real
        # the displacement, for the log line -- a mean of 200 um is a teleport
        # and a mean of 0.2 um is a legalisation, and the gate's reader needs to
        # be able to tell them apart without opening the Innovus summary.
        set f [lindex [list $was($a)] 0]
        set t [lindex [list $b] 0]
        if {[llength $f] == 1} { set f [lindex $f 0] }
        if {[llength $t] == 1} { set t [lindex $t 0] }
        if {[llength $f] == 2 && [llength $t] == 2} {
            set d [expr {hypot([lindex $t 0] - [lindex $f 0], [lindex $t 1] - [lindex $f 1])}]
            if {$d > $maxd} { set maxd $d ; set maxname $a ; set maxfrom $f ; set maxto $t }
        }
    }
    set vanished 0
    foreach a $n0 { if {![info exists seen($a)]} { incr vanished } }
    array unset was ; array unset seen
    return [list $real $phys $vanished $appeared $maxname $maxfrom $maxto \
                 [expr {$maxd < 0 ? 0.0 : $maxd}]]
}

# ---------------------------------------------------------------------------
# wq26c_legal_ran -- did the detail placer actually DO anything?
#
# `refinePlace` returns cleanly after refusing to run (IMPSP-2002), so "moved 0"
# is ambiguous between "clean" and "declined".  The only reliable discriminator
# available to a Tcl caller is the command's own output, which Innovus returns
# as the result string of the catch-wrapped call.  Returns
#     {ran why}
# ran 0 with a `why` is a refusal; ran 1 means the placer ran.  An empty output
# is treated as RAN (the common case: Innovus prints to the log, not to the
# result), so this never invents a refusal -- it only recognises one.
# ---------------------------------------------------------------------------
proc wq26c_legal_ran {out} {
    foreach pat {IMPSP-2002 "Density too high" "stopping detail placement"} {
        if {[string first $pat $out] >= 0} {
            return [list 0 "refused: [string trim [lindex [split $out "\n"] 0]]"]
        }
    }
    return [list 1 ""]
}

# ---------------------------------------------------------------------------
# wq26c_legal_group_names -- the placement-constraint groups in the database.
#
# As with the route blockages (eco_frame_blk_lib), Innovus has more than one
# spelling for this collection and none errors usefully, so the candidates are
# tried in order and the first that answers wins.  Returns {ok names types};
# ok 0 means the read-back is not available, which the caller reports rather
# than treating as "there are none".
# ---------------------------------------------------------------------------
proc wq26c_legal_group_names {} {
    set ::WQ26C_LEGAL_GROUP_PATH ""
    set ::WQ26C_LEGAL_GROUP_WHY  ""
    foreach path {top.fPlan.groups top.fPlan.iGroups
                  top.fPlan.instGroups top.fPlan.pGroups} {
        if {[catch {set r [dbGet -e $path.name]}]} { continue }
        if {$r eq "0x0"} { continue }
        set t {}
        if {[catch {set t [dbGet -e $path.type]}] || $t eq "0x0"} { set t {} }
        set ::WQ26C_LEGAL_GROUP_PATH $path
        return [list 1 $r $t]
    }
    set ::WQ26C_LEGAL_GROUP_WHY "no dbGet path for placement groups on this build"
    return [list 0 {} {}]
}

# ---------------------------------------------------------------------------
# wq26c_legal_drop_groups -- remove every region/fence placement group, and
# READ BACK that it is gone.
#
# Returns {dropped residual names}.  residual > 0 means a delete silently
# missed -- the eco_frame_blk / chip_2mm_e lesson -- and residual -1 means the
# database could not be read back at all.  A group whose TYPE is unreadable is
# NOT dropped: the predicate is the type, not a name, because the two homes
# name the same region differently (`hart0` in the core, `mcu0/hart0` in the
# chip, via gen_chip_geometry.py's NAMES prefixing) and a name match would
# drift between them.
# ---------------------------------------------------------------------------
proc wq26c_legal_drop_groups {{tag ""}} {
    if {![wq26c_legal_drop_on]} {
        logPuts "### UNL STATUS ### : WQ26c -- post-route region/fence drop DISABLED (PENTA_WQ26C_DROP_REGION=0)$tag; a chip-wide legalisation may teleport region violators"
        return [list 0 0 {}]
    }
    lassign [wq26c_legal_group_names] ok names types
    if {!$ok} {
        logPuts "### UNL WARN ### : WQ26c -- cannot read the placement groups back ($::WQ26C_LEGAL_GROUP_WHY)$tag; nothing dropped"
        return [list 0 -1 {}]
    }
    if {[llength $names] == 0} {
        logPuts "### UNL STATUS ### : WQ26c -- no placement group in the database$tag (read via $::WQ26C_LEGAL_GROUP_PATH)"
        return [list 0 0 {}]
    }
    set want {} ; set keep {}
    set i 0
    foreach n $names {
        set ty ""
        if {$i < [llength $types]} { set ty [string tolower [lindex $types $i]] }
        incr i
        if {[lsearch -exact $::WQ26C_LEGAL_DROP_TYPES $ty] >= 0} {
            lappend want [list $n $ty]
        } else {
            lappend keep [list $n [expr {$ty eq "" ? "type-unreadable" : $ty}]]
        }
    }
    if {[llength $keep]} {
        logPuts "### UNL STATUS ### : WQ26c -- placement group(s) KEPT$tag: $keep (only $::WQ26C_LEGAL_DROP_TYPES are dropped)"
    }
    set dropped {}
    foreach w $want {
        lassign $w n ty
        set done 0
        foreach cmd {deleteInstGroup deleteRegion deleteFence} {
            if {![catch {$cmd $n}]} { set done 1 ; break }
        }
        if {$done} {
            lappend dropped $n
        } else {
            logPuts "### UNL WARN ### : WQ26c -- no command would drop placement group $n (type $ty)$tag"
        }
    }
    # READ BACK.  A delete that returns cleanly and removes nothing is the
    # chip_2mm_e failure mode in a different collection.
    set residual -1
    lassign [wq26c_legal_group_names] ok2 names2 types2
    if {$ok2} {
        set residual 0
        foreach n $dropped {
            if {[lsearch -exact $names2 $n] >= 0} { incr residual }
        }
    }
    logPuts "### UNL STATUS ### : WQ26c -- [llength $dropped] region/fence placement group(s) dropped before the post-route legalisation$tag: $dropped (residual $residual; want 0, -1 = not readable)"
    return [list [llength $dropped] $residual $dropped]
}

# ---------------------------------------------------------------------------
# wq26c_legal_site_clear -- is this box free of macros and of every real
# instance EXCEPT $ignore?
#
# The same test wq26c_site_free applies before an insertion, with the inserted
# cell itself excluded so it can be applied AFTER one.
# ---------------------------------------------------------------------------
proc wq26c_legal_site_clear {bx macros ignore} {
    foreach m $macros {
        if {[lindex $m 0] eq $ignore} { continue }
        if {[wq26c_isect $bx [lindex $m 1]]} { return [list 0 "inside macro [lindex $m 0]"] }
    }
    lassign $bx qx0 qy0 qx1 qy1
    set q [list [expr {$qx0 - 0.001}] [expr {$qy0 - 0.001}] \
                [expr {$qx1 + 0.001}] [expr {$qy1 + 0.001}]]
    foreach ip [dbQuery -area $q -objType inst] {
        set nm [dbGet $ip.name -e]
        if {$nm eq $ignore} { continue }
        if {[wq26c_legal_is_phys $nm]} { continue }
        set ib [wq26c_box4 $ip]
        if {[llength $ib] != 4} { continue }
        if {[wq26c_isect $bx $ib]} { return [list 0 "overlaps $nm" ] }
    }
    return [list 1 ""]
}

# ---------------------------------------------------------------------------
# wq26c_legal_on_row -- does this box sit on a standard-cell row?
#
# The box bottom must coincide with a row bottom (one manufacturing grid step
# of tolerance) and the box must lie inside that row's x span.  A repeater that
# is off-row is what the legalisation exists to fix, so it is the third arm of
# the audit.
# ---------------------------------------------------------------------------
proc wq26c_legal_on_row {bx rows {tol 0.002}} {
    lassign $bx x0 y0 x1 y1
    foreach rb $rows {
        lassign $rb rx0 ry0 rx1 ry1
        if {abs($y0 - $ry0) > $tol} { continue }
        if {$x0 < $rx0 - $tol || $x1 > $rx1 + $tol} { continue }
        return 1
    }
    return 0
}

# ---------------------------------------------------------------------------
# wq26c_legal_audit -- every inserted repeater must be LEGALLY PLACED.
#
# This is what makes "the legalisation moved 0 instances" trustworthy.  In
# chip_2mm_a / _c / _d / _f that line meant the detail placer had declined to
# run; the cuts were clean only because the site finder had already chosen free
# row sites.  The audit asserts that outcome instead of inferring it.
#
# `insts` is the list of instance names the insertion created.  Returns a list
# of {inst reason} for every one that is NOT legally placed; an empty list is a
# pass.
# ---------------------------------------------------------------------------
# [FP23C 2026-12-03] THE ROW-ORIENTATION ARM.  A cell whose orientation does not match its row's puts its VDD/VSS
# rails onto the abutting rows' rails.  fp23b ECO1 measured it: the site finder put DLY2X0P5MA10TH R0 on the FS row
# at y 697 (373.44,698.0), the audit passed it (free site, on a row), Y13b skipped the legalisation, and verifyGeometry
# read 2 new M1 "Pin of Cell FILLER_* & Pin of Cell <repeater>" shorts at y 697.0 and 699.0 -- WQ27 stopped the cut.
# An orientation mismatch is now an audit failure, which sends the repeater through the scoped legalisation.
proc wq26c_legal_orient_match {iorient rorient} {
    set io [string toupper $iorient] ; set ro [string toupper $rorient]
    set n {R0 N MY FN} ; set s {MX FS R180 S}
    if {$ro in $n} { return [expr {$io in $n}] }
    if {$ro in $s} { return [expr {$io in $s}] }
    return 1
}
proc wq26c_legal_unbox {b} { for {set i 0} {$i < 4 && [llength $b] == 1} {incr i} { set b [lindex $b 0] } ; return $b }
# -> the orientation of the row whose bottom is the cell's bottom and which spans it; "" when the database gives none
proc wq26c_legal_row_orient {bx {tol 0.002}} {
    if {![info exists ::WQ26C_ROWOR]} {
        set ::WQ26C_ROWOR {}
        set bs [dbGet -e top.fPlan.rows.box] ; set os [dbGet -e top.fPlan.rows.orient]
        if {[llength $bs] == [llength $os]} {
            foreach b $bs o $os { set b [wq26c_legal_unbox $b] ; if {[llength $b] == 4} { lappend ::WQ26C_ROWOR [list $b $o] } }
        }
    }
    lassign $bx x0 y0 x1 y1
    foreach r $::WQ26C_ROWOR {
        lassign [lindex $r 0] rx0 ry0 rx1 ry1
        if {abs($y0 - $ry0) > $tol || $x0 < $rx0 - $tol || $x1 > $rx1 + $tol} { continue }
        return [lindex $r 1]
    }
    return ""
}
proc wq26c_legal_audit {insts macros rows} {
    set bad {}
    foreach nm $insts {
        set ip [dbGet -p top.insts.name $nm -e]
        if {$ip eq "" || $ip eq "0x0"} {
            lappend bad [list $nm "no such instance after legalisation"]
            continue
        }
        set bx [wq26c_box4 $ip]
        if {[llength $bx] != 4} {
            lappend bad [list $nm "no readable box"]
            continue
        }
        lassign [wq26c_legal_site_clear $bx $macros $nm] okc why
        if {!$okc} { lappend bad [list $nm $why] ; continue }
        if {![wq26c_legal_on_row $bx $rows]} {
            lappend bad [list $nm "off-row at [format %.3f [lindex $bx 0]],[format %.3f [lindex $bx 1]]"]
            continue
        }
        set ro [wq26c_legal_row_orient $bx] ; set io [dbGet -e $ip.orient]
        if {$ro ne "" && $io ne "" && ![wq26c_legal_orient_match $io $ro]} {
            lappend bad [list $nm "orientation $io on a $ro row at [format %.3f [lindex $bx 0]],[format %.3f [lindex $bx 1]]"]
        }
    }
    return $bad
}

# ---------------------------------------------------------------------------
# Y13 (2026-10-03) -- DID THE SELECTED-NET ROUTE ACTUALLY CLOSE THE SPLITS?
#
# `ecoRoute` reports by LOG LINE and returns "".  chip_2mm_h attempt 2 is the
# measurement: the per-batch selected-net call printed `Complete Detail
# Routing`, raised nothing, returned "", and the `ecoRoute -fix_drc` after it
# then said `There were 14 open nets and ecoRoute -fix_drc will not route these
# nets` -- one per inserted repeater -- and refused.  A `catch` cannot see that.
#
# THE WIRE COUNT IS NOT THE PREDICATE EITHER, and that was measured too (Y13
# probe on the core c7 signoff database, log/y13probe2.console):
# `ecoAddRepeater -term` SPLITS THE EXISTING ROUTING, so both halves already
# carry wires the instant the split is made (2 and 3 on
# FE_ECON21264_..._arb_scfail_1 / FE_ECON21277_..., before any route).  A net
# with wires can still be open.
#
# So the predicate is the tool's own connectivity check, scoped to regular
# nets: `verifyConnectivity -type regular`.  On the same probe it answered
# `Found no problems or warnings.` in under a second after the group route, and
# the following `ecoRoute -fix_drc` passed -- i.e. it agrees with -fix_drc and
# says so BEFORE the stage has to die of it.
#
# wq26c_legal_vc_opens reads that report and returns {ok nets}:
#   ok    0 if the report has no Begin/End Summary block (did not run), else 1.
#         Zero opens parsed out of an unreadable report is a DID-NOT-RUN.
#   nets  the net names carrying a REAL connectivity problem.  `dangling Wire`
#         lines are EXCLUDED: that class is the adjudicated zero-length PG stub
#         (WQ27b counts 41 of them on chip_2mm_h and waives them), and it is not
#         an open.
# ---------------------------------------------------------------------------
proc wq26c_legal_vc_opens {path} {
    if {[catch {open $path r} fp]} { return [list 0 {}] }
    set txt [read $fp]
    close $fp
    if {![string match "*Begin Summary*" $txt]} { return [list 0 {}] }
    set out {}
    foreach line [split $txt "\n"] {
        if {![string match "Net *" $line]} { continue }
        # the adjudicated class, and the only one that is not an open
        if {[string match "*dangling Wire*" $line]} { continue }
        # `Net <name>, Pin Pin: ...` or `Net <name>: has ...`; a bussed name
        # carries [] and must come through verbatim, so the capture is lazy and
        # stops at the first `, Pin` or `: `.
        if {![regexp {^Net (.+?)(?:, Pin |: )} $line -> nm]} { continue }
        set nm [string trimright $nm ,:]
        if {[lsearch -exact $out $nm] < 0} { lappend out $nm }
    }
    return [list 1 $out]
}
proc wq26c_legal_withdraw_on {} { return [wq26c_legal_knob PENTA_WQ26C_WITHDRAW] }

# ---------------------------------------------------------------------------
# Y13b (2026-10-03) -- THE MOVER THAT MATTERS IS THE ONE THAT WAS NOT INSERTED.
#
# chip_2mm_i attempt 1 is the measurement.  The scoped `refinePlace
# -preserveRouting true -area <40 um box>` moved **61 REAL instances, worst
# 2.6 um**, the displacement budget (`done + 40` = 64) PASSED it, every one of
# the 24 inserted repeaters audited LEGAL, all 24 per-insertion routes CLOSED
# their splits -- and the post-route connectivity check then found **100 regular
# nets open, 0 of them split nets and 100 of them neighbours**, every one inside
# the five `mcu0/timer1` insertion windows at x 419-500 / y 1180-1222:
#
#   Net mcu0/timer1/FE_PHN21204_regs_q_2_8: has regular routing with opens at
#       (423.700, 1205.900) (428.500, 1207.500)
#   Net mcu0/timer1/FE_PHN21204_regs_q_2_8: dangling Wire at (428.500, 1207.500)
#
# The mechanism is the filler sandwich.  `deleteFiller -prefix FILLER` runs
# before the insertion, so the rows inside the window have gaps; a detail
# placement on that window COMPACTS it, and every already-routed cell it slides
# leaves its route behind.  `-preserveRouting true` preserves the routing it can
# and moves the cell anyway.
#
# So the budget was measuring the wrong population.  A moved REPEATER is
# harmless -- its two split nets are re-routed by this stage by construction --
# and a moved NEIGHBOUR is damage the stage does not repair.  The census
# therefore separates them, and the gate is zero on the second.
# ---------------------------------------------------------------------------
proc wq26c_legal_move_census2 {n0 p0 n1 p1 {ignore {}}} {
    array set was {}
    foreach a $n0 b $p0 { set was($a) $b }
    array set ign {}
    foreach a $ignore { set ign($a) 1 }
    set real 0 ; set phys 0 ; set appeared 0 ; set realother 0
    set maxname "" ; set maxfrom "" ; set maxto "" ; set maxd -1.0
    set othname "" ; set othd -1.0
    array set seen {}
    foreach a $n1 b $p1 {
        set seen($a) 1
        if {![info exists was($a)]} { incr appeared ; continue }
        if {$b eq $was($a)} { continue }
        if {[wq26c_legal_is_phys $a]} { incr phys ; continue }
        incr real
        set f [lindex [list $was($a)] 0]
        set t [lindex [list $b] 0]
        if {[llength $f] == 1} { set f [lindex $f 0] }
        if {[llength $t] == 1} { set t [lindex $t 0] }
        set d -1.0
        if {[llength $f] == 2 && [llength $t] == 2} {
            set d [expr {hypot([lindex $t 0] - [lindex $f 0], [lindex $t 1] - [lindex $f 1])}]
            if {$d > $maxd} { set maxd $d ; set maxname $a ; set maxfrom $f ; set maxto $t }
        }
        if {![info exists ign($a)]} {
            incr realother
            if {$d > $othd} { set othd $d ; set othname $a }
        }
    }
    set vanished 0
    foreach a $n0 { if {![info exists seen($a)]} { incr vanished } }
    array unset was ; array unset seen ; array unset ign
    return [list $real $phys $vanished $appeared $maxname $maxfrom $maxto \
                 [expr {$maxd < 0 ? 0.0 : $maxd}] $realother $othname \
                 [expr {$othd < 0 ? 0.0 : $othd}]]
}
proc wq26c_legal_skip_on {} { return [wq26c_legal_knob PENTA_WQ26C_SKIP_LEGAL] }

# ===========================================================================
# Y20 (2026-10-05) -- THE DISTURBED-NEIGHBOUR REPAIR PASS.
#
# THE MEASUREMENT THIS IS WRITTEN FOR.  Three chip cuts have now died at the
# WQ26c post-route connectivity gate on nets the stage was never given:
#
#   cut            deltas carried              disturbed  where
#   chip_2mm_m     --                              0      --
#   Y16 attempt 1  raised CTS trunk + DRC ECO     21      13 of them in mcu0/i2c1
#   chip_2mm_n     analog PG straps + DRC ECO      8      sh_addr, clint_mtip, afe3 ...
#   chip_2mm_n2    analog PG straps                5      ALL FIVE in mcu0/i2c0
#
# The controlled pair (n with PENTA_DRCECO=1, n2 with 0, nothing else moved)
# exonerated the DRC ECO branch: the cause is that `ecoRoute` with
# `-routeSelectedNetOnly true` has no licence to rip anything, so in a congested
# block it takes the room it needs from a neighbour's wire and leaves that
# neighbour open.  chip_2mm_m reporting 0 is the accident, not the rule.
#
# WHY REPAIR RATHER THAN REFUSE.  Y19's gate was right to refuse -- a net this
# stage never split cannot be answered by withdrawing a repeater, and a global
# `ecoRoute` is the measured cause of the setup collateral the whole scoped
# recipe exists to avoid (attempts 8/8b/9: dbg_unavail[0]'s driver delay tripled
# on every run that called one).  But the stage already knows the names, and it
# already knows how to route a selected set.  So it repairs what it disturbed,
# with exactly the same instrument, and the gate moves to "still disturbed after
# N bounded passes".
#
# WHY THE BOUND IS ON THE SET AND NOT ONLY ON THE COUNT.  Routing an absorbed
# neighbour can disturb a further one; that is progress and the loop should take
# it.  What is NOT progress is a pass whose disturbed list adds no NEW name --
# the same net open again after being routed means the router cannot serve it,
# and another pass will do the same thing.  So the loop refuses on a set that
# stops growing as well as on the pass count, and names the nets either way.
#
# wq26c_legal_absorb -- the set union, order-preserving, no duplicates.
#   returns {next added}
# ===========================================================================
proc wq26c_legal_absorb {sel add} {
    set out $sel
    set new {}
    foreach n $add {
        if {[lsearch -exact $out $n] >= 0} { continue }
        lappend out $n
        lappend new $n
    }
    return [list $out $new]
}

# ---------------------------------------------------------------------------
# PENTA_WQ26C_REPAIR         (default 1)  absorb and re-route, or refuse as Y19
# PENTA_WQ26C_REPAIR_PASSES  (default 3)  the bound; a non-numeric or < 1 value
#                                         takes the default, because a
#                                         correctness loop must not quietly
#                                         become a no-op.
# ---------------------------------------------------------------------------
proc wq26c_legal_repair_on {} { return [wq26c_legal_knob PENTA_WQ26C_REPAIR] }
proc wq26c_legal_repair_max {} {
    if {![info exists ::env(PENTA_WQ26C_REPAIR_PASSES)]} { return 3 }
    set v [string trim $::env(PENTA_WQ26C_REPAIR_PASSES)]
    if {![string is integer -strict $v] || $v < 1} { return 3 }
    return $v
}

# ---------------------------------------------------------------------------
# wq26c_legal_repair -- the loop itself, with the tool calls handed in as
# command prefixes so the SAME code is what the unit test exercises.
#
#   rnets      the split nets THIS STAGE created (already routed; never absorbed)
#   dist       the neighbour nets the first scoped route left open
#   maxiter    the pass bound
#   routecmd   <prefix> ; called as `{*}$routecmd <netlist>` -> "" or an error string
#   verifycmd  <prefix> ; called as `{*}$verifycmd` -> {ok netlist}, the
#              wq26c_legal_vc_opens contract
#
# returns {verdict iters absorbed split other log} with verdict one of
#   CONVERGED   no disturbed neighbour left (split nets may remain -- the
#               caller's withdrawal owns those)
#   BOUND       maxiter passes spent and neighbours are still open
#   NOPROGRESS  a pass whose disturbed list added no new name
#   ROUTEFAIL   the scoped route refused
#   UNREADABLE  the connectivity report did not run
# ---------------------------------------------------------------------------
proc wq26c_legal_repair {rnets dist maxiter routecmd verifycmd} {
    set absorbed {}
    set iters 0
    set other $dist
    set split {}
    set log {}
    while {[llength $other]} {
        if {$iters >= $maxiter} {
            lappend log "bound $maxiter reached with [llength $other] neighbour(s) still open"
            return [list BOUND $iters $absorbed $split $other $log]
        }
        incr iters
        lassign [wq26c_legal_absorb $absorbed $other] absorbed added
        if {![llength $added]} {
            lappend log "pass $iters: the selected set did not grow -- [llength $other] net(s) open again after being routed"
            return [list NOPROGRESS $iters $absorbed $split $other $log]
        }
        lappend log "pass $iters: absorbing [llength $added] neighbour(s) into the selected set: $added"
        set rr [{*}$routecmd $added]
        if {$rr ne ""} {
            lappend log "pass $iters: the scoped route refused ($rr)"
            return [list ROUTEFAIL $iters $absorbed $split $other $log]
        }
        lassign [{*}$verifycmd] vok vnets
        if {!$vok} {
            lappend log "pass $iters: the connectivity report carries no Begin/End Summary block"
            return [list UNREADABLE $iters $absorbed $split $other $log]
        }
        set split {}
        set other {}
        foreach n $vnets {
            if {[lsearch -exact $rnets $n] >= 0} { lappend split $n } else { lappend other $n }
        }
        lappend log "pass $iters: [llength $vnets] net(s) with a problem -- [llength $split] split, [llength $other] neighbour(s)"
    }
    lappend log "converged after $iters pass(es), [llength $absorbed] absorbed net(s)"
    return [list CONVERGED $iters $absorbed $split $other $log]
}

# ---------------------------------------------------------------------------
# The two tool callbacks.  They are the ONLY part of the repair that needs
# Innovus, which is why they are three lines each and the loop above is not.
# `wq26c_route_selected` is the project's canonical selected-net recipe, the
# same one the stage uses for the split nets: deselectAll / selectNet each /
# -routeSelectedNetOnly true / ecoRoute / mode back / deselectAll.  NOT
# `routeDesign` (attempt 10: it left 1202 open nets including a clock net) and
# NOT a bare `ecoRoute` (attempts 8/8b/9: setup collateral).
# ---------------------------------------------------------------------------
proc wq26c_route_selected {nets} {
    deselectAll
    foreach n $nets {
        if {[catch {selectNet $n} r]} {
            deselectAll
            return "selectNet $n failed: $r"
        }
    }
    setNanoRouteMode -routeSelectedNetOnly true
    set err ""
    if {[catch {ecoRoute} r]} { set err "ecoRoute refused: $r" }
    setNanoRouteMode -routeSelectedNetOnly false
    deselectAll
    return $err
}
proc wq26c_verify_regular {{path "rpt/wq26c_repair_check.rpt"}} {
    if {[catch {verifyConnectivity -type regular -error 100000 -warning 1000 -report $path} e]} {
        return [list 0 {}]
    }
    return [wq26c_legal_vc_opens $path]
}
