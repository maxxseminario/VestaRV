-- VestaRV: helpers for the 1-Wire testbench
-- Timing windows come from the 1-Wire specification, in ticks of half a microsecond
-- A poll that times out returns done_ok false, which the bench must check

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

package onewire_bfm_pkg is

    -- === Register map ===
    constant OW_SLOT_CR  : natural := 0;
    -- Writing the lowest byte of the command register starts an operation
    constant OW_SLOT_CMD : natural := 1;
    constant OW_SLOT_TX  : natural := 2;
    constant OW_SLOT_RX  : natural := 3;
    constant OW_SLOT_DIV : natural := 4;
    constant OW_SLOT_SR  : natural := 5;
    constant OW_SLOT_SPU : natural := 6;

    -- Control bits
    constant OW_CR_OWEN  : natural := 0;
    constant OW_CR_ODS   : natural := 1;
    constant OW_CR_SPUEN : natural := 2;
    constant OW_CR_TCIE  : natural := 3;
    constant OW_CR_ERRIE : natural := 4;

    -- Operations, in the low bits of the command word
    constant OW_OP_RESET  : std_logic_vector(2 downto 0) := "000";
    constant OW_OP_WRBIT  : std_logic_vector(2 downto 0) := "001";
    constant OW_OP_RDBIT  : std_logic_vector(2 downto 0) := "010";
    constant OW_OP_WRBYTE : std_logic_vector(2 downto 0) := "011";
    constant OW_OP_RDBYTE : std_logic_vector(2 downto 0) := "100";

    -- Status bits
    constant OW_SR_BUSY   : natural := 0;
    constant OW_SR_TCIF   : natural := 1;
    constant OW_SR_PRES   : natural := 2;
    constant OW_SR_NOPRES : natural := 3;
    constant OW_SR_SHORT  : natural := 4;

    -- === Timing ===
    -- Allowed low times: reset, write 0, write 1 and read, at standard and overdrive speed
    constant OW_T_RSTL_STD_MIN : natural := 960;
    constant OW_T_RSTL_STD_MAX : natural := 1280;
    constant OW_T_RSTL_OD_MIN  : natural := 96;
    constant OW_T_RSTL_OD_MAX  : natural := 160;
    constant OW_T_W0L_STD_MIN  : natural := 120;
    constant OW_T_W0L_STD_MAX  : natural := 240;
    constant OW_T_W0L_OD_MIN   : natural := 15;
    constant OW_T_W0L_OD_MAX   : natural := 28;
    constant OW_T_W1L_STD_MIN  : natural := 2;
    constant OW_T_W1L_STD_MAX  : natural := 30;
    constant OW_T_W1L_OD_MIN   : natural := 2;
    constant OW_T_W1L_OD_MAX   : natural := 4;
    constant OW_T_RL_STD_MIN   : natural := 2;
    constant OW_T_RL_STD_MAX   : natural := 30;
    constant OW_T_RL_OD_MIN    : natural := 2;
    constant OW_T_RL_OD_MAX    : natural := 4;

    -- Longest pulse taken as a 1, about midway between the two windows
    constant OW_WBIT_THRESH_STD : natural := 60;
    constant OW_WBIT_THRESH_OD  : natural := 9;

    -- Presence pulse: covers the sample point and ends well before the slot does
    constant OW_PRES_HOLD_STD : natural := 200;
    constant OW_PRES_HOLD_OD  : natural := 25;
    -- Read of a 0: holds the line past the sample point, but not into the next slot
    constant OW_RD_HOLD_STD : natural := 60;
    constant OW_RD_HOLD_OD  : natural := 8;
    -- Stuck line: starts after the presence sample and before the recovery check
    constant OW_STUCK_DELAY_STD : natural := 300;
    constant OW_STUCK_DELAY_OD  : natural := 40;

    -- Longest status poll
    constant OW_POLL_GUARD : natural := 6000;

    -- === Model settings ===
    -- Settings of the next operation, taken by the model at a rising edge of arm
    type ow_target_cfg_t is record
        op         : std_logic_vector(2 downto 0);
        ods        : std_logic;
        present    : boolean;
        stuck_low  : boolean;
        rd_pattern : std_logic_vector(7 downto 0);
        corrupt    : boolean;
        arm        : std_logic;
    end record;

    constant OW_TARGET_CFG_IDLE : ow_target_cfg_t := (
        op         => OW_OP_RESET,
        ods        => '0',
        present    => true,
        stuck_low  => false,
        rd_pattern => x"A5",
        corrupt    => false,
        arm        => '0'
    );

    -- Sets up the model for one operation
    -- stuck holds the line low like a short, and corrupt marks each pulse as wrong
    procedure ow_arm(
        signal cfg : inout ow_target_cfg_t;
        op         : in    std_logic_vector(2 downto 0);
        ods        : in    std_logic                    := '0';
        present    : in    boolean                      := true;
        stuck      : in    boolean                      := false;
        pattern    : in    std_logic_vector(7 downto 0) := x"00";
        corrupt    : in    boolean                      := false);

    -- === Register words and polls ===
    -- Command word
    function ow_mk_cmd(
        op     : std_logic_vector(2 downto 0);
        bitval : std_logic)
        return std_logic_vector;

    -- Control word
    function ow_mk_cr(
        owen  : std_logic;
        ods   : std_logic;
        spuen : std_logic;
        tcie  : std_logic;
        errie : std_logic)
        return std_logic_vector;

    -- Ticks as time
    function ow_ticks(
        n           : natural;
        tick_period : time) return time;

    -- '1' if a pulse is outside its window, or always with force_viol to test the check
    function ow_win_violation(
        low_dur     : time;
        min_ticks   : natural;
        max_ticks   : natural;
        tick_period : time;
        force_viol  : boolean)
        return std_logic;

    -- Waits until the peripheral is no longer busy
    procedure ow_wait_busy_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean);

