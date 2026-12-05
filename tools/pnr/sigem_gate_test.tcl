#!/usr/bin/env tclsh
# sigem_gate_test.tcl -- [SIGEM 2026-12-04] offline suite for the database-free pieces of the signal/clock AC EM gate
# (sigem_gate_lib.tcl).  Plain tclsh, no licence.  Last line: "sigem_gate_test: N passed, M failed".
# The database half is proven on real cuts: fp23d chip + tile PASS at Tj 105 C; the same cuts with every limit scaled
# by SIGEM_GATE_LIMIT_SCALE (negative control) FAIL; a deck whose Irms equation uses the name deltaT ERRORs (unbound).
source [file join [file dirname [file normalize [info script]]] sigem_gate_lib.tcl]
set np 0 ; set nf 0
proc ok {name cond} { global np nf ; if {[uplevel 1 [list expr $cond]]} { incr np } else { incr nf ; puts "FAIL: $name" } }
proc err {name script} { global np nf ; if {[catch {uplevel 1 $script}]} { incr np } else { incr nf ; puts "FAIL (no error): $name" } }
proc tmpfile {txt} {
	set f [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] sigem_test_[pid]_[incr ::tmpn].rpt]
	set fh [open $f w] ; puts -nonewline $fh $txt ; close $fh ; return $f
}
set tmpn 0
set HDR " Irms/Limit    Irms          Limit     Ipeak/Limit    Ipeak         Limit         AppR   Iavg/Limit     Iavg          Limit     Width/CutArea FixWidth/FixCutNum      Cap          Layer     (x1        y1       x2       y2)     PathLength   BlechLength   Current_Direction  RMS_V2VFactor"
# rows in the format of the fp23d tile report (Innovus 20.12 verifyACLimit -detailed true -em_threshold 0); the
# limit columns are synthetic round numbers (no foundry limit in git)
set R_M4  "    0.37        0.324077+      0.900000  0.56         1.039223+       2.000000  0.050000   0.07        0.016502+       0.250000       0.100000       N/A             N/A            M4  (177.250     0.000  177.350    0.520)      R             1.100       N/A                       /  "
set R_VIA "    0.00        0.359621      N/A        0.00        24.621585       N/A        0.050000   0.00        5.87e-04+       0.500000       0.020000      1                 0.500494    VIA5  (632.850   354.050  632.950  354.350)     3.850          6.390      Down                       /  "
set R_PKV "    0.10        0.088000+      0.900000  13.33        24.640390*       2.000000  0.050000   0.00        5.88e-04+       0.250000       0.100000       N/A              0.500877      M6  (632.850   354.200  632.950  358.100)     1.900          6.390       N/A                       /  "
set R_UNB "    0.00        0.359896      N/A       0.56        1.039223+       2.000000  0.050000   0.07        0.016502+       0.250000       0.100000       N/A              0.500877      M3  (632.850   354.200  632.950  358.100)     1.900          6.390       N/A                       /  "
set R_AVGV "    0.20        0.180000+      0.900000  0.30         0.550000+       2.000000  0.050000   1.25        0.282620*       0.250000       0.100000       N/A             N/A            M2  (1.0 2.0 3.0 4.0)      R             1.100       N/A                       /  "
proc net {n f t {star ""}} { return "NET $n (2)   Eff Freq:      $f   Clock Freq:      0.025000   Type: $t   Mode$star: regular \n   PIN x  CELL: y\n      Trise:     0.192000   Tfall:      0.192000\n$::HDR\n" }

