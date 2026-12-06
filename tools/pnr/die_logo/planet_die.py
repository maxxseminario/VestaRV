#!/usr/bin/env python3
# planet_die.py -- die-scale versions of the P1 (ringmark) and P4 (intaglio) planet logos for the
# Castalia fp23d die, drawn on the 1 um grid of the core window and legalised for the top
# aluminium (pad / redistribution) layer.  See notes/logo_planet_20261205.md, "Die scale".
#
#   python3 planet_die.py --work DIR [--only D1,D4N]
#
# Writes per variant into DIR: <V>_bitmap.png (1 px = 1 um, core window, white = metal) and
# <V>_runs.txt (metal runs for planet_die_klayout.py), and into logo_explore/: the standalone,
# the on-die mockup (full die + 1 um/px zoom) and P_diescale_contact_sheet.png.
# No numpy on this host: morphology is PIL ImageChops on shifted copies.
import argparse, json, math, os, sys
from multiprocessing import Pool
import cairo
from PIL import Image, ImageChops, ImageDraw, ImageFont
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import planet_lib as PL
from planet_lib import (Saturn, clear, ink, disc, poly, stroke_ring, latitude_lines, var_stroke,
                        text_tracked, font, size_for_cap)

D = math.radians

# ------------------------------------------------------------------ die facts (fp23d GDS, um)
CORE = (0.0, 0.0, 1770.0, 1690.0)      # pad-ring inner edges x 0 / 1770, y 0.16 / 1689.84
CW, CH = 1770, 1690                    # canvas = core window, 1 px = 1 um
KEEPIN_M = 25.0                        # art stays >= 25 um inside the pad-ring inner edge
KEEPIN = (KEEPIN_M, KEEPIN_M, CW - KEEPIN_M, CH - KEEPIN_M)

# ------------------------------------------------------------------ design rules (generic, um)
WMIN = 6          # drawn min width  (disc opening)
SMIN = 6          # drawn min space  (disc closing)
WMAX = 28         # screen solids wider than this (2 um margin under the 30 um target)
SCREEN_PITCH, SCREEN_GAP, SCREEN_RIM = 16, 7, 8


# ================================================================== drawing (mark-local um, y down)
def screen_fill(ctx, clip_fn, bbox, pitch=16.0, w=8.0, angle=0.0):
    """Line screen inside the path built by clip_fn: lines of width w every pitch."""
    ctx.save(); clip_fn(ctx); ctx.clip()
    x0, y0, x1, y1 = bbox
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    L = math.hypot(x1 - x0, y1 - y0)
    ca, sa = math.cos(D(angle)), math.sin(D(angle))
    ctx.set_line_width(w); ctx.set_line_cap(cairo.LINE_CAP_BUTT)
    n = int(L / pitch) + 2
    for k in range(-n, n + 1):
        o = k * pitch
        px_, py_ = cx - sa * o, cy + ca * o
        ctx.move_to(px_ - ca * L, py_ - sa * L); ctx.line_to(px_ + ca * L, py_ + sa * L)
    ctx.stroke(); ctx.restore()


def bead_die(ctx, x, y, r, G, rim=16.0, bore_frac=0.36, off=(0.0, 0.0)):
    """P1 bored bead at die scale: rim + line-screen body + bore (no solid wider than 30 um)."""
    clear(ctx); disc(ctx, x, y, r + G); ctx.fill(); ink(ctx)
    ctx.set_line_width(rim); ctx.new_sub_path(); ctx.arc(x, y, r - rim / 2, 0, 2 * math.pi); ctx.stroke()
    screen_fill(ctx, lambda c: disc(c, x, y, r - rim + 1), (x - r, y - r, x + r, y + r), 16, 8, 0)
    rb = bore_frac * r
    bx, by = x + off[0] * r, y + off[1] * r
    clear(ctx); disc(ctx, bx, by, rb + 7); ctx.fill(); ink(ctx)
    ctx.set_line_width(8); ctx.new_sub_path(); ctx.arc(bx, by, rb, 0, 2 * math.pi); ctx.stroke()


