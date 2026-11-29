# VestaRV: golden-master MCU.vhd emitter.
# Emits out/hdl/MCU.vhd from hdl_templates/MCU.template.vhd, regenerating the regions the
# template marks with --@GEN:<name>@ from generate.py's peripheral description and knobs.
# generate.py owns the per-peripheral facts (slots, base addresses, sharedBus class,
# combinationalRead, clock domain); this module owns the RTL structure and raises when the two
# disagree. The bar is check_mcu_vhd.py exit 0. Python 3.6 compatible.

import datetime
import os
import re

EMDASH = '—'


def generatedOnStamp():
	'''The "Generated on ..." wall-clock stamp in every emitted file header, the only
	nondeterministic byte in the generator's output. SOURCE_DATE_EPOCH pins it when set.
	'''
	epoch = os.environ.get('SOURCE_DATE_EPOCH', '').strip()
	if epoch.isdigit():
		return datetime.datetime.utcfromtimestamp(int(epoch)).strftime('%Y/%m/%d at %H:%M:%S')
	return datetime.datetime.now().strftime('%Y/%m/%d at %H:%M:%S')


def _clog2(n):
	'''Smallest w with 2**w >= n.'''
	w = 0
	while (1 << w) < n:
		w += 1
	return w


# Address-bus width of the rom2k_hvt_pg macro rom0 instantiates in the fixed region of
# MCU.template.vhd: 2048 x 32, A(10:0), which is 8 KiB. This is a macro fact, not a knob:
# memory.romSize may ask for any 1 KiB multiple up to 0x4000 and the entity at rom0 answers
# exactly 8 KiB of it. Emitting it as a named constant is what lets MCU.vhd check the map's
# ROM against the array it has. Swapping the entity for another ROM macro means changing
# this number with it.
ROM_MACRO_ADDR_BITS = 11

# Prose spelling of small hart counts ("identical on all four tiles"); larger counts fall
# back to digits.
_HARTS_WORD = {2: 'two', 3: 'three', 4: 'four', 5: 'five', 6: 'six', 7: 'seven',
	8: 'eight', 9: 'nine', 10: 'ten', 11: 'eleven', 12: 'twelve'}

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

