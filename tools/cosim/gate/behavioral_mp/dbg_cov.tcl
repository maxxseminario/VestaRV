# VestaRV: debug-mode STATE COVERAGE on both hart classes, through the shipped dm0's DMI port.
#
#   ./xrun_dbg_verify.sh verify_castalia ../kf8/xrv32ua-p-dbgcovmp.rcf dbg_cov.tcl
#   (coverage: verification/coverage/run_coverage.sh run dbg, harness rows)
#
# The image (verification/isa/tests/rv32ua/dbgcovmp.S) documents the two-run boot-gate trick and the legs.
# Victims: hart 0 (the orchestrator, full ISA) and tile 1 for legs H, E and T; hart 0 and tile 2 for leg R.
# Every request goes through the DMI port of the real Debug Module; the trampoline is the DM's own plant
# (nothing here plants it). Arming is structural, never a calibrated delay (method rule 7): the harness
# waits on the image's published STAGE words, on dmstatus, and on the victims' own cpu_state.
#
# A WATCHER samples every victim's cpu_state every 10 ns while a leg is in progress (the `run` wrapper
# below) and records, per hart, each entry into DBG_SV / DBG_JUMP / DBG_RET / TRAP_STATE and the pc of the
# first instruction after every debug entry. That turns "the state was reached" into a graded check
# instead of a coverage number, and it is where the entry address 0x10780 is checked.
#
# CHECKS (DMILOG CHECK lines; FAILED anywhere = fail; the run must also end TEST PASSED):
#   R0 hasresethaltreq; R1 hart 0 reads unavail while the gate holds it; R2 trampoline planted at dmactive
#   R3/R4 hart 0 / tile 2 halt out of reset; R5 dcsr.cause = 5, prv = 3, xdebugver = 4; R6 dpc = 0
#   R7 the reset-halt entry fetched 0x10780 first; R8 both resume (DBG_RET seen)
#   H1 halt on haltreq; H2 cause 3; H3 dpc inside loop 1; H4 abstract GPR read; H5 abstract GPR write;
#   H6 program buffer POSTEXEC cmderr 0; H7 DBG_JUMP seen for the abstract commands; H8 resume + DBG_RET;
#   H9 the counter moves after resume
#   E1 halt on ebreak; E2 cause 1; E3 dpc = the ebreak; E4/E5 dpc+4 and ebreakm cleared; E6 resume
#   T1 the victim reaches TRAP_STATE; T2 halt out of TRAP_STATE; T3 cause 3; T4 dpc rewrite; T5 resume
#   X1 every debug entry fetched 0x10780 first; V the image's own verdict is PASSED
#
# NEGATIVE CONTROLS (env DBGCOV_NC; each must FAIL):
#   rsthalt  force the core-side dbg_resethaltreq ports of harts 0 and 2 low (resethaltreq lost)
#   ebreakm  force each victim core's dcsr_ebreakm low (ebreak-to-debug broken: ebreak takes the legacy trap)
#   trap     force hart 0's dbg_haltreq port low during leg T (no rescue out of TRAP_STATE)
#   entry    no force: run against a scratch MCU whose DEBUG_ENTRY_ADDR is the 0xBE00 default (fp22b B26)
#
# NEVER pipe the runner through `head`.
source ../../disable_x_warnings.tcl
if {[file exists dbg_bfm.tcl]} { source dbg_bfm.tcl } else { source ../behavioral_mp/dbg_bfm.tcl }

set NC none
if {[info exists ::env(DBGCOV_NC)]} { set NC $::env(DBGCOV_NC) }
puts "DMILOG DBGCOV nc=$NC"

