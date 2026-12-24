# VestaRV: emitter of mcu_types.vhd and pin_functions.vhd.
# The pin table comes from the GPIO pins and alternate functions that generate.py describes.
# mcu_vhd.py uses signalNames() to write the pins of each instance in MCU.vhd. Python 3.6 compatible.

import re

NUM_PORTS = 6

# Function name of the description: (literal, net name in the templates)
FUNCTIONS = {
	'T0CMP0': ('T0CMP0', 't0_cmp0'), 'T0CMP1': ('T0CMP1', 't0_cmp1'),
	'T1CMP0': ('T1CMP0', 't1_cmp0'), 'T1CMP1': ('T1CMP1', 't1_cmp1'),
	'TRAP': ('TRAP', 'trap'), 'TX0': ('TX0', 'tx0'), 'TX1': ('TX1', 'tx1'),
	'PWM0': ('PWM0', 'pwm0'), 'PWM1': ('PWM1', 'pwm1'),
	'QSPI_SCK': ('QSPI_SCK', 'qspi_sck'), 'QSPI_CS': ('QSPI_CS', 'qspi_cs'),
	'NFC_RF_TXMOD': ('NFC_TXMOD', 'nfc0_rf_txmod'), 'NFC_RF_TX_EN': ('NFC_TX_EN', 'nfc0_rf_tx_en'),
	'NFC_AFE_EN': ('NFC_AFE_EN', 'nfc0_afe_en'),
	'LFXT': ('LFXT', 'lfxt'), 'HFXT': ('HFXT', 'hfxt'),
	'NFC_RF_CLK': ('NFC_CLK', 'nfc0_rf_clk'), 'NFC_RF_RX': ('NFC_RX', 'nfc0_rf_rx'),
	'NFC_FIELD_DETECT': ('NFC_FIELD', 'nfc0_field_detect'),
	'QSPI_IO0': ('QSPI_IO0', 'qspi_io0'), 'QSPI_IO1': ('QSPI_IO1', 'qspi_io1'),
	'QSPI_IO2': ('QSPI_IO2', 'qspi_io2'), 'QSPI_IO3': ('QSPI_IO3', 'qspi_io3'),
	'I3C_SDA': ('I3C_SDA', 'i3c0_sda'), 'I3C_SCL': ('I3C_SCL', 'i3c0_scl'),
	'OW_DQ': ('OW_DQ', 'ow0_dq'), 'CS_FLASH': ('CS0', 'cs_flash'), 'CS1': ('CS1', 'cs1'),
	'RX0': ('RX0', 'rx0'), 'RX1': ('RX1', 'rx1'),
	'SCK0': ('SCK0', 'sck_flash'), 'MOSI0': ('MOSI0', 'mosi_flash'), 'MISO0': ('MISO0', 'miso_flash'),
	'SCK1': ('SCK1', 'sck1'), 'MOSI1': ('MOSI1', 'mosi1'), 'MISO1': ('MISO1', 'miso1'),
	'T0CAP0': ('T0CAP0', 't0_cap0'), 'T0CAP1': ('T0CAP1', 't0_cap1'),
	'T1CAP0': ('T1CAP0', 't1_cap0'), 'T1CAP1': ('T1CAP1', 't1_cap1'),
	'SDA0': ('SDA0', 'sda0'), 'SCL0': ('SCL0', 'scl0'), 'SDA1': ('SDA1', 'sda1'), 'SCL1': ('SCL1', 'scl1'),
}

