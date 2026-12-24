-- VestaRV: interrupt system testbench
-- Checks the CLINT registers, software interrupts, timer count and timer interrupts
-- Drives the slave port directly; the interrupt router has its own testbench

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

entity irq_sys_tb is
end entity;

architecture tb of irq_sys_tb is
    -- === Constants ===
    constant NHARTS     : natural := 4;
    constant CLK_PERIOD : time    := 10 ns;

    subtype word_t is std_logic_vector(31 downto 0);

    -- CLINT word addresses: one msip word and two mtimecmp words for each hart
    constant CA_MSIP0    : natural := 0;
    constant CA_MTIME_LO : natural := 4;
    constant CA_MTIME_HI : natural := 5;
    constant CA_CMP0_LO  : natural := 8;

    -- === Signal declarations ===
    -- Clock and reset
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';

    -- CLINT slave port and interrupt outputs
    signal c_en    : std_logic := '0';
    signal c_we    : std_logic_vector(3 downto 0) := (others => '0');
    signal c_addr  : std_logic_vector(3 downto 0) := (others => '0');
    signal c_wdata : word_t := (others => '0');
    signal c_rdata : word_t;
    signal msip    : std_logic_vector(NHARTS-1 downto 0);
    signal mtip    : std_logic_vector(NHARTS-1 downto 0);

    -- Counts the checks
    shared variable sb : scoreboard;
