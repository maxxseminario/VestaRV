-- VestaRV: SKEL testbench
-- Shows what every register bench needs: reset values, byte lanes, missing bits, a command,
-- a flag that a written 1 clears, and one check that must fail

library ieee;
use ieee.std_logic_1164.all;
use work.periph_tb_pkg.all;
use work.skel_regs_pkg.all;

entity SKEL_tb is
end entity SKEL_tb;

architecture sim of SKEL_tb is

    -- === Constants and signals ===
    -- Clock period
    constant PERIOD : time := 20 ns;

    -- Clock, reset, register bus and interrupt
    signal clk       : std_logic := '0';
    signal resetn    : std_logic := '0';
    signal pbus      : periph_bus_t := PERIPH_BUS_IDLE;
    signal read_data : std_logic_vector(31 downto 0);
    signal irq       : std_logic;

    -- Pass and fail counts
    shared variable sb : scoreboard;

begin

    -- === Clock and time limit ===
    clock_gen(clk, PERIOD);
    time_limit("SKEL_TB", 20 ms);

    -- === Device under test ===
    dut : entity work.SKEL
        port map (
            clk_mem     => clk,
            resetn      => resetn,
            en_mem      => pbus.en_mem,
            wen         => pbus.wen,
            addr_periph => pbus.addr_periph,
            write_data  => pbus.write_data,
            read_data   => read_data,
            irq         => irq
        );

    -- === Test sequence ===
    -- One procedure for each test group, called in order at the end
    stim_proc : process

        -- Reads a register and checks it
        procedure check_reg(
            tag  : in string;
            slot : in natural;
            exp  : in std_logic_vector(31 downto 0)) is
            variable got : std_logic_vector(31 downto 0);
        begin
            bus_read(clk, pbus, read_data, slot, got);
            sb.check_slv(tag, got, exp);
        end procedure;

        -- Polls until DONE is set, with a limit
        procedure check_done(tag : in string) is
            variable status : std_logic_vector(31 downto 0);
        begin
            for i in 1 to 20 loop
                bus_read(clk, pbus, read_data, SLOT_SR, status);
                exit when status(DONE_LSB) = '1';
            end loop;
            sb.check_bit(tag, status(DONE_LSB), '1');
        end procedure;

        -- Group 1: reset values
        procedure test_reset_values is
        begin
            check_reg("SKELxCR resets to 0", SLOT_CR, x"00000000");
            check_reg("SKELxSR resets to 0", SLOT_SR, x"00000000");
            check_reg("SKELxDR resets to 0", SLOT_DR, x"00000000");
            sb.check_bit("irq low out of reset", irq, '0');
        end procedure;

        -- Group 2: storage, byte lanes and missing bits
        procedure test_storage is
        begin
            bus_write(clk, pbus, SLOT_DR, x"A5A5A5A5");
            check_reg("SKELxDR stores a four-lane write", SLOT_DR, x"A5A5A5A5");
            bus_write_lanes(clk, pbus, SLOT_DR, "1011", x"11223344");
            check_reg("lane 2 alone writes bits 23:16", SLOT_DR, x"A522A5A5");
            bus_write_lanes(clk, pbus, SLOT_DR, "1110", x"000000FF");
            check_reg("lane 0 alone writes bits 7:0", SLOT_DR, x"A522A5FF");
            bus_write(clk, pbus, SLOT_CR, x"FFFFFFFF");
            check_reg("SKELxCR reads only its implemented bit", SLOT_CR, x"00000001");
        end procedure;

        -- Group 3: the GO command, with and without it
        procedure test_command is
        begin
            reset_pulse(resetn, PERIOD);
            bus_write(clk, pbus, SLOT_CR, x"00000001");
            check_reg("EN alone starts nothing", SLOT_SR, x"00000000");
            bus_write(clk, pbus, SLOT_CR, x"00000003");
            check_reg("BUSY is set while the pass runs", SLOT_SR, x"00000002");
            check_done("DONE is set when the pass finishes");
            check_reg("BUSY is clear once DONE is set", SLOT_SR, x"00000001");
            sb.check_bit("irq follows DONE", irq, '1');
        end procedure;

        -- Group 4: a written 1 clears DONE and nothing else does
        procedure test_flag_clear is
        begin
            bus_write(clk, pbus, SLOT_SR, x"00000001");
            check_reg("a 1 written to DONE clears it", SLOT_SR, x"00000000");
            bus_write(clk, pbus, SLOT_CR, x"00000003");
            check_done("DONE sets again on the next pass");
            bus_write(clk, pbus, SLOT_SR, x"00000002");
            check_reg("a write misses the bits outside W1C", SLOT_SR, x"00000001");
            bus_write(clk, pbus, SLOT_SR, x"00000001");
        end procedure;

        -- Group 5: GO does nothing while the block is disabled
        procedure test_enable is
        begin
            bus_write(clk, pbus, SLOT_CR, x"00000000");
            bus_write(clk, pbus, SLOT_CR, x"00000002");
            wait_rising(clk, 20);
            check_reg("GO with EN clear starts nothing", SLOT_SR, x"00000000");
        end procedure;

        -- Negative control: a wrong expected value, to show that a check can fail
        procedure negative_control is
        begin
            check_reg("NEGATIVE CONTROL: wrong expected SKELxDR (must FAIL)", SLOT_DR, x"0BADF00D");
        end procedure;

    begin
        reset_pulse(resetn, PERIOD);
        test_reset_values;
        test_storage;
        test_command;
        test_flag_clear;
        test_enable;
        negative_control;
        sb.finish("SKEL_TB", expected_errors => 1, expected_fail => "NEGATIVE CONTROL");
        wait;
    end process stim_proc;

end architecture sim;
