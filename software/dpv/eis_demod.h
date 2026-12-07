/* VestaRV / Castalia: EIS I/Q demodulation in firmware (channel hart, rv32iac_zmmul).
 *
 * What. EIS on Castalia is the ordinary potentiostat driven by a two-code square wave on
 * the potential DAC (owner decision 2026-09-05: no EIS hardware). The converter samples
 * v_RE and v_OUT, and this file turns the samples into the impedance:
 *     I = (2/N) sum x[k] cos(2 pi k / P),   Q = (2/N) sum x[k] sin(2 pi k / P)
 * over N = P M samples (M whole periods of P samples), phasor V = I - j Q (so a sample
 * sequence a cos(2 pi k / P + phi) gives V = a e^{j phi}), then
 *     Zm = -(V_RE / V_OUT) Zf,   Zf = Rf / (1 + j w Rf C_F),   Z = g Zm - o  (eis_cal_apply).
 *
 * Excitation and sampling (AFE2 site, afe2.rdl). The site's swap engine makes the square
 * wave: with CR.CONT and CR.SWAPEN set, A_Dac_Vp alternates DACVP.VP / SWAP.VP2 every
 * SWAP.PERIOD + 1 conversions, counted at conversion boundaries, and START restarts the
 * count in phase 0. So the excitation period is exactly P = 2 (PERIOD + 1) conversions and
 * every sweep starts at the same excitation phase: the sampling is coherent by construction,
 * and a v_RE sweep and a v_OUT sweep (one converter per site, ADCSEL switched between them)
 * see the same excitation phase at sample k. The firmware never schedules an edge.
 * Conversion period 2 (CLKDIV + 1)(16 + SAMPLESTEP) mclk; f = f_mclk / (period P).
 *
 * Demodulation. The reference is a full-period table of P (cos, sin) pairs in Q15, built per
 * frequency from a 257-entry quarter-wave Q15 sine (linear interpolation) at the exact phases
 * floor(k 2^32 / P). Entries k and k + P/2 are exact negatives (P is even), so each table
 * sums to zero over a period: a dc level (and the code offset) contributes exactly nothing
 * over whole periods. Harmonics of the excitation at bins 2..P-2 are orthogonal to the
 * reference over whole periods (to the table's Q15 quantisation); a square wave's harmonics
 * that alias onto bin 1 are part of the sampled signal itself, so the exact expectation for a
 * sampled square wave of half step h is |V| = (4 h / P) / sin(pi / P) (-> 4 h / pi for large P),
 * phase 90 deg + 180/P deg for a low-then-high period (the swap engine order).
 * Inner loop: x = code - 512, two 16x16 multiplies into int32 partial sums, folded into int64
 * every 128 samples (|x| <= 512, |c| <= 32767: 128 products cannot overflow). No divide.
 * Finish: one 64-bit divide per I and Q (normalisation), the complex ratio with a 64-bit
 * two-step divide, Zf (one divide per component), Zm, eis_cal_apply. Integer only.
 *
 * Formats: I/Q in converter codes, Q16 (int32); ratio V_RE / V_OUT in Q30 (int64);
 * impedance in mOhm (eis_z_t, as eis_cal); f in mHz; Rf in mOhm; C_F in aF.
 *
 * Limits. P even, EIS_DEMOD_P_MIN..EIS_DEMOD_P_MAX, and the caller's table holds P pairs
 * (4 P bytes). Low frequencies take a slower conversion rate (CLKDIV 15, SAMPLESTEP 15:
 * 24.2 kS/s at mclk 24 MHz, so f >= 47 Hz with a 512-pair table); below that, decimation is
 * not implemented here. N = P M <= 2^24. Evidence and measured cost: README.md (EIS
 * demodulation) and verification/isa/tests/eisdemo. */
#ifndef EIS_DEMOD_H
#define EIS_DEMOD_H

#include <stdint.h>
#include "eis_cal.h"

