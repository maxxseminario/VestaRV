/* Link check for the rv32iac build (make obj): every public entry point referenced, no libc.
 * memcpy/memset stand in for the tile runtime's (dpv_cal struct copy/clear; the compiler may emit them). */
#include <stddef.h>
#include "../dpv_seq.h"
void *memcpy(void *d, const void *s, size_t n) { unsigned char *a = d; const unsigned char *b = s; while (n--) *a++ = *b++; return d; }
void *memset(void *d, int v, size_t n) { unsigned char *a = d; while (n--) *a++ = (unsigned char)v; return d; }
static uint16_t cv(void *c) { (void)c; return 0; }
static uint32_t nw(void *c) { (void)c; return 0; }
static dpv_seq_work_t wk;
static int32_t di[4];
void _start(void)
{
    dpv_cfg_t cfg; dpv_seq_cfg_t c; dpv_seq_marker_t m; sar_cal_t sc; dpv_cal_t dc; int32_t corr[11];
    dpv_seq_hw_t hw = { cv, 0, 0, 0 };
    dpv_seq_read_t r = { 0 };
    dpv_hooks_t h = { 0 };
    dpv_cfg_defaults(&cfg); dpv_seq_cfg_defaults(&c);
    m.cfg = &cfg; m.peak_code = 2214u; m.tag = 0;
    (void)dpv_seq_calibrate(AFE2_SITE_BASE(0), &c, &hw, &m, 1, &wk, &sc, corr, &dc);
    r.cfg = &cfg; r.sc = &sc; r.dc = &dc; r.hw = &hw; r.now_us = nw; r.lg_box = 4; r.di_q8 = di;
    h.now_us = dpv_seq_now_us; h.convert = dpv_seq_convert; h.window_done = dpv_seq_window_done; h.ctx = &r;
    (void)dpv_run(&cfg, &h);                 /* default: 30 ms sampling window */
    cfg.t_window_us = 0; h.sample = dpv_seq_sample;
    (void)dpv_run(&cfg, &h);                 /* legacy point sample */
    for (;;) { }
}
