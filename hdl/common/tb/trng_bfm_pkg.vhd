-- VestaRV: TRNG bench support package
-- Register map, status polls and a reference model for the TRNG bench
-- The reference copies the simulation model of the ring oscillators; change both together

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

package trng_bfm_pkg is

    -- Register slots; reading the data register consumes the word
    constant TRNG_SLOT_CR : natural := 0;
    constant TRNG_SLOT_SR : natural := 1;
    constant TRNG_SLOT_DR : natural := 2;
    constant TRNG_SLOT_HT : natural := 3;

    -- Control register bits
    constant TRNG_CR_EN        : natural := 0;
    constant TRNG_CR_DRDYIE    : natural := 1;
    constant TRNG_CR_ALMIE     : natural := 2;
    constant TRNG_CR_ROSEL_LO  : natural := 4;
    constant TRNG_CR_DECIM_LO  : natural := 8;

    -- Status register bits
    constant TRNG_SR_DRDY : natural := 0;
    constant TRNG_SR_ALMF : natural := 1;
    constant TRNG_SR_RUN  : natural := 2;

    -- Health test register fields
    constant TRNG_HT_RCTC_LO   : natural := 0;
    constant TRNG_HT_RUNLEN_LO : natural := 16;

    -- Limit on polls, well inside the watchdog of the bench
    constant TRNG_POLL_GUARD : natural := 20000;

    -- Reference seed and taps, which must match TrngRoEnsemble_sim.vhd
    constant TRNG_REF_SEED : std_logic_vector(31 downto 0) := x"ACE1ACE1";
    constant TRNG_REF_TAPS : std_logic_vector(31 downto 0) := x"A3000000";

    -- Build a control register word
    function trng_mk_cr(
        en     : std_logic;
        drdyie : std_logic;
        almie  : std_logic;
        rosel  : std_logic_vector(3 downto 0);
        decim  : std_logic_vector(3 downto 0))
        return std_logic_vector;

    -- One step of the reference LFSR
    function trng_ref_lfsr_step(state : std_logic_vector(31 downto 0))
        return std_logic_vector;

    -- Seed for a given oscillator selection
    function trng_seed_perturbed(sel : std_logic_vector(3 downto 0))
        return std_logic_vector;

    -- Poll one status bit until it has the expected value, with a limit
    procedure trng_wait_flag(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        bit_idx          : in    natural;
        exp_val          : in    std_logic;
        done_ok          : out   boolean);

    -- Poll until a word is ready, with a limit
    procedure trng_wait_drdy(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean);

end package trng_bfm_pkg;

package body trng_bfm_pkg is

    -- === Register and reference helpers ===
    -- Build a control register word
    function trng_mk_cr(
        en     : std_logic;
        drdyie : std_logic;
        almie  : std_logic;
        rosel  : std_logic_vector(3 downto 0);
        decim  : std_logic_vector(3 downto 0))
        return std_logic_vector is
        variable v : std_logic_vector(31 downto 0) := (others => '0');
    begin
        v(TRNG_CR_EN)     := en;
        v(TRNG_CR_DRDYIE) := drdyie;
        v(TRNG_CR_ALMIE)  := almie;
        v(TRNG_CR_ROSEL_LO + 3 downto TRNG_CR_ROSEL_LO) := rosel;
        v(TRNG_CR_DECIM_LO + 3 downto TRNG_CR_DECIM_LO) := decim;
        return v;
    end function;

    -- Shift right and apply the taps when a 1 leaves
    function trng_ref_lfsr_step(state : std_logic_vector(31 downto 0))
        return std_logic_vector is
    begin
        if state(0) = '1' then
            return ('0' & state(31 downto 1)) xor TRNG_REF_TAPS;
        else
            return '0' & state(31 downto 1);
        end if;
    end function;

    -- The selection changes the low bits of the seed
    function trng_seed_perturbed(sel : std_logic_vector(3 downto 0))
        return std_logic_vector is
    begin
        return TRNG_REF_SEED xor (x"0000000" & sel);
    end function;

    -- === Status polls ===
    -- Read the status until the bit matches or the limit is reached
    procedure trng_wait_flag(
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
            bus_read(clk, b, read_data, TRNG_SLOT_SR, s);
            if to_X01(s(bit_idx)) = exp_val then
                done_ok := true;
                exit;
            end if;
            guard := guard + 1;
            exit when guard > TRNG_POLL_GUARD;
        end loop;
    end procedure;

    -- Poll the ready bit
    procedure trng_wait_drdy(
        signal clk       : in    std_logic;
        signal b         : inout periph_bus_t;
        signal read_data : in    std_logic_vector(31 downto 0);
        done_ok          : out   boolean) is
    begin
        trng_wait_flag(clk, b, read_data, TRNG_SR_DRDY, '1', done_ok);
    end procedure;

end package body trng_bfm_pkg;
