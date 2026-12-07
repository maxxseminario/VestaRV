/* VestaRV / Castalia: EIS I/Q demodulation in firmware. See eis_demod.h.
 * Integer only. No divide in the sample loops; the finish divides eight times per point with
 * udiv64() below (shift-subtract over the quotient's bits only: the tiles have no divider, and
 * libgcc's __udivdi3 + __umoddi3 cost 2.6 KiB of the 8 KiB TCM). */
#include "eis_demod.h"

/* round(32767 sin(i pi / 512)), i = 0..256: one quarter wave, Q15 */
static const int16_t qs[257] = {
        0,   201,   402,   603,   804,  1005,  1206,  1407,  1608,  1809,  2009,  2210,
     2410,  2611,  2811,  3012,  3212,  3412,  3612,  3811,  4011,  4210,  4410,  4609,
     4808,  5007,  5205,  5404,  5602,  5800,  5998,  6195,  6393,  6590,  6786,  6983,
     7179,  7375,  7571,  7767,  7962,  8157,  8351,  8545,  8739,  8933,  9126,  9319,
     9512,  9704,  9896, 10087, 10278, 10469, 10659, 10849, 11039, 11228, 11417, 11605,
    11793, 11980, 12167, 12353, 12539, 12725, 12910, 13094, 13279, 13462, 13645, 13828,
    14010, 14191, 14372, 14553, 14732, 14912, 15090, 15269, 15446, 15623, 15800, 15976,
    16151, 16325, 16499, 16673, 16846, 17018, 17189, 17360, 17530, 17700, 17869, 18037,
    18204, 18371, 18537, 18703, 18868, 19032, 19195, 19357, 19519, 19680, 19841, 20000,
    20159, 20317, 20475, 20631, 20787, 20942, 21096, 21250, 21403, 21554, 21705, 21856,
    22005, 22154, 22301, 22448, 22594, 22739, 22884, 23027, 23170, 23311, 23452, 23592,
    23731, 23870, 24007, 24143, 24279, 24413, 24547, 24680, 24811, 24942, 25072, 25201,
    25329, 25456, 25582, 25708, 25832, 25955, 26077, 26198, 26319, 26438, 26556, 26674,
    26790, 26905, 27019, 27133, 27245, 27356, 27466, 27575, 27683, 27790, 27896, 28001,
    28105, 28208, 28310, 28411, 28510, 28609, 28706, 28803, 28898, 28992, 29085, 29177,
    29268, 29358, 29447, 29534, 29621, 29706, 29791, 29874, 29956, 30037, 30117, 30195,
    30273, 30349, 30424, 30498, 30571, 30643, 30714, 30783, 30852, 30919, 30985, 31050,
    31113, 31176, 31237, 31297, 31356, 31414, 31470, 31526, 31580, 31633, 31685, 31736,
    31785, 31833, 31880, 31926, 31971, 32014, 32057, 32098, 32137, 32176, 32213, 32250,
    32285, 32318, 32351, 32382, 32412, 32441, 32469, 32495, 32521, 32545, 32567, 32589,
    32609, 32628, 32646, 32663, 32678, 32692, 32705, 32717, 32728, 32737, 32745, 32752,
    32757, 32761, 32765, 32766, 32767

};

#define REGA(a) (*(volatile uint32_t *)(uintptr_t)(a))
#define POLL_LIMIT (1u << 20)

/* floor(n / d), d > 0: one iteration per quotient bit; *rem = n mod d */
static uint64_t udiv64(uint64_t n, uint64_t d, uint64_t *rem)
{
    uint64_t q = 0, b = 1;
    if (n >= d) {
        while (!(d >> 63) && (d << 1) <= n) { d <<= 1; b <<= 1; }
        for (;;) {
            if (n >= d) { n -= d; q |= b; }
            if (b == 1u) break;
            d >>= 1; b >>= 1;
        }
    }
    *rem = n;
    return q;
}

