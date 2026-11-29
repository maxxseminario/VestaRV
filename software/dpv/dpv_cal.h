/* VestaRV / Castalia: per-channel DPV pulse-amplitude calibration (K5b).
 *
 * Why. The DPV peak is dI = A * tanh(nF dE / 4RT): 1.733 %/mV of pulse amplitude
 * at dE = 50.05 mV (n = 1, 37 C). dE is V(b + e_pulse) - V(b) of the R-2R DAC, and
 * the K5 constants (offset, step, droop) fix only a straight line through the
 * transfer; the local INL difference across one pulse stays, sigma 0.066 mV
 * at a code pair (0.115 % of peak) and 0.155 % once the per-chip E offset moves
 * the peak to other pairs (A17, char_20261128_dpv_mc100). For HE4 that is most
 * of the 0.543 % |m|+3sigma against the 0.476 % goal.
 *
 * What. At test, for each scan pair (b, b + e_pulse) within +-half_steps base
 * steps of a marker's expected peak, measure the pulse amplitude in uV and store
 * delta = measured - ref_uv (int16, uV). In use, a difference dI taken at base
 * code b is scaled by f(ref)/f(ref + delta) ~= 1 - S delta + c2 delta^2, with
 * S and c2 the derivatives of ln tanh at ref (stored, per assay).
 * The scan grid is e_start + e_step*k, so calibrate the same e_start/e_step/
 * e_pulse the assay will run; a base code not in the table is reported as
 * uncovered (return 1) and left uncorrected.
 *
 * Measurement path (see ~/work/chip_docs/castalia/dpv_dac_pulse_cal.md):
 *   DPV_CAL_PATH_ATP     V_PATTERN -> ATP_MUX slot 3 -> BUF_ATP -> ATP pad ->
 *                        tester DMM (>= 10 GOhm input). Baseline.
 *   DPV_CAL_PATH_ONCHIP  V_PATTERN -> ADC_MUX slot 5 -> BUF_ADC -> SAR, read
 *                        in uV by the caller's hook. Adequate only with the SAR
 *                        bit-weight calibration (sar_cal) leaving <= 25 % of the
 *                        CDAC error; raw, it is worse than no calibration.
 * The read hook returns the settled DAC output in uV after the code is written;
 * waiting (DAC < 25 us, pad 1.42 us, mux 0.54 us) and averaging are its job.
 *
 * Storage: 16-byte header + per window 8 bytes + 2 bytes per pair. Default one
 * window of 17 pairs per channel = 58 bytes.
 * Integer only, no divide (rv32iac); multiplies need libgcc __mulsi3. */
#ifndef DPV_CAL_H
#define DPV_CAL_H

#include <stdint.h>
#include "dpv_rf.h"

