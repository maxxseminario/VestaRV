/* VestaRV / Castalia: per-channel EIS transfer calibration (phase and gain vs frequency).
 *
 * Why. The EIS reading Zm = -(V_RE / V_OUT) Zf, with Zf = Rf / (1 + j w Rf C_F)
 * (Rf measured at dc, C_F = 22 pF nominal), leaves the TIA loop and C_F mismatch
 * in the result. At the c15 ss/ss/ss 2.25 V 85 C corner the phase error at
 * 5 kHz is 0.81 deg (0.825 deg at 2.125 V) against the 0.573 deg budget.
 * The channel is linear, and to first order in 1/A
 *     Zm = kappa (Z + (Z + Zf) / A)  =  a Z + b,
 * an affine map in Z per frequency (kappa = C_F mismatch, A = TIA open-loop
 * gain), so two known references fix it:
 *     a = (mA - mB) / (ZA - ZB),  b = mA - a ZA;  in use  Z = g Zm - o,
 *     g = 1/a,  o = b/a.
 * A single reference cannot: the loop term scales with the noise gain
 * 1 + Zf/|Z|, so one reference over- or under-corrects loads of other |Z|.
 *
 * What. At test, with references RA (1 kOhm) and RB (11 kOhm) on the site's
 * electrode pins (RE to WE, CE to RE through the cell model's 1 kOhm), measure
 * both through the normal EIS acquisition at each calibration frequency
 * (default 1 kHz, 5 kHz, 20 kHz) at TIA code 0 and store (g, o) per node.
 * In use, eis_cal_apply() interpolates g and o linearly in f between nodes
 * and returns g Zm - o. Below the first node the real parts are held and the
 * imaginary parts scale with f to 0 at dc (the channel has real coefficients:
 * real parts are even in f, imaginary parts odd; Re o is the dc loop-gain
 * term Zf/A0). Above the last node the last segment is extrapolated up to
 * EIS_CAL_EXTRAP_NUM/DEN times the top node.
 * Only the calibrated code (0) is corrected: gain ranging selects higher codes
 * below 16 Hz only, where the uncorrected error is < 0.01 deg (c15).
 *
 * Test-jig conditions (each is a measured sensitivity, RUNLOG section 5):
 *   - zero dc current through the references while measuring: code-0 Rf (switch
 *     Ron) moves with the V_OUT dc level, 0.08 deg and 0.25 % per uA in RA.
 *     Put >= 470 uF in series with each reference (0.34 Ohm at 1 kHz, in ZA/ZB
 *     at its nominal value), or null the cell current with the zero trim first.
 *   - reference values known to 0.01 % (0.1 % opposite errors cost 0.076 deg);
 *     RB parallel capacitance known to 1 pF (3 pF unknown costs 0.05 deg).
 *   - a fixed V_RE/V_OUT sampling skew is a per-frequency factor on Zm and is
 *     absorbed by a.
 *
 * Evidence (~/chips/castalia/simruns/char_20261129_eis_cal/RUNLOG.md), c15 corner
 * set, 5 loads, gain-ranged, Rf at dc in situ (eis.csv method), worst |Z| / phase:
 *                     <= 5.05 kHz           <= 20 kHz
 *   uncorrected       0.774 %  0.825 deg    1.21 %  3.16 deg
 *   cal at test       0.208 %  0.074 deg    0.225 % 0.219 deg
 *     (2.5 V 37 C on each process point, applied over 2.125..2.875 V, 0..85 C)
 *   cal in situ       0.056 %  0.015 deg    0.107 % 0.015 deg
 * At the span low end (340 Ohm) cal at test leaves 0.76 % / 0.17 deg to 5.05 kHz.
 *
 * Formats: impedance in mOhm, complex int32 (code-0 span 236 Ohm..151 kOhm;
 * |Z| < 2.1 MOhm); g in Q30; o in mOhm; f in mHz. Apply path is integer only,
 * no divide (libgcc __muldi3). The fit (test time) uses double (libgcc
 * soft-float). Storage: 24-byte header + 24 bytes per node, 96 bytes per
 * channel with the default three nodes. */
#ifndef EIS_CAL_H
#define EIS_CAL_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define EIS_CAL_MAGIC        0x4543u    /* "EC" */
#define EIS_CAL_VERSION      1u
#define EIS_CAL_MAX_NODES    4u
#define EIS_CAL_NODES_DEF    3u
#define EIS_CAL_F0_MHZ_DEF   1000000u   /* 1 kHz   */
#define EIS_CAL_F1_MHZ_DEF   5000000u   /* 5 kHz   */
#define EIS_CAL_F2_MHZ_DEF   20000000u  /* 20 kHz  */
#define EIS_CAL_RA_MOHM_DEF  1000000    /* 1 kOhm  */
#define EIS_CAL_RB_MOHM_DEF  11000000   /* 11 kOhm */
#define EIS_CAL_EXTRAP_NUM   3u         /* apply up to 3/2 x the top node (30 kHz default) */
#define EIS_CAL_EXTRAP_DEN   2u
#define EIS_CAL_G_TOL_Q30    (1 << 27)  /* |g - 1| <= 0.125 per component, else the table is rejected */
#define EIS_CAL_O_MAX_MOHM   2000000    /* |o| <= 2 kOhm per component */

