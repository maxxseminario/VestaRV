/* VestaRV / Castalia: per-channel EIS transfer calibration. See eis_cal.h.
 * Apply path: integer only, no divide. Fit: double (test time). */
#include "eis_cal.h"

#define Q30 (1 << 30)

/* round(x / 2^sh), symmetric about zero */
static int64_t asr64(int64_t x, unsigned sh)
{
    uint64_t u = x < 0 ? 0u - (uint64_t)x : (uint64_t)x;
    u = (u + ((uint64_t)1 << (sh - 1u))) >> sh;
    return x < 0 ? -(int64_t)u : (int64_t)u;
}

static int32_t dround(double x) { return (int32_t)(x < 0 ? x - 0.5 : x + 0.5); }

void eis_cal_init(eis_cal_t *c)
{
    uint8_t *p = (uint8_t *)c;
    uint32_t i;
    for (i = 0; i < sizeof(*c); i++) p[i] = 0;
    c->magic = EIS_CAL_MAGIC;
    c->version = EIS_CAL_VERSION;
    eis_cal_seal(c);
}

void eis_cal_cfg_defaults(eis_cal_cfg_t *c)
{
    uint8_t *p = (uint8_t *)c;
    uint32_t i;
    for (i = 0; i < sizeof(*c); i++) p[i] = 0;
    c->n = EIS_CAL_NODES_DEF;
    c->f_mhz[0] = EIS_CAL_F0_MHZ_DEF;
    c->f_mhz[1] = EIS_CAL_F1_MHZ_DEF;
    c->f_mhz[2] = EIS_CAL_F2_MHZ_DEF;
    c->za.re = EIS_CAL_RA_MOHM_DEF;
    c->zb.re = EIS_CAL_RB_MOHM_DEF;
    c->avdd_test_mv = 2500u;
    c->temp_test_dc = 370;
}

/* Fletcher-16, little-endian, layout independent */
typedef struct { uint32_t a, b; } fl_t;
static void fl8(fl_t *f, uint32_t v)
{
    f->a += v & 0xFFu; if (f->a >= 255u) f->a -= 255u;
    f->b += f->a;      if (f->b >= 255u) f->b -= 255u;
}
static void fl16(fl_t *f, uint32_t v) { fl8(f, v); fl8(f, v >> 8); }
static void fl32(fl_t *f, uint32_t v) { fl16(f, v); fl16(f, v >> 16); }
static uint16_t cal_sum(const eis_cal_t *c)
{
    fl_t f = { 0u, 0u };
    uint32_t i, n = c->n > EIS_CAL_MAX_NODES ? EIS_CAL_MAX_NODES : c->n;
    fl16(&f, c->magic); fl8(&f, c->version); fl8(&f, c->n);
    fl16(&f, c->code); fl16(&f, c->avdd_test_mv); fl16(&f, (uint16_t)c->temp_test_dc);
    fl32(&f, (uint32_t)c->ra_mohm); fl32(&f, (uint32_t)c->rb_mohm);
    for (i = 0; i < n; i++) {
        const eis_cal_node_t *d = &c->node[i];
        fl32(&f, d->f_mhz); fl32(&f, d->inv_span);
        fl32(&f, (uint32_t)d->g_re); fl32(&f, (uint32_t)d->g_im);
        fl32(&f, (uint32_t)d->o_re); fl32(&f, (uint32_t)d->o_im);
    }
    return (uint16_t)((f.b << 8) | f.a);
}

void eis_cal_seal(eis_cal_t *c) { c->sum = cal_sum(c); }

static int node_ok(const eis_cal_node_t *d)
{
    int32_t gr = d->g_re - Q30;
    if (gr > EIS_CAL_G_TOL_Q30 || gr < -EIS_CAL_G_TOL_Q30) return 0;
    if (d->g_im > EIS_CAL_G_TOL_Q30 || d->g_im < -EIS_CAL_G_TOL_Q30) return 0;
    if (d->o_re > EIS_CAL_O_MAX_MOHM || d->o_re < -EIS_CAL_O_MAX_MOHM) return 0;
    if (d->o_im > EIS_CAL_O_MAX_MOHM || d->o_im < -EIS_CAL_O_MAX_MOHM) return 0;
    return 1;
}

