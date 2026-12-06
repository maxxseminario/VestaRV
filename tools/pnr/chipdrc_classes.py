#!/usr/bin/env python3
"""gen/chipdrc_classes.py -- Y53.  The chipdrc result population, BY CLASS, read
out of the ASCII RVE database itself rather than out of a summary table.

Y51 found that the class table this campaign had been carrying mixed result
counts with unique-SITE counts and re-derived the remainder by hand.  This reads
`results/chipdrc.db` directly: every rulecheck, its result count, and every
result's own coordinates, then maps the rulechecks onto the campaign's C-a..C-g
classes and the deferred/waived registers.  The arithmetic closes from the
artefact, so a class cannot be stated as fixed while its rulecheck is non-zero.

  chipdrc_classes.py <chipdrc.db> [--baseline <other chipdrc.db>] [--coords]
  chipdrc_classes.py --selftest
"""
import os, re, sys, argparse

# the campaign's own classes, by rulecheck (reports/Y51, Y52, Y53; D83, D90-D107)
CLASS = [
    ('C-a+C-c  same-net metal space (weldable: C-a is VSS, C-c is clock)',
     ['M1.S.2', 'M1.S.2.1', 'M2.S.2', 'M2.S.2.1', 'M3.S.2', 'M3.S.2.1',
      'M5.S.2', 'M5.S.2.1', 'M6.S.2', 'M6.S.2.1']),
    ('C-b      M7 same-net weld residue (Y51 seam fixed point)',
     ['M7.S.2.1', 'M7.S.4', 'M7.S.2', 'M7.S.3']),
    ('C-d #1/2 single-cut block-pin riser via  -- WAIVED W-C-4 (D101)',
     ['VIA2.R.2__VIA2.R.3', 'VIA4.R.2__VIA4.R.3']),
    ('C-d #3   M2 0.010 um same-net gap  -- FIXED Y52-DRCPATCH (D90)',
     ['M2.S.1']),
    ('C-e      VIA2.R.6:M2 electrode taper -- OPEN, -min_cut reaches it NOT (D102)',
     ['VIA2.R.6:M2']),
    ('C-f      G.4:M4i PG riser notch -- FIXED Y53-RISER (D98)',
     ['G.4:M4i']),
    ('C-g      tile bias-pin landing -- FIXED Y52-HALOOBS/ANABIAS (D87/D89)',
     ['VIA5.R.4:M6']),
    ('W-C-3    PO.R.8 floating gate -- OPEN, clears with the real analog GDS',
     ['PO.R.8']),
]
DEFER = re.compile(r'\.DN\.|^DM\d+\.R\.1$|^DOD\.R\.1$|^DPO\.R\.1$|DENSITY|NET_AREA|DFM_RDBS')
ESD = re.compile(r'^ESD\.')


def parse_db(path):
    """-> [(rulecheck, nresults, [ (kind, idx, [(x,y)..]) .. ])] in microns"""
    L = open(path, errors='replace').read().split('\n')
    out = []
    i = 1
    while i < len(L) - 1:
        name = L[i].strip()
        m = re.match(r'^(\d+)\s+(\d+)\s+(\d+)\s', L[i + 1]) if i + 1 < len(L) else None
        if not (name and m):
            i += 1
            continue
        j = i + 2
        if j < len(L) and '{' in L[j]:
            while j < len(L) and L[j].strip() != '}':
                j += 1
            j += 1
        res = []
        while j < len(L):
            mm = re.match(r'^([ep])\s+(\d+)\s+(\d+)\s*$', L[j])
            if not mm:
                break
            n = int(mm.group(3))
            pts = []
            for k in range(1, n + 1):
                xy = L[j + k].split()
                if len(xy) >= 2:
                    pts.append((int(xy[0]) / 1000.0, int(xy[1]) / 1000.0))
            res.append((mm.group(1), int(mm.group(2)), pts))
            j += 1 + n
        out.append((name, int(m.group(1)), res))
        i = j
    return out


# [FP23F 2026-12-05] W-SR: the die seal ring (tools/pnr/sealring/sealring_build.py, generated from the TSMC N65
# Mz-top sample).  The Myshkin chipdrc deck is the 1P9M 6X1Z1U deck and checks the 8-metal ring against a 9-metal
# scheme (SR.R.4:M9 / SR.R.4:VIA8 / CSR.R.2 want an M9 ring) and against the sample's own SR.EN.1 / M8 corner
# geometry; the 1000 um sample flags the same rulechecks per unit length (scratch srdrc baseline).  Only a result
# lying WHOLLY inside the seal-ring band (outer box minus `band` per side) is counted here, and only when
# --sealring is given; anything else stays in its class or UNCLASSIFIED.
SEALBOX = None


def in_seal(pts):
    if SEALBOX is None or not pts:
        return False
    x0, y0, x1, y1, b, t = SEALBOX
    for (x, y) in pts:
        if not (x0 - 1e-6 <= x <= x1 + 1e-6 and y0 - 1e-6 <= y <= y1 + 1e-6):
            return False
        if x0 + b < x < x1 - b and y0 + b < y < y1 - b:
            # inside the band: still the ring's if it lies in a corner stress-relief triangle (CSR.R.1: legs `t` um
            # from the chip corner, the chip corner being the band's inner corner)
            dx = min(x - (x0 + b), (x1 - b) - x)
            dy = min(y - (y0 + b), (y1 - b) - y)
            if dx + dy > t + 1e-6:
                return False
    return True


