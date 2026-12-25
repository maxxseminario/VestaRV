# VestaRV: labels of the ports in MCU.vhd.
# labelPorts() adds a table of the pins to the entity, and marks each port of the entity and of every
# instance as input or output. Directions come from the entities in hdl/common. Python 3.6 compatible.

import glob
import os
import re

HDL = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', '..', 'hdl', 'common')
SOURCES = ['*.vhd', 'periph/*.vhd', 'commune/*.vhd', 'sim/*.vhd']

# The memory macros have no source here; all their ports but Q are inputs
MEMORIES = ['rom2k_hvt_pg', 'sram1p16k_hvt_pg', 'sram1p8k_hvt_pg']

# Directions of the pin functions; a function that is not listed has both
PIN_INPUTS = ['LFXT', 'HFXT', 'NFC_CLK', 'NFC_RX', 'NFC_FIELD', 'RX0', 'RX1', 'T0CAP0', 'T0CAP1', 'T1CAP0', 'T1CAP1']
PIN_OUTPUTS = ['TRAP', 'TX0', 'TX1', 'PWM0', 'PWM1', 'T0CMP0', 'T0CMP1', 'T1CMP0', 'T1CMP1',
	'QSPI_SCK', 'QSPI_CS', 'NFC_TXMOD', 'NFC_TX_EN', 'NFC_AFE_EN']

# (entity port, meaning)
TOP_PORTS = [
	(r'(resetn|prt\d)_in', 'level of the pad'),
	(r'(resetn|prt\d)_out', 'level to drive'),
	(r'(resetn|prt\d)_dir', 'pad direction'),
	(r'(resetn|prt\d)_ren', 'pull resistor'),
	(r'tck', 'test clock'),
	(r'tms', 'test mode'),
	(r'tdi', 'test data'),
	(r'tdo', 'test data'),
	(r'trstn', 'test reset, active low'),
]

# (port of a block, meaning) in the data bus groups
BUS_PORTS = [
	(r'clk_?mem|mabmmrclk|sramclk_in', 'bus clock'),
	(r'en|en_?mem(periph)?|mabmmrcen|sramcen_in|s_en', 'select'),
	(r'((sh|m|s)_)?wen?|s_we_gated|mabmmrwen|sram(g)?wen_in', 'write enable'),
	(r'((sh|m|s)_)?addr|addr_periph|mabpart|mabmmra|srama_in', 'address'),
	(r'((sh|m|s)_)?wdata|write_data|mabmmrd|sramd_in', 'write data'),
	(r'((sh|m|s)_)?rdata(_out)?|read_data|mabmmrq|sramq_in', 'read data'),
	(r'((sh|m)_)?req', 'request'),
	(r'((sh|m)_)?gnt', 'grant'),
	(r'((sh|m)_)?done', 'access done'),
	(r'((sh)_)?lock', 'keep the grant'),
	(r's?_?master', 'master of the access'),
	(r's_stall', 'wait'),
]

# Pads that the power control also reads
POWER_PINS = {'pgood_pad': 'power good', 'strap_pad': 'power good strap'}

# (port of a memory macro, meaning)
MEMORY_PORTS = [
	(r'q', 'read data'),
	(r'clk', 'clock'),
	(r'cen', 'select'),
	(r'g?wen', 'write enable'),
	(r'a', 'address'),
	(r'd', 'write data'),
	(r'ema', 'access time setting'),
	(r'retn', 'retention, active low'),
	(r'pgen', 'power off'),
]

