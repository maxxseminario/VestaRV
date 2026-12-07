# Myshkin AFE: electrochemical measurements (2026-12-07)

Three-electrode cell on the Myshkin test PCB, driven by the on-chip potentiostat. The cell was expected to
draw about 10 µA. Each sample is read by **both** converters back to back: the 10-bit SAR ADC and the
12-bit dual-slope ADC (DSADC).

**Operating point for the key results:**
- `VCM` = 1.25 V (code 6206) for both ADCs; this matches the DSADC's 0–1.25 V input range in the TRM.
- TIA gain 0x1FFFF (lowest).
- Every potential is kept at or below 1.25 V nominal. Above about 1.3 V water electrolyses and bubbles
  spoil the measurement, and `echem.py` now refuses such settings.

**Units:**
- Current is in ADC counts above the converter's resting level, so up means more current. There is no µA scale yet.
- Potential is the nominal REV_POT DAC output (code × 3300/16384 mV), not a measured WE-vs-RE potential.

## Key results (single figures, ready to share)

Each figure shows the **SAR ADC (10 bit)** on the left and the **dual-slope ADC (12 bit)** on the right, from
the same runs.

**1. Clean cyclic voltammetry.** 17 mV/s, 25 conversions per point, 1 mV steps, 2 cycles; one run read by both
ADCs. The cycles lie on top of each other. The SAR covers the whole window. The DSADC resolves the region
near the onset and goes past the top of its range below about 880 mV.

![Clean CV](key_0_cv_clean.png)

**2. Chronoamperometry: the on-chip potentiostat controls the cell.** There's no current at rest. Each step
gives a fast spike, then a steady current, and a deeper step gives more current. Each ADC steps to
potentials it can hold in range, all run back to back:
- SAR: 886 / 846 / 765 mV → steady 142 / 200 / 249 counts.
- DSADC: 937 / 927 / 906 mV → steady 666 / 1098 / 1626 counts.

![CA steps](key_1_ca_steps.png)

**3. The response depends on scan rate, as expected for a real electrode in solution.** Between 25 and 200 mV/s
the gap between the two sweep directions grows from 39 to 99 counts (SAR) and from 298 to 692 (DSADC).
A plain resistor wouldn't do this. Grey bands mark where the ADC is past the top of its range.

![CV scan rates](key_2_cv_scanrates.png)

**4. CA and CV agree.** The CA steady-state currents land on the CV curve on both ADCs.

![CA vs CV](key_3_ca_vs_cv.png)

**5. The two on-chip ADCs agree** (r = 0.998 on the same samples), so the result isn't an artifact of one
converter. This plot is from the earlier map at `VCM` 1.65 V.

![ADCs agree](key_4_adcs_agree.png)

## Why `VCM` = 1.25 V
`VCM` sets the ADC window, but it's also shared with the potentiostat, so it moves the cell's operating
point too. Earlier runs gave each ADC its own `VCM` (SAR 6000, DSADC 13000) to stay in range. That made their
onsets differ by about 100 mV, so those runs have been replaced. At 1.25 V both ADCs run at the same
operating point:

| | resting level | in range |
|---|---|---|
| SAR | 512 | down to about 750 mV; tops out at about 300 counts above rest |
| DSADC | about 1520 (live, varies from sample to sample) | from about 880 mV upward |

Other ways to extend the DSADC's range don't work. The DSADC is ratiometric (code = 4095·V_in/V_ref), so the
integration resistor (`RIN`, 5→63: about 7% change) and the integration length (`RAMPNUM`) don't set its gain.
The TIA is already at its lowest gain, and the higher gain settings shift the response instead of scaling it
(see below).

## Open findings
- **One current direction only.** On the opposite side of the onset neither ADC shows any current. At `VCM`
  1.65 V the SAR sat at exactly 512 with zero noise; at 1.25 V the DSADC stays at its live resting level.
  So either the cell passes no current that way or it's blocked before the ADCs (the TRM says the cell current
  is copied through a current mirror). Test #2 in the [test plan](TESTPLAN.md) settles it.
  *Note:* this was checked by sweeping to 2.4 V nominal, which is above the cell's 1.3 V limit. Those sweeps
  aren't repeated, and no other data on this page comes from them.
- **The TIA gain shifts the response instead of scaling it.** With any feedback resistor switched in, the curve
  moves about 150–250 mV toward negative potentials and gets steeper. An ideal TIA would keep the same zero
  point and give a bigger signal. So, for now, the counts aren't simply cell current × a fixed gain; a resistor
  dummy cell (test #1) is needed before they can be turned into µA.
- **Drift.** The cell current creeps up over minutes. Runs taken 10+ minutes apart can differ by about 20 mV in
  onset, so the key CA steps were taken back to back.

## All four results in one figure (SAR, `VCM` 1.25 V)
![Showcase](showcase.png)

## Earlier detail plots (`VCM` 1.65 V, code 8192)

These came before the 1.25 V operating point and are kept for reference.

### The two converters agree
![DSADC vs SAR](adc_cross_map.png)

On the same samples they follow one smooth curve. The DSADC still reads 0–1400 while the SAR sits at its
512 floor (orange points), so the DSADC is better for small currents. The SAR is quieter
(2–20 counts spread) and covers larger currents.

![Map, both ADCs](map_both_adcs.png)

### Cyclic voltammetry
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

### Chronoamperometry
Rest at 6000 for 5 s, then a step held for 20 s:

![CA step 4400](ca_both_adcs_step4400.png)
![CA step 4200](ca_both_adcs_step4200.png)
![CA step 3800](ca_both_adcs_step3800.png)
![CA labelled](ca_current_sar_step4200.png)
![Cottrell](ca_cottrell_dsadc_step4200.png)
![CA log-log](ca_loglog_sar_step4200.png)

## What all of this shows
- Both converters give the same picture. Timing held at every scan rate (run lengths match to within 1 s).
- There's no current above about 920–950 mV (nominal). Below that, current rises smoothly, with **no redox peak**.
  So the CV is not a "duck": no redox couple is visible in this window, and neither converter shows current
  flowing the other way. That second point may be a limit of the front end (TRM: the cell current is copied
  through a current mirror). It isn't confirmed.
- The gap between sweep directions grows with scan rate, but not in a clean straight line.
- CA: each step gives a spike that decays in under 0.5 s, then a steady current that creeps up slowly.
  It isn't a diffusion-limited decay (Cottrell R² about 0.87).
- Concentration can't be computed yet. It needs a µA scale (a known resistor in place of the cell) and
  standards of known concentration, or a redox couple with known n, A and D.
