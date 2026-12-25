#!/usr/bin/env python3
"""VestaRV: the isolation-clamp completeness gate.

hart_tile sits in a switchable MTCMOS power domain (cpf/hart_tile.cpf). Its
isolation is NOT a CPF isolation rule and therefore NOT tool-inserted: Genus
reports `CPI-502 No isolation rules defined` / `CPI-517 0 isolation cells
inserted` and Xcelium reports `LPNOISO`, both correctly. Every gated-to-always-on
crossing is instead clamped by an explicit RTL AND gate on the ALWAYS-ON MCU side
of the boundary, written by platform/common/python/mcu_vhd.py into the generated
MCU.vhd. No tool checks that the set of those clamps is COMPLETE. This does.

An output of a gated hart_tile instance that nobody clamps is a floating pin of a
dark domain sampled by always-on logic: X in simulation, an indeterminate level on
silicon. It passes synthesis, P&R, LVS and the whole functional regression,
because none of them power the domain down.

The rule, per hart_tile instance:

  * an instance whose `pd_iso_en` actual is the literal '0' is ALWAYS-ON. It never
    gates, so its outputs are not crossings. Such an instance must be named in the
    allowlist's `always_on_instances`, so that tying a gateable tile's pd_iso_en
    low by accident is a failure and not a silent exemption.
  * an instance whose `pd_iso_en` actual is a bare identifier is a PASS-THROUGH
    wrapper: the boundary is its parent's, not its own. It must be named in the
    allowlist's `wrapper_instances`, checked the same way.
  * testbenches (any path with a /tb/ component) are skipped: a bench drives the
    tile directly and has no always-on side to protect. The count is reported.
  * otherwise the actual must be `pd_iso_en(h)`, and for every OUT port of
    hdl/common/hart_tile.vhd either
      - the port is unassociated or associated with `open`, in which case the port
        must carry a reason in the allowlist's `unconnected_outputs` AND that
        entry's `files` list must name this file (an output nothing reads is not
        a crossing, but which outputs those are is a property of the
        configuration, so the exemption is scoped to the file it was checked in),
        or
      - the actual expression appears verbatim as the value arm of a clamp
        assignment in the same file:
            <target> <= <actual> when pd_iso_en(h) = '0' else <zero>;
        with a ZERO else arm, because clamp-0 is what equals the tile's boundary
        register reset values (cpf/hart_tile.cpf), or
      - the actual is exactly the bits of hart h in a vector that goes to an input of
        a hdl/common/tile_isolation.vhd instance in the same file.

THE CLAMP BLOCK. Where a file instantiates tile_isolation, all of this must hold:
  * the block itself (BlockSource) is nothing but one generate loop over the harts, and
    every output is one input of the same shape, clamped to 0 by iso_en(h), with the bits
    of hart h on both sides;
  * the instance (check_block) connects iso_en to the whole pd_iso_en vector, each vector
    in full and at the same position, and the output of every input that it uses;
  * a vector from the tiles appears nowhere else in the file: only its declaration, the
    outputs of gated tiles and the inputs of the block may name it, so always-on logic
    cannot read an unclamped value.

ALWAYS-ON OUTPUTS (2026-12-05). A tile output that is not a gated-domain output at all -- the per-tile analog
channel's converter returns afe_sar_rdy / afe_sar_d, bare wires from the always-on anatop_ch macro -- may stay
unclamped when the allowlist's `always_on_outputs` names it for the audited entity, with a reason. The entity is
the --entity file's entity, `hart_tile` by default (the Bazel row); run the script with --entity
private/analog/hdl/common/hart_tile_pt.vhd (or hart_tile_ptd.vhd) against an overlay-generated MCU.vhd to audit a
per-tile channel build. Allowlist entries other than always_on_outputs belong to hart_tile unless they carry an
`entity`, and their staleness is checked only when that entity is the one audited.

Reads text, like //hdl/common/cdc:cdc_manifest_test, so it sees the emitter's
output and not a synthesised structure. The structural counterpart is a gate
netlist clamp audit.

    iso_clamp_audit.py --files-from <list> --entity hdl/common/hart_tile.vhd \
                       --allowlist hdl/common/power/iso_clamp_allowlist.json
"""

