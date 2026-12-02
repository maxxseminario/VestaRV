/* Link check for the rv32iac build (make obj): every public entry point referenced, no libc.
 * memcpy/memset stand in for the tile runtime's (dpv_cal struct copy/clear; the compiler may emit them). */
#include <stddef.h>
#include "../dpv_seq.h"
#include "../cv_rf.h"
void *memcpy(void *d, const void *s, size_t n) { unsigned char *a = d; const unsigned char *b = s; while (n--) *a++ = *b++; return d; }
void *memset(void *d, int v, size_t n) { unsigned char *a = d; while (n--) *a++ = (unsigned char)v; return d; }
static uint16_t cv(void *c) { (void)c; return 0; }
static uint32_t nw(void *c) { (void)c; return 0; }
static int fz(void *c, int32_t i) { (void)c; (void)i; return 0; }
static dpv_seq_work_t wk;
static cv_rf_t rft;
static volatile int32_t k3b_sink;
/* K3b: R_F DC calibration after the DPV sequence, then one CV reading */
static void k3b_link(const sar_cal_t *sc, const dpv_seq_hw_t *hw)
{
    cv_rf_cfg_t rc; cv_rf_hw_t rh = { cv, fz, 0 }; int32_t ip;
    cv_rf_cfg_defaults(&rc); rc.no_sample = 1;
    (void)cv_rf_calibrate(AFE2_SITE_BASE(0), &rc, &rh, sc, &rft);
    (void)cv_rf_set_zero(&rft, 0, 32000u);
    (void)cv_rf_apply(&rft, 0, dpv_seq_boxcar_q8(hw, sc, 4) >> 4, &ip);
    k3b_sink = ip;
}
static int32_t di[4];
static int16_t lut[DPV_SEQ_LUT_N];
void _start(void)
{
    dpv_cfg_t cfg; dpv_seq_cfg_t c; dpv_seq_marker_t m; sar_cal_t sc; dpv_cal_t dc; int32_t corr[11];
    dpv_seq_hw_t hw = { cv, 0, 0, 0 };
    dpv_seq_read_t r = { 0 };
    dpv_hooks_t h = { 0 };
    dpv_cfg_defaults(&cfg); dpv_seq_cfg_defaults(&c);
    m.cfg = &cfg; m.peak_code = 2214u; m.tag = 0;
    (void)dpv_seq_calibrate(AFE2_SITE_BASE(0), &c, &hw, &m, 1, &wk, &sc, corr, &dc);
    k3b_link(&sc, &hw);
    r.cfg = &cfg; r.sc = &sc; r.dc = &dc; r.hw = &hw; r.now_us = nw; r.lg_box = 4; r.di_q8 = di;
    if (dpv_seq_lut_build(&sc, lut) == 0 && dpv_seq_lut_check(&sc, lut) < 0) r.lut_d = lut;   /* rate table */
    h.now_us = dpv_seq_now_us; h.convert = dpv_seq_convert; h.window_done = dpv_seq_window_done; h.ctx = &r;
    (void)dpv_run(&cfg, &h);                 /* default: 30 ms sampling window */
    cfg.t_window_us = 0; h.sample = dpv_seq_sample;
    (void)dpv_run(&cfg, &h);                 /* legacy point sample */
    for (;;) { }
}
