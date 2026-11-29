/* Host test for dpv_cal.c: constants, window planning, ABBA measurement against a
 * mock R-2R DAC with INL and drift, fixed-point correction against the exact
 * tanh ratio, a calibrated DPV peak, table integrity, MUX routing.
 * build: cc -std=c99 -DDPV_HOST_TEST -I.. ../dpv_rf.c ../dpv_cal.c dpv_cal_host_test.c -lm */
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include "dpv_cal.h"

static int fails;
#define CHECK(c, ...) do { if (!(c)) { fails++; if (fails < 30) { printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } } while (0)

/* ---- mock AFE: one site, DAC with bit-weight errors (R-2R INL), MMIO log */
#define SITE 1u
static uint32_t base_addr;
static uint32_t dac_code = 0xFFFFu, mux_word = 0xFFFFFFFFu, n_mux, n_dac, bad_wr;
static double w_err_uv[12];           /* per-bit weight error, uV */
static double drift_uv_per_read, noise_uv;
static uint32_t n_read;
static uint32_t lcg = 12345u;
static double urand(void) { lcg = lcg * 1103515245u + 12345u; return ((lcg >> 8) & 0xFFFFu) / 65536.0; }
static double grand(void) { double s = 0; int i; for (i = 0; i < 12; i++) s += urand(); return s - 6.0; }

static double dac_uv(uint32_t code)   /* true output, uV */
{
    double v = code * 2.5e6 / 4096.0;
    int b;
    for (b = 0; b < 12; b++) if (code & (1u << b)) v += w_err_uv[b];
    return v;
}

void dpv_mmio_write(uint32_t addr, uint32_t val)
{
    if (addr == base_addr + AFE2_DACVP_OFF) {
        if (!(val & AFE2_DACVP_EN)) bad_wr++;
        dac_code = val & 0xFFFu; n_dac++;
    } else if (addr == base_addr + AFE2_MUX_OFF) {
        mux_word = val; n_mux++;
    } else {
        bad_wr++;
    }
}

static uint32_t want_mux;
static int32_t mock_read(void *ctx, uint16_t code)
{
    (void)ctx;
    CHECK(code == dac_code, "read for code %u but DAC holds %u", code, dac_code);
    CHECK(mux_word == want_mux, "read with MUX 0x%x, want 0x%x", mux_word, want_mux);
    n_read++;
    return (int32_t)lround(dac_uv(code) + drift_uv_per_read * n_read + noise_uv * grand());
}

static double S_exact, C2_exact;
static double f_tanh(double de_uv) { return tanh(96485.33212 * de_uv * 1e-6 / (4.0 * 8.314462618 * 310.15)); }

static void t_constants(void)
{
    double a = 96485.33212 / (4.0 * 8.314462618 * 310.15), de = 82 * 2.5 / 4096, x = a * de;
    double S = 2 * a / sinh(2 * x), Sp = -4 * a * a * cosh(2 * x) / (sinh(2 * x) * sinh(2 * x));
    S_exact = S * 1e-6; C2_exact = 0.5 * (S * S - Sp) * 1e-12;
    CHECK(fabs(DPV_CAL_REF_UV_DEF - de * 1e6) < 0.5, "ref %u vs %.2f", DPV_CAL_REF_UV_DEF, de * 1e6);
    CHECK(fabs(DPV_CAL_S_Q28_DEF / 268435456.0 / S_exact - 1) < 2e-4, "s_q28 %u vs %.2f", DPV_CAL_S_Q28_DEF, S_exact * 268435456.0);
    CHECK(fabs(DPV_CAL_C2_Q40_DEF / 1099511627776.0 / C2_exact - 1) < 2e-3, "c2_q40 %u vs %.2f", DPV_CAL_C2_Q40_DEF, C2_exact * 1099511627776.0);
    printf("constants: S %.4f %%/mV (s_q28 %u), c2 %.4e /uV^2 (c2_q40 %u)  %s\n",
           S_exact * 1e5, DPV_CAL_S_Q28_DEF, C2_exact, DPV_CAL_C2_Q40_DEF, fails ? "FAIL" : "PASS");
}

static void scan_cfg(dpv_cfg_t *c, uint16_t e_start, int16_t step, int16_t pulse, uint16_t n)
{
    dpv_cfg_defaults(c);
    c->afe_base = base_addr; c->e_start = e_start; c->e_step = step; c->e_pulse = pulse; c->n_steps = n;
}

