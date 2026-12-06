#!/usr/bin/env python3
"""VestaRV: negative controls for the isolation-clamp audit, and the per-tile MCU row.

iso_clamp_audit.py passes on the tracked MCUs; this proves it can FAIL, and runs it on the
per-tile (topology B) MCUs, whose generator lives in the private analog overlay.

  --mode public    hermetic, runs everywhere (//hdl/common/power:iso_clamp_negctrl_test).
                   1. the tracked tree passes;
                   2. the tracked tree with one gated-output clamp deleted from
                      hdl/common/MCU.vhd fails, naming that output;
                   3. a synthetic per-tile fixture (an entity named hart_tile_pt whose
                      afe_sar_rdy / afe_sar_d are the allowlist's always_on_outputs) passes
                      with the two returns unclamped, fails with a switched output's clamp
                      deleted, and fails with the returns clamped again (stale exemption).
                   The fixture is written here, from scratch: it carries the port names
                   the public allowlist already names and nothing of the overlay.

  --mode pertile   the per-tile MCUs (//hdl/common/power:iso_clamp_pertile_test).
                   Finds the source tree, and private/analog in it. Absent (every public
                   checkout, and CI) -> prints SKIPPED and exits 0, unless
                   --require-overlay (the local `make -C platform/common iso-clamp-pertile`).
                   Present -> generates every overlay configuration with
                   "afeTopology": "per_tile" into a temporary --out, audits each MCU.vhd
                   against its tile entity (hart_tile_ptd when afeSarDco, else
                   hart_tile_pt), then mutates it: one switched-output clamp deleted, and
                   for afeSarDco builds one SAR-DCO status clamp deleted, must each FAIL;
                   every afe_sar_rdy clamped again must FAIL as a stale exemption.
                   Nothing is written into the source tree.
"""

import argparse
import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import iso_clamp_audit as A  # noqa: E402

ALLOW_REL = 'hdl/common/power/iso_clamp_allowlist.json'
OVERLAY_REL = 'private/analog'
TMPS = []


def run_audit(files, entity, allow):
	failures, checked, _ = A.audit(files, entity, allow)
	return failures, checked


class Gate:
	def __init__(self):
		self.bad = []

	def expect_ok(self, what, failures, checked):
		if failures:
			self.bad.append('%s: expected PASS, audit failed:\n    %s' % (what, '\n    '.join(failures)))
		else:
			print('  ok   %s (%d crossings)' % (what, checked))

	def expect_fail(self, what, failures, needle):
		hit = [f for f in failures if needle in f]
		if not hit:
			self.bad.append('%s: NEGATIVE CONTROL MISSED: expected a failure naming %r, got %s'
			                % (what, needle, failures or 'PASS'))
		else:
			print('  ok   %s -> FAIL as expected: %s' % (what, hit[0].strip()[:150]))


def clamp_lines(src, prefix=None):
	"""(line, value-arm, hart) of every clamp row, optionally only targets starting with prefix."""
	out = []
	for m in A._CLAMP.finditer(src):
		tgt = A.norm(m.group('tgt'))
		if prefix and not tgt.startswith(prefix):
			continue
		out.append((m.group(0), A.norm(m.group('val')), int(m.group('h'))))
	return out


def drop(src, line):
	assert src.count(line) == 1, 'clamp row not unique: ' + line
	return src.replace(line + '\n', '', 1)


def write(path, text):
	os.makedirs(os.path.dirname(path), exist_ok=True)
	with open(path, 'w', encoding='utf-8') as fh:
		fh.write(text)
	return path


# ---------------------------------------------------------------------------------- public

FIXTURE_ENTITY = '''library ieee;
use ieee.std_logic_1164.all;
entity hart_tile_pt is
  port (
    clk         : in  std_logic;
    pd_iso_en   : in  std_logic;
    req         : out std_logic;
    status      : out std_logic_vector(3 downto 0);
    afe_sar_rdy : out std_logic;
    afe_sar_d   : out std_logic_vector(11 downto 0)
  );
end entity;
architecture wiring of hart_tile_pt is
begin
end architecture;
'''


