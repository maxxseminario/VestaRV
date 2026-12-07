/* Host test for eis_demod.c against a double-precision reference.
 *  1. Quarter-wave sine: accuracy vs sin() over 2^20 phases, exact odd symmetry.
 *  2. Reference tables for every even P in 4..4096: sum of cos and of sin exactly 0, every
 *     entry within the interpolation + rounding bound of the exact value.
 *  3. Random sines (P, M, amplitude, phase, dc), integer codes with harmonics 2..7 and
 *     Gaussian noise: I/Q against the double DFT of the same codes (bound from the table
 *     error), magnitude and phase error; clean sines against the true phasor.
 *  4. Square wave: the exact sampled value (4h/P)/sin(pi/P) at phase pi/2 + pi/P; harmonic
 *     square waves (3f, 5f, 7f and their odd multiples) rejected over whole periods and NOT
 *     over a partial period (negative control); dc rejected exactly.
 *  5. Full-scale worst case at N = 2^20 (no int32 chunk overflow).
 *  6. Finish chain: ratio, Zf, Zm and the calibrated Z vs double, random loads and frequencies.
 *  7. A wrong reference phase (table rotated one sample) misses the tolerance (negative control).
 * build: make -f eis_demod.mk test */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "eis_demod.h"

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static int fails;
#define CHECK(c, ...) do { if (!(c)) { fails++; if (fails < 30) { printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } } while (0)

static uint64_t rng = 0x9E3779B97F4A7C15ull;
static double urand(void) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return (double)(rng >> 11) * (1.0 / 9007199254740992.0); }
static double grand(void) { double u = urand() + 1e-300, v = urand(); return sqrt(-2.0 * log(u)) * cos(2 * M_PI * v); }

#define PMAXT 4096u
static eis_demod_cs_t tab[PMAXT];
static uint16_t buf[1u << 16];

/* double DFT of the centred codes: I, Q in codes */
static void dft(const uint16_t *x, uint32_t n, uint32_t p, double *I, double *Q)
{
    double si = 0, sq = 0;
    for (uint32_t k = 0; k < n; k++) {
        double th = 2 * M_PI * (double)(k % p) / p, v = (double)x[k] - EIS_DEMOD_MID;
        si += v * cos(th); sq += v * sin(th);
    }
    *I = 2 * si / n; *Q = 2 * sq / n;
}
/* the table-error bound on I or Q for these codes: (2/N) sum |x| e_max / A + Q16 rounding */
static double bound(const uint16_t *x, uint32_t n)
{
    double s = 0;
    for (uint32_t k = 0; k < n; k++) s += fabs((double)x[k] - EIS_DEMOD_MID);
    return 2 * s / n * 1.2 / EIS_DEMOD_A + 1.0 / 65536;
}
static void run(const eis_demod_ref_t *ref, const uint16_t *x, uint32_t n, double *I, double *Q)
{
    eis_demod_acc_t a;
    eis_demod_iq_t iq;
    eis_demod_acc_init(&a);
    /* feed in uneven pieces: the chunking must not depend on the call boundaries */
    uint32_t done = 0, piece = 1;
    while (done < n) {
        uint32_t m = piece < n - done ? piece : n - done;
        eis_demod_accumulate(&a, ref, x + done, m);
        done += m; piece = piece * 3 + 1;
    }
    CHECK(eis_demod_iq(&a, &iq) == 0, "iq");
    *I = iq.i / 65536.0; *Q = iq.q / 65536.0;
}
static double phdeg(double I, double Q) { return atan2(-Q, I) * 180 / M_PI; }   /* V = I - jQ */
static double wrap180(double d) { while (d > 180) d -= 360; while (d < -180) d += 360; return d; }

