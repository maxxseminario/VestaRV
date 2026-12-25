# VestaRV: groups the shared bus and interrupt nets of MCU.vhd into arrays.
# The templates and an overlay write one net for each slave (shslv_uart0_en); groupBus() turns those nets
# into elements of arrays (slave_en(SLV_UART0)) and connects each interrupt output to its vector bit.
# Python 3.6 compatible.

import re

from pin_functions_vhd import wrap

SIGNALS = [
	('sh_wen_n', 'std_logic_vector(3 downto 0)', ''),
	('sh_rdata_mux', 'std_logic_vector(31 downto 0)', ''),
	('slave_sel', 'slave_bits_t', ''),
	('slave_en', 'slave_bits_t', ''),
	('slave_en_n', 'slave_bits_t', ''),
	('slave_read', 'slave_bits_t', " := (others => '0')"),
	('slave_rdata', 'slave_words_t', ''),
]

# Other nets with a new name
RENAMED = {'shslv_perwin_sel': 'window_sel', 'shslv_pg0_sel': 'page0_sel', 'shslv_afe_sel': 'afe_sel'}

ENABLES = '''\
    enables: for s in bus_slave_t generate
        slave_en(s) <= sh_en and slave_sel(s);

        direct: if not HOLD_ENABLE(s) generate
            slave_en_n(s) <= not slave_en(s);
        end generate;

        -- Enables that change on the falling edge
        held: if HOLD_ENABLE(s) generate
            signal en_held : std_logic;
        begin
            hold: process(mclk)
            begin
                if falling_edge(mclk) then
                    en_held <= slave_en(s);
                end if;
            end process;

            slave_en_n(s) <= not en_held;
        end generate;
    end generate;'''

READ_SELECT = '''\
    read_select: process(mclk, resetn)
    begin
        if resetn = '0' then
            slave_read <= (others => '0');
        elsif rising_edge(mclk) then
            if sh_en = '1' then
                slave_read <= slave_sel;
            end if;
        end if;
    end process;'''

READ_MUX = '''\
    read_mux: process(slave_read, slave_rdata)
    begin
        sh_rdata_mux <= (others => '0');
        for s in slave_read'reverse_range loop
            if slave_read(s) = '1' then
                sh_rdata_mux <= slave_rdata(s);
            end if;
        end loop;
    end process;'''


