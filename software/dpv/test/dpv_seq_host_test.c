/* Host test for dpv_seq.c: the calibration sequence and calibrated readout on
 * one mock site with a mismatched SAR (bit weights, 0.5 LSB dither noise), a
 * mismatched R-2R DAC (bit-weight errors -> pulse-amplitude error), a mux,
 * a tester DMM on the ATP pad and a reversible DPV peak on the TIA.
 * Checks: refusal without no_sample; SAR sweep before any K5b read; mux/DAC
 * exit state; DMM and on-chip K5b deltas; the calibrated peak against the
 * ideal-chip peak, with negative controls (raw, SAR-only, K5b-only);
 * SAR-failure fallback; the 2 KiB rate table (dpv_seq_lut_build) against
 * sar_cal_apply_q8 for every code and every 16-bit convert value, with
 * corrupted-entry negative controls, and LUT vs no-LUT runs bit-identical.
 * build: cc -std=c99 -DDPV_HOST_TEST -I.. ../dpv_rf.c ../dpv_cal.c ../sar_cal.c ../dpv_seq.c dpv_seq_host_test.c -lm */
#include <stdio.h>
#include <math.h>
#include <stdlib.h>
#include "dpv_seq.h"

static int fails;
#define CHECK(c, ...) do { if (!(c)) { fails++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

/* ---- mock site ------------------------------------------------------------ */
#define SITE 2u
static uint32_t base;
static uint32_t dac = 2048u, mux = AFE2_MUX_RESET, n_bad;
static double dac_err_uv[12], sar_w[10];
static const double V0 = 0.4408, LSB = 1.5909e-3, NOISE = 0.5;
static double A_RF = 0.30, V_OFF = 1.45, E0 = 1.35, FNRT;  /* TIA: vout = V_OFF - i(E) Rf; di = base - pulse = (I_pulse - I_base) Rf */
static int dead_sar;
static uint32_t n_conv_sweep, n_dmm, conv_at_first_dmm, sweep_done;
static uint32_t lcg = 1u;
static double urand(void) { lcg = lcg * 1664525u + 1013904223u; return (lcg >> 8) * (1.0 / 16777216.0); }
static double grand(void) { double s = 0; int i; for (i = 0; i < 12; i++) s += urand(); return s - 6.0; }

static double dac_v(uint32_t code)
{
    double v = code * 2.5 / 4096.0;
    int b;
    for (b = 0; b < 12; b++) if (code & (1u << b)) v += dac_err_uv[b] * 1e-6;
    return v;
}
static double i_far(double e) { return 1.0 / (1.0 + exp(-(e - E0) * FNRT)); }  /* x A_RF, rises with E */
static double adc_in(void)
{
    switch (mux & 0xFu) {
    case AFE2_ADCSEL_VPATTERN: return dac_v(dac);
    case AFE2_ADCSEL_TIA:      return V_OFF - A_RF * i_far(dac_v(dac));
    default: n_bad++; return 0.0;
    }
}
static uint16_t sar_conv(double v)
{
    double x = v - V0 + NOISE * LSB * grand();
    uint16_t c = 0;
    int j, k;
    if (dead_sar) return 512u;
    for (j = 9; j >= 0; j--) {
        uint16_t t = (uint16_t)(c | (1u << j));
        double w = 0;
        for (k = 0; k < 10; k++) if ((t >> k) & 1) w += sar_w[k];
        if (x >= w) c = t;
    }
    return c;
}
void dpv_mmio_write(uint32_t addr, uint32_t val)
{
    if (addr == base + AFE2_DACVP_OFF) { if (!(val & AFE2_DACVP_EN)) n_bad++; dac = val & 0xFFFu; }
    else if (addr == base + AFE2_MUX_OFF) mux = val;
    else if (addr == base + AFE2_TIA_OFF) { }
    else n_bad++;
}
static uint32_t t_now, t_tick = 250u, t_conv;
static uint16_t hw_convert(void *ctx)
{
    (void)ctx;
    t_now += t_conv;
    if ((mux & 0xFu) == AFE2_ADCSEL_VPATTERN && !sweep_done) n_conv_sweep++;
    return sar_conv(adc_in());
}
static int32_t mock_dmm(void *ctx, uint16_t code)
{
    (void)ctx;
    CHECK(code == dac, "DMM read for %u, DAC holds %u", code, dac);
    CHECK(((mux >> 4) & 0xFu) == AFE2_ATPSEL_VPATTERN, "DMM read with ATPSEL %u", (mux >> 4) & 0xFu);
    if (n_dmm++ == 0) conv_at_first_dmm = n_conv_sweep;
    return (int32_t)lround(dac_v(code) * 1e6);
}
static uint32_t hw_now(void *ctx) { (void)ctx; return t_now += t_tick; }

