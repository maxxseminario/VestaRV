# Castalia die logo (planet ring mark, variant D1)

The die logo is a planet with one ring and four moons on the ring, with the name CASTALIA below. The planet is
hart 0, the orchestrator; the four moons are the hart tiles 1 to 4. It is drawn once, in micrometres, then
rasterised onto a 1 um Manhattan grid and legalised for the top aluminium layer (AP), which sits above
M8. The Innovus flow routes only up to M8 and the chip has no AP, RV or passivation opening, so the logo is a
floating mark under the oxide. It has no via under it and no opening over it.

## Files

| file | what |
|---|---|
| `castalia_planet_D1_2080x2000.gds` | D1 for the 2080 x 2000 um die (core 1770 x 1690). Cell `castalia_planet_D1`, AP only, die coordinates |
| `castalia_planet_D1_2000x2000.gds` | D1 for the 2000 x 2000 um die (core 1690 x 1690), from `logo_die_gen.py --die 2000x2000` |
| `logo_die_gen.py` | generator CLI: die size -> bitmap, runs, GDS and geometry check JSON |
| `planet_die.py`, `planet_lib.py` | the drawing (3-D ring/planet model, cairo ink) and the 1 um legaliser, copied unchanged from the logo study |
| `logo_gds_klayout.py` | KLayout 0.24 writer: hole-free polygons (at most 4000 vertices each) plus the geometry checks |
| `logo_merge.py` | splices the logo into a chip GDS at record level, with gates (see below) |
| `logo_render_klayout.py` | KLayout render: AP opaque gold over dimmed M1..M8 (needs an X display, for example Xvfb) |

The repository ignores `*.gds`, because foundry and PDK layout must never be committed. The two logo GDS files
are the exception: they are our own art, contain one layer and nothing else, and were added with `git add -f`.
A regenerated file must be force-added again.

## Generate

```
python3 logo_die_gen.py --die 2000x2000 --work /tmp/logo2000 --gds castalia_planet_D1_2000x2000.gds
```

- The core window is `die - 2 * pad-band`. The default pad band is 155 um, from the die edge to the pad-ring inner edge.
- The keep-in box is the core window shrunk by 25 um.
- The mark is scaled until its bbox fills the keep-in box, keeping its aspect ratio, and is centred in that box.
- Output coordinates are core-window coordinates. The origin is the lower-left inner corner of the pad ring, which
  is die (0, 0) in the Castalia floorplan.
- Requirements: Python 3 with pycairo and PIL, the Raleway font, and KLayout 0.24 for the GDS.
- Regression check: `--die 2080x2000` reproduces `castalia_planet_D1_2080x2000.gds` exactly (XOR 0).

Measured geometry (generic design minima; the foundry deck is the authority):

| | 2080 x 2000 | 2000 x 2000 |
|---|---|---|
| bbox (um) | 27..1743 x 328..1363 | 27..1663 x 352..1338 |
| metal | 256 039 um^2, 8.6 % of core | 240 511 um^2, 8.4 % of core |
| min width / min space (Euclidean, um) | 5.00 / 5.00 | 5.00 / 5.00 |
| widest solid (um) | 24.1 | 28.1 |
| angles | 0/90 only, 0 acute | 0/90 only, 0 acute |
| densest 200 um window | 36.3 % | 37.9 % |

## Merge

```
python3 logo_merge.py --chip CHIP.gds2 --logo castalia_planet_D1_2000x2000.gds --out CHIP.logo.gds2 \
        --top MCU_castalia_penta_pt_c --center --json merge.json
```

The script copies every record of the chip GDS byte for byte. It inserts one SREF to the logo cell in the top
cell and appends the logo structures, rescaled to the chip's database unit (the Innovus GDS is 0.5 nm, the logo
1 nm). If any of the following gates fails, the script exits 1 and writes nothing:

- **G1:** the chip already has a shape on AP, RV, CB or CB2 (names resolved through the PDK layer map at run
  time; no layer numbers are kept in these scripts). The logo is placed only on an empty
  top aluminium layer.
- **G2:** the logo holds anything other than boundaries on AP drawing, such as text, a cell reference or another layer.
- **G3:** the placed logo bbox leaves the keep-in box. By default the keep-in box is the chip bbox shrunk by
  160 um, which is the 135 um pad ring plus 25 um. This keeps the art off the pad ring, the chip-corner areas and
  any future pad opening.
- **G4:** the ratio of database units is not an integer.

`--center` moves the logo so that the centre of its bbox lands on the centre of the keep-in box, rounded to 1 um.

## Flow knob (`tools/pnr/launch_cut.sh`, stage H)

```
CHIP_LOGO=1
CHIP_LOGO_GDS=tools/pnr/die_logo/castalia_planet_D1_2000x2000.gds
CHIP_LOGO_ARGS="--center"      # default
CHIP_FILL=1                    # optional: signoff_mp/apfill.sh dummy fill after the logo
```

Both knobs default to 0. With both off, the stage H commands are unchanged: the dry runs of fp23d, fp23e and
fp23f are identical before and after the knob was added.

When `CHIP_LOGO=1`, stage H first writes `out/MCU_castalia_penta_pt_c.<cut>.logo.gds2`. The stage G GDS is never
rewritten. Stage H then ingests the logo GDS, and every H check runs on it: chipdrc, ant25, LVS and the LVS
negative control. When `CHIP_FILL=1`, the dummy fill is computed on the ingested chip and merged into
`.filled.gds2`. That file is re-ingested, and the checks run on it instead.

## Signed-off trial (2026-12-05, a copy of the 2080 x 2000 chip)

The trial ran in `signoff_mp/logo_fp23e/`, with stage H's own scripts. The cut products were only read.

| check | chip as cut | + logo | + logo + fill |
|---|---|---|---|
| chipdrc results / rulechecks changed | 2899 / - | 2899 / 0 | 2782 |
| UNCLASSIFIED (gate) | 0 | 0 | 0 |
| density / dummy class | 126 | 126 | 9 (die-corner M7/M8 windows, absent M9) |
| ant25 | 13 | 13 (0 changed) | 13 (0 changed) |
| LVS | MATCH | MATCH | MATCH |

- In the negative control, AP seeds on the same chip were each flagged by their rule: a 2 um sliver, a 40 um
  solid, a 1.5 um gap and a shape in the chip-corner area. A 4 um sliver is legal and was not flagged.
- The deck has no rule for AP over the pad ring, so `logo_merge.py` G3 is the gate there. It refused a logo that
  reaches over the pad ring.
- Dummy fill used `signoff_mp/apfill.sh` with the deck defaults. Dummy AP fill (the deck's FILL_AP option) is off.
  The full-chip AP density rule is evaluated only once a top via exists, and the logo alone covers 6.2 % of the
  die.
- The fill deck also writes dummy M9, a layer this 8-metal die does not have. Remove it before tape-out.
