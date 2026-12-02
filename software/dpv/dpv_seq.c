/* VestaRV / Castalia: calibrated DPV sequence (sar_cal + dpv_cal + dpv_rf).
 * See dpv_seq.h. Integer only, no divide instruction. */
#include "dpv_seq.h"

static uint32_t uabs32(int32_t x) { return x < 0 ? 0u - (uint32_t)x : (uint32_t)x; }

static int32_t asr_round(int32_t x, unsigned sh)
{
    uint32_t u = uabs32(x);
    u = sh ? (u + (1u << (sh - 1u))) >> sh : u;
    return x < 0 ? -(int32_t)u : (int32_t)u;
}

/* n / d, unsigned, shift-subtract (one-time use: anchor gain) */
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

static void mux_set(uint32_t base, uint32_t atp, uint32_t adc)
{
    dpv_mmio_write(base + AFE2_MUX_OFF, AFE2_MUX(atp, adc));
}

static void dac_set(uint32_t base, const dpv_seq_hw_t *hw, uint16_t code)
{
    dpv_mmio_write(base + AFE2_DACVP_OFF, AFE2_DACVP_EN | (code & 0xFFFu));
    if (hw->settle) hw->settle(hw->ctx, code);
}

void dpv_seq_cfg_defaults(dpv_seq_cfg_t *c)
{
    uint8_t *p = (uint8_t *)c;
    uint32_t i;
    for (i = 0; i < sizeof(*c); i++) p[i] = 0;
    sar_cal_cfg_defaults(&c->sar);
    c->sar.joint = 1;
    c->half_steps = DPV_CAL_HALF_STEPS_DEF;
    c->lg_onchip = DPV_SEQ_LG_ONCHIP_DEF;
    c->park_code = 2048u;
    c->avdd_test_mv = 2500u;
}

int32_t dpv_seq_boxcar_q8(const dpv_seq_hw_t *hw, const sar_cal_t *sc, uint8_t lg)
{
    uint32_t i, n = 1u << (lg > 12u ? 12u : lg);   /* 4096 x 1023 x 256 < 2^31 */
    int32_t s = 0;
    for (i = 0; i < n; i++) {
        uint16_t code = (uint16_t)(hw->convert(hw->ctx) & 0x3FFu);
        s += sc ? sar_cal_apply_q8(sc, code) : (int32_t)code << 8;
    }
    return s;
}

/* ---- step 1 hooks: the sar_cal sweep on this site ------------------------ */
typedef struct { uint32_t base; const dpv_seq_hw_t *hw; } sweep_ctx_t;
static void sw_set_dac(void *ctx, uint16_t code) { sweep_ctx_t *s = ctx; dac_set(s->base, s->hw, code); }
static uint16_t sw_convert(void *ctx) { sweep_ctx_t *s = ctx; return s->hw->convert(s->hw->ctx); }
static int32_t sw_ref_dmm(void *ctx, uint16_t code) { sweep_ctx_t *s = ctx; return s->hw->dmm_uv(s->hw->ctx, code); }

/* ---- step 2 hooks ---------------------------------------------------------- */
static int32_t rd_dmm(void *ctx, uint16_t code) { const dpv_seq_hw_t *hw = ctx; return hw->dmm_uv(hw->ctx, code); }

/* uV of the mean reconstructed code: off_uv + mean_q8 * lsb_nv / 256 / 1000 */
int32_t dpv_seq_onchip_raw_uv(dpv_seq_onchip_t *o)
{
    int64_t nv = ((int64_t)dpv_seq_boxcar_q8(o->hw, o->sc, o->lg) * o->sc->lsb_nv);
    int64_t mag = nv < 0 ? -nv : nv;
    mag = (mag + ((int64_t)1 << (7 + o->lg))) >> (8 + o->lg);      /* mean, nV */
    mag = (mag * 1073742 + ((int64_t)1 << 29)) >> 30;               /* / 1000 -> uV */
    return o->sc->off_uv + (int32_t)(nv < 0 ? -mag : mag);
}
static int32_t rd_onchip(void *ctx, uint16_t code)
{
    dpv_seq_onchip_t *o = ctx;
    int32_t d = dpv_seq_onchip_raw_uv(o) - o->raw_lo;
    int64_t t = (int64_t)d * o->g_q16;
    (void)code;
    return o->lo_uv + (int32_t)((t + 32768) >> 16);
}

