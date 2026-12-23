# VestaRV: comments of the generated MCU.vhd.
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


def addComments(text):
	'''text with the comments above; each comment is used once and no other line changes.'''
	rules = [(re.compile(p + r'.*'), t, '-- === %s ===') for p, t in SECTIONS]
	rules += [(re.compile(p + r'.*'), t, '-- %s') for p, t in COMMENTS]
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
		if new and out[-1].strip() and not out[-1].rstrip().endswith('('):
			out.append('')
		out += new + [line]
	return '\n'.join(out)
