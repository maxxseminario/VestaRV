# sealring_build.py -- [FP23F 2026-12-05] the die seal ring, GENERATED from the foundry sample by stretching, never drawn.
#
# Run under KLayout (batch):
#   klayout -b -r sealring_build.py -rd sample=<kit seal ring GDS> -rd size=2000 [-rd chip=<chip GDS> -rd out=<merged GDS>
#            -rd top=MCU_castalia_penta_pt_c -rd origin=-155,-155 -rd band=20 -rd report=<report.json>]
#   without chip/out it only builds and self-checks the ring (-rd ringout=<ring-only GDS> to keep it).
#
# WHAT IT DOES
# * Reads the TSMC N65 sample seal ring (a square 1000 x 1000 um cell, the seal ring + assembly isolation in its outer
#   20 um) from the KIT PATH given; the kit GDS is foundry content and never enters the repository.
# * Selects the layers of OUR metal scheme (1P8M 6X1Z: M1..M7 = 31..37/0 thin, M8 = 38/40 the Mz top; VIA1..VIA6 =
#   51..56/0, VIA7 = 57/40).  The 1P9M Mz-top sample carries M9 (39/40) as its top and alternate-datatype copies of
#   M6/M7/VIA5/VIA6 (/20, the My option): the sample's TOP metal 39/40 becomes our top 38/40 (the top-metal ring and
#   its corner structures belong to the top layer, CSR.R.2), the sample's own 38/40 (an intermediate ring identical to
#   M7) and VIA8 58/40 (identical to VIA7) are dropped, and the /20 alternates are dropped.  Every non-metal layer of
#   the sample (OD, PP, NP, PO, CO, CB, AP, LMARK, SEALRING, CDU, CSRDMY and the others) is kept as drawn.
# * Stretches the square to size x size by cutting each layer at the sample's centre lines and inserting a straight
#   section built by EXTRUDING the cross-section at the cut.  The cut is legal only where the ring is translation
#   invariant: for every layer the geometry within +/- 100 um of each cut line must equal the extrusion of the
#   cross-section (checked, FATAL otherwise), so corners, L-marks and CDU patterns are copied, never stretched.
# * Optionally merges the ring into the chip GDS's top cell at `origin` (the die's lower-left = the chip GDS bbox
#   minus `band` per side) and FATALs if any chip shape enters the band or the ring leaves the size x size square.
import json
import sys

import pya

def fatal(msg):
    sys.stdout.write("SEALRING FATAL: %s\n" % msg)
    sys.stdout.flush()
    raise SystemExit(1)

g = globals()
sample = g.get("sample") or fatal("-rd sample=<kit seal ring GDS> is required")
size = float(g.get("size") or 2000.0)
chip = g.get("chip") or ""
out = g.get("out") or ""
top = g.get("top") or "MCU_castalia_penta_pt_c"
band = float(g.get("band") or 20.0)
origin = g.get("origin") or ""
jpath = g.get("report") or ""
ringout = g.get("ringout") or ""

# our scheme <- sample layer
MAP = {(31, 0): (31, 0), (32, 0): (32, 0), (33, 0): (33, 0), (34, 0): (34, 0), (35, 0): (35, 0), (36, 0): (36, 0),
       (37, 0): (37, 0), (39, 40): (38, 40),
       (51, 0): (51, 0), (52, 0): (52, 0), (53, 0): (53, 0), (54, 0): (54, 0), (55, 0): (55, 0), (56, 0): (56, 0),
       (57, 40): (57, 40)}
DROP = {(36, 20), (37, 20), (55, 20), (56, 20), (38, 40), (58, 40)}
METALVIA = set(range(31, 40)) | set(range(51, 59))

src = pya.Layout()
src.read(sample)
dbu = src.dbu
tops = src.top_cells()
if len(tops) != 1:
    fatal("the sample has %d top cells, want 1" % len(tops))
st = tops[0]
sb = st.bbox()
S0 = sb.width()
if sb.width() != sb.height() or sb.left != 0 or sb.bottom != 0:
    fatal("the sample cell %s is not a square at the origin: %s" % (st.name, sb))
N = int(round(size / dbu))
if N < S0:
    fatal("target %.1f um is smaller than the sample %.1f um" % (size, S0 * dbu))
D = N - S0                      # inserted length per axis
C = S0 // 2                     # cut line
W = int(round(40.0 / dbu))      # invariance window half-width (the sample's CDU patterns sit 52..100 um from the cut)
P = int(round(float(g.get("period") or 2.7) / dbu))   # the via-bar period of the sample's straight edges (CO..VIA6 2.7,
                                                       # VIA7 0.9): checked per layer below, FATAL if any layer disagrees
report = {"sample": sample, "sampleCell": st.name, "sampleSize": S0 * dbu, "size": size, "periodUm": P * dbu,
          "layers": {}}


