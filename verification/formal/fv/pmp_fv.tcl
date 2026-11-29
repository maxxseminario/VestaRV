# VestaRV: JasperGold FPV setup for pmp_unit against the independent reference.
#
# *** UNEXECUTED. *** See fabric_fv.tcl: nothing here has been parsed by the tool.
#
#   jg -fpv -batch -tcl pmp_fv.tcl
#
# Pure combinational, so a proof is a SAT query over the 600-bit bank. Hart-count
# independent. Retires P_OFF_PERMISSIVE_F/D, P_MMODE_NOMATCH_*, P_UMODE_NOMATCH_*,
# P_TOR_*, P_NAPOT_* and P_DUT8_UPPER_DEAD_* in their full, not directed, form.
# P_NO_META_* is NOT retired: a two-valued engine has no 'X', so those four remain
# simulation properties and were mutant-proven there.

set here [file dirname [file normalize [info script]]]
set root [file normalize "$here/../../.."]

clear -all
analyze -vhdl08 \
    $root/hdl/common/constants.vhd \
    $root/hdl/common/vesta/pmp_unit.vhd \
    $here/pmp_fv.vhd
elaborate -vhdl -top pmp_fv

# No clock in the design. The tool still wants one declared for its time model.
clock -none
reset -none

foreach {bit name} {0 REF_F16 1 REF_D16 2 REF_F8 3 REF_D8 4 OFF_F 5 OFF_D} {
    assert -name P_$name "viol($bit) = '0'"
}
foreach {bit name} {0 UMODE_GRANT 1 UMODE_DENY 2 LATER_ENTRY_DECIDES 3 LOCK_BINDS_M} {
    cover -name C_$name "cov($bit) = '1'"
}

prove -property {C_*} -time_limit 15m
prove -property {P_*} -time_limit 2h
report -summary -file pmp_fv.summary -force
exit