int dpv_seq_calibrate(uint32_t base, const dpv_seq_cfg_t *c, const dpv_seq_hw_t *hw,
                      const dpv_seq_marker_t *m, uint8_t n_markers, dpv_seq_work_t *wk,
                      sar_cal_t *sc, int32_t *dac_corr_nv, dpv_cal_t *dc)
{
    sweep_ctx_t sw;
    sar_cal_hooks_t sh;
    dpv_cal_hooks_t kh;
    dpv_seq_onchip_t oc;
    dpv_cal_win_t w;
    int st = 0, use_dmm, i;

    if (!c || !hw || !hw->convert || !wk || !sc || !dc || (n_markers && !m) || n_markers > DPV_SEQ_MAX_MARKERS)
        return DPV_SEQ_E_ARG;
    sar_cal_identity(sc);
    dpv_cal_init(dc);
    if (!c->no_sample) return DPV_SEQ_E_SAMPLE;
    use_dmm = hw->dmm_uv != 0;

    /* 1. SAR bit weights, V_PATTERN on ADC_MUX slot 5 (and ATP slot 3 for R2) */
    sw.base = base; sw.hw = hw;
    sh.set_dac = sw_set_dac; sh.convert = sw_convert; sh.ctx = &sw;
    sh.ref_uv = (c->sar_ref_dmm && use_dmm) ? sw_ref_dmm : 0;
    mux_set(base, sh.ref_uv ? AFE2_ATPSEL_VPATTERN : AFE2_ATPSEL_PARK, AFE2_ADCSEL_VPATTERN);
    if (sar_cal_run(&c->sar, &sh, &wk->acc, &wk->ws, sc, dac_corr_nv) != SAR_CAL_OK) {
        sar_cal_identity(sc);
        st |= DPV_SEQ_W_SAR;
    }
    dac_set(base, hw, c->park_code);
    dpv_mmio_write(base + AFE2_MUX_OFF, AFE2_MUX_RESET);

    /* 2. K5b, one window per marker */
    dc->avdd_test_mv = c->avdd_test_mv;
    if (use_dmm) {
        kh.read_uv = rd_dmm; kh.ctx = (void *)hw;
    } else if (st & DPV_SEQ_W_SAR) {
        n_markers = 0;
        st |= DPV_SEQ_W_NOK5B;
    } else {
        oc.hw = hw; oc.sc = sc; oc.lg = c->lg_onchip > 12u ? 12u : c->lg_onchip;
        oc.lo_uv = 0; oc.raw_lo = 0; oc.g_q16 = 65536;
        if (c->anchor_uv[1] > c->anchor_uv[0]) {
            int32_t r_lo, r_hi;
            mux_set(base, AFE2_ATPSEL_PARK, AFE2_ADCSEL_VPATTERN);
            dac_set(base, hw, DPV_SEQ_ANCHOR_LO); r_lo = dpv_seq_onchip_raw_uv(&oc);
            dac_set(base, hw, DPV_SEQ_ANCHOR_HI); r_hi = dpv_seq_onchip_raw_uv(&oc);
            dpv_mmio_write(base + AFE2_MUX_OFF, AFE2_MUX_RESET);
            if (r_hi > r_lo) {
                oc.g_q16 = (int32_t)udiv64((uint64_t)(uint32_t)(c->anchor_uv[1] - c->anchor_uv[0]) << 16,
                                           (uint64_t)(uint32_t)(r_hi - r_lo));
                oc.lo_uv = c->anchor_uv[0]; oc.raw_lo = r_lo;
            }
        }
        kh.read_uv = rd_onchip; kh.ctx = &oc;
    }
    for (i = 0; i < n_markers; i++) {
        if (dpv_cal_plan(m[i].cfg, m[i].peak_code, c->half_steps, m[i].tag, &w) <= 0) { st |= DPV_SEQ_W_PLAN; continue; }
        if (dpv_cal_measure(base, use_dmm ? DPV_CAL_PATH_ATP : DPV_CAL_PATH_ONCHIP, dc->ref_uv,
                            c->lg_rep, c->park_code, &w, &kh) != 0) { st |= DPV_SEQ_W_MEAS; continue; }
        (void)dpv_cal_add(dc, &w);
    }

    /* 3. table integrity */
    dpv_cal_seal(dc);
    if (dpv_cal_check(dc) != 0) { dpv_cal_init(dc); st |= DPV_SEQ_W_TABLE; }
    dac_set(base, hw, c->park_code);
    dpv_mmio_write(base + AFE2_MUX_OFF, AFE2_MUX_RESET);
    return st;
}