static void t_plan(void)
{
    dpv_cfg_t c; dpv_cal_win_t w; int n, f0 = fails;
    scan_cfg(&c, 1556, 7, 82, 213);                     /* the dpv_rf host-test scan */
    n = dpv_cal_plan(&c, 2214, DPV_CAL_HALF_STEPS_DEF, 2, &w);   /* HE4 peak base code */
    CHECK(n == 17 && w.n == 17, "HE4 window n=%d", n);
    CHECK(w.base0 == 1556 + 7 * (94 - 8), "HE4 base0 %u", w.base0);    /* k0 = 94 (2214 = 1556 + 7*94) */
    CHECK(w.e_step == 7 && w.e_pulse == 82 && w.tag == 2, "HE4 grid copied");
    n = dpv_cal_plan(&c, 1556, 8, 0, &w);                /* at the start: clipped */
    CHECK(n == 9 && w.base0 == 1556, "clip low n=%d base0=%u", n, w.base0);
    n = dpv_cal_plan(&c, 4000, 8, 0, &w);                /* beyond the end: clipped */
    CHECK(n == 9 && w.base0 == 1556 + 7 * (212 - 8), "clip high n=%d base0=%u", n, w.base0);
    scan_cfg(&c, 3000, -7, 82, 200);                     /* negative sweep */
    n = dpv_cal_plan(&c, 2214, 8, 0, &w);
    CHECK(n == 17 && w.e_step == -7 && w.base0 == 3000 - 7 * (112 - 8), "neg sweep n=%d base0=%u", n, w.base0); /* 3000-7*112 = 2216 nearest */
    CHECK(dpv_cal_plan(&c, 2214, 16, 0, &w) == -5, "half 16 must be rejected (33 > 32 pairs)");
    c.n_steps = 0;
    CHECK(dpv_cal_plan(&c, 2214, 8, 0, &w) < 0, "invalid cfg must be rejected");
    printf("plan: grid-aligned windows, clipping, negative sweep, limits  %s\n", fails == f0 ? "PASS" : "FAIL");
}

static double true_pulse_uv(uint32_t lo, int32_t pulse) { return dac_uv(lo + pulse) - dac_uv(lo); }

static void t_measure(void)
{
    dpv_cfg_t c; dpv_cal_win_t w; dpv_cal_hooks_t h = { mock_read, NULL };
    int b, st, f0 = fails; uint32_t j; double emax = 0;
    for (b = 0; b < 12; b++) w_err_uv[b] = 40.0 * grand() * (b + 1) / 12.0;   /* MSB-heavy INL, ~0.1-0.5 LSB */
    scan_cfg(&c, 1556, 7, 82, 213);
    dpv_cal_plan(&c, 2214, 8, 2, &w);
    /* exact path, strong linear drift: ABBA must cancel it */
    drift_uv_per_read = 3.0; noise_uv = 0; n_read = 0; n_mux = 0; n_dac = 0; bad_wr = 0;
    want_mux = AFE2_MUX(AFE2_ATPSEL_VPATTERN, AFE2_ADCSEL_TIA);
    st = dpv_cal_measure(base_addr, DPV_CAL_PATH_ATP, DPV_CAL_REF_UV_DEF, 0, c.e_start, &w, &h);
    CHECK(st == 0, "measure st %d", st);
    for (j = 0; j < w.n; j++) {
        uint32_t lo = w.base0 + 7u * j;
        double want = true_pulse_uv(lo, 82) - DPV_CAL_REF_UV_DEF, e = fabs(w.dv_uv[j] - want);
        if (e > emax) emax = e;
    }
    CHECK(emax <= 1.0, "ABBA with drift: max |delta error| %.2f uV", emax);
    CHECK(n_read == 4u * w.n, "%u reads for %u pairs", n_read, w.n);
    CHECK(mux_word == AFE2_MUX_RESET && dac_code == c.e_start && bad_wr == 0, "exit state mux 0x%x dac %u bad %u", mux_word, dac_code, bad_wr);
    printf("measure ATP: 17 pairs, 3 uV/read drift, max delta error %.2f uV  %s\n", emax, fails == f0 ? "PASS" : "FAIL");
    /* on-chip routing, 4 repeats, noise: error shrinks as 1/sqrt(8 differences) */
    f0 = fails; emax = 0; drift_uv_per_read = 0; noise_uv = 10.0;
    want_mux = AFE2_MUX(AFE2_ATPSEL_PARK, AFE2_ADCSEL_VPATTERN);
    st = dpv_cal_measure(base_addr, DPV_CAL_PATH_ONCHIP, DPV_CAL_REF_UV_DEF, 2, c.e_start, &w, &h);
    {
        double s2 = 0;
        for (j = 0; j < w.n; j++) {
            double e = w.dv_uv[j] - (true_pulse_uv(w.base0 + 7u * j, 82) - DPV_CAL_REF_UV_DEF);
            s2 += e * e;
        }
        s2 = sqrt(s2 / w.n);
        CHECK(st == 0 && s2 < 10.0, "on-chip 4 reps, 10 uV/read noise: rms delta error %.2f uV (expect ~5)", s2);
        printf("measure on-chip: 4 ABBA reps, 10 uV/read noise, rms delta error %.2f uV  %s\n", s2, fails == f0 ? "PASS" : "FAIL");
    }
    /* negative pulse: stored as magnitude - ref */
    f0 = fails; noise_uv = 0;
    want_mux = AFE2_MUX(AFE2_ATPSEL_VPATTERN, AFE2_ADCSEL_TIA);
    scan_cfg(&c, 2600, 7, -82, 100);
    dpv_cal_plan(&c, 2700, 4, 0, &w);
    dpv_cal_measure(base_addr, DPV_CAL_PATH_ATP, DPV_CAL_REF_UV_DEF, 0, 2600, &w, &h);
    for (j = 0; j < w.n; j++) {
        double want = -true_pulse_uv(w.base0 + 7u * j, -82) - DPV_CAL_REF_UV_DEF;
        CHECK(fabs(w.dv_uv[j] - want) <= 1.0, "neg pulse pair %u: %d vs %.1f", j, w.dv_uv[j], want);
    }
    /* broken ladder: clamp + -6 */
    w_err_uv[6] = 3000.0;
    st = dpv_cal_measure(base_addr, DPV_CAL_PATH_ATP, DPV_CAL_REF_UV_DEF, 0, 2600, &w, &h);
    CHECK(st == -6, "3 mV bit error must return -6, got %d", st);
    w_err_uv[6] = 0;
    printf("measure: negative pulse, broken-ladder rejection  %s\n", fails == f0 ? "PASS" : "FAIL");
}

