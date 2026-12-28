# Test plan for the Myshkin analog front end

Results so far: [`README.md`](README.md). A dummy cell is a set of resistors and capacitors in place of the
electrodes. Use the operating point of the README: `VCM` 1.25 V for both converters, `RIN` 63.

## With a dummy cell

| No. | Test | Status |
|---|---|---|
| 1 | **µA scale.** A known resistor, 100 kΩ and 1 MΩ, from WE to CE, with RE tied to CE. Step REV_POT and record V/R against the code of each converter. Gives counts per µA, linearity and full scale | Open |
| 2 | **Current direction.** The same resistor, with the potential on both sides of zero. Decides whether both peaks of a CV can be seen at all. With the cell, a sweep from 0.9 to 1.8 V read exactly 512 (SAR) and 0 (DSADC) without noise, as if one direction were clamped | Partial |
| 3 | **Zero and offset.** WE open; the reading at every TIA gain and `VCM` | Open |
| 4 | **TIA gain.** Test 1 for each `TIA_G`; compare the ratios with the resistor values and explain why the onset moved with the gain. With the cell, any resistor shifts the response by 110 to 190 mV instead of scaling it | Partial |
| 5 | **Potential axis.** Measure WE to RE with a meter against the REV_POT code at two or three `VCM` values | Open |
| 6 | **Counter electrode range.** Measure CE during a sweep; find where the control amplifier runs out of swing | Open |
| 7 | **Charging.** An RC dummy cell, R in series with R parallel to C. The gap between the sweep directions should be 2 · C · scan rate | Open |
| 8 | **Noise.** 1000 samples per converter at a fixed current; RMS in µA with and without averaging | Open |
| 9 | **Drift.** A resistor at constant potential for 30 minutes; separates drift of the chip from drift of the cell | Open |
| 10 | **Scan rate timing.** 19 to 153 mV/s ran within 1 s of the plan | Done |
| 11 | **Agreement of the converters.** r = 0.999 | Done |

## With a redox standard

All open.

| No. | Test |
|---|---|
| 12 | **Blank.** Supporting electrolyte only, for example 0.1 M KCl; background CV and usable window |
| 13 | **Ferricyanide CV.** 1 to 5 mM K₃[Fe(CN)₆] in 0.1 M KCl. Expect two peaks 60 to 80 mV apart with a current ratio near 1 |
| 14 | **Scan rate (Randles–Ševčík).** 10 to 200 mV/s. The peak current grows with the square root of the rate and the peak positions stay |
| 15 | **CA at a diffusion-limited potential.** The slope on a log-log plot should be −0.5 |
| 16 | **Calibration curve.** 0.5, 1, 2 and 5 mM; slope, R² and detection limit |
| 17 | **Unknown sample**, read from the curve of test 16 |
| 18 | **Repeatability.** 5 runs with cleaning in between; relative standard deviation |
| 19 | **Cross-check** of the same sample on a bench potentiostat |
| 20 | **Faults.** Disconnect RE, then CE, during a run; make sure that nothing latches up |
