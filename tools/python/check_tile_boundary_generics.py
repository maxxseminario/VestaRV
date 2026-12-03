#!/usr/bin/env python3
# coding: utf-8
"""VestaRV: the hardened-tile boundary checker (the hw_clint_en class).

A hart tile is hardened ONCE from a bare `elaborate <wrapper>` in Genus, so every generic
the elaborate's `-parameters` list does not name is frozen at the WRAPPER ENTITY DEFAULT.
The generated assembly (hdl/common/MCU.vhd) instantiates the same wrapper with its own
generic map. Where the two disagree, the behavioural simulation (which honours MCU.vhd)
and the silicon (which carries the macro) are different chips. M14's hw_clint_en was that
defect: a `false` entity default hardened, an assembly that wired `true`.

This script makes the comparison static and exhaustive:

  hardened value  = genus -parameters override, else the wrapper entity default
  assembly value  = MCU.vhd generic-map association, resolved through the constants of
                    hdl/common/MemoryMap.vhd and MCU.vhd, else the wrapper default

and reports every generic of every tile instance as MATCH or MISMATCH. It also lists the
INPUT ports with entity defaults that an instance leaves unnamed: in RTL the default
stands, in the assembly netlist Genus ties the macro pin to that constant, and the list is
printed so a reviewer can confirm the tie in the netlist rather than assume it.

Exit codes: 0 = every compared generic matches, 1 = at least one mismatch, 2 = could not
run (missing file, unparsable instantiation). Without any --genus-tcl the hardened value is
the bare entity default, which is exactly what a flow that forgets its override gets.

Usage (from the repo root, host python3 >= 3.6):

  python3 tools/python/check_tile_boundary_generics.py \\
      --genus-tcl hart_tile_pt=genus/hart_tile_pt/tcl/hart_tile_pt.genus.tcl \\
      --genus-tcl orch_tile=genus/orch_tile/tcl/orch_tile.genus.tcl \\
      --alias hart_tile=hart_tile_pt

`--alias A=B` says: MCU.vhd instantiates entity A, but the macro of record was hardened from
wrapper B (the private-overlay hart_tile_pt wraps hart_tile and adds the analog channel).
The wrapper B file is searched in hdl/common/ and private/analog/hdl/common/.

A checkout without genus/ (CI) states the flow's override list by hand, which is the point:
the list is then reviewed with the RTL instead of living only in an untracked tcl file:

  python3 tools/python/check_tile_boundary_generics.py \\
      --override SH_AW=16 --override ENABLE_DEBUG=true \\
      --override hart_tile:ENABLE_MUL=false --override hart_tile:ENABLE_DIV=false \\
      --override hart_tile:ENABLE_BITMANIP=false

`WRAPPER:NAME=VALUE` scopes an override to one hardened wrapper (the orchestrator keeps M and
Zb*, the channel tiles drop them); a bare NAME=VALUE applies to every wrapper. SIM_CHANNEL (behavioural converter in RTL, anatop_ch macro in synthesis) is MEANT to differ
and is ignored by default; `--ignore NAME` replaces that list.
"""

import argparse
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))

WRAPPER_DIRS = ["hdl/common", "private/analog/hdl/common"]
DEFAULT_WRAPPERS = ["hart_tile", "orch_tile"]


# ---------------------------------------------------------------- text helpers

def read(path):
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        return f.read()


def strip_comments(text):
    """Drop `-- ...` line comments and `/* ... */` block comments (VHDL-2008 style, which
    hart_tile.vhd uses), keeping newlines so line numbers survive."""
    text = re.sub(r"/\*.*?\*/", lambda m: re.sub(r"[^\n]", " ", m.group(0)), text, flags=re.S)
    return re.sub(r"--[^\n]*", "", text)


def balanced(text, start):
    """Return (body, end) for the parenthesised block whose '(' is at text[start]."""
    depth = 0
    for i in range(start, len(text)):
        c = text[i]
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return text[start + 1:i], i + 1
    raise ValueError("unbalanced parentheses at offset %d" % start)


def split_assocs(body):
    """Split a generic/port map body into `name => value` pairs at top-level commas."""
    out, depth, cur = [], 0, []
    for c in body:
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
        if c == "," and depth == 0:
            out.append("".join(cur))
            cur = []
        else:
            cur.append(c)
    if "".join(cur).strip():
        out.append("".join(cur))
    pairs = {}
    for a in out:
        if "=>" not in a:
            continue
        name, value = a.split("=>", 1)
        pairs[name.strip().lower()] = value.strip()
    return pairs


# ---------------------------------------------------------------- VHDL parsing

