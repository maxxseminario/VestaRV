# VestaRV: golden-master MCU.vhd emitter.
# Emits out/hdl/MCU.vhd from hdl_templates/MCU.template.vhd, regenerating the regions the
# template marks with --@GEN:<name>@ from generate.py's peripheral description and knobs.
# generate.py owns the per-peripheral facts (slots, base addresses, sharedBus class,
# combinationalRead, clock domain); this module owns the RTL structure and raises when the two
# disagree. The bar is check_mcu_vhd.py exit 0. Python 3.6 compatible.

import datetime
import os
import re

from vhdl_comments import addComments
from vhdl_lists import onePerLine

EMDASH = '—'


def generatedOnStamp():
	'''The "Generated on ..." wall-clock stamp in every emitted file header, the only
	nondeterministic byte in the generator's output. SOURCE_DATE_EPOCH pins it when set.
	'''
	epoch = os.environ.get('SOURCE_DATE_EPOCH', '').strip()
	if epoch.isdigit():
		return datetime.datetime.utcfromtimestamp(int(epoch)).strftime('%Y/%m/%d at %H:%M:%S')
	return datetime.datetime.now().strftime('%Y/%m/%d at %H:%M:%S')


def isArgusFamily(nHarts, chipName):
	'''True for the Argus chips, whose generated files are frozen.'''
	return nHarts == 18 or str(chipName or '').lower().startswith('argus')


def _clog2(n):
	'''Smallest w with 2**w >= n.'''
	w = 0
	while (1 << w) < n:
		w += 1
	return w


def wrapAssign(line, width=120):
	'''Split an over-long "target <= a op b ...;" after an operator, aligned with the first operand.'''
	pad = ' ' * (line.index('<= ') + 3)
	out = []
	while len(line) > width:
		cut = max(line.rfind(op, 0, width) + len(op) - 1 for op in (' & ', ' and ', ' or '))
		out.append(line[:cut])
		line = pad + line[cut + 1:]
	return out + [line]


# Address-bus width of the rom2k_hvt_pg macro rom0 instantiates in the fixed region of
# MCU.template.vhd: 2048 x 32, A(10:0), which is 8 KiB. This is a macro fact, not a knob:
# memory.romSize may ask for any 1 KiB multiple up to 0x4000 and the entity at rom0 answers
# exactly 8 KiB of it. Emitting it as a named constant is what lets MCU.vhd check the map's
# ROM against the array it has. Swapping the entity for another ROM macro means changing
# this number with it.
ROM_MACRO_ADDR_BITS = 11

# Transcribed RTL structure: spellings and orders from hdl/common/MCU.vhd.

# Shared-window slaves, description name to RTL signal spellings.
#   sel   = shslv_<sel>_sel / _en / shslv_rd_<sel>
#   shim  = <shim>_sh_en_n, None for 'native' slaves that take active-high en
#   rdata = the signal the slave drives into sh_rdata_mux
SHSLV = {
	'CLINT':     {'sel': 'clint', 'shim': None,    'rdata': 'clint_rdata'},
	'MUTEX':     {'sel': 'mtx',   'shim': None,    'rdata': 'mtx_rdata'},
	'IRQROUTER': {'sel': 'irtr',  'shim': None,    'rdata': 'irtr_rdata'},
	'PWRCTRL':   {'sel': 'pwr',   'shim': None,    'rdata': 'pwr_rdata'},
	'GPIO0':     {'sel': 'gpio0', 'shim': 'gpio0', 'rdata': 'gpio0_sh_rdata'},
	'GPIO1':     {'sel': 'gpio1', 'shim': 'gpio1', 'rdata': 'gpio1_sh_rdata'},
	'SPI0':      {'sel': 'spi0',  'shim': 'spi0',  'rdata': 'spi0_sh_rdata'},
	'SPI1':      {'sel': 'spi1',  'shim': 'spi1',  'rdata': 'spi1_sh_rdata'},
	'UART0':     {'sel': 'uart0', 'shim': 'uart0', 'rdata': 'uart0_sh_rdata'},
	'UART1':     {'sel': 'uart1', 'shim': 'uart1', 'rdata': 'uart1_sh_rdata'},
	'TIMER0':    {'sel': 'tim0',  'shim': 'tim0',  'rdata': 'tim0_sh_rdata'},
	'TIMER1':    {'sel': 'tim1',  'shim': 'tim1',  'rdata': 'tim1_sh_rdata'},
	'GPIO2':     {'sel': 'gpio2', 'shim': 'gpio2', 'rdata': 'gpio2_sh_rdata'},
	'SYSTEM':    {'sel': 'sys',   'shim': 'sys',   'rdata': 'sys_sh_rdata'},
	'NPU':       {'sel': 'npu',   'shim': 'npu',   'rdata': 'npu_sh_rdata'},
	'GPIO3':     {'sel': 'gpio3', 'shim': 'gpio3', 'rdata': 'gpio3_sh_rdata'},
	'I2C0':      {'sel': 'i2c0',  'shim': 'i2c0',  'rdata': 'i2c0_sh_rdata'},
	'I2C1':      {'sel': 'i2c1',  'shim': 'i2c1',  'rdata': 'i2c1_sh_rdata'},
}

# Shim peripherals whose select strobe is re-registered on falling mclk before it
# reaches the peripheral's active-low en (emitPolarityShims emits the
# snapshot_strobe_reg process and the shslv_<sel>_en_q signals; I3C0 and NFC0 carry
# the same flop inside their own instance regions). A negative-edge flop on mclk is a
# clock on a clock pin, which is allowed; the rule the Z wave enforces is that no DATA
# signal reaches a flop clock pin.
# History, because the reason changed under the set. Before 2026-09-15 these blocks
# clocked status and RX snapshot registers on falling_edge(en_mem), and the shim kept
# a combinational en AND decode glitch out of that capture clock. Z1 and Z2b removed
# every such falling-edge capture (work.sync plus toggle-qualified copies, read by
# periph_regs' ClkMem read register), and Z1 then emptied this set. Z4 bisected the
# topology-B zero-delay gate regression (0 of 14 TIMEOUT against 13 of 14) to exactly
# that change, netlist out.z4bx_20260915.
# The surviving mechanism is the one Z1's own note named: the arbiter's s_en
# self-clears on the same rising mclk edge at which the slave samples EnMemPeriph, so
# a raw-strobe shim deasserts the peripheral's en in the same delta as its own capture
# edge. With zero delay the deassertion wins and the access is lost; real cell delays
# hide it, which is why the same netlist is 14 of 14 under SDF. The falling-mclk
# re-register moves both edges half a cycle away from every rising-edge sampler, so
# the strobe is stable across the edge that consumes it. It costs 11 flops.
# See hdl/common/regs/REGFILE.md, "A held strobe is only as wide as the fabric's
# select". Do not empty this set again without a gate-level zero-delay run behind it.
CAPTURE_CLOCK = {'SPI0', 'SPI1', 'UART0', 'UART1', 'TIMER0', 'TIMER1',
	'I2C0', 'I2C1', 'QSPI0'}

# Memory slaves: structural hard macros, not description peripherals. The sel spelling maps
# to the macro Q net that feeds sh_rdata_mux directly, because the macro is the one-cycle
# registered read. 'rom' is the shared boot ROM at page 000, a read-only rom2k_hvt_pg.
MEMSLV = {
	'rom': 'rom_q',
	'npuram': 'npuram_q',
	'bank0': 'bank0_q', 'bank1': 'bank1_q', 'bank2': 'bank2_q', 'bank3': 'bank3_q',
}

# Page-0 slot decode in slot-numeric order. EN and RD run memory slaves first, then the
# window pages, then the slots.
PG0_SEL_ORDER = ['GPIO0', 'GPIO1', 'SPI0', 'SPI1', 'UART0', 'UART1', 'TIMER0', 'TIMER1',
	'GPIO2', 'SYSTEM', 'NPU', 'GPIO3', 'I2C0', 'I2C1']
# Native slaves living in a page-0 slot: slot-decoded like the shim peripherals above, but
# speaking the arbiter protocol directly with no shim. PWRCTRL took slot 11 (0x4B00).
PG0_NATIVE_ORDER = ['PWRCTRL']
EN_ORDER = ['rom', 'npuram', 'bank0', 'bank1', 'bank2', 'bank3', 'CLINT', 'MUTEX', 'IRQROUTER', 'PWRCTRL'] + PG0_SEL_ORDER
RD_ORDER = list(EN_ORDER)

# Polarity-shim groups: ([peripheral names], name pad)
SHIM_GROUPS = [
	(['UART0'], 15),
	(['TIMER0', 'TIMER1', 'GPIO1', 'GPIO2', 'GPIO3'], 14),
	(['SPI1', 'UART1'], 14),
	(['I2C0', 'I2C1'], 14),
	(['NPU'], 14),
	(['SYSTEM', 'GPIO0', 'SPI0'], 14),
]

# I2C1 is a config-droppable peripheral instance. The four regions below are transcribed
# verbatim from the golden master; each emitter returns them unchanged when I2C1 is present
# and degrades the I2C1 rows when it is dropped (aggregate choices become the '0' hi-Z
# idiom, muxes and declarations are removed). The two pure-verbatim
# blocks, the pad declarations and the i2c1 instance, live in
# hdl_templates/MCU.template.i2c1.vhd instead.
I2C_FABRIC_DECLS = [
	'    signal shslv_i2c0_sel,  shslv_i2c0_en   : std_logic;',
	'    signal shslv_i2c1_sel,  shslv_i2c1_en   : std_logic;',
	"    signal shslv_rd_i2c0    : std_logic := '0';",
	"    signal shslv_rd_i2c1    : std_logic := '0';",
	'    signal i2c0_sh_en_n     : std_logic;',
	'    signal i2c1_sh_en_n     : std_logic;',
	'    signal shslv_i2c0_en_q  : std_logic;',
	'    signal shslv_i2c1_en_q  : std_logic;',
	'    signal i2c0_sh_rdata_c  : std_logic_vector(31 downto 0);',
	'    signal i2c1_sh_rdata_c  : std_logic_vector(31 downto 0);',
	"    signal i2c0_sh_rdata    : std_logic_vector(31 downto 0) := (others => '0');",
	"    signal i2c1_sh_rdata    : std_logic_vector(31 downto 0) := (others => '0');",
]
GPIO2_AF1_PLANES = [
	'    afunc3_af1_out <= (',
	'        pnum_gpio2_af1_scl0 => scl0_out,',
	'        pnum_gpio2_af1_sda0 => sda0_out,',
	'        pnum_gpio2_af1_rx0  => rx0_out,',
	'        pnum_gpio2_af1_tx0  => tx0_out,',
	'        pnum_gpio2_af1_scl1 => scl1_out,',
	'        pnum_gpio2_af1_sda1 => sda1_out,',
	'        pnum_gpio2_af1_rx1  => rx1_out,',
	'        pnum_gpio2_af1_tx1  => tx1_out',
	'    );',
	'    afunc3_af1_dir <= (',
	'        pnum_gpio2_af1_scl0 => scl0_dir,',
	'        pnum_gpio2_af1_sda0 => sda0_dir,',
	'        pnum_gpio2_af1_rx0  => rx0_dir,',
	'        pnum_gpio2_af1_tx0  => tx0_dir,',
	'        pnum_gpio2_af1_scl1 => scl1_dir,',
	'        pnum_gpio2_af1_sda1 => sda1_dir,',
	'        pnum_gpio2_af1_rx1  => rx1_dir,',
	'        pnum_gpio2_af1_tx1  => tx1_dir',
	'    );',
	'    afunc3_af1_ren <= (',
	'        pnum_gpio2_af1_scl0 => scl0_ren,',
	'        pnum_gpio2_af1_sda0 => sda0_ren,',
	'        pnum_gpio2_af1_rx0  => rx0_ren,',
	'        pnum_gpio2_af1_tx0  => tx0_ren,',
	'        pnum_gpio2_af1_scl1 => scl1_ren,',
	'        pnum_gpio2_af1_sda1 => sda1_ren,',
	'        pnum_gpio2_af1_rx1  => rx1_ren,',
	'        pnum_gpio2_af1_tx1  => tx1_ren',
	'    );',
]
I2C_INPUT_MUXES = [
	'    sda0_ren_in <= p3_ren(pnum_gpio2_af1_sda0)',
	'                   when p3_afs((3 * pnum_gpio2_af1_sda0) + 2 downto 3 * pnum_gpio2_af1_sda0) = "001"',
	'                   else p2_ren(pnum_gpio1_af1_sda0)',
	'                   when p2_afs((3 * pnum_gpio1_af1_sda0) + 2 downto 3 * pnum_gpio1_af1_sda0) = "001"',
	'                   else p4_ren(pnum_gpio3_sda0);',
	'    scl0_ren_in <= p3_ren(pnum_gpio2_af1_scl0)',
	'                   when p3_afs((3 * pnum_gpio2_af1_scl0) + 2 downto 3 * pnum_gpio2_af1_scl0) = "001"',
	'                   else p2_ren(pnum_gpio1_af1_scl0)',
	'                   when p2_afs((3 * pnum_gpio1_af1_scl0) + 2 downto 3 * pnum_gpio1_af1_scl0) = "001"',
	'                   else p4_ren(pnum_gpio3_scl0);',
	'    sda1_ren_in <= p2_ren(pnum_gpio1_af1_sda1)',
	'                   when p2_afs((3 * pnum_gpio1_af1_sda1) + 2 downto 3 * pnum_gpio1_af1_sda1) = "001"',
	'                   else p3_ren(pnum_gpio2_af1_sda1)',
	'                   when p3_afs((3 * pnum_gpio2_af1_sda1) + 2 downto 3 * pnum_gpio2_af1_sda1) = "001"',
	'                   else p4_ren(pnum_gpio3_sda1);',
	'    scl1_ren_in <= p2_ren(pnum_gpio1_af1_scl1)',
	'                   when p2_afs((3 * pnum_gpio1_af1_scl1) + 2 downto 3 * pnum_gpio1_af1_scl1) = "001"',
	'                   else p3_ren(pnum_gpio2_af1_scl1)',
	'                   when p3_afs((3 * pnum_gpio2_af1_scl1) + 2 downto 3 * pnum_gpio2_af1_scl1) = "001"',
	'                   else p4_ren(pnum_gpio3_scl1);',
	'',
	'    sda0_in <= prt3_in(pnum_gpio2_af1_sda0)',
	'               when p3_afs((3 * pnum_gpio2_af1_sda0) + 2 downto 3 * pnum_gpio2_af1_sda0) = "001"',
	'               else prt2_in(pnum_gpio1_af1_sda0)',
	'               when p2_afs((3 * pnum_gpio1_af1_sda0) + 2 downto 3 * pnum_gpio1_af1_sda0) = "001"',
	'               else prt4_in(pnum_gpio3_sda0);',
	'    scl0_in <= prt3_in(pnum_gpio2_af1_scl0)',
	'               when p3_afs((3 * pnum_gpio2_af1_scl0) + 2 downto 3 * pnum_gpio2_af1_scl0) = "001"',
	'               else prt2_in(pnum_gpio1_af1_scl0)',
	'               when p2_afs((3 * pnum_gpio1_af1_scl0) + 2 downto 3 * pnum_gpio1_af1_scl0) = "001"',
	'               else prt4_in(pnum_gpio3_scl0);',
	'    sda1_in <= prt2_in(pnum_gpio1_af1_sda1)',
	'               when p2_afs((3 * pnum_gpio1_af1_sda1) + 2 downto 3 * pnum_gpio1_af1_sda1) = "001"',
	'               else prt3_in(pnum_gpio2_af1_sda1)',
	'               when p3_afs((3 * pnum_gpio2_af1_sda1) + 2 downto 3 * pnum_gpio2_af1_sda1) = "001"',
	'               else prt4_in(pnum_gpio3_sda1);',
	'    scl1_in <= prt2_in(pnum_gpio1_af1_scl1)',
	'               when p2_afs((3 * pnum_gpio1_af1_scl1) + 2 downto 3 * pnum_gpio1_af1_scl1) = "001"',
	'               else prt3_in(pnum_gpio2_af1_scl1)',
	'               when p3_afs((3 * pnum_gpio2_af1_scl1) + 2 downto 3 * pnum_gpio2_af1_scl1) = "001"',
	'               else prt4_in(pnum_gpio3_scl1);',
]
GPIO3_PRIMARY_PLANES = [
	'    afunc4_out <= (',
	'        pnum_gpio3_dtp3     => dtp3_out,',
	'        pnum_gpio3_dtp2     => dtp2_out,',
	'        pnum_gpio3_dtp1     => dtp1_out,',
	'        pnum_gpio3_dtp0     => dtp0_out,',
	'        pnum_gpio3_scl1     => scl1_out,',
	'        pnum_gpio3_sda1     => sda1_out,',
	'        pnum_gpio3_scl0     => scl0_out,',
	'        pnum_gpio3_sda0     => sda0_out',
	'    );',
	'    afunc4_dir <= (',
	'        pnum_gpio3_dtp3 => dtp3_dir,',
	'        pnum_gpio3_dtp2 => dtp2_dir,',
	'        pnum_gpio3_dtp1 => dtp1_dir,',
	'        pnum_gpio3_dtp0 => dtp0_dir,',
	'        pnum_gpio3_scl1 => scl1_dir,',
	'        pnum_gpio3_sda1 => sda1_dir,',
	'        pnum_gpio3_scl0 => scl0_dir,',
	'        pnum_gpio3_sda0 => sda0_dir',
	'    );',
	'    afunc4_ren <= (',
	'        pnum_gpio3_dtp3 => dtp3_ren,',
	'        pnum_gpio3_dtp2 => dtp2_ren,',
	'        pnum_gpio3_dtp1 => dtp1_ren,',
	'        pnum_gpio3_dtp0 => dtp0_ren,',
	'        pnum_gpio3_scl1 => scl1_ren,',
	'        pnum_gpio3_sda1 => sda1_ren,',
	'        pnum_gpio3_scl0 => scl0_ren,',
	'        pnum_gpio3_sda0 => sda0_ren',
	'    );',
]

# UART1, SPI1 and TIMER1 join I2C1 as config-droppable instances, on the same machinery:
# the mixed fixed and config regions below are transcribed verbatim from the golden master
# and degrade line by line when an instance is dropped. The pure-verbatim pad-declaration
# and instance blocks live in hdl_templates/MCU.template.{uart1,spi1,timer1}.vhd.
# The AF2-AF7 output-spread planes are not transcribed: they are emitted from the
# description's FromSpread altFuncs, which generate.py filters by configuration first, with
# SPREAD_SIG below owning the RTL signal spellings. check_mcu_vhd.py STRICT at defaults is
# the transcription proof.
# SPREAD_SIG is the shared timer, UART and SPI output pool's RTL signal spellings. Spread
# planes wire literal pin indices, and a plane slot with no surviving function reads '0'.
SPREAD_SIG = {
	'TX0': 'tx0', 'TX1': 'tx1', 'SCK1': 'sck1', 'MOSI1': 'mosi1',
	'T0CMP0': 't0_cmp0', 'T0CMP1': 't0_cmp1', 'T1CMP0': 't1_cmp0', 'T1CMP1': 't1_cmp1',
	# io slots carried by the spread planes. Their input side is a separate relocation mux,
	# RX0 in the fixed template and MISO1 in SPI1_INPUT_TAPS, keyed on the pin's PxAFS.
	'RX0': 'rx0', 'MISO1': 'miso1',
	# PWM0 outputs replace the P2.2 and P2.3 AF2 redundant timer-compare spread copies;
	# generate.py gates this on peripherals.pwm. The pwm0 and pwm1 output-alias scalars are
	# emitted in the gated PWM instance region (emitPwmInstance), and the keys are harmless
	# when PWM is off because nothing references them.
	'PWM0': 'pwm0', 'PWM1': 'pwm1',
	# OW0's open-drain DQ replaces the redundant T0CMP1 spread copy on P4.7 AF2; generate.py
	# gates this on peripherals.onewire. It is an io slot like RX0 and MISO1: the out and dir
	# planes come from the OneWire entity's OW_DQ_OUT and OW_DQ_DIR, the ren plane from the
	# pad's own PxREN preference (ow0_dq_ren, aliased in the gated OW0 instance region), and
	# the pad input is a separate AFS-keyed relocation mux there too.
	'OW_DQ': 'ow0_dq',
}
# PINMUX_FN is SPREAD_SIG's counterpart for the pin multiplexer: one row per MENU FUNCTION
# NAME that platform/common/config/pinmux.json may list, giving the RTL spelling of the four
# nets the mux needs and the output-enable policy the pad must take.
#
#   out / oen / ren   expressions PINMUX reads. `oen` is active high = DRIVE, which is the
#                     house `_dir` sense, so a peripheral that already encodes open drain as
#                     "drive low or release" (every I2C engine here) arrives push-pull and
#                     needs no policy bit.
#   in                the peripheral's pad-input net, or absent for an output-only function.
#                     PINMUX returns the pad level on this function's slot and its IDLE level
#                     on every unselected slot, and the merge below ORs or ANDs that
#                     reduction onto the net's existing relocation mux.
#   pol               'pp' push-pull (the function's own oen decides), 'in' never drives,
#                     'od' drive low only. 'od' is the block's generic third policy, for a
#                     function that presents DATA rather than a drive-low enable; no Castalia
#                     function needs it, and PINMUX_tb is what proves it.
#   idle              what the function sees while no pad selects it. '1' for every wire that
#                     idles high (a UART receive line, a released open-drain bus), so a
#                     receiver handed a constant '0' never sees a permanent start bit.
#   pull              the function wants the pad's pull resistor on whatever it asks for.
#   needs             the knob attribute that must be true, or absent for always-available.
#
# A function name in the menu file with no row here is an error, which is the check that the
# config and the RTL spellings cannot drift apart.
# The I/O PAD TERMINAL POLARITIES. They are properties of the tphn PDUW16SDGZ_G cell, not of
# any register: the signoff model (the foundry pad library's Verilog model,
# transcribed in opensource_sim/rv4th/pads_sim.vhd) drives the pad with `PAD <= I when
# OEN = '0'` and pulls the receiver with `C <= '1' when (REN = '0' and PAD = 'Z')` -- so I is
# positive logic and OEN and REN are ACTIVE LOW.
#
# These are the MemoryMap.vhd CONSTANTS, not literals, and MCU.vhd already `use`s that
# package for every RstValP*. Y28 (2026-10-13) made every pad-group emitter read them,
# because PINMUX landed with its own literals at true/true while every GPIO instance had
# always passed false/false: that inverts OEN and REN, and with every select nibble 0 =
# DISABLED at reset PINMUX asks for oe = '0', which with the generic true reaches the pad as
# OEN = '0' = DRIVE. All NPADS pads would drive pmx_out = 0 out of reset, the exact opposite
# of the high-Z-at-reset contract, with the pull enabled on every pad a function releases.
# PINMUX_tb did not see it: the bench instantiates PINMUX with its own generics and is
# self-consistent at true. Passing the constants means a second pad group cannot disagree
# with the first, and a chip whose pad cell differs moves both at once.
PAD_POL_OUT = 'PadOUTLogicLevel'
PAD_POL_OEN = 'PadDIRLogicLevel'
PAD_POL_REN = 'PadRENLogicLevel'

PINMUX_FN = {
	'UART0_TX': {'out': 'tx0_out', 'oen': 'tx0_dir', 'ren': 'tx0_ren', 'pol': 'pp', 'idle': '0'},
	'UART0_RX': {'ren': 'rx0_ren', 'in': 'rx0_in', 'pol': 'in', 'idle': '1'},
	'UART1_TX': {'out': 'tx1_out', 'oen': 'tx1_dir', 'ren': 'tx1_ren', 'pol': 'pp', 'idle': '0',
	             'needs': 'uart1'},
	'UART1_RX': {'ren': 'rx1_ren', 'in': 'rx1_in', 'pol': 'in', 'idle': '1', 'needs': 'uart1'},
	# SPI0's pad nets carry the _flash_ stem: the port doubles as the boot-flash port and the
	# SPI entity's sck/mosi/miso/cs ports are wired to sck_flash_* and friends.
	'SPI0_SCK':  {'out': 'sck_flash_out', 'oen': 'sck_flash_dir', 'ren': 'sck_flash_ren',
	              'pol': 'pp', 'idle': '0'},
	'SPI0_MOSI': {'out': 'mosi_flash_out', 'oen': 'mosi_flash_dir', 'ren': 'mosi_flash_ren',
	              'pol': 'pp', 'idle': '0'},
	'SPI0_MISO': {'ren': 'miso_flash_ren', 'in': 'miso_flash_in', 'pol': 'in', 'idle': '0'},
	'SPI0_CS':   {'out': 'cs_flash_out', 'oen': 'cs_flash_dir', 'ren': 'cs_flash_ren',
	              'pol': 'pp', 'idle': '0'},
	'SPI1_SCK':  {'out': 'sck1_out', 'oen': 'sck1_dir', 'ren': 'sck1_ren', 'pol': 'pp',
	              'idle': '0', 'needs': 'spi1'},
	'SPI1_MOSI': {'out': 'mosi1_out', 'oen': 'mosi1_dir', 'ren': 'mosi1_ren', 'pol': 'pp',
	              'idle': '0', 'needs': 'spi1'},
	'SPI1_MISO': {'ren': 'miso1_ren', 'in': 'miso1_in', 'pol': 'in', 'idle': '0',
	              'needs': 'spi1'},
	# The I2C lines arrive ALREADY open drain: _out is tied '0' and the _dir scalar is the
	# drive-low enable, so the push-pull path carries them exactly. I2C0's enable is the
	# wired-AND merge of the master and the I2C target when the target is present.
	'I2C0_SDA': {'out': 'sda0_out', 'oen': ('i2ctarget', 'sda0_dir_mrg', 'sda0_dir'),
	             'ren': 'sda0_ren', 'in': 'sda0_in', 'pol': 'pp', 'idle': '1', 'pull': True},
	'I2C0_SCL': {'out': 'scl0_out', 'oen': ('i2ctarget', 'scl0_dir_mrg', 'scl0_dir'),
	             'ren': 'scl0_ren', 'in': 'scl0_in', 'pol': 'pp', 'idle': '1', 'pull': True},
	'I2C1_SDA': {'out': 'sda1_out', 'oen': 'sda1_dir', 'ren': 'sda1_ren', 'in': 'sda1_in',
	             'pol': 'pp', 'idle': '1', 'pull': True, 'needs': 'i2c1'},
	'I2C1_SCL': {'out': 'scl1_out', 'oen': 'scl1_dir', 'ren': 'scl1_ren', 'in': 'scl1_in',
	             'pol': 'pp', 'idle': '1', 'pull': True, 'needs': 'i2c1'},
	'QSPI0_SCK': {'out': 'qspi_sck_out', 'oen': 'qspi_sck_dir', 'pol': 'pp', 'idle': '0',
	              'needs': 'qspi'},
	'QSPI0_CS':  {'out': 'qspi_cs_out', 'oen': 'qspi_cs_dir', 'pol': 'pp', 'idle': '0',
	              'needs': 'qspi'},
}
for _b in range(4):
	PINMUX_FN['QSPI0_IO' + str(_b)] = {
		'out': 'qspi_io_out(%d)' % _b, 'oen': 'qspi_io_dir(%d)' % _b,
		'in': 'qspi_io_in', 'inbit': _b, 'pol': 'pp', 'idle': '0', 'needs': 'qspi'}
# The GPIO mirrors. A pmx pad selecting GPIO<p>_<b> repeats port p+1 bit b's OUTPUT level,
# direction and resistor enable; the port keeps reading its own DEDICATED pad, so there is no
# input row and no pin interrupt on the pmx pad. PMXIN is how the pmx pad is read.
for _p in range(6):
	for _b in range(8):
		PINMUX_FN['GPIO%d_%d' % (_p, _b)] = {
			'out': 'p%d_out(%d)' % (_p + 1, _b), 'oen': 'p%d_dir(%d)' % (_p + 1, _b),
			'ren': 'p%d_ren(%d)' % (_p + 1, _b), 'pol': 'pp', 'idle': '0'}

# The pad-input nets PINMUX may merge onto, with their width and the reduction. A net listed
# here has exactly ONE concurrent assignment in the generated entity; the emitter renames that
# assignment's target to <net>_home and drives <net> from the reduction, so with the pin mux
# absent not one character of the file moves. `bits` is the per-bit spelling a vector net is
# assigned in (qspi_io_in(0) <= ... through (3)), or None for a scalar.
PINMUX_MERGE = {
	'rx0_in':        {'width': 1, 'idle': '1', 'bits': None},
	'rx1_in':        {'width': 1, 'idle': '1', 'bits': None},
	'miso_flash_in': {'width': 1, 'idle': '0', 'bits': None},
	'miso1_in':      {'width': 1, 'idle': '0', 'bits': None},
	'sda0_in':       {'width': 1, 'idle': '1', 'bits': None},
	'scl0_in':       {'width': 1, 'idle': '1', 'bits': None},
	'sda1_in':       {'width': 1, 'idle': '1', 'bits': None},
	'scl1_in':       {'width': 1, 'idle': '1', 'bits': None},
	'qspi_io_in':    {'width': 4, 'idle': '0', 'bits': 4},
}

