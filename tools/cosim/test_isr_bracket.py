#!/usr/bin/python3.6
# coding: utf-8
"""VestaRV: unit tests for the ISR bracket and the B4 --isr-exec mode. Exit 0 all pass, 1 otherwise.

Three layers, each with its negative control next to it:
  * compare.py on hand-written fixtures: the V4 §6.1 skip-bracket shapes that had no test
    (SEQUENTIAL no-op, TRAP landing mismatch, TRAP-in-TRAP stack, unclosed TRAP) and the B4
    meip window (CLAIM read of 0x7800, ignite, COMPLETE) in both modes;
  * mk_inject.py on the same fixtures: the main-line + per-bracket inject partition, the two
    realignment points per executed bracket, the ignite step, the iret sp+4 (G 02 = pop + 4);
  * vesta_ref by EXECUTION (self-skips without a built reference): the per-bracket segment is
    really consumed, and a plant at retire i lands before retire i.
The fixtures follow the wire shapes measured on rv32ui-p-shirq hart 1 and rv32ui-p-irqctx hart 0
(2026-11-28, main d5ca4ff).
"""

from __future__ import print_function

import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from test_compare import Harness, HEADER, BRK_RTL, BRK_SPIKE, sub, PY   # noqa: E402
import compare                                                          # noqa: E402

MKINJ = os.path.join(HERE, "mk_inject.py")

# The meip window, in the MEIP_DISPATCHER's own order (riscv_test.h:243): vector
# jal, CLAIM read of 0x7800, the handler's `ignite`, COMPLETE store, iret. One
# MMIO load on each side of the window, so the inject partition has a main-line
# entry before and after the per-bracket segment.
MEIP_RTL = """\
R 00 00000100 00008200 00012083 01 000000aa
M 00 00000100 L 00004204 4 000000aa
# IRQPUSH 00 00000101 0000bfec 4 00008204
T 00 00000101 8000007f 00008204 00008154 3
R 00 00000102 00008154 7ad0006f 00 00000000
R 00 00000103 00009100 000083b7 07 00008000
R 00 00000104 00009104 8003a303 06 00000055
M 00 00000104 L 00007800 4 00000055
R 00 00000105 00009108 0200100b 00 00000000
R 00 00000106 0000910c 8063a023 00 00000000
M 00 00000106 S 00007800 4 00000055
# IRETPOP 00 00000107 0000bfec
X 00 00000107 iret
R 00 00000108 00008204 00012183 03 000000bb
M 00 00000108 L 00004204 4 000000bb
""".splitlines(True)

# What the reference logs when it EXECUTES the body (ignite stepped over).
MEIP_SPIKE_EXEC = """\
core   0: 3 0x00008200 (0x00012083) x1  0x000000aa mem 0x00004204
core   0: 3 0x00008154 (0x7ad0006f)
core   0: 3 0x00009100 (0x000083b7) x7  0x00008000
core   0: 3 0x00009104 (0x8003a303) x6  0x00000055 mem 0x00007800
core   0: 3 0x0000910c (0x8063a023) mem 0x00007800 0x00000055
core   0: 3 0x00008204 (0x00012183) x3  0x000000bb mem 0x00004204
""".splitlines(True)

# What it logs when the whole window is skipped (V4 behaviour).
MEIP_SPIKE_SKIP = [MEIP_SPIKE_EXEC[0], MEIP_SPIKE_EXEC[5]]

# A TRAP window that moves sp itself, irqctx-shaped (c.addi sp,-8 / c.addi sp,8):
# the ISR's last explicit x2 write is 0000bfec, the RTL's post-iret sp is
# 0000bff0 because IRQ_REST adds 4 that no R record shows.
SP_RTL = """\
R 00 00000100 00008200 a011 00 00000000
# IRQPUSH 00 00000101 0000bfec 4 00008202
T 00 00000101 8000007f 00008202 0000814c 3
R 00 00000102 0000814c 1161 02 0000bfe4
R 00 00000103 0000814e 0121 02 0000bfec
# IRETPOP 00 00000104 0000bfec
X 00 00000104 iret
R 00 00000105 00008202 4081 01 00000000
""".splitlines(True)

