-- VestaRV: power controller testbench
-- Checks the power sequence of each tile, the boot gate, the strap input and the task wake

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;

entity pwr_ctrl_tb is
    generic (
        NHARTS       : natural := 4;
        T_SEQ        : natural := 2;
        T_RAIL       : natural := 8;
        STRAP_SETTLE : natural := 8
    );
end entity;

architecture tb of pwr_ctrl_tb is

    -- === Constants and signals ===
    -- Clock period
    constant CLK_PERIOD : time := 10 ns;

    -- Clock and reset
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Register bus
    signal en    : std_logic := '0';
    signal we    : std_logic_vector(3 downto 0) := (others => '0');
    signal addr  : std_logic_vector(3 downto 0) := (others => '0');
    signal wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal rdata : std_logic_vector(31 downto 0);

    -- Power controls of each tile
    signal pd_iso_en : std_logic_vector(NHARTS-1 downto 1);
    signal pd_sleep  : std_logic_vector(NHARTS-1 downto 1);
    signal pd_rstn   : std_logic_vector(NHARTS-1 downto 1);

    -- Pad inputs and the gated reset output
    signal pgood_pad    : std_logic := '1';
    signal strap_pad    : std_logic := '0';
    signal field_detect : std_logic := '0';
    signal pgood_rstn   : std_logic;

    -- Task wake pulse
    signal task_wake : std_logic := '0';

    -- End-of-test flag and failure count
    signal done  : boolean := false;
    signal fails : integer := 0;

    -- Register word offsets, which must match the power controller
    constant PWRCR    : natural := 0;
    constant PWRSR0   : natural := 1;
    constant PWRWAKE  : natural := 5;
    constant PWRSTS   : natural := 6;
    constant TASKWKM  : natural := 7;

    -- PWRWAKE bits: arm the gate, choose what releases it
    constant GATE_EN    : std_logic_vector(31 downto 0) := x"00000001";
    constant RLS_PGOOD  : std_logic_vector(31 downto 0) := x"00000002";
    constant RLS_FIELD  : std_logic_vector(31 downto 0) := x"00000004";
    constant SW_RELEASE : std_logic_vector(31 downto 0) := x"00000008";
    constant REHOLD     : std_logic_vector(31 downto 0) := x"00000010";

    -- Bit numbers in PWRSTS
    constant B_PGOOD_LIVE  : natural := 0;
    constant B_FIELD_LIVE  : natural := 1;
    constant B_STRAP       : natural := 2;
    constant B_STRAP_VALID : natural := 3;
    constant B_BOOT_HOLD   : natural := 4;
    constant B_RLS_LATCHED : natural := 5;

    -- Tile states in PWRSR
    constant N_ON  : std_logic_vector(3 downto 0) := x"0";
    constant N_OFF : std_logic_vector(3 downto 0) := x"3";

    -- Number of PWRSR words in use, with eight tiles in each
    constant NSRW : natural := (NHARTS + 7) / 8;

    -- Limit on polling, which must grow with the wake delays of the controller
    constant POLL_CYCLES : natural := T_RAIL + 4 * T_SEQ + 192;
    constant POLL_READS  : natural := (POLL_CYCLES + 2) / 3;

