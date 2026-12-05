#!/usr/bin/env python3
"""saif_merge.py -- [GLSACT 2026-12-05] back-to-back SAIF windows of one scope -> one SAIF, and a per-window ranking.

The tile EMIR gate's vector case (tile_emir_gate.tcl, TEMIR_ACTIVITY_FILE) reads ONE activity file.  A gate-level
simulation dumps its steady state as consecutive windows (xmsim `dumpsaif ... ; run W ; dumpsaif -end`, repeated), so
the same netlist scope is written N times with the same skeleton and different counts.

  saif_merge.py merge OUT.saif W0.saif W1.saif ...   sum every (T0 T1 TX TZ TB TC IG) and the DURATION: the average
                                                     activity over the union of the windows (they must not overlap)
  saif_merge.py rank W0.saif W1.saif ...             per window: duration, total toggle count TC over every entry,
                                                     and TC per microsecond -- a quick activity proxy (the gate's
                                                     power per window is the exact ranking)
  saif_merge.py scale OUT.saif IN.saif K             every TC (and IG) x K at the same DURATION: a synthetic
                                                     higher-activity file (negative control of the gate)

Merging refuses windows whose skeletons differ (different scope, netlist or dump options) or whose TIMESCALE
differs.  Python 3.6, no dependencies.  Files may be .gz.
"""
import gzip
import re
import sys

FIELD = re.compile(r"\((T0|T1|TX|TZ|TB|TC|IG) (\d+)\)")
DUR = re.compile(r"\(DURATION\s+(\d+)\)")
TSC = re.compile(r"\(TIMESCALE\s+([^)]*)\)")
DATE = re.compile(r'\(DATE "[^"]*"\)')


def read(path):
    op = gzip.open if path.endswith(".gz") else open
    with op(path, "rt") as f:
        return f.read()


def write(path, txt):
    op = gzip.open if path.endswith(".gz") else open
    with op(path, "wt") as f:
        f.write(txt)


def parse(txt, name="<saif>"):
    """-> (skeleton, values, duration, timescale).  skeleton = text with every count replaced by a placeholder."""
    m = DUR.search(txt)
    if not m:
        raise ValueError("%s: no (DURATION n)" % name)
    t = TSC.search(txt)
    if not t:
        raise ValueError("%s: no (TIMESCALE ...)" % name)
    vals = [int(v) for _, v in FIELD.findall(txt)]
    if not vals:
        raise ValueError("%s: no (T0/T1/TC ...) entries" % name)
    skel = FIELD.sub(lambda m: "(%s #)" % m.group(1), DATE.sub('(DATE "")', DUR.sub("(DURATION #)", txt)))
    return skel, vals, int(m.group(1)), t.group(1).strip()


def merge(texts, names=None):
    names = names or ["<w%d>" % i for i in range(len(texts))]
    if not texts:
        raise ValueError("no windows")
    s0, acc, dur, ts = parse(texts[0], names[0])
    acc = list(acc)
    for t, n in zip(texts[1:], names[1:]):
        s, v, d, tsc = parse(t, n)
        if tsc != ts:
            raise ValueError("%s: TIMESCALE %s differs from %s" % (n, tsc, ts))
        if s != s0 or len(v) != len(acc):
            raise ValueError("%s: skeleton differs from %s (another scope, netlist or dump option)" % (n, names[0]))
        acc = [a + b for a, b in zip(acc, v)]
        dur += d
    it = iter(acc)
    out = FIELD.sub(lambda m: "(%s %d)" % (m.group(1), next(it)), texts[0])
    out = DUR.sub(lambda m: m.group(0).replace(m.group(1), str(dur)), out, count=1)
    return out, dur


def toggles(txt):
    return sum(int(v) for k, v in FIELD.findall(txt) if k == "TC")


def scale(txt, k):
    """Every TC/IG x k (rounded), DURATION unchanged: k x the activity of every net."""
    return FIELD.sub(lambda m: "(%s %s)" % (m.group(1), m.group(2) if m.group(1) not in ("TC", "IG")
                                             else int(round(int(m.group(2)) * k))), txt)


def timescale_s(ts):
    m = re.match(r"(\d+)\s*(fs|ps|ns|us|ms|s)$", ts)
    if not m:
        raise ValueError("TIMESCALE '%s' not understood" % ts)
    return int(m.group(1)) * {"fs": 1e-15, "ps": 1e-12, "ns": 1e-9, "us": 1e-6, "ms": 1e-3, "s": 1.0}[m.group(2)]


def main(argv):
    if len(argv) < 2 or argv[1] not in ("merge", "rank", "scale"):
        print(__doc__)
        return 2
    if argv[1] == "merge":
        if len(argv) < 4:
            print("usage: saif_merge.py merge OUT W0 [W1 ...]")
            return 2
        texts = [read(p) for p in argv[3:]]
        out, dur = merge(texts, argv[3:])
        write(argv[2], out)
        ts = timescale_s(parse(out)[3])
        print("merged %d window(s) -> %s : DURATION %d (%.6g s), TC %d" % (len(texts), argv[2], dur, dur * ts, toggles(out)))
        return 0
    if argv[1] == "scale":
        if len(argv) != 5:
            print("usage: saif_merge.py scale OUT IN K")
            return 2
        out = scale(read(argv[3]), float(argv[4]))
        write(argv[2], out)
        print("scaled %s x %s -> %s : TC %d" % (argv[3], argv[4], argv[2], toggles(out)))
        return 0
    for p in argv[2:]:
        t = read(p)
        _, _, d, tsc = parse(t, p)
        sec = d * timescale_s(tsc)
        tc = toggles(t)
        print("%s duration_us %.3f TC %d TC_per_us %.1f" % (p, sec * 1e6, tc, tc / (sec * 1e6)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
