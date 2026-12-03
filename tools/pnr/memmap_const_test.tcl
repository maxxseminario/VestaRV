# memmap_const_test.tcl -- offline suite for memmap_const.tcl.  tclsh tools/pnr/memmap_const_test.tcl -> "... 0 failed"
set S [file dirname [file normalize [info script]]]
source $S/memmap_const.tcl
set P 0 ; set F 0
proc ck {what got want} { if {$got eq $want} { puts "  ok    $what = $got" ; incr ::P } else { puts "  FAIL  $what = $got (want $want)" ; incr ::F } }
set tmp [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] mmc_[pid].vhd]
set fh [open $tmp w]
puts $fh "package MemoryMap is\n\tconstant TILE_ENABLE_MUL\t\t\t\t\t: boolean := TRUE;\t\t-- M: MUL\n\tconstant TILE_ENABLE_DIV : boolean := false; -- D\n\t-- constant TILE_ENABLE_DIV : boolean := true;\n\tconstant RamSize : integer := 8192;\n\tconstant DUP : boolean := true;\n\tconstant DUP : boolean := false;\nend package;"
close $fh
ck "boolean, tabs, upper case" [memmap_const TILE_ENABLE_MUL $tmp] true
ck "commented-out duplicate ignored" [memmap_const TILE_ENABLE_DIV $tmp] false
ck "integer literal" [memmap_const RamSize $tmp] 8192
ck "missing constant is an error" [catch {memmap_const NOPE $tmp}] 1
ck "duplicate constant is an error" [catch {memmap_const DUP $tmp}] 1
set ::MEMMAP_VHD $tmp
ck "::MEMMAP_VHD default" [memmap_const TILE_ENABLE_MUL] true
set repo [file normalize $S/../..]
if {[file exists $repo/hdl/common/MemoryMap.vhd]} {
	ck "the tree's MemoryMap.vhd names TILE_ENABLE_MUL" [expr {[memmap_const TILE_ENABLE_MUL $repo/hdl/common/MemoryMap.vhd] in {true false}}] 1
}
file delete $tmp
puts "memmap_const_test: $P passed, $F failed"
exit [expr {$F ? 1 : 0}]