int eis_cal_check(const eis_cal_t *c)
{
    uint32_t i;
    if (c->magic != EIS_CAL_MAGIC || c->version != EIS_CAL_VERSION) return -1;
    if (c->n > EIS_CAL_MAX_NODES) return -2;
    for (i = 0; i < c->n; i++) {
        uint32_t f0 = i ? c->node[i - 1].f_mhz : 0u;
        if (c->node[i].f_mhz < f0 + 1000u) return -2;      /* >= 1 Hz apart */
        if (!node_ok(&c->node[i])) return -3;
    }
    return cal_sum(c) == c->sum ? 0 : -4;
}

int eis_cal_fit_node(uint32_t f_mhz, eis_z_t za_t, eis_z_t za_m, eis_z_t zb_t, eis_z_t zb_m,
                     eis_cal_node_t *nd)
{
    /* a = (mA - mB) / (ZA - ZB), b = mA - a ZA, g = 1/a, o = b g */
    double dr = (double)za_t.re - zb_t.re, di = (double)za_t.im - zb_t.im;
    double nr = (double)za_m.re - zb_m.re, ni = (double)za_m.im - zb_m.im;
    double den = dr * dr + di * di, ar, ai, am, gr, gi, br, bi;
    if (den < 1e6) return -1;                                  /* < 1 Ohm apart */
    ar = (nr * dr + ni * di) / den;
    ai = (ni * dr - nr * di) / den;
    am = ar * ar + ai * ai;
    if (am < 0.25) return -2;
    gr = ar / am;
    gi = -ai / am;
    br = za_m.re - (ar * za_t.re - ai * za_t.im);
    bi = za_m.im - (ar * za_t.im + ai * za_t.re);
    if (gr - 1.0 > 0.125 || gr - 1.0 < -0.125 || gi > 0.125 || gi < -0.125) return -2;
    nd->f_mhz = f_mhz;
    nd->inv_span = 0u;
    nd->g_re = dround(gr * Q30);
    nd->g_im = dround(gi * Q30);
    nd->o_re = dround(br * gr - bi * gi);
    nd->o_im = dround(br * gi + bi * gr);
    return node_ok(nd) ? 0 : -2;
}

int eis_cal_add(eis_cal_t *c, const eis_cal_node_t *nd)
{
    uint32_t f0 = c->n ? c->node[c->n - 1].f_mhz : 0u;
    eis_cal_node_t *d;
    if (c->n >= EIS_CAL_MAX_NODES) return -1;
    if (nd->f_mhz < f0 + 1000u) return -3;
    d = &c->node[c->n];
    *d = *nd;
    d->inv_span = (uint32_t)((((uint64_t)1 << 40) + (nd->f_mhz - f0) / 2u) / (nd->f_mhz - f0));
    c->n++;
    eis_cal_seal(c);
    return 0;
}

