# VestaRV: debug-mode STATE COVERAGE on both hart classes, through the shipped dm0's DMI port.
#
#   verification/coverage/run_coverage.sh run dbg   (row: xrv32ua-p-dbgcovmp.rcf dbg_cov.tcl)
#   gate level: DBGCOV_GATE=1, sourced as the row's EXTRA_TCL by a chip gate kit (paths re-rooted
#   :dut: -> :uut:dut:, the DMI port driven through the bench's tb_dmi_* signals)
#
# The image (verification/isa/tests/rv32ua/dbgcovmp.S) documents the legs. Victims: hart 0 (the
# orchestrator, full ISA) and tile 1 for legs H, E and T; hart 0 and tile 2 for leg R.
# Every request goes through the DMI port of the real Debug Module, and the trampoline is the DM's
# own plant. The harness talks to the image ONLY through the debugger's own channels: abstract
# register reads and writes, and program-buffer loads executed by a halted victim. Nothing is forced
# into memory, so the same file runs at gate level, where a shared word is one slice of a 1024-bit
# SRAM row. Arming is structural (method rule 7): dmstatus, the victims' own registers and the
# trap_flag port, never a calibrated delay -- with the one exception named at R2g.
#
# RTL ONLY: a WATCHER samples every victim's cpu_state every 10 ns while a leg is in progress (the
# `run` wrapper below) and records each entry into DBG_SV / DBG_JUMP / DBG_RET / TRAP_STATE and the pc
# of the first instruction after every debug entry. That grades "the state was reached" directly and
# is where the entry address 0x10780 is checked. The gate netlist has no state names, so there the
# entry address is proven only through its consequence (abstract commands work at all; see NC entry).
#
# CHECKS (DMILOG CHECK lines; FAILED anywhere = fail; the run must also end TEST PASSED):
#   R0 hasresethaltreq; R1 hart 0 reads unavail once the boot gate holds it; R2 trampoline re-planted
#   R3/R4 hart 0 / tile 2 halt out of reset; R5 dcsr.cause = 5, prv = 3, xdebugver = 4; R6 consistent dpc
#   R7 (RTL) the reset-halt entry fetched 0x10780 first; R8 resume; R8a hart 0 dpc <- run2
#   H1 halt on haltreq in loop 1; H2 cause 3; H3 dpc inside loop 1; H4 abstract GPR read; H5 abstract GPR
#   write; H6 program buffer POSTEXEC; H7 (RTL) DBG_JUMP seen; H8 resume; H9 the counter moved; H10 GO;
#   H11 resumeack after GO
#   E1 halt on ebreak; E2 cause 1; E3 dpc = the ebreak; E4/E5 dpc+4, ebreakm cleared; E6 resume
#   T1 trap_flag rises (TRAP_STATE); T2 halt out of TRAP_STATE; T3 cause 3; T4 dpc <- recovery; T5 resume
#   X1/X2 (RTL) every debug entry fetched 0x10780 first; every state reached per victim
#   V the image's own verdict is PASSED
#
# NEGATIVE CONTROLS (env DBGCOV_NC; each must FAIL):
#   rsthalt  force the core-side dbg_resethaltreq ports of harts 0 and 2 low (resethaltreq lost)
#   ebreakm  force each victim core's dcsr_ebreakm low (ebreak takes the legacy trap instead)
#   trap     force hart 0's dbg_haltreq port low during leg T (no rescue out of TRAP_STATE)
#   entry    no force: run against a mutant stage whose hart 0 and tile 1 carry DEBUG_ENTRY_ADDR 0xBE00
#
# NEVER pipe the runner through `head`.
source ../../disable_x_warnings.tcl
if {[file exists dbg_bfm.tcl]} { source dbg_bfm.tcl } else { source ../behavioral_mp/dbg_bfm.tcl }

