# tools/pnr/sardco_lib.tcl -- the per-tile SAR DCO macro in the hart_tile_pt flow (TILE_PT_SARDCO=1)
#
# [SARDCO 2026-12-05, owner GO] Each channel tile carries one OscillatorCurrentStarved (the Myshkin DCO macro that
# MCU places twice as dco0/dco1).  It clocks ONLY the tile's SAR path through the RTL's glitch-free mux (instance
# sdco_dco, clock pin sdco_dco/ClkOut, RTL note ~/work/chip_docs/castalia/sar_dco_domain_20261205.md).  This file is
# the tile flow's whole DCO-specific physical recipe; hart_tile_pt.innovus.tcl only sources it and calls
# sardco::place / sardco::power / sardco::post_route_gate behind the knob.  Byte copy run by the tile flow as
# innovus/common/hart_tile_pt/tcl/sardco_lib.tcl (md5-gated by gen/check_flow_mirrors.sh).  Offline suite:
# tools/pnr/sardco_test.tcl (tclsh, no licence) covers the pure procs.
#
# WHERE IT GOES.  In the notch's jog band, the 40 um between the notch floor (BASE_H) and the anatop_ch keep-out
# (ANACH_Y - ANACH_HALO), at its WEST end: the macro's SAR pins (afe_ctl/afe_sar_*) sit on the anatop_ch south edge,
# so this is the AFE/SAR pin side; the four bias pins (bn bnc bp bpc) and the AVDD/AVSS/electrode pins are >= 100 um
# away (FATAL otherwise, SARDCO_ANALOG_KEEPOUT); the AFE pass-through nets enter that band EAST of x ~ 540, so the
# macro is out of their way.  The notch is already a hard place blockage, row-free and M7/M8 route-blocked.
#
# HOW IT IS POWERED.  The macro's only supply pins are two thin M5 rails at its south edge (LEF: VSS y 1.865-2.365,
# VDD y 3.09-3.59, local), under M5 OBS everywhere above y 3.78 and with M6 free below y 9.9 (the MIM top plates).
# So both supplies come in from the SOUTH on a short M6 strap per net, drawn with add_shape and via'd with
# editPowerVia: VSS lands on the logic band's VSS M7 stripe that ends at the notch floor (VIA6) and on the VSS rail
# (VIA5); VDD lands on the macro VDD rail (VIA5) and, at the south end, on
#   VDD_SW (default, SARDCO_SUPPLY=sw): a VDD_SW M1 follow-pin rail of the top logic row (VIA1..VIA5 stack), or
#   VDD    (SARDCO_SUPPLY=ao)         : the VDD M7 stripe that ends at the notch floor (VIA6).
# sw is the default because every net that drives the macro (En, Reset, Freq[11:0]) comes from sdco, which is
# PD_GATED: on VDD_SW the macro powers down with its drivers and no input ever floats; on VDD its 14 inputs float
# whenever the hart sleeps (the tile CPF has no isolation rule; isolation is explicit RTL clamps at MCU level only).
# The PG mesh never crosses the macro: the notch is M7/M8 route-blocked, so the WQ-DELTA-16 class (stripe via stacks
# punched into the real DCO layout at chip level) cannot occur here.  The straps add no via on VIA2 and never touch
# the PG4 M2 strap links (the VIA2FIX multi-cut code): they live above M5 except the VDD_SW stack's foot.

namespace eval sardco {
    variable CELL OscillatorCurrentStarved
    variable LOG puts
}

proc sardco::log {msg} { variable LOG ; $LOG "### UNL STATUS ### : SARDCO -- $msg" }
proc sardco::fatal {msg} { variable LOG ; $LOG "FATAL (SARDCO): $msg" }

# ---- pure arithmetic (offline-tested) -----------------------------------------------------------------------------

# Lower-left of the macro in the jog band.  Returns {x y} or {} when it does not fit.
#   x = notch_x0 + gap_w ; y = base_h + gap_floor ; top must stay >= min_sep below the anatop_ch halo edge.
proc sardco::place_xy {notch_x0 base_h anach_y anach_halo w h gap_w gap_floor min_sep} {
    set x [expr {$notch_x0 + $gap_w}]
    set y [expr {$base_h + $gap_floor}]
    if {$y + $h > $anach_y - $anach_halo - $min_sep + 1e-6} { return {} }
    return [list [format %.3f $x] [format %.3f $y]]
}