# (block, port, group), first match first; the groups with BUS in front get the meanings above
GROUPS = [
	('pin_functions', r'pad_in', 'Pads'),
	('pin_functions', r'gpio_\w+', 'GPIO registers'),
	('pin_functions', r'pin_\w+', 'Peripherals'),
	('pin_functions', r'af_\w+', 'Functions of each pin'),
	('tile_isolation', r'iso_en', 'Power control'),
	('tile_isolation', r'tile_\w+', 'From the harts'),
	('tile_isolation', r'\w+', 'To the always-on logic'),
	('mp_arbiter', r's_\w+', 'BUS Shared data bus'),
	('mp_arbiter', r'(?!clk|resetn)\w+', 'BUS Bus masters'),
	('resv_unit', r's_\w+', 'BUS Shared data bus'),
	('resv_unit', r'(?!clk|resetn)\w+', 'Load-reserved and store-conditional'),
	('npu', r'mabmmr\w+', 'BUS Data bus'),
	('npu', r'sram\w+_in', 'BUS Data bus to the NPU memory'),
	('npu', r'npusram\w+', 'NPU memory'),
	('npu', r'npuactive', 'Status'),
	('system', r'pgen_mem', 'Memory power gating'),
	('system', r'\w+_dco\d_out|dco\d_bias', 'Oscillators'),
	('system', r'(s?mclk|clk_\w+)_out', 'Clock outputs'),
	('system', r'(clk_\w+|resetn)_\w+', 'Clock and reset'),
	('pinmux', r'pmx_\w+', 'Pads'),
	('pinmux', r'slot_\w+|pmxsel_out', 'Functions of each pin'),
	('spi', r'en_mem_flash|clk_mem_flash|mab|rdata_flash|disable_clk_cpu', 'Code from flash'),
	('spi', r'cs_flash_\w+', 'Flash select'),
	('i2ctarget', r'sda_\w+', 'Pin SDA0'),
	('i2ctarget', r'scl_\w+', 'Pin SCL0'),
	('', r'flash_\w+', 'Code from flash'),
	('oscillatorcurrentstarved', r'\w+', 'Oscillators'),
	('', r't(ck|ms|di|do|rstn)', 'JTAG pins'),
	('', r'prt_\w+|pgood_pad|strap_pad', 'Pads'),
	('', r'px\w+_out', 'GPIO registers'),
	('', r'alt_func_\w+', 'Functions of each pin'),
	('', r'clk|s?mclk|clk_[lh]fxt|resetn', 'Clock and reset'),
	('', r'irq\w*|msip\w*|mtip\w*|meip\w*|wdt_\w+|thinkdoneirq', 'Interrupts'),
	('', r'(evt|task|trig)_\w+|ev_in|gpio0_evin|ch_busy', 'Events and tasks'),
	('', r'clk_req|tim\d_clk_req', 'Clock requests'),
	('', r'(sh|m)_\w+', 'BUS Data bus, as a master'),
	('', r'dmi_\w+', 'Requests to the debug module'),
	('', r'dbg_\w+|hart_unavail', 'Debug'),
	('', r'tcm_\w+', 'Tightly coupled memory'),
	('', r'pd_\w+|pgood_\w+|field_detect', 'Power control'),
	('', r'sleep|hart_id', 'Hart control'),
	('', r'trap_flag|a0', 'Status'),
	('', r'ro_\w+', 'Ring oscillators'),
	('', r'clk_?mem|en|en_?mem(periph)?|wen?|addr(_periph)?|mabpart|w(rite_)?data|r(ead_)?data(_out)?|master',
		'BUS Data bus'),
]
MIN_PORTS_WITH_GROUPS = 9


def readEntities():
	'''{entity: {port: direction}} of hdl/common, all names in lower case.'''
	memory = dict((port, 'in') for port in ('clk', 'cen', 'wen', 'a', 'd', 'ema', 'gwen', 'retn', 'pgen'))
	memory['q'] = 'out'
	entities = dict((name, memory) for name in MEMORIES)
	for pattern in SOURCES:
		for path in sorted(glob.glob(os.path.join(HDL, pattern))):
			with open(path, 'r', encoding='latin-1') as f:
				text = re.sub(r'--.*', '', f.read())
			for name, body in re.findall(r'^\s*entity\s+(\w+)\s+is(.*?)^\s*end\b', text, re.I | re.M | re.S):
				ports = {}
				start = re.search(r'\bport\s*\(', body, re.I)
				for names, direction in re.findall(r'(\w+(?:\s*,\s*\w+)*)\s*:\s*(inout|in|out)\b',
						body[start.end():] if start else '', re.I):
					for port in names.split(','):
						ports[port.strip().lower()] = direction.lower()
				entities[name.lower()] = ports
	return entities


def meaning(port, table):
	return next((text for pattern, text in table if re.match('(' + pattern + ')$', port, re.I)), None)


def groupOf(entity, port, actual):
	pin = re.search(r'\bFN_(\w+)\)', actual) or \
		re.match(r'((?:rx|sda|scl|miso|qspi_io)\d|miso_flash)_(?:in|dir)\b', actual)
	if pin and port != 'trap_flag':
		return 'Pin ' + pin.group(1).upper().replace('MISO_FLASH', 'MISO0')
	for block, pattern, title in GROUPS:
		if block in ('', entity) and re.match('(' + pattern + ')$', port):
			return title
	return 'Other signals'


