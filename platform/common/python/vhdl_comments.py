# VestaRV: comments of the generated VHDL: MCU.vhd, MemoryMap.vhd, riscv_tb.vhd and the register packages.
# addComments() puts a section title or a one-line comment above the first line that matches each
# rule. Rules for blocks a configuration leaves out do nothing. Python 3.6 compatible.

import re

# (line pattern, section title): printed as "-- === title ==="
SECTIONS = [
	(r'signal resetn ', 'Signal declarations'),
	(r'constant SH_AW ', 'Constants'),
	(r'signal arb_lrsc ', 'Shared bus signals'),
	(r'constant afunc_none ', 'Pin signals'),
	(r'resetn_out <=', 'Pins and alternate functions'),
	(r'irq_comb <=', 'Interrupts'),
	(r'hart0: ', 'Harts and shared bus'),
	(r'clint0: ', 'Shared peripherals'),
	(r'shbank0: ', 'Shared memory banks'),
	(r'hart1: ', 'Hart tiles'),
	(r'system0: ', 'System control and GPIO'),
	(r'spi0: ', 'Serial interfaces and timers'),
	(r'rom0: ', 'Boot ROM and NPU memory'),
	(r'por: ', 'Reset, interrupt filters and oscillators'),
]

# (line pattern, comment): \1 is the first group of the pattern
COMMENTS = [
	# Ports
	(r'resetn_in +: in', 'Reset pad'),
	(r'prt(\d)_in +: in', r'GPIO port \1 pads'),
	(r'tck +: in', 'JTAG debug port'),
	(r'a0 +: out', 'Register a0 of each hart, for test benches'),
	(r'dmi_req_valid +: in', 'Direct debug module port'),

	# Signals
	(r'signal resetn ', 'Clocks and resets'),
	(r'signal irq_sys_wdt ', 'Interrupt requests'),
	(r'signal irq_comb ', 'Interrupt vector, before and after the glitch filters'),
	(r'constant SH_AW ', 'Shared bus address width and ROM size'),
	(r'signal arb_lrsc ', 'Bus arbiter'),
	(r'signal sh_en ', 'Granted access'),
	(r'signal shslv_rom_sel ', 'ROM and shared RAM'),
	(r'signal shslv_tcmw0_sel ', 'Window into the tightly coupled memory of each hart'),
	(r'signal shslv_clint_sel ', 'Timer and software interrupts'),
	(r'signal shslv_uart0_sel', 'UART0 bus'),
	(r'signal shslv_irtr_sel ', 'Interrupt router'),
	(r'signal shslv_pwr_sel ', 'Power control'),
	(r'signal tile1_req_raw ', 'Hart tile outputs before isolation'),
	(r'signal a0 ', 'Register a0 of each hart'),
	(r'signal shslv_tim0_sel', 'Timer and GPIO1 to GPIO3 bus'),
	(r'signal shslv_spi1_sel', 'SPI1 and UART1 bus'),
	(r'signal shslv_i2c0_sel', 'I2C bus'),
	(r'signal shslv_npu_sel', 'NPU bus'),
	(r'signal shslv_sys_sel', 'SYSTEM, GPIO0 and SPI0 bus'),
	(r'signal shslv_mtx_sel', 'Mutex bank'),
	(r'signal shslv_i3c0_sel', 'I3C'),
	(r'signal shslv_nfc0_sel', 'NFC'),
	(r'signal shslv_rtc0_sel', 'Real-time clock'),
	(r'signal shslv_pwm0_sel', 'PWM'),
	(r'signal shslv_ow0_sel', 'OneWire'),
	(r'signal shslv_dma0_sel', 'DMA'),
	(r'signal shslv_trng0_sel', 'Random number generator'),
	(r'signal shslv_i2ct0_sel', 'I2C target'),
	(r'signal shslv_evfab0_sel', 'Event fabric'),
	(r'signal dbg_haltreq ', 'Debug requests and hart state'),
	(r'signal dm_req_valid ', 'JTAG to debug module'),
	(r'signal shslv_qspi0_sel', 'QSPI'),
	(r'signal sh_master ', 'Bus master that holds the grant'),
	(r'signal pgen_mem ', 'Memory power gating'),
	(r'signal mem_en_flash ', 'Execution from SPI flash'),
	(r'signal npu0_mux_ram_a ', 'NPU memory'),
	(r'signal en_dco0 ', 'Oscillator control'),
	(r'constant afunc_none ', 'Unused alternate function'),
	(r'signal afunc1_af1_out,', 'Alternate function planes'),
	(r'signal p([1-6])_out,', r'Port \1'),
	(r'signal cs_flash_in,', 'SPI0 flash pins'),
	(r'signal lfxt_in,', 'Crystal and trap pins'),
	(r'signal cs1_in ', 'SPI1 pins'),
	(r'signal tx([01])_out,', r'UART\1 pins'),
	(r'signal t([01])_cmp0_out,', r'TIMER\1 pins'),
	(r'signal sda([01])_in,', r'I2C\1 pins'),
	(r'signal dtp0_out,', 'Test pins'),
	(r'signal shslv_gpio4_sel', 'GPIO4 bus'),
	(r'signal shslv_gpio5_sel', 'GPIO5 bus'),
	(r'signal i3c0_sda_in,', 'I3C pin inputs'),
	(r'signal nfc0_rf_clk,', 'NFC pin inputs'),

	# Pins
	(r'resetn_out <=', 'Reset pad is an input'),
	(r'lfxt_out <=', 'Low-frequency crystal'),
	(r'hfxt_out <=', 'High-frequency crystal'),
	(r'trap_dir <=', 'Trap output'),
	(r'cs_flash_in <=', 'Port 1 inputs'),
	(r'afunc([1-6])_out <=', r'Port \1, primary function'),
	(r'afunc([1-6])_af([1-7])_out <=', r'Port \1, alternate function \2'),
	(r'afunc([1-6])_all_out <=', r'Port \1, all functions joined'),
	(r'cs1_in +<=', 'SPI1 inputs'),
	(r'tx([01])_ren_in +<=', r'UART\1 inputs'),
	(r't0_cmp0_ren_in +<=', 'Timer compare and capture inputs'),
	(r'sda0_ren_in +<=', 'I2C inputs'),
	(r'qspi_io_in\(0\) +<=', 'QSPI inputs'),
	(r'i3c0_sda_in +<=', 'I3C inputs'),
	(r'nfc0_rf_clk +<=', 'NFC inputs'),
	(r't0_cap1_out +<=', 'Outputs that are not used'),

	# Bus
	(r'irq_comb <=', 'Every interrupt source at its vector number'),
	(r'IRQB_SYS_WDT +=>', 'Watchdog, port 1, SPI and UART0'),
	(r'IRQB_TIM0_CAP0 +=>', 'Timers'),
	(r'IRQB_GPIO1_B0 +=>', 'Ports 2 to 4'),
	(r'IRQB_UART1_RC +=>', 'UART1'),
	(r'IRQB_QSPI0_TC +=>', 'QSPI'),
	(r'IRQB_I2C0_STR +=>', 'I2C'),
	(r'IRQB_I3C0_TC +=>', 'I3C'),
	(r'IRQB_NFC0_FIELD *=>', 'NFC'),
	(r'IRQB_GPIO([45])_B0 +=>', lambda m: 'Port %d' % (int(m.group(1)) + 1)),
	(r'IRQB_RTC0 +=>', 'Other peripherals'),
	(r'hart0: ', 'Hart 0'),
	(r'mp_arb0: ', 'Gives the shared bus to one master at a time'),
	(r'resv0: ', 'Tracks load-reserved and store-conditional'),
	(r'shslv_rom_sel +<=', 'Address decode'),
	(r'shslv_rom_en +<=', 'Block enables'),
	(r'shslv_rd_sel: ', 'Remembers which block was read'),
	(r'i2c_rdata_bridge: ', 'Registers read data that is combinational'),
	(r'sh_rdata_mux +<=', 'Read data mux'),
	(r'snapshot_strobe_reg: ', 'Enables registered on the falling edge'),
	(r'uart0_sh_en_n +<=', 'Active-low enables for the peripherals'),

	# Shared peripherals
	(r'clint0: ', 'Timer and software interrupts'),
	(r'irtr0: ', 'Sends interrupts to the harts'),
	(r'mtx0: ', 'Hardware mutexes'),
	(r'i3c0_enq_reg: ', 'I3C controller'),
	(r'nfc0_enq_reg: ', 'NFC'),
	(r'rtc0_sh_en_n +<=', 'Real-time clock'),
	(r'pwm0_sh_en_n +<=', 'PWM'),
	(r'ow0_sh_en_n +<=', 'OneWire controller'),
	(r'dma0_sh_en_n +<=', 'DMA, also a bus master'),
	(r'trng0_sh_en_n +<=', 'Random number generator'),
	(r'u_ro: ', 'Ring oscillators for the random numbers'),
	(r'i2ct0_sh_en_n +<=', 'I2C target, shares the I2C0 pins'),
	(r'evfab0_sh_en_n +<=', 'Event fabric: links peripheral events to tasks'),
	(r'pwr0: ', 'Power domains and resets of the hart tiles'),
	(r'dbg_unavail\(0\) +<=', 'Harts the debugger cannot reach'),
	(r'dm0: ', 'Debug module, also a bus master'),
	(r'dtm0: ', 'JTAG access to the debug module'),
	(r'qspi0: ', 'QSPI'),
	(r'tile_rstn\(1\) +<=', 'Hart resets'),
	(r'arb_req\((\d)\) +<= tile\d_req_raw', r'Hart \1 outputs, held at 0 while its power is off'),
	(r'bank0_cen_n +<=', 'Memory enables, active low'),
	(r'shbank(\d): ', r'Shared RAM bank \1'),
	(r'hart([1-9]\d*): ', r'Hart \1'),
	(r'tcmw_target\(0\) +<=', 'Reads of the hart memories over the shared bus'),
	(r'tcm_aperture: ', 'Holds each read until the hart answers or powers off'),

	# System and peripherals
	(r'system0: ', 'Clocks, resets, watchdog and system registers'),
	(r'gpio([0-3]): ', lambda m: 'Port %d' % (int(m.group(1)) + 1)),
	(r'gpio4_sh_en_n +<=', 'Port 5: QSPI and I3C'),
	(r'gpio5_sh_en_n +<=', 'Port 6: NFC'),
	(r'spi0: ', 'SPI0, also runs code from flash'),
	(r'spi1: ', 'SPI1'),
	(r'uart(\d): ', r'UART\1'),
	(r'i2c(\d): ', r'I2C\1'),
	(r'timer(\d) *: ', r'TIMER\1'),
	(r'npu0: ', 'Neural network accelerator'),
	(r'rom0: ', 'Boot ROM'),
	(r'assert RomAddrBits', 'The ROM macro must match the configured size'),
	(r'npuram0: ', 'NPU RAM'),
	(r'por: ', 'Power-on reset'),
	(r'irq_gf0 *: ', 'Glitch filters, 32 interrupts each'),
	(r'IrqGlitchyZeroTieLow: ', 'Constant 0 for unused interrupts'),
	(r'reset_dco +<=', 'Digitally controlled oscillators'),
]