def lat_planet(ctx, S, R, pitch, wfun, clip_r, rim_w=0):
    if rim_w:
        ctx.set_line_width(rim_w); ctx.new_sub_path(); ctx.arc(0, 0, R - rim_w / 2, 0, 2 * math.pi)
        ctx.stroke()
    ctx.save(); disc(ctx, 0, 0, clip_r); ctx.clip()
    for z, run in latitude_lines(S, R, pitch, n=1440):
        pts = [(x, y) for x, y, p in run]
        var_stroke(ctx, pts, [wfun(p) for x, y, p in run])
    ctx.restore()


def ringed(ctx, S, A, W, G, moons, planet_fn, moon_fn):
    """Same ink order as make_planet.saturn_flat."""
    R = S.R
    ink(ctx); stroke_ring(ctx, S, A, W, front=False)
    fr, bk = [], []
    for m in moons:
        (fr if S.depth(S.ring_pt(A, D(m[0]))) >= 0 else bk).append(m)
    for m in bk:
        x, y = S.proj(S.ring_pt(A, D(m[0]))); moon_fn(ctx, x, y, m[1], m[0])
    clear(ctx); disc(ctx, 0, 0, R + G); ctx.fill(); ink(ctx)
    planet_fn(ctx)
    ctx.save(); disc(ctx, 0, 0, R + G); ctx.clip()
    clear(ctx); stroke_ring(ctx, S, A, W + 2 * G, front=True)
    ctx.restore(); ink(ctx)
    stroke_ring(ctx, S, A, W, front=True)
    for m in fr:
        x, y = S.proj(S.ring_pt(A, D(m[0]))); moon_fn(ctx, x, y, m[1], m[0])


def light2d(S):
    x, y = S.proj(S.L); n = math.hypot(x, y) or 1.0
    return (x / n, y / n)


def lambert(S, p, R):
    return max(0.0, (p[0] * S.L[0] + p[1] * S.L[1] + p[2] * S.L[2]) / R)


def engraved_text(ctx, s, family, cap, x, base_y, track_em, bold, outline=7.0, pitch=15.0, w=8.0):
    """Intaglio caps: glyph outline (inner half of a 2*outline stroke) + horizontal line screen."""
    font(ctx, family, bold)
    ctx.new_path()
    text_tracked(ctx, s, family, cap, x, base_y, track_em=track_em, bold=bold, fill=False)
    path = ctx.copy_path()
    x0, y0, x1, y1 = ctx.path_extents()
    ctx.new_path()
    def clipper(c): c.append_path(path)
    screen_fill(ctx, clipper, (x0, y0, x1, y1), pitch, w, 0)
    ctx.save(); ctx.append_path(path); ctx.clip()
    ctx.append_path(path); ctx.set_line_width(2 * outline); ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    ctx.stroke(); ctx.restore()


# ------------------------------------------------------------------ D1 / D1N: P1 ringmark
def draw_D1(ctx, k, big=False):
    S = Saturn(150 * k, 16, -12)
    A, W, G = 330 * k, 22.0, 15.0
    def planet(ctx):
        lat_planet(ctx, S, S.R, 21 * k, lambda p: 12.0, S.R - 22 - 15, rim_w=22)
    def moon(ctx, x, y, r, t): bead_die(ctx, x, y, r, G)
    ringed(ctx, S, A, W, G, [(200, 30 * k), (340, 30 * k), (35, 30 * k), (145, 30 * k)], planet, moon)
    if big:
        text_tracked(ctx, 'CASTALIA', 'Raleway', 84 * k, 0, 290 * k, track_em=0.20)
    else:
        text_tracked(ctx, 'CASTALIA', 'Raleway', 44 * k, 0, 252 * k, track_em=0.42)


# ------------------------------------------------------------------ D4 / D4N: P4 intaglio
def _p4_shadow(S, p, k):
    if S.L[2] > 0 and p[2] < 0:
        t2 = -p[2] / S.L[2]
        rq = math.hypot(p[0] + t2 * S.L[0], p[1] + t2 * S.L[1])
        if 300 * k < rq < 322 * k: return 0.15
    return 1.0


