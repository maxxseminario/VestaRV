# planet_lib.py -- shared geometry and rendering for the Castalia "planet" logo set (P_*).
#
# Concept (owner, 2026-12-05): a large central planet = hart 0 (the orchestrator), one
# elliptical orbital ring, four moons on the ring = harts 1-4, and the name CASTALIA.
#
# Everything is drawn in micrometres in a mark-local frame (origin = planet centre, x right,
# y DOWN), so the same drawing feeds the standalone render and the on-die mockup at the real
# die scale.  Every mark is single-colour "ink": what is drawn is RDL metal, what is cleared
# (cairo OPERATOR_CLEAR) is a gap in the metal.  Standalone = ink over black; on-die = ink
# over the signed-off fp23d Virtuoso render (read-only copy of a PNG/JPG, no design data).
#
# Python 3 + pycairo + PIL only (no numpy on this host).
import math, os
import cairo
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, '..', '..', '..', '..'))
OUT = os.path.abspath(os.path.join(HERE, '..'))           # latek/Figures/logo_explore
# Unlabelled Virtuoso render of the fp23d signoff GDS (die-trimmed), as used in the decks.
DIE_IMG = os.path.join(REPO, 'deck', 'figs_signoff', 'phys_gds_chip.jpg')

# fp23d die (DEF DIEAREA, um).  The render spans exactly this box (checked against the
# oscillator and biasgen placements, see notes).
DIE = (-155.0, -155.0, 1925.0, 1845.0)
# Analog keep-outs on top metal (macro box + 30 um), die coordinates, y up.
KEEPOUT = {
    'osc/POR/GlitchFilter cluster': (794 - 30, 776.5 - 30, 994 + 30, 900 + 30),
    'anatop_biasgen':               (672 - 30, 1509 - 30, 1097 + 30, 1658 + 30),
}
# Core column between the hart tiles (die x), and the open lower half used for the marks.
CORE_X = (400.0, 1370.0)
LOWER_BOX = (400.0, 0.0, 1370.0, 740.0)
LOWER_CENTRE = (885.0, 370.0)
# Hart logic centres of the four tiles (die um), read off the fp23d labelled figure frame.
HART_XY = {1: (171.6, 1046.0), 2: (1598.4, 1046.0), 3: (171.6, 646.0), 4: (1598.4, 646.0)}

GOLD = (0.906, 0.745, 0.361)
GOLD_RGB = (231, 190, 92)
BG_RGB = (0, 0, 0)

# ----------------------------------------------------------------------------- 3-D model
def _dot(a, b): return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
def _norm(a):
    n = math.sqrt(_dot(a, a)); return (a[0] / n, a[1] / n, a[2] / n)


class Saturn:
    """Orthographic view of a planet (radius R, axis = world z) and its ring plane z = 0.

    incl  : viewer elevation above the ring plane (deg); ring axis ratio b/a = sin(incl).
    tilt  : in-plane rotation of the whole system on the page (deg, +ve = clockwise).
    World: x right, y toward the viewer (horizontal), z up.  Screen: x right, y down.
    """
    def __init__(s, R, incl, tilt, light=(-0.55, 0.55, 0.62)):
        s.R = float(R); s.i = math.radians(incl); s.th = math.radians(tilt)
        s.V = (0.0, math.cos(s.i), math.sin(s.i))         # toward the viewer
        s.U = (0.0, -math.sin(s.i), math.cos(s.i))        # screen up
        s.L = _norm(light)                                # toward the light
        s.c, s.sn = math.cos(s.th), math.sin(s.th)

    def proj(s, p):
        x, y = p[0], -_dot(p, s.U)
        return (x * s.c - y * s.sn, x * s.sn + y * s.c)

    def unproj2(s, X, Y):                                 # screen -> pre-tilt screen
        return (X * s.c + Y * s.sn, -X * s.sn + Y * s.c)

    def depth(s, p): return _dot(p, s.V)
    def ring_pt(s, a, t, z=0.0): return (a * math.cos(t), a * math.sin(t), z)
    def b(s, a): return a * math.sin(s.i)


# ----------------------------------------------------------------------------- cairo helpers
def clear(ctx): ctx.set_operator(cairo.OPERATOR_CLEAR)
def ink(ctx):
    ctx.set_operator(cairo.OPERATOR_OVER); ctx.set_source_rgb(*GOLD)


