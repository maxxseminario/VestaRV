-- Black box for SYSTEM, whose ClkEn(1) => open association crashes ghdl --synth.
-- Clocks and reset pass through, so the rest of the MCU is still clocked; every other output is constant.

library ieee;
use ieee.std_logic_1164.all;

entity SYSTEM is
    port (
        -- Source clocks
        clk_lfxt_in      : in  std_logic;
        clk_hfxt_in      : in  std_logic;
        clk_dco0_in      : in  std_logic;
        clk_dco1_in      : in  std_logic;

        -- Resets
        resetn_in        : in  std_logic;
        resetn_por       : in  std_logic;
        resetn_sys       : out std_logic;

        -- Watchdog interrupt
        irq_sys_wdt      : out std_logic;
        wdt_irq_routed   : in  std_logic := '0';
        wdt_irq_complete : in  std_logic := '0';

        -- Register bus
        clk_mem          : in  std_logic;
        en_mem           : in  std_logic;
        wen              : in  std_logic_vector(3 downto 0);
        addr_periph      : in  std_logic_vector(7 downto 2);
        write_data       : in  std_logic_vector(31 downto 0);
        read_data        : out std_logic_vector(31 downto 0);

        -- Output clocks
        mclk_out         : out std_logic;
        smclk_out        : out std_logic;
        clk_lfxt_out     : out std_logic;
        clk_hfxt_out     : out std_logic;

        -- DCO controls
        en_dco0_out      : out std_logic;
        DCO0_BIAS        : out std_logic_vector(11 downto 0);
        en_dco1_out      : out std_logic;
        DCO1_BIAS        : out std_logic_vector(11 downto 0);

        -- Memory power gating
        PGEN_mem         : out std_logic_vector(6 downto 0);

        -- Timer clock requests
        tim0_clk_req     : in  std_logic_vector(2 downto 0) := "000";
        tim1_clk_req     : in  std_logic_vector(2 downto 0) := "000"
    );
end SYSTEM;

architecture blackbox of SYSTEM is
begin
    -- Clocks and reset passed through
    mclk_out     <= clk_hfxt_in;
    smclk_out    <= clk_hfxt_in;
    clk_lfxt_out <= clk_lfxt_in;
    clk_hfxt_out <= clk_hfxt_in;
    resetn_sys   <= resetn_in;

    -- Constant outputs
    irq_sys_wdt  <= '0';
    read_data    <= (others => '0');
    en_dco0_out  <= '0';
    DCO0_BIAS    <= (others => '0');
    en_dco1_out  <= '0';
    DCO1_BIAS    <= (others => '0');
    PGEN_mem     <= (others => '0');
end architecture blackbox;
