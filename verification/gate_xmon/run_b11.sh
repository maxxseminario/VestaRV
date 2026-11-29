#!/bin/bash
# =============================================================================
# run_b11.sh -- B11 (2026-11-28): one SDF view of the fp22b chip gate regression.
#   ./run_b11.sh setup [MAX_PARALLEL] [ROWS] [RCFDIR]     ss 0.9 V 125 C, MAXIMUM
#   ./run_b11.sh hold  [MAX_PARALLEL] [ROWS] [RCFDIR]     ff 1.1 V -40 C, MINIMUM
# Copies the per-view sdfcmd to the fixed name the runner reads, PROVES the copy
# names this cut and this view (Y36 trap 5), then runs the local run_gate_suite.sh
# (B23 monitor bound, wall cap, XCOLLAPSE grading) under its own RUN_KEY.
# =============================================================================
set -o pipefail
cd "$(dirname "$0")"
VIEW=${1:?setup|hold}; MP=${2:-4}; ROWS=${3:-rows_b11.txt}; RCF=${4:-../kfq}
case "$VIEW" in setup) MTM=MAXIMUM ;; hold) MTM=MINIMUM ;; *) echo "view must be setup|hold"; exit 1 ;; esac
SRC=MCU_PENTA.sym_top_fp22b.${VIEW}_analysis_view.sdfcmd
[ -f "$SRC" ] || { echo "FATAL: $SRC missing (gen_gate_sdfcmd_chip.sh)"; exit 1; }
cp "$SRC" MCU_PENTA.sdfcmd
grep -q "sym_top_fp22b.${VIEW}_analysis_view.mcu0.sdf" MCU_PENTA.sdfcmd || { echo "FATAL: sdfcmd does not name sym_top_fp22b/$VIEW"; exit 1; }
grep -q "out.fp20_ref/hart_tile_pt.${VIEW}_analysis_view.sdf" MCU_PENTA.sdfcmd || { echo "FATAL: sdfcmd tile is not out.fp20_ref/$VIEW"; exit 1; }
[ "$(sed -n 's/.*MTM_CONTROL *= *"\([A-Z]*\)".*/\1/p' MCU_PENTA.sdfcmd | sort -u | tr -d '\n')" = "$MTM" ] || { echo "FATAL: MTM != $MTM"; exit 1; }
KEY=${RUN_KEY:-fp22b_${VIEW}}
echo "B11 view=$VIEW MTM=$MTM RUN_KEY=$KEY MAX_PARALLEL=$MP ROWS=$ROWS RCFDIR=$RCF  $(date)"
RCFDIR="$RCF" GATE_SDF=1 RUN_KEY="$KEY" MAX_PARALLEL="$MP" ROWS="$ROWS" ./run_gate_suite.sh 2>&1 | tee "log/suite_${KEY}.log"
echo "B11 done view=$VIEW rc=$? $(date)"
