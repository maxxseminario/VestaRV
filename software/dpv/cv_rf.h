/* VestaRV / Castalia: CV-mode R_F DC calibration, per ladder code (K3b).
 *
 * Why. At low ladder codes the ten closed bypass T-gates of anatop_tia_rprog are a
 * large share of R_F (1.65 kOhm of 19.65 kOhm at N = 0), and their R_on rises with
 * V_OUT. The transfer V_OUT(I) is therefore curved and one-sided: at N = 0 the chord
 * at +-25 uA departs +9 % (typ) from the small-signal R_F(0) (char_20261128_cv).
 * A single gain per code (K3, +-full scale) cannot follow it.
 *
 * What. At test, with no sample on the electrodes, the tester SMU forces m currents
 * per polarity, I_j = j * I_FS / m (j = -m..m), into the WE pad. The channel reads
 * V_OUT through ADC_MUX slot 0 (BUF_ADC, the readout path itself) with the SAR
 * bit-weight calibration applied. Each level is the mean of d sub-levels spanning
 * +-1 LSB of current (dither: the SAR's own noise, ~0.3 LSB, does not average its
 * quantisation away) x 2^lg conversions. Stored per code: the forced-zero reading
 * y0 (Q6 LSB) and the 2m differences dy_j = y_j - y0 (int16, Q5 LSB). In use the
 * reading is inverted piecewise-linearly through those points; outside +-I_FS the
 * end segments extrapolate. m = 1 is the K3 two-point constant with separate gains
 * per polarity.
 *
 * Reference. The current comes from the tester (SMU, e.g. 0.03 % of setting): no
 * on-chip element is accurate enough. The on-chip poly resistors are +-35 % over
 * process and the internal reference resistor shares the ladder's tolerance; the
 * SAR alone has no absolute current scale. The SAR's gain and INL cancel because
 * the same converter reads the calibration and the measurement.
 *
 * Storage: 8-byte header + per code (10 + 4 m) bytes; default N = 0 at m = 6, N = 12 and
 * 42 at m = 4: 94 bytes per channel. Test time per code: (2m + 2) x d levels of 2^lg
 * conversions (1.917 us) plus the SMU settling per level (hook).
 *
 * Integer only, no divide instruction (rv32iac; multiplies need libgcc __mulsi3/__muldi3). */
#ifndef CV_RF_H
#define CV_RF_H

#include <stdint.h>
#include "dpv_rf.h"
#include "sar_cal.h"

