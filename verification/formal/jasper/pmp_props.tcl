# VestaRV: JasperGold FPV of pmp_grant_props.psl (pmp_unit grant function), over ALL
# inputs: every 128-bit cfg bank, every 480-bit addr bank, every address, both
# privileges, both access kinds.
#
# *** UNEXECUTED (no jg on the host, 2026-11-28). dryrun.tcl has run every line
# against stubs and checked every signal name. ***
#
#   jg -fpv -batch -proj <dir> pmp_props.tcl        (run_jg.sh)
#
# DUT: fv/pmp_fv.vhd, the same three instances pmp_formal_tb has (16 entries, 8
# entries, ENABLE_PMP=false) on shared free inputs, plus an independent byte-range
# reference model whose disagreement bits are viol(3:0).
#
# Hart-count and tile independent: pmp_unit is a pure function inside one core, so
# there is no tile-boundary assumption to make. The only "environment" is the input
# space, and it is left entirely free. Purely combinational, so every property is a
# plain boolean (no implication operator) and there is no clock or reset.
#
# Restated from the PSL (origin column = PSL name). The PSL's directed shapes are
# GENERALISED, never narrowed:
#   P_NAPOT_*  the bench used one 16-byte region at 0x1000 and six addresses; here
#              every 16-byte NAPOT region (pmpaddr low bits 01) at every base, every
#              address in and out of it, read or write.
#   P_TOR_*    the bench used hi = 0x1000 and four addresses; here every hi and
#              every address, with the full [0, hi) contract (P_TOR_OUT_DENIES).
#   *_F        fetch-side twins (X permission) of the data-side PSL shapes: new.
# NOT restated: P_NO_META_F16/D16/F8/D8. A two-valued engine has no 'X'; those four
# stay simulation properties (mutant-proven under Xcelium in B8).

source [file join [file dirname [file normalize [info script]]] jg_common.tcl]
set TAG [knob JG_TAG pmp_props]

clear -all
vhdl_analyze [list \
    [rtl hdl/common/constants.vhd] \
    [rtl hdl/common/vesta/pmp_unit.vhd PMP] \
    "$::FV_FORMAL/fv/pmp_fv.vhd"]
vhdl_elaborate pmp_fv {}

jg_try "clock (combinational)" {{clock -none}}
jg_try "reset (none)" {{reset -none}}

proc imp {a b} { return "!($a) || ($b)" }

set EMPTY      "(cfg_flat == 128'h0)"
set EMPTY_LO8  "(cfg_flat\[63:0\] == 64'h0)"
# Entry 0 only, L=0, RWX permitted. A=NAPOT is cfg 0x1F, A=TOR is cfg 0x0F.
set NAPOT16    "(cfg_flat\[7:0\] == 8'h1F) && (cfg_flat\[127:8\] == 120'h0) && (addr_flat\[1:0\] == 2'b01)"
set TOR0       "(cfg_flat\[7:0\] == 8'h0F) && (cfg_flat\[127:8\] == 120'h0)"
set D_IN_NAPOT "(d_addr\[31:4\] == addr_flat\[29:2\])"
set F_IN_NAPOT "(f_addr\[31:4\] == addr_flat\[29:2\])"
set D_BELOW_HI "(d_addr\[31:2\] < addr_flat\[29:0\])"
set F_BELOW_HI "(f_addr\[31:2\] < addr_flat\[29:0\])"

