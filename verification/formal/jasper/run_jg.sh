#!/usr/bin/env bash
# VestaRV: run the JasperGold FPV set: clean proofs, then fail-first mutants.
#
#   ./run_jg.sh --dryrun          tclsh stub run, no jg needed (rc 0 = clean)
#   ./run_jg.sh --smoke           pmp_props only (smallest, combinational): day-one check
#   ./run_jg.sh                   everything below
#   ./run_jg.sh fabric|pmp|core|mutants
#
# Clean runs (each one jg licence seat, run sequentially; -j via JG_PAR):
#   fabric_props  N=7 free, N=7 tile          (fabric_props.psl + harness + liveness)
#   pmp_props                                  (pmp_grant_props.psl + reference equivalence)
#   core_d5       ship/free/abs1, ship/tile/abs0   (core_pmp_props.psl)
# Mutants (scratch copies; hdl/ is never written). Each MUST produce a CEX on the
# named property, or the clean proof of that property means nothing:
#   arb_norel   mp_arbiter: drop `need_release(cur) <= '1'`   -> P_NOREGRANT_M*
#   resv_widen  resv_unit: suppression drives "1111"            -> P_RESV_SUPPRESS_ONLY
#   pmp_tor     pmp_unit: TOR a < hi becomes a <= hi            -> P_TOR_AT_HI_DENIES
#   core_d5     vesta: d_fault loses pmp_d_deny (B8's mutant)   -> P_D5_DATA_DENY_NO_TXN
#
# Output: $JG_OUT (default ./out/<date>), one <tag>.status.csv / .summary.txt /
# .meta.txt / .log per run, and verdict.txt. rc 0 only if every clean assert is
# proven, every cover covered and every mutant produced its CEX.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
export JG_OUT="${JG_OUT:-$HERE/out/$(date +%Y%m%d_%H%M%S)}"
mkdir -p "$JG_OUT"
WHAT="${1:-all}"

if [ "$WHAT" = "--dryrun" ]; then
    JG_DRY_OUT="$JG_OUT/dryrun" exec tclsh "$HERE/dryrun.tcl"
fi

# cdspaths.sh is not set -u clean.
if [ -f "$HOME/vestarv/cdspaths.sh" ]; then set +u; . "$HOME/vestarv/cdspaths.sh" >/dev/null 2>&1; set -u; fi
command -v jg >/dev/null || { echo "FATAL: jg not on PATH (JASPER_HOME=${JASPER_HOME:-unset}); see B9 REPORT.md install checklist"; exit 2; }
echo "jg: $(command -v jg)"; jg -version 2>&1 | head -3

run() {  # run <tag> <script> [ENV=VAL ...]
    local tag="$1" script="$2"; shift 2
    echo "== $tag ($*)"
    ( export JG_TAG="$tag" "$@"; cd "$JG_OUT" && \
      jg -fpv -batch -proj "$JG_OUT/jgproject_$tag" "$HERE/$script" ) > "$JG_OUT/$tag.log" 2>&1
    echo "   rc=$? log=$JG_OUT/$tag.log"
    [ -f "$JG_OUT/$tag.status.csv" ] || echo "   NO STATUS CSV: the script did not reach jg_prove_and_report (read the log)"
}

# mutant <name> <rel-file> <find> <replace>: writes a scratch copy, proves the edit took
mutant() {
    local name="$1" rel="$2" find="$3" repl="$4" dst="$JG_OUT/mutants/$1/$(basename "$2")"
    mkdir -p "$(dirname "$dst")"
    python3 -I - "$ROOT/$rel" "$dst" "$find" "$repl" <<'EOF' || exit 2
import sys
src, dst, find, repl = sys.argv[1:]
t = open(src).read()
if t.count(find) != 1:
    sys.exit(f"mutant: pattern occurs {t.count(find)}x in {src}, want 1")
open(dst, "w").write(t.replace(find, repl))
EOF
    cmp -s "$ROOT/$rel" "$dst" && { echo "FATAL: mutant $name did not change $rel"; exit 2; }
    echo "$dst"
}

