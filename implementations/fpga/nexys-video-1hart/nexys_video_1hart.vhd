-- VestaRV: the fpga_default chip on the Digilent Nexys Video (xc7a200tsbg484-1)
-- The generated fpga_top of //implementations/fpga/bringup:fpga_top, one rv32imac hart, with nothing around it but the clock, the reset, and the board's pins. Every chip pin goes straight to a board pin, so Vivado puts fpga_top's IOBUFs at the top level and no glue sits between a pad and the board.
--
-- CLOCK. The board's 100 MHz oscillator goes through FpgaClkSource1 (implementations/fpga/synth/mmcm_1mhz.vhd) to the chip's HFXT input. The MMCM cascade's first stage gives 125 MHz and HfxtDiv divides it: 125 gives 1 MHz, the default. At 1 MHz every setup path has hundreds of nanoseconds of margin, so the build has only hold to meet; a faster clock has not been through timing on this part. The boot ROM's UART divisor is written for 24 MHz, so UART0 scales with the clock: 4800 baud at 1 MHz. LFXT is tied low; the boot ROM selects it for SMCLK after a flash boot, so a flash-booted program that needs SMCLK selects HFXT again.
-- RESET. CPU_RESET and the MMCM's lock, released through a three-flop synchronizer on the chip clock.
--
-- PINS.
--   SW0       P0.7 BOOT: up boots from the SPI flash, down starts the ROM monitor on UART0
--   LD0       P2.0 T0CMP0, the pin the firmware headers call P3.0: the LED of blinky and slowblink
--   LD1       pass_led, on while a0 = 0xCAFEBABE
--   LD7       P0.6 TRAP
--   J13       USB-UART, 8N1: P1.4 TX0 to the PC, P1.5 RX0 from the PC
--   Pmod JB   SPI flash on the top row: JB1 P0.0 CS_FLASH, JB2 P0.2 MOSI0, JB3 P0.1 MISO0, JB4 P0.3 SCK0
-- The other bonded pins are left open.

library ieee;
use ieee.std_logic_1164.all;

entity nexys_video_1hart is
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
		led1		: out	std_logic;	-- T15, pass_led
		led7		: inout	std_logic;	-- Y13, TRAP
		uart_tx_in	: inout	std_logic;	-- V18, PC to board, RX0; the chip only reads it
		uart_rx_out	: inout	std_logic;	-- AA19, board to PC, TX0
		jb_cs_n		: inout	std_logic;	-- V9, JB1
		jb_mosi		: inout	std_logic;	-- V8, JB2
		jb_miso		: inout	std_logic;	-- V7, JB3
		jb_sck		: inout	std_logic	-- W7, JB4
	);
end nexys_video_1hart;

architecture rtl of nexys_video_1hart is

	signal clk_hfxt	: std_logic;
	signal locked	: std_logic;
	signal rst_sync	: std_logic_vector(2 downto 0) := (others => '0');
	signal resetn	: std_logic;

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

	chip : entity work.fpga_top
		port map
		(
			clk_hfxt => clk_hfxt,
			clk_lfxt => '0',
			resetn   => resetn,
			pass_led => led1,
			p0_0 => jb_cs_n, p0_1 => jb_miso, p0_2 => jb_mosi, p0_3 => jb_sck, p0_6 => led7, p0_7 => sw0,
			p1_0 => open, p1_1 => open, p1_2 => open, p1_3 => open, p1_4 => uart_rx_out, p1_5 => uart_tx_in, p1_6 => open, p1_7 => open,
			p2_0 => led0, p2_1 => open, p2_2 => open, p2_3 => open, p2_4 => open, p2_5 => open, p2_6 => open, p2_7 => open,
			p3_0 => open, p3_1 => open, p3_2 => open, p3_3 => open, p3_4 => open, p3_5 => open, p3_6 => open, p3_7 => open
		);

end rtl;