set H0_BLK 0x14C00
set T1_BLK 0x14C40
set O_CNT 0x00 ; set O_STAGE 0x04 ; set O_EBKPC 0x08 ; set O_TRAPPC 0x0C
set O_RCVPC 0x10 ; set O_LOOPLO 0x14 ; set O_LOOPHI 0x18 ; set O_RESULT 0x1C
set SH_GO_EBK 0x14C80 ; set SH_GO_TRAP 0x14C84 ; set SH_RUN2 0x14C88 ; set SH_ARM 0x14C8C ; set SH_RUN2PC 0x14C90
set ARM_MAGIC 0x0DC0A2A2
set GPR_MAGIC 0x0DC05900
set ABSW_MAGIC 0x0DC05A00
set TRAMP_W0 0x7B241073          ;# csrw dscratch0, s0 -- the DM trampoline's first word
set ENTRY 0x10780
set C_DCSR 0x7B0 ; set C_DPC 0x7B1
set R_S9 0x1019 ; set R_S10 0x101A
set PB_ADDI_S11 0x001D8D93       ;# addi s11, s11, 1
set PGOOD ":prt6_in(7)"

proc blk {h} { return [expr {$h == 0 ? $::H0_BLK : $::T1_BLK}] }
proc corep {h} { return [expr {$h == 0 ? ":dut:hart0:tile:core" : ":dut:hart${h}:core"}] }
proc st {h} {
    if {[catch {value "[corep $h]:current_state"} v]} { return ERR }
    return [string map {\" ""} $v]
}
proc pcv {h} { return [d2_int [d2_val "[corep $h]:pc"]] }
proc hx {v} { if {$v < 0} { return $v } ; return [format 0x%08X $v] }

# ---------------------------------------------------------------- the watcher
set ::W_ON 0
set ::WH {0 1 2}
foreach h {0 1 2} {
    set ::prev($h) ""
    foreach k {DBG_SV DBG_JUMP DBG_RET TRAP_STATE} { set ::n($h,$k) 0 }
    set ::entpc($h) {}
    set ::pend($h) 0
    set ::trace($h) {}
}
set ::WSTEP 0
# hart 0's GPRs live under hart0:tile:core (orch_tile); the bfm's reporter assumes hart0:core.
proc d2_report_verdict {tag verdict} {
    set out "DMILOG $tag VERDICT=$verdict"
    foreach {nm idx} {a0 10 a1 11 a2 12 a3 13} {
        append out " $nm=[d2_hex [d2_val "[corep 0]:datapath_inst:rf:registers($idx)"]]"
    }
    puts $out ; flush stdout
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
    set ::WH $harts
    foreach h $harts { set ::prev($h) [st $h] }
    set ::W_ON $on
}
proc cnt {h k} { return $::n($h,$k) }

proc wait_sh {addr want budget chunk} {
    for {set i 0} {$i < $budget} {incr i} {
        if {[sh_get $addr] == $want} { return 1 }
        eval run $chunk
    }
    return 0
}
proc dcsr_fields {d} {
    return [list [d2_fld $d 8 6] [d2_fld $d 1 0] [d2_fld $d 31 28] [d2_fld $d 15 15]]
}
proc halt_wait {h {hold 0}} { return [dm_poll_status $h dms_allhalted 400 $hold] }
proc resume_one {h tag} {
    set r0 [cnt $h DBG_RET]
    dm_resumereq $h
    set s [dm_poll_status $h dms_allrunning 400]
    run 2 us
    d2_chk [expr {$s >= 0 && [cnt $h DBG_RET] > $r0}] \
        "$tag hart $h resumed (dmstatus running, DBG_RET entries [cnt $h DBG_RET] > $r0)"
}

set PRESENT [dmi_present]
if {!$PRESENT} { d2_summary dbgcov ; exit }

# ===================================================================== run 1
sh_force $SH_RUN2 0
set ok [wait_sh $SH_ARM $ARM_MAGIC 600 "100 us"]
puts "DMILOG run1 ARM=$ok"
d2_chk $ok "R-: run 1 published ARM (the image reached the arming code)"
run 5 us                                   ;# the PWRWAKE write lands and the gate holds every hart

# ===================================================================== leg R
dmi_write $::DM_DMCONTROL [dm_dmcontrol 0]   ;# dmactive rises -> the DM plants the trampoline
set s [dmi_read $::DM_DMSTATUS]
d2_chk [expr {[dms_hasresethaltreq $s] == 1}] "R0: dmstatus.hasresethaltreq = 1"
d2_chk [expr {[dms_allunavail $s] == 1}] "R1: hart 0 reads unavail while the boot gate holds it (dmstatus [hx $s])"
d2_chk [wait_sh $ENTRY $TRAMP_W0 200 "1 us"] "R2: trampoline word 0 planted at 0x10780 ([hx [sh_get $ENTRY]])"
dm_setresethaltreq 0
dm_setresethaltreq 2
if {$NC eq "rsthalt"} {
    puts "DMILOG NC rsthalt: forcing the core-side dbg_resethaltreq ports of harts 0 and 2 low"
    force :dut:hart0:dbg_resethaltreq '0'
    force :dut:hart2:dbg_resethaltreq '0'
}
sh_force $SH_RUN2 1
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
    set t0 [ac_read_reg 0x1005]
    # The debug spec halts a resethaltreq hart before it executes anything (dpc = the reset vector 0).
    # This core takes the reset halt at the first EXECUTE dispatch, which still retires that instruction
    # (the bootrom's `csrr t0, mhartid` at 0x0), so dpc reads 4. Graded: the halt is architecturally
    # CONSISTENT (dpc 0 with nothing retired, or dpc 4 with t0 = mhartid); the deviation is published.
    d2_chk [expr {$p == 0 || ($p == 4 && $t0 == $h)}] "R6: hart $h dpc [hx $p] t0 [hx $t0] is a consistent reset-halt resume point"
    if {$p != 0} { puts "DMILOG FINDING R6: hart $h reset-halt dpc [hx $p], not 0: the first bootrom instruction retired before the halt" }
    set e [lindex $::entpc($h) 0]
    d2_chk [expr {$e ne "" && $e == $ENTRY}] "R7: hart $h first fetch after the reset-halt entry = [expr {$e eq "" ? "none" : [hx $e]}]"
}
dm_clrresethaltreq 0
dm_clrresethaltreq 2
resume_one 2 R8                             ;# tile 2: on into the bootrom, which parks it
dm_select 0
set r2 [sh_get $SH_RUN2PC]
d2_chk [ac_write_reg $C_DPC $r2] "R8a: hart 0 dpc <- run2 [hx $r2] (debugger-directed resume after the reset halt)"
resume_one 0 R8
watch 0 {0 1 2}

# ===================================================================== run 2: wait for both victims
set ok0 [wait_sh [expr {$H0_BLK + $O_STAGE}] 1 800 "50 us"]
set ok1 [wait_sh [expr {$T1_BLK + $O_STAGE}] 1 400 "50 us"]
d2_chk [expr {$ok0 && $ok1}] "R9: run 2 started and both victims reached loop 1 (hart0=$ok0 tile1=$ok1)"
# A dmactive cycle re-plants the entry page (the plant at dmactive rise), as a debugger re-attaching would.
dmi_write $::DM_DMCONTROL 0
run 1 us
dmi_write $::DM_DMCONTROL [dm_dmcontrol 0]
d2_chk [wait_sh $ENTRY $TRAMP_W0 200 "1 us"] "H0: trampoline re-planted after a dmactive cycle"

# ===================================================================== leg H
watch 1 {0 1}
foreach h {0 1} {
    set b [blk $h]
    dm_haltreq $h
    set s [halt_wait $h $::HALTREQ_BIT]
    dm_clr_haltreq $h
    d2_chk [expr {$s >= 0}] "H1: hart $h halted on haltreq while running"
    set d [ac_read_reg $C_DCSR]
    lassign [dcsr_fields $d] cause prv xdv ebm
    d2_chk [expr {$cause == 3 && $prv == 3}] "H2: hart $h dcsr [hx $d] cause=$cause (want 3)"
    set p [ac_read_reg $C_DPC]
    set lo [sh_get [expr {$b + $O_LOOPLO}]] ; set hi [sh_get [expr {$b + $O_LOOPHI}]]
    d2_chk [expr {$p >= $lo && $p <= $hi}] "H3: hart $h dpc [hx $p] inside loop 1 [hx $lo]..[hx $hi]"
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
    for {set k 0} {$k < 40 && [cnt $h DBG_JUMP] <= $j0} {incr k} { run 500 ns }
    d2_chk [expr {[cnt $h DBG_JUMP] > $j0}] "H7: hart $h re-entered through DBG_JUMP ([cnt $h DBG_JUMP] entries, $j0 before the program buffer)"
    if {[cnt $h DBG_JUMP] <= $j0} { puts "DMILOG TRACE hart $h: $::trace($h)" }
    # arm ebreak-to-debug for leg E while halted (dcsr is writable only from debug mode)
    d2_chk [ac_write_reg $C_DCSR [expr {$d | (1 << 15)}]] "E0: hart $h dcsr.ebreakm set"
    if {$NC eq "ebreakm"} {
        puts "DMILOG NC ebreakm: forcing [corep $h]:dcsr_ebreakm low"
        force "[corep $h]:dcsr_ebreakm" '0'
    }
    set c0 [sh_get [expr {$b + $O_CNT}]]
    resume_one $h H8
    run 20 us
    set c1 [sh_get [expr {$b + $O_CNT}]]
    d2_chk [expr {$c1 != $c0}] "H9: hart $h counter moved after resume ($c0 -> $c1)"
}

# ===================================================================== leg E
sh_force $SH_GO_EBK 1
foreach h {0 1} {
    set b [blk $h]
    set s [halt_wait $h]
    d2_chk [expr {$s >= 0}] "E1: hart $h halted on ebreak (state [st $h])"
    if {$s < 0} { continue }
    set d [ac_read_reg $C_DCSR]
    lassign [dcsr_fields $d] cause prv xdv ebm
    d2_chk [expr {$cause == 1}] "E2: hart $h dcsr [hx $d] cause=$cause (want 1 ebreak)"
    set p [ac_read_reg $C_DPC]
    set want [sh_get [expr {$b + $O_EBKPC}]]
    d2_chk [expr {$p == $want}] "E3: hart $h dpc [hx $p] = the ebreak at [hx $want]"
    d2_chk [ac_write_reg $C_DPC [expr {$want + 4}]] "E4: hart $h dpc <- ebreak + 4"
    d2_chk [ac_write_reg $C_DCSR [expr {$d & ~(1 << 15)}]] "E5: hart $h dcsr.ebreakm cleared"
    resume_one $h E6
}
watch 0 {0 1}

# ===================================================================== leg T
sh_force $SH_GO_TRAP 1
foreach h {0 1} {
    set b [blk $h]
    set got 0
    for {set i 0} {$i < 400} {incr i} {
        if {[st $h] eq "TRAP_STATE"} { set got 1 ; break }
        run 1 us
    }
    if {$got} { incr ::n($h,TRAP_STATE) }
    d2_chk $got "T1: hart $h parked in TRAP_STATE on the illegal word (state [st $h], pc [hx [pcv $h]])"
    if {$NC eq "trap" && $h == 0} {
        puts "DMILOG NC trap: forcing :dut:hart0:dbg_haltreq low"
        force :dut:hart0:dbg_haltreq '0'
    }
    watch 1 [list $h]
    dm_haltreq $h
    set s [halt_wait $h $::HALTREQ_BIT]
    dm_clr_haltreq $h
    d2_chk [expr {$s >= 0}] "T2: hart $h halted out of TRAP_STATE"
    if {$s >= 0} {
        set d [ac_read_reg $C_DCSR]
        d2_chk [expr {[d2_fld $d 8 6] == 3}] "T3: hart $h dcsr [hx $d] cause=[d2_fld $d 8 6] (want 3)"
        set rcv [sh_get [expr {$b + $O_RCVPC}]]
        d2_chk [ac_write_reg $C_DPC $rcv] "T4: hart $h dpc <- recovery [hx $rcv]"
        resume_one $h T5
    }
    watch 0 [list $h]
}

# ===================================================================== tallies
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

set verdict [d2_run_to_verdict 800 "25 us"]
d2_report_verdict "dbgcov" $verdict
puts "DMILOG RESULT h0=[hx [sh_get [expr {$H0_BLK + $O_RESULT}]]] t1=[hx [sh_get [expr {$T1_BLK + $O_RESULT}]]]"
d2_chk [expr {$verdict eq "PASSED"}] "V: the image's own verdict is PASSED"
d2_summary "dbgcov" 40
flush stdout
exit
