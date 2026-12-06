#!/bin/bash
# =====================================================================================================================
# launch_cut.sh -- one Castalia chip cut, RTL -> signed-off GDS, from a checked-in per-cut config (tools/pnr/cuts/).
#
#   tools/pnr/launch_cut.sh <tag>                     full chain R..J for cuts/<tag>.conf
#   tools/pnr/launch_cut.sh --dry-run <tag>           print every resolved command, diff against cuts/<tag>.ref.tsv
#   tools/pnr/launch_cut.sh --resume <tag>            continue at the first stage without an OK status
#   tools/pnr/launch_cut.sh --skip-to F --stop-after F <tag>     one stage (or --only F,G)
#   tools/pnr/launch_cut.sh --only F,G --fplan <tag>  staging + an FPLAN=1 floorplan probe ($CUT_NAME_fplanprobe)
#   tools/pnr/launch_cut.sh --list                    the stage table
#   options: --conf FILE (default cuts/<tag>.conf), --run-dir DIR (default $FLOW/innovus/common/cuts/<tag>),
#            --diff-ref FILE, --no-diff.  SKIP_TO / STOP_AFTER / ONLY may also come from the environment.
#
# STAGES (order; B+D and C+E run concurrently after A):
#   R  RTL freeze        genus/common/in/$FROZEN: verified against `hdl/` at RTL_COMMIT, or built from it
#   A  tile Genus        genus/hart_tile_pt  out.$GENUS_TAG
#   B  orch Genus        genus/orch_tile     out.$GENUS_TAG + rename_orch_modules.sh
#   D  hier Genus        genus/MCU_PENTA_pt  out.$GENUS_TAG (needs A + B)
#   C  tile P&R          innovus/common/hart_tile_pt_$TAG (workspace set up from the live tile block)
#   E  tile signoff      .../signoff (workspace set up from TILE_SIGNOFF_TEMPLATE, every helper incl. ingest_layout.sh)
#                        + the tile EMIR gate (TILE_EMIR=1 in the cut config, gen/tile_emir_gate.sh)
#                        + the PG4 strap-link via gate (TILE_PGVIA, default 1, gen/tile_pgvia_gate.sh):
#                        ingest + blockdrc + ant25, LVS netlist, LVS MATCH + negative control MISMATCH, STA measure
#   F  staging           tile products + post-route power report (EMIR gate input) + LVS sidecars, tileobs/halo LEF,
#                        ring knobs/padlists/wrappers, pnr netlist (prep checks A1-A10/I1-I4/P0-P4), chip SDC + bgreal
#                        SDC + static SDC resolver, the netlist tag row in tools/pnr/castalia_netlist_tags.tsv
#   G  chip cut          run_chip_c.sh $CUT_NAME (flow, then its STA gate and EMIR gate; every '=== X GATE' recorded)
#   H  chip signoff      collateral, ingest, chipdrc + ant25, LVS + negctrl, ant25 baseline gate, chipdrc classes
#                        [CHIP_LOGO=1: the die logo (tools/pnr/die_logo/logo_merge.py) is merged into the G GDS first;
#                         CHIP_FILL=1: then signoff_mp/apfill.sh dummy fill; every H check runs on the result]
#   I  STA harness       standalone signoff STA on a copy of the final DB + tile-boundary follow-up
#   J  SDF gate regr.    harness chip_$TAG cloned from chip_$HARNESS_FROM, setup then hold SDF, $J_WORKERS workers
#
# EXIT: 0 done | 2 usage/config | 3 refused (protected cut, exported knobs, disk, innovus busy) |
#       10 R 11 A 12 B 13 D 14 C 15 E 16 F 17 G 18 H 19 I 20 J (stage failed; RUN_DIR/stage_<X>.out has the detail)
#       --dry-run: 0 when the path-insensitive diff against the reference is empty, 1 otherwise.
# RECORDS (RUN_DIR): STAGES.txt (one line per event), status.tsv (stage -> OK/FAIL, drives --resume),
#       ledger.tsv (stage, product, md5, bytes, mtime of every product), stage_<X>.out (all tool output of the stage).
#
# ADDING A STAGE / GATE: write stage_<X>() (use lc_run for every command that changes anything so --dry-run shows
#   it, chk/die for verdicts, lc_ledger for products), then add X to LC_ORDER and LC_DESC/LC_EXIT below.  A new gate
#   INSIDE run_chip_c.sh needs no launcher edit: G records every '=== <NAME> GATE [(part)] <VERDICT>' line and
#   requires '=== <NAME> GATE PASS' for each name in the config's CHIP_GATES_REQUIRED (e.g. STA EMIR SIGEM).
#
# The flow tree (genus/, innovus/, signoff_mp/, xcelium/ -- gitignored) is $FLOW_ROOT or $HOME/vestarv.  The repo that
# holds this script is FLOW_MIRROR_REPO for the chip cut (mirror gate + netlist tag table) and receives the tag row.
# Never point a real run at a cut of record: configs of record set CUT_PROTECTED=1.
# =====================================================================================================================
set -u
LC_SELF=$(readlink -f "$0")
LC_HERE=$(dirname "$LC_SELF")
REPO=$(cd "$LC_HERE/../.." && pwd)
FLOW=${FLOW_ROOT:-$HOME/vestarv}
LC_KNOB_RE='^(PENTA_|PT_C_|TILE_PT_|GENUS_|MCU_PENTA_|FLOW_MIRROR_REPO$|FPLAN$|EMIR_GATE_)'

LC_ORDER=(R A B D C E F G H I J)
declare -A LC_DESC=(
    [R]="RTL freeze"            [A]="tile Genus"         [B]="orch Genus + rename"   [D]="hier Genus"
    [C]="tile P&R"              [E]="tile signoff"       [F]="staging"               [G]="chip cut (run_chip_c.sh + in-flow gates)"
    [H]="chip signoff"          [I]="standalone STA harness"                         [J]="SDF gate regression ss + ff"
)
declare -A LC_EXIT=([R]=10 [A]=11 [B]=12 [D]=13 [C]=14 [E]=15 [F]=16 [G]=17 [H]=18 [I]=19 [J]=20)
LC_PAR_LEFT="B D"       # after A, these two chains run concurrently (each in order)
LC_PAR_RIGHT="C E"

usage() { sed -n '3,14p' "$LC_SELF" | sed 's/^# \{0,1\}//'; exit 2; }

# ------------------------------------------------------------------------------------------------------ arguments
DRY=0 CONF="" TAG="" RESUME=0 FPLAN_PROBE=0 DIFFREF="" NODIFF=0 RUN_DIR=""
SKIP_TO=${SKIP_TO:-} STOP_AFTER=${STOP_AFTER:-} ONLY=${ONLY:-}
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY=1 ;;
        --conf) CONF=$2; shift ;;
        --run-dir) RUN_DIR=$2; shift ;;
        --skip-to) SKIP_TO=$2; shift ;;
        --stop-after) STOP_AFTER=$2; shift ;;
        --only) ONLY=$2; shift ;;
        --resume) RESUME=1 ;;
        --fplan) FPLAN_PROBE=1 ;;
        --diff-ref) DIFFREF=$2; shift ;;
        --no-diff) NODIFF=1 ;;
        --list) for s in "${LC_ORDER[@]}"; do printf '  %s  exit %s  %s\n' "$s" "${LC_EXIT[$s]}" "${LC_DESC[$s]}"; done; exit 0 ;;
        -h|--help) usage ;;
        -*) echo "launch_cut.sh: unknown option $1"; usage ;;
        *) [ -z "$TAG" ] || usage; TAG=$1 ;;
    esac
    shift