def fixture_mcu(clamp_aon):
	rows, insts = [], []
	for h in (1, 2):
		s = str(h - 1)
		rows += ['    req_%d    <= t%d_req_raw    when pd_iso_en(%d) = \'0\' else \'0\';' % (h, h, h),
		         '    status_%d <= t%d_status_raw when pd_iso_en(%d) = \'0\' else (others => \'0\');'
		         % (h, h, h)]
		rdy, d = 't%d_rdy_raw' % h, 't%d_d_raw' % h
		if clamp_aon:
			rows += ['    sar_rdy_%s <= %s when pd_iso_en(%d) = \'0\' else \'0\';' % (s, rdy, h),
			         '    sar_d_%s   <= %s when pd_iso_en(%d) = \'0\' else (others => \'0\');' % (s, d, h)]
		insts += ['  tile%d : entity work.hart_tile_pt' % h,
		          '    port map (',
		          '      clk         => clk,',
		          '      pd_iso_en   => pd_iso_en(%d),' % h,
		          '      req         => t%d_req_raw,' % h,
		          '      status      => t%d_status_raw,' % h,
		          '      afe_sar_rdy => %s,' % rdy,
		          '      afe_sar_d   => %s' % d,
		          '    );']
	return ('architecture fixture of MCU is\nbegin\n' + '\n'.join(insts) + '\n'
	        + '\n'.join(rows) + '\nend architecture;\n')


def mode_public(args, g):
	allow = json.load(open(args.allowlist, encoding='utf-8'))
	with open(args.files_from, encoding='utf-8') as fh:
		files = [l.strip() for l in fh if l.strip().endswith(('.vhd', '.vhdl'))]
	tmp = tempfile.mkdtemp(prefix='isoclamp_')
	TMPS.append(tmp)

	print('[1] tracked tree, entity hart_tile')
	g.expect_ok('tracked tree', *run_audit(files, args.entity, allow))

	mcu = [f for f in files if f.endswith('hdl/common/MCU.vhd')]
	if len(mcu) != 1:
		g.bad.append('hdl/common/MCU.vhd not in the source manifest (%s)' % mcu)
		return
	src = open(mcu[0], encoding='utf-8').read()
	rows = clamp_lines(src)
	if not rows:
		g.bad.append('hdl/common/MCU.vhd has no clamp rows; the negative control has nothing to cut')
		return
	line, val, h = rows[0]
	mut = write(os.path.join(tmp, 'pub', 'MCU.vhd'), drop(src, line))
	print('[2] hdl/common/MCU.vhd with the clamp of %s (hart %d) deleted' % (val, h))
	g.expect_fail('MCU.vhd minus one clamp',
	              run_audit([mut if f == mcu[0] else f for f in files], args.entity, allow)[0],
	              '=> %s crosses' % val)

	print('[3] synthetic per-tile fixture, entity hart_tile_pt')
	ent = write(os.path.join(tmp, 'fix', 'hart_tile_pt.vhd'), FIXTURE_ENTITY)
	good = write(os.path.join(tmp, 'fix', 'MCU.vhd'), fixture_mcu(False))
	g.expect_ok('fixture, converter returns unclamped', *run_audit([good], ent, allow))
	fsrc = open(good, encoding='utf-8').read()
	line, val, h = clamp_lines(fsrc, 'status_')[0]
	cut = write(os.path.join(tmp, 'fix_cut', 'MCU.vhd'), drop(fsrc, line))
	g.expect_fail('fixture minus the %s clamp' % val, run_audit([cut], ent, allow)[0],
	              '=> %s crosses' % val)
	stale = write(os.path.join(tmp, 'fix_stale', 'MCU.vhd'), fixture_mcu(True))
	g.expect_fail('fixture with afe_sar_rdy/afe_sar_d clamped again',
	              run_audit([stale], ent, allow)[0], 'always_on_outputs[afe_sar_rdy]')