RE_ENTITY = re.compile(r"\bentity\s+(\w+)\s+is\b", re.I)
RE_DECL = re.compile(
    r"(\w+)\s*:\s*(in|out|inout)?\s*([\w .()\-]+?)\s*(?::=\s*(x\"[0-9A-Fa-f_]+\"|\(\s*others\s*=>\s*'[01]'\s*\)|'[01]'|-?\w+))?\s*$",
    re.I)


def parse_entity(path, name):
    """Return {'generics': [(name, type, default)], 'ports': [(name, dir, type, default)]}."""
    text = strip_comments(read(path))
    m = re.search(r"\bentity\s+%s\s+is\b" % re.escape(name), text, re.I)
    if not m:
        raise ValueError("entity %s not found in %s" % (name, path))
    end = re.search(r"\bend\b[^;]*;", text[m.end():])
    body = text[m.end():m.end() + (end.end() if end else len(text))]
    result = {"generics": [], "ports": []}
    for kind in ("generic", "port"):
        km = re.search(r"\b%s\s*\(" % kind, body, re.I)
        if not km:
            continue
        inner, _ = balanced(body, km.end() - 1)
        for decl in inner.split(";"):
            decl = " ".join(decl.split())
            if not decl:
                continue
            dm = RE_DECL.match(decl)
            if not dm:
                continue
            gname, gdir, gtype, gdef = dm.groups()
            if kind == "generic":
                result["generics"].append((gname, gtype.strip(), gdef))
            else:
                result["ports"].append((gname, (gdir or "").lower(), gtype.strip(), gdef))
    return result


def parse_constants(paths):
    consts = {}
    for p in paths:
        if not os.path.exists(p):
            continue
        text = strip_comments(read(p))
        for cm in re.finditer(
                r"\bconstant\s+(\w+)\s*:\s*[\w ()\-]+?\s*:=\s*(x\"[0-9A-Fa-f_]+\"|\(\s*others\s*=>\s*'[01]'\s*\)|'[01]'|-?\w+)\s*;",
                text, re.I):
            consts.setdefault(cm.group(1).lower(), cm.group(2))
    return consts


def parse_instances(mcu_path, entity_names):
    """Every `label : entity work.<E>` (E in entity_names) with its generic and port maps."""
    text = strip_comments(read(mcu_path))
    out = []
    for im in re.finditer(r"(\w+)\s*:\s*entity\s+work\.(\w+)\b", text, re.I):
        label, ent = im.group(1), im.group(2)
        if ent.lower() not in [e.lower() for e in entity_names]:
            continue
        pos = im.end()
        generics, ports = {}, {}
        gm = re.match(r"\s*generic\s+map\s*\(", text[pos:], re.I)
        if gm:
            body, pos2 = balanced(text, pos + gm.end() - 1)
            generics = split_assocs(body)
            pos = pos2
        pm = re.match(r"\s*port\s+map\s*\(", text[pos:], re.I)
        if pm:
            body, _ = balanced(text, pos + pm.end() - 1)
            ports = split_assocs(body)
        line = text.count("\n", 0, im.start()) + 1
        out.append({"label": label, "entity": ent, "line": line, "generics": generics, "ports": ports})
    return out


# ---------------------------------------------------------------- Genus parsing

def parse_genus_overrides(tcl_path, consts=None):
    """Return {GENERIC: value} from `set VAR value` + `elaborate ... -parameters [list [list NAME $VAR] ...]`.

    FP23C (2026-12-03): `set VAR [memmap_const NAME]` (tools/pnr/memmap_const.tcl -- the tile Genus flow reads its
    ISA generics from the MemoryMap.vhd it elaborates) resolves to MemoryMap's NAME from `consts`; an unknown NAME
    stays unresolved, which the comparison reports instead of skipping."""
    text = read(tcl_path)
    code = re.sub(r"(?m)^\s*#.*$", "", text)
    sets = {}
    for sm in re.finditer(r"(?m)^\s*set\s+(\w+)\s+(\S+)\s*$", code):
        sets[sm.group(1)] = sm.group(2)
    for sm in re.finditer(r"(?m)^\s*set\s+(\w+)\s+\[\s*memmap_const\s+(\w+)\s*\]\s*$", code):
        sets[sm.group(1)] = (consts or {}).get(sm.group(2).lower(), "<memmap_const %s: not in MemoryMap>" % sm.group(2))
    em = re.search(r"elaborate\s+\S+\s+-parameters\s+\[list(.*?)\]\s*\n(?![\s\\])", code, re.S)
    if not em:
        em = re.search(r"elaborate\s+\S+\s+-parameters\s+\[list(.*)", code, re.S)
    if not em:
        return {}, sets
    block = em.group(1)
    overrides = {}
    for pm in re.finditer(r"\[list\s+(\w+)\s+(\S+?)\]", block):
        name, val = pm.group(1), pm.group(2)
        if val.startswith("$"):
            val = sets.get(val[1:], val)
        overrides[name.upper()] = val
    return overrides, sets


