"""Cut UART0 out of the Myshkin tape-out netlist and SDF: uart_rx_cut.py <netlist> <sdf>

Writes uart0.v and uart0.sdf. The delay of each net moves to the pin that receives it.
"""

import re
import sys

TOP, INST = "UART", "uart0/"

text = open(sys.argv[1]).read()
modules = {m.group(1): m.group(0) for m in re.finditer(r"^module (\S+) \(.*?^endmodule", text, re.S | re.M)}
need, todo = [], [TOP]
while todo:
    name = todo.pop()
    if name not in need:
        need.append(name)
        todo += [w for w in re.findall(r"^\s+(\w+) \\?\S+ +\(\.", modules[name], re.M) if w in modules]
with open("uart0.v", "w") as f:
    f.write("\n\n".join(modules[n] for n in need) + "\n")

out, block, nets, cells, inst, header = [], [], {}, {}, "", True
for line in open(sys.argv[2]):
    word = line.split(None, 3)
    if word and word[0] == "(INTERCONNECT":
        if word[2].startswith(INST) and word[2].count("/") > 1:
            cell, pin = word[2][len(INST):].rsplit("/", 1)
            nets.setdefault(cell, []).append("(PORT %s %s" % (pin, word[3]))
        continue
    if word and word[0] == "(CELL":
        header, block, inst = False, [], ""
    if header:
        out.append(line)
        continue
    block.append(line)
    if word and word[0] == "(INSTANCE" and len(word) > 1:
        inst = word[1].rstrip(")")
    if line.startswith("  )") and inst.startswith(INST):
        name = inst[len(INST):]
        cells[name] = re.search(r'"(.*?)"', "".join(block)).group(1)
        out += [b.replace(INST, "", 1) if "(INSTANCE" in b else b for b in block]
        inst = ""
for name in cells:
    if name in nets:
        out += ['(CELL (CELLTYPE "%s") (INSTANCE %s) (DELAY (ABSOLUTE\n' % (cells[name], name)] + nets[name] + [")))\n"]
with open("uart0.sdf", "w") as f:
    f.write("".join(out) + ")\n")