# --------------------------------------------------------------------------------- pertile

def find_root(explicit):
	if explicit:
		return os.path.abspath(explicit)
	# A runfile is a symlink into the source tree (the row is tagged local, so unsandboxed).
	here = os.path.realpath(os.path.abspath(__file__))
	suffix = os.sep + os.path.join('hdl', 'common', 'power', os.path.basename(here))
	if here.endswith(suffix):
		return here[:-len(suffix)]
	return None


def pertile_configs(root):
	cdir = os.path.join(root, OVERLAY_REL, 'platform', 'common', 'config')
	found = []
	for name in sorted(os.listdir(cdir)):
		if not name.endswith('.json'):
			continue
		try:
			cfg = json.load(open(os.path.join(cdir, name), encoding='utf-8'))
		except ValueError:
			continue
		if isinstance(cfg, dict) and cfg.get('afeTopology') == 'per_tile':
			found.append((name[:-5], os.path.join(cdir, name), bool(cfg.get('afeSarDco'))))
	return found


def generate(root, cfg, out):
	env = dict(os.environ)
	env.pop('BUILD_WORKSPACE_DIRECTORY', None)
	env.pop('VESTA_OVERLAY', None)
	env.pop('CHIP_CONFIG', None)
	env.pop('CHIP_NAME', None)
	env.pop('PYTHONSAFEPATH', None)
	env['PYTHONDONTWRITEBYTECODE'] = '1'
	# The generator's own modules come from the source tree (they locate their inputs from
	# __file__); only third-party packages (systemrdl-compiler) come from this test's path.
	pydir = os.path.join(root, 'platform', 'common', 'python')
	env['PYTHONPATH'] = os.pathsep.join([pydir] + [p for p in sys.path if p])
	r = subprocess.run([sys.executable, os.path.join(pydir, 'generate.py'), '--config', cfg, '--out', out],
	                   cwd=pydir, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
	                   universal_newlines=True)
	return r.returncode, r.stdout