static void t_qsin(void)
{
    double emax = 0;
    for (uint32_t i = 0; i < (1u << 20); i++) {
        uint32_t u = i * 4096u + (uint32_t)(urand() * 4096);
        double e = eis_demod_qsin(u) - EIS_DEMOD_A * sin(2 * M_PI * u / 4294967296.0);
        if (fabs(e) > emax) emax = fabs(e);
        CHECK(eis_demod_qsin(u + 0x80000000u) == -eis_demod_qsin(u), "odd at %u", u);
    }
    printf("qsin: max |error| %.3f LSB (Q15) over 2^20 phases\n", emax);
    CHECK(emax <= 1.2, "qsin error %.3f", emax);   /* entry rounding 0.5 + interpolation 0.15 + output rounding 0.5 */
}

static void t_tables(void)
{
    double emax = 0;
    eis_demod_ref_t r;
    CHECK(eis_demod_ref_build(&r, tab, 3) == -1, "odd p");
    CHECK(eis_demod_ref_build(&r, tab, 2) == -1, "p < min");
    CHECK(eis_demod_ref_build(&r, tab, PMAXT + 2) == -1, "p > max");
    for (uint32_t p = 4; p <= PMAXT; p += 2) {
        int64_t sc = 0, ss = 0;
        CHECK(eis_demod_ref_build(&r, tab, p) == 0, "build %u", p);
        for (uint32_t k = 0; k < p; k++) {
            double th = 2 * M_PI * k / p;
            double ec = tab[k].c - EIS_DEMOD_A * cos(th), es = tab[k].s - EIS_DEMOD_A * sin(th);
            if (fabs(ec) > emax) emax = fabs(ec);
            if (fabs(es) > emax) emax = fabs(es);
            sc += tab[k].c; ss += tab[k].s;
        }
        CHECK(sc == 0 && ss == 0, "p %u: sum cos %lld sin %lld", p, (long long)sc, (long long)ss);
    }
    printf("tables: every even P 4..%u sums to exactly 0; max |entry error| %.3f LSB\n", PMAXT, emax);
    CHECK(emax <= 1.2, "table error %.3f", emax);
}

static void t_sines(void)
{
    double e_iq = 0, e_rel = 0, e_ph = 0, e_ph_true = 0, e_ph_true100 = 0, worst_margin = 0;
    eis_demod_ref_t r;
    for (int t = 0; t < 600; t++) {
        uint32_t p = 4 + 2 * (uint32_t)(urand() * 254), m = 1 + (uint32_t)(urand() * 8), n = p * m;
        double a = 5 + urand() * 300, ph = (urand() * 2 - 1) * M_PI, dc = 512 + (urand() * 2 - 1) * 150;
        double h[8] = { 0 }, hp[8] = { 0 }, sig = (t % 3 == 0) ? 0 : urand() * 8;
        int clean = (t % 3 == 0) && (t % 2 == 0);
        if (!clean) for (int j = 2; j < 8; j++) { h[j] = urand() * a * 0.3 / j; hp[j] = urand() * 2 * M_PI; }
        double I, Q, Ir, Qr;
        for (uint32_t k = 0; k < n; k++) {
            double th = 2 * M_PI * (double)(k % p) / p, v = dc + a * cos(th + ph);
            for (int j = 2; j < 8; j++) v += h[j] * cos(j * th + hp[j]);
            v += sig * grand();
            long c = lround(v); if (c < 0) c = 0; if (c > 1023) c = 1023;
            buf[k] = (uint16_t)c;
        }
        CHECK(eis_demod_ref_build(&r, tab, p) == 0, "build");
        run(&r, buf, n, &I, &Q);
        dft(buf, n, p, &Ir, &Qr);
        double b = bound(buf, n), e = fmax(fabs(I - Ir), fabs(Q - Qr));
        CHECK(e <= b, "t %d p %u m %u: |dIQ| %.3g > bound %.3g", t, p, m, e, b);
        if (e > e_iq) e_iq = e;
        if (e / b > worst_margin) worst_margin = e / b;
        double mr = hypot(Ir, Qr), mf = hypot(I, Q);
        if (fabs(mf / mr - 1) > e_rel) e_rel = fabs(mf / mr - 1);
        double dp = fabs(wrap180(phdeg(I, Q) - phdeg(Ir, Qr)));
        if (dp > e_ph) e_ph = dp;
        if (clean) {
            /* code rounding is the only other error: 0.5 LSB per sample, (2/N) sum bound */
            double dt = fabs(wrap180(phdeg(I, Q) - ph * 180 / M_PI));
            if (dt > e_ph_true) e_ph_true = dt;
            if (a >= 100 && dt > e_ph_true100) e_ph_true100 = dt;
            CHECK(dt <= (1.0 / a) * 180 / M_PI, "clean phase %.4f deg", dt);
            CHECK(fabs(hypot(I, Q) - a) <= 1.0, "clean magnitude %.4f vs %.4f", hypot(I, Q), a);
        }
    }
    printf("sines (600 cases, P 4..510, M 1..8, harmonics 2..7, noise <= 8 LSB rms):\n"
           "  vs double DFT of the same codes: max |dI|,|dQ| %.3g codes (<= bound, worst %.2f of it),\n"
           "  max |V| rel %.3g, max phase %.3g deg; clean sines vs the true phase (code rounding included):\n"
           "  max %.3g deg (amplitude >= 5 codes), %.3g deg (>= 100 codes)\n",
           e_iq, worst_margin, e_rel, e_ph, e_ph_true, e_ph_true100);
}