#ifdef __cplusplus
extern "C" {
#endif

#define EIS_DEMOD_A        32767       /* table amplitude (Q15)                              */
#define EIS_DEMOD_MID      512         /* converter mid code, subtracted from every sample   */
#define EIS_DEMOD_P_MIN    4u
#define EIS_DEMOD_P_MAX    4096u
#define EIS_DEMOD_N_MAX    (1u << 24)
#define EIS_DEMOD_CHUNK    128u        /* int32 partial-sum length (overflow bound)          */
#define EIS_DEMOD_CF_AF    22000000u   /* C_F = 22 pF nominal, attofarad                      */

/* AFE2 site registers used by the acquisition (afe2.rdl, site s at 0x6C00 + 0x100 s). */
#define EIS_AFE2_CR        0x00u
#define EIS_AFE2_SR        0x04u
#define EIS_AFE2_DATA      0x08u
#define EIS_AFE2_DACVP     0x10u
#define EIS_AFE2_MUX       0x1Cu
#define EIS_AFE2_SWAP      0x20u
#define EIS_AFE2_CR_EN     (1u << 0)
#define EIS_AFE2_CR_CONT   (1u << 1)
#define EIS_AFE2_CR_START  (1u << 2)
#define EIS_AFE2_CR_SWAPEN (1u << 7)
#define EIS_AFE2_CR_SSTEP(s)  ((uint32_t)(s) << 8)
#define EIS_AFE2_CR_CLKDIV(c) ((uint32_t)(c) << 12)
#define EIS_AFE2_SR_BUSY   (1u << 0)
#define EIS_AFE2_SR_DRDY   (1u << 1)
#define EIS_AFE2_SR_OVF    (1u << 2)
#define EIS_AFE2_SR_TO     (1u << 4)
#define EIS_AFE2_DATA_VALID (1u << 15)
#define EIS_AFE2_DATA_PH   (1u << 14)

typedef struct { int16_t c, s; } eis_demod_cs_t;          /* Q15 cos, sin of one sample      */

typedef struct {
    uint32_t p;                 /* samples per excitation period (even)                      */
    eis_demod_cs_t *t;          /* p entries                                                  */
} eis_demod_ref_t;

typedef struct {
    int64_t sc, ss;             /* sum x cos, sum x sin (x centred, Q15 table)                */
    uint32_t n;                 /* samples accumulated                                         */
    uint32_t k;                 /* next table index (phase), 0..p-1                            */
} eis_demod_acc_t;

typedef struct { int32_t i, q; } eis_demod_iq_t;           /* converter codes, Q16             */
typedef struct { int64_t re, im; } eis_demod_q30_t;         /* complex Q30                      */

/* Q15 sine of the phase u (2^32 = one turn): quarter-wave table, linear interpolation.
 * Exactly odd about u = 2^31: qsin(u + 2^31) = -qsin(u). */
int16_t eis_demod_qsin(uint32_t u);

/* Full-period reference for p samples per period into buf (p entries). 0, or -1 if p is odd
 * or outside EIS_DEMOD_P_MIN..EIS_DEMOD_P_MAX. */
int eis_demod_ref_build(eis_demod_ref_t *ref, eis_demod_cs_t *buf, uint32_t p);

void eis_demod_acc_init(eis_demod_acc_t *acc);

/* Accumulate n raw converter codes (10 bit, mid 512) continuing at acc->k. */
void eis_demod_accumulate(eis_demod_acc_t *acc, const eis_demod_ref_t *ref,
                          const uint16_t *code, uint32_t n);

/* One sweep on an AFE2 site: MUX = mux, then CR = cr | CONT | START (cr carries EN, SWAPEN,
 * CLKDIV, SAMPLESTEP; DACVP, SWAP and the TIA are the caller's), discard `skip` conversions,
 * accumulate `periods` whole periods from table index 0, stop (CR = cr), drain.
 * Returns 0; -1 FIFO overflow or READY timeout during the sweep (samples lost: the result
 * is void); -2 the converter stopped delivering (no conversion within ~2^20 polls).
 * acc is initialised here. The loop reads DATA (VALID) and pops with a write-1 to SR.DRDY;
 * it must keep up with the conversion rate (the 4-deep FIFO absorbs jitter only). */
int eis_demod_afe2_sweep(uint32_t base, uint32_t cr, uint32_t mux, uint32_t skip,
                         uint32_t periods, const eis_demod_ref_t *ref, eis_demod_acc_t *acc);

/* I, Q (converter codes, Q16) of an accumulation: I = 2 sc / (N A), Q = 2 ss / (N A).
 * 0, or -1 if n == 0. */
int eis_demod_iq(const eis_demod_acc_t *acc, eis_demod_iq_t *iq);

/* V_RE / V_OUT with V = I - j Q, Q30. 0, -1 |V_OUT| = 0, -2 out of range (|ratio| >= 2^31). */
int eis_demod_ratio(const eis_demod_iq_t *v_re, const eis_demod_iq_t *v_out, eis_demod_q30_t *r);

/* Zf = Rf / (1 + j 2 pi f Rf C_F), mOhm. 0, -1 out of range (w Rf C_F > 8). */
int eis_demod_zf(uint32_t rf_mohm, uint32_t cf_af, uint32_t f_mhz, eis_z_t *zf);

/* Zm = -ratio Zf, mOhm. 0, -1 |Zm| component >= 2^31 mOhm. */
int eis_demod_zm(const eis_demod_q30_t *r, const eis_z_t *zf, eis_z_t *zm);

/* Whole finish: ratio, Zf, Zm, then eis_cal_apply (cal may be NULL: Z = Zm).
 * Returns 0 calibrated, 1 not covered by the table (Z = Zm), negative on a range error. */
int eis_demod_impedance(const eis_demod_iq_t *v_re, const eis_demod_iq_t *v_out,
                        uint32_t rf_mohm, uint32_t cf_af, uint32_t f_mhz,
                        const eis_cal_t *cal, uint16_t code, eis_z_t *zm, eis_z_t *z);

/* Excitation frequency of a CONT sweep in mHz: f_mclk / (2 (clkdiv+1)(16+sstep) p). */
uint32_t eis_demod_f_mhz(uint32_t f_mclk_hz, uint32_t clkdiv, uint32_t sstep, uint32_t p);

#ifdef __cplusplus
}
#endif
#endif /* EIS_DEMOD_H */