int16_t eis_demod_qsin(uint32_t u)
{
    uint32_t quad = u >> 30, pos = u & 0x3FFFFFFFu, i, fr;
    int32_t v;
    if (quad & 1u) pos = 0x40000000u - pos;       /* mirror: pos in 0..2^30 */
    i = pos >> 22;
    if (i >= 256u) {
        v = qs[256];
    } else {
        fr = (pos >> 6) & 0xFFFFu;
        v = qs[i] + (((int32_t)(qs[i + 1u] - qs[i]) * (int32_t)fr + 0x8000) >> 16);
    }
    return (int16_t)((quad & 2u) ? -v : v);
}

int eis_demod_ref_build(eis_demod_ref_t *ref, eis_demod_cs_t *buf, uint32_t p)
{
    uint32_t inc, rem, u = 0, e = 0, k;
    uint64_t r64;
    if ((p & 1u) || p < EIS_DEMOD_P_MIN || p > EIS_DEMOD_P_MAX) return -1;
    inc = (uint32_t)udiv64((uint64_t)1 << 32, p, &r64);
    rem = (uint32_t)r64;
    for (k = 0; k < p; k++) {                    /* u = floor(k 2^32 / p) exactly */
        buf[k].s = eis_demod_qsin(u);
        buf[k].c = eis_demod_qsin(u + 0x40000000u);
        u += inc;
        e += rem;
        if (e >= p) { e -= p; u++; }
    }
    ref->p = p;
    ref->t = buf;
    return 0;
}

void eis_demod_acc_init(eis_demod_acc_t *acc)
{
    acc->sc = 0;
    acc->ss = 0;
    acc->n = 0;
    acc->k = 0;
}

void eis_demod_accumulate(eis_demod_acc_t *acc, const eis_demod_ref_t *ref,
                          const uint16_t *code, uint32_t n)
{
    uint32_t k = acc->k, p = ref->p, m;
    int64_t sc = acc->sc, ss = acc->ss;
    acc->n += n;
    while (n) {
        const eis_demod_cs_t *q, *end;
        int32_t c32 = 0, s32 = 0;
        m = p - k;
        if (m > EIS_DEMOD_CHUNK) m = EIS_DEMOD_CHUNK;
        if (m > n) m = n;
        q = ref->t + k;
        end = q + m;
        do {
            int32_t x = (int32_t)*code++ - EIS_DEMOD_MID;
            c32 += x * q->c;
            s32 += x * q->s;
            q++;
        } while (q < end);
        sc += c32;
        ss += s32;
        k += m;
        if (k == p) k = 0;
        n -= m;
    }
    acc->sc = sc;
    acc->ss = ss;
    acc->k = k;
}

/* Pop every result left in the FIFO (the converter stopped). */
static void afe2_drain(uint32_t base)
{
    uint32_t g;
    for (g = 0; g < 64u; g++) {
        if (!(REGA(base + EIS_AFE2_DATA) & EIS_AFE2_DATA_VALID)) {
            if (!(REGA(base + EIS_AFE2_SR) & EIS_AFE2_SR_BUSY)) break;
            continue;
        }
        REGA(base + EIS_AFE2_SR) = EIS_AFE2_SR_DRDY;
    }
}