status_of() { awk -F, -v n="$2" '$2==n {print $3}' "$JG_OUT/$1.status.csv" 2>/dev/null; }

clean_fabric() {
    run fabric_N7_free fabric_props.tcl JG_N=7 JG_ENV=free
    run fabric_N7_tile fabric_props.tcl JG_N=7 JG_ENV=tile
}
clean_pmp()  { run pmp pmp_props.tcl; }
clean_core() {
    run core_ship_free_abs1 core_d5.tcl JG_ENV=free JG_ABSTRACT_PMP=1
    run core_ship_tile_abs0 core_d5.tcl JG_ENV=tile JG_ABSTRACT_PMP=0 JG_TIME_LIMIT=4h
}
mutants() {
    local f
    f=$(mutant arb_norel hdl/common/mp_arbiter.vhd "need_release(cur) <= '1';" "") || exit 2
    run mut_arb_norel fabric_props.tcl JG_N=7 JG_ENV=free JG_SRC_ARB="$f"
    f=$(mutant resv_widen hdl/common/resv_unit.vhd "s_we_gated <= (others => '0') when" "s_we_gated <= \"1111\" when") || exit 2
    run mut_resv_widen fabric_props.tcl JG_N=7 JG_ENV=free JG_SRC_RSV="$f"
    f=$(mutant pmp_tor hdl/common/vesta/pmp_unit.vhd "return (a >= lo) and (a < hi);" "return (a >= lo) and (a <= hi);") || exit 2
    run mut_pmp_tor pmp_props.tcl JG_SRC_PMP="$f"
    f=$(mutant core_d5 hdl/common/vesta/vesta.vhd "d_fault <= pmp_d_deny or mis_d_fault;" "d_fault <= mis_d_fault;") || exit 2
    run mut_core_d5 core_d5.tcl JG_ENV=free JG_ABSTRACT_PMP=1 JG_SRC_VESTA="$f"
}

case "$WHAT" in
    --smoke) clean_pmp ;;
    fabric)  clean_fabric ;;
    pmp)     clean_pmp ;;
    core)    clean_core ;;
    mutants) mutants ;;
    all)     clean_pmp; clean_fabric; clean_core; mutants ;;
    *) echo "usage: $0 [--dryrun|--smoke|fabric|pmp|core|mutants|all]"; exit 2 ;;
esac

# ---- verdict -------------------------------------------------------------
V="$JG_OUT/verdict.txt"; : > "$V"; bad=0
for csv in "$JG_OUT"/*.status.csv; do
    [ -f "$csv" ] || continue
    tag=$(basename "$csv" .status.csv)
    case "$tag" in mut_*) continue ;; esac
    n=$(awk -F, 'NR>1 && (($1=="assert" && $3!~/^proven/) || ($1=="cover" && $3!~/^covered/))' "$csv" | wc -l)
    echo "$tag: $n assert/cover not proven/covered" >> "$V"; [ "$n" -eq 0 ] || bad=1
done
expect_cex() {  # expect_cex <tag> <property glob>
    [ -f "$JG_OUT/$1.status.csv" ] || return 0
    local hit; hit=$(awk -F, -v g="$2" 'NR>1 && $2 ~ g && $3 ~ /^cex/' "$JG_OUT/$1.status.csv" | wc -l)
    echo "$1: $hit CEX on /$2/ (want >= 1)" >> "$V"; [ "$hit" -ge 1 ] || bad=1
}
expect_cex mut_arb_norel  '^P_NOREGRANT_M'
expect_cex mut_resv_widen '^P_RESV_SUPPRESS_ONLY$'
expect_cex mut_pmp_tor    '^P_TOR_AT_HI_DENIES$'
expect_cex mut_core_d5    '^P_D5_DATA_DENY_NO_TXN$'
cat "$V"; echo "verdict: $([ $bad -eq 0 ] && echo PASS || echo FAIL) -> $V"
exit $bad