/* square wave: first half lo, second half hi (the AFE2 swap engine's order: phase 0 = DACVP) */
static void square(uint32_t p, uint32_t n, int lo, int hi, uint32_t off)
{
    for (uint32_t k = 0; k < n; k++) buf[k] = (uint16_t)((((k + off) % p) < p / 2) ? lo : hi);
}

static void t_square(void)
{
    eis_demod_ref_t r;
    double I, Q, emax = 0, phmax = 0;
    uint32_t ps[] = { 4, 6, 10, 40, 64, 200, 250, 500, 1000, 4096 };
    for (unsigned i = 0; i < sizeof ps / sizeof ps[0]; i++) {
        uint32_t p = ps[i], m = p >= 1000 ? 1 : 4, n = p * m;
        int h = 100;
        square(p, n, 512 - h, 512 + h, 0);
        CHECK(eis_demod_ref_build(&r, tab, p) == 0, "build");
        run(&r, buf, n, &I, &Q);
        /* exact sampled square wave, low half then high half, half step h:
         * V = (2/P) sum_k x[k] e^{-j 2 pi k / P} = j (4h/P) e^{j pi/P} / sin(pi/P),
         * i.e. |V| = (4h/P)/sin(pi/P), phase 90 deg + 180/P deg (the fundamental is -sin,
         * delayed by the half-sample centroid) */
        double mag = (4.0 * h / p) / sin(M_PI / p), phe = (M_PI / p + M_PI / 2) * 180 / M_PI;
        double em = fabs(hypot(I, Q) - mag), ep = fabs(wrap180(phdeg(I, Q) - phe));
        if (em > emax) emax = em;
        if (ep > phmax) phmax = ep;
        CHECK(em <= bound(buf, n) * 1.5, "square p %u: |V| %.6f vs %.6f", p, hypot(I, Q), mag);
        CHECK(ep <= 2e-3, "square p %u: phase %.5f vs %.5f deg", p, phdeg(I, Q), phe);
        if (p == 40)
            printf("square P=40, h=100: |V| %.5f codes (exact sampled %.5f, continuous 4h/pi %.5f), phase %.5f deg (exact %.5f)\n",
                   hypot(I, Q), mag, 400 / M_PI, phdeg(I, Q), phe);
    }
    printf("square (P 4..4096): max ||V| err| %.3g codes, max phase err %.3g deg\n", emax, phmax);

    /* harmonic rejection, exact integer signal: square waves of period P/3, P/5 and P/7
     * (P = 210; amplitudes 50, 30, 20 codes) carry harmonics 3, 5, 7 and their odd multiples
     * up to Nyquist and nothing on bin 1. Over whole periods the demodulator returns
     * nothing but table quantisation; over 4 periods + 37 samples they leak (negative control). */
    {
        uint32_t p = 210, n = 4 * p, part = n + 37;
        double I1, Q1, Ir, Qr;
        for (uint32_t k = 0; k < part; k++) {
            uint32_t ph = k % p;
            int v = 512 + (((3 * ph) % p) < p / 2 ? 50 : -50) + (((5 * ph) % p) < p / 2 ? 30 : -30)
                        + (((7 * ph) % p) < p / 2 ? 20 : -20);
            buf[k] = (uint16_t)v;
        }
        CHECK(eis_demod_ref_build(&r, tab, p) == 0, "build");
        run(&r, buf, n, &I1, &Q1);
        dft(buf, n, p, &Ir, &Qr);
        printf("harmonics (square waves at 3f, 5f, 7f; 50/30/20 codes; P=210, 4 periods): |V| on bin 1 %.3g codes"
               " (double DFT %.3g)\n", hypot(I1, Q1), hypot(Ir, Qr));
        CHECK(hypot(I1, Q1) <= 2e-3 && hypot(Ir, Qr) <= 1e-9, "harmonic leakage %.4g", hypot(I1, Q1));
        {
            eis_demod_acc_t ac; eis_demod_iq_t iq;
            eis_demod_acc_init(&ac);
            eis_demod_accumulate(&ac, &r, buf, part);
            eis_demod_iq(&ac, &iq);
            double dpart = hypot(iq.i / 65536.0, iq.q / 65536.0);
            printf("  same over 4 periods + 37 samples (negative control): |V| %.3g codes\n", dpart);
            CHECK(dpart > 1.0, "partial-period leakage not seen: %.4g", dpart);
        }
    }
    /* dc rejection: exactly zero over whole periods */
    {
        eis_demod_acc_t ac;
        for (uint32_t p = 4; p <= 512; p += 2) {
            CHECK(eis_demod_ref_build(&r, tab, p) == 0, "build");
            for (uint32_t k = 0; k < 3 * p; k++) buf[k] = (uint16_t)(1023 - (p % 7));
            eis_demod_acc_init(&ac);
            eis_demod_accumulate(&ac, &r, buf, 3 * p);
            CHECK(ac.sc == 0 && ac.ss == 0, "dc p %u: %lld %lld", p, (long long)ac.sc, (long long)ac.ss);
        }
        printf("dc: constant codes over whole periods give sum x cos = sum x sin = 0 exactly (P 4..512)\n");
    }
}

