#!/usr/bin/env python3
"""VestaRV: contract check on the fpu_vec_gen output consumed by fpu_tb.vhd.

Proves the emitted file has the fixed-width record layout fpu_tb.vhd parses, that kind and op
stay inside the ranges its MNAMES and SNAMES tables index, and that both FPU flavours are
exercised, and that every operation raises every flag it can in every rounding mode. Exit 0
passes.
"""

import re
import sys

# K OO R AAAAAAAA BBBBBBBB CCCCCCCC RRRRRRRR FF
LINE_RE = re.compile(
    r"^([01]) (\d{2}) (\d) "
    r"([0-9A-F]{8}) ([0-9A-F]{8}) ([0-9A-F]{8}) ([0-9A-F]{8}) ([0-9A-F]{2})$"
)

MULTI_OP_MAX = 12   # FCVT_S_WU, the last entry of fpu_tb.vhd's MNAMES
SIMPLE_OP_MAX = 8   # FCLASS, the last entry of fpu_tb.vhd's SNAMES
# Flags each operation can raise, {NV,DZ,OF,UF,NX}. A subnormal sum is always exact, so no UF.
REACHABLE_FLAGS = {0: 0x15, 1: 0x15, 2: 0x17, 3: 0x1F, 4: 0x11, 5: 0x17, 6: 0x17, 7: 0x17,
                   8: 0x17, 9: 0x11, 10: 0x11, 11: 0x01, 12: 0x01}
MIN_VECTORS = 1000  # A sane floor; the generator emits tens of thousands.


def main(argv):
    if len(argv) != 2:
        print("usage: fpu_vectors_format_test.py <vector-file>")
        return 2
    path = argv[1]

    errors = []
    n_multi = 0
    n_simple = 0
    rounding_modes = set()
    multi_ops = set()
    simple_ops = set()
    raised = {}

    with open(path, "r") as fh:
        for lineno, raw in enumerate(fh, start=1):
            line = raw.rstrip("\n")
            m = LINE_RE.match(line)
            if not m:
                errors.append("line %d: does not match the record format: %r"
                              % (lineno, line))
                if len(errors) > 20:
                    break
                continue
            kind = int(m.group(1))
            op = int(m.group(2))
            rm = int(m.group(3))
            flags = int(m.group(8), 16)

            if kind == 0:
                n_multi += 1
                multi_ops.add(op)
                raised[op, rm] = raised.get((op, rm), 0) | flags
                if op > MULTI_OP_MAX:
                    errors.append("line %d: multi op %d exceeds MNAMES range 0..%d"
                                  % (lineno, op, MULTI_OP_MAX))
            else:
                n_simple += 1
                simple_ops.add(op)
                if op > SIMPLE_OP_MAX:
                    errors.append("line %d: simple op %d exceeds SNAMES range 0..%d"
                                  % (lineno, op, SIMPLE_OP_MAX))

            rounding_modes.add(rm)
            if rm > 4:
                errors.append("line %d: rounding mode %d outside 0..4" % (lineno, rm))
            if flags & ~0x1F:
                errors.append("line %d: flag byte %02X sets a bit above NV"
                              % (lineno, flags))

    total = n_multi + n_simple
    if total < MIN_VECTORS:
        errors.append("only %d vectors, expected at least %d" % (total, MIN_VECTORS))
    if n_multi == 0:
        errors.append("no kind 0 (multi-cycle fpu) vectors emitted")
    if n_simple == 0:
        errors.append("no kind 1 (combinational fpu_simple) vectors emitted")
    if rounding_modes != {0, 1, 2, 3, 4}:
        errors.append("rounding modes exercised = %s, expected all of 0..4"
                      % sorted(rounding_modes))
    if multi_ops != set(range(MULTI_OP_MAX + 1)):
        errors.append("multi ops exercised = %s, expected all of 0..%d"
                      % (sorted(multi_ops), MULTI_OP_MAX))
    if simple_ops != set(range(SIMPLE_OP_MAX + 1)):
        errors.append("simple ops exercised = %s, expected all of 0..%d"
                      % (sorted(simple_ops), SIMPLE_OP_MAX))

    for op, reachable in REACHABLE_FLAGS.items():
        for rm in range(5):
            if raised.get((op, rm), 0) != reachable:
                errors.append("op %d rm %d raises flags %02X, expected %02X"
                              % (op, rm, raised.get((op, rm), 0), reachable))

    print("vectors: %d total (%d multi-cycle, %d combinational)"
          % (total, n_multi, n_simple))
    if errors:
        for e in errors:
            print("FAIL: %s" % e)
        return 1
    print("PASS: fpu vector record contract holds")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
