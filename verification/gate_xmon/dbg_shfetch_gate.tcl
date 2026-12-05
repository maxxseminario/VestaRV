# fp23b gate-level port of behavioral_mp/dbg_shfetch.tcl (paths :uut:dut:hartN, tile cores under :tile:core, aimed phase off)
# VestaRV: B26-F2 harness -- halt requests landing on harts that execute FROM THE SHARED WINDOW.
#
#   ./xrun_dbg_verify.sh verify_castalia ../kf8/xrv32ua-p-dbgshfmp.rcf dbg_shfetch.tcl
#
# THE DEFECT (root-caused 2026-11-28, backlog B26-F2, fixed in vesta.vhd by if_ahead_shape).
# A hart fetching from shared memory is frozen on mem_ready while its request waits
# for the arbiter; dbg_haltreq runs on the free clock and can land mid-stall. When
# the outstanding request was a FETCH-AHEAD (compressed instruction followed by a
# straddling 32-bit one), the halt arm used to drop if_ahead_req and swing data_addr
# from the ahead word back to pc_next under the request. In the one cycle where the
# arbiter's done is being captured, the tile then records the completed word while
# the core already names another: the address-qualified ack never matches,
# mem_ready stays low, sh_req never drops, and the arbiter's wait-for-release masks
# the hart until the request is dropped. A Debug Module never drops it (it waits for
# halted), so on silicon the hart is gone until reset.
#
# TWO PHASES, ONE RULE: every raised request must produce dbg_halted within
# HALT_BOUND, and every released request must see dbg_halted fall (the stub's dret).
#   A. SWEEP. For each tile in turn the request is raised at an arrival time that
#      advances by one mclk (40 ns) per trial, so the arrival phase walks across the
#      tile's loop; the loop issues four fetch-ahead requests per iteration under
#      five-master contention, so the vulnerable cycles are a few percent of all
#      cycles and a sweep of TRIALS_PER_TILE arrivals is expected to hit some.
#   B. AIMED. For each tile still alive the harness waits for the exact vulnerable
#      cycle (EXECUTE, if_ahead_req = 1, the tile's bnd_done_r = 1, i.e. the done of
#      the ahead fetch is being captured at the next edge) and raises the request
#      there. On the unfixed RTL this deadlocks the tile deterministically; on the
#      fixed RTL the halt completes.
# A tile that fails to halt is DEADLOCKED: the request is HELD, as a real DM would,
# the tile is skipped for the rest of the run, and hart 0's monitor reports the
# stalled counter through the image's own a0/a1 (a1 = 0x0F2h0010).
#
# FINAL STEP: the harness halts hart 0; the planted stub sees mhartid 0 and runs the
# image's final_audit (dcsr.cause/prv/xdebugver and one stub visit per tile), which
# sets a0. If hart 0 already failed (its monitor caught a dead tile) the halt is
# skipped so the audit cannot overwrite the finding.
#
# OUTPUT: F2LOG lines. VERDICT=PASS needs zero deadlocks, zero halt or resume
# timeouts in both phases, and a0 = 0xCAFEBABE. Anything else is FAIL.
# Harness knobs via env: F2_TRIALS (per tile, default 24), F2_SKIP_AIMED=1.
#
# INTERRUPT MODE (F2_IRQ=1, image rv32ua-p-dbgshfirq = the same source built with
# -DDBGSHF_IRQ, tiles in standard delivery with mie.MEIE and mstatus.MIE set):
# every trial RAISES the tile's meip_in level instead of dbg_haltreq and holds it
# until the handler has run (the tile's s8 count moves) or HALT_BOUND expires, as a
# peripheral holds meip until its ISR clears it, because std_irq_take sits in the
# same recognition chain as dbg_halt_take and swung the fetch address the same way.
# A tile is DEADLOCKED when mem_ready never rises again within the bound; TAKEN
# when the handler count moved; MISSED when it stayed alive without entering the
# handler (not a verdict). PASS needs zero deadlocks, at least one TAKEN, and
# hart 0's monitor not having failed; the closing halt of hart 0 and the stub audit
# are skipped (no stub ever runs in this mode). A two-mclk PULSE does not expose
# the defect: it self-clears, the divert leaves next_state, the address swings back
# and the stall resolves (96 pulses, 0 deadlocks, unfixed RTL).
source ../../disable_x_warnings.tcl

set NH 5
if {[info exists ::env(D2_NHARTS)]} { set NH $::env(D2_NHARTS) }
set TRIALS 24
if {[info exists ::env(F2_TRIALS)]} { set TRIALS $::env(F2_TRIALS) }
set SKIP_AIMED 1 ;# fp23b GATE PORT: the aimed phase reads RTL-only nets (if_ahead_req, bnd_done_r); sweep + final audit only
if {[info exists ::env(F2_SKIP_AIMED)]} { set SKIP_AIMED $::env(F2_SKIP_AIMED) }
set IRQ 0
if {[info exists ::env(F2_IRQ)]} { set IRQ $::env(F2_IRQ) }