# ---------------------------------------------------------------- normalisation

def normalise(value, consts, depth=0):
    """Resolve identifiers through the constant table; return a canonical python value."""
    if value is None:
        return None
    v = value.strip()
    if depth > 8:
        return v
    low = v.lower()
    if low in ("true", "false"):
        return low == "true"
    if re.match(r"^x\"[0-9a-f_]+\"$", low):
        return int(low[2:-1].replace("_", ""), 16)
    if re.match(r"^-?\d+$", v):
        return int(v)
    if re.match(r"^\(\s*others\s*=>\s*'0'\s*\)$", low) or low == "'0'":
        return 0
    if re.match(r"^\(\s*others\s*=>\s*'1'\s*\)$", low):
        return "all-ones"
    if low == "'1'":
        return 1
    if low in consts:
        return normalise(consts[low], consts, depth + 1)
    return v  # unresolved identifier (a signal, for ports)


def normalise_tcl(value):
    low = value.strip().lower()
    # Tcl grouping around a VHDL literal: `set X {x"00010780"}` / `[list NAME {x"..."}]`.
    if len(low) >= 2 and low[0] == "{" and low[-1] == "}":
        low = low[1:-1].strip()
    # VHDL hex bit-string literal (the form a std_logic_vector generic takes in
    # `elaborate -parameters`; B26's DEBUG_ENTRY_ADDR) and the Verilog sized form.
    m = re.match(r"^x\"([0-9a-f_]+)\"$", low)
    if m:
        return int(m.group(1).replace("_", ""), 16)
    m = re.match(r"^\d+'h([0-9a-f_]+)$", low)
    if m:
        return int(m.group(1).replace("_", ""), 16)
    if low in ("true", "1", "yes"):
        return True
    if low in ("false", "0", "no"):
        return False
    if re.match(r"^-?\d+$", low):
        return int(low)
    if re.match(r"^0x[0-9a-f]+$", low):
        return int(low, 16)
    return value


def fmt(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, int) and v > 255:
        return "0x%08X" % v
    return str(v)


# ---------------------------------------------------------------- main