def poly(ctx, pts, close=False):
    ctx.move_to(*pts[0])
    for p in pts[1:]: ctx.line_to(*p)
    if close: ctx.close_path()


def disc(ctx, x, y, r):
    ctx.new_sub_path(); ctx.arc(x, y, r, 0, 2 * math.pi)


def ring_runs(S, a, front, n=1440, z=0.0):
    """Screen polylines of the ring centre-line, split into the front (depth >= 0) or back half."""
    runs, cur = [], []
    pts = [S.ring_pt(a, 2 * math.pi * k / n, z) for k in range(n + 1)]
    for k, p in enumerate(pts):
        if (S.depth(p) >= 0) == front:
            if not cur and k > 0: cur.append(S.proj(pts[k - 1]))   # 1-sample overlap: no seam
            cur.append(S.proj(p))
        elif cur:
            cur.append(S.proj(p)); runs.append(cur); cur = []
    if cur: runs.append(cur)
    # join a run that wraps through t = 0
    if len(runs) > 1 and runs[0][0] == S.proj(pts[0]) and runs[-1][-1] == S.proj(pts[-1]):
        runs[0] = runs[-1] + runs[0][1:]; runs.pop()
    return runs


def stroke_ring(ctx, S, a, w, front, cap=cairo.LINE_CAP_BUTT):
    ctx.set_line_width(w); ctx.set_line_cap(cap); ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    for r in ring_runs(S, a, front):
        poly(ctx, r); ctx.stroke()


def latitude_lines(S, R, pitch, zmax_frac=0.97, n=360):
    """Visible (front-hemisphere) polylines of the latitude circles of a sphere of radius R.
    Returns a list of (z, [(x, y, p3), ...]) with screen x, y and the 3-D point."""
    out = []
    k0 = int(R * zmax_frac / pitch)
    for k in range(-k0, k0 + 1):
        z = k * pitch
        rho = math.sqrt(max(R * R - z * z, 0.0))
        cur = []
        for j in range(n + 1):
            t = 2 * math.pi * j / n
            p = (rho * math.cos(t), rho * math.sin(t), z)
            if S.depth(p) > 0:
                X, Y = S.proj(p); cur.append((X, Y, p))
            elif cur:
                out.append((z, cur)); cur = []
        if cur: out.append((z, cur))
    # merge a run that wraps through t = 0 (same z, last run ends at j = n)
    return out


def var_stroke(ctx, pts, widths):
    """Polyline with per-vertex width (round caps; overlapping segments make it smooth)."""
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    for (p, q, w0, w1) in zip(pts[:-1], pts[1:], widths[:-1], widths[1:]):
        w = 0.5 * (w0 + w1)
        if w <= 0.05: continue
        ctx.set_line_width(w); ctx.move_to(*p); ctx.line_to(*q); ctx.stroke()


def bead(ctx, x, y, r, bore, g=0.0, offset=(0.0, 0.0)):
    """Bored bead (the 'glass bead' of sets A/G/H): annulus, bore optionally offset (toward the
    light) so the rim swells on the shade side.  g > 0 clears a halo first."""
    if g > 0:
        clear(ctx); disc(ctx, x, y, r + g); ctx.fill()
    ink(ctx); disc(ctx, x, y, r); ctx.fill()
    if bore > 0:
        clear(ctx); disc(ctx, x + offset[0], y + offset[1], bore); ctx.fill()
    ink(ctx)


def font(ctx, family, bold=False, italic=False):
    ctx.select_font_face(family,
                         cairo.FONT_SLANT_ITALIC if italic else cairo.FONT_SLANT_NORMAL,
                         cairo.FONT_WEIGHT_BOLD if bold else cairo.FONT_WEIGHT_NORMAL)


def size_for_cap(ctx, cap_h):
    ctx.set_font_size(100.0)
    e = ctx.text_extents('H')
    sz = 100.0 * cap_h / e[3]
    ctx.set_font_size(sz)
    return sz


