-- VestaRV: Castalia on the Digilent Nexys Video (xc7a200tsbg484-1)
-- The generated fpga_top of //verification/opensource_sim/fpga_castalia:fpga_top, which wraps the MCU.vhd of config/fpga_castalia.json: five harts, every peripheral, the NPU, and the debug module. Nothing is around it but the clocks, the reset, and the board's pins. Every chip pin goes straight to a board pin, so Vivado puts fpga_top's IOBUFs at the top level and no glue sits between a pad and the board.
--
-- CLOCKS. The board's 100 MHz oscillator goes through FpgaClkSource1 (implementations/fpga/synth/mmcm_1mhz.vhd) to the chip's HFXT input. The MMCM cascade's first stage gives 125 MHz and HfxtDiv divides it: 125 gives 1 MHz, the default. At 1 MHz every setup path has hundreds of nanoseconds of margin, so the build has only hold to repair; a faster clock has not been through timing on this part. The boot ROM's UART divisor is written for 24 MHz, so UART0 scales with the clock: 4800 baud at 1 MHz. LFXT comes from lfxt_gen at the ratio the benches give the two crystals, 1365.33 Hz at 1 MHz, through a clock buffer.
-- RESET. CPU_RESET and the MMCM's lock, released through a three-flop synchronizer on the chip clock. The chip's reset is that signal one clock later, which is the edge lfxt_gen starts on, so the chip and its LFXT leave reset together.
--
-- PINS.
--   SW0       P0.7 BOOT: up boots from the SPI flash, down starts the ROM monitor on UART0
--   LD0       P2.0 T0CMP0
--   LD1       pass_led, on while hart 0's a0 = 0xCAFEBABE
--   LD2-LD5   pass_harts(1) to pass_harts(4), the same flag for harts 1 to 4
--   LD6       P2.4 T1CMP0
--   LD7       P0.6 TRAP
--   J13       USB-UART, 8N1: P1.4 TX0 to the PC, P1.5 RX0 from the PC
--   Pmod JA   JTAG and UART1: JA1 TCK, JA2 TMS, JA3 TDI, JA4 TDO, JA7 TRSTn, JA8 P1.6 TX1, JA9 P1.7 RX1, JA10 P2.1 T0CMP1
--   Pmod JB   SPI flash on the top row: JB1 P0.0 CS_FLASH, JB2 P0.2 MOSI0, JB3 P0.1 MISO0, JB4 P0.3 SCK0
--             SPI1 on the bottom row: JB7 P1.0 CS1, JB8 P1.2 MOSI1, JB9 P1.1 MISO1, JB10 P1.3 SCK1
--   Pmod JC   JC1 P3.0 SDA0, JC2 P3.1 SCL0, JC3 P3.2 SDA1, JC4 P3.3 SCL1, JC7 to JC10 P3.4 to P3.7 DTP0 to DTP3
--   JXADC     P4.0 to P4.3 on pins 1 to 4, P4.4 to P4.7 on pins 7 to 10
-- P2.2, P2.3, P2.5 to P2.7, and P5.0 to P5.5 are left open. fpga_top ties P5.6 low and P5.7, PGOOD, high.

library ieee;
use ieee.std_logic_1164.all;

entity nexys_video_castalia is
	generic
	(
		-- HFXT is 125 MHz / HfxtDiv. 125 is 1 MHz; the divider stops at 128.
		HfxtDiv	: integer	:= 125
	);
	port
	(
		clk			: in	std_logic;	-- R4, 100 MHz
		cpu_resetn	: in	std_logic;	-- G4, CPU_RESET, active low
		sw0			: inout	std_logic;	-- E22, BOOT; the chip only reads it
		led0		: inout	std_logic;	-- T14, P2.0
		led1		: out	std_logic;	-- T15, hart 0 pass
		led2		: out	std_logic;	-- T16, hart 1 pass
		led3		: out	std_logic;	-- U16, hart 2 pass
		led4		: out	std_logic;	-- V15, hart 3 pass
		led5		: out	std_logic;	-- W16, hart 4 pass
		led6		: inout	std_logic;	-- W15, P2.4
		led7		: inout	std_logic;	-- Y13, TRAP
		uart_tx_in	: inout	std_logic;	-- V18, PC to board, RX0; the chip only reads it
		uart_rx_out	: inout	std_logic;	-- AA19, board to PC, TX0
		ja			: inout	std_logic_vector(7 downto 0);	-- Pmod JA pins 1 to 4 and 7 to 10
		jb			: inout	std_logic_vector(7 downto 0);	-- Pmod JB
		jc			: inout	std_logic_vector(7 downto 0);	-- Pmod JC
		jxadc		: inout	std_logic_vector(7 downto 0)	-- Pmod JXADC, as digital I/O
	);