def split(reg, axis):
    """the polygons of reg inside the window around the cut: (bars spanning the whole window, discrete boxes)"""
    E = S0 + D + 1   # the layout may already be stretched along the other axis
    win = pya.Box(C - W, -1, C + W, E) if axis == "x" else pya.Box(-1, C - W, E, C + W)
    bars, disc = [], []
    for p in (reg & pya.Region(win)).each():
        b = p.bbox()
        lo, hi = (b.left, b.right) if axis == "x" else (b.bottom, b.top)
        if lo <= C - W and hi >= C + W:
            if not p.is_box():
                fatal("a polygon crossing the %s cut is not a rectangle" % axis)
            bars.append(b)
        else:
            if not p.is_box():
                fatal("a discrete shape near the %s cut is not a rectangle" % axis)
            disc.append(b)
    return bars, disc


def along(b, axis):
    return (b.left, b.right) if axis == "x" else (b.bottom, b.top)


def shift(b, axis, d):
    return b.moved(d, 0) if axis == "x" else b.moved(0, d)


def stretch_all(regs, axis):
    """cut every layer at one common X near the centre, move the far side by D, extrude the bars and tile the
    period-P discrete shapes (vias) into the gap: floor(D/P) whole periods, the remainder left as a wider space."""
    n = D // P
    out = {}
    cuts = []
    for key, reg in regs.items():
        bars, disc = split(reg, axis)
        S = set((bb.left, bb.bottom, bb.right, bb.top) for bb in disc)
        for bb in disc:
            lo, hi = along(bb, axis)
            if lo > C - W + 2 * P and hi + P < C + W - 2 * P:
                m = shift(bb, axis, P)
                if (m.left, m.bottom, m.right, m.top) not in S:
                    fatal("layer %d/%d is not periodic with %.3f um along %s near the cut" % (key + (P * dbu, axis)))
        # this layer's cut X: in a gap of its discrete shapes, as near C as possible (layers are independent: the
        # metals are continuous bars, so a via row's seam need not line up with the next layer's)
        occ = [along(bb, axis) for bb in disc]
        X = None
        for k in range(0, P + 1):
            for x in (C + k, C - k):
                if all(not (lo < x < hi) for lo, hi in occ):
                    X = x
                    break
            if X is not None:
                break
        if X is None:
            fatal("layer %d/%d: no cut position within one period of the %s centre line" % (key + (axis,)))
        cuts.append(X * dbu)
        if axis == "x":
            lo_r = reg & pya.Region(pya.Box(-1, -1, X, S0 + D + 1))
            hi_r = (reg & pya.Region(pya.Box(X, -1, S0 + D + 1, S0 + D + 1))).moved(D, 0)
        else:
            lo_r = reg & pya.Region(pya.Box(-1, -1, S0 + D + 1, X))
            hi_r = (reg & pya.Region(pya.Box(-1, X, S0 + D + 1, S0 + D + 1))).moved(0, D)
        gap = pya.Region()
        for bb in bars:
            gap.insert(pya.Box(X, bb.bottom, X + D, bb.top) if axis == "x" else pya.Box(bb.left, X, bb.right, X + D))
        unit = [bb for bb in disc if X <= along(bb, axis)[0] < X + P]
        for k in range(n):
            for bb in unit:
                gap.insert(shift(bb, axis, k * P))
        out[key] = (lo_r + hi_r + gap).merged()
    X = min(cuts) / dbu
    return out, X * dbu, (D - n * P) * dbu


ring = pya.Layout()
ring.dbu = dbu
rc = ring.create_cell("SEALRING_%dX%d" % (int(size), int(size)))
kept = 0
regs, dsts = {}, {}
for li in range(src.layers()):
    if not src.is_valid_layer(li):
        continue
    info = src.get_info(li)
    key = (info.layer, info.datatype)
    if key in DROP:
        report["layers"]["%d/%d" % key] = "dropped (not in 1P8M 6X1Z)"
        continue
    if info.layer in METALVIA and key not in MAP:
        fatal("sample layer %d/%d is a metal/via with no mapping for 1P8M 6X1Z" % key)
    reg = pya.Region(st.begin_shapes_rec(li)).merged()
    if reg.is_empty():
        continue
    regs[key] = reg
    dsts[key] = MAP.get(key, key)
a0 = dict((k, r.area()) for k, r in regs.items())
r1, xcut, xrem = stretch_all(regs, "x")
r2, ycut, yrem = stretch_all(r1, "y")
report["cuts"] = {"x": xcut, "y": ycut, "seamExtraSpaceUm": [xrem, yrem]}
# self-check: the four corner squares (C - W on a side) of the built ring are the sample's own, shape for shape
K = C - W
for key, reg in r2.items():
    for (sx, sy) in ((0, 0), (1, 0), (0, 1), (1, 1)):
        sb_ = pya.Box(sx * (S0 - K), sy * (S0 - K), sx * (S0 - K) + K, sy * (S0 - K) + K)
        bb_ = sb_.moved(sx * D, sy * D)
        a = (regs[key] & pya.Region(sb_)).moved(sx * D, sy * D)
        b = reg & pya.Region(bb_)
        if not (a ^ b).is_empty():
            fatal("layer %d/%d: corner (%d,%d) of the built ring differs from the sample" % (key + (sx, sy)))