# TRAP inside TRAP: the inner `X iret` must not close the outer window.
NEST_T_RTL = """\
R 00 00000100 00008200 a011 00 00000000
# IRQPUSH 00 00000101 0000bfec 4 00008204
T 00 00000101 8000007f 00008204 0000814c 3
R 00 00000102 0000814c 4081 01 00000000
T 00 00000103 8000007f 0000814e 00008150 3
R 00 00000104 00008150 4101 02 00000000
X 00 00000105 iret
M 00 00000106 S 0000bfec 4 00008210
# IRETPOP 00 00000107 0000bfec
X 00 00000107 iret
R 00 00000108 00008210 4381 07 00000000
""".splitlines(True)

UNCLOSED_T_RTL = NEST_T_RTL[:6]


def run(cmd):
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    so, se = p.communicate()
    return p.returncode, so.decode(), se.decode()


def mk(tdir, name, lines, extra=()):
    """Run mk_inject on a fixture; return (rc, stderr, inject records, bracket text)."""
    tr = os.path.join(tdir, name + ".trace")
    with open(tr, "w") as fh:
        fh.write(HEADER)
        fh.writelines(lines)
    inj = os.path.join(tdir, name + ".inject")
    brk = os.path.join(tdir, name + ".bracket")
    rc, _, se = run([PY, MKINJ, "--rtl", tr, "-o", inj, "--bracket-out", brk,
                     "--entry", "0x8200", "--mmio", "0x4000:0x4000"] + list(extra))
    recs = []
    if os.path.exists(inj):
        recs = [l.split() for l in open(inj) if l.strip() and not l.startswith("#")]
    text = open(brk).read() if os.path.exists(brk) else ""
    return rc, se, recs, text


def data_lines(text, tag):
    return [l.split("#")[0].strip() for l in text.splitlines()
            if l.startswith(tag + " ")]


