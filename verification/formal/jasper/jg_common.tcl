# VestaRV: shared helpers for the JasperGold FPV scripts in this directory.
#
# Sourced by fabric_props.tcl, pmp_props.tcl and core_d5.tcl. Knobs are ENVIRONMENT
# variables (JG_*), not `jg -define`, so the same script runs unchanged under
# run_jg.sh, by hand, and under dryrun.tcl (plain tclsh with stub commands).
#
# Written 2026-11-28 (backlog B9) with NO JasperGold on the host: never executed by
# jg. dryrun.tcl has exercised every line of Tcl here against stubs and checked every
# signal name a property uses against the VHDL. What it cannot check is the jg
# command dialect; the places that guess are wrapped in fallbacks and logged, so the
# first real run says which form the installed release took (see jg_try).

set ::FV_JASPER [file dirname [file normalize [info script]]]
set ::FV_FORMAL [file normalize "$::FV_JASPER/.."]
set ::FV_ROOT   [file normalize "$::FV_JASPER/../../.."]

# ---------------------------------------------------------------------------
# Knobs
# ---------------------------------------------------------------------------
proc knob {name default} {
    if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
    return $default
}

set ::JG_OUT [knob JG_OUT "$::FV_JASPER/out"]
file mkdir $::JG_OUT

# RTL path with a fail-first hook: JG_SRC_<TAG>=<scratch copy> replaces one file,
# so a mutant never has to be made in hdl/ (same contract as VESTA_SRC in
# run_core_pmp_props.sh). The substitution is logged so a mutant run cannot be
# mistaken for a clean one.
proc rtl {rel {tag ""}} {
    set path "$::FV_ROOT/$rel"
    if {$tag ne ""} {
        set ov [knob JG_SRC_$tag ""]
        if {$ov ne ""} {
            if {![file exists $ov]} { error "JG_SRC_$tag=$ov does not exist" }
            puts "jg_common: MUTANT $rel replaced by $ov"
            lappend ::JG_MUTANTS "$tag=$ov"
            return [file normalize $ov]
        }
    }
    if {![file exists $path]} { error "missing RTL $path" }
    return $path
}
set ::JG_MUTANTS {}