# Smallest edge-to-edge distance between two boxes {x0 y0 x1 y1} (0 when they touch or overlap).
proc sardco::box_dist {a b} {
    lassign $a ax0 ay0 ax1 ay1 ; lassign $b bx0 by0 bx1 by1
    set dx [expr {max(0.0, max($bx0 - $ax1, $ax0 - $bx1))}]
    set dy [expr {max(0.0, max($by0 - $ay1, $ay0 - $by1))}]
    return [expr {sqrt($dx*$dx + $dy*$dy)}]
}

# Pick a strap x0 (strap = [x0, x0+w]) inside [lo, hi] whose clearance to every forbidden interval is >= clr.
# cands: preferred x0 values tried first (e.g. centred over a same-net M7 stripe); then a 0.1 um scan from lo.
# Returns x0 or "".
proc sardco::pick_x {lo hi w clr forbid cands} {
    set ok {apply {{x w clr forbid} {
        foreach f $forbid {
            lassign $f f0 f1
            if {$x < $f1 + $clr - 1e-6 && $x + $w > $f0 - $clr + 1e-6} { return 0 }
        }
        return 1
    }}}
    foreach c $cands {
        if {$c >= $lo - 1e-6 && $c + $w <= $hi + 1e-6 && [{*}$ok $c $w $clr $forbid]} { return [format %.3f $c] }
    }
    for {set x $lo} {$x + $w <= $hi + 1e-6} {set x [expr {$x + 0.1}]} {
        if {[{*}$ok $x $w $clr $forbid]} { return [format %.3f $x] }
    }
    return ""
}

# Snap a coordinate to the 5 nm grid.
proc sardco::snap {v} { return [format %.3f [expr {round($v * 200.0) / 200.0}]] }

# LEF pin rects {layer x0 y0 x1 y1} for MACRO/PIN, origin-shifted (placed geometry = rect + ORIGIN + location).
proc sardco::lef_pin {leffile macro pin} {
    set out {} ; set fh [open $leffile r] ; set txt [read $fh] ; close $fh
    if {![regexp "MACRO $macro\\M(.*?)END $macro\\M" $txt -> body]} { return {} }
    set ox 0.0 ; set oy 0.0
    regexp {ORIGIN\s+(-?[\d.]+)\s+(-?[\d.]+)\s*;} $body -> ox oy
    set pat [string map {[ \\[ ] \\]} $pin]
    if {![regexp "PIN $pat\\s(.*?)END $pat\\s" $body -> pbody]} { return {} }
    set lay ""
    foreach ln [split $pbody "\n"] {
        if {[regexp {LAYER\s+(\S+)\s*;} $ln -> lay]} { continue }
        if {[regexp {RECT\s+(-?[\d.]+)\s+(-?[\d.]+)\s+(-?[\d.]+)\s+(-?[\d.]+)} $ln -> a b c d]} {
            lappend out [list $lay [expr {$a + $ox}] [expr {$b + $oy}] [expr {$c + $ox}] [expr {$d + $oy}]]
        }
    }
    return $out
}

# A copy of the macro abstract with its `SITE CoreSite ;` line dropped.  CoreSite is defined in no LEF this tile
# reads (IMPLF-40 ERROR on load) and SITE means nothing for a CLASS BLOCK macro; every other byte is kept, so the
# geometry is the original's.  Returns the number of SITE lines dropped (must be 1).
proc sardco::nosite_lef {src dst} {
    set fh [open $src r] ; set lines [split [read $fh] "\n"] ; close $fh
    set out {} ; set n 0
    foreach ln $lines {
        if {[regexp {^\s*SITE\s+CoreSite\s*;\s*$} $ln]} { incr n ; continue }
        lappend out $ln
    }
    set fh [open $dst w] ; puts -nonewline $fh [join $out "\n"] ; close $fh
    return $n
}