static void t_correct(void)
{
    dpv_cal_t cal; dpv_cal_win_t w;
    int32_t d, di; int f0 = fails, i; double emax = 0;
    static const int32_t dis[] = { 1, -1, 1000, -1000, 123456, -654321, 40000000, -1000000000, 1000000000 };
    dpv_cal_init(&cal);
    for (d = -DPV_CAL_DV_MAX_UV; d <= DPV_CAL_DV_MAX_UV; d += 37) {
        double r = f_tanh(DPV_CAL_REF_UV_DEF) / f_tanh(DPV_CAL_REF_UV_DEF + d);
        for (i = 0; i < (int)(sizeof dis / sizeof dis[0]); i++) {
            w.base0 = 2000; w.e_step = 7; w.e_pulse = 82; w.n = 1; w.tag = 0; w.dv_uv[0] = (int16_t)d;
            cal.n_win = 0; dpv_cal_add(&cal, &w);
            di = dis[i];
            CHECK(dpv_cal_correct(&cal, 2000, 82, &di) == 0, "covered pair not found");
            {
                double want = dis[i] * r, e = fabs(di - want) / (fabs(want) > 1 ? fabs(want) : 1);
                double tol = (abs(d) <= 1000 ? 2e-5 : 1e-4) + 1.0 / (fabs(want) > 1 ? fabs(want) : 1);
                if (labs((long)dis[i]) >= 100000L && e > emax && abs(d) <= 1000) emax = e;
                CHECK(e <= tol, "d=%d di=%d: got %d want %.1f (rel %.2e)", d, dis[i], di, want, e);
            }
        }
    }
    printf("correct: fixed point vs exact tanh ratio, |delta|<=1 mV max rel err %.2e (|di|>=1e5)  %s\n", emax, fails == f0 ? "PASS" : "FAIL");
    f0 = fails;
    di = 777;
    CHECK(dpv_cal_correct(&cal, 2007, 82, &di) == 1 && di == 777, "uncovered code must return 1 and leave di");
    CHECK(dpv_cal_correct(&cal, 2000, 81, &di) == 1 && di == 777, "other pulse must not match");
    printf("correct: uncovered pairs left untouched  %s\n", fails == f0 ? "PASS" : "FAIL");
}

/* DPV peak: dI_k = A * shape(E_k) * f(true pulse_k); the cal must bring the peak
 * back to A*shape*f(ref) to the meter noise. */
