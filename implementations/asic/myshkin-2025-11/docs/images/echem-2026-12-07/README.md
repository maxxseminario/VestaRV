# Myshkin AFE: electrochemical measurements (2026-12-07/08)

Three-electrode cell on the Myshkin test PCB, driven by the on-chip potentiostat. The cell was expected to
draw about 10 µA. Each sample is read by **both** converters back to back: the 10-bit SAR ADC and the
12-bit dual-slope ADC (DSADC).

> **Voltage scale corrected (2026-12-08).** The board's analog supply is **2.5 V**, not 3.3 V. Every potential
> on this page is now code × 2500/16384 mV (0.153 mV per code). The key figures and the 60 kΩ and exploration
> sets were redrawn on this scale. The "Earlier detail plots" at the bottom still have 3.3 V axes:
> multiply their mV values by 0.758.

**Cell wiring:** the working electrode (WE) is tied to ground. Only the REV_POT DAC output is buffered to
the reference electrode, so `VCM` sets the ADC window and does not set the cell voltage.

**Operating point for the key results (re-run 2026-12-08, 08:01–08:14):**
- `VCM` = 1.25 V (code 8192), mid-supply, for both ADCs.
- DSADC integration resistor at its largest trim (`BIAS_RIN_DSADC` = 63).
- TIA gain 0x1FFFF: all feedback resistors shorted, the lowest gain.
- `RAMPNUM` 4095.
- Every potential is kept at or below 1.25 V nominal (code 8192). Above about 1.3 V, water electrolyses and
  bubbles spoil the measurement. `echem.py` and `echem.c` refuse such settings.

**Units:**
- Current is in ADC counts above the converter's resting level, so up means more current. There is no µA
  scale yet.
- Potential is the nominal REV_POT DAC output, not a measured RE potential.

## Key results (TIA 0x1FFFF, `VCM` 1.25 V)

Each figure shows the **SAR ADC (10 bit)** on the left and the **dual-slope ADC (12 bit)** on the right.
Both panels come from the **same runs**: every sample is read by both converters, back to back. All runs
in this section were taken back to back.

**1. Clean cyclic voltammetry.** 13 mV/s, 25 conversions per point, 2 cycles. Blue is the forward sweep
(E decreasing, the first direction), orange is the reverse. The two cycles lie on top of each other. The
onset is about 700 mV (SAR) and 716 mV (DSADC). Both ADCs stay in range down to 250 mV: the SAR reaches
about 500 counts above rest (nearly its full 10-bit scale) and the DSADC about 3850.

![Clean CV](key_0_cv_clean.png)

**2. Chronoamperometry: the on-chip potentiostat controls the cell.** Both ADCs read the same three steps
(660 / 640 / 620 mV, from a 916 mV rest). There's no current at rest, and a deeper step gives more current.
Each step gives a fast spike, then a steady current that creeps up slightly over 20 s.
- SAR steady: 315 / 358 / 385 counts.
- DSADC steady: 3056 / 3242 / 3356 counts.

![CA steps](key_1_ca_steps.png)

**3. The response depends on scan rate.** From 38 to 153 mV/s, the gap between the two sweep directions
grows from 47 to 119 counts (SAR) and from 210 to 759 (DSADC). A plain resistor wouldn't do this. The
19 mV/s run (77 / 679) doesn't fit the trend. It was the first run after the map, so the cell was probably
still settling; it's shown as measured. Grey bands mark where an ADC is past the top of its range.

![CV scan rates](key_2_cv_scanrates.png)

**4. CA and CV agree near the plateau.** At 620 mV the CA steady current lands on the CV curve. At 640 and
660 mV, on the steep part of the wave, it sits 30–60 SAR counts above the curve.

![CA vs CV](key_3_ca_vs_cv.png)

**5. The two on-chip ADCs agree** (r = 0.999 on the same samples, from the map at the same settings), so
the result isn't an artifact of one converter. Near the onset only the DSADC sees the current.

![ADCs agree](key_4_adcs_agree.png)

### Comparison: same tests at `VCM` 0.95 V (code 6206)

Taken on 2026-12-07, when code 6206 was thought to be 1.25 V (the supply was assumed to be 3.3 V).
- The onset is nearly the same (about 690 / 710 mV), consistent with `VCM` not setting the cell voltage.
- The ADC range is smaller. The SAR stops about 300 counts above rest, and the DSADC goes past the top of
  its range below about 370 mV.
- CA steps to 644 / 625 / 606 mV: SAR steady 64 / 171 / 193, DSADC steady 1548 / 1974 / 2052.

![Clean CV, 0.95 V](vcm095_key_0_cv_clean.png)
![CA steps, 0.95 V](vcm095_key_1_ca_steps.png)
![CV scan rates, 0.95 V](vcm095_key_2_cv_scanrates.png)
![CA vs CV, 0.95 V](vcm095_key_3_ca_vs_cv.png)
![Showcase, 0.95 V](vcm095_showcase.png)