begin

    -- Clock
    clk <= not clk after CLK_PERIOD / 2 when not done else '0';

    -- === Device under test ===
    -- Power controller
    dut: entity work.pwr_ctrl
        generic map (
            NHARTS       => NHARTS,
            T_SEQ        => T_SEQ,
            T_RAIL       => T_RAIL,
            STRAP_SETTLE => STRAP_SETTLE
        )
        port map (
            clk          => clk,
            resetn       => resetn,
            en           => en,
            we           => we,
            addr         => addr,
            wdata        => wdata,
            rdata        => rdata,
            pd_iso_en    => pd_iso_en,
            pd_sleep     => pd_sleep,
            pd_rstn      => pd_rstn,
            pgood_pad    => pgood_pad,
            strap_pad    => strap_pad,
            field_detect => field_detect,
            pgood_rstn   => pgood_rstn,
            task_wake    => task_wake
        );

    -- === Test sequence ===
    -- Runs every test group in order
    stim: process

        -- Waits a number of clocks
        procedure tick(n : natural) is
        begin
            for i in 1 to n loop
                wait until rising_edge(clk);
            end loop;
        end procedure;

        -- Reads a register, with the data valid in the cycle after the strobe
        procedure bus_read(
            waddr      : natural;
            variable v : out std_logic_vector(31 downto 0)) is
        begin
            wait until rising_edge(clk);
            en   <= '1';
            we   <= "0000";
            addr <= conv_std_logic_vector(waddr, 4);
            wait until rising_edge(clk);
            en <= '0';
            wait until rising_edge(clk);
            v := rdata;
        end procedure;

        -- Writes chosen byte lanes of a register
        procedure bus_write(
            waddr : natural;
            v     : std_logic_vector(31 downto 0);
            lanes : std_logic_vector(3 downto 0)) is
        begin
            wait until rising_edge(clk);
            en    <= '1';
            we    <= lanes;
            addr  <= conv_std_logic_vector(waddr, 4);
            wdata <= v;
            wait until rising_edge(clk);
            en <= '0';
            we <= "0000";
            wait until rising_edge(clk);
        end procedure;

        -- Pulses the task wake for one clock
        procedure pulse_task_wake is
        begin
            wait until rising_edge(clk);
            task_wake <= '1';
            wait until rising_edge(clk);
            task_wake <= '0';
            wait until rising_edge(clk);
        end procedure;

        -- Counts and reports a failed check without stopping
        procedure check(
            cond : boolean;
            msg  : string) is
        begin
            if not cond then
                fails <= fails + 1;
                report "CHECK FAILED: " & msg severity error;
                wait for 0 ns;
            end if;
        end procedure;

        -- Resets with the pads already set, and waits until the strap has been sampled
        procedure do_reset is
        begin
            resetn <= '0';
            en <= '0';
            we <= "0000";
            tick(4);
            resetn <= '1';
            tick(STRAP_SETTLE + 6);
        end procedure;

        -- Polls a tile until it reaches a state, up to the limit
        procedure poll_nibble(
            hart        : natural;
            target      : std_logic_vector(3 downto 0);
            variable ok : out boolean) is
            variable rd    : std_logic_vector(31 downto 0);
            variable wword : natural;
            variable boff  : natural;
        begin
            wword := PWRSR0 + hart / 8;
            boff  := 4 * (hart mod 8);
            ok := false;
            for i in 1 to POLL_READS loop
                bus_read(wword, rd);
                if rd(boff + 3 downto boff) = target then
                    ok := true;
                    exit;
                end if;
            end loop;
        end procedure;

        variable rd  : std_logic_vector(31 downto 0);
        variable sr  : std_logic_vector(31 downto 0);
        variable ok  : boolean;
        variable ok2 : boolean;
        variable wv  : std_logic_vector(31 downto 0);
        variable exp : std_logic_vector(31 downto 0);
    begin
        -- === Tests ===
        -- Pads for the case without a boot gate
        pgood_pad    <= '1';
        strap_pad    <= '0';
        field_detect <= '0';
        do_reset;

        -- 1: without a boot gate, and a tile switched off and on
        check(pgood_rstn = '1', "1: pgood_rstn not released after reset");
        bus_read(PWRCR, rd);
        check(rd = x"00000000", "1: PWRCR not 0 at reset");
        bus_read(PWRWAKE, rd);
        check(rd = x"00000000", "1: PWRWAKE not 0 at reset");
        bus_read(PWRSTS, rd);
        check(rd(B_PGOOD_LIVE)  = '1', "1: PGOOD_LIVE not 1");
        check(rd(B_STRAP)       = '0', "1: STRAP set with strap_pad=0");
        check(rd(B_STRAP_VALID) = '1', "1: STRAP_VALID not set after settle");
        check(rd(B_BOOT_HOLD)   = '0', "1: BOOT_HOLD set with no arm");

        -- Switch tile 1 off
        bus_write(PWRCR, x"00000002", "1111");
        poll_nibble(1, N_OFF, ok);
        check(ok, "1: tile 1 did not reach OFF");
        check(pd_iso_en(1) = '1', "1: pd_iso_en(1) not asserted in OFF");
        check(pd_sleep(1)  = '1', "1: pd_sleep(1) not asserted in OFF");
        check(pd_rstn(1)   = '0', "1: pd_rstn(1) not held in OFF");

        -- Switch it on again
        bus_write(PWRCR, x"00000000", "1111");
        poll_nibble(1, N_ON, ok);
        check(ok, "1: tile 1 did not wake to ON");
        check(pd_iso_en(1) = '0', "1: pd_iso_en(1) not released");
        check(pd_sleep(1)  = '0', "1: pd_sleep(1) not released");
        check(pd_rstn(1)   = '1', "1: pd_rstn(1) not released");

        -- 2: the strap is sampled once after reset and holds the boot
        strap_pad    <= '1';
        pgood_pad    <= '0';
        field_detect <= '0';
        do_reset;
        bus_read(PWRSTS, rd);
        check(rd(B_STRAP)       = '1', "2: STRAP not latched from strap_pad=1");
        check(rd(B_STRAP_VALID) = '1', "2: STRAP_VALID not set");
        check(rd(B_BOOT_HOLD)   = '1', "2: BOOT_HOLD not set (self-arm)");
        check(pgood_rstn = '0', "2: pgood_rstn not held (self-arm on !PGOOD)");

        -- A later change of the pad has no effect
        strap_pad <= '0';
        tick(6);
        bus_read(PWRSTS, rd);
        check(rd(B_STRAP)     = '1', "2: STRAP cleared on pad drop (not one-shot)");
        check(rd(B_BOOT_HOLD) = '1', "2: BOOT_HOLD released without PGOOD");

        -- 3: power good releases the gate, and a brownout closes it again
        pgood_pad <= '1';
        tick(6);
        bus_read(PWRSTS, rd);
        check(rd(B_BOOT_HOLD) = '0', "3: BOOT_HOLD not released on PGOOD");
        check(pgood_rstn = '1', "3: pgood_rstn not released on PGOOD");
        pgood_pad <= '0';
        tick(6);
        bus_read(PWRSTS, rd);
        check(rd(B_BOOT_HOLD) = '1', "3: BOOT_HOLD did not re-hold on brownout");
        check(pgood_rstn = '0', "3: pgood_rstn not re-held on brownout");
        pgood_pad <= '1';
        tick(6);
        bus_read(PWRSTS, rd);
        check(rd(B_BOOT_HOLD) = '0', "3: BOOT_HOLD not released on PGOOD return");

        -- 4: gate armed by software, which a brownout does not close again
        strap_pad    <= '0';
        pgood_pad    <= '0';
        field_detect <= '0';
        do_reset;
        bus_write(PWRWAKE, GATE_EN or RLS_PGOOD, "1111");
        tick(2);
        bus_read(PWRSTS, rd);
        check(rd(B_BOOT_HOLD)   = '1', "4: BOOT_HOLD not set on SW arm");
        check(rd(B_RLS_LATCHED) = '0', "4: RLS_LATCHED set before release");
        pgood_pad <= '1';
        tick(6);
        bus_read(PWRSTS, rd);
        check(rd(B_BOOT_HOLD)   = '0', "4: BOOT_HOLD not released on PGOOD");
        check(rd(B_RLS_LATCHED) = '1', "4: RLS_LATCHED not set after release");
        pgood_pad <= '0';
        tick(6);
        bus_read(PWRSTS, rd);
        check(rd(B_BOOT_HOLD)   = '0', "4: one-shot re-held on PGOOD drop");
        check(rd(B_RLS_LATCHED) = '1', "4: RLS_LATCHED lost after drop");

        -- 5: a source that is not enabled does not release the gate
        strap_pad    <= '0';
        pgood_pad    <= '0';
        field_detect <= '0';
        do_reset;
        bus_write(PWRWAKE, GATE_EN or RLS_PGOOD, "1111");
        field_detect <= '1';
        tick(10);
        bus_read(PWRSTS, rd);
        check(rd(B_FIELD_LIVE) = '1', "5: FIELD_LIVE not synced");
        check(rd(B_BOOT_HOLD)  = '1', "5: disabled field released the gate");

        -- Once enabled, the same input releases it
        bus_write(PWRWAKE, GATE_EN or RLS_PGOOD or RLS_FIELD, "1111");
        tick(4);
        bus_read(PWRSTS, rd);
        check(rd(B_BOOT_HOLD) = '0', "5: enabled field did not release");

        -- 6: with no source enabled, only the software release opens the gate
        strap_pad    <= '0';
        pgood_pad    <= '0';
        field_detect <= '0';
        do_reset;
        bus_write(PWRWAKE, GATE_EN, "1111");
        pgood_pad    <= '1';
        field_detect <= '1';
        tick(18);
        bus_read(PWRSTS, rd);
        check(rd(B_PGOOD_LIVE) = '1', "6: PGOOD_LIVE not high");
        check(rd(B_FIELD_LIVE) = '1', "6: FIELD_LIVE not high");
        check(rd(B_BOOT_HOLD)  = '1', "6: gate released with no enabled source");
        check(pgood_rstn = '0', "6: pgood_rstn released with no enabled source");
        bus_write(PWRWAKE, GATE_EN or SW_RELEASE, "1111");
        tick(4);
        bus_read(PWRSTS, rd);
        check(rd(B_BOOT_HOLD) = '0', "6: SW_RELEASE did not release");
        check(pgood_rstn = '1', "6: pgood_rstn not released by SW_RELEASE");

        -- 7: PWRWAKE readback and unused words
        strap_pad <= '0';
        pgood_pad <= '1';
        do_reset;
        bus_write(PWRWAKE, x"0000001F", "1111");
        bus_read(PWRWAKE, rd);
        check(rd = x"0000001F", "7: PWRWAKE 5-bit readback wrong");
        bus_write(PWRWAKE, x"FFFFFFFF", "1111");
        bus_read(PWRWAKE, rd);
        check(rd = x"0000001F", "7: PWRWAKE stored bits above 4:0");
        bus_write(PWRWAKE, x"00000000", "1111");

        -- The task-wake mask is clear after reset
        bus_read(7, rd);
        check(rd = x"00000000", "7: task-wake mask not 0");

        -- Unused words read zero
        bus_read(10, rd);
        check(rd = x"00000000", "7: word 10 not 0");
        bus_read(15, rd);
        check(rd = x"00000000", "7: word 15 not 0");

        -- So does a status word above the last tile
        if NSRW + 1 < PWRWAKE then
            bus_read(NSRW + 1, rd);
            check(rd = x"00000000", "7: PWRSR word above NSRW not 0");
        end if;

        -- 8: the boot gate and the tile sequence do not affect each other
        strap_pad    <= '0';
        pgood_pad    <= '1';
        field_detect <= '0';
        do_reset;

        -- Arm and release the gate in one write
        bus_write(PWRWAKE, GATE_EN or SW_RELEASE, "1111");
        tick(4);
        bus_read(PWRSTS, rd);
        check(rd(B_BOOT_HOLD)   = '0', "8: boot gate not released");
        check(rd(B_RLS_LATCHED) = '1', "8: boot gate release not latched");

        -- Switch tile 1 off and on
        bus_write(PWRCR, x"00000002", "1111");
        poll_nibble(1, N_OFF, ok);
        check(ok, "8: tile 1 did not gate while boot gate released");
        check(pd_rstn(1) = '0', "8: pd_rstn(1) not held in OFF (indep)");
        bus_write(PWRCR, x"00000000", "1111");
        poll_nibble(1, N_ON, ok);
        check(ok, "8: tile 1 did not wake while boot gate released");
        check(pd_rstn(1) = '1', "8: pd_rstn(1) not released after wake (indep)");

        -- The gate has not changed
        bus_read(PWRSTS, rd);
        check(rd(B_BOOT_HOLD) = '0', "8: tile activity disturbed the boot gate");

        -- 9: task wake
        strap_pad    <= '0';
        pgood_pad    <= '1';
        field_detect <= '0';
        task_wake    <= '0';
        do_reset;

        -- 9a: the wake mask holds one bit for each tile
        bus_read(TASKWKM, rd);
        check(rd = x"00000000", "9a: TASKWKM not 0 at reset");
        for h in 1 to NHARTS-1 loop
            wv := (others => '0');
            wv(h) := '1';
            bus_write(TASKWKM, wv, "1111");
            bus_read(TASKWKM, rd);
            check(rd = wv, "9a: TASKWKM walking-1 bit " & integer'image(h) & " readback wrong");
        end loop;

        -- Bit 0 stands for hart 0, which is always on
        bus_write(TASKWKM, x"00000001", "1111");
        bus_read(TASKWKM, rd);
        check(rd = x"00000000", "9a: TASKWKM bit 0 not RO 0");

        -- The bit above the last tile does not exist
        wv := (others => '0');
        wv(NHARTS) := '1';
        bus_write(TASKWKM, wv, "1111");
        bus_read(TASKWKM, rd);
        check(rd = x"00000000", "9a: TASKWKM out-of-range bit not RO 0");

        -- All ones leaves only the tile bits set
        bus_write(TASKWKM, x"FFFFFFFF", "1111");
        exp := (others => '0');
        exp(NHARTS-1 downto 1) := (others => '1');
        bus_read(TASKWKM, rd);
        check(rd = exp, "9a: TASKWKM all-ones write did not mask to NHARTS-1:1");
        bus_write(TASKWKM, x"00000000", "1111");

        -- 9b: a pulse wakes a tile in the mask
        bus_write(PWRCR, x"00000002", "1111");
        poll_nibble(1, N_OFF, ok);
        check(ok, "9b: tile 1 did not reach OFF before task-wake");
        wv := (others => '0');
        wv(1) := '1';
        bus_write(TASKWKM, wv, "1111");
        pulse_task_wake;
        bus_read(PWRCR, rd);
        check(rd(1) = '0', "9b: task_wake did not clear gate_req(1)");
        poll_nibble(1, N_ON, ok);
        check(ok, "9b: tile 1 did not sequence rail-up after task_wake");
        check(pd_iso_en(1) = '0', "9b: pd_iso_en(1) not released after task-wake");
        check(pd_sleep(1)  = '0', "9b: pd_sleep(1) not released after task-wake");
        check(pd_rstn(1)   = '1', "9b: pd_rstn(1) not released after task-wake");
        bus_write(TASKWKM, x"00000000", "1111");

        -- 9c: with an empty mask a pulse does nothing
        bus_write(PWRCR, x"00000002", "1111");
        poll_nibble(1, N_OFF, ok);
        check(ok, "9c: tile 1 did not reach OFF before mask=0 pulse");
        pulse_task_wake;
        tick(4);
        bus_read(PWRCR, rd);
        check(rd(1) = '1', "9c: mask=0 task_wake cleared gate_req(1)");
        bus_read(PWRSR0, sr);
        check(sr(4*1+3 downto 4*1) = N_OFF, "9c: mask=0 task_wake moved tile 1 out of OFF");

        -- Wake tile 1 through the register
        bus_write(PWRCR, x"00000000", "1111");
        poll_nibble(1, N_ON, ok);
        check(ok, "9c: tile 1 did not wake via PWRCR after mask=0 pulse check");

        -- 9d: a pulse wakes only the tile in the mask
        bus_write(PWRCR, x"00000006", "1111");
        poll_nibble(1, N_OFF, ok);
        poll_nibble(2, N_OFF, ok2);
        check(ok  and ok2, "9d: tiles 1/2 did not both reach OFF");
        wv := (others => '0');
        wv(1) := '1';
        bus_write(TASKWKM, wv, "1111");
        pulse_task_wake;
        bus_read(PWRCR, rd);
        check(rd(1) = '0', "9d: masked tile 1 did not clear");
        check(rd(2) = '1', "9d: unmasked tile 2 was disturbed");
        poll_nibble(1, N_ON, ok);
        check(ok, "9d: masked tile 1 did not wake");
        bus_read(PWRSR0, sr);
        check(sr(4*2+3 downto 4*2) = N_OFF, "9d: unmasked tile 2 left OFF");
        check(pd_rstn(2) = '0', "9d: unmasked tile 2 pd_rstn disturbed");
        bus_write(TASKWKM, x"00000000", "1111");
        bus_write(PWRCR, x"00000000", "1111");
        poll_nibble(2, N_ON, ok2);
        check(ok2, "9d: tile 2 did not wake on cleanup");

        -- 9e: a pulse in the same cycle as a register write wins for the tiles in the mask
        wv := (others => '0');
        wv(1) := '1';
        bus_write(TASKWKM, wv, "1111");
        wait until rising_edge(clk);
        en    <= '1';
        we    <= "1111";
        addr  <= conv_std_logic_vector(PWRCR, 4);
        wdata <= x"00000006";
        task_wake <= '1';
        wait until rising_edge(clk);
        en        <= '0';
        we        <= "0000";
        task_wake <= '0';
        wait until rising_edge(clk);
        bus_read(PWRCR, rd);
        check(rd(1) = '0', "9e: merge did not let task win the masked bit");
        check(rd(2) = '1', "9e: merge did not preserve the CPU value on the unmasked bit");
        poll_nibble(2, N_OFF, ok);
        check(ok, "9e: unmasked tile 2 did not gate per the CPU write");
        bus_read(PWRSR0, sr);
        check(sr(4*1+3 downto 4*1) = N_ON, "9e: masked tile 1 was gated despite task_wake clearing its bit");
        bus_write(TASKWKM, x"00000000", "1111");
        bus_write(PWRCR, x"00000000", "1111");
        poll_nibble(2, N_ON, ok2);
        check(ok2, "9e: tile 2 did not wake on cleanup");

        -- 9f: pulses do not disturb the boot gate
        strap_pad    <= '0';
        pgood_pad    <= '1';
        field_detect <= '0';
        do_reset;
        bus_read(PWRSTS, rd);
        check(pgood_rstn      = '1', "9f: pgood_rstn not released before task_wake probing");
        check(rd(B_BOOT_HOLD) = '0', "9f: BOOT_HOLD set before task_wake probing");
        wv := (others => '0');
        wv(NHARTS-1 downto 1) := (others => '1');
        bus_write(TASKWKM, wv, "1111");
        pulse_task_wake;
        pulse_task_wake;
        pulse_task_wake;
        tick(4);
        check(pgood_rstn = '1', "9f: pgood_rstn disturbed by task_wake pulses");
        bus_read(PWRSTS, rd);
        check(rd(B_BOOT_HOLD)   = '0', "9f: BOOT_HOLD disturbed by task_wake pulses");
        check(rd(B_RLS_LATCHED) = '0', "9f: RLS_LATCHED disturbed by task_wake pulses");
        bus_write(TASKWKM, x"00000000", "1111");

        -- 10: PWRCR readback and byte lanes
        strap_pad    <= '0';
        pgood_pad    <= '1';
        field_detect <= '0';
        do_reset;

        -- 10a: only the tile bits can be set
        bus_read(PWRCR, rd);
        check(rd = x"00000000", "10a: PWRCR not 0 at reset");
        bus_write(PWRCR, x"00000001", "1111");
        bus_read(PWRCR, rd);
        check(rd = x"00000000", "10a: PWRCR bit 0 not RO 0");
        wv := (others => '0');
        wv(NHARTS) := '1';
        bus_write(PWRCR, wv, "1111");
        bus_read(PWRCR, rd);
        check(rd = x"00000000", "10a: PWRCR out-of-range bit not RO 0");
        bus_write(PWRCR, x"FFFFFFFF", "1111");
        exp := (others => '0');
        exp(NHARTS-1 downto 1) := (others => '1');
        bus_read(PWRCR, rd);
        check(rd = exp, "10a: PWRCR all-ones write did not mask to NHARTS-1:1");
        bus_write(PWRCR, x"00000000", "1111");
        for h in 1 to NHARTS-1 loop
            poll_nibble(h, N_ON, ok);
            check(ok, "10a: tile did not wake after the all-ones probe");
        end loop;

        -- 10b: a write without lane 0 is ignored, and lane 0 alone writes the whole word
        bus_write(PWRWAKE, x"0000001F", "1111");
        bus_write(PWRWAKE, x"00000000", "1110");
        bus_read(PWRWAKE, rd);
        check(rd = x"0000001F", "10b: PWRWAKE took a write lane 0 did not carry");
        bus_write(PWRWAKE, x"00000000", "1111");
        wv := (others => '0');
        wv(1) := '1';
        bus_write(TASKWKM, wv, "1111");
        bus_write(TASKWKM, x"00000000", "1110");
        bus_read(TASKWKM, rd);
        check(rd = wv, "10b: TASKWKM took a write lane 0 did not carry");
        bus_write(TASKWKM, x"00000000", "1111");
        bus_write(PWRCR, wv, "0001");
        bus_read(PWRCR, rd);
        check(rd = wv, "10b: PWRCR did not take a lane-0-only write");
        bus_write(PWRCR, x"00000000", "1110");
        bus_read(PWRCR, rd);
        check(rd = wv, "10b: PWRCR took a write lane 0 did not carry");
        bus_write(PWRCR, x"00000000", "1111");
        poll_nibble(1, N_ON, ok);
        check(ok, "10b: tile 1 did not wake on cleanup");

        -- 10c: with many harts, lane 0 also writes the bits above it
        if NHARTS > 9 then
            exp := (others => '0');
            exp(NHARTS-1 downto 8) := (others => '1');
            bus_write(PWRCR, exp, "0001");
            bus_read(PWRCR, rd);
            check(rd = exp, "10c: a lane-0 write did not reach the gate bits above lane 0");
            bus_write(PWRCR, x"00000000", "0001");
            for h in 8 to NHARTS-1 loop
                poll_nibble(h, N_ON, ok);
                check(ok, "10c: a high tile did not wake on cleanup");
            end loop;
        end if;

        -- Verdict
        tick(2);
        if fails = 0 then
            report "ALL TESTS PASSED" severity note;
        else
            report "TB FAILED: " & integer'image(fails) severity error;
        end if;
        done <= true;
        wait;
    end process;

end architecture;
