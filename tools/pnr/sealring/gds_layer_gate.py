# gds_layer_gate.py -- [FP23F 2026-12-05] a final-GDS layer census gate (KLayout batch, python 2 or 3):
#   klayout -b -r gds_layer_gate.py -rd gds=<file> -rd top=<cell> -rd forbid=39,58 [-rd need=162:0,38:40]
# FAILs (exit 1) when any shape of the top cell's tree is on a forbidden layer NUMBER (any datatype), or a needed
# layer/datatype has no shape.  Used after the seal-ring merge and the dummy fill of an 8-metal die (no M9 39/*,
# no VIA8 58/*; the seal ring's SEALRING 162/0 must be there).
import sys
import pya
g = globals()
ly = pya.Layout()
ly.read(g["gds"])
tc = ly.cell(ly.cell_by_name(g.get("top") or ly.top_cells()[0].name))
forbid = set(int(v) for v in (g.get("forbid") or "").split(",") if v.strip())
need = [tuple(int(x) for x in v.split(":")) for v in (g.get("need") or "").split(",") if v.strip()]
bad = 0
seen = {}
for li in range(ly.layers()):
    if not ly.is_valid_layer(li):
        continue
    info = ly.get_info(li)
    n = 0
    it = tc.begin_shapes_rec(li)
    while not it.at_end():
        n += 1
        it.next()
    seen[(info.layer, info.datatype)] = n
    if n and info.layer in forbid:
        sys.stdout.write("GDS LAYER GATE: %d shape(s) on forbidden layer %d/%d\n" % (n, info.layer, info.datatype))
        bad += 1
for l in need:
    if not seen.get(l):
        sys.stdout.write("GDS LAYER GATE: no shape on required layer %d/%d\n" % l)
        bad += 1
sys.stdout.write("GDS LAYER GATE %s: %s, forbid %s, need %s\n" % ("FAIL" if bad else "PASS", g["gds"], sorted(forbid), need))
if bad:
    raise SystemExit(1)