static void reset_chip(void)
{
    int j;
    for (j = 0; j < 12; j++) dac_err_uv[j] = 0.0;
    dac_err_uv[3] = -60.0; dac_err_uv[6] = 400.0; dac_err_uv[9] = 150.0; dac_err_uv[11] = -300.0;
    for (j = 0; j < 10; j++) sar_w[j] = LSB * (double)(1u << j);
    sar_w[9] *= 1.004; sar_w[8] *= 0.999; sar_w[7] *= 1.003; sar_w[5] *= 1.01; sar_w[3] *= 0.98;
    dead_sar = 0; n_bad = 0; n_conv_sweep = n_dmm = conv_at_first_dmm = sweep_done = 0;
}

/* scan: HE4-like, peak at base code 2214 (k = 20) */
static dpv_cfg_t cfg;
static void scan_cfg(void)
{
    dpv_cfg_defaults(&cfg);
    cfg.afe_base = base; cfg.e_start = 2214u - 20u * 7u; cfg.e_step = 7; cfg.e_pulse = 82; cfg.n_steps = 41;
}

/* peak (k = 20) of a run, Q8 SAR LSB, through dpv_run. Default: the 30 ms sampling
 * window (dpv_seq_convert + dpv_seq_window_done, 4 us per conversion + 1 us per clock
 * read -> 6000 conversions per window with a read after every conversion, ~7200 with
 * DPV_WIN_POLL_N). point = 1: legacy W = 0, dpv_seq_sample, 2^12 back-to-back conversions.
 * run_lut: table for the window readout (NULL = sar_cal_apply_q8 per conversion). */
static uint32_t last_n_min;
static const int16_t *run_lut;
static int32_t di[64];
static int32_t run_peak_mode(const sar_cal_t *sc, const dpv_cal_t *dc, uint16_t *n_uncov, int point)
{
    dpv_seq_hw_t hw = { hw_convert, 0, 0, 0 };
    dpv_seq_read_t r = { 0 };
    dpv_hooks_t h = { 0 };
    dpv_cfg_t c = cfg;
    r.cfg = &c; r.sc = sc; r.dc = dc; r.hw = &hw; r.now_us = hw_now; r.lg_box = 12; r.di_q8 = di;
    r.n_min = 0xFFFFFFFFu; r.lut_d = run_lut;
    h.now_us = dpv_seq_now_us; h.ctx = &r;
    if (point) { c.t_window_us = 0; h.sample = dpv_seq_sample; t_tick = 250u; t_conv = 0u; }
    else { h.convert = dpv_seq_convert; h.window_done = dpv_seq_window_done; t_tick = 1u; t_conv = 4u; }
    CHECK(dpv_run(&c, &h) == 0, "dpv_run");
    if (n_uncov) *n_uncov = r.n_uncov;
    last_n_min = r.n_min;
    return di[20];
}
static int32_t run_peak(const sar_cal_t *sc, const dpv_cal_t *dc, uint16_t *n_uncov)
{
    return run_peak_mode(sc, dc, n_uncov, 0);
}

/* ---- rate table ------------------------------------------------------------ */
static uint16_t code_feed;
static uint16_t feed_convert(void *ctx) { (void)ctx; return code_feed; }

/* every 16-bit value the convert hook can return (all 12-bit codes included) through
 * dpv_seq_convert with and without the table; returns the number that differ */
static uint32_t lut_mismatches(const sar_cal_t *sc, const int16_t *lut)
{
    dpv_seq_hw_t hw = { feed_convert, 0, 0, 0 };
    dpv_seq_read_t a = { 0 }, b;
    uint32_t v, n = 0;
    a.hw = &hw; a.sc = sc; b = a; b.lut_d = lut;
    for (v = 0; v < 65536u; v++) {
        int32_t ya, yb;
        code_feed = (uint16_t)v;
        ya = dpv_seq_convert(&a);
        yb = dpv_seq_convert(&b);
        if (ya != yb) n++;
    }
    return n;
}

