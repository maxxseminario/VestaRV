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

static uint32_t mock_now(void *ctx) { (void)ctx; clk += clk_step; return clk; }

static void mock_sample(void *ctx, uint16_t k, int phase)
{
    (void)ctx; (void)k; (void)phase;
    n_samp++;
    CHECK(tia_word == afe2_tia_word(cur->rf_meas_n), "sample at the wrong code (k=%u ph=%d)", k, phase);
    if (clk - last_rf_change < sample_gap_min) sample_gap_min = clk - last_rf_change;
}

static int run_case(const char *name, uint32_t pre, uint32_t post, int en, uint32_t step, int expect)
{
    dpv_cfg_t c;
    dpv_hooks_t h = { mock_now, mock_sample, NULL };
    int st, f0 = fails;
    dpv_cfg_defaults(&c);
    c.afe_base = AFE2_SITE_BASE(2);
    c.e_start = 1556; c.e_step = 7; c.e_pulse = 82; c.n_steps = 213;
    c.edge_pre_us = pre; c.edge_post_us = post; c.edge_switch_en = (uint8_t)en;
    cur = &c; clk = 1000u; clk_step = step; tia_word = 0xFFFFFFFFu; dac_word = 0;
    last_rf_change = 0; n_writes = 0; n_dac = 0; n_samp = 0;
    edge_lead_min = edge_tail_min = sample_gap_min = 0xFFFFFFFFu;
    st = dpv_run(&c, &h);
    if (expect) {
        CHECK(st == expect, "%s: dpv_run returned %d, expected %d", name, st, expect);
        printf("%-26s rejected (%d) as expected  %s\n", name, st, fails == f0 ? "PASS" : "FAIL");
        return fails == f0;
    }
    CHECK(st == 0, "%s: dpv_run returned %d", name, st);
    CHECK(n_samp == 2u * c.n_steps, "%s: %u samples", name, n_samp);
    CHECK(n_dac == 1u + 2u * c.n_steps, "%s: %u DAC writes", name, n_dac);
    CHECK(tia_word == afe2_tia_word(c.rf_meas_n), "%s: ladder not left at meas code", name);
    CHECK((dac_word & 0xFFFu) == c.e_start, "%s: DAC not back at e_start", name);
    if (en) {
        CHECK(edge_lead_min + step >= pre, "%s: edge lead %u < pre", name, edge_lead_min);
        CHECK(edge_tail_min + step >= post, "%s: edge tail %u < post", name, edge_tail_min);
        CHECK(sample_gap_min + step >= c.t_sample_lead_us - pre, "%s: sample %u us after an RF change", name, sample_gap_min);
    }
    printf("%-26s writes %5u  lead_min %5u us  tail_min %5u us  sample_gap_min %6u us  %s\n",
           name, n_writes, en ? edge_lead_min : 0, en ? edge_tail_min : 0, en ? sample_gap_min : 0,
           fails == f0 ? "PASS" : "FAIL");
    return fails == f0;
}

int main(void)
{
    /* code words */
    CHECK(afe2_tia_word(90) == ((1u << 6) | 26u), "N=90 word 0x%x", afe2_tia_word(90));
    CHECK(afe2_tia_word(1) == 1u, "N=1 word");
    CHECK(afe2_tia_word(319) == ((15u << 6) | 63u), "N=319 word");
    CHECK(afe2_tia_word(128) == (3u << 6), "N=128 word");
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