# ---------------------------------------------------------------------------
# Dialect fallbacks. Try each candidate command until one is accepted; log which.
# A real design error is reported with every candidate's message, so it is not
# mistaken for a dialect problem.
# ---------------------------------------------------------------------------
proc jg_try {what cands} {
    set errs {}
    foreach c $cands {
        if {![catch {uplevel #0 $c} msg]} {
            puts "jg_common: $what accepted as: $c"
            lappend ::JG_DIALECT "$what: [lindex $c 0] [lindex $c 1]"
            return $msg
        }
        lappend errs "  $c\n    -> $msg"
    }
    error "jg_common: no form of '$what' was accepted:\n[join $errs \n]"
}
set ::JG_DIALECT {}

proc vhdl_analyze {files} {
    set std [knob JG_VHDL_STD ""]
    if {$std ne ""} { set flags [list $std] } else { set flags {-vhdl2008 -vhdl08 -vhdl2k} }
    set cands {}
    foreach f $flags { lappend cands [list analyze $f {*}$files] }
    jg_try "analyze (VHDL-2008)" $cands
}

# params: flat list name value name value ...
proc vhdl_elaborate {top params} {
    set p {}
    foreach {k v} $params { lappend p -parameter $k $v }
    jg_try "elaborate" [list \
        [list elaborate -vhdl -top $top {*}$p] \
        [list elaborate -top $top {*}$p]]
}

# ---------------------------------------------------------------------------
# Property bookkeeping. Every property is registered here so the summary can be
# written per name, with its kind and the PSL property it restates.
#   kind: assert | assume | cover
#   origin: the .psl property it restates, "new" for a generalisation with no PSL
#           twin, or "harness" for a viol/cov bit of fv/*.vhd
# Expressions are SVA syntax over VHDL names ([] slices, ==, &&), which is what the
# Jasper Tcl property commands take for VHDL designs.
# ---------------------------------------------------------------------------
set ::JG_PROPS {}
proc prop {kind name expr {origin new}} {
    switch -- $kind {
        assert { assert -name $name $expr }
        assume { assume -name $name $expr }
        cover  { cover  -name $name $expr }
        default { error "prop: bad kind $kind" }
    }
    lappend ::JG_PROPS [list $kind $name $origin $expr]
}

# VHDL enum literal in an expression. Jasper reads VHDL enumeration literals by
# name; if the installed release refuses that, JG_ENUM_POS=1 switches every use to
# the literal's POSITION, which is how the enum is encoded (vesta_pkg.vhd states its
# cpu_state order is a contract: new states are appended at the tail).
proc enum_lit {lit pos} {
    if {[knob JG_ENUM_POS 0]} { return $pos }
    return $lit
}

# Position of a literal in a VHDL enumeration type, read from the source, so the
# fallback encoding never goes stale against an edit to the type.
proc enum_pos {file type lit} {
    # Line-based: a whole-file RE here is greedy in Tcl's engine whatever the `?` says.
    set fh [open $file r]; set lines [split [read $fh] "\n"]; close $fh
    set body ""; set on 0
    foreach l $lines {
        regsub -- {--.*$} $l "" l
        if {!$on && [regexp -nocase "^\\s*type\\s+$type\\s+is\\s*\\((.*)$" $l -> rest]} {
            set on 1; set l $rest
        }
        if {$on} {
            set k [string first ")" $l]
            if {$k >= 0} { append body [string range $l 0 [expr {$k-1}]]; break }
            append body $l ","
        }
    }
    if {!$on} { error "enum_pos: type $type not found in $file" }
    set lits {}
    foreach x [split $body ","] {
        set x [string trim $x]
        if {$x ne ""} { lappend lits [string toupper $x] }
    }
    set i [lsearch -exact $lits [string toupper $lit]]
    if {$i < 0} { error "enum_pos: $lit not in $type ($file): $lits" }
    return $i
}

# Bit slice [hi:lo] of master i's field in a flattened vector, as SVA text.
proc slice {sig i w} {
    return "${sig}\[[expr {($i+1)*$w-1}]:[expr {$i*$w}]\]"
}

# ---------------------------------------------------------------------------
# Prove and report.
# Covers first: an unreachable cover means the environment is over-constrained and
# every proof is hollow. The summary lists every registered property with its
# status; bounded results are quoted as bounded, never rounded up to proven.
# ---------------------------------------------------------------------------
proc jg_status {name} {
    foreach n [list "<embedded>::$name" $name] {
        if {![catch {get_status $n} s]} { return $s }
    }
    return "?"
}

proc jg_prove_and_report {tag} {
    set lim [knob JG_TIME_LIMIT 2h]
    catch {set_prove_time_limit $lim}
    set covers {}; set asserts {}
    foreach p $::JG_PROPS {
        lassign $p kind name
        if {$kind eq "cover"}  { lappend covers $name }
        if {$kind eq "assert"} { lappend asserts $name }
    }
    foreach group [list $covers $asserts] {
        if {![llength $group]} { continue }
        set names {}
        foreach n $group { lappend names "<embedded>::$n" }
        if {[catch {prove -property $names} msg]} {
            puts "jg_common: prove -property <list> refused ($msg); proving one at a time"
            foreach n $names { if {[catch {prove -property $n} m]} { puts "jg_common: prove $n: $m" } }
        }
    }

    set csv [open "$::JG_OUT/$tag.status.csv" w]
    puts $csv "kind,name,status,origin"
    set bad 0
    foreach p $::JG_PROPS {
        lassign $p kind name origin
        if {$kind eq "assume"} { continue }
        set s [jg_status $name]
        puts $csv "$kind,$name,$s,$origin"
        if {$kind eq "assert" && ![string match -nocase "proven*" $s]} { incr bad }
        if {$kind eq "cover"  && ![string match -nocase "covered*" $s]} { incr bad }
    }
    close $csv
    catch {report -summary -force -file "$::JG_OUT/$tag.summary.txt"}
    set fh [open "$::JG_OUT/$tag.meta.txt" w]
    puts $fh "tag $tag"
    puts $fh "mutants [expr {[llength $::JG_MUTANTS] ? $::JG_MUTANTS : {none}}]"
    foreach d $::JG_DIALECT { puts $fh "dialect $d" }
    foreach k [lsort [array names ::env JG_*]] { puts $fh "env $k=$::env($k)" }
    puts $fh "not_proven_or_not_covered $bad"
    close $fh
    puts "jg_common: $tag: [llength $asserts] asserts, [llength $covers] covers, $bad not proven/covered -> $::JG_OUT/$tag.status.csv"
}