# The order of pin_function_t: (title, literals). The first two groups have no input, and only the
# first and the last group read the pull resistor setting of their pin.
GROUPS = [
	('Timer compare outputs', ['T0CMP0', 'T0CMP1', 'T1CMP0', 'T1CMP1']),
	('No function, the GPIO registers, and an input that keeps the pull resistor of the GPIO',
		['NONE', 'GPIO', 'PULL']),
	('Outputs', ['TRAP', 'TX0', 'TX1', 'PWM0', 'PWM1', 'QSPI_SCK', 'QSPI_CS',
		'NFC_TXMOD', 'NFC_TX_EN', 'NFC_AFE_EN']),
	('Inputs, and pins with both directions', ['LFXT', 'HFXT', 'NFC_CLK', 'NFC_RX', 'NFC_FIELD',
		'QSPI_IO0', 'QSPI_IO1', 'QSPI_IO2', 'QSPI_IO3', 'I3C_SDA', 'I3C_SCL', 'OW_DQ', 'CS0', 'CS1', 'RX0', 'RX1']),
	('Pins whose peripheral also reads the pull resistor setting', ['SCK0', 'MOSI0', 'MISO0',
		'SCK1', 'MOSI1', 'MISO1', 'T0CAP0', 'T0CAP1', 'T1CAP0', 'T1CAP1', 'SDA0', 'SCL0', 'SDA1', 'SCL1']),
]
NUM_WITHOUT_INPUT = 3	# groups
WITH_PULL = (0, 4)	# groups

# Where a pin gets its level, direction and pull resistor, for functions that do not take all
# three from their peripheral. FIRST is the GPIO register on the primary function and LOW elsewhere.
OUT_FROM = [
	('GPIO', ['GPIO', 'CS1']),
	('FIRST', ['T0CAP0', 'T1CAP0']),
	('LOW', ['NONE', 'PULL', 'NFC_CLK', 'NFC_RX', 'NFC_FIELD', 'T0CAP1', 'T1CAP1']),
	('HIGH', ['LFXT', 'HFXT']),
]
DIR_FROM = [
	('GPIO', ['GPIO', 'CS1']),
	('LOW', ['NONE', 'PULL', 'LFXT', 'HFXT', 'NFC_CLK', 'NFC_RX', 'NFC_FIELD']),
	('HIGH', ['TRAP', 'PWM0', 'PWM1', 'NFC_TXMOD', 'NFC_TX_EN', 'NFC_AFE_EN']),
]
REN_FROM = [
	('GPIO', ['GPIO', 'PULL', 'TRAP', 'QSPI_SCK', 'QSPI_CS', 'NFC_TXMOD', 'NFC_TX_EN', 'NFC_AFE_EN',
		'NFC_CLK', 'NFC_RX', 'NFC_FIELD', 'QSPI_IO0', 'QSPI_IO1', 'QSPI_IO2', 'QSPI_IO3',
		'I3C_SDA', 'I3C_SCL', 'OW_DQ', 'CS1']),
	('LOW', ['NONE', 'PWM0', 'PWM1']),
	('HIGH', ['LFXT', 'HFXT']),
]

# Ports that feed the input of a function, first match first; the last one needs no selection.
# A function that is not listed reads its only pin.
INPUT_PORTS = {
	'RX0': [4, 3, 2], 'RX1': [3, 2], 'MISO1': [4, 2], 'SCK1': [2], 'MOSI1': [2],
	'T0CMP0': [2, 4, 3], 'T0CMP1': [2, 4, 3], 'T1CMP0': [2, 4, 3], 'T1CMP1': [2, 4, 3],
	'T0CAP0': [4, 3], 'T0CAP1': [4, 3], 'T1CAP0': [4, 3], 'T1CAP1': [4, 3],
	'SDA0': [3, 2, 4], 'SCL0': [3, 2, 4], 'SDA1': [2, 3, 4], 'SCL1': [2, 3, 4],
}

# Level of an input while its pin does not select the function
IDLE_LEVEL = {'NFC_CLK': '0', 'NFC_RX': '1', 'NFC_FIELD': '0', 'QSPI_IO0': '0', 'QSPI_IO1': '0',
	'QSPI_IO2': '0', 'QSPI_IO3': '0', 'I3C_SDA': '1', 'I3C_SCL': '1', 'OW_DQ': '1'}