int eis_cal_coef(const eis_cal_t *c, uint32_t f, eis_z_t *g, eis_z_t *o)
{
    const eis_cal_node_t *n1;
    uint32_t i, top;
    int64_t u;                                   /* Q24 */
    if (c->n == 0u) return 1;
    top = c->node[c->n - 1].f_mhz;
    if ((uint64_t)f * EIS_CAL_EXTRAP_DEN > (uint64_t)top * EIS_CAL_EXTRAP_NUM) return 1;
    for (i = 0; i + 1u < c->n && f > c->node[i].f_mhz; i++) { }
    n1 = &c->node[i];
    if (i == 0u || f <= c->node[0].f_mhz) {
        /* below the first node: the transfer has real coefficients, so real parts are
         * even in f (held at the node) and imaginary parts odd (scaled with f to 0 at dc) */
        n1 = &c->node[0];
        u = (int64_t)(((uint64_t)f * n1->inv_span) >> 16);
        g->re = n1->g_re;
        g->im = (int32_t)asr64((int64_t)n1->g_im * u, 24);
        o->re = n1->o_re;
        o->im = (int32_t)asr64((int64_t)n1->o_im * u, 24);
        return 0;
    }
    if (f == n1->f_mhz) {                       /* exactly on a node */
        g->re = n1->g_re; g->im = n1->g_im; o->re = n1->o_re; o->im = n1->o_im;
        return 0;
    }
    if (f > top && (uint64_t)(top - c->node[i - 1u].f_mhz) * 16u < top)
        return 1;                               /* extrapolation off a short top segment: overflow guard */
    {
        const eis_cal_node_t *n0 = &c->node[i - 1u];
        u = (int64_t)(((uint64_t)(f - n0->f_mhz) * n1->inv_span) >> 16);   /* f > n0 here */
        g->re = n0->g_re + (int32_t)asr64((int64_t)(n1->g_re - n0->g_re) * u, 24);
        g->im = n0->g_im + (int32_t)asr64((int64_t)(n1->g_im - n0->g_im) * u, 24);
        o->re = n0->o_re + (int32_t)asr64((int64_t)(n1->o_re - n0->o_re) * u, 24);
        o->im = n0->o_im + (int32_t)asr64((int64_t)(n1->o_im - n0->o_im) * u, 24);
    }
    return 0;
}

int eis_cal_apply(const eis_cal_t *c, uint32_t f_mhz, uint16_t code, eis_z_t *z)
{
    eis_z_t g, o;
    int64_t re, im;
    if (code != c->code) return 1;
    if (eis_cal_coef(c, f_mhz, &g, &o)) return 1;
    re = asr64((int64_t)g.re * z->re - (int64_t)g.im * z->im, 30) - o.re;
    im = asr64((int64_t)g.re * z->im + (int64_t)g.im * z->re, 30) - o.im;
    z->re = (int32_t)re;
    z->im = (int32_t)im;
    return 0;
}

int eis_cal_run(const eis_cal_cfg_t *c, const eis_cal_hooks_t *h, eis_cal_t *cal)
{
    static const int order[4] = { 0, 1, 1, 0 };   /* ABBA */
    uint32_t k, r, j, reps;
    int rc;
    eis_cal_init(cal);
    if (c->n == 0u || c->n > EIS_CAL_MAX_NODES) return -2;
    cal->code = c->code;
    cal->avdd_test_mv = c->avdd_test_mv;
    cal->temp_test_dc = c->temp_test_dc;
    cal->ra_mohm = c->za.re;
    cal->rb_mohm = c->zb.re;
    reps = 1u << c->lg_rep;
    for (k = 0; k < c->n; k++) {
        int64_t s[2][2] = { { 0, 0 }, { 0, 0 } };
        eis_z_t ma, mb;
        eis_cal_node_t nd;
        for (r = 0; r < reps; r++) {
            for (j = 0; j < 4u; j++) {
                eis_z_t zm;
                h->select(h->ctx, order[j]);
                if (h->measure(h->ctx, c->f_mhz[k], c->code, &zm)) {
                    h->select(h->ctx, 0);
                    eis_cal_init(cal);
                    return -4;
                }
                s[order[j]][0] += zm.re;
                s[order[j]][1] += zm.im;
            }
        }
        /* mean of 2 reps per reference per cycle: shift by lg_rep + 1 */
        ma.re = (int32_t)asr64(s[0][0], c->lg_rep + 1u); ma.im = (int32_t)asr64(s[0][1], c->lg_rep + 1u);
        mb.re = (int32_t)asr64(s[1][0], c->lg_rep + 1u); mb.im = (int32_t)asr64(s[1][1], c->lg_rep + 1u);
        rc = eis_cal_fit_node(c->f_mhz[k], c->za, ma, c->zb, mb, &nd);
        if (!rc) rc = eis_cal_add(cal, &nd);
        if (rc) {
            h->select(h->ctx, 0);
            eis_cal_init(cal);
            return rc;
        }
    }
    h->select(h->ctx, 0);
    eis_cal_seal(cal);
    return 0;
}
