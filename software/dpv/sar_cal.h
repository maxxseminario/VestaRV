/* VestaRV / Castalia: foreground bit-weight calibration of the 10-bit SAR.
 *
 * Problem (backlog A17): the CDAC capacitor mismatch (sigma(W9) ~0.17 LSB,
 * sigma(DNL at 511->512) 0.26 LSB, cdacmm_20260825) is the dominant term of the
 * CA19-9 DPV peak error at N = 90, where the base sample sits at codes 505-508
 * and the pulse difference is only ~5.4 codes.  This module measures the ten
 * bit weights of each converter on chip and reconstructs every code from them.
 *
 * Measurement (one site, before a sample is applied, or at test):
 *   AFExMUX.ADCSEL = SAR_CAL_ADCSEL_VPATTERN (the potential-program DAC output,
 *   V_PATTERN, through the same BUF_ADC buffer the TIA output uses), then
 *   sweep AFExDACVP over the converter's input range (DAC codes ~700..3400,
 *   0.38 SAR LSB per DAC code) and take n_conv conversions per step.  Each
 *   conversion (DAC code d, SAR code c) is one least-squares row:
 *
 *       ref(d) = off + sum_j g_j(c) w_j  [ - sum_i d_i delta_i  (joint mode) ]
 *
 *   g(c) is the code-CENTRE regressor: bits of c, plus half of the width of
 *   code c (w_t - sum_{i<t} w_i, t = lowest zero bit of c).  w0 enters every
 *   code centre as the same w0/2, so it is not observable and does not
 *   matter: it is absorbed in off and stored as exactly 1 LSB.  ref(d) is the
 *   caller's best model of V_PATTERN(d) in uV (the DAC calibration of
 *   dpv_cal, an ATE meter reading through the ATP pad, or NULL = ideal
 *   610.35 uV/code).  In joint mode the fit also solves 11 DAC bit-weight
 *   corrections delta_0..delta_10 (delta_11 is the gauge), so no external
 *   reference is needed: the R-2R DAC is a 12-weight superposition to
 *   <0.08 SAR LSB (200-sample DAC MC), and DAC and SAR bits toggle at
 *   different input voltages, which makes both sets identifiable.
 *
 * Use (firmware): the calibrated value of a code is
 *       y_q8(c) = 256 * (centre(c) in fitted-LSB units) - 128
 *   so an ideal converter returns 256*c, and the fitted endpoints map to
 *   0 and 1023*256 (gain kept; K3 gain calibration is unchanged).  Average
 *   y_q8 instead of the raw code in every boxcar.  10 adds per sample, no
 *   multiply or divide.  sar_cal_build_lut() makes a table for a code window
 *   if the caller prefers a lookup.
 *
 * Cost: sar_cal_add() is integer only (int32 matrix, int64 right-hand side,
 * a 3x3 product table, no multiply for n = 1).  sar_cal_solve() runs once per
 * calibration in double precision (LDL^T, no sqrt); on rv32iac it needs
 * libgcc soft-float (__adddf3/__muldf3/__divdf3/__floatsidf/__fixdfsi) and
 * __mulsi3.  Workspace and accumulator are caller-owned (no malloc).
 *
 * Mux slots: ADCSEL 5 = V_PATTERN per the anatop_pixel_xb schematic netlist
 * (ADC_MUX inputs 0 V_OUT, 1 V_CM, 2 WE, 3 V_CM, 4 RE, 5 V_PATTERN, 6 CE,
 * 7 V_PATTERN, 8 ATP, 9 V_CM, 14 vss).  afe2.rdl was corrected to this map on
 * 2026-11-29 (CALINT).
 */
#ifndef SAR_CAL_H
#define SAR_CAL_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SAR_CAL_NBITS          10
#define SAR_CAL_DAC_NBITS      12
#define SAR_CAL_NP_SAR         SAR_CAL_NBITS                    /* off + w1..w9   */
#define SAR_CAL_NP_MAX         (SAR_CAL_NP_SAR + SAR_CAL_DAC_NBITS - 1) /* + delta0..10 */
#define SAR_CAL_NTRI           (SAR_CAL_NP_MAX * (SAR_CAL_NP_MAX + 1) / 2)
#define SAR_CAL_MAGIC          0x53434C31u                      /* "SCL1"         */
#define SAR_CAL_ONE            65536                            /* Q16 LSB        */

#define SAR_CAL_ADCSEL_VPATTERN   5u   /* schematic netlist; see header note   */
#define SAR_CAL_ATPSEL_VPATTERN   3u   /* ATP_MUX input 3 = V_PATTERN (meter)  */
#define SAR_CAL_DAC_LO_DEFAULT  700u   /* 0.427 V, below SAR code 0 (0.441 V)  */
#define SAR_CAL_DAC_HI_DEFAULT 3400u   /* 2.075 V, above SAR code 1023         */
#define SAR_CAL_NCONV_DEFAULT    16u

/* Stored calibration (per site). Keep it in flash/OTP; recompute at will. */
typedef struct {
    uint32_t magic;                 /* SAR_CAL_MAGIC                              */
    int32_t  w_q16[SAR_CAL_NBITS];  /* bit weights, Q16 fitted-LSB; sum = 1023<<16 */
    int32_t  off_uv;                /* input of code-0 transition, uV (diagnostic) */
    int32_t  lsb_nv;                /* fitted LSB, nV (diagnostic)                 */
    int32_t  rms_mlsb;              /* fit residual rms, milli-LSB (diagnostic)    */
    uint32_t n_used;                /* conversions in the fit                      */
    uint32_t check;                 /* sar_cal_checksum() of everything above      */
} sar_cal_t;

