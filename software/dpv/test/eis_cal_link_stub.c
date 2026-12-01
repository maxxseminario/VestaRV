/* Link check for the rv32iac build (make -f eis_cal.mk obj): every public eis_cal entry point
 * referenced, no libc. memset stands in for the tile runtime's (struct clear; the compiler may emit it). */
#include <stddef.h>
#include "../eis_cal.h"
void *memcpy(void *d, const void *s, size_t n) { unsigned char *a = d; const unsigned char *b = s; while (n--) *a++ = *b++; return d; }
void *memset(void *d, int v, size_t n) { unsigned char *a = d; while (n--) *a++ = (unsigned char)v; return d; }
static void sel(void *c, int r) { (void)c; (void)r; }
static int meas(void *c, uint32_t f, uint16_t code, eis_z_t *z) { (void)c; (void)f; (void)code; z->re = 1000000; z->im = 0; return 0; }
static eis_cal_t cal;
void _start(void)
{
    eis_cal_cfg_t c;
    eis_cal_hooks_t h = { sel, meas, 0 };
    eis_z_t z = { 1000000, 0 }, g, o;
    eis_cal_node_t nd;
    eis_cal_cfg_defaults(&c);
    (void)eis_cal_run(&c, &h, &cal);
    (void)eis_cal_fit_node(5000000u, c.za, c.za, c.zb, c.zb, &nd);
    (void)eis_cal_add(&cal, &nd);
    (void)eis_cal_check(&cal);
    (void)eis_cal_coef(&cal, 5000000u, &g, &o);
    (void)eis_cal_apply(&cal, 5000000u, 0, &z);
    for (;;) { }
}
