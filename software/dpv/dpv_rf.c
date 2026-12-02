/* VestaRV / Castalia: firmware-sequenced DPV with an R_F edge switch.
 * See dpv_rf.h for the protocol, the timing diagram and the register use. */
#include "dpv_rf.h"

void dpv_cfg_defaults(dpv_cfg_t *cfg)
{
    cfg->afe_base = AFE2_SITE_BASE(0);
    cfg->e_start = 0;
    cfg->e_step = 7;            /* 4.27 mV (12-bit DAC: 4 mV is not a code) */
    cfg->e_pulse = 82;          /* 50.05 mV                                 */
    cfg->n_steps = 1;
    cfg->t_period_us = 200000u;
    cfg->t_pulse_us = 50000u;
    cfg->t_sample_lead_us = DPV_SAMPLE_LEAD_US_DEFAULT;
    cfg->t_window_us = DPV_WINDOW_US_DEFAULT;
    cfg->rf_meas_n = DPV_RF_MEAS_N_DEFAULT;
    cfg->rf_edge_n = DPV_RF_EDGE_N_DEFAULT;
    cfg->edge_pre_us = DPV_EDGE_PRE_US_DEFAULT;
    cfg->edge_post_us = DPV_EDGE_POST_US_DEFAULT;
    cfg->edge_switch_en = 1;
}

int32_t dpv_base_code(const dpv_cfg_t *c, uint16_t k)
{
    return (int32_t)c->e_start + (int32_t)c->e_step * (int32_t)k;
}

uint32_t afe2_tia_word(uint16_t n)
{
    uint32_t t = n / 64u, r = n % 64u;
    if (n > AFE2_N_MAX) { t = 4u; r = 63u; }
    return (((1u << t) - 1u) << 6) | r;
}

int dpv_cfg_check(const dpv_cfg_t *c)
{
    int32_t lo, hi, b_last;
    uint32_t sw;
    if (c->rf_meas_n > AFE2_N_MAX || c->rf_edge_n > AFE2_N_MAX) return -1;
    if (c->n_steps == 0 || c->t_pulse_us == 0 || c->t_pulse_us >= c->t_period_us) return -3;
    /* the sampling window spans ts .. ts + W before its edge */
    sw = c->t_sample_lead_us + c->t_window_us;
    if (sw < c->t_sample_lead_us) return -2;   /* wrapped */
    if (c->edge_switch_en) {
        /* the low-code window must not reach either sampling window of a difference */
        if (c->edge_pre_us >= c->t_sample_lead_us) return -2;
        if (c->edge_post_us + sw > c->t_pulse_us) return -2;
        if (c->edge_post_us + sw > c->t_period_us - c->t_pulse_us) return -2;
    } else if (sw >= c->t_pulse_us || sw >= c->t_period_us - c->t_pulse_us) {
        return -2;
    }
    b_last = (int32_t)c->e_start + (int32_t)c->e_step * (int32_t)(c->n_steps - 1u);
    lo = c->e_start; hi = c->e_start;
    if (b_last < lo) lo = b_last;
    if (b_last > hi) hi = b_last;
    if (c->e_pulse < 0) lo += c->e_pulse; else hi += c->e_pulse;
    if (lo < 0 || hi > 4095) return -4;
    return 0;
}

/* prologue: settle the cell at e_start (itself an edge) */
static uint32_t n_pro(const dpv_cfg_t *c) { return c->edge_switch_en ? 3u : 2u; }
static uint32_t n_per(const dpv_cfg_t *c) { return c->edge_switch_en ? 8u : 4u; }
static uint32_t lg_per(const dpv_cfg_t *c) { return c->edge_switch_en ? 3u : 2u; }   /* no divide on rv32iac */

uint32_t dpv_event_count(const dpv_cfg_t *c)
{
    return n_pro(c) + n_per(c) * c->n_steps + 1u;   /* + END */
}