/* ---- readout --------------------------------------------------------------- */
void dpv_seq_sample(void *ctx, uint16_t k, int phase)
{
    dpv_seq_read_t *r = ctx;
    int32_t s = dpv_seq_boxcar_q8(r->hw, r->sc, r->lg_box);
    if (phase == 0) { r->base_sum = s; return; }
    {
        int32_t di = asr_round(r->base_sum - s, r->lg_box > 12u ? 12u : r->lg_box);
        if (r->dc && dpv_cal_correct_k(r->dc, r->cfg, k, &di) != 0) r->n_uncov++;
        if (r->di_q8 && k < r->cfg->n_steps) r->di_q8[k] = di;
    }
}

static int32_t lut_ref(const sar_cal_t *sc, uint32_t c)
{
    return sc ? sar_cal_apply_q8(sc, (uint16_t)c) : (int32_t)(c << 8);
}

int dpv_seq_lut_build(const sar_cal_t *sc, int16_t *lut)
{
    uint32_t c;
    int st = 0;
    for (c = 0; c < DPV_SEQ_LUT_N; c++) {
        int32_t d = lut_ref(sc, c) - (int32_t)(c << 8);
        if (d > 32767 || d < -32768) { st = -1; d = 0; }
        lut[c] = (int16_t)d;
    }
    return st;
}

int32_t dpv_seq_lut_check(const sar_cal_t *sc, const int16_t *lut)
{
    uint32_t c;
    for (c = 0; c < DPV_SEQ_LUT_N; c++)
        if ((int32_t)(c << 8) + lut[c] != lut_ref(sc, c)) return (int32_t)c;
    return -1;
}

int32_t dpv_seq_convert(void *ctx)
{
    dpv_seq_read_t *r = ctx;
    uint16_t code = (uint16_t)(r->hw->convert(r->hw->ctx) & 0x3FFu);
    if (r->lut_d) return ((int32_t)code << 8) + r->lut_d[code];
    return r->sc ? sar_cal_apply_q8(r->sc, code) : (int32_t)code << 8;
}

void dpv_seq_window_done(void *ctx, uint16_t k, int phase, int32_t mean_q8, uint32_t n)
{
    dpv_seq_read_t *r = ctx;
    if (n < r->n_min) r->n_min = n;
    if (phase == 0) { r->base_sum = mean_q8; return; }
    {
        int32_t di = r->base_sum - mean_q8;
        if (r->dc && dpv_cal_correct_k(r->dc, r->cfg, k, &di) != 0) r->n_uncov++;
        if (r->di_q8 && k < r->cfg->n_steps) r->di_q8[k] = di;
    }
}

uint32_t dpv_seq_now_us(void *ctx)
{
    dpv_seq_read_t *r = ctx;
    return r->now_us(r->hw->ctx);
}
