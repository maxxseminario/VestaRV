#!/usr/bin/env python3
"""Execute the formal harness under GHDL: constrained-random SIMULATION, not proof.

fabric_fv and pmp_fv are written for a proof engine. Nothing can prove them on
this host today, so this runs them on random traffic. It answers two questions a
proof engine would otherwise answer expensively on day one: is the environment
contract satisfiable and sufficient (clean run stays at zero), and can each
monitor fire at all (one scratch-copy mutant per monitor).

A clean run here proves nothing about states the random walk did not visit.

    run_fv.py --work DIR [--ns 5,7] [--seeds 1,2] [--only clean|NAME]

hdl/ is never written. rc 0 all as expected, 1 otherwise, 2 infrastructure.
"""
import argparse
import concurrent.futures as cf
import json
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
ARB = "hdl/common/mp_arbiter.vhd"
RSV = "hdl/common/resv_unit.vhd"
MTX = "hdl/common/mutex_bank.vhd"
PMP = "hdl/common/vesta/pmp_unit.vhd"
FABRIC = ["hdl/common/constants.vhd", "hdl/common/periph_regs.vhd", ARB, RSV,
          "hdl/common/regs/vhdl/mutex_bank_regs_pkg.vhd", MTX]
PMPL = ["hdl/common/constants.vhd", PMP]
FLAGS = ["--std=08", "-fsynopsys"]
V = dict(MUTEX=0, SEN=1, ATTRIB=2, NOREGRANT=3, LOCK=4, STARVE=5, SUPPRESS=6,
         SC_ATOMIC=7, SC_LIVE=8, SC_FLAG=9, MTX_OLD=10)
PLAIN_KILL = ("                        if resv_valid(i) = '1' and resv_addr(i) = s_addr then\n"
              "                            resv_valid(i) <= '0';")

# name, bench, file, find, replace, viol bits that must fire
MUTANTS = [
    ("f_second_grant", "fab", ARB, "                        gnt(winner)  <= '1';\n",
     "                        gnt(winner)  <= '1';\n"
     "                        gnt((winner + 1) mod N) <= '1';\n", [V["MUTEX"]]),
    ("f_sen_nogrant", "fab", ARB, "                        gnt(winner)  <= '1';\n", "",
     [V["SEN"]]),
    ("f_smaster_wrong", "fab", ARB,
     "s_master     <= std_logic_vector(to_unsigned(winner, MW));",
     "s_master     <= std_logic_vector(to_unsigned((winner + 1) mod N, MW));", [V["ATTRIB"]]),
    ("f_noregrant_last", "fab", ARB,
     "                           and need_release(idx) = '0' then",
     "                           and (need_release(idx) = '0' or idx = N-1) then",
     [V["NOREGRANT"]]),
    ("f_no_locked", "fab", ARB, "                        state <= LOCKED;",
     "                        state <= IDLE;", [V["LOCK"]]),
    ("f_valve_stuck", "fab", ARB,
     "                    if lock(cur) = '0' then\n"
     "                        -- Release valve: the AMO flow ended without a write (trap or IRQ divert), and the bus must\n"
     "                        -- never deadlock.\n"
     "                        state <= IDLE;",
     "                    if lock(cur) = '0' then\n"
     "                        state <= LOCKED;", [V["STARVE"]]),
    ("f_resv_partial", "fab", RSV,
     "    s_we_gated <= (others => '0') when (cur_sc = '1' and sc_allowed = '0')",
     "    s_we_gated <= \"0001\" when (cur_sc = '1' and sc_allowed = '0')", [V["SUPPRESS"]]),
    ("f_resv_foreign", "fab", RSV, PLAIN_KILL,
     "                        if false then\n"
     "                            resv_valid(i) <= '0';", [V["SC_ATOMIC"]]),
    ("f_resv_sc_dead", "fab", RSV, "    sc_allowed <= '1' when resv_valid(cur) = '1'",
     "    sc_allowed <= '0' when resv_valid(cur) = '1'", [V["SC_LIVE"]]),
    ("f_resv_flag", "fab", RSV, "sc_fail_r(cur)  <= not sc_allowed;",
     "sc_fail_r(cur)  <= sc_allowed;", [V["SC_FLAG"]]),
    ("f_mtx_steal", "fab", MTX,
     "if rd_hit_s(idx) = '1' and regs_q(idx)(MW downto 0) = OWNER_FREE then",
     "if rd_hit_s(idx) = '1' then", [V["MTX_OLD"]]),
    ("p_napot_dc", "pmp", PMP, "        return p xor (p + 1);",
     "        return shift_right(p xor (p + 1), 1);", [0, 1]),
    ("p_tor_hi", "pmp", PMP, "return (a >= lo) and (a < hi);",
     "return (a >= lo) and (a <= hi);", [0, 1]),
    ("p_tor_lo_zero", "pmp", PMP, "lo := addr_of(addr_flat, i-1);",
     "lo := PMP_WORD_ZERO;", [0, 1]),
    ("p_last_match", "pmp", PMP, "if i < entries and not hit then",
     "if i < entries then", [0, 1]),
    ("p_lock_ignored", "pmp", PMP, "if priv_m = '1' and hit_cfg(7) = '0' then",
     "if priv_m = '1' then", [0, 1]),
    ("p_trunc_gone", "pmp", PMP, "if i < entries and not hit then", "if not hit then",
     [2, 3]),
    ("p_off_broken", "pmp", PMP, "    d_grant <= '1' when not ENABLE_PMP else",
     "    d_grant <= '0' when not ENABLE_PMP else", [5]),
]


