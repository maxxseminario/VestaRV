/* Host test for dpv_rf.c: runs the sequencer against a mock clock and mock MMIO
 * and checks the protocol invariants for each window variant.
 * build: cc -std=c99 -DDPV_HOST_TEST -I.. ../dpv_rf.c dpv_rf_host_test.c */
#include <stdio.h>
#include <stdlib.h>
#include "dpv_rf.h"

static uint32_t clk, clk_step;
static uint32_t tia_word, dac_word;
static uint32_t last_rf_change, n_writes;
static int fails;
static uint32_t edge_lead_min, edge_tail_min, sample_gap_min, n_dac, n_samp;
static uint32_t last_dac_t;
/* window mode */
static uint32_t conv_us, n_conv, n_win, win_n_min, win_n_max, last_conv_t, conv_to_rf_min, win_first_t;
static int32_t mean_err_max;
/* window close: run start, last clock read, the last 16 conversion starts, stalls */
static uint32_t run_t0, need_t0, last_read, starts[16], over_max, stall_every, stall_us, n_exit_late;

#define CHECK(c, ...) do { if (!(c)) { fails++; if (fails < 20) { printf("FAIL t=%u: ", clk); printf(__VA_ARGS__); printf("\n"); } } } while (0)

static const dpv_cfg_t *cur;

void dpv_mmio_write(uint32_t addr, uint32_t val)
{
    n_writes++;
    if (addr == cur->afe_base + AFE2_TIA_OFF) {
        if (val != tia_word) {
            /* leaving the edge code: the last DAC edge must be >= post ago */
            if (tia_word == afe2_tia_word(cur->rf_edge_n) && cur->edge_switch_en && n_dac &&
                clk - last_dac_t < edge_tail_min) edge_tail_min = clk - last_dac_t;
            if (n_conv && clk - last_conv_t < conv_to_rf_min) conv_to_rf_min = clk - last_conv_t;
            last_rf_change = clk;
        }
        tia_word = val;
    } else if (addr == cur->afe_base + AFE2_DACVP_OFF) {
        CHECK(val & AFE2_DACVP_EN, "DAC enable clear");
        if (cur->edge_switch_en) {
            CHECK(tia_word == afe2_tia_word(cur->rf_edge_n), "DAC edge outside the edge code");
            if (clk - last_rf_change < edge_lead_min) edge_lead_min = clk - last_rf_change;
        } else {
            CHECK(tia_word == afe2_tia_word(cur->rf_meas_n), "legacy: RF not at meas code");
        }
        dac_word = val; n_dac++; last_dac_t = clk;
    } else {
        CHECK(0, "write to unexpected address 0x%x", addr);
    }
}

static uint32_t mock_now(void *ctx)
{
    (void)ctx;
    clk += clk_step;
    if (need_t0) { run_t0 = clk; need_t0 = 0; }
    last_read = clk;
    return clk;
}

static void mock_sample(void *ctx, uint16_t k, int phase)
{
    (void)ctx; (void)k; (void)phase;
    n_samp++;
    CHECK(tia_word == afe2_tia_word(cur->rf_meas_n), "sample at the wrong code (k=%u ph=%d)", k, phase);
    if (clk - last_rf_change < sample_gap_min) sample_gap_min = clk - last_rf_change;
}

/* one conversion: takes conv_us, returns the time since the last DAC edge (us),
 * so a window's mean is the time of its midpoint after the edge */
static int32_t mock_convert(void *ctx)
{
    (void)ctx;
    CHECK(tia_word == afe2_tia_word(cur->rf_meas_n), "conversion at the wrong code");
    if (clk - last_rf_change < sample_gap_min) sample_gap_min = clk - last_rf_change;
    if (n_conv == 0 || clk - last_conv_t > 1000u) win_first_t = clk;   /* a new window started */
    starts[n_conv & 15u] = clk;
    n_conv++; last_conv_t = clk;
    clk += conv_us;
    if (stall_every && n_conv % stall_every == 0u) clk += stall_us;
    return (int32_t)(clk - conv_us / 2u - last_dac_t);
}