# MemoryMap.vhd: titles go above the group comments it already has
MAP_SECTIONS = [
	(r'-- Pad IP Logic Levels', 'Pads and memories'),
	(r'-- Peripheral Register Address Offsets', 'Register offsets'),
	(r'-- GPIO Pin Numbers', 'GPIO pins and reset values'),
	(r'-- Interrupt Vector Bit Numbers', 'Interrupt priorities and CPU settings'),
	(r'-- Bit Field Defines', 'Register fields'),
	(r'-- Memory Block Slot Assignments', 'Slot numbers'),
	(r'-- Interrupt vector numbers', 'Interrupt vectors'),
	(r'-- Core ISA features', 'Instruction set'),
	(r'-- GPIO0 Pin Assignments', 'Pin assignments'),
]

MAP_COMMENTS = [
	(r'constant GPIO_NUM_AFS ', 'Functions each pin can select'),
	(r'constant RstValP(\d)OUT ', r'Port \1'),
	(r'constant IRQB_GPIO(\d)_', r'GPIO\1 pins'),
	(r'constant IRQB_SPI\d_', 'SPI'),
	(r'constant IRQB_UART(\d)_', r'UART\1'),
	(r'constant IRQB_TIM(\d)_', r'TIMER\1'),
	(r'constant IRQB_QSPI0_', 'QSPI'),
	(r'constant IRQB_I2C(\d)_', r'I2C\1'),
	(r'constant IRQB_CLINT_', 'Software and timer interrupts of the harts'),
	(r'constant IRQB_I3C0_', 'I3C'),
	(r'constant IRQB_NFC0_', 'NFC'),
	(r'constant IRQB_RTC0 ', 'Other peripherals'),
	(r'constant IRQB_EXT_MEIP ', 'External interrupt vector and the number of vectors'),
]

