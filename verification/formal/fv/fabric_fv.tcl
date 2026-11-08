# VestaRV: JasperGold FPV setup for the shared fabric.
#
# *** UNEXECUTED. *** Written 2026-11-04 with no JasperGold on the host. Nothing
# below has ever been parsed by the tool. The harness it loads HAS been run under
# GHDL on random traffic (run_fv.py), which is simulation and not a proof.
# Expect the Tcl to need small fixes for the installed release; a licence or
# syntax error here says nothing about the design.
#
#   jg -fpv -batch -tcl fabric_fv.tcl -define N 5 -define MW 3
#   jg -fpv -batch -tcl fabric_fv.tcl -define N 7 -define MW 3     (the shipped mp_arb0)
#
# Day-one order, matching jasper_install.md section 4:
#   1. jg -version; confirm a seat is really held with lmstat while it is open.
#   2. Run this at N=5. Read the cover results BEFORE the proofs: an unreachable
#      cover means the assumptions are vacuous and every proof below is hollow.
#   3. Negative control: re-run on an RTL copy carrying a mutant from run_fv.py
#      (f_noregrant_last is the best first one) and see the counterexample. The
#      first counterexample to trust is one you forced.
#   4. Then N=7, which is the configuration that ships.

if {![info exists N]}  { set N 5 }
if {![info exists MW]} { set MW 3 }
set here [file dirname [file normalize [info script]]]
set root [file normalize "$here/../../.."]

clear -all
analyze -vhdl08 \
    $root/hdl/common/constants.vhd \
    $root/hdl/common/periph_regs.vhd \
    $root/hdl/common/regs/vhdl/mutex_bank_regs_pkg.vhd \
    $root/hdl/common/mp_arbiter.vhd \
    $root/hdl/common/resv_unit.vhd \
    $root/hdl/common/mutex_bank.vhd \
    $here/fabric_fv.vhd

elaborate -vhdl -top fabric_fv -parameter N $N -parameter MW $MW -parameter AW 12

# The fabric runs on free-running mclk with one async active-low reset.
clock clk
reset -expression {resetn = '0'}

# Entry conditions from K7 section 3a and the master contract.
assume -name ENV_MASTER_CONTRACT {asm_ok = '1'}

# The S4 Jasper ledger, restated at N masters. viol bit -> property, and what it
# retires. Bit numbers are the V_* constants in fabric_fv.vhd.
#   0 MUTEX      P_ARB_MUTEX
#   1 SEN        P_ARB_SEN_UNDER_GRANT
#   2 ATTRIB     P_ATTRIB_M*
#   3 NOREGRANT  P_NOREGRANT_M*                    (K7 3a(c))
#   4 LOCK       P_LOCK_ATOMIC, arbitrary interleavings: S5 carry 1, limit 1
#   5 STARVE     bounded service; also the release valve: S5 carry 1, limit 3
#   6 SUPPRESS   P_RESV_SUPPRESS_ONLY              (K7 3a(c))
#   7 SC_ATOMIC  LR/SC atomicity against any writer
#   8 SC_LIVE    an undisturbed SC is not killed
#   9 SC_FLAG    sc_fail agrees with the commit
#  10 MTX_OLD    P_MTX_CLAIM_RETURNS_OLD and P_MTX_NO_STEAL, every interleaving
foreach {bit name} {0 MUTEX 1 SEN 2 ATTRIB 3 NOREGRANT 4 LOCK 5 STARVE 6 SUPPRESS
                    7 SC_ATOMIC 8 SC_LIVE 9 SC_FLAG 10 MTX_OLD} {
    assert -name P_$name "viol($bit) = '0'"
}

# Non-vacuity. All eight were hit on GHDL random traffic; if one is unreachable
# here the assumptions are too strong, and that is a harness bug, not a pass.
foreach {bit name} {0 LOCK_WINDOW 1 LOCK_CONTENDED 2 RELEASE_VALVE 3 SC_COMMIT
                    4 SC_DIED 5 CLAIM_WON 6 CLAIM_BOUNCED 7 STALL_HELD} {
    cover -name C_$name "cov($bit) = '1'"
}

# Cover first. Bounded results are a result: quote the bound, never round up.
prove -property {C_*} -time_limit 15m
prove -property {P_*} -time_limit 2h
report -summary -file fabric_fv_N${N}.summary -force
exit
