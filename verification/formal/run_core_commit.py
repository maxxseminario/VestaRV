#!/usr/bin/env python3
"""K7 deferrals 1 and 2: witness and mutate the F4b clause and the S3 PERM tables.

Two questions, kept apart because a green answer to one says nothing of the other:

  witness   Did the stimulus reach each clause?  core_commit_witness.psl, union
            over the image set.  Every witness that stays silent is listed.
  mutate    Would the assertion notice?  Each permission-table row is deleted from
            a SCRATCH copy of vesta.vhd and the image that reached it is re-run;
            the S3 PERM assertion must name that state.  F4b has its own mutant.

hdl/ is never written.  This is SIMULATION on a single bare core; the property is
hart-count independent because it is one core's FSM.

    run_core_commit.py --work DIR --images DIR [--irq] [--stage witness|mutate|all]

rc 0 every reached row was killed and every expected witness fired, 1 otherwise,
2 infrastructure.
"""
import argparse
import concurrent.futures as cf
import json
import os
import re
import shutil
import subprocess
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
FORMAL = os.path.join(ROOT, "verification", "formal")
VESTA = "hdl/common/vesta/vesta.vhd"
TB = "opensource_sim/isa/vesta_isa_tb.vhd"
FLAGS = ["--std=08", "-fsynopsys", "-fpsl"]
TABLES = [("rd", "rd_commit_allowed", "rd commit"),
          ("sp", "sp_commit_allowed", "sp commit"),
          ("st", "st_commit_allowed", "store lanes")]
# The rows the bare bench cannot reach, stated up front so a silent one is judged
# against a reason and not just tolerated.
EXPECTED_SILENT = {
    "INITIALIZE": "finding SN-1: unreachable by design",
}


def rtl_list():
    txt = open(os.path.join(ROOT, "opensource_sim/isa/defs.bzl")).read()
    body = re.search(r"VESTA_ISA_RTL = \[(.*?)\]", txt, re.S).group(1)
    return re.findall(r'"([^"]+)"', body)


def table_rows(src):
    rows = []
    for key, const, what in TABLES:
        m = re.search(r"constant %s\s*:\s*\w+\s*:=\s*\((.*?)\);" % const, src, re.S)
        for st in re.findall(r"^\s*(\w+)\s*=>", m.group(1), re.M):
            if st.lower() != "others":
                rows.append((key, const, what, st))
    return rows


def delete_row(src, const, state):
    m = re.search(r"(constant %s\s*:\s*\w+\s*:=\s*\()(.*?)(\);)" % const, src, re.S)
    body, n = re.subn(r"^\s*%s\s*=>.*\n" % state, "", m.group(2), count=1, flags=re.M)
    if n != 1:
        raise SystemExit("row %s not found in %s" % (state, const))
    return src[:m.start(2)] + body + src[m.end(2):]


def irq_tb(src):
    """The bare bench with one level interrupt raised mid-test.  Scratch only."""
    new = src.replace("irq_vector       => (others => '0'),", "irq_vector       => irq_v,")
    new = new.replace("irq_en           => (others => '0'),", "irq_en           => irq_e,")
    if new == src:
        raise SystemExit("irq tb: the tie-offs moved")
    decl = ("    signal irq_v, irq_e : std_logic_vector(15 downto 0) := (others => '0');\n"
            "    signal clk_irq : natural := 0;\n")
    new = new.replace("    signal a0        : std_logic_vector(31 downto 0);\n",
                      decl + "    signal a0        : std_logic_vector(31 downto 0);\n", 1)
    new = new.replace("    read_data <= rdata;\n",
                      "    read_data <= rdata;\n"
                      "    irq_e(0) <= '1';\n"
                      "    irq_v(0) <= '1' after 3 us, '0' after 3100 ns;\n", 1)
    # IVT slot 0 is 0x8000, rcf word 0: an iret there returns at once, so IRQ_REST
    # is reached without a handler in the image.
    new = new.replace('        report "vesta_isa_tb: loaded "',
                      '        r(0) := x"0000000B";\n'
                      '        report "vesta_isa_tb: loaded "', 1)
    return new


def build(cfg, tag, vesta_src, witness, irq=False):
    d = os.path.join(cfg.work, tag)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d)
    files = []
    for f in rtl_list():
        if f == VESTA:
            continue
        dst = os.path.join(d, f)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy(os.path.join(ROOT, f), dst)
        files.append(f)
    vesta = os.path.join(d, "vesta_gen.vhd")
    open(vesta, "w", encoding="utf-8").write(vesta_src)
    if witness:
        plain = os.path.join(d, "vesta_plain.vhd")
        os.rename(vesta, plain)
        subprocess.check_call([sys.executable, os.path.join(FORMAL, "psl_inline.py"),
                               "--vhdl", plain, "--psl",
                               os.path.join(FORMAL, "core_commit_witness.psl"),
                               "--out", vesta, "--tally"])
        os.remove(plain)
    tb = open(os.path.join(ROOT, TB), encoding="utf-8").read()
    open(os.path.join(d, "tb.vhd"), "w", encoding="utf-8").write(irq_tb(tb) if irq else tb)
    cmd = [cfg.ghdl, "-a"] + FLAGS + ["-P" + cfg.libroot, "--workdir=."] + files + \
          ["vesta_gen.vhd", "tb.vhd"]
    with open(os.path.join(d, "analyze.log"), "w") as fh:
        if subprocess.call(cmd, cwd=d, stdout=fh, stderr=subprocess.STDOUT) != 0:
            raise SystemExit("analysis failed: %s/analyze.log" % d)
    return d