done
[ -n "$TAG" ] || usage
[ -n "$CONF" ] || CONF=$LC_HERE/cuts/$TAG.conf
[ -s "$CONF" ] || { echo "launch_cut.sh: no config $CONF"; exit 2; }
for s in $SKIP_TO $STOP_AFTER ${ONLY//,/ }; do
    [ -n "${LC_EXIT[$s]:-}" ] || { echo "launch_cut.sh: unknown stage '$s' (stages: ${LC_ORDER[*]})"; exit 2; }
done

# ------------------------------------------------------------------------------------------------------ config
GENUS_HIER_KNOBS=() GENUS_TILE_KNOBS=() TILE_LVS_INCLUDE_EXTRA=() TILE_ANT25_WAIVE_RULES=() TILE_KNOBS=() RING_KNOBS=() RING_APRIME_KNOBS=() CHIP_KNOBS=() CHIP_PINNED_DEFAULTS=()
CHIP_GATES_REQUIRED=() FPLAN_GATES_REQUIRED=() SIGNOFF_COLLATERAL_KNOBS=() CHIPDRC_BASELINES=()
CUT_PROTECTED=0 DISK_MIN_GB=25 GENUS_TIMEOUT=3h TILE_ANT25_MAX=0 RING_EXPECT_SAME=1 STA_TIMEOUT_MIN=90 TILE_EMIR=0 TILE_PGVIA=1 SDC_RING_TAGGED=0
TILE_EMIR_ACTIVITY="" TILE_EMIR_ACTIVITY_SCOPE=hart1 TILE_EMIR_ACTIVITY_SCALE=0.96 TILE_EMIR_ACTIVITY_MIN_COV=""
TILE_FLOW_FROM=hart_tile_pt J_WORKERS=3 J_IMAGES=../kfm
# [LOGO 2026-12-05] die logo on the top aluminium layer, merged into the chip GDS before (fill and) stage H signoff.
#   CHIP_LOGO=1 + CHIP_LOGO_GDS (repo-relative, e.g. tools/pnr/die_logo/castalia_planet_D1_2000x2000.gds) -> stage H writes
#   out/MCU_castalia_penta_pt_c.<cut>.logo.gds2 (logo_merge.py: empty-AP/RV/CB gate, single-layer gate, pad-ring keep-in
#   gate) and signs THAT off.  CHIP_FILL=1 additionally runs signoff_mp/apfill.sh (dummy metal + OD/PO fill decks) on
#   it -> out/MCU_castalia_penta_pt_c.<cut>.filled.gds2.  Both default 0: the H commands are then unchanged.
CHIP_LOGO=0 CHIP_LOGO_GDS="" CHIP_LOGO_ARGS="--center" CHIP_FILL=0
# [FP23F 2026-12-05] the die SEAL RING, generated (tools/pnr/sealring/sealring_build.py, KLayout) from the TSMC sample
#   CHIP_SEALRING_SAMPLE (a KIT path: foundry GDS never enters the repo) by stretching it to CHIP_SEALRING_SIZE um and
#   merged into the stage-H GDS after the logo and before the fill (CHIP_SEALRING=1).  The ring's outer edge is the die
#   edge: the chip GDS bbox (the pad ring's outer edges) plus CHIP_SEALRING_BAND (seal ring 10 + assembly isolation 10)
#   per side.  chipdrc_classes.py then classes results wholly inside the ring band / CSR corner triangles as W-SR, and
#   gds_layer_gate.py checks the final GDS: SEALRING 162/0 present and nothing above the die's top metal
#   (CHIP_MAX_METAL, 8: no M9 39/*, no VIA8 58/*; apfill.sh drops its M9 fill with APFILL_MAX_METAL).  Default 0.
CHIP_SEALRING=0 CHIP_SEALRING_SAMPLE="" CHIP_SEALRING_SIZE=2000 CHIP_SEALRING_BAND=20 CHIP_MAX_METAL=0
FREEZE_PRIVATE=""   # [SARDCO 2026-12-05] when set: private_common/ of a NEW freeze comes from this dir, not FREEZE_FROM's
# shellcheck disable=SC1090
source "$CONF" || { echo "launch_cut.sh: $CONF did not source"; exit 2; }
[ "$CUT_TAG" = "$TAG" ] || { echo "launch_cut.sh: $CONF has CUT_TAG=$CUT_TAG, launched as $TAG"; exit 2; }
for v in CUT_NAME FROZEN RTL_COMMIT GENUS_TAG GENUS_TILE_TCL GENUS_ORCH_TCL GENUS_HIER_TCL TILE_SIGNOFF_TEMPLATE \
         RING_REF_TAG TAG_ROW_NOTE SIGNOFF_WS SIGNOFF_LVS_INCLUDE SIGNOFF_LVS_CTL SIGNOFF_BIASG_LEF ANT25_BASELINE \
         STA_HARNESS HARNESS_FROM HARNESS_FROM_TILE HARNESS_FROM_FROZEN; do
    [ -n "${!v:-}" ] || { echo "launch_cut.sh: $CONF does not set $v"; exit 2; }
done
TILE_TAG=${TILE_TAG:-$TAG}              # staged tile name (PENTA_C_TILE_CUT), out.<TILE_TAG>_ref
TILE_SRC_TAG=${TILE_SRC_TAG:-$TAG}      # tile P&R/signoff workspace whose products are staged
NETLIST_TAG=${NETLIST_TAG:-$TAG}        # PENTA_C_NETLIST_TAG (tag row, pnr netlist, SDC)
[ -n "$RUN_DIR" ] || RUN_DIR=${CUT_RUN_DIR:-$FLOW/innovus/common/cuts/$TAG}
CUT=$CUT_NAME
[ $FPLAN_PROBE = 1 ] && CUT=${FPLAN_CUT_NAME:-${CUT_NAME}_fplanprobe}
abspath() { case "$1" in /*) echo "$1" ;; *) echo "$FLOW/$1" ;; esac; }

IC=$FLOW/innovus/common
BLK=$IC/MCU_castalia_penta_pt_c
GEN=$FLOW/genus
FZ=$GEN/common/in/$FROZEN
TW=$IC/hart_tile_pt_$TILE_SRC_TAG
SO=$TW/signoff
TILE_LIB=hart_tile_pt_$TILE_SRC_TAG
SM=$FLOW/signoff_mp
TSV=$REPO/tools/pnr/castalia_netlist_tags.tsv
GENUS_ENV=(GENUS_HDL_DIR=$FZ/hdl GENUS_PRIV_DIR=$FZ/private_common GENUS_OUT_DIR=out.$GENUS_TAG GENUS_RPT_DIR=rpt.$GENUS_TAG)

# ------------------------------------------------------------------------------------------------------ helpers
LC_CUR=-
LC_RAW=""
exec 3>&1                                   # the terminal, while stage output goes to stage_<X>.out
note() {
    local l
    l="$(date '+%F %T') $*"
    if [ $DRY = 1 ]; then echo "  (dry-run note, from the CURRENT disk state: $*)" >&2; return 0; fi
    echo "$l" >&3
    echo "$l" >> "$RUN_DIR/STAGES.txt"
}
lc_status() { [ $DRY = 1 ] || printf '%s\t%s\t%s\n' "$1" "$2" "$(date '+%F %T')" >> "$RUN_DIR/status.tsv"; }
die() {                                     # stage verdict FAIL: record and exit with the stage's code
    note "STOP $LC_CUR: $*"
    lc_status "$LC_CUR" FAIL
    exit "${LC_EXIT[$LC_CUR]:-2}"
}
chk() {                                     # chk <condition-command...> -- <message>: real run dies, dry-run reports
    local msg=() c=()
    while [ $# -gt 0 ] && [ "$1" != "--" ]; do c+=("$1"); shift; done
    shift; msg=("$@")
    "${c[@]}" && return 0
    if [ $DRY = 1 ]; then echo "  (dry-run: would STOP $LC_CUR: ${msg[*]})" >&2; return 0; fi
    die "${msg[*]}"
}
lc_rec() {                                  # A record for cut_trace.py
    local cwd=$1 out=$2 app=$3 in=$4; shift 4
    local US=$'\x1f' e n md=""
    local -a ex
    mapfile -t ex < <(compgen -e)
    [ -n "$in" ] && md=$(printf '%s\n' "$in" | md5sum | cut -c1-12)
    {
        printf '%s%s' A "$US" "${LC_REC_STAGE:-$LC_CUR}" "$US" "$cwd" "$US" "${#ex[@]}" "$US"
        for n in "${ex[@]}"; do printf '%s=%s%s' "$n" "${!n}" "$US"; done
        printf '%s%s%s%s' "$md" "$US" "$#" "$US"
        for e in "$@"; do printf '%s%s' "$e" "$US"; done
        if [ -n "$out" ] && [ "$out" != /dev/null ]; then
            if [ "$app" = 1 ]; then printf '>> %s%s' "$out" "$US"; else printf '> %s%s' "$out" "$US"; fi
        else printf '%s' "$US"; fi
        printf '\x1e'
    } >> "$LC_RAW"
}
# lc_run [-C dir] [-o file | -a file] [-i stdin-text] [-b] [--] [NAME=VALUE...] command args...
#   every command that changes anything goes through here: dry-run records it, a real run executes it
#   (leading NAME=VALUE go to that command's environment only).  -b: background, PID in LC_BGPID.
lc_run() {
    local cwd=$PWD out="" app=0 in="" bg=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -C) cwd=$2; shift 2 ;; -o) out=$2; shift 2 ;; -a) out=$2; app=1; shift 2 ;;
            -i) in=$2; shift 2 ;; -b) bg=1; shift ;; --) shift; break ;; *) break ;;
        esac
    done
    LC_BGPID=""
    if [ $DRY = 1 ]; then lc_rec "$cwd" "$out" "$app" "$in" "$@"; return 0; fi
    local -a as=()
    while [ $# -gt 0 ] && [[ $1 =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do as+=("$1"); shift; done
    (
        cd "$cwd" || exit 125
        if [ -n "$out" ]; then if [ $app = 1 ]; then exec >> "$out" 2>&1; else exec > "$out" 2>&1; fi; fi
        if [ -n "$in" ]; then printf '%s\n' "$in" | env "${as[@]}" "$@"; else exec env "${as[@]}" "$@" < /dev/null; fi
    ) &
    LC_BGPID=$!
    [ $bg = 1 ] && return 0
    wait $LC_BGPID
}
lc_ledger() {                               # lc_ledger <path>... : md5 every product (a directory: its plain files)
    [ $DRY = 1 ] && return 0
    local p f
    for p in "$@"; do
        if [ -d "$p" ]; then
            for f in "$p"/*; do [ -f "$f" ] && lc_ledger "$f"; done
        elif [ -f "$p" ]; then
            printf '%s\t%s\t%s\t%s\t%s\n' "$LC_CUR" "$p" "$(md5sum < "$p" | cut -c1-32)" "$(stat -c %s "$p")" \
                "$(date -r "$p" '+%F %T')" >> "$RUN_DIR/ledger.tsv"
        else
            printf '%s\t%s\tMISSING\t0\t-\n' "$LC_CUR" "$p" >> "$RUN_DIR/ledger.tsv"
        fi
    done
}
md5of() { md5sum < "$1" 2>/dev/null | cut -c1-32; }
disk_ok() {
    local free
    free=$(df --output=avail -BG "$FLOW" | tail -1 | tr -dc 0-9)
    [ "${free:-0}" -ge "$DISK_MIN_GB" ] && return 0
    note "REFUSING $LC_CUR: $free GB free on $FLOW < DISK_MIN_GB=$DISK_MIN_GB"
    exit 3
}
# wd <timeout_min> <log> <cmd...>: run under timeout, kill when the log has not grown for 20 min (signoff tools)
wd() {
    local tmo=$1 log=$2 p last=-1 still=0 sz
    shift 2
    lc_run -b -o "$log" -- timeout "${tmo}m" "$@"
    [ $DRY = 1 ] && return 0
    p=$LC_BGPID
    while kill -0 "$p" 2>/dev/null; do
        sleep 30
        sz=$(stat -c %s "$log" 2>/dev/null || echo 0)
        if [ "$sz" = "$last" ]; then still=$((still + 1)); else still=0; last=$sz; fi
        if [ $still -ge 40 ]; then echo "WATCHDOG: $log stalled 20 min, killing $p"; kill "$p"; sleep 20; kill -9 "$p" 2>/dev/null; fi
    done
    wait "$p"
}
lc_bg() {                                   # lc_bg <function/cmd...>: background in a real run (PID in LC_LASTBG); a dry
    LC_LASTBG=""                            # run keeps it in the foreground so the records do not interleave
    if [ $DRY = 1 ]; then "$@"; return 0; fi
    "$@" &
    LC_LASTBG=$!
}
innovus_idle() {                            # run_chip_c.sh refuses while any own Innovus runs: wait (pgrep -x, never -f)
    local t0
    t0=$(date +%s)
    while pgrep -u "$USER" -x "innovus|innovus_exec" >/dev/null 2>&1; do
        [ $(( $(date +%s) - t0 )) -gt $(( ${LC_INNOVUS_WAIT_MIN:-720} * 60 )) ] && {
            note "REFUSING $LC_CUR: an Innovus job of $USER still runs after ${LC_INNOVUS_WAIT_MIN:-720} min"; exit 3; }
        sleep 60
    done
}

# ====================================================================================================== stages
stage_R() {     # RTL freeze: $FZ = `hdl/` of RTL_COMMIT + gitignored ARM IP + penta_wound_pt_hdl + private_common
    local list n=0 bad=0 f tmp
    git -C "$REPO" rev-parse -q --verify "$RTL_COMMIT^{commit}" >/dev/null || die "RTL_COMMIT $RTL_COMMIT is not a commit of $REPO"
    list=$(git -C "$REPO" ls-tree -r --name-only "$RTL_COMMIT" hdl)
    if [ -d "$FZ" ]; then
        while IFS= read -r f; do
            n=$((n + 1))
            git -C "$REPO" show "$RTL_COMMIT:$f" | cmp -s - "$FZ/$f" || { bad=$((bad + 1)); [ $bad -le 5 ] && echo "differs: $f"; }
        done <<< "$list"
        chk [ $bad = 0 ] -- "$FZ/hdl differs from hdl/ at $RTL_COMMIT in $bad of $n files"
        chk [ -d "$FZ/penta_wound_pt_hdl" ] -- "$FZ/penta_wound_pt_hdl missing"
        chk [ -d "$FZ/private_common" ] -- "$FZ/private_common missing"
        note "R frozen $FROZEN verified: $n tracked hdl files = $RTL_COMMIT"
        return 0
    fi
    local FF=$GEN/common/in/$FREEZE_FROM
    chk [ -d "$FF/hdl" ] -- "FREEZE_FROM $FF missing"
    tmp=$RUN_DIR/freeze_hdl.tar
    lc_run -o "$tmp" -- git -C "$REPO" archive "$RTL_COMMIT" hdl
    lc_run -- mkdir -p "$FZ"
    lc_run -C "$FZ" -- tar -xf "$tmp"
    # the gitignored sources (ARM IP): in FREEZE_FROM/hdl but not tracked at RTL_COMMIT
    ( cd "$FF" && find hdl -type f ) | sort | comm -23 - <(sort <<< "$list") | while IFS= read -r f; do
        lc_run -- mkdir -p "$(dirname "$FZ/$f")"
        lc_run -- cp -p "$FF/$f" "$FZ/$f"
    done
    lc_run -- cp -a "$FF/penta_wound_pt_hdl" "$FF/private_common" "$FZ/"
    if [ -n "$FREEZE_PRIVATE" ]; then           # [SARDCO] e.g. the SAR-DCO RTL (hart_tile_ptd.vhd, sar_dco.vhd)
        chk [ -d "$FREEZE_PRIVATE" ] -- "FREEZE_PRIVATE $FREEZE_PRIVATE missing"
        lc_run -- rm -rf "$FZ/private_common"
        lc_run -- cp -a "$FREEZE_PRIVATE" "$FZ/private_common"
    fi
    lc_run -o "$FZ/README.$TAG" -- printf '%s\n' "$TAG (launch_cut.sh $(date +%F)): hdl/ = git archive $RTL_COMMIT hdl of $REPO + the gitignored hdl sources of $FREEZE_FROM; penta_wound_pt_hdl/ and private_common/ = $FREEZE_FROM's."
    lc_run -- rm -f "$tmp"
    note "R frozen $FROZEN built from $RTL_COMMIT (+ $FREEZE_FROM ARM IP / penta_wound_pt_hdl / private_common)"
}

# [VIA2FIX 2026-12-05] GENUS_REUSE=1 (cut config): the cut re-uses an earlier cut's Genus products out.$GENUS_TAG (e.g.
# fp23e = fp23d's netlists + a re-hardened tile).  Stages A/B/D then only verify and ledger them -- they NEVER re-run
# Genus into another cut's out.$GENUS_TAG (that would overwrite a cut of record's netlists).
genus_reused() {    # genus_reused <stage> <block dir> <product> : 0 (and the stage returns) when GENUS_REUSE=1
    [ "${GENUS_REUSE:-0}" = 1 ] || return 1
    chk [ -s "$2/out.$GENUS_TAG/$3" ] -- "GENUS_REUSE=1 but $2/out.$GENUS_TAG/$3 is missing"
    lc_ledger "$2/out.$GENUS_TAG/$3"
    note "$1 Genus REUSED (GENUS_REUSE=1): $2/out.$GENUS_TAG/$3 $(md5of "$2/out.$GENUS_TAG/$3")"
    return 0
}
genus_ok() {    # genus_ok <log> : no tcl processing errors
    ! grep -qE "Encountered problems processing file" "$1" 2>/dev/null
}
stage_A() {
    local B=$GEN/hart_tile_pt rc
    genus_reused A "$B" hart_tile_pt.genus.v && return 0
    lc_run -C "$B" -- "${GENUS_ENV[@]}" "${GENUS_TILE_KNOBS[@]}" timeout "$GENUS_TIMEOUT" genus -no_gui -overwrite -log "log/hart_tile_pt.$GENUS_TAG" -files "$GENUS_TILE_TCL"
    rc=$?
    chk [ $rc = 0 ] -- "tile genus rc=$rc"
    chk genus_ok "$B/log/hart_tile_pt.$GENUS_TAG.log" -- "tile genus: tcl errors (Encountered problems processing file)"
    chk [ -s "$B/out.$GENUS_TAG/hart_tile_pt.genus.v" ] -- "no tile netlist"
    lc_ledger "$B/out.$GENUS_TAG"
    note "A tile Genus done: netlist $(md5of "$B/out.$GENUS_TAG/hart_tile_pt.genus.v")"
}
stage_B() {
    local B=$GEN/orch_tile rc
    genus_reused B "$B" orch_tile.renamed.v && return 0
    lc_run -C "$B" -o "log/orch_tile.$GENUS_TAG.stdout" -- "${GENUS_ENV[@]}" timeout "$GENUS_TIMEOUT" genus -no_gui -overwrite -log "log/orch_tile.$GENUS_TAG" -files "$GENUS_ORCH_TCL"
    rc=$?
    chk [ $rc = 0 ] -- "orch genus rc=$rc"
    chk genus_ok "$B/log/orch_tile.$GENUS_TAG.log" -- "orch genus: tcl errors"
    lc_run -C "$B" -o "log/rename_orch_modules.$TAG.log" -- "${GENUS_ENV[@]}" ORCH_OUT_DIR="out.$GENUS_TAG" TILE_NETLIST="../hart_tile_pt/out.$GENUS_TAG/hart_tile_pt.genus.v" ./rename_orch_modules.sh
    rc=$?
    chk [ $rc = 0 ] -- "rename_orch_modules.sh rc=$rc"
    lc_ledger "$B/out.$GENUS_TAG"
    note "B orch Genus + rename done: orch_tile.renamed.v $(md5of "$B/out.$GENUS_TAG/orch_tile.renamed.v")"
}
stage_D() {
    local B=$GEN/MCU_PENTA_pt rc
    genus_reused D "$B" MCU_PENTA_pt_hier.genus.v && return 0
    lc_run -C "$B" -o "log/MCU_PENTA_pt_hier.$TAG.stdout" -- "${GENUS_ENV[@]}" GENUS_PENTA_HDL="../common/in/$FROZEN/penta_wound_pt_hdl" \
        GENUS_TILE_NETLIST="../hart_tile_pt/out.$GENUS_TAG/hart_tile_pt.genus.v" GENUS_ORCH_NETLIST="../orch_tile/out.$GENUS_TAG/orch_tile.renamed.v" \
        "${GENUS_HIER_KNOBS[@]}" timeout "$GENUS_TIMEOUT" genus -no_gui -overwrite -log "log/MCU_PENTA_pt_hier.$TAG.genus" -files "$GENUS_HIER_TCL"
    rc=$?
    chk [ $rc = 0 ] -- "hier genus rc=$rc"
    chk genus_ok "$B/log/MCU_PENTA_pt_hier.$TAG.genus.log" -- "hier genus: tcl errors"
    chk [ -s "$B/out.$GENUS_TAG/MCU_PENTA_pt_hier.genus.v" ] -- "no hier netlist"
    lc_ledger "$B/out.$GENUS_TAG"
    note "D hier Genus done: netlist $(md5of "$B/out.$GENUS_TAG/MCU_PENTA_pt_hier.genus.v")"
}

stage_C() {
    local TB=$IC/$TILE_FLOW_FROM rc
    # workspace: tcl/ and the two hand inputs of in/ from the live tile block (in/hart_tile_pt.pnr.sdc is generated)
    LC_REC_STAGE=C.setup
    lc_run -- mkdir -p "$TW/tcl" "$TW/in" "$TW/log"
    lc_run -- cp -a "$TB/tcl/." "$TW/tcl/"
    lc_run -- cp -p "$TB/in/anatop_ch.stub.lef" "$TB/in/drc_markers_v2e.txt" "$TW/in/"
    LC_REC_STAGE=""
    lc_run -C "$TW" -- CUT="$TILE_SRC_TAG" TILE_PT_NETLIST="$GEN/hart_tile_pt/out.$GENUS_TAG/hart_tile_pt.genus.v" \
        TILE_PT_SDC_SRC="$GEN/hart_tile_pt/out.$GENUS_TAG/hart_tile_pt.genus.sdc" "${TILE_KNOBS[@]}" \
        innovus -no_gui -batch -overwrite -log "log/hart_tile_pt.$TILE_SRC_TAG" -files tcl/hart_tile_pt.innovus.tcl
    rc=$?
    chk [ $rc = 0 ] -- "tile innovus rc=$rc"
    chk [ -s "$TW/out/hart_tile_pt.gds2" ] -- "no tile GDS"
    lc_ledger "$TW/out" "$TW/rpt/hart_tile_pt_postRoute_full.power"
    [ $DRY = 1 ] || note "C tile: $(grep -E 'TH-FINAL|setup WNS' "$TW/log/hart_tile_pt.$TILE_SRC_TAG.log" | tail -2 | tr '\n' ' ') GDS $(md5of "$TW/out/hart_tile_pt.gds2")"
}

NEGCTRL_PY='import re, sys
s = open(sys.argv[1]).read()
m = re.search(r'"'"'^   BUFX16BA10TH drc_bufs \(\n(?:.*\n){3}.*\);\n'"'"', s, re.M)
assert m, '"'"'no BUFX16BA10TH drc_bufs block'"'"'
open(sys.argv[2], '"'"'w'"'"').write(s[:m.start()] + s[m.end():])
print('"'"'negctrl: deleted'"'"', m.group(0).count('"'"'\n'"'"'), '"'"'lines (BUFX16BA10TH drc_bufs)'"'"')'
stage_E_lvs_extra() {   # [SARDCO 2026-12-05] TILE_LVS_INCLUDE_EXTRA: CDLs appended to the copied lvs_include_tile_pt
    local f                 # (e.g. the DCO macro's signoff_mp/component_cdls/OscillatorCurrentStarved.cdl)
    for f in "${TILE_LVS_INCLUDE_EXTRA[@]}"; do
        chk [ -s "$f" ] -- "TILE_LVS_INCLUDE_EXTRA $f missing"
        lc_run -o "$SO/lvs_include_tile_pt.extra" -- printf '.include_cdl "%s"\n' "$f"
        lc_run -- sh -c "cat '$SO/lvs_include_tile_pt.extra' >> '$SO/lvs_include_tile_pt' && rm -f '$SO/lvs_include_tile_pt.extra'"
    done
}
stage_E_setup() {   # tile signoff workspace = the template's every helper (a fixed list once missed ingest_layout.sh)
    local TPL=$IC/$TILE_SIGNOFF_TEMPLATE/signoff FT=${TILE_SIGNOFF_TEMPLATE#hart_tile_pt_} f b miss=0
    LC_REC_STAGE=E.setup
    chk [ -d "$TPL" ] -- "tile signoff template $TPL missing"
    lc_run -- mkdir -p "$SO/log" "$SO/tcl" "$SO/pvs" "$SO/measure" "$SO/strmin" "$SO/decks"
    for f in "$TPL"/*; do
        b=$(basename "$f")
        [ -f "$f" ] || continue
        case "$b" in run_*_signoff.sh|cds.lib|*.pre_*|*.bak|*~) continue ;; esac
        lc_run -- cp -p "$f" "$SO/$b"
    done
    lc_run -- cp -a "$TPL/decks/." "$SO/decks/"
    lc_run -- cp -p "$TPL/strmin/gds2cds.map" "$TPL/strmin/reflib.list" "$SO/strmin/"
    lc_run -- cp -p "$TPL/pvs/lvs_tile_pt_ctl" "$SO/pvs/"
    lc_run -- cp -p "$TPL/measure/tile_measure.tcl" "$SO/measure/"
    lc_run -o "$SO/tcl/hart_tile_pt_lvs_netlist.tcl" -- sed "s/$FT/$TILE_SRC_TAG/g" "$TPL/tcl/hart_tile_pt_lvs_netlist.tcl"
    lc_run -o "$SO/cds.lib" -- awk -v lib="hart_tile_pt_$FT" -v nl="DEFINE $TILE_LIB $SO/$TILE_LIB" \
        '$1 == "DEFINE" && $2 == lib {next} !seen[$0]++ {print} END {print nl}' "$TPL/cds.lib"
    LC_REC_STAGE=""
    [ $DRY = 1 ] && { stage_E_lvs_extra; return 0; }
    for f in "$TPL"/*; do
        b=$(basename "$f")
        [ -f "$f" ] || continue
        case "$b" in run_*_signoff.sh|cds.lib|*.pre_*|*.bak|*~) continue ;; esac
        cmp -s "$f" "$SO/$b" || { echo "setup: $b missing or different"; miss=$((miss + 1)); }
    done
    for b in ingest_layout.sh drc.sh lvs.sh; do [ -x "$SO/$b" ] || { echo "setup: $b not executable"; miss=$((miss + 1)); }; done
    grep -q "$FT" "$SO/tcl/hart_tile_pt_lvs_netlist.tcl" && { echo "setup: lvs netlist tcl still names $FT"; miss=$((miss + 1)); }
    chk [ $miss = 0 ] -- "tile signoff workspace setup: $miss problem(s)"
    stage_E_lvs_extra
}
stage_E() {
    local GDS=$TW/out/hart_tile_pt.gds2 rc v
    stage_E_setup
    # drc phase
    lc_run -C "$SO" -o log/ingest.out -- timeout 60m ./ingest_layout.sh "$TILE_LIB" hart_tile_pt "$GDS"
    chk [ $? = 0 ] -- "tile ingest failed"
    lc_run -C "$SO" -o log/blockdrc.out -- timeout 90m ./drc.sh "$TILE_LIB" hart_tile_pt blockdrc
    lc_run -C "$SO" -o log/ant25.out -- timeout 90m ./drc.sh "$TILE_LIB" hart_tile_pt ant25
    # lvs phase
    lc_run -C "$SO/log" -o "$SO/log/lvsnl.out" -- timeout 60m innovus -no_gui -batch -overwrite -log lvsnl -files ../tcl/hart_tile_pt_lvs_netlist.tcl
    chk [ -s "$SO/pvs/hart_tile_pt.lvs.v.$TILE_SRC_TAG" ] -- "tile LVS netlist missing"
    chk [ -s "$SO/pvs/hart_tile_pt.lvslabels.$TILE_SRC_TAG" ] -- "tile LVS labels missing"
    lc_run -C "$SO" -o log/lvs.out -- LVSLABELS="pvs/hart_tile_pt.lvslabels.$TILE_SRC_TAG" timeout 120m ./lvs.sh "$TILE_LIB" hart_tile_pt "pvs/hart_tile_pt.lvs.v.$TILE_SRC_TAG" lvs_include_tile_pt pvs/lvs_tile_pt_ctl
    lc_run -C "$SO" -i "$NEGCTRL_PY" -- python3 - "pvs/hart_tile_pt.lvs.v.$TILE_SRC_TAG" "pvs/hart_tile_pt.NEGCTRL.lvs.v.$TILE_SRC_TAG"
    lc_run -C "$SO" -o log/lvs_negctrl.out -- LVS_PUB_DIR="pvs/negctrl_$TILE_SRC_TAG" LVS_ALLOW_STALE_LABELS=1 LVSLABELS="pvs/hart_tile_pt.lvslabels.$TILE_SRC_TAG" \
        timeout 120m ./lvs.sh "$TILE_LIB" hart_tile_pt "pvs/hart_tile_pt.NEGCTRL.lvs.v.$TILE_SRC_TAG" lvs_include_tile_pt pvs/lvs_tile_pt_ctl
    lc_run -C "$SO" -- rm -rf measure/db.dat
    lc_run -C "$SO" -- cp -a "$TW/dbs/hart_tile_pt.final.innovus.dat" measure/db.dat
    lc_run -C "$SO/measure" -o "$SO/measure/measure.out" -- M_DB=db.dat M_TAG="$TILE_SRC_TAG" M_OUT=out timeout 60m innovus -no_gui -batch -overwrite -log measure -files tile_measure.tcl
    lc_run -C "$SO" -- rm -rf measure/db.dat
    local R=$SO/calibre/$TILE_LIB/hart_tile_pt/results
    chk grep -q "LVS VERDICT.*MATCH" "$SO/log/lvs.out" -- "tile LVS not MATCH"
    v=$(grep -m1 "LVS VERDICT" "$SO/log/lvs.out" 2>/dev/null)
    chk eval '[[ "$v" != *MISMATCH* ]]' -- "tile LVS MISMATCH"
    chk eval 'grep -m1 "LVS VERDICT" "$SO/log/lvs_negctrl.out" 2>/dev/null | grep -q MISMATCH' -- "tile LVS negative control NOT caught"
    v=$(grep -m1 'TOTAL DRC Results' "$R/ant25.rpt" 2>/dev/null | awk '{print $5}')
    # [SARDCO 2026-12-05] TILE_ANT25_WAIVE_RULES: rule names whose result count is subtracted before the MAX check (each
    # waived count is printed), e.g. MIM_SWITCH.WARN.1 inside the DCO macro's own mimcap (chip-level class A).
    local wr wc
    for wr in "${TILE_ANT25_WAIVE_RULES[@]}"; do
        wc=$(grep -E "^RULECHECK ${wr//./\\.} " "$R/ant25.rpt" 2>/dev/null | sed -E 's/.*Result Count = *([0-9]+).*/\1/' | head -1)
        [ -n "$wc" ] && [ -n "$v" ] && { note "E tile ant25: $wc result(s) of waived rule $wr subtracted"; v=$((v - wc)); }
    done
    chk [ "${v:-x}" -le "$TILE_ANT25_MAX" ] -- "tile ant25 ${v:-unreadable} > $TILE_ANT25_MAX"
    lc_ledger "$SO/pvs/hart_tile_pt.lvs.v.$TILE_SRC_TAG" "$SO/pvs/hart_tile_pt.lvslabels.$TILE_SRC_TAG" "$SO/pvs/hart_tile_pt.NEGCTRL.lvs.v.$TILE_SRC_TAG" \
        "$R/blockdrc.rpt" "$R/ant25.rpt" "$SO/log/lvs.out" "$SO/log/lvs_negctrl.out"
    # [VIA2FIX 2026-12-05] the PG4 strap->grid link gate (gen/tile_pgvia_gate.sh = tools/pnr/tile_pgvia_gate.*, detector
    # pg4via::census): every VIA2 between a PG4 M2 strap and its grid stack's M3 landing, and the landing via3, must have
    # >= 2 cuts.  On a copy of the final DB.  Default on; fp23d.conf sets TILE_PGVIA=0 (its tile is the negative control).
    if [ "$TILE_PGVIA" = 1 ]; then
        lc_run -C "$SO" -- rm -rf "pgvia/$TILE_LIB"
        lc_run -C "$SO" -- mkdir -p pgvia
        lc_run -C "$SO" -o log/tile_pgvia.out -- timeout 40m "$BLK/gen/tile_pgvia_gate.sh" "$TW/dbs/hart_tile_pt.final.innovus.dat" \
            "pgvia/$TILE_LIB" hart_tile_pt 30
        chk grep -qx "VERDICT PASS" "$SO/pgvia/$TILE_LIB/out/hart_tile_pt.final.pgvia.txt" -- "tile PG4 strap-link via gate not PASS (log/tile_pgvia.out)"
        lc_ledger "$SO/pgvia/$TILE_LIB/out/hart_tile_pt.final.pgvia.txt"
        [ $DRY = 1 ] || note "E tile PGVIA: $(grep -E '^PGVIA' "$SO/pgvia/$TILE_LIB/out/hart_tile_pt.final.pgvia.txt" | tr '\n' ' ')"
    fi
    # [TILEPG 2026-12-04] the tile power-grid gate (gen/tile_emir_gate.sh = tools/pnr/tile_emir_gate.*): static IR + PG DC EM
    # of the tile's own grid incl. the power-gating headers, Tj 105 C, cases ON/HDR x corners nominal/rcworst, on a copy
    # of the final DB; stage F stages its result beside the abstract ($TILE_OUT/hart_tile_pt.tile_emir.txt), which is
    # run_chip_c.sh's default EMIR_GATE_TILE_RESULT.  Off by default (fp23d predates it); a new cut sets TILE_EMIR=1 --
    # without it the chip EMIR gate finds no tile result and ERRORs (exit 42) unless PENTA_C_EMIR_TILE=0.
    # [GLSACT/VIA2FIX 2026-12-05] TILE_EMIR_ACTIVITY=<SAIF/TCF/VCD of one tile instance, absolute path> adds the gate's
    # vector case VEC (TEMIR_ACTIVITY_FILE/SCOPE/SCALE/MIN_COV; DC EM then gates on it).  The file must come from THIS
    # tile netlist (the gate refuses coverage under TILE_EMIR_ACTIVITY_MIN_COV, default the gate's 0.99) -- so a cut
    # whose own GLS runs only in stage J leaves it empty here and runs VEC by hand afterwards.
    local -a tea=()
    [ -n "$TILE_EMIR_ACTIVITY" ] && tea=(TEMIR_ACTIVITY_FILE="$TILE_EMIR_ACTIVITY" TEMIR_ACTIVITY_SCOPE="$TILE_EMIR_ACTIVITY_SCOPE" \
        TEMIR_ACTIVITY_SCALE="$TILE_EMIR_ACTIVITY_SCALE")
    [ -n "$TILE_EMIR_ACTIVITY" ] && [ -n "$TILE_EMIR_ACTIVITY_MIN_COV" ] && tea+=(TEMIR_ACTIVITY_MIN_COV="$TILE_EMIR_ACTIVITY_MIN_COV")
    if [ "$TILE_EMIR" = 1 ]; then
        lc_run -C "$SO" -- rm -rf "emir/$TILE_LIB"
        lc_run -C "$SO" -- mkdir -p emir
        lc_run -C "$SO" -o log/tile_emir.out -- TEMIR_TJ_EXTRA="85 110 125" "${tea[@]}" timeout 150m "$BLK/gen/tile_emir_gate.sh" \
            "$TW/dbs/hart_tile_pt.final.innovus.dat" "emir/$TILE_LIB" hart_tile_pt "$IC/shared" /opt/design_kits/TSMC65-PDK/kit/PVS/QRC/qrcTechFile \
            "$TW/out/hart_tile_pt.lef" "$TW/rpt/hart_tile_pt_postRoute_full.power" 140
        chk grep -qx "VERDICT PASS" "$SO/emir/$TILE_LIB/out/hart_tile_pt.final.tile_emir.txt" -- "tile EMIR gate not PASS (log/tile_emir.out)"
        lc_ledger "$SO/emir/$TILE_LIB/out/hart_tile_pt.final.tile_emir.txt"
        [ $DRY = 1 ] || note "E tile EMIR: $(grep -E '^TILE_IR' "$SO/emir/$TILE_LIB/out/hart_tile_pt.final.tile_emir.txt" | tr '\n' ' ')"
    fi
    [ $DRY = 1 ] || note "E tile signoff: blockdrc $(grep 'TOTAL DRC Results' "$R/blockdrc.rpt" | head -1) ; ant25 $v ; $(grep -m1 'LVS VERDICT' "$SO/log/lvs.out") ; negctrl $(grep -m1 'LVS VERDICT' "$SO/log/lvs_negctrl.out")"
}

PREP_TAGS=("P0 PASS" "P1/P2 PASS" "P3/P4 PASS" "I1-I3 PASS" "I4 PASS" "A1 PASS" "A2 PASS" "A2b PASS" "A3 PASS" "A4 PASS" "A6 PASS" "A8 PASS")
stage_F() {
    local S=hart_tile_pt_$TILE_SRC_TAG/out R=hart_tile_pt/out.${TILE_TAG}_ref T G=../../../genus MD5 M f t rc
    local NL=$G/MCU_PENTA_pt/out.$GENUS_TAG/MCU_PENTA_pt_hier.genus.v
    for f in hart_tile_pt.gds2 hart_tile_pt.lef hart_tile_pt.etm_ss.lib; do chk [ -s "$IC/$S/$f" ] -- "tile product $S/$f missing"; done
    chk [ -s "$IC/hart_tile_pt_$TILE_SRC_TAG/rpt/hart_tile_pt_postRoute_full.power" ] -- "tile report_power (EMIR gate input) missing"
    # tile products + the post-route power report (run_chip_c.sh's EMIR gate reads it beside the abstract) + LVS sidecars
    lc_run -C "$IC" -- rm -rf "$R"
    lc_run -C "$IC" -- mkdir -p "$R/lvs"
    lc_run -C "$IC" -- cp -a "$S/." "$R/"
    lc_run -C "$IC" -- cp -p "hart_tile_pt_$TILE_SRC_TAG/rpt/hart_tile_pt_postRoute_full.power" "$R/"
    # [TILEPG 2026-12-04] the tile EMIR gate's result (chip EMIR gate input: $TILE_OUT/hart_tile_pt.tile_emir.txt)
    [ "$TILE_EMIR" = 1 ] && lc_run -C "$IC" -- cp -p "hart_tile_pt_$TILE_SRC_TAG/signoff/emir/$TILE_LIB/out/hart_tile_pt.final.tile_emir.txt" "$R/hart_tile_pt.tile_emir.txt"
    for f in hart_tile_pt.lvs.v hart_tile_pt.lvslabels hart_tile_pt.NEGCTRL.lvs.v; do
        lc_run -C "$IC" -- cp -p "hart_tile_pt_$TILE_SRC_TAG/signoff/pvs/$f.$TILE_SRC_TAG" "$SM/pvs/$f.$TILE_TAG"
    done
    # tileobs + halo LEF
    T=../hart_tile_pt/out.${TILE_TAG}_ref
    MD5=$(md5of "$IC/$S/hart_tile_pt.gds2")
    lc_run -C "$BLK" -- python3 gen/tileobs_census.py --lef "$T/hart_tile_pt.lef" --macro hart_tile_pt --gds "$T/hart_tile_pt.gds2" --layers M2,M4,M5,M6 --grow '*=0.0' --emit "in/tileobs.hart_tile_pt.$TILE_TAG.boxes"
    chk [ $? = 0 ] -- "tileobs_census failed"
    lc_run -C "$BLK" -- mkdir -p "in/tile_${TILE_TAG}_haloobs"
    lc_run -C "$BLK" -- python3 gen/tile_lef_halo.py --lef "$T/hart_tile_pt.lef" --macro hart_tile_pt --boxes "in/tileobs.hart_tile_pt.$TILE_TAG.boxes" --gds-md5 "$MD5" --out "in/tile_${TILE_TAG}_haloobs/hart_tile_pt.lef"
    chk [ $? = 0 ] -- "tile_lef_halo failed"
    # ring products (plain and A-PRIME), then their --check
    local RE=(PT_C_TILE_TAG="$TILE_TAG" PT_C_TILE_SRC="$T" "${RING_KNOBS[@]}")
    lc_run -C "$BLK" -- "${RE[@]}" python3 gen_padring_pt2mm_c.py
    chk [ $? = 0 ] -- "gen_padring_pt2mm_c.py failed"
    lc_run -C "$BLK" -- "${RE[@]}" "${RING_APRIME_KNOBS[@]}" python3 gen_padring_pt2mm_c.py
    chk [ $? = 0 ] -- "gen_padring_pt2mm_c.py (aprime) failed"
    lc_run -C "$BLK" -- "${RE[@]}" python3 gen_padring_pt2mm_c.py --check
    chk [ $? = 0 ] -- "gen_padring_pt2mm_c.py --check failed"
    lc_run -C "$BLK" -- "${RE[@]}" "${RING_APRIME_KNOBS[@]}" python3 gen_padring_pt2mm_c.py --check
    chk [ $? = 0 ] -- "gen_padring_pt2mm_c.py --check (aprime) failed"
    if [ "$RING_EXPECT_SAME" = 1 ] && [ $DRY = 0 ]; then
        for t in "" .aprime; do
            n=$(diff "$BLK/tcl/penta_pt_c_ring_knobs.$RING_REF_TAG$t.tcl" "$BLK/tcl/penta_pt_c_ring_knobs.$TILE_TAG$t.tcl" | grep '^[<>]' | grep -vc '^[<>] *#')
            chk [ "$n" = 0 ] -- "ring knobs$t differ from $RING_REF_TAG in $n non-comment line(s)"
        done
        chk cmp -s "$BLK/tcl/chip_top_wound_padlists_penta_pt_c.$RING_REF_TAG.aprime.tcl" "$BLK/tcl/chip_top_wound_padlists_penta_pt_c.$TILE_TAG.aprime.tcl" -- "aprime padlist differs from $RING_REF_TAG"
        chk cmp -s "$BLK/in/MCU_castalia_penta_pt_c.$RING_REF_TAG.aprime.v" "$BLK/in/MCU_castalia_penta_pt_c.$TILE_TAG.aprime.v" -- "aprime wrapper differs from $RING_REF_TAG"
    fi
    # pnr netlist + prep checks A1-A10 / I1-I4 / P0-P4
    lc_run -C "$BLK" -o "../../../innovus/common/MCU_castalia_penta_pt_c/log/prep_$NETLIST_TAG.out" -- GENUS_PENTA_NETLIST="$NL" \
        GENUS_TILE_NETLIST="$G/hart_tile_pt/out.$GENUS_TAG/hart_tile_pt.genus.v" GENUS_ORCH_NETLIST="$G/orch_tile/out.$GENUS_TAG/orch_tile.renamed.v" \
        TILE_LEF="$T/hart_tile_pt.lef" PREP_DST="in/MCU_PENTA_pt_hier.$NETLIST_TAG.pnr.v" ./prep_top_netlist_penta_pt_c.sh
    rc=$?
    local PL=$BLK/log/prep_$NETLIST_TAG.out
    chk [ $rc = 0 ] -- "prep_top_netlist_penta_pt_c.sh rc=$rc"
    chk eval '! grep -qE "FAIL|FATAL" "$PL"' -- "prep: FAIL/FATAL in $PL"
    for t in "${PREP_TAGS[@]}"; do chk grep -qF "[$t]" "$PL" -- "prep: no [$t] in $PL"; done
    chk grep -qE '^A9 .*\[PASS\]' "$PL" -- "prep: no A9 PASS"
    chk grep -qE '^A10 .*\[PASS\]' "$PL" -- "prep: no A10 PASS"
    # chip SDC from this cut's Genus SDC, bgreal SDC, static resolver
    # [FP23F] SDC_RING_TAGGED=1: the chip SDC counts pin-mux pads in THIS cut's A' ring (wrapper + census), not the
    #   untagged files of record (the 2.0 mm ring has none).  Default 0 = the command every earlier cut ran.
    local SDCENV=()
    [ "$SDC_RING_TAGGED" = 1 ] && SDCENV=(PENTA_C_SDC_WRAPPER="$BLK/in/MCU_castalia_penta_pt_c.$TILE_TAG.aprime.v" \
        PENTA_C_SDC_PMXJSON="$FLOW/private/analog/platform/common/config/pmx_pads_c.$TILE_TAG.aprime.json")
    lc_run -C "$BLK" -- "${SDCENV[@]}" PENTA_C_SDC_DST="$BLK/in/MCU_castalia_penta_pt_c.$NETLIST_TAG.sdc" ./gen_MCU_castalia_penta_pt_c_sdc.sh "$G/MCU_PENTA_pt/out.$GENUS_TAG/MCU_PENTA_pt_hier.genus.sdc"
    chk [ $? = 0 ] -- "gen_MCU_castalia_penta_pt_c_sdc.sh failed"
    lc_run -C "$BLK" -- BGREAL_SDC_SRC="in/MCU_castalia_penta_pt_c.$NETLIST_TAG.sdc" BGREAL_SDC_DST="in/MCU_castalia_penta_pt_c.$NETLIST_TAG.bgreal.sdc" python3 gen/bgreal_sdc.py
    chk [ $? = 0 ] -- "bgreal_sdc.py failed"
    lc_run -C "$BLK" -- python3 "$REPO/tools/pnr/sdc_resolve.py" "in/MCU_castalia_penta_pt_c.$NETLIST_TAG.bgreal.sdc" "$NL"
    [ $DRY = 1 ] || SDCR=$(grep -E '^checked [0-9]+ unresolved [0-9]+$' "$RUN_DIR/stage_F.out" | tail -1)
    chk eval '[[ $DRY = 1 || ${SDCR:-} == *" unresolved 0" ]]' -- "SDC resolver: '${SDCR:-no verdict line}' (unresolved get_pins paths in stage_F.out)"
    # the netlist tag row (tracked table, this checkout): replaced, never duplicated
    M=$(md5of "$BLK/$NL")
    lc_run -C "$BLK" -o "$TSV.tmp" -- grep -v "^$NETLIST_TAG"$'\t' "$TSV"
    lc_run -C "$BLK" -- mv "$TSV.tmp" "$TSV"
    lc_run -C "$BLK" -a "$TSV" -- printf "$NETLIST_TAG\\tgenus/MCU_PENTA_pt/out.$GENUS_TAG/MCU_PENTA_pt_hier.genus.v\\t%s\\t$TAG_ROW_NOTE\\n" "$M"
    chk [ "$BLK/in/MCU_PENTA_pt_hier.$NETLIST_TAG.pnr.v" -nt "$BLK/$NL" ] -- "pnr netlist older than the Genus netlist"
    lc_ledger "$IC/$R" "$SM/pvs/hart_tile_pt.lvs.v.$TILE_TAG" "$SM/pvs/hart_tile_pt.lvslabels.$TILE_TAG" "$SM/pvs/hart_tile_pt.NEGCTRL.lvs.v.$TILE_TAG" \
        "$BLK/in/tileobs.hart_tile_pt.$TILE_TAG.boxes" "$BLK/in/tile_${TILE_TAG}_haloobs/hart_tile_pt.lef" \
        "$BLK/tcl/penta_pt_c_ring_knobs.$TILE_TAG.tcl" "$BLK/tcl/penta_pt_c_ring_knobs.$TILE_TAG.aprime.tcl" \
        "$BLK/tcl/chip_top_wound_padlists_penta_pt_c.$TILE_TAG.tcl" "$BLK/tcl/chip_top_wound_padlists_penta_pt_c.$TILE_TAG.aprime.tcl" \
        "$BLK/in/MCU_castalia_penta_pt_c.$TILE_TAG.v" "$BLK/in/MCU_castalia_penta_pt_c.$TILE_TAG.aprime.v" \
        "$BLK/in/MCU_PENTA_pt_hier.$NETLIST_TAG.pnr.v" "$BLK/in/MCU_castalia_penta_pt_c.$NETLIST_TAG.sdc" \
        "$BLK/in/MCU_castalia_penta_pt_c.$NETLIST_TAG.bgreal.sdc" "$TSV" \
        "$FLOW/private/analog/platform/common/config/padring_pt2mm_c.$TILE_TAG.json" "$FLOW/private/analog/platform/common/config/padring_pt2mm_c.$TILE_TAG.aprime.json" \
        "$FLOW/private/analog/platform/common/config/pmx_pads_c.$TILE_TAG.json" "$FLOW/private/analog/platform/common/config/pmx_pads_c.$TILE_TAG.aprime.json"
    [ $DRY = 1 ] || note "F staging done: prep $(grep -c 'PASS' "$PL") PASS lines, SDC resolver '${SDCR:-}', tag row $NETLIST_TAG $M"
}

pinned_defaults_ok() {      # every CHIP_PINNED_DEFAULTS NAME=VALUE still is the flow's default text
    local p n v bad=0
    for p in "${CHIP_PINNED_DEFAULTS[@]}"; do
        n=${p%%=*} v=${p#*=}
        if grep -rqE "\\\$\\{$n:-$v\\}|knob +$n +\"?$v\"?|pt_env +$n +\"?$v\"?" "$BLK/run_chip_c.sh" "$BLK/tcl" "$BLK/gen" 2>/dev/null; then
            echo "pinned default ok: $n = $v"
        else
            echo "PINNED DEFAULT MOVED: $n is no longer defaulted to '$v' in run_chip_c.sh / tcl / gen"; bad=1
        fi
    done
    return $bad
}
stage_G() {
    local rc env=(PENTA_C_TILE_CUT="$TILE_TAG" PENTA_C_NETLIST_TAG="$NETLIST_TAG" "${CHIP_KNOBS[@]}" FLOW_MIRROR_REPO="$REPO") g
    chk pinned_defaults_ok -- "a pinned flow default moved (CHIP_PINNED_DEFAULTS)"
    chk eval "awk -F'\t' -v t=\"\$NETLIST_TAG\" '!/^#/ && \$1 == t {n++} END {exit n != 1}' \"\$TSV\"" -- "tag $NETLIST_TAG is not exactly one row of $TSV (run F)"
    [ $DRY = 1 ] || innovus_idle
    [ $FPLAN_PROBE = 1 ] && env+=(FPLAN=1)
    note "G chip cut $CUT start (run_chip_c.sh$([ $FPLAN_PROBE = 1 ] && echo ', FPLAN=1 floorplan probe'))"
    lc_run -C "$BLK" -- "${env[@]}" ./run_chip_c.sh "$CUT"
    rc=$?
    [ $DRY = 1 ] && return 0
    grep -E '^=== [A-Z0-9 -]*GATE( \([a-z]+\))? (PASS|FAIL|ERROR|SKIPPED)' "$RUN_DIR/stage_G.out" | sed "s/^/G gate: /" | while IFS= read -r g; do note "$g"; done
    chk [ $rc = 0 ] -- "run_chip_c.sh rc=$rc"
    if [ $FPLAN_PROBE = 1 ]; then
        for g in "${FPLAN_GATES_REQUIRED[@]}"; do chk grep -qE "$g" "$RUN_DIR/stage_G.out" -- "FPLAN probe: no '$g'"; done
        note "G FPLAN probe $CUT: floorplan + PG complete, $(grep -cE 'UNL RESULT.*(PADBUS|APTOP|AP-STRAP).* PASS' "$RUN_DIR/stage_G.out") PADBUS/APTOP/AP-STRAP PASS lines"
        return 0
    fi
    for g in "${CHIP_GATES_REQUIRED[@]}"; do chk grep -q "^=== $g GATE PASS" "$RUN_DIR/stage_G.out" -- "no '=== $g GATE PASS'"; done
    lc_ledger "$BLK/out/MCU_castalia_penta_pt_c.$CUT.gds2" "$BLK/out/MCU_castalia_penta_pt_c.$CUT.xsim.v" "$BLK/out/MCU_castalia_penta_pt_c.$CUT.sdf" \
        "$BLK/out/MCU_castalia_penta_pt_c.$CUT.setup_analysis_view.sdf" "$BLK/out/MCU_castalia_penta_pt_c.$CUT.hold_analysis_view.sdf" \
        "$BLK/out/MCU_castalia_penta_pt_c.$CUT.lvsref.v"
    note "G GDS $(md5of "$BLK/out/MCU_castalia_penta_pt_c.$CUT.gds2") xsim.v $(md5of "$BLK/out/MCU_castalia_penta_pt_c.$CUT.xsim.v")"
}

stage_H() {
    local P=$SM/$SIGNOFF_WS T=${CUT#sym_top_} LIB GDS f c sfx base INN=$BLK D1 D2 rc
    LIB=probe_${T}_signoff
    GDS=$BLK/out/MCU_castalia_penta_pt_c.$CUT.gds2
    chk [ -s "$GDS" ] -- "no GDS $GDS"
    grep -q "DEFINE $LIB " "$P/cds.lib" 2>/dev/null || lc_run -a "$P/cds.lib" -- echo "DEFINE $LIB $P/$LIB"
    for f in "$P/pvs/MCU_castalia_penta_pt_c_full.lvs.v" "$P/pvs/MCU_castalia_penta_pt_c.lvslabels" "$P/pvs/MCU_castalia_penta_pt_c.lvs.v" "$P/pvs/MCU_castalia_penta_pt_c_full.NEGCTRL.lvs.v"; do
        [ -s "$f" ] && lc_run -C "$SM" -- cp -p "$f" "$f.pre_$T"
    done
    lc_run -C "$SM" -- mkdir -p "$P/pvs/negctrl/published.pre_$T"
    for f in erc.sum lvs.rep lvs.rep.cls lvs.rep.cps lvs.rep.shorts pegasus_stdout.log; do
        [ -e "$P/pvs/negctrl/$f" ] && [ ! -e "$P/pvs/negctrl/published.pre_$T/$f" ] && lc_run -C "$SM" -- cp -p "$P/pvs/negctrl/$f" "$P/pvs/negctrl/published.pre_$T/"
    done
    cd "$SM" || die "no $SM"
    wd 60 "$P/collateral_$T.log" env CUTSEL="$CUT.signoff" XSIMSEL="$CUT" PENTA_C_TILE_CUT="$TILE_TAG" \
        BIASG_LEF="$(abspath "$SIGNOFF_BIASG_LEF")" PENTA_C_OUT_PVS="$P/pvs" "${SIGNOFF_COLLATERAL_KNOBS[@]}" ./gen_MCU_castalia_penta_pt_c_lvs_collateral.sh
    chk [ $? = 0 ] -- "LVS collateral failed ($P/collateral_$T.log)"
    cd "$P" || die "no $P"
    if [ "$CHIP_LOGO" = 1 ]; then       # [LOGO] the logo goes onto a copy of the G GDS; the G product is never rewritten
        chk [ -s "$REPO/$CHIP_LOGO_GDS" ] -- "CHIP_LOGO=1 but no logo GDS '$CHIP_LOGO_GDS' in $REPO"
        # shellcheck disable=SC2086
        lc_run -o "$P/logo_merge_$T.log" -- python3 "$REPO/tools/pnr/die_logo/logo_merge.py" --chip "$GDS" --logo "$REPO/$CHIP_LOGO_GDS" \
            --out "$BLK/out/MCU_castalia_penta_pt_c.$CUT.logo.gds2" --top MCU_castalia_penta_pt_c --json "$P/logo_merge_$T.json" $CHIP_LOGO_ARGS
        chk [ $? = 0 ] -- "logo merge refused ($P/logo_merge_$T.log)"
        GDS=$BLK/out/MCU_castalia_penta_pt_c.$CUT.logo.gds2
        lc_ledger "$GDS"
        [ $DRY = 1 ] || note "H logo: $(tail -1 "$P/logo_merge_$T.log")"
    fi
    local SRBOX=""
    if [ "$CHIP_SEALRING" = 1 ]; then   # [FP23F] the seal ring, after the logo, before the fill
        chk [ -s "$CHIP_SEALRING_SAMPLE" ] -- "CHIP_SEALRING=1 but no seal-ring sample GDS '$CHIP_SEALRING_SAMPLE'"
        lc_run -o "$P/sealring_$T.log" -- klayout -b -r "$REPO/tools/pnr/sealring/sealring_build.py" -rd sample="$CHIP_SEALRING_SAMPLE" \
            -rd size="$CHIP_SEALRING_SIZE" -rd band="$CHIP_SEALRING_BAND" -rd chip="$GDS" -rd top=MCU_castalia_penta_pt_c \
            -rd out="$BLK/out/MCU_castalia_penta_pt_c.$CUT.seal.gds2" -rd report="$P/sealring_$T.json"
        chk eval '[ $DRY = 1 ] || grep -q "^SEALRING PASS" "$P/sealring_$T.log"' -- "seal ring build/merge refused ($P/sealring_$T.log)"
        GDS=$BLK/out/MCU_castalia_penta_pt_c.$CUT.seal.gds2
        lc_ledger "$GDS"
        [ $DRY = 1 ] || SRBOX=$(python3 -c "import json,sys; j=json.load(open(sys.argv[1])); print(','.join('%.4f' % v for v in j['ringBox'] + [$CHIP_SEALRING_BAND]))" "$P/sealring_$T.json")
        [ $DRY = 1 ] || note "H seal ring: $(grep -m1 'merged into' "$P/sealring_$T.log" | sed 's/.*at /at /') box $SRBOX"
    fi
    wd 60 "ingest_$T.log" ./ingest_layout.sh "$LIB" MCU_castalia_penta_pt_c "$GDS"
    chk [ $? = 0 ] -- "chip ingest failed ($P/ingest_$T.log)"
    if [ "$CHIP_FILL" = 1 ]; then       # [LOGO] dummy fill computed on the ingested chip, merged into $GDS, re-ingested
        local FENV=()
        [ "$CHIP_MAX_METAL" != 0 ] && FENV=(env APFILL_MAX_METAL="$CHIP_MAX_METAL")
        wd 120 "apfill_$T.log" "${FENV[@]}" "$SM/apfill.sh" "$P/fill_$T" "$LIB" MCU_castalia_penta_pt_c "$GDS" "$BLK/out/MCU_castalia_penta_pt_c.$CUT.filled.gds2"
        chk [ $? = 0 ] -- "dummy fill failed ($P/apfill_$T.log)"
        GDS=$BLK/out/MCU_castalia_penta_pt_c.$CUT.filled.gds2
        lc_ledger "$GDS"
        wd 60 "ingest_fill_$T.log" ./ingest_layout.sh "$LIB" MCU_castalia_penta_pt_c "$GDS"
        chk [ $? = 0 ] -- "filled chip ingest failed ($P/ingest_fill_$T.log)"
        [ $DRY = 1 ] || note "H fill: $(grep -c . "$P/apfill_$T.log") log lines, filled GDS $(md5of "$GDS")"
    fi
    if [ "$CHIP_SEALRING" = 1 ] || [ "$CHIP_MAX_METAL" != 0 ]; then    # [FP23F] final-GDS layer census
        local LG=(-rd gds="$GDS" -rd top=MCU_castalia_penta_pt_c)
        [ "$CHIP_MAX_METAL" != 0 ] && LG+=(-rd forbid="$((31 + CHIP_MAX_METAL)),$((50 + CHIP_MAX_METAL))")
        [ "$CHIP_SEALRING" = 1 ] && LG+=(-rd need=162:0)
        lc_run -o "$P/layergate_$T.log" -- klayout -b -r "$REPO/tools/pnr/sealring/gds_layer_gate.py" "${LG[@]}"
        chk eval '[ $DRY = 1 ] || grep -q "^GDS LAYER GATE PASS" "$P/layergate_$T.log"' -- "final GDS layer gate failed ($P/layergate_$T.log)"
    fi
    lc_bg wd 90 "drc_chipdrc_$T.log" ./drc.sh "$LIB" MCU_castalia_penta_pt_c chipdrc
    D1=$LC_LASTBG
    lc_bg wd 90 "drc_ant25_$T.log" ./drc.sh "$LIB" MCU_castalia_penta_pt_c ant25
    D2=$LC_LASTBG
    wd 120 "lvs_$T.log" env LVSLABELS=pvs/MCU_castalia_penta_pt_c.lvslabels ./lvs.sh "$LIB" MCU_castalia_penta_pt_c pvs/MCU_castalia_penta_pt_c_full.lvs.v "$SIGNOFF_LVS_INCLUDE" "$SIGNOFF_LVS_CTL"
    rc=$?
    note "H LVS rc=$rc ; $(grep -m1 -E 'LVS VERDICT' "lvs_$T.log" 2>/dev/null)"
    lc_run -- rm -f pvs/MCU_castalia_penta_pt_c_full.NEGCTRL.lvs.v
    lc_run -- python3 "$SM/cp5_lvs_negctrl.py" pvs/MCU_castalia_penta_pt_c_full.lvs.v pvs/MCU_castalia_penta_pt_c_full.NEGCTRL.lvs.v "$SIGNOFF_NEGCTRL_MODULE"
    wd 120 "lvs_negctrl_$T.log" env LVS_PUB_DIR=pvs/negctrl LVS_ALLOW_STALE_LABELS=1 LVSLABELS=pvs/MCU_castalia_penta_pt_c.lvslabels ./lvs.sh "$LIB" MCU_castalia_penta_pt_c pvs/MCU_castalia_penta_pt_c_full.NEGCTRL.lvs.v "$SIGNOFF_LVS_INCLUDE" "$SIGNOFF_LVS_CTL"
    [ -n "$D1$D2" ] && wait $D1 $D2
    lc_run -- env -u PYTHONHOME -u PYTHONPATH python3 "$INN/gen/ant25_baseline_gate.py" --antdrop "$INN/rpt/MCU_castalia_penta_pt_c.$CUT.verifyGeometry.signoff.rpt.antdrop" \
        --report "calibre/$LIB/MCU_castalia_penta_pt_c/results/ant25.rpt" --baseline "$(abspath "$ANT25_BASELINE")"
    local AG=$?
    for c in "${CHIPDRC_BASELINES[@]}"; do
        sfx=${c%%:*} base=${c#*:}
        lc_run -o "chipdrc_classes_$T$sfx.txt" -- python3 "$INN/gen/chipdrc_classes.py" --baseline "$(abspath "$base")" ${SRBOX:+--sealring "$SRBOX"} "calibre/$LIB/MCU_castalia_penta_pt_c/results/chipdrc.db"
    done
    sfx=${CHIPDRC_BASELINES[0]%%:*}
    chk grep -q "LVS VERDICT.*MATCH" "lvs_$T.log" -- "chip LVS not MATCH"
    chk eval '! grep -m1 "LVS VERDICT" "lvs_$T.log" | grep -q MISMATCH' -- "chip LVS MISMATCH"
    chk eval 'grep -m1 "LVS VERDICT" "lvs_negctrl_$T.log" 2>/dev/null | grep -q MISMATCH' -- "chip LVS negative control NOT caught"
    chk [ "$AG" = 0 ] -- "ant25 baseline gate rc=$AG"
    chk grep -q "UNCLASSIFIED=0 " "chipdrc_classes_$T$sfx.txt" -- "chipdrc: UNCLASSIFIED results (new classes)"
    lc_ledger "$P/pvs/MCU_castalia_penta_pt_c_full.lvs.v" "$P/pvs/MCU_castalia_penta_pt_c.lvslabels" "$P/lvs_$T.log" "$P/lvs_negctrl_$T.log" \
        "$P/calibre/$LIB/MCU_castalia_penta_pt_c/results/ant25.rpt" "$P/chipdrc_classes_$T$sfx.txt"
    [ $DRY = 1 ] || note "H signoff: $(grep -m1 'LVS VERDICT' "lvs_$T.log") ; negctrl $(grep -m1 'LVS VERDICT' "lvs_negctrl_$T.log") ; ant25 gate rc=$AG ; $(grep 'CHIPDRC REAL' "chipdrc_classes_$T$sfx.txt")"
    cd "$RUN_DIR" 2>/dev/null || cd /
}

stage_I() {
    local S=$RUN_DIR/sta_$CUT SRC=$BLK/dbs/MCU_castalia_penta_pt_c.$CUT.final.innovus.dat P T0
    chk [ -d "$SRC" ] -- "no final DB $SRC"
    lc_run -- mkdir -p "$S/run" "$S/out" "$S/run/queue"
    [ -d "$S/db.dat" ] || lc_run -- cp -a "$SRC" "$S/db.dat"
    lc_run -b -C "$S/run" -o "$S/sta.launch.out" -- "$STA_HARNESS" "$CUT" "$S/db.dat" "$S/run" "$S/out" 0
    P=$LC_BGPID
    if [ $DRY = 0 ]; then
        T0=$(date +%s)
        until grep -q "MAIN DONE" "$S/sta.launch.out" 2>/dev/null; do
            sleep 30
            kill -0 "$P" 2>/dev/null || die "STA died ($(tail -3 "$S/run/sta_$CUT.log" 2>/dev/null))"
            grep -qE "^FATAL|IMPSYT-669" "$S/run/sta_$CUT.log" 2>/dev/null && die "STA FATAL"
            [ $(( $(date +%s) - T0 )) -gt $(( STA_TIMEOUT_MIN * 60 )) ] && die "STA hard timeout $STA_TIMEOUT_MIN min"
        done
    fi
    lc_run -- cp "$REPO/tools/pnr/tile_boundary_followup.tcl" "$S/run/queue/01_tile_boundary.tcl"
    if [ $DRY = 0 ]; then
        T0=$(date +%s)
        until [ -s "$S/out/MCU_castalia_penta_pt_c.$CUT.tile_boundary.txt" ]; do
            sleep 15
            kill -0 "$P" 2>/dev/null || die "STA died in the follow-up"
            [ $(( $(date +%s) - T0 )) -gt 1800 ] && { touch "$S/run/queue/QUIT"; die "follow-up hard timeout"; }
        done
        sleep 5
    fi
    lc_run -- touch "$S/run/queue/QUIT"
    [ $DRY = 1 ] && return 0
    wait "$P"
    cat "$S/out/MCU_castalia_penta_pt_c.$CUT.summary.txt" "$S/out/MCU_castalia_penta_pt_c.$CUT.tile_boundary.txt"
    chk eval '! grep -qE "violating_endpoints +[1-9]" "$S/out/MCU_castalia_penta_pt_c.$CUT.summary.txt"' -- "STA harness: violating endpoints"
    lc_ledger "$S/out/MCU_castalia_penta_pt_c.$CUT.summary.txt" "$S/out/MCU_castalia_penta_pt_c.$CUT.tile_boundary.txt"
    note "I STA harness: $(grep -iE 'wns' "$S/out/MCU_castalia_penta_pt_c.$CUT.summary.txt" | tr -s ' ' | tr '\n' ';') (scratch DB copy $S/db.dat may be deleted)"
}

stage_J() {
    local NEW=$TAG OLD=$HARNESS_FROM X=$FLOW/xcelium/riscv_test S D TILE f n v
    S=$X/chip_$OLD D=$X/chip_$NEW TILE=$IC/hart_tile_pt/out.${TILE_TAG}_ref
    chk [ -s "$TILE/hart_tile_pt.xsim.v" ] -- "no $TILE/hart_tile_pt.xsim.v"
    if [ -e "$D" ] && [ $DRY = 0 ]; then
        note "J harness $D exists: reused (delete it to rebuild from chip_$OLD)"
    else
        chk [ -d "$S" ] -- "harness template $S missing"
        lc_run -- mkdir -p "$D/log"
        for f in $(cd "$S" && ls); do
            case "$f" in xcelium.d|log|gate_results_*|*.sdf|*.sdf.X|MCU_PENTA*.sdfcmd|xm*.log|cds.lib|hart_tile_pt.pnr_sim.v) continue ;; esac
            lc_run -- cp -a "$S/$f" "$D/"
        done
        lc_run -- cp -a "$S/cds.lib" "$D/"
        lc_run -- mv "$D/cell_list_$OLD.txt" "$D/cell_list_$NEW.txt"
        lc_run -- mv "$D/rows_$OLD.txt" "$D/rows_$NEW.txt"
        for f in $(cd "$D" 2>/dev/null && grep -l -E "$OLD|out\.${HARNESS_FROM_TILE}_ref|$HARNESS_FROM_FROZEN" * 2>/dev/null); do
            [ -f "$D/$f" ] || continue
            case "$f" in *.v|*.vhd|*.sv|*.rcf) continue ;; esac
            lc_run -- sed -i -e "s/sym_top_$OLD\b/sym_top_$NEW/g" -e "s/cell_list_$OLD\.txt/cell_list_$NEW.txt/g" -e "s/KEY=\${RUN_KEY:-${OLD}_/KEY=\${RUN_KEY:-${NEW}_/" \
                -e "s/rows_$OLD\.txt/rows_$NEW.txt/g" -e "s/out\.${HARNESS_FROM_TILE}_ref/out.${TILE_TAG}_ref/g" -e "s/$HARNESS_FROM_FROZEN/$FROZEN/g" "$D/$f"
        done
        lc_run -o "$D/hart_tile_pt.pnr_sim.v" -- sed -E -e 's/^module ClkGate_1 \(/module ClkGate_1__tile (/' -e 's/^module ClkGate \(/module ClkGate__tile (/' \
            -e 's/^(\s+)ClkGate_1 /\1ClkGate_1__tile /' -e 's/^(\s+)ClkGate /\1ClkGate__tile /' "$TILE/hart_tile_pt.xsim.v"
        if [ $DRY = 0 ]; then
            n=$(diff "$TILE/hart_tile_pt.xsim.v" "$D/hart_tile_pt.pnr_sim.v" | grep -c '^<' || true)
            chk [ "$n" -ge 2 ] -- "tile sim netlist de-collision touched $n line(s)"
        fi
        for v in setup_analysis_view hold_analysis_view; do
            lc_run -C "$IC/MCU_castalia_penta_pt" -- PENTA_SDF_BASE=MCU_castalia_penta_pt_c PENTA_SDF_DIR=../MCU_castalia_penta_pt_c ./gen_gate_sdfcmd_chip.sh "sym_top_$NEW" "../hart_tile_pt/out.${TILE_TAG}_ref" "$v" "$D"
            chk [ $? = 0 ] -- "gen_gate_sdfcmd_chip.sh $v failed"
        done
    fi
    lc_run -C "$D" -- ./run_b11.sh setup "$J_WORKERS" "rows_$NEW.txt" "$J_IMAGES"
    lc_run -C "$D" -- ./run_b11.sh hold "$J_WORKERS" "rows_$NEW.txt" "$J_IMAGES"
    [ $DRY = 1 ] && return 0
    for v in setup hold; do chk grep -q "ALL ROWS PASSED" "$D/log/suite_${NEW}_$v.log" -- "SDF gate $v: not all rows passed"; done
    lc_ledger "$D/gate_results_${NEW}_setup.txt" "$D/gate_results_${NEW}_hold.txt" "$D/log/suite_${NEW}_setup.log" "$D/log/suite_${NEW}_hold.log"
    note "J SDF gate: setup $(grep -E 'Passed:' "$D/log/suite_${NEW}_setup.log" | tail -1) / hold $(grep -E 'Passed:' "$D/log/suite_${NEW}_hold.log" | tail -1)"
}

# ====================================================================================================== driver
# The whole driver is one function, parsed before it runs: editing this file while a cut is in flight (bash reads a
# script incrementally) can no longer derail the running chain.
lc_main() {
    idx() { local i; for i in "${!LC_ORDER[@]}"; do [ "${LC_ORDER[$i]}" = "$1" ] && { echo "$i"; return; }; done; echo -1; }
    if [ $RESUME = 1 ]; then
        [ -s "$RUN_DIR/status.tsv" ] || { echo "launch_cut.sh: --resume but no $RUN_DIR/status.tsv"; exit 2; }
        for s in "${LC_ORDER[@]}"; do
            [ "$(awk -F'\t' -v s="$s" '$1 == s {v = $2} END {print v}' "$RUN_DIR/status.tsv")" = OK ] || { SKIP_TO=$s; break; }
        done
        echo "launch_cut.sh --resume: first stage without OK = ${SKIP_TO:-none}"
    fi
    selected() {
        local i
        i=$(idx "$1")
        [ -n "$SKIP_TO" ] && [ "$i" -lt "$(idx "$SKIP_TO")" ] && return 1
        [ -n "$STOP_AFTER" ] && [ "$i" -gt "$(idx "$STOP_AFTER")" ] && return 1
        [ -n "$ONLY" ] && [[ ",$ONLY," != *",$1,"* ]] && return 1
        return 0
    }
    run_stage() {               # run_stage X : one stage, output to RUN_DIR/stage_X.out, status + exit code on failure
        LC_CUR=$1
        if [ $DRY = 1 ]; then echo "--- stage $1: ${LC_DESC[$1]}" >&2; "stage_$1" >&2; return 0; fi
        disk_ok
        note "$1 ${LC_DESC[$1]} start"
        ( "stage_$1" ) > "$RUN_DIR/stage_$1.out" 2>&1
        local rc=$?
        if [ $rc != 0 ]; then
            [ "$(awk -F'\t' -v s="$1" '$1 == s {v = $2} END {print v}' "$RUN_DIR/status.tsv" 2>/dev/null)" = FAIL ] || lc_status "$1" FAIL
            note "$1 FAILED rc=$rc (see $RUN_DIR/stage_$1.out)"
            return $rc
        fi
        lc_status "$1" OK
        note "$1 OK"
    }

    TODO=()
    for s in "${LC_ORDER[@]}"; do selected "$s" && TODO+=("$s"); done
    [ ${#TODO[@]} -gt 0 ] || { echo "launch_cut.sh: no stage selected"; exit 2; }

    if [ $DRY = 1 ]; then
        LC_RAW=$(mktemp "${TMPDIR:-/tmp}/launch_cut.$TAG.XXXXXX")
        OUT=${LC_DRY_OUT:-${LC_RAW}.tsv}
        echo "=== launch_cut.sh --dry-run $TAG: conf $CONF, flow $FLOW, repo $REPO, run dir $RUN_DIR, stages ${TODO[*]}" >&2
        for s in "${TODO[@]}"; do run_stage "$s"; done
        python3 "$LC_HERE/cut_trace.py" canon "$LC_RAW" > "$OUT"
        [ -n "${LC_KEEP_RAW:-}" ] || rm -f "$LC_RAW"
        echo "=== resolved commands (stage, cwd, knob environment, argv, stdin md5): $OUT" >&2
        cat "$OUT"
        [ -z "$DIFFREF" ] && [ -s "$LC_HERE/cuts/$TAG.ref.tsv" ] && DIFFREF=$LC_HERE/cuts/$TAG.ref.tsv
        if [ $NODIFF = 0 ] && [ -n "$DIFFREF" ]; then
            echo "=== diff against $DIFFREF" >&2
            # the repo appears only as tools/pnr and FLOW_MIRROR_REPO (and may BE the flow tree, $HOME/vestarv)
            python3 "$LC_HERE/cut_trace.py" diff "$DIFFREF" "$OUT" --map-new "$RUN_DIR::<RUN>" \
                --map-new "FLOW_MIRROR_REPO=$REPO::FLOW_MIRROR_REPO=<REPO>" --map-new "$REPO/tools/pnr::<REPO>/tools/pnr" \
                --map-new "$FLOW::<FLOW>" --map-new "$HOME::<HOME>" --stages "$(IFS=,; echo "${TODO[*]}")"
            exit $?
        fi
        exit 0
    fi

    # ---- a real run
    bad=$(env | grep -E "$LC_KNOB_RE" | grep -v '^GENUS_HOME=' | cut -d= -f1 | tr '\n' ' ')
    if [ -n "$bad" ] && [ "${LC_ALLOW_ENV:-0}" != 1 ]; then
        echo "REFUSING: the calling shell exports flow knobs ($bad); every knob of a cut lives in $CONF."
        exit 3
    fi
    if [ "$CUT_PROTECTED" = 1 ]; then
        echo "REFUSING: $CONF is a cut of record (CUT_PROTECTED=1); its products are never re-written. Use --dry-run, or a new tag."
        exit 3
    fi
    # [fp23e 2026-12-05] stage H inputs that live outside the cut (baselines of earlier cuts) are checked before anything
    # runs: the 2026-12-04 disk cleanup pruned the fp19/fp20 chipdrc.db baselines and fp23e's first chain only failed at
    # the H class step, after G.  (A dry run still lists them; it never refuses.)
    if [[ " ${TODO[*]} " == *" H "* ]]; then
        for c in "${CHIPDRC_BASELINES[@]}" "-:$ANT25_BASELINE"; do
            f=$(abspath "${c#*:}")
            [ -s "$f" ] || { echo "REFUSING: stage H baseline $f is missing ($CONF CHIPDRC_BASELINES / ANT25_BASELINE)"; exit 3; }
        done
    fi
    # [fp23e 2026-12-05] the stage J image set (J_IMAGES, relative to the harness xcelium/riscv_test/chip_<tag>): ../kfm was a
    # link into a worktree the same cleanup removed, and fp23e's J died on "FATAL: ../kfm missing" after I.
    if [[ " ${TODO[*]} " == *" J "* ]]; then
        case "$J_IMAGES" in /*) f=$J_IMAGES ;; ../*) f=$FLOW/xcelium/riscv_test/${J_IMAGES#../} ;; *) f=$FLOW/xcelium/riscv_test/chip_$TAG/$J_IMAGES ;; esac
        [ -s "$f/.nharts" ] || { echo "REFUSING: stage J image set $J_IMAGES (= $f) is missing or has no .nharts ($CONF J_IMAGES)"; exit 3; }
        # the harness passes "<J_IMAGES>/xxxxrv32ui-p-<row>.rcf" as the 29-char TEST_FILE: J_IMAGES must be 6 chars (../xyz)
        [ ${#J_IMAGES} = 6 ] || { echo "REFUSING: stage J image set '$J_IMAGES' is not 6 characters (the harness TEST_FILE is 29)"; exit 3; }
    fi
    mkdir -p "$RUN_DIR" || exit 2
    set +u; source "$FLOW/cdspaths.sh" >/dev/null 2>&1; set -u
    {
        printf '# launch_cut.sh ledger -- %s\n' "$TAG"
        printf '# %s launcher md5 %s conf %s md5 %s repo %s HEAD %s flow %s\n' "$(date '+%F %T')" "$(md5of "$LC_SELF")" "$CONF" \
            "$(md5of "$CONF")" "$REPO" "$(git -C "$REPO" rev-parse --short HEAD)" "$FLOW"
    } >> "$RUN_DIR/ledger.tsv"
    note "=== launch_cut.sh $TAG: stages ${TODO[*]}$([ $FPLAN_PROBE = 1 ] && echo ' (FPLAN probe)') conf $CONF (md5 $(md5of "$CONF")) repo $REPO @ $(git -C "$REPO" rev-parse --short HEAD) run dir $RUN_DIR"
    cp -p "$CONF" "$RUN_DIR/$(basename "$CONF").$(date +%Y%m%d_%H%M%S)"

    i=0
    while [ $i -lt ${#TODO[@]} ]; do
        s=${TODO[$i]}
        if [[ " $LC_PAR_LEFT $LC_PAR_RIGHT " == *" $s "* ]]; then
            # the parallel block: every selected stage of the two chains, each chain in order, chains concurrently
            L=() Rt=()
            while [ $i -lt ${#TODO[@]} ] && [[ " $LC_PAR_LEFT $LC_PAR_RIGHT " == *" ${TODO[$i]} "* ]]; do
                if [[ " $LC_PAR_LEFT " == *" ${TODO[$i]} "* ]]; then L+=("${TODO[$i]}"); else Rt+=("${TODO[$i]}"); fi
                i=$((i + 1))
            done
            note "parallel: (${L[*]:-}) || (${Rt[*]:-})"
            ( for x in "${L[@]}"; do run_stage "$x" || exit $?; done ) &
            PL=$!
            ( for x in "${Rt[@]}"; do run_stage "$x" || exit $?; done ) &
            PR=$!
            wait $PL; rl=$?
            wait $PR; rr=$?
            [ $rl = 0 ] || { note "CHAIN STOPPED (${L[*]})"; exit $rl; }
            [ $rr = 0 ] || { note "CHAIN STOPPED (${Rt[*]})"; exit $rr; }
            continue
        fi
        run_stage "$s" || { note "CHAIN STOPPED at $s"; exit "${LC_EXIT[$s]}"; }
        i=$((i + 1))
    done
    note "=== launch_cut.sh $TAG: ${TODO[*]} COMPLETE"
    exit 0
}
lc_main "$@"; exit $?