class SlaveBus(object):
	'''The slaves of one configuration, read from the text of MCU.vhd.'''

	def __init__(self, emitter):
		self.emitter = emitter
		self.slaves = []	# element names in read priority order
		self.held = []

	def groupBus(self, text):
		return self.groupIrqs(self.groupSlaves(text))

	def groupSlaves(self, text):
		emitter = self.emitter
		keys = dict((emitter.selOf(key), key.upper()) for key in emitter.rdOrder)
		keys['irtr'] = 'ROUTER'
		mux = re.findall(r"(\w+) +when shslv_rd_(\w+) *= '1' else", text)
		slot = dict((sel, 'SLV_' + keys.get(sel, sel.upper())) for _, sel in mux)
		self.slaves = [slot[sel] for _, sel in mux]
		self.held = [slot[sel] for _, sel in mux if re.search(r'\bshslv_' + sel + r'_en_q +<=', text)]

		names = {}
		for net, sel in mux:
			names['shslv_' + sel + '_sel'] = 'slave_sel(' + slot[sel] + ')'
			names['shslv_' + sel + '_en'] = 'slave_en(' + slot[sel] + ')'
			names['shslv_rd_' + sel] = 'slave_read(' + slot[sel] + ')'
			if [n for n, _ in mux].count(net) == 1:
				names[net] = 'slave_rdata(' + slot[sel] + ')'
		for net, sel in re.findall(r'(\w+) +<= not shslv_(\w+?)_en(?:_q)?;', text):
			names[net] = 'slave_en_n(' + slot[sel] + ')'

		moved = names.keys() | set(name for name, _, _ in SIGNALS)
		moved |= set('shslv_' + sel + '_en_q' for _, sel in mux)
		text = self.dropDecls(text, moved, ['    signal %-16s : %s%s;' % row for row in SIGNALS])
		text = self.replace(text, r"    shslv_\w+_en +<= sh_en and shslv_\w+_sel;\n", ENABLES + '\n')
		text = self.replace(text, r'    shslv_rd_sel: process.*?end process;\n', READ_SELECT + '\n')
		text = self.replace(text, r'    (?:snapshot_strobe_reg|\w+_enq_reg): process.*?end process;\n', '')
		text = self.replace(text, r"    \w+ +<= not shslv_\w+_en(?:_q)?;\n", '')
		text = self.replace(text, r"    sh_rdata_mux <= .*?\(others => '0'\);\n", READ_MUX + '\n' + self.windowReads(mux, slot))
		names.update(RENAMED)
		text = self.alignDecode(self.rename(text, names))
		return re.sub(r'(signal )(window_sel|page0_sel|afe_sel) *:', lambda m: m.group(1) + m.group(2).ljust(16) + ' :', text)

	@staticmethod
	def alignDecode(text):
		'''text with the lines of the address decoder in columns.'''
		line = re.compile(r'^    (slave_sel\(\w+\)|\w+_sel) +<= (.* when .*;)$', re.M)
		width = max(len(m.group(1)) for m in line.finditer(text))
		return line.sub(lambda m: '    ' + m.group(1).ljust(width) + ' <= ' + m.group(2), text)

	def windowReads(self, mux, slot):
		'''The windows into the hart memories share one read register.'''
		windows = [slot[sel] for net, sel in mux if net == 'tcmw_rdata']
		if not windows:
			return ''
		return ('\n    window_reads: for s in ' + windows[0] + ' to ' + windows[-1] + ' generate\n'
			+ '        slave_rdata(s) <= tcmw_rdata;\n    end generate;\n')

	def groupIrqs(self, text):
		'''Each interrupt output drives its own bit of irq_comb.'''
		number = dict((name, n) for n, (name, _) in enumerate(self.emitter.irqVectors))
		order = [name for name, _ in self.emitter.irqVectors]
		aggregate = re.search(r'    irq_comb <= \(\n(.*?)\n    \);\n', text, re.S)
		rows = re.findall(r'(\w+) *=> (.*?),?$', re.sub(r'--.*', '', aggregate.group(1)), re.M)
		if rows.pop() != ('others', 'irq_tielow'):
			raise Exception('MCU.vhd emitter: irq_comb must end with the unused interrupts')

		names, lines = {}, []
		for irq, net in rows:
			port = re.match(r'(irq_gpio\d)\((\d)\)$', net)
			if port:
				first = irq[:-1]
				if [order[number[first + '0'] + b] for b in range(8)] != [first + str(b) for b in range(8)]:
					raise Exception('MCU.vhd emitter: the interrupts of ' + port.group(1) + ' are not in order')
				names[net] = 'irq_comb(' + irq + ')'
				names[port.group(1)] = 'irq_comb(' + first + '7 downto ' + first + '0)'
			elif re.match(r'irq_\w+$', net):
				names[net] = 'irq_comb(' + irq + ')'
			else:
				lines.append('    irq_comb(' + irq + ') <= ' + net + ';')

		used = set(number[irq] for irq, _ in rows)
		unused = [n for n in range(len(order)) if n not in used]
		for n in unused:
			lines.append('    irq_comb(' + order[n] + ') <= irq_tielow;')
		lines.append('    irq_comb(127 downto NUM_IRQ_SRCS) <= (others => irq_tielow);')
		text = text.replace(aggregate.group(0), '\n'.join(lines) + '\n')
		text = self.rename(self.dropDecls(text, names, []), names)
		return re.sub(r'\n{3,}', '\n\n', text)

	@staticmethod
	def replace(text, pattern, new):
		'''text with new in place of the first match, and without the other matches.'''
		found = []

		def swap(m):
			found.append(m)
			return new if len(found) == 1 else ''
		return re.sub(pattern, swap, text, flags=re.S)

	@staticmethod
	def rename(text, names):
		'''text with the nets of names renamed, but not the formal names of a port map.'''
		def swap(m):
			return names.get(m.group(), names.get(m.group(1), m.group(1)) + (m.group(2) or ''))
		return re.sub(r'\b([A-Za-z]\w*)\b(\(\d\))?(?! *=>)', swap, text)

	@staticmethod
	def dropDecls(text, names, new):
		'''text without the declarations of names; new goes where the first of them was.'''
		out = []
		for line in text.split('\n'):
			m = re.match(r'( *signal )([\w, ]+?)( *:.*)$', line)
			if m:
				nets = [n.strip() for n in m.group(2).split(',')]
				kept = [n for n in nets if n not in names]
				if len(kept) < len(nets):
					out += new
					new = []
					if not kept:
						continue
					line = m.group(1) + ', '.join(kept) + m.group(3)
			out.append(line)
		return '\n'.join(out)

	def addTypes(self, text):
		'''text with the types of the bus in front of its signals.'''
		title = '    -- === Shared bus signals ===\n'
		if text.count(title) != 1:
			raise Exception('MCU.vhd emitter: no single place for the types of the shared bus')
		return text.replace(title, '\n'.join(self.emitTypes()) + '\n\n' + title)

	def emitTypes(self):
		'''The slaves of the bus, and the types with one element for each of them.'''
		hold = wrap(self.held, ' ' * 8, sep=' |', last=' => true,') if self.held else []
		return [
			'    -- === Shared bus slaves ===',
			'    -- First the slave that wins a read',
			'    type bus_slave_t is (',
		] + wrap(self.slaves, ' ' * 8) + [
			'    );',
			'',
			'    -- One bit, one word or one choice for each slave',
			'    type slave_bits_t is array (bus_slave_t) of std_logic;',
			'    type slave_words_t is array (bus_slave_t) of std_logic_vector(31 downto 0);',
			'    type slave_flags_t is array (bus_slave_t) of boolean;',
			'',
			'    -- Slaves whose enable changes on the falling clock edge',
			'    constant HOLD_ENABLE : slave_flags_t := (',
		] + hold + ['        others => false', '    );']
