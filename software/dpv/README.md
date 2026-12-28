# dpv: electrochemical readout for the Castalia analog front end

A C library for the hart that runs one analog front-end site: differential pulse voltammetry (DPV), the
calibrations it needs, and impedance spectroscopy (EIS). The readout is integer code for `rv32iac_zmmul` without a
divide instruction; the fits of `sar_cal` and `eis_cal` use soft floating point. Each header describes its method,
formats and return codes.

| File | Contents |
|---|---|
| `dpv_rf` | DPV sequencer that switches the feedback resistor R_F around each potential edge |
| `dpv_seq` | Calibration sequence and calibrated DPV readout |
| `dpv_cal` | Pulse amplitude calibration of the potential DAC |
| `sar_cal` | Bit-weight calibration of the 10-bit SAR ADC |
| `cv_rf` | R_F calibration for cyclic voltammetry (CV) |
| `eis_demod` | I/Q demodulation of a square-wave excitation |
| `eis_cal` | Impedance calibration, the last step of `eis_demod` |

## Build and test

```sh
make all                       # dpv_rf, dpv_cal, sar_cal, dpv_seq, cv_rf: objects, link check, host tests
make -f eis_demod.mk all       # the same for eis_demod
make -f eis_cal.mk all         # the same for eis_cal
tools/bin/bazel test //software/dpv:all     # from the repo root: host tests of dpv_rf and dpv_seq
```

This needs `riscv-none-elf-gcc` and a host compiler (`HOSTCC=`). The link check uses libgcc only and fails on a
divide instruction or a missing symbol. `MARCH=rv32iac` builds for a tile without the multiplier.

## DPV sequencer

During DPV the feedback code is `rf_edge_n` around each potential edge and `rf_meas_n` for every sample. At the
measurement code the amplifier can return only about 2.2 µA, so the charge of a 50 mV edge would saturate it for
3 to 17 ms. That delay changes with R_F over process, and no gain calibration removes it.

| Setting | Default |
|---|---|
| Edge code `rf_edge_n` | 1, 24 kΩ |
| Measurement code `rf_meas_n` | 90, 558 kΩ |
| Low code before and after an edge | 1 ms and 4 ms |
| Period, pulse, sample lead | 200, 50 and 5 ms |
| Sampling window `t_window_us` | 30 ms |

- `dpv_rf.h` has the event order within a period. `dpv_cfg_check()` rejects a setting where the low code could reach
  a sampling window. Late service can shorten a window or the lead before an edge, but cannot change the order.
- Each sample is the mean of all conversions, back to back, in a window that closes 5 ms before its edge.
  `t_window_us = 0` takes a point sample.
- The conversions must be at most 12 µs apart (`DPV_WINDOW_N_MIN_30MS`, 2500 per window) to meet the noise limit of
  273 pA. `r.n_min` reports the fewest in any window.
- **The caller must set `AFExCR.CLKDIV = DPV_SAR_CLKDIV` (0) before `dpv_run()`.** The library never writes `AFExCR`.
- Edges from the hardware swap engine (`CR.SWAPEN`) are not covered.

Conversion time on a tile at 24 MHz, from RTL simulation (`verification/isa/tests/dpvrate/`):

| `CLKDIV` | Time per conversion | Conversions in 30 ms |
|---|---|---|
| 0 | 7.35 µs | 4080 |
| 1 | 9.57 µs | 3135 |
| 2 | 11.30 µs | 2655 |

These rates need the table that `dpv_seq_lut_build()` makes from the SAR calibration (`r.lut_d`, 2 KiB of RAM, 5.9 ms
to build). It gives the same values as `sar_cal_apply_q8()`; `dpv_seq_lut_check()` proves it on the target.

## Calibration

`dpv_seq_calibrate()` runs once per site, at test or at power-up:

1. **SAR weights.** A sweep of the potential DAC fits the ten bit weights. No meter is needed, because the fit also
   solves the DAC corrections.
2. **Pulse amplitude.** For each marker it measures the 17 scan pairs around the expected peak and stores the
   difference from 50,049 µV. A tester meter on the ATP pad (`hw->dmm_uv`) is the production path; without it the
   calibrated SAR reads the amplitude, which is less accurate.
3. **Seal and check.** Then the MUX returns to reset and the DAC to `park_code`.

**Run it only with no sample on the electrodes**, because the sweep drives them. `no_sample` must be set, or the call
refuses. Calibrate with the same start, step and pulse as the assay: a pair outside the table stays uncorrected and
is counted in `r.n_uncov`.

For the readout, call `dpv_run()` with `dpv_seq_now_us`, `dpv_seq_convert` and `dpv_seq_window_done` as hooks.

## CV calibration

At low codes the switches in the feedback ladder make R_F depend on the output voltage, by +9 % at N = 0 and full
current (+16 % in the worst corner). `cv_rf_calibrate()` measures the curve at test and `cv_rf_apply()` inverts it.

- It needs the SAR weights from `dpv_seq_calibrate()`, a tester current source on the WE pad, and no sample. No
  element on the chip is accurate enough to be the current reference.
- Default codes: N = 0 (25 µA, 6 points per polarity), 12 (5.36 µA, 4 points) and 42 (1.81 µA, 4 points).
- A code that leaves the converter range is measured once more at 3/4 current and dropped if it still clips.
- The table takes 94 bytes per channel. Test time is 0.54 s per channel if the source settles in 1 ms.
- `cv_rf_apply()` returns 1 for a code without a table and 2 beyond the calibrated current.

## EIS demodulation

The potentiostat is driven with a square wave by the swap engine, and the hart demodulates the samples; there is
no EIS hardware. `eis_demod_afe2_sweep()` reads one signal, V_RE or V_OUT, over whole periods. The finish computes
`Zm = -(V_RE / V_OUT) Zf` and applies `eis_cal`.

- P, the number of samples per period, is even and between 4 and 4096. The reference table takes 4P bytes.
- A sampled square wave of half step h has the amplitude `(4h/P) / sin(π/P)` at bin 1, not `4h/π`. The factor
  cancels in the ratio.
- The lowest frequency with a 512-entry table is 47 Hz. Lower ones need decimation, which is not implemented.
- A FIFO overflow or a timeout makes the sweep void (return value -1).

The host test compares with a double-precision reference. Its largest errors:

| Check | Error |
|---|---|
| I and Q, 600 random sines with harmonics and noise | 0.0028 codes |
| Phase of a clean sine of at least 100 codes | 0.034° |
| Zf, Zm and Z, 2000 random cases | 8 × 10⁻⁷ relative |

Measured cost on a tile in RTL simulation (`verification/isa/tests/eisdemo/`, 24 MHz):

| Frequency | Samples per period × periods | Rate | Time per point |
|---|---|---|---|
| 5 kHz | 40 × 8 | 200 kS/s | 4.07 ms |
| 1 kHz | 150 × 2 | 150 kS/s | 6.88 ms |
| 200 Hz | 150 × 1 | 30 kS/s | 10.96 ms |

The sample loop takes about 34 cycles per conversion, so it cannot keep up at much more than 667 kS/s. The code is
about 3.3 KiB, and the stack stays below about 400 bytes.