def draw_D4(ctx, k, big=False):
    S, G = Saturn(160 * k, 14, -8), 15.0
    lx, ly = light2d(S)
    AR, RW = 311 * k, 22.0
    def wl(p):
        l = (0.08 + 0.92 * lambert(S, p, S.R)) * _p4_shadow(S, p, k)
        return 0.0 if l < 0.10 else 6.0 + 9.0 * min(1.0, l)
    def moon(ctx, x, y, r):
        clear(ctx); disc(ctx, x, y, r + G); ctx.fill(); ink(ctx)
        for rr in (r - 7, r - 7 - 22, r - 7 - 44):
            if rr < 10: continue
            pts, ws = [], []
            for j in range(241):
                a = 2 * math.pi * j / 240
                pts.append((x + rr * math.cos(a), y + rr * math.sin(a)))
                ws.append(6.0 + 8.0 * max(0.0, math.cos(a) * lx + math.sin(a) * ly))
            var_stroke(ctx, pts, ws)
        disc(ctx, x + 0.3 * r * lx, y + 0.3 * r * ly, 10); ctx.fill()
    ink(ctx); stroke_ring(ctx, S, AR, RW, front=False)
    moons = [(30, 30 * k), (150, 30 * k), (205, 24 * k), (335, 24 * k)]
    def on(t): return S.proj(S.ring_pt(AR, D(t)))
    for t, r in moons:
        if S.depth(S.ring_pt(AR, D(t))) < 0: moon(ctx, *on(t), r)
    clear(ctx); disc(ctx, 0, 0, S.R + G); ctx.fill(); ink(ctx)
    lat_planet(ctx, S, S.R, 13 * k, wl, S.R)
    ctx.save(); disc(ctx, 0, 0, S.R + G); ctx.clip(); clear(ctx)
    stroke_ring(ctx, S, AR, RW + 2 * G, front=True); ctx.restore(); ink(ctx)
    stroke_ring(ctx, S, AR, RW, front=True)
    for t, r in moons:
        if S.depth(S.ring_pt(AR, D(t))) >= 0: moon(ctx, *on(t), r)
    # title panel
    cap = (96 if big else 46) * k
    y_top = 228 * k
    if big:
        y_base = y_top + 34 + cap
        y_bot = y_base + 34
        track = 0.08
    else:
        y_base, y_bot, track = 302 * k, 330 * k, 0.34
    if big:
        ctx.new_path()
        tx0, tx1 = text_tracked(ctx, 'CASTALIA', 'Caladea', cap, 0, y_base, track_em=track,
                                bold=True, fill=False)
        ctx.new_path()
        engraved_text(ctx, 'CASTALIA', 'Caladea', cap, 0, y_base, track, True)
    else:
        tx0, tx1 = text_tracked(ctx, 'CASTALIA', 'Caladea', cap, 0, y_base, track_em=track, bold=True)
    half = 19 if not big else int(tx1 / (14 * k))
    for yy in (y_top, y_bot):
        for j in range(-half, half + 1):
            disc(ctx, j * 14 * k, yy, (3.5 if j % 4 else 5.0) * k); ctx.fill()
    rr = 36 * k * (1.25 if big else 1.0)
    rx = max(318 * k, tx1 + 40 + rr) if big else 318 * k
    for sx in ((-1, 1) if not big else ()):     # large name: the title takes the full width
        cx, cy = sx * rx, (y_top + y_bot) / 2
        ctx.set_line_width(9); ctx.new_sub_path(); ctx.arc(cx, cy, rr, 0, 2 * math.pi); ctx.stroke()
        pts = []
        for j in range(1441):
            a = 2 * math.pi * j / 1440
            q = 0.8 * rr * abs(math.cos(4 * a))
            pts.append((cx + q * math.cos(a), cy + q * math.sin(a)))
        ctx.set_line_width(8); poly(ctx, pts); ctx.stroke()
        disc(ctx, cx, cy, 13); ctx.fill()


VARIANTS = [
    # id, source, big name, draw, caption
    ('D1', 'P1', False, draw_D1, 'P1 ringmark'),
    ('D1N', 'P1', True, draw_D1, 'P1 ringmark, large name'),
    ('D4', 'P4', False, draw_D4, 'P4 intaglio'),
    ('D4N', 'P4', True, draw_D4, 'P4 intaglio, large engraved name'),
]


