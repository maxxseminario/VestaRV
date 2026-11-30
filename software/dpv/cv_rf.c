/* VestaRV / Castalia: CV-mode R_F DC calibration (K3b). See cv_rf.h.
 * Integer only, no divide instruction. */
#include "cv_rf.h"

static uint64_t udiv64(uint64_t n, uint64_t d)
{
    uint64_t q = 0, r = 0;
    int i;
    if (d == 0) return 0;
    for (i = 63; i >= 0; i--) {
        r = (r << 1) | ((n >> i) & 1u);
        if (r >= d) { r -= d; q |= (uint64_t)1 << i; }
    }
    return q;
}

/* round(n / d), signed n, d > 0 */
static int64_t sdiv_round(int64_t n, uint64_t d)
{
    uint64_t u = n < 0 ? (uint64_t)0 - (uint64_t)n : (uint64_t)n;
    u = udiv64(u + (d >> 1), d);
    return n < 0 ? -(int64_t)u : (int64_t)u;
}

static int lg2_exact(uint32_t x)
{
    int k = 0;
    if (x == 0 || (x & (x - 1u))) return -1;
    while (x > 1u) { x >>= 1; k++; }
    return k;
}

uint32_t cv_rf_rnom_ohm(uint16_t code)
{
    return CV_RF_R0_OHM + CV_RF_RUNIT_OHM * (uint32_t)code;
}

uint32_t cv_rf_ifs_default_pa(uint16_t code)
{
    return (uint32_t)udiv64((uint64_t)CV_RF_IFS0_PA * CV_RF_R0_OHM + (cv_rf_rnom_ohm(code) >> 1),
                            cv_rf_rnom_ohm(code));
}

uint32_t cv_rf_dither_pa(uint16_t code)
{
    /* 1 LSB / R: nV / ohm = 1e-9 A = 1000 pA per nV/ohm */
    return (uint32_t)udiv64((uint64_t)CV_RF_LSB_NV * 1000u + (cv_rf_rnom_ohm(code) >> 1), cv_rf_rnom_ohm(code));
}

void cv_rf_init(cv_rf_t *t)
{
    uint8_t *p = (uint8_t *)t;
    uint32_t i;
    for (i = 0; i < sizeof(*t); i++) p[i] = 0;
    t->magic = CV_RF_MAGIC;
    t->version = CV_RF_VERSION;
    t->avdd_test_mv = 2500u;
    cv_rf_seal(t);
}

void cv_rf_cfg_defaults(cv_rf_cfg_t *c)
{
    static const uint16_t codes[CV_RF_MAX_CODES] = CV_RF_CODES_DEF;
    uint8_t *p = (uint8_t *)c;
    uint32_t i;
    for (i = 0; i < sizeof(*c); i++) p[i] = 0;
    c->n_codes = CV_RF_NCODES_DEF;
    for (i = 0; i < CV_RF_MAX_CODES; i++) c->codes[i] = codes[i];
    c->m = CV_RF_M_DEF;
    c->m_code[0] = CV_RF_M0_DEF;              /* codes[0] = N = 0 */
    c->d_steps = CV_RF_D_DEF;
    c->lg = CV_RF_LG_DEF;
    c->avdd_test_mv = 2500u;
}

/* ---- table ----------------------------------------------------------------- */
static void fl16(uint32_t *a, uint32_t *b, const uint8_t *p, uint32_t n)
{
    while (n--) { *a = (*a + *p++) % 255u; *b = (*b + *a) % 255u; }
}

static uint16_t table_sum(const cv_rf_t *t)
{
    uint32_t a = 0, b = 0, i;
    uint8_t h[6];
    h[0] = (uint8_t)t->magic; h[1] = (uint8_t)(t->magic >> 8); h[2] = t->version; h[3] = t->n;
    h[4] = (uint8_t)t->avdd_test_mv; h[5] = (uint8_t)(t->avdd_test_mv >> 8);
    fl16(&a, &b, h, 6);
    for (i = 0; i < t->n && i < CV_RF_MAX_CODES; i++) {
        const cv_rf_ent_t *e = &t->e[i];
        uint8_t r[10];
        uint32_t k;
        r[0] = (uint8_t)e->code; r[1] = (uint8_t)(e->code >> 8); r[2] = e->m; r[3] = e->flags;
        r[4] = (uint8_t)e->ifs_pa; r[5] = (uint8_t)(e->ifs_pa >> 8);
        r[6] = (uint8_t)(e->ifs_pa >> 16); r[7] = (uint8_t)(e->ifs_pa >> 24);
        r[8] = (uint8_t)e->y0_q6; r[9] = (uint8_t)(e->y0_q6 >> 8);
        fl16(&a, &b, r, 10);
        for (k = 0; k < 2u * e->m && k < 2u * CV_RF_MAX_M; k++) {
            uint8_t d[2];
            d[0] = (uint8_t)(uint16_t)e->dy_q5[k]; d[1] = (uint8_t)((uint16_t)e->dy_q5[k] >> 8);
            fl16(&a, &b, d, 2);
        }
    }
    return (uint16_t)((b << 8) | a);
}