## Same tests with one 60 kΩ TIA resistor (0x1FFFE)

The same CV, scan-rate and CA tests, run back to back with one 60 kΩ feedback resistor switched in.
Everything else as in the 0.95 V comparison set (`VCM` 0.95 V, `RIN` 63); not yet repeated at 1.25 V.
- **Onset moves down** to about 610 mV (DSADC) and 480–520 mV (SAR), compared with about 710 / 690 mV
  at 0x1FFFF.
- **Clean CV** at 10 mV/s, 700 → 250 mV.

  ![Clean CV, 60 kΩ](tia60k_key_0_cv_clean.png)
- **Scan rate:** the gap between sweep directions is much larger than at 0x1FFFF. From 25 to 197 mV/s it
  grows from 115 to 296 counts (SAR) and from 439 to 2006 (DSADC).

  ![Scan rates, 60 kΩ](tia60k_key_2_cv_scanrates.png)
- **CA steps** to 350 and 300 mV give steady levels of 13 / 77 (SAR) and 1362 / 1608 (DSADC). A third step,
  to 325 mV, failed to upload and isn't shown.

  ![CA, 60 kΩ](tia60k_key_1_ca_steps.png)
  ![CA vs CV, 60 kΩ](tia60k_key_3_ca_vs_cv.png)
  ![Showcase, 60 kΩ](tia60k_showcase.png)

## Exploration around the dashboard GUI's settings (2026-12-08, 06:08–06:48)

An unattended run of 32 maps, CVs and CA steps (`explore.py`) at the settings last used in the dashboard GUI:
- `VCM` 1.25 V (code 8192), TIA 0x17FFF (one 60 kΩ resistor), `RIN` 26.
- Potentials 0–900 mV.

One parameter was varied at a time. All 32 runs completed; one CA step needed a second upload attempt.
A **map** holds each potential and averages before reading, so it shows the settled response. A **CV** sweeps.

**GUI settings exactly** (DSADC in continuous mode with ATPSEL, as the GUI ran it), and the same point with
both ADCs:

![GUI map](explore/gui_exact_map.png)
![GUI CV](explore/gui_exact_cv.png)
![Base map](explore/base_map.png)
![Base CV](explore/base_cv.png)

**TIA gain changes the CVs but not the settled maps.** This is the main finding.
- In the CVs, the TIA code moves the onset a long way: all shorted about 720 mV, one 60 kΩ about 640 mV,
  two 60 kΩ about 600 mV, 1 MΩ about 280 mV.
- In the maps, all five codes give practically the same curve on both ADCs.
- So the gain setting doesn't scale the settled reading. It changes how fast the reading follows a sweep,
  like a slower time constant. On a CV that looks like a shift.
- This suggests the settled reading isn't simply cell current × Rf. A resistor dummy cell (test #1 in the
  [test plan](TESTPLAN.md)) or a probe on the TIA output is needed to find what the ADCs actually read.
- The two single-60 kΩ codes (0x1FFFE, bit 0, and 0x17FFF, bit 15) gave nearly the same results.

![TIA map](explore/tia_map.png)
![TIA CV](explore/tia_cv.png)

**`RIN` (15–63) makes almost no difference** at this `VCM`. 63 lets the DSADC read slightly further before it
saturates.

![RIN map](explore/rin_map.png)

**`VCM` changes the reading, not the cell.**
- 1.25 V (code 8192, the GUI value) gives the largest DSADC signal.
- 1.40 V lets the SAR see current from about 510 mV, compared with about 460 mV at 1.25 V.
- 0.95 V (code 6206) gives the smallest signal on both ADCs. The key results now use 1.25 V.

![VCM map](explore/vcm_map.png)

**Scan rate:** the gap between sweep directions grows steadily from 25 to 200 mV/s on both ADCs.

![Scan rate CV](explore/rate_cv.png)

**CA:** steps from 900 mV to 600 / 500 / 400 / 300 mV give four cleanly separated levels, each decaying smoothly.
- DSADC steady: about 1830 / 2670 / 2950 / 3220.
- SAR steady: about 100 / 270 / 330 / 380.
- The two deepest steps are past the top of range for the first 2–5 s.

![CA steps](explore/ca_steps.png)

**Drift:** the base map was repeated 36 minutes later.
- The DSADC reading at 400 mV rose from 1388 to 1790 (+29%).
- The SAR reading at 400 mV rose from 15 to 89.
- The onset moved by about 20–50 mV.

The cell is still changing over tens of minutes, so only runs taken back to back should be compared directly.

![Drift map](explore/drift_map.png)

