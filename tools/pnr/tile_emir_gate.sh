#!/bin/bash
# tile_emir_gate.sh -- [TILEPG 2026-12-04] static power-grid gate of the hardened CPU tile (see tile_emir_gate.tcl).
# Tracked in the VestaRV repo as tools/pnr/tile_emir_gate.sh; the flow runs a byte copy (gen/tile_emir_gate.sh in the
# chip_c block, md5-gated by gen/check_flow_mirrors.sh).  The tile signoff runs it (PHASE=emir) after LVS; staging
# copies <work dir>/out/<tag>.tile_emir.txt to $TILE_OUT/hart_tile_pt.tile_emir.txt, where the chip EMIR gate reads it.
#   tile_emir_gate.sh <final .innovus.dat> <work dir> <design> <shared dir> <qrc tech file> <tile LEF>
#                     <tile post-route report_power> [timeout min, 90]
# Copies the database into <work dir>/db.dat (the tile's DB is never opened), runs Innovus in batch under `timeout`
# and a 20-min log-stall watchdog, then reads <work dir>/out/<tag>.tile_emir.txt.
# Exit: 0 = PASS, 1 = FAIL (EM DC violation at Tj, a header above Idsat, or a tile path drop over budget),
#       2 = the measurement did not complete.  The DB copy is deleted after a PASS; kept otherwise.
# Optional env passes through: TEMIR_TJ TEMIR_TJ_EXTRA TEMIR_RON TEMIR_IDSAT TEMIR_HDR_ACT TEMIR_CASES TEMIR_CORNERS
# TEMIR_NEG_RSCALE TEMIR_NEG_ISCALE (negative controls).  Rail analysis checks out one Voltus_Power_Integrity_XL seat.
# [GLSACT 2026-12-05] vector activity: TEMIR_ACTIVITY_FILE (SAIF/TCF/VCD of one tile instance from a gate-level sim)
# TEMIR_ACTIVITY_SCOPE (that instance's path in the file) TEMIR_ACTIVITY_SCALE (-scale_duration) TEMIR_ACTIVITY_MIN_COV:
# adds case VEC and DC EM then gates on VEC (see tile_emir_gate.tcl).  A relative file path is taken from the caller's cwd.
set -u
DB=${1:?final .innovus.dat} ; W=${2:?work dir} ; DES=${3:?design} ; SH=${4:?shared dir} ; QT=${5:?qrc tech file}
LEF=${6:?tile LEF} ; TR=${7:?tile report_power} ; TMO=${8:-90}
[ -d "$DB" ] || { echo "TILE EMIR ERROR: no database $DB"; exit 2; }
[ -e "$W" ] && { echo "TILE EMIR ERROR: work dir $W exists (refusing to reuse a measurement)"; exit 2; }
for f in "$SH/constants.tcl" "$SH/era_lib.tcl" "$QT" "$LEF" "$TR"; do [ -r "$f" ] || { echo "TILE EMIR ERROR: $f not readable"; exit 2; }; done
HERE=$(cd "$(dirname "$0")" && pwd)
if [ -n "${TEMIR_ACTIVITY_FILE:-}" ]; then
    [ -r "$TEMIR_ACTIVITY_FILE" ] || { echo "TILE EMIR ERROR: activity file $TEMIR_ACTIVITY_FILE not readable"; exit 2; }
    export TEMIR_ACTIVITY_FILE=$(readlink -f "$TEMIR_ACTIVITY_FILE")
fi
mkdir -p "$W/run" "$W/out" || exit 2
W=$(cd "$W" && pwd) ; DB=$(cd "$DB" && pwd) ; SH=$(cd "$SH" && pwd) ; QT=$(readlink -f "$QT") ; LEF=$(readlink -f "$LEF") ; TR=$(readlink -f "$TR")
cp -a "$DB" "$W/db.dat" || { echo "TILE EMIR ERROR: copy failed"; exit 2; }
TAG=$(basename "$DB" .innovus.dat)
cd "$W/run" || exit 2
export TEMIR_DB="$W/db.dat" TEMIR_OUT="$W/out" TEMIR_DESIGN="$DES" TEMIR_TAG="$TAG" TEMIR_SHARED="$SH" \
       TEMIR_QRCTECH="$QT" TEMIR_LEF="$LEF" TEMIR_PWR_RPT="$TR"
timeout ${TMO}m innovus -no_gui -batch -overwrite -files "$HERE/tile_emir_gate.tcl" -log "$W/run/tile_emir" < /dev/null > "$W/run/tile_emir.out" 2>&1 &
P=$! ; last=-1 ; still=0
while kill -0 $P 2>/dev/null; do
    sleep 30
    sz=$(stat -c %s "$W/run/tile_emir.out" 2>/dev/null || echo 0)
    if [ "$sz" = "$last" ]; then still=$((still+1)); else still=0; last=$sz; fi
    if [ $still -ge 40 ]; then echo "TILE EMIR: log stalled 20 min, killing $P"; kill $P; sleep 20; kill -9 $P 2>/dev/null; fi
done
wait $P ; rc=$?
RES="$W/out/$TAG.tile_emir.txt"
[ -s "$RES" ] || { echo "TILE EMIR ERROR: no result file (innovus rc $rc, log $W/run/tile_emir.out)"; grep -A3 "FATAL ###" "$W/run/tile_emir.out" | head -12; exit 2; }
cat "$RES"
case "$(tail -1 "$RES")" in
    "VERDICT PASS") rm -rf "$W/db.dat"; exit 0 ;;
    "VERDICT FAIL") exit 1 ;;
    *) exit 2 ;;
esac