int dpv_event_get(const dpv_cfg_t *c, uint32_t i, dpv_event_t *ev)
{
    const uint32_t pre = c->edge_switch_en ? c->edge_pre_us : 0u;
    const uint32_t post = c->edge_post_us, T = c->t_period_us;
    const uint32_t tp = c->t_pulse_us, ts = c->t_sample_lead_us;
    const uint32_t W = c->t_window_us;
    uint32_t j, k, r, tb, tpe, tend;
    int32_t base, next;

    if (i >= dpv_event_count(c)) return -1;
    ev->k = 0;
    ev->t_end_us = 0;
    if (i < n_pro(c)) {
        static const dpv_ev_kind_t on[3] = { DPV_EV_RF_EDGE, DPV_EV_DAC, DPV_EV_RF_MEAS };
        static const dpv_ev_kind_t off[2] = { DPV_EV_RF_MEAS, DPV_EV_DAC };
        ev->kind = c->edge_switch_en ? on[i] : off[i];
        ev->t_us = (ev->kind == DPV_EV_DAC) ? pre :
                   (ev->kind == DPV_EV_RF_EDGE || !c->edge_switch_en) ? 0u : pre + post;
        ev->code = (ev->kind == DPV_EV_DAC) ? c->e_start :
                   (ev->kind == DPV_EV_RF_EDGE) ? c->rf_edge_n : c->rf_meas_n;
        ev->t_end_us = ev->t_us;
        return 0;
    }
    j = i - n_pro(c);
    k = j >> lg_per(c);
    r = j & (n_per(c) - 1u);
    tb = pre + k * T;            /* base step k starts (its DAC edge) */
    tpe = tb + T - tp;           /* pulse edge                        */
    tend = tb + T;               /* pulse end = next base edge        */
    if (k >= c->n_steps) {       /* END                               */
        ev->kind = DPV_EV_END; ev->k = (uint16_t)k; ev->code = c->rf_meas_n;
        ev->t_us = tb + (c->edge_switch_en ? post : 0u);
        ev->t_end_us = ev->t_us;
        return 0;
    }
    base = (int32_t)c->e_start + (int32_t)c->e_step * (int32_t)k;
    next = (k + 1u < c->n_steps) ? base + c->e_step : (int32_t)c->e_start;
    ev->k = (uint16_t)k;
    if (!c->edge_switch_en) r <<= 1;   /* legacy: events 0, 2, 4, 6 only */
    switch (r) {
    case 0: ev->kind = DPV_EV_SAMPLE_BASE;  ev->t_us = tpe - ts - W; ev->code = c->rf_meas_n; break;
    case 1: ev->kind = DPV_EV_RF_EDGE;      ev->t_us = tpe - pre;  ev->code = c->rf_edge_n; break;
    case 2: ev->kind = DPV_EV_DAC;          ev->t_us = tpe;        ev->code = (uint16_t)(base + c->e_pulse); break;
    case 3: ev->kind = DPV_EV_RF_MEAS;      ev->t_us = tpe + post; ev->code = c->rf_meas_n; break;
    case 4: ev->kind = DPV_EV_SAMPLE_PULSE; ev->t_us = tend - ts - W; ev->code = c->rf_meas_n; break;
    case 5: ev->kind = DPV_EV_RF_EDGE;      ev->t_us = tend - pre; ev->code = c->rf_edge_n; break;
    case 6: ev->kind = DPV_EV_DAC;          ev->t_us = tend;       ev->code = (uint16_t)next; break;
    default: ev->kind = DPV_EV_RF_MEAS;     ev->t_us = tend + post; ev->code = c->rf_meas_n; break;
    }
    ev->t_end_us = (ev->kind == DPV_EV_SAMPLE_BASE || ev->kind == DPV_EV_SAMPLE_PULSE) ? ev->t_us + W : ev->t_us;
    return 0;
}

