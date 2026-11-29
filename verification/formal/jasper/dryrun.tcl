# VestaRV: dry run of the JasperGold scripts under plain tclsh, with no jg.
#
#   tclsh dryrun.tcl            (run_jg.sh --dryrun calls this)
#
# Replaces every jg command the scripts use with a stub, then sources each script in
# each mode. Checks what can be checked without the tool:
#   * the Tcl itself runs to the end in every mode (loops, slices, knobs, fallbacks);
#   * every analyzed file exists;
#   * every elaborate -parameter is a generic of the top entity;
#   * every identifier in every property, and every stopat target, is a port,
#     signal or instance-qualified signal of the elaborated top (instance labels are
#     resolved to their entity's file);
#   * brackets and parentheses balance in every expression.
# It does NOT check jg's command dialect or SVA parsing; that is day one of the
# install (jasper_checklist in B9's REPORT.md). rc 0 = all clean.

set HERE [file dirname [file normalize [info script]]]
set ::DRY_ERRS 0
proc dry_err {msg} { puts "DRYRUN ERROR: $msg"; incr ::DRY_ERRS }

# ---------------------------------------------------------------- VHDL scanning
proc strip_comments {t} {
    regsub -all {/\*.*?\*/} $t "" t
    regsub -all -- {--[^\n]*} $t "" t
    return $t
}
proc vhdl_read {f} { set fh [open $f r]; set t [read $fh]; close $fh; return [strip_comments $t] }

# name -> file for every entity in the analyzed set
proc index_entities {files} {
    array set e {}
    foreach f $files {
        foreach line [split [vhdl_read $f] "\n"] {
            if {[regexp -nocase {^\s*entity\s+(\w+)\s+is\M} $line -> n]} { set e([string tolower $n]) $f }
        }
    }
    return [array get e]
}

