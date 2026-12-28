# Myshkin: electrochemical measurements, December 2026

Cyclic voltammetry (CV) and chronoamperometry (CA) on a three-electrode cell, driven by the on-chip potentiostat on
the Myshkin test board. Every sample is read by both converters, back to back: the 10-bit SAR ADC and the 12-bit
dual-slope ADC (DSADC). Tests that are still open: [`TESTPLAN.md`](TESTPLAN.md).

## Setup and units

| | |
|---|---|
| Cell | The working electrode is grounded and the REV_POT DAC drives the reference electrode. `VCM` sets the ADC window, not the cell voltage |
| Supply | 2.5 V, so one code is 0.153 mV (2500/16384) |
| `VCM` | 1.25 V (code 8192), mid-supply, for both converters |
| TIA gain | `0x1FFFF`: every feedback resistor shorted, the lowest gain |
| DSADC | `RAMPNUM` 4095, integration resistor `BIAS_RIN_DSADC` 63 |
| Potential limit | 1.25 V (code 8192). Above about 1.3 V water electrolyses and bubbles spoil the measurement |

- Current is in ADC counts above the resting level. **There is no µA scale yet.**
- Potential is the nominal DAC output, not a measured electrode potential.
- The cell drifts over tens of minutes. Compare only runs that were taken back to back.

## Results

In each figure the SAR is on the left and the DSADC on the right, from the same runs (2026-12-08).

**Clean CV**, 13 mV/s, 25 conversions per point, 2 cycles. The cycles coincide. The onset is at about 700 mV (SAR) and
716 mV (DSADC), and both converters stay in range down to 250 mV.

![Clean CV](key_0_cv_clean.png)

**CA steps** from a rest at 916 mV. There is no current at rest, and a deeper step gives more current: a fast spike,
then a steady level that rises slightly over 20 s.

| Step | SAR, counts | DSADC, counts |
|---|---|---|
| 660 mV | 315 | 3056 |
| 640 mV | 358 | 3242 |
| 620 mV | 385 | 3356 |

![CA steps](key_1_ca_steps.png)

**Scan rate.** From 38 to 153 mV/s the gap between the two sweep directions grows from 47 to 119 counts (SAR) and from
210 to 759 (DSADC). The 19 mV/s run (77 and 679) does not follow the trend; it was the first run after another
measurement, so the cell was probably still settling. Grey bands mark where a converter is out of range.

![CV scan rates](key_2_cv_scanrates.png)

**CA against CV.** At 620 mV the steady CA current lies on the CV curve. At 640 and 660 mV, on the steep part, it is
30 to 60 SAR counts above it.

![CA vs CV](key_3_ca_vs_cv.png)

**The converters agree**, r = 0.999 on the same samples. Near the onset only the DSADC sees the current.

![ADCs agree](key_4_adcs_agree.png)

One figure with the four SAR results: [`showcase.png`](showcase.png).

## Effect of the settings

32 runs at the settings of the dashboard GUI (`VCM` 1.25 V, TIA `0x17FFF`, `RIN` 26), changing one setting at a time. A
map holds each potential and averages before it reads; a CV sweeps.

**TIA gain** moves the onset of the CVs a long way but leaves the settled maps unchanged. The setting does not scale
the settled reading; it changes how fast the reading follows a sweep.

| Feedback | CV onset |
|---|---|
| All shorted | 720 mV |
| One 60 kΩ | 640 mV |
| Two 60 kΩ | 600 mV |
| 1 MΩ | 280 mV |

![TIA map](explore/tia_map.png)
![TIA CV](explore/tia_cv.png)

**`VCM`** changes the reading, not the cell. 1.25 V gives the largest DSADC signal. 1.40 V lets the SAR see current from
about 510 mV instead of 460 mV, and 0.95 V gives the smallest signal on both converters.

![VCM map](explore/vcm_map.png)

