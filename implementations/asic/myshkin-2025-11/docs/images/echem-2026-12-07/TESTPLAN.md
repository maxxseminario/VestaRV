# Test plan: fully characterising the Myshkin AFE with a three-electrode cell

Status: ✅ done (2026-12-07) · ⬜ to do. "Dummy cell" means resistors/capacitors in place of the electrodes.

## A. Electrical checks with a dummy cell (no solution)
1. ⬜ **µA calibration.** Put a known resistor (for example 100 kΩ, and also 1 MΩ) from WE to CE, with RE tied to CE.
   Step REV_POT and record the current V/R against the ADC code, for each ADC, at the chosen VCM (SAR 6000, DSADC 13000).
   This gives counts per µA, linearity and full scale.
2. ⬜ **Current direction.** *Partial, 2026-12-07:* sweeping the cell from 0.9 to 1.8 V nominal (old notes said 1.2–2.4 V, on a 3.3 V scale) read exactly 512 (SAR, mid-scale) and 0 (DSADC), both with zero noise. That looks like the readout clamping one current direction, but only a resistor can confirm it. Using the same resistor, drive the potential on both sides of the zero point. Can the AFE read
   current in both directions? Today only one direction shows up (suspected cause: the current mirror). This decides
   whether a proper CV "duck" is possible at all.
3. ⬜ **Zero and offset.** Leave WE open and read the floor at every TIA gain and VCM. This is the zero-current reading.
4. ⬜ **TIA gain steps.** *Partial, 2026-12-07:* using the cell as the source, any feedback resistor switched in shifts the response about 110–190 mV more negative and makes it steeper, instead of scaling it up. That isn't ideal TIA behaviour, so gains can't be compared this way. Repeat test 1 for each TIA_G setting, and check that the gain ratios match the resistor values.
   Also explain why the onset moved with gain.
5. ⬜ **Real potential axis.** With a DMM, measure WE − RE against the REV_POT code at two or three VCM values.
   This replaces "nominal mV" with real volts.
6. ⬜ **Counter-electrode headroom.** Measure the CE voltage while sweeping, and find where the control amplifier runs out of swing.
7. ⬜ **Charging test with an RC dummy cell** (R in series with R‖C). The gap between sweep directions should
   equal 2·C·(scan rate). This checks the scan-rate result from the real cell.
8. ⬜ **Noise.** Hold a fixed current and take 1000 samples on each ADC. Report RMS noise in µA, with and without averaging.
9. ⬜ **Drift.** Hold a resistor at constant potential for 30 min. Does the drift come from the chip or the cell?
10. ✅ **Scan-rate timing.** 19–153 mV/s ran within 1 s of the planned time.
11. ✅ **Both ADCs agree** (r = 0.999 at `VCM` 1.25 V). Operating point: `VCM` 1.25 V (code 8192, mid-supply) for both, DSADC integration resistor at its largest trim (`RIN` 63). That stops the integrator saturating, extends the DSADC's range and cuts its noise about 3×.

## B. With a known redox standard (needed for a real duck and for concentration)
12. ⬜ **Blank.** Supporting electrolyte only (for example 0.1 M KCl). Record the background CV and the usable potential window.
13. ⬜ **Ferricyanide CV.** 1–5 mM K₃[Fe(CN)₆] in 0.1 M KCl. Expect a duck with both peaks, about 60–80 mV apart,
    and a forward-to-reverse peak current ratio near 1.
14. ⬜ **Scan-rate study (Randles–Ševčík).** 10–200 mV/s. Peak current should grow with √(scan rate), and
    peak positions should stay put.
15. ⬜ **CA at a diffusion-limited potential.** Cottrell check: on a log-log plot the slope should be −0.5.
16. ⬜ **Calibration curve.** 0.5, 1, 2 and 5 mM standards. Plot CA current (or CV peak) against concentration:
    slope, R² and detection limit.
17. ⬜ **Unknown sample.** Measure it and read its concentration off the curve from test 16.
18. ⬜ **Repeatability.** Repeat 5 times, cleaning the electrode in between. Report the relative standard deviation.
19. ⬜ **Cross-check.** Run the same sample on a bench potentiostat, if one is available.
20. ⬜ **Fault cases.** Disconnect RE, then CE, during a run. Record what the readings do and make sure nothing latches up.
