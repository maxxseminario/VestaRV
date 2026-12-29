#!/usr/bin/env python3
"""VestaRV: every ISA switch really includes or excludes its part of the core.

Elaborates the core with everything off, everything on, each feature alone and each feature
removed. The generates and units in the elaborated hierarchy, and the instructions the decoder
accepts, must be exactly those the switches ask for. Two mutated copies of the core, with every
switch stuck on and stuck off, must fail for every switch.
"""

import argparse
import concurrent.futures
import os
import re
import subprocess
import sys
import tempfile

NEEDS = {
    'zabha': ['atomics'], 'zacas': ['atomics'], 'zawrs': ['atomics'],
    'zcb': ['compressed'], 'zcmp': ['compressed'], 'zcmt': ['compressed'],
    'umode': ['trapcsr'], 'pmp': ['umode', 'trapcsr'], 'debug': ['trapcsr'],
}

# Generate label -> (features, any one of which builds it; the unit it holds).
GUARDS = {
    'gen_amo':        (['atomics'], None),
    'gen_cboz':       (['zicboz'], None),
    'gen_zcm_seq':    (['zcmp', 'zcmt'], 'zcm_unit'),
    'gen_pause':      (['zihint'], None),
    'gen_wrs':        (['zawrs'], None),
    'gen_mtval':      (['trapcsr'], None),
    'gen_trapcsr_wb': (['trapcsr'], None),
    'gen_debug':      (['debug'], 'debug_unit'),
    'gen_pmp':        (['pmp'], 'pmp_unit'),
    'gen_cdec':       (['compressed'], 'c_dec'),
    'datapath_inst/gen_amo': (['atomics'], None),
    'datapath_inst/gen_fpu': (['zfinx'], 'fpu'),
    'datapath_inst/mainalu/gen_mul':      (['mul'], 'alu_mul'),
    'datapath_inst/mainalu/gen_div':      (['div'], 'div'),
    'datapath_inst/mainalu/gen_minmax':   (['atomics', 'bitmanip'], 'alu_minmax'),
    'datapath_inst/mainalu/gen_zicond':   (['zicond'], 'alu_zicond'),
    'datapath_inst/mainalu/gen_bitmanip': (['bitmanip'], 'alu_bitmanip'),
    'datapath_inst/mainalu/gen_zbb_zbkb': (['bitmanip', 'zbkb'], 'alu_zbb_zbkb'),
    'datapath_inst/mainalu/gen_zbkb':     (['zbkb'], 'alu_zbkb'),
    'datapath_inst/mainalu/gen_clmul':    (['bitmanip', 'zbkc'], 'alu_clmul'),
    'datapath_inst/mainalu/gen_zbkx':     (['zbkx'], 'alu_zbkx'),
    'datapath_inst/mainalu/gen_zkn':      (['zkn'], 'alu_zkn'),
    'csr_unit_inst/gen_hpm':     (['zihpm'], None),
    'csr_unit_inst/gen_jvt':     (['zcmt'], None),
    'csr_unit_inst/gen_fcsr':    (['zfinx'], None),
    'csr_unit_inst/gen_trap':    (['trapcsr'], None),
    'csr_unit_inst/gen_umode':   (['umode'], None),
    'csr_unit_inst/gen_dcsr':    (['debug'], None),
    'csr_unit_inst/gen_pmp_csr': (['pmp'], None),
}

# Generates that follow no ISA switch.
OTHER_GENERATES = re.compile(r'(^|/)gen_(trace|trc|trc_off|mip_taps|mip_taps_none)$')

# Probe of isa_config_tb -> features, any one of which makes it legal.
DECODE = {
    'mul': ['mul'], 'div': ['div'], 'amoadd.w': ['atomics'], 'sh1add': ['bitmanip'],
    'rol': ['bitmanip', 'zbkb'], 'clmul': ['bitmanip', 'zbkc'], 'pack': ['zbkb'],
    'xperm8': ['zbkx'], 'aes32esi': ['zkn'], 'sha256sum0': ['zkn'], 'czero.eqz': ['zicond'],
    'fadd.s': ['zfinx'], 'c.add': ['compressed'], 'c.lbu': ['zcb'], 'cm.push': ['zcmp'],
    'cm.jt': ['zcmt'], 'mop.r.0': ['zimop'], 'amoadd.b': ['zabha'], 'amocas.w': ['zacas'],
    'wrs.nto': ['zawrs'], 'cbo.zero': ['zicboz'], 'pause': ['zihint'],
    'jvt': ['zcmt'], 'fcsr': ['zfinx'], 'mepc': ['trapcsr'], 'mret': ['trapcsr'],
    'pmpcfg0': ['pmp'], 'dcsr': ['debug'],
}

SWITCH = r'(?:isa\.|ENABLE_)'


def partner(path):
    """The two spellings of a guard's else branch."""
    head, _, label = path.rpartition('/')
    head = head + '/' if head else ''
    return {head + label + '_off', head + 'gen_no_' + label[len('gen_'):]}