# ================================================================== raster + fit
def render(draw, k, big, centre):
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, CW, CH)
    ctx = cairo.Context(surf); ctx.set_antialias(cairo.ANTIALIAS_GOOD)
    ctx.translate(centre[0], CH - centre[1])
    ctx.push_group(); ink(ctx); draw(ctx, k, big)
    ctx.pop_group_to_source(); ctx.set_operator(cairo.OPERATOR_OVER); ctx.paint()
    surf.flush()
    im = Image.frombuffer('RGBA', (CW, CH), bytes(surf.get_data()), 'raw', 'BGRA', 0, 1)
    return im.split()[3]


def fit(draw, big):
    """Scale k so the ink bbox fills the keep-in box (aspect kept), then centre it there."""
    kx0, ky0, kx1, ky1 = KEEPIN
    tw, th = (kx1 - kx0) - 4, (ky1 - ky0) - 4
    k, c = 1.0, (CW / 2, CH / 2)
    for it in range(6):
        a = render(draw, k, big, c)
        bb = a.point(lambda v: 255 if v >= 128 else 0).getbbox()
        bw, bh = bb[2] - bb[0], bb[3] - bb[1]
        # shift the mark centre so the bbox centre lands on the keep-in centre
        bcx, bcy = (bb[0] + bb[2]) / 2, CH - (bb[1] + bb[3]) / 2
        c = (c[0] + (kx0 + kx1) / 2 - bcx, c[1] + (ky0 + ky1) / 2 - bcy)
        r = min(tw / bw, th / bh)
        if abs(r - 1) < 0.002: break
        k *= r if it < 4 else min(r, 1.0)
    a = render(draw, k, big, c)
    return k, c, a


# ================================================================== legalisation (1 um grid)
def _shift(img, dx, dy): return ImageChops.offset(img, dx, dy)   # canvas border is empty


def disc_offs(k):
    c = (k - 1) / 2.0; r2 = (k / 2.0) ** 2
    return [(i, j) for i in range(k) for j in range(k)
            if (i - c) ** 2 + (j - c) ** 2 <= r2 * 0.80 + 0.01] if k > 2 else \
           [(i, j) for i in range(k) for j in range(k)]


def _ero(img, offs):
    out = None
    for i, j in offs:
        s = _shift(img, -i, -j); out = s if out is None else ImageChops.darker(out, s)
    return out


def _dil(img, offs):
    out = None
    for i, j in offs:
        s = _shift(img, i, j); out = s if out is None else ImageChops.lighter(out, s)
    return out


def opening(img, k): o = disc_offs(k); return _dil(_ero(img, o), o)
def closing(img, k):
    o = [(-i, -j) for i, j in disc_offs(k)]; return _ero(_dil(img, o), o)