class PinFunctions():
	'''The pins of one configuration.'''

	def __init__(self, emitter):
		self.emitter = emitter
		self.rows = {}	# (port, alternate function): literals of pins 0 to 7
		for port in range(1, NUM_PORTS + 1):
			pins = dict((p.BitNumber, p) for p in emitter.periph('GPIO' + str(port - 1)).Pins)
			for af in range(8):
				self.rows[(port, af)] = [self.function(port, pins[bit], af) for bit in range(8)]
		used = set(f for row in self.rows.values() for f in row)
		self.groups = [(title, [f for f in names if f in used]) for title, names in GROUPS]
		self.functions = [f for _, names in self.groups for f in names]

	def function(self, port, pin, af):
		'''The literal that pin has for alternate function af; 0 is the primary function.'''
		e, bit = self.emitter, pin.BitNumber
		names = [pin.FuncName] if af == 0 else [a.Name for a in pin.AltFuncs if a.Index == af]
		if names and names[0] in FUNCTIONS:
			return FUNCTIONS[names[0]][0]
		if af and names:
			raise Exception('pin_functions_vhd: no pin function named ' + names[0])
		if af == 0:
			if port > 4 or (port, bit) in ((1, 7), (2, 0)):
				return 'GPIO'
			return 'T1CAP0' if (port, bit) == (3, 6) else 'NONE'
		if af == 1 and ((port == 5 and (e.qspi or e.i3c)) or (port == 6 and e.nfc)):
			return 'PULL'
		return 'NONE'

	def withInput(self):
		return [f for _, names in self.groups[NUM_WITHOUT_INPUT:] for f in names if self.present(f)]

	def withPull(self):
		return [f for n in WITH_PULL for f in self.groups[n][1] if self.present(f)]

	def present(self, name):
		'''False for the TIMER1 capture pin that stays in the table without TIMER1.'''
		return self.emitter.timer1 or not name.startswith('T1')

	def sources(self, table):
		'''table for this configuration, without the functions it leaves out.'''
		out = [(src, [f for f in names if f in self.functions]) for src, names in table]
		if not self.emitter.timer1 and table is not OUT_FROM:
			out = [(src, names + (['T1CAP0'] if src == 'LOW' else [])) for src, names in out]
		return [(src, names) for src, names in out if names]

	def inputPins(self, name):
		'''(port, pin, alternate function) of each pin that can feed name.'''
		pins = []
		for port in INPUT_PORTS.get(name, range(1, NUM_PORTS + 1)):
			hits = [(port, self.rows[(port, af)].index(name), af) for af in range(8) if name in self.rows[(port, af)]]
			pins += hits[:1]
		return pins

	def signalNames(self):
		'''Pairs (pattern of a net name in the templates, text in MCU.vhd).'''
		pairs = []
		merged = [net for net, _, _ in self.emitter.pinmuxMergeNets()]
		for literal, net in FUNCTIONS.values():
			if literal not in self.functions or not self.present(literal):
				continue
			fn = '(FN_' + literal + ')'
			if net.startswith('nfc0_'):
				pairs.append((net, ('pin_in' if literal in ('NFC_CLK', 'NFC_RX', 'NFC_FIELD') else 'pin_out') + fn))
				continue
			for suffix in ('out', 'dir', 'ren', 'in', 'ren_in'):
				pairs.append((net + '_' + suffix, 'pin_' + suffix + fn))
			if net in ('sda0', 'scl0') and self.emitter.i2ctarget:
				pairs.remove((net + '_dir', 'pin_dir' + fn))
				pairs.append((net + '_dir_mrg', 'pin_dir' + fn))
			if net + '_in' in merged:
				pairs.remove((net + '_in', 'pin_in' + fn))
				pairs.append((net + '_in_home', 'pin_in' + fn))
		for port in range(1, NUM_PORTS + 1):
			pairs += [('p%d_%s' % (port, s), 'gpio_%s(%d)' % (s, port)) for s in ('out', 'dir', 'ren', 'afs')]
			pairs += [('afunc%d_all_%s' % (port, s), 'af_%s(%d)' % (s, port)) for s in ('out', 'dir', 'ren')]
		return pairs

	def renameSignals(self, text):
		'''text with the pin nets of the templates written as elements of the pin arrays.'''
		names = dict(self.signalNames())
		text = re.sub(r'(PxAFS_out +=> )open', r'\1gpio_afs(1)', text, count=1)
		return re.sub(r'\b\w+\b(?! *=>)', lambda m: names.get(m.group(), m.group()), text)

	def emitDecls(self):
		return [
			'    signal pin_out    : pin_levels_t;',
			'    signal pin_dir    : pin_levels_t;',
			'    signal pin_ren    : pin_levels_t;',
			'    signal pin_in     : pin_levels_t;',
			'    signal pin_ren_in : pin_levels_t;',
			'',
			'    -- GPIO registers of ports 1 to 6, and the functions their pins can select',
			'    signal gpio_out : port_bytes_t;',
			'    signal gpio_dir : port_bytes_t;',
			'    signal gpio_ren : port_bytes_t;',
			'    signal gpio_afs : port_selects_t;',
			'    signal af_out   : port_functions_t;',
			'    signal af_dir   : port_functions_t;',
			'    signal af_ren   : port_functions_t;',
		]

	def emitInstance(self):
		out = ['    -- Connects the pads to the peripherals', '    pins0: entity work.pin_functions', '        port map (']
		out += ['            pad_in(%d)   => prt%d_in,' % (n, n) for n in range(1, NUM_PORTS + 1)]
		ports = ['gpio_out', 'gpio_dir', 'gpio_ren', 'gpio_afs', 'pin_out', 'pin_dir', 'pin_ren', 'pin_in',
			'pin_ren_in', 'af_out', 'af_dir', 'af_ren']
		out += ['            %-11s => %s,' % (p, p) for p in ports[:-1]] + ['            af_ren      => af_ren', '        );']
		out += ['', '    -- Levels, directions and pull resistors that no peripheral drives',
			'    unused: for f in pin_function_t generate']
		for label, net, table in (('level', 'pin_out', 'OUT_FROM'), ('direction', 'pin_dir', 'DIR_FROM'), ('pull', 'pin_ren', 'REN_FROM')):
			out += ['        %s: if %s(f) /= FROM_PERIPH generate' % (label, table),
				"            %s(f) <= '0';" % net, '        end generate;']
		return out + ['    end generate;']

	def emitTypes(self):
		'''The declarations of mcu_types.vhd that the pins need.'''
		out = ['    -- === Pins ===', '    -- What a pin can do', '    type pin_function_t is (']
		groups = [(title, names) for title, names in self.groups if names]
		for n, (title, names) in enumerate(groups):
			out.append('        -- ' + title)
			out += _wrap(['FN_' + f for f in names], ' ' * 8, last='' if n == len(groups) - 1 else ',') + ['']
		out[-1] = '    );'
		out += [
			'',
			'    -- One bit for each function',
			'    type pin_levels_t is array (pin_function_t) of std_logic;',
			'',
			'    -- Pins of ports 1 to %d, the function each pin selects, and all functions of each pin' % NUM_PORTS,
			'    type port_bytes_t is array (1 to %d) of std_logic_vector(7 downto 0);' % NUM_PORTS,
			'    type port_selects_t is array (1 to %d) of std_logic_vector(23 downto 0);' % NUM_PORTS,
			'    type port_functions_t is array (1 to %d) of std_logic_vector(8 * GPIO_NUM_AFS - 1 downto 0);' % NUM_PORTS,
			'',
			'    -- === Pin sources ===',
			'    -- A constant, the GPIO register, that register only for the primary function, or the peripheral',
			'    type source_t is (FROM_LOW, FROM_HIGH, FROM_GPIO, FROM_FIRST, FROM_PERIPH);',
			'    type source_table_t is array (pin_function_t) of source_t;',
		]
		out += self.emitSources('OUT_FROM', 'Output level', OUT_FROM)
		out += self.emitSources('DIR_FROM', 'Output enable', DIR_FROM)
		return out + self.emitSources('REN_FROM', 'Pull resistor', REN_FROM)

	def emitTable(self):
		width = 4 + max(len(f) for (port, _), row in self.rows.items() if port < 5 for f in row)
		out = ['    constant PIN_TABLE : port_table_t := (']
		for port in range(1, NUM_PORTS + 1):
			out += ['        -- Port %d' % port, '        %d => (' % port]
			last = max([af for af in range(8) if set(self.rows[(port, af)]) != set(['NONE'])])
			for af in range(last + 1):
				row = ['FN_' + f for f in reversed(self.rows[(port, af)])]
				cells = [(f + ',').ljust(width) for f in row[:-1]] + [row[-1]]
				if set(row) == set(['FN_NONE']) or (set(row) == set(['FN_GPIO'])):
					cells = ['others => ' + row[0]]
				out.append('            %d => (%s)' % (af, ' '.join(cells)) + (',' if af < 7 else ''))
			if last < 7:
				out.append('            others => (others => FN_NONE)')
			out.append('        )' + (',' if port < NUM_PORTS else ''))
		return out + ['    );']

	def emitSources(self, name, title, table):
		out = ['', '    -- ' + title, '    constant %s : source_table_t := (' % name]
		for src, names in self.sources(table):
			out += _wrap(['FN_' + f for f in names], ' ' * 8, sep=' |', last=' => FROM_' + src + ',')
		return out + ['        others => FROM_PERIPH', '    );']

	def emitInput(self, target, pads, name, idle=None):
		'''One input: the pads that can feed it, by the function each of them selects.'''
		start = '    %s(FN_%s) <= ' % (target, name)
		pins = self.inputPins(name)
		lines = []
		for port, bit, af in pins:
			sel = " when gpio_afs(%d)(%d downto %d) = \"%s\" else" % (port, 3 * bit + 2, 3 * bit, format(af, '03b'))
			lines.append('%s(%d)(%d)' % (pads, port, bit) + sel)
		if idle:
			lines[-1] += " '%s';" % idle
		else:
			lines[-1] = lines[-1].split(' when ')[0] + ';'
		return [(start if n == 0 else ' ' * len(start)) + l for n, l in enumerate(lines)]

	def emitEntity(self):
		noInput = [f for _, names in self.groups[:NUM_WITHOUT_INPUT] for f in names]
		noPull = [f for _, names in self.groups[WITH_PULL[0] + 1:WITH_PULL[1]] for f in names]
		unread = [f for f in self.functions if not self.present(f)]
		out = [
			'library ieee;',
			'use ieee.std_logic_1164.all;',
			'library work;',
			'use work.MemoryMap.all;',
			'use work.mcu_types.all;',
			'',
			'entity pin_functions is',
			'    port (',
			'        -- Pads of ports 1 to %d' % NUM_PORTS,
			'        pad_in     : in  port_bytes_t;',
			'',
			'        -- Registers of the GPIO blocks',
			'        gpio_out   : in  port_bytes_t;',
			'        gpio_dir   : in  port_bytes_t;',
			'        gpio_ren   : in  port_bytes_t;',
			'        gpio_afs   : in  port_selects_t;',
			'',
			'        -- Peripherals',
			'        pin_out    : in  pin_levels_t;',
			'        pin_dir    : in  pin_levels_t;',
			'        pin_ren    : in  pin_levels_t;',
			'        pin_in     : out pin_levels_t;',
			'        pin_ren_in : out pin_levels_t;',
			'',
			'        -- All functions of each pin, for the GPIO blocks',
			'        af_out     : out port_functions_t;',
			'        af_dir     : out port_functions_t;',
			'        af_ren     : out port_functions_t',
			'    );',
			'end entity;',
			'',
			'architecture rtl of pin_functions is',
			'',
			'    -- === Pin table ===',
			'    -- Function of pins 7 to 0 for each value of the select field of the port; 0 is the primary function',
			'    type pin_row_t is array (7 downto 0) of pin_function_t;',
			'    type function_table_t is array (0 to GPIO_NUM_AFS - 1) of pin_row_t;',
			'    type port_table_t is array (1 to %d) of function_table_t;' % NUM_PORTS,
		] + self.emitTable() + [
		]
		out += [
			'',
			'    -- The value from the selected source',
			'    function pick (',
			'        source  : source_t;',
			'        primary : boolean;',
			'        gpio    : std_logic;',
			'        periph  : std_logic',
			'    ) return std_logic is',
			'    begin',
			'        case source is',
			"            when FROM_LOW    => return '0';",
			"            when FROM_HIGH   => return '1';",
			'            when FROM_GPIO   => return gpio;',
			'            when FROM_PERIPH => return periph;',
			'            when FROM_FIRST  =>',
			'                if primary then',
			'                    return gpio;',
			'                end if;',
			"                return '0';",
			'        end case;',
			'    end function;',
			'',
			'begin',
			'',
			'    -- === Outputs ===',
			'    -- Every function of every pin; the GPIO block of the port selects one',
			'    ports: for p in 1 to %d generate' % NUM_PORTS,
			'        functions: for a in 0 to GPIO_NUM_AFS - 1 generate',
			'            pins: for b in 0 to 7 generate',
			'                constant F : pin_function_t := PIN_TABLE(p)(a)(b);',
			'            begin',
			'                af_out(p)(8 * a + b) <= pick(OUT_FROM(F), a = 0, gpio_out(p)(b), pin_out(F));',
			'                af_dir(p)(8 * a + b) <= pick(DIR_FROM(F), a = 0, gpio_dir(p)(b), pin_dir(F));',
			'                af_ren(p)(8 * a + b) <= pick(REN_FROM(F), a = 0, gpio_ren(p)(b), pin_ren(F));',
			'            end generate;',
			'        end generate;',
			'    end generate;',
			'',
			'    -- === Inputs ===',
			'    -- Pad level for each peripheral input, by the function that the pins select',
		]
		for f in self.withInput():
			out += self.emitInput('pin_in', 'pad_in', f, IDLE_LEVEL.get(f))
		out += ['', '    -- Pull resistor setting of the same pin']
		for f in self.withPull():
			out += self.emitInput('pin_ren_in', 'gpio_ren', f)
		out += [
			'',
			'    -- Functions without an input',
			'    no_input: for f in FN_%s to FN_%s generate' % (noInput[0], noInput[-1]),
			"        pin_in(f) <= '0';",
			'    end generate;',
			'',
			'    -- Functions whose peripheral does not read the pull resistor setting',
			'    no_pull: for f in FN_%s to FN_%s generate' % (noPull[0], noPull[-1]),
			"        pin_ren_in(f) <= '0';",
			'    end generate;',
		]
		for f in unread:
			out += ["    pin_in(FN_%s) <= '0';" % f, "    pin_ren_in(FN_%s) <= '0';" % f]
		return out + ['', 'end architecture;']


