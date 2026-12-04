#!/usr/bin/env tclsh
# setupsize_test.tcl -- [FP23D 2026-12-04] offline suite for setupsize_lib.tcl (plain tclsh).  Synthetic report in
# the Innovus 20.1 tarpt layout (wrapped pin names included) and a synthetic cell library.
# Last line: "setupsize_test: N passed, M failed".
source [file join [file dirname [file normalize [info script]]] setupsize_lib.tcl]
set np 0 ; set nf 0
proc ok {name cond} { global np nf ; if {[uplevel 1 [list expr $cond]]} { incr np } else { incr nf ; puts "FAIL: $name" } }

set rpt {Path 1: VIOLATED Clock Gating Setup Check with Pin top/u/cg/ICG/CK
Endpoint:   top/u/cg/ICG/E (v) checked with  leading edge of 'clk'
Beginpoint: top/s/rst_reg/Q
= Slack Time                   -0.031
     Timing Path:
     +-------------------------------------------------------------------------------------+
     |      Pin              | Edge |    Net     |     Cell        | Delay | Arrival | Required |
     |-----------------------+------+------------+-----------------+-------+---------+----------|
     | top/s/clk_in          |  v   | ck         | SYS             |       |  16.000 |   15.969 |
     | top/s/rst_reg/CKN     |  v   | ck         | DFFNRPQX3QQ10TH | 0.007 |  20.074 |   20.043 |
     | top/s/rst_reg/Q       |  ^   | r          | DFFNRPQX3QQ10TH | 0.319 |  20.392 |   20.362 |
     | top/u/g1/A            |  ^   | r          | NAND2X0P7QQ10TH | 0.004 |  20.396 |   20.365 |
     | top/u/g1/Y            |  v   | n1         | NAND2X0P7QQ10TH | 0.200 |  20.596 |   20.565 |
     | top/u/very_long_name_ |  v   | n1         | AOI221X1QQ10TH  | 0.001 |  20.597 |   20.566 |
     | of_an_instance/B0     |      |            |                 |       |         |          |
     | top/u/very_long_name_ |  ^   | n2         | AOI221X1QQ10TH  | 0.459 |  21.056 |   21.025 |
     | of_an_instance/Y      |      |            |                 |       |         |          |
     | top/u/CTS_inv/A       |  ^   | n2         | INVX2QQ10TH     | 0.001 |  21.057 |   21.026 |
     | top/u/CTS_inv/Y       |  v   | n3         | INVX2QQ10TH     | 0.300 |  21.357 |   21.326 |
     | top/u/g4/A            |  v   | n3         | INVX0P8QQ10TH   | 0.001 |  21.358 |   21.327 |
     | top/u/g4/Y            |  ^   | n4         | INVX0P8QQ10TH   | 0.150 |  21.508 |   21.477 |
     | top/u/g5/A            |  ^   | n4         | BUFX4QQ10TH     | 0.001 |  21.509 |   21.478 |
     | top/u/g5/Y            |  ^   | n5         | BUFX4QQ10TH     | 0.020 |  21.529 |   21.498 |
     | top/u/cg/ICG/E        |  ^   | n5         | PREICGX2QQ10TH  | 0.001 |  21.530 |   21.499 |
     +-------------------------------------------------------------------------------------+
Path 2: MET Setup Check with Pin top/x/D
Endpoint:   top/x/D (^) checked
Beginpoint: top/s/rst_reg/Q
= Slack Time                    0.010
}
set p [ss::parse_tarpt $rpt]
ok "one violating path (MET one ignored)" {[llength $p] == 1}
lassign [lindex $p 0] slack ep bp data
ok "slack/endpoint/beginpoint" {$slack == -0.031 && $ep eq "top/u/cg/ICG/E" && $bp eq "top/s/rst_reg/Q"}
ok "data path starts at the beginpoint, ends at the endpoint" {[lindex $data 0 0] eq $bp && [lindex $data end 0] eq $ep}
ok "wrapped pin joined" {[lsearch -index 0 $data "top/u/very_long_name_of_an_instance/Y"] >= 0}
set st [ss::stages [lindex $p 0]]
ok "stages exclude the launch flop" {[lsearch -index 0 $st top/s/rst_reg] < 0}
ok "stage count" {[llength $st] == 5}
ok "AOI stage delay" {[lindex [lsearch -inline -index 0 $st top/u/very_long_name_of_an_instance] 2] == 0.459}

set lib {NAND2X0P7QQ10TH NAND2X1QQ10TH NAND2X1P4QQ10TH NAND2X2QQ10TH AOI221X1QQ10TH AOI221X2QQ10TH INVX0P8QQ10TH INVX1QQ10TH INVX1P2QQ10TH INVX2QQ10TH INVX3QQ10TH BUFX4QQ10TH NAND2X1P4ZZ10TH}
ok "upsize ratio 1.5" {[ss::upsize NAND2X0P7QQ10TH $lib {} 1.5] eq "NAND2X1P4QQ10TH"}
ok "upsize keeps the suffix" {[ss::upsize NAND2X1QQ10TH $lib {} 1.5] eq "NAND2X2QQ10TH"}
ok "upsize skips dont_use" {[ss::upsize NAND2X0P7QQ10TH $lib {NAND2X1P4QQ10TH} 1.5] eq "NAND2X2QQ10TH"}
ok "upsize: next larger when none reaches the ratio" {[ss::upsize AOI221X1QQ10TH $lib {} 3.0] eq "AOI221X2QQ10TH"}
ok "upsize: none at the top" {[ss::upsize BUFX4QQ10TH $lib {} 1.5] eq ""}
ok "split cell" {[ss::split_cell AO21BX2MQ10TH] eq {AO21B 2 MQ10TH}}

set pl [ss::plan $p $lib {} 3 1.5 0.04 {DFF* *ICG* PREICG*}]
ok "plan: three slowest sizeable stages, CTS_ instance skipped" {[lmap x $pl {lindex $x 0}] eq {top/u/very_long_name_of_an_instance top/u/g1 top/u/g4}}
ok "plan: targets" {[lmap x $pl {lindex $x 2}] eq {AOI221X2QQ10TH NAND2X1P4QQ10TH INVX1P2QQ10TH}}
ok "plan: min delay cut" {[llength [ss::plan $p $lib {} 3 1.5 0.25 {}]] == 1}
ok "plan: an instance once over two paths" {[llength [ss::plan [concat $p $p] $lib {} 3 1.5 0.04 {}]] == 3}

puts "setupsize_test: $np passed, $nf failed"
