#!/usr/bin/env python3
"""Offline suite for wq5_col_gate.py (no licence, no design data): synthetic DEFs.
Prints OK on success.  [FP23F 2026-12-05]"""
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wq5_col_gate as W  # noqa: E402

HEAD = """VERSION 5.8 ;
DESIGN t ;
UNITS DISTANCE MICRONS 2000 ;
DIEAREA ( 0 0 ) ( 2000000 2000000 ) ;
VIAS 1 ;
- v7
 + VIARULE via7Array
 + CUTSIZE 720 720
 + LAYERS M7 VIA7 M8
 + CUTSPACING 1080 1080
 + ENCLOSURE 140 640 140 640
 + ROWCOL 1 2
 ;
END VIAS
COMPONENTS 1 ;
- mcu0/rom0 rom + FIXED ( 200000 200000 ) W ;
END COMPONENTS
SPECIALNETS 2 ;
%s
END SPECIALNETS
END DESIGN
"""

fails = 0


def run(body, budget=0):
    fd, p = tempfile.mkstemp(suffix=".def")
    os.write(fd, (HEAD % body).encode())
    os.close(fd)
    try:
        return W.main([p, "--size", "100", "100", "--budget", str(budget)])
    finally:
        os.unlink(p)


def ok(name, cond):
    global fails
    print("%s %s" % ("ok  " if cond else "FAIL", name))
    if not cond:
        fails += 1


# 1. a wide horizontal stripe alone: clean
ok("lone stripe passes", run("- VDD ( * VDD )\n  + ROUTED M7 10000 + SHAPE STRIPE ( 200000 300000 ) ( 500000 * ) ;") == 0)
# 2. different-net shape 0.3 um under it: M7.S.3
ok("0.3 um other-net = S3 fail", run(
    "- VDD ( * VDD )\n  + ROUTED M7 10000 + SHAPE STRIPE ( 200000 300000 ) ( 500000 * ) ;\n"
    "- VSS ( * VSS )\n  + ROUTED + SHAPE STRIPE + RECT M7 ( 300000 289000 ) ( 301600 294400 ) ;") == 1)
# 3. same-net 0.8 um pad 1.0 um from the 5 um stripe: M7.S.4
ok("1.0 um beside a wide stripe = S4 fail", run(
    "- VDD ( * VDD )\n  + ROUTED M7 10000 + SHAPE STRIPE ( 200000 300000 ) ( 500000 * )\n"
    "  NEW M7 0 + SHAPE COREWIRE ( 300000 292000 ) v7 ;") == 1)
# 4. the same pad WELDED to the stripe by a same-net RECT: one shape, clean
ok("welded pad passes", run(
    "- VDD ( * VDD )\n  + ROUTED M7 10000 + SHAPE STRIPE ( 200000 300000 ) ( 500000 * )\n"
    "  NEW M7 0 + SHAPE COREWIRE ( 300000 292000 ) v7\n"
    "  + ROUTED + SHAPE STRIPE + RECT M7 ( 299000 291000 ) ( 301000 296000 ) ;") == 0)
# 5. budget admits it
ok("budget 1 admits one hazard", run(
    "- VDD ( * VDD )\n  + ROUTED M7 10000 + SHAPE STRIPE ( 200000 300000 ) ( 500000 * ) ;\n"
    "- VSS ( * VSS )\n  + ROUTED + SHAPE STRIPE + RECT M7 ( 300000 289000 ) ( 301600 294400 ) ;", budget=1) == 0)
# 6. nothing in the window is an ERROR, not a pass
ok("empty window = ERROR", run("- VDD ( * VDD )\n  + ROUTED M7 10000 + SHAPE STRIPE ( 1800000 1800000 ) ( 1900000 * ) ;") == 2)
# 7. via enclosure geometry: 1 x 2 cuts, M7 bottom enclosure 0.07 x 0.32
fd, p = tempfile.mkstemp(suffix=".def")
os.write(fd, (HEAD % "- VDD ( * VDD )\n  + ROUTED M7 0 + SHAPE COREWIRE ( 300000 300000 ) v7 ;").encode())
os.close(fd)
comps, shapes, unknown = W.parse_def(p)
os.unlink(p)
r = shapes[0]
ok("via M7 rect x span 1.62 um", abs((r[3] - r[1]) - (2 * 0.36 + 0.54 + 2 * 0.07)) < 1e-6)
ok("via M7 rect y span 1.0 um", abs((r[4] - r[2]) - (0.36 + 2 * 0.32)) < 1e-6)
ok("rom box rotated W", W.rom_box(comps, "mcu0/rom0", (100.0, 50.0)) == (100.0, 100.0, 150.0, 200.0))

print("OK" if fails == 0 else "FAILED %d" % fails)
sys.exit(1 if fails else 0)
