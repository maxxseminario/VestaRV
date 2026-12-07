# Myshkin AFE: electrochemical measurements (2026-12-07)

Three-electrode cell on the Myshkin test PCB (expected about 10 µA), driven by the on-chip
potentiostat. Each sample was read by **both** converters back to back: the 10-bit SAR ADC and the
12-bit dual-slope ADC (DSADC), switched with AFE_CR.ADCSEL. TIA gain 0x1FFFF (lowest) unless noted.

**Units:**
- Current is in ADC counts above the converter's floor, so up means more current. There is no µA scale yet.
- Potential is the nominal REV_POT DAC output (code × 3300/16384 mV), not a calibrated WE-vs-RE potential.

> **Correction:** an earlier version of this page treated DSADC ≈ 3450 as zero current.
> In fact the DSADC reads **0** with no signal, and higher codes mean more current; 3450 is its top.

## Key results (single plots, ready to share)

**1. Chronoamperometry: the on-chip potentiostat controls the cell.** With no current at rest, each potential step
gives a spike and then a steady current, and a deeper step gives more current.

![CA steps](key_1_ca_steps.png)

**2. Clean cyclic voltammetry.** Measured at 17 mV/s with the SAR ADC, which stays in range across the whole
window. The two cycles lie on top of each other.

![Clean CV](cv_clean_sar.png)

**3. Response depends on scan rate, as expected for a real electrode in solution.** The gap between the
sweep directions grows from 48 to 139 counts between 25 and 200 mV/s. A plain resistor wouldn't do this.

![CV scan rates](key_2_cv_scanrates.png)

**4. The two on-chip ADCs agree** (r = 0.998), so the result isn't an artifact of one converter. The
dual-slope ADC also resolves small currents the SAR can't.

![ADCs agree](key_4_adcs_agree.png)

**5. Two techniques agree.** The CA steady-state currents land on the CV curve.

![CA vs CV](key_3_ca_vs_cv.png)

*Units:* current is in ADC counts above the floor (no µA calibration yet); potential is the nominal DAC
output. The cell was expected to draw about 10 µA; that can be checked once the µA calibration is done. No redox peaks yet:
see the [test plan](TESTPLAN.md).

## All four results in one figure
![Showcase](showcase.png)

These four panels are the main evidence:
- **A. Chronoamperometry.** Before the step there's no current. Each potential step gives a spike and
  then a steady current, and a deeper step gives more current. The potentiostat is controlling the cell.
- **B. CV at 25–200 mV/s.** Repeatable curves with a clear onset (about 935 mV, nominal). The gap between
  the two sweep directions grows with scan rate (48 → 139 counts), which is how a real
  electrode/solution interface behaves (charging). A plain resistor wouldn't do this.
- **C. CA and CV mostly agree.** The CA steady currents fall on the slow CV curve. The 886 mV step sits
  below it because that current was still rising at 20 s.
- **D. The two on-chip ADCs agree** (r = 0.998), so the result isn't an artifact of one converter.

**Reading the plots:** a light grey band marks potentials or times where the ADC went past the top of its
range. Those samples aren't plotted. Labels mark the CA spike peak and steady value. There's no redox peak to label, because the CV shows none.

## Cleanest CV: each ADC kept fully in range
The CVs below ran at 17 mV/s, with 25 conversions per point and 1 mV steps, over 330–1210 mV.
Each converter ran on its own, at the common-mode voltage (`VCM`) that keeps it in range.

![Clean CV, SAR](cv_clean_sar.png)
![Clean CV, DSADC](cv_clean_dsadc.png)

**How the range was fixed:**
- The TIA is already at its lowest gain.
- The DSADC is ratiometric (code = 4095·V_in/V_ref), so its integration resistor (`RIN`) and integration length (`RAMPNUM`) don't change its gain. Both were measured:
  - `RIN` 5→63 moved the reading by about 7%;
  - a shorter `RAMPNUM` shrank the full scale faster than the signal.
- What works is moving `VCM`:

| ADC | best `VCM` | result over 330–1210 mV |
|---|---|---|
| SAR | 6000 | never out of range, peaks at 278 of 511 counts, very low noise |
| DSADC | 13000 | never out of range, peaks at about 2300 of 4095, noisier |
| either | 8192 (old default) | out of range below about 640 mV (SAR) and 810 mV (DSADC) |

Because each ADC needs its own `VCM`, the clean runs read one converter at a time.
Neither CV shows redox peaks yet: see the [test plan](TESTPLAN.md), section B, for getting a real duck.

## The two converters agree
![DSADC vs SAR](adc_cross_map.png)

On the same samples they follow one smooth curve. The DSADC still reads 0–1400 while the SAR sits at its
512 floor (orange points), so the DSADC is better for small currents. The SAR is quieter
(2–20 counts spread) and covers larger currents.

![Map, both ADCs](map_both_adcs.png)

## Cyclic voltammetry
At 50 mV/s, 2 cycles, from 6000 down to 1600 codes and back:

![CV both ADCs](cv_both_adcs_50mVs.png)
![CV SAR](cv_duck_sar_50mVs.png)
![CV DSADC](cv_duck_dsadc_50mVs.png)
![CV vs time](cv_time_sar_50mVs.png)

At 25, 50, 100 and 200 mV/s:

![Scan rates SAR](cv_scanrates_sar.png)
![Scan rates DSADC](cv_scanrates_dsadc.png)
![Charging vs rate SAR](cv_charging_vs_rate_sar.png)
![Charging vs rate DSADC](cv_charging_vs_rate_dsadc.png)

## Chronoamperometry
Rest at 6000 for 5 s, then a step held for 20 s:

![CA step 4400](ca_both_adcs_step4400.png)
![CA step 4200](ca_both_adcs_step4200.png)
![CA step 3800](ca_both_adcs_step3800.png)
![CA labelled](ca_current_sar_step4200.png)
![Cottrell](ca_cottrell_dsadc_step4200.png)
![CA log-log](ca_loglog_sar_step4200.png)

## What this shows
- Both converters give the same picture. Timing held at every scan rate (run lengths match to within 1 s).
- There's no current above about 930 mV (nominal). Below that, current rises smoothly, with **no redox peak**.
  So the CV is not a "duck": no redox couple is visible in this window, and neither converter shows current
  flowing the other way. That second point may be a limit of the front end (TRM: the cell current is copied
  through a current mirror). It isn't confirmed.
- The gap between sweep directions grows with scan rate, but not in a clean straight line.
- CA: each step gives a spike that decays in under 0.5 s, then a steady current that creeps up slowly.
  It isn't a diffusion-limited decay (Cottrell R² about 0.87).
- Concentration can't be computed yet. It needs a µA scale (a known resistor in place of the cell) and
  standards of known concentration, or a redox couple with known n, A and D.