import argparse
import json
import os
import re
import sys

ENTITY = 'hart_tile'

# Zero-valued else arms. Anything else is a clamp to a non-reset value, which is a
# defect in its own right: the arbiter's IDLE sampler has to see a released master.
ZERO_ARMS = {"'0'", "(others => '0')", '"00"', '"0000"'}

_COMMENT = re.compile(r'--.*$', re.M)
_BLOCK_COMMENT = re.compile(r'/\*.*?\*/', re.S)
_INST = re.compile(r'^[ \t]*(?P<label>\w+)[ \t]*:[ \t]*entity[ \t]+work\.' + ENTITY + r'\b',
                   re.M | re.I)
_CLAMP = re.compile(
    r"^[ \t]*(?P<tgt>[^<\n]+?)[ \t]*<=[ \t]*(?P<val>.+?)"
    r"[ \t]+when[ \t]+pd_iso_en\((?P<h>\d+)\)[ \t]*=[ \t]*'0'"
    r"[ \t]+else[ \t]+(?P<els>.+?);[ \t]*$", re.M | re.I)
_ISO_ACTUAL = re.compile(r"^pd_iso_en\((\d+)\)$", re.I)
_BARE_ID = re.compile(r'^\w+$')
BLOCK = 'tile_isolation'
_BLOCK_INST = re.compile(r'\b(?P<label>\w+)\s*:\s*entity\s+work\s*\.\s*' + BLOCK + r'\b', re.I)
_BLOCK_CLAMP = re.compile(r"^(?P<out>\w+)\s*(?P<obits>\(.*?\))\s*<=\s*(?P<in>\w+)\s*(?P<ibits>\(.*\))"
                          r"\s*when\s+iso_en\s*\(\s*h\s*\)\s*=\s*'0'\s+else\s+(?P<els>.+)$", re.I | re.S)
_VECTOR = re.compile(r'^std_logic_vector\s*(\(.*\))$', re.I | re.S)
_COUNT = re.compile(r'\bconstant\s+(\w+)\s*:\s*natural\s*:=\s*(\d+)\s*;', re.I)
# A value for SH_AW that no other width in the design can equal by accident
_ODD_WIDTH = 1009
_TB_PATH = re.compile(r'(^|/)tb/')


def norm(text):
	"""Collapse whitespace so an actual and a clamp value arm compare textually."""
	return ' '.join(text.split())


def strip_comments(text):
	return _COMMENT.sub('', _BLOCK_COMMENT.sub('', text))


def set_entity(path):
	"""The audited entity is the one the --entity file declares (its basename): hart_tile by default."""
	global ENTITY, _INST
	ENTITY = os.path.splitext(os.path.basename(path))[0]
	_INST = re.compile(r'^[ \t]*(?P<label>\w+)[ \t]*:[ \t]*entity[ \t]+work\.' + ENTITY + r'\b(?!\w)',
	                   re.M | re.I)


def _entity_of(entry):
	return entry.get('entity', 'hart_tile') if isinstance(entry, dict) else 'hart_tile'


def entity_outputs(path):
	"""OUT port names of the audited entity, in declaration order."""
	src = open(path, encoding='utf-8').read()
	m = re.search(r'^entity[ \t]+' + ENTITY + r'[ \t]+is\b(.*?)^end[ \t]+entity[ \t]*;',
	              src, re.M | re.S | re.I)
	if not m:
		raise SystemExit('iso_clamp_audit: no entity ' + ENTITY + ' in ' + path)
	body = strip_comments(m.group(1))
	pm = re.search(r'\bport[ \t]*\((.*)\)[ \t]*;', body, re.S | re.I)
	if not pm:
		raise SystemExit('iso_clamp_audit: no port clause in ' + path)
	outs = []
	depth = 0
	item = ''
	for ch in pm.group(1):
		if ch == '(':
			depth += 1
		elif ch == ')':
			depth -= 1
		if ch == ';' and depth == 0:
			outs += _decl_outs(item)
			item = ''
		else:
			item += ch
	outs += _decl_outs(item)
	return outs


def _decl_outs(item):
	if ':' not in item:
		return []
	names, rest = item.split(':', 1)
	rest = rest.split(':=')[0].strip()
	if not re.match(r'\bout\b', rest, re.I):
		return []
	return [n.strip() for n in names.split(',') if n.strip()]