static void lut_tests(const sar_cal_t *fit, const dpv_cal_t *dc)
{
    static int16_t lut[DPV_SEQ_LUT_N];
    sar_cal_t sc;
    uint32_t i, j, n_sets = 0, bad = 0;
    int32_t dmax = 0;

    /* equivalence: identity, NULL, the fitted weights, 500 random sets inside sar_cal's
     * weight tolerance (0.5 LSB + 2.9 %), and the four all-edge sets */
    for (i = 0; i < 505u; i++) {
        const sar_cal_t *p = &sc;
        sar_cal_identity(&sc);
        if (i == 1) p = 0;
        else if (i == 2) p = fit;
        else if (i >= 3) {
            for (j = 0; j < 10u; j++) {
                int32_t nom = (int32_t)(1u << j) << 16;
                int32_t tol = (SAR_CAL_ONE >> 1) + (nom >> 5) - (nom >> 9);
                double u = (i < 7u) ? ((((i - 3u) >> (j & 1u)) & 1u) ? 1.0 : -1.0) : 2.0 * urand() - 1.0;
                sc.w_q16[j] = nom + (int32_t)(u * tol);
            }
        }
        CHECK(dpv_seq_lut_build(p, lut) == 0, "set %u: build", i);
        CHECK(dpv_seq_lut_check(p, lut) == -1, "set %u: check", i);
        bad += lut_mismatches(p, lut);
        for (j = 0; j < DPV_SEQ_LUT_N; j++) if (abs(lut[j]) > dmax) dmax = abs(lut[j]);
        n_sets++;
    }
    CHECK(bad == 0, "table differs from sar_cal_apply_q8 at %u inputs", bad);
    printf("rate table: %u weight sets x 65536 convert values (1024 codes x 64 aliases): %u differ; max |delta| %d (int16)\n",
           n_sets, bad, dmax);

    /* negative controls: one corrupted entry is caught by the check and by the exhaustive compare */
    {
        static const uint16_t at[] = { 0u, 1u, 511u, 512u, 767u, 1023u };
        uint32_t caught = 0;
        CHECK(dpv_seq_lut_build(fit, lut) == 0, "fit build");
        for (i = 0; i < sizeof at / sizeof at[0]; i++) {
            int16_t keep = lut[at[i]];
            int k;
            for (k = 0; k < 2; k++) {
                lut[at[i]] = (int16_t)(k ? keep ^ (int16_t)0x4000 : keep + 1);
                if (dpv_seq_lut_check(fit, lut) == (int32_t)at[i] && lut_mismatches(fit, lut) == 64u) caught++;
            }
            lut[at[i]] = keep;
        }
        CHECK(caught == 12u && dpv_seq_lut_check(fit, lut) == -1, "negctrl: %u of 12 corruptions caught", caught);
        printf("rate table negative control: %u of 12 corrupted entries caught (check + 64 aliases each)\n", caught);
    }
    /* weights far outside tolerance: a delta leaves int16, the build refuses */
    sar_cal_identity(&sc);
    sc.w_q16[9] += 200 << 16;
    CHECK(dpv_seq_lut_build(&sc, lut) == -1, "out-of-range weights must be refused");

    /* end to end: the 30 ms window run with and without the table, same noise sequence */
    {
        static int32_t d0[64];
        uint32_t lcg0 = lcg, n0;
        int k, same = 1;
        CHECK(dpv_seq_lut_build(fit, lut) == 0, "fit build");
        run_lut = 0; (void)run_peak(fit, dc, 0); n0 = last_n_min;
        for (k = 0; k < 41; k++) d0[k] = di[k];
        lcg = lcg0;
        run_lut = lut; (void)run_peak(fit, dc, 0);
        run_lut = 0;
        for (k = 0; k < 41; k++) if (di[k] != d0[k]) same = 0;
        CHECK(same && n0 == last_n_min, "LUT run differs from the apply_q8 run");
        printf("window run with table vs sar_cal_apply_q8: 41 differences %s, n_min %u / %u\n",
               same ? "bit-identical" : "DIFFER", n0, last_n_min);
    }
}