static void t_fullscale(void)
{
    /* sign-aligned full scale: x = +-512 with the sign of cos, P = 4096, M = 256: N = 2^20 */
    eis_demod_ref_t r;
    eis_demod_acc_t ac;
    eis_demod_iq_t iq;
    uint32_t p = 4096, m = 256;
    double sc = 0;
    CHECK(eis_demod_ref_build(&r, tab, p) == 0, "build");
    for (uint32_t k = 0; k < p; k++) { buf[k] = tab[k].c >= 0 ? 1023 : 0; sc += (buf[k] - 512.0) * tab[k].c; }
    eis_demod_acc_init(&ac);
    for (uint32_t j = 0; j < m; j++) eis_demod_accumulate(&ac, &r, buf, p);
    CHECK(ac.sc == (int64_t)(sc * m), "full-scale sum %lld vs %.0f", (long long)ac.sc, sc * m);
    CHECK(eis_demod_iq(&ac, &iq) == 0, "iq");
    double I = iq.i / 65536.0, exp = 2 * sc / ((double)p * EIS_DEMOD_A);
    CHECK(fabs(I - exp) <= 1.0 / 65536, "full-scale I %.6f vs %.6f", I, exp);
    printf("full scale N = 2^20: sum exact (%lld), I %.5f codes\n", (long long)ac.sc, I);
}

