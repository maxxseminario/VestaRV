/* Host test for cv_rf.c (K3b, CV-mode R_F DC calibration).
 * Mock site: TIA V_OUT = V_CM - I R(V_OUT) with a one-sided R_on rise (R = R0 (1 + a x^2),
 * x = max(0, V_OUT - V_CM) / 0.5 V; a = 0.20 gives the +9 % chord at -25 uA of
 * char_20261128_cv), BUF_ADC on ADCSEL 0, a SAR with 0.3 LSB transition noise, a
 * tester SMU on the WE pad.
 * Checks: refusal without no_sample; register use and exit state; stored table vs an
 * exact double-precision model; calibrated error over 10..100 % of I_FS with negative
 * controls (one small-signal gain, K3 two-point, m = 1); clip / monotonic / gain / drift
 * rejection; checksum, set_zero, uncovered and extrapolated codes; storage bytes.
 * build: cc -std=c99 -DDPV_HOST_TEST -I.. ../dpv_rf.c ../sar_cal.c ../cv_rf.c cv_rf_host_test.c -lm */
#include <stdio.h>
#include <math.h>
#include "cv_rf.h"

static int fails;
#define CHECK(c, ...) do { if (!(c)) { fails++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

#define SITE 1u
static uint32_t base, mux = AFE2_MUX_RESET, tia_word = 0xFFFFu, n_bad, n_conv, n_force;
static double i_now;              /* forced current, A (+ = into WE) */
static double A_CURV = 0.20, R0 = 19650.0, RU = 6000.0, VCM = 1.2498, GAIN_X = 1.0, DRIFT = 0.0;
static const double V0 = 0.4408, LSB = 1.5909e-3;
static double NOISE = 0.3;
static int force_fail_at = -1, clip_at_code = -1;
static uint32_t lcg = 7u;
static double urand(void) { lcg = lcg * 1664525u + 1013904223u; return (lcg >> 8) * (1.0 / 16777216.0); }
static double grand(void) { double s = 0; int i; for (i = 0; i < 12; i++) s += urand(); return s - 6.0; }

static uint16_t code_now(void)
{
    uint32_t w = tia_word, n = w & 0x3Fu, th = (w >> 6) & 0xFu;
    while (th) { n += 64u * (th & 1u); th >>= 1; }
    return (uint16_t)n;
}
/* V_OUT for current i at the current code: solve v = vcm - i R0n (1 + a x^2) by fixed point */
static double vout_of(double i, uint16_t n)
{
    double r = (R0 + RU * n) * GAIN_X, rs = 1650.0, v = VCM - i * r;
    int k;
    for (k = 0; k < 60; k++) {
        double x = v > VCM ? (v - VCM) / 0.5 : 0.0;
        v = VCM - i * (r + rs * A_CURV * 5.0 * x * x);     /* switch-stack share rises with V_OUT */
    }
    return v;
}
static uint16_t sar(double v)
{
    double x = (v - V0) / LSB + NOISE * grand();
    if (x < 0) x = 0;
    if (x > 1023) x = 1023;
    return (uint16_t)floor(x);
}
static uint16_t hw_convert(void *ctx)
{
    (void)ctx;
    n_conv++;
    if ((mux & 0xFu) != AFE2_ADCSEL_TIA) { n_bad++; return 512u; }
    if (clip_at_code >= 0 && code_now() == (uint16_t)clip_at_code && i_now > 1e-6) return 1023u;
    return sar(vout_of(i_now, code_now()) + DRIFT * n_conv);
}
static int hw_force(void *ctx, int32_t i_pa)
{
    (void)ctx;
    if (force_fail_at >= 0 && (int)n_force == force_fail_at) { n_force++; return -1; }
    n_force++;
    i_now = i_pa * 1e-12;
    return 0;
}
void dpv_mmio_write(uint32_t addr, uint32_t val)
{
    if (addr == base + AFE2_MUX_OFF) mux = val;
    else if (addr == base + AFE2_TIA_OFF) tia_word = val;
    else n_bad++;
}