def instances(path, src):
	"""Every hart_tile instantiation as (label, line, {formal: actual-or-None})."""
	found = []
	lines = src.split('\n')
	for m in _INST.finditer(src):
		start = src.count('\n', 0, m.start())
		i = start
		while i < len(lines) and not re.search(r'\bport\s+map\s*\(', lines[i], re.I):
			i += 1
			if i - start > 400:
				raise SystemExit('iso_clamp_audit: no port map for ' + m.group('label')
				                 + ' in ' + path)
		assoc = {}
		i += 1
		while i < len(lines):
			line = _COMMENT.sub('', lines[i]).strip()
			if line == ');':
				break
			if line:
				body = line[:-1].rstrip() if line.endswith(',') else line
				if '=>' in body:
					formal, actual = body.split('=>', 1)
					formal = formal.strip()
					if formal.count('(') == formal.count(')'):
						assoc[formal.lower()] = norm(actual)
			i += 1
		else:
			raise SystemExit('iso_clamp_audit: unterminated port map for '
			                 + m.group('label') + ' in ' + path)
		found.append((m.group('label'), start + 1, assoc))
	return found


def clamps(path, src):
	"""hart index -> {normalised value arm}, and the bad-else-arm failures found."""
	table, bad = {}, []
	for m in _CLAMP.finditer(src):
		h = int(m.group('h'))
		els = norm(m.group('els'))
		if els not in ZERO_ARMS:
			bad.append('%s:%d: clamp of %s for hart %d has a NON-ZERO else arm %s; '
			           'clamp-0 is what equals the tile boundary registers\' reset values'
			           % (path, src.count('\n', 0, m.start()) + 1,
			              norm(m.group('tgt')), h, els))
			continue
		table.setdefault(h, set()).add(norm(m.group('val')))
	return table, bad


def evaluate(expr, env):
	"""An integer expression of the names in env, + - * and parentheses."""
	text = re.sub(r'[a-z_]\w*', lambda m: str(env.get(m.group(), '?')), expr.lower())
	if not re.match(r'^[\d\s()*+-]+$', text) or '**' in text:
		raise ValueError(expr)
	try:
		return int(eval(text, {'__builtins__': {}}))
	except (SyntaxError, TypeError):
		raise ValueError(expr)


def bits(text, env):
	"""(high, low) of "(i)" or "(high downto low)"; ValueError for anything else."""
	text = text.strip()
	if not (text.startswith('(') and text.endswith(')')):
		raise ValueError(text)
	parts = re.split(r'\bdownto\b', text[1:-1], flags=re.I)
	if len(parts) > 2:
		raise ValueError(text)
	return evaluate(parts[0], env), evaluate(parts[-1], env)


def split_list(text):
	"""The items of a list separated by commas outside parentheses."""
	items, depth, item = [], 0, ''
	for ch in text:
		depth += {'(': 1, ')': -1}.get(ch, 0)
		if ch == ',' and depth == 0:
			items.append(item)
			item = ''
		else:
			item += ch
	return [norm(i) for i in items + [item] if i.strip()]


def parenthesized(src, start):
	"""(first, last + 1) of the text inside the parentheses that open at or after start."""
	first = src.index('(', start) + 1
	depth = 1
	for i in range(first, len(src)):
		depth += {'(': 1, ')': -1}.get(src[i], 0)
		if depth == 0:
			return first, i
	raise ValueError('unbalanced parentheses')


def port_map(src, start):
	"""(generics, ports, end) of the instance at start; the first two are lists of (formal, actual, position)."""
	out = []
	for kind in ('generic', 'port'):
		m = re.compile(r'\b' + kind + r'\s+map\s*\(', re.I).search(src, start)
		if not m or ';' in src[start:m.start()]:
			out.append([])
			continue
		first, last = parenthesized(src, m.start())
		rows = []
		for item in split_list(src[first:last]):
			formal, sep, actual = item.partition('=>')
			if not sep:
				raise ValueError('positional association ' + item)
			rows.append((formal.strip().lower(), actual.strip().lower()))
		out.append(rows)
		start = last
	return out[0], out[1], start


