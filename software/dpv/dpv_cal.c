/* VestaRV / Castalia: per-channel DPV pulse-amplitude calibration (K5b).
 * See dpv_cal.h for the method and ~/work/chip_docs/castalia/dpv_dac_pulse_cal.md
 * for the test procedure. Integer only, no divide. */
#include "dpv_cal.h"

static uint32_t uabs32(int32_t x) { return x < 0 ? 0u - (uint32_t)x : (uint32_t)x; }

/* round(x / 2^sh) for signed x, symmetric about zero */
static int32_t asr_round(int32_t x, unsigned sh)
{
    uint32_t u = uabs32(x);
    u = sh ? (u + (1u << (sh - 1u))) >> sh : u;
    return x < 0 ? -(int32_t)u : (int32_t)u;
}

/* round(x * k / 2^16), |k| < 2^16, any 32-bit x without overflow */
static int32_t mulq16(int32_t x, int32_t k)
{
    uint32_t ux = uabs32(x), uk = uabs32(k);
    uint32_t r = (ux >> 16) * uk + (((ux & 0xFFFFu) * uk + 0x8000u) >> 16);
    return ((x < 0) != (k < 0)) ? -(int32_t)r : (int32_t)r;
}

void dpv_cal_init(dpv_cal_t *c)
{
    uint8_t *p = (uint8_t *)c;
    uint32_t i;
    for (i = 0; i < sizeof(*c); i++) p[i] = 0;
    c->magic = DPV_CAL_MAGIC;
    c->version = DPV_CAL_VERSION;
    c->ref_uv = DPV_CAL_REF_UV_DEF;
    c->s_q28 = DPV_CAL_S_Q28_DEF;
    c->c2_q40 = DPV_CAL_C2_Q40_DEF;
    dpv_cal_seal(c);
}

/* Fletcher-16 over the used fields, little-endian, layout independent */
typedef struct { uint32_t a, b; } fl_t;
static void fl8(fl_t *f, uint32_t v)
{
    f->a += v & 0xFFu; if (f->a >= 255u) f->a -= 255u;
    f->b += f->a;      if (f->b >= 255u) f->b -= 255u;
}
static void fl16(fl_t *f, uint32_t v) { fl8(f, v); fl8(f, v >> 8); }
static uint16_t cal_sum(const dpv_cal_t *c)
{
    fl_t f = { 0u, 0u };
    uint32_t i, j, nw = c->n_win > DPV_CAL_MAX_WIN ? DPV_CAL_MAX_WIN : c->n_win;
    fl16(&f, c->magic); fl8(&f, c->version); fl8(&f, c->n_win);
    fl16(&f, c->ref_uv); fl16(&f, c->ref_uv >> 16);
    fl16(&f, c->s_q28); fl16(&f, c->c2_q40); fl16(&f, c->avdd_test_mv);
    for (i = 0; i < nw; i++) {
        const dpv_cal_win_t *w = &c->win[i];
        uint32_t n = w->n > DPV_CAL_MAX_PAIRS ? DPV_CAL_MAX_PAIRS : w->n;
        fl16(&f, w->base0); fl16(&f, (uint16_t)w->e_step); fl16(&f, (uint16_t)w->e_pulse);
        fl8(&f, w->n); fl8(&f, w->tag);
        for (j = 0; j < n; j++) fl16(&f, (uint16_t)w->dv_uv[j]);
    }
    return (uint16_t)((f.b << 8) | f.a);
}

void dpv_cal_seal(dpv_cal_t *c) { c->sum = cal_sum(c); }

int dpv_cal_check(const dpv_cal_t *c)
{
    uint32_t i, j;
    if (c->magic != DPV_CAL_MAGIC || c->version != DPV_CAL_VERSION) return -1;
    if (c->n_win > DPV_CAL_MAX_WIN) return -2;
    for (i = 0; i < c->n_win; i++) {
        const dpv_cal_win_t *w = &c->win[i];
        if (w->n == 0 || w->n > DPV_CAL_MAX_PAIRS || w->e_step == 0 || w->e_pulse == 0) return -2;
        for (j = 0; j < w->n; j++)
            if (w->dv_uv[j] > DPV_CAL_DV_MAX_UV || w->dv_uv[j] < -DPV_CAL_DV_MAX_UV) return -3;
    }
    return cal_sum(c) == c->sum ? 0 : -4;
}