end package onewire_bfm_pkg;


package body onewire_bfm_pkg is

    -- === Register word builders ===
    function ow_mk_cmd(
        op     : std_logic_vector(2 downto 0);
        bitval : std_logic)
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(2 downto 0) := op;
        v(8)          := bitval;
        return v;
    end function;

    -- Control word
    function ow_mk_cr(
        owen  : std_logic;
        ods   : std_logic;
        spuen : std_logic;
        tcie  : std_logic;
        errie : std_logic)
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(OW_CR_OWEN)  := owen;
        v(OW_CR_ODS)   := ods;
        v(OW_CR_SPUEN) := spuen;
        v(OW_CR_TCIE)  := tcie;
        v(OW_CR_ERRIE) := errie;
        return v;
    end function;

    -- === Timing helpers ===
    function ow_ticks(
        n           : natural;
        tick_period : time) return time is
    begin
        return n * tick_period;
    end function;

    -- Pulse width check
    function ow_win_violation(
        low_dur     : time;
        min_ticks   : natural;
        max_ticks   : natural;
        tick_period : time;
        force_viol  : boolean)
        return std_logic is
    begin
        -- A pulse may start in the middle of a tick, so up to one tick less is allowed
        if force_viol then
            return '1';
        elsif min_ticks > 0 and low_dur <= (min_ticks - 1) * tick_period then
            return '1';
        elsif low_dur > max_ticks * tick_period then
            return '1';
        else
            return '0';
        end if;
    end function;

    -- === Model settings ===
    procedure ow_arm(
        signal cfg : inout ow_target_cfg_t;
        op         : in    std_logic_vector(2 downto 0);
        ods        : in    std_logic                    := '0';
        present    : in    boolean                      := true;
        stuck      : in    boolean                      := false;
        pattern    : in    std_logic_vector(7 downto 0) := x"00";
        corrupt    : in    boolean                      := false) is
    begin
        cfg <= (
            op         => op,
            ods        => ods,
            present    => present,
            stuck_low  => stuck,
            rd_pattern => pattern,
            corrupt    => corrupt,
            arm        => '0'
        );
        wait for 2 ns;
        cfg.arm <= '1';
        wait for 2 ns;
        cfg.arm <= '0';
        wait for 2 ns;
    end procedure;

    -- === Status polls ===
    procedure ow_wait_busy_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean) is
        variable s      : std_logic_vector(31 downto 0);
        variable guard  : natural := 0;
        variable aguard : natural := 0;
    begin
        done_ok := false;
        -- BUSY rises a few clocks after the command, so wait for it before its fall
        loop
            bus_read(clk, b, read_data, OW_SLOT_SR, s);
            exit when to_X01(s(OW_SR_BUSY)) = '1';
            aguard := aguard + 1;
            exit when aguard > 200;
        end loop;
        loop
            bus_read(clk, b, read_data, OW_SLOT_SR, s);
            if to_X01(s(OW_SR_BUSY)) = '0' then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > OW_POLL_GUARD;
        end loop;
    end procedure;

end package body onewire_bfm_pkg;