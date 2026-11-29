/* VestaRV / Castalia: foreground SAR bit-weight calibration. See sar_cal.h. */
#include "sar_cal.h"

#define NB  SAR_CAL_NBITS
#define TRI(i, j, np) ((i) * (np) - ((i) * ((i) - 1)) / 2 + ((j) - (i)))   /* i <= j */

/* products of regressor values {-2,-1,0,1,2}, indexed [u+2][v+2] (no multiply) */
static const int8_t prod5[5][5] = {
    { 4,  2, 0, -2, -4},
    { 2,  1, 0, -1, -2},
    { 0,  0, 0,  0,  0},
    {-2, -1, 0,  1,  2},
    {-4, -2, 0,  2,  4},
};

static unsigned lowest_zero(uint16_t code)
{
    unsigned t = 0;
    while (t < NB && ((code >> t) & 1u)) t++;
    return t;   /* NB for code 1023 */
}

/* doubled code-centre regressor: u[0] = 2 (offset), u[j] = 2 g_j(c) for
 * j = 1..9 (2 g_0 = 1 for every code, i.e. part of the offset),
 * u[10+i] = -2 d_i (joint). Values in {-2, 0, 1, 2}. */
static void regressor(uint16_t dac_code, uint16_t code, int np, int8_t *u)
{
    unsigned t = lowest_zero(code), j;
    u[0] = 2;
    for (j = 1; j < NB; j++)
        u[j] = (int8_t)(j <= t ? 1 : (((code >> j) & 1u) ? 2 : 0));
    for (j = 0; (int)(SAR_CAL_NP_SAR + j) < np; j++)
        u[SAR_CAL_NP_SAR + j] = (int8_t)(((dac_code >> j) & 1u) ? -2 : 0);
}

void sar_cal_identity(sar_cal_t *cal)
{
    unsigned j;
    cal->magic = SAR_CAL_MAGIC;
    for (j = 0; j < NB; j++) cal->w_q16[j] = SAR_CAL_ONE << j;
    cal->off_uv = 0;
    cal->lsb_nv = 0;
    cal->rms_mlsb = 0;
    cal->n_used = 0;
    cal->check = sar_cal_checksum(cal);
}

uint32_t sar_cal_checksum(const sar_cal_t *cal)
{
    const uint8_t *p = (const uint8_t *)cal;
    const uint8_t *e = (const uint8_t *)&cal->check;
    uint32_t h = 2166136261u;
    while (p < e) { h ^= *p++; h = (h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24) + h; } /* x 16777619 */
    return h;
}

void sar_cal_acc_init(sar_cal_acc_t *acc, int joint)
{
    unsigned i;
    for (i = 0; i < SAR_CAL_NTRI; i++) acc->a[i] = 0;
    for (i = 0; i < SAR_CAL_NP_MAX; i++) acc->b[i] = 0;
    acc->rr = 0;
    acc->n = 0;
    acc->n_clip = 0;
    acc->np = (uint8_t)(joint ? SAR_CAL_NP_MAX : SAR_CAL_NP_SAR);
}

void sar_cal_add(sar_cal_acc_t *acc, uint16_t dac_code, int32_t ref_uv,
                 uint16_t sar_code, uint32_t n)
{
    int8_t u[SAR_CAL_NP_MAX];
    int np = acc->np, i, j;
    int64_t v;
    if (n == 0) return;
    if (sar_code == 0 || sar_code >= 1023u) { acc->n_clip += n; return; }
    regressor(dac_code, sar_code, np, u);
    v = (int64_t)ref_uv * 2 * (int64_t)n;           /* doubled target, n rows */
    for (i = 0; i < np; i++) {
        int ui = u[i];
        int32_t *row;
        if (!ui) continue;
        acc->b[i] += ui == 1 ? v : ui == 2 ? 2 * v : ui == -2 ? -2 * v : -v;
        row = &acc->a[TRI(i, i, np)];
        for (j = i; j < np; j++) {
            int p = prod5[ui + 2][u[j] + 2];
            if (p) row[j - i] += n == 1 ? p : p * (int32_t)n;
        }
    }
    acc->rr += (uint64_t)((int64_t)ref_uv * ref_uv) * n;
    acc->n += n;
}

static double dsqrt(double x)
{
    double r = x > 1.0 ? x : 1.0;
    int k;
    if (x <= 0.0) return 0.0;
    for (k = 0; k < 60; k++) r = 0.5 * (r + x / r);
    return r;
}