MOVER_FABRIC_DECLS = [
	'    signal shslv_tim0_sel,  shslv_tim0_en   : std_logic;',
	'    signal shslv_tim1_sel,  shslv_tim1_en   : std_logic;',
	'    signal shslv_gpio1_sel, shslv_gpio1_en  : std_logic;',
	'    signal shslv_gpio2_sel, shslv_gpio2_en  : std_logic;',
	'    signal shslv_gpio3_sel, shslv_gpio3_en  : std_logic;',
	"    signal shslv_rd_tim0    : std_logic := '0';",
	"    signal shslv_rd_tim1    : std_logic := '0';",
	"    signal shslv_rd_gpio1   : std_logic := '0';",
	"    signal shslv_rd_gpio2   : std_logic := '0';",
	"    signal shslv_rd_gpio3   : std_logic := '0';",
	'    signal tim0_sh_en_n     : std_logic;',
	'    signal tim1_sh_en_n     : std_logic;',
	'    signal shslv_tim0_en_q  : std_logic;',
	'    signal shslv_tim1_en_q  : std_logic;',
	'    signal gpio1_sh_en_n    : std_logic;',
	'    signal gpio2_sh_en_n    : std_logic;',
	'    signal gpio3_sh_en_n    : std_logic;',
	'    signal tim0_sh_rdata    : std_logic_vector(31 downto 0);',
	'    signal tim1_sh_rdata    : std_logic_vector(31 downto 0);',
	'    signal tim0_clk_req     : std_logic_vector(2 downto 0);',
	'    signal tim1_clk_req     : std_logic_vector(2 downto 0);',
	'    signal gpio1_sh_rdata   : std_logic_vector(31 downto 0);',
	'    signal gpio2_sh_rdata   : std_logic_vector(31 downto 0);',
	'    signal gpio3_sh_rdata   : std_logic_vector(31 downto 0);',
	'    signal shslv_spi1_sel,  shslv_spi1_en   : std_logic;',
	'    signal shslv_uart1_sel, shslv_uart1_en  : std_logic;',
	"    signal shslv_rd_spi1    : std_logic := '0';",
	"    signal shslv_rd_uart1   : std_logic := '0';",
	'    signal spi1_sh_en_n     : std_logic;',
	'    signal uart1_sh_en_n    : std_logic;',
	'    signal shslv_spi1_en_q  : std_logic;',
	'    signal shslv_uart1_en_q : std_logic;',
	'    signal spi1_sh_rdata    : std_logic_vector(31 downto 0);',
	'    signal uart1_sh_rdata   : std_logic_vector(31 downto 0);',
]
SPI1_INPUT_TAPS = [
	'    cs1_in   <= prt2_in(pnum_gpio1_cs1);',
	'    miso1_in <= prt4_in(6)',
	'                when p4_afs((3 * 6) + 2 downto 3 * 6) = "111"',
	'                else prt2_in(pnum_gpio1_miso1);',
	'    mosi1_in <= prt2_in(pnum_gpio1_mosi1);',
	'    sck1_in  <= prt2_in(pnum_gpio1_sck1);',
	'    sck1_ren_in <= p2_ren(pnum_gpio1_sck1);',
	'    mosi1_ren_in <= p2_ren(pnum_gpio1_mosi1);',
	'    miso1_ren_in <= p4_ren(6)',
	'                    when p4_afs((3 * 6) + 2 downto 3 * 6) = "111"',
	'                    else p2_ren(pnum_gpio1_miso1);',
]
UART1_INPUT_MUXES = [
	'    tx1_ren_in <= p3_ren(pnum_gpio2_af1_tx1)',
	'                  when p3_afs((3 * pnum_gpio2_af1_tx1) + 2 downto 3 * pnum_gpio2_af1_tx1) = "001"',
	'                  else p2_ren(pnum_gpio1_tx1);',
	'    rx1_ren_in <= p3_ren(pnum_gpio2_af1_rx1)',
	'                  when p3_afs((3 * pnum_gpio2_af1_rx1) + 2 downto 3 * pnum_gpio2_af1_rx1) = "001"',
	'                  else p2_ren(pnum_gpio1_rx1);',
	'    rx1_in <= prt3_in(pnum_gpio2_af1_rx1)',
	'              when p3_afs((3 * pnum_gpio2_af1_rx1) + 2 downto 3 * pnum_gpio2_af1_rx1) = "001"',
	'              else prt2_in(pnum_gpio1_rx1);',
]
GPIO1_PRIMARY_PLANES = [
	'    afunc2_out <= (',
	'        pnum_gpio1_rx1 => rx1_out,',
	'        pnum_gpio1_tx1 => tx1_out,',
	'        pnum_gpio1_rx0 => rx0_out,',
	'        pnum_gpio1_tx0 => tx0_out,',
	'        pnum_gpio1_sck1 => sck1_out,',
	'        pnum_gpio1_mosi1 => mosi1_out,',
	'        pnum_gpio1_miso1 => miso1_out,',
	'        0 => p2_out(0)',
	'    );',
	'    afunc2_dir <= (',
	'        pnum_gpio1_rx1 => rx1_dir,',
	'        pnum_gpio1_tx1 => tx1_dir,',
	'        pnum_gpio1_rx0 => rx0_dir,',
	'        pnum_gpio1_tx0 => tx0_dir,',
	'        pnum_gpio1_sck1 => sck1_dir,',
	'        pnum_gpio1_mosi1 => mosi1_dir,',
	'        pnum_gpio1_miso1 => miso1_dir,',
	'        0 => p2_dir(0)',
	'    );',
	'    afunc2_ren <= (',
	'        pnum_gpio1_rx1 => rx1_ren,',
	'        pnum_gpio1_tx1 => tx1_ren,',
	'        pnum_gpio1_rx0 => rx0_ren,',
	'        pnum_gpio1_tx0 => tx0_ren,',
	'        pnum_gpio1_sck1 => sck1_ren,',
	'        pnum_gpio1_mosi1 => mosi1_ren,',
	'        pnum_gpio1_miso1 => miso1_ren,',
	'        0 => p2_ren(0)',
	'    );',
]
GPIO1_AF1_PLANES = [
	'    afunc2_af1_out <= (',
	'        pnum_gpio1_af1_scl0 => scl0_out,',
	'        pnum_gpio1_af1_sda0 => sda0_out,',
	'        pnum_gpio1_af1_scl1 => scl1_out,',
	'        pnum_gpio1_af1_sda1 => sda1_out,',
	'        pnum_gpio1_af1_t1_cmp1 => t1_cmp1_out,',
	'        pnum_gpio1_af1_t1_cmp0 => t1_cmp0_out,',
	'        pnum_gpio1_af1_t0_cmp1 => t0_cmp1_out,',
	'        pnum_gpio1_af1_t0_cmp0 => t0_cmp0_out',
	'    );',
	'    afunc2_af1_dir <= (',
	'        pnum_gpio1_af1_scl0 => scl0_dir,',
	'        pnum_gpio1_af1_sda0 => sda0_dir,',
	'        pnum_gpio1_af1_scl1 => scl1_dir,',
	'        pnum_gpio1_af1_sda1 => sda1_dir,',
	'        pnum_gpio1_af1_t1_cmp1 => t1_cmp1_dir,',
	'        pnum_gpio1_af1_t1_cmp0 => t1_cmp0_dir,',
	'        pnum_gpio1_af1_t0_cmp1 => t0_cmp1_dir,',
	'        pnum_gpio1_af1_t0_cmp0 => t0_cmp0_dir',
	'    );',
	'    afunc2_af1_ren <= (',
	'        pnum_gpio1_af1_scl0 => scl0_ren,',
	'        pnum_gpio1_af1_sda0 => sda0_ren,',
	'        pnum_gpio1_af1_scl1 => scl1_ren,',
	'        pnum_gpio1_af1_sda1 => sda1_ren,',
	'        pnum_gpio1_af1_t1_cmp1 => t1_cmp1_ren,',
	'        pnum_gpio1_af1_t1_cmp0 => t1_cmp0_ren,',
	'        pnum_gpio1_af1_t0_cmp1 => t0_cmp1_ren,',
	'        pnum_gpio1_af1_t0_cmp0 => t0_cmp0_ren',
	'    );',
]
GPIO2_TIMER_MUXES = [
	'    t0_cmp0_ren_in  <= p2_ren(pnum_gpio1_af1_t0_cmp0)',
	'                       when p2_afs((3 * pnum_gpio1_af1_t0_cmp0) + 2 downto 3 * pnum_gpio1_af1_t0_cmp0) = "001"',
	'                       else p4_ren(pnum_gpio3_af1_t0_cmp0)',
	'                       when p4_afs((3 * pnum_gpio3_af1_t0_cmp0) + 2 downto 3 * pnum_gpio3_af1_t0_cmp0) = "001"',
	'                       else p3_ren(pnum_gpio2_t0_cmp0);',
	'    t0_cmp1_ren_in  <= p2_ren(pnum_gpio1_af1_t0_cmp1)',
	'                       when p2_afs((3 * pnum_gpio1_af1_t0_cmp1) + 2 downto 3 * pnum_gpio1_af1_t0_cmp1) = "001"',
	'                       else p4_ren(pnum_gpio3_af1_t0_cmp1)',
	'                       when p4_afs((3 * pnum_gpio3_af1_t0_cmp1) + 2 downto 3 * pnum_gpio3_af1_t0_cmp1) = "001"',
	'                       else p3_ren(pnum_gpio2_t0_cmp1);',
	'    t1_cmp0_ren_in  <= p2_ren(pnum_gpio1_af1_t1_cmp0)',
	'                       when p2_afs((3 * pnum_gpio1_af1_t1_cmp0) + 2 downto 3 * pnum_gpio1_af1_t1_cmp0) = "001"',
	'                       else p4_ren(pnum_gpio3_af1_t1_cmp0)',
	'                       when p4_afs((3 * pnum_gpio3_af1_t1_cmp0) + 2 downto 3 * pnum_gpio3_af1_t1_cmp0) = "001"',
	'                       else p3_ren(pnum_gpio2_t1_cmp0);',
	'    t1_cmp1_ren_in  <= p2_ren(pnum_gpio1_af1_t1_cmp1)',
	'                       when p2_afs((3 * pnum_gpio1_af1_t1_cmp1) + 2 downto 3 * pnum_gpio1_af1_t1_cmp1) = "001"',
	'                       else p4_ren(pnum_gpio3_af1_t1_cmp1)',
	'                       when p4_afs((3 * pnum_gpio3_af1_t1_cmp1) + 2 downto 3 * pnum_gpio3_af1_t1_cmp1) = "001"',
	'                       else p3_ren(pnum_gpio2_t1_cmp1);',
	'',
	'    t0_cap0_in      <= prt4_in(pnum_gpio3_af1_t0_cap0)',
	'                       when p4_afs((3 * pnum_gpio3_af1_t0_cap0) + 2 downto 3 * pnum_gpio3_af1_t0_cap0) = "001"',
	'                       else prt3_in(pnum_gpio2_t0_cap0);',
	'    t0_cap1_in      <= prt4_in(pnum_gpio3_af1_t0_cap1)',
	'                       when p4_afs((3 * pnum_gpio3_af1_t0_cap1) + 2 downto 3 * pnum_gpio3_af1_t0_cap1) = "001"',
	'                       else prt3_in(pnum_gpio2_t0_cap1);',
	'    t1_cap0_in      <= prt4_in(pnum_gpio3_af1_t1_cap0)',
	'                       when p4_afs((3 * pnum_gpio3_af1_t1_cap0) + 2 downto 3 * pnum_gpio3_af1_t1_cap0) = "001"',
	'                       else prt3_in(pnum_gpio2_t1_cap0);',
	'    t1_cap1_in      <= prt4_in(pnum_gpio3_af1_t1_cap1)',
	'                       when p4_afs((3 * pnum_gpio3_af1_t1_cap1) + 2 downto 3 * pnum_gpio3_af1_t1_cap1) = "001"',
	'                       else prt3_in(pnum_gpio2_t1_cap1);',
	'    t0_cap0_ren_in  <= p4_ren(pnum_gpio3_af1_t0_cap0)',
	'                       when p4_afs((3 * pnum_gpio3_af1_t0_cap0) + 2 downto 3 * pnum_gpio3_af1_t0_cap0) = "001"',
	'                       else p3_ren(pnum_gpio2_t0_cap0);',
	'    t1_cap0_ren_in  <= p4_ren(pnum_gpio3_af1_t1_cap0)',
	'                       when p4_afs((3 * pnum_gpio3_af1_t1_cap0) + 2 downto 3 * pnum_gpio3_af1_t1_cap0) = "001"',
	'                       else p3_ren(pnum_gpio2_t1_cap0);',
	'    t0_cap1_ren_in  <= p4_ren(pnum_gpio3_af1_t0_cap1)',
	'                       when p4_afs((3 * pnum_gpio3_af1_t0_cap1) + 2 downto 3 * pnum_gpio3_af1_t0_cap1) = "001"',
	'                       else p3_ren(pnum_gpio2_t0_cap1);',
	'    t1_cap1_ren_in  <= p4_ren(pnum_gpio3_af1_t1_cap1)',
	'                       when p4_afs((3 * pnum_gpio3_af1_t1_cap1) + 2 downto 3 * pnum_gpio3_af1_t1_cap1) = "001"',
	'                       else p3_ren(pnum_gpio2_t1_cap1);',
]
GPIO2_PRIMARY_PLANES = [
	'    afunc3_out <= (',
	'        pnum_gpio2_t1_cap1 => t1_cap1_out,',
	'        pnum_gpio2_t1_cap0 => p3_out(pnum_gpio2_t1_cap0),',
	'        pnum_gpio2_t1_cmp1 => t1_cmp1_out,',
	'        pnum_gpio2_t1_cmp0 => t1_cmp0_out,',
	'        pnum_gpio2_t0_cap1 => t0_cap1_out,',
	'        pnum_gpio2_t0_cap0 => p3_out(pnum_gpio2_t0_cap0),',
	'        pnum_gpio2_t0_cmp1 => t0_cmp1_out,',
	'        pnum_gpio2_t0_cmp0 => t0_cmp0_out',
	'    );',
	'    afunc3_dir <= (',
	'        pnum_gpio2_t1_cap1 => t1_cap1_dir,',
	'        pnum_gpio2_t1_cap0 => t1_cap0_dir,',
	'        pnum_gpio2_t1_cmp1 => t1_cmp1_dir,',
	'        pnum_gpio2_t1_cmp0 => t1_cmp0_dir,',
	'        pnum_gpio2_t0_cap1 => t0_cap1_dir,',
	'        pnum_gpio2_t0_cap0 => t0_cap0_dir,',
	'        pnum_gpio2_t0_cmp1 => t0_cmp1_dir,',
	'        pnum_gpio2_t0_cmp0 => t0_cmp0_dir',
	'    );',
	'    afunc3_ren <= (',
	'        pnum_gpio2_t1_cap1 => t1_cap1_ren,',
	'        pnum_gpio2_t1_cap0 => t1_cap0_ren,',
	'        pnum_gpio2_t1_cmp1 => t1_cmp1_ren,',
	'        pnum_gpio2_t1_cmp0 => t1_cmp0_ren,',
	'        pnum_gpio2_t0_cap1 => t0_cap1_ren,',
	'        pnum_gpio2_t0_cap0 => t0_cap0_ren,',
	'        pnum_gpio2_t0_cmp1 => t0_cmp1_ren,',
	'        pnum_gpio2_t0_cmp0 => t0_cmp0_ren',
	'    );',
]
GPIO3_AF1_PLANES = [
	'    afunc4_af1_out <= (',
	'        pnum_gpio3_af1_t1_cmp1 => t1_cmp1_out,',
	'        pnum_gpio3_af1_t1_cmp0 => t1_cmp0_out,',
	'        pnum_gpio3_af1_t0_cmp1 => t0_cmp1_out,',
	'        pnum_gpio3_af1_t0_cmp0 => t0_cmp0_out,',
	"        pnum_gpio3_af1_t1_cap1 => '0',",
	"        pnum_gpio3_af1_t1_cap0 => '0',",
	"        pnum_gpio3_af1_t0_cap1 => '0',",
	"        pnum_gpio3_af1_t0_cap0 => '0'",
	'    );',
	'    afunc4_af1_dir <= (',
	'        pnum_gpio3_af1_t1_cmp1 => t1_cmp1_dir,',
	'        pnum_gpio3_af1_t1_cmp0 => t1_cmp0_dir,',
	'        pnum_gpio3_af1_t0_cmp1 => t0_cmp1_dir,',
	'        pnum_gpio3_af1_t0_cmp0 => t0_cmp0_dir,',
	'        pnum_gpio3_af1_t1_cap1 => t1_cap1_dir,',
	'        pnum_gpio3_af1_t1_cap0 => t1_cap0_dir,',
	'        pnum_gpio3_af1_t0_cap1 => t0_cap1_dir,',
	'        pnum_gpio3_af1_t0_cap0 => t0_cap0_dir',
	'    );',
	'    afunc4_af1_ren <= (',
	'        pnum_gpio3_af1_t1_cmp1 => t1_cmp1_ren,',
	'        pnum_gpio3_af1_t1_cmp0 => t1_cmp0_ren,',
	'        pnum_gpio3_af1_t0_cmp1 => t0_cmp1_ren,',
	'        pnum_gpio3_af1_t0_cmp0 => t0_cmp0_ren,',
	'        pnum_gpio3_af1_t1_cap1 => t1_cap1_ren,',
	'        pnum_gpio3_af1_t1_cap0 => t1_cap0_ren,',
	'        pnum_gpio3_af1_t0_cap1 => t0_cap1_ren,',
	'        pnum_gpio3_af1_t0_cap0 => t0_cap0_ren',
	'    );',
]
ANALOG_TIE_OFFS = [
	"    t0_cap1_out <= '0';",
	"    t1_cap1_out <= '0';",
	"    dtp0_out <= '0';  dtp0_dir <= '0';  dtp0_ren <= '0';",
	"    dtp1_out <= '0';  dtp1_dir <= '0';  dtp1_ren <= '0';",
	"    dtp2_out <= '0';  dtp2_dir <= '0';  dtp2_ren <= '0';",
	"    dtp3_out <= '0';  dtp3_dir <= '0';  dtp3_ren <= '0';",
]

# Page-0 slot 12 (0x4C00) is shared real estate. Under geo['afeStubs'] the four AFE register
# stubs and the shared EIS engine stub occupy it, transcribed verbatim below; under
# geo['qspi'] the QSPI0 controller claims the slot instead. The two are mutually exclusive.
# The AFE declaration and instance blocks are emitted by emitSlot12Decls and
# emitSlot12Instances, at the --@GEN:slot12-decls@ and slot12-instances@ markers.
AFE_SLOT12_DECLS = [
	'    signal shslv_afe_sel    : std_logic;',
	'    signal shslv_afe0_sel,  shslv_afe0_en  : std_logic;',
	'    signal shslv_afe1_sel,  shslv_afe1_en  : std_logic;',
	'    signal shslv_afe2_sel,  shslv_afe2_en  : std_logic;',
	'    signal shslv_afe3_sel,  shslv_afe3_en  : std_logic;',
	'    signal shslv_eis_sel,   shslv_eis_en   : std_logic;',
	"    signal shslv_rd_afe0    : std_logic := '0';",
	"    signal shslv_rd_afe1    : std_logic := '0';",
	"    signal shslv_rd_afe2    : std_logic := '0';",
	"    signal shslv_rd_afe3    : std_logic := '0';",
	"    signal shslv_rd_eis     : std_logic := '0';",
	'    signal afe0_rdata       : std_logic_vector(31 downto 0);',
	'    signal afe1_rdata       : std_logic_vector(31 downto 0);',
	'    signal afe2_rdata       : std_logic_vector(31 downto 0);',
	'    signal afe3_rdata       : std_logic_vector(31 downto 0);',
	'    signal eis_rdata        : std_logic_vector(31 downto 0);',
	'    signal afe_eis_irq      : std_logic_vector(4 downto 0);',
]
AFE_SLOT12_INSTANCES = [
	'    afe0: entity work.afe_stub',
	'        generic map (OWNER_HART => 0)',
	'        port map (clk => mclk, resetn => resetn, en => shslv_afe0_en,',
	'            we => sh_we, addr => sh_addr(3 downto 0), wdata => sh_wdata,',
	'            master => sh_master, rdata => afe0_rdata, irq => afe_eis_irq(0));',
	'    afe1: entity work.afe_stub',
	'        generic map (OWNER_HART => 1)',
	'        port map (clk => mclk, resetn => resetn, en => shslv_afe1_en,',
	'            we => sh_we, addr => sh_addr(3 downto 0), wdata => sh_wdata,',
	'            master => sh_master, rdata => afe1_rdata, irq => afe_eis_irq(1));',
	'    afe2: entity work.afe_stub',
	'        generic map (OWNER_HART => 2)',
	'        port map (clk => mclk, resetn => resetn, en => shslv_afe2_en,',
	'            we => sh_we, addr => sh_addr(3 downto 0), wdata => sh_wdata,',
	'            master => sh_master, rdata => afe2_rdata, irq => afe_eis_irq(2));',
	'    afe3: entity work.afe_stub',
	'        generic map (OWNER_HART => 3)',
	'        port map (clk => mclk, resetn => resetn, en => shslv_afe3_en,',
	'            we => sh_we, addr => sh_addr(3 downto 0), wdata => sh_wdata,',
	'            master => sh_master, rdata => afe3_rdata, irq => afe_eis_irq(3));',
	'    eis0: entity work.afe_stub',
	'        generic map (OWNER_HART => 0)',
	'        port map (clk => mclk, resetn => resetn, en => shslv_eis_en,',
	'            we => sh_we, addr => sh_addr(3 downto 0), wdata => sh_wdata,',
	'            master => sh_master, rdata => eis_rdata, irq => afe_eis_irq(4));',
]

# Memory-bus port-map specs per instance. Fields:
#   periph   : description peripheral name
#   ports    : port names in the RTL's order for this component type
#   width    : port-name column width (component-type formatting)
#   trailing : per-line trailing-space flags matching the RTL formatting, or None
#   style    : 'i2c' or 'npu', the two components with their own port names
BUS_ORDER_A = ['clk_mem', 'en_mem', 'wen', 'addr_periph', 'write_data', 'read_data']	# SYSTEM/UART/TIMER
BUS_ORDER_B = ['clk_mem', 'en', 'wen', 'write_data', 'read_data', 'addr_periph']	# GPIO
BUS_ORDER_C = ['clk_mem', 'en_mem', 'wen', 'write_data', 'read_data', 'addr_periph']	# SPI
BUS_SPECS = {
	'system0': {'periph': 'SYSTEM', 'ports': BUS_ORDER_A, 'width': 14, 'trailing': None},
	'gpio0':   {'periph': 'GPIO0', 'ports': BUS_ORDER_B, 'width': 16, 'trailing': None},
	'gpio1':   {'periph': 'GPIO1', 'ports': BUS_ORDER_B, 'width': 16, 'trailing': None},
	'gpio2':   {'periph': 'GPIO2', 'ports': BUS_ORDER_B, 'width': 16, 'trailing': None},
	'gpio3':   {'periph': 'GPIO3', 'ports': BUS_ORDER_B, 'width': 16, 'trailing': None},
	'spi0':    {'periph': 'SPI0', 'ports': BUS_ORDER_C, 'width': 16, 'trailing': None},
	'spi1':    {'periph': 'SPI1', 'ports': BUS_ORDER_C, 'width': 16, 'trailing': None},
	'uart0':   {'periph': 'UART0', 'ports': BUS_ORDER_A, 'width': 12, 'trailing': None},
	'uart1':   {'periph': 'UART1', 'ports': BUS_ORDER_A, 'width': 12, 'trailing': None},
	'i2c0':    {'periph': 'I2C0', 'ports': None, 'width': None, 'trailing': None, 'style': 'i2c'},
	'i2c1':    {'periph': 'I2C1', 'ports': None, 'width': None, 'trailing': None, 'style': 'i2c'},
	'timer0':  {'periph': 'TIMER0', 'ports': BUS_ORDER_A, 'width': 13, 'trailing': None},
	'timer1':  {'periph': 'TIMER1', 'ports': BUS_ORDER_A, 'width': 13, 'trailing': None},
	'npu0':    {'periph': 'NPU', 'ports': None, 'width': None, 'trailing': None, 'style': 'npu'},
}

# Shared-window geometry: the peripheral window at 0x4000, page 0 being the 16
# legacy-numbered slots and pages 1-3 CLINT, MUTEX and IRQROUTER.
SHARED_WINDOW_BASE = 0x4000
SHARED_SLOT_SIZE = 0x100
CLINT_BASE = 0x5000
MUTEX_BASE = 0x6000
IRQROUTER_BASE = 0x7000