def find_wrapper(repo, name):
    for d in WRAPPER_DIRS:
        p = os.path.join(repo, d, name + ".vhd")
        if os.path.exists(p):
            return p
    return None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--repo", default=REPO)
    ap.add_argument("--mcu", default="hdl/common/MCU.vhd")
    ap.add_argument("--memmap", default="hdl/common/MemoryMap.vhd")
    ap.add_argument("--wrapper", action="append", default=None,
                    help="wrapper entity name MCU.vhd instantiates (default: hart_tile, orch_tile)")
    ap.add_argument("--alias", action="append", default=[],
                    help="A=B: instances of A were hardened from wrapper B")
    ap.add_argument("--genus-tcl", action="append", default=[],
                    help="WRAPPER=path/to/<block>.genus.tcl whose elaborate -parameters is the hardening override list")
    ap.add_argument("--override", action="append", default=[],
                    help="NAME=VALUE the hardening flow passes to every wrapper (for a checkout without genus/; "
                         "the list of record is in genus/<block>/tcl/<block>.genus.tcl)")
    ap.add_argument("--ignore", action="append", default=None,
                    help="generic that selects a simulation model and is MEANT to differ (default: SIM_CHANNEL)")
    ap.add_argument("--quiet", action="store_true", help="print mismatches and the summary only")
    args = ap.parse_args()
    ignore = set(g.upper() for g in (args.ignore if args.ignore is not None else ["SIM_CHANNEL"]))
    manual, manual_per = {}, {}
    overrides_raw = []
    for o in args.override:
        k, v = o.split("=", 1)
        overrides_raw.append((k, v))
    for k, v in overrides_raw:
        if ":" in k:  # WRAPPER:NAME=VALUE applies to that hardened wrapper only
            w, k = k.split(":", 1)
            manual_per.setdefault(w, {})[k.upper()] = v
        else:
            manual[k.upper()] = v

    repo = os.path.abspath(args.repo)
    mcu = os.path.join(repo, args.mcu)
    memmap = os.path.join(repo, args.memmap)
    for p in (mcu, memmap):
        if not os.path.exists(p):
            print("MISSING FILE: %s" % p)
            return 2

    wrappers = args.wrapper or DEFAULT_WRAPPERS
    alias = dict(a.split("=", 1) for a in args.alias)
    genus = {}
    for g in args.genus_tcl:
        w, p = g.split("=", 1)
        p = p if os.path.isabs(p) else os.path.join(repo, p)
        if not os.path.exists(p):
            print("MISSING FILE: %s" % p)
            return 2
        genus[w] = p

    consts = parse_constants([memmap, mcu])
    # FP23C: an --override value @NAME is MemoryMap's constant NAME (the tile Genus flow derives those generics from
    # MemoryMap.vhd through tools/pnr/memmap_const.tcl, so the list of record names the constant, not a literal)
    for table in [manual] + list(manual_per.values()):
        for k, v in list(table.items()):
            if v.startswith("@"):
                if v[1:].lower() not in consts:
                    print("UNKNOWN CONSTANT in --override %s=%s" % (k, v))
                    return 2
                table[k] = consts[v[1:].lower()]
    instances = parse_instances(mcu, wrappers)
    if not instances:
        print("NO INSTANCES of %s in %s" % (wrappers, mcu))
        return 2

    entities = {}
    mismatches = 0
    compared = 0
    print("check_tile_boundary_generics: %s vs hardened wrappers" % os.path.relpath(mcu, repo))
    print("constants resolved from %s (+ %s): %d" % (os.path.relpath(memmap, repo), os.path.relpath(mcu, repo), len(consts)))
    for inst in instances:
        hardened_name = alias.get(inst["entity"], inst["entity"])
        if hardened_name not in entities:
            path = find_wrapper(repo, hardened_name)
            if not path:
                print("MISSING WRAPPER: %s.vhd (searched %s)" % (hardened_name, WRAPPER_DIRS))
                return 2
            ent = parse_entity(path, hardened_name)
            ov = dict(manual)
            ov.update(manual_per.get(hardened_name, {}))
            if hardened_name in genus:
                tcl_ov, _ = parse_genus_overrides(genus[hardened_name], consts)
                ov.update(tcl_ov)
            entities[hardened_name] = (path, ent, ov)
        path, ent, ov = entities[hardened_name]
        print("")
        if hardened_name in genus:
            src = "overrides from %s%s: %s" % (os.path.relpath(genus[hardened_name], repo),
                                               " (+ --override)" if (manual or manual_per) else "", ", ".join(sorted(ov)) or "none")
        elif manual or manual_per:
            src = "overrides from --override only: %s" % ", ".join(sorted(ov))
        else:
            src = "NO override list given: hardened = bare entity defaults"
        print("== %s (MCU.vhd:%d) : entity %s -> hardened as %s [%s]  %s" % (
            inst["label"], inst["line"], inst["entity"], hardened_name, os.path.relpath(path, repo), src))
        rows = []
        for gname, gtype, gdef in ent["generics"]:
            default = normalise(gdef, consts) if gdef is not None else None
            if gname.upper() in ov:
                hardened, hsrc = normalise_tcl(ov[gname.upper()]), "override"
            else:
                hardened, hsrc = default, "default"
            raw = inst["generics"].get(gname.lower())
            if raw is None:
                assembly, asrc = default, "omitted->default"
            else:
                assembly, asrc = normalise(raw, consts), raw
            if hardened is None or assembly is None:
                verdict = "SKIP"
            elif gname.upper() in ignore:
                verdict = "IGNORED" if hardened != assembly else "MATCH"
            elif hardened == assembly:
                verdict = "MATCH"
                compared += 1
            else:
                verdict = "MISMATCH"
                compared += 1
                mismatches += 1
            rows.append((verdict, gname, fmt(hardened), hsrc, fmt(assembly), asrc))
        for verdict, gname, h, hs, a, asrc in rows:
            if args.quiet and verdict != "MISMATCH":
                continue
            print("  %-8s %-18s hardened=%-11s (%s)  assembly=%-11s (%s)" % (verdict, gname, h, hs, a, asrc))
        omitted = [(p, d) for (p, dr, t, d) in ent["ports"]
                   if dr == "in" and d is not None and p.lower() not in inst["ports"]]
        if omitted and not args.quiet:
            print("  INFO     unnamed input ports with entity defaults (Genus ties the macro pin to the default): %s" %
                  ", ".join("%s:=%s" % (p, d) for p, d in omitted))
        named_open = [p for p, v in inst["ports"].items() if v.lower() == "open"]
        if named_open and not args.quiet:
            print("  INFO     ports named `open`: %s" % ", ".join(named_open))

    print("")
    print("SUMMARY: %d instance(s), %d generic comparison(s), %d MISMATCH" % (len(instances), compared, mismatches))
    if mismatches:
        print("FAIL: a generic the hardening flow does not override differs from the assembly's value --")
        print("      the macro and the behavioural chip are different designs (the hw_clint_en class).")
        return 1
    print("PASS: every generic of every tile instance is the value the hardened macro carries.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
