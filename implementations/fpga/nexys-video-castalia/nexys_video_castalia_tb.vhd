-- VestaRV: flash boot bench for nexys_video_castalia, through the board's pins
-- The board as it powers up with SW0 up and a program in the SPI flash on Pmod JB, and nothing on the other connectors: hart 0 runs the boot ROM, which wakes the flash, loads the image, and runs it, and the verdict is LD1, the LED on pass_led. The payload is the rv32ui-p-simple ISA test, which passes by writing 0xCAFEBABE to a0.
-- It is :boot of //implementations/fpga/nexys-video-1hart with the whole chip in place of the one-hart cut: five harts, the LFXT generator, and the JTAG pins at the levels the constraints pull them to.
-- Every board pin carries the pull the constraints give it: TCK and TRSTn low, so the debug transport stays in reset as it does with no probe attached; TMS, TDI, RX1, the SPI chip selects and MISOs, and the I2C buses high. TX and RX of UART0 idle high. The rest are low.
-- Fails on LD7, the TRAP pin, or on a UART start bit on TX0: TX idles high from reset, and only the ROM monitor transmits. Two milliseconds after LD1 the bench reports the pass LEDs of harts 1 to 4, which this payload does not start, and ends the run.
library ieee;
use ieee.std_logic_1164.all;
use std.env.all;

entity nexys_video_castalia_tb is
end nexys_video_castalia_tb;

architecture behavior of nexys_video_castalia_tb is

	constant FLASH_IMAGE : string(1 to 29) := "fpga_bringup_flashpayload.rcf";

	signal clk        : std_logic := '0';
	signal cpu_resetn : std_logic := '1';

	signal sw0, led0, led6, led7            : std_logic;
	signal led1, led2, led3, led4, led5     : std_logic;
	signal uart_tx_in, uart_rx_out          : std_logic;
	signal ja, jb, jc, jxadc                : std_logic_vector(7 downto 0);

	signal flash_reset, flash_awake : std_logic;
	signal released    : boolean := false;
	signal MonitorSeen : boolean := false;

begin

	-- The board oscillator. The clock source's simulation model does not read it; it toggles so that the pin is not left at a constant in a waveform.
	clk <= not clk after 5 ns;

	-- The board's own levels. BOOT is strapped high: SW0 up.
	sw0 <= '1';
	led0 <= 'L'; led6 <= 'L'; led7 <= 'L';
	uart_tx_in <= 'H'; uart_rx_out <= 'H';
	ja <= "LHLLLHHL";		-- 7 T0CMP1, 6 RX1, 5 TX1, 4 TRSTn, 3 TDO, 2 TDI, 1 TMS, 0 TCK
	jb <= "LHLHLHLH";		-- 7 SCK1, 6 MISO1, 5 MOSI1, 4 CS1, 3 SCK0, 2 MISO0, 1 MOSI0, 0 CS_FLASH
	jc <= "LLLLHHHH";		-- 7 to 4 DTP3 to DTP0, 3 SCL1, 2 SDA1, 1 SCL0, 0 SDA0
	jxadc <= (others => 'L');

	dut: entity work.nexys_video_castalia
		port map (
			clk => clk, cpu_resetn => cpu_resetn, sw0 => sw0,
			led0 => led0, led1 => led1, led2 => led2, led3 => led3, led4 => led4, led5 => led5, led6 => led6, led7 => led7,
			uart_tx_in => uart_tx_in, uart_rx_out => uart_rx_out,
			ja => ja, jb => jb, jc => jc, jxadc => jxadc
		);

	flash_reset <= not cpu_resetn;
	flash: entity work.serial_flash
		generic map (
			ProgramAddress       => 16#0000#,
			RamSizeBytes         => 16#8100#,
			SwapBytesIn32BitWord => false
		)
		port map (
			CSb => to_X01(jb(0)), SPCLK => to_X01(jb(3)), MOSI => to_X01(jb(1)), MISO => jb(2),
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
			report "===== NEXYS VIDEO CASTALIA FLASH BOOT FAILED =====" severity failure;
		end if;
		report "TIMELINE LD1 (pass_led) on";
		wait for 2 ms;
		report "TIMELINE LD2 to LD5 (pass_harts 1 to 4) = " &
			std_logic'image(led2) & std_logic'image(led3) & std_logic'image(led4) & std_logic'image(led5) &
			", LD7 (TRAP) = " & std_logic'image(to_X01(led7));
		report "===== NEXYS VIDEO CASTALIA FLASH BOOT PASSED =====";
		finish;
	end process;

end behavior;
