# VestaRV: JasperGold FPV setup for the K7 section 3a core items.
#
# *** UNEXECUTED, and less certain than fabric_fv.tcl. *** Whole-core elaboration
# has not been tried in any formal tool. Expect work on the ROM-less bus, the
# regfile size and ClkGate before the first proof. Treat this as a plan in Tcl.
#
#   jg -fpv -batch -tcl core_commit.tcl
#
# Entry conditions K7 section 3a names:
#   (a) DEFERRAL 1, the F4b FPU_DONE clause
#   (b) DEFERRAL 2, the S3 PERM assertions
# Both are reachable only with the knobs on, so this elaborates a knobs-on core.
# The shipping rv32iac tile has ZFINX/ZCMP/ZCMT/ZICBOZ off; prove both polarities.
#
# S3 PERM is the best first core proof: the claim is combinational in
# (current_state, decode), so it may hold for ALL states with no reachability
# argument. If it fails on an unreachable state, that is an invariant to add, not
# a bug: an assertion on an unreachable encoding is why INITIALIZE needs care
# (finding SN-1).

set here [file dirname [file normalize [info script]]]
set root [file normalize "$here/../../.."]

clear -all
# The list is VESTA_ISA_RTL in opensource_sim/isa/defs.bzl, kept in that order.
set rtl {}
foreach line [split [exec python3 -c "
import re
t = open('$root/opensource_sim/isa/defs.bzl').read()
print('\\n'.join(re.findall(r'\"([^\"]+)\"', re.search(r'VESTA_ISA_RTL = \\\[(.*?)\\\]', t, re.S).group(1))))
"] "\n"] {
    lappend rtl $root/$line
}
analyze -vhdl08 {*}$rtl
elaborate -vhdl -top vesta \
    -parameter ENABLE_ZFINX true -parameter ENABLE_ZCMP true -parameter ENABLE_ZCMT true \
    -parameter ENABLE_ZICBOZ true -parameter PC_RST_VAL {x"00008200"}

clock clk
reset -expression {resetn = '0'}

# The design's own assertions are VHDL `assert` inside clocked processes. Restated
# here on the same terms, so a property name maps to vesta.vhd without guessing.
assert -name P_S3_RD {!(ci_rd_commit = '1' and rd_commit_allowed(current_state) = '0')}
assert -name P_S3_SP {!(ci_sp_commit = '1' and sp_commit_allowed(current_state) = '0')}
assert -name P_S3_ST {(ci_st_lanes and not st_commit_allowed(current_state)) = "0000"}
assert -name P_F4B   {!(current_state = FPU_DONE and reg_write_dp = '1'
                        and is_fp_multicycle = '0' and is_fp_fma = '0')}

# Non-vacuity for the same rows core_commit_witness.psl witnesses in simulation.
cover -name C_F4B_MULTI {current_state = FPU_DONE and reg_write_dp = '1' and is_fp_multicycle = '1'}
cover -name C_F4B_FMA   {current_state = FPU_DONE and reg_write_dp = '1' and is_fp_fma = '1'}

prove -property {C_*} -time_limit 30m
prove -property {P_*} -time_limit 4h
report -summary -file core_commit.summary -force
exit
