/* Host test for eis_cal.c.
 *  1. Synthetic channel Zm = kappa (Z + (Z + Zf) eps) with C_F mismatch, finite dc gain
 *     and a GBW pole, calibrated through eis_cal_run (mock relay + acquisition with ABBA
 *     drift), applied to Randles loads: exact at the nodes, bounded between them, and the
 *     uncorrected error exceeds the 0.573 deg gate (negative control).
 *  2. Single-reference ratio (no offset term) on the same channel leaves > 0.3 deg on the
 *     high-|Z| load: why two references.
 *  3. c15 simulation fixture: ss/ss/ss references at 2.5 V 37 C, loads at 2.25 V and
 *     2.125 V 85 C, gain-ranged code-0 points: calibrated phase <= 0.10 deg and |Z|
 *     <= 0.25 % to 5.05 kHz (Python evaluation: 0.053 / 0.074 deg, 0.127 / 0.147 %).
 *  4. Table integrity, coverage rules, fixed-point edge cases.
 * build: cc -std=c99 -DDPV_HOST_TEST -I.. ../eis_cal.c eis_cal_host_test.c -lm */
#include <stdio.h>
#include <string.h>
#include <math.h>
#include "eis_cal.h"
#include "eis_cal_c15_fixture.h"

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static int fails;
#define CHECK(c, ...) do { if (!(c)) { fails++; if (fails < 30) { printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } } while (0)

typedef struct { double re, im; } cx;
static cx cmk(double r, double i) { cx z = { r, i }; return z; }
static cx cadd(cx a, cx b) { return cmk(a.re + b.re, a.im + b.im); }
static cx cmul(cx a, cx b) { return cmk(a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re); }
static cx cdiv(cx a, cx b) { double d = b.re * b.re + b.im * b.im; return cmk((a.re * b.re + a.im * b.im) / d, (a.im * b.re - a.re * b.im) / d); }
static double cph(cx a) { return atan2(a.im, a.re) * 180.0 / M_PI; }
static double cab(cx a) { return hypot(a.re, a.im); }
static eis_z_t toz(cx a) { eis_z_t z; z.re = (int32_t)lround(a.re * 1e3); z.im = (int32_t)lround(a.im * 1e3); return z; }
static cx fromz(eis_z_t z) { return cmk(z.re * 1e-3, z.im * 1e-3); }

/* ---- synthetic channel, fitted to the c15 ss/ss/ss 2.5 V 37 C references: Rf 26.5 k,
 * effective C_F 25.7 pF vs the 22 pF model (g - 1 = -6.2e-7 j per Hz), A(f) = A0 / (1 + j f / fp)
 * with A0 7400 (Re o = 3.56 Ohm) and A0 fp = 13.5 MHz (Im o = 1.96 mOhm per Hz); a second
 * pole at 60 MHz adds curvature. Raw phase error at 5 kHz on 1 kOhm: ~0.8 deg (c15 ss: 0.77). */
static const double RF = 26.5e3, CF_ACT = 25.7e-12, CF_MOD = 22e-12, A0 = 7400.0, GBW = 13.5e6, FP2 = 60e6;
static cx zf(double f, double c) { return cdiv(cmk(RF, 0), cmk(1, 2 * M_PI * f * RF * c)); }
static cx channel(cx z, double f)
{
    cx kappa = cdiv(zf(f, CF_MOD), zf(f, CF_ACT));
    cx eps = cdiv(cmul(cmk(1, f * A0 / GBW), cmk(1, f / FP2)), cmk(A0, 0));
    return cmul(kappa, cadd(z, cmul(cadd(z, zf(f, CF_ACT)), eps)));
}
static cx randles(double ru, double rct, double cdl, double f)
{
    return cadd(cmk(ru, 0), cdiv(cmk(rct, 0), cmk(1, 2 * M_PI * f * rct * cdl)));
}