/* reading of a quasi-static current in use: mean code of many conversions, Q8 (no sar_cal) */
static int32_t read_q8(double i, uint16_t n)
{
    double s = 0;
    int k;
    for (k = 0; k < 4096; k++) s += sar(vout_of(i, n) + LSB * (urand() - 0.5) * 2.0);  /* dithered readout */
    return (int32_t)lround(s / 4096.0 * 256.0 + 128.0 - 128.0);
}

static double worst_err(const cv_rf_t *t, uint16_t n, double ifs, int mode, double g_lsb_per_a, int32_t y0_q8)
{
    double w = 0;
    int k;
    for (k = -20; k <= 20; k++) {
        double f = k / 20.0, i = f * ifs, e;
        int32_t y, ip;
        if (fabs(f) < 0.1) continue;
        y = read_q8(i, n);
        if (mode == 0) { int a = cv_rf_apply(t, n, y, &ip); CHECK(a == 0 || (a == 2 && fabs(f) > 0.95), "apply in range"); e = (ip * 1e-12 - i) / i; }
        else e = (-(y - y0_q8) / 256.0 / g_lsb_per_a - i) / i;
        if (fabs(e) > fabs(w)) w = e;
    }
    return w * 100.0;
}

int main(void)
{
    cv_rf_cfg_t c;
    cv_rf_t t;
    cv_rf_ent_t e;
    cv_rf_hw_t hw = { hw_convert, hw_force, 0 };
    int st;
    uint32_t k;
    base = AFE2_SITE_BASE(SITE);

    /* nominal helpers */
    CHECK(cv_rf_rnom_ohm(0) == 19650u && cv_rf_rnom_ohm(90) == 559650u, "rnom");
    CHECK(cv_rf_ifs_default_pa(0) == 25000000u, "ifs(0) = %u", cv_rf_ifs_default_pa(0));
    CHECK(cv_rf_ifs_default_pa(12) == 5360065u, "ifs(12) = %u", cv_rf_ifs_default_pa(12));
    CHECK(cv_rf_dither_pa(0) == 80962u, "dither(0) = %u", cv_rf_dither_pa(0));

    /* refusal */
    cv_rf_cfg_defaults(&c);
    CHECK(cv_rf_calibrate(base, &c, &hw, 0, &t) == CV_RF_E_SAMPLE, "no_sample refusal");
    CHECK(cv_rf_check(&t) == 0 && t.n == 0, "empty table valid after refusal");
    CHECK(n_conv == 0 && n_force == 0, "nothing measured on refusal");

    /* default calibration */
    c.no_sample = 1;
    st = cv_rf_calibrate(base, &c, &hw, 0, &t);
    CHECK(st == 0, "calibrate st=%d", st);
    CHECK(t.n == 3 && t.e[0].code == 0 && t.e[1].code == 12 && t.e[2].code == 42, "codes");
    CHECK(cv_rf_check(&t) == 0, "check");
    CHECK(cv_rf_packed_bytes(&t) == 94u, "storage %u B", cv_rf_packed_bytes(&t));
    CHECK(t.e[0].m == 6 && t.e[1].m == 4 && t.e[2].m == 4, "m per code");
    CHECK(mux == AFE2_MUX_RESET && i_now == 0.0 && n_bad == 0, "exit state mux %x i %g bad %u", mux, i_now, n_bad);
    CHECK(tia_word == afe2_tia_word(42), "TIA left at the last code");
    CHECK(n_conv == ((2u * 6u + 2u) + 2u * (2u * 4u + 2u)) * 8u * 512u, "conversions %u", n_conv);

    /* stored differences vs the exact model (+-0.25 LSB: dither residue + noise) */
    for (k = 0; k < t.n; k++) {
        const cv_rf_ent_t *q = &t.e[k];
        double y0 = (vout_of(0, q->code) - V0) / LSB - 0.5, ymax = 0;
        uint32_t j;
        CHECK(fabs(q->y0_q6 / 64.0 - y0) < 0.25, "y0 code %u: %g vs %g", q->code, q->y0_q6 / 64.0, y0);
        for (j = 0; j < 2u * q->m; j++) {
            int jj = j < q->m ? (int)j + 1 : -(int)(j - q->m + 1);
            double y = (vout_of(jj * (q->ifs_pa * 1e-12) / q->m, q->code) - V0) / LSB - 0.5;
            double err = q->dy_q5[j] / 32.0 - (y - y0);
            if (fabs(err) > ymax) ymax = fabs(err);
        }
        CHECK(ymax < 0.25, "dy code %u worst %.3f LSB", q->code, ymax);
    }

    /* calibrated error, N = 0, 10..100 % FS: m = 4 against controls */
    {
        double ifs = 25e-6, h = 0.25e-6;
        double g_ss = ((vout_of(-h, 0) - vout_of(h, 0)) / (2 * h)) / LSB;   /* LSB per A */
        int32_t y0_q8 = 4 * (int32_t)t.e[0].y0_q6;
        double g_k3 = (t.e[0].dy_q5[11] - t.e[0].dy_q5[5]) / 32.0 / (2 * ifs);
        double e4 = worst_err(&t, 0, ifs, 0, 0, 0);
        double ess = worst_err(&t, 0, ifs, 1, g_ss, y0_q8);
        double ek3 = worst_err(&t, 0, ifs, 1, g_k3, y0_q8);
        cv_rf_t t1;
        double e1;
        printf("N=0 worst error 10..100 %% FS: small-signal %.2f %%, K3 %.2f %%, cv_rf m=6 %.3f %%\n", ess, ek3, e4);
        CHECK(fabs(e4) < 0.5, "m=6 error %.3f %%", e4);
        CHECK(fabs(ess) > 5.0, "negative control: small-signal gain must fail (%.2f %%)", ess);
        CHECK(fabs(ek3) > 2.0, "negative control: K3 must fail (%.2f %%)", ek3);
        cv_rf_init(&t1);
        CHECK(cv_rf_measure(base, 0, 25000000u, 1, 8, 9, 0, &hw, &e) == 0, "m=1 measure");
        cv_rf_add(&t1, &e);
        e1 = worst_err(&t1, 0, ifs, 0, 0, 0);
        printf("N=0 cv_rf m=1 (two chords) %.2f %%\n", e1);
        CHECK(fabs(e1) > 2.0, "negative control: m=1 must fail (%.2f %%)", e1);
    }
    /* higher codes: m = 4 holds */
    CHECK(fabs(worst_err(&t, 12, t.e[1].ifs_pa * 1e-12, 0, 0, 0)) < 0.5, "N=12");
    CHECK(fabs(worst_err(&t, 42, t.e[2].ifs_pa * 1e-12, 0, 0, 0)) < 0.5, "N=42");

    /* apply vs the chord formula in double precision (every segment, both sides, past FS) */
    {
        const cv_rf_ent_t *q = &t.e[0];
        double worst = 0, step = (double)((q->ifs_pa + q->m / 2u) / q->m);   /* the firmware's integer step */
        int32_t y;
        for (y = -140000; y <= 140000; y += 997) {
            int32_t ip, yq = 4 * (int32_t)q->y0_q6 + y;
            double a = fabs((double)y), x[CV_RF_MAX_M], r, ref;
            const int16_t *dq = y > 0 ? &q->dy_q5[q->m] : &q->dy_q5[0];
            uint32_t kk = 0, j;
            for (j = 0; j < q->m; j++) x[j] = 8.0 * fabs((double)dq[j]);
            while (kk < q->m - 2u && a > x[kk + 1]) kk++;
            r = x[kk] / ((kk + 1) * step) + (a - x[kk]) * (x[kk + 1] / ((kk + 2) * step) - x[kk] / ((kk + 1) * step)) / (x[kk + 1] - x[kk]);
            ref = y == 0 ? 0.0 : (y > 0 ? -a / r : a / r);
            (void)cv_rf_apply(&t, q->code, yq, &ip);
            if (fabs(ip - ref) > worst) worst = fabs(ip - ref);
        }
        CHECK(worst <= 1.0, "apply vs double chord formula: worst %.2f pA", worst);
    }
    /* apply: uncovered code, extrapolation, zero replacement */
    {
        int32_t ip = 12345;
        CHECK(cv_rf_apply(&t, 7, 1000, &ip) == 1 && ip == 12345, "uncovered code untouched");
        CHECK(cv_rf_apply(&t, 0, read_q8(30e-6, 0), &ip) == 2 && fabs(ip * 1e-12 - 30e-6) < 0.6e-6, "extrapolated %d", ip);
        CHECK(cv_rf_apply(&t, 0, 4 * (int32_t)t.e[0].y0_q6, &ip) == 0 && ip == 0, "zero reading -> 0 (%d)", ip);
        CHECK(cv_rf_set_zero(&t, 0, (uint16_t)(t.e[0].y0_q6 + 64)) == 0 && cv_rf_check(&t) == 0, "set_zero reseals");
        CHECK(cv_rf_set_zero(&t, 5, 0) == 1, "set_zero unknown code");
        t.e[0].dy_q5[1] ^= 1;
        CHECK(cv_rf_check(&t) == -4, "checksum catches a bit flip");
        t.e[0].dy_q5[1] ^= 1;
        t.e[0].dy_q5[1] = t.e[0].dy_q5[0];
        cv_rf_seal(&t);
        CHECK(cv_rf_check(&t) == -3, "check catches non-monotonic");
    }

    /* rejections */
    CHECK(cv_rf_measure(base, 0, 25000000u, 4, 6, 9, 0, &hw, &e) == CV_RF_E_ARG, "d not a power of 2");
    CHECK(cv_rf_measure(base, 0, 25000000u, 7, 8, 9, 0, &hw, &e) == CV_RF_E_ARG, "m too large");
    clip_at_code = 0;
    CHECK(cv_rf_measure(base, 0, 25000000u, 4, 8, 9, 0, &hw, &e) == CV_RF_E_CLIP, "clip");
    CHECK(mux == AFE2_MUX_RESET && i_now == 0.0, "exit state after clip");
    clip_at_code = -1;
    GAIN_X = 2.0;   /* R_F twice nominal: the forced FS clips or fails the gain window */
    st = cv_rf_measure(base, 0, 25000000u, 4, 8, 9, 0, &hw, &e);
    CHECK(st == CV_RF_E_GAIN || st == CV_RF_E_CLIP, "gain x2 rejected (%d)", st);
    GAIN_X = 1.3;
    CHECK(cv_rf_measure(base, 0, 25000000u, 4, 8, 9, 0, &hw, &e) == 0, "gain x1.3 accepted");
    GAIN_X = 1.0;
    DRIFT = 2.0 * LSB / 40960.0;   /* 2 LSB over the 40960 conversions of one code */
    CHECK(cv_rf_measure(base, 0, 25000000u, 4, 8, 9, 0, &hw, &e) == CV_RF_E_DRIFT, "drift");
    DRIFT = 0.0;
    force_fail_at = (int)n_force + 3;
    CHECK(cv_rf_measure(base, 0, 25000000u, 4, 8, 9, 0, &hw, &e) == CV_RF_E_FORCE, "SMU failure");
    force_fail_at = -1;
    /* window clip at full scale: one retry at 3/4 I_FS, flagged */
    {
        cv_rf_cfg_t c2 = c;
        c2.n_codes = 1; c2.codes[0] = 0; c2.ifs_pa[0] = 34000000u;   /* 34 uA x 19.65 k = 0.67 V + curvature */
        st = cv_rf_calibrate(base, &c2, &hw, 0, &t);
        CHECK(st == 0 && t.n == 1 && (t.e[0].flags & CV_RF_F_REDUCED) && t.e[0].ifs_pa == 25500000u,
              "clip retry (st %d n %u flags %u ifs %u)", st, t.n, t.e[0].flags, t.e[0].ifs_pa);
        c2.ifs_pa[0] = 60000000u;                                  /* 3/4 still clips: left out */
        st = cv_rf_calibrate(base, &c2, &hw, 0, &t);
        CHECK(st == CV_RF_W_CODE && t.n == 0, "clip twice -> code left out (st %d)", st);
    }
    /* a failed code is left out, the rest kept */
    c.codes[1] = 400; /* > N_max */
    st = cv_rf_calibrate(base, &c, &hw, 0, &t);
    CHECK(st == CV_RF_W_CODE && t.n == 2 && cv_rf_check(&t) == 0, "bad code skipped (st %d n %u)", st, t.n);

    printf(fails ? "cv_rf_host_test: %d FAIL\n" : "cv_rf_host_test: PASS\n", fails);
    return fails ? 1 : 0;
}
