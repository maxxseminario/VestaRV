# Myshkin AFE: first electrochemical measurements (2026-12-07)

Three-electrode cell on the Myshkin test PCB (expected about 10 µA), measured on chip through the
AFE potentiostat and the dual-slope ADC. All runs use the register setup from the Dec 4 dashboard session.

**Units:** current is in ADC counts above the zero-current reading, so up means more current.
It has not been calibrated to µA. Potential is the nominal REV_POT DAC output
(code × 3300/16384 mV), not a calibrated WE-vs-RE potential.

## Cyclic voltammetry (2 cycles, 50 mV/s, TIA 0x1FFFF)
![CV](cv_duck.png)
![CV last cycle](cv_last_cycle.png)
![CV vs time](cv_time.png)

## Chronoamperometry (REV 2000 → 3600 at t = 5 s)
![CA](ca_current.png)
![Cottrell](ca_cottrell.png)
![CA log-log](ca_loglog.png)

## Potential map at three TIA gains
![Map](map_signal.png)
![Map, log](map_tafel.png)

Notes:
- The current rises steeply above about 800 mV in the CV. There's no clear redox peak in this window.
- The CA decay fits a Cottrell line from 0.1 to 1.5 s after the step (R² 0.985).
- The reading sometimes jumps by about 400 counts (around 500–790 mV, and about 2 s after the CA step).
  This is probably an instrument effect and hasn't been diagnosed.
