# <pdk>: open-source RTL-to-GDSII flow

Takes the `vesta` core from VHDL to a layout on <pdk> with open tools.
Result: not run yet.

## Prerequisites

GHDL and LibreLane, versions as in `kits/sky130/README.md`. PDK revision `<first 8 digits>`.

## Run

```sh
cd kits/<kit>
./synth.sh                                                           # VHDL -> src/vesta.v
python3 -m librelane --dockerized --pdk <pdk> --scl <cells> config.yaml
python3 ../sky130/check_metrics.py runs/<tag>/final/metrics.json     # signoff gate
```

| File | Role |
|---|---|
| `kit.json` | PDK name, licence, source and pinned revision |
| `synth.sh` | Source list; swaps the clock gate for `<clock gate cell>` |
| `config.yaml`, `constraints.sdc` | LibreLane settings, clock and pin timing |