class Core:
    """One analyzed copy of the core."""

    def __init__(self, ghdl, sources, work):
        os.makedirs(work, exist_ok=True)
        self.ghdl, self.work = ghdl, work
        self.flags = ['--std=08', '-fsynopsys', '--workdir=' + work]
        run = subprocess.run([ghdl, '-a'] + self.flags + sources, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, universal_newlines=True)
        if run.returncode:
            sys.exit('analysis failed:\n' + run.stdout[-4000:])

    def run(self, top, features, *options):
        generics = ['-gENABLE_%s=%s' % (f.upper(), str(f in features).lower()) for f in FEATURES]
        run = subprocess.run([self.ghdl, '-r'] + self.flags + [top] + generics + list(options),
                             cwd=self.work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             universal_newlines=True)
        if run.returncode:
            sys.exit('%s failed with %s:\n%s' % (top, sorted(features), run.stdout[-4000:]))
        return run.stdout

    def hierarchy(self, features):
        """({generate path: built}, {entities present})."""
        generates, entities, stack = {}, set(), []
        for line in self.run('vesta', features, '--disp-tree=inst', '--stop-time=0ns').splitlines():
            m = re.match(r'([ |]*)[+`]-(\w+)(?:\(\d+\))? \[([\w-]+) ?(true|false)?\]', line)
            if not m:
                continue
            depth, name, kind = len(m.group(1)) // 2, m.group(2), m.group(3)
            stack = [s for s in stack if s[0] < depth]
            if kind == 'entity':
                entities.add(name)
            elif kind in ('instance', 'if-generate'):
                stack.append((depth, name))
                if kind == 'if-generate':
                    generates['/'.join(n for _, n in stack)] = m.group(4) == 'true'
        return generates, entities

    def accepted(self, features):
        out = self.run('isa_config_tb', features)
        return {m.group(1): m.group(2) == 'true' for m in re.finditer(r'DECODE (\S+) +(true|false)', out)}

    def errors(self, features):
        """{guard or probe: what is wrong with it} for one feature set."""
        bad = {}
        generates, entities = self.hierarchy(features)
        for path, (any_of, unit) in GUARDS.items():
            want = bool(features.intersection(any_of))
            off = [generates[p] for p in partner(path) if p in generates]
            if generates.get(path) is not want or off != [not want]:
                bad[path] = 'built %s, else branch %s, wanted %s' % (generates.get(path), off, want)
            elif unit and (unit in entities) is not want:
                bad[path] = 'unit %s %s' % (unit, 'missing' if want else 'present')
        known = set(GUARDS).union(*map(partner, GUARDS))
        for path in generates:
            if path not in known and not OTHER_GENERATES.search(path):
                bad[path] = 'generate is not in the GUARDS table'
        accepted = self.accepted(features)
        for probe, any_of in dict(DECODE, add=None).items():
            want = any_of is None or bool(features.intersection(any_of))
            if accepted.get(probe) is not want:
                bad[probe] = 'accepted %s, wanted %s' % (accepted.get(probe), want)
        return bad


FEATURES = []


def feature_list(constants):
    """Every field of isa_t, so that a new feature cannot be left out of this test."""
    body = re.search(r'type isa_t is record(.*?)end record', constants, re.S).group(1)
    return [f for group in re.findall(r'([\w, ]+):\s*boolean', body)
            for f in re.findall(r'\w+', group.lower())]


def configurations():
    everything = set(FEATURES)
    yield 'all off', set()
    yield 'all on', everything
    for f in FEATURES:
        yield f + ' alone', {f, *NEEDS.get(f, [])}
        yield 'all but ' + f, everything - {f} - {g for g, needs in NEEDS.items() if f in needs}


def mutate(text, name, stuck):
    """The same file with every ISA switch stuck on or off."""
    on, off = ('true', 'false') if stuck else ('false', 'true')
    text = re.sub(r'(: if )(not )?[^\n;]*\b' + SWITCH + r'[^\n;]*( generate)',
                  lambda m: m.group(1) + (off if m.group(2) else on) + m.group(3), text)
    if name in ('maindec.vhd', 'c_dec.vhd'):
        text = re.sub(r'\bisa\.\w+', on, text)
    return text


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--ghdl', required=True)
    parser.add_argument('--files-from', required=True)
    args = parser.parse_args()
    ghdl = os.path.abspath(args.ghdl)
    os.environ.setdefault('GHDL_PREFIX', os.path.join(os.path.dirname(ghdl), 'vhdl_libs_v08'))
    with open(args.files_from, encoding='utf-8') as f:
        sources = [os.path.abspath(line.strip()) for line in f if line.strip()]
    tmp = tempfile.mkdtemp(dir=os.environ.get('TEST_TMPDIR'))

    texts = {}
    for path in sources:
        with open(path, encoding='utf-8', newline='') as f:
            texts[path] = f.read()
    constants = next(t for p, t in texts.items() if p.endswith('/constants.vhd'))
    FEATURES.extend(feature_list(constants))

    failures = []
    tested = set().union(*(a for a, _ in GUARDS.values()), *DECODE.values())
    if tested != set(FEATURES):
        failures.append('features without a check, or unknown: %s' % sorted(tested ^ set(FEATURES)))

    core = Core(ghdl, sources, os.path.join(tmp, 'core'))
    configs = list(configurations())
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        for (name, _), bad in zip(configs, pool.map(core.errors, [f for _, f in configs])):
            failures += ['%s: %s: %s' % (name, k, v) for k, v in bad.items()]
    print('%d configurations elaborated' % len(configs))

    for stuck, features in ((True, set()), (False, set(FEATURES))):
        where = os.path.join(tmp, 'stuck_%s' % stuck)
        os.makedirs(where)
        copies = []
        for path in sources:
            copies.append(os.path.join(where, os.path.basename(path)))
            with open(copies[-1], 'w', encoding='utf-8', newline='') as f:
                f.write(mutate(texts[path], os.path.basename(path), stuck))
        missed = (set(GUARDS) | set(DECODE)) - set(Core(ghdl, copies, where + '/work').errors(features))
        failures += ['negative control, switches stuck %s: %s not reported'
                     % ('on' if stuck else 'off', k) for k in sorted(missed)]

    print('\n'.join(failures) or 'every switch includes and excludes its part of the core')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())