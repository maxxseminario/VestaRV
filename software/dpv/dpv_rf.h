/* VestaRV / Castalia: firmware-sequenced DPV with an R_F edge switch.
 *
 * Differential pulse voltammetry on one AFE2 site, with the TIA feedback ladder
 * switched to a low code around every potential edge (fix 6 of
 * char_20261126_checks/dpv_residual.md, verified on the real anatop_tia_rprog
 * ladder in char_20261127_dpvfix/RUNLOG.md).
 *
 * Why: each 50 mV edge pushes ~10 nC into C_dl plus the faradaic charge. At the
 * 560 kOhm sampling code A2 can return only ~2.2 uA, so it rails for 3-17 ms and
 * the electrode sees the step late; the delay scales with R_F (+/-35 % over
 * process) and no gain calibration removes it. Holding N = 1 (24 kOhm) from
 * edge_pre_us before to edge_post_us after each edge lets A2 return ~50 uA, so the
 * edge settles in < 0.5 ms. Samples are always taken at rf_meas_n, so the K3 gain
 * constant of that code stays the only gain calibration.
 *
 * Register use (afe2.rdl, site base 0x6C00 + 0x100*site):
 *   +0x0C AFExTIA   THEN[9:6] RESEN[5:0], N = RESEN + 64*popcount(THEN)
 *   +0x10 AFExDACVP VPEN[12] VP[11:0] (610.35 uV/code)
 * The converter itself (CR/DATA/MUX) is driven through the sample callback, so
 * this module does not depend on how the caller triggers and reads the SAR.
 *
 * Timing, per period k (t_b = start of base step k, T = t_period_us,
 * tp = t_pulse_us, ts = t_sample_lead_us, W = t_window_us, t_p = t_b + T - tp):
 *   t_p - ts - W      SAMPLE base opens  (RF = meas)
 *   t_p - ts          SAMPLE base closes
 *   t_p - pre         RF <- edge code
 *   t_p               DACVP <- base_k + pulse
 *   t_p + post        RF <- meas code
 *   t_b + T - ts - W  SAMPLE pulse opens (RF = meas)
 *   t_b + T - ts      SAMPLE pulse closes
 *   t_b + T - pre     RF <- edge code
 *   t_b + T           DACVP <- base_{k+1}   (last period: back to e_start, see dpv_rf.c)
 *   t_b + T + post    RF <- meas code
 * Defaults: T 200 ms, tp 50 ms, ts 5 ms, W 30 ms, pre 1 ms, post 4 ms, so the
 * pulse window is t_p + 15 ms .. t_p + 45 ms (11 ms after the low code ends) and
 * the base window t_p - 35 ms .. t_p - 5 ms.
 *
 * Sampling window (W > 0, the default 30 ms): each sample is the mean of every
 * SAR conversion taken back to back from window open to window close
 * (hooks.convert, as fast as the loop runs: ~2700-4100 on a tile, see
 * DPV_WINDOW_N_MIN_30MS; the clock is read once per DPV_WIN_POLL_N conversions
 * away from the close, see dpv_rf.c window()).
 * The difference of two W-long windows tp apart is what sets the noise:
 * sigma_dI = 209 pA typ / 243 pA ss on the V3 channel at W = 30 ms, against
 * 965 / 1123 pA at 5 ms and 17 nA for a point sample (A7 study,
 * ~/work/chip_docs/backlog_out/A7). The close is anchored to the edge, so a
 * late open only shortens the window; the count n goes to hooks.window_done.
 * W = 0 keeps the legacy point sample (hooks.sample at the close time).
 *
 * Events run strictly in this order. Late service (ISR latency) can only shorten
 * the pre-edge lead or the window; it cannot put a DAC edge outside the low-code
 * window or a conversion inside it, because each event waits for its predecessor.
 */
#ifndef DPV_RF_H
#define DPV_RF_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define AFE2_SITE_BASE(s)   (0x6C00u + 0x100u * (uint32_t)(s))
#define AFE2_TIA_OFF        0x0Cu
#define AFE2_DACVP_OFF      0x10u
#define AFE2_DACVP_EN       (1u << 12)
#define AFE2_N_MAX          319u

