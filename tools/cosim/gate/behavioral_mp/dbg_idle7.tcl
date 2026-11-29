# VestaRV: the dtmcs.idle = 7 claim, measured class by class.
#
#   ./xrun_dbg_verify.sh verify_castalia ../kf8/xrv32ua-p-d5sessmp.rcf dbg_idle7.tcl
#   D3_TCK_HALF_NS=40 ./xrun_dbg_verify.sh ...     # 100 ns TCK, above the rated floor
#   D3_TCK_HALF_NS=200 ./xrun_dbg_verify.sh ...    # 420 ns TCK, the OpenOCD operating point
#
# THE IMAGE MUST BE ONE THAT NEVER TERMINATES (d5sessmp). riscv_tb ends the run the
# moment hart 0 writes its a0 verdict, and a short ISA image such as rv32ui-p-add does
# that a few ms in: the sweep then stops silently after its first rows and xrun exits
# with no error line. d5sessmp runs to the tb's 100 ms watchdog, and this sweep needs
# about 8 ms of simulated time at 140 ns TCK.
#
# The TRM's DEBUG chapter says: dtmcs.idle = 7 is derived from the slowest DMI
# transaction class (data0 and the program-buffer words are proxied into shared
# memory through the arbiter) against a TCK period of at least 140 ns and a
# 24 MHz mclk; the worst class needs six idle cycles and 7 gives one of margin.
# dbg_tapdtm.tcl's D22 checks the contract on the FAST class only (dmstatus).
# This file sweeps the dwell from 0 to 8 Run-Test/Idle cycles on four classes
# and counts busy captures, so the record shows WHERE each class stops going
# busy, not just that 7 is enough:
#
#   fast     dmstatus read         a DM register, 8-10 mclk
#   slow_w   data0 write           proxied into shared 0x10680 through the arbiter
#   slow_r   data0 read            proxied read of the same word
#   pb_w     progbuf0 write        proxied into the program-buffer word
#
# Every trial is isolated by a settle in Run-Test/Idle after its
# capture (12 cycles), so a busy counted at dwell d is caused by dwell d alone. A busy
# capture is followed by dmireset, which abandons the outstanding transaction
# (d3_spec 2), so the next trial starts clean.
#
# CHECKS (DMILOG CHECK lines):
#   I1-I4  at the advertised dwell every class produces 0 busy captures
#   I5     NEGATIVE CONTROL: at dwell 0 at least one slow class goes busy, so
#          the field is doing work at this TCK and I1-I4 are not vacuous.
#          At a long TCK (420 ns) I5 is EXPECTED to fail: that is the measured
#          reason stock OpenOCD, which ignores idle, works there and not at 140 ns.
# The per-class minimum zero-busy dwell is printed as DMILOG IDLE7 MINDWELL.
#
# NEVER pipe the runner through `head`.
source ../../disable_x_warnings.tcl
if {[file exists dbg_bfm.tcl]} { source dbg_bfm.tcl } else { source ../behavioral_mp/dbg_bfm.tcl }
if {[file exists dbg_tap.tcl]} { source dbg_tap.tcl } else { source ../behavioral_mp/dbg_tap.tcl }

set NTRIAL 16
if {[info exists ::env(IDLE7_TRIALS)]} { set NTRIAL $::env(IDLE7_TRIALS) }
set MAXDWELL 8

set PRESENT [tap_present]

# Boot the chip: the DM and its proxy path need a clock and the shared RAM.
run 2 ms

set PERIOD [expr {$::TAP_SETUP_NS + 2 * $::TAP_HALF_NS}]
puts "DMILOG IDLE7 tck_period_ns=$PERIOD half=$::TAP_HALF_NS setup=$::TAP_SETUP_NS trials=$NTRIAL"

array set busy {}
array set mindwell {}
set CLASSES {fast slow_w slow_r pb_w}

if {$PRESENT} {
    tap_init
    tap_calibrate_idle 8
    set ADV $::TAP_IDLE_ADV
    # dmactive = 1: the proxy path is live only with the DM active.
    dmi_write_tap $::DM_DMCONTROL 1
    # Seed data0 and progbuf0 so the slow reads have a word to fetch.
    dmi_write_tap $::DM_DATA0 0x1D1E0000
    dmi_write_tap $::DM_PROGBUF0 0x00000013

    foreach cls $CLASSES {
        set mindwell($cls) -1
        for {set d 0} {$d <= $MAXDWELL} {incr d} {
            set n 0
            for {set i 0} {$i < $NTRIAL} {incr i} {
                switch $cls {
                    fast   { tap_dmi_scan 1 0 $::DM_DMSTATUS }
                    slow_w { tap_dmi_scan 2 [expr {0x1D1E0000 + ($d << 8) + $i}] $::DM_DATA0 }
                    slow_r { tap_dmi_scan 1 0 $::DM_DATA0 }
                    pb_w   { tap_dmi_scan 2 [expr {0x00000013 + ($i << 20)}] $::DM_PROGBUF0 }
                }
                tap_idle $d
                set r [tap_dmi_scan 0 0 0]
                if {[lindex $r 0] == $::TAPRSP_BUSY} {
                    incr n
                    tap_dmireset
                } elseif {[lindex $r 0] == $::TAPRSP_FAILED} {
                    puts "DMILOG IDLE7 UNEXPECTED_FAILED class=$cls dwell=$d trial=$i"
                    tap_dmireset
                }
                tap_idle 12
            }
            set busy($cls,$d) $n
            if {$n == 0 && $mindwell($cls) < 0} { set mindwell($cls) $d }
            puts "DMILOG IDLE7 class=$cls tck_period_ns=$PERIOD dwell=$d busy=$n of $NTRIAL"
            flush stdout
        }
        puts "DMILOG IDLE7 MINDWELL class=$cls tck_period_ns=$PERIOD min_zero_busy_dwell=$mindwell($cls) advertised=$ADV"
    }

    set k 1
    foreach cls $CLASSES {
        d2_chk [expr {$busy($cls,$ADV) == 0}] \
            "I$k: class $cls at the advertised dwell idle=$ADV, TCK $PERIOD ns: $busy($cls,$ADV) busy captures in $NTRIAL, want 0"
        incr k
    }
    set slow0 [expr {$busy(slow_w,0) + $busy(slow_r,0) + $busy(pb_w,0)}]
    d2_chk [expr {$slow0 > 0}] \
        "I5: NEGATIVE CONTROL -- at dwell 0, TCK $PERIOD ns, the slow classes produced $slow0 busy captures (w=$busy(slow_w,0) r=$busy(slow_r,0) pb=$busy(pb_w,0)); want > 0 so that idle is doing work at this TCK (expected to FAIL at 420 ns)"
}

tap_cost "dbg_idle7"
tap_summary "dbg_idle7" $PRESENT 5
flush stdout
