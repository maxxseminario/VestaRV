#!/usr/bin/env python3
# sdc_resolve.py <chip.sdc> <genus hier netlist> -- static SDC resolver for the Castalia chip cut (launch_cut.sh stage F).
# Every get_pins path of the chip SDC under mcu0/ (prefix stripped) must name an instance path that exists in the Genus
# hierarchical netlist; a path that enters a black box / lib cell is accepted (cannot check deeper).  Last line:
# "checked <n> unresolved <m>" -- the gate wants m = 0.  (From the fp23b/fp23d scratch flow, 2026-12.)
# static resolver: every get_pins/get_cells hierarchical path in the SDC (mcu0/... prefix stripped) -> instance path exists in the Genus hier netlist
import re,sys
sdc,nl=sys.argv[1],sys.argv[2]
text=open(nl).read()
# module -> {inst: module}
mods={}
for m in re.finditer(r'^module\s+(\S+)\s*\((.*?)^endmodule',text,re.S|re.M):
    body=m.group(2); insts={}
    for im in re.finditer(r'^\s*(\\?\S+)\s+(\\\S+ |[A-Za-z_][\w\[\]\.]*)\s*\(',body,re.M):
        insts[im.group(2).strip().lstrip('\\')]=im.group(1)
    mods[m.group(1)]=insts
def resolve(path,top='MCU'):
    mod=top; parts=path.split('/')
    i=0
    while i<len(parts)-1:
        insts=mods.get(mod)
        if insts is None: return True  # into a black box / lib cell: cannot check deeper
        # try joining escaped names with '/'
        found=False
        for j in range(len(parts)-1,i,-1):
            cand='/'.join(parts[i:j])
            if cand in insts: mod=insts[cand]; i=j; found=True; break
        if not found: return False
    return True
bad=0;n=0
for p in re.findall(r'get_pins\s+(?:\{)?([^\s\]\}]+)',open(sdc).read()):
    if not p.startswith('mcu0/'): continue
    n+=1
    if not resolve(p[5:]): bad+=1; print('UNRESOLVED',p) if bad<10 else None
print('checked',n,'unresolved',bad)