int32_t dpv_mean_round(int64_t sum, uint32_t n)
{
    uint64_t u = sum < 0 ? 0u - (uint64_t)sum : (uint64_t)sum, q = 0, rem = 0;
    int b;
    if (n == 0) return 0;
    u += n >> 1;                                  /* round half away from zero */
    for (b = 63; b >= 0; b--) {
        rem = (rem << 1) | ((u >> b) & 1u);
        if (rem >= n) { rem -= n; q |= (uint64_t)1 << b; }
    }
    return sum < 0 ? -(int32_t)q : (int32_t)q;
}

/* Window: convert back to back from now (>= open) until t_end, at least once.
 * The close is fixed to the edge, so a late open only shortens the window.
 * Stopping rule: the window ends with the first conversion after which the
 * clock reads >= t_end (no conversion starts after a read at or past the close).
 * Rate (owner decision 2026-12-02): now_us costs about as much as a conversion
 * on the tiles (mtime / 24 through __udivsi3), so the clock is read once per
 * DPV_WIN_POLL_N conversions while the last block's duration, doubled, still
 * fits before the close, and after every conversion in the tail. The close is
 * then the per-conversion rule exactly, unless one block of DPV_WIN_POLL_N
 * conversions takes more than twice the previous one (a stall longer than the
 * tail, e.g. an ISR); the overrun is then at most DPV_WIN_POLL_N - 1
 * conversions, inside the t_sample_lead_us guard. */
static void window(const dpv_hooks_t *h, uint32_t t0, const dpv_event_t *ev)
{
    int64_t sum = 0;
    uint32_t n = 0, left = 1u, blk = 0u, el, el_prev = 0u, span = 0u;
    for (;;) {
        sum += h->convert(h->ctx);
        n++;
        if (--left != 0u) continue;
        el = (uint32_t)(h->now_us(h->ctx) - t0);
        if (el >= ev->t_end_us) break;
        /* span = estimated time of the next DPV_WIN_POLL_N conversions */
        if (blk == 1u) span = (el - el_prev) * DPV_WIN_POLL_N;
        else if (blk) span = el - el_prev;
        el_prev = el;
        left = (blk && ((ev->t_end_us - el) >> 1) > span) ? DPV_WIN_POLL_N : 1u;
        blk = left;
    }
    h->window_done(h->ctx, ev->k, ev->kind == DPV_EV_SAMPLE_PULSE, dpv_mean_round(sum, n), n);
}

static void apply(const dpv_cfg_t *c, const dpv_hooks_t *h, uint32_t t0, const dpv_event_t *ev)
{
    switch (ev->kind) {
    case DPV_EV_RF_EDGE:
    case DPV_EV_RF_MEAS:
        dpv_mmio_write(c->afe_base + AFE2_TIA_OFF, afe2_tia_word(ev->code));
        break;
    case DPV_EV_DAC:
        dpv_mmio_write(c->afe_base + AFE2_DACVP_OFF, AFE2_DACVP_EN | (ev->code & 0xFFFu));
        break;
    case DPV_EV_SAMPLE_BASE:
    case DPV_EV_SAMPLE_PULSE:
        if (c->t_window_us) window(h, t0, ev);
        else if (h->sample) h->sample(h->ctx, ev->k, ev->kind == DPV_EV_SAMPLE_PULSE);
        break;
    default:
        break;
    }
}

int dpv_run(const dpv_cfg_t *c, const dpv_hooks_t *h)
{
    dpv_event_t ev;
    uint32_t i, n, t0;
    int st = dpv_cfg_check(c);
    if (st) return st;
    if (!h->now_us || (c->t_window_us && (!h->convert || !h->window_done))) return -5;
    n = dpv_event_count(c);
    t0 = h->now_us(h->ctx);
    for (i = 0; i < n; i++) {
        dpv_event_get(c, i, &ev);
        while ((uint32_t)(h->now_us(h->ctx) - t0) < ev.t_us) { }
        apply(c, h, t0, &ev);
    }
    /* leave the ladder at the sampling code (END already waited out post) */
    dpv_mmio_write(c->afe_base + AFE2_TIA_OFF, afe2_tia_word(c->rf_meas_n));
    return 0;
}
