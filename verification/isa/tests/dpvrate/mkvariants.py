#!/usr/bin/env python3
"""Generate the two candidate-fix copies of the shipped loop (software/dpv untouched):
  variant/dpv_rf_d8.c : window() reads now_us once per 8 conversions (DPV_WIN_POLL_MASK 7);
                        the close can overrun by <= 7 conversions, inside the 5 ms lead.
  variant/dpv_seq_lut.c: dpv_seq_convert() uses a 1024-entry int16 delta table
                        (apply_q8(code) - 256*code) at dpv_seq_lut_d when non-NULL."""
import os, re
H = os.path.dirname(os.path.abspath(__file__)); SW = os.path.join(H, '../../../../software/dpv')
os.makedirs(os.path.join(H, 'variant'), exist_ok=True)
s = open(os.path.join(SW, 'dpv_rf.c')).read()
old = """    do {
        sum += h->convert(h->ctx);
        n++;
    } while ((uint32_t)(h->now_us(h->ctx) - t0) < ev->t_end_us);"""
new = """    for (;;) {                                   /* rate fix: one clock read per 8 conversions */
        sum += h->convert(h->ctx);
        n++;
        if ((n & 7u) == 0u && (uint32_t)(h->now_us(h->ctx) - t0) >= ev->t_end_us) break;
    }"""
assert s.count(old) == 1; open(os.path.join(H, 'variant/dpv_rf_d8.c'), 'w').write(s.replace(old, new))
s = open(os.path.join(SW, 'dpv_seq.c')).read()
old = """    uint16_t code = (uint16_t)(r->hw->convert(r->hw->ctx) & 0x3FFu);
    return r->sc ? sar_cal_apply_q8(r->sc, code) : (int32_t)code << 8;
}"""
new = """    uint16_t code = (uint16_t)(r->hw->convert(r->hw->ctx) & 0x3FFu);
    if (dpv_seq_lut_d) return ((int32_t)code << 8) + dpv_seq_lut_d[code];   /* rate fix: table, built once */
    return r->sc ? sar_cal_apply_q8(r->sc, code) : (int32_t)code << 8;
}"""
assert s.count(old) == 1
s = s.replace(old, new).replace('#include "dpv_seq.h"\n', '#include "dpv_seq.h"\nconst int16_t *dpv_seq_lut_d;\n', 1)
open(os.path.join(H, 'variant/dpv_seq_lut.c'), 'w').write(s)
print('ok')
