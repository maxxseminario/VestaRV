#!/usr/bin/env python3
"""Emit fabric_props / fabric_witness for an arbitrary master count.

fabric_props.psl and fabric_witness.psl name arb_gnt(0..3) and a two-bit
s_master, so their shape is fixed at N=4. Castalia's fabric is not 4: the
shipped mp_arbiter has 5 harts plus the non-hart masters (see hdl/common/MCU.vhd,
`mp_arb0`). This script restates the same contracts at N, per master, so a
property never goes missing for the masters the N=4 text cannot name.

  gen_fabric_psl.py --n 5 --mode props   --out fabric_props_n5.psl
  gen_fabric_psl.py --n 7 --mode witness --out fabric_witness_n7.psl

P_RESV_GATED_IS_QUIET is deliberately NOT carried over: its body is a tautology
(see formal_lec.md). It stays in the N=4 file until the owner rules on it.
"""
import argparse


def clog2(v):
    w = 0
    while 2 ** w < v:
        w += 1
    return w


def props(n):
    mw = max(1, clog2(n))
    zero = '"%s"' % ("0" * n)
    out = ["vunit fabric_props (arb_lat_tb(sim)) {",
           "    default clock is rising_edge(clk);", ""]
    pairs = ["not (arb_gnt(%d) = '1' and arb_gnt(%d) = '1')" % (i, j)
             for i in range(n) for j in range(i + 1, n)]
    out.append("    P_ARB_MUTEX : assert always (\n        %s);"
               % " and\n        ".join(pairs))
    out.append("    P_ARB_SEN_UNDER_GRANT : assert always (\n"
               "        (s_en = '1') -> (arb_gnt /= %s));" % zero)
    for i in range(n):
        out.append("    P_ATTRIB_M%d : assert always ((s_en = '1' and s_master = "
                   "\"%s\") -> (arb_gnt(%d) = '1'));"
                   % (i, format(i, "0%db" % mw), i))
    for i in range(n):
        out.append("    P_NOREGRANT_M%d : assert always ((arb_done(%d) = '1') ->\n"
                   "        next ((arb_gnt(%d) = '0') until (a_req(%d) = '0')));"
                   % (i, i, i, i))
    out.append("    P_RESV_SUPPRESS_ONLY : assert always (\n"
               "        (s_we_g /= s_we) -> (s_we_g = \"0000\"));")
    out.append("}")
    return "\n".join(out) + "\n"


def witness(n):
    mw = max(1, clog2(n))
    zero = '"%s"' % ("0" * n)
    out = ["vunit fabric_witness (arb_lat_tb(sim)) {",
           "    default clock is rising_edge(clk);", "",
           "    W_GRANTED       : assert never {arb_gnt /= %s};" % zero,
           "    W_SEN           : assert never {s_en = '1'};"]
    for i in range(n):
        out.append("    W_ATTRIB_M%d     : assert never {s_en = '1' and s_master = "
                   "\"%s\"};" % (i, format(i, "0%db" % mw)))
    for i in range(n):
        out.append("    W_DONE_M%d       : assert never {arb_done(%d) = '1'};" % (i, i))
    for i in range(n):
        out.append("    W_REQ_STALE_M%d  : assert never {arb_done(%d) = '1' and "
                   "a_req(%d) = '1'};" % (i, i, i))
    out.append("    W_RESV_SUPPRESS : assert never {s_we_g /= s_we};")
    out.append("    W_LOCK_HELD     : assert never {a_lock /= %s};" % zero)
    out.append("}")
    return "\n".join(out) + "\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--n", type=int, required=True)
    ap.add_argument("--mode", choices=["props", "witness"], required=True)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    with open(a.out, "w") as fh:
        fh.write(props(a.n) if a.mode == "props" else witness(a.n))


if __name__ == "__main__":
    main()