# riscv_tb.vhd
TB_SECTIONS = [
	(r'component MCU', 'Chip component'),
	(r'constant CLK_PERIOD ', 'Constants'),
	(r'signal resetn_pad ', 'Signal declarations'),
	(r'boot_mode <=', 'Chip and serial flash'),
	(r'reset_pad: ', 'Pads'),
	(r'ProcClkHFXT: ', 'Clocks and timeout'),
	(r'spi_test <=', 'Connections between the ports'),
	(r'test_sequence: ', 'Test sequence and result'),
]

TB_COMMENTS = [
	(r'constant CLK_PERIOD ', 'Clock periods and the longest run'),
	(r'constant FAIL_LABEL ', 'Values of register a0 that end a test'),
	(r'signal resetn_pad ', 'Pads'),
	(r'component serial_flash', 'Serial flash that holds the test program'),
	(r'signal clk, resetn ', 'Clock, reset and register a0 of each hart'),
	(r'signal clk_hfxt ', 'Crystal clocks'),
	(r'signal simulation_timeout_flag ', 'Test result'),
	(r'signal ram_file_name ', 'Test program in the flash'),
	(r'signal spi_cs ', 'Flash bus'),
	(r'signal prt1_in,', 'Port signals between the chip and the pads'),
	(r'signal resetn_out,', 'Reset signals between the chip and the pad'),
	(r'signal gpio2_test ', 'Kind of test'),
	(r'signal gpio0_drv_sig', 'Drivers that connect the ports to each other'),
	(r'signal boot_done_flag ', 'Boot control'),
	(r'spi_clk +<=', 'Flash bus on port 1'),
	(r'dut: ', 'The chip'),
	(r'a0 <=', 'Register a0 of each hart, read inside the chip'),
	(r'prt5_in <=', 'Ports 5 and 6 read back their own outputs in the wgpio test'),
	(r'cs_flash <=', 'Selects the flash during boot and in the flash test'),
	(r'boot_done_proc: ', 'Boot ends when the flash goes to sleep'),
	(r'spi_slave_flash: ', 'Serial flash with the test program'),
	(r'reset_pad: ', 'Reset pad'),
	(r'pad_prt(\d)_gen: ', r'Port \1 pads'),
	(r'ProcClkHFXT: ', 'High-frequency crystal'),
	(r'ProcClkLFXT: ', 'Low-frequency crystal'),
	(r'timeout_watchdog: ', 'Stops a test that runs too long'),
	(r'Prt1\(pnum_gpio0_hfxt\) <=', 'Crystal clocks on port 1'),
	(r'spi_test <=', 'Kind of test, from the file name'),
	(r'prt1\(pnum_gpio0_miso\) <=', 'Flash data to the chip'),
	(r'spi_short_proc: ', 'Connects each output pin to the input pin it tests'),
	(r'for i in 0 to 7 loop', 'SPI test: port 1 with port 2'),
	(r"if uart_test = '1' then", 'UART test: UART0 with UART1, both on port 2'),
	(r"if timer_test = '1' and", 'Timer test: port 2 with port 3'),
	(r"if gpio2_test = '1' and", 'GPIO2 test: port 3 with port 4'),
	(r"if gpio1_test = '1' and", 'GPIO1 test: port 2 with port 3'),
	(r'prt1\(7\) <= boot_mode', 'Boot mode pin, driven only during boot'),
	(r'prt2_conns: ', 'Drives the connected pins'),
	(r'prt4\(0\) <=', 'Pull-ups of the I2C0 pins'),
	(r'prt2\(pnum_gpio1_rx0\) <=', 'Idle level of the UART receive pins'),
	(r'prt4\(7\) <=', 'Pull-down of the last pin of port 4'),
	(r'test_sequence: ', 'Loads a test, waits for its end and reports the result'),
	(r'check_file_exists\(', 'The test file must exist'),
	(r'ram_file_name <=', 'Load the program and reset the chip'),
	(r'wait until \(a0_reached_fail', 'Wait for the result'),
	(r'report "HART1 ', 'Result of the other harts'),
	(r'if a0_reached_pass then', 'Result of hart 0'),
	(r'monitor_a0: ', 'Monitoring for pass/fail detection'),  # verification/riscof/sim/gen_tb.py searches for this
	(r'monitor_harts: ', 'Pass and fail of the other harts'),
]

