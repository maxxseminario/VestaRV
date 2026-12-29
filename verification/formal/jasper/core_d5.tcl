# VestaRV: JasperGold FPV of core_pmp_props.psl (D5: a PMP-denied access issues no
# data transaction), on the whole core vesta(struct) with ENABLE_PMP=true.
#
# *** UNEXECUTED (no jg on the host, 2026-11-28). dryrun.tcl has run every line
# against stubs and checked every signal name. Whole-core elaboration has never
# been tried in a formal tool; expect day-one work on the ClkGate latch. ***
#
#   jg -fpv -batch -proj <dir> core_d5.tcl            (run_jg.sh)
#
# In simulation (B8) each property finished ONCE, on hart 0, under one test. Here
# the claim is over every instruction stream (read_data is a free input, so every
# opcode, every EXECUTE shape and every dispatch arm is reachable), every
# interleaving of mem_ready stalls, IRQs, debug requests and SC verdicts.
#
# JG_ABSTRACT_PMP=1 (default): stopat on pmp_unit's two grant outputs, so pmp_d_deny
#   and pmp_f_deny_r take ANY value in ANY cycle. This over-approximates the real
#   grant function, which is sound for these safety properties (a proof with a free
#   deny holds for the real one) and removes the 608-bit PMP bank and CSR write
#   path from the cone. A CEX under the abstraction must be replayed with
#   JG_ABSTRACT_PMP=0 before it is called a bug: it may need a deny the real unit
#   cannot produce in that state.
# JG_ABSTRACT_PMP=0: the real pmp_unit; the deny must be built by CSR writes from
#   the free instruction stream. Expect bounded results; quote the bound.
#
# Tile boundary. The core sits inside hart_tile; every input below arrives from the
# tile (bus completion, read data, SC verdict, reservation level, IRQ lines, debug
# levels, sleep). JG_ENV=free leaves them all free: D5 must hold for ANY tile, and
# that is the claim. JG_ENV=tile adds the two tile facts that are structural, not
# behavioural: hart_id is a constant strap in 0..4, and the IRQ priority/enable
# straps do not change after reset. Use it only to rule out a CEX that needs a
# tile which cannot exist; a CEX that survives JG_ENV=tile is a core bug.
#
# Core configuration: the shipped Castalia core (MemoryMap.vhd CORE_ENABLE_*) with
# TRAPCSR+UMODE+PMP on, i.e. the B8 CastaliaPmp K4 row. JG_CORE_CFG=wide also turns
# on the optional memory sequencers (ZICBOZ, ZCMP, ZCMT, ZFINX, ZAWRS, ZACAS, ZABHA),
# which add dispatch arms the D5 guard must also cover.

source [file join [file dirname [file normalize [info script]]] jg_common.tcl]

set ENV      [knob JG_ENV free]
set ABSTRACT [knob JG_ABSTRACT_PMP 1]
set CFG      [knob JG_CORE_CFG ship]
set NIRQ     [knob JG_NUM_IRQS 16]
set ENTRIES  [knob JG_PMP_ENTRIES 16]
set TAG      [knob JG_TAG "core_d5_${CFG}_${ENV}_abs${ABSTRACT}"]
if {$ENV ni {free tile}} { error "JG_ENV must be free or tile, got $ENV" }
if {$CFG ni {ship wide}} { error "JG_CORE_CFG must be ship or wide, got $CFG" }