typedef struct { int32_t re, im; } eis_z_t;          /* mOhm */

typedef struct {
    uint32_t f_mhz;         /* node frequency, mHz, strictly increasing          */
    uint32_t inv_span;      /* round(2^40 / (f_k - f_{k-1})), f_{-1} = 0          */
    int32_t  g_re, g_im;    /* g = 1/a, Q30                                       */
    int32_t  o_re, o_im;    /* o = b/a, mOhm                                      */
} eis_cal_node_t;

typedef struct {
    uint16_t magic;
    uint8_t  version;
    uint8_t  n;             /* nodes, 1..EIS_CAL_MAX_NODES                        */
    uint16_t code;          /* TIA code the table applies to (0)                  */
    uint16_t avdd_test_mv;  /* record: AVDD at calibration                        */
    int16_t  temp_test_dc;  /* record: temperature at calibration, 0.1 C          */
    uint16_t rsvd;
    int32_t  ra_mohm;       /* record: reference values used                      */
    int32_t  rb_mohm;
    uint16_t sum;           /* Fletcher-16 over every other field (eis_cal_seal)  */
    uint16_t rsvd2;
    eis_cal_node_t node[EIS_CAL_MAX_NODES];
} eis_cal_t;

/* Empty table (n = 0, sealed): eis_cal_apply() reports every point uncovered. */
void eis_cal_init(eis_cal_t *cal);

/* Node from one pair of reference measurements at f_mhz: true and measured
 * impedance of each reference, mOhm. Returns 0, -1 (references not distinct)
 * or -2 (|g - 1| or |o| out of range: broken channel or wrong reference). */
int eis_cal_fit_node(uint32_t f_mhz, eis_z_t za_true, eis_z_t za_meas,
                     eis_z_t zb_true, eis_z_t zb_meas, eis_cal_node_t *nd);

/* Append a node (f above the last one) and recompute inv_span; returns 0,
 * -1 table full, -3 frequency not increasing. Re-seals. */
int eis_cal_add(eis_cal_t *cal, const eis_cal_node_t *nd);

/* Test-time sequence. select(ctx, r) attaches reference r (0 = RA, 1 = RB) to
 * the site's electrode pins (tester relay) and waits for it to settle;
 * measure(ctx, f_mhz, code, &zm) runs the normal EIS acquisition at that
 * frequency and TIA code and returns Zm (the Rf, C_F-pole-restored reading,
 * mOhm), 0 on success. */
typedef struct {
    void (*select)(void *ctx, int ref);
    int  (*measure)(void *ctx, uint32_t f_mhz, uint16_t code, eis_z_t *zm);
    void *ctx;
} eis_cal_hooks_t;

typedef struct {
    uint8_t  n;                          /* nodes, default 3                      */
    uint8_t  lg_rep;                     /* 2^lg_rep ABBA cycles per node          */
    uint16_t code;                       /* default 0                              */
    uint32_t f_mhz[EIS_CAL_MAX_NODES];   /* default 1 kHz, 5 kHz, 20 kHz           */
    eis_z_t  za, zb;                     /* reference values (calibrated), mOhm    */
    uint16_t avdd_test_mv;
    int16_t  temp_test_dc;
} eis_cal_cfg_t;

void eis_cal_cfg_defaults(eis_cal_cfg_t *c);

/* Per node: A B B A, 2^lg_rep times (cancels linear drift), averaged, then
 * eis_cal_fit_node. Leaves reference A selected. Returns 0, the failing
 * node's negative fit/add code, or -4 if a measure hook failed. On failure the
 * table is left empty (init). */
int eis_cal_run(const eis_cal_cfg_t *c, const eis_cal_hooks_t *h, eis_cal_t *cal);

void eis_cal_seal(eis_cal_t *cal);

/* 0 = usable. -1 magic/version, -2 n or node order, -3 g/o out of range,
 * -4 checksum. Call once after loading the table from flash. */
int eis_cal_check(const eis_cal_t *cal);

/* Corrects *z (mOhm, measured at f_mhz with TIA code `code`) in place:
 * 0 corrected; 1 not covered (code differs, empty table, or f above
 * EIS_CAL_EXTRAP_NUM/DEN x the top node), *z unchanged. */
int eis_cal_apply(const eis_cal_t *cal, uint32_t f_mhz, uint16_t code, eis_z_t *z);

/* Interpolated (g Q30, o mOhm) at f_mhz (exposed for tests); same return as apply. */
int eis_cal_coef(const eis_cal_t *cal, uint32_t f_mhz, eis_z_t *g_q30, eis_z_t *o);

#ifdef __cplusplus
}
#endif
#endif /* EIS_CAL_H */