void cv_rf_seal(cv_rf_t *t) { t->sum = table_sum(t); }

static int ent_mono(const cv_rf_ent_t *e)
{
    uint32_t k, m = e->m;
    if (e->dy_q5[0] >= 0 || e->dy_q5[m] <= 0) return 0;
    for (k = 1; k < m; k++) {
        if (e->dy_q5[k] >= e->dy_q5[k - 1]) return 0;          /* + side falls  */
        if (e->dy_q5[m + k] <= e->dy_q5[m + k - 1]) return 0;  /* - side rises */
    }
    return 1;
}

int cv_rf_check(const cv_rf_t *t)
{
    uint32_t i;
    if (t->magic != CV_RF_MAGIC || t->version != CV_RF_VERSION) return -1;
    if (t->n > CV_RF_MAX_CODES) return -2;
    for (i = 0; i < t->n; i++) {
        if (t->e[i].m < 1u || t->e[i].m > CV_RF_MAX_M || t->e[i].ifs_pa == 0) return -2;
        if (!ent_mono(&t->e[i])) return -3;
    }
    return t->sum == table_sum(t) ? 0 : -4;
}

int cv_rf_add(cv_rf_t *t, const cv_rf_ent_t *e)
{
    uint32_t i;
    if (t->n >= CV_RF_MAX_CODES || e->m < 1u || e->m > CV_RF_MAX_M) return -1;
    for (i = 0; i < t->n; i++) if (t->e[i].code == e->code) break;   /* re-measure replaces */
    t->e[i] = *e;
    if (i == t->n) t->n++;
    cv_rf_seal(t);
    return 0;
}

int cv_rf_set_zero(cv_rf_t *t, uint16_t code, uint16_t y0_q6)
{
    uint32_t i;
    for (i = 0; i < t->n; i++) {
        if (t->e[i].code == code) { t->e[i].y0_q6 = y0_q6; cv_rf_seal(t); return 0; }
    }
    return 1;
}

#ifdef DPV_HOST_TEST
uint32_t cv_rf_packed_bytes(const cv_rf_t *t)
{
    uint32_t i, b = 8;
    for (i = 0; i < t->n; i++) b += 10u + 4u * t->e[i].m;
    return b;
}
#endif

/* ---- measurement ----------------------------------------------------------- */
/* Mean reading at forced current i (pA), Q8, over d dither sub-levels (+-1 LSB of
 * current, symmetric) x 2^lg conversions. Codes 0/1023 flag a clip. */
static int level_q8(const cv_rf_hw_t *hw, const sar_cal_t *sc, int32_t i_pa, uint32_t dith_pa,
                    uint8_t d_steps, int lg_d, uint8_t lg, int32_t *y_q8)
{
    int64_t s = 0;
    uint32_t t, k, n = 1u << lg;
    for (t = 0; t < d_steps; t++) {
        int32_t off = (int32_t)sdiv_round((int64_t)(2 * (int32_t)t + 1 - (int32_t)d_steps) * (int64_t)dith_pa,
                                          d_steps);
        if (hw->force_pa(hw->ctx, i_pa + off) != 0) return CV_RF_E_FORCE;
        for (k = 0; k < n; k++) {
            uint16_t c = (uint16_t)(hw->convert(hw->ctx) & 0x3FFu);
            if (c == 0u || c == 1023u) return CV_RF_E_CLIP;
            s += sc ? sar_cal_apply_q8(sc, c) : (int32_t)c << 8;
        }
    }
    *y_q8 = (int32_t)(s < 0 ? -(((-s) + ((int64_t)1 << (lg + lg_d - 1))) >> (lg + lg_d))
                            : ((s + ((int64_t)1 << (lg + lg_d - 1))) >> (lg + lg_d)));
    return 0;
}