static int32_t dround(double x) { return (int32_t)(x >= 0 ? x + 0.5 : x - 0.5); }

int sar_cal_solve(const sar_cal_acc_t *acc, sar_cal_ws_t *ws, sar_cal_t *cal,
                  int32_t *dac_corr_nv, int32_t max_rms_mlsb)
{
    int np, i, j, k, st;
    double *L, *x, s, sse, rms_uv, lsb_uv;
    int32_t sum, wq[NB];
    if (!acc || !ws || !cal) return SAR_CAL_E_ARG;
    sar_cal_identity(cal);
    np = acc->np;
    L = ws->l; x = ws->x;
    if (acc->n < (uint32_t)(8 * np)) return SAR_CAL_E_FEW;
    for (i = 0; i < np; i++)
        if (acc->a[TRI(i, i, np)] == 0) return SAR_CAL_E_FEW;
    /* LDL^T in place on the upper triangle: L[TRI(i,j)] (i<j) holds L_ji, diag holds D_i */
    for (i = 0; i < SAR_CAL_NTRI; i++) L[i] = (i < np * (np + 1) / 2) ? (double)acc->a[i] : 0.0;
    for (j = 0; j < np; j++) {
        double d = L[TRI(j, j, np)];
        for (k = 0; k < j; k++) { double l = L[TRI(k, j, np)]; d -= l * l * L[TRI(k, k, np)]; }
        if (!(d > 1e-9)) return SAR_CAL_E_SINGULAR;
        L[TRI(j, j, np)] = d;
        for (i = j + 1; i < np; i++) {
            double v = L[TRI(j, i, np)];
            for (k = 0; k < j; k++) v -= L[TRI(k, i, np)] * L[TRI(k, j, np)] * L[TRI(k, k, np)];
            L[TRI(j, i, np)] = v / d;
        }
    }
    for (i = 0; i < np; i++) {                     /* forward: L z = b */
        s = (double)acc->b[i];
        for (k = 0; k < i; k++) s -= L[TRI(k, i, np)] * x[k];
        x[i] = s;
    }
    for (i = 0; i < np; i++) x[i] /= L[TRI(i, i, np)];
    for (i = np - 1; i >= 0; i--) {                /* backward: L^T theta = z/D */
        s = x[i];
        for (k = i + 1; k < np; k++) s -= L[TRI(i, k, np)] * x[k];
        x[i] = s;
    }
    /* x = [off, w1..w9, delta0..] in uV; LSB from w1..w9 (nominal sum 1022) */
    s = 0.0;
    for (j = 1; j < NB; j++) s += x[j];
    if (!(s > 0.0)) return SAR_CAL_E_RANGE;
    lsb_uv = s / 1022.0;
    wq[0] = SAR_CAL_ONE;
    sum = wq[0];
    for (j = 1; j < NB; j++) { wq[j] = dround(x[j] / lsb_uv * (double)SAR_CAL_ONE); sum += wq[j]; }
    wq[NB - 1] += (1023 << 16) - sum;              /* sum exactly 1023 LSB */
    sse = 4.0 * (double)acc->rr;
    for (i = 0; i < np; i++) sse -= x[i] * (double)acc->b[i];
    rms_uv = dsqrt(sse > 0 ? sse / (4.0 * (double)acc->n) : 0.0);
    for (j = 0; j < NB; j++) cal->w_q16[j] = wq[j];
    cal->off_uv = dround(x[0]);
    cal->lsb_nv = dround(lsb_uv * 1000.0);
    cal->rms_mlsb = dround(rms_uv / lsb_uv * 1000.0);
    cal->n_used = acc->n;
    cal->check = sar_cal_checksum(cal);
    if (dac_corr_nv)
        for (i = 0; i < SAR_CAL_DAC_NBITS - 1; i++)
            dac_corr_nv[i] = np > SAR_CAL_NP_SAR ? dround(x[SAR_CAL_NP_SAR + i] * 1000.0) : 0;
    st = sar_cal_validate(cal);
    if (st == SAR_CAL_OK && max_rms_mlsb > 0 && cal->rms_mlsb > max_rms_mlsb) st = SAR_CAL_E_RESID;
    if (st != SAR_CAL_OK) sar_cal_identity(cal);
    return st;
}

