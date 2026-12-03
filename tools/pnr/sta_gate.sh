#!/bin/bash
# sta_gate.sh -- [FP23C 2026-12-03] standalone signoff STA gate (see sta_gate.tcl).  Tracked in the VestaRV repo as
# tools/pnr/sta_gate.sh; the chip_c flow runs a byte copy as gen/sta_gate.sh (md5-gated by gen/check_flow_mirrors.sh).
#   sta_gate.sh <final .innovus.dat> <work dir> <design> <qrc layer map> [timeout min, default 90]
# Copies the database into <work dir>/db.dat (the flow's DB is never opened for write), runs Innovus in batch in
# <work dir>/run under `timeout` and a 20-min log-stall watchdog, then reads <work dir>/out/<tag>.sta_gate.txt.
# Exit: 0 = PASS (no violating setup or hold endpoint in any view), 1 = FAIL, 2 = the measurement did not complete.
# The copy is deleted after a PASS (it is ~120 MB); kept after FAIL/ERROR for the follow-up.
set -u
DB=${1:?final .innovus.dat} ; W=${2:?work dir} ; DES=${3:?design} ; QMAP=${4:?qrc layer map} ; TMO=${5:-90}
[ -d "$DB" ] || { echo "STA GATE ERROR: no database $DB"; exit 2; }
[ -e "$W" ] && { echo "STA GATE ERROR: work dir $W exists (refusing to reuse a measurement)"; exit 2; }
QMAP=$(readlink -f "$QMAP") ; HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$W/run" "$W/out" || exit 2
W=$(cd "$W" && pwd) ; DB=$(cd "$DB" && pwd)     # absolute: the run below cds into $W/run
cp -a "$DB" "$W/db.dat" || { echo "STA GATE ERROR: copy failed"; exit 2; }
TAG=$(basename "$DB" .innovus.dat)
cd "$W/run" || exit 2
export STA_GATE_DB="$W/db.dat" STA_GATE_OUT="$W/out" STA_GATE_QMAP="$QMAP" STA_GATE_DESIGN="$DES" STA_GATE_TAG="$TAG"
LOG="$W/run/sta_gate"
timeout ${TMO}m innovus -no_gui -batch -overwrite -files "$HERE/sta_gate.tcl" -log "$LOG" < /dev/null > "$W/run/sta_gate.out" 2>&1 &
P=$! ; last=-1 ; still=0
while kill -0 $P 2>/dev/null; do
    sleep 30
    sz=$(stat -c %s "$LOG.log" 2>/dev/null || echo 0)
    if [ "$sz" = "$last" ]; then still=$((still+1)); else still=0; last=$sz; fi
    if [ $still -ge 40 ]; then echo "STA GATE: log stalled 20 min, killing $P"; kill $P; sleep 20; kill -9 $P 2>/dev/null; fi
done
wait $P ; rc=$?
RES="$W/out/$TAG.sta_gate.txt"
[ -s "$RES" ] || { echo "STA GATE ERROR: no result file (innovus rc $rc, log $LOG.log)"; exit 2; }
cat "$RES"
case "$(tail -1 "$RES")" in
    "VERDICT PASS") rm -rf "$W/db.dat"; exit 0 ;;
    "VERDICT FAIL") exit 1 ;;
    *) exit 2 ;;
esac
