-- VestaRV: flash boot bench for nexys_video_1hart, through the board's pins
-- The board as it powers up with SW0 up and a program in the SPI flash on Pmod JB: the boot ROM wakes the flash, loads the image, and runs it, and the verdict is LD1, the LED on pass_led. The payload is the rv32ui-p-simple ISA test, which passes by writing 0xCAFEBABE to a0.
-- It is :fpga_top_flash_boot of //implementations/fpga/bringup one level out: that bench proves the generated fpga_top, this one proves the board top around it, which is the clock source, the reset synchronizer, and the pin wiring the constraints assign.
-- Every board pin carries the pull the board gives it: CS and MISO high, as the constraints set them, TX and RX high as an idle UART line is, and the rest low. The clock is the simulation model of FpgaClkSource1, at the board top's default HFXT rate, 1 MHz.
-- Fails on LD7, the TRAP pin, or on a UART start bit on TX0: TX idles high from reset, and only the ROM monitor transmits. The bench ends the run on its verdict.
library ieee;
use ieee.std_logic_1164.all;
use std.env.all;

entity nexys_video_1hart_tb is
end nexys_video_1hart_tb;

architecture behavior of nexys_video_1hart_tb is

	constant FLASH_IMAGE : string(1 to 29) := "fpga_bringup_flashpayload.rcf";

	signal clk        : std_logic := '0';
	signal cpu_resetn : std_logic := '1';

	signal sw0, led0, led7       : std_logic;
	signal led1                  : std_logic;
	signal uart_tx_in, uart_rx_out : std_logic;
	signal jb_cs_n, jb_mosi, jb_miso, jb_sck : std_logic;

	signal flash_reset, flash_awake : std_logic;
	signal released    : boolean := false;
	signal MonitorSeen : boolean := false;

begin

	-- The board oscillator. The clock source's simulation model does not read it; it toggles so that the pin is not left at a constant in a waveform.
	clk <= not clk after 5 ns;

	-- The board's own levels. BOOT is strapped high: SW0 up.
	sw0 <= '1';
	led0 <= 'L'; led7 <= 'L';
	uart_tx_in <= 'H'; uart_rx_out <= 'H';
	jb_cs_n <= 'H'; jb_miso <= 'H'; jb_mosi <= 'L'; jb_sck <= 'L';

	dut: entity work.nexys_video_1hart
		port map (
			clk => clk, cpu_resetn => cpu_resetn, sw0 => sw0, led0 => led0, led1 => led1, led7 => led7,
			uart_tx_in => uart_tx_in, uart_rx_out => uart_rx_out,
			jb_cs_n => jb_cs_n, jb_mosi => jb_mosi, jb_miso => jb_miso, jb_sck => jb_sck
		);

	flash_reset <= not cpu_resetn;
	flash: entity work.serial_flash
		generic map (
			ProgramAddress       => 16#0000#,
			RamSizeBytes         => 16#8100#,
			SwapBytesIn32BitWord => false
		)
		port map (
			CSb => to_X01(jb_cs_n), SPCLK => to_X01(jb_sck), MOSI => to_X01(jb_mosi), MISO => jb_miso,
			mem_reset => flash_reset, awake => flash_awake, RAM_FILE_PATH => FLASH_IMAGE
		);

	-- CPU_RESET is pressed and released: serial_flash.vhd loads its image on the RISING edge of mem_reset, which a reset held from time zero never produces.
	ProcReset: process
	begin
		wait for 1 us;
		cpu_resetn <= '0';
		wait for 100 us;
		cpu_resetn <= '1';
		released <= true;
		wait;
	end process;

	-- A UART start bit: TX falls after it has idled high.
	ProcMonitor: process
	begin
		wait until released;
		if to_X01(uart_rx_out) /= '1' then
			wait until to_X01(uart_rx_out) = '1';
		end if;
		wait until to_X01(uart_rx_out) = '0';
		report "Error: UART0 TX (J13) sent a start bit: the ROM fell back to the monitor" severity error;
		MonitorSeen <= true;
		wait;
	end process;

	ProcVerdict: process
	begin
		wait until released;
		wait until led1 = '1' or to_X01(led7) = '1' or MonitorSeen;
		if to_X01(led7) = '1' then
			report "Error: TRAP (LD7) asserted" severity error;
		end if;
		if led1 /= '1' then
			report "===== NEXYS VIDEO 1-HART FLASH BOOT FAILED =====" severity failure;
		end if;
		report "TIMELINE LD1 (pass_led) on";
		report "===== NEXYS VIDEO 1-HART FLASH BOOT PASSED =====";
		finish;
	end process;

end behavior;
