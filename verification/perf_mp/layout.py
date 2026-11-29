"""perf_mp's fixed addresses, derived from the generator's outputs instead of written as literals.

The harness keeps its run-protocol words, its stacks and the print window that perf_mon watches in a reserved block
at the TOP of the shared bulk RAM, so they move with memory.sharedBulkRamSize (O18 took it 64 -> 48 KiB and left the
old 0x1E000/0x1F000 literals in the unmapped 0x1C000-0x1FFFF, where every READY poll read zero and the runs spun).

Source of truth: platform/common/config/ChipConfig.resolved.json (the no-CONFIG generation the tracked MCU.vhd is),
cross-checked against the generated linker map tools/build/linker-scripts/memory.x.

Reserved block, offsets from RSV = SH_END - 0x900 (2.25 KiB, the least that holds it; Dhrystone's five Arr_2_Glob
copies need the rest, see run_bench.dh_arr2):
  +0x000 READY[h] (4*h)   +0x040 GO   +0x060 DONE[h] (4*h)   +0x080 COMMON   +0x100 PRIVW[h] (0x40*h)
  +0x240 IRQSTK[h] (0x40*h, sp = IRQSTK + 0x40*h + 0x3C)     +0x380 SHBSS (default .shbss, empty for CoreMark)
  +0x400 PRINT[h] (0x100*h, five harts, to SH_END)           SH_END-4 STATS (store = dump/clear arbiter stats)
"""
import json
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))


def _memory_x(name):
    s = open(os.path.join(ROOT, "tools/build/linker-scripts/memory.x")).read()
    m = re.search(r"^\s*%s\s*\([^)]*\)\s*:\s*ORIGIN\s*=\s*(0x[0-9A-Fa-f]+)\s*,\s*LENGTH\s*=\s*(0x[0-9A-Fa-f]+)" % name, s, re.M)
    assert m, "memory.x has no %s region" % name
    return int(m.group(1), 16), int(m.group(2), 16)


_cfg = json.load(open(os.path.join(ROOT, "platform/common/config/ChipConfig.resolved.json")))
SH_END = int(_cfg["derived"]["sharedRamEndAddress"], 16) + 1          # first byte past the last shared bank
SH_BASE = SH_END - int(_cfg["memory"]["sharedBulkRamSize"])
NPU_BASE, NPU_SIZE = _memory_x("NPU_RAM")
assert (SH_BASE, SH_END - SH_BASE) == _memory_x("SHARED_RAM"), "ChipConfig.resolved.json and memory.x disagree"
assert NPU_SIZE == int(_cfg["memory"]["npuStagingRamSize"]), "NPU staging RAM size disagrees"

IMG_LO = 0x10900            # first byte above the bootrom mailbox, loader rows and RUNMASK (0x108F0)
NH = 5

RSV = SH_END - 0x900        # bottom of the reserved block; images must end at or below it
READY = RSV + 0x000
GO = RSV + 0x040
DONE = RSV + 0x060
COMMON = RSV + 0x080
PRIVW = RSV + 0x100
IRQSTK = RSV + 0x240
SHBSS = RSV + 0x380
PRINT = RSV + 0x400
PRINT_STRIDE = 0x100
STATS = SH_END - 4
assert PRINT + PRINT_STRIDE * NH <= SH_END and IRQSTK + 0x40 * NH <= SHBSS

# -D flags for crt_mp.S / port.c (they #error without them), and the perf_top generics perf_mon decodes.
CPP_DEFS = ["-DPERF_READY=%#x" % READY, "-DPERF_GO=%#x" % GO, "-DPERF_DONE=%#x" % DONE,
            "-DPERF_PRINT=%#x" % PRINT, "-DPERF_STATS=%#x" % STATS]
GENERICS = {"PRINT_LO": PRINT, "PRINT_HI": SH_END}


def print_base(h):
    return PRINT + PRINT_STRIDE * h


def in_shared(a, n=1):
    return SH_BASE <= a and a + n <= SH_END


if __name__ == "__main__":
    for k in ("SH_BASE", "SH_END", "NPU_BASE", "RSV", "READY", "GO", "DONE", "COMMON", "PRIVW", "IRQSTK", "SHBSS",
              "PRINT", "STATS"):
        print("%-8s %#x" % (k, globals()[k]))
