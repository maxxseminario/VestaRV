# apfill_merge.py -- KLayout 0.24 (python 2), called by apfill.sh:
#   klayout -b -rd chip=<layout.gds> -rd dm=<dm.gds> -rd dodpo=<dodpo.gds> -rd cell=<top> -rd out=<filled.gds> \
#           -rd work=<dir> -r apfill_merge.py
# dbu: the fill (Calibre on the OA strmout, dbu 0.001) is rescaled to the base GDS dbu before merging.
# The fill decks write a HIERARCHICAL result: a copy of the chip's cell tree (same names, including <cell> and
# every macro the fill reaches into) holding ONLY the dummy shapes.  Merging by name would put fill-tree
# instances inside the chip's own cells and duplicate their children, so every fill cell is RENAMED with a
# prefix (DMF_ for dummy metal, DPF_ for dummy OD/PO) and the renamed fill top is placed ONCE under <cell>
# at the origin.  The chip's own cells are not touched; each fill tree is self-contained.
import pya, sys
ly = pya.Layout(); ly.read(chip)
names = set(ly.cell(i).name for i in range(ly.cells()))
top = ly.cell(ly.cell_by_name(cell))
for f, pfx in ((dm, 'DMF_'), (dodpo, 'DPF_')):
    fl = pya.Layout(); fl.read(f)
    # the fill decks run on the OA strmout (dbu 0.001); the Innovus base GDS is -units 2000 (dbu 0.0005).
    # Reading one into the other WITHOUT rescaling misplaces the fill by the dbu ratio (fp11f, 2026-11-07:
    # bbox doubled, 6.5M results) -- so the fill is scaled to the base dbu first, and its micron bbox checked.
    fb0 = fl.top_cells()[0].dbbox() if hasattr(fl.top_cells()[0], 'dbbox') else None
    # [FP23F 2026-12-05] -rd maxmetal=8 (apfill.sh: APFILL_MAX_METAL): the fill decks are the 9-metal recipe and write
    # dummy M9 (39/*) and VIA8 (58/*) on an 8-metal die; every fill shape above the die's top metal is removed.
    try:
        mm = int(maxmetal)
    except NameError:
        mm = 0
    if mm:
        drop = [l for l in range(31 + mm, 40)] + [l for l in range(51 + mm - 1, 60)]
        nd = 0
        for li in range(fl.layers()):
            if fl.is_valid_layer(li) and fl.get_info(li).layer in drop:
                for ci in range(fl.cells()):
                    nd += fl.cell(ci).shapes(li).size()
                fl.clear_layer(li)
        print "apfill-merge: maxmetal %d -- removed %d fill shape(s) on layers %s" % (mm, nd, drop)
    if abs(fl.dbu - ly.dbu) > 1e-12:
        fl.transform(pya.ICplxTrans(fl.dbu / ly.dbu))
        fl.dbu = ly.dbu
    fb = fl.top_cells()[0].bbox(); cb = top.bbox()
    fum = [v * ly.dbu for v in (fb.left, fb.bottom, fb.right, fb.top)]
    cum = [v * ly.dbu for v in (cb.left, cb.bottom, cb.right, cb.top)]
    if fum[0] < cum[0] - 1 or fum[1] < cum[1] - 1 or fum[2] > cum[2] + 1 or fum[3] > cum[3] + 1:
        print "apfill-merge: REFUSED -- %s fill bbox %s um lies outside the chip bbox %s um" % (f, fum, cum)
        sys.exit(1)
    print "apfill-merge: %s fill bbox %s um inside chip %s um (dbu %g)" % (f, fum, cum, ly.dbu)
    for i in range(fl.cells()):
        c = fl.cell(i); c.name = pfx + c.name
    fn = set(fl.cell(i).name for i in range(fl.cells()))
    clash = fn & names
    if clash:
        print "apfill-merge: REFUSED -- renamed fill cell(s) still collide: %s" % sorted(clash)[:10]
        sys.exit(1)
    tmp = work + '/' + pfx + 'renamed.gds'
    fl.write(tmp)
    ly.read(tmp)
    names |= fn
    ftop = ly.cell(ly.cell_by_name(pfx + cell))
    top.insert(pya.CellInstArray(ftop.cell_index(), pya.Trans()))
    print "apfill-merge: %s -> %d cell(s) as %s*, top %s placed under %s" % (f, len(fn), pfx, pfx + cell, cell)
ly.write(out)
print "apfill-merge: wrote %s (%d cells)" % (out, ly.cells())