def _wrap(items, indent, sep=',', last='', width=112):
	'''items on lines of at most width characters, with last after the final item.'''
	lines, line = [], indent
	for n, item in enumerate(items):
		item += last if n == len(items) - 1 else sep
		if len(line) + len(item) + 1 > width and line.strip():
			lines.append(line.rstrip())
			line = indent
		line += item + ' '
	return lines + [line.rstrip()]


def writeFiles(pins, bus, typesPath, pinsPath):
	'''Write mcu_types.vhd and pin_functions.vhd.'''
	head = '-- Generated by platform/common (make chip). Do not edit: change %s.'
	types = [
		'-- VestaRV: types of the MCU top level.',
		head % 'slave_bus_vhd.py or pin_functions_vhd.py',
		'',
		'library ieee;',
		'use ieee.std_logic_1164.all;',
		'library work;',
		'use work.MemoryMap.all;',
		'',
		'package mcu_types is',
		'',
	] + bus.emitTypes(_wrap) + [''] + pins.emitTypes() + ['', 'end package;', '']
	mux = ['-- VestaRV: connects the pads of the MCU to the GPIO blocks and the peripherals.', head % 'pin_functions_vhd.py', ''] + pins.emitEntity() + ['']
	for path, lines in ((typesPath, types), (pinsPath, mux)):
		with open(path, 'w', newline='\n') as f:
			f.write('\n'.join(lines))
		print('VHDL file saved to ' + path)
