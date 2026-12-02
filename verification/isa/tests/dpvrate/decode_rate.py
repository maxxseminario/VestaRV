#!/usr/bin/env python3
"""decode_rate.py <dump.log>... : RATE_OUT words of rv32ui-p-dpvrat (dpvrat_dump.tcl output) -> table.
16 words per CLKDIV at shared word 416, 8 rate-table words at 464, DONE at 511.
mclk = 24 MHz (HFXT, boot clock; mtime = mclk ticks; rdcycle = tile clk_cpu = mclk).
Exit 1 unless DONE, the table proof passed, the negative control named code 512 and every
CLKDIV runs at <= LIMIT_US per conversion."""
import sys, re
F = 24.0
LIMIT_US = 12.0
ok = True
for f in sys.argv[1:]:
    W = {int(m.group(1)): int(m.group(2), 2) for m in re.finditer(r'^W (\d+) "([01]+)"', open(f).read(), re.M)}
    done = W.get(511) == 0xD0E0D0E0
    print('==', f, 'DONE' if done else 'NOT DONE')
    ok &= done
    q = [W[464 + i] for i in range(8)]
    lut_ok = q[7] == 0 and q[2] == 0xFFFFFFFF and q[4] == 512 and q[5] == 0xFFFFFFFF and (q[6] >> 16) == 0x1D7A
    print('rate table: build %d mclk (%.3f ms, %d mtime), check %d mclk; proof %s, negctrl names code %d, restored %s -> %s'
          % (q[1], q[1] / F / 1000, q[0], q[3], 'all 1024 equal' if q[2] == 0xFFFFFFFF else 'FAIL at %d' % q[2],
             q[4], 'equal' if q[5] == 0xFFFFFFFF else 'FAIL', 'PASS' if lut_ok else 'FAIL'))
    ok &= lut_ok
    for d in range(3):
        o = [W[416 + 16 * d + i] for i in range(16)]
        assert o[15] == 0x5A5A0000 | d and o[6] == 0, o
        W_us = o[13]; n = min(o[7], o[8])
        sar_us = (16 + 7) * 2 * (d + 1) / F
        per = W_us / n
        print('CLKDIV %d f_sar %.0f MHz SAR %.2f us | raw convert %.1f mclk (%.2f us) | dpv_seq_convert %.1f mclk | now_us %.1f mclk'
              ' (cyc/mtime %.3f) | window W=%d us n base/pulse/min %d/%d/%d -> %.2f us/conv, %d per 30 ms | %s'
              % (d, F / 2 / (d + 1), sar_us, o[0] / 64, o[0] / 64 / F, o[2] / 64, o[4] / 64, o[1] / o[0], W_us, o[7], o[8],
                 o[9], per, int(30000 / per), 'PASS' if per <= LIMIT_US else 'FAIL > %.0f us' % LIMIT_US))
        ok &= per <= LIMIT_US
print('dpvrat:', 'PASS' if ok else 'FAIL')
sys.exit(0 if ok else 1)
