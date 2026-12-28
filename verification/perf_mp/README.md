# Multi-hart performance

Measures the default Castalia with all five harts under Xcelium. Each program boots through the ROM and the SPI flash,
so the arbiter, the tile boundary registers and the CLINT are in the path. A single core with one-cycle memory:
[`../cpi/`](../cpi/README.md). All results are behavioral simulation.

## Run

```sh
cd verification/perf_mp          # /usr/bin/python3.6; MAX_PARALLEL defaults to 4
./fetch_coremark.sh              # pinned EEMBC sources; not in the repo
python3.6 run_mpcpi.py setup     # snapshots in xcelium/riscv_test/perf_mp
python3.6 run_mpcpi.py sweep     # CPI per instruction class while other harts load the bus
python3.6 run_mpcpi.py negctrl   # added bus delay and extra instructions, which the results must show
python3.6 run_irqlat.py matrix   # interrupt latency
python3.6 run_flat.py setup; python3.6 run_flat.py all   # the same programs with one-cycle memory
python3.6 run_bench.py plan all  # CoreMark and Dhrystone
python3.6 run_par.py sweep       # one job split over 1 to 5 harts
python3.6 run_par.py report      # speedup, efficiency, IPC
python3.6 check_results.py results/mpcpi.json t1_lw_n0   # against expected_mp.json
```

Results go to `results/`. Setup needs:

- `ARM_IP_RAM.vhd` and `ARM_IP_ROM.vhd` in `hdl/common/sim` or in `VESTA_SIMHDL`; they are not in the repo;
- `software/bootrom_mp/bin/rom.rcf`, built with `make -C software/bootrom_mp`;
- the Verilog model of the pads, `VESTA_PAD_MODEL` in `cdspaths.sh`.

## Files

| File | Role |
|---|---|
| `layout.py` | Addresses that the harness uses in shared RAM, from the resolved configuration |
| `perf_mon.vhd`, `perf_top.vhd` | Monitor beside `riscv_tb`: prints, arbiter wait per hart, interrupt timing, added delay (`STALL_D`) |
| `gen_*.py`, `run_*.py` | Generators and runners of the measurements above |
| `rt/`, `coremark/`, `compose.py` | Startup code, ports, linker scripts, flash image writer |
| `rt/par_kern.c` | Parallel kernels: FIR, boxcar, histogram; checked against a Python model |
| `check_results.py`, `expected_mp.json` | Exact check of the rows without contention |

The harness keeps its words in the top 2.25 KiB of the shared RAM. `run_bench.py` checks that no image overlaps them.

## Rules

- The counters are `mcycle`, which counts stalls, and `minstret`. `mhpmcounter*` read 0 in this configuration.
  Interrupt latency comes from `perf_mon`.
- A kernel is 32 copies of an instruction minus an empty loop, word-aligned, without compressed instructions except in
  `*16`.
- **A changed address can change the size of an instruction and move a hot loop**, which moves the score. Compare the
  disassembly before you compare two results.
- An idle hart makes no bus traffic.
- LR/SC kernels on one word make a fixed number of attempts and count failures. A retry loop may never end.
- `crt_mp.S` switches hart 0 to standard interrupt delivery before a tile runs. The ROM leaves it in legacy delivery,
  where the interrupt from a finished tile would jump into the program.
- Tile programs are built for rv32iac, without the multiplier. `__mulsi3` loops over its second operand, so put the
  constant there, or the work depends on the data.
- Parallel run time is from the first start to the last end on the common clock.
- The runner stops a simulation whose instruction counts stand still. The monitor log of a stopped run lacks its end.
- Do not use `spi`, `uart`, `timer` or `gpio` in an image name: `riscv_tb` changes the pins for them.

## Limits

DMA and the debug module share the arbiter and are idle here. Numbers with contention depend on the phase of the
round-robin and are not checked. No gate delays, no silicon.