/* AFExMUX (+0x1C): ATPSEL[7:4] test-port select, ADCSEL[3:0] converter select.
 * Slot numbers are the anatop_pixel schematic's (every netlist written after
 * 2026-09-23: ADC_MUX A<5> = V_PATTERN, A<8> = ATP; ATP_MUX A<3> = V_PATTERN).
 * afe2.rdl carries the same map since 2026-11-29 (CALINT; before, its prose
 * held the stale 2026-08-24 map "2 = DAC, 4 = test port"). ATPSEL = 0xF parks a site
 * off the shared ATP pad (sites 0/1 share ATP0, 2/3 share ATP1). */
#define AFE2_MUX_OFF            0x1Cu
#define AFE2_MUX(atp, adc)      ((((uint32_t)(atp) & 0xFu) << 4) | ((uint32_t)(adc) & 0xFu))
#define AFE2_ADCSEL_TIA         0u
#define AFE2_ADCSEL_VPATTERN    5u
#define AFE2_ATPSEL_VPATTERN    3u
#define AFE2_ATPSEL_PARK        0xFu
#define AFE2_MUX_RESET          AFE2_MUX(AFE2_ATPSEL_PARK, AFE2_ADCSEL_TIA)

/* Defaults = the verified configuration (dpv_residual.md fix 6). */
#define DPV_RF_MEAS_N_DEFAULT     90u    /* 18k + 6k*90 = 558 kOhm      */
#define DPV_RF_EDGE_N_DEFAULT      1u    /* 24 kOhm                     */
#define DPV_EDGE_PRE_US_DEFAULT  1000u
#define DPV_EDGE_POST_US_DEFAULT 4000u
#define DPV_SAMPLE_LEAD_US_DEFAULT 5000u
#define DPV_WINDOW_US_DEFAULT   30000u   /* sampling window, B-CH-4 basis   */
/* Conversions must be spread evenly over the window, back to back, at an interval
 * of at most 12 us: sigma_dI (V3, 30 ms) is 211 / 231 / 254 pA typ at 4.6 / 14 / 20 us
 * and 269 pA at 14 us in the worst c15 corner (ss/ss, 2.125 V, 85 C), against 273 pA
 * (char_20261129_dpv_w30/noise); with mismatch (char_20261202_gaps, MC n = 100) 14 us
 * puts 12 % of worst-corner samples over 273 pA and 12 us none (max 272.0 pA), so the
 * limit is 12 us. A window with fewer conversions than this did not meet it;
 * dpv_seq_read_t.n_min reports the fewest per window. On the tiles the window loop
 * runs 7.35 / 9.57 / 11.30 us per conversion at AFExCR.CLKDIV 0 / 1 / 2 (mclk 24 MHz,
 * dpv_seq rate table, DPV_WIN_POLL_N; RTL rv32ui-p-dpvrat, 2 ms window = upper bound). */
#define DPV_WINDOW_N_MIN_30MS    2500u   /* 30 ms / 12 us                    */
/* DPV operating point (owner decision 2026-12-02): AFExCR.CLKDIV = 0, i.e. f_sar = mclk / 2
 * = 12 MHz and 7.35 us per window conversion on a tile (>= 4080 per 30 ms). At that
 * interval sigma_dI (V3, 30 ms) is 215 pA typ, 249 pA ss and 251 pA in the worst c15
 * corner, and mismatch MC (n = 200 / 100) keeps every sample below 261 pA (interpolated
 * between the 6 and 8 us kernels of char_20261202_gaps/x/noisemc.json). This library does
 * not write AFExCR (the convert hook owns the converter): the caller must program
 * AFExCR.CLKDIV = DPV_SAR_CLKDIV on the site before dpv_run() in window mode. CLKDIV 1 / 2
 * still meet the 12 us limit but are characterisation settings, not the operating point. */
#define DPV_SAR_CLKDIV           0u
/* window(): conversions per clock read away from the close (power of two). */
#define DPV_WIN_POLL_N           8u

typedef enum {
    DPV_EV_RF_EDGE = 0,   /* write the low (edge) code   */
    DPV_EV_DAC,           /* write the potential code    */
    DPV_EV_RF_MEAS,       /* write the sampling code     */
    DPV_EV_SAMPLE_BASE,   /* sample 1 of difference k    */
    DPV_EV_SAMPLE_PULSE,  /* sample 2 of difference k    */
    DPV_EV_END
} dpv_ev_kind_t;

typedef struct {
    uint32_t t_us;        /* offset from run start (SAMPLE: window open) */
    uint32_t t_end_us;    /* SAMPLE: window close (= t_us for W = 0); others = t_us */
    dpv_ev_kind_t kind;
    uint16_t k;           /* period index                 */
    uint16_t code;        /* DAC code or R_F code N       */
} dpv_event_t;