int dpv_cal_plan(const dpv_cfg_t *cfg, uint16_t peak_code, uint8_t half, uint8_t tag, dpv_cal_win_t *w)
{
    int32_t code = cfg->e_start, best = 0x7FFFFFFF, k0 = 0, ks, ke, d;
    uint32_t k;
    int st = dpv_cfg_check(cfg);
    if (st) return st;
    if (2u * half + 1u > DPV_CAL_MAX_PAIRS) return -5;
    for (k = 0; k < cfg->n_steps; k++, code += cfg->e_step) {
        d = code - (int32_t)peak_code; if (d < 0) d = -d;
        if (d < best) { best = d; k0 = (int32_t)k; }
    }
    ks = k0 - half; if (ks < 0) ks = 0;
    ke = k0 + half; if (ke > (int32_t)cfg->n_steps - 1) ke = (int32_t)cfg->n_steps - 1;
    w->base0 = (uint16_t)dpv_base_code(cfg, (uint16_t)ks);
    w->e_step = cfg->e_step;
    w->e_pulse = cfg->e_pulse;
    w->n = (uint8_t)(ke - ks + 1);
    w->tag = tag;
    for (k = 0; k < DPV_CAL_MAX_PAIRS; k++) w->dv_uv[k] = 0;
    return w->n;
}

static void dac_set(uint32_t base, uint32_t code)
{
    dpv_mmio_write(base + AFE2_DACVP_OFF, AFE2_DACVP_EN | (code & 0xFFFu));
}

int dpv_cal_measure(uint32_t base, dpv_cal_path_t path, uint32_t ref_uv, uint8_t lg_rep,
                    uint16_t park_code, dpv_cal_win_t *w, const dpv_cal_hooks_t *h)
{
    uint32_t j, r, nrep = 1u << lg_rep;
    int32_t lo = w->base0, hi, sum, dv;
    int st = 0;
    dpv_mmio_write(base + AFE2_MUX_OFF, path == DPV_CAL_PATH_ATP
                   ? AFE2_MUX(AFE2_ATPSEL_VPATTERN, AFE2_ADCSEL_TIA)
                   : AFE2_MUX(AFE2_ATPSEL_PARK, AFE2_ADCSEL_VPATTERN));
    for (j = 0; j < w->n; j++, lo += w->e_step) {
        hi = lo + w->e_pulse;
        sum = 0;
        for (r = 0; r < nrep; r++) {          /* A B B A */
            int32_t a1, b1, b2, a2;
            dac_set(base, (uint32_t)lo); a1 = h->read_uv(h->ctx, (uint16_t)lo);
            dac_set(base, (uint32_t)hi); b1 = h->read_uv(h->ctx, (uint16_t)hi);
            b2 = h->read_uv(h->ctx, (uint16_t)hi);
            dac_set(base, (uint32_t)lo); a2 = h->read_uv(h->ctx, (uint16_t)lo);
            sum += (b1 - a1) + (b2 - a2);
        }
        dv = asr_round(sum, lg_rep + 1u);      /* mean pulse, signed like e_pulse */
        if (w->e_pulse < 0) dv = -dv;
        dv -= (int32_t)ref_uv;
        if (dv > DPV_CAL_DV_MAX_UV) { dv = DPV_CAL_DV_MAX_UV; st = -6; }
        if (dv < -DPV_CAL_DV_MAX_UV) { dv = -DPV_CAL_DV_MAX_UV; st = -6; }
        w->dv_uv[j] = (int16_t)dv;
    }
    dac_set(base, park_code);
    dpv_mmio_write(base + AFE2_MUX_OFF, AFE2_MUX_RESET);
    return st;
}

int dpv_cal_add(dpv_cal_t *c, const dpv_cal_win_t *w)
{
    if (c->n_win >= DPV_CAL_MAX_WIN) return -1;
    c->win[c->n_win++] = *w;
    dpv_cal_seal(c);
    return 0;
}

int32_t dpv_cal_k_q16(const dpv_cal_t *c, int32_t d)
{
    /* S d 2^16 = d s_q28 / 2^12;  c2 d^2 2^16 = (d^2 / 2^12) c2_q40 / 2^12 */
    uint32_t d2 = uabs32(d) * uabs32(d);
    int32_t t1 = asr_round(d * (int32_t)c->s_q28, 12u);
    int32_t t2 = (int32_t)((((d2 + 2048u) >> 12) * c->c2_q40 + 2048u) >> 12);
    return t1 - t2;
}

int dpv_cal_correct(const dpv_cal_t *c, uint16_t base_code, int16_t e_pulse, int32_t *di)
{
    uint32_t i, j;
    for (i = 0; i < c->n_win; i++) {
        const dpv_cal_win_t *w = &c->win[i];
        int32_t code = w->base0;
        if (w->e_pulse != e_pulse) continue;
        for (j = 0; j < w->n; j++, code += w->e_step) {
            if (code == (int32_t)base_code) {
                *di -= mulq16(*di, dpv_cal_k_q16(c, w->dv_uv[j]));
                return 0;
            }
        }
    }
    return 1;
}

int dpv_cal_correct_k(const dpv_cal_t *c, const dpv_cfg_t *cfg, uint16_t k, int32_t *di)
{
    return dpv_cal_correct(c, (uint16_t)dpv_base_code(cfg, k), cfg->e_pulse, di);
}
