#!/usr/bin/env python3
"""decode_eisdemo.py <dump.log> [mclk_hz]: result words of rv32ui-p-eisdemo (eisdemo_dump.tcl output)
-> accuracy against the exact double values (gen_expected.py) and the timing table.

Layout (word j at 0x10680 + 4 j = shared mem(416 + j)):
  point i (16 words at 16 i): [0] V_OUT sweep cycles [1] V_OUT sweep mclk [2..5] I_re Q_re I_out Q_out (Q16)
    [6,7] Zm (mOhm) [8,9] Z (mOhm) [10] V_RE sweep cycles [11] V_RE sweep instret [12] finish cycles
    [13] finish instret [14] reference build cycles [15] V_RE sweep mclk
  [48..50] MAC-only: cycles, instret, samples
  [51 + 3 k] overrun probe k: period_mclk | rc << 8; [52 + 3 k] cycles; [53 + 3 k] instret | mclk << 16
  [87] fails [88] last fail code; mem(509) progress, (510) PASS word, (511) DONE word.
Exit 1 unless PASS and DONE and every accuracy within the firmware's tolerance."""
import cmath, math, os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen_expected as G

def s32(v): return v - (1 << 32) if v & 0x80000000 else v

def main():
    w = {}
    for line in open(sys.argv[1]):
        m = re.match(r'W (\d+) (?:32\'h)?([0-9A-Fa-fxXzZ_]+)', line.strip())
        if m:
            try: w[int(m.group(1))] = int(m.group(2).replace('_', ''), 16)
            except ValueError: w[int(m.group(1))] = None
    mclk = float(sys.argv[2]) if len(sys.argv) > 2 else 24e6
    o = lambda j: w[416 + j]
    ok = w.get(510) == 0x600D600D and w.get(511) == 0xD0E0D0E0
    print('PASS word %08x DONE %08x fails %d last code %04x' % (w.get(510) or 0, w.get(511) or 0, o(87), o(88)))
    rows = G.compute()
    print('\nAccuracy (in-sim firmware vs exact double of the echoed sequence):')
    print('%-9s %-6s %12s %12s %10s %10s' % ('f', 'chan', '|V| codes', 'exact', 'd|V| ppm', 'dphase deg'))
    for i, r in enumerate(rows):
        b = 16 * i
        for name, iw, qw, ex in (('V_RE', 2, 3, r['vr']), ('V_OUT', 4, 5, r['vo'])):
            v = complex(s32(o(b + iw)), -s32(o(b + qw))) / 65536
            dm = (abs(v) / abs(ex) - 1) * 1e6
            dp = math.degrees(cmath.phase(v / ex))
            print('%-9s %-6s %12.6f %12.6f %10.2f %10.5f' % ('%g Hz' % (r['f_mhz'] / 1e3), name, abs(v), abs(ex), dm, dp))
            ok &= abs(dm) < 100 and abs(dp) < 0.01
        for name, a, ex in (('Zm', 6, r['zm']), ('Z', 8, r['z'])):
            z = complex(s32(o(b + a)), s32(o(b + a + 1))) / 1e3
            dm = (abs(z) / abs(ex) - 1) * 1e6
            dp = math.degrees(cmath.phase(z / ex))
            print('%-9s %-6s %12.3f %12.3f %10.2f %10.5f   (Ohm; %.3f %+.3fj vs %.3f %+.3fj)' % (
                '', name, abs(z), abs(ex), dm, dp, z.real, z.imag, ex.real, ex.imag))
            ok &= abs(dm) < 300 and abs(dp) < 0.02

    print('\nTiming (hart cycles; mclk %.1f MHz):' % (mclk / 1e6))
    for i, r in enumerate(rows):
        b = 16 * i
        n_re = r["sp"] * r["p"] + r["p"] * r["m"]              # discarded + accumulated conversions
        n_out = n_re + G.D
        conv = 2 * (r['c'] + 1) * (16 + r['s'])
        cyc_re, ins_re, mt_re = o(b + 10), o(b + 11), o(b + 15)
        cyc_out, mt_out = o(b + 0), o(b + 1)
        fin_c, fin_i, ref_c = o(b + 12), o(b + 13), o(b + 14)
        point = ref_c + cyc_re + cyc_out + fin_c
        print(' %g Hz: P %d M %d, conversion %d mclk (%.1f kS/s): hart/mclk %.4f; V_RE sweep %d cyc for %d conversions'
              ' = %.2f cyc/conv (%d instret, polling incl.); V_OUT sweep %d cyc; ref build %d cyc (%.1f /entry);'
              ' finish (2x I/Q, ratio, Zf, Zm, cal) %d cyc %d instr (CPI %.2f); point total %d cyc = %.3f ms' % (
              r['f_mhz'] / 1e3, r['p'], r['m'], conv, mclk / conv / 1e3, cyc_re / mt_re, cyc_re, n_re,
              cyc_re / n_re, ins_re, cyc_out, ref_c, ref_c / r['p'], fin_c, fin_i, fin_c / fin_i, point, point / mclk * 1e3))
    mc, mi, mn = o(48), o(49), o(50)
    print(' MAC loop only (RAM buffer, %d samples): %.2f cyc/sample, %.2f instr/sample, CPI %.2f' % (mn, mc / mn, mi / mn, mc / mi))
    print('\nOverrun probe (P 40, 40 discarded + 160 accumulated conversions per sweep):')
    print(' %6s %8s %4s %10s %10s %6s' % ('period', 'kS/s', 'rc', 'cyc/conv', 'ins/conv', 'CPI'))
    best = None
    for k in range(12):
        a = o(51 + 3 * k); per, rc = a & 0xFF, s32(a >> 8 & 0xFF) if a >> 8 & 0x80 == 0 else (a >> 8 & 0xFF) - 256
        cyc, x = o(52 + 3 * k), o(53 + 3 * k)
        ins, mt = x & 0xFFFF, x >> 16
        print(' %6d %8.1f %4d %10.2f %10.2f %6.2f' % (per, mclk / per / 1e3, rc, cyc / 200, ins / 200, cyc / ins))
        if rc == 0 and best is None: best = per
    print(' shortest conversion period with no FIFO overflow: %s mclk' % best)
    print('\neisdemo:', 'PASS' if ok else 'FAIL')
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main())