def mode_pertile(args, g):
	root = find_root(args.workspace)
	ov = os.path.join(root, OVERLAY_REL) if root else None
	if not ov or not os.path.isfile(os.path.join(ov, 'platform', 'common', 'python', 'vesta_overlay.py')):
		msg = ('SKIPPED: the private analog overlay (%s/) is not in this checkout (%s), so no per-tile '
		       'MCU can be generated. The public half of this property, including its negative '
		       'controls, is //hdl/common/power:iso_clamp_negctrl_test. With the overlay installed, '
		       'run `make -C platform/common iso-clamp-pertile`.'
		       % (OVERLAY_REL, root or 'source tree not found'))
		if args.require_overlay:
			g.bad.append(msg.replace('SKIPPED', 'overlay required'))
		else:
			print(msg)
		return
	allow = json.load(open(os.path.join(root, ALLOW_REL), encoding='utf-8'))
	cfgs = pertile_configs(root)
	if not cfgs:
		g.bad.append('overlay present but no configuration has "afeTopology": "per_tile"')
		return
	tmp = tempfile.mkdtemp(prefix='isoclamp_pt_')
	TMPS.append(tmp)
	print('per-tile configurations: ' + ', '.join(c[0] for c in cfgs))
	with concurrent.futures.ThreadPoolExecutor(max_workers=min(4, len(cfgs))) as ex:
		gens = {c[0]: ex.submit(generate, root, c[1], os.path.join(tmp, c[0])) for c in cfgs}
	for name, cfg, sardco in cfgs:
		rc, log = gens[name].result()
		if rc != 0:
			g.bad.append('%s: generate.py failed (rc %d):\n%s' % (name, rc, log[-3000:]))
			continue
		entity_name = 'hart_tile_ptd' if sardco else 'hart_tile_pt'
		ent = os.path.join(ov, 'hdl', 'common', entity_name + '.vhd')
		mcu = os.path.join(tmp, name, 'out', 'hdl', 'MCU.vhd')
		src = open(mcu, encoding='utf-8').read()
		print('[%s] entity %s' % (name, entity_name))
		if not re.search(r'entity\s+work\.' + entity_name + r'\b(?!\w)', src, re.I):
			g.bad.append('%s: MCU.vhd instantiates no %s' % (name, entity_name))
			continue
		g.expect_ok(name, *run_audit([mcu], ent, allow))

		aon = set(p for p, e in allow.get('always_on_outputs', {}).items()
		          if entity_name in e.get('entities', []))
		rows = clamp_lines(src)
		sw = [r for r in rows if 'sdco' not in r[1]]
		cuts = [('switched output', sw[0])] if sw else []
		if sardco:
			sd = clamp_lines(src, 'sdco_')
			if sd:
				cuts.append(('SAR-DCO status', sd[0]))
			else:
				g.bad.append('%s: afeSarDco build has no sdco_* clamp rows' % name)
		if not cuts:
			g.bad.append('%s: no clamp rows to cut' % name)
		for kind, (line, val, h) in cuts:
			mut = write(os.path.join(tmp, name + '_cut_' + kind.split()[0], 'MCU.vhd'), drop(src, line))
			g.expect_fail('%s minus the %s clamp of %s (hart %d)' % (name, kind, val, h),
			              run_audit([mut], ent, allow)[0], '=> %s crosses' % val)

		if 'afe_sar_rdy' in aon:
			A.set_entity(ent)
			pairs = []
			for _label, _line, assoc in A.instances(mcu, src):
				im = A._ISO_ACTUAL.match(assoc.get('pd_iso_en') or '')
				if im and assoc.get('afe_sar_rdy'):
					pairs.append((assoc['afe_sar_rdy'], int(im.group(1))))
			if not pairs:
				g.bad.append('%s: no gated %s instance maps afe_sar_rdy' % (name, entity_name))
				continue
			extra = ''.join('    aon_clamped_%d <= %s when pd_iso_en(%d) = \'0\' else \'0\';\n'
			                % (i, a, h) for i, (a, h) in enumerate(pairs))
			at = src.rfind('end architecture')
			stale = write(os.path.join(tmp, name + '_stale', 'MCU.vhd'), src[:at] + extra + src[at:])
			g.expect_fail('%s with every afe_sar_rdy clamped again' % name,
			              run_audit([stale], ent, allow)[0], 'always_on_outputs[afe_sar_rdy]')


def main(argv=None):
	ap = argparse.ArgumentParser()
	ap.add_argument('--mode', choices=('public', 'pertile'), required=True)
	ap.add_argument('--files-from')
	ap.add_argument('--entity')
	ap.add_argument('--allowlist')
	ap.add_argument('--workspace', help='source tree root (pertile; default: found from this file)')
	ap.add_argument('--require-overlay', action='store_true',
	                help='pertile: fail instead of skipping when the overlay is absent')
	args = ap.parse_args(argv)
	g = Gate()
	if args.mode == 'public' and not (args.files_from and args.entity and args.allowlist):
		ap.error('--mode public needs --files-from, --entity and --allowlist')
	try:
		(mode_public if args.mode == 'public' else mode_pertile)(args, g)
	finally:
		for t in TMPS:
			shutil.rmtree(t, ignore_errors=True)
	if g.bad:
		print('\nISO-CLAMP SELF-TEST FAILED (%d)' % len(g.bad))
		for b in g.bad:
			print('  ' + b)
		return 1
	print('iso-clamp self-test OK (%s)' % args.mode)
	return 0


if __name__ == '__main__':
	sys.exit(main())