static void mock_window_done(void *ctx, uint16_t k, int phase, int32_t mean, uint32_t n)
{
    const dpv_cfg_t *c = cur;
    /* expected midpoint after the edge that started this phase (late service moves it by < 2 periods) */
    uint32_t from_edge = (phase ? c->t_pulse_us : c->t_period_us - c->t_pulse_us) - c->t_sample_lead_us
                         - c->t_window_us / 2u;
    int32_t e = mean - (int32_t)from_edge;
    uint32_t span = last_conv_t + conv_us - win_first_t;
    (void)ctx;
    n_win++;
    CHECK(k < c->n_steps, "window k=%u", k);
    {   /* stopping rule: the exit read is at or past the close and no conversion started at or
         * after it (the per-conversion rule exactly); with stalls, at most DPV_WIN_POLL_N - 1 did */
        dpv_event_t ev;
        uint32_t i, ne = dpv_event_count(c), close = 0, over = 0;
        for (i = 0; i < ne; i++) {
            dpv_event_get(c, i, &ev);
            if (ev.k == k && ev.kind == (phase ? DPV_EV_SAMPLE_PULSE : DPV_EV_SAMPLE_BASE)) { close = run_t0 + ev.t_end_us; break; }
        }
        CHECK(i < ne, "window k=%u ph=%d: no event", k, phase);
        for (i = 0; i < 16u; i++) if (i < n_conv && starts[i] >= close) over++;
        if (over > over_max) over_max = over;
        if (last_read < close) n_exit_late++;
    }
    if (n < win_n_min) win_n_min = n;
    if (n > win_n_max) win_n_max = n;
    if (e < 0) e = -e;
    if (e > mean_err_max) mean_err_max = e;
    CHECK(span + 2u * (clk_step + conv_us) + stall_us >= c->t_window_us &&
          span <= c->t_window_us + clk_step + conv_us + (stall_us + conv_us) * (DPV_WIN_POLL_N - 1u) * (stall_every != 0u),
          "window k=%u ph=%d spans %u us", k, phase, span);
}

static int run_case_w(const char *name, uint32_t pre, uint32_t post, int en, uint32_t step,
                      uint32_t win, uint32_t conv, int expect)
{
    dpv_cfg_t c;
    dpv_hooks_t h = { mock_now, mock_sample, NULL, mock_convert, mock_window_done };
    int st, f0 = fails;
    dpv_cfg_defaults(&c);
    c.afe_base = AFE2_SITE_BASE(2);
    c.e_start = 1556; c.e_step = 7; c.e_pulse = 82; c.n_steps = 213;
    c.edge_pre_us = pre; c.edge_post_us = post; c.edge_switch_en = (uint8_t)en;
    c.t_window_us = win;
    if (expect == -5) h.convert = 0;
    cur = &c; clk = 1000u; clk_step = step; tia_word = 0xFFFFFFFFu; dac_word = 0;
    last_rf_change = 0; n_writes = 0; n_dac = 0; n_samp = 0;
    edge_lead_min = edge_tail_min = sample_gap_min = 0xFFFFFFFFu;
    conv_us = conv; n_conv = n_win = 0; win_n_min = 0xFFFFFFFFu; win_n_max = 0; last_conv_t = 0;
    conv_to_rf_min = 0xFFFFFFFFu; mean_err_max = 0; win_first_t = 0;
    need_t0 = 1; over_max = 0; n_exit_late = 0;
    st = dpv_run(&c, &h);
    if (expect) {
        CHECK(st == expect, "%s: dpv_run returned %d, expected %d", name, st, expect);
        printf("%-30s rejected (%d) as expected  %s\n", name, st, fails == f0 ? "PASS" : "FAIL");
        return fails == f0;
    }
    CHECK(st == 0, "%s: dpv_run returned %d", name, st);
    if (win) {
        uint32_t per = step + conv, gap = c.t_pulse_us - c.t_sample_lead_us - win - post;
        CHECK(n_samp == 0 && n_win == 2u * c.n_steps, "%s: %u point samples, %u windows", name, n_samp, n_win);
        /* one clock read per DPV_WIN_POLL_N conversions away from the close */
        CHECK(win_n_min + 2u >= win / (per + stall_us / (stall_every ? stall_every : 1u)) &&
              win_n_max <= win / conv + 2u, "%s: %u..%u conversions per window", name, win_n_min, win_n_max);
        CHECK(n_exit_late == 0u, "%s: %u windows exited before the close", name, n_exit_late);
        CHECK(over_max <= (stall_every ? DPV_WIN_POLL_N - 1u : 0u), "%s: up to %u conversions started after the close",
              name, over_max);
        /* the tail (clock read after every conversion over ~2 blocks) is sparser than the body,
         * which moves the centroid earlier by up to about one block (DPV_WIN_POLL_N conv + read) */
        CHECK(mean_err_max <= (int32_t)(per + conv + DPV_WIN_POLL_N * conv + step + stall_us),
              "%s: window mean off its midpoint by %d us", name, mean_err_max);
        if (en) {
            CHECK(sample_gap_min + step >= gap, "%s: conversion %u us after an RF change", name, sample_gap_min);
            CHECK(conv_to_rf_min + per + (stall_us + conv) * (DPV_WIN_POLL_N - 1u) * (stall_every != 0u) >=
                  c.t_sample_lead_us - pre, "%s: conversion %u us before an RF change",
                  name, conv_to_rf_min);
        }
        printf("%-30s writes %5u  lead_min %5u us  tail_min %5u us  conv %u..%u/window  gap %5u/%5u us  mean err %d us  over %u  %s\n",
               name, n_writes, en ? edge_lead_min : 0, en ? edge_tail_min : 0, win_n_min, win_n_max,
               en ? sample_gap_min : 0, en ? conv_to_rf_min : 0, mean_err_max, over_max, fails == f0 ? "PASS" : "FAIL");
        return fails == f0;
    }
    CHECK(n_samp == 2u * c.n_steps, "%s: %u samples", name, n_samp);
    CHECK(n_dac == 1u + 2u * c.n_steps, "%s: %u DAC writes", name, n_dac);
    CHECK(tia_word == afe2_tia_word(c.rf_meas_n), "%s: ladder not left at meas code", name);
    CHECK((dac_word & 0xFFFu) == c.e_start, "%s: DAC not back at e_start", name);
    if (en) {
        CHECK(edge_lead_min + step >= pre, "%s: edge lead %u < pre", name, edge_lead_min);
        CHECK(edge_tail_min + step >= post, "%s: edge tail %u < post", name, edge_tail_min);
        CHECK(sample_gap_min + step >= c.t_sample_lead_us - pre, "%s: sample %u us after an RF change", name, sample_gap_min);
    }
    printf("%-30s writes %5u  lead_min %5u us  tail_min %5u us  sample_gap_min %6u us  %s\n",
           name, n_writes, en ? edge_lead_min : 0, en ? edge_tail_min : 0, en ? sample_gap_min : 0,
           fails == f0 ? "PASS" : "FAIL");
    return fails == f0;
}