int eis_demod_afe2_sweep(uint32_t base, uint32_t cr, uint32_t mux, uint32_t skip,
                         uint32_t periods, const eis_demod_ref_t *ref, eis_demod_acc_t *acc)
{
    volatile uint32_t *data = (volatile uint32_t *)(uintptr_t)(base + EIS_AFE2_DATA);
    volatile uint32_t *sr = (volatile uint32_t *)(uintptr_t)(base + EIS_AFE2_SR);
    const eis_demod_cs_t *t = ref->t, *tend = ref->t + ref->p;
    int64_t sc = 0, ss = 0;
    uint32_t d, g, st;
    int rc = 0;

    eis_demod_acc_init(acc);
    cr &= ~(EIS_AFE2_CR_CONT | EIS_AFE2_CR_START);
    REGA(base + EIS_AFE2_CR) = cr;               /* idle (a previous CONT run stops)    */
    afe2_drain(base);
    *sr = EIS_AFE2_SR_OVF | EIS_AFE2_SR_TO;       /* W1C                                 */
    REGA(base + EIS_AFE2_MUX) = mux;
    REGA(base + EIS_AFE2_CR) = cr | EIS_AFE2_CR_CONT | EIS_AFE2_CR_START;

    for (; skip; skip--) {
        g = 0;
        while (!(*data & EIS_AFE2_DATA_VALID))
            if (++g == POLL_LIMIT) { rc = -2; goto stop; }
        *sr = EIS_AFE2_SR_DRDY;
    }
    for (; periods; periods--) {
        const eis_demod_cs_t *q = t;
        while (q < tend) {
            const eis_demod_cs_t *end = q + EIS_DEMOD_CHUNK;
            int32_t c32 = 0, s32 = 0;
            if (end > tend) end = tend;
            do {
                int32_t x;
                g = 0;
                while (!((d = *data) & EIS_AFE2_DATA_VALID))
                    if (++g == POLL_LIMIT) { rc = -2; goto stop; }
                *sr = EIS_AFE2_SR_DRDY;           /* pop                                 */
                x = (int32_t)(d & 0x3FFu) - EIS_DEMOD_MID;
                c32 += x * q->c;
                s32 += x * q->s;
                q++;
            } while (q < end);
            sc += c32;
            ss += s32;
        }
        acc->n += ref->p;
    }
stop:
    REGA(base + EIS_AFE2_CR) = cr;               /* CONT off: stops at the conversion end */
    afe2_drain(base);
    st = *sr;
    if (rc == 0 && (st & (EIS_AFE2_SR_OVF | EIS_AFE2_SR_TO))) rc = -1;
    acc->sc = sc;
    acc->ss = ss;
    return rc;
}

/* round(n / d), d > 0 */
static int64_t sdiv_round(int64_t n, uint64_t d)
{
    uint64_t u = n < 0 ? 0u - (uint64_t)n : (uint64_t)n, r;
    u = udiv64(u + (d >> 1), d, &r);
    return n < 0 ? -(int64_t)u : (int64_t)u;
}

/* round(x / 2^sh), sh >= 1 */
static int64_t asr_round(int64_t x, unsigned sh)
{
    uint64_t u = x < 0 ? 0u - (uint64_t)x : (uint64_t)x;
    u = (u + ((uint64_t)1 << (sh - 1u))) >> sh;
    return x < 0 ? -(int64_t)u : (int64_t)u;
}

int eis_demod_iq(const eis_demod_acc_t *acc, eis_demod_iq_t *iq)
{
    uint64_t den;
    if (acc->n == 0u || acc->n > EIS_DEMOD_N_MAX) return -1;
    den = (uint64_t)acc->n * EIS_DEMOD_A;
    iq->i = (int32_t)sdiv_round(acc->sc * 131072, den);     /* 2 * 2^16 */
    iq->q = (int32_t)sdiv_round(acc->ss * 131072, den);
    return 0;
}

/* round(n 2^30 / d), d > 0; -2 if |result| >= 2^61 */
static int div_q30(int64_t n, uint64_t d, int64_t *out)
{
    uint64_t un = n < 0 ? 0u - (uint64_t)n : (uint64_t)n, q1, r, f;
    unsigned s = 0;
    while ((d >> s) >= ((uint64_t)1 << 33)) s++;
    if (s) {
        d = (d + ((uint64_t)1 << (s - 1u))) >> s;
        un = (un + ((uint64_t)1 << (s - 1u))) >> s;
    }
    q1 = udiv64(un, d, &r);
    if (q1 >= ((uint64_t)1 << 31)) return -2;
    f = udiv64((r << 30) + (d >> 1), d, &r);
    q1 = (q1 << 30) + f;
    *out = n < 0 ? -(int64_t)q1 : (int64_t)q1;
    return 0;
}