def compare_cases(h):
    X = ("--bracket-isr", "--isr-exec")

    # V4 §6.1 skip-bracket shapes that had no unit test
    h.case("6.1 SEQUENTIAL TRAP bracket is a visible no-op",
           0, [HEADER] + MEIP_RTL, MEIP_SPIKE_SKIP, extra=("--bracket-isr",),
           expect_in_stderr=["case=SEQUENTIAL", "-- no-op (epc==resume)",
                             "src=85 (meip)", "isr_loads=1",
                             "compared records       4"])
    h.case("6.1 TRAP REDIRECTED landing mismatch -> EXIT_DIVERGE",
           1, [HEADER] + sub(BRK_RTL, 2, "4 00008210", "4 00008214"), BRK_SPIKE,
           extra=("--bracket-isr",),
           expect_in_stdout=["ISR BRACKET 0: RESUME PC MISMATCH",
                             "expected resume     : 00008214",
                             "actual resume       : 00008210"])
    h.case("6.1 TRAP inside TRAP partitions as a STACK",
           0, [HEADER] + NEST_T_RTL, BRK_SPIKE, extra=("--bracket-isr",),
           expect_in_stderr=["bracket census         1 bracket(s)", "nested=1",
                             "case=REDIRECTED",
                             "expected=00008210 actual=00008210  OK"])
    h.case("6.1 control: drop the inner iret -> UNTERMINATED",
           1, [HEADER] + NEST_T_RTL[:6] + NEST_T_RTL[7:], BRK_SPIKE,
           extra=("--bracket-isr",), expect_in_stdout=["IS UNTERMINATED"])
    h.case("6.1 a TRAP with no X iret before EOF is refused",
           1, [HEADER] + UNCLOSED_T_RTL, BRK_SPIKE[:1], extra=("--bracket-isr",),
           expect_in_stdout=["BRACKET 0 IS UNTERMINATED"])

    # B4 --isr-exec on the meip window
    h.case("B4 exec: meip body COMPARED, ignite stepped over",
           0, [HEADER] + MEIP_RTL, MEIP_SPIKE_EXEC, extra=X,
           expect_in_stderr=["1 of 1 bracket(s) EXECUTED",
                             "isr-exec=YES  6 body record(s) COMPARED",
                             "compared records       10"])
    h.case("B4 control: exec stream against a SKIPPING reference diverges",
           1, [HEADER] + MEIP_RTL, MEIP_SPIKE_SKIP, extra=X,
           expect_in_stdout=["DIVERGENCE at compared record #2"])
    h.case("B4 control: skip stream against an EXECUTING reference diverges",
           1, [HEADER] + MEIP_RTL, MEIP_SPIKE_EXEC, extra=("--bracket-isr",),
           expect_in_stdout=["DIVERGENCE at compared record #2"])
    bad_claim = sub(MEIP_RTL, 6, "06 00000055", "06 00000056")
    h.case("B4 exec: a wrong CLAIM-read rdval inside the ISR is CAUGHT",
           1, [HEADER] + bad_claim, MEIP_SPIKE_EXEC, extra=X,
           expect_in_stdout=["rdval: rtl=00000056 spike=00000055"])
    h.case("B4 control: the same wrong rdval is INVISIBLE to the skip bracket",
           0, [HEADER] + bad_claim, MEIP_SPIKE_SKIP, extra=("--bracket-isr",))
    bad_cpl = sub(MEIP_RTL, 10, "4 00000055", "4 00000054")
    h.case("B4 exec: a wrong COMPLETE store inside the ISR is CAUGHT",
           1, [HEADER] + bad_cpl, MEIP_SPIKE_EXEC, extra=X,
           expect_in_stdout=["data: rtl=00000054 spike=00000055"])

    # fallbacks: the window is skipped, and the reason is printed
    other = sub(MEIP_RTL, 8, "0200100b", "0000200b")
    h.case("B4 fallback: another custom opcode -> skip bracket, reason printed",
           0, [HEADER] + other, MEIP_SPIKE_SKIP, extra=X,
           expect_in_stderr=["0 of 1 bracket(s) EXECUTED",
                             "isr-exec=no   (custom opcode 0000200b"])
    wrongvec = sub(MEIP_RTL, 4, "00008154 7ad0006f", "00008158 7ad0006f")
    h.case("B4 fallback: first ISR retire not at the vector",
           0, [HEADER] + wrongvec, MEIP_SPIKE_SKIP, extra=X,
           expect_in_stderr=["!= vector 00008154"])
    h.case("B4 fallback: nested window",
           0, [HEADER] + NEST_T_RTL, BRK_SPIKE, extra=X,
           expect_in_stderr=["isr-exec=no   (nested window)"])
    nopush = [l for l in MEIP_RTL if "IRQPUSH" not in l]
    h.case("B4 fallback: no '# IRQPUSH' -> no sp to realign to",
           0, [HEADER] + nopush, MEIP_SPIKE_SKIP, extra=X,
           expect_in_stderr=["no usable '# IRQPUSH'"])
    h.case("B4 usage: --isr-exec without --bracket-isr is refused",
           5, [HEADER] + MEIP_RTL, MEIP_SPIKE_EXEC, extra=("--isr-exec",))