# Milestone each peripheral moved onto the shared window, used in the transcribed port-map
# comments.
MOVED_IN = {
	'UART0': 'M6',
	'GPIO1': 'M7b', 'GPIO2': 'M7b', 'GPIO3': 'M7b', 'TIMER0': 'M7b', 'TIMER1': 'M7b',
	'SPI1': 'M7c', 'UART1': 'M7c',
	'I2C0': 'M7c.2', 'I2C1': 'M7c.2',
	'NPU': 'M7d',
	'SYSTEM': 'M11', 'GPIO0': 'M11', 'SPI0': 'M11',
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

# Polarity-shim groups: (transcribed comment lines, [peripheral names], name pad)
SHIM_GROUPS = [
	(["-- Bridge the arbiter slave port onto UART0's adddec-style register bus: pure polarity/width adaptation, because UART.vhd already registers its read and qualifies every write by en_mem='0'.",
	  '-- en_mem is the active-LOW one-cycle access strobe, wen the active-LOW byte lanes from the resv-GATED sh_we (a suppressed SC write cannot touch the UART), and clk_mem is the free-running mclk.'],
	 ['UART0'], 15),
	(["-- Same polarity shim for the TIMER/GPIO blocks: active-LOW one-cycle en strobes sharing sh_wen_n's active-low lanes, all from the resv-GATED sh_we, so a suppressed SC write cannot touch any shared peripheral.",
	  '-- clk_mem = free-running mclk everywhere; both blocks en-qualify every write and register every read, and their un-en-qualified logic (timer core, pin IRQ flags) runs on its OWN muxed/pin clocks.'],
	 ['TIMER0', 'TIMER1', 'GPIO1', 'GPIO2', 'GPIO3'], 14),
	(["-- SPI1 + UART1: SPI1's flash FSM is compiled out by ENABLE_EXTENDED_MEM=false, and its baud core runs on smclk, so the SYS_CLK_CR=0 rule applies to SPI software too"],
	 ['SPI1', 'UART1'], 14),
	(['-- I2C0/I2C1: the combinational read is handled by i2c_rdata_bridge above; writes sit in one en-qualified ClkMem process, core FSMs on smclk/pin edges, and the status and receive words cross into ClkMem on work.sync'],
	 ['I2C0', 'I2C1'], 14),
	(['-- NPU register bus: on the free-running mclk the MabMmrCEN strobe IS the write qualifier'],
	 ['NPU'], 14),
	(['-- SYSTEM0/GPIO0/SPI0: all three register their reads on clk_mem, so they are plain shims with no bridge.',
	  '-- SYSTEM0 note: SYS_CLK_CR/SYS_CLK_DIV_CR reconfigure MCLK ITSELF, so reconfiguring with other masters mid-transaction is a software-contract violation (the management hart quiesces the others first).'],
	 ['SYSTEM', 'GPIO0', 'SPI0'], 14),
]

# I2C interrupt-declaration comments, transcribed verbatim: the RTL wording is not derivable
# from the IRQB descriptions, because Master versus Master Mode differs between I2C0 and
# I2C1 in the RTL.
I2C_DECL_COMMENTS = {
	('str', 0): 'Start Received Interrupt', ('str', 1): 'Start Received Interrupt',
	('spr', 0): 'Stop Received Interrupt', ('spr', 1): 'Stop Received Interrupt',
	('msts', 0): 'Master Mode Start Condition Sent Interrupt', ('msts', 1): 'Master Mode Start Condition Sent Interrupt',
	('msps', 0): 'Master Mode Stop Condition Sent Interrupt', ('msps', 1): 'Master Mode Stop Condition Sent Interrupt',
	('marb', 0): 'Master Arbitration Lost Interrupt', ('marb', 1): 'Master Mode Arbitration Lost Interrupt',
	('mtxe', 0): 'Master Transmit Empty Interrupt', ('mtxe', 1): 'Master Mode Transmit Empty Interrupt',
	('mnr', 0): 'Master Mode NACK Received Interrupt', ('mnr', 1): 'Master Mode NACK Received Interrupt',
	('mxc', 0): 'Master Transfer Complete Interrupt', ('mxc', 1): 'Master Mode Transfer Complete Interrupt',
	('sa', 0): 'Slave Address Interrupt', ('sa', 1): 'Slave Address Interrupt',
	('stxe', 0): 'Slave Transmit Empty Interrupt', ('stxe', 1): 'Slave Transmit Empty Interrupt',
	('sovf', 0): 'Slave Overflow Interrupt', ('sovf', 1): 'Slave Overflow Interrupt',
	('snr', 0): 'Slave Mode NACK Received Interrupt', ('snr', 1): 'Slave Mode NACK Received Interrupt',
	('sxc', 0): 'Slave Transfer Complete Interrupt', ('sxc', 1): 'Slave Transfer Complete Interrupt',
}

# I2C1 is a config-droppable peripheral instance. The four regions below are transcribed
# verbatim from the golden master; each emitter returns them unchanged when I2C1 is present
# and degrades the I2C1 rows when it is dropped (aggregate choices become the '0' hi-Z
# idiom, muxes and declarations are removed, comments are reworded). The two pure-verbatim
# blocks, the pad declarations and the i2c1 instance, live in
# hdl_templates/MCU.template.i2c1.vhd instead.
I2C_FABRIC_DECLS = [
	"        -- I2C movers: I2C0/I2C1 (window slots 14/15).",
	"        -- The I2C register READ is COMBINATIONAL (rdata_out collapses to register 0 the moment EnMemPeriph deasserts), so the bridge REGISTERS it at the latch-to-data edge (i2c*_sh_rdata below).",
	'        signal shslv_i2c0_sel,  shslv_i2c0_en   : std_logic;',
	'        signal shslv_i2c1_sel,  shslv_i2c1_en   : std_logic;',
	"        signal shslv_rd_i2c0    : std_logic := '0';",
	"        signal shslv_rd_i2c1    : std_logic := '0';",
	'        signal i2c0_sh_en_n     : std_logic;',
	'        signal i2c1_sh_en_n     : std_logic;',
	'        signal shslv_i2c0_en_q  : std_logic;   -- falling-mclk registered strobes',
	'        signal shslv_i2c1_en_q  : std_logic;   -- (snapshot capture clocks)',
	'        signal i2c0_sh_rdata_c  : std_logic_vector(31 downto 0); -- combinational, from the instance',
	'        signal i2c1_sh_rdata_c  : std_logic_vector(31 downto 0);',
	"        signal i2c0_sh_rdata    : std_logic_vector(31 downto 0) := (others => '0'); -- bridge-registered",
	"        signal i2c1_sh_rdata    : std_logic_vector(31 downto 0) := (others => '0');",
]
GPIO2_AF1_PLANES = [
	'        -- AF1 plane: UART1 relocation on P3.0/1, I2C1 relocation on P3.2/3, UART0 relocation on P3.4/5, I2C0 relocation on P3.6/7 (v2): the full serial-relocation row (both UARTs + both I2C buses).',
	'        afunc3_af1_out <= (',
	'            pnum_gpio2_af1_scl0 => scl0_out,    -- GPIO2 pin 7',
	'            pnum_gpio2_af1_sda0 => sda0_out,    -- GPIO2 pin 6',
	'            pnum_gpio2_af1_rx0  => rx0_out,     -- GPIO2 pin 5',
	'            pnum_gpio2_af1_tx0  => tx0_out,     -- GPIO2 pin 4',
	'            pnum_gpio2_af1_scl1 => scl1_out,    -- GPIO2 pin 3',
	'            pnum_gpio2_af1_sda1 => sda1_out,    -- GPIO2 pin 2',
	'            pnum_gpio2_af1_rx1  => rx1_out,     -- GPIO2 pin 1',
	'            pnum_gpio2_af1_tx1  => tx1_out      -- GPIO2 pin 0',
	'        );',
	'        afunc3_af1_dir <= (',
	'            pnum_gpio2_af1_scl0 => scl0_dir,    -- GPIO2 pin 7',
	'            pnum_gpio2_af1_sda0 => sda0_dir,    -- GPIO2 pin 6',
	'            pnum_gpio2_af1_rx0  => rx0_dir,     -- GPIO2 pin 5',
	'            pnum_gpio2_af1_tx0  => tx0_dir,     -- GPIO2 pin 4',
	'            pnum_gpio2_af1_scl1 => scl1_dir,    -- GPIO2 pin 3',
	'            pnum_gpio2_af1_sda1 => sda1_dir,    -- GPIO2 pin 2',
	'            pnum_gpio2_af1_rx1  => rx1_dir,     -- GPIO2 pin 1',
	'            pnum_gpio2_af1_tx1  => tx1_dir      -- GPIO2 pin 0',
	'        );',
	'        afunc3_af1_ren <= (',
	'            pnum_gpio2_af1_scl0 => scl0_ren,    -- GPIO2 pin 7',
	'            pnum_gpio2_af1_sda0 => sda0_ren,    -- GPIO2 pin 6',
	'            pnum_gpio2_af1_rx0  => rx0_ren,     -- GPIO2 pin 5',
	'            pnum_gpio2_af1_tx0  => tx0_ren,     -- GPIO2 pin 4',
	'            pnum_gpio2_af1_scl1 => scl1_ren,    -- GPIO2 pin 3',
	'            pnum_gpio2_af1_sda1 => sda1_ren,    -- GPIO2 pin 2',
	'            pnum_gpio2_af1_rx1  => rx1_ren,     -- GPIO2 pin 1',
	'            pnum_gpio2_af1_tx1  => tx1_ren      -- GPIO2 pin 0',
	'        );',
]
I2C_INPUT_MUXES = [
	'        -- Resistor enables: I2C0 relocates to P2.6/7 or P3.6/7, I2C1 to P3.2/3 or P2.4/5, and the peripheral ren_in follows the same AF selection as the inputs below (fixed priority: v2 pad, then AF1 pad, then home).',
	'        sda0_ren_in <= p3_ren(pnum_gpio2_af1_sda0)',
	'                       when p3_afs((3 * pnum_gpio2_af1_sda0) + 2 downto 3 * pnum_gpio2_af1_sda0) = "001"',
	'                       else p2_ren(pnum_gpio1_af1_sda0)',
	'                       when p2_afs((3 * pnum_gpio1_af1_sda0) + 2 downto 3 * pnum_gpio1_af1_sda0) = "001"',
	'                       else p4_ren(pnum_gpio3_sda0);',
	'        scl0_ren_in <= p3_ren(pnum_gpio2_af1_scl0)',
	'                       when p3_afs((3 * pnum_gpio2_af1_scl0) + 2 downto 3 * pnum_gpio2_af1_scl0) = "001"',
	'                       else p2_ren(pnum_gpio1_af1_scl0)',
	'                       when p2_afs((3 * pnum_gpio1_af1_scl0) + 2 downto 3 * pnum_gpio1_af1_scl0) = "001"',
	'                       else p4_ren(pnum_gpio3_scl0);',
	'        sda1_ren_in <= p2_ren(pnum_gpio1_af1_sda1)',
	'                       when p2_afs((3 * pnum_gpio1_af1_sda1) + 2 downto 3 * pnum_gpio1_af1_sda1) = "001"',
	'                       else p3_ren(pnum_gpio2_af1_sda1)',
	'                       when p3_afs((3 * pnum_gpio2_af1_sda1) + 2 downto 3 * pnum_gpio2_af1_sda1) = "001"',
	'                       else p4_ren(pnum_gpio3_sda1);',
	'        scl1_ren_in <= p2_ren(pnum_gpio1_af1_scl1)',
	'                       when p2_afs((3 * pnum_gpio1_af1_scl1) + 2 downto 3 * pnum_gpio1_af1_scl1) = "001"',
	'                       else p3_ren(pnum_gpio2_af1_scl1)',
	'                       when p3_afs((3 * pnum_gpio2_af1_scl1) + 2 downto 3 * pnum_gpio2_af1_scl1) = "001"',
	'                       else p4_ren(pnum_gpio3_scl1);',
	'',
	'        -- Inputs (relocated pad wins, home pad is the default)',
	'        sda0_in <= prt3_in(pnum_gpio2_af1_sda0)',
	'                   when p3_afs((3 * pnum_gpio2_af1_sda0) + 2 downto 3 * pnum_gpio2_af1_sda0) = "001"',
	'                   else prt2_in(pnum_gpio1_af1_sda0)',
	'                   when p2_afs((3 * pnum_gpio1_af1_sda0) + 2 downto 3 * pnum_gpio1_af1_sda0) = "001"',
	'                   else prt4_in(pnum_gpio3_sda0);',
	'        scl0_in <= prt3_in(pnum_gpio2_af1_scl0)',
	'                   when p3_afs((3 * pnum_gpio2_af1_scl0) + 2 downto 3 * pnum_gpio2_af1_scl0) = "001"',
	'                   else prt2_in(pnum_gpio1_af1_scl0)',
	'                   when p2_afs((3 * pnum_gpio1_af1_scl0) + 2 downto 3 * pnum_gpio1_af1_scl0) = "001"',
	'                   else prt4_in(pnum_gpio3_scl0);',
	'        sda1_in <= prt2_in(pnum_gpio1_af1_sda1)',
	'                   when p2_afs((3 * pnum_gpio1_af1_sda1) + 2 downto 3 * pnum_gpio1_af1_sda1) = "001"',
	'                   else prt3_in(pnum_gpio2_af1_sda1)',
	'                   when p3_afs((3 * pnum_gpio2_af1_sda1) + 2 downto 3 * pnum_gpio2_af1_sda1) = "001"',
	'                   else prt4_in(pnum_gpio3_sda1);',
	'        scl1_in <= prt2_in(pnum_gpio1_af1_scl1)',
	'                   when p2_afs((3 * pnum_gpio1_af1_scl1) + 2 downto 3 * pnum_gpio1_af1_scl1) = "001"',
	'                   else prt3_in(pnum_gpio2_af1_scl1)',
	'                   when p3_afs((3 * pnum_gpio2_af1_scl1) + 2 downto 3 * pnum_gpio2_af1_scl1) = "001"',
	'                   else prt4_in(pnum_gpio3_scl1);',
]
GPIO3_PRIMARY_PLANES = [
	'        afunc4_out <= (',
	'            pnum_gpio3_dtp3     => dtp3_out,  -- GPIO3 pin 7',
	'            pnum_gpio3_dtp2     => dtp2_out,  -- GPIO3 pin 6',
	'            pnum_gpio3_dtp1     => dtp1_out,  -- GPIO3 pin 5',
	'            pnum_gpio3_dtp0     => dtp0_out,  -- GPIO3 pin 4',
	'            pnum_gpio3_scl1     => scl1_out,  -- GPIO3 pin 3',
	'            pnum_gpio3_sda1     => sda1_out,  -- GPIO3 pin 2',
	'            pnum_gpio3_scl0     => scl0_out,  -- GPIO3 pin 1',
	'            pnum_gpio3_sda0     => sda0_out   -- GPIO3 pin 0',
	'        );',
	'        afunc4_dir <= (',
	'            pnum_gpio3_dtp3 => dtp3_dir,      -- GPIO3 pin 7',
	'            pnum_gpio3_dtp2 => dtp2_dir,      -- GPIO3 pin 6',
	'            pnum_gpio3_dtp1 => dtp1_dir,      -- GPIO3 pin 5',
	'            pnum_gpio3_dtp0 => dtp0_dir,      -- GPIO3 pin 4',
	'            pnum_gpio3_scl1 => scl1_dir,      -- GPIO3 pin 3',
	'            pnum_gpio3_sda1 => sda1_dir,      -- GPIO3 pin 2',
	'            pnum_gpio3_scl0 => scl0_dir,      -- GPIO3 pin 1',
	'            pnum_gpio3_sda0 => sda0_dir       -- GPIO3 pin 0',
	'        );',
	'        afunc4_ren <= (',
	'            pnum_gpio3_dtp3 => dtp3_ren,      -- GPIO3 pin 7',
	'            pnum_gpio3_dtp2 => dtp2_ren,      -- GPIO3 pin 6',
	'            pnum_gpio3_dtp1 => dtp1_ren,      -- GPIO3 pin 5',
	'            pnum_gpio3_dtp0 => dtp0_ren,      -- GPIO3 pin 4',
	'            pnum_gpio3_scl1 => scl1_ren,      -- GPIO3 pin 3',
	'            pnum_gpio3_sda1 => sda1_ren,      -- GPIO3 pin 2',
	'            pnum_gpio3_scl0 => scl0_ren,      -- GPIO3 pin 1',
	'            pnum_gpio3_sda0 => sda0_ren       -- GPIO3 pin 0',
	'        );',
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
# any register: the signoff model (tsmc/pads/tphn65gpgv2od3_sl/verilog/tphn65gpgv2od3_sl.v,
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

# Per-port spread-block header comments, transcribed. The flatten lines are emitted by the
# same region, so the whole block is one marker per port.
SPREAD_HEADERS = {
	0: ['        -- Flattened AF planes (7 downto 1 unassigned, plane 0 = AF0): the boot/flash/clock port keeps exactly one alternate function per pin.',
		'        -- GPIO0 AF output-function spread: aggregates + 8-plane flatten'],
	1: ['        -- Flattened AF planes (7 downto 2 unassigned)',
		'        -- GPIO1 AF output-function spread: aggregates + 8-plane flatten'],
	2: ['        -- Flattened AF planes (7 downto 2 unassigned)',
		'        -- GPIO2 AF output-function spread: aggregates + 8-plane flatten'],
	3: ['        -- Flattened AF planes (7 downto 2 unassigned)',
		'        -- GPIO3 AF output-function spread: aggregates + 8-plane flatten'],
}
MOVER_FABRIC_DECLS = [
	'        -- Timer/GPIO movers: TIMER0/1 + GPIO1/2/3 (window slots 6/7/1/8/13)',
	'        signal shslv_tim0_sel,  shslv_tim0_en   : std_logic;',
	'        signal shslv_tim1_sel,  shslv_tim1_en   : std_logic;',
	'        signal shslv_gpio1_sel, shslv_gpio1_en  : std_logic;',
	'        signal shslv_gpio2_sel, shslv_gpio2_en  : std_logic;',
	'        signal shslv_gpio3_sel, shslv_gpio3_en  : std_logic;',
	"        signal shslv_rd_tim0    : std_logic := '0';",
	"        signal shslv_rd_tim1    : std_logic := '0';",
	"        signal shslv_rd_gpio1   : std_logic := '0';",
	"        signal shslv_rd_gpio2   : std_logic := '0';",
	"        signal shslv_rd_gpio3   : std_logic := '0';",
	'        signal tim0_sh_en_n     : std_logic;   -- periph buses are active-LOW en/wen',
	'        signal tim1_sh_en_n     : std_logic;',
	'        signal shslv_tim0_en_q  : std_logic;   -- falling-mclk registered strobes',
	'        signal shslv_tim1_en_q  : std_logic;   -- (snapshot capture clocks)',
	'        signal gpio1_sh_en_n    : std_logic;',
	'        signal gpio2_sh_en_n    : std_logic;',
	'        signal gpio3_sh_en_n    : std_logic;',
	'        signal tim0_sh_rdata    : std_logic_vector(31 downto 0);',
	'        signal tim1_sh_rdata    : std_logic_vector(31 downto 0);',
	'        signal gpio1_sh_rdata   : std_logic_vector(31 downto 0);',
	'        signal gpio2_sh_rdata   : std_logic_vector(31 downto 0);',
	'        signal gpio3_sh_rdata   : std_logic_vector(31 downto 0);',
	'        -- Serial movers: SPI1 + UART1 (window slots 3/5)',
	'        signal shslv_spi1_sel,  shslv_spi1_en   : std_logic;',
	'        signal shslv_uart1_sel, shslv_uart1_en  : std_logic;',
	"        signal shslv_rd_spi1    : std_logic := '0';",
	"        signal shslv_rd_uart1   : std_logic := '0';",
	'        signal spi1_sh_en_n     : std_logic;',
	'        signal uart1_sh_en_n    : std_logic;',
	'        signal shslv_spi1_en_q  : std_logic;   -- falling-mclk registered strobes',
	'        signal shslv_uart1_en_q : std_logic;   -- (snapshot capture clocks)',
	'        signal spi1_sh_rdata    : std_logic_vector(31 downto 0);',
	'        signal uart1_sh_rdata   : std_logic_vector(31 downto 0);',
]
SPI1_INPUT_TAPS = [
	'        cs1_in   <= prt2_in(pnum_gpio1_cs1);',
	'        -- MISO1 relocates to P4.6 (AF7, v2 spread slot: literal index, no pnum; completes a full SPI1 on P4.4/5/6 at AF7); home pad is the default',
	'        miso1_in <= prt4_in(6)',
	'                    when p4_afs((3 * 6) + 2 downto 3 * 6) = "111"',
	'                    else prt2_in(pnum_gpio1_miso1);',
	'        mosi1_in <= prt2_in(pnum_gpio1_mosi1);',
	'        sck1_in  <= prt2_in(pnum_gpio1_sck1);',
	'        sck1_ren_in <= p2_ren(pnum_gpio1_sck1);',
	'        mosi1_ren_in <= p2_ren(pnum_gpio1_mosi1);',
	'        miso1_ren_in <= p4_ren(6)',
	'                        when p4_afs((3 * 6) + 2 downto 3 * 6) = "111"',
	'                        else p2_ren(pnum_gpio1_miso1);',
]
UART1_INPUT_MUXES = [
	'        -- GPIO1 Connections (UART1)',
	'        tx1_ren_in <= p3_ren(pnum_gpio2_af1_tx1)',
	'                      when p3_afs((3 * pnum_gpio2_af1_tx1) + 2 downto 3 * pnum_gpio2_af1_tx1) = "001"',
	'                      else p2_ren(pnum_gpio1_tx1);',
	'        rx1_ren_in <= p3_ren(pnum_gpio2_af1_rx1)',
	'                      when p3_afs((3 * pnum_gpio2_af1_rx1) + 2 downto 3 * pnum_gpio2_af1_rx1) = "001"',
	'                      else p2_ren(pnum_gpio1_rx1);',
	'        rx1_in <= prt3_in(pnum_gpio2_af1_rx1)',
	'                  when p3_afs((3 * pnum_gpio2_af1_rx1) + 2 downto 3 * pnum_gpio2_af1_rx1) = "001"',
	'                  else prt2_in(pnum_gpio1_rx1);',
]
GPIO1_PRIMARY_PLANES = [
	'        afunc2_out <= (',
	'            pnum_gpio1_rx1 => rx1_out,      -- GPIO1 pin 7',
	'            pnum_gpio1_tx1 => tx1_out,      -- GPIO1 pin 6',
	'            pnum_gpio1_rx0 => rx0_out,      -- GPIO1 pin 5',
	'            pnum_gpio1_tx0 => tx0_out,      -- GPIO1 pin 4',
	'            pnum_gpio1_sck1 => sck1_out,    -- GPIO1 pin 3',
	'            pnum_gpio1_mosi1 => mosi1_out,  -- GPIO1 pin 2',
	'            pnum_gpio1_miso1 => miso1_out,  -- GPIO1 pin 1',
	'            0 => p2_out(0)                  -- CS1 line manually toggled with GPIO1',
	'        );',
	'        afunc2_dir <= (',
	'            pnum_gpio1_rx1 => rx1_dir,      -- GPIO1 pin 7',
	'            pnum_gpio1_tx1 => tx1_dir,      -- GPIO1 pin 6',
	'            pnum_gpio1_rx0 => rx0_dir,      -- GPIO1 pin 5',
	'            pnum_gpio1_tx0 => tx0_dir,      -- GPIO1 pin 4',
	'            pnum_gpio1_sck1 => sck1_dir,    -- GPIO1 pin 3',
	'            pnum_gpio1_mosi1 => mosi1_dir,  -- GPIO1 pin 2',
	'            pnum_gpio1_miso1 => miso1_dir,  -- GPIO1 pin 1',
	'            0 => p2_dir(0)',
	'        );',
	'        afunc2_ren <= (',
	'            pnum_gpio1_rx1 => rx1_ren,      -- GPIO1 pin 7',
	'            pnum_gpio1_tx1 => tx1_ren,      -- GPIO1 pin 6',
	'            pnum_gpio1_rx0 => rx0_ren,      -- GPIO1 pin 5',
	'            pnum_gpio1_tx0 => tx0_ren,      -- GPIO1 pin 4',
	'            pnum_gpio1_sck1 => sck1_ren,    -- GPIO1 pin 3',
	'            pnum_gpio1_mosi1 => mosi1_ren,  -- GPIO1 pin 2',
	'            pnum_gpio1_miso1 => miso1_ren,  -- GPIO1 pin 1',
	'            0 => p2_ren(0)',
	'        );',
]
GPIO1_AF1_PLANES = [
	'        -- AF1 plane: TIMER0/1 compare (PWM) outputs on P2.0-3 (the SPI1 pins).',
	'        -- I2C1 relocation on P2.4/5 (v2), I2C0 relocation on P2.6/7 (the UART1 pins), so both I2C buses land on this port at AF1.',
	'        afunc2_af1_out <= (',
	'            pnum_gpio1_af1_scl0 => scl0_out,        -- GPIO1 pin 7',
	'            pnum_gpio1_af1_sda0 => sda0_out,        -- GPIO1 pin 6',
	'            pnum_gpio1_af1_scl1 => scl1_out,        -- GPIO1 pin 5',
	'            pnum_gpio1_af1_sda1 => sda1_out,        -- GPIO1 pin 4',
	'            pnum_gpio1_af1_t1_cmp1 => t1_cmp1_out,  -- GPIO1 pin 3',
	'            pnum_gpio1_af1_t1_cmp0 => t1_cmp0_out,  -- GPIO1 pin 2',
	'            pnum_gpio1_af1_t0_cmp1 => t0_cmp1_out,  -- GPIO1 pin 1',
	'            pnum_gpio1_af1_t0_cmp0 => t0_cmp0_out   -- GPIO1 pin 0',
	'        );',
	'        afunc2_af1_dir <= (',
	'            pnum_gpio1_af1_scl0 => scl0_dir,        -- GPIO1 pin 7',
	'            pnum_gpio1_af1_sda0 => sda0_dir,        -- GPIO1 pin 6',
	'            pnum_gpio1_af1_scl1 => scl1_dir,        -- GPIO1 pin 5',
	'            pnum_gpio1_af1_sda1 => sda1_dir,        -- GPIO1 pin 4',
	'            pnum_gpio1_af1_t1_cmp1 => t1_cmp1_dir,  -- GPIO1 pin 3',
	'            pnum_gpio1_af1_t1_cmp0 => t1_cmp0_dir,  -- GPIO1 pin 2',
	'            pnum_gpio1_af1_t0_cmp1 => t0_cmp1_dir,  -- GPIO1 pin 1',
	'            pnum_gpio1_af1_t0_cmp0 => t0_cmp0_dir   -- GPIO1 pin 0',
	'        );',
	'        afunc2_af1_ren <= (',
	'            pnum_gpio1_af1_scl0 => scl0_ren,        -- GPIO1 pin 7',
	'            pnum_gpio1_af1_sda0 => sda0_ren,        -- GPIO1 pin 6',
	'            pnum_gpio1_af1_scl1 => scl1_ren,        -- GPIO1 pin 5',
	'            pnum_gpio1_af1_sda1 => sda1_ren,        -- GPIO1 pin 4',
	'            pnum_gpio1_af1_t1_cmp1 => t1_cmp1_ren,  -- GPIO1 pin 3',
	'            pnum_gpio1_af1_t1_cmp0 => t1_cmp0_ren,  -- GPIO1 pin 2',
	'            pnum_gpio1_af1_t0_cmp1 => t0_cmp1_ren,  -- GPIO1 pin 1',
	'            pnum_gpio1_af1_t0_cmp0 => t0_cmp0_ren   -- GPIO1 pin 0',
	'        );',
]
GPIO2_TIMER_MUXES = [
	'        -- Compare (PWM) outputs are available at three locations (home P3.0/1/4/5, AF1 on P2.0-3, AF1 on P4.4-7) and the peripheral ren_in follows the selection with fixed priority P2, then P4, then home.',
	'        t0_cmp0_ren_in  <= p2_ren(pnum_gpio1_af1_t0_cmp0)',
	'                           when p2_afs((3 * pnum_gpio1_af1_t0_cmp0) + 2 downto 3 * pnum_gpio1_af1_t0_cmp0) = "001"',
	'                           else p4_ren(pnum_gpio3_af1_t0_cmp0)',
	'                           when p4_afs((3 * pnum_gpio3_af1_t0_cmp0) + 2 downto 3 * pnum_gpio3_af1_t0_cmp0) = "001"',
	'                           else p3_ren(pnum_gpio2_t0_cmp0);',
	'        t0_cmp1_ren_in  <= p2_ren(pnum_gpio1_af1_t0_cmp1)',
	'                           when p2_afs((3 * pnum_gpio1_af1_t0_cmp1) + 2 downto 3 * pnum_gpio1_af1_t0_cmp1) = "001"',
	'                           else p4_ren(pnum_gpio3_af1_t0_cmp1)',
	'                           when p4_afs((3 * pnum_gpio3_af1_t0_cmp1) + 2 downto 3 * pnum_gpio3_af1_t0_cmp1) = "001"',
	'                           else p3_ren(pnum_gpio2_t0_cmp1);',
	'        t1_cmp0_ren_in  <= p2_ren(pnum_gpio1_af1_t1_cmp0)',
	'                           when p2_afs((3 * pnum_gpio1_af1_t1_cmp0) + 2 downto 3 * pnum_gpio1_af1_t1_cmp0) = "001"',
	'                           else p4_ren(pnum_gpio3_af1_t1_cmp0)',
	'                           when p4_afs((3 * pnum_gpio3_af1_t1_cmp0) + 2 downto 3 * pnum_gpio3_af1_t1_cmp0) = "001"',
	'                           else p3_ren(pnum_gpio2_t1_cmp0);',
	'        t1_cmp1_ren_in  <= p2_ren(pnum_gpio1_af1_t1_cmp1)',
	'                           when p2_afs((3 * pnum_gpio1_af1_t1_cmp1) + 2 downto 3 * pnum_gpio1_af1_t1_cmp1) = "001"',
	'                           else p4_ren(pnum_gpio3_af1_t1_cmp1)',
	'                           when p4_afs((3 * pnum_gpio3_af1_t1_cmp1) + 2 downto 3 * pnum_gpio3_af1_t1_cmp1) = "001"',
	'                           else p3_ren(pnum_gpio2_t1_cmp1);',
	'',
	'        -- Capture inputs relocate to P4.0-3 (AF1); home pads stay the default',
	'        t0_cap0_in      <= prt4_in(pnum_gpio3_af1_t0_cap0)',
	'                           when p4_afs((3 * pnum_gpio3_af1_t0_cap0) + 2 downto 3 * pnum_gpio3_af1_t0_cap0) = "001"',
	'                           else prt3_in(pnum_gpio2_t0_cap0);',
	'        t0_cap1_in      <= prt4_in(pnum_gpio3_af1_t0_cap1)',
	'                           when p4_afs((3 * pnum_gpio3_af1_t0_cap1) + 2 downto 3 * pnum_gpio3_af1_t0_cap1) = "001"',
	'                           else prt3_in(pnum_gpio2_t0_cap1);',
	'        t1_cap0_in      <= prt4_in(pnum_gpio3_af1_t1_cap0)',
	'                           when p4_afs((3 * pnum_gpio3_af1_t1_cap0) + 2 downto 3 * pnum_gpio3_af1_t1_cap0) = "001"',
	'                           else prt3_in(pnum_gpio2_t1_cap0);',
	'        t1_cap1_in      <= prt4_in(pnum_gpio3_af1_t1_cap1)',
	'                           when p4_afs((3 * pnum_gpio3_af1_t1_cap1) + 2 downto 3 * pnum_gpio3_af1_t1_cap1) = "001"',
	'                           else prt3_in(pnum_gpio2_t1_cap1);',
	'        t0_cap0_ren_in  <= p4_ren(pnum_gpio3_af1_t0_cap0)',
	'                           when p4_afs((3 * pnum_gpio3_af1_t0_cap0) + 2 downto 3 * pnum_gpio3_af1_t0_cap0) = "001"',
	'                           else p3_ren(pnum_gpio2_t0_cap0);',
	'        t1_cap0_ren_in  <= p4_ren(pnum_gpio3_af1_t1_cap0)',
	'                           when p4_afs((3 * pnum_gpio3_af1_t1_cap0) + 2 downto 3 * pnum_gpio3_af1_t1_cap0) = "001"',
	'                           else p3_ren(pnum_gpio2_t1_cap0);',
	'        t0_cap1_ren_in  <= p4_ren(pnum_gpio3_af1_t0_cap1)',
	'                           when p4_afs((3 * pnum_gpio3_af1_t0_cap1) + 2 downto 3 * pnum_gpio3_af1_t0_cap1) = "001"',
	'                           else p3_ren(pnum_gpio2_t0_cap1);',
	'        t1_cap1_ren_in  <= p4_ren(pnum_gpio3_af1_t1_cap1)',
	'                           when p4_afs((3 * pnum_gpio3_af1_t1_cap1) + 2 downto 3 * pnum_gpio3_af1_t1_cap1) = "001"',
	'                           else p3_ren(pnum_gpio2_t1_cap1);',
]
GPIO2_PRIMARY_PLANES = [
	'        afunc3_out <= (',
	'            pnum_gpio2_t1_cap1 => t1_cap1_out,                  -- GPIO2 pin 7',
	'            pnum_gpio2_t1_cap0 => p3_out(pnum_gpio2_t1_cap0),   -- GPIO2 pin 6',
	'            pnum_gpio2_t1_cmp1 => t1_cmp1_out,                  -- GPIO2 pin 5',
	'            pnum_gpio2_t1_cmp0 => t1_cmp0_out,                  -- GPIO2 pin 4',
	'            pnum_gpio2_t0_cap1 => t0_cap1_out,                  -- GPIO2 pin 3',
	'            pnum_gpio2_t0_cap0 => p3_out(pnum_gpio2_t0_cap0),   -- GPIO2 pin 2',
	'            pnum_gpio2_t0_cmp1 => t0_cmp1_out,                  -- GPIO2 pin 1',
	'            pnum_gpio2_t0_cmp0 => t0_cmp0_out                   -- GPIO2 pin 0',
	'        );',
	'        afunc3_dir <= (',
	'            pnum_gpio2_t1_cap1 => t1_cap1_dir, -- GPIO2 pin 7',
	'            pnum_gpio2_t1_cap0 => t1_cap0_dir, -- GPIO2 pin 6',
	'            pnum_gpio2_t1_cmp1 => t1_cmp1_dir, -- GPIO2 pin 5',
	'            pnum_gpio2_t1_cmp0 => t1_cmp0_dir, -- GPIO2 pin 4',
	'            pnum_gpio2_t0_cap1 => t0_cap1_dir, -- GPIO2 pin 3',
	'            pnum_gpio2_t0_cap0 => t0_cap0_dir, -- GPIO2 pin 2',
	'            pnum_gpio2_t0_cmp1 => t0_cmp1_dir, -- GPIO2 pin 1',
	'            pnum_gpio2_t0_cmp0 => t0_cmp0_dir  -- GPIO2 pin 0',
	'        );',
	'        afunc3_ren <= (',
	'            pnum_gpio2_t1_cap1 => t1_cap1_ren, -- GPIO2 pin 7',
	'            pnum_gpio2_t1_cap0 => t1_cap0_ren, -- GPIO2 pin 6',
	'            pnum_gpio2_t1_cmp1 => t1_cmp1_ren, -- GPIO2 pin 5',
	'            pnum_gpio2_t1_cmp0 => t1_cmp0_ren, -- GPIO2 pin 4',
	'            pnum_gpio2_t0_cap1 => t0_cap1_ren, -- GPIO2 pin 3',
	'            pnum_gpio2_t0_cap0 => t0_cap0_ren, -- GPIO2 pin 2',
	'            pnum_gpio2_t0_cmp1 => t0_cmp1_ren, -- GPIO2 pin 1',
	'            pnum_gpio2_t0_cmp0 => t0_cmp0_ren  -- GPIO2 pin 0',
	'        );',
]
GPIO3_AF1_PLANES = [
	'        -- AF1 plane: TIMER0/1 capture inputs relocate to P4.0-3 (the I2C pins), compare (PWM) outputs to P4.4-7 (the dead DTP pins).',
	"        -- Captures are inputs: out slice '0', dir/ren from the timer.",
	'        afunc4_af1_out <= (',
	'            pnum_gpio3_af1_t1_cmp1 => t1_cmp1_out,  -- GPIO3 pin 7',
	'            pnum_gpio3_af1_t1_cmp0 => t1_cmp0_out,  -- GPIO3 pin 6',
	'            pnum_gpio3_af1_t0_cmp1 => t0_cmp1_out,  -- GPIO3 pin 5',
	'            pnum_gpio3_af1_t0_cmp0 => t0_cmp0_out,  -- GPIO3 pin 4',
	"            pnum_gpio3_af1_t1_cap1 => '0',          -- GPIO3 pin 3",
	"            pnum_gpio3_af1_t1_cap0 => '0',          -- GPIO3 pin 2",
	"            pnum_gpio3_af1_t0_cap1 => '0',          -- GPIO3 pin 1",
	"            pnum_gpio3_af1_t0_cap0 => '0'           -- GPIO3 pin 0",
	'        );',
	'        afunc4_af1_dir <= (',
	'            pnum_gpio3_af1_t1_cmp1 => t1_cmp1_dir,  -- GPIO3 pin 7',
	'            pnum_gpio3_af1_t1_cmp0 => t1_cmp0_dir,  -- GPIO3 pin 6',
	'            pnum_gpio3_af1_t0_cmp1 => t0_cmp1_dir,  -- GPIO3 pin 5',
	'            pnum_gpio3_af1_t0_cmp0 => t0_cmp0_dir,  -- GPIO3 pin 4',
	'            pnum_gpio3_af1_t1_cap1 => t1_cap1_dir,  -- GPIO3 pin 3',
	'            pnum_gpio3_af1_t1_cap0 => t1_cap0_dir,  -- GPIO3 pin 2',
	'            pnum_gpio3_af1_t0_cap1 => t0_cap1_dir,  -- GPIO3 pin 1',
	'            pnum_gpio3_af1_t0_cap0 => t0_cap0_dir   -- GPIO3 pin 0',
	'        );',
	'        afunc4_af1_ren <= (',
	'            pnum_gpio3_af1_t1_cmp1 => t1_cmp1_ren,  -- GPIO3 pin 7',
	'            pnum_gpio3_af1_t1_cmp0 => t1_cmp0_ren,  -- GPIO3 pin 6',
	'            pnum_gpio3_af1_t0_cmp1 => t0_cmp1_ren,  -- GPIO3 pin 5',
	'            pnum_gpio3_af1_t0_cmp0 => t0_cmp0_ren,  -- GPIO3 pin 4',
	'            pnum_gpio3_af1_t1_cap1 => t1_cap1_ren,  -- GPIO3 pin 3',
	'            pnum_gpio3_af1_t1_cap0 => t1_cap0_ren,  -- GPIO3 pin 2',
	'            pnum_gpio3_af1_t0_cap1 => t0_cap1_ren,  -- GPIO3 pin 1',
	'            pnum_gpio3_af1_t0_cap0 => t0_cap0_ren   -- GPIO3 pin 0',
	'        );',
]
ANALOG_TIE_OFFS = [
	'    /* Peripheral-window slots 11/12 (0x4B00/0x4C00) and IRQ vectors 55/56 are reserved gaps (read 0, tied low).',
	'       Tie off the unused analog alt-function outputs so those pins act as plain GPIO:',
	'         GPIO2 pins 3/7 (T0/T1 CAP1 out)',
	'         GPIO3 pins 4-7 (DTP0-3) */',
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
	'        -- AFE digital register stubs (four 64 B sub-slots of page-0 slot 12 @0x4C00/40/80/C0) + the shared EIS engine stub (IRQ-router page top quarter @0x7C00-0x7FFF).',
	'        -- Each is an afe_stub with an s_master ownership gate and a REGISTERED read (no bridge); the EIS block is hart-0-only.',
	'        signal shslv_afe_sel    : std_logic;   -- page-0 slot 12 (0x4C00) hit',
	'        signal shslv_afe0_sel,  shslv_afe0_en  : std_logic;',
	'        signal shslv_afe1_sel,  shslv_afe1_en  : std_logic;',
	'        signal shslv_afe2_sel,  shslv_afe2_en  : std_logic;',
	'        signal shslv_afe3_sel,  shslv_afe3_en  : std_logic;',
	'        signal shslv_eis_sel,   shslv_eis_en   : std_logic;',
	"        signal shslv_rd_afe0    : std_logic := '0';",
	"        signal shslv_rd_afe1    : std_logic := '0';",
	"        signal shslv_rd_afe2    : std_logic := '0';",
	"        signal shslv_rd_afe3    : std_logic := '0';",
	"        signal shslv_rd_eis     : std_logic := '0';",
	'        signal afe0_rdata       : std_logic_vector(31 downto 0);',
	'        signal afe1_rdata       : std_logic_vector(31 downto 0);',
	'        signal afe2_rdata       : std_logic_vector(31 downto 0);',
	'        signal afe3_rdata       : std_logic_vector(31 downto 0);',
	'        signal eis_rdata        : std_logic_vector(31 downto 0);',
	"        -- Level IRQ from each stub's IF word, aggregated here for observability.",
	'        -- Not routed to the irq_router: the 85-source map has only 2 reserved slots for the 5 sources this would need.',
	'        signal afe_eis_irq      : std_logic_vector(4 downto 0);',
]
AFE_SLOT12_INSTANCES = [
	"    -- AFE register stubs + shared EIS engine stub: four AFE sites subdivide page-0 slot 12 (0x4C00) into 64 B sub-slots (sub-slot = sh_addr(5:4)), each answers only for its owner hart OR hart 0, and the EIS engine is hart-0-only in the IRQ-router page top quarter (0x7C00-0x7FFF, where irq_router's ADDR_W=10 decode is inert); a denied read returns 0, a denied write is dropped, and every stub resets all-zero.",
	'    afe0: entity work.afe_stub',
	'        generic map (OWNER_HART => 0)   -- 0x4C00: hart 0 only',
	'        port map (clk => mclk, resetn => resetn, en => shslv_afe0_en,',
	'            we => sh_we, addr => sh_addr(3 downto 0), wdata => sh_wdata,',
	'            master => sh_master, rdata => afe0_rdata, irq => afe_eis_irq(0));',
	'    afe1: entity work.afe_stub',
	'        generic map (OWNER_HART => 1)   -- 0x4C40: hart 1 or hart 0',
	'        port map (clk => mclk, resetn => resetn, en => shslv_afe1_en,',
	'            we => sh_we, addr => sh_addr(3 downto 0), wdata => sh_wdata,',
	'            master => sh_master, rdata => afe1_rdata, irq => afe_eis_irq(1));',
	'    afe2: entity work.afe_stub',
	'        generic map (OWNER_HART => 2)   -- 0x4C80: hart 2 or hart 0',
	'        port map (clk => mclk, resetn => resetn, en => shslv_afe2_en,',
	'            we => sh_we, addr => sh_addr(3 downto 0), wdata => sh_wdata,',
	'            master => sh_master, rdata => afe2_rdata, irq => afe_eis_irq(2));',
	'    afe3: entity work.afe_stub',
	'        generic map (OWNER_HART => 3)   -- 0x4CC0: hart 3 or hart 0',
	'        port map (clk => mclk, resetn => resetn, en => shslv_afe3_en,',
	'            we => sh_we, addr => sh_addr(3 downto 0), wdata => sh_wdata,',
	'            master => sh_master, rdata => afe3_rdata, irq => afe_eis_irq(3));',
	'    eis0: entity work.afe_stub',
	'        generic map (OWNER_HART => 0)   -- 0x7C00: EIS engine, hart 0 only',
	'        port map (clk => mclk, resetn => resetn, en => shslv_eis_en,',
	'            we => sh_we, addr => sh_addr(3 downto 0), wdata => sh_wdata,',
	'            master => sh_master, rdata => eis_rdata, irq => afe_eis_irq(4));',
]

# Memory-bus port-map specs per instance. Fields:
#   periph   : description peripheral name
#   ports    : port names in the RTL's order for this component type
#   width    : port-name column width (component-type formatting)
#   trailing : per-line trailing-space flags matching the RTL formatting, or None
#   comment  : 'slot' (derived page-3 comment), 'plain' (window comment, no slot),
#              'i2c' or 'npu' (two-line combinational-read comments), or None
BUS_ORDER_A = ['clk_mem', 'en_mem', 'wen', 'addr_periph', 'write_data', 'read_data']	# SYSTEM/UART/TIMER
BUS_ORDER_B = ['clk_mem', 'en', 'wen', 'write_data', 'read_data', 'addr_periph']	# GPIO
BUS_ORDER_C = ['clk_mem', 'en_mem', 'wen', 'write_data', 'read_data', 'addr_periph']	# SPI
BUS_SPECS = {
	'system0': {'periph': 'SYSTEM', 'ports': BUS_ORDER_A, 'width': 14, 'trailing': None, 'comment': 'slot'},
	'gpio0':   {'periph': 'GPIO0', 'ports': BUS_ORDER_B, 'width': 16, 'trailing': None, 'comment': 'slot'},
	'gpio1':   {'periph': 'GPIO1', 'ports': BUS_ORDER_B, 'width': 16, 'trailing': None, 'comment': None},
	'gpio2':   {'periph': 'GPIO2', 'ports': BUS_ORDER_B, 'width': 16, 'trailing': None, 'comment': None},
	'gpio3':   {'periph': 'GPIO3', 'ports': BUS_ORDER_B, 'width': 16, 'trailing': None, 'comment': None},
	'spi0':    {'periph': 'SPI0', 'ports': BUS_ORDER_C, 'width': 16, 'trailing': None, 'comment': 'slot'},
	'spi1':    {'periph': 'SPI1', 'ports': BUS_ORDER_C, 'width': 16, 'trailing': None, 'comment': 'slot'},
	'uart0':   {'periph': 'UART0', 'ports': BUS_ORDER_A, 'width': 12, 'trailing': None, 'comment': 'slot'},
	'uart1':   {'periph': 'UART1', 'ports': BUS_ORDER_A, 'width': 12, 'trailing': None, 'comment': 'slot'},
	'i2c0':    {'periph': 'I2C0', 'ports': None, 'width': None, 'trailing': None, 'comment': 'i2c'},
	'i2c1':    {'periph': 'I2C1', 'ports': None, 'width': None, 'trailing': None, 'comment': 'i2c'},
	'timer0':  {'periph': 'TIMER0', 'ports': BUS_ORDER_A, 'width': 13, 'trailing': None, 'comment': 'slot'},
	'timer1':  {'periph': 'TIMER1', 'ports': BUS_ORDER_A, 'width': 13, 'trailing': None, 'comment': 'slot'},
	'npu0':    {'periph': 'NPU', 'ports': None, 'width': None, 'trailing': None, 'comment': 'npu'},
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
		# the second new arbiter master after the DMA. The same knob carries the JTAG DTM (dtm0):
		# there is no debug.jtag sub-knob, because the OR-merge keeps the raw-DMI drive path alive
		# with the DTM present and inert.
		self.debug = geo.get('debug', False)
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
			self.shimGroups = [g for g in self.shimGroups if g[1] != ['NPU']]
		if not self.i2c1:
			del self.shslv['I2C1']
			self.pg0SelOrder.remove('I2C1')
			del self.busSpecs['i2c1']
			groups = []
			for (comment, names, pad) in self.shimGroups:
				if 'I2C1' in names:
					names = [n for n in names if n != 'I2C1']
					comment = [c.replace('I2C0/I2C1', 'I2C0 (I2C1 dropped)') for c in comment]
				groups.append((comment, names, pad))
			self.shimGroups = groups
		# Dropped UART1, SPI1 and TIMER1 get the same shslv, order, bus and shim treatment as
		# I2C1. The M7c shim group covers SPI1 and UART1, its comment reworded per survivor, and
		# disappears when both are dropped; TIMER1 leaves the M7b group, whose comment stays valid
		# for the surviving TIMER0 and GPIO movers.
		for flag, pname, bkey in ((self.uart1, 'UART1', 'uart1'),
				(self.spi1, 'SPI1', 'spi1'), (self.timer1, 'TIMER1', 'timer1')):
			if flag:
				continue
			del self.shslv[pname]
			self.pg0SelOrder.remove(pname)
			del self.busSpecs[bkey]
			self.shimGroups = [(c, [n for n in ns if n != pname], p)
				for (c, ns, p) in self.shimGroups]
		if not (self.spi1 and self.uart1):
			if self.spi1 and not self.uart1:
				m7c = ["-- SPI1 (UART1 dropped by this configuration): its flash FSM is compiled out by ENABLE_EXTENDED_MEM=false, and its baud core runs on smclk, so the SYS_CLK_CR=0 rule applies to SPI software too"]
			elif self.uart1 and not self.spi1:
				m7c = ['-- UART1 (SPI1 dropped by this configuration): its baud core runs on smclk, so the SYS_CLK_CR=0 rule applies']
			else:
				m7c = None	# both dropped: the whole M7c shim group disappears
			groups = []
			for (comment, names, pad) in self.shimGroups:
				if comment and comment[0].startswith('-- SPI1 + UART1'):
					if m7c is None:
						continue
					comment = m7c
				groups.append((comment, names, pad))
			self.shimGroups = groups
		# QSPI0 is an added page-0 slot-12 slave, the opposite of the droppable instances above.
		# It enters the shim, decode and read-mux fabric like any 'periph' peripheral; its
		# instance, with the QSPI serial pins, is emitted by emitSlot12Instances rather than a
		# bus: side block.
		if self.qspi:
			self.shslv['QSPI0'] = {'sel': 'qspi0', 'shim': 'qspi0', 'rdata': 'qspi0_sh_rdata'}
			insertAt = self.pg0SelOrder.index('GPIO3') if 'GPIO3' in self.pg0SelOrder else len(self.pg0SelOrder)
			self.pg0SelOrder.insert(insertAt, 'QSPI0')	# slot 12, between NPU (10) and GPIO3 (13)
			self.shimGroups.append((
				['-- QSPI0 (slot 12 @0x4C00) shim: registered read (no bridge), smclk baud core (SYS_CLK_CR=0 rule).',
				 '-- Active-low one-cycle en and resv-gated lanes, like the other shim peripherals.'],
				['QSPI0'], 14))
		self.shimGroups = [g for g in self.shimGroups if g[1]]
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
		for _, names, _ in self.shimGroups:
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
					lines.append(' ' * 8 + 'signal ' + ('irq_gpio' + str(port)).ljust(17)
						+ ': std_logic_vector(7 downto 0);  -- GPIO' + str(port) + ' Interrupt')
					emittedGpio.add(port)
				continue
			name = 'irq_' + irqbName[len('IRQB_'):].lower()
			mi2c = re.match(r'^IRQB_I2C(\d)_(\w+)$', irqbName)
			if mi2c:
				inst = int(mi2c.group(1))
				comment = 'I2C' + mi2c.group(1) + ' ' + I2C_DECL_COMMENTS[(mi2c.group(2).lower(), inst)]
				pad = 16	# the RTL's I2C block is aligned one column tighter
			else:
				comment = desc
				pad = 17
			lines.append(' ' * 8 + 'signal ' + name.ljust(pad) + ': std_logic;  -- ' + comment)
		return lines

	def emitIrqComb(self):
		lines = [' ' * 8 + 'irq_comb <= (']
		for irqbName, desc in self.irqVectors:
			if irqbName.startswith('IRQB_CLINT_'):
				continue	# emitted below with the M5b comment
			if irqbName == 'IRQB_RSVD55' and self.afeStubs:
				# The ex-AFE0 slot is the aggregated AFE_SHARED source: the OR of the four per-hart AFE IF
				# level lines. Hart 0, the only master that can read all four AFE IF words, demuxes it in
				# its source-55 handler.
				lines.append(' ' * 12 + irqbName.ljust(16)
					+ '=> afe_eis_irq(0) or afe_eis_irq(1) or afe_eis_irq(2) or afe_eis_irq(3),')
				continue
			if irqbName == 'IRQB_RSVD56' and self.afeStubs:
				# The ex-SARADC0 slot is the shared EIS engine level, hart-0 only.
				lines.append(' ' * 12 + irqbName.ljust(16) + '=> afe_eis_irq(4),')
				continue
			if irqbName.startswith('IRQB_RSVD'):
				continue	# reserved vector gap — falls through to 'others => irq_tielow'
			lines.append(' ' * 12 + irqbName.ljust(16) + '=> ' + self.irqSignalName(irqbName) + ',')
		lines.append(' ' * 12 + '-- The CLINT slots (83/84) fall through to irq_tielow: every hart gets its own msip/mtip on dedicated wires, and the source vector feeds ONLY the irq_router (meip claim/complete delivery)')
		lines.append(' ' * 12 + 'others          => irq_tielow')
		lines.append(' ' * 8 + ');')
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
		lines.append(ind + '-- Page select on s_addr(' + str(self.shAw - 1) + ':12): page ' + self.pageBits(0) + ' is the shared boot ROM (the single rom2k_hvt_pg ' + self.allHartsPhrase() + (' resets' if self.nHarts() == 1 else ' reset') + ' into), page ' + self.pageBits(2) + ' is the TCM region (tile-private, never arrives here).')
		lines.append(ind + '-- The ROM select is the exception to the page decode: it is sized by RomSize, so a ROM smaller than its page leaves the tail of page ' + self.pageBits(0) + ' unmapped instead of mirrored.')
		lines.append(ind + 'shslv_rom_sel'.ljust(16) + ' <= \'1\' when sh_addr(SH_AW-1 downto RomAddrBits) = RomSelZeros else \'0\';')
		lines.append(ind + 'shslv_perwin_sel'.ljust(16) + ' <= \'1\' when ' + psl + ' = "' + self.pageBits(1) + '" else \'0\';')
		if self.npu:
			lines.append(ind + 'shslv_npuram_sel'.ljust(16) + ' <= \'1\' when ' + psl + ' = "' + self.pageBits(3) + '" else \'0\';')
		for b in range(self.banks):
			lines.append(ind + ('shslv_bank' + str(b) + '_sel').ljust(16) + ' <= \'1\' when ' + psl + ' = "'
				+ self.pageBits(4 + b) + '" else \'0\';')
		for h in range(len(self.apertures())):
			if h == 0:
				lines.append(ind + '-- The read-only TCM apertures, one page each at 0x20000 + 0x4000*h.')
				lines.append(ind + '-- Access control (management hart only, reads only, dark-tile zero-completion) lives in the sequencer below, not in this decode.')
			lines.append(ind + ('shslv_tcmw' + str(h) + '_sel').ljust(16) + ' <= \'1\' when ' + psl
				+ ' = "' + self.pageBits(8 + h) + '" else \'0\';')
		lines.append(ind + '-- peripheral-window pages on sh_addr(11:10): page 0 = the 16 slots, page 1 = CLINT, page 2 = MUTEX bank, page 3 = IRQ router')
		lines.append(ind + 'shslv_pg0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "00" else \'0\';')
		lines.append(ind + 'shslv_clint_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + clintBits + '" else \'0\';')
		# Page 2 (MUTEX, 0x6000) is always carved into 256 B sub-slots on sh_addr(9:6), because
		# GPIO4 and GPIO5 at sub-slots 3 and 4 are unconditional. The mutex bank keeps sub-slot 0
		# (0x6000-0x60FF), I3C0 sub-slot 1 (0x6100), NFC0 sub-slot 2 (0x6200), GPIO4 sub-slot 3
		# (0x6300) and GPIO5 sub-slot 4 (0x6400); the rest are reserved. Tightening the mutex
		# decode from the page-wide alias retires the aliased CLAIM side effect, where an aliased
		# mutex read fired an atomic claim. All 16 mutexes live below 0x6040, so this is
		# behaviourally safe.
		lines.append(ind + '-- Page 2 (MUTEX/0x6000) is carved into 256 B sub-slots on sh_addr(9:6): mutex bank sub-slot 0 (0x6000-0x60FF), I3C0 sub-slot 1 (0x6100), NFC0 sub-slot 2 (0x6200), GPIO4 sub-slot 3 (0x6300), GPIO5 sub-slot 4 (0x6400).')
		lines.append(ind + '-- Keep the mutex decode narrow: a page-wide alias fires the atomic CLAIM side effect on any page-2 read (all 16 mutexes live below 0x6040).')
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
			lines.append(ind + '-- Page-3 sub-decode: irq_router keeps 0x7000-0x7BFF and the shared EIS engine stub owns the top quarter 0x7C00-0x7FFF (the router ADDR_W=10 decode is inert above word 522, so only aliased space is taken).')
			lines.append(ind + 'shslv_irtr_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + irtrBits + '" and sh_addr(9 downto 8) /= "11" else \'0\';')
			lines.append(ind + 'shslv_eis_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + irtrBits + '" and sh_addr(9 downto 8) = "11" else \'0\';')
		elif self.pinmux:
			lines.append(ind + '-- Page-3 sub-decode: irq_router keeps 0x7000-0x7BFF and PINMUX owns the top quarter 0x7C00-0x7FFF (the router ADDR_W=10 decode is inert above word 523, so only aliased space is taken). Page-2 sub-slot 12 is NOT where PINMUX lives: an overlay configuration puts AFE2 site 0 there.')
			lines.append(ind + 'shslv_irtr_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + irtrBits + '" and sh_addr(9 downto 8) /= "11" else \'0\';')
			lines.append(ind + 'shslv_pinmux0_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + irtrBits + '" and sh_addr(9 downto 8) = "11" else \'0\';')
		else:
			# Neither page-3 tenant: irq_router owns the whole page 3.
			lines.append(ind + 'shslv_irtr_sel'.ljust(16) + ' <= shslv_perwin_sel when sh_addr(11 downto 10) = "' + irtrBits + '" else \'0\';')
		lines.append(ind + '-- page-0 slots (slot = sh_addr(9:6)) at the LEGACY 0x4000 numbering: every peripheral at its original Myshkin address, shared by ' + self.allHartsPhrase(spelled=False))
		for name in self.pg0SelOrder:
			selName = 'shslv_' + self.shslv[name]['sel'] + '_sel'
			lines.append(ind + selName.ljust(16) + ' <= shslv_pg0_sel when sh_addr(9 downto 6) = "'
				+ format(self.winSlot(name), '04b') + '" else \'0\';')
		lines.append(ind + '-- The power controller is a NATIVE slave in page-0 slot 11 (0x4B00): slot-decoded like the peripherals above, but it speaks the arbiter protocol directly (no shim).')
		for name in PG0_NATIVE_ORDER:
			selName = 'shslv_' + self.shslv[name]['sel'] + '_sel'
			lines.append(ind + selName.ljust(16) + ' <= shslv_pg0_sel when sh_addr(9 downto 6) = "'
				+ format(self.winSlot(name), '04b') + '" else \'0\';')
		# The AFE stubs subdivide page-0 slot 12 (0x4C00) into four 64 B sub-slots on sh_addr(5:4).
		# The s_master ownership gate lives inside afe_stub; only the sub-slot address decode is
		# here. With qspi instead of the stubs the slot is decoded whole as shslv_qspi0_sel in the
		# pg0SelOrder loop above.
		if self.afeStubs:
			lines.append(ind + '-- The AFE stubs subdivide page-0 slot 12 (0x4C00) into four 64 B sub-slots on sh_addr(5:4); the s_master ownership gate is inside afe_stub.')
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
		lines.append(ind + "-- The I2C read-bridge registers capture the I2C's COMBINATIONAL rdata at the latch-to-data edge (while its one-cycle en strobe is high and MABPart still selects the addressed register), so the arbiter's end-of-DATA capture sees the right value.")
		lines.append(ind + "-- Every other slave registers its own read; I2C.vhd's collapses to register 0 when en deasserts.")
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
			lines.append(ind * 3 + "-- The NPU's MabMmrQ is combinational too (same rule)")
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
		lines.append(cont + "(others => '0');  -- no slave (TCM page, unmapped)")
		return lines

	def emitSlot12Decls(self):
		'''Page-0 slot 12 (0x4C00) declarative region: the AFE stubs and EIS verbatim, or the QSPI0
		controller fabric nets, or nothing when slot 12 is unused.
		'''
		if self.afeStubs:
			return list(AFE_SLOT12_DECLS)
		if self.qspi:
			return [
				'        -- QSPI0 (Quad-SPI flash controller) occupies page-0 slot 12 (0x4C00).',
				'        -- sharedBus=periph shim; the read path is REGISTERED inside QSPI.vhd (no rdata bridge).',
				'        signal shslv_qspi0_sel, shslv_qspi0_en : std_logic;',
				"        signal shslv_rd_qspi0   : std_logic := '0';",
				'        signal qspi0_sh_rdata   : std_logic_vector(31 downto 0);',
				'        signal qspi0_sh_en_n    : std_logic;',
				'        signal shslv_qspi0_en_q : std_logic;   -- falling-mclk registered strobe (snapshot capture clock)',
				'        -- QSPI0 serial pins: the six pins (SCK, CS, IO0-3) are NOT routed through the GPIO alt-function planes.',
				'        -- io_in is tied low and the outputs are observed by nothing (no pad hookup).',
				'        signal qspi_sck_out, qspi_sck_dir : std_logic;',
				'        signal qspi_cs_out,  qspi_cs_dir  : std_logic;',
				'        signal qspi_io_in       : std_logic_vector(3 downto 0);',
				'        signal qspi_io_out      : std_logic_vector(3 downto 0);',
				'        signal qspi_io_dir      : std_logic_vector(3 downto 0);',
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
				'    -- QSPI0: Quad-SPI flash controller, page-0 slot 12 (0x4C00), smclk-domain serial core (SYS_CLK_CR=0 rule), registered read with no RX side effects, vectors 55 and 56; pins unbonded.',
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
				'    -- qspi_io_in is driven from the P5.2-5 AF1 input muxes (GPIO4).',
			]
		return []

	def afeStubsOrchOwners(self):
		'''The AFE/EIS instance block on an orchestrator config, degrading the verbatim text line by
		line so the two versions cannot drift. eis0 is re-emitted unchanged and through its own
		branch, so an ownership that matters is written down rather than inherited.
		'''
		out = []
		for ln in AFE_SLOT12_INSTANCES:
			t = ln.strip()
			if t.startswith('generic map (OWNER_HART =>'):
				owner = int(t.split('=>')[1].split(')')[0].strip())
				if 'EIS' in ln:
					# The EIS engine is management-hart only and the management hart is hart 0 in both
					# shapes, so this line does not move. Emitted here, not inherited; see the docstring.
					out.append('        generic map (OWNER_HART => 0)'
						+ '   -- 0x7C00: EIS engine, management hart 0 only')
				else:
					site = ln.split('--')[1].split(':')[0].strip()
					n = owner + 1
					out.append('        generic map (OWNER_HART => ' + str(n) + ')'
						+ '   -- ' + site + ': tile hart ' + str(n) + ' or hart 0')
				continue
			# Both narrative rewrites land on the same line now that the banner is one line, so they
			# run in sequence rather than as exclusive branches.
			if 'its owner hart OR hart 0' in ln or 'is hart-0-only' in ln:
				ln = ln.replace('its owner hart OR hart 0',
					'its owner TILE hart (1-4) OR hart 0, the orchestrator')
				ln = ln.replace('is hart-0-only', 'is hart-0-only (the orchestrator)')
			out.append(ln)
		return out

	def emitI3cDecls(self):
		'''I3C0 (page-2 sub-slot 1, 0x6100) declarative region: fabric nets for the hand-emitted shim
		and the placeholder serial pins; nothing when I3C is absent.
		'''
		if not self.i3c:
			return []
		return [
			'        /* I3C0 (I3C controller with dynamic address assignment + in-band interrupts), page-2 (MUTEX page) sub-slot 1 @0x6100.',
			'           Registered-read shim (no bridge); active-low one-cycle en; smclk serial core (SYS_CLK_CR=0 rule).',
			'           The irq_* lines drive vectors 86-93, above the frozen meip slot 85. */',
			'        signal shslv_i3c0_sel, shslv_i3c0_en : std_logic;',
			"        signal shslv_rd_i3c0    : std_logic := '0';",
			'        signal i3c0_sh_rdata    : std_logic_vector(31 downto 0);',
			'        signal i3c0_sh_en_n     : std_logic;',
			'        signal shslv_i3c0_en_q  : std_logic;   -- falling-mclk registered strobe (snapshot capture clock)',
			'        -- I3C0 SDA/SCL pins, not routed through the GPIO alt-function planes.',
			"        -- SDA_IN/SCL_IN are tied HIGH ('1') = idle (released) bus; the outputs and direction controls are observed by nothing (no pad).",
			'        signal i3c0_sda_out, i3c0_sda_dir : std_logic;',
			'        signal i3c0_scl_out, i3c0_scl_dir : std_logic;',
		]

	def emitI3cInstance(self):
		'''I3C0 instance region: the active-low en shim, the I3C entity and the placeholder pin ties;
		nothing when I3C is absent.
		'''
		if not self.i3c:
			return []
		return [
			'',
			'    -- I3C0: I3C controller, MUTEX-page sub-slot 1 @0x6100, smclk-domain serial core (SYS_CLK_CR=0 rule), registered read with no side effects, eight irq_* lines on vectors 86-93; pins unbonded, SDA_IN/SCL_IN tied HIGH (idle bus).',
			'    -- I3C registers its read on rising ClkMem, and the raw select deasserts in the same delta as that edge, so it takes the FALLING-MCLK re-registered strobe (see snapshot_strobe_reg).',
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
			'            SDA_IN      => i3c0_sda_in,   -- routed from P5.6 AF1 (GPIO4)',
			'            SDA_OUT     => i3c0_sda_out,',
			'            SDA_DIR     => i3c0_sda_dir,',
			'            SCL_IN      => i3c0_scl_in,   -- routed from P5.7 AF1 (GPIO4)',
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
			'        /* NFC0 (ISO 14443A tag / card-emulation engine), page-2 (MUTEX page) sub-slot 2 @0x6200: registered-read shim (no bridge), active-low one-cycle en off the falling-mclk re-registered strobe.',
			'           Three clock domains inside NFC.vhd: ClkMem (bus), clk = smclk (the CDC synchronizers and W1C retirement; SYS_CLK_CR=0 rule), and the off-die rf_clk protocol core.',
			'           The irq_* lines drive vectors 94-97. */',
			'        signal shslv_nfc0_sel, shslv_nfc0_en : std_logic;',
			"        signal shslv_rd_nfc0    : std_logic := '0';",
			'        signal nfc0_sh_rdata    : std_logic_vector(31 downto 0);',
			'        signal nfc0_sh_en_n     : std_logic;',
			'        signal shslv_nfc0_en_q  : std_logic;   -- falling-mclk registered strobe (snapshot capture clock)',
			'        -- NFC0 digital-AFE / RF interface: the six AFE signals are NOT routed to pads.',
			"        -- rf_clk and field_detect tie '0' (no carrier, no field), rf_rx ties '1' (idle envelope, no pause), and the outputs are observed by nothing.",
			'        signal nfc0_rf_txmod, nfc0_rf_tx_en, nfc0_afe_en : std_logic;',
		]

	def emitNfcInstance(self):
		'''NFC0 instance region: the active-low en shim, the NFC entity and the placeholder AFE ties;
		nothing when NFC is absent.
		'''
		if not self.nfc:
			return []
		lines = [
			'',
			'    -- NFC0: ISO 14443A tag / card-emulation engine, MUTEX-page sub-slot 2 @0x6200, bus/CDC on smclk and the protocol core on the off-die carrier-derived rf_clk, vectors 94-97; the 13.56 MHz front end is unbonded here, rf_clk/field_detect low and rf_rx high.',
			'    -- NFC registers its read on rising ClkMem and its W1C clears generate their own ClkMem level, so there is no falling_edge(EnMemPeriph) pre-latch left; the en still comes off the FALLING-MCLK re-registered strobe, which keeps the select stable across the sampling edge (see snapshot_strobe_reg).',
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
			'            rf_clk       => nfc0_rf_clk,       -- routed from P6.0 AF1 (GPIO5)',
			'            field_detect => nfc0_field_detect, -- routed from P6.2 AF1 (GPIO5)',
			'            rf_rx        => nfc0_rf_rx,        -- routed from P6.1 AF1 (GPIO5)',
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
			'        /* RTC0 (real-time clock: 32.768 kHz always-on wall clock + one-shot alarm + periodic tick, ONE combined IRQ), page-2 (MUTEX page) sub-slot 5 @0x6500.',
			'           Registered-read native slave with a PLAIN active-low one-cycle en shim: no falling_edge(EnMemPeriph) pre-latch and no capture-clock en_q register, because it registers its read on rising ClkMem over data already synchronized into the bus domain.',
			'           The clk port takes mclk (the free-running fabric clock hosts the LFXT-to-bus CDC synchronizers, the sticky W1C flags and the IRQ combiner) and the wall clock rides the ungated lfxt_in pad crystal; zero pins, and irq_rtc drives vector 114. */',
			'        signal shslv_rtc0_sel, shslv_rtc0_en : std_logic;',
			"        signal shslv_rd_rtc0    : std_logic := '0';",
			'        signal rtc0_sh_rdata    : std_logic_vector(31 downto 0);',
			'        signal rtc0_sh_en_n     : std_logic;',
		]

	def emitRtcInstance(self):
		'''RTC0 instance region (page-2 sub-slot 5, 0x6500): the plain raw-strobe active-low en shim and
		the RTC entity; nothing when RTC is absent. No en_q process and no placeholder ties.
		'''
		if not self.rtc:
			return []
		lines = [
			'',
			'    -- RTC0: 32.768 kHz always-on real-time clock, MUTEX-page sub-slot 5 @0x6500, zero pins; the 47-bit count, alarm compare and tick counter ride the UNGATED lfxt_in crystal so neither SYS_CLK_CR nor PWRCTRL can stop them, while clk takes mclk for the CDC, the W1C flags and irq_rtc (vector 114).',
			'    -- PLAIN raw active-low en strobe (the GPIO4/5 native-slave idiom), so NO falling_edge(EnMemPeriph) pre-latch and NO capture-clock en_q here.',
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
			'        /* PWM0 (buffered PWM generator: 2 channels, glitch-free double-buffered update, software fault trip, period-event tick), page-2 (MUTEX page) sub-slot 6 @0x6600.',
			'           Registered-read native slave with a PLAIN active-low one-cycle en shim: no falling_edge(EnMemPeriph) pre-latch and no capture-clock en_q, because it registers its read on rising ClkMem over data already in the bus domain.',
			'           The whole engine (prescaler/counter/compare/shadow-commit/sticky flags/IRQ) rides the free-running MCLK, so no LFXT and no generated/gated clocks; irq_fault drives vector 115, irq_evt vector 116, and zero INPUT pins are needed because pwm_out(0)/(1) alias onto the AF spread (P2.2/P2.3 AF2) through the pwm0_out/pwm1_out scalars below. */',
			'        signal shslv_pwm0_sel, shslv_pwm0_en : std_logic;',
			"        signal shslv_rd_pwm0    : std_logic := '0';",
			'        signal pwm0_sh_rdata    : std_logic_vector(31 downto 0);',
			'        signal pwm0_sh_en_n     : std_logic;',
			'        signal pwm0_pwm_out     : std_logic_vector(1 downto 0);',
			'        -- Output-only spread aliases: the scalar taps the AF-spread planes wire as pwm0_out/pwm1_out.',
			'        -- Push-pull outputs: dir = output, no pull.',
			'        signal pwm0_out, pwm0_dir, pwm0_ren : std_logic;',
			'        signal pwm1_out, pwm1_dir, pwm1_ren : std_logic;',
		]

	def emitPwmInstance(self):
		'''PWM0 instance region: the plain raw-strobe active-low en shim, the PWM entity and the two
		output-alias assignments into the AF spread. No en_q process, no input ties.
		'''
		if not self.pwm:
			return []
		lines = [
			'',
			'    -- PWM0: 2-channel buffered PWM generator, MUTEX-page sub-slot 6 @0x6600, zero input pins; counter and output stage ride the free-running MCLK, PER/DTY0/DTY1 writes are double-buffered and commit at the period boundary, FLTTRIG+FLTEN forces both outputs safe within one clock, irq_fault vector 115 and irq_evt vector 116.',
			'    -- PLAIN raw active-low en strobe (the GPIO4/5 native-slave idiom), so NO falling_edge(EnMemPeriph) pre-latch and NO capture-clock en_q here.',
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
			'    -- pwm_out(0)/(1) drive the AF-spread slots P2.2/P2.3 AF2, in place of the redundant T0CMP0/T0CMP1 spread copies.',
			'    -- Output-only push-pull: dir = output (like the timer compares, cmp_dir=1), no pull resistor (ren=0).',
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
			'        /* OW0 (1-Wire master: reset+presence, write/read bit + byte primitives off a programmable time base, standard + overdrive; ROM search + CRC-8 in firmware), page-2 (MUTEX page) sub-slot 7 @0x6700, a registered-read native slave with a PLAIN active-low one-cycle en shim (no falling_edge(EnMemPeriph) pre-latch, no capture-clock en_q).',
			'           The time base, slot FSM, DQ 2-FF synchronizer, sticky W1C flags, BUSY/PRES and the IRQ combiner all ride the free-running MCLK, so no LFXT, no generated/gated clocks, and NO clock on the DQ pad (DQ is PURE DATA, 2-FF synced); irq_ow drives vector 117.',
			'           One pad: DQ on P4.7/GPIO31 AF2 open-drain (rstREN=1), taking the redundant T0CMP1 spread slot; the AF2 plane drives the pad low from ow0_dq_dir (out fixed 0) and the relocation mux below taps ow0_dq_in from the pad. */',
			'        signal shslv_ow0_sel, shslv_ow0_en : std_logic;',
			"        signal shslv_rd_ow0     : std_logic := '0';",
			'        signal ow0_sh_rdata     : std_logic_vector(31 downto 0);',
			'        signal ow0_sh_en_n      : std_logic;',
			'        -- DQ pad scalars (open-drain): ow0_dq_out is the fixed-0 output, ow0_dq_dir drives DQ low (=1) or releases Hi-Z, ow0_dq_ren carries the pad register pull preference into the AF2 plane, and ow0_dq_in is the 2-FF-synchronized pad input.',
			'        signal ow0_dq_out, ow0_dq_dir, ow0_dq_ren : std_logic;',
			'        signal ow0_dq_in        : std_logic;',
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
			'    -- OW0: 1-Wire master, MUTEX-page sub-slot 7 @0x6700, standard + overdrive; the OW0DIV time base and slot FSM ride the free-running MCLK, OW_DQ_IN is 2-FF synchronized PURE DATA and never a clock, irq_ow drives vector 117, and the one open-drain DQ pad is P4.7/GPIO31 alt plane AF2.',
			'    -- PLAIN raw active-low en strobe (the GPIO4/5 native-slave idiom), so NO falling_edge(EnMemPeriph) pre-latch and NO capture-clock en_q here.',
			'    ow0_sh_en_n <= not shslv_ow0_en;',
			'    -- DQ pad tie-in (P4.7 AF2, io spread slot with a literal index, no pnum): the AF2 out/dir planes come from the GPIO3 spread block; the ren plane follows the pad register\'s own pull preference (PxREN, reset bit 7 = 1), and the input mux reads the pad ONLY when P4.7 selects AF2 (idle-high otherwise, so an unrouted DQ never fakes a presence pulse).',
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
			'            OW_DQ_IN    => ow0_dq_in,    -- routed from P4.7 AF2 (GPIO3)',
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
			'        /* DMA0 (multi-channel single-shot DMA controller: peripheral-paced or software-GO mem-to-mem transfers over the shared arbiter, CRC16-CDMA2000 ride-along), page-2 (MUTEX page) sub-slot 8 @0x6800, zero pins.',
			'           This is the SLAVE register-file fabric only: a registered-read native slave with a PLAIN active-low one-cycle en shim (no falling_edge(EnMemPeriph) pre-latch, no capture-clock en_q).',
			'           DMA0 is ALSO an arbiter MASTER (slice numHarts of arb_*); the fabric widening (extra arb_* slice, mp_arbiter/resv_unit/mutex_bank/irq_router generics, lrsc/lock ties, trigger taps) lives in the arb/instance emitters, and irq_dma0_done drives vector 118, irq_dma0_err vector 119. */',
			'        signal shslv_dma0_sel, shslv_dma0_en : std_logic;',
			"        signal shslv_rd_dma0    : std_logic := '0';",
			'        signal dma0_sh_rdata    : std_logic_vector(31 downto 0);',
			'        signal dma0_sh_en_n     : std_logic;',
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
			'    -- DMA0: multi-channel single-shot DMA, MUTEX-page sub-slot 8 @0x6800, zero pins; it is both an arbiter slave (register file on ClkMem) and the ' + np1 + 'th arbiter master, slicing into arb_*(' + ns + ') at boundary depth 0 on mclk, never grant-holding (lock tied \'0\', lrsc "00"); the three trigger inputs are the only true CDC and irq_done/irq_err drive vectors 118 and 119.',
			'    -- PLAIN raw active-low slave en strobe (the GPIO4/5 native-slave idiom), so NO falling_edge(EnMemPeriph) pre-latch and NO capture-clock en_q here.',
			'    dma0_sh_en_n <= not shslv_dma0_en;',
			'    dma0: entity work.DMA',
			'        generic map (NCH => ' + str(self.dmaChannels) + ', AW => SH_AW)',
			'        port map (',
			'            clk         => mclk,',
			'            resetn      => resetn,',
			'            -- slave register-file port (page-2 sub-slot 8 @0x6800)',
			'            ClkMem      => mclk,',
			'            EnMemPeriph => dma0_sh_en_n,',
			'            WEn         => sh_wen_n,',
			'            MABPart     => sh_addr(5 downto 0),',
			'            wdata       => sh_wdata,',
			'            rdata_out   => dma0_sh_rdata,',
			'            -- arbiter MASTER port: slice ' + ns + ' of arb_* (boundary depth 0)',
			'            m_req       => arb_req(' + ns + '),',
			'            m_we        => arb_we(' + we_hi + ' downto ' + we_lo + '),',
			'            m_addr      => arb_addr(' + np1 + '*SH_AW-1 downto ' + ns + '*SH_AW),',
			'            m_wdata     => arb_wdata(' + np1 + '*32-1 downto ' + ns + '*32),',
			'            m_gnt       => arb_gnt(' + ns + '),',
			'            m_done      => arb_done(' + ns + '),',
			'            m_rdata     => arb_rdata,',
			'            -- pacing triggers: the IE-gated irq_* levels',
			'            trig_uart0_rc  => irq_uart0_rc,',
			'            trig_qspi0_rxf => ' + qspiTap + ',',
			'            trig_nfc0_rxf  => ' + nfcTap + ',',
			'            irq_done    => irq_dma0_done,',
			'            irq_err     => irq_dma0_err);',
			'    -- The DMA never does LR/SC and never grant-locks, so lrsc/lock are tied here in fabric (not DMA ports) and arb_scfail(' + ns + ')/arb_resvvld(' + ns + ') are left ignored.',
			'    -- resv_unit N=nMasters still keys cur=' + ns + ' on a DMA plain write, killing matching reservations (cross-hart LR/SC stays sound across a DMA write).',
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
			'        /* I2CT0 (hardware-autonomous I2C TARGET: 7-bit address match + mask + general call, byte-at-a-time RX/TX with ready/empty status, hardware clock stretching, START/STOP/repeated-START/NACK framing flags, stuck-SCL watchdog), page-2 (MUTEX page) sub-slot 10 @0x6A00, a registered-read native slave with a PLAIN active-low one-cycle en shim (no falling_edge(EnMemPeriph) pre-latch, no capture-clock en_q).',
			'           The target FSM, SDA/SCL 2-FF synchronizers, edge and framing detectors, sticky W1C flags, BUSY/TM, watchdog and IRQ combiners all ride the free-running MCLK, so no LFXT, no generated/gated clocks, and NO clock on the SDA/SCL pads (PURE DATA, 2-FF synced); irq_i2ct0_ae drives vector 122, irq_i2ct0_data vector 123.',
			"           NO new pins: I2CT0 shares I2C0's SDA0/SCL0 pad planes, and SDA_IN/SCL_IN fan out from the existing sda0_in/scl0_in inputs. */",
			'        signal shslv_i2ct0_sel, shslv_i2ct0_en : std_logic;',
			"        signal shslv_rd_i2ct0   : std_logic := '0';",
			'        signal i2ct0_sh_rdata   : std_logic_vector(31 downto 0);',
			'        signal i2ct0_sh_en_n    : std_logic;',
			"        /* SDA/SCL open-drain DIR scalars, driven by the I2CT0 instance's SDA_DIR/SCL_DIR ('1' drives the line low, '0' releases Hi-Z).",
			"           The *_mrg scalars are the wired-AND merge consumed by the sda0/scl0 DIR plane aggregates (GPIO3 home + GPIO1/GPIO2 relocations), so either engine's drive-low wins: I2C0 (master) or I2CT0 (target ACK/data on SDA, clock stretch on SCL).",
			"           OUT planes stay tied '0' (open-drain); REN/pull policy stays I2C0's. */",
			'        signal i2ct0_sda_dir, i2ct0_scl_dir : std_logic;',
			'        signal sda0_dir_mrg,  scl0_dir_mrg  : std_logic;',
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
			"    -- I2CT0: hardware-autonomous I2C target, MUTEX-page sub-slot 10 @0x6A00; the whole target rides the free-running MCLK and SDA_IN/SCL_IN are 2-FF synchronized PURE DATA, unlike I2C0's SCL-pad-clocked FSM; no new pins, it shares I2C0's open-drain SDA0/SCL0 planes, and vectors 122 and 123 carry address/error and tx-ready/rx-full.",
			'    -- PLAIN raw active-low en strobe (the GPIO4/5 native-slave idiom), so NO falling_edge(EnMemPeriph) pre-latch and NO capture-clock en_q here.',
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
			'            SDA_IN      => sda0_in,     -- shared with I2C0 (pure fanout)',
			'            SDA_DIR     => i2ct0_sda_dir,',
			'            SCL_IN      => scl0_in,     -- shared with I2C0 (pure fanout)',
			'            SCL_DIR     => i2ct0_scl_dir);',
			'',
			"    -- Shared-pad wired-AND: the sda0/scl0 DIR planes (GPIO3 home + GPIO1/GPIO2 relocations) bind these merges, so the pad drives low when EITHER engine drives, I2C0's master engine or I2CT0's target engine (ACK/data on SDA, clock stretch on SCL).",
			'    -- This is what makes an I2C0-as-host loopback on the SAME pads legal.',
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
			' ' * 8 + '-- PINMUX Connections (' + self.pinmuxPadPrefix + '0-' + self.pinmuxPadPrefix + hi + '): spare digital pads, one register-selected function each out of that pad\'s menu',
			' ' * 8 + '-- I/DIR/REN, the GPIO pad convention and the one the pad ring binds (pmx_dir is the pad cell OEN terminal, high = DRIVE); every pad is high-Z with its pull off until software writes a PMXCFG nibble.',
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
			'        /* PINMUX (spare-pad pin multiplexer: one 4-bit select nibble per pad picks one entry of THAT PAD\'S function menu, 0 = disabled), IRQ-router page (page 3) top quarter @0x7C00-0x7FFF, a registered-read native slave with a PLAIN active-low one-cycle en shim (no falling_edge(EnMemPeriph) pre-latch, no capture-clock en_q).',
			'           The pad mux is COMBINATIONAL: a select write reaches the pads on the cycle that lands it. The only clocked logic in the block is the two-flop synchroniser behind the PMXIN pad readback, on the free-running mclk.',
			'           VECTORLESS: a pmx pad raises no pin interrupt. The GPIO menu entries mirror a port bit\'s OUTPUT, direction and resistor enable onto the pad while the port keeps reading its own DEDICATED pad, so no GPIO input is contended and PMXIN is how a pmx pad is observed.',
			'           The four slot vectors are flattened SLOT-MAJOR, slot j of pad i at bit j*' + str(n) + '+i, the packing GPIO uses for its alternate-function planes. */',
			'        signal shslv_pinmux0_sel, shslv_pinmux0_en : std_logic;',
			"        signal shslv_rd_pinmux0 : std_logic := '0';",
			'        signal pinmux0_sh_rdata : std_logic_vector(31 downto 0);',
			'        signal pinmux0_sh_en_n  : std_logic;',
			'        signal pmx_slot_out     : std_logic_vector(' + str(w - 1) + ' downto 0);',
			'        signal pmx_slot_oen     : std_logic_vector(' + str(w - 1) + ' downto 0);',
			'        signal pmx_slot_ren     : std_logic_vector(' + str(w - 1) + ' downto 0);',
			'        signal pmx_slot_in      : std_logic_vector(' + str(w - 1) + ' downto 0);',
			'        signal pmx_sel          : std_logic_vector(' + str(4 * n - 1) + ' downto 0);',
			'        -- The menu geometry and the per-slot policy, as PINMUX generics. One nibble per pad in MENU_LEN; the rest are slot-major bit per slot, MSB first.',
			'        constant PMX_MENU_LEN   : std_logic_vector(' + str(4 * n - 1) + ' downto 0) := "' + lenBits + '";',
			'        constant PMX_POL_INONLY : std_logic_vector(' + str(w - 1) + ' downto 0) := "' + self.pinmuxBits(w, inonly) + '";',
			'        constant PMX_POL_OD     : std_logic_vector(' + str(w - 1) + ' downto 0) := "' + self.pinmuxBits(w, od) + '";',
			'        constant PMX_POL_REN    : std_logic_vector(' + str(w - 1) + ' downto 0) := "' + self.pinmuxBits(w, pren) + '";',
			'        constant PMX_SLOT_IDLE  : std_logic_vector(' + str(w - 1) + ' downto 0) := "' + self.pinmuxBits(w, idle) + '";',
		]
		merges = self.pinmuxMergeNets()
		if merges:
			lines.append('        -- The input merge. Each peripheral pad-input net below keeps its own relocation mux, renamed to <net>_home, and is driven from that AND-ed or OR-ed with the pin mux\'s reduction: AND where the wire idles high (a UART receive line, a released open-drain bus), OR where it idles low, which is the same rule PMX_SLOT_IDLE states.')
			for net, spec, _taps in merges:
				if spec['width'] == 1:
					lines.append('        signal ' + (net + '_home').ljust(17) + ' : std_logic;')
					lines.append('        signal ' + ('pmx_' + net).ljust(17) + ' : std_logic;')
				else:
					rng = ' : std_logic_vector(' + str(spec['width'] - 1) + ' downto 0);'
					lines.append('        signal ' + (net + '_home').ljust(17) + rng)
					lines.append('        signal ' + ('pmx_' + net).ljust(17) + rng)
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
			'    -- PINMUX: spare-pad pin multiplexer, IRQ-router page top quarter @0x7C00, ' + str(n) + ' pads with a menu of at most ' + str(mm) + ' functions each (platform/common/config/pinmux.json). Every pad is high-Z with its pull off until software writes a PMXCFG nibble, and a code past a pad\'s own menu length is refused, so a pad can never be pointed at a function it does not carry.',
			'    -- PLAIN raw active-low en strobe (the GPIO4/5 native-slave idiom), so NO falling_edge(EnMemPeriph) pre-latch and NO capture-clock en_q here.',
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
					lines.append('    ' + entry.ljust(44) + '-- ' + self.pinmuxPadPrefix
						+ str(pad) + ' code ' + str(slot + 1) + ': ' + name)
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
			'            pmx_oen_out => pmx_dir,   -- the pad cell OEN terminal, spelled dir at the entity like every other pad group',
			'            pmx_ren_out => pmx_ren,',
			'            slot_out_in => pmx_slot_out,',
			'            slot_oen_in => pmx_slot_oen,',
			'            slot_ren_in => pmx_slot_ren,',
			'            slot_in_out => pmx_slot_in,',
			'            PMXSEL_out  => pmx_sel);',
		])
		merges = self.pinmuxMergeNets()
		if merges:
			lines.append('    -- The input path back to the peripherals. pmx_slot_in carries the pad level on the SELECTED slot and the slot\'s idle level everywhere else, so reducing the slots of one function over every pad whose menu lists it yields that function\'s view of the pin mux: AND for a wire that idles high, OR for one that idles low. Each peripheral\'s own relocation mux survives as <net>_home.')
			for net, spec, taps in merges:
				op = ' and ' if spec['idle'] == '1' else ' or '
				if spec['width'] == 1:
					terms = ['pmx_slot_in(%d)' % self.pinmuxSlotBit(sl, pd) for sl, pd, _ in taps]
					lines.append('    pmx_' + net + ' <= ' + op.join(terms) + ';')
					lines.append('    ' + net + ' <= ' + net + '_home ' + op.strip()
						+ ' pmx_' + net + ';')
				else:
					for bit in range(spec['width']):
						terms = ['pmx_slot_in(%d)' % self.pinmuxSlotBit(sl, pd)
							for sl, pd, ib in taps if ib == bit]
						if terms:
							lines.append('    pmx_%s(%d) <= %s;' % (net, bit, op.join(terms)))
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
			'        /* TRNG0 (ring-oscillator entropy source + harvest engine: NRO free-running rings 2-FF synchronized into MCLK, decimated and direct-packed into 32-bit words behind a read-CONSUMES data register, with a repetition-count health test that auto-halts harvesting on alarm), page-2 (MUTEX page) sub-slot 9 @0x6900, a registered-read native slave with a PLAIN active-low one-cycle en shim (no falling_edge(EnMemPeriph) pre-latch, no capture-clock en_q).',
			'           The RO 2-FF sync, decimator, 32-bit assembler, repetition-count health test, sticky ALMF and the IRQ combiner all ride the free-running MCLK, so no LFXT and no generated/gated clocks; irq_trng drives vector 121.',
			'           ZERO pins: the entropy source is the SIBLING u_ro TrngRoEnsemble instance, wired through the four ro_* fan-out scalars below, never a pad group. */',
			'        signal shslv_trng0_sel, shslv_trng0_en : std_logic;',
			"        signal shslv_rd_trng0   : std_logic := '0';",
			'        signal trng0_sh_rdata   : std_logic_vector(31 downto 0);',
			'        signal trng0_sh_en_n    : std_logic;',
			'        -- Entropy-source fan-out to u_ro: ro_enable/ro_sel/ro_sclk are trng0 OUTPUTS (ro_sclk = mclk, for the sim architecture only); ro_raw is the XOR-ensembled jitter bit u_ro drives back INTO trng0, 2-FF synchronized inside TRNG before any use and never a clock.',
			'        signal trng0_ro_enable  : std_logic;',
			'        signal trng0_ro_sel     : std_logic_vector(3 downto 0);',
			'        signal trng0_ro_sclk    : std_logic;',
			'        signal trng0_ro_raw     : std_logic;',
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
			'    -- TRNG0: ring-oscillator entropy source + harvest engine, MUTEX-page sub-slot 9 @0x6900, both instances sharing the NRO generic (' + nro + '); the harvest engine rides the free-running MCLK, TRNG0DR is the ONE read-CONSUMES register in this library, irq_trng drives vector 121, and there are zero pins (the source is the sibling u_ro instance).',
			'    -- PLAIN raw active-low en strobe (the GPIO4/5 native-slave idiom), so NO falling_edge(EnMemPeriph) pre-latch and NO capture-clock en_q here.',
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
			'    -- The sibling entropy-source instance, bound to the sim (behavioral) or rtl (genus/gate) architecture by cell-list discipline: the two architectures\' files must never co-list.',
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
			'        /* EVFAB0 (event/trigger fabric, PPI-style crossbar: 8 channels routing 16 hardware EVENTS to 10 hardware TASKS as REGISTERED one-mclk pulses, 1 mclk of in-fabric latency), page-2 (MUTEX page) sub-slot 11 @0x6B00, a registered-read native slave with a PLAIN active-low one-cycle en shim (no falling_edge(EnMemPeriph) pre-latch, no capture-clock en_q).',
			'           The WHOLE fabric (event front-end, GPIO0 edge path, crossbar, output register, sticky flags and the action path) rides the FREE-RUNNING mclk in the always-on domain: WFI keeps it alive, field-power mode only slows it, PWRCTRL never gates it, so chains keep firing with every hart asleep.',
			'           VECTORLESS: irq_evfab is a constant \'0\' inside the block and is left OPEN here, so no irq net and no vector is spent. */',
			'        signal shslv_evfab0_sel, shslv_evfab0_en : std_logic;',
			"        signal shslv_rd_evfab0  : std_logic := '0';",
			'        signal evfab0_sh_rdata  : std_logic_vector(31 downto 0);',
			'        signal evfab0_sh_en_n   : std_logic;',
			'        -- Crossbar wiring: ev_in index = the FROZEN EVSEL id, task index = the FROZEN TASKSEL id; the numbering is an ABI and is never renumbered.',
			"        -- Every bit whose producer/consumer block is absent from this configuration is tied '0' in the instance region below, never left open; the per-tap nets exist only when their block does.",
			'        signal evfab0_ev_in     : std_logic_vector(15 downto 0);',
			'        signal evfab0_gpio0_evin : std_logic_vector(7 downto 0);',
			'        signal evfab0_task_busy : std_logic_vector(9 downto 0);',
			'        signal evfab0_task_pulse : std_logic_vector(9 downto 0);',
		]
		# Producer tap nets in EVSEL order, only for present blocks. The DMA's are vectors: the
		# block exports a 4-wide evt_done and ch_busy and takes a 4-wide task_go.
		if self.rtc:
			lines.append('        signal evfab0_rtc0_tick, evfab0_rtc0_alarm : std_logic;      -- EV0/EV1')
		if self.pwm:
			lines.append('        signal evfab0_pwm0_period, evfab0_pwm0_fault : std_logic;    -- EV2/EV3')
		lines.append('        signal evfab0_tim0_cmp0, evfab0_tim0_ovf : std_logic;        -- EV4/EV5 (toggles)')
		if self.timer1:
			lines.append('        signal evfab0_tim1_cmp0 : std_logic;                         -- EV6 (toggle)')
		lines.append('        signal evfab0_uart0_rx  : std_logic;                         -- EV7')
		if self.nfc:
			lines.append('        signal evfab0_nfc0_field, evfab0_nfc0_rxframe : std_logic;   -- EV8/EV9 (toggles)')
		if self.dma:
			lines.append('        signal evfab0_dma0_evt_done : std_logic_vector(3 downto 0);  -- EV10/EV11 = bits 0/1')
			lines.append('        signal evfab0_dma0_evt_err  : std_logic;                     -- EV12')
			lines.append('        signal evfab0_dma0_ch_busy  : std_logic_vector(3 downto 0);  -- task_busy(0)/(1)')
			lines.append('        signal evfab0_dma0_task_go  : std_logic_vector(3 downto 0);  -- T0/T1 = bits 0/1')
		if self.trng:
			lines.append('        signal evfab0_trng0_drdy : std_logic;                        -- EV13 (level)')
		if self.i2ctarget:
			lines.append('        signal evfab0_i2ct0_amf : std_logic;                         -- EV14')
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
			'    -- EVFAB0: event/trigger fabric, MUTEX-page sub-slot 11 @0x6B00; a PPI-style crossbar of 8 {EVSEL, TASKSEL} channels turns one of 16 events into a one-mclk pulse on one of 10 tasks with every hart in WFI, is never a bus master, owns all the CDC for its taps, and is VECTORLESS, so irq_evfab is constant \'0\' and left open.',
			'    -- PLAIN raw active-low en strobe (the GPIO4/5 native-slave idiom), so NO falling_edge(EnMemPeriph) pre-latch and NO capture-clock en_q here.',
			'    evfab0_sh_en_n <= not shslv_evfab0_en;',
			'    -- TIE-OFF LEDGER (ev_in): index = the frozen EVSEL id.',
			"    -- Producers this configuration does not build are tied '0' here, never left open.",
		]
		for (evId, net, present, note) in self.evfabEvRows():
			idx = 'evfab0_ev_in(' + str(evId) + ')'
			if evId == self.EVFAB_GPIO_EV:
				src = "'0'"
			elif present:
				src = net
			else:
				src = "'0'"
				note = note + ', block absent'
			lines.append('    ' + idx.ljust(21) + '<= ' + (src + ';').ljust(28)
				+ '-- EV' + str(evId) + ' ' + note)
		lines.append('    -- GPIO0 masked-edge path: the RAW pre-mask edge-select vector (prt1_in xor P1IES, GPIO.vhd), so PxIE is NEVER consulted, and the fabric does the per-bit 2-FF sync, rising edge and EVGPIOMASK AND-before-OR (the AND absorbs an X from an unbonded pad) to serve EV15 from the gpio0_evin the instance below drives.')
		lines.append('    -- TIE-OFF LEDGER (task_busy): index = the frozen TASKSEL id.')
		lines.append('    -- A busy level only feeds OVR; it can never gate, delay or suppress a task pulse.')
		if self.dma:
			lines.append('    evfab0_task_busy(0)  <= evfab0_dma0_ch_busy(0);   -- T0 DMA0 ch0 GO')
			lines.append('    evfab0_task_busy(1)  <= evfab0_dma0_ch_busy(1);   -- T1 DMA0 ch1 GO')
		else:
			lines.append("    evfab0_task_busy(0)  <= '0';                      -- T0 DMA0 ch0 GO, block absent")
			lines.append("    evfab0_task_busy(1)  <= '0';                      -- T1 DMA0 ch1 GO, block absent")
		lines.append("    evfab0_task_busy(5 downto 2) <= (others => '0');  -- T2/T3 TIMER0, T4 PWM0, T5 PWRCTRL:")
		lines.append('                                                     -- no busy line exists (idempotent tasks)')
		if self.npu:
			lines.append('    evfab0_task_busy(6)  <= npu0_active;              -- T6 NPU0 THINK (the EXISTING NpuActive)')
		else:
			lines.append("    evfab0_task_busy(6)  <= '0';                      -- T6 NPU0 THINK, block absent")
		lines.append("    evfab0_task_busy(9 downto 7) <= (others => '0');  -- T7/T8 GPIO0 set/clr (idempotent),")
		lines.append('                                                     -- T9 reserved (unconnected)')
		if self.dma:
			lines.append("    -- T0/T1 fan-out: the DMA takes a 4-wide task_go; only channels 0/1 are fabric-driven, channels 2/3 are tied '0' (reserved TASKSEL codes).")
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
				'            -- EVFAB taps: the pre-mask pad-edge export (EV15 front-end) and the two output tasks, acting on the pins selected by P1TASK (T7/T8).',
				'            evt_edge_raw    => evfab0_gpio0_evin,',
				'            task_outset     => evfab0_task_pulse(7),',
				'            task_outclr     => evfab0_task_pulse(8),',
			],
			'uart0': [
				'            -- EVFAB tap: the RCIF SET condition, pre-mask (EV7)',
				'            evt_rx       => evfab0_uart0_rx,',
			],
			'timer0': [
				'            -- EVFAB taps: producer toggles EV4/EV5 (timer_clock domain, the fabric does the 2-FF + XOR) and the START/STOP tasks (T2/T3).',
				'            evt_compare0 => evfab0_tim0_cmp0,',
				'            evt_overflow => evfab0_tim0_ovf,',
				'            task_start   => evfab0_task_pulse(2),',
				'            task_stop    => evfab0_task_pulse(3),',
			],
			# side-template instances
			'timer1': [
				'            -- EVFAB tap: TIMER1 contributes EV6 only (compare0); its overflow toggle is a reserved event and stays unconnected.',
				'            evt_compare0 => evfab0_tim1_cmp0,',
			],
			'npu0': [
				'            -- EVFAB task (T6): one-mclk THINK launch, ORed with the NPUCR bit-16 write path.',
				'            -- The fabric\'s task_busy(6) tap is NpuActive above.',
				'            task_think      => evfab0_task_pulse(6),',
			],
			# instances emitted by this module, inserted through evfabInsertTaps
			'rtc0': [
				'            -- EVFAB taps: the synchronized alarm/tick event edges (EV1/EV0), taken from the flags\' SET conditions, pre-IE.',
				'            evt_alarm   => evfab0_rtc0_alarm,',
				'            evt_tick    => evfab0_rtc0_tick,',
			],
			'pwm0': [
				'            -- EVFAB taps: period boundary + fault SET condition (EV2/EV3), and the fault-trip task (T4, still FLTEN-gated inside the block).',
				'            evt_period  => evfab0_pwm0_period,',
				'            evt_fault   => evfab0_pwm0_fault,',
				'            task_flttrig => evfab0_task_pulse(4),',
			],
			'nfc0': [
				'            -- EVFAB taps: field-detect / rx-frame TOGGLES (EV8/EV9).',
				'            -- NFC0 runs on smclk, so these are toggle exports and the fabric owns the CDC.',
				'            evt_field    => evfab0_nfc0_field,',
				'            evt_rxframe  => evfab0_nfc0_rxframe,',
			],
			'dma0': [
				'            -- EVFAB taps: the channel GO tasks (T0/T1 in bits 0/1, channels 2/3 tied \'0\'), the done/err event pulses (EV10/EV11/EV12) and the per-channel busy levels the fabric samples for OVR.',
				'            task_go     => evfab0_dma0_task_go,',
				'            evt_done    => evfab0_dma0_evt_done,',
				'            evt_err     => evfab0_dma0_evt_err,',
				'            ch_busy     => evfab0_dma0_ch_busy,',
			],
			'trng0': [
				'            -- EVFAB tap: the true data-ready LEVEL (EV13, L-mode input)',
				'            evt_drdy    => evfab0_trng0_drdy,',
			],
			'i2ct0': [
				'            -- EVFAB tap: the address-match SET condition (EV14)',
				'            evt_amf     => evfab0_i2ct0_amf,',
			],
			'pwr0': [
				'            -- EVFAB task (T5): one-mclk tile-wake pulse.',
				'            -- Policy stays in PWRCTRL (the pulse clears gate_req under PWRWAKE\'s mask); the boot-gate release is deliberately NOT a task.',
				'            task_wake    => evfab0_task_pulse(5),',
			],
		}
		if instKey not in taps:
			raise Exception('MCU.vhd emitter: no EVFAB tap group for instance "' + instKey + '"')
		return taps[instKey]

	def emitEvfabCompPorts(self, comp):
		'''The matching tap port declarations for the three component declarations the fixed template
		still uses. Every added line ends in ';' and is inserted after an existing port that already
		does, so the list's last declaration is never touched.
		'''
		if not self.eventFabric:
			return []
		ports = {
			'gpio': [
				'            -- EVFAB taps: the PRE-MASK pad-edge export that feeds the fabric\'s GPIO0 front end, and the two PxTASK-selected output tasks.',
				'            -- Only GPIO0 wires them; every other port leaves them open.',
				'            evt_edge_raw    : out std_logic_vector(num_pins - 1 downto 0);',
				"            task_outset     : in  std_logic := '0';",
				"            task_outclr     : in  std_logic := '0';",
			],
			'uart': [
				'            -- EVFAB tap: the RCIF SET condition, pre-mask (EV7)',
				'            evt_rx      : out std_logic;',
			],
			'timer': [
				'            -- EVFAB taps: the producer TOGGLES (timer_clock domain; the fabric does the 2-FF + XOR) and the START/STOP tasks.',
				'            evt_compare0 : out std_logic;',
				'            evt_overflow : out std_logic;',
				"            task_start   : in  std_logic := '0';",
				"            task_stop    : in  std_logic := '0';",
			],
		}
		if comp not in ports:
			raise Exception('MCU.vhd emitter: no EVFAB component-port group for "' + comp + '"')
		return ports[comp]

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
		sub = gi - 1
		base = 0x6000 + sub * 0x100
		if gi == 4:
			af1desc = 'QSPI0 (P5.0-5) + I3C0 (P5.6/7)'
			vecrange = '98-105'
		else:
			af1desc = 'NFC0 digital-AFE (P6.0-5)'
			vecrange = '106-113'
		lines = [
			'        -- GPIO%d (port %d), MUTEX-page sub-slot %d @0x%04X: registered-read native slave with its own active-low en shim, per-pin IRQs on vectors %s.' % (gi, port, sub, base, vecrange),
			'        -- AF0 = plain GPIO on every pin; AF1 carries the %s pin functions when present, Hi-Z otherwise.' % af1desc,
			'        signal shslv_gpio%d_sel, shslv_gpio%d_en : std_logic;' % (gi, gi),
			"        signal shslv_rd_gpio%d   : std_logic := '0';" % gi,
			'        signal gpio%d_sh_rdata   : std_logic_vector(31 downto 0);' % gi,
			'        signal gpio%d_sh_en_n    : std_logic;' % gi,
			'        signal p%d_out, p%d_dir, p%d_ren : std_logic_vector(7 downto 0);' % (port, port, port),
			'        signal p%d_afs           : std_logic_vector(23 downto 0);' % port,
			'        signal afunc%d_out, afunc%d_dir, afunc%d_ren : std_logic_vector(7 downto 0);' % (port, port, port),
			'        signal afunc%d_af1_out, afunc%d_af1_dir, afunc%d_af1_ren : std_logic_vector(7 downto 0);' % (port, port, port),
			'        signal afunc%d_all_out   : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);' % port,
			'        signal afunc%d_all_dir   : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);' % port,
			'        signal afunc%d_all_ren   : std_logic_vector(GPIO_NUM_AFS * 8 - 1 downto 0);' % port,
		]
		if port == 5 and self.i3c:
			lines.append('        -- I3C0 SDA/SCL pad inputs, routed by GPIO4 from P5.6/7.')
			lines.append('        signal i3c0_sda_in, i3c0_scl_in : std_logic;')
		if port == 6 and self.nfc:
			lines.append('        -- NFC0 off-die AFE inputs, routed by GPIO5 from P6.0-2.')
			lines.append('        signal nfc0_rf_clk, nfc0_rf_rx, nfc0_field_detect : std_logic;')
		return lines

	def emitGpioBusInstance(self, port, af1Lines, muxLines):
		'''Common tail: AF-plane flatten + the GPIO component instance + shim.'''
		gi = port - 1
		flat = lambda sfx: ('    afunc%d_all_%s <= ' % (port, sfx)
			+ ' & '.join(['afunc_none'] * 6 + ['afunc%d_af1_%s' % (port, sfx), 'afunc%d_%s' % (port, sfx)]) + ';')
		lines = []
		lines.append('    gpio%d_sh_en_n <= not shslv_gpio%d_en;' % (gi, gi))
		lines.append('    -- AF0 plane = plain-GPIO passthrough (AF0 == GPIO for every pin)')
		lines.append('    afunc%d_out <= p%d_out;' % (port, port))
		lines.append('    afunc%d_dir <= p%d_dir;' % (port, port))
		lines.append('    afunc%d_ren <= p%d_ren;' % (port, port))
		lines += af1Lines
		lines.append('    -- Flatten the 8 AF planes (AF7..AF2 unused = afunc_none, then AF1, AF0)')
		lines.append(flat('out'))
		lines.append(flat('dir'))
		lines.append(flat('ren'))
		lines += muxLines
		lines.append('    gpio%d: GPIO' % gi)
		lines.append('        generic map (')
		lines.append('            num_pins        => 8,')
		# NUM_AFS was MemoryMap.GPIO_NUM_AFS read from inside GPIO.vhd; it is a generic now so that
		# entity can drop the memory-map clause. MCU.vhd `use`s the memory map anyway, so the
		# constant is passed from here.
		lines.append('            NUM_AFS         => GPIO_NUM_AFS,')
		lines.append('            PadOUTPosLogic  => ' + PAD_POL_OUT + ',   -- the pad I terminal, from MemoryMap')
		lines.append('            PadDIRPosLogic  => ' + PAD_POL_OEN + ',  -- the pad OEN terminal (active low), from MemoryMap')
		lines.append('            PadRENPosLogic  => ' + PAD_POL_REN + ',  -- the pad REN terminal (active low), from MemoryMap')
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
			af1.append('    -- AF1 output/dir plane: QSPI0 on P5.0-5, I3C0 (open-drain) on P5.6/7')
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
				mux.append('    -- QSPI0 IO input muxes: read the P5.2-5 pad when that pin selects AF1')
				for k in range(4):
					pin = 2 + k
					mux.append('    qspi_io_in(%d) <= prt5_in(%d) when p5_afs((3 * %d) + 2 downto 3 * %d) = "001" else \'0\';' % (k, pin, pin, pin))
			if self.i3c:
				mux.append('    -- I3C0 SDA/SCL input muxes (P5.6/7); idle-high when not in AF1 mode')
				mux.append('    i3c0_sda_in <= prt5_in(6) when p5_afs((3 * 6) + 2 downto 3 * 6) = "001" else \'1\';')
				mux.append('    i3c0_scl_in <= prt5_in(7) when p5_afs((3 * 7) + 2 downto 3 * 7) = "001" else \'1\';')
		else:
			af1.append('    -- AF1 plane unused in this configuration (QSPI0/I3C0 absent): Hi-Z.')
			af1.append('    afunc5_af1_out <= afunc_none;')
			af1.append('    afunc5_af1_dir <= afunc_none;')
			af1.append('    afunc5_af1_ren <= afunc_none;')
		head = [
			'',
			'    -- GPIO4: general-purpose I/O port 5, MUTEX-page sub-slot 3 @0x6300, per-pin IRQs on vectors 98-105; AF0 = plain GPIO, AF1 = QSPI0/I3C0 pin functions (Hi-Z when absent).',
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
			af1.append('    -- AF1 plane: NFC0 outputs on P6.3-5 (txmod/tx_en/afe_en); P6.0-2 are inputs (rf_clk/rf_rx/field_detect), so their AF1 out/dir stay 0 (input).')
			af1.append('    afunc6_af1_out <= (')
			for b in range(7, -1, -1):
				af1.append('        %d => %s%s' % (b, outMap[b], '' if b == 0 else ','))
			af1.append('    );')
			af1.append('    afunc6_af1_dir <= (')
			for b in range(7, -1, -1):
				af1.append('        %d => %s%s' % (b, dirMap[b], '' if b == 0 else ','))
			af1.append('    );')
			af1.append('    afunc6_af1_ren <= p6_ren;')
			mux.append('    -- NFC0 off-die AFE input muxes: read the P6.0-2 pads when in AF1 mode')
			mux.append('    nfc0_rf_clk       <= prt6_in(0) when p6_afs((3 * 0) + 2 downto 3 * 0) = "001" else \'0\';')
			mux.append('    nfc0_rf_rx        <= prt6_in(1) when p6_afs((3 * 1) + 2 downto 3 * 1) = "001" else \'1\';')
			mux.append('    nfc0_field_detect <= prt6_in(2) when p6_afs((3 * 2) + 2 downto 3 * 2) = "001" else \'0\';')
		else:
			af1.append('    -- AF1 plane unused in this configuration (NFC0 absent): Hi-Z.')
			af1.append('    afunc6_af1_out <= afunc_none;')
			af1.append('    afunc6_af1_dir <= afunc_none;')
			af1.append('    afunc6_af1_ren <= afunc_none;')
		head = [
			'',
			'    -- GPIO5: general-purpose I/O port 6, MUTEX-page sub-slot 4 @0x6400, per-pin IRQs on vectors 106-113; AF0 = plain GPIO, AF1 = NFC0 digital-AFE pins (Hi-Z when absent).',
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
			'        signal irq_comb         : std_logic_vector(' + w + ' downto 0);',
			'        signal irq_deglitch     : std_logic_vector(NUM_IRQ_SRCS -1 downto 0);',
			'        signal gf_out           : std_logic_vector(' + w + ' downto 0);',
		]

	def emitIrqGfInstances(self):
		'''The 32-bit GlitchFilter instances, one per 32 sources, plus the irq_deglitch slice.
		Geometry-driven rather than three fixed instances, so a four-instance chip elaborates; at
		gfCount = 3 it is byte-identical.
		'''
		lines = ['    -- Glitch Filter for IRQ signals']
		for i in range(self.gfCount()):
			hi = str(32 * i + 31)
			lo = str(32 * i)
			lines.append('    irq_gf' + str(i) + ' : entity work.GlitchFilter')
			lines.append('        port map')
			lines.append('        (')
			lines.append('            IrqGlitchy\t\t=> irq_comb(' + hi + ' downto ' + lo + '),')
			lines.append('            IrqDeglitched\t=> gf_out(' + hi + ' downto ' + lo + ')')
			lines.append('\t);')
		lines.append('    irq_deglitch <= gf_out(NUM_IRQ_SRCS-1 downto 0);')
		return lines

	def emitPolarityShims(self):
		ind = ' ' * 4
		lines = []
		# The capture-clock strobe re-register, emitted first so every group below can reference
		# its _q signal.
		capture = [n for (c, ns, p) in self.shimGroups for n in ns if n in CAPTURE_CLOCK]
		if capture:
			lines += [
				ind + '-- SPI/UART/TIMER/I2C (and QSPI when configured) take a FALLING-MCLK re-registered select strobe, not the raw combinational decode. The arbiter clears s_en on the same rising mclk edge at which the slave samples EnMemPeriph, so the raw strobe deasserts in the same delta as the edge that consumes it, and the combinational decode also glitches in the skew window just after that edge.',
				ind + '-- Re-registering on the falling edge moves both the assertion and the deassertion half a cycle away from every rising-edge sampler. Removing it cost the whole topology-B zero-delay gate regression (Z4, out.z4bx_20260915); with real cell delays the same netlist passes either way.',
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
		for gi, (comment, names, pad) in enumerate(self.shimGroups):
			for c in comment:
				lines.append(ind + c)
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

	def hartsWord(self):
		'''Count prose for "identical on all <N> tiles".'''
		return _HARTS_WORD.get(self.nHarts(), str(self.nHarts()))

	def allHartsPhrase(self, spelled=True):
		'''The subject of "... shared by <this>": "all four harts" at N >= 2, "the one hart" at N = 1.
		`spelled` picks the count word the call site used, since the golden master spells it in two
		places and prints the digit in two.
		'''
		if self.nHarts() == 1:
			return 'the one hart'
		return 'all ' + (self.hartsWord() if spelled else str(self.nHarts())) + ' harts'

	def sigDecl(self, name, rest):
		'''Architecture signal declaration at the golden master's name pad.'''
		return ' ' * 8 + 'signal ' + name.ljust(max(17, len(name) + 1)) + ': ' + rest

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
		'''The pass/fail observation ports: hart 0's plain `a0`, then one a0_h per tile hart. Hart 0's
		port is emitted here rather than from the template because its trailing separator is not a
		property of the port: at N = 1 with debug off, `a0` is the entity's last port.
		'''
		n = self.nHarts()
		# When the DMI ports follow, under debug.enable, the last port emitted here is no longer
		# the last port in the entity and needs its separator. An overlay's port group is emitted
		# after the JTAG group, last in the entity, so when there is one the groups before it keep
		# their separators.
		last = ';' if (self.debug or self.overlay.call('mcuEntityTail', default=False, emitter=self)) else ''
		lines = [' ' * 8 + '-- Testing Purposes Only',
			' ' * 8 + 'a0  : out std_logic_vector(31 downto 0)' + (';' if n > 1 else last)]
		if n == 1:
			return lines
		lines.append('')
		lines.append(' ' * 8 + '-- Per-hart pass/fail observation (a0 of the ' + str(n - 1) + ' private-memory harts)')
		for h in range(1, n):
			lines.append(' ' * 8 + 'a0_' + str(h) + ' : out std_logic_vector(31 downto 0)' + (';' if h != n - 1 else last))
		return lines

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
		lines.append(self.sigDecl('arb_resvvld', 'std_logic_vector(' + Mm1 + ' downto 0);  -- Zawrs: per-master reservation-valid level'))
		lines.append(self.sigDecl('sh_we_raw', 'std_logic_vector(3 downto 0);  -- arbiter s_we, pre resv gating'))
		if n == 1:
			# Single hart: there is no tile range to name, and naming it anyway produces "masters 1-0".
			masterComment = (' ' * 8 + '-- arbiter master buses (master 0 = hart 0, the only hart; '
				'no tile masters')
		elif self.orch:
			# Master 0 is the orchestrator, an orch_tile rather than a hart_tile, and every other
			# master slice is an ordinary corner tile. The slice layout is unchanged, which is the
			# point of numbering the orchestrator 0 rather than N-1.
			masterComment = (' ' * 8 + '-- arbiter master buses (master 0 = the orchestrator hart; masters 1-'
				+ nm1 + ' = hart tiles')
		else:
			masterComment = ' ' * 8 + '-- arbiter master buses (master 0 = hart 0; masters 1-' + nm1 + ' = hart tiles'
		if self.dma:
			masterComment += '; master ' + str(n) + ' = DMA0 engine'
		if self.debug:
			masterComment += '; master ' + str(self.dmMasterIndex()) + ' = dm0 Debug Module'
		masterComment += ').'
		lines.append(masterComment)
		lines.append(' ' * 8 + '-- we = 4 active-high byte-lane strobes per master.')
		lines.append(' ' * 8 + 'signal arb_req, arb_gnt, arb_done : std_logic_vector(' + Mm1 + ' downto 0);')
		lines.append(' ' * 8 + "-- Per-master grant-lock (the cores' amo_lock) pins the arbiter to a master across its AMO read+write transaction pair, which is what makes cross-hart AMOs atomic.")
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
			self.sigDecl('wdt_irq_routed', 'std_logic;   -- irq_router: source 0 enabled in some row'),
			self.sigDecl('wdt_irq_complete', 'std_logic;   -- irq_router: COMPLETE(0) pulse (WDT EOI)')]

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
		lines.append('            -- Microarchitecture')
		lines.append('            ENABLE_IF_AHEAD   => CORE_ENABLE_IF_AHEAD,')
		lines.append('            -- Privileged-architecture features')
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
		if self.orch:
			lines.append('    -- Orchestrator hart (hart 0): the boot master and management hart, the SAME tile logic as harts 1-' + nm1 + ' (see hart_tile.vhd) but soft in the centre band, so it arrives through the orch_tile wrapper; the tile netlist and the orchestrator netlist must share no module name, or the assembly strip step deletes this subtree and gate sim sees two definitions of one module. Its specials are pure wiring: sleep and the flash/XIP ports to SPI0, tcm_pgen to pgen_mem(1), trap_flag to the GPIO0 trap pin, a0 to the tb pass/fail gate, arbiter slice 0 direct with no isolation clamps.')
		elif self.nHarts() == 1:
			# There are no harts 1..N-1 to be the same as: hart 0 is the chip's only hart and this is
			# the only hart_tile instance in the design.
			lines.append('    -- Hart 0 is the chip\'s ONLY hart and an ordinary hart_tile (see hart_tile.vhd). Its specials are pure wiring: sleep and the flash/XIP ports to SPI0, tcm_pgen to pgen_mem(1), trap_flag to the GPIO0 trap pin, a0 to the tb pass/fail gate, arbiter slice 0 direct with no isolation clamps.')
		else:
			lines.append('    -- Hart 0 is the SAME hart_tile as harts 1-' + nm1 + ' (see hart_tile.vhd). Its specials are pure wiring: sleep and the flash/XIP ports to SPI0, tcm_pgen to pgen_mem(1), trap_flag to the GPIO0 trap pin, a0 to the tb pass/fail gate, arbiter slice 0 direct with no isolation clamps.')
		lines.append('    hart0: entity work.' + ent)
		lines.append('        generic map (')
		lines.append('            PC_RST_VAL     => x"00000000",')
		lines.append('            SH_AW          => SH_AW,')
		lines.append('            -- Core ISA features (config-driven, work.MemoryMap; MUST be identical on ' + ('this one tile' if self.nHarts() == 1 else 'all ' + self.hartsWord() + ' tiles') + ', one hardened netlist)')
		lines.extend(self.coreGenericLines())
		lines.append('        )')
		lines.append('        port map (')
		lines.append('            clk       => mclk,')
		lines.append('            -- The PGOOD boot gate folds into hart 0 too (hart0_rstn = resetn and pgood_rstn; stuck at resetn when the gate is unarmed or tied, see the tile_rstn fold)')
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
		lines.append('            -- Hart 0 is ALWAYS-ON, so its domain controls are strapped inactive; strap them explicitly rather than leaving them to entity defaults')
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
		'''The eight DMI ports on the MCU entity, emitted only when debug.enable, so the OFF build's
		MCU.vhd carries no trace of the debug module. The shape is frozen and the JTAG DTM inherits
		it. Every input carries a VHDL default, so existing instantiations stay legal unedited.
		'''
		if not self.debug:
			return []
		return [
			'',
			' ' * 8 + '/* DEBUG MODULE INTERFACE: abits=7, data=32, op: request 01=read 10=write, response 00=success 10=failed, which is the DTM 41-bit DR arithmetic (2+32+7).',
			' ' * 8 + '   One request in flight, and the handshake is ACK-STYLE: dmi_req_ready idles LOW and pulses for one cycle in response to a presented request, one accept per request, and exactly one rsp_valid follows each accepted request.',
			' ' * 8 + '   THERE IS NO "busy" RESPONSE OP: the DM has exactly two op constants (00 ok, 10 failed), busy is DTM-LOCAL state, and the 41-bit dmi DR captures literal 3 while a transaction is in flight. */',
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
		'''The five JTAG pins on the MCU entity, same knob and same defaulting trick as emitDmiPorts.
		This is the last entity port group, so it carries the no-trailing-';' responsibility.
		trstn defaults '0', holding the TAP in reset, which makes the DTM inert in every bench.
		'''
		if not self.debug:
			return []
		return [
			'',
			' ' * 8 + '/* JTAG DEBUG TRANSPORT: IEEE 1149.1 pins for the dtm0 TAP (5-bit IR, IDCODE/dtmcs/dmi(41)/BYPASS DRs) and the TCK-to-mclk crossing onto the dmi_* port above.',
			' ' * 8 + '   FAIL-SAFE: trstn low = TAP in reset = the whole transport inert, so an instantiation that does not connect these pins is unaffected.',
			' ' * 8 + '   TCK IS ITS OWN CLOCK DOMAIN, and it is declared to Genus on the dtm0 INSTANCE PIN, never on this port: the chip SDC generator deletes every [get_ports] line and FATALs if one survives. */',
			' ' * 8 + "tck   : in  std_logic := '0';",
			' ' * 8 + "tms   : in  std_logic := '0';",
			' ' * 8 + "tdi   : in  std_logic := '0';",
			' ' * 8 + 'tdo   : out std_logic;',
			' ' * 8 + "trstn : in  std_logic := '0'"
				+ (';' if self.overlay.call('mcuEntityTail', default=False, emitter=self) else ''),
		]

	def emitDebugDecls(self):
		'''D2: the declarative half of the Debug Module hookup.'''
		if not self.debug:
			return []
		n = self.nHarts()
		nm1 = str(n - 1)
		return [
			' ' * 8 + '/* DEBUG MODULE (dm0): assembly level, one per chip, always-on mclk, never inside a tile, because it must stay reachable while any hart is power-gated.',
			' ' * 8 + '   Three per-hart wire groups plus a fourth that is NOT a tile signal at all:',
			' ' * 8 + '     dbg_haltreq / dbg_resethaltreq : DM to tile (no clamp needed; they are INPUTS to a gated tile and a gated tile ignores them)',
			' ' * 8 + '     dbg_halted                     : tile to DM, and it CROSSES THE POWER BOUNDARY, so harts 1..' + nm1 + ' land on dbg_halted_raw and pass the isolation clamp like every other tile output; hart 0 is always-on and connects directly.',
			' ' * 8 + '     dbg_unavail                    : the DM\'s truth-telling input, derived from the power-control state BELOW; a clamped dbg_halted reads \'0\', which is indistinguishable from "running", so unavail is a SEPARATE signal and the DM consults it BEFORE halted. */',
			self.sigDecl('dbg_haltreq', 'std_logic_vector(' + nm1 + ' downto 0);'),
			self.sigDecl('dbg_resethaltreq', 'std_logic_vector(' + nm1 + ' downto 0);'),
			self.sigDecl('dbg_halted', 'std_logic_vector(' + nm1 + ' downto 0);'),
			# Only the clamped tiles need a _raw halted wire; hart 0 connects straight to the DM
			# because it is always-on in both shapes.
			self.sigDecl('dbg_halted_raw', 'std_logic_vector(' + str(self.tileTop() - 1) + ' downto 1);'),
			self.sigDecl('dbg_unavail', 'std_logic_vector(' + nm1 + ' downto 0);'),
			'',
			' ' * 8 + '/* DMI OR-MERGE: the external dmi_* ports are RETAINED and merged with the DTM by valid-gated OR-composition, so both request buses reach the one Debug Module and its responses are fanned out to BOTH masters.',
			' ' * 8 + "   A bench driving the raw port and a debugger driving TCK are never simultaneously active by construction: an idle DTM's valid is low, which makes the merge transparent.",
			' ' * 8 + '   Keep the merge rather than letting the DTM take over the DM inputs: that would leave every force at the MCU formal resolving by NAME while reaching nothing. */',
			self.sigDecl('dm_req_valid', 'std_logic;'),
			self.sigDecl('dm_req_op', 'std_logic_vector(1 downto 0);'),
			self.sigDecl('dm_req_addr', 'std_logic_vector(6 downto 0);'),
			self.sigDecl('dm_req_data', 'std_logic_vector(31 downto 0);'),
			self.sigDecl('dm_req_ready', 'std_logic;'),
			self.sigDecl('dm_rsp_valid', 'std_logic;'),
			self.sigDecl('dm_rsp_data', 'std_logic_vector(31 downto 0);'),
			self.sigDecl('dm_rsp_op', 'std_logic_vector(1 downto 0);'),
			self.sigDecl('dtm_req_valid', 'std_logic;'),
			self.sigDecl('dtm_req_op', 'std_logic_vector(1 downto 0);'),
			self.sigDecl('dtm_req_addr', 'std_logic_vector(6 downto 0);'),
			self.sigDecl('dtm_req_data', 'std_logic_vector(31 downto 0);'),
		]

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
			'    -- DEBUG MODULE. dmstatus TRUTH-TELLING against PWRCTRL: a hart is unavailable when its domain is isolated or it is held in reset.',
			'    -- HART 0 IS NOT IMMUNE: it has no pd_rstn row, but the boot gate can hold it in reset through hart0_rstn, and a DM that reported hart 0 as always-available would lie about exactly the case a debugger attaches in.',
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
			'            -- The MERGED request bus, not the entity ports (see the OR-merge below).',
			'            -- The RESPONSES are the DM\'s own outputs and are fanned out to the entity ports AND to dtm0.',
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
			'            -- arbiter MASTER port: slice ' + ks + ' of arb_* (boundary depth 0, the DMA shape)',
			'            m_req   => arb_req(' + ks + '),',
			'            m_we    => arb_we(' + str(4 * k + 3) + ' downto ' + str(4 * k) + '),',
			'            m_addr  => arb_addr(' + kp1 + '*SH_AW-1 downto ' + ks + '*SH_AW),',
			'            m_wdata => arb_wdata(' + kp1 + '*32-1 downto ' + ks + '*32),',
			'            m_gnt   => arb_gnt(' + ks + '),',
			'            m_done  => arb_done(' + ks + '),',
			'            m_rdata => arb_rdata);',
			'    -- The DM never does LR/SC and never grant-locks (like the DMA), so lrsc/lock are tied here in fabric rather than exported as ports; arb_scfail(' + ks + ')/arb_resvvld(' + ks + ') are ignored.',
			'    -- resv_unit N=nMasters still keys cur=' + ks + ' on a DM plain write, so a DM write kills matching reservations and cross-hart LR/SC stays sound across one.',
			'    arb_lrsc(' + str(2 * k + 1) + ' downto ' + str(2 * k) + ') <= "00";',
			"    arb_lock(" + ks + ") <= '0';",
		]
		lines += self.emitJtagInstance()
		return lines

	def emitJtagInstance(self):
		'''The JTAG DTM beside dm0, and the valid-gated merge that lets the raw dmi_* ports and the TAP
		both reach the one Debug Module. The external port wins a simultaneity that cannot occur.
		Written as a select rather than a bitwise OR, so an undriven bus cannot merge X into the DM.
		'''
		if not self.debug:
			return []
		return [
			'',
			'    /* JTAG DTM (dtm0): assembly level, beside dm0 and never inside a tile, because TCK must reach the transport while any hart is power-gated and the tile SDC has no clock-to-clock false paths to disturb.',
			'       The TCK domain is asynchronous to mclk and crosses on ONE toggle each way with the payload HELD (the UART flags_cdc_proc idiom).',
			'       Its mclk-side master is a ONE-SHOT that retires on dmi_req_ready, because the DM\'s re-capture lockout is a 9-cycle TIMER and a held request level would earn a second, duplicate accept. */',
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
			'            dmi_req_valid => dtm_req_valid,',
			'            dmi_req_op    => dtm_req_op,',
			'            dmi_req_addr  => dtm_req_addr,',
			'            dmi_req_data  => dtm_req_data,',
			'            dmi_req_ready => dm_req_ready,',
			'            dmi_rsp_valid => dm_rsp_valid,',
			'            dmi_rsp_data  => dm_rsp_data,',
			'            dmi_rsp_op    => dm_rsp_op);',
			'',
			'    -- THE OR-MERGE ITSELF. Requests: valid-gated OR of the two masters.',
			'    -- Responses: the DM\'s outputs fanned out to the entity ports AND to dtm0, so an accept or a response is visible to whichever master issued it, and to any instrument watching the port.',
			'    dm_req_valid <= dmi_req_valid or dtm_req_valid;',
			"    dm_req_op    <= dmi_req_op   when dmi_req_valid = '1' else dtm_req_op;",
			"    dm_req_addr  <= dmi_req_addr when dmi_req_valid = '1' else dtm_req_addr;",
			"    dm_req_data  <= dmi_req_data when dmi_req_valid = '1' else dtm_req_data;",
			'    dmi_req_ready <= dm_req_ready;',
			'    dmi_rsp_valid <= dm_rsp_valid;',
			'    dmi_rsp_data  <= dm_rsp_data;',
			'    dmi_rsp_op    <= dm_rsp_op;',
		]

	def jtagIdcode(self):
		'''The JTAG IDCODE as eight hex digits, selected by chip identity: version 1, partnum 0xCA57 or
		0xA265, manufid 0x777, LSB 1 as 1149.1 mandates. The discriminator is deliberately both the
		config's chipName and numHarts == 18, and every shipped config agrees under both halves.
		'''
		if self.isArgusFamily():
			return '1A265EEF'
		return '1CA57EEF'

	def isArgusFamily(self):
		name = str(self.chipNameConfigured or '')
		return self.nHarts() == 18 or name.lower().startswith('argus')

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
		lines.append('    /* PLIC-lite: THE peripheral interrupt controller, with per-hart routing rows (any hart programs any row through the arbiter; resv-gated sh_we like the CLINT) plus CLAIM/COMPLETE delivery @0x7800.')
		lines.append('       The deglitched source vector TERMINATES here; delivery to ' + ('hart 0' if self.nHarts() == 1 else 'harts 0-' + nm1) + ' is the one registered meip wire each (IVT slot 85), and sh_master attributes claim reads (the mutex-bank idiom).')
		lines.append('       It resets all-masked, so the block is a provable NO-OP until software routes an IRQ; the wdt_* hooks carry the watchdog contract into SYSTEM0 (source 0 routed/EOI state). */')
		lines.append('    irtr0: entity work.irq_router')
		# CLINT_SIP and CLINT_TIP are associated explicitly from MemoryMap: irq_router cannot see
		# the package, because it compiles standalone in run_irq_router.sh and
		# //hdl/common/tb:irq_router_rtl, so its 83 and 84 declaration defaults only happen to match
		# today's map. See irq_router.vhd:152.
		lines.append('        generic map (NHARTS => ' + str(n) + ', NUM_SRCS => NUM_IRQ_SRCS'
			+ ('' if mw == 2 else ', MW => ' + str(mw))
			+ ', CLINT_SIP => IRQB_CLINT_MSIP, CLINT_TIP => IRQB_CLINT_MTIP)')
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
		'''Verbatim I2C1-conditional block from MCU.template.i2c1.vhd (G1a).
		When the config drops I2C1 the instance marker leaves a breadcrumb
		comment; everything else emits nothing.'''
		if not self.i2c1:
			if name == 'i2c1-instance':
				return ['    -- I2C1 dropped by this configuration (window slot 15 reads zero; vectors 70-82 are reserved; the SDA1/SCL1 pad planes are hi-Z)']
			return []
		return self.spliceSideBlock(self.i2c1Blocks, 'MCU.template.i2c1.vhd', name)

	def emitI2cFabricDecls(self):
		'''The I2C0/I2C1 shared-window fabric declarations (G1a transcription).'''
		lines = list(I2C_FABRIC_DECLS)
		if not self.i2c1:
			lines[0] = lines[0].replace('I2C0/I2C1 (window slots 14/15)',
				'I2C0 (window slot 14; I2C1 dropped)')
			lines = [l for l in lines if 'i2c1' not in l]
		return lines

	def i2ctMergeDirRows(self, lines):
		'''With I2CT0 present, the sda0 and scl0 DIR-plane rows bind the wired-AND merge scalars so
		either engine's drive-low wins on the shared open-drain pads, at all three plane locations.
		OUT rows stay tied '0' and REN rows keep I2C0's pull policy; byte-exact when the knob is off.
		'''
		if not self.i2ctarget:
			return lines
		out = []
		for l in lines:
			m = re.match(r'^(\s*pnum_\w+_(?:sda0|scl0)\s*=> )((?:sda0|scl0)_dir)(,?)\s*(--.*)$', l)
			if m:
				col = l.index('--')
				body = m.group(1) + m.group(2) + '_mrg' + m.group(3)
				if len(body) + 1 > col:
					l = body + ' ' + m.group(4)
				else:
					l = body.ljust(col) + m.group(4)
			out.append(l)
		return out

	def emitGpio2Af1Planes(self):
		'''The P3 (GPIO2) AF1 relocation-plane aggregates. Dropped I2C1 and UART1 rows degrade to the
		unassigned hi-Z idiom with a literal pin index, since those pnum constants are gated with
		their owner. The two knobs gate independently; I2CT0 rebinds the DIR rows to the merge.
		'''
		lines = list(GPIO2_AF1_PLANES)
		dropRows = {}
		if not self.i2c1:
			dropRows.update({'scl1': ('3', 'I2C1'), 'sda1': ('2', 'I2C1')})
		if not self.uart1:
			dropRows.update({'rx1': ('1', 'UART1'), 'tx1': ('0', 'UART1')})
		if dropRows:
			out = []
			for l in lines:
				if not self.i2c1 and 'I2C1 relocation on P3.2/3' in l:
					l = l.replace('I2C1 relocation on P3.2/3,', 'P3.2/3 reserved (I2C1 dropped),')
				if not self.uart1 and 'UART1 relocation on P3.0/1' in l:
					l = l.replace('UART1 relocation on P3.0/1,', 'P3.0/1 reserved (UART1 dropped),')
				m = re.match(r'^(\s*)pnum_gpio2_af1_(\w+)\s*=> \w+_(out|dir|ren)(,?)\s*--.*$', l)
				if m and m.group(2) in dropRows:
					pin, owner = dropRows[m.group(2)]
					mode = {'out': 'hi-Z input', 'dir': 'input', 'ren': 'pull disabled'}[m.group(3)]
					col = l.index('--')
					body = m.group(1) + pin + " => '0'" + m.group(4)
					l = body.ljust(col) + '-- GPIO2 pin ' + pin + ': reserved, ' + owner + ' dropped (' + mode + ')'
				out.append(l)
			lines = out
		return self.i2ctMergeDirRows(lines)

	def emitI2cInputMuxes(self):
		'''The I2C input/REN AF-selection muxes (fixed priority: v2 pad > AF1
		pad > home). The I2C1 muxes disappear with the instance; the comment
		drops its mention.'''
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
				if 'I2C1 to' in l:
					l = l.replace('I2C0 relocates to P2.6/7 or P3.6/7, I2C1 to P3.2/3 or P2.4/5,',
						'I2C0 relocates to P2.6/7 or P3.6/7,')
				out.append(l)
			lines = out
		return lines

	def emitGpio3PrimaryPlanes(self):
		'''The P4 (GPIO3) primary alt-function aggregates. Dropped I2C1 rows
		keep their pnum choice (the AF0 pnum constants are transcription,
		not gated) but drive the hi-Z '0' idiom.'''
		lines = list(GPIO3_PRIMARY_PLANES)
		if not self.i2c1:
			out = []
			for l in lines:
				m = re.match(r'^(\s*pnum_gpio3_(scl1|sda1)\s*=> )\w+_(?:out|dir|ren),\s*--.*$', l)
				if m:
					pin = '3' if m.group(2) == 'scl1' else '2'
					col = l.index('--')
					body = m.group(1) + "'0',"
					l = body.ljust(col) + '-- GPIO3 pin ' + pin + ': reserved (I2C1 dropped)'
				out.append(l)
			lines = out
		return self.i2ctMergeDirRows(lines)

	# UART1, SPI1 and TIMER1 config-droppable regions

	def uart1Block(self, name):
		'''Verbatim UART1-conditional block from MCU.template.uart1.vhd.'''
		if not self.uart1:
			if name == 'uart1-instance':
				return ['    -- UART1 dropped by this configuration (window slot 5 reads zero; vectors 52-54 are reserved; the TX1/RX1 pad planes are hi-Z)']
			return []
		return self.spliceSideBlock(self.uart1Blocks, 'MCU.template.uart1.vhd', name)

	def spi1Block(self, name):
		'''Verbatim SPI1-conditional block from MCU.template.spi1.vhd.'''
		if not self.spi1:
			if name == 'spi1-instance':
				return ['    -- SPI1 dropped by this configuration (window slot 3 reads zero; vectors 11-12 are reserved; the CS1/MISO1/MOSI1/SCK1 pad planes are hi-Z)']
			return []
		return self.spliceSideBlock(self.spi1Blocks, 'MCU.template.spi1.vhd', name)

	def timer1Block(self, name):
		'''Verbatim TIMER1-conditional block from MCU.template.timer1.vhd.'''
		if not self.timer1:
			if name == 'timer1-instance':
				return ['    -- TIMER1 dropped by this configuration (window slot 7 reads zero; vectors 22-27 are reserved; the T1CMP0/T1CMP1/T1CAP0/T1CAP1 pad planes are hi-Z)']
			return []
		return self.spliceSideBlock(self.timer1Blocks, 'MCU.template.timer1.vhd', name)

	def emitMoverFabricDecls(self):
		'''The M7b/M7c mover fabric declarations (G1b transcription): TIMER1
		rows leave the M7b sub-block, SPI1/UART1 rows the M7c sub-block (the
		whole M7c sub-block disappears when both are dropped).'''
		lines = list(MOVER_FABRIC_DECLS)
		if not self.timer1:
			lines[0] = lines[0].replace('TIMER0/1 + GPIO1/2/3 (window slots 6/7/1/8/13)',
				'TIMER0 + GPIO1/2/3 (window slots 6/1/8/13; TIMER1 dropped)')
			lines = [l for l in lines if 'tim1' not in l]
		m7cAt = [i for i, l in enumerate(lines) if l.strip().startswith('-- Serial movers:')][0]
		if not self.spi1 and not self.uart1:
			lines = lines[:m7cAt]
		elif not self.uart1:
			lines[m7cAt] = lines[m7cAt].replace('SPI1 + UART1 (window slots 3/5)',
				'SPI1 (window slot 3; UART1 dropped)')
			lines = [l for l in lines if 'uart1' not in l]
		elif not self.spi1:
			lines[m7cAt] = lines[m7cAt].replace('SPI1 + UART1 (window slots 3/5)',
				'UART1 (window slot 5; SPI1 dropped)')
			lines = [l for l in lines if 'spi1' not in l]
		return lines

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
		lines = list(GPIO1_PRIMARY_PLANES)
		drops = {}
		if not self.uart1:
			drops.update({'rx1': ('7', 'UART1'), 'tx1': ('6', 'UART1')})
		if not self.spi1:
			drops.update({'sck1': ('3', 'SPI1'), 'mosi1': ('2', 'SPI1'), 'miso1': ('1', 'SPI1')})
		if not drops:
			return lines
		out = []
		for l in lines:
			m = re.match(r'^(\s*pnum_gpio1_(\w+) => )\w+_(?:out|dir|ren),\s*--.*$', l)
			if m and m.group(2) in drops:
				pin, owner = drops[m.group(2)]
				col = l.index('--')
				body = m.group(1) + "'0',"
				l = body.ljust(col) + '-- GPIO1 pin ' + pin + ': reserved (' + owner + ' dropped)'
			elif not self.spi1 and 'CS1 line manually toggled' in l:
				col = l.index('--')
				l = l[:col].rstrip().ljust(col) + '-- GPIO1 pin 0 (ex-CS1; SPI1 dropped)'
			out.append(l)
		return out

	def emitGpio1Af1Planes(self):
		'''The P2 (GPIO1) AF1 relocation-plane aggregates. TIMER1's compare relocations on P2.2/3 and
		I2C1's on P2.4/5 degrade to the '0' idiom with a literal pin index, since those pnum
		constants are gated with their owner.
		'''
		lines = list(GPIO1_AF1_PLANES)
		if not self.spi1:
			lines[0] = lines[0].replace('(the SPI1 pins)', '(the ex-SPI1 pins)')
		if not self.uart1:
			lines[1] = lines[1].replace('(the UART1 pins)', '(the ex-UART1 pins)')
		dropRows = {}
		if not self.timer1:
			lines[0] = lines[0].replace('TIMER0/1 compare (PWM) outputs on P2.0-3',
				'TIMER0 compare (PWM) outputs on P2.0/1 (TIMER1 dropped)')
			dropRows.update({'t1_cmp0': ('2', 'TIMER1'), 't1_cmp1': ('3', 'TIMER1')})
		if not self.i2c1:
			lines[1] = lines[1].replace('I2C1 relocation on P2.4/5 (v2), ',
				'P2.4/5 reserved (I2C1 dropped), ')
			lines[1] = lines[1].replace('both I2C buses land', 'I2C0 lands')
			dropRows.update({'sda1': ('4', 'I2C1'), 'scl1': ('5', 'I2C1')})
		if dropRows:
			out = []
			for l in lines:
				m = re.match(r'^(\s*)pnum_gpio1_af1_(\w+) => \w+_(out|dir|ren),\s*--.*$', l)
				if m and m.group(2) in dropRows:
					pin, owner = dropRows[m.group(2)]
					mode = {'out': 'hi-Z input', 'dir': 'input', 'ren': 'pull disabled'}[m.group(3)]
					col = l.index('--')
					body = m.group(1) + pin + " => '0',"
					l = body.ljust(col) + '-- GPIO1 pin ' + pin + ': reserved, ' + owner + ' dropped (' + mode + ')'
				out.append(l)
			lines = out
		return self.i2ctMergeDirRows(lines)

	def emitGpio2TimerMuxes(self):
		'''The TIMER compare-ren / capture-input AF-selection muxes. TIMER1's
		muxes disappear with the instance (their pnum_gpio*_af1_t1_* and
		peripheral-side signals are gated); comments narrow to TIMER0.'''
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
			if 'three locations (home P3.0/1/4/5,' in l:
				l = l.replace('(home P3.0/1/4/5, AF1 on P2.0-3, AF1 on P4.4-7)',
					'(home P3.0/1, AF1 on P2.0/1, AF1 on P4.4/5)')
				l = l.replace('then P4, then home.', 'then P4, then home (TIMER1 dropped).')
			elif s.startswith('-- Capture inputs relocate to P4.0-3'):
				l = l.replace('relocate to P4.0-3 (AF1)', 'relocate to P4.0/1 (AF1; TIMER1 dropped)')
			out.append(l)
		return out

	def emitGpio2PrimaryPlanes(self):
		'''The P3 (GPIO2) primary alt-function aggregates. Dropped TIMER1 rows keep their pnum choice
		and drive '0'; the t1_cap0 out-plane passthrough survives, referencing no TIMER1 signal.
		'''
		lines = list(GPIO2_PRIMARY_PLANES)
		if self.timer1:
			return lines
		pinMap = {'t1_cmp0': '4', 't1_cmp1': '5', 't1_cap0': '6', 't1_cap1': '7'}
		out = []
		for l in lines:
			m = re.match(r'^(\s*pnum_gpio2_(t1_(?:cmp[01]|cap[01])) => )t1_\w+_(?:out|dir|ren),\s*--.*$', l)
			if m:
				col = l.index('--')
				body = m.group(1) + "'0',"
				l = body.ljust(col) + '-- GPIO2 pin ' + pinMap[m.group(2)] + ': reserved (TIMER1 dropped)'
			out.append(l)
		return out

	def emitGpio3Af1Planes(self):
		'''The P4 (GPIO3) AF1 relocation-plane aggregates. TIMER1's capture
		relocations (P4.2/3) and compare relocations (P4.6/7) degrade to the
		'0' idiom with literal pin indices (their pnums are gated).'''
		lines = list(GPIO3_AF1_PLANES)
		if self.timer1:
			return lines
		hdr = ['        -- AF1 plane: TIMER0 capture inputs relocate to P4.0/1 (the I2C0 pins), compare (PWM) outputs to P4.4/5 (the dead DTP pins; TIMER1 dropped).',
			"        -- Captures are inputs: out slice '0', dir/ren from the timer."]
		pinMap = {'t1_cap0': '2', 't1_cap1': '3', 't1_cmp0': '6', 't1_cmp1': '7'}
		out = list(hdr)
		for l in lines[2:]:
			m = re.match(r"^(\s*)pnum_gpio3_af1_(t1_(?:cmp[01]|cap[01])) => (?:\w+_(?:out|dir|ren)|'0'),\s*--.*$", l)
			if m:
				pin = pinMap[m.group(2)]
				col = l.index('--')
				body = m.group(1) + pin + " => '0',"
				l = body.ljust(col) + '-- GPIO3 pin ' + pin + ': reserved, TIMER1 dropped'
			out.append(l)
		return out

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
		lines = list(SPREAD_HEADERS[gi])
		planes = range(1, 8) if gi == 0 else range(2, 8)
		for k in planes:
			for sfx in ('out', 'dir', 'ren'):
				lines.append('        afunc%d_af%d_%s <= (' % (n, k, sfx))
				for b in range(7, -1, -1):
					src = "'0'"
					for af in byPin[b].AltFuncs:
						if af.Index == k and getattr(af, 'FromSpread', False):
							src = SPREAD_SIG[af.Name] + '_' + sfx
					lines.append('            %d => %s%s' % (b, src, '' if b == 0 else ','))
				lines.append('        );')
		for sfx in ('out', 'dir', 'ren'):
			parts = ['afunc%d_af%d_%s' % (n, k, sfx) for k in range(7, 0, -1)]
			parts.append('afunc%d_%s' % (n, sfx))
			lines.append('        afunc%d_all_%s <= ' % (n, sfx) + ' & '.join(parts) + ';')
		return lines

	def emitAnalogTieOffs(self):
		'''The ex-SARADC/AFE alt-function tie-offs. t1_cap1_out's tie leaves
		with TIMER1 (its declaration lives in the TIMER1 pad-decl block).'''
		lines = list(ANALOG_TIE_OFFS)
		if not self.timer1:
			lines = [l for l in lines if not l.strip().startswith('t1_cap1_out')]
			lines = [l.replace('GPIO2 pins 3/7 (T0/T1 CAP1 out)',
				'GPIO2 pin 3 (T0 CAP1 out; TIMER1 dropped)') for l in lines]
		return lines

	def windowTop(self):
		return (1 << (self.shAw + 2)) - 1

	def romSize(self):
		'''memory.romSize in bytes: the size of the shared boot ROM slave.'''
		return self.gen.RomSize

	def romTopHex(self):
		'''Last byte address the boot ROM answers.'''
		return '0x%04X' % (self.romSize() - 1)

	def romPageSize(self):
		'''Bytes covered by one page of the slave sub-decode (s_addr(x:12)).'''
		return 4096 * 4

	def romUnmappedHex(self):
		'''The 0xLOW-0xHIGH tail of the ROM page the map does NOT reach, or None.'''
		if self.romSize() >= self.romPageSize():
			return None
		return '0x%04X-0x%04X' % (self.romSize(), self.romPageSize() - 1)

	def banksTop(self):
		return 0x10000 + self.banks * 0x4000 - 1

	def emitShWindowConst(self):
		ind = ' ' * 8
		pw = self.shAw - 12
		lines = []
		lines.append(ind + '/* Shared window behind mp_arbiter on mclk.')
		lines.append(ind + '   At SH_AW = ' + str(self.shAw)
			+ ' the arbiter word address covers ALL of 0x00000-0x%05X (word addr = data_addr(%d:2)) and the slave sub-decode selects on s_addr(%d:12):'
			% (self.windowTop(), self.shAw + 1, self.shAw - 1))
		romRow = (ind + '     ' + self.pageBits(0) + ' = boot ROM 0x0-' + self.romTopHex()
			+ ' (one rom2k_hvt_pg, read-only slave; ' + self.allHartsPhrase() + (' resets' if self.nHarts() == 1 else ' reset') + ' here)')
		if self.romUnmappedHex() is not None:
			romRow += ', ' + self.romUnmappedHex() + ' = unmapped (the ROM is smaller than its page; reads zero)'
		lines.append(romRow)
		lines.append(ind + '     ' + self.pageBits(1) + ' = peripheral window 0x4000-0x7FFF (page 0 = 16 x 256B slots at the LEGACY slot numbering, page 1 = CLINT @0x5000, page 2 = MUTEX bank @0x6000, page 3 = IRQ router @0x7000)')
		lines.append(ind + '     ' + self.pageBits(2) + ' = dead (TCM region: tile-private, never arrives here)')
		if self.npu:
			lines.append(ind + '     ' + self.pageBits(3) + ' = NPU staging RAM 0xC000-0xFFFF (one sram1p16k, NPU-muxed)')
		else:
			lines.append(ind + '     ' + self.pageBits(3) + ' = dead (0xC000-0xFFFF; no NPU in this configuration, reads return zero)')
		bankBits = _clog2(self.banks)
		if pw == 3 and self.banks == 4:
			bankCode = '1xx'
		else:
			bankCode = self.pageBits(4) + '-' + self.pageBits(4 + self.banks - 1)
		lines.append(ind + '     ' + bankCode + ' = shared bulk RAM 0x10000-0x%05X (%d x sram1p16k banks, bank = s_addr(%d:12))'
			% (self.banksTop(), self.banks, 11 + bankBits))
		apx = self.apertures()
		if apx:
			# The aperture pages sit in what used to be the round-up gap; the rest of that gap stays
			# unmapped. A configuration with fewer than four banks also leaves pages between the top
			# bank and the first aperture page, and they are unmapped for the same reason: the bank
			# decode is exact, so a page no bank claims reads zero through the no-slave arm rather
			# than mirroring the top bank. Castalia at 48 KiB (O18) leaves exactly page 0111.
			if 4 + self.banks < 8:
				lines.append(ind + '     ' + self.pageBits(4 + self.banks)
					+ ('-' + self.pageBits(7) if 4 + self.banks < 7 else '')
					+ ' = unmapped (0x%05X-0x1FFFF; fewer bulk-RAM banks than the four the page field holds, so this page has no slave and reads zero)'
					% (self.banksTop() + 1))
			lines.append(ind + '     ' + self.pageBits(8) + '-' + self.pageBits(8 + len(apx) - 1)
				+ ' = READ-ONLY TCM APERTURES 0x%05X-0x%05X (one 16 KiB window per hart at 0x20000 + 0x4000*h; management hart 0 only, read-only, a gated tile completes with zeros)'
				% (apx[0], apx[-1] + 0x3FFF))
			if 8 + len(apx) < (1 << pw):
				lines.append(ind + '     ' + self.pageBits(8 + len(apx)) + '-' + self.pageBits((1 << pw) - 1)
					+ ' = unmapped (window power-of-two round-up gap; reads zero)')
		elif 4 + self.banks < (1 << pw):
			lines.append(ind + '     ' + self.pageBits(4 + self.banks) + '-' + self.pageBits((1 << pw) - 1)
				+ ' = unmapped (window power-of-two round-up gap; reads zero)')
		# The map above is one block comment; whichever page row came last closes it.
		lines[-1] = lines[-1] + ' */'
		lines.append((ind + 'constant SH_AW : natural := ' + str(self.shAw) + ';').ljust(55)
			+ '-- shared-window word-address width')
		lines.append('')
		lines.append(ind + '/* The boot ROM is the only slave whose size is a configuration knob, so its select is DERIVED from the memory map instead of being spelled as a whole page.')
		lines.append(ind + '   RomAddrBits is the word-address width RomSize asks for; RomMacroAddrBits is the width the rom2k_hvt_pg macro at rom0 actually has, and the two are checked against each other there.')
		lines.append(ind + '   A ROM smaller than its page leaves the remainder of page ' + self.pageBits(0) + ' UNMAPPED, so it reads zero through the no-slave arm of sh_rdata_mux rather than mirroring the array across the page.')
		lines.append(ind + '   Zeros are not a legal RISC-V encoding, so a wild fetch above the ROM traps on an illegal instruction instead of quietly re-executing boot code. */')
		lines.append((ind + 'constant RomAddrBits      : natural := ceil_log2(RomSize / 4);').ljust(78)
			+ '-- boot ROM word-address width, from RomSize (the macro is 32 bits wide)')
		lines.append((ind + 'constant RomMacroAddrBits : natural := ' + str(ROM_MACRO_ADDR_BITS) + ';').ljust(78)
			+ '-- the rom2k_hvt_pg macro is ' + str(1 << ROM_MACRO_ADDR_BITS) + ' x 32')
		lines.append(ind + '-- The address bits above the ROM, every one of which must be 0 for a ROM access.')
		lines.append(ind + "constant RomSelZeros      : std_logic_vector(SH_AW-1 downto RomAddrBits) := (others => '0');")
		lines.append('')
		return lines

	def emitMemslvDecls(self):
		ind = ' ' * 8
		pw = self.shAw - 12
		lines = []
		lines.append(ind + '-- Slave fabric: page select on s_addr(' + str(self.shAw - 1) + ':12) (see the SH_AW comment above for the map).')
		lines.append(ind + '-- The peripheral window sub-decodes on s_addr(11:10) into 4 pages; page 0 = 16 x 256B slots at the LEGACY 0x4000 slot numbering (slot = s_addr(9:6)), so every peripheral sits at its original Myshkin address, shared by ' + self.allHartsPhrase(spelled=False) + '.')
		def decl(name, comment=None):
			line = ind + 'signal ' + name.ljust(17) + ': std_logic;'
			if comment is not None:
				line += '   -- ' + comment
			return line
		lines.append(decl('shslv_rom_sel', self.pageBits(0) + ' = shared boot ROM 0x0-' + self.romTopHex()))
		lines.append(decl('shslv_perwin_sel', self.pageBits(1) + ' = peripheral window 0x4000-0x7FFF'))
		lines.append(decl('shslv_pg0_sel', 'window page 0 = the 16 slots'))
		if self.npu:
			lines.append(decl('shslv_npuram_sel', self.pageBits(3) + ' = NPU staging RAM 0xC000-0xFFFF'))
		for b in range(self.banks):
			lines.append(decl('shslv_bank' + str(b) + '_sel',
				self.pageBits(4 + b) + ' = bulk RAM bank %d (0x%05X)' % (b, 0x10000 + b * 0x4000)))
		lines.append(decl('shslv_rom_en'))
		if self.npu:
			lines.append(decl('shslv_npuram_en'))
		for b in range(self.banks):
			lines.append(decl('shslv_bank' + str(b) + '_en'))
		def rddecl(name, comment=None):
			line = ind + 'signal ' + name.ljust(17) + ": std_logic := '0';"
			if comment is not None:
				line += ' -- ' + comment
			return line
		lines.append(rddecl('shslv_rd_rom', 'registered: last access was the boot ROM'))
		if self.npu:
			lines.append(rddecl('shslv_rd_npuram', 'registered: last access was the NPU RAM'))
		for b in range(self.banks):
			lines.append(rddecl('shslv_rd_bank' + str(b)))
		lines.append(ind + '-- boot ROM + bulk RAM banks' + (' + NPU staging RAM' if self.npu else '') + ' are hard macros: their Q is the 1-cycle registered read the arbiter\'s slave model expects, so the macro output IS the rdata (no extra register).')
		lines.append(ind + '-- Enables/WEN are ACTIVE-LOW at the macro; see the shims below.')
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
		lines.append(ind + 'signal ' + 'shmem_gwen_n'.ljust(17) + ': std_logic;   -- shared-macro global write enable (active-low)')
		lines.extend(self.emitTcmApertureDecls())
		return lines

	def emitTcmApertureDecls(self):
		'''CPR3/R3: the declarative half of the read-only TCM apertures.'''
		apx = self.apertures()
		if not apx:
			return []
		ind = ' ' * 8
		n = len(apx)
		lines = ['']
		lines.append(ind + '-- Read-only TCM apertures: one 16 KiB window per hart at 0x20000 + 0x4000*h (h = 0..' + str(n - 1) + ') through which hart 0 reads any hart\'s private TCM. The aperture address is a TCM WORD index and only sh_addr(10:0) reaches the tile, so window word i is that hart\'s byte address 0x8000 + 4*(i mod 2048) and the upper half of every window MIRRORS the lower. Three gates answer with ZERO rather than a bus error, a stall or a hang (sh_master /= 0, a write, a power-gated target whose iso clamp zeroes tcm_ext_done as well as rdata), so software checks PWRSR first because zero is a legal TCM value; this is the only slave that stalls the arbiter, holding s_stall for the 6 mclk a read takes.')
		for h in range(n):
			lines.append(ind + 'signal ' + ('shslv_tcmw' + str(h) + '_sel').ljust(17)
				+ ': std_logic;   -- ' + self.pageBits(8 + h) + ' = TCM aperture, hart %d (0x%05X)' % (h, apx[h]))
		for h in range(n):
			lines.append(ind + 'signal ' + ('shslv_tcmw' + str(h) + '_en').ljust(17) + ': std_logic;')
		for h in range(n):
			lines.append(ind + 'signal ' + ('shslv_rd_tcmw' + str(h)).ljust(17) + ": std_logic := '0';")
		lines.append(ind + 'signal ' + 'tcmw_rdata'.ljust(17) + ': std_logic_vector(31 downto 0);')
		lines.append(ind + '-- The aperture sequencer, and there is exactly ONE of it: the arbiter serializes, so only one aperture transaction can be in flight.')
		lines.append(ind + 'signal ' + 'tcmw_busy'.ljust(17) + ": std_logic := '0';")
		lines.append(ind + 'signal ' + 'tcmw_en_any'.ljust(17) + ': std_logic;   -- any aperture addressed this cycle')
		lines.append(ind + 'signal ' + 'tcmw_launch'.ljust(17) + ': std_logic;   -- ...and it is a permitted read of a LIVE tile')
		lines.append(ind + 'signal ' + 'tcmw_stall'.ljust(17) + ": std_logic;   -- drives mp_arbiter s_stall")
		lines.append(ind + 'signal ' + 'tcmw_target'.ljust(17) + ': std_logic_vector(' + str(n - 1) + ' downto 0);   -- one-hot addressed aperture')
		lines.append(ind + 'signal ' + 'tcmw_dark'.ljust(17) + ': std_logic_vector(' + str(n - 1) + ' downto 0);   -- tile h cannot complete')
		lines.append(ind + 'signal ' + 'tcmw_done_any'.ljust(17) + ': std_logic;   -- the in-flight tile completed')
		lines.append(ind + 'signal ' + 'tcmw_abort'.ljust(17) + ': std_logic;   -- ...or went dark under us')
		lines.append(ind + 'signal ' + 'tcmw_q'.ljust(17) + ': std_logic_vector(31 downto 0);   -- rdata of the in-flight tile')
		lines.append(ind + '-- Tile-facing port nets: addr is ONE bus fanned to every tile (only the tile whose req is high samples it); rdata/done arrive per hart, and for harts 1..' + str(n - 1) + ' they arrive through the isolation clamps.')
		lines.append(ind + 'signal ' + 'tcm_ext_req'.ljust(17) + ': std_logic_vector(' + str(n - 1) + ' downto 0);')
		lines.append(ind + 'signal ' + 'tcm_ext_addr'.ljust(17) + ': std_logic_vector(10 downto 0);')
		lines.append(ind + 'signal ' + 'tcm_ext_rdata'.ljust(17) + ': std_logic_vector(' + str(32 * n - 1) + ' downto 0);')
		lines.append(ind + 'signal ' + 'tcm_ext_done'.ljust(17) + ': std_logic_vector(' + str(n - 1) + ' downto 0);')
		return lines

	def emitPgenDecls(self):
		ind = ' ' * 8
		lines = []
		if self.npu:
			lines.append(ind + "-- SYSTEM0's BLOCKPWR gates rom0 (bit 0), hart 0's TCM through the tile's tcm_pgen port (bit 1) and npuram0 (bit 2).")
		else:
			lines.append(ind + "-- SYSTEM0's BLOCKPWR gates rom0 (bit 0) and hart 0's TCM through the tile's tcm_pgen port (bit 1); bit 2 has no consumer in this configuration, because the NPU and its staging RAM are dropped.")
		# BLOCKPWR is seven bits wide in every configuration (SYSTEM.vhd's PGEN_mem port), and its
		# bits 6:3 are the four SYSSHBnOFF fields. The bank count is a configuration knob, so the
		# two can disagree in either direction and the comment must say which bits actually reach a
		# macro: a bit with no consumer is still writable from software and would otherwise read as
		# a gate that silently does nothing.
		nGated = min(self.banks, 4)
		lines.append(ind + '-- Bits ' + str(2 + nGated) + ':3 gate the shared bulk-RAM banks shbank0'
			+ ('-' + str(nGated - 1) if nGated > 1 else '')
			+ ' (per-bank, reset ON; contents LOST on gate, see SYSTEM.vhd).')
		if self.banks > 4:
			lines.append(ind + '-- Banks 4-' + str(self.banks - 1) + " of this configuration stay hardwired ON (PGEN => '0').")
		elif self.banks < 4:
			lines.append(ind + '-- BLOCKPWR bit' + ('s 6:' + str(3 + nGated) if nGated < 3 else ' 6')
				+ ' (SYSSHB' + str(nGated) + 'OFF' + ('..SYSSHB3OFF' if nGated < 3 else '')
				+ ') has no consumer in this configuration, because it carries only '
				+ str(self.banks) + ' bulk-RAM bank' + ('s' if self.banks != 1 else '')
				+ '; the field is writable and gates nothing.')
		lines.append(ind + 'signal ' + 'RAM_Dout'.ljust(17) + ': std_logic_vector(31 downto 0);')
		lines.append(ind + 'signal ' + 'pgen_mem'.ljust(17) + ': std_logic_vector(6 downto 0);')
		return lines

	def emitShslvBanner(self):
		ind = ' ' * 4
		lines = []
		lines.append(ind + '-- Slave-side sub-decode of the shared window: the arbiter serializes ALL masters onto ONE slave port, and the ' + str(self.shAw) + '-bit word address then picks the physical slave (page = s_addr(' + str(self.shAw - 1) + ':12); the map is at the SH_AW constant, and anything unmapped reads 0).')
		lines.append(ind + "-- Every slave obeys the same 1-cycle registered-read contract (the SRAM macros natively, peripherals via their clk_mem-registered reads), so the arbiter's IDLE, LATCH, DATA timing is untouched, the shslv_rd_* selects are registered at the access cycle and steer s_rdata during DATA, and resv_unit snoops every transaction with its s_we_gated driving ALL slaves so a suppressed SC write cannot touch a peripheral either.")
		return lines

	def emitArbStall(self):
		'''The one extra association on the mp_arbiter port map, emitting nothing without an aperture
		fabric. That keeps the golden master byte-identical, while the port's default '0' keeps every
		other instantiation legal.
		'''
		if not self.apertures():
			return []
		return ['            s_stall => tcmw_stall,   -- TCM aperture read in flight']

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
		lines.append(ind + '-- Read-only TCM aperture sequencer (the declarations above carry the map, the three gates and the s_stall argument).')
		for h in range(n):
			lines.append(ind + ('tcmw_target(' + str(h) + ')').ljust(16) + ' <= shslv_tcmw' + str(h) + '_en;')
		lines.append(ind + 'tcmw_en_any'.ljust(16) + ' <= \'1\' when tcmw_target /= "' + '0' * n + '" else \'0\';')
		lines.append(ind + '-- "dark" = exactly the state the isolation clamps key on, which is also what dbg_unavail asks about: clamps asserted, or the tile held in reset (pd_rstn, the boot gate or chip reset).')
		lines.append(ind + '-- Hart 0 has no domain and is never dark.')
		lines.append(ind + 'tcmw_dark(0)'.ljust(16) + " <= '0';")
		for h in range(1, n):
			lines.append(ind + ('tcmw_dark(' + str(h) + ')').ljust(16) + ' <= pd_iso_en(' + str(h)
				+ ') or not tile_rstn(' + str(h) + ');')
		lines.append(ind + '-- LAUNCH = addressed AND the management hart AND a read AND the target is alive.')
		lines.append(ind + '-- Anything else is answered with zero in the same three cycles every other slave takes.')
		lines.append(ind + 'tcmw_launch'.ljust(16) + ' <= tcmw_en_any when sh_we = "0000"')
		lines.append(ind + ' ' * 16 + '   and conv_integer(sh_master) = 0')
		lines.append(ind + ' ' * 16 + '   and (tcmw_target and tcmw_dark) = "' + '0' * n + '"')
		lines.append(ind + ' ' * 16 + "   else '0';")
		lines.append(ind + '-- The stall must already be asserted in the cycle the enable strobe occupies (the arbiter samples s_stall at the edge that would otherwise take it to DATA), so it is COMBINATIONAL on launch and registered only afterwards, through busy.')
		lines.append(ind + 'tcmw_stall'.ljust(16) + ' <= tcmw_launch or tcmw_busy;')
		lines.append(ind + '-- Completion / abort of the IN-FLIGHT transaction (tcm_ext_req is one-hot while busy, so these are single-term ORs, not priority chains).')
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
		lines.append(ind * 5 + '-- One decision per access, taken in the enable-strobe cycle.')
		lines.append(ind * 5 + '-- The zeroing is the DENIED/DROPPED/DARK answer and it is unconditional: a refused access must never return the previous window\'s word.')
		lines.append(ind * 5 + '-- sh_addr(11) is DELIBERATELY NOT CARRIED: the tile port is the 8 KiB array\'s width, and dropping the window word index\'s top bit here is what mirrors the array across the upper half of the 16 KiB window.')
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
		lines.append(ind * 5 + '-- The race the static gate cannot cover: the tile was gated WHILE its transaction was in flight, so its done is now clamped and will never arrive.')
		lines.append(ind * 5 + '-- Complete it here.')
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
		lines.append(ind + "-- Shared bulk RAM = %d x sram1p16k macros (%d KB, 0x10000-0x%05X). The macro IS the arbiter's slave model: CEN sampled with the address at the s_en cycle's ending edge and Q valid the next cycle (1-cycle registered read), enables and WEN ACTIVE-LOW at the macro against the arbiter's active-high strobes, and WEN taken from the resv-GATED sh_we per byte lane so a suppressed SC write cannot touch memory. No INIT, so power-up contents are undefined on silicon and zeroing the mailboxes before any hart reads them is a bootrom obligation."
			% (self.banks, self.banks * 16, self.banksTop()))
		for b in range(self.banks):
			nm = 'bank' + str(b) + '_cen_n'
			lines.append(ind + nm.ljust(13) + '<= not shslv_bank' + str(b) + '_en;')
		if self.npu:
			lines.append(ind + 'npuram_cen_n'.ljust(13) + '<= not shslv_npuram_en;')
		lines.append(ind + 'rom_cen_n'.ljust(13) + '<= not shslv_rom_en;   -- shared boot ROM (read-only, no WEN)')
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
				lines.append(ind * 3 + 'PGEN  => pgen_mem(' + str(3 + b) + ')  -- BLOCKPWR SYSSHB' + str(b) + 'OFF')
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
			tieNote = ('            -- Supervision inputs: PGOOD P6.7 and the harvested-boot strap P6.6 as DIRECT pad taps (always readable, because the gate must work before any software runs); field level '
				+ ('from NFC0' if self.nfc else "tied '0' (no NFC)") + '.'
				, '            -- All three are 2-FF synchronized inside pwr_ctrl.')
		else:
			ties = ("'1'", "'0'", "'0'")
			tieNote = ('            -- Supervision inputs TIED INERT (peripherals.fieldPower off): pgood good / strap NORMAL / no field.'
				, "            -- pgood_rstn is stuck '1' and the boot gate is a provable no-op.")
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
		for ln in tieNote:
			lines.append(ln)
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
		if self.orch:
			lines.append('    -- Hart 0, the orchestrator, has no pd_rstn row (always-on domain), only the boot gate: there is no power intent in the centre band, so there is no row to fold in.')
		else:
			lines.append('    -- Hart 0 has no pd_rstn row (always-on domain), only the boot gate')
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
		lines.append('            -- Core ISA features (config-driven, work.MemoryMap; MUST be identical on ' + ('this one tile' if self.nHarts() == 1 else 'all ' + self.hartsWord() + ' tiles') + ', one hardened netlist)')
		lines.append('            -- The ISA and privilege set comes from TILE_ENABLE_*, NOT CORE_ENABLE_*: the corner tiles are the MINIMAL-ISA harts (rv32iac plus the trap CSRs the debug module needs). Hart 0 / the orchestrator take the full CORE_ENABLE_* set.')
		lines.extend(self.coreGenericLines(tile=True))
		_ovlGen = self.overlay.lines('mcuTileGenerics', emitter=self, hart=h)
		if _ovlGen:
			lines[-1] = lines[-1] + ','
			lines.extend(_ovlGen)
		lines.append('        )')
		lines.append('        port map (')
		lines.append('            clk       => mclk,')
		lines.append("            -- pwr_ctrl's cold-gate reset folds in (tile_rstn = resetn and pd_rstn), so a gated or waking tile is held in reset")
		lines.append('            resetn    => tile_rstn(' + hs + '),')
		lines.append("            sleep     => '0',")
		lines.append('            hart_id   => x"' + format(h, '08x') + '",')
		lines.append('            msip_in   => clint_msip(' + hs + '),')
		lines.append('            mtip_in   => clint_mtip(' + hs + '),')
		if h == 1:
			lines.append("            -- ONE external-IRQ wire per tile, the irq_router's registered claim/complete output (routing/masking lives in the router rows; the tile hardwires its three live slots)")
		lines.append('            meip_in   => meip(' + hs + '),')
		if self.debug:
			# dbg_halted leaves a gateable domain, so it lands on _raw and passes the iso clamp with
			# every other tile output.
			lines.append('            dbg_haltreq      => dbg_haltreq(' + hs + '),')
			lines.append('            dbg_resethaltreq => dbg_resethaltreq(' + hs + '),')
			lines.append('            dbg_halted       => dbg_halted_raw(' + hs + '),')
		lines.append('            -- Outbound signals land on _raw and pass the iso clamps')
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
		lines.append("            -- The tile's TCM macro is on the ALWAYS-ON rail but rides its own native PGEN power-down whenever the domain gates, so tcm_pgen is a straight wire to ram0's PGEN pin")
		lines.append('            tcm_pgen  => pd_sleep(' + hs + '),')
		lines.append('            -- Retention strapped OFF from the ALWAYS-ON top: the macro RETN receiver is always-on, and an in-tile tie would be a dying-rail driver')
		lines.append("            tcm_retn  => '1',")
		lines.extend(self.tcmExtPortLines(h))
		lines.append('            -- MTCMOS domain controls (CPF hooks; see hart_tile.vhd)')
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
		lines = ["    -- The tile harts: each is a full core plus its own adddec and private TCM (RAM0 at 0x8000), reset to PC 0x0 to fetch the shared boot ROM through the arbiter, where the bootrom's mhartid dispatch parks them in WFI until hart 0 loads and ignites them over CLINT msip and the boot mailboxes.",
			"    -- Each tile is also an arbiter master, its sh_* ports mapping onto that master's slice of the flattened arb_* buses; hart_id is a port, each hart's a0 is brought out for the testbench, and sleep/flash/tcm_pgen ride their entity defaults because only hart 0 wires them."]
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
			'            -- Read-only TCM aperture port (window 0x%05X)' % self.apertures()[h],
			'            tcm_ext_req   => tcm_ext_req(' + hs + '),',
			'            tcm_ext_addr  => tcm_ext_addr,',
			'            tcm_ext_rdata => ' + rd + ',',
			'            tcm_ext_done  => ' + dn + ',',
		]

	def busComment(self, instKey, spec):
		name = spec['periph']
		ind = ' ' * 12
		if spec['comment'] is None:
			return []
		if spec['comment'] == 'plain':
			return [ind + '-- Memory Bus (arbiter slave side)']
		p = self.periph(name)
		slot = self.winSlot(name)
		addr = '0x%05X' % p.BaseAddress
		if spec['comment'] == 'slot':
			return [ind + '-- Memory Bus (arbiter slave side'
				+ ', window slot ' + str(slot) + ' @' + addr + ')']
		if spec['comment'] == 'i2c':
			return [ind + '-- Memory Bus (arbiter slave side'
					+ ', window slot ' + str(slot) + ' @' + addr
					+ '; rdata_out is COMBINATIONAL, registered by i2c_rdata_bridge)']
		if spec['comment'] == 'npu':
			return [ind + '-- Memory Bus Signals (arbiter slave side'
					+ ', window slot ' + str(slot) + ' @' + addr
					+ '; MabMmrQ is COMBINATIONAL, registered by the bridge)']
		raise Exception('unknown bus comment kind ' + str(spec['comment']))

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
		lines = self.busComment(instKey, spec)
		if spec['comment'] == 'i2c':
			# I2C.vhd port names, tab-aligned like the RTL
			en = self.shslv[name]['shim'] + '_sh_en_n'
			lines.append(ind + 'ClkMem\t\t\t=> mclk,')
			lines.append(ind + 'EnMemPeriph\t\t=> ' + en + ',')
			lines.append(ind + 'WEn\t\t\t\t=> sh_wen_n,')
			lines.append(ind + 'MABPart\t\t\t=> sh_addr(5 downto 0),')
			lines.append(ind + 'wdata\t\t\t=> sh_wdata,')
			lines.append(ind + 'rdata_out\t\t=> ' + self.rdataSignal(name) + ',')
			return lines
		if spec['comment'] == 'npu':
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
		if name in ('npu-component', 'npu-fabric-decls', 'npu-mux-decls',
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
		if name.startswith('evfab-comp:'):
			return self.emitEvfabCompPorts(name[len('evfab-comp:'):])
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

	header = []
	header.append('/* VestaRV: MCU top level (' + str(emitter.nHarts()) + (' hart' if emitter.nHarts() == 1 else ' harts') + ', MCU_MP)')
	header.append('   Fixed regions come from hdl_templates/MCU.template.vhd, the configuration-driven regions from python/generate.py and python/mcu_vhd.py.')
	header.append('   Generated on ' + generatedOnStamp() + ' by platform/common (make chip).')
	header.append('   Do not edit this file: edit the template or the emitter, then regenerate. */')
	header.append('')

	out = list(header)
	marker = re.compile(r'^\s*--@GEN:([A-Za-z0-9:_-]+)@\s*$')
	seen = set()
	for line in templateLines:
		m = marker.match(line)
		if m is None:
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
		# The Debug Module: entity ports, declarations and instance. All three emit nothing when
		# debug.enable is off. The same knob adds the JTAG port group, which becomes the last entity
		# port group and so carries the no-trailing-semicolon responsibility, with the DTM instance
		# and the OR-merge riding the debug-instance marker beside dm0.
		'dmi-ports', 'jtag-ports', 'debug-decls', 'debug-instance',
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
		# ... and the matching port declarations in the GPIO, UART and TIMER component declarations
		# those four instances bind through
		'evfab-comp:gpio', 'evfab-comp:uart', 'evfab-comp:timer',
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
		'npu-component', 'npu-fabric-decls', 'npu-mux-decls', 'npu-sleep-comment',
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
		'timer1-pad-decls', 'timer1-instance', 'mover-fabric-decls',
		'spi1-input-taps', 'uart1-input-muxes', 'gpio1-primary-planes',
		'gpio1-af1-planes', 'gpio2-timer-muxes', 'gpio2-primary-planes',
		'gpio3-af1-planes', 'gpio0-af-spread', 'gpio1-af-spread',
		'gpio2-af-spread', 'gpio3-af-spread', 'analog-tie-offs']
		# bus:npu0, i2c1, uart1, spi1 and timer1 live inside their instance side blocks
		+ ['bus:' + k for k in emitter.busSpecs if k not in ('npu0', 'i2c1', 'uart1', 'spi1', 'timer1')])
	if seen != expected:
		raise Exception('MCU.vhd emitter: template regions ' + str(sorted(seen))
			+ ' do not match the expected set ' + str(sorted(expected)))

	with open(outPath, 'w', newline='\n') as f:
		f.write('\n'.join(out))

	print('VHDL MCU top-level saved to ' + outPath)
	return