class BlockSource:
	"""tile_isolation.vhd: its ports, and proof that it clamps every output to 0 with iso_en of the same hart."""

	def __init__(self, path):
		self.failures = []
		self.inputs, self.outputs = {}, {}	# port -> bits per hart
		self.input_of = {}			# output -> input
		src = strip_comments(open(path, encoding='utf-8').read())
		self.path = path
		try:
			self.read_ports(src)
			self.read_clamps(src)
		except (ValueError, AttributeError) as e:
			self.fail('cannot follow the source: %s' % e)

	def fail(self, text):
		self.failures.append('%s: %s' % (self.path, text))

	def field_width(self, port, rng):
		"""Bits per hart of a port that has one field for each hart from 1 to NHARTS-1."""
		widths = set()
		for n in (2, 3, 5, 18):
			hi, lo = bits(rng, {'nharts': n, 'sh_aw': _ODD_WIDTH})
			widths.add(lo if lo > 0 and hi == n * lo - 1 else None)
		if len(widths) != 1 or None in widths:
			self.fail('port %s does not have one field for each hart from 1 to NHARTS-1' % port)
			return None
		return widths.pop()

	def read_ports(self, src):
		ent = re.search(r'\bentity\s+' + BLOCK + r'\s+is\b(.*?)\bend\s+entity\b', src, re.I | re.S).group(1)
		first, last = parenthesized(ent, re.search(r'\bport\s*\(', ent, re.I).start())
		for item in ent[first:last].split(';'):
			m = re.match(r"^\s*(\w+)\s*:\s*(in|out)\s+(std_logic_vector\s*\(.*?\))\s*(:=\s*\(others\s*=>\s*'0'\))?\s*$",
			             item, re.I | re.S)
			if not m:
				self.fail('unexpected port declaration "%s"' % norm(item))
				continue
			name, way, rng = m.group(1).lower(), m.group(2).lower(), _VECTOR.match(m.group(3)).group(1)
			(self.inputs if way == 'in' else self.outputs)[name] = self.field_width(name, rng)
		if self.inputs.pop('iso_en', None) != 1:
			self.fail('iso_en is not an input with one bit for each hart')

	def read_clamps(self, src):
		body = re.search(r'\barchitecture\s+\w+\s+of\s+' + BLOCK + r'\s+is\b(.*)\bend\s+architecture\b',
		                 src, re.I | re.S).group(1)
		loop = re.match(r'^\s*begin\s+\w+\s*:\s*for\s+h\s+in\s+1\s+to\s+nharts\s*-\s*1\s+generate\b(.*)'
		                r'\bend\s+generate(\s+\w+)?\s*;\s*$', body, re.I | re.S)
		if not loop:
			raise ValueError('the architecture must be one generate loop over harts 1 to NHARTS-1 and nothing else')
		for stmt in [norm(s) for s in loop.group(1).split(';') if s.strip()]:
			m = _BLOCK_CLAMP.match(stmt)
			if not m:
				self.fail('"%s" is not a clamp "<output> <= <input> when iso_en(h) = \'0\' else <zero>"' % stmt)
				continue
			out, inp = m.group('out').lower(), m.group('in').lower()
			if norm(m.group('els')) not in ZERO_ARMS:
				self.fail('the clamp of %s has a NON-ZERO else arm %s' % (out, m.group('els')))
			if out not in self.outputs or inp not in self.inputs:
				self.fail('"%s" does not connect an output to an input' % stmt)
				continue
			if out in self.input_of or inp in self.input_of.values():
				self.fail('%s or %s has more than one clamp' % (out, inp))
			self.input_of[out] = inp
			for port, rng, width in ((out, m.group('obits'), self.outputs[out]),
			                         (inp, m.group('ibits'), self.inputs[inp])):
				for h in (1, 2, 4):
					want = width and ((h + 1) * width - 1, h * width)
					if bits(rng, {'h': h, 'sh_aw': _ODD_WIDTH}) != want:
						self.fail('the clamp of %s uses %s%s, which is not the field of hart h' % (out, port, rng))
						break
			if self.outputs[out] != self.inputs[inp]:
				self.fail('%s and %s have different widths' % (out, inp))
		for port in sorted(set(self.outputs) - set(self.input_of)):
			self.fail('output %s has no clamp' % port)
		for port in sorted(set(self.inputs) - set(self.input_of.values())):
			self.fail('input %s goes to no output' % port)


