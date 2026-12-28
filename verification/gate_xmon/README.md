# X monitor for gate-level simulation

`xmon.sv` watches the five clock and reset outputs of SYSTEM0 in the gate netlist: `mclk_out`, `smclk_out`,
`resetn_sys`, `clk_hfxt_out` and `clk_lfxt_out`. If all of them stay X for 1 µs, the chip is dead, and the monitor ends
the run with `XMON COLLAPSE` instead of waiting for the watchdog of the bench. That saves 10 to 90 minutes per test with
SDF.

- The first X prints the signals, the clock selects, the reset state and the last 32 transitions, in order.
- A recovery is reported and does not end the run. A clean run ends with `XMON SUMMARY first-X events=0`.
- The monitor is bound with `bind_xmon.sv`, because Xcelium 20.09 crashes on a VHDL external name that points into a
  Verilog netlist. Neither the bench nor the netlist changes.

| File | Role |
|---|---|
| `xmon.sv`, `bind_xmon.sv` | The monitor and its bind; put both in the cell list before `riscv_tb_gate.vhd` |
| `run_gate_suite.sh.b23.patch`, `xrun_one.sh.b23.patch` | Add the monitor to the local gate runners: second top `bind_xmon`, a time limit per test (`ROW_TIMEOUT_S`, 10800 s), the grades `XCOLLAPSE` and `WALLTIMEOUT`, and `xmon_firstx=N` in the results |
| `run_gate_suite.sh.rowtcl.patch` | On top of the first one: a row can name its own Tcl harness and is then graded on the verdict of that harness |
| `rows_gate.txt` | The regression, 33 rows of the form `<test> [<harness.tcl>]` |
| `dbg_shfetch_gate.tcl` | Harness of `dbgshfmp`: halt requests while harts execute from shared memory |
| `riscv_tb_gate.wgpio_loopback.b11.patch` | GPIO4/5 loopback from the bench template. A bench copy without it fails `wgpio` |
| `riscv_tb_gate.negctrl.b23.patch` | Negative control: removes the pull-ups of the UART RX pads, so that they float to X |
| `harness.conf`, `cell_list_fp22b.txt`, `rows_b11.txt`, `rows_biasg.txt`, `run_b11.sh` | An example harness, for the chip cut `fp22b` |
| `results/` | Recorded results |

## Use

The gate runners and netlists are in the local `xcelium/` and `innovus/` trees, not in git. In a harness folder there:

1. Apply the patches to a **local copy** of the runners, never to the shared one that other harnesses link to.
2. Write the tile netlist with `gen_gate_tile_v.py`, and one SDF command file per view with `gen_gate_sdfcmd_chip.sh`.
3. Copy the cell list and expand its variables (`$VESTA_PAD_MODEL`, `$VESTA_STDCELL_MODEL`, `$VESTA_STDCELL_PM_MODEL`,
   `$MYSHKIN_IP`; values in `cdspaths.sh`). Xcelium does not expand them.
4. Run one test, then both views:

```sh
RCFDIR=<images> GATE_SDF=1 TAG=smoke ./xrun_one.sh simple
./run_b11.sh setup 4        # 0.9 V, 125 °C, maximum delays
./run_b11.sh hold  4        # 1.1 V, -40 °C, minimum delays
```

`run_b11.sh setup|hold [MAX_PARALLEL] [ROWS] [RCFDIR]` first checks that the SDF command file names this cut and view.

## Known traps

- **Zero data is not loaded.** `verification/isa/flash_prepend.sh` takes a run of 8 or more zero words for a gap
  between sections. The RTL memory resets to zero and hides this; the SRAM model starts with X, like silicon. A test must
  clear such variables itself, or an X can reach the clock registers and stop the chip.
- The `a0` result of `dbgshfmp` alone proves nothing: the image can pass while tiles are deadlocked. Use the verdict of
  the harness.
