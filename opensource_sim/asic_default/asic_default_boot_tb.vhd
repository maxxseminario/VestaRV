-- VestaRV: single-hart boot testbench
-- Boots the MCU from ROM into its Forth monitor and checks the banner on UART0
-- No flash image is needed because the boot pin stays low
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library work;
use work.macros.all;
use work.constants.all;
use work.MemoryMap.all;
use work.tb_defs.all;
use work.TestBenchLibrary.all;

entity asic_default_boot_tb is
end asic_default_boot_tb;

architecture behavior of asic_default_boot_tb is

    -- === Constants ===
    -- Clock periods
    constant clk_hfxt_delay : time := (0.5 sec) / 24000000;
    constant clk_lfxt_delay : time := (0.5 sec) / 32768;
    constant clk_hfxt_period : time := clk_hfxt_delay * 2;
    constant clk_lfxt_period : time := clk_lfxt_delay * 2;

    -- UART timing
    constant baudratePeriodROM : time := (1 sec) / 115200;
    constant StringTotalLength	: natural := 500;

    -- === Signal declarations ===
    -- Crystal clocks
    signal clk_hfxt : std_logic := '0';
    signal clk_lfxt : std_logic := '0';

    -- Pads, pulled weakly low so that undriven pads have a level
    signal resetn_pad : std_logic := '1';
    signal prt1 : std_logic_vector(7 downto 0) := (others => 'L');
    signal prt2 : std_logic_vector(7 downto 0) := (others => 'L');
    signal prt3 : std_logic_vector(7 downto 0) := (others => 'L');
    signal prt4 : std_logic_vector(7 downto 0) := (others => 'L');

    -- Pad signals of the chip
    signal prt1_in : std_logic_vector(7 downto 0);
    signal prt1_out : std_logic_vector(7 downto 0);
    signal prt1_dir : std_logic_vector(7 downto 0);
    signal prt1_ren : std_logic_vector(7 downto 0);
    signal prt2_in : std_logic_vector(7 downto 0);
    signal prt2_out : std_logic_vector(7 downto 0);
    signal prt2_dir : std_logic_vector(7 downto 0);
    signal prt2_ren : std_logic_vector(7 downto 0);
    signal prt3_in : std_logic_vector(7 downto 0);
    signal prt3_out : std_logic_vector(7 downto 0);
    signal prt3_dir : std_logic_vector(7 downto 0);
    signal prt3_ren : std_logic_vector(7 downto 0);
    signal prt4_in : std_logic_vector(7 downto 0);
    signal prt4_out : std_logic_vector(7 downto 0);
    signal prt4_dir : std_logic_vector(7 downto 0);
    signal prt4_ren : std_logic_vector(7 downto 0);
    signal resetn_out : std_logic;
    signal resetn_dir : std_logic;
    signal resetn_ren : std_logic;
    signal resetn_in : std_logic;

    -- These two ports have no pads here
    signal prt5_in  : std_logic_vector(7 downto 0);
    signal prt5_out : std_logic_vector(7 downto 0);
    signal prt5_dir : std_logic_vector(7 downto 0);
    signal prt5_ren : std_logic_vector(7 downto 0);

    signal prt6_in  : std_logic_vector(7 downto 0);
    signal prt6_out : std_logic_vector(7 downto 0);
    signal prt6_dir : std_logic_vector(7 downto 0);
    signal prt6_ren : std_logic_vector(7 downto 0);

    -- Text received from the UART
    signal TXing		: std_logic := '0';
    signal TXStr		: string(1 to StringTotalLength) := (others => nul);

    -- Set when the boot message is right
    signal AllTestsPassed	: boolean := true;

    -- Flash and boot pins
    signal CS_FLASH		: std_logic;
    signal MISO0		: std_logic := '0';
    signal MOSI0		: std_logic;
    signal SCK0			: std_logic;
    signal TRAP			: std_logic;
    signal BOOT			: std_logic := '0';

    -- UART lines of the monitor
    signal TX0			: std_logic;
    signal RX0			: std_logic := '1';

    -- === Component declaration ===
    component MCU
        port (

            -- Reset pad
            resetn_in	: in	std_logic;
            resetn_out	: out	std_logic;
            resetn_dir	: out	std_logic;
            resetn_ren	: out	std_logic;

            -- GPIO ports
            prt1_in		    : in	std_logic_vector(7 downto 0);
            prt1_out		: out	std_logic_vector(7 downto 0);
            prt1_dir		: out	std_logic_vector(7 downto 0);
            prt1_ren		: out	std_logic_vector(7 downto 0);

            prt2_in		    : in	std_logic_vector(7 downto 0);
            prt2_out		: out	std_logic_vector(7 downto 0);
            prt2_dir		: out	std_logic_vector(7 downto 0);
            prt2_ren		: out	std_logic_vector(7 downto 0);

            prt3_in		    : in	std_logic_vector(7 downto 0);
            prt3_out		: out	std_logic_vector(7 downto 0);
            prt3_dir		: out	std_logic_vector(7 downto 0);
            prt3_ren		: out	std_logic_vector(7 downto 0);

            prt4_in		    : in	std_logic_vector(7 downto 0);
            prt4_out		: out	std_logic_vector(7 downto 0);
            prt4_dir		: out	std_logic_vector(7 downto 0);
            prt4_ren		: out	std_logic_vector(7 downto 0);

            prt5_in		    : in	std_logic_vector(7 downto 0);
            prt5_out		: out	std_logic_vector(7 downto 0);
            prt5_dir		: out	std_logic_vector(7 downto 0);
            prt5_ren		: out	std_logic_vector(7 downto 0);

            prt6_in		    : in	std_logic_vector(7 downto 0);
            prt6_out		: out	std_logic_vector(7 downto 0);
            prt6_dir		: out	std_logic_vector(7 downto 0);
            prt6_ren		: out	std_logic_vector(7 downto 0)
        );
    end component;

