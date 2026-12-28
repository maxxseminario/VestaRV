# maestro2tex

Turns a Cadence Maestro run into figures and tables for the TRM, so that no value is copied by hand. The output goes to
`implementations/asic/castalia/analog/`, and the generator copies it into the TRM. The configurations of the benches are
in `private/analog/`, which is not in git; only `configs/guards.json` is here.

```sh
python3 maestro2tex.py \
    --results <cell>/maestro/results/maestro/Interactive.<N> \
    --config  <configs>/<bench>.json \
    --outdir  ../../../../implementations/asic/castalia/analog
python3 check_fragments.py --configs <configs> [--outdir DIR] [--quiet]     # read-only, exit 1 on an error
```

The first step reads the results with `ocean -nograph`, which needs a Virtuoso licence, and writes CSV files. The second
step makes the figures from the CSV files alone; `--no-extract` runs only this step.

| Output | Contents |
|---|---|
| `<Block>.tex` | Fragment that the TRM includes |
| `fig_<id>.tex`, `tab_<id>.tex` | One figure or table each |
| `preview_<Block>.tex` | Proof sheet |
| `data/*.dat`, `data/raw/` | Plot data and raw CSV files. Archive these outside the repo: Maestro deletes old runs |
| `data/extract_<Block>.ocn`, `.log` | OCEAN script and log |

A configuration lists `signals` (any OCEAN expression), `tests`, `figures` (plain, `heatmap`, `sweepline`,
`histogram`), `tables` (`matrix`, `bycorner`, `stats`, `mcstats`) and the `order` of the fragments. Every figure and
table needs an `id`.

`check_fragments.py` reports missing or unused fragments, an `order` that does not match, superseded fragments that are
still included, and any value listed in `configs/guards.json`.

## Notes

- To replace a generated fragment by hand, keep its name and `\label` and list it in `superseded`, or the next run
  overwrites it.
- Monte Carlo runs (`"monte_carlo": true`) are read without OCEAN. `-1.11111e+36` marks a failed evaluation; it is left
  out of the statistics and counted in `N`. State the kind of variation in every table, and do not quote `mean_3s` for
  a distribution that is not normal.
- The process corner is the one that `cor_std_mos.scs` selects.
- If one expression of a test uses `getData(... ?result ...)`, give every expression of that test a `?result`.
- A heatmap with more than about 5000 cells exceeds the memory of TeX in the full TRM.
- In an `.ocn` file, `t` is protected, and a missing parenthesis hangs OCEAN.
- After new content, `make check-publish` fails until `make publish`.
