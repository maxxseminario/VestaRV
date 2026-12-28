# From zero to a sky130 layout

This takes a Linux machine without any chip tools to a GDSII layout of the `vesta` core
on SkyWater 130 nm. Everything is free and needs no agreement. The commands are for
Ubuntu 24.04 on x86-64, the system that CI uses. As one sequence on a clean machine they
are **not yet tested**.

Before you start, open the
[Physical workflow](https://github.com/maxxseminario/VestaRV/actions/workflows/physical.yml)
and look at the last scheduled run. If its hardening job is red, step 4 does not reach a
layout at that commit.

## What you need

| Tool | Version | Job |
|---|---|---|
| GHDL | 6.0.0 | VHDL to Verilog, simulation |
| cocotb | 2.x | Smoke test |
| Docker | 25.0.5 or newer | Runs the LibreLane image |
| LibreLane | 3.0.5 | Synthesis, place and route, DRC, LVS, timing |
| sky130A PDK | `8afc8346` | Fetched by LibreLane, nothing to install |

| Step | Time | Disk |
|---|---|---|
| Tools | not measured | GHDL 21 MB, LibreLane image 1.5 GB (compressed downloads); unpacked size not measured |
| PDK | not measured | 0.34 GB compressed download; about 2 GB unpacked, not measured |
| VHDL to Verilog | under 5 s (CI) | not measured |
| Smoke test | under 5 s (CI) | not measured |
| Layout | 1 h 52 min with 16 threads; about 3 h with 4 threads (estimate) | 6.6 GB for one run |

LibreLane asks for 4 cores and 8 GB of memory and recommends 16 GB. The largest step of this
design, detailed routing, takes 6 GB with 16 threads.

## 1. Install the tools

Install [Docker](https://docs.docker.com/engine/install/ubuntu/) and make
`docker run hello-world` work without `sudo`. Then:

```sh
sudo apt-get install -y git curl make gcc python3-dev python3-venv python3-tk libgnat-13

mkdir -p ~/ghdl
curl -fsSL https://github.com/ghdl/ghdl/releases/download/v6.0.0/ghdl-mcode-6.0.0-ubuntu24.04-x86_64.tar.gz \
  | tar -xz -C ~/ghdl
export PATH="$HOME/ghdl/ghdl-mcode-6.0.0-ubuntu24.04-x86_64/bin:$PATH"

python3 -m venv ~/vesta-venv
. ~/vesta-venv/bin/activate
python3 -m pip install "cocotb~=2.0" "librelane==3.0.5"
```

In a new terminal, repeat the `export` line and the `activate` line.

## 2. Get the source and test the core

```sh
git clone https://github.com/maxxseminario/VestaRV.git
cd VestaRV
make -C kits/sky130/sim
```

The summary must show two tests and no failure.

## 3. Convert the VHDL

```sh
cd kits/sky130
./synth.sh
```

This writes `src/vesta.v`, with the clock gate replaced by a sky130 cell.

## 4. Make the layout

```sh
python3 -m librelane --dockerized --pdk-root "$HOME/.ciel" config.yaml
```

The first run downloads the image and the PDK. Results go to `runs/<tag>/`.

## 5. Check and view it

```sh
python3 check_metrics.py runs/<tag>/final/metrics.json
sudo apt-get install -y klayout
klayout runs/<tag>/final/gds/vesta.gds
```

The layout is good only if `check_metrics.py` prints `PASS`. Do not judge it from the
log: the timing printed during the run covers one corner. It does not cover
[slew and capacitance](README.md#open), which still have violations.

To free the disk, delete `kits/sky130/runs/`, `~/.ciel`, `~/ghdl` and `~/vesta-venv`, and remove
the LibreLane image with `docker rmi`.

[`README.md`](README.md) explains the settings, [`kits/README.md`](../README.md) what a kit
for another process holds.
