-- Bus driver of the NPU benches: register port and staging memory port
-- Also loads the vector files of a case and compares its outputs
-- Selects and write enables are active low

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.periph_tb_pkg.all;

package npu_bfm_pkg is

    -- === Registers ===
    -- Register addresses; NPUCFG3 has no storage
    constant MmrAddrNPUCR    : natural := 0;
    constant MmrAddrNPUIVSAR : natural := 1;
    constant MmrAddrNPUWVSAR : natural := 2;
    constant MmrAddrNPUOVSAR : natural := 3;
    constant MmrAddrNPUSR    : natural := 4;
    constant MmrAddrNPUCFG1  : natural := 5;
    constant MmrAddrNPUCFG2  : natural := 6;
    constant MmrAddrNPUCFG3  : natural := 7;

    -- Modes of the control register
    constant NPU_MODE_MLP  : natural := 0;
    constant NPU_MODE_CONV : natural := 1;
    constant NPU_MODE_XNOR : natural := 2;
    constant NPU_MODE_GEMM : natural := 3;

    -- Control register word; the sizes are one less than the count
    function npu_cr(
        ni_m1 : natural := 0;
        nn_m1 : natural := 0;
        think : natural := 0;
        aen   : natural := 0;
        ben   : natural := 0;
        tdie  : natural := 0;
        mode  : natural := NPU_MODE_MLP;
        actf  : natural := 0;
        wpk   : natural := 0;
        xpk   : natural := 0) return std_logic_vector;

    -- === Bus types ===
    -- Register port
    type npu_mmr_t is record
        cen : std_logic;
        wen : std_logic_vector(3 downto 0);
        a   : std_logic_vector(3 downto 0);
        d   : std_logic_vector(31 downto 0);
    end record;

    constant NPU_MMR_IDLE : npu_mmr_t := (
        cen => '1',
        wen => (others => '1'),
        a   => (others => '0'),
        d   => (others => '0')
    );

    -- Staging memory port
    type npu_sram_t is record
        cen  : std_logic;
        gwen : std_logic;
        wen  : std_logic_vector(3 downto 0);
        a    : std_logic_vector(11 downto 0);
        d    : std_logic_vector(31 downto 0);
    end record;

    constant NPU_SRAM_IDLE : npu_sram_t := (
        cen  => '1',
        gwen => '1',
        wen  => (others => '1'),
        a    => (others => '0'),
        d    => (others => '0')
    );

    -- === Reset and register access ===
    -- Low for 1 us, then 1 us of settling
    procedure npu_reset(
        signal clk    : in  std_logic;
        signal resetn : out std_logic);

    procedure mmr_write(
        signal clk : in    std_logic;
        signal b   : inout npu_mmr_t;
        addr       : in    natural;
        data       : in    std_logic_vector(31 downto 0));

    -- Write of chosen byte lanes in one clock; a lane is written where its bit is 0
    procedure mmr_write_lanes(
        signal clk : in    std_logic;
        signal b   : inout npu_mmr_t;
        addr       : in    natural;
        lanes      : in    std_logic_vector(3 downto 0);
        data       : in    std_logic_vector(31 downto 0));

    procedure mmr_read(
        signal clk : in    std_logic;
        signal b   : inout npu_mmr_t;
        signal q   : in    std_logic_vector(31 downto 0);
        addr       : in    natural;
        data       : out   std_logic_vector(31 downto 0));

    -- Start addresses of the inputs, weights and outputs
    procedure mmr_write_vectors(
        signal clk : in    std_logic;
        signal b   : inout npu_mmr_t;
        ivsar      : in    natural;
        wvsar      : in    natural;
        ovsar      : in    natural);

    -- Polls the start bit of the control register until it clears; ok is false at the limit
    procedure think_poll(
        signal clk : in    std_logic;
        signal b   : inout npu_mmr_t;
        signal q   : in    std_logic_vector(31 downto 0);
        bound      : in    natural;
        ok         : out   boolean);

    -- === Memory access ===
    -- Opens a burst; clk is the free clock, as the gated clock stands still until the select
    procedure sram_burst_start(
        signal clk      : in    std_logic;
        signal sram_clk : in    std_logic;
        signal b        : inout npu_sram_t);

    procedure sram_burst_stop(signal b : inout npu_sram_t);

    -- One word in an open burst; the bench sets b.wen before the first write
    procedure sram_write_word(
        signal sram_clk : in    std_logic;
        signal b        : inout npu_sram_t;
        addr            : in    natural;
        data            : in    std_logic_vector(31 downto 0));

    procedure sram_read_word(
        signal sram_clk : in    std_logic;
        signal b        : inout npu_sram_t;
        signal q        : in    std_logic_vector(31 downto 0);
        addr            : in    natural;
        data            : out   std_logic_vector(31 downto 0));

    -- === Vector files ===
    -- Settings of a case, one number on each line
    type npu_cfg_t is array (natural range <>) of integer;

    procedure read_cfg(
        name : in  string;
        cfg  : out npu_cfg_t);

    -- Loads a file of decimal words in an open burst; bits from width up are written as 0
    procedure sram_load_file(
        signal sram_clk : in    std_logic;
        signal b        : inout npu_sram_t;
        name            : in    string;
        addr            : in    natural;
        width           : in    natural := 32);

    -- Compares the outputs with a file, one check each, in an open burst
    -- corrupt is the index of an expected value to spoil, for the negative control
    -- act_name is a file that receives the outputs
    procedure check_outputs(
        variable sb     : inout scoreboard;
        signal sram_clk : in    std_logic;
        signal b        : inout npu_sram_t;
        signal q        : in    std_logic_vector(31 downto 0);
        tag             : in    string;
        exp_name        : in    string;
        addr            : in    natural;
        width           : in    natural := 32;
        corrupt         : in    integer := -1;
        check_no_x      : in    boolean := false;
        act_name        : in    string  := "");

