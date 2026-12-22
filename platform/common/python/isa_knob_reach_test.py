#!/usr/bin/env python3
"""VestaRV: every core knob of the chip configuration reaches the generated RTL.

Generates the chip with each knob alone and with everything on, and checks each CORE_ and TILE_
constant of MemoryMap.vhd against the knobs, then the generic maps from MCU.vhd down to the core.
A knob without the feature it needs must stop the generator with a message naming both.
"""

import json
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..', '..'))

# Knob -> generic, where the generic is not simply ENABLE_<KNOB>.
GENERIC = {
    'priv.pmpEntries': 'PMP_ENTRIES',
    'debug.enable': 'ENABLE_DEBUG',
    'core.fetchAhead': 'ENABLE_IF_AHEAD',
}
# Knobs that only shape the tiles' constants, and knobs that select no hardware.
TILE_KNOBS = {'isa.minimalTiles', 'isa.tileMul'}
DOCS_ONLY = {'isa.fastMul', 'isa.counters', 'isa.counters64'}
# Switches a minimal tile takes from the chip; the others are off there.
MINIMAL_TILE_KEEPS = {'isa.atomics', 'isa.compressed', 'priv.trapCsr'}
# Generics that come from a CORE_ constant on every hart.
CHIP_WIDE = {'ENABLE_DEBUG', 'ENABLE_IF_AHEAD'}

NEEDS = {
    'isa.zabha': 'isa.atomics', 'isa.zacas': 'isa.atomics', 'isa.zawrs': 'isa.atomics',
    'isa.zcb': 'isa.compressed', 'isa.zcmp': 'isa.compressed', 'isa.zcmt': 'isa.compressed',
    'priv.umode': 'priv.trapCsr', 'priv.pmp': 'priv.umode', 'debug.enable': 'priv.trapCsr',
}


def generic(knob):
    return GENERIC.get(knob, 'ENABLE_' + knob.split('.')[1].upper())


def generate(knobs, out):
    """Run the generator on {dotted knob: value}; returns (exit code, log)."""
    config = {'chipName': 'KnobReach'}
    for knob, value in knobs.items():
        group, key = knob.split('.')
        config.setdefault(group, {})[key] = value
    os.makedirs(out)
    path = os.path.join(out, 'config.json')
    with open(path, 'w', encoding='utf-8') as f:
        json.dump(config, f)
    env = {k: v for k, v in os.environ.items()
           if k not in ('BUILD_WORKSPACE_DIRECTORY', 'CHIP_CONFIG', 'CHIP_NAME')}
    env.update(PYTHONPATH=os.pathsep.join([HERE] + [p for p in sys.path if p]),
               PYTHONDONTWRITEBYTECODE='1')
    run = subprocess.run([sys.executable, os.path.join(HERE, 'generate.py'), '--config', path, '--out', out],
                         cwd=HERE, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         universal_newlines=True)
    return run.returncode, run.stdout


def read(*parts):
    with open(os.path.join(*parts), encoding='utf-8') as f:
        return f.read()


def expected(knobs):
    """{constant: value} for a full {knob: value} setting."""
    want = {}
    for knob, value in knobs.items():
        if knob in TILE_KNOBS or knob in DOCS_ONLY:
            continue
        name = generic(knob)
        want['CORE_' + name] = value
        if name in CHIP_WIDE:
            continue
        if knobs['isa.minimalTiles']:
            if knob == 'isa.mul':
                value = value and knobs['isa.tileMul']
            elif isinstance(value, bool):
                value = value and knob in MINIMAL_TILE_KEEPS
        want['TILE_' + name] = value
    return want


def constant_errors(memory_map, knobs):
    got = {m.group(1): {'true': True, 'false': False}.get(m.group(2)) if m.group(2).isalpha()
           else int(m.group(2))
           for m in re.finditer(r'constant ((?:CORE|TILE)_(?:ENABLE_\w+|PMP_ENTRIES))\s*:\s*\w+\s*:=\s*(\w+);',
                                memory_map)}
    want = expected(knobs)
    return ['%s is %s, wanted %s' % (k, got.get(k), want.get(k))
            for k in sorted(set(got) | set(want)) if got.get(k) != want.get(k)]


def generic_maps(text, entity):
    """[{generic: actual}] for every instance of an entity."""
    return [dict(re.findall(r'\b(ENABLE_\w+|PMP_ENTRIES)\s*=>\s*(\w+)', m.group(1)))
            for m in re.finditer(r':\s*(?:entity\s+work\.)?' + entity + r'\s+generic\s+map\s*\((.*?)\)\s*port\s+map',
                                 text, re.S)]


