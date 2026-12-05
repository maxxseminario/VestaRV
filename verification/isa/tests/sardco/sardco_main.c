/* sardco_main.c -- channel-hart side of sardco.S: a DPV-style acquisition through the per-tile SAR DCO
 * domain (afeSarDco), self-checked against the behavioural converter.
 *
 * Site 0 (0x6C00) on tile hart 1. The converter model echoes ctl(19:10) when SARADC_SEL = 14 and
 * ATP_SEL = 1, i.e. (DACVCM.VCM & 31) << 5 with VCMEN = 0 and BIAS = 0, so the firmware sets every
 * conversion's code by writing DACVCM and can check a window exactly: SUM = CNT * code.
 *   1. AFE2 released (CR.EN), MUX = echo window 1.
 *   2. DCO at FREQ 4095 (OscillatorCurrentStarved model: 4096 * 29.3 kHz = 120.01 MHz), frequency meter over
 *      FMWIN = 2400 MCLK (100 us): FMCNT = 12001 +- 3.
 *   3. FAST run from the DCO (SRC 1, CAPDLY 1), ACCWIN = 2400 MCLK. Four potential steps: write DACVCM,
 *      wait 4 us (conversions in flight finish), FLUSH (closes the straddling window and restarts the
 *      window timer), discard, then take the next window: CNT in [515, 528] (100 us / (23 / 120 MHz) =
 *      521.8) and SUM = CNT * code.
 *   4. Mid-run switch to the MCLK divider (SRC 0, MCLKDIV 0 = 12 MHz, CAPDLY 0) with FAST still set
 *      (park handshake), one more step: CNT in [50, 54] (52.2) and SUM = CNT * code.
 *   5. FAST cleared, OWN released, no OVF / MISS, FIFO drained; then a legacy AFE2 conversion
 *      returns the code just programmed (the MCLK path still works after the fast run).
 * Results: SD_OUT words (FMCNT, then CNT/SUM/SEQ per step, then the legacy code), SD_PASS, SD_DONE. */
#include <stdint.h>

#define REG(a)      (*(volatile uint32_t *)(uintptr_t)(a))
#define AFE0        0x6C00u
#define R_CR        0x00u
#define R_SR        0x04u
#define R_DATA      0x08u
#define R_DACVCM    0x14u
#define R_BIAS      0x18u
#define R_MUX       0x1Cu
#define SR_DRDY     0x2u
#define SR_REL      0x8u
/* SARDCO, words 16-23 of the site (sardco.rdl; private/analog/software/include/regs/sardco_regs.h) */
#define SD_DCOCR    0x40u
#define SD_ACCN     0x44u
#define SD_ACCWIN   0x48u
#define SD_ACCSR    0x4Cu
#define SD_ACCSUM   0x50u
#define SD_ACCCNT   0x54u
#define SD_FMCR     0x58u
#define SD_FMCNT    0x5Cu
#define DCO_EN      (1u << 0)
#define DCO_SRC(x)  ((uint32_t)(x) << 1)
#define DCO_FAST    (1u << 3)
#define DCO_DIV(x)  ((uint32_t)(x) << 4)
#define DCO_CAP(x)  ((uint32_t)(x) << 6)
#define DCO_SSTEP(x) ((uint32_t)(x) << 8)
#define DCO_MDIV(x) ((uint32_t)(x) << 12)
#define DCO_FREQ(x) ((uint32_t)(x) << 16)
#define ACC_RUN     (1u << 0)
#define ACC_DRDY    (1u << 1)
#define ACC_OVF     (1u << 2)
#define ACC_MISS    (1u << 3)
#define ACC_FLUSH   (1u << 4)
#define ACC_LVL(v)  (((v) >> 8) & 7u)
#define ACC_OWN     (1u << 16)
#define CNT_VALID   (1u << 31)
#define FM_START    (1u << 31)
#define FM_BUSY     (1u << 28)
#define FM_TO       (1u << 29)
#define FM_VALID    (1u << 31)

#define CLINT_MTL   0x5020u
#define SD_OUT      0x10680u
#define SD_PASS     0x107F8u
#define SD_DONE     0x107FCu

static uint32_t fails;
static volatile uint32_t *out = (volatile uint32_t *)SD_OUT;

static void wait_mclk(uint32_t n)
{
    uint32_t t0 = REG(CLINT_MTL);
    while (REG(CLINT_MTL) - t0 < n) { }
}

static uint32_t mul_small(uint32_t a, uint32_t b)   /* rv32iac: no M */
{
    uint32_t r = 0;
    while (b) { if (b & 1u) r += a; a <<= 1; b >>= 1; }
    return r;
}

static void check(int ok, uint32_t code) { if (!ok) { fails++; out[60] = code; } }

/* Pop every window in the FIFO (results discarded). */
static void discard(void)
{
    for (int i = 0; i < 8; i++) {
        uint32_t sr = REG(AFE0 + SD_ACCSR);
        if (ACC_LVL(sr) == 0) { wait_mclk(8); if (ACC_LVL(REG(AFE0 + SD_ACCSR)) == 0) break; continue; }
        REG(AFE0 + SD_ACCSR) = ACC_DRDY;
        wait_mclk(6);
    }
}

