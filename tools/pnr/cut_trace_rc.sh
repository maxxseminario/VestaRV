# cut_trace_rc.sh -- record what a HAND-WRITTEN cut script would run, without running it (skip-and-record tracer).
#
#   tools/pnr/cut_trace.sh <stage> <raw-out> <script> [args...]      (the only supported entry point)
#   python3 tools/pnr/cut_trace.py canon <raw-out> > ref.tsv
#
# cut_trace.sh copies the script, sources THIS file as the copy's second line and runs it with a PATH whose
# write-capable programs are shims that exit 97.  A DEBUG trap (extdebug: a non-zero trap return SKIPS the command)
# lets builtins that only change shell state (cd, export, assignments, tests, loops, function calls) and a short list
# of read-only programs run, and records every other simple command -- unexpanded, with the values of the variables it
# names, its positional parameters and the exported environment -- as an 'S' record for cut_trace.py.  A skipped
# command applies no redirection.
# NEVER load this through BASH_ENV: bash disables extdebug set from a script's startup file ("cannot start debugger")
# and the trap then RUNS every command (2026-12-04: that is how fp23d's Genus logs were clobbered).  The trap
# kills its shell if extdebug is not on.
# Not safe against a COMPOUND command whose redirection writes a file ( ( ... ) > f ): cut_trace.sh points those at
# /dev/null in the copy.  launch_cut.sh's own dry-run does not use this (its wrapper lc_run prints 'A' records).
shopt -s extdebug
set -T
if ! shopt -q extdebug; then echo "cut_trace_rc.sh: extdebug is OFF -- refusing to trace (commands would RUN)" >&2; exit 99; fi
_LC_RS=$'\x1e'
_LC_US=$'\x1f'
_lc_tr() {
    [[ -n ${_LC_IN:-} ]] && return 0
    shopt -q extdebug || { echo "cut_trace_rc.sh: extdebug went OFF -- killing the traced shell" >&2; kill -9 $$; }
    local _lc_c=$BASH_COMMAND _lc_w _lc_n _lc_v _lc_names=() _lc_s _lc_rest _LC_IN=1
    _lc_w=${_lc_c%%[[:space:]]*}
    case "$_lc_w" in
        _lc_tr|export|cd|pushd|popd|set|local|declare|typeset|'['|'[['|test|true|false|:|for|select|while|until|case|'(('|let|shift|continue|break|shopt|unset|read|readonly|trap)
            return 0 ;;
    esac
    # a plain assignment (no command word after it) runs; NAME=v cmd ... is recorded
    if [[ $_lc_w =~ ^[A-Za-z_][A-Za-z0-9_]*\+?= ]]; then
        if /usr/bin/python3 -c 'import shlex,sys,re
s=sys.argv[1]
while True:
    i=s.find("$(")
    if i<0: break
    d=0; j=i+1
    while j<len(s):
        d+= (s[j]=="(") - (s[j]==")")
        if d==0: break
        j+=1
    s=s[:i]+"X"+s[j+1:]
try: t=shlex.split(s, posix=True)
except ValueError: sys.exit(1)
sys.exit(0 if t and all(re.match(r"^[A-Za-z_][A-Za-z0-9_]*\+?=", x) for x in t) else 1)' "$_lc_c" 2>/dev/null; then
            return 0
        fi
    fi
    declare -F "$_lc_w" >/dev/null 2>&1 && return 0
    # read-only programs run (so $(...) and conditionals behave) unless they write through a redirection
    case "$_lc_w" in
        grep|md5sum|cat|head|tail|cut|wc|sort|uniq|ls|date|stat|basename|dirname|cmp|diff|awk|tr|pgrep|readlink|realpath)
            [[ $_lc_c != *'>'[!\&]* || $_lc_c =~ ^[^\>]*2\>/dev/null[^\>]*$ ]] && return 0 ;;
        sed)
            [[ $_lc_c != *' -i'* && $_lc_c != *'>'* ]] && return 0 ;;
    esac
    # record
    _lc_s=$_lc_c
    while [[ $_lc_s =~ \$\{?#?([A-Za-z_][A-Za-z0-9_]*) ]]; do
        _lc_names+=("${BASH_REMATCH[1]}")
        _lc_rest=${_lc_s#*"${BASH_REMATCH[0]}"}
        [ "$_lc_rest" = "$_lc_s" ] && break
        _lc_s=$_lc_rest
    done
    {
        printf '%s%s' S "$_LC_US" "${LC_STAGE:-?}" "$_LC_US" "$PWD" "$_LC_US" "$_lc_c" "$_LC_US"
        printf '%s%s' "$#" "$_LC_US"
        for _lc_v in "$@"; do printf '%s%s' "$_lc_v" "$_LC_US"; done
        printf '%s%s' "${#_lc_names[@]}" "$_LC_US"
        for _lc_n in "${_lc_names[@]}"; do
            if [[ -v $_lc_n ]]; then printf '%s%s1%s%s%s' "$_lc_n" "$_LC_US" "$_LC_US" "${!_lc_n}" "$_LC_US"
            else printf '%s%s0%s%s' "$_lc_n" "$_LC_US" "$_LC_US" "$_LC_US"; fi
        done
        local -a _lc_ex
        mapfile -t _lc_ex < <(compgen -e)
        printf '%s%s' "${#_lc_ex[@]}" "$_LC_US"
        for _lc_n in "${_lc_ex[@]}"; do printf '%s=%s%s' "$_lc_n" "${!_lc_n}" "$_LC_US"; done
        printf '%s' "$_LC_RS"
    } >> "${LC_TRACE_OUT:?LC_TRACE_OUT}"
    return 1
}
trap '_lc_tr "$@"' DEBUG