set HALT_BOUND  1000     ;# polls of 40 ns = 40 us for dbg_halted to rise
set RESUME_BOUND 1000    ;# polls of 40 ns = 40 us for dbg_halted to fall after release
set AIM_BOUND  100000    ;# 40 ns steps = 4 ms to find the vulnerable cycle
set SH_CODE_LO 0x14000
set SH_CODE_HI 0x1401C

set TILES {}
for {set h 1} {$h < $NH} {incr h} { lappend TILES $h }

proc sval {p} {
    if {[catch {value $p} v]} { return "ERR" }
    # gate port: Verilog nets print as N'bxxxx / N'hxxxx; normalise to a plain bit string
    set v [string map {\" "" _ ""} $v]
    if {[regexp {^[0-9]+'[bB]([01xzXZ]+)$} $v -> b]} { return $b }
    if {[regexp {^([0-9]+)'[hH]([0-9a-fA-F]+)$} $v -> w x]} {
        set out ""; foreach c [split $x ""] { append out [string range [format %04s [string map {0 0000 1 0001 2 0010 3 0011 4 0100 5 0101 6 0110 7 0111 8 1000 9 1001 a 1010 b 1011 c 1100 d 1101 e 1110 f 1111} [string tolower $c]]] 0 3] }
        # gateproof (2026-12-04): keep the declared width.  A 1-bit net prints 1'h1, whose nibble
        # expansion is 0001: unchecked, `halted` compared "0001" to "1" and never saw a halt.
        if {[string length $out] > $w} { set out [string range $out end-[expr {$w - 1}] end] }
        return $out
    }
    return [string map {' ""} $v]
}
proc sbit {p} { return [sval $p] }
proc shex {p} {
    set b [sval $p]
    if {![regexp {^[01]+$} $b]} { return $b }
    return [format "%x" [expr {"0b$b"}]]
}
proc st {h} { return [sval ":uut:dut:hart${h}:tile:core:current_state"] }
proc pc {h} { return [expr {"0x[shex :uut:dut:hart${h}:tile:core:pc]"}] }
proc halted {h} { return [sbit ":uut:dut:hart${h}:dbg_halted"] }
proc req {h} { return ":uut:dut:hart${h}:dbg_haltreq" }
proc hex32 {bits} {
    set b [string map {\" ""} $bits]
    if {![regexp {^[01]{32}$} $b]} { return $bits }
    return [format "0x%08X" [expr {"0b$b"}]]
}
proc a0 {} { return [string map {\" ""} [value :uut:a0]] }
set dead_q "11011110101011011011111011101111"
set cafe_q "11001010111111101011101010111110"

# ---- 0. ports -----------------------------------------------------------------
foreach h $TILES {
    if {[catch {value ":uut:dut:hart${h}:dbg_halted"} e]} {
        puts "F2LOG PORT_ABSENT hart=$h err=$e"
        puts "F2LOG VERDICT=INSTRUMENT_DEAD"
        flush stdout
        exit
    }
}

# ---- 1. wait until every tile executes from SH_CODE (bounded, state-driven) ----
set ready 0
for {set i 0} {$i < 1200} {incr i} {
    run 25 us
    set all 1
    foreach h $TILES {
        set p [pc $h]
        if {$p < $SH_CODE_LO || $p > $SH_CODE_HI} { set all 0; break }
    }
    if {$all} { set ready 1; break }
    if {$i % 40 == 0} { set dbgp {} ; foreach h $TILES { lappend dbgp "h$h=[sval :uut:dut:hart${h}:tile:core:pc]" } ; puts "F2LOG probe i=$i $dbgp" ; flush stdout }
}
set pcs {}
foreach h $TILES { lappend pcs [format "h%d=0x%x/%s" $h [pc $h] [st $h]] }
puts "F2LOG arm i=$i ready=$ready $pcs a0=[hex32 [a0]]"
flush stdout
if {!$ready} {
    puts "F2LOG STATE_TIMEOUT -- a tile never reached the shared payload; the image, not the RTL"
    puts "F2LOG VERDICT=FAIL reason=arm"
    flush stdout
    exit
}
run 20 ns   ;# every force below lands mid-cycle, never on an mclk edge

# ---- the one rule, as a procedure -----------------------------------------------
# Returns HALTED / DEADLOCK / NO_RESUME. On DEADLOCK the request stays forced high.
set deadlocks 0
set noresume 0
set halts 0
array set dead {}
foreach h $TILES { set dead($h) 0 }

proc one_halt {h tag} {
    global HALT_BOUND RESUME_BOUND deadlocks noresume halts dead
    set p0 [pc $h]; set s0 [st $h]
    force [req $h] 1'b1
    set t0 [time]
    set got 0
    for {set i 0} {$i < $HALT_BOUND} {incr i} {
        run 40 ns
        if {[halted $h] eq "1"} { set got 1; break }
    }
    if {!$got} {
        incr deadlocks
        set dead($h) 1
        puts "F2LOG $tag hart=$h DEADLOCK forced_at=$t0 pre_pc=[format 0x%x $p0] pre_st=$s0 now pc=[format 0x%x [pc $h]] st=[st $h] sh_req=[sbit :uut:dut:hart${h}:sh_req] sh_addr=[shex :uut:dut:hart${h}:sh_addr] mem_ready=[sbit :uut:dut:hart${h}:tile:core:mem_ready] -- request HELD (DM-faithful)"
        flush stdout
        return DEADLOCK
    }
    incr halts
    set lat [expr {($i + 1) * 40}]
    force [req $h] 1'b0
    set res 0
    for {set j 0} {$j < $RESUME_BOUND} {incr j} {
        run 40 ns
        if {[halted $h] eq "0"} { set res 1; break }
    }
    release [req $h]
    if {!$res} {
        incr noresume
        set dead($h) 1
        puts "F2LOG $tag hart=$h NO_RESUME forced_at=$t0 halted_after=${lat}ns pc=[format 0x%x [pc $h]] st=[st $h]"
        flush stdout
        return NO_RESUME
    }
    puts "F2LOG $tag hart=$h HALTED forced_at=$t0 pre_pc=[format 0x%x $p0] pre_st=$s0 halted_after=${lat}ns resumed_after=[expr {($j + 1) * 40}]ns"
    flush stdout
    return HALTED
}

# ---- interrupt mode: pulse meip_in for two mclk; the hart must keep fetching ----
# Returns ALIVE_TAKEN / ALIVE_MISSED / DEADLOCK. A dead hart stays dead: the swing
# happened under a held request and nothing a debugger or an ISR does can clear it.
set taken 0
set missed 0
proc s8 {h} {
    if {[catch {value ":uut:dut:hart${h}:tile:core:datapath_inst:rf:registers(24)"} v]} { return -1 }
    return [expr {"0b[string map {\" ""} $v]"}]
}
proc one_irq {h tag} {
    global HALT_BOUND deadlocks taken missed dead
    set p0 [pc $h]; set s0 [st $h]; set c0 [s8 $h]
    # The level is HELD, as a peripheral holds meip until its ISR clears it: a two-mclk pulse
    # self-clears, the divert drops out of next_state, the address swings back and the stall
    # resolves, which hides the defect (measured: 96 pulses, 0 deadlocks on the unfixed RTL).
    # The level is held until the handler has run (its s8 count moves), exactly as a peripheral
    # holds meip until its ISR clears it, or until HALT_BOUND expires. A deadlocked hart shows
    # mem_ready = 0 for the whole bound; a hart that stayed alive but never entered the handler
    # inside the bound is MISSED (not a verdict; it cannot happen with a held level and MIE set).
    set port ":uut:dut:hart${h}:meip_in"
    force $port 1'b1
    set t0 [time]
    set alive 0
    set got 0
    for {set i 0} {$i < $HALT_BOUND} {incr i} {
        run 40 ns
        if {[sbit ":uut:dut:hart${h}:tile:core:mem_ready"] eq "1"} { set alive 1 }
        if {[s8 $h] > $c0} { set got 1; break }
    }
    force $port 1'b0
    release $port
    set lat [expr {($i + 1) * 40}]
    if {$got} {
        incr taken
        puts "F2LOG $tag hart=$h ALIVE_TAKEN raised_at=$t0 pre_pc=[format 0x%x $p0] pre_st=$s0 handler_after=${lat}ns count=$c0->[s8 $h]"
        flush stdout
        return ALIVE_TAKEN
    }
    if {!$alive} {
        incr deadlocks
        set dead($h) 1
        puts "F2LOG $tag hart=$h DEADLOCK(irq) raised_at=$t0 pre_pc=[format 0x%x $p0] pre_st=$s0 now pc=[format 0x%x [pc $h]] st=[st $h] sh_req=[sbit :uut:dut:hart${h}:sh_req] sh_addr=[shex :uut:dut:hart${h}:sh_addr] mem_ready=0 for [expr {$HALT_BOUND * 40}]ns"
        flush stdout
        return DEADLOCK
    }
    incr missed
    puts "F2LOG $tag hart=$h ALIVE_MISSED raised_at=$t0 pre_pc=[format 0x%x $p0] pre_st=$s0 count=$c0 (alive, handler not entered within ${lat}ns)"
    flush stdout
    return ALIVE_MISSED
}
proc one_trial {h tag} {
    global IRQ
    if {$IRQ} { return [one_irq $h $tag] }
    return [one_halt $h $tag]
}

# ---- 2. Phase A: the arrival sweep ---------------------------------------------
set ntiles [llength $TILES]
set total [expr {$TRIALS * $ntiles}]
for {set t 0} {$t < $total} {incr t} {
    set h [lindex $TILES [expr {$t % $ntiles}]]
    run [expr {1000 + 40 * $t}] ns
    if {$dead($h)} { continue }
    one_trial $h "A[format %03d $t]"
}
puts "F2LOG phaseA trials=$total halts=$halts deadlocks=$deadlocks no_resume=$noresume taken=$taken missed=$missed"
flush stdout

# ---- 3. Phase B: aimed at the vulnerable cycle -----------------------------------
if {!$SKIP_AIMED} {
    foreach h $TILES {
        if {$dead($h)} { puts "F2LOG B hart=$h skipped (dead)"; continue }
        set found 0
        for {set i 0} {$i < $AIM_BOUND} {incr i} {
            run 40 ns
            if {[st $h] eq "EXECUTE" && [sbit ":uut:dut:hart${h}:tile:core:if_ahead_req"] eq "1"
                && [sbit ":uut:dut:hart${h}:bnd_done_r"] eq "1"} { set found 1; break }
        }
        if {!$found} {
            puts "F2LOG B hart=$h AIM_NOT_FOUND after $i steps (pc=[format 0x%x [pc $h]] st=[st $h]) -- payload shape or RTL changed; not a verdict"
            flush stdout
            continue
        }
        one_trial $h "B"
    }
    puts "F2LOG phaseB done halts=$halts deadlocks=$deadlocks no_resume=$noresume taken=$taken missed=$missed"
    flush stdout
}

# ---- 4. harness verdict, then the image's own ---------------------------------------
set hv PASS
if {$IRQ} {
    if {$deadlocks > 0 || $taken == 0} { set hv FAIL }
} else {
    if {$deadlocks > 0 || $noresume > 0 || $halts == 0} { set hv FAIL }
}

# hart 0's registers: the orchestrator is an orch_tile wrapping a hart_tile (`tile`), the tiles are hart_tiles.
proc h0reg {idx} {
    foreach p [list ":uut:dut:hart0:tile:core:datapath_inst:rf:registers($idx)" ":uut:dut:hart0:core:datapath_inst:rf:registers($idx)"] {
        if {![catch {value $p} v]} { return [hex32 $v] }
    }
    return ERR
}

set av [a0]
if {$IRQ} {
    # No stub ever ran in interrupt mode, so the audit would fail by construction; the monitor's own a0 is the image verdict.
    run 100 us
    set av [a0]
    if {$av eq $dead_q} { set verdict FAILED } else { set verdict RUNNING }
    puts "F2LOG hart0 audit skipped in interrupt mode; monitor a0=[hex32 $av]"
} else {
    if {$av eq $dead_q} {
        puts "F2LOG hart0 already FAILED before the final halt (its monitor caught a stalled tile); audit skipped"
    } else {
        force [req 0] 1'b1
        set seen 0
        for {set i 0} {$i < 400} {incr i} {
            run 1 us
            if {[halted 0] eq "1"} { set seen 1; break }
        }
        force [req 0] 1'b0
        puts "F2LOG hart0 halt for the audit: halted=$seen after [expr {$i + 1}] us"
    }
    set verdict TIMEOUT
    for {set i 0} {$i < 2400} {incr i} {
        set av [a0]
        if {$av eq $dead_q} { set verdict FAILED; break }
        if {$av eq $cafe_q} { set verdict PASSED; break }
        run 25 us
    }
}
puts "F2LOG IMAGE=$verdict a0=[h0reg 10] a1=[h0reg 11]"
foreach h $TILES {
    puts "F2LOG   hart$h dead=$dead($h) st=[st $h] pc=[format 0x%x [pc $h]] halted=[halted $h] irq_count=[s8 $h]"
}
if {$IRQ} {
    if {$verdict eq "FAILED"} { set hv FAIL }
} elseif {$verdict ne "PASSED"} { set hv FAIL }
puts "F2LOG VERDICT=$hv mode=[expr {$IRQ ? "irq" : "halt"}] halts=$halts deadlocks=$deadlocks no_resume=$noresume taken=$taken missed=$missed image=$verdict"
flush stdout
exit
