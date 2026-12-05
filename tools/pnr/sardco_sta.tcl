# tools/pnr/sardco_sta.tcl -- per-clock signoff STA of a SAR-DCO hart_tile_pt (TILE_PT_SARDCO=1) on a DB COPY.
#   env: M_DB (<...>.innovus.dat), M_OUT (dir), M_PERIODS (sar_dco periods to sweep, ns; default "8.333 14.286 16.667")
#   cd <scratch>; M_DB=db.dat M_OUT=out innovus -no_gui -batch -files .../sardco_sta.tcl
# Signoff extraction (Quantus, the tile's layer map), SI-aware delay calculation, both analysis views for setup AND
# hold.  For each sar_dco period: worst setup and hold slack per clock (endpoints captured by that clock), every
# view.  The first period is the constraint of record (8.333 ns = 120 MHz); 14.286 / 16.667 ns are 70 / 60 MHz,
# what the DCO guarantees at ss (feasibility note 2026-12-05).  Output: $M_OUT/sardco_sta.txt + reports.
set DB $::env(M_DB) ; set OUT $::env(M_OUT)
set PERIODS [expr {[info exists ::env(M_PERIODS)] ? $::env(M_PERIODS) : "8.333 14.286 16.667"}]
set QMAP /home/mseminario2/vestarv/innovus/common/shared/qrc_layermap_cln65_6x1z1u.ccl
file mkdir $OUT
set fh [open $OUT/sardco_sta.txt w]
proc w {s} { puts $::fh $s ; flush $::fh ; puts "### SARDCO-STA ### $s" }
setMultiCpuUsage -localCpu 8
restoreDesign $DB hart_tile_pt
set VIEWS {setup_analysis_view hold_analysis_view}
set_analysis_view -setup $VIEWS -hold $VIEWS
# M_CDC_SDC (optional): re-apply the RTL fragment's CDC bounds with the CURRENT sardco_lib.tcl (a DB hardened before a
# CDC-constraint fix is then measured under the fixed constraints; the record says when this was used).
if {[info exists ::env(M_CDC_SDC)] && $::env(M_CDC_SDC) ne ""} {
    source [file join [file dirname [file normalize [info script]]] sardco_lib.tcl]
    set sardco::LOG puts
    w "CDC bounds re-applied from $::env(M_CDC_SDC): [sardco::apply_cdc_bounds $::env(M_CDC_SDC)]"
}
setDelayCalMode -SIAware true
setExtractRCMode -engine postRoute -effortLevel signoff -qrcCmdType auto -qrcOutputMode rcdb -lefTechFileMap $QMAP
extractRC
proc slack {v flag clk} {
    set s NA
    catch { foreach_in_collection p [report_timing -collection -view $v $flag -max_paths 1 -to [all_registers -clock $clk]] { set s [get_property $p slack] } }
    # clock-gating / macro-pin endpoints (cmux ICGs, the channel macro pins) are not registers: take any endpoint too
    catch { foreach_in_collection p [report_timing -collection -view $v $flag -max_paths 1 -clock_to $clk] {
        set t [get_property $p slack] ; if {$s eq "NA" || ($t ne "" && $t < $s)} { set s $t } } }
    return $s
}
set CLKS {}
foreach_in_collection c [all_clocks] { set n [get_object_name $c] ; if {$n ni $CLKS} { lappend CLKS $n } }
w "clocks: $CLKS"
w "views: setup_analysis_view = ss 0.9V 125C worst-RC, hold_analysis_view = ff 1.1V -40C best-RC (both checked for setup and hold, SI on)"
set first 1
foreach per $PERIODS {
    if {!$first} {
        set_interactive_constraint_modes [all_constraint_modes -active]
        create_clock -name sar_dco -period $per [get_pins sdco_dco/ClkOut]
        # Re-declaring a clock drops its propagated state and uncertainty (first try: ideal clocks -> hold -0.236 ns
        # at 70 MHz, an artefact).  Restore both, with the fragment's numbers.
        set_propagated_clock [all_clocks]
        set sar [get_clocks -quiet {sar_dco sar_ddiv sar_mdiv sar_clk_m sar_clk_d sar_clk_dd}]
        set_clock_uncertainty -setup 0.30 $sar
        set_clock_uncertainty -hold  0.05 $sar
        set_interactive_constraint_modes {}
    }
    set mhz [format %.1f [expr {1000.0 / $per}]]
    foreach c $CLKS {
        set row [format "T(sar_dco)=%-7s (%5s MHz) %-14s" $per $mhz $c]
        foreach v $VIEWS { append row [format " | %-19s setup %8s hold %8s" $v [slack $v -late $c] [slack $v -early $c]] }
        w $row
    }
    foreach v $VIEWS {
        foreach c $CLKS {
            catch { report_timing -view $v -late  -max_paths 3 -nworst 1 -to [all_registers -clock $c] > $OUT/sardco_$per.$v.$c.setup.rpt }
            catch { report_timing -view $v -early -max_paths 3 -nworst 1 -to [all_registers -clock $c] > $OUT/sardco_$per.$v.$c.hold.rpt }
        }
        catch { report_timing -view $v -late -clock_to sar_dco -max_paths 20 -nworst 1 > $OUT/sardco_$per.$v.setup.rpt }
        catch { report_timing -view $v -early -max_paths 20 -nworst 1 -to [all_registers -clock {sar_dco sar_ddiv sar_clk_m sar_clk_d sar_clk_dd}] > $OUT/sardco_$per.$v.hold.rpt }
    }
    set first 0
}
catch { report_clock_timing -type skew -clock {sar_dco sar_clk_d sar_clk_dd sar_clk_m} > $OUT/sardco_skew.rpt }
catch { report_net -net [dbGet [dbGet -p top.insts.name sdco_dco].instTerms.net.name] > $OUT/sardco_clkout_net.rpt }
catch { report_constraint -all_violators > $OUT/all_violators.rpt }
close $fh
exit
