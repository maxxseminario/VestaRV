# memmap_const.tcl -- [FP23C 2026-12-03] read a constant of the generated hdl/common/MemoryMap.vhd from a Tcl flow.
# Tracked in the VestaRV repo; the tile Genus flow (genus/hart_tile_pt/tcl/hart_tile_pt.genus.tcl, gitignored) sources
# it IN PLACE from the repo and names the tile ISA generics from the SAME MemoryMap.vhd it elaborates, so a config flip
# (isa.tileMul etc., platform/common/python/generate.py) reaches the hardened macro with no tcl edit.
# tools/python/check_tile_boundary_generics.py resolves `set VAR [memmap_const NAME]` the same way.
#   set ::MEMMAP_VHD <path to MemoryMap.vhd> ; memmap_const TILE_ENABLE_MUL   -> true | false | <literal>
# A missing file, a missing constant or a duplicate is an ERROR (never a default).
proc memmap_const {name {file ""}} {
	if {$file eq ""} {
		if {![info exists ::MEMMAP_VHD]} { error "memmap_const: set ::MEMMAP_VHD to the MemoryMap.vhd the run elaborates" }
		set file $::MEMMAP_VHD
	}
	if {[catch {open $file r} fh]} { error "memmap_const: cannot read $file" }
	set txt [read $fh] ; close $fh
	set hits {}
	foreach line [split $txt "\n"] {
		regsub -- {--.*$} $line "" line
		if {[regexp -nocase "^\\s*constant\\s+$name\\s*:\\s*\[A-Za-z_ ()0-9-\]+?\\s*:=\\s*(\[^;\]+?)\\s*;" $line -> v]} { lappend hits [string trim $v] }
	}
	if {[llength $hits] != 1} { error "memmap_const: constant $name found [llength $hits] time(s) in $file" }
	set v [lindex $hits 0]
	if {[string tolower $v] in {true false}} { return [string tolower $v] }
	return $v
}
