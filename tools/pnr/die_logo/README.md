# Castalia die logo

A planet with one ring and four moons, above the name CASTALIA. The planet is hart 0, the moons are the tiles 1 to 4. It is
drawn on a 1 µm grid for the top aluminium layer (AP). The chip routes up to M8 only and has no opening in the
passivation, so the logo is a floating shape under the oxide, with no via.

| File | Role |
|---|---|
| `castalia_planet_D1_2000x2000.gds`, `castalia_planet_D1_2080x2000.gds` | The logo for each die size, AP only |
| `logo_die_gen.py` | Generator: die size to bitmap, GDS and geometry report |
| `planet_die.py`, `planet_lib.py` | The drawing and the step that puts it on the grid |
| `logo_gds_klayout.py` | GDS writer and geometry checks, run by KLayout |
| `logo_merge.py` | Adds the logo to a chip GDS |
| `logo_render_klayout.py` | Picture of the logo over the chip; needs an X display |

Git ignores `*.gds`, because foundry layout must never be committed. These two files are our own art with a single
layer. Add a new version with `git add -f`.

## Generate

```sh
python3 logo_die_gen.py --die 2000x2000 --work <dir> --gds castalia_planet_D1_2000x2000.gds
```

Needs Python 3 with pycairo and PIL, the Raleway font and KLayout 0.24. Set `LAYERMAP` to the layer map of the kit, and
`LOGO_WMIN` and `LOGO_SMIN` to the width and space limits in µm that the report counts against.

- The logo fills the area inside the pad ring, less a margin of 25 µm, and is centred. `--pad-band` (155 µm) is the
  distance from the die edge to the inner edge of the pad ring.
- The origin is the lower-left inner corner of the pad ring.
- To check a change, `--die 2080x2000` must reproduce the tracked file exactly.

| | 2080 × 2000 | 2000 × 2000 |
|---|---|---|
| Extent, µm | 27..1743 × 328..1363 | 27..1663 × 352..1338 |
| Metal | 256,039 µm², 8.6 % of the core | 240,511 µm², 8.4 % of the core |
| Smallest width and space | 5.00 µm | 5.00 µm |
| Widest solid shape | 24.1 µm | 28.1 µm |
| Densest 200 µm window | 36.3 % | 37.9 % |

All edges are horizontal or vertical. The DRC deck of the foundry decides; these numbers are only a first check.

## Merge

```sh
python3 logo_merge.py --chip CHIP.gds2 --logo castalia_planet_D1_2000x2000.gds --out CHIP.logo.gds2 \
        --top MCU_castalia_penta_pt_c --center --json merge.json
```

The script copies every record of the chip unchanged and adds one reference to the logo in the top cell. `--center`
centres the logo in its allowed area. The script stops and writes nothing if

- the chip already has a shape on AP, RV, CB or CB2;
- the logo holds anything other than shapes on AP;
- the logo would leave its allowed area, the chip outline less 160 µm (pad ring plus 25 µm);
- the database units of the two files have no integer ratio.

Repeat DRC, antenna check and LVS on the merged file. On the 2080 × 2000 chip the logo changed no DRC or antenna result
and LVS matched. The local place and route flow does all this with `CHIP_LOGO=1`, `CHIP_LOGO_GDS=<file>` and
`CHIP_LOGO_ARGS`; `CHIP_FILL=1` adds dummy fill after the logo. Both are off by default.
