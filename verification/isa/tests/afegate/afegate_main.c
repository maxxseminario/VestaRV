/* afegate_main.c -- hart 0 reads tile 1's SAR through AFE2 site 0 while tile hart 1 is power-gated.
 *
 * Owner decision 2026-12-05: the per-tile converter keeps converting and stays readable while its hart sleeps.
 * The anatop_ch macro is always-on; its SAR clock / reset come from AFE2 (with afeSarDco through sdco_aon, PD_AO)
 * and its READY / data return to AFE2 unclamped. The behavioural macro echoes ctl(19:10) when SARADC_SEL = 14 and
 * ATP_SEL = 1, i.e. code = (DACVCM & 31) << 5, so every conversion is checked exactly.
 *   A. tile ON: one reference conversion.
 *   B. gate tile 1 (PWRCR bit 1, PWRSR nibble 1 = OFF); four conversions while dark: exact code, DRDY, no SR.TO.
 *   C. wake, one conversion.
 *   D. only with SARDCO present (afeSarDco; DCOCR reads its reset 0x700): a FAST run from the DCO, gate tile 1
 *      mid-run, clear FAST while dark (SARDCO drains on the clamped busy = 0, OWN drops: the DCO path has fallen
 *      back to the legacy MCLK/CLKDIV path), three legacy conversions while dark: exact, no SR.TO. Wake, then a
 *      fresh FAST window: SUM = CNT * code.
 * Shared words: AG_OUT[0..] codes read, AG_OUT[30] = failure tag, AG_OUT[31] = SARDCO present. */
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
#define SR_OVF      0x4u
#define SR_REL      0x8u
#define SR_TO       0x10u
#define SD_DCOCR    0x40u
#define SD_ACCN     0x44u
#define SD_ACCWIN   0x48u
#define SD_ACCSR    0x4Cu
#define SD_ACCSUM   0x50u
#define SD_ACCCNT   0x54u
#define DCO_EN      (1u << 0)
#define DCO_SRC(x)  ((uint32_t)(x) << 1)
#define DCO_FAST    (1u << 3)
#define DCO_CAP(x)  ((uint32_t)(x) << 6)
#define DCO_SSTEP(x) ((uint32_t)(x) << 8)
#define DCO_FREQ(x) ((uint32_t)(x) << 16)
#define ACC_RUN     (1u << 0)
#define ACC_DRDY    (1u << 1)
#define ACC_OVF     (1u << 2)
#define ACC_MISS    (1u << 3)
#define ACC_FLUSH   (1u << 4)
#define ACC_LVL(v)  (((v) >> 8) & 7u)
#define ACC_OWN     (1u << 16)
#define CNT_VALID   (1u << 31)
#define PWRCR       0x4B00u
#define PWRSR       0x4B04u
#define CLINT_MTL   0x5020u
#define AG_OUT      0x10680u

static volatile uint32_t *out = (volatile uint32_t *)AG_OUT;
static uint32_t fails, nout;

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

static void check(int ok, uint32_t tag) { if (!ok) { if (!fails) out[30] = tag; fails++; } }

static uint32_t tile1_state(void) { return (REG(PWRSR) >> 4) & 0xFu; }

static void set_gate(uint32_t on, uint32_t tag)
{
    uint32_t t0 = REG(CLINT_MTL);
    REG(PWRCR) = on ? 2u : 0u;
    while (tile1_state() != (on ? 3u : 0u)) {
        if (REG(CLINT_MTL) - t0 > 2000u) { check(0, tag); return; }
    }
}

/* One legacy AFE2 conversion of code (vcm & 31) << 5: DRDY within 3000 mclk (the READY timeout is 2048 after
 * the aperture), VALID, exact code, no SR.TO / OVF. */
static void conv(uint32_t vcm, uint32_t tag)
{
    uint32_t sr, v, t0;
    REG(AFE0 + R_DACVCM) = vcm;
    REG(AFE0 + R_CR) = 0x705u;               /* EN, SAMPLESTEP 7, START */
    t0 = REG(CLINT_MTL);
    do {
        sr = REG(AFE0 + R_SR);
        if (REG(CLINT_MTL) - t0 > 3000u) break;
    } while (!(sr & (SR_DRDY | SR_TO)));
    v = REG(AFE0 + R_DATA);
    if (nout < 24) out[nout++] = v;
    check((sr & SR_DRDY) != 0, tag | 1u);
    check(!(sr & (SR_TO | SR_OVF)), tag | 2u);
    check((v & 0x8000u) && (v & 0x3FFu) == ((vcm & 31u) << 5), tag | 3u);
    REG(AFE0 + R_SR) = SR_DRDY | SR_TO | SR_OVF;
}