# File list = VESTA_PMP_RTL (verification/opensource_sim/pmp/defs.bzl): VESTA_ISA_RTL with
# pmp_unit.vhd inserted before controller.vhd. Read from the .bzl so it cannot drift.
proc vesta_pmp_rtl {} {
    set fh [open "$::FV_ROOT/verification/opensource_sim/isa/defs.bzl" r]; set t [read $fh]; close $fh
    if {![regexp {VESTA_ISA_RTL = \[(.*?)\]} $t -> body]} { error "VESTA_ISA_RTL not found" }
    set out {}
    foreach f [regexp -all -inline {"[^"]+"} $body] {
        set f [string trim $f {"}]
        if {$f eq "hdl/common/vesta/controller.vhd"} { lappend out [rtl hdl/common/vesta/pmp_unit.vhd PMP] }
        if {$f eq "hdl/common/vesta/vesta.vhd"} { lappend out [rtl $f VESTA]; continue }
        lappend out [rtl $f]
    }
    if {[llength $out] < 10} { error "VESTA_ISA_RTL parse gave [llength $out] files" }
    return $out
}

set params [list \
    NUM_IRQS $NIRQ \
    ENABLE_MUL true ENABLE_DIV true ENABLE_ATOMICS true ENABLE_COMPRESSED true \
    ENABLE_BITMANIP true ENABLE_IF_AHEAD true ENABLE_DEBUG true \
    ENABLE_TRAPCSR true ENABLE_UMODE true ENABLE_PMP true PMP_ENTRIES $ENTRIES]
if {$CFG eq "wide"} {
    lappend params ENABLE_ZICBOZ true ENABLE_ZCMP true ENABLE_ZCMT true ENABLE_ZFINX true \
                   ENABLE_ZAWRS true ENABLE_ZACAS true ENABLE_ZABHA true
}

clear -all
vhdl_analyze [vesta_pmp_rtl]
vhdl_elaborate vesta $params

# clk_cpu = ClkGate(clk, en_clk_cpu), a latch-based gate (hdl/common/sim/ClkGate.vhd).
# Model both clk edges so the latch's transparent phase is real; the properties are
# sampled on clk like the PSL (`default clock is rising_edge(clk)`), a superset of
# the clk_cpu edges.
jg_try "clock (both edges for the ClkGate latch)" {{clock clk -both_edges} {clock -both_edges clk}}
reset -expression {!resetn}

if {$ABSTRACT} {
    # The grants are std_logic signals in vesta(struct), driven by gen_pmp.pmp_inst.
    jg_try "stopat pmp_d_grant" {{stopat pmp_d_grant} {stopat gen_pmp.pmp_inst.d_grant}}
    jg_try "stopat pmp_f_grant" {{stopat pmp_f_grant} {stopat gen_pmp.pmp_inst.f_grant}}
}

if {$ENV eq "tile"} {
    prop assume A_HARTID_STRAP "\$stable(hart_id) && (hart_id < 5)"
    prop assume A_IRQ_STRAPS   "\$stable(irq_priority) && \$stable(irq_en) && \$stable(irq_recursion_en)"
}

set vf [rtl hdl/common/vesta/vesta_pkg.vhd]
set EXE [enum_lit EXECUTE [enum_pos $vf cpu_state EXECUTE]]

prop assert P_D5_DATA_DENY_NO_TXN \
    "(resetn && (current_state == $EXE) && pmp_d_deny) |-> !mem_access_instr" P_D5_DATA_DENY_NO_TXN
prop assert P_D5_FETCH_DENY_NO_TXN \
    "(resetn && (current_state == $EXE) && pmp_f_deny_r) |-> !mem_access_instr" P_D5_FETCH_DENY_NO_TXN

# core_pmp_witness.psl's antecedents as covers. With the abstraction these are
# trivially reachable; with JG_ABSTRACT_PMP=0 they need a CSR-programmed bank.
prop cover W_D5_DATA_DENY  "resetn && (current_state == $EXE) && pmp_d_deny" W_D5_DATA_DENY
prop cover W_D5_FETCH_DENY "resetn && (current_state == $EXE) && pmp_f_deny_r" W_D5_FETCH_DENY
# The data path the guard protects is live at all (the strobe is not stuck at 0).
prop cover W_MEM_ACCESS    "resetn && (current_state == $EXE) && mem_access_instr" new

jg_prove_and_report $TAG
exit