def checkerboards(img):
    A = img; B = _shift(img, -1, 0); C = _shift(img, 0, -1); Dd = _shift(img, -1, -1)
    m = ImageChops.darker(ImageChops.darker(ImageChops.difference(A, B),
                                            ImageChops.invert(ImageChops.difference(A, Dd))),
                          ImageChops.invert(ImageChops.difference(B, C)))
    if m.getbbox() is None: return []
    w = img.size[0]
    return [(i % w, i // w) for i, v in enumerate(m.getdata()) if v]


def fill_short_gaps(img, maxrun, bounded=True):
    n = 0
    for pas in (0, 1):
        im = img if pas == 0 else img.transpose(Image.TRANSPOSE)
        W_, H_ = im.size
        data = bytearray(im.tobytes())
        for y in range(H_):
            row = y * W_
            seg = data[row:row + W_]
            if not any(seg): continue
            last = -1
            for x in range(W_):
                if seg[x]:
                    gap = x - last - 1
                    if (last >= 0 or not bounded) and 0 < gap <= maxrun:
                        for q in range(last + 1, x): data[row + q] = 255
                        n += gap
                    last = x
        im = Image.frombytes('L', (W_, H_), bytes(data))
        img = im if pas == 0 else im.transpose(Image.TRANSPOSE)
    return img, n


def prune_short_metal(img, maxrun):
    inv, n = fill_short_gaps(ImageChops.invert(img), maxrun, bounded=False)
    return ImageChops.invert(inv), n


def keepout_mask():
    m = Image.new('L', (CW, CH), 255)
    x0, y0, x1, y1 = KEEPIN
    ImageDraw.Draw(m).rectangle([x0, CH - y1, x1 - 1, CH - y0 - 1], fill=0)
    return m


def _oct(img, r, grow):
    """Erode (grow=False) or dilate by an octagon of radius r: alternate 3x3 square and cross
    steps (PIL C filters; a disc opening of this size is ~30x slower without numpy)."""
    from PIL import ImageFilter
    for i in range(r):
        if i % 2 == 0:
            img = img.filter(ImageFilter.MaxFilter(3) if grow else ImageFilter.MinFilter(3))
        else:
            op = ImageChops.lighter if grow else ImageChops.darker
            img = op(op(op(op(img, _shift(img, 1, 0)), _shift(img, -1, 0)), _shift(img, 0, 1)),
                     _shift(img, 0, -1))
    return img


def wide_mask(img):
    """Metal where an octagon of width WMAX+2 fits (solid wider than ~WMAX; the exact
    Euclidean check is done in KLayout)."""
    r = (WMAX + 2) // 2
    return _oct(_oct(img, r, False), r, True)


def screen_wide(img):
    """Line-screen every solid wider than WMAX: horizontal gaps SCREEN_GAP every SCREEN_PITCH,
    leaving a SCREEN_RIM outline.  Returns (img, screened px)."""
    wm = wide_mask(img)
    if wm.getbbox() is None: return img, 0
    core = _oct(img, SCREEN_RIM, False)
    stripes = Image.new('L', img.size, 0); d = ImageDraw.Draw(stripes)
    for y in range(0, img.size[1], SCREEN_PITCH):
        d.rectangle([0, y, img.size[0], y + SCREEN_GAP - 1], fill=255)
    cut = ImageChops.darker(ImageChops.darker(wm, core), stripes)
    n = sum(1 for v in cut.getdata() if v)
    return ImageChops.subtract(img, cut), n


def legalize(img, keep):
    img = img.point(lambda v: 255 if v >= 128 else 0)
    img = ImageChops.subtract(img, keep)
    log = {}
    for it in range(8):
        prev = img
        img = closing(opening(img, WMIN), SMIN)
        img, _ = fill_short_gaps(img, SMIN - 2)
        img = opening(img, WMIN)
        img, nscr = screen_wide(img)
        if nscr: log['screened_px_it%d' % it] = nscr
        img = ImageChops.subtract(img, keep)
        img = opening(img, WMIN)
        cb = checkerboards(img)
        if cb:
            d = ImageDraw.Draw(img)
            for x, y in cb: d.rectangle([x - 3, y - 3, x + 4, y + 4], fill=255)
        if not cb and ImageChops.difference(prev, img).getbbox() is None: break
    for it2 in range(12):
        img, npr = prune_short_metal(img, WMIN - 2)
        img, nfl = fill_short_gaps(img, SMIN - 2)
        if not npr and not nfl: break
    log['iterations'] = (it + 1, it2 + 1)
    log['checkerboards'] = len(checkerboards(img))
    log['solid_gt_%d' % WMAX] = wide_mask(img).getbbox()
    log['keepout_ink'] = ImageChops.multiply(img, keep).getbbox()
    return img, log


def write_runs(img, path):
    W_, H_ = img.size
    data = img.tobytes()
    with open(path, 'w') as f:
        f.write('%d %d\n' % (W_, H_))
        for y in range(H_):
            row = data[y * W_:(y + 1) * W_]
            x = 0
            while x < W_:
                if row[x]:
                    x0 = x
                    while x < W_ and row[x]: x += 1
                    f.write('%d %d %d\n' % (y, x0, x))
                else:
                    x += 1


def build(args):
    vid, src, big, draw, cap, work = args
    k, c, a = fit(draw, big)
    img, log = legalize(a, keepout_mask())
    img.save(os.path.join(work, vid + '_bitmap.png'), optimize=True)
    write_runs(img, os.path.join(work, vid + '_runs.txt'))
    bb = img.getbbox()
    info = dict(k=k, centre_um=c, log=log, bbox_um=(bb[0], CH - bb[3], bb[2], CH - bb[1]),
                metal_um2=sum(1 for v in img.getdata() if v))
    json.dump(info, open(os.path.join(work, vid + '_info.json'), 'w'), indent=1, default=str)
    return vid, info


# ================================================================== mockups
GOLD_RGB = PL.GOLD_RGB


def standalone(img, path):
    W, H = 1200, int(1200 * CH / CW)
    out = Image.new('RGB', (CW + 40, CH + 40), (0, 0, 0))
    d = ImageDraw.Draw(out)
    d.rectangle([20, 20, 20 + CW, 20 + CH], outline=(70, 70, 74), width=3)   # pad-ring inner edge
    out.paste(Image.new('RGB', (CW, CH), GOLD_RGB), (20, 20), img)
    out = out.resize((W + 27, H + 27), Image.LANCZOS)
    f = ImageFont.truetype('/usr/share/fonts/truetype/DejaVuSans.ttf', 20)
    d = ImageDraw.Draw(out)
    L = 200 * W / CW
    d.rectangle([out.size[0] - 30 - L, out.size[1] - 34, out.size[0] - 30, out.size[1] - 30], fill=(130, 130, 130))
    d.text((out.size[0] - 30 - L, out.size[1] - 60), '200 µm', font=f, fill=(130, 130, 130))
    out.save(path, optimize=True)


def ondie(img, path, zoom_um, out_h=900):
    """Full die (base render 0.865 px/um) + zoom at 1 px/um with the exact metal bitmap."""
    base = Image.open(PL.DIE_IMG).convert('RGB')
    W, H = base.size
    P, sx, sy = PL.die_px(W, H)
    # full die: scale the bitmap to the render
    x0, y1 = P(CORE[0], CORE[3]); x1, y0 = P(CORE[2], CORE[1])
    m = img.resize((int(round(x1 - x0)), int(round(y0 - y1))), Image.BOX)
    full = base.copy()
    full.paste(Image.new('RGB', m.size, GOLD_RGB), (int(round(x0)), int(round(y1))), m)
    # zoom: crop the base, upsample to 1 px/um, paste the exact bitmap
    zx0, zy0, zx1, zy1 = zoom_um
    p0 = P(zx0, zy1); p1 = P(zx1, zy0)
    z = base.crop((int(p0[0]), int(p0[1]), int(p1[0]), int(p1[1]))).resize(
        (int(zx1 - zx0), int(zy1 - zy0)), Image.BICUBIC)
    zm = img.crop((int(zx0 - CORE[0]), int(CH - zy1), int(zx1 - CORE[0]), int(CH - zy0)))
    z.paste(Image.new('RGB', z.size, GOLD_RGB), (0, 0), zm)
    fullr = full.resize((int(W * out_h / H), out_h), Image.LANCZOS)
    zr = z.resize((int(z.size[0] * out_h / z.size[1]), out_h), Image.LANCZOS)
    out = Image.new('RGB', (fullr.size[0] + 16 + zr.size[0], out_h), (255, 255, 255))
    out.paste(fullr, (0, 0)); out.paste(zr, (fullr.size[0] + 16, 0))
    d = ImageDraw.Draw(out); f = out_h / H
    d.rectangle([p0[0] * f, p0[1] * f, p1[0] * f, p1[1] * f], outline=(255, 255, 255), width=2)
    fnt = ImageFont.truetype('/usr/share/fonts/truetype/DejaVuSans.ttf', 18)
    zs = zr.size[0] / (zx1 - zx0)
    xr = out.size[0] - 24; L = 50 * zs
    d.rectangle([xr - L, out_h - 28, xr, out_h - 22], fill=(255, 255, 255))
    d.text((xr - L, out_h - 52), '50 µm', font=fnt, fill=(255, 255, 255))
    out = out.quantize(colors=160, method=Image.MEDIANCUT, dither=Image.NONE)
    out.save(path, optimize=True)


ZOOM = {  # die um, 1 px/um zoom windows (centre cluster / title)
    'D1': (25, 800, 625, 1260), 'D1N': (60, 800, 660, 1260),
    'D4': (25, 800, 625, 1260), 'D4N': (25, 800, 625, 1260),
}


def contact_sheet(infos, chk, path):
    F = '/usr/share/fonts/truetype/'
    fb = ImageFont.truetype(F + 'DejaVuSans-Bold.ttf', 30)
    fr = ImageFont.truetype(F + 'DejaVuSans.ttf', 19)
    ft = ImageFont.truetype(F + 'DejaVuSans-Bold.ttf', 42)
    fs = ImageFont.truetype(F + 'DejaVuSans.ttf', 22)
    CWc, TH, PAD, LH = 620, 600, 24, 150
    n = len(VARIANTS)
    Wt = n * CWc + (n + 1) * PAD
    OH = 300
    Ht = 130 + TH + OH + LH + 3 * PAD
    sheet = Image.new('RGB', (Wt, Ht), (250, 250, 248))
    d = ImageDraw.Draw(sheet)
    d.text((PAD, 26), 'Castalia logo at die scale: P1 ringmark and P4 intaglio on the top aluminium layer',
           font=ft, fill=(20, 20, 20))
    d.text((PAD, 84), 'Top: legal 1 µm metal bitmap over the core window (grey = pad-ring inner edge). '
           'Bottom: on the fp23d signoff render (full die | 1 µm/px zoom). 2026-12-05.', font=fs,
           fill=(90, 90, 90))
    for i, (vid, src, big, draw, cap) in enumerate(VARIANTS):
        x = PAD + i * (CWc + PAD); y = 130
        st = Image.open(os.path.join(PL.OUT, 'P_%s_diescale.png' % vid)).convert('RGB')
        st = st.resize((CWc, int(st.size[1] * CWc / st.size[0])), Image.LANCZOS)
        sheet.paste(st.crop((0, 0, CWc, min(TH, st.size[1]))), (x, y))
        od = Image.open(os.path.join(PL.OUT, 'P_%s_diescale_ondie.png' % vid)).convert('RGB')
        od = od.resize((CWc, int(od.size[1] * CWc / od.size[0])), Image.LANCZOS)
        sheet.paste(od, (x, y + TH + PAD))
        yy = y + TH + PAD + od.size[1] + 10
        d.text((x, yy), '%s  %s' % (vid, cap), font=fb, fill=(20, 20, 20))
        inf = infos[vid]; c = chk.get(vid, {})
        bb = inf['bbox_um']
        lines = ['extent %d × %d µm (x %d–%d, y %d–%d)' % (bb[2] - bb[0], bb[3] - bb[1], bb[0], bb[2], bb[1], bb[3]),
                 'metal %.0f µm² = %.1f %% of core' % (inf['metal_um2'], 100.0 * inf['metal_um2'] / (CW * CH))]
        if c:
            lines.append('min W %.2f / min S %.2f µm; widest solid ≤ %s µm' % (c['min_width'], c['min_space'], c['solid_max']))
        for j, line in enumerate(lines):
            d.text((x, yy + 40 + 24 * j), line, font=fr, fill=(60, 60, 60))
    sheet = sheet.quantize(colors=256, method=Image.MEDIANCUT, dither=Image.FLOYDSTEINBERG)
    sheet.save(path, optimize=True)
    print('contact sheet', path, sheet.size)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--work', required=True)
    ap.add_argument('--only', default='')
    ap.add_argument('--sheet-only', action='store_true')
    a = ap.parse_args()
    os.makedirs(a.work, exist_ok=True)
    only = set(a.only.split(',')) if a.only else None
    jobs = [(v[0], v[1], v[2], v[3], v[4], a.work) for v in VARIANTS if only is None or v[0] in only]
    if not a.sheet_only:
        with Pool(len(jobs)) as p:
            for vid, info in p.imap_unordered(build, jobs):
                print(vid, json.dumps(info, default=str), flush=True)
        for j in jobs:
            vid = j[0]
            img = Image.open(os.path.join(a.work, vid + '_bitmap.png')).convert('L')
            standalone(img, os.path.join(PL.OUT, 'P_%s_diescale.png' % vid))
            ondie(img, os.path.join(PL.OUT, 'P_%s_diescale_ondie.png' % vid), ZOOM[vid])
    infos = {v[0]: json.load(open(os.path.join(a.work, v[0] + '_info.json'))) for v in VARIANTS
             if os.path.exists(os.path.join(a.work, v[0] + '_info.json'))}
    cp = os.path.join(a.work, 'kl_checks.json')
    chk = json.load(open(cp)) if os.path.exists(cp) else {}
    if len(infos) == len(VARIANTS):
        contact_sheet(infos, chk, os.path.join(PL.OUT, 'P_diescale_contact_sheet.png'))


if __name__ == '__main__':
    main()
