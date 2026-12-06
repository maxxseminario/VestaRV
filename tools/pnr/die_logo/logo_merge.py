#!/usr/bin/env python3
"""logo_merge.py -- splice a die logo cell into a chip GDS at record level (no re-write of the chip's own records).

    python3 logo_merge.py --chip CHIP.gds --logo LOGO.gds --out OUT.gds [--top CELL] [--layermap FILE]
                          [--logo-layer AP] [--forbid AP,RV,CB,CB2] [--edge-keepout 160] [--keepin x0,y0,x1,y1]
                          [--center] [--json REPORT.json]

Layer names are resolved to GDS numbers through the layer map of the process (--layermap FILE or the environment
variable LAYERMAP, read at run time; no layer numbers live in this script).

What it does
  * Every record of CHIP.gds is copied byte for byte, except that ONE SREF (the logo cell, at the placement offset)
    is inserted just before the ENDSTR of the top cell, and the logo's structures are appended before ENDLIB.
  * The logo is rescaled to the chip's database unit (integer ratio only; the logo is written at 1 nm, the Innovus
    GDS is 0.5 nm) and its structures are renamed with the prefix LOGO_ if a name would collide.

Gates (exit 1, nothing written, when any fails)
  G1  the chip has no shape on any --forbid layer (default: the top aluminium layer, its via and the two passivation
      opening layers).  The logo is only placed on a die whose top aluminium is empty.
  G2  the logo holds BOUNDARY/BOX/PATH elements on --logo-layer (its drawing purpose) only (no text, no references to other cells, no other
      layer): it is a floating, unconnected mark.
  G3  the placed logo bbox lies inside the keep-in box: --keepin, or the chip top-cell bbox shrunk by --edge-keepout
      um on every side (default 160 = the 135 um pad ring + 25 um), so the art stays off the pad ring, the corner
      areas and any future pad opening.
  G4  the database-unit ratio is an integer.
--center moves the logo so that its bbox centre sits on the keep-in centre (rounded to 1 um); without it the logo is
placed at (0, 0) as drawn (the generator already draws it in die coordinates).
"""
import argparse, json, math, os, struct, sys

# ---------------------------------------------------------------- GDS records
HEADER, BGNLIB, LIBNAME, UNITS, ENDLIB, BGNSTR, STRNAME, ENDSTR = 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07
BOUNDARY, PATH, SREF, AREF, TEXT, LAYER, DATATYPE, WIDTH, XY, ENDEL = 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10, 0x11
SNAME, COLROW, NODE, STRANS, MAG, ANGLE, BOX = 0x12, 0x13, 0x15, 0x1A, 0x1B, 0x1C, 0x2D


def records(buf):
    """Yield (offset, rectype, datatype, payload) for every record."""
    i, n = 0, len(buf)
    while i + 4 <= n:
        ln, rt, dt = struct.unpack('>HBB', buf[i:i + 4])
        if ln < 4:
            break
        yield i, rt, dt, buf[i + 4:i + ln]
        i += ln
        if rt == ENDLIB:
            break


def rec(rt, dt, payload=b''):
    if len(payload) % 2:
        payload += b'\0'
    return struct.pack('>HBB', 4 + len(payload), rt, dt) + payload


def real8(b):
    """GDS excess-64 base-16 real."""
    sign = -1 if b[0] & 0x80 else 1
    exp = (b[0] & 0x7F) - 64
    mant = int.from_bytes(b[1:8], 'big') / float(1 << 56)
    return sign * mant * 16.0 ** exp


