#!/bin/bash
# Runs simulation tests that must fail: TEST TEXT [TEST TEXT]...
# Each test must exit non-zero and print its text, so an unrelated failure does not count
set -uo pipefail

bad=0
while [ $# -ge 2 ]; do
    out="$("$1" 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ] && grep -qF -- "$2" <<< "$out"; then
        echo "ok: $1 fails with '$2'"
    else
        echo "FAIL: $1 exited $rc, expected a failure with '$2'"
        echo "$out" | tail -20
        bad=1
    fi
    shift 2
done
exit $bad