/* mock tester: relay + EIS acquisition with linear drift (ABBA cancels it) */
static int sel = -1, n_sel, n_meas, fail_at = -1;
static double drift_per_meas;
static cx ref_z[2];
static void m_select(void *ctx, int r) { (void)ctx; sel = r; n_sel++; }
static int m_measure(void *ctx, uint32_t f_mhz, uint16_t code, eis_z_t *zm)
{
    double f = f_mhz * 1e-3;
    cx z;
    (void)ctx;
    CHECK(code == 0, "measure at code %u", code);
    CHECK(sel == 0 || sel == 1, "measure with no reference selected");
    if (n_meas++ == fail_at) return -1;
    z = channel(ref_z[sel], f);
    z = cmul(z, cmk(1.0 + drift_per_meas * n_meas, 0));
    *zm = toz(z);
    return 0;
}

static void calibrate(eis_cal_t *cal, int lg_rep)
{
    eis_cal_cfg_t c;
    eis_cal_hooks_t h = { m_select, m_measure, 0 };
    int rc;
    eis_cal_cfg_defaults(&c);
    c.lg_rep = (uint8_t)lg_rep;
    ref_z[0] = fromz(c.za);
    ref_z[1] = fromz(c.zb);
    rc = eis_cal_run(&c, &h, cal);
    CHECK(rc == 0, "eis_cal_run rc %d", rc);
    CHECK(eis_cal_check(cal) == 0, "check %d", eis_cal_check(cal));
    CHECK(cal->n == 3 && sel == 0, "n %u sel %d", cal->n, sel);
}

static void t_synthetic(void)
{
    static const double LD[][3] = { { 1e3, 10e3, 1e-12 }, { 1e3, 10e3, 10e-6 }, { 1e3, 100e3, 1e-6 },
                                    { 1e3, 1e6, 100e-9 }, { 1e3, 1e12, 1e-6 }, { 250, 1e-3, 1e-12 },
                                    { 1e3, 100e3, 1e-12 } };
    eis_cal_t cal;
    double raw_ph = 0, w5_ph = 0, w5_m = 0, w20_ph = 0, wn = 0;
    unsigned i, k;
    drift_per_meas = 2e-6;
    n_meas = n_sel = 0;
    calibrate(&cal, 1);
    CHECK(n_meas == 3 * 2 * 4, "measurements %d", n_meas);
    for (i = 0; i < sizeof(LD) / sizeof(LD[0]); i++) {
        for (k = 0; k <= 140; k++) {
            double f = pow(10.0, -2 + k / 20.0);
            cx zt = randles(LD[i][0], LD[i][1], LD[i][2], f), zm = channel(zt, f), zc;
            eis_z_t z = toz(zm);
            int rc;
            if (f > 20001.0) break;
            if (cab(zt) > 151e3) continue;            /* outside code-0 compliance */
            rc = eis_cal_apply(&cal, (uint32_t)lround(f * 1e3), 0, &z);
            CHECK(rc == 0, "apply rc %d at %g", rc, f);
            zc = cdiv(fromz(z), zt);
            if (f <= 5050.0) {
                raw_ph = fmax(raw_ph, fabs(cph(cdiv(zm, zt))));
                w5_ph = fmax(w5_ph, fabs(cph(zc)));
                w5_m = fmax(w5_m, fabs(cab(zc) - 1) * 100);
            }
            w20_ph = fmax(w20_ph, fabs(cph(zc)));
            if (fabs(f - 5011.872) < 0.01 || fabs(f - 100.0) < 0.01)
                wn = fmax(wn, fabs(cph(zc)));
        }
    }
    printf("  synthetic: raw %.3f deg; cal <=5k %.4f deg %.4f %%, <=20k %.4f deg, at nodes %.5f deg\n",
           raw_ph, w5_ph, w5_m, w20_ph, wn);
    CHECK(raw_ph > 0.573, "negative control: raw phase %.3f should exceed the gate", raw_ph);
    CHECK(wn < 0.002, "node residual %.5f deg", wn);
    /* between nodes: chord error of the even (f^2) real parts; largest on the 250 Ohm load (noise gain 107) */
    CHECK(w5_ph < 0.02 && w5_m < 0.05, "<=5k residual %.4f deg %.4f %%", w5_ph, w5_m);
    CHECK(w20_ph < 0.05, "<=20k residual %.4f deg", w20_ph);
}

