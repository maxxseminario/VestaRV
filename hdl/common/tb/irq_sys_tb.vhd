-- VestaRV: interrupt system testbench
-- Checks the CLINT registers, software interrupts, timer count and timer interrupts
-- Drives the slave port directly; the interrupt router has its own testbench

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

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
    -- Clock, reset and run control
    signal clk        : std_logic := '0';
    signal resetn     : std_logic := '0';
    signal stop_clock : boolean   := false;
    signal test_done  : boolean   := false;

    -- CLINT slave port and interrupt outputs
    signal c_en    : std_logic := '0';
    signal c_we    : std_logic_vector(3 downto 0) := (others => '0');
    signal c_addr  : std_logic_vector(3 downto 0) := (others => '0');
    signal c_wdata : word_t := (others => '0');
    signal c_rdata : word_t;
    signal msip    : std_logic_vector(NHARTS-1 downto 0);
    signal mtip    : std_logic_vector(NHARTS-1 downto 0);

begin

    -- === Clock and reset ===
    -- Clock
    clk_gen: process
    begin
        while not stop_clock loop
            clk <= '0';
            wait for CLK_PERIOD/2;
            clk <= '1';
            wait for CLK_PERIOD/2;
        end loop;
        wait;
    end process;

    -- Reset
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
    -- Ends a run that hangs
    watchdog: process
    begin
        wait for 1 ms;
        if not test_done then
            report "WATCHDOG: testbench did not finish" severity failure;
        end if;
        wait;
    end process;

    -- Runs phases A to D and prints the result
    stim: process
        variable errs : natural := 0;
        variable rd   : word_t;
        variable t1   : word_t;
        variable t2   : word_t;
        variable d1   : word_t;
        variable d2   : word_t;

        -- Report and count a failed check
        procedure check(
            cond : boolean;
            msg  : string) is
        begin
            if not cond then
                errs := errs + 1;
                report "CHECK FAILED: " & msg severity error;
            end if;
        end procedure;

        -- Writes one register, with the enable high for one clock
        procedure cwr(
            a     : natural;
            d     : word_t;
            lanes : std_logic_vector(3 downto 0)) is
        begin
            c_en <= '1';
            c_we <= lanes;
            c_addr <= conv_std_logic_vector(a, 4);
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
            c_en <= '1';
            c_we <= (others => '0');
            c_addr <= conv_std_logic_vector(a, 4);
            wait until rising_edge(clk);
            c_en <= '0';
            wait until rising_edge(clk);
            d := c_rdata;
        end procedure;

        -- Wait n clock cycles
        procedure wait_cycles(n : natural) is
        begin
            for i in 1 to n loop
                wait until rising_edge(clk);
            end loop;
        end procedure;

        -- Waits for a level of mtip, for a limited time
        procedure wait_mtip(
            h      : natural;
            val    : std_logic;
            budget : natural;
            msg    : string) is
            variable n : natural := 0;
        begin
            while mtip(h) /= val and n < budget loop
                wait until rising_edge(clk);
                n := n + 1;
            end loop;
            check(mtip(h) = val, msg);
        end procedure;

    begin
        -- Wait for reset to end
        wait until resetn = '1';
        wait until rising_edge(clk);

        -- Phase A: reset state
        report "PHASE A: reset state";
        check(msip = "0000", "A: msip not all-low out of reset");
        check(mtip = "0000", "A: mtip not all-low out of reset");

        for h in 0 to NHARTS-1 loop
            crd(CA_MSIP0 + h, rd);
            check(rd = x"00000000",
                  "A: msip[" & integer'image(h) & "] readback not 0");
            crd(CA_CMP0_LO + 2*h, rd);
            check(rd = x"FFFFFFFF",
                  "A: mtimecmp[" & integer'image(h) & "] lo not all-ones at reset");
            crd(CA_CMP0_LO + 2*h + 1, rd);
            check(rd = x"FFFFFFFF",
                  "A: mtimecmp[" & integer'image(h) & "] hi not all-ones at reset");
        end loop;

        -- The timer runs
        crd(CA_MTIME_LO, t1);
        crd(CA_MTIME_LO, rd);
        check(rd > t1, "A: mtime lo not free-running");

        -- Reserved words read zero and ignore writes
        crd(6, rd);
        check(rd = x"00000000", "A: CLINT reserved word 6 not 0");
        crd(7, rd);
        check(rd = x"00000000", "A: CLINT reserved word 7 not 0");
        cwr(6, x"FFFFFFFF", "1111");
        crd(6, rd);
        check(rd = x"00000000", "A: CLINT reserved word 6 took a write");

        -- Phase B: software interrupts
        report "PHASE B: CLINT msip IPIs";
        cwr(CA_MSIP0 + 2, x"00000001", "1111");
        wait_cycles(1);
        check(msip = "0100", "B: msip[2]=1 did not raise exactly msip(2)");
        crd(CA_MSIP0 + 2, rd);
        check(rd = x"00000001", "B: msip[2] readback not exactly bit 0");

        -- Only byte lane 0 sets the bit
        cwr(CA_MSIP0 + 1, x"00000001", "1110");
        wait_cycles(1);
        check(msip(1) = '0', "B: msip[1] set by a write with lane 0 off");

        -- A second hart, then clear each one alone
        cwr(CA_MSIP0 + 0, x"00000001", "1111");
        wait_cycles(1);
        check(msip = "0101", "B: msip(0)+msip(2) expected");

        cwr(CA_MSIP0 + 2, x"00000000", "1111");
        wait_cycles(1);
        check(msip = "0001", "B: clearing msip[2] disturbed other harts");
        cwr(CA_MSIP0 + 0, x"00000000", "1111");
        wait_cycles(1);
        check(msip = "0000", "B: msip not all-clear after clears");

        -- Phase C: writes to the timer
        report "PHASE C: mtime write + lane-merge";
        cwr(CA_MTIME_LO, x"00000100", "1111");
        cwr(CA_MTIME_HI, x"00000000", "1111");
        crd(CA_MTIME_LO, rd);
        check(rd >= x"00000100" and rd < x"00000120",
              "C: mtime lo not near the written value");
        crd(CA_MTIME_HI, rd);
        check(rd = x"00000000", "C: mtime hi not 0 after write");

        -- Write byte 1 only; byte 0 keeps counting, so only the upper bytes are compared
        cwr(CA_MTIME_LO, x"0000AA00", "0010");
        crd(CA_MTIME_LO, rd);
        check((rd and x"FFFFFF00") = x"0000AA00",
              "C: mtime lo lane-merge clobbered other lanes");

        -- A write to one half stops the count for one cycle, for the other half as well
        -- Compare two equally long windows, of which only the first holds a write
        crd(CA_MTIME_LO, t1);
        cwr(CA_MTIME_HI, x"00000000", "1111");
        crd(CA_MTIME_LO, t2);
        d1 := t2 - t1;
        crd(CA_MTIME_LO, t1);
        wait_cycles(1);
        crd(CA_MTIME_LO, t2);
        d2 := t2 - t1;
        check(d1 + 1 = d2,
              "C: a write to mtime hi did not cost the lo half exactly one tick");

        -- A read does not stop the count
        crd(CA_MTIME_LO, t1);
        crd(CA_MTIME_HI, rd);
        crd(CA_MTIME_LO, t2);
        d1 := t2 - t1;
        crd(CA_MTIME_LO, t1);
        wait_cycles(2);
        crd(CA_MTIME_LO, t2);
        d2 := t2 - t1;
        check(d1 = d2, "C: a read of mtime cost the counter a tick");

        -- Phase D: timer interrupts
        report "PHASE D: mtimecmp / mtip levels";

        -- D1: program hart 1 ahead, low word first because the high word is still all ones
        cwr(CA_MTIME_LO, x"00000000", "1111");
        cwr(CA_MTIME_HI, x"00000000", "1111");
        cwr(CA_CMP0_LO + 2*1,     x"0000012C", "1111");
        cwr(CA_CMP0_LO + 2*1 + 1, x"00000000", "1111");
        crd(CA_CMP0_LO + 2*1, rd);
        check(rd = x"0000012C", "D1: mtimecmp[1] lo readback");
        check(mtip = "0000", "D1: mtip fired at arming time");
        wait_cycles(200);
        check(mtip(1) = '0', "D1: mtip(1) fired ~100 ticks EARLY");
        wait_mtip(1, '1', 200, "D1: mtip(1) never fired");
        check(mtip(0) = '0' and mtip(2) = '0' and mtip(3) = '0',
              "D1: mtip cross-hart leak");

        -- Moving mtimecmp ahead clears the interrupt
        cwr(CA_CMP0_LO + 2*1 + 1, x"00010000", "1111");
        wait_cycles(4);
        check(mtip(1) = '0', "D1: advancing mtimecmp[1] did not clear mtip(1)");

        -- D2: a low word alone does not fire while the high word is still all ones
        cwr(CA_CMP0_LO + 2*3, x"00000000", "1111");
        wait_cycles(20);
        check(mtip(3) = '0', "D2: mtip(3) fired with cmp hi still all-ones");
        cwr(CA_CMP0_LO + 2*3 + 1, x"00000000", "1111");
        wait_mtip(3, '1', 10, "D2: mtip(3) did not fire with cmp=0");

        -- Park hart 3 again
        cwr(CA_CMP0_LO + 2*3,     x"FFFFFFFF", "1111");
        cwr(CA_CMP0_LO + 2*3 + 1, x"FFFFFFFF", "1111");
        wait_cycles(4);
        check(mtip(3) = '0', "D2: mtip(3) stuck after re-parking cmp");

        -- D3: compare across the 32-bit boundary, where a compare of the low word only fires early
        cwr(CA_MTIME_LO, x"FFFFFF00", "1111");
        cwr(CA_MTIME_HI, x"00000000", "1111");
        cwr(CA_CMP0_LO + 2*0,     x"00000080", "1111");
        cwr(CA_CMP0_LO + 2*0 + 1, x"00000001", "1111");
        wait_cycles(64);
        check(mtip(0) = '0', "D3: mtip(0) fired early (lo-word-only compare?)");
        wait_cycles(192);
        check(mtip(0) = '0', "D3: mtip(0) fired early just past the 2^32 boundary");
        wait_mtip(0, '1', 300, "D3: mtip(0) never fired across the boundary");
        cwr(CA_CMP0_LO + 2*0,     x"FFFFFFFF", "1111");
        cwr(CA_CMP0_LO + 2*0 + 1, x"FFFFFFFF", "1111");
        wait_cycles(4);
        check(mtip = "0000", "D3: mtip not all-clear after cleanup");

        -- Final result
        wait_cycles(4);
        if errs = 0 then
            report "ALL CHECKS PASSED" severity note;
        else
            report "CHECKS FAILED: " & integer'image(errs) & " check(s)"
                severity failure;
        end if;

        test_done  <= true;
        stop_clock <= true;
        wait;
    end process;

end architecture;