/* Wait for the next window and check it. */
static void take(uint32_t code, uint32_t nmin, uint32_t nmax, int slot)
{
    uint32_t sr, sum, cnt, t0 = REG(CLINT_MTL);
    do {
        sr = REG(AFE0 + SD_ACCSR);
        if (REG(CLINT_MTL) - t0 > 12000u) { check(0, 0xE000u + slot); return; }
    } while (ACC_LVL(sr) == 0);
    sum = REG(AFE0 + SD_ACCSUM);
    cnt = REG(AFE0 + SD_ACCCNT);
    REG(AFE0 + SD_ACCSR) = ACC_DRDY;
    out[1 + 3 * slot] = cnt & 0xFFFFFu;
    out[2 + 3 * slot] = sum;
    out[3 + 3 * slot] = (cnt >> 24) & 0xFu;
    check((cnt & CNT_VALID) != 0, 0xA000u + slot);
    cnt &= 0xFFFFFu;
    check(cnt >= nmin && cnt <= nmax, 0xB000u + slot);
    check(sum == mul_small(cnt, code), 0xC000u + slot);
}

static void step(uint32_t vcm, uint32_t nmin, uint32_t nmax, int slot)
{
    REG(AFE0 + R_DACVCM) = vcm;              /* code = (vcm & 31) << 5 */
    wait_mclk(96);                           /* 4 us: conversions sampled before the write finish */
    REG(AFE0 + SD_ACCSR) = ACC_FLUSH;        /* close the straddling window, restart the window timer */
    wait_mclk(12);
    discard();
    take((vcm & 31u) << 5, nmin, nmax, slot);
}

void sardco_main(void)
{
    uint32_t v, base;

    fails = 0;

    /* 1. AFE2 site 0: echo window 1, converter released. */
    REG(AFE0 + R_BIAS) = 0;
    REG(AFE0 + R_MUX) = 0x1Eu;
    REG(AFE0 + R_CR) = 0x701u;
    while (!(REG(AFE0 + R_SR) & SR_REL)) { }

    /* 2. DCO on, frequency meter. */
    base = DCO_EN | DCO_FREQ(4095) | DCO_SSTEP(7) | DCO_CAP(1);
    REG(AFE0 + SD_DCOCR) = base;
    wait_mclk(1000);                         /* 42 us: the behavioural DCO finishes the half period it started at code 0 (17 us) */
    REG(AFE0 + SD_FMCR) = FM_START | 2400u;
    do { v = REG(AFE0 + SD_FMCNT); } while (v & FM_BUSY);
    out[0] = v;
    check((v & FM_VALID) && !(v & FM_TO), 0x1000u);
    check((v & 0xFFFFFFu) >= 11990u && (v & 0xFFFFFFu) <= 12012u, 0x1001u);

    /* 3. Fast run from the DCO, 100 us windows, four potential steps. */
    REG(AFE0 + SD_ACCN) = 0;
    REG(AFE0 + SD_ACCWIN) = 2400u;
    REG(AFE0 + SD_DCOCR) = base | DCO_SRC(1);
    wait_mclk(24);
    REG(AFE0 + SD_DCOCR) = base | DCO_SRC(1) | DCO_FAST;
    do { v = REG(AFE0 + SD_ACCSR); } while (!(v & ACC_RUN));
    step(3u, 515u, 528u, 0);
    step(17u, 515u, 528u, 1);
    step(9u, 515u, 528u, 2);
    step(30u, 515u, 528u, 3);

    /* 4. Switch to the MCLK divider while converting (12 MHz, CAPDLY 0), one more step. */
    REG(AFE0 + SD_DCOCR) = (base & ~DCO_CAP(3)) | DCO_SRC(0) | DCO_MDIV(0) | DCO_CAP(0) | DCO_FAST;
    wait_mclk(240);
    v = REG(AFE0 + SD_ACCSR);
    check(((v >> 12) & 7u) == 1u, 0x4000u);    /* SRCACT: MCLK slice only */
    step(21u, 50u, 54u, 4);

    /* 5. Stop, release, flags, drain. */
    REG(AFE0 + SD_DCOCR) = base;
    do { v = REG(AFE0 + SD_ACCSR); } while (v & ACC_OWN);
    check(!(v & (ACC_OVF | ACC_MISS)), 0x5000u);
    discard();
    check(ACC_LVL(REG(AFE0 + SD_ACCSR)) == 0, 0x5001u);

    /* 6. Legacy MCLK path after the fast run. */
    REG(AFE0 + R_DACVCM) = 12u;
    REG(AFE0 + R_CR) = 0x705u;               /* START */
    while (!(REG(AFE0 + R_SR) & SR_DRDY)) { }
    v = REG(AFE0 + R_DATA);
    REG(AFE0 + R_SR) = SR_DRDY;
    out[16] = v;
    check((v & 0x8000u) && (v & 0x3FFu) == (12u << 5), 0x6000u);

    out[17] = fails;
    REG(SD_PASS) = fails ? 0xBAD0BAD0u : 0x600D600Du;
    REG(SD_DONE) = 0xD0E0D0E0u;
}