/* legacy point sample: W = 0 */
static int run_case(const char *name, uint32_t pre, uint32_t post, int en, uint32_t step, int expect)
{
    return run_case_w(name, pre, post, en, step, 0u, 0u, expect);
}

int main(void)
{
    dpv_cfg_t d;
    /* code words */
    CHECK(afe2_tia_word(90) == ((1u << 6) | 26u), "N=90 word 0x%x", afe2_tia_word(90));
    CHECK(afe2_tia_word(1) == 1u, "N=1 word");
    CHECK(afe2_tia_word(319) == ((15u << 6) | 63u), "N=319 word");
    CHECK(afe2_tia_word(128) == (3u << 6), "N=128 word");
    dpv_cfg_defaults(&d);
    CHECK(d.t_window_us == 30000u && d.t_sample_lead_us == 5000u && d.t_pulse_us == 50000u &&
          d.t_period_us == 200000u && d.edge_pre_us == 1000u && d.edge_post_us == 4000u, "defaults");
    /* rounding divide */
    CHECK(dpv_mean_round(7, 2) == 4 && dpv_mean_round(-7, 2) == -4 && dpv_mean_round(5, 3) == 2 &&
          dpv_mean_round(-5, 3) == -2 && dpv_mean_round(0, 9) == 0 && dpv_mean_round(1, 0) == 0, "mean_round");
    CHECK(dpv_mean_round((int64_t)6522 * 261888, 6522) == 261888 &&
          dpv_mean_round(-(int64_t)6522 * 261888 - 3260, 6522) == -261888 &&
          dpv_mean_round(-(int64_t)6522 * 261888 - 3261, 6522) == -261889, "mean_round, 6522 x Q8 full scale");
    /* sampling window (default 30 ms) */
    run_case_w("W 30 ms, edge 1/4 ms", 1000, 4000, 1, 1, 30000, 5, 0);
    run_case_w("W 30 ms, 1/4 ms, 300 us latency", 1000, 4000, 1, 300, 30000, 5, 0);
    run_case_w("W 30 ms, edge 0.5/2 ms", 500, 2000, 1, 2, 30000, 9, 0);
    run_case_w("W 30 ms, switch off", 1000, 4000, 0, 1, 30000, 5, 0);
    run_case_w("W 41 ms: post + ts + W = tp", 1000, 4000, 1, 1, 41000, 5, 0);
    run_case_w("W 42 ms: post + ts + W > tp", 1000, 4000, 1, 1, 42000, 5, -2);
    run_case_w("W 30 ms, no convert hook", 1000, 4000, 1, 1, 30000, 5, -5);
    /* tile-like costs: read 9 us (mtime / 24), conversion 7 us */
    run_case_w("W 30 ms, read 9 us, conv 7 us", 1000, 4000, 1, 9, 30000, 7, 0);
    /* a 400 us stall every 499 conversions (ISR): the close may overrun, by < DPV_WIN_POLL_N */
    stall_every = 499u; stall_us = 400u;
    run_case_w("W 30 ms, 400 us stall / 499 conv", 1000, 4000, 1, 9, 30000, 7, 0);
    stall_every = 0u; stall_us = 0u;
    /* legacy point sample */
    run_case("window 0.5/2 ms", 500, 2000, 1, 7, 0);
    run_case("window 0.2/1 ms", 200, 1000, 1, 7, 0);
    run_case("window 1/4 ms", 1000, 4000, 1, 7, 0);
    run_case("0.5/2 ms, 300 us latency", 500, 2000, 1, 300, 0);
    run_case("legacy (switch off)", 500, 2000, 0, 7, 0);
    run_case("pre >= ts", 5000, 2000, 1, 7, -2);
    run_case("post + ts > tp", 500, 46000, 1, 7, -2);
    printf("%s (%d failures)\n", fails ? "FAILED" : "ALL PASS", fails);
    return fails ? 1 : 0;
}
