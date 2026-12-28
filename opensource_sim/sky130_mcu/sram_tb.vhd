-- VestaRV: testbench of the sky130 memories in hdl/sky130/sram.vhd
-- Random reads and byte writes against a reference array, with the clocking that the chip gives each memory:
-- the shared RAM has a free clock and inputs from the rising edge, the TCM a gated clock and inputs from the falling edge

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

entity sram_tb is
    generic (
        -- Fault to plant, which the bench must find: none, lane, bank or late
        FAULT : string := "none"
    );
end entity;

architecture sim of sram_tb is
    -- === Constants and types ===
    -- Clock period, input delay after the launching edge, and accesses for each memory
    constant PERIOD : time    := 40 ns;
    constant T_IN   : time    := 1 ns;
    constant RUNS   : natural := 30000;

    type words_t is array (natural range <>) of std_logic_vector(31 downto 0);

    -- === Signal declarations ===
    signal clk : std_logic := '0';

    -- Shared RAM
    signal s_q       : std_logic_vector(31 downto 0);
    signal s_d       : std_logic_vector(31 downto 0);
    signal s_a       : std_logic_vector(11 downto 0) := (others => '0');
    signal s_a_dut   : std_logic_vector(11 downto 0);
    signal s_wen     : std_logic_vector(3 downto 0) := "1111";
    signal s_wen_dut : std_logic_vector(3 downto 0);
    signal s_cen     : std_logic := '1';
    signal s_gwen    : std_logic := '1';
    signal s_done    : boolean := false;

    -- TCM
    signal t_clk     : std_logic := '0';
    signal t_q       : std_logic_vector(31 downto 0);
    signal t_d       : std_logic_vector(31 downto 0);
    signal t_a       : std_logic_vector(10 downto 0) := (others => '0');
    signal t_a_dut   : std_logic_vector(10 downto 0);
    signal t_wen     : std_logic_vector(3 downto 0) := "1111";
    signal t_wen_dut : std_logic_vector(3 downto 0);
    signal t_cen     : std_logic := '1';
    signal t_gwen    : std_logic := '1';
    signal t_done    : boolean := false;

    shared variable sb : scoreboard;