| Setting | Finding | Figure |
|---|---|---|
| `RIN` 15 to 63 | Almost no difference in these runs | [map](explore/rin_map.png) |
| Scan rate, 25 to 200 mV/s | The gap between the directions grows steadily | [CV](explore/rate_cv.png) |
| CA steps to 600, 500, 400 and 300 mV | Four separate levels. DSADC 1830, 2670, 2950, 3220; SAR 100, 270, 330, 380. The two deepest are out of range for the first 2 to 5 s | [CA](explore/ca_steps.png) |
| Same map 36 minutes later | At 400 mV the DSADC rose from 1388 to 1790 and the SAR from 15 to 89; the onset moved by 20 to 50 mV | [map](explore/drift_map.png) |
| GUI settings, DSADC only | | [map](explore/gui_exact_map.png), [CV](explore/gui_exact_cv.png) |
| GUI settings, both converters | | [map](explore/base_map.png), [CV](explore/base_cv.png) |

**`RIN` 63** is used because the DSADC integrator saturates at large currents with the default 20: at 580 mV it read
4094 with a spread of 1104 codes, against 3559 with a spread of 18. The trims `TC`, `LC` and `RFB` made little
difference. **`RAMPNUM`** is the full scale of the DSADC code, so it does not extend the range; 4095 gives the most
resolution.

## Conclusions and open questions

- At TIA `0x1FFFF` there is no current above about 700 to 720 mV. Below that it rises smoothly, with **no redox
  peak**.
- **Only one current direction is visible.** Either the cell passes no current the other way, or the readout blocks
  it; the TRM says that the cell current is copied through a current mirror. Test 2 of the plan settles this.
- **The counts are not cell current times a fixed gain**, because the settled reading does not depend on the TIA gain.
  Test 1, a known resistor in place of the cell, is needed before counts become µA.
- The CA current is not a diffusion-limited decay (Cottrell R² about 0.87).
- Concentration cannot be computed yet. It needs the µA scale and either standards or a known redox couple.

## Other data sets

| Set | Figures |
|---|---|
| `VCM` 0.95 V (code 6206). Same onset, about 690 and 710 mV, but a smaller range: the SAR stops about 300 counts above rest | [CV](vcm095_key_0_cv_clean.png), [CA](vcm095_key_1_ca_steps.png), [scan rate](vcm095_key_2_cv_scanrates.png), [CA vs CV](vcm095_key_3_ca_vs_cv.png), [ADCs](vcm095_key_4_adcs_agree.png), [all](vcm095_showcase.png) |
| One 60 kΩ resistor (`0x1FFFE`), `VCM` 0.95 V. The onset moves to about 610 mV (DSADC) and 480 to 520 mV (SAR). The gap between the directions grows from 115 to 296 (SAR) and 439 to 2006 (DSADC) between 25 and 197 mV/s | [CV](tia60k_key_0_cv_clean.png), [CA](tia60k_key_1_ca_steps.png), [scan rate](tia60k_key_2_cv_scanrates.png), [CA vs CV](tia60k_key_3_ca_vs_cv.png), [ADCs](tia60k_key_4_adcs_agree.png), [all](tia60k_showcase.png) |

The first plots assumed a 3.3 V supply. **Multiply the mV values on their axes by 0.758.**

| Subject | Figures |
|---|---|
| Both converters | [SAR against DSADC](adc_cross_map.png), [map](map_both_adcs.png) |
| CV at 38 mV/s | [both](cv_both_adcs_50mVs.png), [SAR](cv_duck_sar_50mVs.png), [DSADC](cv_duck_dsadc_50mVs.png), [over time](cv_time_sar_50mVs.png) |
| CV at 19, 38, 76 and 153 mV/s | [SAR](cv_scanrates_sar.png), [DSADC](cv_scanrates_dsadc.png), charging against rate [SAR](cv_charging_vs_rate_sar.png), [DSADC](cv_charging_vs_rate_dsadc.png) |
| CA from 916 mV, step for 20 s | code [4400](ca_both_adcs_step4400.png), [4200](ca_both_adcs_step4200.png), [3800](ca_both_adcs_step3800.png), [labelled](ca_current_sar_step4200.png), [Cottrell](ca_cottrell_dsadc_step4200.png), [log-log](ca_loglog_sar_step4200.png) |
