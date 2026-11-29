# dpv: DPV sequencer with the R_F edge switch

No DPV routine existed in the firmware tree before this one (no `software/`, `verification/`
or `private/analog/software` source writes `AFExDACVP` as a potential program). This directory
is the specification plus a reference implementation.

## Requirement

During differential pulse voltammetry, the TIA feedback code drops to `rf_edge_n` (default
N = 1, 24 kOhm) from `edge_pre_us` (default 1 ms) before to `edge_post_us` (default 4 ms)
after every `A_Dac_Vp` edge. Every sample is taken at `rf_meas_n` (default N = 90,
558 kOhm), so K3 at that code remains the only gain calibration.

Reason: at 558 kOhm A2 returns at most ~2.2 uA, so the ~10 nC C_dl charge of each 50 mV edge
(plus faradaic charge) rails it for 3-17 ms. That delay scales with R_F, so the calibrated
peak still moves -2.4/+3.6 % over the corners. With the edge switch, the residual is
+/-0.19 % (CA-125) and +/-0.03 % (HE4). Evidence: `~/chips/castalia/simruns/char_20261126_checks/dpv_residual.md`
(ideal relay) and `~/chips/castalia/simruns/char_20261127_dpvfix/RUNLOG.md` (real
`anatop_tia_rprog` ladder, 0.6 us level-shifter ramps, 1 us bit skew).

## Registers (afe2.rdl, site s at 0x6C00 + 0x100 s)

| reg | off | use |
|---|---|---|
| AFExTIA | 0x0C | `THEN[9:6] RESEN[5:0]`; `afe2_tia_word(n)` = RESEN n%64, THEN low n/64 bits. One write changes all ten bits in the same clock. |
| AFExDACVP | 0x10 | `VPEN[12] VP[11:0]`, 610.35 uV/code (50 mV = 82 codes) |

## Timing and constraints

Per period (T, pulse tp, sample lead ts), the event order is fixed (diagram in `dpv_rf.h`).
`dpv_cfg_check()` rejects a window that could reach a sample:
`pre < ts`, `post + ts <= tp`, `post + ts <= T - tp`. Events execute in order, so a late
service can only shorten the pre-edge lead. Keep the measured interrupt latency well below
`edge_pre_us`. Hardware edges from the swap engine (`CR.SWAPEN`) are not covered: the
engine toggles VP/VP2 at conversion boundaries that firmware does not see. If it is used,
schedule the TIA writes from the same conversion count.

## Files

- `dpv_rf.h`, `dpv_rf.c`: configuration, event generator (`dpv_event_get`, no table),
  blocking reference runner `dpv_run(cfg, hooks)`. Hooks: `now_us` and `sample`
  (conversion on SARADC_SEL = 0). Builds for rv32iac with no divide. Multiplies need
  libgcc `__mulsi3` at link time.
- `test/dpv_rf_host_test.c`: host test against a mock clock and mock MMIO. It checks that
  every DAC write falls inside the edge code, that every sample is at the measurement code,
  the minimum lead, tail and sample gap, legacy mode, and that invalid windows are rejected.
- `make obj`, `make test HOSTCC=<host cc>`.

## Pulse-amplitude calibration (`dpv_cal.h`, `dpv_cal.c`, K5b)

Spec: `~/work/chip_docs/castalia/dpv_dac_pulse_cal.md`. Evidence: `~/work/chip_docs/backlog_out/DACCAL/`.

The DPV peak moves 1.733 %/mV with the pulse amplitude V(b+82) - V(b), and K5 (offset, step,
droop) does not remove the ladder's local INL across a pulse. At test, `dpv_cal_plan()` picks
the 17 scan pairs (default `half_steps` 8) nearest a marker's expected peak on the assay's own
grid, `dpv_cal_measure()` reads each pair lo-hi-hi-lo through a caller hook (tester DMM on the
ATP pad, or the SAR via `sar_cal`) and stores delta = amplitude - 50049 uV as int16. In use,
`dpv_cal_correct_k()` scales each difference by f(ref)/f(ref+delta) (second order, within 2e-5
of the exact tanh ratio for |delta| <= 1 mV); pairs outside the table return 1 and stay raw.
One window = 8 + 2 x 17 bytes, plus a 16-byte sealed header (Fletcher-16): 58 bytes/channel.

- MUX slots used: `AFExMUX.ATPSEL = 3` and `ADCSEL = 5` are V_PATTERN on the anatop_pixel
  schematic (netlists after 2026-09-23); afe2.rdl carries this map since 2026-11-29.
- The object references `memcpy`/`memset` (struct copy/clear) besides libgcc `__mulsi3`.

## SAR bit-weight calibration (`sar_cal.h`, `sar_cal.c`)

Spec: `~/work/chip_docs/castalia/sar_weight_cal.md`. Evidence: `~/work/chip_docs/backlog_out/SARCAL/`.
ADCSEL = 5 routes V_PATTERN into the SAR; a 700-3400 DAC sweep (16 conversions per code) fits
the ten bit weights and, in joint mode (default, no meter), 11 DAC bit corrections.
`sar_cal_apply_q8(cal, code)` reconstructs a code (10 adds). 60 B per site with a checksum.

## Integration (`dpv_seq.h`, `dpv_seq.c`)

Evidence: `~/work/chip_docs/backlog_out/CALINT/`. `dpv_seq_calibrate()` per site, at test or
power-up and only with no sample on the electrodes (`no_sample` must be set: the sweep drives
the potential program and CONTROLAMP has no enable):
1. `sar_cal_run` on ADCSEL 5 (R3 joint; R2 with `sar_ref_dmm` and a DMM).
2. K5b: `dpv_cal_plan` + `dpv_cal_measure` per marker. Tester DMM on the ATP pad when
   `hw->dmm_uv` is given (production path); otherwise on chip through the calibrated SAR
   with the two K5 anchors (fallback; skipped if step 1 failed).
3. Seal + `dpv_cal_check`. Exit: MUX at reset, DACVP at `park_code`.

Readout: `dpv_run(cfg, {dpv_seq_now_us, dpv_seq_sample, &r})`. Each sample is a boxcar of
2^`lg_box` conversions, each through `sar_cal_apply_q8`; difference k = base - pulse
(Q8 SAR LSB), then `dpv_cal_correct_k`. Pairs outside every K5b window are counted in
`r.n_uncov` and left raw. CALINT full chain (|m|+3sd, N=90, DMM): CA-125 0.13, HE4 0.11,
CA19-9 1.00, CEA 0.21 %; on-chip K5b: HE4 0.44 % (goal 0.476), so the DMM stays at test.

## Build

- `make all` (= `make obj test`): rv32iac objects with -Werror, a `-nostdlib` link of the
  whole API against libgcc (fails on hardware mul/div or an unresolved symbol; `memcpy`/
  `memset` come from the tile runtime, stubbed in `test/link_stub.c`), then every host test
  (dpv_rf, dpv_cal, sar_cal, dpv_seq). HOSTCC defaults to the conda gcc if present.
- `sar_cal.mk` is retired (folded into the Makefile).
