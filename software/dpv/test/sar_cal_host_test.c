/* Host test for sar_cal.c: a mock converter with known (mismatched) bit weights,
 * optional input noise and a mismatched R-2R DAC, driven through sar_cal_run().
 * build: cc -std=c99 -I.. ../sar_cal.c sar_cal_host_test.c -lm */
#include <stdio.h>
#include <string.h>
#include <math.h>
#include "sar_cal.h"

static int fails;
#define CHECK(c, ...) do { if (!(c)) { fails++; printf("FAIL: "); printf(__VA_ARGS__); printf("\n"); } } while (0)

/* ---- mock hardware ------------------------------------------------------ */
typedef struct {
    double w[10];        /* SAR bit weights, V                          */
    double v0;           /* input at the code-0 -> 1 transition base, V */
    double dacw[12];     /* DAC bit weights, V                          */
    double noise;        /* input-referred noise sigma, V               */
    double vin;
    uint32_t rng;
} mock_t;

static double gauss(uint32_t *s)
{
    double a = 0;
    int k;
    for (k = 0; k < 12; k++) { *s = *s * 1664525u + 1013904223u; a += (*s >> 8) * (1.0 / 16777216.0); }
    return a - 6.0;
}

static void m_set_dac(void *ctx, uint16_t d)
{
    mock_t *m = ctx;
    int i;
    m->vin = 0;
    for (i = 0; i < 12; i++) if ((d >> i) & 1) m->vin += m->dacw[i];
}

static uint16_t m_convert(void *ctx)
{
    mock_t *m = ctx;
    double x = m->vin - m->v0 + (m->noise > 0 ? m->noise * gauss(&m->rng) : 0.0);
    uint16_t c = 0;
    int j;
    for (j = 9; j >= 0; j--) {              /* successive approximation */
        uint16_t t = c | (uint16_t)(1u << j);
        double v = 0;
        int k;
        for (k = 0; k < 10; k++) if ((t >> k) & 1) v += m->w[k];
        if (x >= v) c = t;
    }
    return c;
}

static double true_v(const mock_t *m, unsigned c)
{
    double v = 0;
    int k;
    for (k = 0; k < 10; k++) if ((c >> k) & 1) v += m->w[k];
    return v;
}

/* worst |calibrated centre - true centre| over codes 1..1021, in true LSB, after endpoint gain removal */
static double centre_err_max(const mock_t *m, const sar_cal_t *cal)
{
    double lsb = true_v(m, 1023) / 1023.0, worst = 0;
    unsigned c;
    for (c = 1; c < 1022; c++) {
        double tc = 0.5 * (true_v(m, c) + true_v(m, c + 1)) / lsb - 0.5;   /* ideal -> c */
        double y = sar_cal_apply_q8(cal, (uint16_t)c) / 256.0;
        double e = fabs(y - tc);
        if (e > worst) worst = e;
    }
    return worst;
}

static void mock_init(mock_t *m, double sar_mis, double dac_mis, double noise, uint32_t seed)
{
    const double lsb = 1.5909e-3, dl = 2.5 / 4096.0;
    uint32_t s = seed;
    int k;
    memset(m, 0, sizeof *m);
    for (k = 0; k < 10; k++) m->w[k] = lsb * (double)(1u << k);
    /* deterministic mismatch pattern ~ sar_mis LSB on the MSBs */
    m->w[9] += sar_mis * lsb;
    m->w[8] -= 0.7 * sar_mis * lsb;
    m->w[7] += 0.4 * sar_mis * lsb;
    for (k = 0; k < 7; k++) m->w[k] += 0.2 * sar_mis * lsb * gauss(&s) / 3.0;
    for (k = 0; k < 12; k++) m->dacw[k] = dl * (double)(1u << k);
    m->dacw[11] += dac_mis * lsb;           /* DAC MSB step, SAR LSB units */
    m->dacw[10] -= 0.5 * dac_mis * lsb;
    m->dacw[3] += 0.3 * dac_mis * lsb;
    m->v0 = 0.4408;
    m->noise = noise * lsb;
    m->rng = seed * 7u + 1u;
}

