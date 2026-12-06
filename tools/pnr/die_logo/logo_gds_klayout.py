# logo_gds_klayout.py -- KLayout 0.24 (pya, Python 2.7): legal 1 um bitmap runs -> hole-free logo
# GDS on the target layer, in die coordinates (splice at 0,0), plus the geometry checks.
# (Copied from the logo study's planet_die_klayout.py; `chip` is optional here.)
#
#   klayout -b -r logo_gds_klayout.py -rd runs=V_runs.txt -rd gds=V.gds -rd cell=NAME
#           -rd layer=L/D [-rd chip=chip.gds] -rd json=V_check.json
#           [-rd ox=UM -rd oy=UM]  (offset of the runs canvas origin in die um; default 0,0)
#           [-rd m8=L/D] [-rd forbid=L/D,L/D]  (forbid: layers that must have no shape over the logo)
#           [-rd wmin=UM -rd smin=UM]  (width and space limits to count against; default: the environment
#           variables LOGO_WMIN and LOGO_SMIN)
#
# Checks: angles (non-Manhattan / acute), min width and space (Euclidean), widest solid,
# written-vs-intended XOR, holes, vertices, overlap / spacing to every existing shape of the chip on
# the same layer, vias/openings under or over the logo, density per 200 um window.
# Trap (0.24): `Region +=` corrupts the heap -- always r = r + x.
import json as _json
import math
import os
import pya

U = 1000
MAXPTS = 4000
SPACING_UM = 20.0          # generic safe distance to any existing same-layer shape

def pl(s):
    a, b = s.split('/'); return int(a), int(b)

LAY = pl(layer)

def limit(name):
    v = globals().get(name) or os.environ.get('LOGO_' + name.upper())
    if not v: raise RuntimeError('no %s: give -rd %s=UM or set LOGO_%s' % (name, name, name.upper()))
    return int(round(float(v) * U))

LIM_W, LIM_S = limit('wmin'), limit('smin')

f = open(runs)
W, H = [int(v) for v in f.readline().split()]
reg = pya.Region()
for line in f:
    Y, x0, x1 = [int(v) for v in line.split()]
    reg.insert(pya.Box(x0 * U, (H - Y - 1) * U, x1 * U, (H - Y) * U))
OX = int(round(float(ox) * U)) if 'ox' in globals() and ox else 0
OY = int(round(float(oy) * U)) if 'oy' in globals() and oy else 0
if OX or OY: reg.move(OX, OY)
reg.min_coherence = True
reg.merge()


def seg_dist(e1, e2):
    def pd(p, e):
        ax, ay, bx, by = e.p1.x, e.p1.y, e.p2.x, e.p2.y
        dx, dy = bx - ax, by - ay
        L2 = dx * dx + dy * dy
        t = 0.0 if L2 == 0 else max(0.0, min(1.0, ((p.x - ax) * dx + (p.y - ay) * dy) / float(L2)))
        return math.hypot(p.x - ax - t * dx, p.y - ay - t * dy)
    return min(pd(e1.p1, e2), pd(e1.p2, e2), pd(e2.p1, e1), pd(e2.p2, e1))


def min_pairs(ep):
    m = None
    for p in ep.each():
        d = seg_dist(p.first, p.second)
        m = d if m is None else min(m, d)
    return m


res = {}
wv = min_pairs(reg.width_check(6000))
sv = min_pairs(reg.space_check(6000))
nv = min_pairs(reg.notch_check(6000))
res['min_width'] = round((wv if wv is not None else 6000) / U, 3)
res['min_space'] = round(min([v for v in (sv, nv) if v is not None] or [6000]) / U, 3)
res['n_width_lt_6'] = reg.width_check(6000).size()
res['n_space_lt_6'] = reg.space_check(6000).size() + reg.notch_check(6000).size()
res['n_width_lt_wmin'] = reg.width_check(LIM_W).size()
res['n_space_lt_smin'] = reg.space_check(LIM_S).size() + reg.notch_check(LIM_S).size()
# widest solid: largest erosion that leaves metal (x2)
lo, hi = 0, 40000
while hi - lo > 250:
    mid = (lo + hi) // 2
    if reg.sized(-mid).is_empty(): hi = mid
    else: lo = mid
res['solid_max'] = round(2.0 * hi / U, 1)
res['solid_gt_30'] = not reg.sized(-15000).is_empty()
res['metal_um2'] = round(reg.area() / 1e6, 1)
bb = reg.bbox()
res['bbox_um'] = [bb.left / U, bb.bottom / U, bb.right / U, bb.top / U]


def npts(p):
    n = p.num_points_hull()
    for h in range(p.holes()): n += p.num_points_hole(h)
    return n