# Register packages: the declarations, then the package body
REGS_SECTIONS = [
	(r'constant \w+_(WORD|RESET) ', 'Registers'),
	(r'-- Word offsets under the names ', 'Decoded names'),
	(r'-- periph_regs tables', 'Register tables'),
]
REGS_TABLES = [
	('RSTVAL', 'Reset values'),
	('IMPL', 'Bits that software writes and a flop holds'),
	('W1C', 'Bits with a side effect when written or read'),
	('HWOWN', 'Bits that hardware drives'),
]

# A line that opens a block needs no blank line before the comment that follows it
_OPENS = re.compile(r'(\(|\b(begin|is|then|generate|loop))\s*$')


def addComments(text, sections=SECTIONS, comments=COMMENTS):
	'''text with the comments of the rules; each comment is used once and no other line changes.'''
	rules = [(re.compile(p + r'.*'), t, '-- === %s ===') for p, t in sections]
	rules += [(re.compile(p + r'.*'), t, '-- %s') for p, t in comments]
	out, used = [], set()
	for line in text.split('\n'):
		body = line.lstrip()
		indent = line[:len(line) - len(body)]
		new = []
		for n, (pattern, title, style) in enumerate(rules):
			m = pattern.match(body)
			if not m:
				continue
			comment = style % (title(m) if callable(title) else m.expand(title))
			if (n, comment) not in used:
				used.add((n, comment))
				new.append(indent + comment)
		if new and out[-1].strip() and not _OPENS.search(out[-1]):
			out.append('')
		out += new + [line]
	return '\n'.join(out)


def addRegsComments(text, registers):
	'''A register package with its comments; registers lists (name, description).'''
	comments = [(r'constant ' + name + r'_(WORD|RESET) ', _headline(desc)) for name, desc in registers]
	comments += [(r'constant ' + t + ' ', c) for t, c in REGS_TABLES]
	head, sep, body = text.partition('\npackage body ')
	bodyRules = [(r'function ' + t + r'\b', c) for t, c in [('NWORDS', 'Number of words')] + REGS_TABLES]
	return addComments(head, REGS_SECTIONS, comments) + sep + addComments(body, [], bodyRules)


def _headline(desc):
	'''The start of a description, up to its first detail.'''
	text = re.sub(r'\s\([^)]*\)', '', desc)
	text = re.split(r'[:;.]\s|\s--\s|,\s(?=\d|\w+ =|resets)|\sin the (?=0x)', text)[0].rstrip('.')
	return text if len(text) <= 80 else re.sub(r'(,| of the ).*', '', text)