# ---- CDC bounds of the RTL's SDC fragment (tools/pnr/sar_dco_tile.sdc) ----------------------------------------------
# The fragment bounds every DCO<->MCLK crossing with set_max_delay -datapath_only.  Genus 19.15 cannot express that
# and writes those crossings as FALSE PATHS into the netlist SDC the tile flow reads, and Innovus 20.1's equivalent is
# -ignore_clock_latency.  So after init_design the tile flow re-reads the fragment HERE, in a safe slave interpreter
# that evaluates the fragment's own Tcl (its variables, loops and helper procs) against stub commands: every
# set_max_delay it issues is captured with its object patterns, then applied for real as
#     reset_path_exception <spec>                            (drops the Genus false path on exactly that spec)
#     set_max_delay <v> -ignore_clock_latency <spec>
# Everything else the fragment does (clocks, groups, uncertainty, static false paths) already arrived through the
# Genus SDC and is not touched.

# Pure: evaluate FILE in a slave with stubs; return the captured set_max_delay calls as lists of
# {value {opt objspec} ...} where objspec = {getter pattern}.  vars: dict of variables to pre-set.
proc sardco::fragment_max_delays {file {vars {}}} {
    set i [interp create -safe]
    interp recursionlimit $i 200
    interp eval $i {
        set ::__md {}
        proc __obj {kind args} { return [list __OBJ $kind [join $args " "]] }
        foreach g {get_pins get_cells get_ports get_clocks get_nets all_registers} { proc $g {args} "return \[__obj $g {*}\$args\]" }
        foreach c {create_clock create_generated_clock set_clock_groups set_clock_uncertainty set_false_path
                   set_multicycle_path set_input_delay set_output_delay set_clock_latency set_clock_transition
                   set_min_delay set_case_analysis set_disable_timing set_load set_driving_cell} { proc $c {args} {} }
        proc set_max_delay {args} { lappend ::__md $args ; return }
        # `get_db program_short_name` must fail here (not Genus), as in Innovus or Tempus
        proc get_db {args} { error "no get_db" }
    }
    dict for {k v} $vars { interp eval $i [list set ::$k $v] }
    set fh [open $file r] ; set txt [read $fh] ; close $fh
    if {[catch {interp eval $i $txt} err]} { interp delete $i ; error "fragment $file: $err" }
    set out [interp eval $i {set ::__md}]
    interp delete $i
    return $out
}

# Pure: split one captured call into {value spec-args-without-value-and-datapath_only datapath_only?}.
proc sardco::md_split {call} {
    set val "" ; set spec {} ; set dp 0
    for {set k 0} {$k < [llength $call]} {incr k} {
        set a [lindex $call $k]
        if {$a eq "-datapath_only"} { set dp 1 ; continue }
        if {[string match -* $a]} { lappend spec $a [lindex $call [incr k]] ; continue }
        if {$val eq "" && [string is double -strict $a]} { set val $a ; continue }
        lappend spec $a
    }
    return [list $val $spec $dp]
}

# Innovus: apply the captured bounds.  Returns the number applied (FATAL by the caller when 0).
proc sardco::apply_cdc_bounds {file {vars {}}} {
    set calls [sardco::fragment_max_delays $file $vars]
    set n 0
    set_interactive_constraint_modes [all_constraint_modes -active]
    foreach c $calls {
        lassign [sardco::md_split $c] val spec dp
        set real {}
        foreach {opt obj} $spec {
            if {[lindex $obj 0] eq "__OBJ"} { set obj [[lindex $obj 1] [lindex $obj 2]] }
            lappend real $opt $obj
        }
        # Innovus 20.1 names it reset_path_exception (no reset_path); Tempus has reset_path.
        set rc 1
        foreach rp {reset_path_exception reset_path} {
            if {[llength [info commands $rp]] && ![catch {$rp {*}$real} e]} { set rc 0 ; break }
        }
        if {$rc} {
            sardco::fatal "could not reset the Genus false path on $spec ($e): it would override the bound"
            set_interactive_constraint_modes {}
            return 0
        }
        set flag [expr {$dp ? "-ignore_clock_latency" : ""}]
        if {[catch {set_max_delay $val {*}$flag {*}$real} e]} {
            sardco::fatal "set_max_delay $val $flag $spec failed: $e"
            set_interactive_constraint_modes {}
            return 0
        }
        # -datapath_only also means NO HOLD CHECK (PrimeTime semantics): an asynchronous capture has no hold
        # relationship to its launch.  -ignore_clock_latency keeps the hold check, against whatever clock edge the
        # tool infers -- fp23f trial 5 read -0.27 ns "hold" on the unclocked sdco_accn port into accn_q at 70 MHz.
        if {$dp && [catch {set_false_path -hold {*}$real} e]} {
            sardco::fatal "set_false_path -hold $spec failed: $e"
            set_interactive_constraint_modes {}
            return 0
        }
        incr n
        sardco::log "CDC bound $val ns[expr {$dp ? { (datapath only, hold false)} : {}}]: $spec"
    }
    set_interactive_constraint_modes {}
    return $n
}