def check_block(path, text, block, gated):
	"""(per-hart nets behind the clamps {signal: bits per hart}, NHARTS, failures) of a file's instance of the block.
	text is the source without comments and gated the (label, hart, associations) of its gated tiles."""
	failures = []

	def fail(what):
		failures.append('%s: %s' % (path, what))

	found = list(_BLOCK_INST.finditer(text))
	if not found:
		return {}, 0, failures
	if len(found) > 1:
		fail('more than one %s instance' % BLOCK)
	env = dict((name.lower(), int(value)) for name, value in _COUNT.findall(text))
	env['sh_aw'] = _ODD_WIDTH
	try:
		generics, ports, end = port_map(text, found[0].end())
		generics = dict(generics)
		nharts = evaluate(generics.get('nharts', ''), env)
		if evaluate(generics.get('sh_aw', ''), env) != _ODD_WIDTH:
			raise ValueError('SH_AW => ' + generics['sh_aw'])
	except ValueError as e:
		fail('cannot follow the %s instance: %s' % (BLOCK, e))
		return {}, 0, failures

	def declared(name):
		m = re.search(r'^[ \t]*signal\s+' + name + r'\s*:\s*(std_logic_vector\s*\([^;:]*\))\s*;', text, re.I | re.M)
		try:
			return bits(_VECTOR.match(norm(m.group(1))).group(1), env) if m else None
		except ValueError:
			return None

	def whole(width):
		return nharts * width - 1, width

	raw, connected, fields = {}, set(), {}
	for formal, actual in ports:
		m = re.match(r'^(\w+)\s*(\(.*\))?$', formal)
		port, part = m.group(1), m.group(2)
		width = 1 if port == 'iso_en' else block.inputs.get(port) or block.outputs.get(port)
		am = re.match(r'^(\w+)\s*(\(.*\))?$', actual)
		if not width or not am or (part and port not in block.outputs):
			fail('%s: cannot follow %s => %s' % (BLOCK, formal, actual))
			continue
		name, rng = am.groups()
		try:
			if part:
				# One hart of an output: the signal has the number of that hart
				hi, lo = bits(part, env)
				hart = lo // width
				if (hi, lo) != ((hart + 1) * width - 1, hart * width) or not 1 <= hart < nharts:
					fail('%s: %s is not the field of one hart' % (BLOCK, formal))
				elif rng or not name.endswith('_%d' % hart):
					fail('%s: %s is hart %d but goes to %s' % (BLOCK, formal, hart, actual))
				else:
					fields.setdefault(port, []).append(hart)
				continue
			if (bits(rng, env) if rng else declared(name)) != whole(width):
				fail('%s: %s => %s does not keep every hart at its own bits' % (BLOCK, formal, actual))
				continue
		except ValueError:
			fail('%s: cannot follow %s => %s' % (BLOCK, formal, actual))
			continue
		if port == 'iso_en':
			if name != 'pd_iso_en':
				fail('%s: iso_en => %s, expected pd_iso_en' % (BLOCK, actual))
				continue
		elif port in block.inputs:
			if rng or name in raw:
				fail('%s: %s => %s, expected a vector of its own' % (BLOCK, formal, actual))
				continue
			raw[name] = width
		if port in connected:
			fail('%s: %s is connected twice' % (BLOCK, port))
		connected.add(port)
	for port, harts in fields.items():
		if sorted(harts) == list(range(1, nharts)) and port not in connected:
			connected.add(port)
		else:
			fail('%s: output %s covers harts %s' % (BLOCK, port, sorted(harts)))
	if 'iso_en' not in connected:
		fail('%s: iso_en is not connected to pd_iso_en' % BLOCK)
	for out, inp in sorted(block.input_of.items()):
		if (out in connected) != (inp in connected):
			fail('%s: only one of input %s and output %s is connected' % (BLOCK, inp, out))

	# Everything that may name an unclamped vector is taken out; what is left is always-on logic
	rest = text[:found[0].start()] + text[end:]
	uses = [a for f, a in ports if re.match(r'\w+', f).group() not in block.inputs]
	for name in raw:
		rest = re.sub(r'(?im)^[ \t]*signal\s+' + name + r'\s*:[^;]*;', '', rest, count=1)
	for label, hart, assoc in gated:
		m = re.search(r'\b' + label + r'\s*:\s*entity\s+work\.' + ENTITY + r'\b', rest, re.I)
		_, tile, tile_end = port_map(rest, m.end())
		uses += [a for f, a in tile if f not in assoc]
		rest = rest[:m.start()] + rest[tile_end:]
	for name in sorted(raw):
		if re.search(r'\b' + name + r'\b', rest + '\n' + '\n'.join(uses), re.I):
			fail('%s carries unclamped tile outputs and is used outside the tiles and %s' % (name, BLOCK))
	return raw, nharts, failures