def ints32(p):
    return list(struct.unpack('>%di' % (len(p) // 4), p))


def name(p):
    return p.rstrip(b'\0').decode('ascii', 'replace')


# ---------------------------------------------------------------- library scan
class Lib:
    def __init__(self, path):
        self.path = path
        self.buf = open(path, 'rb').read()
        self.units = None
        self.structs = {}          # name -> dict(shapes=[(layer, bbox)], refs=[(sname, trans...)], end=offset)
        self.order = []
        self.endlib = None
        cur, el = None, None
        for off, rt, dt, p in records(self.buf):
            if rt == UNITS:
                self.units = (real8(p[0:8]), real8(p[8:16]))
            elif rt == BGNSTR:
                cur = dict(shapes=[], refs=[], begin=off, end=None, name=None)
            elif rt == STRNAME:
                cur['name'] = name(p)
            elif rt == ENDSTR:
                cur['end'] = off
                self.structs[cur['name']] = cur
                self.order.append(cur['name'])
                cur = None
            elif rt in (BOUNDARY, PATH, BOX, TEXT, NODE, SREF, AREF):
                el = dict(kind=rt, layer=None, dt=None, xy=None, sname=None, strans=0, mag=1.0, angle=0.0,
                          colrow=None, width=0)
            elif rt == LAYER and el is not None:
                el['layer'] = struct.unpack('>h', p[:2])[0]
            elif rt in (DATATYPE, 0x16, 0x2E) and el is not None:   # DATATYPE / TEXTTYPE / BOXTYPE
                el['dt'] = struct.unpack('>h', p[:2])[0]
            elif rt == WIDTH and el is not None:
                el['width'] = abs(struct.unpack('>i', p[:4])[0])
            elif rt == XY and el is not None:
                el['xy'] = ints32(p)
            elif rt == SNAME and el is not None:
                el['sname'] = name(p)
            elif rt == STRANS and el is not None:
                el['strans'] = struct.unpack('>H', p[:2])[0]
            elif rt == MAG and el is not None:
                el['mag'] = real8(p[:8])
            elif rt == ANGLE and el is not None:
                el['angle'] = real8(p[:8])
            elif rt == COLROW and el is not None:
                el['colrow'] = struct.unpack('>hh', p[:4])
            elif rt == ENDEL and el is not None:
                if el['kind'] in (SREF, AREF):
                    cur['refs'].append(el)
                elif el['xy']:
                    xs, ys = el['xy'][0::2], el['xy'][1::2]
                    w = el['width'] // 2
                    cur['shapes'].append((el['kind'], el['layer'], el['dt'],
                                          (min(xs) - w, min(ys) - w, max(xs) + w, max(ys) + w)))
                el = None
            elif rt == ENDLIB:
                self.endlib = off
        self._bb = {}

    def top_cells(self):
        used = set(r['sname'] for s in self.structs.values() for r in s['refs'])
        return [n for n in self.order if n not in used]

    @staticmethod
    def _xf(bb, r, ox, oy):
        """bbox of a child bbox under one reference placement (reflection about x, then rotation, mag, offset)."""
        if bb is None:
            return None
        pts = [(bb[0], bb[1]), (bb[0], bb[3]), (bb[2], bb[1]), (bb[2], bb[3])]
        a = math.radians(r['angle'])
        c, s = math.cos(a), math.sin(a)
        out = []
        for x, y in pts:
            if r['strans'] & 0x8000:
                y = -y
            x, y = x * r['mag'], y * r['mag']
            out.append((x * c - y * s + ox, x * s + y * c + oy))
        xs, ys = [p[0] for p in out], [p[1] for p in out]
        return (min(xs), min(ys), max(xs), max(ys))

    def bbox(self, sname, layers=None):
        """Hierarchical bbox (db units) of a structure, optionally restricted to a set of layers."""
        key = (sname, None if layers is None else tuple(sorted(layers)))
        if key in self._bb:
            return self._bb[key]
        self._bb[key] = None              # recursion guard
        s = self.structs.get(sname)
        acc = []
        if s:
            for kind, L, dt, b in s['shapes']:
                if kind in (TEXT, NODE):
                    continue
                if layers is None or L in layers:
                    acc.append(b)
            for r in s['refs']:
                cb = self.bbox(r['sname'], layers)
                if cb is None or not r['xy']:
                    continue
                if r['kind'] == SREF:
                    acc.append(self._xf(cb, r, r['xy'][0], r['xy'][1]))
                else:                       # AREF: origin, col end, row end
                    cols, rows = r['colrow']
                    x0, y0, xc, yc, xr, yr = r['xy'][:6]
                    for (i, j) in ((0, 0), (cols - 1, 0), (0, rows - 1), (cols - 1, rows - 1)):
                        ox = x0 + i * (xc - x0) / float(cols) + j * (xr - x0) / float(rows)
                        oy = y0 + i * (yc - y0) / float(cols) + j * (yr - y0) / float(rows)
                        acc.append(self._xf(cb, r, ox, oy))
        acc = [b for b in acc if b is not None]
        res = (min(b[0] for b in acc), min(b[1] for b in acc), max(b[2] for b in acc), max(b[3] for b in acc)) if acc else None
        self._bb[key] = res
        return res

    def layer_counts(self, top):
        """Shape count per GDS layer number, expanded through the hierarchy from `top` (references counted)."""
        memo = {}

        def go(n):
            if n in memo:
                return memo[n]
            memo[n] = {}
            s = self.structs.get(n)
            out = {}
            if s:
                for kind, L, dt, b in s['shapes']:
                    if kind in (TEXT, NODE):
                        continue
                    out[L] = out.get(L, 0) + 1
                for r in s['refs']:
                    mult = 1 if r['kind'] == SREF else r['colrow'][0] * r['colrow'][1]
                    for L, k in go(r['sname']).items():
                        out[L] = out.get(L, 0) + k * mult
            memo[n] = out
            return out
        return go(top)


def scale_struct(buf, f):
    """Re-emit one structure's records with coordinates (XY, WIDTH) multiplied by integer f."""
    out = bytearray()
    for off, rt, dt, p in records(buf):
        if rt == XY:
            p = struct.pack('>%di' % (len(p) // 4), *[v * f for v in ints32(p)])
        elif rt == WIDTH:
            p = struct.pack('>i', struct.unpack('>i', p[:4])[0] * f)
        out += rec(rt, dt, p)
    return bytes(out)


DEFAULT_LAYERMAP = os.environ.get('LAYERMAP', '')


def layermap(path):
    """name -> {purpose: (layer, datatype)} from a Virtuoso layer map (name purpose layer datatype)."""
    if not path:
        sys.exit('no layer map: give --layermap FILE or set LAYERMAP')
    m = {}
    for line in open(path, errors='replace'):
        f = line.split()
        if len(f) >= 4 and not f[0].startswith('#') and f[2].isdigit() and f[3].isdigit():
            m.setdefault(f[0], {}).setdefault(f[1], (int(f[2]), int(f[3])))
    return m


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--chip', required=True)
    ap.add_argument('--logo', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--top', default=None, help='chip top cell (default: the single top cell)')
    ap.add_argument('--layermap', default=DEFAULT_LAYERMAP)
    ap.add_argument('--logo-layer', default='AP', help='layer name; the logo may hold its drawing purpose only')
    ap.add_argument('--forbid', default='AP,RV,CB,CB2', help='layer names the chip must have no shape on (any purpose)')
    ap.add_argument('--edge-keepout', type=float, default=160.0, help='um inside the chip bbox (pad ring + margin)')
    ap.add_argument('--keepin', default=None, help='x0,y0,x1,y1 um (overrides --edge-keepout)')
    ap.add_argument('--center', action='store_true', help='centre the logo bbox on the keep-in box')
    ap.add_argument('--json', default=None)
    a = ap.parse_args()

    rep, fails = {}, []
    lm = layermap(a.layermap)
    for nm in [a.logo_layer] + a.forbid.split(','):
        if nm and nm not in lm:
            sys.exit('logo_merge: layer %s not in %s' % (nm, a.layermap))
    chip, logo = Lib(a.chip), Lib(a.logo)
    tops = chip.top_cells()
    top = a.top or (tops[0] if len(tops) == 1 else None)
    if top is None or top not in chip.structs:
        sys.exit('logo_merge: chip top cell ambiguous or missing (tops %s); pass --top' % tops)
    cdbu = chip.units[1] / 1e-6      # um per db unit
    ldbu = logo.units[1] / 1e-6
    ratio = ldbu / cdbu
    f = int(round(ratio))
    rep.update(chip=a.chip, logo=a.logo, top=top, chip_dbu_um=cdbu, logo_dbu_um=ldbu, scale=f)
    if abs(ratio - f) > 1e-9 or f < 1:
        fails.append('G4 dbu ratio %g is not a positive integer' % ratio)

    # G1 -- the chip's top aluminium / via / openings are empty
    lc = chip.layer_counts(top)
    forbid = [(nm, lm[nm].get('drawing', list(lm[nm].values())[0])[0]) for nm in a.forbid.split(',') if nm]
    rep['chip_forbidden_layer_shapes'] = dict((nm, lc.get(L, 0)) for nm, L in forbid)
    for nm, L in forbid:
        if lc.get(L, 0):
            fails.append('G1 chip already has %d shape(s) on %s' % (lc[L], nm))

    # G2 -- the logo is a floating single-layer mark
    if 'drawing' not in lm[a.logo_layer]:
        sys.exit('logo_merge: %s has no drawing purpose in %s' % (a.logo_layer, a.layermap))
    want = lm[a.logo_layer]['drawing']
    ltops = logo.top_cells()
    if len(ltops) != 1:
        fails.append('G2 logo has %d top cells %s' % (len(ltops), ltops))
    bad = []
    for n, s in logo.structs.items():
        if s['refs']:
            bad.append('%s: %d reference(s)' % (n, len(s['refs'])))
        for kind, L, dt, b in s['shapes']:
            if kind in (TEXT, NODE) or (L, dt) != want:
                bad.append('%s: element on %s/%s' % (n, L, dt))
                break
    if bad:
        fails.append('G2 logo is not a single-layer %s mark: %s' % (a.logo_layer, bad[:5]))
    lbb = logo.bbox(ltops[0]) if ltops else None
    lbb_um = [v * ldbu for v in lbb] if lbb else None
    rep['logo_cell'] = ltops[0] if ltops else None
    rep['logo_bbox_um'] = lbb_um
    rep['logo_shapes'] = sum(len(s['shapes']) for s in logo.structs.values())

    # G3 -- keep-in
    cbb = chip.bbox(top)
    cbb_um = [v * cdbu for v in cbb]
    rep['chip_bbox_um'] = cbb_um
    if a.keepin:
        ki = [float(v) for v in a.keepin.split(',')]
    else:
        e = a.edge_keepout
        ki = [cbb_um[0] + e, cbb_um[1] + e, cbb_um[2] - e, cbb_um[3] - e]
    rep['keepin_um'] = ki
    dx = dy = 0.0
    if a.center and lbb_um:
        def r1(v):      # 1 um, half toward zero (a mark already centred to the raster's 0.5 um stays put)
            v = round(v, 3)
            return math.copysign(math.floor(abs(v) + 0.5 - 1e-6), v) + 0.0
        dx = r1((ki[0] + ki[2]) / 2 - (lbb_um[0] + lbb_um[2]) / 2)
        dy = r1((ki[1] + ki[3]) / 2 - (lbb_um[1] + lbb_um[3]) / 2)
    rep['offset_um'] = [dx, dy]
    if lbb_um:
        pb = [lbb_um[0] + dx, lbb_um[1] + dy, lbb_um[2] + dx, lbb_um[3] + dy]
        rep['placed_bbox_um'] = pb
        rep['margin_to_keepin_um'] = [pb[0] - ki[0], pb[1] - ki[1], ki[2] - pb[2], ki[3] - pb[3]]
        rep['placed_centre_um'] = [(pb[0] + pb[2]) / 2, (pb[1] + pb[3]) / 2]
        rep['chip_centre_um'] = [(cbb_um[0] + cbb_um[2]) / 2, (cbb_um[1] + cbb_um[3]) / 2]
        if min(rep['margin_to_keepin_um']) < 0:
            fails.append('G3 placed logo bbox %s leaves the keep-in box %s' % (pb, ki))

    rep['gates'] = 'FAIL' if fails else 'PASS'
    rep['failures'] = fails
    if fails:
        if a.json:
            json.dump(rep, open(a.json, 'w'), indent=1)
        for x in fails:
            print('logo_merge: REFUSED --', x)
        sys.exit(1)

    # ---- splice
    ren = {}
    for n in logo.order:
        ren[n] = n if n not in chip.structs else 'LOGO_' + n
        if ren[n] in chip.structs:
            sys.exit('logo_merge: renamed logo cell %s still collides' % ren[n])
    lcell = ren[ltops[0]]
    sref = (rec(SREF, 0) + rec(SNAME, 6, lcell.encode('ascii')) +
            rec(XY, 3, struct.pack('>ii', int(round(dx / cdbu)), int(round(dy / cdbu)))) + rec(ENDEL, 0))
    logo_structs = bytearray()
    for n in logo.order:
        s = logo.structs[n]
        end = s['end'] + 4                                   # ENDSTR is 4 bytes
        body = bytearray()
        for off, rt, dt, p in records(logo.buf[s['begin']:end]):
            if rt == STRNAME:
                p = ren[n].encode('ascii')
            body += rec(rt, dt, p)
        logo_structs += scale_struct(bytes(body), f)
    tend = chip.structs[top]['end']
    out = chip.buf[:tend] + sref + chip.buf[tend:chip.endlib] + bytes(logo_structs) + chip.buf[chip.endlib:]
    open(a.out, 'wb').write(out)
    rep['out'] = a.out
    rep['logo_cell_in_chip'] = lcell
    rep['bytes_in_out'] = [len(chip.buf), len(out)]
    if a.json:
        json.dump(rep, open(a.json, 'w'), indent=1)
    print('logo_merge: PASS -- %s placed in %s at offset (%g, %g) um, bbox %s um, keep-in %s um, margins %s um -> %s'
          % (lcell, top, dx, dy, rep['placed_bbox_um'], ki, rep['margin_to_keepin_um'], a.out))


if __name__ == '__main__':
    main()