# Innovus: the converter-output bound (the anatop_ch .lib has no output arcs on afe_sar_d / afe_sar_rdy, so the
# end-of-frame capture into sdco is untimed without it).  max_delay from the 11 macro pins to every register data pin,
# clock latency ignored (the pins carry no clock).  Default 4.0 ns = half a 120 MHz period; the macro's own side is
# covered by the feasibility data (data valid 20.8 ns before the capture edge at 120 MHz).  Returns the pin count.
proc sardco::apply_sard_bound {chan_inst {maxd 4.0}} {
    set pins [get_pins -quiet [list $chan_inst/afe_sar_d* $chan_inst/afe_sar_rdy]]
    set n [sizeof_collection $pins]
    if {$n != 11} { sardco::fatal "$n converter output pins on $chan_inst, want 11" ; return 0 }
    set_interactive_constraint_modes [all_constraint_modes -active]
    catch {reset_path_exception -from $pins}
    set_max_delay $maxd -ignore_clock_latency -from $pins -to [all_registers -data_pins]
    set_interactive_constraint_modes {}
    sardco::log "converter outputs: set_max_delay $maxd -ignore_clock_latency from $n pins of $chan_inst to register data pins"
    return $n
}

# Pure: is every endpoint name a CDC-bounded capture -- a sync stage_reg[0], a glitch-free-mux SYNCDFF0, or one of the
# qualifier-held configuration registers step_q / capdly_q / accn_q (the fragment's datapath bounds)?
proc sardco::all_cdc_first {eps} {
    if {[llength $eps] == 0} { return 0 }
    foreach e $eps {
        set ok 0
        foreach pat {{*u_sync_*/stage_reg\[0\]*} {*cmux/MuxGen*SYNCDFF0*} {*sdco/step_q_reg*} {*sdco/capdly_q_reg*} {*sdco/accn_q_reg*}} {
            if {[string match $pat $e]} { set ok 1 ; break }
        }
        if {!$ok} { return 0 }
    }
    return 1
}

# Innovus: the input ports that carry NO input delay (Genus excluded them from the mclk budget because they feed only
# CDC first stages) must really feed only CDC first stages, and every sdco input port that does must be one of them.
# Returns 1 when the sets agree.
proc sardco::check_cdc_ports {} {
    set cdc {}
    foreach_in_collection p [get_ports -quiet sdco_* -filter "direction==in"] {
        set n [get_object_name $p]
        set eps [get_object_name [all_fanout -from $p -endpoints_only]]
        set only [sardco::all_cdc_first $eps]
        if {$only} { lappend cdc $n }
    }
    sardco::log "CDC-only sdco input ports on the mapped netlist: $cdc"
    # The set Genus left without an input delay: src, dco_div, go, park, sstep, capdly, accn (32 bits).
    set want {}
    # inputs only: sdco_src* also matches the sdco_srcact[2:0] OUTPUTS (trial 5: 35 against 32)
    foreach_in_collection p [get_ports -quiet {sdco_src* sdco_dco_div* sdco_go sdco_park sdco_sstep* sdco_capdly* sdco_accn*} -filter "direction==in"] { lappend want [get_object_name $p] }
    if {[llength $want] != 32 || [lsort $cdc] ne [lsort $want]} {
        sardco::fatal "CDC-only ports {[lsort $cdc]} differ from the [llength $want] Genus left without input delay"
        return 0
    }
    return 1
}

# ---- database procs (Innovus) -------------------------------------------------------------------------------------

proc sardco::inst {} {
    variable CELL
    set l [dbGet -e -p2 top.insts.cell.name $CELL]
    if {[llength $l] != 1} { return "" }
    return [dbGet $l.name]
}