def split(p):
    bb = p.bbox()
    if p.holes() > 0:
        hb = pya.Polygon(list(p.each_point_hole(0))).bbox()
        cut = hb.left + max(1, ((hb.right - hb.left) // U) // 2) * U
    else:
        cut = bb.left + ((bb.right - bb.left) // U // 2) * U
    r = pya.Region(p)
    out = []
    for half in (r & pya.Region(pya.Box(bb.left - U, bb.bottom - U, cut, bb.top + U)),
                 r & pya.Region(pya.Box(cut, bb.bottom - U, bb.right + U, bb.top + U))):
        h2 = pya.Region()
        for q in half.each(): h2.insert(q)
        h2.min_coherence = True
        h2.merge()
        out += [q for q in h2.each()]
    return out


out = []
stack = [p for p in reg.each()]
while stack:
    p = stack.pop()
    if p.holes() == 0 and npts(p) <= MAXPTS:
        out.append(p); continue
    stack.extend(split(p))
ly = pya.Layout(); ly.dbu = 0.001
top = ly.create_cell(cell)
li = ly.layer(pya.LayerInfo(LAY[0], LAY[1]))
for p in out: top.shapes(li).insert(p)
ly.write(gds)

# ---- verify the written file
l2 = pya.Layout(); l2.read(gds)
c2 = l2.top_cell()
layers_in_cell = []
for i in l2.layer_indices():
    inf = l2.get_info(i)
    if not c2.shapes(i).is_empty(): layers_in_cell.append('%d/%d' % (inf.layer, inf.datatype))
li2 = l2.find_layer(LAY[0], LAY[1])
holes = acute = nonman = offg = 0; maxp = 0; nsh = 0
rr = pya.Region()
for sh in c2.shapes(li2).each():
    nsh += 1
    p = sh.polygon
    rr.insert(p); holes += p.holes()
    pts = list(p.each_point_hull()); n = len(pts); maxp = max(maxp, n)
    for i in range(n):
        a, b, c = pts[i - 1], pts[i], pts[(i + 1) % n]
        if (a.x - b.x) * (c.x - b.x) + (a.y - b.y) * (c.y - b.y) > 0: acute += 1
        dx, dy = c.x - b.x, c.y - b.y
        if not (dx == 0 or dy == 0 or abs(dx) == abs(dy)): nonman += 1
        if b.x % 5 or b.y % 5: offg += 1
rr.merge()
res.update(dict(written_shapes=nsh, xor_area=(rr ^ reg).area(), holes=holes, acute_vertices=acute,
                non_manhattan_45=nonman, offgrid=offg, max_vertices=maxp, layers_in_cell=layers_in_cell))

# ---- against the chip (read-only copy); optional
HAVE_CHIP = 'chip' in globals() and bool(chip)
if HAVE_CHIP:
    ch = pya.Layout(); ch.read(chip)
    ct = ch.top_cell()
def chip_region(l):
    if not HAVE_CHIP: return pya.Region()
    i = ch.find_layer(l[0], l[1])
    r = pya.Region(ct.begin_shapes_rec(i)) if i is not None else pya.Region()
    if abs(ch.dbu - 0.001) > 1e-12: r.transform(pya.ICplxTrans(ch.dbu / 0.001))
    return r
ex = chip_region(LAY); ex.merge()
res['chip_same_layer_shapes'] = ex.size()
res['overlap_same_layer_um2'] = (reg & ex).area() / 1e6
res['within_%g_um_of_same_layer' % SPACING_UM] = (reg & ex.sized(int(SPACING_UM * U))).area() / 1e6
fb = {}
for s in (forbid.split(',') if 'forbid' in globals() and forbid else []):
    r2 = chip_region(pl(s))
    fb[s] = dict(chip_shapes=r2.size(), over_logo_um2=(r2 & reg.sized(int(SPACING_UM * U))).area() / 1e6)
res['forbidden_layers'] = fb
if 'm8' in globals() and m8:
    r8 = chip_region(pl(m8)); r8.merge()
    res['plan_overlap_with_M8_um2'] = (reg & r8).area() / 1e6
    res['plan_overlap_with_M8_frac_of_logo'] = round((reg & r8).area() / float(reg.area()), 4)

# ---- density per 200 um window over the core (logo only; chip had none on this layer)
core = pya.Box(OX, OY, OX + W * U, OY + H * U)
grid = []
for gy in range(int(math.ceil(H / 200.0)) - 1, -1, -1):
    row = []
    for gx in range(int(math.ceil(W / 200.0))):
        t = pya.Box(OX + gx * 200 * U, OY + gy * 200 * U, OX + min((gx + 1) * 200, W) * U, OY + min((gy + 1) * 200, H) * U)
        a = (reg & pya.Region(t)).area()
        exa = (ex & pya.Region(t)).area()
        row.append([round(100.0 * exa / t.area(), 1), round(100.0 * (a + exa) / t.area(), 1)])
    grid.append(row)
res['density_200um_before_after_pct'] = grid
flat = [c[1] for r in grid for c in r]
res['density_200um_after_max_pct'] = max(flat)
res['density_core_pct'] = round(100.0 * reg.area() / core.area(), 2)
open(json, 'w').write(_json.dumps(res, indent=1))
print(_json.dumps(dict((k, v) for k, v in res.items() if k != 'density_200um_before_after_pct')))
