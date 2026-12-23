-- Break-before-make glitch-free clock mux, with behavioural models of the three standard cells it instantiates.
-- The real library cells are bound in synthesis.

-- === Flop with set ===
library ieee;
use ieee.std_logic_1164.all;

entity DFFSQ is
    port (
        D  : in  std_logic;
        CK : in  std_logic;
        SN : in  std_logic;
        Q  : out std_logic
    );
end DFFSQ;

architecture behavioral of DFFSQ is
    signal Q_internal : std_logic := '1';
begin
    -- Flop with asynchronous set
    process (SN, CK)
    begin
        if SN = '0' then
            Q_internal <= '1';
        elsif rising_edge(CK) then
            Q_internal <= D;
        end if;
    end process;
    Q <= Q_internal;
end behavioral;

-- === Flop with reset ===
library ieee;
use ieee.std_logic_1164.all;

entity DFFRPQ is
    port (
        D  : in  std_logic;
        CK : in  std_logic;
        R  : in  std_logic;
        Q  : out std_logic
    );
end DFFRPQ;

architecture behavioral of DFFRPQ is
    signal Q_internal : std_logic := '0';
begin
    -- Flop with asynchronous reset
    process (R, CK)
    begin
        if R = '1' then
            Q_internal <= '0';
        elsif rising_edge(CK) then
            Q_internal <= D;
        end if;
    end process;
    Q <= Q_internal;
end behavioral;

-- === Clock gate cell ===
library ieee;
use ieee.std_logic_1164.all;

entity PREICG is
    port (
        E   : in  std_logic;
        SE  : in  std_logic;
        CK  : in  std_logic;
        ECK : out std_logic
    );
end PREICG;

architecture behavioral of PREICG is
    signal ClkSync : std_logic := '0';
begin
    -- Enable latch with test override
    process (
        SE,
        CK,
        E)
    begin
        if SE = '1' then
            ClkSync <= '1';
        elsif CK = '0' then
            ClkSync <= E;
        end if;
    end process;
    ECK <= ClkSync and CK;
end behavioral;

-- === Clock mux ===
library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_misc.all;
use ieee.numeric_std.all;

entity ClockMuxGlitchFree is
    generic (
        CLK_COUNT   : natural;
        SEL_WIDTH   : natural;
        CLK_DEFAULT : natural
    );
    port (
        resetn : in  std_logic;
        Sel    : in  std_logic_vector(SEL_WIDTH-1 downto 0);
        ClkIn  : in  std_logic_vector(CLK_COUNT-1 downto 0);
        ClkEn  : out std_logic_vector(CLK_COUNT-1 downto 0);
        ClkOut : out std_logic
    );
end ClockMuxGlitchFree;

architecture behavioral of ClockMuxGlitchFree is
    -- Select and enable stages of each clock
    signal ClkSel   : std_logic_vector(CLK_COUNT-1 downto 0);
    signal En       : std_logic_vector(CLK_COUNT-1 downto 0);
    signal EnQ      : std_logic_vector(CLK_COUNT-1 downto 0);
    signal EnQQ     : std_logic_vector(CLK_COUNT-1 downto 0);
    signal EnQQQ    : std_logic_vector(CLK_COUNT-1 downto 0);
    signal Opened   : std_logic_vector(CLK_COUNT-1 downto 0);
    signal Busy     : std_logic_vector(CLK_COUNT-1 downto 0);

    -- Gated clocks and reset
    signal ClkGated : std_logic_vector(CLK_COUNT-1 downto 0);
    signal resetp   : std_logic;

    -- Standard cells
    component DFFSQ
        port (
            D  : in  std_logic;
            CK : in  std_logic;
            SN : in  std_logic;
            Q  : out std_logic
        );
    end component;

    component DFFRPQ
        port (
            D  : in  std_logic;
            CK : in  std_logic;
            R  : in  std_logic;
            Q  : out std_logic
        );
    end component;

    component PREICG
        port (
            E   : in  std_logic;
            SE  : in  std_logic;
            CK  : in  std_logic;
            ECK : out std_logic
        );
    end component;
begin
    -- Active-high reset and merged output clock
    resetp <= not resetn;
    ClkOut <= or_reduce(ClkGated);

    -- A slice blocks the others until all its stages are clear, so a select taken back early cannot open two slices.
    Busy  <= EnQ or EnQQ or EnQQQ;
    ClkEn <= En or Busy;

    -- A slice opens only after two captures in a row. Two slices can capture at the same moment, before either sees the
    -- other's Busy, but then the second capture of at least one of them reads '0'.
    Opened <= EnQQ and EnQQQ;

    -- A clock may open only while no other is busy
    process (ClkSel, Busy)
        variable temp : std_logic;
    begin
        for i in 0 to CLK_COUNT-1 loop
            temp := '1';
            for j in 0 to CLK_COUNT-1 loop
                if j /= i then
                    temp := temp and not Busy(j);
                end if;
            end loop;
            En(i) <= ClkSel(i) and temp;
        end loop;
    end process;

    -- One-hot clock select
    process (Sel)
    begin
        ClkSel <= (others => '0');
        ClkSel(to_integer(unsigned(Sel))) <= '1';
    end process;

    -- One slice per input clock
    MuxGen: for i in 0 to CLK_COUNT-1 generate
        -- Default clock: open after reset
        DefaultSlice: if i = CLK_DEFAULT generate
            SYNCDFF0: DFFSQ
                port map (
                    D  => En(i),
                    CK => ClkIn(i),
                    SN => resetn,
                    Q  => EnQ(i)
                );

            SYNCDFF1: DFFSQ
                port map (
                    D  => EnQ(i),
                    CK => ClkIn(i),
                    SN => resetn,
                    Q  => EnQQ(i)
                );

            DLYDFF0: DFFSQ
                port map (
                    D  => EnQQ(i),
                    CK => ClkIn(i),
                    SN => resetn,
                    Q  => EnQQQ(i)
                );
        end generate;

        -- Other clocks: closed after reset
        OtherSlice: if i /= CLK_DEFAULT generate
            SYNCDFF0: DFFRPQ
                port map (
                    D  => En(i),
                    CK => ClkIn(i),
                    R  => resetp,
                    Q  => EnQ(i)
                );

            SYNCDFF1: DFFRPQ
                port map (
                    D  => EnQ(i),
                    CK => ClkIn(i),
                    R  => resetp,
                    Q  => EnQQ(i)
                );

            DLYDFF0: DFFRPQ
                port map (
                    D  => EnQQ(i),
                    CK => ClkIn(i),
                    R  => resetp,
                    Q  => EnQQQ(i)
                );
        end generate;

        -- Gates the input clock
        CG1: PREICG
            port map (
                E   => Opened(i),
                SE  => '0',
                CK  => ClkIn(i),
                ECK => ClkGated(i)
            );
    end generate;
end behavioral;
