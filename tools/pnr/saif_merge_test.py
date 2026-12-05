#!/usr/bin/env python3
"""saif_merge_test.py -- offline suite for saif_merge.py (python3.6, no licence).  Last line: 'saif_merge_test: N passed, M failed'."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import saif_merge as S  # noqa: E402

W = """(SAIFILE
  (SAIFVERSION "2.0")
  (DIRECTION "backward")
  (DATE "%s")
  (DIVIDER . )
  (TIMESCALE 1 fs )
  (DURATION  %d)
  (INSTANCE "hart_tile_pt" hart1
     (PORT
        (clk
           (T0 %d) (T1 %d) (TX 0)
           (TZ 0) (TB 0) (TC %d)
        )
     )
     (NET
        (n\\[1\\]
           (T0 %d) (T1 %d) (TX 0)
           (TZ 0) (TB 0) (TC %d) (IG 1)
        )
     )
  )
)
"""
w0 = W % ("Dec 05 2026 00:44:30", 1000, 500, 500, 48, 900, 100, 7)
w1 = W % ("Dec 05 2026 00:45:30", 2000, 1000, 1000, 96, 1000, 1000, 13)
np_ = nf = 0


def ok(name, cond):
    global np_, nf
    if cond:
        np_ += 1
    else:
        nf += 1
        print("FAIL:", name)


def err(name, fn):
    global np_, nf
    try:
        fn()
    except ValueError:
        np_ += 1
        return
    nf += 1
    print("FAIL (no error):", name)


out, dur = S.merge([w0, w1])
ok("duration summed", dur == 3000 and "(DURATION  3000)" in out)
ok("counts summed", "(TC 144)" in out and "(TC 20)" in out and "(T1 1100)" in out and "(IG 2)" in out)
ok("structure kept", out.count("(INSTANCE") == 1 and "n\\[1\\]" in out)
ok("toggles", S.toggles(out) == 164 and S.toggles(w0) == 55)
ok("single window is identity", S.merge([w0])[0] == w0)
err("different skeleton refused", lambda: S.merge([w0, w1.replace("n\\[1\\]", "n\\[2\\]")]))
err("different timescale refused", lambda: S.merge([w0, w1.replace("1 fs", "1 ps")]))
err("no duration refused", lambda: S.merge([w0.replace("(DURATION  1000)", "")]))
err("no counts refused", lambda: S.parse("(DURATION 5) (TIMESCALE 1 fs)"))
sc = S.scale(w0, 3.0)
ok("scale multiplies TC/IG only", S.toggles(sc) == 165 and "(T0 500)" in sc and "(DURATION  1000)" in sc and "(IG 3)" in sc)
ok("timescale seconds", abs(S.timescale_s("1 fs") - 1e-15) < 1e-30 and abs(S.timescale_s("10 ns") - 1e-8) < 1e-20)
err("bad timescale refused", lambda: S.timescale_s("1 parsec"))
print("saif_merge_test: %d passed, %d failed" % (np_, nf))
sys.exit(1 if nf else 0)