def through_block(actual, h, raw, nharts):
	"""True if actual is exactly the bits of hart h in a vector that the block clamps."""
	m = re.match(r'^(\w+)\s*(\(.*\))$', actual.lower())
	if not m or m.group(1) not in raw or not 1 <= h < nharts:
		return False
	width = raw[m.group(1)]
	try:
		return bits(m.group(2), {'sh_aw': _ODD_WIDTH}) == ((h + 1) * width - 1, h * width)
	except ValueError:
		return False


def find_block(files):
	"""The source of the clamp block: from the audited list, else the one beside this script's directory."""
	listed = [f for f in files if os.path.basename(f) == BLOCK + '.vhd']
	return listed[0] if listed else os.path.join(os.path.dirname(os.path.realpath(__file__)), '..', BLOCK + '.vhd')


def audit(files, entity_path, allow):
	set_entity(entity_path)
	outs = entity_outputs(entity_path)
	unconnected_ok = allow.get('unconnected_outputs', {})
	always_on_ok = allow.get('always_on_instances', {})
	wrapper_ok = allow.get('wrapper_instances', {})
	aon_ok = {p: e for p, e in allow.get('always_on_outputs', {}).items()
	          if ENTITY in e.get('entities', [])}
	used_aon = set()
	failures, checked, skipped_tb = [], 0, 0
	seen_always_on, seen_wrapper, used_unconnected = set(), set(), set()
	block = None

	for path in files:
		src = open(path, encoding='utf-8').read()
		if not _INST.search(src):
			continue
		if _TB_PATH.search(path):
			skipped_tb += 1
			continue
		table, bad = clamps(path, src)
		failures += bad
		tiles = instances(path, src)
		raw, nharts = {}, 0
		text = strip_comments(src)
		if re.search(r'\b' + BLOCK + r'\b', text, re.I):
			if block is None:
				source = find_block(files)
				if not os.path.exists(source):
					raise SystemExit('iso_clamp_audit: no source of ' + BLOCK + ' at ' + source)
				block = BlockSource(source)
				failures += block.failures
			formals = set(p.lower() for p in outs)
			gated = [(label, a['pd_iso_en'], set(f for f in a if f in formals)) for label, _, a in tiles
			         if _ISO_ACTUAL.match(a.get('pd_iso_en') or '')]
			raw, nharts, bad = check_block(path, text, block, gated)
			failures += bad
		for label, line, assoc in tiles:
			key = path + '::' + label
			iso = assoc.get('pd_iso_en')
			if iso is None:
				failures.append('%s:%d: instance %s leaves pd_iso_en unassociated; an '
				                'always-on tile must strap it \'0\' explicitly'
				                % (path, line, label))
				continue
			if iso == "'0'":
				seen_always_on.add(key)
				if key not in always_on_ok:
					failures.append('%s:%d: instance %s straps pd_iso_en to \'0\' (never '
					                'gates) but is not in the allowlist\'s '
					                'always_on_instances; add it with a reason, or the '
					                'tile\'s outputs are exempted from clamping by accident'
					                % (path, line, label))
				continue
			if _BARE_ID.match(iso):
				seen_wrapper.add(key)
				if key not in wrapper_ok:
					failures.append('%s:%d: instance %s passes pd_iso_en straight through '
					                'as %s but is not in the allowlist\'s '
					                'wrapper_instances; a wrapper moves the isolation '
					                'boundary to its parent and that has to be written down'
					                % (path, line, label, iso))
				continue
			im = _ISO_ACTUAL.match(iso)
			if not im:
				failures.append('%s:%d: instance %s has an unrecognised pd_iso_en actual '
				                '%s; expected \'0\' or pd_iso_en(h)'
				                % (path, line, label, iso))
				continue
			h = int(im.group(1))
			for port in outs:
				checked += 1
				actual = assoc.get(port.lower())
				if actual is None or actual.lower() == 'open':
					entry = unconnected_ok.get(port)
					scope = entry.get('files', []) if isinstance(entry, dict) else None
					if scope is None or not ('*' in scope or path in scope):
						failures.append('%s:%d: instance %s leaves gated output %s '
						                'unconnected, and the allowlist\'s '
						                'unconnected_outputs does not exempt it for this '
						                'file' % (path, line, label, port))
					else:
						used_unconnected.add((port, path))
					continue
				clamped = actual in table.get(h, ()) or through_block(actual, h, raw, nharts)
				if not clamped and port in aon_ok:
					used_aon.add(port)
					continue
				if not clamped:
					failures.append('%s:%d: instance %s output %s => %s crosses from the '
					                'gated domain to the always-on side with NO isolation '
					                'clamp (no "%s when pd_iso_en(%d) = \'0\' else <zero>" '
					                'assignment in this file, and not the bits of hart %d in a '
					                'vector that goes to %s)'
					                % (path, line, label, port, actual, actual, h, h, BLOCK))

	for port in sorted(aon_ok):
		if port not in used_aon:
			failures.append('allowlist: always_on_outputs[%s] exempts it for %s, but no %s instance '
			                'leaves it unclamped; a stale exemption is a hole' % (port, ENTITY, ENTITY))
	for port, entry in sorted(unconnected_ok.items()):
		if _entity_of(entry) != ENTITY:
			continue
		scope = entry.get('files', []) if isinstance(entry, dict) else []
		for f in scope:
			if f != '*' and (port, f) not in used_unconnected:
				failures.append('allowlist: unconnected_outputs[%s] exempts %s, but no '
				                'gated hart_tile instance there leaves %s unconnected; a '
				                'stale exemption is a hole' % (port, f, port))

	for key in sorted(always_on_ok):
		if ENTITY != 'hart_tile':
			break
		if key not in seen_always_on:
			failures.append('allowlist: always_on_instances has %s, but no such '
			                'hart_tile instance straps pd_iso_en to \'0\'; a stale '
			                'allowlist entry is a hole' % key)
	for key in sorted(wrapper_ok):
		if ENTITY != 'hart_tile':
			break
		if key not in seen_wrapper:
			failures.append('allowlist: wrapper_instances has %s, but no such hart_tile '
			                'instance passes pd_iso_en through; a stale allowlist entry '
			                'is a hole' % key)
	return failures, checked, skipped_tb