int sar_cal_validate(const sar_cal_t *cal)
{
    int32_t below = 0;
    unsigned j;
    if (cal->magic != SAR_CAL_MAGIC || cal->check != sar_cal_checksum(cal)) return SAR_CAL_E_CHECK;
    for (j = 0; j < NB; j++) {
        int32_t nom = SAR_CAL_ONE << j;
        int32_t tol = (SAR_CAL_ONE >> 1) + (nom >> 5) - (nom >> 9);   /* 0.5 LSB + 2.9 % */
        int32_t d = cal->w_q16[j] - nom;
        if (d > tol || d < -tol) return SAR_CAL_E_RANGE;
        /* width of the bit-j carry; mismatch can legitimately take it to ~0 (MC sample 145:
         * 0.23 LSB true), so only a clearly negative width is rejected */
        if (cal->w_q16[j] - below < -(SAR_CAL_ONE >> 1)) return SAR_CAL_E_MONO;
        below += cal->w_q16[j];
    }
    return SAR_CAL_OK;
}

int32_t sar_cal_apply_q8(const sar_cal_t *cal, uint16_t code)
{
    int32_t s = 0, below = 0, half = SAR_CAL_ONE >> 1;
    unsigned j, t = lowest_zero(code);
    for (j = 0; j < NB; j++) {
        if ((code >> j) & 1u) s += cal->w_q16[j];
        if (j < t) below += cal->w_q16[j];
    }
    if (t < NB) half = (cal->w_q16[t] - below) >> 1;
    return (s + half - (SAR_CAL_ONE >> 1) + 128) >> 8;   /* arithmetic shift (gcc) */
}

void sar_cal_build_lut(const sar_cal_t *cal, uint16_t lo, uint16_t n, int32_t *lut)
{
    uint16_t i;
    for (i = 0; i < n; i++) {
        uint32_t c = (uint32_t)lo + i;
        lut[i] = sar_cal_apply_q8(cal, (uint16_t)(c > 1023u ? 1023u : c));
    }
}

int32_t sar_cal_dac_ideal_uv(uint16_t dac_code)
{
    return (int32_t)(((uint32_t)(dac_code & 0xFFFu) * 78125u) >> 7);   /* x 610.3515625 */
}

void sar_cal_cfg_defaults(sar_cal_cfg_t *cfg)
{
    cfg->dac_lo = SAR_CAL_DAC_LO_DEFAULT;
    cfg->dac_hi = SAR_CAL_DAC_HI_DEFAULT;
    cfg->dac_step = 1;
    cfg->n_conv = SAR_CAL_NCONV_DEFAULT;
    cfg->n_discard = 1;
    cfg->joint = 1;
    cfg->max_rms_mlsb = 0;
}

int sar_cal_run(const sar_cal_cfg_t *cfg, const sar_cal_hooks_t *hooks,
                sar_cal_acc_t *acc, sar_cal_ws_t *ws, sar_cal_t *cal,
                int32_t *dac_corr_nv)
{
    uint32_t d;
    if (!cfg || !hooks || !hooks->set_dac || !hooks->convert || !acc || !ws || !cal) return SAR_CAL_E_ARG;
    if (cfg->dac_step == 0 || cfg->n_conv == 0 || cfg->dac_lo > cfg->dac_hi || cfg->dac_hi > 4095u) return SAR_CAL_E_ARG;
    sar_cal_acc_init(acc, cfg->joint);
    for (d = cfg->dac_lo; d <= cfg->dac_hi; d += cfg->dac_step) {
        int32_t ref = hooks->ref_uv ? hooks->ref_uv(hooks->ctx, (uint16_t)d) : sar_cal_dac_ideal_uv((uint16_t)d);
        uint16_t k, last = 0xFFFFu;
        uint32_t run = 0;
        hooks->set_dac(hooks->ctx, (uint16_t)d);
        for (k = 0; k < cfg->n_discard; k++) (void)hooks->convert(hooks->ctx);
        for (k = 0; k < cfg->n_conv; k++) {
            uint16_t c = (uint16_t)(hooks->convert(hooks->ctx) & 0x3FFu);
            if (c != last && run) { sar_cal_add(acc, (uint16_t)d, ref, last, run); run = 0; }
            last = c; run++;
        }
        if (run) sar_cal_add(acc, (uint16_t)d, ref, last, run);
    }
    return sar_cal_solve(acc, ws, cal, dac_corr_nv, cfg->max_rms_mlsb);
}
