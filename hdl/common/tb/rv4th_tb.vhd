-- VestaRV: four-hart core testbench
-- Boots the MCU into its ROM Forth monitor and checks replies on UART0
-- One process sends commands, another grades the replies, in lockstep

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library work;
use work.macros.all;  
use work.constants.all;
use work.MemoryMap.all;
use work.tb_defs.all;
use work.TestBenchLibrary.all;

-- False skips the clock measurement, which takes most of the run time
entity rv4th_tb is
    generic (
        CLK_MEASURE : boolean := true
    );
end rv4th_tb;

architecture behavior of rv4th_tb is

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

    -- Transfers in progress and the last text received
    signal TXing		: std_logic := '0';
    signal RXing		: std_logic := '0';
    signal TXStr		: string(1 to StringTotalLength) := (others => nul);

    -- Handshake between the sender and the checker
    signal ReceivedSync	: std_logic := '0';
    signal SentSync		: std_logic := '0';

    -- Cleared by the first failed test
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

    -- === UART helper ===
    -- Send a command one character at a time with a pause after each
    -- Keep the pause: the monitor has no flow control and drops fast characters
    procedure UartSendCmdPaced
    (
        constant baudratePeriod : in    time;
        signal   RX             : out   std_logic;
        signal   RXing          : out   std_logic;

        -- A constant, so that a string literal is allowed
        constant Cmd            : in    string
    ) is
        variable ch : string(1 to 1);
    begin
        for i in Cmd'range loop
            ch(1) := Cmd(i);
            UartSendStrNToRX(baudratePeriod, 1, RX, RXing, ch);
            wait for baudratePeriod * 16;
        end loop;
    end procedure;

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

    -- === Reply checker ===
    -- Receives each reply and compares it with the expected text
    ProcReceiveFromTX: process
        variable str : string(1 to StringTotalLength) := (others => nul);
        variable len : natural;
    begin
        -- Boot message
        len := 21;
        UartReceiveStringFromTX(baudratePeriodROM, len, TX0, TXing, str);
        TXStr <= str;
        wait for clk_hfxt_period;

        if str(1 to len) = "myshkin rv4th-rom!" & lf & lf & ">" then
            report "MCU has booted to the forth prompt correctly. Received: " & str(1 to len);
        else
            report "Error: received incorrect boot string from MCU: " & str(1 to len) severity error;
            AllTestsPassed <= false;
        end if;
        ReceivedSync <= '1';
        wait for clk_hfxt_period;
        ReceivedSync <= '0';

        -- Memory write
        UartReceiveStringFromTXUntil(baudratePeriodROM, '>', TX0, TXing, str);
        TXStr <= str;
        wait for clk_hfxt_period;
        if str(1 to 16) = "123 0x04C00 !" & lf & lf & ">" then
            report "First write command response correct: " & str(1 to 16);
        else
            report "Error: incorrect first write response: " & str(1 to 16) severity error;
            AllTestsPassed <= false;
        end if;
        ReceivedSync <= '1';
        wait for clk_hfxt_period;
        ReceivedSync <= '0';

        -- Memory read
        UartReceiveStringFromTXUntil(baudratePeriodROM, '>', TX0, TXing, str);
        TXStr <= str;
        wait for clk_hfxt_period;
        if str(1 to 18) = "0x04C00 @ ." & lf & "123 " & lf & ">" then
            report "First read command response correct: " & str(1 to 18);
        else
            report "Error: incorrect first read response: " & str(1 to 18) severity error;
            AllTestsPassed <= false;
        end if;
        ReceivedSync <= '1';
        wait for clk_hfxt_period;
        ReceivedSync <= '0';

        -- Clock measurement: reported, not checked, because it is only a measurement
        if CLK_MEASURE then
            wait for 100 ms;
            UartReceiveStringFromTXUntil(baudratePeriodROM, '>', TX0, TXing, str);
            TXStr <= str;
            wait for clk_hfxt_period;
            report "Measured MCLK frequency: " & str(1 to 50);
            ReceivedSync <= '1';
            wait for clk_hfxt_period;
            ReceivedSync <= '0';
        end if;

        -- Multiply
        len := 27;
        UartReceiveStringFromTX(baudratePeriodROM, len, TX0, TXing, str);
        TXStr <= str;
        wait for clk_hfxt_period;
        if str(1 to 27) = "-500 75689 * ." & lf & "-37844500 " & lf & ">" then
            report "Multiply command response correct: " & str(1 to 27);
        else
            report "Error: incorrect multiply response: " & str(1 to 27) severity error;
            AllTestsPassed <= false;
        end if;
        ReceivedSync <= '1';
        wait for clk_hfxt_period;
        ReceivedSync <= '0';

        -- Define a new word, then run it
        UartReceiveStringFromTXUntil(baudratePeriodROM, '>', TX0, TXing, str);
        TXStr <= str;
        wait for clk_hfxt_period;
        if str(1 to 15) = ": sq dup * ;" & lf & lf & ">" then
            report "User word defined: " & str(1 to 15);
        else
            report "Error: incorrect definition response: " & str(1 to 15) severity error;
            AllTestsPassed <= false;
        end if;
        ReceivedSync <= '1';
        wait for clk_hfxt_period;
        ReceivedSync <= '0';

        UartReceiveStringFromTXUntil(baudratePeriodROM, '>', TX0, TXing, str);
        TXStr <= str;
        wait for clk_hfxt_period;
        if str(1 to 12) = "7 sq ." & lf & "49 " & lf & ">" then
            report "User word executed correctly: " & str(1 to 12);
        else
            report "Error: incorrect user-word result: " & str(1 to 12) severity error;
            AllTestsPassed <= false;
        end if;
        ReceivedSync <= '1';
        wait for clk_hfxt_period;
        ReceivedSync <= '0';

        -- Store a jump-to-self instruction in RAM
        len := 16;
        UartReceiveStringFromTX(baudratePeriodROM, len, TX0, TXing, str);
        TXStr <= str;
        wait for clk_hfxt_period;
        if str(1 to 16) = "0x6F 0x8200 !" & lf & lf & ">" then
            report "RAM-write instruction stored correctly: " & str(1 to 16);
        else
            report "Error: incorrect RAM-write response: " & str(1 to 16) severity error;
            AllTestsPassed <= false;
        end if;
        ReceivedSync <= '1';
        wait for clk_hfxt_period;
        ReceivedSync <= '0';

        -- Jump to it: the prompt never returns, so read a fixed number of characters
        len := 13;
        UartReceiveStringFromTX(baudratePeriodROM, len, TX0, TXing, str);
        TXStr <= str;
        wait for clk_hfxt_period;
        if str(1 to 13) = "0x8200 call0" & lf then
            report "call0 command echoed correctly; CPU should now be looping in RAM at 0x8200: " & str(1 to 13);
        else
            report "Error: incorrect call0 echo: " & str(1 to 13) severity error;
            AllTestsPassed <= false;
        end if;

        -- The monitor must stay silent now
        wait for 2 ms;
        if TXing = '1' then
            report "Error: MCU is still transmitting after call0; CPU did not jump to RAM" severity error;
            AllTestsPassed <= false;
        else
            report "MCU silent after call0 -- CPU jumped to RAM as expected.";
        end if;
        ReceivedSync <= '1';
        wait for clk_hfxt_period;
        ReceivedSync <= '0';

        -- Verdict
        if AllTestsPassed then
            report "===== ALL FORTH TESTS PASSED =====" severity note;
        else
            report "===== SOME TESTS FAILED =====" severity error;
        end if;

        wait;
    end process;

    -- === Test sequence ===
    -- Resets the chip, then sends each command and waits for its check
    ProcMainTest: process
    begin
        -- Boot from ROM
        BOOT <= '0';

        -- UART idle
        RX0 <= '1';

        -- Reset sequence
        resetn_pad <= '1';
        wait for 1 us;
        wait until rising_edge(clk_hfxt);
        wait for clk_hfxt_delay / 2.3;
        resetn_pad <= '0';
        wait for 100 us;
        wait until rising_edge(clk_hfxt);
        wait for clk_hfxt_delay / 2.3;
        resetn_pad <= '1';

        -- Boot message
        report "Test 1.1: Check MCU boots to Forth prompt";
        wait until ReceivedSync = '1';
        wait for 3 ms;

        -- Memory write and read
        report "Test 1.2: Memory write and read test";

        report "Sending first write command: 123 0x04C00 !";
        UartSendCmdPaced(baudratePeriodROM, RX0, RXing, "123 0x04C00 !" & lf);
        SentSync <= '1';
        wait for clk_hfxt_period;
        SentSync <= '0';
        wait until ReceivedSync = '1';

        report "Sending second write command: 124 0x04D00 ! (DISABLED)";

        report "Sending first read command: 0x04C00 @ .";
        UartSendCmdPaced(baudratePeriodROM, RX0, RXing, "0x04C00 @ ." & lf);
        SentSync <= '1';
        wait for clk_hfxt_period;
        SentSync <= '0';
        wait until ReceivedSync = '1';

        report "Sending second read command: 0x04D00 @ . (DISABLED)";

        -- Clock measurement, skipped here and in the checker by the same generic
        if CLK_MEASURE then
            report "Test 1.3: Get MCLK frequency";
            UartSendCmdPaced(baudratePeriodROM, RX0, RXing, "3 1 clk ." & lf);
            SentSync <= '1';
            wait for clk_hfxt_period;
            SentSync <= '0';
            wait until ReceivedSync = '1';
            wait for 5 ms;
        else
            report "Test 1.3: Get MCLK frequency -- SKIPPED (CLK_MEASURE false)";
        end if;

        -- Multiply
        report "Test 1.4: Multiply command test";
        UartSendCmdPaced(baudratePeriodROM, RX0, RXing, "-500 75689 * ." & lf);
        SentSync <= '1';
        wait for clk_hfxt_period;
        SentSync <= '0';
        wait until ReceivedSync = '1';

        -- Define a new word, then run it
        report "Test 1.4b: user-defined word";
        UartSendCmdPaced(baudratePeriodROM, RX0, RXing, ": sq dup * ;" & lf);
        SentSync <= '1';
        wait for clk_hfxt_period;
        SentSync <= '0';
        wait until ReceivedSync = '1';

        UartSendCmdPaced(baudratePeriodROM, RX0, RXing, "7 sq ." & lf);
        SentSync <= '1';
        wait for clk_hfxt_period;
        SentSync <= '0';
        wait until ReceivedSync = '1';

        -- Store a jump-to-self instruction in RAM, then jump to it
        report "Test 1.5a: Store `jal x0, 0` (0x6F) at 0x8200";
        UartSendCmdPaced(baudratePeriodROM, RX0, RXing, "0x6F 0x8200 !" & lf);
        SentSync <= '1';
        wait for clk_hfxt_period;
        SentSync <= '0';
        wait until ReceivedSync = '1';

        report "Test 1.5b: Jump to 0x8200 via call0";
        UartSendCmdPaced(baudratePeriodROM, RX0, RXing, "0x8200 call0" & lf);
        SentSync <= '1';
        wait for clk_hfxt_period;
        SentSync <= '0';
        wait until ReceivedSync = '1';

        -- Let the checker print its verdict first
        wait for 10 * clk_hfxt_period;

        -- This error only stops the simulator
        report "===== All test commands sent =====" severity error;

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