begin

    -- === Clocks and pad routing ===
    -- High-frequency crystal
    ProcClkHFXT: process
    begin
        clk_hfxt <= '0';
        wait for clk_hfxt_period / 2;
        clk_hfxt <= '1';
        wait for clk_hfxt_period / 2;
    end process;

    -- Low-frequency crystal
    ProcClkLFXT: process
    begin
        clk_lfxt <= '0';
        wait for clk_lfxt_period / 2;
        clk_lfxt <= '1';
        wait for clk_lfxt_period / 2;
    end process;

    -- Crystal pads
    prt1(pnum_gpio0_hfxt) <= clk_hfxt;
    prt1(pnum_gpio0_lfxt) <= clk_lfxt;

    -- Boot pin
    prt1(pnum_gpio0_boot) <= BOOT;

    -- Flash and trap pins
    CS_FLASH <= prt1(pnum_gpio0_cs_flash);
    prt1(pnum_gpio0_miso) <= MISO0;
    MOSI0 <= prt1(pnum_gpio0_mosi);
    SCK0 <= prt1(pnum_gpio0_spi_clk);
    TRAP <= prt1(pnum_gpio0_trap);

    -- UART0 pins
    TX0 <= prt2(pnum_gpio1_tx0);
    prt2(pnum_gpio1_rx0) <= RX0;

    -- === Verdict ===
    -- Checks the banner; a chip that never boots prints no verdict
    ProcReceiveFromTX: process
        variable str : string(1 to StringTotalLength) := (others => nul);
        variable len : natural;
    begin
        len := 21;
        UartReceiveStringFromTX(baudratePeriodROM, len, TX0, TXing, str);
        TXStr <= str;
        wait for clk_hfxt_period;

        if str(1 to len) = "myshkin rv4th-rom!" & lf & lf & ">" then
            report "Single-hart MCU booted to the Forth prompt. Received: " & str(1 to len);
        else
            report "Error: received incorrect boot string from MCU: " & str(1 to len) severity error;
            AllTestsPassed <= false;
        end if;

        wait for 10 * clk_hfxt_period;
        if AllTestsPassed then
            report "===== ASIC_DEFAULT BOOT PASSED =====";
        else
            report "===== ASIC_DEFAULT BOOT FAILED =====" severity error;
        end if;
        wait;
    end process;

    -- === Reset ===
    -- Resets the chip once, with the ROM monitor selected
    ProcMainTest: process
    begin
        BOOT <= '0';
        RX0 <= '1';

        resetn_pad <= '1';
        wait for 1 us;
        wait until rising_edge(clk_hfxt);
        wait for clk_hfxt_delay / 2.3;
        resetn_pad <= '0';
        wait for 100 us;
        wait until rising_edge(clk_hfxt);
        wait for clk_hfxt_delay / 2.3;
        resetn_pad <= '1';

        wait;
    end process;

    -- === Device under test ===
    -- MCU
    dut: MCU
    port map (
        -- Reset pad
        resetn_in	=> resetn_in,
        resetn_out	=> resetn_out,
        resetn_dir	=> resetn_dir,
        resetn_ren	=> resetn_ren,

        prt1_in		=> prt1_in,
        prt1_out	=> prt1_out,
        prt1_dir	=> prt1_dir,
        prt1_ren	=> prt1_ren,

        prt2_in		=> prt2_in,
        prt2_out	=> prt2_out,
        prt2_dir	=> prt2_dir,
        prt2_ren	=> prt2_ren,

        prt3_in		=> prt3_in,
        prt3_out	=> prt3_out,
        prt3_dir	=> prt3_dir,
        prt3_ren	=> prt3_ren,

        prt4_in		=> prt4_in,
        prt4_out	=> prt4_out,
        prt4_dir	=> prt4_dir,
        prt4_ren	=> prt4_ren,

        prt5_in		=> prt5_in,
        prt5_out	=> prt5_out,
        prt5_dir	=> prt5_dir,
        prt5_ren	=> prt5_ren,

        prt6_in		=> prt6_in,
        prt6_out	=> prt6_out,
        prt6_dir	=> prt6_dir,
        prt6_ren	=> prt6_ren
    );

    -- Ports without pads are held low
    prt5_in <= (others => '0');
    prt6_in <= (others => '0');

    -- === Pads ===
    -- Reset pad
    reset_pad: entity work.PDUW16SDGZ_G
    port map (
        I	=> resetn_out,
        OEN	=> resetn_dir,
        REN	=> resetn_ren,
        PAD	=> resetn_pad,
        C	=> resetn_in
    );

    -- Port 1 pads
    pad_prt1_gen: for i in 7 downto 0 generate
        pad_p1: entity work.PDUW16SDGZ_G
        port map (
            I	=> prt1_out(i),
            OEN	=> prt1_dir(i),
            REN	=> prt1_ren(i),
            PAD	=> prt1(i),
            C	=> prt1_in(i)
        );
    end generate;

    -- Port 2 pads
    pad_prt2_gen: for i in 7 downto 0 generate
        pad_p2: entity work.PDUW16SDGZ_G
        port map (
            I	=> prt2_out(i),
            OEN	=> prt2_dir(i),
            REN	=> prt2_ren(i),
            PAD	=> prt2(i),
            C	=> prt2_in(i)
        );
    end generate;

    -- Port 3 pads
    pad_prt3_gen: for i in 7 downto 0 generate
        pad_p3: entity work.PDUW16SDGZ_G
        port map (
            I	=> prt3_out(i),
            OEN	=> prt3_dir(i),
            REN	=> prt3_ren(i),
            PAD	=> prt3(i),
            C	=> prt3_in(i)
        );
    end generate;

    -- Port 4 pads
    pad_prt4_gen: for i in 7 downto 0 generate
        pad_p4: entity work.PDUW16SDGZ_G
        port map (
            I	=> prt4_out(i),
            OEN	=> prt4_dir(i),
            REN	=> prt4_ren(i),
            PAD	=> prt4(i),
            C	=> prt4_in(i)
        );
    end generate;

end behavior;