# --- parse_row / parse_net
lassign [sigemg::parse_row $R_M4] lay rr rl pr pl ar al
ok "row layer + ratios" {$lay eq "M4" && $rr == 0.37 && $pr == 0.56 && $ar == 0.07}
ok "row limits" {$rl == 0.900000 && $pl == 2.0 && $al == 0.250000}
lassign [sigemg::parse_row $R_VIA] lay rr rl pr pl
ok "via row: N/A limits kept as N/A" {$lay eq "VIA5" && $rl eq "N/A" && $pl eq "N/A"}
ok "header row is not data" {[sigemg::parse_row $HDR] eq ""}
ok "comment is not data" {[sigemg::parse_row "# UNITS: current in mA and other words here and more words to pad it out ok"] eq ""}
ok "net header" {[sigemg::parse_net "NET flash_clk_mem (14)   Eff Freq:      0.025000   Clock Freq:      0.025000   Type: Clk   Mode: regular "] eq {flash_clk_mem 0.025000 Clk 0}}
ok "ideal net header" {[lindex [sigemg::parse_net "NET WE (2)   Eff Freq:      0.001000   Clock Freq:      0.000000   Type: Data   Mode*: regular "] 3] == 1}
ok "eff freq with applied (design) pair" {[lindex [sigemg::parse_net "NET r (3)   Eff Freq:      0.001000 (0.000000)   Clock Freq:      0.000000   Type: Data   Mode: regular "] 1] == 0.001}

# --- parse_report: clean report (clock by isClock list and by Type Clk*, signal, ideal excluded)
set clean "[net ck0 0.025000 Clk]$R_M4\n$R_VIA\n[net dck 0.012500 Data]$R_M4\n[net sig1 0.012500 Data]$R_M4\n$R_M4\n[net WE 0.001000 Data *]$R_PKV\n"
set p [sigemg::parse_report [tmpfile $clean] {dck}]
ok "net count incl ideal" {[dict get $p nets] == 4}
ok "ideal list" {[dict get $p ideal] eq {WE}}
ok "clock class = Clk + isClock" {[dict get $p classes clock nets] == 2 && [dict get $p classes signal nets] == 1}
ok "clean passes" {![sigemg::fails $p]}
ok "ideal net's 13x peak never gates" {[dict get $p classes signal worst peak] == 0.56 && [dict get $p classes ideal worst peak] == 13.33}
ok "ideal class recorded" {[dict get $p classes ideal nets] == 1 && [dict get $p classes ideal viol_nets peak] == 1}
ok "worst + where" {[dict get $p classes clock worst rms] == 0.37 && [string match "ck0@M4" [dict get $p classes clock where rms]]}
ok "bound on every layer" {[sigemg::bind_problems [dict get $p bind]] eq {}}
ok "class line" {[string match "Tj 105 C clock  nets      2 | rms  viol_nets 0 segs 0 worst 0.370 | peak*worst 0.560 | avg *worst 0.070" [sigemg::class_line 105 clock $p]]}
ok "class line below record threshold" {[string match "*avg  viol_nets 0 segs 0 worst <0.5" [sigemg::class_line 105 clock $p 0.5]]}

# --- violations: an avg violation on a signal, a peak violation on a clock
set bad "[net WE 0.001000 Data *]$R_PKV\n[net ck0 0.025000 Clk]$R_PKV\n$R_M4\n[net s 0.012500 Data]$R_AVGV\n$R_AVGV\n$R_M4\n[net s2 0.012500 Data]$R_M4\n"
set p [sigemg::parse_report [tmpfile $bad] {}]
ok "violation fails" {[sigemg::fails $p]}
ok "clock peak viol counted" {[dict get $p classes clock viol_nets peak] == 1 && [dict get $p classes clock viol_segs peak] == 1}
ok "signal avg viol: 1 net, 2 segs" {[dict get $p classes signal viol_nets avg] == 1 && [dict get $p classes signal viol_segs avg] == 2}
ok "worst avg 1.25" {[dict get $p classes signal worst avg] == 1.25}
# the negative-control arithmetic: a ratio at exactly 1.0 violates
set at1 [string map {"0.37 " "1.00 "} $R_M4]
ok "ratio == 1.0 violates" {[sigemg::fails [sigemg::parse_report [tmpfile "[net a 0.0125 Data]$at1\n"] {}]]}