#ifdef __cplusplus
extern "C" {
#endif

#define CV_RF_MAGIC        0x4B33u   /* "K3" */
#define CV_RF_VERSION      1u
#define CV_RF_MAX_CODES    4u
#define CV_RF_MAX_M        6u
#define CV_RF_M_DEF        4u        /* points per polarity */
#define CV_RF_M0_DEF       6u        /* at N = 0: the chord peaks between points at m = 4 (1.04 % at ss, 2.25 V) */
#define CV_RF_D_DEF        8u        /* dither sub-levels per point */
#define CV_RF_LG_DEF       9u        /* 512 conversions per sub-level */
#define CV_RF_R0_OHM       19650u    /* nominal in-channel R_F(0), switch stack included */
#define CV_RF_RUNIT_OHM    6000u     /* nominal ladder unit */
#define CV_RF_LSB_NV       1590900u  /* nominal SAR LSB at 2.5 V, nV */
#define CV_RF_IFS0_PA      25000000  /* S4: +-25 uA at N = 0 */
#define CV_RF_ZDRIFT_Q6    64        /* |y0(end) - y0(start)| limit, 1 LSB */

/* Default CV range codes (see README): N = 0 (25 uA), 12 (~5.4 uA), 42 (~1.8 uA). */
#define CV_RF_NCODES_DEF   3u
#define CV_RF_CODES_DEF    { 0u, 12u, 42u, 0u }

typedef struct {
    uint16_t code;                       /* ladder code N, 0..319                       */
    uint8_t  m;                          /* points per polarity, 1..CV_RF_MAX_M         */
    uint8_t  flags;                      /* CV_RF_F_* (record only)                     */
    uint32_t ifs_pa;                     /* forced full scale I_FS, pA                  */
    uint16_t y0_q6;                      /* forced-zero reading, Q6 SAR LSB             */
    int16_t  dy_q5[2 * CV_RF_MAX_M];     /* j = 1..m, then -1..-m: y_j - y0, Q5 LSB     */
} cv_rf_ent_t;

typedef struct {
    uint16_t magic;                      /* CV_RF_MAGIC                                 */
    uint8_t  version;                    /* CV_RF_VERSION                               */
    uint8_t  n;                          /* codes in the table                          */
    uint16_t avdd_test_mv;               /* AVDD during the measurement (record)        */
    uint16_t sum;                        /* Fletcher-16 over every other field          */
    cv_rf_ent_t e[CV_RF_MAX_CODES];
} cv_rf_t;

typedef struct {
    /* one SAR conversion on the site's current ADCSEL: AFExDATA.CODE (0..1023) */
    uint16_t (*convert)(void *ctx);
    /* tester SMU on this site's WE pad: force i_pa (pA, + = into WE), return when settled;
     * nonzero = force failed (compliance). i_pa = 0 at the end of every code. */
    int (*force_pa)(void *ctx, int32_t i_pa);
    void *ctx;
} cv_rf_hw_t;

typedef struct {
    uint8_t  n_codes;                    /* 1..CV_RF_MAX_CODES                          */
    uint16_t codes[CV_RF_MAX_CODES];
    uint32_t ifs_pa[CV_RF_MAX_CODES];    /* 0 = cv_rf_ifs_default_pa(code)              */
    uint8_t  m_code[CV_RF_MAX_CODES];    /* points per polarity per code; 0 = m          */
    uint8_t  m, d_steps, lg;             /* points per polarity, dither sub-levels, log2 conversions */
    uint8_t  no_sample;                  /* caller asserts: no sample on the electrodes */
    uint16_t avdd_test_mv;
} cv_rf_cfg_t;

/* Status (0 = ok) */
#define CV_RF_E_ARG      -1
#define CV_RF_E_SAMPLE   -2   /* no_sample not asserted                       */
#define CV_RF_E_FORCE    -3   /* SMU hook failed                              */
#define CV_RF_E_CLIP     -4   /* a level read code 0 or 1023 (out of window)  */
#define CV_RF_E_MONO     -5   /* readings not strictly monotonic in current   */
#define CV_RF_E_GAIN     -6   /* full-scale swing outside 0.4..1.6 x nominal  */
#define CV_RF_E_DRIFT    -7   /* zero moved more than 1 LSB during the code   */
#define CV_RF_E_RANGE    -8   /* a difference does not fit int16 Q5           */
#define CV_RF_F_REDUCED  0x01 /* entry flag: measured at 3/4 of the requested I_FS (window clip) */
#define CV_RF_W_CODE     0x01 /* cv_rf_calibrate: a code failed (left out)     */
#define CV_RF_W_TABLE    0x02 /* cv_rf_calibrate: table check failed (emptied) */

void cv_rf_init(cv_rf_t *t);
void cv_rf_cfg_defaults(cv_rf_cfg_t *c);

/* Nominal R_F(N) = 19650 + 6000 N ohm; I_FS(N) = 25 uA x R_F(0)/R_F(N) (same 0.49 V
 * nominal swing as N = 0); dither unit = 1 LSB / R_F(N), pA. */
uint32_t cv_rf_rnom_ohm(uint16_t code);
uint32_t cv_rf_ifs_default_pa(uint16_t code);
uint32_t cv_rf_dither_pa(uint16_t code);

/* Measure one code: AFExTIA <- code, AFExMUX <- (ATP park, ADCSEL 0), levels
 * 0, +1..+m, -1..-m, 0 (zero repeated last: drift check). sc = SAR weights (NULL = raw).
 * Leaves the SMU at 0 and AFExMUX at reset; AFExTIA stays at code. */
int cv_rf_measure(uint32_t afe_base, uint16_t code, uint32_t ifs_pa, uint8_t m, uint8_t d_steps,
                  uint8_t lg, const sar_cal_t *sc, const cv_rf_hw_t *hw, cv_rf_ent_t *e);

/* Calibration step for one site (after dpv_seq_calibrate, which supplies sc): every
 * code of c. A code whose full scale leaves the SAR window (CV_RF_E_CLIP: low AVDD with a
 * high R_F) is re-measured once at 3/4 of I_FS (entry flag CV_RF_F_REDUCED); codes that
 * still fail are left out (CV_RF_W_CODE). Returns 0, a CV_RF_W_* mask
 * or CV_RF_E_*. t is always left valid (sealed). */
int cv_rf_calibrate(uint32_t afe_base, const cv_rf_cfg_t *c, const cv_rf_hw_t *hw,
                    const sar_cal_t *sc, cv_rf_t *t);

int  cv_rf_add(cv_rf_t *t, const cv_rf_ent_t *e);   /* 0, or -1 if full / bad m */
void cv_rf_seal(cv_rf_t *t);
/* 0 = usable; -1 magic/version, -2 n/m out of range, -3 not monotonic, -4 checksum */
int  cv_rf_check(const cv_rf_t *t);

/* Replace the zero of a code with a power-up forced-zero (WE isolated) reading, Q6. */
int  cv_rf_set_zero(cv_rf_t *t, uint16_t code, uint16_t y0_q6);

/* Reading y_q8 (sar_cal_apply_q8 units, a boxcar mean) at ladder code -> current, pA
 * (+ = into WE). Returns 0 inside +-I_FS, 2 if extrapolated past it, 1 if the code is
 * not in the table (*i_pa unchanged). */
int  cv_rf_apply(const cv_rf_t *t, uint16_t code, int32_t y_q8, int32_t *i_pa);

#ifdef DPV_HOST_TEST
/* bytes of the packed record (header + entries), for the storage figure */
uint32_t cv_rf_packed_bytes(const cv_rf_t *t);
#endif

#ifdef __cplusplus
}
#endif
#endif /* CV_RF_H */
