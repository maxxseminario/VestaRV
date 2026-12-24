-- Runs the interrupt test of software/irqtest on the MCU, out of the boot ROM.
-- The program puts its verdict on port 4; no verdict in time is a failure.

library ieee;
use ieee.std_logic_1164.all;
use work.MemoryMap.all;

entity irq_c_tb is
end entity;

architecture sim of irq_c_tb is
    signal clk_hfxt : std_logic := '0';
    signal clk_lfxt : std_logic := '0';
    signal resetn   : std_logic := '0';
    signal prt1_in  : std_logic_vector(7 downto 0);
    signal verdict  : std_logic_vector(7 downto 0);
begin
    -- 24 MHz and 32.768 kHz crystals
    clk_hfxt <= not clk_hfxt after 20.833 ns;
    clk_lfxt <= not clk_lfxt after 15.259 us;
    resetn   <= '1' after 20 us;

    -- Port 1 carries both clocks
    pins_proc: process(all)
    begin
        prt1_in <= (others => '0');
        prt1_in(pnum_gpio0_hfxt) <= clk_hfxt;
        prt1_in(pnum_gpio0_lfxt) <= clk_lfxt;
    end process;

    -- Device under test
    dut: entity work.MCU
        port map (
            resetn_in => resetn,
            prt1_in   => prt1_in,
            prt2_in   => (others => '0'),
            prt3_in   => (others => '0'),
            prt4_in   => (others => '0'),
            prt5_in   => (others => '0'),
            prt6_in   => (others => '0'),
            prt4_out  => verdict
        );

    -- Verdict and watchdog
    verdict_proc: process
    begin
        wait until resetn = '1';
        wait until verdict = x"5A" or verdict(7) = '1' for 5 ms;
        assert verdict = x"5A"
            report "irq_c_tb: verdict " & to_hstring(verdict) & " (5A passes, 80 + 10h * hart + step fails)"
            severity failure;
        report "ALL CHECKS PASSED";
        std.env.finish;
    end process;
end architecture;
