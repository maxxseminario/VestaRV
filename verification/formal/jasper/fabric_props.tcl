# VestaRV: JasperGold FPV of fabric_props.psl (shared-fabric arbiter properties),
# restated at the RTL units for N masters, with the hart_tile boundary as assumptions.
#
# *** UNEXECUTED (no jg on the host, 2026-11-28). dryrun.tcl has run every line
# against stubs and checked every signal name. ***
#
#   JG_N=7 JG_ENV=free jg -fpv -batch -proj <dir> fabric_props.tcl
#   JG_N=7 JG_ENV=tile jg -fpv -batch -proj <dir> fabric_props.tcl
#   (run_jg.sh runs both, plus the fail-first mutants)
#
# DUT: mp_arbiter + resv_unit + mutex_bank, wired as hdl/common/MCU.vhd wires them,
# through fv/fabric_fv.vhd (free master-side and slave-side inputs). The PSL in
# ../fabric_props.psl binds to arb_lat_tb at N=4 and is only as good as that bench's
# stimulus; here the same claims are proven over every input sequence at the
# shipped N=7 (mp_arb0: harts 0-4, DMA0 = 5, debug module = 6).
#
# JG_ENV=free  no environment assumption at all. The safety set is expected to
#              PROVE here: none of P_ARB_MUTEX, P_ARB_SEN_UNDER_GRANT, P_ATTRIB_*,
#              P_NOREGRANT_*, P_RESV_* depends on master behaviour. Proving them
#              free is the strongest result and also covers masters whose
#              contract is not the tile's (DMA0, DM) and the pd_iso_en clamp,
#              which can drop a tile's req before its done (MCU.vhd 4127-4165).
# JG_ENV=tile  the hart_tile depth-1 registered boundary as assumptions (A_*),
#              plus the harness's own contract (asm_ok). Adds the harness viol
#              bits (the fabric_formal_props.psl contracts: lock atomicity, LR/SC,
#              mutex claim) and, with JG_LIVE=1 (default), liveness.
#
# Tile-boundary assumptions (JG_ENV=tile), per master i, derived from
# hdl/common/hart_tile.vhd (bnd_req_r / bnd_done_r, depth 1) and mp_arbiter's header:
#   A_HOLD_i     a raised req is held up to and including its done cycle.
#   A_STABLE_i   we/addr/wdata/lr_sc are stable while that request is held (one
#                boundary register, one depth, the issuing core frozen).
#   A_RELEASE_i  after done the stale-high req falls within JG_STALE_MAX cycles
#                (default 4: done crosses the inbound stage, the ack flop clears
#                sh_req_int, and the outbound stage carries the low; arb_lat_tb
#                measures 1+2*depth). Needed only for liveness and non-vacuity of
#                NOREGRANT's release; the safety set does not rely on it.
#   A_MCU_TIES   (N=7 only) lock(5), lock(6), lr_sc(13:10) are tied 0 in MCU.vhd
#                (DMA0 and DM never lock or reserve).
# Liveness-only fairness (JG_LIVE=1):
#   A_LOCK_FAIR_i  a held lock is eventually dropped (the core's AMO flow ends;
#                  the release valve exists for exactly this).
#   A_STALL_BOUND  s_stall (TCM aperture in flight) lasts at most JG_STALL_MAX
#                  cycles (default 8; the aperture answers in 5 mclk).

source [file join [file dirname [file normalize [info script]]] jg_common.tcl]

set N   [knob JG_N 7]
set MW  [knob JG_MW 3]
set AW  [knob JG_AW 12]
set ENV [knob JG_ENV free]
set LIVE [knob JG_LIVE 1]
set STALE_MAX [knob JG_STALE_MAX 4]
set STALL_MAX [knob JG_STALL_MAX 8]
set TAG [knob JG_TAG "fabric_props_N${N}_${ENV}"]
if {$ENV ni {free tile}} { error "JG_ENV must be free or tile, got $ENV" }
if {(1 << $MW) < $N} { error "JG_MW=$MW too small for JG_N=$N" }

clear -all
vhdl_analyze [list \
    [rtl hdl/common/constants.vhd] \
    [rtl hdl/common/periph_regs.vhd] \
    [rtl hdl/common/regs/vhdl/mutex_bank_regs_pkg.vhd] \
    [rtl hdl/common/mp_arbiter.vhd ARB] \
    [rtl hdl/common/resv_unit.vhd RSV] \
    [rtl hdl/common/mutex_bank.vhd MTX] \
    "$::FV_FORMAL/fv/fabric_fv.vhd"]
vhdl_elaborate fabric_fv [list N $N MW $MW AW $AW]

clock clk
reset -expression {!resetn}

set arbf [rtl hdl/common/mp_arbiter.vhd]
set ST_LOCKED [enum_lit LOCKED [enum_pos $arbf state_t LOCKED]]

# ---------------------------------------------------------------------------
# Environment
# ---------------------------------------------------------------------------
if {$ENV eq "tile"} {
    for {set i 0} {$i < $N} {incr i} {
        prop assume A_HOLD_$i   "\$rose(req\[$i\]) |-> (req\[$i\] until_with done\[$i\])"
        prop assume A_STABLE_$i "\$rose(req\[$i\]) |=> ((\$stable([slice we $i 4]) && \$stable([slice addr $i $AW]) && \$stable([slice wdata $i 32]) && \$stable([slice lr_sc $i 2])) until_with done\[$i\])"
        prop assume A_RELEASE_$i "done\[$i\] |-> ##\[1:$STALE_MAX\] !req\[$i\]"
        if {$LIVE} {
            prop assume A_LOCK_FAIR_$i "lock\[$i\] |-> s_eventually !lock\[$i\]"
        }
    }
    if {$N == 7 && [knob JG_MCU_TIES 1]} {
        prop assume A_MCU_TIES "!lock\[5\] && !lock\[6\] && (lr_sc\[13:10\] == 4'b0000)"
    }
    if {$LIVE} {
        prop assume A_STALL_BOUND "s_stall |-> ##\[1:$STALL_MAX\] !s_stall"
    }
    # The harness's own statement of the master contract (fv/fabric_fv.vhd env).
    prop assume A_HARNESS_ASM_OK "asm_ok" harness
}