typedef struct dpv_cfg {
    uint32_t afe_base;          /* AFE2_SITE_BASE(site)                          */
    uint16_t e_start;           /* DACVP code of the first base step             */
    int16_t  e_step;            /* base increment per period, codes (signed)     */
    int16_t  e_pulse;           /* pulse amplitude, codes (signed)               */
    uint16_t n_steps;           /* number of periods (= differences)             */
    uint32_t t_period_us;       /* T, e.g. 200000                                */
    uint32_t t_pulse_us;        /* tp, e.g. 50000                                */
    uint32_t t_sample_lead_us;  /* ts: each sample window closes this long before its edge */
    uint32_t t_window_us;       /* W: sampling window length, 0 = point sample   */
    uint16_t rf_meas_n;         /* sampling code (K3 calibrated), default 90     */
    uint16_t rf_edge_n;         /* edge code, default 1                          */
    uint32_t edge_pre_us;       /* low code starts this long before each edge    */
    uint32_t edge_post_us;      /* and ends this long after it                   */
    uint8_t  edge_switch_en;    /* 0 = legacy behaviour (rf_meas_n throughout)   */
} dpv_cfg_t;

/* Fills cfg with the bench protocol (T 200 ms, tp 50 ms, ts 5 ms, W 30 ms) and
 * the default edge window; the caller sets afe_base, e_start, e_step, e_pulse,
 * n_steps. */
void dpv_cfg_defaults(dpv_cfg_t *cfg);

/* 0 = valid. Negative = which constraint failed:
 *  -1 code out of range, -2 the low-code window reaches a sampling window
 *  (pre >= ts, or post + ts + W > tp or > T - tp; without the edge switch
 *  ts + W >= tp or >= T - tp), -3 tp >= T or zero lengths, -4 DAC code
 *  leaves 0..4095.                                                            */
int dpv_cfg_check(const dpv_cfg_t *cfg);

/* DAC code of base step k: e_start + e_step * k (no range check; dpv_cfg_check
 * guarantees 0..4095 for k < n_steps). Needs libgcc __mulsi3 on rv32iac. */
int32_t dpv_base_code(const dpv_cfg_t *cfg, uint16_t k);

/* AFExTIA word for ladder code n (0..319): RESEN = n % 64, THEN = n / 64 low bits. */
uint32_t afe2_tia_word(uint16_t n);

/* Number of events in a run and the i-th one (deterministic, no table). */
uint32_t dpv_event_count(const dpv_cfg_t *cfg);
int dpv_event_get(const dpv_cfg_t *cfg, uint32_t i, dpv_event_t *ev);

/* Platform hooks. now_us: free-running microsecond counter (wraps at 2^32).
 * k = difference index, phase 0 = base, 1 = pulse.
 * Window mode (cfg W > 0), both required:
 *   convert: one conversion on SARADC_SEL = TIA output, returned in the
 *            caller's units (e.g. Q8 SAR LSB after sar_cal_apply_q8);
 *   window_done: the window's mean of those values, rounded to the nearest
 *            unit, and the number of conversions n (>= 1).
 * Point mode (W = 0): sample: trigger one conversion and store it. */
typedef struct {
    uint32_t (*now_us)(void *ctx);
    void (*sample)(void *ctx, uint16_t k, int phase);
    void *ctx;
    int32_t (*convert)(void *ctx);
    void (*window_done)(void *ctx, uint16_t k, int phase, int32_t mean, uint32_t n);
} dpv_hooks_t;

/* Blocking reference sequencer: executes every event at its time, in order.
 * Returns dpv_cfg_check() status, -5 if a hook the mode needs is NULL, or 0.
 * Leaves RF at rf_meas_n and DACVP at e_start on exit. */
int dpv_run(const dpv_cfg_t *cfg, const dpv_hooks_t *hooks);

/* round(sum / n), shift-subtract (rv32iac has no divide); n = 0 returns 0. */
int32_t dpv_mean_round(int64_t sum, uint32_t n);

/* Register write hook. Firmware build: volatile MMIO. Host test: overridden. */
#ifdef DPV_HOST_TEST
void dpv_mmio_write(uint32_t addr, uint32_t val);
#else
static inline void dpv_mmio_write(uint32_t addr, uint32_t val)
{
    *(volatile uint32_t *)(uintptr_t)addr = val;
}
#endif

#ifdef __cplusplus
}
#endif
#endif /* DPV_RF_H */
