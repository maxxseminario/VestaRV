#!/bin/bash
# cut_trace.sh <stage> <raw-out> [NAME=VALUE...] <script> [args...] -- record (never run) the action commands of a hand-written cut
# script; see cut_trace_rc.sh.  The script is copied to a temp dir with: line 2 = `source cut_trace_rc.sh`,
# `cd "$(dirname "$0")"` -> cd <the original script's dir>, `( cd X && CMD ) > F 2>&1` -> `( cd X && CMD > $OLDPWD/F 2>&1 )`
# (recorded, never opened), any other compound redirection `) > file` -> `) >/dev/null`,
# `set -e` dropped (a skipped command returns 1), one-line polling loops (`until ...; do ...; done`) removed and
# `while kill -0 <pid>` watchdog loops disabled (the skipped kill does not end them).
# It runs with `env -i` and a PATH whose write-capable programs are shims (exit 97, logged to <raw-out>.shim).
set -u
[ $# -ge 3 ] || { echo "usage: cut_trace.sh <stage> <raw-out> [NAME=VALUE...] <script> [args...]"; exit 2; }
ST=$1 RAW=$2; shift 2
PASS=()
while [[ $1 =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do PASS+=("$1"); shift; done
SRC=$1; shift
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC_DIR=${CUT_TRACE_SCRIPT_DIR:-$(cd "$(dirname "$SRC")" && pwd)}   # where `cd "$(dirname "$0")"` goes (a moved copy)
T=$(mktemp -d "${TMPDIR:-/tmp}/cut_trace.XXXXXX")
mkdir -p "$T/shim"
for p in genus innovus innovus_exec timeout make python python3 cp mv rm mkdir rmdir ln touch tee xrun xmsim xmelab \
         xmvhdl xmvlog calibre pegasus pvs voltus tempus quantus qrc virtuoso strmin strmout rsync tar gzip chmod install \
         dd truncate patch git perl; do
    printf '#!/bin/sh\necho "SHIM BLOCKED: %s $*" >> "%s.shim"\nexit 97\n' "$p" "$RAW" > "$T/shim/$p"
    chmod +x "$T/shim/$p"
done
C="$T/$(basename "$SRC")"
printf '#!/bin/sh\nfor a in "$@"; do case "$a" in -i*|--in-place*) echo "SHIM BLOCKED: sed $*" >> "%s.shim"; exit 97;; esac; done\nexec /usr/bin/sed "$@"\n' "$RAW" > "$T/shim/sed"
chmod +x "$T/shim/sed"
{ head -1 "$SRC"; echo "source $HERE/cut_trace_rc.sh"; tail -n +2 "$SRC"; } \
  | /usr/bin/sed -E -e "s#cd \"\\\$\\(dirname \"\\\$0\"\\)\"#cd $SRC_DIR#" \
        -e 's#^\( *cd ([^ ]+) && (.*[^ ]) *\) *> *([^ ;&|]+) 2>&1#( cd \1 \&\& \2 > $OLDPWD/\3 2>\&1 )#' \
        -e 's#\) *> *[^ ;&|]+ 2>&1#) >/dev/null 2>\&1#g' \
        -e 's#^set -eu?$#set -u#' \
        -e 's#^([[:space:]]*)while kill -0 [^;]*; do#\1while false; do#' \
        -e 's#^(.*; *)?until .*; do .*; done$#\1: polling loop removed by cut_trace.sh#' > "$C"
( cd /tmp && env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" PATH="$T/shim:/usr/bin:/bin" LC_TRACE_OUT="$RAW" LC_STAGE="$ST" "${PASS[@]}" \
      /bin/bash "$C" "$@" ) < /dev/null
rc=$?
rm -rf "$T"
exit $rc