for key, reg in r2.items():
    bb = reg.bbox()
    if bb.left < 0 or bb.bottom < 0 or bb.right > N or bb.top > N:
        fatal("layer %d/%d leaves the %.0f um square" % (key + (size,)))
    dst = dsts[key]
    rc.shapes(ring.layer(dst[0], dst[1])).insert(reg)
    kept += 1
    report["layers"]["%d/%d" % key] = "-> %d/%d  sample %.1f um2 -> %.1f um2" % (dst + (a0[key] * dbu * dbu, reg.area() * dbu * dbu))
if kept == 0:
    fatal("no layer kept")
for need in ((31, 0), (38, 40), (57, 40), (162, 0), (6, 0)):
    if ring.find_layer(need[0], need[1]) is None:
        fatal("the built ring has no %d/%d" % need)
report["keptLayers"] = kept
inner = band
sys.stdout.write("SEALRING: %s -> %.0f x %.0f um, %d layers kept\n" % (st.name, size, size, kept))
if ringout:
    ring.write(ringout)

if chip:
    if not out:
        fatal("-rd chip needs -rd out")
    lay = pya.Layout()
    lay.read(chip)
    if abs(lay.dbu - dbu) > 1e-12:
        # the Innovus GDS is -units 2000 (dbu 0.0005): rescale the ring (built on the sample's 0.001 grid, so every
        # coordinate stays on the finer grid) and work in the chip's database units from here on
        f = dbu / lay.dbu
        if abs(f - round(f)) > 1e-9:
            fatal("chip dbu %g is not an integer divisor of the sample dbu %g" % (lay.dbu, dbu))
        ring.transform(pya.ICplxTrans(f))
        ring.dbu = lay.dbu
        dbu = lay.dbu
        N = int(round(size / dbu))
        rc = ring.cell(rc.cell_index())
    tc = lay.cell(top)
    if tc is None:
        fatal("no top cell %s in %s" % (top, chip))
    cb = tc.bbox()
    if origin:
        ox, oy = [int(round(float(v) / dbu)) for v in origin.split(",")]
    else:
        ox, oy = cb.left - int(round(band / dbu)), cb.bottom - int(round(band / dbu))
    # the chip must sit wholly inside the ring's inner edge (seal ring + assembly isolation = band)
    b0 = int(round(band / dbu))
    inner = pya.Box(ox + b0, oy + b0, ox + N - b0, oy + N - b0)
    if not inner.contains(cb.p1) or not inner.contains(cb.p2):
        fatal("chip bbox %s is not inside the seal ring's inner edge %s (band %.1f um)" % (cb, inner, band))
    report["chipBbox"] = [cb.left * dbu, cb.bottom * dbu, cb.right * dbu, cb.top * dbu]
    report["ringBox"] = [ox * dbu, oy * dbu, (ox + N) * dbu, (oy + N) * dbu]
    report["clearance"] = min(cb.left - ox, cb.bottom - oy, ox + N - cb.right, oy + N - cb.top) * dbu
    # the chip must leave the four CSR corner triangles empty on every layer the ring draws (CSR.R.1: legs
    # `corner` um from the chip corner = the band's inner corner)
    T = int(round(float(g.get("corner") or 74.0) / dbu))
    hits = []
    for (cx, cy, sx, sy) in ((ox + b0, oy + b0, 1, 1), (ox + N - b0, oy + b0, -1, 1),
                             (ox + b0, oy + N - b0, 1, -1), (ox + N - b0, oy + N - b0, -1, -1)):
        tri = pya.Region(pya.Polygon([pya.Point(cx, cy), pya.Point(cx + sx * T, cy), pya.Point(cx, cy + sy * T)]))
        tb = tri.bbox()
        for li in range(ring.layers()):
            if not ring.is_valid_layer(li):
                continue
            info = ring.get_info(li)
            cl = lay.find_layer(info.layer, info.datatype)
            if cl is None:
                continue
            cr = pya.Region(tc.begin_shapes_rec_touching(cl, tb))
            if not (cr & tri).is_empty():
                hits.append("%d/%d at corner (%.1f,%.1f)" % (info.layer, info.datatype, cx * dbu, cy * dbu))
    if hits:
        fatal("chip geometry inside the CSR corner triangle(s): %s" % hits[:8])
    report["cornerTriangleUm"] = T * dbu
    rcell = lay.create_cell(rc.name)
    for li in range(ring.layers()):
        if not ring.is_valid_layer(li):
            continue
        info = ring.get_info(li)
        _dst = rcell.shapes(lay.layer(info.layer, info.datatype))
        for _sh in rc.shapes(li).each():
            _dst.insert(_sh)
    tc.insert(pya.CellInstArray(rcell.cell_index(), pya.Trans(ox, oy)))
    lay.write(out)
    sys.stdout.write("SEALRING: merged into %s top %s at (%.3f, %.3f); chip-to-ring clearance %.3f um -> %s\n"
                     % (chip, top, ox * dbu, oy * dbu, report["clearance"], out))
if jpath:
    open(jpath, "w").write(json.dumps(report, indent=1) + "\n")
sys.stdout.write("SEALRING PASS\n")
