/* dpvrat_main.c -- channel-hart side of dpvrat.S. Runs the shipped software/dpv window loop
 * (dpv_run, window mode, dpv_seq_convert with the 2 KiB rate table / dpv_seq_window_done, clock
 * read once per DPV_WIN_POLL_N conversions) on AFE2 site 0, for CR.CLKDIV = 0, 1, 2 at
 * SAMPLESTEP 7, plus three micro-benchmarks (64 calls each) that split the loop: raw SAR
 * convert, dpv_seq_convert (convert + table), now_us. Platform hooks are the plain C a first
 * firmware would write: convert = START write, poll SR.DRDY, read DATA, write-1 pop;
 * now_us = CLINT mtime_lo / MCLK_MHZ (libgcc __udivsi3).
 * Weights: a mismatched (non-identity) sar_cal_t, so the table is not all zero. The table is
 * built once (dpv_seq_lut_build), timed, proved on target against sar_cal_apply_q8 for all 1024
 * codes (dpv_seq_lut_check), and a one-entry corruption must be caught (negative control).
 * Short scan (n_steps 1, W = 2 ms) so the per-conversion period comes from the same loop in a
 * short simulation: period = W / n, which includes the per-conversion-read tail and so is an
 * upper bound for 30 ms. Results at RATE_OUT, 16 words per CLKDIV, then 8 LUT words. */
#include <stdint.h>
#include "dpv_rf.h"
#include "dpv_seq.h"
#include "sar_cal.h"

#define REG(a)      (*(volatile uint32_t *)(uintptr_t)(a))
#define AFE0        0x6C00u
#define R_CR        0x00u
#define R_SR        0x04u
#define R_DATA      0x08u
#define SR_DRDY     0x2u
#define SR_REL      0x8u
#define CLINT_MTL   0x5020u
#define MCLK_MHZ    24u
#define RATE_OUT    0x10680u
#define RATE_LUTW   0x10740u       /* 8 words after the 3 x 16 */
#define RATE_DONE   0x107FCu
#define LUT_ADDR    0x9300u        /* free TCM above the image: 0x9300-0x9AFF (2 KiB, unused ISR slots), stack below 0x9FF0 */
#define NMICRO      64u

#ifndef NOWUS_SHIFT
static uint32_t plat_now_us(void *ctx) { (void)ctx; return REG(CLINT_MTL) / MCLK_MHZ; }
#endif

typedef struct { uint32_t cr_start; } plat_t;
static plat_t plat;

static uint16_t sar_convert(void *ctx)
{
    const plat_t *p = ctx;
    uint32_t d;
    REG(AFE0 + R_CR) = p->cr_start;
    while (!(REG(AFE0 + R_SR) & SR_DRDY)) { }
    d = REG(AFE0 + R_DATA);
    REG(AFE0 + R_SR) = SR_DRDY;           /* write-1 pop */
    return (uint16_t)(d & 0x3FFu);
}

static inline uint32_t rdcycle(void) { uint32_t c; __asm__ volatile ("rdcycle %0" : "=r"(c)); return c; }
static inline uint32_t mtl(void) { return REG(CLINT_MTL); }

static uint32_t n_win[2];
static void wdone(void *ctx, uint16_t k, int phase, int32_t mean, uint32_t n)
{
    n_win[phase ? 1 : 0] = n;
    dpv_seq_window_done(ctx, k, phase, mean, n);
}

static sar_cal_t sc;
volatile int32_t sink;

