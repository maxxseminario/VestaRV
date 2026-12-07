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

Per period (T, pulse tp, sample lead ts, sampling window W), the event order is fixed
(diagram in `dpv_rf.h`). `dpv_cfg_check()` rejects an edge window that could reach a
sampling window: `pre < ts`, `post + ts + W <= tp`, `post + ts + W <= T - tp`.

## Sampling window (`t_window_us`, default 30 ms)

Each DPV sample (base and pulse) is the mean of every SAR conversion taken back to back
over a 30 ms window that closes `ts` = 5 ms before its edge: pulse window t_p + 15 ms ..
t_p + 45 ms, base window t_p - 35 ms .. t_p - 5 ms. The defaults fit without a timing
change (4 + 5 + 30 = 39 ms <= 50 ms pulse; 11 ms between the end of the low code and the
pulse window). Reason: the noise of a DPV difference is set by the window. On the V3
channel, sigma_dI = 209 pA typ / 243 pA ss at W = 30 ms against the 273 pA budget (B-CH-4),
965 / 1123 pA at 5 ms, and 17 nA for a point sample (`~/work/chip_docs/backlog_out/A7/`).
The conversions must run back to back at an interval of at most 12 us (>= 2500 per
30 ms window, `DPV_WINDOW_N_MIN_30MS`): sigma_dI is 211 / 231 / 254 pA typ at 4.6 / 14 /
20 us and 269 pA at 14 us in the worst corner (ss/ss, 2.125 V, 85 C); with mismatch
(char_20261202_gaps, 100 MC samples) 14 us puts 12 % of worst-corner samples over 273 pA
and 12 us none. `r.n_min` reports the fewest per window.

SAR clock divider: DPV runs with `AFExCR.CLKDIV = 0` (`DPV_SAR_CLKDIV`, owner decision
2026-12-02): 7.35 us per conversion on a tile, >= 4080 per 30 ms window. There sigma_dI is
215 pA typ / 249 pA ss / 251 pA worst c15 corner, and every mismatch MC sample (200 typ, 100
per corner) stays below 261 pA (interpolated between the 6 and 8 us kernels,
`char_20261202_gaps/x/noisemc.json`). The library never writes `AFExCR`: the caller that
enables the site and supplies `hw->convert` must set `CLKDIV = DPV_SAR_CLKDIV` before
`dpv_run`. CLKDIV 1 / 2 (below) are measured for margin only.

Conversion rate (fix of 2026-12-02, owner decision; RTL measurement `rv32ui-p-dpvrat`,
`verification/isa/tests/dpvrate/`). The first loop ran 19.2 / 21.7 / 23.8 us per conversion
at AFExCR.CLKDIV 0 / 1 / 2 on a tile (468 mclk at CLKDIV 0: now_us 218 = mtime / 24
through `__udivsi3`, `sar_cal_apply_q8` + indirect calls ~152, SAR 46, bus ~51). Two
changes, both bit-exact in what they compute:
- `window()` reads the clock once per `DPV_WIN_POLL_N` (8) conversions while twice the last
  block's duration still fits before the close, and after every conversion in the tail, so
  the close is the per-conversion rule exactly (no conversion starts after a read at or past
  t_end). Only a stall longer than the tail inside one block (an ISR) can overrun, by at most
  7 conversions, inside the 5 ms lead. The sparser tail moves the window's time centroid by
  about one block (~65 us of 30 ms on a tile).
