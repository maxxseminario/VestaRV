# Gate-sim clock X-collapse detector (B23) and the fp22b chip gate regression (B11), 2026-11-28

`xmon.sv` is a SystemVerilog monitor bound into the gate netlist's module `MCU` (`bind_xmon.sv`).
It watches SYSTEM0's five clock/reset outputs `mclk_out, smclk_out, resetn_sys, clk_hfxt_out, clk_lfxt_out`
-- the five nets that went X together in the 2026-07-19 collapse -- and ends the run with
`XMON COLLAPSE` 1 us after the group goes X and stays X, instead of letting a dead chip ride 100 ms of
simulated time (10-90 min of wall clock under SDF) to the bench watchdog. The first X prints the
per-signal picture, the clock-mux selects, the reset-chain state and the last 32 transitions of the
group (causal order under SDF); recovery is reported and does not end the run; a clean run ends with
`XMON SUMMARY first-X events=0`.

Why a Verilog `bind` and not a process in `riscv_tb_gate.vhd`: xmelab 20.09 crashes (`*F,INTERR`) on a
VHDL-2008 external name that crosses into a Verilog scope (measured, `riscv_tb_gate.vhd` header, Y12),
so the VHDL bench cannot see inside the netlist. The bind needs no change to the bench or the netlist;
the runner elaborates one extra top.

Lineage: B1's `verification/clock_xcollapse/xmon.sv` (HOLD 20 us, edge-triggered hold check). B23:
HOLD 1 us (the backlog criterion), polled persistence check (an edge-triggered `#HOLD` misses a second X
entry while it waits on the first), transition ring, final summary. Message tokens are identical
(`XMON FIRST-X` / `RECOVERED` / `COLLAPSE`) so one grep reads both kits' logs.

## Files

| file | purpose |
|---|---|
| `xmon.sv`, `bind_xmon.sv` | the monitor and its bind. Add both to the harness cell list before `riscv_tb_gate.vhd`. |
| `run_gate_suite.sh.b23.patch`, `xrun_one.sh.b23.patch` | diffs against `xcelium/riscv_test/chip_pt_c_y42_pnr/{run_gate_suite.sh,xrun_one.sh}` (the chip P&R runners): the extra top `work.bind_xmon` / `-top bind_xmon`; a wall-clock cap per row (`ROW_TIMEOUT_S`, default 10800 s, `timeout -k 60`, graded `WALLTIMEOUT`); rows graded `XCOLLAPSE` on `XMON COLLAPSE`; the results file carries `xmon_firstx=N` per row. Apply to a LOCAL COPY in the harness directory, never to `common/` (every harness symlinks it). |
| `harness.conf`, `cell_list_fp22b.txt`, `rows_b11.txt`, `run_b11.sh` | (`cell_list_fp22b.txt` names the host install prefixes by the `check_gate_files.py` tokens `$VESTA_TSMC65_IP`, `$KIT_HOME`, `$MYSHKIN_IP`; Xcelium does not expand them, so expand them when copying the list into the harness.) The fp22b harness `xcelium/riscv_test/chip_fp22b_b11/` (untracked tree): signoff cut `sym_top_fp22b` xsim.v + tile `out.fp20_ref` de-collided by `gen_gate_tile_v.py`, chip SDF re-scoped onto `mcu0` by `gen_gate_sdfcmd_chip.sh` (both views), image set `../kfq`. `run_b11.sh setup|hold [MAX_PARALLEL] [ROWS] [RCFDIR]` proves the sdfcmd names this cut/view, then runs one view under `RUN_KEY=fp22b_<view>`. |
| `riscv_tb_gate.wgpio_loopback.b11.patch` | the GPIO4/5 loopback of the bench TEMPLATE (`platform/common/hdl_templates/riscv_tb.template.vhd:272-274`, commit 373d12b, 2026-11-06) ported into the pmx-aware gate bench copy, which predates it and therefore fails `wgpio` at gate (`TEST FAILED` at 24.28 ms, no X). With the patch wgpio passes at both SDF views. Owner item: refresh every gate bench copy from the template. |
| `riscv_tb_gate.negctrl.b23.patch` | the negative control: the two weak-'H' UART-RX pulls removed from the bench so the RX pads float X (the 2026-07-20 ROOT-3 origin). Harness copy `chip_fp22b_b11_nc/`. |

## Recipe

    H=xcelium/riscv_test/chip_fp22b_b11
    innovus/common/MCU_castalia_penta_pt_core/gen_gate_tile_v.py \
        innovus/common/MCU_castalia_penta_pt_c/out/MCU_castalia_penta_pt_c.sym_top_fp22b.xsim.v \
        innovus/common/hart_tile_pt/out.fp20_ref/hart_tile_pt.xsim.v $H/hart_tile_pt.pnr_sim.v
    cd innovus/common/MCU_castalia_penta_pt
    for v in setup_analysis_view hold_analysis_view; do
      PENTA_SDF_BASE=MCU_castalia_penta_pt_c PENTA_SDF_DIR=../MCU_castalia_penta_pt_c \
        ./gen_gate_sdfcmd_chip.sh sym_top_fp22b ../hart_tile_pt/out.fp20_ref $v ~/vestarv/$H; done
    cd ~/vestarv/$H
    RCFDIR=../kfq GATE_SDF=1 TAG=smoke_ss ./xrun_one.sh simple      # one row, snapshot in xcelium.d
    ./run_b11.sh setup 4                                             # ss leg  -> gate_results_fp22b_setup.txt
    ./run_b11.sh hold  4                                             # ff leg  -> gate_results_fp22b_hold.txt
    RUN_KEY=fp22b_setup_biasg ./run_b11.sh setup 1 rows_biasg.txt ../kf8   # shbiasg lives in kf8 only

Results and the run record: `~/work/chip_docs/backlog_out/B11/REPORT.md`.
