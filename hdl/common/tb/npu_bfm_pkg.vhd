-- Bus driver of the NPU benches: register port and staging memory port
-- Selects and write enables are active low

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package npu_bfm_pkg is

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

    -- === Register access ===
    procedure mmr_write(
        signal clk : in    std_logic;
        signal b   : inout npu_mmr_t;
        addr       : in    natural;
        data       : in    std_logic_vector(31 downto 0));

    procedure mmr_read(
        signal clk : in    std_logic;
        signal b   : inout npu_mmr_t;
        signal q   : in    std_logic_vector(31 downto 0);
        addr       : in    natural;
        data       : out   std_logic_vector(31 downto 0));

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

end package npu_bfm_pkg;

package body npu_bfm_pkg is

    -- === Register access ===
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

end package body npu_bfm_pkg;