/* one reference (RA), ratio only: g = ZA/mA, o = 0 */
static void t_single_ref(void)
{
    double f = 5011.872, w = 0;
    cx za = cmk(1e3, 0), g = cdiv(za, channel(za, f));
    unsigned i;
    static const double R[] = { 1e3, 11e3, 100e3 };
    for (i = 0; i < 3; i++) {
        cx zt = cmk(R[i], 0);
        w = fmax(w, fabs(cph(cdiv(cmul(g, channel(zt, f)), zt))));
    }
    printf("  single reference (1 kOhm ratio): worst %.3f deg at 5 kHz over 1k/11k/100k\n", w);
    CHECK(w > 0.3, "single-reference residual %.3f deg should be large", w);
}

static void fx_eval(const eis_cal_t *cal, const fx_pt_t *p, unsigned n, double f_hi,
                    double *wm, double *wp, double *rp)
{
    unsigned i;
    *wm = *wp = *rp = 0;
    for (i = 0; i < n; i++) {
        eis_z_t z;
        cx zt = cmk(p[i].zt[0] * 1e-3, p[i].zt[1] * 1e-3), e;
        if (p[i].f_mhz > f_hi * 1e3) continue;
        z.re = p[i].zm[0]; z.im = p[i].zm[1];
        *rp = fmax(*rp, fabs(cph(cdiv(fromz(z), zt))));
        CHECK(eis_cal_apply(cal, p[i].f_mhz, 0, &z) == 0, "fixture apply %s %u", p[i].load, p[i].f_mhz);
        e = cdiv(fromz(z), zt);
        *wm = fmax(*wm, fabs(cab(e) - 1) * 100);
        *wp = fmax(*wp, fabs(cph(e)));
    }
}

static void t_fixture(void)
{
    eis_cal_t cal;
    unsigned k;
    double m, p, r;
    eis_cal_init(&cal);
    for (k = 0; k < sizeof(FX_REF_SS) / sizeof(FX_REF_SS[0]); k++) {
        const fx_ref_t *x = &FX_REF_SS[k];
        eis_z_t at = { x->za_t[0], x->za_t[1] }, am = { x->za_m[0], x->za_m[1] };
        eis_z_t bt = { x->zb_t[0], x->zb_t[1] }, bm = { x->zb_m[0], x->zb_m[1] };
        eis_cal_node_t nd;
        int rc = eis_cal_fit_node(x->f_mhz, at, am, bt, bm, &nd);
        CHECK(rc == 0, "fixture fit rc %d", rc);
        CHECK(eis_cal_add(&cal, &nd) == 0, "fixture add");
    }
    CHECK(eis_cal_check(&cal) == 0, "fixture check");
    fx_eval(&cal, FX_SS_2P25_85, sizeof(FX_SS_2P25_85) / sizeof(FX_SS_2P25_85[0]), 5050.0, &m, &p, &r);
    printf("  c15 ss/ss/ss 2.25 V 85 C, cal at 2.5 V 37 C: raw %.3f deg -> %.4f deg, %.4f %% (<= 5.05 kHz)\n", r, p, m);
    CHECK(r > 0.8 && p < 0.10 && m < 0.25, "2.25 V: raw %.3f cal %.4f deg %.4f %%", r, p, m);
    fx_eval(&cal, FX_SS_2P125_85, sizeof(FX_SS_2P125_85) / sizeof(FX_SS_2P125_85[0]), 5050.0, &m, &p, &r);
    printf("  c15 ss/ss/ss 2.125 V 85 C, cal at 2.5 V 37 C: raw %.3f deg -> %.4f deg, %.4f %% (<= 5.05 kHz)\n", r, p, m);
    CHECK(r > 0.8 && p < 0.10 && m < 0.25, "2.125 V: raw %.3f cal %.4f deg %.4f %%", r, p, m);
    fx_eval(&cal, FX_SS_2P25_85, sizeof(FX_SS_2P25_85) / sizeof(FX_SS_2P25_85[0]), 20001.0, &m, &p, &r);
    printf("  c15 ss/ss/ss 2.25 V 85 C: raw %.3f deg -> %.4f deg, %.4f %% (<= 20 kHz)\n", r, p, m);
    CHECK(p < 0.20 && m < 0.30, "2.25 V to 20 kHz: %.4f deg %.4f %%", p, m);
}