end package npu_bfm_pkg;

package body npu_bfm_pkg is

    -- === Registers ===
    -- Control register word, highest field first
    function npu_cr(
        ni_m1 : natural := 0;
        nn_m1 : natural := 0;
        think : natural := 0;
        aen   : natural := 0;
        ben   : natural := 0;
        tdie  : natural := 0;
        mode  : natural := NPU_MODE_MLP;
        actf  : natural := 0;
        wpk   : natural := 0;
        xpk   : natural := 0) return std_logic_vector is
        variable cr : std_logic_vector(31 downto 0);
    begin
        cr := "0000" &
              to_sl(xpk /= 0) &
              to_sl(wpk /= 0) &
              std_logic_vector(to_unsigned(actf, 3)) &
              std_logic_vector(to_unsigned(mode, 3)) &
              to_sl(tdie /= 0) &
              to_sl(ben /= 0) &
              to_sl(aen /= 0) &
              to_sl(think /= 0) &
              std_logic_vector(to_unsigned(ni_m1, 8)) &
              std_logic_vector(to_unsigned(nn_m1, 8));
        return cr;
    end function;

    -- === Reset and register access ===
    -- One reset; each wait ends just before a clock edge, never on one
    procedure npu_reset(
        signal clk    : in  std_logic;
        signal resetn : out std_logic) is
    begin
        resetn <= '0';
        wait for 999 ns;
        wait until falling_edge(clk);
        resetn <= '1';
        wait for 999 ns;
    end procedure;

    -- One write
    procedure mmr_write(
        signal clk : in    std_logic;
        signal b   : inout npu_mmr_t;
        addr       : in    natural;
        data       : in    std_logic_vector(31 downto 0)) is
    begin
        wait until falling_edge(clk);
        b.a   <= std_logic_vector(to_unsigned(addr, 4));
        b.d   <= data;
        b.wen <= (others => '0');
        wait until falling_edge(clk);
        b.cen <= '0';
        wait until falling_edge(clk);
        b.cen <= '1';
        b.wen <= (others => '1');
    end procedure;

    -- One write of chosen lanes
    procedure mmr_write_lanes(
        signal clk : in    std_logic;
        signal b   : inout npu_mmr_t;
        addr       : in    natural;
        lanes      : in    std_logic_vector(3 downto 0);
        data       : in    std_logic_vector(31 downto 0)) is
    begin
        wait until falling_edge(clk);
        b.a   <= std_logic_vector(to_unsigned(addr, 4));
        b.d   <= data;
        b.wen <= lanes;
        b.cen <= '0';
        wait until falling_edge(clk);
        b.cen <= '1';
        b.wen <= (others => '1');
    end procedure;

    -- One read
    procedure mmr_read(
        signal clk : in    std_logic;
        signal b   : inout npu_mmr_t;
        signal q   : in    std_logic_vector(31 downto 0);
        addr       : in    natural;
        data       : out   std_logic_vector(31 downto 0)) is
    begin
        wait until falling_edge(clk);
        b.a   <= std_logic_vector(to_unsigned(addr, 4));
        b.cen <= '0';
        wait until falling_edge(clk);
        wait until falling_edge(clk);
        data  := q;
        b.cen <= '1';
    end procedure;

    -- Three addresses
    procedure mmr_write_vectors(
        signal clk : in    std_logic;
        signal b   : inout npu_mmr_t;
        ivsar      : in    natural;
        wvsar      : in    natural;
        ovsar      : in    natural) is
    begin
        mmr_write(clk, b, MmrAddrNPUIVSAR, std_logic_vector(to_unsigned(ivsar, 32)));
        mmr_write(clk, b, MmrAddrNPUWVSAR, std_logic_vector(to_unsigned(wvsar, 32)));
        mmr_write(clk, b, MmrAddrNPUOVSAR, std_logic_vector(to_unsigned(ovsar, 32)));
    end procedure;

    -- Poll of the control register, at address 0
    procedure think_poll(
        signal clk : in    std_logic;
        signal b   : inout npu_mmr_t;
        signal q   : in    std_logic_vector(31 downto 0);
        bound      : in    natural;
        ok         : out   boolean) is
    begin
        ok    := false;
        b.cen <= '0';
        b.a   <= (others => '0');
        wait until falling_edge(clk);
        for i in 1 to bound loop
            if to_X01(q(16)) = '0' then
                ok := true;
                exit;
            end if;
            wait until falling_edge(clk);
        end loop;
        b.cen <= '1';
    end procedure;

    -- === Memory access ===
    -- Start of a burst
    procedure sram_burst_start(
        signal clk      : in    std_logic;
        signal sram_clk : in    std_logic;
        signal b        : inout npu_sram_t) is
    begin
        wait until falling_edge(clk);
        b.cen <= '0';
        wait until falling_edge(sram_clk);
    end procedure;

    -- End of a burst
    procedure sram_burst_stop(signal b : inout npu_sram_t) is
    begin
        b.wen <= (others => '1');
        b.cen <= '1';
    end procedure;

    -- One write
    procedure sram_write_word(
        signal sram_clk : in    std_logic;
        signal b        : inout npu_sram_t;
        addr            : in    natural;
        data            : in    std_logic_vector(31 downto 0)) is
    begin
        b.a <= std_logic_vector(to_unsigned(addr, 12));
        b.d <= data;
        wait until falling_edge(sram_clk);
        b.gwen <= '0';
        wait until falling_edge(sram_clk);
        b.gwen <= '1';
    end procedure;

    -- One read
    procedure sram_read_word(
        signal sram_clk : in    std_logic;
        signal b        : inout npu_sram_t;
        signal q        : in    std_logic_vector(31 downto 0);
        addr            : in    natural;
        data            : out   std_logic_vector(31 downto 0)) is
    begin
        b.a <= std_logic_vector(to_unsigned(addr, 12));
        wait until falling_edge(sram_clk);
        wait until falling_edge(sram_clk);
        data := q;
    end procedure;

    -- === Vector files ===
    -- Settings of one case
    procedure read_cfg(
        name : in  string;
        cfg  : out npu_cfg_t) is
        file f         : text open read_mode is name;
        variable ln    : line;
        variable value : integer;
    begin
        for i in cfg'range loop
            readline(f, ln);
            read(ln, value);
            cfg(i) := value;
        end loop;
    end procedure;

    -- Decimal text to 32 bits; packed words do not fit an integer
    procedure parse_word(
        variable ln : inout line;
        data        : out   std_logic_vector(31 downto 0)) is
        variable acc : unsigned(63 downto 0) := (others => '0');
        variable neg : boolean := false;
        variable ch  : character;
    begin
        for i in ln.all'range loop
            ch := ln.all(i);
            if ch = '-' then
                neg := true;
            else
                assert ch >= '0' and ch <= '9' report "Vector file has a line that is no number" severity failure;
                acc := resize(acc * to_unsigned(10, 64), 64) + to_unsigned(character'pos(ch) - character'pos('0'), 64);
            end if;
        end loop;
        if neg then
            acc := unsigned(-signed(acc));
        end if;
        data := std_logic_vector(acc(31 downto 0));
    end procedure;

    -- Load of one file
    procedure sram_load_file(
        signal sram_clk : in    std_logic;
        signal b        : inout npu_sram_t;
        name            : in    string;
        addr            : in    natural;
        width           : in    natural := 32) is
        file f        : text open read_mode is name;
        variable ln   : line;
        variable data : std_logic_vector(31 downto 0);
        variable n    : natural := 0;
    begin
        while not endfile(f) loop
            readline(f, ln);
            parse_word(ln, data);
            data(31 downto width) := (others => '0');
            sram_write_word(sram_clk, b, addr + n, data);
            n := n + 1;
        end loop;
    end procedure;

    -- Comparison of one case
    procedure check_outputs(
        variable sb     : inout scoreboard;
        signal sram_clk : in    std_logic;
        signal b        : inout npu_sram_t;
        signal q        : in    std_logic_vector(31 downto 0);
        tag             : in    string;
        exp_name        : in    string;
        addr            : in    natural;
        width           : in    natural := 32;
        corrupt         : in    integer := -1;
        check_no_x      : in    boolean := false;
        act_name        : in    string  := "") is
        file exp_f       : text open read_mode is exp_name;
        file act_f       : text;
        variable ln      : line;
        variable data    : std_logic_vector(31 downto 0);
        variable exp_val : integer;
        variable act_val : integer;
        variable n       : natural := 0;
    begin
        if act_name /= "" then
            file_open(act_f, act_name, write_mode);
        end if;

        while not endfile(exp_f) loop
            readline(exp_f, ln);
            read(ln, exp_val);
            if n = corrupt then
                report "NEGCTRL: expected output " & integer'image(n) & " is spoiled, so its check must fail";
                exp_val := exp_val + 1;
            end if;
            sram_read_word(sram_clk, b, q, addr + n, data);
            act_val := to_integer(signed(data(width - 1 downto 0)));

            if act_name /= "" then
                write(ln, act_val);
                writeline(act_f, ln);
            end if;
            if check_no_x then
                sb.check_true(
                    tag & ": output " & integer'image(n) & " fully defined (no X/U/Z/W/-)",
                    not is_x(data));
            end if;
            sb.check_true(
                tag & ": output " & integer'image(n) & " match (exp=" & integer'image(exp_val) &
                    ", act=" & integer'image(act_val) & ")",
                act_val = exp_val);
            n := n + 1;
        end loop;
        assert n > 0 report exp_name & " holds no expected output" severity failure;
    end procedure;

end package body npu_bfm_pkg;
