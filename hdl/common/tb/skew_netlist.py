"""Synthesize one entity with GHDL and give every flop bit its own input delay.

Flops that share an asynchronous pin then sample it at different times, as they do on silicon, which the
zero-delay RTL cannot show. The flops of ClkDivPower2 also get an output delay, because no timing constraint
relates its divided output to the source clock.

Order "random" puts a skew_ff.vhd in the place of every flop instead, also for its asynchronous load.
"""

import argparse
import os
import re
import subprocess
import tempfile

STEP_PS = 100
DIVIDER_PS = 600

DECL = re.compile(r"  signal (n\d+) : (std_logic(?:_vector \((\d+) downto 0\))?)(?: := .*)?;")
ASSIGN = re.compile(r"(\s+)(n\d+) <= (.*);")
FLOP = re.compile(r"""  process \([^)]*\)
  begin
(?:    if (\w+) = '([01])' then
      n\d+ <= ([^;]*);
    els|    )if rising_edge \((\w+)\) then
      (n\d+) <= ([^;]*);
    end if;
  end process;""")


def synthesize(args):
    root = next(f[:-len("/std/v08/std-obj08.cf")] for f in args.libs if f.endswith("/std/v08/std-obj08.cf"))
    with tempfile.TemporaryDirectory() as work:
        flags = ["--std=08", "-fsynopsys", "-frelaxed", "-P" + root, "--workdir=" + work]
        subprocess.check_call([args.ghdl, "-a"] + flags + args.srcs.read().split())
        flags += ["-g" + g for g in args.generics]
        out = subprocess.check_output([args.ghdl, "--synth"] + flags + ["--latches", "--out=vhdl", args.entity],
                                      stderr=subprocess.DEVNULL)
    return out.decode().split("\n")


def skew(lines, descending):
    out, decl, delays, clocked, divider, count = [], {}, [], False, False, 0
    for line in lines:
        out.append(line)
        if line.startswith("entity "):
            divider = line.startswith("entity clkdivpower2")
            decl = {}
        match = DECL.match(line)
        if match:
            decl[match.group(1)] = (len(out) - 1, match.group(2), match.group(3))
        clocked = clocked or "ing_edge (" in line
        match = clocked and ASSIGN.match(line)
        if match:
            indent, q, d = match.groups()
            pos, kind, high = decl[q]
            out[pos] += "\n  signal {0}_e, {0}_d : {1};".format(q, kind)
            out[-1] = "{}{} <= {}_d{};".format(indent, q, q, " after %d ps" % DIVIDER_PS if divider else "")
            delays = ["  %s_e <= %s;" % (q, d)]
            for bit in [""] if high is None else ["(%d)" % b for b in range(int(high) + 1)]:
                place = count * 7 % 11
                count += 1
                delays.append("  {0}_d{1} <= transport {0}_e{1} after {2} ps;".format(
                    q, bit, STEP_PS * (11 - place if descending else 1 + place)))
        if clocked and line.strip() == "end process;":
            out += delays
            delays, clocked = [], False
    assert count, "no flop found"
    return out


def random_flops(text, late):
    kinds = {}

    def instance(match):
        reset, level, value, clk, q, d = match.groups()
        vector = kinds[q] is not None
        bit = "" if vector else "(0)"
        ports = ["clk => " + clk]
        if reset:
            ports += ["ar => " + (reset if level == "1" else "not " + reset), "av%s => %s" % (bit, value)]
        ports += ["d%s => %s" % (bit, d), "q%s => %s" % (bit, q)]
        return "  %s_ff : entity work.skew_ff generic map (N => %d%s) port map (%s);" % (
            q, int(kinds[q]) + 1 if vector else 1, ", LATE => %d ps" % DIVIDER_PS if clk in late else "",
            ", ".join(ports))

    parts = text.split("\nentity ")
    for i, part in enumerate(parts):
        kinds = {m.group(1): m.group(3) for m in map(DECL.match, part.split("\n")) if m}
        parts[i] = FLOP.sub(instance, part)
    text = "\nentity ".join(parts)
    assert "skew_ff" in text and "ing_edge" not in text, "a flop was not replaced"
    return text


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--ghdl", required=True)
    parser.add_argument("--libs", nargs="+", required=True)
    parser.add_argument("--entity", required=True)
    parser.add_argument("--generics", nargs="*", default=[], help="generics of the entity, as NAME=value")
    parser.add_argument("--order", choices=["up", "down", "random"], required=True)
    parser.add_argument("--late-clocks", nargs="*", default=[], help="clocks whose flops divide a clock (random)")
    parser.add_argument("--out", required=True)
    parser.add_argument("--srcs", type=argparse.FileType(), required=True, help="file with the ordered sources")
    args = parser.parse_args()
    with open(args.out, "w") as f:
        lines = synthesize(args)
        if args.order == "random":
            f.write(random_flops("\n".join(lines), args.late_clocks))
        else:
            f.write("\n".join(skew(lines, args.order == "down")))


if __name__ == "__main__":
    main()
