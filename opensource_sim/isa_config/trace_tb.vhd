-- VestaRV: a short program on the bare core with the instruction tracer on
-- trace_test.py compares the trace that the core writes with the program
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.finish;

entity trace_tb is
end entity;

architecture sim of trace_tb is
    -- === Program ===
    -- 256 bytes of RAM; the last word marks the end of the program
    type ram_t is array (0 to 63) of std_logic_vector(31 downto 0);
    constant DONE_ADDR : std_logic_vector(31 downto 0) := x"000000FC";

    -- trace_test.py lists the same instructions: change both together
    signal ram : ram_t := (
        x"00500293",
        x"00700313",
        x"006283B3",
        x"08702023",
        x"08002503",
        x"00010505",
        x"00528463",
        x"00000513",
        x"025545B3",
        x"08000693",
        x"0056A62F",
        x"0EB02E23",
        x"0000006F",
        others => x"00000000"
    );

    -- === Signal declarations ===
    -- Clock and reset
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Memory bus
    signal data_addr  : std_logic_vector(31 downto 0);
    signal wen        : std_logic_vector(3 downto 0);
    signal write_data : std_logic_vector(31 downto 0);
    signal read_data  : std_logic_vector(31 downto 0) := (others => '0');
begin
    -- === Clock, reset and memory ===
    clk    <= not clk after 5 ns;
    resetn <= '1' after 42 ns;

    -- RAM with a registered read and active-low byte writes
    ram_proc: process(clk)
        variable idx : natural range ram_t'range;
    begin
        if rising_edge(clk) then
            idx := to_integer(unsigned(data_addr(7 downto 2)));
            read_data <= ram(idx);
            for i in 0 to 3 loop
                if wen(i) = '0' then
                    ram(idx)(8*i+7 downto 8*i) <= write_data(8*i+7 downto 8*i);
                end if;
            end loop;
        end if;
    end process;

    -- === Device under test ===
    dut: entity work.vesta
        generic map (
            TRACE_ENABLE => true,
            TRACE_FILE   => "trace"
        )
        port map (
            clk              => clk,
            resetn           => resetn,
            sleep            => '0',
            clk_cpu          => open,
            data_addr        => data_addr,
            wen              => wen,
            write_data       => write_data,
            read_data        => read_data,
            mask             => data_addr(1 downto 0),
            lr_sc_bus        => open,
            amo_lock         => open,
            irq_vector       => (others => '0'),
            irq_priority     => (others => '0'),
            irq_en           => (others => '0'),
            irq_recursion_en => '0',
            isr_ret          => open,
            dbg_halted       => open,
            trap_flag        => open,
            a0               => open
        );

    -- === End of the run ===
    -- Stops one cycle after the last store, when it has retired
    stop_proc: process
    begin
        for i in 1 to 200 loop
            wait until rising_edge(clk);
            if resetn = '1' and wen = "0000" and data_addr = DONE_ADDR then
                wait until rising_edge(clk);
                wait for 1 ns;
                report "PROGRAM DONE";
                finish(0);
            end if;
        end loop;
        report "the program never reached its last store" severity failure;
    end process;
end architecture;
