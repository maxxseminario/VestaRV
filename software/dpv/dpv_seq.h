/* VestaRV / Castalia: calibrated DPV, the integration of sar_cal (SAR bit
 * weights) and dpv_cal (K5b, per-channel DAC pulse amplitude) with dpv_rf.
 *
 * Calibration sequence, per site, dpv_seq_calibrate() (power-up or test):
 *   1. SAR bit weights. AFExMUX.ADCSEL = 5 (V_PATTERN), sweep AFExDACVP over
 *      the SAR window, sar_cal_run(). Default joint mode (R3): no meter, and
 *      the 11 DAC bit corrections come back in dac_corr_nv. With a DMM and
 *      sar_ref_dmm = 1 the meter reads V_PATTERN on the ATP pad at every step
 *      (R2, ATPSEL = 3 at the same time).
 *      The sweep drives V_PATTERN, which is the potential program, and
 *      CONTROLAMP has no enable: the electrode follows the sweep. Run it with
 *      no sample applied (dry strip or at test) - the caller asserts this
 *      through dpv_seq_cfg_t.no_sample, and the call refuses otherwise.
 *   2. K5b pulse amplitude, one dpv_cal window per marker. Baseline: tester
 *      DMM on the ATP pad (hw->dmm_uv). Without a DMM the amplitudes are read
 *      on chip through the just-calibrated SAR (ADCSEL = 5, 2^lg_onchip
 *      conversions per level, reconstructed with sar_cal_apply_q8 and scaled
 *      by the two K5 anchors). CALINT (~/work/chip_docs/backlog_out/CALINT):
 *      on-chip K5b leaves HE4 at 0.44 % against the 0.476 % goal (DMM:
 *      0.11 %), so the DMM is the production path and on-chip is a fallback.
 *      If step 1 failed, the on-chip path is skipped (raw SAR is worse than
 *      no K5b).
 *   3. dpv_cal_check() of the sealed table.
 * Exit state: AFExMUX at reset (ATP parked, ADC on the TIA), DACVP at park.
 *
 * Readout (default, cfg->t_window_us = 30 ms): dpv_seq_convert() and
 * dpv_seq_window_done() as the dpv_hooks_t.convert / .window_done of
 * dpv_run(): each sample is the mean of every conversion on the TIA in its
 * 30 ms sampling window, each code replaced by sar_cal_apply_q8(code);
 * difference k = base - pulse in Q8 SAR LSB (= (I_pulse - I_base) Rf / LSB,
 * since vout = vcm - I Rf), then K5b-corrected by dpv_cal_correct_k(). K3
 * (gain) and K6 (assay curve) apply after. Legacy point mode (t_window_us = 0):
 * dpv_seq_sample() as .sample, a burst of 2^lg_box back-to-back conversions
 * (a point sample in time: sigma_dI 17 nA on V3, A7 study).
 * Before the readout the caller programs the site's AFExCR with CLKDIV =
 * DPV_SAR_CLKDIV (0, the DPV operating point, see dpv_rf.h); hw->convert only
 * starts and reads conversions and never changes CR.
 *
 * Integer only; no hardware multiply/divide (libgcc __mulsi3/__muldi3;
 * sar_cal_solve also needs soft-float). */
#ifndef DPV_SEQ_H
#define DPV_SEQ_H

#include <stdint.h>
#include "dpv_rf.h"
#include "dpv_cal.h"
#include "sar_cal.h"

