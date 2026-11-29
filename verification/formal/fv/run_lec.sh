#!/bin/bash
# =============================================================================
# verification/formal/fv/run_lec.sh -- RTL-vs-netlist LEC with Conformal.
#
# *** The `run` path is UNEXECUTED: no Conformal on this host. *** `check` IS
# executed and reads only; it needs no licence and no tool.
#
# Proposed replacement for genus/common/fv/run_lec.sh (F12). genus/ is gitignored
# and off limits to this task, so this lives here for the owner to adopt. The F12
# script cannot produce a verdict, for four measured reasons:
#   1. Genus's dofile ends `vpxmode` / `exit -f`. F12 appended its epilogue AFTER
#      that exit, so report_verification and friends never run.
#   2. The verdict grep wants "Compare results: EQUIVALENT", a line nothing in the
#      dofile prints. Every run would read NOT PROVEN, equivalent or not.
#   3. Its block list stops at hart_tile|orch_tile|MCU_PENTA: Topology B is absent,
#      and its black-box line names hart_tile where the chip has hart_tile_pt.
#   4. analyze_results keeps the untagged log name, so it reads a stale or absent
#      log.
#
#   usage:  run_lec.sh check [BLOCK...]     preflight, read-only, no tool needed
#           run_lec.sh run BLOCK [TAG]      the proof (needs lec)
#
# The verdict comes from the same get_compare_points calls the Genus dofile uses,
# written to a file before `vpxmode`, so it does not depend on any log format.
# Zero compared points is NOT a pass. Calibrate once before trusting it: a block
# against itself, then a netlist with one gate flipped, which must fail.
# =============================================================================
set -u
GENUS=${GENUS_ROOT:-$HOME/vestarv/genus}
ALL="hart_tile_pt orch_tile MCU_PENTA_pt MCU_PENTA_pt_b hart_tile MCU_PENTA"

top_of() {
	case "$1" in
		hart_tile|hart_tile_pt|orch_tile) echo "$1" ;;
		MCU_PENTA|MCU_PENTA_pt|MCU_PENTA_pt_b) echo MCU ;;
		*) return 1 ;;
	esac
}
# The tiles are compared by their own runs, so the MCU compare black-boxes them.
bbox_of() {
	case "$1" in
		MCU_PENTA) echo "hart_tile orch_tile" ;;
		MCU_PENTA_pt|MCU_PENTA_pt_b) echo "hart_tile_pt orch_tile" ;;
		*) echo "" ;;
	esac
}

# Every file the dofile reads must exist, relative to the block directory; and the
# dofile must have the tail this script splices into.
check_block() {
	local b=$1 top do fail=0
	top=$(top_of "$b") || { echo "$b: unknown block"; return 1; }
	do=$GENUS/$b/fv/$top/rtl_to_fv_map.do
	[ -f "$do" ] || { echo "$b: FAIL no dofile"; return 1; }
	local n=0 miss=0 f
	for f in $(grep -E '^read_(design|library)' "$do" | tr ' ' '\n' | grep -E '\.(vhd|vhdl|v|lib|gz)$' | sort -u); do
		n=$((n + 1))
		( cd "$GENUS/$b" && [ -e "$f" ] ) || miss=$((miss + 1))
	done
	local tail_ok=no
	[ "$(grep -vE '^\s*$' "$do" | tail -2 | tr -d '\n')" = "vpxmodeexit -f" ] && tail_ok=yes
	local stage
	stage=$(grep -oE '\bout[.A-Za-z0-9_]*/stage' "$do" | sort -u | tr '\n' ' ')
	local gen
	gen=$(sed -n 's/^# Generated on: \(.*\) CDT.*/\1/p;s/^# Generated on: \(.*\) CST.*/\1/p' "$do" | head -1)
	[ "$miss" = 0 ] || fail=1
	[ "$tail_ok" = yes ] || fail=1
	printf '%-16s %s  reads %d, missing %d  tail=%s  stage=%s (%s)\n' "$b" \
		"$([ $fail = 0 ] && echo READY || echo BLOCKED)" "$n" "$miss" "$tail_ok" "${stage:-none}" "$gen"
	return $fail
}