int afegate_main(void)
{
    uint32_t v, sd, base, cnt, sum, t0;

    fails = 0; nout = 0;
    out[30] = 0;
    sd = (REG(AFE0 + SD_DCOCR) == 0x700u);
    out[31] = sd;

    REG(AFE0 + R_BIAS) = 0;
    REG(AFE0 + R_MUX) = 0x1Eu;               /* echo window 1 */
    REG(AFE0 + R_CR) = 0x701u;
    while (!(REG(AFE0 + R_SR) & SR_REL)) { }

    /* A. reference, tile on */
    conv(12u, 0xA00u);
    /* B. tile 1 gated: the always-on converter keeps converting for hart 0 */
    set_gate(1, 0xB0Fu);
    conv(5u, 0xB10u); conv(17u, 0xB20u); conv(26u, 0xB30u); conv(31u, 0xB40u);
    check(tile1_state() == 3u, 0xB5Fu);
    /* C. wake */
    set_gate(0, 0xC0Fu);
    conv(9u, 0xC10u);

    if (sd) {
        /* D. DCO path cut by the gate, fallback to legacy while dark */
        base = DCO_EN | DCO_FREQ(4095) | DCO_SSTEP(7) | DCO_CAP(1);
        REG(AFE0 + SD_DCOCR) = base;
        wait_mclk(1000);                     /* the behavioural DCO settles */
        REG(AFE0 + SD_ACCN) = 0;
        REG(AFE0 + SD_ACCWIN) = 2400u;
        REG(AFE0 + SD_DCOCR) = base | DCO_SRC(1);
        wait_mclk(24);
        REG(AFE0 + SD_DCOCR) = base | DCO_SRC(1) | DCO_FAST;
        t0 = REG(CLINT_MTL);
        do { v = REG(AFE0 + SD_ACCSR); } while (!(v & ACC_RUN) && REG(CLINT_MTL) - t0 < 2000u);
        check((v & ACC_RUN) != 0, 0xD0Fu);
        wait_mclk(200);                      /* converting */
        set_gate(1, 0xD1Fu);
        REG(AFE0 + SD_DCOCR) = base | DCO_SRC(1); /* FAST cleared while dark */
        t0 = REG(CLINT_MTL);
        do { v = REG(AFE0 + SD_ACCSR); } while ((v & ACC_OWN) && REG(CLINT_MTL) - t0 < 2000u);
        check(!(v & ACC_OWN), 0xD2Fu);
        REG(AFE0 + SD_ACCSR) = ACC_OVF | ACC_MISS;
        wait_mclk(64);
        conv(3u, 0xD30u); conv(22u, 0xD40u); conv(14u, 0xD50u);
        check(tile1_state() == 3u, 0xD6Fu);
        set_gate(0, 0xD7Fu);
        /* a fresh FAST window after the wake: exact */
        REG(AFE0 + R_DACVCM) = 7u;
        REG(AFE0 + SD_DCOCR) = base | DCO_SRC(1) | DCO_FAST;
        t0 = REG(CLINT_MTL);
        do { v = REG(AFE0 + SD_ACCSR); } while (!(v & ACC_RUN) && REG(CLINT_MTL) - t0 < 2000u);
        check((v & ACC_RUN) != 0, 0xE0Fu);
        wait_mclk(96);
        REG(AFE0 + SD_ACCSR) = ACC_FLUSH;    /* close the straddling window */
        wait_mclk(12);
        for (int i = 0; i < 8; i++) {        /* discard what is queued */
            if (ACC_LVL(REG(AFE0 + SD_ACCSR)) == 0) { wait_mclk(8); if (ACC_LVL(REG(AFE0 + SD_ACCSR)) == 0) break; continue; }
            REG(AFE0 + SD_ACCSR) = ACC_DRDY; wait_mclk(6);
        }
        t0 = REG(CLINT_MTL);
        do { v = REG(AFE0 + SD_ACCSR); } while (ACC_LVL(v) == 0 && REG(CLINT_MTL) - t0 < 12000u);
        sum = REG(AFE0 + SD_ACCSUM);
        cnt = REG(AFE0 + SD_ACCCNT);
        REG(AFE0 + SD_ACCSR) = ACC_DRDY;
        out[24] = cnt; out[25] = sum;
        check((cnt & CNT_VALID) != 0, 0xE1Fu);
        cnt &= 0xFFFFFu;
        check(cnt >= 515u && cnt <= 528u, 0xE2Fu);
        check(sum == mul_small(cnt, 7u << 5), 0xE3Fu);
        REG(AFE0 + SD_DCOCR) = base;
        t0 = REG(CLINT_MTL);
        do { v = REG(AFE0 + SD_ACCSR); } while ((v & ACC_OWN) && REG(CLINT_MTL) - t0 < 4000u);
        check(!(v & (ACC_OWN | ACC_OVF | ACC_MISS)), 0xE4Fu);
    }
    out[29] = fails;
    return fails != 0;
}