typedef struct { double re, im; } cx;
static cx cmk(double r, double i) { cx z = { r, i }; return z; }
static cx cmul(cx a, cx b) { return cmk(a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re); }
static cx cdiv(cx a, cx b) { double d = b.re * b.re + b.im * b.im; return cmk((a.re * b.re + a.im * b.im) / d, (a.im * b.re - a.re * b.im) / d); }

static void t_chain(void)
{
    static eis_cal_t cal;
    eis_cal_node_t nd;
    double ezf = 0, ezm = 0, ez = 0, eph = 0;
    uint32_t fn[3] = { 200000u, 1000000u, 5000000u };
    double gre[3] = { 1.002, 0.998, 0.995 }, gim[3] = { -0.0004, -0.0015, -0.006 };
    double ore[3] = { 3.5, 3.6, 3.8 }, oim[3] = { -0.2, -0.9, -4.1 };
    eis_cal_init(&cal);
    cal.code = 0;
    for (int i = 0; i < 3; i++) {
        memset(&nd, 0, sizeof nd);
        nd.f_mhz = fn[i];
        nd.g_re = (int32_t)lround(gre[i] * 1073741824.0); nd.g_im = (int32_t)lround(gim[i] * 1073741824.0);
        nd.o_re = (int32_t)lround(ore[i] * 1e3); nd.o_im = (int32_t)lround(oim[i] * 1e3);
        CHECK(eis_cal_add(&cal, &nd) == 0, "cal add");
    }
    CHECK(eis_cal_check(&cal) == 0, "cal check");
    for (int t = 0; t < 2000; t++) {
        double rf = 19650.0 + urand() * (1930800.0 - 19650.0);
        uint32_t rf_m = (uint32_t)lround(rf * 1e3);
        double f = (t < 3) ? fn[t] * 1e-3 : pow(10, urand() * 4.3);      /* 1 Hz .. 20 kHz */
        uint32_t f_m = (uint32_t)lround(f * 1e3);
        f = f_m * 1e-3; rf = rf_m * 1e-3;
        double w = 2 * M_PI * f * rf * 22e-12;
        if (w > 8) continue;
        cx zf = cdiv(cmk(rf, 0), cmk(1, w));
        eis_z_t zfi, zm, z;
        CHECK(eis_demod_zf(rf_m, EIS_DEMOD_CF_AF, f_m, &zfi) == 0, "zf");
        double e1 = hypot(zfi.re * 1e-3 - zf.re, zfi.im * 1e-3 - zf.im) / hypot(zf.re, zf.im);
        if (e1 > ezf) ezf = e1;
        CHECK(e1 <= 2e-7 + 2e-3 / hypot(zf.re, zf.im), "zf rel %.3g at f %.3f rf %.1f", e1, f, rf);
        /* phasors of v_RE and v_OUT in codes (Q16), |Z| 300 Ohm .. 1 MOhm */
        double amp_re = 5 + urand() * 300, amp_out = 5 + urand() * 300;
        double pre = (urand() * 2 - 1) * M_PI, pout = (urand() * 2 - 1) * M_PI;
        eis_demod_iq_t vre = { (int32_t)lround(amp_re * cos(pre) * 65536), (int32_t)lround(-amp_re * sin(pre) * 65536) };
        eis_demod_iq_t vout = { (int32_t)lround(amp_out * cos(pout) * 65536), (int32_t)lround(-amp_out * sin(pout) * 65536) };
        cx Vre = cmk(vre.i / 65536.0, -vre.q / 65536.0), Vout = cmk(vout.i / 65536.0, -vout.q / 65536.0);
        cx zmd = cmul(cmk(-1, 0), cmul(cdiv(Vre, Vout), zf));
        if (hypot(zmd.re, zmd.im) > 2.0e6) continue;
        int rc = eis_demod_impedance(&vre, &vout, rf_m, EIS_DEMOD_CF_AF, f_m, &cal, 0, &zm, &z);
        CHECK(rc == 0 || rc == 1, "impedance rc %d", rc);
        double mag = hypot(zmd.re, zmd.im);
        double e2 = hypot(zm.re * 1e-3 - zmd.re, zm.im * 1e-3 - zmd.im) / mag;
        if (e2 > ezm) ezm = e2;
        CHECK(e2 <= 1e-6 + 3e-3 / mag, "zm rel %.3g", e2);
        double dp = fabs(wrap180(atan2(zm.im, zm.re) * 180 / M_PI - atan2(zmd.im, zmd.re) * 180 / M_PI));
        if (dp > eph) eph = dp;
        if (rc == 0) {
            /* double model of eis_cal_coef: held / scaled below the first node, linear between */
            double g_re, g_im, o_re, o_im;
            if (f <= 200.0) { double u = f / 200.0; g_re = gre[0]; g_im = gim[0] * u; o_re = ore[0]; o_im = oim[0] * u; }
            else { int i = f <= 1000.0 ? 1 : 2; double u = (f - fn[i - 1] * 1e-3) / ((fn[i] - fn[i - 1]) * 1e-3);
                   g_re = gre[i - 1] + (gre[i] - gre[i - 1]) * u; g_im = gim[i - 1] + (gim[i] - gim[i - 1]) * u;
                   o_re = ore[i - 1] + (ore[i] - ore[i - 1]) * u; o_im = oim[i - 1] + (oim[i] - oim[i - 1]) * u; }
            cx zd = cmul(cmk(g_re, g_im), zmd); zd.re -= o_re; zd.im -= o_im;
            double e3 = hypot(z.re * 1e-3 - zd.re, z.im * 1e-3 - zd.im) / hypot(zd.re, zd.im);
            if (e3 > ez) ez = e3;
            CHECK(e3 <= 2e-6 + 5e-3 / hypot(zd.re, zd.im), "z rel %.3g at f %.3f", e3, f);
        }
    }
    printf("chain (2000 random Rf 19.65k..1.93M, f 1 Hz..20 kHz, |Zm| <= 2 MOhm): max rel err Zf %.3g, Zm %.3g, Z %.3g; Zm phase %.3g deg\n",
           ezf, ezm, ez, eph);
    /* edge: |V_OUT| = 0 */
    {
        eis_demod_iq_t a = { 1 << 20, 0 }, b = { 0, 0 };
        eis_demod_q30_t r;
        CHECK(eis_demod_ratio(&a, &b, &r) == -1, "zero v_out");
    }
    CHECK(eis_demod_f_mhz(24000000u, 2, 4, 40) == 5000000u, "f 5 kHz");
    CHECK(eis_demod_f_mhz(24000000u, 7, 14, 250) == 200000u, "f 200 Hz");
}