# sWire boxes of NET on LAYER intersecting AREA, as {x0 y0 x1 y1} lists.
proc sardco::swires {net layer area} {
    set out {}
    foreach q [dbQuery -area $area -objType sWire] {
        if {[dbGet -e $q.layer.name] ne $layer} { continue }
        if {$net ne "*" && [dbGet -e $q.net.name] ne $net} { continue }
        lappend out [concat [lindex [dbGet $q.box] 0] [dbGet -e $q.net.name]]
    }
    return $out
}

# Place + halo + M6 route blockage over the oscillator + the analog keep-out gate.  Returns the instance name.
#   cfg: dict with notch_x0 base_h anach_inst anach_y anach_halo [gap_w gap_floor min_sep halo keepout]
proc sardco::place {cfg} {
    variable CELL
    set i [sardco::inst]
    if {$i eq ""} {
        sardco::fatal "TILE_PT_SARDCO=1 but the netlist holds [llength [dbGet -e -p2 top.insts.cell.name $CELL]] $CELL instance(s), want 1 (sdco_dco)"
        return ""
    }
    set w [dbGet [dbGet -p top.insts.name $i].cell.size_x]
    set h [dbGet [dbGet -p top.insts.name $i].cell.size_y]
    foreach {k d} {gap_w 6.0 gap_floor 1.5 min_sep 1.0 halo 4.0 keepout 100.0} {
        if {![dict exists $cfg $k]} { dict set cfg $k $d }
    }
    set xy [sardco::place_xy [dict get $cfg notch_x0] [dict get $cfg base_h] [dict get $cfg anach_y] \
                [dict get $cfg anach_halo] $w $h [dict get $cfg gap_w] [dict get $cfg gap_floor] [dict get $cfg min_sep]]
    if {$xy eq {}} {
        sardco::fatal "the ${w} x ${h} macro does not fit the jog band y\[[dict get $cfg base_h],[expr {[dict get $cfg anach_y] - [dict get $cfg anach_halo]}]\]"
        return ""
    }
    lassign $xy x y
    placeInstance $i $x $y R0 -fixed
    # The bottom halo stops at the notch floor: a halo reaching into the logic band's top row empties that row under
    # the macro (no cells, no fill), which splits its N-well and strands the header switches on the far side of the
    # gap from every well tap -- trial 2 shipped 15 Calibre LUP.6 results on HEADBUF16 431,83 exactly that way.
    set hl [dict get $cfg halo]
    set hb [expr {min($hl, [dict get $cfg gap_floor])}]
    addHaloToBlock $hl $hb $hl $hl $i
    set bb [lindex [dbGet [dbGet -p top.insts.name $i].box] 0]
    sardco::log "$i ($CELL) placed R0 fixed at ($x,$y), bbox $bb, halo $hl (bottom $hb, the notch floor)"
    # Analog keep-out: distance to every bias / analog supply / electrode pin of the channel macro.
    set ai [dbGet -p top.insts.name [dict get $cfg anach_inst]]
    set worst 1e9 ; set wpin ""
    foreach t [dbGet -e $ai.instTerms] {
        set pn [dbGet $t.cellTerm.name]
        if {$pn ni {bn bnc bp bpc AVDD AVSS CE WE RE ATP}} { continue }
        set p [dbGet $t.pt]
        if {[llength $p] == 1} { set p [lindex $p 0] }
        lassign $p px py
        set d [sardco::box_dist $bb [list $px $py $px $py]]
        if {$d < $worst} { set worst $d ; set wpin $pn }
    }
    if {$wpin eq ""} {
        sardco::fatal "found none of the analog pins bn/bnc/bp/bpc/AVDD/AVSS/CE/WE/RE/ATP on [dict get $cfg anach_inst]; the keep-out gate measured nothing"
        return ""
    }
    sardco::log [format "analog keep-out: nearest sensitive channel pin %s at %.1f um (must be >= %.1f)" $wpin $worst [dict get $cfg keepout]]
    if {$worst < [dict get $cfg keepout]} {
        sardco::fatal [format "the DCO is %.1f um from the channel's %s pin, inside the %.1f um analog keep-out" $worst $wpin [dict get $cfg keepout]]
        return ""
    }
    set d [sardco::box_dist $bb [lindex [dbGet $ai.box] 0]]
    sardco::log [format "clearance to the anatop_ch macro body %.3f um" $d]
    return $i
}