int eis_demod_ratio(const eis_demod_iq_t *v_re, const eis_demod_iq_t *v_out, eis_demod_q30_t *r)
{
    /* V = I - j Q */
    int64_t a = v_re->i, b = -(int64_t)v_re->q, c = v_out->i, d = -(int64_t)v_out->q;
    uint64_t den = (uint64_t)(c * c) + (uint64_t)(d * d);
    if (den == 0u) return -1;
    if (div_q30(a * c + b * d, den, &r->re)) return -2;
    if (div_q30(b * c - a * d, den, &r->im)) return -2;
    return 0;
}

/* (a b) >> sh for sh >= 32, a < 2^64, b < 2^32; the low 32 bits of a*b are truncated first */
static uint64_t mul_shr(uint64_t a, uint32_t b, unsigned sh)
{
    uint64_t hi = (a >> 32) * b, lo = (a & 0xFFFFFFFFu) * b;
    return (hi + (lo >> 32)) >> (sh - 32u);
}

#define ZF_K 2039010208u   /* round(2 pi 1e-24 2^108): x_q30 = (f_mhz rf_mohm cf_af 2^-32) K 2^-46 */

int eis_demod_zf(uint32_t rf_mohm, uint32_t cf_af, uint32_t f_mhz, eis_z_t *zf)
{
    uint64_t p = (uint64_t)f_mhz * rf_mohm, x, xs, d28, r;
    x = mul_shr(mul_shr(p, cf_af, 32), ZF_K, 46);         /* w Rf C_F, Q30 */
    if (x > ((uint64_t)8 << 30)) return -1;
    xs = x >> 2;                                          /* Q28 */
    d28 = ((uint64_t)1 << 28) + ((xs * xs + ((uint64_t)1 << 27)) >> 28);   /* 1 + x^2, Q28 */
    zf->re = (int32_t)udiv64(((uint64_t)rf_mohm << 28) + (d28 >> 1), d28, &r);
    zf->im = -(int32_t)udiv64((uint64_t)rf_mohm * xs + (d28 >> 1), d28, &r);
    return 0;
}

/* round(r z / 2^30), r Q30 with |r| < 2^61, z int32 */
static int64_t mul_q30(int64_t r, int32_t z)
{
    int64_t rh = r >> 30;                     /* floor */
    int64_t rl = r & ((1 << 30) - 1);         /* 0 .. 2^30 - 1 */
    return rh * z + asr_round(rl * z, 30);
}

int eis_demod_zm(const eis_demod_q30_t *r, const eis_z_t *zf, eis_z_t *zm)
{
    int64_t re = -(mul_q30(r->re, zf->re) - mul_q30(r->im, zf->im));
    int64_t im = -(mul_q30(r->re, zf->im) + mul_q30(r->im, zf->re));
    if (re >= 2147483647 || re <= -2147483647 || im >= 2147483647 || im <= -2147483647) return -1;
    zm->re = (int32_t)re;
    zm->im = (int32_t)im;
    return 0;
}

int eis_demod_impedance(const eis_demod_iq_t *v_re, const eis_demod_iq_t *v_out,
                        uint32_t rf_mohm, uint32_t cf_af, uint32_t f_mhz,
                        const eis_cal_t *cal, uint16_t code, eis_z_t *zm, eis_z_t *z)
{
    eis_demod_q30_t r;
    eis_z_t zf;
    int rc;
    rc = eis_demod_ratio(v_re, v_out, &r);
    if (rc) return rc - 10;
    if (eis_demod_zf(rf_mohm, cf_af, f_mhz, &zf)) return -20;
    if (eis_demod_zm(&r, &zf, zm)) return -30;
    *z = *zm;
    if (cal == 0) return 1;
    return eis_cal_apply(cal, f_mhz, code, z);
}

uint32_t eis_demod_f_mhz(uint32_t f_mclk_hz, uint32_t clkdiv, uint32_t sstep, uint32_t p)
{
    uint64_t den = (uint64_t)2u * (clkdiv + 1u) * (16u + sstep) * p, r;
    return (uint32_t)udiv64((uint64_t)f_mclk_hz * 1000u + (den >> 1), den, &r);
}