def run_one(cfg, kind, n, seed, mut):
    tag = "%s__%s_n%d_s%d" % (mut[0] if mut else "clean", kind, n, seed)
    d = os.path.join(cfg.work, tag)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d)
    rtl = FABRIC if kind == "fab" else PMPL
    for f in rtl:
        dst = os.path.join(d, f)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy(os.path.join(ROOT, f), dst)
    if mut:
        p = os.path.join(d, mut[2])
        s = open(p, encoding="utf-8").read()
        if s.count(mut[3]) != 1:
            raise SystemExit("mutant %s: find text occurs %d times" % (mut[0], s.count(mut[3])))
        open(p, "w", encoding="utf-8").write(s.replace(mut[3], mut[4]))
    stem = "fabric_fv" if kind == "fab" else "pmp_fv"
    for f in (stem + ".vhd", stem + "_tb.vhd"):
        shutil.copy(os.path.join(HERE, f), d)
    common = FLAGS + ["-P" + cfg.libroot, "--workdir=."]
    with open(os.path.join(d, "analyze.log"), "w") as fh:
        rc = subprocess.call([cfg.ghdl, "-a"] + common + rtl + [stem + ".vhd", stem + "_tb.vhd"],
                             cwd=d, stdout=fh, stderr=subprocess.STDOUT)
    if rc != 0:
        return dict(tag=tag, infra="analysis failed: %s/analyze.log" % d)
    gens = ["-gSEED=%d" % seed]
    if kind == "fab":
        gens += ["-gN=%d" % n, "-gMW=%d" % (3 if n > 4 else 2), "-gCYCLES=%d" % cfg.cycles]
    else:
        gens += ["-gVECTORS=%d" % cfg.vectors]
    log = os.path.join(d, "run.log")
    with open(log, "w") as fh:
        try:
            rc = subprocess.call([cfg.ghdl, "-r"] + common + [stem + "_tb"] + gens, cwd=d,
                                 stdout=fh, stderr=subprocess.STDOUT, timeout=cfg.timeout)
        except subprocess.TimeoutExpired:
            rc = 124
    txt = open(log, errors="replace").read()
    end = re.search(r"FV END fires=(\d+) env=(\d+)", txt)
    bits = sorted(set(int(x) for x in re.findall(r"FV VIOL (\d+)", txt)))
    covs = {int(a): int(b) for a, b in re.findall(r"FV COV (\d+) = (\d+)", txt)}
    if not cfg.keep:
        for fn in os.listdir(d):
            if fn != "run.log":
                p = os.path.join(d, fn)
                shutil.rmtree(p) if os.path.isdir(p) else os.remove(p)
    return dict(tag=tag, mutant=mut[0] if mut else "clean", kind=kind, n=n, seed=seed, rc=rc,
                ended=bool(end), fires=int(end.group(1)) if end else -1,
                env=int(end.group(2)) if end else -1, bits=bits, cov=covs)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", required=True)
    ap.add_argument("--ns", default="5,7")
    ap.add_argument("--seeds", default="1,2")
    ap.add_argument("--only", default="")
    ap.add_argument("--cycles", type=int, default=200000)
    ap.add_argument("--vectors", type=int, default=100000)
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--timeout", type=int, default=280)
    ap.add_argument("--keep", action="store_true")
    ap.add_argument("--ghdl", default=os.path.join(ROOT, "bazel-bin/external/ghdl+/ghdl_mcode"))
    ap.add_argument("--libroot", default=os.path.join(ROOT, "bazel-bin/external/ghdl+/vhdl_libs_v08"))
    cfg = ap.parse_args()
    os.makedirs(cfg.work, exist_ok=True)
    ns = [int(x) for x in cfg.ns.split(",")]
    seeds = [int(x) for x in cfg.seeds.split(",")]
    jobs = []
    if cfg.only in ("", "clean"):
        jobs += [("fab", n, s, None) for n in ns for s in seeds]
        jobs += [("pmp", 0, s, None) for s in seeds]
    if cfg.only != "clean":
        for m in MUTANTS:
            if cfg.only and cfg.only != m[0]:
                continue
            if m[1] == "fab":
                jobs += [("fab", n, seeds[0], m) for n in ns]
            else:
                jobs.append(("pmp", 0, seeds[0], m))
    with cf.ThreadPoolExecutor(cfg.jobs) as ex:
        res = list(ex.map(lambda j: run_one(cfg, *j), jobs))
    json.dump(res, open(os.path.join(cfg.work, "results.json"), "w"), indent=1, sort_keys=True)
    table = {m[0]: m for m in MUTANTS}
    bad = 0
    for r in res:
        if "infra" in r:
            print("INFRA", r["tag"], r["infra"])
            bad = 2
            continue
        if r["mutant"] == "clean":
            ok = r["ended"] and r["fires"] == 0 and r["env"] == 0
            print("%-6s %-30s rc=%s ended=%s fires=%d env=%d bits=%s cov=%s" % (
                "ok" if ok else "BAD", r["tag"], r["rc"], r["ended"], r["fires"], r["env"],
                r["bits"], [r["cov"].get(i, 0) for i in sorted(r["cov"])]))
        else:
            need = table[r["mutant"]][5]
            ok = r["ended"] and all(b in r["bits"] for b in need)
            print("%-6s %-34s need=%s fired=%s fires=%d" % ("KILL" if ok else "ESCAPE", r["tag"],
                  need, r["bits"], r["fires"]))
        bad = bad or (0 if ok else 1)
    return bad


if __name__ == "__main__":
    sys.exit(main())