def main(argv=None):
	ap = argparse.ArgumentParser()
	ap.add_argument('--files-from', required=True)
	ap.add_argument('--entity', required=True)
	ap.add_argument('--allowlist', required=True)
	args = ap.parse_args(argv)

	root = os.environ.get('BUILD_WORKSPACE_DIRECTORY', '')
	resolve = (lambda p: p if os.path.exists(p) or not root
	           else os.path.join(root, p))

	with open(args.files_from, encoding='utf-8') as fh:
		files = [resolve(l.strip()) for l in fh if l.strip().endswith(('.vhd', '.vhdl'))]
	allow = json.load(open(resolve(args.allowlist), encoding='utf-8'))

	failures, checked, skipped_tb = audit(files, resolve(args.entity), allow)
	if failures:
		print('ISOLATION CLAMP AUDIT FAILED (%d)' % len(failures))
		for f in failures:
			print('  ' + f)
		print('\nEvery output of a gated hart_tile instance must be clamped by '
		      'pd_iso_en(h) on the always-on side, or declared unconnected with a '
		      'reason in ' + args.allowlist + '.')
		return 1
	print('isolation clamp audit OK: %d gated hart_tile output crossings checked, '
	      '%d testbench file(s) skipped' % (checked, skipped_tb))
	return 0


if __name__ == '__main__':
	sys.exit(main())