def mk_inject_cases(h):
    tdir = tempfile.mkdtemp(prefix="cosim_b4_")
    try:
        # x2 across the hidden iret pop (skip mode)
        rc, se, _, txt = mk(tdir, "sp", SP_RTL)
        g = data_lines(txt, "G")
        h.check("B4 skip: G 02 is the '# IRETPOP' address + 4 (iret sp+4)",
                rc == 0 and "G 1 02 0000bff0" in g and "G 1 02 0000bfec" not in g,
                "rc=%d G=%r" % (rc, g))
        rc, se, _, txt = mk(tdir, "sp_ctl", SP_RTL, ("--no-iret-sp",))
        g = data_lines(txt, "G")
        h.check("B4 control: --no-iret-sp restores the pre-B4 (wrong) bfec",
                rc == 0 and "G 1 02 0000bfec" in g, "rc=%d G=%r" % (rc, g))

        # two realignment points (exec)
        rc, se, _, txt = mk(tdir, "sp_x", SP_RTL, ("--isr-exec",))
        want = ["S 1 0000bfec 4 00008202", "G 1 02 0000bfec", "B 1 0000814c",
                "G 3 02 0000bff0", "B 3 00008202"]
        got = data_lines(txt, "S") + data_lines(txt, "G") + data_lines(txt, "B")
        h.check("B4 exec: entry (push, sp-4, vector) and exit (sp+4, resume)",
                rc == 0 and sorted(got) == sorted(want),
                "rc=%d got %r want %r" % (rc, got, want))
        h.check("B4 exec: ref_retires counts the executed body",
                "ref_retires=4 rtl_retires=4" in se, se[-400:])

        # the inject partition on the meip window
        rc, se, recs, txt = mk(tdir, "meip_skip", MEIP_RTL)
        h.check("B4 skip: the CLAIM read is DROPPED from the main line",
                rc == 0 and [r[0] for r in recs] == ["00004204", "00004204"]
                and "DROPPED L 00007800 4 00000055" in txt,
                "rc=%d inject=%r" % (rc, recs))
        rc, se, recs, txt = mk(tdir, "meip_exec", MEIP_RTL, ("--isr-exec",))
        h.check("B4 exec: the CLAIM read is the bracket SEGMENT, in order",
                rc == 0 and [(r[0], r[2]) for r in recs] ==
                [("00004204", "000000aa"), ("00007800", "00000055"),
                 ("00004204", "000000bb")],
                "rc=%d inject=%r" % (rc, recs))
        b = data_lines(txt, "B")
        h.check("B4 exec: ignite stepped over by a B to the next RTL pc",
                b == ["B 1 00008154", "B 4 0000910c", "B 5 00008204"],
                "B records %r" % (b,))
        h.check("B4 exec: mk_inject's plan names the window EXECUTE",
                "-> EXECUTE" in se and "1 of 1 bracket(s) EXECUTED" in se,
                se[-400:])
        rc, se, recs, txt = mk(tdir, "meip_other",
                               sub(MEIP_RTL, 8, "0200100b", "0000200b"),
                               ("--isr-exec",))
        h.check("B4 exec fallback: same reason as compare.py, CLAIM dropped",
                rc == 0 and "skip (custom opcode 0000200b" in se
                and [r[0] for r in recs] == ["00004204", "00004204"],
                "rc=%d inject=%r stderr=%r" % (rc, recs, se[-300:]))
        tr = os.path.join(tdir, "meip_other.trace")
        plan = compare.isr_exec_plan(tr, "00008200")
        h.check("B4 the plan is ONE function shared by both tools",
                list(plan.values()) == ["custom opcode 0000200b at pc 00009108"],
                "plan=%r" % (plan,))
        tr = os.path.join(tdir, "x.trace")
        with open(tr, "w") as fh:
            fh.write(HEADER)
            fh.writelines(MEIP_RTL)
        rc, _, se = run([PY, MKINJ, "--rtl", tr, "-o", tr + ".inj",
                         "--isr-exec"])
        h.check("B4 usage: mk_inject --isr-exec without --bracket-out refused",
                rc == 1 and "requires --bracket-out" in se, "rc=%d" % rc)
    finally:
        shutil.rmtree(tdir, ignore_errors=True)