int main(void)
{
    dpv_seq_cfg_t sc_cfg;
    dpv_seq_marker_t mk;
    static dpv_seq_work_t wk;
    sar_cal_t sc;
    dpv_cal_t dc_dmm, dc_oc;
    int32_t corr[11];
    dpv_seq_hw_t hw_dmm = { hw_convert, 0, mock_dmm, 0 }, hw_oc = { hw_convert, 0, 0, 0 };
    double de_true, de_ref, ideal, ideal_cal, p_raw, p_sar, p_k5b, p_both, p_oc;
    uint16_t nu;
    int st;

    base = AFE2_SITE_BASE(SITE);
    FNRT = 96485.33212 / (8.314462618 * 310.15);
    reset_chip(); scan_cfg();
    de_true = dac_v(2214u + 82u) - dac_v(2214u);
    de_ref = DPV_CAL_REF_UV_DEF * 1e-6;
    E0 = dac_v(2214u) + de_true / 2;             /* true peak exactly at base 2214 */
    ideal = 256.0 * A_RF * tanh(FNRT * de_ref / 4) / LSB;
    printf("pulse at 2214: %.1f uV (ref %u), ideal peak %.2f LSB\n", de_true * 1e6, DPV_CAL_REF_UV_DEF, ideal / 256);

    dpv_seq_cfg_defaults(&sc_cfg);
    mk.cfg = &cfg; mk.peak_code = 2214u; mk.tag = 2;

    /* refusal: no_sample not asserted, nothing written */
    mux = 0x12345u;
    st = dpv_seq_calibrate(base, &sc_cfg, &hw_dmm, &mk, 1, &wk, &sc, corr, &dc_dmm);
    CHECK(st == DPV_SEQ_E_SAMPLE && mux == 0x12345u && n_conv_sweep == 0, "refusal st %d", st);
    CHECK(sar_cal_validate(&sc) == SAR_CAL_OK && dc_dmm.n_win == 0, "outputs valid after refusal");
    mux = AFE2_MUX_RESET;
    sc_cfg.no_sample = 1;

    /* DMM baseline */
    st = dpv_seq_calibrate(base, &sc_cfg, &hw_dmm, &mk, 1, &wk, &sc, corr, &dc_dmm);
    sweep_done = 1;
    CHECK(st == 0, "calibrate (DMM) st 0x%x", (unsigned)st);
    CHECK(n_conv_sweep >= 2701u * 16u && conv_at_first_dmm == n_conv_sweep, "SAR sweep (%u conv) ran before K5b", n_conv_sweep);
    CHECK(n_dmm == 17u * 4u, "68 DMM reads, got %u", n_dmm);
    CHECK(mux == AFE2_MUX_RESET && dac == sc_cfg.park_code && n_bad == 0, "exit mux 0x%x dac %u bad %u", mux, dac, n_bad);
    CHECK(dpv_cal_check(&dc_dmm) == 0 && dc_dmm.n_win == 1 && dc_dmm.win[0].n == 17, "K5b table");
    CHECK(fabs(dc_dmm.win[0].dv_uv[8] - (de_true * 1e6 - DPV_CAL_REF_UV_DEF)) <= 1.0, "DMM delta at peak %d vs %.1f",
          dc_dmm.win[0].dv_uv[8], de_true * 1e6 - DPV_CAL_REF_UV_DEF);
    CHECK(sar_cal_validate(&sc) == SAR_CAL_OK, "sar_cal valid");

    /* readout: raw, SAR only, K5b only, both */
    p_raw = run_peak(0, 0, 0);
    p_sar = run_peak(&sc, 0, 0);
    p_k5b = run_peak(0, &dc_dmm, 0);
    p_both = run_peak(&sc, &dc_dmm, &nu);
    /* sar_cal keeps the converter's own full scale (sum of weights = 1023 fitted LSB); K3 removes that gain,
     * so calibrated peaks are compared with the ideal peak in fitted-LSB units */
    {
        double fs = 0; int j;
        for (j = 0; j < 10; j++) fs += sar_w[j];
        ideal_cal = ideal * 1023.0 * LSB / fs;
    }
    printf("peak error vs ideal chip: raw %+.3f %%  SAR cal %+.3f %%  K5b %+.3f %%  both %+.3f %%  (uncovered %u)\n",
           100 * (p_raw / ideal - 1), 100 * (p_sar / ideal_cal - 1), 100 * (p_k5b / ideal - 1), 100 * (p_both / ideal_cal - 1), nu);
    CHECK(fabs(p_both / ideal_cal - 1) < 0.001, "both: %.4f %%", 100 * (p_both / ideal_cal - 1));
    CHECK(fabs(p_raw / ideal - 1) > 0.003, "negctrl raw must miss: %.4f %%", 100 * (p_raw / ideal - 1));
    CHECK(fabs(p_sar / ideal_cal - 1) > 0.003, "negctrl SAR-only must miss (K5b term): %.4f %%", 100 * (p_sar / ideal_cal - 1));
    CHECK(fabs(p_k5b / ideal - 1) > 0.002, "negctrl K5b-only must miss (SAR term): %.4f %%", 100 * (p_k5b / ideal - 1));
    CHECK(nu == 41u - 17u, "uncovered %u", nu);
    CHECK(cfg.t_window_us == 30000u && last_n_min >= 7000u && last_n_min <= 7500u && last_n_min >= DPV_WINDOW_N_MIN_30MS,
          "window: %u conversions", last_n_min);
    lut_tests(&sc, &dc_dmm);
    {   /* legacy point mode (W = 0) gives the same peak on this time-invariant mock */
        uint32_t n_w = last_n_min;
        double p_pt = run_peak_mode(&sc, &dc_dmm, 0, 1);
        printf("window 30 ms: %u conversions/window, peak %+.3f %%; point mode (W = 0) %+.3f %%\n", n_w,
               100 * (p_both / ideal_cal - 1), 100 * (p_pt / ideal_cal - 1));
        CHECK(fabs(p_pt / ideal_cal - 1) < 0.001, "point mode both: %.4f %%", 100 * (p_pt / ideal_cal - 1));
    }

    /* on-chip K5b (no meter): anchors from K5 (here the true DAC) */
    sc_cfg.anchor_uv[0] = (int32_t)lround(dac_v(DPV_SEQ_ANCHOR_LO) * 1e6);
    sc_cfg.anchor_uv[1] = (int32_t)lround(dac_v(DPV_SEQ_ANCHOR_HI) * 1e6);
    sweep_done = 0; n_conv_sweep = 0;
    st = dpv_seq_calibrate(base, &sc_cfg, &hw_oc, &mk, 1, &wk, &sc, corr, &dc_oc);
    sweep_done = 1;
    CHECK(st == 0 && dc_oc.n_win == 1, "calibrate (on-chip) st 0x%x", (unsigned)st);
    CHECK(mux == AFE2_MUX_RESET && n_bad == 0, "on-chip exit mux 0x%x", mux);
    CHECK(abs(dc_oc.win[0].dv_uv[8] - dc_dmm.win[0].dv_uv[8]) <= 40, "on-chip delta %d vs DMM %d",
          dc_oc.win[0].dv_uv[8], dc_dmm.win[0].dv_uv[8]);
    p_oc = run_peak(&sc, &dc_oc, 0);
    printf("on-chip K5b: delta %d uV (DMM %d), peak error %+.3f %%\n", dc_oc.win[0].dv_uv[8], dc_dmm.win[0].dv_uv[8],
           100 * (p_oc / ideal_cal - 1));
    CHECK(fabs(p_oc / ideal_cal - 1) < 0.001, "on-chip both: %.4f %%", 100 * (p_oc / ideal_cal - 1));

    /* SAR failure: identity weights, on-chip K5b skipped, DMM K5b still runs */
    dead_sar = 1;
    st = dpv_seq_calibrate(base, &sc_cfg, &hw_oc, &mk, 1, &wk, &sc, corr, &dc_oc);
    CHECK(st == (DPV_SEQ_W_SAR | DPV_SEQ_W_NOK5B) && dc_oc.n_win == 0 && sc.w_q16[9] == (512 << 16), "SAR fail on-chip st 0x%x", (unsigned)st);
    st = dpv_seq_calibrate(base, &sc_cfg, &hw_dmm, &mk, 1, &wk, &sc, corr, &dc_dmm);
    CHECK(st == DPV_SEQ_W_SAR && dc_dmm.n_win == 1, "SAR fail DMM st 0x%x", (unsigned)st);
    CHECK(mux == AFE2_MUX_RESET, "exit mux after failure 0x%x", mux);

    printf("dpv_seq_host_test: %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
    return fails != 0;
}