#ifdef __cplusplus
extern "C" {
#endif

#define DPV_CAL_MAGIC            0x4B35u   /* "K5" */
#define DPV_CAL_VERSION          1u
#define DPV_CAL_MAX_WIN          4u
#define DPV_CAL_MAX_PAIRS        32u
#define DPV_CAL_HALF_STEPS_DEF   8u        /* 17 pairs: 4 sigma of an 10.9-code peak shift + 1 for a 3-point peak */
#define DPV_CAL_DV_MAX_UV        2000      /* |delta| above this (4 % of the pulse) = broken ladder or wrong
                                              * test supply; table rejected. Inside it the 2nd-order correction
                                              * is within 6e-5 of the exact tanh ratio. */

/* Defaults: n = 1, T = 310.15 K, ref = 82 codes x 2.5 V/4096 = 50048.8 uV.
 * S  = d ln tanh(nF dE/4RT)/d dE = 1.73344e-5 /uV  -> s_q28  = round(S * 2^28)
 * c2 = (S^2 - d2 ln f/d dE2)/2   = 3.7129e-10 /uV^2 -> c2_q40 = round(c2 * 2^40) */
#define DPV_CAL_REF_UV_DEF       50049u
#define DPV_CAL_S_Q28_DEF        4653u
#define DPV_CAL_C2_Q40_DEF       408u

typedef enum { DPV_CAL_PATH_ATP = 0, DPV_CAL_PATH_ONCHIP = 1 } dpv_cal_path_t;

typedef struct {
    uint16_t base0;                     /* DAC code of the first calibrated base step   */
    int16_t  e_step;                    /* grid step, codes (= the scan's e_step)       */
    int16_t  e_pulse;                   /* pulse, codes (= the scan's e_pulse)          */
    uint8_t  n;                         /* pairs in this window, 1..DPV_CAL_MAX_PAIRS   */
    uint8_t  tag;                       /* marker id, informational                     */
    int16_t  dv_uv[DPV_CAL_MAX_PAIRS];  /* measured pulse amplitude - ref_uv, uV        */
} dpv_cal_win_t;

typedef struct {
    uint16_t magic;                     /* DPV_CAL_MAGIC                                */
    uint8_t  version;                   /* DPV_CAL_VERSION                              */
    uint8_t  n_win;                     /* 0..DPV_CAL_MAX_WIN                           */
    uint32_t ref_uv;                    /* pulse amplitude the assay curve (K6) assumes */
    uint16_t s_q28;                     /* S  * 2^28, 1/uV                              */
    uint16_t c2_q40;                    /* c2 * 2^40, 1/uV^2                            */
    uint16_t avdd_test_mv;              /* AVDD during the measurement (record; the ladder is ratiometric to it) */
    uint16_t sum;                       /* Fletcher-16 over every other field (dpv_cal_seal) */
    dpv_cal_win_t win[DPV_CAL_MAX_WIN];
} dpv_cal_t;

/* Empty table with the default constants (n_win = 0, sealed). */
void dpv_cal_init(dpv_cal_t *cal);

/* Window around the scan pair nearest peak_code: base steps k0-half..k0+half of
 * cfg's grid, clipped to 0..n_steps-1. Fills base0/e_step/e_pulse/n/tag, zeroes
 * dv_uv. Returns n (> 0) or a negative dpv_cfg_check() / -5 (half too large). */
int dpv_cal_plan(const dpv_cfg_t *cfg, uint16_t peak_code, uint8_t half_steps,
                 uint8_t tag, dpv_cal_win_t *w);

/* Measurement hook: return the DAC output in uV for the code just written. */
typedef struct {
    int32_t (*read_uv)(void *ctx, uint16_t code);
    void *ctx;
} dpv_cal_hooks_t;

/* Measure every pair of w through `path`: routes AFExMUX, then per pair reads
 * lo, hi, hi, lo (ABBA, cancels linear drift), 2^lg_rep times, and stores
 * mean(hi - lo) - ref_uv. Leaves AFExMUX at reset (ATP parked, ADC on the TIA)
 * and DACVP at park_code. Returns 0, or -6 if a delta exceeds DPV_CAL_DV_MAX_UV
 * (that entry is stored clamped; the window must not be used). */
int dpv_cal_measure(uint32_t afe_base, dpv_cal_path_t path, uint32_t ref_uv,
                    uint8_t lg_rep, uint16_t park_code, dpv_cal_win_t *w,
                    const dpv_cal_hooks_t *h);

/* Append a measured window (returns 0, or -1 if full) and re-seal. */
int dpv_cal_add(dpv_cal_t *cal, const dpv_cal_win_t *w);

/* Recompute the checksum after any edit. */
void dpv_cal_seal(dpv_cal_t *cal);

/* 0 = usable. -1 magic/version, -2 n_win/n out of range, -3 |delta| too large,
 * -4 checksum. Call once after loading the table from flash. */
int dpv_cal_check(const dpv_cal_t *cal);

/* Correction for the pair (base_code, base_code + e_pulse): *di scaled by
 * f(ref)/f(ref + delta). Returns 0 if corrected, 1 if the pair is not in the
 * table (*di unchanged). */
int dpv_cal_correct(const dpv_cal_t *cal, uint16_t base_code, int16_t e_pulse, int32_t *di);

/* Same, for difference k of a run described by cfg. */
int dpv_cal_correct_k(const dpv_cal_t *cal, const dpv_cfg_t *cfg, uint16_t k, int32_t *di);

/* Q16 factor S*delta - c2*delta^2 that dpv_cal_correct subtracts (exposed for tests). */
int32_t dpv_cal_k_q16(const dpv_cal_t *cal, int32_t delta_uv);

#ifdef __cplusplus
}
#endif
#endif /* DPV_CAL_H */
