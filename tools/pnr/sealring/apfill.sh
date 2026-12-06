#!/bin/bash
# apfill.sh -- [A-PRIME DRC-0 2026-11-07] the dummy-fill step this flow never had (07_signoff.md finding 1:
# "BLOCKER: no dummy fill (metal, OD, PO) has ever been inserted or checked").  It is Myshkin's own tapeout
# recipe (~/chips/myshkin/ic/calibre/dummyfill, read-only decks dm.rul + dodpo.rul, whose post-fill
# ASIC_fill chip DRC dropped to DRM.R.1 only), run on a probe library and MERGED into one GDS:
#
#   apfill.sh <workdir> <lib> <cell> <base.gds> <out.gds>
#
#   1. strmout <lib>/<cell> (the probe's ingested chip, std cells and macros flattened from the ref libs);
#   2. Calibre dm.rul    -> dm.gds    (top <cell>_DM, dummy metal on the dummy datatypes);
#   3. Calibre dodpo.rul -> dodpo.gds (top <cell>_DODPO, dummy OD/PO);
#   4. KLayout: <out.gds> = <base.gds> (the cut's own Innovus GDS, the one the probe ingests) with the fill
#      merged as two renamed, self-contained trees (DMF_*, DPF_*) placed once under <cell>.  The fill is
#      COMPUTED on the strmout'd (fully flattened) chip but MERGED into the Innovus GDS, because a re-ingest of
#      the flattened chip trips strmin_gds.sh's A10TH gate on macro-internal cells (DelayCell0P5MA10TH).
# Run it from a probe workspace (its own cds.lib).  The decks are read, never written.
set -u
W=$1; LIB=$2; CELL=$3; BASE=$4; OUT=$5
DECKS=/home/mseminario2/chips/myshkin/ic/calibre
mkdir -p "$W"
strmout -library "$LIB" -topCell "$CELL" -view layout -strmFile "$W/layout.gds" -techlib tsmcN65 \
        -layerMap /opt/design_kits/TSMC65-PDK/tsmcN65/tsmcN65.layermap -logFile "$W/strmout.log" > /dev/null
grep -q "Translation completed. '0' error" "$W/strmout.log" || { echo "apfill: strmout reported errors"; grep -i error "$W/strmout.log" | head; exit 1; }
for d in dm dodpo; do
    cat > "$W/calibre.$d.runset" <<EOF
*drcRulesFile: $DECKS/$d.rul
*drcRunDir: $W
*drcLayoutPaths: layout.gds
*drcLayoutPrimary: $CELL
*drcResultsFormat: GDSII
*drcResultsFile: $d.gds
*drcDRCMaxResultsAll: 1
*cmnNumTurbo: 8
*cmnRunMT: 1
EOF
    ( cd "$W" && calibre -gui -drc -runset "$W/calibre.$d.runset" -batch > "$W/$d.log" 2>&1 )
    rc=$?
    [ $rc -eq 0 ] && [ -s "$W/$d.gds" ] || { echo "apfill: Calibre $d rc=$rc (no $d.gds)"; tail -20 "$W/$d.log"; exit 1; }
    echo "apfill: $d done ($(stat -c %s "$W/$d.gds") bytes)"
done
klayout -b ${APFILL_MAX_METAL:+-rd maxmetal=$APFILL_MAX_METAL} -rd chip="$BASE" -rd dm="$W/dm.gds" -rd dodpo="$W/dodpo.gds" -rd cell="$CELL" -rd out="$OUT" -rd work="$W" -r /home/mseminario2/vestarv/signoff_mp/apfill_merge.py 2>&1 | grep -v Qt
[ -s "$OUT" ] || { echo "apfill: merge produced no $OUT"; exit 1; }
echo "apfill: $OUT ($(stat -c %s "$OUT") bytes)"
