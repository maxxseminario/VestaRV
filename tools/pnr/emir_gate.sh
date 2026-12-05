#!/bin/bash
# emir_gate.sh -- [FP23D 2026-12-03] static EMIR gate (see emir_gate.tcl).  Tracked in the VestaRV repo as
# tools/pnr/emir_gate.sh; the chip_c flow runs a byte copy as gen/emir_gate.sh (md5-gated by gen/check_flow_mirrors.sh).
#   emir_gate.sh <final .innovus.dat> <work dir> <design> <shared dir> <qrc tech file> <tile report_power> <tile master>
#                [timeout min, default 60]
# Copies the database into <work dir>/db.dat (the flow's DB is never opened), runs Innovus in batch in <work dir>/run
# under `timeout` and a 20-min log-stall watchdog, then reads <work dir>/out/<tag>.emir_gate.txt.
# Exit: 0 = PASS (no DC EM violation, worst static drop within budget, on VDD and VSS), 1 = FAIL, 2 = the measurement
# did not complete (an unmeasured cut must never read as clean).  The copy is deleted after a PASS; kept otherwise.
# rail analysis checks out one Voltus_Power_Integrity_XL seat.
set -u
DB=${1:?final .innovus.dat} ; W=${2:?work dir} ; DES=${3:?design} ; SH=${4:?shared dir} ; QT=${5:?qrc tech file}
TR=${6:?tile report_power} ; TC=${7:?tile master} ; TMO=${8:-60}
[ -d "$DB" ] || { echo "EMIR GATE ERROR: no database $DB"; exit 2; }
[ -e "$W" ] && { echo "EMIR GATE ERROR: work dir $W exists (refusing to reuse a measurement)"; exit 2; }
for f in "$SH/constants.tcl" "$SH/era_lib.tcl" "$QT" "$TR"; do [ -r "$f" ] || { echo "EMIR GATE ERROR: $f not readable"; exit 2; }; done
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$W/run" "$W/out" || exit 2
W=$(cd "$W" && pwd) ; DB=$(cd "$DB" && pwd) ; SH=$(cd "$SH" && pwd) ; QT=$(readlink -f "$QT") ; TR=$(readlink -f "$TR")
# [TILEPG 2026-12-04] optional env: EMIR_GATE_TILE_RESULT (the tile gate's result: composed with this chip's drop),
# EMIR_GATE_CORNERS ("nominal rcworst"), EMIR_GATE_NEG_RSCALE / EMIR_GATE_NEG_ISCALE (negative controls only).
if [ -n "${EMIR_GATE_TILE_RESULT:-}" ]; then
    [ -r "$EMIR_GATE_TILE_RESULT" ] || { echo "EMIR GATE ERROR: tile EMIR result $EMIR_GATE_TILE_RESULT not readable (run the tile gate and stage its result)"; exit 2; }
    export EMIR_GATE_TILE_RESULT=$(readlink -f "$EMIR_GATE_TILE_RESULT")
fi
cp -a "$DB" "$W/db.dat" || { echo "EMIR GATE ERROR: copy failed"; exit 2; }
TAG=$(basename "$DB" .innovus.dat)
cd "$W/run" || exit 2
export EMIR_GATE_DB="$W/db.dat" EMIR_GATE_OUT="$W/out" EMIR_GATE_DESIGN="$DES" EMIR_GATE_TAG="$TAG" EMIR_GATE_SHARED="$SH" \
       EMIR_GATE_QRCTECH="$QT" EMIR_GATE_TILE_RPT="$TR" EMIR_GATE_ETM_CELL="$TC"
LOG="$W/run/emir_gate"
timeout ${TMO}m innovus -no_gui -batch -overwrite -files "$HERE/emir_gate.tcl" -log "$LOG" < /dev/null > "$W/run/emir_gate.out" 2>&1 &
P=$! ; last=-1 ; still=0
while kill -0 $P 2>/dev/null; do
    sleep 30
    sz=$(stat -c %s "$W/run/emir_gate.out" 2>/dev/null || echo 0)
    if [ "$sz" = "$last" ]; then still=$((still+1)); else still=0; last=$sz; fi
    if [ $still -ge 40 ]; then echo "EMIR GATE: log stalled 20 min, killing $P"; kill $P; sleep 20; kill -9 $P 2>/dev/null; fi
done
wait $P ; rc=$?
RES="$W/out/$TAG.emir_gate.txt"
[ -s "$RES" ] || { echo "EMIR GATE ERROR: no result file (innovus rc $rc, log $W/run/emir_gate.out)"; grep -A3 "FATAL ###" "$W/run/emir_gate.out" | head -12; exit 2; }
cat "$RES"
case "$(tail -1 "$RES")" in
    "VERDICT PASS") rm -rf "$W/db.dat"; exit 0 ;;
    "VERDICT FAIL") exit 1 ;;
    *) exit 2 ;;
esac
