/* Link check for the rv32iac_zmmul build (make -f eis_demod.mk obj): every public eis_demod entry
 * point referenced, no libc. memcpy/memset stand in for the tile runtime's. */
#include <stddef.h>
#include "../eis_demod.h"
void *memcpy(void *d, const void *s, size_t n) { unsigned char *a = d; const unsigned char *b = s; while (n--) *a++ = *b++; return d; }
void *memset(void *d, int v, size_t n) { unsigned char *a = d; while (n--) *a++ = (unsigned char)v; return d; }
static eis_demod_cs_t tab[64];
static uint16_t codes[64];
static eis_cal_t cal;
void _start(void)
{
    eis_demod_ref_t r;
    eis_demod_acc_t a;
    eis_demod_iq_t v0, v1;
    eis_demod_q30_t q;
    eis_z_t zf, zm, z;
    (void)eis_demod_ref_build(&r, tab, 64);
    eis_demod_acc_init(&a);
    eis_demod_accumulate(&a, &r, codes, 64);
    (void)eis_demod_iq(&a, &v0);
    (void)eis_demod_afe2_sweep(0x6C00u, 1u, 0x3Eu, 0, 1, &r, &a);
    (void)eis_demod_iq(&a, &v1);
    (void)eis_demod_ratio(&v0, &v1, &q);
    (void)eis_demod_zf(19650000u, EIS_DEMOD_CF_AF, 5000000u, &zf);
    (void)eis_demod_zm(&q, &zf, &zm);
    eis_cal_init(&cal);
    (void)eis_demod_impedance(&v0, &v1, 19650000u, EIS_DEMOD_CF_AF, eis_demod_f_mhz(24000000u, 2, 4, 40), &cal, 0, &zm, &z);
    (void)eis_demod_qsin(0);
    for (;;) { }
}
