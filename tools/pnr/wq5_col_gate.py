#!/usr/bin/env python3
"""wq5_col_gate.py -- [FP23F 2026-12-05] WQ-DELTA 5 for the COLUMN arrangement, MEASURED.

WQ-DELTA 5 is the boot ROM's PG comb (0.8 um M4 bands on a 1.4 um pitch, R90) and the
M7 hazards its riser vias leave next to the PG mesh: M7.S.3 (< 0.5 um) and the wide-metal
M7.S.4 (< 1.5 um beside a >= 4.5 um wide shape).  The row-mode scorer (tcl/wq5_rom_comb.tcl)
models a VERTICAL M7 mesh and an x gap; in the column arrangement the vertical mesh is M8 and
M7 is horizontal, so that model is about the wrong axis and the flow suppresses its score.
Until fp23f the column chip was only ever cut at a core width with wall phase
W mod 50 = 20, and the ring generator refused any other phase for exactly this reason.

This gate replaces the prediction with a MEASUREMENT on the built PG: it reads the
floorplan_pg DEF the flow writes (special wires + every special via, its M7 enclosure
rebuilt from the DEF VIARULE parameters), keeps every M7 shape in the ROM window (ROM box
+/- 60 um, the same window as the row backstop), merges touching same-net shapes, and
reports every pair of distinct M7 shapes closer than the two rules.  It is axis-free, so a
core width of any wall phase is scored on what was built.

    wq5_col_gate.py <floorplan_pg.def> --inst mcu0/rom0 --size W H [--margin 60] [--budget 0]

--size is the ROM macro's LEF SIZE (pre-rotation); the caller reads it from the LEF.
Exit 0 PASS (hazards <= budget), 1 FAIL, 2 ERROR (unreadable / nothing measured).
"""
import argparse
import re
import sys

S3 = 0.5      # M7 minimum spacing (M7.S.3)
S4 = 1.5      # M7 wide-metal spacing (M7.S.4)
WIDE = 4.5    # a shape at least this wide triggers S4