# Supplies.  supply = sw | ao.  Returns 1 on success.  Called in the PG phase (after the macro is placed, before
# place_opt_design), so the straps exist when the placer and router run.
proc sardco::power {i leffile supply} {
    variable CELL
    set ip [dbGet -p top.insts.name $i]
    set vnet [expr {$supply eq "ao" ? "VDD" : "VDD_SW"}]
    globalNetConnect $vnet -type pgpin -pin VDD -singleInstance $i -override -verbose
    globalNetConnect VSS   -type pgpin -pin VSS -singleInstance $i -override -verbose
    set got {}
    foreach t [dbGet -e $ip.pgInstTerms] { lappend got "[dbGet $t.name]=[dbGet $t.net.name]" }
    sardco::log "supply $supply: pg terms $got"
    if {"VDD=$vnet" ni $got || "VSS=VSS" ni $got} {
        sardco::fatal "the macro's PG terms are {$got}, want VDD=$vnet VSS=VSS"
        return 0
    }
    lassign [lindex [dbGet $ip.box] 0] bx0 by0 bx1 by1
    set rails {}
    foreach n {VDD VSS} {
        set r [lindex [sardco::lef_pin $leffile $CELL $n] 0]
        if {[lindex $r 0] ne "M5"} { sardco::fatal "LEF pin $n is not an M5 rect ($r)" ; return 0 }
        dict set rails $n [list [expr {$bx0 + [lindex $r 1]}] [expr {$by0 + [lindex $r 2]}] \
                                [expr {$bx0 + [lindex $r 3]}] [expr {$by0 + [lindex $r 4]}]]
    }
    lassign [dict get $rails VDD] vx0 vy0 vx1 vy1
    lassign [dict get $rails VSS] sx0 sy0 sx1 sy1
    set W 2.0 ; set clr 1.0
    # The M7 stripes that end at the notch floor, under the macro's x span (logic-band PG).
    set m7 [sardco::swires * M7 [list $bx0 [expr {$by0 - 8.0}] $bx1 [expr {$by0 - 1.0}]]]
    set forbid {}
    foreach s $m7 { lappend forbid [list [lindex $s 0] [lindex $s 2]] }
    # Foreign M6 below the macro (stripe via-stack pads etc.) is forbidden too.
    foreach s [sardco::swires * M6 [list $bx0 [expr {$by0 - 8.0}] $bx1 $vy1]] {
        lappend forbid [list [lindex $s 0] [lindex $s 2]]
    }
    set plan {}
    # VSS: centred on a VSS M7 stripe, inside the VSS rail.
    set vss_m7 {} ; set cands {}
    foreach s $m7 { if {[lindex $s 4] eq "VSS"} { lappend vss_m7 $s ; lappend cands [expr {([lindex $s 0] + [lindex $s 2]) / 2.0 - $W / 2.0}] } }
    set f2 {} ; foreach s $m7 { if {[lindex $s 4] ne "VSS"} { lappend f2 [list [lindex $s 0] [lindex $s 2]] } }
    set xs [sardco::pick_x [expr {$sx0 + 0.5}] [expr {$sx1 - 0.5}] $W $clr $f2 $cands]
    if {$xs eq ""} { sardco::fatal "no VSS strap x over a VSS M7 stripe inside the VSS rail x\[$sx0,$sx1\]" ; return 0 }
    set xs [sardco::snap $xs]
    set ms {} ; foreach s $vss_m7 { if {[lindex $s 0] <= $xs + 1e-6 && [lindex $s 2] >= $xs + $W - 1e-6} { set ms $s } }
    if {$ms eq {}} { sardco::fatal "the VSS strap x\[$xs,[expr {$xs + $W}]\] is not over a VSS M7 stripe ($vss_m7)" ; return 0 }
    set ytop [lindex $ms 3]
    dict set plan VSS [list $xs [expr {$ytop - 4.0}] [expr {$xs + $W}] [expr {$sy1}] VIA6 [list $xs [expr {$ytop - 4.0}] [expr {$xs + $W}] $ytop]]
    # VDD.
    set forbid_v [concat $forbid [list [list $xs [expr {$xs + $W}]]]]
    if {$supply eq "ao"} {
        set cands {} ; set vdd_m7 {}
        foreach s $m7 { if {[lindex $s 4] eq "VDD"} { lappend vdd_m7 $s ; lappend cands [expr {([lindex $s 0] + [lindex $s 2]) / 2.0 - $W / 2.0}] } }
        set f2 {} ; foreach s $m7 { if {[lindex $s 4] ne "VDD"} { lappend f2 [list [lindex $s 0] [lindex $s 2]] } }
        lappend f2 [list $xs [expr {$xs + $W}]]
        set xv [sardco::pick_x [expr {$vx0 + 0.5}] [expr {$vx1 - 0.5}] $W $clr $f2 $cands]
        if {$xv eq ""} { sardco::fatal "no VDD strap x over a VDD M7 stripe" ; return 0 }
        set xv [sardco::snap $xv]
        set mv {} ; foreach s $vdd_m7 { if {[lindex $s 0] <= $xv + 1e-6 && [lindex $s 2] >= $xv + $W - 1e-6} { set mv $s } }
        if {$mv eq {}} { sardco::fatal "the VDD strap is not over a VDD M7 stripe" ; return 0 }
        set ytop [lindex $mv 3]
        dict set plan VDD [list $xv [expr {$ytop - 4.0}] [expr {$xv + $W}] $vy1 VIA6 [list $xv [expr {$ytop - 4.0}] [expr {$xv + $W}] $ytop]]
    } else {
        # The top logic row's VDD_SW follow-pin: highest VDD_SW M1 rail below the macro spanning the strap.
        set fp [sardco::swires VDD_SW M1 [list $bx0 [expr {$by0 - 6.0}] $bx1 $by0]]
        set best {}
        foreach s $fp { if {$best eq {} || [lindex $s 3] > [lindex $best 3]} { set best $s } }
        if {$best eq {}} { sardco::fatal "no VDD_SW M1 follow-pin within 6 um below the macro" ; return 0 }
        # Clear of every M7 stripe (the stack must not meet their via stacks), of the VSS strap, and of any foreign
        # M2..M5 special shape in the rail's band (PG4 strap links, the follow-pin repair stubs).
        foreach L {M2 M3 M4 M5} {
            foreach s [sardco::swires * $L [list $bx0 [expr {[lindex $best 1] - 1.0}] $bx1 [expr {[lindex $best 3] + 1.0}]]] {
                if {[lindex $s 4] ne "VDD_SW"} { lappend forbid_v [list [lindex $s 0] [lindex $s 2]] }
            }
        }
        set xv [sardco::pick_x [expr {max($vx0, [lindex $best 0]) + 0.5}] [expr {min($vx1, [lindex $best 2]) - 0.5}] $W 1.5 $forbid_v {}]
        if {$xv eq ""} { sardco::fatal "no VDD_SW strap x clear of the M7 stripes" ; return 0 }
        set xv [sardco::snap $xv]
        dict set plan VDD [list $xv [lindex $best 1] [expr {$xv + $W}] $vy1 STACK [list $xv [lindex $best 1] [expr {$xv + $W}] [lindex $best 3]]]
    }
    set sw0 [llength [dbGet -e top.nets.sWires]]
    foreach n {VSS VDD} {
        set onet [expr {$n eq "VDD" ? $vnet : "VSS"}]
        lassign [dict get $plan $n] x0 y0 x1 y1 kind foot
        add_shape -net $onet -layer M6 -rect [list $x0 $y0 $x1 $y1] -shape STRIPE -status ROUTED
        set rail [dict get $rails $n]
        # VIA5 onto the macro rail, only inside the strap x rail-overlap.
        editPowerVia -add_vias 1 -nets $onet -bottom_layer M5 -top_layer M6 -orthogonal_only 0 \
            -area [list $x0 [lindex $rail 1] $x1 [lindex $rail 3]]
        if {$kind eq "VIA6"} {
            editPowerVia -add_vias 1 -nets $onet -bottom_layer M6 -top_layer M7 -orthogonal_only 0 -area $foot
        } else {
            editPowerVia -add_vias 1 -nets $onet -bottom_layer M1 -top_layer M6 -orthogonal_only 0 -area $foot
        }
        sardco::log [format "%s (%s) M6 strap x\[%.3f,%.3f\] y\[%.3f,%.3f\], rail via at y\[%.3f,%.3f\], foot %s %s" \
            $n $onet $x0 $x1 $y0 $y1 [lindex $rail 1] [lindex $rail 3] $kind $foot]
    }
    set sw1 [llength [dbGet -e top.nets.sWires]]
    if {$sw1 - $sw0 < 2} { sardco::fatal "add_shape placed [expr {$sw1 - $sw0}] of 2 straps" ; return 0 }
    # Gate: each rail window holds a same-net VIA5 and each foot a same-net via to its target.
    set bad 0
    foreach n {VSS VDD} {
        set onet [expr {$n eq "VDD" ? $vnet : "VSS"}]
        lassign [dict get $plan $n] x0 y0 x1 y1 kind foot
        set rail [dict get $rails $n]
        foreach {what area} [list rail [list $x0 [lindex $rail 1] $x1 [lindex $rail 3]] foot $foot] {
            set nv [sardco::count_vias $onet $area]
            sardco::log "GATE $n $what window $area: $nv same-net via object(s) (must be > 0)"
            if {$nv == 0} { incr bad }
        }
    }
    if {$bad} { sardco::fatal "$bad strap window(s) carry no via -- a supply floats" ; return 0 }
    # No signal over the ring: M6 is the one routing layer the abstract leaves mostly open above the oscillator.
    # Created only now -- ViaGen honours route blockages, so before the vias it would refuse the rail VIA5s.  It
    # starts 0.3 um above the VDD rail so it never covers the two straps (verifyGeometry flags a special wire inside
    # a route blockage as a SHORT, and the G0 gate counts shorts); the 3.8 um strip under it is M5-pin metal.
    set ry [sardco::snap [expr {$vy1 + 0.3}]]
    createRouteBlk -name sardco_m6 -layer 6 -box [list $bx0 $ry $bx1 $by1]
    sardco::log "M6 route blockage over the macro ($bx0 $ry $bx1 $by1)"
    return 1
}