def run(cfg, d, image, stop_on_error):
    log = os.path.join(d, "run_%s.log" % os.path.basename(image))
    cmd = [cfg.ghdl, "-r"] + FLAGS + ["-P" + cfg.libroot, "--workdir=.", "vesta_isa_tb",
                                      "-gTEST_FILE=" + image]
    if stop_on_error:
        cmd.append("--assert-level=error")
    with open(log, "w") as fh:
        try:
            rc = subprocess.call(cmd, cwd=d, stdout=fh, stderr=subprocess.STDOUT,
                                 timeout=cfg.timeout)
        except subprocess.TimeoutExpired:
            rc = 124
    return rc, open(log, errors="replace").read()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", required=True)
    ap.add_argument("--images", required=True, help="directory of os_ polarity .rcf images")
    ap.add_argument("--stage", default="all", choices=["witness", "mutate", "all"])
    ap.add_argument("--irq", action="store_true", help="raise one interrupt mid-test")
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--timeout", type=int, default=240)
    ap.add_argument("--ghdl", default=os.path.join(ROOT, "bazel-bin/external/ghdl+/ghdl_mcode"))
    ap.add_argument("--libroot", default=os.path.join(ROOT, "bazel-bin/external/ghdl+/vhdl_libs_v08"))
    cfg = ap.parse_args()
    os.makedirs(cfg.work, exist_ok=True)
    src = open(os.path.join(ROOT, VESTA), encoding="utf-8").read()
    rows = table_rows(src)
    psl = open(os.path.join(FORMAL, "core_commit_witness.psl")).read()
    wnames = re.findall(r"^\s*(W_\w+)\s*:", psl, re.M)
    for key, _c, _w, st in rows:
        if "W_%s_%s" % (key.upper(), st) not in wnames:
            print("FATAL: table row %s/%s has no witness" % (key, st))
            return 2
    cfg.images = os.path.abspath(cfg.images)
    images = sorted(os.path.join(cfg.images, f) for f in os.listdir(cfg.images)
                    if f.endswith(".rcf"))
    state_file = os.path.join(cfg.work, "witness.json")

    if cfg.stage in ("witness", "all"):
        d = build(cfg, "witness", src, True, cfg.irq)
        with cf.ThreadPoolExecutor(cfg.jobs) as ex:
            res = list(ex.map(lambda i: (i,) + run(cfg, d, i, False), images))
        first, perimg = {}, {}
        for img, rc, log in res:
            hits = set(re.findall(r"PSL WITNESS HIT: (\w+)", log))
            name = os.path.basename(img)
            bad = re.findall(r"(?:S3 PERM|F4 ASSERT)[^\n]*", log)
            perimg[name] = dict(rc=rc, passed="TEST PASSED" in log, hits=len(hits),
                                design_assert_fires=len(bad))
            for h in hits:
                first.setdefault(h, img)
        json.dump(dict(first=first, perimg=perimg), open(state_file, "w"),
                  indent=1, sort_keys=True)
        for n, v in sorted(perimg.items()):
            print("image %-30s rc=%-3s pass=%-5s hits=%-3d design_assert_fires=%d"
                  % (n, v["rc"], v["passed"], v["hits"], v["design_assert_fires"]))
        if not any(v["hits"] for v in perimg.values()):
            print("FATAL: no witness hit on any image; the harness did not run")
            return 2
        silent = [w for w in wnames if w not in first]
        print("witnesses fired %d/%d" % (len(first), len(wnames)))
        print("silent: %s" % (" ".join(silent) or "none"))

    if cfg.stage == "witness":
        return 0
    first = json.load(open(state_file))["first"]

    # Mutate.  A row is tested on an image that reached it.
    jobs = []
    for key, const, what, st in rows:
        img = first.get("W_%s_%s" % (key.upper(), st))
        jobs.append(("%s_%s" % (key, st), delete_row(src, const, st), img,
                     r"S3 PERM: %s DECLARED but NOT PERMITTED in state %s" % (what, st.lower())))
    hold = "                  instr_curr_prev when (current_state = FPU_DONE) else\n"
    if src.count(hold) != 1:
        raise SystemExit("F4b mutant: hold line moved")
    jobs.append(("f4b_no_hold", src.replace(hold, ""), first.get("W_F4B_COMMIT"),
                 r"F4 ASSERT: reg_write_dp asserted in FPU_DONE"))

    def one(j):
        name, msrc, img, pat = j
        if img is None:
            return name, "UNREACHED", ""
        d = build(cfg, "mut_" + name, msrc, False, cfg.irq)
        rc, log = run(cfg, d, img, True)
        m = re.search(pat, log, re.I)
        shutil.rmtree(d, ignore_errors=True)
        return name, "KILL" if m else "ESCAPE", "%s rc=%s" % (os.path.basename(img), rc)

    with cf.ThreadPoolExecutor(cfg.jobs) as ex:
        out = list(ex.map(one, jobs))
    json.dump(out, open(os.path.join(cfg.work, "mutate.json"), "w"), indent=1)
    bad = 0
    for name, verdict, info in out:
        print("%-9s %-24s %s" % (verdict, name, info))
        if verdict == "ESCAPE":
            bad = 1
        if verdict == "UNREACHED" and name.split("_", 1)[1] not in EXPECTED_SILENT:
            bad = 1
    return bad


if __name__ == "__main__":
    sys.exit(main())
