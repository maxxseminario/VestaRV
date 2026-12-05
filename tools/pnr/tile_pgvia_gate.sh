#!/bin/bash
# tile_pgvia_gate.sh -- [VIA2FIX 2026-12-05] tile signoff gate: no single-cut PG4 strap->grid link (see tile_pgvia_gate.tcl).
# Tracked in the VestaRV repo as tools/pnr/tile_pgvia_gate.sh; the flow runs a byte copy (gen/tile_pgvia_gate.sh in the
# chip_c block, md5-gated by gen/check_flow_mirrors.sh).  launch_cut.sh stage E runs it (TILE_PGVIA, default 1) after LVS.
#   tile_pgvia_gate.sh <final .innovus.dat> <work dir> <design> [timeout min, 30]
# Copies the database into <work dir>/db.dat (the tile's DB is never opened), runs Innovus in batch under `timeout`,
# then reads <work dir>/out/<tag>.pgvia.txt.
# Exit: 0 = PASS, 1 = FAIL (a single-cut link), 2 = the measurement did not complete.  The DB copy is deleted after
# the run (it is only ever read).  Optional env passes through: PGVIA_NETS PGVIA_LIST.
set -u
DB=${1:?final .innovus.dat} ; W=${2:?work dir} ; DES=${3:?design} ; TMO=${4:-30}
[ -d "$DB" ] || { echo "TILE PGVIA ERROR: no database $DB"; exit 2; }
[ -e "$W" ] && { echo "TILE PGVIA ERROR: work dir $W exists (refusing to reuse a measurement)"; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd)
[ -r "$HERE/pg4via_lib.tcl" ] || { echo "TILE PGVIA ERROR: $HERE/pg4via_lib.tcl missing"; exit 2; }
mkdir -p "$W/run" "$W/out" || exit 2
W=$(cd "$W" && pwd) ; DB=$(cd "$DB" && pwd)
cp -a "$DB" "$W/db.dat" || { echo "TILE PGVIA ERROR: copy failed"; exit 2; }
TAG=$(basename "$DB" .innovus.dat)
cd "$W/run" || exit 2
export PGVIA_DB="$W/db.dat" PGVIA_OUT="$W/out" PGVIA_DESIGN="$DES" PGVIA_TAG="$TAG"
timeout "${TMO}m" innovus -no_gui -batch -overwrite -files "$HERE/tile_pgvia_gate.tcl" -log "$W/run/tile_pgvia" < /dev/null > "$W/run/tile_pgvia.out" 2>&1
rc=$?
rm -rf "$W/db.dat"
RES="$W/out/$TAG.pgvia.txt"
[ -s "$RES" ] || { echo "TILE PGVIA ERROR: no result file (innovus rc $rc, log $W/run/tile_pgvia.out)"; exit 2; }
cat "$RES"
case "$(tail -1 "$RES")" in
    "VERDICT PASS") exit 0 ;;
    "VERDICT FAIL") exit 1 ;;
    *) exit 2 ;;
esac