def map_errors(mcu, generics):
    """Hart 0 must take the CORE_ constants and every tile the TILE_ ones."""
    bad = []
    for entity, prefix in (('orch_tile', 'CORE_'), ('hart_tile', 'TILE_')):
        maps = generic_maps(mcu, entity)
        if not maps:
            bad.append('MCU.vhd has no ' + entity)
        for m in maps:
            bad += ['MCU.vhd %s: %s => %s' % (entity, g, m.get(g)) for g in sorted(generics)
                    if m.get(g) != ('CORE_' if g in CHIP_WIDE else prefix) + g]
    return bad


def passthrough_errors(generics):
    """orch_tile and hart_tile hand every generic on under its own name."""
    bad = []
    for name, inner in (('orch_tile', 'hart_tile'), ('hart_tile', 'vesta')):
        maps = generic_maps(read(ROOT, 'hdl', 'common', name + '.vhd'), inner)
        if len(maps) != 1:
            bad.append('%s.vhd has %d %s instances' % (name, len(maps), inner))
        bad += ['%s.vhd: %s => %s' % (name, g, m.get(g)) for m in maps for g in sorted(generics)
                if m.get(g) != g]
    return bad


def main():
    tmp = tempfile.mkdtemp(dir=os.environ.get('TEST_TMPDIR'))
    failures = []

    rc, log = generate({}, os.path.join(tmp, 'default'))
    if rc:
        sys.exit('the default configuration does not generate:\n' + log[-3000:])
    resolved = json.loads(read(tmp, 'default', 'out', 'config', 'ChipConfig.resolved.json'))
    default = {'%s.%s' % (group, key): value for group in ('isa', 'priv', 'debug', 'core')
               for key, value in resolved[group].items()}
    switches = [k for k, v in default.items() if isinstance(v, bool)]
    hardware = [k for k in switches if k not in TILE_KNOBS | DOCS_ONLY]
    generics = {generic(k) for k in default if k not in TILE_KNOBS | DOCS_ONLY}
    core = read(ROOT, 'hdl', 'common', 'vesta', 'vesta.vhd').split('end entity')[0]
    in_core = set(re.findall(r'^\s*(ENABLE_\w+|PMP_ENTRIES)\s*:', core, re.M))
    if generics != in_core:
        failures.append('knobs and core generics differ: %s' % sorted(generics ^ in_core))
    failures += passthrough_errors(generics)

    off = dict(default, **{k: False for k in hardware}, **{'isa.minimalTiles': False})
    on = dict(off, **{k: True for k in hardware})
    cases = {'all off': off, 'all on': on, 'default': default,
             'pmpEntries 8': dict(on, **{'priv.pmpEntries': 8}),
             'minimal tiles': dict(on, **{'isa.minimalTiles': True}),
             'minimal tiles without mul': dict(on, **{'isa.minimalTiles': True, 'isa.tileMul': False})}
    for knob in hardware:
        cases[knob] = dict(off, **{knob: True})
        need = NEEDS.get(knob)
        while need:
            cases[knob][need] = True
            need = NEEDS.get(need)

    for i, (name, knobs) in enumerate(cases.items()):
        out = os.path.join(tmp, 'case%d' % i)
        rc, log = generate(knobs, out)
        if rc:
            failures.append('%s: generator failed:\n%s' % (name, log[-1500:]))
            continue
        memory_map, mcu = (read(out, 'out', 'hdl', f) for f in ('MemoryMap.vhd', 'MCU.vhd'))
        failures += ['%s: %s' % (name, e) for e in constant_errors(memory_map, knobs) + map_errors(mcu, generics)]
        if name == 'all on':
            # Negative control: a knob dropped at either stage must be noticed.
            for constant in expected(knobs):
                broken = re.sub(r'(constant %s\s*:\s*\w+\s*:=\s*)\w+' % constant, r'\g<1>false', memory_map)
                if not constant_errors(broken, knobs):
                    failures.append('negative control: a wrong %s is not reported' % constant)
            for g in generics:
                if not map_errors(re.sub(r'\b%s(\s*=>)' % g, r'LOST\1', mcu, count=1), generics):
                    failures.append('negative control: an unmapped %s is not reported' % g)

    for i, (knob, need) in enumerate(NEEDS.items()):
        rc, log = generate(dict(cases[knob], **{need: False}), os.path.join(tmp, 'missing%d' % i))
        if rc == 0 or '%s requires %s' % (knob, need) not in log:
            failures.append('%s without %s: no clear error (exit %d)' % (knob, need, rc))

    print('%d configurations generated' % len(cases))
    print('\n'.join(failures) or 'every knob reaches the core')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
