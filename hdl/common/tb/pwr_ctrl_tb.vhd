-- VestaRV: power controller testbench
-- Checks the power sequence of each tile, the boot gate, the strap input and the task wake

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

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

    -- Pass and fail counts
    shared variable sb : scoreboard;

    -- Register word offsets, which must match the power controller
    constant PWRCR   : natural := 0;
    constant PWRSR0  : natural := 1;
    constant PWRWAKE : natural := 5;
    constant PWRSTS  : natural := 6;
    constant TASKWKM : natural := 7;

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

    -- PWRCR and wake mask bits of all tiles
    constant ALL_TILES : std_logic_vector(31 downto 0) :=
        (31 downto NHARTS => '0') & (NHARTS - 1 downto 1 => '1') & '0';

    -- Limit on polling, which must grow with the wake delays of the controller
    constant POLL_CYCLES : natural := T_RAIL + 4 * T_SEQ + 192;
    constant POLL_READS  : natural := (POLL_CYCLES + 2) / 3;

begin

    -- === Clock and time limit ===
    clock_gen(clk, CLK_PERIOD);
    time_limit("PWR_CTRL_TB", 1 ms);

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

        -- Mask with one bit set
        function one_bit(n : natural) return std_logic_vector is
            variable v : std_logic_vector(31 downto 0) := (others => '0');
        begin
            v(n) := '1';
            return v;
        end function;

        -- Reads a register, with the data valid in the cycle after the strobe
        procedure bus_read(
            slot       : natural;
            variable v : out std_logic_vector(31 downto 0)) is
        begin
            wait_rising(clk);
            en   <= '1';
            we   <= "0000";
            addr <= std_logic_vector(to_unsigned(slot, 4));
            wait_rising(clk);
            en <= '0';
            wait_rising(clk);
            v := rdata;
        end procedure;

        -- Writes chosen byte lanes of a register, with a task wake in the same cycle if asked
        procedure bus_write(
            slot  : natural;
            v     : std_logic_vector(31 downto 0);
            lanes : std_logic_vector(3 downto 0) := "1111";
            wake  : std_logic := '0') is
        begin
            wait_rising(clk);
            en        <= '1';
            we        <= lanes;
            addr      <= std_logic_vector(to_unsigned(slot, 4));
            wdata     <= v;
            task_wake <= wake;
            wait_rising(clk);
            en        <= '0';
            we        <= "0000";
            task_wake <= '0';
            wait_rising(clk);
        end procedure;

        -- Pulses the task wake for one clock
        procedure pulse_task_wake is
        begin
            wait_rising(clk);
            task_wake <= '1';
            wait_rising(clk);
            task_wake <= '0';
            wait_rising(clk);
        end procedure;

        -- Reads a register and checks it
        procedure check_reg(
            slot : natural;
            exp  : std_logic_vector(31 downto 0);
            msg  : string) is
            variable got : std_logic_vector(31 downto 0);
        begin
            bus_read(slot, got);
            sb.check(got = exp, msg);
        end procedure;

        -- Reads a register and checks one bit
        procedure check_reg_bit(
            slot    : natural;
            bit_idx : natural;
            exp     : std_logic;
            msg     : string) is
            variable got : std_logic_vector(31 downto 0);
        begin
            bus_read(slot, got);
            sb.check(got(bit_idx) = exp, msg);
        end procedure;

        -- Resets with the pads already set, and waits until the strap has been sampled
        procedure do_reset(
            strap : std_logic;
            pgood : std_logic;
            field : std_logic := '0') is
        begin
            strap_pad    <= strap;
            pgood_pad    <= pgood;
            field_detect <= field;
            resetn       <= '0';
            wait_rising(clk, 4);
            resetn <= '1';
            wait_rising(clk, STRAP_SETTLE + 6);
        end procedure;

        -- Checks that a tile is in a state now
        procedure check_tile(
            hart  : natural;
            state : std_logic_vector(3 downto 0);
            msg   : string) is
            variable got : std_logic_vector(31 downto 0);
        begin
            bus_read(PWRSR0 + hart / 8, got);
            sb.check(got(4 * (hart mod 8) + 3 downto 4 * (hart mod 8)) = state, msg);
        end procedure;

        -- Checks that a tile reaches a state within the limit
        procedure wait_tile(
            hart  : natural;
            state : std_logic_vector(3 downto 0);
            msg   : string) is
            variable got : std_logic_vector(31 downto 0);
            variable lsb : natural;
        begin
            lsb := 4 * (hart mod 8);
            for i in 1 to POLL_READS loop
                bus_read(PWRSR0 + hart / 8, got);
                exit when got(lsb + 3 downto lsb) = state;
            end loop;
            sb.check(got(lsb + 3 downto lsb) = state, msg);
        end procedure;

        -- Group 1: without a boot gate, and a tile switched off and on
        procedure test_no_gate is
            variable rd : std_logic_vector(31 downto 0);
        begin
            do_reset(strap => '0', pgood => '1');
            sb.check(pgood_rstn = '1', "1: pgood_rstn not released after reset");
            check_reg(PWRCR, x"00000000", "1: PWRCR not 0 at reset");
            check_reg(PWRWAKE, x"00000000", "1: PWRWAKE not 0 at reset");
            bus_read(PWRSTS, rd);
            sb.check(rd(B_PGOOD_LIVE)  = '1', "1: PGOOD_LIVE not 1");
            sb.check(rd(B_STRAP)       = '0', "1: STRAP set with strap_pad=0");
            sb.check(rd(B_STRAP_VALID) = '1', "1: STRAP_VALID not set after settle");
            sb.check(rd(B_BOOT_HOLD)   = '0', "1: BOOT_HOLD set with no arm");

            -- Switch tile 1 off
            bus_write(PWRCR, x"00000002");
            wait_tile(1, N_OFF, "1: tile 1 did not reach OFF");
            sb.check(pd_iso_en(1) = '1', "1: pd_iso_en(1) not asserted in OFF");
            sb.check(pd_sleep(1)  = '1', "1: pd_sleep(1) not asserted in OFF");
            sb.check(pd_rstn(1)   = '0', "1: pd_rstn(1) not held in OFF");

            -- Switch it on again
            bus_write(PWRCR, x"00000000");
            wait_tile(1, N_ON, "1: tile 1 did not wake to ON");
            sb.check(pd_iso_en(1) = '0', "1: pd_iso_en(1) not released");
            sb.check(pd_sleep(1)  = '0', "1: pd_sleep(1) not released");
            sb.check(pd_rstn(1)   = '1', "1: pd_rstn(1) not released");
        end procedure;

        -- Group 2: the strap is sampled once after reset and holds the boot
        procedure test_strap is
            variable rd : std_logic_vector(31 downto 0);
        begin
            do_reset(strap => '1', pgood => '0');
            bus_read(PWRSTS, rd);
            sb.check(rd(B_STRAP)       = '1', "2: STRAP not latched from strap_pad=1");
            sb.check(rd(B_STRAP_VALID) = '1', "2: STRAP_VALID not set");
            sb.check(rd(B_BOOT_HOLD)   = '1', "2: BOOT_HOLD not set (self-arm)");
            sb.check(pgood_rstn = '0', "2: pgood_rstn not held (self-arm on !PGOOD)");

            -- A later change of the pad has no effect
            strap_pad <= '0';
            wait_rising(clk, 6);
            bus_read(PWRSTS, rd);
            sb.check(rd(B_STRAP)     = '1', "2: STRAP cleared on pad drop (not one-shot)");
            sb.check(rd(B_BOOT_HOLD) = '1', "2: BOOT_HOLD released without PGOOD");
        end procedure;

        -- Group 3: power good releases the gate, and a brownout closes it again
        procedure test_power_good is
        begin
            pgood_pad <= '1';
            wait_rising(clk, 6);
            check_reg_bit(PWRSTS, B_BOOT_HOLD, '0', "3: BOOT_HOLD not released on PGOOD");
            sb.check(pgood_rstn = '1', "3: pgood_rstn not released on PGOOD");
            pgood_pad <= '0';
            wait_rising(clk, 6);
            check_reg_bit(PWRSTS, B_BOOT_HOLD, '1', "3: BOOT_HOLD did not re-hold on brownout");
            sb.check(pgood_rstn = '0', "3: pgood_rstn not re-held on brownout");
            pgood_pad <= '1';
            wait_rising(clk, 6);
            check_reg_bit(PWRSTS, B_BOOT_HOLD, '0', "3: BOOT_HOLD not released on PGOOD return");
        end procedure;

        -- Group 4: gate armed by software, which a brownout does not close again
        procedure test_software_arm is
            variable rd : std_logic_vector(31 downto 0);
        begin
            do_reset(strap => '0', pgood => '0');
            bus_write(PWRWAKE, GATE_EN or RLS_PGOOD);
            wait_rising(clk, 2);
            bus_read(PWRSTS, rd);
            sb.check(rd(B_BOOT_HOLD)   = '1', "4: BOOT_HOLD not set on SW arm");
            sb.check(rd(B_RLS_LATCHED) = '0', "4: RLS_LATCHED set before release");
            pgood_pad <= '1';
            wait_rising(clk, 6);
            bus_read(PWRSTS, rd);
            sb.check(rd(B_BOOT_HOLD)   = '0', "4: BOOT_HOLD not released on PGOOD");
            sb.check(rd(B_RLS_LATCHED) = '1', "4: RLS_LATCHED not set after release");
            pgood_pad <= '0';
            wait_rising(clk, 6);
            bus_read(PWRSTS, rd);
            sb.check(rd(B_BOOT_HOLD)   = '0', "4: one-shot re-held on PGOOD drop");
            sb.check(rd(B_RLS_LATCHED) = '1', "4: RLS_LATCHED lost after drop");
        end procedure;

        -- Group 5: a source that is not enabled does not release the gate
        procedure test_field_release is
            variable rd : std_logic_vector(31 downto 0);
        begin
            do_reset(strap => '0', pgood => '0');
            bus_write(PWRWAKE, GATE_EN or RLS_PGOOD);
            field_detect <= '1';
            wait_rising(clk, 10);
            bus_read(PWRSTS, rd);
            sb.check(rd(B_FIELD_LIVE) = '1', "5: FIELD_LIVE not synced");
            sb.check(rd(B_BOOT_HOLD)  = '1', "5: disabled field released the gate");

            -- Once enabled, the same input releases it
            bus_write(PWRWAKE, GATE_EN or RLS_PGOOD or RLS_FIELD);
            wait_rising(clk, 4);
            check_reg_bit(PWRSTS, B_BOOT_HOLD, '0', "5: enabled field did not release");
        end procedure;

        -- Group 6: with no source enabled, only the software release opens the gate
        procedure test_software_release is
            variable rd : std_logic_vector(31 downto 0);
        begin
            do_reset(strap => '0', pgood => '0');
            bus_write(PWRWAKE, GATE_EN);
            pgood_pad    <= '1';
            field_detect <= '1';
            wait_rising(clk, 18);
            bus_read(PWRSTS, rd);
            sb.check(rd(B_PGOOD_LIVE) = '1', "6: PGOOD_LIVE not high");
            sb.check(rd(B_FIELD_LIVE) = '1', "6: FIELD_LIVE not high");
            sb.check(rd(B_BOOT_HOLD)  = '1', "6: gate released with no enabled source");
            sb.check(pgood_rstn = '0', "6: pgood_rstn released with no enabled source");
            bus_write(PWRWAKE, GATE_EN or SW_RELEASE);
            wait_rising(clk, 4);
            check_reg_bit(PWRSTS, B_BOOT_HOLD, '0', "6: SW_RELEASE did not release");
            sb.check(pgood_rstn = '1', "6: pgood_rstn not released by SW_RELEASE");
        end procedure;

        -- Group 7: PWRWAKE readback and unused words
        procedure test_registers is
        begin
            do_reset(strap => '0', pgood => '1', field => '1');
            bus_write(PWRWAKE, x"0000001F");
            check_reg(PWRWAKE, x"0000001F", "7: PWRWAKE 5-bit readback wrong");
            bus_write(PWRWAKE, x"FFFFFFFF");
            check_reg(PWRWAKE, x"0000001F", "7: PWRWAKE stored bits above 4:0");
            bus_write(PWRWAKE, x"00000000");

            -- The task-wake mask is clear after reset
            check_reg(TASKWKM, x"00000000", "7: task-wake mask not 0");

            -- Unused words read zero
            check_reg(10, x"00000000", "7: word 10 not 0");
            check_reg(15, x"00000000", "7: word 15 not 0");

            -- So does a status word above the last tile
            if NSRW + 1 < PWRWAKE then
                check_reg(NSRW + 1, x"00000000", "7: PWRSR word above NSRW not 0");
            end if;
        end procedure;

        -- Group 8: the boot gate and the tile sequence do not affect each other
        procedure test_gate_and_tile is
            variable rd : std_logic_vector(31 downto 0);
        begin
            do_reset(strap => '0', pgood => '1');

            -- Arm and release the gate in one write
            bus_write(PWRWAKE, GATE_EN or SW_RELEASE);
            wait_rising(clk, 4);
            bus_read(PWRSTS, rd);
            sb.check(rd(B_BOOT_HOLD)   = '0', "8: boot gate not released");
            sb.check(rd(B_RLS_LATCHED) = '1', "8: boot gate release not latched");

            -- Switch tile 1 off and on
            bus_write(PWRCR, x"00000002");
            wait_tile(1, N_OFF, "8: tile 1 did not gate while boot gate released");
            sb.check(pd_rstn(1) = '0', "8: pd_rstn(1) not held in OFF (indep)");
            bus_write(PWRCR, x"00000000");
            wait_tile(1, N_ON, "8: tile 1 did not wake while boot gate released");
            sb.check(pd_rstn(1) = '1', "8: pd_rstn(1) not released after wake (indep)");

            -- The gate has not changed
            check_reg_bit(PWRSTS, B_BOOT_HOLD, '0', "8: tile activity disturbed the boot gate");
        end procedure;

        -- Group 9a: the wake mask holds one bit for each tile
        procedure test_wake_mask is
        begin
            do_reset(strap => '0', pgood => '1');
            check_reg(TASKWKM, x"00000000", "9a: TASKWKM not 0 at reset");
            for h in 1 to NHARTS-1 loop
                bus_write(TASKWKM, one_bit(h));
                check_reg(TASKWKM, one_bit(h), "9a: TASKWKM walking-1 bit " & integer'image(h) & " readback wrong");
            end loop;

            -- Bit 0 stands for hart 0, which is always on
            bus_write(TASKWKM, x"00000001");
            check_reg(TASKWKM, x"00000000", "9a: TASKWKM bit 0 not RO 0");

            -- The bit above the last tile does not exist
            bus_write(TASKWKM, one_bit(NHARTS));
            check_reg(TASKWKM, x"00000000", "9a: TASKWKM out-of-range bit not RO 0");

            -- All ones leaves only the tile bits set
            bus_write(TASKWKM, x"FFFFFFFF");
            check_reg(TASKWKM, ALL_TILES, "9a: TASKWKM all-ones write did not mask to NHARTS-1:1");
            bus_write(TASKWKM, x"00000000");
        end procedure;

        -- Group 9b: a pulse wakes a tile in the mask
        procedure test_task_wake is
        begin
            bus_write(PWRCR, x"00000002");
            wait_tile(1, N_OFF, "9b: tile 1 did not reach OFF before task-wake");
            bus_write(TASKWKM, one_bit(1));
            pulse_task_wake;
            check_reg_bit(PWRCR, 1, '0', "9b: task_wake did not clear gate_req(1)");
            wait_tile(1, N_ON, "9b: tile 1 did not sequence rail-up after task_wake");
            sb.check(pd_iso_en(1) = '0', "9b: pd_iso_en(1) not released after task-wake");
            sb.check(pd_sleep(1)  = '0', "9b: pd_sleep(1) not released after task-wake");
            sb.check(pd_rstn(1)   = '1', "9b: pd_rstn(1) not released after task-wake");
            bus_write(TASKWKM, x"00000000");

            -- 9c: with an empty mask a pulse does nothing
            bus_write(PWRCR, x"00000002");
            wait_tile(1, N_OFF, "9c: tile 1 did not reach OFF before mask=0 pulse");
            pulse_task_wake;
            wait_rising(clk, 4);
            check_reg_bit(PWRCR, 1, '1', "9c: mask=0 task_wake cleared gate_req(1)");
            check_tile(1, N_OFF, "9c: mask=0 task_wake moved tile 1 out of OFF");

            -- Wake tile 1 through the register
            bus_write(PWRCR, x"00000000");
            wait_tile(1, N_ON, "9c: tile 1 did not wake via PWRCR after mask=0 pulse check");
        end procedure;

        -- Group 9d: a pulse wakes only the tile in the mask
        procedure test_task_wake_two_tiles is
            variable rd : std_logic_vector(31 downto 0);
        begin
            bus_write(PWRCR, x"00000006");
            wait_tile(1, N_OFF, "9d: tiles 1/2 did not both reach OFF");
            wait_tile(2, N_OFF, "9d: tiles 1/2 did not both reach OFF");
            bus_write(TASKWKM, one_bit(1));
            pulse_task_wake;
            bus_read(PWRCR, rd);
            sb.check(rd(1) = '0', "9d: masked tile 1 did not clear");
            sb.check(rd(2) = '1', "9d: unmasked tile 2 was disturbed");
            wait_tile(1, N_ON, "9d: masked tile 1 did not wake");
            check_tile(2, N_OFF, "9d: unmasked tile 2 left OFF");
            sb.check(pd_rstn(2) = '0', "9d: unmasked tile 2 pd_rstn disturbed");
            bus_write(TASKWKM, x"00000000");
            bus_write(PWRCR, x"00000000");
            wait_tile(2, N_ON, "9d: tile 2 did not wake on cleanup");

            -- 9e: a pulse in the same cycle as a register write wins for the tiles in the mask
            bus_write(TASKWKM, one_bit(1));
            bus_write(PWRCR, x"00000006", wake => '1');
            bus_read(PWRCR, rd);
            sb.check(rd(1) = '0', "9e: merge did not let task win the masked bit");
            sb.check(rd(2) = '1', "9e: merge did not preserve the CPU value on the unmasked bit");
            wait_tile(2, N_OFF, "9e: unmasked tile 2 did not gate per the CPU write");
            check_tile(1, N_ON, "9e: masked tile 1 was gated despite task_wake clearing its bit");
            bus_write(TASKWKM, x"00000000");
            bus_write(PWRCR, x"00000000");
            wait_tile(2, N_ON, "9e: tile 2 did not wake on cleanup");
        end procedure;

        -- Group 9f: pulses do not disturb the boot gate
        procedure test_task_wake_gate is
            variable rd : std_logic_vector(31 downto 0);
        begin
            do_reset(strap => '0', pgood => '1');
            bus_read(PWRSTS, rd);
            sb.check(pgood_rstn      = '1', "9f: pgood_rstn not released before task_wake probing");
            sb.check(rd(B_BOOT_HOLD) = '0', "9f: BOOT_HOLD set before task_wake probing");
            bus_write(TASKWKM, ALL_TILES);
            pulse_task_wake;
            pulse_task_wake;
            pulse_task_wake;
            wait_rising(clk, 4);
            sb.check(pgood_rstn = '1', "9f: pgood_rstn disturbed by task_wake pulses");
            bus_read(PWRSTS, rd);
            sb.check(rd(B_BOOT_HOLD)   = '0', "9f: BOOT_HOLD disturbed by task_wake pulses");
            sb.check(rd(B_RLS_LATCHED) = '0', "9f: RLS_LATCHED disturbed by task_wake pulses");
            bus_write(TASKWKM, x"00000000");
        end procedure;

        -- Group 10: PWRCR readback and byte lanes
        procedure test_power_control is
        begin
            do_reset(strap => '0', pgood => '1');

            -- 10a: only the tile bits can be set
            check_reg(PWRCR, x"00000000", "10a: PWRCR not 0 at reset");
            bus_write(PWRCR, x"00000001");
            check_reg(PWRCR, x"00000000", "10a: PWRCR bit 0 not RO 0");
            bus_write(PWRCR, one_bit(NHARTS));
            check_reg(PWRCR, x"00000000", "10a: PWRCR out-of-range bit not RO 0");
            bus_write(PWRCR, x"FFFFFFFF");
            check_reg(PWRCR, ALL_TILES, "10a: PWRCR all-ones write did not mask to NHARTS-1:1");
            bus_write(PWRCR, x"00000000");
            for h in 1 to NHARTS-1 loop
                wait_tile(h, N_ON, "10a: tile did not wake after the all-ones probe");
            end loop;

            -- 10b: a write without lane 0 is ignored, and lane 0 alone writes the whole word
            bus_write(PWRWAKE, x"0000001F");
            bus_write(PWRWAKE, x"00000000", "1110");
            check_reg(PWRWAKE, x"0000001F", "10b: PWRWAKE took a write lane 0 did not carry");
            bus_write(PWRWAKE, x"00000000");
            bus_write(TASKWKM, one_bit(1));
            bus_write(TASKWKM, x"00000000", "1110");
            check_reg(TASKWKM, one_bit(1), "10b: TASKWKM took a write lane 0 did not carry");
            bus_write(TASKWKM, x"00000000");
            bus_write(PWRCR, one_bit(1), "0001");
            check_reg(PWRCR, one_bit(1), "10b: PWRCR did not take a lane-0-only write");
            bus_write(PWRCR, x"00000000", "1110");
            check_reg(PWRCR, one_bit(1), "10b: PWRCR took a write lane 0 did not carry");
            bus_write(PWRCR, x"00000000");
            wait_tile(1, N_ON, "10b: tile 1 did not wake on cleanup");

            -- 10c: with many harts, lane 0 also writes the bits above it
            if NHARTS > 9 then
                bus_write(PWRCR, ALL_TILES and x"FFFFFF00", "0001");
                check_reg(
                    PWRCR,
                    ALL_TILES and x"FFFFFF00",
                    "10c: a lane-0 write did not reach the gate bits above lane 0");
                bus_write(PWRCR, x"00000000", "0001");
                for h in 8 to NHARTS-1 loop
                    wait_tile(h, N_ON, "10c: a high tile did not wake on cleanup");
                end loop;
            end if;
        end procedure;

    begin
        test_no_gate;
        test_strap;
        test_power_good;
        test_software_arm;
        test_field_release;
        test_software_release;
        test_registers;
        test_gate_and_tile;
        test_wake_mask;
        test_task_wake;
        test_task_wake_two_tiles;
        test_task_wake_gate;
        test_power_control;

        -- Verdict
        wait_rising(clk, 2);
        sb.finish("PWR_CTRL_TB", pass_text => "ALL TESTS PASSED");
        wait;
    end process;

end architecture;