# --- the knob contract ---------------------------------------------------------
prop assert P_OFF_PERMISSIVE_F "foff" P_OFF_PERMISSIVE_F
prop assert P_OFF_PERMISSIVE_D "doff" P_OFF_PERMISSIVE_D
# --- empty bank: M grants, U denies (16 and 8 entries) ---------------------------
prop assert P_MMODE_NOMATCH_FETCH [imp "$EMPTY && f_priv_m" "f16"] P_MMODE_NOMATCH_FETCH
prop assert P_MMODE_NOMATCH_DATA  [imp "$EMPTY && d_priv_m" "d16"] P_MMODE_NOMATCH_DATA
prop assert P_UMODE_NOMATCH_FETCH [imp "$EMPTY && !f_priv_m" "!f16"] P_UMODE_NOMATCH_FETCH
prop assert P_UMODE_NOMATCH_DATA  [imp "$EMPTY && !d_priv_m" "!d16"] P_UMODE_NOMATCH_DATA
prop assert P_MMODE_NOMATCH_FETCH8 [imp "$EMPTY && f_priv_m" "f8"] new
prop assert P_MMODE_NOMATCH_DATA8  [imp "$EMPTY && d_priv_m" "d8"] new
# --- entry-count truncation: the 8-entry unit ignores entries 8..15 --------------
prop assert P_DUT8_UPPER_DEAD_FETCH [imp "$EMPTY_LO8 && !f_priv_m" "!f8"] P_DUT8_UPPER_DEAD_FETCH
prop assert P_DUT8_UPPER_DEAD_DATA  [imp "$EMPTY_LO8 && !d_priv_m" "!d8"] P_DUT8_UPPER_DEAD_DATA
# --- NAPOT decode sensitivity, every base -------------------------------------
prop assert P_NAPOT_IN_GRANTS    [imp "$NAPOT16 && !d_priv_m && $D_IN_NAPOT"  "d16"]  P_NAPOT_IN_GRANTS
prop assert P_NAPOT_OUT_DENIES   [imp "$NAPOT16 && !d_priv_m && !$D_IN_NAPOT" "!d16"] P_NAPOT_OUT_DENIES
prop assert P_NAPOT_IN_GRANTS_F  [imp "$NAPOT16 && !f_priv_m && $F_IN_NAPOT"  "f16"]  new
prop assert P_NAPOT_OUT_DENIES_F [imp "$NAPOT16 && !f_priv_m && !$F_IN_NAPOT" "!f16"] new
# --- TOR decode including a = hi, every hi --------------------------------------
prop assert P_TOR_IN_GRANTS    [imp "$TOR0 && !d_priv_m && $D_BELOW_HI" "d16"] P_TOR_IN_GRANTS
prop assert P_TOR_AT_HI_DENIES [imp "$TOR0 && !d_priv_m && (d_addr\[31:2\] == addr_flat\[29:0\])" "!d16"] P_TOR_AT_HI_DENIES
prop assert P_TOR_OUT_DENIES   [imp "$TOR0 && !d_priv_m && !$D_BELOW_HI" "!d16"] new
prop assert P_TOR_IN_GRANTS_F  [imp "$TOR0 && !f_priv_m && $F_BELOW_HI" "f16"] new
prop assert P_TOR_OUT_DENIES_F [imp "$TOR0 && !f_priv_m && !$F_BELOW_HI" "!f16"] new

# --- full equivalence against the independent reference (fv/pmp_fv.vhd) ----------
# Retires the 2 x 100k random vectors of run_fv.py; subsumes every row above.
foreach {bit name} {0 REF_F16 1 REF_D16 2 REF_F8 3 REF_D8 4 OFF_F 5 OFF_D} {
    prop assert H_$name "!viol\[$bit\]" harness
}

# --- non-vacuity: each antecedent above, plus the harness strobes -----------------
prop cover W_UMODE_EMPTY "$EMPTY && !d_priv_m" W_UMODE_NOMATCH
prop cover W_NAPOT_IN    "$NAPOT16 && !d_priv_m && $D_IN_NAPOT" W_NAPOT_IN
prop cover W_NAPOT_OUT   "$NAPOT16 && !d_priv_m && !$D_IN_NAPOT" W_NAPOT_OUT
prop cover W_TOR_IN      "$TOR0 && !d_priv_m && $D_BELOW_HI && (addr_flat\[29:0\] != 30'h0)" W_TOR_IN
prop cover W_TOR_AT_HI   "$TOR0 && !d_priv_m && (d_addr\[31:2\] == addr_flat\[29:0\])" W_TOR_AT_HI
prop cover W_UPPER_ONLY  "$EMPTY_LO8 && (cfg_flat\[127:64\] != 64'h0) && !d_priv_m && d16" new
foreach {bit name} {0 UMODE_GRANT 1 UMODE_DENY 2 LATER_ENTRY_DECIDES 3 LOCK_BINDS_M} {
    prop cover C_$name "cov\[$bit\]" harness
}

jg_prove_and_report $TAG
exit