static void t_integrity(void)
{
    eis_cal_t cal, c2;
    eis_cal_node_t nd;
    eis_z_t z = { 1000000, 0 }, g, o, zt = { 1000000, 0 }, zt2 = { 11000000, 0 };
    eis_cal_cfg_t cfg;
    eis_cal_hooks_t h = { m_select, m_measure, 0 };
    eis_cal_init(&cal);
    CHECK(eis_cal_check(&cal) == 0, "empty table valid");
    CHECK(eis_cal_apply(&cal, 5000000u, 0, &z) == 1 && z.re == 1000000, "empty table: uncovered");
    calibrate(&cal, 0);
    z.re = 1000000; z.im = 0;
    CHECK(eis_cal_apply(&cal, 5000000u, 1, &z) == 1 && z.re == 1000000, "other code: uncovered");
    CHECK(eis_cal_apply(&cal, 30000000u, 0, &z) == 0, "1.5x top node covered");
    CHECK(eis_cal_apply(&cal, 30000001u, 0, &z) == 1, "above 1.5x top: uncovered");
    /* dc limit: real parts held at the first node, imaginary parts 0 */
    CHECK(eis_cal_coef(&cal, 0u, &g, &o) == 0 && g.re == cal.node[0].g_re && g.im == 0, "dc g");
    CHECK(o.re == cal.node[0].o_re && o.im == 0, "dc o = Re o_1");
    /* at a node the coefficients are the node's */
    CHECK(eis_cal_coef(&cal, cal.node[1].f_mhz, &g, &o) == 0 && g.re == cal.node[1].g_re &&
          g.im == cal.node[1].g_im && o.re == cal.node[1].o_re, "node coefficients exact");
    /* corruption */
    c2 = cal; c2.node[1].g_im ^= 4; CHECK(eis_cal_check(&c2) == -4, "checksum catches a flipped bit");
    c2 = cal; c2.version = 9; CHECK(eis_cal_check(&c2) == -1, "version");
    c2 = cal; c2.node[2].f_mhz = c2.node[1].f_mhz; eis_cal_seal(&c2); CHECK(eis_cal_check(&c2) == -2, "order");
    c2 = cal; c2.node[0].g_re = (1 << 30) + (1 << 28); eis_cal_seal(&c2); CHECK(eis_cal_check(&c2) == -3, "range");
    /* fit guards */
    CHECK(eis_cal_fit_node(5000000u, zt, zt, zt, zt, &nd) == -1, "identical references rejected");
    { eis_z_t bad = { 3000000, 0 }; CHECK(eis_cal_fit_node(5000000u, zt, bad, zt2, zt2, &nd) == -2, "|g-1| guard"); }
    CHECK(eis_cal_add(&cal, &cal.node[0]) <= -1, "add: full or non-increasing rejected");
    /* hook failure leaves an empty table */
    eis_cal_cfg_defaults(&cfg);
    n_meas = 0; fail_at = 5;
    CHECK(eis_cal_run(&cfg, &h, &c2) == -4 && c2.n == 0 && eis_cal_check(&c2) == 0 && sel == 0, "hook failure");
    fail_at = -1;
    CHECK(sizeof(eis_cal_node_t) == 24 && 24 + 3 * sizeof(eis_cal_node_t) == 96, "storage 96 B (3 nodes)");
    printf("  storage: header 24 B + %u B/node; table struct %u B\n", (unsigned)sizeof(eis_cal_node_t), (unsigned)sizeof(eis_cal_t));
}

int main(void)
{
    t_synthetic();
    t_single_ref();
    t_fixture();
    t_integrity();
    if (fails) { printf("eis_cal_host_test: %d FAILED\n", fails); return 1; }
    printf("eis_cal_host_test: all passed\n");
    return 0;
}