static void t_peak(void)
{
    dpv_cfg_t c; dpv_cal_t cal; dpv_cal_win_t w; dpv_cal_hooks_t h = { mock_read, NULL };
    int b, f0 = fails; uint16_t k; double worst_raw = 0, worst_cal = 0, sh, ideal, raw, cor;
    int32_t di; int covered = 0, uncovered = 0;
    for (b = 0; b < 12; b++) w_err_uv[b] = 60.0 * grand() * (b + 1) / 12.0;
    drift_uv_per_read = 0; noise_uv = 3.0;
    scan_cfg(&c, 1556, 7, 82, 213);
    dpv_cal_init(&cal);
    dpv_cal_plan(&c, 2214, DPV_CAL_HALF_STEPS_DEF, 2, &w);
    want_mux = AFE2_MUX(AFE2_ATPSEL_VPATTERN, AFE2_ADCSEL_TIA);
    CHECK(dpv_cal_measure(base_addr, DPV_CAL_PATH_ATP, cal.ref_uv, 0, c.e_start, &w, &h) == 0, "measure");
    CHECK(dpv_cal_add(&cal, &w) == 0 && dpv_cal_check(&cal) == 0, "table valid");
    for (k = 0; k < c.n_steps; k++) {
        uint32_t lo = (uint32_t)dpv_base_code(&c, k);
        double e = ((double)lo - 2214.0) * 610.35e-3;                 /* mV from the peak */
        sh = 1.0 / cosh(e / 45.0);                                     /* peak shape, ~90 mV wide */
        ideal = 4.0e6 * sh * f_tanh(cal.ref_uv);
        raw = 4.0e6 * sh * f_tanh(true_pulse_uv(lo, 82));
        di = (int32_t)lround(raw);
        if (dpv_cal_correct_k(&cal, &c, k, &di) == 0) {
            covered++;
            cor = di;
            if (fabs(raw / ideal - 1) > worst_raw) worst_raw = fabs(raw / ideal - 1);
            if (fabs(cor / ideal - 1) > worst_cal) worst_cal = fabs(cor / ideal - 1);
        } else {
            uncovered++;
            CHECK(di == (int32_t)lround(raw), "uncovered point modified");
        }
    }
    CHECK(covered == 17 && uncovered == 213 - 17, "covered %d uncovered %d", covered, uncovered);
    /* 3 uV/read, ABBA: delta error ~3 uV -> 0.005 %; allow 0.02 % */
    CHECK(worst_cal < 2e-4, "calibrated worst %.4f %%", 100 * worst_cal);
    CHECK(worst_raw > 5 * worst_cal, "test INL too small to prove anything (raw %.4f %%)", 100 * worst_raw);
    printf("peak: 17 pairs around HE4, worst raw %.3f %% -> calibrated %.4f %%  %s\n", 100 * worst_raw, 100 * worst_cal, fails == f0 ? "PASS" : "FAIL");
}

static void t_integrity(void)
{
    dpv_cal_t cal; dpv_cal_win_t w; int f0 = fails, i;
    dpv_cal_init(&cal);
    CHECK(dpv_cal_check(&cal) == 0, "empty table valid");
    w.base0 = 2158; w.e_step = 7; w.e_pulse = 82; w.n = 17; w.tag = 2;
    for (i = 0; i < 17; i++) w.dv_uv[i] = (int16_t)(i * 13 - 100);
    for (i = 0; i < (int)DPV_CAL_MAX_WIN; i++) CHECK(dpv_cal_add(&cal, &w) == 0, "add %d", i);
    CHECK(dpv_cal_add(&cal, &w) == -1, "fifth window must be refused");
    CHECK(dpv_cal_check(&cal) == 0, "full table valid");
    cal.win[2].dv_uv[5] ^= 1;                 CHECK(dpv_cal_check(&cal) == -4, "bit flip must fail checksum");
    cal.win[2].dv_uv[5] ^= 1;                 CHECK(dpv_cal_check(&cal) == 0, "restored");
    cal.win[3].dv_uv[20] = 999;               CHECK(dpv_cal_check(&cal) == 0, "unused pair slot is outside the checksum");
    cal.win[1].dv_uv[0] = 2001; dpv_cal_seal(&cal); CHECK(dpv_cal_check(&cal) == -3, "2.001 mV delta must be rejected");
    cal.win[1].dv_uv[0] = 0; cal.win[1].n = 33; dpv_cal_seal(&cal); CHECK(dpv_cal_check(&cal) == -2, "n=33 rejected");
    cal.win[1].n = 17; cal.magic = 0; CHECK(dpv_cal_check(&cal) == -1, "bad magic");
    printf("integrity: 4 windows, checksum, limits; stored size 1 window x 17 pairs = %u bytes  %s\n",
           16u + 8u + 2u * 17u, fails == f0 ? "PASS" : "FAIL");
}

int main(void)
{
    base_addr = AFE2_SITE_BASE(SITE);
    t_constants();
    t_plan();
    t_measure();
    t_correct();
    t_peak();
    t_integrity();
    printf("%s (%d failures)\n", fails ? "FAILED" : "ALL PASS", fails);
    return fails ? 1 : 0;
}