int cv_rf_measure(uint32_t base, uint16_t code, uint32_t ifs_pa, uint8_t m, uint8_t d_steps,
                  uint8_t lg, const sar_cal_t *sc, const cv_rf_hw_t *hw, cv_rf_ent_t *e)
{
    int32_t y0a, y0b, y, y0;
    uint32_t dith, k, i;
    int lg_d = lg2_exact(d_steps), st = 0;
    int64_t nom_q5;

    if (!hw || !hw->convert || !hw->force_pa || !e || m < 1u || m > CV_RF_MAX_M || lg_d < 0 ||
        lg > 12u || lg + lg_d > 16 || code > AFE2_N_MAX || ifs_pa == 0 || ifs_pa > 100000000u)
        return CV_RF_E_ARG;
    for (i = 0; i < sizeof(*e); i++) ((uint8_t *)e)[i] = 0;
    e->code = code; e->m = m; e->ifs_pa = ifs_pa;
    dith = cv_rf_dither_pa(code);
    dpv_mmio_write(base + AFE2_TIA_OFF, afe2_tia_word(code));
    dpv_mmio_write(base + AFE2_MUX_OFF, AFE2_MUX(AFE2_ATPSEL_PARK, AFE2_ADCSEL_TIA));

    st = level_q8(hw, sc, 0, dith, d_steps, lg_d, lg, &y0a);
    for (k = 0; st == 0 && k < 2u * m; k++) {
        uint32_t j = k < m ? k + 1u : k - m + 1u;                       /* 1..m, then 1..m */
        int64_t ij = (int64_t)udiv64((uint64_t)ifs_pa * j + (m >> 1), m);
        st = level_q8(hw, sc, k < m ? (int32_t)ij : -(int32_t)ij, dith, d_steps, lg_d, lg, &y);
        if (st == 0) {
            /* difference to the opening zero; re-referenced to the mean zero below */
            int64_t d = sdiv_round((int64_t)y - y0a, 8u);
            if (d > 32767 || d < -32768) st = CV_RF_E_RANGE;
            else e->dy_q5[k] = (int16_t)d;
        }
    }
    if (st == 0) st = level_q8(hw, sc, 0, dith, d_steps, lg_d, lg, &y0b);
    (void)hw->force_pa(hw->ctx, 0);
    dpv_mmio_write(base + AFE2_MUX_OFF, AFE2_MUX_RESET);
    if (st != 0) return st;

    y0 = (int32_t)sdiv_round((int64_t)y0a + y0b, 2u);
    if (y0b - y0a > CV_RF_ZDRIFT_Q6 * 4 || y0a - y0b > CV_RF_ZDRIFT_Q6 * 4) return CV_RF_E_DRIFT;
    {   /* re-reference to the mean zero: dy = (y - y0a) - (y0 - y0a) */
        int32_t sh = (int32_t)sdiv_round((int64_t)y0 - y0a, 8u);
        for (k = 0; k < 2u * m; k++) {
            int32_t d = e->dy_q5[k] - sh;
            if (d > 32767 || d < -32768) return CV_RF_E_RANGE;
            e->dy_q5[k] = (int16_t)d;
        }
    }
    e->y0_q6 = (uint16_t)sdiv_round(y0, 4u);
    if (!ent_mono(e)) return CV_RF_E_MONO;
    /* nominal full-scale swing, Q5 LSB: I_FS R_nom / LSB */
    nom_q5 = (int64_t)udiv64((uint64_t)ifs_pa * cv_rf_rnom_ohm(code) * 32u, (uint64_t)CV_RF_LSB_NV * 1000u);
    for (k = 0; k < 2u; k++) {
        int32_t v = e->dy_q5[k ? 2u * m - 1u : m - 1u];
        int64_t a = v < 0 ? -(int64_t)v : v;
        if (a * 5 < nom_q5 * 2 || a * 5 > nom_q5 * 8) return CV_RF_E_GAIN;
    }
    return 0;
}

