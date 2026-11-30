#!/usr/bin/env python3
"""Signoff half of the WQ27 degenerate-antenna rule (owner decision 2026-11-29).

The chip flow's WQ27 gate may DROP a signal-net antenna marker only if its box is degenerate and the in-tool
process-antenna check is clean on that net.  It writes every dropped marker to <verifyGeometry report>.antdrop.
The third condition, the foundry antenna deck at its baseline, can only be checked after streamOut.  This script
checks it: when the .antdrop file lists any marker, the deck's per-rulecheck result counts must equal the
baseline report's, otherwise the cut is not signed off.

The script parses only the generic Calibre summary line format
`RULECHECK <name> .... TOTAL Result Count = <n> (<m>)`.  It contains no rule names or technology data.

Usage: ant25_baseline_gate.py --antdrop F --report R --baseline B [--allow-missing-antdrop]
Exit:  0 pass, 1 fail, 2 usage or unreadable input.
"""

import argparse
import re
import sys

_RC = re.compile(r"^RULECHECK\s+(\S+)\s+\.*\s*TOTAL Result Count\s*=\s*(\d+)(?:\s*\((\d+)\))?")


def parse_counts(text):
    """Return {rulecheck: (count, flat_count)} for every rulecheck with a non-zero count."""
    out = {}
    for line in text.splitlines():
        m = _RC.match(line.strip())
        if not m:
            continue
        n = int(m.group(2))
        flat = int(m.group(3)) if m.group(3) is not None else n
        if n or flat:
            out[m.group(1)] = (n, flat)
    return out


def parse_antdrop(text):
    return [line.strip() for line in text.splitlines() if line.strip()]


def judge(dropped, counts, base):
    """Return (ok, lines)."""
    lines = []
    if not dropped:
        lines.append("no WQ27-dropped antenna marker: the baseline condition does not apply")
        return True, lines
    lines.append("%d WQ27-dropped antenna marker(s):" % len(dropped))
    lines.extend("  " + d for d in dropped)
    ok = True
    for rule in sorted(set(counts) | set(base)):
        have = counts.get(rule, (0, 0))
        want = base.get(rule, (0, 0))
        same = have == want
        ok = ok and same
        lines.append("  %-40s report %s  baseline %s  %s" % (rule, have, want, "same" if same else "DIFFERS"))
    if not counts and not base:
        lines.append("  (both reports have no rulecheck with results)")
    lines.append("PASS: the antenna deck is at its baseline" if ok else
                 "FAIL: the antenna deck is NOT at its baseline, so the dropped marker(s) may be real; the cut is not signed off")
    return ok, lines


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--antdrop", required=True)
    ap.add_argument("--report", required=True)
    ap.add_argument("--baseline", required=True)
    ap.add_argument("--allow-missing-antdrop", action="store_true",
                    help="treat a missing .antdrop file as empty (cuts older than the rule)")
    a = ap.parse_args(argv)
    try:
        with open(a.antdrop) as fh:
            dropped = parse_antdrop(fh.read())
    except OSError as e:
        if not a.allow_missing_antdrop:
            print("ant25_baseline_gate: cannot read %s (%s)" % (a.antdrop, e.strerror))
            return 2
        dropped = []
    try:
        with open(a.report) as fh:
            counts = parse_counts(fh.read())
        with open(a.baseline) as fh:
            base = parse_counts(fh.read())
    except OSError as e:
        print("ant25_baseline_gate: %s" % e)
        return 2
    ok, lines = judge(dropped, counts, base)
    print("\n".join(lines))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