- `dpv_seq_convert` reads a 2 KiB int16 table, `lut[c] = sar_cal_apply_q8(sc, c) - 256 c`,
  built once per `sar_cal_t` with `dpv_seq_lut_build()` and passed in `r.lut_d` (NULL keeps
  the per-conversion call). Cost: 2048 B RAM (caller-owned) and 5.9 ms at mclk 24 MHz
  (140 836 mclk on RTL; `dpv_seq_lut_check()`, the on-target proof, 139 807 mclk). Proof: the host
  test compares the table path with `sar_cal_apply_q8` for all 65536 convert values (every
  12-bit code, 64 aliases of each 10-bit code) under 505 weight sets (identity, none, a fit,
  500 random and 4 all-edge sets inside sar_cal's tolerance): 0 differ; one corrupted entry
  is caught at 6 codes x 2 corruptions; a 30 ms window run is bit-identical with and without
  the table. On RTL the table is checked against `sar_cal_apply_q8` for all 1024 codes and a
  one-entry corruption is named.
Result (RTL, CastaliaBPt tile hart 1, mclk 24 MHz, W = 2 ms so the tail is included: an upper
bound for 30 ms): 7.35 / 9.57 / 11.30 us per conversion at CLKDIV 0 / 1 / 2, >= 4080 / 3135 /
2655 per 30 ms window (was 19.2 / 21.7 / 23.8 us); dpv_seq_convert 133 mclk (was 249). `W = 0` restores the legacy point sample. The close time is fixed to the edge, so late
service only shortens a window; the conversion count reaches the caller. Events execute in order, so a late
service can only shorten the pre-edge lead. Keep the measured interrupt latency well below
`edge_pre_us`. Hardware edges from the swap engine (`CR.SWAPEN`) are not covered: the
engine toggles VP/VP2 at conversion boundaries that firmware does not see. If it is used,
schedule the TIA writes from the same conversion count.

## Files

- `dpv_rf.h`, `dpv_rf.c`: configuration, event generator (`dpv_event_get`, no table),
  blocking reference runner `dpv_run(cfg, hooks)`. Hooks: `now_us`; window mode
  `convert` (one conversion on SARADC_SEL = 0) and `window_done(k, phase, mean, n)`;
  point mode (W = 0) `sample`. The window mean is a rounded shift-subtract divide
  (`dpv_mean_round`). Builds for rv32iac with no divide. Multiplies need libgcc
  `__mulsi3` at link time.
- `test/dpv_rf_host_test.c`: host test against a mock clock and mock MMIO. It checks that
  every DAC write falls inside the edge code, that every sample or window conversion is at
  the measurement code, the minimum lead, tail and sample gap, the window span, count and
  mean (against a time ramp), point and legacy modes, and that invalid windows are rejected.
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

Readout: `dpv_run(cfg, {.now_us = dpv_seq_now_us, .convert = dpv_seq_convert,
.window_done = dpv_seq_window_done, .ctx = &r})`. Each sample is the mean of the
conversions in its 30 ms window, each through `sar_cal_apply_q8` (or the same values from the
`dpv_seq_lut_build` table in `r.lut_d`, the production path); difference k = base -
pulse (Q8 SAR LSB), then `dpv_cal_correct_k`; `r.n_min` reports the fewest conversions in
any window. Point mode (`t_window_us = 0`, `.sample = dpv_seq_sample`) keeps the 2^`lg_box`
back-to-back burst. Pairs outside every K5b window are counted in
`r.n_uncov` and left raw. CALINT full chain (|m|+3sd, N=90, DMM): CA-125 0.13, HE4 0.11,
CA19-9 1.00, CEA 0.21 %; on-chip K5b: HE4 0.44 % (goal 0.476), so the DMM stays at test.

## CV-mode R_F DC calibration (`cv_rf.h`, `cv_rf.c`, K3b)

Evidence: `~/chips/castalia/simruns/char_20261129_cv_rfcal/RUNLOG.md`. Owner decision 2026-11-29:
close the CV chord error in firmware, no silicon change.

At low ladder codes the ten closed bypass T-gates are 1.65 kOhm of R_F(0) = 19.65 kOhm, and their
R_on rises with V_OUT. At N = 0 the +-25 uA chord departs +9 % (typ, +16 % worst corner) from the
small-signal R_F(0); one gain per code (K3) leaves several %.

- **Measurement.** Test only, no sample on the electrodes (`no_sample`). The tester SMU forces
  I_j = j I_FS / m (j = -m..m; m = 6 at N = 0, 4 above) into the WE pad, the channel reads V_OUT on
  ADCSEL 0 through `sar_cal_apply_q8`. Each level is 8 dither sub-levels (+-1 LSB of current,
  nominal R) x 512 conversions; the zero is read first and last (drift check, 1 LSB).
  No on-chip element gives an absolute current: the ladder and the internal reference resistor
  are +-35 % poly, so the SMU is the reference. The SAR's gain and INL cancel because the same
  converter reads the calibration and the measurement.
- **Codes.** CV ranges N = 0 (I_FS 25 uA), 12 (5.36 uA), 42 (1.81 uA) by default
  (`CV_RF_CODES_DEF`); I_FS(N) = 25 uA x 19.65 k / R_nom(N) unless given. Up to 4 codes.
- **Readout.** `cv_rf_apply(t, code, y_q8, &i_pa)`: chord form. Point j has chord
  R_j = |dy_j| / I_j; R is interpolated linearly in |dy| and I = |dy| / R. The chord is nearly
  linear in V_OUT where V(I) is not, so 4 points per polarity suffice. m = 1 is the K3 two-point
  constant with one gain per polarity. At N = 0 the chord peaks mid-scale (NMOS-to-PMOS handover
  in the T-gates), which m = 4 straddles: 1.0 % at ss/2.25 V/0 C, 0.47 % at m = 6.
  Returns 2 past +-I_FS (end segment extrapolated), 1 for a
  code not in the table. `cv_rf_set_zero()` takes a power-up forced-zero reading.
- **Window clip.** At AVDD -15 % with a slow ladder the +-25 uA levels leave the ratiometric SAR
  window (code 1023); `cv_rf_calibrate` re-measures that code once at 3/4 I_FS
  (`CV_RF_F_REDUCED`) and drops it if it still clips.
- **Storage.** 8-byte header (magic "K3", version, n, AVDD, Fletcher-16) + (10 + 4 m) bytes per
  code: 94 bytes per channel (N = 0 at m = 6, N = 12 and 42 at m = 4).
- **Test time.** Per code (2 m + 2) x 8 sub-levels of 512 conversions (1.917 us): N = 0 112 SMU
  settles + 0.11 s, N = 12/42 80 settles + 0.08 s each. At 1 ms SMU settling, 0.54 s per channel.
- **Sequence.** After `dpv_seq_calibrate()` (which supplies the SAR weights `sc`):
  `cv_rf_calibrate(base, &cfg, &hw, &sc, &tab)`; failed codes are left out (`CV_RF_W_CODE`).
  Leaves the SMU at 0, AFExMUX at reset, AFExTIA at the last code.

## Build

- `make all` (= `make obj test`): rv32iac objects with -Werror, a `-nostdlib` link of the
  whole API against libgcc (fails on hardware mul/div or an unresolved symbol; `memcpy`/
  `memset` come from the tile runtime, stubbed in `test/link_stub.c`), then every host test
  (dpv_rf, dpv_cal, sar_cal, dpv_seq, cv_rf). HOSTCC defaults to the conda gcc if present.
- `sar_cal.mk` is retired (folded into the Makefile).

## EIS I/Q demodulation (`eis_demod.h`, `eis_demod.c`)

The EIS readout in firmware (owner decision 2026-09-05: EIS is the ordinary potentiostat driven
with a square-wave potential, demodulated by the channel hart; no EIS hardware). Before this file
only the calibration step (`eis_cal`) existed.

- **Excitation and sampling.** The AFE2 swap engine (`CR.CONT` + `CR.SWAPEN`) alternates
  A_Dac_Vp between `DACVP.VP` and `SWAP.VP2` every `SWAP.PERIOD + 1` conversions, and `START`
  restarts it in phase 0. The excitation period is exactly P = 2 (PERIOD + 1) conversions, so
  sampling is coherent by construction, and a v_RE sweep and a v_OUT sweep (one converter per
  site, ADCSEL switched) see the same excitation phase at sample k. Conversion period
  2 (CLKDIV + 1)(16 + SAMPLESTEP) mclk; f = f_mclk / (period x P).
- **Demodulation.** Full-period reference of P (cos, sin) Q15 pairs, built per frequency from a
  257-entry quarter-wave table at the exact phases floor(k 2^32 / P); entries k and k + P/2 are
  exact negatives, so a dc level (and the 512 code offset) gives exactly 0 over whole periods.
  `eis_demod_afe2_sweep()` reads DATA (VALID), pops with a write-1 to SR.DRDY, and does two
  16x16 multiplies into int32 partial sums, folded into int64 every 128 samples (no overflow at
  full scale). Hot path 15 instructions per sample, no divide. FIFO overflow or READY timeout
  voids the sweep (return -1).
- **Finish.** I = 2 sum(x cos) / (N A), Q = 2 sum(x sin) / (N A) in codes (Q16), phasor
  V = I - jQ; V_RE / V_OUT in Q30; Zf = Rf / (1 + j w Rf C_F); Zm = -(V_RE / V_OUT) Zf;
  `eis_cal_apply`. Integer only; eight 64-bit divides per point through a local shift-subtract
  `udiv64` (libgcc's `__udivdi3` + `__umoddi3` are 2.6 KiB of the 8 KiB TCM).
- **A sampled square wave is not 4h/pi.** Its aliased harmonics are part of the samples: the
  exact bin-1 value of a low-then-high period of half step h is |V| = (4h/P) / sin(pi/P) at phase
  90 + 180/P deg (P = 40: 127.455 codes for h = 100, vs 4h/pi = 127.324). Over v_RE / v_OUT
  the factor cancels.
- **Limits.** P even, 4..4096, table 4P bytes (caller). At CLKDIV 15 / SAMPLESTEP 15
  (24.2 kS/s) a 512-pair table reaches 47 Hz; lower frequencies need decimation, not implemented.

Host test (`make -f eis_demod.mk all`; `obj` also link-checks rv32iac_zmmul against libgcc only),
against a double reference:

| check | result |
|---|---|
| quarter-wave sine, 2^20 phases | max 1.054 LSB (Q15); exactly odd |
| tables, every even P 4..4096 | sum cos = sum sin = 0 exactly; entries within 1.053 LSB |
| 600 random sines (P 4..510, M 1..8, harmonics 2..7, noise <= 8 LSB rms) vs double DFT of the same codes | max \|dI\|, \|dQ\| 0.0028 codes (0.26 of the bound), \|V\| 1.2e-5 rel, phase 7.5e-4 deg |
| clean sines vs the true phase (code rounding included), amplitude >= 100 codes | 0.034 deg |
| square wave P 4..4096 vs (4h/P)/sin(pi/P), 90 + 180/P deg | 0.001 codes, 7.7e-5 deg |
| square waves at 3f, 5f, 7f (50/30/20 codes), 4 whole periods | 9.7e-5 codes on bin 1; over 4 periods + 37 samples 4.34 codes (negative control) |
| dc over whole periods | exactly 0 |
| full scale, N = 2^20 | exact sum |
| ratio, Zf, Zm, Z (2000 random Rf 19.65 k..1.93 M, f 1 Hz..20 kHz) | rel error Zf 2e-8, Zm 8e-7, Z 3.8e-7 |
| reference one sample late (negative control) | 9.0 deg phase error, caught |

RTL (`verification/isa/tests/eisdemo`, `rv32ui-p-eisdemo`, CastaliaBPt + afeSarDco stage,
behavioural, Xcelium; tile hart 1 on AFE2 site 0, hart clock = mclk 24 MHz). Stimulus: the
behavioural converter in ctl echo (`ADCSEL = 14`, a model convention: on silicon select 14 is
ground) returns control window ATPSEL, so the swap-engine square wave comes back through the real
AFE2 sequencer, FIFO and READY capture: window 3 = A_Dac_Vp[11:2] (412 / 612) is "v_RE", window 2
(A_Dac_Vp[1:0], VPEN, VCM[11:5]: 384 / 128, anti-phase) is "v_OUT", whose sweep starts one sample
later (a known 360/P deg delay; echo has no phase of its own). Expectations: exact double DFT of
those sequences (`gen_expected.py`). PASS; the negative control `rv32ui-p-eisneg` (reference one
sample late) FAILS. Measured:

| point | f | P x M (settle) | rate | \|V\| err | phase err | Zm, Z err | cycles / point | time / point |
|---|---|---|---|---|---|---|---|---|
| 1 | 5 kHz | 40 x 8 (1) | 200 kS/s | -7.7 / -8.6 ppm | <= 5e-5 deg | 0.9 / 1.0 ppm | 97 783 | 4.07 ms |
| 2 | 1 kHz | 150 x 2 (1) | 150 kS/s | -4.0 / -3.8 ppm | <= 1e-5 deg | 0.2 ppm | 165 075 | 6.88 ms |
| 3 | 200 Hz | 150 x 1 (0) | 30 kS/s | -4.0 / -3.8 ppm | <= 1e-5 deg | 0.2 ppm | 263 010 | 10.96 ms |

Per point: reference build 94..110 cycles per entry (4 410 at P = 40, 14 121 at P = 150), two
sweeps of (settle + M) periods (the excitation sets their length), finish 5 983..6 140 cycles
(5 528..5 679 instructions, CPI 1.08, 0.25 ms). Sample loop: MAC alone from RAM 15.6..16.6
cycles and 12.3 instructions per sample; with the AFE2 poll / pop at the converter's fastest
setting (32 mclk, 750 kS/s) 33.6 cycles and 15.6 instructions per conversion, CPI 2.2, no
overflow in the final build (an earlier code placement overflowed at 32 mclk and kept up at
36 mclk = 667 kS/s). So the loop's own work is ~32..34 cycles per conversion: 28 % of the
period at 200 kS/s, 21 % at 150 kS/s, 4.2 % at 30 kS/s (the rest is polling). Size:
`eis_demod.o` .text 2 798 B + .rodata 514 B, no .data / .bss; RAM: table 4P B, accumulator 24 B,
stack <= ~400 B for the whole chain (-fstack-usage).