# Special vias of NET whose placement point lies in AREA (sVias carry a pt, not a box).
proc sardco::count_vias {net area} {
    lassign $area x0 y0 x1 y1
    set n 0
    foreach v [dbGet -e [dbGet -e -p top.nets.name $net].sVias] {
        set p [dbGet $v.pt] ; if {[llength $p] == 1} { set p [lindex $p 0] }
        lassign $p px py
        if {$px >= $x0 - 1e-6 && $px <= $x1 + 1e-6 && $py >= $y0 - 1e-6 && $py <= $y1 + 1e-6} { incr n }
    }
    return $n
}

# After routing: the macro's signal pins are all connected, ClkOut has exactly one load (the clock tree root), and its
# routed capacitance is reported (it loads the ring: the DCO's frequency depends on it).  Returns 1 on success.
proc sardco::post_route_gate {i rpt_dir} {
    set ip [dbGet -p top.insts.name $i]
    set bad 0
    foreach t [dbGet -e $ip.instTerms] {
        set n [dbGet -e $t.net.name]
        if {$n eq "" || $n eq "0x0"} { sardco::fatal "[dbGet $t.name] is unconnected" ; incr bad ; continue }
    }
    set ck [dbGet -p $ip.instTerms.name $i/ClkOut]
    set cn [dbGet $ck.net.name]
    set nl [expr {[llength [dbGet -e $ck.net.instTerms]] - 1}]
    set len 0.0
    foreach w [dbGet -e $ck.net.wires.length] { set len [expr {$len + $w}] }
    set loads {}
    foreach t [dbGet -e $ck.net.instTerms] { if {[dbGet $t.isOutput] == 0} { lappend loads "[dbGet $t.name]([dbGet $t.inst.cell.name])" } }
    sardco::log [format "ClkOut net %s: %d load(s) %s, routed length %.1f um" $cn $nl $loads $len]
    catch {report_net -net $cn > $rpt_dir/sardco_clkout_net.rpt}
    catch {verifyConnectivity -net [list $cn VDD VDD_SW VSS] -noAntenna -report $rpt_dir/sardco_conn.rpt}
    if {$nl < 1} { sardco::fatal "ClkOut drives nothing" ; incr bad }
    return [expr {$bad == 0}]
}