int cv_rf_calibrate(uint32_t base, const cv_rf_cfg_t *c, const cv_rf_hw_t *hw,
                    const sar_cal_t *sc, cv_rf_t *t)
{
    cv_rf_ent_t e;
    uint32_t i;
    int st = 0;
    if (!t) return CV_RF_E_ARG;
    cv_rf_init(t);
    if (!c || !hw || c->n_codes < 1u || c->n_codes > CV_RF_MAX_CODES) return CV_RF_E_ARG;
    if (!c->no_sample) return CV_RF_E_SAMPLE;
    t->avdd_test_mv = c->avdd_test_mv;
    for (i = 0; i < c->n_codes; i++) {
        uint32_t ifs = c->ifs_pa[i] ? c->ifs_pa[i] : cv_rf_ifs_default_pa(c->codes[i]);
        uint8_t m = c->m_code[i] ? c->m_code[i] : c->m;
        int r = cv_rf_measure(base, c->codes[i], ifs, m, c->d_steps, c->lg, sc, hw, &e);
        if (r == CV_RF_E_CLIP) {
            r = cv_rf_measure(base, c->codes[i], ifs - (ifs >> 2), m, c->d_steps, c->lg, sc, hw, &e);
            e.flags |= CV_RF_F_REDUCED;
        }
        if (r != 0) {
            st |= CV_RF_W_CODE;
            continue;
        }
        (void)cv_rf_add(t, &e);
    }
    cv_rf_seal(t);
    if (cv_rf_check(t) != 0) { cv_rf_init(t); st |= CV_RF_W_TABLE; }
    return st;
}

/* ---- readout --------------------------------------------------------------- */
/* Chord form. Point j of one polarity (j = 1..m) has |dy_j| = x_j and current I_j = j*step, so
 * its chord resistance is R_j = x_j / I_j. R is interpolated linearly in |dy| between the
 * bracketing points (below x_1 and above x_m through the first/last two points) and
 * I = |dy| / R(|dy|). The chord, unlike V(I) itself, is nearly linear in V_OUT: the R_F
 * term left is <= 0.23 % at N >= 4 (m = 4) and <= 0.47 % at N = 0 (m = 6), char_20261129_cv_rfcal.
 * Multiplied out (no fraction):
 *   I = step a jk jl dx / (x_k jl dx + (a - x_k)(x_l jk - x_k jl)),  l = k + 1, dx = x_l - x_k. */
int cv_rf_apply(const cv_rf_t *t, uint16_t code, int32_t y_q8, int32_t *i_pa)
{
    const cv_rf_ent_t *e = 0;
    const int16_t *dq;
    int64_t a, xk, xl, num, den, step;
    int32_t dy;
    uint32_t i, m, k;
    int ext = 0, neg;
    for (i = 0; i < t->n; i++) if (t->e[i].code == code) { e = &t->e[i]; break; }
    if (!e) return 1;
    m = e->m;
    dy = y_q8 - 4 * (int32_t)e->y0_q6;
    if (dy == 0) { *i_pa = 0; return 0; }
    neg = dy > 0;                                   /* reading above zero: current out of WE */
    dq = neg ? &e->dy_q5[m] : &e->dy_q5[0];
    a = dy < 0 ? -(int64_t)dy : dy;                 /* Q8 */
    step = (int64_t)udiv64((uint64_t)e->ifs_pa + (m >> 1), m);
    if (m == 1u) {
        xk = 8 * (int64_t)(dq[0] < 0 ? -dq[0] : dq[0]);
        num = step * a;
        den = xk;
        ext = a > xk ? 2 : 0;
    } else {
        int64_t jk, jl, dx;
        k = 0;
        while (k < m - 2u && a > 8 * (int64_t)(dq[k + 1u] < 0 ? -dq[k + 1u] : dq[k + 1u])) k++;
        xk = 8 * (int64_t)(dq[k] < 0 ? -dq[k] : dq[k]);
        xl = 8 * (int64_t)(dq[k + 1u] < 0 ? -dq[k + 1u] : dq[k + 1u]);
        jk = (int64_t)k + 1; jl = jk + 1; dx = xl - xk;
        num = a * jk * jl * dx;
        den = xk * jl * dx + (a - xk) * (xl * jk - xk * jl);
        if (den <= 0) { num = a * jk; den = xk; }  /* degenerate: chord of point k */
        num *= step;
        {
            int64_t xm = 8 * (int64_t)(dq[m - 1u] < 0 ? -dq[m - 1u] : dq[m - 1u]);
            ext = a > xm ? 2 : 0;
        }
    }
    {
        int64_t q = sdiv_round(num, (uint64_t)den);
        *i_pa = (int32_t)(neg ? -q : q);
    }
    return ext;
}