# ports, generics, signals and instance labels -> entity of one entity+architecture.
# Line-based on purpose: whole-file non-greedy REs are pathological in Tcl's engine.
proc scope_of {file ent} {
    set names {}; set gens {}; set insts {}
    set mode none
    foreach line [split [vhdl_read $file] "\n"] {
        set l [string tolower $line]
        if {$mode eq "none" && [regexp "^\\s*entity\\s+[string tolower $ent]\\s+is" $l]} { set mode gen; continue }
        if {$mode eq "gen" || $mode eq "port"} {
            if {[regexp {^\s*end\M} $l]} { set mode arch; continue }
            if {[regexp {^\s*port\M} $l]} { set mode port }
            if {$mode eq "gen" && [regexp {^\s*(\w+)\s*:} $l -> g]} { lappend gens $g }
            if {$mode eq "port" && [regexp {^\s*(?:port\s*\()?\s*([\w\s,]+?)\s*:\s*(?:in|out|inout|buffer)\M} $l -> ns]} {
                foreach n [split $ns ","] { lappend names [string trim $n] }
            }
            continue
        }
        if {[regexp {^\s*signal\s+([\w\s,]+?)\s*:} $l -> ns]} {
            foreach n [split $ns ","] { lappend names [string trim $n] }
        }
        if {[regexp {^\s*(\w+)\s*:\s*entity\s+work\.(\w+)} $l -> lbl e]} { lappend insts $lbl $e }
        if {[regexp {^\s*(\w+)\s*:\s*(\w+)\s*$} $l -> lbl c] && $c ni {process block}} { lappend insts $lbl $c }
    }
    return [list $names $gens $insts]
}

set SVA_WORDS {until_with until s_until s_until_with s_eventually eventually always
               not and or nexttime s_nexttime throughout within intersect}

proc check_expr {where expr} {
    # balance
    foreach {o c} {( ) [ ]} {
        if {[regexp -all [string map {( \\( ) \\) [ \\[ ] \\]} $o] $expr] !=
            [regexp -all [string map {( \\( ) \\) [ \\[ ] \\]} $c] $expr]} {
            dry_err "$where: unbalanced $o$c in: $expr"
        }
    }
    # drop sized literals, numbers, $functions, enum literals handled by caller
    set e $expr
    regsub -all {\d+'[bhdo][0-9a-fA-F_xXzZ]+} $e " " e
    regsub -all {\$\w+} $e " " e
    foreach tok [regexp -all -inline {[A-Za-z_][\w]*(?:\.[A-Za-z_]\w*)?} $e] {
        set lt [string tolower $tok]
        if {$lt in $::SVA_WORDS} { continue }
        if {$lt in $::DRY_ENUMS} { continue }
        set parts [split $lt .]
        if {[llength $parts] == 1} {
            if {$lt ni $::DRY_NAMES} { dry_err "$where: '$tok' is not a port/signal of $::DRY_TOP" }
        } else {
            lassign $parts inst sig
            if {![dict exists $::DRY_INSTS $inst]} { dry_err "$where: no instance '$inst' in $::DRY_TOP"; continue }
            set ent [dict get $::DRY_INSTS $inst]
            if {![dict exists $::DRY_ENTS $ent]} { dry_err "$where: entity $ent of $inst not analyzed"; continue }
            lassign [scope_of [dict get $::DRY_ENTS $ent] $ent] n
            if {$sig ni $n} { dry_err "$where: '$sig' is not a signal of $inst ($ent)" }
        }
    }
}

# ---------------------------------------------------------------- jg stubs
proc clear {args} { set ::DRY_FILES {} }
proc analyze {flag args} {
    if {$flag ne "-vhdl2008"} { error "stub accepts -vhdl2008 only (fallback exercise)" }
    foreach f $args { if {![file exists $f]} { dry_err "analyze: missing $f" } ; lappend ::DRY_FILES $f }
}
proc elaborate {args} {
    if {[lindex $args 0] ne "-vhdl"} { error "stub: exercise the second elaborate form" }
    set top [string tolower [lindex $args [expr {[lsearch $args -top]+1}]]]
    set ::DRY_TOP $top
    set ::DRY_ENTS [index_entities $::DRY_FILES]
    if {![dict exists $::DRY_ENTS $top]} { dry_err "elaborate: top $top not in analyzed files"; return }
    lassign [scope_of [dict get $::DRY_ENTS $top] $top] ::DRY_NAMES gens ::DRY_INSTS
    for {set i 0} {$i < [llength $args]} {incr i} {
        if {[lindex $args $i] eq "-parameter"} {
            set g [string tolower [lindex $args [incr i]]]; incr i
            if {$g ni $gens} { dry_err "elaborate: $g is not a generic of $top (has: $gens)" }
        }
    }
    puts "  top=$top: [llength $::DRY_NAMES] names, [expr {[llength $::DRY_INSTS]/2}] instances, generics ok"
}
proc clock {args} { if {[lindex $args 0] eq "-both_edges"} { error "stub: exercise fallback" } }
proc reset {args} { if {[lindex $args 0] eq "-expression"} { check_expr reset [lindex $args 1] } }
proc stopat {sig} {
    if {[string first . $sig] >= 0} { error "stub: prefer the plain name" }
    if {[string tolower $sig] ni $::DRY_NAMES} { dry_err "stopat: $sig not a signal of $::DRY_TOP" }
}
foreach c {assert assume cover} {
    proc $c {- name expr} "check_expr \"$c \$name\" \$expr; lappend ::DRY_SEEN \$name"
}
proc prove {args} {}
proc set_prove_time_limit {args} {}
proc report {args} {}
proc get_status {n} { return "dry" }
rename exit exit_real
proc exit {args} { return -code error DRY_EXIT }

# ---------------------------------------------------------------- runs
set ::DRY_ENUMS {locked execute idle}
set runs {
    fabric_props.tcl {JG_N 7 JG_ENV free}
    fabric_props.tcl {JG_N 7 JG_ENV tile}
    fabric_props.tcl {JG_N 4 JG_MW 2 JG_ENV tile}
    fabric_props.tcl {JG_N 7 JG_ENV tile JG_ENUM_POS 1}
    pmp_props.tcl    {}
    core_d5.tcl      {JG_ENV free}
    core_d5.tcl      {JG_ENV tile JG_CORE_CFG wide JG_ABSTRACT_PMP 0}
}
set outdir [expr {[info exists ::env(JG_DRY_OUT)] ? $::env(JG_DRY_OUT) : [file join $HERE out dryrun]}]
foreach {script envs} $runs {
    foreach k [array names ::env JG_*] { unset ::env($k) }
    set ::env(JG_OUT) $outdir
    foreach {k v} $envs { set ::env($k) $v }
    set ::DRY_SEEN {}
    puts "== $script $envs"
    set before $::DRY_ERRS
    if {[catch {uplevel #0 [list source [file join $HERE $script]]} msg] && $msg ne "DRY_EXIT"} {
        dry_err "$script: Tcl error: $msg"
    }
    set dup [expr {[llength $::DRY_SEEN] - [llength [lsort -unique $::DRY_SEEN]]}]
    if {$dup} { dry_err "$script: $dup duplicate property names" }
    puts "  [llength $::DRY_SEEN] properties, [expr {$::DRY_ERRS - $before}] errors; dialect: $::JG_DIALECT"
}
puts [expr {$::DRY_ERRS ? "DRYRUN FAILED: $::DRY_ERRS errors" : "DRYRUN CLEAN"}]
exit_real [expr {$::DRY_ERRS ? 1 : 0}]