def labelMap(entity, ports, lines):
	'''The associations of one port map with their directions and groups.'''
	rows = []
	for line in lines:
		m = re.match(r'\s*(\w+)(?:\(.*?\))?\s*=>\s*(.*)', line)
		if not m:
			if line.strip():
				raise Exception('port_labels: cannot read "' + line.strip() + '" of ' + entity)
			continue
		port = m.group(1).lower()
		if port not in ports:
			raise Exception('port_labels: ' + entity + ' has no port ' + port)
		rows.append((groupOf(entity, port, m.group(2)), port, line.rstrip()))

	# Pins with a single port share one heading
	single = [r[0].startswith('Pin ') and r[0] not in [x[0] for x in rows[max(n - 1, 0):n] + rows[n + 1:n + 2]]
		for n, r in enumerate(rows)]
	rows = [('Pins' if single[n] and (single[n - 1:n] == [True] or single[n + 1:n + 2] == [True]) else r[0],) + r[1:]
		for n, r in enumerate(rows)]

	width = max(len(r[2]) for r in rows)
	memory = entity in MEMORIES
	grouped = len(rows) >= MIN_PORTS_WITH_GROUPS and not memory
	out, last = [], None
	for title, port, line in rows:
		if grouped and title != last:
			if last is not None:
				out.append('')
			out.append(line[:len(line) - len(line.lstrip())] + '-- ' + title.replace('BUS ', ''))
		last = title
		text = meaning(port, MEMORY_PORTS if memory else BUS_PORTS if title.startswith('BUS ') else [])
		out.append(line.ljust(width) + '  -- ' + ports[port] + (', ' + text if text else ''))
	return out


def direction(name):
	return 'in' if name in PIN_INPUTS else 'out' if name in PIN_OUTPUTS else 'in/out'


def pinTable(pins, port, extra):
	'''One comment line for each pin of a port: its primary function, then what else it can be.
	extra has the inputs that need no selection, by (port, bit).'''
	out = ['Pin  Primary function     Other functions']
	for bit in range(8):
		names = [pins.rows[(port, af)][bit] for af in range(8)]
		names = [n for n in names if n not in ('NONE', 'PULL')] if names[0] != 'NONE' else \
			[None] + [n for n in names if n not in ('NONE', 'PULL')]
		first = '%s (%s)' % (names[0], direction(names[0])) if names[0] else 'none'
		others = []
		if (port, bit) in extra:
			others.append('in: ' + extra[(port, bit)])
		for kind in ('in', 'out', 'in/out'):
			found = sorted(set(n for n in names[1:] if n and n != names[0] and direction(n) == kind))
			if found:
				others.append(kind + ': ' + ', '.join(found))
		out.append(('%d    %-19s  %s' % (bit, first, '; '.join(others))).rstrip())
	return out


def labelPorts(text, pins):
	'''text with the pin tables and the direction of every port; the code does not change.'''
	entities = readEntities()
	powerPins = dict(((int(port), int(bit)), POWER_PINS[pad]) for pad, port, bit in
		re.findall(r'\b(pgood_pad|strap_pad)\s*=>\s*prt(\d)_in\((\d)\)', text))
	lines = text.split('\n')
	out, n, inEntity, entity = [], 0, False, None
	while n < len(lines):
		line = lines[n]
		n += 1
		if re.match(r'entity MCU is', line):
			inEntity = True
		elif re.match(r'end entity', line):
			inEntity = False
		if inEntity:
			m = re.match(r'(\s*)-- GPIO port (\d) pads', line)
			if m:
				out.append(line)
				out += [m.group(1) + '-- ' + row for row in pinTable(pins, int(m.group(2)), powerPins)]
				continue
			m = re.match(r'\s*(\w+)\s*:\s*(in|out)\b', line)
			use = m and meaning(m.group(1), TOP_PORTS)
			out.append('%-64s-- %sput: %s' % (line, m.group(2).capitalize(), use) if use else line)
			continue

		m = re.match(r'\s*\w+\s*:\s*entity\s+work\.(\w+)', line)
		if m:
			entity = m.group(1).lower()
		out.append(line)
		if entity and re.match(r'\s*port map\b', line):
			if '(' not in line:
				out.append(lines[n])
				n += 1
			body = []
			while lines[n].strip() not in (');', ')'):
				body.append(lines[n])
				n += 1
			# A block of an overlay is not in hdl/common and stays as it is
			out += labelMap(entity, entities[entity], body) if entity in entities else body
			entity = None
	return '\n'.join(out)