set NC none
if {[info exists ::env(DBGCOV_NC)]} { set NC $::env(DBGCOV_NC) }
set GATE 0
if {[info exists ::env(DBGCOV_GATE)] && $::env(DBGCOV_GATE) eq "1"} { set GATE 1 }
puts "DMILOG DBGCOV nc=$NC gate=$GATE"
# TRANSPORT. RTL default: the MCU's direct DMI port (fast). DBGCOV_TAP=1, and always at gate level, runs
# every DMI transaction through the JTAG pins and the shipped DTM (dbg_tap.tcl's backend): the signed-off
# netlist ties the direct DMI port off (MCU's dmi_req_* reach no logic there; only the DTM feeds dm0), so
# JTAG is the only way in on the chip, as on silicon. The gate bench names the pins tb_tck..tb_trstn.
set TAP 0
if {$GATE || ([info exists ::env(DBGCOV_TAP)] && $::env(DBGCOV_TAP) eq "1")} { set TAP 1 }
if {$TAP} {
    if {$GATE} { set ::TAP_PFX ":tb_" }
    if {[file exists dbg_tap.tcl]} { source dbg_tap.tcl } else { source ../behavioral_mp/dbg_tap.tcl }
}
puts "DMILOG DBGCOV transport=[expr {$TAP ? "jtag" : "dmi-port"}]"

set SH_RUN2PC 0x14C90
set TRAMP_W0 0x7B241073          ;# csrw dscratch0, s0 -- the DM trampoline's first word
set ENTRY 0x10780
set C_DCSR 0x7B0 ; set C_DPC 0x7B1
# GPRs the image dedicates to the debugger (dbgcovmp.S): s2/s3 loop 1 bounds, a2 the ebreak, a3 the
# recovery label, s6 GO, s8 counter, s9 read, s10 written, s11 incremented by the program buffer.
set R_T0 0x1005 ; set R_S2 0x1012 ; set R_S3 0x1013 ; set R_S6 0x1016 ; set R_S8 0x1018
set R_S9 0x1019 ; set R_S10 0x101A ; set R_A2 0x100C ; set R_A3 0x100D
set R_T4 0x101D ; set R_T5 0x101E
set GPR_MAGIC 0x0DC05900
set ABSW_MAGIC 0x0DC05A00
set PB_ADDI_S11 0x001D8D93       ;# addi s11, s11, 1
set PB_LW_T5 [expr {(29 << 15) | (2 << 12) | (30 << 7) | 0x03}]   ;# lw t5, 0(t4)
set PB_NOP 0x00000013
set PGOOD ":prt6_in(7)"

