# logo_render_klayout.py -- KLayout 0.24 (needs an X display, e.g. Xvfb): render a chip GDS with the top aluminium
# layer (AP) highlighted opaque over dimmed M1..M8 (+ their dummy datatypes).
#
#   DISPLAY=:N klayout -z -nc -rx -r logo_render_klayout.py -rd gds=CHIP.gds -rd out=PREFIX
#           [-rd full=x0,y0,x1,y1] [-rd zoom=x0,y0,x1,y1] [-rd px=1600] [-rd layermap=FILE]
# Layer names (M1..M8 drawing + dummy, AP drawing) are resolved through the layer map at run time (-rd layermap or the environment variable LAYERMAP).
# Writes PREFIX_full.png (whole die) and PREFIX_zoom.png (close-up), both straight from the layout view.
import os
import pya
app = pya.Application.instance()
mw = app.main_window()
mw.load_layout(gds, 0)
view = mw.current_view()
view.set_config("background-color", "#000000")
view.set_config("grid-visible", "false")
view.set_config("text-visible", "false")
view.set_config("cell-box-visible", "false")
view.max_hier()
view.clear_layers()
LM = globals().get('layermap', '') or os.environ['LAYERMAP']
lmap = {}
for line in open(LM):
    f = line.split()
    if len(f) >= 4 and not f[0].startswith('#') and f[2].isdigit() and f[3].isdigit():
        lmap.setdefault((f[0], f[1]), (int(f[2]), int(f[3])))
# metal: drawing + dummy fill purposes, dimmed; AP last, opaque gold
cols = [("M1", "#2a3350"), ("M2", "#2b3f39"), ("M3", "#382e4d"), ("M4", "#2e4250"), ("M5", "#45392d"),
        ("M6", "#39482e"), ("M7", "#465777"), ("M8", "#6b7a92"), ("AP", "#e7be5c")]
for nm, c in cols:
    for pp in (("drawing",) if nm == "AP" else ("drawing", "dummy")):
        if (nm, pp) not in lmap: continue
        l, d = lmap[(nm, pp)]
        lp = pya.LayerPropertiesNode()
        lp.source = "%d/%d@1" % (l, d)
        col = int(c[1:], 16)
        if pp == "dummy":           # fill drawn darker than the real metal, so the routing stays readable
            col = sum((int(((col >> sh) & 0xff) * 0.55) << sh) for sh in (16, 8, 0))
        lp.fill_color = col; lp.frame_color = col
        # solid, opaque, dark: higher metals cover lower ones (hollow transparent frames of a filled die add
        # up to a bright wash); AP is drawn last, on top, in gold
        lp.dither_pattern = 0
        lp.transparent = False
        view.insert_layer(view.end_layers(), lp)
def box(s, dflt):
    return [float(v) for v in s.split(',')] if s else dflt
P = int(globals().get('px', '1600') or 1600)
fb = box(globals().get('full', ''), None)
if fb is None:
    b = view.cellview(0).layout().top_cell().dbbox()
    m = 0.02 * max(b.width(), b.height())
    fb = [b.left - m, b.bottom - m, b.right + m, b.top + m]
zb = box(globals().get('zoom', ''), [25, 800, 625, 1260])
for name, bb in (("_full", fb), ("_zoom", zb)):
    w = P; h = int(round(P * (bb[3] - bb[1]) / (bb[2] - bb[0])))
    view.zoom_box(pya.DBox(*bb))
    view.save_image(out + name + ".png", w, h)
    print("wrote %s%s.png %dx%d box %s" % (out, name, w, h, bb))
app.exit(0) if hasattr(app, 'exit') else None