static void t_negctrl(void)
{
    /* a reference one sample late: the phase error is 360/P deg and must exceed the gate */
    eis_demod_ref_t r;
    double I, Q, Ir, Qr;
    uint32_t p = 40, n = 8 * p;
    square(p, n, 412, 612, 0);
    CHECK(eis_demod_ref_build(&r, tab, p) == 0, "build");
    eis_demod_cs_t first = tab[0];
    memmove(tab, tab + 1, (p - 1) * sizeof tab[0]);
    tab[p - 1] = first;
    run(&r, buf, n, &I, &Q);
    dft(buf, n, p, &Ir, &Qr);
    double dp = fabs(wrap180(phdeg(I, Q) - phdeg(Ir, Qr)));
    printf("negative control: reference rotated one sample (P=40): phase off by %.3f deg (gate 0.01)\n", dp);
    CHECK(dp > 8.9 && fmax(fabs(I - Ir), fabs(Q - Qr)) > bound(buf, n), "rotated reference passed");
}

int main(void)
{
    t_qsin();
    t_tables();
    t_sines();
    t_square();
    t_fullscale();
    t_chain();
    t_negctrl();
    printf(fails ? "eis_demod_host_test: %d FAIL\n" : "eis_demod_host_test: PASS\n", fails);
    return fails ? 1 : 0;
}