/* Normal-equation accumulator (upper triangle, row-major). ~1.2 KB. */
typedef struct {
    int32_t  a[SAR_CAL_NTRI];
    int64_t  b[SAR_CAL_NP_MAX];
    uint64_t rr;                    /* sum ref^2 (uV^2), residual diagnostic      */
    uint32_t n;                     /* rows accepted                              */
    uint32_t n_clip;                /* rows dropped (code 0 or 1023)              */
    uint8_t  np;                    /* SAR_CAL_NP_SAR or SAR_CAL_NP_MAX           */
} sar_cal_acc_t;

/* Solver workspace (double), caller-owned. ~2.2 KB. */
typedef struct {
    double l[SAR_CAL_NTRI];
    double x[SAR_CAL_NP_MAX];
} sar_cal_ws_t;

/* Status codes (0 = ok). */
#define SAR_CAL_OK            0
#define SAR_CAL_E_ARG        -1
#define SAR_CAL_E_FEW        -2   /* too few rows or a parameter with no data     */
#define SAR_CAL_E_SINGULAR   -3   /* normal matrix not positive definite          */
#define SAR_CAL_E_RANGE      -4   /* a weight outside tolerance of nominal        */
#define SAR_CAL_E_MONO       -5   /* a carry code width < -0.5 LSB (non-monotonic) */
#define SAR_CAL_E_CHECK      -6   /* bad magic or checksum                        */
#define SAR_CAL_E_RESID      -7   /* fit residual rms above cfg limit             */

/* Identity calibration: y_q8(c) = 256*c exactly. */
void sar_cal_identity(sar_cal_t *cal);

/* Accumulator. joint = 1 also fits the 11 DAC bit corrections. */
void sar_cal_acc_init(sar_cal_acc_t *acc, int joint);

/* Add n identical conversions: DAC code dac_code (model value ref_uv) gave
 * SAR code sar_code.  Codes 0 and 1023 are clipped and counted, not used. */
void sar_cal_add(sar_cal_acc_t *acc, uint16_t dac_code, int32_t ref_uv,
                 uint16_t sar_code, uint32_t n);

/* Solve, normalise and validate.  dac_corr_nv (may be NULL; joint mode only)
 * receives the fitted DAC bit corrections delta_0..delta_10 in nV (V_PATTERN
 * = ref(d) + sum d_i delta_i; delta_11 = 0 by gauge).  max_rms_mlsb = 0
 * disables the residual check.  Returns a SAR_CAL_* status; on error cal is
 * set to identity. */
int sar_cal_solve(const sar_cal_acc_t *acc, sar_cal_ws_t *ws, sar_cal_t *cal,
                  int32_t *dac_corr_nv, int32_t max_rms_mlsb);

/* Checks magic, checksum, weight tolerance and monotonicity. */
int sar_cal_validate(const sar_cal_t *cal);
uint32_t sar_cal_checksum(const sar_cal_t *cal);

/* Calibrated code centre, Q8 LSB (ideal converter -> 256*code). */
int32_t sar_cal_apply_q8(const sar_cal_t *cal, uint16_t code);

/* Table of sar_cal_apply_q8 for codes lo..lo+n-1 (clamped at 1023). */
void sar_cal_build_lut(const sar_cal_t *cal, uint16_t lo, uint16_t n, int32_t *lut);

/* Ideal DAC model: 2.5 V / 4096 = 610.3515625 uV per code, exact in uV. */
int32_t sar_cal_dac_ideal_uv(uint16_t dac_code);

/* ---- reference sweep driver -------------------------------------------- */
typedef struct {
    uint16_t dac_lo, dac_hi;   /* inclusive sweep range (DAC codes)            */
    uint16_t dac_step;         /* 1 = every code (default)                     */
    uint16_t n_conv;           /* conversions per step                         */
    uint16_t n_discard;        /* conversions dropped after each DAC write     */
    uint8_t  joint;            /* 1 = fit DAC bit weights too (no meter)       */
    int32_t  max_rms_mlsb;     /* 0 = no residual check                        */
} sar_cal_cfg_t;

typedef struct {
    /* write AFExDACVP = VPEN | code and wait for the DAC to settle */
    void (*set_dac)(void *ctx, uint16_t dac_code);
    /* one conversion on ADCSEL = V_PATTERN; returns AFExDATA.CODE (0..1023) */
    uint16_t (*convert)(void *ctx);
    /* model of V_PATTERN(dac_code) in uV; NULL = sar_cal_dac_ideal_uv */
    int32_t (*ref_uv)(void *ctx, uint16_t dac_code);
    void *ctx;
} sar_cal_hooks_t;

void sar_cal_cfg_defaults(sar_cal_cfg_t *cfg);

/* Blocking sweep + solve.  Caller selects the mux (ADCSEL) before and
 * restores DACVP/MUX after.  Returns a SAR_CAL_* status. */
int sar_cal_run(const sar_cal_cfg_t *cfg, const sar_cal_hooks_t *hooks,
                sar_cal_acc_t *acc, sar_cal_ws_t *ws, sar_cal_t *cal,
                int32_t *dac_corr_nv);

#ifdef __cplusplus
}
#endif
#endif /* SAR_CAL_H */