void rate_main(void)
{
    volatile uint32_t *o = (volatile uint32_t *)RATE_OUT;
    dpv_seq_hw_t hw;
    dpv_seq_read_t r;
    dpv_hooks_t h;
    dpv_cfg_t cfg;
    int32_t di;
    uint32_t div, i, t0, t1, c0, c1, st;

    int16_t *lut = (int16_t *)LUT_ADDR;
    volatile uint32_t *q = (volatile uint32_t *)RATE_LUTW;
    int16_t keep;

    /* mismatched weights (the host test's chip, Q16): +0.4 % w9, -0.1 % w8, +0.3 % w7, +1 % w5, -2 % w3 */
    sar_cal_identity(&sc);
    sc.w_q16[9] += 134218; sc.w_q16[8] -= 16777; sc.w_q16[7] += 25166; sc.w_q16[5] += 20972; sc.w_q16[3] -= 10486;

    /* rate table: build (timed), proof over all codes, negative control */
    t0 = mtl(); c0 = rdcycle();
    st = (uint32_t)dpv_seq_lut_build(&sc, lut);
    c1 = rdcycle(); t1 = mtl();
    q[0] = t1 - t0; q[1] = c1 - c0; q[7] = st;
    c0 = rdcycle();
    q[2] = (uint32_t)dpv_seq_lut_check(&sc, lut);          /* 0xFFFFFFFF = equal for every code */
    q[3] = rdcycle() - c0;
    keep = lut[512]; lut[512] = (int16_t)(keep + 1);
    q[4] = (uint32_t)dpv_seq_lut_check(&sc, lut);          /* must name code 512 */
    lut[512] = keep;
    q[5] = (uint32_t)dpv_seq_lut_check(&sc, lut);          /* restored: 0xFFFFFFFF */
    q[6] = 0x1D7A0000u | (uint32_t)(uint16_t)lut[1023];
    hw.convert = sar_convert; hw.settle = 0; hw.dmm_uv = 0; hw.ctx = &plat;

    for (div = 0; div < 3; div++) {
        uint32_t cr = 0x701u | (div << 12);         /* EN, SAMPLESTEP 7, CLKDIV */
        plat.cr_start = cr | 0x4u;
        REG(AFE0 + R_CR) = cr;
        while (!(REG(AFE0 + R_SR) & SR_REL)) { }

        /* micro 1: raw convert */
        t0 = mtl(); c0 = rdcycle();
        for (i = 0; i < NMICRO; i++) sink = sar_convert(&plat);
        c1 = rdcycle(); t1 = mtl();
        o[0] = t1 - t0; o[1] = c1 - c0;

        /* micro 2: dpv_seq_convert (convert + table + 2 indirect calls) */
        r.cfg = &cfg; r.sc = &sc; r.dc = 0; r.hw = &hw; r.now_us = plat_now_us;
        r.lg_box = 0; r.base_sum = 0; r.di_q8 = &di; r.n_uncov = 0; r.n_min = 0xFFFFFFFFu;
        r.lut_d = (q[2] == 0xFFFFFFFFu && q[7] == 0u) ? lut : 0;
        t0 = mtl(); c0 = rdcycle();
        for (i = 0; i < NMICRO; i++) sink = dpv_seq_convert(&r);
        c1 = rdcycle(); t1 = mtl();
        o[2] = t1 - t0; o[3] = c1 - c0;

        /* micro 3: now_us through dpv_seq_now_us */
        t0 = mtl(); c0 = rdcycle();
        for (i = 0; i < NMICRO; i++) sink = (int32_t)dpv_seq_now_us(&r);
        c1 = rdcycle(); t1 = mtl();
        o[4] = t1 - t0; o[5] = c1 - c0;

        /* the window loop itself: dpv_run, one difference, W = 2 ms */
        dpv_cfg_defaults(&cfg);
        cfg.afe_base = AFE0; cfg.e_start = 2000; cfg.n_steps = 1;
        cfg.t_period_us = 5000; cfg.t_pulse_us = 2500; cfg.t_sample_lead_us = 100;
        cfg.t_window_us = 2000; cfg.edge_pre_us = 50; cfg.edge_post_us = 100;
        h.now_us = dpv_seq_now_us; h.sample = 0; h.ctx = &r;
        h.convert = dpv_seq_convert; h.window_done = wdone;
        n_win[0] = n_win[1] = 0;
        t0 = mtl(); c0 = rdcycle();
        st = (uint32_t)dpv_run(&cfg, &h);
        c1 = rdcycle(); t1 = mtl();
        o[6] = st; o[7] = n_win[0]; o[8] = n_win[1]; o[9] = r.n_min;
        o[10] = t1 - t0; o[11] = c1 - c0; o[12] = (uint32_t)di; o[13] = cfg.t_window_us;
        o[14] = cr; o[15] = 0x5A5A0000u | div;
        REG(AFE0 + R_CR) = 0;
        o += 16;
    }
    REG(RATE_DONE) = 0xD0E0D0E0u;
}