def text_tracked(ctx, s, family, cap_h, x, base_y, track_em=0.0, bold=False, italic=False,
                 align='center', fill=True):
    """Letter-spaced text; returns (x_left, x_right) of the ink.  Cap height in um."""
    font(ctx, family, bold, italic)
    sz = size_for_cap(ctx, cap_h)
    tr = track_em * sz
    adv = [ctx.text_extents(ch)[4] for ch in s]
    e0, e1 = ctx.text_extents(s[0]), ctx.text_extents(s[-1])
    ink_w = sum(adv[:-1]) + tr * (len(s) - 1) + e1[0] + e1[2] - e0[0]
    if align == 'center': x0 = x - ink_w / 2 - e0[0]
    elif align == 'left': x0 = x - e0[0]
    else: x0 = x - ink_w - e0[0]
    cx = x0
    for ch, a in zip(s, adv):
        ctx.move_to(cx, base_y); ctx.text_path(ch); cx += a + tr
    if fill: ctx.fill()
    return (x0 + e0[0], x0 + e0[0] + ink_w)


def text_on_circle(ctx, s, family, cap_h, r_base, centre_deg, track_em=0.0, bold=False,
                   outward=True):
    """Text on a circle about the origin.  centre_deg: 0 = top, clockwise.  outward=True reads
    along the top (letters stand on radius r_base, pointing out); False reads along the bottom."""
    font(ctx, family, bold)
    sz = size_for_cap(ctx, cap_h)
    tr = track_em * sz
    adv = [ctx.text_extents(ch)[4] for ch in s]
    total = sum(adv) + tr * (len(s) - 1)
    rr = r_base if outward else r_base + cap_h
    ang = math.radians(centre_deg) - (total / rr) / 2 * (1 if outward else -1)
    for ch, a in zip(s, adv):
        half = (a / rr) / 2 * (1 if outward else -1)
        th = ang + half
        ctx.save()
        if outward:
            ctx.rotate(th); ctx.move_to(-a / 2, -rr)
        else:
            ctx.rotate(th + math.pi); ctx.move_to(-a / 2, rr)
        ctx.text_path(ch); ctx.restore()
        ang += (a + tr) / rr * (1 if outward else -1)
    ctx.fill()


# ----------------------------------------------------------------------------- rendering
def ink_alpha(draw, W, H, setup):
    """Render draw(ctx) as an ink layer; returns a PIL 'L' coverage mask (W x H)."""
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, W, H)
    ctx = cairo.Context(surf)
    ctx.set_antialias(cairo.ANTIALIAS_GOOD)
    setup(ctx)
    ctx.push_group()
    ink(ctx)
    draw(ctx)
    ctx.pop_group_to_source(); ctx.set_operator(cairo.OPERATOR_OVER); ctx.paint()
    surf.flush()
    im = Image.frombuffer('RGBA', (W, H), bytes(surf.get_data()), 'raw', 'BGRA', 0, 1)
    return im.split()[3]


def gold_gradient(W, H, top=(242, 206, 112), bot=(200, 152, 62)):
    """Subtle vertical metallic gradient for the standalone art renders."""
    col = Image.new('RGB', (1, H))
    for y in range(H):
        f = y / max(H - 1, 1)
        col.putpixel((0, y), tuple(int(top[k] + (bot[k] - top[k]) * f) for k in range(3)))
    return col.resize((W, H))


def standalone(draw, bbox, path, W=1600, H=1200, margin=0.09, bar_um=100, under=None,
               base=None):
    """Standalone render on black.  bbox = (x0, y0, x1, y1) in mark um (y down).
    under(ctx) optionally draws a dim context layer (grey).  base = optional PIL RGB image
    (same W x H) used instead of plain black (the ray-traced variant)."""
    x0, y0, x1, y1 = bbox
    sc = min(W * (1 - 2 * margin) / (x1 - x0), H * (1 - 2 * margin) / (y1 - y0))
    def setup(ctx):
        ctx.translate(W / 2.0, H / 2.0); ctx.scale(sc, sc)
        ctx.translate(-(x0 + x1) / 2.0, -(y0 + y1) / 2.0)
    img = base.copy() if base is not None else Image.new('RGB', (W, H), BG_RGB)
    if under is not None:
        a = ink_alpha(under, W, H, setup)
        img.paste(Image.new('RGB', (W, H), (70, 70, 74)), mask=a)
    a = ink_alpha(draw, W, H, setup)
    img.paste(gold_gradient(W, H), mask=a)
    # scale bar, bottom right
    d = ImageDraw.Draw(img)
    L = bar_um * sc
    xr, yb = W - 40, H - 40
    d.rectangle([xr - L, yb - 4, xr, yb], fill=(120, 120, 120))
    f = ImageFont.truetype('/usr/share/fonts/truetype/DejaVuSans.ttf', 22)
    d.text((xr - L, yb - 34), '%d µm' % bar_um, font=f, fill=(120, 120, 120))
    img.save(path, optimize=True)
    return sc