#ifdef __cplusplus
extern "C" {
#endif

#define DPV_SEQ_ANCHOR_LO     1000u   /* K5 anchor codes (0.61 / 1.95 V, inside the SAR window) */
#define DPV_SEQ_ANCHOR_HI     3200u
#define DPV_SEQ_LG_ONCHIP_DEF 12u     /* 4096 conversions per level on chip */
#define DPV_SEQ_MAX_MARKERS   DPV_CAL_MAX_WIN

/* Status (0 = ok). Bits may combine; negative = nothing usable. */
#define DPV_SEQ_E_ARG       -1
#define DPV_SEQ_E_SAMPLE    -2        /* no_sample not asserted: refused  */
#define DPV_SEQ_W_SAR        0x01     /* sar_cal failed: identity weights */
#define DPV_SEQ_W_PLAN       0x02     /* a marker window could not be planned (skipped) */
#define DPV_SEQ_W_MEAS       0x04     /* a window failed |delta| <= 2 mV (dropped) */
#define DPV_SEQ_W_NOK5B      0x08     /* no K5b: on-chip path without SAR cal */
#define DPV_SEQ_W_TABLE      0x10     /* dpv_cal_check failed: table reset to empty */

typedef struct {
    /* one SAR conversion on the site's current ADCSEL: AFExDATA.CODE (0..1023) */
    uint16_t (*convert)(void *ctx);
    /* wait after a DACVP write (DAC < 25 us, mux 0.54 us); NULL = none */
    void (*settle)(void *ctx, uint16_t code);
    /* tester DMM on the site's ATP pad, settled, uV; NULL = no meter (on-chip K5b) */
    int32_t (*dmm_uv)(void *ctx, uint16_t code);
    void *ctx;
} dpv_seq_hw_t;

typedef struct {
    const dpv_cfg_t *cfg;     /* the assay's scan (e_start/e_step/e_pulse as run) */
    uint16_t peak_code;       /* expected peak base code: CA-125 1801, HE4 2214, CA19-9 2459, CEA 2704 */
    uint8_t  tag;             /* marker id, stored in the window */
} dpv_seq_marker_t;

typedef struct {
    sar_cal_cfg_t sar;        /* sweep; defaults: 700..3400, 16 conversions, joint */
    uint8_t  sar_ref_dmm;     /* 1 = R2: DMM reads V_PATTERN at every sweep step (needs dmm_uv) */
    uint8_t  no_sample;       /* caller asserts: no sample on the electrodes (required) */
    uint8_t  half_steps;      /* K5b window +-half_steps base steps (default 8 = 17 pairs) */
    uint8_t  lg_rep;          /* K5b ABBA repeats, 2^lg_rep (default 0) */
    uint8_t  lg_onchip;       /* on-chip K5b: 2^lg_onchip conversions per level */
    uint16_t park_code;       /* DACVP code left on exit */
    uint16_t avdd_test_mv;    /* recorded in the K5b header */
    int32_t  anchor_uv[2];    /* on-chip gain: true V_PATTERN (K5) at the anchor codes, uV; 0,0 = no trim */
} dpv_seq_cfg_t;

typedef struct {              /* caller-owned, ~3.4 KB, needed only during calibration */
    sar_cal_acc_t acc;
    sar_cal_ws_t  ws;
} dpv_seq_work_t;

void dpv_seq_cfg_defaults(dpv_seq_cfg_t *c);

/* Steps 1-3 above for one site. sc and dc are always left valid (identity /
 * empty on failure); dac_corr_nv (11 entries, may be NULL) receives the R3
 * DAC bit corrections. Returns 0, a DPV_SEQ_W_* mask, or DPV_SEQ_E_*. */
int dpv_seq_calibrate(uint32_t afe_base, const dpv_seq_cfg_t *c, const dpv_seq_hw_t *hw,
                      const dpv_seq_marker_t *m, uint8_t n_markers, dpv_seq_work_t *wk,
                      sar_cal_t *sc, int32_t *dac_corr_nv, dpv_cal_t *dc);

/* On-chip reading of the current DAC output, uV (used by step 2; exposed for tests). */
typedef struct {
    const dpv_seq_hw_t *hw;
    const sar_cal_t *sc;
    uint8_t  lg;
    int32_t  lo_uv;           /* anchor gain: out = lo_uv + g (raw - raw_lo) */
    int32_t  raw_lo;
    int32_t  g_q16;           /* 65536 = no trim */
} dpv_seq_onchip_t;
int32_t dpv_seq_onchip_raw_uv(dpv_seq_onchip_t *o);

/* Readout context for dpv_run(): hooks.ctx = &r, hooks.now_us = dpv_seq_now_us and
 * window mode: hooks.convert = dpv_seq_convert, hooks.window_done = dpv_seq_window_done;
 * point mode:  hooks.sample = dpv_seq_sample. */
typedef struct {
    const dpv_cfg_t *cfg;
    const sar_cal_t *sc;      /* NULL = raw codes (x256) */
    const dpv_cal_t *dc;      /* NULL = no K5b correction */
    const dpv_seq_hw_t *hw;
    uint32_t (*now_us)(void *ctx);  /* passed through to dpv_run's hooks by the caller */
    uint8_t  lg_box;          /* point mode: conversions per sample = 2^lg_box */
    int32_t  base_sum;        /* internal: pending base boxcar (point) or base mean (window) */
    int32_t *di_q8;           /* out, n_steps entries: base - pulse, Q8 SAR LSB, K5b-corrected */
    uint16_t n_uncov;         /* out: differences outside every K5b window (left uncorrected) */
    uint32_t n_min;           /* out, window mode: fewest conversions in any window (set 0xFFFFFFFF before the run) */
    const int16_t *lut_d;     /* window mode: NULL = sar_cal_apply_q8 per conversion; else the
                                 dpv_seq_lut_build() table of sc (must be rebuilt if sc changes) */
} dpv_seq_read_t;

/* Rate (owner decision 2026-12-02): sar_cal_apply_q8 costs ~115 mclk per conversion on the
 * tiles, so the window loop reads a 2 KiB table instead, built once per sar_cal_t:
 *   lut[c] = sar_cal_apply_q8(sc, c) - 256 c   (c = 0..1023, int16; sc NULL = identity, all 0)
 * dpv_seq_convert then returns 256 code + lut[code], bit-identical to sar_cal_apply_q8 for
 * every code. Build: 1024 apply_q8 calls (140 836 mclk = 5.9 ms at 24 MHz on RTL); RAM 2048 B,
 * caller-owned. Returns 0, or -1 if a delta does not fit int16 (|delta| >= 128 LSB, only
 * for weights far outside sar_cal_check's tolerance); the table is then unusable and
 * r->lut_d must stay NULL. */
#define DPV_SEQ_LUT_N 1024u
int dpv_seq_lut_build(const sar_cal_t *sc, int16_t *lut);
/* Proof of the table against sc: -1 if lut[c] + 256 c == sar_cal_apply_q8(sc, c) for every
 * c, else the first code that differs. Same cost as the build. */
int32_t dpv_seq_lut_check(const sar_cal_t *sc, const int16_t *lut);

void dpv_seq_sample(void *ctx, uint16_t k, int phase);
/* window mode: one TIA conversion, Q8 SAR LSB (r->lut_d table if set, else sar_cal_apply_q8,
 * or 256*code if sc is NULL) */
int32_t dpv_seq_convert(void *ctx);
/* window mode: mean of the window (Q8); the pulse window closes difference k */
void dpv_seq_window_done(void *ctx, uint16_t k, int phase, int32_t mean_q8, uint32_t n);
/* dpv_hooks_t.now_us for the same ctx: calls r->now_us(r->hw->ctx). */
uint32_t dpv_seq_now_us(void *ctx);

/* Boxcar sum of 2^lg conversions, each through sar_cal_apply_q8 (sc NULL = 256*code). */
int32_t dpv_seq_boxcar_q8(const dpv_seq_hw_t *hw, const sar_cal_t *sc, uint8_t lg);

#ifdef __cplusplus
}
#endif
#endif /* DPV_SEQ_H */