# --- binding: an Irms limit N/A on every M3 resistor (the deltaT deck) is an ERROR, not a pass
set unb "[net a 0.012500 Data]$R_UNB\n$R_M4\n"
set bp [sigemg::bind_problems [dict get [sigemg::parse_report [tmpfile $unb] {}] bind]]
ok "unbound rms on M3 caught" {[llength $bp] == 1 && [string match "rms: layer M3 has no numeric limit*" [lindex $bp 0]]}
ok "unbound report would otherwise pass" {![sigemg::fails [sigemg::parse_report [tmpfile $unb] {}]]}
set lowf "[net slow 0.000033 Clk][string map {"2.000000 " "N/A      "} $R_M4]\n"
set p [sigemg::parse_report [tmpfile $lowf] {}]
ok "peak N/A below 1 MHz is not a binding problem" {[dict get $p fast] == 0 && [sigemg::bind_problems [dict get $p bind] [expr {[dict get $p fast] > 0}]] eq {}}
ok "...but is one when a fast net exists" {[llength [sigemg::bind_problems [dict get $p bind] 1]] == 1}
ok "empty report: no metal resistor" {[llength [sigemg::bind_problems [dict get [sigemg::parse_report [tmpfile ""] {}] bind]]] == 3}
set vf [tmpfile ""]
ok "violation extract: 3 rows under 2 headers" {[sigemg::write_violations [tmpfile $bad] $vf] == 3}
set fh [open $vf] ; set vt [read $fh] ; close $fh
ok "violation extract keeps headers" {[regexp -all -line {^NET } $vt] == 2}
# --- skipped-net summary (fp23d chip, Tj 105)
set sk "Total Nets in Design:              188273
Total Selected Nets in Design:     188273
Total Analyzed Nets:                69827
Total Skipped Nets:                118446
  Non top scope nets:                                                  0
  Equivalent nets by Verilog Assign:                                 173
  P/G nets:                                                           12
  Constant nets:                                                    1949
  Nets without driver:                                            115893
  Physically broken nets:                                             81
  Nets without loading capacitance annotation:                         0
  Nets with SPEF back-annotation failures during simulation:           0
  Nets failed in analysis:                                             0

EM Violation Summary(Net Analyzed):
  Bogus line after:                                                  99
"
set d [sigemg::skip_summary $sk]
ok "skip summary numbers" {[dict get $d analyzed] == 69827 && [dict get $d physically_broken_nets] == 81 && [dict get $d p_g_nets] == 12}
ok "skip summary stops at the violation table" {![dict exists $d bogus_line_after]}
ok "clean skip summary" {[sigemg::skip_problems $d] eq {}}
ok "failed nets are an error" {[llength [sigemg::skip_problems [dict replace $d nets_failed_in_analysis 3]]] == 1}
ok "missing category is an error" {[llength [sigemg::skip_problems [dict remove $d nets_failed_in_analysis]]] == 1}
ok "no summary is an error" {[llength [sigemg::skip_problems [dict create]]] == 1}
set skl "#Nets without receiver:          2\n\tmcu0/a\n\tmcu0/b\n\n#Physically broken nets:           3\n\tprt1\[4\]\n\tresetn\n\tWE_3\n\n#Nets without loading capacitance annotation:            0\n"
set br [sigemg::skip_section $skl "Physically broken nets"]
ok "skip section names" {[llength $br] == 3 && [lindex $br 0] eq "prt1\[4\]" && [lindex $br 2] eq "WE_3"}
ok "skip section other" {[sigemg::skip_section $skl "Nets without receiver"] eq {mcu0/a mcu0/b}}
ok "skip section empty" {[sigemg::skip_section $skl "Nets without loading capacitance annotation"] eq {}}
err "garbled NET line is an error" { sigemg::parse_report [tmpfile "NET \n"] {} }

foreach f [glob -nocomplain [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] sigem_test_[pid]_*.rpt]] { file delete $f }
puts "sigem_gate_test: $np passed, $nf failed"
