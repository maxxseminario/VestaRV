#!/usr/bin/env python3
"""Mutation runner for the PSL sets, on the repo's GHDL (no licence).

A silent assertion is not a proven one. This runner breaks the RTL on purpose
and records which property notices. It never touches hdl/: every mutant is
applied to a scratch copy, so `git diff -- hdl/` stays empty by construction.

    run_mutation.py --work DIR --list            # show the table
    run_mutation.py --work DIR --only clean      # controls only
    run_mutation.py --work DIR                   # everything, 4 at a time

Each mutant's `find` text must occur exactly once, or the run is refused: a
mutant that silently applied nowhere would read as an escape.

This is SIMULATION. A fire proves a property can notice a break under this
stimulus; zero fires on clean RTL proves nothing about unexercised states.
GHDL and LIBROOT default to the bazel-bin copies; build //toolchains/ghdl:ghdl
first. rc 0 every mutant met its expectation, 1 otherwise, 2 infrastructure.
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
ARB = "hdl/common/mp_arbiter.vhd"
RSV = "hdl/common/resv_unit.vhd"
PMP = "hdl/common/vesta/pmp_unit.vhd"
FABRIC_RTL = ["hdl/common/constants.vhd", "hdl/common/periph_regs.vhd", ARB, RSV,
              "hdl/common/regs/vhdl/mutex_bank_regs_pkg.vhd",
              "hdl/common/mutex_bank.vhd"]
PMP_RTL = ["hdl/common/constants.vhd", PMP]
FLAGS = ["--std=08", "-fsynopsys", "-fpsl"]

GRANT_F = """    f_grant <= '1' when not ENABLE_PMP else
               pmp_check("""
GRANT_D = """    d_grant <= '1' when not ENABLE_PMP else
               pmp_check("""


def meta(line, port, entries):
    return (line, line.replace(
        "%s <= '1' when not ENABLE_PMP else" % port,
        "%s <= 'X' when (ENABLE_PMP and PMP_ENTRIES = %d) else\n"
        "               '1' when not ENABLE_PMP else" % (port, entries)))


# name, file, find, replace, benches, properties that must fire
MUTANTS = [
    ("m_sen_nogrant", ARB, "                        gnt(winner)  <= '1';\n", "",
     ["arb"], ["P_ARB_SEN_UNDER_GRANT"]),
    ("m_noregrant_last", ARB,
     "                           and need_release(idx) = '0' then",
     "                           and (need_release(idx) = '0' or idx = N-1) then",
     ["arb"], ["P_NOREGRANT_LAST"]),
    ("m_resv_partial", RSV,
     "    s_we_gated <= (others => '0') when (cur_sc = '1' and sc_allowed = '0')",
     "    s_we_gated <= \"0001\" when (cur_sc = '1' and sc_allowed = '0')",
     ["arb"], ["P_RESV_SUPPRESS_ONLY"]),
    ("m_off_fetch", PMP, GRANT_F, GRANT_F.replace("'1' when not", "'0' when not"),
     ["pmp"], ["P_OFF_PERMISSIVE_F"]),
    ("m_off_data", PMP, GRANT_D, GRANT_D.replace("'1' when not", "'0' when not"),
     ["pmp"], ["P_OFF_PERMISSIVE_D"]),
    ("m_mmode_nomatch", PMP, "            return priv_m;", "            return '0';",
     ["pmp"], ["P_MMODE_NOMATCH_FETCH", "P_MMODE_NOMATCH_DATA"]),
    ("m_tor_lo", PMP, "return (a >= lo) and (a < hi);", "return (a > lo) and (a < hi);",
     ["pmp"], ["P_TOR_IN_GRANTS"]),
    ("m_meta_f16", PMP, *meta(GRANT_F, "f_grant", 16), ["pmp"], ["P_NO_META_F16"]),
    ("m_meta_d16", PMP, *meta(GRANT_D, "d_grant", 16), ["pmp"], ["P_NO_META_D16"]),
    ("m_meta_f8", PMP, *meta(GRANT_F, "f_grant", 8), ["pmp"], ["P_NO_META_F8"]),
    ("m_meta_d8", PMP, *meta(GRANT_D, "d_grant", 8), ["pmp"], ["P_NO_META_D8"]),
    # P_RESV_GATED_IS_QUIET cannot fire: its body is a tautology. These three are
    # the most hostile gates there are, against the tracked N=4 text. Expect nothing
    # of that name; the other properties are free to fire.
    ("q_never_gates", RSV,
     "    s_we_gated <= (others => '0') when (cur_sc = '1' and sc_allowed = '0')\n"
     "                  else s_we;", "    s_we_gated <= s_we;", ["arbsrc"], []),
    ("q_always_zero", RSV,
     "    s_we_gated <= (others => '0') when (cur_sc = '1' and sc_allowed = '0')\n"
     "                  else s_we;", "    s_we_gated <= (others => '0');", ["arbsrc"], []),
    ("q_inverted", RSV,
     "    s_we_gated <= (others => '0') when (cur_sc = '1' and sc_allowed = '0')\n"
     "                  else s_we;", "    s_we_gated <= not s_we;", ["arbsrc"], []),
    # S4 controls, re-run at the new master counts.
    ("c_second_grant", ARB, "                        gnt(winner)  <= '1';\n",
     "                        gnt(winner)  <= '1';\n"
     "                        gnt((winner + 1) mod N) <= '1';\n",
     ["arb"], ["P_ARB_MUTEX"]),
    ("c_no_locked", ARB, "                        state <= LOCKED;",
     "                        state <= IDLE;", ["dir"], ["P_LOCK_ATOMIC"]),
]


def benches(ns):
    b = {"pmp": [dict(id="pmp", kind="pmp")]}
    b["arb"] = [dict(id="arb_n%d_d%d" % (n, d), kind="arb", n=n, d=d)
                for n in ns for d in (0, 1, 2)]
    b["dir"] = [dict(id="dir_n%d" % n, kind="dir", n=n) for n in ns]
    b["arbsrc"] = [dict(id="arbsrc_n4_d0", kind="arb", n=4, d=0, tracked=True)]
    return b


def sh(cmd, cwd, log, timeout):
    with open(log, "w") as fh:
        try:
            return subprocess.call(cmd, cwd=cwd, stdout=fh, stderr=subprocess.STDOUT,
                                   timeout=timeout)
        except subprocess.TimeoutExpired:
            fh.write("\nRUNNER: wall timeout\n")
            return 124


def stage(d, rtl, mut):
    for f in rtl:
        dst = os.path.join(d, f)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy(os.path.join(ROOT, f), dst)
    if mut:
        _, f, find, repl = mut[:4]
        p = os.path.join(d, f)
        s = open(p, encoding="utf-8").read()
        if s.count(find) != 1:
            raise SystemExit("mutant %s: find text occurs %d times in %s"
                             % (mut[0], s.count(find), f))
        open(p, "w", encoding="utf-8").write(s.replace(find, repl))


def run_one(cfg, bench, mut, mode):
    tag = "%s__%s__%s" % (mut[0] if mut else "clean", bench["id"], mode)
    d = os.path.join(cfg.work, tag)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d)
    kind = bench["kind"]
    rtl = PMP_RTL if kind == "pmp" else FABRIC_RTL
    stage(d, rtl, mut)
    py = [sys.executable, os.path.join(FORMAL, "psl_inline.py")]
    gen = os.path.join(d, "tb_gen.vhd")
    if kind == "arb":
        psl = os.path.join(d, "fabric_%s.psl" % mode)
        if bench.get("tracked"):
            psl = os.path.join(FORMAL, "fabric_%s.psl" % mode)
        else:
            subprocess.check_call([sys.executable, os.path.join(FORMAL, "gen_fabric_psl.py"),
                                   "--n", str(bench["n"]), "--mode", mode, "--out", psl])
        tb, entity = "hdl/common/tb/arb_lat_tb.vhd", "arb_lat_tb"
        tb = os.path.join(ROOT, tb)
        gens = ["-gN_DELAY=%d" % bench["d"], "-gBREAK_MODE=0",
                "-gN_MASTERS=%d" % bench["n"]]
        done = "ALL CHECKS PASSED|CHECKS FAILED"
    elif kind == "dir":
        psl = os.path.join(FORMAL, "fabric_formal_%s.psl"
                           % ("props" if mode == "props" else "witness"))
        tb, entity = os.path.join(FORMAL, "fabric_formal_tb.vhd"), "fabric_formal_tb"
        gens = ["-gN=%d" % bench["n"]]
        done = "stimulus complete"
    else:
        psl = os.path.join(FORMAL, "pmp_grant_%s.psl"
                           % ("props" if mode == "props" else "witness"))
        tb, entity = os.path.join(FORMAL, "pmp_formal_tb.vhd"), "pmp_formal_tb"
        gens, done = [], "stimulus complete"
    cmd = py + ["--vhdl", tb, "--psl", psl, "--out", gen]
    if mode == "witness":
        cmd.append("--tally")
    subprocess.check_call(cmd)
    base = [cfg.ghdl]
    common = FLAGS + ["-P" + cfg.libroot, "--workdir=."]
    if sh(base + ["-a"] + common + rtl + ["tb_gen.vhd"], d,
          os.path.join(d, "analyze.log"), 120) != 0:
        return dict(tag=tag, infra="analysis failed, see %s/analyze.log" % d)
    rc = sh(base + ["-r"] + common + [entity] + gens, d,
            os.path.join(d, "run.log"), cfg.timeout)
    log = open(os.path.join(d, "run.log"), errors="replace").read()
    fires = {}
    for m in re.finditer(r"PSL ASSERT (\w+)", log):
        fires[m.group(1)] = fires.get(m.group(1), 0) + 1
    res = dict(tag=tag, mutant=mut[0] if mut else "clean", bench=bench["id"],
               mode=mode, rc=rc, fires=fires,
               reached_end=bool(re.search(done, log)),
               bench_pass="ALL CHECKS PASSED" in log if kind == "arb" else None)
    if mode == "witness":
        res["hits"] = sorted(set(re.findall(r"PSL WITNESS HIT: (\w+)", log)))
    if not cfg.keep:
        for fn in os.listdir(d):
            if fn not in ("run.log", "analyze.log"):
                p = os.path.join(d, fn)
                shutil.rmtree(p) if os.path.isdir(p) else os.remove(p)
    return res


def want(names, n):
    return ["P_NOREGRANT_M%d" % (n - 1) if w == "P_NOREGRANT_LAST" else w for w in names]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", required=True)
    ap.add_argument("--ns", default="5,7")
    ap.add_argument("--only", default="")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--keep", action="store_true")
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--timeout", type=int, default=300)
    ap.add_argument("--ghdl", default=os.path.join(ROOT, "bazel-bin/external/ghdl+/ghdl_mcode"))
    ap.add_argument("--libroot", default=os.path.join(ROOT, "bazel-bin/external/ghdl+/vhdl_libs_v08"))
    cfg = ap.parse_args()
    if cfg.list:
        for m in MUTANTS:
            print("%-20s %-32s %s" % (m[0], m[1], ",".join(m[5])))
        return 0
    if not os.path.exists(cfg.ghdl):
        print("FATAL: no ghdl at %s" % cfg.ghdl)
        return 2
    os.makedirs(cfg.work, exist_ok=True)
    ns = [int(x) for x in cfg.ns.split(",")]
    bs = benches(ns)
    jobs = []
    allb = bs["pmp"] + bs["arb"] + bs["dir"]
    if cfg.only in ("", "clean"):
        jobs += [(b, None, m) for b in allb for m in ("props", "witness")]
    if cfg.only != "clean":
        for m in MUTANTS:
            if cfg.only and cfg.only != m[0]:
                continue
            for key in m[4]:
                jobs += [(b, m, "props") for b in bs[key]]
    with cf.ThreadPoolExecutor(cfg.jobs) as ex:
        results = list(ex.map(lambda j: run_one(cfg, *j), jobs))
    with open(os.path.join(cfg.work, "results.json"), "w") as fh:
        json.dump(results, fh, indent=1, sort_keys=True)
    bad = 0
    table = {m[0]: m for m in MUTANTS}
    for r in results:
        if "infra" in r:
            print("INFRA  %s: %s" % (r["tag"], r["infra"]))
            bad = 2
            continue
        if r["mutant"] == "clean":
            ok = r["reached_end"] and (r["mode"] == "witness" or not r["fires"])
            extra = "hits=%d" % len(r.get("hits", [])) if r["mode"] == "witness" else ""
            print("%-6s %-44s end=%s fires=%d %s" % ("ok" if ok else "BAD", r["tag"],
                  r["reached_end"], sum(r["fires"].values()), extra))
        else:
            n = int(re.search(r"_n(\d+)", r["bench"]).group(1)) if "_n" in r["bench"] else 0
            need = want(table[r["mutant"]][5], n)
            ok = all(w in r["fires"] for w in need)
            print("%-6s %-44s need=%s fired=%s" % ("KILL" if ok else "ESCAPE", r["tag"],
                  ",".join(need), json.dumps(r["fires"], sort_keys=True)))
        bad = bad or (0 if ok else 1)
    return bad


if __name__ == "__main__":
    sys.exit(main())