def vesta_ref_cases(h):
    vref = os.path.abspath(os.path.join(HERE, "..", "..", "xcelium", "riscv_test",
                                        "behavioral_mp", "cosim_work", "vesta_ref"))
    env_sh = os.path.expanduser("~/local/spike_env.sh")
    if not (os.path.exists(vref) and os.path.exists(env_sh)):
        print("SKIP  B4 vesta_ref execution cases (no built vesta_ref)")
        return
    tdir = tempfile.mkdtemp(prefix="cosim_b4ref_")

    def word(v):
        return bytes(bytearray([(v >> s) & 0xff for s in (0, 8, 16, 24)]))

    try:
        img = bytearray(0x8110)
        code = {0x8000: 0x00000013,     # nop
                0x8004: 0x00010293,     # addi t0,sp,0      (sees the exit sp)
                0x8008: 0x00000013,     # nop
                0x8100: 0x000083b7,     # lui  t2,0x8
                0x8104: 0x8003a303,     # lw   t1,-2048(t2) CLAIM @ 0x7800
                0x8108: 0x0200100b,     # ignite (stepped over)
                0x810c: 0x00012283}     # lw   t0,0(sp)     the stacked PC
        for a, v in code.items():
            img[a:a + 4] = word(v)
        prog = os.path.join(tdir, "p.bin")
        open(prog, "wb").write(bytes(img))
        base = ["S 1 0000bfec 4 00008004", "G 1 02 0000bfec", "B 1 00008100",
                "B 3 0000810c", "G 4 02 0000bff0", "B 4 00008004"]

        def ref(tag, inject, extra_brk=()):
            inj = os.path.join(tdir, tag + ".inject")
            open(inj, "w").write(inject)
            brk = os.path.join(tdir, tag + ".bracket")
            rows = base + list(extra_brk)
            rows.sort(key=lambda l: int(l.split()[1]))
            open(brk, "w").write("\n".join(rows) + "\n")
            log = os.path.join(tdir, tag + ".log")
            cmd = (". %s; %s cosim --rom %s --rom-base 0x0 --rom-format bin "
                   "--pc 0x8000 --mem 0x0:0x20000 --mmio 0x4000:0x4000 "
                   "--isa rv32imac_zicsr --priv m --instructions 6 "
                   "--inject %s --bracket %s --log %s"
                   % (env_sh, vref, prog, inj, brk, log))
            rc, so, se = run(["bash", "-c", cmd])
            return rc, (open(log).read() if os.path.exists(log) else ""), se

        rc, log, se = ref("ok", "00007800 4 00000055\n")
        h.check("B4 ref: the per-bracket CLAIM segment is CONSUMED by the body",
                rc == 0 and "0x00008104 (0x8003a303) x6  0x00000055" in log,
                "rc=%d log=%r se=%r" % (rc, log[-400:], se[-300:]))
        h.check("B4 ref: the entry push is visible to the body (stacked PC)",
                "0x0000810c (0x00012283) x5  0x00008004" in log, log[-400:])
        h.check("B4 ref: ignite is never executed (stepped over)",
                "0x00008108" not in log, log[-400:])
        h.check("B4 ref: exit realigns sp to pop+4 and resumes",
                "0x00008004 (0x00010293) x5  0x0000bff0" in log, log[-400:])
        rc, log, se = ref("noseg", "")
        h.check("B4 ref control: without the segment the reference REFUSES (7)",
                rc == 7 and "INJECT-EXHAUSTED" in se, "rc=%d se=%r" % (rc, se[-300:]))
        rc, log, se = ref("p_at", "00007800 4 00000055\n",
                          ["P 3 0000bfec 4 12345678"])
        h.check("6.1 plant at retire i is applied BEFORE retire i",
                "0x0000810c (0x00012283) x5  0x12345678" in log, log[-400:])
        rc, log, se = ref("p_after", "00007800 4 00000055\n",
                          ["P 4 0000bfec 4 12345678"])
        h.check("6.1 control: a plant at i+1 is NOT seen by retire i",
                "0x0000810c (0x00012283) x5  0x00008004" in log, log[-400:])
    finally:
        shutil.rmtree(tdir, ignore_errors=True)


def main():
    h = Harness()
    compare_cases(h)
    mk_inject_cases(h)
    vesta_ref_cases(h)
    h.cleanup()
    print("")
    print("%d/%d cases passed" % (h.passed, h.passed + h.failed))
    return 0 if h.failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