def die_px(W, H):
    """um (die, y up) -> px of the die render."""
    sx = W / (DIE[2] - DIE[0]); sy = H / (DIE[3] - DIE[1])
    return (lambda X, Y: ((X - DIE[0]) * sx, (DIE[3] - Y) * sy)), sx, sy


def ondie(draw, centre, path, zoom_box=None, out_h=1100, mark_scale=1.0, show_keepout=False):
    """Composite the ink onto the fp23d die render.  centre = die um of the mark origin.
    Output = full die (left) + 1:1-ish zoom of zoom_box (right), palette-quantised PNG.
    Returns a dict of placement checks (ink inside keep-outs, ink bbox in die um)."""
    base = Image.open(DIE_IMG).convert('RGB')
    W, H = base.size
    P, sx, sy = die_px(W, H)
    cx, cy = P(*centre)
    def setup(ctx):
        ctx.translate(cx, cy); ctx.scale(sx * mark_scale, sy * mark_scale)
    a = ink_alpha(draw, W, H, setup)
    comp = base.copy()
    comp.paste(Image.new('RGB', (W, H), GOLD_RGB), mask=a)
    # checks
    chk = {}
    bb = a.point(lambda v: 255 if v > 64 else 0).getbbox()
    if bb:
        chk['ink_bbox_um'] = (round(bb[0] / sx + DIE[0]), round(DIE[3] - bb[3] / sy),
                              round(bb[2] / sx + DIE[0]), round(DIE[3] - bb[1] / sy))
    for k, (X0, Y0, X1, Y1) in KEEPOUT.items():
        p0 = P(X0, Y1); p1 = P(X1, Y0)
        sub = a.crop((int(p0[0]), int(p0[1]), int(p1[0]) + 1, int(p1[1]) + 1))
        chk['ink_in_' + k] = sub.point(lambda v: 255 if v > 64 else 0).getbbox() is not None
    if show_keepout:
        d = ImageDraw.Draw(comp)
        for (X0, Y0, X1, Y1) in KEEPOUT.values():
            p0 = P(X0, Y1); p1 = P(X1, Y0)
            _dashed_rect(d, p0, p1, (90, 220, 255))
    # assemble: full die + zoom
    full = comp.resize((int(W * out_h / H), out_h), Image.LANCZOS)
    panels = [full]
    if zoom_box is not None:
        X0, Y0, X1, Y1 = zoom_box
        p0 = P(X0, Y1); p1 = P(X1, Y0)
        z = comp.crop((int(p0[0]), int(p0[1]), int(p1[0]), int(p1[1])))
        zw = int(z.size[0] * out_h / z.size[1])
        panels.append(z.resize((zw, out_h), Image.LANCZOS))
    gap = 16
    out = Image.new('RGB', (sum(p.size[0] for p in panels) + gap * (len(panels) - 1), out_h),
                    (255, 255, 255))
    x = 0
    for p in panels:
        out.paste(p, (x, 0)); x += p.size[0] + gap
    if zoom_box is not None:   # outline the zoom area on the full view
        d = ImageDraw.Draw(out)
        f = out_h / H
        q0 = (p0[0] * f, p0[1] * f); q1 = (p1[0] * f, p1[1] * f)
        d.rectangle([q0, q1], outline=(255, 255, 255), width=2)
    out = out.quantize(colors=128, method=Image.MEDIANCUT, dither=Image.NONE)
    out.save(path, optimize=True)
    return chk


def _dashed_rect(d, p0, p1, col, dash=18):
    (x0, y0), (x1, y1) = p0, p1
    for (a, b) in [((x0, y0), (x1, y0)), ((x1, y0), (x1, y1)), ((x1, y1), (x0, y1)),
                   ((x0, y1), (x0, y0))]:
        L = math.hypot(b[0] - a[0], b[1] - a[1]); n = max(int(L / dash), 1)
        for k in range(0, n, 2):
            t0, t1 = k / n, min((k + 1) / n, 1.0)
            d.line([(a[0] + (b[0] - a[0]) * t0, a[1] + (b[1] - a[1]) * t0),
                    (a[0] + (b[0] - a[0]) * t1, a[1] + (b[1] - a[1]) * t1)], fill=col, width=5)
