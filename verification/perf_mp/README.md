# verification/perf_mp: multi-hart performance measurement

Sibling of `verification/cpi/`. That harness is one bare core with one-cycle memory under GHDL; this one runs the real
five-hart default Castalia `MCU.vhd` under Xcelium, booted through the shared ROM and SPI flash like every `sh*` test,
so `mp_arbiter`, the tile boundary registers and the CLINT are all in the path. All results are behavioral simulation.

## Run

```sh
cd verification/perf_mp          # python is /usr/bin/python3.6; MAX_PARALLEL defaults to 4
./fetch_coremark.sh              # pinned EEMBC sources into the run dir (not vendored)
python3.6 run_mpcpi.py setup     # snapshots perf_d0 and perf_d3 under xcelium/riscv_test/perf_mp
python3.6 run_mpcpi.py sweep     # -> results/mpcpi.json
python3.6 run_mpcpi.py negctrl   # -> results/negctrl.json
python3.6 run_irqlat.py matrix   # -> results/irqlat.json
python3.6 run_flat.py setup; python3.6 run_flat.py all   # one-cycle ceiling -> results/flat.json
python3.6 run_bench.py plan all  # CoreMark, Dhrystone -> results/bench/*.json
python3.6 run_par.py sweep       # one job split across N = 1..5 harts (fir, box, hist) -> results/par/*.json
python3.6 run_par.py report      # speedup, parallel efficiency, aggregate IPC/CPI per kernel and placement
python3.6 check_results.py results/mpcpi.json t1_lw_n0   # gate against expected_mp.json
```

Needs the gitignored `ARM_IP_RAM.vhd`/`ARM_IP_ROM.vhd` in `hdl/common/sim`, or the directory named by
`VESTA_SIMHDL` (read only; the ROM path is
retargeted to this tree's `software/bootrom_mp/bin/rom.rcf`, built by `make -C software/bootrom_mp` and checked against
the md5 in `software/bootrom_mp/rom_rcf.md5`) and the pad Verilog model named by `VESTA_PAD_MODEL` in `cdspaths.sh`.

## Files

| File | Role |
|---|---|
| `layout.py` | Every fixed harness address in the shared bulk RAM (run-protocol words, stacks, print window, stats word), derived from `ChipConfig.resolved.json` and cross-checked against `memory.x` |
| `perf_mon.vhd` | Observer beside the testbench (external names): print window (`PRINT_LO`/`PRINT_HI` generics from `layout.py`), per-hart arbiter wait, interrupt timing, heartbeat, and the `STALL_D` injected delay |
| `perf_top.vhd` | Top: `riscv_tb` plus `perf_mon`; one snapshot serves all images, each run's cwd supplies `../rcf/` |
| `gen_mpcpi.py`, `run_mpcpi.py` | Per-class kernels on one hart while others hammer the shared window |
| `gen_irqlat.py`, `run_irqlat.py` | mtimecmp phase sweep over victim instructions, both delivery modes |
| `run_bench.py`, `rt/`, `coremark/` | CoreMark and Dhrystone: port, startup, per-variant linker scripts, flash image composer (`compose.py`) |
| `run_flat.py` | Same binaries on `verification/cpi`'s bench: the flat one-cycle ceiling |
| `run_par.py`, `rt/par_kern.c` | Parallel scaling: ONE job (16-tap FIR, 16-tap boxcar, 64-bin AMO histogram) split by rank across the RUNMASK harts, data in shared RAM or blocked through TCM; graded against a Python reference |
| `check_results.py`, `expected_mp.json` | Exact gate on uncontended rows |

The testbench copy changes two things only, both in `simlib.setup()`: the 100 ms watchdog and the flash model's size.

## Memory layout

The harness's own words live in a 2.25 KiB block at the TOP of the shared bulk RAM (`layout.py`), so they follow
`memory.sharedBulkRamSize`: at 48 KiB (O18) that is `0x1B700`-`0x1BFFF` (READY/GO/DONE, COMMON, PRIVW, IRQ stacks,
the default `.shbss`, then the print window `0x1BB00` + `0x100`*hart and the stats-dump word `0x1BFFC`). Before O18 the
same words sat at `0x1E000`/`0x1F000`, which became unmapped (reads zero) and made every run spin on READY.
`crt_mp.S` and `port.c` take them as `-D` and refuse to build without; `perf_top` has no default for the window.
`run_bench.check_layout()` asserts, per image, that shared text, `.shbss` and staged tile images lie below the block (or
in the NPU staging RAM) and that nothing live overlaps. Several staged tile images stack down from the block.

Code identity is part of the method: an address constant can change an instruction's size, and a 2-byte change ahead
of a hot loop re-aligns it and moves the score. Dhrystone's `Arr_2_Glob` for harts 0-2 keeps its pre-O18 address
(`0x11800` + `0x2800`*h), hart 3's moves to the NPU staging RAM at the same low 12 bits (`0xC000`; `lw_npu` = `lw_sh` =
8.0 cycles uncontended) and hart 4's packs after hart 2's (`0x18F10`). `perf_stats_dump` forces a 4-byte `lui` as the
old `0x1FFFC` needed. Against bf32098 the Dhrystone TCM text is instruction-for-instruction identical and the CoreMark
shared text after `crt_mp.S` is identical, shifted by +12 bytes (word alignment kept).

## Method rules

- `mcycle` and `minstret` are the counters: `mcycle` is on free-running mclk, so stalls count. Zihpm is off in the
  shipped configuration, so `mhpmcounter*` read zero and are not used. Interrupt latency cannot be taken from them and
  comes from `perf_mon`.
- Kernels are 32 copies against an empty loop in the same memory; `.option norvc` except `*16`, word-aligned.
- An idle hart issues no shared traffic (parked in ROM, or `extinguish`/WFI), so "0 others" is a true zero.
- Same-word LR/SC kernels use fixed attempts and count failures. A retry loop does not terminate when SC is starved.
- Long runs: `perf_mon` reports retires per hart every 4M cycles (`HB` lines in `xmsim.log`). `simlib.sim` kills a run
  whose counts stop moving, and `budget_s` comes from the recorded cycle estimate in `run_bench.PLAN`.
- Hart 0 leaves the ROM in legacy IRQ mode, where an msip vectors through IVT slot 83 = `0x814C`, inside the TCM
  text of every image here. A tile that finishes first pokes msip[0], so `crt_mp.S` switches hart 0 to standard
  delivery (`csrw 0x7C0, x0`, `mstatus.MIE` = 0) before any tile runs. Without it hart 0 trap-loops at a constant PC.
- Parallel wall time is first start to last end on `perf_mon`'s global mclk stamps; per-hart `mcycle`/`minstret`
  give the aggregate IPC. The tiles have no M: `__mulsi3` loops over the bits of its second operand, so the
  constant goes there, or the work per rank becomes data dependent.
- A run `simlib.sim` kills loses `perf_mon.log`'s buffered tail: an empty log does not mean no stores.
- Do not name an image with `spi`, `uart`, `timer` or `gpio`: `riscv_tb` keys pin shorts on the file name.

## Limits

DMA and the debug module are arbiter masters too (N=7) and stay idle here. Contended numbers depend on round-robin
phase, so they are not gated. Not silicon, no SDF timing, no bus-level jitter from real clocks.
