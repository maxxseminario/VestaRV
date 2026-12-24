# VestaRV: list layout of the generated VHDL.
# onePerLine() puts every item of a port map, generic map, aggregate or longer sensitivity list,
# and every assignment, on its own line, and aligns the => of each list. It changes white space
# only. oneNamePerLine() gives every name of "signal a, b : t;" its own declaration. Run it last:
# it aligns the colons between two comments. Python 3.6 compatible.

import re

_OPEN = re.compile(r'(\bmap|\bprocess|<=|:=)[ \n]*\(')
_TOKEN = re.compile(r'"[^"\n]*"|\'.\'|[(),]')
_NAMED = re.compile(r'([^(]*?(?:\([^()]*\))?[^(]*?)\s*=>\s*(.*)')
_ASSOC = re.compile(r'(( *(?!when\b)[^\s|=<:"-][^=<:"]*?) *)=> *(.*)$')
_NAMES = re.compile(r'^( *)((?:signal |variable |constant )?)(\w+(?:,\s*\w+)+) *: *(?!=)(.*)$', re.M)
_DECL = re.compile(r'\0?( *(signal |variable |constant |)\w+) *: *(?!=)(.*)$')
_SHARED = re.compile(r'^( *)(\S+ <= [^;\n]*;(?: +\S+ <= [^;\n]*;)+)$', re.M)


def _split(text, pos):
	'''The items of the list whose "(" ends at pos, and the offset of its ")".'''
	items, start, depth = [], pos, 0
	for m in _TOKEN.finditer(text, pos):
		c = m.group()
		if c == '(':
			depth += 1
		elif c == ')' and depth:
			depth -= 1
		elif c in ',)' and depth == 0:
			items.append(text[start:m.start()])
			start = m.end()
			if c == ')':
				return items, m.start()
	raise Exception('vhdl_lists: unbalanced list at ' + repr(text[pos:pos + 40]))


def _align(text):
	'''One column for the => of each run of associations; a blank or comment line ends a run.'''
	lines, runs = text.split('\n'), {}
	for n, line in enumerate(lines + ['']):
		indent = len(line) - len(line.lstrip())
		m = None if '/*' in line else _ASSOC.match(line)
		if m and m.group(1).count('(') != m.group(1).count(')'):
			m = None
		for i in [i for i in runs if i > indent or (i == indent and not m)]:
			run = runs.pop(i)
			width = max(len(r.group(2)) for _, r in run)
			new = [(k, r.group(2).ljust(width) + ' => ' + r.group(3)) for k, r in run]
			if len(set(len(r.group(1)) for _, r in run)) > 1 and max(len(x) for _, x in new) <= 120:
				for k, x in new:
					lines[k] = x
		if m:
			runs.setdefault(indent, []).append((n, m))
	return '\n'.join(lines)


def onePerLine(text):
	'''Lay out the lists of text, then its lines that hold several assignments.'''
	out, pos = [], 0
	for m in _OPEN.finditer(text):
		lineStart = text.rfind('\n', 0, m.start()) + 1
		if m.start() < pos or '--' in text[lineStart:m.start()]:
			continue
		raw, end = _split(text, m.end())
		sens = m.group(1) == 'process'
		isList = m.group(1) in ('map', 'process') or text[end + 1] == ';'
		done = all(i.lstrip(' ').startswith('\n') for i in raw) and (sens or '\n' in raw[-1].lstrip())
		if not isList or done or len(raw) < (3 if sens else 2) or '--' in text[m.end():end]:
			continue
		indent = re.match(r'\s*', text[lineStart:]).group().expandtabs(4)
		items = [re.sub(r'\s*\n\s*', ' ', i.strip()) for i in raw]
		named = [_NAMED.match(i) for i in items]
		width = max(len(n.group(1)) if n else 0 for n in named)
		items = [n.group(1).ljust(width) + ' => ' + n.group(2) if n else i for n, i in zip(named, items)]
		out += [text[pos:m.end()], ','.join('\n' + indent + '    ' + i for i in items), '' if sens else '\n' + indent]
		pos = end
	text = ''.join(out) + text[pos:]
	text = _SHARED.sub(lambda m: '\n'.join(m.group(1) + s.strip() + ';' for s in m.group(2).split(';')[:-1]), text)
	return _align(text)


def _splitNames(m):
	'''One marked line for each name of a name list.'''
	indent, kind, names, rest = m.groups()
	depth = [rest.count('(', 0, n) - rest.count(')', 0, n) for n in range(len(rest) + 1)]
	end = depth.index(-1) - 1 if -1 in depth else rest.rindex(';')
	names = re.split(r',\s*', names)
	ends = [rest[:end] + ';'] * (len(names) - 1) + [rest]
	return '\n'.join('\0' + indent + kind + n + ' : ' + e for n, e in zip(names, ends))


def oneNamePerLine(text):
	'''One declaration for each name; aligns the colons of the neighbouring declarations.'''
	out, run = [], []
	for line in _NAMES.sub(_splitNames, text).split('\n') + [None]:
		m = _DECL.match(line) if line else None
		key = m and (len(line.lstrip('\0')) - len(line.lstrip('\0 ')), m.group(2))
		if run and key != run[0][0]:
			width = max(len(d.group(1)) for _, d in run)
			if any(d.group().startswith('\0') for _, d in run):
				out += [d.group(1).ljust(width) + ' : ' + d.group(3) for _, d in run]
			else:
				out += [d.group() for _, d in run]
			run = []
		if m:
			run.append((key, m))
		elif line is not None:
			out.append(line)
	return '\n'.join(out)
