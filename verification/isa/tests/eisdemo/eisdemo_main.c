/* eisdemo_main.c -- channel-hart side of eisdemo.S: EIS points through the firmware I/Q
 * demodulator (software/dpv/eis_demod) on AFE2 site 0 of tile hart 1 (CastaliaBPt), self-checked
 * against exact double expectations (gen_expected.py -> eisdemo_expected.h).
 *
 * Stimulus. The behavioural converter (sar_macro_model) in ctl echo (MUX.ADCSEL = 14, MODEL
 * convention only: on silicon select 14 is ground) returns control-bit window MUX.ATPSEL. The
 * swap engine (CR.CONT + CR.SWAPEN) alternates A_Dac_Vp between DACVP.VP = 1649 and SWAP.VP2 =
 * 2448 every P/2 conversions, so the converter returns an exact square wave through the real
 * AFE2 sequencer, FIFO and READY capture: window 3 (VP >> 2) = 412/612 is "v_RE", window 2
 * (VP(1:0), VPEN, VCM(11:5)) = 384/128 (anti-phase) is "v_OUT", whose sweep starts one sample
 * later (a known delay; echo has no phase of its own).
 *
 * Per point (5 kHz P 40 M 8 at 200 kS/s, 1 kHz P 150 M 2 at 150 kS/s, 200 Hz P 150 M 1 at 30 kS/s): build the reference table, sweep v_RE and v_OUT (S settling
 * periods discarded: 1, 1, 0; M periods accumulated), I/Q of each, then ratio, Zf (Rf 19.65 kOhm, code 0), Zm and
 * eis_cal_apply on a three-node table. Checks: I/Q of both channels, Zm and Z within the
 * worst-case Q15 table bound of the exact values. Timed with mcycle/minstret and mtime (mclk).
 * Then: the MAC loop alone on a RAM buffer, and an overrun probe (the sweep at conversion
 * periods 32..96 mclk: the shortest period with no FIFO overflow is the loop's sustained rate,
 * and at 32 mclk the FIFO never runs dry, so cycles / sample there is the loop's own cost).
 * -DEIS_NEG: the reference table is rotated one sample (wrong reference phase): must FAIL.
 * Results at EO (0x10680, 96 words, layout in decode_eisdemo.py), EIS_PROG (progress word),
 * EIS_PASS, EIS_DONE. */
#include <stdint.h>
#include "eis_demod.h"
#include "eis_cal.h"
#include "eisdemo_expected.h"

#define REG(a)      (*(volatile uint32_t *)(uintptr_t)(a))
#define AFE0        0x6C00u
#define R_TIA       0x0Cu
#define R_DACVCM    0x14u
#define R_BIAS      0x18u
#define SR_REL      0x8u
#define CLINT_MTL   0x5020u
#define MCLK_HZ     24000000u
#define EO          0x10680u
#define EIS_PROG    0x107F4u
#define EIS_PASS    0x107F8u
#define EIS_DONE    0x107FCu
#define TAB_ADDR    0x9B80u        /* 150 (cos, sin) pairs, 0x9B80-0x9DD7; stack 0x9DD8-0x9FEF (536 B, ~400 B used) */
#define MAC_N       120u

/* eis_cal's struct clear / copy (no libc on the tile) */
void *memset(void *d, int v, uint32_t n) { unsigned char *a = d; while (n--) *a++ = (unsigned char)v; return d; }
void *memcpy(void *d, const void *s, uint32_t n) { unsigned char *a = d; const unsigned char *b = s; while (n--) *a++ = *b++; return d; }

static inline uint32_t rdcycle(void) { uint32_t c; __asm__ volatile ("rdcycle %0" : "=r"(c)); return c; }
static inline uint32_t rdinstret(void) { uint32_t c; __asm__ volatile ("rdinstret %0" : "=r"(c)); return c; }

static uint32_t fails;
static volatile uint32_t *const out = (volatile uint32_t *)EO;

static void check(int ok, uint32_t code) { if (!ok) { fails++; out[88] = code; } }
static int near(int32_t a, int32_t b, int32_t tol) { int32_t d = a - b; return d <= tol && d >= -tol; }
static void prog(uint32_t v) { REG(EIS_PROG) = v; }

