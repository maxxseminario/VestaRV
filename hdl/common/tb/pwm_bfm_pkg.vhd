-- VestaRV: helpers for the PWM testbench
-- Register words, status polls and a count of clocks between output changes
-- A poll that times out returns done_ok false, which the bench must check

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

package pwm_bfm_pkg is

    -- === Register map ===
    constant PWM_SLOT_CR   : natural := 0;
    constant PWM_SLOT_PER  : natural := 1;
    constant PWM_SLOT_DTY0 : natural := 2;
    constant PWM_SLOT_DTY1 : natural := 3;
    -- Reserved slots read 0
    constant PWM_SLOT_DTY2 : natural := 4;
    constant PWM_SLOT_DTY3 : natural := 5;
    constant PWM_SLOT_POL  : natural := 6;
    constant PWM_SLOT_DT   : natural := 7;
    constant PWM_SLOT_SR   : natural := 8;

    -- Control bits
    constant PWM_CR_PWMEN   : natural := 0;
    constant PWM_CR_CH0EN   : natural := 1;
    constant PWM_CR_CH1EN   : natural := 2;
    -- Reserved
    constant PWM_CR_CH2EN   : natural := 3;
    constant PWM_CR_CH3EN   : natural := 4;
    constant PWM_CR_CNTMODE : natural := 5;
    constant PWM_CR_DTEN    : natural := 6;
    -- Interrupt enables
    constant PWM_CR_PEVIE   : natural := 7;
    constant PWM_CR_FLTIE   : natural := 8;
    -- Fault enable and software trip
    constant PWM_CR_FLTEN   : natural := 12;
    constant PWM_CR_FLTPOL  : natural := 13;
    constant PWM_CR_FLTTRIG : natural := 14;
    -- Clock prescaler
    constant PWM_CR_PSC_LO  : natural := 16;
    constant PWM_CR_PSC_HI  : natural := 19;

    -- Polarity and safe level of each output
    constant PWM_POL_POL0  : natural := 0;
    constant PWM_POL_POL1  : natural := 1;
    constant PWM_POL_SAFE0 : natural := 4;
    constant PWM_POL_SAFE1 : natural := 5;

    -- Status bits
    constant PWM_SR_FLTF : natural := 0;
    constant PWM_SR_PEVF : natural := 1;
    constant PWM_SR_UPDF : natural := 2;
    constant PWM_SR_DIR  : natural := 3;

    -- Control word
    function pwm_mk_cr(
        pwmen   : std_logic;
        ch0en   : std_logic;
        ch1en   : std_logic;
        pevie   : std_logic;
        fltie   : std_logic;
        flten   : std_logic;
        flttrig : std_logic;
        psc     : std_logic_vector(3 downto 0) := "0000")
        return std_logic_vector;

    -- Polarity word; a safe level is the output level itself
    function pwm_mk_pol(
        pol0  : std_logic;
        pol1  : std_logic;
        safe0 : std_logic;
        safe1 : std_logic) return std_logic_vector;

    -- Longest poll or wait
    constant PWM_POLL_GUARD : natural := 4000;

    -- Polls one status bit until it has the expected value
    procedure pwm_wait_flag(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        exp_val          : in    std_logic;
        done_ok          : out   boolean);

    -- Waits until a new setting is taken over at the end of a period
    procedure pwm_wait_updf_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean);

    -- Counts clocks to the next output change; a timeout means a constant output
    procedure pwm_wait_transition(
        signal clk     : in  std_logic;
        signal pwm_out : in  std_logic_vector(1 downto 0);
        ch             : in  natural range 0 to 1;
        elapsed        : out natural;
        new_level      : out std_logic;
        done_ok        : out boolean);

end package pwm_bfm_pkg;


package body pwm_bfm_pkg is

    -- === Register word builders ===
    function pwm_mk_cr(
        pwmen   : std_logic;
        ch0en   : std_logic;
        ch1en   : std_logic;
        pevie   : std_logic;
        fltie   : std_logic;
        flten   : std_logic;
        flttrig : std_logic;
        psc     : std_logic_vector(3 downto 0) := "0000")
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(PWM_CR_PWMEN)   := pwmen;
        v(PWM_CR_CH0EN)   := ch0en;
        v(PWM_CR_CH1EN)   := ch1en;
        v(PWM_CR_PEVIE)   := pevie;
        v(PWM_CR_FLTIE)   := fltie;
        v(PWM_CR_FLTEN)   := flten;
        v(PWM_CR_FLTTRIG) := flttrig;
        v(PWM_CR_PSC_HI downto PWM_CR_PSC_LO) := psc;
        return v;
    end function;

    -- Polarity word
    function pwm_mk_pol(
        pol0  : std_logic;
        pol1  : std_logic;
        safe0 : std_logic;
        safe1 : std_logic) return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(PWM_POL_POL0)  := pol0;
        v(PWM_POL_POL1)  := pol1;
        v(PWM_POL_SAFE0) := safe0;
        v(PWM_POL_SAFE1) := safe1;
        return v;
    end function;

    -- === Bounded waits ===
    procedure pwm_wait_flag(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        exp_val          : in    std_logic;
        done_ok          : out   boolean) is
        variable s     : std_logic_vector(31 downto 0);
        variable guard : natural := 0;
    begin
        done_ok := false;
        loop
            bus_read(clk, b, read_data, PWM_SLOT_SR, s);
            if to_X01(s(bit_idx)) = exp_val then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > PWM_POLL_GUARD;
        end loop;
    end procedure;

    -- Waits for the pending update to be taken
    procedure pwm_wait_updf_clear(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean) is
    begin
        pwm_wait_flag(clk, b, read_data, PWM_SR_UPDF, '0', done_ok);
    end procedure;

    -- Waits for the next output edge and counts the clocks
    procedure pwm_wait_transition(
        signal clk     : in  std_logic;
        signal pwm_out : in  std_logic_vector(1 downto 0);
        ch             : in  natural range 0 to 1;
        elapsed        : out natural;
        new_level      : out std_logic;
        done_ok        : out boolean) is
        variable start_lvl : std_logic;
        variable cnt       : natural := 0;
    begin
        start_lvl := to_X01(pwm_out(ch));
        done_ok   := false;
        elapsed   := 0;
        new_level := start_lvl;
        loop
            wait until clk = '1';
            cnt := cnt + 1;
            if to_X01(pwm_out(ch)) /= start_lvl then
                elapsed   := cnt;
                new_level := to_X01(pwm_out(ch));
                done_ok   := true;
                exit;
            end if;
            exit when cnt > PWM_POLL_GUARD;
        end loop;
    end procedure;

end package body pwm_bfm_pkg;