def report(path, coords=False, base=None):
    rows = parse_db(path)
    byname = {n: (c, r) for (n, c, r) in rows}
    basen = {}
    if base:
        basen = {n: c for (n, c, _r) in parse_db(base)}
    tot = sum(c for (_n, c, _r) in rows)
    print('CHIPDRC %s -- %d rulecheck(s), %d result(s)' % (os.path.basename(path), len(rows), tot))
    seen = set()
    real = 0
    for (label, rules) in CLASS:
        n = 0
        parts = []
        for rl in rules:
            c = byname.get(rl, (0, []))[0]
            seen.add(rl)
            if c:
                b = basen.get(rl)
                parts.append('%s %d%s' % (rl, c, '' if b is None else ' (was %d)' % b))
                n += c
        if label.startswith('W-C-3'):
            print('  %-72s %4d   %s' % (label, n, ' , '.join(parts)))
            continue
        real += n
        print('  %-72s %4d   %s' % (label, n, ' , '.join(parts) or '--'))
        if coords and n:
            for rl in rules:
                for (k, idx, pts) in byname.get(rl, (0, []))[1]:
                    xs = [p[0] for p in pts]; ys = [p[1] for p in pts]
                    if xs:
                        print('        %-20s %s %d  x[%.3f,%.3f] y[%.3f,%.3f]'
                              % (rl, k, idx, min(xs), max(xs), min(ys), max(ys)))
    dn = esd = other = sr = 0
    onames = []
    for (n, c, _r) in rows:
        if n in seen:
            continue
        if SEALBOX is not None and c and not ESD.match(n) and not DEFER.search(n):
            k = sum(1 for (_k, _i, pts) in _r if in_seal(pts))
            if k:
                sr += k
                c -= k
                if not c:
                    continue
        if ESD.match(n):
            esd += c
        elif DEFER.search(n):
            dn += c
        else:
            other += c
            if c:
                onames.append('%s %d' % (n, c))
    print('  %-72s %4d' % ('DEFERRED density / dummy-fill (W-C-2a, W-C-2b)', dn))
    print('  %-72s %4d' % ('WAIVED  vendor pad ESD structures (W-C-1)', esd))
    if SEALBOX is not None:
        print('  %-72s %4d' % ('W-SR    seal ring (TSMC sample on the 9M deck), wholly inside the ring band', sr))
    print('  %-72s %4d   %s' % ('UNCLASSIFIED -- every one of these is a NEW class', other,
                                ' , '.join(onames) or '--'))
    print('### UNL RESULT ### : CHIPDRC REAL=%d DEFERRED=%d ESD=%d UNCLASSIFIED=%d TOTAL=%d'
          % (real, dn, esd, other, tot))
    return other


def selftest():
    n = [0]; f = []
    def ck(w, got, want):
        if got == want:
            print('  ok    %-58s %s' % (w, got)); n[0] += 1
        else:
            print('  FAIL  %-58s %s\n        want %s' % (w, got, want)); f.append(w)
    db = '/tmp/cdc_test.db'
    open(db, 'w').write(
        'TOPCELL 1000\n'
        'G.4:M4i\n2 2 6 x\n'
        'G.4:M4i { @ rule text\n}\n'
        'e 1 1\n817010 468210\ne 2 1\n817065 468115\n'
        'M5.S.2\n1 1 6 x\n'
        'M5.S.2 { @ rule\n}\n'
        'p 1 2\n481500 416835\n481920 416950\n'
        'M3.DN.1\n4 4 6 x\n'
        'M3.DN.1 { @ rule\n}\n'
        'p 1 1\n0 0\n'
        'ESD.23g\n7 7 6 x\n'
        'ESD.23g { @ rule\n}\n'
        'p 1 1\n0 0\n'
        'NEW.RULE.X\n3 3 6 x\n'
        'NEW.RULE.X { @ rule\n}\n'
        'p 1 1\n0 0\n')
    rows = parse_db(db)
    ck('five rulechecks parsed', len(rows), 5)
    d = {r[0]: r[1] for r in rows}
    ck('  G.4:M4i has 2 results', d.get('G.4:M4i'), 2)
    ck('  the two G.4 coordinates are read', len(rows[0][2]), 2)
    ck('  M3.DN.1 is a DEFERRED density rulecheck', bool(DEFER.search('M3.DN.1')), True)
    ck('  ESD.23g is the vendor pad class', bool(ESD.match('ESD.23g')), True)
    # the point of the whole file: an unknown rulecheck must NOT vanish
    ck('an UNKNOWN rulecheck is counted as UNCLASSIFIED, not dropped',
       report(db), 3)
    ck('  and M2.S.2.1 is in the same-net class', 'M2.S.2.1' in CLASS[0][1], True)
    ck('  G.4:M4i is class C-f', 'G.4:M4i' in CLASS[5][1], True)
    os.unlink(db)
    print('')
    print('### UNL RESULT ### : CHIPDRC CLASSES SELFTEST %d / %d' % (n[0], len(f)))
    return 1 if f else 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('db', nargs='?')
    ap.add_argument('--baseline')
    ap.add_argument('--coords', action='store_true')
    ap.add_argument('--selftest', action='store_true')
    ap.add_argument('--sealring', help='x0,y0,x1,y1,band[,corner] (um): classify results wholly inside the seal-ring band (or its CSR corner triangle, default 74) as W-SR')
    a = ap.parse_args()
    global SEALBOX
    if a.sealring:
        v = [float(x) for x in a.sealring.split(',')]
        SEALBOX = tuple(v + [74.0] * (6 - len(v)))
    if a.selftest:
        return selftest()
    if not a.db:
        sys.exit('usage: chipdrc_classes.py <chipdrc.db> [--baseline <db>] [--coords]')
    report(a.db, a.coords, a.baseline)
    return 0


if __name__ == '__main__':
    sys.exit(main())