static eis_cal_t cal;
static uint16_t *const codes = (uint16_t *)(TAB_ADDR + 0xA0u);    /* behind the P = 40 table, 240 B */

#ifdef EIS_NEG
static void rotate(eis_demod_ref_t *r)
{
    eis_demod_cs_t first = r->t[0];
    for (uint32_t k = 0; k + 1u < r->p; k++) r->t[k] = r->t[k + 1u];
    r->t[r->p - 1u] = first;
}
#endif

static uint32_t cr_of(uint32_t c, uint32_t s)
{
    return EIS_AFE2_CR_EN | EIS_AFE2_CR_SWAPEN | EIS_AFE2_CR_CLKDIV(c) | EIS_AFE2_CR_SSTEP(s);
}

void eis_main(void)
{
    eis_demod_cs_t *tab = (eis_demod_cs_t *)TAB_ADDR;
    eis_demod_ref_t ref;
    eis_demod_acc_t acc;
    eis_demod_iq_t vre, vout;
    eis_z_t zm, z;
    uint32_t i, c0, i0, m0, c1, i1, m1, cr;
    int rc;

    fails = 0;
    prog(0x100u);

    /* calibration table: three nodes at the test frequencies, stored exactly as eis_cal_add()
     * would (gen_expected.py). Not sealed or checked here (eis_cal_check runs once at load
     * from flash; its code and eis_cal_add's divide do not fit beside this test in 8 KiB). */
    cal.code = 0;
    cal.n = 3;
    for (i = 0; i < 3u; i++) cal.node[i] = eis_cal_nodes[i];

    /* AFE2 site 0: TIA code 0, potential DAC enabled at VP_LO, VP2 = VP_HI, converter released */
    REG(AFE0 + R_BIAS) = 0;
    REG(AFE0 + R_DACVCM) = 0;
    REG(AFE0 + R_TIA) = 0;
    REG(AFE0 + EIS_AFE2_DACVP) = (1u << 12) | EIS_VP_LO;
    REG(AFE0 + EIS_AFE2_CR) = EIS_AFE2_CR_EN;
    while (!(REG(AFE0 + EIS_AFE2_SR) & SR_REL)) { }

    for (i = 0; i < EIS_NPTS; i++) {
        const eis_exp_t *e = &eis_exp[i];
        volatile uint32_t *o = out + 16u * i;
        uint32_t f_mhz = eis_demod_f_mhz(MCLK_HZ, e->clkdiv, e->sstep, e->p);
        check(f_mhz == e->f_mhz, 0x1000u + i);
        cr = cr_of(e->clkdiv, e->sstep);
        REG(AFE0 + EIS_AFE2_SWAP) = ((uint32_t)(e->p / 2u - 1u) << 16) | EIS_VP_HI;

        prog(0x200u + i);
        c0 = rdcycle(); i0 = rdinstret();
        check(eis_demod_ref_build(&ref, tab, e->p) == 0, 0x1100u + i);
        c1 = rdcycle();
        o[14] = c1 - c0;
#ifdef EIS_NEG
        rotate(&ref);
#endif
        /* v_RE: window 3, one period discarded, M periods */
        prog(0x300u + i);
        c0 = rdcycle(); i0 = rdinstret(); m0 = REG(CLINT_MTL);
        rc = eis_demod_afe2_sweep(AFE0, cr, 0x3Eu, (uint32_t)e->settle * e->p, e->m, &ref, &acc);
        c1 = rdcycle(); i1 = rdinstret(); m1 = REG(CLINT_MTL);
        check(rc == 0, 0x1200u + i);
        check(acc.n == (uint32_t)e->p * e->m, 0x1210u + i);
        o[10] = c1 - c0; o[11] = i1 - i0; o[15] = m1 - m0;
        eis_demod_iq(&acc, &vre);
        /* v_OUT: window 2, started EIS_D samples later */
        prog(0x400u + i);
        c0 = rdcycle(); m0 = REG(CLINT_MTL);
        rc = eis_demod_afe2_sweep(AFE0, cr, 0x2Eu, (uint32_t)e->settle * e->p + EIS_D, e->m, &ref, &acc);
        c1 = rdcycle(); m1 = REG(CLINT_MTL);
        o[0] = c1 - c0; o[1] = m1 - m0;
        check(rc == 0, 0x1300u + i);
        /* finish: I/Q of v_OUT, ratio, Zf, Zm, calibration (v_RE's I/Q counted too) */
        prog(0x500u + i);
        c0 = rdcycle(); i0 = rdinstret();
        eis_demod_iq(&acc, &vout);
        rc = eis_demod_impedance(&vre, &vout, EIS_RF_MOHM, EIS_DEMOD_CF_AF, f_mhz, &cal, 0, &zm, &z);
        c1 = rdcycle(); i1 = rdinstret();
        o[12] = c1 - c0; o[13] = i1 - i0;
        check(rc == 0, 0x1400u + i);

        o[2] = (uint32_t)vre.i; o[3] = (uint32_t)vre.q;
        o[4] = (uint32_t)vout.i; o[5] = (uint32_t)vout.q;
        o[6] = (uint32_t)zm.re; o[7] = (uint32_t)zm.im;
        o[8] = (uint32_t)z.re; o[9] = (uint32_t)z.im;
        check(near(vre.i, e->ire, e->tol_re) && near(vre.q, e->qre, e->tol_re), 0x2000u + i);
        check(near(vout.i, e->iout, e->tol_out) && near(vout.q, e->qout, e->tol_out), 0x2100u + i);
        check(near(zm.re, e->zm_re, e->tol_zm) && near(zm.im, e->zm_im, e->tol_zm), 0x2200u + i);
        check(near(z.re, e->z_re, e->tol_z) && near(z.im, e->z_im, e->tol_z), 0x2300u + i);
    }

    /* MAC loop alone: 120 codes (3 periods) from RAM through the P = 40 table */
    prog(0x600u);
    check(eis_demod_ref_build(&ref, tab, 40u) == 0, 0x3000u);
    for (i = 0, cr = 0; i < MAC_N; i++) {
        codes[i] = (uint16_t)(cr < 20u ? 412u : 612u);
        if (++cr == 40u) cr = 0;
    }
    eis_demod_acc_init(&acc);
    c0 = rdcycle(); i0 = rdinstret();
    eis_demod_accumulate(&acc, &ref, codes, MAC_N);
    c1 = rdcycle(); i1 = rdinstret();
    out[48] = c1 - c0; out[49] = i1 - i0; out[50] = MAC_N;

    /* overrun probe: P = 40, one period discarded + 4 accumulated, conversion period 32..96 mclk */
    {
        static const uint8_t cs[12][2] = { {0,0}, {0,2}, {0,4}, {0,6}, {0,8}, {0,10}, {0,12}, {0,14},
                                           {1,0}, {1,2}, {1,4}, {2,0} };
        REG(AFE0 + EIS_AFE2_SWAP) = (19u << 16) | EIS_VP_HI;
        for (i = 0; i < 12u; i++) {
            uint32_t per = 2u * (cs[i][0] + 1u) * (16u + cs[i][1]);
            prog(0x700u + i);
            c0 = rdcycle(); i0 = rdinstret(); m0 = REG(CLINT_MTL);
            rc = eis_demod_afe2_sweep(AFE0, cr_of(cs[i][0], cs[i][1]), 0x3Eu, 40u, 4u, &ref, &acc);
            c1 = rdcycle(); i1 = rdinstret(); m1 = REG(CLINT_MTL);
            out[51 + 3u * i] = per | ((uint32_t)(rc & 0xFF) << 8);
            out[52 + 3u * i] = c1 - c0;
            out[53 + 3u * i] = (i1 - i0) | ((m1 - m0) << 16);
        }
    }
    /* stop */
    REG(AFE0 + EIS_AFE2_CR) = EIS_AFE2_CR_EN;

    prog(0x800u);
    out[87] = fails;
    REG(EIS_PASS) = fails ? 0xBAD0BAD0u : 0x600D600Du;
    REG(EIS_DONE) = 0xD0E0D0E0u;
}