end nexys_video_castalia;

architecture rtl of nexys_video_castalia is

	signal clk_hfxt		: std_logic;
	signal locked		: std_logic;
	signal rst_sync		: std_logic_vector(2 downto 0) := (others => '0');
	signal resetn		: std_logic;
	signal in_reset		: std_logic;
	signal chip_resetn	: std_logic := '0';
	signal lfxt_q		: std_logic;
	signal clk_lfxt		: std_logic;
	signal tdo			: std_logic;
	signal pass_harts	: std_logic_vector(4 downto 1);

begin

	-- The MMCM is never reset: CPU_RESET resets the chip, and the clock keeps running under it.
	clk_src : entity work.FpgaClkSource1
		generic map
		(
			ClkInPeriod => 10.0,
			Mult        => 10.0,
			DivIn       => 1,
			DivCascade  => 8,
			DivOut      => HfxtDiv
		)
		port map
		(
			ClkIn  => clk,
			Resetn => '1',
			ClkOut => clk_hfxt,
			Locked => locked
		);

	process (clk_hfxt, cpu_resetn, locked)
	begin
		if cpu_resetn = '0' or locked = '0' then
			rst_sync <= (others => '0');
		elsif rising_edge(clk_hfxt) then
			rst_sync <= rst_sync(1 downto 0) & '1';
		end if;
	end process;

	resetn <= rst_sync(2);
	in_reset <= not resetn;

	process (clk_hfxt, resetn)
	begin
		if resetn = '0' then
			chip_resetn <= '0';
		elsif rising_edge(clk_hfxt) then
			chip_resetn <= '1';
		end if;
	end process;

	lfxt_src : entity work.lfxt_gen
		port map
		(
			Clk     => clk_hfxt,
			InReset => in_reset,
			Lfxt    => lfxt_q
		);

	-- LFXT clocks flops inside the chip, so it enters the clock network here.
	lfxt_buf : entity work.ClkBuf
		port map
		(
			ClkIn  => lfxt_q,
			ClkOut => clk_lfxt
		);

	chip : entity work.fpga_top
		port map
		(
			clk_hfxt   => clk_hfxt,
			clk_lfxt   => clk_lfxt,
			resetn     => chip_resetn,
			pass_led   => led1,
			pass_harts => pass_harts,
			tck => ja(0), tms => ja(1), tdi => ja(2), tdo => tdo, trstn => ja(4),
			p0_0 => jb(0), p0_1 => jb(2), p0_2 => jb(1), p0_3 => jb(3), p0_6 => led7, p0_7 => sw0,
			p1_0 => jb(4), p1_1 => jb(6), p1_2 => jb(5), p1_3 => jb(7), p1_4 => uart_rx_out, p1_5 => uart_tx_in, p1_6 => ja(5), p1_7 => ja(6),
			p2_0 => led0, p2_1 => ja(7), p2_2 => open, p2_3 => open, p2_4 => led6, p2_5 => open, p2_6 => open, p2_7 => open,
			p3_0 => jc(0), p3_1 => jc(1), p3_2 => jc(2), p3_3 => jc(3), p3_4 => jc(4), p3_5 => jc(5), p3_6 => jc(6), p3_7 => jc(7),
			p4_0 => jxadc(0), p4_1 => jxadc(1), p4_2 => jxadc(2), p4_3 => jxadc(3), p4_4 => jxadc(4), p4_5 => jxadc(5), p4_6 => jxadc(6), p4_7 => jxadc(7),
			p5_0 => open, p5_1 => open, p5_2 => open, p5_3 => open, p5_4 => open, p5_5 => open
		);

	ja(3) <= tdo;
	led2 <= pass_harts(1);
	led3 <= pass_harts(2);
	led4 <= pass_harts(3);
	led5 <= pass_harts(4);

end rtl;
