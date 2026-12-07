# Myshkin AFE: electrochemical measurements (2026-12-07)

Three-electrode cell on the Myshkin test PCB, driven by the on-chip potentiostat. The cell was expected to
draw about 10 µA. Each sample is read by **both** converters back to back: the 10-bit SAR ADC and the
12-bit dual-slope ADC (DSADC).

**Operating point for the key results:**
- `VCM` = 1.25 V (code 6206) for both ADCs; this matches the DSADC's 0–1.25 V input range in the TRM.
- DSADC integration resistor at its largest trim (`BIAS_RIN_DSADC` = 63).
- TIA gain 0x1FFFF (lowest).
- DSADC counts are shown on a 4095 full scale. The DSADC full scale equals `RAMPNUM` (conversion length), and
  the CVs were taken at `RAMPNUM` 3072, so their counts are scaled by 4095/3072. This changes the codes, not
  the range (see below).
- Every potential is kept at or below 1.25 V nominal. Above about 1.3 V water electrolyses and bubbles
  spoil the measurement, and `echem.py` now refuses such settings.

**Units:**
- Current is in ADC counts above the converter's resting level, so up means more current. There is no µA scale yet.
- Potential is the nominal REV_POT DAC output (code × 3300/16384 mV), not a measured WE-vs-RE potential.

## Key results (single figures, ready to share)

Each figure shows the **SAR ADC (10 bit)** on the left and the **dual-slope ADC (12 bit)** on the right.
Both panels come from the **same runs**: every sample is read by both converters, back to back.

**1. Clean cyclic voltammetry.** 17 mV/s, 25 conversions per point, 1 mV steps, 2 cycles. Blue is the forward sweep
(E decreasing, the first direction), orange the reverse. The two cycles lie on top of each other. The DSADC
stays in range down to about 490 mV and gives the smoother, higher-resolution curve.

![Clean CV](key_0_cv_clean.png)

**2. Chronoamperometry: the on-chip potentiostat controls the cell.** The same three steps (850 / 825 / 800 mV)
are read by both ADCs. There's no current at rest, and a deeper step gives more current. At 825 and 800 mV each
step gives a fast spike, then a steady current. 850 mV is at the foot of the wave, where the current creeps up
for the whole 20 s on both ADCs.
- DSADC steady: 1548 / 1974 / 2052 counts.
- SAR steady: 64 / 171 / 193 counts.
- The steps were chosen so both ADCs see all three. The SAR has a dead zone: it reads 0 until the DSADC signal
  reaches about 1300 counts, and it has no offset register to move it. Closer to the onset (e.g. 886 mV) only
  the DSADC sees the current.

![CA steps](key_1_ca_steps.png)

**3. The response depends on scan rate, as expected for a real electrode in solution.** Between 25 and 200 mV/s
the gap between the two sweep directions grows from 29 to 92 counts (SAR) and from 178 to 640 (DSADC).
A plain resistor wouldn't do this. Grey bands mark where an ADC is past the top of its range.

![CV scan rates](key_2_cv_scanrates.png)

**4. CA and CV agree.** The CA steady-state currents land near the CV curve on both ADCs. The 850 mV point sits
below the curve because that current was still rising at the end of the 20 s step.

![CA vs CV](key_3_ca_vs_cv.png)

**5. The two on-chip ADCs agree** (r = 0.998 on the same samples), so the result isn't an artifact of one
converter. This plot is from the earlier map at `VCM` 1.65 V and `RIN` 20.

![ADCs agree](key_4_adcs_agree.png)

## TIA with one 60 kΩ resistor (0x1FFFE), SAR

Same CV as the scan-rate set (25 mV/s, 2 cycles, 322–1208 mV nominal, `VCM` 1.25 V), but with one 60 kΩ
feedback resistor instead of all resistors shorted (0x1FFFF). The working electrode is tied to ground, so the
TIA only sets how the copied cell current is read; the cell potential is the same as in the other runs.
- The SAR current onset moves from about 905 mV (0x1FFFF) to about 450 mV.
- Below 450 mV the signal rises steadily to about 130 counts at 322 mV, the same in both cycles.
- The isolated spikes above 950 mV are single samples, not a response.
- The DSADC in the same run reads a straight line against potential below about 830 mV and isn't shown here;
  what it measures at this setting isn't understood yet.

![CV SAR, TIA 60 kΩ](cv_sar_tia60k.png)

## How the operating point was chosen
**`VCM` = 1.25 V for both ADCs.** `VCM` sets the ADC window, but it's shared with the potentiostat, so it also
moves the cell's operating point. Earlier runs gave each ADC its own `VCM` (SAR 6000, DSADC 13000), which made
their onsets differ by about 100 mV, so those runs were replaced.

**DSADC integration resistor at its largest trim (`RIN` 63).** I swept all four DSADC trims at fixed
potentials. At large currents the default `RIN` 20 let the integrator saturate: at 765 mV it read 4094 with a
spread of 1104 codes. `RIN` 63 read 3559 with a spread of 18. The other trims (`TC`, `LC`, `RFB`) made little
difference. With `RIN` 63:

| | resting level | in range |
|---|---|---|
| SAR | 512 | down to about 730 mV; tops out at about 300 counts above rest |
| DSADC | about 38% of full scale (live, varies from sample to sample) | down to about 490 mV at 17 mV/s; spread about 18 codes |

The TIA is already at its lowest gain, and its higher gain settings shift the response instead of scaling it
(see below), so they can't be used to extend the range.

**`RAMPNUM` doesn't extend the range.** The DSADC code is (input ÷ reference) × `RAMPNUM`, so `RAMPNUM`
is the full scale. At 4095 the DSADC rests at about 1565 and clips at 4095; at 3072 it rests at about 1140
and clips at exactly 3072. The fraction of range used is the same. 4095 gives the most resolution. At the
lowest potentials the SAR is also at the top of its range, so the remaining limit is likely shared by both
ADCs. Raising `VCM` slightly may add headroom, but it moves the cell's operating point, so it waits for a
measured WE–RE voltage.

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
  onset, so each key figure's runs were taken back to back.

## All four results in one figure (SAR, `VCM` 1.25 V, `RIN` 63)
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