# ---------------------------------------------------------------------------
# fabric_props.psl, restated for N masters. Origin column = the PSL name.
# ---------------------------------------------------------------------------
prop assert P_ARB_MUTEX "\$onehot0(gnt)" P_ARB_MUTEX
prop assert P_ARB_SEN_UNDER_GRANT "s_en |-> (|gnt)" P_ARB_SEN_UNDER_GRANT
# s_master is MW bits wide and 2**MW > N at N=7: an out-of-range index is a
# mis-attribution the PSL (N=4, MW=2, every code legal) could not state.
prop assert P_ATTRIB_RANGE "s_en |-> (s_master < $N)" new
for {set i 0} {$i < $N} {incr i} {
    prop assert P_ATTRIB_M$i "(s_en && (s_master == $i)) |-> gnt\[$i\]" P_ATTRIB_M[expr {$i < 4 ? $i : "x"}]
    # PSL `next (a until_ b)` is the weak inclusive until: SVA until_with.
    prop assert P_NOREGRANT_M$i "done\[$i\] |=> (!gnt\[$i\] until_with !req\[$i\])" P_NOREGRANT_M[expr {$i < 4 ? $i : "x"}]
}
prop assert P_RESV_SUPPRESS_ONLY "(s_we_g != s_we) |-> (s_we_g == 4'b0000)" P_RESV_SUPPRESS_ONLY
# Kept verbatim although it is a TAUTOLOGY (formal_status.md, owner decision open):
# it proves at depth 0 whatever the RTL does. Listed so the summary shows it, not
# because its PROVEN means anything.
prop assert P_RESV_GATED_IS_QUIET "(s_en && (s_we_g == 4'b0000)) |-> ((s_we_g != s_we) || (s_we == 4'b0000))" P_RESV_GATED_IS_QUIET

# ---------------------------------------------------------------------------
# Non-vacuity: fabric_witness.psl's witnesses as covers, plus the shapes that make
# NOREGRANT and the lock path non-trivial. Every one must be COVERED.
# ---------------------------------------------------------------------------
prop cover W_GRANTED "|gnt" W_GRANTED
prop cover W_SEN "s_en" W_SEN
prop cover W_RESV_SUPPRESS "s_we_g != s_we" W_RESV_SUPPRESS
prop cover W_LOCK_HELD "|lock" W_LOCK_HELD
prop cover W_LOCKED "arb.state == $ST_LOCKED" new
prop cover W_CONTENDED "req\[0\] && req\[[expr {$N-1}]\] && gnt\[0\]" new
prop cover W_STALL_HELD "s_stall && !s_en && (|gnt)" new
for {set i 0} {$i < $N} {incr i} {
    prop cover W_ATTRIB_M$i "s_en && (s_master == $i)" W_ATTRIB_M[expr {$i < 4 ? $i : "x"}]
    prop cover W_DONE_M$i "done\[$i\]" W_DONE_M[expr {$i < 4 ? $i : "x"}]
    # stale-high req after done, then observed low: the window NOREGRANT guards.
    prop cover W_REQ_STALE_M$i "done\[$i\] ##1 (req\[$i\] && !gnt\[$i\]) ##\[1:\$\] !req\[$i\]" W_REQ_STALE_M0
}

# ---------------------------------------------------------------------------
# tile env only: harness contracts (fabric_formal_props.psl + the S5 ledger) and
# liveness.
# ---------------------------------------------------------------------------
if {$ENV eq "tile"} {
    foreach {bit name origin} {
        0 MUTEX P_ARB_MUTEX  1 SEN P_ARB_SEN_UNDER_GRANT  2 ATTRIB P_ATTRIB_M*
        3 NOREGRANT P_NOREGRANT_M*  4 LOCK P_LOCK_ATOMIC  5 STARVE bounded-service
        6 SUPPRESS P_RESV_SUPPRESS_ONLY  7 SC_ATOMIC P_RESV_FAILED_SC_NO_WRITE
        8 SC_LIVE new  9 SC_FLAG P_RESV_SC_AFTER_FOREIGN_FAILS
        10 MTX_OLD P_MTX_CLAIM_RETURNS_OLD+P_MTX_NO_STEAL} {
        prop assert H_$name "!viol\[$bit\]" "harness:$origin"
    }
    foreach {bit name} {0 LOCK_WINDOW 1 LOCK_CONTENDED 2 RELEASE_VALVE 3 SC_COMMIT
                        4 SC_DIED 5 CLAIM_WON 6 CLAIM_BOUNCED 7 STALL_HELD} {
        prop cover C_$name "cov\[$bit\]" harness
    }
    if {$LIVE} {
        # No master that raises a request waits forever, and LOCKED is always left
        # (S5 carry 1, limit 3: the release valve). Neither is statable in simulation.
        for {set i 0} {$i < $N} {incr i} {
            prop assert L_SERVED_M$i "\$rose(req\[$i\]) |-> s_eventually done\[$i\]" new
        }
        prop assert L_LOCKED_EXITS "(arb.state == $ST_LOCKED) |-> s_eventually (arb.state != $ST_LOCKED)" new
    }
}

jg_prove_and_report $TAG
exit