int main(void)
{
    sar_cal_t cal, cal2;
    sar_cal_acc_t acc;
    sar_cal_ws_t ws;
    sar_cal_cfg_t cfg;
    sar_cal_hooks_t hk;
    mock_t m;
    int32_t corr[11], lut[64];
    unsigned c;
    int st;
    double e;

    /* 1. identity is exact */
    sar_cal_identity(&cal);
    CHECK(sar_cal_validate(&cal) == SAR_CAL_OK, "identity invalid");
    for (c = 0; c < 1024; c++)
        if (sar_cal_apply_q8(&cal, (uint16_t)c) != (int32_t)(256 * c)) { CHECK(0, "identity code %u -> %d", c, sar_cal_apply_q8(&cal, (uint16_t)c)); break; }
    CHECK(sar_cal_dac_ideal_uv(4095) == 2499389 && sar_cal_dac_ideal_uv(82) == 50048, "ideal DAC model");

    hk.set_dac = m_set_dac; hk.convert = m_convert; hk.ref_uv = NULL; hk.ctx = &m;

    /* 2. ideal DAC, mismatched SAR (0.6 LSB MSB error), no noise, SAR-only fit */
    mock_init(&m, 0.6, 0.0, 0.0, 1);
    sar_cal_cfg_defaults(&cfg); cfg.joint = 0; cfg.n_conv = 4;
    sar_cal_identity(&cal2);
    printf("uncalibrated worst centre error %.3f LSB\n", centre_err_max(&m, &cal2));
    st = sar_cal_run(&cfg, &hk, &acc, &ws, &cal, NULL);
    e = centre_err_max(&m, &cal);
    printf("SAR-only, ideal DAC, no noise: st %d, worst %.4f LSB, rms %d mLSB, clip %u\n", st, e, cal.rms_mlsb, acc.n_clip);
    CHECK(st == SAR_CAL_OK && e < 0.05, "SAR-only fit: st %d err %.4f", st, e);
    CHECK(centre_err_max(&m, &cal2) > 0.25, "test pattern too weak");

    /* 3. same with 0.5 LSB noise and 16 conversions per step */
    mock_init(&m, 0.6, 0.0, 0.5, 2);
    cfg.n_conv = 16;
    st = sar_cal_run(&cfg, &hk, &acc, &ws, &cal, NULL);
    e = centre_err_max(&m, &cal);
    printf("SAR-only, ideal DAC, 0.5 LSB noise: st %d, worst %.4f LSB, rms %d mLSB\n", st, e, cal.rms_mlsb);
    CHECK(st == SAR_CAL_OK && e < 0.05, "noisy SAR-only fit: st %d err %.4f", st, e);

    /* 4. mismatched DAC (1 SAR-LSB MSB step) and an ideal-DAC reference: the SAR-only fit is corrupted */
    mock_init(&m, 0.6, 1.0, 0.3, 3);
    cfg.joint = 0;
    st = sar_cal_run(&cfg, &hk, &acc, &ws, &cal, NULL);
    e = centre_err_max(&m, &cal);
    printf("SAR-only, DAC MSB error 1 LSB: st %d, worst %.4f LSB (expected to be poor)\n", st, e);
    CHECK(e > 0.1, "DAC error should corrupt a SAR-only fit (err %.4f)", e);

    /* 5. joint fit recovers both */
    cfg.joint = 1;
    st = sar_cal_run(&cfg, &hk, &acc, &ws, &cal, corr);
    e = centre_err_max(&m, &cal);
    printf("joint, DAC MSB error 1 LSB: st %d, worst %.4f LSB, rms %d mLSB, delta10 %d nV (true %.0f), delta3 %d nV (true %.0f)\n",
           st, e, cal.rms_mlsb, corr[10], -0.5e9 * 1.5909e-3, corr[3], 0.3e9 * 1.5909e-3);
    CHECK(st == SAR_CAL_OK && e < 0.05, "joint fit: st %d err %.4f", st, e);
    /* DAC corrections are relative to the gauge delta_11 = 0 (DAC MSB = reference scale), so
     * delta_10 also carries the MSB's own injected error; the low bit is checked directly */
    CHECK(fabs(corr[3] - 0.3e9 * 1.5909e-3) < 60e3, "joint delta3 %d nV", corr[3]);

    /* 6. LUT == apply */
    sar_cal_build_lut(&cal, 480, 64, lut);
    for (c = 0; c < 64; c++) CHECK(lut[c] == sar_cal_apply_q8(&cal, (uint16_t)(480 + c)), "lut %u", c);

    /* 7. validation */
    cal2 = cal; cal2.w_q16[9] += 1; CHECK(sar_cal_validate(&cal2) == SAR_CAL_E_CHECK, "checksum not caught");
    cal2 = cal; cal2.w_q16[9] += 40 * SAR_CAL_ONE; cal2.check = sar_cal_checksum(&cal2);
    CHECK(sar_cal_validate(&cal2) == SAR_CAL_E_RANGE, "range not caught");
    sar_cal_identity(&cal2); cal2.w_q16[9] -= 2 * SAR_CAL_ONE;   /* 511->512 width -1 LSB, inside range tol */
    cal2.check = sar_cal_checksum(&cal2);
    CHECK(sar_cal_validate(&cal2) == SAR_CAL_E_MONO, "non-monotonic not caught (%d)", sar_cal_validate(&cal2));
    sar_cal_acc_init(&acc, 0);
    sar_cal_add(&acc, 2000, 1220000, 500, 3);
    CHECK(sar_cal_solve(&acc, &ws, &cal2, NULL, 0) == SAR_CAL_E_FEW, "few rows not caught");
    CHECK(sar_cal_validate(&cal2) == SAR_CAL_OK && sar_cal_apply_q8(&cal2, 77) == 77 * 256, "error path must leave identity");
    sar_cal_add(&acc, 2000, 1220000, 0, 5);
    CHECK(acc.n_clip == 5, "clip count");
    /* residual limit */
    mock_init(&m, 0.6, 1.0, 0.3, 4);
    cfg.joint = 0; cfg.max_rms_mlsb = 50;
    st = sar_cal_run(&cfg, &hk, &acc, &ws, &cal, NULL);
    CHECK(st == SAR_CAL_E_RESID || st == SAR_CAL_E_RANGE, "residual limit not enforced (st %d)", st);
    cfg.dac_step = 0;
    CHECK(sar_cal_run(&cfg, &hk, &acc, &ws, &cal, NULL) == SAR_CAL_E_ARG, "bad cfg");

    printf("%s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
    return fails ? 1 : 0;
}