# A tile's fv_map is only useful if it is the tile the chip instantiates. Port
# lists are the cheap, already-validated comparison: an MCU fv_map carries the tile
# module, so the two must agree.
check_tile_ports() {
	local mcu=$1 tile=$2 a b
	a=$(zcat "$GENUS/$mcu/fv/MCU/fv_map.v.gz" | grep -m1 "^module $tile(" )
	b=$(zcat "$GENUS/$tile/fv/$tile/fv_map.v.gz" | grep -m1 "^module $tile(")
	if [ "$a" = "$b" ]; then
		echo "$tile vs $mcu: ports AGREE"
	else
		echo "$tile vs $mcu: ports DIFFER -- this fv_map is not the tile the chip uses"
		diff <(echo "$a" | tr ',' '\n') <(echo "$b" | tr ',' '\n') | grep '^[<>]' | head -8
		return 1
	fi
}

if [ "${1:-}" = check ]; then
	shift
	blocks=${*:-$ALL}
	rc=0
	for b in $blocks; do check_block "$b" || rc=1; done
	check_tile_ports MCU_PENTA_pt hart_tile_pt || rc=1
	check_tile_ports MCU_PENTA_pt orch_tile || rc=1
	exit $rc
fi

[ "${1:-}" = run ] || { sed -n 2,28p "$0"; exit 2; }
BLOCK=${2:-}
TAG=${3:-$(date +%Y%m%d_%H%M)}
TOP=$(top_of "$BLOCK") || { echo "unknown block '$BLOCK'"; exit 2; }
command -v lec >/dev/null 2>&1 || { echo "UNAVAILABLE: no lec on PATH"; exit 2; }
check_block "$BLOCK" || { echo "preflight failed; regenerate with write_do_lec at the cut of record"; exit 2; }

BLKDIR=$GENUS/$BLOCK
DO=$BLKDIR/fv/$TOP/rtl_to_fv_map.do
PATCHED=$BLKDIR/fv/$TOP/rtl_to_fv_map.$TAG.do
LOG=fv/$TOP/rtl_to_fv_map.$TAG.log
VERDICT=$BLKDIR/fv/$TOP/verdict.$TAG.txt
BBOX=$(bbox_of "$BLOCK")
rm -f "$VERDICT"

python3 - "$DO" "$PATCHED" "$TOP" "$LOG" "$VERDICT" "$BBOX" <<'PY'
import re, sys
src, dst, top, log, verdict, bbox = sys.argv[1:7]
t = open(src).read()
old = "fv/%s/rtl_to_fv_map.log" % top
if old not in t:
    sys.exit("dofile does not name %s" % old)
t = t.replace(old, log)                    # set_log_file AND analyze_results
if bbox:
    t, n = re.subn(r"^(add_notranslate_modules -library -both .*)$",
                   r"\1\nadd_notranslate_modules %s -both" % bbox, t, count=1, flags=re.M)
    if n != 1:
        sys.exit("no add_notranslate line to extend")
epi = """
# ---- verdict, spliced BEFORE vpxmode because the dofile exits straight after it.
set f [open "%s" w]
puts $f "compared [get_compare_points -count]"
puts $f "noneq [get_compare_points -NONequivalent -count]"
puts $f "abort [get_compare_points -abort -count]"
puts $f "unknown [get_compare_points -unknown -count]"
close $f
report_verification
report_unmapped_points -summary
report_black_box
""" % verdict
i = t.rindex("\nvpxmode")
open(dst, "w").write(t[:i] + "\n" + epi + t[i:])
PY
[ $? = 0 ] || exit 2

cd "$BLKDIR" || exit 2
echo "running: lec -nogui -xl -dofile $PATCHED   (cwd $BLKDIR, log $LOG)"
lec -nogui -xl -dofile "$PATCHED"
rc=$?
[ -f "$VERDICT" ] || { echo "NOT PROVEN ($BLOCK): no verdict file, the dofile aborted (rc=$rc). Read $BLKDIR/$LOG"; exit 1; }
cat "$VERDICT"
read -r _ compared < <(grep '^compared' "$VERDICT")
read -r _ noneq    < <(grep '^noneq' "$VERDICT")
read -r _ abort    < <(grep '^abort' "$VERDICT")
read -r _ unknown  < <(grep '^unknown' "$VERDICT")
if [ "$compared" -gt 0 ] && [ "$noneq" = 0 ] && [ "$abort" = 0 ] && [ "$unknown" = 0 ]; then
	echo "LEC VERDICT ($BLOCK): EQUIVALENT over $compared points -- $BLKDIR/$LOG"
	exit 0
fi
echo "LEC VERDICT ($BLOCK): NOT PROVEN -- $BLKDIR/$LOG"
exit 1