def parse_def(path):
    txt = open(path).read()
    m = re.search(r"UNITS DISTANCE MICRONS (\d+)", txt)
    if not m:
        raise ValueError("no UNITS DISTANCE MICRONS")
    dbu = float(m.group(1))
    vias = {}
    vm = re.search(r"\nVIAS \d+ ;(.*?)\nEND VIAS", txt, re.S)
    if vm:
        for blk in re.split(r"\n\s*- ", vm.group(1))[1:]:
            name = blk.split()[0]
            g = dict()
            for key, n in (("CUTSIZE", 2), ("CUTSPACING", 2), ("ENCLOSURE", 4), ("ROWCOL", 2), ("OFFSET", 4)):
                mm = re.search(r"\+ %s((?:\s+-?\d+){%d})" % (key, n), blk)
                if mm:
                    g[key] = [int(v) for v in mm.group(1).split()]
            ml = re.search(r"\+ LAYERS (\S+) (\S+) (\S+)", blk)
            rects = []
            if ml and "CUTSIZE" in g and "ROWCOL" in g:
                bot, _cut, top = ml.groups()
                cx, cy = g["CUTSIZE"]
                sx, sy = g.get("CUTSPACING", [0, 0])
                rows, cols = g["ROWCOL"]
                ex = g.get("ENCLOSURE", [0, 0, 0, 0])
                off = g.get("OFFSET", [0, 0, 0, 0])
                ax = (cols * cx + (cols - 1) * sx) / 2.0
                ay = (rows * cy + (rows - 1) * sy) / 2.0
                for lay, (exx, eyy), (ox, oy) in ((bot, ex[0:2], off[0:2]), (top, ex[2:4], off[2:4])):
                    rects.append((lay, (-ax - exx + ox) / dbu, (-ay - eyy + oy) / dbu,
                                  (ax + exx + ox) / dbu, (ay + eyy + oy) / dbu))
            for mr in re.finditer(r"\+ RECT (\S+) \(\s*(-?\d+) (-?\d+)\s*\) \(\s*(-?\d+) (-?\d+)\s*\)", blk):
                lay, a, b, c, d = mr.groups()
                rects.append((lay, int(a) / dbu, int(b) / dbu, int(c) / dbu, int(d) / dbu))
            vias[name] = rects
    comps = {}
    cm = re.search(r"\nCOMPONENTS \d+ ;(.*?)\nEND COMPONENTS", txt, re.S)
    if cm:
        for mm in re.finditer(r"-\s+(\S+)\s+\S+.*?\+\s+(?:PLACED|FIXED)\s+\(\s*(-?\d+)\s+(-?\d+)\s*\)\s+(\S+)",
                              cm.group(1)):
            comps[mm.group(1)] = (int(mm.group(2)) / dbu, int(mm.group(3)) / dbu, mm.group(4))
    shapes = []      # (net, x0, y0, x1, y1)  M7 only
    unknown = set()
    sm = re.search(r"\nSPECIALNETS \d+ ;(.*?)\nEND SPECIALNETS", txt, re.S)
    if not sm:
        raise ValueError("no SPECIALNETS")
    net = None
    for stmt in sm.group(1).split(";"):
        mn = re.match(r"\s*-\s+(\S+)", stmt)
        if mn:
            net = mn.group(1)
        # DEF 5.8 special RECT / POLYGON shapes (add_shape welds, fills, padbus slabs)
        for mr in re.finditer(r"\+ RECT (M\d+) \(\s*(-?\d+) (-?\d+)\s*\) \(\s*(-?\d+) (-?\d+)\s*\)", stmt):
            if mr.group(1) == "M7":
                a, b, c, d = [int(v) / dbu for v in mr.groups()[1:]]
                shapes.append((net, min(a, c), min(b, d), max(a, c), max(b, d)))
        for mp in re.finditer(r"\+ POLYGON (M\d+)((?:\s*\(\s*-?\d+\s+-?\d+\s*\))+)", stmt):
            if mp.group(1) == "M7":
                xy = [(int(u) / dbu, int(v) / dbu) for u, v in re.findall(r"\(\s*(-?\d+)\s+(-?\d+)\s*\)", mp.group(2))]
                xs = [q[0] for q in xy]
                ys = [q[1] for q in xy]
                shapes.append((net, min(xs), min(ys), max(xs), max(ys)))     # bbox (conservative merge)
        stmt = re.sub(r"\+ (?:RECT|POLYGON) M\d+(?:\s*\(\s*-?\d+\s+-?\d+\s*\))+", " ", stmt)
        for seg in re.finditer(r"(?:ROUTED|NEW|FIXED|COVER)\s+(M\d+)\s+(\d+)(.*?)(?=(?:\s+NEW\s)|$)", stmt, re.S):
            lay, w, rest = seg.group(1), int(seg.group(2)) / dbu, seg.group(3)
            pts = re.findall(r"\(\s*(-?\d+|\*)\s+(-?\d+|\*)\s*(?:-?\d+)?\s*\)", rest)
            vname = None
            mv = re.search(r"\)\s+([A-Za-z_]\w*)\s*$", rest.strip())
            if mv and mv.group(1) not in ("SHAPE",):
                vname = mv.group(1)
            if not pts:
                continue
            x, y = pts[0]
            x0, y0 = int(x) / dbu, int(y) / dbu
            if vname and len(pts) == 1:
                if vname not in vias:
                    unknown.add(vname)
                    continue
                for (vl, a, b, c, d) in vias[vname]:
                    if vl == "M7":
                        shapes.append((net, x0 + a, y0 + b, x0 + c, y0 + d))
                continue
            if lay != "M7" or len(pts) < 2:
                continue
            px, py = x0, y0
            for (qx, qy) in pts[1:]:
                nx = px if qx == "*" else int(qx) / dbu
                ny = py if qy == "*" else int(qy) / dbu
                if abs(ny - py) < 1e-9:      # horizontal
                    shapes.append((net, min(px, nx), py - w / 2, max(px, nx), py + w / 2))
                else:
                    shapes.append((net, px - w / 2, min(py, ny), px + w / 2, max(py, ny)))
                px, py = nx, ny
    return comps, shapes, unknown


def rom_box(comps, inst, size):
    if inst not in comps:
        raise ValueError("instance %s not in COMPONENTS" % inst)
    x, y, o = comps[inst]
    w, h = size
    if o in ("N", "S", "FN", "FS"):
        return (x, y, x + w, y + h)
    return (x, y, x + h, y + w)