class McuVhdEmitter():
	def __init__(self, gen, npuBlocks=None, i2c1Blocks=None, uart1Blocks=None,
			spi1Blocks=None, timer1Blocks=None):
		self.gen = gen
		self.periphsByName = {}
		for p in gen.Peripherals:
			self.periphsByName[p.Name] = p
		self.slotSpelling = gen.McuMpCompat['periphSlotSpelling']
		self.irqVectors = gen.McuMpCompat['irqVectors']

		# Shared-window geometry: SH_AW, bank count and NPU presence drive the memory-slave
		# regions.
		geo = getattr(gen, 'McuMpGeometry', None) or {}
		self.shAw = geo.get('shAw', 15)
		# Orchestrator presence. False = no orchestrator, and every orchestrator-aware emitter
		# degenerates to its pre-orchestrator form, which check_mcu_vhd.py STRICT grades.
		# True = hart 0 is the always-on soft orchestrator: the same hart-0 instance region and
		# the same wiring bundle (flash quartet, sleep_cpu, trap_out, pgen_mem(1), a0, arbiter
		# slice 0, no pd_* row, no clamps), but bound to `entity work.orch_tile` instead of
		# `hart_tile`, and harts 1..numHarts-1 become fully uniform channel tiles. There is no
		# index to carry: the orchestrator is always hart 0.
		self.orch = bool(geo.get('orchestrator', False))
		# The read-only TCM apertures: byte base per hart, or [] when there are none. Their
		# presence is what widens SH_AW to 16 and adds the aperture slaves. The emitters key on
		# this list rather than on self.orch, so "is there an aperture fabric" has one answer.
		self.tcmWindows = list(geo.get('tcmWindows', []))
		self.banks = geo.get('sharedRamBanks', 4)
		self.npu = geo.get('npu', True)
		self.npuBlocks = npuBlocks or {}
		# Droppable second I2C instance: window slot 15, vectors 70-82, SDA1/SCL1 pads.
		self.i2c1 = geo.get('i2c1', True)
		self.i2c1Blocks = i2c1Blocks or {}
		# Droppable UART1, SPI1 and TIMER1 instances: window slots 5, 3 and 7, vectors 52-54,
		# 11-12 and 22-27; primaries on P2.6/7, P2.0-3 and P3.4-7.
		self.uart1 = geo.get('uart1', True)
		self.uart1Blocks = uart1Blocks or {}
		self.spi1 = geo.get('spi1', True)
		self.spi1Blocks = spi1Blocks or {}
		self.timer1 = geo.get('timer1', True)
		self.timer1Blocks = timer1Blocks or {}
		# Page-0 slot 12 (0x4C00) occupant: afeStubs gives the four AFE stubs and the shared EIS
		# engine stub, qspi gives the QSPI0 controller. Mutually exclusive, since both decode
		# slot 12.
		self.afeStubs = geo.get('afeStubs', True)
		self.qspi = geo.get('qspi', False)
		if self.afeStubs and self.qspi:
			raise Exception('MCU.vhd emitter: afeStubs and qspi both claim page-0 slot 12')
		# I3C0 in mutex-page (page 2) sub-slot 1 at 0x6100. When set, the mutex-bank decode is
		# tightened to sub-slot 0 (0x6000-0x60FF) and a page-2 sub-decode plus the I3C0 shim and
		# instance are hand-emitted. I3C0 is not a page-0 shim peripheral, so it lives outside
		# shslv, pg0SelOrder and rdOrder: its rd-sel, rdata-mux and enable are emitted in explicit
		# self.i3c blocks, on the AFE-stub precedent.
		self.i3c = geo.get('i3c', False)
		# An out-of-tree overlay reads its own knobs out of the same geometry dict every emitter
		# here reads, so entity, memory map and testbench cannot disagree about what was built.
		# With no overlay every overlay entry point below returns nothing. See python/overlay.py.
		import overlay as _ovl
		self.overlay = _ovl
		_ovl.call('mcuInit', emitter=self, geo=geo)
		# NFC0 in mutex-page sub-slot 2 at 0x6200, the same shape as I3C0: a native slave outside
		# the page-0 shim fabric, with a hand-emitted sub-decode, shim and instance under
		# self.nfc. When either I3C or NFC is present the mutex-bank decode tightens to sub-slot 0.
		self.nfc = geo.get('nfc', False)
		# RTC0 in mutex-page sub-slot 5 at 0x6500, the same native-slave shape as I3C0, NFC0,
		# GPIO4 and GPIO5, with a hand-emitted sub-decode, shim and instance under self.rtc, but
		# on a plain raw-strobe en shim: no falling_edge(EnMemPeriph) pre-latch and no
		# CAPTURE_CLOCK en_q. It is the first library block clean of both.
		self.rtc = geo.get('rtc', False)
		# PWM0 in mutex-page sub-slot 6 at 0x6600, the same native-slave shape as RTC0 on a plain
		# raw-strobe en shim. Zero input pins: the two outputs pwm_out(0) and (1) are aliased into
		# the AF spread at P2.2 and P2.3 AF2, and when PWM is off those two slots keep their
		# T0CMP0 and T0CMP1 copies.
		self.pwm = geo.get('pwm', False)
		# OW0, the 1-Wire master, in mutex-page sub-slot 7 at 0x6700, the same native-slave shape
		# as RTC0 and PWM0 on a plain raw-strobe en shim. One pad: DQ on P4.7/GPIO31 AF2,
		# open-drain, rstREN=1, through the replaced-spread-slot mechanism. The out, dir and ren
		# planes fall out of the GPIO3 AF spread emitter via SPREAD_SIG['OW_DQ'], and the pad input
		# mux and the ren alias are emitted with the gated instance. When OneWire is off the P4.7
		# AF2 slot keeps its T0CMP1 spread copy.
		self.onewire = geo.get('onewire', False)
		# Field-powered mode. True wires pwr0's supervision inputs (pgood_pad => prt6_in(7),
		# strap_pad => prt6_in(6), field_detect => nfc0_field_detect or '0'); False ties all three
		# inert at '1', '0', '0'. The pgood_rstn and hart0_rstn declarations and the reset folds
		# are emitted unconditionally, because a tied gate is stuck released and therefore a
		# provable no-op; only the pwr0 port-map ties vary. Independent of every other knob.
		self.fieldpower = geo.get('fieldPower', True)
		# DMA0 in mutex-page sub-slot 8 at 0x6800, the same native-slave shape as RTC0, PWM0 and
		# OW0: hand-decoded SEL on a plain raw-strobe en shim. Unlike every other library block
		# DMA0 is also an arbiter master, the first new master since the four harts: self.dma
		# widens the shared fabric from N=numHarts to N=numHarts+1, with the DMA at master index
		# numHarts, the last slice. See nMasters(), masterW() and the arb_*, mp_arbiter,
		# resv_unit, mutex_bank and irq_router emitters below. dmaChannels, 2 or 4, is the DMA
		# entity's NCH generic; the register map is the 4-channel superset regardless.
		self.dma = geo.get('dma', False)
		self.dmaChannels = geo.get('dmaChannels', 4)
		if self.dma and self.dmaChannels not in (2, 4):
			raise Exception('MCU.vhd emitter: dmaChannels must be 2 or 4, got ' + str(self.dmaChannels))
		# I2CT0, the hardware-autonomous I2C target, in mutex-page sub-slot 10 at 0x6A00, the same
		# native-slave shape as RTC0, PWM0 and OW0 on a plain raw-strobe en shim. No new pins:
		# I2CT0 shares I2C0's SDA0/SCL0 pad planes. The instance fans out the existing sda0_in and
		# scl0_in inputs to its SDA_IN and SCL_IN, and drives the new open-drain DIR scalars
		# i2ct0_sda_dir and i2ct0_scl_dir from its SDA_DIR and SCL_DIR ports. The wired-AND merge
		# of those into the sda0 and scl0 DIR planes is a separate shared-RTL edit, so those
		# scalars are consumed nowhere in this emitter and an unused-signal state is expected.
		self.i2ctarget = geo.get('i2ctarget', False)
		# TRNG0, the ring-oscillator entropy source and harvest engine, in mutex-page sub-slot 9
		# at 0x6900, the same native-slave shape as RTC0, PWM0, OW0, DMA0 and I2CT0 on a plain
		# raw-strobe en shim. Zero pins: the entropy source is a sibling instance, u_ro
		# (TrngRoEnsemble), wired through trng0's ro_enable, ro_sel and ro_sclk outputs and ro_raw
		# input, not a pad group. trngRings, 4 or 8, is the shared NRO generic for both trng0 and
		# u_ro, and the register map is NRO-invariant.
		# The Debug Module is assembly level on the always-on mclk, gated by debug.enable, and is
		# the second new arbiter master after the DMA. The same knob carries the JTAG DTM (dtm0).
		# testPorts.rawDmi adds the DM's own ports to the entity.
		self.debug = geo.get('debug', False)
		self.rawDmi = geo.get('rawDmi', False)
		self.a0Ports = geo.get('a0Ports', False)
		# The config file's chipName, never the CHIP_NAME environment override, which is
		# documentation-only. One half of the IDCODE chip-identity discriminator in jtagIdcode().
		self.chipNameConfigured = geo.get('chipNameConfigured', '')
		# PINMUX, IRQ-router page top quarter at 0x7C00. pinmuxMenu is already compacted by
		# configuration in generate.py, so len(menu[p]) IS pad p's MENU_LEN nibble.
		self.pinmux = geo.get('pinmux', False)
		self.pinmuxPads = geo.get('pinmuxPads', 0)
		self.pinmuxMaxMenu = geo.get('pinmuxMaxMenu', 8)
		self.pinmuxMenu = list(geo.get('pinmuxMenu', []))
		self.pinmuxPadPrefix = geo.get('pinmuxPadPrefix', 'pmx')
		if self.pinmux:
			if not 8 <= self.pinmuxPads <= 120:
				raise Exception('mcu_vhd: pinmuxPads is %r; the knob allows 8 to 120'
				                % (self.pinmuxPads,))
			if not 1 <= self.pinmuxMaxMenu <= 15:
				raise Exception('mcu_vhd: pinmuxMaxMenu is %r; a select field is one nibble, '
				                'so 1 to 15' % (self.pinmuxMaxMenu,))
			if len(self.pinmuxMenu) != self.pinmuxPads:
				raise Exception('mcu_vhd: pinmuxMenu has %d rows for %d pads'
				                % (len(self.pinmuxMenu), self.pinmuxPads))
			for p, row in enumerate(self.pinmuxMenu):
				if len(row) > self.pinmuxMaxMenu:
					raise Exception('mcu_vhd: pmx pad %d has %d menu entries, past MAXMENU %d'
					                % (p, len(row), self.pinmuxMaxMenu))
				for name in row:
					if name not in PINMUX_FN:
						raise Exception('mcu_vhd: pmx pad %d lists the function %r, which '
						                'PINMUX_FN does not spell' % (p, name))
		self.trng = geo.get('trng', False)
		self.trngRings = geo.get('trngRings', 8)
		if self.trng and self.trngRings not in (4, 8):
			raise Exception('MCU.vhd emitter: trngRings must be 4 or 8, got ' + str(self.trngRings))
		# EVFAB0, the event and trigger fabric, in mutex-page sub-slot 11 at 0x6B00, the same
		# native-slave shape as RTC0, PWM0, OW0, DMA0, TRNG0 and I2CT0 on a plain raw-strobe en
		# shim. Zero pins and vectorless: no irq net at all. Its instance region also owns the
		# crossbar wiring, the ev_in, gpio0_evin and task_busy inputs and the task_pulse fan-out,
		# with every producer or consumer whose block this configuration drops tied '0' rather than
		# left open. The tap port-map lines on the existing peripheral instances are emitted
		# conditionally next to those instances: generated ones inline, fixed and side-template
		# ones through the --@GEN:evfab-taps:<inst>@ markers.
		self.eventFabric = geo.get('eventFabric', False)

		# Geometry-filtered copies of the transcribed structure tables. The module-level tables
		# stay the golden-master transcription; these are what the emitters consume.
		self.shslv = dict(SHSLV)
		self.pg0SelOrder = list(PG0_SEL_ORDER)
		self.busSpecs = dict(BUS_SPECS)
		self.shimGroups = list(SHIM_GROUPS)
		self.memslv = {'rom': 'rom_q'}
		if self.npu:
			self.memslv['npuram'] = 'npuram_q'
		for b in range(self.banks):
			self.memslv['bank' + str(b)] = 'bank' + str(b) + '_q'
		# The read-only TCM apertures join the memory-slave family (rom, npuram, banks), which is
		# what puts them through the standard machinery: the page sub-decode loop, the
		# shslv_<sel>_en loop, the registered shslv_rd_<sel> process and the sh_rdata_mux all
		# iterate enOrder and rdOrder. Every aperture reads the same rdata register, because the
		# arbiter serializes so only one aperture transaction exists at a time, and the FSM zeroes
		# that register on any access it refuses.
		for h in range(len(self.tcmWindows)):
			self.memslv['tcmw' + str(h)] = 'tcmw_rdata'
		if not self.npu:
			del self.shslv['NPU']
			self.pg0SelOrder.remove('NPU')
			del self.busSpecs['npu0']
			self.shimGroups = [g for g in self.shimGroups if g[0] != ['NPU']]
		if not self.i2c1:
			del self.shslv['I2C1']
			self.pg0SelOrder.remove('I2C1')
			del self.busSpecs['i2c1']
			self.shimGroups = [([n for n in ns if n != 'I2C1'], p) for (ns, p) in self.shimGroups]
		# Dropped UART1, SPI1 and TIMER1 get the same shslv, order, bus and shim treatment as
		# I2C1.
		for flag, pname, bkey in ((self.uart1, 'UART1', 'uart1'),
				(self.spi1, 'SPI1', 'spi1'), (self.timer1, 'TIMER1', 'timer1')):
			if flag:
				continue
			del self.shslv[pname]
			self.pg0SelOrder.remove(pname)
			del self.busSpecs[bkey]
			self.shimGroups = [([n for n in ns if n != pname], p) for (ns, p) in self.shimGroups]
		# QSPI0 is an added page-0 slot-12 slave, the opposite of the droppable instances above.
		# It enters the shim, decode and read-mux fabric like any 'periph' peripheral; its
		# instance, with the QSPI serial pins, is emitted by emitSlot12Instances rather than a
		# bus: side block.
		if self.qspi:
			self.shslv['QSPI0'] = {'sel': 'qspi0', 'shim': 'qspi0', 'rdata': 'qspi0_sh_rdata'}
			insertAt = self.pg0SelOrder.index('GPIO3') if 'GPIO3' in self.pg0SelOrder else len(self.pg0SelOrder)
			self.pg0SelOrder.insert(insertAt, 'QSPI0')	# slot 12, between NPU (10) and GPIO3 (13)
			self.shimGroups.append((['QSPI0'], 14))
		self.shimGroups = [g for g in self.shimGroups if g[0]]
		# I3C0 is a sharedBus='native' slave that lives on the mutex page rather than page 0, so
		# its SEL is hand-decoded in emitShslvSubdecode rather than by the pg0SelOrder loop. It
		# does join the shslv, en and rd fabric, so the standard enable, registered rd-sel and
		# rdata-mux loops cover it, and the instance emits its own active-low en shim. shim=None
		# means no polarity-shim group, as for the other native slaves; its en_n is made in
		# emitI3cInstance.
		if self.i3c:
			self.shslv = dict(self.shslv)
			self.shslv['I3C0'] = {'sel': 'i3c0', 'shim': None, 'rdata': 'i3c0_sh_rdata'}
		# NFC0 joins the same native-slave fabric at mutex-page sub-slot 2. Its SEL is hand-decoded
		# in emitShslvSubdecode; the shslv entry (shim=None) puts it through the standard enable,
		# registered rd-sel and rdata-mux loops, and its active-low en shim lives in
		# emitNfcInstance.
		if self.nfc:
			self.shslv = dict(self.shslv)
			self.shslv['NFC0'] = {'sel': 'nfc0', 'shim': None, 'rdata': 'nfc0_sh_rdata'}
		# RTC0 joins the same native-slave fabric at mutex-page sub-slot 5. Its SEL is hand-decoded
		# in emitShslvSubdecode; the shslv entry (shim=None) puts it through the standard enable,
		# registered rd-sel and rdata-mux loops, and its active-low raw-strobe en shim lives in
		# emitRtcInstance, with no en_q register.
		if self.rtc:
			self.shslv = dict(self.shslv)
			self.shslv['RTC0'] = {'sel': 'rtc0', 'shim': None, 'rdata': 'rtc0_sh_rdata'}
		# PWM0 joins the same native-slave fabric at mutex-page sub-slot 6. Its SEL is hand-decoded
		# in emitShslvSubdecode; the shslv entry (shim=None) puts it through the standard enable,
		# registered rd-sel and rdata-mux loops, and its active-low raw-strobe en shim lives in
		# emitPwmInstance, with no en_q register.
		if self.pwm:
			self.shslv = dict(self.shslv)
			self.shslv['PWM0'] = {'sel': 'pwm0', 'shim': None, 'rdata': 'pwm0_sh_rdata'}
		# OW0 joins the same native-slave fabric at mutex-page sub-slot 7. Its SEL is hand-decoded
		# in emitShslvSubdecode; the shslv entry (shim=None) puts it through the standard enable,
		# registered rd-sel and rdata-mux loops, and its active-low raw-strobe en shim lives in
		# emitOwInstance, with no en_q register.
		if self.onewire:
			self.shslv = dict(self.shslv)
			self.shslv['OW0'] = {'sel': 'ow0', 'shim': None, 'rdata': 'ow0_sh_rdata'}
		# DMA0 joins the same native-slave fabric at mutex-page sub-slot 8. Its SEL is hand-decoded
		# in emitShslvSubdecode; the shslv entry (shim=None) puts its register file through the
		# standard enable, registered rd-sel and rdata-mux loops, and its active-low raw-strobe en
		# shim lives in emitDmaInstance, with no en_q register. The DMA's master port and the
		# fabric widening are separate (emitArbFabricDecls, the arbiter generics and the slice-4
		# port map), not part of the slave-fabric membership here.
		if self.dma:
			self.shslv = dict(self.shslv)
			self.shslv['DMA0'] = {'sel': 'dma0', 'shim': None, 'rdata': 'dma0_sh_rdata'}
		# I2CT0 joins the same native-slave fabric at mutex-page sub-slot 10. Its SEL is
		# hand-decoded in emitShslvSubdecode; the shslv entry (shim=None) puts its register file
		# through the standard enable, registered rd-sel and rdata-mux loops, and its active-low
		# raw-strobe en shim lives in emitI2ctInstance, with no en_q register.
		if self.i2ctarget:
			self.shslv = dict(self.shslv)
			self.shslv['I2CT0'] = {'sel': 'i2ct0', 'shim': None, 'rdata': 'i2ct0_sh_rdata'}
		# TRNG0 joins the same native-slave fabric at mutex-page sub-slot 9. Its SEL is
		# hand-decoded in emitShslvSubdecode; the shslv entry (shim=None) puts its register file
		# through the standard enable, registered rd-sel and rdata-mux loops, and its active-low
		# raw-strobe en shim lives in emitTrngInstance, with no en_q register. The sibling u_ro
		# TrngRoEnsemble instance is emitted alongside trng0 in the same instance region and is not
		# itself a bus slave.
		if self.trng:
			self.shslv = dict(self.shslv)
			self.shslv['TRNG0'] = {'sel': 'trng0', 'shim': None, 'rdata': 'trng0_sh_rdata'}
		# EVFAB0 joins the same native-slave fabric at mutex-page sub-slot 11. Its SEL is
		# hand-decoded in emitShslvSubdecode; the shslv entry (shim=None) puts its register file
		# through the standard enable, registered rd-sel and rdata-mux loops, and its active-low
		# raw-strobe en shim lives in emitEvfabInstance, with no en_q register. The description
		# peripheral is named EVFAB, a single instance with unindexed registers like PWRCTRL and
		# MUTEX, while the RTL nets and instance carry the 0 (evfab0_*) like every other page-2
		# block.
		if self.eventFabric:
			self.shslv = dict(self.shslv)
			self.shslv['EVFAB'] = {'sel': 'evfab0', 'shim': None, 'rdata': 'evfab0_sh_rdata'}
		# PINMUX joins the same native-slave fabric in the IRQ-router page top quarter, exactly as
		# EVFAB does: hand-decoded SEL, shim=None so the standard enable, registered rd-sel
		# and rdata-mux loops cover it, and its active-low raw-strobe en shim inside
		# emitPinmuxInstance. The description peripheral is PINMUX, a single instance with
		# unindexed registers like EVFAB, MUTEX and PWRCTRL, while the RTL nets and the
		# instance carry the 0 (pinmux0_*) like every other native page block.
		if self.pinmux:
			self.shslv = dict(self.shslv)
			self.shslv['PINMUX'] = {'sel': 'pinmux0', 'shim': None, 'rdata': 'pinmux0_sh_rdata'}
		# GPIO4 and GPIO5 are unconditional native slaves on the mutex page, sub-slots 3 and 4 at
		# 0x6300 and 0x6400. Same native-fabric membership as I3C0 and NFC0 (shim=None,
		# hand-decoded SEL, own en_n shim inside the instance emitter), but the instance is a full
		# GPIO block with a registered-read shim and AF muxing. They join the enable, registered
		# rd-sel and rdata-mux loops.
		self.shslv = dict(self.shslv)
		self.shslv['GPIO4'] = {'sel': 'gpio4', 'shim': None, 'rdata': 'gpio4_sh_rdata'}
		self.shslv['GPIO5'] = {'sel': 'gpio5', 'shim': None, 'rdata': 'gpio5_sh_rdata'}
		nativeOrder = ['CLINT', 'MUTEX', 'IRQROUTER', 'PWRCTRL'] \
			+ (['I3C0'] if self.i3c else []) + (['NFC0'] if self.nfc else []) \
			+ ['GPIO4', 'GPIO5'] + (['RTC0'] if self.rtc else []) \
			+ (['PWM0'] if self.pwm else []) \
			+ (['OW0'] if self.onewire else []) \
			+ (['DMA0'] if self.dma else []) \
			+ (['I2CT0'] if self.i2ctarget else []) \
			+ (['TRNG0'] if self.trng else []) \
			+ (['EVFAB'] if self.eventFabric else []) \
			+ (['PINMUX'] if self.pinmux else [])
		# An overlay's native slaves join the fabric here: it appends to self.shslv and to the
		# order list, and every enable, rd-sel and rdata loop below then covers them unchanged.
		self.nativeOrder = nativeOrder
		self.overlay.call('mcuSlaves', emitter=self)
		nativeOrder = self.nativeOrder
		self.enOrder = ['rom'] \
			+ (['npuram'] if self.npu else []) \
			+ ['bank' + str(b) for b in range(self.banks)] \
			+ ['tcmw' + str(h) for h in range(len(self.tcmWindows))] \
			+ nativeOrder + self.pg0SelOrder
		self.rdOrder = list(self.enOrder)

		self.crossCheck()

	def periph(self, name):
		if name not in self.periphsByName:
			raise Exception('MCU.vhd emitter: description has no peripheral named "' + name + '"')
		return self.periphsByName[name]

	def slotName(self, periphName):
		return 'PeriphSlot' + self.slotSpelling.get(periphName, periphName)

	def crossCheck(self):
		'''RAISE when the description and the transcribed RTL structure disagree.'''
		# 1. sharedBus='periph' membership must match the transcribed shim and mux structure
		descShared = set(p.Name for p in self.gen.Peripherals if getattr(p, 'SharedBus', None) == 'periph')
		rtlShared = set(n for n in self.shslv if self.shslv[n]['shim'] is not None)
		if descShared != rtlShared:
			raise Exception('MCU.vhd emitter: sharedBus=periph peripherals ' + str(sorted(descShared))
				+ ' do not match the transcribed RTL fabric ' + str(sorted(rtlShared))
				+ ' (update the SHSLV/order tables in mcu_vhd.py from the RTL)')
		descNative = set(p.Name for p in self.gen.Peripherals if getattr(p, 'SharedBus', None) == 'native')
		rtlNative = set(n for n in self.shslv if self.shslv[n]['shim'] is None)
		if descNative != rtlNative:
			raise Exception('MCU.vhd emitter: sharedBus=native peripherals ' + str(sorted(descNative))
				+ ' do not match the transcribed RTL fabric ' + str(sorted(rtlNative)))

		# 2. Window geometry: the three native MP blocks own pages 1-3, and every shared peripheral
		# sits in page 0 at its legacy slot number.
		if self.periph('CLINT').BaseAddress != CLINT_BASE:
			raise Exception('MCU.vhd emitter: CLINT base address ' + hex(self.periph('CLINT').BaseAddress)
				+ ' != ' + hex(CLINT_BASE))
		if self.periph('MUTEX').BaseAddress != MUTEX_BASE:
			raise Exception('MCU.vhd emitter: MUTEX base address ' + hex(self.periph('MUTEX').BaseAddress)
				+ ' != ' + hex(MUTEX_BASE))
		if self.periph('IRQROUTER').BaseAddress != IRQROUTER_BASE:
			raise Exception('MCU.vhd emitter: IRQROUTER base address ' + hex(self.periph('IRQROUTER').BaseAddress)
				+ ' != ' + hex(IRQROUTER_BASE))
		for name in rtlShared:
			p = self.periph(name)
			slot = self.winSlot(name)
			expected = SHARED_WINDOW_BASE + SHARED_SLOT_SIZE * slot
			if p.BaseAddress != expected:
				raise Exception('MCU.vhd emitter: ' + name + ' base address ' + hex(p.BaseAddress)
					+ ' does not match window slot ' + str(slot) + ' (' + hex(expected) + ')')

		# 3. Bridge membership must equal the combinationalRead metadata
		descComb = set(p.Name for p in self.gen.Peripherals if getattr(p, 'CombinationalRead', False))
		expectComb = set(['I2C0']) | (set(['I2C1']) if self.i2c1 else set()) | (set(['NPU']) if self.npu else set())
		if descComb != expectComb:
			raise Exception('MCU.vhd emitter: combinationalRead peripherals ' + str(sorted(descComb))
				+ ' do not match the transcribed rdata-bridge membership ' + str(sorted(expectComb)))

		# 4. Order lists must cover the shared set exactly
		if set(self.pg0SelOrder) != rtlShared:
			raise Exception('MCU.vhd emitter: PG0_SEL_ORDER does not cover the window-slot peripherals')
		slots = [self.winSlot(n) for n in self.pg0SelOrder + PG0_NATIVE_ORDER]
		if len(set(slots)) != len(slots) or any(s < 0 or s > 15 for s in slots):
			raise Exception('MCU.vhd emitter: page-0 slots must be unique and within 0..15 (reserved gaps allowed)')
		# Native page-0 slaves (PWRCTRL) must be native and sit at their slot address
		for name in PG0_NATIVE_ORDER:
			if name not in rtlNative:
				raise Exception('MCU.vhd emitter: ' + name + ' must be sharedBus=native (page-0 native slave)')
			expected = SHARED_WINDOW_BASE + SHARED_SLOT_SIZE * self.winSlot(name)
			if self.periph(name).BaseAddress != expected:
				raise Exception('MCU.vhd emitter: ' + name + ' base address ' + hex(self.periph(name).BaseAddress)
					+ ' does not match window slot ' + str(self.winSlot(name)) + ' (' + hex(expected) + ')')
		if set(self.rdOrder) != rtlShared | rtlNative | set(self.memslv):
			raise Exception('MCU.vhd emitter: RD_ORDER does not cover the shared slaves')
		if set(self.enOrder) != rtlShared | rtlNative | set(self.memslv):
			raise Exception('MCU.vhd emitter: EN_ORDER does not cover the shared slaves')
		shimAll = set()
		for names, _ in self.shimGroups:
			shimAll |= set(names)
		if shimAll != rtlShared:
			raise Exception('MCU.vhd emitter: SHIM_GROUPS do not cover the shared peripherals')

		# 5. Geometry sanity: the window must round to a power of two that holds the bank row, and
		# the NPU-block splice source must be loaded whenever the NPU is present.
		if 0x10000 + self.banks * 0x4000 > (1 << (self.shAw + 2)):
			raise Exception('MCU.vhd emitter: ' + str(self.banks) + ' banks do not fit under SH_AW=' + str(self.shAw))
		if self.npu and self.npuBlocks == {}:
			raise Exception('MCU.vhd emitter: NPU present but MCU.template.npu.vhd blocks were not loaded')
		if self.i2c1 and self.i2c1Blocks == {}:
			raise Exception('MCU.vhd emitter: I2C1 present but MCU.template.i2c1.vhd blocks were not loaded')
		for flag, blocks, tpl in ((self.uart1, self.uart1Blocks, 'uart1'),
				(self.spi1, self.spi1Blocks, 'spi1'), (self.timer1, self.timer1Blocks, 'timer1')):
			if flag and blocks == {}:
				raise Exception('MCU.vhd emitter: ' + tpl.upper() + ' present but MCU.template.'
					+ tpl + '.vhd blocks were not loaded')

		# 6. Every FromSpread altFunc must be a known output-pool member; SPREAD_SIG owns the RTL
		# signal spelling the spread planes wire.
		for gi in range(4):
			for pin in self.periph('GPIO' + str(gi)).Pins:
				for af in pin.AltFuncs:
					if getattr(af, 'FromSpread', False) and af.Name not in SPREAD_SIG:
						raise Exception('MCU.vhd emitter: spread function ' + af.Name
							+ ' (GPIO' + str(gi) + ' pin ' + str(pin.BitNumber) + ' AF'
							+ str(af.Index) + ') has no SPREAD_SIG spelling')

	def winSlot(self, name):
		'''Peripheral-window page-0 slot (the LEGACY 0x4000-page slot number).'''
		p = self.periph(name)
		slot = p.LegacySlot
		if slot is None or slot < 0 or slot > 15:
			raise Exception('MCU.vhd emitter: ' + name + ' has no valid window slot')
		return slot

	def selOf(self, key):
		'''EN/RD_ORDER key -> shslv_<sel> spelling (peripheral or memory slave).'''
		if key in self.memslv:
			return key
		return self.shslv[key]['sel']

	def rdataOf(self, key):
		'''EN/RD_ORDER key -> the rdata net muxed into sh_rdata_mux.'''
		if key in self.memslv:
			return self.memslv[key]
		sig = self.shslv[key]['rdata']
		if getattr(self.periph(key), 'CombinationalRead', False):
			pass	# the bridge-registered net keeps the plain name
		return sig

	def rdataSignal(self, name):
		'''Signal the instance drives: bridge slaves drive the _c (combinational) net.'''
		sig = self.shslv[name]['rdata']
		if getattr(self.periph(name), 'CombinationalRead', False):
			sig += '_c'
		return sig

	# Region emitters. Each returns a list of lines with no trailing newlines.

	def irqSignalName(self, irqbName):
		'''IRQB_* constant name -> MCU.vhd irq signal text (irq_comb right-hand side).'''
		m = re.match(r'^IRQB_GPIO(\d)_B(\d)$', irqbName)
		if m:
			return 'irq_gpio' + m.group(1) + '(' + m.group(2) + ')'
		return 'irq_' + irqbName[len('IRQB_'):].lower()

	def emitIrqSignalDecls(self):
		lines = []
		emittedGpio = set()
		for irqbName, desc in self.irqVectors:
			if irqbName.startswith('IRQB_CLINT_'):
				continue	# CLINT levels are clint_msip/mtip, declared with the fabric
			if irqbName.startswith('IRQB_RSVD'):
				continue	# reserved vector gap (removed peripheral) — tied low via 'others'
			m = re.match(r'^IRQB_GPIO(\d)_B\d$', irqbName)
			if m:
				# One vector declaration per GPIO port, grouped where GPIO0 appears
				if len(emittedGpio) > 0:
					continue
				# Six GPIO ports, all declared here.
				for port in range(6):
					lines.append(' ' * 4 + 'signal ' + ('irq_gpio' + str(port)).ljust(17) + ': std_logic_vector(7 downto 0);')
					emittedGpio.add(port)
				continue
			name = 'irq_' + irqbName[len('IRQB_'):].lower()
			lines.append(' ' * 4 + 'signal ' + name.ljust(17) + ': std_logic;')
		return lines

	def emitIrqComb(self):
		lines = [' ' * 4 + 'irq_comb <= (']
		for irqbName, desc in self.irqVectors:
			if irqbName.startswith('IRQB_CLINT_'):
				continue	# emitted below with the M5b comment
			if irqbName == 'IRQB_RSVD55' and self.afeStubs:
				# The ex-AFE0 slot is the aggregated AFE_SHARED source: the OR of the four per-hart AFE IF
				# level lines. Hart 0, the only master that can read all four AFE IF words, demuxes it in
				# its source-55 handler.
				lines.append(' ' * 8 + irqbName.ljust(16)
					+ '=> afe_eis_irq(0) or afe_eis_irq(1) or afe_eis_irq(2) or afe_eis_irq(3),')
				continue
			if irqbName == 'IRQB_RSVD56' and self.afeStubs:
				# The ex-SARADC0 slot is the shared EIS engine level, hart-0 only.
				lines.append(' ' * 8 + irqbName.ljust(16) + '=> afe_eis_irq(4),')
				continue
			if irqbName.startswith('IRQB_RSVD'):
				continue	# reserved vector gap — falls through to 'others => irq_tielow'
			lines.append(' ' * 8 + irqbName.ljust(16) + '=> ' + self.irqSignalName(irqbName) + ',')
		lines.append(' ' * 8 + 'others          => irq_tielow')
		lines.append(' ' * 4 + ');')
		return lines

	def pageBits(self, page):
		'''Page code at the geometry's width (SH_AW-12 bits; 3 = Castalia).'''
		return format(page, '0' + str(self.shAw - 12) + 'b')

	def pageSlice(self):
		return 'sh_addr(' + str(self.shAw - 1) + ' downto 12)'

	def emitShslvSubdecode(self):
		ind = ' ' * 4
		clintBits = format((CLINT_BASE >> 12) & 3, '02b')
		mtxBits = format((MUTEX_BASE >> 12) & 3, '02b')
		irtrBits = format((IRQROUTER_BASE >> 12) & 3, '02b')
		psl = self.pageSlice()
		lines = []
		# The comment spells the arbiter port name (s_addr) and the code the fabric net (sh_addr),
		# transcribed from the golden master.
		lines.append(ind + 'shslv_rom_sel'.ljust(16) + ' <= \'1\' when sh_addr(SH_AW-1 downto RomAddrBits) = RomSelZeros else \'0\';')
		lines.append(ind + 'shslv_perwin_sel'.ljust(16) + ' <= \'1\' when ' + psl + ' = "' + self.pageBits(1) + '" else \'0\';')
		if self.npu:
			lines.append(ind + 'shslv_npuram_sel'.ljust(16) + ' <= \'1\' when ' + psl + ' = "' + self.pageBits(3) + '" else \'0\';')
		for b in range(self.banks):
			lines.append(ind + ('shslv_bank' + str(b) + '_sel').ljust(16) + ' <= \'1\' when ' + psl + ' = "'
				+ self.pageBits(4 + b) + '" else \'0\';')
		for h in range(len(self.apertures())):
			if h == 0:
				pass
			lines.append(ind + ('shslv_tcmw' + str(h) + '_sel').ljust(16) + ' <= \'1\' when ' + psl
				+ ' = "' + self.pageBits(8 + h) + '" else \'0\';')
		lines.append(ind + 'shslv_pg0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "00" else \'0\';')
		lines.append(ind + 'shslv_clint_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + clintBits + '" else \'0\';')
		# Page 2 (MUTEX, 0x6000) is always carved into 256 B sub-slots on sh_addr(9:6), because
		# GPIO4 and GPIO5 at sub-slots 3 and 4 are unconditional. The mutex bank keeps sub-slot 0
		# (0x6000-0x60FF), I3C0 sub-slot 1 (0x6100), NFC0 sub-slot 2 (0x6200), GPIO4 sub-slot 3
		# (0x6300) and GPIO5 sub-slot 4 (0x6400); the rest are reserved. Tightening the mutex
		# decode from the page-wide alias retires the aliased CLAIM side effect, where an aliased
		# mutex read fired an atomic claim. All 16 mutexes live below 0x6040, so this is
		# behaviourally safe.
		lines.append(ind + 'shslv_mtx_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + mtxBits + '" and sh_addr(9 downto 6) = "0000" else \'0\';')
		if self.i3c:
			lines.append(ind + 'shslv_i3c0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + mtxBits + '" and sh_addr(9 downto 6) = "0001" else \'0\';')
		if self.nfc:
			lines.append(ind + 'shslv_nfc0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + mtxBits + '" and sh_addr(9 downto 6) = "0010" else \'0\';')
		lines.append(ind + 'shslv_gpio4_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + mtxBits + '" and sh_addr(9 downto 6) = "0011" else \'0\';')
		lines.append(ind + 'shslv_gpio5_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + mtxBits + '" and sh_addr(9 downto 6) = "0100" else \'0\';')
		if self.rtc:
			# RTC0 is page-2 sub-slot 5 (0x6500).
			lines.append(ind + 'shslv_rtc0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + mtxBits + '" and sh_addr(9 downto 6) = "0101" else \'0\';')
		if self.pwm:
			# PWM0 is page-2 sub-slot 6 (0x6600).
			lines.append(ind + 'shslv_pwm0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + mtxBits + '" and sh_addr(9 downto 6) = "0110" else \'0\';')
		if self.onewire:
			# OW0 is page-2 sub-slot 7 (0x6700).
			lines.append(ind + 'shslv_ow0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + mtxBits + '" and sh_addr(9 downto 6) = "0111" else \'0\';')
		if self.dma:
			# DMA0 is page-2 sub-slot 8 (0x6800). Slave register file only; the DMA's master port
			# slices into arb_*(numHarts) separately.
			lines.append(ind + 'shslv_dma0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + mtxBits + '" and sh_addr(9 downto 6) = "1000" else \'0\';')
		if self.trng:
			# TRNG0 is page-2 sub-slot 9 (0x6900).
			lines.append(ind + 'shslv_trng0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + mtxBits + '" and sh_addr(9 downto 6) = "1001" else \'0\';')
		if self.i2ctarget:
			# I2CT0 is page-2 sub-slot 10 (0x6A00).
			lines.append(ind + 'shslv_i2ct0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + mtxBits + '" and sh_addr(9 downto 6) = "1010" else \'0\';')
		if self.eventFabric:
			# EVFAB0 is page-2 sub-slot 11 (0x6B00).
			lines.append(ind + 'shslv_evfab0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + mtxBits + '" and sh_addr(9 downto 6) = "1011" else \'0\';')
		# An overlay's page-2 sub-slot decodes. It is handed the indent and the page's own address
		# bits so its lines match the shape of the tree's.
		lines.extend(self.overlay.lines('mcuSubdecode', emitter=self, indent=ind, pageBits=mtxBits))
		# Page-3 sub-decode. The router implements words 0-523 of its ADDR_W=10 window, so the
		# top quarter 0x7C00-0x7FFF is aliased space and either tenant takes it for free. The
		# two tenants are the cqAfeStubs EIS stub and PINMUX (Y28), and generate.py refuses a
		# configuration that asks for both, so this is an if/elif and never a priority.
		if self.afeStubs:
			lines.append(ind + 'shslv_irtr_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + irtrBits + '" and sh_addr(9 downto 8) /= "11" else \'0\';')
			lines.append(ind + 'shslv_eis_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + irtrBits + '" and sh_addr(9 downto 8) = "11" else \'0\';')
		elif self.pinmux:
			lines.append(ind + 'shslv_irtr_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + irtrBits + '" and sh_addr(9 downto 8) /= "11" else \'0\';')
			lines.append(ind + 'shslv_pinmux0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + irtrBits + '" and sh_addr(9 downto 8) = "11" else \'0\';')
		else:
			# Neither page-3 tenant: irq_router owns the whole page 3.
			lines.append(ind + 'shslv_irtr_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + irtrBits + '" else \'0\';')
		for name in self.pg0SelOrder:
			selName = 'shslv_' + self.shslv[name]['sel'] + '_sel'
			lines.append(ind + selName.ljust(16) + ' <= shslv_pg0_sel when sh_addr(9 downto 6) = "'
				+ format(self.winSlot(name), '04b') + '" else \'0\';')
		for name in PG0_NATIVE_ORDER:
			selName = 'shslv_' + self.shslv[name]['sel'] + '_sel'
			lines.append(ind + selName.ljust(16) + ' <= shslv_pg0_sel when sh_addr(9 downto 6) = "'
				+ format(self.winSlot(name), '04b') + '" else \'0\';')
		# The AFE stubs subdivide page-0 slot 12 (0x4C00) into four 64 B sub-slots on sh_addr(5:4).
		# The s_master ownership gate lives inside afe_stub; only the sub-slot address decode is
		# here. With qspi instead of the stubs the slot is decoded whole as shslv_qspi0_sel in the
		# pg0SelOrder loop above.
		if self.afeStubs:
			lines.append(ind + 'shslv_afe_sel'.ljust(16) + ' <= shslv_pg0_sel when sh_addr(9 downto 6) = "1100" else \'0\';')
			for sub in range(4):
				lines.append(ind + ('shslv_afe' + str(sub) + '_sel').ljust(16) + ' <= shslv_afe_sel when sh_addr(5 downto 4) = "'
					+ format(sub, '02b') + '" else \'0\';')
		for key in self.enOrder:
			sel = self.selOf(key)
			lines.append(ind + ('shslv_' + sel + '_en').ljust(16) + ' <= sh_en and shslv_' + sel + '_sel;')
		# AFE sub-slot and EIS enables
		if self.afeStubs:
			for sub in range(4):
				lines.append(ind + ('shslv_afe' + str(sub) + '_en').ljust(16) + ' <= sh_en and shslv_afe' + str(sub) + '_sel;')
			lines.append(ind + 'shslv_eis_en'.ljust(16) + ' <= sh_en and shslv_eis_sel;')
		return lines

	def emitShslvRdSel(self):
		ind = ' ' * 4
		lines = []
		lines.append(ind + 'shslv_rd_sel: process(mclk, resetn)')
		lines.append(ind + 'begin')
		lines.append(ind * 2 + "if resetn = '0' then")
		for key in self.rdOrder:
			lines.append(ind * 3 + ('shslv_rd_' + self.selOf(key)).ljust(16) + " <= '0';")
		if self.afeStubs:
			for sel in ['afe0', 'afe1', 'afe2', 'afe3', 'eis']:  # CQ2a
				lines.append(ind * 3 + ('shslv_rd_' + sel).ljust(16) + " <= '0';")
		lines.append(ind * 2 + 'elsif rising_edge(mclk) then')
		lines.append(ind * 3 + "if sh_en = '1' then")
		for key in self.rdOrder:
			sel = self.selOf(key)
			lines.append(ind * 4 + ('shslv_rd_' + sel).ljust(16) + ' <= shslv_' + sel + '_sel;')
		if self.afeStubs:
			for sel in ['afe0', 'afe1', 'afe2', 'afe3', 'eis']:  # CQ2a
				lines.append(ind * 4 + ('shslv_rd_' + sel).ljust(16) + ' <= shslv_' + sel + '_sel;')
		lines.append(ind * 3 + 'end if;')
		lines.append(ind * 2 + 'end if;')
		lines.append(ind + 'end process;')
		return lines

	def emitRdataBridge(self):
		ind = ' ' * 4
		lines = []
		lines.append(ind + 'i2c_rdata_bridge: process(mclk, resetn)')
		lines.append(ind + 'begin')
		lines.append(ind * 2 + "if resetn = '0' then")
		lines.append(ind * 3 + "i2c0_sh_rdata <= (others => '0');")
		if self.i2c1:
			lines.append(ind * 3 + "i2c1_sh_rdata <= (others => '0');")
		if self.npu:
			lines.append(ind * 3 + "npu_sh_rdata  <= (others => '0');")
		lines.append(ind * 2 + 'elsif rising_edge(mclk) then')
		lines.append(ind * 3 + "if shslv_i2c0_en = '1' then")
		lines.append(ind * 4 + 'i2c0_sh_rdata <= i2c0_sh_rdata_c;')
		lines.append(ind * 3 + 'end if;')
		if self.i2c1:
			lines.append(ind * 3 + "if shslv_i2c1_en = '1' then")
			lines.append(ind * 4 + 'i2c1_sh_rdata <= i2c1_sh_rdata_c;')
			lines.append(ind * 3 + 'end if;')
		if self.npu:
			lines.append(ind * 3 + "if shslv_npu_en = '1' then")
			lines.append(ind * 4 + 'npu_sh_rdata <= npu_sh_rdata_c;')
			lines.append(ind * 3 + 'end if;')
		lines.append(ind * 2 + 'end if;')
		lines.append(ind + 'end process;')
		return lines

	def emitShRdataMux(self):
		lines = []
		prefix = ' ' * 4 + 'sh_rdata_mux <= '
		cont = ' ' * len(prefix)
		for i, key in enumerate(self.rdOrder):
			row = self.rdataOf(key).ljust(14) + ' when ' + ('shslv_rd_' + self.selOf(key)).ljust(16) + " = '1' else"
			lines.append((prefix if i == 0 else cont) + row)
		# AFE sub-slot and EIS reads. Each afe_stub gates internally, so a denied read already
		# returns 0 on these nets.
		if self.afeStubs:
			for sel in ['afe0', 'afe1', 'afe2', 'afe3', 'eis']:
				lines.append(cont + (sel + '_rdata').ljust(14) + ' when ' + ('shslv_rd_' + sel).ljust(16) + " = '1' else")
		lines.append(cont + "(others => '0');")
		return lines

	def emitSlot12Decls(self):
		'''Page-0 slot 12 (0x4C00) declarative region: the AFE stubs and EIS verbatim, or the QSPI0
		controller fabric nets, or nothing when slot 12 is unused.
		'''
		if self.afeStubs:
			return list(AFE_SLOT12_DECLS)
		if self.qspi:
			return [
				'    signal shslv_qspi0_sel, shslv_qspi0_en : std_logic;',
				"    signal shslv_rd_qspi0   : std_logic := '0';",
				'    signal qspi0_sh_rdata   : std_logic_vector(31 downto 0);',
				'    signal qspi0_sh_en_n    : std_logic;',
				'    signal shslv_qspi0_en_q : std_logic;',
				'    signal qspi_sck_out, qspi_sck_dir : std_logic;',
				'    signal qspi_cs_out,  qspi_cs_dir  : std_logic;',
				'    signal qspi_io_in       : std_logic_vector(3 downto 0);',
				'    signal qspi_io_out      : std_logic_vector(3 downto 0);',
				'    signal qspi_io_dir      : std_logic_vector(3 downto 0);',
			]
		return []

	def emitSlot12Instances(self):
		'''Page-0 slot 12 (0x4C00) instance region: the AFE and EIS stubs verbatim, or the QSPI0
		controller, or nothing.
		'''
		if self.afeStubs:
			if not self.orch:
				return list(AFE_SLOT12_INSTANCES)
			return self.afeStubsOrchOwners()
		if self.qspi:
			return [
				'    qspi0: entity work.QSPI',
				'        port map (',
				'            clk         => smclk,',
				'            resetn      => resetn,',
				'            irq_tc      => irq_qspi0_tc,',
				'            irq_rxf     => irq_qspi0_rxf,',
				'            ClkMem      => mclk,',
				'            EnMemPeriph => qspi0_sh_en_n,',
				'            WEn         => sh_wen_n,',
				'            MABPart     => sh_addr(5 downto 0),',
				'            wdata       => sh_wdata,',
				'            rdata_out   => qspi0_sh_rdata,',
				'            sck_out     => qspi_sck_out,',
				'            sck_dir     => qspi_sck_dir,',
				'            cs_out      => qspi_cs_out,',
				'            cs_dir      => qspi_cs_dir,',
				'            io_in       => qspi_io_in,',
				'            io_out      => qspi_io_out,',
				'            io_dir      => qspi_io_dir);',
			]
		return []

	def afeStubsOrchOwners(self):
		'''The AFE/EIS instance block on an orchestrator config, degrading the verbatim text line by
		line so the two versions cannot drift. eis0 is re-emitted unchanged and through its own
		branch, so an ownership that matters is written down rather than inherited.
		'''
		out = []
		eis = False
		for ln in AFE_SLOT12_INSTANCES:
			t = ln.strip()
			eis = eis or t.startswith('eis0:')
			if t.startswith('generic map (OWNER_HART =>'):
				if eis:
					# The EIS engine is management-hart only, and that is hart 0 in both shapes.
					out.append('        generic map (OWNER_HART => 0)')
				else:
					owner = int(t.split('=>')[1].split(')')[0].strip())
					out.append('        generic map (OWNER_HART => ' + str(owner + 1) + ')')
				continue
			out.append(ln)
		return out

	def emitI3cDecls(self):
		'''I3C0 (page-2 sub-slot 1, 0x6100) declarative region: fabric nets for the hand-emitted shim
		and the placeholder serial pins; nothing when I3C is absent.
		'''
		if not self.i3c:
			return []
		return [
			'    signal shslv_i3c0_sel, shslv_i3c0_en : std_logic;',
			"    signal shslv_rd_i3c0    : std_logic := '0';",
			'    signal i3c0_sh_rdata    : std_logic_vector(31 downto 0);',
			'    signal i3c0_sh_en_n     : std_logic;',
			'    signal shslv_i3c0_en_q  : std_logic;',
			'    signal i3c0_sda_out, i3c0_sda_dir : std_logic;',
			'    signal i3c0_scl_out, i3c0_scl_dir : std_logic;',
		]

	def emitI3cInstance(self):
		'''I3C0 instance region: the active-low en shim, the I3C entity and the placeholder pin ties;
		nothing when I3C is absent.
		'''
		if not self.i3c:
			return []
		return [
			'',
			'    i3c0_enq_reg: process(mclk)',
			'    begin',
			'        if falling_edge(mclk) then',
			'            shslv_i3c0_en_q <= shslv_i3c0_en;',
			'        end if;',
			'    end process;',
			'    i3c0_sh_en_n <= not shslv_i3c0_en_q;',
			'    i3c0: entity work.I3C',
			'        port map (',
			'            clk         => smclk,',
			'            resetn      => resetn,',
			'            irq_tc      => irq_i3c0_tc,',
			'            irq_rxf     => irq_i3c0_rxf,',
			'            irq_txe     => irq_i3c0_txe,',
			'            irq_nack    => irq_i3c0_nack,',
			'            irq_eod     => irq_i3c0_eod,',
			'            irq_arb     => irq_i3c0_arb,',
			'            irq_daa     => irq_i3c0_daa,',
			'            irq_ibi     => irq_i3c0_ibi,',
			'            ClkMem      => mclk,',
			'            EnMemPeriph => i3c0_sh_en_n,',
			'            WEn         => sh_wen_n,',
			'            MABPart     => sh_addr(5 downto 0),',
			'            wdata       => sh_wdata,',
			'            rdata_out   => i3c0_sh_rdata,',
			'            SDA_IN      => i3c0_sda_in,',
			'            SDA_OUT     => i3c0_sda_out,',
			'            SDA_DIR     => i3c0_sda_dir,',
			'            SCL_IN      => i3c0_scl_in,',
			'            SCL_OUT     => i3c0_scl_out,',
			'            SCL_DIR     => i3c0_scl_dir);',
		]

	def emitNfcDecls(self):
		'''NFC0 (page-2 sub-slot 2, 0x6200) declarative region: fabric nets for the hand-emitted shim
		and the placeholder digital-AFE pins; nothing when NFC is absent.
		'''
		if not self.nfc:
			return []
		return [
			'    signal shslv_nfc0_sel, shslv_nfc0_en : std_logic;',
			"    signal shslv_rd_nfc0    : std_logic := '0';",
			'    signal nfc0_sh_rdata    : std_logic_vector(31 downto 0);',
			'    signal nfc0_sh_en_n     : std_logic;',
			'    signal shslv_nfc0_en_q  : std_logic;',
			'    signal nfc0_rf_txmod, nfc0_rf_tx_en, nfc0_afe_en : std_logic;',
		]

	def emitNfcInstance(self):
		'''NFC0 instance region: the active-low en shim, the NFC entity and the placeholder AFE ties;
		nothing when NFC is absent.
		'''
		if not self.nfc:
			return []
		lines = [
			'',
			'    nfc0_enq_reg: process(mclk)',
			'    begin',
			'        if falling_edge(mclk) then',
			'            shslv_nfc0_en_q <= shslv_nfc0_en;',
			'        end if;',
			'    end process;',
			'    nfc0_sh_en_n <= not shslv_nfc0_en_q;',
			'    nfc0: entity work.NFC',
			'        port map (',
			'            clk          => smclk,',
			'            resetn       => resetn,',
			'            irq_field    => irq_nfc0_field,',
			'            irq_rxf      => irq_nfc0_rxf,',
			'            irq_txdone   => irq_nfc0_txdone,',
			'            irq_crcerr   => irq_nfc0_crcerr,',
			'            ClkMem       => mclk,',
			'            EnMemPeriph  => nfc0_sh_en_n,',
			'            WEn          => sh_wen_n,',
			'            MABPart      => sh_addr(5 downto 0),',
			'            wdata        => sh_wdata,',
			'            rdata_out    => nfc0_sh_rdata,',
			'            rf_clk       => nfc0_rf_clk,',
			'            field_detect => nfc0_field_detect,',
			'            rf_rx        => nfc0_rf_rx,',
			'            rf_txmod     => nfc0_rf_txmod,',
			'            rf_tx_en     => nfc0_rf_tx_en,',
			'            afe_en       => nfc0_afe_en);',
		]
		# EV8 and EV9 producer taps (toggle exports)
		return self.evfabInsertTaps(lines, '            irq_crcerr   => irq_nfc0_crcerr,', 'nfc0')

	def emitRtcDecls(self):
		'''RTC0 (page-2 sub-slot 5, 0x6500) declarative region: fabric nets for the raw-strobe shim,
		nothing when RTC is absent. No en_q register and no placeholder pins: the block is
		zero-pin, its only external signal being the already-bonded ungated lfxt_in.
		'''
		if not self.rtc:
			return []
		return [
			'    signal shslv_rtc0_sel, shslv_rtc0_en : std_logic;',
			"    signal shslv_rd_rtc0    : std_logic := '0';",
			'    signal rtc0_sh_rdata    : std_logic_vector(31 downto 0);',
			'    signal rtc0_sh_en_n     : std_logic;',
		]

	def emitRtcInstance(self):
		'''RTC0 instance region (page-2 sub-slot 5, 0x6500): the plain raw-strobe active-low en shim and
		the RTC entity; nothing when RTC is absent. No en_q process and no placeholder ties.
		'''
		if not self.rtc:
			return []
		lines = [
			'',
			'    rtc0_sh_en_n <= not shslv_rtc0_en;',
			'    rtc0: entity work.RTC',
			'        port map (',
			'            clk         => mclk,',
			'            resetn      => resetn,',
			'            lfxt_in     => lfxt_in,',
			'            irq_rtc     => irq_rtc0,',
			'            ClkMem      => mclk,',
			'            EnMemPeriph => rtc0_sh_en_n,',
			'            WEn         => sh_wen_n,',
			'            MABPart     => sh_addr(5 downto 0),',
			'            wdata       => sh_wdata,',
			'            rdata_out   => rtc0_sh_rdata);',
		]
		# EV1 and EV0 producer taps
		return self.evfabInsertTaps(lines, '            irq_rtc     => irq_rtc0,', 'rtc0')

	def emitPwmDecls(self):
		'''PWM0 (page-2 sub-slot 6, 0x6600) declarative region: fabric nets for the raw-strobe shim
		plus the two output-alias scalars fed into the AF spread. No en_q register and no
		placeholder input pins; the only external signals are the two aliased outputs.
		'''
		if not self.pwm:
			return []
		return [
			'    signal shslv_pwm0_sel, shslv_pwm0_en : std_logic;',
			"    signal shslv_rd_pwm0    : std_logic := '0';",
			'    signal pwm0_sh_rdata    : std_logic_vector(31 downto 0);',
			'    signal pwm0_sh_en_n     : std_logic;',
			'    signal pwm0_pwm_out     : std_logic_vector(1 downto 0);',
			'    signal pwm0_out, pwm0_dir, pwm0_ren : std_logic;',
			'    signal pwm1_out, pwm1_dir, pwm1_ren : std_logic;',
		]

	def emitPwmInstance(self):
		'''PWM0 instance region: the plain raw-strobe active-low en shim, the PWM entity and the two
		output-alias assignments into the AF spread. No en_q process, no input ties.
		'''
		if not self.pwm:
			return []
		lines = [
			'',
			'    pwm0_sh_en_n <= not shslv_pwm0_en;',
			'    pwm0: entity work.PWM',
			'        port map (',
			'            clk         => mclk,',
			'            resetn      => resetn,',
			'            irq_fault   => irq_pwm0_fault,',
			'            irq_evt     => irq_pwm0_evt,',
			'            pwm_out     => pwm0_pwm_out,',
			'            ClkMem      => mclk,',
			'            EnMemPeriph => pwm0_sh_en_n,',
			'            WEn         => sh_wen_n,',
			'            MABPart     => sh_addr(5 downto 0),',
			'            wdata       => sh_wdata,',
			'            rdata_out   => pwm0_sh_rdata);',
			'    pwm0_out <= pwm0_pwm_out(0);',
			"    pwm0_dir <= '1';",
			"    pwm0_ren <= '0';",
			'    pwm1_out <= pwm0_pwm_out(1);',
			"    pwm1_dir <= '1';",
			"    pwm1_ren <= '0';",
		]
		# EVFAB: the EV2/EV3 producer taps and the T4 fault-trip task
		return self.evfabInsertTaps(lines, '            irq_evt     => irq_pwm0_evt,', 'pwm0')

	def emitOwDecls(self):
		'''OW0 (1-Wire master, page-2 sub-slot 7, 0x6700) declarative region: fabric nets for the
		raw-strobe shim plus the DQ pad scalar group, out/dir/ren driven into the P4.7 AF2 spread
		slot and in tapped from the pad by the relocation mux. No en_q register.
		'''
		if not self.onewire:
			return []
		return [
			'    signal shslv_ow0_sel, shslv_ow0_en : std_logic;',
			"    signal shslv_rd_ow0     : std_logic := '0';",
			'    signal ow0_sh_rdata     : std_logic_vector(31 downto 0);',
			'    signal ow0_sh_en_n      : std_logic;',
			'    signal ow0_dq_out, ow0_dq_dir, ow0_dq_ren : std_logic;',
			'    signal ow0_dq_in        : std_logic;',
		]

	def emitOwInstance(self):
		'''OW0 instance region: the plain raw-strobe active-low en shim and the OneWire entity. The DQ
		output group crosses to the P4.7 AF2 spread slot emitted by emitAfSpread(3); the input tap
		is the AFS-keyed relocation mux emitted here.
		'''
		if not self.onewire:
			return []
		return [
			'',
			'    ow0_sh_en_n <= not shslv_ow0_en;',
			'    ow0_dq_ren <= p4_ren(7);',
			'    ow0_dq_in  <= prt4_in(7)',
			'                  when p4_afs((3 * 7) + 2 downto 3 * 7) = "010"',
			"                  else '1';",
			'    ow0: entity work.OneWire',
			'        port map (',
			'            clk         => mclk,',
			'            resetn      => resetn,',
			'            irq_ow      => irq_ow0,',
			'            ClkMem      => mclk,',
			'            EnMemPeriph => ow0_sh_en_n,',
			'            WEn         => sh_wen_n,',
			'            MABPart     => sh_addr(5 downto 0),',
			'            wdata       => sh_wdata,',
			'            rdata_out   => ow0_sh_rdata,',
			'            OW_DQ_IN    => ow0_dq_in,',
			'            OW_DQ_OUT   => ow0_dq_out,',
			'            OW_DQ_DIR   => ow0_dq_dir);',
		]

	def emitDmaDecls(self):
		'''DMA0 (page-2 sub-slot 8, 0x6800) declarative region: fabric nets for the raw-strobe slave
		shim. The two irq levels are auto-declared by emitIrqSignalDecls from the vector names, and
		the master-port nets slice directly into arb_*(numHarts).
		'''
		if not self.dma:
			return []
		return [
			'    signal shslv_dma0_sel, shslv_dma0_en : std_logic;',
			"    signal shslv_rd_dma0    : std_logic := '0';",
			'    signal dma0_sh_rdata    : std_logic_vector(31 downto 0);',
			'    signal dma0_sh_en_n     : std_logic;',
		]

	def emitDmaInstance(self):
		'''DMA0 instance region: the raw-strobe active-low slave en shim and the DMA entity, its master
		port sliced into arb_*(numHarts) at depth 0. The width widening is in emitArbFabricDecls;
		the arbiter, resv, mutex and router generics regrow via nMasters().
		'''
		if not self.dma:
			return []
		n = self.nHarts()			# the DMA is master index numHarts (the LAST slice)
		ns = str(n)
		np1 = str(n + 1)
		we_hi = str(4 * n + 3)
		we_lo = str(4 * n)
		lr_hi = str(2 * n + 1)
		lr_lo = str(2 * n)
		# Tap the existing IE-gated irq_* levels, not the raw flags, none of which is a port.
		# QSPI0 and NFC0 are knob-gated fabric citizens, so their taps are conditional.
		qspiTap = 'irq_qspi0_rxf' if self.qspi else "'0'"
		nfcTap = 'irq_nfc0_rxf' if self.nfc else "'0'"
		lines = [
			'',
			'    dma0_sh_en_n <= not shslv_dma0_en;',
			'    dma0: entity work.DMA',
			'        generic map (NCH => ' + str(self.dmaChannels) + ', AW => SH_AW)',
			'        port map (',
			'            clk         => mclk,',
			'            resetn      => resetn,',
			'            ClkMem      => mclk,',
			'            EnMemPeriph => dma0_sh_en_n,',
			'            WEn         => sh_wen_n,',
			'            MABPart     => sh_addr(5 downto 0),',
			'            wdata       => sh_wdata,',
			'            rdata_out   => dma0_sh_rdata,',
			'            m_req       => arb_req(' + ns + '),',
			'            m_we        => arb_we(' + we_hi + ' downto ' + we_lo + '),',
			'            m_addr      => arb_addr(' + np1 + '*SH_AW-1 downto ' + ns + '*SH_AW),',
			'            m_wdata     => arb_wdata(' + np1 + '*32-1 downto ' + ns + '*32),',
			'            m_gnt       => arb_gnt(' + ns + '),',
			'            m_done      => arb_done(' + ns + '),',
			'            m_rdata     => arb_rdata,',
			'            trig_uart0_rc  => irq_uart0_rc,',
			'            trig_qspi0_rxf => ' + qspiTap + ',',
			'            trig_nfc0_rxf  => ' + nfcTap + ',',
			'            irq_done    => irq_dma0_done,',
			'            irq_err     => irq_dma0_err);',
			'    arb_lrsc(' + lr_hi + ' downto ' + lr_lo + ') <= "00";',
			"    arb_lock(" + ns + ") <= '0';",
		]
		# The T0 and T1 GO tasks, the EV10-EV12 event pulses and ch_busy
		return self.evfabInsertTaps(lines, '            m_rdata     => arb_rdata,', 'dma0')

	def emitI2ctDecls(self):
		'''I2CT0 (hardware-autonomous I2C target, page-2 sub-slot 10, 0x6A00) declarative region:
		fabric nets for the raw-strobe shim plus the open-drain DIR scalars. No input signal is
		declared: SDA_IN and SCL_IN fan out from the existing sda0_in and scl0_in.
		'''
		if not self.i2ctarget:
			return []
		return [
			'    signal shslv_i2ct0_sel, shslv_i2ct0_en : std_logic;',
			"    signal shslv_rd_i2ct0   : std_logic := '0';",
			'    signal i2ct0_sh_rdata   : std_logic_vector(31 downto 0);',
			'    signal i2ct0_sh_en_n    : std_logic;',
			'    signal i2ct0_sda_dir, i2ct0_scl_dir : std_logic;',
			'    signal sda0_dir_mrg,  scl0_dir_mrg  : std_logic;',
		]

	def emitI2ctInstance(self):
		'''I2CT0 instance region: the raw-strobe active-low en shim and the I2CTarget entity.
		SDA_IN/SCL_IN are pure fanout from sda0_in/scl0_in; SDA_DIR/SCL_DIR drive the new dir
		scalars, whose wired-AND merge into the sda0/scl0 planes is a separate shared-RTL edit.
		'''
		if not self.i2ctarget:
			return []
		lines = [
			'',
			'    i2ct0_sh_en_n <= not shslv_i2ct0_en;',
			'    i2ct0: entity work.I2CTarget',
			'        port map (',
			'            clk         => mclk,',
			'            resetn      => resetn,',
			'            irq_ae      => irq_i2ct0_ae,',
			'            irq_data    => irq_i2ct0_data,',
			'            ClkMem      => mclk,',
			'            EnMemPeriph => i2ct0_sh_en_n,',
			'            WEn         => sh_wen_n,',
			'            MABPart     => sh_addr(5 downto 0),',
			'            wdata       => sh_wdata,',
			'            rdata_out   => i2ct0_sh_rdata,',
			'            SDA_IN      => sda0_in,',
			'            SDA_DIR     => i2ct0_sda_dir,',
			'            SCL_IN      => scl0_in,',
			'            SCL_DIR     => i2ct0_scl_dir);',
			'',
			'    sda0_dir_mrg <= sda0_dir or i2ct0_sda_dir;',
			'    scl0_dir_mrg <= scl0_dir or i2ct0_scl_dir;',
		]
		# EV14 producer tap
		return self.evfabInsertTaps(lines, '            irq_data    => irq_i2ct0_data,', 'i2ct0')

	# PINMUX, the spare-pad pin multiplexer at the IRQ-router page top quarter (0x7C00). Three regions and
	# one text rewrite: the pad port group, the declarations, the instance with its slot
	# aggregates, and the rename that lets the block's input reductions merge onto the
	# peripherals' existing pad-input relocation muxes. Every one of them emits NOTHING when
	# the knob is off, which is what keeps a pin-mux-less configuration byte-identical.

	def pinmuxFnRow(self, name):
		"""One PINMUX_FN row with its conditional spellings resolved against this configuration."""
		row = dict(PINMUX_FN[name])
		for key in ('out', 'oen', 'ren'):
			v = row.get(key)
			if isinstance(v, tuple):
				flag, whenTrue, whenFalse = v
				row[key] = whenTrue if getattr(self, flag, False) else whenFalse
		return row

	def pinmuxSlotBit(self, slot, pad):
		"""The flattened index of slot `slot` of pad `pad`: slot-major, as GPIO flattens its
		alternate-function planes, so the whole plane of a function is contiguous.
		"""
		return slot * self.pinmuxPads + pad

	def pinmuxBits(self, width, ones):
		"""A bit-string literal of `width` bits with `ones` set, MSB first, which is how
		PINMUX.vhd's positional normalisation reads a generic.
		"""
		return ''.join('1' if b in ones else '0' for b in range(width - 1, -1, -1))

	def pinmuxMergeNets(self):
		"""The pad-input nets at least one pad's menu reaches, in PINMUX_MERGE order, each with
		the list of (slot, pad, bit) triples whose slot_in bit carries it.
		"""
		out = []
		for net in PINMUX_MERGE:
			taps = []
			for pad, row in enumerate(self.pinmuxMenu):
				for slot, name in enumerate(row):
					fn = self.pinmuxFnRow(name)
					if fn.get('in') == net:
						taps.append((slot, pad, fn.get('inbit')))
			if taps:
				out.append((net, PINMUX_MERGE[net], taps))
		return out

	def emitPinmuxPorts(self):
		"""The pmx pad port group. The pads are MCU ENTITY ports and not package balls: which
		ball each one bonds to is the pad ring's business, and config/PadRing.json carries only
		what the package model in generate.py places. pmx_in takes a default so an instantiation
		that does not connect the group -- hdl/common/tb/riscv_tb.vhd, whose component
		declaration predates it -- still elaborates.
		"""
		if not self.pinmux:
			return []
		hi = str(self.pinmuxPads - 1)
		return [
			' ' * 8 + 'pmx_in'.ljust(14) + ': in  std_logic_vector(' + hi + ' downto 0) := (others => \'0\');',
			' ' * 8 + 'pmx_out'.ljust(14) + ': out std_logic_vector(' + hi + ' downto 0);',
			' ' * 8 + 'pmx_dir'.ljust(14) + ': out std_logic_vector(' + hi + ' downto 0);',
			' ' * 8 + 'pmx_ren'.ljust(14) + ': out std_logic_vector(' + hi + ' downto 0);',
		]

	def emitPinmuxDecls(self):
		"""PINMUX declarative region: the native-slave fabric nets, the four slot vectors, the
		five configuration constants, and one `<net>_home` plus one reduction scalar per merged
		pad-input net.
		"""
		if not self.pinmux:
			return []
		n = self.pinmuxPads
		mm = self.pinmuxMaxMenu
		w = n * mm
		menuLen, inonly, od, pren, idle = [], set(), set(), set(), set()
		for pad, row in enumerate(self.pinmuxMenu):
			menuLen.append(len(row))
			for slot, name in enumerate(row):
				fn = self.pinmuxFnRow(name)
				b = self.pinmuxSlotBit(slot, pad)
				if fn['pol'] == 'in':
					inonly.add(b)
				elif fn['pol'] == 'od':
					od.add(b)
				if fn.get('pull'):
					pren.add(b)
				if fn.get('idle') == '1':
					idle.add(b)
		# A slot no pad reaches idles HIGH, the safe level for a receiver: a function whose
		# menu slot does not exist must never look like a start bit or a held-low bus.
		for pad in range(n):
			for slot in range(len(self.pinmuxMenu[pad]), mm):
				idle.add(self.pinmuxSlotBit(slot, pad))
		lenBits = ''.join(format(menuLen[p], '04b') for p in range(n - 1, -1, -1))
		lines = [
			'    signal shslv_pinmux0_sel, shslv_pinmux0_en : std_logic;',
			"    signal shslv_rd_pinmux0 : std_logic := '0';",
			'    signal pinmux0_sh_rdata : std_logic_vector(31 downto 0);',
			'    signal pinmux0_sh_en_n  : std_logic;',
			'    signal pmx_slot_out     : std_logic_vector(' + str(w - 1) + ' downto 0);',
			'    signal pmx_slot_oen     : std_logic_vector(' + str(w - 1) + ' downto 0);',
			'    signal pmx_slot_ren     : std_logic_vector(' + str(w - 1) + ' downto 0);',
			'    signal pmx_slot_in      : std_logic_vector(' + str(w - 1) + ' downto 0);',
			'    signal pmx_sel          : std_logic_vector(' + str(4 * n - 1) + ' downto 0);',
			'    constant PMX_MENU_LEN   : std_logic_vector(' + str(4 * n - 1) + ' downto 0) :=',
			'        "' + lenBits + '";',
			'    constant PMX_POL_INONLY : std_logic_vector(' + str(w - 1) + ' downto 0) :=',
			'        "' + self.pinmuxBits(w, inonly) + '";',
			'    constant PMX_POL_OD     : std_logic_vector(' + str(w - 1) + ' downto 0) :=',
			'        "' + self.pinmuxBits(w, od) + '";',
			'    constant PMX_POL_REN    : std_logic_vector(' + str(w - 1) + ' downto 0) :=',
			'        "' + self.pinmuxBits(w, pren) + '";',
			'    constant PMX_SLOT_IDLE  : std_logic_vector(' + str(w - 1) + ' downto 0) :=',
			'        "' + self.pinmuxBits(w, idle) + '";',
		]
		merges = self.pinmuxMergeNets()
		if merges:
			for net, spec, _taps in merges:
				if spec['width'] == 1:
					lines.append('    signal ' + (net + '_home').ljust(17) + ' : std_logic;')
					lines.append('    signal ' + ('pmx_' + net).ljust(17) + ' : std_logic;')
				else:
					rng = ' : std_logic_vector(' + str(spec['width'] - 1) + ' downto 0);'
					lines.append('    signal ' + (net + '_home').ljust(17) + rng)
					lines.append('    signal ' + ('pmx_' + net).ljust(17) + rng)
		return lines

	def emitPinmuxInstance(self):
		"""PINMUX instance region: the raw-strobe active-low en shim, the three slot aggregates
		built from the per-pad menu, the PINMUX entity, and the input reductions and merges.
		"""
		if not self.pinmux:
			return []
		n = self.pinmuxPads
		mm = self.pinmuxMaxMenu
		lines = [
			'',
			'    pinmux0_sh_en_n <= not shslv_pinmux0_en;',
		]
		# The three fan-in aggregates. Slot-major, one entry per live (pad, slot); every bit a
		# menu does not reach reads '0', which the refused-code guard never looks at anyway.
		for key, sig, dflt in (('out', 'pmx_slot_out', "'0'"),
		                       ('oen', 'pmx_slot_oen', "'0'"),
		                       ('ren', 'pmx_slot_ren', "'0'")):
			lines.append('    ' + sig + ' <= (')
			for pad, row in enumerate(self.pinmuxMenu):
				for slot, name in enumerate(row):
					fn = self.pinmuxFnRow(name)
					src = fn.get(key, "'0'")
					b = self.pinmuxSlotBit(slot, pad)
					entry = '        %d => %s,' % (b, src)
					lines.append('    ' + entry)
			lines.append('        others => ' + dflt + ');')
		lines.extend([
			'    pinmux0: entity work.PINMUX',
			'        generic map (',
			'            NPADS          => ' + str(n) + ',',
			'            MAXMENU        => ' + str(mm) + ',',
			'            MENU_LEN       => PMX_MENU_LEN,',
			'            POL_INONLY     => PMX_POL_INONLY,',
			'            POL_OD         => PMX_POL_OD,',
			'            POL_REN        => PMX_POL_REN,',
			'            SLOT_IDLE      => PMX_SLOT_IDLE,',
			# The pad terminal polarities, from the MemoryMap constants rather than literals:
			# OEN and REN on the tphn pad are ACTIVE LOW. See PAD_POL_* at the top of this file
			# for what passing true here did.
			'            PadOUTPosLogic => ' + PAD_POL_OUT + ',',
			'            PadOENPosLogic => ' + PAD_POL_OEN + ',',
			'            PadRENPosLogic => ' + PAD_POL_REN + ')',
			'        port map (',
			'            resetn      => resetn,',
			'            clk_mem     => mclk,',
			'            en          => pinmux0_sh_en_n,',
			'            wen         => sh_wen_n,',
			'            write_data  => sh_wdata,',
			'            read_data   => pinmux0_sh_rdata,',
			'            addr_periph => sh_addr(7 downto 2),',
			'            pmx_in      => pmx_in,',
			'            pmx_out_out => pmx_out,',
			'            pmx_oen_out => pmx_dir,',
			'            pmx_ren_out => pmx_ren,',
			'            slot_out_in => pmx_slot_out,',
			'            slot_oen_in => pmx_slot_oen,',
			'            slot_ren_in => pmx_slot_ren,',
			'            slot_in_out => pmx_slot_in,',
			'            PMXSEL_out  => pmx_sel);',
		])
		merges = self.pinmuxMergeNets()
		if merges:
			for net, spec, taps in merges:
				op = ' and ' if spec['idle'] == '1' else ' or '
				if spec['width'] == 1:
					terms = ['pmx_slot_in(%d)' % self.pinmuxSlotBit(sl, pd) for sl, pd, _ in taps]
					lines.extend(wrapAssign('    pmx_' + net + ' <= ' + op.join(terms) + ';'))
					lines.append('    ' + net + ' <= ' + net + '_home ' + op.strip()
						+ ' pmx_' + net + ';')
				else:
					for bit in range(spec['width']):
						terms = ['pmx_slot_in(%d)' % self.pinmuxSlotBit(sl, pd)
							for sl, pd, ib in taps if ib == bit]
						if terms:
							lines.extend(wrapAssign('    pmx_%s(%d) <= %s;' % (net, bit, op.join(terms))))
						else:
							lines.append("    pmx_%s(%d) <= '%s';" % (net, bit, spec['idle']))
					lines.append('    ' + net + ' <= ' + net + '_home ' + op.strip()
						+ ' pmx_' + net + ';')
		return lines

	def pinmuxRenameHomes(self, lines):
		"""Rename the one concurrent assignment of each merged pad-input net to <net>_home, so
		the pin mux can drive the net itself from the reduction. EXACTLY one assignment per net
		(per bit, for a vector) must match, and the method raises rather than guessing: a silent
		miss would leave the pin mux's contribution unreachable and the peripheral reading only
		its home pad. With the knob off nothing is renamed and the file is unchanged.
		"""
		if not self.pinmux:
			return lines
		out = list(lines)
		for net, spec, _taps in self.pinmuxMergeNets():
			targets = ([net] if spec['bits'] is None
				else ['%s(%d)' % (net, b) for b in range(spec['bits'])])
			for target in targets:
				pat = re.compile(r'^(\s*)' + re.escape(target) + r'(\s*<=)')
				# The pin mux's OWN merge line assigns the same target from <net>_home; it is
				# the consumer of this rename, not a candidate for it.
				hits = [i for i, l in enumerate(out)
					if pat.match(l) and (net + '_home') not in l]
				if len(hits) != 1:
					raise Exception('mcu_vhd: the PINMUX input merge expects exactly one '
						'concurrent assignment of %s in the generated entity, found %d; '
						'PINMUX_MERGE and the relocation mux that drives it have drifted.'
						% (target, len(hits)))
				i = hits[0]
				if spec['bits'] is None:
					repl = net + '_home'
				else:
					repl = target.replace(net, net + '_home', 1)
				out[i] = pat.sub(lambda m, r=repl: m.group(1) + r + m.group(2), out[i], count=1)
		return out

	def emitTrngDecls(self):
		'''TRNG0 (ring-oscillator entropy source, page-2 sub-slot 9, 0x6900) declarative region:
		fabric nets for the raw-strobe shim plus the four entropy fan-out scalars wiring trng0 to
		its sibling u_ro instance. No pad signals: the RO ensemble is internal fabric.
		'''
		if not self.trng:
			return []
		return [
			'    signal shslv_trng0_sel, shslv_trng0_en : std_logic;',
			"    signal shslv_rd_trng0   : std_logic := '0';",
			'    signal trng0_sh_rdata   : std_logic_vector(31 downto 0);',
			'    signal trng0_sh_en_n    : std_logic;',
			'    signal trng0_ro_enable  : std_logic;',
			'    signal trng0_ro_sel     : std_logic_vector(3 downto 0);',
			'    signal trng0_ro_sclk    : std_logic;',
			'    signal trng0_ro_raw     : std_logic;',
		]

	def emitTrngInstance(self):
		'''TRNG0 instance region: the raw-strobe active-low en shim, the TRNG entity and the sibling
		u_ro TrngRoEnsemble wired through the four ro_* scalars. Both take the shared NRO generic
		(trngRings, 4 or 8); the register map is NRO-invariant.
		'''
		if not self.trng:
			return []
		nro = str(self.trngRings)
		lines = [
			'',
			'    trng0_sh_en_n <= not shslv_trng0_en;',
			'    trng0: entity work.TRNG',
			'        generic map (NRO => ' + nro + ')',
			'        port map (',
			'            clk         => mclk,',
			'            resetn      => resetn,',
			'            irq_trng    => irq_trng0,',
			'            ClkMem      => mclk,',
			'            EnMemPeriph => trng0_sh_en_n,',
			'            WEn         => sh_wen_n,',
			'            MABPart     => sh_addr(5 downto 0),',
			'            wdata       => sh_wdata,',
			'            rdata_out   => trng0_sh_rdata,',
			'            ro_enable   => trng0_ro_enable,',
			'            ro_sel      => trng0_ro_sel,',
			'            ro_sclk     => trng0_ro_sclk,',
			'            ro_raw      => trng0_ro_raw);',
			'    u_ro: entity work.TrngRoEnsemble',
			'        generic map (NRO => ' + nro + ')',
			'        port map (',
			'            enable      => trng0_ro_enable,',
			'            sel         => trng0_ro_sel,',
			'            sclk        => trng0_ro_sclk,',
			'            ro_raw      => trng0_ro_raw);',
		]
		# EV13 producer tap, the true data-ready level
		return self.evfabInsertTaps(lines, '            irq_trng    => irq_trng0,', 'trng0')

	# The event and trigger fabric at page-2 sub-slot 11 (0x6B00), plus the whole producer and
	# consumer crossbar wiring. The EVSEL and TASKSEL id tables below are a frozen ABI: rows are
	# (id, net, source block flag attribute, human note). A row whose block is absent from the
	# configuration ties '0' rather than being left open.
	EVFAB_GPIO_EV = 15		# EVFAB EV_GPIO_IDX generic: the event served by the GPIO0 front end

	def evfabEvRows(self):
		'''The 16 ev_in rows: (EVSEL id, tap net or None, present?, note).
		None net at EVFAB_GPIO_EV = generated INSIDE the fabric from gpio0_evin.'''
		return [
			(0,  'evfab0_rtc0_tick',    self.rtc,      'RTC0 tick (P)'),
			(1,  'evfab0_rtc0_alarm',   self.rtc,      'RTC0 alarm (P)'),
			(2,  'evfab0_pwm0_period',  self.pwm,      'PWM0 period boundary (P)'),
			(3,  'evfab0_pwm0_fault',   self.pwm,      'PWM0 fault trip (P)'),
			(4,  'evfab0_tim0_cmp0',    True,          'TIMER0 compare0 (T, timer_clock)'),
			(5,  'evfab0_tim0_ovf',     True,          'TIMER0 overflow (T, timer_clock)'),
			(6,  'evfab0_tim1_cmp0',    self.timer1,   'TIMER1 compare0 (T, timer_clock)'),
			(7,  'evfab0_uart0_rx',     True,          'UART0 rx-done (P)'),
			(8,  'evfab0_nfc0_field',   self.nfc,      'NFC0 field detect (T, smclk)'),
			(9,  'evfab0_nfc0_rxframe', self.nfc,      'NFC0 rx frame (T, smclk)'),
			(10, 'evfab0_dma0_evt_done(0)', self.dma,  'DMA0 ch0 done (P)'),
			(11, 'evfab0_dma0_evt_done(1)', self.dma,  'DMA0 ch1 done (P)'),
			(12, 'evfab0_dma0_evt_err', self.dma,      'DMA0 error, combined (P)'),
			(13, 'evfab0_trng0_drdy',   self.trng,     'TRNG0 data ready (L)'),
			(14, 'evfab0_i2ct0_amf',    self.i2ctarget, 'I2CT0 address match (P)'),
			(15, None,                  True,          'GPIO0 masked edge (served INSIDE the fabric from gpio0_evin)'),
		]

	def emitEvfabDecls(self):
		'''EVFAB0 (event/trigger fabric, page-2 sub-slot 11, 0x6B00) declarative region: the
		native-slave fabric nets for the raw-strobe shim, the crossbar wiring vectors and one named
		tap net per present producer. No en_q register and no irq net at all.
		'''
		if not self.eventFabric:
			return []
		lines = [
			'    signal shslv_evfab0_sel, shslv_evfab0_en : std_logic;',
			"    signal shslv_rd_evfab0  : std_logic := '0';",
			'    signal evfab0_sh_rdata  : std_logic_vector(31 downto 0);',
			'    signal evfab0_sh_en_n   : std_logic;',
			'    signal evfab0_ev_in     : std_logic_vector(15 downto 0);',
			'    signal evfab0_gpio0_evin : std_logic_vector(7 downto 0);',
			'    signal evfab0_task_busy : std_logic_vector(9 downto 0);',
			'    signal evfab0_task_pulse : std_logic_vector(9 downto 0);',
		]
		# Producer tap nets in EVSEL order, only for present blocks. The DMA's are vectors: the
		# block exports a 4-wide evt_done and ch_busy and takes a 4-wide task_go.
		if self.rtc:
			lines.append('    signal evfab0_rtc0_tick, evfab0_rtc0_alarm : std_logic;')
		if self.pwm:
			lines.append('    signal evfab0_pwm0_period, evfab0_pwm0_fault : std_logic;')
		lines.append('    signal evfab0_tim0_cmp0, evfab0_tim0_ovf : std_logic;')
		if self.timer1:
			lines.append('    signal evfab0_tim1_cmp0 : std_logic;')
		lines.append('    signal evfab0_uart0_rx  : std_logic;')
		if self.nfc:
			lines.append('    signal evfab0_nfc0_field, evfab0_nfc0_rxframe : std_logic;')
		if self.dma:
			lines.append('    signal evfab0_dma0_evt_done : std_logic_vector(3 downto 0);')
			lines.append('    signal evfab0_dma0_evt_err  : std_logic;')
			lines.append('    signal evfab0_dma0_ch_busy  : std_logic_vector(3 downto 0);')
			lines.append('    signal evfab0_dma0_task_go  : std_logic_vector(3 downto 0);')
		if self.trng:
			lines.append('    signal evfab0_trng0_drdy : std_logic;')
		if self.i2ctarget:
			lines.append('    signal evfab0_i2ct0_amf : std_logic;')
		return lines

	def emitEvfabInstance(self):
		'''EVFAB0 instance region: the raw-strobe active-low en shim, the crossbar wiring ledger with
		every absent source tied '0', and the EVFAB entity. No generic map: N_CH, N_EV, N_TASK,
		EV_GPIO_IDX, the two EV_MODE words and VER are the entity defaults this wires.
		'''
		if not self.eventFabric:
			return []
		lines = [
			'',
			'    evfab0_sh_en_n <= not shslv_evfab0_en;',
		]
		for (evId, net, present, _note) in self.evfabEvRows():
			idx = 'evfab0_ev_in(' + str(evId) + ')'
			if evId == self.EVFAB_GPIO_EV:
				src = "'0'"
			elif present:
				src = net
			else:
				src = "'0'"
			lines.append('    ' + idx.ljust(21) + '<= ' + src + ';')
		if self.dma:
			lines.append('    evfab0_task_busy(0)  <= evfab0_dma0_ch_busy(0);')
			lines.append('    evfab0_task_busy(1)  <= evfab0_dma0_ch_busy(1);')
		else:
			lines.append("    evfab0_task_busy(0)  <= '0';")
			lines.append("    evfab0_task_busy(1)  <= '0';")
		lines.append("    evfab0_task_busy(5 downto 2) <= (others => '0');")
		if self.npu:
			lines.append('    evfab0_task_busy(6)  <= npu0_active;')
		else:
			lines.append("    evfab0_task_busy(6)  <= '0';")
		lines.append("    evfab0_task_busy(9 downto 7) <= (others => '0');")
		if self.dma:
			lines.append('    evfab0_dma0_task_go <= "00" & evfab0_task_pulse(1 downto 0);')
		lines += [
			'    evfab0: entity work.EVFAB',
			'        port map (',
			'            clk         => mclk,',
			'            resetn      => resetn,',
			'            irq_evfab   => open,',
			'            ClkMem      => mclk,',
			'            EnMemPeriph => evfab0_sh_en_n,',
			'            WEn         => sh_wen_n,',
			'            MABPart     => sh_addr(5 downto 0),',
			'            wdata       => sh_wdata,',
			'            rdata_out   => evfab0_sh_rdata,',
			'            ev_in       => evfab0_ev_in,',
			'            gpio0_evin  => evfab0_gpio0_evin,',
			'            task_busy   => evfab0_task_busy,',
			'            task_pulse  => evfab0_task_pulse);',
		]
		return lines

	# The producer and consumer tap port-map lines, keyed by instance. They are emitted into the
	# --@GEN:evfab-taps:<inst>@ markers in the fixed and side templates, and inline by the
	# generated instance emitters. Every one of these formals has a VHDL default on an in port
	# or is an out port that may stay unassociated, so a cut without the fabric omits the lines
	# and stays byte-identical.
	def emitEvfabTaps(self, instKey):
		if not self.eventFabric:
			return []
		taps = {
			# fixed-template instances
			'gpio0': [
				'            evt_edge_raw    => evfab0_gpio0_evin,',
				'            task_outset     => evfab0_task_pulse(7),',
				'            task_outclr     => evfab0_task_pulse(8),',
			],
			'uart0': [
				'            evt_rx       => evfab0_uart0_rx,',
			],
			'timer0': [
				'            evt_compare0 => evfab0_tim0_cmp0,',
				'            evt_overflow => evfab0_tim0_ovf,',
				'            task_start   => evfab0_task_pulse(2),',
				'            task_stop    => evfab0_task_pulse(3),',
			],
			# side-template instances
			'timer1': [
				'            evt_compare0 => evfab0_tim1_cmp0,',
			],
			'npu0': [
				'            task_think      => evfab0_task_pulse(6),',
			],
			# instances emitted by this module, inserted through evfabInsertTaps
			'rtc0': [
				'            evt_alarm   => evfab0_rtc0_alarm,',
				'            evt_tick    => evfab0_rtc0_tick,',
			],
			'pwm0': [
				'            evt_period  => evfab0_pwm0_period,',
				'            evt_fault   => evfab0_pwm0_fault,',
				'            task_flttrig => evfab0_task_pulse(4),',
			],
			'nfc0': [
				'            evt_field    => evfab0_nfc0_field,',
				'            evt_rxframe  => evfab0_nfc0_rxframe,',
			],
			'dma0': [
				'            task_go     => evfab0_dma0_task_go,',
				'            evt_done    => evfab0_dma0_evt_done,',
				'            evt_err     => evfab0_dma0_evt_err,',
				'            ch_busy     => evfab0_dma0_ch_busy,',
			],
			'trng0': [
				'            evt_drdy    => evfab0_trng0_drdy,',
			],
			'i2ct0': [
				'            evt_amf     => evfab0_i2ct0_amf,',
			],
			'pwr0': [
				'            task_wake    => evfab0_task_pulse(5),',
			],
		}
		if instKey not in taps:
			raise Exception('MCU.vhd emitter: no EVFAB tap group for instance "' + instKey + '"')
		return taps[instKey]

	def evfabInsertTaps(self, lines, anchor, instKey):
		'''Insert instKey's EVFAB tap port-map lines directly after `anchor`. The anchor already ends
		in a comma, so the insertion never touches the map's last association. Raises if the anchor
		moved, because a silent miss would drop a tap.
		'''
		if not self.eventFabric:
			return lines
		if anchor not in lines:
			raise Exception('MCU.vhd emitter: EVFAB tap anchor "' + anchor.strip()
				+ '" not found in the ' + instKey + ' instance region')
		at = lines.index(anchor)
		return lines[:at + 1] + self.emitEvfabTaps(instKey) + lines[at + 1:]

	def emitGpio45Decls(self, port):
		'''Mission B: GPIO4 (port 5) / GPIO5 (port 6) declarative region — the
		registered-read shim nets, the register/AF-plane signals, and (in configs
		that route them) the peripheral-input nets GPIO4/5 drive from the pads.'''
		gi = port - 1
		lines = [
			'    signal shslv_gpio%d_sel, shslv_gpio%d_en : std_logic;' % (gi, gi),
			"    signal shslv_rd_gpio%d   : std_logic := '0';" % gi,
			'    signal gpio%d_sh_rdata   : std_logic_vector(31 downto 0);' % gi,
			'    signal gpio%d_sh_en_n    : std_logic;' % gi,
			'    signal p%d_out, p%d_dir, p%d_ren : std_logic_vector(7 downto 0);' % (port, port, port),
			'    signal p%d_afs           : std_logic_vector(23 downto 0);' % port,
			'    signal afunc%d_out, afunc%d_dir, afunc%d_ren : std_logic_vector(7 downto 0);' % (port, port, port),
			'    signal afunc%d_af1_out, afunc%d_af1_dir, afunc%d_af1_ren : std_logic_vector(7 downto 0);' % (port, port, port),
			'    signal afunc%d_all_out   : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);' % port,
			'    signal afunc%d_all_dir   : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);' % port,
			'    signal afunc%d_all_ren   : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);' % port,
		]
		if port == 5 and self.i3c:
			lines.append('    signal i3c0_sda_in, i3c0_scl_in : std_logic;')
		if port == 6 and self.nfc:
			lines.append('    signal nfc0_rf_clk, nfc0_rf_rx, nfc0_field_detect : std_logic;')
		return lines

	def emitGpioBusInstance(self, port, af1Lines, muxLines):
		'''Common tail: AF-plane flatten + the GPIO instance + shim.'''
		gi = port - 1
		flat = lambda sfx: wrapAssign('    afunc%d_all_%s <= ' % (port, sfx)
			+ ' & '.join(['afunc_none'] * 6 + ['afunc%d_af1_%s' % (port, sfx), 'afunc%d_%s' % (port, sfx)]) + ';')
		lines = []
		lines.append('    gpio%d_sh_en_n <= not shslv_gpio%d_en;' % (gi, gi))
		lines.append('    afunc%d_out <= p%d_out;' % (port, port))
		lines.append('    afunc%d_dir <= p%d_dir;' % (port, port))
		lines.append('    afunc%d_ren <= p%d_ren;' % (port, port))
		lines += af1Lines
		lines += flat('out') + flat('dir') + flat('ren')
		lines += muxLines
		lines.append('    gpio%d: entity work.GPIO' % gi)
		lines.append('        generic map (')
		lines.append('            num_pins        => 8,')
		# NUM_AFS was MemoryMap.GPIO_NUM_AFS read from inside GPIO.vhd; it is a generic now so that
		# entity can drop the memory-map clause. MCU.vhd `use`s the memory map anyway, so the
		# constant is passed from here.
		lines.append('            NUM_AFS         => GPIO_NUM_AFS,')
		lines.append('            PadOUTPosLogic  => ' + PAD_POL_OUT + ',')
		lines.append('            PadDIRPosLogic  => ' + PAD_POL_OEN + ',')
		lines.append('            PadRENPosLogic  => ' + PAD_POL_REN + ',')
		lines.append('            RstValPxOUT     => RstValP%dOUT,' % port)
		lines.append('            RstValPxDIR     => RstValP%dDIR,' % port)
		lines.append('            RstValPxSEL     => RstValP%dSEL,' % port)
		lines.append('            RstValPxREN     => RstValP%dREN,' % port)
		lines.append('            RstValPxAFS     => RstValP%dAFS' % port)
		lines.append('        )')
		lines.append('        port map (')
		lines.append('            resetn          => resetn,')
		lines.append('            irq             => irq_gpio%d,' % gi)
		lines.append('            clk_mem         => mclk,')
		lines.append('            en              => gpio%d_sh_en_n,' % gi)
		lines.append('            wen             => sh_wen_n,')
		lines.append('            write_data      => sh_wdata,')
		lines.append('            read_data       => gpio%d_sh_rdata,' % gi)
		lines.append('            addr_periph     => sh_addr(5 downto 0),')
		lines.append('            prt_in          => prt%d_in,' % port)
		lines.append('            prt_out_out     => prt%d_out,' % port)
		lines.append('            prt_dir_out     => prt%d_dir,' % port)
		lines.append('            prt_ren_out     => prt%d_ren,' % port)
		lines.append('            PxOUT_out       => p%d_out,' % port)
		lines.append('            PxDIR_out       => p%d_dir,' % port)
		lines.append('            PxREN_out       => p%d_ren,' % port)
		lines.append('            PxSEL_out       => open,')
		lines.append('            PxAFS_out       => p%d_afs,' % port)
		lines.append('            alt_func_out_in => afunc%d_all_out,' % port)
		lines.append('            alt_func_dir_in => afunc%d_all_dir,' % port)
		lines.append('            alt_func_ren_in => afunc%d_all_ren' % port)
		lines.append('    );')
		return lines

	def emitGpio4Instance(self):
		'''Mission B: GPIO4 (port 5) instance — AF1 = QSPI0 (P5.0-5) + I3C0 (P5.6/7)
		when present, Hi-Z otherwise; the P5 input muxes route the QSPI IO and I3C
		SDA/SCL pad inputs back to the controllers (D4).'''
		af1 = []
		mux = []
		if self.qspi or self.i3c:
			# AF1 output plane
			def cell(idx, sig, note):
				return "            %d => %s," % (idx, sig) if idx != 0 else "            %d => %s" % (idx, sig)
			# out
			outMap = {
				7: 'i3c0_scl_out' if self.i3c else "'0'",
				6: 'i3c0_sda_out' if self.i3c else "'0'",
				5: 'qspi_io_out(3)' if self.qspi else "'0'",
				4: 'qspi_io_out(2)' if self.qspi else "'0'",
				3: 'qspi_io_out(1)' if self.qspi else "'0'",
				2: 'qspi_io_out(0)' if self.qspi else "'0'",
				1: 'qspi_cs_out' if self.qspi else "'0'",
				0: 'qspi_sck_out' if self.qspi else "'0'",
			}
			dirMap = {
				7: 'i3c0_scl_dir' if self.i3c else "'0'",
				6: 'i3c0_sda_dir' if self.i3c else "'0'",
				5: 'qspi_io_dir(3)' if self.qspi else "'0'",
				4: 'qspi_io_dir(2)' if self.qspi else "'0'",
				3: 'qspi_io_dir(1)' if self.qspi else "'0'",
				2: 'qspi_io_dir(0)' if self.qspi else "'0'",
				1: 'qspi_cs_dir' if self.qspi else "'0'",
				0: 'qspi_sck_dir' if self.qspi else "'0'",
			}
			af1.append('    afunc5_af1_out <= (')
			for b in range(7, -1, -1):
				af1.append('        %d => %s%s' % (b, outMap[b], '' if b == 0 else ','))
			af1.append('    );')
			af1.append('    afunc5_af1_dir <= (')
			for b in range(7, -1, -1):
				af1.append('        %d => %s%s' % (b, dirMap[b], '' if b == 0 else ','))
			af1.append('    );')
			# The ren plane follows the register pull preference PxREN; I3C pull-ups reach the pads
			# this way when the pin is in AF1 mode.
			af1.append('    afunc5_af1_ren <= p5_ren;')
			# Input muxes, AFS-keyed and always visible, like the I2C relocations
			if self.qspi:
				for k in range(4):
					pin = 2 + k
					mux.append('    qspi_io_in(%d) <= prt5_in(%d) when p5_afs((3 * %d) + 2 downto 3 * %d) = "001" else \'0\';' % (k, pin, pin, pin))
			if self.i3c:
				mux.append('    i3c0_sda_in <= prt5_in(6) when p5_afs((3 * 6) + 2 downto 3 * 6) = "001" else \'1\';')
				mux.append('    i3c0_scl_in <= prt5_in(7) when p5_afs((3 * 7) + 2 downto 3 * 7) = "001" else \'1\';')
		else:
			af1.append('    afunc5_af1_out <= afunc_none;')
			af1.append('    afunc5_af1_dir <= afunc_none;')
			af1.append('    afunc5_af1_ren <= afunc_none;')
		head = [
			'',
		]
		return head + self.emitGpioBusInstance(5, af1, mux)

	def emitGpio5Instance(self):
		'''GPIO5 (port 6) instance: AF1 is the NFC0 digital AFE on P6.0-5 when present, Hi-Z otherwise.
		P6.0-2 are NFC inputs, P6.3-5 NFC outputs, P6.6/7 spare plain GPIO carrying the PGOOD and
		strap direct taps when fieldPower is on.
		'''
		af1 = []
		mux = []
		if self.nfc:
			outMap = {
				7: "'0'", 6: "'0'",
				5: 'nfc0_afe_en',
				4: 'nfc0_rf_tx_en',
				3: 'nfc0_rf_txmod',
				2: "'0'", 1: "'0'", 0: "'0'",
			}
			# P6.0-2 are inputs, so AF dir is '0'; P6.3-5 are outputs, so AF dir is '1'.
			dirMap = {7: "'0'", 6: "'0'", 5: "'1'", 4: "'1'", 3: "'1'",
				2: "'0'", 1: "'0'", 0: "'0'"}
			af1.append('    afunc6_af1_out <= (')
			for b in range(7, -1, -1):
				af1.append('        %d => %s%s' % (b, outMap[b], '' if b == 0 else ','))
			af1.append('    );')
			af1.append('    afunc6_af1_dir <= (')
			for b in range(7, -1, -1):
				af1.append('        %d => %s%s' % (b, dirMap[b], '' if b == 0 else ','))
			af1.append('    );')
			af1.append('    afunc6_af1_ren <= p6_ren;')
			mux.append('    nfc0_rf_clk       <= prt6_in(0) when p6_afs((3 * 0) + 2 downto 3 * 0) = "001" else \'0\';')
			mux.append('    nfc0_rf_rx        <= prt6_in(1) when p6_afs((3 * 1) + 2 downto 3 * 1) = "001" else \'1\';')
			mux.append('    nfc0_field_detect <= prt6_in(2) when p6_afs((3 * 2) + 2 downto 3 * 2) = "001" else \'0\';')
		else:
			af1.append('    afunc6_af1_out <= afunc_none;')
			af1.append('    afunc6_af1_dir <= afunc_none;')
			af1.append('    afunc6_af1_ren <= afunc_none;')
		head = [
			'',
		]
		return head + self.emitGpioBusInstance(6, af1, mux)

	def gfCount(self):
		'''Number of 32-bit GlitchFilter instances = ceil(NUM_IRQ_SRCS / 32).
		3 at the Castalia default (85 sources) and with I3C (94); 4 with NFC
		(98 sources cross the third 32-bit boundary).'''
		return (len(self.irqVectors) + 31) // 32

	def emitIrqGfDecls(self):
		'''irq_comb and gf_out width, sized to the glitch-filter count rather than fixed at 96 bits. At
		gfCount = 3 this reproduces the golden master byte-identically.
		'''
		w = str(32 * self.gfCount() - 1)
		return [
			'    signal irq_comb         : std_logic_vector(' + w + ' downto 0);',
			'    signal irq_deglitch     : std_logic_vector(NUM_IRQ_SRCS -1 downto 0);',
			'    signal gf_out           : std_logic_vector(' + w + ' downto 0);',
		]

	def emitIrqGfInstances(self):
		'''The 32-bit GlitchFilter instances, one per 32 sources, plus the irq_deglitch slice.
		Geometry-driven rather than three fixed instances, so a four-instance chip elaborates; at
		gfCount = 3 it is byte-identical.
		'''
		lines = []
		for i in range(self.gfCount()):
			hi = str(32 * i + 31)
			lo = str(32 * i)
			lines.append('    irq_gf' + str(i) + ' : entity work.GlitchFilter')
			lines.append('        port map')
			lines.append('        (')
			lines.append('            IrqGlitchy    => irq_comb(' + hi + ' downto ' + lo + '),')
			lines.append('            IrqDeglitched => gf_out(' + hi + ' downto ' + lo + ')')
			lines.append('        );')
		lines.append('    irq_deglitch <= gf_out(NUM_IRQ_SRCS-1 downto 0);')
		return lines

	def emitPolarityShims(self):
		ind = ' ' * 4
		lines = []
		# The capture-clock strobe re-register, emitted first so every group below can reference
		# its _q signal.
		capture = [n for (ns, p) in self.shimGroups for n in ns if n in CAPTURE_CLOCK]
		if capture:
			lines += [
				ind + 'snapshot_strobe_reg: process(mclk)',
				ind + 'begin',
				ind + '    if falling_edge(mclk) then',
			]
			qpad = max(len('shslv_' + self.shslv[n]['sel'] + '_en_q') for n in capture)
			for n in capture:
				q = 'shslv_' + self.shslv[n]['sel'] + '_en_q'
				lines.append(ind + '        ' + q.ljust(qpad) + ' <= shslv_' + self.shslv[n]['sel'] + '_en;')
			lines += [
				ind + '    end if;',
				ind + 'end process;',
				'',
			]
		for gi, (names, pad) in enumerate(self.shimGroups):
			for name in names:
				shim = self.shslv[name]['shim'] + '_sh_en_n'
				if name in CAPTURE_CLOCK:
					lines.append(ind + shim.ljust(pad) + '<= not shslv_' + self.shslv[name]['sel'] + '_en_q;')
				else:
					lines.append(ind + shim.ljust(pad) + '<= not shslv_' + self.shslv[name]['sel'] + '_en;')
			if gi == 0:
				lines.append(ind + 'sh_wen_n <= not sh_we;')
				lines.append('')
		return lines

	# N-hart region emitters. Every emitter reproduces the golden master byte-identically at
	# numHarts=4, which check_mcu_vhd.py STRICT grades; the per-hart digits, widths, slice
	# bounds and count prose are computed from numHarts. Alignment paddings are the golden
	# master's columns, widened only when a longer name at h >= 10 forces it.

	def nHarts(self):
		'''The hart count. One hart is allowed: the N-hart region emitters fold their tile regions away
		at N = 1, emitting one hart 0, the fabric it masters and no tiles.
		'''
		n = self.gen.NumHarts
		if type(n) != int or n < 1:
			raise Exception('MCU.vhd emitter: numHarts must be an int >= 1 for the MCU_MP template, got ' + str(n))
		return n

	def nMasters(self):
		'''The arbiter master count: numHarts, plus one for the DMA engine and one for the Debug Module
		where present. The DMA takes the slice after the harts, and with both absent this degenerates
		to numHarts, which keeps the default byte-identical.
		'''
		return self.nHarts() + (1 if self.dma else 0) + (1 if self.debug else 0)

	def pwrHarts(self):
		'''The hart count pwr_ctrl sees, which is nHarts() in both shapes. The always-on hart is hart 0
		and never had a power-domain row, and every hart 1..N-1 is a gateable channel tile.
		'''
		return self.nHarts()

	def tileTop(self):
		'''Exclusive upper bound of the hart_tile TILE loops, 1..tileTop()-1, which is nHarts(): the
		orchestrator is hart 0 and hart 0 was never in this range.
		'''
		return self.nHarts()

	def apertures(self):
		'''CPR3/R3: the read-only TCM aperture bases, index = hart. [] = no
		aperture fabric, and every aperture emitter folds to nothing.'''
		return self.tcmWindows

	def sigDecl(self, name, rest):
		'''Architecture signal declaration at the golden master's name pad.'''
		return ' ' * 4 + 'signal ' + name.ljust(max(17, len(name) + 1)) + ': ' + rest

	def clintAddrW(self):
		'''CLINT word-address width from the description's register slots, cross-checked against the
		layout formula clint.vhd implements. Raises if generate.py's CLINT layout drifts.
		'''
		n = self.nHarts()
		mtimeSlot = ((4 * n + 15) // 16) * 4
		slots = {}
		maxSlot = 0
		for r in self.periph('CLINT').Registers:
			slots[r.Name] = r.RegisterMemorySlot
			if r.RegisterMemorySlot > maxSlot:
				maxSlot = r.RegisterMemorySlot
		if slots.get('MTIMEL') != mtimeSlot or slots.get('MTIMECMP0L') != mtimeSlot + 4 \
				or maxSlot != mtimeSlot + 4 + 2 * n - 1:
			raise Exception('MCU.vhd emitter: CLINT register layout does not match the A0/A1 formula '
				+ '(mtime lo at word ' + str(mtimeSlot) + ', mtimecmp at +4 .. +4+2N-1) '
				+ EMDASH + ' generate.py and clint.vhd must agree')
		return _clog2(maxSlot + 1)

	def emitA0Ports(self):
		'''The pass/fail observation ports of testPorts.a0: hart 0's plain `a0`, then one a0_h per
		tile hart. Without the option emitTileRawDecls declares them as signals of the same names.
		'''
		if not self.a0Ports:
			return []
		return [' ' * 8 + 'a0  : out std_logic_vector(31 downto 0);', ''] + [
			' ' * 8 + 'a0_' + str(h) + ' : out std_logic_vector(31 downto 0);' for h in range(1, self.nHarts())]

	def emitArbFabricDecls(self):
		# Bus widths follow nMasters = numHarts, plus the DMA engine at index numHarts when
		# present. The hart-tiles comment keeps numHarts-1, because the DMA is not a hart tile.
		n = self.nHarts()
		M = self.nMasters()
		nm1 = str(n - 1)		# hart-tiles range in the comment (unchanged by the DMA)
		Ms = str(M)
		Mm1 = str(M - 1)
		lines = []
		lines.append(self.sigDecl('arb_lrsc', 'std_logic_vector(' + Ms + '*2-1 downto 0);'))
		lines.append(self.sigDecl('arb_scfail', 'std_logic_vector(' + Mm1 + ' downto 0);'))
		lines.append(self.sigDecl('arb_resvvld', 'std_logic_vector(' + Mm1 + ' downto 0);'))
		lines.append(self.sigDecl('sh_we_raw', 'std_logic_vector(3 downto 0);'))
		lines.append(' ' * 4 + 'signal arb_req, arb_gnt, arb_done : std_logic_vector(' + Mm1 + ' downto 0);')
		lines.append(self.sigDecl('arb_lock', 'std_logic_vector(' + Mm1 + ' downto 0);'))
		lines.append(self.sigDecl('arb_we', 'std_logic_vector(' + Ms + '*4-1 downto 0);'))
		lines.append(self.sigDecl('arb_addr', 'std_logic_vector(' + Ms + '*SH_AW-1 downto 0);'))
		lines.append(self.sigDecl('arb_wdata', 'std_logic_vector(' + Ms + '*32-1 downto 0);'))
		lines.append(self.sigDecl('arb_rdata', 'std_logic_vector(31 downto 0);'))
		return lines

	def emitClintIrqDecls(self):
		nm1 = str(self.nHarts() - 1)
		return [self.sigDecl('clint_msip', 'std_logic_vector(' + nm1 + ' downto 0);'),
			self.sigDecl('clint_mtip', 'std_logic_vector(' + nm1 + ' downto 0);')]

	def emitMeipDecl(self):
		# One registered external-IRQ wire per hart, replacing the NHARTS*NUM_IRQS enable fan-out,
		# plus the WDT hooks into SYSTEM0.
		return [self.sigDecl('meip', 'std_logic_vector(' + str(self.nHarts() - 1) + ' downto 0);'),
			self.sigDecl('wdt_irq_routed', 'std_logic;'),
			self.sigDecl('wdt_irq_complete', 'std_logic;')]

	def emitPdDecls(self):
		# The power-domain vectors span the gateable tiles 1..N-1, which is every hart but hart 0
		# in both shapes: the orchestrator is hart 0 and has no domain.
		rng = 'std_logic_vector(' + str(self.pwrHarts() - 1) + ' downto 1);'
		# The three signals that bind to pwr_ctrl ports carry the same width floor the entity does,
		# so the association is width-exact at N = 1. pwr_ctrl declares pd_iso_en, pd_sleep and
		# pd_rstn over maximum(NHARTS-1,1) downto 1 because a null-range port is legal VHDL and
		# simulates but Genus rejects it (CDFG-235), so a single-hart chip would elaborate and boot
		# and still fail to synthesize. For every pwrHarts() >= 2 this is str(pwrHarts()-1) exactly,
		# so the emission stays byte-identical on every multi-hart chip.
		# tile_rstn is not floored: it is a top-level signal rather than a pwr_ctrl port, and at
		# N = 1 it is a null vector that nothing reads.
		pdrng = ('std_logic_vector(' + str(max(self.pwrHarts() - 1, 1))
			 + ' downto 1);')
		lines = [self.sigDecl(nm, pdrng)
			 for nm in ('pd_iso_en', 'pd_sleep', 'pd_rstn')]
		lines.append(self.sigDecl('tile_rstn', rng))
		# The hold-in-reset boot gate, a pwr0 output whose reset value '1' means released, and
		# hart 0's folded reset. Hart 0 had no fold before the gate.
		lines.append(self.sigDecl('pgood_rstn', "std_logic := '1';"))
		lines.append(self.sigDecl('hart0_rstn', 'std_logic;'))
		return lines

	def emitTileRawDecls(self):
		# _raw nets exist to pass the isolation clamps, so they cover the clamped tiles 1..N-1
		# only. Hart 0 drives the arbiter and the testbench directly.
		n = self.tileTop()
		lines = []
		for kind, rng in [('req', 'std_logic;'), ('we', 'std_logic_vector(3 downto 0);'),
				('addr', 'std_logic_vector(SH_AW-1 downto 0);'), ('wdata', 'std_logic_vector(31 downto 0);'),
				('lrsc', 'std_logic_vector(1 downto 0);'), ('lock', 'std_logic;')]:
			for h in range(1, n):
				lines.append(self.sigDecl('tile' + str(h) + '_' + kind + '_raw', rng))
		# The TCM aperture port's two outputs cross the power boundary like every other tile output
		# and get the same clamp treatment; the consequence is spelled out at the clamp itself.
		for h in range(1, n):
			if self.apertures():
				lines.append(self.sigDecl('tile' + str(h) + '_tcmrd_raw', 'std_logic_vector(31 downto 0);'))
				lines.append(self.sigDecl('tile' + str(h) + '_tcmdone_raw', 'std_logic;'))
		for h in range(1, n):
			lines.append(self.sigDecl('a0_' + str(h) + '_raw', 'std_logic_vector(31 downto 0);'))
		if not self.a0Ports:
			# The benches read each hart's a0 here, by external name.
			for a0 in ['a0'] + ['a0_' + str(h) for h in range(1, self.nHarts())]:
				lines.append(self.sigDecl(a0, 'std_logic_vector(31 downto 0);'))
		return lines

	def emitShMasterDecl(self):
		# sh_master width follows the arbiter master width, masterW = max(2, clog2(nMasters)):
		# 2 bits at numHarts=4, 3 bits when the DMA is present and nMasters is 5.
		w = self.masterW()
		return [self.sigDecl('sh_master', 'std_logic_vector(' + str(w - 1) + ' downto 0);')]

	def coreGenericLines(self, tile=False):
		'''The core ISA and privilege generic associations plus the debug pair, shared by every
		hart-instance emitter. tile=True only chooses the constant prefix, so the per-class policy
		cannot fork between constant and association; ENABLE_IF_AHEAD and ENABLE_DEBUG stay CORE_*.
		'''
		pfx = 'TILE_' if tile else 'CORE_'
		def _g(generic):
			return ('            ' + ('ENABLE_' + generic).ljust(17) + ' => '
				+ pfx + 'ENABLE_' + generic + ',')
		lines = []
		lines.append(_g('MUL'))
		lines.append(_g('DIV'))
		lines.append(_g('ATOMICS'))
		lines.append(_g('COMPRESSED'))
		lines.append(_g('BITMANIP'))
		lines.append(_g('ZICOND'))
		lines.append(_g('ZCB'))
		lines.append(_g('ZIMOP'))
		lines.append(_g('ZIHINT'))
		lines.append(_g('ZIHPM'))
		lines.append(_g('ZAWRS'))
		lines.append(_g('ZABHA'))
		lines.append(_g('ZACAS'))
		lines.append(_g('ZICBOZ'))
		lines.append(_g('ZCMP'))
		lines.append(_g('ZCMT'))
		lines.append(_g('ZBKB'))
		lines.append(_g('ZBKC'))
		lines.append(_g('ZBKX'))
		lines.append(_g('ZKN'))
		lines.append(_g('ZFINX'))
		# Fetch-ahead is passed unconditionally, on every tile and both flavours: the constant
		# carries the value, so there is no knob branch here and no way for one instance to end up
		# on a different fetch behaviour than its neighbours. It is also what makes the wrapper
		# entity defaults load-bearing: a bare `elaborate hart_tile` takes the entity default while
		# this line wires the constant, and tools/python/check_entity_defaults.py holds the two
		# equal.
		lines.append('            ENABLE_IF_AHEAD   => CORE_ENABLE_IF_AHEAD,')
		lines.append(_g('TRAPCSR'))
		lines.append(_g('UMODE'))
		lines.append(_g('PMP'))
		lines.append('            ' + 'PMP_ENTRIES'.ljust(17) + ' => ' + pfx + 'PMP_ENTRIES,')
		# Core-side debug mode.
		#   Knob off: DEBUG_ENTRY_ADDR is not named, so the hart_tile and vesta entity default
		#     stands, and the three dbg_* ports are left unconnected at their '0' entity
		#     defaults. check_mcu_vhd.py STRICT pins that shape.
		#   Knob on: DEBUG_ENTRY_ADDR is passed explicitly as 0x00010780, the shared-window debug
		#     entry page, because a tile's TCM is unreachable from the shared bus and the Debug
		#     Module cannot place code in a TCM. Since B26 (2026-11-28) the VHDL declaration
		#     defaults are ALSO 0x00010780: the hardened tiles are elaborated bare (no MCU.vhd), so
		#     whatever the default says is what the silicon does, and fp22b vectored to the old
		#     0xBE00 default. tools/python/check_tile_boundary_generics.py gates the two apart.
		#     The override is emitted by all three hart emitters, which is why they share this list.
		if self.debug:
			lines.append('            ENABLE_DEBUG      => CORE_ENABLE_DEBUG,')
			lines.append('            DEBUG_ENTRY_ADDR  => x"00010780"')
		else:
			lines.append('            ENABLE_DEBUG      => CORE_ENABLE_DEBUG')
		return lines

	def emitHart0Instance(self):
		'''Hart 0, instantiated from entity work.orch_tile on an orchestrator config and from
		entity work.hart_tile otherwise; every other line of the region is the same. The
		orchestrator inherits hart 0's wiring bundle wholesale.
		'''
		nm1 = str(self.nHarts() - 1)
		ent = 'orch_tile' if self.orch else 'hart_tile'
		lines = []
		lines.append('    hart0: entity work.' + ent)
		lines.append('        generic map (')
		lines.append('            PC_RST_VAL     => x"00000000",')
		lines.append('            SH_AW          => SH_AW,')
		lines.extend(self.coreGenericLines())
		lines.append('        )')
		lines.append('        port map (')
		lines.append('            clk       => mclk,')
		lines.append('            resetn    => hart0_rstn,')
		lines.append('            sleep     => sleep_cpu,')
		lines.append('            hart_id   => x"00000000",')
		lines.append('            msip_in   => clint_msip(0),')
		lines.append('            mtip_in   => clint_mtip(0),')
		lines.append('            meip_in   => meip(0),')
		if self.debug:
			# Hart 0 is on the always-on domain, so its dbg_halted needs no isolation clamp and
			# connects straight to the DM.
			lines.append('            dbg_haltreq      => dbg_haltreq(0),')
			lines.append('            dbg_resethaltreq => dbg_resethaltreq(0),')
			lines.append('            dbg_halted       => dbg_halted(0),')
		lines.append('            flash_mem_en  => mem_en_flash,')
		lines.append('            flash_clk_mem => clk_mem_flash,')
		lines.append('            flash_mab     => mab_flash,')
		lines.append('            flash_dout    => flash_dout,')
		lines.append('            sh_req    => arb_req(0),')
		lines.append('            sh_we     => arb_we(3 downto 0),')
		lines.append('            sh_addr   => arb_addr(SH_AW-1 downto 0),')
		lines.append('            sh_wdata  => arb_wdata(31 downto 0),')
		lines.append('            sh_gnt    => arb_gnt(0),')
		lines.append('            sh_done   => arb_done(0),')
		lines.append('            sh_rdata  => arb_rdata,')
		lines.append('            sh_lrsc   => arb_lrsc(1 downto 0),')
		lines.append('            sh_scfail => arb_scfail(0),')
		lines.append('            sh_resv_valid => arb_resvvld(0),')
		lines.append('            sh_lock   => arb_lock(0),')
		lines.append('            tcm_pgen  => pgen_mem(1),')
		lines.append("            tcm_retn  => '1',")
		lines.extend(self.tcmExtPortLines(0))
		lines.append("            pd_sleep  => '0',")
		lines.append("            pd_iso_en => '0',")
		lines.append('            trap_flag => trap_out,')
		lines.append('            a0        => a0')
		lines.append('        );')
		return lines

	def dmMasterIndex(self):
		'''The Debug Module's arbiter master slice. The DMA keeps index numHarts unconditionally, so a
		dma-on debug-off build is unchanged, and the DM takes the slice after it. This is the one
		place the index is decided, because two masters cannot come from two computations.
		'''
		if not self.debug:
			raise Exception('MCU.vhd emitter: dmMasterIndex() with debug off')
		return self.nHarts() + (1 if self.dma else 0)


	def emitDmiPorts(self):
		'''The eight DMI ports on the MCU entity, for testPorts.rawDmi. Every input has a default, so
		an instantiation may leave them out.
		'''
		if not self.rawDmi:
			return []
		return [
			'',
			' ' * 8 + "dmi_req_valid : in  std_logic := '0';",
			' ' * 8 + 'dmi_req_op    : in  std_logic_vector(1 downto 0) := "00";',
			' ' * 8 + "dmi_req_addr  : in  std_logic_vector(6 downto 0) := (others => '0');",
			' ' * 8 + "dmi_req_data  : in  std_logic_vector(31 downto 0) := (others => '0');",
			' ' * 8 + 'dmi_req_ready : out std_logic;',
			' ' * 8 + 'dmi_rsp_valid : out std_logic;',
			' ' * 8 + 'dmi_rsp_data  : out std_logic_vector(31 downto 0);',
			' ' * 8 + 'dmi_rsp_op    : out std_logic_vector(1 downto 0);',
		]

	def emitJtagPorts(self):
		'''The five JTAG pins on the MCU entity, with debug.enable.
		trstn defaults '0', holding the TAP in reset, which makes the DTM inert in every bench.
		'''
		if not self.debug:
			return []
		return [
			'',
			' ' * 8 + "tck   : in  std_logic := '0';",
			' ' * 8 + "tms   : in  std_logic := '0';",
			' ' * 8 + "tdi   : in  std_logic := '0';",
			' ' * 8 + 'tdo   : out std_logic;',
			' ' * 8 + "trstn : in  std_logic := '0';",
		]

	def emitDebugDecls(self):
		'''D2: the declarative half of the Debug Module hookup.'''
		if not self.debug:
			return []
		n = self.nHarts()
		nm1 = str(n - 1)
		return [
			self.sigDecl('dbg_haltreq', 'std_logic_vector(' + nm1 + ' downto 0);'),
			self.sigDecl('dbg_resethaltreq', 'std_logic_vector(' + nm1 + ' downto 0);'),
			self.sigDecl('dbg_halted', 'std_logic_vector(' + nm1 + ' downto 0);'),
			# Only the clamped tiles need a _raw halted wire; hart 0 connects straight to the DM
			# because it is always-on in both shapes.
			self.sigDecl('dbg_halted_raw', 'std_logic_vector(' + str(self.tileTop() - 1) + ' downto 1);'),
			self.sigDecl('dbg_unavail', 'std_logic_vector(' + nm1 + ' downto 0);'),
			'',
			self.sigDecl('dm_req_valid', 'std_logic;'),
			self.sigDecl('dm_req_op', 'std_logic_vector(1 downto 0);'),
			self.sigDecl('dm_req_addr', 'std_logic_vector(6 downto 0);'),
			self.sigDecl('dm_req_data', 'std_logic_vector(31 downto 0);'),
			self.sigDecl('dm_req_ready', 'std_logic;'),
			self.sigDecl('dm_rsp_valid', 'std_logic;'),
			self.sigDecl('dm_rsp_data', 'std_logic_vector(31 downto 0);'),
			self.sigDecl('dm_rsp_op', 'std_logic_vector(1 downto 0);'),
		] + ([] if not self.rawDmi else [
			self.sigDecl('dtm_req_valid', 'std_logic;'),
			self.sigDecl('dtm_req_op', 'std_logic_vector(1 downto 0);'),
			self.sigDecl('dtm_req_addr', 'std_logic_vector(6 downto 0);'),
			self.sigDecl('dtm_req_data', 'std_logic_vector(31 downto 0);'),
		])

	def emitDebugInstance(self):
		'''D2: the Debug Module instance + its unavail derivation + the arbiter
		master-slice wiring and the D18-style lrsc/lock ties.'''
		if not self.debug:
			return []
		n = self.nHarts()
		k = self.dmMasterIndex()
		ks = str(k)
		kp1 = str(k + 1)
		lines = [
			'',
			"    dbg_unavail(0) <= not hart0_rstn;",
		]
		for h in range(1, self.tileTop()):
			hs = str(h)
			lines.append('    dbg_unavail(' + hs + ') <= pd_iso_en(' + hs
				+ ') or not tile_rstn(' + hs + ');')
		lines += [
			'',
			'    dm0: entity work.debug_module',
			'        generic map (ENABLE_DEBUG => CORE_ENABLE_DEBUG, NHARTS => ' + str(n) + ',',
			'                     SH_AW => SH_AW,',
			'                     DATA0_ADDR => x"00010680", FLAGS_ADDR => x"00010700",',
			'                     ENTRY_ADDR => x"00010780")',
			'        port map (',
			'            clk    => mclk,',
			'            resetn => resetn,',
			'            dmi_req_valid => dm_req_valid,',
			'            dmi_req_op    => dm_req_op,',
			'            dmi_req_addr  => dm_req_addr,',
			'            dmi_req_data  => dm_req_data,',
			'            dmi_req_ready => dm_req_ready,',
			'            dmi_rsp_valid => dm_rsp_valid,',
			'            dmi_rsp_data  => dm_rsp_data,',
			'            dmi_rsp_op    => dm_rsp_op,',
			'            dbg_haltreq      => dbg_haltreq,',
			'            dbg_resethaltreq => dbg_resethaltreq,',
			'            dbg_halted       => dbg_halted,',
			'            hart_unavail     => dbg_unavail,',
			'            m_req   => arb_req(' + ks + '),',
			'            m_we    => arb_we(' + str(4 * k + 3) + ' downto ' + str(4 * k) + '),',
			'            m_addr  => arb_addr(' + kp1 + '*SH_AW-1 downto ' + ks + '*SH_AW),',
			'            m_wdata => arb_wdata(' + kp1 + '*32-1 downto ' + ks + '*32),',
			'            m_gnt   => arb_gnt(' + ks + '),',
			'            m_done  => arb_done(' + ks + '),',
			'            m_rdata => arb_rdata);',
			'    arb_lrsc(' + str(2 * k + 1) + ' downto ' + str(2 * k) + ') <= "00";',
			"    arb_lock(" + ks + ") <= '0';",
		]
		lines += self.emitJtagInstance()
		return lines

	def emitJtagInstance(self):
		'''The JTAG DTM beside dm0. With testPorts.rawDmi a select on dmi_req_valid merges the raw
		dmi_* ports in, so an undriven bus cannot put X into the DM.
		'''
		if not self.debug:
			return []
		req = 'dtm_req_' if self.rawDmi else 'dm_req_'
		lines = [
			'',
			'    dtm0: entity work.jtag_dtm',
			'        generic map (ENABLE_DEBUG => CORE_ENABLE_DEBUG,',
			'                     IDCODE      => x"' + self.jtagIdcode() + '",',
			'                     IDLE_CYCLES => ' + str(self.jtagIdleCycles()) + ')',
			'        port map (',
			'            tck    => tck,',
			'            tms    => tms,',
			'            tdi    => tdi,',
			'            tdo    => tdo,',
			'            trstn  => trstn,',
			'            clk    => mclk,',
			'            resetn => resetn,',
			'            dmi_req_valid => ' + req + 'valid,',
			'            dmi_req_op    => ' + req + 'op,',
			'            dmi_req_addr  => ' + req + 'addr,',
			'            dmi_req_data  => ' + req + 'data,',
			'            dmi_req_ready => dm_req_ready,',
			'            dmi_rsp_valid => dm_rsp_valid,',
			'            dmi_rsp_data  => dm_rsp_data,',
			'            dmi_rsp_op    => dm_rsp_op);',
		]
		if self.rawDmi:
			lines += [
				'',
				'    dm_req_valid <= dmi_req_valid or dtm_req_valid;',
				"    dm_req_op    <= dmi_req_op   when dmi_req_valid = '1' else dtm_req_op;",
				"    dm_req_addr  <= dmi_req_addr when dmi_req_valid = '1' else dtm_req_addr;",
				"    dm_req_data  <= dmi_req_data when dmi_req_valid = '1' else dtm_req_data;",
				'    dmi_req_ready <= dm_req_ready;',
				'    dmi_rsp_valid <= dm_rsp_valid;',
				'    dmi_rsp_data  <= dm_rsp_data;',
				'    dmi_rsp_op    <= dm_rsp_op;',
			]
		return lines

	def jtagIdcode(self):
		'''The JTAG IDCODE as eight hex digits, selected by chip identity: version 1, partnum 0xCA57 or
		0xA265, manufid 0x777, LSB 1 as 1149.1 mandates. The discriminator is deliberately both the
		config's chipName and numHarts == 18, and every shipped config agrees under both halves.
		'''
		if self.isArgusFamily():
			return '1A265EEF'
		return '1CA57EEF'

	def isArgusFamily(self):
		return isArgusFamily(self.nHarts(), self.chipNameConfigured)

	def jtagIdleCycles(self):
		'''dtmcs.idle [14:12] in TCK cycles, and it is truthful rather than advertising 0 while
		enforcing a hidden requirement. 7 covers the worst class with a cycle of margin and is the
		maximum the 3-bit field can express, so rounding up costs only debugger throughput.
		'''
		return 7

	def masterW(self):
		'''mp_arbiter s_master, mutex_bank and irq_router master width, sized to nMasters, so enabling
		the DMA grows it across all three in lockstep. Degenerates to the numHarts value when the
		DMA is off, which keeps the default byte-identical.
		'''
		return max(2, _clog2(self.nMasters()))

	def emitArbGeneric(self):
		# MW, the s_master width, is emitted only when it differs from the RTL default 2. N and MW
		# follow nMasters: enabling the DMA takes N to 5 and MW to 3, since 2**MW >= N needs MW=3
		# at N=5.
		mw = self.masterW()
		return [' ' * 8 + 'generic map (N => ' + str(self.nMasters()) + ', ADDR_WIDTH => SH_AW, DATA_WIDTH => 32'
			+ ('' if mw == 2 else ', MW => ' + str(mw)) + ')']

	def emitResvGeneric(self):
		# N follows nMasters so resv_unit's one-hot gnt-to-cur decode reaches index numHarts, the
		# DMA. A DMA plain write keys cur=numHarts and kills matching reservations, which keeps
		# cross-hart LR/SC sound across a DMA write.
		return [' ' * 8 + 'generic map (N => ' + str(self.nMasters()) + ', ADDR_WIDTH => SH_AW)']

	def emitClintInstance(self):
		n = self.nHarts()
		addrW = self.clintAddrW()
		# The clint.vhd ADDR_W generic default of 4 is the default shape; only non-default widths
		# are passed explicitly.
		gm = 'generic map (NHARTS => ' + str(n) + (')' if addrW == 4 else ', ADDR_W => ' + str(addrW) + ')')
		lines = []
		lines.append('    clint0: entity work.clint')
		lines.append(' ' * 8 + gm)
		lines.append('        port map (')
		lines.append('            clk    => mclk,')
		lines.append('            resetn => resetn,')
		lines.append('            en     => shslv_clint_en,')
		lines.append('            we     => sh_we,')
		lines.append('            addr   => sh_addr(' + str(addrW - 1) + ' downto 0),')
		lines.append('            wdata  => sh_wdata,')
		lines.append('            rdata  => clint_rdata,')
		lines.append('            msip   => clint_msip,')
		lines.append('            mtip   => clint_mtip')
		lines.append('        );')
		return lines

	def emitIrqRouterInstance(self):
		n = self.nHarts()
		nm1 = str(n - 1)
		# ADDR_W is fixed at 10, a full-page decode with CLAIM at word 512, which is the RTL
		# default, so the generic is never emitted. MW follows the arbiter's s_master width and is
		# emitted only when it differs from the RTL default 2.
		mw = self.masterW()
		lines = []
		lines.append('    irtr0: entity work.irq_router')
		# CLINT_SIP and CLINT_TIP are associated explicitly from MemoryMap: irq_router cannot see
		# the package, because it compiles standalone in run_irq_router.sh and
		# //hdl/common/tb:irq_router_rtl, so its 83 and 84 declaration defaults only happen to match
		# today's map. See irq_router.vhd:152.
		lines.append('        generic map (NHARTS => ' + str(n) + ', NUM_SRCS => NUM_IRQ_SRCS'
			+ ('' if mw == 2 else ', MW => ' + str(mw)) + ',')
		lines.append(' ' * 21 + 'CLINT_SIP => IRQB_CLINT_MSIP, CLINT_TIP => IRQB_CLINT_MTIP)')
		lines.append('        port map (')
		lines.append('            clk          => mclk,')
		lines.append('            resetn       => resetn,')
		lines.append('            en           => shslv_irtr_en,')
		lines.append('            we           => sh_we,')
		lines.append('            addr         => sh_addr(9 downto 0),')
		lines.append('            wdata        => sh_wdata,')
		lines.append('            rdata        => irtr_rdata,')
		lines.append('            master       => sh_master,')
		lines.append('            irq_in       => irq_deglitch,')
		lines.append('            meip_out     => meip,')
		lines.append('            wdt_routed   => wdt_irq_routed,')
		lines.append('            wdt_complete => wdt_irq_complete')
		lines.append('        );')
		return lines

	# Geometry regions: the SH_AW constant, the memory-slave declarations, the bank row and the
	# NPU-conditional verbatim blocks. Every emitter reproduces the golden master
	# byte-identically at SH_AW=15, 4 banks and the NPU present.

	def spliceSideBlock(self, blocks, sourceName, name):
		'''Verbatim side-template block, re-running any inner --@GEN:*@ marker through the region
		emitter. Inner markers are resolved here, so they never enter generateMcuVhd's seen and
		expected accounting.
		'''
		if name not in blocks:
			raise Exception('MCU.vhd emitter: ' + sourceName + ' has no block "' + name + '"')
		lines = []
		for line in blocks[name]:
			m = re.match(r'^\s*--@GEN:([A-Za-z0-9:_-]+)@\s*$', line)
			if m:
				lines.extend(self.emitRegion(m.group(1)))
			else:
				lines.append(line)
		return lines

	def npuBlock(self, name):
		'''Verbatim NPU-conditional block from MCU.template.npu.vhd (empty
		when the config drops the NPU).'''
		if not self.npu:
			return []
		return self.spliceSideBlock(self.npuBlocks, 'MCU.template.npu.vhd', name)

	def i2c1Block(self, name):
		'''Verbatim I2C1-conditional block from MCU.template.i2c1.vhd (G1a).'''
		if not self.i2c1:
			return []
		return self.spliceSideBlock(self.i2c1Blocks, 'MCU.template.i2c1.vhd', name)

	def emitI2cFabricDecls(self):
		'''The I2C0/I2C1 shared-window fabric declarations (G1a transcription).'''
		lines = list(I2C_FABRIC_DECLS)
		if not self.i2c1:
			lines = [l for l in lines if 'i2c1' not in l]
		return lines

	def i2ctMergeDirRows(self, lines):
		'''With I2CT0 present, the sda0 and scl0 DIR-plane rows bind the wired-AND merge scalars so
		either engine's drive-low wins on the shared open-drain pads, at all three plane locations.
		OUT rows stay tied '0' and REN rows keep I2C0's pull policy; byte-exact when the knob is off.
		'''
		if not self.i2ctarget:
			return lines
		return [re.sub(r'^(\s*pnum_\w+_(?:sda0|scl0)\s*=> (?:sda0|scl0)_dir)(,?)$', r'\1_mrg\2', l)
			for l in lines]

	def dropRows(self, lines, prefix, drops):
		'''Degrade the aggregate rows of dropped alt functions to '0'. `drops` maps the pnum suffix
		after `prefix` to the literal pin index to select instead, or to None to keep the pnum
		constant because it is not gated with its owner.
		'''
		out = []
		for l in lines:
			m = re.match(r"^(\s*)(" + prefix + r"(\w+))\s*=> [\w']+(,?)$", l)
			if m and m.group(3) in drops:
				l = m.group(1) + (drops[m.group(3)] or m.group(2)) + " => '0'" + m.group(4)
			out.append(l)
		return out

	def emitGpio2Af1Planes(self):
		'''The P3 (GPIO2) AF1 relocation-plane aggregates. Dropped I2C1 and UART1 rows degrade to the
		unassigned hi-Z idiom with a literal pin index, since those pnum constants are gated with
		their owner. The two knobs gate independently; I2CT0 rebinds the DIR rows to the merge.
		'''
		drops = {}
		if not self.i2c1:
			drops.update({'scl1': '3', 'sda1': '2'})
		if not self.uart1:
			drops.update({'rx1': '1', 'tx1': '0'})
		return self.i2ctMergeDirRows(self.dropRows(GPIO2_AF1_PLANES, 'pnum_gpio2_af1_', drops))

	def emitI2cInputMuxes(self):
		'''The I2C input/REN AF-selection muxes (fixed priority: v2 pad > AF1
		pad > home). The I2C1 muxes disappear with the instance.'''
		lines = list(I2C_INPUT_MUXES)
		if not self.i2c1:
			out = []
			skip = 0
			for l in lines:
				if skip:
					if l.rstrip().endswith(';'):
						skip = 0
					continue
				s = l.strip()
				if s.startswith(('sda1_ren_in <=', 'scl1_ren_in <=', 'sda1_in <=', 'scl1_in <=')):
					skip = 1	# each mux runs to its terminating ';'
					continue
				out.append(l)
			lines = out
		return lines

	def emitGpio3PrimaryPlanes(self):
		'''The P4 (GPIO3) primary alt-function aggregates. Dropped I2C1 rows
		keep their pnum choice (the AF0 pnum constants are transcription,
		not gated) but drive the hi-Z '0' idiom.'''
		drops = {} if self.i2c1 else {'scl1': None, 'sda1': None}
		return self.i2ctMergeDirRows(self.dropRows(GPIO3_PRIMARY_PLANES, 'pnum_gpio3_', drops))

	# UART1, SPI1 and TIMER1 config-droppable regions

	def uart1Block(self, name):
		'''Verbatim UART1-conditional block from MCU.template.uart1.vhd.'''
		if not self.uart1:
			return []
		return self.spliceSideBlock(self.uart1Blocks, 'MCU.template.uart1.vhd', name)

	def spi1Block(self, name):
		'''Verbatim SPI1-conditional block from MCU.template.spi1.vhd.'''
		if not self.spi1:
			return []
		return self.spliceSideBlock(self.spi1Blocks, 'MCU.template.spi1.vhd', name)

	def timer1Block(self, name):
		'''Verbatim TIMER1-conditional block from MCU.template.timer1.vhd.'''
		if not self.timer1:
			return []
		return self.spliceSideBlock(self.timer1Blocks, 'MCU.template.timer1.vhd', name)

	def emitMoverFabricDecls(self):
		'''The TIMER, GPIO, SPI1 and UART1 fabric declarations, less the rows of any dropped
		instance.'''
		dropped = [tag for tag, present in (('tim1', self.timer1), ('uart1', self.uart1),
			('spi1', self.spi1)) if not present]
		return [l for l in MOVER_FABRIC_DECLS if not any(tag in l for tag in dropped)]

	def emitSpi1InputTaps(self):
		'''The SPI1 pad input taps on P2.0-3 (disappear with the instance).'''
		return list(SPI1_INPUT_TAPS) if self.spi1 else []

	def emitUart1InputMuxes(self):
		'''The UART1 relocatable-input muxes (RX1/ren; disappear with the
		instance — the pnum_gpio2_af1_tx1/rx1 constants they read are gated).'''
		return list(UART1_INPUT_MUXES) if self.uart1 else []

	def emitGpio1PrimaryPlanes(self):
		'''The P2 (GPIO1) primary alt-function aggregates. Dropped UART1 and SPI1 rows keep their pnum
		choice, AF0 pnum constants being transcription rather than gated, and drive the hi-Z '0'
		idiom; the CS1 manual-toggle passthrough survives an SPI1 drop as a plain-GPIO passthrough.
		'''
		drops = {}
		if not self.uart1:
			drops.update({'rx1': None, 'tx1': None})
		if not self.spi1:
			drops.update({'sck1': None, 'mosi1': None, 'miso1': None})
		return self.dropRows(GPIO1_PRIMARY_PLANES, 'pnum_gpio1_', drops)

	def emitGpio1Af1Planes(self):
		'''The P2 (GPIO1) AF1 relocation-plane aggregates. TIMER1's compare relocations on P2.2/3 and
		I2C1's on P2.4/5 degrade to the '0' idiom with a literal pin index, since those pnum
		constants are gated with their owner.
		'''
		drops = {}
		if not self.timer1:
			drops.update({'t1_cmp0': '2', 't1_cmp1': '3'})
		if not self.i2c1:
			drops.update({'sda1': '4', 'scl1': '5'})
		return self.i2ctMergeDirRows(self.dropRows(GPIO1_AF1_PLANES, 'pnum_gpio1_af1_', drops))

	def emitGpio2TimerMuxes(self):
		'''The TIMER compare-ren / capture-input AF-selection muxes. TIMER1's
		muxes disappear with the instance (their pnum_gpio*_af1_t1_* and
		peripheral-side signals are gated).'''
		lines = list(GPIO2_TIMER_MUXES)
		if self.timer1:
			return lines
		out = []
		skip = 0
		for l in lines:
			if skip:
				skip -= 1
				continue
			s = l.strip()
			if s.startswith(('t1_cmp0_ren_in', 't1_cmp1_ren_in')):
				skip = 4	# 5-line two-stage conditional assignment
				continue
			if s.startswith(('t1_cap0_in', 't1_cap1_in', 't1_cap0_ren_in', 't1_cap1_ren_in')):
				skip = 2	# 3-line conditional assignment
				continue
			out.append(l)
		return out

	def emitGpio2PrimaryPlanes(self):
		'''The P3 (GPIO2) primary alt-function aggregates. Dropped TIMER1 rows keep their pnum choice
		and drive '0'; the t1_cap0 out-plane passthrough survives, referencing no TIMER1 signal.
		'''
		if self.timer1:
			return list(GPIO2_PRIMARY_PLANES)
		return self.dropRows(GPIO2_PRIMARY_PLANES, 'pnum_gpio2_',
			dict.fromkeys(('t1_cmp0', 't1_cmp1', 't1_cap0', 't1_cap1')))

	def emitGpio3Af1Planes(self):
		'''The P4 (GPIO3) AF1 relocation-plane aggregates. TIMER1's capture
		relocations (P4.2/3) and compare relocations (P4.6/7) degrade to the
		'0' idiom with literal pin indices (their pnums are gated).'''
		if self.timer1:
			return list(GPIO3_AF1_PLANES)
		return self.dropRows(GPIO3_AF1_PLANES, 'pnum_gpio3_af1_',
			{'t1_cap0': '2', 't1_cap1': '3', 't1_cmp0': '6', 't1_cmp1': '7'})

	def emitAfSpread(self, gi):
		'''One GPIO port's AF output-spread block: the AF1..AF7 or AF2..AF7 plane aggregates and the
		8-plane flatten, emitted from the description's FromSpread altFuncs, so a dropped source's
		slots read '0'. SPREAD_SIG owns the RTL signal spellings.
		'''
		port = self.periph('GPIO' + str(gi))
		n = gi + 1
		byPin = {}
		for pin in port.Pins:
			byPin[pin.BitNumber] = pin
		lines = []
		planes = range(1, 8) if gi == 0 else range(2, 8)
		for k in planes:
			for sfx in ('out', 'dir', 'ren'):
				srcs = []
				for b in range(7, -1, -1):
					src = "'0'"
					for af in byPin[b].AltFuncs:
						if af.Index == k and getattr(af, 'FromSpread', False):
							src = SPREAD_SIG[af.Name] + '_' + sfx
					srcs.append(src)
				# Positional, pin 7 first; "others" when the port has nothing on this plane.
				if srcs == ["'0'"] * 8:
					lines.append("    afunc%d_af%d_%s <= (others => '0');" % (n, k, sfx))
				else:
					lines.append('    afunc%d_af%d_%s <= (' % (n, k, sfx) + ', '.join(srcs[:4]) + ',')
					lines.append(' ' * 22 + ', '.join(srcs[4:]) + ');')
		for sfx in ('out', 'dir', 'ren'):
			parts = ['afunc%d_af%d_%s' % (n, k, sfx) for k in range(7, 0, -1)]
			parts.append('afunc%d_%s' % (n, sfx))
			lines.extend(wrapAssign('    afunc%d_all_%s <= ' % (n, sfx) + ' & '.join(parts) + ';'))
		return lines

	def emitAnalogTieOffs(self):
		'''The ex-SARADC/AFE alt-function tie-offs. t1_cap1_out's tie leaves
		with TIMER1 (its declaration lives in the TIMER1 pad-decl block).'''
		lines = list(ANALOG_TIE_OFFS)
		if not self.timer1:
			lines = [l for l in lines if not l.strip().startswith('t1_cap1_out')]
		return lines

	def romSize(self):
		'''memory.romSize in bytes: the size of the shared boot ROM slave.'''
		return self.gen.RomSize

	def romPageSize(self):
		'''Bytes covered by one page of the slave sub-decode (s_addr(x:12)).'''
		return 4096 * 4

	def emitShWindowConst(self):
		ind = ' ' * 4
		lines = []
		lines.append(ind + 'constant SH_AW : natural := ' + str(self.shAw) + ';')
		lines.append(ind + 'constant RomAddrBits      : natural := ceil_log2(RomSize / 4);')
		lines.append(ind + 'constant RomMacroAddrBits : natural := ' + str(ROM_MACRO_ADDR_BITS) + ';')
		lines.append(ind + "constant RomSelZeros      : std_logic_vector(SH_AW-1 downto RomAddrBits) := (others => '0');")
		lines.append('')
		return lines

	def emitMemslvDecls(self):
		ind = ' ' * 4
		lines = []
		def decl(name):
			return ind + 'signal ' + name.ljust(17) + ': std_logic;'
		def rddecl(name):
			return ind + 'signal ' + name.ljust(17) + ": std_logic := '0';"
		lines.append(decl('shslv_rom_sel'))
		lines.append(decl('shslv_perwin_sel'))
		lines.append(decl('shslv_pg0_sel'))
		if self.npu:
			lines.append(decl('shslv_npuram_sel'))
		for b in range(self.banks):
			lines.append(decl('shslv_bank' + str(b) + '_sel'))
		lines.append(decl('shslv_rom_en'))
		if self.npu:
			lines.append(decl('shslv_npuram_en'))
		for b in range(self.banks):
			lines.append(decl('shslv_bank' + str(b) + '_en'))
		lines.append(rddecl('shslv_rd_rom'))
		if self.npu:
			lines.append(rddecl('shslv_rd_npuram'))
		for b in range(self.banks):
			lines.append(rddecl('shslv_rd_bank' + str(b)))
		def vdecl(name):
			return ind + 'signal ' + name.ljust(17) + ': std_logic_vector(31 downto 0);'
		lines.append(vdecl('rom_q'))
		for b in range(self.banks):
			lines.append(vdecl('bank' + str(b) + '_q'))
		if self.npu:
			lines.append(vdecl('npuram_q'))
		lines.append(decl('rom_cen_n'))
		if self.npu:
			lines.append(decl('npuram_cen_n'))
		for b in range(self.banks):
			lines.append(decl('bank' + str(b) + '_cen_n'))
		lines.append(ind + 'signal ' + 'shmem_gwen_n'.ljust(17) + ': std_logic;')
		lines.extend(self.emitTcmApertureDecls())
		return lines

	def emitTcmApertureDecls(self):
		'''CPR3/R3: the declarative half of the read-only TCM apertures.'''
		apx = self.apertures()
		if not apx:
			return []
		ind = ' ' * 4
		n = len(apx)
		lines = ['']
		for h in range(n):
			lines.append(ind + 'signal ' + ('shslv_tcmw' + str(h) + '_sel').ljust(17) + ': std_logic;')
		for h in range(n):
			lines.append(ind + 'signal ' + ('shslv_tcmw' + str(h) + '_en').ljust(17) + ': std_logic;')
		for h in range(n):
			lines.append(ind + 'signal ' + ('shslv_rd_tcmw' + str(h)).ljust(17) + ": std_logic := '0';")
		lines.append(ind + 'signal ' + 'tcmw_rdata'.ljust(17) + ': std_logic_vector(31 downto 0);')
		lines.append(ind + 'signal ' + 'tcmw_busy'.ljust(17) + ": std_logic := '0';")
		lines.append(ind + 'signal ' + 'tcmw_en_any'.ljust(17) + ': std_logic;')
		lines.append(ind + 'signal ' + 'tcmw_launch'.ljust(17) + ': std_logic;')
		lines.append(ind + 'signal ' + 'tcmw_stall'.ljust(17) + ': std_logic;')
		lines.append(ind + 'signal ' + 'tcmw_target'.ljust(17) + ': std_logic_vector(' + str(n - 1) + ' downto 0);')
		lines.append(ind + 'signal ' + 'tcmw_dark'.ljust(17) + ': std_logic_vector(' + str(n - 1) + ' downto 0);')
		lines.append(ind + 'signal ' + 'tcmw_done_any'.ljust(17) + ': std_logic;')
		lines.append(ind + 'signal ' + 'tcmw_abort'.ljust(17) + ': std_logic;')
		lines.append(ind + 'signal ' + 'tcmw_q'.ljust(17) + ': std_logic_vector(31 downto 0);')
		lines.append(ind + 'signal ' + 'tcm_ext_req'.ljust(17) + ': std_logic_vector(' + str(n - 1) + ' downto 0);')
		lines.append(ind + 'signal ' + 'tcm_ext_addr'.ljust(17) + ': std_logic_vector(10 downto 0);')
		lines.append(ind + 'signal ' + 'tcm_ext_rdata'.ljust(17) + ': std_logic_vector(' + str(32 * n - 1) + ' downto 0);')
		lines.append(ind + 'signal ' + 'tcm_ext_done'.ljust(17) + ': std_logic_vector(' + str(n - 1) + ' downto 0);')
		return lines

	def emitPgenDecls(self):
		ind = ' ' * 4
		lines = []
		# BLOCKPWR is seven bits wide in every configuration (SYSTEM.vhd's PGEN_mem port). Bits 6:3
		# are the four SYSSHBnOFF fields; one with no bank behind it is writable and does nothing.
		lines.append(ind + 'signal ' + 'pgen_mem'.ljust(17) + ': std_logic_vector(6 downto 0);')
		return lines

	def emitShslvBanner(self):
		return []

	def emitArbStall(self):
		'''The one extra association on the mp_arbiter port map, emitting nothing without an aperture
		fabric. That keeps the golden master byte-identical, while the port's default '0' keeps every
		other instantiation legal.
		'''
		if not self.apertures():
			return []
		return ['            s_stall => tcmw_stall,']

	def emitTcmApertures(self):
		'''The read-only TCM aperture sequencer, behavioural half; the declarations are in
		emitTcmApertureDecls. It keeps the one-cycle enable strobe every other slave sees and extends
		the arbiter's LATCH bubble instead, so the idle cycle the tile needs to rearm is structural.
		'''
		apx = self.apertures()
		if not apx:
			return []
		ind = ' ' * 4
		n = len(apx)
		zeros = "(others => '0')"
		lines = ['']
		for h in range(n):
			lines.append(ind + ('tcmw_target(' + str(h) + ')').ljust(16) + ' <= shslv_tcmw' + str(h) + '_en;')
		lines.append(ind + 'tcmw_en_any'.ljust(16) + ' <= \'1\' when tcmw_target /= "' + '0' * n + '" else \'0\';')
		lines.append(ind + 'tcmw_dark(0)'.ljust(16) + " <= '0';")
		for h in range(1, n):
			lines.append(ind + ('tcmw_dark(' + str(h) + ')').ljust(16) + ' <= pd_iso_en(' + str(h)
				+ ') or not tile_rstn(' + str(h) + ');')
		lines.append(ind + 'tcmw_launch'.ljust(16) + ' <= tcmw_en_any when sh_we = "0000"')
		lines.append(ind + ' ' * 16 + '   and slv2uint(sh_master) = 0')
		lines.append(ind + ' ' * 16 + '   and (tcmw_target and tcmw_dark) = "' + '0' * n + '"')
		lines.append(ind + ' ' * 16 + "   else '0';")
		lines.append(ind + 'tcmw_stall'.ljust(16) + ' <= tcmw_launch or tcmw_busy;')
		lines.append(ind + 'tcmw_done_any'.ljust(16) + ' <= \'1\' when (tcm_ext_req and tcm_ext_done) /= "' + '0' * n + '" else \'0\';')
		lines.append(ind + 'tcmw_abort'.ljust(16) + ' <= \'1\' when (tcm_ext_req and tcmw_dark) /= "' + '0' * n + '" else \'0\';')
		lines.append(ind + 'tcmw_q'.ljust(16) + ' <= ' + ('\n' + ind + ' ' * 19).join(
			['tcm_ext_rdata(' + str(32 * h + 31) + ' downto ' + str(32 * h) + ') when tcm_ext_req(' + str(h) + ") = '1' else"
				for h in range(n)] + [zeros + ';']))
		lines.append('')
		lines.append(ind + 'tcm_aperture: process(mclk, resetn)')
		lines.append(ind + 'begin')
		lines.append(ind * 2 + "if resetn = '0' then")
		lines.append(ind * 3 + 'tcm_ext_req  <= ' + zeros + ';')
		lines.append(ind * 3 + 'tcm_ext_addr <= ' + zeros + ';')
		lines.append(ind * 3 + "tcmw_busy    <= '0';")
		lines.append(ind * 3 + 'tcmw_rdata   <= ' + zeros + ';')
		lines.append(ind * 2 + 'elsif rising_edge(mclk) then')
		lines.append(ind * 3 + "if tcmw_busy = '0' then")
		lines.append(ind * 4 + "if tcmw_en_any = '1' then")
		lines.append(ind * 5 + 'tcm_ext_addr <= sh_addr(10 downto 0);')
		lines.append(ind * 5 + 'tcmw_rdata   <= ' + zeros + ';')
		lines.append(ind * 5 + "if tcmw_launch = '1' then")
		lines.append(ind * 6 + 'tcm_ext_req <= tcmw_target;')
		lines.append(ind * 6 + "tcmw_busy   <= '1';")
		lines.append(ind * 5 + 'end if;')
		lines.append(ind * 4 + 'end if;')
		lines.append(ind * 3 + 'else')
		lines.append(ind * 4 + "if tcmw_done_any = '1' then")
		lines.append(ind * 5 + 'tcmw_rdata  <= tcmw_q;')
		lines.append(ind * 5 + 'tcm_ext_req <= ' + zeros + ';')
		lines.append(ind * 5 + "tcmw_busy   <= '0';")
		lines.append(ind * 4 + "elsif tcmw_abort = '1' then")
		lines.append(ind * 5 + 'tcmw_rdata  <= ' + zeros + ';')
		lines.append(ind * 5 + 'tcm_ext_req <= ' + zeros + ';')
		lines.append(ind * 5 + "tcmw_busy   <= '0';")
		lines.append(ind * 4 + 'end if;')
		lines.append(ind * 3 + 'end if;')
		lines.append(ind * 2 + 'end if;')
		lines.append(ind + 'end process;')
		return lines

	def emitSharedRamBanks(self):
		ind = ' ' * 4
		lines = []
		for b in range(self.banks):
			nm = 'bank' + str(b) + '_cen_n'
			lines.append(ind + nm.ljust(13) + '<= not shslv_bank' + str(b) + '_en;')
		if self.npu:
			lines.append(ind + 'npuram_cen_n'.ljust(13) + '<= not shslv_npuram_en;')
		lines.append(ind + 'rom_cen_n'.ljust(13) + '<= not shslv_rom_en;')
		lines.append(ind + 'shmem_gwen_n <= \'0\' when sh_we /= "0000" else \'1\';')
		for b in range(self.banks):
			lines.append('')
			lines.append(ind + 'shbank' + str(b) + ': entity work.sram1p16k_hvt_pg')
			lines.append(ind * 2 + 'port map (')
			lines.append(ind * 3 + 'Q     => bank' + str(b) + '_q,')
			lines.append(ind * 3 + 'CLK   => mclk,')
			lines.append(ind * 3 + 'CEN   => bank' + str(b) + '_cen_n,')
			lines.append(ind * 3 + 'WEN   => sh_wen_n,')
			lines.append(ind * 3 + 'A     => sh_addr(11 downto 0),')
			lines.append(ind * 3 + 'D     => sh_wdata,')
			lines.append(ind * 3 + 'EMA   => "000",')
			lines.append(ind * 3 + 'GWEN  => shmem_gwen_n,')
			lines.append(ind * 3 + "RETN  => '1',")
			if b < 4:
				# BLOCKPWR bits 6:3 gate shbank0-3, reset on, and contents are lost on gate. Banks 4 and
				# above stay hardwired on, because BLOCKPWR has no bits for them.
				lines.append(ind * 3 + 'PGEN  => pgen_mem(' + str(3 + b) + ')')
			else:
				lines.append(ind * 3 + "PGEN  => '0'")
			lines.append(ind * 2 + ');')
		return lines

	def emitMutexInstance(self):
		'''mtx0 (A2): NMUTEX from the description's MUTEX register count; the
		AW/MW generics and the addr slice follow. At 16 mutexes / 4 harts this
		is the golden master byte-identically (defaults omitted).'''
		nMutex = len(self.periph('MUTEX').Registers)
		aw = _clog2(nMutex)
		if 2**aw != nMutex:
			raise Exception('MCU.vhd emitter: MUTEX register count ' + str(nMutex)
				+ ' must be a power of two (exact word alias, mutex_bank AW)')
		mw = self.masterW()
		# The description's owner-marker field must be exactly MW+1 bits wide: mutex_bank.vhd:70-71
		# zeroes rdata_reg and then drives only rdata_reg(MW downto 0), so bits 31:MW+1 read 0 and a
		# wider published field describes a register the chip does not have. generate.py sizes
		# MTXOWNn from the same expression as masterW(), and this guard is what stops the two
		# drifting. It raises rather than emitting VHDL, so it changes no line of MCU.vhd.
		ownerMsb = None
		for bf in self.periph('MUTEX').Registers[0].BitFields:
			if not bf.Unused:
				ownerMsb = bf.MSB
				break
		if ownerMsb is None:
			raise Exception('MCU.vhd emitter: MUTEX register 0 publishes no owner-marker field')
		if ownerMsb != mw:
			raise Exception('MCU.vhd emitter: mutex_bank MW => ' + str(mw)
				+ ' makes the owner marker bits ' + str(mw) + ':0, but the description'
				+ ' publishes MTXOWN0 with msb=' + str(ownerMsb)
				+ ' (generate.py _mtxOwnerMsb must equal mcu_vhd masterW())')
		gm = 'generic map (NMUTEX => ' + str(nMutex)
		if aw != 4:
			gm += ', AW => ' + str(aw)
		if mw != 2:
			gm += ', MW => ' + str(mw)
		gm += ')'
		lines = []
		lines.append('    mtx0: entity work.mutex_bank')
		lines.append(' ' * 8 + gm)
		lines.append('        port map (')
		lines.append('            clk    => mclk,')
		lines.append('            resetn => resetn,')
		lines.append('            en     => shslv_mtx_en,')
		lines.append('            we     => sh_we,')
		lines.append('            addr   => sh_addr(' + str(aw - 1) + ' downto 0),')
		lines.append('            wdata  => sh_wdata,')
		lines.append('            master => sh_master,')
		lines.append('            rdata  => mtx_rdata')
		lines.append('        );')
		return lines

	def emitPwrInstance(self):
		'''pwr0: the NHARTS generic is emitted when it differs from the RTL default, and the PWRSR word
		count is cross-checked against ceil(N/8). N is pwrHarts, not numHarts, because the
		orchestrator sits outside the MTCMOS fabric and has no PWRCR bit or PWRSR nibble.
		'''
		n = self.pwrHarts()
		nsrw = (n + 7) // 8
		# The register set is PWRCR(0), PWRSR words 1..ceil(N/8), then PWRWAKE(5) and PWRSTS(6) at
		# fixed slots, so PWRSR must stay below 5 and the description's top slot must be PWRSTS.
		# Cross-checked like the CLINT layout, and raises on drift.
		if nsrw >= 5:
			raise Exception('MCU.vhd emitter: PWRSR nibble array (ceil(N/8) words) collides '
				+ 'with the DP-S3 PWRWAKE/PWRSTS words 5/6 ' + EMDASH + ' N > 32 unsupported')
		slots = sorted(r.RegisterMemorySlot for r in self.periph('PWRCTRL').Registers)
		# Word 7 is TASKWKM, the event-fabric task-wake mask (pwr_ctrl.vhd W_TASKWKM = 7). The RTL
		# decoded it while the description lacked it, so this cross-check requires it and a
		# description that drops it raises here rather than publishing a register map missing a
		# register.
		expected = [0] + list(range(1, nsrw + 1)) + [5, 6, 7]
		if slots != expected:
			raise Exception('MCU.vhd emitter: PWRCTRL register layout does not match the A2 '
				+ 'PWRSR nibble-array formula + DP-S3 PWRWAKE/PWRSTS + TASKWKM (expected slots '
				+ str(expected) + ', got ' + str(slots) + ') '
				+ EMDASH + ' generate.py and pwr_ctrl.vhd must agree')
		gm = 'generic map ('
		if n != 4:
			gm += 'NHARTS => ' + str(n) + ', '
		gm += 'T_SEQ => 4, T_RAIL => 256)'
		if self.fieldpower:
			ties = ('prt6_in(7)', 'prt6_in(6)',
				'nfc0_field_detect' if self.nfc else "'0'")
		else:
			ties = ("'1'", "'0'", "'0'")
		lines = []
		lines.append('    pwr0: entity work.pwr_ctrl')
		lines.append(' ' * 8 + gm)
		lines.append('        port map (')
		lines.append('            clk       => mclk,')
		lines.append('            resetn    => resetn,')
		lines.append('            en        => shslv_pwr_en,')
		lines.append('            we        => sh_we,')
		lines.append('            addr      => sh_addr(3 downto 0),')
		lines.append('            wdata     => sh_wdata,')
		lines.append('            rdata     => pwr_rdata,')
		lines.append('            pd_iso_en => pd_iso_en,')
		lines.append('            pd_sleep  => pd_sleep,')
		lines.append('            pd_rstn   => pd_rstn,')
		lines.append('            pgood_pad    => ' + ties[0] + ',')
		lines.append('            strap_pad    => ' + ties[1] + ',')
		lines.append('            field_detect => ' + ties[2] + ',')
		lines.append('            pgood_rstn   => pgood_rstn')
		lines.append('        );')
		# The T5 tile-wake task
		return self.evfabInsertTaps(lines, '            pd_rstn   => pd_rstn,', 'pwr0')

	def emitTileRstn(self):
		# pgood_rstn, the hold-in-reset boot gate, folds into every hart's outer reset: the tiles
		# extend the pd_rstn fold and hart 0 gains the fold it never had. A held hart issues no
		# sh_req, under the outer-reset qualification, so the arbiter sees the same bus silence
		# pd_rstn already guarantees. pgood_rstn resets '1' and stays there unless a strap or
		# software arms the gate, so a normal boot is unperturbed.
		lines = ['    tile_rstn(' + str(h) + ') <= resetn and pd_rstn(' + str(h) + ') and pgood_rstn;'
			for h in range(1, self.tileTop())]
		lines.append('    hart0_rstn <= resetn and pgood_rstn;')
		return lines

	def emitIsoClamps(self):
		# Clamps exist per power domain, so hart 0 has no clamp row: its outputs reach the arbiter
		# and the testbench directly. On an orchestrator configuration hart 0 is the orchestrator,
		# so that statement needs no exception.
		n = self.tileTop()
		lines = []
		for h in range(1, n):
			hs = str(h)
			addrLo = 'SH_AW' if h == 1 else hs + '*SH_AW'
			wdataLo = '32' if h == 1 else hs + '*32'
			rows = [
				('arb_req(' + hs + ')', 'tile' + hs + '_req_raw', "'0'", False),
				('arb_we(' + str(4 * h + 3) + ' downto ' + str(4 * h) + ')', 'tile' + hs + '_we_raw', "(others => '0')", False),
				('arb_addr(' + str(h + 1) + '*SH_AW-1 downto ' + addrLo + ')', 'tile' + hs + '_addr_raw', "(others => '0')", True),
				('arb_wdata(' + str(h + 1) + '*32-1 downto ' + wdataLo + ')', 'tile' + hs + '_wdata_raw', "(others => '0')", True),
				('arb_lrsc(' + str(2 * h + 1) + ' downto ' + str(2 * h) + ')', 'tile' + hs + '_lrsc_raw', '"00"', False),
				('arb_lock(' + hs + ')', 'tile' + hs + '_lock_raw', "'0'", False),
				('a0_' + hs, 'a0_' + hs + '_raw', "(others => '0')", False),
			]
			# dbg_halted is the eighth clamped tile output. It must be here or a dark tile's unpowered
			# output propagates into the always-on Debug Module. Clamping it to '0' is necessary and
			# not sufficient, because '0' is indistinguishable from running, which is why dbg_unavail
			# exists and why the DM consults it before halted.
			if self.debug:
				rows.append(('dbg_halted(' + hs + ')', 'dbg_halted_raw(' + hs + ')', "'0'", False))
			# The TCM aperture port's outputs. The clamp on tcm_ext_done is correct, since a dark tile
			# must not drive the always-on fabric, and it means a gated tile can never complete a
			# transaction initiated from outside it. The aperture FSM therefore synthesizes its own
			# completion-with-zeros off the same pd_iso_en and tile_rstn state, and never waits on this
			# wire for a tile it knows is dark.
			if self.apertures():
				rows.append(('tcm_ext_rdata(' + str(32 * h + 31) + ' downto ' + str(32 * h) + ')',
					'tile' + hs + '_tcmrd_raw', "(others => '0')", True))
				rows.append(('tcm_ext_done(' + hs + ')', 'tile' + hs + '_tcmdone_raw', "'0'", False))
			# An overlay that puts hardware inside the channel tiles adds its outbound signals' clamp
			# rows here, so they get the same treatment every other tile output does: a dark tile
			# drives nothing into the always-on fabric.
			rows.extend(self.overlay.call('mcuIsoClamps', default=[], emitter=self, hart=h))
			# COMPLETENESS OF THIS ROW SET IS GATED, not inspected. A new hart_tile output that
			# reaches the always-on side and gets no row here is a floating pin of a dark domain:
			# it passes synthesis, P&R, LVS and the whole functional regression, because none of
			# those power the domain down. //hdl/common/power:iso_clamp_audit_test reads the
			# generated MCU.vhd back, matches every OUT port of every gated hart_tile instance
			# against these assignments, and fails on an output that is neither clamped here nor
			# carried with a reason in hdl/common/power/iso_clamp_allowlist.json. Isolation is NOT
			# a CPF rule (cpf/hart_tile.cpf has none on purpose), so nothing else checks it.
			# Golden-master columns: short lines pad the left side to 24 and the right to 16; the long
			# addr and wdata pair aligns to itself with one space.
			lhsPad, rhsPad, longPad = 24, 16, 0
			for lhs, rhs, els, lng in rows:
				if lng:
					longPad = max(longPad, len(lhs) + 1)
				else:
					lhsPad = max(lhsPad, len(lhs) + 1)
					rhsPad = max(rhsPad, len(rhs) + 1)
			if h > 1:
				lines.append('')
			for lhs, rhs, els, lng in rows:
				lines.append(' ' * 4 + lhs.ljust(longPad if lng else lhsPad) + '<= '
					+ (rhs + ' ' if lng else rhs.ljust(rhsPad))
					+ 'when pd_iso_en(' + hs + ") = '0' else " + els + ';')
		return lines

	def tileInstance(self, h):
		hs = str(h)
		lines = []
		# An overlay may bind the channel tile to its own pure-wiring wrapper around this same
		# hart_tile: extra macro, extra pins, same hart.
		lines.append('    hart' + hs + ': entity work.'
			+ self.overlay.call('mcuTileEntity', default='hart_tile', emitter=self))
		lines.append('        generic map (')
		lines.append('            PC_RST_VAL     => x"00000000",')
		lines.append('            SH_AW          => SH_AW,')
		lines.extend(self.coreGenericLines(tile=True))
		_ovlGen = self.overlay.lines('mcuTileGenerics', emitter=self, hart=h)
		if _ovlGen:
			lines[-1] = lines[-1] + ','
			lines.extend(_ovlGen)
		lines.append('        )')
		lines.append('        port map (')
		lines.append('            clk       => mclk,')
		lines.append('            resetn    => tile_rstn(' + hs + '),')
		lines.append("            sleep     => '0',")
		lines.append('            hart_id   => x"' + format(h, '08x') + '",')
		lines.append('            msip_in   => clint_msip(' + hs + '),')
		lines.append('            mtip_in   => clint_mtip(' + hs + '),')
		lines.append('            meip_in   => meip(' + hs + '),')
		if self.debug:
			# dbg_halted leaves a gateable domain, so it lands on _raw and passes the iso clamp with
			# every other tile output.
			lines.append('            dbg_haltreq      => dbg_haltreq(' + hs + '),')
			lines.append('            dbg_resethaltreq => dbg_resethaltreq(' + hs + '),')
			lines.append('            dbg_halted       => dbg_halted_raw(' + hs + '),')
		lines.append('            sh_req    => tile' + hs + '_req_raw,')
		lines.append('            sh_we     => tile' + hs + '_we_raw,')
		lines.append('            sh_addr   => tile' + hs + '_addr_raw,')
		lines.append('            sh_wdata  => tile' + hs + '_wdata_raw,')
		lines.append('            sh_gnt    => arb_gnt(' + hs + '),')
		lines.append('            sh_done   => arb_done(' + hs + '),')
		lines.append('            sh_rdata  => arb_rdata,')
		lines.append('            sh_lrsc   => tile' + hs + '_lrsc_raw,')
		lines.append('            sh_scfail => arb_scfail(' + hs + '),')
		lines.append('            sh_resv_valid => arb_resvvld(' + hs + '),')
		lines.append('            sh_lock   => tile' + hs + '_lock_raw,')
		lines.append('            tcm_pgen  => pd_sleep(' + hs + '),')
		lines.append("            tcm_retn  => '1',")
		lines.extend(self.tcmExtPortLines(h))
		lines.append('            pd_sleep  => pd_sleep(' + hs + '),')
		lines.append('            pd_iso_en => pd_iso_en(' + hs + '),')
		lines.append('            trap_flag => open,')
		_ovlPorts = self.overlay.lines('mcuTilePorts', emitter=self, hart=h)
		lines.append('            a0        => a0_' + hs + '_raw' + (',' if _ovlPorts else ''))
		lines.extend(_ovlPorts)
		lines.append('        );')
		return lines

	def emitTileInstances(self):
		# The hart_tile instances are the gateable tiles 1..N-1, which is every hart but hart 0 in
		# both shapes: the orchestrator is hart 0 and rides the hart0-instance region, bound to
		# orch_tile there.
		# The two-line banner is emitted here rather than carried by the template so it goes away
		# with the instances it introduces: at N = 1 there are no tiles and a heading over nothing
		# describes hardware the chip has not got. Emitted character for character as the template
		# carried it.
		if self.tileTop() <= 1:
			return []
		lines = [
			]
		for h in range(1, self.tileTop()):
			if h > 1:
				lines.append('')
			lines.extend(self.tileInstance(h))
		return lines

	def tcmExtPortLines(self, h):
		'''The four tcm_ext_* associations on hart h's instance, or nothing without an aperture fabric.
		Hart 0 drives the aperture nets directly, being always-on; every tile passes the isolation
		clamps, so a clamped tcm_ext_done means the aperture FSM must synthesize the completion.
		'''
		if not self.apertures():
			return []
		hs = str(h)
		if h == 0:
			rd = 'tcm_ext_rdata(31 downto 0)'
			dn = 'tcm_ext_done(0)'
		else:
			rd = 'tile' + hs + '_tcmrd_raw'
			dn = 'tile' + hs + '_tcmdone_raw'
		return [
			'            tcm_ext_req   => tcm_ext_req(' + hs + '),',
			'            tcm_ext_addr  => tcm_ext_addr,',
			'            tcm_ext_rdata => ' + rd + ',',
			'            tcm_ext_done  => ' + dn + ',',
		]

	def busPortValues(self, spec):
		'''Values for the generic port names, private vs shared.'''
		name = spec['periph']
		p = self.periph(name)
		shared = getattr(p, 'SharedBus', None) == 'periph'
		if shared:
			return {
				'clk_mem': 'mclk',
				'en': self.shslv[name]['shim'] + '_sh_en_n',
				'en_mem': self.shslv[name]['shim'] + '_sh_en_n',
				'wen': 'sh_wen_n',
				'addr_periph': 'sh_addr(5 downto 0)',
				'write_data': 'sh_wdata',
				'read_data': self.rdataSignal(name),
			}
		slot = self.slotName(name)
		return {
			'clk_mem': 'clk_periph(' + slot + ')',
			'en': 'mem_en_periph(' + slot + ')',
			'en_mem': 'mem_en_periph(' + slot + ')',
			'wen': 'wen_fe',
			'addr_periph': 'addr_periph',
			'write_data': 'write_data',
			'read_data': 'periph_dout(' + slot + ')',
		}

	def emitBus(self, instKey):
		spec = self.busSpecs[instKey]
		name = spec['periph']
		ind = ' ' * 12
		lines = []
		if spec.get('style') == 'i2c':
			# I2C.vhd port names
			en = self.shslv[name]['shim'] + '_sh_en_n'
			lines.append(ind + 'ClkMem          => mclk,')
			lines.append(ind + 'EnMemPeriph     => ' + en + ',')
			lines.append(ind + 'WEn             => sh_wen_n,')
			lines.append(ind + 'MABPart         => sh_addr(5 downto 0),')
			lines.append(ind + 'wdata           => sh_wdata,')
			lines.append(ind + 'rdata_out       => ' + self.rdataSignal(name) + ',')
			return lines
		if spec.get('style') == 'npu':
			en = self.shslv[name]['shim'] + '_sh_en_n'
			lines.append(ind + 'MabMmrA'.ljust(12) + '=> sh_addr(3 downto 0),')
			lines.append(ind + 'MabMmrD'.ljust(12) + '=> sh_wdata,')
			lines.append(ind + 'MabMmrCLK'.ljust(12) + '=> mclk,')
			lines.append(ind + 'MabMmrCEN'.ljust(12) + '=> ' + en + ',')
			lines.append(ind + 'MabMmrWEN'.ljust(12) + '=> sh_wen_n,')
			lines.append(ind + 'MabMmrQ'.ljust(12) + '=> ' + self.rdataSignal(name) + ',')
			return lines
		values = self.busPortValues(spec)
		for i, port in enumerate(spec['ports']):
			line = ind + port.ljust(spec['width']) + '=> ' + values[port] + ','
			if spec['trailing'] is not None and spec['trailing'][i]:
				line += ' '
			lines.append(line)
		return lines


	def emitRegion(self, name):
		if name == 'a0-ports':
			return self.emitA0Ports()
		if name == 'arb-fabric-decls':
			return self.emitArbFabricDecls()
		if name == 'clint-irq-decls':
			return self.emitClintIrqDecls()
		if name == 'meip-decl':
			return self.emitMeipDecl()
		if name == 'pd-decls':
			return self.emitPdDecls()
		if name == 'tile-raw-decls':
			return self.emitTileRawDecls()
		if name == 'sh-master-decl':
			return self.emitShMasterDecl()
		if name == 'hart0-instance':
			return self.emitHart0Instance()
		if name == 'arb-generic':
			return self.emitArbGeneric()
		if name == 'resv-generic':
			return self.emitResvGeneric()
		if name == 'clint-instance':
			return self.emitClintInstance()
		if name == 'irq-router-instance':
			return self.emitIrqRouterInstance()
		if name == 'mutex-instance':
			return self.emitMutexInstance()
		if name == 'pwr-instance':
			return self.emitPwrInstance()
		if name == 'sh-window-const':
			return self.emitShWindowConst()
		if name == 'memslv-decls':
			return self.emitMemslvDecls()
		if name == 'pgen-decls':
			return self.emitPgenDecls()
		if name == 'shslv-banner':
			return self.emitShslvBanner()
		if name == 'shared-ram-banks':
			return self.emitSharedRamBanks()
		if name in ('npu-fabric-decls', 'npu-mux-decls',
				'npu-sleep-comment', 'npu-instance', 'npuram-instance'):
			return self.npuBlock(name)
		if name in ('i2c1-pad-decls', 'i2c1-instance'):
			return self.i2c1Block(name)
		if name == 'i2c-fabric-decls':
			return self.emitI2cFabricDecls()
		if name == 'gpio2-af1-planes':
			return self.emitGpio2Af1Planes()
		if name == 'i2c-input-muxes':
			return self.emitI2cInputMuxes()
		if name == 'gpio3-primary-planes':
			return self.emitGpio3PrimaryPlanes()
		if name in ('uart1-pad-decls', 'uart1-instance'):
			return self.uart1Block(name)
		if name in ('spi1-pad-decls', 'spi1-instance'):
			return self.spi1Block(name)
		if name in ('timer1-pad-decls', 'timer1-instance'):
			return self.timer1Block(name)
		if name == 'timer1-clk-req':
			return ['            tim1_clk_req  => tim1_clk_req,'] if self.timer1 else []
		if name == 'mover-fabric-decls':
			return self.emitMoverFabricDecls()
		if name == 'spi1-input-taps':
			return self.emitSpi1InputTaps()
		if name == 'uart1-input-muxes':
			return self.emitUart1InputMuxes()
		if name == 'gpio1-primary-planes':
			return self.emitGpio1PrimaryPlanes()
		if name == 'gpio1-af1-planes':
			return self.emitGpio1Af1Planes()
		if name == 'gpio2-timer-muxes':
			return self.emitGpio2TimerMuxes()
		if name == 'gpio2-primary-planes':
			return self.emitGpio2PrimaryPlanes()
		if name == 'gpio3-af1-planes':
			return self.emitGpio3Af1Planes()
		if name in ('gpio0-af-spread', 'gpio1-af-spread', 'gpio2-af-spread', 'gpio3-af-spread'):
			return self.emitAfSpread(int(name[4]))
		if name == 'analog-tie-offs':
			return self.emitAnalogTieOffs()
		if name == 'tile-rstn':
			return self.emitTileRstn()
		if name == 'iso-clamps':
			return self.emitIsoClamps()
		if name == 'tile-instances':
			return self.emitTileInstances()
		if name == 'arb-stall':
			return self.emitArbStall()
		if name == 'tcm-apertures':
			return self.emitTcmApertures()
		if name == 'irq-signal-decls':
			return self.emitIrqSignalDecls()
		if name == 'irq-comb':
			return self.emitIrqComb()
		if name == 'shslv-subdecode':
			return self.emitShslvSubdecode()
		if name == 'shslv-rd-sel':
			return self.emitShslvRdSel()
		if name == 'slot12-decls':
			return self.emitSlot12Decls()
		if name == 'slot12-instances':
			return self.emitSlot12Instances()
		if name == 'i3c-decls':
			return self.emitI3cDecls()
		if name == 'i3c-instance':
			return self.emitI3cInstance()
		if name == 'nfc-decls':
			return self.emitNfcDecls()
		if name == 'nfc-instance':
			return self.emitNfcInstance()
		if name == 'rtc-decls':
			return self.emitRtcDecls()
		if name == 'rtc-instance':
			return self.emitRtcInstance()
		if name == 'pwm-decls':
			return self.emitPwmDecls()
		if name == 'pwm-instance':
			return self.emitPwmInstance()
		if name == 'ow-decls':
			return self.emitOwDecls()
		if name == 'ow-instance':
			return self.emitOwInstance()
		if name == 'arith-libs':
			# Only the frozen Argus output keeps the Synopsys packages.
			return ['use ieee.std_logic_arith.all;', 'use ieee.std_logic_unsigned.all;'] if self.isArgusFamily() else []
		if name == 'dmi-ports':
			return self.emitDmiPorts()
		if name == 'jtag-ports':
			return self.emitJtagPorts()
		if name.startswith('overlay-'):
			# The three generic extension markers in MCU.template.vhd. Empty with no overlay, which is
			# what keeps the template's own marker-set gate satisfied either way.
			return self.overlay.lines('mcuRegion', emitter=self, region=name)
		if name == 'debug-decls':
			return self.emitDebugDecls()
		if name == 'debug-instance':
			return self.emitDebugInstance()
		if name == 'dma-decls':
			return self.emitDmaDecls()
		if name == 'dma-instance':
			return self.emitDmaInstance()
		if name == 'i2ct-decls':
			return self.emitI2ctDecls()
		if name == 'i2ct-instance':
			return self.emitI2ctInstance()
		if name == 'trng-decls':
			return self.emitTrngDecls()
		if name == 'trng-instance':
			return self.emitTrngInstance()
		if name == 'pinmux-ports':
			return self.emitPinmuxPorts()
		if name == 'pinmux-decls':
			return self.emitPinmuxDecls()
		if name == 'pinmux-instance':
			return self.emitPinmuxInstance()
		if name == 'evfab-decls':
			return self.emitEvfabDecls()
		if name == 'evfab-instance':
			return self.emitEvfabInstance()
		if name.startswith('evfab-taps:'):
			return self.emitEvfabTaps(name[len('evfab-taps:'):])
		if name == 'gpio4-decls':
			return self.emitGpio45Decls(5)
		if name == 'gpio5-decls':
			return self.emitGpio45Decls(6)
		if name == 'gpio4-instance':
			return self.emitGpio4Instance()
		if name == 'gpio5-instance':
			return self.emitGpio5Instance()
		if name == 'irq-gf-decls':
			return self.emitIrqGfDecls()
		if name == 'irq-gf-instances':
			return self.emitIrqGfInstances()
		if name == 'rdata-bridge':
			return self.emitRdataBridge()
		if name == 'sh-rdata-mux':
			return self.emitShRdataMux()
		if name == 'polarity-shims':
			return self.emitPolarityShims()
		if name.startswith('bus:'):
			instKey = name[len('bus:'):]
			if instKey not in self.busSpecs:
				raise Exception('MCU.vhd emitter: no bus spec for instance "' + instKey + '"')
			return self.emitBus(instKey)
		raise Exception('MCU.vhd emitter: unknown region "' + name + '"')


def loadSideBlocks(path, tag):
	'''Parse a side template: --@<tag>:<name>@ marker lines delimit the
	verbatim conditional blocks (A2 NPU mechanism, generalized at G1a).'''
	blocks = {}
	cur = None
	marker = re.compile(r'^--@' + tag + r':([A-Za-z0-9:_-]+)@$')
	with open(path, 'r', newline='') as f:
		for line in f.read().split('\n'):
			m = marker.match(line)
			if m:
				cur = []
				blocks[m.group(1)] = cur
			elif cur is not None:
				cur.append(line)
	# strip one trailing blank line per block, the inter-block separator
	for name in blocks:
		while blocks[name] and blocks[name][-1] == '':
			blocks[name].pop()
	return blocks


def dropLastSeparator(lines):
	'''End a port list or port map: remove the blank lines and the separator before its ");".'''
	while lines[-1].strip() == '':
		lines.pop()
	lines[-1] = lines[-1].rstrip(';,')


def generateMcuVhd(gen, templatePath, outPath):
	'''Fill hdl_templates/MCU.template.vhd markers from the description; write outPath.'''
	tplDir = os.path.dirname(templatePath)
	emitter = McuVhdEmitter(gen,
		npuBlocks=loadSideBlocks(os.path.join(tplDir, 'MCU.template.npu.vhd'), 'NPUBLOCK'),
		i2c1Blocks=loadSideBlocks(os.path.join(tplDir, 'MCU.template.i2c1.vhd'), 'I2C1BLOCK'),
		uart1Blocks=loadSideBlocks(os.path.join(tplDir, 'MCU.template.uart1.vhd'), 'UART1BLOCK'),
		spi1Blocks=loadSideBlocks(os.path.join(tplDir, 'MCU.template.spi1.vhd'), 'SPI1BLOCK'),
		timer1Blocks=loadSideBlocks(os.path.join(tplDir, 'MCU.template.timer1.vhd'), 'TIMER1BLOCK'))

	with open(templatePath, 'r', newline='') as f:
		templateLines = f.read().split('\n')

	n = emitter.nHarts()
	out = ['-- VestaRV MCU top level, ' + str(n) + (' hart.' if n == 1 else ' harts.'),
		'-- Generated by platform/common (make chip). Do not edit: change MCU.template.vhd or mcu_vhd.py.',
		'']
	marker = re.compile(r'^\s*--@GEN:([A-Za-z0-9:_-]+)@\s*$')
	seen = set()
	for line in templateLines:
		m = marker.match(line)
		if m is None:
			if line.strip() == ');':
				dropLastSeparator(out)
			out.append(line)
			continue
		name = m.group(1)
		if name in seen:
			raise Exception('MCU.vhd emitter: duplicate region marker "' + name + '" in template')
		seen.add(name)
		out.extend(emitter.emitRegion(name))

	# The PINMUX input merge: rename each merged pad-input net's own relocation mux to
	# <net>_home so the pin mux can drive the net from its reduction. Done on the ASSEMBLED
	# text, because the drivers live in several different regions and in the fixed template,
	# and skipped entirely when the pin mux is absent.
	out = emitter.pinmuxRenameHomes(out)

	expected = set(['irq-signal-decls', 'irq-comb', 'shslv-subdecode', 'shslv-rd-sel', 'rdata-bridge',
		'sh-rdata-mux', 'polarity-shims',
		# page-0 slot 12 (0x4C00) real estate: AFE stubs or QSPI0
		'slot12-decls', 'slot12-instances',
		# I3C0 in mutex-page sub-slot 1 at 0x6100
		'i3c-decls', 'i3c-instance',
		# NFC0 in mutex-page sub-slot 2 at 0x6200, plus the geometry-driven glitch-filter region,
		# because NFC needs a fourth instance
		'nfc-decls', 'nfc-instance', 'irq-gf-decls', 'irq-gf-instances',
		# RTC0 in mutex-page sub-slot 5 at 0x6500
		'rtc-decls', 'rtc-instance',
		# PWM0 in mutex-page sub-slot 6 at 0x6600
		'pwm-decls', 'pwm-instance',
		# OW0, the 1-Wire master, in mutex-page sub-slot 7 at 0x6700
		'ow-decls', 'ow-instance',
		# DMA0 in mutex-page sub-slot 8 at 0x6800, plus the arbiter fabric widening emitted through
		# arb-fabric-decls, arb-generic, resv-generic, mutex-instance, irq-router-instance and
		# sh-master-decl
		'dma-decls', 'dma-instance',
		# The Debug Module: declarations and instance, and the raw DMI ports. All emit nothing when
		# debug.enable is off. The same knob adds the JTAG port group, which becomes the last entity
		# port group and so carries the no-trailing-semicolon responsibility, with the DTM instance
		# riding the debug-instance marker beside dm0.
		'arith-libs', 'dmi-ports', 'jtag-ports', 'debug-decls', 'debug-instance',
		# Overlay: three generic extension markers, being an entity port group (last in the entity,
		# after jtag-ports), architecture declarations and architecture body. All three emit nothing
		# with no overlay.
		'overlay-ports', 'overlay-decls', 'overlay-instance',
		# I2CT0 in mutex-page sub-slot 10 at 0x6A00
		'i2ct-decls', 'i2ct-instance',
		# TRNG0 in mutex-page sub-slot 9 at 0x6900
		'trng-decls', 'trng-instance',
		# EVFAB0 in mutex-page sub-slot 11 at 0x6B00, plus the producer and consumer tap port-map
		# lines on the fixed-template instances. The timer1 and npu0 tap markers live inside their
		# side templates, so they are spliced by spliceSideBlock and never appear in the main
		# template's seen set.
		'evfab-decls', 'evfab-instance',
		# PINMUX in the IRQ-router page top quarter at 0x7C00, plus the pmx pad port group. All three
		# emit nothing when peripherals.pinmux is off, and the input-merge rename below is
		# skipped with them, so a pin-mux-less configuration is byte-identical.
		'pinmux-ports', 'pinmux-decls', 'pinmux-instance',
		'evfab-taps:gpio0', 'evfab-taps:uart0', 'evfab-taps:timer0',
		# GPIO4 and GPIO5 in mutex-page sub-slots 3 and 4 at 0x6300 and 0x6400
		'gpio4-decls', 'gpio5-decls', 'gpio4-instance', 'gpio5-instance',
		# N-hart regions
		'a0-ports', 'arb-fabric-decls', 'clint-irq-decls', 'meip-decl', 'pd-decls',
		'tile-raw-decls', 'sh-master-decl', 'hart0-instance', 'arb-generic', 'resv-generic',
		'clint-instance', 'irq-router-instance', 'mutex-instance', 'pwr-instance',
		'tile-rstn', 'iso-clamps', 'tile-instances',
		# The read-only TCM aperture fabric: the arbiter's s_stall association and the sequencer.
		# Both emit nothing without an orchestrator, so a non-orchestrator chip is untouched.
		'arb-stall', 'tcm-apertures',
		# Geometry and NPU-conditional regions
		'sh-window-const', 'memslv-decls', 'pgen-decls', 'shslv-banner', 'shared-ram-banks',
		'npu-fabric-decls', 'npu-mux-decls', 'npu-sleep-comment',
		'npu-instance', 'npuram-instance',
		# I2C1-conditional regions. i2c1-pad-decls and i2c1-instance are side-template verbatim;
		# the other four are transcribed emitters that degrade the I2C1 rows to the hi-Z idiom when
		# the configuration drops the instance.
		'i2c1-pad-decls', 'i2c1-instance', 'i2c-fabric-decls', 'gpio2-af1-planes',
		'i2c-input-muxes', 'gpio3-primary-planes',
		# UART1, SPI1 and TIMER1 conditional regions. The pad declarations and instances are
		# side-template verbatim; the rest are transcribed emitters, except the four *-af-spread
		# blocks, which emit from the FromSpread altFuncs.
		'uart1-pad-decls', 'uart1-instance', 'spi1-pad-decls', 'spi1-instance',
		'timer1-pad-decls', 'timer1-instance', 'timer1-clk-req', 'mover-fabric-decls',
		'spi1-input-taps', 'uart1-input-muxes', 'gpio1-primary-planes',
		'gpio1-af1-planes', 'gpio2-timer-muxes', 'gpio2-primary-planes',
		'gpio3-af1-planes', 'gpio0-af-spread', 'gpio1-af-spread',
		'gpio2-af-spread', 'gpio3-af-spread', 'analog-tie-offs']
		# bus:npu0, i2c1, uart1, spi1 and timer1 live inside their instance side blocks
		+ ['bus:' + k for k in emitter.busSpecs if k not in ('npu0', 'i2c1', 'uart1', 'spi1', 'timer1')])
	if seen != expected:
		raise Exception('MCU.vhd emitter: template regions ' + str(sorted(seen))
			+ ' do not match the expected set ' + str(sorted(expected)))

	text = re.sub(r'\n{3,}', '\n\n', '\n'.join(out))
	with open(outPath, 'w', newline='\n') as f:
		f.write(text if emitter.isArgusFamily() else addComments(onePerLine(text)))

	print('VHDL MCU top-level saved to ' + outPath)
	return