begin
    clock_gen(clk, PERIOD);
    time_limit("SKY130_SRAM_TB", 20 ms);

    -- === Planted faults ===
    -- One byte lane that never writes, and one address bit that selects no bank
    s_wen_dut <= s_wen or "0100" when FAULT = "lane" else s_wen;
    t_wen_dut <= t_wen or "0100" when FAULT = "lane" else t_wen;
    s_a_dut   <= s_a and x"7FF" when FAULT = "bank" else s_a;
    t_a_dut   <= t_a and "011" & x"FF" when FAULT = "bank" else t_a;

    -- === Devices under test ===
    shared_ram: entity work.sram1p16k_hvt_pg
        port map (
            Q    => s_q,
            CLK  => clk,
            CEN  => s_cen,
            WEN  => s_wen_dut,
            A    => s_a_dut,
            D    => s_d,
            EMA  => "000",
            GWEN => s_gwen,
            RETN => '1',
            PGEN => '0'
        );

    tcm: entity work.sram1p8k_hvt_pg
        port map (
            Q    => t_q,
            CLK  => t_clk,
            CEN  => t_cen,
            WEN  => t_wen_dut,
            A    => t_a_dut,
            D    => t_d,
            EMA  => "000",
            GWEN => t_gwen,
            RETN => '1',
            PGEN => '0'
        );

    -- Gated clock of the TCM
    t_clk <= clk and not t_cen;

    -- === Shared RAM test ===
    shared_proc: process
        variable rnd   : random_gen;
        variable model : words_t(0 to 4095);
        variable adr   : natural;
        variable last  : std_logic_vector(31 downto 0);
        variable known : boolean := false;
        variable data  : std_logic_vector(31 downto 0);
    begin
        rnd.seed(11, 7);
        for n in 0 to 4096 + RUNS loop
            wait until rising_edge(clk);
            wait for T_IN;
            s_cen  <= '1';
            s_gwen <= '1';
            s_wen  <= "1111";

            if n < 4096 then
                -- Fills the memory
                adr    := n;
                s_cen  <= '0';
                s_gwen <= '0';
                s_wen  <= "0000";
            else
                -- Reads, writes with any lanes, or idles; a quarter of the accesses stay in 16 words
                adr := rnd.int(0, 4095);
                if rnd.chance(25) then
                    adr := adr mod 16;
                end if;
                if not rnd.chance(20) then
                    s_cen <= '0';
                    if rnd.chance(50) then
                        s_gwen <= '0';
                        s_wen  <= std_logic_vector(to_unsigned(rnd.int(0, 15), 4));
                    end if;
                end if;
            end if;
            data := std_logic_vector(to_unsigned(rnd.int(0, 65535), 16)) &
                    std_logic_vector(to_unsigned(rnd.int(0, 65535), 16));
            s_a <= std_logic_vector(to_unsigned(adr, 12));
            s_d <= data;

            -- The arbiter takes the data at the next rising edge; the late fault asks for it before the falling edge
            wait until rising_edge(clk);
            if FAULT = "late" then
                wait for 5 ns;
            else
                wait for PERIOD - 1 ns;
            end if;
            if s_cen = '0' and s_gwen = '0' then
                for b in 0 to 3 loop
                    if s_wen(b) = '0' then
                        model(adr)(8*b + 7 downto 8*b) := data(8*b + 7 downto 8*b);
                    end if;
                end loop;
                known := false;
            elsif s_cen = '0' then
                last  := model(adr);
                known := true;
                sb.check(s_q = last, "shared RAM read of " & to_hstring(s_a) & ": " & to_hstring(s_q) & ", expected " &
                         to_hstring(last));
            elsif known then
                sb.check(s_q = last, "shared RAM does not hold its output: " & to_hstring(s_q));
            end if;
            exit when sb.errors > 20;

            -- One idle edge, at which the RAM must hold too
            wait for 0 ns;
            s_cen <= '1';
        end loop;
        s_done <= true;
        wait;
    end process;

    -- === TCM test ===
    tcm_proc: process
        variable rnd   : random_gen;
        variable model : words_t(0 to 2047);
        variable adr   : natural;
        variable last  : std_logic_vector(31 downto 0);
        variable known : boolean := false;
        variable data  : std_logic_vector(31 downto 0);
    begin
        rnd.seed(23, 5);
        for n in 0 to 2048 + RUNS loop
            -- A new access every clock
            wait until falling_edge(clk);
            wait for T_IN;
            t_cen  <= '1';
            t_gwen <= '1';
            t_wen  <= "1111";
            if n < 2048 then
                adr    := n;
                t_cen  <= '0';
                t_gwen <= '0';
                t_wen  <= "0000";
            else
                adr := rnd.int(0, 2047);
                if rnd.chance(25) then
                    adr := adr mod 16;
                end if;
                if not rnd.chance(20) then
                    t_cen <= '0';
                    if rnd.chance(50) then
                        t_gwen <= '0';
                        t_wen  <= std_logic_vector(to_unsigned(rnd.int(0, 15), 4));
                    end if;
                end if;
            end if;
            data := std_logic_vector(to_unsigned(rnd.int(0, 65535), 16)) &
                    std_logic_vector(to_unsigned(rnd.int(0, 65535), 16));
            t_a <= std_logic_vector(to_unsigned(adr, 11));
            t_d <= data;

            -- The core uses the data before the falling edge
            wait until rising_edge(clk);
            wait for 5 ns;
            if t_cen = '0' and t_gwen = '0' then
                for b in 0 to 3 loop
                    if t_wen(b) = '0' then
                        model(adr)(8*b + 7 downto 8*b) := data(8*b + 7 downto 8*b);
                    end if;
                end loop;
                known := false;
            elsif t_cen = '0' then
                last  := model(adr);
                known := true;
                sb.check(t_q = last, "TCM read of " & to_hstring(t_a) & ": " & to_hstring(t_q) & ", expected " &
                         to_hstring(last));
            elsif known then
                sb.check(t_q = last, "TCM does not hold its output: " & to_hstring(t_q));
            end if;
            exit when sb.errors > 20;
        end loop;
        t_done <= true;
        wait;
    end process;

    -- === Verdict ===
    verdict_proc: process
    begin
        wait until s_done and t_done;
        sb.finish("SKY130_SRAM_TB");
        wait;
    end process;
end architecture;