def components(rects):
    """union-find: same-net rects that overlap or touch form one shape"""
    n = len(rects)
    par = list(range(n))

    def f(i):
        while par[i] != i:
            par[i] = par[par[i]]
            i = par[i]
        return i
    order = sorted(range(n), key=lambda i: rects[i][1])
    for ii, i in enumerate(order):
        ni, a0, b0, a1, b1 = rects[i]
        for j in order[ii + 1:]:
            nj, c0, d0, c1, d1 = rects[j]
            if c0 > a1 + 1e-9:
                break
            if ni == nj and c0 <= a1 + 1e-9 and a0 <= c1 + 1e-9 and d0 <= b1 + 1e-9 and b0 <= d1 + 1e-9:
                par[f(i)] = f(j)
    return [f(i) for i in range(n)]


def hazards(rects):
    comp = components(rects)
    out = []
    order = sorted(range(len(rects)), key=lambda i: rects[i][1])
    for ii, i in enumerate(order):
        ni, a0, b0, a1, b1 = rects[i]
        for j in order[ii + 1:]:
            nj, c0, d0, c1, d1 = rects[j]
            if c0 > a1 + S4:
                break
            if comp[i] == comp[j]:
                continue
            dx = max(0.0, max(c0 - a1, a0 - c1))
            dy = max(0.0, max(d0 - b1, b0 - d1))
            if dx > 0 and dy > 0:
                gap = (dx * dx + dy * dy) ** 0.5
                prl = 0.0
            else:
                gap = dx + dy
                prl = (min(b1, d1) - max(b0, d0)) if dx > 0 else (min(a1, c1) - max(a0, c0))
            if gap <= 1e-9:
                if ni != nj:
                    out.append(("SHORT", ni, nj, gap, rects[i], rects[j]))
                continue
            wi = min(a1 - a0, b1 - b0)
            wj = min(c1 - c0, d1 - d0)
            if gap < S3 - 1e-9:
                out.append(("M7.S.3", ni, nj, gap, rects[i], rects[j]))
            elif gap < S4 - 1e-9 and max(wi, wj) >= WIDE - 1e-9 and prl > 1e-9:
                out.append(("M7.S.4", ni, nj, gap, rects[i], rects[j]))
    return out


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("def_path")
    ap.add_argument("--inst", default="mcu0/rom0")
    ap.add_argument("--size", nargs=2, type=float, required=True)
    ap.add_argument("--margin", type=float, default=60.0)
    ap.add_argument("--budget", type=int, default=0)
    a = ap.parse_args(argv)
    try:
        comps, shapes, unknown = parse_def(a.def_path)
        bx = rom_box(comps, a.inst, a.size)
    except (IOError, ValueError) as e:
        print("=== WQ5COL GATE ERROR: %s ===" % e)
        return 2
    x0, y0, x1, y1 = bx[0] - a.margin, bx[1] - a.margin, bx[2] + a.margin, bx[3] + a.margin
    win = [s for s in shapes if s[3] >= x0 and s[1] <= x1 and s[4] >= y0 and s[2] <= y1]
    print("WQ5COL: %s box [%.3f %.3f %.3f %.3f], window +/- %.0f um: %d M7 shapes (%d in the design), %d unknown via defs %s"
          % (a.inst, bx[0], bx[1], bx[2], bx[3], a.margin, len(win), len(shapes), len(unknown), sorted(unknown)[:5]))
    if not win:
        print("=== WQ5COL GATE ERROR: no M7 shape in the ROM window -- the query measured nothing ===")
        return 2
    hz = hazards(win)
    for k, ni, nj, g, r1, r2 in hz:
        print("WQ5COL hazard %s %s/%s gap %.3f  [%.3f %.3f %.3f %.3f] vs [%.3f %.3f %.3f %.3f]"
              % ((k, ni, nj, g) + tuple(r1[1:]) + tuple(r2[1:])))
    n = len(hz)
    if n > a.budget:
        print("=== WQ5COL GATE FAIL: %d M7 hazard(s) in the ROM window, budget %d ===" % (n, a.budget))
        return 1
    print("=== WQ5COL GATE PASS: %d M7 hazard(s) in the ROM window, budget %d ===" % (n, a.budget))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