begin
    -- === Clock, reset and time limit ===
    clock_gen(clk, CLK_PERIOD);
    time_limit("IRQ_SYS_TB", 1 ms);
    resetn <= '0', '1' after 5*CLK_PERIOD;

    -- === Device under test ===
    -- CLINT
    dut_clint: entity work.clint
        generic map (NHARTS => NHARTS)
        port map (
            clk    => clk,
            resetn => resetn,
            en     => c_en,
            we     => c_we,
            addr   => c_addr,
            wdata  => c_wdata,
            rdata  => c_rdata,
            msip   => msip,
            mtip   => mtip
        );

    -- === Tests ===
    stim: process
        -- Writes one register, with the enable high for one clock
        procedure cwr(
            a     : natural;
            d     : word_t;
            lanes : std_logic_vector(3 downto 0) := "1111") is
        begin
            c_en    <= '1';
            c_we    <= lanes;
            c_addr  <= std_logic_vector(to_unsigned(a, 4));
            c_wdata <= d;
            wait until rising_edge(clk);
            c_en <= '0';
            c_we <= (others => '0');
        end procedure;

        -- Reads one register, with the data valid one clock after the address
        procedure crd(
            a : natural;
            d : out word_t) is
        begin
            c_en   <= '1';
            c_we   <= (others => '0');
            c_addr <= std_logic_vector(to_unsigned(a, 4));
            wait until rising_edge(clk);
            c_en <= '0';
            wait until rising_edge(clk);
            d := c_rdata;
        end procedure;

        -- Reads the low half of the time
        procedure read_time(t : out unsigned(31 downto 0)) is
            variable rd : word_t;
        begin
            crd(CA_MTIME_LO, rd);
            t := unsigned(rd);
        end procedure;

        -- Waits for a level of mtip, for a limited time
        procedure wait_mtip(
            h      : natural;
            val    : std_logic;
            budget : natural;
            msg    : string) is
        begin
            for n in 1 to budget loop
                exit when mtip(h) = val;
                wait until rising_edge(clk);
            end loop;
            sb.check(mtip(h) = val, msg);
        end procedure;

        -- Phase A: values after reset and reserved words
        procedure test_reset is
            variable rd : word_t;
            variable t1 : unsigned(31 downto 0);
        begin
            sb.check(msip = "0000", "A: msip not all-low out of reset");
            sb.check(mtip = "0000", "A: mtip not all-low out of reset");

            for h in 0 to NHARTS-1 loop
                crd(CA_MSIP0 + h, rd);
                sb.check(rd = x"00000000", "A: msip[" & integer'image(h) & "] readback not 0");
                crd(CA_CMP0_LO + 2*h, rd);
                sb.check(rd = x"FFFFFFFF", "A: mtimecmp[" & integer'image(h) & "] lo not all-ones at reset");
                crd(CA_CMP0_LO + 2*h + 1, rd);
                sb.check(rd = x"FFFFFFFF", "A: mtimecmp[" & integer'image(h) & "] hi not all-ones at reset");
            end loop;

            -- The timer runs
            read_time(t1);
            crd(CA_MTIME_LO, rd);
            sb.check(unsigned(rd) > t1, "A: mtime lo not free-running");

            -- Reserved words read zero and ignore writes
            crd(6, rd);
            sb.check(rd = x"00000000", "A: CLINT reserved word 6 not 0");
            crd(7, rd);
            sb.check(rd = x"00000000", "A: CLINT reserved word 7 not 0");
            cwr(6, x"FFFFFFFF");
            crd(6, rd);
            sb.check(rd = x"00000000", "A: CLINT reserved word 6 took a write");
        end procedure;

        -- Phase B: a software interrupt reaches only its own hart
        procedure test_software_interrupts is
            variable rd : word_t;
        begin
            cwr(CA_MSIP0 + 2, x"00000001");
            wait_rising(clk);
            sb.check(msip = "0100", "B: msip[2]=1 did not raise exactly msip(2)");
            crd(CA_MSIP0 + 2, rd);
            sb.check(rd = x"00000001", "B: msip[2] readback not exactly bit 0");

            -- Only byte lane 0 sets the bit
            cwr(CA_MSIP0 + 1, x"00000001", "1110");
            wait_rising(clk);
            sb.check(msip(1) = '0', "B: msip[1] set by a write with lane 0 off");

            -- A second hart, then clear each one alone
            cwr(CA_MSIP0 + 0, x"00000001");
            wait_rising(clk);
            sb.check(msip = "0101", "B: msip(0)+msip(2) expected");

            cwr(CA_MSIP0 + 2, x"00000000");
            wait_rising(clk);
            sb.check(msip = "0001", "B: clearing msip[2] disturbed other harts");
            cwr(CA_MSIP0 + 0, x"00000000");
            wait_rising(clk);
            sb.check(msip = "0000", "B: msip not all-clear after clears");
        end procedure;

        -- Phase C: writes to the time, and what they do to the count
        procedure test_time is
            variable rd : word_t;
            variable t1 : unsigned(31 downto 0);
            variable t2 : unsigned(31 downto 0);
            variable d1 : unsigned(31 downto 0);
            variable d2 : unsigned(31 downto 0);
        begin
            cwr(CA_MTIME_LO, x"00000100");
            cwr(CA_MTIME_HI, x"00000000");
            crd(CA_MTIME_LO, rd);
            sb.check(
                unsigned(rd) >= 16#100# and unsigned(rd) < 16#120#,
                "C: mtime lo not near the written value");
            crd(CA_MTIME_HI, rd);
            sb.check(rd = x"00000000", "C: mtime hi not 0 after write");

            -- Write byte 1 only; byte 0 keeps counting, so only the upper bytes are compared
            cwr(CA_MTIME_LO, x"0000AA00", "0010");
            crd(CA_MTIME_LO, rd);
            sb.check((rd and x"FFFFFF00") = x"0000AA00", "C: mtime lo lane-merge clobbered other lanes");

            -- A write to one half stops the count for one cycle, for the other half as well
            -- Compare two equally long windows, of which only the first holds a write
            read_time(t1);
            cwr(CA_MTIME_HI, x"00000000");
            read_time(t2);
            d1 := t2 - t1;
            read_time(t1);
            wait_rising(clk);
            read_time(t2);
            d2 := t2 - t1;
            sb.check(d1 + 1 = d2, "C: a write to mtime hi did not cost the lo half exactly one tick");

            -- A read does not stop the count
            read_time(t1);
            crd(CA_MTIME_HI, rd);
            read_time(t2);
            d1 := t2 - t1;
            read_time(t1);
            wait_rising(clk, 2);
            read_time(t2);
            d2 := t2 - t1;
            sb.check(d1 = d2, "C: a read of mtime cost the counter a tick");
        end procedure;

        -- Phase D1: timer interrupt of one hart, close to the time
        procedure test_timer is
            variable rd : word_t;
        begin
            cwr(CA_MTIME_LO, x"00000000");
            cwr(CA_MTIME_HI, x"00000000");
            cwr(CA_CMP0_LO + 2*1,     x"0000012C", "1111");
            cwr(CA_CMP0_LO + 2*1 + 1, x"00000000");
            crd(CA_CMP0_LO + 2*1, rd);
            sb.check(rd = x"0000012C", "D1: mtimecmp[1] lo readback");
            sb.check(mtip = "0000", "D1: mtip fired at arming time");
            wait_rising(clk, 200);
            sb.check(mtip(1) = '0', "D1: mtip(1) fired ~100 ticks EARLY");
            wait_mtip(1, '1', 200, "D1: mtip(1) never fired");
            sb.check(mtip(0) = '0' and mtip(2) = '0' and mtip(3) = '0', "D1: mtip cross-hart leak");

            -- Moving mtimecmp ahead clears the interrupt
            cwr(CA_CMP0_LO + 2*1 + 1, x"00010000");
            wait_rising(clk, 4);
            sb.check(mtip(1) = '0', "D1: advancing mtimecmp[1] did not clear mtip(1)");
        end procedure;

        -- Phase D2: the high half of mtimecmp counts
        procedure test_timer_high_half is
        begin
            cwr(CA_CMP0_LO + 2*3, x"00000000");
            wait_rising(clk, 20);
            sb.check(mtip(3) = '0', "D2: mtip(3) fired with cmp hi still all-ones");
            cwr(CA_CMP0_LO + 2*3 + 1, x"00000000");
            wait_mtip(3, '1', 10, "D2: mtip(3) did not fire with cmp=0");

            -- Park hart 3 again
            cwr(CA_CMP0_LO + 2*3,     x"FFFFFFFF", "1111");
            cwr(CA_CMP0_LO + 2*3 + 1, x"FFFFFFFF");
            wait_rising(clk, 4);
            sb.check(mtip(3) = '0', "D2: mtip(3) stuck after re-parking cmp");
        end procedure;

        -- Phase D3: the time crosses a 32-bit boundary
        procedure test_timer_boundary is
        begin
            cwr(CA_MTIME_LO, x"FFFFFF00");
            cwr(CA_MTIME_HI, x"00000000");
            cwr(CA_CMP0_LO + 2*0,     x"00000080", "1111");
            cwr(CA_CMP0_LO + 2*0 + 1, x"00000001");
            wait_rising(clk, 64);
            sb.check(mtip(0) = '0', "D3: mtip(0) fired early (lo-word-only compare?)");
            wait_rising(clk, 192);
            sb.check(mtip(0) = '0', "D3: mtip(0) fired early just past the 2^32 boundary");
            wait_mtip(0, '1', 300, "D3: mtip(0) never fired across the boundary");
            cwr(CA_CMP0_LO + 2*0,     x"FFFFFFFF", "1111");
            cwr(CA_CMP0_LO + 2*0 + 1, x"FFFFFFFF");
            wait_rising(clk, 4);
            sb.check(mtip = "0000", "D3: mtip not all-clear after cleanup");
        end procedure;
    begin
        wait until resetn = '1';
        wait until rising_edge(clk);
        test_reset;
        test_software_interrupts;
        test_time;
        test_timer;
        test_timer_high_half;
        test_timer_boundary;
        wait_rising(clk, 4);
        sb.finish("IRQ_SYS_TB");
        wait;
    end process;
end architecture;
