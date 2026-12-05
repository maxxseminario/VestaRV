# tile_boundary_followup.tcl -- queued follow-up for the standalone STA harness (launch_cut.sh stage I): worst slack
# per analysis view, check and tile (hart1..hart4) at the tile boundary pins (sh_rdata*, tcm_ext_*, every pin).
# Runs inside the harness session (needs $OUT, $TAG and its `sp` logger); writes $OUT/$TAG.tile_boundary.txt.
# queued follow-up for sta_signoff.tcl: the tile-boundary pins per view (sh_rdata, tcm_ext_*, every tile pin)
set fh [open $OUT/$TAG.tile_boundary.txt w]
foreach v [all_analysis_views] {
  foreach {chk flag} {setup -late hold -early} {
    foreach h {hart1 hart2 hart3 hart4} {
      foreach {tag pat} [list sh_rdata mcu0/$h/sh_rdata* tcm_ext mcu0/$h/tcm_ext_* all mcu0/$h/*] {
        set line "$v $chk $h $tag : NA"
        catch {
          set pc [report_timing -collection -view $v $flag -to [get_pins $pat] -max_paths 1 -nworst 1]
          foreach_in_collection p $pc {
            set line [format "%-20s %-5s %-5s %-8s slack %8.3f  %s -> %s" $v $chk $h $tag [get_property $p slack] \
              [get_object_name [get_property $p launching_point]] [get_object_name [get_property $p capturing_point]]]
          }
        }
        puts $fh $line
      }
    }
  }
}
close $fh
sp "tile boundary follow-up written to $OUT/$TAG.tile_boundary.txt"