proc corep {h} { return [expr {$h == 0 ? ":dut:hart0:tile:core" : ":dut:hart${h}:core"}] }
proc hartp {h} { return ":dut:hart${h}" }
proc st {h} {
    if {[catch {value "[corep $h]:current_state"} v]} { return ERR }
    return [string map {\" ""} $v]
}
proc pcv {h} { return [d2_int [d2_val "[corep $h]:pc"]] }
proc hx {v} { if {$v < 0} { return $v } ; return [format 0x%08X $v] }
# one-bit read that accepts VHDL ('1') and Verilog (1'b1) renderings
proc sbit {p} {
    if {[catch {value $p} v]} { return "?" }
    return [string index [string map {\" "" ' ""} $v] end]
}
# The gate bench renders Verilog vectors as N'hXX / N'bXX; accept both forms everywhere.
rename d2_int __d2_int_vhdl
proc d2_int {bits} {
    set b [string map {\" "" _ ""} $bits]
    if {[regexp {^[0-9]+'[bB]([01]+)$} $b -> x]} { return [expr {"0b$x"}] }
    if {[regexp {^[0-9]+'[hH]([0-9a-fA-F]+)$} $b -> x]} { return [expr {"0x$x"}] }
    return [__d2_int_vhdl $b]
}

# ---------------------------------------------------------------- the watcher (RTL only)
set ::W_ON 0
set ::WH {0 1 2}
set ::WSTEP 0
foreach h {0 1 2} {
    set ::prev($h) ""
    foreach k {DBG_SV DBG_JUMP DBG_RET TRAP_STATE} { set ::n($h,$k) 0 }
    set ::entpc($h) {}
    set ::pend($h) 0
    set ::trace($h) {}
}
proc wsample {} {
    foreach h $::WH {
        set s [st $h]
        if {$s eq $::prev($h)} { continue }
        if {$::pend($h) && $s ne "DBG_SV" && $s ne "DBG_JUMP"} {
            lappend ::entpc($h) [pcv $h]
            set ::pend($h) 0
        }
        if {[info exists ::n($h,$s)]} { incr ::n($h,$s) }
        lappend ::trace($h) "$s@$::WSTEP"
        if {[llength $::trace($h)] > 40} { set ::trace($h) [lrange $::trace($h) end-39 end] }
        if {$s eq "DBG_SV" || $s eq "DBG_JUMP"} { set ::pend($h) 1 }
        set ::prev($h) $s
    }
}
rename run __run
proc run {args} {
    if {!$::W_ON || [llength $args] < 2} { return [uplevel 1 [linsert $args 0 __run]] }
    set v [lindex $args 0] ; set u [lindex $args 1]
    set mul [dict get {fs 0.000001 ps 0.001 ns 1 us 1000 ms 1000000} $u]
    set steps [expr {int(ceil($v * $mul / 10.0))}]
    for {set i 0} {$i < $steps} {incr i} { __run 10 ns ; incr ::WSTEP ; wsample }
}
proc watch {on harts} {
    if {$::GATE} { return }
    set ::WH $harts
    foreach h $harts { set ::prev($h) [st $h] }
    set ::W_ON $on
}
proc cnt {h k} { return $::n($h,$k) }
# A check that needs the watcher is reported as skipped at gate level, never as passed.
proc rtl_chk {cond msg} {
    if {$::GATE} { puts "DMILOG SKIP(gate): $msg" ; return }
    d2_chk $cond $msg
}

# ---------------------------------------------------------------- debugger helpers
proc dcsr_fields {d} {
    return [list [d2_fld $d 8 6] [d2_fld $d 1 0] [d2_fld $d 31 28] [d2_fld $d 15 15]]
}
proc halt_wait {h {hold 0}} { return [dm_poll_status $h dms_allhalted 400 $hold] }
proc halt_now {h} {
    dm_haltreq $h
    set s [halt_wait $h $::HALTREQ_BIT]
    dm_clr_haltreq $h
    return $s
}
proc resume_one {h tag} {
    set r0 [cnt $h DBG_RET]
    dm_resumereq $h
    set s [dm_poll_status $h dms_allrunning 400]
    run 2 us
    d2_chk [expr {$s >= 0 && ($::GATE || [cnt $h DBG_RET] > $r0)}] \
        "$tag hart $h resumed (dmstatus running[expr {$::GATE ? "" : ", DBG_RET entries [cnt $h DBG_RET] > $r0"}])"
}
# Memory read through the halted, selected hart: abstract write t4 = addr, program buffer
# `lw t5, 0(t4)`, abstract read t5. Clobbers the victim's t4/t5 (dbgcovmp.S keeps nothing there).
proc mem_rd {addr} {
    if {![ac_write_reg $::R_T4 $addr]} { return -1 }
    dmi_write $::DM_PROGBUF0 $::PB_LW_T5
    dmi_write $::DM_PROGBUF1 $::PB_NOP
    dmi_write $::DM_COMMAND [ac_cmd 0 0 0 1]
    set acs [dm_wait_notbusy]
    if {$acs < 0 || [acs_cmderr $acs] != 0} { ac_clear_cmderr ; return -1 }
    return [ac_read_reg $::R_T5]
}

# ===================================================================== boot, and the arming run
# dmactive rises early (a debugger attached from power-up); the bootrom then zeroes the entry page,
# which is why the plant is repeated below once every hart is held.
run 50 us
if {$TAP} {
    if {![tap_present]} { puts "DMILOG TAP pins absent" ; d2_summary dbgcov ; exit }
    tap_init
    tap_calibrate_idle 8
    tap_install_dmi_backend
}
set PRESENT [dmi_present]
if {!$PRESENT} { d2_summary dbgcov ; exit }
dmi_write $::DM_DMCONTROL [dm_dmcontrol 0]
set s [dmi_read $::DM_DMSTATUS]
d2_chk [expr {$s >= 0 && [dms_hasresethaltreq $s] == 1}] "R0: dmstatus.hasresethaltreq = 1 (dmstatus [hx $s])"
set held 0
for {set i 0} {$i < 800} {incr i} {
    run 50 us
    set s [dmi_read $::DM_DMSTATUS]
    if {$s >= 0 && [dms_allunavail $s] == 1} { set held 1 ; break }
}
d2_chk $held "R1: hart 0 reads unavail once the image arms the boot gate (dmstatus [hx $s], after [expr {$i * 50}] us)"

# ===================================================================== leg R
dmi_write $::DM_DMCONTROL 0
run 1 us
dmi_write $::DM_DMCONTROL [dm_dmcontrol 0]   ;# dmactive rises again -> the DM re-plants the trampoline
if {$GATE} {
    # R2g, the one bounded wait: a gate shared word is not readable through a tcl peek and no hart can
    # run a program-buffer load while every hart is held, so the plant (40 words, a few us through the
    # arbiter) is given 50 us. The RTL leg below proves the plant itself.
    run 50 us
    puts "DMILOG SKIP(gate): R2 trampoline planted (50 us allowed)"
} else {
    set ok 0
    for {set i 0} {$i < 200} {incr i} { if {[sh_get $ENTRY] == $TRAMP_W0} { set ok 1 ; break } ; run 1 us }
    d2_chk $ok "R2: trampoline word 0 re-planted at 0x10780 ([hx [sh_get $ENTRY]])"
}
dm_setresethaltreq 0
dm_setresethaltreq 2
if {$NC eq "rsthalt"} {
    puts "DMILOG NC rsthalt: forcing the core-side dbg_resethaltreq ports of harts 0 and 2 low"
    force [hartp 0]:dbg_resethaltreq '0'
    force [hartp 2]:dbg_resethaltreq '0'
}
watch 1 {0 2}
force $PGOOD '1'                            ;# PGOOD rises: the gate releases, harts leave reset
set s0 [halt_wait 0]
d2_chk [expr {$s0 >= 0}] "R3: hart 0 halted out of reset (resethaltreq)"
set s2 [halt_wait 2]
d2_chk [expr {$s2 >= 0}] "R4: tile 2 halted out of reset (resethaltreq)"
foreach h {0 2} {
    dm_select $h
    set d [ac_read_reg $C_DCSR]
    lassign [dcsr_fields $d] cause prv xdv ebm
    d2_chk [expr {$cause == 5 && $prv == 3 && $xdv == 4}] \
        "R5: hart $h dcsr [hx $d] cause=$cause (want 5) prv=$prv xdebugver=$xdv"
    set p [ac_read_reg $C_DPC]
    set t0 [ac_read_reg $R_T0]
    # The debug spec halts a resethaltreq hart before it executes anything (dpc = the reset vector 0).
    # This core takes the reset halt at the first EXECUTE dispatch, which still retires that instruction
    # (the bootrom's `csrr t0, mhartid` at 0x0), so dpc reads 4. Graded: the halt is architecturally
    # CONSISTENT (dpc 0 with nothing retired, or dpc 4 with t0 = mhartid); the deviation is published.
    d2_chk [expr {$p == 0 || ($p == 4 && $t0 == $h)}] "R6: hart $h dpc [hx $p] t0 [hx $t0] is a consistent reset-halt resume point"
    if {$p != 0} { puts "DMILOG FINDING R6: hart $h reset-halt dpc [hx $p], not 0: the first bootrom instruction retired before the halt" }
    set e [lindex $::entpc($h) 0]
    rtl_chk [expr {$e ne "" && $e == $ENTRY}] "R7: hart $h first fetch after the reset-halt entry = [expr {$e eq "" ? "none" : [hx $e]}]"
}
dm_clrresethaltreq 0
dm_clrresethaltreq 2
resume_one 2 R8                             ;# tile 2: on into the bootrom, which parks it
# Hart 0's TCM survived the gate reset; the debugger resumes it at the image's `run2`, whose address
# the arming run published in shared RAM, read here through hart 0's own program buffer.
dm_select 0
set r2 [mem_rd $SH_RUN2PC]
d2_chk [expr {$r2 >= 0x8000 && $r2 < 0xC000 && [ac_write_reg $C_DPC $r2]}] \
    "R8a: hart 0 dpc <- run2 [hx $r2], read through the program buffer"
resume_one 0 R8
watch 0 {0 1 2}

# ===================================================================== leg H
# A victim is in loop 1 once its counter s8 is non-zero. Each probe is a full halt/resume, so the
# wait is itself a stream of DBG_SV/DBG_RET visits; the probe that finds s8 > 0 stays halted.
proc halt_in_loop {h} {
    for {set i 0} {$i < 60} {incr i} {
        set s [halt_now $h]
        if {$s < 0} { return -1 }
        set c [ac_read_reg $::R_S8]
        if {$c > 0} { return $c }
        dm_resumereq $h
        dm_poll_status $h dms_allrunning 400
        run 200 us
    }
    return 0
}
watch 1 {0 1}
foreach h {0 1} {
    set c0 [halt_in_loop $h]
    d2_chk [expr {$c0 > 0}] "H1: hart $h halted on haltreq while running loop 1 (s8 = $c0)"
    if {$c0 <= 0} { continue }
    set d [ac_read_reg $C_DCSR]
    lassign [dcsr_fields $d] cause prv xdv ebm
    d2_chk [expr {$cause == 3 && $prv == 3}] "H2: hart $h dcsr [hx $d] cause=$cause (want 3)"
    set p [ac_read_reg $C_DPC]
    set lo [ac_read_reg $R_S2] ; set hi [ac_read_reg $R_S3]
    d2_chk [expr {$p >= $lo && $p <= $hi && $lo > 0}] "H3: hart $h dpc [hx $p] inside loop 1 [hx $lo]..[hx $hi]"
    set v [ac_read_reg $R_S9]
    d2_chk [expr {$v == $GPR_MAGIC + $h}] "H4: hart $h abstract read s9 = [hx $v]"
    d2_chk [ac_write_reg $R_S10 [expr {$ABSW_MAGIC + $h}]] "H5: hart $h abstract write s10 cmderr = 0"
    set j0 [cnt $h DBG_JUMP]
    dmi_write $::DM_PROGBUF0 $PB_ADDI_S11
    dmi_write $::DM_PROGBUF1 $PB_ADDI_S11
    dmi_write $::DM_COMMAND [ac_cmd 0 0 0 1]
    set acs [dm_wait_notbusy]
    d2_chk [expr {$acs >= 0 && [acs_cmderr $acs] == 0}] "H6: hart $h program buffer POSTEXEC cmderr = 0"
    # abstractcs.busy can clear before the program buffer's closing ebreak re-enters: wait for it (bounded).
    if {!$GATE} { for {set k 0} {$k < 40 && [cnt $h DBG_JUMP] <= $j0} {incr k} { run 500 ns } }
    rtl_chk [expr {[cnt $h DBG_JUMP] > $j0}] "H7: hart $h re-entered through DBG_JUMP ([cnt $h DBG_JUMP] entries, $j0 before the program buffer)"
    # arm ebreak-to-debug for leg E while halted (dcsr is writable only from debug mode)
    d2_chk [ac_write_reg $C_DCSR [expr {$d | (1 << 15)}]] "E0: hart $h dcsr.ebreakm set"
    if {$NC eq "ebreakm"} {
        puts "DMILOG NC ebreakm: forcing [corep $h]:dcsr_ebreakm low"
        force "[corep $h]:dcsr_ebreakm" '0'
    }
    resume_one $h H8
    run 20 us
    set s [halt_now $h]
    set c1 [ac_read_reg $R_S8]
    d2_chk [expr {$s >= 0 && $c1 > $c0}] "H9: hart $h counter moved while resumed ($c0 -> $c1)"
    d2_chk [ac_write_reg $R_S6 1] "H10: hart $h GO (s6 = 1) written: leave loop 1 for the ebreak"
    # The ebreak is two instructions away, so the hart may be halted again before a poll could see it
    # running: this resume is graded on resumeack, which the DM latches.
    dm_resumereq $h
    set s [dm_poll_status $h dms_allresumeack 400]
    d2_chk [expr {$s >= 0}] "H11: hart $h resumeack after GO"
}

# ===================================================================== leg E
foreach h {0 1} {
    set s [halt_wait $h]
    d2_chk [expr {$s >= 0}] "E1: hart $h halted on ebreak[expr {$GATE ? "" : " (state [st $h])"}]"
    if {$s < 0} { continue }
    set d [ac_read_reg $C_DCSR]
    lassign [dcsr_fields $d] cause prv xdv ebm
    d2_chk [expr {$cause == 1}] "E2: hart $h dcsr [hx $d] cause=$cause (want 1 ebreak)"
    set p [ac_read_reg $C_DPC]
    set want [ac_read_reg $R_A2]
    d2_chk [expr {$p == $want && $want > 0}] "E3: hart $h dpc [hx $p] = the ebreak at [hx $want]"
    d2_chk [ac_write_reg $C_DPC [expr {$want + 4}]] "E4: hart $h dpc <- ebreak + 4"
    d2_chk [ac_write_reg $C_DCSR [expr {$d & ~(1 << 15)}]] "E5: hart $h dcsr.ebreakm cleared"
    resume_one $h E6
}
watch 0 {0 1}

# ===================================================================== leg T
foreach h {0 1} {
    set got 0
    for {set i 0} {$i < 400} {incr i} {
        if {[sbit "[hartp $h]:trap_flag"] eq "1"} { set got 1 ; break }
        run 1 us
    }
    if {$got} { incr ::n($h,TRAP_STATE) }
    d2_chk $got "T1: hart $h raised trap_flag (TRAP_STATE) on the illegal word[expr {$GATE ? "" : " (state [st $h])"}]"
    if {$NC eq "trap" && $h == 0} {
        puts "DMILOG NC trap: forcing [hartp 0]:dbg_haltreq low"
        force [hartp 0]:dbg_haltreq '0'
    }
    watch 1 [list $h]
    set s [halt_now $h]
    d2_chk [expr {$s >= 0}] "T2: hart $h halted out of TRAP_STATE"
    if {$s >= 0} {
        set d [ac_read_reg $C_DCSR]
        d2_chk [expr {[d2_fld $d 8 6] == 3}] "T3: hart $h dcsr [hx $d] cause=[d2_fld $d 8 6] (want 3)"
        set rcv [ac_read_reg $R_A3]
        d2_chk [expr {$rcv > 0 && [ac_write_reg $C_DPC $rcv]}] "T4: hart $h dpc <- recovery [hx $rcv]"
        resume_one $h T5
    }
    watch 0 [list $h]
}

# ===================================================================== tallies
if {!$GATE} {
    foreach h {0 1 2} {
        set bad {}
        foreach e $::entpc($h) { if {$e != $ENTRY} { lappend bad [hx $e] } }
        puts "DMILOG WATCH hart=$h DBG_SV=[cnt $h DBG_SV] DBG_JUMP=[cnt $h DBG_JUMP] DBG_RET=[cnt $h DBG_RET] TRAP_STATE=[cnt $h TRAP_STATE] entries=[llength $::entpc($h)]"
        d2_chk [expr {[llength $::entpc($h)] > 0 && [llength $bad] == 0}] \
            "X1: hart $h every debug entry fetched 0x10780 first ([llength $::entpc($h)] entries, wrong: $bad)"
    }
    foreach h {0 1} {
        foreach k {DBG_SV DBG_JUMP DBG_RET TRAP_STATE} {
            d2_chk [expr {[cnt $h $k] > 0}] "X2: hart $h reached $k ([cnt $h $k])"
        }
    }
}

# hart 0's GPRs live under hart0:tile:core (orch_tile); the bfm's reporter assumes hart0:core.
proc d2_report_verdict {tag verdict} {
    set out "DMILOG $tag VERDICT=$verdict"
    foreach {nm idx} {a0 10 a1 11 a2 12 a3 13} {
        append out " $nm=[d2_hex [d2_val "[corep 0]:datapath_inst:rf:registers($idx)"]]"
    }
    puts $out ; flush stdout
}
set verdict [d2_run_to_verdict 800 "25 us"]
d2_report_verdict "dbgcov" $verdict
d2_chk [expr {$verdict eq "PASSED"}] "V: the image's own verdict is PASSED"
d2_summary "dbgcov" [expr {$GATE ? 40 : 60}]
flush stdout
exit
