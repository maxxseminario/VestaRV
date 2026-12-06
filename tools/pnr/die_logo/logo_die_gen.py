#!/usr/bin/env python3
"""logo_die_gen.py -- generate the Castalia planet die logo (variant D1, the P1 ring mark) for a given die size.

    python3 logo_die_gen.py --die 2000x2000 [--pad-band 155] [--margin 25] [--variant D1] --work DIR
                            [--gds OUT.gds] [--layer AP] [--layermap FILE] [--cell NAME]

The drawing and the 1 um Manhattan legaliser are planet_die.py's (copied unchanged from the logo study); this
wrapper only sets the die facts that planet_die.py had fixed for the 2080 x 2000 die:

    core window  = die - 2 * pad-band        (2080 x 2000, band 155 -> 1770 x 1690, the fp23e core)
    keep-in box  = core window - margin      (art >= 25 um inside the pad-ring inner edge)

The mark is scaled so that its bbox fills the keep-in box (aspect kept) and is centred there.  Outputs in DIR:
<V>_bitmap.png (1 px = 1 um over the core window), <V>_runs.txt, <V>_info.json; with --gds, KLayout writes the
hole-free single-layer GDS in core-window coordinates (origin = pad-ring inner lower-left corner, which is die (0, 0)
in the Castalia floorplan) and <V>_check.json (width / space / widest solid / angles / XOR / density).

Regression: `--die 2080x2000` reproduces castalia_planet_D1_2080x2000.gds (XOR 0).
"""
import argparse, json, os, subprocess, sys
from multiprocessing import Pool

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import planet_die as PD     # noqa: E402


def set_die(die_w, die_h, band, margin):
    cw, ch = int(round(die_w - 2 * band)), int(round(die_h - 2 * band))
    PD.CORE = (0.0, 0.0, float(cw), float(ch))
    PD.CW, PD.CH = cw, ch
    PD.KEEPIN_M = float(margin)
    PD.KEEPIN = (PD.KEEPIN_M, PD.KEEPIN_M, cw - PD.KEEPIN_M, ch - PD.KEEPIN_M)
    return cw, ch


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--die', required=True, help='WxH um, e.g. 2000x2000')
    ap.add_argument('--pad-band', type=float, default=155.0, help='die edge to pad-ring inner edge, um')
    ap.add_argument('--margin', type=float, default=25.0, help='art keep-in inside the pad-ring inner edge, um')
    ap.add_argument('--variant', default='D1', choices=[v[0] for v in PD.VARIANTS])
    ap.add_argument('--work', required=True)
    ap.add_argument('--gds', default=None)
    ap.add_argument('--layer', default='AP', help='layer name (drawing purpose, resolved via --layermap) or L/D')
    ap.add_argument('--layermap', default=None, help='layer map file (default: the environment variable LAYERMAP)')
    ap.add_argument('--cell', default=None)
    a = ap.parse_args()
    w, h = [float(v) for v in a.die.lower().split('x')]
    cw, ch = set_die(w, h, a.pad_band, a.margin)
    os.makedirs(a.work, exist_ok=True)
    v = [x for x in PD.VARIANTS if x[0] == a.variant][0]
    with Pool(1) as p:              # same worker shape as planet_die.main (fork after set_die)
        vid, info = p.apply(PD.build, ((v[0], v[1], v[2], v[3], v[4], a.work),))
    info.update(die_um=[w, h], pad_band_um=a.pad_band, margin_um=a.margin, core_window_um=[cw, ch],
                keepin_um=list(PD.KEEPIN), metal_pct_of_core=round(100.0 * info['metal_um2'] / (cw * ch), 2))
    json.dump(info, open(os.path.join(a.work, vid + '_info.json'), 'w'), indent=1, default=str)
    print(vid, json.dumps(info, default=str))
    if a.gds:
        import logo_merge
        if '/' in a.layer:
            ld = a.layer
        else:
            lm = logo_merge.layermap(a.layermap or logo_merge.DEFAULT_LAYERMAP)
            ld = '%d/%d' % lm[a.layer]['drawing']
        cell = a.cell or 'castalia_planet_%s' % vid
        cmd = ['klayout', '-b', '-r', os.path.join(HERE, 'logo_gds_klayout.py'),
               '-rd', 'runs=' + os.path.join(a.work, vid + '_runs.txt'), '-rd', 'gds=' + os.path.abspath(a.gds),
               '-rd', 'cell=' + cell, '-rd', 'layer=' + ld,
               '-rd', 'json=' + os.path.join(a.work, vid + '_check.json')]
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
        print('\n'.join(l for l in r.stdout.splitlines() if 'Qt' not in l))
        if r.returncode != 0 or not os.path.exists(a.gds):
            sys.exit('logo_die_gen: KLayout writer failed (rc %d)' % r.returncode)


if __name__ == '__main__':
    main()