## How the operating point was chosen
**One `VCM` for both ADCs.** `VCM` sets the ADC window. Earlier runs gave each ADC its own `VCM` (SAR 6000,
DSADC 13000), which made their onsets differ by about 75 mV, so those runs were replaced. `VCM` is now at
mid-supply (1.25 V, code 8192), which also gave the most signal in the exploration.

**DSADC integration resistor at its largest trim (`RIN` 63).** I swept all four DSADC trims at fixed
potentials. At large currents the default `RIN` 20 let the integrator saturate: at 580 mV it read 4094 with
a spread of 1104 codes. `RIN` 63 read 3559 with a spread of 18. The other trims (`TC`, `LC`, `RFB`) made
little difference. With `RIN` 63 at `VCM` 0.95 V:

| | resting level | in range |
|---|---|---|
| SAR | 512 | down to about 550 mV; tops out at about 300 counts above rest |
| DSADC | about 38% of full scale (live, varies from sample to sample) | down to about 370 mV at 13 mV/s; spread about 18 codes |

**`RAMPNUM` doesn't extend the range.** The DSADC code is (input ÷ reference) × `RAMPNUM`, so `RAMPNUM`
is the full scale. At 4095 the DSADC rests at about 1565 and clips at 4095; at 3072 it rests at about 1140
and clips at exactly 3072. The fraction of range used is the same, and 4095 gives the most resolution.

## Open findings
- **One current direction only.** On the opposite side of the onset neither ADC shows any current. So either
  the cell passes no current that way or it's blocked before the ADCs (the TRM says the cell current is
  copied through a current mirror). Test #2 in the [test plan](TESTPLAN.md) settles it.
  *Note:* this was first checked by sweeping to 1.8 V nominal, which is above the cell's 1.3 V limit. Those
  sweeps aren't repeated, and no other data on this page comes from them.
- **The TIA gain shifts the response instead of scaling it,** and settled maps don't depend on it at all
  (see the exploration above). For now the counts aren't simply cell current × a fixed gain. A resistor dummy
  cell (test #1) is needed before they can be turned into µA.
- **Drift and history.** The cell current creeps up over minutes, and back-to-back maps at 60 kΩ gave
  different onsets. Each key figure's runs were taken back to back.

## All four results in one figure (SAR, `VCM` 1.25 V, `RIN` 63)
![Showcase](showcase.png)

## Earlier detail plots (`VCM` 1.25 V, code 8192; **axes on the old 3.3 V scale**)

These came before the key results and are kept for reference. Their mV axes are 32% too high: multiply by
0.758 (e.g. 900 mV on these plots is 682 mV).

### The two converters agree
![DSADC vs SAR](adc_cross_map.png)

On the same samples they follow one smooth curve. The DSADC still reads 0–1400 while the SAR sits at its
512 floor (orange points), so the DSADC is better for small currents. The SAR is quieter
(2–20 counts spread) and covers larger currents.

![Map, both ADCs](map_both_adcs.png)

### Cyclic voltammetry
At 50 mV/s on the old scale (38 mV/s actual), 2 cycles, from 6000 down to 1600 codes and back:

![CV both ADCs](cv_both_adcs_50mVs.png)
![CV SAR](cv_duck_sar_50mVs.png)
![CV DSADC](cv_duck_dsadc_50mVs.png)
![CV vs time](cv_time_sar_50mVs.png)

At 25, 50, 100 and 200 mV/s on the old scale (19, 38, 76 and 153 mV/s actual):

![Scan rates SAR](cv_scanrates_sar.png)
![Scan rates DSADC](cv_scanrates_dsadc.png)
![Charging vs rate SAR](cv_charging_vs_rate_sar.png)
![Charging vs rate DSADC](cv_charging_vs_rate_dsadc.png)

### Chronoamperometry
Rest at code 6000 (916 mV) for 5 s, then a step held for 20 s:

![CA step 4400](ca_both_adcs_step4400.png)
![CA step 4200](ca_both_adcs_step4200.png)
![CA step 3800](ca_both_adcs_step3800.png)
![CA labelled](ca_current_sar_step4200.png)
![Cottrell](ca_cottrell_dsadc_step4200.png)
![CA log-log](ca_loglog_sar_step4200.png)

## What all of this shows
- Both converters give the same picture. Timing held at every scan rate (run lengths match to within 1 s).
- At TIA 0x1FFFF there's no current above about 700–720 mV (nominal). Below that, current rises smoothly,
  with **no redox peak**. So no redox couple is visible in this window, and neither converter shows current
  flowing the other way. That second point may be a limit of the front end, but it isn't confirmed.
- The gap between sweep directions grows with scan rate, but not in a clean straight line.
- CA: each step gives a spike that decays in under 0.5 s, then a steady current that creeps up slowly.
  It isn't a diffusion-limited decay (Cottrell R² about 0.87).
- Concentration can't be computed yet. It needs a µA scale (a known resistor in place of the cell) and
  standards of known concentration, or a redox couple with known n, A and D.
